## LumenStep 0.11

- **Desktop Widgets** put live cards on the wallpaper, set into it so they stay distinct from open windows. Press **Super+W** for Quick Peek, or right-click the wallpaper and choose **Browse Widgets…**. Drag folders, notes, calendars and contacts from Files to keep them on the desktop, control **Now Playing** and a **Paired Phone**, or describe a widget in **Create My Widget** (**Super+Shift+W**).
- **Lumen** is a new desktop console in **All Apps** and Terminal. Check system status, troubleshoot problems, save window layouts as scenes and plan desktop changes in plain English, with a review before anything is applied. These tools need no AI account. Connect a provider to chat, compare replies or work with a team of agents. SSH logins now open with a greeting that shows machine stats and pending repairs.
- **Recorder** is a new app for voice memos and meetings. It transcribes on your device, and selecting a line of the transcript plays that moment.
- **Live Captions** (**Super+Shift+C**) show on-device captions for system audio or your microphone. They are off by default.
- **Power** adds separate rules for battery and plugged-in use, **Stay Awake** with a timer, automatic Battery Saver and an 80% charge limit on supported laptops. Running agents, Live Activities and SSH logins on AC power hold off sleep by default. At 5% battery, LumenStep locks and suspends. Use `/power` in Lumen for live readings.
- **Assistant** suggests prompts based on your attachments and folders, asks clarifying questions, opens the files and drafts it creates in one click, previews widgets and uses your own MCP servers. With Desktop MCP turned on, agents can also work with Preview, Reader, Listen, Watch, Recorder and ProjectCenter. Selection edits in **Actions** now show the changes inline for review.
- **Files and printing** gain archive browsing, creation and extraction, attached drives with an eject button, and a shared Print sheet (**Ctrl+P**) with preview and Save as PDF.
- **Everyday improvements** include Focus sessions from the clock, actions for files dropped from a paired phone, Terminal tabs and splits that survive closing the window, image paste into terminal programs and a fix for Watch hanging when you switch channels.

### Before you upgrade

- The full desktop now installs **lumenstep-boot**, which applies the LumenStep theme to GRUB and Plymouth for the whole machine and rebuilds the initramfs. Let APT finish before restarting. [Change the splash or read the details](https://github.com/NickHirras/lumenstep-desktop/blob/main/login/README.md#startup-and-shutdown).
- The AppKit shell is now the default. [You can switch your account back to GTK](https://github.com/NickHirras/lumenstep-desktop/blob/main/login/README.md#choosing-the-shell).
- If Clipboard History is on, it now carries over across logins and reboots. Turn off **System Settings → Clipboard → Keep history across logins** to keep it in memory only.

On Debian 13 with the signed repository configured, run `sudo apt update && sudo apt full-upgrade`, then sign out and back in. For a new installation, visit [lumenstep.org](https://lumenstep.org/).
