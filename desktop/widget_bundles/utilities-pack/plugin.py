# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Utilities Pack widget (Calc / Dict / Translate)."""
from __future__ import annotations

import ast
import math
import operator
import re
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('utilities.dashboard_pack',)
ACTION_PREFIXES: tuple[str, ...] = ('utilpack.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'utilities.dashboard_pack': 'Runs offline arithmetic, dictionary lookups, and phrase translations using bundled data.',
}
WAKES: dict[str, str] = {
    'utilities.dashboard_pack': 'Event-driven only; never wakes in the background.',
}

_MAX_EXPR_LEN = 64
_MAX_AST_NODES = 64
_MAX_AST_DEPTH = 16
_MAX_RESULT_ABS = 1e15
_MAX_HISTORY = 6

_ALLOWED_BINOPS: dict[type[ast.operator], Any] = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.Div: operator.truediv,
    ast.Mod: operator.mod,
}
_ALLOWED_UNARYOPS: dict[type[ast.unaryop], Any] = {
    ast.UAdd: operator.pos,
    ast.USub: operator.neg,
}
_VALID_KEYS = frozenset({
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
    '.', '+', '-', '*', '/', '%', '(', ')', 'C', 'AC', 'BS', '=', 'NEG',
})
_OPERATORS = frozenset({'+', '-', '*', '/', '%'})
_UNICODE_OP_MAP = str.maketrans({'×': '*', '÷': '/', '−': '-', '–': '-'})
_SPACE_RE = re.compile(r'\s+')
_STRIP_PUNCT_RE = re.compile(r'^[\s\.,!?;:\"\'()]+|[\s\.,!?;:\"\'()]+$')

LANGUAGES: tuple[dict[str, str], ...] = (
    {'code': 'ES', 'name': 'Spanish'},
    {'code': 'FR', 'name': 'French'},
    {'code': 'DE', 'name': 'German'},
    {'code': 'JA', 'name': 'Japanese'},
)
_LANG_CODES: tuple[str, ...] = tuple(item['code'] for item in LANGUAGES)
_LANG_NAME_BY_CODE: dict[str, str] = {item['code']: item['name'] for item in LANGUAGES}

DICTIONARY_ENTRIES: tuple[dict[str, str], ...] = (
    {
        'word': 'serendipity',
        'phonetic': '/ˌsɛr.ənˈdɪp.ɪ.ti/',
        'pos': 'noun',
        'definition': 'Finding something valuable or pleasant when you are not looking for it.',
        'example': '“Stumbling on that quiet bookshop was pure serendipity.”',
    },
    {
        'word': 'lucid',
        'phonetic': '/ˈluː.sɪd/',
        'pos': 'adjective',
        'definition': 'Expressed clearly and easy to understand.',
        'example': '“Her lucid summary made the design trade-offs obvious.”',
    },
    {
        'word': 'entropy',
        'phonetic': '/ˈɛn.trə.pi/',
        'pos': 'noun',
        'definition': 'A measure of disorder, uncertainty, or gradual decline into randomness.',
        'example': '“Without occasional cleanup, entropy creeps into every folder.”',
    },
    {
        'word': 'concise',
        'phonetic': '/kənˈsaɪs/',
        'pos': 'adjective',
        'definition': 'Giving a lot of information clearly and in a few words.',
        'example': '“A concise changelog saves readers minutes on every release.”',
    },
    {
        'word': 'ephemeral',
        'phonetic': '/ɪˈfɛm.ər.əl/',
        'pos': 'adjective',
        'definition': 'Lasting for a very short time.',
        'example': '“Temporary preview caches are ephemeral by design.”',
    },
    {
        'word': 'pragmatic',
        'phonetic': '/præɡˈmæt.ɪk/',
        'pos': 'adjective',
        'definition': 'Guided by practical results rather than abstract theory.',
        'example': '“They chose a pragmatic fix that shipped before Friday.”',
    },
    {
        'word': 'resilient',
        'phonetic': '/rɪˈzɪl.jənt/',
        'pos': 'adjective',
        'definition': 'Able to recover quickly from difficulties or unexpected faults.',
        'example': '“A resilient offline cache keeps reading smooth on trains.”',
    },
    {
        'word': 'algorithm',
        'phonetic': '/ˈæl.ɡə.rɪð.əm/',
        'pos': 'noun',
        'definition': 'A finite sequence of well-defined rules used to solve a problem.',
        'example': '“The layout algorithm fits every card without overlap.”',
    },
    {
        'word': 'heuristic',
        'phonetic': '/hjʊəˈrɪs.tɪk/',
        'pos': 'noun',
        'definition': 'A practical rule of thumb that yields a good enough answer quickly.',
        'example': '“Use a simple heuristic first, then measure before tuning.”',
    },
    {
        'word': 'cadence',
        'phonetic': '/ˈkeɪ.dəns/',
        'pos': 'noun',
        'definition': 'A steady, rhythmic flow or regular sequence of events.',
        'example': '“The team settled into a calm two-week release cadence.”',
    },
    {
        'word': 'synthesis',
        'phonetic': '/ˈsɪn.θə.sɪs/',
        'pos': 'noun',
        'definition': 'Combining separate elements into a coherent whole.',
        'example': '“The final memo is a sharp synthesis of three field reports.”',
    },
    {
        'word': 'ambient',
        'phonetic': '/ˈæm.bi.ənt/',
        'pos': 'adjective',
        'definition': 'Relating to the immediate surrounding environment without demanding focus.',
        'example': '“Desktop widgets stay ambient until you need them.”',
    },
    {
        'word': 'cogent',
        'phonetic': '/ˈkoʊ.dʒənt/',
        'pos': 'adjective',
        'definition': 'Clear, logical, and convincing.',
        'example': '“He offered a cogent reason to delay the migration.”',
    },
    {
        'word': 'latency',
        'phonetic': '/ˈleɪ.tən.si/',
        'pos': 'noun',
        'definition': 'The delay between initiating an action and observing its effect.',
        'example': '“Local parsing keeps input latency imperceptible.”',
    },
    {
        'word': 'parity',
        'phonetic': '/ˈpær.ɪ.ti/',
        'pos': 'noun',
        'definition': 'The state of being equal or equivalent in function or status.',
        'example': '“Both light and dark themes maintain full contrast parity.”',
    },
    {
        'word': 'catalyst',
        'phonetic': '/ˈkæt.əl.ɪst/',
        'pos': 'noun',
        'definition': 'A person or event that accelerates change or action.',
        'example': '“The prototype served as a catalyst for the whole roadmap.”',
    },
    {
        'word': 'zenith',
        'phonetic': '/ˈziː.nɪθ/',
        'pos': 'noun',
        'definition': 'The highest point reached by a celestial body or achievement.',
        'example': '“At noon the sun stood nearly at its zenith.”',
    },
    {
        'word': 'terse',
        'phonetic': '/tɜːrs/',
        'pos': 'adjective',
        'definition': 'Sparing in the use of words, sometimes abruptly so.',
        'example': '“The error note was terse but pointed straight to the line.”',
    },
    {
        'word': 'cipher',
        'phonetic': '/ˈsaɪ.fər/',
        'pos': 'noun',
        'definition': 'A coded message or the method used to disguise plain text.',
        'example': '“Each packet was sealed with a modern symmetric cipher.”',
    },
    {
        'word': 'solstice',
        'phonetic': '/ˈsɒl.stɪs/',
        'pos': 'noun',
        'definition': 'Either of the two days when the sun reaches its highest or lowest arc.',
        'example': '“We celebrate the winter solstice with warm tea and lanterns.”',
    },
    {
        'word': 'mosaic',
        'phonetic': '/moʊˈzeɪ.ɪk/',
        'pos': 'noun',
        'definition': 'A pattern formed by fitting together many small distinct pieces.',
        'example': '“The home screen feels like a calm mosaic of small tools.”',
    },
    {
        'word': 'kinetic',
        'phonetic': '/kɪˈnɛt.ɪk/',
        'pos': 'adjective',
        'definition': 'Relating to or resulting from physical motion.',
        'example': '“The spring dial gives the timer a crisp kinetic feel.”',
    },
    {
        'word': 'archive',
        'phonetic': '/ˈɑːr.kaɪv/',
        'pos': 'noun',
        'definition': 'A structured collection of records preserved for later reference.',
        'example': '“Old quarterly notes move quietly into the local archive.”',
    },
    {
        'word': 'widget',
        'phonetic': '/ˈwɪdʒ.ɪt/',
        'pos': 'noun',
        'definition': 'A compact interactive control or card presenting focused information.',
        'example': '“Pin a calculator widget beside the clock for quick math.”',
    },
)
_DICT_BY_WORD: dict[str, dict[str, str]] = {e['word']: e for e in DICTIONARY_ENTRIES}

PHRASEBOOK: tuple[dict[str, Any], ...] = (
    {
        'en': 'Thank you',
        'key': 'thank you',
        'ES': 'Gracias',
        'FR': 'Merci',
        'DE': 'Danke',
        'JA': 'Arigatō',
        'JA_script': 'ありがとう',
    },
    {
        'en': 'Hello',
        'key': 'hello',
        'ES': 'Hola',
        'FR': 'Bonjour',
        'DE': 'Hallo',
        'JA': 'Konnichiwa',
        'JA_script': 'こんにちは',
    },
    {
        'en': 'Good morning',
        'key': 'good morning',
        'ES': 'Buenos días',
        'FR': 'Bonjour',
        'DE': 'Guten Morgen',
        'JA': 'Ohayō gozaimasu',
        'JA_script': 'おはようございます',
    },
    {
        'en': 'Good evening',
        'key': 'good evening',
        'ES': 'Buenas noches',
        'FR': 'Bonsoir',
        'DE': 'Guten Abend',
        'JA': 'Konbanwa',
        'JA_script': 'こんばんは',
    },
    {
        'en': 'Good night',
        'key': 'good night',
        'ES': 'Buenas noches',
        'FR': 'Bonne nuit',
        'DE': 'Gute Nacht',
        'JA': 'Oyasuminasai',
        'JA_script': 'おやすみなさい',
    },
    {
        'en': 'Please',
        'key': 'please',
        'ES': 'Por favor',
        'FR': 'S’il vous plaît',
        'DE': 'Bitte',
        'JA': 'Onegai shimasu',
        'JA_script': 'お願いします',
    },
    {
        'en': 'You are welcome',
        'key': 'you are welcome',
        'ES': 'De nada',
        'FR': 'De rien',
        'DE': 'Gern geschehen',
        'JA': 'Dō itashimashite',
        'JA_script': 'どういたしまして',
    },
    {
        'en': 'Excuse me',
        'key': 'excuse me',
        'ES': 'Disculpe',
        'FR': 'Excusez-moi',
        'DE': 'Entschuldigung',
        'JA': 'Sumimasen',
        'JA_script': 'すみません',
    },
    {
        'en': 'Sorry',
        'key': 'sorry',
        'ES': 'Lo siento',
        'FR': 'Désolé',
        'DE': 'Es tut mir leid',
        'JA': 'Gomen nasai',
        'JA_script': 'ごめんなさい',
    },
    {
        'en': 'Yes',
        'key': 'yes',
        'ES': 'Sí',
        'FR': 'Oui',
        'DE': 'Ja',
        'JA': 'Hai',
        'JA_script': 'はい',
    },
    {
        'en': 'No',
        'key': 'no',
        'ES': 'No',
        'FR': 'Non',
        'DE': 'Nein',
        'JA': 'Iie',
        'JA_script': 'いいえ',
    },
    {
        'en': 'How are you',
        'key': 'how are you',
        'ES': '¿Cómo estás?',
        'FR': 'Comment allez-vous ?',
        'DE': 'Wie geht es dir?',
        'JA': 'Ogenki desu ka',
        'JA_script': 'お元気ですか',
    },
    {
        'en': 'Where is the station',
        'key': 'where is the station',
        'ES': '¿Dónde está la estación?',
        'FR': 'Où est la gare ?',
        'DE': 'Wo ist der Bahnhof?',
        'JA': 'Eki wa doko desu ka',
        'JA_script': '駅はどこですか',
    },
    {
        'en': 'See you tomorrow',
        'key': 'see you tomorrow',
        'ES': 'Hasta mañana',
        'FR': 'À demain',
        'DE': 'Bis morgen',
        'JA': 'Mata ashita',
        'JA_script': 'また明日',
    },
    {
        'en': 'Great work',
        'key': 'great work',
        'ES': 'Buen trabajo',
        'FR': 'Beau travail',
        'DE': 'Gute Arbeit',
        'JA': 'Otsukaresama desu',
        'JA_script': 'お疲れ様です',
    },
    {
        'en': 'I need help',
        'key': 'i need help',
        'ES': 'Necesito ayuda',
        'FR': 'J’ai besoin d’aide',
        'DE': 'Ich brauche Hilfe',
        'JA': 'Tasuke ga hitsuyō desu',
        'JA_script': '助けが必要です',
    },
    {
        'en': 'Good luck',
        'key': 'good luck',
        'ES': 'Buena suerte',
        'FR': 'Bonne chance',
        'DE': 'Viel Glück',
        'JA': 'Ganbatte',
        'JA_script': '頑張って',
    },
    {
        'en': 'Nice to meet you',
        'key': 'nice to meet you',
        'ES': 'Mucho gusto',
        'FR': 'Enchanté',
        'DE': 'Freut mich',
        'JA': 'Hajimemashite',
        'JA_script': '初めまして',
    },
    {
        'en': 'Water please',
        'key': 'water please',
        'ES': 'Agua, por favor',
        'FR': 'De l’eau, s’il vous plaît',
        'DE': 'Wasser, bitte',
        'JA': 'Omizu o onegai shimasu',
        'JA_script': 'お水をお願いします',
    },
    {
        'en': 'What time is it',
        'key': 'what time is it',
        'ES': '¿Qué hora es?',
        'FR': 'Quelle heure est-il ?',
        'DE': 'Wie spät ist es?',
        'JA': 'Ima nanji desu ka',
        'JA_script': '今何時ですか',
    },
)
_PHRASE_BY_KEY: dict[str, dict[str, Any]] = {p['key']: p for p in PHRASEBOOK}
_PHRASE_ALIASES: dict[str, str] = {
    'hi': 'hello',
    'hey': 'hello',
    'thanks': 'thank you',
    'thank you very much': 'thank you',
    'youre welcome': 'you are welcome',
    "you're welcome": 'you are welcome',
    'see you': 'see you tomorrow',
    'well done': 'great work',
    'help': 'i need help',
}


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _norm_lang(raw: Any, fallback: str = 'ES') -> str:
    val = str(raw or '').strip().upper()
    if val in _LANG_NAME_BY_CODE:
        return val
    return fallback if fallback in _LANG_NAME_BY_CODE else 'ES'


def _norm_phrase(raw: str) -> str:
    cleaned = _STRIP_PUNCT_RE.sub('', raw.strip().lower())
    return _SPACE_RE.sub(' ', cleaned)


def _format_number(value: float | int) -> str:
    if isinstance(value, bool):
        raise ValueError('Invalid number.')
    num = float(value)
    if not math.isfinite(num) or abs(num) > _MAX_RESULT_ABS:
        raise OverflowError('Result out of range.')
    if abs(num) < 1e-12:
        return '0'
    if num.is_integer():
        return str(int(round(num)))
    rounded = f'{num:.8f}'.rstrip('0').rstrip('.')
    return '0' if rounded == '-0' else rounded


def _pretty_expr(expr: str) -> str:
    return expr.replace('*', '×').replace('/', '÷').replace('-', '−')


def _safe_compute(raw_expr: str) -> tuple[bool, str]:
    """Strictly compute numeric arithmetic via Python AST (no code execution)."""
    expr = str(raw_expr or '').strip().translate(_UNICODE_OP_MAP)
    if not expr:
        return False, 'Enter an expression.'
    if len(expr) > _MAX_EXPR_LEN:
        return False, f'Max {_MAX_EXPR_LEN} characters.'
    if any(ch in expr for ch in (';', '\n', '\r', '=', '[', ']', '{', '}', '_', '"', "'", '\\')):
        return False, 'Numbers and + − × ÷ % ( ) only.'

    try:
        tree = ast.parse(expr, mode='eval')
    except SyntaxError:
        return False, 'Invalid arithmetic expression.'

    node_count = 0

    def _visit(node: ast.AST, depth: int) -> float:
        nonlocal node_count
        node_count += 1
        if node_count > _MAX_AST_NODES or depth > _MAX_AST_DEPTH:
            raise ValueError('Expression is too complex.')
        if isinstance(node, ast.Expression):
            return _visit(node.body, depth + 1)
        if isinstance(node, ast.Constant):
            if type(node.value) not in (int, float):
                raise ValueError('Only numeric literals are allowed.')
            val = float(node.value)
            if not math.isfinite(val) or abs(val) > _MAX_RESULT_ABS:
                raise OverflowError('Number out of range.')
            return val
        if isinstance(node, ast.UnaryOp):
            fn = _ALLOWED_UNARYOPS.get(type(node.op))
            if fn is None:
                raise ValueError('Unsupported operator.')
            return float(fn(_visit(node.operand, depth + 1)))
        if isinstance(node, ast.BinOp):
            fn = _ALLOWED_BINOPS.get(type(node.op))
            if fn is None:
                raise ValueError('Unsupported operator.')
            left = _visit(node.left, depth + 1)
            right = _visit(node.right, depth + 1)
            if isinstance(node.op, (ast.Div, ast.Mod)) and right == 0.0:
                raise ZeroDivisionError('Cannot divide by zero.')
            out = float(fn(left, right))
            if not math.isfinite(out) or abs(out) > _MAX_RESULT_ABS:
                raise OverflowError('Result out of range.')
            return out
        raise ValueError('Numbers and + − × ÷ % ( ) only.')

    try:
        result = _visit(tree, 0)
        return True, _format_number(result)
    except ZeroDivisionError:
        return False, 'Cannot divide by zero.'
    except OverflowError:
        return False, 'Result out of range.'
    except ValueError as exc:
        return False, str(exc) or 'Invalid arithmetic expression.'


def _calc_history(state: dict[str, Any]) -> list[dict[str, str]]:
    raw = state.get('calc_history')
    if isinstance(raw, list):
        out: list[dict[str, str]] = []
        for item in raw[:_MAX_HISTORY]:
            if isinstance(item, dict) and item.get('expr') is not None and item.get('result') is not None:
                out.append({'expr': str(item['expr'])[:32], 'result': str(item['result'])[:24]})
        if out:
            return out
    return [{'expr': '12*(4+3)', 'result': '84'}, {'expr': '45/9', 'result': '5'}]


def _lookup_dict(query: str) -> dict[str, str] | None:
    key = _norm_phrase(query)
    if not key:
        return None
    entry = _DICT_BY_WORD.get(key)
    if entry is not None:
        return entry
    if key.endswith('s') and len(key) > 3:
        return _DICT_BY_WORD.get(key[:-1])
    return None


def _lookup_phrase(raw_phrase: str, lang: str) -> tuple[bool, str, str]:
    cleaned = raw_phrase.strip()
    key = _norm_phrase(cleaned)
    key = _PHRASE_ALIASES.get(key, key)
    entry = _PHRASE_BY_KEY.get(key)
    if entry is None:
        return False, cleaned, f'“{cleaned[:24]}” not in offline phrasebook.'
    return True, str(entry['en']), str(entry[lang])


def _lookup_phrase_script(raw_phrase: str, lang: str) -> str:
    if lang != 'JA':
        return ''
    key = _norm_phrase(raw_phrase.strip())
    key = _PHRASE_ALIASES.get(key, key)
    entry = _PHRASE_BY_KEY.get(key)
    return str(entry.get('JA_script') or '') if entry is not None else ''


def _resolve_calc(state: dict[str, Any]) -> dict[str, Any]:
    expr = str(state.get('calc_expr') if 'calc_expr' in state else '12*(4+3)')
    result = str(state.get('calc_result') if 'calc_result' in state else '84')
    err = str(state.get('calc_error') or '').strip()
    just_eval = bool(state.get('calc_just_evaluated', True))
    history = _calc_history(state)
    if expr:
        expr_line = f'{_pretty_expr(expr)} =' if just_eval else _pretty_expr(expr)
    else:
        expr_line = 'Ready'
    hist_parts = [f"{h['expr']} = {h['result']}" for h in history[:2]]
    history_line = f"Recent: {' · '.join(hist_parts)}" if hist_parts else 'Recent: none'
    return {
        'calc_expr_line': expr_line,
        'calc_result': result or '0',
        'calc_history_line': history_line,
        'calc_error': err,
        'calc_has_error': bool(err),
        'calc_no_error': not err,
    }


def _resolve_dict(state: dict[str, Any]) -> dict[str, Any]:
    err = str(state.get('dict_error') or '').strip()
    try:
        idx = int(state.get('dict_index', 0) or 0) % len(DICTIONARY_ENTRIES)
    except (TypeError, ValueError):
        idx = 0

    if 'dict_found' in state and not state.get('dict_found'):
        miss = str(state.get('dict_query') or '').strip() or 'word'
        return {
            'dict_badge': 'Offline dictionary · not found',
            'dict_header': f'Not found · {miss}',
            'dict_word': miss,
            'dict_pos_phonetic': 'No bundled entry yet',
            'dict_definition': f'No offline entry for “{miss}”. Tap Random or try lucid, entropy, or concise.',
            'dict_example': 'Tip: bundled dictionary works completely offline.',
            'dict_error': err,
            'dict_has_error': bool(err),
        }

    req_word = str(state.get('dict_word') or '').strip().lower()
    entry = _DICT_BY_WORD.get(req_word) or DICTIONARY_ENTRIES[idx]
    badge_kind = 'Word of the day' if state.get('dict_mode', 'sample') == 'sample' else 'Offline entry'
    return {
        'dict_badge': f"{badge_kind} · {entry['pos']}",
        'dict_header': f"{entry['word']} · {entry['pos']}",
        'dict_word': entry['word'],
        'dict_pos_phonetic': f"{entry['phonetic']} · {entry['pos']}",
        'dict_definition': entry['definition'],
        'dict_example': entry['example'],
        'dict_error': err,
        'dict_has_error': bool(err),
    }


def _resolve_translate(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    default_lang = _norm_lang(settings.get('default_lang'), 'ES')
    lang = _norm_lang(state.get('trans_lang'), default_lang)
    lang_name = _LANG_NAME_BY_CODE[lang]
    err = str(state.get('trans_error') or '').strip()
    raw_source = str(state.get('trans_source') or 'Thank you').strip() or 'Thank you'
    found, display_src, output = _lookup_phrase(raw_source, lang)
    note = (
        f'Offline phrasebook · {lang_name} ({lang})'
        if found
        else 'Offline stub · Try Hello, Thank you, or Good morning.'
    )
    quick_idx = (9, 0) if lang == 'JA' else (1, 0)
    quick_list = [
        {'title': str(PHRASEBOOK[quick_idx[0]]['en']), 'detail': str(PHRASEBOOK[quick_idx[0]][lang])},
        {'title': str(PHRASEBOOK[quick_idx[1]]['en']), 'detail': str(PHRASEBOOK[quick_idx[1]][lang])},
    ]
    return {
        'trans_lang_code': lang,
        'trans_lang_btn': f'Target: {lang} · Cycle',
        'trans_pair_label': f'EN → {lang} · {lang_name}',
        'trans_source_label': f'Source: {display_src}',
        'trans_output': output,
        'trans_note': note,
        'trans_error': err,
        'trans_has_error': bool(err),
        'trans_quick_list': quick_list,
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    out.update(_resolve_calc(state))
    out.update(_resolve_dict(state))
    out.update(_resolve_translate(settings, state))
    return out


def _record_calc_eval(state: dict[str, Any], expr: str) -> dict[str, Any]:
    ok, value_or_err = _safe_compute(expr)
    cleaned = str(expr or '').strip().translate(_UNICODE_OP_MAP)
    if not ok:
        state['calc_expr'] = cleaned
        state['calc_error'] = value_or_err
        state['calc_just_evaluated'] = False
        return {'ok': False, 'error': value_or_err}

    history = _calc_history(state) if isinstance(state.get('calc_history'), list) else []
    history.insert(0, {'expr': cleaned[:32], 'result': value_or_err[:24]})
    state['calc_expr'] = cleaned
    state['calc_result'] = value_or_err
    state['calc_error'] = ''
    state['calc_just_evaluated'] = True
    state['calc_history'] = history[:_MAX_HISTORY]
    return {'ok': True, 'expr': cleaned, 'result': value_or_err}


def on_action(
    broker: Any,
    action: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    state: dict[str, Any],
    *,
    dropped_paths: list[str] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    if not action.startswith('utilpack.'):
        return None

    if action == 'utilpack.calc_eval':
        raw = args.get('text') if 'text' in args else (
            args.get('expr') if 'expr' in args else (
                dropped_text if dropped_text is not None else state.get('calc_expr', '')
            )
        )
        return _record_calc_eval(state, str(raw or ''))

    if action == 'utilpack.calc_key':
        key = str(args.get('key') or '').strip()
        if key == '×':
            key = '*'
        elif key == '÷':
            key = '/'
        elif key in ('−', '–'):
            key = '-'
        elif key == '⌫':
            key = 'BS'
        if key not in _VALID_KEYS:
            return {'ok': False, 'error': f'Unsupported key {key!r}.'}

        cur_expr = str(state.get('calc_expr') or '')
        cur_result = str(state.get('calc_result') or '0')
        just_eval = bool(state.get('calc_just_evaluated', False))

        if key in ('C', 'AC'):
            state['calc_expr'] = ''
            state['calc_result'] = '0'
            state['calc_error'] = ''
            state['calc_just_evaluated'] = False
            return {'ok': True, 'expr': '', 'result': '0'}

        if key == 'BS':
            nxt = '' if just_eval else cur_expr[:-1]
            state['calc_expr'] = nxt
            state['calc_error'] = ''
            state['calc_just_evaluated'] = False
            if not nxt:
                state['calc_result'] = '0'
            return {'ok': True, 'expr': nxt, 'result': state.get('calc_result', '0')}

        if key == 'NEG':
            base = cur_result if just_eval else (cur_expr or '0')
            nxt = base[1:] if base.startswith('-') else f'-{base}'
            state['calc_expr'] = nxt
            state['calc_error'] = ''
            state['calc_just_evaluated'] = False
            return {'ok': True, 'expr': nxt}

        if key == '=':
            target = cur_expr if cur_expr else cur_result
            return _record_calc_eval(state, target)

        if just_eval:
            if key in _OPERATORS:
                cur_expr = cur_result if cur_result else '0'
            else:
                cur_expr = ''
            state['calc_just_evaluated'] = False

        if len(cur_expr) >= _MAX_EXPR_LEN:
            err = f'Max {_MAX_EXPR_LEN} characters.'
            state['calc_error'] = err
            return {'ok': False, 'error': err}

        nxt = f'{cur_expr}{key}'
        state['calc_expr'] = nxt
        state['calc_error'] = ''
        return {'ok': True, 'expr': nxt, 'result': cur_result}

    if action == 'utilpack.define':
        raw = args.get('text') if 'text' in args else (
            args.get('word') if 'word' in args else dropped_text
        )
        query = str(raw or '').strip()[:40]
        if not query:
            err = 'Enter a word to define.'
            state['dict_error'] = err
            return {'ok': False, 'error': err}
        entry = _lookup_dict(query)
        state['dict_query'] = query
        state['dict_error'] = ''
        state['dict_mode'] = 'lookup'
        if entry is None:
            state['dict_found'] = False
            return {'ok': True, 'found': False, 'word': query}
        state['dict_found'] = True
        state['dict_word'] = entry['word']
        state['dict_index'] = DICTIONARY_ENTRIES.index(entry)
        return {
            'ok': True,
            'found': True,
            'word': entry['word'],
            'pos': entry['pos'],
            'definition': entry['definition'],
            'example': entry['example'],
        }

    if action == 'utilpack.dict_sample':
        try:
            cur = int(state.get('dict_index', 0) or 0)
        except (TypeError, ValueError):
            cur = 0
        nxt = (cur + 1) % len(DICTIONARY_ENTRIES)
        entry = DICTIONARY_ENTRIES[nxt]
        state['dict_index'] = nxt
        state['dict_word'] = entry['word']
        state['dict_query'] = entry['word']
        state['dict_found'] = True
        state['dict_mode'] = 'sample'
        state['dict_error'] = ''
        return {
            'ok': True,
            'found': True,
            'word': entry['word'],
            'pos': entry['pos'],
            'definition': entry['definition'],
            'example': entry['example'],
        }

    if action == 'utilpack.translate':
        default_lang = _norm_lang(settings.get('default_lang'), 'ES')
        lang = _norm_lang(args.get('lang') or state.get('trans_lang'), default_lang)
        raw = args.get('text') if 'text' in args else dropped_text
        phrase = str(raw or '').strip()[:80]
        if not phrase:
            err = 'Enter a phrase to translate.'
            state['trans_error'] = err
            return {'ok': False, 'error': err}
        state['trans_lang'] = lang
        state['trans_source'] = phrase
        state['trans_error'] = ''
        found, display_src, output = _lookup_phrase(phrase, lang)
        out: dict[str, Any] = {
            'ok': True,
            'found': found,
            'lang': lang,
            'source': display_src,
            'translation': output,
        }
        script = _lookup_phrase_script(phrase, lang)
        if script:
            out['script'] = script
        return out

    if action == 'utilpack.cycle_lang':
        default_lang = _norm_lang(settings.get('default_lang'), 'ES')
        cur_lang = _norm_lang(state.get('trans_lang'), default_lang)
        nxt_lang = _LANG_CODES[(_LANG_CODES.index(cur_lang) + 1) % len(_LANG_CODES)]
        state['trans_lang'] = nxt_lang
        state['trans_error'] = ''
        source = str(state.get('trans_source') or 'Thank you').strip() or 'Thank you'
        found, display_src, output = _lookup_phrase(source, nxt_lang)
        out = {
            'ok': True,
            'found': found,
            'lang': nxt_lang,
            'lang_name': _LANG_NAME_BY_CODE[nxt_lang],
            'source': display_src,
            'translation': output,
        }
        script = _lookup_phrase_script(source, nxt_lang)
        if script:
            out['script'] = script
        return out

    if action == 'utilpack.translate_sample':
        default_lang = _norm_lang(settings.get('default_lang'), 'ES')
        lang = _norm_lang(state.get('trans_lang'), default_lang)
        try:
            cur_idx = int(state.get('trans_sample_index', 0) or 0)
        except (TypeError, ValueError):
            cur_idx = 0
        nxt_idx = (cur_idx + 1) % len(PHRASEBOOK)
        entry = PHRASEBOOK[nxt_idx]
        state['trans_sample_index'] = nxt_idx
        state['trans_source'] = str(entry['en'])
        state['trans_lang'] = lang
        state['trans_error'] = ''
        out = {
            'ok': True,
            'found': True,
            'lang': lang,
            'source': str(entry['en']),
            'translation': str(entry[lang]),
        }
        if lang == 'JA' and entry.get('JA_script'):
            out['script'] = str(entry['JA_script'])
        return out

    return None
