# SPDX-License-Identifier: GPL-2.0-or-later
"""Which apps open a kind of file: the table, Debian's catalog and their order.

Everything here reads store/sample-catalog, an excerpt of the real trixie
catalog, and open/kinds.json. Run with `python3 -m unittest store/test_app_kinds.py`.
"""
import io
import json
import os
import shutil
import sys
import tarfile
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import app_kinds  # noqa: E402

LISTS = os.path.join(HERE, 'sample-catalog')
MIME = os.path.join(LISTS, 'mime')
TABLE = os.path.join(HERE, '..', 'open', 'kinds.json')
WORD = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'


class Lookup(unittest.TestCase):
    def setUp(self):
        self.cache = tempfile.mkdtemp(prefix='app-kinds-')
        self.addCleanup(shutil.rmtree, self.cache)

    def answer(self, kind, lists=LISTS, icons='/nonexistent', limit=8):
        return app_kinds.answer(kind, TABLE, lists, icons, MIME, self.cache, limit)

    def packages(self, kind, **options):
        return [app['package'] for app in self.answer(kind, **options)['apps']]

    def test_the_well_known_app_leads_for_office_documents(self):
        found = self.answer(WORD)
        self.assertEqual(found['kind'], 'word')
        self.assertTrue(found['catalog'])
        self.assertEqual([app['package'] for app in found['apps']],
                         ['libreoffice-writer', 'calligrawords', 'focuswriter'])
        first = found['apps'][0]
        self.assertTrue(first['curated'] and first['listed'])
        self.assertEqual((first['name'], first['desktop']), ('LibreOffice Writer', 'libreoffice-writer.desktop'))
        self.assertEqual(self.packages('application/vnd.ms-excel')[0], 'libreoffice-calc')
        self.assertEqual(self.packages('application/vnd.ms-powerpoint')[0], 'libreoffice-impress')
        self.assertEqual(self.packages('application/vnd.oasis.opendocument.text')[0], 'libreoffice-writer')

    def test_the_table_speaks_plainly_and_the_catalog_speaks_for_the_rest(self):
        first, second = self.answer(WORD)['apps'][:2]
        self.assertEqual(first['summary'], app_kinds.load_table(TABLE)['apps']['libreoffice-writer']['summary'])
        self.assertEqual((second['name'], second['curated']), ('Calligra Words', False))
        self.assertTrue(second['summary'])

    def test_apps_that_only_reach_a_document_through_its_zip_are_left_out(self):
        # An archive tool, a text editor and an e-book library all name .docx
        # in Debian's catalog. None of them is a way to read a letter.
        listed = self.packages(WORD)
        for package in ('xarchiver', 'tea', 'calibre', 'file-roller', 'nautilus'):
            self.assertNotIn(package, listed)
        # The e-book editor calls itself a word processor that opens .docx.
        # The table sets it aside for letters and keeps it for books.
        self.assertIn('calibre', self.packages('application/epub+zip'))
        self.assertNotIn('tetzle', self.packages('image/svg+xml'))
        self.assertEqual(self.packages('image/svg+xml'), ['inkscape', 'loupe'])

    def test_an_app_made_for_the_kind_comes_before_one_that_reads_it_in_passing(self):
        # Gnumeric opens the older and newer Excel spellings, Calligra fewer.
        apps = [{'package': name, 'name': name, 'id': name + '.desktop', 'categories': ['Spreadsheet'],
                 'types': types} for name, types in (
                     ('alpha', ['application/vnd.ms-excel']),
                     ('beta', ['application/vnd.ms-excel',
                               'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet']))]
        table = app_kinds.load_table(TABLE)
        _kind, found = app_kinds.apps_for('application/vnd.ms-excel', table, app_kinds.Types(MIME), apps)
        self.assertEqual([app['package'] for app in found], ['libreoffice-calc', 'beta', 'alpha'])

    def test_archive_tools_are_the_answer_for_an_archive(self):
        self.assertEqual(self.packages('application/x-java-archive'), ['file-roller', 'xarchiver'])

    def test_another_name_for_the_same_kind_finds_the_same_apps(self):
        self.assertEqual(self.packages('image/vnd.adobe.photoshop'), self.packages('image/x-psd'))
        self.assertEqual(self.packages('image/x-psd')[:2], ['gimp', 'krita'])
        self.assertEqual(self.packages('application/x-msword'), self.packages('application/msword'))

    def test_a_kind_is_found_through_what_it_inherits_from(self):
        found = self.answer('image/x-canon-cr2')
        self.assertEqual(found['kind'], 'raw')
        self.assertEqual(found['apps'][0]['package'], 'rawtherapee')

    def test_sound_and_video_fall_to_one_player(self):
        self.assertEqual(self.packages('audio/x-ms-wma'), ['vlc', 'mpv'])
        self.assertEqual(self.answer('video/x-matroska')['kind'], 'video')

    def test_the_long_tail_comes_from_the_catalog_alone(self):
        found = self.answer('application/x-sqlite3')
        self.assertEqual(found['kind'], '')
        self.assertEqual([(app['package'], app['curated']) for app in found['apps']], [('sqlitebrowser', False)])
        self.assertEqual(self.packages('application/x-dia-diagram'), ['dia'])

    def test_nothing_opens_this(self):
        found = self.answer('application/vnd.jgraph.mxfile')
        self.assertEqual((found['catalog'], found['apps']), (True, []))

    def test_never_online_leaves_the_table(self):
        empty = os.path.join(self.cache, 'no-lists')
        found = self.answer(WORD, lists=empty)
        self.assertFalse(found['catalog'])
        self.assertEqual([(app['package'], app['listed'], app['icon']) for app in found['apps']],
                         [('libreoffice-writer', False, '')])
        self.assertTrue(found['apps'][0]['name'] and found['apps'][0]['summary'])
        self.assertEqual(self.answer('application/x-sqlite3', lists=empty)['apps'], [])

    def test_the_list_is_short(self):
        self.assertEqual(len(self.packages(WORD, limit=2)), 2)
        self.assertLessEqual(len(self.packages('image/png')), 8)

    def test_a_program_is_never_a_kind_with_apps_in_the_table(self):
        table = app_kinds.load_table(TABLE)
        types = app_kinds.Types(MIME)
        for kind in sum(table['programs'].values(), []):
            self.assertIsNone(app_kinds.kind_for(kind, table, types), kind)

    def test_every_app_the_table_names_has_words_and_a_launcher(self):
        table = app_kinds.load_table(TABLE)
        for kind in table['kinds']:
            self.assertTrue(kind['apps'], kind['id'])
            for package in kind['apps']:
                words = table['apps'][package]
                self.assertTrue(words['name'] and words['summary'] and words['desktop'].endswith('.desktop'))

    def test_pictures_come_unpacked_or_from_the_archive_apt_fetched(self):
        icons = os.path.join(self.cache, 'icons-on-disk')
        folder = os.path.join(icons, 'debian-trixie-main', '64x64')
        os.makedirs(folder)
        picture = b'\x89PNG\r\n\x1a\nsample'
        with open(os.path.join(folder, 'libreoffice-writer_libreoffice-writer.png'), 'wb') as out:
            out.write(picture)
        first = self.answer(WORD, icons=icons)['apps'][0]
        self.assertEqual(first['icon'], os.path.join(folder, 'libreoffice-writer_libreoffice-writer.png'))

        # No unpacked pictures: the few wanted come out of the archive, once.
        lists = os.path.join(self.cache, 'lists')
        shutil.copytree(LISTS, lists)
        archive = os.path.join(lists, 'deb.debian.org_debian_dists_trixie_main_dep11_icons-64x64.tar.gz')
        with tarfile.open(archive, 'w:gz') as bundle:
            for name, data in (('org.inkscape.Inkscape.png', picture), ('../escape.png', picture),
                               ('inkscape_org.inkscape.Inkscape.png', picture),
                               ('loupe_org.gnome.Loupe.png', b'not a picture')):
                member = tarfile.TarInfo('./' + name)
                member.size = len(data)
                bundle.addfile(member, io.BytesIO(data))
        apps = self.answer('image/svg+xml', lists=lists)['apps']
        self.assertEqual([app['package'] for app in apps], ['inkscape', 'loupe'])
        self.assertTrue(apps[0]['icon'].startswith(self.cache) and apps[0]['icon'].endswith('.png'))
        with open(apps[0]['icon'], 'rb') as unpacked:
            self.assertEqual(unpacked.read(), picture)
        self.assertEqual(apps[1]['icon'], '')
        self.assertFalse(os.path.exists(os.path.join(self.cache, 'escape.png')))

    def test_the_catalog_is_read_once_and_again_when_it_changes(self):
        lists = os.path.join(self.cache, 'lists')
        shutil.copytree(LISTS, lists)
        self.assertEqual(self.packages('application/x-dia-diagram', lists=lists), ['dia'])
        index = os.path.join(self.cache, 'app-kinds.json')
        self.assertTrue(os.path.isfile(index))
        stamp = os.stat(index).st_mtime_ns
        self.assertEqual(self.packages('application/x-dia-diagram', lists=lists), ['dia'])
        self.assertEqual(os.stat(index).st_mtime_ns, stamp)
        source = [name for name in os.listdir(lists) if name.endswith('.yml')][0]
        with open(os.path.join(lists, source), 'a', encoding='utf-8') as catalog:
            catalog.write('---\nType: desktop-application\nID: org.example.Sketch\nPackage: sample-sketch\n'
                          'Name:\n  C: Sample Sketch\nSummary:\n  C: Draw diagrams\nCategories:\n- Graphics\n'
                          'Launchable:\n  desktop-id:\n  - org.example.Sketch.desktop\n'
                          'Provides:\n  mediatypes:\n  - application/x-dia-diagram\n')
        self.assertEqual(sorted(self.packages('application/x-dia-diagram', lists=lists)), ['dia', 'sample-sketch'])


class Reader(unittest.TestCase):
    def test_store_catalog_includes_apps_without_file_types_only_for_editions(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, 'ubuntu_dep11_Components-arm64.yml')
            with open(path, 'w', encoding='utf-8') as metadata:
                metadata.write(
                    '---\nFile: DEP-11\nOrigin: ubuntu\n---\nType: desktop-application\n'
                    'ID: org.example.Calculator\nPackage: calc\nName:\n  C: Calculator\n'
                    '---\nType: desktop-application\nID: org.example.Game\nPackage: game\n'
                    'Name:\n  C: Game\nProvides:\n  binaries:\n  - game\n'
                    '---\nType: font\nID: org.example.Font\nPackage: sample-font\nName:\n  C: Font\n')
            # Both modes can share a cache directory without changing which
            # apps the file opener considers.
            for _ in range(2):
                self.assertEqual(app_kinds.load_catalog(tmp, tmp), ([], True))
                apps, present = app_kinds.load_catalog(tmp, tmp, all_apps=True)
                self.assertTrue(present)
                self.assertEqual([(a['id'], a['package'], a['types']) for a in apps],
                                 [('org.example.Calculator', 'calc', []), ('org.example.Game', 'game', [])])

    def test_the_reader_takes_what_it_needs_and_nothing_else(self):
        # In the shape Debian writes: a long line continues on the next, indented.
        text = ('---\nFile: DEP-11\nVersion: \'1.0\'\nOrigin: sample\n---\nType: desktop-application\n'
                'ID: org.example.App\nPackage: sample-app\nName:\n  C: "Sample: App"\n  de: Beispiel\n'
                'Summary:\n  C: Reads\n    things\nCategories:\n- Office\n- WordProcessor\n'
                'Icon:\n  cached:\n  - name: sample-app_app.png\n    width: 64\n    height: 64\n'
                'Launchable:\n  desktop-id:\n  - org.example.App.desktop\n'
                'Provides:\n  binaries:\n  - sample\n  mediatypes:\n  - text/x-sample\n  - application/x-sample\n'
                '---\nType: font\nID: org.example.Font\nPackage: sample-font\nName:\n  C: Font\n')
        apps = app_kinds.read_catalog(text)
        self.assertEqual(len(apps), 1)
        app = apps[0]
        self.assertEqual((app['package'], app['name'], app['summary']), ('sample-app', 'Sample: App', 'Reads things'))
        self.assertEqual(app['types'], ['text/x-sample', 'application/x-sample'])
        self.assertEqual(app['desktop'], 'org.example.App.desktop')
        self.assertEqual(app['categories'], ['Office', 'WordProcessor'])
        self.assertEqual(app_kinds.read_catalog(text, ('de', 'C'))[0]['name'], 'Beispiel')

    def test_the_command_refuses_what_is_not_a_kind(self):
        out = io.StringIO()
        with redirect_stdout(out):
            status = app_kinds.main(['--type', '../../etc/passwd', '--table', TABLE])
        self.assertEqual(status, 2)
        self.assertEqual(json.loads(out.getvalue())['apps'], [])


if __name__ == '__main__':
    unittest.main()
