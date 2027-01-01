# Lumen in Terminal

Lumen lets you check what’s running, troubleshoot a problem and plan desktop changes from the keyboard. These tools work without an AI account. [Chat](#connect-a-chat-provider) is optional.

## Try Lumen without an account

**On LumenStep**, choose **All Apps → Lumen** to open the console in your default terminal. You can also type `lumen` in Terminal and press **Return**. Press **F1** for help or [tour the console](https://lumenstep.org/apps/lumen/).

**For a guided introduction**, run `lumen tour` from Terminal. Use `lumen demo` to explore the same [fictional desktop](console-demo.md) on your own. For a recording, start with either command in a fresh terminal. Inside Lumen, `/tour` and `/demo` cover all panes and ask before showing your regular console again.

**Press Super+F12** to [summon Lumen](console-summon.md) over the app you’re using. Press it again to hide Lumen and return to that app. Your draft and running jobs stay open. Change the shortcut and window height in **System Settings → Input Devices → Keyboard**.

**From a checkout**, run `./lumen console` in the project root. This starts the client in your current terminal without building or installing the desktop. Type `/doctor storage` and press **Return** to see how much space is free on the disk holding your home folder. Local checks also work on a text console. To quit, type `/exit` or `/quit`, or press **Ctrl+D** at an empty prompt.

**To try a sample session**, start the [disposable desktop](../README.md#try-it-in-a-window) with `./lumen desktop`. Inside that window, choose **All Apps → Lumen**. Live commands need the LumenStep shell on the same Wayland display.

1. Press **F5** or enter `/status`. In the disposable desktop the graphs show sample readings. Press **Esc** to return to the prompt.
2. Type `/wndws` and press **Tab**. Lumen fills in `/windows`. Press **Return** to see the windows on each workspace. Type part of a title, use **↑↓** to select a window and press **Return** to focus it. Try **→** for tiling or moving a window. A small display beside each row shows where the window sits, and a tall terminal draws every workspace below the list.
3. Type `Switch to dark mode and silence notifications for 30 minutes` and press **Return**. Lumen turns the request into two editable steps locally. Press **Return** again to review them.
4. Press **Esc** to return to the steps and **Esc** again to discard the plan. Only **y** at the plan review applies it. Direct commands such as `/theme dark` take effect on **Return**.

## Get around

At an empty prompt, click **★** or enter `/favorites` to assign commands to **F2–F6**. Click a command on the bar or press its key. Jobs and busy panes appear on the right when space allows. Click a result heading to fold it, or press **Ctrl+E** to toggle the last visible result. While editing, **Ctrl+E** still moves to the end of the line.

* After **Super+F12**, open [`/selection`](console-selection.md) to see what the app can share. Review the selected content before preparing an Assistant draft or moving files.
* Ask “Find everything related to the December release”. Press **Esc**, ask “Just show me the documents”, then press **Esc** and ask “Open the two most recent ones side by side”. [Find](console-find.md) shows both paths before opening Quick Look.
* Use [Models & AI](console-models.md) with `/models` or `/ai` to inspect a local model, run a benchmark or turn on [Local Only](console-policy.md) for console requests.
* Start with `/automate` or type “Every weekday at 9am if on AC power silence notifications for 30 minutes”. Press **d** for a dry run before [enabling the automation](console-automation.md).

From an empty prompt, press **F11** or enter `/sidebar`. Use **↑↓** and **Return** to open a view, or click a destination. **Esc** returns to the prompt. Navigation stays beside the prompt in wide terminals and fills a narrow pane while you choose. Use `/sidebar hide`, `/sidebar show` or `/sidebar auto` to change the layout in this pane.

* Open [Today](console-today.md) with `/today` to check your calendar, prepare for a meeting, find local mail or start a Focus timer. Try “Remind me to call the printer in 30 minutes” and review the time before saving.
* Use [Inbox](console-inbox.md) to search notifications with `/inbox`. After Do Not Disturb, `/inbox missed` shows what you missed. Reading a message here leaves its status unchanged.
* Press **Ctrl+G** on a file, window, app or supported result. Open [pinned context](console-pins.md) with `/context` to inspect the selection. Try “Find the three largest PDFs in Downloads”, press **Esc**, then type “Compare their contents”. You can save a local summary or review a draft for Assistant.

## After Hours

Enter `/ambient` or run `lumen ambient` from a terminal. From a checkout use `./lumen console ambient`. Add a name to start there. Without a name you get Hearth, or Christmas on December 25 in local time.

| Command | What to watch |
| --- | --- |
| `/ambient hearth` | A stone fireplace on a snowy night, with a cat on the rug. The fire is a small simulation: flames climb with CPU use over split logs and coals and light the whole room. Check memory, home disk and battery along the bottom. |
| `/ambient campfire` | In Night Shift every connected AI agent has a camper at the fire, with its name on a tag underneath. A camper works at a laptop while its agent works and holds up a **?** when the agent has a question or needs permission. The others sip, toast marshmallows or doze. |
| `/ambient railway` | In Midnight Freight, downloads cross the near line to the right and uploads cross the viaduct to the left. Faster transfers send longer trains. A lone engine sometimes checks a quiet track. The station's nameboard, LUMEN FALLS, stands on its roof, clear of the trains and their steam. |
| `/ambient christmas` | Night Shift in falling snow, with lights in the pines, presents, festive hats and an occasional sleigh. |
| `/ambient city` | Night Rain: a diner, a jazz bar and a hotel in a light rain. Taxis, umbrellas and neon, each with its reflection in the wet street. |
| `/ambient skyline` | Vesper Quay: an invented city glides past at dusk, with its trams, bridges, airships and a few things in the water worth waiting for. |
| `/ambient tux` | Tux, built from the characters of a boot log. He breathes, blinks and looks around. Tux was created by Larry Ewing (lewing@isc.tamu.edu) with The GIMP. This is a new drawing of him. |
| `/ambient lava` | Slow Wax: a lava lamp and the light it throws on the wall. |

Hearth, Night Shift and Midnight Freight show readings in the picture. City, Skyline, Tux and Lava keep theirs in the line along the bottom.

Night Shift seats the agents shown under **System Settings → Actions & AI → Assistant → AI Accounts** as connected, including ones you added yourself, and any other agent with a task under way. The mark on a tag gives the state: **▸** working, **?** waiting for you, **·** idle. A tag such as `▸ Claude ×2` counts that agent's tasks. The camp makes room as agents come and go: figures shrink when the terminal is narrow, and when there are more agents than seats the rest wait in a tent marked `+3`, which lights up if one of them needs you.

The cursor hides while a scene has focus and returns when you switch to a prompt. **← →** change scenes. **i** cycles readings, a scrolling ticker and fictional stories. **t** changes the palette: Night, Amber, Frost and Phosphor. **f** hides the controls and **?** shows help. **Space** pauses motion while readings continue. **e** toggles economy mode (four frames per second, the default over SSH). Otherwise each scene keeps its own pace, from eight frames a second for the skyline, the snow and Tux to fourteen for the rain, and draws a moment once however often the console wakes. Reduce Motion keeps the picture still. **Return** leaves the scene for Agents or Status. **Esc** or **q** goes back, or exits when launched directly.

A personal desktop login supplies readings. Preview uses labeled samples. Offline artwork still works. Sharing or locking clears readings and name tags. Tags show agent names only. No chat text or conversation title is displayed or sent to a model. The scenes look best in a terminal with 24-bit color (`COLORTERM=truecolor`) at 80×24 or larger, and add detail as the window grows. In 256 colors Lumen weaves a color that lies between two entries of the palette from both, so a night sky or a dark room keeps its hue. Without color each picture is exposed the way a camera would: its darkest third is left blank, its lightest parts take full ink, and shapes keep their edges in block characters, with shades of plain, faint, bold and reversed text between. Lumen Terminal adds a Nerd Font title icon.

## What comes with LumenStep

The [`lumenstep-shell` package](../login/README.md#install-local-builds-on-debian) installs the Lumen launcher, `/usr/bin/lumen`, Bash completion and an [SSH greeting](#sign-in-over-ssh). Run `lumen` to open the console or [use it in scripts](#use-your-shell) with commands like `lumen windows --json`. The `./lumen` development launcher stays in the checkout. Running [developer tasks](#developer-tools) requires a trusted source tree.

* [Live dashboards](#live-dashboards) show the desktop at a glance. [Local troubleshooting](#troubleshoot-a-problem) explains what Lumen found before suggesting a fix.
* [Scenes](#try-a-scene) restore window layouts. [Recipes](#save-a-reusable-plan) let you reuse a plan with different values, and [named sessions](#save-and-resume-a-session) remember eligible commands and bookmarks.
* [Terminal chat](#chat-in-terminal) shares conversations with Assistant. You can [review a screenshot](#attach-a-document-or-screenshot), [compare replies](#compare-replies-from-several-models) or [give models different roles](#ask-a-team).

## Pick up where you left off

Open [**/center**](console-center.md) for live charts, windows, workspaces, jobs, agents, Calendar and Activity. Press **Return** to open a section, **m** to switch layouts or **c** to choose what to show. Try `/split center` to keep it beside your prompt.

Use **Alt+←** and **Alt+→** to revisit lists, or type `/back` and `/forward` at the prompt. You can also click the view names beside the desktop name. Try filtering `/apps`, selecting an app and pressing **Esc** twice. Open `/dev` and press **Alt+←** to return to the same filter and selection.

Each pane keeps up to 24 destinations in each direction in memory. Lumen reloads the list and looks for the selected item by ID. Browsing history never runs an action, restores marks or accepts a review. Opening another view starts a new path. Use `/clear` to forget these views. Changing sessions or losing desktop privacy clears them too.

The landscape on the welcome screen sits above a summary of your desktop. Enter [**/home**](console-home.md) to browse recent projects, saved tab layouts, appointments, chats, requests from agents, scheduled workflows, pins and SSH favorites. Press **c** to choose and reorder sections. The live view refreshes every two seconds. The welcome screen takes a snapshot and stays idle.

Press **Ctrl+P** to [search commands, apps, windows and files](console-palette.md). Try `editor` to find Editor alongside matching windows and files. Type `hlth` to find `/health`, then press **Ctrl+E** to edit an example. **Tab** fills the prompt. **→** opens actions. Press **Esc** to return to your draft.

Open [**/files**](console-explorer.md) to browse files and folders. Press **→** to expand a folder, **Space** to preview a file and **x** to mark files for copying or moving. Use `/files browse ~/Downloads` to start in Downloads. The shorter `/files ~/Downloads` opens the desktop Files app.

Press **p** for two folders, **F6** to switch sides and **C** or **M** to review a copy or move. Mark two files and press **=** to compare them. Press **d** for duplicates or **n** to rename. **a** browses an archive and **A** creates one. For a [guided file task](console-archives.md), ask “Find my screenshots from last week”, press **Esc** and try “Move them into a new folder called Demos”.

Press **Ctrl+O** at the prompt to choose a path. Type to filter, **Ctrl+U** to clear, **Return** to enter a folder and **←** to go up. Choose a file to fill `/files` or press **Ctrl+O** again for the current folder. Press **Space** on a supported document or image for [Quick Look](console-quicklook.md). Read Markdown or numbered source code, zoom in on a PNG or JPEG, or page through a PDF. You can attach text and images to an unsent Assistant draft. PDFs stay in Quick Look. A checkout fills `/project`. The picker starts in your selected project or home folder. It skips hidden entries and links and scans up to 4,096 directory entries. You can also type the full path yourself.

In a chat, start an attachment with **Ctrl+V**, then use **Ctrl+O** in the path field. Selecting a file only fills the path. Reading it and sending it are separate steps. Outside that field **Ctrl+O** opens Assistant. **Ctrl+P** in chat still opens a pending question or permission request.

Use **Ctrl+B** and **Ctrl+F** to move the divider in wide command, file, status and task board views. Narrowing the terminal collapses the second pane and preserves your selection.

## Search the desktop

Try “Find the PDF I downloaded yesterday”. Press **Esc** to return to the prompt, then ask “Open the second one” or “What else did I download that day?” [Follow-up requests](console-find.md#ask-about-a-result) use the order you saw. A new search replaces it.

Try `/find editor` for open windows, files and apps. Type to narrow the matches. Lumen also checks System Settings, conversations and workflows. Use `/find type:note pier` to look for notes in nested folders, or `/find type:pdf budget` to look for PDFs. On a personal desktop, searches of three or more characters can include text, PDF pages, calendar events, contacts and mail from the existing local Recall index. [See all filters and search limits](console-find.md).

Use **↑↓** to select a match. **Enter** opens it, focuses a window, reveals a file or shows a workflow for review. **→** shows actions and **Tab** fills an editable command when available. Press **Ctrl+O** on a file for Quick Look. Spaces stay in the query. In a wide terminal, **Ctrl+P** toggles details. **Ctrl+U** clears the query and **Esc** leaves search.

## Browse command output

At an empty prompt, press **Ctrl+T** or run `/transcript`. The newest result comes first. Type to search command headings and output together, or start with `/transcript storage`. **Enter** expands a result. Use **Page Up** and **Page Down** to read it, **c** to copy the output and **Esc** to collapse it. **→** opens actions from the list.

**Tab** brings an eligible command back to the prompt. Edit it or press **Enter** to run it again. Only commands still in history with their arguments visible in the transcript can be recalled this way. For a private path such as `/files ~/Work`, use **↑** at the prompt instead.

Choose **Ask about this…** to draft a question about a result. You can also ask about a failed command or summarize a selected log. **Return** reviews the message and **y** sends it. To reuse a series of actions, select the final result and choose **Save as workflow…**. Review the steps before saving. [See which results and steps qualify](console-handoff.md).

The transcript uses the last 600 lines of prompt output in memory. **Ctrl+L**, `/clear` and changing sessions clear it. Search terms for `/find` and `/transcript` stay out of command history. Both views hide results during screen sharing or when Lumen cannot confirm desktop privacy.

## Choosing from a list

For [group actions](console-lists.md), use **Ctrl+Space** to mark apps or windows, then **→** to search actions. Try marking two windows and typing `top` in the action menu. Check both window IDs before applying the layout.

You can also ask “Show me my open windows”, press **Esc**, then ask “Move the second one to the left”. [Follow-up requests](console-find.md#ask-about-a-result) use the visible order and expire after five minutes.

Try `/apps`, type `edit` and press **Enter** to open the highlighted app. For windows, enter `/windows` and type part of the app name or title. If two names match, use the ID shown alongside the selection.

| Input | What happens |
| --- | --- |
| **↑↓**, wheel or click | Select an item. **Home** and **End** jump to the first and last items. |
| **Enter** or double-click | Take the primary action shown at the bottom. Operations such as canceling a job still have a review. |
| **→** | Show actions for this item. For example, choose **Move to workspace** and then a destination, or **Tile left**. |
| **←** or **Esc** | Back out of an action menu or filter. Press again to leave the list. |
| Type | Filter the list. **Backspace** removes a character. **Ctrl+U** clears the filter. |

In long lists such as `/apps`, click the scrollbar to jump to that part of the list or right-click an item for its actions. At the prompt, you can click the **Ctrl+P**, **Ctrl+O** and **Ctrl+R** hints.

Some views have single-letter shortcuts. Start with **/** in Home, projects or boards to search for a word that starts with a shortcut. Use **Ctrl+F** in Audio, Power or Jobs. In chats, **/** searches message text as well as titles. In multi-select lists, **Space** marks choices and **Enter** opens the review.

## Notes

With Notes installed, type `/notes` to browse your library. Type to filter by title or collection, press **Enter** to read the text and checklist, and **Enter** again to open the original canvas. **→** offers **Open in Notes** directly. **Esc** returns to the list. Use `/notes search tide` to search inside notes and `/notes collections` to choose a collection. Open the canvas for images and handwriting. Sharing or locking the screen clears this view.

For a quick flowchart, give `/notes diagram` a title and 2 to 24 steps. Notes connects them in order. You can move each step after accepting the draft.

```text
/notes diagram "Field work" "Check tides" "Launch" "Return to harbor"
```

The same commands work from the shell in an unlocked desktop session. Replace `ID` with the identifier in the list and `REVISION` with the current revision in the response from `show`.

```sh
lumen notes list --json
lumen notes collection "Field work"
lumen notes search tide
lumen notes show ID --json
lumen notes open ID
git log -5 --oneline | lumen notes draft "Changes this week" --stdin
printf '%s\n' '[{"type":"rect","x":40,"y":40,"w":280,"h":64,"text":"Departure board"}]' |
    lumen notes canvas "Harbor display" --stdin
printf '%s\n' '[{"type":"check","x":80,"y":150,"w":240,"h":36,"text":"Check tides"}]' |
    lumen notes propose ID REVISION --stdin
```

Use standard input for private text to keep it out of shell history. A local text draft goes to the Inbox when you accept it in Notes. Use `canvas` for a new layout and `propose` to add to an existing note. Both take a JSON array with up to 64 objects. Each needs a `type` (`text`, `check`, `rect`, `ellipse`, `diamond`, `line` or `arrow`) and `x`, `y`, `w`, `h`. Give shapes unique `key` values and use them as `from` and `to` on connectors in the same array. For lines and arrows, `w` and `h` are signed offsets from the start point.

For branches or loops, send a graph with 1 to 24 nodes and up to 40 edges. Notes lays out the shapes and connects them.

```sh
lumen notes diagram "Launch plan" --stdin <<'JSON'
{
  "nodes": [
    {"key":"start","kind":"start","label":"At the harbor"},
    {"key":"tide","kind":"decision","label":"Safe to launch?"},
    {"key":"wait","kind":"process","label":"Wait and check again"},
    {"key":"go","kind":"end","label":"Launch"}
  ],
  "edges": [
    {"from":"start","to":"tide"},
    {"from":"tide","to":"wait","label":"No"},
    {"from":"wait","to":"tide"},
    {"from":"tide","to":"go","label":"Yes"}
  ]
}
JSON
```

To add a graph to an existing note, use `lumen notes diagram "Launch plan" ID REVISION --stdin`. If the note changed, read it again before preparing a new proposal. A successful command means the request reached Notes. Only accepting it in the app saves the changes.

### Inspect a selection and review changes

For the commands below that work on an existing note, enable **Allow Agent Access** on that note. Select up to 64 objects in Notes and run `lumen notes selection --json`. Use the returned note ID and revision in place of `ID` and `REVISION`. In the examples, replace `step-1` with an object ID from the result. These commands run in the terminal outside the interactive console.

| Terminal command after `lumen notes` | Desktop MCP tool | Result |
| --- | --- | --- |
| `selection --json` | `notes_get_selection` | Public fields of the current selection in the open shared note |
| `inspect ID --json` | `notes_inspect_diagram` | Shapes in `nodes` and connectors in `edges`, with object IDs and attached endpoints |
| `render ID REVISION --json` | `notes_render_region` | The current selection as a base64 PNG in `png`. MCP clients receive an image block |
| `compare ID COMMIT --json` | `notes_compare_source` | Whether a full Git commit ID matches the recorded source revision |

Rendering accepts only editable text, checklist items, shapes and connectors. Notes refuses a selection containing ink, pictures, live references or locked items. The image is limited to 1536 pixels per side and 1 MiB. To compare revisions, supply a 40- or 64-digit hexadecimal commit ID from an authorized project. Notes reads the recorded revision locally and returns `matches` without opening the source.

Each of these commands opens a draft for review. Finish one review before starting the next. After accepting a change, read the current revision again.

```sh
printf '%s' '{"updates":[{"id":"step-1","text":"Check the tide"}]}' |
    lumen notes patch ID REVISION --stdin
printf '%s' '[{"target":"step-1","text":"Confirm the departure time."}]' |
    lumen notes annotate ID REVISION --stdin
printf '%s' '[{"target":"step-1","text":"Missing tide data","action":"Add the tide chart."}]' |
    lumen notes review ID REVISION --stdin
printf '%s' '[{"kind":"heading","label":"Trips"},{"kind":"button","label":"Add trip"}]' |
    lumen notes wireframe "Departures" --stdin
printf '%s' '{"columns":["Trip","Time"],"rows":[["Ferry","8 am"],["Launch","9 am"]]}' |
    lumen notes table "Departures" --stdin
```

* `notes_propose_patch` takes `id`, `revision` and the fields from the piped object. Provide `updates`, `objects` or both, up to 64 changes total. Each update names one object by `id` and changes one or more of `text`, `checked`, `color`, `x`, `y`, `w` and `h`. New objects use the canvas format above. Connectors can also refer to existing shape IDs.
* `notes_annotate` and `notes_create_review` take `id`, `revision` and the piped array as `annotations` or `findings`. Each of up to 32 entries names a `target` object and supplies `text`. Findings also need an `action`. Each field of prose is limited to 512 characters.
* `notes_create_wireframe` takes a `title` and the piped array as `controls`. Choose 1 to 24 controls with a `label` and a `kind` of `heading`, `field`, `button`, `check` or `text`. `notes_create_table` takes a `title`, 1 to 8 `columns` and 1 to 31 `rows`, up to 64 cells including headings. Use single-line labels and cells of up to 80 characters. Both commands create editable private drafts.

### Ask Assistant to make a diagram

With Desktop MCP enabled, attach the relevant project folder or source files to Assistant. Try “Make me a flowchart in Notes for the Deposit Funds function in this project. Read the implementation and tests first. Include the failure paths you can verify. Tell me which files you used and flag anything you couldn't confirm.” If the agent lacks access, attach the missing source before relying on the result.

The console can read your own library. Agents can read only notes you explicitly share through the [Notes tools](hig/assistant.md#desktop-mcp-lumen-mcp-consequence-tiers). The `notes_create_diagram` tool takes a title and the same nodes and edges shown above. The `notes_create_canvas` tool takes a title and an objects array for precise layouts. To add a diagram or canvas objects to a shared note, pass both `id` and `revision` from `notes_read` to `notes_create_diagram` or `notes_propose_edits` respectively. Review the result in Notes before accepting it.

## Virtual Machines

Follow the [Virtual Machines installation instructions](https://lumenstep.org/apps/virtual-machines/#install) for the current release or a matching [local build](../virtual-machines/README.md#install). Lumen adds **/vm** when it finds the app. The console works on its own without the package or QEMU.

Type **/vm** and filter by name, ID or state. **Enter** shows the selected machine’s memory, processors, network setting, virtual disk capacity, space used on this computer and boot help. Press **Enter** again to show it in the app. Opening a machine leaves its power state alone.

Press **→** for available actions. Choose **Start**, **Pause**, **Resume** or **Shut Down**, check the name, ID and effect, then type **y** to continue or **Esc** to go back. A shutdown asks the guest to exit. Check its screen if it stays running. A change to the selected machine during review cancels the request.

For a shut-down machine, choose **Save Restore Point…** to name a copy of its disk and settings, or **Duplicate…** to create a separate machine from its current state. Under **Restore Points**, pick a saved point to see its details, duplicate from it or restore it. Restoring saves the current disk and settings as a new point before switching to the selected state. The machine keeps its name and network setting. A duplicate starts shut down and offline, with an empty restore point list.

Open **/vm catalog** to browse approved operating system installers for this computer. Select an installer and press **Enter** for details, then **Enter** to name the machine. Use `/vm download INSTALLER-ID --name NAME` to open the review directly. Check the source, download size and recommended hardware, then press **y** to continue. Downloads use this computer’s network to contact the official HTTPS source and verify its checksum. The new machine stays shut down and offline until you start it.

Run `/vm create IMAGE --name NAME` to create a shut-down, offline machine from a private copy of a local image. The review shows what Lumen can identify and the recommended memory, CPUs, disk and firmware. Quote image paths and names that contain spaces. Press **Esc** to cancel a review. Copies and downloads run in the background while the panel shows their status.

When the guest’s installer completes, shut down inside the guest. Back in **/vm**, press **→** and choose **Installation Finished…** to review ejecting the installer and starting from the virtual disk. The guest keeps its current network setting.

Choose **Create Sandbox…** from a shut-down machine or one of its restore points. The independent copy starts shut down and offline, with clipboard, file sharing and guest commands off. A shut-down sandbox offers **Keep Sandbox…** to make it permanent and revoke guest command access, or **Discard Sandbox…** to move it to system Trash. Open its console details to check sandbox status, guest commands, clipboard, file sharing, sound and automatic screen resizing when the installed package reports them.

From the shell, `lumen vm sandbox ID --name NAME [--point POINT]`, `lumen vm keep ID` and `lumen vm discard ID` open the equivalent interactive reviews. Inside Lumen, use the same commands with `/vm`.

From the shell, `lumen vm list --json` and `lumen vm show ID --json` inspect the library. `lumen vm catalog --json` lists the supported downloads. `lumen vm create IMAGE --name NAME` and `lumen vm download INSTALLER-ID --name NAME` open a review in an interactive terminal. The [lumen-vm CLI](../virtual-machines/cli.md) supports scripted management.

### Desktop MCP for Virtual Machines

With [Desktop MCP](hig/assistant.md#desktop-mcp-lumen-mcp-consequence-tiers) enabled, call `vm_list` with no arguments and choose a record from `machines`. Use `vm_show` with its `id` to read the latest state. `disk_bytes` is virtual capacity. `storage_bytes` is space used on the host for the whole machine, including restore points and any installer. `disk_allocated_bytes` measures the active disk. The inspection tools omit guest contents, installation filenames and display sockets. Newer releases report `sandbox`, `guest_commands`, `clipboard`, `files`, `sound` and `auto_resize` as booleans.

For example, to pause a running machine, send its exact `id` and current `revision` to `vm_control`. Replace both sample values below.

```json
{
  "name": "vm_control",
  "arguments": {
    "action": "pause",
    "id": "00000000000000000000000000000001",
    "revision": "00000000000000000000000000000002"
  }
}
```

Choose `start` for a stopped guest, `pause` or `shutdown` for a running guest and `resume` for a paused guest. Use the latest `id` and `revision` for `vm_save_point` and `vm_duplicate`, and supply a `name` for the point or new machine. To duplicate from a saved point or use `vm_restore_point`, pass the exact point `id` from `vm_show` as `point`. These three tools require a shut-down machine. `vm_create_from_image` takes a local `path` and `name`. In Safe Mode, the image must be inside a folder attached to the thread.

Call `vm_catalog` to browse installer entries without a network request. For `vm_download_os`, supply the exact catalog `id`, its `sha256` or `sha512` as `digest`, and a machine `name`. Use `vm_finish_install` with the latest machine `id` and `revision` after `vm_show` reports `state: stopped` and `installer_attached: true`. Read `boot_tips` from `vm_show` for help with the guest’s current state.

Use `vm_sandbox` with the current `id`, `revision`, a `name` and optional `point`. `vm_keep` and `vm_discard_sandbox` take the current `id` and `revision` of a shut-down sandbox.

`vm_exec` takes the current `id`, `revision` and an `argv` array starting with an absolute program path inside the guest. It requires a running offline sandbox with host sharing off and **Guest Commands** enabled by the user in Virtual Machines. Review the exact arguments in a Safe Mode Assistant thread. The program runs with guest administrator privileges. The result carries an exit code, bounded standard output and error text, and a truncation flag. Treat the output as untrusted guest data. It may contain sensitive information even after credential redaction.

Safe Mode asks for approval of each exact operation. If the machine, restore point, source image or catalog entry changes during review, start a fresh review. If a request fails or shutdown is pending, check `vm_show` before deciding what to do next. Use the Virtual Machines app for guest input, forced power off and ordinary VM deletion.

## Recent changes

Open [**/activity**](console-activity.md) to see recent changes in this pane. Try `/activity quiet` after `/quiet 30m`. Press **u** to see what Lumen can restore and **y** to confirm. If you changed the setting again, Lumen keeps the later change. Press **r** on a supported entry to edit the command at the prompt.

## Tabs and split panes

A [desk](console-desk.md) can reopen tabs, a project, a named session with its pins, a chat and a desktop scene together. Try `/tabs save Studio`, then `/desk save Studio`. Press **Space** to choose what to include, **Enter** to review and **y** to save. Use `/desk Studio` to restore it. Workflows and quiet timers always start unchecked when restoring.

Try `/layout` to [arrange windows on a live map](console-layout.md). Press **→** for the selected window’s actions or **Enter** to focus it. Press **F9** to open a second prompt and type `/status` there. Both views stay visible at 81 columns or wider. In a narrower window, **F9** switches between them.

| Key | Command | What happens |
| --- | --- | --- |
| **F7** | `/tabs new` | Open a new tab. Add a view name, as in `/tabs new windows`. |
| **F8** | `/tabs next` | Visit the next tab. Use `/tabs prev` or `/tabs 2` to go back or jump to a number. |
| **F9** | `/split` | Split the tab or switch sides. From one prompt, `/split status` opens Status beside it. |
| **F10** | `/tabs zoom` | Expand the active pane or return to both panes. |
| **F12** | `/tabs close` | Close the active pane. Closing the last pane exits Lumen. |

Click a tab or scroll over the tab strip to switch tabs. A first click in the other pane gives it focus. Each pane has its own draft, command history and transcript. Use **F1** for shortcuts and `/preferences` to assign **F2–F6**.

You can leave a build or Assistant request running in another tab. Try `/bg doctor storage` or `/bg packages` to start a diagnostic in a separate tab. **…** marks running work and **●** marks a new result. Open the tab to read the outcome. **Esc** cancels a running diagnostic. Background checks stop after 30 seconds or 128 KiB of output.

Use `/tabs` to list open tabs. Save their arrangement with `/tabs save Studio`, list saved layouts with `/tabs list` and reopen one with `/tabs open Studio`. Lumen stores only the order of tabs, splits and supported view names. Chats, results and private drafts reopen as empty prompts. No commands replay. You can have eight tabs with two panes each. Use `/tabs remove Studio` to delete a saved layout after confirmation. Open tabs stay in place.

## Keyboard basics

Press **F1** at the command prompt or while drafting a chat message to see the shortcuts for that view. **Esc** returns to your draft.

| At the main prompt | What happens |
| --- | --- |
| **/** or **@** | Browse commands or choose a live target. Type to filter, move with **↑** and **↓**, then press **Tab** to fill the prompt. |
| **→** or **Return** | **→** accepts a dimmed suggestion at the end of the line. **Return** submits the text in the prompt. |
| **Ctrl+P** | Search commands, apps, windows and files at the main prompt. |
| **Ctrl+O** | Choose a local file or project folder at the main prompt. |
| **↑** and **↓** | Step through previous commands. Edit the line or press **Enter** to run it again. **↓** past the newest command or **Esc** restores your draft and cursor. |
| **Ctrl+R** | Search command history. **Return** or **Tab** recalls the selection. **Esc** restores your draft. |
| **Ctrl+T** | Search command output from an empty prompt. |
| **Ctrl+←** and **Ctrl+→** | Move by word. |
| **Ctrl+W** and **Ctrl+K** | Delete the previous word or delete to the end of the line. |
| **Ctrl+U** and **Ctrl+Y** | Clear the draft or restore the most recently deleted text from Ctrl+W, Ctrl+K or Ctrl+U. |
| **Ctrl+_** | Undo an edit in the current draft. |
| **Alt+.** | Insert the last argument from the most recent eligible command that has one. |
| **Shift+Return** | Insert a line break. Use **Ctrl+N** if your terminal treats **Shift+Return** as **Return**. |
| **Page Up** and **Page Down** | Scroll through a long result or review. |
| **Esc** or **Ctrl+D** | **Esc** backs out of a view or review. Type `/exit` or `/quit` at the command prompt, or press **Ctrl+D** at an empty prompt to close this pane. Closing the last pane exits Lumen. |

Try `/files ~/Do` and press **Tab** to complete a folder. Keep typing after the slash to go deeper. Lumen quotes names with spaces. The menu favors frequent commands within the same match quality. **Tab** accepts the selected menu item. **→** accepts the dimmed text, which can include arguments from your most recent matching command. Neither key runs the command. When the desktop reports screen sharing, Lumen hides personal suggestions and prompt recall.

If you type `/windwos` and press **Enter**, choose a correction with **↑↓**, then **Enter** or **Tab**. Your arguments stay in place for editing. Press **Esc** to dismiss corrections. For a missing argument or ambiguous device, check the guidance above the prompt.

Try `/help windows`, then press **↑**. Replace `windows` with `apps` and press **Enter**. Press **↑** twice to return to `/help windows`. If a list of suggestions is open, **↑↓** move the selection. Press **Esc** to close it first. In a multiline draft, the arrows move between lines.

Use quotes around names with spaces or choose a completion. Lists such as `/widgets` and `/workflow` show their actions immediately. Use **Tab** to edit a selected command. After other results, press **Tab** at an empty prompt to browse available actions. In chat or `/ask`, line breaks stay in the message. At the main prompt, separate lines of instructions become one editable plan. Run direct slash commands one at a time. Bracketed paste folds line breaks into spaces and never submits.

## Connect a chat provider

Use an installed personal LumenStep session for this step. The disposable demo is offline. LumenStep uses your existing subscription and the provider’s own command-line tool, which is not bundled.

1. Open **System Settings → Actions & AI → Assistant → AI Accounts**. Choose **Install…** if you need the official tool for Claude Code, OpenAI Codex, Google Antigravity, Grok Build or GitHub Copilot. It runs that tool's own installer in Terminal for your account.
2. Choose **Sign In…** and follow the provider’s instructions in Terminal and your browser. Once the account shows **Connected**, select it under **Default Assistant**. Keep passwords, API keys and sign-in codes out of chat.
3. At an empty Lumen prompt, press **F4** or enter `/chat new`. The new conversation starts in Safe Mode with its own scratch folder. Try `Suggest three titles for a field journal.` and press **Return**.
4. Review the exact message, provider, model, folder access and Desktop MCP status. Press **Esc** to edit or **y** to send. The provider may retain what you send and count it against your quota. Sending from the console does not enable Desktop MCP.

Press **Esc** at an empty chat prompt to leave a request running. Use **F3** at the main prompt to [check its progress](#find-conversations-and-monitor-agents) or **Ctrl+X** in the chat to review stopping it. Before [attaching a file](#attach-a-document-or-screenshot), check for private details. Sent messages stay in [Assistant history](#assistant-and-privacy) even if you use a private console session.

## Personalize Lumen

Use `/preferences` or **F6** at an empty command prompt. Select a row with the arrows or a click. Press Return, choose a value, then press Return again. **s** saves your changes. Escape backs out. **r** restores the defaults for review.

* **Theme** opens directly with `/themes`. Preview a theme with the arrow keys, then press **Return** to apply it or **Esc** to cancel. Choices include System, Ocean, Violet, Amber, Aurora, Ember, Lagoon, Solstice, Orchid, Meadow, Glacier and Mono. See [theme previews and reply formatting](console-appearance.md) for syntax highlighting and inline diffs. System follows the desktop accent. Mono and `NO_COLOR` keep the console readable without color. The streaming indicator uses the active conversation’s refresh cycle and stops on review. Select Reduced under Motion to disable animation in Lumen. System Reduce Motion always takes precedence.
* **New chats** lets you pick a signed-in agent, model and available effort. This affects new terminal conversations only. If the model becomes unavailable, choose another or return to Assistant default. Ctrl+G still changes the current conversation separately.
* **Shortcuts** open views from an empty command prompt. The defaults are **F2** Conversations, **F3** Background agents, **F4** New chat, **F5** Status and **F6** Preferences. Remap or disable individual keys here. A shortcut cannot send a prompt or run an arbitrary command.

Preferences are stored in `$XDG_CONFIG_HOME/lumenstep/console/preferences.json`, normally under `~/.config`. They contain model identifiers and console settings. Credentials stay with the provider.

The lake behind the wordmark follows the clock on your computer. The sun rises at six in the morning, stands highest at noon and sets at six in the evening. Then the moon crosses until dawn, and the colors of the sky and water change with them. The picture changes once an hour and is still in between. Taller windows show more of the landscape and wider ones two columns of clickable shortcuts. Start with `LUMEN_REDUCED_MOTION=1 lumen` for a still display or `NO_COLOR=1 lumen` for monochrome output.

## Sign in over SSH

To check another machine from Lumen, use [**/remote**](console-remote.md). Save an SSH destination, switch between reports or open a console on the selected machine.

An interactive SSH login opens with the Lumen artwork, the LumenStep and Debian versions and a snapshot of the machine: address, uptime, kernel, load, temperature, memory, disk and battery. Failed system services, a pending restart and firmware updates appear below with the command to run next. Everything is read locally. The artwork shows the same lake as the console at the hour you signed in, by the clock of the machine you signed in to. It adapts to the width of the terminal, to 24-bit or 256 colors and to `NO_COLOR`.

Scripts, `scp`, nested shells and tmux panes stay quiet. Create `~/.hushlogin` to turn the greeting off for your account.

The greeting comes with `lumenstep-shell` and works whether you install OpenSSH before or after LumenStep. LumenStep never installs or enables an SSH server.

On first installation the package silences Debian's stock kernel line, warranty text and firmware notice, which the greeting replaces. A customized `/etc/motd` is kept and appears above it. Later upgrades leave these settings alone, and removing the package restores them. To bring back Debian's text yourself, run `sudo cp /usr/share/base-files/motd /etc/motd`.

## Live dashboards

Try **F5** and press **Return** to expand a graph, **p** to search your processes, **d** for home disk usage or **c** to choose and reorder panels. [Explore the status dashboard](console-dashboard.md).

These views refresh once a second while open. Press **Esc** to return to the prompt. On dashboards, **Tab** lists related commands and **/** starts a new command. A shell command such as `lumen windows --json` still returns a single snapshot. For a stream use `lumen watch windows`.

| Command | What to look for |
| --- | --- |
| `/status` | CPU, memory, home disk, battery and network history over the last minute. Preview shows labeled sample metrics. |
| `/windows` | Workspace counts, window placement and the focused window. Return focuses the selected window. **→** offers tiling, moving, maximizing and restoring. |
| `/apps [SEARCH]` | Type to filter application names and IDs. Return launches the selection. Tab puts the launch command in the prompt. |
| `/workspace` | Return switches to the highlighted workspace. Press **→** to start a rename or create a workspace. |
| `/audio` | Select an output or input. On the default device, **−** and **+** change volume by five points and **m** toggles mute. Return opens Sound settings or switches to the selected device. |
| `/jobs` | Live Activities and progress. Return shows the activity where available. Press **→** to review a cancellation. |
| `/network` | Current connection, Wi-Fi signal when reported by the driver, transfer rates and VPN status. Return opens Network settings. |
| `/power` | Battery or AC status, live Watts, health, active source rule (`On Battery` / `Plugged In`), Power mode, Stay awake / agent & SSH inhibitors, and brightness bars (`-`/`+` adjusts brightness, **a** toggles Keep Awake, **s** toggles Battery Saver). |

The views hide details while screen sharing is active. For a local [Demo Mode recording](hig/capture.md#demo-mode), choose **Lumen dashboards** for live views or **Window titles** for the window list. These are independent. Background workflows stay paused and service redactions still apply. Only a personal login samples system counters. Rate measurements need two samples. A dash indicates missing data. The graphs use local counters, so they generate no network traffic.

## Troubleshoot a problem

Try [guided checks](console-troubleshoot.md) for `/doctor audio`, `/doctor network`, `/doctor bluetooth`, `/doctor storage`, `/doctor performance`, `/doctor displays` and `/doctor updates`. Press **i** to inspect the readings or **a** to prepare a question for Assistant. If a fix is available, review it before applying it. For memory and battery checks, try “What’s using all my memory?” or “Why is my battery draining so quickly?”

Try “Why is my laptop running hot today?” or open [**/health**](console-health.md). Save a reading with `/health save Idle`, then run `/health compare Idle` while the laptop is busy. You can review a power mode change if one is available, export a report or put the readings into an unsent chat draft.

Try **Why aren't my headphones working?** at the main prompt. Or type `/diagnose Why is Wi-Fi offline?`. Lumen checks the relevant local services and explains the evidence. For example, it can distinguish a muted output from a disconnected pair of headphones. Device names help it match headphones. If several match, choose the intended device yourself. Other topics include printing, storage, power and the desktop session.

For a suggested fix, press Return to inspect the step, Return again for final review, then **y** to approve. Escape backs out. After an unchanged fix, Lumen checks the device again. **Verified** confirms the reported state, such as a Bluetooth connection. Test playback separately. For an unconfirmed result, follow the suggested watch command before retrying. Editing the fix turns it into an ordinary plan.

From a shell, `lumen diagnose "Why aren't my headphones working?" --json` returns the explanation and any proposed step. It makes no changes. Local diagnosis sends nothing to Assistant.

## Save and resume a session

Every launch starts in private mode. To save a workspace for later, try these commands one at a time.

1. Type `/session Studio`. Quote a name containing spaces.
2. Use `/pin /status` or `/pin /run Focus` for a workflow you already saved.
3. Open `/windows`, press Escape, then type `/bookmark`. The bookmark stores the query and a window count. Run it again for current titles and placements.
4. Type `/session off` to return to a fresh private history. Use `/resume` for the most recently saved session or `/session Studio` for a specific one. Press Tab to browse pins, bookmarks and the last Assistant conversation, when available. Nothing runs or sends automatically.

Use `/session list` to choose a name. `/pin list` and `/bookmark list` number your saved items. Review a removal with `/pin remove 1`, `/bookmark remove 1` or `/session forget Studio`. Forgetting a console session leaves workflows and Assistant conversations intact.

A named session stores up to 100 eligible commands, 16 pins, 16 bookmarks and one Assistant thread ID. Bookmarks save aggregate counts when available. The console stores no transcript, message bodies, window titles or device identifiers in these files. A workflow pin includes its name. Recalled `/widgets show` and `/widgets validate` commands include the widget ID or path you typed. Use private mode to keep a path out of the file. Files live under `$XDG_STATE_HOME/lumenstep/console-sessions` (normally `~/.local/state/lumenstep/console-sessions`) with owner-only access. Up to 32 names are available.

## Make a custom slash command

At the main prompt, save a question you ask often. Review the template and press **y** to save it locally. Then try the last line.

```text
/commands save recap Summarize {topic} in three bullet points for {audience}.
/commands show recap
/recap topic="this week's releases" audience=designers
```

Lumen opens a new chat with an editable draft. Check the wording, then use Return to review and **y** to send. Tab completes command names and unused parameter names. Supply each parameter once as `name=value`, with quotes around values that contain spaces. Repeated fields reuse the same value.

Start the template with a slash for a desktop command. For example, save `/commands save desk /workspace switch {name}` and try `/desk name="Writing Room"`. The expanded command stays in the prompt until you press Return. You can use a supported query such as `/status`, a [recipe](#save-a-reusable-plan) step or a recipe invocation such as `/recipe run Focus duration={time}`. Shell commands and developer tasks cannot run through a template.

Use a new name of up to 32 lowercase letters, digits or dashes, starting with a letter. Built-in names are reserved. Templates take one line and up to 12 distinct fields such as `{topic}` or `{team_name}`. Lumen saves up to 64 templates in the private directory `$XDG_CONFIG_HOME/lumenstep/commands` (normally `~/.config/lumenstep/commands`). Leave secrets out of templates. Values you enter when using a command stay out of its saved template.

Use `/commands list` to find names and `/commands remove recap` to review deletion. Escape cancels the review. From a shell, `lumen commands list` and `lumen commands show recap` only inspect saved commands.

## Plan a desktop task

Open [`/examples`](console-natural-language.md) to find requests by topic. **Enter** or **Tab** fills the prompt for editing. When no rule matches, you can rephrase, try an [optional offline model](console-natural-language.md#set-up-the-optional-offline-model) or review a message for Assistant. Nothing is sent automatically.

Try [an everyday request](console-requests.md) like “Put Terminal on the right and Editor on the left” or “Silence notifications until 4pm”. Review the window names or the full date and time before approving. “Find the PDF I downloaded yesterday” searches Downloads by modification date and leaves you in charge of opening a match.

Type a request at the Lumen prompt, or start with `/plan` to make the intent explicit. Try this on any desktop.

```text
Switch to dark mode and silence notifications for thirty minutes.
```

The local English parser builds an editable sequence. It looks up targets on this desktop. It sends nothing to an agent and leaves the request out of command recall. Use a slash for direct commands such as `/open Editor`.

For a longer example, save a Writing scene, put a file called Notes.md in Documents and pair your headphones in Settings.

```text
Set up my writing environment, silence notifications for two hours, open my notes and connect my headphones.
```

Check the exact scene, file and Bluetooth device in the proposal. Missing, ambiguous or unsupported instructions block the plan. Use **↑↓** or click to select a step. Press **e** to edit it, **Ctrl+U** to clear the line, then type a replacement such as `quiet for one hour` or `/quiet 1h`. Return saves the edit. **a** adds a step below the selection, **d** removes it, and **[** or **]** moves it up or down. Use Page Up and Page Down to read longer plans.

**Return** opens the final review. **Esc** goes back to editing or discards a draft. Press **y** only after checking the review. Lumen rechecks every target before starting and checks each step again before applying it. If a later step fails, remaining actions stop. During a run, Esc stops the steps that have yet to start. A **Requested** result means an app or service received the request. Check it there for completion.

Press **u** at the results or use `/undo plan` in the same console to review reversal of the last reversible changes. Confirm with **y**. Undo works backwards, preserves later changes and restores only the time remaining on a previous quiet timer. Opened apps and documents stay open. Bluetooth changes stay in effect. Device and workspace requests can take time to settle. A replaced scene or a restarted desktop can make an undo unavailable.

### Save a reusable plan

In **Edit plan**, press **s**, give the recipe a name and press Return. Check the steps and press **y** to save. This returns to editing without running the plan. Use a new name for each version.

For a setting that changes each time, try these commands in Lumen. Confirm the save before opening the recipe.

```text
/recipe save Focus Switch to dark mode and silence notifications for {duration}
/recipe show Focus
/recipe run Focus duration=30m
```

The last command opens an editable plan. Check the targets, press Return for the review, then **y** to run it. Esc backs out. Use `/recipe list` to find recipes and `/recipe remove Focus` to review deletion. Removing a recipe leaves completed actions in effect.

For precise steps, use Shift+Return between lines and Return after the last line.

```text
/recipe save Studio
/workspace switch {workspace}
/open {app}
/audio volume {volume}
```

Try `/recipe run Studio workspace=Writing app="System Settings" volume=30`. Each placeholder takes a complete value. Use `{theme}`, `{duration}`, `{volume}`, `{workspace}`, `{app}`, `{scene}`, `{output}` or `{device}` with the corresponding step below. Use device names in place of temporary IDs. File paths, nested workflows and shell commands are excluded. Recipes live in the private `lumenstep/recipes` directory under `$XDG_CONFIG_HOME` (normally `~/.config`).

From a shell, `lumen recipe list`, `lumen recipe show Focus` and `lumen recipe run Focus duration=30m --json` are read-only. The last command previews the resolved plan. Use the interactive console to approve changes.

### Supported plan steps

| Request | Editable command |
| --- | --- |
| Restore my Writing layout | `/scene apply Writing` |
| Run my Morning workflow | `/run Morning` |
| Switch to the Studio workspace | `/workspace switch Studio` |
| Turn on dark mode | `/theme dark` |
| Pause notifications for two hours | `/quiet 2h` |
| Open Calendar | `/open Calendar` |
| Open my notes | `/notes ~/Documents/Notes.md` |
| Set volume to 35 percent | `/audio volume 35` |
| Mute audio | `/audio mute` |
| Set output to Desk Speakers | `/audio use "Desk Speakers"` |
| Connect my headphones | `/bluetooth connect "Studio Headphones"` |
| Keep awake for two hours | `/power awake 2h` |
| Switch to power saver | `/power profile power-saver` |
| Set brightness to 60 percent | `/power brightness 60` |
| Hide or show desktop widgets | `/widgets disable` or `/widgets enable` |
| Toggle Quick Peek | `/widgets peek` |

Try “Hide desktop widgets” or “Show widgets”. Use `/widgets peek` for Quick Peek.

Use quotes for names containing punctuation or words such as “and”. Notes must be readable, non-executable `.md` or `.txt` files without symlinks. Bare names use the document picker below. The shell checks file identity without reading the contents. A unique partial Bluetooth name works. The resolved ID is visible before approval.

A plan has at most 32 steps after expanding supported workflows. When setting up a named environment Lumen looks for a scene first, then a matching workflow. A scene supplies the workspace. Explicit appearance, quiet mode and audio output steps take precedence over the corresponding scene settings. Choose one step per setting and one action per Bluetooth device. Edit conflicting steps before continuing. Shell commands, developer tools, credentials, arbitrary settings and background triggers are outside the planner.

### Ask Assistant for a proposal

Use `/plan assistant REQUEST` for a new Safe Mode conversation. In an existing idle Safe Mode chat, type a request and press **Ctrl+Y**. Review the exact message and provider before pressing **y** to send. This uses your existing Assistant conversation and its permissions. The message asks for a proposal without tool use. Like other chat messages, it goes to your selected provider.

When the reply finishes, press **Ctrl+Y** with an empty composer to inspect the proposal. Lumen accepts a complete reply containing only one fenced `lumen` block with one slash command per line. It checks every step locally. A reply never starts a plan. Edit, review and approve it separately. Esc returns to the conversation.

### Preview from a shell

```sh
lumen plan "Switch to dark mode and pause notifications for 30 minutes" --dry-run
lumen plan "Open Calendar and mute audio" --json
```

Omit the flags in an interactive terminal to open the editor. Both flags and non-interactive invocations always preview. JSON includes `ready`, the resolved arguments, effects, undo availability and errors. A blocked plan returns nonzero. Shell history and process arguments can include your request, so use the Lumen prompt for private text.

## Pick a target

At an empty prompt, type **@** to pick a window, app, folder, audio output, paired device or workspace. Tab fills a command and opens the matching list. You can also start with `/windows tile @`, `/open @`, `/audio input use @` or `/files @`. Type part of a label to filter. Tab or click to insert a target, then review the command before pressing Return. Window and device choices use IDs so identical names stay distinct.

The folder picker looks at Home and the current directory, up to 256 entries each. It skips hidden entries and symbolic links. Enter a path directly for other locations. The document picker also checks Documents.

## Try a scene

Arrange one Editor window and one Terminal window on your desk. Run these commands in Lumen.

```text
/windows
/windows tile @Editor left
/windows tile @Terminal right
/scene save Writing
```

Move a window or change appearance. Use `/scene Writing` to review the changes, then **y** to apply. If a target changes while the review is open, preview again. Use `/undo` to reverse the last scene in this session. Later changes to appearance, quiet mode and window placement are preserved.

Scenes remember the current workspace name, eligible window positions and tiles, appearance mode and untimed Do Not Disturb. In the current session Lumen remembers each window separately, even when two Editor windows have the same title. If you close a window, its replacement stays where you put it. Layouts for apps with multiple windows stay in memory. After a new login or shell restart, only layouts saved for unique app IDs can be restored, with a single matching window open. A compositor reconnect invalidates the previous window bindings, reviews and undo. A new scene saves no document names and launches nothing by default. Use `/scene show Writing` to inspect the saved layout and `/scene remove Writing` to forget it. The scene library is in `$XDG_CONFIG_HOME/lumenstep/scenes.json` (normally under `~/.config`).

### Edit a scene

Type `/scene edit Writing ` with a trailing space to choose a field. Edits change the saved scene. Use `/scene Writing` to review and apply it.

| Edit | Effect on the next restore |
| --- | --- |
| `/scene edit Writing workspace Studio` | Switch to Studio and place the layout there |
| `/scene edit Writing theme auto` | Follow the system appearance. Also accepts `light` and `dark` |
| `/scene edit Writing quiet keep` | Leave Do Not Disturb alone. Also accepts `on` and `off` |
| `/scene edit Writing launch on` | Start supported missing built-in apps that had one window when saved |
| `/scene edit Writing document "Notes for Friday.md"` | Add one explicit file when launching a missing Editor, even if general launch is off |
| `/scene edit Writing audio current` | Remember available default input and output devices, keeping volume and mute independent |
| `/scene edit Writing awake on` | Assert Keep Awake when restoring this scene (also accepts `off` and `keep`) |

Use `off` for launch, document or audio to clear that option. The scene file stores the chosen document’s absolute path and saved audio device IDs. Choose a readable, non-executable `.txt` or `.md` file without symlinks. Editor can also recover its own tabs. A replacement window, an ambiguous launch, or an unavailable device can prevent a restore. Read the skipped items in the result. Undo leaves newly opened apps and documents running.

## Manage desktop widgets

Type `/widgets` to see each placed widget with its ID, size, display, position, scene and state. Use **↑↓** to choose a widget and **Enter** to inspect it. A **covered** widget is behind a window, a **parked** one is waiting for its display, scene, workspace or moment, and a **hidden** one is off with the rest. [Desktop Widgets](hig/widgets.md) explains how widgets behave.

| Command | What happens |
| --- | --- |
| `/widgets show ID` | Show the settings, display, what the widget reads and contacts, when it wakes and when it last updated |
| `/widgets disable` and `/widgets enable` | Hide or show every widget. The layout and settings stay. `off` and `on` also work |
| `/widgets peek` | Toggle Quick Peek |
| `/widgets browse` | Open Browse Widgets |
| `/widgets create Countdown to Mom's birthday` | Open Create My Widget with a draft for review. A ready-made widget appears at once. Anything else is written in the background by the assistant you connected, and the console says so. Leave out the description to start empty |
| `/widgets validate PATH` | Check a widget’s fields, contrast and all 12 layout cells |
| `/widgets import PATH` | Preview a `.lumenwidget` bundle or widget folder in Studio. Nothing is placed or granted until you add it |
| `/widgets move ID DISPLAY` | Move a widget to another display, by connector such as `DP-9` or part of its name. Press **Tab** to list the displays |
| `/widgets scene ID Writing` | Show a widget only while the Writing scene is active. Use `all` for every scene |
| `/widgets remove ID` and `/widgets undo` | Remove a widget at once, or restore the last one removed with its display, scene and state |

Pin a widget to a saved scene, then use `/scene show Writing` to see its name with the layout.

### Check a widget before sharing it

`lumen widgets validate` runs on this device without a desktop, network or account, so it also works over SSH and in build scripts. Give it a folder containing `widget.json` and an optional `source.py`, a JSON manifest, or a `.lumenwidget` bundle.

```sh
lumen widgets validate ./Clock
lumen widgets validate Clock.lumenwidget --json
```

It checks the syntax of `source.py` without running it. A valid widget returns zero. An invalid one returns 1 and lists each problem as `path: error — fix`. JSON includes `valid`, `elapsed_ms`, `cells_passed`, `cell_count`, `contrast`, `errors` and `cells`. A missing file or wrong usage returns 2 with an `error`. Approval to combine private data with network access belongs to one desktop, so validation ignores it, as import does.

## Reuse a sequence

Use [**/edit** and **/schedule**](console-automation.md) to prepare a workflow without running it and review a recurring time or event. Scheduled workflows support appearance and Do Not Disturb changes. To share an editable plan, [import or export a recipe file](console-automation.md#export-a-recipe-or-use-a-downloaded-file).

```text
/record Morning
/quiet 30m
/open Calendar
/open Mail
/record stop
/run Morning
```

Actions happen as you record them. Look for a recorded step number. Lumen keeps up to 32 successful app launches, named workspace switches, output audio, quiet, theme, settings and widget visibility actions. Recording excludes typing, passwords, prompts, file contents, capture, developer commands and transient window IDs. Use `/record cancel` to discard the recording. Completed actions remain in effect. Review the steps before replaying. A failure stops the sequence and reports how far it got. Workflows are JSON lists of arguments in `$XDG_CONFIG_HOME/lumenstep/workflows/`. Use `/workflow list`, `/workflow show Morning` or `/workflow rename Morning Weekday` to manage recordings. Renaming preserves the steps and refuses to replace an existing name. `/workflow remove Weekday` shows the steps before removing the file. Escape keeps the recording. An edited or replaced recording needs a fresh review. From the shell use `lumen workflow remove Weekday --dry-run` first. Omitting `--dry-run` removes it immediately.

### Change a step

Use `/workflow show Weekday` to see numbered steps. Start at 1. For example, `/workflow insert Weekday 2 theme dark` adds a step before the second action. `/workflow move Weekday 2 1` puts it first, and `/workflow delete Weekday 1` removes that step. Review the resulting sequence and press **y** to save. Editing runs no actions. From a shell add `--dry-run` to preview changes. Without it the edit takes effect immediately.

### Arm a trigger

Record a workflow that turns on quiet mode and have it run whenever you change desktops.

```text
/record Focus
/quiet 30m
/record stop
/quiet off
/trigger workspace Focus
```

Press **y** to arm the displayed steps. The first snapshot sets a baseline. Switch workspaces to run Focus. Escape disarms it. The trigger follows the reviewed steps even if you edit the recording elsewhere. It ends on a failure, session lock, disconnect or exit and never starts at login.

| Topic | When it runs |
| --- | --- |
| `workspace` | The active workspace changes |
| `windows` | A window opens or closes |
| `jobs` | A Live Activity starts or ends |
| `notifications` | The count of new groups or groups needing attention increases |

Redacted data resets the baseline. A window or workspace trigger cannot launch apps, and a workspace trigger cannot switch desktops. Six matching changes within ten seconds stop the trigger before the sixth run. In a shell, `lumen trigger workspace Focus` requires a terminal and confirmation. Ctrl+C stops it. Both `--json` and `--dry-run` only show the plan.

## Use your shell

Drop the slash and prefix the command with `lumen`. Use `lumen help` or `lumen help COMMAND` for syntax. Bash completion is included for systems using bash-completion.

```sh
lumen windows --json
lumen workspace create Research
lumen scene apply Writing --dry-run
lumen run Morning --dry-run
lumen events jobs --json
```

The last command prints an initial snapshot and changed snapshots until Ctrl+C. Jobs, windows, workspaces and notifications use desktop subscriptions. Rapid updates may be combined. Other topics sample once per second and may miss short events. Use `lumen watch TOPIC` or `/watch jobs` to follow activity. A direct CLI invocation of `scene apply` or `run` applies changes without interactive review. Commands return zero on success. Invalid usage, unavailable services and interrupted commands return nonzero. Check the `skipped` list for partial scene results. For audio and power changes a successful request means the service has accepted work. Query again to see the current value.

| Task | Examples |
| --- | --- |
| Open an app, folder or document location | `lumen apps music`, `lumen open Editor Terminal`, `lumen files ./notes.md` |
| Move a particular window | `lumen windows move @12 Research`, using the current ID from `lumen windows` |
| Change preferences | `lumen theme dark`, `lumen settings set dock.size small`, `lumen settings set clock.format 24h`, `lumen settings open printers` |
| Inspect devices | `lumen audio`, `lumen bluetooth`, `lumen displays`, `lumen power`, `lumen network` |
| Use existing controls | `lumen audio volume 35`, `lumen audio input mute`, `lumen power awake 2h`, `lumen network open`, `lumen displays open` |
| Check activity and privacy | `lumen jobs`, `lumen jobs show ID`, `lumen privacy`, `lumen notifications open` |
| Capture or inspect | `lumen capture screenshot --window Editor`, `lumen capture inspect --window active` |
| Manage [desktop widgets](#manage-desktop-widgets) | `lumen widgets --json`, `lumen widgets disable`, `lumen widgets import Clock.lumenwidget`, `lumen widgets move ID DP-9`, `lumen widgets scene ID Writing` |
| Post a silent history entry | `make build && lumen notify "Build complete"` |
| Open a private text file in Editor | `git diff \| lumen open --stdin --app Editor` |
| Investigate a failed login | `lumen doctor session`, `lumen recover`, `lumen logs --find supervisor`, `lumen packages` |

Piped Editor text must be UTF-8, up to 1 MiB. It remains in a private file under `$XDG_STATE_HOME/lumenstep/drafts` (normally under `~/.local/state`). Recovery is read-only. Logs can contain document names and paths. Review them privately before sharing.

For a short report to review or share, run `lumen recover report` or `lumen recover report --json`. The report contains fixed labels, flags and counts for the saved layout, shell failures, package state and low disk space. It excludes log text, paths, package names and window identifiers. A missing observation is null in JSON. On the desktop, try `lumen recover report | lumen open --stdin --app Editor`.

## Control devices

Select a device in `/audio`, `/bluetooth` or `/power` and press **→** for actions. In `/network`, press **Tab** for connection commands. Volume and brightness bars show the current level. Choose a five-point change, mute or unmute, toggle Stay awake or Battery Saver, or switch the default device. For a specific level try `/audio volume 35`, `/audio input volume 80` or `/power brightness 60`. Output ranges from 0 to 100 and input from 0 to 150.

Use `/bluetooth connect @` for a paired device, `/network vpn connect @` for a saved VPN or `/network wifi off` for the radio. Use `disconnect` to end a connection. Check the target and any disruption warning before pressing **y**. A changed target requires a fresh review. In the CLI append `--dry-run` to preview these requests. Use `/bluetooth open` to pair devices or `/network open` to join a network and enter credentials in Settings.

## Find conversations and monitor agents

To put a finished chat away, use **Archive Thread** in [Assistant](hig/assistant.md#finished-conversations-and-the-work-log). Archived conversations leave the chat and agent lists. Restore one in Assistant by expanding **Archived** or searching for its title.

Open **F2** or `/chats` to browse shared Assistant conversations. Press **/** or **Ctrl+F**, enter words from the title or messages, then press Return. You can also start with `/chats field report`. Use ↑↓ or a click to select a conversation. Return opens it, **f** toggles a favorite, and **r** edits the title. Ctrl+U clears the title field. Return saves the edit. Escape cancels editing, clears a search or goes back. Favorites appear first.

For parallel work, send a reviewed message and press Escape with the prompt empty. The turn continues in Live Activities. Press **F3** or open `/agents`, then **n** to start a separate Safe Mode chat. Send its message and press Escape to return to the monitor. Each conversation can have one active turn.

The monitor shows the latest turn in each conversation. Questions and permission requests appear first, followed by running work and recent results. Select a turn and press Return to check the reply. **Ctrl+P** handles a pending question or permission request. **Ctrl+X** reviews stopping just that turn. Closing the monitor leaves the agents running. Tab switches between the monitor and the conversation list. Both views hide titles during screen sharing.

From a shell, `lumen chats field report --json` and `lumen agents --json` return read-only snapshots. These include up to 40 rows of metadata. The search runs locally and returns matching conversations without message bodies. Your shell may save search terms in its history.

### Compare replies from several models

At the main prompt, try `/compare How should I organize a week of project notes?`. Use the arrows to move and Space to mark two or three distinct models. Return shows the question, destinations, effort and Desktop MCP status. Escape lets you change the selection. Press **y** to send the question to each model. Each request may use your quota and starts a separate Safe Mode chat with its own scratch folder.

Wide terminals show replies side by side. In a narrow window, use the arrows to switch replies. Each preview shows up to 1,500 characters. Page Up and Page Down scroll, and Ctrl+R refreshes the results. Press Return to open the selected conversation for the full reply or a follow-up. Escape from an empty chat returns to the comparison. Leaving the comparison keeps active turns running. If a submission is interrupted, check `/agents` before trying again.

### Ask a team

To keep working with the same team, open [**/board Trails**](console-boards.md). Save roles and assignments, give the team instructions and add tasks. A handoff can include all answers from an earlier task. Each send needs a fresh review.

Try `/team How should we plan a morning hike?` from the main prompt. Mark two or three distinct models with Space. The first model takes the **Designer** role and proposes a solution. The second is the **Critic** and challenges it. An optional third model acts as **Verifier** and suggests checks. Press **e** on a marked model to change its role and task. Use **Ctrl+K** in the task editor to insert a desktop summary for that model. [Try a battery investigation with individual assignments](console-teams.md).

Press Return and review the exact instructions for each role. **y** starts an independent Safe Mode chat for each model. The instructions ask for advice only. The normal Desktop MCP and permission rules still apply. Each model gets the original question and its own assignment. Press Return on a result to continue with one member. Press **f** in the team view to review a new round for everyone. Each member receives its own prior answer. Use **[** and **]** to switch rounds.

After the replies finish, **m** shows a separate synthesis request. Review the first model’s destination, the question and the complete quoted answers with Page Up and Page Down. The initial replies can include private information from other providers. **y** shares those replies with the first model in a new conversation and can use additional quota. Escape cancels. A changed, missing, failed or oversized answer can prevent synthesis. Later follow-ups stay in their original conversations.

### Save and reopen a comparison

Press **s** in `/compare` or `/team` results. Type a name, press Return to review and **y** to save. Try these commands with a bookmark named `Morning walk`.

```text
/comparisons
/comparisons open "Morning walk"
/comparisons remove "Morning walk"
```

Opening a bookmark loads the original replies without starting another request. Active turns continue independently. A synthesis lives in its own conversation in `/chats`. Removing the bookmark requires confirmation and leaves the linked conversations intact. From a shell, `lumen comparisons list --json` lists the names.

Choose up to 32 private bookmarks with names of 1–48 letters, digits, dashes or underscores and optional internal spaces. Use names you are comfortable seeing in a list. Each file in `$XDG_STATE_HOME/lumenstep/comparisons` (normally `~/.local/state/lumenstep/comparisons`) holds the comparison type and conversation and message IDs. The messages remain in Assistant history. A bookmark can stop working if a conversation is removed, falls out of retained history or leaves Safe Mode. Preview data lasts only for the preview session.

## Chat in Terminal

Run `lumen chat new` or type `/chat new` in Lumen. This creates a Safe Mode conversation in an isolated scratch folder using your [preferred model](#personalize-lumen) or the [default Assistant provider](#connect-a-chat-provider). Use `/chat` for the active Assistant thread or `/chat ID` for one from `/assistant list`. Type `/chat ` with a trailing space to browse. New terminal conversations leave the focused thread in Assistant alone.

* Type a message and press Return to review the exact text, destination, model, effort, folders and Desktop MCP status. Press **y** to send, or Escape to edit. Text in chat is always a message, including slash commands. The console never sends a prompt from a pipeline, history or workflow.
* Type **@** in chat or an `/ask` draft, choose a category with Tab, then filter and choose a target. For example, `@window:editor` inserts the app name and window ID. Titles help you choose locally. The provider sees only the reference text you send. Selecting a folder inserts its path without reading files or granting access.
* Ctrl+G lets you choose a signed-in agent, model and available effort for an idle Safe Mode thread. Use the arrows and Return, then **y** to apply. Changing agents starts a new provider session and keeps local conversation history.
* Ctrl+P reviews a pending Safe Mode permission request. Use **y** to allow once, **n** to deny or Escape to leave it pending. Open Assistant with Ctrl+O for requests with missing, incomplete, unprintable or lengthy details and for ongoing grants.
* When Assistant asks a question, use **Ctrl+P** to choose an answer or skip it. If allowed, type a single line of your own instead. Press Return to review and **y** to confirm. Escape leaves the question pending. A question answered in Assistant or past its timeout can no longer be answered here. Tool permissions still require their own review.
* **Ctrl+T** expands the last three tool calls per reply to as many as twelve. Check status and counts here, or open Assistant for details. **Ctrl+K** → **Open a tool result** lists verified actions, such as revealing a file or opening it in Editor. Choose one with Return and confirm with **y**. A matching line in a reply cannot create an action.
* Recent replies and tool status appear in place while a turn is running. Fenced code uses simple syntax coloring. Markdown tables turn into labeled records in narrow windows. Page Up pauses following. Return to the bottom to resume. Ctrl+R refreshes an idle conversation. The terminal shows up to 12 recent messages within a size limit. Ctrl+O opens the full thread in Assistant for earlier messages, permissions and access changes.
* Ctrl+X offers to stop the current turn. Escape cancels a review, clears an unsent line or leaves an empty chat. Leaving keeps any running turn in Live Activities. Use Ctrl+D at an empty prompt to close this pane. Closing the last pane exits Lumen.
* Terminal replies require Safe Mode. Finish any unsent native draft or attachments in Assistant first. If the thread, provider settings or folder grants change during review, check the updated conversation before sending again. Sent messages belong to the Assistant thread and its provider. Terminal chat keeps no separate message history.

### Find part of a reply and open it in Editor

After a Safe Mode reply finishes, press **Ctrl+W** to inspect its text, code and tables. Tab and Shift+Tab switch blocks. Press → for block actions. Use ↑ and ↓ to scroll. Press **/** or **Ctrl+F**, enter a search and press Return. **n** and **N** move to the next and previous matching lines across blocks. Escape clears the search, then returns to your chat draft.

Press **e** or Return to review the selected block as plain text. Press **y** to save a private `.txt` copy under `$XDG_STATE_HOME/lumenstep/drafts` and open it in Editor. Code stays inert and tables keep their Markdown markup. If the reply changes, refresh the chat and review it again. Use Ctrl+O to read a reply that exceeds the terminal’s message limit.

### Attach a document or screenshot

Drop one local file into an idle Safe Mode chat, paste its path or use **Ctrl+V** to type a path. You can also use **Ctrl+K** → **Attach a document or screenshot**. Return reads the selected file locally. Escape goes back to your unsent message. The path stays out of the message.

* Choose a UTF-8 document up to 8 KiB with a `.txt`, `.md`, `.markdown`, `.rst`, `.csv`, `.tsv`, `.json` or `.log` extension.
* Choose a still PNG or JPEG up to 16 MiB, 24 megapixels and 16,000 pixels per side. By default Lumen uses local optical character recognition (OCR) and sends only the extracted text, up to 8 KiB. Check it for recognition errors.
* To ask about visual details, press **Tab** in the path field to switch to sending the image. Tab switches back to OCR. For offline vision choose **On This Device → SmolVLM** or **Gemma 4**. Assistant fits the reviewed image within 1,024 × 1,024 pixels. Codex and Claude can also receive images. Choose a model that accepts images. An ACP agent must advertise image support or the send will fail. Lumen scales the image down to fit within 1,568 × 1,568 pixels, places it on a white background and strips metadata. The resulting JPEG can be up to 4 MiB. Press **i** during review to inspect the prepared JPEG locally. Use **+** and **−** or the wheel to zoom, arrow keys to pan and **0** to fit the image. Return or Escape goes back to the send review. Zooming leaves the attachment unchanged. Inspect the original for private details because terminal cells can hide small text. The provider may retain the image.

Add a message and press Return to review it with the attached text or image preview. Scroll with Page Up and Page Down. Press **y** to send, or Escape to edit. **Ctrl+V** removes a staged attachment. A changed file needs a fresh review. Hidden files, linked files and protected credentials are excluded. Lumen sends no local path and grants no folder access. Local conversation history keeps an attachment marker. A branch copies only the visible messages.

### Add context or try another direction

Press **Tab** on an empty new chat to choose a suggested prompt. Use **Ctrl+K** → **Insert desktop context** or type `@context:` and press Tab on a category. Choose status, workspace, audio, jobs, network or power. The summary appears as editable text. It omits window titles, network names and addresses. Context lookup is unavailable during screen sharing. Check the text before sending it to your provider.

From an idle Safe Mode chat with an empty prompt, choose **Ctrl+K** → **Branch from a reply**. Select a completed reply and review the excerpt. Press **y** to create a separate thread using the same provider and model. It gets its own scratch folder and copies up to six pairs of messages as text. Attachments, tool actions, folder grants and remote sessions stay behind.

The quoted excerpt also appears as an editable draft for the new provider session. Creating the branch sends nothing. Edit the quote, add your follow-up and review the message as usual. Clearing the draft with Ctrl+U leaves the local transcript intact. Use **Ctrl+K** → **Return to original conversation** with an empty prompt to go back.

## Assistant and privacy

`/ask Why might an external display be silent?` opens a new, unsent draft in Assistant. Review the provider, folder grants and prompt there. From a shell, pipe a question to `lumen ask` to keep the text out of command arguments. `/assistant list`, `/assistant read ID` and `/assistant open ID` list threads, show the most recent six messages (up to 2,000 trailing characters each), and resume a thread in the app. Use `/assistant search TEXT` to search titles and user or Assistant messages locally. Results show thread metadata. Tab lets you choose a conversation to resume. Manage folder access, thread-wide grants and Full Access in Assistant.

The console uses a private same-user socket scoped to the current display. It does not enable Desktop MCP. Other processes running as your user on that display can also issue commands. Locking blocks live desktop commands. Local diagnostics remain available.

The prompt keeps the last 100 eligible commands in memory. **↑**, **Ctrl+R** and `/history TEXT` use the same list. Try `/files`, then `/files ~/Work`. Press **↑** to recall `/files ~/Work` and **↑** again to recall `/files`.

Lumen keeps `/files` commands with their original paths and quoting in memory only, even in a named session. The same applies to `/open Editor`, `/help windows` and `/audio volume 35`. Switching sessions or closing Lumen drops those entries. Named sessions restore only the commands [saved with the session](#save-and-resume-a-session).

Recall excludes prompts, Assistant searches, notification text, log queries, connection commands, workflow insertions and paths outside `/files` and widget validation. `/clear` clears the transcript. Your ordinary shell and terminal may keep their own history.

## Developer tools

Use [**/dev failures**](console-failures.md) to jump from a failed queue job to the source, compare it with a successful run or review a test rerun. [**/dev release**](console-readiness.md) checks the project, local packages and dependencies. Run `lumen dev release --json` for the offline report. Fetching GitHub Actions runs requires a separate review.

Use [**/project PATH**](console-project.md) to choose a checkout. Browse local branches and patches with `/git`, prepare a code review with `/review` or check for uncommitted changes and CI results with `/release`. In a trusted LumenStep checkout, `/build` and `/test` show the exact command before starting and keep a scrollable log. The selected project lasts until you quit.

Type **/dev** and press **Return** to open Developer tools. Choose [Git](console-git.md) for history, diffs, staging and commit preparation, [Builds and tests](console-queue.md) for the background queue, or [Debian packages and GitHub Actions](console-delivery.md) for local builds and CI. The shortcuts are `/dev git`, `/dev queue`, `/dev debs` and `/dev ci`. These views use the selected project, then `LUMEN_SOURCE`, then the current folder. CI asks before contacting GitHub.

Foreground tasks such as `/dev packages` still use `LUMEN_SOURCE` or the current folder, independent of `/project`. Selecting a foreground task fills the prompt so you can edit it.

Run `./lumen console` at the source root, or use `LUMEN_SOURCE=/path/to/trusted/checkout lumen` with an installed client. Type `/dev` followed by a space to browse tasks. Lumen shows the checkout and exact command before running its code in the foreground. Only use a checkout you trust.

* `/dev build`, `/dev kit-test` and `/dev console-test` use the existing build and test launcher.
* `/dev local-packages` builds timestamped packages. `/dev local-install` prints the proposed upgrade. The separate `/dev upgrade-local` runs `./lumen local-install --apply` after confirmation and leaves APT in control of installation.
* `lumen dev TASK --json` prints the plan without running it. For unattended builds, use the original `./lumen TASK` entry point.

Run `./lumen console-test` to exercise the checkout’s client and shell in a disposable desktop. The test reuses the local desktop image or builds one when missing. It checks a PTY, the shell, real Terminal input including Shift+Return, dashboards, session recall, local diagnosis and Bluetooth verification, local and Assistant proposals, plan editing and undo, multi-window scenes, undo, workflow editing, foreground triggers, live streams, recovery, lock rejection, simulated Bluetooth and VPN changes, Editor and shared chat with an offline test agent. The walkthrough also saves a custom command, zooms and pans a prepared image, browses a reply and compares two simulated models. It saves and reopens a three-model team, cancels a synthesis review and then confirms a fresh one. Screenshots go to `build/console/`.

### Check provider compatibility offline

Run `bash desktop/console-provider-check` from the checkout with a local desktop image. It mounts the installed provider executables read-only in a disposable container with a clean home and networking disabled. Standalone executables are required. Package-manager wrappers may rely on files outside the executable. Missing CLIs are skipped.

The check reads the Codex app server’s turn schema and Antigravity and GitHub Copilot’s ACP image capabilities. It also checks how Claude, Antigravity, Grok and GitHub Copilot handle a signed-out request.

For Codex, Claude and GitHub Copilot, the real command-line tools connect to temporary servers on the container’s loopback interface. The test checks that the text and JPEG arrive intact, the streamed answer reaches Lumen, a second turn resumes the same conversation and a rejected credential fails the turn. It uses disposable tokens and predetermined answers. Provider sign-in, subscription access and cloud responses remain outside this test.

### Check the installed console

With a local desktop image, run `bash desktop/console-release-check` to stage the console files from the Debian packaging script and verify the desktop image copy rules. After `./lumen packages`, run `bash desktop/console-release-check build/packages/lumenstep-shell_*.deb` to check the matching package for your architecture. The checks run offline in a disposable container. They compare the launcher and modules with the checkout, check dependencies, load the installed modules and exercise help, JSON errors, Bash completion and a compact terminal session. They leave the installed desktop alone.

Run `bash desktop/console-upgrade-check` after building packages for the current architecture. The test downloads the checksummed 0.10.0-1 bundle and Debian dependencies, then disables network access for installation. It installs, tests and purges the theme, runtime and shell in clean Debian 13. It then installs the older packages, upgrades them and checks that a private command and a project’s own `lumen` file survived. The Debian packages workflow runs these checks on native amd64 and arm64 runners.

### Measure redraw time

With the desktop image available, run this command from the project root.

```sh
podman run --rm --network=none --cpus=1 -v "$PWD/desktop:/desktop:ro" \
    localhost/lumen-desktop nice -n 15 python3 -B /desktop/benchmark_console.py
```

Compare runs on the same machine. Each result is the median of 25 redraws of a 120-column, 30-row screen with synthetic messages. The benchmark simulates typing, streaming and switching between three active replies. It excludes terminal output and provider wait time.
