#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Per-core load + LingSys core tile map: boot with 8 CPUs, print `cores` over SSH
# (idle, then under `cores burn`), open LingSys on its CPU tab, click a core tile
# through QMP, and screendump each step.
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/lingsys-cores.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-sys3/kernel/lingos-wm-x86_64}
SMP=${SMP:-8}
OUT=$HERE/out/lingsys-cores; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/lscores; PORT=2227
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -qmp unix:$W/qmp.sock,server,nowait \
  -m 4G -smp $SMP $ACCEL -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm $OUT/$1.png; }
QM() { python3 $HERE/qmp-mouse.py $W/qmp.sock "$@"; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
wait_for '^audio:' 90; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
serial | grep -a -E '^smp:|^cpu:' | tee $OUT/smp.txt
echo "== cores (idle desktop)"; $SSH cores 2>&1 | tr -d '\r' | tee $OUT/cores-idle.txt
$SSH open lingsys >/dev/null 2>&1; sleep 8
k 2 2
shot lingsys-cpu-idle
# a staircase load in the background while we look
( $SSH cores burn 25 2>&1 | tr -d '\r' > $OUT/cores-burn.txt ) &
BURN=$!
sleep 6
shot lingsys-cpu-burn
# click core 5's tile: at 1920x1080 the map is one row of 88-px tiles from x=902, y=202
# (tile k: x = 902 + k * 94; k = 0 is ALL, so core 5 is k = 6)
QM home; sleep 0.5; QM move ${TX:-1510} ${TY:-246}; sleep 0.5; QM click; sleep 3
shot lingsys-core5-click
# the keyboard path: right twice more -> core 7
k right 0.6; k right 2
shot lingsys-core7-keys
wait $BURN; echo "== cores burn result"; cat $OUT/cores-burn.txt
k 1 2; shot lingsys-overview
k 3 2; shot lingsys-gpu
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "panic|fault|builtin not implemented" | head -5
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
echo "== done: $OUT"
