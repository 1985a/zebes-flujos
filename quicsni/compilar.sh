#!/bin/sh
# Compila quicsni (estático) para los routers más comunes y lo deja en root/usr/libexec/flujos/:
#   quicsni-aarch64  (ARM 64 bits: Qualcomm IPQ807x/IPQ60xx, MediaTek Filogic, Raspberry Pi 4/5…)
#   quicsni-x86_64   (PC / máquina virtual)
#   quicsni-armv7    (ARM 32 bits: IPQ40xx, MT7623, Raspberry Pi 2/3 con sistema de 32 bits…)
# En otras arquitecturas (MIPS…) el servicio funciona igual, solo sin leer los nombres de QUIC.
# Requiere: rustup target add aarch64-unknown-linux-musl x86_64-unknown-linux-musl armv7-unknown-linux-musleabihf
set -e
cd "$(dirname "$0")"
cargo test -q
# sin rutas de este PC dentro de los binarios (los mensajes de pánico llevan la ruta de cada fuente)
export RUSTFLAGS="-C target-feature=+crt-static --remap-path-prefix=$HOME=/home --remap-path-prefix=$HOME/.cargo/registry/src=/cargo --remap-path-prefix=$HOME/.rustup=/rustup --remap-path-prefix=$(pwd)=/quicsni"
mkdir -p ../root/usr/libexec/flujos
for t in aarch64-unknown-linux-musl:aarch64 x86_64-unknown-linux-musl:x86_64 armv7-unknown-linux-musleabihf:armv7; do
	cargo build -q --release --target "${t%%:*}"
	cp "target/${t%%:*}/release/quicsni" "../root/usr/libexec/flujos/quicsni-${t##*:}"
done
rm -f ../root/usr/libexec/flujos/quicsni
ls -l ../root/usr/libexec/flujos/
