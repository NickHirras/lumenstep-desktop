# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless UI integration tests for On-Device Gemma AI (`lumen-ai`, 0.9.0)."""
from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

import ai_engine
from actions_broker import ProviderRegistry
import dictation


class _FakeHTTPResponse(io.BytesIO):
    def __init__(self, data: bytes, headers: dict | None = None):
        super().__init__(data)
        self.headers = headers or {'Content-Length': str(len(data))}

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.close()
        return False


class AIEngineUnitTests(unittest.TestCase):
    def test_opt_in_default_and_private_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / 'lumenstep-ai.json'
            cfg = ai_engine.AIConfig.load(p, personal=True)
            self.assertFalse(cfg.enabled)
            self.assertEqual(cfg.model, 'gemma-4-e2b')
            self.assertTrue(cfg.dictation_polish)
            self.assertTrue(cfg.actions_enabled)
            self.assertTrue(cfg.quick_insert_write)
            self.assertTrue(cfg.inspect_summarize)

            cfg.enabled = True
            cfg.model = 'gemma-3-1b'
            cfg.quick_insert_write = False
            self.assertTrue(cfg.save(p, personal=True))
            self.assertEqual(p.stat().st_mode & 0o777, 0o600)

            reloaded = ai_engine.AIConfig.load(p, personal=True)
            self.assertTrue(reloaded.enabled)
            self.assertEqual(reloaded.model, 'gemma-3-1b')
            self.assertFalse(reloaded.quick_insert_write)

    def test_canonical_gemma4_catalog_and_vulkan_vram_routing(self):
        for key in ('gemma-4-e2b', 'gemma-4-e4b', 'gemma-3-1b'):
            meta = ai_engine.AI_MODEL_CATALOG[key]
            self.assertTrue(meta['url'].startswith('https://huggingface.co/ggml-org/'))
            self.assertRegex(meta['sha256'], r'^[0-9a-f]{64}$')
            self.assertGreater(meta['bytes'], 500_000_000)

        topo = {
            'has_vulkan': True,
            'discrete_idx': 1,    # RX 6500M (RADV NAVI24, 4 GB VRAM)
            'integrated_idx': 0,  # Radeon 680M (RADV REMBRANDT, unified RAM)
            'device_name': 'AMD Radeon RX 6500 (RADV NAVI24)',
        }
        # <= 3.4 GiB models (Gemma 4 E2B 2.65 GiB, Gemma 3 1B 0.75 GiB) target discrete GPU 1.
        self.assertEqual(
            ai_engine.select_vulkan_visible_devices(ai_engine.AI_MODEL_CATALOG['gemma-4-e2b']['bytes'], topo),
            '1',
        )
        self.assertEqual(
            ai_engine.select_vulkan_visible_devices(ai_engine.AI_MODEL_CATALOG['gemma-3-1b']['bytes'], topo),
            '1',
        )
        # > 3.4 GiB models (Gemma 4 E4B 4.28 GiB) route across unified + discrete so 4 GB VRAM never OOMs.
        self.assertEqual(
            ai_engine.select_vulkan_visible_devices(ai_engine.AI_MODEL_CATALOG['gemma-4-e4b']['bytes'], topo),
            '0,1',
        )

    def test_unix_socket_offline_command_never_exposes_ports_or_secrets(self):
        cmd = ai_engine.build_llama_server_command(
            '/usr/lib/lumenstep/opt/lumen/llama-server',
            '/home/user/.local/share/lumenstep/ai/gemma-4-E2B-it-Q4_0.gguf',
            '/run/user/1000/lumen-ai/engine.sock',
            use_gpu=True,
            threads=16,  # must be capped!
        )
        self.assertEqual(cmd[:3], ['nice', '-n', '15'])
        self.assertIn('--host', cmd)
        self.assertEqual(cmd[cmd.index('--host') + 1], '/run/user/1000/lumen-ai/engine.sock')
        self.assertNotIn('--port', cmd)
        self.assertNotIn('--api-key', cmd)
        self.assertIn('--offline', cmd)
        self.assertIn('--no-webui', cmd)
        self.assertEqual(cmd[cmd.index('--reasoning') + 1], 'off')
        self.assertEqual(cmd[cmd.index('--reasoning-budget') + 1], '0')
        self.assertEqual(cmd[cmd.index('--threads') + 1], '8')
        self.assertEqual(cmd[cmd.index('-ngl') + 1], '99')

    def test_model_installer_blocks_preview_offline_verifies_sha256_and_removes(self):
        with tempfile.TemporaryDirectory() as tmp:
            adir = Path(tmp) / 'ai'
            fake_bytes = b'gguf-gemma-test-weights-' * 64
            good_sha = hashlib.sha256(fake_bytes).hexdigest()

            preview = ai_engine.AIModelInstaller(ai_dir=adir, personal=False)
            self.assertFalse(preview.can_prepare())
            self.assertFalse(preview.start('gemma-4-e2b', sync=True))
            self.assertIn('Preview', preview.error)

            offline = ai_engine.AIModelInstaller(ai_dir=adir, personal=True)
            self.assertFalse(offline.start('gemma-4-e2b', offline=True, sync=True))
            self.assertIn('offline', offline.error.lower())

            # Bad SHA-256 must reject and leave zero files behind.
            bad_inst = ai_engine.AIModelInstaller(
                ai_dir=adir,
                personal=True,
                urlopen_fn=lambda req, timeout=30: _FakeHTTPResponse(b'corrupted-bytes'),
            )
            with mock.patch.dict(
                ai_engine.AI_MODEL_CATALOG,
                {
                    'gemma-4-e2b': {
                        **ai_engine.AI_MODEL_CATALOG['gemma-4-e2b'],
                        'sha256': good_sha,
                        'bytes': len(fake_bytes),
                    }
                },
            ):
                self.assertFalse(bad_inst.start('gemma-4-e2b', sync=True))
                self.assertIn('SHA-256', bad_inst.error)
                self.assertEqual(list(adir.glob('*')), [])

                events = []
                fake_act = mock.Mock()
                fake_act.report_progress.side_effect = lambda *a: events.append(('progress', a))
                fake_act.remove.side_effect = lambda: events.append(('remove', ()))

                good_inst = ai_engine.AIModelInstaller(
                    ai_dir=adir,
                    personal=True,
                    activities=fake_act,
                    urlopen_fn=lambda req, timeout=30: _FakeHTTPResponse(fake_bytes),
                )
                self.assertTrue(good_inst.start('gemma-4-e2b', sync=True))
                dest = adir / 'gemma-4-E2B-it-Q4_0.gguf'
                self.assertTrue(dest.is_file())
                self.assertEqual(dest.stat().st_mode & 0o777, 0o600)
                self.assertTrue(any(e[0] == 'progress' for e in events))
                self.assertEqual(events[-1][0], 'remove')

                ok, msg = good_inst.remove_model('gemma-4-e2b')
                self.assertTrue(ok, msg)
                self.assertFalse(dest.exists())

    def test_clean_model_output_strips_gemma4_thought_blocks_and_fences(self):
        raw = '<|thought>\nLet me fix the typos carefully.\n<turn|>```text\nWe received the shipment.\n```<turn|>'
        self.assertEqual(
            ai_engine.clean_model_output(raw, strip_fences=True),
            'We received the shipment.',
        )
        raw_think = '<think>internal reasoning</think>\n- Point one\n- Point two\x00'
        self.assertEqual(
            ai_engine.clean_model_output(raw_think, strip_fences=False),
            '- Point one\n- Point two',
        )

    def test_actions_registry_gates_local_gemma_providers_on_readiness(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'actions.json'
            reg = ProviderRegistry(config_path=cfg, providers_dir=Path(tmp) / 'empty')
            meta = {'protected': False, 'types': ['text', 'terminal_error'], 'count': 1, 'editable': True}

            off_ids = [m['id'] for m in reg.match(meta, local_ai_ready=False)]
            self.assertFalse(any(i.startswith('org.lumenstep.ai:') for i in off_ids))

            on_matches = reg.match(meta, local_ai_ready=True)
            on_ids = [m['id'] for m in on_matches]
            for expected in (
                'org.lumenstep.ai:proofread',
                'org.lumenstep.ai:concise',
                'org.lumenstep.ai:professional',
                'org.lumenstep.ai:bulletize',
                'org.lumenstep.ai:summarize',
                'org.lumenstep.ai:explain-error',
            ):
                self.assertIn(expected, on_ids)
            proof = next(m for m in on_matches if m['id'] == 'org.lumenstep.ai:proofread')
            self.assertEqual(proof['provider'], 'Gemma · On this device')
            self.assertFalse(proof['requires_review'])  # Local on-device, not online transfer!

            # Per-provider disable persists to 0600 config.
            reg.set_enabled('org.lumenstep.ai:concise', False)
            self.assertTrue(reg.save_config())
            reg2 = ProviderRegistry(config_path=cfg, providers_dir=Path(tmp) / 'empty')
            self.assertFalse(reg2.is_enabled('org.lumenstep.ai:concise'))
            ids2 = [m['id'] for m in reg2.match(meta, local_ai_ready=True)]
            self.assertNotIn('org.lumenstep.ai:concise', ids2)

    def test_dictation_polish_that_and_controller_lock_idle_teardown(self):
        kept, requested = dictation.extract_polish_request('we teh team will recieve teh parts tomorrow, polish that')
        self.assertTrue(requested)
        self.assertEqual(kept, 'we teh team will recieve teh parts tomorrow')
        # Dangling partial ", polish" or standalone "Polish" is held while streaming, while "buy nail polish" streams intact!
        dangling_kept, dangling_req = dictation.extract_polish_request('we teh team will recieve parts, polish', streaming=True)
        self.assertFalse(dangling_req)
        self.assertEqual(dangling_kept, 'we teh team will recieve parts')
        solo_kept, solo_req = dictation.extract_polish_request('Polish', streaming=True)
        self.assertFalse(solo_req)
        self.assertEqual(solo_kept, '')
        nail_kept, nail_req = dictation.extract_polish_request('buy nail polish', streaming=True)
        self.assertFalse(nail_req)
        self.assertEqual(nail_kept, 'buy nail polish')
        # accept_polished_dictation preserves line breaks and rejects chatbot preambles.
        self.assertEqual(
            dictation.accept_polished_dictation('Me and him was ready.\n', 'He and I were ready.'),
            'He and I were ready.\n',
        )
        self.assertEqual(
            dictation.accept_polished_dictation('Can you send the Q3 report?', 'Sure, here is the Q3 report!'),
            'Can you send the Q3 report?',
        )
        self.assertTrue(dictation._LEADING_SESSION_EDIT_RE.match('Polish that'))
        self.assertTrue(dictation._LEADING_SESSION_EDIT_RE.match(dictation._strip_fillers('um, clean that up').strip()))

        with tempfile.TemporaryDirectory() as tmp:
            rt = Path(tmp) / 'run'
            rt.mkdir(mode=0o700)
            pref = Path(tmp) / 'ai.json'
            with mock.patch.dict(os.environ, {'LUMEN_AI_TEST': '1'}):
                ctrl = ai_engine.AIEngineController(
                    runtime_dir=rt,
                    pref_path=pref,
                    ai_dir=Path(tmp) / 'ai',
                    personal=True,
                )
                try:
                    # Off by default -> run_task refuses.
                    with self.assertRaises(RuntimeError):
                        ctrl.run_task('proofread', 'teh quick brown fox')

                    ctrl.set_enabled(True)
                    self.assertTrue(ctrl.is_feature_ready('actions'))
                    self.assertEqual(
                        ctrl.run_task('proofread', 'teh team will recieve it.'),
                        'The team will receive it.',
                    )

                    # Lock file blocks execution and unloads warm worker immediately.
                    (rt / 'locked').write_text('1\n', encoding='utf-8')
                    ctrl.worker.stop = mock.Mock()
                    ctrl.worker.is_loaded = mock.Mock(return_value=True)
                    ctrl.check_health()
                    ctrl.worker.stop.assert_called_once()
                    with self.assertRaises(RuntimeError):
                        ctrl.run_task('summarize', 'Locked session text')
                finally:
                    ctrl.shutdown()


def _run_settings_ui(app: str, theme: str, out: str) -> None:
    class Driver:
        def __init__(self):
            self.mine, theirs = socket.socketpair()
            env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=out)
            self.process = subprocess.Popen(
                [app + '/LumenSettings', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
                stdin=theirs,
                env=env,
            )
            theirs.close()
            self.mine.settimeout(0.2)
            self.buffer = b''
            self.window = None

        def send(self, payload):
            self.mine.sendall(json.dumps(payload).encode() + b'\n')

        def messages(self, wait=0.7):
            found = []
            end = time.time() + wait
            while time.time() < end:
                try:
                    chunk = self.mine.recv(65536)
                except socket.timeout:
                    continue
                if not chunk:
                    raise AssertionError('Settings closed its channel unexpectedly')
                self.buffer += chunk
                while b'\n' in self.buffer:
                    line, self.buffer = self.buffer.split(b'\n', 1)
                    found.append(json.loads(line))
            return found

        def xdo(self, *args):
            return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

        def find(self):
            self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
            self.xdo('windowfocus', self.window, 'sleep', '.4')

        def key(self, name):
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.25)

        def type(self, text):
            self.xdo('type', '--delay', '35', '--clearmodifiers', text)
            time.sleep(0.25)

        def shot(self, name):
            time.sleep(0.45)
            subprocess.run(['import', '-window', self.window, f'{out}/{name}.png'], check=True)

        def appearance(self, mode):
            with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w', encoding='utf-8') as f:
                f.write(f'{mode} 4263EB 0\n')
            time.sleep(0.9)

    def sample_ai(**overrides):
        base = {
            'enabled': False,
            'model': 'gemma-4-e2b',
            'modelIndex': 0,
            'modelNames': list(ai_engine.AI_MODEL_LABELS),
            'dictationPolish': True,
            'actionsEnabled': True,
            'quickInsertWrite': True,
            'inspectSummarize': True,
            'engineLabel': 'llama.cpp (Vulkan) · Loaded',
            'engineKind': 'llama_vulkan',
            'engineLoaded': True,
            'modelReady': True,
            'selectedModelReady': True,
            'canPrepare': True,
            'downloading': False,
            'downloadProgress': 0.0,
            'modelStatus': 'Gemma 4 E2B is installed and ready offline.',
            'error': '',
            'note': '',
        }
        base.update(overrides)
        return base

    providers = [
        {'id': 'org.lumenstep.calendar:new-event', 'label': 'New Event…', 'provider': 'Calendar', 'location': 'local', 'is_ai': False, 'enabled': True},
        {'id': 'org.lumenstep.ai:proofread', 'label': 'Proofread & Fix Grammar…', 'provider': 'Gemma', 'location': 'local', 'is_ai': True, 'enabled': True},
        {'id': 'org.lumenstep.ai:summarize', 'label': 'Summarize Selection…', 'provider': 'Gemma', 'location': 'local', 'is_ai': True, 'enabled': True},
    ]

    def expect(msgs, key):
        for m in msgs:
            if m[0] == key:
                return m
        raise AssertionError(f'{key!r} not found in {msgs!r}')

    d = Driver()
    try:
        d.find()
        d.xdo('windowmove', d.window, '20', '20', 'windowsize', d.window, '920', '780', 'sleep', '.4')
        payload = lambda ai_st, **kw: dict(
            accounts=0, personal=1, seat=1, manager=0,
            ai=ai_st, actionsProviders=providers, note='', **kw,
        )

        # 1. Search "gemma" via Ctrl+F -> navigates to Actions & AI (page 17) and focuses Language model.
        d.appearance('light')
        d.send(payload(sample_ai(enabled=False, engineLoaded=False, engineLabel='llama.cpp (Vulkan)'), page=0))
        d.messages(0.4)
        d.key('ctrl+f')
        d.type('on-device ai')
        d.key('Return')
        time.sleep(0.4)
        assert Path(out, 'settings-page').read_text(encoding='utf-8').strip() == 'Actions & AI'

        # 2. Toggle Enable On-Device AI on with Space.
        d.key('space')
        msg = expect(d.messages(), 'ai.enabled')
        assert msg[1] == 1, msg

        d.send(payload(sample_ai(enabled=True), page=17))
        d.messages(0.3)
        d.shot('settings-ai-light')

        # 3. Dark mode & compact 320px verification.
        d.appearance('dark')
        d.shot('settings-ai-dark')
        d.xdo('windowsize', d.window, '320', '720', 'sleep', '.5')
        d.shot('settings-ai-compact-320')
    finally:
        d.mine.close()
        d.process.terminate()
        d.process.wait(timeout=5)
    print('Verified System Settings -> Actions & AI (Light, Dark, Ctrl+F search, toggle, compact 320px)')


def _run_apps_ui(build_dir: str, theme: str, out: str) -> None:
    def xdo(*args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def appearance(mode: str):
        with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w', encoding='utf-8') as f:
            f.write(f'{mode} 4263EB 0\n')
        time.sleep(0.5)

    # --- 1. LumenActions.app: On-Device Gemma review-before-replace ---
    appearance('light')
    my_pid = os.getpid()
    src_srv = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    src_srv.bind(f'\0lumen-actions-{my_pid}'.encode('ascii'))
    src_srv.listen(2)
    replaced_payloads: list[dict] = []

    def source_thread():
        conn, _ = src_srv.accept()
        with conn:
            conn.send(json.dumps({
                'protected': False,
                'types': ['text'],
                'count': 1,
                'editable': True,
                'revision': 7,
                'line_count': 1,
                'char_count': 27,
            }).encode('utf-8'))
            while True:
                raw = conn.recv(65536)
                if not raw:
                    break
                req = json.loads(raw.decode('utf-8'))
                if req.get('op') == 'peek':
                    conn.send(json.dumps({
                        'ok': True,
                        'text': 'teh team will recieve parts',
                        'revision': 7,
                    }).encode('utf-8'))
                elif req.get('op') == 'replace':
                    replaced_payloads.append(req)
                    conn.send(json.dumps({'ok': True}).encode('utf-8'))
                    break

    t = threading.Thread(target=source_thread, daemon=True)
    t.start()

    broker_end, app_end = socket.socketpair(type=socket.SOCK_STREAM)
    act_proc = subprocess.Popen(
        [f'{build_dir}/LumenActions.app/LumenActions', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
        stdin=app_end,
    )
    app_end.close()
    try:
        broker_end.sendall((json.dumps({
            'target_pid': my_pid,
            'app_name': 'Editor',
            'generation': 1,
            'width': 1440,
            'height': 900,
            'app_commands': [],
            'desktop_commands': [],
        }) + '\n').encode('utf-8'))
        broker_file = broker_end.makefile('rb')
        meta_msg = json.loads(broker_file.readline().decode('utf-8'))
        assert meta_msg['op'] == 'selection_meta'
        broker_end.sendall((json.dumps({
            'op': 'init_actions',
            'selection_actions': [{
                'id': 'org.lumenstep.ai:proofread',
                'group': 'Selection',
                'label': 'Proofread & Fix Grammar…',
                'provider': 'Gemma · On this device',
                'shortcut': '',
                'enabled': True,
                'disabled_reason': '',
                'checked': False,
                'destructive': False,
                'effect': 'edit',
                'location': 'local',
                'requires_review': False,
                'is_ai': True,
            }],
        }) + '\n').encode('utf-8'))

        win = xdo('search', '--sync', '--onlyvisible', '--name', '^Actions$').split()[0]
        xdo('windowfocus', win, 'sleep', '.3')
        xdo('key', '--clearmodifiers', 'Down')
        time.sleep(0.2)
        xdo('key', '--clearmodifiers', 'Return')

        inv = json.loads(broker_file.readline().decode('utf-8'))
        assert inv['op'] == 'invoke_selection' and inv['action_id'] == 'org.lumenstep.ai:proofread', inv
        broker_end.sendall((json.dumps({
            'op': 'review_generated',
            'title': 'Proofread & Fix Grammar · On this device',
            'body': 'The team will receive parts.',
            'can_replace': True,
            'revision': 7,
        }) + '\n').encode('utf-8'))
        time.sleep(0.55)
        subprocess.run(['import', '-window', win, f'{out}/actions-ai-review-light.png'], check=True)

        # Confirm Replace Selection via Tab -> Space on LMReview sheet:
        xdo('key', '--clearmodifiers', 'Tab')
        time.sleep(0.2)
        xdo('key', '--clearmodifiers', 'space')
        commit_req = json.loads(broker_file.readline().decode('utf-8'))
        assert commit_req['op'] == 'commit_edit', commit_req
        broker_end.sendall((json.dumps({'op': 'commit_ok', 'ok': True}) + '\n').encode('utf-8'))
        done_msg = json.loads(broker_file.readline().decode('utf-8'))
        assert done_msg['op'] == 'apply_done' and done_msg['ok'] is True, done_msg
        assert replaced_payloads and replaced_payloads[0]['text'] == 'The team will receive parts.'
    finally:
        src_srv.close()
        try:
            broker_file.close()
        except Exception:
            pass
        broker_end.close()
        if act_proc.poll() is None:
            act_proc.kill()
        act_proc.wait(timeout=3)
    print('Verified LumenActions.app On-Device Gemma review-before-replace handshake')

    # --- 2. LumenQuickInsert.app: Help Me Write (`? prompt`) caret insertion ---
    appearance('dark')
    qi_srv = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    qi_srv.bind(f'\0lumen-quick-insert-{my_pid}'.encode('ascii'))
    qi_srv.listen(2)
    inserted_chunks: list[str] = []

    def qi_target_thread():
        conn, _ = qi_srv.accept()
        with conn:
            conn.send(b'P001')
            data = conn.recv(65536)
            if data:
                inserted_chunks.append(data.decode('utf-8'))

    qt = threading.Thread(target=qi_target_thread, daemon=True)
    qt.start()

    qi_shell, qi_child = socket.socketpair(type=socket.SOCK_SEQPACKET)
    qi_proc = subprocess.Popen(
        [f'{build_dir}/LumenQuickInsert.app/LumenQuickInsert', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
        stdin=qi_child,
    )
    qi_child.close()
    try:
        qi_shell.send(json.dumps({
            'pid': my_pid,
            'width': 1440,
            'height': 900,
            'pictures_dir': out,
            'recents': [],
            'ai_write_ready': True,
        }).encode('utf-8'))
        qwin = xdo('search', '--sync', '--onlyvisible', '--name', '^Quick Insert$').split()[0]
        xdo('windowfocus', qwin, 'sleep', '.3')
        xdo('type', '--delay', '25', '--clearmodifiers', '? 3 bullet release checklist')
        time.sleep(0.3)
        xdo('key', '--clearmodifiers', 'Return')
        draft_req = json.loads(qi_shell.recv(8192).decode('utf-8'))
        assert draft_req['op'] == 'ai_draft' and 'release checklist' in draft_req['prompt'], draft_req
        drafted = '- Run unit and UI suites\n- Verify SHA-256 bundles\n- Tag signed release'
        qi_shell.send(json.dumps({
            'op': 'ai_draft_reply',
            'req_id': draft_req['req_id'],
            'ok': True,
            'text': drafted,
        }).encode('utf-8'))
        time.sleep(0.55)
        subprocess.run(['import', '-window', qwin, f'{out}/quick-insert-ai-dark.png'], check=True)
        xdo('key', '--clearmodifiers', 'Return')
        commit_msg = json.loads(qi_shell.recv(4096).decode('utf-8'))
        assert commit_msg['op'] == 'commit', commit_msg
        qi_shell.send(b'Y')
        qt.join(timeout=3.0)
        assert inserted_chunks == [drafted], inserted_chunks
    finally:
        qi_srv.close()
        qi_shell.close()
        if qi_proc.poll() is None:
            qi_proc.kill()
        qi_proc.wait(timeout=3)
    print('Verified LumenQuickInsert.app Help Me Write (? prompt) caret draft & insertion')

    # --- 3. LumenCapture.app: Inspect OCR Summarize & Original Text toggle ---
    appearance('light')
    cap_shell, cap_child = socket.socketpair()
    cap_proc = subprocess.Popen(
        [f'{build_dir}/LumenCapture.app/LumenCapture', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
        stdin=cap_child,
    )
    cap_child.close()
    try:
        cap_state = {
            'error': False,
            'checkingAudio': False,
            'mode': 'window',
            'kind': 'inspect',
            'pointer': True,
            'sound': True,
            'clipboard': True,
            'inspectAutoCopy': False,
            'clipboardAvailable': True,
            'tesseractAvailable': True,
            'zbarAvailable': True,
            'inspecting': False,
            'inspectSeq': 1,
            'inspectHasImage': True,
            'inspectAIReady': True,
            'inspectSummarizing': False,
            'inspectShowingSummary': False,
            'inspect': {
                'text': 'LumenStep runs quantized Gemma 4 models locally on Vulkan over a private UNIX socket.',
                'codes': [],
                'dominant_hex': '#4263EB',
                'width': 640,
                'height': 320,
                'summary': 'Recognized 1 line of text',
            },
            'deviceAudio': False,
            'micAudio': False,
            'webcam': False,
            'delay': 0,
            'picturesDir': '/tmp',
            'videosDir': '/tmp',
            'regionText': '',
            'hasRegion': False,
            'windows': ['Editor — Notes.md'],
            'windowIndex': 0,
            'outputs': ['Built-in Display (1440 × 900)'],
            'outputIndex': 0,
            'deviceAudioAvailable': False,
            'deviceAudioLabel': 'Default',
            'deviceAudioChoices': ['Default'],
            'deviceAudioIndex': 0,
            'deviceAudioChoicesAvailable': False,
            'micAudioAvailable': False,
            'micAudioLabel': 'Default',
            'micAudioChoices': ['Default'],
            'micAudioIndex': 0,
            'micAudioChoicesAvailable': False,
            'micMuted': False,
            'webcamAvailable': False,
            'webcamLabel': 'Default',
            'webcamChoices': ['Default'],
            'webcamIndex': 0,
            'webcamChoicesAvailable': False,
            'state': 'idle',
            'note': 'Recognized 1 line of text',
            'lastSaved': '',
        }
        cap_shell.sendall((json.dumps(cap_state) + '\n').encode('utf-8'))
        cwin = xdo('search', '--sync', '--onlyvisible', '--name', '^Screenshots & Recording$').split()[0]
        xdo('windowfocus', cwin, 'sleep', '.45')
        subprocess.run(['import', '-window', cwin, f'{out}/capture-inspect-ai-light.png'], check=True)

        # Publish summarized state and capture Original Text toggle state.
        cap_state['inspectSeq'] = 2
        cap_state['inspectShowingSummary'] = True
        cap_state['inspect']['text'] = '- Summary: Quantized Gemma 4 runs locally on Vulkan over a private UNIX socket.'
        cap_state['note'] = 'Summarized on this device · Click Original Text to restore.'
        cap_shell.sendall((json.dumps(cap_state) + '\n').encode('utf-8'))
        time.sleep(0.45)
        subprocess.run(['import', '-window', cwin, f'{out}/capture-inspect-summary-light.png'], check=True)
    finally:
        cap_shell.close()
        if cap_proc.poll() is None:
            cap_proc.kill()
        cap_proc.wait(timeout=3)
    print('Verified LumenCapture.app Inspect Summarize & Original Text states')


def main(argv: list[str]) -> int:
    mode = argv[1] if len(argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(AIEngineUnitTests)
        result = unittest.TextTestRunner(verbosity=2).run(suite)
        return 0 if result.wasSuccessful() else 1
    if mode == 'settings':
        _run_settings_ui(argv[2], argv[3], argv[4])
        return 0
    if mode == 'apps':
        _run_apps_ui(argv[2], argv[3], argv[4])
        return 0
    raise SystemExit(f'Unknown test mode: {mode}')


if __name__ == '__main__':
    raise SystemExit(main(sys.argv))
