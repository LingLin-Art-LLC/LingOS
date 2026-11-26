# Interaction tests (QEMU monitor-driven)

Scripted end-to-end tests that drive headless QEMU through its monitor —
`sendkey` / `mouse_move` / `mouse_button` / `screendump` — plus AC'97 WAV
capture and `filter-dump` packet captures, so GUI, audio, and network
behavior get *evidence*, not just boot markers. Born in the 2026-08-25/26
desktop/audio/network session, where this harness caught bugs the serial
boot test and VirtualBox both hid (8042 aux-IRQ config, edge-trigger IRQ
starvation, an unstable spring integrator, missing PCI bus mastering).

Run under WSL Arch (qemu, ffmpeg, python3) after building `dist/`:

| script | proves |
|---|---|
| `shot-settings.sh` | dock click opens Settings; Right-arrow live-switches the UI theme |
| `shot-drag.sh` | titlebar grab/drag/release lands a window exactly at the drop point |
| `shot-files.sh` | Files window lists real lingfs, descends into `dev/` |
| `shot-wall-tray.sh` | ROYGBIV wallpaper switch; tray volume popover adjusts a per-app stream |
| `shot-audio.sh` | boot jingle's pentatonic notes present in the recorded WAV (Goertzel) |
| `shot-installed-boot.sh` | raw-disk boot -> VBE mode -> greeter -> real login -> desktop |
| `shot-lingfu.sh` | catalog sync + package download/install over real TCP/HTTP (`repo/` served by python) |
| `shot-horizon.sh` | horizon DOM/CSS/canvas layout; `fetch_raw` follows a 302 for the page *and* its `<img>`, PNG decodes and blits |
| `ssh-x86.sh` | the SSH server against a stock OpenSSH client: first-boot prompt, start-at-boot across a reboot with the same host key, password + sftp, and the Settings > Network switch closing/opening port 22 (needs a disk > 161 MiB, see the script header) |

Conventions and gotchas (learned the hard way):
- HMP `mouse_move` uses screen convention (positive dy = down).
- QEMU's wav audiodev defaults to 44.1 kHz (pass `out.frequency=48000`)
  and leaves RIFF sizes zero unless closed cleanly — patch before parsing.
- TSC calibration under TCG runs tens of times fast: kernel-time timeouts
  and uptime displays are not wall time in these runs.
- A disk that has been installed to boots before the CD: pass `-boot d`
  when the CD is the intended boot device.
- Outputs land in `out/` beside the scripts.

## LingStationX parity (effects, editing, undo)

- `lsx-boot.sh` boots the x86 desktop (dist-lsx kernel, port 2280, /tmp/lsxtest, FAT data disk = media/disk1) and keeps it running; `lsx-ctl.sh` drives it (keys, QMP mouse, screendumps, SSH).
- `lsx-fx-test.sh`: effects on LingOS -- insert / delete / bypass / dry-wet / knobs / order / presets / master chain / save + reopen / undo, each proven in the project state and in offline renders (`daw render`, measured by `lsx-wav.py`).
- `lsx-edit-test.sh`: clips (add, move, resize, split, duplicate, trim, to another track, copy/paste, delete), piano-roll notes, tracker, score, undo/redo; renders checked for the written pitches (Goertzel); part B drives the app itself (F7 roll Ctrl+A/Up/Q/Ctrl+B/Delete/Ctrl+Z/Y, arranger, tracker typing, mixer + Add FX picker / Byp / x).
- `lsx-parity.py`: checklist of every daw_* builtin the app calls vs Windows (ling-daw) vs LingOS (impl / stub / missing), by feature area.
- Host side: `cargo test -p ling-fxcore` renders all 34 effects in the kernel's no_std copy and in ling-daw on the same input: they must agree.
- The engine is driven with `daw call <daw_builtin> args` (words: `~` = space, lists `[1,2]`) and `daw state` over SSH.
