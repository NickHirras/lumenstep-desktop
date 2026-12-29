# SPDX-License-Identifier: GPL-2.0-or-later
"""Is a new ISO due? Run through `./lumen iso-due`.

    iso-due             Compare this checkout with the last published ISO.
    iso-due published   Print only the release that carries the last ISO.

An installer on a USB drive updates itself, and an installed system updates
daily, so most releases need no ISO of their own. This looks for what those
updates cannot reach. It changes nothing and publishes nothing. What it cannot
judge, such as how serious a fix is, it leaves to whoever reads it.
"""
import datetime
import email.utils
import json
import os
import subprocess
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
REPOSITORY = os.environ.get('GH_REPO') or 'NickHirras/lumenstep-desktop'
UBUNTU = 'http://archive.ubuntu.com/ubuntu/dists/resolute-updates/Release'
OLD_DAYS = 60
# Only an ISO brings changes here to a USB drive or to a first start.
LOOK = {
    'The live system or how it starts': [
        'iso/Containerfile.live', 'iso/assemble', 'iso/grub.cfg', 'installer/live', 'login/boot'],
    'What people meet before the first update': ['welcome', 'first-start'],
}


class Unknown(Exception):
    """Something the answer needs could not be found out."""


def run(*command):
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
    if done.returncode:
        raise Unknown(f'{" ".join(command[:3])}: {done.stderr.strip()}')
    return done.stdout


def newest_with_iso(releases):
    """The tag of the newest published release with an ISO or R2 receipt attached, or None."""
    carrying = [each for each in releases if not each['draft']
                and any(asset['name'].endswith(('-amd64.iso', '-amd64.iso.sha256')) for asset in each['assets'])]
    return max(carrying, key=lambda each: each['published_at'])['tag_name'] if carrying else None


def published():
    lines = run('gh', 'api', '--paginate', '--jq', '.[]', f'repos/{REPOSITORY}/releases?per_page=100')
    return newest_with_iso([json.loads(line) for line in lines.splitlines()])


def at(tag, path):
    """A file as it was in a release, or None if that release had no such file."""
    if not run('git', 'ls-tree', '--name-only', tag, '--', path).strip():
        return None
    return run('git', 'show', f'{tag}:{path}').strip()


def newer(one, other):
    return subprocess.run(['dpkg', '--compare-versions', one, 'gt', other], check=False).returncode == 0


def day(snapshot):
    return datetime.datetime.strptime(snapshot, '%Y%m%dT%H%M%SZ').replace(tzinfo=datetime.timezone.utc)


def ubuntu_release():
    """Ubuntu 26.04 LTS's current point release and when it came out."""
    with urllib.request.urlopen(UBUNTU, timeout=20) as answer:
        text = answer.read(4096).decode()
    fields = dict(line.split(': ', 1) for line in text.splitlines() if ': ' in line)
    return fields['Version'], email.utils.parsedate_to_datetime(fields['Date'])


def reasons(iso, updater, snapshot, base, now, ubuntu):
    """Why an ISO is due by rule. `iso` is the version the last one was made from."""
    if not updater:
        return [f'The installer on the {iso} ISO cannot update itself.']
    found = []
    if newer(base, iso):
        found.append(f'installer/base is {base}: USB drives made from the {iso} ISO are not offered this installer.')
    made = day(snapshot)
    age = (now - made).days
    if age > OLD_DAYS:
        found.append(f"The last ISO's Ubuntu packages are {age} days old.")
    if ubuntu and ubuntu[1] > made:
        found.append(f'Ubuntu {ubuntu[0]} came out after the last ISO was made.')
    return found


def report():
    tag = published()
    if not tag:
        print('A new ISO is due: no release carries one.')
        return
    now = datetime.datetime.now(datetime.timezone.utc)
    try:
        ubuntu = ubuntu_release()
    except (OSError, KeyError, ValueError) as problem:
        ubuntu = None
        print(f'Could not ask Ubuntu for its current release ({problem}). Check for a newer one by hand.\n')
    snapshot = at(tag, 'iso/snapshot')
    updater = at(tag, 'installer/app/update') is not None and snapshot is not None
    with open(os.path.join(ROOT, 'installer/base')) as file:
        base = file.read().strip()
    found = reasons(tag.removeprefix('v'), updater, snapshot, base, now, ubuntu)
    look = {title: run('git', 'log', '--no-merges', '--format=%h %s', f'{tag}..HEAD', '--', *paths).splitlines()
            for title, paths in LOOK.items()}
    print(f'The last published ISO is on {tag}.\n')
    if found:
        print('**A new ISO is due.**\n')
        print('\n'.join(f'- {each}' for each in found))
    elif any(look.values()):
        print('**No rule asks for a new ISO.** Decide from the changes below, which updates do not bring to a USB drive.')
    else:
        print('**No new ISO is due.**')
    for title, commits in look.items():
        if commits:
            print(f'\n{title}:\n')
            print('\n'.join(f'- {each}' for each in commits))
    print('\nA serious fix to a fresh or offline installation is a reason too. No rule here can see one.')
    # A new ISO is only as fresh as the snapshot in the release it is made from.
    with open(os.path.join(ROOT, 'iso/snapshot')) as file:
        current = file.read().strip()
    if reasons(tag.removeprefix('v'), True, current, tag.removeprefix('v'), now, ubuntu):
        print(f'\nMove iso/snapshot ({current}) forward before tagging, or the new ISO starts out old.')


def main(arguments):
    try:
        if arguments == ['published']:
            print(published() or '')
        elif not arguments:
            report()
        else:
            raise SystemExit(__doc__)
    except Unknown as problem:
        raise SystemExit(f'iso-due: {problem}') from None


if __name__ == '__main__':
    main(sys.argv[1:])
