#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingOS app feature + visual suite (x86 desktop kernel, headless QEMU, WSL Arch).
#
#   KERNEL=<wm elf>  APPS="lingstation lingmodeler lingdev"  OUT=<dir>   (all optional)
#   wsl.exe -d Arch -- bash live/tests/app-suite.sh
#
# Boots the desktop at 1920x1080, signs in as live/live, then over SSH:
#   daw selftest      every LingStationX instrument kind sounds, on pitch, decays
#   daw render        the open project renders to WAV + FLAC (no "already running")
#   daw clock         the playhead follows the audio clock: per-frame step error,
#                     backward steps, audio-clocked frames, while LingStationX draws
#   open <app>        each app, then a QEMU screendump -> OUT/lingos-<app>.png
# AC97 output is captured to OUT/audio.wav and checked for sound during playback.
# The Windows side of the visual test is win-capture.py + compare-shots.py
# (run-parity.ps1 does both halves).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-t/kernel/lingos-wm-x86_64}
APPS=${APPS:-"lingstation lingmodeler lingdev"}
OUT=${OUT:-$HERE/out/app-suite}
W=/tmp/appsuite
PORT=2224
mkdir -p "$OUT"; rm -f "$OUT"/*
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel at $KERNEL"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
# a FAT32 data disk (media/disk1): renders too big for the ~16 MiB system disk land here
truncate -s 512M $W/fat.img; mformat -i $W/fat.img -F -v LINGDATA :: || { echo "mformat failed"; exit 1; }
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > $W/mon.log &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -drive file=$W/fat.img,format=raw,if=ide,index=1,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 -device AC97,audiodev=snd0 \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 1.5; ffmpeg -y -loglevel error -i "$W/$1.ppm" "$OUT/$1.png"; }
quit_app() { # back to the desktop: each app quits on Esc or Ctrl+Q
  local i
  for i in 1 2 3 4; do
    $SSH running 2>/dev/null | grep -q "no apps running" && return 0
    if [ $((i % 2)) = 1 ]; then echo "sendkey esc" >&3; else echo "sendkey ctrl-q" >&3; fi
    sleep 4
  done
  $SSH running 2>/dev/null | grep -q "no apps running"
}
open_app() { # open <app> and check it is the one in front
  local i
  for i in 1 2 3; do
    $SSH open $1 2>&1 | tr -d '\r' | grep -q "asked the desktop" && break
    sleep 3
  done
  sleep ${2:-25}
  $SSH running 2>/dev/null | tr -d '\r' | grep -qi "$1"
}
cleanup() { echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null; }
trap cleanup EXIT

echo "== boot + sign in"
wait_for '^audio:' 90; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { bad "desktop never came up"; serial | tail -20; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60 || bad "sign-in"
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH pwd >/dev/null 2>&1 && ok "ssh login" || { bad "ssh login"; exit 1; }
# minutes of SSH-driven renders are "idle" to the desktop: no idle lock in this run
$SSH idle-lock 0 2>&1 | tr -d "\r"
shot lingos-desktop

echo "== LingStationX synths (daw selftest)"
$SSH daw selftest 2>&1 | tr -d '\r' | tee $OUT/daw-selftest.txt
grep -q " 0 failed" $OUT/daw-selftest.txt && ok "every instrument kind sounds on pitch" || bad "daw selftest: $(grep -c FAIL $OUT/daw-selftest.txt) kinds failed"

for app in $APPS; do
  echo "== $app"
  open_app $app 25 && ok "$app opened" || bad "$app did not open"
  shot lingos-$app
  # the kernel profiler: 300 presented frames of this app, split by stage
  $SSH prof 300 >/dev/null 2>&1; sleep 12
  $SSH prof show 2>&1 | tr -d '\r' > $OUT/prof-$app.txt
  echo "  prof: $(grep -i -m2 -E 'frame|fps' $OUT/prof-$app.txt | tr '\n' ' ')"
  if [ "$app" = lingstation ]; then
    echo "== playhead sync + render (LingStationX open, drawing)"
    $SSH daw clock reset >/dev/null 2>&1
    $SSH daw play 2>&1 | tr -d '\r'
    sleep 10
    shot lingos-lingstation-playing
    $SSH prof 300 >/dev/null 2>&1; sleep 7
    $SSH prof show 2>&1 | tr -d '\r' > $OUT/prof-lingstation-playing.txt
    $SSH daw clock 2>&1 | tr -d '\r' | tee $OUT/daw-clock.txt
    $SSH perf 2>&1 | tr -d '\r' > $OUT/perf-lingstation-playing.txt
    $SSH daw stop >/dev/null 2>&1
    src=$(grep -o 'source [a-z]*' $OUT/daw-clock.txt | awk '{print $2}')
    avg=$(grep -o 'step error avg [0-9.]*' $OUT/daw-clock.txt | awk '{print $4}')
    back=$(grep -o 'backward steps [0-9]*' $OUT/daw-clock.txt | awk '{print $3}')
    frames=$(grep -o 'playhead: [0-9]*' $OUT/daw-clock.txt | awk '{print $2}')
    [ "$src" = audio ] && ok "playhead follows the audio clock" || bad "playhead source: ${src:-none}"
    [ "${frames:-0}" -gt 100 ] && ok "UI drew $frames playhead frames in 10 s" || bad "only ${frames:-0} playhead frames in 10 s"
    # < 3 ms of music per frame step: about half a pixel at the Arranger's default zoom (QEMU timing noise alone is 1-2 ms)
    awk "BEGIN{exit !(${avg:-99} < 3.0)}" && ok "playhead step error avg ${avg} ms (< 3 ms)" || bad "playhead step error avg ${avg:-?} ms"
    [ "${back:-1}" = 0 ] && ok "playhead never steps backward" || bad "playhead stepped backward ${back:-?} times"
    $SSH daw render Music/suite.wav 16 2>&1 | tr -d '\r' | tee $OUT/render-wav.txt
    grep -q "state 2" $OUT/render-wav.txt && ok "render WAV" || bad "render WAV"
    $SSH daw render Music/suite.flac 24 2>&1 | tr -d '\r' | tee $OUT/render-flac.txt
    grep -q "state 2" $OUT/render-flac.txt && ok "render FLAC" || bad "render FLAC"
  fi
  # `close` only reaches the desktop while it is in front: quit the app with its own key
  quit_app || bad "$app did not quit back to the desktop"
done

echo "== LingModeler: generate a human (Character Base Body, rig on) -- the reported crash"
printf -- '--do 60,cg.body' > $W/lm-args
sshpass -e scp -s -P $PORT $O $W/lm-args live@127.0.0.1:Programs/LingModeler/args >/dev/null 2>&1 || bad "could not place the LingModeler args file"
if ! open_app lingmodeler 20; then
  bad "LingModeler did not open for the generate-a-human test"
fi
shot lingos-lingmodeler-body-dialog
echo "sendkey ret" >&3
sleep 45; shot lingos-lingmodeler-human
# the body really got made: the generator logs nothing, so check the app is still
# the one in front and the kernel is alive (the old crash panicked the kernel)
if ! $SSH running 2>/dev/null | grep -qi lingmodeler; then
  bad "LingModeler is gone after generating a human"
elif serial | grep -a -q -E 'out of memory|KERNEL PANIC|panic'; then
  bad "generating a human brought the kernel down: $(serial | grep -a -E 'out of memory|panic' | head -1)"
elif $SSH pwd >/dev/null 2>&1; then
  ok "generated a human and the system is still up"
else
  bad "the system stopped answering after generating a human"
fi
$SSH prof 120 >/dev/null 2>&1; sleep 10; $SSH prof show 2>&1 | tr -d '\r' > $OUT/prof-lingmodeler-human.txt
quit_app
$SSH rm Programs/LingModeler/args >/dev/null 2>&1

serial | grep -a -E 'panic|fault|#GP|#PF' | head -5 > $OUT/faults.txt
serial | grep -a 'builtin not implemented' | sort | uniq -c | sort -rn > $OUT/missing-builtins.txt
echo "  missing builtins hit: $(wc -l < $OUT/missing-builtins.txt) (see missing-builtins.txt)"
[ -s $OUT/faults.txt ] && bad "kernel faults: $(head -2 $OUT/faults.txt)" || ok "no kernel faults"
cleanup; trap - EXIT; sleep 1
cp $W/serial.log $OUT/serial.log
# the renders, read off the data disk by the host (too big for lingfs, so the kernel put them there)
for f in suite.wav suite.flac; do
  mcopy -n -i $W/fat.img "::LingOS Renders/$f" $OUT/$f 2>/dev/null
      if [ -s $OUT/$f ] && ffmpeg -v error -i $OUT/$f -af volumedetect -f null - 2>$OUT/$f.vol.txt; then
        ffmpeg -i $OUT/$f -af volumedetect -f null - 2>&1 | grep -E 'mean_volume|max_volume' | tr '\n' ' ' > $OUT/$f.vol.txt
        mean=$(grep -o 'mean_volume: [-0-9.]*' $OUT/$f.vol.txt | awk '{print $2}')
        awk "BEGIN{exit !(${mean:--99} > -50)}" && ok "$f decodes, mean ${mean} dB" || bad "$f is silent (${mean:-?} dB)"
      else
        bad "$f missing or does not decode: $(head -c 200 $OUT/$f.vol.txt 2>/dev/null)"
      fi
    done
python3 - "$W/audio.wav" <<'PY' && ok "AC97 output had sound during playback" || bad "AC97 output silent"
import sys, struct, os
p = sys.argv[1]; d = open(p, 'rb').read()
if len(d) < 1000: sys.exit(1)
x = struct.unpack('<%dh' % ((len(d) - 44) // 2), d[44:44 + ((len(d) - 44) // 2) * 2])
peak = max(abs(v) for v in x[::7]) if x else 0
print(f"  audio.wav {len(d)//1024} KiB, peak {peak}")
sys.exit(0 if peak > 1000 else 1)
PY
echo "== $pass passed, $fail failed  (shots + logs in $OUT)"
[ $fail -eq 0 ]
