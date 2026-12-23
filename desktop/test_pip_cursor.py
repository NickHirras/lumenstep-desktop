# SPDX-License-Identifier: GPL-2.0-or-later
"""Automated Wayland tests for Shake-to-Locate Cursor & Magnetic 4-Corner PiP."""
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')

RUNTIME = Path(os.environ['XDG_RUNTIME_DIR'])
STATE_PATH = RUNTIME / 'lumen-pip-cursor-state.json'
APPEARANCE_PATH = RUNTIME / 'lumen-appearance'
REDUCED_PATH = RUNTIME / 'lumen-reduced-motion'
SHOTS = Path('/shots')
MARGIN = 16
PEEK = 28


def read_state():
    if not STATE_PATH.exists():
        return None
    try:
        return json.loads(STATE_PATH.read_text(encoding='utf-8'))
    except Exception:
        return None


def wait_for(pred, timeout=6.0, desc='condition'):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        last = read_state()
        if last is not None and pred(last):
            return last
        time.sleep(0.03)
    raise AssertionError(f'Timed out waiting for {desc}; last state={last}')


def gtk_fixture():
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk, Gdk, GLib
    windows = {}
    css_holder = [None]

    def apply_theme(scheme):
        dark = scheme == 'dark'
        settings = Gtk.Settings.get_default()
        if settings is not None:
            settings.set_property('gtk-application-prefer-dark-theme', dark)
        screen = Gdk.Screen.get_default()
        if screen is not None:
            if css_holder[0] is not None:
                Gtk.StyleContext.remove_provider_for_screen(screen, css_holder[0])
            provider = Gtk.CssProvider()
            css = (
                b'window { background-color: #1c212c; color: #c7d0e0; }'
                if dark else
                b'window { background-color: #f6f7f4; color: #6c7380; }'
            )
            provider.load_from_data(css)
            Gtk.StyleContext.add_provider_for_screen(
                screen, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
            css_holder[0] = provider

    def handle(*_):
        line = sys.stdin.readline().strip()
        if not line:
            Gtk.main_quit()
            return False
        parts = line.split(' ', 2)
        op = parts[0]
        if op == 'create':
            name, title = parts[1], parts[2]
            win = Gtk.Window(title=title)
            if title == 'Picture-in-Picture':
                win.set_default_size(384, 216)
                win.set_size_request(288, 162)
                lbl = Gtk.Label(label='PiP Test Surface')
                win.add(lbl)
            else:
                win.set_default_size(640, 480)
                lbl = Gtk.Label(label=title)
                win.add(lbl)
            windows[name] = win
            win.show_all()
        elif op == 'close':
            name = parts[1]
            win = windows.pop(name, None)
            if win:
                win.destroy()
        elif op == 'title':
            name, title = parts[1], parts[2]
            if name in windows:
                windows[name].set_title(title)
        elif op == 'theme':
            apply_theme(parts[1])
        print('done', flush=True)
        return True

    GLib.io_add_watch(sys.stdin, GLib.IO_IN, handle)
    Gtk.main()


def lock_client():
    """Minimal wlroots/Wayland client that acquires a locked pointer constraint."""
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(str(RUNTIME / os.environ['WAYLAND_DISPLAY']))
    buf = bytearray()

    def send(obj, opcode, payload=b''):
        sock.sendall(struct.pack('=II', obj, ((8 + len(payload)) << 16) | opcode) + payload)

    def recv_msg():
        nonlocal buf
        while len(buf) < 8:
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError
            buf.extend(chunk)
        obj, header = struct.unpack_from('=II', buf, 0)
        size = header >> 16
        while len(buf) < size:
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError
            buf.extend(chunk)
        data = bytes(buf[8:size])
        del buf[:size]
        return obj, header & 0xffff, data

    def pack_str(s):
        b = s.encode() + b'\0'
        pad = (4 - len(b) % 4) % 4
        return struct.pack('=I', len(b)) + b + b'\0' * pad

    globals_map = {}
    send(1, 1, struct.pack('=I', 2))  # get_registry
    send(1, 0, struct.pack('=I', 3))  # sync
    while True:
        obj, op, data = recv_msg()
        if obj == 3:
            break
        if obj == 2 and op == 0:
            name, slen = struct.unpack_from('=II', data, 0)
            iface = data[8:8 + slen - 1].decode()
            ver, = struct.unpack_from('=I', data, 8 + ((slen + 3) & ~3))
            globals_map[iface] = (name, ver)

    needed = ('wl_compositor', 'wl_shm', 'wl_seat', 'xdg_wm_base', 'zwp_pointer_constraints_v1')
    for iface in needed:
        if iface not in globals_map:
            print(f'missing:{iface}', flush=True)
            return

    def bind(iface, oid, max_ver):
        name, ver = globals_map[iface]
        send(2, 0, struct.pack('=I', name) + pack_str(iface) + struct.pack('=II', min(ver, max_ver), oid))

    # IDs: 4=comp, 5=shm, 6=seat, 7=wm_base, 8=constraints, 9=sync2,
    # 10=surface, 11=xdg_surf, 12=toplevel, 13=pointer, 14=pool, 15=buf, 16=locked
    bind('wl_compositor', 4, 4)
    bind('wl_shm', 5, 1)
    bind('wl_seat', 6, 5)
    bind('xdg_wm_base', 7, 2)
    bind('zwp_pointer_constraints_v1', 8, 1)
    send(1, 0, struct.pack('=I', 9))  # sync
    while True:
        obj, op, data = recv_msg()
        if obj == 1 and op == 0:
            err_obj, err_code, slen = struct.unpack_from('=III', data, 0)
            msg_str = data[12:12 + slen - 1].decode(errors='replace')
            print(f'wl_error:{err_obj}:{err_code}:{msg_str}', flush=True)
            return
        if obj == 9:
            break

    send(4, 0, struct.pack('=I', 10))  # create_surface
    send(7, 2, struct.pack('=II', 11, 10))  # get_xdg_surface
    send(11, 1, struct.pack('=I', 12))  # get_toplevel
    send(12, 2, pack_str('LockTest'))
    send(6, 0, struct.pack('=I', 13))  # get_pointer
    send(10, 6)  # commit

    w, h = 400, 300
    stride = w * 4
    shm_size = stride * h
    import tempfile
    fd = os.memfd_create('pip-lock-shm') if hasattr(os, 'memfd_create') else tempfile.TemporaryFile().fileno()
    os.ftruncate(fd, shm_size)
    # Create shm_pool with SCM_RIGHTS
    msg = struct.pack('=IIII', 5, (16 << 16) | 0, 14, shm_size)
    sock.sendmsg([msg], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, struct.pack('=i', fd))])
    send(14, 0, struct.pack('=Iiiiii', 15, 0, w, h, stride, 1))  # XRGB8888

    # Wait for xdg_surface configure
    while True:
        obj, op, data = recv_msg()
        if obj == 1 and op == 0:
            err_obj, err_code, slen = struct.unpack_from('=III', data, 0)
            msg_str = data[12:12 + slen - 1].decode(errors='replace')
            print(f'wl_error:{err_obj}:{err_code}:{msg_str}', flush=True)
            return
        if obj == 7 and op == 0:
            send(7, 3, data)
        elif obj == 11 and op == 0:
            serial, = struct.unpack_from('=I', data, 0)
            send(11, 4, struct.pack('=I', serial))  # ack_configure
            send(10, 1, struct.pack('=Iii', 15, 0, 0))  # attach
            send(10, 9, struct.pack('=iiii', 0, 0, w, h))  # damage_buffer
            send(10, 6)  # commit
            break

    # Request pointer lock (lifetime=persistent=2)
    send(8, 1, struct.pack('=IIIII', 16, 10, 13, 0, 2))
    send(10, 6)
    print('mapped', flush=True)
    sock.settimeout(4.0)
    locked = False
    deadline = time.monotonic() + 4.0
    while time.monotonic() < deadline and not locked:
        try:
            obj, op, data = recv_msg()
        except socket.timeout:
            break
        if obj == 1 and op == 0:
            err_obj, err_code, slen = struct.unpack_from('=III', data, 0)
            msg_str = data[12:12 + slen - 1].decode(errors='replace')
            print(f'wl_error:{err_obj}:{err_code}:{msg_str}', flush=True)
            return
        if obj == 7 and op == 0:
            send(7, 3, data)
        elif obj == 16 and op == 0:
            locked = True
    print('locked' if locked else 'unlocked', flush=True)
    # Keep alive until parent closes stdin
    sys.stdin.readline()
    send(16, 0)
    os.close(fd)
    sock.close()


def run_tests(mode):
    pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'],
                               text=True, stdin=subprocess.PIPE)
    fixture = subprocess.Popen([sys.executable, '-B', __file__, 'fixture'],
                               text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def send_ptr(msg, delay=0.0):
        pointer.stdin.write(msg + '\n')
        pointer.stdin.flush()
        if delay:
            time.sleep(delay)

    def point(x, y, delay=0.02):
        send_ptr(f'{int(x)} {int(y)}', delay)

    def key(*args, delay=0.18):
        subprocess.run(['wtype', *args], check=True)
        if delay:
            time.sleep(delay)

    def shake(cx=800, cy=500, amp=70, cycles=6, step_delay=0.018):
        point(cx, cy, 0.02)
        for _ in range(cycles):
            point(cx + amp, cy, step_delay)
            point(cx - amp, cy, step_delay)

    def fix(cmd):
        fixture.stdin.write(cmd + '\n')
        fixture.stdin.flush()
        assert fixture.stdout.readline().strip() == 'done'
        time.sleep(0.18)

    def shot(name):
        time.sleep(0.45)
        out = SHOTS / f'{name}.png'
        subprocess.run(['grim', str(out)], check=True)
        print(f'Saved screenshot {out}')

    def get_pip(state, match_fn):
        for v in state.get('pip_views', []):
            if match_fn(v):
                return v
        return None

    def set_appearance(scheme):
        import xml.etree.ElementTree as ET
        dark = scheme == 'dark'
        val = 'dark 3467cc 0\n' if dark else 'light 4263eb 0\n'
        APPEARANCE_PATH.write_text(val, encoding='utf-8')
        rc_path = Path('/tmp/config/rc.xml')
        if rc_path.is_file():
            tree = ET.parse(rc_path)
            name = tree.find('theme/name')
            target = 'LumenStep-Dark' if dark else 'LumenStep'
            if name is not None and name.text != target:
                name.text = target
                tree.write(rc_path, encoding='utf-8', xml_declaration=True)
                subprocess.run([os.environ['COMPOSITOR'], '--reconfigure'], check=True)
        fix(f'theme {scheme}')
        time.sleep(0.85)

    def find_work_area():
        return (0, 36, 1600, 1000 - 36 - 72)

    def find_window(match_fn):
        p = RUNTIME / 'lumen-windows'
        if not p.exists():
            return None
        try:
            for w in json.loads(p.read_text(encoding='utf-8')):
                if match_fn(w):
                    return w
        except Exception:
            return None
        return None

    def hold_alt_begin():
        proc = subprocess.Popen(['wtype', '-M', 'alt', '-s', '5000', '-m', 'alt'])
        time.sleep(0.08)
        return proc

    def hold_alt_end(proc):
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
        time.sleep(0.04)

    def drag_pip(v, pts, pre_pause=0.05, end_pause=0.0, grab_xy=None):
        # Grab slightly inside the PiP view using Alt+Left move bind.
        # labwc initiates MOUSE_ACTION_DRAG on the first motion after down, so
        # send a short nudge near the window before moving through pts.
        if grab_xy is None:
            gx, gy = v['x'] + v['width'] // 2, v['y'] + v['height'] // 2
        else:
            gx, gy = grab_xy
        gx = max(2, min(1598, gx))
        gy = max(2, min(998, gy))
        point(gx, gy, 0.05)
        alt_proc = hold_alt_begin()
        try:
            send_ptr('down', pre_pause)
            nudge_x = gx + 12 if gx + 12 < 1598 else gx - 12
            point(nudge_x, gy, 0.03)
            for (px, py, dt) in pts:
                point(px, py, dt)
            if end_pause:
                time.sleep(end_pause)
            send_ptr('up', 0.04)
        finally:
            hold_alt_end(alt_proc)

    try:
        # Ensure clean baseline
        if REDUCED_PATH.exists():
            REDUCED_PATH.unlink()
        point(800, 500, 0.1)

        # ---- 1. Shake-to-Locate Cursor ----
        print(f'[{mode}] Test 1: Shake-to-Locate cursor magnification & hotspot alignment')
        shake(800, 500, amp=80, cycles=5, step_delay=0.016)
        st = wait_for(lambda s: s['cursor']['active'] and s['cursor']['scale'] >= 2.2,
                      timeout=3.0, desc='cursor magnification')
        cur = st['cursor']
        assert 2.5 <= cur['target_scale'] <= 3.0, f"target_scale out of range: {cur}"
        # Wait briefly for spring to peak near 2.75x
        time.sleep(0.12)
        st_peak = read_state()
        cur_peak = st_peak['cursor']
        assert 2.4 <= cur_peak['peak_scale'] <= 3.05, f"peak_scale unexpected: {cur_peak}"
        # Verify exact proportional hotspot alignment
        if cur_peak['base_w'] > 0 and cur_peak['width'] > 0:
            rx = abs(cur_peak['hotspot_x'] / cur_peak['width']
                     - cur_peak['base_hotspot_x'] / cur_peak['base_w'])
            ry = abs(cur_peak['hotspot_y'] / cur_peak['height']
                     - cur_peak['base_hotspot_y'] / cur_peak['base_h'])
            tol_x = 1.0 / cur_peak['width'] + 0.01
            tol_y = 1.0 / cur_peak['height'] + 0.01
            assert rx <= tol_x and ry <= tol_y, f"Hotspot drift: rx={rx} ry={ry} cur={cur_peak}"
        # Wait for smooth decay back to 1.0x (~580 ms after shaking stops)
        st_done = wait_for(lambda s: (not s['cursor']['active']) and s['cursor']['scale'] == 1.0,
                           timeout=1.5, desc='cursor decay back to 1.0x')
        print(f"  PASS: peak={cur_peak['peak_scale']:.2f}x, size={cur_peak['width']}x{cur_peak['height']}, "
              f"hot=({cur_peak['hotspot_x']},{cur_peak['hotspot_y']}) from "
              f"base {cur_peak['base_w']}x{cur_peak['base_h']} ({cur_peak['base_hotspot_x']},{cur_peak['base_hotspot_y']}), "
              f"decayed to {st_done['cursor']['scale']:.2f}x")

        # ---- 2. Suppression checks ----
        print(f'[{mode}] Test 2: Shake suppression (button drag, interactive move, pointer lock, Reduce Motion)')
        # 2a. Button held down
        point(700, 500, 0.03)
        send_ptr('down', 0.04)
        shake(700, 500, amp=80, cycles=5, step_delay=0.016)
        st_btn = wait_for(lambda s: s['cursor']['suppressed'] == 'button',
                          timeout=2.0, desc='button suppression')
        assert not st_btn['cursor']['active'] and st_btn['cursor']['scale'] == 1.0, st_btn
        send_ptr('up', 0.08)

        # 2b. Interactive window move (drag SSD titlebar directly)
        fix('create bg Background App')
        bg = None
        for _ in range(40):
            bg = find_window(lambda w: w.get('title') == 'Background App')
            if bg:
                break
            time.sleep(0.08)
        assert bg is not None, 'Background App did not appear in lumen-windows'
        tx = bg['x'] + bg['width'] // 2
        ty = max(38, bg['y'] + 16)
        point(tx, ty, 0.05)
        send_ptr('down', 0.04)
        point(tx + 20, ty, 0.04)
        shake(tx, ty, amp=80, cycles=5, step_delay=0.016)
        st_int = wait_for(lambda s: s['cursor']['suppressed'] == 'interactive',
                          timeout=2.0, desc='interactive move suppression')
        assert not st_int['cursor']['active'] and st_int['cursor']['scale'] == 1.0, st_int
        send_ptr('up', 0.05)
        fix('close bg')

        # 2c. Pointer lock constraint
        point(800, 500, 0.08)
        locker = subprocess.Popen([sys.executable, '-B', __file__, 'lock'],
                                  text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        mapped_status = locker.stdout.readline().strip()
        assert mapped_status == 'mapped', f'pointer lock client failed to map: {mapped_status}'
        point(800, 500, 0.04)
        point(804, 502, 0.04)
        lock_status = locker.stdout.readline().strip()
        assert lock_status == 'locked', f'pointer lock client did not lock: {lock_status}'
        shake(800, 500, amp=80, cycles=5, step_delay=0.016)
        st_lock = wait_for(lambda s: s['cursor']['suppressed'] == 'constraint',
                           timeout=2.0, desc='pointer lock suppression')
        assert not st_lock['cursor']['active'] and st_lock['cursor']['scale'] == 1.0, st_lock
        print('  PASS: suppressed under pointer lock')
        if locker.poll() is None:
            try:
                locker.stdin.write('done\n')
                locker.stdin.flush()
            except BrokenPipeError:
                pass
        locker.wait(timeout=4)

        # 2d. Reduce Motion suppression
        REDUCED_PATH.write_text('1\n', encoding='utf-8')
        time.sleep(0.08)
        shake(800, 500, amp=80, cycles=5, step_delay=0.016)
        st_rm = wait_for(lambda s: s['reduced_motion'] and s['cursor']['suppressed'] == 'reduced-motion',
                         timeout=2.0, desc='reduced-motion suppression')
        assert not st_rm['cursor']['active'] and st_rm['cursor']['scale'] == 1.0, st_rm
        REDUCED_PATH.unlink()
        time.sleep(0.08)
        print('  PASS: suppressed under button drag, interactive move, pointer lock, and Reduce Motion')

        # ---- 3. PiP Placement, 4-Corner Snap, Velocity Fling, Tuck & Keyboard ----
        print(f'[{mode}] Test 3: PiP initial bottom-right 16-unit margin, always-on-top, 12px radius')
        fix('create bg Background App')
        fix('create pip Picture-in-Picture')
        ax, ay, aw, ah = find_work_area()
        st_pip = wait_for(lambda s: get_pip(s, lambda v: v['title'] == 'Picture-in-Picture') is not None,
                          timeout=4.0, desc='PiP window mapped')
        v = get_pip(st_pip, lambda x: x['title'] == 'Picture-in-Picture')
        assert v['always_on_top'] is True, v
        assert v['radius'] == 12, v
        assert v['corner'] == 'bottom-right', v
        # Border SSD is 1px on each side
        assert abs((v['x'] + v['width'] + 1) - (ax + aw - MARGIN)) <= 2, (v, (ax, ay, aw, ah))
        assert abs((v['y'] + v['height'] + 1) - (ay + ah - MARGIN)) <= 2, (v, (ax, ay, aw, ah))
        print(f"  PASS: placed at ({v['x']},{v['y']}) {v['width']}x{v['height']} corner={v['corner']} "
              f"aot={v['always_on_top']} radius={v['radius']}")

        # Slow short drag stays in bottom-right corner
        print(f'[{mode}] Test 4: Slow drag vs velocity-projected fling (pos + 0.14 * v)')
        drag_pip(v, [(v['x'] + v['width'] // 2 - 40, v['y'] + v['height'] // 2 - 40, 0.06),
                     (v['x'] + v['width'] // 2 - 90, v['y'] + v['height'] // 2 - 60, 0.06)],
                 end_pause=0.12)
        st_slow = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                           and not p['animating'] and p['corner'] == 'bottom-right',
                           timeout=3.0, desc='slow drag stays bottom-right')
        v = get_pip(st_slow, lambda x: x['title'] == 'Picture-in-Picture')

        # Velocity fling from right-of-center briskly leftward (projects into bottom-left!)
        cx_start = 1150
        cy_start = v['y'] + v['height'] // 2
        drag_pip(v, [
            (cx_start, cy_start, 0.05),
            (cx_start - 10, cy_start, 0.08),   # settle briefly before fling
            (cx_start - 85, cy_start, 0.015),
            (cx_start - 165, cy_start, 0.015),
            (cx_start - 235, cy_start, 0.010), # still right of midpoint (~800), huge negative vx!
        ])
        st_fling = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                            and not p['animating'] and p['corner'] == 'bottom-left',
                            timeout=3.0, desc='velocity fling snaps to bottom-left')
        v = get_pip(st_fling, lambda x: x['title'] == 'Picture-in-Picture')
        assert abs(v['x'] - (ax + MARGIN + 1)) <= 2, v
        print(f"  PASS: velocity fling projected across midpoint to {v['corner']} ({v['x']},{v['y']})")

        # Reduce Motion 0 ms instant snap check
        REDUCED_PATH.write_text('1\n', encoding='utf-8')
        time.sleep(0.05)
        drag_pip(v, [(ax + 240, ay + 140, 0.03), (ax + 220, ay + 130, 0.03)], end_pause=0.08)
        st_rm_pip = read_state()
        v_rm = get_pip(st_rm_pip, lambda x: x['title'] == 'Picture-in-Picture')
        assert v_rm['corner'] == 'top-left' and not v_rm['animating'], v_rm
        assert v_rm['x'] == v_rm['target_x'] and v_rm['y'] == v_rm['target_y'], v_rm
        REDUCED_PATH.unlink()
        time.sleep(0.05)
        print('  PASS: Reduce Motion settled PiP snap in 0 ms')

        # ---- 5. Keyboard Corner Cycle & Edge Tuck ----
        print(f'[{mode}] Test 5: Keyboard corner cycle (Super+Shift+P) and tuck (Super+Shift+T)')
        key('-M', 'logo', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'logo')
        st_c1 = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and not p['animating'] and p['corner'] == 'top-right',
                         timeout=3.0, desc='cycle to top-right')
        key('-M', 'logo', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'logo')
        st_c2 = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and not p['animating'] and p['corner'] == 'bottom-right',
                         timeout=3.0, desc='cycle to bottom-right')
        # Super+Shift+T tucks right leaving 28-unit peek handle
        key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo')
        st_tuck = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                           and not p['animating'] and p['tucked'] and p['peek_w'] == PEEK,
                           timeout=3.0, desc='keyboard tuck right')
        vt = get_pip(st_tuck, lambda x: x['title'] == 'Picture-in-Picture')
        assert vt['tuck_edge'] == 'right' and vt['peek_x'] == ax + aw - PEEK, vt
        # Click peek strip to untuck!
        point(vt['peek_x'] + vt['peek_w'] // 2, vt['peek_y'] + vt['peek_h'] // 2, 0.05)
        send_ptr('down', 0.04)
        send_ptr('up', 0.04)
        st_untuck = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                             and not p['animating'] and not p['tucked'] and p['corner'] == 'bottom-right',
                             timeout=3.0, desc='click peek handle to untuck')
        v = get_pip(st_untuck, lambda x: x['title'] == 'Picture-in-Picture')
        print(f"  PASS: tucked right (peek={vt['peek_x']},{vt['peek_y']} {vt['peek_w']}x{vt['peek_h']}) and clicked to untuck")

        # Alt+Space client-menu actions: Move to Next Corner & Tuck to Edge
        point(v['x'] + v['width'] // 2, v['y'] + v['height'] // 2, 0.04)
        send_ptr('down', 0.03)
        send_ptr('up', 0.06)
        key('-M', 'alt', '-k', 'space', '-m', 'alt', delay=0.2)
        key('-k', 'Down', delay=0.1)
        key('-k', 'Return', delay=0.3)
        st_m1 = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and not p['animating'] and p['corner'] == 'bottom-left',
                         timeout=3.0, desc='Alt+Space Move to Next Corner -> bottom-left')
        v = get_pip(st_m1, lambda x: x['title'] == 'Picture-in-Picture')
        key('-M', 'alt', '-k', 'space', '-m', 'alt', delay=0.2)
        key('-k', 'Down', delay=0.1)
        key('-k', 'Down', delay=0.1)
        key('-k', 'Return', delay=0.3)
        st_m2 = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and not p['animating'] and p['tucked'] and p['tuck_edge'] == 'left'
                         and p['peek_w'] == PEEK,
                         timeout=3.0, desc='Alt+Space Tuck to Edge -> left')
        key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo')
        st_m3 = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and not p['animating'] and not p['tucked'] and p['corner'] == 'bottom-left',
                         timeout=3.0, desc='untuck after Alt+Space tuck')
        v = get_pip(st_m3, lambda x: x['title'] == 'Picture-in-Picture')
        print('  PASS: Alt+Space client-menu Move to Next Corner and Tuck to Edge')

        # Left over-drag tuck
        drag_pip(v, [(180, v['y'] + v['height'] // 2, 0.04),
                     (10, v['y'] + v['height'] // 2, 0.04)],
                 end_pause=0.08,
                 grab_xy=(v['x'] + v['width'] - 40, v['y'] + v['height'] // 2))
        st_ltuck = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                            and not p['animating'] and p['tucked'] and p['tuck_edge'] == 'left',
                            timeout=3.0, desc='left over-drag tuck')
        vlt = get_pip(st_ltuck, lambda x: x['title'] == 'Picture-in-Picture')
        assert vlt['peek_w'] == PEEK and vlt['peek_x'] == ax, vlt
        # Click peek handle to untuck back to bottom-left
        point(vlt['peek_x'] + vlt['peek_w'] // 2, vlt['peek_y'] + vlt['peek_h'] // 2, 0.05)
        send_ptr('down', 0.04)
        send_ptr('up', 0.04)
        wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                 and not p['animating'] and not p['tucked'],
                 timeout=3.0, desc='untuck from left edge')
        print('  PASS: left edge over-drag tuck and click-to-untuck')

        # ---- 6. Output Resize Recomputation ----
        print(f'[{mode}] Test 6: Output resize recomputes PiP corner margins cleanly')
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1280x800'], check=True)
        st_rs = wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                         and p['y'] + p['height'] <= 800 - 72,
                         timeout=3.0, desc='PiP clamped on 1280x800')
        vr = get_pip(st_rs, lambda x: x['title'] == 'Picture-in-Picture')
        assert vr['x'] >= MARGIN and vr['y'] >= 36 + MARGIN, vr
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1600x1000'], check=True)
        wait_for(lambda s: (p := get_pip(s, lambda x: x['title'] == 'Picture-in-Picture'))
                 and p['y'] + p['height'] >= 800,
                 timeout=3.0, desc='PiP restored on 1600x1000')
        print('  PASS: output resize recomputation')
        fix('close pip')
        fix('close bg')

        # ---- 7. Real LumenWatch PiP & Screenshots (native mode) ----
        if mode == 'native':
            print(f'[{mode}] Test 7: Real LumenWatch PiP live playback & Light/Dark screenshots')
            set_appearance('light')
            fix('create bg LumenDemo Workspace')
            watch = subprocess.Popen(['bash', '/work/tv/start'],
                                     env={**os.environ, 'LUMEN_NO_FORWARD': '1'},
                                     stdout=open('/out/watch.log', 'w'),
                                     stderr=subprocess.STDOUT)
            for _ in range(80):
                res = subprocess.run(['wlrctl', 'toplevel', 'list', 'state:active'],
                                     capture_output=True, text=True)
                if 'LumenWatch:' in res.stdout:
                    break
                time.sleep(0.15)
            time.sleep(0.6)
            # Start live playback
            key('-k', 'Return', delay=1.2)
            # Enter PiP via Ctrl+Shift+P
            key('-M', 'ctrl', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'ctrl', delay=0.8)
            st_w = wait_for(lambda s: get_pip(s, lambda x: x['app_id'] == 'LumenWatch') is not None,
                            timeout=6.0, desc='LumenWatch PiP window')
            wv = get_pip(st_w, lambda x: x['app_id'] == 'LumenWatch')
            assert wv['width'] == 384 and wv['height'] == 216, wv
            assert wv['always_on_top'] is True and wv['radius'] == 12, wv
            assert wv['corner'] == 'bottom-right', wv
            point(1598, 998, 0.2)
            shot('watch-pip-corner-light')

            set_appearance('dark')
            shot('watch-pip-corner-dark')

            # Tuck for Light/Dark peek handle screenshots
            key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo', delay=0.6)
            wait_for(lambda s: (p := get_pip(s, lambda x: x['app_id'] == 'LumenWatch'))
                     and not p['animating'] and p['tucked'],
                     timeout=3.0, desc='Watch PiP tucked')
            shot('watch-pip-tucked-dark')
            set_appearance('light')
            shot('watch-pip-tucked-light')
            key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo', delay=0.6)
            wait_for(lambda s: (p := get_pip(s, lambda x: x['app_id'] == 'LumenWatch'))
                     and not p['animating'] and not p['tucked'],
                     timeout=3.0, desc='Watch PiP untucked')

            # Return to full window seamlessly
            key('-M', 'ctrl', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'ctrl', delay=0.6)
            wait_for(lambda s: get_pip(s, lambda x: x['app_id'] == 'LumenWatch') is None,
                     timeout=4.0, desc='Watch PiP returned to full window')
            res = subprocess.run(['wlrctl', 'toplevel', 'list', 'state:active'],
                                 capture_output=True, text=True)
            assert 'LumenWatch:' in res.stdout and 'Picture in Picture' not in res.stdout, res.stdout

            # Re-enter PiP and close via Ctrl+W -> Purposeful Lifetime exit
            key('-M', 'ctrl', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'ctrl', delay=0.6)
            wait_for(lambda s: get_pip(s, lambda x: x['app_id'] == 'LumenWatch') is not None,
                     timeout=4.0, desc='Watch PiP re-entered')
            key('-M', 'ctrl', '-k', 'w', '-m', 'ctrl', delay=0.8)
            watch.wait(timeout=6)
            print('  PASS: Watch PiP live playback, Return to Full Window, and Purposeful Lifetime close')

            # ---- 8. Real LumenNowPlaying PiP & Light/Dark Screenshots ----
            print(f'[{mode}] Test 8: Real LumenNowPlaying PiP & Light/Dark screenshots')
            s_parent, s_child = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            np_proc = subprocess.Popen(
                ['/opt/LumenNowPlaying.app/LumenNowPlaying',
                 '-GSBackend', 'libgnustep-wayland',
                 '-GSTheme', '/work/build/Lumen.theme',
                 '-GSSuppressAppIcon', 'YES',
                 '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle'],
                stdin=s_child.fileno(),
                close_fds=True,
                stdout=open('/out/now-playing.log', 'w'),
                stderr=subprocess.STDOUT,
            )
            s_child.close()
            sample = json.dumps({
                'players': [{'owner': 'sample', 'name': 'Listen'}],
                'automatic': True,
                'owner': 'sample',
                'name': 'Listen',
                'title': 'Midnight City',
                'artist': 'M83',
                'status': 'Playing',
                'track': 't1',
                'duration': 243.0,
                'position': 84.0,
                'previous': True,
                'next': True,
                'toggle': True,
                'art': '',
                'message': '',
                'allowLocked': False,
            }).encode()
            s_parent.sendall(sample)
            st_np = wait_for(lambda s: get_pip(s, lambda x: x['app_id'] == 'LumenNowPlaying') is not None,
                             timeout=6.0, desc='LumenNowPlaying PiP')
            nv = get_pip(st_np, lambda x: x['app_id'] == 'LumenNowPlaying')
            assert nv['always_on_top'] is True and nv['radius'] == 12 and nv['corner'] == 'bottom-right', nv
            point(1598, 998, 0.2)
            set_appearance('light')
            shot('now-playing-pip-light')
            set_appearance('dark')
            shot('now-playing-pip-dark')
            set_appearance('light')
            # Verify keyboard corner cycle & tuck/untuck on LumenNowPlaying
            key('-M', 'logo', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'logo')
            wait_for(lambda s: (p := get_pip(s, lambda x: x['app_id'] == 'LumenNowPlaying'))
                     and not p['animating'] and p['corner'] == 'bottom-left',
                     timeout=3.0, desc='LumenNowPlaying cycle to bottom-left')
            key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo')
            wait_for(lambda s: (p := get_pip(s, lambda x: x['app_id'] == 'LumenNowPlaying'))
                     and not p['animating'] and p['tucked'],
                     timeout=3.0, desc='LumenNowPlaying tucked')
            key('-M', 'logo', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'logo')
            wait_for(lambda s: (p := get_pip(s, lambda x: x['app_id'] == 'LumenNowPlaying'))
                     and not p['animating'] and not p['tucked'],
                     timeout=3.0, desc='LumenNowPlaying untucked')
            for expected in ('top-left', 'top-right', 'bottom-right'):
                key('-M', 'logo', '-M', 'shift', '-k', 'p', '-m', 'shift', '-m', 'logo')
                wait_for(lambda s, c=expected: (p := get_pip(s, lambda x: x['app_id'] == 'LumenNowPlaying'))
                         and not p['animating'] and p['corner'] == c,
                         timeout=3.0, desc=f'LumenNowPlaying cycle to {expected}')
            try:
                s_parent.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s_parent.close()
            np_proc.wait(timeout=5)
            fix('close bg')
            print('  PASS: LumenNowPlaying PiP verified and captured in Light & Dark')

        print(f'ALL PIP & CURSOR SHAKE TESTS PASSED ({mode})')
    finally:
        pointer.stdin.close()
        fixture.stdin.close()


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else 'native'
    if cmd == 'fixture':
        gtk_fixture()
    elif cmd == 'lock':
        lock_client()
    else:
        run_tests(cmd)
