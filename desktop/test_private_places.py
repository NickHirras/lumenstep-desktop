# SPDX-License-Identifier: GPL-2.0-or-later
"""Where keys are kept is one rule in two languages: the broker's in Python, and kit/LumenPrivate.h in the apps
that open a file for it. A place added to one must be in the other. kit/private-test.m covers the rule itself."""
from pathlib import Path
import re
import sys
import unittest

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


if __name__ == '__main__':
    unittest.main()
