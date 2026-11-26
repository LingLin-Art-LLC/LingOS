#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Pi studio (QEMU raspi3b, SD image): the miao temple prompt + the themed
# Terminal, on the Pi's real SD-card storage (writable home, unlike x86 Live).
#   first boot: create account ling / test1234
#   Console: consecrate a shrine in the home via `ling eval`, cd into it, and
#     the zsh-style prompt gains (miao:main +) -- branch + dirty mark, colored
#   also: ssh-serve status, and `miao wen` routing to the seeded package
# pkg-ling-miao is pre-seeded onto the SD FAT partition (media/card).
# Kernel: dist-lsx (ling build kernel/rpi-studio --platform rpi --out dist-lsx)
SP=/tmp/pimiao
OUT=$(cd "$(dirname "$0")" && pwd)/out
KIMG=${LINGOS_ROOT}/dist-lsx/rpi/kernel8.img
SRC=${LINGOS_ROOT}/../ling-source
SD=$SP/sd.img
rm -rf $SP; mkdir -p $SP; mkfifo $SP/ser.in $SP/ser.out
# two FAT partitions: p1 boot (skipped), p2 data -> media/card (packages live here)
python3 "$(dirname "$0")/make-sd-2part.py" "$SD" >/dev/null
# p1 boot placeholder (2 MiB FAT)
truncate -s 2M $SP/boot.img
mformat -i $SP/boot.img -v LINGBOOT ::
dd if=$SP/boot.img of=$SD bs=512 seek=2048 conv=notrunc 2>/dev/null
# p2 data (16 MiB FAT16) with the package pre-seeded, the shape a lingfu install leaves
truncate -s 16M $SP/fat.img
mformat -i $SP/fat.img -v LINGCARD :: || { echo "mformat failed"; exit 1; }
mmd -i $SP/fat.img ::pkg-ling-miao ::pkg-ling-miao/os ::packages
mcopy -i $SP/fat.img "$SRC/Ling.toml" ::pkg-ling-miao/Ling.toml
mcopy -i $SP/fat.img "$SRC/os/miao_os.ling" ::pkg-ling-miao/os/miao_os.ling
printf '1.0.1\n' > $SP/ver.txt
mcopy -i $SP/fat.img $SP/ver.txt ::packages/ling-miao
dd if=$SP/fat.img of=$SD bs=512 seek=8192 conv=notrunc 2>/dev/null
cat $SP/ser.out > $SP/serial.log &
exec 3<>$SP/ser.in
slow() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}" >&3; sleep 0.03; done; printf '\r' >&3; }
field() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}" >&3; sleep 0.03; done; }
down() { local n=$1; for ((i = 0; i < n; i++)); do printf '\033[B' >&3; sleep 0.5; done; }
BOOT=${1:-40}
( sleep $BOOT
  # first-boot account: user <Tab> pass <Tab> pass <Enter>
  field 'ling'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\t' >&3; sleep 0.5
  field 'test1234'; sleep 0.5; printf '\r' >&3; sleep 10
  echo "screendump $SP/m0.ppm"; sleep 1                                 # the desktop
  # menu -> Accessories (down 8), expand it (Right), -> Console (down 2)
  printf '\033' >&3; sleep 3; down 8
  printf '\033[C' >&3; sleep 1; down 2; printf '\r' >&3; sleep 8
  slow 'ling eval bind main = do { fs_mkdir(".miao") write_file(".miao/SOUL", "soul: main") write_file(".miao/altar", "sutra|x") }'; sleep 6
  slow 'cd home/ling'; sleep 3
  echo "screendump $SP/m1.ppm"; sleep 1                                 # prompt: /home/ling (miao:main +)
  slow 'miao wen'; sleep 6
  slow 'ssh-serve'; sleep 3
  echo "screendump $SP/m2.ppm"; sleep 1
  echo quit ) \
  | timeout $((BOOT + 150)) qemu-system-aarch64 -M raspi3b -kernel "$KIMG" -drive file=$SD,if=sd,format=raw \
      -chardev pipe,id=s0,path=$SP/ser -serial chardev:s0 -monitor stdio -vnc 127.0.0.1:5 >/dev/null 2>&1
for f in m0 m1 m2; do [ -f $SP/$f.ppm ] && ffmpeg -y -loglevel error -i $SP/$f.ppm $OUT/pimiao-$f.png && echo "$f ok"; done
tr -d '\000\r' < $SP/serial.log | grep -a -E 'consecrated|offered|rite|soul|serene|ssh-serve|shrine|miao|home/ling' | awk '!seen[$0]++' | head -20
