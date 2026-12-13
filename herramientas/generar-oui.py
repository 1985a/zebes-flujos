#!/usr/bin/env python3
"""Genera root/usr/share/flujos/oui.txt.gz (prefijo MAC → fabricante) desde el registro público
del IEEE: https://standards-oui.ieee.org/oui/oui.csv
Uso: python3 herramientas/generar-oui.py oui.csv
Formato: «XXXXXX Fabricante» por línea, ordenado; nombres acortados («Apple, Inc.» → «Apple»).
"""
import csv, gzip, os, re, sys

COLA = re.compile(r'[,.]?\s+(inc|incorporated|corp|corporation|co|company|ltd|limited|llc|l\.l\.c|gmbh|ag|sa|s\.a|s\.a\.s|sas|srl|s\.r\.l|spa|s\.p\.a|bv|b\.v|nv|oy|ab|as|a/s|pty|plc|kg|kk|k\.k|pte|sdn\s+bhd|bhd|technologies|technology|tech|electronics|electronic|communications|communication|telecom|systems|international|group|holdings|co\.,?|limited\.?)\.?$', re.I)
def corto(n):
    n = re.sub(r'\s+', ' ', n).strip().strip('"')
    n = re.sub(r'\(.*?\)', '', n).strip()
    n = n.split(',')[0]                      # «Hon Hai Precision Ind. Co.,Ltd.» → «Hon Hai Precision Ind. Co.»
    previo = None
    while previo != n:
        previo = n
        n = COLA.sub('', n).strip(' ,.')
    return n[:24].strip(' ,.') or 'Desconocido'

filas = {}
with open(sys.argv[1], newline='', encoding='utf-8') as f:
    for r in csv.DictReader(f):
        a = r['Assignment'].strip().upper()
        if re.fullmatch(r'[0-9A-F]{6}', a):
            filas[a] = corto(r['Organization Name'])
dest = os.path.join(os.path.dirname(__file__), '..', 'root/usr/share/flujos/oui.txt.gz')
with gzip.open(dest, 'wt', encoding='utf-8', compresslevel=9) as o:
    for a in sorted(filas):
        o.write(f'{a} {filas[a]}\n')
print(len(filas), 'prefijos →', os.path.getsize(dest), 'bytes')
