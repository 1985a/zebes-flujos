// Generado con tcpdump -dd en el router (enlace Ethernet). Solo deja pasar el primer
// paquete (Initial, QUIC v1, ≥1200 bytes) de cada conexión QUIC hacia el puerto 443:
// (ip and udp dst port 443 and udp[4:2] >= 1208 and udp[8] & 0xf0 = 0xc0 and udp[9:4] = 1) or
// (ip6 and ip6[6] = 17 and ip6[42:2] = 443 and ip6[44:2] >= 1208 and ip6[48] & 0xf0 = 0xc0 and ip6[49:4] = 1)
const fn f(code: u16, jt: u8, jf: u8, k: u32) -> libc::sock_filter {
    libc::sock_filter { code, jt, jf, k }
}
pub const FILTRO: [libc::sock_filter; 30] = [
    f(0x28, 0, 0, 0x0000000c),
    f(0x15, 0, 14, 0x00000800),
    f(0x30, 0, 0, 0x00000017),
    f(0x15, 0, 25, 0x00000011),
    f(0x28, 0, 0, 0x00000014),
    f(0x45, 23, 0, 0x00001fff),
    f(0xb1, 0, 0, 0x0000000e),
    f(0x48, 0, 0, 0x00000010),
    f(0x15, 0, 20, 0x000001bb),
    f(0x48, 0, 0, 0x00000012),
    f(0x35, 0, 18, 0x000004b8),
    f(0x50, 0, 0, 0x00000016),
    f(0x54, 0, 0, 0x000000f0),
    f(0x15, 0, 15, 0x000000c0),
    f(0x40, 0, 0, 0x00000017),
    f(0x15, 12, 13, 0x00000001),
    f(0x15, 0, 12, 0x000086dd),
    f(0x30, 0, 0, 0x00000014),
    f(0x15, 0, 10, 0x00000011),
    f(0x28, 0, 0, 0x00000038),
    f(0x15, 0, 8, 0x000001bb),
    f(0x28, 0, 0, 0x0000003a),
    f(0x35, 0, 6, 0x000004b8),
    f(0x30, 0, 0, 0x0000003e),
    f(0x54, 0, 0, 0x000000f0),
    f(0x15, 0, 3, 0x000000c0),
    f(0x20, 0, 0, 0x0000003f),
    f(0x15, 0, 1, 0x00000001),
    f(0x6, 0, 0, 0x00040000),
    f(0x6, 0, 0, 0x00000000),
];
