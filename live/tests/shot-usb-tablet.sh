#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86: the USB absolute-pointer path (drivers/hiddigi.rs + xhci HidKind::Pen). Boots the WM kernel with
# QEMU's usb-tablet on an xHCI controller (QMP "abs" events reach only the tablet, not the PS/2 mouse),
# signs in and points at three absolute spots (screendump each: the cursor must sit exactly there). The serial log must show "absolute pointer interface (tablet)" and
# "USB PEN / TABLET READY". QEMU has no pressure pen: a real Cintiq's pressure / tilt / eraser path
# (pen samples -> art_pen_pump) is only unit-tested (hiddigi.rs tests) until tried on hardware.
# Kernel: dist-sk (ling build kernel/x86_64-wm --platform kernel --out dist-sk)
set -uo pipefail
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
OUT=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$OUT"
W=/tmp/usbtab; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 256M $W/disk.img
QMP=$W/qmp.sock
# abs X Y (0..1 of the screen) [down|up]: one QMP input-send-event
abs() {
  python3 - "$QMP" "$@" <<'PY'
import json, socket, sys
path, x, y = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
btn = sys.argv[4] if len(sys.argv) > 4 else ""
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(path); f = s.makefile("rw")
f.readline(); f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
ev = [{"type": "abs", "data": {"axis": "x", "value": int(x * 32767)}}, {"type": "abs", "data": {"axis": "y", "value": int(y * 32767)}}]
if btn:
    ev.append({"type": "btn", "data": {"down": btn == "down", "button": "left"}})
f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n"); f.flush(); f.readline()
PY
}
k() { echo "sendkey $1"; sleep ${2:-0.45}; }
{
  sleep 20; k ret 6; k y 27
  k l; k i; k v; k e; k ret 10
  abs 0.5 0.5 >&2; sleep 1; echo "screendump $W/c1.ppm"; sleep 1      # cursor at the centre
  abs 0.25 0.75 >&2; sleep 1; echo "screendump $W/c2.ppm"; sleep 1    # a quarter in, three quarters down
  abs 0.9 0.1 >&2; sleep 1; echo "screendump $W/c3.ppm"; sleep 1      # top right
  echo quit
} | timeout 200 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -qmp unix:$QMP,server=on,wait=off -m 4G -smp 2 -enable-kvm -cpu host -vga std \
    -device qemu-xhci,id=xhci -device usb-kbd,bus=xhci.0 -device usb-tablet,bus=xhci.0 >/dev/null 2>&1
for f in c1 c2 c3; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/usbtab-$f.png" && echo "$f ok"; done
tr -d '\000' < $W/serial.log | grep -a -iE 'tablet|pen|absolute|mouse|panic|fault' | head -12
