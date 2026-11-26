#!/usr/bin/env python3
"""QMP pointer / keys for trash-test.sh (a usb-tablet: absolute positions in screen pixels).
  trash-qmp.py SOCK W H at X Y              move the pointer to pixel (X, Y)
  trash-qmp.py SOCK W H click X Y [right]   move there and click
  trash-qmp.py SOCK W H drag X0 Y0 X1 Y1 [ctrl|shift] [hold]
                                            press at (X0, Y0), glide to (X1, Y1) (holding a key),
                                            release (or stay pressed with `hold`)
  trash-qmp.py SOCK W H release [ctrl|shift]
  trash-qmp.py SOCK W H mod ctrl|shift CLICK X Y   a click with a key held
"""
import json, os, socket, sys, time


def conn(path):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(path)
    f = s.makefile("rw")
    f.readline()
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n")
    f.flush()
    f.readline()
    return s, f


def send(f, ev):
    f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": ev}}) + "\n")
    f.flush()
    f.readline()


W = H = 1


def at(f, x, y):
    send(f, [{"type": "abs", "data": {"axis": "x", "value": int(x * 32767 / (W - 1))}},
             {"type": "abs", "data": {"axis": "y", "value": int(y * 32767 / (H - 1))}}])


def btn(f, down, b="left"):
    send(f, [{"type": "btn", "data": {"down": down, "button": b}}])


def key(f, k, down):
    send(f, [{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": k}}}])


def main():
    global W, H
    path, W, H, cmd = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    a = sys.argv[5:]
    s, f = conn(path)
    if cmd == "at":
        at(f, int(a[0]), int(a[1]))
    elif cmd == "click":
        at(f, int(a[0]), int(a[1]))
        time.sleep(0.25)
        b = a[2] if len(a) > 2 else "left"
        btn(f, True, b)
        time.sleep(0.25)
        btn(f, False, b)
    elif cmd == "mod":
        k = a[0]
        at(f, int(a[1]), int(a[2]))
        time.sleep(0.25)
        key(f, k, True)
        time.sleep(0.25)
        btn(f, True)
        time.sleep(0.25)
        btn(f, False)
        time.sleep(0.2)
        key(f, k, False)
    elif cmd == "drag":
        x0, y0, x1, y1 = map(int, a[:4])
        extra = a[4:]
        mod = next((m for m in extra if m in ("ctrl", "shift")), None)
        at(f, x0, y0)
        time.sleep(0.3)
        btn(f, True)
        time.sleep(0.3)
        if mod:
            key(f, mod, True)
        steps = 14
        for i in range(1, steps + 1):
            at(f, x0 + (x1 - x0) * i // steps, y0 + (y1 - y0) * i // steps)
            time.sleep(0.09)
        time.sleep(0.5)
        if "hold" not in extra:
            btn(f, False)
            time.sleep(0.2)
            if mod:
                key(f, mod, False)
    elif cmd == "combo":
        # hold a modifier across a few frames around a key tap (sendkey's combo is too quick
        # for a desktop that samples the modifier once a frame)
        key(f, a[0], True)
        time.sleep(0.3)
        key(f, a[1], True)
        time.sleep(0.15)
        key(f, a[1], False)
        time.sleep(0.3)
        key(f, a[0], False)
    elif cmd == "release":
        btn(f, False)
        time.sleep(0.2)
        if a:
            key(f, a[0], False)
    s.close()


if __name__ == "__main__":
    main()
