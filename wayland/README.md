# LumenStep Wayland Backend (`libgnustep-wayland`)

The `wayland/` directory maintains LumenStep's owned Wayland/Cairo backend sources (`wayland/src/`) compiled against checksum-verified GNUstep Back 0.32.0 and Debian's `libgnustep-gui` ABI. It installs privately under `/usr/lib/lumenstep/local/lib/GNUstep/Bundles/libgnustep-wayland-032.bundle` alongside `/usr/lib/lumenstep/opt/lumen/gpbs`, enabling native Wayland windows, KDE AppMenu global menus, layer-shell surfaces, clipboard sharing, scroll physics, and drag-and-drop without XWayland.

![Controls Gallery running directly on Weston with native Wayland](../docs/screenshots/wayland.png)

## Drawing

Native apps and the shell draw on the CPU with Cairo into a picture of their own, and hand the compositor shared-memory buffers. The compositor is the part that uses the graphics card. The backend keeps what each side does for a frame small:

- **Only what changed.** AppKit flushes one rectangle around everything it drew, which is often most of the window: a letter typed at the top and a count at the bottom. [WaylandCairoShmSurface.m](src/Source/cairo/WaylandCairoShmSurface.m) compares that rectangle with the buffer the compositor has, copies the pixels that differ and reports them as damage in buffer pixels. The damage is at most 16 rectangles that follow the changed places, so ten figures across a table are not ten whole rows. The compositor repaints the bounds of all damage once a frame has more than about 20. A view that drew what was already there sends nothing. A buffer the compositor still reads is left alone and remembers what it missed.
- **One commit for each frame shown.** [Frames.inc](Frames.inc) asks the compositor to say when it has shown a commit. Until it does, drawing stays in the window's own picture and goes out as one commit when the answer comes. What answers the compositor, a new size or a window's first picture, is not held back. A window nobody can see gets no answer, and is sent a picture a few times a second instead (`FRAME_LATE`), so it is close to current when it comes back.
- **Motion at the display's pace.** `-[GSDisplayServer lumenRedraw:atFrameOfWindow:]` marks a view for display when its window's last frame has been shown. LumenKit's `LMRequestFrame` uses it, so every animation steps at the refresh rate of its screen, whatever that is, and slows to a few steps a second out of sight. It answers `NO` for a window that is not on a screen, and the caller keeps its own timer. `-lumenAwaitsFrameOfWindow:` says whether the last commit is still to be shown: `LMRedrawAtFrame` draws a view with new content at once when it is not, and at the frame when it is, so a film that an app draws itself costs one draw for each frame shown.
- **What a window hides.** A toplevel that AppKit calls opaque tells the compositor so, all but the corners the compositor rounds, and the compositor then neither draws nor repaints what is behind it. The pixels are read first: a window that lets anything through says nothing, whatever AppKit was told.
- **The display's scale.** A window is drawn at the whole-number scale of the densest screen it is on and says so with `wl_surface.set_buffer_scale` ([Scale.inc](Scale.inc)), so text and icons are sharp on a dense display where the compositor used to enlarge them. It starts at the densest screen connected, since AppKit draws before the compositor says where the window is, and follows the screens it enters and leaves. Sizes stay in the same units at any scale: only the buffer grows. Very large windows are capped (`WLLimitScale`). Images that AppKit caches offscreen stay at one pixel to a unit.
- **Text where it was laid out.** The layout measures with the font at one pixel to a unit, where an advance is a whole number of pixels. At a larger scale Cairo hints the font again, and text that followed the new advances drifted until the next run of glyphs began. `LumenShowText` in [LumenGlyphs.m](src/Source/cairo/LumenGlyphs.m) places every glyph by the layout's advances.
- **Moving pictures.** `-[GSDisplayServer lumenShowPicture:size:bytesPerRow:serial:in:clippedTo:ofWindow:]` ([Pictures.inc](Pictures.inc)) shows a film's frame on a surface of its own under the window, as the decoder made it, and the compositor scales it to its place with `wp_viewporter`. The window leaves that part of itself clear and is not redrawn for a frame. The surface is a synchronized subsurface, so a hole and the picture under it move in one commit, and pictures are paced like the window's own drawing. Apps use it through LumenKit's [LumenPicture.h](../kit/LumenPicture.h), as [Watch](../tv/) does. It answers `NO` where the compositor lacks subsurfaces or viewports, and for a picture that would reach a rounded corner of the window, because the compositor rounds the window and not what is under it: the app then draws the frame itself. The frames are shared-memory buffers. Handing over the decoder's own GPU buffers (`linux-dmabuf`) is not done.

Frame requests and queued drawing run just after AppKit updates windows in the default, modal and event tracking modes. A single run loop request covers all three modes, so idle modes do not accumulate expired timers. Losing the surface role cancels both kinds of request for that window.

A window that another covers whole now leaves its screens, since the one on top says it is opaque: its frames stop and `LumenWindowDidLeaveScreens` is posted, as for a minimized window.

## Pens and touch canvases

For a native drawing app, set `LUMEN_PEN=1` before creating the application.
[WaylandPen.inc](WaylandPen.inc) subscribes to tablet-v2 on the selected seat.
Other apps keep compositor pointer emulation. Without tablet-v2 the app should
still handle ordinary mouse input. No application opens an input device.

A canvas implements the following selectors. Hit testing finds the actual view
under the tip. A regular control receives a mouse click instead. The
cursor and button methods are optional.

```objc
- (BOOL)lumenAcceptsPen;
- (BOOL)lumenDrawsPenCursor;
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)pressure
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time;
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)windowPoint;
- (void)lumenPenSideButton:(NSInteger)button pressed:(BOOL)pressed;
```

Use `[self convertPoint:windowPoint fromView:nil]`. Each tablet frame gathers
the changed axes before dispatch. Pressure is 0–1, or 1 during contact if the
device lacks pressure. Tilt is in protocol degrees and time in seconds on the
Wayland event clock. `lumenPenButton:` names a temporary tool and not a button: 1 selects and 2
erases. The compositor never says which side button was pressed. It sends the
click that **Input Devices → Stylus** gave the button, a secondary click as
`BTN_STYLUS2` and a middle click as `BTN_STYLUS`, and nothing for a disabled
one. A secondary click selects. A middle click erases, unless no button is
set to **Erase** and one is set to **Middle click**. `lumenPenSideButton:`
is for a view that shows the buttons themselves, as the Stylus page does:
1 is the lower button and 2 the upper, worked out from the settings, so two
buttons set to the same click arrive together. Expect
`enter`, `hover`, `down`, `move`, `up` and `leave`. A `cancel` during contact
ends both the stroke and proximity without committing. Release any temporary
tool on cancellation or departure.

Return `YES` from `lumenDrawsPenCursor` when the view draws a transient tip
preview. The backend hides the tablet cursor over that view and keeps it
hidden through captured contact, even across a control. On lift it checks
the view beneath the tip again. Clear the preview on contact, departure
and cancellation. Controls and other views retain a themed arrow. Each
tablet tool has its own cursor surface and uses its latest proximity-in
serial. On labwc the pen and mouse share one seat cursor, so the backend
restores the focused mouse image when the pen leaves. A canvas should
never call `[NSCursor hide]` to handle the pen.

A view that returns YES from `lumenAcceptsMultiTouch` receives
`lumenTouchDown:point:time:`, `lumenTouchMoved:point:time:`,
`lumenTouchUp:point:time:` and `lumenTouchCancelled`. The first argument is
an integer finger ID. Unlike the pen callbacks, touch points are already
local to that view. Each finger stays with the original target until lift
or cancellation. See the [pen HIG](../docs/hig/pen.md) and the
[tablet protocol test](pen-test.inc). With Notes and the desktop built,
`bash notes/pen-test` drives the app under headless labwc with a synthetic
tablet and touchscreen. It checks rendered widths, saved pressure and Undo.

## Keyboard input and seats

The backend uses the XKB compose table for the current character locale. Focus and keymap changes cancel composition. Escape and Backspace cancel a pending sequence without dismissing the overlay or deleting earlier text.

A focused responder can implement `- (BOOL)lumenWantsPhysicalKeys` to receive individual key presses and releases, including modifiers and dead keys. The key code is the Linux input code plus 8. Non-printing keys may have empty characters. The responder owns key repeat and composition until focus leaves it. [Virtual Machines](../virtual-machines/) uses this for the guest screen alongside `LMWindowSetInhibitsShortcuts` (`keyboard-shortcuts-inhibit-unstable-v1`), which asks the compositor to forward desktop shortcuts such as `Alt+Tab` and `Super` to the focused toplevel while captured. Handle the advertised release and full-screen shortcuts before forwarding input. Hardware media/brightness keys and VT switches stay with the host.

[TextInput.inc](TextInput.inc) enables Wayland text-input-v3 for opted-in shell search views. Provisional text stays in the view until the compositor sends a complete batch. Shell search sends the search field rectangle. AppKit editors report the input purpose and caret rectangle. Ordinary editors advertise empty context and confirm only the latest verified input-method insertion. Existing text, selections and hardware typing never leave the editor. Swipe undo checks the exact insertion, caret, focus and serial again before deleting it. Selection or text changes revoke the confirmation. Secure fields send their input purpose and geometry only.

[WaylandSeat.h](WaylandSeat.h) selects the first advertised seat by default. If the compositor publishes several seats, set `LUMEN_WAYLAND_SEAT` before starting both GNUstep apps and `gpbs`. Use the name from `wl_seat.name`, which can differ from the login seat. An absent name leaves input and clipboard integration unavailable. Unset the variable and restart the session to recover. This selects a seat for GNUstep clients only.

For simultaneous users, give each session its own pasteboard service and user environment. A single shell still has one focus and one selected seat. The seat name controls routing and does not provide a security boundary. Run `bash desktop/clipboard-test` with a freshly built desktop image to check both default and explicit seat selection against the headless compositor.

## Components

- **`wayland/src/`:** Owned Wayland server and Cairo SHM surface sources (`WaylandServer*.[hm]`, `WaylandCairoShmSurface.[hm]`) implementing native window lifecycle, independent keyboard focus, XKB key & Caps Lock (`XKB_MOD_NAME_CAPS`) mapping, key repeat, `xdg-decoration` SSD/CSD negotiation, `xdg-activation-v1`, Open Beside (`lumen-beside`), KDE AppMenu export, `wlr-layer-shell-unstable-v1` integration with integer buffer scaling for `LumenShell` and `LumenGreeter`, and `wl_seat` v8 normalized wheel/touchpad scroll events with closed-form Android/Chromium spline coasting, flywheel boosting, output-refresh pacing and Reduce Motion support.
- **`LumenWindowDidLeaveScreens`:** A notification with the `NSWindow` as its object, posted once the compositor has taken a toplevel's surface off its last output: the window is minimized or rolled up, on a workspace that is not on show, or its screens are turned off or gone. The header's Minimize and the dock ask the compositor, so AppKit's own miniaturize notifications never fire here. A window moving between two screens is not reported. Use it to stop what nobody can see, as LumenKit's [camera](../kit/LumenCamera.h) does. wlroots 0.18 says nothing to a surface whose window it hides, so the session's private build carries a [scene patch](../desktop/scene-hidden.patch) that does: a backport of what wlroots does from 0.20.0, with the commits named at its head. Under another compositor the notification may never come. A window behind another is reported when what covers all of it declares itself opaque, as LumenStep's own opaque windows do: see [Drawing](#drawing).
- **`LumenWindowDidEnterScreens`:** The other side of it, posted when a toplevel that is on no output gets one: when it is first shown, and when it comes back from being minimized, covered or on another workspace. Use it to bring up to date what was left to rest, as the chat list of [LMTabSidebar](../kit/LumenTabSidebar.h) does with its times.
- **`WaylandDrag.inc`, `DesktopLayers.inc`, `Activation.inc`, `Beside.inc`, `ShortcutsInhibit.inc`, `Frames.inc`, `Scale.inc`, `Pictures.inc`:** Modular Wayland protocol extensions included by `WaylandServer.m`. The last three are described under [Drawing](#drawing).
- **`clip.patch`:** Minimal Cairo `CairoGState.m` clip adjustment applied during the backend build.
- **`LumenGlyphs.m`, `glyphs.patch`:** Color emoji, characters above U+FFFF and symbols the font lacks, such as `✓` and `★` in Google Sans Flex, for every native text view. GNUstep passes the backend one 16-bit character per glyph and shows `?` for the rest. It looks for another font first, but misses some, depending on what it looked up before. The backend instead finds each grapheme cluster with libunistring, shapes it with HarfBuzz and gives it one glyph, so skin tones, joined emoji, flags and keycaps stay whole. A character the font lacks is drawn from a font fontconfig finds for it. Other text keeps GNUstep's glyph generator. Color glyphs have no vector outline, so bezier paths leave a gap for them.
- **`WaylandPasteboard.m`:** Pasteboard bridge compiled into LumenStep's private `gpbs` process for UTF-8 text clipboard sync via `wlr-data-control-unstable-v1`.

## Testing

```sh
./lumen wayland-test    # Replays scroll/touchpad/flick frames, checks what a window sends for a frame, emoji and borrowed symbols, and launches Gallery under Weston
./lumen drag-test       # Exercises native Wayland drag-and-drop between GNUstep and GTK
```

Both tests run completely offline inside isolated Podman containers with virtual displays.

[frame-test.m](frame-test.m) runs the backend's surface against a stand-in compositor that keeps every commit: its pixels, damage, scale, opaque region and frame request, with a compositor that gives buffers back at once and one that reads from them. It covers a part redrawn, two marks side by side, hundreds of marks at random places, a redraw that changes nothing, one commit for each frame, a window out of sight, a view that moves, twice the scale, what counts as opaque, and a moving picture's place, pace, clipping, corners and end. [glyphs-test.m](glyphs-test.m) checks that the fortieth letter of a line drawn at twice the scale is where the layout put it.
