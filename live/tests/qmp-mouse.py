#!/usr/bin/env python3
"""Drive the guest's PS/2 mouse over QMP (input-send-event), which -- unlike
HMP mouse_move in this QEMU -- reaches the guest.
  qmp-mouse.py SOCK move DX DY      relative move (pixels-ish; split into steps)
  qmp-mouse.py SOCK click [left|right]
  qmp-mouse.py SOCK home            slam to the top-left corner (a known origin)
  qmp-mouse.py SOCK dclick          a quick double click (left)
  qmp-mouse.py SOCK down|up         press / release the left button (drags)
  qmp-mouse.py SOCK ctrlclick|shiftclick   a left click with Ctrl / Shift held
"""
import json
import socket
import sys
import time
import os
STEP = int(os.environ.get("QM_STEP", "40"))


def qmp(sock_path):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock_path)
    f = s.makefile("rw")
    f.readline()  # greeting
    f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n")
    f.flush()
    f.readline()
    return s, f


def send(f, events):
    f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": events}}) + "\n")
    f.flush()
    return f.readline()


def rel(f, dx, dy):
    # PS/2 packets carry at most +-255 per axis: move in steps
    while dx or dy:
        sx = max(-STEP, min(STEP, dx))
        sy = max(-STEP, min(STEP, dy))
        send(f, [{"type": "rel", "data": {"axis": "x", "value": sx}}, {"type": "rel", "data": {"axis": "y", "value": sy}}])
        dx -= sx
        dy -= sy
        time.sleep(float(os.environ.get("QM_DELAY", "0.07")))


def main():
    path, cmd = sys.argv[1], sys.argv[2]
    s, f = qmp(path)
    if cmd == "move":
        rel(f, int(sys.argv[3]), int(sys.argv[4]))
    elif cmd == "home":
        rel(f, -4000, -4000)
    elif cmd == "dclick":
        for _ in range(2):
            send(f, [{"type": "btn", "data": {"down": True, "button": "left"}}])
            time.sleep(0.12)
            send(f, [{"type": "btn", "data": {"down": False, "button": "left"}}])
            time.sleep(0.12)
    elif cmd in ("down", "up"):
        send(f, [{"type": "btn", "data": {"down": cmd == "down", "button": "left"}}])
    elif cmd in ("ctrlclick", "shiftclick"):
        mod = "ctrl" if cmd == "ctrlclick" else "shift"
        key = {"type": "qcode", "data": mod}
        send(f, [{"type": "key", "data": {"down": True, "key": key}}])
        time.sleep(0.15)
        send(f, [{"type": "btn", "data": {"down": True, "button": "left"}}])
        time.sleep(0.15)
        send(f, [{"type": "btn", "data": {"down": False, "button": "left"}}])
        time.sleep(0.15)
        send(f, [{"type": "key", "data": {"down": False, "key": key}}])
    elif cmd == "click":
        btn = sys.argv[3] if len(sys.argv) > 3 else "left"
        print(send(f, [{"type": "btn", "data": {"down": True, "button": btn}}]).strip())
        time.sleep(0.5)
        send(f, [{"type": "btn", "data": {"down": False, "button": btn}}])
    s.close()


if __name__ == "__main__":
    main()
