#!/bin/sh
# Instala (o actualiza) Zebes Flujos en un router OpenWrt desde este PC, por SSH.
# Uso: ./instalar.sh [usuario@router]        (por defecto: root@192.168.1.1)
#      SSH_OPTS="-p 2222" ./instalar.sh root@10.0.0.1
# Envía el programa en un solo paquete a /tmp del router (RAM) y ejecuta allí instalar-router.sh.
set -e
H="${1:-root@192.168.1.1}"
cd "$(dirname "$0")"
tar -cz root instalar-router.sh | ssh ${SSH_OPTS:-} "$H" \
	'rm -rf /tmp/zf-inst && mkdir -p /tmp/zf-inst && tar -xz -C /tmp/zf-inst && sh /tmp/zf-inst/instalar-router.sh; r=$?; rm -rf /tmp/zf-inst; exit $r'
