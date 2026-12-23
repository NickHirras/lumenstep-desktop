# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for FocusSessionController, Live Activities integration, baseline restore, and MCP tools."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

from activities import ActivitiesController
import focus_session
from focus_session import FocusSessionController
import lumen_mcp
from lumen_mcp import MCPController
from notifications import Store


class FakeClock:
    def __init__(self, initial: float = 1000.0):
        self.now = float(initial)

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> float:
        self.now += float(seconds)
        return self.now


class FakeMpris:
    def __init__(self, players: list[dict] | None = None):
        self.players = list(players or [])
        self.calls: list[tuple[str, str]] = []
        self._bus_obj = object()

    def _bus(self):
        return self._bus_obj

    def discover_players(self) -> list[dict]:
        return list(self.players)

    def choose(self, players: list[dict]):
        return players[0] if players else None

    def _call(self, _bus, owner: str, _path: str, _iface: str, method: str, _params=None):
        self.calls.append((owner, method))
        for p in self.players:
            if p.get('owner') == owner:
                if method == 'Play':
                    p['status'] = 'Playing'
                elif method == 'Pause':
                    p['status'] = 'Paused'
                elif method == 'PlayPause':
                    p['status'] = 'Paused' if p.get('status') == 'Playing' else 'Playing'


class FocusSessionTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(focus_session, 'GLib', None))
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.home = self.root / 'home'
        self.runtime = self.root / 'run'
        self.config = self.home / '.config'
        for d in (self.home, self.runtime, self.config / 'lumenstep'):
            d.mkdir(parents=True, exist_ok=True)
        os.chmod(self.runtime, 0o700)

        self.clock = FakeClock(1000.0)
        self.activities = ActivitiesController(
            None,
            socket_path=self.runtime / 'lumen-activities.sock',
            enable_socket=False,
            enable_mpris=False,
        )
        self.store = Store()
        # Synchronize Store's monotonic clock checks with FakeClock where needed
        self.enterContext(patch('notifications.time.monotonic', side_effect=self.clock))

    def tearDown(self):
        self.activities.shutdown()
        self._tmp.cleanup()

    def _make_controller(self, *, desktop=None, mpris=None, activities=None) -> FocusSessionController:
        return FocusSessionController(
            desktop,
            activities=self.activities if activities is None else activities,
            notifications=self.store,
            mpris=mpris,
            runtime_dir=self.runtime,
            config_home=self.config,
            home_dir=self.home,
            clock=self.clock,
            enable_socket_client=False,
        )

    def test_validation_and_live_activities_lifecycle(self):
        ctrl = self._make_controller()
        self.assertFalse(ctrl.status()['active'])

        for invalid in (0, -5, 241, True, False, '25', 12.5):
            with self.assertRaises(ValueError):
                ctrl.start(duration_minutes=invalid)

        st = ctrl.start(duration_minutes=25, title='Writing', quiet=True)
        self.assertTrue(st['active'])
        self.assertEqual(st['title'], 'Writing')
        self.assertEqual(st['label'], 'Writing \u00b7 25m left')
        self.assertEqual(st['remaining_minutes'], 25)
        self.assertAlmostEqual(st['progress'], 0.0)
        self.assertTrue(self.store.dnd)

        # Verify Live Activities registration and top-panel pill model
        items = self.activities.items()
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].id, 'focus:session')
        self.assertEqual(items[0].label, 'Writing \u00b7 25m left')
        self.assertTrue(items[0].can_stop)

        pill = self.activities.panel_model()
        self.assertTrue(pill['visible'])
        self.assertEqual(pill['kind'], 'progress')
        self.assertEqual(pill['text'], 'Writing \u00b7 25m left')

        # Advance 65 seconds -> 24m left, measurable progress > 0
        self.clock.advance(65.0)
        self.assertTrue(ctrl.tick())
        st_mid = ctrl.status()
        self.assertEqual(st_mid['remaining_minutes'], 24)
        self.assertEqual(st_mid['label'], 'Writing \u00b7 24m left')
        self.assertGreater(st_mid['progress'], 0.04)

        # Extend +15m -> 39m left, progress recalculated smoothly
        st_ext = ctrl.extend(15)
        self.assertEqual(st_ext['remaining_minutes'], 39)
        self.assertEqual(st_ext['label'], 'Writing \u00b7 39m left')
        self.assertLess(st_ext['progress'], st_mid['progress'])

        # Inline Stop from Live Activities (`Super+N -> Activities -> Stop`) stops session & restores DND
        self.assertTrue(self.activities.stop('focus:session'))
        self.assertFalse(ctrl.status()['active'])
        self.assertEqual(self.activities.items(), [])
        self.assertFalse(self.store.dnd)

    def test_early_stop_respects_prior_and_manual_mid_session_dnd(self):
        # 1. If DND was already ON indefinitely before Focus, stopping Focus leaves DND ON
        self.store.dnd = True
        ctrl = self._make_controller()
        ctrl.start(duration_minutes=25, quiet=True)
        self.assertTrue(self.store.dnd)
        res = ctrl.stop()
        self.assertTrue(res['was_active'])
        self.assertTrue(self.store.dnd)

        # 2. If DND was OFF, Focus turns it ON, and user manually flips persistent DND ON mid-session,
        #    stopping Focus respects the user's manual persistent DND switch!
        self.store.dnd = False
        ctrl.start(duration_minutes=25, quiet=True)
        self.assertTrue(self.store.dnd)
        self.store.set_preference('dnd', True)  # Manual mid-session override
        ctrl.stop()
        self.assertTrue(self.store.dnd)

        # 3. Restarting an active Focus session preserves original pre-focus DND=False baseline
        self.store.dnd = False
        ctrl.start(duration_minutes=25, title='Part 1', quiet=True)
        self.assertTrue(self.store.dnd)
        ctrl.start(duration_minutes=45, title='Part 2', quiet=True)
        self.assertTrue(self.store.dnd)
        ctrl.stop()
        self.assertFalse(self.store.dnd)

    def test_music_playback_pauses_only_when_focus_initiated_playback(self):
        # Case A: Listen is paused when Focus starts with play_music=True -> Focus resumes & pauses on stop
        mpris_paused = FakeMpris([
            {
                'bus_name': 'org.mpris.MediaPlayer2.LumenListen',
                'owner': ':1.55',
                'identity': 'Listen',
                'status': 'Paused',
                'can_control': True,
                'capabilities': {'CanPlay': True, 'CanPause': True},
            }
        ])
        ctrl_a = self._make_controller(mpris=mpris_paused)
        st_a = ctrl_a.start(duration_minutes=25, play_music=True)
        self.assertTrue(st_a['started_music'])
        self.assertEqual(mpris_paused.calls, [(':1.55', 'Play')])
        self.assertEqual(mpris_paused.players[0]['status'], 'Playing')

        stop_a = ctrl_a.stop()
        self.assertTrue(stop_a['paused_music'])
        self.assertEqual(mpris_paused.calls[-1], (':1.55', 'Pause'))
        self.assertEqual(mpris_paused.players[0]['status'], 'Paused')

        # Case B: Listen was ALREADY playing before Focus started -> ending Focus leaves it playing!
        mpris_playing = FakeMpris([
            {
                'bus_name': 'org.mpris.MediaPlayer2.LumenListen',
                'owner': ':1.77',
                'identity': 'Listen',
                'status': 'Playing',
                'can_control': True,
                'capabilities': {'CanPlay': True, 'CanPause': True},
            }
        ])
        ctrl_b = self._make_controller(mpris=mpris_playing)
        st_b = ctrl_b.start(duration_minutes=25, play_music=True)
        self.assertFalse(st_b['started_music'])
        self.assertEqual(mpris_playing.calls, [])

        stop_b = ctrl_b.stop()
        self.assertFalse(stop_b['paused_music'])
        self.assertEqual(mpris_playing.calls, [])
        self.assertEqual(mpris_playing.players[0]['status'], 'Playing')

    def test_natural_timer_expiry_restores_baseline_and_posts_calm_notification(self):
        self.store.dnd = False
        ctrl = self._make_controller()
        ctrl.start(duration_minutes=25, title='Deep Work', quiet=True)
        self.assertTrue(self.store.dnd)
        self.assertEqual(len(self.store.entries), 0)

        # Advance past 25 minutes -> natural completion
        self.clock.advance(25 * 60 + 1)
        self.assertFalse(ctrl.tick())
        self.assertFalse(ctrl.status()['active'])
        self.assertFalse(self.store.dnd)
        self.assertEqual(self.activities.items(), [])

        # Calm completion notification posted to Store
        self.assertEqual(len(self.store.entries), 1)
        entry = next(iter(self.store.entries.values()))
        self.assertEqual(entry.summary, 'Focus session complete')
        self.assertIn('Deep Work', entry.body)

    def test_screen_lock_pauses_countdown_and_redacts_private_title(self):
        ctrl = self._make_controller()
        ctrl.start(duration_minutes=30, title='Confidential Merger Notes', quiet=True)
        self.clock.advance(5 * 60)
        ctrl.tick()
        self.assertEqual(ctrl.status()['remaining_minutes'], 25)

        # Lock screen -> pauses countdown and strips private title from status & Live Activities
        lock_file = self.runtime / 'locked'
        lock_file.write_text('1\n', encoding='utf-8')
        ctrl.tick()

        locked_status = ctrl.status()
        self.assertTrue(locked_status['paused'])
        self.assertEqual(locked_status['title'], '')
        self.assertNotIn('Confidential', json.dumps(locked_status))
        self.assertNotIn('Confidential', json.dumps(self.activities.panel_model()))

        # Time passing while locked does NOT consume Focus minutes or fire completion!
        self.clock.advance(60 * 60)
        ctrl.tick()
        self.assertTrue(ctrl.status()['active'])
        self.assertEqual(len(self.store.entries), 0)

        # Unlock -> resumes with full 25 minutes remaining and restores user title
        lock_file.unlink()
        ctrl.tick()
        unlocked_status = ctrl.status()
        self.assertFalse(unlocked_status['paused'])
        self.assertEqual(unlocked_status['title'], 'Confidential Merger Notes')
        self.assertEqual(unlocked_status['remaining_minutes'], 25)
        self.assertEqual(unlocked_status['label'], 'Confidential Merger Notes \u00b7 25m left')

    def test_scenes_validation_and_mcp_focus_tools(self):
        scenes_file = self.config / 'lumenstep/scenes.json'
        scenes_file.write_text(
            json.dumps({
                'version': 1,
                'scenes': {
                    'Writing': {'desk': 'Desk 1', 'mode': 'dark', 'dnd': None, 'windows': []},
                },
            }),
            encoding='utf-8',
        )
        os.chmod(scenes_file, 0o600)

        desktop = Mock()
        desktop.widgets = Mock()
        desktop.workspaces = None
        desktop.switcher = None
        ctrl = self._make_controller(desktop=desktop)

        with self.assertRaisesRegex(ValueError, 'Unknown scene'):
            ctrl.start(duration_minutes=25, scene_name='Nonexistent')

        started = ctrl.start(duration_minutes=45, title='Chapter 3', scene_name='writing')
        self.assertEqual(started['scene'], 'Writing')
        desktop.widgets.set_active_scene.assert_called_once_with('Writing')
        ctrl.stop()

        # Exercise via MCPController (`focus_get_status`, `focus_start`, `focus_stop`)
        with patch.object(lumen_mcp, 'GLib', None):
            mcp_Desk = Mock()
            mcp_Desk.focus_session = ctrl
            mcp_ctrl = MCPController(
                mcp_Desk,
                runtime_dir=self.runtime,
                pref_path=self.config / 'lumenstep-mcp.json',
                home_dir=self.home,
                personal=True,
            )
            try:
                mcp_ctrl.set_enabled(True)
                outcomes = []
                tok = mcp_ctrl.register_session(
                    thread_id='t-focus',
                    mode_getter=lambda: 'safe',
                    outcome_recorder=outcomes.append,
                )
                idle_st = mcp_ctrl.execute_tool('focus_get_status', {}, session_token=tok)
                self.assertFalse(idle_st['active'])
                self.assertEqual(idle_st['available_scenes'], ['Writing'])

                run_st = mcp_ctrl.execute_tool(
                    'focus_start',
                    {'duration_minutes': 25, 'title': 'Review', 'scene': 'Writing', 'quiet': True},
                    session_token=tok,
                )
                self.assertTrue(run_st['active'])
                self.assertEqual(run_st['label'], 'Review \u00b7 25m left')
                self.assertEqual(len(outcomes), 1)
                self.assertEqual(outcomes[0]['action'], 'show_focus')

                stop_st = mcp_ctrl.execute_tool('focus_stop', {}, session_token=tok)
                self.assertTrue(stop_st['was_active'])
                self.assertFalse(mcp_ctrl.execute_tool('focus_get_status', {}, session_token=tok)['active'])
            finally:
                mcp_ctrl.shutdown()

    def test_socket_peer_upsert_and_stop_protocol(self):
        sock_path = self.runtime / 'lumen-activities-live.sock'
        broker = ActivitiesController(
            None,
            socket_path=sock_path,
            enable_socket=True,
            enable_mpris=False,
        )
        try:
            with patch.dict(os.environ, {'LUMEN_ACTIVITIES_SOCKET': str(sock_path)}):
                peer_ctrl = FocusSessionController(
                    None,
                    notifications=self.store,
                    runtime_dir=self.runtime,
                    config_home=self.config,
                    home_dir=self.home,
                    clock=self.clock,
                    enable_socket_client=True,
                )
                try:
                    peer_ctrl.start(duration_minutes=25, title='Socket Focus')
                    conn, _ = broker._server_sock.accept()
                    accepted = broker.accept_peer(conn)
                    self.assertIsNotNone(accepted)
                    broker._on_peer_io(conn.fileno(), 1)  # GLib.IO_IN == 1
                    items = broker.items()
                    self.assertEqual(len(items), 1)
                    self.assertEqual(items[0].label, 'Socket Focus \u00b7 25m left')

                    # Broker sends inline 'stop' back over socket -> peer_ctrl stops cleanly
                    self.assertTrue(broker.stop(items[0].id))
                    peer_ctrl.tick()
                    self.assertFalse(peer_ctrl.status()['active'])
                    broker._on_peer_io(conn.fileno(), 1)
                    self.assertEqual(broker.items(), [])
                finally:
                    peer_ctrl.shutdown()
        finally:
            broker.shutdown()


if __name__ == '__main__':
    unittest.main()
