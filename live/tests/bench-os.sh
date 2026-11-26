#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingOS x86-64 benchmark run (QEMU + KVM, WSL Arch). Boots the wm kernel on a
# blank disk, signs in as live/live, then measures over SSH (port 2222):
#   boot time, sysinfo/cpu, bench3d core scaling, desktop frame profile,
#   SFTP upload/download throughput, in-kernel sha256 speed, GC pauses.
# Results: $OUT/bench-results.txt (raw) + bench-*.txt per test.
#   KDIR=<dist dir>  SMP=8  MEM=8G
set -uo pipefail
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sk}
SMP=${SMP:-8}; MEM=${MEM:-8G}
OUT=$(cd "$(dirname "$0")" && pwd)/out/bench; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/lingbench; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
export SSHPASS=live
SSH="sshpass -e ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=10 live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m $MEM -smp $SMP -enable-kvm -cpu host -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:2222-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
T0=$(date +%s.%N)
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
res() { echo "$*" | tee -a $OUT/bench-results.txt; }
el() { echo "$(date +%s.%N) - $1" | bc; }

wait_for '^audio:' 60; TINIT=$(el $T0)        # last kernel line before the locale picker
sleep 4; k ret 1                                # locale picker
wait_for 'net: DHCP lease' 60; TNET=$(el $T0)
k y 1                                           # SSH at boot? yes
wait_for 'wm: entering interactive loop' 90; TDESK=$(el $T0)
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 30; TSIGN=$(el $T0)
res "boot.kernel_init_s $TINIT (QEMU start -> drivers up, picker shown)"
res "boot.net_up_s $TNET"
res "boot.desktop_loop_s $TDESK (includes ~5 s of scripted first-boot answers)"
res "boot.signed_in_s $TSIGN"
sleep 8
for i in $(seq 1 20); do $SSH info >/dev/null 2>&1 && break; sleep 2; done
# one SSH login, every command in its shell (a login is the expensive part)
t=$(date +%s.%N); $SSH pwd >/dev/null 2>&1; res "ssh.login_and_exec_s $(el $t)"
{ echo "info"; echo "cpu"; echo "prof 300"; sleep 10; echo "prof show"; echo "perf";
  echo "bench3d 30 20000"; sleep 40; echo "bench3d 20 100000"; sleep 60; echo "exit"; }   | timeout 200 sshpass -e ssh -tt -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR live@127.0.0.1   > $OUT/bench-shell.txt 2>&1
# SFTP throughput + in-kernel hash
head -c 8M /dev/urandom > $W/blob.bin
HSUM=$(sha256sum $W/blob.bin | cut -c1-64)
t=$(date +%s.%N); sshpass -e scp -P 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR $W/blob.bin live@127.0.0.1:blob.bin 2>&1 | tail -2; UP=$(el $t)
t=$(date +%s.%N); GSUM=$($SSH sha256sum blob.bin 2>&1 | tr -d '\r' | grep -oE '[0-9a-f]{64}' | head -1); HS=$(el $t)
t=$(date +%s.%N); sshpass -e scp -P 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR live@127.0.0.1:blob.bin $W/back.bin 2>&1 | tail -2; DOWN=$(el $t)
BSUM=$(sha256sum $W/back.bin 2>/dev/null | cut -c1-64)
res "sftp.upload_8MiB_s $UP"
res "sftp.download_8MiB_s $DOWN"
res "sha256.guest_8MiB_s $HS (incl. ssh round trip)"
res "sha256.match_upload $( [ "$GSUM" = "$HSUM" ] && echo yes || echo NO:$GSUM )"
res "sftp.roundtrip_intact $( [ "$BSUM" = "$HSUM" ] && echo yes || echo NO )"
echo quit >&3; sleep 2; kill $QPID 2>/dev/null
serial | grep -a -E '^\[gc\]' > $OUT/bench-gc.txt
serial > $OUT/bench-serial.txt
echo "--- files ---"; ls $OUT
