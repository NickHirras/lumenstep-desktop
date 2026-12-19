# GNUstep Wayland Backend Patches

The `wayland/` directory builds LumenStep's patched GNUstep Back 0.32.0 Wayland backend (`libgnustep-wayland`), enabling native Wayland windows, KDE AppMenu global menus, clipboard sharing, scroll physics, and drag-and-drop without XWayland.

![Controls Gallery running directly on Weston with native Wayland](../docs/screenshots/wayland.png)

## Components

- **`backend.patch`:** Native Wayland window lifecycle, independent keyboard focus, XKB key & Caps Lock (`XKB_MOD_NAME_CAPS`) mapping, compositor SSD/CSD decoration negotiation, KDE AppMenu export, and layer-shell integration for `LumenShell` and `LumenGreeter`.
- **`scroll.patch`:** Binds `wl_seat` v8 where available, converts `axis_value120` / `axis_discrete` / surface deltas into single-frame AppKit scroll events, and supports HIG touchpad flick decay with immediate cancellation and Reduce Motion respect.
- **`WaylandPasteboard.m`:** Pasteboard bridge inside the session's `gpbs` process for UTF-8 text clipboard sync.

## Testing

```sh
./lumen wayland-test    # Replays scroll/touchpad/flick frames and launches Gallery under Weston
./lumen drag-test       # Exercises native Wayland drag-and-drop between GNUstep and GTK
```

Both tests run completely offline inside isolated Podman containers with virtual displays.
