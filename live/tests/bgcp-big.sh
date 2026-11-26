#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Files paste of big files and many-file folders must not freeze the desktop.
# Each copy runs through `bgcp` (the same job a Files paste queues, `-m` = cut + paste); the
# worst frame during it comes from bgcp's own "worst frame" figure (kernels with it) and the
# kernel's `hitch:` serial lines (frames >= 150 ms).
#
# LAYOUT=installed (default) -- the user's PC: a SATA disk with the LingOS partition (lingfs) and
#   the "LingOS Data" exFAT partition (media/data, where home/ lives), a second SATA disk with an exFAT
#   LINGDATA partition (media/lingdata; the user has it on NVMe, whose 64-bit BAR QEMU puts out of
#   reach here), a FAT32 USB stick (media/usb0).
# LAYOUT=ide -- lingfs on the raw IDE disk (home/ in lingfs), an exFAT IDE data disk (media/disk1):
#   copies INTO lingfs (fits / a folder / too big).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/bgcp-big.sh'
set -uo pipefail
HERE=${TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-t/kernel/lingos-wm-x86_64}
LAYOUT=${LAYOUT:-installed}
TAG=${TAG:-run}-$LAYOUT
OUT=$HERE/out/bgcp-big-$TAG; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/bgcpbig-$TAG; PORT=${PORT:-2231}
BIG=${BIG:-200}
rm -rf $W; mkdir -p $W/iso/boot/grub $W/mnt
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }

# test data: a BIG MB file, a 2 MB file, a folder of 300 small files, a folder of 25 (a lingfs folder holds 32)
fill() {
  head -c ${BIG}M /dev/urandom > $1/big.bin
  head -c 2M /dev/urandom > $1/small.bin
  mkdir -p $1/many $1/few
  for i in $(seq 1 300); do head -c $(( (i * 997) % 16384 + 512 )) /dev/urandom > $1/many/f$i.dat; done
  for i in $(seq 1 25); do head -c $(( i * 1500 + 300 )) /dev/urandom > $1/few/g$i.dat; done
}
# a GPT disk image with one exFAT partition named $3 (type 0700), or with a LingOS partition first
gpt_exfat() { # img size name [lingos]
  rm -f $1; truncate -s $2 $1
  if [ "${4:-}" = lingos ]; then
    sgdisk -o -n 1:2048:+128M -t 1:8F6E4C2A-1D3B-4A57-9C8E-4C494E474653 -c 1:LingOS -n 2:0:0 -t 2:0700 -c 2:"$3" $1 >/dev/null
    PNUM=2
  else
    sgdisk -o -n 1:2048:0 -t 1:0700 -c 1:"$3" $1 >/dev/null
    PNUM=1
  fi
  local lo; lo=$(losetup -fP --show $1); mkfs.exfat -L "${3// /}" ${lo}p$PNUM >/dev/null; losetup -d $lo
}
mnt() { LO=$(losetup -fP --show $1); mount -t exfat ${LO}p$2 $W/mnt; }
umnt() { umount $W/mnt; losetup -d $LO; }

truncate -s 600M $W/usb.img; mformat -i $W/usb.img -F -v STICK ::
if [ "$LAYOUT" = installed ]; then
  gpt_exfat $W/sata.img 2G "LingOS Data" lingos
  gpt_exfat $W/nvme.img 1G LINGDATA
  mnt $W/nvme.img 1; fill $W/mnt; cp $W/mnt/big.bin $W/big.ref; cp -r $W/mnt/many $W/many.ref; umnt
  SRC=media/lingdata
  DISKS="-device ahci,id=ahci -drive if=none,id=sd,file=$W/sata.img,format=raw,cache=unsafe -device ide-hd,drive=sd,bus=ahci.0
         -drive if=none,id=ld,file=$W/nvme.img,format=raw,cache=unsafe -device ide-hd,drive=ld,bus=ahci.1"
else
  truncate -s 1G $W/disk.img
  truncate -s 1G $W/ex.img; mkfs.exfat -L LINGDATA $W/ex.img >/dev/null
  mount -o loop $W/ex.img $W/mnt; fill $W/mnt; cp $W/mnt/big.bin $W/big.ref; cp -r $W/mnt/many $W/many.ref; umount $W/mnt
  SRC=media/disk1
  DISKS="-drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough -drive file=$W/ex.img,format=raw,if=ide,index=1,cache=unsafe"
fi
USBDEV="-device qemu-xhci,id=xhci -drive file=$W/usb.img,format=raw,if=none,id=st,cache=unsafe -device usb-storage,bus=xhci.0,drive=st"

: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -boot d -cdrom $W/t.iso $DISKS $USBDEV \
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
$SSH 'ls media' 2>&1 | tr -d '\r' | tee $OUT/media.txt
serial | grep -a "^storage:" | tee $OUT/storage.txt
sleep 3
pass=0; fail=0
RES=$OUT/results.txt; : > $RES
# one copy: name, from (may carry -m), to, expect (ok|fail), timeout seconds
run() {
  local name=$1 from=$2 to=$3 expect=$4 tmo=${5:-600}
  if [ -n "${ONLY:-}" ] && ! echo "$name" | grep -q -E "$ONLY"; then return; fi
  local before; before=$(serial | wc -l)
  local t0; t0=$(date +%s.%N)
  local out; out=$(timeout $tmo $SSH bgcp $from $to 2>&1 | tr -d '\r'); local rc=$?
  local t1; t1=$(date +%s.%N)
  sleep 1
  local worst; worst=$(serial | tail -n +$((before + 1)) | grep -a -o '^hitch: [0-9]*' | awk '{print $2}' | sort -n | tail -1)
  local nh; nh=$(serial | tail -n +$((before + 1)) | grep -a -c '^hitch:')
  local wall; wall=$(echo "$t1 - $t0" | bc)
  echo "== $name: rc=$rc wall=${wall}s hitches>=150ms: $nh, worst hitch line: ${worst:-none} ms" | tee -a $RES
  echo "$out" | sed 's/^/   /' | tee -a $RES
  serial | tail -n +$((before + 1)) | grep -a '^hitch:' | sort -t' ' -k2 -n -r | head -3 | sed 's/^/   /' >> $RES
  local st=fail; echo "$out" | grep -q -E "state (0|2) " && st=ok
  if [ $rc -eq 124 ]; then st=timeout; fi
  if [ "$st" = "$expect" ]; then echo "  PASS  $name finished as expected ($st)"; pass=$((pass+1)); else echo "  FAIL  $name: $st, expected $expect"; fail=$((fail+1)); fi
  sleep 2
}
if [ "$LAYOUT" = installed ]; then
  run data2-data2-big $SRC/big.bin $SRC/Copy/big.bin ok
  run data2-home-big $SRC/big.bin home/live/Videos/big.bin ok
  run home-usb-big home/live/Videos/big.bin media/usb0/big.bin ok
  run data2-home-many $SRC/many home/live/many ok
  run data2-usb-many $SRC/many media/usb0/many ok
  run move-home-same "-m home/live/Videos/big.bin" home/live/Moved/big.bin ok
  run move-home-usb "-m home/live/many" media/usb0/many3 ok
else
  run exfat-lingfs-small $SRC/small.bin home/live/small.bin ok
  run exfat-lingfs-folder $SRC/few home/live/few ok
  run exfat-lingfs-big $SRC/big.bin home/live/big.bin fail
  run exfat-usb-many $SRC/many media/usb0/many ok
fi
{ $SSH pwd; $SSH ls; $SSH ls /home/live; } 2>&1 | tr -d '\r' > $OUT/home-ls.txt
{ $SSH ls few; $SSH ls /home/live/few; } 2>&1 | tr -d '\r' > $OUT/home-few-ls.txt
$SSH hitches 2>&1 | tr -d '\r' > $OUT/hitches.txt
echo "screendump $W/after.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/after.ppm $OUT/after.png
echo quit >&3; sleep 3; kill $QPID 2>/dev/null; trap - EXIT
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }
usbdir() { rm -rf $W/u-$1; mkdir -p $W/u-$1; mcopy -n -s -i $W/usb.img ::$1 $W/u-$1/ 2>/dev/null; diff -r -q $W/many.ref $W/u-$1/$1 >/dev/null 2>&1; }
if [ -z "${ONLY:-}" ]; then
  if [ "$LAYOUT" = installed ]; then
    mnt $W/nvme.img 1
    cmp -s $W/mnt/Copy/big.bin $W/big.ref && ok "LINGDATA big copy identical" || no "LINGDATA big copy differs"
    umnt
    LO=$(losetup -fP --show $W/nvme.img); fsck.exfat -n ${LO}p1 > $OUT/fsck-nvme.txt 2>&1 && ok "LINGDATA exFAT checks clean" || no "LINGDATA fsck: $(tail -1 $OUT/fsck-nvme.txt)"; losetup -d $LO
    mnt $W/sata.img 2
    cmp -s $W/mnt/home/live/Moved/big.bin $W/big.ref && ok "home big copy (then moved) identical" || no "home big copy differs ($(ls -la $W/mnt/home/live 2>&1 | tr '\n' ' '))"
    [ ! -e $W/mnt/home/live/Videos/big.bin ] && ok "the moved original is gone" || no "Videos/big.bin still there after the move"
    [ ! -e $W/mnt/home/live/many ] && ok "home/many removed after its move to USB" || no "home/many still there"
    umnt
    LO=$(losetup -fP --show $W/sata.img); fsck.exfat -n ${LO}p2 > $OUT/fsck-data.txt 2>&1 && ok "Data exFAT checks clean" || no "Data fsck: $(tail -1 $OUT/fsck-data.txt)"; losetup -d $LO
    mcopy -n -i $W/usb.img ::big.bin $W/usb-big.bin 2>/dev/null
    cmp -s $W/usb-big.bin $W/big.ref && ok "USB big copy identical" || no "USB big copy differs"
    usbdir many && ok "USB folder many identical" || no "USB folder many differs"
    usbdir many3 && ok "USB folder many3 (moved from home) identical" || no "USB folder many3 differs"
  else
    grep -q few $OUT/home-ls.txt && [ "$(grep -c 'g[0-9]*.dat' $OUT/home-few-ls.txt)" -ge 25 ] && ok "lingfs folder copy listed (25 files)" || no "lingfs folder copy not listed"
    grep -q small.bin $OUT/home-ls.txt && ok "lingfs small copy listed" || no "lingfs small copy missing"
    usbdir many && ok "USB folder many identical" || no "USB folder many differs"
  fi
fi
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "panic|fault|copyjob" | head -5
cat $RES
echo "== $pass passed, $fail failed"
rm -rf $W/big.ref $W/many.ref $W/u-* $W/usb-big.bin $W/*.img
[ $fail -eq 0 ]
