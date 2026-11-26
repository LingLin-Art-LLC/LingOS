#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86 boot screen: boot the WM kernel (GRUB Live entry) and take a burst of
# screendumps while it comes up, keeping the frames that show the boot screen
# (the ROYGBIV ring) -- out/boot-x86-*.png. Run under WSL Arch.
#   KERNEL=/mnt/c/.../lingos-wm-x86_64 ./shot-bootscreen.sh
set -uo pipefail
OUT=$(cd "$(dirname "$0")" && pwd)/out
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-console/kernel/lingos-wm-x86_64}
W=/tmp/x86boot; rm -rf $W; mkdir -p $W/iso/boot/grub $W/d
cp "$KERNEL" $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 128M $W/disk.img
{
  sleep 2
  for i in $(seq -w 0 159); do echo "screendump $W/d/$i.ppm"; sleep 0.2; done
  echo quit
} | timeout 120 qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -monitor stdio -m 1G -cpu max -vga std >/dev/null 2>&1
rm -f $OUT/boot-x86-*.png
python3 - "$W/d" "$OUT" <<'EOF'
import sys, os
d, out = sys.argv[1], sys.argv[2]
kept = 0
for f in sorted(os.listdir(d)):
    p = os.path.join(d, f)
    data = open(p, 'rb').read()
    # P6 header: "P6\n<w> <h>\n255\n"
    parts = data.split(b'\n', 3)
    w, h = map(int, parts[1].split())
    px = parts[3]
    # sample the ring band: count saturated ROYGBIV-ish pixels on a row through the ring
    s = min(w, h) / 760.0
    y = int(h / 2 - 175 * s)
    row = px[y * w * 3:(y + 1) * w * 3]
    bright = sum(1 for x in range(0, w) if max(row[3 * x:3 * x + 3]) > 180 and min(row[3 * x:3 * x + 3]) < 120)
    c = px[(h // 2 * w + w // 2) * 3:(h // 2 * w + w // 2) * 3 + 3]
    if bright > 20 and max(c) < 40:
        kept += 1
        os.system(f"ffmpeg -y -loglevel error -i {p} {out}/boot-x86-{f[:-4]}.png")
print("frames", len(os.listdir(d)), "boot-screen frames", kept)
EOF
tr -d '\000\r' < $W/serial.log | grep -iE "panic|exception|wm: entering" | head
