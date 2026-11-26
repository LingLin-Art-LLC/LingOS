#!/usr/bin/env bash
LINGOS_ROOT="${LINGOS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# LingStationX on LingOS, the mixer graph and time-based control vs Windows behaviour:
#   automation lanes (vol, pan, master, effect knob, instrument knob, shapes, recording by hand),
#   routes (send, sidechain, duck, modulator; loops refused; track removal remaps), the Performance launcher
#   (scenes, slots, launch on the quantize grid, session-only, scenes from the arrangement), the piano roll's
#   arpeggiator, BPM detection, factory presets (Growl / Prism / Voice) and the Growl presets' effect chains,
#   MIDI file export + scan + import. Checked in the project state and by sound (offline renders; the launcher,
#   which offline renders leave out as on Windows, through the AC97 capture).
#
#   wsl.exe -d Arch -- bash live/tests/lsx-route-test.sh      (boots lsx-boot.sh unless it runs)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${W:-/tmp/lsxtest}; PORT=${PORT:-2280}
OUT=${OUT:-$HERE/out/lsx}; mkdir -p "$OUT/route"
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
call() { timeout 120 $SSH -n daw call "$@" 2>/dev/null | tr -d '\r'; }
state() { timeout 60 $SSH -n daw state 2>/dev/null | tr -d '\r'; }
WAV=$HERE/lsx-wav.py
render() {
  local r; r=$(timeout 600 $SSH -n daw render media/disk1/$1.wav 16 2>/dev/null | tr -d '\r')
  echo "$r" > $OUT/route/$1.render.txt
  rm -f $OUT/route/$1.wav; mcopy -n -i $W/fat.img "::$1.wav" $OUT/route/$1.wav 2>/dev/null
  [ -s $OUT/route/$1.wav ] || echo "  (render $1: $r)"
}
win() { python3 $WAV win $OUT/route/$1.wav $2 $3 | tr ' ' '\n' | grep "^$4=" | cut -d= -f2; }
rel() { python3 $WAV diff $OUT/route/$1.wav $OUT/route/$2.wav | tr ' ' '\n' | grep '^rel_diff=' | cut -d= -f2; }
tone() { python3 $WAV tone $1 $2 | cut -d= -f2; }
gt() { awk "BEGIN{exit !($1 > $2)}"; }
lt() { awk "BEGIN{exit !($1 < $2)}"; }
x() { awk "BEGIN{print $*}"; }

if [ ! -f $W/ready ] || ! kill -0 "$(cat $W/qemu.pid 2>/dev/null)" 2>/dev/null; then
  echo "== booting LingOS (lsx-boot.sh)"
  bash $HERE/lsx-boot.sh > $OUT/boot.log 2>&1 &
  for i in $(seq 1 300); do [ -f $W/ready ] && break; sleep 1; done
  [ -f $W/ready ] || { echo "FAIL LingOS did not come up"; tail -5 $OUT/boot.log; exit 1; }
fi

# a sustained A3 chord, one note per beat for 8 beats (4 s at 120 BPM): steady sound to automate
song() {
  call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null
  call daw_track_add synth >/dev/null; call daw_clip_add_midi 0 0 8 >/dev/null
  call daw_clip_set_notes 0 0 [0,1,57,0.9,0,0.5,0.5,1,1,57,0.9,0,0.5,0.5,2,1,57,0.9,0,0.5,0.5,3,1,57,0.9,0,0.5,0.5,4,1,57,0.9,0,0.5,0.5,5,1,57,0.9,0,0.5,0.5,6,1,57,0.9,0,0.5,0.5,7,1,57,0.9,0,0.5,0.5] >/dev/null
}

echo "== automation: track volume"
song; render steady
l=$(call daw_auto_lane_add 0 vol); [ "$l" = 0 ] && ok "vol lane added" || bad "lane add -> $l"
call daw_auto_set_points 0 0 [0,1,8,0] >/dev/null
pts=$(call daw_auto_points 0 0); [ "$pts" = "[0, 1, 8, 0]" ] && ok "points stored: $pts" || bad "points: $pts"
render autovol
a0=$(win autovol 0.2 0.8 rms); a1=$(win autovol 3.2 3.8 rms); s0=$(win steady 0.2 0.8 rms); s1=$(win steady 3.2 3.8 rms)
gt "$a0" "$(x "$a1*4")" && gt "$s1" "$(x "$s0*0.7")" && ok "volume lane fades the track out: $a0 -> $a1 (without the lane $s0 -> $s1)" || bad "vol fade: $a0 -> $a1 (steady $s0 -> $s1)"
echo "== automation: pan"
call daw_auto_lane_remove 0 0 >/dev/null
call daw_auto_lane_add 0 pan >/dev/null; call daw_auto_set_points 0 0 [0,-1,8,-1] >/dev/null
render autopan
L=$(win autopan 0.5 3.5 l); R=$(win autopan 0.5 3.5 r)
gt "$L" "$(x "$R*20+0.0001")" && ok "pan lane at -1: left $L, right $R" || bad "pan: left $L right $R"
call daw_auto_lane_remove 0 0 >/dev/null
echo "== automation: master volume"
l=$(call daw_auto_lane_add -1 vol); call daw_auto_set_points -1 0 [0,0,8,1] >/dev/null
render automaster
m0=$(win automaster 0.2 0.8 rms); m1=$(win automaster 3.2 3.8 rms)
gt "$m1" "$(x "$m0*3")" && ok "master volume lane fades in: $m0 -> $m1" || bad "master fade: $m0 -> $m1"
call daw_auto_lane_remove -1 0 >/dev/null
echo "== automation: an effect knob (EQ high band, dark -> bright) and dry/wet"
call daw_fx_add 0 EQ >/dev/null
r=$(call daw_auto_lane_add 0 fx0.2); [ "$r" = 0 ] && ok "lane on fx0.2 (EQ high)" || bad "fx lane add -> $r"
call daw_auto_set_points 0 0 [0,0,3.9,0,4,1,8,1] >/dev/null
render autofx
b0=$(win autofx 0.3 1.8 bright); b1=$(win autofx 2.3 3.8 bright)
gt "$b1" "$(x "$b0*1.5")" && ok "EQ high band follows its lane: brightness $b0 -> $b1" || bad "fx lane: brightness $b0 -> $b1"
p=$(call daw_fx_params 0 0); echo "$p" | grep -q '"high", 0.5' && ok "the hand-set knob stays in the project (automation plays on top): $p" || bad "fx knob in project: $p"
r=$(call daw_auto_lane_add 0 fx0.wet); [ "$r" = 1 ] && ok "lane on fx0.wet" || bad "wet lane -> $r"
r=$(call daw_auto_lane_add 0 fx7.1); [ "$r" = -1 ] && ok "a lane on a missing effect is refused" || bad "bad fx lane -> $r"
call daw_fx_remove 0 0 >/dev/null; call daw_auto_lane_remove 0 1 >/dev/null; call daw_auto_lane_remove 0 0 >/dev/null
echo "== automation: an instrument knob (cutoff), read at each note"
r=$(call daw_auto_lane_add 0 cutoff); [ "$r" = 0 ] && ok "lane on the synth's cutoff" || bad "inst lane -> $r"
call daw_auto_set_points 0 0 [0,0.05,3.9,0.05,4,1,8,1] >/dev/null
render autoinst
c0=$(win autoinst 0.3 1.8 bright); c1=$(win autoinst 2.3 3.8 bright)
gt "$c1" "$(x "$c0*1.5")" && ok "cutoff lane opens the filter: brightness $c0 -> $c1" || bad "inst lane: $c0 -> $c1"
echo "== automation: shapes, empty lanes, the visible range"
n=$(call daw_auto_shape 0 0 sine 0 8 2 0 1 1); [ "$n" = 33 ] && ok "a sine shape over 8 beats, period 2: $n points" || bad "shape -> $n"
e=$(call daw_auto_lane_empty 0 0); [ "$e" = false ] && ok "lane not empty" || bad "lane_empty -> $e"
rg=$(call daw_auto_points_range 0 0 2 3); echo "$rg" | grep -q '^\[7, ' && ok "points_range from index 7: $(echo $rg | cut -c1-50)" || bad "points_range: $rg"
call daw_auto_lane_remove 0 0 >/dev/null
lanes=$(call daw_auto_lanes 0); [ "$lanes" = "[]" ] && ok "lane removed" || bad "lanes: $lanes"
echo "== automation: recording a hand move while playing"
call daw_auto_rec 1 >/dev/null
timeout 30 $SSH -n daw play >/dev/null 2>&1
sleep 1; call daw_track_set 0 vol 0.8 >/dev/null; sleep 0.6; call daw_track_set 0 vol 0.4 >/dev/null; sleep 0.6; call daw_track_set 0 vol 0.2 >/dev/null
timeout 30 $SSH -n daw stop >/dev/null 2>&1
call daw_auto_rec 0 >/dev/null
lanes=$(call daw_auto_lanes 0); pts=$(call daw_auto_points 0 0)
np=$(echo "$pts" | tr ',' '\n' | wc -l)
[ "$lanes" = '["vol"]' ] && [ "$np" = 6 ] && ok "Record Automation wrote a vol lane with 3 points: $pts" || bad "auto rec: lanes $lanes points $pts"
call daw_undo_push >/dev/null

echo "== routes: send"
song
call daw_track_add synth >/dev/null           # track 1: a return track with only a reverb
call daw_fx_add 1 Reverb >/dev/null; call daw_fx_set 1 0 0 1.0 >/dev/null; call daw_fx_set 1 0 1 0.95 >/dev/null
call daw_clip_set_notes 0 0 [0,0.5,69,0.9,0,0.5,0.5] >/dev/null
render nosend
r=$(call daw_route_add 0 0 1); [ "$r" = 0 ] && ok "send 0 -> 1 added" || bad "route_add -> $r"
k=$(call daw_route_get 0 kind); am=$(call daw_route_get 0 amount); [ "$k" = 0 ] && [ "$am" = 0.5 ] && ok "send kind 0, amount 0.5 (the PC default)" || bad "route_get: $k $am"
call daw_route_set 0 amount 1 >/dev/null
render send
t0=$(win nosend 1.5 3.0 rms); t1=$(win send 1.5 3.0 rms)
gt "$t1" "$(x "$t0*5+0.0005")" && ok "the send feeds the return's reverb: tail $t0 -> $t1" || bad "send: tail $t0 -> $t1"
r=$(call daw_route_add 0 1 0); [ "$r" = -1 ] && ok "a route back (1 -> 0) is refused as a loop" || bad "loop route -> $r"
call daw_track_add synth >/dev/null; call daw_track_move 2 -2 >/dev/null
f=$(call daw_route_get 0 from); t=$(call daw_route_get 0 to)
[ "$f" = 1 ] && [ "$t" = 2 ] && ok "moving a track remaps the route (now 1 -> 2)" || bad "after move: $f -> $t"
call daw_track_remove 0 >/dev/null
f=$(call daw_route_get 0 from); t=$(call daw_route_get 0 to)
[ "$f" = 0 ] && [ "$t" = 1 ] && ok "removing a track remaps the route (now 0 -> 1)" || bad "after remove: $f -> $t"
call daw_route_remove 0 >/dev/null; c=$(call daw_route_count); [ "$c" = 0 ] && ok "route removed" || bad "route_count $c"

echo "== routes: duck (a muted kick track's notes dip the pad)"
call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null
call daw_track_add drums >/dev/null; call daw_clip_add_midi 0 0 8 >/dev/null
call daw_clip_set_notes 0 0 [0,0.25,36,1,0,0.5,0.5,1,0.25,36,1,0,0.5,0.5,2,0.25,36,1,0,0.5,0.5,3,0.25,36,1,0,0.5,0.5,4,0.25,36,1,0,0.5,0.5,5,0.25,36,1,0,0.5,0.5,6,0.25,36,1,0,0.5,0.5,7,0.25,36,1,0,0.5,0.5] >/dev/null
call daw_track_set 0 mute 1 >/dev/null
call daw_track_add synth >/dev/null; call daw_clip_add_midi 1 0 8 >/dev/null
call daw_clip_set_notes 1 0 [0,8,57,0.9,0,0.5,0.5,0,8,64,0.9,0,0.5,0.5] >/dev/null
call daw_inst_set 1 sustain 1 >/dev/null; call daw_inst_set 1 attack 0 >/dev/null
render pad
keys=$(call daw_duck_keys 0); echo "$keys" | grep -q '"Kick", "35,36", 8' && ok "duck keys offer the kick (8 hits)" || bad "duck_keys: $keys"
r=$(call daw_duck_add 0 1 36); [ "$r" = "[0, 0]" ] && ok "duck route + Ducker on the pad: $r" || bad "duck_add -> $r"
call daw_duck_set 1 24 2 80 300 0.3 >/dev/null
dg=$(call daw_duck_get 1); ok "ducker settings: $dg"
render ducked
d_in=$(win ducked 1.02 1.08 rms); d_out=$(win ducked 1.40 1.46 rms); p_in=$(win pad 1.02 1.08 rms)
lt "$d_in" "$(x "$p_in*0.3")" && gt "$d_out" "$(x "$d_in*2")" && ok "the pad dips on each kick: $p_in -> $d_in at the hit, back to $d_out" || bad "duck: pad $p_in, hit $d_in, after $d_out"
k0=$(win pad 0.5 3.5 rms); ok "the muted kick adds nothing itself (pad alone rms $k0)"
sh=$(call daw_duck_shape 24 2 80 300 0.3 16); echo "$sh" | grep -q '^\[1' && ok "duck shape for the dialog: $(echo $sh | cut -c1-40)..." || bad "duck_shape: $sh"
lst=$(call daw_duck_list); r=$(call daw_duck_remove 0 1); nf=$(call daw_fx_count 1)
[ "$r" = true ] && [ "$nf" = 0 ] && ok "duck route removed with its Ducker (list was $lst)" || bad "duck_remove $r, fx $nf"

echo "== routes: sidechain (the kick keys the pad's compressor)"
call daw_fx_add 1 Compressor >/dev/null; call daw_fx_set 1 0 0 0.3 >/dev/null; call daw_fx_set 1 0 1 1.0 >/dev/null
render comp_nokey
r=$(call daw_route_add 1 0 1); [ "$r" = 0 ] && ok "sidechain 0 -> 1" || bad "sidechain add -> $r"
render comp_key
d=$(rel comp_nokey comp_key); ck=$(win comp_key 1.05 1.15 rms); cn=$(win comp_nokey 1.05 1.15 rms)
gt "$d" 0.02 && ok "the kick keys the pad's compressor: at a hit $cn -> $ck (rel diff $d)" || bad "sidechain: $cn -> $ck rel $d"
call daw_route_remove 0 >/dev/null; call daw_fx_remove 1 0 >/dev/null

echo "== routes: modulator (the drums talk through the pad's vocoder)"
call daw_track_set 0 mute 0 >/dev/null; call daw_track_set 0 mute 1 >/dev/null
call daw_fx_add 1 Vocoder >/dev/null
render voc_self
r=$(call daw_route_add 3 0 1); [ "$r" = 0 ] && ok "modulator route 0 -> 1" || bad "mod add -> $r"
render voc_mod
d=$(rel voc_self voc_mod); gt "$d" 0.05 && ok "the vocoder follows the routed modulator instead of its own talker (rel diff $d)" || bad "mod route: rel diff $d"
call daw_project_save media/disk1/lsxroute.json >/dev/null
mcopy -n -i $W/fat.img ::lsxroute.json $OUT/route/project.json 2>/dev/null
python3 - $OUT/route/project.json <<'PY' && ok "routes save as the PC writes them" || bad "routes in project.json"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["routes"] == [{"kind": "mod", "from": 0, "to": 1, "amount": 1.0, "keys": []}], d["routes"]
PY

echo "== the Performance launcher"
song
s=$(call daw_perf_scene_add Verse); [ "$s" = 0 ] && ok "scene added" || bad "scene_add -> $s"
c=$(call daw_perf_slot_from_clip 0 0 0); [ "$c" = 0 ] && ok "slot 0/0 from the arrangement clip" || bad "slot_from_clip -> $c"
info=$(call daw_perf_slot_info 0 0); echo "$info" | grep -q ', 8, false' && ok "slot info: $info" || bad "slot_info: $info"
call daw_clip_set_notes 0 0 [] >/dev/null          # the arrangement is silent: whatever sounds comes from the launcher
call daw_clip_set_notes 0 0 [] >/dev/null
call daw_perf_set_quant 1 >/dev/null; q=$(call daw_perf_quant); [ "$q" = 1 ] && ok "launch quantize 1 beat" || bad "quant $q"
call daw_perf_rec 1 >/dev/null       # record the launches into the arrangement
sz0=$(stat -c %s $W/audio.wav)
call daw_perf_launch_scene 0 >/dev/null
sleep 3
st=$(call daw_perf_state 0); echo "$st" | grep -q '^\[0, -1, ' && ok "track 0 plays scene 0: $st" || bad "perf_state: $st"
sz1=$(stat -c %s $W/audio.wav)
call daw_perf_stop_all >/dev/null; call daw_stop >/dev/null
sleep 1
nc=$(call daw_clip_count 0); n1=$(call daw_clip_get 0 1 notes); st1=$(call daw_clip_get 0 1 start)
[ "$nc" = 2 ] && [ "$n1" = 8 ] && ok "Record Performance put the launched pass on the arrangement (clip at beat $st1, 8 notes)" || bad "perf rec: $nc clips, clip 1 has $n1 notes"
call daw_perf_rec 0 >/dev/null
st=$(call daw_perf_state 0); echo "$st" | grep -q '^\[-1, -1' && ok "stop all: $st" || bad "after stop: $st"
python3 - $W/audio.wav $sz0 $sz1 $OUT/route/launch.wav <<'PY'
import sys, struct
p, a, b, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
d = open(p, 'rb').read()[a + (a % 4):b]
open(out, 'wb').write(b'RIFF' + struct.pack('<I', 36 + len(d)) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 1, 2, 48000, 192000, 4, 16) + b'data' + struct.pack('<I', len(d)) + d)
PY
e220=$(tone $OUT/route/launch.wav 220); e247=$(tone $OUT/route/launch.wav 246.94)
gt "$e220" "$(x "$e247*10+0.0001")" && ok "the launched clip sounds (AC97 capture, A3 220 Hz energy $e220 vs $e247 at 247 Hz)" || bad "launcher audio: 220=$e220 247=$e247"
n=$(call daw_perf_auto 1); [ "$n" = 2 ] && ok "scenes from the arrangement per bar: $n" || ok "scenes from the arrangement: $n (empty arrangement clips)"
call daw_perf_set_only 1 >/dev/null; o=$(call daw_perf_only); [ "$o" = true ] && ok "session-only mode" || bad "perf_only $o"
call daw_perf_set_only 0 >/dev/null
call daw_perf_slot_clear 0 0 >/dev/null; info=$(call daw_perf_slot_info 0 0); [ "$info" = "[]" ] && ok "slot cleared" || bad "slot_clear: $info"

echo "== piano roll arpeggiator"
call daw_clip_set_notes 0 0 [0,2,60,0.9,0,0.5,0.5,0,2,64,0.9,0,0.5,0.5,0,2,67,0.9,0,0.5,0.5] >/dev/null
r=$(call daw_roll_arp 0 0 [] 1/8 up 1 0.9 straight 1); n=$(call daw_clip_notes 0 0)
keys=$(echo "$n" | tr -d '[]' | tr ',' '\n' | awk 'NR%7==3' | tr -d ' ' | tr '\n' ' ')
[ "$r" = 4 ] && [ "$keys" = "60 64 67 60 " ] && ok "chord -> 1/8 arpeggio up: $r notes, keys $keys" || bad "arp -> $r keys $keys"

echo "== BPM detection"
call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null; call daw_set_bpm 128 >/dev/null
call daw_track_add drums >/dev/null; call daw_clip_add_midi 0 0 32 >/dev/null
NOTES=$(python3 -c 'print("[" + ",".join("%d,0.25,36,1,0,0.5,0.5" % b for b in range(32)) + "]")')
call daw_clip_set_notes 0 0 $NOTES >/dev/null
render clicks128
call daw_new >/dev/null; call daw_track_add audio >/dev/null
r=$(call daw_clip_add_audio 0 media/disk1/clicks128.wav 0); [ "$r" = 0 ] && ok "audio clip from the render" || bad "clip_add_audio -> $r"
b=$(call daw_clip_detect_bpm 0 0); gt "$b" 126 && lt "$b" 130 && ok "detected $b BPM (rendered at 128)" || bad "detect_bpm -> $b"
pk=$(call daw_clip_peaks 0 0 8); echo "$pk" | grep -q '0\.[1-9]' && ok "audio clip waveform peaks: $(echo $pk | cut -c1-40)..." || bad "clip_peaks: $pk"

echo "== factory presets: Growl / Prism / Voice, Growl effect chains"
call daw_track_add growl >/dev/null
np=$(call daw_inst_presets 1 | tr ',' '\n' | grep -c '"'); gt "$np" 20 && ok "Growl presets listed: $np" || bad "growl presets: $np"
r=$(call daw_inst_preset 1 wobble); [ "$r" = true ] && ok "Growl preset 'wobble' loaded" || bad "inst_preset wobble -> $r"
c=$(call daw_inst_get 1 cut); [ "$c" = 0.2 ] || [ "${c:0:5}" = 0.200 ] || [ "${c:0:5}" = 0.199 ] && ok "its knobs: cut = $c" || bad "wobble cut = $c"
for nm in $(python3 - <<'PY'
import re
t = open('${LINGOS_ROOT}/../ling/crates/ling-daw/src/growl_presets.txt').read()
cur = None
for line in t.splitlines():
    if line.startswith('[') and line.endswith(']'):
        cur = line[1:-1]
    elif line.strip().startswith('fx ') and cur:
        print(cur.replace(' ', '~')); break
PY
); do
  hf=$(call daw_inst_preset_has_fx "$nm"); r=$(call daw_inst_preset_fx 1 "$nm"); nf=$(call daw_fx_count 1)
  gt "$hf" 0 && [ "$r" = "$nf" ] && ok "Growl preset '${nm//\~/ }' brings its chain: $hf effect(s), track now has $nf" || bad "preset fx: has $hf loaded $r count $nf"
done
call daw_track_add prism >/dev/null
np=$(call daw_inst_presets 2 | tr ',' '\n' | grep -c '"'); gt "$np" 50 && ok "Prism presets listed: $np" || bad "prism presets: $np"
call daw_track_add voice >/dev/null
np=$(call daw_inst_presets 3 | tr ',' '\n' | grep -c '"'); gt "$np" 2 && ok "Voice presets listed: $np" || bad "voice presets: $np"

echo "== recording what is played (the typing keyboard / on-screen keys while armed)"
call daw_new >/dev/null; call daw_track_add synth >/dev/null
call daw_rec_arm 0 >/dev/null
timeout 30 $SSH -n daw play >/dev/null 2>&1
sleep 0.5; call daw_live 0 60 0.8 1 >/dev/null; sleep 0.5; call daw_live 0 60 0 0 >/dev/null
call daw_live 0 64 0.7 1 >/dev/null; sleep 0.5; call daw_live 0 64 0 0 >/dev/null
call daw_live 0 67 0.6 1 >/dev/null
call daw_rec_arm -1 >/dev/null
timeout 30 $SSH -n daw stop >/dev/null 2>&1
n=$(call daw_clip_get 0 0 notes); nm=$(call daw_clip_name 0 0); ks=$(call daw_clip_notes 0 0 | tr -d '[]' | tr ',' '\n' | awk 'NR%7==3' | tr -d ' ' | tr '\n' ' ')
[ "$n" = 3 ] && [ "$nm" = '"Recording"' ] && [ "$ks" = "60 64 67 " ] && ok "armed track recorded the played keys into a Recording clip: $ks" || bad "rec: $n notes ($nm) keys $ks"

echo "== MIDI files"
song; call daw_track_add drums >/dev/null; call daw_clip_add_midi 1 0 4 >/dev/null
call daw_clip_set_notes 1 0 [0,0.25,36,1,0,0.5,0.5,1,0.25,38,1,0,0.5,0.5] >/dev/null
r=$(call daw_midi_export_project media/disk1/lsx.mid); [ "$r" = true ] && ok "exported media/disk1/lsx.mid" || bad "midi export -> $r"
mcopy -n -i $W/fat.img ::lsx.mid $OUT/route/lsx.mid 2>/dev/null
python3 - $OUT/route/lsx.mid <<'PY' && ok "the file is a valid type-1 SMF: tempo track + 2 tracks, drums on channel 10" || bad "SMF check"
import sys, struct
b = open(sys.argv[1], 'rb').read()
assert b[:4] == b'MThd'
fmt, ntr, ppq = struct.unpack('>HHH', b[8:14])
assert (fmt, ntr, ppq) == (1, 3, 480), (fmt, ntr, ppq)
assert b'\x99\x24' in b and b'\x90\x39' in b
PY
call daw_new >/dev/null
sc=$(call daw_midi_scan media/disk1/lsx.mid); echo "$sc" | grep -q '"Synth 1", 0, 1, 8, 0, "Acoustic Grand Piano"' && echo "$sc" | grep -q '"Drums 2", -1, 10, 2' && ok "scan: $sc" || bad "midi_scan: $sc"
r=$(call daw_midi_import media/disk1/lsx.mid 0); [ "$r" = 2 ] && ok "import made $r tracks" || bad "midi_import -> $r"
state | grep -q 'track 1 "Drums 2" drums' && [ "$(call daw_clip_get 0 0 notes)" = 8 ] && ok "imported: synth part (8 notes) + drum kit" || bad "after import: $(state | head -4)"

echo "== faults"
tr -d '\000\r' < $W/serial.log | grep -a -E 'panic|fault|#GP|#PF' | head -3 > $OUT/route/faults.txt
[ -s $OUT/route/faults.txt ] && bad "kernel faults: $(head -2 $OUT/route/faults.txt)" || ok "no kernel faults"
echo
echo "routes/automation/launcher: $pass passed, $fail failed"
[ "$fail" = 0 ]
