# SPDX-License-Identifier: GPL-2.0-or-later
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from roadmap.board import read_board


class BoardTests(unittest.TestCase):
    def fixture(self, *rows):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            text = "# R · Sample\n\n## R1 · Trial\n\n" + "\n".join(rows)
            (root / "sample.md").write_text(text, encoding="utf-8")
            return read_board(root)

    def test_only_done_unlocks_work(self):
        for state in ("todo", "doing", "blocked", "parked", "done"):
            with self.subTest(state=state):
                board = self.fixture(
                    f"| R01 | 0 | {state} | - | Verify removal | Pat, trial |",
                    "| R02 | 1 | todo | R01 | Repeat on arm64 | - |",
                    "| R03 | 1 | parked | R01 | Later | - |")
                expected = "ready" if state == "done" else "waiting"
                self.assertEqual(board["R02"].status(board), expected)
                self.assertEqual(board["R03"].status(board), "parked")

    def test_bad_edits(self):
        first = "| R01 | 1 | todo | - | First | - |"
        for other in (first, "| R02 | 1 | done | - | Second | - |",
                      "| R02 | 1 | doing | R01 | Second | Pat |",
                      "| R02 | 1 | todo | R99 | Second | - |",
                      "| R02 | 0 | todo | R01 | Second | - |",
                      "| R02 | 1 | todo | R02 | Second | - |"):
            with self.subTest(other=other), self.assertRaises(ValueError):
                self.fixture(first, other)

    def test_preview_decisions_are_independent(self):
        board = read_board(Path(__file__).parent)

        def ancestors(key):
            result = set()
            pending = list(board[key].needs)
            while pending:
                dep = pending.pop()
                if dep not in result:
                    result.add(dep)
                    pending.extend(board[dep].needs)
            return result

        gates = {"R10", "R11", "R12"}
        for key in gates:
            needs = ancestors(key)
            self.assertIn("R09", needs)
            self.assertFalse(needs & gates)
            self.assertNotIn("R13", needs)
            if key != "R10":
                self.assertNotIn("C03", needs)
        self.assertNotIn("S07", ancestors("R11"))
