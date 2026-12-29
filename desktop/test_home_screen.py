# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for Home Screen launchers, app groups, smart reflow, Trash & universal search."""
from __future__ import annotations

import json
import os
from pathlib import Path
import random
import re
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()

import desktop_trash
import launcher
import launcher_search
import recall
import tile_pairs
import widgets


class _FakeWorkspaces:
    def __init__(self, count: int = 3, active: int = 0):
        self.count = count
        self.active = active
        self.listeners = []

    @property
    def workspaces(self):
        return [{'index': i, 'name': f'Workspace {i + 1}', 'active': i == self.active} for i in range(self.count)]

    def add_listener(self, fn):
        self.listeners.append(fn)

    def remove_listener(self, fn):
        if fn in self.listeners:
            self.listeners.remove(fn)

    def switch(self, *, index: int | None = None, **_):
        if index is not None and 0 <= index < self.count:
            self.active = index
            for fn in list(self.listeners):
                fn({'count': self.count, 'active': self.active})
            return True
        return False

    def switch_relative(self, delta: int) -> bool:
        return self.switch(index=max(0, min(self.count - 1, self.active + delta)))

    def create(self, name: str | None = None, switch: bool = True) -> bool:
        if self.count >= 8:
            return False
        self.count += 1
        if switch:
            self.active = self.count - 1
        for fn in list(self.listeners):
            fn({'count': self.count, 'active': self.active})
        return True

    def shrink(self, new_count: int) -> None:
        self.count = max(1, new_count)
        self.active = min(self.active, self.count - 1)
        for fn in list(self.listeners):
            fn({'count': self.count, 'active': self.active})


class HomeScreenTests(unittest.TestCase):
    def _broker(self, workspaces=None):
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        root = Path(td.name)
        desktop = SimpleNamespace(workspaces=workspaces) if workspaces is not None else None
        broker = widgets.WidgetBroker(desktop, personal=True, widgets_dir=root / 'widgets', runtime_dir=root / 'run')
        self.addCleanup(broker.shutdown)
        broker.set_mock_outputs([{'name': 'eDP-1', 'display_id': 'edid-1', 'label': 'Built-in', 'width': 1440, 'height': 900, 'primary': True}])
        return broker, root

    def test_app_launchers_groups_and_undo(self):
        broker, _ = self._broker(_FakeWorkspaces())
        r1 = broker.install_app_launcher('org.lumenstep.files.desktop', x=48, y=72, output='eDP-1')
        self.assertTrue(r1['ok'])
        a1 = r1['widget_id']
        self.assertEqual(broker._placed[a1].kind, 'app')
        self.assertEqual(broker._placed[a1].size, 'icon')

        # Drop second app onto first -> unnamed 2-app group.
        r2 = broker.install_app_launcher('org.lumenstep.mail.desktop', x=48, y=72, output='eDP-1', allow_merge=True)
        self.assertTrue(r2['ok'] and r2.get('merged'))
        gid = r2['widget_id']
        self.assertEqual(gid, a1)
        self.assertEqual(broker._placed[gid].kind, 'group')
        self.assertEqual(broker._placed[gid].group_name, '')
        self.assertEqual(broker._placed[gid].group_apps, ['org.lumenstep.files.desktop', 'org.lumenstep.mail.desktop'])

        # Duplicate drop does not duplicate entry; adding 3rd, 4th, 5th appends.
        broker.install_app_launcher('org.lumenstep.mail.desktop', x=48, y=72, output='eDP-1', allow_merge=True)
        for did in ('org.lumenstep.notes.desktop', 'org.lumenstep.calendar.desktop', 'org.lumenstep.contacts.desktop'):
            broker.install_app_launcher(did, x=48, y=72, output='eDP-1', allow_merge=True)
        self.assertEqual(len(broker._placed[gid].group_apps), 5)

        # Rename strips control characters; reorder moves entries.
        broker.group_rename(gid, 'Work\nApps\t')
        self.assertEqual(broker._placed[gid].group_name, 'WorkApps')
        broker.group_reorder(gid, 0, 2)
        self.assertEqual(broker._placed[gid].group_apps[2], 'org.lumenstep.files.desktop')

        # Remove & undo preserves group_name and group_apps without bundle dir.
        broker.remove_widget(gid)
        self.assertNotIn(gid, broker._placed)
        restored = broker.undo_remove_widget()
        self.assertTrue(restored['ok'])
        self.assertEqual(broker._placed[gid].group_name, 'WorkApps')
        self.assertEqual(len(broker._placed[gid].group_apps), 5)

        # Remove from group until 1 left -> collapses to standalone app.
        for _ in range(3):
            broker.group_extract_app(gid, 0, place_on_desktop=False)
        self.assertEqual(broker._placed[gid].kind, 'group')
        broker.group_extract_app(gid, 0, place_on_desktop=False)
        self.assertEqual(broker._placed[gid].kind, 'app')
        self.assertEqual(broker._placed[gid].group_name, '')

        # Extract from a fresh group back onto the desktop.
        broker.install_app_launcher('org.lumenstep.editor.desktop', x=broker._placed[gid].x, y=broker._placed[gid].y, output='eDP-1')
        self.assertEqual(broker._placed[gid].kind, 'group')
        res_u = broker.group_ungroup(gid)
        self.assertTrue(res_u['ok'])
        self.assertNotIn(gid, broker._placed)
        self.assertEqual(len(res_u['placed']), 2)

    def test_zero_overlap_smart_reflow_invariant(self):
        broker, _ = self._broker(_FakeWorkspaces())
        cat = {c['template_id']: c['bundle'] for c in widgets.builtin_catalog()}
        rng = random.Random(42)
        for _ in range(5):
            broker.install_widget(cat['scallop-clock'], size='small', output='eDP-1')
        for idx in range(6):
            broker.install_app_launcher(f'app{idx}.desktop', output='eDP-1')

        # Randomly drop widgets and resize — never allow overlap on same output/workspace.
        ids = list(broker._placed.keys())
        for _ in range(30):
            wid = rng.choice(ids)
            w = broker._placed[wid]
            tx = rng.randrange(24, 1100, 24)
            ty = rng.randrange(60, 620, 24)
            broker._handle_client_op({'op': 'widget_move', 'widget_id': wid, 'x': tx, 'y': ty, 'output': 'eDP-1'})
            ids = list(broker._placed.keys())
            rects = [
                (item.widget_id, item.x, item.y, *widgets.ITEM_SIZE_DIMENSIONS[item.size])
                for item in broker._placed.values()
                if not item.retired and item.output == 'eDP-1'
            ]
            for i in range(len(rects)):
                for j in range(i + 1, len(rects)):
                    _, ax, ay, aw, ah = rects[i]
                    _, bx, by, bw, bh = rects[j]
                    self.assertFalse(
                        broker._rects_overlap(ax, ay, aw, ah, bx, by, bw, bh, pad=0),
                        f'Overlap between {rects[i]} and {rects[j]}',
                    )

    def test_all_24_builtin_widgets_validate_fast(self):
        catalog = widgets.builtin_catalog()
        self.assertGreaterEqual(len(catalog), 24)
        for item in catalog:
            val = widgets.validate_widget_bundle(item['bundle'])
            self.assertTrue(val['valid'], f"{item['template_id']}: {val.get('errors')}")
            self.assertLess(val['elapsed_ms'], 100.0, item['template_id'])
            for cell in val['cells']:
                self.assertEqual(cell['overlap_px'], 0.0)
                self.assertEqual(cell['clip_px'], 0.0)

    def test_workspace_scoping_and_shrink_migration(self):
        ws = _FakeWorkspaces(count=3, active=0)
        broker, _ = self._broker(ws)
        a0 = broker.install_app_launcher('a0.desktop', output='eDP-1')['widget_id']
        a_all = broker.install_app_launcher('all.desktop', output='eDP-1')['widget_id']
        broker.set_widget_workspace(a_all, -1)
        a2 = broker.install_app_launcher('a2.desktop', output='eDP-1', workspace=2)['widget_id']

        snap0 = {w['widget_id']: w['visible'] for w in broker.snapshot_for_ui()['widgets']}
        self.assertTrue(snap0[a0])
        self.assertTrue(snap0[a_all])
        self.assertFalse(snap0[a2])

        ws.shrink(2)
        self.assertEqual(broker._placed[a2].workspace, 1)
        self.assertEqual(broker._placed[a_all].workspace, -1)

    def test_trash_never_holds_an_item_without_its_origin(self):
        import errno
        import shutil
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            files, info = root / 'Trash/files', root / 'Trash/info'
            note, folder = root / 'note.txt', root / 'folder'
            note.write_text('note')
            folder.mkdir()
            (folder / 'inside').write_text('inside')
            record = info / 'note.txt.trashinfo'
            full = OSError(errno.ENOSPC, 'No space left on device')
            move = shutil.move
            seen = []

            def look(src, dest):
                seen.append((info / f'{Path(dest).name}.trashinfo').read_text())
                return move(src, dest)

            def half(src, dest):
                """A copy to another drive that fills up on the way."""
                if Path(src).is_dir():
                    shutil.copytree(src, dest)
                    raise shutil.Error([(src, dest, '[Errno 28] No space left on device: x')])
                Path(dest).write_text('n')
                raise full

            with patch.dict(os.environ, {'LUMEN_TRASH': str(files), 'HOME': str(root)}):
                # What could not be moved stays where it was, and leaves nothing in Trash.
                with patch.object(shutil, 'move', half):
                    moved, errors = desktop_trash.move_paths_to_trash([str(note), str(folder)])
                self.assertEqual(moved, [])
                self.assertEqual(errors, [f'Could not move {n} to Trash: No space left on device'
                                          for n in ('note.txt', 'folder')])
                self.assertEqual([*files.iterdir(), *info.iterdir()], [])
                self.assertEqual((note.read_text(), (folder / 'inside').read_text()), ('note', 'inside'))
                # Without room for the record, nothing moves either.
                with patch.object(desktop_trash, 'open', side_effect=full, create=True):
                    self.assertEqual(desktop_trash.move_paths_to_trash([str(note)])[0], [])
                self.assertTrue(note.is_file())
                # Once the original has begun to go, what is in Trash stays there with its record.
                with patch.object(shutil, 'move', lambda s, d: (shutil.copytree(s, d), half(note, root / 'x'))):
                    desktop_trash.move_paths_to_trash([str(folder)])
                self.assertEqual((files / 'folder/inside').read_text(), 'inside')
                self.assertIn(f'Path={folder}', (info / 'folder.trashinfo').read_text())
                # A name whose record is still there is taken, though the item is gone.
                record.write_text('[Trash Info]\nPath=/elsewhere\n')
                with patch.object(shutil, 'move', look):
                    moved, errors = desktop_trash.move_paths_to_trash([str(note)])
                self.assertEqual((moved, errors), ([str(files / 'note (2).txt')], []))
                self.assertIn(f'Path={note}', seen[0])
                self.assertIn('/elsewhere', record.read_text())

    def test_dock_trash_keep_both_trashinfo_and_refusals(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            tfiles = root / 'Trash' / 'files'
            src1 = root / 'notes.txt'
            src2 = root / 'sub' / 'notes.txt'
            src2.parent.mkdir()
            src1.write_text('first')
            src2.write_text('second')
            ssh = root / '.ssh'
            ssh.mkdir()
            key = ssh / 'id_ed25519'
            key.write_text('secret')

            with patch.dict(os.environ, {'LUMEN_TRASH': str(tfiles), 'HOME': str(root)}):
                self.assertEqual(desktop_trash.trash_accessible_label(), 'Trash, empty')
                moved, errs = desktop_trash.move_paths_to_trash([str(src1), str(src2)])
                self.assertEqual(len(moved), 2)
                self.assertEqual(errs, [])
                self.assertTrue((tfiles / 'notes.txt').is_file())
                self.assertTrue((tfiles / 'notes (2).txt').is_file())
                info1 = (root / 'Trash' / 'info' / 'notes.txt.trashinfo').read_text()
                self.assertIn('[Trash Info]', info1)
                self.assertIn('DeletionDate=', info1)
                self.assertEqual(desktop_trash.trash_item_count(), 2)
                self.assertEqual(desktop_trash.trash_accessible_label(), 'Trash, 2 items')

                # Refuse root, Trash itself, and protected credential path.
                _, ref_errs = desktop_trash.move_paths_to_trash(['/', str(tfiles), str(key)])
                self.assertEqual(len(ref_errs), 3)
                self.assertTrue(key.is_file())

                # The Dock's Trash opens in Files through the file manager bridge.
                bridge = SimpleNamespace(programs={'Files': ()}, shown=[])
                bridge.dispatch_files = bridge.shown.append
                self.assertTrue(desktop_trash.open_trash_in_files(SimpleNamespace(file_manager=bridge)))
                self.assertEqual(bridge.shown, [[str(tfiles)]])
                said = []
                bare = SimpleNamespace(file_manager=SimpleNamespace(programs={}),
                                       settings=SimpleNamespace(error=said.append))
                self.assertFalse(desktop_trash.open_trash_in_files(bare))
                self.assertEqual(len(said), 1)

                removed, e_errs = desktop_trash.empty_trash_now()
                self.assertEqual((removed, e_errs), (2, []))
                self.assertEqual(desktop_trash.trash_item_count(), 0)

        # dock_place.fit accounts for fixed_slots=2 vs fixed_slots=3 before scrolling.
        import dock_place
        f2 = dock_place.fit(500, 40, 7, False, fixed_slots=2, place='bottom')
        f3 = dock_place.fit(500, 40, 7, False, fixed_slots=3, place='bottom')
        self.assertGreater(f2.pitch, f3.pitch)
        self.assertFalse(f2.overflows)
        self.assertFalse(f3.overflows)

        # Tightened edge_w leaves column 0 interior space free for desktop drops.
        self.assertIsNotNone(tile_pairs.resolve_snap_target(20, 400, (1440, 900), (0, 36, 1440, 792), []))
        self.assertIsNone(tile_pairs.resolve_snap_target(72, 400, (1440, 900), (0, 36, 1440, 792), []))

        # Office wire-mesh wastebasket renders distinct non-empty Light & Dark ARGB32 surfaces.
        for scheme in ('light', 'dark'):
            pal = {'scheme': scheme}
            empty_s = desktop_trash.render_trash_icon(False, 52, 2, pal)
            full_s = desktop_trash.render_trash_icon(True, 52, 2, pal)
            self.assertEqual((empty_s.get_width(), empty_s.get_height()), (104, 104))
            self.assertEqual((full_s.get_width(), full_s.get_height()), (104, 104))
            eb = bytes(empty_s.get_data())
            fb = bytes(full_s.get_data())
            self.assertTrue(any(eb))
            diff_bytes = sum(1 for a, b in zip(eb, fb) if a != b)
            self.assertGreater(diff_bytes, 4000, f'Expected visible paper wads in {scheme} mode')

    def test_universal_launcher_search_and_web_suggestions(self):
        # Settings search covers new pages.
        hits = launcher_search.search_settings('bluetooth')
        self.assertTrue(hits and hits[0]['page'] == 'bluetooth')
        self.assertTrue(any(h['key'] == 'launcher.webSuggestions' for h in launcher_search.search_settings('web suggestions')))

        for query in ('wallpaper', 'background', 'desktop picture'):
            hit = launcher_search.search_settings(query)[0]
            self.assertEqual((hit['page'], hit['key']), ('appearance', 'browse'), query)
        for query, page, key in (('dock', 'desktop', 'size'), ('weather', 'region', 'place.name'),
                                 ('clock format', 'region', 'clock.format'), ('time zone', 'region', 'timeZone.change'),
                                 ('restore session', 'lock', 'startup'), ('terminal commands', 'lock', 'session.terminalWarning')):
            hit = launcher_search.search_settings(query)[0]
            self.assertEqual((hit['page'], hit['key']), (page, key), query)

        # A name is typed from the start of a word: “cal” means a calendar, not the end of “scale”.
        self.assertEqual({h['page'] for h in launcher_search.search_settings('cal')}, {'accounts'})
        self.assertEqual(launcher_search.search_settings('wi-fi')[0]['page'], 'network')
        self.assertIn('network', {h['page'] for h in launcher_search.search_settings('fi')})
        # A page goes by its own name. One control that has a row of its own is named after the control.
        from settings import PAGES
        source = Path(__file__).with_name('LumenSettings.m').read_text(encoding='utf-8')
        pages = {int(n): title for n, title in re.findall(r'^    \{(\d+), \w+, @"([^"]+)"', source, re.M)}
        self.assertGreater(len(pages), 15)
        for entry in launcher_search.SETTINGS_DESTINATIONS:
            if entry['key'] != 'launcher.webSuggestions':
                self.assertEqual(entry['title'], pages[PAGES[entry['page']]])

        # Filename search honors excluded folders and ignores dotfiles.
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            docs = home / 'Documents'
            secret_dir = docs / 'Private'
            secret_dir.mkdir(parents=True)
            (docs / 'Budget2026.pdf').write_text('ok')
            (secret_dir / 'BudgetSecret.pdf').write_text('skip')
            (docs / '.BudgetHidden').write_text('skip')
            found = launcher_search.scan_filenames('budget', home_dir=home, excluded=[secret_dir])
            self.assertEqual([f['name'] for f in found], ['Budget2026.pdf'])

        # Web suggestions fixture parses OpenSearch list JSON.
        fixture = json.dumps(['lumen', ['lumen linux', 'lumen desktop', 'lumenstep os']])
        with patch.dict(os.environ, {'LUMEN_WEB_SUGGEST_FIXTURE': fixture}):
            self.assertEqual(launcher_search.fetch_web_suggestions('lumen'), ['lumen linux', 'lumen desktop', 'lumenstep os'])
            self.assertEqual(launcher_search.fetch_web_suggestions('l'), [])

        # Only what can be opened on this search is offered.
        def places(apps, **more):
            return [r['id'] for r in launcher_search.search_in_apps_rows('turbine', apps, **more)]
        self.assertEqual(places({'org.lumenstep.files.desktop'}), ['web'])
        self.assertEqual(places({'org.lumenstep.dictionary.desktop'}), ['web', 'dictionary'])
        self.assertEqual(places({'org.lumenstep.dictionary.desktop'}, browser=False), ['dictionary'])
        srows = launcher_search.search_in_apps_rows('turbine')
        # The title already says where a search goes.
        self.assertFalse([r for r in srows if r['id'] != 'web' and r['detail']])


if __name__ == '__main__':
    unittest.main()
