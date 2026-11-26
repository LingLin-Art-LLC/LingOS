#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 desktop: the themed Terminal + the miao temple prompt + ssh-serve.
#   Terminal -> `term ember` (preset) -> `ssh-serve on` -> `lingfu install
#   ling-miao` -> `miao kai` / `miao gong` / `miao wen` -> the prompt line
#   shows user@host /cwd (miao:main +) -> `term paper` + `term font 2`.
# Needs `-cpu max` (TLS entropy via RDRAND) like shot-lingfu-registry.sh.
# Kernel: dist-console (ling build kernel/x86_64-wm --platform kernel --out dist-console)
set -uo pipefail
OUT=$(cd "$(dirname "$0")" && pwd)/out; mkdir -p "$OUT"
W=/tmp/x86term; rm -rf $W; mkdir -p $W/iso/boot/grub
cp ${LINGOS_ROOT}/dist-console/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 128M $W/disk.img
# a FAT32 second disk (media/disk1): big packages stream onto it
truncate -s 64M $W/fat.img
mformat -i $W/fat.img -F -v LINGDATA :: || { echo "mformat failed"; exit 1; }
k() { echo "sendkey $1"; sleep ${2:-0.5}; }
type_str() {
  local s="$1" i c
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      ' ') k spc 0.12 ;; '/') k slash 0.12 ;; '.') k dot 0.12 ;; '-') k minus 0.12 ;; '_') k shift-minus 0.12 ;;
      '"') k shift-apostrophe 0.12 ;; '{') k shift-bracket_left 0.12 ;; '}') k shift-bracket_right 0.12 ;;
      '(') k shift-9 0.12 ;; ')') k shift-0 0.12 ;; '|') k shift-backslash 0.12 ;; '+') k shift-equal 0.12 ;;
      ':') k shift-semicolon 0.12 ;; ',') k comma 0.12 ;; '=') k equal 0.12 ;;
      [A-Z]) k "shift-$(printf '%s' "$c" | tr 'A-Z' 'a-z')" 0.12 ;;
      *) k "$c" 0.12 ;;
    esac
  done
}
{
  sleep 25; k ret 8; k n 8
  # menu rows include category headers: Terminal sits at Down x13
  k meta_l 2
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do k down 0.35; done
  k ret 4
  # the themed graphics Terminal + the SSH/SFTP server switch + miao routing
  type_str "term ember"; k ret 2
  type_str "ssh-serve on"; k ret 3
  type_str "ssh-serve"; k ret 2
  echo "screendump $W/t1.ppm"; sleep 1
  # miao routes to the installed ling-miao package (here: not installed, so the
  # hint). The shrine prompt segment is exercised on the Pi (real SD storage);
  # x86 Live has no persistent writable home to consecrate one in.
  type_str "miao wen"; k ret 3
  type_str "term"; k ret 3
  echo "screendump $W/t2.ppm"; sleep 1
  type_str "term paper"; k ret 2
  type_str "term font 2"; k ret 2
  echo "screendump $W/t3.ppm"; sleep 1
  echo quit
} | timeout 300 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -drive file=$W/fat.img,format=raw,if=ide,index=1,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 1G -cpu max -vga std \
    -netdev user,id=n0 -device e1000,netdev=n0 >/dev/null 2>&1
for f in t1 t2 t3; do [ -f $W/$f.ppm ] && ffmpeg -y -loglevel error -i $W/$f.ppm "$OUT/term-theme-$f.png" && echo "$f ok"; done
cp $W/serial.log "$OUT/term-theme-serial.log" 2>/dev/null
grep -i "sshd\|services\|media\|disk1" $W/serial.log | head -8
