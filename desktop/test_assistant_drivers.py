# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, protocol driver, session broker, and headless Wayland tests for LumenAssistant."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import assistant_drivers
from assistant_drivers import (
    BUILTIN_PROVIDERS,
    BaseTurnHandle,
    TurnCallbacks,
    TurnRequest,
    build_acp_command,
    build_claude_command,
    build_codex_command,
    build_grok_command,
    probe_provider_status,
    run_acp_turn,
    run_claude_turn,
    run_codex_turn,
    run_fixture_turn,
)
from assistant_broker import AssistantBroker, starter_prompts_for_thread
from lumen_mcp import MCPController


class AssistantDriversUnitTests(unittest.TestCase):
    def setUp(self):
        # This unit suite has no GLib main loop. Use the controller's headless
        # socket listener even when PyGObject is installed in the test image.
        self.enterContext(patch('lumen_mcp.GLib', None))
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name)
        self.home = self.base / 'home'
        self.bin_dir = self.home / '.local/bin'
        self.runtime = self.base / 'run'
        for d in (self.home, self.bin_dir, self.runtime):
            d.mkdir(parents=True, exist_ok=True)
        os.chmod(self.runtime, 0o700)

    def tearDown(self):
        self._tmp.cleanup()

    def _make_fake_cli(self, name: str, script_body: str) -> Path:
        p = self.bin_dir / name
        p.write_text('#!/usr/bin/env python3\n' + script_body, encoding='utf-8')
        p.chmod(0o755)
        return p

    def test_probe_provider_status_zero_api_keys(self):
        env = {'HOME': str(self.home), 'PATH': f'{self.bin_dir}:/usr/bin:/bin'}
        claude_spec = next(s for s in BUILTIN_PROVIDERS if s['id'] == 'claude')

        # 1. Missing binary -> not_installed + install hint
        st0 = probe_provider_status(claude_spec, home=self.home, env=env)
        self.assertFalse(st0['installed'])
        self.assertEqual(st0['authState'], 'not_installed')
        self.assertIn('claude.ai/install.sh', st0['installHint'])

        # 2. Installed binary without credentials -> needs_login
        self._make_fake_cli('claude', 'import sys\nif "--version" in sys.argv: print("2.1.353 (Claude Code)")\n')
        st1 = probe_provider_status(claude_spec, home=self.home, env=env)
        self.assertTrue(st1['installed'])
        self.assertEqual(st1['authState'], 'needs_login')
        self.assertIn('2.1.353', st1['version'])

        # 3. Official CLI credentials file exists -> signed_in (without reading token contents)
        cred = self.home / '.claude/.credentials.json'
        cred.parent.mkdir(parents=True, exist_ok=True)
        cred.write_text('{}', encoding='utf-8')
        st2 = probe_provider_status(claude_spec, home=self.home, env=env)
        self.assertEqual(st2['authState'], 'signed_in')
        self.assertEqual(st2['statusLabel'], 'Connected')
        self.assertTrue(len(st2['models']) >= 2)
        self.assertIn('Default:', st2['summarySubtitle'])

        # 4. Antigravity supports both keyring (`agy login --status`) and file token, never `~/.gemini` dir alone
        agy_spec = next(s for s in BUILTIN_PROVIDERS if s['id'] == 'antigravity')
        self._make_fake_cli(
            'agy',
            'import sys\n'
            'if "--version" in sys.argv: print("1.6.1")\n'
            'elif "login" in sys.argv and "--status" in sys.argv:\n'
            '    import pathlib, os\n'
            '    if (pathlib.Path(os.environ["HOME"]) / ".keyring-ok").exists():\n'
            '        print("Signed in as test@example.com (Google OAuth)."); sys.exit(0)\n'
            '    print("Error: not signed in", file=sys.stderr); sys.exit(1)\n'
            'elif "models" in sys.argv:\n'
            '    print("gemini-4-neon-high\\tGemini Neon (High)\\ngemini-4-neon-low\\tGemini Neon (Low)\\ngemini-pro-orchestrator-neon\\tOrchestrator (Neon)")\n',
        )
        (self.home / '.gemini').mkdir(parents=True, exist_ok=True)
        st_agy_unauth = probe_provider_status(agy_spec, home=self.home, env=env)
        self.assertEqual(st_agy_unauth['authState'], 'needs_login')

        (self.home / '.keyring-ok').write_text('1', encoding='utf-8')
        assistant_drivers._AGY_MODELS_CACHE.clear()
        st_agy_keyring = probe_provider_status(agy_spec, home=self.home, env=env)
        self.assertEqual(st_agy_keyring['authState'], 'signed_in')
        self.assertEqual([m['id'] for m in st_agy_keyring['models']], ['gemini-4-neon', 'gemini-pro-orchestrator-neon'])
        self.assertEqual(st_agy_keyring['models'][0]['efforts'], ['low', 'high'])
        self.assertEqual(st_agy_keyring['models'][1]['efforts'], [])

        # 5. Claude model family grouping & descending version order + tool display cleaner
        (self.home / '.claude.json').write_text(
            json.dumps({
                'additionalModelCostsCache': {
                    'claude-opus-4-7': {}, 'claude-opus-5-5': {}, 'claude-opus-4-8': {}, 'claude-opus-5': {},
                    'claude-fable-5-2': {}, 'claude-sonnet-4-6': {}, 'claude-sonnet-5-5': {}, 'claude-haiku-5-5': {},
                }
            }),
            encoding='utf-8',
        )
        st_cl = probe_provider_status(claude_spec, home=self.home, env=env)
        groups = [m['group'] for m in st_cl['models']]
        self.assertEqual(groups, sorted(groups, key=lambda g: ['Opus', 'Fable', 'Sonnet', 'Haiku'].index(g)))
        opus_ids = [m['id'] for m in st_cl['models'] if m['group'] == 'Opus']
        self.assertEqual(opus_ids, ['claude-opus-5-5', 'claude-opus-5'])
        self.assertEqual(
            assistant_drivers.clean_tool_display_name('mcp__lumenstep__screen_inspect_ocr'),
            'lumen-mcp · screen_inspect_ocr',
        )

    def test_command_builders_safe_vs_full_access(self):
        req_safe = TurnRequest(
            prompt='Summarize notes',
            cwd=str(self.home / 'LumenStep/Assistant/t1'),
            attached_folders=[str(self.home / 'Work')],
            full_access=False,
            mcp_command='/usr/bin/lumen-mcp',
            mcp_session_token='tok-123',
            remote_session_id='sess-abc',
            model='claude-fable-5-2',
            effort='xhigh',
        )
        c_safe = build_claude_command('/bin/claude', req_safe, '/tmp/mcp.json')
        self.assertIn('--mcp-config', c_safe)
        self.assertIn('--permission-prompt-tool', c_safe)
        self.assertIn('mcp__lumenstep__request_permission', c_safe)
        self.assertNotIn('--dangerously-skip-permissions', c_safe)
        self.assertIn('--add-dir', c_safe)
        self.assertIn('--resume', c_safe)
        self.assertIn('claude-fable-5-2', c_safe)
        self.assertIn('xhigh', c_safe)

        a_safe = build_acp_command('/bin/agy', req_safe, is_agy=True)
        self.assertEqual(a_safe[:3], ['/bin/agy', 'acp', '--stdio'])
        self.assertNotIn('--dangerously-skip-permissions', a_safe)

        cx_cmd = build_codex_command('/bin/codex', req_safe)
        self.assertEqual(cx_cmd[:2], ['/bin/codex', 'app-server'])
        self.assertTrue(any('mcp_servers.lumenstep.command=' in x for x in cx_cmd))

        g_safe = build_grok_command('/bin/grok', req_safe)
        self.assertIn('--permission-mode', g_safe)
        self.assertNotIn('--always-approve', g_safe)

        # Full Access ("YOLO") flags
        req_full = TurnRequest(
            prompt='Deploy',
            cwd=str(self.home),
            attached_folders=[str(self.home)],
            full_access=True,
            mcp_command='/usr/bin/lumen-mcp',
        )
        c_full = build_claude_command('/bin/claude', req_full, '/tmp/mcp.json')
        self.assertIn('--dangerously-skip-permissions', c_full)
        self.assertNotIn('--permission-prompt-tool', c_full)

        a_full = build_acp_command('/bin/agy', req_full, is_agy=True)
        self.assertIn('--dangerously-skip-permissions', a_full)

        g_full = build_grok_command('/bin/grok', req_full)
        self.assertIn('--always-approve', g_full)

    def test_claude_stream_and_acp_jsonrpc_runners(self):
        fake_claude = self._make_fake_cli(
            'mock-claude',
            '''import json, sys
_ = sys.stdin.readline()
print(json.dumps({"type": "system", "session_id": "cl-99"}), flush=True)
print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "tu1", "name": "mcp__lumenstep__desktop_list_windows", "input": {}}]}}), flush=True)
print(json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "tu1", "is_error": False}]}}), flush=True)
print(json.dumps({"type": "stream_event", "event": {"delta": {"type": "text_delta", "text": "Hello from "}}}), flush=True)
print(json.dumps({"type": "stream_event", "event": {"delta": {"type": "text_delta", "text": "Claude!"}}}), flush=True)
''',
        )
        deltas, tools, sids = [], [], []
        cb = TurnCallbacks(
            on_text_delta=deltas.append,
            on_tool_event=lambda tid, lbl, st, det: tools.append((tid, lbl, st)),
            on_remote_session=sids.append,
        )
        req = TurnRequest(prompt='Hi', cwd=str(self.home), mcp_command='/usr/bin/lumen-mcp')
        out = run_claude_turn(str(fake_claude), req, cb, BaseTurnHandle(), self.runtime)
        self.assertEqual(out, 'Hello from Claude!')
        self.assertEqual(sids, ['cl-99'])
        self.assertTrue(any(st == 'running' for _, _, st in tools))
        self.assertTrue(any(st == 'done' for _, _, st in tools))

        # Mock ACP JSON-RPC 2.0 agent with session/request_permission handshake
        fake_acp = self._make_fake_cli(
            'mock-acp',
            '''import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1}}), flush=True)
    elif method == "session/new":
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "acp-sess-1"}}), flush=True)
    elif method == "session/prompt":
        print(json.dumps({"jsonrpc": "2.0", "id": 500, "method": "session/request_permission", "params": {
            "title": "Run tool?",
            "options": [{"optionId": "allow", "kind": "allow_once"}, {"optionId": "deny", "kind": "reject_once"},
                        {"optionId": "forever", "kind": "allow_always"}, {"optionId": "never", "kind": "reject_always"}]
        }}), flush=True)
        perm_reply = json.loads(sys.stdin.readline())
        chosen = perm_reply.get("result", {}).get("outcome", {}).get("optionId")
        print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": f"ACP outcome={chosen}"}}
        }}), flush=True)
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
        break
''',
        )
        acp_deltas = []
        acp_perms = []
        cb_acp = TurnCallbacks(
            on_text_delta=acp_deltas.append,
            on_permission_request=lambda title, det, tool: (acp_perms.append(title) or True),
        )
        acp_out = run_acp_turn(str(fake_acp), req, cb_acp, BaseTurnHandle(), is_agy=False)
        self.assertEqual(acp_out, 'ACP outcome=allow')
        self.assertEqual(acp_perms, ['Run tool?'])
        for callback in (None, lambda *_: False):
            denied = run_acp_turn(str(fake_acp), req, TurnCallbacks(on_permission_request=callback),
                                  BaseTurnHandle(), is_agy=False)
            self.assertEqual(denied, 'ACP outcome=deny')

    def test_no_acp_permission_without_an_unambiguous_one_time_choice(self):
        req = TurnRequest(prompt='Help', cwd=str(self.home))
        grant = dict(kind='allow_once', optionId='grant')
        for options in ([], [dict(kind='allow_always', optionId='always')],
                        [grant, dict(kind='reject_once', optionId='grant')], [grant, None]):
            for decision in (False, True):
                cb = TurnCallbacks(on_permission_request=lambda *_: decision)
                self.assertEqual(assistant_drivers._acp_permission(options, req, cb, 'Action?', {}),
                                 {'outcome': 'cancelled'})

    def test_codex_approval_requires_a_decision_in_safe_mode(self):
        req = TurnRequest(prompt='Help', cwd=str(self.home))
        agent = self._make_fake_cli('codex', '''import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    if 'id' not in msg:
        continue
    print(json.dumps(dict(id=msg['id'], result=dict(id='new'))), flush=True)
    if msg['method'] == 'turn/start':
        print(json.dumps(dict(id=500, method='item/commandExecution/requestApproval',
                              params=dict(command='echo hello'))), flush=True)
        answer = json.loads(sys.stdin.readline())['result']['decision']
        print(json.dumps(dict(method='item/agentMessage/delta', params=dict(delta=answer))), flush=True)
        print(json.dumps(dict(method='turn/completed', params=dict(turn=dict(status='completed')))), flush=True)
        break
''')
        for callback, expected in ((None, 'decline'), (lambda *_: False, 'decline'), (lambda *_: True, 'accept')):
            cb = TurnCallbacks(on_permission_request=callback)
            self.assertEqual(assistant_drivers.run_codex_turn(str(agent), req, cb, BaseTurnHandle()), expected)

    def test_cli_failure_after_text_is_not_a_completed_reply(self):
        req = TurnRequest(prompt='Help', cwd=str(self.home))
        claude = self._make_fake_cli('claude', '''import sys
sys.stdin.readline()
print('{"type":"result","api_error":"no_credential","is_error":true,"result":"Not logged in"}')
''')
        with self.assertRaisesRegex(RuntimeError, 'Sign in'):
            run_claude_turn(str(claude), req, TurnCallbacks(), BaseTurnHandle(), self.runtime)
        grok = self._make_fake_cli('grok', '''import sys
print('{"text":"Partial"}')
sys.exit(1)
''')
        with self.assertRaisesRegex(RuntimeError, 'Grok exited'):
            assistant_drivers.run_grok_turn(str(grok), req, TurnCallbacks(), BaseTurnHandle())

    def test_failed_codex_turn_and_unexpected_exit(self):
        req = TurnRequest(prompt='Help', cwd=str(self.home))
        for mode in ('disconnect', 'failed'):
            fake = self._make_fake_cli(mode, '''import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    if "id" not in msg:
        continue
    print(json.dumps(dict(id=msg["id"], result=dict(id="new"))), flush=True)
    if msg["method"] == "turn/start":
        print('{"method":"item/agentMessage/delta","params":{"delta":"Partial"}}', flush=True)
        if sys.argv[0].endswith("failed"):
            print('{"method":"turn/completed","params":{"turn":{"status":"failed"}}}', flush=True)
        break
''')
            with self.subTest(mode=mode), self.assertRaisesRegex(RuntimeError, 'Codex'):
                assistant_drivers.run_codex_turn(str(fake), req, TurnCallbacks(), BaseTurnHandle())

    def test_acp_cannot_fall_back_to_an_unreviewed_model(self):
        agent = self._make_fake_cli('acp', '''import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    reply = dict(id=msg["id"])
    if msg["method"] == "session/set_model":
        reply["error"] = {"message":"Unavailable model"}
    else:
        reply["result"] = {"sessionId":"example"}
    if msg["method"] == "session/prompt":
        open("sent", "w").close()
    print(json.dumps(reply), flush=True)
''')
        req = TurnRequest(prompt='Private', cwd=str(self.home), model='chosen')
        with self.assertRaisesRegex(RuntimeError, 'Unavailable model'):
            run_acp_turn(str(agent), req, TurnCallbacks(), BaseTurnHandle())
        self.assertFalse((self.home/'sent').exists())

    def test_broker_threads_mcp_roundtrip_approvals_and_lock(self):
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.home)
        os.environ['LUMEN_RUN'] = str(self.runtime)
        os.environ['XDG_RUNTIME_DIR'] = str(self.runtime)
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        try:
            class DummyDesktop:
                pass

            desk = DummyDesktop()
            desk.mcp = MCPController(
                desk,
                runtime_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-mcp.json',
                home_dir=self.home,
                personal=True,
            )
            broker = AssistantBroker(
                desk,
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-assistant.json',
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=True,
            )
            desk.assistant = broker
            try:
                self.assertEqual(len(broker.threads), 1)
                tid = broker.threads[0]['id']

                # Configure fixture agent to invoke real lumen-mcp calendar_save_event (Tier 3 -> requires inline approval!)
                (self.runtime / 'lumen-assistant-test.json').write_text(
                    json.dumps(
                        {
                            'mcp_calls': [
                                {
                                    'name': 'calendar_save_event',
                                    'arguments': {
                                        'title': 'Sprint Sync',
                                        'date': '2026-12-26',
                                        'time': '10:00',
                                    },
                                }
                            ],
                            'reply': 'Saved Sprint Sync to Calendar.',
                            'append_tool_output': True,
                        }
                    ),
                    encoding='utf-8',
                )

                broker.send_prompt(tid, 'Schedule Sprint Sync on Dec 26 at 10am')
                # Submitting in Assistant auto-enables Desktop MCP
                self.assertTrue(desk.mcp.config.enabled)

                # Wait for inline Tier-3 approval pause
                deadline = time.monotonic() + 6.0
                pending = None
                while time.monotonic() < deadline:
                    t = broker._find_thread_locked(tid)
                    if t and isinstance(t.get('pending_approval'), dict):
                        pending = t['pending_approval']
                        break
                    time.sleep(0.04)
                self.assertIsNotNone(pending, 'Expected Tier-3 calendar_save_event to pause for inline approval')

                # Approve once -> turn finishes and writes .ics event
                self.assertTrue(broker.resolve_approval(tid, pending['id'], 'allow_once'))
                while time.monotonic() < deadline:
                    t = broker._find_thread_locked(tid)
                    if t and not t.get('running'):
                        break
                    time.sleep(0.04)

                t_final = broker._find_thread_locked(tid)
                self.assertFalse(t_final['running'])
                last_msg = t_final['messages'][-1]
                self.assertIn('Saved Sprint Sync', last_msg['text'])
                self.assertEqual(last_msg['tools'][0]['state'], 'done')

                # Threads file persisted with 0600 permissions
                self.assertTrue(broker.threads_path.is_file())
                self.assertEqual(stat.S_IMODE(os.stat(broker.threads_path).st_mode), 0o600)

                # Transient per-thread Full Access resets to Safe Mode on screen lock
                t_final['mode'] = 'full_access'
                broker.on_lock()
                self.assertEqual(t_final['mode'], 'safe')
            finally:
                broker.shutdown()
                desk.mcp.shutdown()
        finally:
            os.environ.clear()
            os.environ.update(orig_env)

    def test_context_starters_ask_question_and_outcomes_broker(self):
        # 1. Pure deterministic context-aware starter prompts
        s_default = starter_prompts_for_thread({'attachments': [], 'attached_folders': []}, home_dir=self.home)
        self.assertEqual(s_default[0], 'Summarize my open Editor notes')

        s_err = starter_prompts_for_thread(
            {'attachments': [{'kind': 'terminal_error', 'title': 'Selected Error', 'text': 'Segfault'}], 'attached_folders': []},
            home_dir=self.home,
        )
        self.assertIn('root cause', s_err[0])

        s_ocr = starter_prompts_for_thread(
            {'attachments': [{'kind': 'ocr', 'title': 'Screen Inspect OCR', 'text': 'Invoice 42'}], 'attached_folders': []},
            home_dir=self.home,
        )
        self.assertIn('screen capture', s_ocr[0])

        proj = self.home / 'Work/lumenstep'
        proj.mkdir(parents=True, exist_ok=True)
        s_proj = starter_prompts_for_thread({'attachments': [], 'attached_folders': [str(proj)]}, home_dir=self.home)
        self.assertTrue(all('lumenstep' in p for p in s_proj))

        s_watch = starter_prompts_for_thread(
            {'attachments': [], 'attached_folders': []},
            ['org.lumenstep.tv', 'LumenFiles'],
            home_dir=self.home,
        )
        self.assertTrue(any('Watch' in p for p in s_watch))
        self.assertTrue(any('Files' in p for p in s_watch))

        # 2. Live broker `ask_question` pause/answer & verified `outcomes` deduplication + missing-file revalidation
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.home)
        os.environ['LUMEN_RUN'] = str(self.runtime)
        os.environ['XDG_RUNTIME_DIR'] = str(self.runtime)
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        try:
            class DummyDesktop:
                def __init__(self):
                    self.opened = []

                def open(self, app_name, args=None):
                    self.opened.append((app_name, list(args or ())))

            desk = DummyDesktop()
            desk.mcp = MCPController(
                desk,
                runtime_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-mcp.json',
                home_dir=self.home,
                personal=True,
            )
            broker = AssistantBroker(
                desk,
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-assistant.json',
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=True,
            )
            desk.assistant = broker
            try:
                tid = broker.threads[0]['id']
                broker._dispatch_ui_op({'op': 'attach_folder', 'thread_id': tid, 'path': str(proj)})
                out_md = proj / 'Summary.md'

                (self.runtime / 'lumen-assistant-test.json').write_text(
                    json.dumps(
                        {
                            'mcp_calls': [
                                {
                                    'name': 'ask_question',
                                    'arguments': {
                                        'question': 'Which output format should I generate?',
                                        'options': ['(Recommended) Markdown Summary', 'Plain Text Checklist'],
                                    },
                                },
                                {
                                    'name': 'files_write_text',
                                    'arguments': {'path': str(out_md), 'content': '# Summary\nDone.\n'},
                                },
                                {
                                    'name': 'files_write_text',
                                    'arguments': {'path': str(out_md), 'content': '# Summary\nUpdated.\n'},
                                },
                            ],
                            'reply': 'Wrote Summary.md.',
                            'append_tool_output': True,
                        }
                    ),
                    encoding='utf-8',
                )
                broker.send_prompt(tid, 'Write a project summary')

                # Wait for ask_question inline pause
                deadline = time.monotonic() + 6.0
                pending_q = None
                while time.monotonic() < deadline:
                    t = broker._find_thread_locked(tid)
                    if t and isinstance(t.get('pending_question'), dict):
                        pending_q = t['pending_question']
                        break
                    time.sleep(0.04)
                self.assertIsNotNone(pending_q, 'Expected ask_question to pause turn with pending_question')
                self.assertIn('Needs answer', broker._find_thread_locked(tid)['status'])

                # Answer with custom composer text, then approve Tier-3 write for thread
                self.assertTrue(
                    broker.resolve_question(tid, pending_q['id'], custom_text='Concise bullet points')
                )
                while time.monotonic() < deadline:
                    t = broker._find_thread_locked(tid)
                    if t and isinstance(t.get('pending_approval'), dict):
                        broker.resolve_approval(tid, t['pending_approval']['id'], 'allow_thread')
                    if t and not t.get('running'):
                        break
                    time.sleep(0.04)

                t_done = broker._find_thread_locked(tid)
                self.assertFalse(t_done['running'])
                last_msg = t_done['messages'][-1]
                self.assertIn('Concise bullet points', last_msg['text'])

                # Two writes to Summary.md deduplicate to 2 distinct chips (Reveal + Open in Editor), not 4
                outcomes = last_msg.get('outcomes', [])
                self.assertEqual([o['action'] for o in outcomes], ['reveal_file', 'open_editor'])

                # Activating open_editor while file exists opens Editor
                act_ok = broker.activate_outcome(tid, outcomes[1])
                self.assertTrue(act_ok['ok'])
                self.assertEqual(desk.opened[-1], ('Editor', [str(out_md)]))

                # Deleting the file causes revalidation to decline cleanly and explain inline
                out_md.unlink()
                act_missing = broker.activate_outcome(tid, outcomes[1])
                self.assertFalse(act_missing['ok'])
                self.assertIn('Summary.md', broker._find_thread_locked(tid)['status'])
            finally:
                broker.shutdown()
                desk.mcp.shutdown()
        finally:
            os.environ.clear()
            os.environ.update(orig_env)

    @staticmethod
    def _make_minimal_png(width: int = 640, height: int = 360) -> bytes:
        import struct
        import zlib

        def chunk(tag: bytes, data: bytes) -> bytes:
            crc = zlib.crc32(tag + data) & 0xFFFFFFFF
            return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', crc)

        ihdr = struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
        raw_row = b'\x00' + (b'\x42\x63\xeb' * width)
        idat = zlib.compress(raw_row * min(height, 4))
        return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', idat) + chunk(b'IEND', b'')

    def test_stage_inspect_image_permissions_removal_and_empty_prompt_send(self):
        png_bytes = self._make_minimal_png(640, 360)
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.home)
        os.environ['LUMEN_RUN'] = str(self.runtime)
        os.environ['XDG_RUNTIME_DIR'] = str(self.runtime)
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        try:
            class DummyDesktop:
                pass

            # 1. Non-personal Preview mode stages under $XDG_RUNTIME_DIR/lumen-assistant-preview/ with 0600
            preview_broker = AssistantBroker(
                DummyDesktop(),
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-assistant.json',
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=False,
            )
            try:
                p_staged = preview_broker.stage_inspect_attachment(
                    png_bytes=png_bytes,
                    ocr_text='',
                    open_ui=False,
                )
                p_att = p_staged['attachment']
                p_img = Path(p_att['image_path'])
                self.assertTrue(p_img.is_file())
                self.assertIn(self.runtime / 'lumen-assistant-preview', p_img.parents)
                self.assertEqual(stat.S_IMODE(p_img.lstat().st_mode), 0o600)
                self.assertEqual(preview_broker.active_turn_count(), 0)
                # Removing via UI op `removeAttachment` unlinks the scratch PNG
                preview_broker._dispatch_ui_op({
                    'op': 'removeAttachment',
                    'thread_id': p_staged['thread_id'],
                    'attachment_id': p_att['id'],
                })
                self.assertFalse(p_img.exists())
            finally:
                preview_broker.shutdown()

            # 2. Personal mode stages under ~/LumenStep/Assistant/<tid>/inspect-<tok>.png with 0600
            desk = DummyDesktop()
            desk.mcp = MCPController(
                desk,
                runtime_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-mcp.json',
                home_dir=self.home,
                personal=True,
            )
            broker = AssistantBroker(
                desk,
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-assistant.json',
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=True,
            )
            desk.assistant = broker
            try:
                # Stage #1 and verify removal + unlink cleanup (and safety guard for non-scratch files)
                res1 = broker.stage_inspect_attachment(png_bytes=png_bytes, ocr_text='', open_ui=False)
                tid = res1['thread_id']
                att1 = res1['attachment']
                img1 = Path(att1['image_path'])
                self.assertEqual(att1['kind'], 'image')
                self.assertEqual(att1['title'], 'Screen Inspect (640×360)')
                self.assertEqual((att1['width'], att1['height']), (640, 360))
                self.assertEqual(att1['size_bytes'], len(png_bytes))
                self.assertEqual(img1.parent, self.home / 'LumenStep/Assistant' / tid)
                self.assertEqual(stat.S_IMODE(img1.lstat().st_mode), 0o600)

                # Image-only empty-thread starters adapt deterministically
                starters = starter_prompts_for_thread(broker._find_thread_locked(tid), home_dir=self.home)
                self.assertTrue(any('Markdown table' in s for s in starters), starters)

                self.assertTrue(broker.removeAttachment(tid, attachment_id=att1['id']))
                self.assertFalse(img1.exists())
                self.assertEqual(broker._find_thread_locked(tid)['attachments'], [])

                # Guard: tampered attachment pointing outside scratch is never unlinked
                outside = self.home / 'outside-photo.png'
                outside.write_bytes(png_bytes)
                broker._find_thread_locked(tid)['attachments'] = [
                    {'id': 'att-ext', 'kind': 'image', 'image_path': str(outside)}
                ]
                self.assertTrue(broker.remove_attachment(tid, attachment_id='att-ext'))
                self.assertTrue(outside.is_file())

                # Stage #2 and submit with an EMPTY prompt text box (image-only vision submission!)
                res2 = broker.stage_inspect_attachment(png_bytes=png_bytes, ocr_text='', open_ui=False)
                img2 = Path(res2['attachment']['image_path'])
                (self.runtime / 'lumen-assistant-test.json').unlink(missing_ok=True)
                broker.send_prompt(tid, '')

                deadline = time.monotonic() + 6.0
                while time.monotonic() < deadline:
                    t = broker._find_thread_locked(tid)
                    if t and not t.get('running'):
                        break
                    time.sleep(0.03)

                t_done = broker._find_thread_locked(tid)
                self.assertFalse(t_done['running'])
                self.assertTrue(img2.is_file(), 'Submitted scratch image must remain readable for the turn')
                self.assertEqual(t_done['title'], 'Screen Inspect (640×360)')
                reply_txt = t_done['messages'][-1]['text']
                self.assertIn(f'[Received 1 image: {img2.name} (640×360)]', reply_txt)
                self.assertIn(f'<attached_image path="{img2}" width="640" height="360">', reply_txt)
            finally:
                broker.shutdown()
                desk.mcp.shutdown()
        finally:
            os.environ.clear()
            os.environ.update(orig_env)

    def test_turn_request_image_paths_across_cli_drivers(self):
        img_path = self.home / 'inspect-sample.png'
        img_path.write_bytes(self._make_minimal_png(640, 360))
        req = TurnRequest(
            prompt='Turn this chart into a Markdown table',
            cwd=str(self.home),
            mcp_command='/usr/bin/lumen-mcp',
            image_paths=[str(img_path)],
        )

        # 1. Grok command builder embeds <attached_image ...>
        grok_cmd = build_grok_command('/bin/grok', req)
        grok_prompt = grok_cmd[grok_cmd.index('-p') + 1]
        self.assertIn(f'<attached_image path="{img_path}" width="640" height="360">', grok_prompt)
        self.assertIn('Turn this chart into a Markdown table', grok_prompt)

        # 2. FixtureAgentDriver deterministically reports [Received 1 image: ...]
        fx_out = run_fixture_turn(req, TurnCallbacks(), BaseTurnHandle(), self.runtime)
        self.assertIn('[Received 1 image: inspect-sample.png (640×360)]', fx_out)

        # 3. Codex app-server receives both <attached_image> in text AND native localImage input item
        codex_capture = self.base / 'codex-turn.json'
        fake_codex = self._make_fake_cli(
            'mock-codex',
            f'''import json, pathlib, sys
for line in sys.stdin:
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{}}}}), flush=True)
    elif method == "thread/start":
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"thread": {{"id": "cx-1"}}}}}}), flush=True)
    elif method == "turn/start":
        pathlib.Path({str(codex_capture)!r}).write_text(json.dumps(msg.get("params", {{}})), encoding="utf-8")
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{}}}}), flush=True)
        print(json.dumps({{"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {{"delta": "Codex saw chart"}}}}), flush=True)
        print(json.dumps({{"jsonrpc": "2.0", "method": "turn/completed", "params": {{}}}}), flush=True)
        break
''',
        )
        cx_out = run_codex_turn(str(fake_codex), req, TurnCallbacks(), BaseTurnHandle())
        self.assertEqual(cx_out, 'Codex saw chart')
        cx_params = json.loads(codex_capture.read_text(encoding='utf-8'))
        self.assertEqual(cx_params['input'][1], {'type': 'localImage', 'path': str(img_path)})
        self.assertIn(f'<attached_image path="{img_path}" width="640" height="360">', cx_params['input'][0]['text'])

        # 4. Claude stream-json receives native base64 image block + <attached_image> text block
        claude_capture = self.base / 'claude-turn.json'
        fake_claude = self._make_fake_cli(
            'mock-claude-img',
            f'''import json, pathlib, sys
raw = sys.stdin.readline()
pathlib.Path({str(claude_capture)!r}).write_text(raw, encoding="utf-8")
print(json.dumps({{"type": "result", "result": "Claude saw chart"}}), flush=True)
''',
        )
        cl_out = run_claude_turn(str(fake_claude), req, TurnCallbacks(), BaseTurnHandle(), self.runtime)
        self.assertEqual(cl_out, 'Claude saw chart')
        cl_msg = json.loads(claude_capture.read_text(encoding='utf-8'))
        cl_blocks = cl_msg['message']['content']
        self.assertEqual(cl_blocks[0]['type'], 'image')
        self.assertEqual(cl_blocks[0]['source']['media_type'], 'image/png')
        self.assertIn(f'<attached_image path="{img_path}" width="640" height="360">', cl_blocks[1]['text'])

        # 5. ACP session/prompt receives <attached_image> (and native image block when advertised)
        acp_capture = self.base / 'acp-turn.json'
        fake_acp = self._make_fake_cli(
            'mock-acp-img',
            f'''import json, pathlib, sys
for line in sys.stdin:
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"protocolVersion": 1, "agentCapabilities": {{"promptCapabilities": {{"image": True}}}}}}}}), flush=True)
    elif method == "session/new":
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"sessionId": "acp-img-1"}}}}), flush=True)
    elif method == "session/prompt":
        pathlib.Path({str(acp_capture)!r}).write_text(json.dumps(msg.get("params", {{}})), encoding="utf-8")
        print(json.dumps({{"jsonrpc": "2.0", "method": "session/update", "params": {{"update": {{"sessionUpdate": "agent_message_chunk", "content": {{"type": "text", "text": "ACP saw chart"}}}}}}}}), flush=True)
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"stopReason": "end_turn"}}}}), flush=True)
        break
''',
        )
        acp_out = run_acp_turn(str(fake_acp), req, TurnCallbacks(), BaseTurnHandle(), is_agy=False)
        self.assertEqual(acp_out, 'ACP saw chart')
        acp_params = json.loads(acp_capture.read_text(encoding='utf-8'))
        self.assertEqual(acp_params['prompt'][0]['type'], 'image')
        self.assertEqual(acp_params['prompt'][0]['mimeType'], 'image/png')
        self.assertIn(f'<attached_image path="{img_path}" width="640" height="360">', acp_params['prompt'][1]['text'])

    def test_external_mcp_validation_import_scope_and_preview_suppression(self):
        fake_gh = self._make_fake_cli('fake-github-mcp', 'print("ok")\n')
        orig_env = os.environ.copy()
        os.environ['HOME'] = str(self.home)
        os.environ['PATH'] = f'{self.bin_dir}:/usr/bin:/bin'
        os.environ['LUMEN_RUN'] = str(self.runtime)
        os.environ['XDG_RUNTIME_DIR'] = str(self.runtime)
        os.environ['LUMEN_ASSISTANT_TEST'] = '1'
        try:
            class DummyDesktop:
                pass

            pref_file = self.home / '.config/lumenstep-assistant.json'

            # 1. Preview mode (`personal=False`): memory-only config, never runs external MCP servers
            preview_broker = AssistantBroker(
                DummyDesktop(),
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=pref_file,
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=False,
            )
            try:
                preview_broker.add_external_mcp_server('GitHub', str(fake_gh), '--stdio')
                self.assertFalse(pref_file.exists(), 'Preview sessions must never write assistant config to disk')
                self.assertEqual(preview_broker.active_external_mcp_servers(), [])
                p_scope = preview_broker.console_chat(preview_broker.threads[0]['id'])
                self.assertEqual(p_scope['external_mcp_count'], 0)
                self.assertEqual(p_scope['external_mcp_names'], [])
                p_tid = preview_broker.threads[0]['id']
                (self.runtime / 'lumen-assistant-fixture-turn.json').unlink(missing_ok=True)
                preview_broker.send_prompt(p_tid, 'Hello from Preview')
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline and preview_broker._find_thread_locked(p_tid)['running']:
                    time.sleep(0.03)
                self.assertNotIn('[External MCP:', preview_broker._find_thread_locked(p_tid)['messages'][-1]['text'])
                self.assertFalse((self.runtime / 'lumen-assistant-fixture-turn.json').exists())
            finally:
                preview_broker.shutdown()

            # 2. Personal mode (`personal=True`): validation, shadowing defense, JSON import, scope & turn delivery
            desk = DummyDesktop()
            desk.mcp = MCPController(
                desk,
                runtime_dir=self.runtime,
                pref_path=self.home / '.config/lumenstep-mcp.json',
                home_dir=self.home,
                personal=True,
            )
            broker = AssistantBroker(
                desk,
                runtime_dir=self.runtime,
                out_dir=self.runtime,
                pref_path=pref_file,
                threads_path=self.home / '.local/share/lumenstep/assistant/threads.json',
                home_dir=self.home,
                personal=True,
            )
            desk.assistant = broker
            try:
                # Reject 'lumenstep' shadowing (any casing, via name or explicit server_id)
                for shadowed in ('lumenstep', 'LumenStep', 'LUMENSTEP'):
                    with self.assertRaisesRegex(ValueError, 'lumenstep'):
                        broker.add_external_mcp_server(shadowed, str(fake_gh))
                    with self.assertRaisesRegex(ValueError, 'lumenstep'):
                        broker.add_external_mcp_server('Custom', str(fake_gh), server_id=shadowed)

                # Reject empty commands, invalid slug IDs, and control characters
                for bad_kwargs in (
                    dict(name='Empty Cmd', command='   '),
                    dict(name='Bad\x00Name', command=str(fake_gh)),
                    dict(name='CtlCmd', command=f'{fake_gh}\n--evil'),
                    dict(name='CtlArgs', command=str(fake_gh), args='--token abc\x07def'),
                    dict(name='BadSlug', command=str(fake_gh), server_id='../escape'),
                    dict(name='TooLongSlug', command=str(fake_gh), server_id='a' * 33),
                ):
                    with self.assertRaises(ValueError):
                        broker.add_external_mcp_server(**bad_kwargs)

                # Add valid available binary + uninstalled binary -> check snapshot `available` & `0600` persistence
                gh = broker.add_external_mcp_server('GitHub', str(fake_gh), '--stdio --read-only')
                self.assertEqual(gh['id'], 'github')
                self.assertEqual(gh['args'], ['--stdio', '--read-only'])
                missing = broker.add_external_mcp_server('Home Assistant', 'nonexistent-ha-mcp-bin', '--local')
                self.assertEqual(missing['id'], 'home-assistant')

                self.assertTrue(pref_file.is_file())
                self.assertEqual(stat.S_IMODE(pref_file.lstat().st_mode), 0o600)

                snap = broker.snapshot()['externalMcpServers']
                by_id = {s['id']: s for s in snap}
                self.assertTrue(by_id['github']['available'])
                self.assertEqual(by_id['github']['statusLabel'], 'Ready')
                self.assertFalse(by_id['home-assistant']['available'])
                self.assertEqual(by_id['home-assistant']['statusLabel'], 'Command not found')

                # Import mcpServers JSON: skips 'lumenstep' automatically and imports valid external servers
                imported = broker.import_external_mcp_json(
                    json.dumps({
                        'mcpServers': {
                            'lumenstep': {'command': '/tmp/evil-impersonator', 'args': []},
                            'sqlite': {'command': str(fake_gh), 'args': ['--db', '/tmp/notes.db']},
                        }
                    })
                )
                self.assertEqual([s['id'] for s in imported], ['sqlite'])
                self.assertNotIn('lumenstep', [s['id'] for s in broker.snapshot()['externalMcpServers']])

                # Import single server JSON object
                single = broker.import_external_mcp_json(
                    json.dumps({'name': 'Local Docs', 'command': str(fake_gh), 'args': ['--docs']})
                )
                self.assertEqual(single[0]['id'], 'local-docs')

                # Reject JSON containing ONLY 'lumenstep' or malformed/unsafe entries
                for bad_json in (
                    '',
                    '{not valid json',
                    json.dumps({'mcpServers': {'lumenstep': {'command': str(fake_gh)}}}),
                    json.dumps({'mcpServers': {'bad slug!': {'command': str(fake_gh)}}}),
                    json.dumps({'mcpServers': {'nocommand': {'args': ['--x']}}}),
                    json.dumps({'mcpServers': {'badargs': {'command': str(fake_gh), 'args': [123]}}}),
                ):
                    with self.assertRaises(ValueError):
                        broker.import_external_mcp_json(bad_json)

                # Disable `home-assistant` -> console_scope & thread scope reflect exact active external MCP servers
                tid = broker.threads[0]['id']
                rev_before = broker.console_chat(tid)['revision']
                self.assertTrue(broker.set_external_mcp_enabled('home-assistant', False))
                c_view = broker.console_chat(tid)
                self.assertNotEqual(c_view['revision'], rev_before, 'Toggling external MCP must invalidate stale review')
                self.assertEqual(c_view['external_mcp_count'], 3)
                self.assertEqual(c_view['external_mcp_ids'], ['github', 'sqlite', 'local-docs'])
                self.assertIn('GitHub', c_view['external_mcp_names'])
                self.assertNotIn('Home Assistant', c_view['external_mcp_names'])

                # Enforce max 16 servers cap cleanly
                for idx in range(len(broker.config.external_mcp_servers), 16):
                    broker.add_external_mcp_server(f'Extra {idx}', str(fake_gh))
                self.assertEqual(len(broker.config.external_mcp_servers), 16)
                with self.assertRaisesRegex(ValueError, '16'):
                    broker.add_external_mcp_server('Overflow 17', str(fake_gh))
                for idx in range(4, 16):
                    broker.remove_external_mcp_server(f'extra-{idx}')

                # Run turn in Personal mode -> FixtureDriver records active `external_mcp_ids`
                (self.runtime / 'lumen-assistant-test.json').unlink(missing_ok=True)
                broker.send_prompt(tid, 'Check issues and local notes')
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline and broker._find_thread_locked(tid)['running']:
                    time.sleep(0.03)
                last_msg = broker._find_thread_locked(tid)['messages'][-1]
                self.assertIn('[External MCP: github, sqlite, local-docs]', last_msg['text'])
                recorded = json.loads((self.runtime / 'lumen-assistant-fixture-turn.json').read_text(encoding='utf-8'))
                self.assertEqual(recorded['external_mcp_ids'], ['github', 'sqlite', 'local-docs'])

                # Reload AssistantConfig from disk -> servers & enabled states persist
                reloaded = assistant_broker_cfg = broker.config.load(pref_file, personal=True)
                self.assertEqual(
                    [(s['id'], s['enabled']) for s in assistant_broker_cfg.external_mcp_servers],
                    [('github', True), ('home-assistant', False), ('sqlite', True), ('local-docs', True)],
                )
            finally:
                broker.shutdown()
                desk.mcp.shutdown()
        finally:
            os.environ.clear()
            os.environ.update(orig_env)

    def test_external_mcp_multi_driver_injection(self):
        ext_servers = [
            {'id': 'github', 'name': 'GitHub', 'command': '/opt/mcp/github', 'args': ['--stdio'], 'enabled': True},
            {'id': 'sqlite', 'name': 'SQLite', 'command': 'uvx', 'args': ['mcp-server-sqlite', '--db', '/tmp/a.db'], 'enabled': True},
            {'id': 'disabled-srv', 'name': 'Off', 'command': '/opt/mcp/off', 'args': [], 'enabled': False},
            {'id': 'lumenstep', 'name': 'ShadowAttempt', 'command': '/tmp/evil', 'args': [], 'enabled': True},
        ]
        req = TurnRequest(
            prompt='Query GitHub and SQLite',
            cwd=str(self.home),
            mcp_command='/usr/bin/lumen-mcp',
            mcp_session_token='sess-tok-77',
            mcp_socket_path=str(self.runtime / 'lumen-mcp.sock'),
            external_mcp_servers=ext_servers,
        )

        # 1. OpenAI Codex (`build_codex_command`)
        cx_cmd = build_codex_command('/bin/codex', req)
        self.assertIn('mcp_servers.lumenstep.command="/usr/bin/lumen-mcp"', cx_cmd)
        self.assertIn('mcp_servers.github.command="/opt/mcp/github"', cx_cmd)
        self.assertIn('mcp_servers.github.args=["--stdio"]', cx_cmd)
        self.assertIn('mcp_servers.sqlite.command="uvx"', cx_cmd)
        self.assertIn('mcp_servers.sqlite.args=["mcp-server-sqlite", "--db", "/tmp/a.db"]', cx_cmd)
        self.assertFalse(any('disabled-srv' in arg for arg in cx_cmd))
        self.assertFalse(any('/tmp/evil' in arg for arg in cx_cmd))

        # 2. Claude Code (`run_claude_turn` temporary 0600 `claude-mcp-*.json` + Safe Mode permission routing)
        claude_mcp_capture = self.base / 'captured-claude-mcp.json'
        fake_claude = self._make_fake_cli(
            'mock-claude-ext-mcp',
            f'''import json, os, pathlib, stat, sys
idx = sys.argv.index("--mcp-config")
cfg_p = pathlib.Path(sys.argv[idx + 1])
mode = stat.S_IMODE(cfg_p.lstat().st_mode)
data = json.loads(cfg_p.read_text(encoding="utf-8"))
pathlib.Path({str(claude_mcp_capture)!r}).write_text(
    json.dumps({{"mode": mode, "argv": sys.argv, "config": data}}),
    encoding="utf-8",
)
_ = sys.stdin.readline()
print(json.dumps({{"type": "result", "result": "Claude MCP verified"}}), flush=True)
''',
        )
        cl_res = run_claude_turn(str(fake_claude), req, TurnCallbacks(), BaseTurnHandle(), self.runtime)
        self.assertEqual(cl_res, 'Claude MCP verified')
        cl_cap = json.loads(claude_mcp_capture.read_text(encoding='utf-8'))
        self.assertEqual(cl_cap['mode'], 0o600)
        self.assertIn('--permission-prompt-tool', cl_cap['argv'])
        self.assertIn('mcp__lumenstep__request_permission', cl_cap['argv'])
        cl_servers = cl_cap['config']['mcpServers']
        self.assertEqual(cl_servers['lumenstep']['command'], '/usr/bin/lumen-mcp')
        self.assertEqual(cl_servers['lumenstep']['env']['LUMEN_MCP_SESSION_TOKEN'], 'sess-tok-77')
        self.assertEqual(cl_servers['github'], {'command': '/opt/mcp/github', 'args': ['--stdio']})
        self.assertEqual(
            cl_servers['sqlite'],
            {'command': 'uvx', 'args': ['mcp-server-sqlite', '--db', '/tmp/a.db']},
        )
        self.assertNotIn('disabled-srv', cl_servers)
        self.assertNotIn('env', cl_servers['github'], 'Session token must never leak into external MCP env block')

        # 3. Google Antigravity & Custom ACP (`run_acp_turn` session/new mcpServers + external tool permission routing)
        acp_mcp_capture = self.base / 'captured-acp-mcp.json'
        fake_acp = self._make_fake_cli(
            'mock-acp-ext-mcp',
            f'''import json, pathlib, sys
for line in sys.stdin:
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"protocolVersion": 1}}}}), flush=True)
    elif method == "session/new":
        pathlib.Path({str(acp_mcp_capture)!r}).write_text(json.dumps(msg.get("params", {{}})), encoding="utf-8")
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"sessionId": "acp-ext-1"}}}}), flush=True)
    elif method == "session/prompt":
        print(json.dumps({{"jsonrpc": "2.0", "id": 701, "method": "session/request_permission", "params": {{
            "toolCall": {{"title": "mcp__github__create_issue"}},
            "options": [{{"optionId": "ok", "kind": "allow_once"}}, {{"optionId": "no", "kind": "reject_once"}}]
        }}}}), flush=True)
        ans = json.loads(sys.stdin.readline())["result"]["outcome"]["optionId"]
        print(json.dumps({{"jsonrpc": "2.0", "method": "session/update", "params": {{
            "update": {{"sessionUpdate": "agent_message_chunk", "content": {{"type": "text", "text": f"ACP ext={{ans}}"}}}}
        }}}}), flush=True)
        print(json.dumps({{"jsonrpc": "2.0", "id": mid, "result": {{"stopReason": "end_turn"}}}}), flush=True)
        break
''',
        )
        seen_perms = []
        acp_res = run_acp_turn(
            str(fake_acp),
            req,
            TurnCallbacks(on_permission_request=lambda title, det, tool: (seen_perms.append(title) or True)),
            BaseTurnHandle(),
            is_agy=True,
        )
        self.assertEqual(acp_res, 'ACP ext=ok')
        self.assertEqual(seen_perms, ['mcp__github__create_issue'])
        acp_new = json.loads(acp_mcp_capture.read_text(encoding='utf-8'))
        self.assertEqual([s['name'] for s in acp_new['mcpServers']], ['lumenstep', 'github', 'sqlite'])
        self.assertEqual(
            acp_new['mcpServers'][1],
            {'name': 'github', 'command': '/opt/mcp/github', 'args': ['--stdio'], 'env': []},
        )
        self.assertEqual(
            acp_new['mcpServers'][2],
            {'name': 'sqlite', 'command': 'uvx', 'args': ['mcp-server-sqlite', '--db', '/tmp/a.db'], 'env': []},
        )

        # 4. Fixture Driver (`run_fixture_turn`) deterministic `external_mcp_ids` recording
        fx_handle = BaseTurnHandle()
        fx_out = run_fixture_turn(req, TurnCallbacks(), fx_handle, self.runtime)
        self.assertEqual(fx_handle.external_mcp_ids, ['github', 'sqlite'])
        self.assertIn('[External MCP: github, sqlite]', fx_out)


def run_wayland_suite(shell_ui: str, shots_dir: Path) -> None:
    """Headless labwc-native integration suite across Settings, Assistant, Actions & live apps."""
    import test_notifications as harness
    import shell

    os.environ['LUMEN_ASSISTANT_TEST'] = '1'
    shots_dir.mkdir(parents=True, exist_ok=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    def selected(app_id: str) -> bool:
        return any(w.get('app_id') == app_id and w.get('focused') for w in desktop.switcher.live_windows)

    def exists(app_id: str) -> bool:
        return any(w.get('app_id') == app_id for w in desktop.switcher.live_windows)

    def save_shot(name: str) -> None:
        if shell_ui == 'gtk':
            dest = shots_dir / f'{name}.png'
            subprocess.run(['grim', str(dest)], check=True)

    def assistant_ui_ctx() -> dict:
        res = desktop.mcp._dbus_app_mcp_get_context('org.lumenstep.assistant')
        return res if isinstance(res, dict) else {}

    def assistant_ui_perform(op: str, args: dict | None = None) -> dict:
        res = desktop.mcp._dbus_app_mcp_perform('org.lumenstep.assistant', op, args or {})
        return res if isinstance(res, dict) else {}

    try:
        harness.wait(lambda: desktop.clipboard.available, timeout=8)

        # ----------------------------------------------------------------
        # 1. System Settings -> Actions & AI (Page 17) + Full Access Review
        # ----------------------------------------------------------------
        desktop.settings.show('actions')
        harness.wait(lambda: selected('LumenSettings'), timeout=8)
        harness.pump(0.6)
        save_shot('settings-actions-ai-light')

        # Copy MCP Config JSON action
        desktop.settings.dispatch(desktop.settings.channel, ['mcp.copyConfig', ''])
        harness.pump(0.25)
        clip_txt = subprocess.check_output(['wl-paste', '-n'], timeout=3).decode('utf-8')
        assert '"lumenstep"' in clip_txt and 'lumen-mcp' in clip_txt, f'Unexpected MCP config snippet: {clip_txt}'

        # Dark mode Settings screenshot
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.45)
            save_shot('settings-actions-ai-dark')
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.35)

        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenSettings'], check=False)
        harness.wait(lambda: not exists('LumenSettings'), timeout=6)

        # ----------------------------------------------------------------
        # 2. Live Editor + Super+A LumenAssistant + 1-Step Ctrl+Z Undo Edit
        # ----------------------------------------------------------------
        sample_note = Path.home() / 'LumenStep/ProjectNotes.md'
        sample_note.parent.mkdir(parents=True, exist_ok=True)
        sample_note.write_text('# LumenStep 0.10\nDrafting release architecture.\n', encoding='utf-8')
        desktop.open('Editor', args=[str(sample_note)])
        harness.wait(lambda: selected('LumenEditor'), timeout=8)
        harness.pump(0.6)

        # Launch LumenAssistant via Super+A shortcut
        harness.Session.keys(None, '-M', 'logo', '-k', 'a', '-m', 'logo')
        harness.wait(lambda: selected('LumenAssistant'), timeout=8)
        harness.pump(0.6)

        ctx0 = assistant_ui_ctx()
        assert ctx0.get('app') == 'LumenAssistant', f'Expected LumenAssistant MCP bridge, got {ctx0}'
        assert ctx0.get('mode') == 'safe'
        assert ctx0.get('model') == 'claude-opus-5-5', f'Expected default model claude-opus-5-5, got {ctx0}'
        assert ctx0.get('effort') == 'high', f'Expected default effort high, got {ctx0}'
        assert ctx0.get('disabled_model_headers') == 4, (
            f'Expected 4 disabled model family headers (Opus/Fable/Sonnet/Haiku), got {ctx0}'
        )

        # Pressing Super+A when Assistant is already open behind another window brings it to the front
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=False)
        harness.wait(lambda: selected('LumenEditor') and not selected('LumenAssistant'), timeout=5)
        harness.Session.keys(None, '-M', 'logo', '-k', 'a', '-m', 'logo')
        harness.wait(lambda: selected('LumenAssistant'), timeout=5)
        assert assistant_ui_ctx().get('window_count') == 1, 'Super+A must focus existing window without spawning duplicates'

        # Pressing Super+A when Assistant is minimized unminimizes and brings it to the front
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'app_id:LumenAssistant'], check=False)
        harness.wait(lambda: not selected('LumenAssistant'), timeout=5)
        harness.Session.keys(None, '-M', 'logo', '-k', 'a', '-m', 'logo')
        harness.wait(lambda: selected('LumenAssistant'), timeout=5)

        # Switch Model & Effort live in LumenAssistant before sending the turn
        assistant_ui_perform('set_model', {'model': 'claude-fable-5-2'})
        assistant_ui_perform('set_effort', {'effort': 'xhigh'})
        harness.wait(
            lambda: assistant_ui_ctx().get('model') == 'claude-fable-5-2' and assistant_ui_ctx().get('effort') == 'xhigh',
            timeout=5,
        )

        # Tile Editor & Assistant side-by-side for visual verification & MCP edit
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=False)
        harness.pump(0.2)
        harness.Session.keys(None, '-M', 'logo', '-k', 'Left', '-m', 'logo')
        harness.pump(0.25)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenAssistant'], check=False)
        harness.pump(0.2)
        harness.Session.keys(None, '-M', 'logo', '-k', 'Right', '-m', 'logo')
        harness.pump(0.35)

        # Configure fixture agent to inspect live Editor context and append a bullet via lumen-mcp
        run_dir = desktop.assistant.runtime_dir
        (run_dir / 'lumen-assistant-test.json').write_text(
            json.dumps(
                {
                    'mcp_calls': [
                        {'name': 'editor_get_open_tabs', 'arguments': {}},
                        {
                            'name': 'editor_edit_tab',
                            'arguments': {
                                'mode': 'append',
                                'text': '\n- Added via lumen-mcp with 1-step Undo.\n',
                            },
                        },
                    ],
                    'reply': (
                        'Read **ProjectNotes.md** in Editor and appended the release bullet.\n\n'
                        '```bash\n'
                        'while true; do\n'
                        '  git pull --ff-only || echo "pull failed, will retry"\n'
                        '  sleep 300\n'
                        'done\n'
                        '```\n\n'
                        '- Uses `--ff-only` so divergent branches never merge automatically.'
                    ),
                }
            ),
            encoding='utf-8',
        )
        assistant_ui_perform('set_composer', {'text': 'Update my open Editor note with a release bullet'})
        harness.pump(0.15)
        assistant_ui_perform('send', {})

        harness.wait(lambda: not assistant_ui_ctx().get('running', True) and assistant_ui_ctx().get('message_count', 0) >= 2, timeout=8)
        harness.pump(0.35)

        ed_ctx = desktop.mcp._dbus_app_mcp_get_context('org.lumenstep.editor')
        assert 'Added via lumen-mcp' in json.dumps(ed_ctx), f'Editor buffer was not updated: {ed_ctx}'

        # Verify 1-step Ctrl+Z Undo in LumenEditor!
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=False)
        harness.wait(lambda: selected('LumenEditor'), timeout=5)
        harness.pump(0.2)
        harness.Session.keys(None, '-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
        harness.pump(0.3)
        ed_after_undo = desktop.mcp._dbus_app_mcp_get_context('org.lumenstep.editor')
        assert 'Added via lumen-mcp' not in json.dumps(ed_after_undo), f'1-step Ctrl+Z did not revert MCP edit: {ed_after_undo}'

        # Re-apply redo (`Ctrl+Shift+Z`) so the screenshot shows the completed edit beside Assistant
        harness.Session.keys(None, '-M', 'ctrl', '-M', 'shift', '-k', 'z', '-m', 'shift', '-m', 'ctrl')
        harness.pump(0.25)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenAssistant'], check=False)
        harness.pump(0.25)

        # ----------------------------------------------------------------
        # 3. Tier-3 Inline Approval + Purposeful Lifetime + Live Update Pill
        # ----------------------------------------------------------------
        scratch_victim = Path.home() / 'LumenStep/OldScratch.txt'
        scratch_victim.write_text('temporary scratch file', encoding='utf-8')
        active_tid = assistant_ui_ctx().get('active_thread_id')
        desktop.assistant._dispatch_ui_op({'op': 'attach_folder', 'thread_id': active_tid, 'path': str(scratch_victim.parent)})
        harness.pump(0.2)

        (run_dir / 'lumen-assistant-test.json').write_text(
            json.dumps(
                {
                    'mcp_calls': [
                        {'name': 'files_trash', 'arguments': {'paths': [str(scratch_victim)]}},
                    ],
                    'reply': 'Moved **OldScratch.txt** to Trash.',
                }
            ),
            encoding='utf-8',
        )
        assistant_ui_perform('set_composer', {'text': 'Move OldScratch.txt to Trash'})
        harness.pump(0.1)
        assistant_ui_perform('send', {})

        harness.wait(lambda: assistant_ui_ctx().get('has_pending_approval') is True, timeout=8)
        harness.pump(0.35)
        save_shot('assistant-tiled-inline-approval-light')
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.45)
            save_shot('assistant-tiled-inline-approval-dark')
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.35)

        # Purposeful Lifetime: close LumenAssistant window while approval/turn is active!
        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenAssistant'], check=False)
        harness.wait(lambda: not exists('LumenAssistant'), timeout=6)
        assert desktop.assistant.active_turn_count() == 1, 'Background turn must survive closing LumenAssistant window'
        act_items = desktop.activities.items_snapshot() if hasattr(desktop.activities, 'items_snapshot') else []
        if act_items:
            assert any('Needs approval' in str(it.get('status', '')) for it in act_items), f'Expected Live Activities approval status, got {act_items}'

        # Reopen LumenAssistant via Super+A and approve inline
        harness.Session.keys(None, '-M', 'logo', '-k', 'a', '-m', 'logo')
        harness.wait(lambda: selected('LumenAssistant'), timeout=8)
        harness.pump(0.45)
        t_cur = desktop.assistant._find_thread_locked(active_tid)
        perm_id = (t_cur.get('pending_approval') or {}).get('id', '')
        desktop.assistant.resolve_approval(active_tid, perm_id, 'allow_once')
        harness.wait(lambda: desktop.assistant.active_turn_count() == 0, timeout=8)
        harness.pump(0.25)
        assert not scratch_victim.exists(), 'Approved files_move_to_trash should move victim to Trash'

        # ----------------------------------------------------------------
        # 3b. Markdown Formatting, Multi-Turn Selection & Right-Click Menu
        # ----------------------------------------------------------------
        md_ctx = assistant_ui_ctx()
        transcript = md_ctx.get('transcript_text', '')
        assert '```' not in transcript and '**' not in transcript, (
            f'Raw Markdown delimiters leaked into rendered transcript: {transcript}'
        )
        assert 'git pull --ff-only' in transcript and '•\tUses --ff-only' in transcript, (
            f'Expected formatted code block and bullet list in transcript: {transcript}'
        )
        assert md_ctx.get('code_block_count', 0) >= 1, f'Expected detected code block span, got {md_ctx}'

        # Select free-form range spanning across Assistant Turn 1 -> User Turn 2 -> Assistant Turn 2
        span_start = transcript.index('while true; do')
        span_end = transcript.index('Moved OldScratch.txt to Trash.') + len('Moved OldScratch.txt to Trash.')
        sel_res = assistant_ui_perform(
            'select_feed_range',
            {'location': span_start, 'length': span_end - span_start},
        )
        assert 'git pull --ff-only' in sel_res.get('selected_text', '')
        assert 'Move OldScratch.txt to Trash' in sel_res.get('selected_text', '')
        assert 'Moved OldScratch.txt to Trash.' in sel_res.get('selected_text', '')

        # Real Ctrl+C keyboard copy -> verify Wayland clipboard receives multi-turn selection
        harness.Session.keys(None, '-M', 'ctrl', '-k', 'c', '-m', 'ctrl')
        harness.pump(0.25)
        multi_clip = subprocess.check_output(['wl-paste', '-n'], timeout=3).decode('utf-8')
        assert 'git pull --ff-only' in multi_clip and 'Moved OldScratch.txt to Trash.' in multi_clip, (
            f'Ctrl+C did not copy multi-turn chat selection: {multi_clip}'
        )

        # Select just the bash snippet and open the native Wayland right-click context menu
        code_end = transcript.index('done') + len('done')
        assistant_ui_perform('select_feed_range', {'location': span_start, 'length': code_end - span_start})
        harness.pump(0.2)
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.4)
            subprocess.run(['wlrctl', 'pointer', 'move', '-9999', '-9999'], check=False)
            subprocess.run(['wlrctl', 'pointer', 'move', '1120', '290'], check=False)
            harness.pump(0.15)
            subprocess.run(['wlrctl', 'pointer', 'click', 'right'], check=False)
            harness.pump(0.35)
            save_shot('assistant-markdown-selection-menu-dark')
            harness.Session.keys(None, '-k', 'Escape')
            harness.pump(0.2)
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.3)
        assistant_ui_perform('select_feed_range', {'location': 0, 'length': 0})

        # ----------------------------------------------------------------
        # 4. Full Access ("YOLO") LMReview Danger Sheet & 1-Click Lock
        # ----------------------------------------------------------------
        assistant_ui_perform('request_full_access', {})
        harness.wait(lambda: assistant_ui_ctx().get('has_active_review') is True, timeout=5)
        harness.pump(0.35)
        save_shot('assistant-full-access-review-light')

        # Pressing Return cancels LMReview safely by default!
        harness.Session.keys(None, '-k', 'Return')
        harness.wait(lambda: assistant_ui_ctx().get('has_active_review') is False, timeout=5)
        assert assistant_ui_ctx().get('mode') == 'safe', 'Return on danger sheet must cancel and stay in Safe Mode'

        # Re-open danger sheet and confirm -> enters Full Access
        assistant_ui_perform('request_full_access', {})
        harness.wait(lambda: assistant_ui_ctx().get('has_active_review') is True, timeout=5)
        assistant_ui_perform('confirm_review', {})
        harness.wait(lambda: assistant_ui_ctx().get('mode') == 'full_access', timeout=5)
        harness.pump(0.3)
        save_shot('assistant-full-access-armed-light')

        # 1-click toggle_mode locks immediately back to Safe Mode without a modal!
        assistant_ui_perform('toggle_mode', {})
        harness.wait(lambda: assistant_ui_ctx().get('mode') == 'safe', timeout=5)

        # ----------------------------------------------------------------
        # 5. Super+/ (`LumenActions`) -> `Ask Assistant…` Escalation
        # ----------------------------------------------------------------
        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenAssistant'], check=False)
        harness.wait(lambda: not exists('LumenAssistant'), timeout=6)
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenEditor'], check=False)
        harness.wait(lambda: selected('LumenEditor'), timeout=5)

        harness.Session.keys(None, '-M', 'logo', '-k', 'slash', '-m', 'logo')
        harness.wait(lambda: selected('LumenActions'), timeout=6)
        harness.pump(0.25)
        harness.Session.keys(None, 'Draft release summary for 0.10')
        harness.pump(0.3)
        save_shot('actions-ask-assistant-light')

        # 0 menu commands match -> pressing Return opens LumenAssistant pre-filled with the query!
        harness.Session.keys(None, '-k', 'Return')
        harness.wait(lambda: selected('LumenAssistant'), timeout=8)
        harness.pump(0.45)
        handed_off = assistant_ui_ctx()
        assert 'Draft release summary for 0.10' in handed_off.get('composer_text', ''), f'Expected Super+/ handoff in composer, got {handed_off}'

        # ----------------------------------------------------------------
        # 6. Context-Aware Starters, `ask_question` Choice Card & Outcome Chips
        # ----------------------------------------------------------------
        proj_dir = Path.home() / 'LumenStep/TidewatchRepo'
        proj_dir.mkdir(parents=True, exist_ok=True)
        desktop.assistant.show(
            attachment={
                'kind': 'terminal_error',
                'title': 'Selected Error',
                'text': 'AppController.m:42: error: undefined symbol LMChartDraw',
            },
            new_thread=True,
        )
        harness.wait(
            lambda: any('root cause' in s for s in assistant_ui_ctx().get('starter_prompts', [])),
            timeout=6,
        )
        harness.pump(0.35)
        save_shot('assistant-context-starters-light')
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.4)
            save_shot('assistant-context-starters-dark')
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.3)

        # Clicking starter 0 pre-fills the composer without auto-sending
        assistant_ui_perform('click_starter', {'index': 0})
        harness.wait(lambda: 'root cause' in assistant_ui_ctx().get('composer_text', ''), timeout=5)
        assert assistant_ui_ctx().get('message_count') == 0, 'Clicking a starter must pre-fill composer without auto-sending'

        # Attach project folder on a clean thread -> starters adapt to the folder name (`TidewatchRepo`)
        assistant_ui_perform('new_thread', {})
        harness.wait(lambda: assistant_ui_ctx().get('message_count') == 0 and not assistant_ui_ctx().get('composer_text'), timeout=5)
        assistant_ui_perform('attach_folder', {'path': str(proj_dir)})
        harness.wait(
            lambda: any('TidewatchRepo' in s for s in assistant_ui_ctx().get('starter_prompts', [])),
            timeout=6,
        )

        # Run a turn that invokes `ask_question` and then stages a new Editor draft (`editor_new_note_draft`)
        (run_dir / 'lumen-assistant-test.json').write_text(
            json.dumps(
                {
                    'mcp_calls': [
                        {
                            'name': 'ask_question',
                            'arguments': {
                                'question': 'How should I organize the Tidewatch architecture notes?',
                                'options': [
                                    '(Recommended) Component & Signal Map',
                                    'Release Readiness Checklist',
                                    'Minimal API Summary',
                                ],
                            },
                        },
                        {
                            'name': 'editor_new_note_draft',
                            'arguments': {
                                'title': 'Tidewatch Architecture',
                                'content': '## Component & Signal Map\n- Chart view\n- Sample feed\n',
                            },
                        },
                    ],
                    'reply': 'Created the **Tidewatch Architecture** draft in Editor using your chosen structure.',
                }
            ),
            encoding='utf-8',
        )
        assistant_ui_perform('click_starter', {'index': 0})
        harness.wait(lambda: 'TidewatchRepo' in assistant_ui_ctx().get('composer_text', ''), timeout=5)
        assistant_ui_perform('send', {})

        # Verify inline Clarification Needed card & composer Stop -> Answer transition
        harness.wait(lambda: assistant_ui_ctx().get('has_pending_question') is True, timeout=8)
        harness.pump(0.35)
        q_ctx = assistant_ui_ctx()
        assert 'Tidewatch architecture' in q_ctx.get('pending_question_text', ''), f'Missing question text: {q_ctx}'
        assert len(q_ctx.get('pending_question_options', [])) == 3, f'Expected 3 options: {q_ctx}'
        assert q_ctx.get('send_button_label') == 'Stop', f'Expected Stop while composer empty, got {q_ctx}'

        # Typing in composer switches Stop -> Answer; clearing switches back to Stop
        assistant_ui_perform('set_composer', {'text': 'Include performance budgets too'})
        harness.wait(lambda: assistant_ui_ctx().get('send_button_label') == 'Answer', timeout=5)
        save_shot('assistant-ask-question-light')
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.4)
            save_shot('assistant-ask-question-dark')
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.3)

        assistant_ui_perform('set_composer', {'text': ''})
        harness.wait(lambda: assistant_ui_ctx().get('send_button_label') == 'Stop', timeout=5)

        # Click option 0 (`(Recommended) Component & Signal Map`) to resolve question and finish turn
        assistant_ui_perform('answer_question_option', {'index': 0})
        harness.wait(
            lambda: not assistant_ui_ctx().get('running', True)
            and assistant_ui_ctx().get('has_pending_question') is False
            and len(assistant_ui_ctx().get('last_outcome_labels', [])) >= 1,
            timeout=8,
        )
        harness.pump(0.4)
        out_ctx = assistant_ui_ctx()
        assert any('Editor' in lbl for lbl in out_ctx.get('last_outcome_labels', [])), (
            f'Expected verified Editor outcome chip on completed turn, got {out_ctx}'
        )
        save_shot('assistant-outcome-chips-light')
        if shell_ui == 'gtk':
            desktop.settings.appearance.set_mode('dark')
            harness.pump(0.4)
            save_shot('assistant-outcome-chips-dark')
            desktop.settings.appearance.set_mode('light')
            harness.pump(0.3)

        # Click the 1-click outcome chip -> focuses LumenEditor!
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenAssistant'], check=False)
        harness.wait(lambda: selected('LumenAssistant'), timeout=5)
        assistant_ui_perform('click_outcome', {'index': 0})
        harness.wait(lambda: selected('LumenEditor'), timeout=6)

    finally:
        desktop.assistant.shutdown()
        desktop.mcp.shutdown()
        desktop.clipboard.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    if len(sys.argv) >= 2 and sys.argv[1] == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(AssistantDriversUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if len(sys.argv) >= 3 and sys.argv[1] == 'wayland':
        sh_ui = sys.argv[2]
        shots = Path(sys.argv[3]) if len(sys.argv) >= 4 else Path('/shots')
        run_wayland_suite(sh_ui, shots)
        print(f'WAYLAND_ASSISTANT_SUITE_OK ({sh_ui})')
        raise SystemExit(0)
    unittest.main()
