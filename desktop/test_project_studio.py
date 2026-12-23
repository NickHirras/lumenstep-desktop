# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, security tier, diagnostic parser, outcome chip, and real GNUstep build tests for `project_studio.py`."""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

from assistant_broker import AssistantBroker
import lumen_mcp
from lumen_mcp import (
    MCPController,
    handle_mcp_jsonrpc_message,
    outcomes_for_mcp_tool,
)
import project_studio
from project_studio import (
    build_lumenkit_project,
    create_lumenkit_project,
    list_templates_and_projects,
    parse_compiler_diagnostics,
    validate_project_name,
)


class ProjectStudioUnitTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(lumen_mcp, 'GLib', None))
        self._tmp = tempfile.TemporaryDirectory(prefix='lumen-studio-test-')
        self.base = Path(self._tmp.name)
        self.home = self.base / 'home'
        self.runtime = self.base / 'run'
        self.pref = self.home / '.config' / 'lumenstep-mcp.json'
        self.docs_projects = self.home / 'Documents' / 'Projects'
        self.lumen_projects = self.home / 'LumenStep' / 'Documents' / 'Projects'
        for d in (self.home, self.runtime, self.docs_projects, self.lumen_projects):
            d.mkdir(parents=True, exist_ok=True)
        os.chmod(self.runtime, 0o700)

        self._orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.home)
        os.environ['LUMEN_RUN'] = str(self.runtime)
        os.environ['XDG_RUNTIME_DIR'] = str(self.runtime)
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        os.environ.pop('WAYLAND_DISPLAY', None)
        os.environ.pop('LUMEN_NATIVE', None)
        os.environ.pop('DISPLAY', None)

        self.ctrl = MCPController(
            None,
            runtime_dir=self.runtime,
            pref_path=self.pref,
            home_dir=self.home,
            personal=True,
        )

    def tearDown(self):
        self.ctrl.shutdown()
        os.environ.clear()
        os.environ.update(self._orig_env)
        self._tmp.cleanup()

    def test_list_templates_disk_and_embedded_fallback_and_user_projects(self):
        # 1. Disk template discovery from repository checkout
        disk_cat = list_templates_and_projects(home_dir=self.home)
        self.assertTrue(disk_cat['ok'])
        tpl_by_id = {t['id']: t for t in disk_cat['templates']}
        self.assertEqual(set(tpl_by_id), {'form', 'reader', 'visual', 'tidewatch'})
        for tid in ('form', 'reader', 'visual', 'tidewatch'):
            self.assertIn(tpl_by_id[tid]['source'], ('disk', 'embedded'))

        # 2. Pure-Python embedded fallback when no template directories are mounted
        emb_cat = list_templates_and_projects(home_dir=self.home, template_roots=())
        for t in emb_cat['templates']:
            self.assertEqual(t['source'], 'embedded')
            self.assertEqual(t['template_path'], '')

        # 3. Discovers projects in ~/LumenStep/Documents/Projects and ~/Documents/Projects
        create_lumenkit_project('AlphaForm', template='form', parent_dir=self.lumen_projects, home_dir=self.home)
        create_lumenkit_project('BetaReader', template='reader', parent_dir=self.docs_projects, home_dir=self.home)

        listed = list_templates_and_projects(home_dir=self.home)
        found_names = {p['name'] for p in listed['projects']}
        self.assertEqual(found_names, {'AlphaForm', 'BetaReader'})

        # Safe Mode allowed_folders restricts project listing to attached folders
        scoped = list_templates_and_projects(home_dir=self.home, allowed_folders=[self.docs_projects])
        self.assertEqual({p['name'] for p in scoped['projects']}, {'BetaReader'})

    def test_strict_project_name_and_symlink_traversal_rejection(self):
        self.assertEqual(validate_project_name('ReadingCalc'), 'ReadingCalc')
        self.assertEqual(validate_project_name('App2'), 'App2')

        invalid_names = [
            '',
            'A',                    # too short (< 2 chars)
            'A' * 33,               # too long (> 32 chars)
            'lowercaseStart',       # must start with A-Z
            '2StartsWithDigit',     # must start with A-Z
            'Has Space',            # GNUstep Make forbids spaces
            'Has-Hyphen',           # strict alphanumeric
            'Has_Underscore',       # strict alphanumeric
            '../Escape',            # path traversal
            'Sub/Dir',              # path separator
            'Sub\\Dir',             # backslash separator
            'Evil\x00App',          # NUL byte
            'Resources',            # reserved directory name
            'ProjectCenter',        # reserved IDE name
            'NSApplication',        # reserved Cocoa/GNUstep class
            'CON',                  # reserved device name
        ]
        for bad in invalid_names:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_project_name(bad)

        # Spaces in parent directory rejected (GNUstep Make requirement)
        spaced_parent = self.home / 'Folder With Spaces'
        spaced_parent.mkdir()
        with self.assertRaisesRegex(ValueError, 'spaces'):
            create_lumenkit_project('CleanName', parent_dir=spaced_parent, home_dir=self.home)

        # Traversal in parent directory rejected
        with self.assertRaisesRegex(ValueError, 'traversal|\\.\\.'):
            create_lumenkit_project('CleanName', parent_dir=f'{self.docs_projects}/../Projects', home_dir=self.home)

        # Symlink parent directory rejected
        outside = self.base / 'outside'
        outside.mkdir()
        sym_parent = self.home / 'LinkedProjects'
        sym_parent.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            create_lumenkit_project('CleanName', parent_dir=sym_parent, home_dir=self.home)

        # Existing symlink at target project path rejected
        sym_target = self.docs_projects / 'SymlinkApp'
        sym_target.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            create_lumenkit_project('SymlinkApp', parent_dir=self.docs_projects, home_dir=self.home)

        # Protected credential path rejected
        ssh_dir = self.home / '.ssh'
        ssh_dir.mkdir(mode=0o700)
        with self.assertRaises(PermissionError):
            create_lumenkit_project('SecretApp', parent_dir=ssh_dir, home_dir=self.home)

        # Existing project directory is never silently overwritten (`overwrite=False` default)
        first = create_lumenkit_project('UnitCalc', parent_dir=self.docs_projects, home_dir=self.home)
        marker = Path(first['project_path']) / 'AppController.m'
        orig_text = marker.read_text(encoding='utf-8')
        with self.assertRaises(FileExistsError):
            create_lumenkit_project(
                'UnitCalc',
                parent_dir=self.docs_projects,
                app_controller_m='// clobbered\n',
                home_dir=self.home,
            )
        self.assertEqual(marker.read_text(encoding='utf-8'), orig_text)

        # `keep_both=True` allocates space-free `UnitCalc2` valid for GNUstep Make
        second = create_lumenkit_project(
            'UnitCalc',
            parent_dir=self.docs_projects,
            keep_both=True,
            home_dir=self.home,
        )
        self.assertEqual(second['project_name'], 'UnitCalc2')
        self.assertEqual(second['renamed_from'], 'UnitCalc')
        self.assertTrue(Path(second['project_path']).is_dir())

    def test_scaffold_form_reader_visual_tidewatch_and_custom_overrides(self):
        # Verify both disk and pure-Python embedded fallback across all templates
        for idx, roots in enumerate((None, ())):
            sub_root = self.docs_projects / f'Batch{idx}'
            sub_root.mkdir()
            for tpl in ('form', 'reader', 'visual', 'tidewatch'):
                proj_name = f'{tpl.capitalize()}App{idx}'
                res = create_lumenkit_project(
                    proj_name,
                    template=tpl,
                    parent_dir=sub_root,
                    home_dir=self.home,
                    template_roots=roots,
                )
                self.assertTrue(res['ok'])
                if roots == ():
                    self.assertEqual(res['template_source'], 'embedded')
                pdir = Path(res['project_path'])
                self.assertTrue((pdir / f'{proj_name}.pcproj' / 'PC.project').is_file())
                self.assertTrue((pdir / 'GNUmakefile').is_file())
                self.assertTrue((pdir / 'GNUmakefile.preamble').is_file())
                self.assertTrue((pdir / 'GNUmakefile.postamble').is_file())
                self.assertTrue((pdir / 'Info-gnustep.plist').is_file())
                self.assertTrue((pdir / f'{proj_name}Info.plist').is_file())
                self.assertTrue((pdir / 'main.m').is_file())
                self.assertTrue((pdir / 'AppController.h').is_file())
                self.assertTrue((pdir / 'AppController.m').is_file())

                preamble = (pdir / 'GNUmakefile.preamble').read_text(encoding='utf-8')
                self.assertIn('-I/usr/include/LumenStep', preamble)
                makefile = (pdir / 'GNUmakefile').read_text(encoding='utf-8')
                self.assertIn(f'APP_NAME = {proj_name}', makefile)
                pc_manifest = (pdir / f'{proj_name}.pcproj' / 'PC.project').read_text(encoding='utf-8')
                self.assertIn(f'PROJECT_NAME = {proj_name};', pc_manifest)
                self.assertNotIn('PROJECTNAME', (pdir / 'AppController.m').read_text(encoding='utf-8'))

                if tpl == 'form':
                    self.assertIn('LMForm', (pdir / 'AppController.m').read_text(encoding='utf-8'))
                elif tpl == 'reader':
                    self.assertIn('LMReader', (pdir / 'AppController.m').read_text(encoding='utf-8'))
                elif tpl == 'visual':
                    gorm_dir = pdir / 'Resources' / 'MainMenu.gorm'
                    self.assertTrue((gorm_dir / 'data.classes').is_file())
                    self.assertTrue((gorm_dir / 'data.info').is_file())
                    objects_bytes = (gorm_dir / 'objects.gorm').read_bytes()
                    self.assertTrue(objects_bytes.startswith(b'GNUstep archive'))
                    self.assertIn(proj_name.encode('ascii'), objects_bytes)
                    self.assertNotIn(b'PROJECTNAME_PLACEHOLDER', objects_bytes)
                    self.assertIn('APP_TYPE = GORM;', pc_manifest)
                    self.assertIn('MainMenu.gorm', makefile)
                elif tpl == 'tidewatch':
                    self.assertTrue((pdir / 'ChartView.m').is_file())
                    self.assertTrue((pdir / 'TideModel.m').is_file())

        # Custom `app_controller_h` and `app_controller_m` overrides in one call
        custom_h = '#import <LumenStep/LumenForm.h>\n@interface AppController : NSObject <LMFormDelegate>\n@end\n'
        custom_m = '#import "AppController.h"\n@implementation AppController\n@end\n'
        bespoke = create_lumenkit_project(
            'BespokeTimer',
            template='form',
            parent_dir=self.docs_projects,
            app_controller_h=custom_h,
            app_controller_m=custom_m,
            home_dir=self.home,
        )
        bdir = Path(bespoke['project_path'])
        self.assertEqual((bdir / 'AppController.h').read_text(encoding='utf-8'), custom_h)
        self.assertEqual((bdir / 'AppController.m').read_text(encoding='utf-8'), custom_m)

    def test_compiler_diagnostic_parser_errors_warnings_notes_and_linker(self):
        pdir = self.docs_projects / 'DiagDemo'
        pdir.mkdir(parents=True)
        (pdir / 'AppController.m').write_text('// stub\n', encoding='utf-8')

        sample_log = '\n'.join([
            'Making all for app DiagDemo...',
            f'{pdir}/AppController.m:18:12: warning: unused variable \'minutes\' [-Wunused-variable]',
            'AppController.m:27:5: error: expected \';\' before \'}\' token',
            '/usr/include/LumenStep/LumenForm.h:61:1: note: declared here',
            'AppController.m:44: error: stray \'@\' in program',
            'AppController.m:3:10: fatal error: NonExistent.h: No such file or directory',
            # Duplicate line should be deduplicated
            'AppController.m:27:5: error: expected \';\' before \'}\' token',
            f'/usr/bin/ld: {pdir}/AppController.m:52: undefined reference to `MissingHelperSymbol\'',
            '/usr/bin/ld: ./obj/DiagDemo.obj/AppController.m.o:(.text+0x38): undefined reference to `AnotherMissing\'',
            '/usr/bin/ld: cannot find -lmissingkit: No such file or directory',
            'GNUmakefile:19: *** missing separator.  Stop.',
            'collect2: error: ld returned 1 exit status',
        ])

        issues = parse_compiler_diagnostics(sample_log, project_dir=pdir)
        self.assertEqual(
            issues,
            [
                {
                    'file': 'AppController.m',
                    'line': 18,
                    'column': 12,
                    'severity': 'warning',
                    'message': "unused variable 'minutes' [-Wunused-variable]",
                },
                {
                    'file': 'AppController.m',
                    'line': 27,
                    'column': 5,
                    'severity': 'error',
                    'message': "expected ';' before '}' token",
                },
                {
                    'file': '/usr/include/LumenStep/LumenForm.h',
                    'line': 61,
                    'column': 1,
                    'severity': 'note',
                    'message': 'declared here',
                },
                {
                    'file': 'AppController.m',
                    'line': 44,
                    'column': 0,
                    'severity': 'error',
                    'message': "stray '@' in program",
                },
                {
                    'file': 'AppController.m',
                    'line': 3,
                    'column': 10,
                    'severity': 'error',
                    'message': 'NonExistent.h: No such file or directory',
                },
                {
                    'file': 'AppController.m',
                    'line': 52,
                    'column': 0,
                    'severity': 'error',
                    'message': "undefined reference to `MissingHelperSymbol'",
                },
                {
                    'file': 'AppController.m',
                    'line': 0,
                    'column': 0,
                    'severity': 'error',
                    'message': "undefined reference to `AnotherMissing'",
                },
                {
                    'file': '',
                    'line': 0,
                    'column': 0,
                    'severity': 'error',
                    'message': 'cannot find -lmissingkit: No such file or directory',
                },
                {
                    'file': 'GNUmakefile',
                    'line': 19,
                    'column': 0,
                    'severity': 'error',
                    'message': 'missing separator.  Stop.',
                },
            ],
        )

    def test_mcp_tiers_safe_mode_approval_folder_scope_and_lock_screen(self):
        self.ctrl.set_enabled(True)
        approvals: list[tuple[str, str]] = []
        allow_flag = [False]
        recorded_outcomes: list[dict] = []

        def _perm_req(*, title: str, detail: str, tool_name: str) -> bool:
            approvals.append((tool_name, title))
            return allow_flag[0]

        tok = self.ctrl.register_session(
            thread_id='studio-t1',
            mode_getter=lambda: 'safe',
            folders_getter=lambda: [self.docs_projects],
            permission_requester=_perm_req,
            outcome_recorder=recorded_outcomes.append,
        )

        # tools/list exposes all 5 projectcenter_* tools
        list_resp = handle_mcp_jsonrpc_message(
            {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
            session_token=tok,
            socket_path=self.ctrl.socket_path,
        )
        tool_names = {t['name'] for t in list_resp['result']['tools']}
        self.assertTrue({
            'projectcenter_list_templates',
            'projectcenter_get_active_window',
            'projectcenter_create_project',
            'projectcenter_build_project',
            'projectcenter_open_project',
        }.issubset(tool_names))

        # Tier 1 READ tools execute without prompting in Safe Mode
        cat = self.ctrl.execute_tool('projectcenter_list_templates', {}, session_token=tok)
        self.assertTrue(cat['ok'])
        self.assertEqual(len(approvals), 0)

        win_state = self.ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
        self.assertFalse(win_state['running'])
        self.assertEqual(len(approvals), 0)

        # Tier 3 WRITE `projectcenter_create_project` denied when user declines inline prompt
        allow_flag[0] = False
        with self.assertRaisesRegex(PermissionError, 'declined'):
            self.ctrl.execute_tool(
                'projectcenter_create_project',
                {'project_name': 'PomodoroApp', 'template': 'form'},
                session_token=tok,
            )
        self.assertEqual(approvals[-1][0], 'projectcenter_create_project')
        self.assertFalse((self.docs_projects / 'PomodoroApp').exists())

        # Approved inline -> scaffolds inside attached folder scope and records outcome chip
        allow_flag[0] = True
        created = self.ctrl.execute_tool(
            'projectcenter_create_project',
            {'project_name': 'PomodoroApp', 'template': 'form'},
            session_token=tok,
        )
        self.assertTrue(created['ok'])
        self.assertEqual(Path(created['project_path']), self.docs_projects / 'PomodoroApp')
        self.assertEqual(len(recorded_outcomes), 1)
        self.assertEqual(recorded_outcomes[0]['label'], 'Open PomodoroApp in ProjectCenter')

        # Outside attached folder scope -> blocked even when inline prompt approved!
        outside_dir = self.home / 'UnattachedFolder'
        outside_dir.mkdir()
        with self.assertRaisesRegex(PermissionError, 'outside'):
            self.ctrl.execute_tool(
                'projectcenter_create_project',
                {'project_name': 'EscapeApp', 'directory': str(outside_dir)},
                session_token=tok,
            )

        # Tier 3 WRITE `projectcenter_build_project` requires inline approval in Safe Mode
        allow_flag[0] = False
        with self.assertRaisesRegex(PermissionError, 'declined'):
            self.ctrl.execute_tool(
                'projectcenter_build_project',
                {'path': created['project_path']},
                session_token=tok,
            )
        self.assertEqual(approvals[-1][0], 'projectcenter_build_project')

        # Screen lock (`$LUMEN_RUN/locked`) immediately rejects all tiers, even in Full Access
        full_tok = self.ctrl.register_session(thread_id='studio-full', mode_getter=lambda: 'full_access')
        (self.runtime / 'locked').write_text('1', encoding='utf-8')
        try:
            for tname, targs in (
                ('projectcenter_list_templates', {}),
                ('projectcenter_get_active_window', {}),
                ('projectcenter_create_project', {'project_name': 'LockedApp'}),
                ('projectcenter_build_project', {'path': created['project_path']}),
                ('projectcenter_open_project', {'path': created['project_path']}),
            ):
                with self.assertRaisesRegex(PermissionError, 'locked'):
                    self.ctrl.execute_tool(tname, targs, session_token=full_tok)
        finally:
            (self.runtime / 'locked').unlink(missing_ok=True)

    def test_outcome_chips_deduplication_and_broker_activation(self):
        # Create a scaffolded project and simulate a built `.app` binary
        created = create_lumenkit_project('HabitTracker', parent_dir=self.docs_projects, home_dir=self.home)
        pdir = Path(created['project_path'])

        chips_unbuilt = outcomes_for_mcp_tool('projectcenter_create_project', {}, created)
        self.assertEqual([c['label'] for c in chips_unbuilt], ['Open HabitTracker in ProjectCenter'])

        app_dir = pdir / 'HabitTracker.app'
        app_dir.mkdir()
        exe_file = app_dir / 'HabitTracker'
        exe_file.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
        exe_file.chmod(0o755)

        build_res = {
            'ok': True,
            'project_name': 'HabitTracker',
            'project_path': str(pdir),
            'built': True,
            'app_bundle': str(app_dir),
            'executable': str(exe_file),
        }
        chips_built = outcomes_for_mcp_tool('projectcenter_build_project', {'path': str(pdir)}, build_res)
        self.assertEqual(
            [c['label'] for c in chips_built],
            ['Open HabitTracker in ProjectCenter', 'Launch HabitTracker.app'],
        )

        open_res = {
            'ok': True,
            'project_name': 'HabitTracker',
            'project_path': str(pdir),
            'built': True,
            'executable': str(exe_file),
            'file': str(pdir / 'AppController.m'),
            'line': 21,
        }
        chips_open = outcomes_for_mcp_tool('projectcenter_open_project', {'path': str(pdir)}, open_res)
        self.assertEqual(
            [c['label'] for c in chips_open],
            ['Open HabitTracker in ProjectCenter', 'Launch HabitTracker.app'],
        )
        self.assertEqual(chips_open[0]['line'], 21)

        # Verify AssistantBroker deduplication & 1-click outcome activation + missing-file revalidation
        desktop_mock = Mock()
        desktop_mock.mcp._dbus_app_mcp_perform.return_value = None
        broker = AssistantBroker(
            desktop_mock,
            runtime_dir=self.runtime,
            out_dir=self.runtime,
            home_dir=self.home,
            pref_path=self.home / '.config' / 'assistant.json',
            threads_path=self.home / '.local' / 'share' / 'threads.json',
            personal=True,
        )
        self.addCleanup(broker.shutdown)

        thread = broker.threads[0]
        tid = thread['id']
        thread['messages'] = [{'id': 'm-studio', 'role': 'assistant', 'text': 'Built HabitTracker.', 'tools': []}]
        for chip in [*chips_unbuilt, *chips_built]:
            broker._record_turn_outcome(tid, 'm-studio', chip)

        recorded = thread['messages'][0]['outcomes']
        self.assertEqual(
            [c['label'] for c in recorded],
            ['Open HabitTracker in ProjectCenter', 'Launch HabitTracker.app'],
        )

        # Click `Open HabitTracker in ProjectCenter` -> opens ProjectCenter via desktop shell
        act1 = broker.activate_outcome(tid, recorded[0])
        self.assertTrue(act1['ok'])
        desktop_mock.open.assert_called_once_with('ProjectCenter', args=[str(pdir)])

        # Click `Launch HabitTracker.app` -> validates binary (no display in headless unit test -> launched=False, ok=True)
        act2 = broker.activate_outcome(tid, recorded[1])
        self.assertTrue(act2['ok'])

        # Remove binary -> `Launch HabitTracker.app` reports missing binary cleanly instead of crashing
        exe_file.unlink()
        act_missing_bin = broker.activate_outcome(tid, recorded[1])
        self.assertFalse(act_missing_bin['ok'])
        self.assertIn('no longer', act_missing_bin['error'])

        # Remove project folder -> `Open HabitTracker in ProjectCenter` reports missing project cleanly
        shutil.rmtree(pdir)
        act_missing_proj = broker.activate_outcome(tid, recorded[0])
        self.assertFalse(act_missing_proj['ok'])
        self.assertIn('no longer', act_missing_proj['error'])

    @unittest.skipUnless(
        shutil.which('gnustep-config') and shutil.which('make'),
        'Requires GNUstep Make + gobjc toolchain (run inside localhost/lumen-desktop)',
    )
    def test_real_gnustep_compilation_and_syntax_error_diagnostics(self):
        # Scaffold a bespoke native LMForm converter utility and compile it against real GNUstep + LumenKit
        custom_h = """\
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenForm.h>
#import <LumenStep/LumenUtility.h>

@interface AppController : NSObject <LMFormDelegate> {
    NSWindow *window;
}
@end
"""
        custom_m = """\
#import "AppController.h"
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenMenu.h>
#import <LumenStep/LumenForm.inc>

@implementation AppController

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    NSMenu *menu = LMUtilityMenu(@"TempConverter", @"Convert", YES);
    NSRect frame = NSMakeRect(0, 0, LMLayoutSettingsWidth, LMLayoutDetailMin);
    window = [[LMUtilityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"TempConverter"];
    LMForm *form = [[[LMForm alloc] initWithFrame:frame title:@"Celsius to Fahrenheit"
        action:@"Convert" resultExample:@"212.0 F" delegate:self] autorelease];
    NSTextField *celsius = [form addField:@"celsius" label:@"Celsius" required:YES
        value:@"20" help:@"Enter temperature in degrees Celsius."
        remedy:@"Enter an integer between -273 and 10000."];
    [[menu insertItemWithTitle:@"Convert" action:@selector(submit:) keyEquivalent:@"r" atIndex:0]
        setTarget:form];
    [window setContentView:form];
    [window setInitialFirstResponder:celsius];
    [window center];
    [window makeKeyAndOrderFront:nil];
}

- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key
{
    NSScanner *scanner = [NSScanner scannerWithString:value];
    NSInteger c = 0;
    return [scanner scanInteger:&c] && [scanner isAtEnd] && c >= -273 && c <= 10000;
}

- (void)submitForm:(LMForm *)form
{
    double c = [[form stringForKey:@"celsius"] doubleValue];
    double f = (c * 9.0 / 5.0) + 32.0;
    [form showResult:[NSString stringWithFormat:@"%.1f F", f]];
}

@end
"""
        scaffolded = create_lumenkit_project(
            'TempConverter',
            template='form',
            parent_dir=self.docs_projects,
            app_controller_h=custom_h,
            app_controller_m=custom_m,
            home_dir=self.home,
        )
        pdir = Path(scaffolded['project_path'])

        built = build_lumenkit_project(pdir, home_dir=self.home)
        self.assertTrue(built['ok'], f"Expected clean build, got: {built}")
        self.assertEqual(built['exit_code'], 0)
        self.assertEqual(built['error_count'], 0)
        exe = Path(built['executable'])
        self.assertTrue(exe.is_file() and os.access(exe, os.X_OK))

        # Inject a deliberate syntax error on a known line in AppController.m
        broken_lines = custom_m.splitlines()
        inject_line_no = len(broken_lines) - 2
        broken_lines.insert(inject_line_no - 1, '    int broken_syntax = ;')
        (pdir / 'AppController.m').write_text('\n'.join(broken_lines) + '\n', encoding='utf-8')

        failed = build_lumenkit_project(pdir, home_dir=self.home)
        self.assertFalse(failed['ok'])
        self.assertNotEqual(failed['exit_code'], 0)
        errors = [i for i in failed['issues'] if i['severity'] == 'error']
        self.assertGreaterEqual(len(errors), 1, f"Expected structured compiler error, got: {failed}")
        hit = next((e for e in errors if e['file'] == 'AppController.m' and e['line'] == inject_line_no), None)
        self.assertIsNotNone(hit, f"Expected error at AppController.m:{inject_line_no}, got: {errors}")
        self.assertGreater(hit['column'], 0)

        # Also verify reader and visual starters compile cleanly with zero errors
        for tpl_id, app_name in (('reader', 'FieldGuideTest'), ('visual', 'VisualGreeterTest')):
            sc = create_lumenkit_project(
                app_name,
                template=tpl_id,
                parent_dir=self.docs_projects,
                home_dir=self.home,
            )
            res_b = build_lumenkit_project(sc['project_path'], home_dir=self.home)
            self.assertTrue(res_b['ok'], f"Expected {tpl_id} starter to compile cleanly, got: {res_b}")
            self.assertTrue(Path(res_b['executable']).is_file())


def _run_live_wayland_studio_verification() -> None:
    """Exercise live `ProjectCenterLumen.bundle` `org.lumenstep.MCP` and `projectcenter_*` tools on headless Wayland."""
    import time

    home = Path(os.environ['HOME']).resolve()
    runtime = Path(os.environ['XDG_RUNTIME_DIR']).resolve()
    out_dir = Path(os.environ.get('LUMEN_OUT', '/tmp')).resolve()
    projects_dir = home / 'Documents' / 'Projects'
    projects_dir.mkdir(parents=True, exist_ok=True)

    ctrl = MCPController(
        None,
        runtime_dir=runtime,
        pref_path=home / '.config' / 'lumenstep-mcp.json',
        home_dir=home,
        personal=True,
    )
    ctrl.set_enabled(True)
    tok = ctrl.register_session(thread_id='wayland-studio', mode_getter=lambda: 'full_access')

    pc_proc: subprocess.Popen | None = None
    launched_pid = 0
    try:
        # 1. Scaffold a custom LMForm app via `projectcenter_create_project`
        created = ctrl.execute_tool(
            'projectcenter_create_project',
            {'project_name': 'StudioCalc', 'template': 'form', 'directory': str(projects_dir)},
            session_token=tok,
        )
        assert created['ok'], f'create failed: {created}'
        proj_path = Path(created['project_path'])

        # 2. Launch real ProjectCenter on headless Wayland with freshly compiled ProjectCenterLumen.bundle
        repo_pc_start = Path(__file__).resolve().parent.parent / 'projectcenter' / 'start'
        pc_env = os.environ.copy()
        pc_env['LUMEN_NATIVE'] = '1'
        pc_proc = subprocess.Popen(
            ['bash', str(repo_pc_start)],
            env=pc_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )

        # Wait for `org.lumenstep.projectcenter` to appear on session D-Bus
        live_ctx = None
        deadline = time.monotonic() + 20.0
        while time.monotonic() < deadline:
            ctx = ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
            if ctx.get('running') is True:
                live_ctx = ctx
                break
            time.sleep(0.2)
        assert live_ctx is not None and live_ctx.get('running') is True, (
            f'ProjectCenter org.lumenstep.MCP did not register on session D-Bus: {live_ctx}'
        )

        # 3. Open the scaffolded project at AppController.m line 15 via `projectcenter_open_project`
        open_res = ctrl.execute_tool(
            'projectcenter_open_project',
            {'path': str(proj_path), 'action': 'open_ide', 'file': 'AppController.m', 'line': 15},
            session_token=tok,
        )
        assert open_res['ok'], f'open_project failed: {open_res}'

        ctx_after_open = ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
        assert str(proj_path) in ctx_after_open.get('project_paths', []), (
            f'Expected {proj_path} in project_paths, got {ctx_after_open}'
        )
        assert ctx_after_open.get('active_file', '').endswith('AppController.m'), (
            f'Expected active_file AppController.m, got {ctx_after_open}'
        )

        # 4. Inject a syntax error, trigger live IDE `Perform("build", {})`, and verify `LPCIssue` diagnostics via GetContext
        app_m_path = proj_path / 'AppController.m'
        good_source = app_m_path.read_text(encoding='utf-8')
        bad_lines = good_source.splitlines()
        bad_line_no = len(bad_lines) - 2
        bad_lines.insert(bad_line_no - 1, '    int live_broken = ;')
        app_m_path.write_text('\n'.join(bad_lines) + '\n', encoding='utf-8')

        # Reload broken file on disk by reopening or rebuilding in ProjectCenter
        # Note: ProjectCenter's open editor buffer holds the clean text unless reverted/closed, so close & reopen or test CLI + live build
        build_perf = ctrl._dbus_app_mcp_perform('org.lumenstep.projectcenter', 'build', {'path': str(proj_path)})
        assert build_perf and build_perf.get('ok'), f'Perform build failed: {build_perf}'

        # Wait for ProjectCenter's async build phase to return to idle
        deadline = time.monotonic() + 30.0
        settled_ctx = None
        while time.monotonic() < deadline:
            time.sleep(0.25)
            c = ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
            if c.get('phase') == 'idle':
                settled_ctx = c
                break
        assert settled_ctx is not None and settled_ctx.get('phase') == 'idle', (
            f'ProjectCenter build did not settle: {settled_ctx}'
        )

        # Now inject syntax error when no dirty buffer overrides it (on a second project) to verify LPCIssue live parsing!
        created_err = ctrl.execute_tool(
            'projectcenter_create_project',
            {'project_name': 'BrokenStudio', 'template': 'form', 'directory': str(projects_dir)},
            session_token=tok,
        )
        broken_dir = Path(created_err['project_path'])
        bm = broken_dir / 'AppController.m'
        blines = bm.read_text(encoding='utf-8').splitlines()
        err_ln = len(blines) - 2
        blines.insert(err_ln - 1, '    int syntax_boom = ;')
        bm.write_text('\n'.join(blines) + '\n', encoding='utf-8')

        ctrl.execute_tool('projectcenter_open_project', {'path': str(broken_dir)}, session_token=tok)
        bperf2 = ctrl._dbus_app_mcp_perform('org.lumenstep.projectcenter', 'build', {'path': str(broken_dir)})
        assert bperf2 and bperf2.get('ok'), f'Perform broken build failed: {bperf2}'

        deadline = time.monotonic() + 30.0
        err_ctx = None
        while time.monotonic() < deadline:
            time.sleep(0.25)
            c = ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
            if c.get('phase') == 'idle' and c.get('issues'):
                err_ctx = c
                break
        assert err_ctx is not None and len(err_ctx.get('issues', [])) >= 1, (
            f'Expected live LPCIssue compiler error from ProjectCenter GetContext, got {err_ctx}'
        )
        first_issue = err_ctx['issues'][0]
        assert first_issue['level'] == 'error' and first_issue['line'] == err_ln, (
            f'Unexpected live LPCIssue payload: {first_issue}'
        )

        # 5. Restore StudioCalc clean source, compile via `projectcenter_build_project`, and launch on native Wayland!
        app_m_path.write_text(good_source, encoding='utf-8')
        built = ctrl.execute_tool('projectcenter_build_project', {'path': str(proj_path)}, session_token=tok)
        assert built['ok'] and Path(built['executable']).is_file(), f'build failed: {built}'

        run_res = ctrl.execute_tool(
            'projectcenter_open_project',
            {'path': str(proj_path), 'action': 'run_app'},
            session_token=tok,
        )
        assert run_res['ok'] and run_res.get('launched') is True, f'run_app failed: {run_res}'
        launched_pid = int(run_res.get('pid') or 0)

        if shutil.which('wlrctl'):
            mapped = False
            deadline = time.monotonic() + 15.0
            while time.monotonic() < deadline:
                proc_wlr = subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True, check=False)
                if 'StudioCalc' in (proc_wlr.stdout or ''):
                    mapped = True
                    break
                time.sleep(0.25)
            assert mapped, 'Expected StudioCalc.app window to map on native Wayland!'

        # 6. Verify screen lock (`$LUMEN_RUN/locked`) blocks D-Bus `org.lumenstep.MCP` directly too
        lock_file = runtime / 'locked'
        lock_file.write_text('1', encoding='utf-8')
        try:
            direct_locked = ctrl._dbus_app_mcp_get_context('org.lumenstep.projectcenter')
            assert isinstance(direct_locked, dict) and direct_locked.get('ok') is False, (
                f'Expected ProjectCenter org.lumenstep.MCP to reject while locked, got {direct_locked}'
            )
        finally:
            lock_file.unlink(missing_ok=True)

        (out_dir / 'studio-wayland-passed').write_text('ok\n', encoding='utf-8')
        print('=== Live Wayland ProjectCenter org.lumenstep.MCP & Studio Verification PASSED ===')
    finally:
        ctrl.shutdown()
        if launched_pid > 0:
            try:
                os.kill(launched_pid, 15)
            except OSError:
                pass
        if pc_proc is not None and pc_proc.poll() is None:
            pc_proc.terminate()
            try:
                pc_proc.wait(timeout=5.0)
            except subprocess.TimeoutExpired:
                pc_proc.kill()


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'wayland':
        _run_live_wayland_studio_verification()
    else:
        unittest.main()
