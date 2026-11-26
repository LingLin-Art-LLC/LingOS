#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# lingspot (ling-kernel src/lingspot: Horizon's Spotify helper, in the kernel) in QEMU, over the
# real internet, with no Spotify account:
#  - self-checks (Shannon vs the shannon crate, DH, zeroconf blob crypto, mDNS answer),
#  - apresolve, a real access point: DH handshake + Spotify's signature + Shannon + a login with
#    made-up credentials that must end in APLoginFailed (BadCredentials),
#  - clienttoken (a granted client token, hash cash if asked) and login5 (refuses a fake credential),
#  - the zeroconf HTTP endpoint over real TCP from the host (getInfo; addUser made in-kernel),
#  - Horizon's about:spotify on LingOS: the engine starts, the WebSocket bridge opens, the page
#    reaches "discovering" (waiting for a phone).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/spotify-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-spotify/kernel/lingos-wm-x86_64}
OUT=$HERE/out/spotify; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/spotifytest; PORT=2233; ZC=45454; ZCH=45455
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
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22,hostfwd=tcp:127.0.0.1:$ZCH-:$ZC >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/$1.png" 2>/dev/null || python3 -c "import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])" $W/$1.ppm "$OUT/$1.png" 2>/dev/null || cp $W/$1.ppm "$OUT/"; }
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
  run "spotify selftest"
  run "spotify resolve"
  run "spotify ap"
  run "spotify token"
  run "spotify api"
} | tee $OUT/cmds.txt
# the zeroconf endpoint, listening for 25 s, asked from the host over real TCP (QEMU hostfwd)
( run "spotify zc 25" > $OUT/zc.txt ) &
ZPID=$!
sleep 6
echo "== host: curl getInfo" | tee -a $OUT/cmds.txt
curl -s -m 8 "http://127.0.0.1:$ZCH/?action=getInfo" | tee $OUT/getinfo.json | head -c 600 | tee -a $OUT/cmds.txt; echo | tee -a $OUT/cmds.txt
echo "== host: a phone's addUser (spotify-phone.py)" | tee -a $OUT/cmds.txt
python3 $HERE/spotify-phone.py "http://127.0.0.1:$ZCH/" 2>&1 | tee -a $OUT/cmds.txt
wait $ZPID; cat $OUT/zc.txt | tee -a $OUT/cmds.txt
# Horizon's about:spotify
run "open horizon" >/dev/null; sleep 12; shot 1-horizon
k ctrl-l 1; for c in a b o u t shift-semicolon s p o t i f y; do k $c 0.15; done; k ret 1
sleep 20; shot 2-spotify
run "spotify" | tee -a $OUT/cmds.txt
run "lingsock" | tee -a $OUT/cmds.txt
sleep 5; shot 3-spotify-later
# the phone stand-in picks Horizon: the engine's own zeroconf takes its (made-up) sign-in and goes
# to the access point with it -- which must refuse it, and the page must say so
echo "== host: the phone picks Horizon (engine)" | tee -a $OUT/cmds.txt
python3 $HERE/spotify-phone.py "http://127.0.0.1:$ZCH/" 2>&1 | tee -a $OUT/cmds.txt
sleep 15; shot 4-spotify-signin
run "spotify" | tee -a $OUT/cmds.txt
echo
fail=0
grep -q "shannon (vs the shannon crate): ok" $OUT/cmds.txt || { echo "FAIL shannon"; fail=1; }
grep -q "zeroconf blob.*: ok" $OUT/cmds.txt || { echo "FAIL zeroconf crypto"; fail=1; }
grep -q "handshake ok" $OUT/cmds.txt || { echo "FAIL AP handshake"; fail=1; }
grep -q "APLoginFailed: BadCredentials" $OUT/cmds.txt || { echo "FAIL AP login did not end in BadCredentials"; fail=1; }
grep -q "client token: .*chars" $OUT/cmds.txt || { echo "FAIL clienttoken"; fail=1; }
grep -q "login5 answered LoginError" $OUT/cmds.txt || { echo "FAIL login5"; fail=1; }
grep -q '"remoteName":"Horizon"' $OUT/getinfo.json || { echo "FAIL zeroconf getInfo over TCP"; fail=1; }
grep -q "addUser: 200 OK .*-> someone type 1" $OUT/cmds.txt || { echo "FAIL zeroconf addUser"; fail=1; }
grep -q "addUser over the network: phone-test-user type 1 (64 bytes)" $OUT/cmds.txt || { echo "FAIL zeroconf addUser from the host's phone stand-in"; fail=1; }
grep -q "engine .*: discovering .*ws=open" $OUT/cmds.txt || { echo "FAIL Horizon did not reach the engine (discovering)"; fail=1; }
grep -q "engine .*: error Spotify did not accept the sign-in" $OUT/cmds.txt || { echo "FAIL the engine's sign-in from the phone stand-in did not reach the access point's refusal"; fail=1; }
grep -a -i -E "panic|exception|page fault" $W/serial.log | head -3
grep -a "lingspot:" $W/serial.log | tail -12
[ $fail = 0 ] && echo "PASS (screenshots in $OUT)" || echo "SOME CHECKS FAILED"
