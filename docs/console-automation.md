# Edit, schedule and share Lumen automations

Use the [Lumen console](console.md) to prepare a workflow without changing your desktop. Schedules are optional. A recipe is a separate template you can share and adapt before running it.

## Build an automation

Enter `/automate` and choose **New automation**, or go straight to `/automate Focus`. Quote names with spaces. An existing schedule opens with its own steps and history. If only a workflow has that name, Lumen copies its steps into a draft. The original recording stays separate.

For a quiet half hour at the start of each workday, type this at the Lumen prompt and press **Return**.

> Every weekday at 9am if on AC power silence notifications for 30 minutes

This opens an editable draft. Nothing runs or gets saved. Other local templates include `Switch to dark mode every day at 8pm` and `Run Focus weekdays at 09:00 when plugged in`. The last one needs a saved workflow called Focus. Lumen adds a number to a suggested name if a schedule already uses it.

Use **↑** and **↓** to move and **Return** to choose a row. You can also double-click. **Escape** backs out one level. Leaving the editor discards unsaved edits.

| Row | What to choose |
| --- | --- |
| **WHEN** | Weekdays (Monday through Friday), every day, or a desktop event from the table below. For a time, press **Ctrl+U** to clear the field and enter a local time such as `08:45`. |
| **IF** | Any power source or AC power only. If the desktop cannot confirm AC power at the scheduled moment, it skips that run. Plugging in later does not start it. |
| **THEN** | Choose appearance, Do Not Disturb, or one of each. Select a step to change or remove it, enter a custom quiet period such as `45m`, or reverse two steps. |

Press **d** for a dry run. It shows the conditions, current AC check if requested, and exact commands in order. **Return** closes the preview. Press **s** to review saving a disabled copy or **e** to review enabling future runs. Read to the end with **Page Down**, then press **y** to confirm. **Escape** cancels the review. Pasting a confirmation has no effect.

To pause an enabled schedule, open it and press **e**, then confirm **Disable automation**. Its steps and history stay available. Disable it before editing, then review enabling it again. A change in another console can invalidate a review. Reopen the schedule to see the new copy.

Press **h** for the last 12 runs and power skips, newest first. Each entry shows the local time, outcome, completed step count and steps for that run. If an action fails, the desktop stops the automation and posts a generic notification without the name or commands. Check the completed steps before enabling it again. An interrupted run can have an unknown outcome. The history records when the desktop detected the interruption.

## Make a quiet workspace

1. Enter `/edit Focus`. A new name starts an empty workflow. An existing name opens the saved steps.
2. Press **a**, type `/theme dark` and press **Return**. Press **a** again and add `/quiet 30m`.
3. Use **↑** and **↓** to select a step, **e** to edit it, **[** or **]** to move it, **d** to delete it and **u** to undo a change. **Ctrl+U** clears an input field. **Escape** cancels the field.
4. Press **Return** or **s** to review the whole workflow. Use **Page Up** and **Page Down** to read long steps. Press **y** to save, or **Escape** to return to editing. **Escape** from the step list discards the draft.

Saving runs no actions. Use `/run Focus` to review a one-time run. If another console has changed the recording, the editor keeps the draft open and leaves the saved copy alone.

## Choose when to run it

For a temporary trigger use `/trigger workspace Focus`. It ends when you leave that view. For a recurring schedule, choose **one** of the following commands and review the exact copy of the steps before pressing **y**.

| Command | When Focus runs |
| --- | --- |
| `/schedule daily 09:00 Focus` | Once a day at 09:00 local time |
| `/schedule on workspace Focus` | The active workspace changes |
| `/schedule on windows Focus` | A window opens or closes |
| `/schedule on jobs Focus` | A live activity starts or ends |
| `/schedule on notifications Focus` | The New or Needs attention group count increases |

A schedule can contain one appearance change (`/theme light`, `dark` or `auto`) and one Do Not Disturb change (`/quiet on`, `off` or a duration up to 24 hours). Either can stand alone. Another timed quiet action restarts the countdown. App launches, general settings, external commands, device changes, nested workflows and network access are excluded.

**Use `/schedule list` to see what is armed.** Inspect the saved copy and run history with `/schedule show Focus`. To remove both, enter `/schedule stop Focus` and press **y**. This leaves the workflow and completed changes intact. Editing, renaming or deleting a workflow leaves its scheduled copy unchanged. The limit is 16 schedules including disabled copies.

The desktop checks roughly every two seconds, including after the console closes and in later desktop sessions. Changes between samples can be missed. The first sample after arming, login or unlocking establishes a baseline. Locking, sharing, capturing the screen or opening a session dialog blocks execution. Missed runs never queue. Arming requires a connected, unlocked desktop outside sharing. You can inspect and stop schedules offline.

Repeated events can also stop a schedule to prevent loops. Use `/automate Focus` to review the history and decide whether to enable it again. Schedules and their histories live in the private `$XDG_CONFIG_HOME/lumenstep/schedules` directory, normally `~/.config/lumenstep/schedules`.

## Export a recipe or use a downloaded file

Download [Break](https://lumenstep.org/recipes/Break.lumenrecipe) to choose a quiet period in dark mode, or [Presentation](https://lumenstep.org/recipes/Presentation.lumenrecipe) to keep the display awake, set the volume and silence notifications. Save the file to Downloads. Try `/recipe import ~/Downloads/Presentation.lumenrecipe`, confirm the import, then enter `/recipe run Presentation duration=1h volume=40` to review the plan. Press **Escape** to back out.

To share your own recipe, save a reusable plan with a parameter, then export it to a new local file. Confirm each review separately.

```text
/recipe save Break Switch to dark mode and silence notifications for {duration}
/recipe export Break ~/Downloads/Break.lumenrecipe
```

Read the names and literal values before sharing the file. Export writes only the recipe name and steps, including placeholders. It includes no schedule or approval. Existing files are preserved.

Download a recipe yourself and choose the local file. To try the exported example under a new name, enter `/recipe import ~/Downloads/Break.lumenrecipe Pause`. Check the steps and press **y** to save. Omit the final name to keep the file's recipe name. Use `/recipe run Pause duration=15m` to open an editable plan. **Return** opens the review and **y** applies it. [Recipe parameters and supported actions](console.md#save-a-reusable-plan) also apply to imported files.

The file is UTF-8 JSON up to 64 KiB, with a `.lumenrecipe` or `.lumenrecipe.json` suffix. Here is a complete example.

```json
{
  "format": "lumen-recipe-1",
  "name": "Break",
  "steps": [["theme", "dark"], ["quiet", "{duration}"]]
}
```

Lumen rejects links, URLs, unsupported commands, extra fields and invalid values before preview. A changed source requires another review. From a shell, `lumen recipe import`, `lumen recipe export` and `lumen schedule` with the same arguments only preview changes.
