# LingOS

A production-grade, from-scratch operating system kernel and userspace written in [Ling](../ling-lang), booting on x86_64 (BIOS/GRUB, QEMU, VirtualBox) and Raspberry Pi (aarch64, QEMU `raspi3b` and real hardware).

## Architecture & Subsystems

This section describes what's actually built and verified — see [`packages/README.md`](packages/README.md)
for the honest roadmap of what's planned but not there yet (real process isolation, package
signing, and more all belong there, not here, until they're real).

- **Real interrupts, two schedulers, and ring-3 (`proc/`, `arch/{x86_64,aarch64}/`)**:
  - Genuine IDT/PIC (x86_64) and VBAR_EL1/intc (aarch64) interrupt handling, IRQ-driven keyboard
    and mouse input (plus a per-frame 8042 poll-drain — QEMU's controller holds data without
    re-edging IRQ12; see `drivers/mouse.rs`), a 100Hz timer heartbeat.
  - A cooperative round-robin scheduler (`proc/sched.rs`) for in-kernel tasks, **and** a real
    preemptive ring-3 layer (`proc/uproc.rs`): syscall/sysret, per-process page tables, a static
    ELF loader, 16 frozen syscall numbers (several still ENOSYS — see `abi/syscalls.rs`). Only
    diagnostics (`proctest`, `ps`) drive ring-3 so far; `apps/*` remain `use`-shared source
    compiled into kernel targets, not separate processes yet.

- **Real memory management (`mm/`, `arch/*/paging.rs`)**: a buddy physical-frame allocator, a slab
  heap with working `free()`, and real 4-level paging with NX/W^X on the kernel image plus
  per-process address spaces for ring-3 — the old "identity map only" note is history.

- **Desktop (`kernel/x86_64-wm` + `drivers/{wm,theme,mixer,ac97,...}.rs`)**: a multi-window
  manager (z-order, focus, titlebar drag with liquid-spring physics, close/minimize), dock,
  RTC clock, Settings/Files/About apps, switchable UI themes + wallpapers (incl. ROYGBIV), a
  Windows-style per-app audio mixer over an AC'97 driver with pentatonic sound themes, and a
  MATE-style tray (volume popover, ethernet status). Installed disks boot to a login greeter
  via a VBE-mode-setting, unreal-mode stage2 (`bootloader/stage2.asm`). Interaction-verified in
  headless QEMU — see `live/tests/`.

- **Networking (`drivers/{net_e1000,netstack,lingfu}.rs`)**: the e1000 driver's long-standing
  silent-wire mystery is fixed (PCI bus mastering + a TCG-fast timeout — module doc has the
  story); on top sit a minimal real IPv4/TCP/HTTP client and `lingfu sync|search|install`,
  which downloads and installs `.lpkg`s from any HTTP repo (default: QEMU's host alias;
  configurable via lingfs `/repo`). Unsigned + plain HTTP until roadmap steps land — see
  `packages/README.md`.

- **Content-Addressed Root Filesystem (`lingfs/`)**:
  - Git-style immutable object store identified by BLAKE3 cryptographic hashes.
  - O(1) object lookup via open-addressed hash index.
  - Incremental dirty-block writeback caching.
  - Double-buffered superblock with commit log history.
  - Multi-level directory trees and path resolution.

- **Local package format (`fs/packages.rs`)**: `.lpkg`, a simple length-prefixed
  (filename, content) blob unpacked into `lingfs`. Not signed, no catalog/dependency resolution,
  no execution — see `packages/README.md` for what's actually planned there.

- **A language model on the machine (`ling-llm`, `drivers/llm.rs`)**: Qwen3 runs inside the kernel, on the CPU, with no network. The
  engine is the freestanding `ling-llm` crate (GGUF reader, Q8_0 / K-quant matrix kernels, a BPE tokenizer built from the GGUF itself,
  the Qwen3 transformer, an f16 KV cache). The weights are not in the kernel image: `ling run --interp live/make-model-disk.ling --model <model.gguf>` (or the Python twin `live/make-model-disk.py`) writes
  `dist/models.img`, which `live/run-qemu-x86_64-llm.sh` attaches as the primary IDE bus's slave drive (`-m 1536M` for the 0.6B model,
  about 2.2 GB for the 1.7B). In the Terminal, `ask <question>` loads the model on first use and streams the answer; `llm status|load|stop`.
  Everything runs in one background kernel task that yields to the desktop every ~16 ms, so the windows keep moving. Honest limits: the
  disk driver is ATA PIO, so loading 600 MB takes a minute or two; under QEMU's TCG emulation generation is slow (seconds per token;
  use a hypervisor accelerator for real speed); the kernel's frame allocator has no more than 64 MiB blocks, which is why weights are held
  in 8 MiB chunks; only the IDE path (`-drive if=ide`) can read the model disk, not AHCI.
- **LingStation, a music studio (`drivers/daw.rs`, the freestanding `ling-osdaw` crate)**: a tracker-style DAW in the Applications menu and
  the dock ("L"). 8 channels x 64 rows, 14 built-in instruments (saw lead, bass, Karplus pluck, pad, FM bell, kick, snare, hat, supersaw, growl,
  formant voice, organ, clap, tom), a master effect rack (drive, bit-crusher, ping-pong echo, reverb), note scripts (arpeggiator, humanize,
  reverse, euclid, repeat, snap to detected key, transpose), Mix AI (measures each channel soloed, sets volume and pan by role), undo, save /
  load, WAV export, and Standard MIDI File export / import (`music/LingStation.mid`). The engine is `no_std` + `alloc` and unit-tested on the
  host (`cargo test -p ling-osdaw`); the mixer pulls it one audio block at a time. Mouse on every button, cell and channel header, or the
  keyboard: piano rows enter notes; `1` undo, `4` arp, `8` humanize, `9` reverse, `0` euclid, `;` repeat, `'` snap, backtick Mix AI, `\` MIDI
  out, `/` MIDI in; `A` / `F` pick the arp style and euclid density. What the desktop LingStationX has that this does not is listed in the
  `ling-osdaw` crate docs (needs a language runtime, audio input, threads, file picker, TTF text, the Whisper / Qwen tools).
- **Cross-Platform Parity**:
  - Shared driver/filesystem/scheduler code across `x86_64` and `aarch64`, arch-specific HAL under
    `arch/{x86_64,aarch64}/`.
  - Automated QEMU boot regression test suite (`live/boot-test.sh`).

## Repository Layout

```
apps/                     .ling source shared into kernel targets (lsh, hello, top, edit, lingwm)
kernel/x86_64/            Ling source + manifest for the x86_64 Live kernel
kernel/x86_64-installer/  Ling source + manifest for the x86_64 installer kernel
kernel/x86_64-wm/         Ling source + manifest for the x86_64 graphics/window-manager kernel
kernel/rpi/               Ling source + manifest for Raspberry Pi (aarch64) kernel
font/                     Console fonts rasterized into the VGA character generator
live/                     Boot, build, and automated test scripts
packages/                 Package format + the honest roadmap for what's not built yet
dist/                     Build output directory
```

## Building

Build the Ling compiler:
```bash
cd ../ling
cargo build --release --bin ling
```

Build the kernel targets (each is a real, standalone `--platform kernel`/`rpi` build — there is no
separate userland-app build step; `apps/*` are `use`-shared straight into whichever kernel target
calls them, per the module system's real capabilities, not compiled as independent binaries):
```bash
../ling/target/release/ling build kernel/x86_64 --platform kernel --out dist
../ling/target/release/ling build kernel/x86_64-installer --platform kernel --out dist
../ling/target/release/ling build kernel/x86_64-wm --platform kernel --out dist
../ling/target/release/ling build kernel/rpi --platform rpi --out dist

# Assemble bootable ISO
bash live/build-iso-x86_64.sh
```

On Windows, `live/build-iso-x86_64.ps1` uses the current compiler from
`../ling/target/release/ling.exe` and packages the ISO with Arch WSL. Pass
`-WslDistribution <name>` to use another distribution with the GRUB tools.
The desktop includes the Ling For Fun client from `../LingForFun/client`,
launched from the top-left Applications → Games → Ling For Fun menu. Its runtime assets stay
on the data volume; `python live/lingforfun-assets.py L:/ --user ling`
updates a Pi card, while x86 Live uses the account `live` on its data disk.
To package the x86 Live game data, run `python live/lingforfun-assets.py build/lff-disk --user live`
(requires FFmpeg), then `bash live/tests/make-lff-disk.sh` in WSL. This writes
`dist/lingforfun-data.img`. The QEMU launcher attaches it automatically as
the second IDE disk and allocates 2 GB of RAM. In VirtualBox, attach this
raw FAT image as the second IDE hard disk alongside the Live ISO and a
primary system disk (convert it first with `VBoxManage convertfromraw
dist/lingforfun-data.img dist/lingforfun-data.vdi --format VDI`).
The data image contains assets for the Live account;
installed accounts need their own `home/<user>/Programs/LingForFun/assets`.
The app title bar uses the same runtime on both platforms: move the mouse
to the top edge to reveal Close, Minimize and the title-bar pin/fullscreen
toggle. Minimized apps resume from their launcher.
Both platforms use `apps/lingdesk/desktop.ling` for the desktop and bottom
window preview tiles, with separate hardware startup and console entry points.
x86 Live and installed boots use the Pi's shared sign-in/lock screen and
Settings, including Sign-in's authenticator enrollment, recovery codes and
SSH/SFTP two-factor switch. A fresh Live disk starts with `live` / `live`;
later boots preserve that account's password and two-factor enrollment.
The QEMU launcher provisions a 512 MB system disk so accounts and settings persist.
The x86 installer keeps the small Modeler example and NES shelf; the large
queen model, Ling Breaker title WAV and unsupported SNES/N64 ROMs stay off
the installer so the kernel fits before its filesystem reservation.

For the full Pi desktop, build `kernel/rpi-studio --platform rpi --out dist`.
Copy `dist/rpi/kernel8.img` to the LINGOS boot volume; keep the card's existing
`config.txt` and user data on LINGDATA. Local alternate builds in `dist-*`
and build logs in `build/` are ignored by Git.

## Automated Verification

Run automated boot and regression testing in QEMU:
```bash
bash live/boot-test.sh
```
