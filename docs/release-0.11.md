## LumenStep 0.11

- **Desktop Widgets** sit recessed in the wallpaper so they stay distinct from open windows. Press **Super+W** for Quick Peek, right-click the wallpaper for **Browse Widgets…**, drag folders, notes, calendars and contacts onto the desktop (or choose **File → Keep on Desktop**), control **Now Playing** and a **Paired Phone**, or describe a custom widget in **Create My Widget** (**Super+Shift+W**).
- **Lumen** is a new desktop console in **All Apps** and Terminal. Check system status, troubleshoot problems, save window layouts as scenes and plan desktop changes in plain English, with a review before anything is applied. These tools need no AI account. Connect a provider to chat, compare replies or work with a team of agents. SSH logins now open with a short machine summary.
- **Recorder** is a new app for voice memos and meetings. It transcribes on your device, and selecting a line of the transcript plays that moment.
- **Live Captions** (**Super+Shift+C**) show on-device captions for system audio or your microphone. They are off by default.
- **Power** adds separate rules for battery and plugged-in use, Stay Awake, automatic Battery Saver and an 80% charge limit on supported laptops.
- **Assistant** adapts starter prompts to attached context and folders, asks inline clarifying questions when blocked, attaches one-click chips to open created drafts and files, previews widgets and uses your own MCP servers. With Desktop MCP turned on, agents can also work with Preview, Reader, Listen, Watch, Recorder and ProjectCenter. Selection edits in **Actions** now show the changes inline for review.
- **Files and printing** gain archive browsing, creation and extraction, attached drives with an eject button, and a shared Print sheet (**Ctrl+P**) with preview and Save as PDF.
- **Screen recording and sound** add automatic microphone gain for clear narration across hour-long recordings, plus a 0–150% microphone input boost and speech-gated **Auto-level** calibration in **Media Controls** and **System Settings → Sound**.
- **Everyday improvements** include Focus sessions from the clock, actions for files dropped from a paired phone, Terminal tabs and splits that survive closing the window, image paste into terminal programs and a fix for Watch hanging when you switch channels.

### Before you upgrade

- The full desktop now installs **lumenstep-boot**, which applies the LumenStep theme to GRUB and Plymouth for the whole machine and rebuilds the initramfs. Let APT finish before restarting. [Change the splash or read the details](https://github.com/NickHirras/lumenstep-desktop/blob/main/login/README.md#startup-and-shutdown).
- The AppKit shell is now the default. [You can switch your account back to GTK](https://github.com/NickHirras/lumenstep-desktop/blob/main/login/README.md#choosing-the-shell).
- If Clipboard History is on, it now carries over across logins and reboots. Turn off **System Settings → Clipboard → Keep history across logins** to keep it in memory only.

On Debian 13 with the signed repository configured, run `sudo apt update && sudo apt full-upgrade`, then sign out and back in. For a new installation, visit [lumenstep.org](https://lumenstep.org/).
