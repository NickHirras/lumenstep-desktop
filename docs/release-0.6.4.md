## LumenStep 0.6.4

- **Native LumenStep Editor.** Replaces legacy TextEdit across the desktop, dock, Files and Debian packages with a native GNUstep editor (`lumen-editor`) for plain text, source code and Markdown featuring indexed text, tabbed documents, spell checking, automatic tab recovery and safe saves.
- **Play video and audio in Quick Look.** Select a video or audio file in Files and press **Space** for in-window playback via GStreamer (MP4, MKV, WebM, MOV, MP3, M4A, FLAC, OGG, WAV and more), with play/pause (**P**), scrubbing, volume/mute (**M**) and embedded cover art.
- **Media Controls popover and webcam switching.** Click the speaker icon in the top panel to switch default output, microphone and V4L2 webcam devices and adjust output and input levels and mute independently. Webcam selection persists across System Settings, Screenshot & Recording picture-in-picture and Camera.
- **Laptop media and function keys with Wayland OSD.** Hardware volume, output/mic mute, display brightness, keyboard backlight, MPRIS2 media playback, display settings and screen lock keys now work directly in the compositor with a themed frosted-glass OSD pill (hold **Shift** for 1% volume or brightness steps).
- **Unresponsive window detection and Force Quit.** Hung Wayland and XWayland windows are dimmed with a **Not Responding** indicator and a frosted-glass **Wait / Force Quit** overlay that auto-dismisses if the app recovers. Window menus also gain **Force Quit**, and Activity Monitor adds **Quit** and **Force Quit** controls.
- **Consistent window controls and higher display scaling.** GTK and Chromium applications now receive left-side traffic-light window controls (`close,minimize,maximize:`), global menu bar titles drop leading indicator padding, and System Settings → Displays adds scaling presets up to 300% (225%, 250%, 275%, 300%).
- **Lighter default desktop.** Removes FeatherPad and Mousepad from the default dock and `lumenstep-desktop` dependencies.

## Upgrade

With the signed LumenStep repository configured, run

```bash
sudo apt update && sudo apt full-upgrade
```

Use `full-upgrade` so APT can install `lumenstep-editor` in place of `lumenstep-textedit` and pull in the GStreamer dependencies for Files Quick Look. Save your work and sign out and back in (or reboot) to load the updated compositor, shell and applications. For a fresh Debian 13 amd64 installation, see [lumenstep.org](https://lumenstep.org/).
