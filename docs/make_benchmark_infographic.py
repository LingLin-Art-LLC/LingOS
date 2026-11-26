"""docs/lingos-benchmarks.svg: LingOS benchmark results in the Ling design system.

Reuses the drawing helpers of make_infographic.py (everything above its page
section). Numbers come from live/tests/bench-os.sh (2026-11-12 run).
    python make_benchmark_infographic.py <design-system dir with font/> <out.svg>
"""
import math, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
_src = open(os.path.join(HERE, "make_infographic.py"), encoding="utf-8").read()
exec(_src.split("# ---------- page ----------")[0])   # C, KEYS, W, M, G, PW, BODY, P, defs, helpers

# ---------- measured (live/tests/bench-os.sh, QEMU+KVM, 8 vCPU, 8 GB) ----------
B3D = {  # cores -> ms/frame at 1920x1080
    "20k": [(1, 220.32), (2, 89.16), (4, 49.85), (8, 31.08)],
    "100k": [(1, 963.23), (2, 421.77), (4, 220.34), (8, 134.79)],
}
FRAME = [  # desktop idle at 60 Hz: stage, avg ms
    ("Ling script / VM", 0.6, "fn"), ("builtins", 0.8, "fn"), ("2-D draw", 0.1, "lit"),
    ("compose + cursor", 0.1, "ctl"), ("framebuffer write", 0.7, "asm"), ("tasks + isolates", 0.5, "call"),
]
IDLE = 13.9
BOOT = [  # seconds from QEMU start
    (16.9, "kernel up, drivers probed", "asm"),
    (31.1, "network: DHCP lease", "call"),
    (34.3, "desktop loop running", "ctl"),
    (39.0, "signed in, keyring open", "mod"),
]
LOGIN = 4.82

y = M
# ---------- title plate ----------
TH = 150
P(frame(M, y, W - 2 * M, TH, C["mod"]))
w_svg, wlen = word(M + 40, y + 36, 64, "BENCH", C["mod"])
P(w_svg)
tx = M + 40 + wlen + 36
P(text(tx, y + 66, "LingOS benchmarks", C["mod"], size=34, weight=600))
P(text(tx, y + 96, "The x86-64 kernel measured from boot to desktop, 3-D, memory and I/O.", C["mod"], size=17))
P(text(tx, y + 120, "QEMU + KVM  ·  i9-14900K host  ·  8 vCPUs  ·  8 GB  ·  1920×1080", C["ink"], size=14))
P(text(W - M - 28, y + TH - 22, "run 2026-11-12", C["ink"], size=12, anchor="end", ls="1"))
y += TH + G

# ---------- headline numbers ----------
heads = [("60", "fps on the desktop, held", "ctl"), ("2.7", "ms of work per frame", "ctl"),
         ("7.1×", "3-D speed-up on 8 cores", "fn"), ("39", "s from power-on to signed in", "asm"),
         ("8", "ms garbage-collector pause", "bind")]
HH = 120
cw = (W - 2 * M - 4 * G) / 5
for i, (val, cap, k) in enumerate(heads):
    x = M + i * (cw + G)
    P(frame(x, y, cw, HH, C[k]))
    s = 34
    tot = len(val) * (s + 4) - 4
    for j, ch in enumerate(val):
        P(tile(x + (cw - tot) / 2 + j * (s + 4), y + 22, s, ch, C[k], face="body"))
    P(text(x + cw / 2, y + 90, cap, C[k], size=13.5, anchor="middle"))
y += HH + G

def panel_head(px, py, pw, k, label, title, i):
    col = C[k]
    hb_x, hb_y, hb_w, hb_h = px + 8, py + 8, 152, 48
    P(hatch_rect(hb_x, hb_y, hb_w, hb_h, 45 if i % 2 == 0 else 30, 7, col))
    P(f'<path d="M{hb_x+hb_w} {hb_y}V{hb_y+hb_h}H{px+pw-8}" fill="none" stroke="{col}" stroke-width="1"/>')
    P(f'<rect x="{px+18}" y="{py+14}" width="36" height="36" fill="#000" stroke="none"/>')
    P(node_hatched(px + 36, py + 32, 13, k, col))
    ts = 22
    for j, ch in enumerate(label):
        tx_ = px + 62 + j * (ts + 3)
        P(f'<rect x="{tx_-2}" y="{py+19}" width="{ts+4}" height="{ts+4}" fill="#000"/>')
        P(tile(tx_, py + 21, ts, ch, col))
    P(text(hb_x + hb_w + 16, py + 39, title, col, size=17, weight=600))

def hbar(x, y0, w, h, col, angle=45, sp=5):
    if w < 1:
        return
    P(hatch_rect(x, y0, w, h, angle, sp, col, inset=0))
    P(f'<rect x="{x:.1f}" y="{y0:.1f}" width="{w:.1f}" height="{h}" fill="none" stroke="{col}" stroke-width="1.4"/>')

# ---------- 3-D scaling (full width) ----------
PH = 300
k = "fn"; col = C[k]
P(frame(M, y, W - 2 * M, PH, col))
panel_head(M, y, W - 2 * M, k, "3D", "bench3d: lit, depth-tested triangles, offscreen 1920×1080", 0)
cx0 = M + 40
gy = y + 84
for name, rows in (("20k", B3D["20k"]), ("100k", B3D["100k"])):
    half = (W - 2 * M - 100) / 2
    base = rows[0][1]
    P(text(cx0, gy, f"{name} triangles per frame", col, size=15, weight=600))
    P(text(cx0 + half - 20, gy, "ms per frame  (shorter is faster)", C["ink"], size=12, anchor="end"))
    by = gy + 16
    maxw = half - 170
    for cores, ms in rows:
        bw = maxw * ms / base
        P(text(cx0, by + 17, f"{cores} core{'s' if cores > 1 else ''}", col, size=13.5))
        hbar(cx0 + 70, by + 3, bw, 20, col, 45 if cores % 2 else -45)
        # ideal (linear) scaling tick
        ideal = maxw / cores
        P(f'<path d="M{cx0+70+ideal:.1f} {by}V{by+26}" stroke="{C["ink"]}" stroke-width="1.4" stroke-dasharray="3 3"/>')
        P(text(cx0 + 70 + max(bw, ideal) + 8, by + 17, f"{ms:.0f} ms  ×{base/ms:.2f}", col, size=13.5))
        by += 34
    P(text(cx0, by + 16, f"{1000/rows[-1][1]:.1f} fps on 8 cores vs {1000/base:.1f} on one; every core count drew the identical image",
           C["ink"], size=12))
    cx0 += half + 20
P(text(M + 40, y + PH - 22, "dashed line = perfect linear scaling.  The one-core run starts with cold caches, so 2 cores looks better than ×2.",
       C["ink"], size=12))
y += PH + G

# ---------- frame budget + boot (two columns) ----------
PH2 = 300
# frame budget
px = M; k = "ctl"; col = C[k]
P(frame(px, y, PW, PH2, col))
panel_head(px, y, PW, k, "FPS", "Desktop frame budget (16.7 ms at 60 Hz)", 1)
bx, bw_tot, byy = px + 30, PW - 60, y + 92
work = sum(v for _, v, _ in FRAME)
scale = bw_tot / (work + IDLE)
x = bx
for name, v, kk in FRAME:
    hbar(x, byy, v * scale, 34, C[kk], 45, 4)
    x += v * scale
P(f'<rect x="{x:.1f}" y="{byy}" width="{IDLE*scale:.1f}" height="34" fill="none" stroke="{C["ink"]}" stroke-width="1" stroke-dasharray="4 4"/>')
P(text(x + IDLE * scale / 2, byy + 22, f"waiting for the next refresh  {IDLE:.1f} ms", C["ink"], size=13, anchor="middle"))
ly = byy + 62
for i, (name, v, kk) in enumerate(FRAME):
    cxx = bx + (i % 2) * (bw_tot / 2)
    cyy = ly + (i // 2) * 26
    hbar(cxx, cyy - 11, 14, 14, C[kk], 45, 3)
    P(text(cxx + 22, cyy + 1, f"{name}  {v:.1f} ms", C[kk], size=13.5))
ly += 3 * 26 + 10
P(text(bx, ly, "2.7 ms of work a frame (profiler total) → about 366 fps if uncapped", col, size=14, weight=600))
P(text(bx, ly + 22, "300 frames profiled: 189 under 16.7 ms, 111 under 33 ms, none slower", C["ink"], size=12.5))
P(text(bx, ly + 42, "332 builtin calls a frame; the wallpaper blit is the costliest (0.7 ms)", C["ink"], size=12.5))

# boot timeline
px = M + PW + G; k = "asm"; col = C[k]
P(frame(px, y, PW, PH2, col))
panel_head(px, y, PW, k, "BOOT", "Power-on to a signed-in desktop", 0)
tx0, tx1, ty = px + 40, px + PW - 40, y + 120
T = 40.0
P(f'<path d="M{tx0} {ty}H{tx1}" stroke="{col}" stroke-width="2"/>')
for s in range(0, 41, 10):
    xx = tx0 + (tx1 - tx0) * s / T
    P(f'<path d="M{xx:.1f} {ty-6}V{ty+6}" stroke="{C["ink"]}" stroke-width="1"/>')
    P(text(xx, ty + 24, f"{s} s", C["ink"], size=12, anchor="middle"))
prev = 0.0
for i, (t, label, kk) in enumerate(BOOT):
    x0 = tx0 + (tx1 - tx0) * prev / T
    x1 = tx0 + (tx1 - tx0) * t / T
    hbar(x0, ty - 34, x1 - x0, 22, C[kk], 45 if i % 2 == 0 else -45, 5)
    P(node(x1, ty, 7, kk, C[kk])[0])
    prev = t
ly = ty + 56
for t, label, kk in BOOT:
    P(text(px + 40, ly, f"{t:5.1f} s", C[kk], size=14, weight=600))
    P(text(px + 110, ly, label, C[kk], size=14))
    ly += 26
P(text(px + 40, ly + 8, "includes ~5 s of scripted answers (language, SSH) and a 146 MB kernel", C["ink"], size=12))
y += PH2 + G

# ---------- memory + I/O ----------
PH3 = 250
px = M; k = "bind"; col = C[k]
P(frame(px, y, PW, PH3, col))
panel_head(px, y, PW, k, "MEM", "Memory and the Ling garbage collector", 1)
rows = [("199 MiB", "in use with the desktop up (of 2,863 managed)"),
        ("5,120 MiB", "high pool free for models and big assets"),
        ("392 k", "live Ling objects on the desktop"),
        ("16 MiB", "freed per collection, ~630 k objects"),
        ("7–11 ms", "per collection, stop-the-world")]
ly = y + 96
for a, b in rows:
    P(f'<path d="M{px+26} {ly-5}h10" stroke="{col}" stroke-width="2"/>')
    P(text(px + 46, ly, a, col, size=15, weight=600))
    P(text(px + 150, ly, b, col, size=14))
    ly += 30

px = M + PW + G; k = "call"; col = C[k]
P(frame(px, y, PW, PH3, col))
panel_head(px, y, PW, k, "NET", "SSH, SFTP and hashing (8 MiB file)", 0)
io = [("download", 8 / (13.08 - LOGIN), "MiB/s", "SFTP from LingOS"),
      ("sha256", 8 / (7.55 - LOGIN), "MiB/s", "read from lingfs + hash, in the kernel"),
      ("upload", 8 / (88.96 - LOGIN) * 1024, "KiB/s", "SFTP to LingOS: the weak spot")]
ly = y + 96
for name, v, unit, note in io:
    P(f'<path d="M{px+26} {ly-5}h10" stroke="{col}" stroke-width="2"/>')
    P(text(px + 46, ly, f"{name}", col, size=15, weight=600))
    P(text(px + 140, ly, f"{v:.1f} {unit}", col, size=15))
    P(text(px + 250, ly, note, col, size=13.5))
    ly += 30
P(text(px + 46, ly, f"{LOGIN:.1f} s", col, size=15, weight=600))
P(text(px + 140, ly, "per SSH login (key exchange + password hash)", col, size=13.5))
ly += 30
P(text(px + 46, ly, "checksums matched both ways; login time is taken out of the rates", C["ink"], size=12))
y += PH3 + G

# footer
y += 6
P(text(M, y + 4, "Ling design system  ·  measured with live/tests/bench-os.sh  ·  a VM, not bare metal", C["ink"], size=12, ls="0.5"))
P(text(W - M, y + 4, "rev 2026.11", C["ink"], size=12, anchor="end", ls="0.5"))
H = y + 24

daemon = b64(f"{ROOT}/font/square.otf")
chesilin = b64(f"{ROOT}/font/circle.ttf")
svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" role="img" aria-labelledby="t d">
<title id="t">LingOS benchmarks</title>
<desc id="d">LingOS x86-64 benchmark results in QEMU with KVM: 60 fps desktop with 2.7 ms of work per frame, 7.1x 3-D speed-up on 8 cores, 39 s to a signed-in desktop, 8 ms garbage-collector pauses, and SFTP/hash throughput.</desc>
<style>
@font-face {{ font-family: Daemon; src: url(data:font/otf;base64,{daemon}) format("opentype"); }}
@font-face {{ font-family: Chesilin; src: url(data:font/ttf;base64,{chesilin}) format("truetype"); }}
</style>
<defs>{"".join(defs)}</defs>
<rect width="{W}" height="{H}" fill="{C["paper"]}"/>
{"".join(parts)}
</svg>
'''
with open(OUT, "w", encoding="utf-8") as f:
    f.write(svg)
print("wrote", OUT, W, H, len(svg))
