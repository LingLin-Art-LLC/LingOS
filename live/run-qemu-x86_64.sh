#!/usr/bin/env bash
# Boot the LingOS x86_64 live ISO in QEMU. Run under WSL (needs qemu-system-x86_64).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISO="${1:-$SCRIPT_DIR/../dist/lingos-x86_64.iso}"
DISK="$SCRIPT_DIR/../dist/lingos-test-disk.img"
DATA_DISK="${2:-$SCRIPT_DIR/../dist/lingforfun-data.img}"

if [ ! -f "$ISO" ]; then
    echo "error: ISO not found at $ISO — run build-iso-x86_64.sh first" >&2
    exit 1
fi

# A real disk, explicitly on the primary IDE channel, is required: with no
# `-drive` at all, QEMU puts the `-cdrom` ATAPI device on that same primary
# channel — the one `ata.rs`'s PIO driver reads from — and an ATAPI drive
# doesn't answer a plain ATA READ SECTORS the way a PATA disk does, which
# left `lingfs mount` stuck well past its bounded per-poll timeout (dozens
# of polls during a first-boot format, each waiting out the full budget).
# Giving `-drive` its own explicit primary slot pushes the CD-ROM onto the
# secondary channel instead, which is also just the realistic config: a
# real installed system always has a real disk. Reused (not recreated)
# across runs, matching real media persisting between boots.
if [ ! -f "$DISK" ]; then
    echo "==> creating $DISK (512M scratch disk for accounts and settings)"
    truncate -s 512M "$DISK"
elif [ "$(stat -c%s "$DISK")" -lt 536870912 ]; then
    # Grow old 64M test disks without discarding their contents. lingfs starts
    # at 128 MiB, so those disks could not persist accounts or Settings.
    echo "==> growing $DISK to 512M for accounts and settings"
    truncate -s 512M "$DISK"
fi

# -nic user,model=e1000: explicit rather than relying on QEMU's
# version-dependent default NIC (recent QEMU defaults to e1000 on the PC
# target, but that's changed across versions before). The "user"/SLIRP
# backend does real NAT, so this also reaches the actual internet from
# inside the VM -- needed for anything past the driver/link-up self-test.
EXTRA=()
if [ -f "$DATA_DISK" ]; then
    EXTRA=(-drive "file=$DATA_DISK,format=raw,if=ide,index=1")
fi
exec qemu-system-x86_64 -cdrom "$ISO" -drive file="$DISK",format=raw,if=ide,index=0 "${EXTRA[@]}" -serial stdio -m 2G -nic user,model=e1000
