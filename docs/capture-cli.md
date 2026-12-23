# Capture from Terminal

Run `lumen-capture` inside the LumenStep session you want to capture. It uses the [panel capture service](hig/capture.md) and your screenshot and recording folders. It never changes the choices in the utility. Commands start without a delay or shutter sound. System audio, microphone and webcam are always off. Add `--pointer` to include the pointer or `--copy` to also copy the PNG image or MP4 file.

```sh
lumen-capture outputs
lumen-capture pick-color
lumen-capture screenshot --output eDP-1 --copy
lumen-capture screenshot --window LumenEditor --scroll --copy
lumen-capture screenshot --region 40 80 640 360
lumen-capture inspect --window LumenEditor --json
lumen-capture inspect --region 40,80,640,360 --copy
lumen-capture record --output eDP-1 --pointer --duration 15
lumen-capture status --json
```

Use the connector name from **outputs**. Each line gives the name followed by X, Y, width and height in logical desktop coordinates. Positions can be negative. With fractional scaling the saved image can have more pixels than logical units.

* **pick-color** opens the screen sampler. Click a point, or use the arrow keys and Enter. It prints a color such as `#1766D8` without saving a file or changing the clipboard. Escape or a secondary click cancels. JSON output contains `color` on success or `"cancelled": true` on cancellation.
* **inspect** analyzes a display (`--output NAME`), visible window (`--window ID`, matching `active`, stacking index, switcher ID, `app_id` or title) or rectangle (`--region X,Y,W,H` or `--region X Y WIDTH HEIGHT`) **100% locally offline** via `tesseract`, `zbarimg` and Pillow without saving files to `~/Pictures` or making network requests. Plain-text output prints recognized text, falling back to decoded code payloads and then `dominant_hex`. With `--json`, it outputs `{"text", "codes": [{"type", "data", "is_url"}], "smart_actions": [...], "dominant_hex", "width", "height"}`, where `smart_actions` lists up to three `0 ms` deterministic offline actions (`calendar_draft`, `mail_draft`, `table_editor`, `open_url`, `explain_error`). Add `--copy` to copy the extracted text (or first code payload, or `dominant_hex`) to the clipboard. Missing windows, disconnected outputs or invalid regions fail without falling back to the full desktop.
* **screenshot** saves a PNG. Without a target it includes all displays. Use `--window ID` (`active`, stacking index, switcher ID, `app_id` or title) to capture one visible window, and add `--scroll` with `--window ID` to scroll downward and stitch a tall window PNG (up to 16,000 pixels tall).
* **record** saves an MP4. On a single display you can omit the target. With several displays choose one using `--output NAME` or a rectangle inside one display using `--region X Y WIDTH HEIGHT`. Both dimensions must be at least two. `--duration` takes a positive number of seconds up to 86400. Omit it to record until stopped.
* **Pause and resume** an active recording with `lumen-capture pause` and `lumen-capture resume` (or the top-panel **Pause / Resume** button). Pausing freezes the elapsed clock and releases capture hardware until resumed, and stopping concatenates all segments losslessly into the same MP4 file.
* **Stop** an active or paused recording or `--scroll` screenshot with Ctrl+C in the invoking terminal, `lumen-capture stop` in another terminal, the panel's stop square or Print Screen. The terminal waits for finalization. Locking the session aborts an in-flight scrolling screenshot and stops recording.
* **status** reports `idle`, `dialog`, `picking`, `pending`, `countdown`, `capturing`, `scrolling`, `inspecting`, `recording`, `paused` or `saving`. A second capture fails if the seat is busy. Close the utility before starting a command.

A successful screenshot, recording or stop writes one absolute path to standard output. Diagnostics go to standard error. Use `--json` before or after a command to receive one JSON object with `path`, `state`, `outputs`, `text`/`codes`/`smart_actions`/`dominant_hex`/`width`/`height` (for `inspect`) or `error`. A saved file with a clipboard failure has both `path` and `error`. Exit status is 0 on success, 1 on a service or capture failure and 2 for invalid command syntax. Canceling a color pick exits with 130.

```sh
if image=$(lumen-capture screenshot --region 0 0 320 240); then
    printf 'Saved %s\n' "$image"
fi
```

## Session boundary

The client and shell use a local Unix socket inside the user's private `XDG_RUNTIME_DIR`, scoped to `WAYLAND_DISPLAY`. Both check the peer UID. Keep this socket private. Sandboxed applications should request capture through the desktop portal. Missing services, locked sessions, disconnected displays and unsupported regions fail without retrying on another display.

In a source checkout, `./lumen capture-test` exercises the CLI in the disposable headless Wayland session. The tests include keyboard stop, disconnect, lock, invalid targets, busy rejection, screenshot clipboard contents, MP4 dimensions and the absence of audio tracks.
