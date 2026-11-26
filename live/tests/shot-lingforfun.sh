#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# FLY for FUN on the x86 desktop: Live boot -> Super (Applications menu) ->
# walk down to Games > Fly for Fun -> Enter -> screendumps while it starts.
#   ./shot-lingforfun.sh [downs] [disk1.img]
# disk1.img (optional): a FAT second disk with home/live/Programs/LingForFun/assets.
set -uo pipefail
OUT=$(cd "$(dirname "$0")" && pwd)/out
DOWNS=${1:-14}
DISK1=${2:-}
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-console/kernel/lingos-wm-x86_64}
W=/tmp/x86lff; rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 512M $W/disk.img
EXTRA=()
[ -n "$DISK1" ] && EXTRA=(-drive file=$DISK1,format=raw,if=ide,index=1)
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
{
  sleep 25; k ret 8; k n 10
  k meta_l 2
  echo "screendump $W/m0.ppm"; sleep 1
  for ((i = 0; i < DOWNS; i++)); do k down 0.3; done
  echo "screendump $W/m1.ppm"; sleep 1
  k ret 15
  echo "screendump $W/f1.ppm"; sleep 1
  sleep 15
  echo "screendump $W/f2.ppm"; sleep 1
  sleep 20
  echo "screendump $W/f3.ppm"; sleep 1
  echo quit
} | timeout 200 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    "${EXTRA[@]}" -serial file:$W/serial.log -display none -monitor stdio -m 2G -cpu max -vga std \
    -nic user,model=e1000 >/dev/null 2>&1
for f in m0 m1 f1 f2 f3; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm $OUT/lff-$f.png && echo "$f ok"; done
tr -d '\000\r' < $W/serial.log | grep -aiE "panic|exception|app:|lingrt|lingforfun|net:|dhcp" | awk '!seen[$0]++' | head -30
