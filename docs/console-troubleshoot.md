# Troubleshoot in Lumen

Open [Lumen](console.md) and type `/doctor network` or pick a topic below. You can also ask **What’s using all my memory?** or **Why is my battery draining so quickly?** Reading a report leaves the desktop unchanged.

| Key | Action |
| --- | --- |
| **i** | Inspect the evidence and see which findings would go into a chat draft. |
| **↑** / **↓**, **PgUp** / **PgDn** | Scroll long reports. The mouse wheel also works. |
| **r** | Take a new reading. The report stays still while you read it. |
| **Return** | For **Suggested fix**, open the plan editor. For **Next step**, put the displayed command in the prompt where you can edit or discard it. |
| **a** | Ask Assistant. Opens an editable, unsent draft in a new chat. |
| **Esc** | Return from Inspect to the summary, then close the report. |

You can also click the actions at the bottom. A private, unlocked desktop is required. Starting screen sharing clears the findings. After sharing ends, press **r** to check again.

## Choose a check

| Command | What to look for and what to try next |
| --- | --- |
| `/doctor network` | Check Wi-Fi, the active link, NetworkManager’s internet assessment, DNS configuration and saved VPNs. If sign-in is required, open a browser. When Wi-Fi is off and switching is available, press **Return** to draft `/network wifi on`. Submit it to review the change. Saved networks may reconnect. Check `/watch network` afterward. |
| `/doctor bluetooth` | Check adapter power, paired devices and connections in progress. Put a new device in pairing mode and choose **Search for Devices** in Bluetooth settings. If one paired device is available to connect, Lumen can propose that connection. With several choices, select a device in `/bluetooth`. |
| `/doctor storage` | Check home filesystem space, downloads of at least 100 MiB and files in Trash. Review the files yourself before making room. Refresh to see the change in free space. |
| `/doctor performance` | Compare CPU and memory use, the busiest process’s share of a core, temperature and live activities. Check **Processes** in `/status` during the slowdown. If the computer is in Performance mode, Lumen can offer Balanced to reduce heat and power use. This may also reduce peak speed. Compare [health readings](console-health.md) under similar loads. |
| `/doctor displays` | Check which screens are detected and enabled, their modes, refresh rates, scale and placement. Check the cable and input on a missing screen. Use `/displays open` to review changes in Settings. Logical dimensions alone cannot tell you the refresh rate. |
| `/doctor updates` | Check installed and incomplete LumenStep packages and the number of possible updates across all packages in the local APT indexes. Use `/packages` to inspect incomplete installations or **Store → Updates** to review proposed changes. Local indexes can be stale. |
| `/doctor audio` | Check outputs, mute state and volume, or investigate a disconnected headset. See [Sound and headphones](#sound-and-headphones). |

Network checks count resolver entries in `/etc/resolv.conf`. An entry can point to a local service. Lumen sends no DNS query and makes no internet request to test connectivity. The updates check neither refreshes repositories nor installs packages.

Storage checks look only at regular files directly in `~/Downloads` and the home Trash folder. They skip links and subfolders, read no file contents and delete nothing. **Partial** means the scan reached its time or entry limit or could not read some metadata. File sizes can differ from the space you recover.

Preview uses sample disk and performance readings and skips the folder, DNS and package checks. The six checks above for network, Bluetooth, storage, performance, displays and updates offer no automatic changes in Preview.

## Sound and headphones

If Sound & Media reports speakers as the default and a single available headphone output, `/doctor audio` offers to switch to it. Inspect shows the outputs and inputs, their availability, mute state and volume. If several headphone outputs match, choose one yourself in **System Settings → Sound & Media**.

With no available output, Lumen can offer to connect a single paired Bluetooth headset. A Bluetooth connection alone cannot confirm that sound will play through the headset. To check a particular problem, try **Why aren't my headphones working?** or **No sound**.

## Review, verify and undo a suggested fix

1. Press **Return** to inspect the proposed step. Press **Return** again to review its effect and whether it can be undone. Press **y** to approve. **Esc** backs out.
2. Check **Before** and **After**. **Verified** confirms the reported setting or connection. Try **Test speakers** in Sound & Media to check playback. If the request is **Unconfirmed**, follow the suggested `/watch` command before trying again.
3. Press **u** in the results, then **y** to approve undo where offered. You can also use `/undo plan` for the most recent reversible plan. Undo preserves later changes. Bluetooth connections have no automatic undo.

A changed device requires a fresh check. Switching outputs, unmuting and raising a zero volume each need a separate review. Editing a suggested fix turns it into an ordinary plan without diagnostic verification.

## Memory and battery

The memory report shows the share of system memory in use and up to five of your largest processes by resident memory. Shared pages can appear in several processes. Use **Inspect** to distinguish processes by PID. Open `/status` → **Processes** and press **s** to sort by memory. Lumen never stops a process from this report.

For battery drain, check the current power source, draw in watts when available, brightness and Keep Awake. While discharging in Performance mode, Lumen can suggest Balanced if supported. Verification checks the mode. One reading cannot establish which app used the energy or how much the change saved. Compare [health readings](console-health.md) under similar conditions.

Preview uses labeled sample readings for memory and battery use. Sample readings never authorize a power change.

## What leaves the report

Local checks send nothing to Assistant. **Ask Assistant** includes a short summary without process or device names, PIDs, hardware identifiers, network names, addresses, file or package names, log text or the original question. Review the destination and message in chat before sending.

From a shell, `lumen doctor TOPIC` and `lumen doctor TOPIC --json` return read-only reports. `lumen doctor storage` and `lumen doctor updates` work without a desktop. `lumen doctor performance` and `lumen diagnose "What's using all my memory?" --json` report aggregate readings. Process names stay in the interactive view.
