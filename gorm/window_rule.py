# SPDX-License-Identifier: GPL-2.0-or-later
"""Add the rule that lets Gorm draw its own header to a labwc rc.xml."""
import sys

RULE = '''<windowRules>
    <windowRule identifier="Gorm" title="* — Gorm">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>'''

path = sys.argv[1]
text = open(path, encoding='utf-8').read()
if 'identifier="Gorm"' not in text:
    if '<windowRules>' not in text:
        sys.exit(f'{path} has no <windowRules> section')
    text = text.replace('<windowRules>', RULE, 1)
    open(path, 'w', encoding='utf-8').write(text)
