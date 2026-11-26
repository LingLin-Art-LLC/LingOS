"""A 256 MiB SD image for QEMU raspi3b with TWO FAT partitions -- a small
boot placeholder (p1) and a data partition (p2) -- plus free space after them
for lingfs. The Pi's mount_data_partition skips p1 (boot) and mounts p2 as
media/card, which is where lingfu installs packages. p2 is left blank here;
the caller mformats it and mcopies the package in, then dd's it to its LBA."""
import struct, sys

out = sys.argv[1]
img = bytearray(256 * 1024 * 1024)

def part(off, ptype, start, count):
    img[off + 4] = ptype
    img[off + 8:off + 16] = struct.pack("<II", start, count)

# p1: boot placeholder, LBA 2048, 4096 sectors (2 MiB), type 0x0C (FAT32 LBA)
part(446, 0x0C, 2048, 4096)
# p2: data, LBA 8192, 32768 sectors (16 MiB), type 0x0C -> media/card
part(446 + 16, 0x0C, 8192, 32768)
img[510] = 0x55
img[511] = 0xAA
# a boot-sector-looking start for p1 so it is recognizably a FAT (not blank)
img[2048 * 512:2048 * 512 + 3] = b"\xEB\x3C\x90"
open(out, "wb").write(img)
print("wrote", out, len(img), "bytes (p1 boot @2048, p2 data @8192)")
