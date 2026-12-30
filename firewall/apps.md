# Flatpak network access

In **System Settings → Firewall → App Network Access**, choose **Check Apps**
to see your installed Flatpak apps. Turn off network access for an app, then
quit and reopen it. Flatpak gives the app a private network namespace when it
starts. It can no longer connect directly to the internet or the local network
or accept connections through the computer's network interfaces.

Restore the app's Flatpak network permissions to use its previous settings.
It may still have a network restriction from its Flatpak package or another
permission setting. An existing app-specific restriction from elsewhere is
shown as read-only. The change applies to all Flatpak editions with that app
ID for your account, including apps installed for the whole computer. These
permissions take effect independently of the host firewall's on/off setting.

```sh
lumen firewall apps
lumen firewall app org.example.Application block
lumen firewall app org.example.Application allow
```

Here `allow` restores the previous Flatpak permissions. The app can still
use features mediated by other programs, such as opening a link in a browser.
See also [native offline launches](native.md) and [Snap permissions](snaps.md).

## Implementation and testing

The unprivileged client gets app IDs from Flatpak's installed inventory. It
updates the account's app-specific override in `$XDG_DATA_HOME/flatpak/overrides`,
or in the override directory for `$FLATPAK_USER_DIR` if set. It changes only
the network share in that app's override. A comment records the prior setting,
so the override and its restoration information are published together. A tool
that rewrites the override can discard this comment. If the network block is
still present, the Firewall treats it as externally managed. [Flatpak override reference](https://docs.flatpak.org/en/latest/flatpak-command-reference.html#flatpak-override).

The tests use an offline rootless Podman container, a private bus, temporary
user and system Flatpak installations and a locally compiled probe. They
exercise the installed inventory, existing restrictions, edits by the Flatpak
CLI, preservation of unrelated permissions, and IPv4 and IPv6 network
namespace isolation across block and restore. Bubblewrap needs to mount its
own `/proc` inside the container.

```sh
podman build -t localhost/lumen-firewall-test -f firewall/Containerfile.test firewall
bash firewall/apps-test
```
