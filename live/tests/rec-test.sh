#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingStationX's recorder (kernel lingdaw/rec.rs) end to end, in QEMU:
# hda-duplex whose capture reads a 440 Hz sine (alsa-lib `file` plugin, as in
# audio-devices.sh) -> `daw rec start` -> the take must hold 440 Hz, be saved
# as a WAV and play back through the engine as an audio clip. A QEMU
# usb-audio device is attached too: USB playback must still come up with the
# bigger event ring, and it has no capture stream, so `auto` stays on HDA.
# (A USB interface's own capture -- the Studio 26c -- needs real hardware.)
# Also lists the embedded instrument patches (the preset browser's files).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/rec-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-mic/kernel/lingos-wm-x86_64}
OUT=$HERE/out/rec-test; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/rectest; PORT=2229
rm -rf $W; mkdir -p $W/iso/boot/grub $W/home
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
python3 - "$W/in.raw" <<'PY'
import math, struct, sys
one = b''.join(struct.pack('<hh', v, v) for v in (int(12000 * math.sin(2 * math.pi * 440 * n / 48000)) for n in range(4800)))
with open(sys.argv[1], 'wb') as f:
    f.write(one * 6000)
PY
cat > $W/home/.asoundrc <<EOF
pcm.lingio {
    type file
    slave.pcm "null"
    file "$W/out.raw"
    infile "$W/in.raw"
    format "raw"
}
EOF
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
HOME=$W/home qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -device intel-hda -device hda-duplex,audiodev=a0 \
  -audiodev alsa,id=a0,out.dev=lingio,in.dev=lingio,out.frequency=48000,in.frequency=48000,out.channels=2,in.channels=2,out.format=s16,in.format=s16 \
  -device qemu-xhci,id=xhci -device usb-audio,audiodev=u0,bus=xhci.0 -audiodev wav,id=u0,path=$W/usb.wav \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
wait_for '^audio:' 90 || { echo "FAIL no audio line"; cat $W/qemu.log; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
run() { echo "== $1"; $SSH "$1" 2>&1 | tr -d '\r'; }
{
  run "audio"
  run "audio in"
  run "daw rec inputs"
  run "daw rec start"
  sleep 3
  run "daw rec status"
  sleep 2
  run "daw rec stop 440"
  run "audio in"
  run "ls apps/lingstation/instruments"
  run "ls apps/lingstation/instruments/Nova"
} | tee $OUT/cmds.txt
echo "== serial (usbaudio / capture / rec)"
serial | grep -a -E "usbaudio|capture|audio: |rec:" | tail -40 | tee $OUT/serial-audio.txt
echo
fail=0
grep -q "rec: recording" $OUT/cmds.txt || { echo "FAIL recording did not start"; fail=1; }
tk=$(grep -o "rec: take.*tonality [0-9.]*" $OUT/cmds.txt | grep -o "tonality [0-9.]*" | awk '{print $2}')
pb=$(grep -o "rec: playback.*tonality [0-9.]*" $OUT/cmds.txt | grep -o "tonality [0-9.]*" | awk '{print $2}')
echo "take 440 Hz tonality: ${tk:-none}   playback tonality: ${pb:-none}"
awk -v t="${tk:-0}" 'BEGIN { exit !(t > 0.8) }' || { echo "FAIL the take is not the 440 Hz input"; fail=1; }
awk -v t="${pb:-0}" 'BEGIN { exit !(t > 0.8) }' || { echo "FAIL the clip does not play back"; fail=1; }
grep -q "on disk" $OUT/cmds.txt || { echo "FAIL take not saved"; fail=1; }
grep -a -q "usbaudio: .*-> active output\|usbaudio: .*available" $W/serial.log || { echo "FAIL USB playback did not attach"; fail=1; }
[ $fail = 0 ] && echo "PASS" || echo "SOME CHECKS FAILED"
