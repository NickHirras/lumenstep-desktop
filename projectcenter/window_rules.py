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
    text = text.replace(marker, RULE + marker, 1)
if sys.argv[2:3] in (['test'], ['screenshots']):
    for key, width, height, y in [('F8', 920, 950, 40), ('F9', 830, 700, 114), ('F10', 1280, 820, 114)]:
        binding = (f'<keybind key="{key}"><action name="ResizeTo" width="{width}" height="{height}"/>'
                   f'<action name="MoveTo" x="160" y="{y}"/></keybind>')
        text = text.replace('<keyboard>', '<keyboard>' + binding, 1)
path.write_text(text, encoding='utf-8')
