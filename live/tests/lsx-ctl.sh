#!/usr/bin/env bash
# Drive the QEMU that lsx-boot.sh keeps running. Arguments are steps, run in order:
#   k:<key>[:<hold ms>]   sendkey (e.g. k:ret  k:ctrl-z  k:f7)
#   s:<seconds>           sleep
#   shot:<name>           screendump -> $OUT/<name>.png
#   ssh:<command>         run over SSH, output printed
#   log:<n>               the last n serial lines
#   m:home | m:<dx>:<dy> | m:click | m:dclick   the mouse over QMP (relative moves)
#   mark / log:+          remember the serial length / print what came after it
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${W:-/tmp/lsxtest}; PORT=${PORT:-2280}
OUT=${OUT:-$HERE/out/lsx}; mkdir -p "$OUT"
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
for step in "$@"; do
  case "$step" in
    k:*) IFS=: read -r _ key hold <<<"$step"
         if [ -n "${hold:-}" ]; then echo "sendkey $key $hold" >> $W/cmds; sleep $(awk "BEGIN{print $hold/1000+0.3}")
         else echo "sendkey $key" >> $W/cmds; sleep 0.35; fi ;;
    s:*) sleep "${step#s:}" ;;
    shot:*) n=${step#shot:}; rm -f $W/$n.ppm; echo "screendump $W/$n.ppm" >> $W/cmds
            for i in $(seq 1 40); do [ -s $W/$n.ppm ] && break; sleep 0.25; done; sleep 0.5
            ffmpeg -y -loglevel error -i $W/$n.ppm "$OUT/$n.png" && echo "shot $OUT/$n.png" ;;
    ssh:*) timeout 300 sshpass -e ssh -p $PORT $O live@127.0.0.1 "${step#ssh:}" 2>&1 | tr -d '\r' ;;
    m:*) IFS=: read -r _ a b <<<"$step"
         if [ -n "${b:-}" ]; then python3 $HERE/qmp-mouse.py $W/qmp move "$a" "$b" >/dev/null
         else python3 $HERE/qmp-mouse.py $W/qmp "$a" >/dev/null; fi; sleep 0.6 ;;
    mark) tr -d '\000\r' < $W/serial.log | wc -l > $W/mark ;;
    log:+) tr -d '\000\r' < $W/serial.log | tail -n +$(( $(cat $W/mark 2>/dev/null || echo 0) + 1 )) | tail -80 ;;
    log:*) tr -d '\000\r' < $W/serial.log | tail -n "${step#log:}" ;;
    *) echo "unknown step $step" ;;
  esac
done
