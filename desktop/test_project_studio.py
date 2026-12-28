# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, security tier, diagnostic parser, outcome chip, and real GNUstep build tests for `project_studio.py`."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] == ['wayland'])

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
    inspect_gorm_interface,
    list_templates_and_projects,
    parse_compiler_diagnostics,
    parse_openstep_plist,
    validate_project_name,
    verify_lumenkit_app,
)


# An app that `compose_gorm_interface` writes, with every control type between its two windows.
TEMP_CONVERTER_SPEC = {
    'controller': {'class': 'AppController', 'app_delegate': True},
    'menu': [
        'app', 'file', 'edit',
        {'title': 'Convert', 'items': [
            {'title': 'Convert Now', 'action': 'convert:', 'key_equivalent': 'k'},
            {'title': 'Clear History', 'action': 'clearHistory:'},
            {'separator': True},
            {'title': 'Flag Reading', 'action': 'flagReading:', 'target': 'first_responder'},
            {'title': 'Show Details', 'action': 'showDetails:', 'key_equivalent': 'd'},
        ]},
        'window', 'help',
    ],
    'windows': [
        {
            'id': 'MainWindow', 'title': 'TempConverter', 'class': 'LMUtilityWindow', 'width': 480, 'height': 420,
            'min_width': 320, 'min_height': 420, 'outlet': 'window', 'delegate': True,
            'initial_first_responder': 'celsius',
            'controls': [
                {'id': 'celsiusLabel', 'type': 'label', 'title': 'Celsius', 'frame': [24, 376, 432, 20]},
                {'id': 'celsius', 'type': 'text_field', 'placeholder': 'For example, 20', 'frame': [24, 340, 432, 32],
                 'labeled_by': 'celsiusLabel', 'outlet': 'celsiusField', 'action': 'convert:', 'tag': 11},
                {'id': 'scaleLabel', 'type': 'label', 'title': 'Convert to', 'frame': [24, 308, 160, 20]},
                {'id': 'scale', 'type': 'popup_button', 'items': ['Fahrenheit', 'Kelvin'], 'frame': [24, 272, 160, 32],
                 'outlet': 'scalePopup', 'accessibility_label': 'Convert to'},
                {'id': 'round', 'type': 'checkbox', 'title': 'Round', 'frame': [200, 272, 96, 32], 'outlet': 'roundBox'},
                {'id': 'result', 'type': 'label', 'title': 'No result yet', 'frame': [24, 224, 432, 32],
                 'font_size': 22, 'weight': 'semibold', 'outlet': 'resultField'},
                {'id': 'history', 'type': 'table_view', 'frame': [24, 72, 432, 136], 'accessibility_label': 'History',
                 'columns': [{'identifier': 'celsius', 'title': 'Celsius'}, {'identifier': 'result', 'title': 'Result'}],
                 'outlet': 'historyTable', 'data_source': True},
                {'id': 'convert', 'type': 'button', 'title': 'Convert', 'frame': [24, 24, 120, 32],
                 'key_equivalent': 'return', 'action': 'convert:', 'tag': 7},
                {'id': 'clear', 'type': 'button', 'title': 'Clear History', 'frame': [152, 24, 144, 32],
                 'action': 'clearHistory:'},
            ],
        },
        {
            'id': 'Details', 'title': 'Details', 'width': 480, 'height': 360, 'resizable': False,
            'visible_at_launch': False, 'outlet': 'details',
            'controls': [
                {'id': 'fields', 'type': 'box', 'title': 'Text Fields', 'frame': [24, 216, 432, 120], 'controls': [
                    {'id': 'find', 'type': 'search_field', 'placeholder': 'Search', 'frame': [16, 48, 180, 32]},
                    {'id': 'code', 'type': 'secure_text_field', 'string_value': 'x1', 'accessibility_label': 'Code',
                     'frame': [208, 48, 180, 32]},
                    {'id': 'fixed', 'type': 'text_field', 'string_value': 'Fixed', 'editable': False, 'enabled': False,
                     'alignment': 'right', 'accessibility_label': 'Fixed', 'frame': [16, 8, 180, 32]},
                ]},
                {'id': 'level', 'type': 'slider', 'min_value': -40, 'max_value': 40, 'double_value': 10,
                 'accessibility_label': 'Level', 'frame': [24, 168, 200, 32], 'autoresizing': ['width', 'min_y']},
                {'id': 'progress', 'type': 'progress_indicator', 'double_value': 25, 'accessibility_label': 'Progress',
                 'frame': [240, 176, 216, 16]},
                {'id': 'notes', 'type': 'scroll_text_view', 'string_value': 'Boiling is 100 °C.\nSearch',
                 'accessibility_label': 'Notes', 'frame': [24, 24, 432, 128]},
            ],
        },
    ],
}
TEMP_CONVERTER_H = """\
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenUtility.h>

@interface AppController : NSObject {
    IBOutlet NSWindow *window, *details;
    IBOutlet NSTextField *celsiusField;
    IBOutlet NSPopUpButton *scalePopup;
    IBOutlet NSButton *roundBox;
    IBOutlet NSTextField *resultField;
    IBOutlet NSTableView *historyTable;
    NSMutableArray *history;
}
- (IBAction)convert:(id)sender;
- (IBAction)clearHistory:(id)sender;
- (IBAction)showDetails:(id)sender;
@end
"""
TEMP_CONVERTER_M = """\
#import "AppController.h"
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenField.inc>

@implementation AppController
- (id)init {
    if ((self = [super init])) history = [NSMutableArray new];
    return self;
}
- (IBAction)convert:(id)sender {
    double celsius = [[(LMLabeledField *)celsiusField currentValue] doubleValue];
    BOOL kelvin = [scalePopup indexOfSelectedItem] == 1;
    double value = kelvin ? celsius + 273.15 : celsius * 9 / 5 + 32;
    NSString *result = [NSString stringWithFormat:[roundBox state] == NSOnState ? @"%.0f %@" : @"%.1f %@",
        value, kelvin ? @"K" : @"°F"];
    [resultField setStringValue:result];
    [history insertObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSString stringWithFormat:@"%g", celsius], @"celsius", result, @"result", nil] atIndex:0];
    [historyTable reloadData];
}
- (IBAction)clearHistory:(id)sender {
    [history removeAllObjects];
    [historyTable reloadData];
}
- (IBAction)showDetails:(id)sender { [details makeKeyAndOrderFront:sender]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return [history count]; }
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    return [[history objectAtIndex:row] objectForKey:[column identifier]];
}
@end
"""
INTERFACE_PROBE_M = """\
#import "AppController.h"
#import <GNUstepGUI/GSNibLoading.h>
@interface NSView (Probe)
- (NSString *)accessibilityLabel;
@end

static id find(NSView *view, NSString *type, NSString *title) {
    if ([view isKindOfClass:NSClassFromString(type)] &&
        (!title || ([view respondsToSelector:@selector(title)] && [[(id)view title] isEqual:title]))) return view;
    for (NSView *sub in [view subviews]) { id hit = find(sub, type, title); if (hit) return hit; }
    return nil;
}
static NSString *tabOrder(NSWindow *window) {
    NSMutableArray *names = [NSMutableArray array];
    NSView *first = (id)[window initialFirstResponder], *view = first;
    for (int i = 0; view && i < 20; i++) {
        [names addObject:NSStringFromClass([view class])];
        if ((view = [view nextKeyView]) == first) return [names componentsJoinedByString:@" "];
    }
    return @"does not return to the start";
}
int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
#define PUT(key, value) [out setObject:(value) ?: (id)[NSNull null] forKey:key]
#define NUM(key, value) [out setObject:[NSNumber numberWithDouble:(value)] forKey:key]
    @try {
        [NSApplication sharedApplication];
        NSMutableArray *top = [NSMutableArray array];
        NSString *path = [NSString stringWithUTF8String:argv[1]];
        if (![NSBundle loadNibFile:path externalNameTable:[NSDictionary dictionaryWithObjectsAndKeys:
                NSApp, NSNibOwner, top, NSNibTopLevelObjects, nil] withZone:NULL]) return 3;
        AppController *app = (id)[NSApp delegate];
        PUT(@"delegate", NSStringFromClass([app class]));
        NSWindow *window = [app valueForKey:@"window"], *details = [app valueForKey:@"details"];
        NSView *page = [window contentView], *more = [details contentView];
        PUT(@"window", NSStringFromClass([window class]));
        PUT(@"title", [window title]);
        NUM(@"window delegate", [window delegate] == (id)app);
        NUM(@"visible", [window isVisible]);
        NUM(@"details visible", [details isVisible]);
        NUM(@"min width", [window contentMinSize].width);
        NUM(@"details resizable", ([details styleMask] & NSResizableWindowMask) != 0);

        NSTextField *celsius = [app valueForKey:@"celsiusField"];
        PUT(@"placeholder", [[celsius cell] placeholderString]);
        PUT(@"field class", NSStringFromClass([celsius class]));
        PUT(@"field name", [celsius accessibilityLabel]);
        NUM(@"field tag", [celsius tag]);
        NUM(@"field focus", (id)[window initialFirstResponder] == celsius);
        PUT(@"main tab order", tabOrder(window));
        PUT(@"details tab order", tabOrder(details));
        PUT(@"popup name", [[app valueForKey:@"scalePopup"] toolTip]);
        PUT(@"columns", [[[[app valueForKey:@"historyTable"] tableColumns] valueForKey:@"identifier"] componentsJoinedByString:@" "]);
        NSTableView *history = [app valueForKey:@"historyTable"];
        [window setContentSize:NSMakeSize(320, 420)];
        NUM(@"columns fit the compact window", NSMaxX([history rectOfColumn:1]) <= NSWidth([[history superview] bounds]) + 1);
        [window setContentSize:NSMakeSize(480, 420)];
        NUM(@"result size", [[[app valueForKey:@"resultField"] font] pointSize]);

        // Real clicks, then the results that only live outlets and actions can give.
        NSButton *convert = find(page, @"NSButton", @"Convert");
        PUT(@"default key", [[convert keyEquivalent] isEqual:@"\\r"] ? @"return" : [convert keyEquivalent]);
        NUM(@"button tag", [convert tag]);
        [celsius setStringValue:@"100"];
        [convert performClick:nil];
        PUT(@"converted", [[app valueForKey:@"resultField"] stringValue]);
        NSPopUpButton *scale = [app valueForKey:@"scalePopup"];
        [[scale menu] performActionForItemAtIndex:1];
        [[app valueForKey:@"roundBox"] performClick:nil];
        [convert performClick:nil];
        PUT(@"rounded kelvin", [[app valueForKey:@"resultField"] stringValue]);
        NUM(@"rows", [[app valueForKey:@"historyTable"] numberOfRows]);

        // The menu reaches the same controller.
        NSMenu *menu = [NSApp mainMenu];
        PUT(@"menus", [[[menu itemArray] valueForKey:@"title"] componentsJoinedByString:@" "]);
        NSMenu *domain = [[menu itemWithTitle:@"Convert"] submenu];
        PUT(@"menu key", [[domain itemAtIndex:0] keyEquivalent]);
        [domain performActionForItemAtIndex:1];
        NUM(@"rows after clear", [[app valueForKey:@"historyTable"] numberOfRows]);
        NUM(@"copy goes to the responder", [[[[menu itemWithTitle:@"Edit"] submenu] itemWithTitle:@"Copy"] target] == nil);
        [domain performActionForItemAtIndex:4];
        NUM(@"details shown", [details isVisible]);

        NSSearchField *search = find(more, @"NSSearchField", nil);
        PUT(@"search placeholder", [[search cell] placeholderString]);
        PUT(@"secure", [(NSTextField *)find(more, @"NSSecureTextField", nil) stringValue]);
        PUT(@"box", [(NSBox *)find(more, @"NSBox", nil) title]);
        PUT(@"notes", [(NSTextView *)[(NSScrollView *)find(more, @"NSScrollView", nil) documentView] string]);
        NSSlider *level = find(more, @"NSSlider", nil);
        NUM(@"slider", [level doubleValue]);
        NUM(@"slider minimum", [level minValue]);
        NUM(@"slider mask", [level autoresizingMask]);
        NUM(@"progress", [(NSProgressIndicator *)find(more, @"NSProgressIndicator", nil) doubleValue]);
        for (NSTextField *field in [[find(more, @"NSBox", nil) contentView] subviews])
            if ([[field stringValue] isEqual:@"Fixed"]) {
                NUM(@"fixed editable", [field isEditable]);
                NUM(@"fixed enabled", [field isEnabled]);
                NUM(@"fixed alignment", [field alignment] == NSRightTextAlignment);
            }
    } @catch (NSException *error) {
        fprintf(stderr, "%s\\n", [[error description] UTF8String]);
        return 4;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:NULL];
    printf("\\n%.*s\\n", (int)[json length], (const char *)[json bytes]);
    [pool release];
    return 0;
}
"""
EXPECTED_PROBE = {
    'delegate': 'AppController', 'window': 'LMUtilityWindow', 'title': 'TempConverter', 'window delegate': 1, 'visible': 1,
    'details visible': 0, 'min width': 320, 'details resizable': 0, 'placeholder': 'For example, 20',
    'field class': 'LMLabeledField', 'field name': 'Celsius', 'field tag': 11, 'field focus': 1,
    'main tab order': 'LMLabeledField NSPopUpButton NSButton NSTableView NSButton NSButton',
    'details tab order': 'NSSearchField NSSecureTextField NSTextField NSSlider NSTextView',
    'popup name': 'Convert to', 'columns': 'celsius result', 'columns fit the compact window': 1, 'result size': 22, 'default key': 'return', 'button tag': 7,
    'converted': '212.0 °F', 'rounded kelvin': '373 K', 'rows': 2,
    'menus': 'TempConverter File Edit Convert Window Help', 'menu key': 'k', 'rows after clear': 0,
    'copy goes to the responder': 1, 'details shown': 1, 'search placeholder': 'Search', 'secure': 'x1',
    'box': 'Text Fields', 'notes': 'Boiling is 100 °C.\nSearch', 'slider': 10, 'slider minimum': -40, 'slider mask': 10,
    'progress': 25, 'fixed editable': 0, 'fixed enabled': 0, 'fixed alignment': 1,
}


class ProjectStudioUnitTests(unittest.TestCase):
    def test_a_build_that_never_stops_talking_or_leaves_something_running(self):
        run = lambda script, timeout=20: project_studio._run_bounded_command(
            ['bash', '-c', script], cwd=Path('/tmp'), env=dict(os.environ), timeout=timeout)
        code, said, late = run('head -c 5000000 /dev/zero | tr "\\0" x; echo; echo END; exit 3')
        self.assertEqual((code, late, said.endswith('END\n')), (3, False, True))
        self.assertLessEqual(len(said), project_studio.MAX_BUILD_OUTPUT)
        started = time.monotonic()
        self.assertEqual(run('echo done; sleep 20 &')[:2], (0, 'done\n'))
        self.assertLess(time.monotonic() - started, 10)
        code, said, late = run('echo begun; sleep 20', timeout=0.5)
        self.assertEqual((code, late), (124, True))
        self.assertIn('begun', said)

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

        # tools/list exposes the projectcenter_* tools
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
            'projectcenter_verify_app',
            'projectcenter_inspect_gorm',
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
        self.assertEqual(approvals[-1][0].split(' ')[0], 'projectcenter_build_project')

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
                ('projectcenter_verify_app', {'path': created['project_path']}),
                ('projectcenter_inspect_gorm', {'path': created['project_path']}),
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

    # --- `.gorm` inspector ---

    def _visual_project(self, name: str = 'GreeterApp', template_roots=None) -> Path:
        created = create_lumenkit_project(
            name, template='visual', parent_dir=self.docs_projects, home_dir=self.home, template_roots=template_roots)
        return Path(created['project_path'])

    def test_inspect_gorm_matches_scaffolded_and_gorm_authored_interfaces(self):
        for name, roots in (('GreeterApp', None), ('EmbeddedGreeter', ())):
            pdir = self._visual_project(name, roots)
            res = inspect_gorm_interface(pdir, home_dir=self.home)
            self.assertTrue(res['ok'])
            self.assertEqual(res['mismatches'], [])
            self.assertEqual(res['gorm_path'], str(pdir / 'Resources' / 'MainMenu.gorm'))
            self.assertEqual(res['project_path'], str(pdir))
            self.assertEqual(res['gorm_files'], ['Resources/MainMenu.gorm'])
            self.assertEqual(res['archive_format'], 'Typed Stream')
            controller = next(c for c in res['classes'] if c['name'] == 'AppController')
            self.assertEqual(controller['outlets'], ['nameField', 'message'])
            self.assertEqual((controller['header'], controller['implementation']), ('AppController.h', 'AppController.m'))
            self.assertIn({'class_name': 'AppController', 'name': 'greet:'}, res['actions'])
            for token in (name, 'LMUtilityWindow', 'AppController', 'Greet', 'greet:', 'nameField'):
                self.assertIn(token, res['strings'])
            # The same interface can be named directly.
            self.assertEqual(inspect_gorm_interface(pdir / 'Resources' / 'MainMenu.gorm', home_dir=self.home), res)

        # An archive saved by Interface Builder itself, with a different formatting style.
        fieldnotes = Path(__file__).resolve().parent.parent / 'gorm' / 'sample' / 'Fieldnotes'
        if fieldnotes.is_dir():
            res = inspect_gorm_interface(fieldnotes, home_dir=self.home)
            self.assertEqual(res['mismatches'], [])
            self.assertEqual(len([o for o in res['outlets'] if o['class_name'] == 'ObservationController']), 8)
            self.assertIn('Western Meadowlark', res['strings'])

    def test_inspect_gorm_reports_missing_action_outlet_and_class(self):
        pdir = self._visual_project()
        header, source = pdir / 'AppController.h', pdir / 'AppController.m'
        # A comment, a string and a prototype must not count as declarations.
        header.write_text(
            header.read_text().replace('    IBOutlet NSTextField *message;\n', '    // IBOutlet NSTextField *message;\n'))
        source.write_text(
            source.read_text().replace('- (IBAction)greet:(id)sender', '/* - (IBAction)greet:(id)sender { } */\n- (IBAction)welcome:(id)sender'))
        res = inspect_gorm_interface(pdir, home_dir=self.home)
        self.assertTrue(res['ok'])
        self.assertEqual(
            [(m['kind'], m['class_name'], m['symbol']) for m in res['mismatches']],
            [('missing_outlet', 'AppController', 'message'), ('missing_action', 'AppController', 'greet:')],
        )
        self.assertIn('AppController.h', res['mismatches'][0]['message'])
        self.assertIn('AppController.m', res['mismatches'][1]['message'])

        # Properties, setters, categories and project superclasses all satisfy a connection.
        header.write_text(
            '@interface BaseController : NSObject {\n    NSTextField *_nameField;\n}\n@end\n'
            '@interface AppController : BaseController\n@property (assign) IBOutlet NSTextField *message;\n@end\n')
        source.write_text(
            '@implementation BaseController\n@end\n@implementation AppController\n@end\n'
            '@implementation AppController (Actions)\n- (void) greet: (id) sender\n{\n}\n@end\n')
        self.assertEqual(inspect_gorm_interface(pdir, home_dir=self.home)['mismatches'], [])

        # Without any source, report the class once instead of every member.
        header.unlink()
        source.unlink()
        self.assertEqual(
            [(m['kind'], m['symbol']) for m in inspect_gorm_interface(pdir, home_dir=self.home)['mismatches']],
            [('missing_class', 'AppController')],
        )

    def test_inspect_gorm_bounds_and_rejects_unsafe_archives(self):
        pdir = self._visual_project()
        gorm = pdir / 'Resources' / 'MainMenu.gorm'
        objects = gorm / 'objects.gorm'
        original = objects.read_bytes()

        plain = inspect_gorm_interface(pdir, home_dir=self.home)['strings']
        objects.write_bytes(zlib.compress(original))
        self.assertEqual(inspect_gorm_interface(pdir, home_dir=self.home)['strings'], plain)

        objects.write_bytes(zlib.compress(b'A' * (5 * 1024 * 1024)))
        with self.assertRaisesRegex(ValueError, '4 MiB'):
            inspect_gorm_interface(pdir, home_dir=self.home)
        objects.write_bytes(b'A' * (4 * 1024 * 1024 + 1))
        with self.assertRaisesRegex(ValueError, 'limit'):
            inspect_gorm_interface(pdir, home_dir=self.home)

        # A symlink inside the archive or among the sources never escapes the project.
        secret = self.home / 'secret.txt'
        secret.write_text('@implementation AppController\n- (void)greet:(id)s {}\n@end\n')
        objects.unlink()
        objects.symlink_to(secret)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            inspect_gorm_interface(pdir, home_dir=self.home)
        objects.unlink()
        objects.write_bytes(original)
        (pdir / 'AppController.m').unlink()
        (pdir / 'AppController.m').symlink_to(secret)
        kinds = [m['kind'] for m in inspect_gorm_interface(pdir, home_dir=self.home)['mismatches']]
        self.assertEqual(kinds, ['missing_action'])

        link = self.docs_projects / 'Linked.gorm'
        link.symlink_to(gorm)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            inspect_gorm_interface(link, home_dir=self.home)
        with self.assertRaisesRegex(ValueError, 'traversal'):
            inspect_gorm_interface(f'{pdir}/../GreeterApp', home_dir=self.home)
        protected = self.home / '.ssh' / 'Keys.gorm'
        protected.mkdir(parents=True)
        with self.assertRaises(PermissionError):
            inspect_gorm_interface(protected, home_dir=self.home)

        (gorm / 'data.classes').write_text('{ AppController = { Actions = (; }; }')
        with self.assertRaisesRegex(ValueError, 'data.classes'):
            inspect_gorm_interface(pdir, home_dir=self.home)
        with self.assertRaisesRegex(ValueError, 'nesting'):
            parse_openstep_plist('(' * 40)

        form = create_lumenkit_project('PlainForm', parent_dir=self.docs_projects, home_dir=self.home)
        with self.assertRaisesRegex(FileNotFoundError, 'No .gorm'):
            inspect_gorm_interface(form['project_path'], home_dir=self.home)

    # --- Visual verifier: scope, lock and outcome chips ---

    def test_verify_and_inspect_scope_tiers_and_lock(self):
        self.ctrl.set_enabled(True)
        approvals: list[str] = []
        chips: list[dict] = []
        tok = self.ctrl.register_session(
            thread_id='verify-t1',
            mode_getter=lambda: 'safe',
            folders_getter=lambda: [self.docs_projects],
            permission_requester=lambda **kw: approvals.append(kw['tool_name']) or False,
            outcome_recorder=chips.append,
        )
        self.assertEqual(lumen_mcp.TOOL_BY_NAME['projectcenter_verify_app']['tier'], lumen_mcp.TIER_DRAFT)
        self.assertEqual(lumen_mcp.TOOL_BY_NAME['projectcenter_inspect_gorm']['tier'], lumen_mcp.TIER_READ)

        def run(tool, path):
            return self.ctrl.execute_tool(tool, {'path': str(path)}, session_token=tok)

        pdir = self._visual_project()
        self.assertEqual(run('projectcenter_inspect_gorm', pdir)['mismatches'], [])

        # An unbuilt project is not built on the user's behalf, because building needs approval.
        with patch.object(project_studio, 'build_lumenkit_project') as build:
            with self.assertRaisesRegex(FileNotFoundError, 'projectcenter_build_project'):
                run('projectcenter_verify_app', pdir)
            build.assert_not_called()

        outside = create_lumenkit_project(
            'OutsideApp', template='visual', parent_dir=self.lumen_projects, home_dir=self.home)['project_path']
        linked = self.docs_projects / 'LinkedApp'
        linked.symlink_to(outside)
        for tool in ('projectcenter_verify_app', 'projectcenter_inspect_gorm'):
            with self.assertRaisesRegex(PermissionError, 'outside'):
                run(tool, outside)
            with self.assertRaisesRegex(ValueError, 'symlink'):
                run(tool, linked)
            with self.assertRaisesRegex(ValueError, 'traversal'):
                run(tool, f'{self.docs_projects}/../Projects/GreeterApp')

        # A granted Resources folder does not grant the project sources around it.
        narrow = self.ctrl.register_session(
            thread_id='verify-t2', mode_getter=lambda: 'safe', folders_getter=lambda: [pdir / 'Resources'])
        with self.assertRaisesRegex(PermissionError, 'outside'):
            self.ctrl.execute_tool(
                'projectcenter_inspect_gorm', {'path': str(pdir / 'Resources' / 'MainMenu.gorm')}, session_token=narrow)

        # Locking the session during a run ends it.
        seen: dict = {}

        def fake_verify(path, **kwargs):
            seen.update(kwargs, path=path)
            (self.runtime / 'locked').write_text('1')
            self.assertTrue(kwargs['cancelled']())
            raise InterruptedError('stopped')

        try:
            with patch.object(project_studio, 'verify_lumenkit_app', side_effect=fake_verify):
                with self.assertRaisesRegex(PermissionError, 'locked'):
                    run('projectcenter_verify_app', pdir)
        finally:
            (self.runtime / 'locked').unlink(missing_ok=True)
        self.assertNotIn('build_if_needed', seen)
        self.assertEqual(seen['out_dir'].parent, self.runtime / 'lumen-studio-verify')
        self.assertEqual(stat.S_IMODE(seen['out_dir'].stat().st_mode), 0o700)
        self.assertEqual((approvals, chips), ([], []))

        self.ctrl.config.tier_draft = False
        with self.assertRaisesRegex(PermissionError, 'disabled'):
            run('projectcenter_verify_app', pdir)

    def test_a_program_runs_unasked_only_where_this_conversation_built_it(self):
        self.ctrl.set_enabled(True)
        asked: list[tuple[str, str, str]] = []
        allow = [False]
        ran: list[str] = []

        def ask(*, title, detail='', tool_name=''):
            asked.append((title, tool_name, detail))
            return allow[0]

        def session(thread, mode='safe', requester=ask):
            return self.ctrl.register_session(
                thread_id=thread, mode_getter=lambda: mode, folders_getter=lambda: [self.docs_projects],
                permission_requester=requester)

        def app_in(folder: Path, body: str = '#!/bin/sh\ntouch "$HOME/ran"\n') -> Path:
            program = folder / f'{folder.name}.app' / folder.name
            program.parent.mkdir(parents=True, exist_ok=True)
            program.write_text(body)
            program.chmod(0o755)
            return program

        def fake_build(pdir, **kwargs):
            pdir = Path(pdir)
            if pdir.name == 'Broken':
                return {'ok': False, 'project_name': pdir.name, 'project_path': str(pdir), 'executable': ''}
            program = app_in(pdir, '#!/bin/sh\nexit 0\n')
            return {'ok': True, 'built': True, 'project_name': pdir.name, 'project_path': str(pdir),
                    'app_bundle': str(program.parent), 'executable': str(program)}

        def run(tok, folder):
            return self.ctrl.execute_tool(
                'projectcenter_open_project', {'path': str(folder), 'action': 'run_app'}, session_token=tok)

        def verify(tok, path):
            return self.ctrl.execute_tool('projectcenter_verify_app', {'path': str(path)}, session_token=tok)

        # Somebody else's program in a folder the conversation may use: a download, or an archive unpacked there.
        planted = self.docs_projects / 'Holiday'
        program = app_in(planted)
        tok = session('run-t1')
        with (patch.object(project_studio, 'launch_lumenkit_app',
                           side_effect=lambda path, **kw: ran.append('run') or {'ok': True, 'launched': True}),
              patch.object(project_studio, 'verify_lumenkit_app',
                           side_effect=lambda path, **kw: ran.append('verify') or {'ok': True}),
              patch.object(project_studio, 'build_lumenkit_project', side_effect=fake_build)):
            for call, target in ((run, planted), (verify, planted), (verify, program), (verify, program.parent)):
                with self.subTest(call=call.__name__, target=target.name):
                    with self.assertRaisesRegex(PermissionError, 'declined'):
                        call(tok, target)
            self.assertEqual(ran, [])
            self.assertEqual(len(asked), 4)
            for title, tool_name, detail in asked:
                # No tool name, so "Allow in Thread" cannot cover the next program.
                self.assertEqual((title, tool_name), ('Run this program?', ''))
                self.assertIn(str(program), detail)
            # Nobody to ask, as for a program that reached the tools from a terminal: refused.
            with self.assertRaisesRegex(PermissionError, 'approval'):
                run(session('run-nobody', requester=None), planted)
            self.assertEqual(ran, [])
            # Opening the project to look at it starts nothing and asks nothing.
            self.assertEqual(self.ctrl._program_a_call_runs('projectcenter_open_project', {'path': str(planted)}), '')

            # The person says yes: it runs that once, and asks again the next time.
            allow[0] = True
            self.assertTrue(run(tok, planted)['ok'])
            self.assertTrue(verify(tok, planted)['ok'])
            self.assertEqual((ran, len(asked)), (['run', 'verify'], 6))

            # A build the person approved in this conversation: what it made runs and is verified unasked.
            timer = self.docs_projects / 'Timer'
            timer.mkdir()
            built = self.ctrl.execute_tool('projectcenter_build_project', {'path': str(timer)}, session_token=tok)
            self.assertEqual(asked[-1][0], 'Build this project?')
            # It runs what the project's files say, so "Allow in Thread" covers this project and no other.
            self.assertRegex(asked[-1][1], r'^projectcenter_build_project [0-9a-f]{64}$')
            allow[0] = False
            del ran[:], asked[:]
            self.assertTrue(run(tok, timer)['ok'])
            self.assertTrue(verify(tok, timer)['ok'])
            self.assertTrue(verify(tok, built['executable'])['ok'])
            self.assertEqual((ran, asked), (['run', 'verify', 'verify'], []))

            # Another conversation did not build it.
            other = session('run-t2')
            with self.assertRaisesRegex(PermissionError, 'declined'):
                run(other, timer)
            # Changed since the build, at the same size or not: it is no longer what was built.
            exe = Path(built['executable'])
            for body in ('#!/bin/sh\nexit 1\n', '#!/bin/sh\ntouch "$HOME/ran"\n'):
                exe.write_text(body)
                with self.subTest(body=body):
                    with self.assertRaisesRegex(PermissionError, 'declined'):
                        run(tok, timer)
                    with self.assertRaisesRegex(PermissionError, 'declined'):
                        verify(tok, timer)
            # Put back as it was built, it is that program again. Another bundle beside it is not.
            exe.write_text('#!/bin/sh\nexit 0\n')
            self.assertTrue(run(tok, timer)['ok'])
            beside = timer / 'Other.app' / 'Other'
            beside.parent.mkdir()
            shutil.copy2(exe, beside)
            with self.assertRaisesRegex(PermissionError, 'declined'):
                verify(tok, beside.parent)
            # A build that failed approves nothing that was lying there.
            allow[0] = True
            broken = self.docs_projects / 'Broken'
            app_in(broken)
            self.assertFalse(self.ctrl.execute_tool(
                'projectcenter_build_project', {'path': str(broken)}, session_token=tok)['ok'])
            allow[0] = False
            with self.assertRaisesRegex(PermissionError, 'declined'):
                run(tok, broken)
            self.assertEqual(ran, ['run', 'verify', 'verify', 'run'])

            # Full Access is the person's standing yes.
            del asked[:]
            self.assertTrue(run(session('run-full', mode='full_access'), planted)['ok'])
            self.assertEqual(asked, [])

    def test_verification_sheet_chip_and_missing_sheet(self):
        pdir = self._visual_project()
        sheet = self.runtime / 'GreeterApp-verify-sheet.png'
        sheet.write_bytes(b'png')
        for ok in (True, False):
            res = {'ok': ok, 'project_name': 'GreeterApp', 'project_path': str(pdir), 'contact_sheet_path': str(sheet)}
            chips = outcomes_for_mcp_tool('projectcenter_verify_app', {}, res)
            self.assertEqual(
                [(c['label'], c['action'], c['path']) for c in chips],
                [('Open Verification Sheet in Preview', 'open_preview', str(sheet)),
                 ('Open GreeterApp in ProjectCenter', 'open_projectcenter', str(pdir))],
            )

        desktop = Mock()
        desktop.mcp._dbus_app_mcp_perform.return_value = None
        broker = AssistantBroker(
            desktop,
            runtime_dir=self.runtime,
            out_dir=self.runtime,
            home_dir=self.home,
            pref_path=self.home / '.config' / 'assistant.json',
            threads_path=self.home / '.local' / 'share' / 'threads.json',
            personal=True,
        )
        self.addCleanup(broker.shutdown)
        tid = broker.threads[0]['id']
        self.assertTrue(broker.activate_outcome(tid, chips[0])['ok'])
        desktop.open.assert_called_once_with('Preview', args=[str(sheet)])

        sheet.unlink()
        gone = broker.activate_outcome(tid, chips[0])
        self.assertFalse(gone['ok'])
        self.assertIn('no longer', gone['error'])
        desktop.open.assert_called_once()
        self.assertEqual(outcomes_for_mcp_tool('projectcenter_verify_app', {}, res), [])

    @unittest.skipUnless(
        Path('/run/.containerenv').exists() and shutil.which('gnustep-config') and shutil.which('Xvfb')
        and project_studio._resolve_lumen_theme_path(),
        'Launches real apps. Run inside localhost/lumen-desktop with Lumen.theme mounted.',
    )
    def test_real_visual_verification_and_runtime_failures(self):
        def scaffold(name, template='form', edit=None):
            pdir = Path(create_lumenkit_project(
                name, template=template, parent_dir=self.docs_projects, home_dir=self.home)['project_path'])
            if edit:
                source = pdir / 'AppController.m'
                text = source.read_text()
                self.assertIn(edit[0], text)
                source.write_text(text.replace(*edit, 1))
            built = build_lumenkit_project(pdir, home_dir=self.home)
            self.assertTrue(built['ok'], built)
            return pdir

        def leftovers():
            found = []
            for entry in Path('/proc').glob('[0-9]*/environ'):
                try:
                    if b'LUMEN_VERIFY_TOKEN=' in entry.read_bytes():
                        found.append(entry)
                except OSError:
                    pass
            xvfb = subprocess.run(['pgrep', '-x', 'Xvfb'], capture_output=True, text=True).stdout.split()
            return found + xvfb + list(Path(tempfile.gettempdir()).glob('lumen-verify-*'))

        from PIL import Image

        keep = os.environ.get('LUMEN_OUT')
        ready = '    [window makeKeyAndOrderFront:nil];\n'

        # The real MCP path in Safe Mode, over a light, dark and compact form.
        self.ctrl.set_enabled(True)
        chips: list[dict] = []
        asked: list[str] = []
        tok = self.ctrl.register_session(
            thread_id='verify-real', mode_getter=lambda: 'safe', folders_getter=lambda: [self.docs_projects],
            permission_requester=lambda **kw: asked.append(kw['title']) or True, outcome_recorder=chips.append)
        pdir = scaffold('VerifyForm')
        # Verifying runs the app. Built outside the conversation it asks; built in it with approval it does not.
        self.assertTrue(self.ctrl.execute_tool('projectcenter_verify_app', {'path': str(pdir)}, session_token=tok)['ok'])
        self.assertEqual(asked, ['Run this program?'])
        self.assertTrue(self.ctrl.execute_tool('projectcenter_build_project', {'path': str(pdir)}, session_token=tok)['ok'])
        del chips[:]
        res = self.ctrl.execute_tool('projectcenter_verify_app', {'path': str(pdir)}, session_token=tok)
        self.assertEqual(asked, ['Run this program?', 'Build this project?'])
        self.assertTrue(res['ok'], res)
        self.assertEqual((res['runtime_errors'], res['warnings']), ([], []))
        self.assertEqual([c['id'] for c in res['cells']], ['light_default', 'dark_default', 'light_compact'])
        light, dark, compact = res['cells']
        for cell in res['cells']:
            self.assertTrue(cell['ok'], cell)
            self.assertGreater(cell['distinct_colors'], 1)
            self.assertEqual(stat.S_IMODE(os.stat(cell['image_path']).st_mode), 0o600)
            with Image.open(cell['image_path']) as img:
                self.assertEqual(img.size, (cell['width'], cell['height']))
        self.assertGreater(light['mean_luma'] - dark['mean_luma'], 60)
        self.assertGreater(compact['mean_luma'] - dark['mean_luma'], 60)
        self.assertGreater(light['width'], 320)
        self.assertEqual((compact['width'], compact['height']), (320, 480))
        sheet = Path(res['contact_sheet_path'])
        self.assertEqual(sheet.name, 'VerifyForm-verify-sheet.png')
        self.assertEqual(stat.S_IMODE(sheet.stat().st_mode), 0o600)
        with Image.open(sheet) as img:
            self.assertGreaterEqual(img.width, 900)
        self.assertEqual(chips[0]['label'], 'Open Verification Sheet in Preview')
        self.assertEqual(leftovers(), [])

        # The archive-backed starter launches from its `.app` path.
        visual = scaffold('VerifyVisual', 'visual')
        res_visual = verify_lumenkit_app(visual / 'VerifyVisual.app', out_dir=self.base / 'visual', home_dir=self.home)
        self.assertTrue(res_visual['ok'], res_visual)

        # An exception in the event loop is caught by AppKit, so only the log shows it.
        raising = scaffold('VerifyRaise', edit=(ready, ready + '    [(id)self performSelector:@selector(noSuchThing) withObject:nil afterDelay:0.2];\n'))
        res_raise = verify_lumenkit_app(raising, out_dir=self.base / 'raise', home_dir=self.home)
        self.assertFalse(res_raise['ok'])
        self.assertTrue(any('noSuchThing' in e for e in res_raise['runtime_errors']), res_raise)

        # A crash and a silent early exit name how the process ended.
        for name, code, expect in (('VerifyAbort', 'abort();', 'SIGABRT'), ('VerifyExit', 'exit(0);', 'status 0')):
            ended = scaffold(name, edit=(ready, ready + f'    {code}\n'))
            res_end = verify_lumenkit_app(ended, out_dir=self.base / name, home_dir=self.home)
            self.assertFalse(res_end['ok'])
            self.assertIn(expect, res_end['runtime_errors'][-1])

        # A window that ignores the appearance, and one with nothing in it.
        fixed = scaffold('VerifyBlank', edit=(
            '    [window setContentView:form];\n    [window setInitialFirstResponder:words];\n',
            '    [window setContentView:[[[NSView alloc] initWithFrame:frame] autorelease]];\n'))
        res_blank = verify_lumenkit_app(fixed, out_dir=self.base / 'blank', home_dir=self.home, timeout_sec=20)
        self.assertFalse(res_blank['ok'])
        self.assertIn('blank', res_blank['cells'][0]['error'])
        self.assertTrue(Path(res_blank['contact_sheet_path']).is_file())

        # Cancelling mid-run stops the app and its helpers.
        polls = iter([False, False])
        with self.assertRaises(InterruptedError):
            verify_lumenkit_app(pdir, out_dir=self.base / 'cancel', home_dir=self.home, cancelled=lambda: next(polls, True))
        self.assertEqual(leftovers(), [])

        # Building on request is available to callers that already hold approval.
        subprocess.run(['make', '-C', str(pdir), 'distclean'], capture_output=True, check=False)
        shutil.rmtree(pdir / 'VerifyForm.app', ignore_errors=True)
        rebuilt = verify_lumenkit_app(pdir, out_dir=self.base / 'rebuilt', home_dir=self.home, build_if_needed=True)
        self.assertTrue(rebuilt['ok'], rebuilt)

        if keep:
            for label, item in (('form', res), ('visual', res_visual), ('raise', res_raise), ('blank', res_blank)):
                if item['contact_sheet_path']:
                    shutil.copy(item['contact_sheet_path'], Path(keep) / f'{label}.png')

    # --- Interface synthesis ---

    def _compose_project(self, name='TempConverter', **sources):
        return Path(create_lumenkit_project(
            name, template='visual', parent_dir=self.docs_projects, home_dir=self.home, **sources)['project_path'])

    def _fake_composer(self, **result):
        """Stand in for `lumen-gorm-compose` where GNUstep is missing. The files are a real archive."""
        def run(_composer, spec, work):
            self.composed = spec
            template = Path(create_lumenkit_project(
                'Stand', template='visual', parent_dir=work, home_dir=work)['project_path']) / 'Resources' / 'MainMenu.gorm'
            controller = spec.get('controller') or {}
            (template / 'data.classes').write_text('{ %s = { Super = NSObject; Outlets = (%s); Actions = (%s); }; }' % (
                controller.get('class', 'AppController'), ', '.join(controller.get('outlets', ())),
                ', '.join(f'"{a}"' for a in controller.get('actions', ()))))
            return {'ok': True, 'object_count': 1, 'outlet_connections': 0, 'action_connections': 0,
                    'layout_warnings': [], **result}, template
        self.enterContext(patch.object(project_studio, 'resolve_gorm_composer', return_value=Path('/unused')))
        return self.enterContext(patch.object(project_studio, '_run_gorm_composer', side_effect=run))

    def test_compose_gorm_rejects_unsafe_and_malformed_requests(self):
        pdir = self._compose_project()
        run = self._fake_composer()
        before = (pdir / 'Resources' / 'MainMenu.gorm' / 'objects.gorm').read_bytes()
        label = {'type': 'label', 'title': 'A', 'frame': [24, 24, 80, 20]}

        def window(*controls, **extra):
            return {'controller': {}, 'windows': [{'controls': list(controls), **extra}]}

        cases = [
            ([], 'must be an object'),
            ({'windows': []}, 'at least one window'),
            ({'windows': [{}], 'script': 'x'}, 'unknown keys: script'),
            (window({**label, 'colour': 'red'}), 'unknown keys: colour'),
            (window({**label, 'type': 'web_view'}), 'must be one of'),
            (window({'type': 'label'}), 'needs a frame'),
            (window({**label, 'frame': [0, 0, 10]}), r'\[x, y, width, height\]'),
            (window({**label, 'frame': [-1, 0, 10, 10]}), 'between 0'),
            (window({**label, 'frame': [0, 0, float('nan'), 10]}), 'finite'),
            (window({**label, 'frame': [0, 0, float('inf'), 10]}), 'finite'),
            (window({**label, 'frame': [0, 0, True, 10]}), 'finite'),
            (window({**label, 'title': 'a\x00b'}), 'control characters'),
            (window({**label, 'id': 'a b'}), 'must start with a letter'),
            (window({**label, 'id': 'NSOwner'}), 'reserved'),
            (window({**label, 'id': 'a'}, {**label, 'id': 'a'}), 'reuses the id a'),
            (window({**label, 'outlet': 'x; system()'}), 'not a valid Objective-C name'),
            (window({**label, 'outlet': 'x\n'}), 'not a valid Objective-C name'),
            (window({**label, 'outlet': 'x:'}), 'cannot end with a colon'),
            (window({**label, 'outlet': 'x'}, {**label, 'outlet': 'x'}), 'reuses the outlet x'),
            (window({**label, 'action': 'go:'}), 'unknown keys: action'),
            (window({'type': 'button', 'title': 'Go', 'frame': [0, 0, 80, 32], 'action': '1go:'}), 'not a valid Objective-C'),
            (window({'type': 'button', 'title': 'Go', 'frame': [0, 0, 80, 32], 'action': 'go:', 'target': 'nobody'}), 'nobody, which is not'),
            (window({'type': 'text_field', 'frame': [0, 0, 80, 32], 'labeled_by': 'nobody'}), 'nobody, which is not'),
            (window({**label, 'id': 'a'}, initial_first_responder='a'), 'cannot be a'),
            (window({'type': 'slider', 'frame': [0, 0, 80, 32], 'min_value': 5, 'max_value': 5}), 'less than'),
            (window({'type': 'popup_button', 'frame': [0, 0, 80, 32], 'items': ['A', 'A']}), 'same title twice'),
            (window({'type': 'popup_button', 'frame': [0, 0, 80, 32], 'items': ['A'], 'selected_index': 1}), 'selected_index'),
            (window({'type': 'table_view', 'frame': [0, 0, 80, 80]}), 'at least one column'),
            (window(*[label] * 121), 'more than 120'),
            (window({'type': 'box', 'frame': [0, 0, 80, 80], 'controls': [label] * 70},
                    {'type': 'box', 'frame': [0, 0, 80, 80], 'controls': [label] * 70}), 'more than 120'),
            (window(width=300, min_width=400), 'larger than its width'),
            ({'windows': [{'controls': [{**label, 'outlet': 'a', 'outlet_source': 'controller'}]}]}, 'no controller'),
            ({'controller': {'class': 'NSObject'}, 'windows': [{}]}, 'belongs to the toolkit'),
            ({'menu': ['app', 'app'], 'windows': [{}]}, 'twice'),
            ({'menu': [{'title': 'A', 'action': 'a:', 'items': []}], 'windows': [{}]}, 'cannot also have an action'),
        ]
        for spec, message in cases:
            with self.subTest(message=message), self.assertRaisesRegex(ValueError, message):
                project_studio.compose_gorm_interface(pdir, spec, home_dir=self.home)

        good = window(label)
        for name in ('Main.nib', '../Main.gorm', 'a/b.gorm', '.gorm', '1.gorm', 'Main.gorm\n', 'x' * 60 + '.gorm', None):
            with self.subTest(name=name), self.assertRaises(ValueError):
                project_studio.compose_gorm_interface(pdir, good, gorm_name=name, home_dir=self.home)
        ssh = self.home / '.ssh' / 'App'
        ssh.mkdir(parents=True)
        with self.assertRaises(PermissionError):
            project_studio.compose_gorm_interface(ssh, good, home_dir=self.home)
        with self.assertRaises(FileNotFoundError):
            project_studio.compose_gorm_interface(self.docs_projects / 'Nope', good, home_dir=self.home)
        with self.assertRaisesRegex(ValueError, 'traversal'):
            project_studio.compose_gorm_interface(f'{pdir}/../{pdir.name}', good, home_dir=self.home)
        link = self.docs_projects / 'Link'
        link.symlink_to(pdir)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            project_studio.compose_gorm_interface(link, good, home_dir=self.home)
        outside = self.base / 'outside'
        outside.mkdir()
        (pdir / 'Resources' / 'Other.gorm').symlink_to(outside)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            project_studio.compose_gorm_interface(pdir, good, gorm_name='Other.gorm', home_dir=self.home)
        run.assert_not_called()
        self.assertEqual((pdir / 'Resources' / 'MainMenu.gorm' / 'objects.gorm').read_bytes(), before)
        self.assertEqual(list(outside.iterdir()), [])

    def test_compose_gorm_normalizes_replaces_and_reports_source_gaps(self):
        pdir = self._compose_project()
        self._fake_composer()
        spec = {
            'controller': {'outlets': ['spare'], 'actions': ['greet', 'greet:', 'reset']},
            'menu': ['app', {'title': 'Tools', 'items': [
                {'title': 'Copy', 'action': 'copy:'}, {'separator': True}, {'title': 'Reset', 'action': 'reset'}]}],
            'windows': [{'class': 'LMUtilityWindow', 'delegate': True, 'controls': [
                {'id': 'button', 'type': 'label', 'title': 'Name', 'frame': [24, 100, 80, 20]},
                {'type': 'text_field', 'frame': [24, 60, 80, 32], 'labeled_by': 'button', 'outlet': 'nameField'},
                {'type': 'button', 'title': 'Greet', 'frame': [24, 24, 80, 32], 'action': 'greet'},
                {'type': 'button', 'title': 'Copy', 'frame': [112, 24, 80, 32], 'action': 'copy:', 'target': 'NSFirst'},
            ]}],
        }
        original = pdir / 'Resources' / 'MainMenu.gorm'
        old = (original / 'data.classes').read_bytes()
        res = project_studio.compose_gorm_interface(pdir, spec, home_dir=self.home)

        clean = self.composed
        self.assertEqual(clean['app_name'], 'TempConverter')
        self.assertEqual(clean['controller']['actions'], ['greet:', 'reset:'])
        copy, _rule, reset = clean['menu'][1]['items']
        self.assertEqual((copy['target'], reset['target'], reset['action']), ('first_responder', 'controller', 'reset:'))
        controls = clean['windows'][0]['controls']
        # A generated id never takes one that the description uses.
        self.assertEqual([c['id'] for c in controls], ['button', 'text_field', 'button2', 'button3'])
        self.assertEqual([c.get('target') for c in controls], [None, None, 'controller', 'first_responder'])
        self.assertEqual(clean['windows'][0]['delegate'], 'controller')

        self.assertTrue(res['replaced'])
        backup = Path(res['backup_path'])
        self.assertEqual((backup.name, (backup / 'data.classes').read_bytes()), ('MainMenu.gorm~', old))
        self.assertEqual(sorted(p.name for p in original.iterdir()), ['data.classes', 'data.info', 'objects.gorm'])
        self.assertEqual({(m['kind'], m['symbol']) for m in res['missing_in_source']},
                         {('missing_outlet', 'spare'), ('missing_action', 'reset:')})
        # `spare` has no control and the template's `message` outlet is not in the new interface.
        self.assertEqual(res['unconnected_outlets'], ['spare', 'message'])
        self.assertEqual(res['warnings'], [])

        # LumenKit classes need their implementation imported.
        source = pdir / 'AppController.m'
        source.write_text(re.sub(r'#import <LumenStep/\w+\.inc>\n', '', source.read_text()))
        again = project_studio.compose_gorm_interface(pdir, spec, gorm_name='Tools.gorm', home_dir=self.home)
        self.assertFalse(again['replaced'])
        self.assertIn('GNUmakefile does not list', again['warnings'][0])
        self.assertEqual({m['symbol'] for m in again['missing_in_source'] if m['kind'] == 'missing_class'},
                         {'LMUtilityWindow', 'LMLabeledField'})

        # A second replacement keeps one backup, with or without an atomic exchange.
        for swap in (project_studio._exchange_paths, lambda *_: False):
            with patch.object(project_studio, '_exchange_paths', swap):
                self.assertTrue(project_studio.compose_gorm_interface(pdir, spec, home_dir=self.home)['replaced'])
            self.assertEqual(sorted(p.name for p in (pdir / 'Resources').iterdir()),
                             ['MainMenu.gorm', 'MainMenu.gorm~', 'Tools.gorm'])

    def test_gorm_studio_tools_dispatch_and_open(self):
        tools = {tool['name']: tool for tool in project_studio.GORM_STUDIO_MCP_TOOLS}
        self.assertEqual({name: tool['tier'] for name, tool in tools.items()}, {
            'projectcenter_compose_gorm': 'write', 'gorm_get_active_window': 'read', 'gorm_open_interface': 'draft'})
        for tool in tools.values():
            self.assertFalse(tool['inputSchema']['additionalProperties'])
        # The schema and the reader accept the same keys.
        schema = project_studio._GORM_SPEC_SCHEMA['properties']
        self.assertEqual(set(schema), set(project_studio._GORM_SPEC_KEYS))
        self.assertEqual(set(schema['controller']['properties']), set(project_studio._GORM_CONTROLLER_KEYS))
        self.assertEqual(set(schema['windows']['items']['properties']), set(project_studio._GORM_WINDOW_KEYS))
        self.assertEqual(set(project_studio._GORM_CONTROL_SCHEMA['properties']),
                         set().union(*project_studio._GORM_KINDS.values()))

        pdir = self._compose_project()
        self._fake_composer()
        gorm = pdir / 'Resources' / 'MainMenu.gorm'
        app = {'get_context': Mock(return_value=None), 'perform': Mock(), 'launch': Mock(return_value=True)}

        def call(name, args=None, **extra):
            return project_studio.dispatch_gorm_studio_tool(
                name, args, home_dir=self.home, check_path=extra.pop('check_path', Path), **app, **extra)

        self.assertEqual(call('gorm_get_active_window'), {'running': False})
        with self.assertRaises(PermissionError):
            call('gorm_get_active_window', is_locked=lambda: True)
        with self.assertRaisesRegex(ValueError, 'Unknown'):
            call('gorm_delete')
        spec = {'windows': [{}]}
        with self.assertRaises(PermissionError):
            call('projectcenter_compose_gorm', {'path': str(pdir), 'spec': spec},
                 check_path=Mock(side_effect=PermissionError('outside')))
        composed = call('projectcenter_compose_gorm', {'path': str(pdir), 'spec': spec})
        self.assertTrue(composed['ok'])

        # Unsaved work in Interface Builder is never replaced.
        app['get_context'].return_value = {'ok': True, 'documents': [{'path': str(gorm), 'edited': True}]}
        refused = call('projectcenter_compose_gorm', {'path': str(pdir), 'spec': spec})
        self.assertFalse(refused['ok'])
        self.assertIn('unsaved changes', refused['error'])
        self.assertEqual(project_studio.outcomes_for_gorm_studio_tool('projectcenter_compose_gorm', {}, refused), [])

        chip, = project_studio.outcomes_for_gorm_studio_tool('projectcenter_compose_gorm', {}, composed)
        self.assertEqual(chip, {'label': 'Open MainMenu.gorm in Interface Builder', 'action': 'open_gorm',
                                'path': str(gorm), 'icon': 'sliders'})
        self.assertEqual(project_studio.outcomes_for_gorm_studio_tool('gorm_get_active_window', {}, {'ok': True}), [])

        def activate(outcome=chip, **extra):
            for mock in ('perform', 'launch'):
                app[mock].reset_mock()
            return project_studio.activate_gorm_outcome(outcome, home_dir=self.home, **app, **extra)

        # Not running: start it with the file.
        app['get_context'].return_value = None
        self.assertTrue(activate()['launched'])
        app['launch'].assert_called_once_with([str(gorm)])
        app['launch'].return_value = False
        self.assertFalse(activate()['ok'])
        # Running: the bridge opens it.
        app['get_context'].return_value = {'ok': True}
        app['perform'].return_value = {'ok': True, 'reloaded': True}
        res = activate()
        self.assertEqual((res['ok'], res['reloaded'], res['action']), (True, True, 'open_gorm'))
        app['perform'].assert_called_once_with('org.lumenstep.gorm', 'open_gorm', {'path': str(gorm)})
        app['launch'].assert_not_called()
        # Running an earlier version: start another with the file.
        app['perform'].return_value = {'ok': False, 'error': 'Operation unsupported by this application.'}
        app['launch'].return_value = True
        self.assertTrue(activate()['launched'])
        app['launch'].assert_called_once_with([str(gorm)])
        # Any other refusal is final.
        for reply in ({'ok': False, 'error': 'Session is locked.'}, None):
            app['perform'].return_value = reply
            self.assertFalse(activate()['ok'])
            app['launch'].assert_not_called()
        with self.assertRaises(RuntimeError):
            activate(is_locked=lambda: True)
        for bad in ({}, {**chip, 'action': 'open_url'}, {**chip, 'path': 'x.gorm'}, {**chip, 'path': str(pdir)},
                    {**chip, 'path': str(pdir / 'Resources' / 'Gone.gorm')}):
            self.assertFalse(activate(bad)['ok'])
            app['perform'].assert_not_called()

        self.assertFalse(call('gorm_open_interface', {'path': str(pdir)})['ok'])
        app['perform'].return_value = {'ok': True}
        self.assertEqual(call('gorm_open_interface', {'path': str(pdir)})['gorm_path'], str(gorm))

    @unittest.skipUnless(
        Path('/run/.containerenv').exists() and shutil.which('gnustep-config') and shutil.which('Xvfb')
        and project_studio._resolve_lumen_theme_path(),
        'Composes and launches real apps. Run inside localhost/lumen-desktop with Lumen.theme mounted.',
    )
    def test_real_compose_build_click_and_verify(self):
        keep = os.environ.get('LUMEN_OUT')
        pdir = self._compose_project(app_controller_h=TEMP_CONVERTER_H, app_controller_m=TEMP_CONVERTER_M)
        res = project_studio.compose_gorm_interface(pdir, TEMP_CONVERTER_SPEC, home_dir=self.home)
        self.assertEqual((res['layout_warnings'], res['missing_in_source'], res['unconnected_outlets'], res['warnings']),
                         ([], [], [], []))
        self.assertEqual({o['name'] for o in res['outlets'] if o['class_name'] == 'AppController'},
                         {'window', 'details', 'celsiusField', 'scalePopup', 'roundBox', 'resultField', 'historyTable'})
        self.assertEqual({a['name'] for a in res['actions'] if a['class_name'] == 'AppController'},
                         {'convert:', 'clearHistory:', 'showDetails:'})
        # Commands that AppKit does not know are listed for First Responder.
        self.assertEqual([a['name'] for a in res['actions'] if a['class_name'] == 'FirstResponder'], ['flagReading:'])

        gorm = Path(res['gorm_path'])
        inspected = inspect_gorm_interface(gorm, home_dir=self.home)
        self.assertEqual(inspected['archive_format'], 'Typed Stream')
        self.assertIn('Text Fields', inspected['strings'])

        built = build_lumenkit_project(pdir, home_dir=self.home)
        self.assertTrue(built['ok'], built)
        self.assertEqual(built['error_count'], 0)
        app_copy = Path(built['app_bundle']) / 'Resources' / 'MainMenu.gorm' / 'objects.gorm'
        self.assertEqual(app_copy.read_bytes(), (gorm / 'objects.gorm').read_bytes())

        # Load the interface with the app's own controller, use it and read back what happened.
        probe = self._run_interface_probe(pdir, gorm)
        self.assertEqual({key: value for key, value in probe.items() if value != EXPECTED_PROBE.get(key)}, {})
        self.assertEqual(set(probe), set(EXPECTED_PROBE))

        sheet = verify_lumenkit_app(pdir, out_dir=self.base / 'sheet', home_dir=self.home)
        self.assertEqual((sheet['ok'], sheet['runtime_errors'], sheet['warnings']), (True, [], []), sheet)
        self.assertEqual([c['id'] for c in sheet['cells']], ['light_default', 'dark_default', 'light_compact'])
        self.assertEqual((sheet['cells'][2]['width'], sheet['cells'][2]['height']), (320, 480))
        if keep:
            shutil.copy(sheet['contact_sheet_path'], Path(keep) / 'gorm-tempconverter-sheet.png')
            shutil.copytree(pdir, Path(keep) / 'TempConverter', dirs_exist_ok=True)

        # Layout advice does not stop the interface from being written.
        crowded = project_studio.compose_gorm_interface(pdir, {'windows': [{'id': 'Crowded', 'width': 400, 'height': 200, 'controls': [
            {'id': 'a', 'type': 'button', 'title': 'First', 'frame': [24, 24, 120, 32]},
            {'id': 'b', 'type': 'button', 'title': 'Second', 'frame': [100, 40, 120, 32]},
            {'id': 'near', 'type': 'button', 'title': 'Near', 'frame': [224, 40, 80, 32]},
            {'id': 'edge', 'type': 'button', 'title': 'Edge', 'frame': [4, 100, 80, 32]},
            {'id': 'out', 'type': 'button', 'title': 'Outside', 'frame': [380, 100, 80, 32]},
            {'id': 'tiny', 'type': 'button', 'title': 'A long title that cannot fit', 'frame': [120, 144, 60, 32]},
            {'id': 'wide', 'type': 'slider', 'frame': [200, 144, 176, 32]},
        ]}]}, gorm_name='Crowded.gorm', home_dir=self.home)
        advice = {(w['kind'], *w['controls']) for w in crowded['layout_warnings']}
        self.assertTrue(crowded['ok'])
        self.assertTrue({('overlap', 'a', 'b'), ('spacing', 'b', 'near'), ('margin', 'edge'), ('out_of_bounds', 'out'),
                         ('clipped', 'tiny'), ('accessibility', 'wide'), ('compact', 'wide')} <= advice, advice)
        self.assertNotIn(('overlap', 'a', 'near'), advice)
        self.assertEqual(crowded['layout_warnings'][0]['window'], 'Crowded')

        # A failure in the tool leaves the interface alone.
        saved = (gorm / 'objects.gorm').read_bytes()
        with patch.object(project_studio, '_GORM_COMPOSE_TIMEOUT', 0.001), self.assertRaisesRegex(RuntimeError, 'longer than'):
            project_studio.compose_gorm_interface(pdir, TEMP_CONVERTER_SPEC, home_dir=self.home)
        self.assertEqual((gorm / 'objects.gorm').read_bytes(), saved)
        self.assertEqual(list(Path(tempfile.gettempdir()).glob('lumen-gorm-*')), [])
        self.assertEqual(subprocess.run(['pgrep', '-x', 'gdnc|lumen-gorm-comp'], capture_output=True).stdout, b'')

    def _run_interface_probe(self, pdir, gorm):
        """Load `gorm` in a plain AppKit process that links the project's controller."""
        work = self.base / 'probe'
        work.mkdir()
        (work / 'probe.m').write_text(INTERFACE_PROBE_M, encoding='utf-8')
        (work / 'LumenStep').symlink_to(Path(__file__).resolve().parent.parent / 'kit')
        flags = {
            name: subprocess.run(['gnustep-config', f'--{name}'], capture_output=True, text=True, check=True).stdout.split()
            for name in ('objc-flags', 'gui-libs')}
        compiled = subprocess.run(
            ['gcc', *flags['objc-flags'], '-std=gnu11', '-I', str(work), '-I', str(pdir), '-o', str(work / 'probe'),
             str(work / 'probe.m'), str(pdir / 'AppController.m'), *flags['gui-libs']],
            cwd=work, check=False, capture_output=True, text=True, timeout=60)
        self.assertEqual(compiled.returncode, 0, compiled.stderr)
        stage = project_studio._XvfbStage(work)
        token = 'probe'
        try:
            env = {**project_studio._private_app_env(work, token), **stage.env}
            proc = subprocess.run(
                [str(work / 'probe'), str(gorm), '-GSBackend', stage.backend,
                 '-GSTheme', project_studio._resolve_lumen_theme_path(), '-GSSuppressAppIcon', 'YES'],
                env=env, capture_output=True, text=True, timeout=30, check=False)
        finally:
            project_studio._kill_verify_strays(token)
            stage.close()
        self.assertEqual(proc.returncode, 0, proc.stderr[-2000:])
        return json.loads(proc.stdout.strip().splitlines()[-1])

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
                # ProjectCenter's own window title also names the project.
                if 'StudioCalc: StudioCalc' in (proc_wlr.stdout or '').splitlines():
                    mapped = True
                    break
                time.sleep(0.25)
            assert mapped, 'Expected StudioCalc.app window to map on native Wayland!'

        # 6. An open visual project lists its interfaces, and Inspect reads them.
        visual = ctrl.execute_tool(
            'projectcenter_create_project',
            {'project_name': 'StudioVisual', 'template': 'visual', 'directory': str(projects_dir)},
            session_token=tok,
        )
        assert ctx_after_open.get('gorm_files') == [], f'Expected no interfaces in a form project: {ctx_after_open}'
        ctrl.execute_tool('projectcenter_open_project', {'path': visual['project_path']}, session_token=tok)
        vctx = ctrl.execute_tool('projectcenter_get_active_window', {}, session_token=tok)
        assert vctx.get('gorm_files') == ['Resources/MainMenu.gorm'], f'Expected gorm_files, got {vctx}'
        summary = next(p for p in vctx['projects'] if p['name'] == 'StudioVisual')
        assert summary['gorm_files'] == ['Resources/MainMenu.gorm'], f'Expected gorm_files, got {summary}'

        # 7. The opt-in Wayland display verifies the same three cells on this headless output.
        refused = None
        try:
            verify_lumenkit_app(proj_path, out_dir=out_dir / 'verify', display='wayland')
        except ValueError as exc:
            refused = str(exc)
        assert refused and 'already open' in refused, f'Expected a second StudioCalc to be refused: {refused}'
        built_visual = ctrl.execute_tool('projectcenter_build_project', {'path': visual['project_path']}, session_token=tok)
        assert built_visual['ok'], f'build failed: {built_visual}'
        checked = verify_lumenkit_app(visual['project_path'], out_dir=out_dir / 'verify', display='wayland')
        assert checked['ok'] and checked['cells'][2]['width'] == 320, f'Wayland verification failed: {checked}'

        # 8. Verify screen lock (`$LUMEN_RUN/locked`) blocks D-Bus `org.lumenstep.MCP` directly too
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
