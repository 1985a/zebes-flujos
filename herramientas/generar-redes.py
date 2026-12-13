#!/usr/bin/env python3
"""Genera root/usr/share/flujos/redes.txt: rangos de IP de los grandes proveedores → aplicación.

Fuente: https://iptoasn.com/data/ip2asn-combined.tsv.gz (dominio público).
Uso: python3 herramientas/generar-redes.py ip2asn-combined.tsv.gz
Formato de salida (texto, ordenado):
  a <n> <aplicación>\t<categoría>       tabla de aplicaciones
  4 <inicio> <fin> <n>                  IPv4 como enteros decimales
  6 <inicio> <fin> <n>                  IPv6: los primeros 64 bits como entero decimal
"""
import gzip, ipaddress, sys, os

ASN = {
    'Google': ('Búsqueda', [15169, 19527, 36384, 36492, 41264, 395973]),
    'YouTube': ('Video', [36040, 43515]),
    'Google Cloud': ('Nube', [396982]),
    'Meta (servicios)': ('Redes sociales', [32934, 63293, 54115]),
    'Amazon AWS': ('Nube', [16509, 14618, 7224, 8987]),
    'Microsoft (sistema)': ('Sistema', [8075, 8068, 8069, 8070, 3598]),
    'Apple (sistema)': ('Sistema', [714, 6185, 139901]),
    'CDN (Akamai)': ('CDN', [20940, 16625, 36183, 35994, 24319, 34164, 12222, 21342, 33905, 31108, 26008]),
    'CDN (Cloudflare)': ('CDN', [13335, 14789, 395747, 202623, 209242]),
    'CDN (Fastly)': ('CDN', [54113, 394192]),
    'CDN (CDN77)': ('CDN', [60068]),
    'Netflix': ('Video', [2906, 40027, 55095]),
    'TikTok': ('Redes sociales', [396986, 138699, 11983]),
    'Steam': ('Juegos', [32590]),
    'Roblox': ('Juegos', [22697]),
    'Riot Games': ('Juegos', [6507]),
    'PlayStation': ('Juegos', [33353]),
    'Nintendo': ('Juegos', [11278]),
    'Zoom': ('Videollamadas', [30103, 31996]),
    'X (Twitter)': ('Redes sociales', [13414, 35995]),
    'Telegram': ('Mensajería', [62041, 59930, 44907]),
    'LinkedIn': ('Redes sociales', [13443, 14413]),
    'Dropbox': ('Nube', [19679]),
    'Yahoo': ('Búsqueda', [10310, 36647, 26101, 36646, 34010, 56173, 14778, 7280, 10880]),
    'Wikipedia': ('Información', [14907]),
    'Nube (Oracle)': ('Nube', [31898]),
    'Nube (DigitalOcean)': ('Nube', [14061, 393406]),
    'Nube (Hetzner)': ('Nube', [24940]),
    'Nube (OVH)': ('Nube', [16276]),
    'Nube (Linode)': ('Nube', [63949]),
    'GitHub': ('Desarrollo', [36459]),
    # Tu operador (ISP) también puede ir aquí: sus cachés de Google/Meta/Netflix y las llamadas P2P
    # entre sus clientes salen de su red. Ejemplo: 'Red del operador': ('Sistema', [<ASN de tu ISP>]),
}
apps = list(ASN)
de = {a: i for i, a in enumerate(apps) for a2 in [a]}
porasn = {n: de[a] for a, (_, l) in ASN.items() for n in l}

r4, r6 = [], []
with gzip.open(sys.argv[1], 'rt') as f:
    for linea in f:
        p = linea.rstrip('\n').split('\t')
        if len(p) < 3 or not p[2].isdigit() or int(p[2]) not in porasn:
            continue
        a, b = ipaddress.ip_address(p[0]), ipaddress.ip_address(p[1])
        (r4 if a.version == 4 else r6).append([int(a), int(b), porasn[int(p[2])]])

def unir(r):
    r.sort()
    out = []
    for s, e, i in r:
        if out and out[-1][2] == i and s <= out[-1][1] + 1:
            out[-1][1] = max(out[-1][1], e)
        elif out and s <= out[-1][1]:
            continue                                   # solapado con otro proveedor: gana el primero
        else:
            out.append([s, e, i])
    return out

r4, r6 = unir(r4), unir(r6)
# en IPv6 basta con los primeros 64 bits: ningún proveedor anuncia redes más pequeñas que /48
dest = os.path.join(os.path.dirname(__file__), '..', 'root/usr/share/flujos/redes.txt')
with open(dest, 'w') as o:
    for i, a in enumerate(apps):
        o.write(f'a {i} {a}\t{ASN[a][0]}\n')
    for s, e, i in r4:
        o.write(f'4 {s} {e} {i}\n')
    for s, e, i in r6:
        o.write(f'6 {s >> 64} {e >> 64} {i}\n')
print(len(apps), 'aplicaciones,', len(r4), 'rangos IPv4,', len(r6), 'rangos IPv6 →', os.path.getsize(dest), 'bytes')
