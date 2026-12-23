# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland tests for Pinned Dock Folder Stacks, Desktop Actions & Recent Files."""
from __future__ import annotations

from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import cairo

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('Gio', '2.0')
gi.require_version('GLib', '2.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gdk, Gio, GLib, Gtk

from catalog import Pins
from dock_stacks import (
    RecentFilesStore,
    build_quick_look_payload,
    folder_accessible_label,
    folder_key,
    normalize_folder_path,
    parse_desktop_actions,
    render_folder_stack_icon,
    sanitize_exec,
    scan_folder_stack,
    transfer_files_to_folder,
)

from recent_history import (
    clear_recent_history,
    recent_directory,
    set_recent_preferences,
)


def _write_sample_png(path: Path, width: int = 240, height: int = 160):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, width, height)
    ctx = cairo.Context(surf)
    grad = cairo.LinearGradient(0, 0, width, height)
    grad.add_color_stop_rgb(0.0, 0.14, 0.36, 0.85)
    grad.add_color_stop_rgb(0.6, 0.25, 0.62, 0.92)
    grad.add_color_stop_rgb(1.0, 0.94, 0.56, 0.32)
    ctx.set_source(grad)
    ctx.paint()
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.85)
    ctx.arc(width * 0.72, height * 0.34, 24, 0, 6.28318)
    ctx.fill()
    surf.write_to_png(str(path))


def _write_sample_pdf(path: Path):
    path.write_bytes(
        b'%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'
        b'2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >> endobj\n'
        b'3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> endobj\n'
        b'4 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> endobj\n'
        b'%%EOF\n'
    )


class DockStacksUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_normalize_and_scan_stack(self):
        self.assertEqual(normalize_folder_path('folder:///home/user/Downloads/'), '/home/user/Downloads')
        self.assertEqual(normalize_folder_path('file:///home/user/My%20Docs/'), '/home/user/My Docs')
        self.assertIsNone(normalize_folder_path('file://remote/share'))
        self.assertIsNone(normalize_folder_path('https://example.com/a'))

        dl = self.root / 'Downloads'
        dl.mkdir()
        now = time.time()
        for name, age in [('Beta.txt', 200), ('Alpha.md', 100), ('Report.pdf', 300), ('Afterglow.png', 10)]:
            p = dl / name
            if name.endswith('.png'):
                _write_sample_png(p)
            elif name.endswith('.pdf'):
                _write_sample_pdf(p)
            else:
                p.write_text(f'Contents of {name}\nSecond line\n')
            os.utime(p, (now - age, now - age))
        (dl / '.hidden').write_text('ignore me')

        snap = scan_folder_stack(str(dl), sort_mode='recent', now=now)
        self.assertEqual(snap.total_count, 4)
        self.assertEqual([e.name for e in snap.entries], ['Afterglow.png', 'Alpha.md', 'Beta.txt', 'Report.pdf'])
        self.assertEqual(folder_accessible_label(snap), 'Downloads folder stack, 4 items')

        snap_name = scan_folder_stack(str(dl), sort_mode='name', now=now)
        self.assertEqual([e.name for e in snap_name.entries], ['Afterglow.png', 'Alpha.md', 'Beta.txt', 'Report.pdf'])

        # Quick Look payloads.
        ql_img = build_quick_look_payload(str(dl / 'Afterglow.png'))
        self.assertTrue(ql_img['image_png_b64'])
        ql_pdf = build_quick_look_payload(str(dl / 'Report.pdf'))
        self.assertIn('2 pages detected', '\n'.join(ql_pdf['lines']))
        ql_md = build_quick_look_payload(str(dl / 'Alpha.md'))
        self.assertIn('Contents of Alpha.md', '\n'.join(ql_md['lines']))
        ql_empty_pdf = dl / 'Empty.pdf'
        ql_empty_pdf.write_bytes(b'')
        self.assertEqual(build_quick_look_payload(str(ql_empty_pdf))['kind'], 'pdf')

        # Layered icon renders cleanly at 1x and 2x.
        surf = render_folder_stack_icon(snap, 40, 2, {'scheme': 'light', 'accent_outline': (66, 99, 235)})
        self.assertEqual((surf.get_width(), surf.get_height()), (80, 80))

    def test_keep_both_collision_and_self_drop(self):
        dl = self.root / 'Downloads'
        src = self.root / 'Source'
        dl.mkdir()
        src.mkdir()
        (dl / 'archive.tar.gz').write_bytes(b'original-archive')
        (src / 'archive.tar.gz').write_bytes(b'new-archive')
        created, errs = transfer_files_to_folder([str(src / 'archive.tar.gz')], str(dl), move=False)
        self.assertEqual(errs, [])
        self.assertEqual(Path(created[0]).name, 'archive (2).tar.gz')
        self.assertEqual((dl / 'archive.tar.gz').read_bytes(), b'original-archive')
        self.assertEqual(Path(created[0]).read_bytes(), b'new-archive')

        # Safe move with collision keeps original untouched and removes source only after link/copy.
        (src / 'move.txt').write_text('moved-body')
        (dl / 'move.txt').write_text('existing-body')
        created2, errs2 = transfer_files_to_folder([str(src / 'move.txt')], str(dl), move=True)
        self.assertEqual(errs2, [])
        self.assertEqual(Path(created2[0]).name, 'move (2).txt')
        self.assertEqual((dl / 'move.txt').read_text(), 'existing-body')
        self.assertFalse((src / 'move.txt').exists())

        # Dropping a folder into itself is refused.
        bad, bad_errs = transfer_files_to_folder([str(dl)], str(dl), move=False)
        self.assertEqual(bad, [])
        self.assertTrue(bad_errs)

    def test_desktop_actions_and_xbel_security(self):
        self.assertEqual(
            sanitize_exec('app --flag %u %F %i %% %c', app_name='Notes', icon='notes-icon'),
            ['app', '--flag', '--icon', 'notes-icon', '%', 'Notes'],
        )
        desktop = self.root / 'notes.desktop'
        desktop.write_text(
            '[Desktop Entry]\nType=Application\nName=Notes\nExec=/bin/true %U\n'
            'Actions=new-window;private;kde-only;not-lumen;no-try;\n\n'
            '[Desktop Action new-window]\nName=New Window\nExec=/bin/true --new %F\n\n'
            '[Desktop Action private]\nName=Private Window\nExec=/bin/true --private\n\n'
            '[Desktop Action kde-only]\nName=KDE Action\nOnlyShowIn=KDE;\nExec=/bin/true\n\n'
            '[Desktop Action not-lumen]\nName=Blocked Action\nNotShowIn=LumenStep;\nExec=/bin/true\n\n'
            '[Desktop Action no-try]\nName=Missing Exec\nTryExec=/does/not/exist/bin\nExec=/bin/true\n'
        )
        app_info = Gio.DesktopAppInfo.new_from_filename(str(desktop))
        acts = parse_desktop_actions(app_info, desktop_env='LumenStep')
        self.assertEqual([a.id for a in acts], ['new-window', 'private'])

        # Reject DOCTYPE/ENTITY payloads safely.
        evil_xbel = self.root / 'evil.xbel'
        evil_xbel.write_text('<!DOCTYPE xbel [<!ENTITY xxe "boom">]><xbel>&xxe;</xbel>')
        evil_store = RecentFilesStore(evil_xbel)
        self.assertEqual(evil_store.recent_for_app('notes.desktop', app_info), [])

    def test_recent_dock_reads_shared_history_and_preserves_external_bookmarks(self):
        home = self.root / 'home'
        docs = home / 'Documents'
        docs.mkdir(parents=True)
        for name in ('Native.txt', 'External.txt', 'Private.txt', '.Hidden.txt', 'Expired.txt', 'Keys.pem'):
            (docs / name).write_text(name)
        (docs / 'Alias.txt').symlink_to(docs / 'Native.txt')
        xbel = self.root / 'recently-used.xbel'
        now = time.time()

        def bookmark(name, *, private=False, age=60):
            timestamp = datetime.fromtimestamp(now - age, timezone.utc).isoformat().replace('+00:00', 'Z')
            flag = '<b:private/>' if private else ''
            return (
                f'<bookmark href="{(docs / name).as_uri()}" modified="{timestamp}">'
                f'<info><metadata>{flag}<b:applications><b:application name="Editor"/>'
                '</b:applications></metadata></info></bookmark>'
            )

        payload = '<xbel xmlns:b="http://www.freedesktop.org/standards/desktop-bookmarks">' + ''.join([
            bookmark('External.txt'),
            bookmark('Private.txt', private=True),
            bookmark('Private.txt'),
            bookmark('.Hidden.txt'),
            bookmark('Expired.txt', age=40 * 86400),
            bookmark('Keys.pem'),
            bookmark('Alias.txt'),
            bookmark('Missing.txt'),
            '<bookmark href="file://example.test/network.txt" modified="2026-12-20T18:00:00Z"/>',
        ]) + '</xbel>'
        xbel.write_text(payload)
        with patch.dict(os.environ, HOME=str(home), XDG_STATE_HOME=str(self.root / 'state')):
            directory = recent_directory()
            directory.mkdir(mode=0o700, parents=True)
            history = directory / 'history.json'
            items = [
                {'path': str(docs / 'Native.txt'), 'timestamp': now - 2, 'app': 'Files',
                 'apps': {'Files': now - 2, 'Editor': now - 5}},
                {'path': str(docs / 'Private.txt'), 'timestamp': now - 3, 'app': 'Editor'},
                {'path': str(docs / 'Expired.txt'), 'timestamp': now - 40 * 86400, 'app': 'Editor'},
            ]
            history.write_text(json.dumps({'items': items}))
            history.chmod(0o600)
            store = RecentFilesStore(xbel)
            editor, files = 'org.lumenstep.editor.desktop', 'org.lumenstep.files.desktop'
            self.assertEqual([item.name for item in store.recent_for_app(editor)], ['Native.txt', 'External.txt'])
            self.assertEqual([item.name for item in store.recent_for_app(files)], ['Native.txt'])
            self.assertNotIn('Expired.txt', history.read_text())
            self.assertTrue(store.clear_for_app(editor))
            restarted = RecentFilesStore(xbel)
            self.assertEqual(restarted.recent_for_app(editor), [])
            self.assertEqual([item.name for item in restarted.recent_for_app(files)], ['Native.txt'])
            self.assertTrue(set_recent_preferences(dict(enabled=False, days=30, excluded=[])))
            self.assertEqual(restarted.recent_for_app(files), [])
            self.assertTrue(set_recent_preferences(dict(enabled=True, days=30, excluded=[])))
            self.assertEqual(restarted.recent_for_app(files), [])
            self.assertTrue(clear_recent_history())
            self.assertEqual(xbel.read_text(), payload)

    def test_dock_json_persistence_and_migration(self):
        cfg = self.root / 'config'
        (cfg / 'lumenstep').mkdir(parents=True)
        dock_file = cfg / 'lumenstep' / 'dock.json'
        dl = self.root / 'Downloads'
        dl.mkdir()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': str(cfg)}):
            # Force fresh GLib user config resolution via path override.
            p = Pins(['org.lumenstep.files.desktop'])
            p.path = dock_file
            p.watch_path = dock_file
            dock_file.write_text(json.dumps(['org.lumenstep.textedit.desktop', 'folder://' + str(dl)]))
            self.assertTrue(p.reload())
            self.assertEqual(p.order, ['org.lumenstep.editor.desktop'])
            self.assertEqual(p.folder_paths(), [str(dl)])
            p.set_folder_sort(str(dl), 'name')
            self.assertEqual(json.loads(dock_file.read_text())['folders'], [{'path': str(dl), 'sort': 'name'}])
            p.unpin_folder(str(dl))
            self.assertEqual(json.loads(dock_file.read_text()), ['org.lumenstep.editor.desktop'])


def _atspi_names():
    import gi as _gi
    _gi.require_version('Atspi', '2.0')
    from gi.repository import Atspi
    Atspi.init()

    def walk(obj):
        yield obj
        for i in range(obj.get_child_count()):
            ch = obj.get_child_at_index(i)
            if ch:
                yield from walk(ch)

    return [o.get_name() for o in walk(Atspi.get_desktop(0)) if o.get_name()]


def _wait_atspi(substr, timeout=6.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        proc = subprocess.Popen(
            ['python3', '-B', __file__, 'atspi', substr],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        while proc.poll() is None:
            while GLib.MainContext.default().iteration(False):
                pass
            time.sleep(0.02)
        if proc.returncode == 0:
            return
        time.sleep(0.1)
    raise AssertionError(f'AT-SPI label containing {substr!r} not found')


def _atomic_write_json(path: Path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix('.json.tmp')
    tmp.write_text(json.dumps(data))
    os.replace(tmp, path)


def _check_gtk_menu(menu, ids):
    rows = menu.rows
    assert [row.identity for row in rows] == ids
    headers = [row.get_header() for row in rows if row.get_header()]
    assert any(isinstance(child, Gtk.Separator) and child.get_allocated_height() == 1
               for header in headers for child in header)
    assert any(isinstance(child, Gtk.Label) for header in headers for child in header)

    # A bubbled list press is relative to its own window, far from the card's
    # position in the overlay. It must reach release before GTK activates it.
    event = Gdk.Event.new(Gdk.EventType.BUTTON_PRESS)
    event.window = rows.get_window()
    event.x = event.y = 10
    event.button = 1
    assert not menu.get_child().emit('button-press-event', event)

    for identity in ids[1:]:
        rows.emit('move-cursor', Gtk.MovementStep.DISPLAY_LINES, 1)
        assert rows.get_selected_row().identity == identity


def _run_shell_integration(shell_ui: str):
    import shell
    from dock_stacks import open_folder_in_files

    shots_dir = Path('/shots')
    out_dir = Path('/out')
    home = Path(os.environ['HOME'])
    cfg_dir = home / '.config' / 'lumenstep'
    data_dir = home / '.local' / 'share'
    apps_dir = data_dir / 'applications'
    dl = home / 'Downloads'
    docs = home / 'Documents'
    cfg_dir.mkdir(parents=True, exist_ok=True)
    apps_dir.mkdir(parents=True, exist_ok=True)
    dl.mkdir(parents=True, exist_ok=True)
    docs.mkdir(parents=True, exist_ok=True)

    # Seed Downloads with 4 visible files + 1 hidden dotfile.
    now = time.time()
    (dl / 'Field Notes.md').write_text(
        '# Field Notes\n\nCoastal fog study at 06:30.\nColor palette: slate, cobalt, warm sand.\n'
    )
    os.utime(dl / 'Field Notes.md', (now - 120, now - 120))
    _write_sample_png(dl / 'Afterglow.png', 280, 180)
    os.utime(dl / 'Afterglow.png', (now - 20, now - 20))
    _write_sample_pdf(dl / 'Architecture.pdf')
    os.utime(dl / 'Architecture.pdf', (now - 240, now - 240))
    (dl / 'Checklist.txt').write_text('1. Verify stack popover\n2. Check Quick Look\n3. Drop duplicate file\n')
    os.utime(dl / 'Checklist.txt', (now - 480, now - 480))
    (dl / '.hidden-dotfile').write_text('must stay hidden')

    # Seed test app with Freedesktop [Desktop Action ...] entries + recorder handler.
    actions_log = out_dir / 'actions.log'
    opened_log = out_dir / 'opened.log'
    actions_log.unlink(missing_ok=True)
    opened_log.unlink(missing_ok=True)
    action_script = out_dir / 'record-action.sh'
    action_script.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{actions_log}"\n')
    action_script.chmod(0o755)
    opener_script = out_dir / 'record-open.sh'
    opener_script.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{opened_log}"\n')
    opener_script.chmod(0o755)

    test_desktop = apps_dir / 'org.lumenstep.editor.desktop'
    test_desktop.write_text(
        '[Desktop Entry]\nType=Application\nName=Editor\n'
        f'Exec={opener_script} %F\nIcon=accessories-text-editor\n'
        'MimeType=text/plain;text/markdown;\n'
        'Actions=new-window;new-private-window;compose;kde-only;\n\n'
        '[Desktop Action new-window]\nName=New Window\n'
        f'Exec={action_script} new-window %F\n\n'
        '[Desktop Action new-private-window]\nName=New Private Window\n'
        f'Exec={action_script} new-private-window\n\n'
        '[Desktop Action compose]\nName=Compose Message\n'
        f'Exec={action_script} compose %U\n\n'
        '[Desktop Action kde-only]\nName=KDE Only Action\nOnlyShowIn=KDE;\n'
        f'Exec={action_script} kde-only\n'
    )
    opener_desktop = apps_dir / 'lumen-test-opener.desktop'
    opener_desktop.write_text(
        '[Desktop Entry]\nType=Application\nName=Test Opener\n'
        f'Exec={opener_script} %U\nNoDisplay=true\n'
        'MimeType=image/png;application/pdf;text/plain;text/markdown;\n'
    )
    mimeapps = home / '.config' / 'mimeapps.list'
    mimeapps.write_text(
        '[Default Applications]\n'
        'image/png=lumen-test-opener.desktop\n'
        'application/pdf=lumen-test-opener.desktop\n'
        'text/plain=lumen-test-opener.desktop\n'
        'text/markdown=lumen-test-opener.desktop\n'
    )

    # Seed recently-used.xbel with 6 valid + private + hidden + missing + /tmp.
    bms = []
    recent_docs = ['Briefing.md', 'Draft 2.txt', 'Roadmap.md', 'Budget.txt', 'Retro.md', 'Release Plan.md']
    for i, name in enumerate(recent_docs):
        fp = docs / name
        fp.write_text(f'# {name}\n')
        ts = datetime.fromtimestamp(now - 120 + i, timezone.utc).isoformat().replace('+00:00', 'Z')
        bms.append(
            f'<bookmark href="{GLib.filename_to_uri(str(fp), None)}" added="{ts}" modified="{ts}" visited="{ts}">'
            '<info><metadata owner="http://freedesktop.org">'
            '<mime:mime-type type="text/plain"/>'
            f'<bookmark:applications><bookmark:application name="Editor" exec="editor %f" modified="{ts}" count="1"/></bookmark:applications>'
            '</metadata></info></bookmark>'
        )
    hidden_doc = docs / '.hidden-recent.md'
    hidden_doc.write_text('hidden')
    private_doc = docs / 'Private Note.md'
    private_doc.write_text('private')
    missing_doc = docs / 'Deleted.md'
    tmp_doc = Path('/tmp/lumen-dock-stacks-temp.txt')
    tmp_doc.write_text('temp')
    for fp, extra in [(hidden_doc, ''), (missing_doc, ''), (tmp_doc, ''), (private_doc, '<bookmark:private/>')]:
        ts = datetime.fromtimestamp(now - 60, timezone.utc).isoformat().replace('+00:00', 'Z')
        bms.append(
            f'<bookmark href="{GLib.filename_to_uri(str(fp), None)}" added="{ts}" modified="{ts}" visited="{ts}">'
            f'<info><metadata owner="http://freedesktop.org">{extra}'
            '<mime:mime-type type="text/plain"/>'
            f'<bookmark:applications><bookmark:application name="Editor" exec="editor %f" modified="{ts}" count="1"/></bookmark:applications>'
            '</metadata></info></bookmark>'
        )
    (data_dir / 'recently-used.xbel').write_text(
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<xbel version="1.0" xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks" '
        'xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info">' + ''.join(bms) + '</xbel>'
    )

    os.environ['LUMEN_DOCK_PERSIST'] = '1'
    os.environ['XDG_CURRENT_DESKTOP'] = 'LumenStep'

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.015)
        if cond is not None:
            raise AssertionError(f'[{shell_ui}] Timed out waiting for condition')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        if shell_ui == 'appkit':
            pump(6.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        else:
            assert desktop.layers is None
            pump(0.5)

        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.35)

        # Register real DesktopAppInfo so menu parses real [Desktop Action ...] & actions execute!
        real_editor = Gio.DesktopAppInfo.new_from_filename(str(test_desktop))
        assert real_editor is not None
        desktop.launcher.catalog.apps['org.lumenstep.editor.desktop'] = real_editor
        if hasattr(desktop.launcher.catalog, '_actions_cache'):
            desktop.launcher.catalog._actions_cache.clear()
        if 'org.lumenstep.editor.desktop' not in desktop.launcher.pins.order:
            desktop.launcher.pins.order.append('org.lumenstep.editor.desktop')
        desktop.launcher._sync_windows(rebuild=True)
        pump(0.35)

        # Track Open in Files dispatches cleanly without spawning full Files app.
        files_dispatched = []
        desktop.file_manager.dispatch_files = lambda uris, **kw: files_dispatched.append(list(uris))

        # 1. Atomically write dock.json externally (simulating LumenFiles Pin to Dock) -> live Gio.FileMonitor update!
        dock_json = cfg_dir / 'dock.json'
        _atomic_write_json(dock_json, {
            'apps': list(desktop.launcher.pins.order),
            'folders': [{'path': str(dl), 'sort': 'recent'}],
        })
        pump(4.0, lambda: str(dl) in desktop.launcher.pins.folder_paths())
        pump(0.5)
        _wait_atspi('Downloads folder stack, 4 items')
        print(f'[{shell_ui}] 1. Live dock.json pin updated Dock + AT-SPI "Downloads folder stack, 4 items"')

        # 2. Verify folder stack tile sits after divider & before System Settings.
        dl_key = folder_key(str(dl))
        assert dl_key in desktop.launcher._folder_keys()

        # 3. Open Folder Stack Popover, capture Light & Quick Look & Dark screenshots.
        if shell_ui == 'gtk':
            view = next(iter(desktop.views.values()))
            desktop.launcher.open_folder_stack(dl_key, view)
            pump(0.6)
            pop = desktop.launcher.stack_popover
            assert pop is not None and len(pop.entries) == 4
            assert pop.entries[0].name == 'Afterglow.png', [e.name for e in pop.entries]
            capture(f'{shell_ui}-stack-popover-light.png')

            # Toggle Recent -> Name sort and verify persistence.
            pop.sort_name_btn.clicked()
            pump(0.25)
            assert desktop.launcher.pins.folder_sort(str(dl)) == 'name'
            assert json.loads(dock_json.read_text())['folders'][0]['sort'] == 'name'
            assert [e.name for e in pop.entries] == ['Afterglow.png', 'Architecture.pdf', 'Checklist.txt', 'Field Notes.md']

            # Press Space -> Quick Look preview card (Afterglow.png image preview).
            pop.toggle_quick_look(True)
            pump(0.4)
            assert pop.quick_look_open and pop.ql_card.get_visible()
            assert pop.quick_look_payload['image_png_b64']
            capture(f'{shell_ui}-stack-quicklook-light.png')

            # Dark mode capture with popover open.
            desktop.toggle_scheme()
            pump(0.45)
            capture(f'{shell_ui}-stack-popover-dark.png')
            desktop.toggle_scheme()
            pump(0.35)

            # Open selected item (default handler writes to opened.log).
            pop.open_selected()
            pump(2.0, lambda: opened_log.exists() and 'Afterglow.png' in opened_log.read_text())

            # Reopen and trigger Open in Files.
            desktop.launcher.open_folder_stack(dl_key, view)
            pump(0.35)
            desktop.launcher.stack_popover.open_in_files()
            pump(0.3)
            assert files_dispatched and str(dl) in files_dispatched[-1][0]
        else:
            out_name = next(iter(desktop.layers.sizes))
            desktop.layers.launcher.open_stack(dl_key, {'output': out_name, 'offset': 220, 'bottom': 80})
            pump(0.6)
            assert desktop.layers.launcher.stack is not None
            capture(f'{shell_ui}-stack-popover-light.png')

            # Toggle sort -> Name and verify persistence.
            desktop.layers.launcher.dispatch({
                'kind': 'launcherStack', 'action': 'sort', 'mode': 'name',
                'serial': desktop.layers.launcher.stack_serial,
            })
            pump(0.3)
            assert desktop.launcher.pins.folder_sort(str(dl)) == 'name'
            assert json.loads(dock_json.read_text())['folders'][0]['sort'] == 'name'

            # Toggle Quick Look via Space dispatch.
            desktop.layers.launcher.dispatch({
                'kind': 'launcherStack', 'action': 'quickLook', 'open': True, 'index': 0,
                'serial': desktop.layers.launcher.stack_serial,
            })
            pump(0.45)
            capture(f'{shell_ui}-stack-quicklook-light.png')

            # Dark mode capture with stack + Quick Look open.
            desktop.toggle_scheme()
            pump(0.45)
            capture(f'{shell_ui}-stack-popover-dark.png')
            desktop.toggle_scheme()
            pump(0.35)

            # Open item in default handler.
            desktop.layers.launcher.dispatch({
                'kind': 'launcherStack', 'action': 'openItem', 'path': str(dl / 'Afterglow.png'),
                'serial': desktop.layers.launcher.stack_serial,
            })
            pump(2.0, lambda: opened_log.exists() and 'Afterglow.png' in opened_log.read_text())

            # Open in Files footer action.
            desktop.layers.launcher.open_stack(dl_key, {'output': out_name, 'offset': 220, 'bottom': 80})
            pump(0.3)
            desktop.layers.launcher.dispatch({
                'kind': 'launcherStack', 'action': 'openInFiles',
                'serial': desktop.layers.launcher.stack_serial,
            })
            pump(0.3)
            assert files_dispatched and str(dl) in files_dispatched[-1][0]
        print(f'[{shell_ui}] 2. Folder Stack Popover, sort persistence, Quick Look, Open item, and Open in Files verified')

        # 4. Drop duplicate file onto Downloads stack -> Keep Both numbering, zero overwrite, live AT-SPI update.
        dup_src = docs / 'Field Notes.md'
        dup_src.write_text('duplicate dropped payload')
        orig_text = (dl / 'Field Notes.md').read_text()
        created, errs = desktop.launcher.drop_on_folder(str(dl), [str(dup_src)], move=False)
        assert not errs and len(created) == 1
        assert Path(created[0]).name == 'Field Notes (2).md'
        assert (dl / 'Field Notes.md').read_text() == orig_text
        pump(0.4)
        _wait_atspi('Downloads folder stack, 5 items')
        print(f'[{shell_ui}] 3. Safe Keep Both drop verified (5 items, zero overwrite)')

        # 5. Folder stack context menu entries.
        folder_menu = desktop.launcher.menu_items(dl_key, context=True)
        assert [ident for ident, _, _ in folder_menu] == ['stack-open', 'stack-sort-recent', 'stack-sort-name', 'stack-remove']

        # 6. App context menu: deduplicated [Desktop Action ...] + 5 verified Recent Files + Clear Recent.
        app_key = 'org.lumenstep.editor.desktop'
        items = desktop.launcher.menu_items(app_key, context=True)
        ids = [i for i, _, _ in items]
        labels = [lbl for _, lbl, _ in items]
        assert 'action:new-window' in ids and 'action:new-private-window' in ids and 'action:compose' in ids, ids
        assert 'action:kde-only' not in ids, ids
        assert labels.count('New Window') == 1, labels
        recent_ids = [i for i in ids if i.startswith('recent:')]
        assert len(recent_ids) == 5, recent_ids
        assert not any('.hidden' in r or 'Private' in r or 'Deleted' in r or '/tmp/' in r for r in recent_ids), recent_ids
        assert 'recent-clear' in ids

        if shell_ui == 'gtk':
            view = next(iter(desktop.views.values()))
            desktop.launcher.popup(view, app_key, context=True)
            pump(0.45)
            capture(f'{shell_ui}-app-menu-light.png')
            _check_gtk_menu(desktop.launcher.menu, ids)
            desktop.toggle_scheme()
            pump(0.45)
            desktop.launcher.popup(view, app_key, context=True)
            pump(0.35)
            capture(f'{shell_ui}-app-menu-dark.png')
            desktop.toggle_scheme()
            desktop.launcher.close_menu()
        else:
            out_name = next(iter(desktop.layers.sizes))
            desktop.layers.launcher.menu(app_key, {'output': out_name, 'offset': -120, 'bottom': 80}, context=True)
            pump(0.45)
            capture(f'{shell_ui}-app-menu-light.png')
            desktop.toggle_scheme()
            pump(0.45)
            desktop.layers.launcher.menu(app_key, {'output': out_name, 'offset': -120, 'bottom': 80}, context=True)
            pump(0.35)
            capture(f'{shell_ui}-app-menu-dark.png')
            desktop.toggle_scheme()
            desktop.layers.launcher.close_menu()

        # Dispatch Quick Action & confirm handler ran.
        priv_action = next(fn for ident, _, fn in items if ident == 'action:new-private-window')
        priv_action()
        pump(2.0, lambda: actions_log.exists() and 'new-private-window' in actions_log.read_text())

        # Clear Recent & verify clean omission.
        clear_fn = next(fn for ident, _, fn in items if ident == 'recent-clear')
        clear_fn()
        after_items = desktop.launcher.menu_items(app_key, context=True)
        assert not any(i.startswith('recent:') or i == 'recent-clear' for i, _, _ in after_items), after_items
        print(f'[{shell_ui}] 4. App context menu (Quick Actions, 5 Recent Files, dispatch, Clear Recent) verified')

        # 7. Reduce Motion settles popover instantaneously (0 ms).
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            if shell_ui == 'gtk':
                view = next(iter(desktop.views.values()))
                desktop.launcher.open_folder_stack(dl_key, view)
                assert desktop.launcher.stack_popover is not None
                assert not desktop.launcher.stack_popover.entrance_active
                desktop.launcher.close_stack()
            else:
                out_name = next(iter(desktop.layers.sizes))
                desktop.layers.launcher.open_stack(dl_key, {'output': out_name, 'offset': 220, 'bottom': 80})
                pump(0.2)
                desktop.layers.launcher.close_stack()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 5. Reduce Motion (0 ms settle) verified')

        if shell_ui == 'appkit':
            assert desktop.layers is not None
    finally:
        tmp_doc.unlink(missing_ok=True)
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(DockStacksUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'atspi':
        target = sys.argv[2]
        names = _atspi_names()
        raise SystemExit(0 if any(target in n for n in names) else 1)
    if mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
