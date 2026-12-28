# SPDX-License-Identifier: GPL-2.0-or-later
"""A made-up snapd on a private Unix socket. No real snaps, network or authorization."""
from http.server import BaseHTTPRequestHandler
import json
from pathlib import Path
from socketserver import ThreadingUnixStreamServer, UnixStreamServer
import subprocess
import sys
import tempfile
from threading import Thread
import time
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

if __package__:
    from . import snap_provider as provider
else:
    import snap_provider as provider


def release(revision, confinement='strict'):
    return dict(version='1.' + revision, revision=revision, confinement=confinement, size=3000000)


def app(revision='2'):
    return dict(release(revision), id='fixedId', name='lens', title='Lens', type='app',
                status='available', channel='stable', summary='Develop photos',
                publisher=dict(id='a', username='test', validation='verified'),
                categories=[dict(name='art-and-design')], **{'common-ids': ['org.example.Lens']},
                media=[dict(type='icon', url='https://example.org/icon'),
                       dict(type='screenshot', url='file:///tmp/secret'),
                       dict(type='screenshot', url='https://example.org/screenshot')])


def installed(revision='1', channel='latest/stable'):
    return dict(app(revision), status='active', **{'tracking-channel': channel},
                apps=[{'desktop-file': '/var/lib/snapd/desktop/applications/lens_lens.desktop'}])


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, result, status=200):
        self.send_response(status)
        self.end_headers()
        body = (dict(type='async', change='42') if status == 202 else
                dict(type='sync' if status == 200 else 'error', result=result))
        self.wfile.write(json.dumps(body).encode())

    def do_GET(self):
        state = self.server
        state.gets.append((self.path, self.headers.get('X-Allow-Interaction')))
        if self.path.startswith('/v2/snaps'):
            self.reply(state.local)
        elif self.path == '/v2/changes?select=in-progress&for=lens':
            self.reply(state.running)
        elif self.path == '/v2/changes/42':
            if state.drop_poll:
                state.drop_poll = False
                return
            change = state.polls.pop(0)
            if change['ready'] and change['status'] == 'Done' and state.commit:
                state.commit()
            self.reply(change)
        elif self.path == '/v2/connections?select=all&snap=lens':
            self.reply(dict(plugs=state.plugs))
        elif self.path == '/v2/find?select=refresh':
            self.reply(state.updates)
        elif self.path.startswith('/v2/find?'):
            if state.offline:
                self.reply(dict(kind='dns-failure'), 400)
            elif self.path == '/v2/find?name=lens':
                self.reply([dict(state.remote, channels=state.channels)])
            else:
                self.reply([state.remote, dict(app(), type='kernel'), dict(app(), status='priced')])
        else:
            self.reply({}, 404)

    def prepare(self, body):
        return True

    def do_POST(self):
        state = self.server
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        state.posts.append((self.path, self.headers.get('X-Allow-Interaction'), body))
        if state.drop_post or not self.prepare(body):
            return
        if state.deny:
            self.reply(dict(kind='auth-cancelled'), 403)
        else:
            self.reply(None, 202)


def initialize(s):
    s.gets, s.posts, s.running, s.local, s.plugs, s.updates = [], [], [], [], [], []
    s.offline = s.deny = s.drop_poll = s.drop_post = False
    s.remote, s.commit = app(), None
    s.channels = {'latest/beta': release('3', 'classic'), 'latest/stable': release('2')}
    s.polls = changes()


def changes():
    return [dict(id='42', ready=False, status='Doing',
                 tasks=[dict(kind='download-snap', status='Doing', progress=dict(done=5, total=10))]),
            dict(id='42', ready=True, status='Done')]


class Demo(Handler):
    """The native Store uses its ordinary socket and worker in the UI test."""
    def peer_uid(self):
        import socket
        import struct
        credentials = self.connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED,
                                                struct.calcsize('iII'))
        return struct.unpack('iII', credentials)[1]

    def do_GET(self):
        if self.server.sudo:
            print('GET', f'uid={self.peer_uid()}', self.path, flush=True)
        query = parse_qs(urlsplit(self.path).query).get('q', [''])[0].lower()
        if query == 'slow':
            time.sleep(3)
        if self.path == '/v2/changes/42' and (Path.home() / 'lost-snap').exists():
            self.reply(dict(id='different'))
            return
        # Keep reporting an active download until the second app is queued.
        if self.path == '/v2/changes/42' and (Path.home() / 'hold-snap').exists():
            self.reply(self.server.polls[0])
            return
        try:
            if query not in 'lens':
                self.reply([])
            else:
                super().do_GET()
        except BrokenPipeError:
            pass  # Store stopped an obsolete search

    def prepare(self, body):
        s = self.server
        interaction = self.headers.get('X-Allow-Interaction')
        payload = json.dumps(body, sort_keys=True, separators=(',', ':'))
        if s.sudo:
            uid = self.peer_uid()
            print('POST', f'uid={uid}', f'interaction={interaction}', self.path, payload, flush=True)
            allowed = uid == 0 and interaction is None
        else:
            print('POST', self.path, payload, flush=True)
            allowed = interaction == 'true'
        if not allowed:
            self.reply({}, 403)
            return False
        action = body['action']
        if self.path == '/v2/snaps/lens' and action == 'remove':
            s.commit = s.local.clear
        elif self.path == '/v2/snaps/lens' and action in ('install', 'refresh'):
            entry = installed(body['revision'], body['channel'])
            entry.update(publisher=s.remote['publisher'], media=[], apps=[dict(name='lens')],
                         confinement=s.channels[body['channel']]['confinement'])
            s.commit = lambda: setattr(s, 'local', [entry])
        elif self.path == '/v2/interfaces' and action in ('connect', 'disconnect'):
            links = [dict(snap='snapd', slot='camera')] if action == 'connect' else []
            s.commit = lambda: s.plugs[0].update(connections=links)
        else:
            self.reply({}, 400)
            return False
        s.polls = changes()
        if action == 'install':
            # Keep a download in progress through close and reopen.
            s.polls = s.polls[:1] * 5 + s.polls[1:]
        return True


def serve(sudo=False):
    if not Path('/run/.containerenv').is_file():
        raise SystemExit('The Store UI fixture requires a disposable Podman container.')
    # bind() refuses an existing socket. Never unlink an existing service.
    with ThreadingUnixStreamServer('/run/snapd.socket', Demo) as state:
        initialize(state)
        state.sudo = sudo
        state.remote.update(media=[], description='Develop photos and make prints.')
        state.remote['publisher'].update({'display-name': 'Test Studio'})
        state.plugs = [dict(snap='lens', plug='camera', interface='camera')]
        Path('/run/snapd.socket').chmod(0o666)
        state.serve_forever()


class SnapProvider(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        path = str(Path(self.tmp.name) / 'test.socket')
        self.enterContext(patch.object(provider, '_SOCKET', path))
        self.enterContext(patch.object(provider.time, 'sleep', return_value=None))
        self.daemon = s = UnixStreamServer(path, Handler)
        initialize(s)
        self.events = []
        thread = Thread(target=s.serve_forever, args=(.01,), daemon=True)
        thread.start()
        self.addCleanup(s.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(s.shutdown)

    def call(self, op, **kw):
        return provider.handle(dict(provider='snap', op=op, **kw),
                               lambda *progress: self.events.append(progress))

    def install(self, **kw):
        item = self.call('search', query='lens')['items'][0]
        request = dict(item=item, action='install', **kw)
        return dict(request, plan=self.call('review', **request)['plan'])

    def test_local_catalog_never_calls_store_or_exposes_support_snaps(self):
        self.daemon.local = [installed(), dict(installed(), name='base', type='base'),
                             dict(installed(), name='theme', apps=[])]
        item, = self.call('catalog')['items']
        self.assertEqual(item['desktop'], 'lens_lens.desktop')
        self.assertEqual(item['installedVersion'], '1.1')
        self.assertEqual(self.daemon.gets, [('/v2/snaps', None)])
        self.assertFalse(self.daemon.posts)

    def test_featured_encoded_search_metadata_and_detail(self):
        self.call('search')
        item, = self.call('search', query='lens ++ &name=other')['items']
        self.assertIn(('/v2/find?category=featured', None), self.daemon.gets)
        self.assertIn(('/v2/find?q=lens+%2B%2B+%26name%3Dother', None), self.daemon.gets)
        self.assertTrue(item['verified'])
        self.assertEqual(item['category'], 'Graphics')
        self.assertEqual(item['commonId'], 'org.example.Lens')
        self.assertEqual(item['screenshots'], ['https://example.org/screenshot'])
        detail, = self.call('detail', item=item)['items']
        self.assertEqual(detail['channels'], ['latest/stable', 'latest/beta'])
        self.assertEqual(detail['channel'], 'latest/stable')
        self.assertEqual(detail['releases']['latest/beta']['version'], '1.3')
        self.assertIn('Full access', detail['releases']['latest/beta']['permissions'])
        self.daemon.remote['publisher']['validation'] = 'starred'
        changed, = self.call('detail', item=item)['items']
        self.assertFalse(changed['verified'])
        self.assertFalse(self.daemon.posts)

    def test_classic_needs_review_and_post_tracks_pinned_revision(self):
        request = self.install(channel='latest/beta')
        body = request['plan']['body']
        for text in ('Full access', 'test release', '1.3', 'everyone', 'password', '3 MB'):
            self.assertIn(text, body)
        self.assertFalse(self.daemon.posts)
        self.daemon.commit = lambda: setattr(self.daemon, 'local', [
            dict(installed('3', 'latest/beta'), confinement='classic')])
        self.daemon.drop_poll = True
        answer = self.call('apply', **request)
        self.assertIn('installed', answer['message'])
        self.assertEqual(self.daemon.posts, [('/v2/snaps/lens', 'true',
            dict(action='install', channel='latest/beta', revision='3', classic=True))])
        self.assertTrue(all(interaction is None for _, interaction in self.daemon.gets))
        self.assertIn(('Downloading…', .5), self.events)
        self.assertEqual(self.events[-1][1], 1)

    def test_worker_round_trip_preserves_the_plan_and_clears_interrupted_state(self):
        # Use the installed worker's actual JSON protocol. Only the test
        # process can substitute a socket, never an environment variable.
        boot = ('import sys; sys.path.insert(0, sys.argv[1]); import snap_provider, providers; '
                'snap_provider._SOCKET = sys.argv[2]; providers.main()')

        def worker(op, **values):
            output = subprocess.run(
                [sys.executable, '-IB', '-c', boot, str(Path(__file__).resolve().parent),
                 provider._SOCKET],
                input=json.dumps(dict(provider='snap', op=op, **values)), text=True,
                env={'HOME': self.tmp.name}, timeout=6, check=True, capture_output=True)
            return [json.loads(line) for line in output.stdout.splitlines()]

        item, = worker('search', query='lens')[-1]['items']
        request = dict(action='install', item=item)
        plan = worker('review', **request)[-1]['plan']
        self.daemon.polls = [dict(id='42', ready=True, status='Done')]
        self.daemon.commit = lambda: setattr(self.daemon, 'local', [installed('2')])
        replies = worker('apply', plan=plan, **request)
        self.assertIn('progress', replies[0])
        self.assertIn('Waiting for permission…', [event.get('progress') for event in replies])
        self.assertIn('message', replies[-1])
        self.assertNotIn('interrupted', worker('catalog')[-1])
        self.assertEqual(len(self.daemon.posts), 1)

    def test_unapproved_or_changed_plan_never_posts(self):
        request = self.install()
        tampered = dict(request['plan'], payload={'action': 'remove'})
        self.assertIn('error', self.call('apply', **dict(request, plan=tampered)))
        self.daemon.channels['latest/stable'] = release('4')
        self.assertIn('error', self.call('apply', **request))
        self.daemon.channels['latest/stable'] = release('2')
        self.daemon.remote['id'] = 'replacement'
        self.assertIn('error', self.call('apply', **request))
        self.assertFalse(self.daemon.posts)

    def test_channel_change_rechecks_previous_channel_and_ignores_unknown_releases(self):
        self.daemon.local = [installed()]
        self.daemon.channels['latest/edge'] = release('5', 'devmode')
        item, = self.call('catalog')['items']
        detail, = self.call('detail', item=item)['items']
        self.assertNotIn('latest/edge', detail['channels'])
        request = dict(item=detail, action='update', channel='latest/beta')
        plan = self.call('review', **request)['plan']
        self.assertIn('latest/stable → latest/beta', plan['body'])
        self.assertEqual(plan['payload']['action'], 'refresh')
        self.daemon.local = [installed(channel='latest/candidate')]
        self.assertIn('error', self.call('apply', plan=plan, **request))
        self.assertFalse(self.daemon.posts)

    def test_error_changes_are_never_announced_as_success(self):
        self.daemon.polls = [dict(id='42', ready=True, status='Error', err='internal message')]
        answer = self.call('apply', **self.install())
        self.assertIn('error', answer)
        self.assertNotIn('internal message', answer['error'])
        self.assertEqual(len(self.daemon.posts), 1)
        self.assertNotIn(1, [fraction for _, fraction in self.events])

    def test_lost_ack_never_resubmits_and_no_false_success(self):
        self.daemon.drop_post = True
        result = self.call('apply', **self.install())
        self.assertIn('confirm', result['error'])
        self.assertTrue(result['uncertain'])
        self.assertEqual(len(self.daemon.posts), 1)
        self.daemon.drop_post = False
        self.assertIn('confirm', self.call('apply', **self.install())['error'])
        self.assertEqual(len(self.daemon.posts), 2)

    def test_refused_permission_and_busy_recovery(self):
        request = self.install()
        self.daemon.running = [dict(id='41')]
        self.assertIn('already', self.call('apply', **request)['error'])
        self.assertFalse(self.daemon.posts)
        self.daemon.running = []
        self.daemon.deny = True
        self.assertIn('Nothing was changed', self.call('apply', **request)['error'])
        self.assertFalse(self.daemon.local)

    def test_update_uses_real_candidate_and_honors_hold(self):
        self.daemon.local = [installed()]
        self.daemon.updates = [app('4')]
        item, = self.call('updates')['items']
        self.assertTrue(item['upgradable'])
        request = dict(action='update', item=item)
        plan = self.call('review', **request)['plan']
        self.assertEqual(plan['payload'], dict(action='refresh', revision='4', channel='latest/stable'))
        self.daemon.local[0]['hold'] = '2099-01-01'
        held, = self.call('updates')['items']
        self.assertFalse(held['upgradable'])
        self.assertEqual(held['version'], held['installedVersion'])
        self.assertIn('error', self.call('apply', plan=plan, **request))
        self.assertFalse(self.daemon.posts)
        del self.daemon.local[0]['hold']
        self.daemon.commit = lambda: setattr(self.daemon, 'local', [installed('4')])
        self.assertIn('updated', self.call('apply', plan=plan, **request)['message'])

    def test_automatic_refresh_finishes_while_the_online_check_runs(self):
        self.daemon.local, self.daemon.updates = [installed()], [app('4')]
        item, = self.call('updates')['items']
        request = dict(action='update', item=item)
        plan = self.call('review', **request)['plan']
        original = provider._call

        def refresh(path, *args):
            result = original(path, *args)
            if path == 'find?select=refresh':
                self.daemon.local = [installed('5')]
            return result

        with patch.object(provider, '_call', refresh):
            self.assertIn('error', self.call('apply', plan=plan, **request))
        self.assertFalse(self.daemon.posts)

    def test_offline_removal_reviews_actual_revision_and_never_purges(self):
        self.daemon.local = [installed()]
        self.daemon.offline = True
        item, = self.call('catalog')['items']
        detail = self.call('detail', item=item)
        self.assertIn('message', detail)
        self.assertEqual(detail['items'][0]['installedRevision'], '1')
        request = dict(action='remove', item=item)
        plan = self.call('review', **request)['plan']
        self.daemon.local = [installed('4')]
        self.assertIn('error', self.call('apply', plan=plan, **request))
        self.assertFalse(self.daemon.posts)
        self.daemon.local = [installed()]
        self.daemon.commit = self.daemon.local.clear
        self.assertIn('removed', self.call('apply', plan=plan, **request)['message'])
        self.assertEqual(self.daemon.posts, [('/v2/snaps/lens', 'true', dict(action='remove'))])

    def test_permissions_only_for_known_system_interfaces_and_verified_afterward(self):
        self.daemon.local = [installed()]
        target = dict(snap='lens', plug='mic', interface='audio-record')
        self.daemon.plugs = [target, dict(snap='lens', plug='admin', interface='snapd-control'),
                             dict(snap='other', plug='camera', interface='camera')]
        item, = self.call('catalog')['items']
        detail, = self.call('detail', item=item)['items']
        access, = detail['access']
        self.assertEqual((access['label'], access['id'], access['connected']), ('Microphone', 'mic', False))
        self.assertIn('error', self.call('review', item=item, action='connect', permission='admin'))
        request = dict(item=item, action='connect', permission='mic')
        plan = self.call('review', **request)['plan']
        self.daemon.commit = lambda: target.update(connections=[dict(snap='snapd', slot='audio-record')])
        self.assertIn('message', self.call('apply', plan=plan, **request))
        self.assertEqual(self.daemon.posts, [('/v2/interfaces', 'true', dict(action='connect',
            plugs=[dict(snap='lens', plug='mic')], slots=[dict(snap='', slot='audio-record')]))])
        request['action'] = 'disconnect'
        plan = self.call('review', **request)['plan']
        self.assertEqual(plan['payload']['slots'], [dict(snap='snapd', slot='audio-record')])
        target['connections'][0]['snap'] = 'other'
        self.assertIn('error', self.call('apply', plan=plan, **request))
        self.assertEqual(len(self.daemon.posts), 1)

    def test_unavailable_service_and_bad_target(self):
        item = dict(id='../system', name='../system', provider='snap')
        self.assertIn('error', self.call('review', action='remove', item=item))
        self.assertFalse(self.daemon.gets)
        with patch.object(provider, '_SOCKET', str(Path(self.tmp.name) / 'missing')):
            self.assertEqual(self.call('catalog')['error'], provider._UNAVAILABLE)


if __name__ == '__main__':
    if sys.argv[1:] in (['--serve'], ['--serve-sudo']):
        serve(sudo=sys.argv[1] == '--serve-sudo')
    else:
        unittest.main()
