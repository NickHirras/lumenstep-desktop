## LumenStep 0.10

LumenStep now ships for **Debian 13 (Trixie) on amd64 and arm64**. Debian Sid support ended with 0.9.0-2. This release retires the Sid APT repository.

- **Assistant** replaces the local Gemma integration. Press **Super+A** to open your conversation, choose a model and reasoning effort, and copy text across replies. Responses support Markdown. Review your provider in **System Settings → Actions & AI** before sending content to an online service.
- **Printers** in System Settings lets you manage printers and queues. Follow print jobs in Activities.
- **Screenshots & Recording** can capture a scrolling window in one image. Long recordings also benefit from audio and reliability fixes.
- **Microphone controls** let you adjust input gain from 0% to 150% or use Auto-level to adjust gain during speech.
- **Dictation and accessibility** improvements include more reliable text insertion in native apps, keyboard access to split-button menus and screen reader announcements for menu items.
- **Session startup and Wi-Fi popover reliability (0.10.0-2)** isolates desktop, greeter, and `lumen-mcp` entrypoints on Debian's `/usr/bin/python3` when user Python managers (such as `mise`, `pyenv`, or `conda`) appear first on `PATH`, and fixes a GTK **Network** popover crash during Wi-Fi connection attempts along with retry password prompt focus and 320-unit error wrapping.

For a new installation, visit [lumenstep.org](https://lumenstep.org/). On Debian 13 with the signed repository configured, run `sudo apt update && sudo apt full-upgrade`, then sign out and back in.
