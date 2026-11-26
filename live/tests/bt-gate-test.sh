#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Bluetooth stays off until sign-in, and goes off again on lock (drivers/bluetooth.rs).
# QEMU has no Bluetooth controller, so this proves the gate and the plumbing, not the radio:
#  1. boot to the sign-in screen: the kernel logs "radio off until a user signs in" and
#     nothing that opens the controller / sends HCI ("session open", "controller opened",
#     "radio off (", "loading ibt-") may appear before the password is typed;
#  2. sign in: "session open" appears only after the keyring unlocks;
#  3. over SSH: `bt` is off by default (the per-user switch), `bt on` persists, the block
#     list works (block / blocked / unblock) and survives in the sealed per-user file,
#     `bt selftest` runs the host stack, SBC, the firmware pin, LE Secure Connections crypto
#     (spec f4 vector, P-256 ECDH, RPA) and the gamepad personalities inside this kernel;
#  4. Settings > Bluetooth and the devices window render (screenshots);
#  5. lock the screen: the session closes ("radio off until a user signs in" again).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/bt-gate-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist/kernel/lingos-wm-x86_64}
OUT=$HERE/out/bt-gate; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/btgate; PORT=2236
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
  -device qemu-xhci -device usb-kbd \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >$W/qemu.log 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/$1.png"; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
fail=0
FORBIDDEN='bluetooth: session open|Bluetooth controller opened|bluetooth: radio off \(|bluetooth: loading ibt-|bluetooth: Intel hw'

wait_for '^audio:' 90 || { echo "FAIL no audio line"; cat $W/qemu.log; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
# the sign-in screen: give the desktop many frames to (not) touch Bluetooth
sleep 8
shot 0-signin
serial > $W/pre.log
grep -a -q 'bluetooth: radio off until a user signs in (no HCI traffic)' $W/pre.log && echo "ok   gate logged at the sign-in screen" || { echo "FAIL no 'radio off until a user signs in' line before sign-in"; fail=1; }
if grep -a -E "$FORBIDDEN" $W/pre.log; then echo "FAIL Bluetooth touched before sign-in"; fail=1; else echo "ok   no Bluetooth activity before sign-in"; fi

# sign in
k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60 || { echo "FAIL sign-in"; fail=1; }
wait_for 'bluetooth: session open' 30 && echo "ok   session opened after sign-in" || { echo "FAIL no 'session open' after sign-in"; fail=1; }
# the session line must come after the keyring unlock
serial | grep -a -n -E 'keyring: (created|unlocked) for live|bluetooth: session open' | head -2 > $W/order.txt
head -1 $W/order.txt | grep -q keyring && echo "ok   keyring first, then Bluetooth" || { echo "FAIL order: $(cat $W/order.txt)"; fail=1; }

for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
run() { echo "== $1"; $SSH "$1" 2>&1 | tr -d '\r'; }
{
  run "bt"
  run "bt on"
  run "bt"
  run "bt block 11:22:33:44:55:66"
  run "bt block-name EvilKbd"
  run "bt blocked"
  run "bt scan"
  run "bt selftest"
} | tee $OUT/cmds1.txt
grep -q "bluetooth: off (controller: none)" $OUT/cmds1.txt && echo "ok   off by default" || { echo "FAIL not off by default"; fail=1; }
grep -q "Bluetooth on (no Bluetooth controller found on USB)" $OUT/cmds1.txt && echo "ok   switch on (no controller in QEMU)" || { echo "FAIL bt on"; fail=1; }
grep -q "^11:22:33:44:55:66" $OUT/cmds1.txt && grep -q "EvilKbd" $OUT/cmds1.txt && echo "ok   block list" || { echo "FAIL block list"; fail=1; }
grep -q "selftest: PASS" $OUT/cmds1.txt && echo "ok   in-kernel selftest" || { echo "FAIL selftest"; fail=1; }
grep -q "store sealed with the keyring: ok" $OUT/cmds1.txt && echo "ok   store sealed" || { echo "FAIL store seal"; fail=1; }
grep -q "SMP f4 (Core spec vector): ok" $OUT/cmds1.txt && grep -q "P-256 ECDH agreement: ok" $OUT/cmds1.txt && echo "ok   LE Secure Connections crypto in the kernel" || { echo "FAIL LE crypto selftest"; fail=1; }
grep -q '"Pro Controller" -> Switch Pro layout: ok' $OUT/cmds1.txt && grep -q '"Xbox Wireless Controller" -> Xbox layout: ok' $OUT/cmds1.txt && echo "ok   pad personalities" || { echo "FAIL pad personalities"; fail=1; }
# the per-user file is sealed: no plaintext address on disk
run "cat .bluetooth" > $OUT/file.txt 2>&1
grep -q "11:22:33:44:55:66" $OUT/file.txt && { echo "FAIL .bluetooth readable in plaintext"; fail=1; } || echo "ok   .bluetooth is not plaintext"

run "open bluetooth" >/dev/null; sleep 3; shot 1-settings-bluetooth
run "open bluetooth devices" >/dev/null; sleep 3; shot 2-devices
k v 1; shot 3-blocked-view
k u 1; sleep 1; shot 4-unblocked
run "bt blocked" | tee $OUT/cmds2.txt
grep -q "^11:22:33:44:55:66" $OUT/cmds2.txt && { echo "FAIL Unblock (u) did not unblock row 0"; fail=1; } || echo "ok   Unblock from the window"

# lock: the session must close
run "lock" >/dev/null
sleep 3
n=$(serial | grep -a -c 'bluetooth: radio off until a user signs in (no HCI traffic)')
[ "$n" -ge 2 ] && echo "ok   session closed on lock" || { echo "FAIL lock did not close the Bluetooth session ($n)"; fail=1; }
shot 5-locked
# signed back in: the switch (on) and the block list came back from the sealed file
k l; k i; k v; k e; k ret 1
sleep 4
run "bt" | tee $OUT/cmds3.txt
run "bt blocked" | tee -a $OUT/cmds3.txt
grep -q "no Bluetooth controller\|on, but no controller found" $OUT/cmds3.txt && echo "ok   switch persisted" || { echo "FAIL switch not persisted"; fail=1; }
grep -q "EvilKbd" $OUT/cmds3.txt && echo "ok   block list persisted" || { echo "FAIL block list not persisted"; fail=1; }

grep -a -q "CPU EXCEPTION" $W/serial.log && { echo "FAIL kernel crashed"; fail=1; }
grep -a "bluetooth:" $W/serial.log | tail -12
[ $fail = 0 ] && echo "PASS (screenshots in $OUT)" || echo "SOME CHECKS FAILED"
