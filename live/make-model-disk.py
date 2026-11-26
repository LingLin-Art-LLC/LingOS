#!/usr/bin/env python3
"""Write a model disk for LingOS: a raw image holding one GGUF file, for the second IDE drive.

    python live/make-model-disk.py ../LingStationX/assets/models/Qwen3-0.6B-Q8_0.gguf [dist/models.img]

Layout: sector 0 = b"LINGLLM1" + the GGUF's length (u64, little endian) + zeros; the GGUF itself starts at sector 1 and is padded to a whole
number of sectors. LingOS's `ask` / `llm load` commands (kernel drivers/llm.rs) read it from the primary bus's slave drive.
"""
import os
import struct
import sys

if len(sys.argv) < 2:
    sys.exit(__doc__)
src = sys.argv[1]
out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'dist', 'models.img')
size = os.path.getsize(src)
with open(src, 'rb') as f:
    if f.read(4) != b'GGUF':
        sys.exit(f'{src} is not a GGUF file')
os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
with open(src, 'rb') as f, open(out, 'wb') as o:
    o.write((b'LINGLLM1' + struct.pack('<Q', size)).ljust(512, b'\0'))
    while True:
        chunk = f.read(8 << 20)
        if not chunk:
            break
        o.write(chunk)
    pad = (-size) % 512
    if pad:
        o.write(b'\0' * pad)
print(f'wrote {out}: {size >> 20} MB of model + 1 header sector')
