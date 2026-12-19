# LumenStep Browser

Open **All Apps → Internet → Browser (LumenStep)** on Wayland, or run `lumen-browser` with an optional HTTP or HTTPS URL. Browser uses the desktop's existing compositor, clipboard, global menu and window controls. Opening another link brings the running window forward and adds a tab. A launch without a link focuses the existing window. The desktop entry offers HTTP and HTTPS handling without setting a default.

![LumenStep Browser with vertical tab sidebar and wavy load progress](../docs/screenshots/tour/browser.webp)

Browser uses the unified 48-unit header (`width - 164` trailing reservation), the shared `LMVerticalPillMark` active-tab travel indicator, vector-icon `LMBarButton` navigation tools, `LMBarField` live dark-mode address bar sync, and a wavy `LMProgress` seam loading bar.

Use **Ctrl+L** to enter an address, **F6** to move between the page and address field, **Alt+Left/Right** for history, **Ctrl+R** to reload, **Esc** to cancel and **Ctrl+W** to close. Bare host names use HTTPS.

## Installation and profile

The optional `lumenstep-browser` package is part of [local developer builds](../login/README.md#local-developer-upgrades) on Debian amd64. Run `./lumen local-packages` then `./lumen local-install --extra browser --apply` for the first installation. Subsequent local upgrades include Browser automatically. The app bundles CEF and uses Chromium's user namespace sandbox. It needs working unprivileged user namespaces. No build tools or containers run when you open the installed app.

Browser keeps site storage, persistent cookies and Chromium profile data in `$XDG_DATA_HOME/lumenstep/browser` (normally `~/.local/share/lumenstep/browser`). Your desktop keyring may prompt for access. Closing the app ends the tab session. The old nested prototype used a disposable profile, so there is nothing to import. Its obsolete build cache at `~/.cache/lumenstep/browser` is separate from the new profile.

**Experimental software.** The browser process now runs with your account's permissions. The pinned CEF version only changes when the project updates it and you install a new build. Debian Chromium updates do not patch this copy. Use a maintained browser for sensitive work. Published packages and the offline preview omit Browser.

## Development

On an installed LumenStep runtime, `./lumen browser` builds in rootless Podman and runs the result directly on Wayland with the same profile. Quit the installed copy before trying changes. The first build downloads the [CEF Linux x86-64 minimal distribution](https://cef-builds.spotifycdn.com/index.html#linux64), verifies its SHA-256 and builds the wrapper with six jobs. Allow about 2 GB under `build/browser/` plus container images and packages. Run `bash desktop/run build` to refresh the build image after backend or theme changes.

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

[LMTabSidebar](../kit/LumenTabSidebar.h) owns the controls, hover delay, keyboard reveal and geometry. Browser owns the tab order and selection. Each tab keeps its own CEF browser and back/forward history. Tabs share the profile's cookies. Inactive pages stay alive and can consume memory and CPU.

## Implementation and tests

The GNUstep window, header, wavy page-load indicator, tab model, location, status and commands live in [main.m](main.m). [Engine.cc](Engine.cc) owns the CEF clients. It uses off-screen rendering and delivers BGRA pixels to an AppKit bitmap on the main thread. WebGL can use the GPU. Displaying the result still requires a CPU copy. The 10 ms message pump and full-frame image conversion are starting points for profiling. There is no X11 child window.

Run `./lumen browser-test` to build and exercise the browser. Setup fetches the checksummed [MDN WebM example](https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/video) once. The test itself uses a private headless compositor, no external network, a local HTTP fixture and the repository's apps page. It checks the native backend, renderer PID isolation and seccomp, video frame delivery, text and clipboard input, HTML selection menus, wheel scrolling, keyboard escape from a page, pointer navigation, renderer loss and reload, hover and pin behavior, site icon changes and fallback, tab switching and closing, scrolling and searching across 31 tabs, compact layout, rejection of a file URL and clean shutdown. It restarts with the disposable test profile to verify site storage and cookies, then checks a new-window link and an external URL in the same native window.

Check local package contents and dependencies with `browser/check-package build/packages` or `browser/check-package build/packages-sid`.

The output reports the WebGL renderer, H.264 support and the media time and dropped-frame count at the 30th video callback. The short redraw sample counts AppKit drawing calls during CSS motion and video playback. It cannot measure monitor presentation, input latency or hardware video decoding. Inspect captures and logs in `build/browser/results/`.

## Limits

One window only. Tab dragging, in-page search and moving tabs to another window remain open. There is no profile management, permission UI, file transfer, password manager, extension support or session recovery. User-initiated links requesting new windows open as independent tabs. Scripted popups, file choosers, downloads and permission grants are blocked. It supports ordinary keyboard input and basic editing. IME composition, page accessibility, high-DPI rendering, audio and full browser shortcut coverage remain open. The test uses WebM because this build does not advertise H.264 playback. Confirm codec availability, sandbox behavior and a security update process before considering distribution.
