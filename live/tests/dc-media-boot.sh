#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Horizon's Discord app on the x86 LingOS desktop without a Discord account: a fixture
# (horizon-browser/assets/test/discord_media_fixture.json, loaded at about:discord/fixture/<path>)
# stands in for the gateway and the REST answers, so presence dots, the member list, emoji,
# attachments, inline sound players and uploads can be drawn and checked.
#  - second IDE disk = FAT image (media/disk1) with dcfx/: the fixture, take.wav (523 Hz), bass.m4a
#    (659 Hz, AAC), up.wav (880 Hz, the file the upload test picks)
#  - a local HTTP server (10.0.2.2:8765 from the guest) serves demo.mp3 (440 Hz), loop.ogg
#    (Vorbis, 587 Hz), voice-message.ogg (Opus), notes.pdf, and takes the upload's PUT
#  - AC97 output goes to $W/audio.wav (dc-media-check.py finds the tones in it)
# Boots, signs in as live/live and keeps QEMU running: drive it with dc-media-ctl.sh.
# EXTRA_FWD=",hostfwd=tcp:0.0.0.0:8642-:8642" also forwards the phone-captcha page (capsrv)
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/dc-media-boot.sh'
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-discord/kernel/lingos-wm-x86_64}
FIX=${FIX:-${LINGOS_ROOT}/../LingApps/horizon-browser/assets/test/discord_media_fixture.json}
OUT=$HERE/out/dcmedia; mkdir -p "$OUT"
W=/tmp/dctest; PORT=2260; HPORT=8765
rm -rf $W; mkdir -p $W/iso/boot/grub $W/www $W/fat
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
# the sounds: plain tones, one frequency per file, so the capture says which one played
tone() { ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=$1:duration=$2:sample_rate=44100" -ac ${4:-2} $3; }
tone 440 4 $W/www/demo.mp3
tone 587 4 $W/www/loop.ogg
ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=700:duration=3:sample_rate=48000" -c:a libopus -b:a 24k $W/www/voice-message.ogg
printf '%%PDF-1.4\n%% test\n' > $W/www/notes.pdf
tone 523 3 $W/fat/take.wav 1
ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=659:duration=3:sample_rate=44100" -c:a aac -b:a 96k -ac 2 $W/fat/bass.m4a
tone 880 3 $W/fat/up.wav
cp "$FIX" $W/fat/fx.json
truncate -s 64M $W/fat.img
mformat -i $W/fat.img -F -v DCFX :: || { echo "mformat failed"; exit 1; }
mmd -i $W/fat.img ::dcfx
for f in $W/fat/*; do mcopy -i $W/fat.img "$f" ::dcfx/; done
mdir -i $W/fat.img ::dcfx
ls -l $W/www
# the HTTP server: files, and the upload's PUT (its bytes are kept in $W/uploaded.bin)
cat > $W/srv.py <<'EOF'
import http.server, sys, os
W = sys.argv[1]
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=os.path.join(W, "www"), **k)
    def do_PUT(self):
        n = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(n)
        with open(os.path.join(W, "uploaded.bin"), "wb") as f:
            f.write(data)
        with open(os.path.join(W, "uploads.log"), "a") as f:
            f.write("PUT %s %d bytes content-type=%s\n" % (self.path, len(data), self.headers.get("Content-Type")))
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()
http.server.ThreadingHTTPServer(("0.0.0.0", int(sys.argv[2])), H).serve_forever()
EOF
python3 $W/srv.py $W $HPORT > $W/http.log 2>&1 &
HPID=$!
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
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22${EXTRA_FWD:-} -qmp unix:$W/qmp,server,nowait >$W/qemu.log 2>&1 &
QPID=$!
echo $QPID > $W/qemu.pid
: > $W/cmds
tail -n +1 -f $W/cmds > $W/mon.in &
TPID=$!
trap 'kill $TPID $HPID 2>/dev/null; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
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
$SSH 'ls media/disk1/dcfx' 2>&1 | tr -d '\r'
touch $W/ready
echo "READY"
wait $QPID
