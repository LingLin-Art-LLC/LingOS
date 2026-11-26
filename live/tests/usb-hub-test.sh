#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 xHCI hub support: devices behind USB hubs (route string, hub port power / debounce / reset,
# hot-plug behind a hub, 2-tier chains). Boots the WM kernel on qemu-xhci with
#   root port 1: usb-hub (hub1)
#     hub1.1 usb-kbd       -- the sign-in is typed through it
#     hub1.2 usb-tablet    -- QMP abs events move the cursor (screendump)
#     hub1.3 usb-storage   -- a FAT32 stick: media/usb0 behind the hub
#     hub1.4 usb-hub (hub2)        -- tier 2
#       hub2.1 usb-mouse
#       hub2.2 usb-wacom-tablet    -- QEMU's PenPartner
#   root port 2: usb-mouse (regression: root-port devices still work)
# then over SSH: `hwinfo usb`, `ls media/usb0`; hot-unplug + replug the stick and the whole 2nd hub
# (monitor device_del / device_add) and checks the serial log and SSH output again.
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/usb-hub-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-hub/kernel/lingos-wm-x86_64}
OUT=$HERE/out/usb-hub; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/usbhub; PORT=2229
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
truncate -s 64M $W/fat.img
mformat -i $W/fat.img -F -v HUBSTICK :: || { echo "mformat failed"; exit 1; }
printf 'hello from behind a hub\n' > $W/hello.txt
mcopy -i $W/fat.img $W/hello.txt ::hello.txt
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
count() { serial | grep -a -c -E "$1"; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
QMP=$W/qmp.sock
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > $W/monitor.log &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -drive file=$W/fat.img,format=raw,if=none,id=st,cache=writethrough \
  -device qemu-xhci,id=xhci \
  -device usb-hub,bus=xhci.0,port=1,id=hub1 \
  -device usb-kbd,bus=xhci.0,port=1.1,id=kbd1 \
  -device usb-tablet,bus=xhci.0,port=1.2,id=tab1 \
  -device usb-storage,bus=xhci.0,port=1.3,drive=st,id=stor1 \
  -device usb-hub,bus=xhci.0,port=1.4,id=hub2 \
  -device usb-mouse,bus=xhci.0,port=1.4.1,id=mouse2 \
  -device usb-wacom-tablet,bus=xhci.0,port=1.4.2,id=wac2 \
  -device usb-mouse,bus=xhci.0,port=2,id=mouse0 \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -qmp unix:$QMP,server=on,wait=off -m 4G -smp 4 $ACCEL -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
mon() { echo "$1" >&3; sleep ${2:-1}; }
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm $OUT/$1.png; }
abs() {
  python3 - "$QMP" "$@" <<'PY'
import json, socket, sys
path, x, y = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(path); f = s.makefile("rw")
f.readline(); f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
ev = [{"type": "abs", "data": {"axis": "x", "value": int(x * 32767)}}, {"type": "abs", "data": {"axis": "y", "value": int(y * 32767)}}]
f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n"); f.flush(); f.readline()
PY
}
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
wait_for '^audio:' 120; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 150 || { echo "FAIL desktop never came up"; cp $W/serial.log $OUT/; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
SIGNED=0; wait_for 'keyring: (created|unlocked) for live' 60 && SIGNED=1
sleep 6
shot desktop
abs 0.25 0.75; sleep 1.5; shot tablet-quarter
abs 0.75 0.25; sleep 1.5; shot tablet-three-quarter
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
$SSH hwinfo usb 2>&1 | tr -d '\r' > $OUT/hwinfo-usb-boot.txt
$SSH ls /media 2>&1 | tr -d '\r' > $OUT/media-boot.txt
$SSH cat /media/usb0/hello.txt 2>&1 | tr -d '\r' > $OUT/hello-boot.txt
# --- hot-unplug / replug the stick behind hub1 ---
mon "device_del stor1" 6
$SSH ls /media 2>&1 | tr -d '\r' > $OUT/media-unplugged.txt
mon "drive_add 0 if=none,id=st2,file=$W/fat.img,format=raw,cache=writethrough" 1
mon "device_add usb-storage,bus=xhci.0,port=1.3,drive=st2,id=stor2" 8
$SSH ls /media 2>&1 | tr -d '\r' > $OUT/media-replugged.txt
$SSH cat /media/usb0/hello.txt 2>&1 | tr -d '\r' > $OUT/hello-replugged.txt
# --- the whole tier-2 hub away and back (cascade removal, 2-tier re-enumeration) ---
mon "device_del hub2" 6
$SSH hwinfo usb 2>&1 | tr -d '\r' > $OUT/hwinfo-usb-hub2-gone.txt
mon "device_add usb-hub,bus=xhci.0,port=1.4,id=hub3" 4
mon "device_add usb-mouse,bus=xhci.0,port=1.4.1,id=mouse3" 6
$SSH hwinfo usb 2>&1 | tr -d '\r' > $OUT/hwinfo-usb-final.txt
# keyboard behind the hub still types after all that: the Terminal via the Applications menu
abs 0.5 0.5; sleep 1; shot final
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
cp $W/serial.log $OUT/serial.log
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
bad() { echo "  FAIL  $1"; fail=$((fail+1)); }
[ "$SIGNED" = 1 ] && ok "signed in by typing on the usb-kbd behind hub1" || bad "sign-in (keyboard behind the hub) did not happen"
[ "$(count 'USB HUB READY')" -ge 2 ] && ok "two hubs configured (2 tiers)" || bad "fewer than 2 hubs configured"
serial | grep -a -q -E 'port path [0-9]+\.4\.1, tier 3' && ok "tier-3 device enumerated (path <root>.4.1)" || bad "no device at <root>.4.1"
serial | grep -a -q 'USB KEYBOARD READY' && ok "keyboard ready" || bad "no keyboard"
serial | grep -a -q 'USB STORAGE' && ok "storage behind hub" || bad "no storage"
[ "$(count 'USB MOUSE READY')" -ge 2 ] && ok "mice (root port + behind hub2)" || bad "mouse count < 2"
serial | grep -a -q 'absolute pointer interface' && ok "usb-tablet behind hub as absolute pointer" || bad "no tablet"
grep -q 'hello from behind a hub' $OUT/hello-boot.txt && ok "media/usb0 readable at boot" || bad "media/usb0 not readable at boot"
grep -q 'usb0' $OUT/media-unplugged.txt && bad "usb0 still listed after unplug" || ok "usb0 gone after unplug"
grep -q 'hello from behind a hub' $OUT/hello-replugged.txt && ok "media/usb0 back after replug behind the hub" || bad "replug behind the hub failed"
serial | grep -a -q 'hub on port .* removed' && ok "hub removal cascades" || bad "no hub removal line"
grep -q 'Behind hub' $OUT/hwinfo-usb-boot.txt && ok "hwinfo usb shows hub paths" || bad "hwinfo usb has no hub path"
grep -q -E 'path [0-9]+\.4\.1' $OUT/hwinfo-usb-final.txt && ok "replugged tier-3 mouse listed (<root>.4.1)" || bad "<root>.4.1 not listed after replug"
serial | grep -a -q 'no completion (timeout), request 0x23' && bad "a hub request timed out" || ok "no hub request timeouts"
grep -q -E 'hitch: [0-9]{4,} ms.*USB' $OUT/serial.log && bad "a USB hitch >= 1 s" || ok "no USB hitch >= 1 s"
serial | grep -a -E "panic|PANIC|#GP|#PF" | head -5
echo "== $pass passed, $fail failed"
[ $fail -eq 0 ]
