# SPDX-License-Identifier: GPL-2.0-or-later
"""Measure browser chrome in a disposable Wayland session, via folio-browser-test."""
import argparse
from contextlib import contextmanager
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import time

import testenv
if __name__ == '__main__' and (
        not Path('/run/.containerenv').exists() or os.getuid() == 0
        or os.environ.get('XDG_RUNTIME_DIR') != '/tmp/folio-runtime'):
    raise SystemExit('Run desktop/folio-browser-test to start the disposable Wayland session.')
testenv.isolate(integration=__name__ == '__main__')

if __name__ == '__main__':
    from gi.repository import Gio, GLib
    from PIL import Image, ImageChops

    from appearance import DEFAULT_FONT_FAMILY, DEFAULT_FONT_SIZE, compute_palette
    from folio import _collection
    import toolkit


OUT = Path('/out')
HOME = Path('/tmp/folio-home')
PROGRAMS = {'chrome': 'google-chrome', 'chromium': 'chromium', 'firefox': 'firefox-esr'}
PHASES = (('default', None, 'light'), ('afterglow-light', 'afterglow', 'light'),
          ('salt-air-light', 'salt-air', 'light'), ('salt-air-dark', 'salt-air', 'dark'),
          ('reset', None, 'light'))
# Chosen inside the browser's tab strip and navigation bar, clear of page pixels.
# The fixed page starts well above y=200 and has one scheme indicator by its lower edge.
CHROME_REGIONS = {
    'tab-strip': (340, 8, 970, 29),
    'window-buttons': (1130, 7, 1273, 34),
    'nav-buttons': (12, 48, 105, 66),
    'address-field': (380, 48, 812, 66),
}
WINDOW_GLYPHS = {
    'minimize': (1160, 10, 1193, 30),
    'restore': (1193, 10, 1233, 30),
    'close': (1233, 10, 1273, 30),
}
PAGE_REGIONS = {'page': (0, 105, 1280, 735), 'page-scheme': (60, 755, 80, 760)}
MENU_REGION = (153, 34, 379, 390)
PAIRS = (('default', 'afterglow-light'), ('afterglow-light', 'salt-air-light'),
         ('salt-air-light', 'salt-air-dark'), ('salt-air-dark', 'reset'), ('default', 'reset'))
HTML = """<!doctype html>
<meta charset="utf-8">
<title>Folio browser fixture</title>
<style>
  html { background: #f4f1eb; color: #29241e; }
  body { margin: 32px; }
  #scheme { position: fixed; bottom: 32px; left: 32px; width: 80px; height: 24px; background: #cca752; }
  @media (prefers-color-scheme: dark) { #scheme { background: #445788; } }
</style>
<h1>Folio browser fixture</h1>
<p>A local page with fixed colors and a device appearance indicator in the lower left.</p>
<div id="scheme"></div>
"""


def until(check, description, seconds=18):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(.2)
    raise AssertionError(f'Timed out waiting for {description}. Windows: {windows()}')


def windows():
    return subprocess.check_output(['wlrctl', 'toplevel', 'list'], text=True, timeout=5)


def wait_for_fixture(browser):
    until(lambda: 'Folio browser fixture' in windows(), f'{browser} fixture window')


def publish(packs, pack, scheme):
    variant = packs[pack][scheme] if pack else None
    if variant:
        palette = compute_palette(scheme, variant['accent'], variant['tinted'], variant)
    else:
        palette = compute_palette(scheme)
    toolkit.publish(palette, variant['font'] if variant else DEFAULT_FONT_FAMILY, DEFAULT_FONT_SIZE)
    settings = Gio.Settings.new('org.gnome.desktop.interface')
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    def portal_ready():
        value, = bus.call_sync(
            'org.freedesktop.portal.Desktop', '/org/freedesktop/portal/desktop',
            'org.freedesktop.portal.Settings', 'Read',
            GLib.Variant('(ss)', ('org.freedesktop.appearance', 'color-scheme')),
            None, Gio.DBusCallFlags.NONE, 5000, None).unpack()
        return value == (1 if scheme == 'dark' else 2)

    until(portal_ready, f'portal scheme {scheme}')
    theme = settings.get_string('gtk-theme')
    print(f'  {pack or "default"} {scheme}: {theme}, platform accent {settings.get_string("accent-color")}')
    return theme


def key(*arguments):
    subprocess.run(['wtype', *arguments], check=True, timeout=10)


def open_page(url):
    key('-s', '80', '-M', 'ctrl', '-k', 'l', '-m', 'ctrl', '-s', '200')
    key('-d', '20', url, '-s', '120', '-k', 'Return', '-s', '150')


def move(dx, dy):
    subprocess.run(['wlrctl', 'pointer', 'move', str(dx), str(dy)], check=True, timeout=5)


def pointer(x, y, button=None):
    move(-5000, -5000)
    move(x, y)
    if button:
        time.sleep(.2)
        subprocess.run(['wlrctl', 'pointer', 'click', button], check=True, timeout=5)


def shot(path=None):
    data = subprocess.check_output(['grim', '-'], timeout=5)
    if path:
        path.write_bytes(data)
    with Image.open(BytesIO(data)) as image:
        assert image.size == (1280, 800), image.size
        return image.convert('RGB')


@contextmanager
def launch(browser, sample, folder):
    program = PROGRAMS[browser]
    profile = HOME / f'{browser}-profile'
    if browser == 'firefox':
        profile.mkdir()
        args = ['--no-remote', '--profile', str(profile), sample]
    else:
        args = ['--ozone-platform=wayland', '--no-first-run', '--no-default-browser-check',
                f'--user-data-dir={profile}', sample]
    with (folder / 'browser.log').open('w') as log:
        process = subprocess.Popen([program, *args], stdout=log, stderr=log, start_new_session=True)
        try:
            yield process
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


def difference(before, after, box):
    old, new = before.crop(box), after.crop(box)
    # Ignore channel deltas of at most three to exclude minor rasterization noise.
    pixels = sum(max(pixel) > 3 for pixel in ImageChops.difference(old, new).getdata())
    return {
        'changed_percent': round(100 * pixels / (old.width * old.height), 2),
        'before': '#%02x%02x%02x' % old.getpixel((old.width // 2, old.height // 2)),
        'after': '#%02x%02x%02x' % new.getpixel((new.width // 2, new.height // 2)),
    }


def glyph_pixels(screen):
    strip = screen.getpixel((1128, 20))
    return {name: sum(max(abs(c - bg) for c, bg in zip(pixel, strip)) > 60
                      for pixel in screen.crop(box).getdata())
            for name, box in WINDOW_GLYPHS.items()}


def context_menu(browser, folder, name, screen):
    pointer(145, 20, 'right')
    time.sleep(.4)
    menu = shot(folder / f'{name}-context.png')
    assert difference(screen, menu, MENU_REGION)['changed_percent'] > 10, f'{name}: tab context menu did not open'
    # Move inside the popup, then over another item to trigger hover.
    move(75, 22)
    time.sleep(.2)
    move(8, 22 if browser == 'firefox' else 36)
    time.sleep(.4)
    hovered = shot(folder / f'{name}-context-hover.png')
    hover = difference(menu, hovered, (250, 27, 375, 105))['changed_percent']
    pointer(650, 740, 'left')
    time.sleep(.4)
    return menu, hovered, hover


def measurements(browser, mode, folder, packs, process):
    screens = {}
    menus = {}
    hovers = {}
    hover_pixels = {}
    glyphs = {}
    themes = {}
    pointer(650, 740)
    for label, pack, scheme in PHASES:
        themes[label] = publish(packs, pack, scheme)
        wait_for_fixture(browser)
        assert process.poll() is None, f'{browser} exited during {label}'
        time.sleep(1.1)
        name = f'{mode}-{label}'
        screens[label] = shot(folder / f'{name}.png')
        glyphs[label] = glyph_pixels(screens[label])
        menus[label], hovers[label], hover_pixels[label] = context_menu(browser, folder, name, screens[label])
    report = {}
    for first, second in PAIRS:
        regions = {region: difference(screens[first], screens[second], rect)
                   for region, rect in (CHROME_REGIONS | PAGE_REGIONS).items()}
        regions['context-menu'] = difference(menus[first], menus[second], MENU_REGION)
        regions['context-hover'] = difference(hovers[first], hovers[second], MENU_REGION)
        transition = f'{first} → {second}'
        report[transition] = regions
        results = ', '.join(f'{region} {value["changed_percent"]:.1f}%' for region, value in regions.items())
        print(f'  {mode} {transition}: {results}')
    print(f'  {mode} context menu hover change: {hover_pixels}')
    output = {'gtk-themes': themes, 'pixels': report, 'hover_changed_percent': hover_pixels,
              'window_glyph_pixels': glyphs}
    (folder / f'{mode}.json').write_text(json.dumps(output, indent=2) + '\n')
    return output


def check(browser, mode, output):
    for label, percent in output['hover_changed_percent'].items():
        assert percent >= 2, f'{browser} {mode} {label}: tab context menu did not show hover'
    if mode == 'default':
        for label, glyphs in output['window_glyph_pixels'].items():
            assert min(glyphs.values()) >= 8, f'{browser} {label}: missing window control glyph: {glyphs}'
    for first, second in PAIRS:
        result = output['pixels'][f'{first} → {second}']
        # The fixture uses fixed author colors outside its media-query indicator.
        assert result['page']['changed_percent'] == 0, f'{browser} {mode}: fixed page changed'
        if mode == 'override-dark' or (first, second) == ('default', 'reset'):
            for region in CHROME_REGIONS:
                assert result[region]['changed_percent'] <= 2, (
                    f'{browser} {mode} {first} → {second}: {region} did not hold its colors')
        else:
            for region in ('tab-strip', 'window-buttons', 'context-menu', 'context-hover'):
                assert result[region]['changed_percent'] >= 40, (
                    f'{browser} {first} → {second}: {region} did not change with the Folio')
            toolbar = max(result[region]['changed_percent'] for region in ('nav-buttons', 'address-field'))
            assert toolbar >= (3 if browser == 'firefox' else 25), (
                f'{browser} {first} → {second}: toolbar controls did not change with the Folio')
        if mode == 'default':
            assert result['page-scheme']['after'] == ('#445788' if second.endswith('-dark') else '#cca752'), (
                f'{browser} {second}: page media query disagrees with the device scheme')


def choose_override(browser, folder, sample):
    url = 'about:addons' if browser == 'firefox' else 'chrome://settings/appearance'
    open_page(url)
    title = 'Add-ons Manager' if browser == 'firefox' else 'Settings - Appearance'
    until(lambda: title in windows(), f'{browser} appearance controls')
    time.sleep(.65)
    if browser == 'firefox':
        pointer(106, 280, 'left')  # Themes
        time.sleep(.65)
        shot(folder / 'appearance-before-override.png')
        pointer(877, 580, 'left')  # Dark → Enable
    else:
        shot(folder / 'appearance-before-override.png')
        pointer(866, 240, 'left')  # Use Classic
        time.sleep(.65)
        pointer(925, 346, 'left')  # Mode
        time.sleep(.3)
        key('-s', '80', '-k', 'Home', '-k', 'Down', '-k', 'Return', '-s', '150')  # Dark
    time.sleep(.65)
    shot(folder / 'appearance-after-override.png')
    open_page(sample)
    wait_for_fixture(browser)
    # With the desktop still light, a dark strip confirms the browser choice took.
    time.sleep(.7)
    assert max(shot().getpixel((650, 20))) < 100, f'{browser}: Dark override did not take'


def exercise(browser, sample, packs):
    folder = OUT / browser
    folder.mkdir()
    version = subprocess.check_output([PROGRAMS[browser], '--version'], text=True).strip()
    print(version)
    publish(packs, None, 'light')
    with launch(browser, sample, folder) as process:
        try:
            wait_for_fixture(browser)
            default = measurements(browser, 'default', folder, packs, process)
            choose_override(browser, folder, sample)
            override = measurements(browser, 'override-dark', folder, packs, process)
        except (AssertionError, subprocess.SubprocessError):
            shot(folder / 'failure.png')
            raise
        check(browser, 'default', default)
        check(browser, 'override-dark', override)
        print(f'PASS {browser}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('browsers', nargs='*', metavar='BROWSER', help='chrome, chromium, or firefox (default all)')
    options = parser.parse_args()
    if set(options.browsers) - PROGRAMS.keys():
        parser.error('browser must be chrome, chromium, or firefox')
    source = Path(toolkit.__file__)
    print(f'{source.name} SHA-256 {hashlib.sha256(source.read_bytes()).hexdigest()}')
    fixture = HOME / 'fixture.html'
    fixture.write_text(HTML)
    packs = {pack['id']: pack for pack in _collection()}
    failures = []
    for browser in dict.fromkeys(options.browsers or PROGRAMS):
        if not shutil.which(PROGRAMS[browser]):
            if browser == 'firefox' or (browser == 'chrome' and os.uname().machine != 'x86_64'):
                print(f'SKIP {browser}: no browser package for this image')
                continue
            raise RuntimeError(f'Missing required browser {PROGRAMS[browser]}')
        try:
            exercise(browser, fixture.as_uri(), packs)
        except (AssertionError, subprocess.SubprocessError) as error:
            failures.append(browser)
            print(f'FAIL {browser}: {error}')
    if failures:
        raise SystemExit(f'Browser acceptance failed: {", ".join(failures)}')


if __name__ == '__main__':
    main()
