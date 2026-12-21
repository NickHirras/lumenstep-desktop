## LumenStep 0.8.1

- **Real-time streaming Voice Dictation and Vulkan Whisper acceleration.** **On-Device Voice Dictation** (`Alt+D` / `Super+D`, **System Settings → Input Devices → Dictation**) now ships a Vulkan-accelerated `whisper-cli` and `lumen-whisper-stream` engine (`whisper.cpp` 1.9.6) with SHA-256 verified quantized GGML models, silence-energy gating, live partial phrase previews, retroactive self-correction cleanup, and preserved dotted abbreviations across both GTK and AppKit shells.
- **Persistent display arrangements and per-monitor scaling across hotplug and docks.** Confirmed layouts, resolutions, refresh rates, rotations, and per-display scale factors in **System Settings → Displays** are remembered by EDID monitor identity across logins, cable hotplugs, and docks—automatically restoring displaced windows to reconnected monitors unless manually moved.
- **Media Controls speaker tour, output chimes, and UVC IR camera filtering.** **Sound & Media** and the top-panel **Media Controls** popover refine device row rendering, add left/right speaker identification voices and output feedback chimes, and automatically filter infrared authentication sensors out of webcam selectors in Settings, **Camera**, and **Print Screen → Record**.
- **Streamlined build, packaging, and release architecture.** Container builds consolidate Debian toolchains into content-addressed cached layers with parallel first-party compilation and parallel `dpkg-deb` compression, while releases reuse verified `main` build bundles and deploy website updates directly.

[Explore the apps](https://lumenstep.org/apps/) · [Watch the desktop tour](https://lumenstep.org/video/)

With the signed repository configured, run `sudo apt update && sudo apt full-upgrade`, then sign out and back in. For a new installation, see [lumenstep.org](https://lumenstep.org/).
