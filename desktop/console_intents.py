# SPDX-License-Identifier: GPL-2.0-or-later
"""Local English requests become editable proposals, without looking up or executing targets."""
import re

_QUOTED = re.compile(r'''(?<![^\s,;])(?:"[^"]*"|'[^']*'|“[^”]*”|‘[^’]*’)(?=$|[\s,;.!?])''')
_BAD_QUOTE = re.compile(r'''["“”‘]|(?<!\w)['’]|['’](?!\w)''')
_SEPARATOR = re.compile(r'[,;]|[.!?](?=\s|$)|(?<!\S)(?:and(?:\s+then)?|then)(?=\s|$)|$', re.I)
_CONDITIONAL = re.compile(r'\b(?:if|unless|when|whenever|before|after|otherwise|except|instead|or|provided|'
                          r'once|as soon as|as long as|depending on|in case)\b', re.I)
_COURTESY = re.compile(r'^(?:(?:can|could|would|will) you )?(?:(?:please|kindly) )?', re.I)
_NUMBERS = {word: i for i, word in enumerate(
    'one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen '
    'sixteen seventeen eighteen nineteen twenty'.split(), 1)}
_NUMBERS.update({'a': 1, 'an': 1, 'thirty': 30, 'forty-five': 45, 'sixty': 60, 'ninety': 90})


def duration(value):
    if not value:
        return 'on'
    if value in ('half an hour', 'half hour', 'a half hour'):
        return '30m'
    match = re.fullmatch(r'([a-z-]+|[0-9]{1,4}) *(h(?:ours?|rs?)?|m(?:inutes?|ins?)?)', value)
    if not match:
        return None
    amount, units = match.groups()
    n = int(amount) if amount.isdecimal() else _NUMBERS.get(amount, 0)
    if 0 < n <= (24 if units.startswith('h') else 1440):
        return f'{n}{units[0]}'


_DEVICE = r'(?:my |the |this )?(?:computer|laptop|desktop|system|machine|pc|screen|display)'
_COMPUTER = rf'(?:{_DEVICE} )?'


def _level(text, control):
    # Only absolute levels are supported. Never guess the amount of a relative adjustment.
    name = rf'(?:my |the )?{control}'
    match = re.fullmatch(rf'(?:(?:set |change |turn )?{name} (?:(?:up |down )?to )?|'
                         rf'(?:lower|raise|reduce|increase|turn down|turn up) {name} to )'
                         r'([0-9]{1,3})(?:%| percent)?', text)
    if match and int(match[1]) <= 100:
        return int(match[1])


def _awake(value):
    if value and re.fullmatch(r'indefinitely|(?:my |the |ai |coding )*agents (?:run|work|are (?:running|working))', value):
        return 'on' if value == 'indefinitely' else 'agents'
    period = duration(value)
    # The resolver explains which lengths Keep Awake supports.
    return {'60m': '1h', '120m': '2h'}.get(period, period)


def _power(text):
    if (re.fullmatch(rf'(?:allow|resume|enable) (?:automatic )?sleep|let {_COMPUTER}sleep(?: again)?|'
                     rf'(?:turn|switch) keep awake off|keep awake off|'
                     rf'(?:turn off|switch off|disable|stop) (?:keep awake|keeping {_COMPUTER}awake)', text)):
        return ['power', 'awake', 'off']
    match = re.fullmatch(rf'(?:(?:keep|stay) {_COMPUTER}awake|(?:(?:turn|switch) on|enable|start) keep awake|'
                         rf'(?:keep|prevent|stop) {_DEVICE} from (?:going to sleep|sleeping)|'
                         r'(?:prevent|block|disable|pause) (?:automatic )?sleep)'
                         r'(?: (?:for (?:the next )?|while )?(.+))?', text)
    if match and (value := _awake(match[1])):
        return ['power', 'awake', value]
    # A bare adjective is too vague. Require a verb or name the mode.
    verb = r'(?:(?:set|change|switch|use|apply|enable|turn on) (?:to )?(?:the |my )?)'
    kind = r'(?:power (?:mode|profile)|(?:power )?mode|profile)'
    names = r'(power[ -]sav(?:er|ing)|balanced|(?:high )?performance)'
    match = (re.fullmatch(rf'{verb}(?:power (?:mode|profile) )?(?:to )?{names}(?: {kind})?', text)
             or re.fullmatch(rf'{names} {kind}|power (?:mode|profile) (?:to )?{names}', text))
    if match:
        name = next(filter(None, match.groups()))
        return ['power', 'profile', 'power-saver' if name.startswith('power') else name.split()[-1]]
    if level := _level(text, r'(?:(?:display|screen|laptop) )?brightness'):
        return ['power', 'brightness', str(level)]
    match = re.fullmatch(r'(?:dim|brighten) (?:my |the )?(?:display|screen) to ([0-9]{1,3})(?:%| percent)?', text)
    if match and 1 <= int(match[1]) <= 100:
        return ['power', 'brightness', str(int(match[1]))]
    match = re.fullmatch(r'(?:turn|switch) (on|off) (?:the |my )?battery saver(?: mode)?|'
                         r'(?:(?:turn|switch) )?(?:the |my )?battery saver(?: mode)? (on|off)', text)
    if match:
        return ['power', 'saver', match[1] or match[2]]
    match = re.fullmatch(r'(enable|start|use|disable|stop) (?:the |my )?battery saver(?: mode)?', text)
    if match:
        return ['power', 'saver', 'off' if match[1] in ('disable', 'stop') else 'on']


def _clock(value):
    if value in ('noon', 'midnight'):
        return '12:00' if value == 'noon' else '00:00'
    match = re.fullmatch(r'([0-9]{1,2})(?::([0-5][0-9]))?(?: *([ap])\.?m)?', value)
    if match:
        h, minutes, period = match.groups()
        hour = int(h)
        if period and 1 <= hour <= 12:
            hour = hour % 12 + (12 if period == 'p' else 0)
        elif period or not minutes or hour > 23:
            return None
        return f'{hour:02}:{minutes or "00"}'


def _setting(text):
    if power := _power(text):
        return power
    widgets = r'(?:my |the )?(?:desktop )?widgets'
    if re.fullmatch(r'(?:show|enable|turn on) ' + widgets, text):
        return ['widgets', 'enable']
    if re.fullmatch(r'(?:hide|disable|turn off) ' + widgets, text):
        return ['widgets', 'disable']
    dnd = r'(?:do not disturb|dnd|quiet mode)'
    if re.fullmatch(rf'(?:(?:turn|switch) off|disable|stop) {dnd}|(?:(?:turn|switch) )?{dnd} off|'
                    r'(?:resume|allow|unmute|enable|turn on) (?:my |the )?(?:notifications|alerts)(?: again)?', text):
        return ['quiet', 'off']
    match = re.fullmatch(rf'(?:(?:(?:turn|switch) on|enable|start|set) {dnd}|(?:(?:turn|switch) )?{dnd}(?: on)?|'
                         r"(?:silence|pause|mute|quiet|disable|turn off|snooze) (?:my |the )?(?:notifications|alerts)|"
                         r"quiet|(?:do not|don['’]t) disturb me)"
                         r"(?: for (?:the next )?(.+)| (?:until|till) (.+))?", text)
    if match:
        if match[2]:
            if end := _clock(match[2]):
                return ['quiet', 'until', end]
        elif period := duration(match[1]):
            return ['quiet', period]
    match = re.fullmatch(r'(?:(?:set|change|switch|use|apply|enable|turn on) (?:the |my )?'
                         r'(?:(?:appearance|theme) )?(?:to )?)?'
                         r'(dark|light|auto|automatic)(?: mode| theme| appearance)?', text)
    if match:
        return ['theme', 'auto' if match[1] == 'automatic' else match[1]]
    if (level := _level(text, r'(?:output |speaker |audio )?volume')) is not None:
        return ['audio', 'volume', str(level)]
    match = re.fullmatch(r'(mute|unmute)(?: (?:my |the )?(?:speakers|audio|sound|volume))?', text)
    if match:
        return ['audio', match[1]]


# Keep explicit noun phrases ahead of generic ones ("start my Evening workflow").
_NAMED = (
    (r'(?:run|start|play) (?:my |the )?(?:workflow (?:named |called )?(.+)|(.+) workflow)', ('run',)),
    (r'run (?:my |the )?(.+)', ('run',)),
    (r'(?:set up|setup|apply|restore|activate|load|switch to|start) (?:my |the )?'
     r'(?:(?:scene|layout|environment) (?:named |called )?(.+)|(.+) (?:scene|layout|environment))', ('scene', 'apply')),
    (r'(?:restore|set up|apply) (?:my |the )?(.+)', ('scene', 'apply')),
    (r'(?:change|switch) (?:my |the )?(?:workspace|desk|desktop)s? to (.+)', ('workspace', 'switch')),
    (r'(?:switch to|go to|move to|take me to|activate) (?:my |the )?'
     r'(?:(?:workspace|desk|desktop) (.+)|(.+) (?:workspace|desk|desktop))', ('workspace', 'switch')),
    (r'(?:connect|reconnect) (?:to )?(?:my |the )?(?:bluetooth )?(.+?)(?: via bluetooth)?',
     ('bluetooth', 'connect')),
    (r'disconnect (?:from )?(?:my |the )?(?:bluetooth )?(.+?)(?: from bluetooth)?',
     ('bluetooth', 'disconnect')),
    (r'(?:(?:set|switch|change) (?:my |the )?(?:audio |sound )?output to (?:my |the )?(.+)'
     r'|use (?:my |the )?(.+) (?:for audio|as (?:my |the )?(?:audio )?output))', ('audio', 'use')),
    (r'(?:open(?: up)?|show|bring up) (?:my |the )?(?:(?:document|file) (.+)|(.+\.(?:md|txt)|notes))', ('notes',)),
    (r'(?:open(?: up)?|launch|start|bring up|fire up) (?:my |the )?(?:app )?(.+)', ('open',)),
)


def _intent(clause, app_list, tiling=False):
    text = _COURTESY.sub('', clause).strip()
    text = re.sub(r' +please$', '', text, flags=re.I)
    setting = _setting(' '.join(text.casefold().split()))
    if setting:
        return setting
    verb = r'(?:(?:put|move(?! to )|place|tile|snap|arrange) )'
    if tiling:
        verb += '?'
    match = re.fullmatch(rf'{verb}(?:my |the )?(.+?)(?: window)? (?:on |to |at )?(?:the )?'
                         r'(left|right|top|bottom)(?: side| half)?', text, re.I)
    if match:
        name = match[1].strip()
        if _QUOTED.fullmatch(name):
            name = name[1:-1]
        if name and not _BAD_QUOTE.search(name) and not name.startswith('-'):
            return ['windows', 'tile', name, match[2].lower()]
    for pattern, command in _NAMED:
        match = re.fullmatch(pattern, text, re.I)
        if not match:
            continue
        target = next(value for value in match.groups() if value).strip()
        if _QUOTED.fullmatch(target):
            target = target[1:-1]
        elif _BAD_QUOTE.search(target):
            return None
        if not target.strip() or target.startswith('-'):
            return None
        if command == ('open',) and target.casefold().endswith(('.md', '.txt')):
            return ['notes', target]
        if command[0] == 'bluetooth' and re.search(r'\b(?:wi-?fi|vpn|network|internet)\b', target, re.I):
            return None
        return [*command, target]
    # A list such as "open Mail and Calendar" may omit its repeated verb.
    # Never infer another action from a sentence or a multiword instruction.
    if app_list and (_QUOTED.fullmatch(text) or
                     text[:1].isupper() and re.fullmatch(r'[\w.-]+', text)):
        return _intent('open ' + text, False)


def _mask(text):
    # Mask quotes without moving offsets, so punctuation inside names stays literal.
    return _QUOTED.sub(lambda m: '_' * len(m[0]), text)


def _ambiguous(masked):
    return (_BAD_QUOTE.search(masked) or _CONDITIONAL.search(masked)
            or re.search(r'\b(?:and|then)[.!?]*$', masked, re.I)
            or re.search(r"[|$`<>\\]|&&|\b(?:never|without|avoid|skip|no|neither|nor|cannot|maybe|perhaps)\b|"
                         r"(?:\b(?:not|dont)|n['’]t)\b(?! disturb\b)", masked, re.I))


def _invalid(text):
    return not isinstance(text, str) or len(text) > 4096 or not text.isprintable() or not text.strip()


def blocked(text):
    """Do not guess at the meaning of sensitive or ambiguous unmatched requests."""
    if _invalid(text):
        return True
    masked = _mask(text.strip())
    return bool(_ambiguous(masked) or masked.startswith('/')
                or re.search(r'\b(?:until|till|while|close|quit|exit|kill|delete|remove|erase|uninstall|'
                             r'restart|reboot|shut ?down|power off|log ?out|sign out|unlock|unlocked)\b', masked, re.I)
                or re.search(r'\b(?:brightness|volume) (?:up |down )?by\b', masked, re.I))


def parse(text):
    """Keep unrecognized clauses editable. Never infer a subset of a conditional request."""
    if _invalid(text):
        raise ValueError('Use a single line of up to 4096 printable characters.')
    text = text.strip()
    masked = _mask(text)
    if _ambiguous(masked):
        return [['?', text]]
    result = []
    start = 0
    app_list = False
    for sep in _SEPARATOR.finditer(masked):
        clause = text[start:sep.start()].strip()
        start = sep.end()
        if clause and clause.casefold() != 'please':
            previous = result[-1] if result else []
            tiling = len(previous) == 4 and previous[:2] == ['windows', 'tile']
            row = _intent(clause, app_list, tiling) or ['?', clause]
            # Only a fully recognized quiet timer may consume "until".
            unquoted = _mask(clause)
            if re.search(r'\b(?:until|till)\b', unquoted, re.I) and row[:2] != ['quiet', 'until']:
                return [['?', text]]
            if re.search(r'\bwhile\b', unquoted, re.I) and row != ['power', 'awake', 'agents']:
                return [['?', text]]
            if tiling and row[:2] == ['windows', 'tile']:
                previous.extend(row[2:])
            else:
                result.append(row)
            app_list = row[0] == 'open'
        if sep[0].casefold() not in (',', 'and'):
            app_list = False
    return result or [['?', text]]
