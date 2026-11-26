"""Capture the Windows ("leader") build of a Ling app for the visual parity test.

    python live/tests/win-capture.py <app> <out.png> [--size 1920x1080] [--wait 25] [--keep]

<app> is one of the APPS keys below. The app is launched the way its own run.bat
does, its window is found by title, resized so its CLIENT area is the LingOS
screen size, and captured with PrintWindow (works even if other windows
overlap it). The app is closed afterwards unless --keep.
"""
import ctypes
import ctypes.wintypes as wt
import os
import subprocess
import sys
import time

from PIL import Image

PROGRAMS = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
LING = os.path.join(PROGRAMS, "ling", "target", "release", "ling.exe")
APPS = {
    # name: (folder, command run in that folder, window-title substring). The
    # commands are what each app's run.bat ends up running (run.bat itself
    # first probes several ling builds, which can take minutes).
    "lingstation": ("LingStationX", [os.path.join(PROGRAMS, "LingStationX", "bin", "ling-lsx.exe"), "run", "--interp", "ling\main.ling",
                                     # the same project LingOS opens on first run, at the LingOS screen size
                                     "--open", os.path.join(PROGRAMS, "LingStationX", "assets", "templates", "Anthem of Ling Country", "project.json"),
                                     "--size", "1920x1080"], "LingStation"),
    "lingmodeler": ("LingModeler", [LING, "run", "--interp", "ling\main.ling"], "LingModeler"),
    "lingdev": ("LingDev", [LING, "run", "--interp", "ling\main.ling"], "LingDev"),
}

user32 = ctypes.WinDLL("user32", use_last_error=True)
gdi32 = ctypes.WinDLL("gdi32")
user32.SetProcessDPIAware()


def windows():
    out = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(h, _):
        if user32.IsWindowVisible(h):
            n = user32.GetWindowTextLengthW(h)
            if n:
                b = ctypes.create_unicode_buffer(n + 1)
                user32.GetWindowTextW(h, b, n + 1)
                out.append((h, b.value))
        return True

    user32.EnumWindows(cb, 0)
    return out


def find(title, before):
    for h, t in windows():
        if title.lower() in t.lower() and h not in before and "cmd.exe" not in t.lower():
            return h
    return None


def client_size(h):
    r = wt.RECT()
    user32.GetClientRect(h, ctypes.byref(r))
    return r.right - r.left, r.bottom - r.top


def fit_client(h, w, hh):
    wr = wt.RECT()
    user32.GetWindowRect(h, ctypes.byref(wr))
    cw, ch = client_size(h)
    bw = (wr.right - wr.left) - cw
    bh = (wr.bottom - wr.top) - ch
    SWP_NOZORDER, SWP_NOACTIVATE = 0x4, 0x10
    user32.ShowWindow(h, 9)  # SW_RESTORE (a maximized window ignores SetWindowPos)
    user32.SetWindowPos(h, 0, 0, 0, w + bw, hh + bh, SWP_NOZORDER | SWP_NOACTIVATE)


def grab(h):
    w, hh = client_size(h)
    hdc = user32.GetDC(h)
    mdc = gdi32.CreateCompatibleDC(hdc)
    bmp = gdi32.CreateCompatibleBitmap(hdc, w, hh)
    gdi32.SelectObject(mdc, bmp)
    PW_CLIENTONLY, PW_RENDERFULLCONTENT = 1, 2
    user32.PrintWindow(h, mdc, PW_CLIENTONLY | PW_RENDERFULLCONTENT)

    class BMI(ctypes.Structure):
        _fields_ = [("biSize", wt.DWORD), ("biWidth", ctypes.c_long), ("biHeight", ctypes.c_long), ("biPlanes", wt.WORD),
                    ("biBitCount", wt.WORD), ("biCompression", wt.DWORD), ("biSizeImage", wt.DWORD), ("x", ctypes.c_long),
                    ("y", ctypes.c_long), ("c1", wt.DWORD), ("c2", wt.DWORD)]

    bmi = BMI(ctypes.sizeof(BMI), w, -hh, 1, 32, 0, 0, 0, 0, 0, 0)
    buf = ctypes.create_string_buffer(w * hh * 4)
    gdi32.GetDIBits(mdc, bmp, 0, hh, buf, ctypes.byref(bmi), 0)
    gdi32.DeleteObject(bmp)
    gdi32.DeleteDC(mdc)
    user32.ReleaseDC(h, hdc)
    return Image.frombuffer("RGB", (w, hh), buf, "raw", "BGRX", 0, 1)


def main():
    args = sys.argv[1:]
    if len(args) < 2 or args[0] not in APPS:
        print(__doc__)
        sys.exit(2)
    name, out = args[0], args[1]
    size = (1920, 1080)
    wait = 25.0
    keep = "--keep" in args
    if "--size" in args:
        a, b = args[args.index("--size") + 1].split("x")
        size = (int(a), int(b))
    if "--wait" in args:
        wait = float(args[args.index("--wait") + 1])
    folder, launcher, title = APPS[name]
    root = os.path.join(PROGRAMS, folder)
    before = {h for h, _ in windows()}
    h = find(title, set())  # already open: use it, don't start a second copy
    proc = None
    if h is None:
        log = open(os.path.join(os.environ.get("TEMP", "."), f"wincap-{name}.log"), "w")
        proc = subprocess.Popen(launcher, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        t0 = time.time()
        while h is None and time.time() - t0 < 120:
            time.sleep(1)
            h = find(title, before)
        if h is None:
            print(f"{name}: no window titled *{title}* after 120 s")
            sys.exit(1)
    fit_client(h, *size)
    time.sleep(wait)  # first frames, fonts, the starter project
    img = grab(h)
    img.save(out)
    print(f"{name}: captured {img.size[0]}x{img.size[1]} client area -> {out}")
    if proc is not None and not keep:
        WM_CLOSE = 0x10
        user32.PostMessageW(h, WM_CLOSE, 0, 0)
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    main()
