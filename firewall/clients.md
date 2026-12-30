# Firewall in Terminal and MCP

Run `lumen firewall` or `lumen-firewall` in an installed LumenStep session.
Both commands use the same firewall as **System Settings → Firewall**.

## Command line

```sh
lumen firewall status
lumen firewall rules --json
lumen firewall allow 3000 --home --for 15m --peer 192.0.2.18 --label "Phone preview"
lumen firewall explain 3000 --peer 192.0.2.18
lumen firewall block 8080/tcp --out --peer 192.0.2.0/24
lumen firewall connections
lumen firewall monitor
lumen firewall apps
lumen firewall app org.example.Paint block
lumen firewall app org.example.Paint allow
lumen firewall app --all-users snap:example block
lumen firewall app --all-users snap:example allow
lumen firewall run-offline native:org.lumenstep.editor.desktop
lumen firewall app native:org.lumenstep.editor.desktop block
lumen firewall app native:org.lumenstep.editor.desktop allow
lumen firewall block 8080 --forward --peer 192.0.2.10 --all
```

A port defaults to TCP and incoming traffic. Use a port such as `3000/udp`
or a service name such as `ssh`, `https`, `dns` or `website-preview`.
A rule applies to the current network by default. Use `--home`, `--work`
or `--all` to broaden its scope. `--network UUID` checks that the current
network is the one you named. A rule stays in place unless you remove it or
set a duration with `--for` from `1m` to `24h`. Use `--peer` to restrict
the rule to an IP address or CIDR range. `lumen firewall profile home` makes
the current network a Home network.

`explain` describes the policy for a new connection on the current network.
Use `--out` for a remote destination port and `--peer` with an IP address
to check a specific path. `connections` lists the IP sockets visible to your
account. `events` shows recent firewall activity. `monitor` follows snapshots
of both views and prints when they change. Add `--once` for a single snapshot
or `--json` for one JSON object per snapshot.

Use `lumen firewall remove RULE_ID` to remove a rule by its ID. When a change
awaits confirmation, run `lumen firewall confirm` to keep it or
`lumen firewall undo` to revert it immediately. The firewall reverts it
automatically if the deadline passes. Use `--pending ID` on either command
to ensure it applies to the same pending change you reviewed. Administrator
authorization follows the same rules as in System Settings.

Use the exact ID from `apps`. For [Flatpak](apps.md), `block` restricts the
current account. For [Snap](snaps.md), `--all-users` acknowledges the change
affects the whole computer. Restore previously connected permissions with
`allow`. Restart the app and any affected Snap services.

For [native apps](native.md), `block` remembers **Run Offline** for new
launches from All Apps and the Dock. `allow` restores normal launches.
Quit existing instances first. `run-offline` requests a single offline
launch from a Wayland session. Starting the executable directly from a
terminal is independent of this choice.

In the terminal interface press **4** for Apps, **/** to filter and
**Return** to review. MCP offers `firewall_apps` and `firewall_propose_app`
for the saved choices. It cannot launch an app.

For a routed VM or container use `--forward`. Specify the guest IP and service
port after address translation. Network scope follows the incoming interface.
A matching allow exempts that destination from a broader LumenStep block.
The guest manager and other firewalls can still restrict it.

## Interactive terminal

Run `lumen firewall tui`. Press **1**, **2** or **3** for Rules, Connections
or Activity. Use the arrow keys or mouse to select a row, **Return** to read
its details, **/** to filter and **R** to refresh. **A** and **B** start an
allow or block rule. **D** reviews removal of the selected rule. **P** changes
the network profile and **E** turns the firewall on or off. **C** keeps a
pending change and **U** reviews undoing it. Press **?** to see the keys.

Read the review and press **Y** to apply or **Escape** to go back. A review
can scroll in a narrow terminal. Pasted text goes into the active field or
filter. It cannot apply a change.

## MCP over stdio

In a trusted MCP client, add this stdio server. You can also import this JSON
in **System Settings → Actions & AI → Connections → External Tool Servers (MCP)**.

```json
{
  "mcpServers": {
    "lumenstep-firewall": {
      "command": "/usr/bin/lumen-firewall",
      "args": ["mcp"]
    }
  }
}
```

The server speaks newline-delimited JSON-RPC on stdin and stdout. An MCP
client can read firewall state, rules, events and sockets, and ask what policy
applies to a new connection. The proposal tools return the planned operation
and exact terminal command for you to review and run. They cannot change
firewall state or approve a pending change. Review the network or profile,
port, peer, direction and duration before applying a proposal. The server
provides local network details to the connected client, including network
names, IP addresses and process names your account can see.
