# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Settings → Privacy with a disposable socket peer and sample folders."""
from pathlib import Path
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/recent-settings-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import Atspi, Driver, appearance, page


def sample(**changes):
    return dict(dict(enabled=True, days=30, excluded=[str(Path.home() / 'Personal Records')],
                     retention=[1, 7, 30, 90, 0], limit=200), **changes)


def push(driver, recent=None, **state):
    return driver.push({}, recent=sample() if recent is None else recent, **state)


if __name__ == '__main__':
    appearance('light')
    d = Driver()
    try:
        d.resize(872, 640)
        assert push(d, page=19) == []
        assert page() == 'Privacy'
        d.shot('privacy-light')

        d.goto('remember recently used files')
        toggle = 'Remember recently used files'
        d.focused(toggle)
        assert d.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)
        assert d.press('space') == [['recent.enabled', 0]]
        push(d, sample(enabled=False))
        d.focused(toggle)
        assert not d.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)

        d.goto('keep history for')
        d.focused('Keep history for, 30 days')
        d.key('space')
        assert d.menu() == ['1 day', '7 days', '30 days', '90 days', 'Forever']
        assert d.press('Down', 'Down', 'Return') == [['recent.days', 0]]
        push(d, sample(days=0))
        d.focused('Keep history for, Forever')

        add = 'Add Excluded Folder…'
        d.goto('add excluded folder')
        d.focused(add)
        assert d.press('Return') == []
        assert d.press('Escape') == []
        d.focused(add)
        excluded = str(Path.home() / 'Personal Records')
        d.key('Tab')
        d.focused(f'Remove {excluded} from excluded folders')
        assert d.press('Return') == [['recent.remove', excluded]]
        push(d, sample(excluded=[]))
        d.focused(add)

        # The directory picker starts at the disposable home. Enter the first
        # folder in the home column and confirm the current directory.
        chosen = Path.home() / 'Client Records'
        chosen.mkdir()
        assert d.press('Return') == []
        picker = d.xdo('getwindowfocus')
        assert d.xdo('getwindowname', picker) == 'Exclude Folder from Recent Files'
        d.xdo('mousemove', '--window', picker, '525', '56', 'click', '1',
              'sleep', '.3', 'mousemove', '--window', picker, '616', '420', 'click', '1',
              'sleep', '.3', 'mousemove', '--window', picker, '525', '56', 'click', '--repeat', '2', '1')
        assert d.press('Return') == [['recent.add', str(chosen)]]
        push(d, sample(excluded=[str(chosen)]))
        d.node(f'Remove {chosen} from excluded folders')

        label = 'Clear Recent Files…'
        d.goto('clear recent files')
        d.focused(label)
        assert d.press('Return') == []
        d.focused('Cancel')
        d.shot('privacy-clear-review')
        assert d.press('Return') == []
        d.focused(label)
        assert d.press('Return', 'Escape') == []
        d.focused(label)
        assert d.press('Return', 'Tab', 'space') == [['recent.clear', '']]

        appearance('dark')
        push(d, page=19)
        d.shot('privacy-dark')
        d.resize(320, 640)
        d.shot('privacy-compact')
        d.node('‹ All Settings')
        d.node('Keep history for, 30 days')
        d.key('ctrl+w')
        assert d.process.wait(5) == 0
    except Exception:
        print('last messages:', d.last)
        d.shot('privacy-failure')
        raise
    finally:
        if d.process.poll() is None:
            d.close()
    print('Verified Privacy search, keyboard controls, folder picker, removal and Clear review')
