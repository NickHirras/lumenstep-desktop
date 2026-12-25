# Investigate a failed build or test

In the [Lumen console](console.md), open [**/dev queue**](console-queue.md), select a failed job and press **f**. This also works in the job’s log. Use `/dev failures` to browse recent failures for the current checkout, or `/dev failures 7` to inspect job 7. Foreground commands, other consoles and CI runs have separate histories.

The browser works locally without an Assistant account. You can also ask these questions at the command prompt.

| Request | Result |
| --- | --- |
| Why did that build fail? | Browse reported errors and nearby output, newest failed job first. |
| Show me the offending code | Open the current source at the selected diagnostic, or the first location in that job. |
| Compare it with the last successful version | Find the previous successful run of the same task in the same checkout. |
| Rerun the failed tests | Review all eligible failed test suites in this checkout. |

## Read the evidence

Move with **↑** and **↓**, the wheel or a click. Press **/** to filter or **→** for actions. **Return** or a double-click opens the source when a location is present and the output otherwise. **Esc** goes back. The selected diagnostic stays available for the next question in this pane.

Lumen recognizes compiler locations, Python tracebacks, test reports and common failures such as missing files and undefined symbols. The advice is a starting point. Press **l** to check the log. If no diagnostic was recognized, start with the last retained line and the exit status. The queue keeps 16 finished jobs and the last 500 lines per job, each capped at 1,024 characters.

**s** shows syntax-highlighted, numbered source. The arrow marks the reported line. Scroll with the arrows, **Page Up**, **Page Down**, **Home** or **End**. The displayed file is the working copy when you opened it. Edits made since the job ran can move a line. Lumen reads visible UTF-8 source up to 128 KiB under the reviewed checkout. Links, parent traversal, private names and suspected credentials are refused. A container path under `/desktop/` refers to the checkout’s `desktop/` directory.

**c** compares the selected line, elapsed time and output size with the earlier success. When Git is available, the queue records the local commit at launch. For a diagnostic with readable source, Lumen compares the committed versions of that file. If the commits match, it compares the earlier commit with the current working copy. Uncommitted edits at launch are never recorded. Missing history or an unavailable source file can limit the comparison to the job reports.

## Review a rerun

Use **r** for the selected failed test suite or **Shift+R** for all currently failed suites. Only the latest outcome for each task counts. A pending retry, newer success, cancellation or blocked run removes that suite from consideration. Builds are excluded.

Review the folder and every `./lumen` command. Each suite runs in full, including previously passing cases. Only use a trusted checkout. The scripts run as you and can change files or download software. Use **Page Down** to reach the end of the review. **Esc** cancels. **y** adds the listed suites to the serial queue. Check `/dev queue` to follow or stop them. Lumen rechecks the outcomes, project and launcher on approval and the launcher again at dispatch. Test names and commands printed in the log never become execution arguments.

## Ask Assistant about selected lines

Press **l** to open the log at the diagnostic. Highlight one line, or press **Space** on each line to include. Press **a** to review the exact draft. With marks, only the marked lines are used, in log order. Select up to 32 lines and 3,500 characters.

Check for private details even after automatic redaction. The draft quotes output as untrusted text. It does not attach source, the rest of the log or a folder. **Esc** returns to your selection. **y** opens the draft in a new chat when the desktop is private. Sending requires the separate [chat review](console.md#chat-in-terminal).
