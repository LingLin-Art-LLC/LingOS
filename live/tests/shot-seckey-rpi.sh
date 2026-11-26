#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Pi studio (QEMU raspi3b): Settings > Keys (security keys) renders, and
# "Add key" with no key plugged in waits on "Plug your security key in".
# QEMU here has no emulated FIDO key, so the touch / signature path is only
# covered by `cargo test -p ling-fido` and real hardware.
#   first boot: create account ling / test1234
# Kernel: ling build kernel/rpi-studio --platform rpi --out dist-sk
# Args: [boot seconds] [menu Down count to Settings]
SP=/tmp/piseckey
OUT=$(cd "$(dirname "$0")" && pwd)/out
KIMG=${KIMG:-${LINGOS_ROOT}/dist-sk/rpi/kernel8.img}
SD=$SP/sd.img
rm -rf $SP; mkdir -p $SP $OUT; mkfifo $SP/ser.in $SP/ser.out
python3 "$(dirname "$0")/make-sd-2part.py" "$SD" >/dev/null
truncate -s 2M $SP/boot.img
mformat -i $SP/boot.img -v LINGBOOT ::
dd if=$SP/boot.img of=$SD bs=512 seek=2048 conv=notrunc 2>/dev/null
truncate -s 16M $SP/fat.img
mformat -i $SP/fat.img -v LINGCARD :: || { echo "mformat failed"; exit 1; }
dd if=$SP/fat.img of=$SD bs=512 seek=8192 conv=notrunc 2>/dev/null
cat $SP/ser.out > $SP/serial.log &
exec 3<>$SP/ser.in
field() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}" >&3; sleep 0.03; done; }
down() { local n=$1; for ((i = 0; i < n; i++)); do printf '\033[B' >&3; sleep 0.5; done; }
right() { local n=$1; for ((i = 0; i < n; i++)); do printf '\033[C' >&3; sleep 0.6; done; }
BOOT=${1:-40}
DOWNS=${2:-6}
( sleep $BOOT
  field 'ling'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\r' >&3; sleep 10
  echo "screendump $SP/k0.ppm"; sleep 1                  # the desktop
  printf '\033' >&3; sleep 3
  echo "screendump $SP/k1.ppm"; sleep 1                  # the menu
  # System (Down x6), into its flyout (Right), Settings is 5th (Down x4)
  down $DOWNS; right 1; down 4; printf '\r' >&3; sleep 6
  echo "screendump $SP/k2.ppm"; sleep 1                  # Settings
  right 7; sleep 3
  echo "screendump $SP/k3.ppm"; sleep 1                  # Keys tab
  printf '\r' >&3; sleep 1                              # Enter: name field
  field 'Blue YubiKey'; sleep 0.5; printf '\r' >&3; sleep 4
  echo "screendump $SP/k4.ppm"; sleep 1                  # waiting: plug in
  echo quit ) \
  | timeout $((BOOT + 120)) qemu-system-aarch64 -M raspi3b -kernel "$KIMG" -drive file=$SD,if=sd,format=raw \
      -chardev pipe,id=s0,path=$SP/ser -serial chardev:s0 -monitor stdio -vnc 127.0.0.1:5 >/dev/null 2>&1
for f in k0 k1 k2 k3 k4; do [ -f $SP/$f.ppm ] && ffmpeg -y -loglevel error -i $SP/$f.ppm $OUT/piseckey-$f.png && echo "$f ok"; done
tr -d '\000\r' < $SP/serial.log | grep -a -i -E 'seckey|security key|fido|panic|exception' | head -20
