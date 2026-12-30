# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Restore LumenStep by keyboard against a stand-in helper and capture every page.

Nothing here can change a system: the helper is restore/app/test/fake-restore.
Run through restore/app/ui-test.
"""
import os
import subprocess
import sys
import tempfile
import time

APP, THEME, OUT, FAKES = sys.argv[1:5]
ONLY = sys.argv[5:]
RUNTIME = os.environ['XDG_RUNTIME_DIR']


class Restore:
    def __init__(self, first, size=(960, 640), screen=False, **settings):
        self.state = tempfile.mkdtemp(prefix='restore-state-')
        self.saved = f'{self.state}/details.txt'
        self.set(**settings)
        with open(f'{self.state}/restore.log', 'w') as log:
            log.write('2026-12-23T13:40:02 btrfs-assistant-bin failed (1): sample tool message\n')
        restart = f'{self.state}/restart'
        with open(restart, 'w') as script:
            script.write(f'#!/bin/sh\necho "$@" >{self.state}/restarted\n')
        os.chmod(restart, 0o755)
        env = dict(os.environ, LUMEN_RESTORE_HELPER=f'{FAKES}/fake-restore', LR_FAKE_STATE=self.state,
                   LUMEN_RESTORE_RESTART=restart, LUMEN_RESTORE_LOG=f'{self.state}/restore.log',
                   LUMEN_RESTORE_SAVE_TO=self.saved)
        try:
            os.unlink(f'{RUNTIME}/lumenstep-restore.page')
        except OSError:
            pass
        self.log = open(f'{self.state}/app.log', 'w')
        self.process = subprocess.Popen(
            [f'{APP}/LumenRestore', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES',
             '-GSFirstCommandKey', 'Control_L', '-GSFirstControlKey', 'Super_L', '-GSFirstAlternateKey', 'Alt_L',
             '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
             *(['-LumenRestoreScreen', 'YES'] if screen else [])], env=env, stderr=self.log, stdout=self.log)
        title = '^LumenStep$' if screen else '^Restore LumenStep$'
        self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', title).split()[0]
        self.xdo('windowmove', self.window, '40', '40', 'windowsize', self.window, str(size[0]), str(size[1]))
        self.xdo('windowfocus', self.window, 'sleep', '.5')
        self.wait(first)

    def set(self, **settings):
        for name, value in settings.items():
            with open(f'{self.state}/{name}', 'w') as file:
                file.write(f'{value}\n')

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def page(self):
        try:
            with open(f'{RUNTIME}/lumenstep-restore.page') as file:
                return file.read().strip()
        except OSError:
            return ''

    def wait(self, page, seconds=10):
        end = time.time() + seconds
        while time.time() < end:
            if self.page() == page:
                # Let the page settle: the transition takes about a third of a second.
                time.sleep(.7)
                return
            if self.process.poll() is not None:
                raise AssertionError(f'The app exited while waiting for {page}:\n' + open(self.log.name).read())
            time.sleep(.05)
        raise AssertionError(f'Expected page {page}, still on {self.page()}')

    def key(self, *names, pause=.2):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(pause)

    def go(self, page, *keys):
        """Press the keys, then expect to arrive on the page."""
        self.key(*(keys or ('Return',)))
        self.wait(page)

    def shot(self, name, settle=.3):
        time.sleep(settle)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def applied(self):
        try:
            with open(f'{self.state}/applied') as file:
                return file.read().split()
        except OSError:
            return []

    def close(self, expect_exit=True):
        if self.process.poll() is None:
            self.xdo('key', '--clearmodifiers', 'ctrl+w')
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
                if expect_exit:
                    raise AssertionError('The app did not exit when its window closed')
        self.log.close()
        log = open(self.log.name).read()
        if any(word in log.lower() for word in ('exception', 'unrecognized selector', 'assertion')):
            raise AssertionError('The app logged a problem:\n' + log)


def appearance(mode):
    with open(f'{RUNTIME}/lumen-appearance', 'w') as file:
        file.write(f'{mode} 4263EB 0\n')
    time.sleep(.3)


def desktop():
    """From the desktop: choose a copy, confirm, restore, restart. Keyboard alone."""
    appearance('light')
    app = Restore('choose', delay=2.5)
    app.shot('01-choose')
    # Nothing is chosen for you. Continue says what is missing and stays.
    app.key('Return')
    assert app.page() == 'choose'
    app.shot('02-choose-missing')
    app.key('Down', 'Down')
    app.shot('03-choose-chosen')
    app.go('ask')
    app.shot('04-ask')
    # The navigation command retraces the chooser and returns to the same review.
    app.go('choose', 'alt+Left')
    app.shot('05-choose-kept')
    app.key('alt+Left')
    assert app.page() == 'choose'
    app.go('ask', 'alt+Right')
    assert not app.applied(), 'The helper was asked to restore before the question was answered'
    app.go('choose', 'alt+Left')
    app.key('Up')
    app.go('ask', 'alt+Right')
    app.go('working')
    app.shot('06-working', settle=.8)
    # Navigation and closing the window must leave the restore running.
    app.key('alt+Left', 'alt+Right', pause=.05)
    assert app.page() == 'working'
    app.key('ctrl+w')
    time.sleep(.5)
    assert app.process.poll() is None, 'The app quit while it was restoring'
    app.wait('done', 20)
    app.shot('07-done')
    assert app.applied() == ['13'], app.applied()
    app.key('Return')
    time.sleep(.8)
    assert os.path.exists(f'{app.state}/restarted'), 'Restart Now did not restart'
    # Quietly: a broadcast would flash on the screen as the desktop closes.
    assert open(f'{app.state}/restarted').read().split() == ['reboot', '--no-wall']
    app.close()

    # Later leaves the restored copy for the next start.
    app = Restore('choose', delay=.3)
    app.key('Down')
    app.go('ask')
    app.go('working')
    app.wait('done')
    app.key('shift+Tab', 'space')
    app.process.wait(5)
    assert not os.path.exists(f'{app.state}/restarted')
    app.close()


def started():
    """Started from a copy, when the desktop won't start: one question about that copy."""
    appearance('light')
    app = Restore('ask', screen=True, started=13, delay=2)
    app.shot('10-screen-ask')
    app.go('working')
    app.shot('11-screen-working', settle=.8)
    app.wait('done', 20)
    app.shot('12-screen-done')
    assert app.applied() == ['13'], app.applied()
    app.key('Return')
    time.sleep(.8)
    assert os.path.exists(f'{app.state}/restarted')
    app.close(expect_exit=False)

    # Leaving without restoring restarts the computer as it is.
    app = Restore('ask', screen=True, started=13)
    app.key('shift+Tab', 'space')
    time.sleep(.8)
    assert os.path.exists(f'{app.state}/restarted') and not app.applied()
    app.close(expect_exit=False)

    # The copy was removed between choosing it and getting here.
    app = Restore('stop.missing', screen=True, started=7)
    app.shot('13-screen-missing')
    app.key('Return')
    time.sleep(.8)
    assert os.path.exists(f'{app.state}/restarted')
    app.close(expect_exit=False)

    app = Restore('ask', screen=True, started=13, apply='changed', delay=.3)
    app.go('working')
    app.wait('stop.changed')
    app.shot('14-screen-changed')
    app.close(expect_exit=False)

    app = Restore('ask', screen=True, started=13, apply='before', delay=.3)
    app.go('working')
    app.wait('stop.before')
    app.shot('15-screen-before')
    app.close(expect_exit=False)


def stops():
    """Every way the flow stops, each with its next step."""
    appearance('light')
    for how, page, shot in (('unsupported', 'stop.unsupported', '20-stop-unsupported'), ('off', 'stop.off', '21-stop-off'),
                            ('denied', 'stop.denied', '22-stop-denied'), ('empty', 'stop.empty', '23-stop-empty'),
                            ('broken', 'stop.list', '24-stop-list')):
        app = Restore(page, list=how)
        app.shot(shot)
        # Close is the only action, and it closes.
        app.key('Return')
        app.process.wait(5)
        app.close()

    for how, page, shot in (('missing', 'stop.missing', '25-stop-missing'), ('busy', 'stop.busy', '26-stop-busy'),
                            ('before', 'stop.before', '27-stop-before'), ('changed', 'stop.changed', '28-stop-changed'),
                            ('unknown', 'stop.unknown', '29-stop-unknown'), ('lost', 'stop.unknown', None)):
        app = Restore('choose', apply=how, delay=.3)
        app.key('Down')
        app.go('ask')
        app.go('working')
        app.wait(page)
        if shot:
            app.shot(shot)
        if how == 'before':
            # Saving the details writes them where asked.
            app.key('shift+Tab', 'space')
            time.sleep(.6)
            app.shot('30-stop-before-saved')
            details = open(app.saved).read()
            assert '"code": "failed"' in details.replace('":"', '": "') and 'sample tool message' in details, details
            # Try Again returns to the question, and this time it works.
            app.set(apply='ok')
            app.key('Tab')
            app.go('ask')
            app.go('working')
            app.wait('done')
        if how == 'missing':
            # Choose Another Copy reads the list again.
            app.go('choose')
        app.close()

    # The password prompt was dismissed: back to the question, nothing changed.
    app = Restore('choose', apply='declined', delay=.3)
    app.key('Down')
    app.go('ask')
    app.key('Return')
    time.sleep(1.5)
    app.wait('ask')
    app.shot('31-ask-declined')
    app.close()


def variants():
    """Dark, compact and Reduce Motion."""
    appearance('dark')
    app = Restore('choose', delay=1.5)
    app.key('Down')
    app.shot('40-dark-choose')
    app.go('ask')
    app.shot('41-dark-ask')
    app.go('working')
    app.shot('42-dark-working', settle=.6)
    app.wait('done')
    app.shot('43-dark-done')
    app.close()
    app = Restore('choose', apply='changed', delay=.3)
    app.key('Down')
    app.go('ask')
    app.go('working')
    app.wait('stop.changed')
    app.shot('44-dark-stop')
    app.close()

    appearance('light')
    app = Restore('choose', size=(360, 640), delay=.3)
    app.key('Down')
    app.shot('50-compact-choose')
    app.go('ask')
    app.shot('51-compact-ask')
    app.go('working')
    app.wait('done')
    app.shot('52-compact-done')
    app.close()
    app = Restore('choose', size=(360, 640), apply='before', delay=.3)
    app.key('Down')
    app.go('ask')
    app.go('working')
    app.wait('stop.before')
    app.shot('53-compact-stop')
    app.close()

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Restore('choose', delay=.3)
    app.key('Down')
    app.go('ask')
    app.shot('60-reduced-ask', settle=.1)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


SCENARIOS = {'desktop': desktop, 'started': started, 'stops': stops, 'variants': variants}
for name, scenario in SCENARIOS.items():
    if ONLY and name not in ONLY:
        continue
    scenario()
    print(f'Restore {name} passed', flush=True)
