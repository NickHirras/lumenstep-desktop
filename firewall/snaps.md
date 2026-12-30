# Snap network access

**System Settings → Firewall → App Network Access** can disconnect the
standard network interfaces of a strictly confined Snap on a system with
full Snap confinement. The change applies to everyone who uses that Snap
instance on this computer and may require an administrator password.
Quit and reopen the app after either change. For a Snap with background
services, restart those services too. Restarting closes sockets that the
previous process had already opened.

Firewall disconnects connected **network** and **network-bind** plugs. A
Snap with additional permissions that Firewall cannot assess, such as
**network-control**, has a read-only row. Classic, developer mode, and
partially confined installations also have read-only rows. A block
controls the Snap's direct network access through these permissions.
An app can still use features another program provides, such as opening
a link in a browser. Host firewall rules apply independently.

```sh
lumen firewall apps
lumen firewall app --all-users snap:example block
lumen firewall app --all-users snap:example allow
```

**Allow** reconnects the exact plug and slot pairs Firewall disconnected
successfully. Previously disconnected permissions stay disconnected.
Snapd records a restored connection as a manual connection. After a
refresh of the same signed Snap instance, Firewall can restore automatic
connections for which snapd still reports the explicit disconnect.
Manually disconnected connections have no such marker, so restoring
them through Firewall requires the original installed revision. If an
app remains disconnected after a refresh or reinstall, ask the
administrator to review its current connections with
`snap connections <instance>` and use Snap's own connection controls for
any changes they intend to make.

Snapd changes one connection at a time. If a change stops partway,
Firewall rereads the current connections and retains the exact changes
it confirmed. Check the row again and retry the block, or use **Allow**
on the command line to restore the confirmed disconnects. If the helper
was interrupted before it recorded a disconnect, review it in Snap's
own connection controls.

## Implementation and testing

The local client reads inventory and interface state from
`/run/snapd.socket`. The installed helper uses the system administrator
prompt and checks confinement, current revision and connection state
again before changing interfaces. The root-owned journal in
`/var/lib/lumenstep-firewall-snap` records verified disconnects by
instance and package identity. The journal is visible to local users
so they can see whether a block can be restored.

Run `PYTHONPATH=firewall python3 -B -m unittest firewall/test_snaps.py`
for the offline Unix socket fixture. It covers the snapd request and
response shapes, network and network-bind, classic and developer mode,
partial confinement, additional permissions, canceled authorization,
refresh, stale state and partial changes. The firewall CI job also
exercises IPv4 and IPv6 sockets with a local Snap inside a disposable
Ubuntu runner.
