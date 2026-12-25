# SPDX-License-Identifier: GPL-2.0-or-later
"""Small, deterministic vocabulary helpers for local Recall.

This module deliberately uses a reviewed word list rather than a model or an
external service. It adds a little semantic reach to the existing full-text
index while leaving document content and queries on the device.
"""
from __future__ import annotations

import re
import unicodedata


_WORD_RE = re.compile(r"[^\W_]+")
_MAX_GROUPS = 8
_STOP = frozenset({
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'can', 'could', 'did', 'do',
    'does', 'find', 'for', 'from', 'have', 'help', 'i', 'in', 'is', 'it',
    'looking', 'me', 'my', 'of', 'on', 'please', 'save', 'saved', 'show', 'that', 'the',
    'this', 'to', 'was', 'were', 'what', 'when', 'where', 'which', 'who',
    'with', 'would', 'you', 'your', 'about', 'search', 'recall', 'remember',
})

# concept, display category, recognized words and phrases
_TOPICS = (
    ('topictravel', 'Travel', ('travel', 'trip', 'vacation', 'holiday', 'flight', 'flights',
     'airline', 'airport', 'hotel', 'itinerary', 'passport', 'boarding pass', 'tickets', 'luggage', 'lodging', 'railway')),
    ('topicwork', 'Work', ('work', 'job', 'office', 'career', 'coworker', 'colleague',
     'meeting', 'agenda', 'minutes', 'client', 'deadline', 'employment', 'hiring')),
    ('topicfinance', 'Finance', ('finance', 'money', 'budget', 'bank', 'banking', 'tax',
     'taxes', 'receipt', 'receipts', 'expense', 'expenses', 'bill', 'payment', 'investment', 'invoice', 'invoices', 'refund', 'salary', 'pension')),
    ('topichealth', 'Health', ('health', 'medical', 'doctor', 'clinic', 'appointment',
     'dentist', 'hospital', 'medicine', 'medication', 'prescription', 'symptom', 'therapy', 'workout')),
    ('topichome', 'Home', ('home', 'house', 'repair', 'renovation', 'appliance', 'recipe',
     'cooking', 'garden', 'grocery', 'groceries', 'maintenance')),
    ('topiclearning', 'Learning', ('learn', 'learning', 'study', 'studying', 'course',
     'class', 'lecture', 'lesson', 'research', 'thesis', 'tutorial', 'textbook')),
    ('topicproject', 'Projects', ('project', 'proposal', 'plan', 'roadmap', 'design',
     'specification', 'spec', 'prototype', 'launch', 'milestone')),
    ('topicevent', 'Events', ('event', 'conference', 'concert', 'party', 'wedding',
     'ceremony', 'festival', 'reservation', 'invite', 'invitation')),
    ('topicfamily', 'Family', ('family', 'parent', 'parents', 'child', 'children',
     'birthday', 'school', 'daycare', 'relative')),
)

_KIND_RULES = {
    'recording': r'recordings?|transcripts?|transcription|(?:voice|audio) memos?',
    'article': r'articles?|read later|feeds?',
    'event': r'calendar|events?',
    'contact': r'contacts?|address book|phone number',
    'mail': r'e-?mails?|mail|messages?|inbox',
    'pdf': r'pdfs?',
    'note': r'notes?|notebook|text files?',
}
_INTENTS = {kind: re.compile(r'\b(?:' + rule + r')\b') for kind, rule in _KIND_RULES.items()}
_BY_WORD = {term: token for token, _, terms in _TOPICS for term in terms}
_PHRASES = {term: re.compile(r'\b' + term + r'\b') for term in _BY_WORD if ' ' in term}


def _fold(text):
    value = unicodedata.normalize('NFKD', text.casefold())
    return ''.join(ch for ch in value if not unicodedata.combining(ch))


def describe(title: str, body: str) -> tuple[str, str]:
    """Bound the scan and leave weak classifications and ties unfiled."""
    heading = _fold(title[:512])
    text = heading + ' ' + _fold(body[:16000])
    words = set(_WORD_RE.findall(text))
    title_words = set(_WORD_RE.findall(heading))
    for phrase, pattern in _PHRASES.items():
        if pattern.search(text):
            words.add(phrase)
        if pattern.search(heading):
            title_words.add(phrase)
    scores = {}
    concepts = []
    for token, category, terms in _TOPICS:
        matches = words.intersection(terms)
        if matches:
            concepts.append(token)
            scores[category] = len(matches), bool(title_words & matches)
    category = ''
    if scores:
        best = max(scores, key=lambda key: scores[key][0])
        score, in_title = scores[best]
        if (score > 1 or in_title) and sum(n == score for n, _ in scores.values()) == 1:
            category = best
    return ' '.join(concepts), category


def interpret(query: str) -> tuple[list[list[str]], set[str]]:
    """Return bounded AND groups of OR alternatives plus any explicit source filters."""
    text = _fold(query[:2048])
    kinds = set()
    for kind, pattern in _INTENTS.items():
        text, count = pattern.subn(' ', text)
        if count:
            kinds.add(kind)
    for phrase, pattern in _PHRASES.items():
        text = pattern.sub(' ' + _BY_WORD[phrase] + ' ', text)
    groups = []
    for word in dict.fromkeys(_WORD_RE.findall(text)):
        if word in _STOP:
            continue
        alternatives = [word]
        if word in _BY_WORD:
            alternatives.append(_BY_WORD[word])
        groups.append(alternatives)
        if len(groups) == _MAX_GROUPS:
            break
    # A bare source noun is still useful as an ordinary keyword.
    return (groups, kinds) if groups else ([], set())


def suggestion(category: str) -> str:
    """A filing hint only. The owner still chooses any move and its destination in Files."""
    if category in {name for _, name, _ in _TOPICS}:
        return f'Consider Documents/{category}'
    return ''
