#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingRPG ("The Tuning of Heaven", a LingDev project) on the x86 LingOS desktop, in the user's PC
# layout: a SATA disk with the LingOS partition + "LingOS Data" exFAT (media/data, home/), and a
# second disk with an exFAT LINGDATA GPT partition (media/lingdata) holding
# Programs/LingDev/projects/LingRPG (copied from $PROJ).
# Boots, signs in as live/live and then keeps QEMU running: drive it with rpg-ctl.sh
# (keys, screendumps, SSH commands). AC97 output goes to $W/audio.wav.
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/rpg-boot.sh'
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist-mux/kernel/lingos-wm-x86_64}
PROJ=${PROJ:-${LINGOS_ROOT}/dist-lingrpg/LingRPG}
# where on LINGDATA the project goes (PROJSUB=Games puts it outside LingDev's projects folder)
PROJSUB=${PROJSUB:-Programs/LingDev/projects}
OUT=$HERE/out/rpg; mkdir -p "$OUT"
W=/tmp/rpgtest; PORT=2241
[ -n "${KEEPDISK:-}" ] || rm -rf $W
mkdir -p $W/iso/boot/grub $W/mnt
rm -f $W/mon.in $W/mon.out $W/cmds $W/ready $W/qmp
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
gpt_exfat() { # img size name [lingos]
  rm -f $1; truncate -s $2 $1
  if [ "${4:-}" = lingos ]; then
    sgdisk -o -n 1:2048:+128M -t 1:8F6E4C2A-1D3B-4A57-9C8E-4C494E474653 -c 1:LingOS -n 2:0:0 -t 2:0700 -c 2:"$3" $1 >/dev/null
    PNUM=2
  else
    sgdisk -o -n 1:2048:0 -t 1:0700 -c 1:"$3" $1 >/dev/null
    PNUM=1
  fi
  local lo; lo=$(losetup -fP --show $1); mkfs.exfat -L "${3// /}" ${lo}p$PNUM >/dev/null; losetup -d $lo
}
if [ ! -f $W/data.img ]; then
  gpt_exfat $W/sata.img 2G "LingOS Data" lingos
  gpt_exfat $W/data.img 1G LINGDATA
  LO=$(losetup -fP --show $W/data.img); mount -t exfat ${LO}p1 $W/mnt
  mkdir -p "$W/mnt/$PROJSUB"
  cp -r "$PROJ" "$W/mnt/$PROJSUB/LingRPG"
  du -sh "$W/mnt/$PROJSUB/LingRPG"
  umount $W/mnt; losetup -d $LO
fi
DISKS="-device ahci,id=ahci -drive if=none,id=sd,file=$W/sata.img,format=raw,cache=unsafe -device ide-hd,drive=sd,bus=ahci.0
       -drive if=none,id=ld,file=$W/data.img,format=raw,cache=unsafe -device ide-hd,drive=ld,bus=ahci.1"
: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > $W/monitor.log &
qemu-system-x86_64 -boot d -cdrom $W/t.iso $DISKS \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 6G -smp 4 $ACCEL -vga std \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 -device AC97,audiodev=snd0 \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 -qmp unix:$W/qmp,server,nowait >$W/qemu.log 2>&1 &
QPID=$!
echo $QPID > $W/qemu.pid
: > $W/cmds
# the monitor reads everything appended to $W/cmds (rpg-ctl.sh writes there)
tail -n +1 -f $W/cmds > $W/mon.in &
TPID=$!
trap 'kill $TPID 2>/dev/null; kill $QPID 2>/dev/null; cp $W/serial.log $OUT/serial.log 2>/dev/null' EXIT
k() { echo "sendkey $1" >> $W/cmds; sleep ${2:-0.4}; }
wait_for '^audio:' 90 || { echo "FAIL no audio line"; cat $W/qemu.log; exit 1; }
sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 180 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
$SSH 'ls media' 2>&1 | tr -d '\r' | tee $OUT/media.txt
serial | grep -a -E "^storage:|^media:" | tee $OUT/storage.txt
touch $W/ready
echo "READY"
wait $QPID
