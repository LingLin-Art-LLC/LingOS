#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86: does Shift give capitals? Types "Hello WORLD!" into the Terminal and into
# Messenger. KBD=usb puts a USB keyboard on an xHCI controller (QEMU sends
# sendkey to the newest keyboard), otherwise the PS/2 one.
# Kernel: dist-sk (ling build kernel/x86_64-wm --platform kernel --out dist-sk)
set -uo pipefail
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
KBD=${KBD:-ps2}
OUT=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$OUT"
W=/tmp/shift-$KBD; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 256M $W/disk.img
USB=""; [ "$KBD" = usb ] && USB="-device qemu-xhci,id=xhci -device usb-kbd,bus=xhci.0"
k() { echo "sendkey $1"; sleep ${2:-0.45}; }
hello() { k shift-h; k e; k l; k l; k o; k spc; k shift-w; k shift-o; k shift-r; k shift-l; k shift-d; k shift-1; }
{
  sleep 20; k ret 6; k y 27
  k l; k i; k v; k e; k ctrl-s 1
  echo "screendump $W/s0.ppm"; sleep 1    # the typed password, shown
  [ "${STOP_AT_LOGIN:-0}" = 1 ] && { k shift-h; k e; k shift-y 1; echo "screendump $W/s0b.ppm"; sleep 1; echo quit; }
  k ret 10
  [ "${TERM_TEST:-0}" = 1 ] && { k right 0.6; k right 0.6; k right 0.6; k right 0.6; k ret 12; k ret 2; k e; k c; k h; k o; k spc; hello; k ret 3; echo "screendump $W/s1.ppm"; sleep 1; }
  # Messenger: dock Right x12 (index 11), Enter
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do k right 0.5; done; k ret 15
  echo "screendump $W/s2.ppm"; sleep 1
  hello; sleep 2
  echo "screendump $W/s3.ppm"; sleep 1
  echo quit
} | timeout 300 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 4G -smp 2 -enable-kvm -cpu host -vga std $USB >/dev/null 2>&1
for f in s0 s0b s1 s2 s3; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/shift-$KBD-$f.png" && echo "$f ok"; done
tr -d '\000' < $W/serial.log | grep -a -iE 'xhci|keyboard|panic|fault' | head -10
