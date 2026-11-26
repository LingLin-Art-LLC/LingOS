#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Multiplexed network (netstack shared claims, lingsock keep-alive + gzip, 4 picture workers + cache) in QEMU:
#  - an HTTPS GET with its own TLS stream, a WebSocket echo, Discord's gateway
#    (it says hello -- op 10 -- to anyone who connects),
#  - Horizon's about:discord page on LingOS (the QR sign-in needs ws + RSA-OAEP).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/lingsock-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-mux2/kernel/lingos-wm-x86_64}
OUT=$HERE/out/mux; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/muxtest; PORT=2233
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
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/$1.png"; }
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
  run "lingsock get https://example.com/"
  run "lingsock get https://en.wikipedia.org/wiki/Cat"
  run "lingsock par 8 https://example.com/ https://www.iana.org/help/example-domains"
  run "lingsock par 10 https://cdn.discordapp.com/embed/avatars/0.png https://cdn.discordapp.com/embed/avatars/1.png https://cdn.discordapp.com/embed/avatars/2.png https://cdn.discordapp.com/embed/avatars/3.png https://cdn.discordapp.com/embed/avatars/4.png"
  run "lingsock img https://cdn.discordapp.com/embed/avatars/1.png?size=64"
  run "lingsock img https://cdn.discordapp.com/embed/avatars/1.png?size=64"
  run "lingsock ws wss://echo.websocket.org hello-from-lingos"
  run "lingsock ra"
  run "lingsock cache"
} | tee $OUT/cmds.txt
run "open horizon" >/dev/null; sleep 12; shot 1-horizon
k ctrl-l 1; for c in e n dot w i k i p e d i a dot o r g slash w i k i slash c a t; do k $c 0.15; done; k ret 1
T0=$(date +%s); sleep 30; shot 2-wikipedia
k ctrl-l 1; for c in a b o u t shift-semicolon d i s c o r d; do k $c 0.15; done; k ret 1
sleep 25; shot 3-discord
run "lingsock cache" | tee -a $OUT/cmds.txt
echo
fail=0
grep -q "status 200" $OUT/cmds.txt || { echo "FAIL https GET"; fail=1; }
sed -n '/wiki\/Cat/,/== lingsock par/p' $OUT/cmds.txt | grep -qi "<!doctype html\|<html" || { echo "FAIL gzip page not decoded"; fail=1; }
grep -q "all at once: *8 of 8 OK" $OUT/cmds.txt || { echo "FAIL parallel requests"; fail=1; }
grep -q "all at once: *10 of 10 OK" $OUT/cmds.txt || { echo "FAIL parallel discord avatars"; fail=1; }
grep -q "1 from memory" $OUT/cmds.txt || grep -q "[1-9][0-9]* from memory" $OUT/cmds.txt || { echo "FAIL picture cache hit"; fail=1; }
grep -a "exclusive lock asked inside a shared claim" $W/serial.log | head -3
grep -q "recv hello-from-lingos" $OUT/cmds.txt || { echo "FAIL websocket echo"; fail=1; }
grep -a -i -E "panic|exception|page fault" $W/serial.log | head -3
grep -a "lingsock:" $W/serial.log | tail -5
grep -q "QR fingerprint received: OK" $OUT/cmds.txt || { echo "FAIL discord QR handshake"; fail=1; }
grep -a -q "CPU EXCEPTION" $W/serial.log && { echo "FAIL kernel crashed"; fail=1; }
[ $fail = 0 ] && echo "PASS (screenshots in $OUT)" || echo "SOME CHECKS FAILED"
