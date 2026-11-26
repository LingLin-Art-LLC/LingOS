#!/usr/bin/env bash
# x86 FAT data disk with Ling For Fun's assets (QEMU's second IDE disk ->
# LingOS media/disk1). Stage first: python live/lingforfun-assets.py build/lff-disk --user live
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STAGE=$ROOT/build/lff-disk
IMG=${1:-$ROOT/dist/lingforfun-data.img}
[ -d "$STAGE/home/live/Programs/LingForFun/assets" ] || {
    echo "Stage assets first: python live/lingforfun-assets.py build/lff-disk --user live" >&2
    exit 1
}
mkdir -p "$(dirname "$IMG")"
TEMP_IMG=$(mktemp "${IMG}.XXXXXX")
trap 'rm -f -- "$TEMP_IMG"' EXIT
truncate -s 2200M "$TEMP_IMG"
mformat -i "$TEMP_IMG" -F -v LINGDATA ::
mcopy -i "$TEMP_IMG" -s -Q "$STAGE/home" ::
mdir -i "$TEMP_IMG" ::home/live/Programs/LingForFun/assets
mv -f -- "$TEMP_IMG" "$IMG"
echo "image: $IMG"
