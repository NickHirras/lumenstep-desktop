# Queue a build or test in Lumen

In the [console](console.md), enter `/dev queue` to see jobs from all tabs and panes. Press **a** to add a job. Use the arrows or wheel to select a task, then **Return** or double-click to review it. To go straight to review, enter a command such as `/dev queue build`, `/dev queue kit-test` or `/dev queue packages`.

## Review before starting

Check the working directory and the exact `./lumen` command. The queue uses the pane’s [selected project](console-project.md), then `LUMEN_SOURCE` or the folder where you started the console. Only use a trusted LumenStep checkout. Its scripts run as you, can download software and can change files. The queue accepts one of the named build or test tasks, without extra arguments. Installation and interactive tasks are unavailable.

In a small terminal, press **Page Down** to reach the end of the review. **Escape** goes back without adding anything. **y** approves this one job. It starts as soon as the preceding jobs end, even if one failed. Lumen rechecks the checkout directory and launcher on approval and again at launch. A replacement blocks that job. Review it again to run the new version. The queue uses the live working tree, so changes to other source files can affect a waiting build.

## Follow a job or stop it

* Press **Escape** to leave the list, or switch tabs. Approved jobs continue in the same console. Reopen `/dev queue` from any pane.
* Select a job to see recent output. **Return** opens its log. Use the arrows, **Page Up** or **Home** to read earlier output. **End** follows new output. Elapsed time and bytes received reflect the running command. Check the exit status for the result.
* Press **x** on a running or waiting job and review the cancellation. **y** stops that job. **Escape** keeps it. If a waiting job starts during review, check its new state before canceling. Other approved jobs continue. Inspect partial output before trying again.
* Open `/activity` for outcomes. The Command Center and Activity leave out working directories and log text.

The console accepts up to 16 pending jobs, including the one running. It keeps the most recent 16 finished jobs in memory, with up to 500 lines of output per job and 1,024 characters per line. Closing a panel or tab leaves the queue running. Finish or cancel jobs before closing the last pane. Jobs and logs do not reopen with a saved tab layout.
