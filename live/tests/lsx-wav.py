#!/usr/bin/env python3
"""Measure LingStationX renders (16-bit stereo WAV) for the LingOS feature tests. No numpy.

  lsx-wav.py stats a.wav [t0 t1]              rms, peak, tail rms (last 1 s or [t0,t1) s), brightness (HF proxy)
  lsx-wav.py win a.wav t0 t1                  one window: rms, left / right rms, brightness
  lsx-wav.py diff a.wav b.wav                 rms of a-b relative to rms of a
  lsx-wav.py tone a.wav <hz> [<hz> ...]       Goertzel energy per frequency (relative to total), whole file
Prints one line of key=value pairs per call; the shell tests compare the numbers.
"""
import math
import struct
import sys
import wave


def load(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    # renders are proper WAVs; QEMU's capture can leave sizes 0 -> read past the 44-byte header
    try:
        w = wave.open(path, "rb")
        ch, sw, rate, n = w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()
        data = w.readframes(n)
        w.close()
        if n == 0:
            raise wave.Error("empty")
    except (wave.Error, EOFError):
        ch, sw, rate, data = 2, 2, 48000, raw[44:]
    if sw == 2:
        cnt = len(data) // 2
        vals = struct.unpack("<%dh" % cnt, data[: cnt * 2])
        scale = 32768.0
    elif sw == 3:
        cnt = len(data) // 3
        vals = [int.from_bytes(data[i * 3:i * 3 + 3], "little", signed=True) for i in range(cnt)]
        scale = 8388608.0
    else:
        cnt = len(data) // 4
        vals = struct.unpack("<%df" % cnt, data[: cnt * 4])
        scale = 1.0
    mono = []
    for i in range(0, len(vals) - ch + 1, ch):
        mono.append(sum(vals[i:i + ch]) / (ch * scale))
    return mono, rate


def rms(x):
    return math.sqrt(sum(v * v for v in x) / max(1, len(x)))


def stats(path, t0=None, t1=None):
    x, rate = load(path)
    # the tail window: the last second, or [t0, t1) seconds
    tail = x[int(t0 * rate):int(t1 * rate)] if t0 is not None else (x[-rate:] if len(x) > rate else x)
    d = [x[i] - x[i - 1] for i in range(1, len(x))]
    r = rms(x)
    print("file=%s secs=%.2f rms=%.6f peak=%.4f tail_rms=%.6f bright=%.4f" % (path, len(x) / rate, r, max((abs(v) for v in x), default=0), rms(tail), rms(d) / max(r, 1e-12)))


def win(path, t0, t1):
    """one time window, both channels: rms, left / right rms, brightness"""
    with open(path, "rb") as fh:
        raw = fh.read()
    try:
        w = wave.open(path, "rb")
        ch, rate, n = w.getnchannels(), w.getframerate(), w.getnframes()
        data = w.readframes(n)
        w.close()
        if n == 0:
            raise wave.Error("empty")
    except (wave.Error, EOFError):
        ch, rate, data = 2, 48000, raw[44:]
    cnt = len(data) // 2
    vals = struct.unpack("<%dh" % cnt, data[: cnt * 2])
    a, b = int(t0 * rate) * ch, int(t1 * rate) * ch
    seg = vals[a:b]
    left = [v / 32768.0 for v in seg[0::ch]]
    right = [v / 32768.0 for v in seg[1::ch]] if ch > 1 else left
    mono = [(x + y) * 0.5 for x, y in zip(left, right)]
    d = [mono[i] - mono[i - 1] for i in range(1, len(mono))]
    r = rms(mono)
    print("rms=%.6f l=%.6f r=%.6f bright=%.4f" % (r, rms(left), rms(right), rms(d) / max(r, 1e-12)))


def diff(a, b):
    x, _ = load(a)
    y, _ = load(b)
    n = min(len(x), len(y))
    dd = [x[i] - y[i] for i in range(n)]
    print("rel_diff=%.6f rms_a=%.6f rms_b=%.6f len_a=%d len_b=%d" % (rms(dd) / max(rms(x[:n]), 1e-12), rms(x[:n]), rms(y[:n]), len(x), len(y)))


def tone(path, freqs):
    x, rate = load(path)
    tot = sum(v * v for v in x) * len(x) / 2 or 1e-12
    out = []
    for f in freqs:
        w = 2 * math.pi * f / rate
        c = 2 * math.cos(w)
        s1 = s2 = 0.0
        for v in x:
            s0 = v + c * s1 - s2
            s2, s1 = s1, s0
        p = s1 * s1 + s2 * s2 - c * s1 * s2
        out.append("hz%g=%.4f" % (f, p / tot))
    print(" ".join(out))


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "stats":
        stats(sys.argv[2], *(float(v) for v in sys.argv[3:5]))
    elif cmd == "win":
        win(sys.argv[2], float(sys.argv[3]), float(sys.argv[4]))
    elif cmd == "diff":
        diff(sys.argv[2], sys.argv[3])
    elif cmd == "tone":
        tone(sys.argv[2], [float(f) for f in sys.argv[3:]])
