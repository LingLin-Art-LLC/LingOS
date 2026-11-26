#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 desktop: the Packages window in the design-system look (ROYGBIV rule,
# bracketed tab chips, hatched selection). Adaptive: p0 is the open start
# menu (to count rows), then DOWNS (arg 2, default 5) + Enter opens the
# Packages entry and p1/p2 catch the two tabs.
# Kernel: dist-console.
set -uo pipefail
OUT=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$OUT"
# menu rows include category headers: Packages sits at Down x18
DOWNS=${2:-18}
W=/tmp/x86pkg; rm -rf $W; mkdir -p $W/iso/boot/grub
cp ${LINGOS_ROOT}/dist-console/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 128M $W/disk.img
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
{
  sleep 25; k ret 8; k n 8
  k meta_l 2
  echo "screendump $W/p0.ppm"; sleep 1
  for ((i = 0; i < DOWNS; i++)); do k down 0.4; done
  k ret 4
  echo "screendump $W/p1.ppm"; sleep 12
  k s 18
  k tab 2
  echo "screendump $W/p2.ppm"; sleep 1
  echo quit
} | timeout 150 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 1G -cpu max -vga std \
    -netdev user,id=n0 -device e1000,netdev=n0 >/dev/null 2>&1
for f in p0 p1 p2; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/pkgman-$f.png" && echo "$f ok"; done
echo "=== serial (net path) ==="; tr -d '\000' < $W/serial.log | grep -a -iE 'lingfu|sync|dns|arp|tls|reach|catalog|ClientHello|dhcp|lease|gateway|nic' | awk '!seen[$0]++' | head -30
