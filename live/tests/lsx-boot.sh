#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Boot the x86 LingOS desktop for the LingStationX tests and keep it running
# (drive it with lsx-ctl.sh, or run lsx-fx-test.sh / lsx-edit-test.sh against it).
#
#   KERNEL=<wm elf>   wsl.exe -d Arch -- bash live/tests/lsx-boot.sh
#
# Disks: a 1 GiB system disk (lingfs, home) and a FAT32 data disk = media/disk1
# ($W/fat.img, readable from the host with mtools while QEMU runs: the tests'
# renders and saved projects land there). AC97 output -> $W/audio.wav.
# QMP for the mouse at $W/qmp. Signs in as live/live, prints READY, touches $W/ready.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-lsx/kernel/lingos-wm-x86_64}
W=${W:-/tmp/lsxtest}; PORT=${PORT:-2280}
OUT=${OUT:-$HERE/out/lsx}; mkdir -p "$OUT"
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel at $KERNEL"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
truncate -s 512M $W/fat.img; mformat -i $W/fat.img -F -v LINGDATA :: || { echo "mformat failed"; exit 1; }
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > $W/monitor.log &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -drive file=$W/fat.img,format=raw,if=ide,index=1,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 -device AC97,audiodev=snd0 \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 -qmp unix:$W/qmp,server,nowait >$W/qemu.log 2>&1 &
QPID=$!
echo $QPID > $W/qemu.pid
: > $W/cmds
tail -n +1 -f $W/cmds > $W/mon.in &
TPID=$!
trap 'kill $TPID 2>/dev/null; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
k() { echo "sendkey $1" >> $W/cmds; sleep ${2:-0.4}; }
wait_for '^audio:' 90 || { echo "FAIL no audio line"; cat $W/qemu.log; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 180 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
$SSH 'ls media' 2>&1 | tr -d '\r'
touch $W/ready
echo "READY"
wait $QPID
