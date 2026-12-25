# Ask about a selection in Lumen

Select something in an app, then press **Super+F12** or choose **Summon Lumen** in the desktop menu. Type `/selection` and press **Return**. Lumen shows the app and what you can do. It checks the connection and permissions without requesting the selection.

Press **Return** on the action to read the selection locally. You can also type a request directly at the summoned prompt to go straight to review.

| App | Try typing | What Lumen uses |
| --- | --- | --- |
| Files | Organize these files | The selected files in one folder. Review each path and the new **Organized** folder before moving anything. |
| Editor | Explain this code | Only the text selected in the editor. |
| Mail | Draft a reply to this email | The body of the selected, loaded message. Attachments, drafts and the outbox are excluded. |
| Calendar | What’s next on my calendar? | The next event after the selection on that day, or the first event on the selected day. Shows the date, time and title locally. |
| Terminal | Explain this error | The highlighted text in the active local pane. Select the error first. |
| Preview | Summarize this document | The current PDF page only. On a scan, recognize the page in Preview first. |

Use **↑** and **↓**, Page Up and Page Down or the wheel to read. **Escape** cancels. **Return** also cancels in review. To approve, press **Tab**, then **Space**, or click **Move** or **Save draft**. Calendar has only **Done**.

**Save draft** opens a new local Assistant conversation with the reviewed prompt and attachment. Review the provider and content in Assistant before choosing **Send**. Lumen sends no message, runs no selected command and makes no edits to the source. The saved draft stays in Assistant when you close Lumen. You can turn off the selection service in **System Settings → Actions & AI**.

**Move** creates a new folder in the same directory for up to 64 regular files. Existing folders, linked files, hidden paths and protected locations are refused. Lumen rechecks the paths, file identities and destination before moving. A conflict stops the operation. Check Files for any items already moved. There is no automatic undo.

## When a selection is unavailable

Use an app opened by this desktop shell. Keep one document window open in its process. If the shell restarted, reopen the app from the Dock. Ordinary terminals, remote consoles, agent sessions and other apps cannot request a selection. Older app or menu builds may lack the bridge.

Selections must fit the private channel and be at most 12,000 text characters. Shorten a long selection. Secure fields, private windows, restricted messages or events, encrypted PDFs, elevated or hidden-input terminals and likely credentials are refused. Check the review yourself for other sensitive text.

## How access ends

The shell binds the request to the focused summoned window, its original app, the workspace and this summon. The app answers through the private Actions socket only for its launching shell. The shell checks the processes at both ends. The console never reads either clipboard, scrapes window titles or gathers surrounding terminal output.

The review expires after two minutes. Changing focus, hiding Lumen, locking or sharing the desktop invalidates access. The shell checks the selection again on approval and rejects changed content or identity. Summon again and make a new request. The console keeps selection contents out of its command history, transcripts and recordings.
