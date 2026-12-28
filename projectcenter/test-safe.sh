#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Older text, a full disk and another app must never cost a person their source or their
# project. /small is a tiny disk.
set -euo pipefail
source /desktop/test-session.sh
sample=/small/Tidewatch
main=$sample/AppController.m
cp -r /src/projectcenter/sample/Tidewatch /small/
export MALLOC_PERTURB_=165 # so that memory used after it was freed is noticed

# Text from before UTF-8 was shown as an empty file, and Save then emptied it.
printf '// Mar\xe9e basse\n' >>"$sample/ChartView.m"
cp "$sample/ChartView.m" /tmp/older.m
start "$sample"
wait_for 20 "the project" window "Tidewatch — ProjectCenter"
sleep 1.5
click 290 562
shot older-notice .8
key Return
shot older
click 1000 314
wtype -s 60 "lost"
key ctrl s
sleep 1
cmp /tmp/older.m "$sample/ChartView.m" || fail "a file that is not UTF-8 was changed"
pass "older text is shown and is left as it is"

# Closing saves the window's place in the project file.
key ctrl n
wait_for 5 "the new file window" window "New File — ProjectCenter"
wtype -s 60 Logbook
key Return
sleep 1
key ctrl b # which saves the project
wait_for 20 "the class in the project file" grep -q Logbook "$sample/Tidewatch.pcproj/PC.project"
wait_for 60 "the build" test -x "$sample/Tidewatch.app/Tidewatch"
wait_for 20 "the build to end" gone make
sleep 1
cp -r "$sample/Tidewatch.pcproj" /tmp/project
dd if=/dev/zero of=/small/fill bs=1k 2>/dev/null || true
quit_app
cmp /tmp/project/PC.project "$sample/Tidewatch.pcproj/PC.project" || fail "a full disk emptied the project"
[[ -z $(find "$sample/Tidewatch.pcproj" -name '.lumen-*') ]] || fail "a full disk left a half written file"
rm /small/fill
pass "a full disk leaves the project file whole"

start "$sample"
wait_for 20 "the project" window "Tidewatch — ProjectCenter"
sleep 1.5
click 290 282 # AppController.m
click 1000 314
key End
wtype -s 60 " // mine"
sed -i '1i // theirs' "$main"
cp "$main" /tmp/theirs.m
key ctrl s
shot changed 1
cmp /tmp/theirs.m "$main" || fail "another app's change was replaced without asking"
key Escape
sleep .5
cmp /tmp/theirs.m "$main" || fail "Cancel changed the file"
[[ ! -e $sample/AppController\ \(2\).m ]] || fail "Cancel made a copy"
key ctrl s
sleep .6
key Return
wait_for 5 "this version" grep -qF ' // mine' "$main"
cmp /tmp/theirs.m "$sample/AppController (2).m" || fail "the other version was not kept"
pass "saving over another app's change keeps both versions"

click 1000 314
key End
wtype -s 60 " again"
rm "$main"
key ctrl s
shot deleted 1
[[ ! -e $main ]] || fail "a deleted file came back without asking"
key Return
wait_for 5 "the file to return" grep -qF ' // mine again' "$main"
[[ ! -e $sample/AppController\ \(3\).m ]] || fail "a copy was made of a missing file"
pass "saving a deleted file asks first"
quit_app
finish "ProjectCenter safe saving test"
