#!/bin/sh
# Prepara el archivo del historial de Zebes Flujos en este PC:
#  1. crea en el router un usuario de solo lectura «flujos-archivo» (solo puede leer el historial)
#  2. guarda su clave en ~/.config/zebes-flujos/acceso.json (solo legible por ti)
#  3. instala un temporizador de systemd (usuario) que archiva cada hora
# Uso: pc/instalar-archivo.sh [usuario@router] [ip-del-router]   (por defecto: root@192.168.1.1)
set -e
H="${1:-root@192.168.1.1}"
IP="${2:-${H#*@}}"
SSH="ssh ${SSH_OPTS:-}"
DIR="$(cd "$(dirname "$0")" && pwd)"

CLAVE=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
HASH=$(printf '%s' "$CLAVE" | openssl passwd -6 -stdin)

# usuario de rpcd: se reemplaza si ya existía (una escritura en la flash del router, una vez)
$SSH "$H" "
for s in \$(uci show rpcd | sed -n \"s/^rpcd\.\(@login\[[0-9]*\]\)\.username='flujos-archivo'\$/\1/p\" | sort -r); do uci delete rpcd.\$s; done
s=\$(uci add rpcd login)
uci set rpcd.\$s.username='flujos-archivo'
uci set rpcd.\$s.password='$HASH'
uci add_list rpcd.\$s.read='flujos-archivo'
uci commit rpcd
/etc/init.d/rpcd reload
"

mkdir -p ~/.config/zebes-flujos
umask 077
printf '{"url": "http://%s/ubus", "usuario": "flujos-archivo", "clave": "%s"}\n' "$IP" "$CLAVE" > ~/.config/zebes-flujos/acceso.json
chmod 600 ~/.config/zebes-flujos/acceso.json

mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/zebes-flujos-archivo.service <<EOF
[Unit]
Description=Archivar el historial de Zebes Flujos
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 $DIR/archivar.py
EOF
cat > ~/.config/systemd/user/zebes-flujos-archivo.timer <<'EOF'
[Unit]
Description=Archivar el historial de Zebes Flujos cada hora

[Timer]
OnCalendar=hourly
RandomizedDelaySec=120
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now zebes-flujos-archivo.timer
sleep 2
python3 "$DIR/archivar.py"
echo "Listo. Informe: python3 $DIR/archivar.py informe --dias 7"
