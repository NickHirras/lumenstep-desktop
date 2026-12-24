# Troubleshoot in Lumen

Open [Lumen](console.md) and type `/doctor audio`, **What’s using all my memory?** or **Why is my battery draining so quickly?** Lumen checks local readings. It leaves the desktop unchanged until you approve a plan.

| Key | Action |
| --- | --- |
| **i** | Inspect the evidence and see which findings would go into a chat draft. |
| **↑** / **↓**, **PgUp** / **PgDn** | Scroll long reports. The mouse wheel also works. |
| **r** | Take a new reading. The report stays still while you read it. |
| **Return** | Open the proposed fix in the plan editor, when one is available. |
| **a** | Ask Assistant. Opens an editable, unsent draft in a new chat. |
| **Esc** | Return from Inspect to the summary, then close the report. |

You can also click the actions at the bottom. A private, unlocked desktop is required. Starting screen sharing clears the findings. After sharing ends, press **r** to check again.

## Sound and headphones

If Sound & Media reports speakers as the default and a single available headphone output, `/doctor audio` offers to switch to it. Inspect shows the outputs and inputs, their availability, mute state and volume. If several headphone outputs match, choose one yourself in **System Settings → Sound & Media**.

With no available output, Lumen can offer to connect a single paired Bluetooth headset. A Bluetooth connection alone cannot confirm that sound will play through the headset. To check a particular problem, try **Why aren't my headphones working?** or **No sound**.

1. Press **Return** to inspect the proposed step. Press **Return** again to review its effect and whether it can be undone. Press **y** to approve. **Esc** backs out.
2. Check **Before** and **After**. **Verified** confirms the reported setting or connection. Try **Test speakers** in Sound & Media to check playback. If the request is **Unconfirmed**, follow the suggested `/watch` command before trying again.
3. Press **u** in the results, then **y** to approve undo where offered. You can also use `/undo plan` for the most recent reversible plan. Undo preserves later changes. Bluetooth connections have no automatic undo.

A changed device requires a fresh check. Switching outputs, unmuting and raising a zero volume each need a separate review. Editing a suggested fix turns it into an ordinary plan without diagnostic verification.

## Memory and battery

The memory report shows the share of system memory in use and up to five of your largest processes by resident memory. Shared pages can appear in several processes. Use **Inspect** to distinguish processes by PID. Open `/status` → **Processes** and press **s** to sort by memory. Lumen never stops a process from this report.

For battery drain, check the current power source, draw in watts when available, brightness and Keep Awake. While discharging in Performance mode, Lumen can suggest Balanced if supported. Verification checks the mode. One reading cannot establish which app used the energy or how much the change saved. Compare [health readings](console-health.md) under similar conditions.

Preview uses labeled sample readings for memory and battery use. Sample readings never authorize a power change.

## What leaves the report

Local checks send nothing to Assistant. **Ask Assistant** includes a short summary without process or device names, PIDs, hardware identifiers, log text or the original question. Review the destination and message in chat before sending.

From a shell, `lumen doctor audio` keeps its read-only service report. `lumen diagnose "What's using all my memory?" --json` reports aggregate readings. Process names stay in the interactive view.
