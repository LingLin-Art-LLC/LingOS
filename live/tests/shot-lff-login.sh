#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# FLY for FUN online login on the x86 desktop: launch it (Games > Fly for Fun),
# click the password field (QMP mouse), type a password, click Connect, and
# screendump the result. Needs the asset disk (~/lff-disk1.img, make-lff-disk.sh).
#   ./shot-lff-login.sh [password]
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$HERE/out
PASS=${1:-lingostest1}
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-console/kernel/lingos-wm-x86_64}
W=/tmp/x86lffl; rm -rf $W; mkdir -p $W/iso/boot/grub
cp "$KERNEL" $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 512M $W/disk.img
Q=$W/qmp.sock
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
m() { python3 $HERE/qmp-mouse.py $Q "$@"; }
type_str() { local s="$1" i c; for ((i = 0; i < ${#s}; i++)); do c="${s:i:1}"; case "$c" in .) k dot 0.5 ;; *) k "$c" 0.5 ;; esac; done; }
SERVER=${SERVER:-}
CHAR=${CHAR:-os$(date +%H%M%S)}
{
  sleep 25; k ret 8; k n 10
  k meta_l 2
  for ((i = 0; i < 16; i++)); do k down 0.3; done
  k ret 120
  echo "screendump $W/l0.ppm"; sleep 1
  # field centres at 1920x1080: name 435, password 523, server 610; Connect 703
  if [ -n "$SERVER" ]; then
    m home; sleep 0.5; m move 960 610; sleep 0.5; m click; sleep 6
    for ((i = 0; i < 16; i++)); do k backspace 0.4; done
    type_str "$SERVER"; sleep 1
  fi
  if [ "${FIELD:-1}" != 0 ]; then
    m home; sleep 0.5; m move 960 523; sleep 0.5; m click; sleep 6
    type_str "$PASS"; sleep 1
  fi
  echo "screendump $W/l1.ppm"; sleep 1
  m home; sleep 0.5; m move 960 703; sleep 0.5; m click; sleep 15
  echo "screendump $W/l2.ppm"; sleep 1
  sleep 20
  echo "screendump $W/l3.ppm"; sleep 1
  # character select: "+ new character" (screen 305,533) -> the create screen
  m home; sleep 0.5; m move 305 533; sleep 0.5; m click; sleep 15
  echo "screendump $W/l4.ppm"; sleep 1
  # create: name field (276,365) -> a fresh name -> 생성 (166,736) -> world join
  m home; sleep 0.5; m move 276 365; sleep 0.5; m click; sleep 6
  type_str "$CHAR"; sleep 2
  m home; sleep 0.5; m move 166 736; sleep 0.5; m click; sleep 40
  echo "screendump $W/l5.ppm"; sleep 1
  sleep 40
  echo "screendump $W/l6.ppm"; sleep 1
  # the new character's row (305,498) -> enter the world
  m home; sleep 0.5; m move 305 498; sleep 0.5; m click; sleep 60
  echo "screendump $W/l7.ppm"; sleep 1
  sleep 60
  echo "screendump $W/l8.ppm"; sleep 1
  echo quit
} | timeout 1000 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -drive file=$HOME/lff-disk1.img,format=raw,if=ide,index=1 \
    -qmp unix:$Q,server,nowait \
    -serial file:$W/serial.log -display none -monitor stdio -m 2G -cpu max -vga std \
    -nic user,model=e1000 >/dev/null 2>&1
tr -d '\000\r' < $W/serial.log > $OUT/serial-lff.log
for f in l0 l1 l2 l3 l4 l5 l6 l7 l8; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm $OUT/lff-$f.png && echo "$f ok"; done
tr -d '\000\r' < $W/serial.log | grep -aiE 'app:|panic|exception|net_|not implemented|display:|g3d|gltf' | awk '!seen[$0]++' | head -60
