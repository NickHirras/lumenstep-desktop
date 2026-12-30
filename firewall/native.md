# Run a native app offline

In **System Settings → Firewall → App Network Access**, choose **Run Offline** as a native
app’s default. The saved choice applies when **All Apps** or the **Dock**
next starts the app, including its desktop entry actions. **Launch Normally**
restores regular launches for your account. Quit any open copies first. A
window that is already open keeps the network access it had when it started.

For a single launch, choose **Run Offline** from the app’s Dock or All Apps
context menu, or run the command below with a native ID from
`lumen firewall apps` in a terminal in your Wayland session.

```sh
lumen firewall run-offline native:org.lumenstep.editor.desktop
```

LumenStep creates a Linux network namespace with only its own loopback
interface before running the app. The new instance and its child processes
have no direct access to Wi-Fi, Ethernet, VPNs, or servers listening on the
desktop’s loopback interface. If the namespace cannot be created, the
requested launch stops. The app sees the usual home and an isolated session
bus. It can still read and write your files. Host services such as the
desktop’s audio server, document portals, keyring and system bus are
unavailable. Global menu integration may also be unavailable. An app that
requires an existing instance or has a locked profile may fail to open.

The remembered setting applies to launches through the LumenStep launcher.
Opening a file through a different program, direct terminal commands,
background services and other entry points can start ordinary instances.
It is a direct network restriction for the launched process tree. Code
running with your account’s access can still share files or ask another
process to act on its behalf. Use Flatpak or Snap controls for those
packages. Run Offline also requires a direct Wayland-compatible desktop
entry. D-Bus-activated entries, commands requiring a terminal and
LumenStep’s session management tools are excluded.

## Verification

Run `bash firewall/apps-test` using the firewall test image. The native
fixture checks that an offline process can reach its Wayland socket, receives
a private D-Bus address and a different network namespace, and cannot reach
a server on the outer loopback interface. The remaining cases cover
unsupported entries, saved-choice recovery, one-shot launches and a failed
namespace setup.
