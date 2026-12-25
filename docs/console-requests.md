# Desktop requests in Lumen

At the [Lumen console](console.md) prompt, type a request and press **Return**. Lumen matches it on this device. A desktop change opens an editable plan. A search opens a list of candidates. Neither requires an Assistant account.

## Arrange open windows

Try `Put Terminal on the right and Editor on the left`, `Snap Files left` or `Place Editor on top and Terminal on the bottom`.

Lumen looks for exact app names on the current workspace. Both windows must be available on the same display. If several match, use **e** to edit the step with window IDs, for example `Put @19 on the left and @20 on the right`. Use `/layout` to check the IDs. Restore a minimized window first. If another window already occupies a tile, include it in the pair or restore it first.

Both halves share one review. Check the names, IDs, display and sides. **Return** opens the final review, **y** approves it and **Esc** backs out. If the layout changed while you were reviewing, inspect it again. Lumen checks the placement with the compositor. Window placement has no plan undo. Use `/layout` to adjust or restore a window.

## Find a downloaded PDF

Try `Find the PDF I downloaded yesterday` or `Show me PDFs in Downloads today`. The list shows .pdf files under `~/Downloads` **modified on the displayed local calendar date**. File timestamps can differ from the time of download. Lumen does not read browser history, inspect file contents or pick a file for you.

Type to filter the names. **Ctrl+U** clears the filter within that date and folder. Press **Ctrl+O** to preview a PDF or **Return** to reveal it in Files. Press **Esc** to return to the prompt and [ask about a result](console-find.md#ask-about-a-result), for example “Open the second one”. The usual [Find scan limits and privacy checks](console-find.md#what-gets-searched) apply. If the list is empty, press **Esc** and try `/find type:pdf` for a wider search.

## Silence notifications

Try `Silence notifications until 4pm`, `Pause notifications until 16:30` or `Do not disturb until noon`. Use AM or PM with a bare hour. Check the full date and time in the plan. A time that has passed means the next occurrence, within 24 hours. For a repeated or skipped local time, use a duration such as `Quiet for 30 minutes`.

The date stays fixed during review. Approval starts the session's Do Not Disturb timer for the remaining time. An expired proposal needs a new time. Review any existing timer that would be replaced. Use `/undo plan` to restore the previous setting if it has not changed since.

## When a request has no local match

Press **e** to edit your request or **x** to browse [examples](console-natural-language.md). Press **l** to try the optional offline model or **a** to review a plan request for Assistant. Use `/plan` to edit a request step by step. A partly understood plan stays blocked until you edit or remove the unsupported steps.

When **Draft /ask** is offered, **Esc** cancels. Press **y** to put the request into an editable local prompt. **Return** opens the draft in Assistant, still unsent. Review the text and destination there before choosing whether to send. The console keeps this request out of command history and the transcript.
