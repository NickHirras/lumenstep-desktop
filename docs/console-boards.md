# Keep an agent team and its tasks together

Use a board for a project you expect to return to. You can write tasks offline. Sending one requires two or three connected models in **System Settings → Actions & AI**. Nothing starts when you open a board.

## Plan a morning hike

1. Enter `/board Trails`. A new name opens an empty draft. Press **a**, type `Choose a shaded route under five miles.` and press **Return**. Press **y** to save the task locally.
2. Press **t** to choose the team. Use the arrows and **Space** to mark two or three models. Use **e** to edit a role and its assignment. Press **Return** to review the team, then **y** to save it for this board.
3. Press **i** and type `Start and finish at the visitor center. Avoid steep grades.` Review with **Return** and save with **y**. These instructions apply to future tasks. If you have a project open in `/project`, **p** inserts its folder name in an editable instructions draft. This grants no access to the folder.
4. Select the task and press **Return**. Check the destinations, access and complete messages with **Page Up** and **Page Down**. Press **Esc** to go back or **y** to send. Each model gets a new Safe Mode conversation and its own scratch folder. Requests may count against your quota.
5. Press **Esc** to return to the board. Press **h** on the route task, enter `Prepare a packing list for the proposed route.` and save. The new task depends on the route task. You can add it before the replies arrive.
6. Once the first task has complete, successful answers, select the packing task and press **Return**. **Every selected model will receive all the earlier answers**, along with the earlier question and your new instructions. Read each outgoing prompt before you press **y**. A missing, changed, failed or oversized reply can block the handoff. No handoff starts automatically.

Use **a** for an independent task. **e** edits the selected unsent task. **t** changes the team for future submissions. **c** copies the team, including text saved in individual assignments, into a new board without project instructions or task history.

## Return to work

Enter `/board` to browse saved boards or press **n** to start another one. Use `/board Trails` to return directly. Select a submitted task and press **Return** to reopen the original [team replies](console-teams.md). Press **Return** on a member to continue the conversation or answer a pending question. **Esc** from an empty chat draft returns to the team. Opening a submitted task never starts a new request.

Press **v** on a submitted task to preview fenced code and tables from the original answers. Lumen displays these as text. The view also reports character and tool counts. For first turns, a provider may return input and output token counts (Claude Code, Codex and GitHub Copilot) or a USD amount (Claude Code). Lumen shows the reported figures when available. It does not estimate a subscription charge.

**If submission was interrupted**, check `/agents` before sending anything else. A task marked **Check /agents** may have reached some or all of the models. Lumen keeps the task and blocks automatic retries. Return to an existing conversation to finish the work. If a conversation was deleted from Assistant, its link on the board can no longer open it.

## Local data

Boards live in `$XDG_STATE_HOME/lumenstep/boards`, normally `~/.local/state/lumenstep/boards`. They are private, unencrypted files containing the saved instructions, team assignments, task text, dependency order and conversation links. Replies remain in Assistant. Keep secrets out of drafts and review any desktop summaries you save with a role.

Each board holds up to 32 tasks. You can keep up to 32 boards. Press **d** and review before deleting a board. Deletion leaves the original conversations and any running requests in Assistant.

From a shell, `lumen board list` lists names. `lumen board show Trails --json` reports counts without including the instructions, task text or replies. Both commands are read-only.

[Back to the console guide](console.md#ask-a-team)
