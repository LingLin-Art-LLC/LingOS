#!/usr/bin/env bash
# Wrap an already-built LingOS x86_64 kernel ELF in a bootable GRUB
# (Multiboot2) ISO. Run under WSL (needs grub-mkrescue, xorriso, mtools).
#
# This script only does the packaging step — it does NOT invoke ling.exe
# itself. WSL interop for executing Windows .exe files isn't reliable in
# every distro (confirmed broken in this repo's WSL Arch install: it fails
# with "cannot execute binary file"), so the kernel build runs natively on
# Windows instead (see build-iso-x86_64.ps1, which does both steps).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINGOS_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$LINGOS_ROOT/dist"
ISO_ROOT="$SCRIPT_DIR/.isoroot-x86_64"
ISO_OUT="$DIST_DIR/lingos-x86_64.iso"

TEXT_ELF="$DIST_DIR/kernel/lingos-kernel-x86_64"
INSTALLER_ELF="$DIST_DIR/kernel/lingos-installer-x86_64"
INSTALLER_GUI_ELF="$DIST_DIR/kernel/lingos-installer-gui-x86_64"
WM_ELF="$DIST_DIR/kernel/lingos-wm-x86_64"
for f in "$TEXT_ELF" "$INSTALLER_ELF" "$INSTALLER_GUI_ELF" "$WM_ELF"; do
    if [ ! -f "$f" ]; then
        echo "error: expected kernel ELF not found at $f" >&2
        echo "  build all four first (from Windows): live/build-iso-x86_64.ps1, or:" >&2
        echo "  ling.exe build kernel/x86_64 --platform kernel --out dist" >&2
        echo "  ling.exe build kernel/x86_64-installer --platform kernel --out dist" >&2
        echo "  ling.exe build kernel/x86_64-installer-gui --platform kernel --out dist" >&2
        echo "  ling.exe build kernel/x86_64-wm --platform kernel --out dist" >&2
        exit 1
    fi
done

echo "==> building disk-boot payload (bootloader + flattened text kernel)"
# The installers write this image to disk. When it cannot be built (the kernel
# outgrew the space before lingfs on an installed disk), the ISO is still made
# -- Live and UEFI boots don't use it -- but without the payload, and loudly.
DISKBOOT_OK=1
if ! "$SCRIPT_DIR/build-diskboot-x86_64.sh"; then
    DISKBOOT_OK=0
    echo "WARNING: no disk-install payload: the ISO's installers cannot install to disk this time" >&2
fi

echo "==> assembling GRUB ISO (Live desktop / Install GUI+text / Rescue)"
rm -rf "$ISO_ROOT"
mkdir -p "$ISO_ROOT/boot/grub"
cp "$TEXT_ELF" "$ISO_ROOT/boot/lingos-x86_64.elf"
cp "$INSTALLER_ELF" "$ISO_ROOT/boot/lingos-installer-x86_64.elf"
cp "$INSTALLER_GUI_ELF" "$ISO_ROOT/boot/lingos-installer-gui-x86_64.elf"
cp "$WM_ELF" "$ISO_ROOT/boot/lingos-wm-x86_64.elf"
if [ "$DISKBOOT_OK" = 1 ]; then
    cp "$DIST_DIR/diskboot-x86_64.img" "$ISO_ROOT/boot/diskboot.img"
fi
if [ "$DISKBOOT_OK" = 1 ]; then
    cp "$SCRIPT_DIR/grub.cfg" "$ISO_ROOT/boot/grub/grub.cfg"
else
    # no payload: the Install entries would only fail ("diskboot.img not
    # found", then a blind kernel). Replace them with one that says why.
    awk '
        /^menuentry "LingOS \(Install/ { skip = 1 }
        skip && /^}/ { skip = 0; if (!said) { said = 1
            print "menuentry \"LingOS (Install) -- not available in this build\" {"
            print "    echo \"This ISO was built without the disk-install payload (the desktop kernel\""
            print "    echo \"outgrew the space before lingfs). Use LingOS (Live); on an NVMe PC give it a\""
            print "    echo \"LingOS GPT partition for storage (see the nvme command).\""
            print "    sleep 15"
            print "}" }
            next }
        !skip { print }
    ' "$SCRIPT_DIR/grub.cfg" > "$ISO_ROOT/boot/grub/grub.cfg"
fi

mkdir -p "$DIST_DIR"

# UEFI: GRUB-EFI's Multiboot2 loader page-faults on firmware that write-protects
# loaded images (OVMF, newer PCs), so the ISO's EFI partition boots LingOS's own
# loader instead (bootloader/uefi, built by build-iso-x86_64.ps1): a FAT image
# with EFI/BOOT/BOOTX64.EFI + boot/wm.elf (the Live desktop). grub-mkrescue
# still builds everything else (BIOS boot, the hybrid USB layout); a small
# xorriso wrapper swaps its efi.img for ours. Without the loader the ISO keeps
# GRUB-EFI.
LINGBOOT="$LINGOS_ROOT/bootloader/uefi/target/x86_64-unknown-uefi/release/lingboot.efi"
XORRISO_ARG=()
if [ -f "$LINGBOOT" ]; then
    echo "==> UEFI partition: lingboot.efi + the Live desktop kernel"
    ESP_IMG="$SCRIPT_DIR/.isoroot-esp-x86_64.img"
    rm -f "$ESP_IMG"
    ESP_MB=$(( ($(stat -L -c%s "$WM_ELF") + $(stat -L -c%s "$LINGBOOT")) / 1048576 + 16 ))
    [ "$ESP_MB" -lt 40 ] && ESP_MB=40
    truncate -s "${ESP_MB}M" "$ESP_IMG"
    mformat -i "$ESP_IMG" -F -v LINGOS-EFI ::
    mmd -i "$ESP_IMG" ::/EFI ::/EFI/BOOT ::/boot
    mcopy -i "$ESP_IMG" "$LINGBOOT" ::/EFI/BOOT/BOOTX64.EFI
    mcopy -i "$ESP_IMG" "$WM_ELF" ::/boot/wm.elf
    WRAP="$SCRIPT_DIR/.isoroot-xorriso-esp.sh"
    {
        echo '#!/usr/bin/env bash'
        echo '# grub-mkrescue staging tree = the argument after -r: put our ESP in it'
        echo 'prev=""'
        echo 'for a in "$@"; do'
        echo "    if [ \"\$prev\" = \"-r\" ] && [ -f \"\$a/efi.img\" ]; then cp \"$ESP_IMG\" \"\$a/efi.img\"; fi"
        echo '    prev="$a"'
        echo 'done'
        echo 'exec xorriso "$@"'
    } > "$WRAP"
    chmod +x "$WRAP"
    XORRISO_ARG=(--xorriso="$WRAP")
else
    echo "warning: $LINGBOOT not built; UEFI boots GRUB-EFI (which fails on many PCs)" >&2
fi
grub-mkrescue "${XORRISO_ARG[@]}" -o "$ISO_OUT" "$ISO_ROOT"

echo "==> wrote $ISO_OUT"
echo "    test in QEMU:       live/run-qemu-x86_64.ps1"
echo "    test in VirtualBox: attach $ISO_OUT as an optical drive (BIOS mode, not EFI) and boot"
