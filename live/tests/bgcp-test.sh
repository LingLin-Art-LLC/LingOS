#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Files paste as a background job: a 24 MB copy on a FAT data disk must finish
# intact while the desktop keeps drawing (it used to freeze it for the whole copy).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/bgcp-test.sh'
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-t/kernel/lingos-wm-x86_64}
OUT=$HERE/out/bgcp; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/bgcp; PORT=2225
rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
truncate -s 512M $W/fat.img; mformat -i $W/fat.img -F -v LINGDATA ::
head -c 24M /dev/urandom > $W/big.bin; mcopy -i $W/fat.img $W/big.bin ::big.bin
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -drive file=$W/fat.img,format=raw,if=ide,index=1,cache=unsafe \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
wait_for '^audio:' 90; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
$SSH bgcp media/disk1/big.bin media/disk1/Copied/big.bin 2>&1 | tr -d '\r' | tee $OUT/bgcp.txt
echo "screendump $W/after.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/after.ppm $OUT/after.png
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
mcopy -n -i $W/fat.img ::Copied/big.bin $OUT/copied.bin 2>/dev/null
a=$(sha256sum < $W/big.bin | cut -c1-16); b=$(sha256sum < $OUT/copied.bin 2>/dev/null | cut -c1-16)
fps=$(grep -o '([0-9]* fps)' $OUT/bgcp.txt | tr -dc 0-9)
pass=0; fail=0
grep -q "state 2" $OUT/bgcp.txt && { echo "  PASS  copy finished"; pass=$((pass+1)); } || { echo "  FAIL  copy did not finish"; fail=$((fail+1)); }
[ "$a" = "$b" ] && { echo "  PASS  copy is identical ($a)"; pass=$((pass+1)); } || { echo "  FAIL  copy differs ($a vs ${b:-missing})"; fail=$((fail+1)); }
[ "${fps:-0}" -ge 20 ] && { echo "  PASS  desktop kept drawing during the copy (${fps} fps)"; pass=$((pass+1)); } || { echo "  FAIL  desktop drew only ${fps:-0} fps during the copy"; fail=$((fail+1)); }
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "panic|fault|copyjob" | head -5
echo "== $pass passed, $fail failed"
rm -f $OUT/copied.bin
[ $fail -eq 0 ]
