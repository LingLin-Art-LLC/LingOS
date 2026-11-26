#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Files paste as a background job: a 24 MB copy on a FAT data disk must finish
# intact while the desktop keeps drawing (it used to freeze it for the whole copy).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/bgcp-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-t/kernel/lingos-wm-x86_64}
OUT=$HERE/out/k12; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/k12; PORT=2226
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
truncate -s 512M $W/fat.img; mformat -i $W/fat.img -F -v LINGDATA ::
head -c 24M /dev/urandom > $W/big.bin; mcopy -i $W/fat.img $W/big.bin ::big.bin
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -drive file=$W/fat.img,format=raw,if=ide,index=1,cache=unsafe \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std -device intel-hda -device hda-duplex,audiodev=a0 -audiodev wav,id=a0,path=/tmp/k12/out.wav \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
wait_for '^audio:' 90; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
for c in "audio" "audio pins" "audio tone" "prof 120"; do echo "== $c"; $SSH "$c" 2>&1 | tr -d '\r'; done | tee $OUT/cmds.txt
sleep 3; echo "screendump $W/after.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/after.ppm $OUT/after.png
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "hda:|panic|fault|netmedia|\[image\]" | head -30
ls -la $W/out.wav 2>/dev/null
