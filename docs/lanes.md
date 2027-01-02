# Lanes

A lane is a worktree of the project for work outside the belt. A lane can ask you a question in its terminal.
If you resume an OpenCode research session, it can still ask you questions. Its subagents cannot ask you directly.

`/conveyor-belt:setup` asks if you want a fast lane and a research lane. On yes, it makes the lane. You can also make a
lane later with its `create` command, below. An existing lane keeps its worktree. A lane runs on the project's
engine and reads the main checkout's `.conveyor/project.json`, whatever commit the lane is at.

Existing Fast and Research lanes get web access on start. An older command that starts Claude directly
can need one restart in the Research lane.

- **Fast lane**, the owner's own worktree for a change made by hand. `conveyor.sh lane fast create` makes it.
  Add `--cli claude`, `--cli codex`, `--cli opencode` or `--cli antigravity` to check that CLI and its hooks.
  On creation and each time you open the terminal on the Board, Conveyor checks the shell in the worktree.
  It lists the folder, searches for text, then writes, changes and deletes a new file. It runs `git status`
  and makes a commit object without moving a branch. It checks that Git refuses a push. When you choose a CLI,
  its hooks must allow the work and refuse a push. Conveyor checks the model and route for `lane fast review`
  and asks the reviewer CLI for its version. It calls no model. If a step fails or times out, Conveyor
  shows the step and the reason and stops before the session starts. For `--cli claude`, the check also makes sure that
  the Conveyor plugin is on, [as for the Foreman](foreman.md). If it cannot be turned on, no session starts.
  Git can read from remotes over HTTPS, SSH and `git://`. The lane never pushes. Codex can use the network in Auto mode.
  `lane fast review` previews its change with the card reviewer. `lane fast land` lands it as one
  card, reviewed and tested as any card is. `lane fast reset` sets the lane to main once that card has landed. Only the
  owner can land and reset: both refuse in a Foreman session and inside a card.
- **Research lane**, read-only. `conveyor.sh lane research create` makes the worktree and prints the command to
  start the session, or skips without making the worktree when `cli` is `claude` and Claude Code is not installed. Use
  that command each time, or run `conveyor.sh lane research exec --cli <claude|codex|opencode|antigravity> [--model <model> | --default-model] [--mode <auto|yolo>]`
  to prepare the guards and start the CLI directly. If you omit `--model`, `exec` uses `lanes.research.model` when
  `--cli` matches `lanes.research.cli` (otherwise `--cli` requires `--model`). It keeps `lanes.research.effort` and checks
  that the model name is well formed for the selected CLI. With `--default-model`, `create` and `exec` pass no model and
  no effort, and the CLI uses its own. `lanes.research.cli` sets the
  default CLI for `create` and the first selection on the Board. Both `create` and `exec` pass Auto permission flags by
  default (`--permission-mode auto` for `claude`, `-c approvals_reviewer="auto_review"` for `codex`, `--auto` for
  `opencode`, `--mode auto` for `antigravity`). Pass `--mode yolo` to `exec` for YOLO permission flags
  (`--permission-mode bypassPermissions`, `--dangerously-bypass-approvals-and-sandbox`, `--auto`, or
  `--dangerously-skip-permissions`). Research guards stay active in both modes. Run `create` again after you change
  the lane or MCP settings.

Set `lanes.research` in `.conveyor/project.json` or in the host file (`$XDG_CONFIG_HOME/conveyor/host.json`, under the
matching project record's `lanes.research` alongside `worktree`). When both set values, the host file takes precedence
for `cli`, `model`, and `effort`; otherwise Conveyor falls back to `.conveyor/project.json`. If the host record changes
`cli` without setting `model`, Conveyor does not carry over the pack's `model` or `effort` from another CLI. A project
with `lanes.research` only in `.conveyor/project.json` works as before, and an invalid `lanes.research` in
`.conveyor/project.json` still reports its fault.

Research `create` and `exec` use the folder in `lanes.research.worktree` in the host record for this checkout.
If the build machine is another host and no local checkout matches, Conveyor matches the project's Git remote.
If the record has no folder or no record matches, Conveyor uses the folder at the top level of the host file,
then `<main checkout>-research`.

To save the choice for this machine without changing the project checkout, pass flags to `create`:

```sh
conveyor.sh lane research create [--cli <claude|codex|opencode|antigravity>] [--model <model> | --default-model] [--effort <effort>] [--new-folder]
```

`create` checks `--model` against the models that CLI reported on this machine (`clis.json`) and
checks `--effort` against the model's supported efforts, then saves `cli`, `model`, and `effort` to the host file
after setup finishes. If a first setup fails, Conveyor saves no choice. If a registered Research lane folder is on a
branch with tracked changes, `create` leaves that folder untouched, saves no choice, and reports the branch name and
number of changed files. Pass `--new-folder` to leave the existing folder untouched, create a new detached worktree
beside the main checkout (`<main checkout>-research`, or `<main checkout>-research-2` and so on when that path exists),
and register the lane at the new folder in the host file. Choose any `cli` installed on this machine, any
well-formed `model` for it, and an `effort` that the CLI takes. `lanes.research.cli` is the default CLI and the initial
selection.

On `create` and each terminal start, including on the Board, Conveyor checks the worktree with the selected CLI's
settings and guard. Each step has 15 seconds. If a step fails or times out, Conveyor names the step, shows the
reason and stops before the session starts.

1. The shell lists a folder, searches text and reads the Git log.
2. It writes, reads and deletes a test report, then checks network access. If the host is offline, Conveyor tells
   you and continues.
3. The guard must refuse a request to write to a tracked file.
4. The filer and `research-ask` must answer. The check files no issue and calls no model.

All four CLIs keep tracked files in the worktree read-only on disk. Shell commands can reach the network.
Commands have read-only access outside the lane's writable folders. You can run `git log` and
`git diff` in the worktree. The sandbox blocks `git fetch` there because Git needs to write to
the repository. The lane moves to the project's main at each start.
The lane saves reports in `reports/research/` and adds each one to `reports/research/INDEX.md`.
If Git tracks a file in that folder, the lane names the file and stops before it opens.
Move all tracked files out of that folder on the default branch and commit the move.
Run `conveyor.sh lane research create --new-folder`. If this was your first setup, include the same
`--cli`, `--model` and `--effort` values. Use the new launch command.
The old worktree stays at its earlier commit. If the host file has no record for this project,
keep the new launch command. `exec` still looks in the original folder.
You can still read earlier reports and their index in `reports/`. The lane leaves them in place.

The shell can connect to Unix sockets. A program behind a socket can write outside the lane's folders.
You can search the web and read pages with the CLI's tools or run `curl` and `gh api` in the shell.
Run `git clone` in the lane's folder, `reports/research/` or a private `TMPDIR`.
In Claude Code, Bash and the Edit tools can write in the session's scratch folder.
With the command that `create` prints, Claude Code saves the current folder in
`$TMPDIR/claude-<hex id>-cwd` in the session's scratch folder. If you start Claude Code directly,
it uses `/tmp/claude-<hex id>-cwd`. After `cd`, the next Bash call starts in the new folder.
For a shallow clone, use `--depth 1`. You can run scripts from a clone, use `python3 -c`, list
worktrees and stashes, and write reports with here-documents. Only run scripts you trust.
Git refuses a push from the Research worktree or a clone in the lane. This setting prevents mistakes.
It does not stop a command that changes the setting or uses the GitHub API through `gh`.

## Lane files

In Fast and Research, use `research-file` for new issues and body edits. A new issue starts held.
For example, run `research-file "Change the tabs" --mockup reports/research/tabs.html --attach notes.txt < body.md`.
Use `--edit <issue>` in place of the title to replace the body. Include the facts the builder needs.
For any existing file named by a path under `~` or `$HOME`, any untracked file under `reports/`, or an absolute path
outside a checkout of the project, pass `--attach <file>` or `--mockup <file>`. Repeat `--attach <file>` for up to ten
files. Other paths and text pass without a check.
The files stay on the build machine. The builder and reviewer get copies. Each part of a split issue
and each follow-up gets the parent’s attachments even if the parent has no mockup.
Write dependencies on their own line, for example
`Depends on: #7, #9`.

When the body names a path in `review.pageFiles`, even by filename alone, give the approved HTML
or use `--no-mockup "<reason>"`. On a body edit, this option removes the old approval and its view list.
The Foreman sees the reason. If you give neither, the refusal lists recent HTML files from the last 14 days.
For a design with several views, give each click path, for example `--view-click "Tests > Patterns"`.
Use `--view-click initial` for the view you see before the first click. Name the HTML page in the body
for the comparison and pictures. For a listed folder the filer uses its `index.html` when you name no page.
Use `--omit-view "<view>"` for a view you intend to leave out. The filer lists views still to cover.
Use `--last` on the final issue. It requires an issue or an explicit omission for each view.
The comparison clicks the same controls on the mockup and the page. The card uses the tools
from its Conveyor installation for the comparison and pictures.
Run `research-file --mockup-update <issue> <file>` for each open issue after the design changes.
The issue keeps its list of views.
The lane tells you once when a changed mockup belongs to an issue already built or closed.

In Fast and Research sessions with a Virtual Browser, saving a local HTML mockup in the reports folder opens it in the
Browser dock by itself, including when a shell command or subagent writes it. Agents save a complete page with the frame
first, then replace it from a temporary file in the same folder after each section, and pass that rule to any subagent
that builds the mockup. If you close the tab or run `cb-browser unwatch`, later saves do not open it again in that
session.

To send a Markdown spec to Plan, run `research-file --plan <spec.md>`. You can add `--title <title>`,
`--mockup <file.html>` and up to eight `--shot <file>`. The plan is made on the Conveyor host of this project, on this
machine or over SSH. No model runs, so it costs $0.00. The command prints the plan's id, the project and an
`Open in Plan:` address. Add that address to your Board's own address to open the plan.
To replace the spec of a plan, add `--update <planId>`. With `--rev <rev>` too, the update is refused if the plan
changed after that revision. An update changes only the spec, so it takes no title, mockup or screenshot.
Each file must be an untracked file under `reports/` or a file outside the project's checkouts. A path with
a symbolic link in it, a hard link, a file that is not a regular file and a file over the size limit of
[`plan seed`](commands.md) are refused.
If the connection to the host is lost, the command says that the plan is not confirmed. Look in Plan before you try again.

Every CLI runs shell commands through `research-bash` and checks issue filing. The guard blocks
edits outside the writable folders and edits to tracked files. To read an issue, file held issues or message
the Foreman, sessions use `research-file` through the filer outside the sandbox.
`research-file --view <issue>` prints the title, state, labels, body and comments as JSON.
Use an issue number from this project. The filer refuses issues from other repositories.
To ask another installed CLI or model for a
read-only review outside the sandbox, sessions run
`research-ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] < <prompt file>` or
`conveyor.sh lane ask` with the same flags. `research-ask` checks that the model name is well formed and that the CLI
takes the effort, refuses extra flags, and runs in read-only mode. You can run several requests in parallel.
Each gets its own answer. Antigravity starts in a separate folder with only the read-only hook.
Its prompt gives the full path to the lane. The Board lists the cost of these calls under **Research reviews**
in the **Cost** panel.

The Research lane keeps your MCP servers and the project's MCP servers enabled. An MCP server runs outside
the sandbox and can write outside the lane's folders. The guard lets tools it does not recognize run.

- `claude` is the default if you omit `cli`. It runs shell commands
  directly through `research-bash`. The printed command updates the shell path before Claude starts. If you start
  Claude directly, the start hook saves the new path for the next session. If Bash asks you to restart, exit
  Claude and run your saved command again.
  If Claude Code is not installed, `create` skips without making the worktree and
  `exec --cli claude` refuses to start. Install Claude Code or pass `--cli codex`, `opencode`, or `antigravity` with
  `--model` (or set `lanes.research.cli`).
  `exec` also makes sure that the Conveyor plugin is on, [as for the Foreman](foreman.md). If it cannot be turned on, no
  session starts, and `exec` shows the reason.
- `codex` passes Conveyor's Codex guard hook on the
  command line, so guard enforcement does not depend on `foreman setup`. The guard wraps each shell command in
  `research-bash` (keeping tracked files read-only and letting `research-file` reach GitHub and the Foreman through the
  filer outside the sandbox) and checks file patches.
- `opencode` uses a separate configuration folder outside the writable lane directory and Conveyor's
  guard plugin with the research-lane guard and filing checks. The guard wraps each shell command in `research-bash`. It
  skips other project settings. Give the model as `opencode:<provider>/<model>` and the variant as `effort`.
- `antigravity` starts `agy`. Its workspace hook runs the research-lane guard and filing checks and wraps each
  shell command in `research-bash`.

In either lane, give each issue a `Benefit:` or `Guards:` line. Under `## Done when`, list results you can verify,
one per bullet. Add `## Cause` for a fix. If you include `## What to build`, add `## Design`. Conveyor checks these
sections and any required `## Data` section before it sends the issue to GitHub. The same checks apply in any
session that files an issue in a Conveyor project.

On the Board and in Pulse, the Lanes view shows each lane's branch, commits ahead of main, uncommitted files and last
activity. Conveyor reads the last activity from the most recently updated session in that worktree across Claude Code,
Codex, OpenCode and Antigravity.

For Antigravity, Conveyor checks `~/.gemini/antigravity-cli` and the directory you set in
`ANTIGRAVITY_APP_DATA_DIR`. When you start a top-level session with Conveyor hooks, Conveyor records that
directory if the path is absolute and the directory exists. The Board reads up to 32 recent directories
from `$XDG_STATE_HOME/conveyor/agy-data-dirs.json`. If you leave `XDG_STATE_HOME` unset, Conveyor uses
`~/.local/state`. A directory drops off the list after 30 days without a new session.

## Stage only the files you changed

In a marked Foreman session or a Fast lane worktree, use `git add -- <file1> <file2>`, then `git commit`.
The Git hook blocks commands that can include someone else's edits, such as `git add .`, `git stage -A`
and `git commit -am "message"`.

The hook checks the command you enter. It cannot see inside scripts or expand Git aliases.
If it cannot tell where a `cd` or `git -C` leads, it treats the folder as a possible Fast lane.

Interactive Claude Code, Codex, OpenCode and Antigravity sessions run the same shared Bash and file-edit guards from
`hooks/hooks.json` in Conveyor projects. These guards block destructive Git commands, forbidden shell writes,
unreviewed deploys, unapproved dependency additions and unlogged ruling citations.

In a Research or Fast lane, you can use `systemctl` to restart or stop `conveyor-machine.service`.
This interrupts active cards across all projects on the machine. The guard blocks both commands
in card sessions and in the main checkout, including the Foreman. Use `conveyor.sh machine-restart`
to wait for active cards to finish before the restart.

After a `cd`, the shell guard checks relative paths from the new folder. This includes writes from Python and
Node scripts in here-documents. A `cd` in a subshell changes the folder only inside that subshell.
If a command before `&&` can fail and skip a `cd`, the guard checks both possible folders after the list ends.
If `cd lib` fails in one of those folders, the guard keeps that folder when the shell skips the next `&& cd`.
Read-only tools skip these guards.

## When a lane moves to main

When a Claude Code, Codex, OpenCode or Antigravity session starts in a lane, the lane gets the project's main from
origin first. In the research lane, that session start also gives the session the research lane rules: where to write
reports, how to file held issues and how to send a message to the Foreman. A session that goes on after a compaction
does not start again, so its lane does not move.

- The research lane updates tracked files, including those in `reports/`, and keeps them read-only.
  Your untracked reports stay in place.
- The fast lane moves to origin's main only when it has none of your work: no changed file, no new file that git does not
  ignore and no commit that main does not have. Otherwise it stays, and the start tells you how many commits behind main it is. Bring main
  in yourself with `git merge origin/<branch>` or `git rebase origin/<branch>`. The lane never merges, rebases or
  pushes by itself.

The start tells the session where its code is. When origin cannot be reached within 20 seconds, the lane stays where it
was, and the start gives its commit, its date and the reason.

## Send a message to the Foreman

A session in a lane can send a message to the project's Foreman: a finding, a question, or a card to file or watch.
The session's start tells it the command.

- In the fast lane: `conveyor.sh lane fast tell '<message>'`. It works only in the fast lane's checkout.
- In the research lane: `research-file --tell '<message>'`. It works across Claude Code, Codex, OpenCode and
  Antigravity through the filer outside the sandboxed shell.

The message comes to the Foreman in its next wake, as one line that names the lane. When no Foreman runs, it comes at
the Foreman's next start. A message is one line. A long message is refused: write a report and send its path.

## Call other CLIs, models, and agents

In a fast or research lane, you can ask the CLI to split work among subagents.
You can also use its step list if the CLI offers one. The same lane rules apply to each subagent.

On 2026-12-25, a subagent in each CLI tried to append to a tracked file in a research lane.
It also tried to change the file with an edit tool. All four files stayed unchanged.

| CLI | Shell attempt | Edit attempt |
| --- | --- | --- |
| Claude Code 2.1.357 | Claude Code required approval. | The lane guard refused Edit. |
| Codex 0.180.0 | Bubblewrap could not start. | The lane guard refused `apply_patch`. |
| OpenCode 2.6.7 | Bubblewrap could not start. | The lane guard refused `edit`. |
| Antigravity 1.6.4 | Bubblewrap could not start. | The lane guard refused `edit_file`. |

The host blocked new Linux namespaces. The check confirmed that the shell and edit calls reached
the hooks. It could not show a running sandbox blocking a write. Codex used its read-only sandbox
for this check, so its shell read also failed.

A lane session started from the Board's `/terminal` keeps the project's engine `bin/` folder first on `PATH`. When
`SHELL` is a POSIX shell (`sh`, `bash`, `zsh`, `dash`, `ksh`, `ash`, or `mksh`), it loads your login shell `PATH`
first. Non-POSIX shells such as `fish` keep the terminal service's `PATH`. The terminal service forwards
`XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `ANTIGRAVITY_APP_DATA_DIR`,
and `ORCA_CLI_COMMAND` when they are set. That lets lane sessions find and authenticate other installed CLIs such as
`codex`, `claude`, `agy`, `opencode`, and `orca`.

- In the fast lane, call another installed CLI or agent directly on `PATH`, or run
  `conveyor.sh lane ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] < <prompt file>`
  for a validated read-only review.
- In the research lane, run
  `research-ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] < <prompt file>`
  (or `conveyor.sh lane ask` with the same flags) to run the query outside the sandbox in read-only mode.
  Tracked files stay read-only, and issues filed with `research-file` still start held.
