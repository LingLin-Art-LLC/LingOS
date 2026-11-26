#!/usr/bin/env bash
# Boot the LingOS x86_64 live ISO in QEMU with the Qwen3 model disk attached as the second IDE drive.
#   ling run --interp live/make-model-disk.ling --model <model.gguf>        (once: writes dist/models.img)
#   live/run-qemu-x86_64-llm.sh [iso]
# In the Terminal:   ask what is a sine wave        (the first question loads the model; the desktop stays live)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISO="${1:-$SCRIPT_DIR/../dist/lingos-x86_64.iso}"
DISK="$SCRIPT_DIR/../dist/lingos-test-disk.img"
MODELS="$SCRIPT_DIR/../dist/models.img"

[ -f "$ISO" ] || { echo "error: ISO not found at $ISO: run build-iso-x86_64.sh first" >&2; exit 1; }
[ -f "$MODELS" ] || { echo "error: no model disk at $MODELS: run  ling run --interp live/make-model-disk.ling --model <model.gguf>" >&2; exit 1; }
[ -f "$DISK" ] || truncate -s 64M "$DISK"

# index=0 is the primary master (lingfs), index=1 the primary slave (the model disk); the CD-ROM goes to the secondary channel.
# The 0.6B model needs about 800 MB with its cache, the 1.7B about 2.2 GB: size -m accordingly (the kernel maps 4 GiB at most).
# -cpu max lets the guest use SSE4 / AVX paths a real host has (the engine only needs SSE2); KVM / WHPX / HVF is much faster than TCG.
MEM="${LINGOS_MEM:-1536M}"
exec qemu-system-x86_64 -cdrom "$ISO" \
    -drive file="$DISK",format=raw,if=ide,index=0 \
    -drive file="$MODELS",format=raw,if=ide,index=1 \
    -serial stdio -m "$MEM" -nic user,model=e1000 ${LINGOS_QEMU_ARGS:-}
