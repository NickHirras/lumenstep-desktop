# Local Git tools in Lumen

Select a trusted checkout root with `/project PATH`, then open **`/dev git`** in the [interactive console](console.md). Without a selected project, Lumen uses `LUMEN_SOURCE` or the folder where you started the console. A registered linked worktree works too. The existing `/git` queries remain read-only.

| Open | From Changes | What to do |
| --- | --- | --- |
| `/dev git status` | **r** refreshes | Select a file and press **Enter** to inspect its patch. |
| `/dev git diff PATH` | **Enter** | Use the exact project-relative name. Quote spaces. |
| `/dev git branches` | **b** | An asterisk marks the current branch. Press **Enter** for the selected branch’s history without switching branches. |
| `/dev git log` | **l** | Press **Enter** for a commit and its patch. Use **n** and **p** for older and newer pages of 100 commits. Merge patches compare against the first parent. |
| `/dev git commit` | **c** | Review the staged changes, write a subject or prepare an Assistant draft. |
| `/dev git worktrees` | **w** | Inspect worktrees, create a sibling checkout or change a linked worktree’s lock. |

Move with the arrows or wheel. Click to select, double-click to open, or use **→** or right-click for actions. **/** filters a list, including letters used as shortcuts. **Esc** goes back. After a refresh, select again if the previous target disappeared.

## Stage one change

A file with both staged and unstaged edits appears twice. **Changed** compares the index with the working file. **Staged** compares HEAD with the index. Directly opening a file with both shows the unstaged edits first.

At 76 columns and wider, removals appear on the left and additions on the right. A narrow terminal shows one unified patch. **n** and **p** move the hunk marker. Press **h** to review that hunk or **s** to review the whole file. New files, deletions and mode changes use whole-file review.

On a staged row the same keys offer **Unstage**. This reverses the selected patch in the index. Check for edits that exist only in the index before unstaging. The working file stays untouched.

Review the unified patch, scroll to the end and press **y** to confirm. **Esc** cancels. Pasting or pressing Return cannot approve a review. If the checkout, branch, HEAD or patch changes, refresh and review again.

## Prepare a commit

Press **c** in Changes. Check the staged patch, press **m** and type or paste a one-line subject. Press **Enter** to review the author, branch, subject and staged changes. **Esc** returns to the subject. **y** at the end creates a local unsigned commit without hooks. Use Terminal for repositories that require signing or commit hooks, detached HEAD, merges or rebases. The panel reads the Git name and email from the checkout, falling back to those fields in the user’s Git configuration.

For help with wording, press **a** instead of **m**. Check the exact prompt and staged text for private data. **y** opens an editable, unsent draft in a new chat. Check the destination in chat before sending. Copy a suggestion back into the subject field and review it like any other commit. The draft uses the file protections of `/review` and a 4,096-character prompt limit. Review it yourself for secrets in ordinary source files.

## Manage worktrees

In [Assistant](hig/assistant.md#git-and-worktrees), attach a checkout root, choose **Git**, then **Manage in Terminal**. This opens the Worktrees list in a separate interactive console with the chosen project. The equivalent command is `lumen dev git worktrees "/absolute/project path"`. It starts in the same place as `/dev git worktrees` after choosing the project. Press **Esc** to return to Changes. This requires the optional Git client.

Press **a** in Worktrees and enter a new branch name such as `sidebar`. Review the starting commit and sibling folder, for example `Studio-sidebar` beside `Studio`. An existing branch or destination stops creation. The new checkout starts from the current commit and leaves uncommitted edits in the original folder.

Open a linked worktree and press **k** to review locking or unlocking its registration. A lock protects the registration from pruning while a folder is temporarily unavailable. It does not prevent file edits. The panel never removes a worktree, prunes registrations, deletes branches or pushes.

## Scope and checks

The panel uses the local Git client with literal paths and disables external diff programs, text conversion, hooks, filesystem monitors and network protocols. Use Terminal for custom filters, configuration includes, unusual checkout layouts, non-UTF-8 content, binary staging, symbolic links, submodules or results above 256 KiB. If Git times out during a change, inspect the checkout before trying again. Agent sessions cannot apply changes.

Run `nice -n 15 python3 -B -m unittest desktop/test_console_git.py` from the source root. The tests use temporary repositories and a private home. They cover compact and wide layouts, pointer and keyboard navigation, partial staging, stale approvals, the unsent chat handoff, local commits and linked worktrees.
