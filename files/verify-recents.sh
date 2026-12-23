# SPDX-License-Identifier: GPL-2.0-or-later
# Sourced from verify-persist.sh inside a disposable personal Wayland session.
test "$LUMEN_SESSION_TEST" = 1
test "$LUMEN_PERSONAL" = 1
trap 'echo "Files Recents failed on line $LINENO" >&2; grim /out/failure.png' ERR
PYTHONPATH=/desktop python3 - <<'PY'
from datetime import datetime, timedelta
import json
from zipfile import ZipFile
from pathlib import Path
from recent_history import recent_directory

root = Path.home() / 'Documents'
rows = []
today = datetime.now()
midnight = today.replace(hour=0,minute=0,second=0,microsecond=0)
for i, (name, days) in enumerate([
    ('Projects/LumenStep/README.md', 0), ('Notes/Trip itinerary.txt', 0),
    ('Assets/Afterglow.png', 0), ('Projects/GNUstep/README.md', 1),
    ('Notes/Meeting notes.md', 1), ('Archive/Design review.md', 4),
    ('Archive/Reading list.txt', 14),
]):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    if name.endswith('.png'):
        path.write_bytes(Path('/seed/Afterglow.png').read_bytes())
    else:
        path.write_text('# ' + path.stem + '\n\nA sample document for the Files walkthrough.\n')
    used = midnight - timedelta(days=days) + timedelta(hours=19-i, minutes=17)
    if not days:
        used = midnight + (today-midnight) * (1-i*.18)
    rows.append(dict(path=str(path), app='Preview' if name.endswith('.png') else 'Editor',
                     timestamp=used.timestamp()))
with ZipFile(root / 'Photos.zip', 'w') as archive:
    for i in range(200):
        archive.writestr('Album/image-%d.txt' % i, 'Sample')
directory = recent_directory()
directory.mkdir(parents=True, mode=0o700, exist_ok=True)
state = directory / 'history.json'
state.write_text(json.dumps(dict(items=rows)))
state.chmod(0o600)
for i in range(250):
    (root / 'Projects/LumenStep' / ('generated-%d.o' % i)).touch()
PY
native_launch
sleep .6
grep -q 'Files: Documents,' /out/Files.log
click 320 283
sleep .45
grep -q 'Files: Recents, 7 items' /out/Files.log
click 534 368
point 1599 999
grim /out/recents.png
wtype -s 80 -M ctrl -M shift -k c -m shift -m ctrl
sleep .5
grep -q 'FilesCopyPath: .*/LumenStep/README.md' /out/Files.log
wtype -k space
sleep .5
expect_active LumenFiles
grim /out/quick-look.png
wtype -k Escape
sleep .4
wtype -M ctrl -k f -m ctrl
wtype -d 50 'gnustep readme'
sleep .4
grep -q 'Files: Recents, 1 items, query <gnustep readme>' /out/Files.log
wtype -k Return -k Home
sleep .35
wtype -M alt -k Up -m alt
sleep .5
grep -q 'Files: GNUstep, 1 items' /out/Files.log
wtype -M alt -k Left -m alt
sleep .45
wtype -s 80 -M ctrl -M shift -k c -m shift -m ctrl
sleep .35
grep -q 'FilesCopyPath: .*/GNUstep/README.md' /out/Files.log
wtype -k Escape
sleep .4
echo 'dark 4263EB 1' >"$XDG_RUNTIME_DIR/lumen-appearance"
sleep .6
grim /out/dark.png
wtype -k Home -k Delete -M shift -k Delete -m shift -k F2
wtype -M ctrl -k c -k v -M shift -k d -m shift -m ctrl
sleep .4
test -f "$HOME/Documents/Projects/LumenStep/README.md"
test "$(find "$HOME/Documents/Projects/LumenStep" -type f | wc -l)" = 251
invoke_menu_label 'Remove from Recents'
sleep .5
grep -q 'Files: Recents, 6 items' /out/Files.log
test -f "$HOME/Documents/Projects/LumenStep/README.md"
wtype -M ctrl -k d -m ctrl
sleep .35
if defaults read LumenFiles LumenFilesFavorites | grep -q 'lumen://Recents'; then exit 1; fi
click 320 283
invoke_menu_label 'Recents'
sleep .4
grep 'items, query' /out/Files.log | tail -1 | grep -q 'Files: Recents, 6 items'
invoke_menu_label 'Restore Default Favorites'
defaults read LumenFiles LumenFilesFavorites | grep -q 'lumen://Recents'
PYTHONPATH=/desktop python3 -c 'from recent_history import clear_recent_history; assert clear_recent_history()'
sleep .65
grep 'items, query' /out/Files.log | tail -1 | grep -q 'Files: Recents, 0 items'
grim /out/empty.png
# Exercise the actual Files producer. Only the archive should enter history.
wtype -M ctrl -k l -m ctrl -s 150 -d 10 "$HOME/Documents/Photos.zip" -k Return
sleep .6
grep -q 'FilesArchive: browse Photos.zip' /out/Files.log
wtype -M ctrl -k u -m ctrl
for _ in {1..60}; do
    test ! -f "$HOME/Documents/Album/image-199.txt" || break
    sleep .1
done
test -f "$HOME/Documents/Album/image-199.txt"
sleep .4
invoke_menu_label 'Recents'
sleep .4
grep 'items, query' /out/Files.log | tail -1 | grep -q 'Files: Recents, 1 items'
wtype -k Home -s 80 -M ctrl -M shift -k c -m shift -m ctrl
sleep .5
grep -q 'FilesCopyPath: .*/Photos.zip' /out/Files.log
wtype -k F10
sleep .5
grim /out/compact.png
wtype -M alt -k Up -m alt
sleep .45
grep -q 'FilesPath: revealed .*/Photos.zip' /out/Files.log
wtype -M alt -k Left -m alt
sleep .5
wtype -s 80 -M ctrl -M alt -k n -m alt -m ctrl
sleep 1.35
grep -q 'FilesBeside: window' /out/Files.log
wtype -s 80 -M ctrl -M shift -k c -m shift -m ctrl
sleep .5
test "$(grep -c 'FilesCopyPath: .*/Photos.zip' /out/Files.log)" -ge 2
grim /out/beside.png
# Privacy changes must reach the original Recents window even while it is inactive.
PYTHONPATH=/desktop python3 -c 'from recent_history import recent_preferences, set_recent_preferences; assert set_recent_preferences(dict(recent_preferences(), enabled=False))'
sleep .65
grep 'Files: Recents,' /out/Files.log | tail -1 | grep -q '0 items'
test -f "$HOME/Documents/Photos.zip"
wtype -M ctrl -k q -m ctrl
for _ in {1..30}; do
    if ! wlrctl toplevel list | grep -q '^LumenFiles:'; then break; fi
    sleep .1
done
if wlrctl toplevel list | grep -q '^LumenFiles:'; then exit 1; fi
if grep -Ei 'exception|unrecognized selector' /out/Files.log; then exit 1; fi
echo 'Verified Recents, search, selection, Quick Look, reveal, back, safe removal, restore, clear, extraction and Open Beside' >/out/passed
