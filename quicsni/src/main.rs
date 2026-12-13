//! quicsni — muestra qué sitio abre cada conexión QUIC (HTTP/3).
//!
//! El primer paquete de una conexión QUIC (Initial) va cifrado, pero con una clave
//! que cualquiera puede calcular a partir del propio paquete (RFC 9001 §5.2): sirve
//! contra la manipulación, no da privacidad. Dentro va el ClientHello de TLS con el
//! nombre del sitio, igual que en HTTPS por TCP.
//!
//! Un filtro BPF en el kernel solo deja pasar esos paquetes iniciales, así que el
//! resto del tráfico nunca llega a este programa. Salida, una línea por conexión:
//!     s <ip cliente> <ip servidor> <nombre>
//! Uso: quicsni br-lan [br-guest …]   (se cierra solo si su proceso padre muere)

mod bpf;

use aes::cipher::{generic_array::GenericArray, BlockEncrypt, KeyInit};
use aes::Aes128;
use hkdf::Hkdf;
use sha2::Sha256;
use std::collections::HashMap;
use std::io::Write;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::time::{Duration, Instant};

const SALT_V1: [u8; 20] = [
    0x38, 0x76, 0x2c, 0xf7, 0xf5, 0x59, 0x34, 0xb3, 0x4d, 0x17, 0x9a, 0xe6, 0xa4, 0xc8, 0x0c, 0xad,
    0xcc, 0xbb, 0x7f, 0x0a,
];
const MAX_CRYPTO: usize = 8192; // un ClientHello con claves poscuánticas ronda 1,8 kB
const MAX_FLUJOS: usize = 256;
const VIDA: Duration = Duration::from_secs(3);

// ---------- criptografía ----------
fn etiqueta(prk: &Hkdf<Sha256>, label: &str, len: usize) -> Vec<u8> {
    let l = format!("tls13 {label}");
    let mut info = vec![(len >> 8) as u8, len as u8, l.len() as u8];
    info.extend_from_slice(l.as_bytes());
    info.push(0);
    let mut out = vec![0u8; len];
    prk.expand(&info, &mut out).expect("hkdf");
    out
}

struct Claves {
    aes: Aes128,
    iv: [u8; 12],
    hp: Aes128,
}

fn claves_cliente(dcid: &[u8]) -> Claves {
    let ini = Hkdf::<Sha256>::new(Some(&SALT_V1), dcid);
    let cliente = etiqueta(&ini, "client in", 32);
    let c = Hkdf::<Sha256>::from_prk(&cliente).expect("prk");
    let mut iv = [0u8; 12];
    iv.copy_from_slice(&etiqueta(&c, "quic iv", 12));
    Claves {
        aes: Aes128::new(GenericArray::from_slice(&etiqueta(&c, "quic key", 16))),
        iv,
        hp: Aes128::new(GenericArray::from_slice(&etiqueta(&c, "quic hp", 16))),
    }
}

fn bloque(k: &Aes128, entrada: &[u8]) -> [u8; 16] {
    let mut b = GenericArray::clone_from_slice(&entrada[..16]);
    k.encrypt_block(&mut b);
    b.into()
}

// ---------- lectura de bytes ----------
fn varint(b: &[u8], p: &mut usize) -> Option<u64> {
    let first = *b.get(*p)?;
    let n = 1usize << (first >> 6);
    let s = b.get(*p..*p + n)?;
    let mut v = (first & 0x3f) as u64;
    for x in &s[1..] {
        v = (v << 8) | *x as u64;
    }
    *p += n;
    Some(v)
}
fn u16be(b: &[u8], p: usize) -> Option<usize> {
    Some(((*b.get(p)? as usize) << 8) | *b.get(p + 1)? as usize)
}

/// Descifra un paquete Initial del cliente; devuelve (dcid, texto plano).
fn abrir(q: &[u8]) -> Option<(Vec<u8>, Vec<u8>)> {
    if q.len() < 7 || q[0] & 0xf0 != 0xc0 || q[1..5] != [0, 0, 0, 1] {
        return None;
    }
    let mut p = 5;
    let dl = *q.get(p)? as usize;
    if dl == 0 || dl > 20 {
        return None;
    }
    let dcid = q.get(p + 1..p + 1 + dl)?.to_vec();
    p += 1 + dl;
    p += 1 + *q.get(p)? as usize; // scid
    let token = varint(q, &mut p)? as usize;
    p += token;
    let largo = varint(q, &mut p)? as usize;
    let pn_off = p;
    if largo < 20 || pn_off + largo > q.len() {
        return None;
    }
    let k = claves_cliente(&dcid);
    // quitar la protección de cabecera
    let mask = bloque(&k.hp, q.get(pn_off + 4..pn_off + 20)?);
    let primero = q[0] ^ (mask[0] & 0x0f);
    let pn_len = (primero & 3) as usize + 1;
    let mut pn: u64 = 0;
    for i in 0..pn_len {
        pn = (pn << 8) | (q[pn_off + i] ^ mask[1 + i]) as u64;
    }
    // AES-128-GCM sin comprobar la etiqueta: solo hace falta leer (modo CTR, contador desde 2)
    let cifrado = q.get(pn_off + pn_len..pn_off + largo - 16)?;
    let mut nonce = k.iv;
    for i in 0..8 {
        nonce[11 - i] ^= (pn >> (8 * i)) as u8;
    }
    let mut ctr = [0u8; 16];
    ctr[..12].copy_from_slice(&nonce);
    let mut claro = Vec::with_capacity(cifrado.len());
    let mut n: u32 = 2;
    for trozo in cifrado.chunks(16) {
        ctr[12..].copy_from_slice(&n.to_be_bytes());
        let ks = bloque(&k.aes, &ctr);
        claro.extend(trozo.iter().zip(ks.iter()).map(|(a, b)| a ^ b));
        n = n.wrapping_add(1);
    }
    Some((dcid, claro))
}

/// Recorre las tramas y devuelve los trozos CRYPTO (desplazamiento, datos).
fn tramas(pt: &[u8]) -> Vec<(usize, &[u8])> {
    let mut v = Vec::new();
    let mut p = 0;
    while p < pt.len() {
        match pt[p] {
            0x00 | 0x01 => p += 1, // PADDING, PING
            0x02 | 0x03 => {
                // ACK
                let ecn = pt[p] == 0x03;
                p += 1;
                let ok = (|| {
                    varint(pt, &mut p)?;
                    varint(pt, &mut p)?;
                    let rangos = varint(pt, &mut p)?;
                    varint(pt, &mut p)?;
                    for _ in 0..rangos.min(64) * 2 {
                        varint(pt, &mut p)?;
                    }
                    if ecn {
                        for _ in 0..3 {
                            varint(pt, &mut p)?;
                        }
                    }
                    Some(())
                })();
                if ok.is_none() {
                    break;
                }
            }
            0x06 => {
                p += 1;
                let (Some(off), Some(len)) = (varint(pt, &mut p), varint(pt, &mut p)) else { break };
                let (off, len) = (off as usize, len as usize);
                let Some(d) = pt.get(p..p + len) else { break };
                v.push((off, d));
                p += len;
            }
            _ => break, // CONNECTION_CLOSE u otra cosa: no hay más que leer
        }
    }
    v
}

enum Hello {
    Falta,
    Nombre(String),
    Sin,
}

/// Busca el SNI en un ClientHello del que se tienen los primeros `c.len()` bytes.
fn sni(c: &[u8]) -> Hello {
    let r = (|| -> Result<Hello, ()> {
        let falta = Err(());
        if c.len() < 4 {
            return falta;
        }
        if c[0] != 1 {
            return Ok(Hello::Sin);
        }
        let total = 4 + (((c[1] as usize) << 16) | ((c[2] as usize) << 8) | c[3] as usize);
        let mut p = 4 + 2 + 32;
        p += 1 + *c.get(p).ok_or(())? as usize; // session id
        p += 2 + u16be(c, p).ok_or(())?; // cipher suites
        p += 1 + *c.get(p).ok_or(())? as usize; // compresión
        p += 2; // largo de extensiones
        while p + 4 <= total {
            let (Some(tipo), Some(largo)) = (u16be(c, p), u16be(c, p + 2)) else { return falta };
            p += 4;
            if tipo == 0 {
                let e = c.get(p..p + largo).ok_or(())?;
                // lista(2) tipo(1)=0 largo(2) nombre
                if e.len() < 5 || e[2] != 0 {
                    return Ok(Hello::Sin);
                }
                let n = u16be(e, 3).ok_or(())?;
                let nombre = e.get(5..5 + n).ok_or(())?;
                let s = String::from_utf8_lossy(nombre).to_ascii_lowercase();
                let valido = !s.is_empty()
                    && s.len() <= 253
                    && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-' || b == b'_');
                return Ok(if valido { Hello::Nombre(s) } else { Hello::Sin });
            }
            p += largo;
        }
        if p >= total { Ok(Hello::Sin) } else { falta }
    })();
    r.unwrap_or(Hello::Falta)
}

// ---------- reensamblado de los trozos CRYPTO de cada conexión ----------
struct Flujo {
    buf: Vec<u8>,
    hay: Vec<bool>,
    t: Instant,
    hecho: bool,
}

impl Flujo {
    fn poner(&mut self, off: usize, d: &[u8]) {
        let fin = off + d.len();
        if fin > MAX_CRYPTO {
            return;
        }
        if self.buf.len() < fin {
            self.buf.resize(fin, 0);
            self.hay.resize(fin, false);
        }
        self.buf[off..fin].copy_from_slice(d);
        self.hay[off..fin].iter_mut().for_each(|x| *x = true);
    }
    fn contiguo(&self) -> &[u8] {
        let n = self.hay.iter().position(|x| !x).unwrap_or(self.hay.len());
        &self.buf[..n]
    }
}

type Clave = (Vec<u8>, u16, Vec<u8>); // ip cliente, puerto, dcid

struct Estado {
    flujos: HashMap<Clave, Flujo>,
    salida: std::io::Stdout,
}

impl Estado {
    fn paquete(&mut self, src: String, dst: String, srcb: Vec<u8>, sport: u16, q: &[u8]) {
        let Some((dcid, claro)) = abrir(q) else { return };
        let clave = (srcb, sport, dcid);
        if !self.flujos.contains_key(&clave) && self.flujos.len() >= MAX_FLUJOS {
            self.caducar(Instant::now());
            if self.flujos.len() >= MAX_FLUJOS {
                return;
            }
        }
        let f = self.flujos.entry(clave).or_insert_with(|| Flujo { buf: Vec::new(), hay: Vec::new(), t: Instant::now(), hecho: false });
        if f.hecho {
            return;
        }
        for (off, d) in tramas(&claro) {
            f.poner(off, d);
        }
        match sni(f.contiguo()) {
            Hello::Falta => {}
            Hello::Sin => { f.hecho = true; f.buf = Vec::new(); f.hay = Vec::new(); }
            Hello::Nombre(n) => {
                f.hecho = true;
                f.buf = Vec::new();
                f.hay = Vec::new();
                let mut o = self.salida.lock();
                if writeln!(o, "s {src} {dst} {n}").and_then(|_| o.flush()).is_err() {
                    std::process::exit(0); // el lector se fue
                }
            }
        }
    }
    fn caducar(&mut self, ahora: Instant) {
        self.flujos.retain(|_, f| ahora.duration_since(f.t) < VIDA);
    }
}

/// Ethernet → IPv4/IPv6 → UDP → carga QUIC.
fn trama_eth(e: &[u8], st: &mut Estado) {
    if e.len() < 14 {
        return;
    }
    match u16be(e, 12) {
        Some(0x0800) => {
            let ip = &e[14..];
            if ip.len() < 20 || ip[9] != 17 || (u16be(ip, 6).unwrap_or(1) & 0x3fff) != 0 {
                return; // no UDP, o fragmentado
            }
            let ihl = ((ip[0] & 0x0f) as usize) * 4;
            let Some(udp) = ip.get(ihl..) else { return };
            if udp.len() < 8 {
                return;
            }
            let s = Ipv4Addr::new(ip[12], ip[13], ip[14], ip[15]);
            let d = Ipv4Addr::new(ip[16], ip[17], ip[18], ip[19]);
            st.paquete(s.to_string(), d.to_string(), ip[12..16].to_vec(), u16be(udp, 0).unwrap_or(0) as u16, &udp[8..]);
        }
        Some(0x86dd) => {
            let ip = &e[14..];
            if ip.len() < 48 || ip[6] != 17 {
                return;
            }
            let mut a = [0u8; 16];
            a.copy_from_slice(&ip[8..24]);
            let mut b = [0u8; 16];
            b.copy_from_slice(&ip[24..40]);
            let udp = &ip[40..];
            st.paquete(Ipv6Addr::from(a).to_string(), Ipv6Addr::from(b).to_string(), a.to_vec(), u16be(udp, 0).unwrap_or(0) as u16, &udp[8..]);
        }
        _ => {}
    }
}

// ---------- sockets ----------
fn abrir_interfaz(nombre: &str) -> Result<i32, String> {
    let cn = std::ffi::CString::new(nombre).map_err(|_| "nombre inválido".to_string())?;
    let idx = unsafe { libc::if_nametoindex(cn.as_ptr()) };
    if idx == 0 {
        return Err(format!("{nombre}: no existe"));
    }
    unsafe {
        // protocolo 0: no recibe nada hasta el bind, así el filtro ya está puesto
        let fd = libc::socket(libc::AF_PACKET, libc::SOCK_RAW | libc::SOCK_CLOEXEC, 0);
        if fd < 0 {
            return Err(format!("{nombre}: socket: {}", std::io::Error::last_os_error()));
        }
        let prog = libc::sock_fprog { len: bpf::FILTRO.len() as u16, filter: bpf::FILTRO.as_ptr() as *mut _ };
        let sz = std::mem::size_of::<libc::sock_fprog>() as u32;
        if libc::setsockopt(fd, libc::SOL_SOCKET, libc::SO_ATTACH_FILTER, &prog as *const _ as *const _, sz) < 0 {
            libc::close(fd);
            return Err(format!("{nombre}: filtro: {}", std::io::Error::last_os_error()));
        }
        let uno: i32 = 1;
        libc::setsockopt(fd, libc::SOL_PACKET, 23 /* PACKET_IGNORE_OUTGOING */, &uno as *const _ as *const _, 4);
        let buf: i32 = 128 * 1024;
        libc::setsockopt(fd, libc::SOL_SOCKET, libc::SO_RCVBUF, &buf as *const _ as *const _, 4);
        let mut sll: libc::sockaddr_ll = std::mem::zeroed();
        sll.sll_family = libc::AF_PACKET as u16;
        sll.sll_protocol = (libc::ETH_P_ALL as u16).to_be();
        sll.sll_ifindex = idx as i32;
        if libc::bind(fd, &sll as *const _ as *const _, std::mem::size_of::<libc::sockaddr_ll>() as u32) < 0 {
            libc::close(fd);
            return Err(format!("{nombre}: bind: {}", std::io::Error::last_os_error()));
        }
        Ok(fd)
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || args[0] == "-h" {
        eprintln!("uso: quicsni INTERFAZ…");
        std::process::exit(2);
    }
    let mut fds = Vec::new();
    for a in &args {
        match abrir_interfaz(a) {
            Ok(fd) => fds.push(libc::pollfd { fd, events: libc::POLLIN, revents: 0 }),
            Err(e) => eprintln!("quicsni: {e}"),
        }
    }
    if fds.is_empty() {
        std::process::exit(1);
    }
    let padre = unsafe { libc::getppid() };
    let mut st = Estado { flujos: HashMap::new(), salida: std::io::stdout() };
    let mut buf = vec![0u8; 2048];
    let mut ultimo = Instant::now();
    loop {
        let n = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, 1000) };
        if n > 0 {
            for p in fds.iter_mut() {
                if p.revents & libc::POLLIN == 0 {
                    continue;
                }
                // vaciar lo que haya sin bloquear
                loop {
                    let r = unsafe { libc::recv(p.fd, buf.as_mut_ptr() as *mut _, buf.len(), libc::MSG_DONTWAIT) };
                    if r <= 0 {
                        break;
                    }
                    trama_eth(&buf[..r as usize], &mut st);
                }
            }
        }
        let ahora = Instant::now();
        if ahora.duration_since(ultimo) >= Duration::from_secs(1) {
            ultimo = ahora;
            st.caducar(ahora);
            if unsafe { libc::getppid() } != padre {
                std::process::exit(0); // huérfano: el servicio ya no está
            }
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    fn hex(s: &str) -> Vec<u8> {
        let s: String = s.split_whitespace().collect();
        (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
    }
    // RFC 9001, apéndice A.1: claves del cliente para el DCID 8394c8f03e515708
    #[test]
    fn claves_rfc9001() {
        let k = claves_cliente(&hex("8394c8f03e515708"));
        assert_eq!(k.iv.to_vec(), hex("fa044b2f42a3fd3b46fb255c"));
        // A.2: muestra → máscara de cabecera
        let m = bloque(&k.hp, &hex("d1b1c98dd7689fb8ec11d242b123dc9b"));
        assert_eq!(m[..5].to_vec(), hex("437b9aec36"));
    }
}
