# PikoPixel with Lumen

Runs the unmodified GNUstep target of [PikoPixel 1.0 BETA10c](https://twilightedge.com/mac/pikopixel/) with the Lumen GNUstep theme, in-window menus, and a grid-free pixel-art canvas. The launcher verifies the upstream archive's SHA-256 checksum on first build and stores extracted source under `build/piko/source`.

![PikoPixel editing Afterglow with the Lumen GNUstep theme](../docs/screenshots/pikopixel.png)

## Usage & Testing

```sh
./lumen piko-demo   # Edit the sample Afterglow landscape
./lumen piko        # Launch PikoPixel normally
./lumen piko-test   # Headless Xvfb verification (draw stroke, undo, theme check)
```

Save documents under `/Documents` inside the container to persist files in the workspace. Networking is disabled at runtime. PikoPixel retains its own floating palettes, tool icons, and canvas drawing.
