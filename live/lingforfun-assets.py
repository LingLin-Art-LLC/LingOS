#!/usr/bin/env python3
"""Copy FLY for FUN's runtime assets to where LingOS reads them.

The game (../LingForFun/client) reads `assets/...` relative to its folder; on
LingOS a bundled app's relative reads resolve under
home/<user>/Programs/LingForFun/, which lives on the data volume (the Pi's SD
card data partition; on x86 the FAT second disk, media/disk1). Only what the
client loads at runtime is copied (~1 GB of the 11 GB assets tree), plus the
UI font the client names by a host path (../ling/assets/fonts/BlackHanSans).

  python live/lingforfun-assets.py L:\\              # the Pi card (LINGDATA)
  python live/lingforfun-assets.py build/lff-disk    # a staging dir (x86 disk image)
  python live/lingforfun-assets.py L:\\ --user ling --dry-run

Files already there with the same size are skipped, so re-running after the
game changes copies only what's new.
"""
import argparse
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAMS = os.path.abspath(os.path.join(HERE, "..", ".."))
CLIENT = os.path.join(PROGRAMS, "LingForFun", "client")
FONT = os.path.join(PROGRAMS, "ling", "assets", "fonts", "BlackHanSans-Regular.ttf")

# (source under client/, recursive?) -- what the client actually loads
TREES = [
    "assets/models/out",
    "assets/models/backgrounds",
    "assets/glb",
    "assets/tunnels",   # portal hallways + arch (tun_*.glb)
    "assets/garden",
    "assets/fonts",     # the UI fonts the client names (Galmuri, Fusion Pixel, Cinzel ...); without them no text draws
    "assets/sounds",
    "assets/world/madrigal/base",
]
MUSIC = [
    "BgmDu1Mystery.wav",
    "BgmTo1Flaris.wav",
    "Seraph.wav",
    "Duet of The Red Flutes[Mastered]_Master.wav",
    "Dorphin_Master.wav",   # the garden
]


# Music is converted, not copied: the kernel holds a track whole in one
# allocation (64 MiB at most) and the desktop masters are 44.1 kHz float or a
# 68 MB PCM -- 16-bit 24 kHz stereo keeps the longest under 40 MB.
MUSIC_TAG = "|music"
MUSIC_RATE = 24000


def convert_music(src, dst):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", src, "-ac", "2", "-ar", str(MUSIC_RATE),
                    "-c:a", "pcm_s16le", dst], check=True)


def plan(dest_app):
    out = []
    for t in TREES:
        src_root = os.path.join(CLIENT, t)
        if not os.path.isdir(src_root):
            print(f"  (missing in the client: {t})", file=sys.stderr)
            continue
        for d, _, files in os.walk(src_root):
            for f in files:
                s = os.path.join(d, f)
                rel = os.path.relpath(s, CLIENT)
                out.append((s, os.path.join(dest_app, rel)))
    for m in MUSIC:
        s = os.path.join(CLIENT, "assets", "music", m)
        if os.path.isfile(s):
            out.append((s, os.path.join(dest_app, "assets", "music", m) + MUSIC_TAG))
        else:
            print(f"  (missing music: {m})", file=sys.stderr)
    if os.path.isfile(FONT):
        out.append((FONT, os.path.join(dest_app, "assets", "fonts", os.path.basename(FONT))))
    return out


def covered(ref):
    """Is the client's "assets/..." literal inside what plan() copies?"""
    ref = ref.rstrip("*")
    if any(ref.startswith(t.rstrip("/") + "/") or ref == t for t in TREES):
        return True
    if ref.startswith("assets/music/"):
        return ref.rsplit("/", 1)[-1] in MUSIC or ref == "assets/music/"
    return False


def check():
    """Scan client/src for every "assets/..." string literal and list the ones that are neither
    copied nor present: a packaged game that loads them would silently get -1 handles (no text, no
    hallways, placeholder NPCs). Exit status 1 when something is uncovered."""
    import re
    refs = {}
    for d, _, files in os.walk(os.path.join(CLIENT, "src")):
        for f in files:
            if not f.endswith((".ling", ".灵")):
                continue
            text = open(os.path.join(d, f), encoding="utf-8", errors="ignore").read()
            # comment lines ("# ... assets/x ...") name files in prose, not loads
            text = "\n".join(l for l in text.split("\n") if not l.lstrip().startswith("#"))
            for m in re.finditer(r'"(assets/[^"]+)"', text):
                refs.setdefault(m.group(1), f)
    bad = [(r, f) for r, f in sorted(refs.items()) if not covered(r)]
    for r, f in bad:
        print(f"  NOT PACKED: {r}   (used in {f})")
    gone = [r for r in sorted(refs) if "*" not in r and covered(r) and r.rsplit("/", 1)[-1].find(".") > 0
            and not os.path.exists(os.path.join(CLIENT, r))]
    for r in gone:
        print(f"  MISSING IN CLIENT: {r}")
    print(f"{len(refs)} asset references, {len(bad)} not packed, {len(gone)} missing in the client")
    return 1 if bad or gone else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dest", nargs="?", help="the data volume root (L:\\) or a staging directory")
    ap.add_argument("--user", default="ling", help="the LingOS account (home/<user>); x86 Live is 'live'")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--check", action="store_true", help="only verify every asset the client names is packed")
    a = ap.parse_args()
    if a.check:
        sys.exit(check())
    if not a.dest:
        ap.error("dest is required unless --check")
    dest_app = os.path.join(a.dest, "home", a.user, "Programs", "LingForFun")
    items = plan(dest_app)
    total = sum(os.path.getsize(s) for s, _ in items)

    def done(s, d):
        if d.endswith(MUSIC_TAG):
            d = d[:-len(MUSIC_TAG)]
            return os.path.isfile(d) and os.path.getmtime(d) >= os.path.getmtime(s)
        return os.path.isfile(d) and os.path.getsize(d) == os.path.getsize(s)
    todo = [(s, d) for s, d in items if not done(s, d)]
    need = sum(os.path.getsize(s) for s, _ in todo)
    print(f"{len(items)} files, {total / 1e6:.0f} MB; {len(todo)} to copy ({need / 1e6:.0f} MB) -> {dest_app}")
    if a.dry_run:
        # where a stale card is behind: missing or changed files per folder
        by = {}
        for s, d in todo:
            k = os.path.relpath(os.path.dirname(d), dest_app).replace("\\", "/")
            by.setdefault(k, []).append(os.path.basename(d))
        for k in sorted(by):
            print(f"  {len(by[k]):5d} to copy in {k}   e.g. {', '.join(by[k][:3])}")
        return
    for i, (s, d) in enumerate(todo):
        if d.endswith(MUSIC_TAG):
            d = d[:-len(MUSIC_TAG)]
            os.makedirs(os.path.dirname(d), exist_ok=True)
            convert_music(s, d)
            print(f"  converted {os.path.basename(d)} ({os.path.getsize(d) / 1e6:.0f} MB)")
            continue
        os.makedirs(os.path.dirname(d), exist_ok=True)
        shutil.copyfile(s, d)
        if (i + 1) % 200 == 0:
            print(f"  {i + 1}/{len(todo)}")
    print("done")


if __name__ == "__main__":
    main()
