#!/usr/bin/ucode
// Zebes Flujos: qué aplicación usa cada cliente de la red.
// Fuentes: conntrack del kernel (bytes por conexión), respuestas DNS y
// SNI de TLS capturados con tcpdump (solo esos paquetes, no todo el tráfico).
// Todo vive en RAM. No escribe en la flash salvo que se active «guardar_flash».
'use strict';

import * as uloop from 'uloop';
import * as ubus from 'ubus';
import * as fs from 'fs';
import { cursor } from 'uci';

const VERSION = '0.4.0';
const BUCKET = 300;          // segundos por barra de la línea de tiempo
const NBUCKETS = 288;        // 24 h
const DNS_MAX = 40000;       // entradas IP→nombre
const DOMS_POR_APP = 40;     // dominios recordados por cliente+app
const SIN_CLASIF_MAX = 400;
const EVENTOS_MAX = 400;

// ---------- configuración ----------
let uci = cursor();
function opt(n, d) { let v = uci.get('flujos', 'main', n); return (v == null || v == '') ? d : v; }
function lista(v) { return type(v) == 'array' ? v : split(v, /\s+/); }

// ---------- idioma de los avisos que se envían al móvil ----------
// Los textos fuente están en español; las traducciones salen del mismo catálogo que usa la
// página (po/<idioma>/flujos.po → /usr/share/flujos/i18n/<idioma>.json).
// flujos.main.idioma = auto (el de LuCI) | es | en …
let IDIOMA = 'es', DIC = {};
function cargarIdioma() {
	let c = cursor();
	let l = c.get('flujos', 'main', 'idioma') ?? 'auto';
	if (l == 'auto') l = c.get('luci', 'main', 'lang') ?? 'auto';
	if (l == 'auto') l = 'en';                 // lo mismo que hace LuCI sin idioma elegido
	l = lc(split(replace(l, '_', '-'), '-')[0]);
	if (l == IDIOMA && (l == 'es' || length(DIC))) return;
	IDIOMA = l; DIC = {};
	if (l != 'es' && match(l, /^[a-z]{2,3}$/)) {
		let t = fs.readfile('/usr/share/flujos/i18n/' + l + '.json');
		if (t) try { DIC = json(t); } catch (e) {}
	}
}
function tr(x) { return type(x) == 'string' ? (DIC[x] ?? x) : x; }
// marca un texto como traducible (herramientas/i18n.py los recoge); no cambia nada
function _t(s) { return s; }

const CFG = {
	ifaces: lista(opt('interfaces', 'br-lan')),
	poll: +opt('intervalo', 10),
	retencion: +opt('retencion_dias', 7) * 86400,
	router: opt('incluir_router', '0') == '1',
	ram: getenv('FLUJOS_RAM') ?? opt('copia_ram', '/tmp/flujos.json'),       // tmpfs: sobrevive a reinicios del servicio
	flash: opt('guardar_flash', ''),                 // vacío = nunca escribe en la flash
	firmas: getenv('FLUJOS_FIRMAS') ?? opt('firmas', '/usr/share/flujos/firmas.json'),
	extra: opt('firmas_extra', '/etc/flujos/firmas-extra.json'),
	// protección de memoria: RAM libre mínima del router (%) y tope del propio servicio (MB)
	quic: opt('quic', '1') == '1',               // leer el nombre de las conexiones QUIC (HTTP/3)
	ram_minima: +opt('ram_minima', 20),
	max_propio: +opt('memoria_max_mb', 64),
};

function log(...a) { warn('flujosd: ', ...a, '\n'); }

// ---------- utilidades de IP ----------
function ip4int(s) {
	let p = split(s, '.');
	return ((+p[0]) << 24) | ((+p[1]) << 16) | ((+p[2]) << 8) | (+p[3]);
}
function expand6(a) {
	let s = split(lc(a), '::');
	let h = (s[0] != '') ? split(s[0], ':') : [];
	let t = (length(s) > 1 && s[1] != '') ? split(s[1], ':') : [];
	let g = [];
	for (let x in h) push(g, x);
	for (let i = 0; i < 8 - length(h) - length(t); i++) push(g, '0');
	for (let x in t) push(g, x);
	return join(':', map(g, x => sprintf('%04x', hex(x))));
}
function canon(ip) { return index(ip, ':') >= 0 ? expand6(ip) : ip; }
function corto6(e) { // forma legible
	let s = join(':', map(split(e, ':'), x => sprintf('%x', hex(x))));
	return replace(s, /(^|:)0(:0)+(:|$)/, '::');
}
function mostrarIP(ip) { return index(ip, ':') >= 0 ? corto6(ip) : ip; }

let REDES4 = [], REDES6 = [], PROPIAS = {};
let IFSET = {};
for (let i in CFG.ifaces) IFSET[i] = true;
let PARANDO = false;
const YO = +fs.readlink('/proc/self');

function cargarRedes() {
	REDES4 = []; REDES6 = []; PROPIAS = {};
	let p = fs.popen('ip -o addr show 2>/dev/null', 'r');
	let l;
	while ((l = p.read('line')) != null && length(l)) {
		let m = match(l, /^\d+:\s+(\S+)\s+(inet6?)\s+([0-9a-fA-F.:]+)\/(\d+)/);
		if (!m) continue;
		let dev = replace(m[1], /@.*/, ''), addr = canon(m[3]), pfx = +m[4];
		PROPIAS[addr] = true;
		if (!(dev in IFSET)) continue;
		if (m[2] == 'inet') {
			let mask = pfx == 0 ? 0 : ((0xffffffff << (32 - pfx)) & 0xffffffff);
			push(REDES4, { net: ip4int(addr) & mask, mask });
		} else if (substr(addr, 0, 4) != 'fe80') {
			push(REDES6, substr(replace(addr, /:/g, ''), 0, int(pfx / 4)));
		}
	}
	p.close();
}
function esLan(ip) {
	if (index(ip, ':') >= 0) {
		let h = replace(ip, /:/g, '');
		for (let r in REDES6) if (substr(h, 0, length(r)) == r) return true;
		return false;
	}
	let n = ip4int(ip);
	for (let r in REDES4) if ((n & r.mask) == r.net) return true;
	return false;
}
function esDifusion(ip) {
	if (index(ip, ':') >= 0) return substr(ip, 0, 2) == 'ff';
	let a = +split(ip, '.')[0];
	return ip == '255.255.255.255' || (a >= 224 && a <= 239) || substr(ip, -4) == '.255';
}
function esPrivada(ip) {
	if (index(ip, ':') >= 0) return substr(ip, 0, 2) == 'fd' || substr(ip, 0, 4) == 'fe80';
	let n = ip4int(ip);
	return ((n >> 24) & 255) == 10 || ((n >> 20) & 0xfff) == 0xac1 || ((n >> 16) & 0xffff) == 0xc0a8 ||
		((n >> 24) & 255) == 127 || ((n >> 22) & 0x3ff) == 0x191; // 100.64/10
}

// ---------- firmas ----------
let DOMAPP = {}, APPCAT = {}, PUERTOS = [], CIDRS = [], PATRONES = [];

// ---------- redes de los grandes proveedores (redes.txt, generado con herramientas/generar-redes.py) ----------
// Rangos ordenados en una sola lista plana [inicio, fin, n, …] para buscar por bisección:
// una IP sin nombre de Google, Meta, Amazon, Akamai… queda clasificada sin consultar nada.
const REDES_PROV = '/usr/share/flujos/redes.txt';
let RED_APPS = [], RED_CATS = [], RED4 = [], RED6 = [];
function cargarRedesProv() {
	RED_APPS = []; RED_CATS = []; RED4 = []; RED6 = [];
	let f = fs.open(REDES_PROV, 'r');
	if (!f) return;
	let l;
	while (length(l = f.read('line'))) {
		let c = substr(l, 0, 1);
		if (c == '4' || c == '6') {
			let p = split(rtrim(l), ' ');
			let t = c == '4' ? RED4 : RED6;
			push(t, int(p[1]), int(p[2]), int(p[3]));
		} else if (c == 'a') {
			let m = match(rtrim(l), /^a ([0-9]+) ([^\t]+)\t(.*)$/);
			if (m) { RED_APPS[+m[1]] = m[2]; RED_CATS[+m[1]] = m[3]; }
		}
	}
	f.close();
	log(length(RED4) / 3, ' rangos IPv4 y ', length(RED6) / 3, ' IPv6 de proveedores');
}
function buscarRango(t, x) {
	let lo = 0, hi = int(length(t) / 3) - 1;
	while (lo <= hi) {
		let m = (lo + hi) >> 1, k = m * 3;
		if (x < t[k]) hi = m - 1;
		else if (x > t[k + 1]) lo = m + 1;
		else return t[k + 2];
	}
	return null;
}
function appPorRed(ip) {
	let i;
	if (index(ip, ':') >= 0) {
		let g = split(ip, ':');            // forma canónica: 8 grupos de 4 cifras
		i = buscarRango(RED6, hex(g[0] + g[1] + g[2] + g[3]));
	} else i = buscarRango(RED4, ip4int(ip));
	return i == null ? null : RED_APPS[i];
}
// Dominio con nombre pero sin firma: se agrupa solo por su dominio base (wttr.in, f-sos.net…).
// Como mucho SITIOS_MAX sitios nuevos al día; pasado eso, «Otros sitios».
const SITIOS_MAX = 300;
let SITIOS = {}, SITIOSN = 0;
function catDe(a) { return APPCAT[a] ?? (index(a ?? '', '.') > 0 ? 'Sitios web' : 'Otros'); }

function cargarFirmas() {
	DOMAPP = {}; APPCAT = {}; PUERTOS = []; CIDRS = []; PATRONES = [];
	for (let f in [CFG.firmas, CFG.extra]) {
		let s = fs.readfile(f);
		if (!s) continue;
		let j;
		try { j = json(s); } catch (e) { log('firmas inválidas en ', f, ': ', e); continue; }
		for (let app, def in j.apps ?? {}) {
			APPCAT[app] = def.c ?? 'Otros';
			for (let d in def.d ?? []) DOMAPP[lc(d)] = app;
			for (let c in def.cidr ?? []) {
				let m = match(c, /^([0-9.]+)\/(\d+)$/);
				if (m) {
					let mask = ((0xffffffff << (32 - +m[2])) & 0xffffffff);
					push(CIDRS, { net: ip4int(m[1]) & mask, mask, app });
				}
			}
		}
		// «empieza por X y termina en Y»: whatsapp-cdn-….fbcdn.net → WhatsApp
		for (let r in j.patrones ?? []) push(PATRONES, { p: lc(r.p), en: map(r.en ?? [], lc), app: r.app });
		for (let r in j.puertos ?? []) {
			let rg = map(split('' + r.p, '-'), x => +x);
			push(PUERTOS, { proto: r.proto ?? 'any', lo: rg[0], hi: rg[1] ?? rg[0], app: r.app, local: !!r.local });
			APPCAT[r.app] ??= r.c ?? 'Otros';
		}
	}
	for (let a, c in { 'Red local': 'Local', 'Servicios internos': 'Local', 'Otros sitios': 'Otros',
		'Sin identificar': 'Otros', 'DNS': 'Sistema', 'Router (LuCI)': 'Administración', 'Router': 'Sistema' })
		APPCAT[a] ??= c;
	for (let i = 0; i < length(RED_APPS); i++) if (RED_APPS[i]) APPCAT[RED_APPS[i]] ??= RED_CATS[i];
	log(length(keys(DOMAPP)), ' dominios, ', length(PUERTOS), ' reglas de puertos');
}

function appPorNombre(n) {
	n = lc(n);
	let l = split(n, '.');
	for (let r in PATRONES) {
		if (substr(l[0], 0, length(r.p)) != r.p) continue;
		for (let e in r.en) if (n == e || substr(n, -(length(e) + 1)) == '.' + e) return r.app;
	}
	for (let i = 0; i < length(l) - 1; i++) {
		let a = DOMAPP[join('.', slice(l, i))];
		if (a) return a;
	}
	return null;
}
// En una conexión entrante el puerto remoto es efímero (al azar): solo cuenta el puerto del
// equipo, que es el servicio al que se conectan. En una saliente cuenta el remoto, y el local
// solo para reglas «local» y fuera del rango efímero (32768+), donde cualquier número es casual.
function appPorPuerto(proto, rp, lp, entrante) {
	for (let r in PUERTOS) {
		if (r.proto != 'any' && r.proto != proto) continue;
		if (entrante) { if (lp >= r.lo && lp <= r.hi) return r.app; continue; }
		if (rp >= r.lo && rp <= r.hi) return r.app;
	}
	if (entrante) return null;
	if (lp < 32768) for (let r in PUERTOS)
		if (r.local && (r.proto == 'any' || r.proto == proto) && lp >= r.lo && lp <= r.hi) return r.app;
	return null;
}
function appPorCidr(ip) {
	if (index(ip, ':') >= 0) return null;
	let n = ip4int(ip);
	for (let r in CIDRS) if ((n & r.mask) == r.net) return r.app;
	return null;
}
const SLD = { com: 1, net: 1, org: 1, gob: 1, gov: 1, edu: 1, co: 1, ac: 1 };
function base(n) {
	let l = split(lc(n), '.');
	let k = length(l);
	if (k <= 2) return lc(n);
	if (length(l[k - 1]) == 2 && SLD[l[k - 2]]) return join('.', slice(l, k - 3));
	return join('.', slice(l, k - 2));
}
function sitioWeb(n) {
	n = lc(n);
	if (index(n, '.') <= 0 || match(n, /^[0-9.]+$/) || index(n, ':') >= 0 || match(n, /\.(arpa|local|lan|home)$/)) return null;
	let b = base(n);
	if (!SITIOS[b]) {
		if (SITIOSN >= SITIOS_MAX) return null;
		SITIOS[b] = true; SITIOSN++;
	}
	return b;
}

// ---------- nombres de los clientes ----------
let NOMBRES = {}, IPMAC = {}, NOMBRES_FIJOS = {};
const ARRANQUE = time();

// ---------- ajustes del usuario: /etc/flujos/ajustes.json (solo se escribe al cambiar algo) ----------
const AJUSTES = '/etc/flujos/ajustes.json';
const AV_DEF = { ntfy: '', tg_token: '', tg_chat: '', nuevo_equipo: true, dns_externo: false,
	vigilados: true, app_nueva: false, consumo_gb_hora: 0 };
let AJ = { alias: {}, vigilados: {}, reglas: [], avisos: {} };
function cargarAjustes() {
	let j = null, s = fs.readfile(AJUSTES);
	if (s) try { j = json(s); } catch (e) { log('ajustes.json inválido, se ignora: ', e); }
	let obj = (x) => type(x) == 'object' ? x : {};
	AJ = { alias: obj(j?.alias), vigilados: obj(j?.vigilados), reglas: type(j?.reglas) == 'array' ? j.reglas : [], avisos: obj(j?.avisos) };
}
function guardarAjustes() {
	let tmp = AJUSTES + '.tmp';
	fs.mkdir('/etc/flujos');
	if (!fs.writefile(tmp, sprintf('%J\n', AJ))) return false;
	return !!fs.rename(tmp, AJUSTES);
}
function av(k) { return AJ.avisos[k] ?? AV_DEF[k]; }

function cargarNombres() {
	NOMBRES = {}; NOMBRES_FIJOS = {};
	uci.load('dhcp');
	uci.foreach('dhcp', 'host', (s) => {
		if (!s.name) return;
		for (let m in lista(s.mac ?? '')) if (m != '') { NOMBRES[lc(m)] = s.name; NOMBRES_FIJOS[lc(m)] = true; }
	});
	let l = fs.readfile('/tmp/dhcp.leases') ?? '';
	for (let line in split(l, '\n')) {
		let f = split(line, ' ');
		if (length(f) >= 4 && f[3] != '*') NOMBRES[lc(f[1])] ??= f[3];
	}
}
function cargarVecinos() {
	let p = fs.popen('ip neigh show 2>/dev/null', 'r');
	let l;
	while ((l = p.read('line')) != null && length(l)) {
		let m = match(l, /^(\S+) dev \S+ lladdr ([0-9a-f:]{17})/);
		if (m) IPMAC[canon(m[1])] = m[2];
	}
	p.close();
}

// ---------- estado en memoria ----------
let ST = {
	inicio: time(),
	clientes: {},   // ck -> {nombre, mac, ip, primero, ultimo, sub, baj, apps:{app:{sub,baj,con,primero,ultimo,doms:{}}}}
	linea: [],      // [{t, apps:{app:bytes}, cli:{ck:bytes}}]
	sinclasif: {},  // nombre/IP -> {bytes, clientes:{ck:1}, ultimo, tipo}
	eventos: [],
};
let DNS = {}, DNSN = 0;        // "cliente|ip" y "ip" -> {n:[nombres], e:expira}
let SNI = {};                  // "cliente|ip" -> {n, e}
let FLUJOS = {};               // clave conntrack -> estado
let RONDA = 0;
const GRACIA = 6;
const DEBIL = { 'QUIC (sin nombre)': 1, 'HTTPS (sin nombre)': 1, 'HTTP (sin nombre)': 1, 'Sin identificar': 1 };
// Memoria de IPs: nombre visto por DNS/SNI para cada IP, se recuerda 7 días
// aunque caduque el DNS (las cachés de Google/Meta dentro del operador siempre sirven lo mismo).
let MEMO = {}, MEMON = 0;
const MEMO_MAX = 20000, MEMO_VIDA = 7 * 86400;
// DNS inverso (PTR) de IPs que quedaron sin nombre: { n: nombre|null, app, e: caduca }
let PTR = {}, PTRN = 0, COLA = [], ENCOLA = {};
const PTR_MAX = 20000;
let PTRT = null, PTRHIJO = 0;
// nivel de memoria: 'normal' | 'alerta' | 'critico'
let NIVEL = 'normal', MEM = { total: 0, disp: 0, libre: 100, propio: 0 }, CAMBIOS_NIVEL = [];
// límites de crecimiento (se reducen en alerta/crítico)
let LIM = { dns: 40000, memo: 20000, ptr: 20000 };
let CAPT = {};                 // iface -> {pid, paquetes, dns, sni, desde}

function guardarDNS(c, ips, nombres, ttl) {
	let e = time() + (ttl < 900 ? 900 : (ttl > 7200 ? 7200 : ttl));
	for (let ip in ips) {
		let v = { n: nombres, e };
		let k = c + '|' + ip;
		// sin sitio (memoria baja): solo se actualizan entradas que ya existen
		if (!(ip in DNS)) { if (DNSN >= LIM.dns) continue; DNSN++; }
		DNS[ip] = v;
		if (!(k in DNS)) { if (DNSN >= LIM.dns) continue; DNSN++; }
		DNS[k] = v;
	}
}
function purgar() {
	let t = time();
	for (let k, v in DNS) if (v.e < t) { delete DNS[k]; DNSN--; }
	for (let k, v in SNI) if (v.e < t) delete SNI[k];
	if (DNSN > DNS_MAX) { DNS = {}; DNSN = 0; log('tabla DNS llena, vaciada'); }
	for (let k, v in MEMO) if (v.t < t - MEMO_VIDA) { delete MEMO[k]; MEMON--; }
	if (MEMON > MEMO_MAX) {   // quedarse con la mitad más reciente
		let ks = sort(keys(MEMO), (a, b) => MEMO[b].t - MEMO[a].t);
		for (let i = MEMO_MAX / 2; i < length(ks); i++) delete MEMO[ks[i]];
		MEMON = length(keys(MEMO));
	}
	for (let k, v in PTR) if (v.e < t) { delete PTR[k]; PTRN--; }
	// IPs de «Sin clasificar» que aún no tienen PTR (p. ej. tras vaciar la caché): pedirlo
	if (NIVEL == 'normal')
		for (let k, v in ST.sinclasif) {
			let ip = v.ip ?? k;
			if (v.tipo == 'ip' && !(ip in PTR) && !ENCOLA[ip] && length(COLA) < 500 && PTRN < LIM.ptr && !esPrivada(ip) && !esLan(ip)) {
				ENCOLA[ip] = true; push(COLA, ip);
			}
		}
	if (PTRN > PTR_MAX) { PTR = {}; PTRN = 0; }
	let lim = t - CFG.retencion;
	for (let ck, c in ST.clientes) {
		for (let a, x in c.apps) if (x.ultimo < lim) delete c.apps[a];
		if (!length(keys(c.apps)) && c.ultimo < lim) delete ST.clientes[ck];
	}
}

// ---------- protección de memoria ----------
function leerMeminfo() {
	let m = {};
	for (let l in split(fs.readfile('/proc/meminfo') ?? '', '\n')) {
		let x = match(l, /^(\w+):\s+(\d+)/);
		if (x) m[x[1]] = +x[2];
	}
	return m;
}
function rss(pid) {
	if (!(pid > 0)) return 0;
	let x = match(fs.readfile('/proc/' + pid + '/status') ?? '', /VmRSS:\s+(\d+)/);
	return x ? +x[1] : 0;
}
// memoria de todos los procesos del servicio (principal, hijos y tcpdump), en kB
function memoriaPropia() {
	let t = rss(YO) + rss(PTRHIJO);
	for (let i, c in CAPT) t += rss(c.hijo) + rss(c.pid);
	return t;
}
// se queda con las n entradas con mayor valor de «campo» (o del propio valor si campo es null)
function conservar(obj, n, campo) {
	let ks = keys(obj);
	if (length(ks) <= n) return obj;
	let v = (k) => campo ? (obj[k][campo] ?? 0) : (obj[k] ?? 0);
	ks = sort(ks, (a, b) => v(b) - v(a));
	let r = {};
	for (let i = 0; i < n; i++) r[ks[i]] = obj[ks[i]];
	return r;
}
function recortar(fuerte) {
	if (fuerte) {
		DNS = {}; SNI = {}; PTR = {}; COLA = []; ENCOLA = {};
		MEMO = conservar(MEMO, 2000, 't');
		if (length(ST.linea) > 72) ST.linea = slice(ST.linea, -72);            // últimas 6 h
	} else {
		DNS = conservar(DNS, int(DNSN / 2), 'e'); SNI = {};
		MEMO = conservar(MEMO, int(MEMON / 2), 't');
		for (let k, v in PTR) if (!v.app) delete PTR[k];
		COLA = []; ENCOLA = {};
	}
	DNSN = length(keys(DNS)); MEMON = length(keys(MEMO)); PTRN = length(keys(PTR));
	let maxEv = fuerte ? 50 : 100, maxSin = fuerte ? 30 : 100, maxDoms = fuerte ? 5 : 10;
	if (length(ST.eventos) > maxEv) ST.eventos = slice(ST.eventos, -maxEv);
	ST.sinclasif = conservar(ST.sinclasif, maxSin, 'bytes');
	for (let ck, c in ST.clientes) for (let a, x in c.apps) x.doms = conservar(x.doms ?? {}, maxDoms, null);
	gc('collect');
}
function evaluarMemoria() {
	let m = leerMeminfo();
	if (!m.MemTotal) return;
	MEM.total = m.MemTotal;
	MEM.disp = m.MemAvailable ?? (m.MemFree + (m.Cached ?? 0));
	MEM.libre = MEM.disp * 100 / MEM.total;
	MEM.propio = memoriaPropia();
	let min = CFG.ram_minima, propioExcede = MEM.propio > CFG.max_propio * 1024;
	let n;
	if (MEM.libre < min) n = 'critico';
	else if (MEM.libre < min + 5 || propioExcede) n = 'alerta';
	else if (NIVEL != 'normal' && MEM.libre < min + 8) n = 'alerta';   // histéresis: volver a normal con margen
	else n = 'normal';
	if (n == NIVEL) return;
	let antes = NIVEL;
	NIVEL = n;
	log(sprintf('memoria: %s → %s (RAM libre del router %.1f %%, servicio %d kB)', antes, n, MEM.libre, MEM.propio));
	push(CAMBIOS_NIVEL, { t: time(), de: antes, a: n, libre: MEM.libre });
	if (length(CAMBIOS_NIVEL) > 20) CAMBIOS_NIVEL = slice(CAMBIOS_NIVEL, -20);
	// límites de crecimiento de cada nivel
	LIM = n == 'critico' ? { dns: 2000, memo: 2000, ptr: 0 }
		: n == 'alerta' ? { dns: DNS_MAX / 4, memo: MEMO_MAX / 4, ptr: PTR_MAX / 4 }
		: { dns: DNS_MAX, memo: MEMO_MAX, ptr: PTR_MAX };
	if (n == 'critico') {
		recortar(true);
		// pausar las capturas: matar tcpdump; el hijo pregunta y espera mientras dure
		for (let i, c in CAPT) if (c.pid > 0) system(['kill', '' + c.pid]);
		gc('collect');
	} else if (n == 'alerta' && antes == 'normal') {
		recortar(false);
	}
}

function nombreCli(ck) { let c = ST.clientes[ck]; return AJ.alias[ck] ?? (c ? (c.nombre ?? c.ip ?? ck) : ck); }

// ---------- avisos (ntfy / Telegram) ----------
let ENVIOS = [];
function comillas(s) { return "'" + replace('' + s, "'", "'\\''") + "'"; }
function enviar(txt, forzar) {
	let t = time();
	ENVIOS = filter(ENVIOS, x => x > t - 600);
	if (!forzar && length(ENVIOS) >= 10) return false;          // como mucho 10 cada 10 min
	let cmds = [], u = av('ntfy'), tok = av('tg_token'), chat = '' + av('tg_chat');
	if (u && match(u, /^https?:\/\/[A-Za-z0-9._~:\/?#@!$&()*+,;=%-]+$/))
		push(cmds, sprintf("curl -s -m 15 -H 'Title: Zebes Flujos' --data-binary %s %s", comillas(txt), comillas(u)));
	if (tok && match(tok, /^[0-9]+:[A-Za-z0-9_-]+$/) && match(chat, /^-?[0-9]+$/))
		push(cmds, sprintf("curl -s -m 15 -d chat_id=%s --data-urlencode text=%s %s", chat, comillas(txt),
			comillas('https://api.telegram.org/bot' + tok + '/sendMessage')));
	if (!length(cmds)) return false;
	push(ENVIOS, t);
	// en segundo plano y sin heredar los descriptores del servicio
	system('(for i in 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do eval "exec $i>&-"; done; ' +
		join('; ', cmds) + ') >/dev/null 2>&1 </dev/null &');
	return true;
}
// tipo: nuevo_equipo | dns_externo | vigilados | consumo | app_nueva. Un mismo aviso, como mucho una vez al día.
// msg = [formato, …valores]: se guarda así para que la página lo muestre en su idioma
function avisar(tipo, ck, msg, clave) {
	let t = time(), k = tipo + '|' + (clave ?? ck);
	if (ST.avisados[k] && t - ST.avisados[k] < 86400) return;
	ST.avisados[k] = t;
	let args = slice(msg, 1);
	push(ST.avisos, { t, tipo, c: ck, f: msg[0], a: args, txt: sprintf(msg[0], ...args) });
	let txt = sprintf(tr(msg[0]), ...map(args, tr));
	if (length(ST.avisos) > 200) ST.avisos = slice(ST.avisos, -200);
	let activo = tipo == 'consumo' ? av('consumo_gb_hora') > 0 : !!av(tipo);
	if (activo) enviar(txt);
}

// ---------- velocidad actual por cliente (bytes/s de la última ronda + 5 min de historia) ----------
let VEL = {}, VELTOT = { s: 0, b: 0, h: [] };
function actualizarVel(acum) {
	let ts = 0, tb = 0;
	for (let ck in keys(VEL)) acum[ck] ??= [0, 0];
	for (let ck, a in acum) {
		let v = VEL[ck] ??= { s: 0, b: 0, h: [] };
		v.s = int(a[0] / CFG.poll); v.b = int(a[1] / CFG.poll);
		push(v.h, v.s + v.b);
		if (length(v.h) > 30) shift(v.h);
		ts += v.s; tb += v.b;
		let algo = false;
		for (let x in v.h) if (x > 0) { algo = true; break; }
		if (!algo) delete VEL[ck];
	}
	VELTOT.s = ts; VELTOT.b = tb;
	push(VELTOT.h, ts + tb);
	if (length(VELTOT.h) > 30) shift(VELTOT.h);
}

// ---------- fabricante por MAC (tabla comprimida, se consulta solo para equipos nuevos) ----------
const OUI = '/usr/share/flujos/oui.txt.gz';
let FAB = {};
function macAleatoria(mac) { return !!mac && (hex(substr(mac, 1, 1)) & 2) != 0; }
function prefijoMac(mac) { return uc(replace(substr(mac, 0, 8), /:/g, '')); }
function buscarFabricantes() {
	if (!fs.access(OUI)) return;
	let n = 0;
	for (let ck, c in ST.clientes) {
		if (!c.mac || macAleatoria(c.mac)) continue;
		let p = prefijoMac(c.mac);
		if ((p in FAB) || !match(p, /^[0-9A-F]{6}$/)) continue;
		if (n++ >= 4) break;                           // como mucho 4 consultas por minuto
		let h = fs.popen(sprintf("zcat %s | grep -m1 '^%s '", OUI, p), 'r');
		let l = h ? h.read('line') : null;
		if (h) h.close();
		FAB[p] = l ? trim(substr(l, 7)) : '';
	}
}
function fabricante(mac) {
	if (!mac) return null;
	if (macAleatoria(mac)) return 'MAC privada (aleatoria)';
	return FAB[prefijoMac(mac)] || null;
}

// ---------- historial: totales por día (8 días) y por hora cliente×app (26 h, para el PC) ----------
let HOY = null, HORA = 0, CONSUMO = { h: 0, cli: {} };
function fechaLocal(t) { let l = localtime(t); return sprintf('%04d-%02d-%02d', l.year, l.mon, l.mday); }
function marcarTiempo() {
	let t = time();
	let hoy = fechaLocal(t);
	if (hoy != HOY) { SITIOS = {}; SITIOSN = 0; }
	HOY = hoy;
	HORA = t - t % 3600;
	if (CONSUMO.h != HORA) CONSUMO = { h: HORA, cli: {} };
}
function historiar(f, sub, baj) {
	let d = ST.dias[HOY] ??= { apps: {}, cli: {} };
	let a = d.apps[f.app] ??= [0, 0]; a[0] += sub; a[1] += baj;
	let c = d.cli[f.ck] ??= [0, 0]; c[0] += sub; c[1] += baj;
	let h = ST.horas['' + HORA] ??= {};
	let x = h[f.ck + '\t' + f.app] ??= [0, 0]; x[0] += sub; x[1] += baj;
	let um = av('consumo_gb_hora');
	if (um > 0 && f.ck != 'router') {
		let antes = CONSUMO.cli[f.ck] ?? 0, ahora = antes + sub + baj, lim = um * 1073741824;
		CONSUMO.cli[f.ck] = ahora;
		if (antes < lim && ahora >= lim)
			avisar('consumo', f.ck, [_t('%s lleva más de %s GB en la última hora'), nombreCli(f.ck), sprintf('%g', um)], f.ck + '|' + HORA);
	}
}
function purgarHistorial() {
	let ds = sort(keys(ST.dias));
	for (let i = 0; i < length(ds) - 8; i++) delete ST.dias[ds[i]];
	let lim = time() - 26 * 3600;
	for (let h in keys(ST.horas)) if (+h < lim) delete ST.horas[h];
	let t = time();
	for (let k, v in ST.avisados) if (t - v > 86400) delete ST.avisados[k];
}

// ---------- revisión de cada conexión nueva: DNS propio y equipos vigilados ----------
const DOH = {};
for (let n in ['dns.google', 'dns.google.com', 'cloudflare-dns.com', 'mozilla.cloudflare-dns.com', 'chrome.cloudflare-dns.com',
	'one.one.one.one', '1dot1dot1dot1.cloudflare-dns.com', 'security.cloudflare-dns.com', 'family.cloudflare-dns.com',
	'dns.quad9.net', 'dns9.quad9.net', 'dns10.quad9.net', 'dns11.quad9.net', 'doh.opendns.com', 'dns.nextdns.io',
	'dns.adguard-dns.com', 'dns.adguard.com', 'doh.cleanbrowsing.org', 'dns.mullvad.net', 'doh.dns.sb',
	'dns.controld.com', 'freedns.controld.com', 'doh.libredns.gr', 'dns.alidns.com', 'doh.pub'])
	DOH[n] = true;
const DOH_IP = {};
for (let i in ['8.8.8.8', '8.8.4.4', '1.1.1.1', '1.0.0.1', '1.1.1.2', '1.0.0.2', '1.1.1.3', '1.0.0.3', '9.9.9.9',
	'149.112.112.112', '9.9.9.10', '9.9.9.11', '208.67.222.222', '208.67.220.220', '94.140.14.14', '94.140.15.15',
	'76.76.2.0', '76.76.10.0', '45.90.28.0', '45.90.30.0', '2001:4860:4860::8888', '2001:4860:4860::8844',
	'2606:4700:4700::1111', '2606:4700:4700::1001', '2620:fe::fe', '2620:fe::9'])
	DOH_IP[canon(i)] = true;
function esPublica(ip) { return !esPrivada(ip) && !esLan(ip) && !esDifusion(ip) && !PROPIAS[ip]; }
function revisar(f) {
	if (f.ck == 'router') return;
	let c = ST.clientes[f.ck];
	if (!c) return;
	let pub = esPublica(f.r), dest = f.dom ?? mostrarIP(f.r);
	if (!f.entrante && pub) {
		let tipo = null;
		if (f.rp == 853) tipo = _t('DNS cifrado (DoT)');
		else if (f.rp == 53) tipo = _t('DNS directo');
		else if ((f.rp == 443 || f.rp == 8443) && (DOH_IP[f.r] || (f.dom && DOH[f.dom]))) tipo = _t('DNS por HTTPS (DoH)');
		if (tipo) {
			c.dnsext = { tipo, dest, t: time() };
			avisar('dns_externo', f.ck, [_t('%s usa su propio DNS (%s → %s), sin pasar por el router'), nombreCli(f.ck), tipo, dest], f.ck + '|' + tipo);
		}
	}
	if (AJ.vigilados[f.ck] && pub) {
		let txt = f.entrante
			? [_t('Acceso desde internet a %s (puerto %s) desde %s'), nombreCli(f.ck), '' + f.lp, mostrarIP(f.r)]
			: [_t('%s (vigilado) se conectó a internet: %s %s/%s'), nombreCli(f.ck), dest, f.p, '' + f.rp];
		c.vigsal = { t: time(), dest: f.entrante ? '⇠ ' + mostrarIP(f.r) : dest };
		avisar('vigilados', f.ck, txt, f.ck + '|' + (f.entrante ? 'in|' + f.lp : f.r));
	}
}

function cliente(ip) {
	let mac = IPMAC[ip];
	let ck = mac ?? ip;
	let c = ST.clientes[ck];
	let nuevo = false;
	if (!c) {
		c = ST.clientes[ck] = { nombre: null, mac, ip: mostrarIP(ip), primero: time(), ultimo: time(), sub: 0, baj: 0, apps: {} };
		nuevo = true;
	}
	c.nombre = (mac && NOMBRES[mac]) ?? c.nombre;
	// equipo nunca visto: avisar (no durante los primeros 10 min tras arrancar, ni para MAC estáticas del DHCP)
	if (nuevo && mac && !ST.conocidos[mac]) {
		ST.conocidos[mac] = time();
		if (time() - ARRANQUE > 600 && !NOMBRES_FIJOS[mac])
			avisar('nuevo_equipo', ck, [macAleatoria(mac) ? _t('Equipo nuevo en la red: %s (%s, %s, MAC privada)') : _t('Equipo nuevo en la red: %s (%s, %s)'),
				c.nombre ?? _t('sin nombre'), c.ip, mac], mac);
	}
	if (index(ip, ':') < 0) c.ip = ip;
	return ck;
}

function bucketActual() {
	let t = time() - time() % BUCKET;
	let n = length(ST.linea);
	if (!n || ST.linea[n - 1].t != t) {
		push(ST.linea, { t, apps: {}, cli: {} });
		if (length(ST.linea) > NBUCKETS) ST.linea = slice(ST.linea, -NBUCKETS);
	}
	return ST.linea[length(ST.linea) - 1];
}

function acreditar(f, sub, baj) {
	if (sub + baj == 0) return;
	let t = time();
	let c = ST.clientes[f.ck];
	if (!c) {
		if (f.ck == 'router') return;
		f.ck = cliente(f.ci);
		c = ST.clientes[f.ck];
	}
	c.sub += sub; c.baj += baj; c.ultimo = t;
	let a = c.apps[f.app];
	if (!a) {
		a = c.apps[f.app] = { sub: 0, baj: 0, con: 0, primero: t, ultimo: t, doms: {} };
		push(ST.eventos, { t, c: f.ck, app: f.app, dom: f.dom });
		if (length(ST.eventos) > EVENTOS_MAX) ST.eventos = slice(ST.eventos, -EVENTOS_MAX);
		if (av('app_nueva') && t - ST.inicio > 3600 && f.ck != 'router')
			avisar('app_nueva', f.ck, [_t('%s usó %s por primera vez'), nombreCli(f.ck), f.app], f.ck + '|' + f.app);
	}
	historiar(f, sub, baj);
	if (!f.contado) { a.con++; f.contado = true; }
	a.sub += sub; a.baj += baj; a.ultimo = t;
	if (f.dom) {
		if (!(f.dom in a.doms) && length(keys(a.doms)) >= DOMS_POR_APP) {
			let min = null;
			for (let d, b in a.doms) if (min == null || b < a.doms[min]) min = d;
			delete a.doms[min];
		}
		a.doms[f.dom] = (a.doms[f.dom] ?? 0) + sub + baj;
	}
	let b = bucketActual();
	b.apps[f.app] = (b.apps[f.app] ?? 0) + sub + baj;
	b.cli[f.ck] = (b.cli[f.ck] ?? 0) + sub + baj;
	if (f.app == 'Otros sitios' || DEBIL[f.app]) {
		let k = f.dom ?? mostrarIP(f.r);
		let s = ST.sinclasif[k];
		if (!s) {
			if (length(keys(ST.sinclasif)) >= SIN_CLASIF_MAX) {
				let min = null;
				for (let d, v in ST.sinclasif) if (min == null || v.bytes < ST.sinclasif[min].bytes) min = d;
				delete ST.sinclasif[min];
			}
			s = ST.sinclasif[k] = { bytes: 0, clientes: {}, ultimo: t, tipo: f.dom ? 'dominio' : 'ip', puerto: f.p + '/' + f.rp, ip: f.r };
		}
		s.bytes += sub + baj; s.clientes[f.ck] = 1; s.ultimo = t;
	}
}

// Decide la aplicación de un flujo. Devuelve false si conviene esperar.
function clasificar(f, edad) {
	let nombre = null, nombres = null, fuente = null;
	let s = SNI[f.ci + '|' + f.r];
	let d = DNS[f.ci + '|' + f.r] ?? DNS[f.r];
	if (s) { nombre = s.n; fuente = 'sni'; }
	if (d) { nombres = d.n; if (!nombre) { nombre = d.n[0]; fuente = 'dns'; } }
	if (!nombre && MEMO[f.r]) { nombre = MEMO[f.r].n; nombres = MEMO[f.r].ns; fuente = 'memoria'; MEMO[f.r].t = time(); }
	// el PTR solo se usa si identifica una aplicación (p. ej. 1e100.net → Google);
	// los genéricos del proveedor (…static.isp.example) no aportan nada
	if (!nombre && PTR[f.r]?.app) { nombre = PTR[f.r].n; fuente = 'ptr'; }
	f.fuente = fuente;

	if (PROPIAS[f.r]) {
		f.app = (f.p == 'tcp' && (f.rp == 80 || f.rp == 443)) ? 'Router (LuCI)'
			: (appPorPuerto(f.p, f.rp, f.lp, f.entrante) ?? 'Router');
		APPCAT[f.app] ??= f.app == 'Router (LuCI)' ? 'Administración' : 'Sistema';
		return true;
	}
	let app = null;
	if (nombre) {
		app = appPorNombre(nombre);
		if (!app && nombres) for (let n in nombres) if ((app = appPorNombre(n))) break;
		f.dom = nombre;
	}
	app ??= appPorCidr(f.r);
	if (!app && !nombre && edad < 25 && !f.previo && (f.rp == 443 || f.rp == 80) && !f.entrante)
		return false;                            // probablemente llegue el DNS/SNI
	app ??= appPorPuerto(f.p, f.rp, f.lp, f.entrante);
	// sin firma: un dominio se agrupa por su nombre base; una IP sin nombre, por su proveedor
	if ((!app || DEBIL[app]) && !esPrivada(f.r) && !esLan(f.r) && !esDifusion(f.r)) {
		if (nombre) app = sitioWeb(nombre) ?? app;
		else { let r = appPorRed(f.r); if (r) { app = r; f.fuente = 'red'; } }
	}
	// «HTTPS/QUIC (sin nombre)» es para internet; hacia la red interna es otra cosa
	if (app && DEBIL[app] && (esLan(f.r) || esPrivada(f.r) || esDifusion(f.r))) app = null;
	if (!app) {
		if (esLan(f.r) || esDifusion(f.r)) app = 'Red local';
		else if (esPrivada(f.r)) app = 'Servicios internos';
		else if (nombre) app = 'Otros sitios';
		else app = 'Sin identificar';
	}
	f.app = app;
	// recordar qué nombre tiene esta IP (solo de fuentes directas e IPs de internet)
	if ((fuente == 'sni' || fuente == 'dns') && !esPrivada(f.r) && !esLan(f.r) && ((f.r in MEMO) || MEMON < LIM.memo)) {
		if (!(f.r in MEMO)) MEMON++;
		MEMO[f.r] = { n: nombre, ns: nombres, t: time() };
	}
	// sin nombre y en internet: pedir el DNS inverso (una vez por IP)
	if (NIVEL == 'normal' && PTRN < LIM.ptr && DEBIL[app] && !esPrivada(f.r) && !esLan(f.r) && !(f.r in PTR) && !ENCOLA[f.r] && length(COLA) < 500) {
		ENCOLA[f.r] = true;
		push(COLA, f.r);
	}
	return true;
}

// ---------- bloqueo por aplicación, cliente y horario (nftables) ----------
// Una tabla propia (inet flujos_bloqueo) en la cadena forward: solo afecta al tráfico de los
// clientes hacia fuera, nunca al acceso al router. Sin reglas activas la tabla no existe.
// Las IPs de cada aplicación se aprenden de las respuestas DNS, el SNI y las conexiones ya
// clasificadas; se guardan 6 h desde la última vez que se vieron.
const NFT = '/tmp/flujos-nft';
let BQ = {}, BQN = 0, BQ_FIRMA = '', BQ_TABLA = false, BQ_PEND = [], BQ_T = null, BQ_ERR = null;
const BQ_VIDA = 21600, BQ_MAX = 4000;
function hm(s) { let m = match('' + s, /^([0-9]{1,2}):([0-9]{2})$/); return m ? +m[1] * 60 + +m[2] : null; }
function reglaActiva(r, l) {
	if (r.activa === false) return false;
	let dias = type(r.dias) == 'array' && length(r.dias) ? r.dias : [0, 1, 2, 3, 4, 5, 6];
	let d = hm(r.desde) ?? 0, h = hm(r.hasta) ?? 0, ahora = l.hour * 60 + l.min;
	let hoy = index(dias, l.wday) >= 0, ayer = index(dias, (l.wday + 6) % 7) >= 0;
	if (d == h) return hoy;                       // todo el día
	if (d < h) return hoy && ahora >= d && ahora < h;
	return (ahora >= d && hoy) || (ahora < h && ayer);   // cruza la medianoche
}
function nftEjecutar(txt) {
	fs.writefile(NFT + '.nft', txt);
	let r = system('nft -f ' + NFT + '.nft 2>' + NFT + '.err');
	if (r != 0) { BQ_ERR = trim(fs.readfile(NFT + '.err') ?? '') || ('nft salió con ' + r); log('nftables: ', BQ_ERR); }
	return r == 0;
}
function comillasNft(s) { return '"' + replace('' + s, /[^A-Za-z0-9_-]/g, '') + '"'; }
function volcarPendientes() {
	BQ_T = null;
	if (!BQ_TABLA || !length(BQ_PEND)) { BQ_PEND = []; return; }
	let l = '';
	for (let p in BQ_PEND)
		l += sprintf('add element inet flujos_bloqueo a%d_%d { %s timeout %ds }\n', p[0], index(p[1], ':') >= 0 ? 6 : 4, p[1], BQ_VIDA);
	BQ_PEND = [];
	nftEjecutar(l);
}
function aprenderIP(app, ip, sinPend) {
	let b = BQ[app];
	if (!b || !ip || !esPublica(ip) || appPorCidr(ip) == app) return;
	let t = time(), e = b.ips[ip];
	if (e && e - t > BQ_VIDA - 3600) return;       // ya está y es reciente
	if (!e && length(keys(b.ips)) >= BQ_MAX) return;
	b.ips[ip] = t + BQ_VIDA;
	if (sinPend || !BQ_TABLA) return;
	push(BQ_PEND, [b.n, ip]);
	BQ_T ??= uloop.timer(500, volcarPendientes);   // agrupar: como mucho una llamada a nft cada 0,5 s
}
// prepara las apps con reglas (activas o no, para ir aprendiendo sus IPs)
function prepararBloqueo() {
	let antes = BQ;
	BQ = {};
	let n = 0;
	for (let r in AJ.reglas) if (r.app && !(r.app in BQ)) BQ[r.app] = { n: n++, ips: antes[r.app]?.ips ?? {} };
	BQN = n;
	if (!n) return;
	// sembrar con lo que ya se sabe: tabla DNS, memoria de IPs, PTR y conexiones abiertas
	let t = time();
	for (let k, v in DNS) {
		if (index(k, '|') >= 0) continue;
		for (let nm in v.n) { let a = appPorNombre(nm); if (a) { if (a in BQ) aprenderIP(a, k, true); break; } }
	}
	for (let ip, m in MEMO) { let a = appPorNombre(m.n); if (a in BQ) aprenderIP(a, ip, true); }
	for (let ip, x in PTR) if (x.app in BQ) aprenderIP(x.app, ip, true);
	for (let k, f in FLUJOS) if (f.app in BQ) aprenderIP(f.app, f.r, true);
	BQ_PEND = [];
}
function cidrsDe(app) {
	let c4 = [], c6 = [];
	for (let f in [CFG.firmas, CFG.extra]) {
		let s = fs.readfile(f), j = null;
		if (s) try { j = json(s); } catch (e) {}
		for (let c in j?.apps?.[app]?.cidr ?? []) {
			if (match(c, /^[0-9.]+\/[0-9]+$/)) push(c4, c);
			else if (match(c, /^[0-9a-fA-F:]+\/[0-9]+$/)) push(c6, c);
		}
	}
	return [c4, c6];
}
// aplica las reglas activas ahora mismo; reconstruye la tabla solo si algo cambió
function aplicarBloqueo(forzar) {
	let l = localtime(time()), act = [];
	for (let r in AJ.reglas) if (r.app in BQ && r.cliente && reglaActiva(r, l)) push(act, r);
	let firma = join(';', map(act, r => r.id + '=' + r.cliente + '>' + r.app));
	if (!forzar && firma == BQ_FIRMA) return;
	BQ_FIRMA = firma;
	if (!length(act)) {
		if (BQ_TABLA) nftEjecutar('delete table inet flujos_bloqueo\n');
		BQ_TABLA = false;
		return;
	}
	let t = time(), txt = 'table inet flujos_bloqueo\ndelete table inet flujos_bloqueo\ntable inet flujos_bloqueo {\n';
	let usadas = {};
	for (let r in act) usadas[r.app] = true;
	for (let app in keys(usadas)) {
		let b = BQ[app], e4 = [], e6 = [];
		for (let ip, e in b.ips) {
			if (e <= t) { delete b.ips[ip]; continue; }
			push(index(ip, ':') >= 0 ? e6 : e4, sprintf('%s timeout %ds', ip, e - t));
		}
		let c = cidrsDe(app);
		txt += sprintf('  set a%d_4 { type ipv4_addr; flags timeout;%s }\n', b.n, length(e4) ? ' elements = { ' + join(', ', e4) + ' }' : '');
		txt += sprintf('  set a%d_6 { type ipv6_addr; flags timeout;%s }\n', b.n, length(e6) ? ' elements = { ' + join(', ', e6) + ' }' : '');
		txt += sprintf('  set a%d_4c { type ipv4_addr; flags interval; auto-merge;%s }\n', b.n, length(c[0]) ? ' elements = { ' + join(', ', c[0]) + ' }' : '');
		txt += sprintf('  set a%d_6c { type ipv6_addr; flags interval; auto-merge;%s }\n', b.n, length(c[1]) ? ' elements = { ' + join(', ', c[1]) + ' }' : '');
	}
	txt += '  chain filtro {\n    type filter hook forward priority filter - 5; policy accept;\n';
	for (let r in act) {
		let n = BQ[r.app].n, m = r.cliente;
		if (match(m, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/)) {
			for (let s in ['ip daddr @a%d_4', 'ip daddr @a%d_4c', 'ip6 daddr @a%d_6', 'ip6 daddr @a%d_6c'])
				txt += sprintf('    ether saddr %s %s counter reject comment %s\n', m, sprintf(s, n), comillasNft(r.id));
		} else if (match(m, /^[0-9.]+$/)) {
			for (let s in ['ip daddr @a%d_4', 'ip daddr @a%d_4c'])
				txt += sprintf('    ip saddr %s %s counter reject comment %s\n', m, sprintf(s, n), comillasNft(r.id));
		} else if (match(m, /^[0-9a-f:]+$/)) {
			for (let s in ['ip6 daddr @a%d_6', 'ip6 daddr @a%d_6c'])
				txt += sprintf('    ip6 saddr %s %s counter reject comment %s\n', m, sprintf(s, n), comillasNft(r.id));
		}
	}
	txt += '  }\n}\n';
	BQ_PEND = [];
	if (nftEjecutar(txt)) { BQ_TABLA = true; BQ_ERR = null; }
	else { let e = BQ_ERR; BQ_TABLA = false; BQ_FIRMA = ''; nftEjecutar('table inet flujos_bloqueo\ndelete table inet flujos_bloqueo\n'); BQ_ERR = e; }
}
// paquetes rechazados por regla (contadores de nftables), solo si se piden
function contadoresBloqueo() {
	let r = {};
	if (!BQ_TABLA) return r;
	let p = fs.popen('nft list chain inet flujos_bloqueo filtro 2>/dev/null', 'r');
	let l;
	while (p && (l = p.read('line')) != null && length(l)) {
		let m = match(l, /counter packets ([0-9]+) .*comment "([^"]+)"/);
		if (m) r[m[2]] = (r[m[2]] ?? 0) + +m[1];
	}
	if (p) p.close();
	return r;
}

// ---------- conntrack ----------
function leerConntrack() {
	let txt = fs.readfile('/proc/net/nf_conntrack');
	if (txt == null) return;
	RONDA++;
	let ahora = time(), acum = {};
	marcarTiempo();
	for (let l in split(txt, '\n')) {
		if (!length(l)) continue;
		// Vía rápida (6 veces más barata): la clave es el protocolo + la tupla original tal cual,
		// y los bytes de ida y vuelta se leen por posición. El análisis completo, token a token,
		// solo se hace para las conexiones nuevas.
		let i1 = index(l, 'src=');
		if (i1 < 0) continue;
		let pre = substr(l, 0, i1);
		let proto = index(pre, ' tcp ') >= 0 ? 'tcp' : index(pre, ' udp ') >= 0 ? 'udp'
			: index(pre, ' icmpv6 ') >= 0 ? 'icmpv6' : index(pre, ' icmp ') >= 0 ? 'icmp' : null;
		if (!proto) continue;
		let resto = substr(l, i1), ip = index(resto, ' packets=');
		if (ip < 0) continue;                  // sin contabilidad de bytes (nf_conntrack_acct=0)
		let key = proto + ' ' + substr(resto, 0, ip);
		let f = FLUJOS[key];
		let ob = 0, rb = 0, edad = null;
		if (f) {
			f.visto = RONDA;
			if (f.ignorar) continue;
			let a = index(resto, ' bytes=');
			if (a < 0) continue;
			let r1 = substr(resto, a + 7), sp = index(r1, ' ');
			ob = +substr(r1, 0, sp);
			let b = index(r1, ' bytes=');
			if (b < 0) continue;
			let r2 = substr(r1, b + 7);
			sp = index(r2, ' ');
			rb = +(sp < 0 ? r2 : substr(r2, 0, sp));
		} else {
			let o = {}, r = {}, cur = o, vistos = {};
			for (let t in split(resto, ' ')) {
				let i = index(t, '=');
				if (i < 0) continue;
				let k = substr(t, 0, i);
				if (k == 'delta-time') { edad = +substr(t, i + 1); continue; }
				if (k == 'mark' || k == 'zone' || k == 'use' || k == 'secctx') { cur = null; continue; }
				if (cur == null) continue;
				if (k in vistos && cur == o) { cur = r; vistos = {}; }
				vistos[k] = 1;
				cur[k] = substr(t, i + 1);
			}
			if (!o.src || !r.src) continue;
			ob = +(o.bytes ?? 0); rb = +(r.bytes ?? 0);
			let os = canon(o.src), rs = canon(r.src), od = canon(o.dst);
			let ci, rem, rp, lp, entrante = false;
			if (esLan(os) && !PROPIAS[os]) { ci = os; rem = od; rp = +(o.dport ?? 0); lp = +(o.sport ?? 0); }
			else if (esLan(rs) && !PROPIAS[rs]) { ci = rs; rem = os; rp = +(o.sport ?? 0); lp = +(r.sport ?? 0); entrante = true; }
			else if (CFG.router && PROPIAS[os]) { ci = os; rem = od; rp = +(o.dport ?? 0); lp = +(o.sport ?? 0); }
			else { FLUJOS[key] = { ignorar: true, visto: RONDA }; continue; }
			f = FLUJOS[key] = {
				ci, r: rem, rp, lp, p: proto, entrante, t0: ahora, app: null, dom: null,
				ck: PROPIAS[ci] ? 'router' : cliente(ci),
				os: 0, ob: 0, ps: 0, pb: 0, nueva: true,
			};
			if (f.ck == 'router' && !ST.clientes.router)
				ST.clientes.router = { nombre: 'Este router', mac: null, ip: ci, primero: ahora, ultimo: ahora, sub: 0, baj: 0, apps: {} };
			f.visto = RONDA;
		}
		// conexión que ya existía (al arrancar, o que faltó en lecturas anteriores):
		// solo se toma la línea base, para no sumar su historial completo
		if (f.nueva) {
			f.nueva = false;
			if (RONDA == 1 || (edad != null ? edad > CFG.poll + 5 : (ob + rb) > 2000000)) {
				f.os = ob; f.ob = rb; f.vel = 0; f.previo = true;
			}
		}
		let dsub = f.entrante ? rb - f.ob : ob - f.os;
		let dbaj = f.entrante ? ob - f.os : rb - f.ob;
		if (dsub < 0) dsub = f.entrante ? rb : ob;   // entrada reutilizada
		if (dbaj < 0) dbaj = f.entrante ? ob : rb;
		f.os = ob; f.ob = rb;
		f.vel = (dsub + dbaj) / CFG.poll;
		if (dsub + dbaj > 0) { let v = acum[f.ck] ??= [0, 0]; v[0] += dsub; v[1] += dbaj; }
		// una conexión «sin nombre» se reclasifica si luego aparece su DNS o SNI
		if (f.app && DEBIL[f.app] && (((f.ci + '|' + f.r) in SNI) || ((f.ci + '|' + f.r) in DNS) || (f.r in DNS) ||
		    (f.r in MEMO) || PTR[f.r]?.app)) {
			f.app = null; f.contado = false;
		}
		if (!f.app && !clasificar(f, ahora - f.t0)) { f.ps += dsub; f.pb += dbaj; continue; }
		if (!f.revisado) { f.revisado = true; revisar(f); if (BQN) aprenderIP(f.app, f.r); }
		acreditar(f, dsub + f.ps, dbaj + f.pb);
		f.ps = f.pb = 0;
	}
	// /proc/net/nf_conntrack no es atómico: una entrada puede faltar en una
	// lectura y volver en la siguiente. Solo se olvida tras GRACIA rondas.
	let viejos = [];
	for (let k, f in FLUJOS) if (RONDA - f.visto >= GRACIA) push(viejos, k);
	for (let k in viejos) {
		let f = FLUJOS[k];
		if (!f.ignorar && !f.app) { clasificar(f, 999); acreditar(f, f.ps, f.pb); }
		delete FLUJOS[k];
	}
	actualizarVel(acum);
}

// ---------- captura (proceso hijo por interfaz) ----------
const FILTRO = '(udp src port 53) or (tcp dst port 443 and (tcp[((tcp[12:1] & 0xf0) >> 2):1] = 0x16))';

function ipDe(b, o, v6) {
	if (!v6) return b[o] + '.' + b[o + 1] + '.' + b[o + 2] + '.' + b[o + 3];
	let g = [];
	for (let i = 0; i < 16; i += 2) push(g, sprintf('%04x', (b[o + i] << 8) | b[o + i + 1]));
	return join(':', g);
}
function nombreDNS(b, o, fin) {
	let partes = [], saltos = 0, sig = null;
	while (o < fin) {
		let n = b[o];
		if (n == 0) { o++; break; }
		if ((n & 0xc0) == 0xc0) {
			if (o + 1 >= fin || ++saltos > 10) return null;
			sig ??= o + 2;
			o = ((n & 0x3f) << 8) | b[o + 1];
			continue;
		}
		if (o + 1 + n > fin) return null;
		let s = '';
		for (let i = 1; i <= n; i++) s += chr(b[o + i]);
		push(partes, s);
		o += 1 + n;
	}
	return [lc(join('.', partes)), sig ?? o];
}
function parsearDNS(b, p, fin) {
	if (fin - p < 12 || !(b[p + 2] & 0x80) || (b[p + 3] & 0x0f)) return null;
	let qd = (b[p + 4] << 8) | b[p + 5], an = (b[p + 6] << 8) | b[p + 7];
	if (qd != 1 || an == 0) return null;
	let msg = slice(b, p, fin), o = 12, n = length(msg);
	let q = nombreDNS(msg, o, n);
	if (!q) return null;
	o = q[1] + 4;
	let nombres = [q[0]], ips = [], ttl = 0;
	for (let i = 0; i < an && o < n; i++) {
		let r = nombreDNS(msg, o, n);
		if (!r || r[1] + 10 > n) break;
		o = r[1];
		let tipo = (msg[o] << 8) | msg[o + 1];
		let t = (msg[o + 4] << 24) | (msg[o + 5] << 16) | (msg[o + 6] << 8) | msg[o + 7];
		let len = (msg[o + 8] << 8) | msg[o + 9];
		o += 10;
		if (o + len > n) break;
		if (tipo == 1 && len == 4) { push(ips, ipDe(msg, o, false)); ttl = t; }
		else if (tipo == 28 && len == 16) { push(ips, ipDe(msg, o, true)); ttl = t; }
		else if (tipo == 5) { let c = nombreDNS(msg, o, n); if (c) push(nombres, c[0]); }
		o += len;
	}
	return length(ips) ? { nombres, ips, ttl } : null;
}
function parsearSNI(b, p, fin) {
	if (fin - p < 50 || b[p] != 0x16 || b[p + 5] != 0x01) return null;
	let o = p + 9 + 2 + 32;                      // cabeceras + versión + random
	if (o >= fin) return null;
	o += 1 + b[o];                               // session id
	if (o + 2 > fin) return null;
	o += 2 + ((b[o] << 8) | b[o + 1]);           // cipher suites
	if (o + 1 > fin) return null;
	o += 1 + b[o];                               // compresión
	if (o + 2 > fin) return null;
	let ext_fin = o + 2 + ((b[o] << 8) | b[o + 1]);
	o += 2;
	if (ext_fin > fin) ext_fin = fin;            // ClientHello partido en varios segmentos
	while (o + 4 <= ext_fin) {
		let tipo = (b[o] << 8) | b[o + 1], len = (b[o + 2] << 8) | b[o + 3];
		o += 4;
		if (tipo == 0 && o + 5 <= ext_fin) {
			let nl = (b[o + 3] << 8) | b[o + 4];
			if (b[o + 2] != 0 || o + 5 + nl > fin) return null;
			let s = '';
			for (let i = 0; i < nl; i++) s += chr(b[o + 5 + i]);
			return lc(s);
		}
		o += len;
	}
	return null;
}
function analizarPaquete(b) {
	let n = length(b);
	if (n < 20) return null;
	let v = b[0] >> 4, v6 = v == 6, off, proto, src, dst;
	if (v == 4) { off = (b[0] & 15) * 4; proto = b[9]; src = ipDe(b, 12, false); dst = ipDe(b, 16, false); }
	else if (v6 && n >= 40) { off = 40; proto = b[6]; src = ipDe(b, 8, true); dst = ipDe(b, 24, true); }
	else return null;
	if (proto == 17 && n >= off + 8) {
		let d = parsearDNS(b, off + 8, n);
		return d ? { t: 'd', c: dst, ips: d.ips, n: d.nombres, ttl: d.ttl } : null;
	}
	if (proto == 6 && n >= off + 20) {
		let s = parsearSNI(b, off + ((b[off + 12] >> 4) * 4), n);
		return s ? { t: 's', c: src, r: dst, n: s } : null;
	}
	return null;
}

function vivo(pid) { return fs.access('/proc/' + pid); }

function tareaCaptura(iface, padre) {
	return function(pipe) {
		let yo = +fs.readlink('/proc/self');
		while (vivo(padre)) {
			// memoria baja en el router: no capturar hasta que se recupere
			if (pipe.receive()?.pausa) { system(['sleep', '5']); continue; }
			let p = fs.popen(sprintf("echo $$; exec tcpdump -l -n -x -s 1600 -B 512 -i '%s' '%s' 2>/dev/null", iface, FILTRO), 'r');
			let l = p ? p.read('line') : null;
			if (l != null && length(l)) {
				pipe.send({ t: 'pid', pid: +trim(l), hijo: yo });
				let b = [], total = 0;
				let fin = () => {
					if (length(b) >= 20) {
						let m = analizarPaquete(b);
						if (m) pipe.send(m);
					}
					b = [];
				};
				while ((l = p.read('line')) != null && length(l)) {
					if (substr(l, 0, 1) != '\t') { fin(); total = 0; continue; }
					let m = match(l, /^\t0x[0-9a-f]+:\s+(.*)$/);
					if (!m) continue;
					for (let w in split(trim(m[1]), ' ')) {
						if (length(w) >= 2) push(b, hex(substr(w, 0, 2)));
						if (length(w) == 4) push(b, hex(substr(w, 2, 2)));
					}
					// paquete completo: no esperar al siguiente para procesarlo
					if (!total && length(b) >= 6) total = (b[0] >> 4) == 6 ? 40 + ((b[4] << 8) | b[5]) : ((b[2] << 8) | b[3]);
					if (total && length(b) >= (total > 1586 ? 1586 : total)) { fin(); total = -1; }
				}
			}
			if (p) p.close();
			// tcpdump terminó (interfaz caída, etc.): avisar y reintentar en 30 s
			pipe.send({ t: 'caida' });
			if (pipe.receive()?.pausa) continue;          // la paró el padre por memoria: sin espera
			for (let i = 0; i < 30 && vivo(padre); i++) system(['sleep', '1']);
		}
		return { fin: true };
	};
}

// QUIC (HTTP/3): un programa aparte descifra el primer paquete de cada conexión
// (su clave es pública, RFC 9001) y saca el nombre del sitio. Un filtro del kernel
// solo le pasa esos paquetes iniciales.
const QUICSNI = '/usr/libexec/flujos/quicsni';
function tareaQuic(ifaces, padre) {
	return function(pipe) {
		let yo = +fs.readlink('/proc/self');
		while (vivo(padre)) {
			if (pipe.receive()?.pausa) { system(['sleep', '5']); continue; }
			let p = fs.popen(sprintf("echo $$; exec %s %s 2>/dev/null", QUICSNI, join(' ', map(ifaces, i => "'" + i + "'"))), 'r');
			let l = p ? p.read('line') : null;
			if (l != null && length(l)) {
				pipe.send({ t: 'pid', pid: +trim(l), hijo: yo });
				while ((l = p.read('line')) != null && length(l)) {
					let m = match(l, /^s ([0-9a-fA-F.:]+) ([0-9a-fA-F.:]+) ([a-z0-9._-]+)\n?$/);
					if (m) pipe.send({ t: 's', c: m[1], r: m[2], n: m[3] });
				}
			}
			if (p) p.close();
			pipe.send({ t: 'caida' });
			if (pipe.receive()?.pausa) continue;
			for (let i = 0; i < 30 && vivo(padre); i++) system(['sleep', '1']);
		}
		return { fin: true };
	};
}

function arrancarCaptura(iface, tarea) {
	CAPT[iface] = { pid: 0, hijo: 0, dns: 0, sni: 0, desde: time(), activa: false };
	CAPT[iface].tarea = uloop.task(tarea ?? tareaCaptura(iface, YO), (m) => {
		let c = CAPT[iface];
		if (m.t == 'd') {
			c.dns++;
			let ips = map(m.ips, canon);
			guardarDNS(canon(m.c), ips, m.n, m.ttl);
			if (BQN) for (let n in m.n) { let a = appPorNombre(n); if (a) { if (a in BQ) for (let ip in ips) aprenderIP(a, ip); break; } }
		}
		else if (m.t == 's') {
			c.sni++;
			let r = canon(m.r);
			SNI[canon(m.c) + '|' + r] = { n: m.n, e: time() + 3600 };
			if (BQN) { let a = appPorNombre(m.n); if (a in BQ) aprenderIP(a, r); }
		}
		else if (m.t == 'pid') { c.pid = m.pid; c.hijo = m.hijo; c.activa = true; c.desde = time(); }
		else if (m.t == 'caida') {
			c.activa = false; c.pid = 0;
			if (NIVEL != 'critico') log('captura en ', iface, ' detenida, reintento en 30 s');
		}
	}, () => ({ pausa: NIVEL == 'critico' }));
}

// DNS inverso en un proceso hijo: pide IPs al padre y responde con el nombre.
// Así una consulta lenta nunca bloquea al servicio.
function tareaPTR(padre) {
	return function(pipe) {
		while (vivo(padre)) {
			let ip = pipe.receive();
			if (!ip || !match(ip, /^[0-9a-f.:]+$/)) { system(['sleep', '2']); continue; }
			let p = fs.popen(sprintf("nslookup '%s' 127.0.0.1 2>/dev/null", ip), 'r');
			let out = p ? (p.read('all') ?? '') : '';
			if (p) p.close();
			let m = match(out, /name = ([^ \t\n]+)/);
			pipe.send({ t: 'ptr', ip, n: m ? replace(lc(m[1]), /\.$/, '') : null, hijo: +fs.readlink('/proc/self') });
			system(['sleep', '1']);            // ritmo suave: como mucho una consulta por segundo
		}
		return { fin: true };
	};
}

function arrancarPTR() {
	PTRT = uloop.task(tareaPTR(YO), (m) => {
		if (m.t != 'ptr') return;
		PTRHIJO = m.hijo;
		delete ENCOLA[m.ip];
		if (!(m.ip in PTR)) PTRN++;
		let app = m.n ? appPorNombre(m.n) : null;
		// con nombre útil se recuerda 7 días; sin nombre, 1 día
		PTR[m.ip] = { n: m.n, app, e: time() + (app ? MEMO_VIDA : 86400) };
		if (app) {
			// las conexiones ya contadas como «sin nombre» se reclasifican en la próxima lectura
			for (let k, f in FLUJOS) if (f.r == m.ip && (DEBIL[f.app] || f.app == 'Otros sitios')) { f.app = null; f.contado = false; }
			for (let k in keys(ST.sinclasif)) if ((ST.sinclasif[k].ip ?? canon(k)) == m.ip) delete ST.sinclasif[k];
		}
	}, () => shift(COLA));
}

// Restos de una instancia anterior que murió sin limpiar (p. ej. SIGKILL):
// sus hijos conservarían la conexión ubus y el nombre «flujos».
// /proc/PID/cmdline separa los argumentos con NUL; las regex de ucode cortan en
// el primer NUL, así que se convierte byte a byte.
function cmdline(pid) {
	let raw = fs.readfile('/proc/' + pid + '/cmdline');
	if (!raw) return null;
	let s = '';
	for (let i = 0; i < length(raw); i++) { let c = ord(raw, i); s += (c == 0) ? ' ' : chr(c); }
	return s;
}
const PROPIO = '/usr/bin/ucode /usr/share/flujos/flujosd.uc ';
function limpiarRestos() {
	let n = 0;
	for (let d in fs.lsdir('/proc') ?? []) {
		if (!match(d, /^[0-9]+$/) || +d == YO) continue;
		let cmd = cmdline(d);
		if (!cmd) continue;
		// solo procesos que EMPIEZAN por nuestro comando (no shells que lo mencionen)
		if (substr(cmd, 0, length(PROPIO)) == PROPIO ||
		    (substr(cmd, 0, 8) == 'tcpdump ' && index(cmd, 'tcp[12:1] & 0xf0') >= 0) ||
		    substr(cmd, 0, length(QUICSNI) + 1) == QUICSNI + ' ') {
			system(['kill', '-9', d]);
			n++;
		}
	}
	if (n) log('eliminados ', n, ' procesos de una instancia anterior');
}

// ---------- copia de seguridad (RAM; flash solo si se configuró) ----------
function volcar(destino) {
	if (!destino) return;
	let tmp = destino + '.nuevo';
	let o = { v: 1, guardado: time(), st: ST };
	if (destino == CFG.ram && DNSN < 20000) { o.dns = DNS; o.sni = SNI; }
	if (destino == CFG.ram) { o.memo = MEMO; o.ptr = PTR; o.fab = FAB; }
	if (fs.writefile(tmp, sprintf('%J', o)) != null) fs.rename(tmp, destino);
}
function restaurar() {
	for (let f in [CFG.ram, CFG.flash]) {
		if (!f) continue;
		let s = fs.readfile(f);
		if (!s) continue;
		try {
			let j = json(s);
			if (j.v == 1 && j.st && j.st.clientes) {
				ST = j.st;
				if (type(j.dns) == 'object') { DNS = j.dns; DNSN = length(keys(DNS)); }
				if (type(j.sni) == 'object') SNI = j.sni;
				if (type(j.memo) == 'object') { MEMO = j.memo; MEMON = length(keys(MEMO)); }
				if (type(j.ptr) == 'object') { PTR = j.ptr; PTRN = length(keys(PTR)); }
				if (type(j.fab) == 'object') FAB = j.fab;
				log('estado restaurado desde ', f, ' (', DNSN, ' nombres DNS, ', MEMON, ' IPs recordadas, ', PTRN, ' PTR)');
				return;
			}
		} catch (e) {}
	}
}

// ---------- consultas ubus ----------
function porBytes(a, b) { return (b.sub + b.baj) - (a.sub + a.baj); }
function topDoms(d, n) {
	let l = map(keys(d), k => ({ d: k, b: d[k] }));
	l = sort(l, (a, b) => b.b - a.b);
	return slice(l, 0, n);
}

function qApps() {
	let A = {};
	for (let ck, c in ST.clientes) for (let a, x in c.apps) {
		let t = A[a] ??= { app: a, cat: catDe(a), sub: 0, baj: 0, con: 0, primero: x.primero, ultimo: 0, clientes: [] };
		t.sub += x.sub; t.baj += x.baj; t.con += x.con;
		if (x.ultimo > t.ultimo) t.ultimo = x.ultimo;
		if (x.primero < t.primero) t.primero = x.primero;
		push(t.clientes, { id: ck, nombre: nombreCli(ck), sub: x.sub, baj: x.baj, ultimo: x.ultimo, primero: x.primero });
	}
	let l = sort(values(A), porBytes);
	for (let t in l) t.clientes = sort(t.clientes, porBytes);
	return l;
}
function qClientes() {
	let l = [];
	for (let ck, c in ST.clientes) {
		let apps = [];
		for (let a, x in c.apps) push(apps, { app: a, cat: catDe(a), sub: x.sub, baj: x.baj, con: x.con, ultimo: x.ultimo, primero: x.primero });
		let v = VEL[ck];
		push(l, { id: ck, nombre: nombreCli(ck), alias: AJ.alias[ck] ?? null, nombre_red: c.nombre, fab: fabricante(c.mac),
			mac: c.mac, ip: c.ip, sub: c.sub, baj: c.baj, primero: c.primero, ultimo: c.ultimo, apps: sort(apps, porBytes),
			vs: v?.s ?? 0, vb: v?.b ?? 0, hv: v?.h ?? [], dnsext: c.dnsext ?? null, vigilado: !!AJ.vigilados[ck], vigsal: c.vigsal ?? null,
			reglas: length(filter(AJ.reglas, r => r.cliente == ck)) });
	}
	return sort(l, porBytes);
}
// Conexiones abiertas agrupadas por cliente + aplicación (p. ej. 300 conexiones de la NVR a
// «Servicios internos» = una fila). Cada grupo lleva sus totales y hasta HIJOS_MAX conexiones.
const HIJOS_MAX = 50, GRUPOS_MAX = 300;
function qActivos() {
	let G = {}, total = 0;
	for (let k, f in FLUJOS) {
		if (f.ignorar || f.visto != RONDA) continue;
		total++;
		let x = { remoto: mostrarIP(f.r), dom: f.dom, puerto: f.entrante ? f.lp : f.rp, fuente: f.fuente, proto: f.p,
			entrante: f.entrante, vel: f.vel ?? 0, sub: f.entrante ? f.ob : f.os, baj: f.entrante ? f.os : f.ob, desde: f.t0 };
		let gk = f.ck + '\t' + (f.app ?? '…');
		let g = G[gk];
		if (!g) g = G[gk] = { id: f.ck, nombre: nombreCli(f.ck), app: f.app ?? '…', cat: catDe(f.app), n: 0, vel: 0, sub: 0, baj: 0,
			desde: x.desde, dests: {}, hijos: [] };
		g.n++; g.vel += x.vel; g.sub += x.sub; g.baj += x.baj;
		if (x.desde < g.desde) g.desde = x.desde;
		let d = x.dom ?? x.remoto;
		g.dests[d] = (g.dests[d] ?? 0) + x.sub + x.baj + 1;
		push(g.hijos, x);
	}
	let l = [];
	for (let gk, g in G) {
		let top = null;
		for (let d, b in g.dests) if (top == null || b > g.dests[top]) top = d;
		g.dest = top; g.ndest = length(keys(g.dests)); delete g.dests;
		if (g.n > 1) g.hijos = slice(sort(g.hijos, (a, b) => (b.vel - a.vel) || ((b.sub + b.baj) - (a.sub + a.baj))), 0, HIJOS_MAX);
		push(l, g);
	}
	l = sort(l, (a, b) => (b.vel - a.vel) || ((b.sub + b.baj) - (a.sub + a.baj)));
	return { total, grupos: length(l), lista: slice(l, 0, GRUPOS_MAX) };
}

let conn = null;

// guardar las referencias: si no, el recolector de basura de ucode las elimina
let VIVOS = [];
// rpcd (LuCI) añade ubus_rpc_session a cada llamada: hay que declararlo o ucode responde «Invalid argument»
const SES = { ubus_rpc_session: '' };
const METODOS = {
	resumen: { args: SES, call: (req) => {
		let sub = 0, baj = 0, napps = {};
		for (let ck, c in ST.clientes) { sub += c.sub; baj += c.baj; for (let a in c.apps) napps[a] = 1; }
		let act = 0;
		for (let k, f in FLUJOS) if (!f.ignorar && f.visto == RONDA) act++;
		return { version: VERSION, inicio: ST.inicio, ahora: time(), intervalo: CFG.poll,
			clientes: length(keys(ST.clientes)), apps: length(keys(napps)), sub, baj, activos: act,
			dns_cache: DNSN, memoria_ips: MEMON, ptr: PTRN, ptr_cola: length(COLA),
			memoria: { nivel: NIVEL, libre_pct: int(MEM.libre * 10) / 10.0, total_kb: MEM.total, disponible_kb: MEM.disp,
				propio_kb: MEM.propio, minima_pct: CFG.ram_minima, max_propio_mb: CFG.max_propio, cambios: CAMBIOS_NIVEL },
			captura: map(keys(CAPT), i => ({ iface: i, activa: CAPT[i].activa, dns: CAPT[i].dns, sni: CAPT[i].sni, desde: CAPT[i].desde })), guardar_flash: CFG.flash != '',
			vel: VELTOT, bloqueo: { reglas: length(AJ.reglas), activas: BQ_TABLA ? length(split(BQ_FIRMA, ';')) : 0, error: BQ_ERR },
			avisos_24h: length(filter(ST.avisos, a => a.t > time() - 86400)) };
	} },
	apps: { args: SES, call: (req) => ({ lista: qApps() }) },
	clientes: { args: SES, call: (req) => ({ lista: qClientes() }) },
	cliente: { args: { id: '', ubus_rpc_session: '' }, call: (req) => {
		let c = ST.clientes[req.args.id];
		if (!c) return { error: _t('no existe') };
		let apps = [];
		for (let a, x in c.apps)
			push(apps, { app: a, cat: catDe(a), sub: x.sub, baj: x.baj, con: x.con, primero: x.primero, ultimo: x.ultimo, doms: topDoms(x.doms, 15) });
		let linea = map(ST.linea, b => ({ t: b.t, b: b.cli[req.args.id] ?? 0 }));
		return { id: req.args.id, nombre: nombreCli(req.args.id), mac: c.mac, ip: c.ip, primero: c.primero, ultimo: c.ultimo, sub: c.sub, baj: c.baj, apps: sort(apps, porBytes), linea };
	} },
	activos: { args: SES, call: (req) => qActivos() },
	linea: { args: SES, call: (req) => ({ bucket: BUCKET, lista: ST.linea }) },
	sinclasificar: { args: SES, call: (req) => {
		let l = [];
		for (let k, v in ST.sinclasif) push(l, { nombre: k, tipo: v.tipo, puerto: v.puerto, bytes: v.bytes, ultimo: v.ultimo, clientes: map(keys(v.clientes), nombreCli),
			// nombre por DNS inverso (aunque no identifique una aplicación, orienta: …static.isp.example)
			ptr: v.tipo == 'ip' ? (PTR[v.ip ?? k]?.n ?? null) : null });
		return { lista: slice(sort(l, (a, b) => b.bytes - a.bytes), 0, 200) };
	} },
	eventos: { args: SES, call: (req) => {
		let l = [];
		for (let i = length(ST.eventos) - 1; i >= 0 && length(l) < 150; i--) {
			let e = ST.eventos[i];
			push(l, { t: e.t, id: e.c, nombre: nombreCli(e.c), app: e.app, cat: catDe(e.app), dom: e.dom });
		}
		return { lista: l };
	} },
	reiniciar: { args: SES, call: (req) => {
		// se conservan los avisos y los equipos conocidos (para no avisar de nuevo por todos)
		ST = { inicio: time(), clientes: {}, linea: [], sinclasif: {}, eventos: [], dias: {}, horas: {},
			avisos: ST.avisos, avisados: ST.avisados, conocidos: ST.conocidos };
		for (let k, f in FLUJOS) f.contado = false;
		if (CFG.ram) fs.unlink(CFG.ram);
		return { ok: true };
	} },
	// ajustar en caliente los umbrales de memoria (no se guarda; para pruebas o ajustes temporales)
	memoria: { args: { minima: 0, max_mb: 0, ubus_rpc_session: '' }, call: (req) => {
		if (req.args.minima > 0 && req.args.minima < 90) CFG.ram_minima = req.args.minima;
		if (req.args.max_mb > 0) CFG.max_propio = req.args.max_mb;
		evaluarMemoria();
		return { nivel: NIVEL, libre_pct: MEM.libre, minima_pct: CFG.ram_minima, max_propio_mb: CFG.max_propio };
	} },
	// ---- historial y exportación ----
	historial: { args: SES, call: (req) => {
		let l = [];
		for (let dia in sort(keys(ST.dias))) {
			let d = ST.dias[dia], s = 0, b = 0, apps = [], cli = [];
			for (let a, x in d.apps) { s += x[0]; b += x[1]; push(apps, { app: a, cat: catDe(a), sub: x[0], baj: x[1] }); }
			for (let ck, x in d.cli) push(cli, { id: ck, nombre: nombreCli(ck), sub: x[0], baj: x[1] });
			push(l, { dia, sub: s, baj: b, apps: slice(sort(apps, porBytes), 0, 12), clientes: slice(sort(cli, porBytes), 0, 12) });
		}
		return { lista: l };
	} },
	exportar: { args: { desde: 0, ubus_rpc_session: '' }, call: (req) => {
		let desde = +(req.args.desde ?? 0), horas = [], vistos = {}, apps = {};
		for (let h in sort(keys(ST.horas))) {
			if (+h < desde) continue;
			let filas = [];
			for (let k, x in ST.horas[h]) {
				let i = index(k, '\t'), ck = substr(k, 0, i), app = substr(k, i + 1);
				push(filas, [ck, app, x[0], x[1]]);
				vistos[ck] = true; apps[app] = catDe(app);
			}
			push(horas, { t: +h, filas });
		}
		let cli = {};
		for (let ck in keys(vistos)) {
			let c = ST.clientes[ck];
			cli[ck] = { nombre: nombreCli(ck), mac: c?.mac ?? null, ip: c?.ip ?? null, fab: fabricante(c?.mac) };
		}
		return { version: VERSION, ahora: time(), horas, clientes: cli, cats: apps };
	} },
	avisos: { args: SES, call: (req) => {
		let l = [];
		for (let i = length(ST.avisos) - 1; i >= 0; i--) { let a = ST.avisos[i]; push(l, { t: a.t, tipo: a.tipo, id: a.c, nombre: nombreCli(a.c), txt: a.txt, f: a.f, a: a.a }); }
		return { lista: l };
	} },
	borrar_avisos: { args: SES, call: (req) => { ST.avisos = []; return { ok: true }; } },
	// ---- ajustes ----
	ajustes: { args: SES, call: (req) => {
		let a = {};
		for (let k in keys(AV_DEF)) a[k] = av(k);
		if (a.tg_token) a.tg_token = '••••' + substr(a.tg_token, -4);   // no devolver el token completo
		let cnt = contadoresBloqueo(), l = localtime(time());
		let reglas = map(AJ.reglas, r => ({ ...r, nombre: nombreCli(r.cliente), ahora: (r.app in BQ) && reglaActiva(r, l), rechazados: cnt[r.id] ?? 0 }));
		let apps = [];
		for (let x, c in APPCAT) push(apps, { app: x, cat: c });
		let extra = null, s = fs.readfile(CFG.extra);
		if (s) try { extra = json(s); } catch (e) {}
		return { avisos: a, reglas, apps: sort(apps, (x, y) => x.app < y.app ? -1 : 1), extra: extra?.apps ?? {}, error_bloqueo: BQ_ERR };
	} },
	alias: { args: { id: '', nombre: '', ubus_rpc_session: '' }, call: (req) => {
		let id = req.args.id ?? '', n = trim(req.args.nombre ?? '');
		if (!length(id) || length(id) > 64 || length(n) > 40) return { error: _t('datos inválidos') };
		if (n == '') delete AJ.alias[id]; else AJ.alias[id] = n;
		return { ok: guardarAjustes() };
	} },
	vigilar: { args: { id: '', si: false, ubus_rpc_session: '' }, call: (req) => {
		let id = req.args.id ?? '';
		if (!length(id) || length(id) > 64) return { error: _t('datos inválidos') };
		if (req.args.si) AJ.vigilados[id] = true; else delete AJ.vigilados[id];
		return { ok: guardarAjustes() };
	} },
	guardar_avisos: { args: { avisos: {}, ubus_rpc_session: '' }, call: (req) => {
		let n = req.args.avisos ?? {};
		for (let k, d in AV_DEF) {
			if (!(k in n)) continue;
			let v = n[k];
			if (k == 'tg_token' && type(v) == 'string' && index(v, '••••') == 0) continue;   // enmascarado: sin cambios
			if (type(d) == 'bool') AJ.avisos[k] = !!v;
			else if (type(d) == 'int') AJ.avisos[k] = (+v >= 0 && +v <= 1000) ? +v : 0;
			else AJ.avisos[k] = substr(trim('' + (v ?? '')), 0, 200);
		}
		return { ok: guardarAjustes() };
	} },
	probar_aviso: { args: SES, call: (req) => ({ ok: enviar(tr(_t('Prueba de avisos de Zebes Flujos: funciona.')), true) }) },
	regla_guardar: { args: { regla: {}, ubus_rpc_session: '' }, call: (req) => {
		let r = req.args.regla ?? {};
		let cli = '' + (r.cliente ?? ''), app = '' + (r.app ?? '');
		if (!match(cli, /^([0-9a-f]{2}(:[0-9a-f]{2}){5}|[0-9.]+|[0-9a-f:]+)$/)) return { error: _t('cliente inválido') };
		if (!(app in APPCAT) || app == 'Red local' || app == 'Servicios internos' || app == 'Router' || app == 'Router (LuCI)')
			return { error: _t('aplicación inválida') };
		if (hm(r.desde ?? '00:00') == null || hm(r.hasta ?? '00:00') == null) return { error: _t('horario inválido (HH:MM)') };
		let dias = filter(type(r.dias) == 'array' ? r.dias : [], d => type(d) == 'int' && d >= 0 && d <= 6);
		let id = match('' + (r.id ?? ''), /^r[0-9a-z]{1,12}$/) ? r.id : sprintf('r%x', time() * 100 + length(AJ.reglas) % 100);
		let nueva = { id, cliente: cli, app, desde: r.desde ?? '00:00', hasta: r.hasta ?? '00:00', dias: length(dias) ? dias : [0, 1, 2, 3, 4, 5, 6], activa: r.activa !== false };
		let i = 0;
		for (; i < length(AJ.reglas); i++) if (AJ.reglas[i].id == id) break;
		if (i < length(AJ.reglas)) AJ.reglas[i] = nueva;
		else { if (length(AJ.reglas) >= 50) return { error: _t('máximo 50 reglas') }; push(AJ.reglas, nueva); }
		let ok = guardarAjustes();
		prepararBloqueo(); aplicarBloqueo(true);
		return { ok, id, error: BQ_ERR };
	} },
	regla_borrar: { args: { id: '', ubus_rpc_session: '' }, call: (req) => {
		AJ.reglas = filter(AJ.reglas, r => r.id != req.args.id);
		let ok = guardarAjustes();
		prepararBloqueo(); aplicarBloqueo(true);
		return { ok };
	} },
	// ---- firmas propias (clasificar desde la página) ----
	asignar: { args: { valor: '', app: '', cat: '', ubus_rpc_session: '' }, call: (req) => {
		let v = lc(trim(req.args.valor ?? '')), app = trim(req.args.app ?? ''), cat = trim(req.args.cat ?? '');
		if (!length(app) || length(app) > 40 || match(app, /["\\<>]/)) return { error: _t('nombre de aplicación inválido') };
		if (length(cat) > 30 || match(cat, /["\\<>]/)) return { error: _t('categoría inválida') };
		let esIP = !!match(v, /^[0-9.]+$/) || (index(v, ':') >= 0 && !!match(v, /^[0-9a-f:]+$/));
		if (!esIP && !match(v, /^[a-z0-9_-]+(\.[a-z0-9_-]+)+$/)) return { error: _t('dominio o IP inválido') };
		let j = null, s = fs.readfile(CFG.extra);
		if (s) try { j = json(s); } catch (e) { return { error: _t('firmas-extra.json no es JSON válido; corrígelo a mano') }; }
		j ??= {};
		j.apps ??= {}; j.puertos ??= [];
		let a = j.apps[app] ??= { c: length(cat) ? cat : catDe(app), d: [] };
		if (length(cat)) a.c = cat;
		if (esIP) {
			let ip = canon(v);
			a.cidr ??= [];
			let c = ip + (index(ip, ':') >= 0 ? '/128' : '/32');
			if (index(a.cidr, c) < 0) push(a.cidr, c);
		} else {
			a.d ??= [];
			if (index(a.d, v) < 0) push(a.d, v);
		}
		fs.mkdir('/etc/flujos');
		let tmp = CFG.extra + '.tmp';
		if (!fs.writefile(tmp, sprintf('%.J\n', j)) || !fs.rename(tmp, CFG.extra)) return { error: _t('no se pudo escribir el archivo de firmas') };
		cargarFirmas();
		// reclasificar las conexiones abiertas que coinciden
		for (let k, f in FLUJOS) {
			if (f.ignorar || !(f.app == 'Otros sitios' || DEBIL[f.app] || f.app == 'Sin identificar')) continue;
			let d = f.dom ? lc(f.dom) : null;
			if ((esIP && f.r == canon(v)) || (d && (d == v || substr(d, -(length(v) + 1)) == '.' + v))) { f.app = null; f.contado = false; }
		}
		for (let k in keys(ST.sinclasif)) {
			let lk = lc(k);
			if (lk == v || substr(lk, -(length(v) + 1)) == '.' + v || (esIP && (ST.sinclasif[k].ip ?? k) == canon(v))) delete ST.sinclasif[k];
		}
		if (BQN) prepararBloqueo();
		return { ok: true, app };
	} },
	desasignar: { args: { app: '', valor: '', ubus_rpc_session: '' }, call: (req) => {
		let j = null, s = fs.readfile(CFG.extra);
		if (s) try { j = json(s); } catch (e) {}
		let a = j?.apps?.[req.args.app];
		if (!a) return { error: _t('no existe') };
		let v = req.args.valor ?? '';
		if (v == '') delete j.apps[req.args.app];
		else {
			a.d = filter(a.d ?? [], x => x != v);
			a.cidr = filter(a.cidr ?? [], x => x != v);
			if (!length(a.d) && !length(a.cidr)) delete j.apps[req.args.app];
		}
		let tmp = CFG.extra + '.tmp';
		if (!fs.writefile(tmp, sprintf('%.J\n', j)) || !fs.rename(tmp, CFG.extra)) return { error: _t('no se pudo escribir el archivo de firmas') };
		cargarFirmas();
		for (let k, f in FLUJOS) if (f.app == req.args.app) { f.app = null; f.contado = false; }
		if (BQN) prepararBloqueo();
		return { ok: true };
	} },
	probar_nombre: { args: { n: '', ubus_rpc_session: '' }, call: (req) => {
		let app = appPorNombre(req.args.n ?? '');
		return { nombre: req.args.n, app, cat: app ? APPCAT[app] : null };
	} },
	recargar_firmas: { args: SES, call: (req) => {
		cargarFirmas();
		for (let k, f in FLUJOS) if (f.app == 'Otros sitios' || f.app == 'Sin identificar') f.app = null;
		return { ok: true, dominios: length(keys(DOMAPP)) };
	} },
};

// Al reiniciar, la instancia anterior puede conservar aún el nombre en ubus:
// si la publicación falla, reintentar hasta conseguirlo.
let OBJ = null;
function publicar() {
	OBJ = conn.publish('flujos', METODOS);
	if (OBJ) { log('objeto ubus «flujos» publicado'); return; }
	log('no se pudo publicar «flujos» (', ubus.error(), '), reintento en 2 s');
	push(VIVOS, uloop.timer(2000, publicar));
}

// ---------- arranque ----------
function parar() {
	PARANDO = true;
	if (PTRHIJO > 0) system(['kill', '-9', '' + PTRHIJO]);
	for (let i, c in CAPT) {
		if (c.hijo > 0) system(['kill', '-9', '' + c.hijo]);
		if (c.pid > 0) system(['kill', '' + c.pid]);
	}
	if (BQ_TABLA) nftEjecutar('delete table inet flujos_bloqueo\n');
	volcar(CFG.ram);
	uloop.end();
}

uloop.init();
push(VIVOS, uloop.signal('SIGTERM', parar), uloop.signal('SIGINT', parar));
limpiarRestos();
// edad de cada conexión en /proc/net/nf_conntrack (delta-time). Solo en RAM.
fs.writefile('/proc/sys/net/netfilter/nf_conntrack_timestamp', '1');
// bytes por conexión (OpenWrt ya lo trae activo; por si acaso)
fs.writefile('/proc/sys/net/netfilter/nf_conntrack_acct', '1');
cargarRedes();
cargarAjustes();
cargarIdioma();
cargarRedesProv();
cargarFirmas();
cargarNombres();
cargarVecinos();
restaurar();
ST.eventos ??= []; ST.sinclasif ??= {}; ST.linea ??= [];
ST.dias ??= {}; ST.horas ??= {}; ST.avisos ??= []; ST.avisados ??= {}; ST.conocidos ??= {};
// lo que ahora se clasifica solo (sitios con nombre, IPs de proveedores conocidos) deja de estar «sin clasificar»
for (let k in keys(ST.sinclasif)) {
	let v = ST.sinclasif[k];
	let ip = v.ip ?? (v.tipo == 'ip' ? canon(k) : null);   // las entradas antiguas no guardaban la IP
	if (v.tipo == 'dominio' || (ip && (appPorRed(ip) || PTR[ip]?.app))) delete ST.sinclasif[k];
}
evaluarMemoria();      // si ya arranca con poca memoria, las capturas empiezan en pausa
// restos de una instancia anterior que murió sin limpiar: empezar sin bloqueos
system('nft delete table inet flujos_bloqueo 2>/dev/null');
prepararBloqueo();
// los hijos se crean ANTES de conectar a ubus, para que no hereden la conexión
for (let i in CFG.ifaces) arrancarCaptura(i);
if (CFG.quic && fs.access(QUICSNI, 'x')) arrancarCaptura('QUIC', tareaQuic(CFG.ifaces, YO));
arrancarPTR();
conn = ubus.connect();
if (!conn) { log('sin ubus'); parar(); exit(1); }
publicar();

function cada(ms, fn) {
	let t;
	t = uloop.timer(ms, () => { fn(); t.set(ms); });
	push(VIVOS, t);
	return t;
}
cada(CFG.poll * 1000, () => { evaluarMemoria(); cargarVecinos(); leerConntrack(); if (BQN) aplicarBloqueo(false); });
cada(60000, () => { cargarIdioma(); cargarNombres(); purgar(); purgarHistorial(); buscarFabricantes(); });
cada(600000, cargarRedes);
cada(900000, () => volcar(CFG.ram));
// a la flash, como mucho una vez al día (desactivado por defecto)
if (CFG.flash) cada(86400000, () => volcar(CFG.flash));

log('iniciado v', VERSION, ' en ', join(' ', CFG.ifaces), CFG.flash ? '' : ' (sin escrituras en flash)');
uloop.run();
if (!PARANDO) parar();
