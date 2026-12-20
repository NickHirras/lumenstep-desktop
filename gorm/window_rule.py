# SPDX-License-Identifier: GPL-2.0-or-later
"""Add the rule that lets Interface Builder draw its own header to a labwc rc.xml."""
import sys

RULE = '''<windowRules>
    <windowRule identifier="InterfaceBuilder" title="* — Interface Builder">
      <action name="SetDecorations" decorations="border"/>
    </windowRule>'''

path = sys.argv[1]
text = open(path, encoding='utf-8').read()
if 'identifier="InterfaceBuilder"' not in text:
    if '<windowRules>' not in text:
        sys.exit(f'{path} has no <windowRules> section')
    text = text.replace('<windowRules>', RULE, 1)
    open(path, 'w', encoding='utf-8').write(text)
