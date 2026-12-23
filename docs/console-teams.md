# Give each Lumen agent a different task

Start with a shared question, then decide what each model should investigate. You need two or three distinct models connected in **System Settings → Actions & AI**. You can use multiple models from one provider.

## Investigate short battery life

1. In Lumen, enter `/team Why does my laptop battery drain so quickly?`.
2. Use the arrows to choose a model. Press **Space** to mark it and **e** to edit its assignment.
3. Press **Ctrl+U** to clear the task and type `Which power settings could explain this drain?`. Press **Ctrl+K**, choose **Power** and press **Return**. Lumen inserts an editable snapshot of the available readings. You can remove anything you want to keep private.
4. Press **Tab** to edit the role. Use **Ctrl+U** to replace the name with `Power analyst`, then press **Return** to apply the assignment locally.
5. Mark a second model. Use **e** to give it a different task, such as `What background work should I check first?`. Use **Ctrl+K** to add **Jobs** if useful. Name this role `Activity analyst`. You can also keep a default role and task.
6. Back in the model list, press **Return**. Read each destination and the exact message with **Page Up** and **Page Down**. Press **Escape** to edit the assignments or **y** to start the independent requests.

Each member gets the shared question and its own assignment. The power readings go only to the first model in this example. Choosing a summary adds plain text. It grants no additional desktop access. The prompts ask for advice only. Normal tool permissions still apply.

Each request starts a fresh Safe Mode conversation with its own scratch folder and may count against your quota. The review shows Desktop MCP status and lists enabled external MCP servers, if any.

## Follow the work

A wide terminal shows replies side by side. Use **Tab**, arrows or a click to select a member. On taller screens the panel shows elapsed time while running, characters received and tool calls. The completion count comes from actual turn states.

Press **Return** to open a conversation, inspect the full answer or handle a question or permission prompt. Press **Escape** with an empty chat draft to return. A direct reply in that chat stays separate from the team's original answers.

Press **s** to [bookmark a round](console.md#save-and-reopen-a-comparison). Leaving the panel keeps submitted work running. Check **F3** or `/agents` for pending questions, failures and live turns. After an interrupted submission, check which members started before making another request.

## Ask again or combine answers

* **f** asks every member a follow-up. Try `Which one change would you test first, and how would you measure it?`. Each model gets its own assignment, the previous question and its own complete quoted reply. Review each new message with **Return** and confirm with **y**. **Escape** returns to the draft. Each follow-up starts new conversations.
* **[** and **]** switch between rounds while the panel is open. Start the next round from the latest one. Bookmarks reopen one round at a time.
* **m** prepares a synthesis of the selected round. This shares all members’ complete answers with the first model in a new conversation. Read the quoted text and destination before pressing **y**. **Escape** cancels.

Follow-ups and synthesis require a complete, successful answer from every member. Lumen rechecks the original conversations, replies, destinations and access before sending. It rejects oversized reviews instead of silently shortening the answers.
