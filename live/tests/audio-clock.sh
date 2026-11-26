#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# The audible audio clock (mixer.rs / sfx.rs): music_pos reports what the
# speaker plays, not the render cursor a queue ahead, and the adaptive queue
# stays short without dropouts. Boots the desktop, starts a looping 440 Hz test
# tone as music (`audio clock`), samples the clock over SSH, records the output
# (AC97 or HDA: CARD=ac97|hda) and checks the recording for gaps.
#   wsl.exe -d Arch -- bash -c 'CARD=hda KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/audio-clock.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-sync/kernel/lingos-wm-x86_64}
CARD=${CARD:-ac97}
OUT=$HERE/out/audio-clock-$CARD; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/aclock-$CARD; PORT=${PORT:-2270}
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
if [ "$CARD" = hda ]; then SND="-device intel-hda -device hda-duplex,audiodev=snd0"; else SND="-device AC97,audiodev=snd0"; fi
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 $SND \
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
serial | grep -a "^audio:" | head -3 | tee $OUT/card.txt
# APP=<name> opens an app first (its frame loop then drives the audio pump)
[ -n "${APP:-}" ] && { $SSH "open $APP" >/dev/null 2>&1; sleep ${APPWAIT:-20}; }
T0=$(date +%s.%N)
{
  for i in $(seq 1 ${SAMPLES:-12}); do
    printf '%s ' "$(echo "$(date +%s.%N) - $T0" | bc)"; $SSH "audio clock" 2>&1 | tr -d '\r'
    sleep 0.7
  done
} | tee $OUT/clock.txt
echo quit >&3
for i in $(seq 1 30); do kill -0 $QPID 2>/dev/null || break; sleep 0.5; done
cp $W/audio.wav $OUT/audio.wav 2>/dev/null
python3 - "$OUT/audio.wav" <<'PY' | tee $OUT/wav.txt
import sys, struct
# QEMU's wav backend leaves the RIFF sizes at 0 unless it exits cleanly: read the PCM after the 44-byte header
d = open(sys.argv[1], 'rb').read()[44:]; ch = 2; sr = 48000
d = d[:len(d) // 4 * 4]
s = struct.unpack('<%dh' % (len(d) // 2), d)[::ch]
# find the tone: first sample above 2000
start = next((i for i, v in enumerate(s) if abs(v) > 2000), None)
if start is None: print("FAIL no tone in the recording"); sys.exit()
# silent runs (>= 3 ms with |v|<200) after the tone started = dropouts
run = 0; gaps = []
for i in range(start, len(s)):
    if abs(s[i]) < 200: run += 1
    else:
        if run >= sr * 3 // 1000: gaps.append((i - run, run))
        run = 0
tail_ok = run  # trailing silence after quit is fine
print("tone from %.3f s, %.2f s recorded after it, %d dropouts" % (start / sr, (len(s) - start) / sr, len(gaps)))
for g in gaps[:10]: print("  dropout at %.3f s, %.1f ms" % (g[0] / sr, g[1] * 1000 / sr))
PY
