#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingStation (the DAW window): boot to the desktop, open it from the Applications menu (Super key, Down x8, Enter), screendump the demo
# groove, press Space to play for a few seconds with a screendump while it plays, and record the AC'97 output to a WAV so the notes can be
# checked (see check-lingstation-audio.py). Run under WSL (qemu + ffmpeg live there).
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)/out"; mkdir -p "$DIR"
ISO=${LINGOS_ROOT}/dist/lingos-x86_64.iso
# a blank scratch disk: the shared test disk may hold an installed system (login greeter) from other tests
DISK="$DIR/ls-scratch.img"
rm -f "$DISK"; qemu-img create -f raw "$DISK" 64M >/dev/null
WAV="$DIR/lingstation-audio.wav"
rm -f "$WAV"

{
    sleep 24
    echo "sendkey ret"          # locale
    sleep 3
    echo "sendkey n"            # services prompt: keep SSH off -> desktop
    sleep 14
    echo "sendkey meta_l"       # the Applications menu
    sleep 1
    echo "screendump $DIR/lingstation-m0.ppm"
    sleep 0.5
    for i in 1 2 3 4 5 6 7 8; do
        echo "sendkey down"
        sleep 0.3
    done
    echo "screendump $DIR/lingstation-menu.ppm"
    sleep 0.5
    echo "sendkey ret"          # LingStation
    sleep 3
    echo "screendump $DIR/lingstation-open.ppm"
    echo "sendkey grave"        # Mix AI (renders each channel soloed)
    sleep 4
    echo "screendump $DIR/lingstation-mix.ppm"
    echo "sendkey right"        # channel 2: the bass
    echo "sendkey 0"            # euclid on it
    echo "sendkey backslash"    # MIDI export to music/LingStation.mid
    sleep 1
    echo "screendump $DIR/lingstation-export.ppm"
    echo "sendkey slash"        # and back in again
    sleep 1
    echo "screendump $DIR/lingstation-tools.ppm"
    echo "sendkey spc"          # play the demo groove
    sleep 4
    echo "screendump $DIR/lingstation-play.ppm"
    sleep 6
    echo "sendkey spc"          # stop
    sleep 1
    echo "sendkey z"            # enter a note: C on channel 1
    sleep 1
    echo "screendump $DIR/lingstation-edit.ppm"
    sleep 1
    echo "quit"
} | qemu-system-x86_64 \
    -cdrom "$ISO" \
    -drive file="$DISK",format=raw,if=ide,index=0 \
    -serial file:"$DIR/serial-lingstation.log" \
    -audiodev wav,id=snd0,path="$WAV",out.frequency=48000 \
    -device AC97,audiodev=snd0 \
    -display none -monitor stdio -m 256M -nic user,model=e1000 >/dev/null 2>&1

for n in menu open mix export tools play edit; do
    ffmpeg -y -loglevel error -i "$DIR/lingstation-$n.ppm" "$DIR/lingstation-$n.png"
done
ls -la "$DIR"/lingstation-*.png "$WAV"
