# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and offscreen Cairo rendering tests for the Force Quit overlay card."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import cairo
from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette
from switcher import AppResolver, compute_layout, draw_switcher
from unresponsive import (
    PromptState,
    build_prompt_copy,
    compute_card_anchor,
    compute_card_layout,
    render_card,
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

    def test_render_light_and_dark_cards(self):
        resolver = AppResolver()
        out_dir = Path(os.environ['LUMEN_OUT']) if 'LUMEN_OUT' in os.environ else None
        for scheme, reason, shared in (
            ('light', 'unresponsive', 1),
            ('dark', 'force_quit', 2),
        ):
            prompt = _sample_prompt(reason, shared)
            layout = compute_card_layout(prompt)
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, layout.surface_w, layout.surface_h)
            ctx = cairo.Context(surf)
            render_card(ctx, layout, prompt, resolver, scheme=scheme, hover='primary')
            data = bytes(surf.get_data())
            non_zero = sum(1 for b in data[3::4] if b > 0)
            self.assertGreater(non_zero, layout.card.w * layout.card.h * 0.8)
            if out_dir and out_dir.is_dir():
                surf.write_to_png(str(out_dir / f'unit-unresponsive-{scheme}.png'))

    def test_switcher_renders_unresponsive_badge(self):
        resolver = AppResolver()
        windows = [
            {'app_id': 'LumenEditor', 'title': 'Notes', 'minimized': False, 'focused': True, 'unresponsive': True},
            {'app_id': 'GWorkspace', 'title': 'Files', 'minimized': False, 'focused': False, 'unresponsive': False},
        ]
        layout = compute_layout(len(windows), 1600, has_duplicates=False)
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, layout.canvas_w, layout.canvas_h)
        ctx = cairo.Context(surf)
        draw_switcher(
            ctx, layout, windows,
            selected=0, anim_sel=0.0, scroll=0.0, hover=None, opacity=1.0,
            palette=compute_palette('light', DEFAULT_ACCENT, False),
            font_family=DEFAULT_FONT_FAMILY,
            resolver=resolver,
        )
        data = bytes(surf.get_data())
        non_zero = sum(1 for b in data[3::4] if b > 0)
        self.assertGreater(non_zero, 10000)


if __name__ == '__main__':
    unittest.main()
