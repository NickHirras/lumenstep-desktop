# Controls Gallery (`Gallery.app`)

The Controls Gallery showcases LumenStep's GNUstep theme and [LumenKit](../kit/README.md) components side by side against stock GNUstep, including live Light/Dark switching, accent colors, contrast verification, form/reader/sheet workflows, drag & drop, and an interactive **Motion** spring inspector.

![Controls Gallery with the global View menu on native Wayland](../docs/screenshots/native-gallery.png)

## Pages

- **Overview, Buttons, Text input, Selection, Indicators, Data views, Containers, Panels:** Standard AppKit controls styled by `theme/Lumen.m` with `LMControlMotion` press/hover physics and squircle corner morphing.
- **Drag & drop:** Local file and UTF-8 text drop targets across native Wayland apps.
- **Forms, Reader, Sheets:** Live examples of `LMForm`, `LMReader`, and owner-bound `LMReview` confirmation sheets.
- **Colors:** Resolved semantic palette swatches and contrast ratios. Click any swatch to copy its hex value.
- **Motion:** Replay analytical `LMSpring` switch, release, pane, and sheet responses. Slow the plot to one-fifth speed or scrub the timeline directly.

| Dark · Cobalt | Light · Rose |
| --- | --- |
| ![Dark GNUstep controls](../docs/screenshots/controls-dark.png) | ![Light GNUstep controls](../docs/screenshots/controls-rose.png) |

## Running & Testing

```sh
./lumen        # Open Controls interactively (X11/XWayland)
./lumen build  # Build Lumen.theme and Gallery.app
./lumen test   # Run kit-test, theme probe, and Xvfb gallery checks
```

Use the bottom-left switch inside Controls to compare stock GNUstep and Lumen live.
