#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingOS x86 end to end: SSH logins with a security key on the client, approved
# at the LingOS desktop. Run in WSL Arch. Needs a kernel built with
# LINGOS_SSHKEY_TEST_TOUCH=1 (QEMU has no FIDO key: the approving touch is
# simulated) and /tmp/skd: OpenSSH's regress sk-dummy.so (a software FIDO key)
# built from the openssh-<ssh -V version> tarball (./configure
# --with-security-key-builtin=no; make; make regress/misc/sk-dummy/sk-dummy.so),
# a copy sk-dummy-count.so whose counter is time(NULL) instead of 0x12345678,
# the ssh-sk-helper from that build (Arch's needs libfido2), and the keys
# id_ecdsa_sk / id_ed25519_sk made with: ssh-keygen -t ecdsa-sk -w sk-dummy.so
#   KDIR=<dist dir>   OUT=<dir for screenshots + logs>
set -uo pipefail
KDIR=${KDIR:-${LINGOS_ROOT}/dist-sshkey}
OUT=${OUT:-$(cd "$(dirname "$0")" && pwd)/out/sshkey}
mkdir -p "$OUT"; rm -f "$OUT"/*
W=/tmp/sshkey-e2e; rm -rf $W; mkdir -p $W/iso/boot/grub
cp $KDIR/kernel/lingos-wm-x86_64 $W/iso/boot/wm.elf || exit 1
printf 'set timeout=0\nmenuentry "LingOS" {\n multiboot2 /boot/wm.elf\n boot\n}\n' > $W/iso/boot/grub/grub.cfg
grub-mkrescue -o $W/t.iso $W/iso >/dev/null 2>&1 || { echo "grub-mkrescue failed"; exit 1; }
truncate -s 1G $W/disk.img
PORT=2224
SKD=/tmp/skd
export SSH_SK_HELPER=$SKD/openssh-10.3p1/ssh-sk-helper

pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
serial() { tr -d '\000\r' < $W/serial.log 2>/dev/null; }
count() { serial | grep -a -c -E "$1"; }
wait_for() { local i; for ((i = 0; i < $2 * 10; i++)); do serial | grep -a -q -E "$1" && return 0; sleep 0.1; done; return 1; }
wait_n() { # pattern n seconds: until the pattern has appeared n times
  local i; for ((i = 0; i < $3 * 10; i++)); do [ "$(count "$1")" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }

mkfifo $W/mon.in $W/mon.out; cat $W/mon.out > /dev/null &
qemu-system-x86_64 -cdrom $W/t.iso -drive file=$W/disk.img,format=raw,if=ide,index=0,cache=writethrough \
  -serial file:$W/serial.log -display none -monitor pipe:$W/mon -m 4G -smp 4 -enable-kvm -cpu host -vga std \
  -qmp unix:$W/qmp.sock,server,nowait \
  -nic user,model=e1000,hostfwd=tcp:127.0.0.1:$PORT-:22 >/dev/null 2>&1 &
QPID=$!
exec 3>$W/mon.in
k() { echo "sendkey $1" >&3; sleep ${2:-0.4}; }
shot() { echo "screendump $W/$1.ppm" >&3; sleep 1.5; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/$1.png"; }
finish() { echo quit >&3; sleep 1; kill $QPID 2>/dev/null; cp $W/serial.log "$OUT/serial.log"; echo "== $pass passed, $fail failed =="; exit $fail; }

wait_for '^audio:' 60; sleep 4; k ret 1
wait_for 'net: DHCP lease' 60; k y 1
wait_for 'wm: entering interactive loop' 90 || { bad "no desktop"; finish; }
sleep 2; k l; k i; k v; k e; k ret 1
wait_for 'keyring: (created|unlocked) for live' 30; sleep 6

SO=(-p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10)
pw() { SSHPASS=live timeout 30 sshpass -e ssh "${SO[@]}" -o PreferredAuthentications=keyboard-interactive,password -o PubkeyAuthentication=no live@127.0.0.1 "$@" 2>&1 | tr -d '\r'; }
# pk <identity file> <provider .so> <command...>: publickey only, no password fallback
pk() { local id=$1 prov=$2; shift 2
  timeout 150 ssh "${SO[@]}" -o BatchMode=yes -o IdentitiesOnly=yes -o PreferredAuthentications=publickey \
    -o SecurityKeyProvider=$prov -i $id live@127.0.0.1 "$@" 2>&1 | tr -d '\r'; }
for i in $(seq 1 20); do pw pwd >/dev/null 2>&1 && break; sleep 2; done

echo "== password login and ssh-keys =="
R=$(pw 'ssh-keys'); echo "$R" | sed 's/^/  | /'
echo "$R" | grep -q 'SSH keys approved for live: 0' && ok "ssh-keys lists none at first" || bad "ssh-keys output"
echo "$R" | grep -q 'TEST BUILD' && ok "the test build says so in ssh-keys" || bad "no TEST BUILD note"
R=$(pw 'ssh-keys add'); echo "$R" | grep -q 'not added here' && ok "ssh-keys add refuses (touch at the PC only)" || bad "ssh-keys add: $R"

echo "== a plain (non-security) key file is not taken =="
rm -f $W/id_plain*; ssh-keygen -q -t ed25519 -N '' -f $W/id_plain
R=$(timeout 30 ssh "${SO[@]}" -o BatchMode=yes -o IdentitiesOnly=yes -o PreferredAuthentications=publickey -i $W/id_plain live@127.0.0.1 whoami 2>&1 | tr -d '\r'; echo "rc=${PIPESTATUS[0]}")
echo "$R" | tail -2 | sed 's/^/  | /'
echo "$R" | grep -q '^live$' && bad "a plain ed25519 key logged in" || ok "a plain ed25519 key is refused"
wait_for 'ssh-ed25519 is not a security key' 5 && ok "serial: plain key named as not a security key" || bad "no serial note for the plain key"

echo "== ecdsa-sk, first login: waits, Allow (Enter) at the desktop =="
N0=$(count 'sshkeys: approval asked')
( pk $SKD/id_ecdsa_sk $SKD/sk-dummy-count.so whoami > $W/t1.out; echo "rc=$?" >> $W/t1.out ) &
SP=$!
wait_n 'sshkeys: approval asked' $((N0 + 1)) 30 && ok "the login asked the desktop" || bad "no approval request"
sleep 1; shot approve-1
sleep 2; shot approve-2
cmp -s $W/approve-1.ppm $W/approve-2.ppm && bad "screen did not change while the login waited (frozen?)" || ok "desktop kept drawing while the login waited"
k ret 0.3
wait $SP
cat $W/t1.out | sed 's/^/  | /'
grep -q '^live$' $W/t1.out && ok "ecdsa-sk login after Allow + simulated touch" || bad "ecdsa-sk login failed"
grep -q 'Waiting for approval on the LingOS PC' $W/t1.out && ok "the client printed the waiting banner" || bad "no waiting banner"
grep -q 'Approved at the LingOS PC' $W/t1.out && ok "the client printed the approved banner" || bad "no approved banner"
wait_for 'security-key auth OK for live \(ecdsa-sk' 5 && ok "serial: security-key auth OK" || bad "no auth OK line"
wait_for 'simulated security-key touch' 1 && ok "serial: the touch was the simulated one" || bad "no simulated-touch line"

echo "== the same key again: no approval =="
N1=$(count 'sshkeys: approval asked')
T0=$(date +%s.%N)
R=$(pk $SKD/id_ecdsa_sk $SKD/sk-dummy-count.so whoami); echo "$R" | sed 's/^/  | /'
T1=$(date +%s.%N)
echo "$R" | grep -q '^live$' && ok "second login with the approved key" || bad "second login failed"
[ "$(count 'sshkeys: approval asked')" = "$N1" ] && ok "no new approval asked ($(python3 -c "print(round($T1-$T0,1))") s)" || bad "it asked again"

echo "== a replayed / cloned counter is refused =="
# the stock sk-dummy always signs counter 0x12345678, below the time-based one stored
R=$(pk $SKD/id_ecdsa_sk $SKD/sk-dummy.so whoami); echo "$R" | tail -3 | sed 's/^/  | /'
echo "$R" | grep -q '^live$' && bad "a lower counter was accepted" || ok "a lower counter is refused"
wait_for 'counter went back' 5 && ok "serial: counter went back" || bad "no counter line"

echo "== ed25519-sk signing without asking first (no .pub file) =="
mkdir -p $W/nopub; cp $SKD/id_ed25519_sk $W/nopub/key
N2=$(count 'sshkeys: approval asked')
( pk $W/nopub/key $SKD/sk-dummy-count.so whoami > $W/t2.out; echo "rc=$?" >> $W/t2.out ) &
SP=$!
wait_n 'sshkeys: approval asked' $((N2 + 1)) 30 && ok "signed-first login asked the desktop" || bad "no request for the signed-first login"
sleep 1; shot approve-ed25519
k ret 0.3
wait $SP
cat $W/t2.out | sed 's/^/  | /'
grep -q '^live$' $W/t2.out && ok "ed25519-sk signed-first login after Allow" || bad "ed25519-sk login failed"

echo "== a third key: Deny (Esc), then the cooldown =="
rm -f $W/id3*; ssh-keygen -q -t ecdsa-sk -w $SKD/sk-dummy-count.so -N '' -f $W/id3
N3=$(count 'sshkeys: approval asked')
( pk $W/id3 $SKD/sk-dummy-count.so whoami > $W/t3.out; echo "rc=$?" >> $W/t3.out ) &
SP=$!
wait_n 'sshkeys: approval asked' $((N3 + 1)) 30 || bad "no request for the third key"
sleep 1; k esc 0.3
wait $SP
cat $W/t3.out | sed 's/^/  | /'
grep -q '^live$' $W/t3.out && bad "a DENIED key logged in" || ok "denied key does not log in"
grep -q 'Denied at the LingOS PC' $W/t3.out && ok "the client printed Denied" || bad "no Denied banner"
R=$(pk $W/id3 $SKD/sk-dummy-count.so whoami); echo "$R" | tail -3 | sed 's/^/  | /'
echo "$R" | grep -q 'just denied' && ok "a retry right after a Deny is refused (cooldown)" || bad "no cooldown"
[ "$(count 'sshkeys: approval asked')" = "$((N3 + 1))" ] && ok "the retry raised no new box" || bad "the retry raised a box"

echo "== ssh-keys over a security-key login =="
R=$(pk $SKD/id_ed25519_sk $SKD/sk-dummy-count.so ssh-keys); echo "$R" | sed 's/^/  | /'
echo "$R" | grep -q 'SSH keys approved for live: 2' && ok "two keys listed" || bad "ssh-keys count"
echo "$R" | grep -q '10.0.2.2 on ' && ok "label says where from and when" || bad "no label"
FP=$(ssh-keygen -lf $SKD/id_ecdsa_sk.pub | awk '{print $2}')
echo "$R" | grep -q "$FP" && ok "fingerprint matches ssh-keygen -lf ($FP)" || bad "fingerprint mismatch"

echo "== the Settings page =="
pw 'open keys' >/dev/null; sleep 2; shot settings-keys
python3 ${LINGOS_ROOT}/live/tests/qmp-mouse.py $W/qmp.sock home >/dev/null 2>&1
python3 ${LINGOS_ROOT}/live/tests/qmp-mouse.py $W/qmp.sock move 835 614 >/dev/null 2>&1; sleep 0.5
python3 ${LINGOS_ROOT}/live/tests/qmp-mouse.py $W/qmp.sock click >/dev/null 2>&1; sleep 1.5
shot settings-ssh-list

echo "== remove over SSH, then the key needs approving again =="
R=$(pk $SKD/id_ed25519_sk $SKD/sk-dummy-count.so "ssh-keys remove ${FP#SHA256:}"); echo "$R" | sed 's/^/  | /'
echo "$R" | grep -q "removed $FP" && ok "ssh-keys remove <fingerprint>" || bad "remove failed"
sleep 61   # the Deny cooldown above is per account
N4=$(count 'sshkeys: approval asked')
( pk $SKD/id_ecdsa_sk $SKD/sk-dummy-count.so whoami > $W/t4.out; echo "rc=$?" >> $W/t4.out ) &
SP=$!
wait_n 'sshkeys: approval asked' $((N4 + 1)) 30 && ok "a removed key asks again" || bad "removed key did not ask"
sleep 1; k esc 0.3; wait $SP
grep -q '^live$' $W/t4.out && bad "removed + denied key logged in" || ok "removed key stays out when denied"

echo "== password + other paths still work =="
R=$(pw whoami); echo "$R" | grep -q '^live$' && ok "password login still works" || bad "password login broke: $R"
serial | grep -a -i -E 'panic|exception|double fault' -q && bad "kernel panic/exception" || ok "no kernel panic or exception"
serial | grep -a -E 'sshkeys:|sshd: (security|publickey|approval|the client)' | sed 's/^/  serial: /'
finish
