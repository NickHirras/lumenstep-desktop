# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Ask Gemini widget (offline stub)."""
from __future__ import annotations

from datetime import datetime
import re
from typing import Any, Protocol, runtime_checkable
import uuid


SOURCE_TYPES: tuple[str, ...] = ('ai.ask_gemini',)
ACTION_PREFIXES: tuple[str, ...] = ('gemini.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'ai.ask_gemini': 'Stores your submitted prompts and offline stub responses strictly in Desktop widget state with zero network calls.',
}
WAKES: dict[str, str] = {
    'ai.ask_gemini': 'Event-driven only; zero background threads or timers.',
}

_MAX_PROMPT_LEN = 240
_MAX_RESPONSE_LEN = 240
_MAX_HISTORY_CAP = 12
_CONTROL_CHAR_RE = re.compile(r'[\x00-\x1f\x7f]')

QUICK_ACTIONS: dict[str, dict[str, str]] = {
    'summarize': {
        'label': 'Summarize',
        'default_prompt': 'Summarize my recent notes',
    },
    'draft': {
        'label': 'Draft',
        'default_prompt': 'Draft a concise status update',
    },
    'explain': {
        'label': 'Explain',
        'default_prompt': 'Explain this topic in plain language',
    },
    'code': {
        'label': 'Code',
        'default_prompt': 'Sketch a clean Python helper',
    },
}

_MODE_LABELS: dict[str, str] = {
    'ask': 'Ask',
    **{k: v['label'] for k, v in QUICK_ACTIONS.items()},
}

_DEFAULT_STATUS_LINE = 'Gemini Stub · Offline'
_DEFAULT_RESPONSE_PREVIEW = 'Ready offline — enter a prompt or pick a quick action.'


@runtime_checkable
class GeminiProvider(Protocol):
    """Provider interface for future Gemini API wiring."""

    model_name: str

    def query(
        self,
        prompt: str,
        *,
        mode: str = 'ask',
        context: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        """Return {'text': str, 'model': str, 'status': str, 'mode': str}."""
        ...


class DefaultStubProvider:
    """Deterministic offline stub provider (zero network calls)."""

    model_name: str = 'Gemini Stub'
    status_label: str = 'Offline'

    def query(
        self,
        prompt: str,
        *,
        mode: str = 'ask',
        context: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        clean_prompt = _clean_text(prompt, _MAX_PROMPT_LEN)
        norm_mode = mode if mode in _MODE_LABELS else 'ask'
        style = 'concise'
        if isinstance(context, dict):
            raw_style = str(context.get('response_style') or 'concise').strip().lower()
            if raw_style in ('concise', 'detailed'):
                style = raw_style

        short = _snippet(clean_prompt, 56)
        templates = {
            'summarize': f'Stub summary: key points distilled for “{short}”.',
            'draft': f'Stub draft: concise starter prepared for “{short}”.',
            'explain': f'Stub explanation: plain-language overview of “{short}”.',
            'code': f'Stub snippet: helper outline drafted for “{short}”.',
            'ask': f'Stub reply: queued locally for “{short}”.',
        }
        text = templates[norm_mode]
        if style == 'detailed':
            text = f'{text} Connect a live provider to replace offline replies.'
        return {
            'text': _clean_text(text, _MAX_RESPONSE_LEN),
            'model': self.model_name,
            'status': self.status_label,
            'mode': norm_mode,
        }


_DEFAULT_PROVIDER = DefaultStubProvider()
_ACTIVE_PROVIDER: GeminiProvider | None = None


def set_provider(provider: GeminiProvider | None) -> None:
    """Inject a custom GeminiProvider implementation, or None to restore DefaultStubProvider."""
    global _ACTIVE_PROVIDER
    _ACTIVE_PROVIDER = provider


def get_provider() -> GeminiProvider:
    """Return the active GeminiProvider (defaults to DefaultStubProvider)."""
    return _ACTIVE_PROVIDER if _ACTIVE_PROVIDER is not None else _DEFAULT_PROVIDER


def query_provider(
    prompt: str,
    *,
    mode: str = 'ask',
    context: dict[str, Any] | None = None,
    provider: GeminiProvider | None = None,
) -> dict[str, Any]:
    """Query the active (or explicit) provider and normalize its response payload."""
    active = provider if provider is not None else get_provider()
    norm_mode = str(mode or 'ask').strip().lower()
    if norm_mode not in _MODE_LABELS:
        norm_mode = 'ask'
    raw = active.query(prompt, mode=norm_mode, context=context)
    fallback_model = str(getattr(active, 'model_name', 'Gemini Stub') or 'Gemini Stub')
    if isinstance(raw, dict):
        text = _clean_text(str(raw.get('text') or ''), _MAX_RESPONSE_LEN)
        model = _clean_text(str(raw.get('model') or fallback_model), 32) or fallback_model
        status = _clean_text(str(raw.get('status') or 'Offline'), 24) or 'Offline'
        resp_mode = str(raw.get('mode') or norm_mode).strip().lower()
        if resp_mode not in _MODE_LABELS:
            resp_mode = norm_mode
    else:
        text = _clean_text(str(raw or ''), _MAX_RESPONSE_LEN)
        model = fallback_model
        status = 'Offline'
        resp_mode = norm_mode
    if not text:
        text = 'Empty stub response.'
    return {
        'text': text,
        'model': model,
        'status': status,
        'mode': resp_mode,
    }


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _clean_text(raw: Any, limit: int) -> str:
    cleaned = _CONTROL_CHAR_RE.sub(' ', str(raw or ''))
    return ' '.join(cleaned.split())[:limit].strip()


def _snippet(text: str, limit: int = 44) -> str:
    flat = ' '.join(str(text or '').split())
    if len(flat) <= limit:
        return flat
    return flat[:limit - 1].rstrip() + '…'


def _history_limit(settings: dict[str, Any]) -> int:
    try:
        val = int(settings.get('max_history') or 8)
    except (TypeError, ValueError):
        val = 8
    return max(1, min(_MAX_HISTORY_CAP, val))


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _now_iso() -> str:
    return datetime.now().astimezone().isoformat(timespec='seconds')


def _normalize_history(raw: Any, limit: int) -> list[dict[str, str]]:
    if not isinstance(raw, list):
        return []
    out: list[dict[str, str]] = []
    for item in raw[:limit]:
        if not isinstance(item, dict):
            continue
        prompt = _clean_text(item.get('prompt'), _MAX_PROMPT_LEN)
        if not prompt:
            continue
        mode = str(item.get('mode') or 'ask').strip().lower()
        if mode not in _MODE_LABELS:
            mode = 'ask'
        out.append({
            'id': _clean_text(item.get('id'), 24) or f'q-{uuid.uuid4().hex[:8]}',
            'prompt': prompt,
            'response': _clean_text(item.get('response'), _MAX_RESPONSE_LEN),
            'mode': mode,
            'mode_label': _MODE_LABELS[mode],
            'model': _clean_text(item.get('model'), 32) or 'Gemini Stub',
            'status': _clean_text(item.get('status'), 24) or 'Offline',
            'at': _clean_text(item.get('at'), 32),
        })
    return out


def _provider_status_text(model: str, status: str) -> str:
    model_clean = _clean_text(model, 32) or 'Gemini Stub'
    status_clean = _clean_text(status, 24) or 'Offline'
    return f'{model_clean} · {status_clean}'


def _record_prompt(
    state: dict[str, Any],
    settings: dict[str, Any],
    prompt: str,
    *,
    mode: str,
) -> dict[str, Any]:
    limit = _history_limit(settings)
    history = _normalize_history(state.get('history'), limit)
    response = query_provider(
        prompt,
        mode=mode,
        context={
            'response_style': str(settings.get('response_style') or 'concise'),
            'history_count': len(history),
        },
    )
    entry = {
        'id': f'q-{uuid.uuid4().hex[:8]}',
        'prompt': prompt,
        'response': response['text'],
        'mode': response['mode'],
        'mode_label': _MODE_LABELS[response['mode']],
        'model': response['model'],
        'status': response['status'],
        'at': _now_iso(),
    }
    updated = [entry, *history][:limit]
    state['history'] = updated
    state['last_prompt'] = prompt
    state['last_response'] = response['text']
    state['last_mode'] = response['mode']
    state['model_name'] = response['model']
    state['provider_status'] = response['status']
    state['error_text'] = ''
    return {
        'ok': True,
        'entry': dict(entry),
        'response': dict(response),
        'history_count': len(updated),
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    limit = _history_limit(settings)
    history = _normalize_history(state.get('history'), limit)
    provider = get_provider()
    default_model = _clean_text(getattr(provider, 'model_name', 'Gemini Stub'), 32) or 'Gemini Stub'
    default_status = _clean_text(getattr(provider, 'status_label', 'Offline'), 24) or 'Offline'

    model_name = _clean_text(state.get('model_name'), 32) or default_model
    provider_status = _clean_text(state.get('provider_status'), 24) or default_status
    base_status = _provider_status_text(model_name, provider_status)
    last_mode = str(state.get('last_mode') or '').strip().lower()
    if state.get('pending'):
        status_line = f'{model_name} · Thinking…'
    elif last_mode in QUICK_ACTIONS and history:
        status_line = f'{base_status} · {QUICK_ACTIONS[last_mode]["label"]}'
    else:
        status_line = base_status

    response_preview = _clean_text(state.get('last_response'), _MAX_RESPONSE_LEN)
    if not response_preview and history:
        response_preview = history[0]['response']
    if not response_preview:
        response_preview = _DEFAULT_RESPONSE_PREVIEW

    error_text = _clean_text(state.get('error_text'), 120)
    count = len(history)
    saved_label = '1 saved' if count == 1 else f'{count} saved'
    history_rows = [
        {
            'title': _snippet(item['prompt'], 54),
            'detail': item['mode_label'],
            'icon': 'sparkle',
        }
        for item in history[:6]
    ]

    return {
        'status_line': status_line or _DEFAULT_STATUS_LINE,
        'error_text': error_text,
        'has_error': bool(error_text),
        'no_error': not error_text,
        'response_preview': response_preview,
        'model_name': model_name,
        'provider_status': provider_status,
        'last_prompt': _clean_text(state.get('last_prompt'), _MAX_PROMPT_LEN),
        'last_mode': last_mode,
        'last_opened_prompt': _clean_text(state.get('last_opened_prompt'), _MAX_PROMPT_LEN),
        'has_history': bool(history),
        'history_count': count,
        'history_summary': f'{saved_label} · {base_status}' if count else f'No prompts · {base_status}',
        'history_rows': history_rows,
    }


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
    if not action.startswith('gemini.'):
        return None

    if action == 'gemini.submit':
        raw = args.get('text') if 'text' in args else args.get('prompt', dropped_text)
        prompt = _clean_text(raw, _MAX_PROMPT_LEN)
        if not prompt:
            err = 'Enter a prompt to ask Gemini.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        if _ACTIVE_PROVIDER is None and not _is_preview(broker, state):
            dispatcher = getattr(broker, 'dispatch_gemini_async', None)
            if callable(dispatcher):
                pending_res = dispatcher(state, settings, prompt, mode='ask')
                if pending_res is not None:
                    return pending_res
        return _record_prompt(state, settings, prompt, mode='ask')

    if action == 'gemini.quick_action':
        mode = str(args.get('mode') or 'summarize').strip().lower()
        spec = QUICK_ACTIONS.get(mode)
        if spec is None:
            err = f'Unknown quick action {mode!r}.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        raw = args.get('text') if 'text' in args else (args.get('prompt') if 'prompt' in args else dropped_text)
        prompt = _clean_text(raw, _MAX_PROMPT_LEN)
        if not prompt:
            prompt = _clean_text(state.get('last_prompt'), _MAX_PROMPT_LEN) or spec['default_prompt']
        if _ACTIVE_PROVIDER is None and not _is_preview(broker, state):
            dispatcher = getattr(broker, 'dispatch_gemini_async', None)
            if callable(dispatcher):
                pending_res = dispatcher(state, settings, prompt, mode=mode)
                if pending_res is not None:
                    return pending_res
        return _record_prompt(state, settings, prompt, mode=mode)

    if action == 'gemini.clear':
        state['_req_serial'] = int(state.get('_req_serial') or 0) + 1
        state['pending'] = False
        state['history'] = []
        state['last_prompt'] = ''
        state['last_response'] = ''
        state['last_mode'] = ''
        state['error_text'] = ''
        return {'ok': True, 'cleared': True, 'history_count': 0}

    if action == 'gemini.open_assistant':
        raw = args.get('prompt') if 'prompt' in args else args.get('text', state.get('last_prompt'))
        prompt = _clean_text(raw, _MAX_PROMPT_LEN)
        state['last_opened_prompt'] = prompt
        state['error_text'] = ''
        preview = _is_preview(broker, state)
        launched = False
        if not preview:
            launcher = getattr(broker, '_launch_desktop_target', None)
            if callable(launcher):
                launch_args = ['--prompt', prompt] if prompt else []
                try:
                    launcher('Assistant', launch_args)
                    launched = True
                except OSError as exc:
                    err = f'Could not open Assistant: {exc}'
                    state['error_text'] = err
                    return {'ok': False, 'error': err, 'last_opened_prompt': prompt}
        return {
            'ok': True,
            'launched': launched,
            'preview': preview,
            'last_opened_prompt': prompt,
        }

    return None
