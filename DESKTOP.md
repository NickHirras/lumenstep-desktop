# LumenStep Desktop

LumenStep Desktop is a proposed Wayland desktop for Linux. The planned repository name is `lumenstep-desktop`. Our first goal is a session where someone can sign in, find their files, open applications and switch between them using the keyboard or pointer. People should be able to use their existing GTK and Qt applications alongside GNUstep apps.

## What we have

- **Lumen** is a GNUstep theme. It changes how standard controls draw.
- **LumenKit** currently supplies shared AppKit drawing functions in [kit/LumenKit.h](kit/LumenKit.h). It has no X11 dependencies of its own. The GNUstep backend handles communication with the display server.
- **App integrations** arrange the controls and connect them to each application's own data and actions. They depend on the versions in the container images. Contacts and Files start fresh each run. Calendar keeps a demo profile under the build directory.
- **The launcher** builds isolated demos. Interactive demos use the X display, which means XWayland in our Wayland session. Xvfb provides automated test displays. Neither mode installs a login session.

The native gallery smoke test (`./lumen wayland-test`) has passed under nested Weston. The Wayland client receives keyboard and pointer events and submits a window buffer. This is early evidence for the client path. The shell, compositor integration and login session remain future work.

## First desktop milestones

1. **Prove the native client path.** Run the control gallery on a private Wayland socket with DISPLAY unset. Verify the compositor receives a rendered window. Check resizing, menus, text input, keyboard focus, clipboard, drag and drop and fractional scaling separately. Record backend problems in small test programs that can be shared upstream.
2. **Run a nested session.** Start with an existing compositor. Compare candidates on input support, accessibility, screen sharing, XWayland and the protocols available to a shell. Try a panel and application launcher as separate clients. Keep compositor-specific window management behind a small interface.
3. **Try daily workflows.** Exercise opening a file from Files, choosing a default application, opening a link, switching windows, notifications and searching across apps. Test with third-party GTK, Qt and X11 clients. Move from fictional profiles to opt-in persistent data only after testing save, undo, recovery and migration.
4. **Test a login session in a VM.** Keep the user's existing desktop available. Verify session startup and shutdown, settings, portals, screen locking, multiple displays, suspend and recovery before offering a host install.

## Repository planning

Start with one repository so a shared component and its consumers can change in a single review. Keep generated bundles, downloaded upstream source trees, screenshots from private sessions and user documents out of version control. Before publishing, choose a license for original code and audit third-party code, assets, notices and source distribution obligations. Track which app versions each integration supports.

Useful upstream references include the [GNUstep backend](https://github.com/gnustep/libs-back), its [Wayland implementation](https://github.com/gnustep/libs-back/tree/master/Source/wayland) and the [Wayland protocol repository](https://gitlab.freedesktop.org/wayland/wayland-protocols).
