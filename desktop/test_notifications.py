# SPDX-License-Identifier: GPL-2.0-or-later
import unittest

from notifications import History


def page(count, thread="proof", account="gallery"):
    return account, [dict(id=str(i), unread=True, title="Print proof", thread=thread)
                     for i in reversed(range(count))]


class NotificationTest(unittest.TestCase):
    def test_burst_and_reconnect(self):
        h = History()
        self.assertFalse(h.update({"a":page(1)}, 0))
        cues = [h.update({"a":page(i+2)}, 2*i) for i in range(12)]
        self.assertEqual(sum(cues), 1)
        self.assertEqual(len(h.groups()), 1)
        self.assertEqual(len(h.groups()[0]), 12)
        self.assertFalse(h.update({"a":("gallery", None)}, 30))
        self.assertFalse(h.update({"a":page(14)}, 135))
        self.assertTrue(h.update({"a":page(15)}, 256))
        self.assertFalse(h.update({}, 257))
        self.assertEqual(h.groups(), [])

    def test_identity_snapshot_and_silence(self):
        h = History()
        h.quiet = True
        h.update({"a":page(0),"b":page(0)}, 0)
        self.assertFalse(h.update({"a":page(1),"b":page(1)}, 1))
        self.assertEqual(len(h.groups()), 2)
        snapshot = list(h.entries)
        h.quiet = False
        self.assertFalse(h.update({"a":page(1),"b":page(1)}, 5))
        self.assertTrue(h.update({"a":page(2,"other"),"b":page(1)}, 6))
        h.mark(snapshot)
        self.assertEqual(len(h.groups()), 3)
        self.assertEqual(sum(h.new(g) for g in h.groups()), 1)
        h.mark(snapshot, True)
        self.assertEqual(list(h.entries), [("a","1")])
        self.assertFalse(h.update({"a":page(2,"other"),"b":page(1)}, 300))

    def test_account_replacement_with_same_source_and_ids(self):
        h = History()
        h.update({"a": page(0)}, 0)
        self.assertTrue(h.update({"a": page(1)}, 1))
        self.assertFalse(h.update({"a": page(2, account="studio")}, 300))
        self.assertFalse(h.entries)

    def test_bound(self):
        h = History()
        for n in range(205):
            h.update({"a": page(n)}, n)
        self.assertEqual(len(h.entries), 200)


if __name__ == "__main__":
    unittest.main()
