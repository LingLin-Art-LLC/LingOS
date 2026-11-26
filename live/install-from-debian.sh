#!/bin/sh
# Put a new LingOS x86 build on the PC's "LingOS EFI" partition from Debian.
# Run as root from the folder holding wm.elf (+ optionally lingboot.efi):
#   su -c 'sh ~ltxv/lingos-update/install.sh'
# Backs up what is there (*.prev beside each file), copies, syncs, unmounts.
# Never touches any other partition, never reboots.
set -eu
PATH=/usr/sbin:/sbin:/usr/bin:/bin
HERE=$(cd "$(dirname "$0")" && pwd)
[ -f "$HERE/wm.elf" ] || { echo "no wm.elf next to this script"; exit 1; }
# Since 2026-11-26 the PC boots LingOS from the NVMe (Debian's ESP renamed "LingOS EFI"); the
# old SATA one may still carry the name. Prefer the NVMe one, then the one the firmware's
# "LingOS" boot entry points at, then any.
ALL=$(blkid -t PARTLABEL="LingOS EFI" -o device 2>/dev/null || true)
DEV=$(echo "$ALL" | grep nvme | head -n1)
if [ -z "$DEV" ] && command -v efibootmgr >/dev/null; then
    PU=$(efibootmgr -v 2>/dev/null | awk '/\* LingOS/ {print}' | grep -oiE 'GPT,[0-9a-f-]{36}' | head -n1 | cut -d, -f2)
    [ -n "$PU" ] && DEV=$(blkid -t PARTUUID="$PU" -o device 2>/dev/null | head -n1)
fi
[ -n "$DEV" ] || DEV=$(echo "$ALL" | head -n1)
[ -n "$DEV" ] || { echo "no partition named 'LingOS EFI' found -- nothing changed"; exit 1; }
[ "$(echo "$ALL" | grep -c .)" -gt 1 ] && echo "(several 'LingOS EFI' partitions: $(echo $ALL) -- using $DEV)"
echo "LingOS EFI partition: $DEV"
MNT=$(mktemp -d /tmp/lingos-esp.XXXX)
mount "$DEV" "$MNT"
trap 'umount "$MNT" 2>/dev/null; rmdir "$MNT" 2>/dev/null' EXIT
# the kernel: boot/wm.elf
[ -d "$MNT/boot" ] || { echo "$DEV has no boot/ folder -- not the LingOS ESP? nothing changed"; exit 1; }
# One backup only: the 512 MiB partition holds two ~180 MiB kernels, not more. Drop the
# backups of earlier updates (ours: wm.elf.prev; LingOS's update-boot: WM.OLD / a WM.NEW
# a failed run left) before setting the running kernel aside as the new wm.elf.prev.
# (wm-prev.elf: a hand-made backup from 2026-11-12; nothing boots it.) Room is worked out
# first, as if those were gone, and nothing is deleted unless the new kernel then fits.
STALE="wm.elf.prev WM.OLD WM.NEW wm.old wm.new wm-prev.elf"
FREED=0
for f in $STALE; do [ -f "$MNT/boot/$f" ] && FREED=$(( FREED + $(stat -c %s "$MNT/boot/$f") / 1024 )); done
# The running kernel becomes the backup by a RENAME (no copy, no extra room), so only the
# new kernel needs free space: a copy-then-overwrite needed room for three kernels at once.
NEED=$(( $(stat -c %s "$HERE/wm.elf") / 1024 + 1024 ))
HAVE=$(( $(df -k --output=avail "$MNT" | tail -n1) + FREED ))
if [ "$HAVE" -lt "$NEED" ]; then
    echo "not enough room on $DEV for the new kernel ($((HAVE / 1024)) MiB free once old backups are gone, need $((NEED / 1024)) MiB). On it:"
    ls -la "$MNT" "$MNT/boot" "$MNT/EFI/BOOT" 2>/dev/null
    echo "nothing changed"
    exit 1
fi
for f in $STALE; do
    if [ -f "$MNT/boot/$f" ]; then rm -f "$MNT/boot/$f"; echo "removed the old backup boot/$f"; fi
done
if [ -f "$MNT/boot/wm.elf" ]; then mv "$MNT/boot/wm.elf" "$MNT/boot/wm.elf.prev"; fi
# a failed copy (disk full, I/O error) puts the old kernel back, so LingOS still boots
if ! cp "$HERE/wm.elf" "$MNT/boot/wm.elf" || ! cmp -s "$HERE/wm.elf" "$MNT/boot/wm.elf"; then
    rm -f "$MNT/boot/wm.elf"
    [ -f "$MNT/boot/wm.elf.prev" ] && mv "$MNT/boot/wm.elf.prev" "$MNT/boot/wm.elf"
    echo "copying the new kernel failed -- the previous kernel is back in place"
    exit 1
fi
echo "kernel  -> boot/wm.elf ($(stat -c %s "$HERE/wm.elf") bytes, verified; old one kept as wm.elf.prev)"
# the loader: wherever lingboot already is (EFI/BOOT/BOOTX64.EFI and/or a named copy)
if [ -f "$HERE/lingboot.efi" ]; then
    n=0
    for f in $(find "$MNT/EFI" -iname 'bootx64.efi' -o -iname 'lingboot.efi' 2>/dev/null); do
        cp "$f" "$f.prev"
        cp "$HERE/lingboot.efi" "$f"
        echo "loader  -> ${f#$MNT/} (old one kept as .prev)"
        n=$((n + 1))
    done
    [ $n -gt 0 ] || echo "loader: no BOOTX64.EFI / lingboot.efi under EFI/ -- left alone"
fi
sync
echo "done. Reboot into LingOS when you like (the old files are the *.prev copies)."
