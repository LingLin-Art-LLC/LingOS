#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Specs (apps/lingspecs) + the kernel's hardware report (drivers/hwinfo.rs):
# boots the desktop, runs `hwinfo` over SSH and checks every category is there,
# opens Specs, walks its tree with the keyboard, exports the report (Ctrl+S)
# and checks the file landed in Documents; also opens LingSys (its info panel).
#   BIOS (GRUB, SMBIOS found by the 0xF0000 scan):
#     wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/specs-test.sh'
#   UEFI (OVMF + lingboot, SMBIOS / ACPI from lingboot's smbios= / acpi=):
#     ... UEFI=1 LINGBOOT=/mnt/c/.../lingboot.efi bash live/tests/specs-test.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-specs/kernel/lingos-wm-x86_64}
UEFI=${UEFI:-0}
LINGBOOT=${LINGBOOT:-${LINGOS_ROOT}/bootloader/uefi/target/x86_64-unknown-uefi/release/lingboot.efi}
TAG=bios; [ "$UEFI" = 1 ] && TAG=uefi
OUT=$HERE/out/specs-$TAG; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/specs-$TAG; PORT=2226; [ "$UEFI" = 1 ] && PORT=2227
rm -rf $W; mkdir -p $W/iso/boot/grub
truncate -s 1G $W/disk.img
if [ "$UEFI" = 1 ]; then
  # an ESP image: lingboot as the removable-media loader + the kernel as \boot\wm.elf
  truncate -s 400M $W/esp.img; mformat -i $W/esp.img -F -v LINGESP ::
  mmd -i $W/esp.img ::EFI ::EFI/BOOT ::boot
  mcopy -i $W/esp.img "$LINGBOOT" ::EFI/BOOT/BOOTX64.EFI || { echo "no lingboot"; exit 1; }
  mcopy -i $W/esp.img "$KERNEL" ::boot/wm.elf || { echo "no kernel"; exit 1; }
  cp /usr/share/edk2/x64/OVMF_VARS.4m.fd $W/vars.fd
  BOOT="-drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd -drive if=pflash,format=raw,file=$W/vars.fd -machine q35 -device qemu-xhci,id=xhci -drive file=$W/esp.img,format=raw,if=none,id=esp -device usb-storage,bus=xhci.0,drive=esp,bootindex=0"
  DISK="-drive file=$W/disk.img,format=raw,if=none,id=d0,cache=writethrough -device ide-hd,drive=d0"
else
  cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
  printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
  grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
  BOOT="-cdrom $W/t.iso -device qemu-xhci -device usb-tablet"
  DISK="-drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough"
fi
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 $BOOT $DISK \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 $ACCEL -vga std \
  -device intel-hda -device hda-duplex \
  -smbios type=1,manufacturer=LingTest,product=SpecsBox,serial=SB-0001 \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 2; ffmpeg -y -loglevel error -i $W/$1.ppm $OUT/$1.png; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
wait_for '^audio:' 120; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 150 || { echo "FAIL desktop never came up"; cp $W/serial.log $OUT/; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
t0=$(date +%s%N)
$SSH hwinfo 2>&1 | tr -d '\r' > $OUT/hwinfo.txt
t1=$(date +%s%N)
$SSH hwinfo raw 2>&1 | tr -d '\r' > $OUT/hwinfo-raw.txt
echo "hwinfo took $(( (t1 - t0) / 1000000 )) ms over SSH" | tee $OUT/timing.txt
# Specs: open, walk the tree, export
$SSH open lingspecs >/dev/null 2>&1; sleep 8
shot specs-system
k down 0.6; k right 0.6; k down 0.6; shot specs-cpu-features
k down 0.6; shot specs-cpu-caches
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do k down 0.15; done; sleep 1; shot specs-more
k ctrl-s 3; shot specs-exported
$SSH ls Documents 2>&1 | tr -d '\r' | tee $OUT/documents.txt
f=$(grep -o 'specs-[0-9-]*\.txt' $OUT/documents.txt | head -1)
[ -n "$f" ] && $SSH cat "Documents/$f" 2>&1 | tr -d '\r' > $OUT/exported.txt
k ctrl-q 3
# LingSys: its info panel (CPU brand, threads, clocks)
$SSH open lingsys >/dev/null 2>&1; sleep 30; shot lingsys
k ctrl-q 2
echo quit >&3; sleep 2; kill $QPID 2>/dev/null; trap - EXIT
cp $W/serial.log $OUT/serial.log
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
bad() { echo "  FAIL  $1"; fail=$((fail+1)); }
for c in System CPU Motherboard BIOS Memory Graphics Storage Audio Network USB PCI ACPI; do
  grep -q "^#$c" $OUT/hwinfo-raw.txt && ok "category $c" || bad "category $c missing"
done
grep -q "SpecsBox" $OUT/hwinfo-raw.txt && ok "SMBIOS system product read (SpecsBox)" || bad "SMBIOS product not read"
grep -q "^#Memory/" $OUT/hwinfo-raw.txt && ok "memory sub-nodes" || bad "no memory sub-nodes"
grep -q "L1 data" $OUT/hwinfo-raw.txt && ok "CPUID caches" || bad "no CPUID caches"
# (under OVMF the xHCI BAR sits above 512 GiB, which LingOS skips: no USB devices there)
if [ "$UEFI" = 1 ]; then grep -q "smbios=" $OUT/hwinfo-raw.txt && ok "lingboot passed smbios=" || bad "no smbios= from lingboot"
else grep -q "^#USB/Device" $OUT/hwinfo-raw.txt && ok "USB devices listed" || bad "no USB device listed"; fi
[ -n "$f" ] && ok "export wrote Documents/$f" || bad "no export file in Documents"
grep -q "== CPU ==" $OUT/exported.txt 2>/dev/null && ok "export has the report" || bad "export file empty / wrong"
serial | grep -a -E "panic|PANIC|fault|#GP|#PF" | head -5
echo "== $pass passed, $fail failed"
[ $fail -eq 0 ]
