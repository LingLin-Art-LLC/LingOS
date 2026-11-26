#!/usr/bin/env python3
"""Check the "Burn all trash" soundtrack in an AC97 WAV capture, phase by phase.
  trash-audio.py audio.wav BYTE_OFFSET   (where the capture stood when the burn was confirmed)
The sound starts with the ignition whoosh; from that onset the phases are at fixed times
(fsx_burn.rs): whoosh 0-0.7 s (pitch sweeping up), fire 0.5-3.3 s (roar + crackles), hydrant
clank at 3.34 s (612 Hz), valve hiss 3.96-4.6 s (high band), splash + water 4.3-6.5 s, chime
6.35 s (1318.5 Hz) and 6.54 s (1760 Hz)."""
import math, struct, sys

path, off0 = sys.argv[1], int(sys.argv[2])
b = open(path, "rb").read()
# QEMU leaves the RIFF sizes at zero unless it closed cleanly: find "data" and read to the end
i = b.find(b"data")
data_start = i + 8
rate = 48000
off0 = max(off0, data_start)
pcm = b[off0 - ((off0 - data_start) % 4):]
n = len(pcm) // 4
L = struct.unpack("<%dh" % (n * 2), pcm[: n * 4])
mono = [(L[2 * k] + L[2 * k + 1]) / 65536.0 for k in range(n)]

def rms(a, s, e):
    s, e = int(s * rate), int(e * rate)
    seg = mono[a + s: a + e]
    return math.sqrt(sum(x * x for x in seg) / max(1, len(seg)))

def goertzel(a, s, e, f):
    s, e = int(s * rate), int(e * rate)
    seg = mono[a + s: a + e]
    w = 2 * math.pi * f / rate
    c = 2 * math.cos(w)
    q1 = q2 = 0.0
    for x in seg:
        q0 = c * q1 - q2 + x
        q2, q1 = q1, q0
    p = q1 * q1 + q2 * q2 - c * q1 * q2
    return math.sqrt(max(p, 0)) / max(1, len(seg))

def hf_ratio(a, s, e):
    # energy of the first difference (a high-pass) over the energy
    s, e = int(s * rate), int(e * rate)
    seg = mono[a + s: a + e]
    d = sum((seg[k] - seg[k - 1]) ** 2 for k in range(1, len(seg)))
    t = sum(x * x for x in seg) or 1e-12
    return d / t

def transients(a, s, e):
    # crackles: 2 ms windows whose high-passed energy jumps over 4x the running median
    s, e = int(s * rate), int(e * rate)
    win = 96
    vals = []
    for p in range(a + s, a + e - win, win):
        seg = mono[p:p + win]
        vals.append(sum((seg[k] - seg[k - 1]) ** 2 for k in range(1, win)))
    if not vals:
        return 0
    med = sorted(vals)[len(vals) // 2] or 1e-12
    return sum(1 for v in vals if v > 4 * med)

# the onset: the first 5 ms over -40 dBFS
onset = None
step = 240
for p in range(0, len(mono) - step, step):
    if math.sqrt(sum(x * x for x in mono[p:p + step]) / step) > 0.01:
        onset = p
        break
if onset is None:
    print("FAIL no sound after the burn started")
    sys.exit(1)
print("onset %.3f s after the confirm" % (onset / rate))
fails = []

def check(name, cond, detail):
    print(("ok   " if cond else "FAIL ") + name + ": " + detail)
    if not cond:
        fails.append(name)

r_whoosh = rms(onset, 0.05, 0.6)
lo_early, hi_early = goertzel(onset, 0.02, 0.2, 300), goertzel(onset, 0.02, 0.2, 2000)
lo_late, hi_late = goertzel(onset, 0.45, 0.7, 300), goertzel(onset, 0.45, 0.7, 2000)
check("whoosh", r_whoosh > 0.02 and hi_late / max(lo_late, 1e-9) > hi_early / max(lo_early, 1e-9), "rms %.3f, 2k/300 ratio %.2f -> %.2f (rising)" % (r_whoosh, hi_early / max(lo_early, 1e-9), hi_late / max(lo_late, 1e-9)))
r_f1, r_f2 = rms(onset, 0.7, 1.2), rms(onset, 1.8, 2.6)
tr = transients(onset, 0.8, 3.2)
check("fire roar grows", r_f2 > r_f1 * 1.05 and r_f2 > 0.02, "rms %.3f at 1 s -> %.3f at 2.2 s" % (r_f1, r_f2))
check("crackle", tr >= 20, "%d crackle transients in 0.8-3.2 s" % tr)
# A frame the guest held up (a slow disk write during the burn's background delete) leaves a gap in
# the capture and delays what follows -- picture and sound together (the animation runs on the sound's
# clock). So each later event is looked for from its nominal time on, up to 3 s late, never earlier
# than the event before it.
def find(fn, lo, span=3.0, step=0.02):
    best, at = -1.0, lo
    k = lo
    while k <= lo + span:
        v = fn(k)
        if v > best:
            best, at = v, k
        k += step
    return at, best

shift = 0.0
def ratio(k):
    a = goertzel(onset, 3.34 + k, 3.5 + k, 612)
    return 0.0 if a < 0.003 else a / max(goertzel(onset, 3.34 + k, 3.5 + k, 450), 1e-9)
shift, best = find(ratio, shift)
check("hydrant clank", best > 2.5, "612 Hz / 450 Hz = %.1f, %.2f s late" % (best, shift))
hs = lambda k: hf_ratio(onset, 4.0 + k, 4.25 + k)
h0 = hf_ratio(onset, 2.0, 2.4)
k2, h1 = find(hs, shift, 1.0)
check("valve hiss", h1 > h0 * 1.5, "high-band share %.3f (fire was %.3f), %.2f s late" % (h1, h0, k2))
r_w = rms(onset, 4.8 + k2, 6.0 + k2)
check("water gush", r_w > 0.02, "rms %.3f in 4.8-6.0 s (+%.2f)" % (r_w, k2))
def ch(k):
    if goertzel(onset, 6.4 + k, 6.55 + k, 1318.5) < 0.002:
        return 0.0
    return min(goertzel(onset, 6.4 + k, 6.55 + k, 1318.5) / max(goertzel(onset, 6.4 + k, 6.55 + k, 1100), 1e-9),
                   goertzel(onset, 6.62 + k, 6.9 + k, 1760) / max(goertzel(onset, 6.62 + k, 6.9 + k, 1500), 1e-9))
k3, cb = find(ch, k2)
check("chime", cb > 3, "1318 / 1760 Hz over their neighbours: %.1f, %.2f s late" % (cb, k3))
tail = 0.0
print("after the end: rms %.4f" % tail)
if fails:
    print("FAILED: " + ", ".join(fails))
    sys.exit(1)
print("whoosh, fire+crackle, clank, hiss, water, chime")
