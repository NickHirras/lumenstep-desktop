# Browser prototype

Run `./lumen browser` from a Wayland session on amd64 Linux. This opens the LumenStep apps site over HTTPS in a nested native Wayland session with network access. Use **Ctrl+L** to enter an address, **F6** to move between the page and address field, **Alt+Left/Right** for history, **Ctrl+R** to reload, **Esc** to cancel and **Ctrl+W** to close. Bare host names use HTTPS.

After a [local developer upgrade](../login/README.md#local-developer-upgrades) on the build machine, open **All Apps → Internet → Browser (Prototype)** or search for “Browser”. The shortcut uses the same rootless desktop image and disposable session. It keeps its own build cache and startup log under `$XDG_CACHE_HOME/lumenstep/browser` (normally `~/.cache/lumenstep/browser`). The first launch needs a network connection and can take several minutes. The entry is private to the installed LumenStep session on local builds. Published packages and the offline preview omit it.

The launcher needs rootless Podman, slirp4netns, curl, xz and working unprivileged user namespaces. The first build downloads the [CEF Linux x86-64 minimal distribution](https://cef-builds.spotifycdn.com/index.html#linux64), checks its SHA-256 and builds the wrapper with six jobs. Allow about 2 GB under `build/browser/` plus the container images. The extracted distribution includes upstream licenses and credits. The launcher reuses the desktop image if present. Run `bash desktop/run build` to refresh it after backend or theme changes.

**Use public test pages only.** This experimental browser has a pinned engine, no automatic security updates and no saved profile. It runs as an unprivileged user with Chromium's sandbox enabled. Closing the window discards cookies and site data. It does not install packages, register a default browser or open the host's home directory. The container gets the parent Wayland socket and, if available, a GPU render node. Choose a node with `LUMEN_BROWSER_GPU=/dev/dri/renderD128` or omit GPU access with `LUMEN_BROWSER_GPU=none`. The default is `/dev/dri/renderD129`.

## Vertical tabs

The strip on the left shows site icons, with a document symbol while an icon is missing or unavailable. Pause over it to see the titles and Close buttons. Moving away retracts the list. Choose **Pin Tabs Open** or press **Ctrl+B** to keep the titles visible, then **Collapse Tabs** to return to automatic mode. A pinned list uses an overlay in narrow windows. The page stays in place during a temporary reveal.

Scroll over the strip or drag its scrollbar when the list overflows. Switching tabs brings the active tab back into view. The magnifier above the pin button opens **Search Tabs**. Type any part of the title or address, then click a match or use ↑ and ↓ followed by Enter. Escape cancels without switching pages.

| Command | Shortcut |
| --- | --- |
| Open a tab after this one | Ctrl+T |
| Next or previous tab | Ctrl+Tab or Ctrl+Shift+Tab |
| Search tabs in this window | Ctrl+Shift+A |
| Focus the tab list | Ctrl+Shift+L, then ↑ or ↓ |
| Move the current tab | Ctrl+Shift+↑ or Ctrl+Shift+↓ |
| Return to the page | Esc |
| Close tab or window | Ctrl+W or Ctrl+Shift+W |

[LMTabSidebar](../kit/LumenTabSidebar.h) owns the controls, hover delay, keyboard reveal and geometry. Browser owns the tab order and selection. Each tab keeps its own CEF browser and back/forward history. Tabs share the disposable session's cookies. Inactive pages stay alive and can consume memory and CPU.

## What the prototype measures

The GNUstep window, header, tab model, location, status and commands live in [main.m](main.m). [Engine.cc](Engine.cc) owns the CEF clients. It uses off-screen rendering and delivers BGRA pixels to an AppKit bitmap on the main thread. WebGL can use the GPU. Displaying the result still requires a CPU copy. The 10 ms message pump and full-frame image conversion are starting points for profiling. There is no X11 child window.

Run `./lumen browser-test` to build and exercise the browser. Setup fetches the checksummed [MDN WebM example](https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/video) once. The test itself uses a private headless compositor, no external network, a local HTTP fixture and the repository's apps page. It checks the native backend, renderer PID isolation and seccomp, video frame delivery, text and clipboard input, HTML selection menus, wheel scrolling, keyboard escape from a page, pointer navigation, renderer loss and reload, hover and pin behavior, site icon changes and fallback, tab switching and closing, scrolling and searching across 31 tabs, compact layout, rejection of a file URL and clean shutdown.

Check local package contents and dependencies with `browser/check-package local build/packages/lumenstep-shell_*.deb`. Use `release` for a regular build and `build/packages-sid/` for Sid.

The output reports the WebGL renderer, H.264 support and the media time and dropped-frame count at the 30th video callback. The short redraw sample counts AppKit drawing calls during CSS motion and video playback. It cannot measure monitor presentation, input latency or hardware video decoding. Inspect captures and logs in `build/browser/results/`.

## Limits

One window only. Tab dragging, in-page search and moving tabs to another window remain open. There is no profile management, permission UI, file transfer, password manager, extension support or session recovery. The client blocks new windows, file choosers, downloads and permission grants. It supports ordinary keyboard input and basic editing. IME composition, page accessibility, high-DPI rendering, audio and full browser shortcut coverage remain open. The test uses WebM because this build does not advertise H.264 playback. Confirm codec availability, sandbox behavior and a security update process before considering distribution.
