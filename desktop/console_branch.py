# SPDX-License-Identifier: GPL-2.0-or-later
"""Branch a reviewed, text-only excerpt into an independent Safe Mode thread."""
import hashlib
import json
import uuid

_MAX_POINTS = 32
_MAX_PAIRS = 6
# Leave room in the 4096-character composer for a follow-up.
_MAX_DRAFT = 3200
_CHANGED = 'Conversation changed. Choose a branch point again.'


def _source(broker, tid, revision):
    """Called with the broker lock held, including during the final dispatch."""
    if broker.lock_path.exists():
        raise RuntimeError('Session is locked.')
    thread = broker._find_thread_locked(tid)
    if not thread or thread['id'] != tid:
        raise ValueError('Conversation closed. Choose another conversation.')
    if thread.get('running') or thread.get('pending_question') or thread.get('pending_approval'):
        raise ValueError('Finish the current turn before branching.')
    scope = broker._console_scope_locked(thread)
    if scope['problem']:
        raise ValueError(scope['problem'])
    if scope['revision'] != revision:
        raise ValueError(_CHANGED)
    # The broker persists the 40 newest threads. Never silently evict another one.
    if broker.personal and len(broker.threads) >= 40:
        raise ValueError('Close an unused conversation in Assistant before branching.')
    return thread, scope


def _pairs(thread):
    """Newest first. Only a complete turn is eligible, never an orphaned prompt."""
    messages = thread['messages']
    pairs = []
    for i in range(len(messages) - 1, 0, -1):
        user, reply = messages[i-1], messages[i]
        if user.get('role') != 'user' or reply.get('role') != 'assistant':
            continue
        if reply.get('error') or reply.get('stopped') or reply.get('text') == 'Stopped.':
            continue
        if not all(isinstance(m.get('text'), str) and m['text'].strip() for m in (user, reply)):
            continue
        point = reply.get('id')
        if not isinstance(point, str) or not point or not point.isprintable() or len(point) > 64:
            continue
        pairs.append((point, user['text'], reply['text']))
        if len(pairs) == _MAX_POINTS:
            break
    return pairs


def _visible(text):
    return ''.join(ch if ch.isprintable() or ch == '\n' else ' ' for ch in text)


def _label(text, limit=70):
    summary = ' '.join(_visible(text[:120]).split())
    return summary[:limit-1].rstrip() + '…' if len(summary) > limit else summary


def choices(broker, tid, revision):
    with broker._lock:
        thread, _ = _source(broker, tid, revision)
        points = [dict(id=point, label=_label(reply)) for point, _, reply in _pairs(thread)]
        if not points:
            raise ValueError('Choose a conversation with a completed reply.')
        return dict(points=points)


def _quote(text):
    return '> ' + text.replace('\n', '\n> ')


def _excerpt(text, limit):
    """Truncate only an oversized selected turn and visibly mark the cut."""
    if len(_quote(text)) <= limit:
        return text
    suffix = ' … [excerpt]'
    left = limit - len(suffix) - 2
    for i, ch in enumerate(text):
        left -= 3 if ch == '\n' else 1
        if left < 0:
            return text[:i] + suffix
    return text


def _draft(history):
    parts = ['Earlier conversation · quoted for reference']
    for user, reply in history:
        parts.extend(['User\n' + _quote(user), 'Assistant\n' + _quote(reply)])
    return '\n\n'.join(parts) + '\n\nEnd of quoted history\n\n'


def _review(thread, revision, point):
    pairs = _pairs(thread)
    indexes = [i for i, (mid, _, _) in enumerate(pairs) if mid == point]
    if len(indexes) != 1:
        raise ValueError(_CHANGED)
    start = indexes[0]
    history = []
    for _, user, reply in pairs[start:start+_MAX_PAIRS]:
        pair = tuple(_visible(s[:_MAX_DRAFT+1]) for s in (user, reply))
        if len(_draft([pair, *history])) > _MAX_DRAFT:
            if history:
                break
            # Split the available space evenly, letting either side use
            # spare room when the question or the response is short.
            room = _MAX_DRAFT - len(_draft([('', '')])) + 2 * len(_quote(''))
            user, reply = pair
            user = _excerpt(user, room - min(room // 2, len(_quote(reply))))
            pair = user, _excerpt(reply, room - len(_quote(user)))
        history.insert(0, pair)
    title = 'Branch · ' + _label(history[-1][0], 36)
    draft = _draft(history)
    payload = json.dumps([revision, point, title, history]).encode()
    token = hashlib.sha256(payload).hexdigest()
    return dict(token=token, title=title, draft=draft, count=len(history)), history


def preview(broker, tid, revision, point):
    with broker._lock:
        thread, _ = _source(broker, tid, revision)
        return _review(thread, revision, point)[0]


def create(broker, tid, revision, point, token):
    with broker._lock:
        thread, scope = _source(broker, tid, revision)
        review, history = _review(thread, revision, point)
        if token != review['token']:
            raise ValueError(_CHANGED)
        # Fresh identifiers and no tool calls, permission grants, attachment data,
        # private reasoning, remote continuation or draft from the parent.
        messages = []
        for user, reply in history:
            messages.append(dict(id='m-' + uuid.uuid4().hex[:8], role='user', text=user, tools=[]))
            messages.append(dict(id='m-' + uuid.uuid4().hex[:8], role='assistant', text=reply,
                                 model_label='Copied reply', tools=[], copied=True))
        initial = dict(branch_parent=tid, model=scope['model'], model_label=scope['label'],
                       effort=scope['effort'], messages=messages)
        child = broker._create_thread_locked(title=review['title'], provider=scope['provider'],
                                             scratch=True, initial=initial)
    broker._broadcast_state()
    return dict(id=child['id'], draft=review['draft'])
