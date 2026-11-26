#!/usr/bin/env python3
"""Is a tone in QEMU's AC97 capture?  dc-media-check.py <audio.wav> <from byte> <Hz> [Hz...]
QEMU's wav backend writes 16-bit stereo 48 kHz and fixes the header only at exit, so the
samples are read raw from the byte offset on. Goertzel power of each asked tone against the
others and a few unrelated frequencies, over 0.25 s windows; prints the windows where the
tone stands out and PASS / FAIL."""
import math, struct, sys

path, start, freqs = sys.argv[1], int(sys.argv[2]), [float(f) for f in sys.argv[3:]]
RATE = 48000
data = open(path, "rb").read()
start = max(44, start - (start - 44) % 4)
raw = data[start:]
n = len(raw) // 4
mono = [(l + r) / 65536.0 for l, r in struct.iter_unpack("<hh", raw[: n * 4])]
print(f"{len(mono) / RATE:.1f} s of capture after the mark")

def goertzel(xs, f):
    w = 2 * math.pi * f / RATE
    c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for x in xs:
        s1, s2 = x + c * s1 - s2, s1
    return (s1 * s1 + s2 * s2 - c * s1 * s2) / max(1, len(xs)) ** 2

ok = True
win = RATE // 4
others = [300.0, 1000.0, 1500.0]
for f in freqs:
    hits = 0
    rms_max = 0.0
    for i in range(0, len(mono) - win, win):
        xs = mono[i : i + win]
        p = goertzel(xs, f)
        ref = max(goertzel(xs, g) for g in others + [x for x in (440, 523, 587, 659, 700, 880) if abs(x - f) > 20])
        if p > 1e-6 and p > 20 * ref:
            hits += 1
            rms_max = max(rms_max, math.sqrt(p))
    print(f"{f:.0f} Hz: in {hits} windows ({hits * 0.25:.2f} s), amplitude ~{rms_max:.3f}")
    if hits < 2:
        ok = False
print("PASS" if ok else "FAIL")
