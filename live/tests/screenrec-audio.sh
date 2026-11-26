#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Screen-recording audio continuity: a looping 440 Hz tone plays as music
# (`audio clock`) while LingDev runs and the screen is recorded (H.264 + AAC);
# the recording's audio is decoded and checked for cuts (waveform jumps) and
# inserted silence. KERNEL=<wm elf>, CARD=hda|ac97, APP=<app to run> (lingdev).
#   wsl.exe -d Arch -- bash -c 'KERNEL=... bash live/tests/screenrec-audio.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-sync/kernel/lingos-wm-x86_64}
CARD=${CARD:-hda}; APP=${APP:-lingdev}; SECS=${SECS:-20}; TAG=${TAG:-new}
OUT=$HERE/out/screenrec-audio-$TAG; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/sraudio-$TAG; PORT=${PORT:-2272}
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 2G $W/disk.img
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
if [ "$CARD" = hda ]; then SND="-device intel-hda -device hda-duplex,audiodev=snd0"; else SND="-device AC97,audiodev=snd0"; fi
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/live.wav,out.frequency=48000 $SND \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
wait_for '^audio:' 90 || { echo "FAIL no audio line"; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
[ -n "$APP" ] && { $SSH "open $APP" >/dev/null 2>&1; sleep 20; }
# the tone: `audio clock` exists in new kernels; older ones get the boot jingle path via `audio test` if present
if [ -z "${FLASH:-}" ]; then
  $SSH "audio clock" 2>&1 | tr -d '\r' | head -2
  sleep 2
  $SSH "screenrec start h264" 2>&1 | tr -d '\r'
  sleep $SECS
else
  # A/V sync: FLASH white frames, each with a 1 kHz beep, 3 s apart
  $SSH "screenrec start h264" 2>&1 | tr -d '\r'
  sleep 3
  for i in $(seq 1 $FLASH); do $SSH "screenrec flash" >/dev/null 2>&1; sleep 3; done
fi
$SSH "screenrec stop" 2>&1 | tr -d '\r' | tee $W/stop.txt
P=$(grep -oE 'home/[^ ]+\.mp4' $W/stop.txt | head -1)
sleep 2
sshpass -e scp -s -P $PORT $O "live@127.0.0.1:${P#home/live/}" $OUT/rec.mp4 2>&1 | tail -2
serial | grep -a "screenrec" | tail -8 | tee $OUT/serial-screenrec.txt
ffprobe -v error -show_entries stream=codec_name,duration:format=duration -of compact $OUT/rec.mp4
ffmpeg -v error -y -i $OUT/rec.mp4 -vn -ac 1 -ar 48000 -f s16le $OUT/rec.pcm
if [ -n "${FLASH:-}" ]; then
  ffmpeg -v error -i $OUT/rec.mp4 -vf "signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=$OUT/yavg.txt" -f null -
  python3 $HERE/screenrec-sync.py $OUT/rec.pcm $OUT/yavg.txt | tee $OUT/result.txt
  exit 0
fi
python3 - $OUT/rec.pcm <<'PY' | tee $OUT/result.txt
import sys, struct, math
d = open(sys.argv[1], 'rb').read(); s = struct.unpack('<%dh' % (len(d) // 2), d); sr = 48000
start = next((i for i, v in enumerate(s) if abs(v) > 2000), None)
if start is None: print("FAIL no tone in the recording"); sys.exit()
end = len(s) - 1
while end > start and abs(s[end]) < 2000: end -= 1
seg = s[start:end]
amp = max(abs(v) for v in seg[:4800])
# a clean 440 Hz sine moves at most 2*pi*440/48000*amp per sample (+ AAC slop)
lim = 2 * math.pi * 440 / sr * amp * 1.6 + 300
jumps = [i for i in range(1, len(seg)) if abs(seg[i] - seg[i-1]) > lim]
run = 0; gaps = []
for i, v in enumerate(seg):
    if abs(v) < amp * 0.05: run += 1
    else:
        if run >= 96: gaps.append((i - run, run))
        run = 0
# merge jumps closer than 10 ms into one event
ev = []
for j in jumps:
    if not ev or j - ev[-1] > 480: ev.append(j)
print("tone %.2f s in the file (amp %d): %d cuts (waveform jumps), %d silent gaps >= 2 ms" % (len(seg) / sr, amp, len(ev), len(gaps)))
for j in ev[:8]: print("  cut at %.3f s" % ((start + j) / sr))
for g in gaps[:8]: print("  gap at %.3f s, %.1f ms" % ((start + g[0]) / sr, g[1] * 1000 / sr))
print("PASS" if not ev and not gaps else "CHOPPY")
PY
