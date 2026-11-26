#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# x86-64 LingOS sshd end-to-end test (run under WSL Arch: qemu, grub-mkrescue,
# ffmpeg, sshpass, an OpenSSH client). Uses a stock `ssh`/`sftp`, so it proves
# interop, not just boot markers.
#  A  fresh disk: answer the first-boot "SSH at boot?" prompt with y, ssh in
#  B  reboot the same disk, press nothing for SSH: it must start by itself,
#     with the SAME host key
#  C  Settings > Network > "SSH at boot": toggle off (port 22 must close),
#     back on (it must open again), with screenshots of the indicator
#
#   KERNEL=<elf>  ACCEL=kvm|tcg  DISKSRC=<image to COPY>  PHASES=A  (all optional)
#
# Gotchas (each cost an hour once):
#  - The test disk must be > ~161 MiB: lingfs starts at sector 262144 (128 MiB)
#    and keeps two ~16 MiB slots. On a smaller image every lingfs write fails,
#    so "start at boot", host key and the live user all silently don't persist.
#  - The first-boot "Start the SSH server at boot?" prompt waits only ~30 s:
#    answer it right after the `net: DHCP lease` serial line.
#  - The guest screen is 1920x1080: the dock's Settings icon is near (670,1002).
#  - ssh exec output ends in CRLF; sftp -b (batch) can't take a password.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL=${KERNEL:-${LINGOS_ROOT}/dist/kernel/lingos-wm-x86_64}
OUT=${OUT:-$HERE/out}
W=/tmp/sshtest
PORT=2222
MON=5555
mkdir -p "$OUT"
rm -f "$OUT"/*
if [ "${REUSE:-0}" != 1 ]; then
  rm -rf $W; mkdir -p $W/iso/boot/grub
  cp "$KERNEL" $W/iso/boot/wm.elf || { echo "no kernel at $KERNEL"; exit 1; }
  printf 'set timeout=0\nmenuentry "Live" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
  grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
  if [ -n "${DISKSRC:-}" ]; then
    cp --sparse=always "$DISKSRC" $W/disk.img || { echo "cannot copy $DISKSRC"; exit 1; }   # a COPY: the original is never written to
  else
    # lingfs now starts at 128 MiB and keeps two ~16 MiB slots: it needs > 161 MiB
    truncate -s 256M $W/disk.img
  fi
fi

QPID=""
pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
serial() { tr -d '\000\r' < "$W/serial.log" 2>/dev/null; }
wait_for() { # pattern seconds
  local i
  for ((i = 0; i < $2; i++)); do
    serial | grep -a -q -E "$1" && return 0
    sleep 1
  done
  return 1
}
hmp() { echo "$1" >&3; sleep "${2:-0.4}"; }
shot() { hmp "screendump $W/$1.ppm" 1.2; ffmpeg -y -loglevel error -i "$W/$1.ppm" "$OUT/$1.png" 2>/dev/null; }

boot() { # label
  : > "$W/serial.log"
  qemu-system-x86_64 -accel ${ACCEL:-kvm} -cpu max -m 1G \
    -cdrom $W/t.iso -boot d \
    -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
    -serial file:$W/serial.log -display none -vga std \
    -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 \
    -monitor tcp:127.0.0.1:$MON,server,nowait >/dev/null 2>&1 &
  QPID=$!
  sleep 2
  exec 3<>/dev/tcp/127.0.0.1/$MON
  echo "[$1] qemu pid $QPID"
  wait_for 'wm: entering interactive loop' 90 || { bad "[$1] kernel never reached the desktop loop"; serial | tail -15; return 1; }
  sleep 3
  hmp "sendkey ret" 1   # locale picker
}
stop_vm() { hmp "quit" 1; exec 3>&-; wait $QPID 2>/dev/null; QPID=""; }

SSHO=(-p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
      -o PreferredAuthentications=password -o PubkeyAuthentication=no -o ConnectTimeout=10)
ssh_run() { timeout 25 sshpass -p live ssh "${SSHO[@]}" live@127.0.0.1 "$@" 2>&1 | tr -d '\r'; }
fingerprint() { ssh-keyscan -p $PORT -T 8 -t ed25519 127.0.0.1 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk '{print $2}'; }

echo "== A: fresh disk, answer the first-boot prompt =="
boot A || exit 1
# the prompt is drawn right after the DHCP line and only waits ~30s, so answer fast
wait_for 'net: DHCP lease' 60 || bad "A: no DHCP lease line"
sleep 1.5
shot A-prompt
hmp "sendkey y" 1
hmp "sendkey y" 1
if wait_for 'sshd: SSH server enabled -- listening on port 22' 40; then ok "A: sshd started after answering y"; else bad "A: no 'listening' line"; serial | tail -20; fi
sleep 3
OUTA=$(ssh_run 'whoami')
echo "  ssh whoami -> [$OUTA]"
echo "$OUTA" | grep -q '^live$' && ok "A: password login as live works, exec ran" || bad "A: login/exec failed"
FPA=$(fingerprint); echo "  host key A: $FPA"
[ -n "$FPA" ] && ok "A: host key offered" || bad "A: no host key"
# no -b: batch mode forbids password prompts, which sshpass answers
OUTSF=$(printf 'pwd\nls\nbye\n' | timeout 25 sshpass -p live sftp -P $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=no live@127.0.0.1 2>&1 | tr -d '\r')
echo "$OUTSF" | head -6 | sed 's/^/  sftp: /'
echo "$OUTSF" | grep -qi 'working directory\|sftp>\|home' && ok "A: sftp subsystem answers" || bad "A: sftp did not answer"
BADPW=$(timeout 25 sshpass -p wrongpassword ssh "${SSHO[@]}" -o NumberOfPasswordPrompts=1 live@127.0.0.1 'whoami' 2>&1; echo "rc=$?")
echo "$BADPW" | grep -q 'rc=0' && bad "A: WRONG password was accepted" || ok "A: wrong password rejected"
# keyboard-interactive (RFC 4256): the same login as a "Password:" prompt, which is how the
# "Verification code:" prompt of a two-factor account is asked
KBDO=(-p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
      -o PreferredAuthentications=keyboard-interactive -o PubkeyAuthentication=no -o ConnectTimeout=10)
KBD=$(timeout 25 sshpass -p live ssh "${KBDO[@]}" live@127.0.0.1 'whoami' 2>&1 | tr -d '\r')
echo "  keyboard-interactive whoami -> [$KBD]"
echo "$KBD" | grep -q '^live$' && ok "A: keyboard-interactive login works" || bad "A: keyboard-interactive login failed"
KBDBAD=$(timeout 25 sshpass -p wrongpassword ssh "${KBDO[@]}" -o NumberOfPasswordPrompts=1 live@127.0.0.1 'whoami' 2>&1; echo "rc=$?")
echo "$KBDBAD" | grep -q 'rc=0' && bad "A: WRONG password accepted by keyboard-interactive" || ok "A: keyboard-interactive rejects a wrong password"

# remote shell commands (sshcmds.rs), file modes, and the motd
SFTPO=(-P $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=no)
sftp_run() { printf '%s\nbye\n' "$1" | timeout 30 sshpass -p live sftp "${SFTPO[@]}" live@127.0.0.1 2>&1 | tr -d '\r'; }
echo v1 > $W/f1.txt; echo v2 > $W/f2.txt
ssh_run 'mkdir -p /home/live/t1' >/dev/null; R=$(ssh_run 'ls /home/live'); echo "  mkdir -> [$(echo $R | head -c 120)]"
echo "$R" | grep -q 't1' && ok "cmd: mkdir -p creates a folder" || bad "cmd: mkdir"
sftp_run "put $W/f1.txt /home/live/t1/a.txt" >/dev/null
R=$(ssh_run 'cat /home/live/t1/a.txt'); echo "  cat -> [$R]"
echo "$R" | grep -q '^v1$' && ok "cmd: cat shows an uploaded file" || bad "cmd: cat"
R=$(ssh_run 'ls -l /home/live/t1'); echo "  ls -l -> [$R]"
echo "$R" | grep -q 'a.txt' && ok "cmd: ls -l lists it" || bad "cmd: ls -l"
ssh_run 'chmod 444 /home/live/t1/a.txt' >/dev/null
R=$(ssh_run 'stat /home/live/t1/a.txt'); echo "  stat -> [$R]"
echo "$R" | grep -q '444\|r--r--r--' && ok "cmd: chmod 444 recorded" || bad "cmd: chmod/stat"
R=$(sftp_run "put $W/f2.txt /home/live/t1/a.txt"); echo "  put over 444 -> [$R]" | head -3
R=$(ssh_run 'cat /home/live/t1/a.txt')
echo "$R" | grep -q '^v1$' && ok "sftp: overwrite of a 444 file refused" || bad "sftp: 444 file was overwritten ($R)"
sftp_run "chmod 644 /home/live/t1/a.txt" >/dev/null
sftp_run "put $W/f2.txt /home/live/t1/a.txt" >/dev/null
R=$(ssh_run 'cat /home/live/t1/a.txt')
echo "$R" | grep -q '^v2$' && ok "sftp: chmod 644 then overwrite works" || bad "sftp: overwrite after chmod 644 failed ($R)"
sftp_run "rename /home/live/t1 /home/live/t2" >/dev/null
R=$(ssh_run 'ls /home/live/t2')
echo "$R" | grep -q 'a.txt' && ok "sftp: directory rename" || bad "sftp: dir rename ($R)"
ssh_run 'rm -r /home/live/t2' >/dev/null; R=$(ssh_run 'ls /home/live')
echo "$R" | grep -q 't2' && bad "cmd: rm -r left the folder" || ok "cmd: rm -r removes a folder"
R=$(ssh_run 'info'); echo "$R" | head -4 | sed 's/^/  info: /'
echo "$R" | grep -qi 'cpu\|memory\|kernel\|uptime' && ok "cmd: info prints machine details" || bad "cmd: info"
printf 'Welcome to the test box\nline two\n' > $W/motd.txt
sftp_run "put $W/motd.txt /home/live/motd.txt" >/dev/null
R=$(ssh_run 'motd set /home/live/motd.txt'); echo "  motd set -> [$R]"
R=$(ssh_run 'motd'); echo "$R" | grep -q 'Welcome to the test box' && ok "motd: set then show" || bad "motd: show ($R)"
R=$(printf 'exit\n' | timeout 25 sshpass -p live ssh "${SSHO[@]}" -tt live@127.0.0.1 2>&1 | tr -d '\r')
echo "$R" | grep -q 'Welcome to the test box' && ok "motd: shown at shell login" || bad "motd: not shown at login"
ssh_run 'motd clear' >/dev/null
R=$(ssh_run 'motd'); echo "$R" | grep -q 'Welcome to the test box' && bad "motd: clear did not clear" || ok "motd: clear removes it"

# two-factor over SSH: seed the account's twofa record through SFTP (it is a plain lingfs file), then
# log in with a stock OpenSSH client answering BOTH prompts. SSH_ASKPASS gets each prompt as $1.
SECRET=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP
printf 'state:on\nsecret:%s\n' $SECRET > $W/twofa-live
printf 'put %s /twofa/live\nbye\n' $W/twofa-live | timeout 25 sshpass -p live sftp -P $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=no live@127.0.0.1 >/dev/null 2>&1
totp() { python3 -c "import hmac,hashlib,struct,base64,time,sys; k=base64.b32decode('$SECRET'); c=int(time.time())//30+int(sys.argv[1]); h=hmac.new(k,struct.pack('>Q',c),hashlib.sha1).digest(); o=h[19]&15; print('%06d'%((struct.unpack('>I',h[o:o+4])[0]&0x7fffffff)%1000000))" "$1"; }
printf '#!/bin/sh\ncase "$1" in *erification*) cat %s/code ;; *) echo live ;; esac\n' $W > $W/askpass.sh; chmod +x $W/askpass.sh
kb2() { SSH_ASKPASS=$W/askpass.sh SSH_ASKPASS_REQUIRE=force timeout 40 setsid ssh "${KBDO[@]}" -o NumberOfPasswordPrompts=1 live@127.0.0.1 "$@" 2>&1 < /dev/null | tr -d '\r'; }
P2F=$(timeout 25 sshpass -p live ssh "${SSHO[@]}" -o NumberOfPasswordPrompts=1 live@127.0.0.1 'whoami' 2>&1; echo "rc=$?")
echo "$P2F" | grep -q 'rc=0' && bad "2FA: the password alone was accepted" || ok "2FA: the password alone is refused"
totp -1 > $W/code
R=$(kb2 whoami); echo "  right code -> [$R]"
echo "$R" | grep -q '^live$' && ok "2FA: password then the right code logs in" || bad "2FA: the right code did not log in"
echo 000000 > $W/code
R=$(kb2 whoami); echo "  wrong code -> [$R]"
echo "$R" | grep -q '^live$' && bad "2FA: a WRONG code was accepted" || ok "2FA: a wrong code is refused"
R=$(printf 'live%s' "$(totp 0)" | { read -r pwc; timeout 25 sshpass -p "$pwc" ssh "${SSHO[@]}" -o NumberOfPasswordPrompts=1 live@127.0.0.1 whoami 2>&1 | tr -d '\r'; })
echo "  password+code -> [$R]"
echo "$R" | grep -q '^live$' && ok "2FA: password with the code right after it still logs in" || bad "2FA: password+code did not log in"
for i in 1 2 3 4 5; do echo 00000$i > $W/code; kb2 whoami >/dev/null; done
totp 1 > $W/code
R=$(kb2 whoami); echo "  right code after 5 wrong ones -> [$R]"
echo "$R" | grep -q '^live$' && bad "2FA: not throttled after five wrong codes" || ok "2FA: codes are refused for a while after five wrong ones"
serial | grep -a -E 'twofa:' | sed 's/^/  serial: /' | head -5
serial | grep -a -E 'services:|lingfs' | sed 's/^/  serial: /'
stop_vm
[ "${PHASES:-ABC}" = "A" ] && { echo "== $pass passed, $fail failed (phase A only) =="; exit $fail; }

echo "== B: reboot same disk, press nothing for SSH =="
boot B || exit 1
if wait_for 'sshd: SSH server enabled -- listening on port 22' 40; then ok "B: sshd came up on its own at boot"; else bad "B: sshd did NOT start at boot"; serial | grep -a -i -E 'services|sshd' | tail; fi
serial | grep -a -E 'services:' | sed 's/^/  serial: /'
sleep 3
OUTB=$(ssh_run 'whoami')
echo "$OUTB" | grep -q '^live$' && ok "B: login after reboot" || bad "B: login after reboot failed: $OUTB"
FPB=$(fingerprint); echo "  host key B: $FPB"
[ -n "$FPA" ] && [ "$FPA" = "$FPB" ] && ok "B: host key identical across reboots" || bad "B: host key CHANGED ($FPA -> $FPB)"

echo "== C: Settings toggle =="
# dock Settings icon: the 1920x1080 guest has it near (670,1002). Park the
# pointer in the top-left corner first, then move 1:1 PS/2 deltas to it.
for i in 1 2 3 4 5 6; do hmp "mouse_move -500 -500" 0.2; done
for i in 1 2 3 4; do hmp "mouse_move 167 250" 0.3; done
sleep 1; hmp "mouse_button 1" 0.3; hmp "mouse_button 0" 2
shot C0-settings
hmp "sendkey tab" 1          # General -> Network
hmp "sendkey down" 0.5
hmp "sendkey down" 0.8       # row 2: SSH at boot
shot C1-net-on
ssh_run 'whoami' | grep -q '^live$' && ok "C: reachable before the toggle" || bad "C: not reachable before toggle"
hmp "sendkey right" 2        # toggle OFF
shot C2-net-off
sleep 3
ROFF=$(timeout 15 sshpass -p live ssh "${SSHO[@]}" live@127.0.0.1 'whoami' 2>&1 | tr -d '\r'; echo "rc=${PIPESTATUS[0]}")
echo "  after OFF -> $(echo "$ROFF" | tr '\n' ' ')"
echo "$ROFF" | grep -q 'rc=0' && bad "C: still reachable after switching SSH off" || ok "C: port 22 closed after switching off"
hmp "sendkey right" 2        # toggle ON
shot C3-net-on-again
sleep 4
RON=$(ssh_run 'whoami')
echo "  after ON -> [$RON]"
echo "$RON" | grep -q '^live$' && ok "C: reachable again after switching on" || bad "C: not reachable after switching back on"
FPC=$(fingerprint)
[ "$FPC" = "$FPA" ] && ok "C: host key still identical" || bad "C: host key changed ($FPA -> $FPC)"
serial | grep -a -i -E 'panic|exception|double fault' | head -3 | sed 's/^/  SERIAL-ERROR: /'
serial | grep -a -i -E 'panic|exception|double fault' -q && bad "kernel reported a panic/exception" || ok "no kernel panic or exception"
stop_vm
echo "== $pass passed, $fail failed =="
cp $W/serial.log "$OUT/serial-last.log" 2>/dev/null
exit $fail
