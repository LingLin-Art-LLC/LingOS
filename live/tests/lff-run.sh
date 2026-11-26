#!/usr/bin/env bash
# shot-lingforfun.sh with the asset disk + a filtered serial log
bash "$(dirname "$0")/shot-lingforfun.sh" "${1:-16}" ~/lff-disk1.img >/dev/null
tr -d '\000\r' < /tmp/x86lff/serial.log | grep -aiE 'media|ata:|display:|app:|panic|exception|not implemented' | awk '!seen[$0]++' | head -40
