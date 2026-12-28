# SPDX-License-Identifier: GPL-2.0-or-later
"""Review one question for two or three independent Safe Mode conversations."""
import curses
from console_lists import Collection, Item
import hashlib
import json
import secrets
import time

from console_art import glow
from console_library import _state, _TONES
from console_rich import clip, width, wrap
from console_team_editor import Draft, validate

_CHANGED = 'Comparison changed. Choose the models again.'
_ERRORS = (ValueError, RuntimeError, OSError)
_ENTER = ('\n', '\r', curses.KEY_ENTER)
_BACK = ('\x1b', '\x03', '\x04')


def _digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def _catalog(broker, *, minimum=2):
    from assistant_drivers import INFERENCE_PROVIDERS, test_mode_enabled

    catalog = broker._console_choices_locked()
    mcp = getattr(broker.desktop, 'mcp', None)
    options = []
    seen = set()
    # Put each agent's default first so the first screen covers several providers.
    for agent in catalog['agents']:
        for model in agent['models']:
            pid, mid = agent['id'], model['id']
            resolved, label, effort = broker._resolve_model_and_effort_locked(pid, mid)
            if (not mid or resolved != mid or (pid, mid) in seen
                    or not all(v.isprintable() for v in (pid, mid, agent['name'], label, effort))):
                continue
            seen.add((pid, mid))
            options.append(dict(provider=pid, model=mid, effort=effort, name=agent['name'],
                                label=label, default=mid == agent['default'],
                                inference=pid in INFERENCE_PROVIDERS, location=(
                                    'On this device' if pid == 'local' else
                                    'External service' if pid in INFERENCE_PROVIDERS else
                                    'On this device · test agents' if test_mode_enabled() else 'Online')))
    if len(options) < minimum:
        if minimum == 1:
            raise ValueError('Connect a coding agent in Actions & AI first.')
        if catalog['localOnly']:
            raise ValueError('Local Only is on. Install at least two models in System Settings → Actions & AI.')
        raise ValueError('Connect at least two models in System Settings → Actions & AI.')
    options.sort(key=lambda o: not o['default'])
    local_only = catalog['localOnly']
    external = [] if local_only else broker.active_external_mcp_servers()
    data = dict(options=options, external=[server['name'] for server in external], localOnly=local_only,
                mcp=bool(not local_only and mcp and mcp.config.enabled),
                location='On this device' if local_only else
                'On this device · test agents' if test_mode_enabled() else 'Online')
    return dict(data, revision=_digest([catalog['revision'], data, external]))


def _check_question(question):
    if (not question or question != question.strip() or len(question) > 4096
            or not question.replace('\n', ' ').isprintable()):
        raise ValueError('Enter a question of up to 4096 printable characters.')


def _selected(broker, catalog, question, indexes):
    _check_question(question)
    if len(indexes) not in (2, 3):
        raise ValueError('Choose two or three models.')
    if broker.personal and broker.open_thread_count() + len(indexes) > 40:
        raise ValueError('Archive unused conversations in Assistant to make room for this comparison.')
    options = {str(i): row for i, row in enumerate(catalog['options'])}
    if any(i not in options for i in indexes):
        raise ValueError(_CHANGED)
    if len(set(indexes)) != len(indexes):
        raise ValueError('Choose distinct models.')
    return [options[i] for i in indexes]


def _approve(broker, token, fingerprint, *, review):
    # Store only a digest for an unsent prompt. Every decision is single-use.
    reviews = vars(broker).setdefault('_comparison_reviews', {})
    if review:
        if len(reviews) >= 32:
            reviews.pop(next(iter(reviews)))
        nonce = secrets.token_hex(16)
        reviews[nonce] = (fingerprint, time.monotonic() + 300)
        return nonce
    approved = reviews.pop(token, None)
    if not approved or approved[0] != fingerprint or approved[1] <= time.monotonic():
        raise ValueError(_CHANGED)


def _start(broker, selected, question, mcp, *, prompts=None, roles=None):
    import console_comparisons
    # The shared turn pool runs these concurrently. A failed submission never
    # causes earlier destinations to be retried or the rest to start silently.
    refs = []
    group = secrets.token_hex(16)
    for i, row in enumerate(selected):
        thread = None
        try:
            if broker.lock_path.exists() or broker._stopped:
                raise RuntimeError
            initial = dict(model=row['model'], model_label=row['label'], effort=row['effort'])
            title = 'New Thread'
            if prompts:
                title = roles[i] + ' · ' + question.splitlines()[0][:28]
            thread = broker._create_thread_locked(scratch=True, title=title, provider=row['provider'], initial=initial)
            scope = broker._console_scope_locked(thread)
            inference = row.get('inference', False)
            if (scope['problem'] or scope['mcp'] != (mcp and not inference)
                    or scope['folders'] != ([] if inference else [thread['cwd']])
                    or thread['remote_session_id'] or thread['messages'] or thread['attached_folders']
                    or any(scope[k] != row[k] for k in ('provider', 'model', 'effort'))):
                raise ValueError(_CHANGED)
            prompt = prompts[i] if prompts else question
            broker.send_prompt(thread['id'], prompt, console_revision=scope['revision'])
            refs.append([thread['id'], thread['messages'][-1]['id']])
            if len(selected) > 1:
                console_comparisons.mark(broker, thread, group, 'team' if prompts else 'compare',
                                         i, len(selected), question)
        except _ERRORS:
            if thread and not thread['messages']:
                broker.threads.remove(thread)
            broker._save_threads_locked()
            return dict(refs=refs, error='Submission interrupted. Check /agents before sending again.')
    if len(selected) > 1:
        broker._save_threads_locked()
    return dict(refs=refs)


def _reply(broker, tid, mid):
    thread = broker._find_thread_locked(tid)
    if thread and thread['id'] == tid and thread.get('mode') == 'safe':
        messages = thread['messages']
        # Even after opening the conversation and asking a follow-up, compare
        # the original answer rather than accidentally displaying a later turn.
        if len(messages) >= 2 and messages[1].get('id') == mid and messages[1]['role'] == 'assistant':
            reply = messages[1]
            state = _state(broker, thread if len(messages) == 2 else dict(running=False, messages=[reply]))
            text = reply.get('text') or ''
            # Worst case: three responses escaped as UTF-16 surrogate pairs.
            running = len(messages) == 2 and thread['running']
            elapsed = max(0, int(time.time()-thread['updated_at'])) if running else 0
            return dict(state=state, text=text[:1500], more=len(text) > 1500, running=running,
                        chars=len(text), tools=len(reply.get('tools') or []), elapsed=elapsed)
    return dict(state='Unavailable', text='', running=False)


def request(broker, args):
    """One-use approval bound to exact prompt, targets, provider catalog and MCP state."""
    with broker._lock:
        if broker.lock_path.exists():
            raise RuntimeError('Session is locked.')
        notifications = getattr(broker.desktop, 'notifications', None)
        if notifications and notifications.private():
            raise ValueError('Comparisons are hidden while sharing.')
        if args == ['compare', 'choices']:
            return _catalog(broker)
        if args[:2] == ['compare', 'results'] and len(args) in (4, 6, 8):
            return dict(replies=[_reply(broker, tid, mid) for tid, mid in zip(args[2::2], args[3::2])])
        if len(args) < 4 or args[0] != 'compare' or args[1] not in ('review', 'send'):
            raise ValueError('Invalid comparison request.')
        _, action, token, question, *indexes = args
        try:
            catalog = _catalog(broker)
        except _ERRORS:
            if action == 'send':
                vars(broker).get('_comparison_reviews', {}).pop(token, None)
            raise
        if action == 'review' and token != catalog['revision']:
            raise ValueError(_CHANGED)
        fingerprint = _digest(['compare', catalog['revision'], indexes, question])
        if action == 'send':
            _approve(broker, token, fingerprint, review=False)
        selected = _selected(broker, catalog, question, indexes)
        if action == 'review':
            return dict(token=_approve(broker, token, fingerprint, review=True))
        return _start(broker, selected, question, catalog['mcp'])


def _label(option):
    return ' · '.join(filter(None, (option['name'], option['label'], option['effort'])))


class Compare:
    """Selection and approval are separate. No key can repeat a submission."""
    def __init__(self, question, rpc, *, kind='compare', restored=None):
        self.question = question.strip()
        _check_question(self.question)
        self.rpc = rpc
        self.kind = kind
        self.catalog = restored or rpc(['_chat', kind, 'choices'])
        self.disclosure = ''
        self.bookmark = ''
        self.synthesis = None
        self.combined = None
        self.phase, self.note = 'choose', ''
        self.index = self.scroll = 0
        self.next_tick = None
        self.page = 1
        self._columns = {}
        self.picks = []
        self.tasks = {}
        self.draft = self.followup = None
        self.rounds = [None]
        self.round = 0
        self.targets = []
        if restored:
            self.phase = 'results'
            self.problem = ''
            self.refs = restored['refs']
            self.picks = list(range(len(self.refs)))
            self.refresh()

    @classmethod
    def restore(cls, name, rpc):
        import console_comparisons
        saved = console_comparisons.load(name)
        refs = [v for pair in saved['refs'] for v in pair]
        data = rpc(['_chat', 'comparisons', 'restore', saved['kind'], *refs])
        panel = cls(data['question'], rpc, kind=data['kind'], restored=data)
        panel.bookmark = name
        return panel

    def refresh(self):
        self.next_tick = None
        if self.phase != 'results' or not self.refs:
            return
        try:
            refs = [v for pair in self.refs for v in pair]
            self.replies = self.rpc(['_chat', 'compare', 'results', *refs])['replies']
            if any(row['running'] for row in self.replies):
                self.next_tick = time.monotonic() + .5
            self.note = self.problem
        except _ERRORS as exc:
            self.replies = []
            self.note = str(exc)

    def _assignment(self, index):
        if index in self.tasks:
            return self.tasks[index]
        slot = self.picks.index(index)
        return self.catalog['roles'][slot], self.catalog['tasks'][slot]

    def paste(self, text):
        # Pasted keys must never select a destination or authorize a send.
        if self.phase in ('task', 'followup'):
            self.note = self.draft.paste(text)

    def _edit(self, key):
        task = self.phase == 'task'
        if self.draft.context is not None:
            try:
                self.note = self.draft.context_key(key, self.rpc)
            except _ERRORS as exc:
                self.note = str(exc)
            return
        if key in _BACK:
            self.phase, self.draft, self.note = ('choose' if task else 'results'), None, ''
            if not task:
                self.refresh()
        elif key in _ENTER:
            try:
                if task:
                    role, work = (s.strip() for s in self.draft.fields)
                    validate(role, work)
                    self.tasks[self.index] = role, work
                    self.phase, self.draft = 'choose', None
                else:
                    question = self.draft.fields[0].strip()
                    _check_question(question)
                    self.frozen = [question, *(v for pair in self.refs for v in pair)]
                    self.followup = self.rpc(['_chat', 'team', 'followup-review', *self.frozen])
                    self.phase, self.scroll = 'followup-review', 0
                self.note = ''
            except _ERRORS as exc:
                self.note = str(exc)
        else:
            self.note = self.draft.key(key)

    def _remember(self):
        # Retain only the round's local navigation and identities. Re-read
        # replies on every switch, respecting removals and screen sharing.
        self.rounds[self.round] = (self.catalog, self.picks, self.question, self.refs,
                                   self.bookmark, self.combined, self.problem, self.index)

    def _switch(self, step):
        index = self.round + step
        if 0 <= index < len(self.rounds):
            self._remember()
            self.round, self.scroll, self.replies = index, 0, []
            (self.catalog, self.picks, self.question, self.refs,
             self.bookmark, self.combined, self.problem, self.index) = self.rounds[index]
            self.note = self.problem
            self.refresh()

    def _send(self):
        # Switch state before RPC. A lost acknowledgement is not evidence that
        # the request failed and must not leave the review open for another y.
        if self.phase == 'followup-review':
            self._remember()
            self.rounds.append(None)
            self.round += 1
            action, token = 'followup-send', self.followup['token']
            self.catalog = {k: self.followup[k] for k in ('options', 'roles')}
            self.picks = list(range(len(self.catalog['options'])))
            self.question = self.frozen[0]
            self.bookmark, self.combined = '', None
            self.draft = self.followup = None
        else:
            action, token = ('tasks-send' if self.tasks else 'send'), self.token
            if self.kind == 'team':
                self.catalog = dict(self.catalog, roles=[self._assignment(i)[0] for i in self.picks])
        self.phase = 'results'
        self.prompts = None
        self.index = self.scroll = 0
        self.refs, self.replies = [], []
        try:
            result = self.rpc(['_chat', self.kind, action, token, *self.frozen])
            self.refs = result['refs']
            self.problem = result.get('error', '')
        except _ERRORS as exc:
            self.problem = f'{exc} Check /agents before sending again.'
        self.note = self.problem
        self.refresh()

    def _save_key(self, key):
        import console_comparisons
        self.note = ''
        if key in _BACK:
            if self.phase == 'save':
                self.phase = 'name'
            else:
                self.phase = 'results'
                self.refresh()
            return
        try:
            if self.phase == 'save':
                if key == 'y':
                    self.phase = 'results'
                    refs = [v for pair in self.refs for v in pair]
                    self.rpc(['_chat', 'comparisons', 'restore', self.kind, *refs])
                    self.save()
                    self.bookmark = self.name
                    self.refresh()
            elif key in _ENTER:
                self.name = self.name.strip()
                self.save = console_comparisons.prepare(self.name, self.kind, self.refs)
                self.phase = 'save'
            elif key in (curses.KEY_BACKSPACE, '\x7f', '\b'):
                self.name = self.name[:-1]
            elif key == '\x15':
                self.name = ''
            elif isinstance(key, str) and key.isprintable() and len(self.name) < 48:
                self.name += key
        except _ERRORS as exc:
            self.phase = 'name'
            self.note = str(exc)

    def _merge(self):
        if self.combined:
            return self.combined
        self.sources = [v for pair in self.refs for v in pair]
        try:
            self.synthesis = self.rpc(['_chat', 'team', 'synthesis-review', *self.sources])
        except _ERRORS as exc:
            self.note = str(exc)
            return
        self.phase, self.scroll, self.note, self.next_tick = 'synthesis', 0, '', None

    def _confirm_merge(self):
        self.phase, self.scroll = 'results', 0
        review, self.synthesis = self.synthesis, None
        try:
            answer = self.rpc(['_chat', 'team', 'synthesize', review['token'], *self.sources])
            if answer['refs']:
                self.combined = answer['refs'][0][0]
                return self.combined
            self.note = answer['error']
        except _ERRORS as exc:
            self.note = f'{exc} Check /agents before sending again.'

    def collection(self):
        if self.phase in ('task', 'followup') and self.draft.context is not None:
            return self.draft.collection()
        if self.phase == 'results':
            rows = [Item(i, _label(self.catalog['options'][choice]),
                         self.catalog['roles'][i] if self.kind == 'team' else '')
                    for i, choice in enumerate(self.picks)]
            choices = [('Open chat', '\n'), ('Save', 's')]
            if self.kind == 'team':
                choices += [('Follow up', 'f'), ('Review synthesis', 'm')]
            return Collection('Replies', rows, self.index, lambda i: choices, 'sfm[]',
                              lambda i: setattr(self, 'index', i))
        if self.phase == 'choose':
            rows = [Item(i, _label(o), 'Selected' if i in self.picks else o['provider'])
                    for i, o in enumerate(self.catalog['options'])]

            def actions(i):
                options = [('Remove' if i in self.picks else 'Select', ' ')]
                if self.kind == 'team' and i in self.picks:
                    options.append(('Edit assignment', 'e'))
                return options + [('Review choices', '\n')]

            return Collection('Models', rows, self.index, actions, ' e',
                              lambda i: setattr(self, 'index', i))

    def key(self, key):
        if self.phase in ('task', 'followup'):
            return self._edit(key)
        if self.phase in ('name', 'save'):
            return self._save_key(key)
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP if self.phase == 'choose' else curses.KEY_PPAGE
            elif button & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN if self.phase == 'choose' else curses.KEY_NPAGE
            elif button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                for left, top, right, bottom, index in self.targets:
                    if left <= x < right and top <= y < bottom:
                        self.index = index
                        if button & curses.BUTTON1_DOUBLE_CLICKED:
                            return self.key(' ' if self.phase == 'choose' else '\n')
                        if self.phase == 'results':
                            self.scroll = 0
                        break
            return None if key == curses.KEY_MOUSE else self.key(key)
        if key in _BACK:
            if self.phase == 'followup-review':
                self.phase, self.followup = 'followup', None
                return
            if self.phase == 'synthesis':
                self.phase, self.synthesis, self.scroll = 'results', None, 0
                self.refresh()
                return
            if self.phase == 'review':
                self.phase, self.scroll = 'choose', 0
                return
            return 'back'
        if key in (curses.KEY_NPAGE, curses.KEY_PPAGE):
            self.scroll = max(0, self.scroll + (self.page if key == curses.KEY_NPAGE else -self.page))
            if self.phase == 'choose':
                self.index = min(len(self.catalog['options'])-1, self.scroll)
            return
        if self.phase in ('review', 'synthesis', 'followup-review'):
            if key == 'y' and self.phase == 'synthesis':
                return self._confirm_merge()
            if key == 'y':
                self._send()
            return
        if self.phase == 'results':
            if self.kind == 'team' and key in ('[', ']'):
                return self._switch(-1 if key == '[' else 1)
            if self.kind == 'team' and key == 'f':
                if self.round != len(self.rounds)-1:
                    self.note = 'Use ] to return to the latest round.'
                elif len(self.replies) != len(self.picks) or any(r['state'] != 'Completed' for r in self.replies):
                    self.note = 'A follow-up needs a completed answer from each member.'
                else:
                    self.phase, self.note, self.next_tick = 'followup', '', None
                    self.draft = Draft('Each member gets only their own previous reply.')
                return
            if key == 's':
                if self.bookmark:
                    self.note = 'Already saved as ' + self.bookmark
                elif (len(self.refs) != len(self.picks) or len(self.replies) != len(self.picks)
                      or any(row['state'] == 'Unavailable' for row in self.replies)):
                    self.note = 'Only a complete comparison can be saved.'
                else:
                    self.phase, self.note, self.name, self.next_tick = 'name', '', '', None
                return
            if key == 'm' and self.kind == 'team':
                return self._merge()
            if key == '\x12':
                self.refresh()
            elif key in _ENTER and self.replies and self.index < len(self.refs):
                if self.replies[self.index]['state'] != 'Unavailable':
                    return self.refs[self.index][0]
            count = len(self.picks)
        else:
            self.note = ''
            count = len(self.catalog['options'])
            if key == '\x12':
                try:
                    self.catalog = self.rpc(['_chat', self.kind, 'choices'])
                    self.picks.clear()
                    self.tasks.clear()
                    self.index = self.scroll = 0
                except _ERRORS as exc:
                    self.note = str(exc)
                return
            if key == 'e' and self.kind == 'team':
                if self.index not in self.picks:
                    self.note = 'Mark a model with Space first.'
                else:
                    self.phase = 'task'
                    self.draft = Draft(_label(self.catalog['options'][self.index]), self._assignment(self.index))
                return
            if key == ' ':
                if self.index in self.picks:
                    self.picks.remove(self.index)
                    self.tasks.pop(self.index, None)
                elif len(self.picks) == 3:
                    self.note = 'Choose at most three models.'
                else:
                    self.picks.append(self.index)
            elif key in _ENTER:
                self.frozen = [self.question]
                for i in self.picks:
                    self.frozen.append(str(i))
                    if self.tasks:
                        self.frozen.extend(self._assignment(i))
                try:
                    action = 'tasks-review' if self.tasks else 'review'
                    result = self.rpc(['_chat', self.kind, action, self.catalog['revision'], *self.frozen])
                except _ERRORS as exc:
                    self.note = str(exc)
                    return
                self.prompts = result.get('prompts')
                self.token = result['token']
                self.phase, self.scroll = 'review', 0
                return
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_LEFT, curses.KEY_RIGHT, '\t', curses.KEY_BTAB):
            self.index = (self.index + (1 if key in (curses.KEY_DOWN, curses.KEY_RIGHT, '\t') else -1)) % count
            if self.phase == 'results':
                self.scroll = 0

    def _review(self):
        if self.phase == 'synthesis':
            data = self.synthesis
            o = data['destination']
            yield 'title', 'Send all quoted replies to ' + _label(o)
            yield 'muted', o['provider'] + ' / ' + o['model'] + '   ·   ' + o.get('location', data['location'])
            if o.get('inference'):
                yield 'warning', 'New Safe Mode chat   ·   No tools or folders'
            else:
                yield 'warning', 'New Safe Mode chat and scratch folder   ·   Desktop MCP ' + ('on' if data['mcp'] else 'off')
            if not o.get('inference') and data.get('external'):
                yield 'warning', 'External MCP · ' + ', '.join(data['external'])
            if data.get('localOnly'):
                yield 'text', 'Review the complete message below.'
            else:
                yield 'text', 'This extra request may use your quota. Review the complete message below.'
            yield 'text', ''
            for line in data['prompt'].split('\n'):
                yield 'text', line
            return
        catalog = self.followup or self.catalog
        prompts = self.followup['prompts'] if self.followup else self.prompts
        if self.followup:
            yield 'accent', 'Each member gets only their own previous reply.'
        elif self.disclosure:
            yield 'warning', self.disclosure
        has_agents = False
        for slot, index in enumerate(self.picks):
            o = catalog['options'][slot if self.followup else index]
            yield 'title', _label(o)
            yield 'muted', o['provider'] + ' / ' + o['model'] + '   ·   ' + o.get('location', catalog['location'])
            if o.get('inference'):
                yield 'warning', 'Safe Mode   ·   No tools or folders'
            else:
                has_agents = True
            if prompts:
                for line in prompts[slot].split('\n'):
                    yield 'text', line
                yield 'text', ''
        yield 'text', ''
        if has_agents:
            yield 'warning', 'Agents in Safe Mode   ·   Desktop MCP ' + ('on' if catalog['mcp'] else 'off')
            if catalog.get('external'):
                yield 'warning', 'External MCP · ' + ', '.join(catalog['external'])
        if catalog.get('localOnly'):
            yield 'text', 'Each model gets a new chat on this device.'
        else:
            yield 'text', 'Each model gets a new chat. Online requests may use your quota.'
        if prompts:
            return
        yield 'text', ''
        yield 'accent', 'Question'
        for line in self.question.split('\n'):
            yield 'text', line

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        team = self.kind == 'team'
        title = {'choose': 'Choose a team' if team else 'Choose models',
                 'task': 'Assign task', 'followup': 'Team follow-up', 'followup-review': 'Review follow-up',
                 'review': 'Review team' if team else 'Review comparison',
                 'results': 'Team replies' if team else 'Compare replies',
                 'synthesis': 'Review synthesis', 'name': 'Save comparison', 'save': 'Save comparison'}[self.phase]
        put(0, 2, ('lumen  /  ' if w >= 34 else '') + title, 'title')
        if w >= 34:
            for i, letter in enumerate('lumen'):
                put(0, 2+i, letter, palette.ink(i/4))
        if self.phase == 'results' and w >= 48:
            completed = sum(row['state'] == 'Completed' for row in self.replies)
            progress = f'{completed}/{len(self.picks)} done'
            if self.next_tick:
                progress = '● Live   ' + progress
            put(0, w-width(progress)-3, progress, 'good' if self.next_tick else 'muted')
            if self.bookmark:
                name = clip('◆ ' + self.bookmark, w-width(progress)-36)
                put(0, 31, name, 'accent')
        put(1, 1, '─'*(w-3), 'rule')
        self.targets = []
        options = self.catalog['options']
        self.page = h-7
        if self.phase in ('task', 'followup'):
            return self.draft.draw(view, put, h, w, age, self.note)
        if self.phase in ('name', 'save'):
            return self._draw_save(view, put, h, w)
        if self.phase == 'choose':
            summary = f'{len(self.picks)} selected · Pick 2–3'
            if team and w >= 68:
                roles = [self._assignment(i)[0] for i in self.picks] or self.catalog['roles']
                summary += '    ' + '  →  '.join(roles)
            put(2, 2, summary, 'accent')
            put(3, 2, clip(' '.join(self.question.splitlines()), w-5), 'muted')
            self.scroll = max(0, self.index+1-self.page, min(self.index, self.scroll, len(options)-self.page))
            for y, i in enumerate(range(self.scroll, min(len(options), self.scroll+self.page)), 4):
                selected = i == self.index
                label = _label(options[i]) if w >= 40 else options[i]['label']
                marked = i in self.picks
                if marked and team:
                    label = self._assignment(i)[0] + ' · ' + label
                row = ('❯ ' if selected else '  ') + ('[x] ' if marked else '[ ] ') + label
                text = clip(row, w-5)
                tone = palette.selection(glow(age, .1)) if selected else 'good' if marked else 'text'
                put(y, 2, text + ' '*(w-5-width(text)), tone)
                self.targets.append((2, y, w-2, y+1, i))
            controls = 'Space Mark   Enter Review   ↑↓ Move   Esc Back'
            hint = 'e Edit assignment   Ctrl+R Refresh' if team else 'Ctrl+R Refresh   ·   Review before sending'
            if w < 51:
                controls = 'Space Mark  Enter Go'
                hint = 'e Edit task  Esc Back' if team else '↑↓ Move    Esc Back'
        elif self.phase in ('review', 'synthesis', 'followup-review'):
            rows = [(role, part) for role, line in self._review() for part in wrap(line, w-5, True)]
            self.page = h-6
            self.scroll = min(self.scroll, max(0, len(rows)-self.page))
            for y, (role, text) in enumerate(rows[self.scroll:self.scroll+self.page], 3):
                put(y, 2, text, role)
            controls = f'y  Send to {len(self.picks)} models   Esc  Edit selection'
            if self.phase == 'followup-review':
                controls = f'y  Send to {len(self.picks)} models   Esc  Edit follow-up'
            hint = 'PgUp/PgDn  Review the question and destinations'
            if w < 51:
                controls, hint = 'y Send    Esc Back', 'PgUp/PgDn Review'
            if self.phase == 'synthesis':
                controls = 'y  Send synthesis   Esc  Back' if w >= 38 else 'y Send    Esc Back'
                hint = 'PgUp/PgDn  Review the quoted replies'
            if len(rows) > self.page:
                put(2, 2, f'{self.scroll+1}–{self.scroll+self.page} of {len(rows)}', 'muted')
        else:
            self._results(put, h, w, options, palette, age)
            controls = '↑↓ Select   Enter Open   PgUp/PgDn Scroll   Esc Back'
            save = '◆ Saved' if self.bookmark else 's Save'
            merge = ('m Open synthesis' if self.combined else 'm Synthesize') if team else ''
            follow = 'f Follow up' if team else ''
            hint = '   '.join(filter(None, (save, follow, merge, 'Ctrl+R Refresh')))
            if width(hint) + 32 <= w:
                hint += '   /agents tracks live turns'
            if w < 59:
                controls = '↑↓ Pick   Enter Open'
                if team and w < 34:
                    hint = 'f Ask m Merge s Save'
                else:
                    hint = '  '.join(filter(None, (follow, merge, save, 'Esc Back')))
        review = self.phase in ('review', 'synthesis', 'followup-review')
        palette.rail(put, h-3, w, age, review)
        put(h-2, 2, controls, 'warning' if review else 'accent')
        put(h-1, 2, self.note or hint, 'warning' if self.note else 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()

    def _draw_save(self, view, put, h, w):
        saving = self.phase == 'save'
        put(2, 2, 'Bookmark name', 'title')
        name = self.name
        lines = []
        while width(name) > w-6:
            part = clip(name, w-6)
            lines.append(part)
            name = name[len(part):]
        lines.append(name)
        for y, part in enumerate(lines, 3):
            put(y, 2, ('❯ ' if y == 3 else '  ') + part, 'accent')
        desc = 'Save links to these conversations locally. No messages are copied.'
        for y, part in enumerate(wrap(desc, w-5), 3+len(lines)):
            if y < h-3:
                put(y, 2, part, 'muted')
        view.palette.rail(put, h-3, w, None, saving)
        put(h-2, 2, 'y Save   Esc Edit' if saving else 'Enter Review   Esc', 'warning' if saving else 'accent')
        put(h-1, 2, self.note or ('/comparisons open NAME' if saving else 'Up to 48 characters'), 'muted')
        if saving:
            view.screen.move(h-2, 1)
        else:
            view.screen.move(2+len(lines), 4+width(name))
        view.screen.refresh()

    def _results(self, put, h, w, options, palette, age):
        history = f'[ ] Round {self.round+1}/{len(self.rounds)}   ' if len(self.rounds) > 1 else ''
        put(2, 2, clip(history+' '.join(self.question.splitlines()), w-5), 'muted')
        stats = self.kind == 'team' and h >= 15
        start_row = 8 if stats else 7 if h >= 14 else 6
        self.page = h-3-start_row
        n = len(self.picks)
        columns = n if w >= 35*n else 1
        span = (w-2)//columns
        previous, self._columns = self._columns, {}
        longest = 0
        for col in range(columns):
            i = col if columns > 1 else self.index
            option = options[self.picks[i]]
            x = 2+span*col
            cells = span-3
            self.targets.append((x, 4, x+cells, h-3, i))
            if col:
                for y in range(4, h-3):
                    put(y, x-2, '│', 'rule')
            team = self.kind == 'team'
            label = self.catalog['roles'][i] if team else _label(option)
            if not team and width(label) + 6 > cells:
                label = option['label']
            name = ('❯ ' if self.index == i else '  ') + f'{i+1}/{n} ' + label
            text = clip(name, cells)
            put(4, x, text + ' '*(cells-width(text)), palette.selection(glow(age, .1)) if self.index == i else 'title')
            row = self.replies[i] if i < len(self.replies) else None
            state = row['state'] if row else 'Not started' if i > len(self.refs) else 'Check /agents'
            if team and width(text) + width(state) + 1 <= cells:
                put(4, x+cells-width(state), state, _TONES.get(state, 'warning'))
                provider = option['name'] + ' · ' + option['label']
                if width(provider) > cells:
                    provider = option['label']
                put(5, x, clip(provider, cells), 'muted')
            else:
                put(5, x, clip(state, cells), _TONES.get(state, 'warning'))
            if stats and row and 'chars' in row:
                elapsed = f"{row['elapsed']}s · " if row['running'] else ''
                chars, tools = row['chars'], row['tools']
                progress = elapsed + f"{chars} char{'s' if chars != 1 else ''} · {tools} tool{'s' if tools != 1 else ''}"
                put(6, x, clip(progress, cells), 'muted')
            for c in range(cells if start_row >= 7 else 0):
                f = (c + i*cells) / (cells*n-1)
                put(start_row-1, x+c, '━' if self.index == i else '─', palette.ink(f, glow(age, f)))
            if not row:
                continue
            key = (cells, row['text'], row.get('more'))
            lines = previous.get(key)
            if lines is None:
                lines = [part for line in row['text'].splitlines() for part in wrap(line, cells, True)]
                if row.get('more'):
                    lines.append('… Open for more')
            self._columns[key] = lines
            longest = max(longest, len(lines))
            start = min(self.scroll, max(0, len(lines)-self.page))
            for y, part in enumerate(lines[start:start+self.page], start_row):
                put(y, x, part, 'text')
        self.scroll = min(self.scroll, max(0, longest-self.page))
