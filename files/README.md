# GWorkspace

Run `./lumen desktop-native` and click Files to use the native Wayland backend. Drag an item from list or grid view onto another application to offer its local path for copying. The Assets folder includes Fieldwork.deb for testing the Store preview.

Run `./files/run live` from an X11 or XWayland session. Run `./files/run test` to exercise the viewer under Xvfb and capture `build/files/main.png`.

Debian's GWorkspace executable runs with the Lumen GNUstep theme and an AppKit bundle. The bundle presents the existing viewer's folder and selection state as a sidebar, list or grid, and preview pane. The demo starts with an ephemeral Studio folder containing artwork and notes. Search filters the open folder by name. Double-click a folder to enter it or a file to open a local preview.

The demo mounts its sample assets separately from the host's Documents directory. It runs without container networking and skips GWorkspace's desktop manager and session tracking. The browsing interface is scoped to the Studio folder and has no file editing actions.
