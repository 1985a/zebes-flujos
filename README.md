# Zebes Flujos

**Qué aplicación usa cada equipo de tu red, en un router OpenWrt, sin cargarlo y sin desgastar la flash.**

*[English summary below](#english)*

Zebes Flujos es una alternativa ligera a ntopng para OpenWrt. Mira las conexiones que ya lleva el
kernel (conntrack) y solo los paquetes que dicen *a dónde* va cada conexión (respuestas DNS, saludo
TLS y QUIC). **No inspecciona el contenido** del tráfico. Con eso te dice, por cada equipo: qué
aplicaciones usa, cuánto descarga y sube, desde cuándo, y qué está haciendo ahora mismo.
Todo se ve en LuCI (Estado › Flujos de red).

## Qué hace

- **Aplicaciones y clientes**: tráfico por aplicación (YouTube, WhatsApp, Netflix, Steam… unas 125
  firmas) y por equipo, con gráfica de las últimas 24 horas y velocidad en vivo.
- **Clasificación automática**: por el nombre de la conexión (DNS, SNI de TLS, SNI de QUIC/HTTP3),
  por DNS inverso y por la red del proveedor (rangos de Google, Meta, Amazon, Microsoft, Apple,
  Akamai, Cloudflare, Netflix, TikTok…). Los sitios sin firma se agrupan solos por su dominio.
- **En vivo**: conexiones abiertas agrupadas por equipo y aplicación (un botón **+** despliega cada
  grupo).
- **Historial de 8 días** en la RAM del router, y un **archivador opcional para tu PC** (SQLite) que
  guarda meses.
- **Bloqueo por aplicación, equipo y horario** (nftables), p. ej. «TikTok en la tablet de 22:00 a
  07:00». El acceso al router nunca se bloquea.
- **Avisos al móvil** por ntfy o Telegram: equipo nuevo en la red, equipo que usa su propio DNS
  (DoH/DoT/DNS directo), cámara o NVR «vigilado» que sale a internet o recibe accesos desde fuera,
  consumo alto por hora, aplicación nueva.
- **Nombres y fabricantes**: alias para cada equipo, fabricante por la MAC y detección de MAC privada.
- **Idiomas**: español e inglés; sigue el idioma de LuCI.

## Por qué es ligero

| | |
|---|---|
| Memoria | ~30 MB entre todos sus procesos; se recorta solo para dejar siempre libre el 20 % de la RAM del router (configurable) |
| CPU | ~150 ms cada 10 s en un router con ~700 conexiones abiertas (≈0,4 % de un ARM de 4 núcleos) |
| Flash | **No escribe** mientras funciona: todo vive en RAM (`/tmp`). Solo escribe cuando cambias ajustes desde la página. Opcional: una copia diaria |
| Captura | Solo los paquetes DNS, TLS ClientHello y QUIC Initial (filtro BPF en el kernel), nunca todo el tráfico |

## Requisitos

- OpenWrt **22.03 o más reciente** (probado en 25.12) con LuCI.
- El instalador añade lo que falte: `ucode` y sus módulos, `tcpdump-mini`, `nftables`.
- Opcional: `curl` para los avisos al móvil.
- El lector de QUIC viene compilado para **aarch64, x86_64 y armv7**. En otras arquitecturas
  (MIPS…) todo funciona igual, salvo los nombres de QUIC.
- Flow offloading **desactivado**: con offloading el kernel no cuenta los bytes de cada conexión.

## Instalación

**Opción 1: en el router** (por SSH, como root):

```sh
wget -qO- https://raw.githubusercontent.com/1985a/zebes-flujos/main/instalar-router.sh | sh
```

**Opción 2: desde tu PC** (con este repositorio descargado):

```sh
git clone https://github.com/1985a/zebes-flujos.git
cd zebes-flujos
./instalar.sh root@192.168.1.1        # la IP de tu router
```

Luego entra en LuCI › **Estado › Flujos de red**. Si no aparece, cierra sesión y vuelve a entrar.

El instalador detecta las redes LAN del router (VLAN incluidas) y las pone en `/etc/config/flujos`.
Si actualizas (vuelves a ejecutarlo), **no toca tu configuración** ni tus firmas propias, y añade
el programa a `/etc/sysupgrade.conf` para que sobreviva a una actualización del firmware.

**Opción 3: desde una versión publicada** ([Releases](https://github.com/1985a/zebes-flujos/releases)).
Descarga `zebes-flujos-<versión>.tar.gz`, cópialo al router y ejecuta el instalador que trae dentro:

```sh
scp -O zebes-flujos-0.4.0.tar.gz root@192.168.1.1:/tmp/
ssh root@192.168.1.1 'cd /tmp && tar -xzf zebes-flujos-0.4.0.tar.gz && sh zebes-flujos-0.4.0/instalar-router.sh'
```

O directamente en el router, con internet: `wget -qO- https://raw.githubusercontent.com/1985a/zebes-flujos/main/instalar-router.sh | ZF_VERSION=v0.4.0 sh`

**Desinstalar**: `sh desinstalar.sh` en el router, o `./desinstalar.sh root@192.168.1.1` desde el PC.

## Configuración

`/etc/config/flujos` (todas las opciones están comentadas):

```
config flujos 'main'
	list interfaces 'br-lan'          # una línea por cada red/VLAN a vigilar
	option intervalo '10'             # segundos entre lecturas
	option ram_minima '20'            # % de RAM del router que siempre queda libre
	option memoria_max_mb '64'        # tope del propio servicio
	option quic '1'                   # leer nombres de QUIC (HTTP/3)
	option guardar_flash ''           # vacío = nunca escribe en la flash
	option idioma 'auto'              # idioma de los avisos al móvil (auto = el de LuCI)
```

Tras cambiarla: `/etc/init.d/flujos restart`.

**Firmas propias**: lo que asignes desde la pestaña «Sin clasificar» se guarda en
`/etc/flujos/firmas-extra.json`. Puedes editarlo a mano con el mismo formato que
[`firmas.json`](root/usr/share/flujos/firmas.json):

```json
{
	"apps": {
		"Mi NAS": { "c": "Local", "d": ["nas.ejemplo.lan"], "cidr": ["192.168.1.20/32"] },
		"Mi banco": { "c": "Finanzas", "d": ["mibanco.example"] }
	},
	"puertos": [
		{ "proto": "tcp", "p": 2222, "app": "SSH", "c": "Administración" }
	]
}
```

## Cómo se ve

*Capturas de una red real con los nombres de los equipos, IPs, MACs y dominios cambiados por datos de ejemplo.*

**Aplicaciones**: tráfico de cada aplicación en las últimas 24 horas.

![Pestaña Aplicaciones](docs/capturas/aplicaciones.png)

**Clientes**: cada equipo con su fabricante, velocidad actual y aplicaciones; al pulsarlo se ven su gráfica y los sitios que visita.

![Pestaña Clientes](docs/capturas/clientes.png)

**En vivo**: conexiones abiertas agrupadas por equipo y aplicación; **+** despliega cada grupo.

![Pestaña En vivo](docs/capturas/en-vivo.png)

**Historial**: totales de los últimos 8 días.

![Pestaña Historial](docs/capturas/historial.png)

**Control**: bloqueo por aplicación, equipo y horario, y avisos al móvil.

![Pestaña Control](docs/capturas/control.png)

Un aviso al móvil:

> Equipo nuevo en la red: Galaxy-A15 (192.168.1.77, 3a:1f:c2:00:11:22, MAC privada)

## Archivador en el PC (opcional)

El router guarda 8 días. Para guardar meses, `pc/instalar-archivo.sh root@192.168.1.1` crea en el
router un usuario que **solo** puede leer el historial, y en tu PC un temporizador de systemd que lo
copia cada hora a `~/.local/share/zebes-flujos/historial.sqlite`.

```sh
python3 pc/archivar.py informe --dias 7            # resumen por cliente y aplicación
python3 pc/archivar.py informe --cliente tv-salon --por-dia
```

## Privacidad

- No se mira el contenido de ninguna conexión: solo nombres de destino y bytes.
- Todo queda en tu router (y en tu PC si usas el archivador). Nada se envía a terceros, salvo los
  avisos que tú configures (ntfy/Telegram).
- La página usa los permisos de LuCI (ACL `luci-app-flujos`).

## Para desarrolladores

```
root/                     archivos tal como quedan en el router
  usr/share/flujos/flujosd.uc     el servicio (ucode)
  usr/share/flujos/firmas.json    dominios, puertos y rangos de cada aplicación
  www/.../view/flujos/vista.js    la página de LuCI
quicsni/                  lector de SNI de QUIC (Rust, estático, sin dependencias en el router)
herramientas/             generar-redes.py (rangos por ASN), generar-oui.py (fabricantes), i18n.py
po/<idioma>/flujos.po     traducciones (el texto fuente está en español)
pc/                       archivador SQLite
```

- **Traducir a otro idioma**: crea `po/<código>/flujos.po` vacío, ejecuta
  `python3 herramientas/i18n.py actualizar`, traduce y ejecuta `python3 herramientas/i18n.py compilar`.
- **Recompilar quicsni**: `quicsni/compilar.sh` (necesita `rustup target add` de los tres destinos).
- **Actualizar los rangos de proveedores**: descarga `ip2asn-combined.tsv.gz` de
  [iptoasn.com](https://iptoasn.com) y ejecuta `python3 herramientas/generar-redes.py ip2asn-combined.tsv.gz`.

Datos de terceros: rangos IP de [iptoasn.com](https://iptoasn.com) (PDDL, dominio público) y
fabricantes del [registro OUI del IEEE](https://standards-oui.ieee.org/).

## Licencia

[MIT](LICENSE)

---

<a name="english"></a>
## English

**Zebes Flujos shows which application every device on your network is using, on an OpenWrt
router, with minimal CPU/RAM and no flash wear.** It is a lightweight ntopng alternative: it reads the
kernel's connection tracking and only the packets that reveal *where* a connection goes (DNS
answers, TLS and QUIC ClientHello SNI). Content is never inspected.

Features: per-application and per-client traffic with 24 h charts and live speed; automatic
classification (DNS/SNI/QUIC, reverse DNS, provider IP ranges, automatic grouping of unknown sites
by domain); grouped live connections; 8-day history plus an optional SQLite archiver for your PC;
per-app/per-client/scheduled blocking via nftables; phone alerts through ntfy or Telegram (new
device, own DNS/DoH/DoT, watched cameras reaching the internet, hourly usage, new app); device aliases
and MAC vendors; Spanish and English UI (follows the LuCI language).

Footprint: ~30 MB RAM in total (it keeps at least 20 % of the router's RAM free), ~150 ms CPU every
10 s with ~700 open connections, and **no flash writes** while running.

Install on the router (as root):

```sh
wget -qO- https://raw.githubusercontent.com/1985a/zebes-flujos/main/instalar-router.sh | sh
```

or from a PC: `./instalar.sh root@192.168.1.1`. Then open LuCI › Status › Network flows. Requires
OpenWrt 22.03+ with LuCI; missing packages (ucode modules, tcpdump-mini, nftables) are installed
automatically. Licensed under MIT.

![Applications tab (English)](docs/capturas/aplicaciones-en.png)
