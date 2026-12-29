#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Drive ProjectCenter through a real editing session with a pointer and a keyboard.
set -euo pipefail
projects=$HOME/Documents/Projects
sample=$projects/Tidewatch
source /desktop/test-session.sh

# The sample also builds without ProjectCenter.
cp -r /src/projectcenter/sample/Tidewatch /tmp/plain
make -C /tmp/plain >/out/make.log 2>&1 || fail "plain make failed"
[[ -x /tmp/plain/Tidewatch.app/Tidewatch ]] || fail "plain make made no application"
grep -q warning: /out/make.log && fail "the sample compiles with warnings"
pass "sample builds with make alone, without warnings"

start
wait_for 20 "the welcome window" window "Welcome — ProjectCenter"
sleep 1
shot welcome .4 "380,268 840x500"
pid=$(pgrep -x ProjectCenter)
for part in gnustep-wayland Lumen.theme/Lumen ProjectCenterLumen.bundle/ProjectCenterLumen; do
    grep -q "$part" "/proc/$pid/maps" || fail "$part is not loaded"
done
exe=$(readlink -f "/proc/$pid/exe")
[[ $exe == /usr/local/lib/GNUstep/Applications/ProjectCenter.app/ProjectCenter ]] || fail "unexpected ProjectCenter binary: $exe"
pass "Private ProjectCenter runs on the native Wayland backend with the Lumen theme"

click 580 665
wait_for 10 "the sample window" window "Tidewatch — ProjectCenter"
[[ -f $sample/ChartView.m ]] || fail "the sample was not copied"
sleep 1
pass "Welcome copies and opens the sample"

# Drag past the minimum, then restore from the toolbar. Compare a strip of the file
# tree, away from the divider, pointer, editor caret and the window controls.
shot navigator
for step in "408 500" down "265 500" up; do echo "$step" >&3; sleep .12; done
shot navigator-folded
click 398 132
shot navigator-restored 1
key ctrl f
key ctrl 0
key Escape
shot navigator-key 1
key ctrl f
key ctrl 0
key Escape
shot navigator-key2 1
key F8
shot navigator-portrait .5 "160,40 920x950"
key ctrl f
key ctrl 0
key Escape
shot navigator-temporary .8 "160,40 920x950"
key F10
shot navigator-wide .5
key F9
shot navigator-narrow .5 "160,108 830x700"
key F10
shot navigator-wide2 .5
python3 - <<'PYTHON' || fail "drag and the toolbar did not fold and restore the navigator"
import cairo
def strip(name):
    image = cairo.ImageSurface.create_from_png("/out/navigator" + name + ".png")
    data = image.get_data()
    stride = image.get_stride()
    return b"".join(data[y * stride + 80:y * stride + 800] for y in range(92, 560))
before, folded, restored = map(strip, ("", "-folded", "-restored"))
changed = lambda a, b: sum(x != y for x, y in zip(a, b))
assert changed(before, folded) > 5000 and changed(before, restored) < 1500
assert changed(folded, strip("-key")) < 1500 and changed(before, strip("-key2")) < 1500
assert changed(before, strip("-portrait")) > 5000 and changed(before, strip("-narrow")) > 5000
assert changed(strip("-portrait"), strip("-temporary")) > 5000
assert changed(before, strip("-wide")) < 1500 and changed(before, strip("-wide2")) < 1500
PYTHON
pass "drag, toolbar and Ctrl+0 fold and restore the navigator"

# Zoom with a source caret and return to the same view with Ctrl+0.
click 1000 314
cp "$sample/AppController.m" /tmp/before-zoom.m
shot source-zoom-before
key ctrl equal
key ctrl plus
shot source-zoom-in
key ctrl minus
shot source-zoom-out
key ctrl 0
shot source-zoom-reset
cmp /tmp/before-zoom.m "$sample/AppController.m" || fail "source zoom edited the file"
python3 - <<'PYTHON' || fail "source zoom did not scale and reset the editor"
import cairo
def crop(name, x, y, w, h):
    image = cairo.ImageSurface.create_from_png(f"/out/source-zoom-{name}.png")
    data = image.get_data()
    stride = image.get_stride()
    return b"".join(data[row * stride + x * 4:row * stride + (x + w) * 4] for row in range(y, y + h))
def change(a, b, box):
    return sum(i != j for i, j in zip(crop(a, *box), crop(b, *box)))
source = (310, 145, 510, 200)
assert change("before", "in", source) > 5000
assert change("in", "out", source) > 2000
assert change("before", "reset", source) < 1500
assert change("before", "in", (20, 212, 180, 240)) < 1500
percentage = (1229, 802, 38, 17)
assert change("before", "in", percentage) > 150
assert change("in", "out", percentage) > 50
assert change("before", "reset", percentage) < 100
PYTHON
pass "source zoom changes text and Ctrl+0 resets it with the sidebar open"

# Change the window title on line 5, then save.
click 1000 314
key End; key Left; key Left
wtype " Live"
key ctrl s
wait_for 5 "the saved edit" grep -qF 'WindowTitle = @"Tidewatch Live";' "$sample/AppController.m"
pass "typing and saving changes the file on disk"

wait_for 5 "the exported menu" grep -aq DBusMenu "$XDG_RUNTIME_DIR/lumen-active"
pass "the compositor receives the application menu"

# Replace All matches case, and one undo restores the file.
cp "$sample/AppController.m" /tmp/before.m
key ctrl f
wtype label
click 860 241
wtype caption
click 1057 241
key ctrl s
wait_for 5 "the replacement" grep -q captionWithFrame "$sample/AppController.m"
grep -q 'setLabel:' "$sample/AppController.m" || fail "Replace All changed setLabel:"
key Escape
key ctrl z
key ctrl s
wait_for 5 "the undone replacement" cmp /tmp/before.m "$sample/AppController.m"
pass "Replace All matches case and undoes in one step"
key ctrl Home
click 1000 314

# A broken line must fail the build and lead back to itself.
key End; key Return
wtype "int broken = ;"
key ctrl b
wait_for 5 "autosave before the build" grep -qx "int broken = ;" "$sample/AppController.m"
sleep 4
[[ ! -e $sample/Tidewatch.app/Tidewatch ]] || fail "a broken project produced an application"
shot issues
click 900 440
click 900 745
key ctrl slash
key ctrl s
wait_for 5 "the commented line" grep -qx "// int broken = ;" "$sample/AppController.m"
pass "a compiler error is listed, and choosing it returns to the line"

key ctrl r
wait_for 40 "the running sample" pgrep -x Tidewatch
wait_for 10 "the edited sample window" window "Tidewatch Live"
child=$(pgrep -x Tidewatch)
grep -q gnustep-wayland "/proc/$child/maps" || fail "the sample does not use the Wayland backend"
shot running 1.5
pass "Run builds the fixed project and opens the edited application"
# The sample window has the focus, so use the toolbar.
click 558 132
click 558 132
wait_for 10 "the sample to stop" gone Tidewatch
pass "Stop ends the application"

# Open the chart source from the navigator.
key ctrl j
click 290 562
shot editor 1

key ctrl+shift N
wait_for 5 "the new project window" window "New Project — ProjectCenter"
key ctrl a
wtype Harborlog
shot new-project
key Return
wait_for 10 "the new project" window "Harborlog — ProjectCenter"
sleep 1
key ctrl n
wait_for 5 "the new file window" window "New File — ProjectCenter"
wtype Logbook
shot new-file
key Return
wait_for 5 "the new class" test -f "$projects/Harborlog/Logbook.m"
sleep 1
key ctrl r
wait_for 40 "the new application" pgrep -x Harborlog
wait_for 10 "the new form window" window "Harborlog: Harborlog"
sleep .6
key Return
shot template
[[ -f $projects/Harborlog/Logbook.h ]] || fail "the header was not created"
grep -q Logbook.m "$projects/Harborlog/GNUmakefile" || fail "the class is not in the makefile"
compgen -G "$projects/Harborlog/obj/*/Logbook.m.o" >/dev/null || fail "the new class was not compiled"
pass "a new project with a new class builds and runs"
key ctrl w
wait_for 10 "the new application to stop" gone Harborlog
sleep .5
key ctrl w
window "Harborlog — ProjectCenter" || fail "Close Tab closed the whole project"
key ctrl+shift W
sleep 1

# Escape in the save panel must not lose work.
click 480 174
click 1000 314
key End
wtype " // kept"
key ctrl q
sleep 1
key Escape
sleep .5
pgrep -x ProjectCenter >/dev/null || fail "Escape in the save panel ended the application"
key ctrl s
wait_for 5 "the kept edit" grep -qF '"Tidewatch Live"; // kept' "$sample/AppController.m"
quit_app
[[ ! -e $HOME/PCExample ]] || fail "upstream's scratch project was created"
pass "quitting asks about unsaved files, and Escape keeps them"

start "$sample"
wait_for 20 "the reopened project" window "Tidewatch — ProjectCenter"
sleep 1.5
click 1260 132
shot inspector 1
quit_app
printf 'dark 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance"
start "$sample"
wait_for 20 "the dark window" window "Tidewatch — ProjectCenter"
shot dark 2
printf 'light 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1
printf 'dark 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep 1
pgrep -x ProjectCenter >/dev/null || fail "ProjectCenter closed during live appearance switch"
quit_app
pass "a project opens from the command line, in light and dark"

# Create a visual app, edit the real object archive and run the saved result.
start
wait_for 15 welcome window "Welcome — ProjectCenter"
sleep 1
click 580 430
wait_for 5 "the visual project form" window "New Project — ProjectCenter"
sleep .5
key ctrl a
wtype Sunshine
shot visual-creator .4 "480,258 640x520"
key Return
wait_for 15 "the interface in Interface Builder" window "MainMenu.gorm — Interface Builder"
sleep 1
visual="$projects/Sunshine"
archive="$visual/Resources/MainMenu.gorm/objects.gorm"
before=$(sha256sum "$archive")
controller=$(sha256sum "$visual"/AppController.{h,m})
echo "800 455" >&3
sleep .1
for step in down up down up; do echo "$step" >&3; sleep .04; done
sleep .5
wtype -s 200 "Guest"
key Return
sleep .4
echo "800 485" >&3
sleep .1
for step in down up down up; do echo "$step" >&3; sleep .04; done
sleep .5
wtype -s 200 "Robin"
key Return
key ctrl s
sleep 1
shot visual-saved .6 "0,0 1600x1000"
[[ $controller == "$(sha256sum "$visual"/AppController.{h,m})" ]] || fail "Interface Builder changed the controller"
[[ $before != "$(sha256sum "$archive")" ]] || fail "Interface Builder did not save the edit"
wlrctl toplevel minimize app_id:InterfaceBuilder
sleep .6
shot visual-editor
key ctrl+shift D
sleep .6
[[ $(pgrep -fc '/InterfaceBuilder\.app/InterfaceBuilder') == 1 ]] || fail "Design opened a second copy of the same interface"
wlrctl toplevel minimize app_id:InterfaceBuilder
sleep .6
key ctrl r
wait_for 30 "the visual application" window "Sunshine: Sunshine"
sleep .6
click 663 533
shot visual-greet
# shellcheck disable=SC2046
gcc $(gnustep-config --objc-flags) -std=gnu11 -I"$visual" -o /tmp/check-interface \
    /src/projectcenter/test-interface.m "$visual/AppController.m" $(gnustep-config --gui-libs)
timeout 10 /tmp/check-interface "$visual/Sunshine.app/Resources/MainMenu.gorm" \
    -GSBackend libgnustep-wayland -GSTheme /work/build/Lumen.theme -GSSuppressAppIcon YES \
    || fail "the built interface lost its edited value or connections"
pass "Interface Builder preserves source and connections and the new label becomes the accessible name"
key ctrl+shift W
pkill -f '/InterfaceBuilder\.app/InterfaceBuilder'
wait_for 10 "the visual application to stop" gone Sunshine
quit_app

# Create the collection starter using the same template picker as the form.
printf 'light 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance"
start
wait_for 15 welcome window "Welcome — ProjectCenter"
sleep .8
click 580 494
wait_for 5 "the reader project form" window "New Project — ProjectCenter"
sleep .5
click 720 394
key Down
key Down
shot picker .3 "480,258 640x520"
key Return
window "New Project — ProjectCenter" || fail "the picker submitted the form"
click 740 485
key ctrl a
wtype Birdbook
shot reader-creator .4 "480,258 640x520"
key Return
wait_for 10 "the collection project" window "Birdbook — ProjectCenter"
grep -q LMReader "$projects/Birdbook/AppController.m" || fail "wrong starter"
sleep .8
key ctrl r
wait_for 35 "the generated reader" window "Birdbook: Birdbook"
sleep .6
key Down
key Down
key Return
shot reader .5 "364,278 872x480"
key Escape
key ctrl r
printf 'dark 4263eb 0\n' >"$XDG_RUNTIME_DIR/lumen-appearance"
shot reader-dark 1 "364,278 872x480"
key ctrl w
wait_for 10 "the reader to stop" gone Birdbook
sleep .6
key ctrl w
wait_for 10 "ProjectCenter to quit" gone ProjectCenter
wait "$pc_pid" || fail "ProjectCenter did not exit cleanly"
pass "a new collection project builds and runs with the shared reader"

# Slow a real local build so that each close has a known active owner.
sample=/tmp/Tidewatch
cp -r /src/projectcenter/sample/Tidewatch "$sample"
printf '\nbefore-all::\n\t@touch /tmp/build-started\n\t@sleep 9\n' >>"$sample/GNUmakefile.postamble"
start "$sample"
wait_for 15 project window "Tidewatch — ProjectCenter"
sleep .9
key ctrl b
wait_for 10 "live build" test -e /tmp/build-started
key ctrl+shift W
wait_for 5 "activity controls" window "Activity — Tidewatch"
shot activity .25 "564,362 472x276"
key ctrl q
shot quit-review .6 "420,260 760x520"
key Escape
sleep .5
window "Activity — Tidewatch" || fail "Cancel lost the activity"
key Return
wait_for 5 "project reactivation" window "Tidewatch — ProjectCenter"
wait_for 25 "completed build" test -x "$sample/Tidewatch.app/Tidewatch"
sleep 1
window "Tidewatch — ProjectCenter" || fail "a completed build closed the reopened project"
rm /tmp/build-started
key ctrl b
wait_for 10 "second build" test -e /tmp/build-started
key ctrl+shift W
wait_for 5 "second activity" window "Activity — Tidewatch"
wait_for 25 "automatic exit after build" gone ProjectCenter
wait "$pc_pid" || fail "ProjectCenter did not exit cleanly"
pass "Close keeps build controls, Quit can cancel, reopening wins and final completion exits"

start "$sample"
wait_for 15 project window "Tidewatch — ProjectCenter"
sleep .8
rm /tmp/build-started
key ctrl b
wait_for 10 "build to interrupt" test -e /tmp/build-started
key ctrl+shift W
wait_for 5 "live build window" window "Activity — Tidewatch"
key ctrl q
sleep .5
click 742 540
wait_for 15 "stop confirmation and quit" gone ProjectCenter
wait "$pc_pid" || fail "ProjectCenter did not exit cleanly"
pass "Stop and Quit waits for the active worker to finish"

finish "ProjectCenter session test"
