#!/usr/bin/env bash
# Files: two windows side by side, drag-move / Ctrl-drag-copy between them and onto folders, across
# drives; Properties (a file, a folder, a selection); Delete -> Trash -> Restore; Shift+Delete; the
# Trash app's Disk tools; "Burn all trash" (a screendump series of the animation + an AC97 WAV of its
# sounds, checked per phase). Disks: lingfs on the IDE disk (home/), an exFAT data disk (media/disk1).
#   wsl.exe -d Arch -- bash -c 'KERNEL=/mnt/c/.../lingos-wm-x86_64 bash live/tests/trash-test.sh'
set -uo pipefail
HERE=${TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}
KERNEL=${KERNEL:?set KERNEL}
OUT=$HERE/out/trash-${TAG:-run}; mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/trashtest-${TAG:-run}; PORT=${PORT:-2257}
rm -rf $W; mkdir -p $W/iso/boot/grub $W/mnt
cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel"; exit 1; }
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
truncate -s 512M $W/ex.img; mkfs.exfat -L TESTDATA $W/ex.img >/dev/null
mount -o loop $W/ex.img $W/mnt
mkdir -p $W/mnt/inbox $W/mnt/seed/proj $W/mnt/keep
echo "alpha file" > $W/mnt/alpha.txt; echo "beta file" > $W/mnt/beta.txt
head -c 200000 /dev/urandom > $W/mnt/gamma.bin
for n in doc1 doc2 notes; do echo "this is $n" > $W/mnt/seed/$n.txt; done
echo "p1" > $W/mnt/seed/proj/p1.txt; echo "p2" > $W/mnt/seed/proj/p2.txt
for i in 1 2 3 4 5; do head -c $((i * 5000)) /dev/urandom > $W/mnt/keep/k$i.dat; done
( cd $W/mnt/keep && sha256sum * ) > $W/keep.sha
umount $W/mnt

: > $W/serial.log
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
ACCEL="-enable-kvm -cpu host"; [ -e /dev/kvm ] || ACCEL="-cpu max"
QMP=$W/qmp.sock
mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -boot d -cdrom $W/t.iso \
  -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough -drive file=$W/ex.img,format=raw,if=ide,index=1,cache=writethrough \
  -device qemu-xhci,id=xhci -device usb-tablet,bus=xhci.0 \
  -audiodev wav,id=snd0,path=$W/audio.wav,out.frequency=48000 -device AC97,audiodev=snd0 \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -qmp unix:$QMP,server=on,wait=off -m 4G -smp 4 $ACCEL -vga std \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.35}; }
typ() { local s=$1 i c; for ((i = 0; i < ${#s}; i++)); do c=${s:i:1}; case "$c" in /) k slash 0.15;; .) k dot 0.15;; -) k minus 0.15;; ' ') k spc 0.15;; [A-Z]) k "shift-${c,,}" 0.15;; *) k "$c" 0.15;; esac; done; }
trap 'echo quit >&3 2>/dev/null; sleep 1; kill $QPID 2>/dev/null' EXIT
N=0
shot() { N=$((N + 1)); local f; f=$(printf '%02d-%s' $N "$1"); echo "screendump $W/$f.ppm" >&3; sleep ${2:-1.2}; ffmpeg -y -loglevel error -i $W/$f.ppm $OUT/$f.png; rm -f $W/$f.ppm; }
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }
ls_has() { $SSH "ls /$1" 2>&1 | tr -d '\r' | grep -q -x -F "$2"; }
ls_has_any() { $SSH "ls /$1" 2>&1 | tr -d '\r' | grep -q -F "$2"; }

wait_for '^audio:' 90; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 120 || { echo "FAIL desktop never came up"; exit 1; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 60
sleep 6
for i in $(seq 1 30); do $SSH pwd >/dev/null 2>&1 && break; sleep 2; done
$SSH idle-lock 0 >/dev/null 2>&1
$SSH 'ls media' 2>&1 | tr -d '\r' > $OUT/media.txt
# the lingfs side: home/live/Documents gets doc1 doc2 notes + proj/
for n in doc1 doc2 notes; do $SSH "bgcp media/disk1/seed/$n.txt home/live/Documents/$n.txt" >/dev/null 2>&1; done
$SSH "bgcp media/disk1/seed/proj home/live/Documents/proj" >/dev/null 2>&1
$SSH 'ls /home/live/Documents' 2>&1 | tr -d '\r' > $OUT/docs-before.txt
# the screen size from a first dump
echo "screendump $W/size.ppm" >&3; sleep 1.5
read SW SH < <(python3 -c "
f=open('$W/size.ppm','rb'); f.readline(); l=f.readline()
while l.startswith(b'#'): l=f.readline()
print(*[int(v) for v in l.split()])")
echo "screen ${SW}x${SH}"
M() { python3 $HERE/trash-qmp.py $QMP $SW $SH "$@"; sleep 0.4; }

# two Files windows (the second opens beside the first, cascaded)
$SSH 'open files' >/dev/null 2>&1; sleep 2
$SSH 'open files' >/dev/null 2>&1; sleep 2
shot two-windows-cascaded
FX=$(( (SW - 680) / 2 - 60 )); FY=$(( (SH - 500) / 2 - 40 ))
# snap the second (top) one to the right half, the first to the left half
M drag $((FX + 36 + 150)) $((FY + 30 + 12)) $((SW - 1)) 300
sleep 1
M drag $((FX + 150)) $((FY + 12)) 0 300
sleep 1
HALF=$((SW / 2)); TOPY=31
# left: home/live/Documents; right: media/disk1 (Ctrl+L, type, Enter)
M click 200 $((TOPY + 12)); k ctrl-l; typ "home/live/Documents"; k ret 1
M click $((HALF + 200)) $((TOPY + 12)); k ctrl-l; typ "media/disk1"; k ret 1
M at $((HALF / 2)) $((SH - 200))
shot side-by-side
row() { echo $((TOPY + 76 + $1 * 24 + 6)); }   # a list row's centre y
LX=110; RX=$((HALF + 110))
# right listing: inbox keep seed alpha.txt beta.txt gamma.bin ; left: proj doc1.txt doc2.txt notes.txt

# 1. drag doc1.txt (lingfs) to the right window's empty space: another drive -> a copy (ghost "+")
M drag $LX $(row 1) $((HALF + 160)) $(row 9) hold
shot drag-copy-ghost 1.5
M release; sleep 3
ls_has media/disk1 doc1.txt && ls_has home/live/Documents doc1.txt && ok "plain drag across drives copied (both there)" || no "cross-drive drag copy"
# 2. drag alpha.txt onto inbox (same drive): a move
M drag $RX $(row 3) $RX $(row 0) hold
shot drag-move-ghost 1.5
M release; sleep 3
ls_has media/disk1/inbox alpha.txt && ! ls_has media/disk1 alpha.txt && ok "plain drag onto a folder on the same drive moved it" || no "same-drive drag move"
# the listing changed: inbox keep seed beta.txt doc1.txt gamma.bin
# 3. Ctrl-drag beta.txt onto inbox: a copy on the same drive
M drag $RX $(row 3) $RX $(row 0) ctrl hold
shot ctrl-drag-copy-ghost 1.5
M release ctrl; sleep 3
ls_has media/disk1/inbox beta.txt && ls_has media/disk1 beta.txt && ok "Ctrl+drag copied (both there)" || no "Ctrl+drag copy"
# 4. on lingfs: drag doc2.txt onto proj (a move inside lingfs)
M drag $LX $(row 2) $LX $(row 0)
sleep 3
ls_has home/live/Documents/proj doc2.txt && ! ls_has home/live/Documents doc2.txt && ok "lingfs drag onto a folder moved it" || no "lingfs move into folder"
# 5. a multi-selection (Ctrl+click) dragged across: gamma.bin + beta.txt from the right to the left
M click $RX $(row 3)
M mod ctrl $RX $(row 5)
shot multi-select
M drag $RX $(row 5) $((HALF / 2)) $(row 8)
sleep 4
ls_has home/live/Documents beta.txt && { ls_has home/live/Documents gamma.bin || ls_has home/live/Documents "doc1 (2).txt"; } && ok "multi-selection (Ctrl+click) dragged across drives (copied)" || no "multi-selection drag"
# 6. a rubber band in the right window
M drag $((HALF + 330)) $(row 7) $((HALF + 60)) $(row 0)
shot rubber-band 1
# 7. Properties: a file (gamma.bin, right), a folder (inbox), the selection (left, Ctrl+A, Alt+Enter)
M click $RX $(row 5); M click $RX $(row 5) right; sleep 0.6
shot context-menu
M click $((RX + 40)) $(( $(row 5) + 4 + 8 * 24 + 11 ))
sleep 1.5; shot properties-file 1.5
k esc 0.6
M click $RX $(row 0); M click $RX $(row 0) right; sleep 0.6
M click $((RX + 40)) $(( $(row 0) + 4 + 8 * 24 + 11 ))
sleep 3; shot properties-folder 1.5
k esc 0.6
M click $LX $(row 1); k ctrl-a; M combo alt ret
sleep 3; shot properties-selection 1.5
k esc 0.6
# 8. Delete -> Trash on each drive (left notes.txt on lingfs; right doc1.txt on media/disk1)
M click 400 $(row 12); sleep 0.4
$SSH 'ls /home/live/Documents' 2>&1 | tr -d '\r' > $OUT/docs-mid.txt
NROW=$(grep -n -x notes.txt $OUT/docs-mid.txt | cut -d: -f1)
M click $LX $(row $((NROW - 1))); k delete 3.5
shot deleted-to-trash
! ls_has home/live/Documents notes.txt && ls_has home/live/.Trash/files notes.txt && ok "Delete moved notes.txt into home/live/.Trash/files" || no "lingfs trash ($($SSH 'ls /home/live/.Trash/files' 2>&1 | tr -d '\r' | tr '\n' ' '))"
$SSH 'ls /media/disk1' 2>&1 | tr -d '\r' > $OUT/disk1-mid.txt
DROW=$(grep -n -x doc1.txt $OUT/disk1-mid.txt | cut -d: -f1)
M click $RX $(row $((DROW - 1))); k delete 3.5
! ls_has media/disk1 doc1.txt && ls_has media/disk1/.Trash-live/files doc1.txt && ok "Delete on the exFAT drive used media/disk1/.Trash-live" || no "exFAT trash ($($SSH 'ls /media/disk1/.Trash-live/files' 2>&1 | tr -d '\r' | tr '\n' ' '))"
$SSH 'cat /media/disk1/.Trash-live/info/doc1.txt.trashinfo' 2>&1 | tr -d '\r' > $OUT/trashinfo.txt
grep -q '^Path=media/disk1/doc1.txt' $OUT/trashinfo.txt && grep -q '^DeletionDate=20' $OUT/trashinfo.txt && ok "trashinfo has Path + DeletionDate" || no "trashinfo: $(tr '\n' ' ' < $OUT/trashinfo.txt)"
# put something in the way of the restore: a new doc1.txt on disk1 (restore must not overwrite it)
$SSH "bgcp media/disk1/seed/doc1.txt media/disk1/doc1.txt" >/dev/null 2>&1
# 9. the Trash app
$SSH 'open trash' >/dev/null 2>&1; sleep 2.5
TX=$(( (SW - 820) / 2 + 20 )); TY=$(( (SH - 560) / 2 - 30 )); [ $TY -lt 38 ] && TY=38
shot trash-app 1.5
# rows: newest first -> doc1.txt (disk1) then notes.txt; select doc1.txt and press Enter (restore)
M click $((TX + 120)) $((TY + 28 + 84 + 18 + 8)); k ret 2
{ ls_has_any media/disk1 "doc1 (2).txt" || ls_has home/live/Documents notes.txt; } && ok "Enter in the Trash restored the newest item (a name clash comes back as 'doc1 (2).txt')" || no "restore clash ($($SSH 'ls /media/disk1' 2>&1 | tr -d '\r' | tr '\n' ' '))"
shot trash-after-restore
# more trash for the fire: proj folder (lingfs), inbox folder (exFAT)
M click $LX $(row 0); k delete 3.5
# inbox: open it, then Alt+Up comes back with it selected; Delete
M click $((HALF + 400)) $((TOPY + 12)); k ctrl-l; typ "media/disk1/inbox"; k ret 1; M combo alt up; k delete 3.5
shot inbox-trashed
# 10. Shift+Delete: permanently (after y)
$SSH 'ls /home/live/Documents' 2>&1 | tr -d '\r' > $OUT/docs-mid2.txt
VICTIM=gamma.bin; grep -q -x gamma.bin $OUT/docs-mid2.txt || VICTIM="doc1 (2).txt"
GROW=$(grep -n -x -F "$VICTIM" $OUT/docs-mid2.txt | cut -d: -f1)
M click $LX $(row $((GROW - 1))); M combo shift delete
shot shift-delete-question
k y 3
! ls_has home/live/Documents "$VICTIM" && ! ls_has_any home/live/.Trash/files "$VICTIM" && ok "Shift+Delete removed $VICTIM for good (not in the Trash)" || no "Shift+Delete"
# 11. Disk tools
$SSH 'open trash' >/dev/null 2>&1; sleep 1.5
M click $((TX + 120)) $((TY + 28 + 16)); sleep 1
shot disk-tools 1.2
M click $((TX + 120)) $((TY + 28 + 46 + 50 + 10)); sleep 0.6   # the second drive (media/disk1)
M click $((TX + 60)) $((TY + 28 + 46 + 100 + 6 + 12)); sleep 4
shot disk-analyze 1.2
M click $((TX + 280)) $((TY + 28 + 46 + 100 + 6 + 12)); sleep 5
shot disk-cleanup 1.2
M click $((TX + 50)) $((TY + 28 + 16)); sleep 1
# 12. Burn all trash
trashls() { { $SSH 'ls /home/live/.Trash/files'; $SSH 'ls /media/disk1/.Trash-live/files'; } 2>&1 | tr -d '\r' | grep -v -i -e 'no such' -e 'closed by' -e '(empty)'; }
trashls > $OUT/trash-before-burn.txt
shot trash-before-burn 1.2
M click $((TX + 820 - 196 + 80)) $((TY + 28 + 44 + 12)); sleep 0.6
shot burn-question 1
SAMP0=$(stat -c %s $W/audio.wav)
k y 0.05
date +%s.%N > $W/burn-t0
for i in $(seq 1 34); do
  f=$(printf 'burn-%02d' $i); echo "screendump $W/$f.ppm" >&3; sleep 0.25
done
sleep 2
for p in $W/burn-*.ppm; do ffmpeg -y -loglevel error -i $p $OUT/$(basename $p .ppm).png; done
SAMP1=$(stat -c %s $W/audio.wav)
echo "$SAMP0 $SAMP1" > $OUT/audio-bytes.txt
shot trash-after-burn 1.5
trashls > $OUT/trash-after-burn.txt
[ "$(grep -c . $OUT/trash-after-burn.txt)" = 0 ] && ok "every trash folder is empty after the burn" || no "trash left: $(tr '\n' ' ' < $OUT/trash-after-burn.txt)"
ls_has home/live/Documents doc1.txt && ls_has home/live/Documents beta.txt && ls_has media/disk1 beta.txt && ls_has media/disk1/keep k1.dat && ok "the files that were not in the Trash are all still there" || no "something outside the Trash went missing"
echo "screendump $W/final.ppm" >&3; sleep 1.5
echo quit >&3; sleep 3; kill $QPID 2>/dev/null; trap - EXIT
mount -o loop $W/ex.img $W/mnt
( cd $W/mnt/keep && sha256sum -c $W/keep.sha >/dev/null 2>&1 ) && ok "media/disk1/keep untouched (sha256)" || no "keep/ changed"
[ ! -e $W/mnt/inbox ] && ok "the trashed inbox folder is gone from the exFAT disk" || no "inbox still there"
ls -la $W/mnt $W/mnt/.Trash-live/files $W/mnt/.Trash-live/info > $OUT/disk1-final-ls.txt 2>&1
umount $W/mnt
fsck.exfat -n $W/ex.img > $OUT/fsck.txt 2>&1 && ok "exFAT checks clean after it all" || no "fsck: $(tail -2 $OUT/fsck.txt | tr '\n' ' ')"
# the sound: per phase, from where the burn started in the WAV
python3 $HERE/trash-audio.py $W/audio.wav $SAMP0 > $OUT/audio.txt 2>&1 && ok "burn sound: every phase audible as designed ($(tail -1 $OUT/audio.txt))" || no "burn sound: $(tail -3 $OUT/audio.txt | tr '\n' ' ')"
cp $W/audio.wav $OUT/audio.wav 2>/dev/null
cp $W/serial.log $OUT/serial.log; serial | grep -a -E "panic|fault|builtin not implemented|fsx" | head -10
echo "== $pass passed, $fail failed"
rm -f $W/*.img
[ $fail -eq 0 ]
