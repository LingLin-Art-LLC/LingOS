#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Settings > Sound device pickers + HD Audio capture, in QEMU.
#
# hda-duplex (one line-out pin + one line-in pin) on an ALSA audiodev whose
# PCM is the alsa-lib `file` plugin: playback lands in out.raw, capture reads
# a 440 Hz sine from in.raw -- so the guest's input meter must move and the
# confirmation blip of an output switch (880 Hz) must show up in out.raw.
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/audio-devices.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-t/kernel/lingos-wm-x86_64}
OUT=$HERE/out/audio-devices; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/audiodev; PORT=2227
rm -rf $W; mkdir -p $W/iso/boot/grub $W/home
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
# 10 minutes of a 440 Hz sine, -8.7 dBFS, for the guest to record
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
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm $OUT/$1.png; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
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
  run "audio pins"
  run "audio in"
  run "audio in use 0"
  run "audio in start"
  sleep 2
  run "audio in"
  sleep 1
  run "audio in"
  run "audio in gain 75"
  run "audio use 0"
  run "audio"
} | tee $OUT/cmds.txt
# Settings > Sound with the live input meter
$SSH "open sound" >/dev/null 2>&1; sleep 3; shot settings-sound
run "audio in" | tee -a $OUT/cmds.txt
run "audio use auto" | tee -a $OUT/cmds.txt
run "audio in stop" | tee -a $OUT/cmds.txt
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "hda:|audio:|panic|fault" | head -40

echo "== checks"
FR=$(grep -a -o '[0-9]* frames captured' $OUT/cmds.txt | awk '{print $1}' | tr '\n' ' ')
echo "frames captured over time: $FR"
LV=$(grep -a -o 'level [0-9]* / 100' $OUT/cmds.txt | awk '{print $2}' | tr '\n' ' ')
echo "input levels: $LV"
python3 - "$W/out.raw" <<'PY'
import math, struct, sys
d = open(sys.argv[1], 'rb').read()
n = len(d) // 4
print('out.raw: %.1f s of audio' % (n / 48000))
s = struct.unpack('<%dh' % (n * 2), d[:n * 4])[0::2]
def goertzel(x, f):
    k = 2 * math.cos(2 * math.pi * f / 48000); a = b = 0.0
    for v in x:
        a, b = v + k * a - b, a
    return math.sqrt(max(0.0, a * a + b * b - k * a * b)) / max(1, len(x))
best = 0.0
for i in range(0, max(0, len(s) - 4800), 4800):
    best = max(best, goertzel(s[i:i + 4800], 880))
print('880 Hz blip (output switch confirmation): %s (goertzel %.1f)' % ('FOUND' if best > 20 else 'missing', best))
PY
grep -q 'capture: running' $OUT/cmds.txt && echo "PASS capture stream runs" || echo "FAIL capture never ran"
