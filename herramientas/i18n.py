#!/usr/bin/env python3
"""Traducciones de Zebes Flujos.

El texto fuente está en español (en el código). Cada idioma tiene un catálogo gettext:
    po/<idioma>/flujos.po

    python3 herramientas/i18n.py actualizar   recoge los textos del código y los añade a cada .po
                                              (conserva lo ya traducido; avisa de lo que falta)
    python3 herramientas/i18n.py compilar     genera, por cada idioma:
        root/usr/lib/lua/luci/i18n/flujos.<idioma>.lmo   (la página, vía LuCI)
        root/usr/share/flujos/i18n/<idioma>.json         (los avisos que el servicio envía al móvil)

Idioma nuevo: crea po/<idioma>/flujos.po (puede estar vacío), ejecuta «actualizar», traduce, «compilar».
De dónde salen los textos:
    - la página:  _('…')
    - el servicio: _t('…')
    - el menú de LuCI: "title"
    - datos que se muestran traducidos: categorías y nombres genéricos de aplicaciones
      (firmas.json, redes.txt y los nombres internos del servicio)
"""
import json, os, re, struct, sys

RAIZ = os.path.normpath(os.path.join(os.path.dirname(__file__), '..'))
R = lambda *p: os.path.join(RAIZ, *p)
VISTA = R('root/www/luci-static/resources/view/flujos/vista.js')
SERVICIO = R('root/usr/share/flujos/flujosd.uc')
MENU = R('root/usr/share/luci/menu.d/luci-app-flujos.json')
FIRMAS = R('root/usr/share/flujos/firmas.json')
REDES = R('root/usr/share/flujos/redes.txt')
PO = R('po')


def js_unescape(s):
    return re.sub(r"\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|.)",
                  lambda m: {'n': '\n', 't': '\t'}.get(m.group(1), chr(int(m.group(1)[1:], 16)) if m.group(1)[0] in 'ux' and len(m.group(1)) > 1 else m.group(1)), s)


def recoger():
    """Textos traducibles, en orden de aparición, con su origen (para el comentario #:)."""
    vistos = {}

    def add(t, origen):
        t = re.sub(r'[ \t\n]+', ' ', t).strip()
        if t and t not in vistos:
            vistos[t] = origen

    for m in re.finditer(r"""_\(\s*'((?:[^'\\]|\\.)*)'\s*[,)]""", open(VISTA).read()):
        add(js_unescape(m.group(1)), 'vista.js')
    for m in re.finditer(r"""_t\(\s*'((?:[^'\\]|\\.)*)'\s*\)""", open(SERVICIO).read()):
        add(js_unescape(m.group(1)), 'flujosd.uc')
    for m in re.finditer(r'"title"\s*:\s*"([^"]+)"', open(MENU).read()):
        add(m.group(1), 'menu')
    # datos: categorías y aplicaciones genéricas (los nombres de marca no se traducen, pero
    # se incluyen todos para que el traductor decida; los que queden vacíos se ven tal cual)
    f = json.load(open(FIRMAS))
    for app, d in f['apps'].items():
        add(d.get('c', 'Otros'), 'categoría')
    for r in f.get('puertos', []):
        add(r.get('c', 'Otros'), 'categoría')
    for l in open(REDES):
        if l.startswith('a '):
            add(l.rstrip('\n').split('\t')[1], 'categoría')
    for c in ['Local', 'Otros', 'Sitios web', 'Sistema', 'Administración']:
        add(c, 'categoría')
    serv = open(SERVICIO).read()
    internos = set(re.findall(r"'((?:QUIC|HTTPS|HTTP) \(sin nombre\))'", serv))
    internos |= {'Sin identificar', 'Red local', 'Servicios internos', 'Otros sitios', 'Router', 'Router (LuCI)'}
    for a in sorted(internos):
        add(a, 'aplicación')
    for app in list(f['apps']) + [r['app'] for r in f.get('puertos', [])] + \
            [l.split(' ', 2)[2].split('\t')[0] for l in open(REDES) if l.startswith('a ')]:
        # solo las que tienen palabras en español (las marcas se quedan igual)
        if re.search(r'[áéíóúñ]|\b(sin|sistema|servicios|operador|red|llamadas|cámaras|actualizaciones|publicidad|rastreo|nube|correo|domótica|juegos|impresora|otros|propios|escritorio|remoto|bancos|noticias|cifrado|fotos|correo)\b', app, re.I):
            add(app, 'aplicación')
    return vistos


# ---------- formato .po ----------
def po_cadena(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'


def po_leer(ruta):
    ent, cab = {}, ''
    if not os.path.exists(ruta):
        return ent, cab
    msgid = msgstr = None
    campo = None

    def des(x):
        return json.loads(x)   # las cadenas .po usan las mismas escapes que JSON para lo que usamos

    def cerrar():
        nonlocal cab
        if msgid is None:
            return
        if msgid == '':
            cab = msgstr
        else:
            ent[msgid] = msgstr
    for l in open(ruta, encoding='utf-8'):
        l = l.strip()
        if l.startswith('msgid '):
            cerrar()
            msgid, msgstr, campo = des(l[6:]), '', 'id'
        elif l.startswith('msgstr '):
            msgstr, campo = des(l[7:]), 'str'
        elif l.startswith('"'):
            if campo == 'id':
                msgid += des(l)
            elif campo == 'str':
                msgstr += des(l)
    cerrar()
    return ent, cab


def po_escribir(ruta, idioma, textos, trad):
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, 'w', encoding='utf-8') as o:
        o.write('msgid ""\nmsgstr ""\n"Content-Type: text/plain; charset=UTF-8\\n"\n"Language: %s\\n"\n\n' % idioma)
        for t, origen in textos.items():
            o.write('#: %s\nmsgid %s\nmsgstr %s\n\n' % (origen, po_cadena(t), po_cadena(trad.get(t, ''))))


# ---------- formato .lmo (el de po2lmo de LuCI) ----------
def sfh(data: bytes) -> int:
    """SuperFastHash, como luci.core hash() y sfh() de cbi.js."""
    M = 0xffffffff
    n = len(data)
    if n == 0:
        return 0
    h = n
    rem, n4 = n & 3, n >> 2
    g16 = lambda i: data[i] | (data[i + 1] << 8)
    s8 = lambda b: b - 256 if b > 127 else b
    i = 0
    for _ in range(n4):
        h = (h + g16(i)) & M
        tmp = ((g16(i + 2) << 11) ^ h) & M
        h = ((h << 16) ^ tmp) & M
        i += 4
        h = (h + (h >> 11)) & M
    if rem == 3:
        h = (h + g16(i)) & M
        h ^= (h << 16) & M
        h ^= (s8(data[i + 2]) << 18) & M
        h = (h + (h >> 11)) & M
    elif rem == 2:
        h = (h + g16(i)) & M
        h ^= (h << 11) & M
        h = (h + (h >> 17)) & M
    elif rem == 1:
        h = (h + s8(data[i])) & M
        h ^= (h << 10) & M
        h = (h + (h >> 1)) & M
    h ^= (h << 3) & M
    h = (h + (h >> 5)) & M
    h ^= (h << 4) & M
    h = (h + (h >> 17)) & M
    h ^= (h << 25) & M
    h = (h + (h >> 6)) & M
    return h


def lmo(trad):
    datos, indice = b'', []
    for k, v in trad.items():
        kb, vb = k.encode(), v.encode()
        ki, vi = sfh(kb), sfh(vb)
        if ki == vi:
            continue
        indice.append((ki, vi, len(datos), len(vb)))
        datos += vb + b'\0' * ((4 - len(vb) % 4) % 4)
    if not indice:
        return b''
    indice.sort()
    claves = [i[0] for i in indice]
    if len(set(claves)) != len(claves):
        sys.exit('colisión de hash entre dos textos: cambia uno de ellos')
    return datos + b''.join(struct.pack('>IIII', *i) for i in indice) + struct.pack('>I', len(datos))


def idiomas():
    return sorted(d for d in os.listdir(PO) if os.path.exists(os.path.join(PO, d, 'flujos.po'))) if os.path.isdir(PO) else []


def actualizar():
    textos = recoger()
    for idi in idiomas():
        ruta = os.path.join(PO, idi, 'flujos.po')
        trad, _ = po_leer(ruta)
        sobran = [t for t in trad if t not in textos and trad[t]]
        po_escribir(ruta, idi, textos, trad)
        falta = [t for t in textos if not trad.get(t)]
        print(f'{idi}: {len(textos)} textos, {len(textos) - len(falta)} traducidos, {len(falta)} sin traducir'
              + (f', {len(sobran)} ya no se usan (eliminados)' if sobran else ''))


def compilar():
    textos = recoger()
    for idi in idiomas():
        trad, _ = po_leer(os.path.join(PO, idi, 'flujos.po'))
        trad = {k: re.sub(r'[ \t\n]+', ' ', v).strip() for k, v in trad.items() if v and k in textos}
        for k, v in trad.items():     # los marcadores %s/%d deben coincidir
            if re.findall(r'%[-.0-9]*[a-z%]', k) != re.findall(r'%[-.0-9]*[a-z%]', v):
                sys.exit(f'{idi}: los marcadores no coinciden:\n  {k}\n  {v}')
        os.makedirs(R('root/usr/lib/lua/luci/i18n'), exist_ok=True)
        os.makedirs(R('root/usr/share/flujos/i18n'), exist_ok=True)
        with open(R(f'root/usr/lib/lua/luci/i18n/flujos.{idi}.lmo'), 'wb') as o:
            o.write(lmo(trad))
        # el servicio solo necesita lo suyo y los nombres de datos
        serv = set(m for m in re.findall(r"_t\(\s*'((?:[^'\\]|\\.)*)'\s*\)", open(SERVICIO).read()))
        dic = {k: v for k, v in trad.items() if k in serv or textos[k] in ('categoría', 'aplicación')}
        with open(R(f'root/usr/share/flujos/i18n/{idi}.json'), 'w', encoding='utf-8') as o:
            json.dump(dic, o, ensure_ascii=False, separators=(',', ':'), sort_keys=True)
        print(f'{idi}: {len(trad)} traducciones → flujos.{idi}.lmo, {len(dic)} para los avisos → {idi}.json')


if __name__ == '__main__':
    {'actualizar': actualizar, 'compilar': compilar}.get(sys.argv[1] if len(sys.argv) > 1 else '', lambda: sys.exit(__doc__))()
