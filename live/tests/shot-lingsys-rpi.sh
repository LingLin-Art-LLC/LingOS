#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Pi studio (QEMU raspi3b): LingSys (../LingApps/ling-sys) bundled into the
# rpi5 image launches and draws its design-system dashboard from the kernel's
# live stats (stats-lingos.ling). First boot creates account ling/test1234,
# then the Console launches it by name; Ctrl+Q returns.
# Kernel: dist-lsx (ling build kernel/rpi-studio --platform rpi --out dist-lsx)
SP=/tmp/pilingsys
OUT=$(cd "$(dirname "$0")" && pwd)/out
KIMG=${LINGOS_ROOT}/dist-lsx/rpi/kernel8.img
SD=$SP/sd.img
rm -rf $SP; mkdir -p $SP; mkfifo $SP/ser.in $SP/ser.out
python3 "$(dirname "$0")/make-sd-image.py" "$SD" >/dev/null
cat $SP/ser.out > $SP/serial.log &
exec 3<>$SP/ser.in
slow() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}" >&3; sleep 0.03; done; printf '\r' >&3; }
field() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}" >&3; sleep 0.03; done; }
down() { local n=$1; for ((i = 0; i < n; i++)); do printf '\033[B' >&3; sleep 0.5; done; }
BOOT=${1:-45}
( sleep $BOOT
  # first-boot account: user <Tab> pass <Tab> pass <Enter>
  field 'ling'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\r' >&3; sleep 10
  echo "screendump $SP/y0.ppm"; sleep 1                                 # the desktop
  # menu -> Accessories (down 8), expand (Right), -> Console (down 2)
  printf '\033' >&3; sleep 3; down 8
  printf '\033[C' >&3; sleep 1; down 2; printf '\r' >&3; sleep 8
  slow 'lingsys'; sleep 12                                              # launch LingSys full-screen
  echo "screendump $SP/y1.ppm"; sleep 1                                 # the overview tab
  printf '7' >&3; sleep 3                                               # tab 7 = BOARD (board/soc)
  echo "screendump $SP/y2.ppm"; sleep 1
  printf '\021' >&3; sleep 6                                            # Ctrl+Q back to the desktop
  echo "screendump $SP/y3.ppm"; sleep 1
  echo quit ) \
  | timeout $((BOOT + 120)) qemu-system-aarch64 -M raspi3b -kernel "$KIMG" -drive file=$SD,if=sd,format=raw \
      -chardev pipe,id=s0,path=$SP/ser -serial chardev:s0 -monitor stdio -vnc 127.0.0.1:6 >/dev/null 2>&1
for f in y0 y1 y2 y3; do [ -f $SP/$f.ppm ] && ffmpeg -y -loglevel error -i $SP/$f.ppm $OUT/lingsys-$f.png && echo "$f ok"; done
tr -d '\000\r' < $SP/serial.log | grep -a -E 'lingsys|starting|returned|Ctrl|LingSys|panic|exception' | awk '!seen[$0]++' | head -12
