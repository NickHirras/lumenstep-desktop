# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the signed ESR browser, the unpacked add-on and installed host."""

import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
HOST = "/usr/lib/lumenstep/firefox/lumen-folio-host"
SYSTEM = "default-theme@mozilla.org"
COMPANION = "folio-everywhere@lumenstep.org"
LIGHT = {
    "scheme": "light", "background": "#d5ebe7", "toolbar": "#e4f2ef",
    "foreground": "#153632", "accent": "#276956", "accentText": "#ffffff",
    "field": "#f1f9f7", "muted": "#48615b", "border": "#799c90",
    "selection": "#b5dad2", "selectionText": "#16382f",
}
DARK = {
    "scheme": "dark", "background": "#342447", "toolbar": "#402e55",
    "foreground": "#f5edff", "accent": "#d5aafa", "accentText": "#1d1129",
    "field": "#261b36", "muted": "#c6b4dc", "border": "#846aa6",
    "selection": "#634887", "selectionText": "#fff4ff",
}

PAGE = """<!doctype html>
<meta charset="utf-8">
<title>Folio browser sample</title>
<style>
  :root { color-scheme: light dark; }
  body { max-width: 36rem; margin: 10vh auto; font: 18px/1.6 sans-serif; padding: 1rem; }
  h1 { font-size: 2rem; line-height: 1.2; }
  input { width: 95%; font: inherit; padding: .5rem; }
</style>
<h1>Folio browser sample</h1>
<p>Use the address bar or open Firefox’s menu to see the browser palette.</p>
<label>Sample note <input value="An unfinished note stays here."></label>
"""


def eventually(message, check, delay=10):
    deadline = time.monotonic() + delay
    while time.monotonic() < deadline:
        if check():
            print(message, flush=True)
            return
        time.sleep(0.05)
    raise AssertionError(message)


class Marionette:
    def __init__(self):
        self.number = 0
        self.connection = socket.create_connection(("127.0.0.1", 2828), timeout=30)
        self.stream = self.connection.makefile("rb")
        assert self.receive()["applicationType"] == "gecko"
        self.command("WebDriver:NewSession", {"capabilities": {"alwaysMatch": {}}})
        self.context("chrome")

    def receive(self):
        length = bytearray()
        while (character := self.stream.read(1)) != b":":
            if not character:
                raise EOFError("Firefox closed Marionette")
            length.extend(character)
        return json.loads(self.stream.read(int(length)))

    def command(self, name, arguments=None):
        self.number += 1
        payload = json.dumps([0, self.number, name, arguments or {}]).encode()
        self.connection.sendall(str(len(payload)).encode() + b":" + payload)
        _, number, error, result = self.receive()
        assert number == self.number
        if error:
            raise RuntimeError(error)
        return result or {}

    def context(self, context):
        self.command("Marionette:SetContext", {"value": context})

    def script(self, source, *args, asynchronous=False):
        command = "WebDriver:ExecuteAsyncScript" if asynchronous else "WebDriver:ExecuteScript"
        return self.command(command, {"script": source, "args": args}).get("value")

    def addon(self, action, value):
        return self.script(
            """
            const [action, value, done] = arguments;
            const {AddonManager} = ChromeUtils.importESModule(
              "resource://gre/modules/AddonManager.sys.mjs");
            (async () => {
              if (action === "install") {
                const file = Cc["@mozilla.org/file/local;1"].createInstance(Ci.nsIFile);
                file.initWithPath(value);
                return (await AddonManager.installTemporaryAddon(file)).id;
              }
              const addon = await AddonManager.getAddonByID(value);
              await addon[action]();
              return true;
            })().then(done, error => done(String(error)));
            """,
            action, str(value), asynchronous=True,
        )

    def palette(self):
        return self.script("""
            const styles = window.getComputedStyle(document.documentElement);
            return [styles.getPropertyValue("--lwt-accent-color").trim(),
                    getComputedStyle(document.getElementById("nav-bar")).backgroundColor,
                    styles.getPropertyValue("--toolbar-field-background-color").trim()];
        """)

    def website(self):
        self.context("content")
        try:
            return self.script("""
                const field = document.querySelector("input");
                return [matchMedia("(prefers-color-scheme: dark)").matches,
                        getComputedStyle(field).backgroundColor,
                        document.activeElement === field, field.value,
                        field.selectionStart, field.selectionEnd];
            """)
        finally:
            self.context("chrome")


def expected(palette):
    def rgb(hex_color):
        channels = (int(hex_color[index:index + 2], 16) for index in (1, 3, 5))
        return "rgb(" + ", ".join(map(str, channels)) + ")"
    return [rgb(palette[key]) for key in ("background", "toolbar", "field")]


def browser_windows(browser):
    return browser.script("""
        const {PrivateBrowsingUtils} = ChromeUtils.importESModule(
          "resource://gre/modules/PrivateBrowsingUtils.sys.mjs");
        return Array.from(Services.wm.getEnumerator("navigator:browser"), win => [
          win === window, PrivateBrowsingUtils.isWindowPrivate(win),
          win.getComputedStyle(win.document.documentElement)
            .getPropertyValue("--lwt-accent-color").trim(),
        ]);
    """)


def xdo(*args):
    return subprocess.check_output(["xdotool", *args], text=True).strip()


def capture(output, name):
    window_id = xdo("getwindowfocus")
    geometry = dict(line.split("=") for line in xdo("getwindowgeometry", "--shell", window_id).splitlines())
    crop = "{WIDTH}x{HEIGHT}+{X}+{Y}".format_map(geometry)
    # Capture the display so Firefox's separate X11 popup is included.
    subprocess.run(["import", "-window", "root", "-crop", crop, "+repage",
                    str(output / (name + ".png"))], check=True)


def write_palette(path, document):
    staging = path.with_suffix(".next")
    staging.write_text(json.dumps(document), encoding="utf-8")
    staging.replace(path)


def make_theme(path, colors=None):
    manifest = {
        "manifest_version": 2, "name": "Sample custom theme", "version": "1.0",
        "browser_specific_settings": {"gecko": {"id": path.stem + "@example.invalid"}},
        "theme": {"colors": colors} if colors else {},
    }
    with ZipFile(path, "w") as archive:
        archive.writestr("manifest.json", json.dumps(manifest))
    return manifest["browser_specific_settings"]["gecko"]["id"]


def host_pid():
    # All the processes here belong to this disposable test container.
    for proc in Path("/proc").iterdir():
        if proc.name.isdecimal():
            try:
                args = (proc / "cmdline").read_bytes().split(b"\0")
                if len(args) >= 2 and os.fsdecode(args[1]) == HOST:
                    return int(proc.name)
            except OSError:
                pass
    return None


def exercise(browser, output, runtime):
    palette = runtime / "lumen-folio"
    window_id = xdo("search", "--sync", "--onlyvisible", "--class", "firefox").splitlines()[0]
    xdo("windowfocus", "--sync", window_id)
    baseline = browser.palette()
    capture(output, "01-system")
    write_palette(palette, {"browser": LIGHT})
    assert browser.palette() == baseline and host_pid() is None, "opt-in through install"

    assert browser.addon("install", HERE / "extension") == COMPANION
    try:
        eventually("manual install applies the initial light palette",
                   lambda: browser.palette() == expected(LIGHT))
    except AssertionError:
        print("Theme colors", browser.palette(), "expected", expected(LIGHT),
              "host PID", host_pid(), flush=True)
        raise
    xdo("key", "ctrl+l")
    eventually("address bar keeps its keyboard focus",
               lambda: browser.script("return gURLBar.focused;"))
    capture(output, "02-folio-light")
    xdo("key", "Escape", "Tab")
    browser.context("content")
    browser.script('const field = document.querySelector("input"); field.focus(); field.setSelectionRange(3, 13);')
    browser.context("chrome")
    page = browser.website()
    assert page[2] and page[-2:] == [3, 13], page

    write_palette(palette, {"browser": DARK})
    eventually("atomic rename applies dark live", lambda: browser.palette() == expected(DARK))
    assert browser.website() == page, "website scheme, focus, content and selection must survive"
    xdo("key", "ctrl+l")
    capture(output, "03-folio-dark")
    xdo("key", "Escape")
    browser.script("window.moveTo(0, 0); window.resizeTo(680, 500);")
    eventually("compact Firefox window", lambda: browser.script("return outerWidth <= 700;"))
    menu_x, menu_y = browser.script("""
        const menu = document.getElementById("PanelUI-menu-button").getBoundingClientRect();
        return [Math.round(menu.x + menu.width / 2), Math.round(menu.y + menu.height / 2)];
    """)
    xdo("mousemove", "--window", window_id, str(menu_x), str(menu_y), "click", "1")
    eventually("the menu opens by pointer in the compact window",
               lambda: browser.script('return document.getElementById("appMenu-popup").state === "open";'))
    capture(output, "04-folio-dark-compact")
    xdo("key", "Escape")

    browser.script("OpenBrowserWindow(); OpenBrowserWindow({private: true});")
    dark_frame = expected(DARK)[0]

    def added_windows():
        windows = browser_windows(browser)
        regular = [entry[2] for entry in windows if not entry[1]]
        private = [entry[2] for entry in windows if entry[1]]
        return regular == [dark_frame, dark_frame] and len(private) == 1 and private[0] != dark_frame

    eventually("new regular windows follow Folio and private windows keep Firefox's theme", added_windows)
    browser.script("""
        for (const win of Services.wm.getEnumerator("navigator:browser")) {
          if (win !== window) {
            win.close();
          }
        }
    """)
    xdo("windowfocus", "--sync", window_id)

    write_palette(palette, {"terminal": {"canary": "never sent"}})
    eventually("missing browser key restores System", lambda: browser.palette() == baseline)
    write_palette(palette, {"browser": LIGHT})
    eventually("republication applies light", lambda: browser.palette() == expected(LIGHT))
    palette.unlink()
    eventually("missing file restores System", lambda: browser.palette() == baseline)
    write_palette(palette, {"browser": DARK})
    eventually("recreated file applies dark", lambda: browser.palette() == expected(DARK))

    colors = {"frame": "#7a3142", "toolbar": "#ac6674", "tab_background_text": "#ffffff"}
    custom = runtime / "custom.xpi"
    theme_id = make_theme(custom, colors)
    assert browser.addon("install", custom) == theme_id
    themed = ["rgb(122, 49, 66)", "rgb(172, 102, 116)"]
    eventually("custom theme wins while Folio is active",
               lambda: browser.palette()[:2] == themed)
    write_palette(palette, {"browser": LIGHT})
    assert browser.addon("disable", COMPANION) is True
    assert browser.addon("enable", COMPANION) is True
    eventually("native host connected under an existing custom theme", host_pid)
    current = browser.palette()
    assert current[:2] == themed, f"companion startup changed the custom theme: {current}"
    capture(output, "05-firefox-custom")
    assert browser.addon("enable", SYSTEM) is True
    eventually("explicit return to System resumes Folio",
               lambda: browser.palette() == expected(LIGHT))

    empty = runtime / "empty.xpi"
    empty_id = make_theme(empty)
    assert browser.addon("install", empty) == empty_id
    eventually("even a custom theme with no colors wins",
               lambda: browser.palette() != expected(LIGHT))
    write_palette(palette, {"browser": DARK})
    # Let a native message and a Firefox theme event settle before checking that
    # neither re-applies the companion's colors under the empty custom theme.
    limit = time.monotonic() + 0.5
    while time.monotonic() < limit:
        assert browser.palette() not in (expected(LIGHT), expected(DARK))
        time.sleep(0.05)
    assert browser.addon("enable", SYSTEM) is True
    eventually("current palette applies after returning to System",
               lambda: browser.palette() == expected(DARK))

    pid = host_pid()
    assert pid, "expected the native host to be running"
    os.kill(pid, signal.SIGTERM)
    eventually("host loss restores System", lambda: browser.palette() == baseline)
    assert browser.addon("disable", COMPANION) is True
    assert browser.addon("enable", COMPANION) is True
    eventually("re-enable reconnects the host", lambda: browser.palette() == expected(DARK))
    assert browser.addon("uninstall", COMPANION) is True
    eventually("uninstall restores System", lambda: browser.palette() == baseline)
    eventually("native host exits on uninstall", lambda: host_pid() is None)
    capture(output, "06-system-restored")


def main():
    output = Path(sys.argv[1])
    runtime = Path(os.environ["XDG_RUNTIME_DIR"])
    profile = runtime / "profile"
    profile.mkdir()
    prefs = {
        "browser.shell.checkDefaultBrowser": False, "browser.aboutwelcome.enabled": False,
        "browser.startup.page": 0, "browser.startup.firstrunSkipsHomepage": True,
        "devtools.console.stdout.content": True,
    }
    (profile / "user.js").write_text("".join(
        f"user_pref({json.dumps(key)}, {json.dumps(value)});\n" for key, value in prefs.items()
    ))
    sample = runtime / "sample.html"
    sample.write_text(PAGE, encoding="utf-8")
    browser = None
    with (output / "firefox.log").open("w") as log:
        process = subprocess.Popen([
            "firefox-esr", "--no-remote", "--marionette", "--remote-allow-system-access",
            "--profile", str(profile), "--width", "1160", "--height", "740", sample.as_uri(),
        ], stdout=log, stderr=subprocess.STDOUT)
        try:
            def connect():
                nonlocal browser
                try:
                    browser = Marionette()
                except ConnectionRefusedError:
                    return False
                return True

            eventually("Firefox Marionette connected", connect, delay=30)
            eventually("sample page opened", lambda: browser.script(
                "return gBrowser.currentURI.spec === arguments[0];", sample.as_uri()))
            exercise(browser, output, runtime)
        finally:
            if browser:
                browser.connection.close()
            process.terminate()
            process.wait(timeout=20)


if __name__ == "__main__":
    main()
