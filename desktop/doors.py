# SPDX-License-Identifier: GPL-2.0-or-later
"""Services of the shell that are made when something asks for them.

Assistant, widgets and desktop tools are most of the shell's code, and most sessions leave some of them alone. A
door stands where the service will be. It holds the service's socket, so a program can connect at any time, and
watches for the files that ask for it. The first one to ask gets the real service, which takes the socket over with
the connection still waiting in it. What the shell only has to say to a running service is told to the door.
"""
import importlib
import os
from pathlib import Path
import socket
import threading
import traceback

try:
    from gi.repository import Gio, GLib
except ImportError:  # the services also run without a desktop, in tests
    Gio = GLib = None

_making = threading.RLock()   # one for all, since making one service can ask for another


def runtime_dir():
    run = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    return Path(run) if run else Path(f'/tmp/lumen-runtime-{os.getuid()}')


def listening(path, backlog=8):
    """The socket at a service's address, for this account alone."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.unlink(missing_ok=True)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        server.bind(str(path))
        os.chmod(path, 0o600)
        server.listen(backlog)
    except OSError:
        server.close()
        raise
    return server


class Door:
    def __init__(self, module, make, address, *, backlog=8, asked_by=(), needed=False):
        """`make(server)` gives the service. `asked_by` are files whose appearance asks for it."""
        self.module, self.make, self.address = module, make, address
        self.asked_by = tuple(asked_by)
        self.service = None
        self._busy = self._closed = False
        self._untold = {}
        self._watch = 0
        self._monitors = []
        self._server = None
        try:
            self._server = listening(address, backlog)
        except OSError as exc:
            print(f'{address.name} unavailable: {exc}')
        if needed or any(path.exists() for path in self.asked_by):
            self.open()
        else:
            self._wait()

    def _wait(self):
        if self._server is not None:
            self._watch = GLib.io_add_watch(self._server.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN, self._knock)
        if self._monitors:
            return
        names = {}
        for path in self.asked_by:
            names.setdefault(path.parent, set()).add(path.name)
        for folder, wanted in names.items():
            try:
                folder.mkdir(parents=True, exist_ok=True)
                monitor = Gio.File.new_for_path(str(folder)).monitor_directory(Gio.FileMonitorFlags.WATCH_MOVES, None)
            except (OSError, GLib.Error) as exc:
                # Without the watch a request would go unheard, so the service itself looks.
                print(f'Cannot watch {folder}: {exc}')
                self.open()
                return
            monitor.connect('changed', self._look, wanted)
            self._monitors.append(monitor)

    def _look(self, _monitor, file, other, _event, wanted):
        if any(f is not None and f.get_basename() in wanted and f.query_exists(None) for f in (file, other)):
            self.soon()

    def _knock(self, *_):
        self._watch = 0
        self.soon()
        return False

    def soon(self, then=None):
        """Make the service without holding the desktop up while its code is read, then call `then(service)`."""
        if self._closed:
            return
        if self.service is not None:
            if then:
                then(self.service)
            return

        def read():
            try:
                importlib.import_module(self.module).__name__   # a module that lazy.py put off is read by this
            except Exception:
                traceback.print_exc()
            GLib.idle_add(made)

        def made():
            if self._closed:
                return False
            try:
                service = self.open()
            except Exception:
                traceback.print_exc()
                self._turn_away()
            else:
                if then:
                    then(service)
            return False
        threading.Thread(target=read, name='lumen-door', daemon=True).start()

    def _turn_away(self):
        """Nobody is left waiting at a door that does not open. The next one tries again."""
        if self._server is None or self._watch:
            return
        self._server.setblocking(False)
        try:
            self._server.accept()[0].close()
        except OSError:
            pass
        self._watch = GLib.io_add_watch(self._server.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN, self._knock)

    def open(self):
        with _making:
            if self.service is not None:
                return self.service
            if self._busy or self._closed:
                raise AttributeError(f'{self.module} is not there')
            self._busy = True
            try:
                self.service = self.make(self._server)
            finally:
                self._busy = False
            self._stop_waiting()
            self._server = None
            untold, self._untold = self._untold, {}
        for name, args in untold.items():
            getattr(self.service, name)(*args)
        return self.service

    def tell(self, name, *args, remember=False):
        """Say something to the service if it runs. `remember` keeps the last of its kind for when it does."""
        if self.service is not None:
            getattr(self.service, name)(*args)
        elif remember:
            self._untold[name] = args

    def _stop_waiting(self):
        if self._watch:
            GLib.source_remove(self._watch)
            self._watch = 0
        for monitor in self._monitors:
            monitor.cancel()
        self._monitors.clear()

    def shutdown(self):
        self._closed = True
        if self.service is not None:
            self.service.shutdown()
            return
        self._stop_waiting()
        if self._server is not None:
            self._server.close()
            self._server = None
            self.address.unlink(missing_ok=True)


class Behind:
    """An attribute of the desktop that is a service behind a door. Asking for it opens the door."""
    def __set_name__(self, _owner, name):
        self.name = name

    def __get__(self, desktop, _owner=None):
        if desktop is None:
            return self
        door = desktop.__dict__.get('doors', {}).get(self.name)
        if door is None:
            raise AttributeError(self.name)
        service = desktop.__dict__[self.name] = door.open()
        return service


def there(desktop, name):
    """Whether the desktop has a service, without making it."""
    doors = getattr(desktop, 'doors', None)
    return name in doors if isinstance(doors, dict) else getattr(desktop, name, None) is not None


def running(desktop, name):
    """The service if it was made, or None. Asking does not make it."""
    doors = getattr(desktop, 'doors', None)
    return doors[name].service if isinstance(doors, dict) else getattr(desktop, name, None)


def soon(desktop, name, then=None):
    """Make the service while the desktop goes on, then call `then(service)`. Say this for what a person opens."""
    doors = getattr(desktop, 'doors', None)
    if isinstance(doors, dict):
        doors[name].soon(then)
    elif then:
        then(getattr(desktop, name))


def tell(desktop, name, call, *args, remember=False):
    """What only a running service has to know."""
    doors = getattr(desktop, 'doors', None)
    door = doors.get(name) if isinstance(doors, dict) else None
    if door is not None:
        door.tell(call, *args, remember=remember)
        return
    service = getattr(desktop, name, None)
    if service:
        getattr(service, call)(*args)


def ready(desktop, names, then):
    """Make these services while the desktop goes on, one at a time, then call `then()`, whether or not they work."""
    doors = getattr(desktop, 'doors', None)
    closed = [doors[name] for name in names if name in doors and doors[name].service is None] \
        if isinstance(doors, dict) else []
    if not closed:
        then()
        return

    def read():
        for door in closed:
            try:
                importlib.import_module(door.module).__name__
            except Exception:
                traceback.print_exc()
        GLib.idle_add(make)

    def make():
        if not closed:
            then()
            return False
        try:
            closed.pop(0).open()
        except Exception:
            traceback.print_exc()
        return True
    threading.Thread(target=read, name='lumen-door', daemon=True).start()
