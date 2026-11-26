#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Seed a LingOS system disk with the account osdev / osdev (for a fresh VM).
# Boot 1: Live first boot creates live/live -> Console -> rename-user osdev,
#         passwd osdev. Boot 2: sign in as osdev / osdev to prove it.
# Out: $OUTDIR/lingos.iso (BIOS GRUB, the wm kernel) + $OUTDIR/system.img
# Kernel: dist-sk (ling build kernel/x86_64-wm --platform kernel --out dist-sk)
set -uo pipefail
OUTDIR=${OUTDIR:?set OUTDIR}
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
SHOTS=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$SHOTS" "$OUTDIR"
QM="python3 $(cd "$(dirname "$0")" && pwd)/qmp-mouse.py"
W=/tmp/osdevdisk; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
if [ -z "${VERIFY_ONLY:-}" ]; then
grub-mkrescue -o $OUTDIR/lingos.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
rm -f $OUTDIR/system.img; truncate -s 2G $OUTDIR/system.img
fi
k() { echo "sendkey $1"; sleep ${2:-0.45}; }
typ() {  # a word: letters, digits, '-' and ' '
  local s="$1" i c
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case "$c" in "-") k minus ;; " ") k spc ;; *) k "$c" ;; esac
  done
}
qemu() {
  timeout 300 qemu-system-x86_64 -cdrom $OUTDIR/lingos.iso -drive file=$OUTDIR/system.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial$1.log -display none -monitor stdio -m 4G -smp 2 -enable-kvm -cpu host -vga std \
    -qmp unix:$W/qmp,server,nowait >/dev/null 2>&1
}
# ── boot 1 ──
[ -z "${VERIFY_ONLY:-}" ] && {
  sleep 20; k ret 6                      # locale picker
  k y 27                                 # start the SSH server at boot? yes
  typ live; k ret 10                     # sign in live / live
  echo "screendump $W/a0.ppm"; sleep 1
  # Console from the dock by keyboard: Right x4 walks to it (index 3), Enter opens it
  k right 0.6; k right 0.6; k right 0.6; k right 0.6
  echo "screendump $W/a05.ppm"; sleep 1     # dock out, Console picked
  k ret 12                               # the Terminal takes a while to come up
  echo "screendump $W/a1.ppm"; sleep 1
  k ret 2                                # a throwaway line: keys land once this echoes
  typ "rename-user osdev"; k ret 1.5; typ live; k ret 4
  typ "passwd osdev"; k ret 1.5; typ live; k ret 6
  echo "screendump $W/a2.ppm"; sleep 1
  echo quit
} | qemu 1
# ── boot 2: sign in as osdev ──
{
  sleep 30; k ret 15                     # locale picker
  echo "screendump $W/b0.ppm"; sleep 1   # sign-in screen
  typ osdev; k ret 12
  echo "screendump $W/b1.ppm"; sleep 1   # desktop
  echo quit
} | qemu 2
for f in a0 a05 a1 a2 b0 b1; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$SHOTS/osdev-$f.png" && echo "$f ok"; done
echo "=== boot 1 serial ==="; tr -d '\000' < $W/serial1.log | grep -a -iE 'rename|passwd|user|panic|fault' | head -20
echo "=== boot 2 serial ==="; tr -d '\000' < $W/serial2.log | grep -a -iE 'user|keyring|panic|fault|first boot|ssh' | head -20
