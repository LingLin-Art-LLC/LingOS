# phase 1: the Terminal (no music may start)
mark term_open
for i in $(seq 13); do k right 0.25; done; k ret 4
shot term0
sleep 8
mark term_8s
# resize the WM terminal from its bottom-right corner, then close it
at 1540 158; m click; sleep 3
mark term_closed
# phase 2: Files (dock: Files is index 2)
for i in $(seq 10); do k left 0.25; done; k ret 3
shot f0
# the music folder (seeded at the first terminal frame): select all, copy
k ctrl-l; for c in m u s i c; do k $c 0.2; done; k ret 2
k ctrl-a 1
shot f1
k c 1
# into home/live/Music, paste both
k ctrl-l; for c in h o m e slash l i v e slash shift-m u s i c; do k $c 0.2; done; k ret 2
k v 3
k n 1; for c in shift-b o x; do k $c 0.2; done; k ret 2
shot f2
# Shift+click a range (Anthem .. Pelipo)
at 650 355; m click; sleep 0.8
mv_to 650 379; m shiftclick; sleep 1
shot f3
# drag both onto Box
mv_to 650 379; m down; sleep 0.4
mv_to 650 365 0.3; mv_to 660 345 0.3; mv_to 670 333 1
shot f4
m up; sleep 1.5
shot f5
# double-click Box: it opens
mv_to 650 331; m dclick; sleep 2
shot f6
# Ctrl+click: Anthem, then add Pelipo
mv_to 650 331; m click; sleep 0.8
mv_to 650 355; m ctrlclick; sleep 1
shot f7
# double-click Pelipo: Now Playing
mv_to 650 355; m dclick; sleep 5
mark player_open
shot p0
mv_to 1100 445; m click; sleep 3
shot p1
m click; sleep 3
shot p2
m click; sleep 1
# Files back on top, then the Recent folder
mv_to 600 600; m click; sleep 1
mv_to 693 299; m click; sleep 2
shot r0
# resize Files from its corner grip
mv_to 1234 744; m down; sleep 0.4
mv_to 1300 790 0.3; mv_to 1380 840 0.3; mv_to 1434 864 1
m up; sleep 1.5
shot rs0
# file association: a .ling file opens in LingCoder (rename Anthem.wav -> t.ling first)
k ctrl-l; for c in h o m e slash l i v e slash shift-m u s i c slash shift-b o x; do k $c 0.2; done; k ret 2
mv_to 650 331; m click; sleep 1
k r 1; for c in t dot l i n g; do k $c 0.2; done; k ret 2
shot c0
mv_to 650 355; m dclick; sleep 20
shot c1
