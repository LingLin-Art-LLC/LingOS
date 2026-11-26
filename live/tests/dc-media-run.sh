#!/usr/bin/env bash
# The checks, once dc-media-boot.sh says READY (screenshots in live/tests/out/dcmedia):
#   wsl.exe -d Arch -- bash live/tests/dc-media-run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
C="bash $HERE/dc-media-ctl.sh"
W=/tmp/dctest
$C "ssh:open horizon" s:12 "go:about:apps" s:4 shot:01-apps
$C "go:about:discord/fixture/media/disk1/dcfx/fx.json" s:20 shot:02-general
echo "== emoji picker, a pick, sent"
$C "go:about:discord/emo" s:4 shot:03-picker "go:about:discord/emo/u/1f600" s:3 "go:about:discord/emo/u/1f44d" s:3 k:ret s:4 shot:04-sent-emoji
echo "== inline sound: other people's (http) and ours (local)"
$C mark amark "go:about:discord/au/2/play" s:2 shot:05-mp3-playing s:4 acheck:440
$C amark "go:about:discord/au/0/play" s:5 acheck:523
$C amark "go:about:discord/au/1/play" s:5 acheck:659
$C amark "go:about:discord/au/3/play" s:5 acheck:587
$C "go:about:discord/au/4/play" s:5 shot:06-after-play log:+
echo "== upload"
rm -f $W/uploads.log $W/uploaded.bin
$C mark "go:about:discord/attach" s:3 k:down k:down k:down s:1 shot:07-dialog k:ret s:10 shot:08-uploaded log:+
cat $W/uploads.log; cmp $W/uploaded.bin $W/fat/up.wav && echo "UPLOAD BYTES MATCH"
$C amark "go:about:discord/au/5/play" s:5 acheck:880 shot:09-upload-played
echo "== DMs with presence"
$C "go:about:discord/g/@me" s:5 shot:10-dms
echo "== light theme"
$C "go:about:apps/theme/light" s:3 shot:11-apps-light "go:about:discord/c/300000000000000002" s:6 shot:12-discord-light "go:about:apps/theme/dark" s:3
echo "== chime while Horizon is parked behind another app"
$C "go:about:discord/c/300000000000000002" s:4 mark amark "go:about:discord/fixture-later" s:2 "ssh:open files" s:22 shot:13-parked log:+
$C acheck:1046.5
tr -d '\000\r' < $W/serial.log | tail -n +$(( $(cat $W/mark) + 1 )) | grep -a -c "hxmedia\] chime"
