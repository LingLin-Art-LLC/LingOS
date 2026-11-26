#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# The Wi-Fi block list (kernel wifi.rs + the desktop's Wi-Fi window), in QEMU
# with the demo radio (`wifi demo`: five made-up networks):
#  - `wifi block cafe-open` hides it from scans and `wifi join` refuses it,
#  - the list is on disk (wifi-block.conf) and `wifi unblock` brings it back,
#  - the Wi-Fi window: `b` blocks the selected network, `v` shows the Blocked
#    view, `u` unblocks; screendumps of each step go to out/wifi-block/.
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/wifi-block-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-lingsock/kernel/lingos-wm-x86_64}
OUT=$HERE/out/wifi-block; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/wifiblock; PORT=2231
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
  run "wifi demo"
  run "wifi scan"
  run "wifi block cafe-open"
  run "wifi scan"
  run "wifi join cafe-open"
  run "wifi blocked"
  run "cat wifi-block.conf"
  run "wifi block Moon Palace 5G"
  run "wifi blocked"
  run "wifi unblock Moon Palace 5G"
  run "wifi blocked"
} | tee $OUT/cmds.txt
# the window: opens scanned (cafe-open hidden); select row 0 (LingCountry) and block it with b
run "open wifi" >/dev/null; sleep 4; shot 1-list
k b 1; shot 2-blocked-one
k v 1; shot 3-blocked-view
k u 1; shot 4-unblocked
k esc 3; shot 5-back
run "wifi blocked" | tee -a $OUT/cmds.txt
echo
fail=0
c() { grep -c -- "$1" $OUT/cmds.txt; }
sed -n '/== wifi block cafe-open/,/== wifi join/p' $OUT/cmds.txt | grep -q "cafe-open .*dBm" && { echo "FAIL blocked network still in the scan"; fail=1; }
grep -q "1 blocked network(s) hidden" $OUT/cmds.txt || { echo "FAIL scan does not say it hid one"; fail=1; }
sed -n '/== wifi join cafe-open/,/== wifi blocked/p' $OUT/cmds.txt | grep -q "is blocked" || { echo "FAIL join of a blocked network not refused"; fail=1; }
sed -n '/== cat wifi-block.conf/,/== wifi block Moon/p' $OUT/cmds.txt | grep -q "^cafe-open" || { echo "FAIL block list not on disk"; fail=1; }
grep -q "unblocked Moon Palace 5G" $OUT/cmds.txt || { echo "FAIL unblock (SSID with spaces)"; fail=1; }
# after the window steps: b blocked LingCountry, u unblocked it again -> only cafe-open left
tail -4 $OUT/cmds.txt | grep -q "LingCountry" && { echo "FAIL window unblock did not take"; fail=1; }
grep -a -q "blocked LingCountry\|LingCountry" $W/serial.log || true
grep -a -i -E "panic|exception|page fault" $W/serial.log | head -3
[ $fail = 0 ] && echo "PASS (look at the screenshots in $OUT)" || echo "SOME CHECKS FAILED"
