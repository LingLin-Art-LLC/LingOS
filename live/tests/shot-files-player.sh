#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 desktop: the Terminal must not start music; Files (double-click, Ctrl /
# Shift multi-select, drag-and-drop, resize, Recent) and Now Playing's
# visualizer. AC'97 output is captured to $W/audio.wav for the music check.
# Steps are driven by STEPS (a phase name), see below; screenshots go to out/fp-*.png.
# Kernel: dist-sk (ling build kernel/x86_64-wm --platform kernel --out dist-sk)
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
OUT=$T/out; mkdir -p "$OUT"
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
QM="python3 $T/qmp-mouse.py"
W=/tmp/x86fp; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 128M $W/disk.img
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
shot() { echo "screendump $W/$1.ppm"; sleep 1; echo "$1" >> $W/shots; }
# absolute pointer: home, then relative
PX=0; PY=0
at() { $QM $W/qmp home >/dev/null 2>&1; sleep 0.3; $QM $W/qmp move $1 $2 >/dev/null 2>&1; PX=$1; PY=$2; sleep ${3:-0.6}; }
mv_to() { $QM $W/qmp move $(( $1 - PX )) $(( $2 - PY )) >/dev/null 2>&1; PX=$1; PY=$2; sleep ${3:-0.4}; }
m() { $QM $W/qmp "$@" >/dev/null 2>&1; }
touch $W/shots
export QM_STEP=${QM_STEP:-20} QM_DELAY=${QM_DELAY:-0.08}
T0=$(date +%s.%N)
mark() { awk "BEGIN{print \"$1\", $(date +%s.%N) - $T0}" >> $W/marks; }
{
  sleep 20; k ret 6
  k y 27
  for c in l i v e; do k $c 0.4; done; k ret 10
  shot d0
  source $T/fp-steps.sh
  echo quit
} | timeout ${TMO:-400} qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 4G -smp 4 ${QACCEL:--enable-kvm -cpu host} -vga std \
    -audiodev wav,id=snd0,path=$W/audio.wav -device AC97,audiodev=snd0 \
    -qmp unix:$W/qmp,server,nowait >/dev/null 2>&1
for f in $(cat $W/shots); do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/fp-$f.png"; done
ls $OUT | grep '^fp-' | tr '\n' ' '; echo
cp $W/audio.wav $OUT/fp-audio.wav 2>/dev/null
cp $W/marks $OUT/fp-marks.txt 2>/dev/null
echo "=== serial (faults) ==="
tr -d '\000' < $W/serial.log | grep -a -iE 'panic|fault|exception|#GP|#PF|abort' | head -20
echo "=== serial (app/recent) ==="
tr -d '\000' < $W/serial.log | grep -a -E '^app:|audio' | tail -15
