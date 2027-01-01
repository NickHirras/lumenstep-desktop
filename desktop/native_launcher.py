# SPDX-License-Identifier: GPL-2.0-or-later
"""AppKit renders the shared catalog, dock layout, live window choices and instant answers."""
import ast
import hashlib
import math
import os
from pathlib import Path
import re
import sqlite3
import threading
from urllib.parse import quote

from gi.repository import Gio, GLib

import doors
import recall
import reference_mcp
import dock_place
from launcher import GRID, SETTINGS, TRASH, animations
from desktop_trash import (
    open_trash_in_files,
    trash_accessible_label,
    trash_item_count,
)
from launcher_search import (
    FileNameSearch,
    WebSuggestSearch,
    search_in_apps_rows,
    search_settings,
)
from dock_stacks import (
    POPOVER_WIDTH,
    build_quick_look_payload,
    folder_accessible_label,
    folder_path_from_key,
    folder_key,
    is_folder_key,
    open_folder_in_files,
    open_item_default,
    scan_folder_stack,
)
from native_controls import artwork
from opening import Opening
from tile_pairs import is_pair_key, pair_accessible_label, pair_id_from_key


FIRST_ROWS = 20  # Fills the card, five apps wide and four high.
MAX_ROWS = 100


def _browser():
    return Gio.AppInfo.get_default_for_uri_scheme('https')


def _activities_controller(desktop):
    act = getattr(desktop, 'activities', None)
    return act if getattr(act, '_is_activities_controller', False) is True else None


# ============================================================================
# Instant math, bases and units
# ============================================================================
# Keep names, precedence and unit spellings in step with LMEvaluateQuickInsert
# in LumenQuickInsert.m: `^` is a power and `log` is base 10.

MAX_CALC_CHARS = 160
MAX_CALC_BITS = 1000  # Every such integer also fits a float.

_CALC_TOKEN = re.compile(
    r'\s*(?:(?P<number>0x[0-9a-f]+|0b[01]+|0o[0-7]+|(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)(?![\w.])'
    r'|(?P<name>[a-z]\w*)|(?P<op>\*\*|//|[-+*/%^(),]))', re.I)
_CALC_REPLACEMENTS = str.maketrans({
    '×': '*', '·': '*', '÷': '/', '−': '-', 'π': ' pi ', '℃': '°C', '℉': '°F',
    '\u00a0': ' ', '\u2009': ' ', '\u202f': ' '})
_CONVERSION = re.compile(r'(.+)(?:\s(?:to|in|as)\s|->|→)\s*(\S.*)', re.I)
_CONSTANTS = {'pi': math.pi, 'e': math.e, 'tau': math.tau, 'phi': (1 + math.sqrt(5)) / 2}


def _round(value, digits=0):
    """Round halves away from zero, as people and Quick Insert do. Python rounds them to even."""
    if digits != int(digits) or abs(digits) > 15:
        raise ValueError('digits')
    scale = 10.0 ** int(digits)
    return math.copysign(math.floor(abs(value) * scale + 0.5) / scale, value)


def _tan(value):
    result = math.tan(value)
    if abs(result) > 1e15:  # A quarter turn has no tangent. Floats only come close to it.
        raise ValueError('tan')
    return result


_FUNCTIONS = {  # name: function, allowed argument counts
    'sqrt': (math.sqrt, (1,)), 'cbrt': (math.cbrt, (1,)), 'abs': (abs, (1,)), 'exp': (math.exp, (1,)),
    'sin': (math.sin, (1,)), 'cos': (math.cos, (1,)), 'tan': (_tan, (1,)),
    'asin': (math.asin, (1,)), 'acos': (math.acos, (1,)), 'atan': (math.atan, (1,)),
    'sind': (lambda v: math.sin(math.radians(v)), (1,)), 'cosd': (lambda v: math.cos(math.radians(v)), (1,)),
    'tand': (lambda v: _tan(math.radians(v)), (1,)),
    'ln': (math.log, (1,)), 'log': (math.log10, (1,)), 'log10': (math.log10, (1,)), 'log2': (math.log2, (1,)),
    'round': (_round, (1, 2)), 'floor': (math.floor, (1,)), 'ceil': (math.ceil, (1,)),
    'pow': (lambda a, b: _power(a, b), (2,)), 'min': (min, (2, 3, 4)), 'max': (max, (2, 3, 4)),
}
_TRIG = frozenset({'sin', 'cos', 'tan', 'sind', 'cosd', 'tand'})


def _power(base, exponent):
    if isinstance(base, int) and isinstance(exponent, int) and exponent > 0 and abs(base) > 1:
        if exponent * abs(base).bit_length() > MAX_CALC_BITS:
            raise OverflowError('power')
    return base ** exponent


_OPERATORS = {
    ast.Add: lambda a, b: a + b, ast.Sub: lambda a, b: a - b, ast.Mult: lambda a, b: a * b,
    ast.Div: lambda a, b: a / b, ast.FloorDiv: lambda a, b: a // b, ast.Mod: lambda a, b: a % b,
    ast.Pow: _power,
}


def _bounded(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):  # Also rejects complex roots.
        raise ValueError('type')
    if isinstance(value, float) and not math.isfinite(value):
        raise OverflowError('range')
    if isinstance(value, int) and value.bit_length() > MAX_CALC_BITS:
        raise OverflowError('range')
    return value


def _calc_node(node):
    """Evaluate the few node types arithmetic needs. Anything else is not a calculation."""
    kind = type(node)
    if kind is ast.Constant:
        return _bounded(node.value)
    if kind is ast.Name:
        return _CONSTANTS[node.id]
    if kind is ast.UnaryOp and type(node.op) in (ast.UAdd, ast.USub):
        value = _calc_node(node.operand)
        return -value if type(node.op) is ast.USub else value
    if kind is ast.BinOp and type(node.op) in _OPERATORS:
        left, right = _calc_node(node.left), _calc_node(node.right)
        if type(node.op) in (ast.Add, ast.Sub) and _is_percent(node.right):
            right *= left  # 200 + 10% adds a tenth of 200.
        return _bounded(_OPERATORS[type(node.op)](left, right))
    if _is_percent(node):
        return _bounded(_calc_node(node.args[0]) / 100)
    if kind is ast.Call and type(node.func) is ast.Name and not node.keywords:
        function, counts = _FUNCTIONS[node.func.id]
        if len(node.args) not in counts:
            raise ValueError('arguments')
        value = _bounded(function(*map(_calc_node, node.args)))
        return 0 if node.func.id in _TRIG and abs(value) < 1e-12 else value
    raise ValueError('syntax')


def _is_percent(node):
    return type(node) is ast.Call and type(node.func) is ast.Name and node.func.id == '_percent'


def _calc_tokens(text):
    """Split `text` and turn postfix `%` into a call that no query can spell."""
    found, position = [], 0
    while position < len(text):
        match = _CALC_TOKEN.match(text, position)
        if not match:
            return []
        found.append((match.lastgroup, match[match.lastgroup].lower()))
        position = match.end()
    out, opened, start, after_percent = [], [], 0, False
    for index, (group, token) in enumerate(found):
        if group == 'name':
            if token == 'of' and after_percent:
                out.append('*')
                after_percent = False
                continue
            if token not in _FUNCTIONS and token not in _CONSTANTS:
                return []
        after_percent = False
        if token == '%':
            following = found[index + 1] if index + 1 < len(found) else ('op', ')')
            if following[1] == 'of' or following[0] == 'op' and following[1] != '(':
                out[start:] = ['_percent', '(', *out[start:], ')']
                after_percent = True
                continue
        # Remember where the operand before a later `%` begins.
        if token == '(':
            called = bool(out) and out[-1] in _FUNCTIONS
            opened.append(len(out) - called)
        elif token == ')':
            if not opened:
                return []
            start = opened.pop()
        elif group != 'op':
            start = len(out)
        if group == 'number' and token[:2] not in ('0x', '0b', '0o'):
            token = token.lstrip('0') or '0'  # Python rejects 007.
            token = '0' + token if token[0] in '.e' else token
        out.append('**' if token == '^' else token)
    return out


def _calculate(text):
    """Return the value of an expression and whether it holds an operation, or None."""
    tokens = _calc_tokens(text)
    if not tokens:
        return None
    try:
        body = ast.parse(' '.join(tokens), mode='eval').body
        value = _calc_node(body)
    except (ArithmeticError, KeyError, MemoryError, RecursionError, SyntaxError, TypeError, ValueError):
        return None
    inner = body
    while type(inner) is ast.UnaryOp:
        inner = inner.operand
    return value, type(inner) in (ast.BinOp, ast.Call)


def _show_number(value, decimals=None):
    if isinstance(value, float) and value.is_integer() and abs(value) < 1e15:
        value = int(value)
    if isinstance(value, int) and abs(value) < 10 ** 21:
        return str(value)
    if decimals is not None and 1 <= abs(value) < 1e15:
        return f'{value:.{decimals}f}'.rstrip('0').rstrip('.')
    text = f'{value:.{12 if decimals is None else 4}g}'
    return re.sub(r'e([+-])0*', lambda sign: 'e' + sign[1].strip('+'), text)


_BASES = {'hex': 16, 'hexadecimal': 16, 'dec': 10, 'decimal': 10, 'bin': 2, 'binary': 2, 'oct': 8, 'octal': 8}
_BASE_NAMES = {16: 'hexadecimal', 10: 'decimal', 2: 'binary', 8: 'octal'}
_BASE_FORMATS = {16: '0x{:X}', 10: '{}', 2: '0b{:b}', 8: '0o{:o}'}


def _show_base(value, base):
    if isinstance(value, float):
        if not value.is_integer() or abs(value) > 2 ** 53:
            return ''
        value = int(value)
    return ('-' if value < 0 else '') + _BASE_FORMATS[base].format(abs(value))


def _unit_table():
    """Map each spelling to (family, scale to the family's base unit, name to show)."""
    families = {
        'Temperature': (('°C', 0, 'c °c celsius'), ('°F', 0, 'f °f fahrenheit'), ('K', 0, 'k kelvin')),
        'Length': (('mm', .001, 'mm millimeter millimeters'), ('cm', .01, 'cm centimeter centimeters'),
                   ('m', 1, 'm meter meters'), ('km', 1000, 'km kilometer kilometers'),
                   ('in', .0254, 'in inch inches'), ('ft', .3048, 'ft foot feet'), ('yd', .9144, 'yd yard yards'),
                   ('mi', 1609.344, 'mi mile miles'), ('nmi', 1852, 'nmi')),
        'Mass': (('mg', 1e-6, 'mg milligram milligrams'), ('g', .001, 'g gram grams'),
                 ('kg', 1, 'kg kilogram kilograms'), ('t', 1000, 't tonne tonnes'),
                 ('oz', .028349523125, 'oz ounce ounces'), ('lb', .45359237, 'lb lbs pound pounds')),
        'Data': (('B', 1, 'byte bytes'), ('KB', 1e3, 'kb'), ('MB', 1e6, 'mb'), ('GB', 1e9, 'gb'), ('TB', 1e12, 'tb'),
                 ('KiB', 2**10, 'kib'), ('MiB', 2**20, 'mib'), ('GiB', 2**30, 'gib'), ('TiB', 2**40, 'tib'),
                 ('b', .125, 'bit bits')),
        'Volume': (('mL', .001, 'ml milliliter milliliters'), ('L', 1, 'l liter liters'),
                   ('tsp', .00492892159375, 'tsp teaspoon teaspoons'),
                   ('tbsp', .01478676478125, 'tbsp tablespoon tablespoons'),
                   ('fl oz', .0295735295625, 'floz'), ('cup', .2365882365, 'cup cups'),
                   ('pt', .473176473, 'pt pint pints'), ('qt', .946352946, 'qt quart quarts'),
                   ('gal', 3.785411784, 'gal gallon gallons')),
        'Time': (('ms', .001, 'ms millisecond milliseconds'), ('s', 1, 's sec secs second seconds'),
                 ('min', 60, 'min mins minute minutes'), ('h', 3600, 'h hr hrs hour hours'),
                 ('d', 86400, 'd day days'), ('wk', 604800, 'wk week weeks')),
        'Speed': (('m/s', 1, 'm/s'), ('km/h', 1 / 3.6, 'km/h kph'), ('mph', .44704, 'mph'),
                  ('kn', 1852 / 3600, 'kn knot knots')),
        'Angle': (('°', math.pi / 180, 'deg ° degree degrees'), ('rad', 1, 'rad radian radians')),
    }
    units = {spelling: (family, scale, shown) for family, rows in families.items()
             for shown, scale, spellings in rows for spelling in spellings.split()}
    units['fl oz'] = units['floz']
    # Bits and bytes differ only in case.
    exact = {'B': units['byte'], 'b': units['bit'], 'Kb': ('Data', 125.0, 'Kb'), 'Mb': ('Data', 125e3, 'Mb'),
             'Gb': ('Data', 125e6, 'Gb')}
    return units, exact


_UNITS, _EXACT_UNITS = _unit_table()
_QUANTITY = re.compile(r'(.*?(?:[\d).]|\S(?=\s)))\s*({})'.format(
    '|'.join(map(re.escape, sorted([*_UNITS, 'b'], key=len, reverse=True)))), re.I)


def _unit(text):
    text = ' '.join(text.split())
    return _EXACT_UNITS.get(text) or _UNITS.get(text.casefold())


def _convert(value, source, target):
    family, scale, name = source
    if family != 'Temperature':
        return value * scale / target[1]
    celsius = {'°C': value, '°F': (value - 32) * 5 / 9, 'K': value - 273.15}[name]
    return {'°C': celsius, '°F': celsius * 9 / 5 + 32, 'K': celsius + 273.15}[target[2]]


def instant_answer(query):
    """Answer arithmetic, a number base or a unit conversion, or return None.

    The result holds the `value` to copy and a `detail` that repeats the question.
    Nothing is executed: the text is tokenized against fixed names and a small set
    of syntax nodes is walked with bounded integers.
    """
    if len(query) > MAX_CALC_CHARS:
        return None
    text = ' '.join(query.translate(_CALC_REPLACEMENTS).split()).strip('= ')
    if not re.search(r'\d|\b(?:pi|e|tau|phi)\b', text, re.I):
        return None
    if '(' not in text:
        text = re.sub(r'(?<=\d),(?=\d{3}(?!\d))', '', text)
    conversion = _CONVERSION.fullmatch(text)
    if conversion:
        asked, wanted = conversion[1].strip(), conversion[2].strip()
        base = _BASES.get(wanted.casefold())
        if base:
            found = _calculate(asked)
            value = _show_base(found[0], base) if found else ''
            return dict(value=value, detail=f'{asked} in {_BASE_NAMES[base]}') if value else None
        target, quantity = _unit(re.sub(r'°\s+', '°', wanted)), _QUANTITY.fullmatch(re.sub(r'°\s+', '°', asked))
        if not target or not quantity or re.fullmatch(r'0x[0-9a-f]+', asked, re.I):
            return None
        source, found = _unit(quantity[2]), _calculate(quantity[1])
        if not source or not found or source[0] != target[0]:
            return None
        try:
            converted = _bounded(_convert(float(found[0]), source, target))
        except ArithmeticError:
            return None
        shown = _show_number(converted, 2 if source[0] == 'Temperature' else 4)
        gap = '' if target[2] == '°' else ' '
        return dict(value=f'{shown}{gap}{target[2]}',
                    detail=f'{quantity[1].strip()} {source[2]} to {target[2]} · {source[0]}')
    found = _calculate(text)
    if not found:
        return None
    value, operation = found
    literal = re.fullmatch(r'[-+]?0([xbo])[0-9a-f]+', text, re.I)
    if literal:
        bases = {'x': (16, 2), 'b': (2, 16), 'o': (8, 16)}[literal[1].lower()]
        return dict(value=str(value), detail=' · '.join(_show_base(value, base) for base in bases))
    return dict(value=_show_number(value), detail=f'{text} =') if operation else None


# ============================================================================
# Recall
# ============================================================================

MIN_RECALL_CHARS = 3  # As in Super+/.
MAX_RECALL_ROWS = 8
RECALL_WAIT = .005
_RECALL_ICONS = {'note': 'document', 'pdf': 'document', 'recording': 'audio', 'article': 'list',
                 'event': 'clock', 'contact': 'person', 'mail': 'document'}


def _locked():
    return (doors.runtime_dir() / 'locked').exists()


class RecallSearch:
    """Search Recall beside the main loop, so a slow disk or a large PDF never delays a key.

    A warm search finishes inside `RECALL_WAIT` and its rows arrive with the apps. A later
    answer is announced through `deliver(query)`. Reading and refreshing use separate
    connections because a refresh can spend seconds on one file.
    """

    def __init__(self, deliver):
        self.deliver = deliver
        self.changed = threading.Condition()
        self.epoch = 0
        self.reader = self.writer = None
        self.forget()
        self.searching = self.refreshing = False

    def forget(self):
        with self.changed:
            self.epoch += 1
            self.wanted = self.late = self.answer = None
            self.hits = []

    def find(self, query):
        """Return the hits for `query`, or nothing yet."""
        with self.changed:
            if self.answer != query:
                self.wanted, self.late = query, None
                if not self.searching:
                    self.searching = True
                    threading.Thread(target=self._search, name='lumen-launcher-recall', daemon=True).start()
                if not self.changed.wait_for(lambda: self.answer == query, RECALL_WAIT):
                    self.late = query
                    return []
            return self.hits

    def _index(self):
        return recall.RecallIndex(runtime_dir=doors.runtime_dir(), personal=True)

    def _search(self):
        while True:
            with self.changed:
                query, self.wanted, epoch = self.wanted, None, self.epoch
                if query is None:
                    self.searching = False
                    return
            try:
                if self.reader is None:
                    self.reader = self._index()
                hits = self.reader.search(query, limit=MAX_RECALL_ROWS, per_kind_limit=3, cached_only=True)
            except (OSError, sqlite3.Error):
                hits = []  # No Recall rows is better than a failed search.
            with self.changed:
                if self.wanted is not None or epoch != self.epoch:
                    continue
                late = self.late == query and hits != (self.hits if self.answer == query else [])
                self.answer, self.hits = query, hits
                self.changed.notify_all()
                refresh = not self.refreshing
                self.refreshing = True
            if late:
                GLib.idle_add(self.deliver, query)
            if refresh:
                threading.Thread(target=self._refresh, name='lumen-launcher-index', daemon=True).start()

    def _refresh(self):
        """Read changed files after a search, then repeat the search.

        Super+/ shares this index and may have read the files first, so repeat it even when
        this pass read nothing. Passes are seconds apart, so this does not loop.
        """
        try:
            if self.writer is None:
                self.writer = self._index()
            done = self.writer.refresh_if_stale()
        except (OSError, sqlite3.Error):
            done = None  # Another index is writing, or the session was locked.
        with self.changed:
            self.refreshing = False
            if done and self.answer is not None and self.wanted is None:
                self.wanted = self.late = self.answer
                if not self.searching:
                    self.searching = True
                    threading.Thread(target=self._search, name='lumen-launcher-recall', daemon=True).start()


class NativeLauncher:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.signature = self.search = self.context = self.stack = None
        self.look = None, None  # the last quick look: what it is of, and what it shows
        self.actions = []
        self.generation = 0
        self.stack_serial = 0
        self.keyboard_depth = {}  # Docked keyboard reservation by output.
        self.room = {}  # How long the Dock at a side of each display really is, once the compositor says.
        self.pending = False
        self.overflow = {}
        self.images = {}
        self.menu_rows = None
        self.targets = {}
        self.recall = RecallSearch(self._recall_ready)
        self.files = FileNameSearch(self._recall_ready)
        self.web = WebSuggestSearch(self._recall_ready)
        self.opening = Opening(self.desktop)

    @property
    def apps(self):
        return self.desktop.launcher

    def keys(self):
        return self.apps._pinned_keys()

    def _folder_keys(self):
        fn = getattr(self.apps, '_folder_keys', None)
        if callable(fn):
            res = fn()
            if isinstance(res, (list, tuple)):
                return list(res)
        return []

    def _pair_keys(self):
        fn = getattr(self.apps, '_pair_keys', None)
        if callable(fn):
            res = fn()
            if isinstance(res, (list, tuple)):
                return list(res)
        return []

    def _folder_snapshot(self, key):
        fn = getattr(self.apps, '_folder_snapshot', None)
        if callable(fn):
            snap = fn(key)
            if snap is not None and hasattr(snap, 'signature'):
                return snap
        path = folder_path_from_key(key)
        return scan_folder_stack(path) if path else None

    def _trash_count(self):
        count = getattr(self.apps, '_trash_count', None)  # Kept up to date by a watch on the folder.
        return count if isinstance(count, int) else trash_item_count()

    def tile(self, key):
        scale = max(self.layers.scales.values(), default=1)
        if key == TRASH:
            identity = (key, scale, self._trash_count() > 0)
            if identity not in self.images:
                if len(self.images) >= 128:
                    self.images.clear()
                self.images[identity] = artwork(self.apps.art(key, 52, scale))
            return dict(key=key, title='Trash', image=self.images[identity],
                        accessibleLabel=trash_accessible_label())
        if is_pair_key(key):
            pair = self.apps.pins.get_pair(pair_id_from_key(key))
            scheme = self.desktop.settings.appearance.effective_scheme()
            pair_sig = (
                pair['name'], pair['layout'], tuple(pair['cuts']),
                tuple((m['app'], m['cell']) for m in pair['members']),
                scheme,
            ) if pair else None
            identity = (key, scale, pair_sig)
            if identity not in self.images:
                if len(self.images) >= 128:
                    self.images.clear()
                self.images[identity] = artwork(self.apps.art(key, 52, scale))
            tile = dict(key=key, title=self.apps.title(key), image=self.images[identity], isPair=True)
            if pair is not None:
                tile['accessibleLabel'] = pair_accessible_label(pair)
            return tile
        if is_folder_key(key):
            snap = self._folder_snapshot(key)
            identity = (key, scale, snap.signature if snap else None)
            if identity not in self.images:
                if len(self.images) >= 128:
                    self.images.clear()
                self.images[identity] = artwork(self.apps.art(key, 52, scale))
            tile = dict(key=key, title=self.apps.title(key), image=self.images[identity], isFolder=True)
            if snap is not None:
                tile['accessibleLabel'] = folder_accessible_label(snap)
            return tile
        identity = key, scale
        if identity not in self.images:
            if len(self.images) >= 128:
                self.images.clear()
            self.images[identity] = artwork(self.apps.art(key, 52, scale))
        return dict(key=key, title=self.apps.title(key), image=self.images[identity])

    def dock(self):
        d = self.desktop
        if not hasattr(d, 'launcher'):
            return
        appearance = d.settings.appearance
        placement = {
            output: (dock_place.position(d, output), *dock_place.visibility(d, output),
                     self.keyboard_depth.get(output, 0))
            for output in self.layers.sizes
        }
        pins = self.keys()
        transient = self.apps._transient_order
        pair_keys = self._pair_keys()
        tp = getattr(self.desktop, 'tile_pairs', None)
        pair_sigs = tuple(
            (
                pk,
                (p := self.apps.pins.get_pair(pair_id_from_key(pk))) and p['name'],
                p and p['layout'],
                p and tuple(p['cuts']),
                p and tuple((m['app'], m['cell']) for m in p['members']),
            )
            for pk in pair_keys
        )
        folder_keys = self._folder_keys()
        folder_sigs = tuple(
            (fk, getattr(self._folder_snapshot(fk), 'signature', None)) for fk in folder_keys
        )
        animate = animations()
        status = {key: self.apps.status(key) for key in [*pins, *transient, *pair_keys, SETTINGS]}
        act = _activities_controller(d)
        act_summaries = {}
        if act is not None:
            for key in [*pins, *transient, SETTINGS]:
                summary = act.dock_summary(key, status[key][0])
                if summary is not None:
                    act_summaries[key] = summary
        act_sig = tuple(
            (key, s['show_badge'], s['badge'], s['percent'], s['accessible'])
            for key, s in sorted(act_summaries.items())
        )
        trash_count = self._trash_count()
        signature = (tuple(self.layers.sizes.items()), tuple(self.layers.scales.items()), tuple(pins),
                     tuple(transient), pair_sigs, folder_sigs, status, act_sig, trash_count,
                     d.preferences.size, tuple(placement.items()), tuple(self.room.items()),
                     appearance.effective_scheme(), appearance.effective_accent(), appearance.state['tinted'], animate)
        if self.signature == signature:
            return
        palette = appearance.effective_palette()
        scale = max(self.layers.scales.values(), default=1)
        for key in (GRID, SETTINGS, TRASH):
            self.images.pop((key, scale), None)
        layouts = {}
        self.overflow.clear()
        trailing = [*transient, *pair_keys, *folder_keys]
        for output, (position, dodge, handle, keyboard) in placement.items():
            compact, apps_only = dock_place.keyboard_layout(d, output, self.layers.sizes[output][1], keyboard)
            ordered = [GRID] if apps_only else [GRID, *pins, *trailing, SETTINGS, TRASH]
            separated = bool(trailing) and not apps_only
            fit = dock_place.fit(self._dock_length(output), d.preferences.size,
                                 0 if apps_only else len(pins) + len(trailing), separated,
                                 fixed_slots=1 if apps_only else 3, place=position, compact=compact)
            self.overflow[output] = fit.overflows
            tiles = []
            for key in ordered:
                count, active = status.get(key, (0, False))
                tile = dict(self.tile(key), count=count, active=active)
                if key in transient and key in self.apps.catalog.apps:
                    tile['pinnable'] = True
                summary = act_summaries.get(key)
                if summary is not None:
                    if summary['show_badge']:
                        tile['activityBadge'] = summary['badge']
                    if summary['progress'] is not None:
                        tile['activityProgress'] = round(float(summary['progress']), 4)
                        tile['activityPercent'] = int(summary['percent'])
                    if summary['accessible']:
                        tile['activityLabel'] = summary['accessible']
                tiles.append(tile)
            layouts[output] = dict(tiles=tiles, pinned=0 if apps_only else len(pins), separated=separated,
                                   barLength=fit.bar_length, position=position, dodge=dodge, handle=handle,
                                   compact=compact, appsOnly=apps_only, keyboard=keyboard)
        self.layers.send('dock', layouts=layouts, size=d.preferences.size, animate=animate,
                         fill=palette['dock_fill'], border=palette['dock_rim'],
                         cardBg=(*palette['card_bg'], 1),
                         ink=(*palette['fg_primary'], 1), accent=(*palette['accent_outline'], 1),
                         dark=palette['scheme'] == 'dark')
        self.signature = signature

    def close_menu(self):
        self.context = None
        self.actions = []

    def close_stack(self):
        if self.stack is not None:
            self.stack = None
            self.layers.send('dockStack', present=False, serial=self.stack_serial)

    def open_stack(self, key, message):
        path = folder_path_from_key(key)
        if not path:
            return
        if self.stack is not None and self.stack.get('path') == path:
            self.close_stack()
            return
        self.close_menu()
        self.search = None
        self.stack_serial += 1
        self.stack = dict(
            path=path,
            output=message.get('output') or next(iter(self.layers.sizes), None),
            offset=message.get('offset', 0),
            bottom=message.get('bottom', 80),
            position=message.get('position', 'bottom'),
            selected=0,
            quickLook=False,
        )
        self._send_stack(present=True)
        read = getattr(self.apps, '_read_folder', None)
        if read:
            read(key)  # How long ago each file changed is as of now.

    def refresh_stack(self, folder_path=None):
        if self.stack is None:
            return
        if folder_path and self.stack.get('path') != folder_path:
            return
        self._send_stack(present=True)

    def _quick_look(self, item, signature):
        """The preview, or just the name while a large photo or a slow drive is read."""
        wanted = item['path'], signature
        if self.look[0] != wanted:
            self.look = wanted, dict(path=item['path'], name=item['name'], kind=item['kind'], subtitle=item['meta'],
                                     lines=[], image_png_b64='', image_width=0, image_height=0)

            def done(payload):
                if self.look[0] == wanted:
                    self.look = wanted, payload
                    if self.stack is not None and self.stack.get('quickLook'):
                        self._send_stack()

            threading.Thread(target=lambda: GLib.idle_add(done, build_quick_look_payload(item['path'])),
                             name='dock-preview', daemon=True).start()
        return self.look[1]

    def _send_stack(self, present=True):
        if self.stack is None:
            self.layers.send('dockStack', present=False, serial=self.stack_serial)
            return
        st = self.stack
        path = st['path']
        snap = self._folder_snapshot(folder_key(path)) or scan_folder_stack(path)
        items = [
            dict(path=e.path, name=e.name, kind=e.kind, meta=e.meta, accessible=e.accessible, isDir=e.is_dir)
            for e in snap.entries
        ]
        sel = max(0, min(int(st.get('selected', 0)), len(items) - 1)) if items else -1
        st['selected'] = sel
        ql_payload = None
        if st.get('quickLook') and 0 <= sel < len(items):
            ql_payload = self._quick_look(items[sel], snap.signature)
        else:
            st['quickLook'] = False
        palette = self.desktop.settings.appearance.effective_palette()
        reduced = os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', 'true', '1') or not animations()
        payload = dict(
            present=present,
            serial=self.stack_serial,
            output=st.get('output'),
            offset=st.get('offset', 0),
            bottom=st.get('bottom', 80),
            position=st.get('position', 'bottom'),
            path=snap.path,
            title=snap.title,
            sortMode=snap.sort_mode,
            totalCount=snap.total_count,
            exists=snap.exists,
            reading=snap.unread,
            accessibleLabel=folder_accessible_label(snap),
            items=items,
            selectedIndex=sel,
            width=POPOVER_WIDTH,
            reducedMotion=reduced,
            dark=palette['scheme'] == 'dark',
            bg=(*palette['menu_bg'], 1),
            cardBg=(*palette['card_bg'], 1),
            border=(*palette['menu_border'], 1),
            ink=(*palette['menu_fg'], 1),
            muted=(*palette['fg_secondary'], 1),
            accent=(*palette['accent_outline'], 1),
            accentFg=(*palette['accent_fg'], 1),
        )
        if ql_payload is not None:
            payload['quickLook'] = ql_payload
        self.layers.send('dockStack', **payload)

    def toggle(self, output=None):
        self.close_menu()
        self.close_stack()
        if self.search is not None:
            self.layers.send('launcherHide')
            self.search = None
            return
        self.search = dict(output=output or next(iter(self.layers.sizes), None),
                           query='', group=0, start=0, count=FIRST_ROWS, sequence=0)
        self.recall.forget()
        self.files.forget()
        self.web.forget()
        self.results(show=True)

    def refresh(self):
        self.signature = None
        self.images.clear()
        if self.search is not None:
            self.results()

    def results(self, show=False):
        self.pending = False
        state = self.search
        if state is None or self.desktop.layers is not self.layers:
            return
        groups = ['All Apps', *sorted(self.apps.catalog.groups)]
        state['group'] %= len(groups)
        group = groups[state['group']] if state['group'] else None
        keys = self.apps.catalog.search(state['query'], group)
        state['keys'] = keys
        self.layers.send('launcherResults', **state, groups=groups, rows=self.rows(state), pins=self.keys(),
                         fixed=SETTINGS, extras=self.extras(state['query'].strip()), show=show)

    def rows(self, state):
        """The apps around the part of the list in sight. LumenShell asks for others as it scrolls."""
        return [self.tile(key) for key in state['keys'][state['start']:state['start']+state['count']]]

    # Rows beside the apps

    def _personal(self):
        """Preview never reads the user's own content.

        `Desktop` keeps the session kind in its services, so ask the one that owns local data.
        """
        own = getattr(self.desktop, 'personal', None)
        if not isinstance(own, bool):
            own = getattr(getattr(self.desktop, 'mcp', None), 'personal', None)
        return own is True

    def extras(self, query):
        """Return the direct answer, then Recall, then Ask Assistant. Remember what each opens."""
        self.targets = {}
        if not query:
            return []
        rows = []

        def add(kind, key, title, detail, icon, hint, action, **more):
            self.targets[key] = action
            rows.append(dict(kind=kind, key=key, title=title, detail=detail, icon=icon, hint=hint, **more))

        answer = instant_answer(query)
        if answer:
            value = answer['value']
            add('calc', 'extra:calc', value, answer['detail'], 'copy', 'Enter  Copy',
                lambda: self._copy(value), value=value)
        if _locked():
            return rows
        if len(query) > 1 and 'define'.startswith(query.casefold()):
            # The word would otherwise wait while the index is read.
            threading.Thread(target=reference_mcp.warm_offline_dictionary, name='lumen-dictionary', daemon=True).start()
        asked = re.fullmatch(r'define\s+(.+)', query, re.I)
        word = reference_mcp.lexical_term(asked[1]) if asked else ''
        found = reference_mcp.lookup_offline_dictionary(word, max_definitions=1) if word else None
        if found and found['found'] and found['summary_one_line']:
            head = found['headword']
            add('define', f'extra:define:{head}', f"{head} — {found['summary_one_line']}",
                f"{found['entries'][0]['database']} · Open in Dictionary", 'document', 'Enter  Open',
                lambda: self.opening.word(head))
        notices = getattr(self.desktop, 'notifications', None)
        private = bool(notices and notices.hidden('search'))
        universal = getattr(getattr(self.desktop, 'preferences', None), '_is_preferences', False) is True
        if universal:
            for item in search_settings(query, limit=3):
                add('setting', f"extra:setting:{item['key']}", item['title'],
                    'System Settings', 'sliders', 'Enter  Open',
                    lambda p=item['page'], k=item['key']: self.desktop.settings.show(p, focus_key=k))
            if self._personal() and not private and len(''.join(query.split())) >= 2:
                for fhit in self.files.find(query):
                    fkey = 'extra:file:' + hashlib.sha256(fhit['path'].encode('utf-8', 'replace')).hexdigest()[:16]
                    add('file', fkey, fhit['name'], fhit['parent'],
                        'folder' if fhit['is_dir'] else 'document', 'Enter  Open',
                        lambda fp=fhit['path'], isd=fhit['is_dir']: (
                            open_folder_in_files(self.desktop, fp) if isd else open_item_default(self.desktop, fp)))
        if (self._personal() and not private and not answer and len(''.join(query.split())) >= MIN_RECALL_CHARS
                and any(c.isalnum() for c in query)):
            for hit in self.recall.find(query):
                identity = '\0'.join(str(hit[key]) for key in ('kind', 'path', 'item_id', 'title', 'page'))
                key = 'extra:recall:' + hashlib.sha256(identity.encode('utf-8', 'replace')).hexdigest()[:16]
                detail = f"{hit['subtitle']} — {hit['snippet']}" if hit['snippet'] else hit['subtitle']
                if hit.get('category'):
                    hint = hit.get('suggestion') or hit['category']
                    detail = f"{hit['subtitle']} · {hint} — {hit['snippet']}"
                add('recall', key, hit['title'], detail, _RECALL_ICONS[hit['kind']], 'Enter  Open',
                    lambda hit=hit: self.opening.hit(hit))
        if universal and self._personal() and not private and getattr(self.desktop.preferences, 'web_suggestions', False):
            for sug in self.web.find(query):
                skey = 'extra:web:' + hashlib.sha256(sug.encode('utf-8', 'replace')).hexdigest()[:16]
                add('web', skey, sug, 'Web suggestion', 'globe', 'Tab  Fill',
                    lambda s=sug: self._open_web_search(s), fillQuery=sug)
        if universal and not answer:
            for srow in search_in_apps_rows(query, self.apps.catalog.apps, browser=_browser() is not None):
                add('search_app', f"extra:search_app:{srow['id']}", srow['title'], srow['detail'],
                    srow['icon'], 'Enter  Open',
                    lambda rid=srow['id'], q=query: self._search_in_app(rid, q))
        shown = query if len(query) <= 80 else query[:79].rstrip() + '…'
        add('assistant', 'extra:assistant', f'Ask Assistant: “{shown}”', '', 'star', 'Shift+Enter',
            lambda: self._ask(query))
        return rows

    def _open_web_search(self, query):
        try:
            Gio.AppInfo.launch_default_for_uri(f'https://duckduckgo.com/?q={quote(query, safe="")}', None)
        except GLib.Error:
            self.desktop.settings.error('Could not open your web browser. Open it from Applications and try again.')

    def _search_in_app(self, target_id, query):
        if target_id == 'web':
            self._open_web_search(query)
        elif target_id == 'dictionary':
            self.opening.word(query)

    def _recall_ready(self, query):
        if self.search is not None and self.search['query'].strip() == query:
            self.results()
        return False

    def _copy(self, text):
        """LumenShell already set the GNUstep pasteboard. Also publish to other Wayland clients."""
        def publish():
            from capture import copy_text_to_clipboard
            copy_text_to_clipboard(text)

        threading.Thread(target=publish, name='lumen-launcher-copy', daemon=True).start()

    def _ask(self, query):
        """Leave the query in Assistant as a draft. Only the person can send it."""
        if doors.there(self.desktop, 'assistant'):
            doors.soon(self.desktop, 'assistant', lambda assistant: assistant.show(prompt=query, auto_send=False))
            return

        def deliver():
            from notification_ui import assistant_socket, stage_prompt
            try:
                stage_prompt(assistant_socket(doors.runtime_dir()), query)
            except OSError:
                GLib.idle_add(lambda: (self.desktop.settings.error('Could not open Assistant. Try again.'), False)[1])

        threading.Thread(target=deliver, name='lumen-launcher-ask', daemon=True).start()

    def change(self, key, target=None):
        if self.apps.change(key, target) is False:
            # The dock already shows the drop. Send what is still true.
            self.signature = None
            self.dock()
        elif self.search:
            self.results()

    def menu(self, key, message, context=True):
        output = message['output']
        self.search = None
        self.close_stack()
        self.context = dict(key=key, output=output, context=context,
                            offset=message.get('offset', 0), bottom=message.get('bottom', 80),
                            position=message.get('position', 'bottom'))
        self.refresh_menu(show=True)

    def refresh_menu(self, show=False):
        if not self.context:
            return
        ctx = self.context
        if ctx['key'] == GRID:
            overview = self.desktop.switcher.overview
            items = [('apps', 'All Apps', lambda: self.toggle(ctx['output'])),
                     ('desktop', 'Restore Windows' if overview.showing_desktop else 'Show Desktop',
                      lambda: overview.send_cmd({'cmd': 'desktop'}))]
        else:
            items = self.apps.menu_items(ctx['key'], ctx['context'], anchor=ctx)
        if not items:
            self.close_menu()
            self.layers.send('launcherHide')
            return
        rows = [dict(key=identity, title=label) for identity, label, _ in items]
        if not show and rows == self.menu_rows:
            return
        self.menu_rows = rows
        self.generation += 1
        self.actions = [action for _, _, action in items]
        self.layers.send('launcherMenu', generation=self.generation, show=show, rows=rows, **ctx)

    def dispatch(self, message):
        key, kind = message.get('key'), message['kind']
        if kind == 'reorder':
            target = message['target']
            if key in self.keys() and target in self.keys() and key != target:
                self.change(key, target)
        elif kind == 'launcherDockKeyboard':
            output, depth = message.get('output'), message.get('depth')
            if output in self.layers.sizes and type(depth) is int and 0 <= depth <= 2048:
                if self.keyboard_depth.get(output, 0) != depth:
                    if depth:
                        self.keyboard_depth[output] = depth
                    else:
                        self.keyboard_depth.pop(output, None)
                    self.dock()
        elif kind == 'launcherDockRoom':
            if self.room.get(message['output']) != message['length']:
                self.room[message['output']] = message['length']
                self.dock()
        elif kind == 'launcherPinAt':
            target = message.get('target')
            pins = self.keys()
            if key in self.apps.catalog.apps and key != SETTINGS and key not in pins:
                self.change(key, target if target in pins else None)
        elif kind == 'activate':
            if key == GRID:
                self.toggle(message['output'])
            elif key == TRASH:
                self.close_stack()
                open_trash_in_files(self.desktop)
            elif is_pair_key(key):
                self.close_stack()
                tp = getattr(self.desktop, 'tile_pairs', None)
                if tp is not None:
                    tp.activate_pair(pair_id_from_key(key), output_name=message.get('output'))
            elif is_folder_key(key):
                self.open_stack(key, message)
            elif self.apps.status(key)[0] > 1:
                self.menu(key, message, False)
            else:
                self.close_stack()
                self.apps.activate_app(key)
        elif kind == 'launcherTileDrag':
            self._dispatch_tile_drag(message)
        elif kind == 'launcherTileOpen':
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None and key in self.apps.catalog.apps:
                self.search = None
                tp.open_app_tiled(
                    key,
                    int(message.get('layout', 0)),
                    int(message.get('cell', 0)),
                    output_name=message.get('output'),
                )
        elif kind == 'launcherPairRename':
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None and message.get('action') == 'save':
                tp.rename_pair(message.get('pairId'), message.get('name', ''))
        elif kind == 'launcherContext':
            self.menu(key, message)
        elif kind == 'launcherAction' and message['generation'] == self.generation:
            i = message['index']
            if 0 <= i < len(self.actions):
                action = self.actions[i]
                self.close_menu()
                action()
        elif kind == 'launcherStack':
            self._dispatch_stack(message)
        elif kind == 'launcherDrop':
            target_path = folder_path_from_key(message.get('target', ''))
            paths = message.get('paths') or []
            if target_path and isinstance(paths, list):
                self.apps.drop_on_folder(target_path, paths, move=bool(message.get('move')))
        elif kind == 'launcherTrashFiles':
            paths = message.get('paths') or []
            if isinstance(paths, list) and paths and hasattr(self.apps, 'trash_files'):
                self.apps.trash_files(paths)
        elif kind == 'launcherUnpinItem':
            self._unpin_any(key)
        elif kind == 'launcherPinFolder':
            for path in (message.get('paths') or ()):
                if isinstance(path, str) and os.path.isdir(path):
                    self.apps.pin_folder(path)
        elif kind == 'launcherClosed':
            self.close_menu()
            self.search = None
        elif self.search is not None:
            if kind in ('launcherExtra', 'launcherAsk'):
                query = str(message.get('query') or '')[:256].strip()
                action = self.targets.get(key) if kind == 'launcherExtra' else query and (lambda: self._ask(query))
                self.search = None
                # A result is already on screen when the session locks. Copying it reads nothing.
                if action and (key == 'extra:calc' or not _locked()):
                    action()
            elif kind == 'launcherQuery':
                self.search.update(query=message['query'][:256], group=message['group'],
                                   start=0, count=FIRST_ROWS, sequence=message['sequence'])
                if not self.pending:
                    self.pending = True
                    GLib.idle_add(self.results)
            elif kind == 'launcherRows':
                state = self.search
                if message['sequence'] == state['sequence'] and not self.pending:
                    state.update(start=max(0, message['start']), count=max(0, min(message['count'], MAX_ROWS)))
                    self.layers.send('launcherRows', sequence=state['sequence'], start=state['start'],
                                     rows=self.rows(state))
            elif key in self.apps.catalog.apps:
                if kind == 'launcherOpen':
                    if self.apps.status(key)[0] > 1:
                        self.menu(key, self.search, False)
                    else:
                        self.search = None
                        self.apps.activate_app(key)
                elif kind == 'launcherPin' and key != SETTINGS:
                    self.change(key)
                elif kind == 'launcherMove' and key in self.keys():
                    pins = self.keys()
                    index = pins.index(key) + message['direction']
                    if 0 <= index < len(pins):
                        self.change(key, pins[index])

    def _unpin_any(self, key):
        if not key or key in (GRID, SETTINGS, TRASH):
            return False
        if is_folder_key(key):
            path = folder_path_from_key(key)
            return bool(path and self.apps.unpin_folder(path))
        if is_pair_key(key):
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None:
                tp.unpin_pair(pair_id_from_key(key))
                return True
            return False
        if key in self.keys():
            self.change(key)
            return True
        return False

    def _dock_length(self, output):
        place, size = dock_place.position(self.desktop, output), self.layers.sizes[output]
        length = dock_place.length(size, place)
        return length if place == 'bottom' else min(length, self.room.get(output, length))

    def _bottom_offset(self, output):
        # A docked keyboard includes the navigation handle in its depth.
        if depth := self.keyboard_depth.get(output):
            return depth
        if getattr(getattr(self.layers, 'tablet', None), 'output', '') == output:
            return dock_place.CHEVRON - dock_place.MARGIN
        return 0

    def dock_drop_zone(self, out, x, y):
        """'trash' or 'pin' for a point over the Dock of a display, else None."""
        if out not in self.layers.sizes:
            return None
        size = int(getattr(self.desktop.preferences, 'size', 40))
        place, length = dock_place.position(self.desktop, out), self._dock_length(out)
        keyboard = self.keyboard_depth.get(out, 0)
        compact, apps_only = dock_place.keyboard_layout(self.desktop, out, self.layers.sizes[out][1], keyboard)
        if apps_only:
            return None
        pins = self.keys()
        trailing = [*self.apps._transient_order, *self._pair_keys(), *self._folder_keys()]
        fit = dock_place.fit(length, size, len(pins) + len(trailing), bool(trailing),
                             fixed_slots=3, place=place, compact=compact)
        pitch = fit.pitch
        if place == 'bottom':
            bar_length = fit.bar_length
            trash = bar_length - dock_place.INSET - pitch
        else:
            bar_length = length
            if fit.overflows:
                trash = bar_length - dock_place.INSET - 2 * pitch
            else:
                before_trash = len(pins) + len(trailing) + 1
                trash = dock_place.INSET + before_trash * pitch + (dock_place.DIVIDER if trailing else 0)
        depth = dock_place.SLOT_MIN + 2 * dock_place.INSET if compact else dock_place.depth(size)
        left, top, width, height = dock_place.frame(self.layers.sizes[out], place, depth, bar_length, self._bottom_offset(out))
        if place == 'bottom':
            if top - 12 <= y <= self.layers.sizes[out][1] - keyboard and left - 8 <= x <= left + width + 8:
                return 'trash' if x >= left + trash else 'pin'
        elif left - 12 <= x <= left + width + 12 and top <= y <= top + height:
            return 'trash' if trash <= y - top < trash + pitch else 'pin'
        return None

    def _dispatch_tile_drag(self, message):
        tp = getattr(self.desktop, 'tile_pairs', None)
        phase = message.get('phase')
        if phase == 'drop':
            widgets_svc = getattr(self.desktop, 'widgets', None)
        else:
            widgets_svc = doors.running(self.desktop, 'widgets')
            if widgets_svc is None and phase == 'move' and doors.there(self.desktop, 'widgets'):
                doors.soon(self.desktop, 'widgets')   # it shows where the app will land
        if phase == 'cancel':
            self.layers.send('dockDropHighlight', target='')
            if tp is not None:
                tp.cancel_drag()
            if widgets_svc is not None and hasattr(widgets_svc, 'cancel_external_app_drag'):
                widgets_svc.cancel_external_app_drag()
            return
        out = message.get('output') or next(iter(self.layers.sizes), None)
        ow, oh = self.layers.sizes.get(out, (1280, 800))
        source = message.get('source', 'dock')
        dock_rect = None
        if source == 'dock':
            place = dock_place.position(self.desktop, out)
            across, along = float(message.get('dockHeight', 0)), float(message.get('dockWidth', 0))
            if place != 'bottom':
                across, along = along, across
            dock_rect = dock_place.frame((ow, oh), place, across, along, self._bottom_offset(out))
            x = dock_rect[0] + float(message.get('dockX', 0))
            y = dock_rect[1] + dock_rect[3] - float(message.get('dockY', 0))  # AppKit counts from the bottom.
        else:
            x = float(message.get('x', -1))
            y = float(message.get('y', -1))
        key = message.get('key')
        zone = self.dock_drop_zone(out, x, y)

        # Priority 1: Trash target on the Dock.
        if zone == 'trash':
            if tp is not None:
                tp.cancel_drag()
            if widgets_svc is not None and hasattr(widgets_svc, 'cancel_external_app_drag'):
                widgets_svc.cancel_external_app_drag()
            if phase == 'move':
                self.layers.send('dockDropHighlight', target='trash', output=out)
            elif phase == 'drop':
                self.layers.send('dockDropHighlight', target='')
                if source == 'dock':
                    self._unpin_any(key)
                else:
                    self.search = None
            return

        # Priority 2: Pin target on the Dock (from All Apps).
        if zone == 'pin' and source == 'launcher':
            if tp is not None:
                tp.cancel_drag()
            if widgets_svc is not None and hasattr(widgets_svc, 'cancel_external_app_drag'):
                widgets_svc.cancel_external_app_drag()
            if phase == 'move':
                self.layers.send('dockDropHighlight', target='pin', output=out)
            elif phase == 'drop':
                self.layers.send('dockDropHighlight', target='')
                self.search = None
                if key and key in self.apps.catalog.apps and key not in self.keys() and key != SETTINGS:
                    self.change(key)
            return

        self.layers.send('dockDropHighlight', target='')

        # The rest of a Dock at a side is no place to drop an app. The desktop under it is not in sight.
        if zone == 'pin' and dock_place.position(self.desktop, out) != 'bottom':
            if tp is not None:
                tp.cancel_drag()
            if widgets_svc is not None and hasattr(widgets_svc, 'cancel_external_app_drag'):
                widgets_svc.cancel_external_app_drag()
            return

        # Priority 3: Edge / corner / vacant tile snap target.
        if tp is not None:
            from tile_pairs import resolve_snap_target
            try:
                work_area = tp._output_and_work_area(out)[1]
                live = list(self.desktop.switcher.windows) if hasattr(self.desktop, 'switcher') else []
                ws = int(getattr(getattr(self.desktop, 'workspaces', None), 'active', 0) or 0)
                snap = resolve_snap_target(
                    x, y, (ow, oh), work_area, live,
                    active_workspace=ws, output_name=out or '', dock_rect=dock_rect,
                )
            except Exception:
                snap = None
            if snap is not None:
                if widgets_svc is not None and hasattr(widgets_svc, 'cancel_external_app_drag'):
                    widgets_svc.cancel_external_app_drag()
                if phase == 'move':
                    if tp._drag is None and key and key in self.apps.catalog.apps:
                        tp.start_drag(key, output_name=out, source=source, dock_rect=dock_rect)
                    tp.update_drag(x, y, output_name=out, dock_rect=dock_rect)
                elif phase == 'drop':
                    if source == 'launcher':
                        self.search = None
                    tp.commit_drag(x, y)
                return
            if phase == 'move' and tp._drag is not None:
                tp.cancel_drag()

        # Priority 4: Interior desktop space -> place as desktop app launcher / group.
        if widgets_svc is not None and key and key in self.apps.catalog.apps and key != SETTINGS:
            if phase == 'move' and hasattr(widgets_svc, 'preview_external_app_drag'):
                widgets_svc.preview_external_app_drag(key, out or '', int(round(x)), int(round(y)))
            elif phase == 'drop' and hasattr(widgets_svc, 'place_app_from_drag'):
                if source == 'launcher':
                    self.search = None
                widgets_svc.place_app_from_drag(key, out or '', int(round(x)), int(round(y)))
            return
        if phase == 'drop' and tp is not None and tp._drag is not None:
            if source == 'launcher':
                self.search = None
            tp.commit_drag(x, y)

    def _dispatch_stack(self, message):
        action = message.get('action')
        if action == 'close':
            self.stack = None
            return
        if self.stack is None:
            return
        if message.get('serial') is not None and int(message['serial']) != self.stack_serial:
            return
        path = self.stack['path']
        if action == 'sort':
            mode = message.get('mode', 'recent')
            self.apps.set_folder_sort(path, mode)
            self._send_stack(present=True)
        elif action == 'select':
            self.stack['selected'] = int(message.get('index', 0))
            if self.stack.get('quickLook'):
                self._send_stack(present=True)
        elif action == 'quickLook':
            if 'open' in message:
                self.stack['quickLook'] = bool(message['open'])
            else:
                self.stack['quickLook'] = not bool(self.stack.get('quickLook'))
            if 'index' in message:
                self.stack['selected'] = int(message['index'])
            self._send_stack(present=True)
        elif action == 'openItem':
            item_path = message.get('path')
            self.close_stack()
            if item_path:
                open_item_default(self.desktop, item_path)
        elif action == 'openInFiles':
            self.close_stack()
            open_folder_in_files(self.desktop, path)
