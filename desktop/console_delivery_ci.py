# SPDX-License-Identifier: GPL-2.0-or-later
"""One anonymous, read-only GitHub check in a disposable Python process."""
from contextlib import closing
from http.client import HTTPSConnection, HTTPException
import json
import re

REPOSITORY = 'NickHirras/lumenstep-desktop'
WEB = 'https://github.com/' + REPOSITORY
HOST = 'api.github.com'
LIMIT = 1024 * 1024
MAIN = 'Main packages at HEAD · '


def _get(path):
    # No netrc, proxy environment, redirect following, cookies or GitHub CLI.
    with closing(HTTPSConnection(HOST, timeout=6)) as client:
        client.request('GET', f'/repos/{REPOSITORY}/{path}', headers={
            'User-Agent': 'LumenStep-console', 'Accept': 'application/vnd.github+json'})
        response = client.getresponse()
        if response.status in (403, 429):
            raise PermissionError
        if response.status != 200:
            raise HTTPException
        data = response.read(LIMIT + 1)
        if len(data) > LIMIT:
            raise ValueError
        return json.loads(data)


def _field(value, pattern):
    if not isinstance(value, str) or not re.fullmatch(pattern, value):
        raise ValueError
    return value


def _date(value):
    return _field(value, r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z')[:16].replace('T', ' ') + ' UTC'


def _actions(head):
    runs = _get('actions/runs?per_page=10')['workflow_runs']
    if not isinstance(runs, list):
        raise ValueError
    matches = 0
    main = None
    lines = []
    for run in runs[:10]:
        sha = _field(run['head_sha'], '[0-9a-f]{40}')
        ident = _field(str(run['id']), '[1-9][0-9]{0,19}')
        state = _field(run.get('conclusion') or run['status'], '[a-z_]{1,32}')
        name = _field(run['name'], r'[a-zA-Z0-9 ._()/+-]{1,100}')
        branch = run.get('head_branch')
        ref = branch if isinstance(branch, str) and branch.isprintable() and len(branch) <= 100 else 'other ref'
        matches += sha == head
        if (sha == head and ref == 'main' and run.get('path') == '.github/workflows/packages.yml'
                and run.get('event') == 'push' and main is None):
            main = state.replace('_', ' ')
        lines += [f'{state.replace("_", " ")} · {name}',
                  f'{"HEAD · " if sha == head else ""}{sha[:12]} · {ref} · {_date(run["updated_at"])}',
                  f'{WEB}/actions/runs/{ident}', '']
    return [f'{matches} at local HEAD among {len(runs[:10])} recent runs',
            MAIN + (main or 'no recent push run'), '', *lines]


def _release():
    release = _get('releases/latest')
    tag = _field(release['tag_name'], r'v[0-9][0-9a-zA-Z.+~-]{0,80}')
    assets = release['assets']
    if not isinstance(assets, list):
        raise ValueError
    names = {item['name'] for item in assets if item['state'] == 'uploaded'}
    suite = 'trixie' if tag.startswith('v0.') else 'resolute'
    expected = {arch: f'lumenstep-{suite}-{tag[1:]}-{arch}.tar.gz' for arch in ('amd64', 'arm64')}
    expected.update({'APT': 'lumenstep-apt.tar.gz', 'checksums': 'SHA256SUMS'})
    missing = [label for label, name in expected.items() if name not in names]
    return [f'{tag} · {_date(release["published_at"])}',
            'Missing uploads · ' + ', '.join(missing) if missing else 'amd64, arm64, APT and checksums uploaded',
            'Asset names only. Signatures and deployment unchecked.', WEB + '/releases/tag/' + tag]


def check(head):
    for title, fetch in [('Recent Actions', lambda: _actions(head)), ('Latest release', _release)]:
        print(title, flush=True)
        try:
            lines = fetch()
        except PermissionError:
            print('GitHub refused or limited this request. Try later.', flush=True)
            return
        except OSError:
            print('Cannot reach GitHub. Check your connection.', flush=True)
            return
        except HTTPException:
            print('GitHub has no accessible result for this request.', flush=True)
        except (KeyError, TypeError, ValueError, RecursionError):
            print('Unexpected GitHub response. Try again later.', flush=True)
        else:
            print('\n'.join(lines), flush=True)


if __name__ == '__main__':
    import sys
    check(_field(sys.argv[1], '[0-9a-f]{40}'))
