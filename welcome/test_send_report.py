# SPDX-License-Identifier: GPL-2.0-or-later
"""The report sender, against a stand-in for the endpoint on this computer.

No test here can reach a live endpoint: every run names the stand-in, and the
checks of report-form.json and report-cloudflare.json read the files and
connect to nothing.
"""
import importlib.machinery
import importlib.util
import json
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SENDER = HERE / 'send-report'
REPORT = '''LumenStep hardware report 2

Computer: Northwind Aurora 14
Processor: Northwind Cascade 7 1260 (4 cores, 8 threads)
Wi-Fi: Intel Alder Lake-P PCH CNVi WiFi [8086:51f0], driver iwlwifi; interface present, switched on
Screen: 2880 × 1800, built in
LumenStep: 0.11.0
Kernel: 6.12.122+deb13-amd64
'''


def load():
    loader = importlib.machinery.SourceFileLoader('send_report', str(SENDER))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('send_report', loader))
    loader.exec_module(module)
    return module


class Sender(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.form = subprocess.Popen([sys.executable, '-IB', str(HERE / 'test/fake-form'), str(self.work)],
                                     stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.stop)
        self.assertEqual(self.form.stdout.readline().strip(), 'ready')
        # Nothing of the session that runs the test comes along, a proxy least of all.
        self.env = dict(PATH='/usr/bin:/bin', LANG='C.UTF-8', LUMEN_WELCOME_FORM=str(self.work / 'form.json'))
        self.json_env = dict(PATH='/usr/bin:/bin', LANG='C.UTF-8',
                             LUMEN_WELCOME_FORM=str(self.work / 'cloudflare.json'))

    def stop(self):
        self.form.terminate()
        self.form.wait(5)
        self.form.stdout.close()

    def send(self, text=REPORT, env=None):
        done = subprocess.run([str(SENDER)], input=text.encode(), capture_output=True, env=env or self.env,
                              timeout=60, cwd='/')
        # Sent or not, it has nothing to say.
        self.assertEqual((done.stdout, done.stderr), (b'', b''))
        return done.returncode

    def posts(self):
        try:
            return [json.loads(line) for line in (self.work / 'posts').read_text().splitlines()]
        except OSError:
            return []

    def answer(self, text):
        (self.work / 'answer').write_text(text)

    def configure(self, base='form.json', **changes):
        known = json.loads((self.work / base).read_text())
        known.update(changes)
        path = self.work / 'other.json'
        path.write_text(json.dumps(known))
        return dict(self.env, LUMEN_WELCOME_FORM=str(path))

    def test_one_post_carries_the_report_and_two_of_its_own_lines(self):
        self.assertEqual(self.send(), 0)
        (post,) = self.posts()
        self.assertEqual(post['path'], '/forms/d/e/made-up/formResponse')
        # The whole text, to the letter, and nothing the page did not show.
        self.assertEqual(post['answers'], {'entry.101': ['Northwind Aurora 14'], 'entry.202': ['0.11.0'],
                                           'entry.303': [REPORT]})
        headers = {name.lower(): value for name, value in post['headers'].items()}
        self.assertEqual(headers['content-type'], 'application/x-www-form-urlencoded')
        self.assertEqual(headers['user-agent'], 'LumenStep-hardware-report/1')
        # Nothing rides along that could tell one computer or person from another.
        self.assertEqual(sorted(headers), ['accept-encoding', 'connection', 'content-length', 'content-type', 'host',
                                           'user-agent'])

    def test_cloudflare_json_mode_posts_the_three_answers_as_json(self):
        self.assertEqual(self.send(env=self.json_env), 0)
        (post,) = self.posts()
        self.assertEqual(post['path'], '/v1/hardware')
        self.assertEqual(post['answers'], {
            'computer': 'Northwind Aurora 14',
            'version': '0.11.0',
            'report': REPORT,
        })
        headers = {name.lower(): value for name, value in post['headers'].items()}
        self.assertEqual(headers['content-type'], 'application/json')
        self.assertEqual(headers['user-agent'], 'LumenStep-hardware-report/1')
        self.assertEqual(sorted(headers), ['accept-encoding', 'connection', 'content-length', 'content-type', 'host',
                                           'user-agent'])

    def test_cloudflare_json_mode_blocks_redirects_and_handles_missing_lines_or_refusal(self):
        short = 'LumenStep hardware report 2\n\nMemory: 16 GB usable\n'
        self.assertEqual(self.send(short, env=self.json_env), 0)
        self.assertEqual(self.posts()[0]['answers'], {'computer': '', 'version': '', 'report': short})

        self.answer('elsewhere')
        self.assertEqual(self.send(env=self.json_env), 1)
        self.assertEqual([p['path'] for p in self.posts()], ['/v1/hardware', '/v1/hardware'])

        self.answer('refuse')
        self.assertEqual(self.send(env=self.json_env), 1)

    def test_a_report_without_those_lines_still_goes_whole(self):
        text = 'LumenStep hardware report 2\n\nMemory: 16 GB usable\n'
        self.assertEqual(self.send(text), 0)
        self.assertEqual(self.posts()[0]['answers'], {'entry.101': [''], 'entry.202': [''], 'entry.303': [text]})

    def test_a_form_that_does_not_take_it_is_a_report_not_sent(self):
        self.answer('refuse')
        self.assertEqual(self.send(), 1)
        self.assertEqual(len(self.posts()), 1)

    def test_the_report_is_never_carried_on_to_another_address(self):
        self.answer('elsewhere')
        self.assertEqual(self.send(), 1)
        self.assertEqual([post['path'] for post in self.posts()], ['/forms/d/e/made-up/formResponse'])

    def test_nobody_listening_is_a_report_not_sent(self):
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            free = probe.getsockname()[1]
        self.assertEqual(self.send(env=self.configure(url=f'http://127.0.0.1:{free}/formResponse')), 1)
        self.assertEqual(self.send(env=dict(self.env, LUMEN_WELCOME_FORM=str(self.work / 'none.json'))), 1)

    def test_a_slow_form_is_given_up_on(self):
        self.answer('slow 3')
        sender = load()
        sender.TIMEOUT = .5
        url, fields = sender.form(self.work / 'form.json')
        began = time.monotonic()
        with self.assertRaises(OSError):
            sender.post(url, fields, REPORT)
        self.assertLess(time.monotonic() - began, 2)

    def test_only_a_report_of_ordinary_size_is_sent(self):
        for text in ('', ' \n', 'Dear form,\n', 'x' + REPORT, REPORT + 'Notes: ' + 'x' * 20000 + '\n'):
            self.assertEqual(self.send(text), 1, text[:40])
        self.assertEqual(self.send(REPORT.encode().replace(b'2880', b'\xff\xfe').decode('latin-1')), 0)
        self.assertEqual(len(self.posts()), 1)

    def test_reports_travel_only_to_a_form_nobody_can_listen_in_on(self):
        sender = load()
        for url in ('http://192.0.2.1/formResponse', 'http://forms.example/formResponse', 'ftp://127.0.0.1/formResponse',
                    'file:///etc/passwd', 'formResponse', ''):
            with self.assertRaises(ValueError, msg=url):
                sender.form(self.configure(url=url)['LUMEN_WELCOME_FORM'])
            self.assertEqual(self.send(env=self.configure(url=url)), 1, url)
            with self.assertRaises(ValueError, msg=url):
                sender.form(self.configure(base='cloudflare.json', url=url)['LUMEN_WELCOME_FORM'])
        self.assertEqual(sender.form(self.configure(url='https://forms.example/formResponse')['LUMEN_WELCOME_FORM'])[0],
                         'https://forms.example/formResponse')
        self.assertEqual(
            sender.form(self.configure(base='cloudflare.json', url='https://telemetry.lumenstep.org/v1/hardware')['LUMEN_WELCOME_FORM']),
            ('https://telemetry.lumenstep.org/v1/hardware', 'json'),
        )
        # Invalid formats or mixed fields + format are rejected.
        for bad_cfg in (
            dict(url='https://telemetry.lumenstep.org/v1/hardware', format='xml'),
            dict(url='https://telemetry.lumenstep.org/v1/hardware', format='json', fields=dict(computer='c', version='v', report='r')),
            dict(url='https://telemetry.lumenstep.org/v1/hardware'),
        ):
            bad_path = self.work / 'bad.json'
            bad_path.write_text(json.dumps(bad_cfg))
            with self.assertRaises(ValueError, msg=str(bad_cfg)):
                sender.form(bad_path)
        # A form that has no name for one of the answers is not guessed at.
        for fields in (dict(report='entry.303'), dict(computer='entry.101', version='entry.202', report=''),
                       dict(computer='entry.101', version='entry.202', report='entry.303', name='entry.404')):
            self.assertEqual(self.send(env=self.configure(fields=fields)), 1, fields)
        self.assertEqual(self.posts(), [])

    def test_the_form_reports_go_to_is_written_in_one_place(self):
        # Read, never connected to.
        sender = load()
        url, fields = sender.form(sender.FORM)
        self.assertEqual(sender.FORM, HERE / 'report-form.json')
        self.assertRegex(url, r'^https://docs\.google\.com/forms/d/e/[\w-]+/formResponse$')
        self.assertEqual(sorted(fields), ['computer', 'report', 'version'])
        for name in fields.values():
            self.assertRegex(name, r'^entry\.\d+$')
        self.assertEqual(len(set(fields.values())), 3)

        cf_url, cf_target = sender.form(sender.CLOUDFLARE_FORM)
        self.assertEqual(sender.CLOUDFLARE_FORM, HERE / 'report-cloudflare.json')
        self.assertEqual(cf_url, 'https://telemetry.lumenstep.org/v1/hardware')
        self.assertEqual(cf_target, 'json')

        # Nothing else in Welcome knows where reports go.
        for path in [HERE / 'helper', HERE / 'report.py', SENDER, *(HERE / 'app').glob('*.[mh]')]:
            text = path.read_text(encoding='utf-8')
            self.assertNotIn('docs.google.com', text, path)
            self.assertNotIn('telemetry.lumenstep.org', text, path)
            self.assertNotRegex(text, r'entry\.\d', path)


if __name__ == '__main__':
    unittest.main()
