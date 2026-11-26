#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86: record the screen over SSH (screenrec start / stop), fetch the video (.mp4 H.264 by default,
# .avi with CODEC=mjpeg), ffprobe it.
#   KDIR=<dist dir>   Output: live/tests/out/screenrec/
set -uo pipefail
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
CODEC=${CODEC:-h264}
OUT=$(cd "$(dirname "$0")" && pwd)/out/screenrec; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/screenrec; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p 2223 $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 -enable-kvm -cpu host -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:2223-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
wait_for '^audio:' 60; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 90; sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 30; sleep 6
for i in $(seq 1 20); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH screenrec start $CODEC 2>&1 | tr -d '\r'
# move things on screen while it records: open the Applications menu, wait, close it
sleep 1; k meta_l 1.5; k esc 0.5; k right 0.4; sleep 1
$SSH screenrec status 2>&1 | tr -d '' | tee $W/status.txt
$SSH screenrec stop 2>&1 | tr -d '\r' | tee $W/stop.txt
P=$(cat $W/status.txt $W/stop.txt | grep -oE 'home/[^ ]+\.(avi|mp4)' | head -1)
EXT=${P##*.}
echo "path: $P"
sshpass -e scp -P 2223 $O "live@127.0.0.1:${P#home/live/}" $OUT/rec.$EXT 2>&1 | tail -2
echo quit >&3; sleep 1; kill $QPID 2>/dev/null
serial | grep -a -E 'screenrec|panic|fault' | head
ls -la $OUT
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,nb_frames:format=duration -of compact $OUT/rec.$EXT
ffmpeg -v error -i $OUT/rec.$EXT -f null - && echo "decodes clean"
ffmpeg -v error -y -ss 3 -i $OUT/rec.$EXT -frames:v 1 $OUT/frame3s.png
