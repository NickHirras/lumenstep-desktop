# SPDX-License-Identifier: GPL-2.0-or-later
"""Standalone tests for Recall's deterministic concept vocabulary."""
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from recall_concepts import describe, interpret, suggestion


class DescribeTests(unittest.TestCase):
    def test_travel_classification_and_stable_ascii_concept(self):
        tokens, category = describe('Summer itinerary', 'Book a hotel and check the flight.')
        self.assertEqual(category, 'Travel')
        self.assertEqual(tokens, 'topictravel')
        self.assertRegex(tokens, r'^[a-z0-9 ]+$')

    def test_multiple_categories_are_indexed_but_tie_is_uncertain(self):
        tokens, category = describe('Trip budget', 'Flight costs, receipt records, and the project budget are here.')
        self.assertIn('topictravel', tokens.split())
        self.assertIn('topicfinance', tokens.split())
        self.assertEqual(category, '')

    def test_single_body_mention_does_not_force_category(self):
        self.assertEqual(describe('Weekly notes', 'Maybe plan a trip next year.'), ('topictravel topicproject', ''))

    def test_normalization_and_empty_input(self):
        self.assertEqual(describe('Café itinerary', 'Hotel reservation'), ('topictravel topicevent', 'Travel'))
        self.assertEqual(describe('', ''), ('', ''))


class InterpretTests(unittest.TestCase):
    def test_conversational_scaffolding_removed_and_synonym_kept(self):
        groups, kinds = interpret('Where did I save my vacation plan?')
        flat = [token for group in groups for token in group]
        self.assertIn('topictravel', flat)
        self.assertIn('vacation', flat)
        self.assertNotIn('where', flat)
        self.assertNotIn('save', flat)
        self.assertEqual(kinds, set())

    def test_kind_filter_for_plain_language_source_request(self):
        groups, kinds = interpret('show me the calendar event about the launch')
        self.assertIn('event', kinds)
        self.assertTrue(groups)
        self.assertIn('topicproject', [token for group in groups for token in group])

    def test_multiword_intent_and_non_ascii_input_are_safe(self):
        groups, _kinds = interpret('find my boarding pass for Montréal')
        self.assertIn('topictravel', [token for group in groups for token in group])
        self.assertTrue(all(re.fullmatch(r'[a-z0-9]+', word) for group in groups for word in group))

    def test_size_is_bounded_and_groups_are_and_alternatives_are_or(self):
        groups, _kinds = interpret('please find my work meeting budget travel itinerary health report and notes')
        self.assertLessEqual(len(groups), 8)
        self.assertTrue(all(1 <= len(group) <= 3 for group in groups))

    def test_unrecognized_query_has_no_kind_filter(self):
        groups, kinds = interpret('orbital zephyr')
        self.assertEqual(groups, [['orbital'], ['zephyr']])
        self.assertEqual(kinds, set())


class SuggestionTests(unittest.TestCase):
    def test_known_categories_get_display_only_filing_hint(self):
        hint = suggestion('Travel')
        self.assertIn('Documents/Travel', hint)
        self.assertEqual(suggestion(''), '')
        self.assertEqual(suggestion('Unknown'), '')


if __name__ == '__main__':
    unittest.main()
