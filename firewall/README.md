# Firewall

Open **System Settings → Firewall** or follow **Open Firewall** from Network.
A fresh LumenStep ISO starts with protection on. When adding LumenStep to another
installation or upgrading an older desktop, turn it on yourself. Do this at the
computer if you normally sign in remotely. A new policy can interrupt remote login.

## Share a website with a phone

1. Start the website preview on port 3000, listening on the computer's network
   address. A server listening only on localhost is private to this computer.
2. Choose **Share a Service… → Website Preview**. Enter the phone's IP address
   from its Wi-Fi details and choose 15 minutes.
3. On the phone, open the computer's address with port 3000. Use **Stop Sharing**
   to end access early.

Sharing opens the specified port for any program listening there. It doesn't
start a server, create a password, change a router, or verify a device's identity.
Addresses can be reassigned. Keep authentication on the service itself. Choosing
any device permits traffic arriving through that connection, including traffic
routed to it from elsewhere.

## How rules work

The firewall protects this computer's IPv4 and IPv6 input and output. It allows
loopback, essential address configuration, replies and related control traffic.
Local discovery accepts link-local mDNS announcements and opens a five-second
reply window on the querying IPv4 socket's port and interface. Incoming blocks
still take precedence over discovery.
Other unsolicited inbound traffic is dropped unless allowed. Outbound traffic is
allowed unless blocked. Incoming blocks take priority over incoming allows.
Outgoing allows can exempt a destination from a broader outgoing block.

New connections use Public. **Home** and **Work** activate rules you explicitly
assign to those groups. A connection is identified by its saved network profile,
not its displayed name. A saved Ethernet profile may be reused in different
places. Scope sensitive rules to specific peers. If the system cannot identify
a connection, only all-network rules are applied there.

Temporary rules end on expiry or reboot. When a change requires confirmation,
choose **Keep Changes** before the deadline or the previous policy returns.
The [terminal guide](clients.md) describes the same controls and the optional
MCP server. Only connect a trusted client. Network names, rules and connection
details can reveal private information.

This is a host firewall. It doesn't filter traffic forwarded to a VM or container
through a bridge or port translation. Check published ports with the VM or
container manager. A connection's process name is diagnostic information.
Rules apply to traffic, independent of which program owns the socket.

## Installation and testing

The shell package installs the system service, administrator action and clients.
Only ISO builds supply /etc/lumenstep/firewall-default-on. The owner's explicit
choice takes precedence. The firewall manages its own inet table. Do not use a
second firewall manager to change that table.

Run the following from the project root with the desktop image built.

```sh
python3 -B -m unittest discover -s firewall
bash firewall/packet-test
bash firewall/session-test
bash desktop/firewall-ui-test
```

The packet test uses an offline container with a private virtual cable. It
checks delivery to a listening socket, an unrelated table, a network change,
a stopped lease renewal, IPv4 and IPv6, local discovery, timed access, explicit blocks, rollback and removal.
Never run the service or packet fixtures directly on a development computer.
