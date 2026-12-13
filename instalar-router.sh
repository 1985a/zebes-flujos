#!/bin/sh
# Instala (o actualiza) Zebes Flujos en un router OpenWrt. Se ejecuta EN el router:
#
#   wget -qO- https://raw.githubusercontent.com/1985a/zebes-flujos/main/instalar-router.sh | sh
#
# Una versión concreta:  ... | ZF_VERSION=v0.4.0 sh
# Sin internet en el router: descarga el paquete de la página de releases en tu PC, cópialo al
# router (scp -O), descomprímelo (tar -xzf) y ejecuta  sh instalar-router.sh  dentro de la carpeta.
#
# Si se ejecuta desde una copia del repositorio (con la carpeta root/ al lado) usa esa copia;
# si no, descarga la última versión de GitHub en /tmp (RAM).
# Escribe en la flash solo los archivos del programa (~1,3 MB), una vez. Después, solo cuando
# cambias ajustes desde la página. No toca tu configuración si ya existe.
set -e

REPO="${ZF_REPO:-1985a/zebes-flujos}"
RAMA="${ZF_RAMA:-main}"
# ZF_VERSION=v0.4.0 instala esa versión publicada (release) en lugar de la rama main
VERSION_ZF="${ZF_VERSION:-}"

msg() { printf '\033[1m%s\033[0m\n' "$*"; }
error() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ -f /etc/openwrt_release ] || error "esto no parece un router OpenWrt"
[ "$(id -u)" = 0 ] || error "ejecútalo como root"

# --- 1. archivos del programa ---
ORIGEN="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
TMP=""
if [ ! -d "$ORIGEN/root/usr/share/flujos" ]; then
	TMP=/tmp/zebes-flujos.$$
	mkdir -p "$TMP"
	trap 'rm -rf "$TMP"' EXIT
	if [ -n "$VERSION_ZF" ]; then
		msg "Descargando $REPO $VERSION_ZF…"
		URL="https://codeload.github.com/$REPO/tar.gz/refs/tags/$VERSION_ZF"
	else
		msg "Descargando $REPO ($RAMA)…"
		URL="https://codeload.github.com/$REPO/tar.gz/refs/heads/$RAMA"
	fi
	if command -v uclient-fetch >/dev/null; then uclient-fetch -q -O "$TMP/zf.tgz" "$URL"
	elif command -v wget >/dev/null; then wget -q -O "$TMP/zf.tgz" "$URL"
	elif command -v curl >/dev/null; then curl -fsSL -o "$TMP/zf.tgz" "$URL"
	else error "no hay uclient-fetch, wget ni curl para descargar"; fi
	tar -xzf "$TMP/zf.tgz" -C "$TMP"
	ORIGEN="$(ls -d "$TMP"/*/ | head -n1)"
	ORIGEN="${ORIGEN%/}"
	[ -d "$ORIGEN/root/usr/share/flujos" ] || error "la descarga no contiene el programa"
fi

# --- 2. dependencias ---
if command -v apk >/dev/null; then PM=apk; elif command -v opkg >/dev/null; then PM=opkg; else PM=""; fi
FALTA=""
command -v ucode >/dev/null || FALTA="$FALTA ucode"
for m in uloop ubus fs uci; do [ -e /usr/lib/ucode/$m.so ] || FALTA="$FALTA ucode-mod-$m"; done
command -v tcpdump >/dev/null || FALTA="$FALTA tcpdump-mini"
command -v nft >/dev/null || FALTA="$FALTA nftables"
if [ -n "$FALTA" ]; then
	msg "Instalando dependencias:$FALTA"
	case "$PM" in
		apk) apk update >/dev/null && apk add $FALTA ;;
		opkg) opkg update >/dev/null && opkg install $FALTA ;;
		*) error "faltan:$FALTA (instálalos a mano)" ;;
	esac
fi
[ -d /www/luci-static/resources ] || echo "Aviso: LuCI no está instalado; el servicio funciona (ubus call flujos …) pero sin página web."
if ! command -v curl >/dev/null; then
	[ "$PM" = apk ] && PI="apk add curl" || PI="opkg install curl"
	echo "Aviso: sin curl no se pueden enviar avisos al móvil (para eso: $PI)."
fi

# --- 3. copiar ---
msg "Copiando archivos…"
cd "$ORIGEN/root"
copiar() {   # a un temporal y luego mv: un binario en uso no se puede sobrescribir
	mkdir -p "/$(dirname "$1")"
	cp "$1" "/$1.nuevo" && mv "/$1.nuevo" "/$1"
}
for f in usr/share/flujos/flujosd.uc usr/share/flujos/firmas.json usr/share/flujos/oui.txt.gz \
         usr/share/flujos/redes.txt etc/init.d/flujos usr/share/luci/menu.d/luci-app-flujos.json \
         usr/share/rpcd/acl.d/luci-app-flujos.json www/luci-static/resources/view/flujos/vista.js \
         $(ls usr/lib/lua/luci/i18n/flujos.*.lmo usr/share/flujos/i18n/*.json 2>/dev/null); do
	copiar "$f"
done
chmod +x /etc/init.d/flujos

# lector de nombres QUIC: solo si hay binario para esta arquitectura
case "$(uname -m)" in
	aarch64|arm64) Q=aarch64 ;;
	x86_64|amd64) Q=x86_64 ;;
	armv7*) Q=armv7 ;;
	*) Q="" ;;
esac
mkdir -p /usr/libexec/flujos
if [ -n "$Q" ] && [ -f usr/libexec/flujos/quicsni-$Q ]; then
	cp usr/libexec/flujos/quicsni-$Q /usr/libexec/flujos/quicsni.nuevo
	chmod +x /usr/libexec/flujos/quicsni.nuevo
	mv /usr/libexec/flujos/quicsni.nuevo /usr/libexec/flujos/quicsni
else
	rm -f /usr/libexec/flujos/quicsni
	echo "Aviso: no hay lector QUIC para $(uname -m); se identifica igual por DNS y TLS."
fi

# configuración: solo si no existe (no se pisa la tuya)
mkdir -p /etc/flujos
[ -e /etc/flujos/firmas-extra.json ] || cp etc/flujos/firmas-extra.json /etc/flujos/firmas-extra.json
if [ ! -e /etc/config/flujos ]; then
	cp etc/config/flujos /etc/config/flujos
	# interfaces LAN del router (las redes con IP fija que no son la WAN)
	# redes de las zonas con NAT (la WAN) fuera, aunque tengan IP fija
	WANS=" wan wan6 "
	for z in $(uci -q show firewall | sed -n 's/^firewall\.\([^.=]*\)=zone$/\1/p'); do
		[ "$(uci -q get firewall."$z".masq)" = 1 ] && WANS="$WANS$(uci -q get firewall."$z".network) "
	done
	IFS_LAN=""
	for i in $(ubus list 'network.interface.*' 2>/dev/null | sed 's/^network\.interface\.//'); do
		case "$i" in loopback|wwan*) continue ;; esac
		case "$WANS" in *" $i "*) continue ;; esac
		st="$(ubus call network.interface."$i" status 2>/dev/null)" || continue
		echo "$st" | jsonfilter -e '@.proto' 2>/dev/null | grep -qx static || continue
		dev="$(echo "$st" | jsonfilter -e '@.l3_device' 2>/dev/null)"
		if [ -n "$dev" ] && ! echo " $IFS_LAN " | grep -q " $dev "; then IFS_LAN="$IFS_LAN $dev"; fi
	done
	if [ -n "$IFS_LAN" ]; then
		uci -q delete flujos.main.interfaces || true
		for d in $IFS_LAN; do uci add_list flujos.main.interfaces="$d"; done
		uci commit flujos
	fi
	echo "Interfaces vigiladas:${IFS_LAN:- br-lan} (cámbialas en /etc/config/flujos)"
fi

# idiomas en el selector de LuCI (Sistema › Sistema › Idioma)
if [ -d /www/luci-static/resources ]; then
	uci -q get luci.languages >/dev/null || uci set luci.languages=internal
	uci -q get luci.languages.es >/dev/null || uci set luci.languages.es="Español (Spanish)"
	uci -q get luci.languages.en >/dev/null || uci set luci.languages.en="English"
	uci commit luci
fi

# que una actualización del firmware (sysupgrade) conserve el programa y sus ajustes
for l in /usr/share/flujos/ /usr/libexec/flujos/ /etc/init.d/flujos /etc/config/flujos /etc/flujos/ \
         /usr/share/luci/menu.d/luci-app-flujos.json /usr/share/rpcd/acl.d/luci-app-flujos.json \
         /www/luci-static/resources/view/flujos/ $(ls /usr/lib/lua/luci/i18n/flujos.*.lmo 2>/dev/null); do
	grep -qxF "$l" /etc/sysupgrade.conf 2>/dev/null || echo "$l" >> /etc/sysupgrade.conf
done

# --- 4. arrancar ---
/etc/init.d/flujos enable
/etc/init.d/flujos restart
/etc/init.d/rpcd reload
rm -f /tmp/luci-indexcache* /tmp/luci-modulecache/* 2>/dev/null || true
i=0
until ubus -t 2 call flujos resumen >/dev/null 2>&1; do
	i=$((i + 1)); [ $i -lt 20 ] || error "el servicio no arrancó; mira: logread -e flujosd"
	sleep 1
done
msg "Listo: Zebes Flujos $(ubus call flujos resumen | jsonfilter -e '@.version') en marcha."
echo "Ábrelo en LuCI › Estado › Flujos de red (si no aparece, cierra sesión y vuelve a entrar)."
