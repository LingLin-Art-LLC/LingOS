#!/usr/bin/env python3
"""LingStationX Windows <-> LingOS parity checklist.

Every `daw_*` builtin the LingStationX app calls (its .ling sources), whether the Windows engine
(ling-daw api.rs + api/*.rs) answers it, and how the LingOS kernel engine (ling-kernel lingdaw.rs,
lingdaw/*.rs and the other kernel dispatchers) answers it:

  impl     a real implementation
  stub     answered with a constant (empty list / 0 / "" / unit): the feature is absent on LingOS
  MISSING  not answered at all (the kernel logs "builtin not implemented" and returns unit)

Grouped by feature area, daily-use areas first. Run from anywhere:
  python live/tests/lsx-parity.py [--app DIR] [--ling DIR] [--out FILE.md] [--serial serial.log]
--serial also lists the builtins a real session hit that LingOS lacked.
"""
import argparse
import collections
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROGS = os.path.abspath(os.path.join(HERE, "..", "..", ".."))

AREAS = [
    ("transport + project", r"^daw_(play|pause|stop|seek|position|playing|bpm|set_bpm|bpm_at|tempo_|loop_|set_loop|end_beat|secs_at|new|project_|set_project|status|dirty|set_dirty|rev|new_path_reset|meta_)"),
    ("undo / redo", r"^daw_(undo|redo|can_undo|can_redo)"),
    ("tracks + mixer", r"^daw_(track_|master_|limiter_|palette|route_|duck_)"),
    ("clips (arranger)", r"^daw_(clip_|clipboard_)"),
    ("notes (piano roll)", r"^daw_(note_|notes_|roll_|nx_)"),
    ("tracker", r"^daw_trk_"),
    ("score (sheet)", r"^daw_sheet_"),
    ("effects", r"^daw_(fx_|rig_|script_fx|inst_preset_fx|inst_preset_has_fx)"),
    ("instruments + presets", r"^daw_(inst_|sf_|gm_sf2|smp_|wt_|slc_|script_inst|live)"),
    ("record + audio devices", r"^daw_(audio_|rec_|device|devices|set_device|sample_rate|midi_|test_tone)"),
    ("render / export", r"^daw_(render_|trk_export|trk_pdf|kar_)"),
    ("automation", r"^daw_(auto_|perf_auto)"),
    ("performance (launcher)", r"^daw_perf_"),
]


def area_of(name):
    for a, rx in AREAS:
        if re.search(rx, name):
            return a
    return "AI / analysis / other tools"


def app_builtins(app_dir):
    uses = collections.Counter()
    files = collections.defaultdict(set)
    own = set()
    for root, _, fs in os.walk(app_dir):
        for f in fs:
            if not f.endswith(".ling"):
                continue
            t = open(os.path.join(root, f), encoding="utf-8", errors="replace").read()
            # helpers the app defines itself (fn daw_new_path_reset() ...) are not engine builtins
            own.update(re.findall(r"\bfn\s+(daw_[a-z0-9_]+)\s*\(", t))
            for m in re.finditer(r"\b(daw_[a-z0-9_]+)\s*\(", t):
                uses[m.group(1)] += 1
                files[m.group(1)].add(f)
    for n in own:
        uses.pop(n, None)
    return uses, files


def desktop_builtins(ling_dir):
    names = set()
    src = os.path.join(ling_dir, "crates", "ling-daw", "src")
    for root, _, fs in os.walk(src):
        for f in fs:
            if f.endswith(".rs"):
                t = open(os.path.join(root, f), encoding="utf-8", errors="replace").read()
                names.update(re.findall(r'"(daw_[a-z0-9_]+)"\s*(?:\||=>)', t))
                names.update(re.findall(r'\|\s*"(daw_[a-z0-9_]+)"', t))
    return names


STUB_RX = re.compile(r"^\s*(UNIT|num\(\s*-?[0-9.]+\s*\)|list_from\(\s*Vec::new\(\)\s*\)|mk_str\(\s*\"\"\s*\)|boolean\(\s*false\s*\))\s*,?\s*$")


def kernel_builtins(ling_dir):
    """name -> 'impl' | 'stub' from every b"daw_..." match arm in the kernel."""
    out = {}
    src = os.path.join(ling_dir, "crates", "ling-kernel", "src")
    for root, _, fs in os.walk(src):
        for f in fs:
            if not f.endswith(".rs"):
                continue
            t = open(os.path.join(root, f), encoding="utf-8", errors="replace").read()
            for m in re.finditer(r'((?:b"daw_[a-z0-9_]+"\s*\|?\s*)+)=>(.*)', t):
                names = re.findall(r'b"(daw_[a-z0-9_]+)"', m.group(1))
                body = m.group(2).strip()
                kind = "stub" if STUB_RX.match(body) else "impl"
                for n in names:
                    if out.get(n) != "impl":
                        out[n] = kind
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", default=os.path.join(PROGS, "LingStationX", "ling"))
    ap.add_argument("--ling", default=os.path.join(PROGS, "ling"))
    ap.add_argument("--out", default="")
    ap.add_argument("--serial", default="")
    a = ap.parse_args()
    uses, files = app_builtins(a.app)
    desk = desktop_builtins(a.ling)
    kern = kernel_builtins(a.ling)
    rows = collections.defaultdict(list)
    for n, c in uses.items():
        k = kern.get(n, "MISSING")
        rows[area_of(n)].append((n, c, "yes" if n in desk else "no", k, ", ".join(sorted(files[n]))[:60]))
    order = [x[0] for x in AREAS] + ["AI / analysis / other tools"]
    lines = ["# LingStationX parity checklist (Windows ling-daw vs LingOS kernel)", ""]
    tot = collections.Counter()
    summary = []
    for area in order:
        rs = sorted(rows.get(area, []), key=lambda r: (-r[1], r[0]))
        if not rs:
            continue
        cnt = collections.Counter(r[3] for r in rs)
        tot.update(cnt)
        summary.append("| %s | %d | %d | %d | %d |" % (area, len(rs), cnt["impl"], cnt["stub"], cnt["MISSING"]))
        lines.append("## %s  (%d impl, %d stub, %d missing)" % (area, cnt["impl"], cnt["stub"], cnt["MISSING"]))
        lines.append("")
        lines.append("| builtin | app calls | Windows | LingOS | used in |")
        lines.append("|---|---|---|---|---|")
        for n, c, d, k, fl in rs:
            lines.append("| %s | %d | %s | %s | %s |" % (n, c, d, k, fl))
        lines.append("")
    head = ["| area | builtins | impl | stub | missing |", "|---|---|---|---|---|"] + summary
    head.append("| **all** | %d | %d | %d | %d |" % (sum(tot.values()), tot["impl"], tot["stub"], tot["MISSING"]))
    lines = lines[:2] + head + [""] + lines[2:]
    if a.serial and os.path.exists(a.serial):
        hit = collections.Counter(re.findall(r"builtin not implemented[^\n]*?(daw_[a-z0-9_]+)", open(a.serial, encoding="utf-8", errors="replace").read()))
        lines.append("## hit at run time but missing on LingOS")
        lines.append("")
        for n, c in hit.most_common():
            lines.append("- %s (%d)" % (n, c))
    text = "\n".join(lines) + "\n"
    if a.out:
        open(a.out, "w", encoding="utf-8").write(text)
    sys.stdout.write("\n".join(lines[:2] + head) + "\n")
    if a.out:
        print("\nfull checklist: " + a.out)


if __name__ == "__main__":
    main()
