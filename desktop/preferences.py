# SPDX-License-Identifier: GPL-2.0-or-later
"""Profile-scoped preferences for the desktop, dock and default applications."""
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from gi.repository import Gio, GLib
from catalog import STOCK
from dock_place import POSITIONS, TABLET_MODES
from open_claims import ENTRY as OPENER_ENTRY

PROFILE = Path.home() / '.config/lumenstep-desktop.json'
ASK_RESTORE = 'Ask to restore previous session'
ALWAYS_RESTORE = 'Always restore previous session'
LEGACY_RESTORE = 'Restore my previous session'
RESTORE = ASK_RESTORE
RESTORE_MODES = (ASK_RESTORE, ALWAYS_RESTORE)
SIZES = {'Small': 32, 'Medium': 40, 'Large': 52}

# Broken or bare X11 stock GNUstep desktop entries suppressed by catalog.py.
SUPPRESSED_DESKTOP_IDS = {'Cynthiune.desktop', 'ViewPDF.desktop', 'Zipper.desktop'}

# Core everyday roles. Primary MIME may be '@terminal', a single MIME string,
# or a tuple of candidate primary MIMEs (first with installed handlers wins,
# while all listed primary + companion MIMEs are updated when supported).
DEFAULT_CATEGORIES = [
    ('Terminal', '@terminal', ()),
    ('Web links', 'x-scheme-handler/https', ('x-scheme-handler/http', 'text/html', 'application/xhtml+xml')),
    ('Email', 'x-scheme-handler/mailto', ()),
    ('Folders', 'inode/directory', ()),
    ('Plain text', 'text/plain', ()),
    ('Markdown', 'text/markdown', ('text/x-markdown',)),
    ('PDF', 'application/pdf', ()),
    ('Images', ('image/png', 'image/jpeg'), (
        'image/jpeg', 'image/png', 'image/webp', 'image/tiff', 'image/gif',
        'image/bmp', 'image/avif', 'image/heif',
    )),
    ('Audio', 'audio/mpeg', (
        'audio/flac', 'audio/ogg', 'audio/x-wav', 'audio/wav', 'audio/mp4',
        'audio/vnd.wave', 'audio/x-opus+ogg', 'audio/x-aiff', 'audio/basic',
        'audio/x-m4b', 'audio/x-mpegurl', 'audio/x-scpls',
    )),
    ('Video & streams', ('video/mp4', 'application/vnd.apple.mpegurl', 'video/mp2t'), (
        'video/mp4', 'video/x-matroska', 'video/webm', 'video/quicktime',
        'video/vnd.avi', 'video/x-msvideo', 'video/ogg', 'video/mpeg', 'video/x-ms-wmv',
        'video/x-flv', 'video/3gpp', 'video/3gpp2',
        'video/mp2t', 'application/vnd.apple.mpegurl', 'application/x-mpegurl',
    )),
    ('Feeds', 'text/x-opml', ('text/x-opml+xml', 'application/rss+xml', 'application/atom+xml')),
    ('Calendar', 'text/calendar', ()),
    ('Contacts', 'text/vcard', ('text/x-vcard',)),
    ('Font files', 'font/ttf', ('font/otf', 'font/woff', 'font/woff2')),
    ('Archives', ('application/zip', 'application/x-tar', 'application/gzip'), (
        'application/zip', 'application/gzip', 'application/x-tar',
        'application/x-compressed-tar', 'application/x-7z-compressed',
        'application/x-xz', 'application/x-xz-compressed-tar',
        'application/x-bzip2', 'application/x-bzip-compressed-tar',
        'application/zstd', 'application/x-zstd-compressed-tar',
        'application/vnd.rar', 'application/x-rar', 'application/x-cpio',
    )),
    ('Packages', 'application/vnd.debian.binary-package', (
        'application/vnd.flatpak', 'application/vnd.flatpak.ref', 'application/vnd.flatpak.repo',
    )),
]

CORE_SCHEMES = {'http', 'https', 'mailto'}
DEFAULT_CATEGORY_KEYS = frozenset(title for title, _, _ in DEFAULT_CATEGORIES)


def is_default_setting_key(key):
    return (
        isinstance(key, str)
        and (
            key in DEFAULT_CATEGORY_KEYS
            or key == 'defaults.reset'
            or key.startswith(('scheme:', 'mime:'))
        )
    )


def _user_config_dir():
    raw = os.environ.get('XDG_CONFIG_HOME')
    return Path(raw) if raw else (Path.home() / '.config')


def _user_terminal_list_path():
    return _user_config_dir() / 'lumenstep-xdg-terminals.list'


def _user_mimeapps_path():
    return _user_config_dir() / 'mimeapps.list'


def _split_env_dirs(env_key, defaults):
    raw = os.environ.get(env_key, '')
    parts = [p for p in raw.split(':') if p] if raw else list(defaults)
    return [Path(p) for p in parts]


def _terminal_config_paths():
    cfg_home = _user_config_dir()
    cfg_dirs = _split_env_dirs('XDG_CONFIG_DIRS', ['/etc/xdg'])
    data_dirs = _split_env_dirs('XDG_DATA_DIRS', ['/usr/local/share', '/usr/share'])
    raw_dt = os.environ.get('XDG_CURRENT_DESKTOP', 'LumenStep')
    desktops = [t.strip().lower() for t in raw_dt.split(':') if t.strip()] or ['lumenstep']

    paths = []
    for base in [cfg_home, *cfg_dirs]:
        for dt in desktops:
            paths.append(base / f'{dt}-xdg-terminals.list')
        paths.append(base / 'xdg-terminals.list')
    for base in data_dirs:
        sub = base / 'xdg-terminal-exec'
        for dt in desktops:
            paths.append(sub / f'{dt}-xdg-terminals.list')
        paths.append(sub / 'xdg-terminals.list')
    return paths


def _read_configured_terminal_ids():
    excluded = set()
    ordered = []
    for path in _terminal_config_paths():
        if not path.is_file():
            continue
        try:
            lines = path.read_text(encoding='utf-8', errors='replace').splitlines()
        except OSError:
            continue
        for raw in lines:
            item = raw.strip()
            if not item or item.startswith('#') or (item.startswith('[') and item.endswith(']')):
                continue
            prefix = ''
            if item[0] in ('+', '-'):
                prefix, item = item[0], item[1:].strip()
            base_id = item.split(':', 1)[0]
            if not base_id.endswith('.desktop'):
                base_id += '.desktop'
            if prefix == '-':
                excluded.add(base_id)
                continue
            if base_id not in excluded and base_id not in ordered:
                ordered.append(base_id)
    return ordered, excluded


def _read_user_overridden_mimes():
    path = _user_mimeapps_path()
    if not path.is_file():
        return set()
    kf = GLib.KeyFile()
    try:
        kf.load_from_file(str(path), GLib.KeyFileFlags.NONE)
        keys, _ = kf.get_keys('Default Applications')
        return set(keys or ())
    except GLib.Error:
        return set()


def _app_categories(app):
    getter = getattr(app, 'get_categories', None)
    raw = getter() if callable(getter) else None
    if not isinstance(raw, str):
        return set()
    return {c.strip() for c in raw.split(';') if c.strip()}


def _is_hidden_or_nodisplay(app):
    should_show = getattr(app, 'should_show', None)
    if callable(should_show):
        shown = should_show()
        if type(shown) is bool and not shown:
            return True
    get_nodisplay = getattr(app, 'get_nodisplay', None)
    if callable(get_nodisplay):
        nd = get_nodisplay()
        if type(nd) is bool and nd:
            return True
    return False


def _should_exclude_choice(app, installed_ids):
    app_id = app.get_id() or ''
    # lumen-open's stand-in for kinds no app opens is not an app to choose.
    if app_id == OPENER_ENTRY:
        return True
    filename = getattr(app, 'get_filename', lambda: None)() or ''
    if filename != f'/usr/share/applications/{app_id}':
        return False
    if app_id in SUPPRESSED_DESKTOP_IDS:
        return True
    stem = app_id.removesuffix('.desktop')
    if stem in STOCK and f'org.lumenstep.{STOCK[stem]}.desktop' in installed_ids:
        return True
    return False


def _mime_description(mime):
    try:
        desc = Gio.content_type_get_description(mime) or ''
    except Exception:
        desc = ''
    desc = desc.strip()
    if not desc:
        return mime
    return desc[0].upper() + desc[1:]


def load(personal, programs):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict):
                size, position = data.get('size'), data.get('position')
                if size in (38, 45):
                    size = 32 if size == 38 else 40
                app = data.get('startup')
                if app == 'TextEdit':
                    app = 'Editor'
                elif app == LEGACY_RESTORE:
                    app = ASK_RESTORE
                return (size if size in SIZES.values() else 40,
                        app if isinstance(app, str) and app in (*programs, 'None', *RESTORE_MODES) else 'Automatic',
                        data.get('dodge') is True,
                        position if position in POSITIONS else 'bottom')
        except FileNotFoundError:
            return 40, ASK_RESTORE, False, 'bottom'
        except (ValueError, OSError):
            pass
    return 40, 'Automatic', False, 'bottom'


def load_tablet_dock(personal):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict) and data.get('tablet_dock') in TABLET_MODES:
                return data['tablet_dock']
        except (ValueError, OSError):
            pass
    return TABLET_MODES[0]


def load_web_suggestions(personal):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict) and 'web_suggestions' in data:
                return bool(data['web_suggestions'])
        except (ValueError, OSError):
            pass
    return bool(personal)


def load_terminal_exit_warning(personal):
    if personal:
        try:
            data = json.loads(PROFILE.read_text())
            if isinstance(data, dict) and 'terminal_exit_warning' in data:
                return bool(data['terminal_exit_warning'])
        except (ValueError, OSError):
            pass
    return True


class Preferences:
    _is_preferences = True

    def __init__(self, desktop, personal, programs):
        self.desktop, self.personal = desktop, personal
        self.size, self.startup, self.dodge, self.position = load(personal, programs)
        self.tablet_dock = load_tablet_dock(personal)
        self.web_suggestions = load_web_suggestions(personal)
        self.terminal_exit_warning = load_terminal_exit_warning(personal)
        self.startups = [ASK_RESTORE, ALWAYS_RESTORE, 'None', 'Automatic', *programs]
        self.choices = {}
        self.companions = {}
        self.sections = {'common': [], 'protocols': [], 'types': [], 'hasCustom': False}

    def _choices_for_mimes(self, mimes, visible_apps, installed_ids):
        merged = []
        for mime in mimes:
            for app in Gio.AppInfo.get_all_for_type(mime):
                if not _should_exclude_choice(app, installed_ids) and not any(app.equal(a) for a in merged):
                    merged.append(app)
            for app in visible_apps:
                if mime in (app.get_supported_types() or ()) and not any(app.equal(a) for a in merged):
                    if not _should_exclude_choice(app, installed_ids):
                        merged.append(app)
        return merged

    def _terminal_choices(self, all_apps, installed_ids):
        terms = []
        for app in all_apps:
            if _should_exclude_choice(app, installed_ids):
                continue
            app_id = app.get_id() or ''
            cats = _app_categories(app)
            if 'TerminalEmulator' not in cats and app_id != 'org.lumenstep.terminal.desktop':
                continue
            if _is_hidden_or_nodisplay(app) and app_id != 'org.lumenstep.terminal.desktop':
                continue
            if not any(app.equal(a) for a in terms):
                terms.append(app)
        terms.sort(key=lambda a: (
            0 if (a.get_id() or '') == 'org.lumenstep.terminal.desktop' else 1,
            (a.get_display_name() or '').casefold(),
            a.get_id() or '',
        ))
        return terms

    def _current_terminal_index(self, choices):
        if not choices:
            return -1
        configured, excluded = _read_configured_terminal_ids()
        by_id = {(a.get_id() or ''): i for i, a in enumerate(choices)}
        for desktop_id in configured:
            if desktop_id in by_id:
                return by_id[desktop_id]
        if 'org.lumenstep.terminal.desktop' in by_id and 'org.lumenstep.terminal.desktop' not in excluded:
            return by_id['org.lumenstep.terminal.desktop']
        for i, app in enumerate(choices):
            if (app.get_id() or '') not in excluded:
                return i
        return -1

    def _register_entry(self, result, key, primary_mime, choices, current_index, companions=()):
        self.choices[key] = (primary_mime, choices)
        self.companions[key] = tuple(companions)
        result[key] = dict(names=[app.get_display_name() for app in choices], index=current_index)

    def defaults(self):
        result = {}
        self.choices = {}
        self.companions = {}
        common_rows = []
        protocol_rows = []
        type_rows = []

        all_apps = list(Gio.AppInfo.get_all())
        visible_apps = [app for app in all_apps if app.should_show()]
        installed_ids = {app.get_id() for app in visible_apps if app.get_id()}
        user_mimes = _read_user_overridden_mimes()

        for title, primary_spec, companion_mimes in DEFAULT_CATEGORIES:
            if primary_spec == '@terminal':
                t_choices = self._terminal_choices(all_apps, installed_ids)
                if not t_choices:
                    continue
                idx = self._current_terminal_index(t_choices)
                self._register_entry(result, title, '@terminal', t_choices, idx)
                common_rows.append({'key': title, 'label': title})
                continue

            primary_candidates = (primary_spec,) if isinstance(primary_spec, str) else tuple(primary_spec)
            choices = self._choices_for_mimes(primary_candidates, visible_apps, installed_ids)
            if not choices:
                continue
            active_primary = primary_candidates[0]
            current = None
            for cand in primary_candidates:
                candidate_default = Gio.AppInfo.get_default_for_type(cand, False)
                if candidate_default and _should_exclude_choice(candidate_default, installed_ids):
                    candidate_default = None
                if candidate_default and any(candidate_default.equal(a) for a in choices):
                    active_primary = cand
                    current = candidate_default
                    break
            index = next((i for i, app in enumerate(choices) if current and app.equal(current)), -1)
            extra = tuple(dict.fromkeys([*primary_candidates, *companion_mimes]))
            self._register_entry(result, title, active_primary, choices, index, extra)
            common_rows.append({'key': title, 'label': title})

        # Dynamically discover installed URI scheme handlers and MIME types.
        discovered_schemes = set()
        discovered_mimes = set()
        for mime in user_mimes:
            if mime.startswith('x-scheme-handler/'):
                scheme = mime.partition('/')[2].strip().lower()
                if scheme and scheme not in CORE_SCHEMES:
                    discovered_schemes.add(scheme)
            elif mime != 'inode/directory':
                discovered_mimes.add(mime)

        for app in all_apps:
            if _should_exclude_choice(app, installed_ids):
                continue
            for supported in (app.get_supported_types() or ()):
                if not isinstance(supported, str) or not supported:
                    continue
                if supported.startswith('x-scheme-handler/'):
                    scheme = supported.partition('/')[2].strip().lower()
                    if scheme and scheme not in CORE_SCHEMES:
                        discovered_schemes.add(scheme)
                elif supported != 'inode/directory' and not _is_hidden_or_nodisplay(app):
                    discovered_mimes.add(supported)

        for scheme in sorted(discovered_schemes):
            mime = f'x-scheme-handler/{scheme}'
            choices = self._choices_for_mimes((mime,), visible_apps, installed_ids)
            if not choices:
                continue
            visible_count = sum(not _is_hidden_or_nodisplay(a) for a in choices)
            # Hide single-provider internal OAuth callback plumbing unless user-overridden or contested.
            if visible_count == 0 and len(choices) < 2 and mime not in user_mimes:
                continue
            current = Gio.AppInfo.get_default_for_type(mime, False)
            if current and _should_exclude_choice(current, installed_ids):
                current = None
            index = next((i for i, app in enumerate(choices) if current and app.equal(current)), -1)
            key = f'scheme:{scheme}'
            label = f'{scheme}://'
            self._register_entry(result, key, mime, choices, index)
            protocol_rows.append({
                'key': key,
                'label': label,
                'search': f'{scheme} {label} {mime}',
            })

        raw_type_entries = []
        desc_counts = {}
        for mime in sorted(discovered_mimes):
            choices = self._choices_for_mimes((mime,), visible_apps, installed_ids)
            if not choices:
                continue
            desc = _mime_description(mime)
            desc_counts[desc] = desc_counts.get(desc, 0) + 1
            raw_type_entries.append((mime, desc, choices))

        for mime, desc, choices in raw_type_entries:
            current = Gio.AppInfo.get_default_for_type(mime, False)
            if current and _should_exclude_choice(current, installed_ids):
                current = None
            index = next((i for i, app in enumerate(choices) if current and app.equal(current)), -1)
            key = f'mime:{mime}'
            subtype = mime.partition('/')[2]
            label = f'{desc} ({subtype})' if desc_counts.get(desc, 0) > 1 and desc != mime else desc
            self._register_entry(result, key, mime, choices, index)
            type_rows.append({
                'key': key,
                'label': label,
                'mime': mime,
                'multi': bool(len(choices) >= 2 or mime in user_mimes),
                'search': f'{label} {mime} {subtype.replace("x-", "")}',
            })

        type_rows.sort(key=lambda r: (r['label'].casefold(), r['mime']))
        has_custom = bool(user_mimes or _user_terminal_list_path().is_file())
        self.sections = {
            'common': common_rows,
            'protocols': protocol_rows,
            'types': type_rows,
            'hasCustom': has_custom,
        }
        return result

    def _write_terminal_preference(self, desktop_id):
        target = _user_terminal_list_path()
        target.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile('w', dir=target.parent, delete=False, encoding='utf-8') as tmp:
            try:
                tmp.write('# Default terminal emulator for LumenStep\n')
                tmp.write(f'{desktop_id}\n')
                tmp.flush()
                os.replace(tmp.name, target)
            finally:
                Path(tmp.name).unlink(missing_ok=True)

    def reset_defaults(self):
        _user_terminal_list_path().unlink(missing_ok=True)
        for mime in list(_read_user_overridden_mimes()):
            try:
                Gio.AppInfo.reset_type_associations(mime)
            except Exception:
                pass

    def update(self, key, value):
        if key == 'defaults.reset':
            self.reset_defaults()
            return
        if key in self.choices:
            mime, choices = self.choices[key]
            chosen = choices[value]
            if mime == '@terminal':
                desktop_id = chosen.get_id()
                if not desktop_id:
                    raise ValueError('Invalid terminal application entry')
                self._write_terminal_preference(desktop_id)
                return
            chosen.set_as_default_for_type(mime)
            supported = set(chosen.get_supported_types() or ())
            for extra_mime in self.companions.get(key, ()):
                if extra_mime == mime:
                    continue
                if not supported or extra_mime in supported:
                    chosen.set_as_default_for_type(extra_mime)
            return
        if key == 'size':
            self.size = list(SIZES.values())[value]
            self.desktop.resize_dock(self.size)
        elif key == 'dodge' and value in (0, 1):
            self.dodge = bool(value)
            self.desktop.configure_dock()
        elif key == 'tabletDock' and value in range(len(TABLET_MODES)):
            self.tablet_dock = TABLET_MODES[value]
            self.desktop.configure_dock()
        elif key == 'position' and value in range(len(POSITIONS)):
            self.position = POSITIONS[value]
            self.desktop.move_dock()
        elif key == 'launcher.webSuggestions' and value in (0, 1, True, False):
            self.web_suggestions = bool(value)
        elif key == 'session.terminalWarning' and value in (0, 1, True, False):
            self.terminal_exit_warning = bool(value)
        elif key == 'startup' and self.personal:
            self.startup = self.startups[value]
        else:
            raise ValueError()
        if self.personal:
            PROFILE.parent.mkdir(parents=True, exist_ok=True)
            PROFILE.write_text(json.dumps(dict(
                size=self.size,
                startup=self.startup,
                dodge=self.dodge,
                tablet_dock=self.tablet_dock,
                position=self.position,
                web_suggestions=self.web_suggestions,
                terminal_exit_warning=self.terminal_exit_warning,
            )) + '\n')
            if key == 'startup':
                self.desktop.startup_changed()
