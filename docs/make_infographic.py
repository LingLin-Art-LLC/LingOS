"""Generate docs/lingos-infographic.svg in the Ling design system's style.

Line work only: outlines + generated hatch, seven semantic hues on a black ground,
Daemon letters in tiles, Chesilin on rings. Body copy uses a plain readable face.
"""
import base64, math, sys
from xml.sax.saxutils import escape

ROOT = sys.argv[1]
OUT = sys.argv[2]

C = {  # screen theme
    "paper": "#000000", "ink": "#7b8797",
    "asm": "#eb6466", "lit": "#f99b38", "bind": "#dbb138", "ctl": "#59b371",
    "call": "#508fdf", "fn": "#7369d1", "mod": "#b169d5",
}
KEYS = ["asm", "lit", "bind", "ctl", "call", "fn", "mod"]
MEANS = {
    "asm": "hardware, boot", "lit": "media, sound, games", "bind": "storage, memory",
    "ctl": "scheduling, windows", "call": "network, messages", "fn": "language, AI, 3-D",
    "mod": "identity, trust",
}

def b64(path):
    with open(path, "rb") as f:
        return base64.b64encode(f.read()).decode()

W, M, G = 1200, 24, 16
PW = (W - 2 * M - G) // 2
BODY = "'Segoe UI', 'Inter', 'Helvetica Neue', Arial, sans-serif"
parts = []
defs = []
clip_id = [0]

def P(s):
    parts.append(s)

# ---------- geometry helpers ----------
def hatch_rect(x, y, w, h, angle, sp, col, inset=None):
    """Hatch lines at `angle` clipped analytically to a rectangle."""
    if inset is None:
        inset = sp / 2
    x0, y0, x1, y1 = x + inset, y + inset, x + w - inset, y + h - inset
    a = math.radians(angle)
    dx, dy = math.cos(a), -math.sin(a)          # line direction (svg y down)
    nx, ny = -dy, dx                            # normal
    corners = [(x0, y0), (x1, y0), (x0, y1), (x1, y1)]
    ds = [cx * nx + cy * ny for cx, cy in corners]
    out = []
    d = math.ceil(min(ds) / sp) * sp
    while d <= max(ds):
        # point on line: p = n*d + t*dir ; clip t to rect (Liang-Barsky)
        px, py = nx * d, ny * d
        t0, t1 = -1e9, 1e9
        ok = True
        for p0, dd, lo, hi in ((px, dx, x0, x1), (py, dy, y0, y1)):
            if abs(dd) < 1e-9:
                if p0 < lo or p0 > hi:
                    ok = False
            else:
                ta, tb = (lo - p0) / dd, (hi - p0) / dd
                t0, t1 = max(t0, min(ta, tb)), min(t1, max(ta, tb))
        if ok and t1 > t0:
            out.append(f"M{px+dx*t0:.1f} {py+dy*t0:.1f}L{px+dx*t1:.1f} {py+dy*t1:.1f}")
        d += sp
    return f'<path d="{"".join(out)}" stroke="{col}" stroke-width="1" fill="none"/>' if out else ""

def hatch_clip(clip_d, bbox, angles, sp, col):
    clip_id[0] += 1
    cid = f"c{clip_id[0]}"
    defs.append(f'<clipPath id="{cid}"><path d="{clip_d}"/></clipPath>')
    x, y, w, h = bbox
    lines = "".join(hatch_rect(x, y, w, h, a, sp, col, inset=0) for a in angles)
    return f'<g clip-path="url(#{cid})">{lines}</g>'

def frame(x, y, w, h, col):
    g = 8
    s = [f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="none" stroke="{col}" stroke-width="2"/>',
         f'<rect x="{x+g}" y="{y+g}" width="{w-2*g}" height="{h-2*g}" fill="none" stroke="{col}" stroke-width="1"/>']
    b = 24
    for cx, cy, sx, sy in ((x, y, 1, 1), (x + w, y, -1, 1), (x, y + h, 1, -1), (x + w, y + h, -1, -1)):
        ix, iy = cx + sx * 3, cy + sy * 3
        s.append(f'<path d="M{ix} {iy+sy*b}V{iy}H{ix+sx*b}" fill="none" stroke="{col}" stroke-width="2"/>')
    return "".join(s)

def tile(x, y, s, ch, col, face="daemon", hatch=False):
    out = [f'<rect x="{x}" y="{y}" width="{s}" height="{s}" fill="none" stroke="{col}" stroke-width="1"/>']
    ins, arm = s * 0.055, s * 0.21
    for cx, cy, sx, sy in ((x, y, 1, 1), (x + s, y, -1, 1), (x, y + s, 1, -1), (x + s, y + s, -1, -1)):
        ix, iy = cx + sx * ins, cy + sy * ins
        out.append(f'<path d="M{ix:.1f} {iy+sy*arm:.1f}V{iy:.1f}H{ix+sx*arm:.1f}" fill="none" stroke="{col}" stroke-width="1.4"/>')
    if ch == " ":
        out.append(f'<circle cx="{x+s/2}" cy="{y+s/2}" r="{s*0.05:.1f}" fill="none" stroke="{col}"/>')
    else:
        fam = "Daemon" if face == "daemon" else BODY
        out.append(f'<text x="{x+s/2}" y="{y+s/2}" font-family="{fam}" font-size="{s*0.6:.1f}" fill="{col}" '
                   f'text-anchor="middle" dominant-baseline="central">{escape(ch)}</text>')
    return "".join(out)

def word(x, y, s, text, col, face="daemon"):
    gap = s * 0.14
    return "".join(tile(x + i * (s + gap), y, s, ch, col, face) for i, ch in enumerate(text)), len(text) * (s + gap) - gap

def node(cx, cy, r, key, col):
    def poly(n, rot):
        pts = [(cx + r * math.cos(rot + 2 * math.pi * i / n), cy + r * math.sin(rot + 2 * math.pi * i / n)) for i in range(n)]
        return "M" + "L".join(f"{px:.1f} {py:.1f}" for px, py in pts) + "Z"
    if key == "asm":
        d = poly(8, math.pi / 8)
    elif key == "lit":
        a = r * 0.36
        d = (f"M{cx-a} {cy-r}H{cx+a}V{cy-a}H{cx+r}V{cy+a}H{cx+a}V{cy+r}H{cx-a}V{cy+a}H{cx-r}V{cy-a}H{cx-a}Z")
    elif key == "bind":
        return f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="none" stroke="{col}" stroke-width="2"/>', \
               f"M{cx-r} {cy}A{r} {r} 0 1 0 {cx+r} {cy}A{r} {r} 0 1 0 {cx-r} {cy}Z"
    elif key == "ctl":
        d = poly(3, -math.pi / 2)
    elif key == "call":
        d = poly(4, -math.pi / 2)
    elif key == "fn":
        d = poly(6, 0)
    elif key == "mod":
        d = f"M{cx-r*0.8} {cy-r*0.8}H{cx+r*0.8}V{cy+r*0.8}H{cx-r*0.8}Z"
    else:
        d = f"M{cx-r} {cy}H{cx+r}"
    return f'<path d="{d}" fill="none" stroke="{col}" stroke-width="2"/>', d

def node_hatched(cx, cy, r, key, col, angles=(45, -45)):
    outline, d = node(cx, cy, r, key, col)
    return hatch_clip(d, (cx - r, cy - r, 2 * r, 2 * r), angles, max(3, r * 0.22), col) + outline

def text(x, y, s, col, size=15, weight=400, anchor="start", family=BODY, ls=None):
    extra = f' letter-spacing="{ls}"' if ls else ""
    return (f'<text x="{x}" y="{y}" font-family="{family}" font-size="{size}" font-weight="{weight}" '
            f'fill="{col}" text-anchor="{anchor}"{extra}>{escape(s)}</text>')

# ---------- page ----------
y = M

# title plate
TH = 150
P(frame(M, y, W - 2 * M, TH, C["mod"]))
w_svg, wlen = word(M + 40, y + 36, 64, "LINGOS", C["mod"])
P(w_svg)
tx = M + 40 + wlen + 36
P(text(tx, y + 66, "LingOS", C["mod"], size=34, weight=600))
P(text(tx, y + 96, "A from-scratch operating system written in Ling, its own language.", C["mod"], size=17))
P(text(tx, y + 120, "x86_64 desktop  ·  Raspberry Pi 3 / 4 / 5  ·  one codebase", C["ink"], size=14))
P(text(W - M - 28, y + TH - 22, "rev 2026.11", C["ink"], size=12, anchor="end", ls="1"))
y += TH + G

# dial panel
DH = 560
P(frame(M, y, PW, DH, C["ink"]))
cx, cy = M + PW / 2, y + DH / 2 + 4
r_hub, r1, r2, r3 = 64, 74, 168, 206
n = 7
for i, k in enumerate(KEYS):
    a0 = -math.pi / 2 + 2 * math.pi * i / n + 0.012
    a1 = -math.pi / 2 + 2 * math.pi * (i + 1) / n - 0.012
    def pt(r, a): return cx + r * math.cos(a), cy + r * math.sin(a)
    p0, p1, p2, p3 = pt(r1, a0), pt(r2, a0), pt(r2, a1), pt(r1, a1)
    d = (f"M{p0[0]:.1f} {p0[1]:.1f}L{p1[0]:.1f} {p1[1]:.1f}A{r2} {r2} 0 0 1 {p2[0]:.1f} {p2[1]:.1f}"
         f"L{p3[0]:.1f} {p3[1]:.1f}A{r1} {r1} 0 0 0 {p0[0]:.1f} {p0[1]:.1f}Z")
    angles = (45, -45) if i % 2 == 0 else (30, -60)
    P(hatch_clip(d, (cx - r2, cy - r2, 2 * r2, 2 * r2), angles, 5.2, C[k]))
    P(f'<path d="{d}" fill="none" stroke="{C[k]}" stroke-width="1.6"/>')
    # ring band (Chesilin on the curve)
    q0, q1 = pt(r2 + 6, a0), pt(r3, a0)
    q2, q3 = pt(r3, a1), pt(r2 + 6, a1)
    band = (f"M{q0[0]:.1f} {q0[1]:.1f}L{q1[0]:.1f} {q1[1]:.1f}A{r3} {r3} 0 0 1 {q2[0]:.1f} {q2[1]:.1f}"
            f"L{q3[0]:.1f} {q3[1]:.1f}A{r2+6} {r2+6} 0 0 0 {q0[0]:.1f} {q0[1]:.1f}Z")
    P(f'<path d="{band}" fill="none" stroke="{C[k]}" stroke-width="1"/>')
    rm = (r2 + 6 + r3) / 2
    mid = (a0 + a1) / 2
    bottom = math.sin(mid) > 0.25
    s, e = (pt(rm, a1), pt(rm, a0)) if bottom else (pt(rm, a0), pt(rm, a1))
    sweep = 0 if bottom else 1
    pid = f"ring{i}"
    defs.append(f'<path id="{pid}" d="M{s[0]:.1f} {s[1]:.1f}A{rm} {rm} 0 0 {sweep} {e[0]:.1f} {e[1]:.1f}"/>')
    P(f'<text font-family="Chesilin" font-size="26" fill="{C[k]}" dominant-baseline="central">'
      f'<textPath href="#{pid}" startOffset="50%" text-anchor="middle">{k.upper()}</textPath></text>')
    # node shape outside the ring
    nx_, ny_ = pt(r3 + 30, mid)
    P(node(nx_, ny_, 13, k, C[k])[0])
# hub
P(f'<circle cx="{cx}" cy="{cy}" r="{r_hub}" fill="none" stroke="{C["mod"]}" stroke-width="2"/>')
P(f'<circle cx="{cx}" cy="{cy}" r="{r_hub-6}" fill="none" stroke="{C["mod"]}" stroke-width="1"/>')
P(f'<text x="{cx}" y="{cy}" font-family="\'Noto Sans SC\', \'Microsoft YaHei\', \'SimHei\', sans-serif" font-size="64" '
  f'fill="none" stroke="{C["mod"]}" stroke-width="1.4" text-anchor="middle" dominant-baseline="central">灵</text>')
P(text(M + 28, y + 44, "Seven parts round one root", C["ink"], size=14, weight=600))
P(text(M + PW - 28, y + DH - 24, "the kernel at the centre", C["ink"], size=12, anchor="end"))

# legend + numbers panel
lx = M + PW + G
P(frame(lx, y, PW, DH, C["ink"]))
P(text(lx + 28, y + 44, "Legend", C["ink"], size=14, weight=600))
ly = y + 66
for k in KEYS:
    P(node_hatched(lx + 46, ly + 16, 12, k, C[k]))
    sv, sl = word(lx + 76, ly + 4, 24, k.upper(), C[k])
    P(sv)
    P(text(lx + 76 + 4 * (24 * 1.14) + 10, ly + 21, MEANS[k], C[k], size=15))
    ly += 38

# numbers: tile + caption, each in the hue of its subject
stats = [("2", "CPU families, one source tree", "asm"),
         ("211", "fps on the desktop after the idle-yield fix", "ctl"),
         ("0", "network calls when the on-board LLM answers", "fn"),
         ("14", "instruments in the built-in DAW", "lit")]
sy = ly + 14
P(f'<path d="M{lx+28} {sy-4}H{lx+PW-28}" stroke="{C["ink"]}" stroke-width="1"/>')
sy += 14
for val, cap, k in stats:
    s = 30
    for j, ch in enumerate(val):
        P(tile(lx + 36 + j * (s + 4), sy, s, ch, C[k], face="body"))
    P(text(lx + 36 + 3 * (s + 4) + 10, sy + 20, cap, C[k], size=14))
    sy += s + 10
y += DH + G

# category panels
panels = [
    ("asm", "Hardware, from the boot sector up", [
        "One kernel8.img detects and adapts to Raspberry Pi 3, 4 and 5",
        "x86_64 boots by BIOS or UEFI on QEMU, VirtualBox and a real PC",
        "Own drivers for the Pi 5's RP1 chip, DWC3 USB and GIC-400",
        "SMP worker pool, AVX, NVMe storage, HDA and AC'97 audio"]),
    ("lit", "Media, music and games", [
        "LingStation DAW: 14 instruments, effects rack, MIDI and WAV",
        "Mix AI sets each channel's volume and pan by its role",
        "ROYGBIV ring boot screen, SVG wallpapers, pentatonic sounds",
        "FLY for FUN online game with particle lanterns and fireworks"]),
    ("bind", "Storage and memory", [
        "lingfs stores files Git-style, named by their BLAKE3 hash",
        "Double-buffered superblock with a commit log",
        "Ling values are garbage-collected inside the kernel",
        "FAT16/32 USB drives and SD cards mount when plugged in"]),
    ("ctl", "Scheduling and the desktop", [
        "Cooperative kernel tasks plus a preemptive ring-3 layer",
        "Alt+Tab parks a whole app on its own stack",
        "Windows drag with liquid-spring physics",
        "Per-app audio mixer and a 60 Hz frame cap"]),
    ("call", "Network and messages", [
        "Own e1000 driver, TCP/IP stack and HTTP client",
        "SSH server, and a peer-to-peer Messenger between machines",
        "lingfu package manager feeds both x86 and Pi menus",
        "SNTP clock after DHCP, static IPs kept on disk"]),
    ("fn", "Language, AI and 3-D", [
        "Kernel and apps are written in Ling, its own language",
        "ling run and ling eval compile Ling inside the running OS",
        "Qwen3 LLM on the CPU, offline: type ask <question>",
        "Offline Stable Diffusion 1.5 and a native 3-D renderer"]),
    ("mod", "Identity and trust", [
        "ML-KEM and ML-DSA post-quantum crypto in the kernel",
        "TOTP two-factor sign-in on every login path",
        "Encrypted chat history and a bundled Ling Wallet full node",
        "UI in Chinese, Korean, Thai and two invented scripts"]),
    ("ink", "Checked in a headless QEMU harness", [
        "Scripted keystrokes and screenshots test every change",
        "Audio is recorded to WAV and checked with a Goertzel filter",
        "Still in progress: Pi Wi-Fi, Ethernet and USB on hardware",
        "Packages are unsigned; ring-3 runs diagnostics only so far"]),
]
PH = 206
for i, (k, title, lines) in enumerate(panels):
    px = M + (i % 2) * (PW + G)
    py = y + (i // 2) * (PH + G)
    col = C[k]
    P(frame(px, py, PW, PH, col))
    # header band with cross hatch behind the key tiles
    hb_x, hb_y, hb_w, hb_h = px + 8, py + 8, 152, 48
    P(hatch_rect(hb_x, hb_y, hb_w, hb_h, 45 if i % 2 == 0 else 30, 7, col))
    P(f'<path d="M{hb_x+hb_w} {hb_y}V{hb_y+hb_h}H{px+PW-8}" fill="none" stroke="{col}" stroke-width="1"/>')
    if k == "ink":
        P(f'<rect x="{px+20}" y="{py+16}" width="32" height="32" fill="#000" stroke="{col}" stroke-width="1.4"/>')
        P(f'<path d="M{px+26} {py+32}H{px+46}M{px+36} {py+22}V{py+42}" stroke="{col}" stroke-width="1.4"/>')
        key_label = "QEMU"
    else:
        P(f'<rect x="{px+18}" y="{py+14}" width="36" height="36" fill="#000" stroke="none"/>')
        P(node_hatched(px + 36, py + 32, 13, k, col))
        key_label = k.upper()
    # key tiles on black squares so hatch stops short of them
    ts = 22
    for j, ch in enumerate(key_label):
        tx_ = px + 62 + j * (ts + 3)
        P(f'<rect x="{tx_-2}" y="{py+19}" width="{ts+4}" height="{ts+4}" fill="#000"/>')
        P(tile(tx_, py + 21, ts, ch, col))
    P(text(hb_x + hb_w + 16, py + 39, title, col, size=17, weight=600))
    ty = py + 90
    for line in lines:
        P(f'<path d="M{px+26} {ty-5}h10" stroke="{col}" stroke-width="2"/>')
        P(text(px + 46, ty, line, col, size=14.5))
        ty += 30
y += 4 * (PH + G) - G

# footer
y += 18
P(text(M, y + 4, "Ling design system  ·  screen theme  ·  line work only", C["ink"], size=12, ls="0.5"))
P(text(W - M, y + 4, "rev 2026.11", C["ink"], size=12, anchor="end", ls="0.5"))
H = y + 24

daemon = b64(f"{ROOT}/font/square.otf")
chesilin = b64(f"{ROOT}/font/circle.ttf")
svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" role="img" aria-labelledby="t d">
<title id="t">LingOS</title>
<desc id="d">What makes LingOS unique: a from-scratch OS written in Ling that runs on x86_64 and Raspberry Pi 3/4/5, grouped into seven areas: hardware, media, storage, scheduling, network, language and AI, identity and trust.</desc>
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
