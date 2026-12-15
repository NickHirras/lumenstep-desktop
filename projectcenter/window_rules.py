# SPDX-License-Identifier: GPL-2.0-or-later
"""Let ProjectCenter draw its own header in a labwc configuration.

The rule is applied to a copy of desktop/config/rc.xml. It is a no-op once the
desktop configuration carries the rule itself.
"""
from pathlib import Path
import sys

RULE = '''    <windowRule identifier="ProjectCenter" title="* — ProjectCenter">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>
'''
path = Path(sys.argv[1])
text = path.read_text(encoding='utf-8')
if 'identifier="ProjectCenter"' not in text:
    marker = '  </windowRules>'
    if marker not in text:
        raise SystemExit(f'No windowRules section in {path}')
    path.write_text(text.replace(marker, RULE + marker, 1), encoding='utf-8')
