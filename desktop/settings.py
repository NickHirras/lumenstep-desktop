# SPDX-License-Identifier: GPL-2.0-or-later
"""System Settings and shared panel controls for the LumenStep shell."""
import os
import sys
import json
from pathlib import Path
import shutil
import socket
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor
from gi.repository import Gio, Gtk, GLib, Gdk
import displays as D
import media
import power
from adaptive_brightness import AmbientBrightness, PREFERENCES as ADAPTIVE_LIGHTS
import wifi
import account_formats
import clock_format
import dock_place
import my_place
import region_formats
import time_zone
import computer_name
import doors
import bluetooth
import printers
import recent_history
from demo_mode import CHOICES as DEMO_CHOICES
import held
import launch_origin
import lazy
import status_controls
from tray import Indicator
import input_devices
import peripheral_power
import live_values
import motion
import local_models
import local_policy
import local_runtime
import user_profile
import system_info
import hardware_report
import problem_report
import crash_reports
import usage_pulse
from online_accounts import OnlineAccounts
from preferences import RESTORE_MODES, SIZES, is_default_setting_key
from session_restore import CHECKPOINT_SECONDS
import appearance as A
import threading
import time
import re

SEAT = 'LUMEN_LOGIN' in os.environ
PERSONAL = 'LUMEN_PERSONAL' in os.environ
INSTALLED = PERSONAL and os.getenv('LUMEN_INSTALLED') == '1'
TEST = 'LUMEN_SESSION_TEST' in os.environ
RUNTIME = Path(os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']))
WIDGETS_STATE = Path.home() / '.config/lumenstep/widgets-state.json'


def read_widgets_state():
    """Standalone Widgets state; a missing or damaged file means the defaults."""
    try:
        data = json.loads(WIDGETS_STATE.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_widgets_state(updates):
    state = read_widgets_state()
    state.update(updates)
    tmp = WIDGETS_STATE.with_suffix('.json.tmp')
    try:
        WIDGETS_STATE.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text(json.dumps(state, indent=2) + '\n')
        os.replace(tmp, WIDGETS_STATE)
    except OSError as error:
        print('Could not save Widgets settings:', error, flush=True)


def send_widget_op(payload):
    """Send one op to the standalone LumenWidgets host socket; returns False when none is listening."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(1.0)
            sock.connect(str(RUNTIME / 'lumen-widgets.sock'))
            sock.sendall(json.dumps(payload).encode() + b'\n')
        return True
    except OSError:
        return False


TERMINAL = Path.home() / '.config/lumenstep-terminal.json'
IDLE = Path.home() / '.config/lumenstep-idle'
DELAYS = power.LOCK_DELAYS
# Rules that Settings edits for one power source at a time, as [source, index].
POWER_RULES = {'displayOff': 'display_off', 'lockDelay': 'lock_delay', 'sleepDelay': 'sleep_delay',
               'lidAction': 'lid_action', 'ruleProfile': 'profile'}
POWER_CHOICES = ('autoSaverLevel', 'batterySaver', 'criticalAction', 'agentKeepAwake', 'sshKeepAwake', 'deviceBatteryNotices', *POWER_RULES)
# Names accepted by show() and by the show-settings request file.
BUNDLED_MONOSPACE = {'GeistMonoNFM': 'GeistMono Nerd Font Mono'}
PAGES = dict(network=0, sound=1, lock=2, displays=3, appearance=4, typography=5, power=6,
             desktop=7, widgets=7, defaults=8, accounts=9, input=10, users=11, notifications=12, clipboard=13,
             about=14, problem=14, bluetooth=15, continuity=16, actions=17, ai=17, printers=18, privacy=19,
             casting=20, cast=20, region=21, clock=21, wallpaper=4,
             backups=22, backup=22, restore=22, history=22, timemachine=22, firewall=23)
INPUT_TABS = dict(keyboard=0, mouse=1, touchpad=2, trackpad=2,
                  stick=3, trackpoint=3, dictation=4,
                  touch=5, touchscreen=5,
                  stylus=6, pen=6, tablet=6, digitizer=6, shortcuts=7,
                  **{'pointing-stick': 3, 'pointing_stick': 3, 'touch-screen': 5})
# The tabs of Actions & AI, by the names show() accepts. LumenSettings.m keeps the same order.
ACTIONS_TABS = dict(permissions=1, models=2, recall=3, connections=4, usage=5)


# dpkg replaces this file each time it finishes a step.
DPKG_STATUS = '/var/lib/dpkg/status'


def actions_tab(key):
    """The tab of Actions & AI that holds the setting with this key."""
    prefix = key.partition('.')[0]
    if key.startswith('assistant.usage'):
        return ACTIONS_TABS['usage']
    if key == 'mcp.allowExternalCLIs' or key.startswith(('assistant.externalMcp', 'assistant.mcp')) or key == 'assistant.services':
        return ACTIONS_TABS['connections']
    if prefix == 'mcp' or key.startswith(('assistant.fullAccessDefault', 'assistant.defaultFolderMode',
                                          'assistant.customFolder')):
        return ACTIONS_TABS['permissions']
    if prefix == 'model' or key in ('assistant.models', 'assistant.defaultModel', 'assistant.huggingface',
                                    'localPerformance'):
        return ACTIONS_TABS['models']
    if prefix in ('ambient', 'launcher', 'actions'):
        return ACTIONS_TABS['recall']
    return 0


RECENT_SETTINGS = {'recent.enabled': 'enabled', 'recent.days': 'days', 'recent.excluded': 'excluded'}
NM = PERSONAL and SEAT and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ and shutil.which('nmcli')
AUDIO = PERSONAL and SEAT and ('LUMEN_INSTALLED' in os.environ or 'PULSE_SERVER' in os.environ)

def idle_index():
    try:
        delay = int(IDLE.read_text()) if PERSONAL and SEAT else 600
        return DELAYS.index(delay)
    except (ValueError, OSError):
        return DELAYS.index(600)


def installed_login():
    """A person signed in to the installed desktop at the computer itself, where the system can be asked."""
    return bool(PERSONAL and SEAT and os.getenv('LUMEN_INSTALLED') == '1'
                and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ)


def may_change_time_zone():
    """Only an installed login may change the system's time zone. A test's stand-in is not the system's."""
    return bool(time_zone.stand_in() or installed_login())


def may_change_computer_name():
    """Only an installed login may rename the computer. A test's stand-in is not the system's."""
    return bool(computer_name.stand_in() or installed_login())


def may_send_hardware_report():
    """Only an installed login offers the hardware report. A test's stand-in helper is not the installed one."""
    return bool(hardware_report.stand_in() or (PERSONAL and SEAT and os.getenv('LUMEN_INSTALLED') == '1'))


def may_send_problem_report():
    """Personal sessions and loopback stand-in tests offer interactive problem reporting."""
    return problem_report.may_send()


ADAPTIVE_SETTINGS = {'autoDisplayBrightness': 'brightness', 'autoKeyboardBrightness': 'kbdBrightness'}

# What a network request says while it runs, and when it did not happen. Why it did not goes to the
# session log, where the service's own name belongs.
NETWORK_WAITING = dict(wireless='Changing Wi-Fi…', scan='Looking for networks…', saved='Reading saved networks…',
                       join='Connecting…', connect='Connecting…', forget='Forgetting this network…')
NETWORK_FAILED = dict(
    wireless="Wi-Fi couldn't be changed. Try again.",
    scan="Couldn't look for networks. Try again.",
    saved="Couldn't read your saved networks. Try again.",
    join="Couldn't connect to this network. If it has a password, check it and try again.",
    connect="Couldn't connect to this network. Check that it is in reach and try again.",
    forget="Couldn't forget this network. Try again.")


def say(self, words, key, error=False):
    """Say what became of one request. Settings shows it under the row of the control that asked
    (HIG: What a row says) and looks like an error only when the request did not happen."""
    self.note, self.note_for, self.note_error = words, key, bool(error)
    self.note_page = setting_page(key)


def setting_page(key):
    prefix = key.partition('.')[0]
    if prefix in ('sink', 'source', 'webcam'):
        return PAGES['sound']
    if prefix in ('display', 'input', 'accounts', 'user', 'notifications', 'clipboard', 'about', 'printers',
                  'computerName', 'firewall'):
        return PAGES[{'display': 'displays', 'user': 'users', 'computerName': 'about'}.get(prefix, prefix)]
    if prefix in ('dictation', 'osk', 'stylus'):
        return PAGES['input']
    if prefix in ('autorotate', 'autoDisplayBrightness'):
        return PAGES['displays']
    if prefix in ('recent', 'demo', 'crashReports', 'usagePulse'):
        return PAGES['privacy']
    if prefix in ('assistant', 'mcp', 'actions', 'ai', 'ambient', 'launcher') or key == 'localPerformance':
        return PAGES['actions']
    if prefix in ('gallery', 'folio') or key in ('browse', 'wallpaper', 'terminalColors', 'mode', 'schedule', 'accent', 'tint', 'resetTheme', 'motion'):
        return PAGES['appearance']
    if key in ('family', 'fontSize', 'terminalSize', 'terminalFont', 'resetFont'):
        return PAGES['typography']
    if prefix in ('clock', 'timeZone', 'formats', 'place'):
        return PAGES['region']
    if prefix in ('size', 'position', 'dodge', 'tabletDock', 'widgets'):
        return PAGES['desktop']
    if key in ('brightness', 'kbdBrightness', 'autoKeyboardBrightness', 'powerProfile', 'autoSaver', 'stayAwake',
               'stayAwakeDuration', 'chargeLimit', 'hibernateAfter', *POWER_CHOICES):
        return PAGES['power']
    if prefix in ('idle', 'startup', 'session'):
        return PAGES['lock']
    if key.startswith('bluetooth'):
        return PAGES['bluetooth']
    if key.startswith('continuity'):
        return PAGES['continuity']
    if key.startswith('casting'):
        return PAGES['casting']
    if prefix in ('backups', 'backup', 'history'):
        return PAGES['backups']
    if is_default_setting_key(key):
        return PAGES['defaults']
    return PAGES['network']


# How often the status is read when it does not show and every service says what changes.
REST_SECONDS = 20

command = media.command
audio_devices = media.audio_devices
audio_request = media.audio_request


def status(selected_webcam=None, audio_query=command, answers=None, batteries=None):
    """Read what the panel and System Settings show. `answers` is a Held, which keeps those of services that say when they change."""
    keep = answers.read if answers else lambda _source, _key, ask: ask()
    taken = time.monotonic()
    data = dict(taken=taken, device='', ip='', gateway='', connection='', internet='Unknown', wireless=None,
                volume=None, mute=False, input_volume=None, input_mute=False)
    if PERSONAL:
        try:
            for line in Path('/proc/net/route').read_text().splitlines()[1:]:
                dev, dest, router, *_ = line.split()
                if dest == '00000000':
                    data.update(device=dev, gateway=socket.inet_ntoa(bytes.fromhex(router)[::-1]))
                    break
            # UDP connect selects a local source address without transmitting a probe.
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.connect(('192.0.2.1', 9))
                data['ip'] = sock.getsockname()[0]
        except OSError:
            pass
    data.update(manager=False, editor=bool(NM and shutil.which('nm-connection-editor')), vpns=[])
    fixture = status_controls.load_network_fixture()
    if fixture is not None:
        data.update(
            manager=bool(fixture.get('manager', True)),
            device=fixture.get('device', ''),
            deviceType=fixture.get('deviceType', 'wifi'),
            connection=fixture.get('connection', ''),
            ip=fixture.get('ip', ''),
            gateway=fixture.get('gateway', ''),
            internet=fixture.get('internet', 'Full'),
            wifiHardware=bool(fixture.get('wifiHardware', True)),
            wireless=bool(fixture.get('wireless', True)),
            wifiAllowed=bool(fixture.get('wifiAllowed', True)),
            vpns=[dict(v) for v in fixture.get('vpns') or ()],
        )
    elif NM:
        # The route comes from the kernel. A new one is another question.
        data.update(keep('network', (data['device'], data['gateway'], data['ip']), lambda: _network(dict(data))))
    if AUDIO:
        for kind in ('sink', 'source'):
            try:
                data[kind] = audio_devices(kind, runner=audio_query)
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
                continue
        sink = data.get('sink', {}).get('selected')
        if sink:
            data.update(volume=sink['volume'], mute=sink['mute'])
        source = data.get('source', {}).get('selected')
        if source:
            data.update(input_volume=source['volume'], input_mute=source['mute'])
    data['webcam'] = media.webcam_devices(selected_webcam, personal=PERSONAL)
    data['power_profiles'] = keep('power mode', None, lambda: power.read_power_profiles(
        enabled=bool(PERSONAL and SEAT and os.getenv('LUMEN_INSTALLED') == '1'
                     and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ)
    ))
    # A nested desktop can see its host's processes, which are not its own work.
    seated = PERSONAL and SEAT
    data['upower'] = keep('battery', None, lambda: power.read_upower_display_device(enabled=seated)) or False
    data['hibernation'] = keep('sign-ins', 'hibernation', lambda: power.read_hibernation(enabled=seated))
    data['agents'] = power.scan_agent_processes() if seated else []
    data['ssh_sessions'] = keep('sign-ins', 'ssh', lambda: power.detect_active_ssh_sessions(enabled=seated))
    if batteries:
        # Asking a device for its battery can wait on it, so it is done here and kept for every surface.
        batteries()
    return data


def _network(data):
    """What NetworkManager's command says about the route in `data`. Four programs each time."""
    known = dict(data)
    wifi.read_status(data, command)
    if data.get('manager'):
        data['vpns'] = wifi.vpn_profiles()
    return {key: value for key, value in data.items() if key not in known or known[key] != value}


def request_machine_setting(exits, action, **value):
    """Wait for the seat's answer on the session's private power channel."""
    exits.serial += 1
    serial = exits.serial
    exits.channel.send(json.dumps(dict(action=action, serial=serial, **value)).encode())
    deadline = time.monotonic() + 150
    while True:
        exits.channel.settimeout(max(.01, deadline - time.monotonic()))
        reply = json.loads(exits.channel.recv(1024))
        if reply['serial'] == serial:
            return reply


def label(text, style=''):
    widget = Gtk.Label(label=text, xalign=0)
    widget.set_line_wrap(True)
    widget.set_max_width_chars(48)
    if style:
        widget.get_style_context().add_class(style)
    return widget


def row(box, name, control):
    line = Gtk.Box(spacing=16)
    line.set_name('setting-row')
    line.pack_start(label(name), True, True, 0)
    line.pack_end(control, False, False, 0)
    box.pack_start(line, False, False, 0)
    return control


def button(text, action):
    widget = Gtk.Button(label=text)
    widget.connect('clicked', lambda *_: action())
    return widget


def animate_gtk(animate):
    gtk_settings = Gtk.Settings.get_default()
    if gtk_settings is not None:
        gtk_settings.set_property('gtk-enable-animations', bool(animate))


class Settings:
    error_dialog = None
    usage_shown = False   # the Usage tab of Actions & AI is in view
    packages_watch = None
    usage_opening = False   # it was asked for, and the page has yet to ask for the agents, as it does when it opens
    unsaid = None   # what a window that just opened is told first, once it is known
    hibernation, hibernate_pending = {'supported': False, 'delay': 0}, False

    def __init__(self, desktop, root, theme):
        self.desktop, self.root, self.theme = desktop, root, theme
        self.inputs = (input_devices.Profile(RUNTIME, Path.home()) if os.getenv("LUMEN_INSTALLED")
                       and (RUNTIME / "input-config/rc.xml").is_file() else None)
        self.process = self.channel = None
        self.last = None
        # Accounts belong to the installed personal session. Preview stays offline.
        self.online = OnlineAccounts(PERSONAL and os.getenv('LUMEN_INSTALLED') == '1', GLib.idle_add,
                                     lambda: self.publish() if self.channel else None)
        self.profile = {}
        self.profile_busy = False
        self.system_info = {}
        self.system_info_busy = False
        self.backups_service = None
        self._backup_cfg_monitor = None
        self._backup_watch_timer = 0
        self._backup_watch_closed = False
        self._setup_backup_watcher()
        self.revealed_serial = ''
        self.hardware_report = {}
        self.hf_browser = dict(busy=False, query='', error='', searched=False, results=[])
        self._hf_seq = 0
        self.report_busy = False
        self.problem_draft = ''
        self.problem_busy = False
        self.gallery = {}
        self.networks = self.saved = []
        self.network_busy = False
        self.note = ''
        self.note_for, self.note_error = '', False
        self.note_page = 0
        self.place_busy = False
        self.time_zone = time_zone.TimeZoneService(enabled=may_change_time_zone())
        self.time_zone_busy = False
        self.time_zone_result = ''
        self.time_zone_follower = time_zone.Follower(self._time_zone_changed)
        # A stand-in's zone is this session's from the start, as /etc/localtime is a login's.
        time_zone.apply_to_process(self.time_zone_follower.zone)
        self.computer_name = computer_name.ComputerNameService(enabled=may_change_computer_name())
        self.firewall = {}
        self.computer_name_busy = False
        self.computer_name_result = ''
        self.formats_busy = False
        self.formats_result = ''
        # The formats this account chose, for every app the session opens.
        account_formats.enter_session(personal=PERSONAL, installed=INSTALLED, runtime=RUNTIME)
        self.undo, self.redo = [], []
        self.folio_state = dict(folios=[], folioRevision=0)
        (Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-folio').unlink(missing_ok=True)
        self.appearance = ShellAppearance(None, None, PERSONAL)
        self.appearance.owner = self
        self.monospace, self.faces_known = dict(BUNDLED_MONOSPACE), False
        if self.appearance.state.get('folio'):
            self._read_terminal_font()
            self.folio_action(None, 'restore', self.appearance.state['folio'])
        # The session restored Reduce motion before the compositor started.
        if motion.reduced():
            animate_gtk(False)
        self.displays = Outputs(None, None, SEAT and PERSONAL)
        self.displays.changed = self.publish
        if SEAT and PERSONAL and not (getattr(desktop, 'restart', False) or os.getenv('LUMEN_SHELL_RESTART')):
            self.displays.restore()
        # The surfaces of a new session are made for the layout just restored. From here on the shell never waits.
        self.displays.background = True
        # What the person just set, on any surface, until the hardware has followed.
        self.live = live_values.LiveValues(self._look_again)
        # UPower's estimate from the last status. The main loop never waits for UPower.
        self.upower = False
        # Every device's battery, read with the status and shown from there.
        self.batteries = peripheral_power.Batteries(persist=PERSONAL)
        self._batteries_shown, self._batteries_heard = [], []
        self.can_control_power = lambda: bool(
            PERSONAL and SEAT and os.getenv('LUMEN_INSTALLED') == '1' and (RUNTIME / 'seat-control').is_socket()
        )
        self.power_profiles = {'available': False, 'profiles': [], 'active': None}
        self._restored_battery_hazard = False
        self.battery_saver = power.BatterySaver(
            pref_path=power.default_power_pref_path() if PERSONAL else None,
            state_path=RUNTIME / 'battery-saver.json',
            send_seat=self._auto_request,
            set_profile=self._auto_set_power_profile,
            on_hazard=self._on_battery_hazard,
            on_clear_hazard=self._on_battery_clear,
        )
        self.power_manager = power.PowerManager(
            self.battery_saver,
            pref_path=power.default_power_pref_path() if PERSONAL else None,
            runtime_dir=RUNTIME,
            idle_path=IDLE if PERSONAL and SEAT else None,
            send_seat=self._auto_request,
            set_profile=self._auto_set_power_profile,
            lock=self.lock,
            restore=bool(getattr(desktop, 'restart', False) or os.getenv('LUMEN_SHELL_RESTART')),
        )
        self.charge_limit_pending = False
        self._lid_timer = 0
        self._lid_proxy = None
        if PERSONAL and SEAT and INSTALLED:
            # The Apple SMC exposes a switch but no ACPI lid state file.
            Gio.DBusProxy.new_for_bus(
                Gio.BusType.SYSTEM, Gio.DBusProxyFlags.DO_NOT_AUTO_START, None,
                'org.freedesktop.UPower', '/org/freedesktop/UPower', 'org.freedesktop.UPower',
                None, self._lid_ready)
        self.power_controls = status_controls.PowerControls(self, self.can_control_power)
        self.adaptive_brightness = (
            AmbientBrightness(RUNTIME, self.refresh_once) if PERSONAL and SEAT and INSTALLED else None
        )
        self.battery = Indicator('Power', 'battery-symbolic')
        self.pool = ThreadPoolExecutor(max_workers=1)
        self.defaults = {}   # Default Apps, listed whenever the window opens
        # A level or switch must not wait behind a slow status reading.
        self.writes = ThreadPoolExecutor(max_workers=1)
        self.media_errors = {}
        self.level_writes = {}
        self.mic_test = None
        self.mic_auto_leveler = None
        self.mic_timer = 0
        self.output_test = None
        self.output_timer = 0
        self.feedback_proc = None
        self._last_feedback_at = 0.0
        self.pending = self.updating = self.look_again = False
        self.held = held.Held(self._news)
        self.pulse = media.PulseQueries(lambda: GLib.idle_add(self.held.soon))
        if PERSONAL:
            self.routes = Gio.NetworkMonitor.get_default()
            self.routes.connect('network-changed', lambda *_: self.held.soon())
            if 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ:
                self.held.start()
        self.revision = 0
        self.looked = 0.0
        self.selected_webcam = media.load_selected_webcam(PERSONAL)
        self.data = {}
        self.sound = Indicator('Media controls', 'audio-volume-high-symbolic')
        self.network_applet = self.applet_symbol = None
        self.network_symbol = 'network-offline'
        self.network = Indicator('Network', 'network-offline-symbolic')
        self._bt_active_page = False
        self.continuity_service = None
        self.casting_service = None
        self.cast_indicator = None
        bt_enabled = bool((PERSONAL and SEAT and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ)
                          or os.getenv('LUMEN_BLUEZ_BUS', '').strip().lower() == 'session')
        self.bluetooth_service = bluetooth.BluetoothService(
            enabled=bt_enabled,
            on_change=self._on_bluetooth_changed,
            on_pairing=self._on_bluetooth_pairing,
            live=self.live,
        )
        self.printer_service = printers.PrinterService(
            enabled=bool(PERSONAL and SEAT),
            on_change=lambda: self.publish() if self.channel else None,
        )
        self.bluetooth_controls = status_controls.BluetoothControls(self)
        self.network_controls = status_controls.NetworkControls(self)
        self.casting_controls = status_controls.CastingControls(self)
        self.quick_settings = status_controls.QuickSettingsControls(self, personal=PERSONAL)
        self._sync_bluetooth_indicator(self.bluetooth_service.snapshot())
        self.refresh()
        GLib.timeout_add_seconds(4, self._look)

    def _sync_bluetooth_indicator(self, bt_state):
        self.bluetooth = None
        if bt_state and bt_state.get('present'):
            symbol = bluetooth.panel_icon_name(bt_state) or 'bluetooth-disabled'
            self.bluetooth = Indicator(bluetooth.format_tooltip(bt_state), symbol + '-symbolic')

    def _battery_reading(self):
        """The next reading of the devices' batteries, with what only the main loop may ask."""
        reader = getattr(self, 'batteries', None)
        if reader is None:
            return None
        bt = self.bluetooth_service.snapshot() if getattr(self, 'bluetooth_service', None) is not None else {}
        inputs = self.inputs.snapshot() if self.inputs else {}
        sysfs = getattr(self, 'peripheral_power_sysfs', None)
        if sysfs is None and not PERSONAL and not self.inputs:
            sysfs = Path('/nonexistent-lumen-preview-power-supply')
        digitizer = dict(digitizer_present=bool(inputs.get('stylus.present')),
                         digitizer_name=str(inputs.get('stylus.deviceName') or ''))

        def read():
            reader.read(sysfs, bluetooth_state=bt, **digitizer)
            self._decide_battery_notices(reader, **digitizer)
        return read

    def _decide_battery_notices(self, reader, **digitizer):
        """On the status worker: what a new reading has to say about devices that run low."""
        import device_battery_notices
        snapshot = reader.snapshot
        if os.environ.get('LUMEN_TEST_PERIPHERAL_POWER'):
            snapshot = peripheral_power.read_peripheral_batteries(**digitizer)
        devices = {device['id']: device for device in snapshot['devices']}
        said, changed = [], False
        with reader.lock:
            # A device that was noticed and is no longer listed has a notice to take back.
            for ident in dict.fromkeys([*devices, *(k for k, e in reader.memory.items() if e.get('noticed'))]):
                entry = reader.memory.setdefault(ident, {})
                before = entry.get('noticed'), entry.get('away')
                stage = device_battery_notices.decide(entry, devices.get(ident))
                changed = changed or before != (entry.get('noticed'), entry.get('away'))
                if stage:
                    said.append((ident, stage, devices.get(ident)))
            if changed:
                reader.save()
        if said:
            GLib.idle_add(self._say_battery_notices, said)

    def _say_battery_notices(self, said):
        import device_battery_notices
        from notifications import POWER
        host = getattr(self.desktop, 'notifications', None)
        if host is None:
            return False
        # Off, what is low is still decided above, so turning it on says nothing old.
        enabled = getattr(self, 'device_battery_notices_enabled', lambda: True)()
        for ident, stage, device in said:
            key = device_battery_notices.key(ident)
            if stage == 'withdraw':
                host.clear_notice(key)
            elif enabled:
                words = device_battery_notices.text(device, stage)
                # A very low notice is one more, with its own cue, in place of the low one.
                host.clear_notice(key)
                host.shell_notice(
                    key, source=POWER, summary=words['summary'], body=words['body'], action=words['button'],
                    symbol=device_battery_notices.ICONS.get(device['category'], 'bluetooth-symbolic'),
                    opens=lambda *_, page=words['opens']: self.show(page))
        return False

    def peripheral_snapshot(self, inputs=None):
        """What the last status pass read of each device's battery. No surface asks a device itself."""
        if os.environ.get('LUMEN_TEST_PERIPHERAL_POWER'):
            # Made-up devices cost nothing to read, and a test changes them between two looks.
            inputs = inputs if inputs is not None else self.inputs.snapshot() if self.inputs else {}
            return peripheral_power.read_peripheral_batteries(
                digitizer_present=bool(inputs.get('stylus.present')),
                digitizer_name=str(inputs.get('stylus.deviceName') or ''))
        reader = getattr(self, 'batteries', None)
        return reader.snapshot if reader is not None else peripheral_power.empty_snapshot()

    def _show_batteries(self):
        """Redraw the panel's surfaces once a reading says something else."""
        reader = getattr(self, 'batteries', None)
        if reader is None:
            return
        shown = [(d['id'], d['name'], d['figure'], d['words'], d['tone']) for d in reader.snapshot['devices']]
        if shown == self._batteries_shown:
            return
        self._batteries_shown = shown
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        bt = getattr(self, 'bluetooth_controls', None)
        if bt is not None and bt.is_open():
            bt.on_state_changed()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()

    def _on_bluetooth_changed(self, bt_state):
        # A device that came, left or reported a new level is read again. Signal strength is not one of them.
        heard = [(d.get('path'), d.get('battery')) for d in (bt_state or {}).get('connected') or ()]
        if heard != getattr(self, '_batteries_heard', heard) and getattr(self, 'held', None) is not None:
            self.held.soon()
        self._batteries_heard = heard
        self._sync_bluetooth_indicator(self.bluetooth_service.snapshot())
        self.bluetooth_controls.on_state_changed(bt_state)
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
        if self.channel:
            self.publish()

    def _on_bluetooth_pairing(self, req):
        if req and self.channel:
            self.publish(PAGES['bluetooth'])
            if self.process and self.process.poll() is None:
                subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
        elif self.channel:
            self.publish()

    def attach_continuity(self, service):
        self.continuity_service = service

    def on_continuity_changed(self):
        net = getattr(self, 'network_controls', None)
        if net is not None:
            net.on_status_updated()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        if self.channel:
            self.publish()

    def on_continuity_pairing(self, req):
        if req and self.channel:
            self.publish(PAGES['continuity'])
            if self.process and self.process.poll() is None:
                subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
        elif self.channel:
            self.publish()

    def attach_casting(self, service):
        self.casting_service = service
        self.cast_indicator = getattr(service, 'indicator', None)

    def on_casting_changed(self):
        svc = getattr(self, 'casting_service', None)
        self.cast_indicator = getattr(svc, 'indicator', None) if svc is not None else None
        cast_ctrl = getattr(self, 'casting_controls', None)
        if cast_ctrl is not None:
            cast_ctrl.on_state_changed()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
        if self.channel:
            self.publish()

    def on_casting_pairing(self, req):
        if req and not self.channel:
            self.show('casting')                # cast from the panel: this is where the code is typed
        elif req:
            self.publish(PAGES['casting'])
            if self.process and self.process.poll() is None:
                subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
        elif self.channel:
            self.publish()

    def set_network_applet(self, applet, symbol=None):
        if self.network_applet and applet is not self.network_applet:
            layers = getattr(self.desktop, 'layers', None)
            if layers and layers.panel.tray_key == 'network':
                layers.send('panelDismiss')
        self.network_applet = applet
        self.applet_symbol = symbol if symbol and Gtk.IconTheme.get_default().has_icon(symbol+'-symbolic') else None
        self.network = Indicator(self.network.title, (self.applet_symbol or self.network_symbol) + '-symbolic')

    def request(self, action):
        """Ask the session's seat helper for something. Tells the person once when it does not listen."""
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
                # Its queue is only full when it hangs. A drag must not wait for that at every step.
                channel.settimeout(0 if b'brightness ' in action else .25)
                channel.sendto(action, str(RUNTIME / 'seat-control'))
        except OSError as error:
            print(f'Seat helper did not take {action!r}: {error}', file=sys.stderr)
            self.error('Your session did not respond, so nothing changed. '
                       'If this keeps happening, save your work and sign out.')
            return False
        return True

    def _auto_request(self, action):
        """A request the power rules make on their own. Show its level at once, too."""
        name, _, percent = action.decode('ascii').partition(' ')
        for key, (light, command) in power.LIGHTS.items():
            if name != command:
                continue
            device = power.read_backlight() if light == 'backlight' else power.read_kbd_backlight()
            if device:
                self.live.expect(key, int(percent), device=device['device'],
                                 within=power.level_rounding(device), give_up=live_values.GIVE_UP_MS)
        self.request(action)

    def _adaptive_available(self):
        sensor = getattr(self, 'adaptive_brightness', None)
        return bool(sensor and sensor.available and self.can_control_power())

    def _adaptive_snapshot(self, state):
        if not self._adaptive_available():
            return {}
        config = self.power_manager.config
        return {setting: int(config[ADAPTIVE_LIGHTS[key]]) for setting, key in ADAPTIVE_SETTINGS.items()
                if state[power.LIGHTS[key][0]]}

    def _follow_room_light(self, state):
        sensor = getattr(self, 'adaptive_brightness', None)
        if sensor is None:
            return
        config = self.power_manager.config
        lights = {key: state[name] for key, (name, _) in power.LIGHTS.items()}
        enabled = {key: config[pref] for key, pref in ADAPTIVE_LIGHTS.items()}
        paused = (not self.can_control_power() or self.battery_saver.saver_active
                  or state['lid'].get('state') == 'Closed')
        for key, percent in sensor.update(lights, enabled, paused=paused).items():
            light = lights[key]
            raw = round(light['max'] * percent / 100)
            if percent:
                raw = max(1, raw)
            if raw == light['raw']:
                continue
            command = power.LIGHTS[key][1]
            if self.request(f'{command} {percent}'.encode('ascii')):
                self.live.expect(key, percent, device=light['device'], within=power.level_rounding(light),
                                 give_up=live_values.GIVE_UP_MS)

    def level_shown(self):
        """A display or keyboard level moved under someone's hand. Move it on the other open surface."""
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True and qs.is_open():
            qs.send_state()

    def expect_wireless(self, enabled):
        self.live.expect('wireless', enabled)
        self.data['wireless'] = enabled

    def _look_again(self, key):
        """The hardware had time to follow a choice. Show what it made of it, everywhere."""
        if key not in power.LIGHTS:
            if key == 'sink.volume' and self.level_writes.get('sink'):
                # One sound for a drag, at the level where it ended.
                target, volume = self.level_writes.pop('sink')
                self.play_output_feedback('volume', sink_id=target, volume=volume)
            self.refresh_once()
            return
        if (RUNTIME / 'power-failed').exists():
            self.live.forget(key)
            self.power_controls.unsaved.pop(key, None)
            self.refresh_once()   # Reports the refusal.
        self.power_controls.settle(key)
        self.level_shown()
        if self.channel:
            self.publish()

    def lock(self):
        self.stop_microphone()
        self.stop_output()
        self._stop_feedback_proc()
        self.power_manager.note_lock()
        self.request(b'lock')

    def error(self, text):
        if self.error_dialog is not None:       # one at a time, however often it fails
            self.error_dialog.set_property('text', text)
            return
        self.error_dialog = dialog = Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR, text=text,
                                   buttons=Gtk.ButtonsType.CLOSE)
        def closed(*_):
            self.error_dialog = None
        dialog.connect('response', lambda w, *_: w.destroy())
        dialog.connect('destroy', closed)
        dialog.show_all()

    def change(self, *args):
        # Never let a read started before a user edit undo that edit.
        self.revision += 1
        def run():
            try:
                command(*args)
            except (OSError, subprocess.SubprocessError) as error:
                GLib.idle_add(self.error, getattr(error, 'stderr', None) or str(error))
            GLib.idle_add(self.refresh_once)
        self.pool.submit(run)
        return False

    def toggle_captions(self):
        captions = getattr(self.desktop, 'captions', None)
        if getattr(captions, '_is_captions_controller', False) is True:
            captions.toggle()
            self.publish_media()

    def publish_media(self):
        self._sync_sound_indicator()
        captions = getattr(self.desktop, 'captions', None)
        if getattr(captions, '_is_captions_controller', False) is True:
            self.data = dict(self.data, captions=captions.media_control_state())
        layers = getattr(self.desktop, 'layers', None)
        if layers:
            layers.controls.tick()
            layers.panel.redraw()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()

    def _stop_feedback_proc(self):
        proc = getattr(self, 'feedback_proc', None)
        if not proc:
            return
        self.feedback_proc = None
        try:
            if proc.poll() is None:
                proc.kill()
        except OSError:
            pass
        pool = getattr(self, 'pool', None)
        if pool is not None:
            pool.submit(proc.wait)

    def play_output_feedback(self, kind='volume', *, sink_id=None, volume=None, muted=None):
        """Play a short notification sound when output volume or device changes."""
        if not AUDIO or getattr(self, 'output_test', None) is not None or (RUNTIME / 'locked').exists():
            return False
        sink = (getattr(self, 'data', None) or {}).get('sink') or {}
        selected = sink.get('selected') or {}
        target = sink_id or selected.get('id')
        if not target:
            return False
        is_muted = selected.get('mute', False) if muted is None else bool(muted)
        vol = selected.get('volume', 0) if volume is None else volume
        if is_muted or (vol is not None and vol <= 0):
            return False
        if target == selected.get('id') and not selected.get('available', True):
            return False
        now = time.monotonic()
        if kind != 'device' and (now - getattr(self, '_last_feedback_at', 0.0)) < 0.055:
            return False
        self._last_feedback_at = now
        try:
            wav_path = media.ensure_output_feedback_wav(RUNTIME, kind)
        except OSError:
            return False
        cmd = media.output_playback_command(
            target, wav_path, stream_name='Volume Change' if kind != 'device' else 'Output Selected'
        )
        if not cmd:
            return False
        self._stop_feedback_proc()
        try:
            self.feedback_proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        except OSError:
            self.feedback_proc = None
            return False

    def stop_output(self, error=''):
        current = getattr(self, 'output_test', None)
        if not current:
            return
        process = current[0]
        self.output_test = None
        timer = getattr(self, 'output_timer', 0)
        if timer:
            GLib.source_remove(timer)
            self.output_timer = 0
        if process is not None:
            try:
                if process.poll() is None:
                    process.kill()
            except OSError:
                pass
            pool = getattr(self, 'pool', None)
            if pool is not None:
                pool.submit(process.wait)
        sink = (getattr(self, 'data', None) or {}).get('sink', {})
        sink.pop('testing', None)
        sink.pop('test_stage', None)
        if error:
            sink['error'] = error
        self.publish_media()
        if getattr(self, 'channel', None):
            self.publish()

    def test_output(self):
        if getattr(self, 'output_test', None):
            self.stop_output()
            return
        sink = (self.data or {}).get('sink') or {}
        device = sink.get('selected') or {}
        if (not AUDIO or not sink.get('can_test') or device.get('mute', True)
                or not device.get('available', True) or (RUNTIME / 'locked').exists()):
            return
        self._stop_feedback_proc()
        sink_id = device['id']
        sink_index = device.get('index')
        channels = media.parse_channel_map(device.get('channel_map'))
        plan = media.build_speaker_test_plan(channels)
        token = object()
        self.output_test = (None, sink_id, sink_index, 0.0, plan, token)
        sink['testing'] = True
        sink['test_stage'] = plan[0]['label'] if plan else ''
        sink.pop('error', None)
        self.publish_media()
        if getattr(self, 'channel', None):
            self.publish()

        def start_playback(wav_path, build_err):
            cur = getattr(self, 'output_test', None)
            if not cur or cur[5] is not token:
                return False
            if build_err or not wav_path or (RUNTIME / 'locked').exists():
                self.stop_output('' if (RUNTIME / 'locked').exists() else 'Test unavailable')
                return False
            cmd = media.output_playback_command(
                sink_id, wav_path, channel_map=channels, stream_name='Test Speakers'
            )
            if not cmd:
                self.stop_output('Test unavailable')
                return False
            try:
                process = subprocess.Popen(
                    cmd,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except OSError:
                self.stop_output('Test unavailable')
                return False
            started_at = time.monotonic()
            total_dur = sum(step['duration'] for step in plan)
            deadline = started_at + total_dur + 3.0
            self.output_test = (process, sink_id, sink_index, started_at, plan, token)

            def watch_output():
                live = getattr(self, 'output_test', None)
                if not live or live[5] is not token:
                    self.output_timer = 0
                    return False
                if (RUNTIME / 'locked').exists():
                    self.output_timer = 0
                    self.stop_output()
                    return False
                rc = process.poll()
                now = time.monotonic()
                if rc is not None or now >= deadline:
                    self.output_timer = 0
                    self.stop_output('' if (rc == 0 or now >= deadline) else 'Test stopped · Check output')
                    return False
                elapsed = max(0.0, now - started_at)
                stage = plan[0]['label'] if plan else ''
                for step in plan:
                    if elapsed >= step['start']:
                        stage = step['label']
                cur_sink = (self.data or {}).get('sink') or {}
                if stage and cur_sink.get('test_stage') != stage:
                    cur_sink['test_stage'] = stage
                    self.publish_media()
                    if getattr(self, 'channel', None):
                        self.publish()
                return True

            self.output_timer = GLib.timeout_add(60, watch_output)
            return False

        def prepare():
            try:
                wav_path, _ = media.ensure_speaker_test_wav(RUNTIME, channels)
            except OSError as err:
                GLib.idle_add(start_playback, None, err)
            else:
                GLib.idle_add(start_playback, wav_path, None)

        threading.Thread(target=prepare, daemon=True).start()

    def _send_settings_mic_peak(self, norm_peak: float):
        if not self.channel:
            return
        payload = json.dumps({'micPeak': round(max(0.0, min(1.0, float(norm_peak))), 4)}).encode() + b'\n'
        try:
            self.channel.sendall(payload)
        except OSError:
            self.closed(self.channel)

    def stop_microphone(self, error=''):
        if not self.mic_test:
            return
        process, _, _ = self.mic_test
        self.mic_test = None
        self.mic_auto_leveler = None
        if self.mic_timer:
            GLib.source_remove(self.mic_timer)
            self.mic_timer = 0
        if process.poll() is None:
            process.kill()
        process.stdout.close()
        try:
            self.pool.submit(process.wait)
        except RuntimeError:
            process.wait()
        source = self.data.get('source', {})
        source.pop('testing', None)
        source.pop('auto_leveling', None)
        if error:
            source['error'] = error
        self.publish_media()
        if getattr(self, 'channel', None):
            self.publish()

    def cancel_auto_level_microphone(self):
        leveler = self.mic_auto_leveler
        self.mic_auto_leveler = None
        if leveler is not None:
            source = self.data.get('source') or {}
            device = source.get('selected') or {}
            if self.mic_test and self.mic_test[1:] == (device.get('id'), device.get('index')):
                if device.get('volume') != leveler.initial_volume:
                    self.set_media_volume('source', leveler.initial_volume)
        self.stop_microphone()

    def auto_level_microphone(self):
        self.test_microphone(auto_level=True)

    def test_microphone(self, *, auto_level: bool = False):
        if self.mic_test:
            self.stop_microphone()
            return
        source = self.data.get('source') or {}
        device = source.get('selected') or {}
        if (not AUDIO or not source.get('can_test') or device.get('mute', True)
                or not device.get('available', True) or (RUNTIME / 'locked').exists()):
            return
        try:
            process = subprocess.Popen(['/usr/lib/lumenstep/mic-peak', device['id'],
                                        str(device['index']), str(RUNTIME)],
                                       stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, bufsize=0)
        except OSError:
            source['error'] = 'Test unavailable'
            self.publish_media()
            if getattr(self, 'channel', None):
                self.publish()
            return
        os.set_blocking(process.stdout.fileno(), False)
        self.mic_test = process, device['id'], device['index']
        leveler = media.MicAutoLeveler(device.get('volume', 100)) if auto_level else None
        self.mic_auto_leveler = leveler
        source['testing'] = True
        if auto_level:
            source['auto_leveling'] = True
        else:
            source.pop('auto_leveling', None)
        source.pop('error', None)
        now0 = time.monotonic()
        if leveler is not None:
            seed = leveler.seed_volume(now0)
            if seed is not None:
                self.set_media_volume('source', seed)
        self.publish_media()
        if getattr(self, 'channel', None):
            self.publish()
        deadline = now0 + 9
        last = now0
        got_sample = False

        def read_peak():
            nonlocal last, got_sample
            now = time.monotonic()
            try:
                sample = process.stdout.read(256)
            except (BlockingIOError, InterruptedError):
                sample = None
            stall_limit = 1.0 if got_sample else 2.5
            if sample == b'' or (not sample and now - last > stall_limit) or now >= deadline:
                self.mic_timer = 0
                err_note = '' if now >= deadline else 'Test stopped · Check input'
                if now >= deadline and self.mic_auto_leveler is not None:
                    revert, note = self.mic_auto_leveler.finish_on_timeout()
                    if revert is not None:
                        self.set_media_volume('source', revert)
                    err_note = note
                self.stop_microphone(err_note)
                return False
            if sample:
                got_sample = True
                last = now
                level = max(sample)
                layers = getattr(self.desktop, 'layers', None)
                if layers and layers.controls.output is not None:
                    layers.send('mediaControls', serial=layers.controls.serial, peak=level)
                self._send_settings_mic_peak(level / 255.0)
                active_leveler = self.mic_auto_leveler
                if active_leveler is not None:
                    for b in sample:
                        next_vol = active_leveler.observe(b, now)
                        if next_vol is not None:
                            self.set_media_volume('source', next_vol)
                        if active_leveler.done:
                            self.mic_timer = 0
                            self.stop_microphone('')
                            return False
            return True

        self.mic_timer = GLib.timeout_add(33, read_peak)

    def _media_change(self, kind, action, value):
        if not AUDIO:
            return
        try:
            # Resolve a concrete device now. Never retry on a new default.
            cmd = audio_request(self.data, f'{kind}.{action}', value)
        except ValueError:
            self.refresh()
            return
        if kind == 'source':
            if action in ('mute', 'device'):
                self.stop_microphone()
            elif action == 'volume':
                leveler = getattr(self, 'mic_auto_leveler', None)
                if leveler is not None and value != leveler.current_volume:
                    # If the user manually drags Input gain while auto-leveling, stop auto-adjusting.
                    self.mic_auto_leveler = None
                    (self.data.get('source') or {}).pop('auto_leveling', None)
        group = self.data[kind]
        prev_id = (group.get('selected') or {}).get('id')
        if kind == 'sink' and ((action == 'device' and value != prev_id) or (action == 'mute' and value)):
            self.stop_output()
            self._stop_feedback_proc()
        group.pop('error', None)
        self.media_errors.pop(kind, None)
        if action == 'device':
            group['selected'] = next(d for d in group['devices'] if d['id'] == value)
        else:
            group['selected'][action] = value
        current = group['selected']
        if kind == 'sink':
            self.data.update(volume=current['volume'], mute=current['mute'])
        else:
            self.data.update(input_volume=current['volume'], input_mute=current['mute'])
        key, target_id = f'{kind}.{action}', current['id']

        def replaced():
            return action == 'volume' and self.level_writes.get(kind) != (target_id, value)

        def finish(success):
            if replaced():
                return
            if not success:
                self.live.failed(key, value)
                self.media_errors[kind] = 'Change failed · Try again'
                self.refresh_once()
                return
            self.media_errors.pop(kind, None)
            if kind == 'sink' and action == 'device' and target_id != prev_id:
                self.play_output_feedback('device', sink_id=target_id, volume=current.get('volume', 0),
                                          muted=bool(current.get('mute')))
            if action != 'volume':
                self.refresh_once()

        def run():
            # A slow sound server must not play back every step of a drag.
            if replaced():
                return
            try:
                command(*cmd)
            except (OSError, subprocess.SubprocessError):
                GLib.idle_add(finish, False)
            else:
                GLib.idle_add(finish, True)

        if action == 'volume':
            self.level_writes[kind] = target_id, value
            self.live.write(key, value, lambda _: self.writes.submit(run), device=target_id)
        else:
            self.live.expect(key, value, device='' if action == 'device' else target_id,
                             give_up=live_values.GIVE_UP_MS)
            self.writes.submit(run)
        self.publish_media()
        # Settings follows a drag on another surface when it ends.
        if action != 'volume' and getattr(self, 'channel', None):
            self.publish()

    def set_media_volume(self, kind, value):
        self._media_change(kind, 'volume', value)

    def set_media_mute(self, kind, muted):
        self._media_change(kind, 'mute', muted)

    def set_media_device(self, kind, device_id):
        if kind == 'webcam':
            self.select_webcam(device_id)
        else:
            self._media_change(kind, 'device', device_id)

    def select_webcam(self, device_id):
        group = self.data.get('webcam') or {}
        chosen = next((d for d in group.get('devices') or [] if d['id'] == device_id), None)
        if not chosen:
            raise ValueError()
        self.selected_webcam = device_id
        group['selected'] = chosen
        media.save_selected_webcam(PERSONAL, device_id)
        self.publish_media()
        capture = getattr(self.desktop, 'capture', None)
        if capture is not None and getattr(capture, 'channel', None) is not None:
            capture._refresh_environment()
            capture.publish()
        self.revision += 1
        def run():
            media.apply_pipewire_default_webcam(device_id)
            GLib.idle_add(self.refresh_once)
        self.pool.submit(run)

    def step_output_volume(self, delta):
        sink = (self.data.get('sink') or {}).get('selected')
        if sink and sink.get('available', True):
            target = max(0, min(100, round(sink['volume']) + delta))
            if target != sink['volume']:
                self.set_media_volume('sink', target)

    def _sync_sound_indicator(self):
        name = media.volume_icon_name(self.data.get('volume'), self.data.get('mute'), kind='sink')
        self.sound = Indicator(media.format_tooltip(self.data), name + '-symbolic')

    def refresh_once(self):
        self.refresh()
        return False

    def _news(self):
        """A service said that something changed. A reading under way may be from before it."""
        self.look_again = self.pending
        self.refresh(True)

    def watched(self):
        """Can someone see the status, other than the few symbols on the panel?"""
        surfaces = (self.network_controls, self.bluetooth_controls, self.casting_controls, self.quick_settings)
        controls = getattr(getattr(self.desktop, 'layers', None), 'controls', None)
        return bool(self.channel or self.power_controls.output is not None
                    or getattr(controls, 'output', None) is not None
                    or any(getattr(surface, 'native_output', None) is not None for surface in surfaces))

    def _look(self):
        """Read the status often while it shows, while a change settles, or when nothing says that sound changed."""
        if (time.monotonic() - self.looked >= REST_SECONDS - 1 or self.watched() or self.power_manager.settling
                or AUDIO and not self.pulse.live):
            self.refresh(True)
        return True

    def refresh(self, periodic=False):
        if not periodic:
            # A user action may complete before its subscription event arrives.
            self.pulse.invalidate()
            self.held.forget()
        if self.pending:
            # The reading under way may be from before the action that asked for this one.
            self.look_again = self.look_again or not periodic
        else:
            self.pending = True
            self.looked = time.monotonic()
            revision = self.revision
            chosen_webcam = self.selected_webcam
            self.pool.submit(status, chosen_webcam, self.pulse.read, self.held,
                             self._battery_reading()).add_done_callback(
                lambda task: GLib.idle_add(self._status_read, task, revision))
        return True

    def _status_read(self, task, revision):
        if task.exception() is not None:
            # Keep what is on show. The next reading is seconds away, unless this one still counts as pending.
            print('Status could not be read:', repr(task.exception()), file=sys.stderr, flush=True)
            self.pending = self.look_again = False
            return
        self.update(task.result(), revision)

    def update(self, data, revision):
        self.pending = False
        if revision != self.revision:
            self.look_again = False
            return self.refresh_once()
        self._keep_choices(data, data.pop('taken', None))
        self.upower = data.pop('upower', False)
        self.hibernation = data.pop('hibernation', self.hibernation)
        self.updating = True
        if self.inputs:
            self.inputs.look()
        sink = data.get('sink') or {}
        sink_device = sink.get('selected') or {}
        sink['can_test'] = bool(
            AUDIO and sink_device.get('id') and media.output_test_player() is not None
        )
        cur_out = getattr(self, 'output_test', None)
        if cur_out:
            if (cur_out[1:3] != (sink_device.get('id'), sink_device.get('index'))
                    or sink_device.get('mute', True) or not sink_device.get('available', True)):
                self.stop_output()
            else:
                sink['testing'] = True
                prev_sink = (self.data or {}).get('sink') or {}
                sink['test_stage'] = prev_sink.get('test_stage') or (
                    cur_out[4][0]['label'] if cur_out[4] else ''
                )
        source = data.get('source') or {}
        device = source.get('selected') or {}
        source['can_test'] = (AUDIO and type(device.get('index')) is int
                              and os.access('/usr/lib/lumenstep/mic-peak', os.X_OK))
        if self.mic_test:
            if (self.mic_test[1:] != (device.get('id'), device.get('index'))
                    or device.get('mute', True) or not device.get('available', True)):
                self.stop_microphone()
            else:
                source['testing'] = True
                if getattr(self, 'mic_auto_leveler', None) is not None:
                    source['auto_leveling'] = True
        for kind, error in self.media_errors.items():
            if kind in data:
                data[kind]['error'] = error
        self.data = data
        captions = getattr(self.desktop, 'captions', None)
        if getattr(captions, '_is_captions_controller', False) is True:
            captions.notify_default_routes(
                sink_id=str(sink_device.get('id') or ''),
                source_id=str(device.get('id') or ''),
                source_muted=bool(device.get('mute', False)),
            )
        if not wifi.can_scan(data):
            self.networks = []
        dev = data['device']
        title = data['connection'] or dev or ('Offline preview' if not PERSONAL else 'No default route')
        symbol = 'network-wireless' if data.get('deviceType') == 'wifi' or dev.startswith('wl') else 'network-wired'
        self.network_symbol = symbol if dev else 'network-offline'
        net_detail = status_controls.connection_detail(data)
        self.network = Indicator(' · '.join(filter(None, ('Network', title, net_detail))),
                                 (self.applet_symbol or self.network_symbol) + '-symbolic')
        self.network_controls.on_status_updated()
        self._sync_bluetooth_indicator(self.bluetooth_service.snapshot())
        self.publish_media()
        self._show_batteries()
        if isinstance(data.get('power_profiles'), dict):
            self.power_profiles = data['power_profiles']
        state = power.shown_power_state(self.live, upower=self.upower)
        battery = state['battery']
        can_power = self.can_control_power()
        if not self._restored_battery_hazard:
            self._restored_battery_hazard = True
            if (self.battery_saver.alert_stage in ('low', 'critical')
                    and battery['present'] and battery.get('capacity') is not None):
                self._on_battery_hazard(self.battery_saver.alert_stage, battery['capacity'], (), silent=True)
        was_saver = self.battery_saver.saver_active
        prev_stage = self.battery_saver.alert_stage
        self.power_manager.adaptive_display = bool(
            self._adaptive_available() and state['backlight'] and self.power_manager.config['adaptive_display'])
        self.power_manager.observe(
            state, self.power_profiles, can_edit=can_power,
            agents=self._running_agents(data), ssh_sessions=data.get('ssh_sessions', 0),
            locked=(RUNTIME / 'locked').exists())
        on_ac = power.on_external_power(battery)
        saver = self.battery_saver.saver_active or self.power_profiles.get('active') == 'power-saver'
        lazy.when_read('local_runtime', lambda: local_runtime.set_power(on_ac=on_ac, saver=saver))
        if getattr(self.desktop, 'ambient', None):
            self.desktop.ambient.power_ok = on_ac and not saver
        if self.battery_saver.saver_active != was_saver or self.battery_saver.alert_stage != prev_stage:
            GLib.timeout_add(450, self.refresh_once)
        self.sync_power_indicator(battery)
        self._watch_lid(state['lid'])
        self._dock_changed()
        self._follow_room_light(state)
        # A power rule may have just asked for another level.
        state = power.shown_power_state(self.live, upower=self.upower)
        self.power_controls.update(state, profiles=self.power_profiles,
                                   saver_active=self.battery_saver.saver_active)
        if (RUNTIME / 'power-failed').exists():
            (RUNTIME / 'power-failed').unlink(missing_ok=True)
            self.error('Power request failed. Check your login session.')
        if self.channel:
            self.publish()
            self.displays.refresh()
        if (RUNTIME / 'lock-failed').exists():
            (RUNTIME / 'lock-failed').unlink()
            self.error('Screen lock failed. Your session is still unlocked.')
        self.updating = False
        if self.look_again:
            self.look_again = False
            self.refresh()
        return False

    def _keep_choices(self, data, taken):
        """Put what the person just set in place of a reading from before it took effect."""
        for kind in ('sink', 'source'):
            group = data.get(kind) or {}
            current = group.get('selected') or {}
            chosen = self.live.shown(f'{kind}.device', current.get('id'), taken=taken)
            if chosen != current.get('id'):
                current = next((d for d in group.get('devices') or () if d['id'] == chosen), current)
                group['selected'] = current or None
            if not current:
                continue
            for name in ('volume', 'mute'):
                current[name] = self.live.shown(f'{kind}.{name}', current.get(name),
                                                device=current['id'], taken=taken)
            if kind == 'sink':
                data.update(volume=current['volume'], mute=current['mute'])
            else:
                data.update(input_volume=current['volume'], input_mute=current['mute'])
        if data.get('wireless') is not None:
            data['wireless'] = self.live.shown('wireless', data['wireless'], taken=taken)
        profiles = data.get('power_profiles')
        if isinstance(profiles, dict) and profiles.get('available'):
            data['power_profiles'] = dict(
                profiles, active=self.live.shown('powerProfile', profiles.get('active'), taken=taken))

    def show(self, page=None, *, focus_key=None):
        resume = page is None and focus_key is None
        if page is None:
            page = 0
        tab = None
        if isinstance(page, str):
            norm = page.strip().lower()
            if norm == 'wallpaper':
                focus_key = 'browse'
            elif norm == 'problem':
                focus_key = 'about.problem'
            if norm in INPUT_TABS:
                page, tab = PAGES['input'], INPUT_TABS[norm]
            elif norm in ACTIONS_TABS:
                page, tab = PAGES['actions'], ACTIONS_TABS[norm]
            else:
                page = PAGES.get(norm, 0)
        if page == PAGES['actions'] and tab is None and focus_key:
            tab = actions_tab(str(focus_key))
        bt = getattr(self, 'bluetooth_controls', None)
        if bt is not None:
            bt.hide()
        net = getattr(self, 'network_controls', None)
        if net is not None:
            net.hide()
        cast_ctrl = getattr(self, 'casting_controls', None)
        if cast_ctrl is not None:
            cast_ctrl.hide()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.hide()
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        # A plain launch brings the current window back with its draft and caret intact.
        if resume and self.channel and self.process.poll() is None:
            subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
            return
        if page == PAGES['accounts']:
            self.online.refresh()
        if page == PAGES['about']:
            self.refresh_system_info()
        # The Usage tab shows what is known of the agents already. Looking at each of them again would hold it up.
        self.usage_opening = page == PAGES['actions'] and tab == ACTIONS_TABS['usage']
        if page == PAGES['actions'] and not self.usage_opening and doors.there(self.desktop, 'assistant'):
            doors.soon(self.desktop, 'assistant', lambda assistant: assistant.refresh_providers())
        bt_svc = getattr(self, 'bluetooth_service', None)
        if bt_svc is not None:
            if page == PAGES['bluetooth']:
                self._bt_active_page = True
                bt_svc.refresh()
                if bt_svc.state.get('powered'):
                    bt_svc.set_discoverable(True)
            elif getattr(self, '_bt_active_page', False):
                self._bt_active_page = False
                bt_svc.leave_settings_page()
        printer_svc = getattr(self, 'printer_service', None)
        if printer_svc is not None:
            printer_svc.set_active(page == PAGES['printers'])
        cast_svc = getattr(self, 'casting_service', None)
        if cast_svc is not None:
            cast_svc.set_page_active(page == PAGES['casting'])
        if page == PAGES['backups']:
            self._ensure_backups().set_active(True)
        elif getattr(self, 'backups_service', None) is not None:
            self.backups_service.set_active(False)
        if self.channel and self.process.poll() is None:
            if page == PAGES['input'] and tab == INPUT_TABS['shortcuts'] and focus_key:
                # A new recording must not appear to have already been saved.
                self.note, self.note_for, self.note_error = '', '', False
            if focus_key is not None:
                self.publish(page, tab=tab, focus_key=focus_key)
            else:
                self.publish(page, tab=tab)
            subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
            return
        if self.channel:
            self.closed(self.channel)
        self.note = ''
        self.undo, self.redo = [], []
        self.last = None
        self.gallery = {}
        self.revealed_serial = ''
        self.problem_draft = ''
        self.networks = self.saved = []
        self.pool.submit(self.desktop.preferences.defaults).add_done_callback(
            lambda task: GLib.idle_add(self._defaults_found, task))
        self._read_terminal_font()
        self.pool.submit(monospace_faces).add_done_callback(
            lambda task: GLib.idle_add(self._monospace_found, task))
        self.fonts = A.discover_font_families(Gtk.Label(), current=self.appearance.state['font_family'])
        self.displays.reset()
        self.displays.refresh()
        env = dict(os.environ, XDG_ACTIVATION_TOKEN=launch_origin.begin(self.desktop, 'LumenSettings'))
        if os.getenv('LUMEN_INSTALLED'):
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        binary = self.root / 'opt/LumenSettings.app/LumenSettings'
        # A private inherited stream keeps credentials off the filesystem and argv.
        with_child, child = socket.socketpair()
        with child:
            self.process = subprocess.Popen([str(binary), '-GSBackend', 'libgnustep-wayland',
                '-GSTheme', self.theme, '-GSSuppressAppIcon', 'YES',
                '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle'], env=env, stdin=child)
        self.channel = with_child
        self.folio_state = dict(folios=[], folioRevision=0)
        threading.Thread(target=self.listen, args=(with_child,), daemon=True).start()
        # The window shows what Assistant, desktop tools and widgets are set to. They are made while it starts, and
        # what is to be shown waits for that, so that the first thing it hears is complete.
        self.unsaid = dict(page=page, tab=tab, focus_key=focus_key)
        doors.ready(self.desktop, ('assistant', 'mcp', 'widgets'), self._say_first)
        self.user_action('read', '')
        self.refresh_system_info()
        self.refresh()

    def _say_first(self):
        first, self.unsaid = self.unsaid, None
        if first:
            self.publish(**first)

    def listen(self, channel):
        try:
            with channel.makefile('rb') as inp:
                while line := inp.readline(65537):
                    if len(line) > 65536:
                        break
                    GLib.idle_add(self.dispatch, channel, json.loads(line))
        except (OSError, ValueError):
            pass
        finally:
            GLib.idle_add(self.closed, channel)

    def _read_terminal_font(self):
        self.terminal = {'face': next(iter(self.monospace)), 'size': 13}
        try:
            config = json.loads(TERMINAL.read_text())
            # Keep the user's zoom baseline when an upgrade replaces a bundled face.
            if type(config['size']) is int and 9 <= config['size'] <= 28:
                self.terminal['size'] = config['size']
            if config['face'] in self.monospace:
                self.terminal['face'] = config['face']
            elif not self.faces_known and isinstance(config['face'], str) and config['face']:
                # Shown under its own name until fontconfig has listed the names people know.
                self.monospace[config['face']] = self.terminal['face'] = config['face']
        except (KeyError, OSError, ValueError, TypeError):
            pass

    def _defaults_found(self, task):
        if task.exception() is not None:
            print('Default apps could not be listed:', repr(task.exception()), file=sys.stderr, flush=True)
            return
        self.defaults = task.result()
        self.publish()

    def _monospace_found(self, task):
        if task.exception() is not None:
            print('Fonts could not be listed:', repr(task.exception()), file=sys.stderr, flush=True)
            return
        self.monospace = {**BUNDLED_MONOSPACE, **{face: label for face, label in task.result() if face not in BUNDLED_MONOSPACE}}
        self.faces_known = True
        self._read_terminal_font()
        self.publish()

    def closed(self, channel):
        channel.close()
        if self.channel is channel:
            self.channel = self.last = None
            if self.return_folio():
                self.publish()
            self._folio_recent = None
            self.studio_action(channel, 'dismiss', None)
            if getattr(self, 'firewall_visible', False):
                self.firewall_page(False)
            if self.inputs:
                self.inputs.load_app_shortcuts(self.inputs.values)
            if self.packages_watch is not None:
                self.packages_watch.cancel()
                self.packages_watch = None
            self.revealed_serial = ''
            self.problem_draft = ''
            if self.usage_shown:
                self.usage_shown = False
                doors.tell(self.desktop, 'assistant', 'show_usage', False)
            if getattr(self, '_bt_active_page', False):
                self._bt_active_page = False
                bt_svc = getattr(self, 'bluetooth_service', None)
                if bt_svc is not None:
                    bt_svc.leave_settings_page()
            printer_svc = getattr(self, 'printer_service', None)
            if printer_svc is not None:
                printer_svc.set_active(False)
            backups_svc = getattr(self, 'backups_service', None)
            if backups_svc is not None:
                backups_svc.set_active(False)
            self.displays._on_window_closing()
            self.displays.reset()
            self.process.poll()

    def notification_preferences(self):
        host = getattr(self.desktop, 'notifications', None)
        if host is not None:
            try:
                return host.preferences()
            except (OSError, ValueError, GLib.Error):
                pass
        return None

    def set_notification(self, value):
        host = getattr(self.desktop, 'notifications', None)
        if host is None or not isinstance(value, list) or len(value) != 2:
            raise ValueError()
        key, mode = value
        if key == 'chime' or isinstance(key, str) and key.startswith(('topic:', 'organize:')):
            if type(mode) is not bool:
                raise ValueError()
        elif not isinstance(key, str) or not key or mode not in ('panel', 'history', 'off'):
            raise ValueError()
        host.set_preference(key, mode)

    def _about_displays(self):
        outputs = getattr(getattr(self, 'displays', None), 'live_outputs', None) or []
        items = []
        for out in outputs:
            if not getattr(out, 'enabled', False):
                continue
            title = out.display_title()
            mode = out.active_mode()
            if mode is not None:
                items.append(f'{title} · {mode.label()}')
            else:
                items.append(title)
        return items

    def hardware_report_state(self):
        """The report About may offer to send: its text, the day one like it went, and whether one is going."""
        report = getattr(self, 'hardware_report', None)
        return {'hardwareReport': dict(report, busy=bool(getattr(self, 'report_busy', False)))} if report else {}

    def read_hardware_report(self, send=None):
        """Ask what the report says now and whether one like it was sent, after sending `send` if given.

        The answer arrives later. Only the latest one counts: an earlier one may be from before a send.
        """
        self.report_asked = asked = getattr(self, 'report_asked', 0) + 1

        def run():
            if send is not None:
                hardware_report.send(send)
            GLib.idle_add(self._hardware_report_read, asked, hardware_report.read())

        threading.Thread(target=run, daemon=True).start()

    def _hardware_report_read(self, asked, report):
        if asked == self.report_asked:
            self.report_busy = False
            self.hardware_report = report
            if self.channel:
                self.publish()
        return False

    def send_hardware_report(self, text):
        """Send the report as the sheet showed it. One that does not go changes nothing and says nothing."""
        report = getattr(self, 'hardware_report', None) or {}
        if (getattr(self, 'report_busy', False) or not may_send_hardware_report() or not report.get('text')
                or report.get('sent') or not isinstance(text, str) or not text.strip()):
            return
        self.report_busy = True
        self.publish()
        # The helper says afterwards whether a report like this one is now on record.
        self.read_hardware_report(send=text)

    def problem_report_state(self):
        """Interactive problem reporting on About, offered in personal sessions and stand-in tests."""
        if not may_send_problem_report():
            return {}
        hw = getattr(self, 'hardware_report', None) or {}
        info = {
            'problemReport': {
                'available': True,
                'busy': bool(getattr(self, 'problem_busy', False)),
                'hasHardware': bool(hw.get('text')),
                'categories': list(problem_report.CATEGORIES),
            },
        }
        draft = getattr(self, 'problem_draft', '')
        if draft:
            info['problemDraft'] = draft
        return info

    def prepare_problem_report(self, payload):
        """Build a scrubbed problem report off the main loop and publish problemDraft for inspection."""
        if getattr(self, 'problem_busy', False) or not may_send_problem_report() or not isinstance(payload, dict):
            return
        category = str(payload.get('category') or 'Apps')
        summary = str(payload.get('summary') or '')
        details = str(payload.get('details') or '')
        contact = str(payload.get('contact') or '')
        include_hardware = bool(payload.get('includeHardware', False))
        include_logs = bool(payload.get('includeLogs', False))
        hw_text = str((getattr(self, 'hardware_report', None) or {}).get('text') or '')
        self.problem_busy = True
        self.problem_draft = ''
        self.last = None
        self.publish()

        def run():
            try:
                draft = problem_report.prepare_report(
                    category,
                    summary,
                    details=details,
                    contact=contact,
                    include_hardware=include_hardware,
                    include_logs=include_logs,
                    hardware_text=hw_text,
                )
                err = ''
            except ValueError as exc:
                draft, err = '', str(exc)
            except Exception:
                draft, err = '', 'Couldn’t prepare the problem report. Try again.'
            GLib.idle_add(self._problem_report_prepared, draft, err)

        threading.Thread(target=run, daemon=True).start()

    def _problem_report_prepared(self, draft, error):
        self.problem_busy = False
        self.problem_draft = draft
        if error:
            say(self, error, 'about.problem.prepare', error=True)
        self.last = None
        if self.channel:
            self.publish()
        return False

    def send_problem_report(self, text):
        """Send the exact report text the person reviewed in the sheet."""
        if getattr(self, 'problem_busy', False) or not may_send_problem_report():
            return
        if not isinstance(text, str) or not text.startswith(problem_report.REPORT_PREFIX):
            return
        category, contact = problem_report.parse_report_metadata(text)
        self.problem_busy = True
        self.problem_draft = ''
        say(self, 'Sending problem report…', 'about.problem.send')
        self.last = None
        self.publish()

        def run():
            ok = problem_report.send_report(text, contact=contact, category=category)
            GLib.idle_add(self._problem_report_sent, ok)

        threading.Thread(target=run, daemon=True).start()

    def _problem_report_sent(self, ok):
        self.problem_busy = False
        if ok:
            say(self, 'Problem report sent. Thank you.', 'about.problem.send')
        else:
            say(self, 'Couldn’t send the problem report. You can still copy the text or try again.',
                'about.problem.send', error=True)
        self.last = None
        if self.channel:
            self.publish()
        return False

    def _backups_battery_saver(self):
        saver = getattr(self, 'battery_saver', None)
        if saver is not None:
            return bool(getattr(saver, 'saver_active', False))
        return False

    def _backups_notify(self, key, *, summary, body, action='Backups & Restore'):
        host = getattr(self.desktop, 'notifications', None)
        if host is None or not hasattr(host, 'shell_notice'):
            return
        from notifications import UPDATES
        host.shell_notice(
            key,
            source=UPDATES,
            level='quiet',
            announce=False,
            summary=summary,
            body=body,
            action=action,
            opens=lambda: self.show(PAGES['backups']),
        )

    def _backups_clear_notify(self, key):
        host = getattr(self.desktop, 'notifications', None)
        if host is not None and hasattr(host, 'clear_notice'):
            host.clear_notice(key)

    @staticmethod
    def _history_config_path():
        override = (os.getenv('LUMEN_HISTORY_CONFIG') or '').strip()
        if override:
            return Path(os.path.abspath(os.path.expanduser(override)))
        xdg = (os.getenv('XDG_CONFIG_HOME') or '').strip()
        if xdg:
            return Path(os.path.abspath(xdg)) / 'lumenstep' / 'history.json'
        return Path.home() / '.config' / 'lumenstep' / 'history.json'

    @staticmethod
    def _has_paired_backup_drive(cfg_path):
        try:
            fd = os.open(cfg_path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_CLOEXEC', 0))
        except OSError:
            return False
        try:
            with os.fdopen(fd, 'rb') as handle:
                fd = -1
                raw = json.loads(handle.read(256 * 1024).decode('utf-8'))
        except (OSError, ValueError, UnicodeDecodeError):
            return False
        finally:
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass
        return isinstance(raw, dict) and isinstance(raw.get('backup_drive'), dict)

    def _setup_backup_watcher(self):
        watch_test = os.getenv('LUMEN_BACKUP_WATCH_TEST') == '1'
        personal = PERSONAL or ('LUMEN_PERSONAL' in os.environ)
        session_test = TEST or ('LUMEN_SESSION_TEST' in os.environ)
        if not ((personal and not session_test) or watch_test):
            return
        cfg_path = self._history_config_path()
        try:
            monitor = Gio.File.new_for_path(str(cfg_path)).monitor_file(Gio.FileMonitorFlags.NONE, None)
            monitor.connect('changed', self._on_backup_config_changed)
            self._backup_cfg_monitor = monitor
        except (OSError, GLib.Error):
            self._backup_cfg_monitor = None
        if self._has_paired_backup_drive(cfg_path):
            delay = 150 if watch_test else 2500
            self._backup_watch_timer = GLib.timeout_add(delay, self._schedule_backup_watcher_import)

    def _on_backup_config_changed(self, *_):
        if self._backup_watch_closed:
            return
        cfg_path = self._history_config_path()
        if self._has_paired_backup_drive(cfg_path):
            if self.backups_service is not None:
                self.backups_service.start_monitoring()
            elif not self._backup_watch_timer:
                self._backup_watch_timer = GLib.timeout_add(150, self._schedule_backup_watcher_import)
        elif self.backups_service is not None:
            self.backups_service.stop_monitoring()

    def _schedule_backup_watcher_import(self):
        self._backup_watch_timer = 0
        if self._backup_watch_closed:
            return False
        cfg_path = self._history_config_path()
        if not self._has_paired_backup_drive(cfg_path):
            return False

        def read_module():
            import backups  # noqa: F401
            GLib.idle_add(self._activate_backup_watcher)

        threading.Thread(target=read_module, name='lumen-backup-watch', daemon=True).start()
        return False

    def _activate_backup_watcher(self):
        if self._backup_watch_closed:
            return False
        if self._has_paired_backup_drive(self._history_config_path()):
            self._ensure_backups().start_monitoring()
        elif self.backups_service is not None:
            self.backups_service.stop_monitoring()
        return False

    def shutdown_backups(self):
        self._backup_watch_closed = True
        if self._backup_watch_timer:
            GLib.source_remove(self._backup_watch_timer)
            self._backup_watch_timer = 0
        if self._backup_cfg_monitor is not None:
            try:
                self._backup_cfg_monitor.cancel()
            except Exception:
                pass
            self._backup_cfg_monitor = None
        if getattr(self, 'backups_service', None) is not None:
            self.backups_service.shutdown()

    def _ensure_backups(self):
        svc = getattr(self, 'backups_service', None)
        if svc is None:
            import backups
            svc = backups.BackupsService(
                schedule=GLib.idle_add,
                on_change=lambda: self.publish() if self.channel else None,
                activities=getattr(self.desktop, 'activities', None),
                notify=self._backups_notify,
                clear_notify=self._backups_clear_notify,
                is_battery_saver=self._backups_battery_saver,
                personal=PERSONAL,
            )
            self.backups_service = svc
        return svc

    def _backups_action(self, key, value):
        if key == 'backups.pageActive':
            if value:
                self._ensure_backups().set_active(True)
            elif getattr(self, 'backups_service', None) is not None:
                self.backups_service.set_active(False)
            return
        svc = self._ensure_backups()
        if key == 'backups.refresh':
            svc.refresh()
        elif key == 'backups.setEnabled':
            svc.set_enabled(bool(value), on_done=self.refresh_system_info)
        elif key == 'backups.browseHistory':
            self.desktop.open('Files', args=['--history'])
        elif key == 'backups.createMilestone':
            label = value if isinstance(value, str) else ''
            svc.create_milestone(label)
        elif key == 'backups.setupDrive' and isinstance(value, dict):
            svc.setup_drive(
                device=str(value.get('device') or ''),
                name=str(value.get('name') or 'LumenStep Backup'),
                encrypt=bool(value.get('encrypt', True)),
                password=str(value.get('password') or ''),
            )
        elif key == 'backups.runNow':
            password = value.get('password', '') if isinstance(value, dict) else (value if isinstance(value, str) else '')
            remember = bool(value.get('remember', True)) if isinstance(value, dict) else True
            svc.run_backup(password=str(password or ''), remember=remember, manual=True)
        elif key == 'backups.cancelJob':
            svc.cancel_job()
        elif key == 'backups.browseDrive':
            mount_path = ''
            if isinstance(value, str) and value.strip():
                mount_path = value.strip()
            else:
                mount_path = str((svc.snapshot().get('backup_drive') or {}).get('mount_path') or '').strip()
            args = ['--history', mount_path] if mount_path else ['--history']
            self.desktop.open('Files', args=args)
        elif key == 'backups.forgetDrive':
            svc.forget_drive(on_done=lambda: svc.stop_monitoring())
        elif key == 'backups.addExcluded' and isinstance(value, str):
            svc.add_excluded(value)
        elif key == 'backups.removeExcluded' and isinstance(value, str):
            svc.remove_excluded(value)
        elif key == 'backups.thin':
            hours = int(value) if isinstance(value, (int, float, str)) and str(value).strip() else 168
            svc.thin(hours, on_done=self.refresh_system_info)
        elif key == 'backups.openRestore':
            try:
                self.desktop.open('Restore LumenStep')
            except KeyError:
                say(self, 'Restore LumenStep is not installed on this computer.', 'backups.openRestore', error=True)
                self.publish()

    def refresh_system_info(self):
        if may_send_hardware_report() and not getattr(self, 'report_busy', False):
            self.read_hardware_report()
        if getattr(self, 'system_info_busy', False):
            return
        pool = getattr(getattr(self, 'desktop', None), 'wall_pool', None) or getattr(self, 'pool', None)
        if pool is None:
            return
        self.system_info_busy = True
        can_reveal = installed_login()
        xwayland = bool(os.getenv('DISPLAY'))
        displays = self._about_displays()
        revealed = getattr(self, 'revealed_serial', '')

        def probe():
            return system_info.read_system_info(
                personal=PERSONAL,
                can_reveal_serial=can_reveal,
                revealed_serial=revealed,
                displays=displays,
                xwayland=xwayland,
            )

        def finish(task):
            self.system_info_busy = False
            if not task.exception():
                self.system_info = task.result()
            if self.channel:
                self.publish()

        pool.submit(probe).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def reveal_serial(self):
        if getattr(self, 'system_info_busy', False):
            return
        if not installed_login():
            say(self, 'Hardware serial lookup is available only in an installed session.', 'about.serial')
            self.publish()
            return
        pool = getattr(getattr(self, 'desktop', None), 'wall_pool', None) or getattr(self, 'pool', None)
        if pool is None:
            return
        self.system_info_busy = True
        say(self, 'Reading the serial number…', 'about.serial')
        self.publish()

        def finish(task):
            self.system_info_busy = False
            exc = task.exception()
            if exc is not None:
                say(self, str(exc) if isinstance(exc, ValueError) else 'Could not read the hardware serial number.',
                    'about.serial', error=True)
                if self.channel:
                    self.publish()
                return
            self.revealed_serial = task.result()
            say(self, '', 'about.serial')
            self.refresh_system_info()

        pool.submit(system_info.reveal_hardware_serial).add_done_callback(
            lambda task: GLib.idle_add(finish, task))

    def _running_agents(self, data):
        return list(dict.fromkeys([*power.desktop_agent_reasons(self.desktop), *data.get('agents', ())]))

    def sync_power_indicator(self, battery):
        manager = self.power_manager
        status = power.format_battery(battery) if battery['present'] else 'AC power'
        if self.battery_saver.saver_active and power.is_discharging(battery):
            status += ' · Battery Saver'
        if manager.keep_unlocked:
            status += ' · Keep Unlocked'
        elif manager.keep_awake:
            status += ' · Keep Awake'
        pixbuf = power.panel_icon(battery, keep_awake=manager.keep_awake, keep_unlocked=manager.keep_unlocked)
        self.battery = Indicator('Power · ' + status, power.panel_icon_name(battery), pixbuf)

    def _lid_ready(self, _source, result):
        try:
            self._lid_proxy = Gio.DBusProxy.new_for_bus_finish(result)
        except GLib.Error:
            return
        self._lid_proxy.connect('g-properties-changed', self._dock_changed)
        self._dock_changed()

    def _dock_changed(self, *_args):
        proxy = getattr(self, '_lid_proxy', None)
        if proxy is None:
            return
        closed = proxy.get_cached_property('LidIsClosed')
        battery = proxy.get_cached_property('OnBattery')
        if closed is None or battery is None:
            return
        self.displays.set_docked(closed.unpack() and not battery.unpack()
                                 and self.power_manager.config['ac']['lid_action'] == 'docked'
                                 and self.can_control_power())

    def _watch_lid(self, lid):
        """Poll the lid often enough to lock promptly, and only while a rule needs it."""
        needed = bool(lid.get('present') and self.power_manager.lid_action == 'lock' and self.can_control_power())
        if needed and not self._lid_timer:
            self._lid_timer = GLib.timeout_add_seconds(1, self._check_lid)
        elif not needed and self._lid_timer:
            GLib.source_remove(self._lid_timer)
            self._lid_timer = 0

    def _check_lid(self):
        self.power_manager.check_lid(power.read_lid())
        return True

    def power_changed(self):
        """Show an accepted power change everywhere without waiting for the next poll."""
        self.power_controls.refresh()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
        if self.can_control_power():
            GLib.timeout_add(450, self.refresh_once)

    def power_profiles_snapshot(self):
        return getattr(self, 'power_profiles', {'available': False, 'profiles': [], 'active': None})

    def _auto_set_power_profile(self, profile):
        if not (self.can_control_power() and self.power_profiles.get('available')
                and profile in self.power_profiles.get('profiles', ())):
            return False
        self._write_power_mode(profile, lambda ok: self.refresh_once())
        return True

    def _write_power_mode(self, profile, finish):
        self.power_profiles = dict(self.power_profiles, active=profile)
        self.live.expect('powerProfile', profile)

        def done(task):
            ok = not task.exception() and bool(task.result())
            if not ok:
                self.live.failed('powerProfile', profile)
            finish(ok)
            return False

        self.writes.submit(power.set_power_profile, profile, enabled=True).add_done_callback(
            lambda task: GLib.idle_add(done, task))

    def set_power_mode(self, profile):
        profiles = self.power_profiles.get('profiles', ())
        if not (self.can_control_power() and self.power_profiles.get('available') and profile in profiles):
            raise ValueError('Power mode unavailable')
        self.power_manager.note_profile(profile)

        def finish(ok):
            if not ok:
                print('Settings power: power-profiles-daemon refused the mode or did not answer', flush=True)
                say(self, "The power mode couldn't be changed. Try again.", 'powerProfile', error=True)
            self.refresh_once()

        self._write_power_mode(profile, finish)
        self.power_controls.refresh()
        if self.channel:
            self.publish()

    def _power_choices(self, key, source=None):
        profiles = self.power_profiles_snapshot()
        return {
            'displayOff': power.DISPLAY_OFF_DELAYS, 'lockDelay': power.LOCK_DELAYS,
            'sleepDelay': power.SLEEP_DELAYS, 'lidAction': power.LID_ACTIONS.get(source, ()),
            'ruleProfile': tuple(profiles['profiles']) if profiles.get('available') else (),
            'criticalAction': power.CRITICAL_ACTIONS, 'autoSaverLevel': (0, *power.AUTO_SAVER_PERCENTS),
        }[key]

    def _power_value(self, key, source=None):
        """The current choice as Settings edits it: a switch or an index."""
        config = self.power_manager.config
        if key in POWER_RULES:
            value = config[source][POWER_RULES[key]]
        elif key == 'autoSaverLevel':
            value = config['auto_saver_percent'] if self.battery_saver.auto_saver else 0
        elif key == 'criticalAction':
            value = config['critical_action']
        else:
            return int({'batterySaver': self.battery_saver.saver_active or config['manual_saver'],
                        'agentKeepAwake': config['agent_keep_awake'],
                        'sshKeepAwake': config['ssh_keep_awake_ac'],
                        'deviceBatteryNotices': config['device_battery_notices']}[key])
        choices = self._power_choices(key, source)
        return choices.index(value) if value in choices else -1

    def _apply_power_choice(self, key, value):
        manager, profiles = self.power_manager, self.power_profiles_snapshot()
        source = None
        if key in POWER_RULES:
            source, value = value
            if source not in power.LID_ACTIONS:
                raise ValueError('Unknown power source')
        if type(value) not in (int, bool) or value < 0:
            raise ValueError('Unknown power choice')
        if key in ('batterySaver', 'agentKeepAwake', 'sshKeepAwake', 'deviceBatteryNotices'):
            if value not in (0, 1):
                raise ValueError('Unknown power choice')
            if key == 'batterySaver':
                manager.set_manual_saver(bool(value), profiles=profiles)
            else:
                manager.set_option({'agentKeepAwake': 'agent_keep_awake',
                                    'sshKeepAwake': 'ssh_keep_awake_ac',
                                    'deviceBatteryNotices': 'device_battery_notices'}[key], bool(value))
        else:
            choice = self._power_choices(key, source)[value]
            if key in POWER_RULES:
                manager.set_rule(source, POWER_RULES[key], choice)
            elif key == 'criticalAction':
                manager.set_option('critical_action', choice)
            else:
                if choice:
                    manager.set_auto_saver_percent(choice, profiles=profiles)
                manager.set_auto_saver(bool(choice), profiles=profiles)
        self.power_changed()

    def _set_stay_awake(self, key, value):
        manager = self.power_manager
        if not self.can_control_power() or type(value) is not int or value < 0:
            raise ValueError('Stay awake unavailable')
        if key == 'stayAwake':
            mode, duration = power.STAY_AWAKE_MODES[value], manager.stay_awake.duration
        else:
            mode, duration = manager.stay_awake.mode, power.STAY_AWAKE_DURATIONS[value]
        if not manager.set_stay_awake(mode, duration):
            say(self, 'The battery is too low. Connect a power source first.', key, error=True)
        self.power_changed()

    def _set_charge_limit(self, enabled):
        """Ask the seat to change the firmware limit. The system may ask for a password."""
        exits = getattr(self.desktop, 'leaving', None)
        if self.charge_limit_pending or enabled not in (0, 1):
            return
        if getattr(exits, 'channel', None) is None:
            raise ValueError('Seat service unavailable')
        limit = 80 if enabled else 100
        self.charge_limit_pending = True
        say(self, 'Waiting for permission to change the charge limit…', 'chargeLimit')

        def finish(reply):
            self.charge_limit_pending = False
            if reply and reply.get('accepted'):
                say(self, 'Charging stops at 80%.' if limit == 80 else 'Charging continues to 100%.', 'chargeLimit')
            else:
                say(self, (reply or {}).get('error') or 'Could not change the charge limit. Try again.',
                    'chargeLimit', error=True)
            self.publish()
            self.refresh_once()

        exits.later(lambda: request_machine_setting(exits, 'charge-limit', limit=limit), finish)

    def _set_hibernate_after(self, value):
        """Ask the seat to change how long a suspend lasts. The system may ask for a password."""
        exits = getattr(self.desktop, 'leaving', None)
        if self.hibernate_pending:
            return
        if type(value) is not int or not 0 <= value < len(power.HIBERNATE_DELAYS):
            raise ValueError('Unknown power choice')
        if not self.can_control_power() or getattr(exits, 'channel', None) is None:
            raise ValueError('Seat service unavailable')
        delay = power.HIBERNATE_DELAYS[value]
        self.hibernate_pending = True
        say(self, 'Waiting for permission to change when this computer hibernates…', 'hibernateAfter')

        def finish(reply):
            self.hibernate_pending = False
            if reply and reply.get('accepted'):
                self.hibernation = dict(self.hibernation, delay=delay)
                say(self, f'Hibernates after {power.delay_name(delay)} of suspend on battery.' if delay
                    else 'Stays suspended and does not hibernate.', 'hibernateAfter')
            else:
                say(self, (reply or {}).get('error') or 'Could not change when this computer hibernates. Try again.',
                    'hibernateAfter', error=True)
            self.publish()
            self.refresh_once()

        exits.later(lambda: request_machine_setting(exits, 'hibernate-after', delay=delay), finish)

    def device_battery_notices_enabled(self) -> bool:
        """Whether to tell the person when a wireless device's battery runs low (Settings, Power)."""
        manager = getattr(self, 'power_manager', None)
        return manager is None or manager.config.get('device_battery_notices', True) is not False

    def power_data(self, state):
        """The Power page, resolved to labels and indexes."""
        manager, battery = self.power_manager, state['battery']
        live, config = manager.snapshot(), manager.config
        watts = battery.get('power_watts') if battery.get('status') in ('Charging', 'Discharging') else None
        health = [f"{battery['health_percent']}% health" if battery.get('health_percent') is not None else '',
                  f"{battery['cycle_count']} cycles" if battery.get('cycle_count') is not None else '']
        keyboard = state.get('kbd_backlight')
        sources = {}
        for source in power.LID_ACTIONS:
            sources[source] = {key: self._power_value(key, source) for key in POWER_RULES}
            sources[source]['lidActions'] = [power.LID_ACTION_NAMES[a] for a in power.LID_ACTIONS[source]]
        return dict(
            editable=self.can_control_power(),
            battery=power.format_battery(battery) + (f' · {watts:.1f} W' if watts else ''),
            health=' · '.join(filter(None, health)),
            chargeLimitSupported=bool(battery.get('charge_limit_supported')),
            chargeLimited=(battery.get('charge_limit') or 100) < 100,
            chargeLimitPending=self.charge_limit_pending,
            # A choice made earlier stays in reach, so that it can be turned off.
            hibernateSupported=bool(self.hibernation['supported'] or self.hibernation['delay']),
            hibernateAfter=(power.HIBERNATE_DELAYS.index(self.hibernation['delay'])
                            if self.hibernation['delay'] in power.HIBERNATE_DELAYS else -1),
            hibernateChoices=[power.delay_name(value) for value in power.HIBERNATE_DELAYS],
            hibernatePending=self.hibernate_pending,
            stayAwake=power.STAY_AWAKE_MODES.index(live['stayAwakeMode']),
            stayAwakeDuration=power.STAY_AWAKE_DURATIONS.index(live['stayAwakeDuration']),
            stayAwakeDurations=list(power.STAY_AWAKE_DURATION_NAMES),
            inhibitors=power.active_inhibitors(live),
            agentKeepAwake=config['agent_keep_awake'], sshKeepAwake=config['ssh_keep_awake_ac'],
            tlpActive=bool(self.power_profiles_snapshot().get('tlp_active')),
            kbdBrightness=keyboard['percent'] if keyboard else None,
            batterySaver=self._power_value('batterySaver'),
            deviceBatteryNotices=self.device_battery_notices_enabled(),
            autoSaverLevel=self._power_value('autoSaverLevel'),
            autoSaverLevels=['Never', *(f'At {percent}%' for percent in power.AUTO_SAVER_PERCENTS)],
            criticalAction=self._power_value('criticalAction'),
            lidPresent=bool(state['lid'].get('present')),
            source=manager.source or ('ac' if power.on_external_power(battery) else 'battery'),
            sources=sources,
            displayOffChoices=[power.delay_name(value) for value in power.DISPLAY_OFF_DELAYS],
            lockDelayChoices=[power.delay_name(value) for value in power.LOCK_DELAYS],
            sleepDelayChoices=[power.delay_name(value) for value in power.SLEEP_DELAYS],
        )

    def _on_battery_hazard(self, level, capacity, actions, *, silent=False):
        host = getattr(self.desktop, 'notifications', None)
        if host is None:
            return
        if level == 'critical':
            summary = f'Critical battery ({capacity}%)'
            body = 'Connect a power source soon to avoid losing work.'
            if actions:
                body = f"Battery Saver {' and '.join(actions)}. {body}"
        else:
            summary = f'Low battery ({capacity}%)'
            if actions:
                body = f"Battery Saver {' and '.join(actions)}. Settings restore when plugged in."
            else:
                body = 'Connect a power source soon.'
        host.system_hazard('battery', summary=summary, body=body, level=level, silent=silent)

    def _on_battery_clear(self, key):
        host = getattr(self.desktop, 'notifications', None)
        if host is not None:
            host.clear_hazard(key)

    def publish(self, page=None, *, tab=None, focus_key=None):
        history = getattr(self.desktop, "clipboard", None)
        if history is not None:
            history.sync_appearance()
        workspace = getattr(self.desktop, "workspace", None)
        if workspace is not None:
            workspace.sync_appearance()
        privacy = getattr(self.desktop, "privacy", None)
        if privacy is not None:
            privacy.sync_appearance()
        dictation = getattr(self.desktop, "dictation", None)
        if dictation is not None:
            dictation.sync_appearance()
        captions = getattr(self.desktop, "captions", None)
        if captions is not None:
            captions.sync_appearance()
        bt = getattr(self, 'bluetooth_controls', None)
        if bt is not None:
            bt.sync_appearance()
        net = getattr(self, 'network_controls', None)
        if net is not None:
            net.sync_appearance()
        cast_ctrl = getattr(self, 'casting_controls', None)
        if cast_ctrl is not None:
            cast_ctrl.sync_appearance()
        qs = getattr(self, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.sync_appearance()
        if not self.channel:
            return
        if self.unsaid:
            if page is not None:
                self.unsaid = dict(page=page, tab=tab, focus_key=focus_key)
            return
        prefs = self.desktop.preferences
        state = power.shown_power_state(self.live, upower=self.upower)
        models = local_models.snapshot()
        self._watch_packages(models)
        if models.get('available'):
            local_models.measure(lambda: GLib.idle_add(self._models_changed))
        about_data = dict(getattr(self, 'system_info', {}) or {})
        live_displays = self._about_displays()
        if about_data and live_displays and about_data.get('displays') != live_displays:
            about_data['displays'] = live_displays
            about_data['copyText'] = system_info.format_copy_text(about_data)
        about_data['busy'] = bool(getattr(self, 'system_info_busy', False))
        recent = recent_history.recent_state()
        recent_settings = (dict({name: recent[name] for name in RECENT_SETTINGS.values()},
                                retention=recent_history.RECENT_RETAIN_DAYS, limit=recent_history.RECENT_LIMIT)
                           if recent is not None else None)
        live_output_names = [o.name for o in getattr(self.displays, 'live_outputs', ()) if getattr(o, 'enabled', False)]
        osk_ctrl = getattr(self.desktop, 'osk', None)
        ar_ctrl = getattr(self.desktop, 'autorotate', None)
        bt_snap = self.bluetooth_service.snapshot() if getattr(self, 'bluetooth_service', None) is not None else {}
        inputs_snap = self.inputs.snapshot(outputs=live_output_names) if self.inputs else {}
        periph_power = self.peripheral_snapshot(inputs_snap)
        if inputs_snap and periph_power.get('stylus', {}).get('present'):
            inputs_snap['stylus.present'] = 1
            inputs_snap['stylus.shown'] = 1
        data = dict(self.data, **self.appearance.state, **self.folio_state,
                    folioScheme=self.appearance.effective_scheme(), folioUndo=self.can_undo_folio(),
                    folioTrying=self._folio_before_try is not None,
                    folioActive=self.appearance.state.get('folio', ''), fonts=self.fonts, personal=PERSONAL, profile=self.profile,
                    about=about_data,
                    terminalFonts=list(self.monospace.values()), terminalSize=self.terminal['size'],
                    terminalFace=self.terminal['face'], terminalIndex=list(self.monospace).index(self.terminal['face']),
                    inputs=inputs_snap,
                    peripheralBatteries=periph_power,
                    osk=osk_ctrl.snapshot() if osk_ctrl is not None else {},
                    autorotate=ar_ctrl.snapshot() if ar_ctrl is not None else {},
                    dictation=dictation.snapshot() if dictation is not None else {},
                    localModels=models,
                    hfBrowser=dict(getattr(self, 'hf_browser', {})),
                    ambient=self.desktop.ambient.snapshot() if getattr(self.desktop, 'ambient', None) else {},
                    assistant=self.desktop.assistant.snapshot() if getattr(self.desktop, 'assistant', None) is not None else {},
                    mcp=self.desktop.mcp.snapshot() if getattr(self.desktop, 'mcp', None) is not None else {},
                    actionsProviders=(
                        history.actions.providers_snapshot()
                        if (history is not None and getattr(history, 'actions', None) is not None
                            and hasattr(history.actions, 'providers_snapshot'))
                        else []
                    ),
                    seat=SEAT, accounts=self.online.enabled, online=self.online.snapshot(),
                    note=self.note, notePage=self.note_page, noteFor=getattr(self, 'note_for', ''),
                    noteError=bool(getattr(self, 'note_error', False)), defaults=self.defaults,
                    defaultSections=prefs.sections,
                    clipboard=dict(enabled=history.enabled, images=history.images, panel=history.panel,
                                   clearOnLock=history.clear_on_lock, persist=history.persist,
                                   available=history.available, error=history.error) if history else {},
                    notifications=self.notification_preferences(), canUndo=bool(self.undo), canRedo=bool(self.redo),
                    canUndoLayout=bool(self.undo and 'display.layout' in self.undo[-1][1] and
                                       self.displays._matches_preview(self.undo[-1][1]['display.layout'], self.displays.live_outputs)),
                    adaptiveBrightness=self._adaptive_snapshot(state),
                    brightness=(state['backlight'] or {}).get('percent'),
                    lid=power.format_lid(state['lid']),
                    battery=(power.format_battery(state['battery']) + ' · Battery Saver active'
                             if getattr(self, 'battery_saver', None) and self.battery_saver.saver_active
                             and not state['battery'].get('ac_online')
                             and state['battery'].get('status') not in ('Charging', 'Full')
                             else power.format_battery(state['battery'])),
                    batteryPresent=bool(state['battery'].get('present')),
                    power=self.power_data(state),
                    batterySaverActive=bool(getattr(getattr(self, 'battery_saver', None), 'saver_active', False)),
                    autoSaver=bool(getattr(getattr(self, 'battery_saver', None), 'auto_saver', True)),
                    powerProfiles=[power.PROFILE_LABELS.get(p, p)
                                   for p in (self.power_profiles_snapshot().get('profiles') or ())
                                   if self.power_profiles_snapshot().get('available')],
                    powerProfileIndex=(
                        self.power_profiles_snapshot()['profiles'].index(self.power_profiles_snapshot()['active'])
                        if (self.power_profiles_snapshot().get('available')
                            and self.power_profiles_snapshot().get('active') in self.power_profiles_snapshot().get('profiles', ()))
                        else -1
                    ),
                    powerProfileLabel=power.PROFILE_LABELS.get(self.power_profiles_snapshot().get('active'), ''),
                    idle=idle_index(),
                    idleFailed=(RUNTIME / 'idle-failed').exists(), wallpaper=self.desktop.background, gallery=self.gallery,
                    dodge=int(prefs.dodge), tabletDock=dock_place.TABLET_MODES.index(getattr(prefs, 'tablet_dock', 'automatic')),
                    position=dock_place.POSITIONS.index(dock_place.position(self.desktop)),
                    webSuggestions=int(bool(getattr(prefs, 'web_suggestions', False))),
                    clockFormat=clock_format.VALID_CLOCK_FORMATS.index(clock_format.read_clock_format_pref()),
                    # What Automatic comes to here, so the page's own clocks read as the panel's does.
                    clockHours=12 if clock_format.effective_clock_format() == '12h' else 24,
                    size=list(SIZES.values()).index(prefs.size), startups=prefs.startups,
                    checkpointSeconds=CHECKPOINT_SECONDS if prefs.startup in RESTORE_MODES else 0,
                    startup=prefs.startups.index(prefs.startup),
                    terminalExitWarning=int(bool(getattr(prefs, 'terminal_exit_warning', True))),
                    screens=self.displays.snapshot(),
                    networkBusy=self.network_busy, canScan=wifi.can_scan(self.data),
                    networks=[wifi.network_row(entry) for entry in self.networks],
                    saved=[dict(id=uuid, name=name) for name, uuid in self.saved],
                    bluetooth=bt_snap,
                    printers=self.printer_service.snapshot() if getattr(self, 'printer_service', None) is not None else {},
                    recent=recent_settings,
                    crashReports=crash_reports.snapshot(),
                    usagePulse=usage_pulse.snapshot(),
                    demo=sorted(self.desktop.capture.demo.selected),
                    continuity=self.continuity_service.snapshot() if getattr(self, 'continuity_service', None) is not None else {},
                    casting=self.casting_service.snapshot() if getattr(self, 'casting_service', None) is not None else {},
                    backups=self.backups_service.snapshot() if getattr(self, 'backups_service', None) is not None else {},
                    vpns=list(self.data.get('vpns') or ()),
                    firewall=getattr(self, "firewall", {}),
                    **self.widget_state(), **self.place_state(), **self.time_zone_state(), **self.computer_name_state(),
                    **self.formats_state(),
                    **self.hardware_report_state(),
                    **self.problem_report_state())
        if page is not None:
            data['page'] = page
        if tab is not None:
            data['tab'] = tab
        if focus_key:
            data['focusKey'] = str(focus_key)
        payload = json.dumps(data).encode() + b'\n'
        if self.last != payload or page is not None or tab is not None or focus_key:
            try:
                self.channel.sendall(payload)
                self.last = payload
            except OSError:
                self.closed(self.channel)

    def widget_host(self):
        """The shell's in-process broker, or None when these settings run standalone."""
        return getattr(self.desktop, 'widgets', None)

    def widget_state(self):
        broker = self.widget_host()
        if broker is not None:
            placed = [w for w in getattr(broker, '_placed', {}).values() if not getattr(w, 'retired', False)]
            enabled = bool(getattr(broker, '_desktop_enabled', True))
            count = len(placed)
        else:
            saved = read_widgets_state()
            enabled = bool(saved.get('desktop_enabled', True))
            count = len(saved.get('placed') or ())
        return {'widgetsEnabled': enabled, 'widgetsCount': count}

    def place_state(self):
        return {'placeLabel': my_place.label(my_place.read_place()), 'placeBusy': self.place_busy}

    def _place_changed(self):
        """Widgets that use My place read again, in this process or in the standalone host."""
        broker = self.widget_host()
        if broker is not None:
            broker.on_place_changed()
        else:
            send_widget_op({'op': 'place_changed'})

    def place_action(self, action, value):
        """Set My place from a typed town, or forget it. The lookup runs off the main loop."""
        if action == 'clear':
            try:
                my_place.write_place(None, personal=PERSONAL)
                say(self, 'My place was removed.', 'place.clear')
                self._place_changed()
            except OSError:
                say(self, 'Could not remove My place. Try again.', 'place.clear', error=True)
        elif action == 'set' and not self.place_busy:
            typed = ' '.join(str(value or '').split())[:80]
            if not typed:
                say(self, 'Type a town or city, such as “Lisbon” or “Springfield, IL”.', 'place.set', error=True)
            else:
                self.place_busy = True
                threading.Thread(target=self._find_place, args=(typed,), daemon=True).start()
        self.publish()

    def _find_place(self, typed):
        try:
            import widget_weather
            import widgets      # its fetcher keeps the request on the one approved host
            fetcher = widgets.WidgetHttpFetcher()
            found = my_place.lookup(typed, lambda url: fetcher.fetch(url, [widget_weather.GEOCODING_HOST]))
            error = ''
        except my_place.PlaceError as exc:
            found, error = None, str(exc)
        except Exception:       # offline, or an answer that could not be read
            found, error = None, 'Could not look that up. Check your connection and try again.'
        GLib.idle_add(self._found_place, found, error)

    def _found_place(self, found, error):
        self.place_busy = False
        if found is not None:
            try:
                found = my_place.write_place(found, personal=PERSONAL)
                say(self, f'My place is {my_place.label(found)}.', 'place.set')
                self._place_changed()
            except OSError:
                say(self, 'Could not save My place. Try again.', 'place.set', error=True)
        else:
            say(self, error, 'place.set', error=True)
        self.last = None
        if self.channel is not None:
            self.publish()
        return False

    def time_zone_state(self):
        """The zone in effect and whether this session may change it. Settings names the zone."""
        service = getattr(self, 'time_zone', None)
        if service is None:
            return {}
        return {'timeZone': dict(zone=service.zone() or '', editable=service.enabled, reason=service.reason,
                                 busy=self.time_zone_busy, result=self.time_zone_result)}

    def set_time_zone(self, zone):
        """Ask the system for another time zone. It may ask an administrator for a password."""
        service = self.time_zone
        if self.time_zone_busy:
            return
        # A name that is not one of this system's zones goes nowhere.
        if not time_zone.valid_zone(zone):
            self.time_zone_result = time_zone.INVALID
        elif not service.enabled:
            self.time_zone_result = time_zone.UNAVAILABLE
        elif zone != service.zone():
            self.time_zone_busy = True
            threading.Thread(target=self._change_time_zone, args=(zone,), daemon=True).start()
        self.publish()

    def _change_time_zone(self, zone):
        try:
            self.time_zone.set(zone)
            result = 'changed'
        except time_zone.TimeZoneError as refusal:
            result = refusal.kind
        except Exception:       # no bus to ask on
            result = time_zone.UNAVAILABLE
        GLib.idle_add(self._time_zone_set, result)

    def _time_zone_set(self, result):
        # The folder watch reports the change too. Whichever comes first applies it.
        self.time_zone_follower.check()
        self.time_zone_busy = False
        self.time_zone_result = result
        if self.channel is not None:
            self.last = None
            self.publish()
        return False

    def _time_zone_changed(self, zone):
        """The system's time zone changed, here or elsewhere. Everything that shows local time reads again."""
        # What was said about the last request here does not describe a zone set elsewhere.
        self.time_zone_result = ''
        time_zone.apply_to_process(zone)
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
        for name in ('clock_popover', 'widgets'):
            clock = getattr(self.desktop, name, None)
            if clock is not None:
                clock.on_time_zone_changed()
        if self.channel is not None:
            self.last = None
            self.publish()

    def firewall_page(self, active):
        monitor = getattr(self, 'firewall_monitor', None)
        if monitor:
            monitor.cancel()
            self.firewall_monitor = None
        self.firewall_visible = active
        if not active:
            self.firewall.pop('connections', None)
            self.firewall.pop('apps', None)
            self.firewall.pop('appsNote', None)
        if active:
            if installed_login() and not TEST:
                status = Gio.File.new_for_path('/run/lumenstep-firewall/status.json')
                try:
                    self.firewall_monitor = status.monitor_file(Gio.FileMonitorFlags.NONE, None)
                    self.firewall_monitor.connect('changed', self._firewall_changed)
                except GLib.Error:
                    pass  # Refresh remains available.
            self.firewall_action({'op': 'status'})

    def _firewall_changed(self, monitor, *args):
        if monitor is self.firewall_monitor and not self.firewall.get('busy'):
            self.firewall_action({'op': 'status'})

    def firewall_action(self, message):
        if not isinstance(message, dict) or self.firewall.get('busy'):
            return
        if not installed_login() or TEST:
            self.firewall = {'error': 'Open Firewall in an installed desktop session.'}
            self.publish()
            return
        self.firewall.update(busy=True, error='')
        self.publish()
        threading.Thread(target=self._firewall_request, args=(message,), daemon=True).start()

    def _firewall_request(self, message):
        try:
            reply = subprocess.run(['/usr/bin/python3', '-IB', '/usr/lib/lumenstep/firewall/client.py'],
                                   input=json.dumps(message), text=True, stdout=subprocess.PIPE,
                                   timeout=130, check=True)
            state = json.loads(reply.stdout)
            if not isinstance(state, dict):
                raise ValueError()
        except (ValueError, OSError, subprocess.SubprocessError):
            state = {'error': 'Could not reach the firewall. Try again.'}
        GLib.idle_add(self._firewall_finished, state, message.get('op'))

    def _firewall_finished(self, state, op):
        if not getattr(self, 'firewall_visible', True):
            state.pop('connections', None)
            state.pop('apps', None)
            state.pop('appsNote', None)
        if op == 'status' or 'enabled' in state:
            for key in ('connections', 'apps', 'appsNote'):
                if key in self.firewall:
                    state[key] = self.firewall[key]
            self.firewall = state
        else:
            if op in ('app', 'apps'):
                self.firewall.pop('appsNote', None)
            self.firewall.update(state)
        self.firewall['busy'] = False
        self.publish()

    def computer_name_state(self):
        """The computer's name and whether this session may change it."""
        service = getattr(self, 'computer_name', None)
        if service is None:
            return {}
        # A preview shows a sample computer, so it does not read this one's name.
        return {'computerName': dict(name=service.name() if service.enabled else '', editable=service.enabled,
                                     reason=service.reason, busy=self.computer_name_busy,
                                     result=self.computer_name_result)}

    def set_computer_name(self, name):
        """Ask the system to rename the computer. It may ask an administrator for a password."""
        service = self.computer_name
        if self.computer_name_busy:
            return
        # A name no computer could have goes nowhere.
        if not computer_name.valid_name(name):
            self.computer_name_result = computer_name.INVALID
        elif not service.enabled:
            self.computer_name_result = computer_name.UNAVAILABLE
        elif name != service.name():
            self.computer_name_busy = True
            threading.Thread(target=self._change_computer_name, args=(name,), daemon=True).start()
        self.publish()

    def _change_computer_name(self, name):
        try:
            self.computer_name.set(name)
            result = 'changed'
        except computer_name.ComputerNameError as refusal:
            result = refusal.kind
        except Exception:       # no bus to ask on
            result = computer_name.UNAVAILABLE
        GLib.idle_add(self._computer_name_set, result)

    def _computer_name_set(self, result):
        self.computer_name_busy = False
        self.computer_name_result = result
        if result == 'changed':
            # About says the name in its summary and in what Copy System Info copies.
            self.refresh_system_info()
        if self.channel is not None:
            self.last = None
            self.publish()
        return False

    def formats_state(self):
        """The country whose formats the account has. Settings names it and writes its examples."""
        if not hasattr(self, 'formats_busy'):
            return {}
        service = getattr(self, 'time_zone', None)
        speaks = account_formats.language()
        return {'formats': dict(country=account_formats.country(service.zone() or '' if service else ''),
                                language=speaks,
                                # A language other than English writes its own dates and numbers, whatever the country.
                                words=not region_formats.english(speaks),
                                busy=self.formats_busy, result=self.formats_result)}

    def set_formats(self, country):
        """Give the account a country's formats. Nobody is asked for a password: the choice is the account's own."""
        if self.formats_busy:
            return
        try:
            wanted = account_formats.choose(country)
        except (LookupError, OSError):
            self.formats_result = 'failed'
            self.publish()
            return
        # The desktop's own parts read the choice itself, so they change now.
        self._formats_changed()
        self.formats_busy = True
        self.formats_result = ''
        threading.Thread(target=self._prepare_formats, args=(country, wanted), daemon=True).start()
        self.publish()

    def _prepare_formats(self, country, wanted):
        # Apps written for other desktops need the computer's own data for the country. Making it takes a while.
        try:
            account_formats.prepare(country, installed=INSTALLED)
        except Exception:
            pass
        GLib.idle_add(self._formats_prepared, wanted)

    def _formats_prepared(self, wanted):
        kept = account_formats.export(wanted, installed=INSTALLED)
        self.formats_busy = False
        self.formats_result = 'kept' if kept else 'changed'
        if self.channel is not None:
            self.last = None
            self.publish()
        return False

    def _formats_changed(self):
        """The account's formats changed. Everything of the shell's that writes a date, a time or a number reads again."""
        clock_format.sync_gsettings_clock_format(clock_format.effective_clock_format())
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
        for name in ('clock_popover', 'widgets'):
            clock = getattr(self.desktop, name, None)
            if clock is not None:
                clock.on_clock_format_changed()

    def widgets_action(self, action, value):
        broker = self.widget_host()
        if action == 'enabled':
            enabled = bool(value)
            if broker is not None:
                broker._handle_client_op({'op': 'set_desktop_enabled', 'enabled': enabled})
            else:
                write_widgets_state({'desktop_enabled': enabled})
                send_widget_op({'op': 'set_desktop_enabled', 'enabled': enabled})
        elif action in ('browse', 'create'):
            if broker is not None:
                broker.show_studio(mode=action)
            else:
                # show-notifications maps `browse` and `create` to the studio trigger files.
                try:
                    subprocess.Popen(['/usr/lib/lumenstep/show-notifications', action],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                except OSError as error:
                    print('Could not open Widgets:', error, flush=True)
        self.publish()

    def wireless_task(self, key, value):
        channel = self.channel
        quiet = False
        if self.network_busy or not self.data.get('manager'):
            raise ValueError()
        if key in ('join', 'scan', 'connect') and not wifi.can_scan(self.data):
            say(self, 'Turn on Wi-Fi and try again.', key, error=True)
            return
        if key == 'wireless':
            if not (self.data.get('wifiHardware') and self.data.get('wifiAllowed') and value in (0, 1)):
                raise ValueError()
            task = lambda: wifi.nm('radio', 'wifi', 'on' if value else 'off')
        elif key == 'scan':
            # After joining, the list is read again without a new search.
            quiet = value == 'again'
            task = lambda: wifi.nearby_entries(rescan=not quiet)
        elif key == 'saved':
            task = wifi.saved
        elif key == 'join':
            address, password = value
            if not isinstance(password, str):
                raise ValueError()
            entry = next((entry for entry in self.networks if entry['bssid'] == address), {})
            mode = entry.get('joinMode')
            if mode not in ('open', 'password'):
                raise ValueError()
            name = entry['ssid']
            task = lambda: wifi.join(address, password if mode == 'password' else None)
        else:
            # Only a profile this page has listed, whatever the request says.
            known = {entry['uuid']: entry['ssid'] for entry in self.networks if entry['uuid']}
            known.update((uuid, name) for name, uuid in self.saved)
            if not isinstance(value, str) or value not in known:
                raise ValueError()
            uuid, name = value, known[value]
            task = lambda: wifi.nm('connection', 'up' if key == 'connect' else 'delete', 'uuid', uuid)
        def finish(result):
            self.network_busy = False
            if key == 'wireless' and result.exception():
                self.live.failed('wireless', bool(value))
            self.refresh()
            if self.channel is not channel:
                self.publish()
                return
            if result.exception():
                # Only what kind of failure: the request itself can hold a Wi-Fi password.
                print('Settings network: NetworkManager did not finish', key, type(result.exception()).__name__, flush=True)
                say(self, NETWORK_FAILED[key], key, error=True)
            elif key in ('scan', 'saved'):
                setattr(self, 'networks' if key == 'scan' else 'saved', result.result())
                if not quiet:
                    say(self, '' if result.result() else
                        'No saved Wi-Fi networks.' if key == 'saved' else 'No networks found. Move closer to your router and search again.', key)
            else:
                self.saved = []
                if key == 'wireless':
                    self.networks = []
                    say(self, '', key)
                else:
                    say(self, f'Forgot {name}.' if key == 'forget' else f'Connected to {name}.', key)
                    if wifi.can_scan(self.data):
                        self.wireless_task('scan', 'again')
                        return
            self.publish()
        self.network_busy = True
        if key == 'wireless':
            self.expect_wireless(bool(value))
        if not quiet:
            say(self, NETWORK_WAITING[key], key)
        self.pool.submit(task).add_done_callback(lambda result: GLib.idle_add(finish, result))

    def studio_action(self, channel, action, value):
        """Keep slow generation off both the GTK thread and the wallpaper queue."""
        prior = getattr(self, '_studio_cancel', None)
        if prior:
            prior.set()
        self._studio_cancel = None
        data = self.folio_state
        data.update(studioBusy='', studioResults=[], studioError='')
        if action in ('stop', 'dismiss'):
            if action == 'dismiss':
                self.return_folio()
                for path in getattr(self, '_studio_paths', []):
                    self.desktop.wall_pool.submit(lambda p=path: shutil.rmtree(p, ignore_errors=True))
                self._studio_paths = []
            if channel is self.channel:
                self.publish()
            return
        token = self._studio_cancel = threading.Event()
        assistant = getattr(self.desktop, 'assistant', None)
        previews = {face['wallpaper']: face['preview'] for pack in data.get('folios', ())
                    for face in (pack['light'], pack['dark']) if face.get('preview')}
        data.update(studioBusy='Reading picture colors…' if action == 'palettes' else
                    'Checking available models…' if action == 'models' else 'Designing light and dark…')
        self.publish()

        def current():
            return channel is self.channel and self._studio_cancel is token

        def progress(message):
            if current():
                data['studioBusy'] = message
                self.publish()

        def finish(result, folder):
            if current():
                self._studio_cancel = None
                if folder and result.get('studioResults'):
                    self._studio_paths = getattr(self, '_studio_paths', []) + [folder]
                    folder = None
                data.update(result, studioBusy='', studioRevision=data.get('studioRevision', 0) + 1)
                self.publish()
            if folder:
                self.desktop.wall_pool.submit(lambda: shutil.rmtree(folder, ignore_errors=True))

        def work():
            folder = None
            try:
                if action == 'palettes':
                    from folio import Store
                    result = dict(studioResults=Store(RUNTIME / 'folio-review').palettes(value))
                else:
                    import folio_imagine
                    folio_imagine.configure(assistant)
                    if action == 'models':
                        result = dict(studioModels=folio_imagine.models())
                    else:
                        import tempfile
                        folder = Path(tempfile.mkdtemp(prefix='folio-studio-', dir=RUNTIME))
                        designs = folio_imagine.imagine(value, folder, token,
                                                        lambda msg: GLib.idle_add(progress, msg))
                        for design in designs:
                            for mode in ('light', 'dark'):
                                face = design[mode]
                                face['preview'] = previews.get(face['wallpaper'], face['wallpaper'])
                        result = dict(studioResults=designs)
            except Exception as error:
                print('Folio Studio', action, type(error).__name__, flush=True)
                result = dict(studioError='Choose a readable picture for each appearance.' if action == 'palettes'
                              else 'Could not finish this design. Check the model or try another description.')
            GLib.idle_add(finish, result, folder)
        threading.Thread(target=work, name='folio-studio', daemon=True).start()

    def open_folio(self, path):
        self.show('appearance')
        self.folio_action(self.channel, 'preview', path)

    _folio_recent = None
    _folio_deadline = 0
    _folio_try_request = None
    _folio_before_try = None

    def return_folio(self):
        self._folio_try_request = None
        if self._folio_before_try is None:
            return False
        try:
            self.appearance.end_try(self._folio_before_try)
        finally:
            self._folio_before_try = None
        return True

    def can_undo_folio(self):
        # The regular Settings refresh retires the shortcut. Edit → Undo
        # remains available for the lifetime of the window.
        return bool(self.undo and self.undo[-1] is self._folio_recent
                    and time.monotonic() < self._folio_deadline
                    and self.appearance.folio_snapshot() == self._folio_recent[1]['folio'])

    def folio_action(self, channel, action, value):
        save_and_apply = action == 'save' and self._folio_before_try is not None
        if action == 'return' or (action == 'undo' and self._folio_try_request is not None):
            self.return_folio()
            self.folio_state['folioMessage'] = ''
            self.publish()
            return
        if action in ('apply', 'save', 'undo', 'reveal', 'install', 'delete'):
            self.return_folio()
        if action == 'try':
            self.return_folio()
            self._folio_try_request = object()
            value = self._folio_try_request, value
            self.folio_state['folioMessage'] = ''
            self.publish()
        if action == 'undo':
            if self.can_undo_folio():
                self.reverse_edit(False)
            return
        if action == 'reveal':
            if value in A.FOLIO_REVEALS:
                self.appearance._state['folioReveal'] = value
                if self.appearance.personal:
                    A.save_config(self.appearance.config_path, self.appearance.state)
                if value == 'off' and getattr(self.desktop, 'switcher', None):
                    self.desktop.switcher.send_command('folio-reveal off')
                self.publish()
            return
        # Serialize through the main-loop commit, too. A queued delete must
        # see the choice just applied, even if both arrive in one socket read.
        if not hasattr(self, '_folio_queue'):
            self._folio_queue = []
        queue = self._folio_queue
        if action == 'apply' and len(queue) > 1 and queue[-1][1] == 'apply':
            queue.pop()
        queue.append((channel, action, value, save_and_apply))
        if len(queue) == 1:
            self._folio_next()

    def _folio_next(self):
        queue = self._folio_queue
        channel, action, value, save_and_apply = queue[0]
        active = self.appearance.state.get('folio')
        scheme = self.appearance.effective_scheme()
        layers = self.desktop.layers
        prepare = layers.prepare_folio() if layers and action in ('apply', 'save', 'reverse', 'try') else None
        if action == 'reverse':
            source_stack, target_stack, entry = value
            previous = entry[0]['folio']
        origin = None
        if action == 'apply' and isinstance(value, dict):
            if all(type(value.get(k)) in (int, float) and 0 <= value[k] <= 65535 for k in ('x', 'y')):
                origin = (round(value['x']), round(value['y']))
            value = value.get('id')
        editing = value.get('id') if action == 'save' and isinstance(value, dict) else None
        if not isinstance(editing, str) or not re.fullmatch('[0-9a-f]{64}', editing):
            editing = None
        root = (Path(GLib.get_user_data_dir()) if PERSONAL else RUNTIME) / 'lumenstep/folios'
        reviewed = self.folio_state.get('folioDraft', {}).get('id')
        source = self.folio_state.get('folioImport')
        if action == 'try':
            request, value = value

        def work():
            from folio import Store
            import backgrounds
            store = Store(root)

            def illustrated(pack):
                pack['builtin'] = bool(pack.get('id') and len(pack['id']) != 64)
                for mode in ('light', 'dark'):
                    face = pack[mode]
                    name = face['wallpaper']
                    if name in backgrounds.BUILTINS:
                        path = backgrounds.BUNDLED / (name + '.jpg')
                        if not path.exists():
                            path = RUNTIME / 'folio-previews' / (name + '.png')
                            path.parent.mkdir(exist_ok=True)
                            if not path.exists():
                                backgrounds.render(name, 448, 280).write_to_png(str(path))
                        face['preview'] = str(path)
                    else:
                        face['preview'] = name
                return pack

            if action == 'list':
                return dict(folios=[illustrated(pack) for pack in store.list()]), None
            if action == 'try':
                from folio import _validate
                if not isinstance(value, dict):
                    raise ValueError()
                draft = dict(value)
                if isinstance(draft.get('name'), str) and not draft['name'].strip():
                    draft['name'] = 'Folio Studio'
                pack = _validate(draft, local=True)
                included = draft.get('id') or draft.get('source')
                if source and included == reviewed:
                    store = Store(RUNTIME / 'folio-review' / '.preview')
                pack['id'] = ''
                folder = None
                if included:
                    original = store.get(included)
                    folder = store.font_folder(original)
                    pack.update(id=original['id'], fonts=original.get('fonts', []))
                for mode in ('light', 'dark'):
                    if pack[mode]['wallpaper'] not in backgrounds.BUILTINS:
                        backgrounds.render(pack[mode]['wallpaper'], 168, 94)
                return dict(folioMessage='', fontFolder=folder,
                            prepared=prepare(pack[scheme]) if prepare else None), pack
            result = dict(folioMessage='', folioDraft={}, folioSelected='', folioImport='')

            def for_desktop(pack):
                if action == 'reverse' and 'wallpaper' in previous:
                    face = previous['wallpaper']
                    self.desktop.gallery.validate(face['wallpaper'])
                else:
                    face = pack[scheme]
                if prepare:
                    result['prepared'] = prepare(face)
                if not pack:
                    return result, None
                result['fontFolder'] = store.font_folder(pack)
                for mode in ('light', 'dark'):
                    self.desktop.gallery.validate(pack[mode]['wallpaper'])
                if action == 'restore' and any(pack[m]['mono'] not in BUNDLED_MONOSPACE.values()
                                               for m in ('light', 'dark')):
                    result['faces'] = monospace_faces()
                return result, pack

            if action == 'reverse':
                return for_desktop(store.get(previous['id']) if previous['id'] else None)
            if action in ('apply', 'restore'):
                return for_desktop(store.get(value))
            if action == 'delete':
                if value == active:
                    raise ValueError()
                store.delete(value)
                result.update(folioMessage='Folio moved to Trash.', folios=[illustrated(p) for p in store.list()])
            if action == 'share':
                store.export(value['id'], value['path'], fonts=value.get('fonts'),
                             license_path=value.get('license'), confirmed=value.get('confirmed', False))
                result.update(folioMessage='Folio exported.')
            if action == 'picture':
                paths = value if isinstance(value, list) else [value]
                if len(paths) not in (1, 2):
                    raise ValueError()
                result.update(folioDraft=illustrated(dict(name=Path(paths[0]).stem, **store.picture(*paths))))
            if action == 'preview':
                result.update(folioDraft=illustrated(Store(RUNTIME / 'folio-review').preview(value)), folioImport=value)
            if action in ('save', 'install'):
                if action == 'install':
                    if not reviewed or source != value:
                        raise ValueError()
                    pack = store.install(value, expected_id=reviewed)
                else:
                    pack = store.save(value, source=editing or value.get('source'))
                result.update(folioSelected=pack['id'], folioMessage='Folio installed.' if action == 'install'
                              else 'Folio saved.')
                result.update(folios=[illustrated(item) for item in store.list()])
                if save_and_apply or (editing and editing == active):
                    return for_desktop(pack)
            return result, None

        def advance():
            queue.pop(0)
            if queue:
                self._folio_next()

        def published(result):
            if channel is None or channel is self.channel:
                if 'folios' in result and action in ('delete', 'save'):
                    available = {None, *(p['id'] for p in result['folios'])}
                    for stack in (self.undo, self.redo):
                        stack[:] = [step for step in stack if all(
                            'folio' not in side or side['folio']['id'] in available for side in step)]
                self.folio_state.update(result)
                if action != 'try':
                    self.folio_state['folioRevision'] += 1
                self.publish()
            advance()

        def retired(job, result):
            if job.exception():
                result['folioMessage'] = 'Saved a copy. The previous Folio could not be moved to Trash.'
            else:
                result['folios'] = [p for p in result['folios'] if p['id'] != editing]
            published(result)

        def finish(job):
            if action == 'try':
                if channel is not self.channel or request is not self._folio_try_request:
                    advance()
                    return
                try:
                    result, pack = job.result()
                    prepared = result.pop('prepared')
                    if scheme != self.appearance.effective_scheme():
                        prepared = None
                    self._folio_before_try = self.appearance.before_try()
                    self.appearance.try_pack(pack, result.pop('fontFolder'), prepared)
                except Exception as error:
                    from folio import FontError
                    self.return_folio()
                    result = dict(folioMessage=str(error) if isinstance(error, FontError) else
                                  'Could not try this Folio. Check the pictures and colors. Text needs 4.5:1 contrast.')
                published(result)
                return
            try:
                result, pack = job.result()
                if action == 'apply' and len(queue) > 1 and queue[1][1] == 'apply':
                    advance()
                    return
                if action == 'reverse' and (channel is not self.channel or not source_stack
                                            or source_stack[-1] is not entry):
                    advance()
                    return
                if pack or action == 'reverse':
                    if action == 'restore':
                        if 'faces' in result:
                            self.monospace.update(result['faces'])
                        if not hasattr(self, 'fonts'):
                            self.fonts = A.discover_font_families(Gtk.Label())
                    folder = result.pop('fontFolder', None)
                    prepared = result.pop('prepared', None)
                    if scheme != self.appearance.effective_scheme():
                        prepared = None
                    if action in ('apply', 'reverse') or save_and_apply:
                        before = self.appearance.folio_snapshot()
                    if action == 'reverse':
                        if before != entry[1]['folio']:
                            raise ValueError()
                        self.appearance.undo_choice(previous, pack, folder, prepared)
                        source_stack.pop()
                        target_stack.append((entry[1], entry[0]))
                        self._folio_recent = None
                    else:
                        self.appearance.choose(pack, action == 'restore', folder, origin, prepared)
                        if (action == 'apply' or save_and_apply) and channel is self.channel:
                            after = self.appearance.folio_snapshot()
                            if after != before:
                                self._folio_recent = ({'folio': before}, {'folio': after})
                                self.undo.append(self._folio_recent)
                                del self.undo[:-100]
                                self.redo.clear()
                                self._folio_deadline = time.monotonic() + 12
                if editing and editing != result['folioSelected']:
                    # Do not retire an active edition if its successor could
                    # not be persisted. Leave both copies recoverable.
                    def retire():
                        from folio import Store
                        if editing == active and self.appearance.personal:
                            if A.load_config(self.appearance.config_path).get('folio') != result['folioSelected']:
                                raise OSError()
                        Store(root).delete(editing)
                    self.desktop.wall_pool.submit(retire).add_done_callback(
                        lambda task: GLib.idle_add(retired, task, result))
                    return
            except Exception as error:
                from folio import FontError
                print('Folio', action, type(error).__name__, flush=True)
                if action == 'reverse' and source_stack and source_stack[-1] is entry:
                    source_stack.pop()
                result = dict(folioDraft={}, folioSelected='', folioMessage=str(error) if isinstance(error, FontError) else {
                    'reverse': 'The previous desktop is unavailable or has changed. Choose another Folio.',
                    'delete': 'Apply another Folio first.' if value == active else 'Could not move this Folio to Trash.',
                    'share': 'Could not export this Folio. Choose another file.',
                    'save': 'Check the name, pictures and colors. Text needs 4.5:1 contrast.',
                    'picture': 'Choose a readable picture.',
                }.get(action, 'Could not read this Folio. Check the file and try again.'))
            published(result)

        self.desktop.wall_pool.submit(work).add_done_callback(lambda job: GLib.idle_add(finish, job))

    def gallery_previews(self, channel, value):
        # Send just this batch. The regular settings snapshot stays small and
        # the AppKit view keeps its current editor, scroll position and focus.
        def finish(task):
            if channel is self.channel:
                try:
                    payload = json.dumps(dict(previews=task.result())).encode() + b'\n'
                    channel.sendall(payload)
                except OSError:
                    self.closed(channel)
        job = self.desktop.wall_pool.submit(self.desktop.gallery.previews, *value)
        job.add_done_callback(lambda task: GLib.idle_add(finish, task))

    def gallery_action(self, channel, action, value):
        def finish(task):
            if task.exception():
                if channel is self.channel:
                    say(self, 'Could not read or save this background. Check the file and permissions.',
                        'gallery.' + action, error=True)
            else:
                result = task.result()
                if action == 'pick':
                    self.return_folio()
                if action == 'pick' and (self.desktop.background != result['current']
                                         or getattr(self.desktop, 'wall_crop', (.5, .5, 1)) != (.5, .5, 1)):
                    self.appearance.override('wallpaper')
                    self.desktop.background = result['current']
                    self.desktop.wall_crop = (.5, .5, 1)
                    self.desktop.layers.update_wallpaper(preference=self.appearance.state['folioReveal'])
                if channel is self.channel:
                    self.gallery = result
            if channel is self.channel:
                self.publish()
        job = self.desktop.wall_pool.submit(self.desktop.gallery.request, action, value)
        job.add_done_callback(lambda task: GLib.idle_add(finish, task))

    def user_action(self, action, value):
        if not (SEAT and PERSONAL and os.getenv('LUMEN_INSTALLED') == '1') or self.profile_busy:
            return

        def told(words, error=False):
            # What became of this request, for the row of the control that asked.
            self.profile.update(status=words, statusFor='user.' + action, statusError=error)

        self.profile_busy = True
        self.profile['busy'] = True
        told('Loading profile…' if action == 'read' else 'Saving…')
        self.publish()

        def finish(result):
            self.profile_busy = False
            self.profile.pop('busy', None)
            try:
                self.profile = result.result()
                if action != 'read':
                    told('Profile updated.')
            except ValueError as error:
                told(str(error), error=True)
            except (OSError, GLib.Error, KeyError) as error:
                print('Settings users: AccountsService refused or did not answer', action, type(error).__name__, flush=True)
                told("Your name and picture couldn't be read. Try again." if action == 'read' else
                     "That couldn't be saved. Try again.", error=True)
            if self.channel:
                self.publish()

        self.desktop.wall_pool.submit(user_profile.change, action, value).add_done_callback(
            lambda result: GLib.idle_add(finish, result))

    def values_for_edit(self, key, value):
        """Only reversible preferences enter history. Never copy credentials or device commands."""
        if key.startswith('demo.') and key[5:] in DEMO_CHOICES:
            return {key: key[5:] in self.desktop.capture.demo.selected}
        if key in RECENT_SETTINGS:
            return {key: recent_history.recent_preferences()[RECENT_SETTINGS[key]]}
        if key == 'crashReports.enabled':
            return {key: int(bool(crash_reports.is_enabled()))}
        if key == 'usagePulse.enabled':
            return {key: int(bool(usage_pulse.is_enabled()))}
        if key == 'terminalColors':
            return {key: A.TERMINAL_COLORS.index(self.appearance.state[key])}
        if key in ('mode', 'schedule', 'accent', 'tint', 'resetTheme'):
            state = self.appearance.state
            return {'mode': A.VALID_MODES.index(state['mode']),
                    'schedule': [state['light_time'], state['dark_time']],
                    'accent': state['accent'], 'tint': state['tinted']}
        if key in ('family', 'fontSize', 'terminalFont', 'terminalSize', 'resetFont'):
            state = self.appearance.state
            return {'family': self.fonts.index(state['font_family']), 'fontSize': state['font_size'],
                    'terminalFont': list(self.monospace).index(self.terminal['face']), 'terminalSize': self.terminal['size']}
        if key == 'idle' and SEAT and PERSONAL:
            return {key: idle_index()}
        if key in ADAPTIVE_SETTINGS and getattr(self, 'adaptive_brightness', None) is not None:
            return {key: int(self.power_manager.config[ADAPTIVE_LIGHTS[ADAPTIVE_SETTINGS[key]]])}
        if key == 'autoSaver' and PERSONAL and getattr(self, 'battery_saver', None) is not None:
            return {key: int(self.battery_saver.auto_saver)}
        if key in POWER_CHOICES and PERSONAL:
            if key not in POWER_RULES:
                return {key: self._power_value(key)}
            source, _ = value
            return {key: [source, self._power_value(key, source)]}
        if key == 'bluetooth.power' and self.bluetooth_service.state.get('present'):
            return {key: int(bool(self.bluetooth_service.snapshot().get('powered')))}
        if key == 'continuity.enabled' and getattr(self, 'continuity_service', None) is not None:
            return {key: int(bool(self.continuity_service.enabled))}
        if key in ('casting.defaultSource', 'casting.includeAudio', 'casting.muteLocal', 'casting.quality') and getattr(self, 'casting_service', None) is not None:
            sub = key.split('.', 1)[1]
            snap = self.casting_service.snapshot()
            return {key: snap.get(sub)}
        if key == 'clock.format':
            return {key: clock_format.VALID_CLOCK_FORMATS.index(clock_format.read_clock_format_pref())}
        if key == 'launcher.webSuggestions':
            return {key: int(bool(getattr(self.desktop.preferences, 'web_suggestions', False)))}
        if key == 'session.terminalWarning':
            return {key: int(bool(getattr(self.desktop.preferences, 'terminal_exit_warning', True)))}
        if key in ('size', 'position', 'dodge', 'tabletDock', 'startup'):
            prefs = self.desktop.preferences
            return {'size': list(SIZES.values()).index(prefs.size), 'dodge': int(prefs.dodge),
                    'tabletDock': dock_place.TABLET_MODES.index(getattr(prefs, 'tablet_dock', 'automatic')),
                    'position': dock_place.POSITIONS.index(dock_place.position(self.desktop)),
                    'startup': prefs.startups.index(prefs.startup)}
        if key.startswith('input.') and self.inputs:
            if key in ('input.touch.output', 'input.stylus.output') and type(value) is int:
                outs = [o.name for o in getattr(self.displays, 'live_outputs', ()) if getattr(o, 'enabled', False)]
                id_key = 'touch.outputIds' if key == 'input.touch.output' else 'stylus.outputIds'
                ids = self.inputs.snapshot(outputs=outs)[id_key]
                if 0 <= value < len(ids):
                    value = ids[value]
            snapshot = self.inputs.snapshot()
            if key in ('input.touch.output', 'input.stylus.output'):
                outs = [o.name for o in getattr(self.displays, 'live_outputs', ()) if getattr(o, 'enabled', False)]
                snap_outs = self.inputs.snapshot(outputs=outs)
                idx_key = 'touch.outputIndex' if key == 'input.touch.output' else 'stylus.outputIndex'
                return {key: snap_outs[idx_key]}
            result = {key: snapshot[key[6:]]}
            if key == 'input.layout':
                result['input.second'] = snapshot['second']
            return result
        if key in ('dictation.enabled', 'dictation.cleanSpeech', 'dictation.model'):
            dictation = getattr(self.desktop, 'dictation', None)
            if dictation is None:
                return None
            snap = dictation.snapshot()
            if key == 'dictation.enabled':
                return {key: int(bool(snap['enabled']))}
            if key == 'dictation.cleanSpeech':
                return {key: int(bool(snap['cleanSpeech']))}
            return {key: snap['modelIndex']}
        if key == 'assistant.defaultModel':
            return {key: local_models.snapshot()['defaultModel']}
        if key == 'localPerformance':
            return {key: local_models.performance()}
        if key in ('assistant.defaultProvider', 'assistant.defaultFolderMode', 'assistant.fullAccessDefault'):
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None:
                return None
            snap = assistant.snapshot()
            if key == 'assistant.defaultProvider':
                return {key: snap['defaultProvider']}
            if key == 'assistant.defaultFolderMode':
                return {key: snap['defaultFolderModeIndex']}
            return {key: int(bool(snap['fullAccessDefault']))}
        if key == 'assistant.mcpToggle':
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None or not isinstance(value, list) or len(value) != 2:
                raise ValueError()
            sid = str(value[0])
            hit = next((s for s in assistant.external_mcp_snapshot() if s['id'] == sid), None)
            if hit is None:
                raise ValueError()
            return {key: [sid, int(bool(hit['enabled']))]}
        if key in ('mcp.enabled', 'mcp.tierRead', 'mcp.tierDraft', 'mcp.tierWrite', 'mcp.allowExternalCLIs'):
            mcp = getattr(self.desktop, 'mcp', None)
            if mcp is None:
                return None
            snap = mcp.snapshot()
            if key == 'mcp.tierWrite':
                return {key: 0 if snap['tierWrite'] == 'ask' else 1}
            field_key = key.split('.', 1)[1]
            return {key: int(bool(snap[field_key]))}
        if key == 'actions.provider':
            history = getattr(self.desktop, 'clipboard', None)
            broker = getattr(history, 'actions', None) if history is not None else None
            if (broker is None or not isinstance(value, list) or len(value) != 2
                    or not isinstance(value[0], str) or type(value[1]) not in (int, bool) or value[1] not in (0, 1)):
                raise ValueError()
            pid = value[0]
            if pid not in broker.registry.declarations:
                raise ValueError()
            return {key: [pid, int(bool(broker.registry.is_enabled(pid)))]}
        if key == 'actions.providers':
            history = getattr(self.desktop, 'clipboard', None)
            broker = getattr(history, 'actions', None) if history is not None else None
            if broker is None or not isinstance(value, list) or not value or len(value) > 128:
                raise ValueError()
            before, seen = [], set()
            for item in value:
                if (not isinstance(item, list) or len(item) != 2 or not isinstance(item[0], str)
                        or item[0] in seen or item[0] not in broker.registry.declarations
                        or type(item[1]) not in (int, bool) or item[1] not in (0, 1)):
                    raise ValueError()
                seen.add(item[0])
                before.append([item[0], int(bool(broker.registry.is_enabled(item[0])))])
            return {key: before}
        if key == 'notifications':
            prefs = self.notification_preferences()
            if not prefs or not isinstance(value, list) or len(value) != 2:
                raise ValueError()
            app = value[0]
            modes = {a['id']: a['mode'] for a in prefs['apps']}
            modes['chime'] = prefs['chime']
            modes.update(('topic:' + k, v) for k, v in prefs.get('topics', {}).items())
            modes.update(('organize:' + a['id'], a['organize']) for a in prefs['apps'] if 'organize' in a)
            if not isinstance(app, str) or app not in modes:
                raise ValueError()
            return {key: [app, modes[app]]}
        if key in self.desktop.preferences.choices:
            idx = self.defaults.get(key, {}).get('index', -1)
            if isinstance(idx, int) and idx >= 0:
                return {key: idx}
        return None

    def apply_preference(self, key, value):
        a = self.appearance
        if key.startswith('demo.'):
            self.desktop.capture.demo.configure(key[5:], value)
        elif key == 'crashReports.enabled':
            if type(value) not in (int, bool) or value not in (0, 1):
                raise ValueError()
            if not crash_reports.set_enabled(bool(value)):
                raise OSError()
        elif key == 'usagePulse.enabled':
            if type(value) not in (int, bool) or value not in (0, 1):
                raise ValueError()
            if not usage_pulse.set_enabled(bool(value)):
                raise OSError()
        elif key in RECENT_SETTINGS:
            name = RECENT_SETTINGS[key]
            if name == 'enabled':
                if type(value) not in (int, bool) or value not in (0, 1):
                    raise ValueError()
                value = bool(value)
            if name == 'days' and (type(value) is not int or value not in recent_history.RECENT_RETAIN_DAYS):
                raise ValueError()
            if name == 'excluded' and not isinstance(value, list):
                raise ValueError()
            prefs = recent_history.recent_preferences()
            if prefs[name] != value and not recent_history.set_recent_preferences(dict(prefs, **{name: value})):
                raise OSError()
            if name == 'excluded' and getattr(self.desktop, 'ambient', None):
                self.desktop.ambient.exclusions_changed()
                self.desktop.ambient_changed()
        elif key.startswith('input.') and self.inputs:
            sub_key = key[6:]
            if sub_key in ('touch.output', 'stylus.output') and type(value) is int:
                outs = [o.name for o in getattr(self.displays, 'live_outputs', ()) if getattr(o, 'enabled', False)]
                id_key = 'touch.outputIds' if sub_key == 'touch.output' else 'stylus.outputIds'
                ids = self.inputs.snapshot(outputs=outs)[id_key]
                if not (0 <= value < len(ids)):
                    raise ValueError()
                value = ids[value]
            self.note = self.inputs.change(sub_key, value)
            self.note_error = self.note == input_devices.REFUSED
            if sub_key == 'shortcuts':
                self.publish_media()
                if getattr(self.desktop, 'workspaces', None):
                    self.desktop.workspaces.sync_appearance()
        elif key == 'dictation.enabled':
            dictation = getattr(self.desktop, 'dictation', None)
            if dictation is None or value not in (0, 1, False, True):
                raise ValueError()
            dictation.set_enabled(bool(value))
        elif key == 'dictation.cleanSpeech':
            dictation = getattr(self.desktop, 'dictation', None)
            if dictation is None or value not in (0, 1, False, True):
                raise ValueError()
            dictation.set_clean_speech(bool(value))
        elif key == 'dictation.model':
            dictation = getattr(self.desktop, 'dictation', None)
            if dictation is None:
                raise ValueError()
            dictation.set_model(value)
        elif key == 'localPerformance':
            if not PERSONAL or value not in local_policy.MODES:
                raise ValueError()
            local_models.action('performance', value, self._models_changed)
        elif key == 'assistant.defaultModel':
            if not PERSONAL or not isinstance(value, str):
                raise ValueError()
            local_models.action('default', value, self._models_changed)
        elif key == 'assistant.defaultProvider':
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None:
                raise ValueError()
            assistant.set_default_provider(value)
        elif key == 'assistant.defaultFolderMode':
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None:
                raise ValueError()
            assistant.set_default_folder_mode(value)
        elif key == 'assistant.fullAccessDefault':
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None or value not in (0, 1, False, True):
                raise ValueError()
            assistant.set_full_access_default(bool(value))
        elif key == 'assistant.mcpToggle':
            assistant = getattr(self.desktop, 'assistant', None)
            if assistant is None or not isinstance(value, list) or len(value) != 2:
                raise ValueError()
            if not assistant.set_external_mcp_enabled(str(value[0]), bool(value[1])):
                raise ValueError()
        elif key == 'mcp.enabled':
            mcp = getattr(self.desktop, 'mcp', None)
            if mcp is None or value not in (0, 1, False, True):
                raise ValueError()
            mcp.set_enabled(bool(value))
        elif key in ('mcp.tierRead', 'mcp.tierDraft'):
            mcp = getattr(self.desktop, 'mcp', None)
            if mcp is None or value not in (0, 1, False, True):
                raise ValueError()
            attr = 'tier_read' if key == 'mcp.tierRead' else 'tier_draft'
            mcp.set_tier(attr, bool(value))
        elif key == 'mcp.tierWrite':
            mcp = getattr(self.desktop, 'mcp', None)
            if mcp is None or value not in (0, 1, 'ask', 'off'):
                raise ValueError()
            mode = value if value in ('ask', 'off') else ('ask' if int(value) == 0 else 'off')
            mcp.set_tier('tier_write', mode)
        elif key == 'mcp.allowExternalCLIs':
            mcp = getattr(self.desktop, 'mcp', None)
            if mcp is None or value not in (0, 1, False, True):
                raise ValueError()
            mcp.set_allow_external_clis(bool(value))
        elif key == 'actions.provider':
            history = getattr(self.desktop, 'clipboard', None)
            broker = getattr(history, 'actions', None) if history is not None else None
            if broker is None or not isinstance(value, list) or len(value) != 2:
                raise ValueError()
            pid, flag = str(value[0]), bool(value[1])
            broker.set_provider_enabled(pid, flag, persist=PERSONAL)
        elif key == 'actions.providers':
            history = getattr(self.desktop, 'clipboard', None)
            broker = getattr(history, 'actions', None) if history is not None else None
            if broker is None or not isinstance(value, list) or not value:
                raise ValueError()
            broker.set_providers_enabled([(str(pid), bool(flag)) for pid, flag in value], persist=PERSONAL)
        elif key == 'notifications':
            self.set_notification(value)
        elif key == 'idle' and SEAT and PERSONAL:
            if type(value) is not int or not 0 <= value < len(DELAYS):
                raise ValueError()
            # Sign-In & Lock Screen edits the rule for the power source in use.
            input_devices.write(IDLE, f'{DELAYS[value]}\n'.encode())
            manager = getattr(self, 'power_manager', None)
            published = manager.policy_revision if manager else 0
            if manager:
                manager.set_rule(manager.source or 'ac', 'lock_delay', DELAYS[value])
            if not manager or manager.policy_revision == published:
                self.request(b'idle')
        elif key in ADAPTIVE_SETTINGS:
            if self.adaptive_brightness is None or type(value) not in (int, bool) or value not in (0, 1):
                raise ValueError()
            light = ADAPTIVE_SETTINGS[key]
            self.power_manager.set_adaptive_brightness(ADAPTIVE_LIGHTS[light], bool(value))
            self.adaptive_brightness.reset(light)
            self.refresh_once()
        elif key == 'autoSaver' and PERSONAL and getattr(self, 'battery_saver', None) is not None:
            if value not in (0, 1, False, True):
                raise ValueError()
            self.power_manager.set_auto_saver(bool(value), profiles=self.power_profiles_snapshot())
            self.power_changed()
        elif key in POWER_CHOICES and PERSONAL:
            self._apply_power_choice(key, value)
        elif key == 'bluetooth.power' and self.bluetooth_service.state.get('present'):
            if value not in (0, 1, False, True):
                raise ValueError()
            self.bluetooth_service.set_powered(bool(value))
        elif key == 'continuity.enabled' and getattr(self, 'continuity_service', None) is not None:
            if value not in (0, 1, False, True):
                raise ValueError()
            self.continuity_service.set_enabled(bool(value))
        elif key in ('casting.defaultSource', 'casting.includeAudio', 'casting.muteLocal', 'casting.quality') and getattr(self, 'casting_service', None) is not None:
            from casting import QUALITY_ORDER, SOURCE_MODES
            sub = key.split('.', 1)[1]
            if sub == 'defaultSource' and type(value) is int and 0 <= value < len(SOURCE_MODES):
                value = SOURCE_MODES[value]
            elif sub == 'quality' and type(value) is int and 0 <= value < len(QUALITY_ORDER):
                value = QUALITY_ORDER[value]
            if not self.casting_service.set_preference(sub, value):
                raise ValueError()
        elif key == 'terminalColors':
            if type(value) is not int or not 0 <= value < len(A.TERMINAL_COLORS):
                raise ValueError()
            a.terminal_colors(A.TERMINAL_COLORS[value])
        elif key == 'mode':
            a.set_mode(A.VALID_MODES[value])
        elif key == 'schedule':
            if not all(re.fullmatch(r'(?:[01]\d|2[0-3]):[0-5]\d', t) for t in value):
                raise ValueError()
            a.set_schedule(*value)
        elif key == 'accent':
            A.normalize_hex(value, fallback=None)
            a.override('accent')
            a.set_accent(A.normalize_hex(value, fallback=None))
        elif key == 'tint':
            a.override('tinted')
            a.set_tinted(bool(value))
        elif key == 'family':
            a.override('font_family')
            a.set_typography(font_family=self.fonts[value])
        elif key == 'fontSize':
            a.set_typography(font_size=value)
        elif key in ('resetFont', 'terminalFont', 'terminalSize'):
            updated = self.terminal.copy()
            if key == 'resetFont':
                updated = {'face': next(iter(self.monospace)), 'size': 13}
            elif key == 'terminalFont' and 0 <= value < len(self.monospace):
                updated['face'] = list(self.monospace)[value]
            elif key == 'terminalSize' and 9 <= value <= 28:
                updated['size'] = value
            else:
                raise ValueError()
            input_devices.write(TERMINAL, json.dumps(updated).encode())
            if key in ('resetFont', 'terminalFont'):
                a.override('mono')
            if key == 'resetFont':
                a.override('font_family')
                a.reset_typography()
            self.terminal = updated
            self.note = 'Restart Terminal to apply its new font.'
        elif key == 'resetTheme':
            a.switch_fonts(None, None)
            a.pack = a.variant = None
            a._state.pop('folio', None)
            a._state.pop('folioOverrides', None)
            a.reset()
        elif key == 'clock.format':
            self.set_clock_format(value)
        else:
            self.desktop.preferences.update(key, value)
            if is_default_setting_key(key):
                self.defaults = self.desktop.preferences.defaults()

    def _later(self, work, done):
        """Run work() off the main loop, then done(result, error) on it, and show what changed."""
        def finish(task):
            error = task.exception()
            done(None if error else task.result(), error)
            self.publish()
            return False
        self.writes.submit(work).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def _import_mcp(self, text, key):
        assistant = getattr(self.desktop, 'assistant', None)
        if assistant is None:
            return
        try:
            assistant.import_external_mcp_json(text)
        except ValueError as err:
            assistant._last_error = str(err)
            assistant._last_note = ''
            say(self, str(err), key, error=True)

    def set_clock_format(self, index):
        if type(index) is not int or not 0 <= index < len(clock_format.VALID_CLOCK_FORMATS):
            raise ValueError()
        mode = clock_format.write_clock_format_pref(clock_format.VALID_CLOCK_FORMATS[index], personal=PERSONAL)
        clock_format.sync_gsettings_clock_format(clock_format.effective_clock_format(mode))
        if getattr(self.desktop, 'layers', None) is not None:
            self.desktop.layers.panel.redraw()
        for name in ('clock_popover', 'widgets'):
            clock = getattr(self.desktop, name, None)
            if clock is not None:
                clock.on_clock_format_changed()

    def edit(self, key, value, before):
        self.apply_preference(key, value)
        after = self.values_for_edit(key, value)
        changed = [k for k in before if before[k] != after[k]]
        if changed:
            self.undo.append(({k: before[k] for k in changed}, {k: after[k] for k in changed}))
            del self.undo[:-100]
            self.redo.clear()

    def kept_display_mode(self, before, after):
        # A layout from another mode could silently change the signal during Undo.
        for stack in (self.undo, self.redo):
            stack[:] = [entry for entry in stack if 'display.layout' not in entry[0]]

    def remember_layout(self, before, after):
        self.undo.append(({'display.layout': before}, {'display.layout': after}))
        del self.undo[:-100]
        self.redo.clear()

    def reverse_edit(self, redo):
        if self._folio_try_request is not None:
            self.folio_action(self.channel, 'return', '')
            return
        source, target = (self.redo, self.undo) if redo else (self.undo, self.redo)
        if not source:
            return
        new, expected = source[-1]
        self.note_page = setting_page(next(iter(new)))
        if 'folio' in new:
            return self.folio_action(self.channel, 'reverse', (source, target, source[-1]))
        if 'display.layout' in new:
            displays = self.displays
            if displays._applying or displays._confirming:
                return
            if not displays._matches_preview(expected['display.layout'], displays.live_outputs):
                source.pop()
                displays.message = 'Displays changed. Review the current arrangement.'
                return

            def accepted(before, after):
                # Only move the entry once the compositor has verified the change.
                if source and source[-1][0] is new:
                    source.pop()
                    target.append((expected, new))

            displays._revision += 1
            displays.draft_outputs = [o.clone() for o in new['display.layout']]
            displays.apply_changes(immediate=accepted)
            return
        for key, value in expected.items():
            if self.values_for_edit(key, value)[key] != value:
                say(self, 'This preference changed elsewhere. Review its current value.', key)
                source.pop()
                return
        for key, value in new.items():
            self.apply_preference(key, value)
        source.pop()
        target.append((expected, new))

    def edit_recent_folder(self, key, value):
        folder = recent_history.recent_path(value)
        if not folder:
            raise ValueError()
        before = recent_history.recent_preferences()['excluded']
        if key == 'recent.add':
            if not os.path.isdir(folder):
                raise ValueError()
            if folder in before:
                self.note = 'This folder is already excluded.'
                return
            after = [*before, folder]
        else:
            after = [path for path in before if path != folder]
        self.edit('recent.excluded', after, {'recent.excluded': before})

    def _watch_packages(self, models):
        """While the software that runs models is missing, look for it whenever packages change."""
        if not models['allowed'] or models['available'] or not self.channel:
            if self.packages_watch is not None:
                self.packages_watch.cancel()
                self.packages_watch = None
        elif self.packages_watch is None:
            try:
                self.packages_watch = Gio.File.new_for_path(DPKG_STATUS).monitor_file(Gio.FileMonitorFlags.NONE, None)
            except GLib.Error:
                return
            self.packages_watch.connect('changed', self._packages_changed)

    def _packages_changed(self, *_):
        if local_models.local_runtime.status()['available']:
            self._models_changed()   # the page drops this watch with what it shows next

    def _models_changed(self):
        # Worker callbacks may arrive after Settings has closed. Live Activities
        # and open conversations still need the new inventory.
        local_models.update_activity(self.desktop)
        assistant = getattr(self.desktop, 'assistant', None)
        if assistant is not None:
            assistant.refresh_inference()
        self.publish()

    def _enrich_hf_results(self, rows):
        ram, threads = local_models._capacity()
        mem_bw = local_runtime.memory_speed()
        vram = local_runtime.graphics_memory()
        peer_spec = local_models.CATALOG.get(local_models._PEER)
        peer_tps = local_models._speed(local_models._PEER, main_memory=True) if peer_spec else 0
        peer_active = peer_spec.effective_active_size if peer_spec else 0
        for repo in rows:
            max_ctx = int(repo.get('contextLength') or 4096)
            ctx_mib = int(repo.get('contextMib') or 0)
            for q in repo.get('quants') or ():
                spec = local_models.Model(
                    name=repo['name'], source='', size=q['weightsSize'], digest='0' * 64,
                    context_mib=ctx_mib,
                    longest=max(local_runtime.CONTEXT, min(65536, max_ctx)),
                    tools=bool(repo.get('tools')),
                    active_size=int(q.get('activeSize') or q['weightsSize']),
                )
                os_headroom = (8 << 30) if ram >= (48 << 30) else (6 << 30)
                ctx_tokens = local_runtime.CONTEXT
                spare = local_runtime.SPARE_MIB
                for tier in (65536, 32768, 16384, 8192):
                    cand_spare = local_runtime.SPARE_MIB + ctx_mib * (tier - local_runtime.CONTEXT) // 1024
                    if ctx_mib and tier <= spec.longest and ram >= q['size'] + (cand_spare << 20) + os_headroom:
                        ctx_tokens, spare = tier, cand_spare
                        break
                fit = local_models.estimate_fit(
                    spec, ram=ram, threads=threads, spare_mib=spare,
                    mem_bw=mem_bw, vram=vram, peer_tps=peer_tps, peer_active_bytes=peer_active,
                )
                q['fits'] = bool(fit['fits_ram'])
                q['fitsVram'] = bool(fit['fits_vram'])
                q['predictedTps'] = round(fit['predicted_tps'], 1)
                q['contextTokens'] = ctx_tokens
                q['memoryGb'] = round(fit['need'] / 1e9, 1)
                if not fit['fits_ram']:
                    q['fitLabel'] = 'Too large'
                    q['fitDetail'] = f"Needs about {q['memoryGb']:.1f} GB of memory."
                elif fit['fits_vram']:
                    q['fitLabel'] = 'Fast · Fits VRAM'
                    q['fitDetail'] = f"Fits in graphics memory · Up to {ctx_tokens // 1024}K context · Allow about {q['memoryGb']:.1f} GB."
                elif fit['predicted_tps'] >= local_models._PREDICTED_FAST:
                    q['fitLabel'] = 'Fits'
                    q['fitDetail'] = f"~{fit['predicted_tps']:.0f} tokens/s · Up to {ctx_tokens // 1024}K context · Allow about {q['memoryGb']:.1f} GB."
                elif fit['predicted_tps'] > 0:
                    q['fitLabel'] = 'May be slow'
                    q['fitDetail'] = f"~{fit['predicted_tps']:.0f} tokens/s · Up to {ctx_tokens // 1024}K context · Allow about {q['memoryGb']:.1f} GB."
                else:
                    q['fitLabel'] = 'Compatible'
                    q['fitDetail'] = f"Up to {ctx_tokens // 1024}K context · Allow about {q['memoryGb']:.1f} GB."
        return rows

    def _hf_search(self, query: str):
        self._hf_seq += 1
        seq = self._hf_seq
        q = query.strip()
        self.hf_browser = dict(self.hf_browser, busy=True, query=q, error='', searched=True)
        self.publish()

        def worker():
            try:
                import local_hf
                ram, _ = local_models._capacity()
                vram = local_runtime.graphics_memory()
                rows = local_hf.search_models(q, ram=ram, vram=vram)
                rows = self._enrich_hf_results(rows)
                err = ''
            except (OSError, ValueError, RuntimeError) as exc:
                rows = []
                err = str(exc) or 'Could not reach Hugging Face. Check your internet connection and try again.'

            def apply():
                if seq != self._hf_seq:
                    return False
                self.hf_browser = dict(busy=False, query=q, error=err, searched=True, results=rows)
                self.publish()
                return False

            GLib.idle_add(apply)

        threading.Thread(target=worker, daemon=True).start()

    def _hf_install(self, repo_id: str, quant_id: str):
        def worker():
            try:
                local_models.install_hf(repo_id, quant_id, lambda: GLib.idle_add(self._models_changed))
            except (OSError, ValueError, RuntimeError) as exc:
                msg = str(exc) or 'Could not start this download.'
                GLib.idle_add(lambda m=msg: (say(self, m, 'hf.search', error=True), self._models_changed(), False)[2])

        threading.Thread(target=worker, daemon=True).start()

    def dispatch(self, channel, message):
        if channel is not self.channel:
            return
        if not isinstance(message, (list, tuple)) or len(message) != 2 or not isinstance(message[0], str):
            return
        key, value = message
        try:
            # Background refreshes must never clear the result of a user action.
            if key not in ('gallery.previews', 'accounts.refresh', 'assistant.usage.watch', 'backups.pageActive', 'firewall.pageActive'):
                say(self, '', key)
                self.time_zone_result = ''
                self.computer_name_result = ''
                self.formats_result = ''
                self.last = None
            if key.startswith('user.'):
                return self.user_action(key[5:], value)
            if key == 'about.refresh':
                return self.refresh_system_info()
            if key == 'about.serial':
                return self.reveal_serial()
            if key == 'about.report.send':
                return self.send_hardware_report(value)
            if key == 'about.problem.prepare':
                return self.prepare_problem_report(value)
            if key == 'about.problem.send':
                return self.send_problem_report(value)
            if key in ('folio.imagine', 'folio.palettes', 'folio.models', 'folio.stop', 'folio.dismiss'):
                return self.studio_action(channel, key[6:], value)
            if key.startswith('folio.') and key[6:] in ('list', 'apply', 'preview', 'install', 'save', 'share', 'picture', 'delete', 'reveal', 'undo', 'try', 'return'):
                return self.folio_action(channel, key[6:], value)
            if key == 'gallery.previews':
                return self.gallery_previews(channel, value)
            if key.startswith('gallery.'):
                return self.gallery_action(channel, key[8:], value)
            if key.startswith('place.'):
                return self.place_action(key[6:], value)
            if key == 'timeZone.set':
                return self.set_time_zone(value)
            if key == 'firewall.pageActive':
                return self.firewall_page(bool(value))
            if key == 'firewall':
                return self.firewall_action(value)
            if key == 'computerName.set':
                return self.set_computer_name(value)
            if key == 'formats.set':
                return self.set_formats(value)
            if setting_page(key) in (PAGES['appearance'], PAGES['typography']):
                self.return_folio()
            before = self.values_for_edit(key, value)
            if key in ('undo', 'redo'):
                self.reverse_edit(key == 'redo')
            elif before is not None:
                self.edit(key, value, before)
            elif key.startswith('ambient.'):
                self.desktop.ambient.change(key[8:], value)
                self.desktop.ambient_changed()
            elif key in ('recent.add', 'recent.remove'):
                self.edit_recent_folder(key, value)
            elif key == 'recent.clear':
                if not recent_history.clear_recent_history():
                    raise OSError()
                self.note = 'Recent file history cleared.'
            elif key == 'motion':
                motion.follow(bool(value))
                if value and getattr(self.desktop, 'switcher', None):
                    self.desktop.switcher.send_command('folio-reveal off')
                animate_gtk(not value)
            elif key == 'clipboard':
                self.desktop.clipboard.set_enabled(value)
            elif key == 'clipboard.images':
                self.desktop.clipboard.set_images(value)
            elif key == 'clipboard.panel':
                self.desktop.clipboard.set_panel(value)
            elif key == 'clipboard.persist':
                self.desktop.clipboard.set_persist(value)
            elif key == 'clipboard.lock':
                self.desktop.clipboard.set_clear_on_lock(value)
            elif key == 'clipboard.show':
                self.desktop.clipboard.show()
            elif key == 'dictation.prepare':
                dictation = getattr(self.desktop, 'dictation', None)
                if dictation is not None:
                    dictation.prepare_model()
            elif key == 'dictation.cancelPrepare':
                dictation = getattr(self.desktop, 'dictation', None)
                if dictation is not None:
                    dictation.cancel_prepare()
            elif key == 'dictation.toggle':
                dictation = getattr(self.desktop, 'dictation', None)
                if dictation is not None:
                    dictation.toggle()
            elif key.startswith('osk.'):
                osk = getattr(self.desktop, 'osk', None)
                if osk is not None:
                    msg = osk.set_preference(key, value)
                    if msg:
                        say(self, msg, key)
            elif key == 'autorotate.enabled':
                ar = getattr(self.desktop, 'autorotate', None)
                if ar is not None:
                    ar.set_enabled(bool(value))
            elif key == 'stylus.openNotes':
                if hasattr(self.desktop, 'open'):
                    self.desktop.open('Notes')
            elif key == 'stylus.captureRegion':
                cap = getattr(self.desktop, 'capture', None)
                if cap is not None and hasattr(cap, 'on_trigger'):
                    cap.on_trigger()
            elif key == 'assistant.model':
                if (PERSONAL and isinstance(value, list) and len(value) == 2
                        and all(isinstance(item, str) for item in value)
                        and local_models.snapshot()['allowed']):
                    command, item_id = value
                    if command == 'terms':
                        # The UI never supplies a URL or command line.
                        subprocess.Popen(['xdg-open', 'https://ai.google.dev/gemma/terms'],
                                         start_new_session=True)
                    elif command == 'runtime':
                        self.desktop.open('Store', args=['-Package', local_models.PACKAGE])
                    elif command == 'open':
                        if local_models.get_model(item_id) is not None and local_models._installed(item_id):
                            doors.soon(self.desktop, 'assistant',
                                       lambda assistant, mid=item_id: assistant.show(provider='local', model=mid))
                    else:
                        local_models.action(command, item_id, lambda: GLib.idle_add(self._models_changed))
            elif key == 'assistant.hfSearch' and isinstance(value, str):
                if PERSONAL and local_models.snapshot()['allowed']:
                    self._hf_search(value)
            elif key == 'assistant.hfInstall' and isinstance(value, list) and len(value) == 2:
                if (PERSONAL and all(isinstance(item, str) for item in value)
                        and local_models.snapshot()['allowed']):
                    self._hf_install(value[0], value[1])
            elif key == 'assistant.importModel' and isinstance(value, str):
                if PERSONAL and local_models.snapshot()['allowed']:
                    try:
                        local_models.import_gguf(value, lambda: GLib.idle_add(self._models_changed))
                    except (OSError, ValueError, RuntimeError) as exc:
                        say(self, str(exc), 'model.importGGUF', error=True)
                        self._models_changed()
            elif key == 'assistant.open':
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.show()
            elif key == 'assistant.refresh':
                opening, self.usage_opening = self.usage_opening, False
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None and not opening and not self.usage_shown:
                    assistant.refresh_providers()
            elif key == 'assistant.usage.watch':   # the tab came into view, or left it
                self.usage_shown = value is True
                doors.tell(self.desktop, 'assistant', 'show_usage', self.usage_shown)
            elif key == 'assistant.usage.check':   # it reads on threads of its own
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.usage.check()
            elif key == 'assistant.usage.early_reset' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.usage.early_reset(value)
            elif key == 'assistant.login' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.launch_provider_login(value)
            elif key == 'assistant.install' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.launch_provider_install(value)
            elif key == 'assistant.customFolder' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.set_default_folder_mode('custom', value)
            elif key == 'assistant.addCustom' and isinstance(value, list) and len(value) >= 2:
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.add_custom_agent(
                        str(value[0]),
                        str(value[1]),
                        str(value[2]) if len(value) > 2 else '',
                    )
            elif key == 'assistant.removeCustom' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.remove_custom_agent(value)
            elif key == 'assistant.mcpAdd' and isinstance(value, list) and len(value) >= 2:
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    try:
                        assistant.add_external_mcp_server(
                            str(value[0]),
                            str(value[1]),
                            str(value[2]) if len(value) > 2 else '',
                        )
                    except ValueError as err:
                        assistant._last_error = str(err)
                        assistant._last_note = ''
                        say(self, str(err), key, error=True)
            elif key == 'assistant.mcpRemove' and isinstance(value, str):
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    assistant.remove_external_mcp_server(value)
            elif key == 'assistant.mcpImportClipboard':
                assistant = getattr(self.desktop, 'assistant', None)
                if assistant is not None:
                    typed = value if isinstance(value, str) else ''
                    self._later(clipboard_text, lambda text, _error: self._import_mcp(text if text and text.strip() else typed, key))
            elif key == 'mcp.copyConfig':
                mcp = getattr(self.desktop, 'mcp', None)
                snippet = mcp.snapshot().get('configSnippet', '') if mcp is not None else ''
                if snippet:
                    self._later(lambda: copy_text(snippet), lambda _done, error: say(
                        self, 'Could not copy. Try again.' if error else 'Copied to the clipboard.', key, error=bool(error)))
            elif key.startswith('accounts.'):
                self.online.action(key[9:], value)
            elif key == 'brightness' and SEAT and PERSONAL:
                self.power_controls.change(self.power_controls.state.get('device'), value)
                return
            elif key == 'kbdBrightness' and SEAT and PERSONAL:
                self.power_controls.change_kbd_brightness(value)
                return
            elif key in ('stayAwake', 'stayAwakeDuration'):
                self._set_stay_awake(key, value)
            elif key == 'chargeLimit':
                self._set_charge_limit(value)
            elif key == 'hibernateAfter':
                self._set_hibernate_after(value)
            elif key == 'powerProfile' and SEAT and PERSONAL:
                profiles = self.power_profiles_snapshot().get('profiles') or ()
                if type(value) is not int or not 0 <= value < len(profiles):
                    raise ValueError()
                self.set_power_mode(profiles[value])
                return
            elif key == 'sink.test' and AUDIO:
                self.test_output()
                return
            elif key == 'source.test' and AUDIO:
                self.test_microphone()
                return
            elif key == 'source.autoLevel' and AUDIO:
                self.auto_level_microphone()
                return
            elif key.startswith(('sink.', 'source.')) and AUDIO:
                audio_request(self.data, key, value)
                kind, action = key.split('.', 1)
                if action == 'device':
                    self.set_media_device(kind, value)
                elif action == 'volume':
                    self.set_media_volume(kind, int(round(value)))
                else:
                    self.set_media_mute(kind, bool(value))
                return
            elif key == 'webcam.device':
                return self.select_webcam(value)
            elif key == 'editor' and NM and self.data.get('editor'):
                subprocess.Popen(['nm-connection-editor'])
            elif key in ('wireless', 'scan', 'saved', 'join', 'connect', 'forget') and NM:
                self.wireless_task(key, value)
            elif key == 'network.vpn' and isinstance(value, list) and len(value) == 2:
                self.network_controls.toggle_vpn(value[0], bool(value[1]))
                return
            elif key == 'bluetooth.pageActive':
                active = bool(value)
                self._bt_active_page = active
                if active:
                    self.bluetooth_service.refresh()
                    if self.bluetooth_service.state.get('powered'):
                        self.bluetooth_service.set_discoverable(True)
                else:
                    self.bluetooth_service.leave_settings_page()
                return
            elif key == 'bluetooth.scan':
                want = bool(value) if isinstance(value, (bool, int)) else not bool(self.bluetooth_service.state.get('discovering'))
                if want:
                    self.bluetooth_service.start_discovery()
                else:
                    self.bluetooth_service.stop_discovery()
                return
            elif key == 'bluetooth.connect' and isinstance(value, str):
                self.bluetooth_service.connect_device(value)
                return
            elif key == 'bluetooth.disconnect' and isinstance(value, str):
                self.bluetooth_service.disconnect_device(value)
                return
            elif key == 'bluetooth.pair' and isinstance(value, str):
                self.bluetooth_service.pair_device(value)
                return
            elif key == 'bluetooth.forget' and isinstance(value, str):
                self.bluetooth_service.forget_device(value)
                return
            elif key == 'bluetooth.pairing.reply' and isinstance(value, list) and len(value) >= 2:
                req_id = int(value[0])
                accepted = bool(value[1])
                secret = str(value[2]) if len(value) >= 3 and value[2] is not None else ''
                self.bluetooth_service.reply_pairing(req_id, accepted, secret=secret)
                return
            elif key.startswith('widgets.'):
                self.widgets_action(key[8:], value)
                return
            elif key.startswith('printers.'):
                self.printer_service.message(key[9:], value)
                return
            elif key.startswith('continuity.') and getattr(self, 'continuity_service', None) is not None:
                svc = self.continuity_service
                if key == 'continuity.scan':
                    svc.set_scanning(bool(value))
                elif key == 'continuity.pair' and isinstance(value, str):
                    svc.pair_nearby_device(value)
                elif key == 'continuity.pair.cancel' and isinstance(value, str):
                    svc.cancel_pairing(value)
                elif key == 'continuity.stopKDEConnect':
                    svc.stop_kde_connect()
                elif key == 'continuity.install':
                    self.desktop.open('Store', args=['-Package', 'kdeconnect'])
                elif key == 'continuity.pairing.reply' and isinstance(value, list) and len(value) >= 2:
                    svc.reply_pairing(int(value[0]), bool(value[1]))
                elif key == 'continuity.unpair' and isinstance(value, str):
                    svc.unpair_device(value)
                elif key == 'continuity.storage' and isinstance(value, list) and len(value) >= 2:
                    svc.set_storage_mounted(str(value[0]), bool(value[1]))
                elif key == 'continuity.hotspot' and isinstance(value, list) and len(value) >= 2:
                    svc.toggle_phone_hotspot(str(value[0]), bool(value[1]))
                elif key == 'continuity.drop.intake' and isinstance(value, list) and len(value) >= 2:
                    try:
                        svc.run_drop_intake_action(str(value[0]), str(value[1]))
                    except ValueError as err:
                        svc.error = str(err)
                        self.publish()
                return
            elif key.startswith('casting.') and getattr(self, 'casting_service', None) is not None:
                svc = self.casting_service
                if key == 'casting.pageActive':
                    svc.set_page_active(bool(value))
                elif key == 'casting.scan':
                    svc.scan(timeout=1.2)
                elif key == 'casting.addAddress' and isinstance(value, str):
                    svc.add_address(value)
                elif key == 'casting.forget' and isinstance(value, str):
                    svc.forget_target(value)
                elif key == 'casting.cast' and isinstance(value, str):
                    svc.start_screen_cast(value)
                elif key == 'casting.stop':
                    svc.stop()
                elif key == 'casting.pair' and isinstance(value, str):
                    svc.pair_target(value)
                elif key == 'casting.pairCancel':
                    svc.cancel_pairing()
                elif key == 'casting.pairing.reply' and isinstance(value, list) and len(value) >= 2:
                    pin = str(value[2]) if len(value) >= 3 and value[2] is not None else ''
                    svc.reply_pairing(int(value[0]), bool(value[1]), pin=pin)
                elif key == 'casting.playPause':
                    svc.media_control('toggle')
                elif key == 'casting.volume':
                    svc.media_control('volume', float(value))
                elif key == 'casting.mute':
                    svc.media_control('mute', 1.0 if value else 0.0)
                return
            elif key.startswith('backups.'):
                self._backups_action(key, value)
                return
            elif key == 'display.identify':
                self.desktop.identify(self.displays.live_outputs)
            elif key.startswith('display.'):
                self.displays.edit(key[8:], value, self.remember_layout, self.kept_display_mode)
            else:
                prefs = self.desktop.preferences
                prefs.update(key, value)
                if is_default_setting_key(key):
                    self.defaults = prefs.defaults()
        except (TypeError, ValueError, KeyError, IndexError, OSError, GLib.Error, D.DisplayError):
            self.note_error = True
            self.note = {
                'input.shortcuts': 'Could not apply these shortcuts. The previous shortcuts are still in use.',
                'input.appShortcuts': 'Could not save these app shortcuts. The previous shortcuts are still in use.',
                'notifications': 'Could not save notification preferences. Check the notification service and try again.',
                'recent.enabled': 'Could not change whether recent files are remembered. Try again.',
                'recent.days': 'Could not save the recent file retention period. Try again.',
                'recent.add': 'Could not exclude that folder. Choose an available folder and try again.',
                'recent.remove': 'Could not remove that folder from exclusions. Try again.',
                'recent.clear': 'Could not clear recent file history. Try again.',
                'crashReports.enabled': 'Could not change automatic crash reports. Try again.',
                'usagePulse.enabled': 'Could not change weekly usage summaries. Try again.',
                'accent': 'Use six hexadecimal digits, for example #1766D8.',
                'schedule': 'Use 24-hour times from 00:00 to 23:59.',
            }.get(key, 'Could not apply this setting. Check the value and availability.')
        self.publish()


def monospace_faces():
    """(PostScript name, family) of each installed font a terminal can use. fontconfig can take a while."""
    if not shutil.which('fc-list'):
        return []
    listed = subprocess.run(['fc-list', ':spacing=100:weight=80:slant=0', '-f', '%{postscriptname}\t%{family[0]}\n'],
                            capture_output=True, text=True, timeout=30).stdout
    rows = [line.partition('\t') for line in sorted(listed.splitlines())]
    return [(face, label) for face, _, label in rows if face and label]


def clipboard_text():
    """The text on the clipboard, or '' when there is none or its owner does not answer."""
    if not os.environ.get('WAYLAND_DISPLAY') or not shutil.which('wl-paste'):
        return ''
    try:
        found = subprocess.run(['wl-paste', '-n'], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=1.5)
    except (OSError, ValueError, subprocess.SubprocessError):
        return ''
    return found.stdout if found.returncode == 0 else ''


def copy_text(text):
    subprocess.run(['wl-copy', '--type', 'text/plain;charset=utf-8'], input=text.encode(),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2, check=True)


class ShellAppearance(A.AppearancePane):
    """Keep toolkit publishing and the automatic schedule independent of the window."""
    pack = variant = owner = None

    def before_try(self):
        desktop = self.owner.desktop
        return (self._state.copy(), self.pack, self.font_folder, self.owner.terminal,
                desktop.background, getattr(desktop, 'wall_crop', (.5, .5, 1)))

    def try_pack(self, pack, folder, prepared):
        self.switch_fonts(folder, pack)
        self.pack = pack
        self._state['folioOverrides'] = []
        self.apply(persist=False, selecting=True, prepared=prepared)

    def end_try(self, previous):
        state, pack, folder, terminal, wallpaper, crop = previous
        owner = self.owner
        desktop = owner.desktop
        self._state, self.pack, self.variant = state, pack, None
        self.switch_fonts(folder, pack)
        owner.terminal = terminal
        if not pack or 'wallpaper' in state['folioOverrides']:
            desktop.background = desktop.gallery.current = owner.gallery['current'] = wallpaper
            desktop.wall_crop = crop
            if desktop.layers:
                desktop.layers.update_wallpaper(animate=False)
        self.apply(persist=False, selecting=True, restore=True)

    def override(self, key):
        if self.pack and key not in self._state['folioOverrides']:
            self._state['folioOverrides'].append(key)
            if self.personal:
                A.save_config(self.config_path, self._state)

    font_folder = None

    def switch_fonts(self, folder, pack):
        if folder == self.font_folder:
            return
        from folio import activate_fonts
        activate_fonts(folder)
        self.font_folder = folder
        owner = self.owner
        owner.fonts = A.discover_font_families(Gtk.Label())
        for face in getattr(self, 'temporary_faces', ()):
            owner.monospace.pop(face, None)
        self.temporary_faces = set()
        if pack:
            mono = {pack[mode]['mono'] for mode in ('light', 'dark')}
            for entry in pack.get('fonts', []):
                if entry['family'] not in owner.fonts:
                    owner.fonts.append(entry['family'])
                if entry['family'] in mono and entry['face'] not in owner.monospace:
                    owner.monospace[entry['face']] = entry['family']
                    self.temporary_faces.add(entry['face'])
        if hasattr(owner, 'terminal') and owner.terminal['face'] not in owner.monospace:
            owner.terminal = dict(owner.terminal, face=next(iter(owner.monospace)))
            if owner._folio_before_try is None:
                input_devices.write(TERMINAL, json.dumps(owner.terminal).encode())

    def folio_snapshot(self):
        # Record choices, not the current scheduled variant, image buffers,
        # font files, or unrelated settings such as text size.
        state = self._state
        overrides = list(state.get('folioOverrides', []))
        snapshot = dict(id=state.get('folio'), overrides=overrides)
        for key in ('accent', 'tinted', 'font_family'):
            if not self.pack or key in overrides:
                snapshot[key] = state[key]
        if not self.pack or 'wallpaper' in overrides:
            desktop = self.owner.desktop
            x, y, zoom = getattr(desktop, 'wall_crop', (.5, .5, 1))
            snapshot['wallpaper'] = dict(wallpaper=desktop.background, x=x, y=y, zoom=zoom)
        if hasattr(self.owner, 'terminal') and (not self.pack or 'mono' in overrides):
            snapshot['mono'] = self.owner.terminal['face']
        return snapshot

    def undo_choice(self, previous, pack, folder, prepared):
        self.switch_fonts(folder, pack)
        self.pack, self.variant = pack, None
        if pack:
            self._state.update(folio=pack['id'], folioOverrides=previous['overrides'].copy())
        else:
            self._state.pop('folio', None)
            self._state.pop('folioOverrides', None)
        for key in ('accent', 'tinted', 'font_family'):
            if key in previous:
                self._state[key] = previous[key]
        owner = self.owner
        if ('mono' in previous and previous['mono'] in owner.monospace
                and previous['mono'] != owner.terminal['face']):
            updated = dict(owner.terminal, face=previous['mono'])
            input_devices.write(TERMINAL, json.dumps(updated).encode())
            owner.terminal = updated
        if 'wallpaper' in previous:
            face = previous['wallpaper']
            desktop = owner.desktop
            desktop.wall_crop = (face['x'], face['y'], face['zoom'])
            desktop.background = desktop.gallery.current = owner.gallery['current'] = face['wallpaper']
            if desktop.layers:
                desktop.layers.update_wallpaper(x=face['x'], y=face['y'], folio=True, prepared=prepared,
                                                preference=self._state['folioReveal'])
        self.apply(selecting=True, prepared=prepared)

    def choose(self, pack, restore, folder=None, origin=None, prepared=None):
        if restore and self._state.get('folio') != pack['id']:
            return
        self.switch_fonts(folder, pack)
        self.pack = pack
        if not restore:
            self._state.update(folio=pack['id'], folioOverrides=[])
        self.apply(persist=not restore, selecting=True, restore=restore, origin=origin, prepared=prepared)

    def _publish_roles(self, palette):
        if not self.owner:
            return
        path = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-folio'
        if not self.variant:
            path.unlink(missing_ok=True)
            return
        roles = dict(surface=self.variant['surface'], ink=self.variant['ink'],
                     warmth=self.variant.get('warmth', 0), treatment=self.variant.get('treatment', 'tinted'),
                     fontSet=self.pack['id'] if self.font_folder else '',
                     font=self._state['font_family'], heading=self.variant['heading'],
                     browser=A.browser_palette(palette))
        mode = self._state['terminalColors']
        if mode != 'classic':
            if mode in ('light', 'dark') and mode != palette['scheme']:
                face = self.pack[mode]
                overrides = self._state.get('folioOverrides', [])
                accent = self.effective_accent() if 'accent' in overrides else face['accent']
                tinted = self._state['tinted'] if 'tinted' in overrides else face['tinted']
                palette = A.compute_palette(mode, accent, tinted, face)
            roles['terminal'] = A.terminal_palette(palette)
        data = json.dumps(roles, ensure_ascii=False, separators=(',', ':')).encode()
        A._atomic_write_bytes(path, data, '.folio-')

    def terminal_colors(self, mode):
        # A Terminal-only change must not cause a GTK theme reload.
        self._state['terminalColors'] = mode
        if self.variant:
            palette = self.effective_palette()
            self._publish_roles(palette)
            A.write_runtime_appearance(palette['scheme'], palette['accent_hex'], palette['tinted'],
                                       runtime_dir=self._runtime_dir)
        if self.personal:
            A.save_config(self.config_path, self._state)

    def apply(self, *, persist=True, selecting=False, restore=False, origin=None, prepared=None):
        trying = self.owner is not None and self.owner._folio_before_try is not None
        if trying:
            persist = False
        prior = self._last_applied_scheme
        if self.pack:
            owner = self.owner
            desktop = owner.desktop
            variant = self.variant = self.pack[self.effective_scheme()]
            overrides = self._state.get('folioOverrides', [])
            family = variant['font']
            if hasattr(owner, 'fonts') and family not in owner.fonts:
                family = A.DEFAULT_FONT_FAMILY
            for key, value in dict(accent=A.normalize_hex(variant['accent']), tinted=variant['tinted'],
                                   font_family=family).items():
                if key not in overrides:
                    self._state[key] = value
            if 'wallpaper' not in overrides and (selecting or prior != self.effective_scheme()):
                desktop.wall_crop = (variant['x'], variant['y'], variant.get('zoom', 1))
                desktop.background = desktop.gallery.current = variant['wallpaper']
                owner.gallery['current'] = desktop.background
                if desktop.layers:
                    desktop.layers.update_wallpaper(x=variant['x'], y=variant['y'], automatic=not persist,
                                                    folio=True, origin=origin, prepared=prepared,
                                                    animate=not restore, preference=self._state['folioReveal'])
            if 'mono' not in overrides and hasattr(owner, 'terminal'):
                face = next((face for face, label in owner.monospace.items()
                             if variant['mono'] in (face, label)), None)
                if face and owner.terminal['face'] != face:
                    updated = dict(owner.terminal, face=face)
                    if not trying:
                        input_devices.write(TERMINAL, json.dumps(updated).encode())
                    owner.terminal = updated
        result = super().apply(persist=persist)
        switcher = getattr(self.owner.desktop, 'switcher', None) if self.owner else None
        if switcher:
            # Server decorations must follow palette edits within a scheme,
            # even when set_dark below has no configuration change to make.
            switcher.folio_frame(result if self.variant else None)
        if self.owner and self.owner.desktop.layers:
            # A material-only edit need not change the accent or scheme.
            # Refresh both plates while the compositor still holds the old frame.
            layers = self.owner.desktop.layers
            layers.launcher.signature = None
            layers.panel.redraw()
            layers.dock()
        if self._last_applied_scheme != prior:
            dark = self._last_applied_scheme == 'dark'
            try:
                if SEAT and not os.getenv('LUMEN_INSTALLED'):
                    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
                        channel.settimeout(.25)
                        channel.sendto(b'dark' if dark else b'light', str(RUNTIME/'seat-control'))
                else:
                    input_devices.set_dark(RUNTIME, dark)
            except OSError as error:
                print('Could not refresh title bars:', error, flush=True)
        return result

    def _build_appearance_ui(self): pass
    def _sync_appearance_widgets(self): pass
    def _refresh_live_previews(self, palette): pass
    def _update_schedule_note(self): pass


class Outputs(D.DisplaysPane):
    """Use the validated display transaction and watchdog without GTK controls."""
    background = False      # hardware requests run on the pane's worker, one after another
    _missed = False         # displays came or went while a change was on its way

    def _off_loop(self, work, done):
        if not self.background:
            return super()._off_loop(work, done)
        def finish(result, error):
            done(result, error)
            if self._missed and not (self._applying or self._checking):
                self._missed = False
                self.connection_changed()
            self.changed()
            return False
        def run():
            try:
                result, error = work(), None
            except Exception as exc:
                result, error = None, exc
            GLib.idle_add(finish, result, error)
        self._pool.submit(run)
        return True

    def _build_ui(self): self.message = ''
    def _connect_lifecycle_signals(self): pass
    def _sync_ui_from_draft(self): pass
    def _update_action_buttons(self): pass
    def _clear_banner(self): self.message = ''
    def _show_banner(self, text, **kwargs): self.message = text

    def reset(self):
        self._revision += 1
        # Retain live connector geometry for shell overlays when Settings closes.
        self.draft_outputs = [o.clone() for o in self.live_outputs]
        self.selected_name = next((o.name for o in self.live_outputs if o.enabled), None)
        self.message = ''

    def _apply_failed(self, message):
        # There is no pending form to correct. Put the real values back.
        self.draft_outputs = [o.clone() for o in self.live_outputs]
        return super()._apply_failed(message)

    def _set_unavailable_state(self):
        self.live_outputs, self.draft_outputs = [], []
        self.changed()

    def _apply_queried_outputs(self, outputs, revision, **kwargs):
        if self._confirming:
            return
        if self._last_topology is None and outputs:
            self._last_topology = D.topology_signature(outputs)
        if not self._matches_preview(outputs, self.live_outputs) or any(
                o.modes != previous.modes for o, previous in zip(outputs, self.live_outputs)):
            had_draft = self.has_unsaved_changes()
            self._revision += 1
            self.live_outputs = outputs
            self.draft_outputs = [o.clone() for o in outputs]
            if not self.get_draft_output(self.selected_name):
                self.selected_name = next((o.name for o in outputs if o.enabled), None)
            self.message = 'Displays changed. Review the current arrangement.' if had_draft else ''
        self.changed()

    _docked = False
    _open_layout = None

    def set_docked(self, docked):
        if self.personal and docked != self._docked:
            self._docked = docked
            if self._confirming and not self._checking:
                self._revert_changes(reason='The lid changed. Review the display arrangement.')
            self.connection_changed(hotplug=True)

    def _lid_layout(self, live):
        """Remember the open layout only in memory. Never darken the last display."""
        previous = self._open_layout
        changed = previous and D.hardware_signature(previous) != D.hardware_signature(live)
        external = any(o.enabled and not D.is_internal_connector(o.name) for o in live)
        if changed:
            # A monitor changed while closed. Rebuild the open layout with
            # the surviving panel, even if no profile has ever been saved.
            panels = {o.identity(): o for o in previous if o.enabled and D.is_internal_connector(o.name)}
            self._open_layout = None
            if any(o.identity() in panels for o in live):
                layout = [panels.get(o.identity(), o).clone() for o in live]
                D.repack_monitors(layout)
                self._open_layout = layout
        if not self._docked or not external:
            layout, self._open_layout = self._open_layout, None
            return layout
        if not changed and not any(o.enabled and D.is_internal_connector(o.name) for o in live):
            return None
        layout = self._open_layout or live
        if self._last_topology != D.topology_signature(live):
            saved = self.store.match_for_live(live)
            if saved and any(o.enabled and not D.is_internal_connector(o.name) for o in saved):
                layout = saved
        self._open_layout = [o.clone() for o in layout]
        desired = [o.clone() for o in layout]
        for output in desired:
            if D.is_internal_connector(output.name):
                output.enabled = False
        D.repack_monitors(desired)
        return desired

    def connection_changed(self, hotplug=False):
        if self._debounce_id:
            GLib.source_remove(self._debounce_id)
        delay = 100 if hotplug else 250
        self._debounce_id = GLib.timeout_add(delay, self.check_connection)

    def check_connection(self):
        self._debounce_id = 0
        if self._applying or self._checking:
            self._missed = True
        elif self._confirming or self.personal and self.backend.is_available():
            self._off_loop(self._query_or_none, self._connection_looked_at)
        else:
            self.refresh()
        return False

    def _connection_looked_at(self, live, _error):
        if self._applying or self._checking:
            self._missed = True
        elif self._confirming:
            if not self._matches_preview(self._applied_outputs, live or []):
                self._revert_changes(reason='Display connection changed. Review the new arrangement.')
                self.changed()
        elif not live:
            self.refresh()
        elif (layout := self._lid_layout(live)) is not None:
            self.restore(live=live, quiet=True, temporary=layout)
        elif (self._last_topology is None or D.topology_signature(live) == self._last_topology
              or not self.restore(live=live, quiet=True)):
            self._apply_queried_outputs(live, self._revision)

    def _begin_confirmation(self):
        self._confirming = True
        self._confirm_deadline = time.monotonic() + self.confirm_seconds
        self._confirm_remaining = self.confirm_seconds
        self._confirm_timer_id = GLib.timeout_add(250, self.tick)

    def tick(self):
        previous = self._confirm_remaining
        running = self._on_confirm_tick()
        if not running or previous != self._confirm_remaining:
            self.changed()
        return running

    @staticmethod
    def _mode_choices(item):
        active = item.active_mode()
        if not active:
            return [], [], -1, -1
        modes = list(item.modes)
        if active not in modes:
            modes.append(active)
        sizes = D.unique_resolutions(modes)
        index = next(i for i, (w, h, _) in enumerate(sizes) if (w, h) == (active.width, active.height))
        matching = {m.refresh_mhz: m for m in modes if (m.width, m.height) == (active.width, active.height)}
        rates = D.format_refresh_labels(list(matching.values()))
        rate = next(i for i, (m, _) in enumerate(rates) if m.refresh_mhz == active.refresh_mhz)
        return sizes, rates, index, rate

    def snapshot(self):
        outputs = self.draft_outputs
        item = self.get_draft_output(self.selected_name)
        data = dict(message=self.message, revision=self._revision, busy=self._applying or self._checking,
                    seconds=self._confirm_remaining if self._confirming and not self._checking else 0)
        if not item and outputs:
            item = next((o for o in outputs if o.enabled), outputs[0])
            self.selected_name = item.name
        if item:
            sizes, rates, mode, rate = self._mode_choices(item)
            options = D.scale_options_for_output(item)
            scale_nums = [opt.numerator for opt in options]
            w, h = item.logical_size()
            transforms = dict(D.UI_TRANSFORMS)
            if data['seconds']:
                old = next(o for o in self._rollback_outputs if o.name == item.name)
                if old.enabled != item.enabled:
                    change = 'On' if item.enabled else 'Off'
                elif old.transform != item.transform:
                    change = transforms.get(item.transform, D.transform_label(item.transform))
                else:
                    change = item.active_mode().label() if item.active_mode() else ''
                    if old.scale_num != item.scale_num:
                        change += ' · ' + options[scale_nums.index(item.scale_num)].label
                data['change'] = f'{item.settings_name()} · {change}'
            data.update(names=[o.settings_name() for o in outputs], selected=outputs.index(item),
                        connectors=[o.name for o in outputs], enabled=item.enabled,
                        scales=[opt.factor for opt in options], scale_nums=scale_nums,
                        scale_labels=[opt.label for opt in options], scale=scale_nums.index(item.scale_num),
                        workspace=f'Looks like {w} × {h}',
                        modes=[f'{x} × {y}' + (' (Recommended)' if preferred else '')
                               for x, y, preferred in sizes], mode=mode,
                        rates=[label for _, label in rates], rate=rate,
                        transforms=[transforms.get(t, D.transform_label(t)) for t in D.VALID_TRANSFORMS],
                        transform=D.VALID_TRANSFORMS.index(item.transform),
                        positions=[(o.name, o.x, o.y, *o.logical_size(), i)
                                   for i, o in enumerate(outputs) if o.enabled])
        return data

    def edit(self, key, value, remember=None, kept=None):
        if self._checking or self._applying:
            return
        if self._confirming:
            if key == 'keep':
                self.confirm_changes(finished=kept)
            elif key == 'revert':
                self._revert_changes()
            return
        # A menu or drag can outlive the screen or selection that its indices describe.
        if isinstance(value, dict):
            if value.get('revision') != self._revision:
                self.message = 'Displays changed. Review the current arrangement.'
                return
            value = value['value']
        outputs = [o.clone() for o in self.live_outputs]
        if key == 'select':
            self.selected_name = outputs[value].name
            self._revision += 1
            return
        name = value[0] if key == 'place' else self.selected_name
        item = next((o for o in outputs if o.name == name), None)
        if not item or (not item.enabled and key != 'enable'):
            return
        self.message = ''
        if key == 'enable':
            if bool(value) == item.enabled:
                return
            if not value and sum(o.enabled for o in outputs) <= 1:
                self.message = 'Keep at least one display enabled.'
                return
            item.enabled = bool(value)
            if value:
                item.current_mode = item.active_mode()
                D.move_monitor_direction(item.name, 'right', outputs)
        elif key in ('mode', 'rate'):
            sizes, rates, mode, rate = self._mode_choices(item)
            if key == 'mode':
                if mode == value:
                    return
                w, h, _ = sizes[value]
                current = item.active_mode()
                item.current_mode = min((m for m in item.modes if (m.width, m.height) == (w, h)),
                                        key=lambda m: (abs(m.refresh - current.refresh), not m.preferred, -m.refresh))
                item.scale_num = D.closest_valid_scale_num(item)
            else:
                if rate == value:
                    return
                item.current_mode = rates[value][0]
        elif key == 'scale':
            item.scale_num = D.scale_options_for_output(item)[value].numerator
        elif key == 'transform':
            item.transform = D.VALID_TRANSFORMS[value]
        elif key == 'place':
            _, x, y = value
            self.selected_name = name
            D.place_monitor_adjacent(name, D.validate_coord(x), D.validate_coord(y), outputs)
        elif key == 'move':
            D.move_monitor_direction(item.name, value, outputs)
        else:
            return
        D.repack_monitors(outputs, item.name if item.enabled else None)
        if D.outputs_equivalent(outputs, self.live_outputs):
            return
        self._revision += 1
        self.draft_outputs = outputs
        w, h = item.logical_size()
        safe_scale = key == 'scale' and min(w, h) >= D.MIN_LOGICAL_HEIGHT and max(w, h) >= D.MIN_LOGICAL_WIDTH
        if key in ('place', 'move') or safe_scale:
            self.apply_changes(immediate=remember or (lambda before, after: None))
        else:
            self.apply_changes()
