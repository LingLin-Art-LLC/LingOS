#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 desktop: hovering a taskbar preview tile (reported to crash LingOS).
# Signs in as live/live, opens Settings from the menu (System > Settings),
# then moves the pointer over the bottom-left tile over QMP and watches the
# serial log for a fault.
# Kernel: dist-sk (ling build kernel/x86_64-wm --platform kernel --out dist-sk)
set -uo pipefail
OUT=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$OUT"
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
QK="python3 $(cd "$(dirname "$0")" && pwd)/qmp-keys.py"
QM="python3 $(cd "$(dirname "$0")" && pwd)/qmp-mouse.py"
W=/tmp/x86tb; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 128M $W/disk.img
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
{
  # the same opening as the working benchmark: locale picker (Enter), the
  # first-boot "start the SSH server at boot?" question (y), then the password
  sleep 20; k ret 6
  k y 27
  for c in l i v e; do k $c 0.4; done; k ret 10
  echo "screendump $W/t0.ppm"; sleep 1      # desktop
  # open a desktop window with the mouse: menu (top-left), then MENU_CLICKS
  $QM $W/qmp home >/dev/null 2>&1; sleep 0.5
  $QM $W/qmp move 40 14 >/dev/null 2>&1; sleep 0.5; $QM $W/qmp click >/dev/null 2>&1; sleep 2
  echo "screendump $W/tm.ppm"; sleep 1      # the menu
  # absolute points, reached by relative moves from the last one (horizontal
  # first, so a hover flyout stays open on the way)
  px=40; py=14
  for xy in ${MENU_CLICKS:-}; do
    nx=${xy%,*}; ny=${xy#*,}
    $QM $W/qmp move $((nx - px)) 0 >/dev/null 2>&1; sleep 0.6
    $QM $W/qmp move 0 $((ny - py)) >/dev/null 2>&1; sleep 0.8
    $QM $W/qmp click >/dev/null 2>&1; sleep 3
    px=$nx; py=$ny
  done
  echo "screendump $W/t1.ppm"; sleep 1      # a window open, its tile in the taskbar
  # hover the first taskbar tile (130x86 at x=6, y=h-90)
  $QM $W/qmp home >/dev/null 2>&1; sleep 1
  $QM $W/qmp move 70 ${TILE_Y:-1030} >/dev/null 2>&1; sleep 4
  echo "screendump $W/t2.ppm"; sleep 1      # pointer over the tile
  $QM $W/qmp move 60 0 >/dev/null 2>&1; sleep 3
  echo "screendump $W/t3.ppm"; sleep 1
  # the way a hand does it: down to the bottom edge (the dock slides out over
  # the tiles), then back left across them
  $QM $W/qmp move 0 200 >/dev/null 2>&1; sleep 3
  echo "screendump $W/t4.ppm"; sleep 1
  for s in 1 2 3 4 5 6; do $QM $W/qmp move -20 -6 >/dev/null 2>&1; sleep 0.7; done; sleep 3
  echo "screendump $W/t5.ppm"; sleep 1
  echo quit
} | timeout 240 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 4G -smp 4 ${QACCEL:--enable-kvm -cpu host} -vga std \
    -qmp unix:$W/qmp,server,nowait >/dev/null 2>&1
for f in t0 tm t1 t2 t3 t4 t5; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/tbhover-$f.png" && echo "$f ok"; done
echo "=== serial (faults) ==="
tr -d '\000' < $W/serial.log | grep -a -iE 'panic|fault|exception|#GP|#PF|rip|halt|abort' | head -30
echo "=== serial tail ==="
tr -d '\000' < $W/serial.log | tail -15
