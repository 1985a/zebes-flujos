#!/usr/bin/env python3
"""Archiva en este PC el historial por hora de Zebes Flujos (router OpenWrt).

El router guarda solo las últimas 26 horas, y en RAM. Este programa las pide cada
hora, por HTTP con un usuario de solo lectura, y las acumula en una base SQLite,
así el router no escribe nada en su flash.

Uso:
    archivar.py                      descarga lo nuevo (lo ejecuta el temporizador cada hora)
    archivar.py informe [--dias N] [--cliente TEXTO] [--app TEXTO] [--por-dia]
"""
import argparse
import json
import os
import sqlite3
import sys
import time
import urllib.request

CONF = os.path.expanduser('~/.config/zebes-flujos/acceso.json')
BASE = os.path.expanduser('~/.local/share/zebes-flujos/historial.sqlite')
SESION_NULA = '0' * 32


def rpc(url, sid, obj, metodo, args):
    cuerpo = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'call', 'params': [sid, obj, metodo, args]}).encode()
    req = urllib.request.Request(url, data=cuerpo, headers={'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        res = json.load(r)
    if 'error' in res:
        raise RuntimeError(f'{obj}.{metodo}: {res["error"]}')
    codigo = res['result'][0]
    if codigo != 0:
        raise RuntimeError(f'{obj}.{metodo}: código ubus {codigo}' + (' (usuario o clave incorrectos, o sin permiso)' if codigo == 6 else ''))
    return res['result'][1] if len(res['result']) > 1 else {}


def abrir_base():
    os.makedirs(os.path.dirname(BASE), exist_ok=True)
    db = sqlite3.connect(BASE)
    db.executescript('''
        CREATE TABLE IF NOT EXISTS trafico (hora INTEGER, cliente TEXT, app TEXT, sub INTEGER, baj INTEGER,
            PRIMARY KEY (hora, cliente, app));
        CREATE TABLE IF NOT EXISTS clientes (id TEXT PRIMARY KEY, nombre TEXT, mac TEXT, ip TEXT, fab TEXT, visto INTEGER);
        CREATE TABLE IF NOT EXISTS apps (app TEXT PRIMARY KEY, cat TEXT);
        CREATE TABLE IF NOT EXISTS estado (k TEXT PRIMARY KEY, v TEXT);
    ''')
    return db


def archivar():
    with open(CONF) as f:
        c = json.load(f)
    db = abrir_base()
    fila = db.execute("SELECT v FROM estado WHERE k = 'ultima_hora'").fetchone()
    # volver a pedir las 2 últimas horas ya guardadas: pudieron estar a medias
    desde = int(fila[0]) - 2 * 3600 if fila else 0
    sid = rpc(c['url'], SESION_NULA, 'session', 'login', {'username': c['usuario'], 'password': c['clave'], 'timeout': 120})['ubus_rpc_session']
    d = rpc(c['url'], sid, 'flujos', 'exportar', {'desde': max(desde, 0)})
    try:
        rpc(c['url'], sid, 'session', 'destroy', {})
    except Exception:
        pass
    n = 0
    with db:
        for h in d.get('horas', []):
            for ck, app, sub, baj in h['filas']:
                # MAX: si el router se reinició a mitad de hora, sus contadores empiezan de cero;
                # así nunca se pierde lo ya archivado
                db.execute('''INSERT INTO trafico VALUES (?, ?, ?, ?, ?)
                              ON CONFLICT (hora, cliente, app) DO UPDATE SET sub = MAX(sub, excluded.sub), baj = MAX(baj, excluded.baj)''',
                           (h['t'], ck, app, sub, baj))
                n += 1
        for ck, x in d.get('clientes', {}).items():
            db.execute('''INSERT INTO clientes VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT (id) DO UPDATE SET
                          nombre = excluded.nombre, mac = excluded.mac, ip = excluded.ip, fab = COALESCE(excluded.fab, fab), visto = excluded.visto''',
                       (ck, x.get('nombre'), x.get('mac'), x.get('ip'), x.get('fab'), d['ahora']))
        for app, cat in d.get('cats', {}).items():
            db.execute('INSERT INTO apps VALUES (?, ?) ON CONFLICT (app) DO UPDATE SET cat = excluded.cat', (app, cat))
        horas = [h['t'] for h in d.get('horas', [])]
        if horas:
            db.execute("INSERT INTO estado VALUES ('ultima_hora', ?) ON CONFLICT (k) DO UPDATE SET v = excluded.v", (str(max(horas)),))
    total = db.execute('SELECT COUNT(DISTINCT hora) FROM trafico').fetchone()[0]
    print(f'{n} filas de {len(horas)} horas recibidas; el archivo tiene {total} horas en {BASE}')


def tam(n):
    for u in ['B', 'KiB', 'MiB', 'GiB', 'TiB']:
        if abs(n) < 1024:
            return f'{n:.1f} {u}'
        n /= 1024
    return f'{n:.1f} PiB'


def informe(dias, cliente, app, por_dia):
    db = abrir_base()
    desde = int(time.time()) - dias * 86400
    filtro, params = 'WHERE t.hora >= ?', [desde]
    if cliente:
        filtro += ' AND (c.nombre LIKE ? OR t.cliente LIKE ?)'
        params += [f'%{cliente}%', f'%{cliente}%']
    if app:
        filtro += ' AND t.app LIKE ?'
        params.append(f'%{app}%')
    base = f'FROM trafico t LEFT JOIN clientes c ON c.id = t.cliente {filtro}'
    tot = db.execute(f'SELECT SUM(t.sub), SUM(t.baj), MIN(t.hora), MAX(t.hora) {base}', params).fetchone()
    if not tot[0] and not tot[1]:
        print('Sin datos para ese periodo.')
        return
    print(f'Desde {time.strftime("%Y-%m-%d %H:%M", time.localtime(tot[2]))} hasta {time.strftime("%Y-%m-%d %H:%M", time.localtime(tot[3] + 3600))}')
    print(f'Total: ↓ {tam(tot[1])} · ↑ {tam(tot[0])}\n')
    if por_dia:
        print('Por día:')
        for dia, s, b in db.execute(f"SELECT date(t.hora, 'unixepoch', 'localtime') d, SUM(t.sub), SUM(t.baj) {base} GROUP BY d ORDER BY d", params):
            print(f'  {dia}  {tam(s + b):>11}   ↓ {tam(b)} · ↑ {tam(s)}')
        print()
    print('Aplicaciones:')
    for a, cat, s, b in db.execute(f'SELECT t.app, a.cat, SUM(t.sub), SUM(t.baj) {base.replace("LEFT JOIN clientes", "LEFT JOIN apps a ON a.app = t.app LEFT JOIN clientes")} GROUP BY t.app ORDER BY SUM(t.sub + t.baj) DESC LIMIT 20', params):
        print(f'  {a[:32]:<32} {(cat or "")[:16]:<16} {tam(s + b):>11}')
    print('\nClientes:')
    for nom, ck, s, b in db.execute(f'SELECT COALESCE(c.nombre, t.cliente), t.cliente, SUM(t.sub), SUM(t.baj) {base} GROUP BY t.cliente ORDER BY SUM(t.sub + t.baj) DESC LIMIT 20', params):
        print(f'  {nom[:32]:<32} {tam(s + b):>11}')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd')
    inf = sub.add_parser('informe', help='resumen de lo archivado')
    inf.add_argument('--dias', type=int, default=30)
    inf.add_argument('--cliente')
    inf.add_argument('--app')
    inf.add_argument('--por-dia', action='store_true')
    a = ap.parse_args()
    try:
        if a.cmd == 'informe':
            informe(a.dias, a.cliente, a.app, a.por_dia)
        else:
            archivar()
    except FileNotFoundError as e:
        sys.exit(f'Falta {e.filename}: ejecuta primero pc/instalar-archivo.sh')
    except Exception as e:
        sys.exit(f'Error: {e}')


if __name__ == '__main__':
    main()
