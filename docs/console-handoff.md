# Use a result from the Lumen transcript

At an empty [Lumen prompt](console.md), click a result heading to collapse or expand it. **Ctrl+E** toggles the last visible result. Folding a result keeps its output available for search, copying and pinned context. It never reruns the command.

Press **Ctrl+T** at an empty prompt or type `/transcript`. Select a result with **↑↓** or type a filter. Press **Enter** or double-click to expand it. **Space** also toggles the result unless you’re typing a filter. Use **Ctrl+E** with a filter in place.

Scroll with **↑↓**, **Page Up**, **Page Down** or the wheel. **c** copies the whole result. **Tab** puts a command back in the prompt for editing when it’s still in history. **Ctrl+G** [pins](console-pins.md) a supported result. Click the expanded heading or press **Esc** to collapse it. Press **→** in either view for more actions.

For builds and tests, open `/dev queue` and press **Enter** on a job to follow its log. The indicator shows when a job is active. Elapsed time and output bytes appear when space allows. They don’t predict how much work remains. With Reduce Motion the indicators stay still and results open and close immediately.

## Ask Assistant

* **Ask about this…** prepares a question about the selected result.
* **Explain failed command…** uses the command name and its first error line. Lumen offers it when the dispatcher reported a failure.
* **Summarize selected logs…** uses the entries in one selected `/logs` result. For a smaller excerpt, run a query such as `/logs --find supervisor --lines 10` first. The heading, filename and search arguments stay out of the draft.

The action opens a new chat with an **unsent, editable draft**. Review names and personal details before sharing. **Enter** shows the outgoing message. **Esc** returns to editing. Only **y** at the send review sends it to the selected provider. Sent messages remain in Assistant history.

Lumen quotes output as untrusted text. It never treats a line in the result as a command. It checks up to 80 complete lines and 16,384 characters, applies Terminal’s credential filter and hides lines that look like credentials, paths, email addresses or URLs. The draft fits within 4,096 characters. A shortened excerpt is marked. Filtering can miss personal details. Delete anything you want to keep private.

Only supported desktop and diagnostic results offer these actions. Private messages, file commands and command history stay local. A result whose start has scrolled out of the 600-row transcript loses its actions. Lumen hides the transcript and discards any workflow review on lock, screen sharing or loss of desktop status.

## Save steps without running them

Suppose you ran `/quiet 30m`, `/open Calendar` and `/open Mail`. Select the **last** result, press **→**, and choose **Save as workflow…**.

1. Type a new name, such as `Morning`. **↑** removes the oldest step and **↓** includes it again.
2. Press **Enter** to review the exact name and steps in execution order. Use **Page Up** and **Page Down** to read a long list. **Esc** returns to naming. Press **Esc** again to discard the draft.
3. Press **y** to save. An existing workflow keeps its name and contents. Choose another name if needed.

The list includes up to 32 consecutive successful results ending at the selection. Filtering the transcript does not change their order or skip intervening results. A failure, unsupported result or missing command boundary ends the sequence. Supported steps include simple app launches, appearance, Do Not Disturb, output volume from 0 to 100, mute, unmute and widget visibility. Device identifiers, file paths, free-form settings and output text stay out of saved steps. A successful launch request does not establish that the app finished starting.

Saving only creates a local workflow. Use `/workflow show Morning` to inspect it or `/run Morning` to open a separate run review.
