#!/usr/bin/env python3
"""Type keys into the guest over QMP (input-send-event key down / up).
  qmp-keys.py SOCK key1 key2 ...   QEMU qcodes: a..z, 0..9, ret, tab, esc,
                                   down, up, left, right, meta_l, spc ...
A word like "live" is split into letters."""
import json, os, socket, sys, time
GAP = float(os.environ.get('KEY_GAP', '0.25'))
HOLD = float(os.environ.get('KEY_HOLD', '0.08'))

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
f = s.makefile("rw")
f.readline()
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()

def ev(code, down):
    f.write(json.dumps({"execute": "input-send-event", "arguments": {"events": [
        {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": code}}}]}}) + "\n")
    f.flush(); f.readline()

NAMED = {"ret", "tab", "esc", "down", "up", "left", "right", "meta_l", "spc", "backspace"}
for arg in sys.argv[2:]:
    for code in ([arg] if arg in NAMED else list(arg)):
        ev(code, True); time.sleep(HOLD); ev(code, False); time.sleep(GAP)
