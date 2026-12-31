# Folio Everywhere for Firefox

Folio Everywhere follows the LumenStep palette in regular Firefox windows when
the **System theme — auto** theme is selected. Install the extension yourself
to opt in. In **Add-ons and themes**, choose another theme to pause Folio.
Choose **System theme — auto** to resume. Disable or remove **Folio Everywhere**
under **Extensions** to turn it off.

The extension uses Firefox's Theme API for the tabs, toolbar, address bar,
sidebar and supported pop-ups. Website appearance still follows Firefox's
existing setting. Firefox owns the controls and their layout. The extension
uses three permissions. **Theme** applies the colors, **native messaging**
receives the session palette, and **management** reads whether Firefox's
built-in System theme is enabled. It never changes an add-on's state. The
extension has no site permissions, content scripts, browser settings access
or network requests.

If the palette disappears, Firefox returns to its System theme. A lost host
connection also restores the System theme. Restart Firefox or disable and
re-enable the extension after fixing the host registration or connection.

## Packaging

| Source | Installed path | Mode |
| --- | --- | --- |
| `firefox/lumen-folio-host` | `/usr/lib/lumenstep/firefox/lumen-folio-host` | 0755 |
| `firefox/lumenstep_folio.json` | `/usr/lib/mozilla/native-messaging-hosts/lumenstep_folio.json` | 0644 |
| `firefox/extension/*` | `/usr/share/lumenstep/firefox/extension/` | 0644 |

The native host needs Python 3 and Linux inotify. Its manifest permits the
extension ID `folio-everywhere@lumenstep.org` to connect to `lumenstep_folio`.
Install the extension source for manual use. Firefox does not discover or
activate add-ons in the source directory.

The shell publishes `$XDG_RUNTIME_DIR/lumen-folio` by atomic rename. The host
watches the containing directory, sends an initial value and waits for change
events. Each message is `{"browser": palette}` with Firefox's 32-bit
native-endian length prefix. The palette consists of `scheme` (`light` or
`dark`) and the `background`, `toolbar`, `foreground`, `accent`,
`accentText`, `field`, `muted`, `border`, `selection` and `selectionText`
color roles. All colors must be six-digit hex RGB. Missing and invalid data
produce `{"browser":null}`. The host sends only these fields and accepts no
commands from Firefox.

## Developer installation

Run the commands from the checkout root in a disposable graphical Linux VM
with native Firefox 140 or later. The commands prepare a fresh home, runtime
directory, profile and per-user native host manifest for Firefox.

```bash
export FOLIO_TEST_DIR=$(mktemp -d)
mkdir -m 700 "$FOLIO_TEST_DIR"/{home,profile,runtime}
install -Dm755 firefox/lumen-folio-host "$FOLIO_TEST_DIR/lumen-folio-host"
python3 - <<'PY'
import json
import os
from pathlib import Path

root = Path(os.environ["FOLIO_TEST_DIR"])
manifest = json.loads(Path("firefox/lumenstep_folio.json").read_text())
manifest["path"] = str(root / "lumen-folio-host")
target = root / "home/.mozilla/native-messaging-hosts/lumenstep_folio.json"
target.parent.mkdir(parents=True)
target.write_text(json.dumps(manifest))
PY
if [ -n "${WAYLAND_DISPLAY:-}" ] && [ "${WAYLAND_DISPLAY#/}" = "$WAYLAND_DISPLAY" ]; then
    export WAYLAND_DISPLAY="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
fi
HOME="$FOLIO_TEST_DIR/home" XDG_RUNTIME_DIR="$FOLIO_TEST_DIR/runtime" \
    firefox-esr --no-remote --profile "$FOLIO_TEST_DIR/profile" about:debugging &
```

Use the corresponding `firefox` executable if your native package uses that
name. In **This Firefox**, choose **Load Temporary Add-on…** and select
`firefox/extension/manifest.json` from the checkout. If Firefox starts with a
different default, choose **System theme — auto** in **Add-ons and themes**.

Publish a sample palette from the same shell. Change `LIGHT` to `DARK` and
rerun to see the palette change in the same window.

```bash
PYTHONPATH=firefox python3 -B - <<'PY'
import os
from pathlib import Path
from test_firefox import LIGHT, write_palette

write_palette(Path(os.environ["FOLIO_TEST_DIR"]) / "runtime/lumen-folio",
              {"browser": LIGHT})
PY
```

Remove the sample `runtime/lumen-folio` file to see Firefox restore its System
theme. Temporary add-ons are removed when Firefox closes. The disposable
directory can be removed after Firefox exits.

This workflow and the automated test target Mozilla's native Linux package.
Snap and Flatpak require a native messaging broker with access to the installed
host. Those distributions have not been tested with this extension. See
[Firefox's native messaging design for confined packages](https://source.firefox.dev/docs/toolkit/components/extensions/webextensions/native-messaging-portal-design.html).

## Test and pack

```bash
python3 -B firefox/test_host.py
bash firefox/test
```

The browser test builds a rootless Podman image using Mozilla's Firefox ESR
package, then runs it offline with an isolated profile and display. It
installs the production host and manifest inside the container and compares
the browser's rendered theme before and after updates. Captures and Firefox's
log are in `build/firefox/`.

Build an unsigned XPI from the checkout root.

```bash
mkdir -p build/firefox
(cd firefox/extension && python3 -m zipfile -c \
    ../../build/firefox/folio-everywhere.xpi manifest.json background.js)
```

You can load the unsigned XPI through **Load Temporary Add-on…**. A regular,
persistent install in release Firefox requires a Mozilla-signed add-on.
