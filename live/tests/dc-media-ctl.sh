#!/usr/bin/env bash
# Drive the QEMU that dc-media-boot.sh keeps running. Steps, in order:
#   k:<key>          sendkey            t:<text>   type text (a-z 0-9 / . : - _ and spaces)
#   s:<seconds>      sleep              shot:<name> screendump -> live/tests/out/dcmedia/<name>.png
#   ssh:<command>    over SSH           log:<n> / mark / log:+   serial lines
#   go:<address>     Ctrl+L, the address, Enter (in Horizon)
#   m:home | m:<dx>:<dy> | m:click     the mouse over QMP
#   amark            remember the audio capture's length (acheck:<Hz> looks only after it)
#   acheck:<Hz>      is that tone in the capture since amark?
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$HERE/out/dcmedia; mkdir -p "$OUT"
W=/tmp/dctest; PORT=2260
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
key() { echo "sendkey $1" >> $W/cmds; sleep ${2:-0.15}; }
typ() {
  local s="$1" i c
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      ' ') key spc ;; '/') key slash ;; '.') key dot ;; '-') key minus ;; '_') key shift-minus ;;
      ':') key shift-semicolon ;; '@') key shift-2 ;;
      [A-Z]) key "shift-$(printf '%s' "$c" | tr 'A-Z' 'a-z')" ;;
      *) key "$c" ;;
    esac
  done
}
for step in "$@"; do
  case "$step" in
    k:*) key "${step#k:}" 0.4 ;;
    t:*) typ "${step#t:}" ;;
    go:*) key ctrl-l 0.6; typ "${step#go:}"; key ret 0.5 ;;
    s:*) sleep "${step#s:}" ;;
    shot:*) n=${step#shot:}; rm -f $W/$n.ppm; echo "screendump $W/$n.ppm" >> $W/cmds
            for i in $(seq 1 40); do [ -s $W/$n.ppm ] && break; sleep 0.25; done; sleep 0.5
            ffmpeg -y -loglevel error -i $W/$n.ppm "$OUT/$n.png" && echo "shot $OUT/$n.png" ;;
    ssh:*) timeout 120 sshpass -e ssh -p $PORT $O live@127.0.0.1 "${step#ssh:}" 2>&1 | tr -d '\r' ;;
    m:*) IFS=: read -r _ a b <<<"$step"
         if [ -n "${b:-}" ]; then python3 $HERE/qmp-mouse.py $W/qmp move "$a" "$b" >/dev/null
         else python3 $HERE/qmp-mouse.py $W/qmp "$a" >/dev/null; fi; sleep 0.6 ;;
    mark) tr -d '\000\r' < $W/serial.log | wc -l > $W/mark ;;
    log:+) tr -d '\000\r' < $W/serial.log | tail -n +$(( $(cat $W/mark 2>/dev/null || echo 0) + 1 )) | tail -80 ;;
    log:*) tr -d '\000\r' < $W/serial.log | tail -n "${step#log:}" ;;
    amark) stat -c %s $W/audio.wav > $W/amark ;;
    acheck:*) python3 $HERE/dc-media-check.py $W/audio.wav "$(cat $W/amark 2>/dev/null || echo 44)" "${step#acheck:}" ;;
    *) echo "unknown step $step" ;;
  esac
done
