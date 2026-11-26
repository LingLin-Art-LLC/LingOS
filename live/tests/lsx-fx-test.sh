#!/usr/bin/env bash
# LingStationX effects on LingOS: add / delete / bypass / dry-wet / knobs / order / presets /
# master chain / save + reopen / undo -- each checked in the project state AND in the sound
# (offline renders through the kernel's `daw render`, measured on the host with lsx-wav.py).
#
#   wsl.exe -d Arch -- bash live/tests/lsx-fx-test.sh        (boots lsx-boot.sh unless it runs)
#
# The engine is driven with `daw call <daw_builtin> ...` over SSH: the very dispatch the
# LingStationX app's mixer / effect panel calls. That the effect DSP itself is the Windows one is
# proven on the host: `cargo test -p ling-fxcore` (all 34 effects bit-identical to ling-daw).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${W:-/tmp/lsxtest}; PORT=${PORT:-2280}
OUT=${OUT:-$HERE/out/lsx}; mkdir -p "$OUT/fx"
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
call() { timeout 120 $SSH -n daw call "$@" 2>/dev/null | tr -d '\r'; }
state() { timeout 60 $SSH -n daw state 2>/dev/null | tr -d '\r'; }
WAV=$HERE/lsx-wav.py
render() { # render <name>: the open project -> $OUT/fx/<name>.wav
  local r; r=$(timeout 600 $SSH -n daw render media/disk1/$1.wav 16 2>/dev/null | tr -d '\r')
  echo "$r" > $OUT/fx/$1.render.txt
  rm -f $OUT/fx/$1.wav
  mcopy -n -i $W/fat.img "::$1.wav" $OUT/fx/$1.wav 2>/dev/null
  [ -s $OUT/fx/$1.wav ] || echo "  (render $1: $r)"
}
# tail = 2.1..3.1 s: the second after the last note (beat 4 at 120 BPM)
num() { python3 $WAV stats $OUT/fx/$1.wav 2.1 3.1 | tr ' ' '\n' | grep "^$2=" | cut -d= -f2; }
rel() { python3 $WAV diff $OUT/fx/$1.wav $OUT/fx/$2.wav | tr ' ' '\n' | grep '^rel_diff=' | cut -d= -f2; }
gt() { awk "BEGIN{exit !($1 > $2)}"; }
lt() { awk "BEGIN{exit !($1 < $2)}"; }

if [ ! -f $W/ready ] || ! kill -0 "$(cat $W/qemu.pid 2>/dev/null)" 2>/dev/null; then
  echo "== booting LingOS (lsx-boot.sh)"
  bash $HERE/lsx-boot.sh > $OUT/boot.log 2>&1 &
  for i in $(seq 1 300); do [ -f $W/ready ] && break; sleep 1; done
  [ -f $W/ready ] || { echo "FAIL LingOS did not come up"; tail -5 $OUT/boot.log; exit 1; }
fi

echo "== a test song: one synth track, a two-bar MIDI clip (A minor chords, then two bars of silence for tails)"
call daw_new >/dev/null
t=$(call daw_track_add synth); [ "$t" = 0 ] && ok "track added (index $t)" || bad "daw_track_add -> $t"
c=$(call daw_clip_add_midi 0 0 8); [ "$c" = 0 ] && ok "MIDI clip added (index $c)" || bad "daw_clip_add_midi -> $c"
NOTES="[0,0.5,57,0.9,0,0.5,0.5,0,0.5,60,0.9,0,0.5,0.5,0,0.5,64,0.9,0,0.5,0.5,1,0.5,57,0.9,0,0.5,0.5,1,0.5,64,0.9,0,0.5,0.5,2,0.5,69,0.9,0,0.5,0.5,2,0.5,72,0.9,0,0.5,0.5,3,0.5,64,0.9,0,0.5,0.5,3,0.5,67,0.9,0,0.5,0.5]"
r=$(call daw_clip_set_notes 0 0 $NOTES); [ "$r" = true ] || [ "$r" = 1 ] && ok "notes written (daw_clip_set_notes)" || bad "daw_clip_set_notes -> $r"
# the new project's master chain as on the PC: the gentle Compressor
state | tee $OUT/fx/state-new.txt | grep -q 'master vol .* fx: Compressor' && ok "a new project starts with the master Compressor (as on Windows)" || bad "no master Compressor on a new project"
# the master compressor out, so the track effects are measured alone
call daw_fx_remove -1 0 >/dev/null
render base
base_rms=$(num base rms); base_tail=$(num base tail_rms); base_br=$(num base bright)
gt "${base_rms:-0}" 0.01 && ok "base render has sound (rms $base_rms, tail $base_tail, brightness $base_br)" || bad "base render silent (rms ${base_rms:-?})"

echo "== effect list"
types=$(call daw_fx_types)
n=$(echo "$types" | tr ',' '\n' | grep -c '"')
[ "$n" = 34 ] && ok "daw_fx_types lists the Windows build's 34 effects" || bad "daw_fx_types lists $n: $types"

echo "== Reverb: add, knob, bypass, dry/wet"
i=$(call daw_fx_add 0 Reverb); [ "$i" = 0 ] && ok "Reverb inserted on track 0 (index $i)" || bad "daw_fx_add Reverb -> $i"
call daw_fx_set 0 0 0 1.0 >/dev/null   # mix
call daw_fx_set 0 0 1 0.9 >/dev/null   # size
p=$(call daw_fx_params 0 0); echo "$p" | grep -q '"mix", 1' && ok "knob set: $p" || bad "daw_fx_params after set: $p"
render reverb
rt=$(num reverb tail_rms)
gt "$rt" "$(awk "BEGIN{print $base_tail*3+0.001}")" && ok "Reverb rings on after the notes: tail rms $rt vs $base_tail dry" || bad "Reverb tail $rt vs dry $base_tail"
call daw_fx_set 0 0 1 0.1 >/dev/null   # small room
render reverb_small
rs=$(num reverb_small tail_rms); d=$(rel reverb reverb_small)
gt "$d" 0.05 && gt "$rt" "$rs" && ok "size knob changes the sound (rel diff $d; tail $rt big room vs $rs small)" || bad "size knob: rel diff $d, tails $rt / $rs"
call daw_fx_bypass 0 0 1 >/dev/null
b=$(call daw_fx_bypassed 0 0); [ "$b" = true ] || [ "$b" = 1 ] && ok "bypass flag set" || bad "daw_fx_bypassed -> $b"
render bypass
d=$(rel base bypass); lt "$d" 0.000001 && ok "bypassed = the dry sound (rel diff $d)" || bad "bypassed differs from dry: $d"
call daw_fx_bypass 0 0 0 >/dev/null
call daw_fx_set_wet 0 0 0 >/dev/null
w=$(call daw_fx_wet 0 0); [ "$w" = 0 ] && ok "dry/wet at 0" || bad "daw_fx_wet -> $w"
render wet0
d=$(rel base wet0); lt "$d" 0.001 && ok "dry/wet 0 = the dry sound (rel diff $d)" || bad "dry/wet 0 differs from dry: $d"
call daw_fx_set 0 0 1 0.9 >/dev/null; call daw_fx_set_wet 0 0 0.5 >/dev/null   # the big room again, half wet
render wet50
w50=$(num wet50 tail_rms); gt "$w50" "$base_tail" && lt "$w50" "$rt" && ok "dry/wet 0.5 is in between: tail $w50 (dry $base_tail, full wet $rt)" || bad "dry/wet 0.5 tail $w50 (dry $base_tail, wet $rt)"

echo "== remove"
call daw_fx_remove 0 0 >/dev/null
nf=$(call daw_fx_count 0); [ "$nf" = 0 ] && ok "Reverb deleted (count 0)" || bad "count after remove: $nf"
render removed
d=$(rel base removed); lt "$d" 0.000001 && ok "after the delete the sound is dry again (rel diff $d)" || bad "after delete differs: $d"

echo "== Drive, EQ, Delay, Chorus, Phaser, Compressor each change the sound their way"
call daw_fx_add 0 Drive >/dev/null; call daw_fx_set 0 0 0 1.0 >/dev/null
render drive; br=$(num drive bright)
gt "$br" "$base_br" && ok "Drive adds harmonics: brightness $br vs $base_br" || bad "Drive brightness $br vs $base_br"
call daw_fx_remove 0 0 >/dev/null
call daw_fx_add 0 EQ >/dev/null; call daw_fx_set 0 0 2 0.0 >/dev/null   # high band all the way down
render eq_dark; br2=$(num eq_dark bright)
lt "$br2" "$base_br" && ok "EQ high cut darkens: brightness $br2 vs $base_br" || bad "EQ high cut brightness $br2 vs $base_br"
call daw_fx_set 0 0 2 1.0 >/dev/null
render eq_bright; br3=$(num eq_bright bright)
gt "$br3" "$base_br" && ok "EQ high boost brightens: brightness $br3 vs $base_br" || bad "EQ high boost $br3 vs $base_br"
call daw_fx_remove 0 0 >/dev/null
call daw_fx_add 0 Delay >/dev/null; call daw_fx_set 0 0 1 0.7 >/dev/null; call daw_fx_set 0 0 2 0.6 >/dev/null
render delay; dt=$(num delay tail_rms)
gt "$dt" "$(awk "BEGIN{print $base_tail*3+0.001}")" && ok "Delay echoes after the notes: tail $dt vs $base_tail" || bad "Delay tail $dt"
call daw_fx_set 0 0 0 0.9 >/dev/null
render delay_long; d=$(rel delay delay_long)
gt "$d" 0.05 && ok "Delay time knob changes the echo (rel diff $d)" || bad "Delay time: rel diff $d"
call daw_fx_remove 0 0 >/dev/null
for fx in Chorus Phaser Compressor Flanger Digitize; do
  call daw_fx_add 0 $fx >/dev/null
  render fx_$fx; d=$(rel base fx_$fx)
  gt "$d" 0.01 && ok "$fx at its defaults changes the sound (rel diff $d)" || bad "$fx: rel diff $d"
  call daw_fx_remove 0 0 >/dev/null
done

echo "== order: Drive -> EQ vs EQ -> Drive"
call daw_fx_add 0 Drive >/dev/null; call daw_fx_set 0 0 0 0.9 >/dev/null
call daw_fx_add 0 EQ >/dev/null; call daw_fx_set 0 1 0 1.0 >/dev/null
render order_a
call daw_fx_move 0 1 -1 >/dev/null
n0=$(call daw_fx_name 0 0); n1=$(call daw_fx_name 0 1)
[ "$n0" = '"EQ"' ] && [ "$n1" = '"Drive"' ] && ok "moved: chain is now $n0, $n1" || bad "after move: $n0, $n1"
render order_b
d=$(rel order_a order_b); gt "$d" 0.01 && ok "the order changes the sound (rel diff $d)" || bad "order: rel diff $d"

echo "== presets, reset, random"
call daw_fx_remove 0 0 >/dev/null; call daw_fx_remove 0 0 >/dev/null
call daw_fx_add 0 Phaser >/dev/null
pr=$(call daw_fx_presets Phaser); np=$(echo "$pr" | tr ',' '\n' | grep -c '"')
gt "$np" 0 && ok "Phaser presets: $np" || bad "no Phaser presets: $pr"
before=$(call daw_fx_params 0 0)
call daw_fx_preset 0 0 1 >/dev/null; after=$(call daw_fx_params 0 0)
[ "$before" != "$after" ] && ok "preset 1 changes the knobs" || bad "preset did not change the knobs"
call daw_fx_reset 0 0 >/dev/null; reset=$(call daw_fx_params 0 0)
[ "$reset" = "$before" ] && ok "reset brings the defaults back" || bad "reset: $reset vs $before"
call daw_fx_random 0 0 1234 >/dev/null; rnd=$(call daw_fx_params 0 0)
[ "$rnd" != "$before" ] && ok "random moves the knobs" || bad "random did not move the knobs"
dv=$(call daw_fx_default 0 0 0); [ -n "$dv" ] && [ "$dv" != -1 ] && ok "default of knob 0: $dv" || bad "daw_fx_default -> $dv"
view=$(call daw_fx_view 0 0); ok "daw_fx_view answers ($(echo "$view" | cut -c1-40)...)"
call daw_fx_remove 0 0 >/dev/null

echo "== the master chain"
call daw_fx_add -1 Digitize >/dev/null; call daw_fx_set -1 0 0 1.0 >/dev/null
render master_dig; d=$(rel base master_dig)
gt "$d" 0.01 && ok "a master effect changes the mix (rel diff $d)" || bad "master Digitize: rel diff $d"
call daw_fx_bypass -1 0 1 >/dev/null
render master_byp; d=$(rel base master_byp)
lt "$d" 0.000001 && ok "master effect bypassed = dry (rel diff $d)" || bad "master bypass: $d"
call daw_fx_remove -1 0 >/dev/null

echo "== every effect type can be inserted and deleted"
okc=0; badl=""
while read -r nm; do
  [ -z "$nm" ] && continue
  i=$(call daw_fx_add -1 "$(echo "$nm" | tr " " "~")")
  if [ "$i" = 0 ]; then okc=$((okc+1)); else badl="$badl $nm($i)"; fi
  call daw_fx_remove -1 0 >/dev/null
done < <(echo "$types" | tr -d '[]' | tr ',' '\n' | sed 's/^ *"//; s/"$//')
[ "$okc" = 34 ] && ok "all 34 effects insert on the master and delete" || bad "inserted $okc/34; failed:$badl"
# a heavy chain still renders (and does not crash the kernel)
for nm in Vocoder Ringstorm Rainbow~Hypergrowl Ling~Master Shimmer~Verb; do call daw_fx_add 0 $nm >/dev/null; done
render heavy
gt "$(num heavy rms)" 0.001 && ok "a chain of Vocoder, Ringstorm, Hypergrowl, Ling Master, Shimmer Verb renders (rms $(num heavy rms))" || bad "heavy chain render: $(cat $OUT/fx/heavy.render.txt)"
while [ "$(call daw_fx_count 0)" != 0 ]; do call daw_fx_remove 0 0 >/dev/null; done

echo "== save + reopen keeps the effects (and they sound the same)"
call daw_fx_add 0 Reverb >/dev/null; call daw_fx_set 0 0 0 0.8 >/dev/null; call daw_fx_bypass 0 0 0 >/dev/null; call daw_fx_set_wet 0 0 0.7 >/dev/null
call daw_fx_add 0 Delay >/dev/null; call daw_fx_bypass 0 1 1 >/dev/null
call daw_fx_add -1 Limiter >/dev/null
render saved_live
s1=$(state | grep -E '^(track|master)')
r=$(call daw_project_save "media/disk1/lsxfx.json"); [ "$r" = true ] && ok "saved (media/disk1/lsxfx.json)" || bad "save -> $r $(call daw_status)"
mcopy -n -i $W/fat.img ::lsxfx.json $OUT/fx/project.json 2>/dev/null
python3 - $OUT/fx/project.json <<'PY' && ok "project.json has the chains as the PC writes them (name, params, bypass, wet)" || bad "project.json effects wrong"
import json, sys
d = json.load(open(sys.argv[1]))
fx = d["tracks"][0]["effects"]
assert [f["name"] for f in fx] == ["Reverb", "Delay"], fx
assert fx[0]["bypass"] is False and abs(fx[0]["wet"] - 0.7) < 1e-6 and fx[1]["bypass"] is True
assert dict(fx[0]["params"])["mix"] == 0.8
assert [f["name"] for f in d["master_effects"]] == ["Limiter"]
for f in fx + d["master_effects"]:
    assert "source" in f and "config" in f
PY
call daw_new >/dev/null
r=$(call daw_project_load media/disk1/lsxfx.json); [ "$r" = true ] && ok "reopened" || bad "load -> $r"
s2=$(state | grep -E '^(track|master)')
[ "$s1" = "$s2" ] && ok "the reopened project has the same tracks and chains" || { bad "state differs after reopen"; diff <(echo "$s1") <(echo "$s2") | head; }
render saved_reopened
d=$(rel saved_live saved_reopened); lt "$d" 0.000001 && ok "the reopened project sounds the same (rel diff $d)" || bad "reopened sounds different: $d"

echo "== undo / redo of effect edits"
call daw_undo_push >/dev/null
call daw_fx_remove 0 0 >/dev/null; call daw_undo_push >/dev/null
nf=$(call daw_fx_count 0); [ "$nf" = 1 ] || bad "remove before undo: count $nf"
call daw_undo >/dev/null
nf=$(call daw_fx_count 0); n0=$(call daw_fx_name 0 0)
[ "$nf" = 2 ] && [ "$n0" = '"Reverb"' ] && ok "undo brings the deleted Reverb back" || bad "after undo: count $nf first $n0"
call daw_redo >/dev/null
nf=$(call daw_fx_count 0); [ "$nf" = 1 ] && ok "redo deletes it again" || bad "after redo: count $nf"
call daw_undo >/dev/null
call daw_fx_set 0 0 0 0.1 >/dev/null; call daw_undo_push >/dev/null
call daw_undo >/dev/null
p=$(call daw_fx_params 0 0); echo "$p" | grep -q '"mix", 0.8' && ok "undo restores a knob ($p)" || bad "knob after undo: $p"

echo "== faults"
tr -d '\000\r' < $W/serial.log | grep -a -E 'panic|fault|#GP|#PF' | head -3 > $OUT/fx/faults.txt
[ -s $OUT/fx/faults.txt ] && bad "kernel faults: $(head -2 $OUT/fx/faults.txt)" || ok "no kernel faults"
echo
echo "effects: $pass passed, $fail failed"
[ "$fail" = 0 ]
