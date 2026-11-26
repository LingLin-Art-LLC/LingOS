#!/usr/bin/env python3
"""A/V sync of a `screenrec flash` recording: each flash turns one frame white
and starts a 1 kHz beep at the same moment. Prints audio-minus-video offsets.
  screenrec-sync.py <mono s16le 48 kHz pcm> <ffmpeg signalstats YAVG metadata file>
"""
import math
import re
import struct
import sys

d = open(sys.argv[1], 'rb').read()
s = struct.unpack('<%dh' % (len(d) // 2), d)
sr = 48000
# white frames: YAVG > 200, the first of each run
t = None
whites = []
for line in open(sys.argv[2]):
    m = re.search(r'pts_time:([0-9.]+)', line)
    if m:
        t = float(m.group(1))
        continue
    m = re.search(r'YAVG=([0-9.]+)', line)
    if m and t is not None and float(m.group(1)) > 200 and (not whites or t - whites[-1] > 1.0):
        whites.append(t)
# beep onsets: 1 kHz energy (Goertzel over 2 ms windows) crossing 10% of the peak
win = 96
k = 2 * math.cos(2 * math.pi * 1000 / sr)
e = []
for i in range(0, len(s) - win, win):
    q1 = q2 = 0.0
    for v in s[i:i + win]:
        q1, q2 = v + k * q1 - q2, q1
    e.append(q1 * q1 + q2 * q2 - k * q1 * q2)
th = max(e) * 0.1 if e else 1
onsets = []
for j, v in enumerate(e):
    if v > th and (not onsets or j * win / sr - onsets[-1] > 1.0):
        onsets.append(j * win / sr)
print("white frames at", ["%.3f" % x for x in whites])
print("beeps at", ["%.3f" % x for x in onsets])
offs = [b - min(whites, key=lambda w: abs(w - b)) for b in onsets] if whites else []
print("audio minus video (ms):", ["%+.0f" % (o * 1000) for o in offs])
print("PASS" if offs and all(abs(o) < 0.060 for o in offs) else "SYNC OFF")
