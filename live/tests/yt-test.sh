#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# YouTube in Horizon on LingOS, end to end (x86 desktop in QEMU, real internet through SLIRP):
#  1. the watch page (the YouTube app's own search header, the Download buttons) and playback:
#     the picture advances and the AC97 output carries sound;
#  2. Download video (MP4): the Save dialog (Videos, the title as the name), Enter, the kernel joins
#     YouTube's H.264 + AAC streams into one MP4 on the "LingOS Data" volume;
#  3. Audio only: FLAC and WAV (the FLAC one through the dialog, the WAV one with the `ytsave` command);
#  4. the saved MP4 plays in LingOS's own media player (the Files app's, `media open`);
#  5. the files are copied out of the disk image and checked with ffprobe, ffmpeg and flac -t.
# The test video is Blender Studio's "CHARGE" (CC BY 4.0, 4:23).
#   wsl.exe -d Arch -- bash live/tests/yt-test.sh     (KERNEL=... to pick a kernel)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-yt/kernel/lingos-wm-x86_64}
VID=${VID:-UXqq0ZvbOnk}
OUT=$HERE/out/yt; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/yttest; PORT=2250
rm -rf $W; mkdir -p $W/iso/boot/grub $W/mnt
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
# the user's PC layout: a disk with the LingOS partition and the exFAT "LingOS Data" one (home/ lives there)
truncate -s 2G $W/sata.img
sgdisk -o -n 1:2048:+128M -t 1:8F6E4C2A-1D3B-4A57-9C8E-4C494E474653 -c 1:LingOS -n 2:0:0 -t 2:0700 -c 2:"LingOS Data" $W/sata.img >/dev/null
LO=$(losetup -fP --show $W/sata.img); mkfs.exfat -L LingOSData ${LO}p2 >/dev/null; losetup -d $LO
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
# finished downloads so far ("[ytsave] <id>: saved ..." or its error)
saves() { serial | grep -a -c -E '^\[ytsave\] [A-Za-z0-9_-]{11}: '; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > $W/monitor.log &
qemu-system-x86_64 -boot d -cdrom $W/t.iso \
  -device ahci,id=ahci -drive if=none,id=sd,file=$W/sata.img,format=raw,cache=writethrough -device ide-hd,drive=sd,bus=ahci.0 \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 6G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 -device AC97,audiodev=snd0 \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 -qmp unix:$W/qmp,server,nowait >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
k() { echo "sendkey $1" >&3; sleep ${2:-0.35}; }
shot() { rm -f $W/$1.ppm; echo "screendump $W/$1.ppm" >&3; for i in $(seq 1 40); do [ -s $W/$1.ppm ] && break; sleep 0.25; done; sleep 0.5; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/$1.png"; }
m() { python3 $HERE/qmp-mouse.py $W/qmp "$@" >/dev/null; sleep 0.6; }
at() { m home; m move $1 $2; }   # the pointer to (x, y) from the top-left corner
# the red "Download video (MP4)" button in a screendump (the page scrolls differently each load):
# prints "cx cy right" of its box, in screen pixels
red_button() { python3 - "$1" <<'PYEOF2'
import sys
d = open(sys.argv[1], 'rb').read()
# P6 header: magic, width, height, maxval, then RGB bytes
parts, i = [], 0
while len(parts) < 4:
    while d[i:i+1].isspace(): i += 1
    j = i
    while not d[j:j+1].isspace(): j += 1
    parts.append(d[i:j]); i = j
w, h = int(parts[1]), int(parts[2]); px = d[i + 1:]
xs, ys = [], []
for y in range(100, h - 40, 2):
    row = y * w * 3
    for x in range(0, min(w, 900), 2):
        o = row + x * 3
        if abs(px[o] - 216) < 14 and abs(px[o + 1] - 52) < 14 and abs(px[o + 2] - 59) < 14:
            xs.append(x); ys.append(y)
if not xs: print("0 0 0"); sys.exit(1)
print((min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2, max(xs))
PYEOF2
}
typ() { local s="$1" c i; for ((i = 0; i < ${#s}; i++)); do c="${s:i:1}"
  case "$c" in " ") k spc 0.15 ;; [a-z0-9]) k $c 0.15 ;; [A-Z]) k shift-${c,,} 0.15 ;; .) k dot 0.15 ;; /) k slash 0.15 ;; -) k minus 0.15 ;; _) k shift-minus 0.15 ;; esac; done; }
run() { timeout 1800 $SSH "$1" 2>&1 | tr -d '\r'; }
wait_for '^audio:' 90 || { echo "FAIL no audio line"; cat $W/qemu.log; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 180 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
run "idle-lock 0" >/dev/null
fail=0

# ── 1. the watch page and playback ──
run "open horizon" >/dev/null; sleep 12
k ctrl-l 1; typ "youtu.be/$VID"; k ret 1
sleep 25; shot 1-watch
# the player fills the page's width at 2560x1600: its middle plays / pauses
at ${PLAYX:-1068} ${PLAYY:-961}; m click
sleep 30; run video | tee $OUT/video-1.txt; shot 2-playing
sleep 10; run video | tee $OUT/video-2.txt
t1=$(grep -o 't [0-9.]*' $OUT/video-1.txt | head -1 | cut -d' ' -f2); t2=$(grep -o 't [0-9.]*' $OUT/video-2.txt | head -1 | cut -d' ' -f2)
awk "BEGIN{exit !(${t2:-0} > ${t1:-0} + 5)}" && echo "playback: t $t1 -> $t2" || { echo "FAIL playback did not advance ($t1 -> $t2)"; fail=1; }
grep -q "state 1" $OUT/video-2.txt || { echo "FAIL player not in the playing state"; fail=1; }
at ${PLAYX:-1068} ${PLAYY:-961}; m click   # pause
sleep 1

# ── 2. Download video (MP4) through the Save dialog ──
# one page down: the title and the Download buttons under the player
k pgdn 2; at 1200 60; shot 3-buttons
read BX BY BR <<<"$(red_button $W/3-buttons.ppm)"
echo "Download button at $BX,$BY (right edge $BR)"
at $BX $BY; m click
sleep 3; shot 4-save-dialog
k ret 1
at 300 1500; sleep 3; shot 5-progress
for i in $(seq 1 900); do [ $(saves) -ge 1 ] && break; sleep 1; done
sleep 2; shot 6-saved

# ── 3. Audio only: FLAC and WAV, through the dialog too ──
at $((BR + 78)) $BY; m click
sleep 3; shot 7-save-flac; k ret 1
at 300 1500
for i in $(seq 1 900); do [ $(saves) -ge 2 ] && break; sleep 1; done
sleep 2; shot 8-saved-flac
at $((BR + 232)) $BY; m click
sleep 3; shot 9-save-wav; k ret 1
at 300 1500
for i in $(seq 1 900); do [ $(saves) -ge 3 ] && break; sleep 1; done
sleep 2; shot 10-saved-wav
serial | grep -a '\[ytsave\]' | tee $OUT/ytsave.txt
run "ls Videos" | tee $OUT/ls-videos.txt
run "ls Music" | tee $OUT/ls-music.txt

# the YouTube app's own search header (the one search box) -> its results page
k pgup 1; k pgup 1
at 466 129; m click; typ "blender open movie"; k ret 1
sleep 15; shot 11-results
# ── 4. the saved MP4 in LingOS's own media player ──
MP4=$(sed -n 's/.*: saved \(.*\.mp4\) in .*/\1/p' $OUT/ytsave.txt | head -1)
echo "mp4 at: $MP4"
run "media open $MP4" | tee $OUT/media.txt
sleep 20; run media | tee -a $OUT/media.txt
sleep 8; run media | tee -a $OUT/media.txt
m1=$(grep -o 'state 1 t [0-9.]*' $OUT/media.txt | sed -n 1p | awk '{print $4}'); m2=$(grep -o 'state 1 t [0-9.]*' $OUT/media.txt | sed -n 2p | awk '{print $4}')
awk "BEGIN{exit !(${m2:-0} > ${m1:-0} + 3)}" && echo "media player: t $m1 -> $m2" || { echo "FAIL the saved MP4 did not play in LingOS ($m1 -> $m2)"; fail=1; }
run "media close" >/dev/null
grep -a -i -E "panic|CPU EXCEPTION" $W/serial.log | head -3 && { echo "FAIL kernel crashed"; fail=1; }

# ── 5. the files, checked on the host ──
cp $W/serial.log $OUT/serial.log
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; wait $QPID 2>/dev/null
LO=$(losetup -fP --show $W/sata.img); mount -t exfat -o ro ${LO}p2 $W/mnt
find $W/mnt/home -type f \( -name '*.mp4' -o -name '*.flac' -o -name '*.wav' \) -exec cp {} $OUT/ \; -exec ls -l {} \;
umount $W/mnt; losetup -d $LO
cd $OUT
for f in *.mp4 *.flac *.wav; do
  [ -f "$f" ] || continue
  echo "== $f"
  ffprobe -v error -show_entries format=format_name,duration,size:stream=codec_name,width,height,sample_rate,channels -of compact "$f" | tee -a probe.txt
  ffmpeg -v error -i "$f" -f null - 2> "$f.decode-errors.txt"
  if [ -s "$f.decode-errors.txt" ]; then echo "FAIL decode errors in $f"; head -5 "$f.decode-errors.txt"; fail=1; else echo "ffmpeg decodes all of it without an error"; rm -f "$f.decode-errors.txt"; fi
done
ls *.mp4 >/dev/null 2>&1 || { echo "FAIL no MP4 saved"; fail=1; }
for f in *.flac; do [ -f "$f" ] && { flac -t "$f" 2>&1 | tail -2; flac -t -s "$f" || { echo "FAIL flac -t"; fail=1; }; }; done
ls *.flac >/dev/null 2>&1 || { echo "FAIL no FLAC saved"; fail=1; }
ls *.wav >/dev/null 2>&1 || { echo "FAIL no WAV saved"; fail=1; }
grep -q "codec_name=h264" probe.txt && grep -q "codec_name=aac" probe.txt || { echo "FAIL the MP4 lacks H.264 + AAC"; fail=1; }
# the sound of playback reached the AC97 output (not silence)
python3 - $W/audio.wav <<'PYEOF' || { echo "FAIL no sound on the AC97 output"; fail=1; }
import sys, struct
b = open(sys.argv[1], 'rb').read()
i = b.find(b'data')
pcm = b[i + 8 if i >= 0 else 44:]
pcm = pcm[:len(pcm) // 2 * 2]
s = struct.unpack('<%dh' % (len(pcm) // 2), pcm)
loud = sum(1 for x in s if abs(x) > 300)
print("audio.wav: %.1f s of output, %d samples above 300" % (len(s) / 2 / 48000, loud))
sys.exit(0 if loud > 48000 else 1)
PYEOF
[ $fail = 0 ] && echo "PASS (screenshots and files in $OUT)" || echo "SOME CHECKS FAILED"
