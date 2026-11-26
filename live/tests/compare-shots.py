"""Visual parity: the Windows ("leader") screenshot of an app vs the LingOS one.

    python live/tests/compare-shots.py <windows.png> <lingos.png> <out-prefix> [--min 0.80]
                                       [--crop-top N]   (LingOS: drop an N-px app title bar)

Both images are scaled to 960x540 and compared three ways:
  ssim     structural similarity (layout, edges, text placement), 0..1
  colour   1 - mean absolute RGB difference (palette, fills), 0..1
  cells    the 12x8 grid cells whose SSIM is below 0.6: WHERE they differ
Writes <out-prefix>-side.png (Windows | LingOS | difference heat map) and
<out-prefix>.json; exits 1 when ssim is below --min.
"""
import json
import sys

import numpy as np
from PIL import Image

W, H = 960, 540
GX, GY = 12, 8


def load(p, crop_top=0):
    im = Image.open(p).convert("RGB")
    if crop_top:
        im = im.crop((0, crop_top, im.width, im.height))
    return np.asarray(im.resize((W, H), Image.LANCZOS), dtype=np.float64)


def fit(im, w=1920, h=1080):
    """The top-left w x h of `im` (padded black): the LingOS screen's area."""
    c = Image.new("RGB", (w, h))
    c.paste(im.crop((0, 0, min(w, im.width), min(h, im.height))), (0, 0))
    return c


def ssim_map(a, b):
    """SSIM on luma over 8x8 blocks (no Gaussian: plenty for UI screenshots)."""
    def luma(x):
        return x[..., 0] * 0.299 + x[..., 1] * 0.587 + x[..., 2] * 0.114

    a, b = luma(a), luma(b)
    k = 8
    hh, ww = (H // k) * k, (W // k) * k
    a = a[:hh, :ww].reshape(hh // k, k, ww // k, k).transpose(0, 2, 1, 3).reshape(hh // k, ww // k, k * k)
    b = b[:hh, :ww].reshape(hh // k, k, ww // k, k).transpose(0, 2, 1, 3).reshape(hh // k, ww // k, k * k)
    ma, mb = a.mean(-1), b.mean(-1)
    va, vb = a.var(-1), b.var(-1)
    cov = ((a - ma[..., None]) * (b - mb[..., None])).mean(-1)
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    return ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma**2 + mb**2 + c1) * (va + vb + c2))


def main():
    args = sys.argv[1:]
    if len(args) < 3:
        print(__doc__)
        sys.exit(2)
    win, los, prefix = args[:3]
    mn = float(args[args.index("--min") + 1]) if "--min" in args else 0.80
    crop = int(args[args.index("--crop-top") + 1]) if "--crop-top" in args else 0
    b = load(los, crop)
    # The two can run at different UI zooms (LingStationX keeps a per-user
    # 90..150% zoom; the Windows window may be shorter than the screen). Find
    # the zoom of the Windows shot that lines up best with LingOS (anchored top
    # left, where both lay out from) and compare at that zoom.
    src = Image.open(win).convert("RGB")
    best = None
    for z in [round(0.80 + i * 0.01, 2) for i in range(41)]:
        # the Windows shot drawn at 1/z: a 110% Windows UI shrinks back to 100%
        scaled = src if z == 1.0 else src.resize((round(src.width / z), round(src.height / z)), Image.LANCZOS)
        a_try = np.asarray(fit(scaled).resize((W, H), Image.LANCZOS), dtype=np.float64)
        v = float(ssim_map(a_try, b).mean())
        if best is None or v > best[0]:
            best = (v, z, a_try)
    _, zoom, a = best
    sm = ssim_map(a, b)
    ssim = float(sm.mean())
    colour = float(1.0 - np.abs(a - b).mean() / 255.0)
    # per grid cell
    cy, cx = sm.shape[0] / GY, sm.shape[1] / GX
    bad = []
    for gy in range(GY):
        for gx in range(GX):
            v = float(sm[int(gy * cy):int((gy + 1) * cy), int(gx * cx):int((gx + 1) * cx)].mean())
            if v < 0.6:
                bad.append({"cell": [gx, gy], "x": int(gx * W / GX * 2), "y": int(gy * H / GY * 2), "ssim": round(v, 3)})
    # side-by-side + heat map (red = different)
    diff = np.abs(a - b).mean(-1)
    heat = np.zeros((H, W, 3))
    heat[..., 0] = np.clip(diff * 3, 0, 255)
    heat[..., 1] = (a.mean(-1) * 0.25)
    heat[..., 2] = (a.mean(-1) * 0.25)
    side = np.concatenate([a, b, heat], axis=1).astype(np.uint8)
    Image.fromarray(side).save(prefix + "-side.png")
    res = {"windows": win, "lingos": los, "windows_zoom_vs_lingos": zoom, "ssim": round(ssim, 4), "colour": round(colour, 4), "pass": ssim >= mn,
           "min": mn, "cells_below_0.6": bad}
    with open(prefix + ".json", "w") as f:
        json.dump(res, f, indent=1)
    print(f"{'PASS' if res['pass'] else 'FAIL'} ssim {ssim:.3f} colour {colour:.3f} windows zoom x{zoom:.2f} "
          f"differing cells {len(bad)}/{GX * GY} -> {prefix}-side.png")
    sys.exit(0 if res["pass"] else 1)


if __name__ == "__main__":
    main()
