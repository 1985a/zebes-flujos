#!/bin/sh
# Quita Zebes Flujos del router. Conserva /etc/config/flujos y /etc/flujos/ por si lo reinstalas.
#   En el router:   sh desinstalar.sh
#   Desde un PC:    ./desinstalar.sh [usuario@router]   (por defecto: root@192.168.1.1)
QUITAR='/etc/init.d/flujos stop 2>/dev/null; /etc/init.d/flujos disable 2>/dev/null
nft delete table inet flujos_bloqueo 2>/dev/null
rm -rf /usr/share/flujos /usr/libexec/flujos /etc/init.d/flujos /usr/share/luci/menu.d/luci-app-flujos.json \
       /usr/share/rpcd/acl.d/luci-app-flujos.json /www/luci-static/resources/view/flujos /tmp/flujos.json \
       /usr/lib/lua/luci/i18n/flujos.*.lmo
sed -i "\#/usr/share/flujos/\|/usr/libexec/flujos/\|/etc/init.d/flujos\|/etc/config/flujos\|/etc/flujos/\|luci-app-flujos\|/view/flujos/\|/i18n/flujos\.#d" /etc/sysupgrade.conf
echo 0 > /proc/sys/net/netfilter/nf_conntrack_timestamp
/etc/init.d/rpcd reload; rm -f /tmp/luci-indexcache*
echo "Desinstalado (se conservan /etc/config/flujos y /etc/flujos/)."'
if [ -f /etc/openwrt_release ]; then
	sh -c "$QUITAR"
else
	ssh ${SSH_OPTS:-} "${1:-root@192.168.1.1}" "$QUITAR"
fi
