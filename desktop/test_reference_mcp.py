# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline words, fonts and deep links for Dictionary and Fonts."""
import gzip
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import reference_mcp as ref

HARBOR = '''Harbor
    n 1: a sheltered port where ships can take on or discharge cargo
         [syn: {seaport}, {haven}]
    v 1: secretly shelter (as of fugitives or criminals)
    2: keep in one's possession; of animals
'''
ENTRIES = {
    'harbor': HARBOR,
    'paris': 'Paris\n    n 1: the capital and largest city of France\n',
    'run': 'run\n    n 1: a score in baseball\n    v 1: move fast on foot\n',
    'berry': 'berry\n    n 1: a small juicy fruit\n',
    'ice cream': 'ice cream\n    n 1: frozen dessert\n',
}
ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'


def number(value):
    digits = ''
    while True:
        digits = ALPHABET[value % 64] + digits
        value //= 64
        if not value:
            return digits


def dictzip(data, chunk=40):
    """The random-access gzip layout that dictd reads. Small chunks make entries cross them."""
    parts = []
    for at in range(0, len(data), chunk):
        packer = zlib.compressobj(9, zlib.DEFLATED, -15)
        parts.append(packer.compress(data[at:at + chunk]) + packer.flush(zlib.Z_FULL_FLUSH))
    table = struct.pack('<3H', 1, chunk, len(parts)) + b''.join(struct.pack('<H', len(p)) for p in parts)
    extra = b'RA' + struct.pack('<H', len(table)) + table
    header = b'\x1f\x8b\x08\x0c' + bytes(6) + struct.pack('<H', len(extra)) + extra + b'wn.dict\0'
    return header + b''.join(parts) + b'\x03\0' + struct.pack('<2I', zlib.crc32(data), len(data))


def write_dictionary(folder, name, entries, *, form='dictzip'):
    folder.mkdir(parents=True, exist_ok=True)
    data, lines = b'', []
    for word, body in sorted(entries.items()):
        raw = body.encode()
        lines.append(f'{word}\t{number(len(data))}\t{number(len(raw))}\n')
        data += raw
    (folder / f'{name}.index').write_text(''.join(lines))
    if form == 'plain':
        (folder / f'{name}.dict').write_bytes(data)
    else:
        (folder / f'{name}.dict.dz').write_bytes(dictzip(data) if form == 'dictzip' else gzip.compress(data))


class Fixture(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = Path(folder.name)
        patcher = mock.patch.object(ref, '_source_folders', lambda: [self.dir])
        patcher.start()
        self.addCleanup(patcher.stop)


class DictionaryTests(Fixture):
    def test_every_file_layout(self):
        for form in ('dictzip', 'gzip', 'plain'):
            with self.subTest(form=form):
                for old in self.dir.glob('*'):
                    old.unlink()
                write_dictionary(self.dir, 'wn', ENTRIES, form=form)
                found = ref.lookup_offline_dictionary('Harbor')
                self.assertTrue(found['ok'] and found['found'])
                self.assertEqual(found['part_of_speech'], 'noun')
                self.assertEqual(found['summary_one_line'],
                                 'noun · A sheltered port where ships can take on or discharge cargo')
                self.assertIn('secretly shelter', found['entries'][0]['definition'])

    def test_base_forms_and_casing(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        for asked, expected in {'harbors': 'Harbor', 'HARBOR': 'Harbor', 'berries': 'berry', 'paris': 'Paris',
                                'running': 'run', 'Ice  Cream': 'ice cream', "harbor’s": 'Harbor'}.items():
            with self.subTest(asked=asked):
                found = ref.lookup_offline_dictionary(asked)
                self.assertEqual((found['found'], found['headword']), (True, expected))
        self.assertTrue(ref.lookup_offline_dictionary('harbored')['summary_one_line'].startswith('verb · '))

    def test_accents_do_not_hide_a_word(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        for asked, expected in {'hárbor': 'Harbor', 'ha\u0301rbor': 'Harbor', 'bérries': 'berry', 'PARÍS': 'Paris'}.items():
            with self.subTest(asked=asked):
                self.assertTrue(ref.lexical_term(asked))
                found = ref.lookup_offline_dictionary(asked)
                self.assertEqual((found['found'], found['headword']), (True, expected))

    def test_a_word_filed_with_accents_is_found_without_them(self):
        write_dictionary(self.dir, 'wn', {
            'resume': 'resume\n    v 1: begin again\n', 'résumé': 'résumé\n    n 1: a summary of a career\n',
            'été': 'été\n    n 1: the warm season\n', 'École': 'École\n    n 1: a school\n'})
        for asked, expected in {'ete': 'été', 'ETE': 'été', 'e\u0301te\u0301': 'été', 'étè': 'été', 'etes': 'été',
                                'ecole': 'École', 'école': 'École', 'résumé': 'résumé', 'resume': 'resume'}.items():
            with self.subTest(asked=asked):
                found = ref.lookup_offline_dictionary(asked)
                self.assertEqual((found['found'], found['headword']), (True, expected))
        # Typed plainly, both words are meant. The one spelled that way comes first.
        self.assertEqual([entry['headword'] for entry in ref.lookup_offline_dictionary('resume')['entries']],
                         ['resume', 'résumé'])

    def test_an_index_in_any_order_gives_every_entry(self):
        write_dictionary(self.dir, 'wn', {
            'a': 'a\n    n 1: the first letter\n', 'harbor': 'harbor\n    n 1: a port\n',
            'hat': 'hat\n    n 1: worn on the head\n', 'zebra': 'zebra\n    n 1: a striped animal\n'})
        index = self.dir / 'wn.index'
        a, harbor, hat, zebra = index.read_text().splitlines()
        # Words that start alike are apart, a line is empty, and the last one has no end.
        again = harbor.replace('harbor', 'Harbor', 1).rpartition('\t')[0] + '\tH'
        index.write_text('\n'.join((harbor, zebra, '', 'x', a, hat, again)))
        for word in ('a', 'harbor', 'hat', 'zebra'):
            with self.subTest(word=word):
                self.assertEqual(ref.lookup_offline_dictionary(word)['headword'], word)
        [database] = ref._databases()
        self.assertEqual(len(database.lookup('harbor', 8)), 2)
        self.assertEqual(len(database.lookup('harbor', 1)), 1)
        for word in ('x', 'ha', 'harb', 'b'):
            self.assertEqual(database.lookup(word, 8), [], word)

    def test_missing_words_and_no_dictionaries(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        found = ref.lookup_offline_dictionary('zzyzx')
        self.assertEqual((found['ok'], found['found'], found['entries']), (True, False, []))
        for old in self.dir.glob('*'):
            old.unlink()
        with mock.patch.object(ref, '_fallback_folders', lambda: []):
            self.assertFalse(ref.lookup_offline_dictionary('harbor')['found'])

    def test_damaged_sources_are_skipped(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        write_dictionary(self.dir, 'aaa', ENTRIES)
        packed = self.dir / 'aaa.dict.dz'
        packed.write_bytes(packed.read_bytes()[:30])
        (self.dir / 'empty.index').touch()
        (self.dir / 'empty.dict').touch()
        (self.dir / 'junk.index').write_bytes(b'harbor\t!!\t??\nharbor\tA\t//////\nharbor\n')
        (self.dir / 'junk.dict').write_bytes(b'short')
        os.mkfifo(self.dir / 'pipe.dict')
        found = ref.lookup_offline_dictionary('harbor')
        self.assertEqual([entry['database'] for entry in found['entries']], ['WordNet'])

    def test_terms_worth_an_unasked_lookup(self):
        for term in ('harbor', 'ice cream', 'mother-in-law', "ship's", ' harbor '):
            self.assertTrue(ref.lexical_term(term), term)
        for term in ('', 'a1', '42', 'https://example.org', '/etc/passwd', 'one two three four', 'a\nb',
                     'x' * 49, 'me@example.org', 'foo_bar', None, 7, ['harbor']):
            self.assertEqual(ref.lexical_term(term), '', term)

    def test_the_index_goes_when_nobody_looks_anything_up(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        with mock.patch.multiple(ref, KEEP_SECONDS=.2, _keeper=None):
            self.assertTrue(ref.lookup_offline_dictionary('harbor')['found'])
            self.assertTrue(ref._loaded)
            keeper = ref._keeper
            if keeper:
                keeper.join(5)
            self.assertFalse(ref._loaded)
        self.assertTrue(ref.lookup_offline_dictionary('harbor')['found'])

    def test_no_subprocess_or_socket(self):
        write_dictionary(self.dir, 'wn', ENTRIES)
        with mock.patch('subprocess.Popen', side_effect=AssertionError), \
             mock.patch('socket.socket', side_effect=AssertionError):
            self.assertTrue(ref.lookup_offline_dictionary('harbor')['found'])


@unittest.skipUnless(Path('/usr/share/dictd/wn.index').is_file(), 'dict-wn is not installed')
class InstalledDictionaryTests(unittest.TestCase):
    def test_real_words_are_fast(self):
        ref.warm_offline_dictionary()
        times = []
        for word in ('harbor', 'lumen', 'Paris', 'serendipity', 'ice cream', 'zebra', 'set', 'running', 'abacus',
                     'naïve', 'naive', 'cafés', 'cafes', 'façade', 'facade'):
            started = time.perf_counter()
            found = ref.lookup_offline_dictionary(word)
            times.append(time.perf_counter() - started)
            self.assertTrue(found['found'] and found['summary_one_line'], word)
            self.assertLessEqual(len(found['summary_one_line']), ref.MAX_SUMMARY_CHARS)
        self.assertLess(sorted(times)[len(times) // 2], .025)

    def test_every_word_is_found_where_the_whole_index_has_it(self):
        for database in ref._databases():
            lines = database.keys[1:].split(b'\n')
            for line in lines[::4001]:
                key = line.partition(b'\t')[0]
                found = database.keys.find(b'\n' + key + b'\t')
                self.assertTrue(any(start <= found < end for start, end in database.runs[(key + b'\t')[:2]]), key)


def record(family, style='Regular', weight='80', spacing='', lang='en|el', file='/usr/share/fonts/a.ttf'):
    values = dict(family=family, style=style, weight=weight, slant='0', spacing=spacing, lang=lang, file=file)
    return '\x1f'.join(values.get(key, '') for key in ref._FONT_KEYS) + '\x1e'


class FontTests(unittest.TestCase):
    def setUp(self):
        listing = ''.join((
            record('Inter'), record('Inter', 'Bold', '200'),
            record('DejaVu Sans Mono', spacing='100'), record('DejaVu Serif'),
            record('Odd "Name'), record(''),
            record('Mine', file=f'{Path.home()}/.local/share/fonts/LumenFonts/mine.ttf'),
        )) + 'damaged'
        for patcher in (
            mock.patch.object(ref, '_font_cache', (0.0, [])),
            mock.patch.object(ref.subprocess, 'run',
                              return_value=subprocess.CompletedProcess([], 0, listing.encode())),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_list_and_filter(self):
        names = [row['family'] for row in ref.list_installed_font_families()]
        self.assertEqual(names, ['DejaVu Sans Mono', 'DejaVu Serif', 'Inter', 'Mine', 'Odd "Name'])
        self.assertEqual([r['family'] for r in ref.list_installed_font_families(category='mono')], ['DejaVu Sans Mono'])
        self.assertEqual([r['family'] for r in ref.list_installed_font_families('dejavu', limit=1)], ['DejaVu Sans Mono'])
        self.assertEqual([r['family'] for r in ref.list_installed_font_families('inter bold')], ['Inter'])
        with self.assertRaises(ValueError):
            ref.list_installed_font_families(category='wingding')

    def test_inspect(self):
        inter = ref.inspect_font_family('inter')
        self.assertEqual((inter['family'], inter['styles'], inter['spacing']),
                         ('Inter', ['Regular', 'Bold'], 'proportional'))
        self.assertEqual(ref.inspect_font_family('dejavuserif')['category'], 'serif')
        self.assertEqual(ref.inspect_font_family('Mine')['files'], ['~/.local/share/fonts/LumenFonts/mine.ttf'])
        self.assertIn('\\"', ref.inspect_font_family('Odd "Name')['css_family'])
        missing = ref.inspect_font_family('DejaVu')
        self.assertFalse(missing['ok'])
        self.assertEqual(missing['similar'], ['DejaVu Sans Mono', 'DejaVu Serif'])

    def test_fontconfig_failure(self):
        ref.subprocess.run.side_effect = subprocess.TimeoutExpired('fc-list', 15)
        with self.assertRaises(RuntimeError):
            ref.list_installed_font_families()

    def test_sample_text(self):
        self.assertEqual(ref.sanitize_sample_text(' Grumpy\n\twizards\x07 \x1b[1m '), 'Grumpy wizards [1m')
        self.assertLessEqual(len(ref.sanitize_sample_text('x' * 500)), 160)
        self.assertEqual(ref.sanitize_sample_text(None), '')


class DeepLinkTests(FontTests, Fixture):
    """Tool calls, chips and rows share one path to the apps."""

    def setUp(self):
        Fixture.setUp(self)
        FontTests.setUp(self)
        write_dictionary(self.dir, 'wn', ENTRIES)
        self.performed, self.launched, self.reply = [], [], None

    def perform(self, bus, operation, args):
        self.performed.append((bus, operation, args))
        return self.reply

    def launch(self, app, argv):
        self.launched.append((app, argv))

    def call(self, name, args=None, **options):
        return ref.dispatch_reference_mcp_tool(name, args, get_context=lambda bus: self.reply, perform=self.perform,
                                               launch=self.launch, **options)

    def activate(self, chip, **options):
        return ref.activate_reference_outcome(chip, perform=self.perform, launch=self.launch, **options)

    def test_tool_list(self):
        names = [tool['name'] for tool in ref.REFERENCE_MCP_TOOLS]
        self.assertEqual(len(names), 7)
        self.assertEqual(len(set(names)), 7)
        for tool in ref.REFERENCE_MCP_TOOLS:
            self.assertIn(tool['tier'], ('read', 'draft'))
            self.assertFalse(tool['inputSchema']['additionalProperties'])

    def test_closed_apps_start_with_flags(self):
        self.assertTrue(self.call('dictionary_open_word', {'word': 'harbors'})['ok'])
        self.assertEqual(self.launched.pop(), ('Dictionary', ['-Define', 'Harbor']))
        shown = self.call('fonts_open_specimen', {'family': 'inter', 'sample_text': ' Sea\nport ', 'size': 500})
        self.assertEqual((shown['ok'], shown['family'], shown['size']), (True, 'Inter', 68))
        self.assertEqual(self.launched.pop(), (
            'Fonts', ['-SelectFamily', 'Inter', '-SampleText', 'Sea port', '-SpecimenSize', '68']))

    def test_running_apps_change_in_place(self):
        self.reply = {'ok': True, 'word': 'harbor', 'found': True}
        self.assertTrue(self.call('dictionary_open_word', {'word': 'harbor'})['found'])
        self.assertEqual(self.performed.pop(), (ref.DICTIONARY_BUS, 'open_word', {'word': 'Harbor'}))
        self.assertEqual(self.launched, [('Dictionary', [])])
        self.reply = {'ok': False, 'error': 'Finish the open dialog in Fonts first.'}
        refused = self.call('fonts_open_specimen', {'family': 'Inter'})
        self.assertEqual(refused, {'ok': False, 'error': 'Finish the open dialog in Fonts first.'})

    def test_windows_and_lookup(self):
        for name in ('dictionary_get_active_window', 'fonts_get_active_window'):
            self.assertEqual(self.call(name), {'running': False})
        self.reply = {'running': True, 'headword': 'harbor'}
        self.assertEqual(self.call('dictionary_get_active_window')['headword'], 'harbor')
        self.assertTrue(self.call('dictionary_lookup', {'word': 'harbor'})['found'])
        self.assertEqual(self.call('fonts_list_families', {'query': 'inter'})['count'], 1)
        self.assertEqual((self.performed, self.launched), ([], []))

    def test_invalid_requests(self):
        for name, args in (('dictionary_open_word', {'word': ' \n'}), ('dictionary_lookup', {}),
                           ('fonts_inspect_family', {}), ('nope', {}),
                           ('fonts_open_specimen', {'family': 'Inter', 'size': 'big'})):
            with self.assertRaises(ValueError, msg=name):
                self.call(name, args)
        self.assertFalse(self.call('fonts_open_specimen', {'family': 'Nothing'})['ok'])
        self.assertEqual((self.performed, self.launched), ([], []))

    def test_lock(self):
        for tool in ref.REFERENCE_MCP_TOOLS:
            with self.assertRaises(PermissionError):
                self.call(tool['name'], {'word': 'harbor', 'family': 'Inter'}, is_locked=lambda: True)
        with self.assertRaises(RuntimeError):
            self.activate(ref.dictionary_outcome('harbor'), is_locked=lambda: True)
        self.assertEqual((self.performed, self.launched), ([], []))

    def test_chips_open_what_they_name(self):
        def chips(name, args):
            return ref.outcomes_for_reference_mcp_tool(name, args, self.call(name, args))

        chip, = chips('dictionary_lookup', {'word': 'harbors'})
        self.assertEqual((chip['label'], chip['action']), ('Open “Harbor” in Dictionary', 'open_dictionary'))
        self.assertTrue(self.activate(chip)['ok'])
        self.assertEqual(self.launched.pop(), ('Dictionary', ['-Define', 'Harbor']))
        self.assertEqual(chips('dictionary_lookup', {'word': 'zzyzx'}), [])
        chip, = chips('fonts_open_specimen', {'family': 'Inter', 'sample_text': 'Seaport'})
        self.assertEqual((chip['label'], chip['action']), ('Open Inter in Fonts', 'open_fonts'))
        self.assertTrue(self.activate(chip)['ok'])
        self.assertEqual(self.launched.pop(), ('Fonts', ['-SelectFamily', 'Inter', '-SampleText', 'Seaport']))
        self.assertEqual(len(chips('fonts_list_families', {'query': 'e'})), 3)
        self.assertEqual(chips('fonts_list_families', {}), [])
        self.assertEqual(chips('fonts_inspect_family', {'family': 'Nothing'}), [])

    def test_damaged_chips_do_nothing(self):
        for chip in (None, {}, {'action': 'open_dictionary'}, {'action': 'open_fonts', 'family': 3},
                     {'action': 'run', 'word': 'harbor'}):
            self.assertFalse(self.activate(chip)['ok'], chip)
        self.assertEqual((self.performed, self.launched), ([], []))


if __name__ == '__main__':
    unittest.main()
