# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and shell integration tests for the Force Quit overlay card."""
from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from switcher import AppResolver, compute_layout
from unresponsive import (
    PromptState,
    build_prompt_copy,
    compute_card_anchor,
    compute_card_layout,
)


def _sample_prompt(reason: str = 'unresponsive', shared: int = 1) -> PromptState:
    return PromptState(
        view_id=42,
        pid=12345,
        app_id='LumenEditor',
        title='FieldNotes.rtf',
        app_name='Editor',
        reason=reason,
        shared_windows=shared,
        output='HEADLESS-1',
        x=320,
        y=200,
        width=760,
        height=540,
    )


class TestUnresponsiveOverlay(unittest.TestCase):
    def test_copy_for_unresponsive_and_force_quit(self):
        h1, b1, s1, p1 = build_prompt_copy(_sample_prompt('unresponsive', 1))
        self.assertEqual(h1, 'Editor is not responding')
        self.assertEqual(s1, 'Wait')
        self.assertEqual(p1, 'Force Quit')
        self.assertNotIn('all', b1)

        h2, b2, s2, p2 = build_prompt_copy(_sample_prompt('force_quit', 3))
        self.assertEqual(h2, 'Force quit Editor?')
        self.assertEqual(s2, 'Cancel')
        self.assertEqual(p2, 'Force Quit')
        self.assertIn('all 3 windows', b2)

    def test_layout_and_hit_testing(self):
        prompt = _sample_prompt('unresponsive', 2)
        layout = compute_card_layout(prompt)
        self.assertGreater(layout.surface_w, layout.card.w)
        self.assertGreater(layout.surface_h, layout.card.h)

        # Primary button center hits 'primary'.
        self.assertEqual(
            layout.hit_test(layout.primary_btn.x + layout.primary_btn.w / 2,
                            layout.primary_btn.y + layout.primary_btn.h / 2),
            'primary',
        )
        # Secondary button center hits 'secondary'.
        self.assertEqual(
            layout.hit_test(layout.secondary_btn.x + layout.secondary_btn.w / 2,
                            layout.secondary_btn.y + layout.secondary_btn.h / 2),
            'secondary',
        )
        # Top-left inside card hits 'card'.
        self.assertEqual(layout.hit_test(layout.card.x + 12, layout.card.y + 12), 'card')
        # Outer shadow margin hits 'outside'.
        self.assertEqual(layout.hit_test(2, 2), 'outside')

    def test_anchor_centering_and_clamping(self):
        # Centered over window inside 1600x1000 output.
        left, top = compute_card_anchor(400, 200, 800, 600, 476, 220, 1600, 1000)
        self.assertEqual(left, 562)
        self.assertEqual(top, 390)

        # Off-screen negative window coordinates are clamped inside output.
        left2, top2 = compute_card_anchor(-500, -300, 400, 300, 476, 220, 1600, 1000)
        self.assertGreaterEqual(left2, 0)
        self.assertGreaterEqual(top2, 30)

        # Far bottom-right coordinates are clamped inside output.
        left3, top3 = compute_card_anchor(1500, 950, 400, 300, 476, 220, 1600, 1000)
        self.assertLessEqual(left3 + 476 - 28, 1600)
        self.assertLessEqual(top3 + 220 - 34, 1000)


    def test_switcher_marks_only_the_unresponsive_window(self):
        from unittest.mock import Mock, patch
        from native_dialogs import NativeDialogs
        layers = Mock(scales={})
        dialogs = NativeDialogs(layers)
        dialogs.show = Mock()
        windows = [
            dict(app_id='LumenEditor', title='Notes', focused=True, unresponsive=True),
            dict(app_id='GWorkspace', title='Files'),
        ]
        switcher = Mock(windows=windows, layout=compute_layout(2, 1600, has_duplicates=False),
                        resolver=AppResolver(), output_name='test', selected=0, target_scroll=0)
        with patch('native_dialogs.Gtk.Settings') as settings:
            settings.get_default.return_value.get_property.return_value = True
            dialogs.switcher(switcher)
        self.assertEqual([t['hung'] for t in dialogs.show.call_args.kwargs['tiles']], [True, False])


if __name__ == '__main__':
    unittest.main()
