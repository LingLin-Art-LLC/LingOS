#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# Pi boot screen (QEMU raspi3b, SD image): a burst of screendumps from power-on
# until the desktop, keeping the frames that show the boot screen (the
# ROYGBIV ring) -- out/boot-rpi-*.png. Run under WSL Arch.
SP=/tmp/piboot
OUT=$(cd "$(dirname "$0")" && pwd)/out
KIMG=${KIMG:-${LINGOS_ROOT}/dist-lsx/rpi/kernel8.img}
SD=$OUT/sd.img
[ -f "$SD" ] || python3 "$(dirname "$0")/make-sd-image.py" "$SD"
rm -rf $SP; mkdir -p $SP/d
( sleep 1
  for i in $(seq -w 0 119); do echo "screendump $SP/d/$i.ppm"; sleep 0.5; done
  echo quit ) \
  | timeout 120 qemu-system-aarch64 -M ${MACH:-raspi3b} -kernel "$KIMG" -drive file=$SD,if=sd,format=raw \
      -serial file:$SP/serial.log -monitor stdio -vnc 127.0.0.1:5 >/dev/null 2>&1
rm -f $OUT/boot-rpi-*.png
cp $SP/serial.log $OUT/serial-bootscreen-rpi.log
python3 - "$SP/d" "$OUT" <<'EOF'
import sys, os
d, out = sys.argv[1], sys.argv[2]
kept = 0
for f in sorted(os.listdir(d)):
    p = os.path.join(d, f)
    data = open(p, 'rb').read()
    parts = data.split(b'\n', 3)
    w, h = map(int, parts[1].split())
    px = parts[3]
    s = min(w, h) / 760.0
    y = int(h / 2 - 175 * s)
    row = px[y * w * 3:(y + 1) * w * 3]
    bright = sum(1 for x in range(0, w) if max(row[3 * x:3 * x + 3]) > 180 and min(row[3 * x:3 * x + 3]) < 120)
    c = px[(h // 2 * w + w // 2) * 3:(h // 2 * w + w // 2) * 3 + 3]
    if bright > 20 and max(c) < 40:
        kept += 1
        os.system(f"ffmpeg -y -loglevel error -i {p} {out}/boot-rpi-{f[:-4]}.png")
print("frames", len(os.listdir(d)), "boot-screen frames", kept)
EOF
tr -d '\000\r' < $SP/serial.log | grep -a -E 'storage:|panic|exception|lingrt|net:|gic|mmu|heartbeat|mm:|PANIC|boot' | awk '!seen[$0]++' | head -20
