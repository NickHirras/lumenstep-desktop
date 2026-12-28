# LumenStep Wayland Backend (`libgnustep-wayland`)

The `wayland/` directory maintains LumenStep's owned Wayland/Cairo backend sources (`wayland/src/`) compiled against checksum-verified GNUstep Back 0.32.0 and Debian's `libgnustep-gui` ABI. It installs privately under `/usr/lib/lumenstep/local/lib/GNUstep/Bundles/libgnustep-wayland-032.bundle` alongside `/usr/lib/lumenstep/opt/lumen/gpbs`, enabling native Wayland windows, KDE AppMenu global menus, layer-shell surfaces, clipboard sharing, scroll physics, and drag-and-drop without XWayland.

![Controls Gallery running directly on Weston with native Wayland](../docs/screenshots/wayland.png)

## Keyboard input and seats

The backend uses the XKB compose table for the current character locale. Focus and keymap changes cancel composition. Escape and Backspace cancel a pending sequence without dismissing the overlay or deleting earlier text.

A focused responder can implement `- (BOOL)lumenWantsPhysicalKeys` to receive individual key presses and releases, including modifiers and dead keys. The key code is the Linux input code plus 8. Non-printing keys may have empty characters. The responder owns key repeat and composition until focus leaves it. [Virtual Machines](../virtual-machines/) uses this for the guest screen alongside `LMWindowSetInhibitsShortcuts` (`keyboard-shortcuts-inhibit-unstable-v1`), which asks the compositor to forward desktop shortcuts such as `Alt+Tab` and `Super` to the focused toplevel while captured. Handle the advertised release and full-screen shortcuts before forwarding input. Hardware media/brightness keys and VT switches stay with the host.

[TextInput.inc](TextInput.inc) enables Wayland text-input-v3 for opted-in shell search views. Provisional text stays in the view until the compositor sends a complete batch. The client provides the search field rectangle and does not send surrounding text. This integration does not cover general AppKit editors, secure fields or editing inside a preedit string.

[WaylandSeat.h](WaylandSeat.h) selects the first advertised seat by default. If the compositor publishes several seats, set `LUMEN_WAYLAND_SEAT` before starting both GNUstep apps and `gpbs`. Use the name from `wl_seat.name`, which can differ from the login seat. An absent name leaves input and clipboard integration unavailable. Unset the variable and restart the session to recover. This selects a seat for GNUstep clients only.

For simultaneous users, give each session its own pasteboard service and user environment. A single shell still has one focus and one selected seat. The seat name controls routing and does not provide a security boundary. Run `bash desktop/clipboard-test` with a freshly built desktop image to check both default and explicit seat selection against the headless compositor.

## Components

- **`wayland/src/`:** Owned Wayland server and Cairo SHM surface sources (`WaylandServer*.[hm]`, `WaylandCairoShmSurface.[hm]`) implementing native window lifecycle, independent keyboard focus, XKB key & Caps Lock (`XKB_MOD_NAME_CAPS`) mapping, key repeat, `xdg-decoration` SSD/CSD negotiation, `xdg-activation-v1`, Open Beside (`lumen-beside`), KDE AppMenu export, `wlr-layer-shell-unstable-v1` integration with integer buffer scaling for `LumenShell` and `LumenGreeter`, and `wl_seat` v8 normalized wheel/touchpad scroll events with closed-form Android/Chromium spline coasting, flywheel boosting, output-refresh pacing and Reduce Motion support.
- **`LumenWindowDidLeaveScreens`:** A notification with the `NSWindow` as its object, posted once the compositor has taken a toplevel's surface off its last output: the window is minimized or rolled up, on a workspace that is not on show, or its screens are turned off or gone. The header's Minimize and the dock ask the compositor, so AppKit's own miniaturize notifications never fire here. A window moving between two screens is not reported. Use it to stop what nobody can see, as LumenKit's [camera](../kit/LumenCamera.h) does. wlroots 0.18 says nothing to a surface whose window it hides, so the session's private build carries a [scene patch](../desktop/scene-hidden.patch) that does: a backport of what wlroots does from 0.20.0, with the commits named at its head. Under another compositor the notification may never come. A window behind another is rarely reported: only when what covers all of it declares itself opaque, which LumenStep's own app surfaces do not.
- **`WaylandDrag.inc`, `DesktopLayers.inc`, `Activation.inc`, `Beside.inc`, `ShortcutsInhibit.inc`:** Modular Wayland protocol extensions included by `WaylandServer.m`.
- **`clip.patch`:** Minimal Cairo `CairoGState.m` clip adjustment applied during the backend build.
- **`LumenGlyphs.m`, `glyphs.patch`:** Color emoji, characters above U+FFFF and symbols the font lacks, such as `✓` and `★` in Google Sans Flex, for every native text view. GNUstep passes the backend one 16-bit character per glyph and shows `?` for the rest. It looks for another font first, but misses some, depending on what it looked up before. The backend instead finds each grapheme cluster with libunistring, shapes it with HarfBuzz and gives it one glyph, so skin tones, joined emoji, flags and keycaps stay whole. A character the font lacks is drawn from a font fontconfig finds for it. Other text keeps GNUstep's glyph generator. Color glyphs have no vector outline, so bezier paths leave a gap for them.
- **`WaylandPasteboard.m`:** Pasteboard bridge compiled into LumenStep's private `gpbs` process for UTF-8 text clipboard sync via `wlr-data-control-unstable-v1`.

## Testing

```sh
./lumen wayland-test    # Replays scroll/touchpad/flick frames, checks emoji and borrowed symbols, and launches Gallery under Weston
./lumen drag-test       # Exercises native Wayland drag-and-drop between GNUstep and GTK
```

Both tests run completely offline inside isolated Podman containers with virtual displays.
