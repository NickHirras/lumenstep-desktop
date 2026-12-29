# SPDX-License-Identifier: GPL-2.0-or-later
"""Where keys are kept is one rule in two languages: the broker's in Python, and kit/LumenPrivate.h in the apps
that open a file for it. A place added to one must be in the other. kit/private-test.m covers the rule itself."""
import os
from pathlib import Path
import re
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'desktop'))
import testenv
testenv.isolate()

import assistant_checkpoints
import protected_paths
import recall

HEADER = (ROOT / 'kit/LumenPrivate.h').read_text()
HOME = Path('/home/someone')


def listed(name: str) -> set[str]:
    body = re.search(rf'{name}\[\] = {{(.*?)}};', HEADER, re.S).group(1)
    return set(re.findall(r'"([^"]+)"', body))


def covered(path: str, places: set[str]) -> bool:
    return any(path == place or path.startswith(place + '/') for place in places)


class PrivatePlaces(unittest.TestCase):
    def test_every_place_of_the_broker_is_in_the_apps(self):
        home = listed('LMPrivateInHome')
        for place in (*protected_paths._PROTECTED_REL_PREFIXES, *assistant_checkpoints._AUTH_DIRS):
            self.assertTrue(covered(place, home), place)
        self.assertEqual(listed('LMPrivateParts'), set(recall._CREDENTIAL_PARTS))
        self.assertEqual(listed('LMPrivateStems'), set(recall._CREDENTIAL_STEMS))
        self.assertEqual(listed('LMPrivateNames'), set(assistant_checkpoints._SECRET_NAMES))

    def test_assistants_records_are_in_the_apps(self):
        body = re.search(r'LMPrivateRecords\[\] = {(.*?)};', HEADER, re.S).group(1)
        rows = re.findall(r'{ "(\w+)", (?:"([^"]+)"|NULL), "([^"]+)" }', body)
        said = {Path('/named', variable, place) for variable, _usual, place in rows}
        said |= {HOME / usual / place for _variable, usual, place in rows if usual}
        named = {name: f'/named/{name}' for name in ('XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_RUNTIME_DIR', 'LUMEN_RUN')}
        kept = set()
        for skip in ('', 'LUMEN_RUN'):   # without a run folder of its own, a session has the account's
            with mock.patch.dict(os.environ, {k: v for k, v in named.items() if k != skip}):
                if skip:
                    os.environ.pop(skip, None)
                protected_paths._records.cache_clear()
                kept.update(protected_paths.assistant_records(HOME))
        protected_paths._records.cache_clear()
        self.assertEqual(said, kept)
        for place in protected_paths.assistant_records(HOME):
            self.assertTrue(assistant_checkpoints.is_shielded(place / 'x', HOME), place)

    def test_every_place_of_the_apps_is_in_the_broker(self):
        inside = [HOME / place / 'x' for place in listed('LMPrivateInHome')]
        parts = [Path('/srv') / part / 'x' for part in listed('LMPrivateParts')]
        names = [Path('/srv') / name for name in listed('LMPrivateNames') | listed('LMPrivateStems')]
        for path in (*inside, *parts, *names):
            self.assertTrue(assistant_checkpoints.is_shielded(path, HOME), path)

    def test_the_words_are_the_same(self):
        import assistant_links
        said = re.search(r'stringWithFormat:@"(“%@” is kept[^"]*)"', HEADER).group(1)
        self.assertEqual(said.replace('%@', 'x'), assistant_links.refusal('private', 'x'))
        window = (ROOT / 'desktop/AssistantReading.inc').read_text()
        for words in (HEADER, window):
            self.assertIn(f'@"{assistant_links.refusal("own", "x")}"', words)
        self.assertIn(f'@"{assistant_links.refusal("hidden", "x")}"', window)


if __name__ == '__main__':
    unittest.main()
