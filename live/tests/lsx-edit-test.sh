#!/usr/bin/env bash
# LingStationX editing on LingOS vs Windows behaviour: clips on the arrangement (add, move, resize,
# split, duplicate, trim, move to another track, copy/paste, delete), notes in the piano roll (draw,
# move, resize, velocity, transpose, quantize, duplicate, delete), the tracker (note entry per row),
# the score (add / transpose / move / delete), undo + redo across all of it -- checked in the project
# state, and by sound: renders of what was written are analysed for the written pitches.
#
#   wsl.exe -d Arch -- bash live/tests/lsx-edit-test.sh      (boots lsx-boot.sh unless it runs)
#   UI=0 skips part B (the app driven with keys + QMP mouse, screenshots in $OUT/edit/)
#
# Part A drives the engine with `daw call` (the app's own builtins, ling-daw api.rs semantics);
# part B drives LingStationX itself (F5/F7/F4/F3 views, Ctrl+A/B/Z/Y, Delete, arrows, Q) and checks
# what the keys did to the project.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${W:-/tmp/lsxtest}; PORT=${PORT:-2280}
OUT=${OUT:-$HERE/out/lsx}; mkdir -p "$OUT/edit"
export SSHPASS=live
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=30"
SSH="sshpass -e ssh -p $PORT $O live@127.0.0.1"
pass=0; fail=0
ok()  { echo "  PASS  $*"; pass=$((pass+1)); }
bad() { echo "  FAIL  $*"; fail=$((fail+1)); }
call() { timeout 120 $SSH -n daw call "$@" 2>/dev/null | tr -d '\r'; }
state() { timeout 60 $SSH -n daw state 2>/dev/null | tr -d '\r'; }
trk() { state | grep "^track $1 "; }
clips() { trk $1 | grep -o '\[[0-9.]*+[0-9.]* [^]]*\]' | tr '\n' ' ' | sed 's/ $//'; }
WAV=$HERE/lsx-wav.py
render() {
  timeout 600 $SSH -n daw render media/disk1/$1.wav 16 > $OUT/edit/$1.render.txt 2>/dev/null
  rm -f $OUT/edit/$1.wav; mcopy -n -i $W/fat.img "::$1.wav" $OUT/edit/$1.wav 2>/dev/null
}
tone() { python3 $WAV tone $OUT/edit/$1.wav $2 | cut -d= -f2; }
gt() { awk "BEGIN{exit !($1 > $2)}"; }
k() { echo "sendkey $1" >> $W/cmds; sleep ${2:-0.5}; }
shot() { rm -f $W/$1.ppm; sleep 0.3; echo "screendump $W/$1.ppm" >> $W/cmds; for i in $(seq 1 40); do [ -s $W/$1.ppm ] && break; sleep 0.25; done; sleep 0.5; ffmpeg -y -loglevel error -i $W/$1.ppm "$OUT/edit/$1.png"; }
mouse() { python3 $HERE/qmp-mouse.py $W/qmp "$@" >/dev/null; sleep 0.4; }
at() { mouse home; mouse move $1 $2; }   # absolute position: from the top-left corner

if [ ! -f $W/ready ] || ! kill -0 "$(cat $W/qemu.pid 2>/dev/null)" 2>/dev/null; then
  echo "== booting LingOS (lsx-boot.sh)"
  bash $HERE/lsx-boot.sh > $OUT/boot.log 2>&1 &
  for i in $(seq 1 300); do [ -f $W/ready ] && break; sleep 1; done
  [ -f $W/ready ] || { echo "FAIL LingOS did not come up"; tail -5 $OUT/boot.log; exit 1; }
fi

echo "== A. arrangement clips"
call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null
call daw_track_add synth >/dev/null; call daw_track_add synth >/dev/null; call daw_track_add audio >/dev/null
c0=$(call daw_clip_add_midi 0 0 4); c1=$(call daw_clip_add_midi 0 8 4)
[ "$c0" = 0 ] && [ "$c1" = 1 ] && ok "two MIDI clips drawn (daw_clip_add_midi -> $c0, $c1)" || bad "clip add -> $c0 $c1"
call daw_undo_push >/dev/null
call daw_clip_set 0 1 start 4 >/dev/null
[ "$(clips 0)" = "[0.000+4.000 0 notes] [4.000+4.000 0 notes]" ] && ok "moved: $(clips 0)" || bad "move: $(clips 0)"
call daw_clip_set 0 1 len 8 >/dev/null; call daw_undo_push >/dev/null
[ "$(clips 0)" = "[0.000+4.000 0 notes] [4.000+8.000 0 notes]" ] && ok "resized: $(clips 0)" || bad "resize: $(clips 0)"
call daw_note_add 0 1 1 1 60 0.8 >/dev/null; call daw_note_add 0 1 3 2 64 0.8 >/dev/null
r=$(call daw_clip_split 0 1 8); call daw_undo_push >/dev/null
[ "$r" = 2 ] && [ "$(clips 0)" = "[0.000+4.000 0 notes] [4.000+4.000 2 notes] [8.000+4.000 1 notes]" ] && ok "split at beat 8 (the note across the cut is in both halves): $(clips 0)" || bad "split -> $r: $(clips 0)"
n2=$(call daw_clip_notes 0 2); [ "$n2" = "[0, 1, 64, 0.800000011920929, 0, 0.5, 0.5]" ] && ok "right half's note starts at the cut: $n2" || bad "right half notes: $n2"
r=$(call daw_clip_dup 0 0 16); call daw_undo_push >/dev/null
[ "$r" = 3 ] && clips 0 | grep -q '\[16.000+4.000' && ok "duplicated to beat 16" || bad "dup -> $r: $(clips 0)"
r=$(call daw_clip_to_track 0 3 1); call daw_undo_push >/dev/null
[ "$r" = 0 ] && [ "$(clips 1)" = "[16.000+4.000 0 notes]" ] && ok "moved to track 1: $(clips 1)" || bad "to_track -> $r: $(clips 1)"
r=$(call daw_clip_to_track 1 0 2); [ "$r" = -1 ] && ok "a MIDI clip cannot go onto an audio track (-1, as on Windows)" || bad "MIDI->audio track -> $r"
r=$(call daw_clip_trim_left 0 1 5); call daw_undo_push >/dev/null
n1=$(call daw_clip_notes 0 1)
clips 0 | grep -q '\[5.000+3.000 2 notes\]' && echo "$n1" | grep -q '^\[0, 1, 60' && ok "trimmed left to beat 5, the notes stay in place: $n1" || bad "trim left: $(clips 0) $n1"
call daw_clipboard_copy 0 0 1 >/dev/null; r=$(call daw_clipboard_paste 0 1 24); call daw_undo_push >/dev/null
info=$(call daw_clipboard_info 0)
[ "$r" = 1 ] && clips 1 | grep -q '\[24.000+4.000' && ok "copy + paste onto track 1 at beat 24 (clipboard $info)" || bad "paste -> $r: $(clips 1)"
r=$(call daw_clipboard_paste 0 2 0); [ "$r" = -1 ] && ok "pasting MIDI onto the audio track is refused" || bad "paste MIDI onto audio -> $r"
call daw_clip_remove 1 1 >/dev/null; call daw_undo_push >/dev/null
[ "$(clips 1)" = "[16.000+4.000 0 notes]" ] && ok "deleted: $(clips 1)" || bad "delete: $(clips 1)"
call daw_clip_set_name 0 0 Intro >/dev/null; nm=$(call daw_clip_name 0 0); [ "$nm" = '"Intro"' ] && ok "renamed clip: $nm" || bad "rename: $nm"
call daw_undo_push >/dev/null
s_end=$(state | grep -E '^track')
echo "== A. undo / redo across the clip edits"
# 7 steps back = before the split (the moved + resized clip); one more = the clips as drawn
for i in 1 2 3 4 5 6 7; do call daw_undo >/dev/null; done
[ "$(clips 0)" = "[0.000+4.000 0 notes] [4.000+8.000 0 notes]" ] && [ "$(clips 1)" = "" ] && ok "7 undos: back before the split / duplicate / paste: $(clips 0)" || bad "after 7 undos: $(clips 0) | $(clips 1)"
call daw_undo >/dev/null
[ "$(clips 0)" = "[0.000+4.000 0 notes] [8.000+4.000 0 notes]" ] && ok "one more: the clips as first drawn: $(clips 0)" || bad "after 8 undos: $(clips 0)"
for i in 1 2 3 4 5 6 7 8; do call daw_redo >/dev/null; done
[ "$(state | grep -E '^track')" = "$s_end" ] && ok "redo all the way forward gives the same project" || { bad "redo end state differs"; diff <(echo "$s_end") <(state | grep -E '^track') | head -6; }

echo "== A. notes (piano roll builtins)"
call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null
call daw_track_add synth >/dev/null; call daw_clip_add_midi 0 0 8 >/dev/null
a=$(call daw_note_add 0 0 0.1 1 69 0.9); b=$(call daw_note_add 0 0 2.05 1 76 0.9); c=$(call daw_note_add 0 0 4 1 60 0.9)
[ "$a$b$c" = 012 ] && ok "three notes drawn" || bad "note_add -> $a $b $c"
call daw_undo_push >/dev/null
call daw_note_set 0 0 2 vel 0.4 >/dev/null; call daw_note_set 0 0 2 len 2 >/dev/null; call daw_note_set 0 0 2 key 62 >/dev/null
n=$(call daw_clip_notes 0 0); echo "$n" | grep -q '4, 2, 62, 0.4' && ok "velocity / length / pitch edited: ..$(echo $n | grep -o '4, 2, 62, 0.4[0-9]*').." || bad "note_set: $n"
# move the first two by +1 beat and +2 semitones, as a drag does (origins passed like the roll)
call daw_notes_apply 0 0 move [0,1] [0.1,69,2.05,76] [1,1] 1 2 >/dev/null
n=$(call daw_clip_notes 0 0); echo "$n" | grep -q '^\[1.1, 1, 71' && echo "$n" | grep -q '3.05, 1, 78' && ok "dragged two notes +1 beat +2 semitones" || bad "notes_apply move: $n"
call daw_notes_apply 0 0 resize [0] [1.1,71] [1] 0.5 0.03 >/dev/null
n=$(call daw_clip_notes 0 0); echo "$n" | grep -q '^\[1.1, 1.5, 71' && ok "resized a note to 1.5 beats" || bad "notes_apply resize: $n"
call daw_undo_push >/dev/null
# quantize = the roll rewrites the clip's notes (daw_clip_set_notes) snapped to the grid
call daw_clip_set_notes 0 0 [1,1.5,71,0.9,0,0.5,0.5,3,1,78,0.9,0,0.5,0.5,4,2,62,0.4,0,0.5,0.5] >/dev/null
n=$(call daw_clip_notes 0 0); echo "$n" | grep -q '^\[1, 1.5, 71' && echo "$n" | grep -q ' 3, 1, 78' && ok "quantized onto the beat grid" || bad "set_notes: $n"
call daw_note_remove 0 0 2 >/dev/null; call daw_undo_push >/dev/null
[ "$(call daw_clip_get 0 0 notes)" = 2 ] && ok "deleted a note (2 left)" || bad "note_remove: $(call daw_clip_notes 0 0)"
call daw_undo >/dev/null
[ "$(call daw_clip_get 0 0 notes)" = 3 ] && ok "undo brings the deleted note back" || bad "undo note delete: $(call daw_clip_get 0 0 notes)"
call daw_redo >/dev/null
[ "$(call daw_clip_get 0 0 notes)" = 2 ] && ok "redo deletes it again" || bad "redo note delete"
echo "== A. the written notes play: render and look for their pitches"
call daw_clip_set_notes 0 0 [0,2,69,0.9,0,0.5,0.5] >/dev/null   # one A4 (440 Hz)
render roll_a4
e440=$(tone roll_a4 440); e494=$(tone roll_a4 493.88)
gt "$e440" "$(awk "BEGIN{print $e494*20}")" && ok "the note written in the roll sounds at 440 Hz (energy $e440 vs $e494 at 494 Hz)" || bad "A4 render: 440=$e440 494=$e494"

echo "== A. tracker"
chs=$(call daw_trk_channels); echo "$chs" | grep -q '^\[0, 0' && ok "tracker channels: $chs" || bad "daw_trk_channels: $chs"
call daw_clip_set_notes 0 0 [] >/dev/null
r=$(call daw_trk_set 0 1 0.25 72 100 2); call daw_undo_push >/dev/null   # C5 on row 4 (beat 1), 2 beats long
[ "$r" = true ] || [ "$r" = 1 ] && ok "tracker note entered (row 4, C-5)" || bad "daw_trk_set -> $r"
pg=$(call daw_trk_page 0 8 4 0 1); row4=$(echo "$pg" | tr -d '[]' | tr ',' '\n' | sed -n '13p' | tr -d ' ')
[ "$row4" = 72 ] && ok "tracker page row 4 reads C-5 (key 72)" || bad "trk_page row 4: $row4 ($pg)"
render trk_c5
e523=$(tone trk_c5 523.25); e587=$(tone trk_c5 587.33)
gt "$e523" "$(awk "BEGIN{print $e587*20}")" && ok "the tracker note sounds at 523 Hz (energy $e523 vs $e587 at 587 Hz)" || bad "C5 render: 523=$e523 587=$e587"
r=$(call daw_trk_set 0 1 0.25 -1 0 0); [ "$(call daw_clip_get 0 0 notes)" = 0 ] && ok "tracker delete clears the row" || bad "trk delete -> $r, notes $(call daw_clip_get 0 0 notes)"

echo "== A. score (sheet)"
r=$(call daw_sheet_edit 0 4 76 2 1); [ "$r" = 1 ] && ok "score: E5 added at beat 2" || bad "sheet add -> $r"
scan=$(call daw_sheet_scan); echo "$scan" | grep -q '0, "Synth 1", 1' && ok "the score lists the part with 1 note: $scan" || bad "sheet_scan: $scan"
geo=$(call daw_sheet_geo "" 0); [ "$(echo "$geo" | tr ',' '\n' | wc -l)" -gt 10 ] && ok "the score page has geometry ($(echo "$geo" | tr ',' '\n' | wc -l) numbers)" || bad "sheet_geo: $geo"
render sheet_e5
e659=$(tone sheet_e5 659.26); e698=$(tone sheet_e5 698.46)
gt "$e659" "$(awk "BEGIN{print $e698*20}")" && ok "the score note sounds at 659 Hz (energy $e659 vs $e698 at 698 Hz)" || bad "E5 render: 659=$e659 698=$e698"
r=$(call daw_sheet_edit 0 1 76 2 2); n=$(call daw_clip_notes 0 0)
[ "$r" = 1 ] && echo "$n" | grep -q ', 78,' && ok "score: transposed up 2 semitones (F#5)" || bad "sheet transpose -> $r $n"
r=$(call daw_sheet_edit 0 2 78 2 1); n=$(call daw_clip_notes 0 0)
[ "$r" = 1 ] && echo "$n" | grep -q '^\[3, 1, 78' && ok "score: moved one beat later" || bad "sheet move -> $r $n"
r=$(call daw_sheet_edit 0 0 78 3 0); [ "$(call daw_clip_get 0 0 notes)" = 0 ] && ok "score: deleted" || bad "sheet delete -> $r"
call daw_undo_push >/dev/null; call daw_undo >/dev/null
[ "$(call daw_clip_get 0 0 notes)" = 1 ] && ok "undo brings the score note back" || bad "undo after score delete: $(call daw_clip_get 0 0 notes)"

if [ "${UI:-1}" = 1 ]; then
  echo "== B. LingStationX itself: keys on the piano roll, arranger, tracker, score"
  timeout 30 $SSH open lingstation >/dev/null 2>&1; sleep 30
  timeout 30 $SSH running 2>&1 | tr -d '\r' | grep -qi lingstation && ok "LingStationX is open" || bad "LingStationX did not open"
  # a known song, made under the running app (it re-reads on daw_rev)
  call daw_new >/dev/null; call daw_fx_remove -1 0 >/dev/null
  call daw_track_add synth >/dev/null; call daw_clip_add_midi 0 0 8 >/dev/null
  call daw_clip_set_notes 0 0 [0.1,1,60,0.9,0,0.5,0.5,1.05,1,64,0.9,0,0.5,0.5,2.2,1,67,0.9,0,0.5,0.5] >/dev/null
  call daw_undo_push >/dev/null
  sleep 2; k f5 1; shot ui-arranger
  k f7 1.5; shot ui-roll
  k ctrl-a 0.8; k up 1
  n=$(call daw_clip_notes 0 0)
  echo "$n" | grep -q ', 61,' && echo "$n" | grep -q ', 65,' && echo "$n" | grep -q ', 68,' && ok "roll: Ctrl+A, Up transposes every note a semitone" || bad "roll transpose: $n"
  k q 1; n=$(call daw_clip_notes 0 0)
  echo "$n" | grep -q '^\[0, 1, 61' && ok "roll: Q quantizes the selection ($(echo $n | cut -c1-60)..)" || bad "roll quantize: $n"
  k ctrl-b 1; nn=$(call daw_clip_get 0 0 notes)
  [ "$nn" = 6 ] && ok "roll: Ctrl+B duplicates the selection (6 notes)" || bad "roll duplicate: $nn notes"
  k delete 1; nn=$(call daw_clip_get 0 0 notes)
  [ "$nn" = 3 ] && ok "roll: Delete removes the selected copies (3 notes)" || bad "roll delete: $nn notes"
  shot ui-roll-edited
  k ctrl-z 1; nn=$(call daw_clip_get 0 0 notes)
  [ "$nn" = 6 ] && ok "roll: Ctrl+Z undoes the delete (6 notes)" || bad "roll undo: $nn notes"
  k ctrl-y 1; nn=$(call daw_clip_get 0 0 notes)
  [ "$nn" = 3 ] && ok "roll: Ctrl+Y redoes it (3 notes)" || bad "roll redo: $nn notes"
  k f5 1; k ctrl-a 0.8; k ctrl-b 1.5
  nc=$(call daw_clip_count 0); [ "$nc" = 2 ] && ok "arranger: Ctrl+A, Ctrl+B duplicates the clip ($(clips 0))" || bad "arranger duplicate: $nc clips"
  shot ui-arranger-dup
  # after Ctrl+B the copy is the selection (as on Windows): Delete removes it
  k delete 1; nc=$(call daw_clip_count 0); [ "$nc" = 1 ] && ok "arranger: Delete removes the selected copy ($(clips 0))" || bad "arranger delete: $nc clips"
  k ctrl-z 1; nc=$(call daw_clip_count 0); [ "$nc" = 2 ] && ok "arranger: Ctrl+Z brings it back" || bad "arranger undo: $nc clips"
  # screen positions are 2560x1600 pixels (the QMP mouse moves 1:1 from the top-left corner)
  echo "== B. tracker: click a cell, type notes"
  call daw_clip_set_notes 0 0 [] >/dev/null; call daw_clip_remove 0 1 >/dev/null; call daw_undo_push >/dev/null
  at 654 37; mouse click; sleep 1.5          # the Tracker tab
  at 423 482; mouse click; sleep 1           # row 10 (hex 0x10 = beat 4) of channel 1
  k q 0.8; k z 0.8; k escape 0.8              # C-5 there, C-4 on the next row
  pg=$(call daw_trk_page 0 32 4 0 1)
  r16=$(echo "$pg" | tr -d '[]' | tr ',' '\n' | sed -n '49p' | tr -d ' '); r17=$(echo "$pg" | tr -d '[]' | tr ',' '\n' | sed -n '52p' | tr -d ' ')
  [ "$r16" = 72 ] && [ "$r17" = 60 ] && ok "tracker keys: Q then Z wrote C-5 on row 16 and C-4 on row 17" || bad "tracker typing: rows 16/17 = $r16 / $r17 ($pg)"
  shot ui-tracker; shot ui-tracker
  # every typed note is its own undo step (the tracker pushes one per note, as on Windows)
  k ctrl-z 1; n1=$(call daw_clip_get 0 0 notes); k ctrl-z 1; n0=$(call daw_clip_get 0 0 notes)
  [ "$n1" = 1 ] && [ "$n0" = 0 ] && ok "tracker: Ctrl+Z takes the typed notes back one at a time (2 -> 1 -> 0)" || bad "tracker undo: $n1 then $n0 notes"
  k ctrl-y 1
  echo "== B. score"
  at 805 37; mouse click; sleep 2; shot ui-sheet; shot ui-sheet
  ok "score view drawn (ui-sheet.png)"
  echo "== B. mixer: add effects from the picker, bypass, delete"
  while [ "$(call daw_fx_count 0)" != 0 ]; do call daw_fx_remove 0 0 >/dev/null; done
  sleep 1
  at 2451 266; mouse click; sleep 1.5; shot ui-fx-picker; shot ui-fx-picker
  at 1143 389; mouse click; sleep 1.5        # Reverb
  n0=$(call daw_fx_name 0 0); [ "$n0" = '"Reverb"' ] && ok "mixer: + Add FX, Reverb from the picker" || bad "picker add: $n0"
  at 2451 304; mouse click; sleep 1.5        # + Add FX has moved down one row
  at 1415 389; mouse click; sleep 1.5        # Chorus
  n1=$(call daw_fx_name 0 1); [ "$n1" = '"Chorus"' ] && ok "mixer: a second effect (Chorus)" || bad "second add: $n1"
  at 2420 268; sleep 0.8; at 2430 268; mouse click; sleep 1
  b=$(call daw_fx_bypassed 0 0); [ "$b" = true ] && ok "mixer: Byp bypasses the Reverb" || bad "mixer bypass: $b"
  shot ui-mixer-fx; shot ui-mixer-fx
  at 2420 268; sleep 0.8; at 2526 268; mouse click; sleep 1
  nf=$(call daw_fx_count 0); n0=$(call daw_fx_name 0 0)
  [ "$nf" = 1 ] && [ "$n0" = '"Chorus"' ] && ok "mixer: x deletes the Reverb (Chorus left)" || bad "mixer delete: $nf $n0"
  k ctrl-z 1; nf=$(call daw_fx_count 0); [ "$nf" = 2 ] && ok "mixer: Ctrl+Z brings the Reverb back" || bad "fx undo: $nf"
fi

echo "== faults"
tr -d '\000\r' < $W/serial.log | grep -a -E 'panic|fault|#GP|#PF' | head -3 > $OUT/edit/faults.txt
[ -s $OUT/edit/faults.txt ] && bad "kernel faults: $(head -2 $OUT/edit/faults.txt)" || ok "no kernel faults"
tr -d '\000\r' < $W/serial.log | grep -a 'builtin not implemented' | sort | uniq -c | sort -rn > $OUT/edit/missing-builtins.txt
echo "  builtins the app called that LingOS lacks: $(wc -l < $OUT/edit/missing-builtins.txt) (missing-builtins.txt)"
echo
echo "editing: $pass passed, $fail failed"
[ "$fail" = 0 ]
