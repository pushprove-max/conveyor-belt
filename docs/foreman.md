# Foreman

By default, the Foreman runs in Claude Code in a project's main checkout. It watches that project's Conveyor and brings you
what needs you: blocked cards, changes that wait for your yes, stuck cards and push errors. There is one Foreman per
project.

Run `conveyor.sh foreman --cli <name>` to select `codex`, `opencode` or `antigravity` for this
session. Use Codex 0.177.0, OpenCode 2.4.0 or Antigravity 1.5.25 or later. Conveyor checks the first
`X.Y.Z` in the output of `--version`. If the version is missing or too old, the current Foreman keeps the role.
Use `conveyor.sh foreman --cli claude` to start Claude Code.

When the project builds on another machine, each start first brings the clone on this machine up to date. Conveyor
fetches the branch that `defaultBranch` names in `.conveyor/project.json` and moves the clone forward to it. It does not
move the clone in these cases:

- The clone is on another branch.
- A file that Git tracks has changes.
- The clone has commits of its own.
- A file that Git does not track, or ignores, is in the way of a new one.
- The fetch fails or takes more than 15 seconds.

The Foreman then starts on the files that are there. One line gives the reason and how many commits the clone is behind.
Conveyor never stashes, resets or merges your work. On the build machine it does not move the checkout, because the loop
uses it.

If the build machine does not answer, **+ New terminal** still starts a Foreman in a copy that is already here. The page
shows why the build machine could not be read. If the Board has no saved Git address for the project, it first asks you to
confirm the address of the copy.

The hooks of all four CLIs need the Conveyor commit that the project uses. If that commit is not on this machine,
the start installs it. If a step of that fails, no Foreman starts, and the shell or the new terminal shows the reason.
Your own Codex, OpenCode or Antigravity session in the project then runs its hooks. In a Foreman that
`conveyor.sh foreman --cli` starts on one of these three, the CLI's hooks stay off. Conveyor itself runs the shell guards
before each action and delivers the wakes.

A Claude Code Foreman gets its role from the Conveyor plugin. Before the session starts, Conveyor asks Claude Code
whether the plugin is on in the project's folder. If it is on, no file changes. If it is not, Conveyor turns on the
plugin that the Board's own project uses on this machine. It writes the `enabledPlugins` entry in the main checkout's
`.claude/settings.local.json` and keeps the other settings in that file. If Git does not ignore the file, Conveyor adds
it to `.git/info/exclude`. The check calls no model. Conveyor never installs the plugin. If the plugin cannot be turned
on, no session starts, and the shell or the new terminal shows the reason. If the Board's own project has no Conveyor
plugin on either, run `/plugin install conveyor-belt@conveyor-belt` in Claude Code there and start the Foreman again.
If Git tracks `.claude/settings.local.json`, Conveyor does not change it: run
`git rm --cached .claude/settings.local.json` first. The session also does not start when the Claude Code settings
turn off the plugin's hooks with `disableAllHooks` or `allowManagedHooksOnly`. The reason names the settings file.
With `--bare` or `--safe-mode`, Claude Code runs only the hooks of plugins that your organization's managed settings
turn on. Such a start is refused unless those settings turn on the Conveyor plugin. The same applies to
`allowManagedHooksOnly`, and to `disableAllHooks` outside the managed settings. Your organization can deliver those
settings from a server, in a macOS configuration profile or in files. Conveyor does not read settings that a
`policyHelper` program computes.
The check uses the `--setting-sources`, `--settings`, `--plugin-dir` and `--plugin-url` that you give to this start. If
one of the last two loads Conveyor, no file changes. In a shell, Conveyor finds the
Board's own project only after the Board has started once on this machine under your user, as a service or in the
foreground. Codex, OpenCode and Antigravity do not use the plugin.

Codex and OpenCode use a read-only copy of your usual `auth.json` unless you signed in
to the private profile. Antigravity can use your system keyring. Conveyor passes
`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY` and `OPENROUTER_API_KEY`
from your shell to the CLI. Codex uses `OPENAI_API_KEY` only when it has no `auth.json`.
Conveyor keeps hooks, MCP servers and plugins separate.
To sign in to the private profile for `codex`, `opencode` or `antigravity`, run
`conveyor.sh foreman login --cli <name>`. Then start the Foreman again.
In an interactive terminal, `conveyor.sh foreman --cli <name>` also offers to run that sign-in
and continues into the Foreman when sign-in succeeds.
Codex uses a read-only sandbox.
The picker sends your answer back to the same thread. Use `--new` to start a new thread.
Waiting for a wake costs no model turns. Each step that asks the model what to do next uses a turn.

OpenCode v2 uses a private server with native tools off. It ignores project settings and the card plugin.
Before it sends a wake or an answer, Conveyor checks the session ID in the private profile.
If the session is missing, run `conveyor.sh foreman --cli opencode --new`.

Antigravity checks start with `agy` 1.5.25. Each prompt names `agy` and the saved conversation ID
or says `new`. Conveyor blocks native tools in a private folder and leaves the project's hooks alone.
If the ID changes, a permission prompt stalls the turn or no successful result arrives, the wake
stays in the queue. If the conversation is missing, run `conveyor.sh foreman --cli antigravity --new`.

For interactive Antigravity, check the Foreman on the Board or in `/pulse`. `Watching` means the
chat can receive wakes. `Watching · Chat disconnected` means monitoring continues without the chat.
When wakes wait, you see how many. If monitoring stops, you see how many wakes Conveyor saved.
Run `conveyor.sh foreman status` to see the same details on the delivery line.

To test an older build, get the owner's approval for a [live check](../CONTRIBUTING.md#foreman-live-check)
in a disposable project.
Use one conversation, one synthetic wake, one terminal
answer and one resume. File no real issues. Record the version and compare the conversation ID before
and after resume. Check the ruling log for only the terminal answer. Check that no inherited tool ran
and that a second holder could not act.

In a terminal, the Foreman shows the project, its role name and a live summary. The summary names each
source it could not read. A fresh claim uses the Board's Open at start setting. Resume and `/clear` leave
the Board alone. The Foreman reads the rules and state again for each message or wake. Each step gets
the rules. Opening the terminal or clearing the conversation costs no model turn.

Leave the terminal open to receive lane messages and other belt events. If a question is open, the
messages wait for your answer. The Foreman saves the batch in `last-wake.txt`. It removes those
messages from the queue when it accepts the reply. If the terminal closes first, the next Foreman
gets the pending messages.
Only Claude Code sends cache pings and renews its hook. Usage alerts show Claude usage.
The prompt names the CLI and shows the Conveyor, limit and alerts watchers. Claude Code also
shows the idle watcher in `/pulse`. If Claude returns no usage, the limit watcher can use the
active account's last reading for up to 30 minutes or until the weekly reset, whichever comes
first. The alert says when it uses a saved reading. If neither reading is available, you see
`Claude limit unavailable`. The delivery status, last poll and waiter status follow the watcher list.
When the project changes engines, the terminal finishes the current call and reloads with the
same role. If the install is missing, the messages stay in the queue.
If a watcher stops four times in an hour without a report, the terminal shows `WATCHER DOWN`.
The waiter starts that watcher again after one polling interval.

The prompt shows the auto mode and the number of decisions. When auto is off, the count is from
the last run. Type `/auto` for status. Use `/auto narrow` for answers you gave before or `/auto on`
for all eligible decisions. Both check the open questions at once. Reserved questions stay open.
Type `/auto off` for a summary and the log path.

Type `/away` to use the rules in the file that `foreman.away` names in your host file. If the file
cannot be read, nothing changes. These rules give the Foreman no new permissions. Use `/back`
to stop using them. They also stop when you type `/auto off` or leave the terminal.

You can ask about token usage, password tests or reasoning effort and refer to `stdout` and `stderr`.
The terminal Foreman pauses if it finds credentials in a message, a belt wake, an answer or an edit.

When the Foreman asks a question, the Board shows the same choices. Press a number to select an option.
For several choices, press each number once. Press Tab to type an answer or add a note to several choices.
Press Enter to confirm. The terminal shows the ruling ID. Escape cancels without approval.
If you type a message instead, the Foreman declines the question and reads your message.
If you close the terminal, the open question comes back when you restart. An answer on the Board takes
precedence over a later answer in the terminal.

The terminal Foreman can read files that Git tracks in the group's projects. You need not name the path.
Git must also track plans, reports, HTML mockups and images. The Foreman refuses private paths such as
`.env`, `.ssh` and `.git`. It does not follow symbolic links.
The Foreman reads up to 65,536 bytes of text at a time. Codex and Antigravity can take a tracked
PNG, JPG, JPEG or WebP image up to 10 MiB. The Foreman gives the CLI a private copy for that step.
OpenCode tells you when it cannot inspect an image.
The Foreman can also read the installed manual, a procedure by heading and its own notes.
It records the path, size and time of a read. It leaves the file contents out of the turn log.

Ask for status across the group or name a project and a blocked card to check. The terminal Foreman
can also check an issue draft, show repeated findings and check whether the pack needs a commit.
For release prep or a release, the terminal Foreman asks you to approve the command. You can
choose **Approve** or **Decline**. The project rules set how and where the tests run.
For a pack commit, check the changes in the question. If they change, choose again. When you land
a branch, give consent for its lint policy files only if you ordered those changes too.

For a blocked push, the terminal checks the named fix card. You can approve a retry, resume the
loop or use **Push now**. At startup and once a day the waiter checks the date of each project's
last pitfalls report. After seven days it runs the check again. You get one question per proposed rule.

The terminal checks each proposed retry against the project's current standing rules. For an eligible
review block, it retries once and shows the **Done without asking** line, even when auto is off.
It records `review-retry` as the standing rule in `turns.jsonl` before it sends the retry.
It can also stop a slow push under `push-stop`, with the reason in its own words, and shows the **Done without asking**
line. While `push-stop` is off, or when the reason names anything that `auto.reserved` holds, only you can
stop a push. It can also use [Push anyway](#standing-yes).
For other retries, decisions, shut, hold or release, check the project, machine and arguments in the question.
Select **Approve** to allow that action once. Typing the word does not approve it.
You can also type `hold <project> <issue number>` as your whole message. That order can only set a hold.

You can ask the terminal Foreman to file an issue, an issue about a test file, a card or a release fix.
Check the project, title and body before you approve. The Foreman shows the issue link or local card ID.
The work stays held until you approve a release. If the command fails after it prints a link, check
that issue before you ask for another. The terminal does not repeat the filing.

The terminal Foreman can change its own `state.md`, `rules.md` and `owner-way.md`. A rule or profile
line that it adds or changes must quote your answer and cite a valid ruling that no other line in
that file uses. You can give the answer in your own words without a special question. To delete a
line, the Foreman must match it with its valid ruling citation. A void ruling does not count.
The Foreman can append an issue number to
`await-<project>.txt` to wait for it or a negative number to cancel. If the issue closes without
landing, the watcher tells the Foreman once and ends the wait. It checks older pushes first.
If the issue number is higher than any open or landed issue in the snapshot, the watcher keeps
waiting for evidence of a push or a later issue list. The Foreman cannot edit the checkout.

If the Foreman driver cannot confirm which conversation answered, it pauses and leaves the work pending.
It ignores progress messages. It accepts one final request after the CLI exits successfully. Each step has
5 minutes and 4 MiB of output. A turn has up to 32 steps, including corrections. If the driver reaches a
limit, check the pending work before you try again. The driver does not retry the step.

If the terminal closes during a write, the Foreman checks the call on your next message. If it cannot
confirm the result, it shows the call and waits. Check the change where it should appear. Enter
`/settle <number> done` if the change took effect or `/settle <number> absent` if it did not. Neither
command repeats the write. Then enter your next instruction.

The Foreman keeps pending calls in `turns.jsonl` in its state folder, even after `/clear` or a takeover.
At 16 MiB it removes old turns before it starts another. If the file stays full or a line is damaged,
the Foreman stops and names the file. Keep the file until you have checked the outstanding work.

## Start it

Set it up once with `/conveyor-belt:setup --foreman`. On a project that already has `.conveyor/project.json`,
`conveyor.sh setup --foreman` runs alone without asking the whole-project setup questions. If `settings.json` is not in
the Foreman's folder yet, `conveyor.sh foreman --cli claude` (and **Take over** in `/terminal`) writes it from the
host file's `foreman.compactAt` and `foreman.subagentModel` and creates `state.md` if missing. Then type `/conveyor-belt:foreman` in a session in the main
checkout. You can also say "start your role" (or "you are the Foreman") as the whole message. These words do nothing in
a worktree, or in a checkout that is not a Conveyor project.

`foreman.sh claim <session-id>` starts the waiter as soon as the session takes the role. The watchers can run
even when the session has no Stop hook.

For an interactive Codex session, run `conveyor.sh setup --foreman` after you install `codex`.
If `codex` is on your path or `~/.codex` exists, setup adds five hooks to `~/.codex/hooks.json`.
If you set `CODEX_HOME`, setup uses that folder instead. It keeps your other hooks.
In a project with an installed engine, the hooks give Codex the Foreman instructions and start the waiter.
Before tool calls, they run the shared Bash and file-edit guards from `hooks/hooks.json` and check Bash commands that
file issues. Say “take on the Foreman role” to claim the session.
`codex exec`, other headless runs and subagents skip the startup instructions and leave the Foreman in place.
Conveyor runs `codex queue --resume` to wake an idle Codex thread.
Before each wait, the Codex relay checks which version the project uses.
If that version is installed, the relay uses its waiter. Otherwise it keeps the current waiter.
If three attempts fail, Conveyor saves the wake for your next prompt and pauses sends until you receive it.
If Conveyor cannot run `codex`, you receive wakes at the end of a turn or on your next prompt.
The terminal Foreman uses a private Codex profile with hooks off.

For interactive OpenCode v2, run `conveyor.sh setup --foreman`. If `opencode` is on your path or
`~/.config/opencode` exists, setup installs `~/.config/opencode/plugins/conveyor-foreman.js`.
If you set `XDG_CONFIG_HOME`, it replaces `~/.config`. In a project with an installed engine,
the plugin gives a new top-level session its Foreman instructions. Before tool calls, it runs the
shared Bash and file-edit guards from `hooks/hooks.json` and checks shell commands that file issues.
After shell calls, it holds filed issues in Conveyor and surfaces hold warnings in session context.
Read-only tools skip these checks. Say “take on the Foreman role”
to claim the session. In a Foreman session, the plugin checks the waiter at each step and tool call
and listens for wakes even while the session sits idle. In other sessions, it checks the role again
on a new prompt or when the session goes idle after a turn. If OpenCode refuses a wake three times,
the plugin saves it for the next turn and pauses sends until the wake leaves the queue.
The terminal Foreman keeps its private OpenCode profile.

If Antigravity cannot use your keyring, run `conveyor.sh foreman login --cli antigravity`.
It starts `agy` in the private Foreman profile in your terminal. To use an API key instead,
set `modelProvider` to `gemini` in the settings file the Foreman names and set `GEMINI_API_KEY`.

For an interactive Antigravity session, run `conveyor.sh setup --foreman` after you install `agy`.
If `agy` is on your path or `~/.gemini/config` exists, setup adds the `conveyor` group to
`~/.gemini/config/hooks.json`. It keeps the other groups. The hooks give the session its Foreman instructions,
run the shared Bash and file-edit guards from `hooks/hooks.json`, check commands that file issues and deliver wakes.
Antigravity runs
`conveyor.sh foreman wait --session <id>` in the background. You can keep typing.
When work arrives, the command prints the wake and ends. The live chat streams the reply
and shows its usual pickers. An idle server restart can stop the wait. Send a prompt in the
same chat to pick up saved wakes if it still holds the role.
Interactive Antigravity subagents leave the Foreman role with their parent session.
The wait checks in every 15 seconds. While it checks in, monitoring stays active without
new user input. New user input starts or resets a four-hour activity clock. Before the
lease expires, any tool call or settled wake also resets it. When the wait ends to deliver
a wake, monitoring stays open for 15 minutes even after that four-hour clock runs out.
Otherwise, after a minute without a check, the watchers keep saving wakes for up to 90
more minutes, unless that four-hour clock has run out. Saved wakes stay on disk. Another
chat can take over at once.
Run `/conveyor-belt:foreman off` to stop watching now.

For unattended work, leave `conveyor.sh foreman --cli antigravity` running in a dedicated
terminal. If the chat still holds a live lease, type `Take over` when asked. After the lease
expires, the terminal takes over without asking. The old wait loses access to the queue.
The terminal starts its own conversation and picks up saved wakes. It needs no chat input
to keep watching. If the terminal exits and no other session takes over, run the same
command again to resume its saved conversation and pick up pending wakes.

The hooks run only when the project selects an installed engine version. The terminal Foreman uses its own settings.

When the background waiter queues a wake for your next prompt, Conveyor can show a desktop
notification on macOS or on Linux with `notify-send`. It shows only the number of wakes waiting.
Conveyor alerts you once for each set of waiting wakes. If the chat is listening, Conveyor gives
it 60 seconds to confirm receipt before it alerts you.
You can [turn off desktop notifications](../conveyor/README.md#foreman) before you start the Foreman.

A new session in the main checkout takes the role when no session holds it, or when the session that holds it is gone.
Claude Code subagents skip this step.
When a live session holds it, the new session asks you whether to take it over (`conveyor/README.md`, Foreman).
The session that takes the role says so in one line: `This session is now the Foreman: …`. When the host file gives
the Foreman a name in `foreman.name`, the line shows it in brackets: `This session is now the Foreman (Ada): …`.
The session stays the Foreman when you continue or resume it, and after `/clear` in it. `/clear` in another session
does not give it the role. `/conveyor-belt:foreman off` ends the role, and it stays off after `/clear`.
You can run it from a new session if the Foreman stops. A session that lost the role cannot end it for its successor.

The Foreman's session is named `<project> - foreman` at its start, for example `conveyor-belt - foreman`. A Foreman of
several projects uses the name of the first one. A session that takes the role with `/conveyor-belt:foreman` gets the
name when you send your next message. A session that is not the Foreman gets no name from Conveyor. `/conveyor-belt:foreman off`
ends the role but leaves the name.

The Foreman keeps its saved state in `state.md`, in the Foreman's folder (`foreman` in the folder that
`conveyor.sh state-dir` prints). The line of a finished item starts with `- DONE`, or ends with ` - DONE`. Each try to end a turn, and each
start, moves those items, with their indented lines, to `state-archive-<date>.md` beside `state.md`. If that move
fails, the first try to end the turn is refused with the error.

On macOS, the Foreman keeps the old `state.md` as a hidden `.state.md.before-archive.*` copy for at least seven days.
At each start and stop, it checks the copies against the hashes in their names. If a hash differs, the Foreman
reports the file. It deletes a matching copy only if its status last changed more than seven days ago.

The cap on the saved state counts only its open lines, not the `- DONE` items. The cap is 8,000 bytes. When the open
lines go over the cap, the first try to end the turn is refused, with a request to cut them to 5,500 bytes: mark the finished items and make the rest shorter. The next try
ends the turn. The same first try is refused when an open line waits on something that is over: an
issue it waits on that is no longer open, a commit it waits on that origin has, or a path it says to remove that is gone,
on this machine and on the build host. These are the waits that a line can say:

- `after #<n> lands` (or `once`, `when`, `until`, `till` in place of `after`; `landed`, `closes`, `is closed` in place of
  `lands`), and `close #<n>`: the issue it names.
- `after #<a>, #<b> and #<c> land`: each issue in the list.
- `after it lands`, `after both land`, `after each lands`: each issue that the line names. A line that names no issue
  is never refused.
- `once origin has <sha>`: the commit, when a branch of `origin` in the project's checkout on this machine has it, as
  that checkout last fetched it. With the Foreman on your own machine (below), this is your checkout of the project.
- `remove <path>` (or `remove the worktree <path>`, `clone`, `folder`, `file`): the path.

A line that names an owed check has the word `OWED`, in capitals, and `check`, `beside`, `compare` or
`list differences`. Such a line is never refused when its issue closes, as the check is still to do. A try to end a
turn moves it to the archive only after the Foreman marks it done, with `- DONE` at the start of its line or
` - DONE` at the end. When an issue that the line names lands, the watcher wakes the Foreman with
`a check is owed for #<n>: <the line>`. You get this wake one time for each line and issue, and you do not add the
issue to the awaited issues for it. An issue with a project name before it, as `alpha #7`, `alpha's #7` or `alpha issue #7`, belongs to that project only.
An issue with a repository (`example/alpha#7` or `example/alpha #7`) or an issue link (`.../example/alpha/issues/7`)
belongs to the record that holds that repository only. If no record holds that repository, that issue matches no project.
An issue with no project, or with a name that is not a project of the group, belongs to each project of the group.

A wait on two or more issues is over only when each of them is closed. The request names each line and why. The open issues come from the last
status that the Foreman kept of each project of its group. While one of these projects has no kept status with a list
of its open issues, no issue is checked. Each project's status is a limit of its own, as issue numbers are per
project: an issue that has a higher number than all the issues in any one of these statuses is not checked on a line
of an item that you wrote in the minute that status was made or later, or of an item with no date, as the issue can be new in that project. So `#13` can be skipped
because alpha's status ends at `#7`, also when beta's status lists `#20`. An indented line continues the item above
it and has that item's time: a line that you add later to an item dated before the minute of the status is checked. The issue
is checked once each project of the group has a kept status made after the minute of the item ended.

Claude Code keeps the output of a hook over 10,000 characters out of the session. So the Foreman's start sends its text
in three outputs, each kept short. The first holds the fixed text, the rules of auto mode, the standing kinds of routine
and the live summary. The live summary gets only the room that the text before it leaves, and is cut
at a whole line. A note that a project's snapshot gave as it was read shows as `<project>: <note>` and is never cut. Run `conveyor.sh foreman status` for the full status of the cards. The Board's Needs you panel shows
all open decisions. The start does not hold the Foreman's steps for a release's suite, a pack that is not committed
and a card that waits for main. It names a command that prints them, and the Foreman runs it when one of them comes
up. The start's Procedures line tells the Foreman to run `foreman.sh procedures "<section>"`, with the section for that
step. The command prints only that section: its `## ` heading line and the lines up to the next heading. Case does not
matter, but the name must be the whole heading text. For a name that is not a heading, the command prints nothing and
exits with code 2. On stderr it prints `no section "<name>"; sections:` and then each heading on its own line.
`foreman.sh procedures` with no name prints the whole file.
The owner rules include rule 17, on reading little, as each read stays in the Foreman's context. The Foreman reads
one procedures section and not the whole file. It does not read `state.md` whole, as the start has it: it finds a
line with `grep -n` and changes it with Edit. A `sed`, `git diff` or `git show` read is 40 lines at most. It starts a
mockup from a copy of the nearest page.
When the rules of auto mode and the standing kinds leave no room for the live summary, the start
puts them in `start-rest.md` in the Foreman's folder. A start or claim that also holds the rules does the same when
the move lets a larger set of the saved state and the rules fit. The sets, largest first: the saved state, the owner
rules and `rules.md`; the saved state and the owner rules; the owner rules only. When the move gives more room but the
same set, the text stays where it is. One line in their place tells the Foreman to read that file now.
When the first output holds the saved state (see the third output below) and the state does not fit with the rest, the start leaves it out and
has one line in its place that tells the Foreman to read that file now, with its path. The second, a SessionStart
hook of its own, holds the project's `rules.md` from the Foreman's folder, and only in the Foreman's session: any other
session gets no rules. A `rules.md` that is too long for its output is cut at a whole line, and the last line names
the file and tells the Foreman to read the rest. When you make a running session the Foreman, no new start follows, so
the claim prints `rules.md` after the rest, cut the same way to what the limit leaves. A project whose plugin and
Conveyor commit are of different versions still gets its rules: when the plugin lacks the second hook, the first
output holds `rules.md` after the rest, cut the same way. When the Conveyor commit is older than the second hook, its
start holds `rules.md` before the rest when the whole fits, and otherwise has one line in its place that tells the
Foreman to read that file now.
When a running Foreman's session already holds the mark, a resume gives the rules without waiting for the rest of
`start` to finish; if the session takes the mark during a slow `start`, the rules hook stops waiting as soon as the
mark is written (and waits long enough to cover `start`'s `claim.lock` wait). When the project moves to a Conveyor
commit whose `owner-rules.md` text differs from the text the session last got, the new owner rules are sent once at
the next prompt (`foreman.sh words`) or automatic wake (`waiter.sh` for Claude, Codex and OpenCode, and reactive
`PreInvocation` for Antigravity), with a first line saying they replace the earlier ones. The check and write run under
`claim.lock` and store the digest in `owner-rules-digest` beside the session mark, so concurrent prompts or wakes send
the change once. With no change, nothing extra is printed. A session with no digest entry for its ID (for example,
started before digest tracking) receives the current rules once and saves the digest; an embedded start that could not
fit `owner-rules.md` keeps a matching digest for the same session and otherwise writes `pending` so the next prompt or
wake delivers it. A Claude wake saves the new digest once the next Stop or prompt confirms the wake was not refused; a failed commit
keeps its pending record for retry. The wake check waits on `claim.lock` in a stoppable child so stopping the Foreman
is not delayed, and a lock or read failure prints a warning instead of dropping the update. A running waiter reloads
to the new commit before sending a wake; an older waiter started before that reload check can still send one wake
without the new rules until the next prompt or the next Stop starts the new waiter. If `owner-rules.md` is missing,
unreadable, or empty, Conveyor prints a warning and logs the error without saving a digest. A terminal Foreman reads
the current rules on every turn.

The third output, also a SessionStart hook of its own (`foreman.sh state`), holds `state.md`, and only in the
Foreman's session: any other session gets no saved state. It comes after the start has moved the `- DONE` items out,
and has a room of 9,000 bytes. When `state.md` is too long for it, the output is cut at a whole line, and the last line
names the file and tells the Foreman to read the rest. When the open lines are over the cap, a warning line comes
before the file. When open items are older than 7 days, a note line comes before the file too:

`# Note: <k> open item(s) are older than 7 days: <their dates>`

The note gives each date one time. An item gets its date from the start of its line (`- 2026-11-21 08:20 ET: ...`).
A line with no date at its start is never counted. The note does not stop the Foreman: check each old item, and mark
it `- DONE` or write in it what it still waits on. When the plugin lacks the third hook, or the Conveyor commit is
older than it, the first output holds the saved state after the rest, as a claim in a running session does.

The same second output starts with the rules on working with the owner. Every project's Foreman gets them, with no
`rules.md` needed; the plugin ships them, and `rules.md` follows them:

1. Scope is the owner's words. An issue for an owner's order opens with those words. Anything the Foreman adds goes to
   the owner item by item, by picker. An old order never covers a new issue. An order that overrides an older ruling
   notes that ruling in the issue.
2. A question from the owner gets an answer and nothing else: no filing, no fix and no picker, unless the owner orders it.
3. Before a picker, the Foreman reads `rulings.jsonl` in its folder for the topic. When a ruling covers it, the
   Foreman acts on it and cites it. It finds a typed order by session, source `"prompt"` and a phrase, never as the
   last row.
4. Pickers hold real options only. Each question says what the item is and does today, with no report codes or ruling
   ids. "Recommended" marks the Foreman's own choice. What it did not check is tagged [likely]. When the owner is silent
   for 30 minutes or more, the questions wait and go together later.
5. An approved mockup is the spec. Before done, the Foreman puts the live output beside it and lists every difference.
   Build a mockup in steps so you can watch it: save a complete page with the frame first, then save again after each
   section by moving a temporary file in the same folder over the mockup. The Browser dock opens it by itself in a
   session with a Virtual Browser. If a subagent builds it, the Foreman gives it this rule and the file path.
   The Foreman and the Research lane save each mockup as one HTML file in the project's reports folder.
   They give you a link to the full path. The Board opens the file and uses only the styles, scripts and pictures
   in it. You get a claude.ai page only if you ask for one by name.
6. Closing an issue does not stop its card: `conveyor.sh shut <issue>` does.
7. A batch of cards is awaited by the idle wake ("Conveyor is idle"), not by one await line per card.
8. A card blocked at the follow-up depth limit, or whose follow-ups repeat one kind of finding, goes to the owner, with
   the part of the scope that makes the findings and whether the owner's words asked for it.
9. A refusal by a safety check or a hook is never retried in another shape.
10. A research brief gives the subject only, never earlier conclusions or rulings. The Foreman applies its rulings after.
11. The Foreman never offers the owner manual work. A step only the owner can do (a login) is given alone, as one command.
12. A hold that you took off (on the Board, or with `control release`) is your release, not a fault. The Foreman does
    not hold that issue again unless you order it, and does not report it as a plugin problem.
13. An issue with a `## What to build` section needs a `## Design` section that settles what that section leaves open.
    When a `## Done when` line asks the docs or the brief for a flat rule, the `## Design` section has an `Exceptions:`
    line that names each case the rule does not cover.
14. Each message to you starts with the outcome.
15. The last message of a turn makes sense alone: it names the outcome, its effect and any decision it asks of you.
    A wake reply of "Idle" keeps its fixed form, for 14 and 15.
16. The Foreman copies a link to an issue, a pull request or a commit from a command's output and never builds it by hand.

In Claude Code, the Foreman uses the 1-hour prompt cache. `conveyor.sh foreman` starts its session with it. For a session in the main
checkout, `/conveyor-belt:setup --foreman` sets `CLAUDE_CODE_PROMPT_CACHE_TTL` to `1h` in the `env` of
`.claude/settings.local.json` there, and keeps the other settings in that file. When that file is not a JSON object,
setup leaves it as it is and says so. A session keeps the cache time it started with. When the session that takes the
role runs with another cache time, such as `5m`, the claim says so in one line. Start that session again to get the
1-hour cache.

To keep the Foreman's session short, set `foreman.compactAt` in the host file to a whole number from 1 to 100. It is
the percent of the model's context at which Claude Code compacts the session. Run `/conveyor-belt:setup --foreman`
again after you change it. With the key not set, nothing changes ([Configuration](configuration.md#the-foremans-compact-point)).

`conveyor.sh foreman` starts the session with no MCP server from your own Claude Code settings, so each request
costs less. To keep your servers, set `foreman.mcpConfig` in the host file to `"inherit"`. To give the Foreman only
some servers, set it to the path of an MCP config file. A bad value stops setup and the launch with an error line
that names `foreman.mcpConfig` ([Configuration](configuration.md#the-foremans-mcp-servers)).

The Foreman's subagents use `defaults.foremanSubagent` from `control-defaults.json`.
If the project's Claude list lacks that default, setup tells you and uses the first model on the list. Set
`foreman.subagentModel` in the host file to choose a different model for them, or to `"inherit"` to give them the
Foreman's own model. Run `/conveyor-belt:setup --foreman` again
after you change it. If the project's Claude models do not include the name, the subagents use the Foreman's model.
The Foreman warns you if it reads the list at startup and the name is still missing. If setup cannot read the
list, it tells you why and keeps your choice.
A value with the wrong type or characters stops setup with an error line that names `foreman.subagentModel`
([Configuration](configuration.md#the-foremans-subagent-model)).

While the Foreman is idle in Claude Code, the waiter sends it a short keepalive turn every 50 minutes. It sends
at most 10 keepalive turns in one idle spell: the count starts again when you use the Foreman. Before
the next one, it reads the usage of the last keepalive turn. When the turn wrote the cache again and read none of it,
the cache did not stay warm, so the waiter sends no more keepalive turns until the Foreman is active again. When you
used the Foreman after the last keepalive turn, the waiter does not read that usage, and the keepalive turns go on. A
message from you counts as use, also when it holds a copy of the keepalive text. Each
stop adds a line with the turn's usage to `keepalive.log` in the Foreman's folder. When the usage cannot be read, the
keepalive turns go on, up to that limit.

The waiter pauses keepalive turns when the Foreman's Claude subscription reaches **90%** of its weekly or
5-hour limit. It checks the saved figures for that login once a minute, without asking Claude for a new reading.
It writes the limit, usage and ceiling to `keepalive.log` once per idle spell. A skipped turn does not count
toward the 10 turns. Turns resume when neither limit holds them back, after a reset or a lower reading.
Set `foreman.keepaliveMaxPct` in the host file to change the ceiling. API and proxy sessions skip this check.

When `/conveyor-belt:foreman` or your words make a session the Foreman, the Board opens in your default browser at
`https://localhost:<port>/`. It opens at most once for each Claude Code session start. A claim in a Claude Code
session that opened the Board already, a claim by the session that is already the Foreman, a resume, `/clear` or a
compact opens no new tab. When the Board is not running, the claim says so in one line and
names a file for the start's output. `conveyor.sh board` then starts the Board from your checkout, and the Board opens
when it answers. The session is the Foreman all the same, also when the start fails. When something answers on the
port but fails the check of the Board's certificate, the claim says that, with curl's exit code, and opens nothing.
`conveyor.sh board` then replaces a certificate whose key does not name its curve and starts the Board again. The plugin option `boardAutoOpen` (set in `/plugin`) turns this off, as it turns
off the Board that opens when a session starts. So does **Open at start** set to Off in the Board's Preferences.

## Status and wakes

`conveyor.sh foreman status` prints the state of the Foreman's projects as short plain text. Give a project's name to
see only that project. It shows:

- when a new snapshot fails, the last saved one with its age and why the new read failed, as
  `<project>: the last snapshot, made <age> (a new one failed: <why>):`, and when no snapshot can be read or found,
  `<project>: no snapshot (<why>)`
- each note the snapshot gave as it was read, and each note the health read that checks its stuck or blocked cards
  again gave, as `<project>: <note>`: a record set aside that stays set aside is said
  once only, so this line is the one place it shows
- the number of cards on the belt, followed by `no tests yet` when `test.command` in `.conveyor/project.json` is empty
- each card on the belt, one a line: its issue, step, time in that step and title
- each question that the Foreman asked you on a blocked card, as `asked the owner on <card> at <time>: <question>`
- for one hour after Conveyor does the step of your answer, that question as
  `the owner answered "<answer>" on <card> at <time>: <question>`
- when the card records changed after the last snapshot was made, "as of <time>, the belt has changed since" after the
  count of cards on the belt. The cards building and the blocked cards then come from the card records and
  `loop.json`, which are up to date. While the loop runs, the count on the belt comes from them too. The line says
  the snapshot is behind the card records only when the snapshot is older than the limit the Health panel uses for
  **Old** ([Board](board.md)). Here the limit counts from the age at which Conveyor starts a new snapshot, not from
  the live feed's next read. A snapshot inside its normal build time is not called behind. When the status shows the
  last snapshot because a new one failed, its age includes the time since `foreman status` or the Conveyor watcher last saved it. When Conveyor
  cannot read that age setting, the status says "the snapshot's age limit does not read". The limit is then the
  build time alone, and at least a minute, as on the Health panel.
- when Conveyor cannot make a new snapshot, "the snapshot could not be made since <time>: <error>". The time is when
  the last snapshot was made, and the error is the first line of the error. The status then shows that last snapshot.
  The line goes away when Conveyor makes a snapshot again.
- when the snapshot shows the engine stopped and the engine runs now, "the engine (pid <n>) runs". The status reads
  the engine's process state each time it runs, on the machine of the belt (over `ssh` when the host file names a
  host).
- while the usage guard (`conveyor.sh control guard`, or **Pause at the weekly Claude limit** on the Rules tab) holds
  back the picks, `picks held by the usage guard: <reading>% of <guard>%; picks resume when the weekly reading falls
  under <guard>%, or the guard is set above <reading>% or turned off`. The line goes away when picks resume. The loop
  log says the same line once when the hold starts, and `the usage guard no longer holds back the picks` once when it
  ends, also when the loop restarts in the hold. The
  Board shows the hold as the badge **Paused by guard** on the project, with a line that gives the reading and when
  picks resume.
- the pinned order that `control order` sets, first to last, as `pinned: #6 c20261101T000001-alpha-0`: an issue
  by its number, a card with no GitHub issue by its card ID
- the issues and cards that `control now` adds, as `now: #9 c20261101T000002-alpha-0`. The next pick starts ready
  entries from `now` before the pinned order. A held or blocked entry can stay in `now`, and the pick does not start it
  until it is ready. A `control now` or `control order` shows on these lines at once, also before the next snapshot is
  made.
- when the control record changed after the snapshot was made, `the control record changed after the snapshot (as of
  <time>): its pinned and now lines can be behind`. These two lines stay behind only when the control record cannot
  be read.
- when GitHub did not list the open issues, `held: unknown, the open issues could not be read` in place of the held
  issues
- with `laneLend` off, each kind of queued card that no lane takes, as `no lane takes test cards: 2 queued (Rules,
  Lanes)`. To start them, give a lane that kind on the Rules tab (**Lanes**), or turn `laneLend` on. With `laneLend`
  on, a lane starts a card of another kind only while the queue has no card of its own kinds, so the line goes away
  but those cards can still wait.
- the cards that wait on other issues, and the held issues, by number. After each held issue, in brackets, what holds it
  and the step that clears it: `#12 (your hold: control release)`, `#13 (split: waits for its parts #14 #15)` or
  `#16 (card blocked: retry)`. An issue whose card landed and that stays open only for Done-when items that are not
  met does not wait for you. It is not in the held line. It shows on its own line:
  `landed, open: #31 (landed, open for 2 item(s))`. `control release` frees only an issue you hold. For any other, it changes nothing and
  prints a line on stderr that says so; the bracket names what to do instead. A held issue that you released, with
  **Queue** or **Remove the label and queue it** on the Board, with "Release it, first in the order" in **Needs you**
  on the Board, or with `control release`, also shows when: `#7 (waits for your yes; you released it
  2026-11-24T10:15:00Z)`. Your hold goes from the line as soon as you release the issue. Until the next snapshot, an
  issue that nothing else holds shows as `#7 (you released it 2026-11-24T10:15:00Z)`, and the next snapshot puts it
  in the queue. An issue you released that is now in the queue shows on its own line:
  `released by you: #9 at 2026-11-24T10:15:00Z`. The Foreman does not hold such an issue again. When auto gives
  that answer, the release does not show as yours. When the Foreman, the standing kind `review-retry` or auto retries
  the card of a held issue, the card goes back, but the issue stays held until you release it. One hold is not
  yours: Conveyor holds an issue when its card stops on a question to you. After you answer in the issue, such a retry
  releases that hold too, unless you held the issue yourself or the retry has `--no-decision`. For a hold made by an
  older version of Conveyor, a hold recorded within 10 minutes of the block (including one added on top of the question's
  hold) is released too, because that version kept no separate record of it. An independent hold added later stays held.
  To see who or what took a hold off, look in
  `<state folder>/holds-dropped.jsonl`: each line gives the time, the issue and who or what took the hold off
  (`owner` for your release). The file has only the holds of the control record. A hold that only a label made, and
  that **Remove the label and queue it** took off, has no line there.
- the split parts that are still held after you released their issue, on one line above the held cards, as `alpha
  released but held: c20261210T182707-alpha-0, #12`. A part filed as a GitHub issue shows as its number. These are
  the parts that the Foreman must report before it ends a turn (see `not yet reported: released but held` below). A
  part held for its own reason is not on this line. The line is not there when no such part exists.
- the held cards with no GitHub issue that are not on the belt, one line for each card, oldest first, as `alpha held
  cards: c20261202T035803-alpha-0 (followup, held 3 d, its file changed on main 2026-12-03)`. The status names 20 cards
  at most, then one line `alpha held cards: and <n> more`. The part `its file changed on main <date>` shows on a held
  review follow-up when the file of the first `Where:` line of its text has a commit on main after the card was made,
  and main still has that file. See if the finding still holds, then release or shut the card. A changed file does
  not prove the finding is fixed, so Conveyor does neither by itself. A held issue is not on these lines: the held
  line names it. The Foreman's live summary at its start has the same lines.
- the release or full-test run in progress: its commit, how long it has run, the cases done of all its cases, and the
  failed cases. While a release runs its failed cases again, the line also gives how many of the failed cases are
  done, and what runs now. With no run in progress, it shows how the last run ended.
- `release: notes card <id> waits for the paused loop` when the belt is paused (`conveyor.sh control pause`) and the
  release's notes card is still in the queue 2 minutes after `release-prep` added it. Only an older version of
  Conveyor adds a notes card: this one keeps the notes draft in the state folder. The paused belt does not start the
  card. To let the card start, run `conveyor.sh control resume`, or run `conveyor.sh release-run stop` to end the wait.
  The pause does not stop the fix cards of a failed release run or of a refused `release` step: the paused belt starts
  each released fix issue and fix card that has the line `Release fix: <version>` of that run's version. A pause after
  a failed sign-in holds them
  too ([Which cards start while a release waits](releases.md#which-cards-start-while-a-release-waits)).
- each item that needs you, one a line: a blocked card with its reason, a change that waits for your yes, a push
  error, an issue that waits on a shut issue (`dependency cannot land`, with the reason; not for a parent issue while
  the loop can pick one of its parts now, builds one, or will pick one when the issues it waits on are built) and a
  problem of the engine.
  A `dependency cannot land` line also wakes the Foreman. Retry the dependency's shut card to clear the line.
  If the dependency is held, you can also release it to clear the line.
  The models that ran with no price are one line: first how to add
  them (on the Board, or with `conveyor.sh prices add` or `prices alias`), then as many names as fit, then
  `and <k> more (conveyor.sh prices missing lists them)` when some do not fit.
- `<project> waits for a lane: <count> <kind> card(s); Card <n>, ... take <kind> and are busy; lending is off` for
  each kind in the queue that cannot start because each lane that takes it has a card. The cards wait, they are not
  stuck. When one of those lanes is free, it starts one card at a time, and its kinds go in their order, so a card of an
  earlier kind can start first ([Lanes](configuration.md#lanes)). When the control record changed
  after the snapshot was made, or when the status falls back to a saved snapshot, the line says
  `<project> waited for a lane when the snapshot was made: <count> <kind> card(s); Card <n>, ... took <kind> and were busy; lending was off`
  (ending with `; the control record changed after it` when the control record changed), as lending can be on now.
- `not yet reported: blocked #N (card <id>)` for each card blocked for two polls or more that the Foreman has not
  got in a wake. The next wake names it too, but not a wake that only says a project is idle. A card with no issue shows its name and its card ID, for example
  `not yet reported: blocked Review follow-up of #7 (card <id>)`.
- `delivery: <JSON>` shows the monitoring state (`monitoring`), chat connection (`delivery`), number of
  pending wakes (`pendingCount`) and their summaries (`pendingSummary`).
- the watcher's last poll: when it ended and how long it took, with what it read for each project. While the
  `conveyor` watcher does not run, the line starts with `watcher: down since <time>;`. With no waiter running,
  `<time>` is when the first waiter of this stop ended, or stopped its watchers to move to a new install. Tries to start it again do not change that time, and a new waiter that stops before it starts
  its watchers does not change it either. With a
  waiter that leaves the `conveyor` watcher out, `<time>` is when the waiter wrote it down
- last, the Foreman's waiter: `waiter: listening`, `waiter: starting again` or `waiter: down: <why>`.
  When the process still runs but Conveyor cannot tell if it is the waiter, the reason is
  `cannot verify the waiter`. Conveyor does not record a stop for that process.
  Conveyor ignores spaces after the start time that `ps` shows on macOS. If the process started at a
  different time from the one Conveyor recorded, the waiter has stopped and another process has its PID.

The Foreman uses this command for its status checks. Its rules also tell it to run short commands in the foreground,
to put several checks into one command, and to read an image only when you ask or a check needs it.

For release prep and releases, the Foreman uses the project's test rules without asking you to
choose a mode or a machine. It reads `suiteMode` from `ask <project> control`. If the rule is unset,
the files run one by one. It checks the machine with `ask <project> suite-machine check --json`.

You can name a different mode or machine in your order for this release alone. If the project's
machine fails its check, the Foreman tells you what failed and asks how to proceed in the picker.
When the release starts, the Foreman tells you where the tests run and whether the files run
one by one or in parallel.

A watcher wakes the Foreman when something needs it. The wake holds the outcome, so the Foreman does not have to look
it up. The Conveyor watcher reads each project every 60 seconds. While the Board on the same machine is idle (see
[The Board](board.md)), it reads them every 600 seconds, and within 60 seconds after the Board stops being idle, every 60
seconds again:

- A card that the Foreman waits for lands: the wake names its commit. While another card that the Foreman waits for
  is still on the belt and not blocked, the wake is held. When the last of them lands, one wake names each landing and
  its commit. A card that lands while no other awaited card is on the belt wakes the Foreman at once. A restart of
  the waiter sends the held landings. Any other wake that the watcher makes from a snapshot names them too. A wake made
  from `conveyor.sh health` alone, because the snapshot is slow, does not: the landings stay held for the next one.
  To stop waiting for a card, the Foreman adds the line `-<issue>` to its list of awaited issues. That card then
  gives no wake when it lands, unless the Foreman adds the issue to the list again.
- An issue that an owed-check line of `state.md` names lands: the wake is `a check is owed for #<n>: <the line>`,
  one time for each line and issue.
- In a project whose issues start held, the pick holds a new issue that nobody released, and the Foreman did not
  file it: another session, the web page or your phone filed it. The wake names the number, title and author of
  each such issue: `#<n> is held as new, not released, and the Foreman did not file it: <title> (opened by
  @<login>)`. The issues that one read finds share one wake, and the watcher names each issue in one wake only. The
  Foreman asks you about them, and `conveyor.sh control release <issue>` lets the loop build the ones you say yes to.
  Before the Foreman or a lane releases an issue, Conveyor checks for work on the same files. It checks running
  cards, open issues that are neither held nor landed, and the other issues in the same command.
  Write `Depends on: #N` only if the card needs the result of #N or both cards clearly rewrite the same lines
  or the same function. For different parts of one file, say what each card changes on a line of its own
  and start both, for example `Beside: #12 One change adds a test and the other edits setup.`
  If the running card has no issue, replace `#N` with its card ID in either line.
  If the issue has closed, Conveyor names the card and issue and compares only the worktree changes.
  Check the closed issue for files the card has yet to edit.
  [The release command](commands.md) lists each overlap that still needs an answer.
  This wake leaves out issues the Foreman filed with `gh issue create` or `foreman.sh ask`.
  `foreman.sh ask <project> foreman status` shows only that project. Its Needs-you lines leave out those issues
  even when the project is on another machine. This wake also leaves out the parent issue of a plan with two or
  more issues that **File and queue** (`plan file <id> --queue`) keeps held.
- A held card has no GitHub issue. The wake gives its ID and title. Use `conveyor.sh control release <card>`
  to let the loop build it or `conveyor.sh shut <card>` to drop it.
- The file of a held review follow-up card changed on main after the card was made (the part `its file changed on
  main <date>` of the `held cards:` line of `foreman status`): the wake is `check owed: the file of the held follow-up
  <card> changed on main (<commit>) after the card was made: see if its finding still holds, then release or shut
  it`. You get this wake one time for each card and commit. One more commit to the file sends a new wake. A follow-up
  with no `Where:` line, or with a file that main does not have, gets no wake. Conveyor does not release or shut the
  card by itself.
- A snapshot or health read says that a set-aside card record passes the record check now: the wake is that note,
  one time. A note about a record that stays set aside because its card moved appears one time only. The wake is
  then the only place that you see it. When the watcher stops before it sends that wake, the next poll sends it.
- A blocked card wakes the Foreman at the first poll that starts after Conveyor records the block. The wake names
  the reason. With the Board active, the next poll starts within 60 seconds. If a poll takes longer than that,
  the next starts as soon as it ends. The limit applies to the start of the poll. If the snapshot predates the
  block, the watcher reads `conveyor.sh health` once in that poll for the current list. When the snapshot fails or is slow, the watcher
  reads `conveyor.sh health`. A blocked card, or a change that waits for your yes,
  then wakes the Foreman from health at that poll, and does not wait for the snapshot. An issue held for your yes on
  its benefit (its `Benefit:` or `Guards:` line) is the exception: only the snapshot shows that hold, so its wake
  comes with the next snapshot that works, not from health. With the standing kind
  `review-retry` on, a card that its review blocked gives no wake, unless its retry fails, `review-retry` already
  retried an earlier card of its issue one time, its part with no issue already had its one retry, the review marks a visible change as unapproved,
  its reason holds a word of `auto.reserved` or an item of your profile, or the watcher
  cannot read these words on the host ([Standing yes](#standing-yes)).
- A stopped process: the engine, or the process of a card, is stopped (state T in `ps`). The wake names it. Run
  `kill -CONT` with each process ID of the tree, as the wake gives it, on the machine where the engine runs to resume it.
  When only a card is stopped and health gives it `busy`, the wake also gives the time at which a program under the card
  last used CPU. When the engine is stopped, one wake names the engine, each card it holds and the resume command for
  any card whose own process is stopped too. That engine wake omits the CPU time even when health gives a card `busy`.
- A card that is still blocked 30 minutes after its first wake: the wake says "#N has been blocked for <time> (since
  <time>)" and gives the reason. A card with no issue shows its name and its card ID in place of "#N", for example
  "Review follow-up of #7 (card <id>)". While the card stays blocked, the next wake comes one hour later, and then each hour. If one of
  your open questions names the card's issue (`#N`), there is no wake. A card that is retried, unblocked, shut or
  landed gives no more of these wakes.
- If gh is signed out, the GitHub check fails or the project gives no snapshot, the wake comes only when three polls in
  a row find the same problem. `GitHub check failed` means Conveyor found credentials but could not verify them.
  GitHub may have refused the saved token or the request may have timed out.
  A gap of more than three polls since the last such poll (for
  example, a machine that was asleep) starts the count again at one.
- Remote checks failed on the last push: the wake names the full commit, the check names, the reason, the run link, and
  whether Conveyor filed a fix card or why none was filed (repair is off, a fix card is open, a landed fix is not in
  that push yet, a newer push is now the last one, two landed fixes in a row failed and the check is in **Needs you**,
  the check is missing or unreadable, or filing failed). With repair off, no card is filed and the wake stays.
- A push takes too long: one push has run for the minutes in the pack setting `tunables.pushSlowMin`, in any stage. The
  wake gives the time, the stage, the test files that run, the failed files and the commits that wait. For each failed
  file, it names each later commit on main that changes the file or a file linked to it, or that comes from its fix
  card. It also names each fix card that is still open. The wake comes again each time the same push has run that long
  again. The Foreman finds the cause and fixes or files it. It stops the push, or pushes with no tests, only as
  [Standing yes](#standing-yes) says, and tells you in one line.
- Landed work waits while pushes fail: the oldest landed commit that is not pushed has waited for the minutes in
  `tunables.pushWaitMin`, and at least two pushes failed or were stopped since it landed. The wake names those pushes
  and why each one failed. It comes again each time that many minutes pass. There is no such wake while the
  **Push on landing** rule is off, while a release run holds pushes, or while the rule **Push after a combined test
  run** holds the push: its run is not due, or a check of its last run failed. When both of these wakes are
  due, the Foreman gets each one in a turn of its own.
- No loop runs: the wake is `no loop is running`. It comes only when two polls in a row find no loop and a new
  `conveyor.sh health` read does not report `"loop": true`. If `health` fails to read or leaves out a boolean `loop`,
  the watcher keeps the wake. Before the Stop hook delivers a pending no-loop wake, it reads `conveyor.sh health` again.
  When `health` reports `"loop": true`, the hook drops the no-loop line, or the whole wake if no other line remains.
  When `health` reports `"loop": false`, leaves out a boolean `loop`, or fails to read, the hook keeps the line.
  When the daily limit also pauses picks (the state is `paused by
  daily limit` or `paused by all-projects daily limit`), the wake says that a loop that you start now picks no card.
  It says this only before midnight on the build host, in that host's time zone: after it, a pause of the day before
  does not count.
  A loop that runs while the daily limit pauses it gives no such wake.
- A release or full-test run that ends: the wake names the result and the failed cases.
- Each fix card of a failed release suite has landed
  ([Fix cards of a failed suite](releases.md#fix-cards-of-a-failed-suite)): the wake names the version. It says that
  release-prep started again, or why it did not start. A card on the belt, or a push that is still owed, gives no
  wake, because release-prep starts when it ends. If the Rules tab's **Push on landing** rule is off, a push
  that is owed gives the wake, because the push waits for you. If the rule **Land as** is pr and the rule **Merge
  PR** is button, the wake also asks you to merge the landing pull request, and a pull request that is not merged
  after the push gives one more wake. The fixes can be in more than one landing pull request. When the landing pull
  request that holds each fix is merged, the wake names it and says that release-prep starts again at the loop's next
  look at its fixes. When no loop runs, it also tells you to start the loop. When the fixes are in more than one
  landing pull request, the wake names the last one merged.
- A fix card of a failed release suite was closed with no landed card: the wake names the issue (or card id when the fix
  card has no GitHub issue). The release then
  waits for the Foreman, because release-prep does not start again by itself.
- A card that waits for main to change, or waits on another card, for the minutes of the pack setting
  `foreman.waitWake` (in `.conveyor/project.json`): the wake names the card and what it waits on. A wait on another
  card wakes only when the card it waits on has stopped moving: it is blocked, it is no longer on the belt, or it has
  had no new action for those minutes (10 minutes when the pack sets none). For another card,
  it gives that card's step and last action. For main, it gives each main-red fix card that is open, with its step
  and last action, or blocked, with its reason. It also names each fix card for those failures that is held for your
  yes, as "fix card <id> is held for the owner". Each wait wakes the Foreman once. If the wait goes on for the same
  time again, the next wake says "still waiting". A card that waits for main to change is never reported as stuck
  while its process runs.
- The second and fourth reviews with NO-GO on the same work each wake the Foreman once. A review counts if it has
  a P0, P1 or P2 finding that holds the review. Cleanup findings do not count. A retry of the same issue or queue
  entry keeps the count. The wake names the card, the count, the time since the first pick and the first sentence of
  each such finding in the last review. The card keeps running.
- A stuck card: the wake names the card and the reason. The watcher reads `conveyor.sh health` again, and the wake
  gives the reason that health gives now. When health does not read, a card that is stuck only for no output, and
  whose process still runs, is not reported as stuck, because the snapshot can be older than its output. A card
  whose process is gone is still reported. A card with a test case past its time is still reported too. The case list
  has "(as of <time>)" after it, because the case can have ended since. That time is the time of the earlier health
  read in the same poll, or the time of the snapshot when none read. When a line says that the
  card's own process is alive and health now gives no live process for it, the wake leaves out that line. The next wake
  gives the card with what health says then.
- A card that has waited on other cards for longer than the pack setting `tunables.waitLimitMin` in all, while the
  card it waits on now is still alive: health lists it in `longWait`, not in `stuck`. The wake and `foreman status`
  give it under needs you as a wait, not as a stuck card: "<card> has waited N minutes on <cards>". The cards include
  each card it waited on, also one that has landed since. The wake comes once for the card. A card that waits on a
  card that is gone stays a stuck card: "<card> is stuck: it waits on <card>, which is gone, since <time>", and, when
  the wait is longer than the setting, "; it has waited N minutes in all on <cards>".
- The machine fails test files on main, and no change to main explains it: the wake names those files. The loop
  picks no card until they pass again ([Cards](cards.md#tests)).
- The loop picks no card because cards in a row ended blocked: the wake names their issues, for example
  `3 cards in a row blocked: #7, #8, #9`. `conveyor.sh control resume` starts the picks again
  ([Blocked cards in a row](configuration.md#blocked-cards-in-a-row)).
- A project is idle, with nothing on the belt and nothing to pick, on two polls in a row: the wake says "Conveyor is
  idle". If cards or issues wait for you to release them, the idle line gives their total.
  A watcher restart alone does not repeat an idle wake or a wake for the same held cards.
  When the host file has two records or more, the watcher reads the snapshot of each idle project again at the
  end of the poll. If the project is still idle, its idle wake comes at once, in a wake of its own. A blocked card or
  a change that waits for your yes, found in the same poll, does not wait for this read: its wake comes first. A project that is
  not idle at that read, for example after a `control release` or a `shut --done`, gives no idle wake. An idle wake
  that waits for the end of a Foreman turn is checked again before the Foreman gets it. If the project is no longer
  idle then, the wake leaves out its idle line. When two or more projects wait with an idle line, the Foreman gets
  one of them at a time: the others come at the next stops, each checked again then. An idle wake that arrives while
  this check runs also waits for the next stop, so Conveyor checks it before delivery. If a project's snapshot is older
  than a recent change, for example after a `control release`, Conveyor asks for a fresh snapshot. If that fresh read
  fails, the idle line waits for the next stop. If no snapshot reads at all, for example when the host is unreachable,
  Conveyor still delivers a new idle wake so it is not lost. An idle line already held back on an earlier stop stays
  waiting while its snapshot does not read.
  While the belt is paused (`control pause`), nothing is on the belt, and released issues or cards wait only on the
  pause, the idle line says "paused: <n> released card(s) wait" in place of "Conveyor is idle: nothing in flight and
  nothing to pick". `foreman status` shows that line without the released-but-held note below. This line wakes the Foreman also after an idle wake, and
  again when the count changes. It is checked again in the same way as the idle line: if the belt runs again, or the
  count is not the same, the Foreman does not get the old line.
  When a split part is still held after you released its issue (see `released but held` below), the wake's idle line says
  "Conveyor is idle, but <n> released card(s) are held: <card ids>" in place of "nothing to pick". While the belt is
  paused, the wake's paused line ends ", and <n> released card(s) are held: <card ids>". `foreman status` leaves that
  note off both lines (showing the plain idle or paused line) and lists those parts on its `<project> released but held:` line instead. A part filed as a
  GitHub issue is named as `#M`. A part held for its own reason (a change that waits for your yes, a wait on another
  card, or your hold on that card after the release) is not counted. When only such parts are held, the idle line does
  not change. This line wakes the Foreman also after an idle wake, and again when the cards it names change.

On a wake for a waiting card, the Foreman does more than report it. It finds why the card waits: it reads the log of
the card it waits on, the main-red record and the test log. Then it fixes the cause. If the belt is blocked and your
rules allow it, it makes a fix by hand. If not, it files an issue.

An issue that the Foreman files is held until you say yes. While the Foreman files it, the record of the project it
files in starts new issues held, follow-ups too. That is the record of the repository that `-R` or `--repo` names.
Else it is the record of the checkout the command runs in. The records of other projects do not change. A command that files no
issue runs as usual: `gh issue edit` and the other `gh issue` subcommands, a `gh api` call on one issue or on comments
(`repos/<owner>/<name>/issues/<number>` or `.../issues/comments`, with any method, the owner and name written out or as
`{owner}/{repo}`, and a body in single quotes with code spans, `$` or line breaks, or in double quotes with line
breaks and each backtick or `$` escaped with `\`), a `gh api` call with any method on
another path of a repository, written out with no `issues` part (such as `repos/<owner>/<name>/environments/production`
with `--input <file>`), a `gh api` read with no field, a `curl` or `wget` read of one URL with no body and no method, a `curl -G` (or `--get`) read of one URL that
puts its `-d` values in the query, a `curl` that sends a body to one URL on a host that is
not GitHub's (such as a local proxy at `http://127.0.0.1:4000/...`, with a header value from a variable in double
quotes), a `curl -K -` (or `--config -`) to one non-GitHub host piped directly from a literal `printf` or `echo` whose
lines are safe config directives (no `url`, `config` or `next` line), `foreman check-issue` (including
`ask <project> foreman check-issue` and `conveyor.sh foreman check-issue`, with no command substitution, process
substitution or here-document in its arguments), and a search such as `rg` or `grep` whose quoted pattern has
`gh issue create` in it. Each of these calls can send its output to a file, as in `2>err` or `>out 2>&1`.
The hook also lets you print `gh issue create` in quotes with `echo` or `printf`, or put it in a here-document
for a command such as `tee`. A quoted here-document for a program that can run code, such as `python3`, passes unless
its body names `gh`, `conveyor.sh`, `foreman.sh`, `research-file` or a tracker address. You can write two drafts this way in one command or use a here-document
with `cat` in a `git commit -m` message. Inside an `if` or a loop, start `echo` or `printf` on a new line
after `then` or `do` to print an example or write a draft. With `then echo` or `do echo` on one line,
the hook still refuses the quoted `gh issue create` example.
The hook checks the text if you send the output of a loop or a group of commands to a shell
with a pipe or a process substitution such as `> >(bash)`. It checks function bodies even if it cannot
see where a call sends the output.
It also checks a filing that runs in a command substitution. A `gh api` call with an unescaped `$` or backtick in double
quotes or out of quotes in a flag value, or with a glob or a brace list out of quotes in any word, counts as a filing,
as the shell can change that word or split it into more words. A filing command that is
not one plain `gh issue create` (see below) does not run, also when the host file has only one record. When a refused
command has no plain filing in it (such as a `curl` with a computed address or an unreadable `-K` config), the refusal
quotes that part and says why. The Foreman is
told the part it could not read, and files the issue with `gh issue create` in the checkout of its project or with
`-R <owner>/<name>`. A filing command run in the background does not run, including an Antigravity `run_command` call
with `IsDaemon` set to `true`. When the last filing in progress ends,
they start new issues in the queue
again, unless you had set them to Held. If Antigravity moves a filing command to the background before it finishes, the
record keeps new issues held and keeps its filing mark on. Conveyor tells the Foreman to hold each filed issue once the
task finishes. The Foreman then takes the filing mark off and sets new issues back to the queue unless you had set them
to Held. Another hook can refuse the filing command before it runs, so that filing
never ends. After 600 seconds it no longer counts, and the next filing to end sets them back. If a record that
another filing set to Held cannot be set back, the Foreman is told to change nothing there, and the next filing to
end tries again. If the engine of the record cannot hold a follow-up, the filing
command does not run, and the Foreman is told to update that engine. If a record cannot be set for another reason, the
filing command does not run, and the Foreman is told the record, its main checkout and the reason. After it files the issue, the Foreman holds it in the record for its GitHub repository. That
is the record whose main checkout on this machine has a remote (`origin`, or the pack's `remote`) for that
repository, so the record's name can be different, as when setup named it for its folder. This is also true when the
Foreman runs in a worktree of that main checkout. The owner and the name of the repository must both agree. A main
checkout that is not on this machine is read over `ssh` on the host that the host file's `ssh` names. If no record has
such a main checkout, it is the record with the name of the repository, unless its main checkout is for another
repository. Letter case does not count. If no record
is for the repository, the Foreman tells you the repository, the records it looked at, and the fix: set the `main` of
the project's record in the host file to its main checkout on this machine, or run `conveyor.sh setup` in that
checkout. Claude Code, Codex and Antigravity sessions receive the hold report after each filing command. The report
names what Conveyor held and warns if an issue was not held or if the command moved to the background.

When the Foreman files an issue with `gh issue create`, it writes the body to a temporary file first. Then it files
the issue with `gh issue create ... --body-file <path>`. This does not apply to the parts of an approved split: the
Foreman files those with `ask <project> parts <parent> --new`. It does not apply to the issues of an approved plan
either: see [Filing a plan](#filing-a-plan). Before it files, it can check the file with
`conveyor.sh foreman check-issue <path> [--kind fix|feat] [-R owner/name]`. This command reads the file as the checks below read a body
file. A section in a fenced code block does not count as that section. Conveyor does not read the code fences of a
body that has a carriage return (CR) not in a CRLF line end, or a line that starts an HTML block or comment (such as
`<!--`, `<details>`, or a tag alone on its line), or a code fence in a quote (a `>` line that opens a fence). The command and the filing hook refuse such a
body and name the line. Put that text in backticks or take it out. A fenced `# Done when` or `## Done when` heading at
the start of a line is refused as a second `Done when` heading when it changes the items read, for example before the
section or before one of its bullets. If the items match the real section's, it passes. A code block in the
`## Done when` section that changes its items is
refused too, and the refusal names the line: a `#` or `##` line in it before a bullet, or a bullet in it at the indent of the section's own bullets. The command names each part that is missing or too short: a `## Cause` section with at least 20 real characters in
a fix issue (with `--kind fix`, or with a `## What happens now` section), a `## Design` section with at least 20 real characters when the body has a
`## What to build` section, a `Benefit:` or `Guards:` line, a `## Done when` section with a bullet, and, when the
body has a `Mockup lines:` line, the `## Controls` section and the Done-when bullets that operate its controls, and,
when the body has a `Mockup lines:` line or a `## Controls` section, the `## Data` section (see below).
Put the file in the temporary folder (`$TMPDIR`), the repository or your Claude scratch folder
(`/private/tmp/claude-<uid>` or `/tmp/claude-<uid>`, where `id -u` gives your uid).
The Foreman refuses a symlink in the temporary folder or the repository that points outside all three locations.
The Foreman refuses a file in another user's scratch folder or a link that leaves your scratch folder.
You must own the scratch folder and each folder below any of these locations on the way to the file.
Only you may write to those folders. Even your own group can have other members.
The Foreman refuses a file larger than 262,144 bytes or a path that names a different file after the check.

The filing check reads a filing command only in one of two forms, each one plain command with nothing before or
after it:

- `gh issue create` with `--body-file <path>` (or `-F <path>`) once, and only these other options, each followed by
  its value or joined to it with `=`: `--title` (`-t`), `--label` (`-l`), `--assignee` (`-a`), `--milestone` (`-m`),
  `--project` (`-p`) and `--repo` (`-R`, once, as `<owner>/<name>`).
- `foreman.sh ask <project> testissue <test file> <title> <body>`, with a path before `foreman.sh` or `bash` before
  it if you like.

Each word is plain text, text in single quotes, or text in double quotes with no `$`, backquote or backslash in it. Any
other filing command does not run. That includes a pipe, `;`, `&&`, `||`, a line break between two commands, a
here-document, a here-string, `$(...)`, a backquote, `<(...)`, any redirection, a variable, an inline `--body` or
`-b`, `--body-file -`, a `gh api` post and a `curl` post. The Foreman is told what the check refused and the form to
use: write the body to a temporary file, then run `gh issue create --title '<title>' --body-file <path>`. The check
reads the body file as `check-issue` does, with the same limits. A relative path is read from the folder the command
runs in.

The Foreman files a fix issue only with a `## Cause` section that holds at least 20 characters of real content. Spaces,
placeholder lines (`TODO`, `TBD`, `FIXME`, `XXX`, `N/A`, `...`, `<...>` or `[...]`) and filing metadata lines
(`Benefit:`, `Guards:`, `Depends on:`, `Labels:`, `Mockup lines:`, `Plan:` or `Release fix:`) do not count. A fix issue
is one with a `## What happens now` section or the `bug` label. If the section is missing or holds fewer than 20 real
characters, the filing command does not run, and the Foreman is told what the
section must hold: where the bad data or behavior comes from and why it is there at all, a place in the code that
already solves the same problem (or that none was found), and what the reader sees when the data is stale or missing.
When the check cannot read the body file, the filing command does not run, and the Foreman is told the path of that
file and why: write the file there, or name a file that exists, and run the command again.
When the checks themselves cannot run, the filing command does not run either, and the Foreman is told so. Run the
command again; if it fails again, tell the owner.
The check also covers `foreman.sh ask <project> testissue`. An issue for new work that you ordered, with neither the
section nor the label, is not checked, and nor is an issue that the engine files itself, such as a follow-up.

The Foreman also files an issue with a `## What to build` section only with a `## Design` section that holds at least 20
characters of real content, for a fix issue and for new work. The same space, placeholder and metadata exclusions apply.
If the section is missing or holds fewer than 20 real characters, the filing command does not run. The Foreman is told
that the section must decide what `## What to build` leaves open: where each new piece of data is kept (the file or
record) and its key, each limit as a number with its unit, the one place that reads it, and each choice made where the
text says "for example" or "A or B". A fix issue with neither `## Cause` nor `## Design` is refused for `## Cause`
first.

A `## Done when` line that asks a doc, a guide, a README or the brief to state a flat rule (it names a doc outside quoted
example text, such as `docs/`, `README`, `.md`, `brief`, `guide` or `help text`, has a verb such as `say`, `state`,
`tell`, `describe`, `explain`, `document` or `give the rule`, and has a word such as `no`, `never`, `only`, `every`,
`all`, `nothing`, `none` or `always`) needs a line `Exceptions:` in the `## Design` section. That line names each case
the rule does not cover, or says `none, checked in <file:function>`. If the line is missing, `check-issue` and the
filing hook name the `## Done when` line that needs it. The filing command does not run. A path in single backticks (such as `docs/board.md`) still counts as a doc, while
double-quoted text, single-quoted text and multi-word backtick spans do not. A line with such a word and no doc, such as
"no card starts while paused", is a test of behavior and needs no `Exceptions:` line.

Each issue that the Foreman files needs a line `Benefit: <the live case it fixes, or the gain as measured>` or
`Guards: <the risk>` in its body. The benefit hold reads that line to know why the issue is worth building. If the
body has no such line, the filing command does not run, and the Foreman is told to add the line and file the issue
again. This check also covers `foreman.sh ask <project> card` and `foreman.sh ask <project> testissue`. It also covers
each body of `foreman.sh ask <project> parts <parent> --new` and of `foreman.sh ask <project> planissues`, and the
message names the body as `part <k>:` or `issue <k>:`. The line and
the `## Done when` section must be in the body file: text in the title does not count. A `--body-file` word that is
the value of the option before it (`--title --body-file`) is the title, not a body file option.

Each issue that the Foreman files also needs one `## Done when` section, with a bullet `- <the behavior a user or caller
sees>` for each item. An item asks for a test only in core and risk ([Which tests a change
needs](cards.md#which-tests-a-change-needs)). A section in a fenced code block, an indented or `###` heading, a heading inside a line of text or a
section with no bullet does not count. A body with two unfenced Done-when headings is refused. A fenced `# Done when`
or `## Done when` heading at the start of a line is also refused as a second heading when it changes the items read
from the section, for example before the section or before one of its bullets. One after the section's last bullet
passes if it leaves the items unchanged. A body is refused too when a fenced code block in the section has a bullet at
the indent of the section's own bullets, or a `#` or `##` line before one of them. The hook reads the section from the body
file, or from the body of `foreman.sh ask <project> testissue`. If the
body has no such section, the filing command does not run, and the Foreman is told to add the section and file the
issue again. This check comes after the `Benefit:` check. It also covers `foreman.sh ask <project> card`,
`foreman.sh ask <project> testissue`, each body of `foreman.sh ask <project> parts <parent> --new` and each body of
`foreman.sh ask <project> planissues`: the ask ends
with exit 2 and files nothing.

An issue that builds part of a mockup has a line that starts `Mockup lines:`, outside a fenced code block. Such an
issue also needs one `## Controls` section with a bullet for each control of its mockup lines. A bullet has the form
`- "<label>": <text>`. The label is the text the control shows, and the text says what the control sends or changes
and what the user then sees. A control that only shows something has the text `no action`. A bullet in a different
form is refused. For each bullet that is not `no action`, a top-level bullet of the `## Done when` section must hold
the same `"<label>"`, in the same letter case, and one of the words `clicks`, `presses`, `types`, `selects` or `submits`. If
the section is missing, the filing command does not run, and the Foreman is told to add it. If a label has no such
Done-when bullet, the Foreman is told the label. It covers the same commands as the Done-when check and
`conveyor.sh foreman check-issue`. A body with no `Mockup lines:` line, or with one only in a fenced code block, does
not get this check.

An issue that draws data has a `Mockup lines:` line or a `## Controls` section, outside a fenced code block. Such an
issue also needs one `## Data` section that says what writes each piece of data in a real run. Each bullet has one of
these forms:

- `- <data name>: written by <file>:<function>`. The file is a file that git tracks in the main checkout of the project
  that the issue is filed in, named from its top folder. A file in `.git`, an ignored file or a new file is not one. The file must contain the function's name. A test file, or a file under a `tests` or `__tests__` folder, is not a
  writer.
- `- <data name>: written by #<issue number>`.
- `- <data name>: written by part <k>`, only in `parts <parent> --new` and `planissues`. The number is that of another
  part of the same command.
- `- none: this part draws no data`, as the only bullet.

A data name may hold a colon inside single backticks (for example `DECLINED:`). A writer may be in backticks,
and a bullet may name more than one writer separated by commas or `and` (including `, and`); each writer is checked
with the rules above.

If the section is missing, the filing command does not run, and the Foreman is told to add it. A bullet in another
form, or a file or function that the checkout does not have, is refused, and the reason names the bullet; for a
missing file or function, it also names the checkout path it read and that checkout's project. This check
runs after the Controls check. In `conveyor.sh planissues` (`conveyor.sh plan preflight` and `conveyor.sh plan file`),
the `Labels:`, `Benefit:` or `Guards:`, privacy, plugin-issue and `Depends on:` checks still run after it on each body.
It covers the same commands as the Controls check. Conveyor itself also makes this check on each issue
that it files: `conveyor.sh parts <parent> --new`, `conveyor.sh plan preflight`, `conveyor.sh plan file` and a card.
A body with no `Mockup lines:` line and no `## Controls` section does not get this check.

An issue with a `Mockup lines:` line also says, on each bullet except the `none` bullet, which mockup lines show the
data and what makes the live page read it again. The bullet has the form
`- <data name> (M<a>-M<b>): written by <writer>; read again: <trigger>`, with one of the writers above. The range must
be inside one range of the `Mockup lines:` line. The issue has one `Mockup lines:` line, with ranges in the form
`M<a>-<b>` or `M<a>`, as `conveyor.sh plan file` reads it. This is also true with the `none` bullet. The trigger is one of these:

- `timer <n> s`, with a whole number of seconds from 1 to 60.
- `end of <event>`, with the event in the issue's words.
- `click "<label>"`, with the label of a bullet of the `## Controls` section.
- `page load only`. The check accepts it, and the owner reads that choice in the issue.

For each bullet with a `timer` or an `end of` trigger, a top-level bullet of the `## Done when` section must hold the
same data name and the word `again`. If a bullet has no trigger, the reason names the data. A range outside the
`Mockup lines:` line, a trigger in another form, a label that is not in `## Controls`, or a missing Done-when bullet is
refused too. An issue with no `Mockup lines:` line is not asked for a range or a trigger. When `conveyor.sh plan file`
goes on after a stop with at least one issue already filed, it does not make the Data check again. The plan's issues
are frozen when its filing starts, and they passed the check then. When no issue is filed yet, for example after
`plan file <id> --not-filed` when the first create stopped unfiled, `plan file` runs the Data check again. If the
check refuses, `plan file` removes the filing folder and files nothing, so you can fix the batch and run `plan file`
again.

When a `## Data` bullet of any part says `- <data name>: written by part <k>`, the last part of the command needs one
`## Chain` section. It has one bullet for each such data name, in this form:
`- <data name>: <the engine command or the server route to call> -> <what the reader then holds or shows>`.
Each bullet names a behavior of the last part that joins the part that writes the data to the part that reads it. The
card shows it with one run, or with a test where [the rule on tests](cards.md#which-tests-a-change-needs) asks for one. If a data
name has no Chain bullet, `parts <parent> --new` and `planissues` file nothing (`conveyor.sh plan preflight` and
`conveyor.sh plan file` too). The reason is "no Chain bullet joins <data name> from part <k> to part <j>". Add the bullet to the
last part and run the command again. This check comes after the Data check of each body, so a filing that passes the
Data check can still be refused here. When `plan file` goes on after a stop with at least one issue already filed, it
does not make this check again. When no issue is filed yet, it runs this check again, and a refusal removes the filing
folder and files nothing. A `## Chain` heading in a fenced code block does not count. A command with no
`written by part <k>` bullet needs no `## Chain` section.

When the host file sets `ssh`, the checkout is on the build machine. Then `foreman.sh ask` checks the file and the
function there, when the issue is filed. The filing check of a `gh issue create` that the Foreman runs itself, and
`conveyor.sh foreman check-issue`, read the file and the function in that checkout over ssh. If you file with
`gh issue create -R owner/name`, give `check-issue` the same `-R` or `--repo` option. It checks the writers in that
project's checkout. Without the option, it uses your checkout's repository. When the build machine does not answer, the
Data check refuses a `<file>:<function>` writer. Try again when the machine answers, or in `check-issue` name the writer
as `#<issue number>` if the project's record is already known (`gh issue create` still needs the build machine to hold
new issues). When the hook or `check-issue -R` cannot find the record of the issue's repository because a record's
checkout is on the build machine, it refuses before the Data check runs. Naming the writer as `#<issue number>` does not
clear that refusal, so try again when the build machine answers.

A refusal shows each issue link in a bullet with a `#` before the issue number, for example
`/issues/#7`.

In a project that is not the plugin's own repository, the Foreman does not file an issue about Conveyor itself there.
This covers `gh issue create`, the issues that the research lane files, and `foreman.sh ask <project> card`,
`testissue`, `parts <parent> --new` and `planissues`. First, the issue is refused when its title or a body names a file
of the plugin that the project's checkout does not have, by its whole path in the plugin's repository, with or without
`:<line>` after it, such as `hooks/hooks.json` or `hooks/hooks.json:42`. A file name with no folder, such as
`.gitignore` or `package.json`, does not count, because a new project can ask for such a file. A file of the plugin
is a file that git tracks in the Conveyor version that the project runs. Files under `.conveyor/` (your pack) and
files that your checkout has too are your own, and are not refused. When the project's checkout is on the build host that the host file's `ssh` names, the Foreman
looks for the files there. When it cannot reach that host, this part of the check does not run. Then, when no such file is named, the
model of the Judge seat reads the title and the body, with a limit of 30 seconds. It answers whether the issue is about
Conveyor itself (its engine, Foreman, hooks, Board or lane commands) or about the project's own code, pack or scripts.
When it answers Conveyor, the issue is refused with its reason. When the call fails or stops at its limit, the issue
is filed, and the Foreman is told that the check did not run. On a refusal, nothing is filed: the filing command does
not run, or the ask ends with exit 2. The Foreman is told to say the problem on a plugin problem line instead (see
below). No word in the body and no option lets a refused issue through. In
the plugin's own repository, nothing is refused.

The Foreman can also file an issue about a test file with `foreman.sh ask <project> testissue`, which runs
`conveyor.sh testissue`, the Tests page's command. The filing check refuses a direct `conveyor.sh testissue`. For a
Foreman session, this command holds the issue in the project's record and says so. It also holds an issue that it
files when the project's Your issues start in is Held. When the Rules tab's **Tests page actions** (under **Cards with
no GitHub issue**) is On, the command files no issue. For a Foreman session, it starts a held card with no GitHub
issue and says so: `conveyor.sh control release <card id>` releases the card after your yes. As the command runs
through `foreman.sh ask`, the issue or the card is held also when the project is on a
host, or is another project of the Foreman's group. The same is true for the cards of a suite plan that the Foreman
files with `foreman.sh ask <project> suite-plan file <id>`.

When the Rules tab's **Foreman orders** (under **Foreman acts without asking & Skip GitHub issues**) is On, the Foreman starts a change that
you order with `foreman.sh ask <project> card <title> <body>`. The command files no issue: it starts a held card with
no GitHub issue and says so, and `conveyor.sh control release <card id>` releases it after your yes. Off, the command
files an issue and holds it, and it refuses a body with no `## Cause` section. A body with one `Labels:` line
outside a fenced block gets the labels that line names and no other type label, as an issue of a plan does. With no
such line, the issue or card gets the type label that `labels.type` in the pack sets (such as `bug`) only when its body
has a `## What happens now` section outside a fenced block, as the filing check reads a fix issue. Then a cleanup or a
feature gets no type label, so the check for a bug card does not hold it. The filing check reads the command only for a plan that the session opened (see
[Filing a plan](#filing-a-plan) for both). For the fix
card of a red release suite, the Foreman runs `foreman.sh ask <project> card --release <version> <title> <body>`.
**Release fix cards** decides the same way for it: On, the card has no GitHub issue, and Conveyor reads its
`Release fix: <version>` line and starts the suite again once each fix card has landed and its change is in the commit
the suite tests. Off, the command files a fix issue, and it refuses a body with no `## Cause` section in the same way.
When `card` or `testissue` is stopped at its time limit, or loses its connection to the host, after it filed the
issue, it still prints the issue's link and ends with success, and it tells the Foreman not to file the issue again.
The hold can be missing then: the Foreman holds the issue with `foreman.sh ask <project> control hold <issue>`, unless
you said yes to it, and takes the built label off it. When it is stopped or loses its connection before it printed a
link, or GitHub did not answer in time, the Foreman looks for the issue in the project before it files again: GitHub
can make the issue and still not answer. When the command printed `Card queued with no GitHub issue: <title>` before
it stopped, the card is in the record and has no issue: the command ends with success and tells the Foreman not to
order the card again. When `parts <parent> --new` is stopped at its time limit or loses its connection to the host, it
prints `foreman: the split was stopped at its <n>-second limit` (or `lost its connection to the host`) on stderr, names
any parts it filed so the Foreman does not file them again (or tells the Foreman to look for its parts before it files
again) and ends with the exit of the stop. `planissues` prints `foreman: the plan's filing ...` in the same way (and
with `--umbrella` tells the Foreman to attach any missing children) and ends with the exit of the stop. Any other
`foreman.sh ask` command stopped at its time limit ends with the exit of the stop (`124`, or `137` if killed) and prints
a line on stderr naming the command and its time limit. Over SSH, only the local SSH call stops at the limit and the
remote command can still be running on the host, so the line says so, names the host, and shows how to check it
(`foreman.sh ask <project> health` or `ssh <host> "ps -ef | grep '[c]onveyor.sh'"`). The base time limit is the
`ASK_LIMIT` environment value
(45 seconds by default). Filing
asks (`card`, `testissue`, `parts <parent> --new` with bodies and `planissues` with bodies) require a whole number of
seconds in `ASK_LIMIT` and add 120 seconds per issue (60 seconds to create the issue and 60 seconds to remove its built
label). They also add 120 seconds per child attached to a parent: each part of `parts --new`, and each issue after the
first of `planissues --umbrella` without `--check`. `release-run skip` and `land-branch` run with no time limit and wait
for the command to finish.
**Review follow-ups** and **Split parts** are
for the cards that Conveyor files itself, so the Foreman does nothing for them; see
[Cards with no GitHub issue](cards.md#cards-with-no-github-issue).

The Foreman's start names `foreman.sh` by one command, `conveyor/foreman.sh` in the data folder (`~/.local/share`
unless `XDG_DATA_HOME` says otherwise). Its path does not change when the engine moves to a new version, and it runs
`foreman.sh` of the engine the project runs, the one its hooks run. The start writes it again when it is not there
or not up to date. When the start cannot write it, the start's text begins with a `# WARNING:` line that says so: the
start's `foreman.sh` command then may not run, or may run the command that is already there.

The start also names the manual of the Conveyor version that the project runs: the full path of that version's
folder, and in it `docs/foreman.md`, `docs/commands.md`, `docs/releases.md`, `conveyor/README.md` and the release
notes, `docs/releases/<version>.md`. In another project, the folder is the install folder of that version. The Foreman reads
the page for a question before it searches the code or its history.

`foreman.sh` is Python: it runs `conveyor/pylib/foreman/main.py` with the same arguments, input, output and exit
status. The other Foreman scripts in `conveyor/foreman/` (the watchers, the stop and filing checks, `note.sh` and
`tell.sh`) are Python too, each at its own path. These files stay bash: the waiter (`waiter.sh`), which
runs after each successful tool call (not after failed tool calls), at each prompt, at each session start and at each
stop, the filing hook (`filing-hook.sh`),
which runs before and after each Bash command, the session marks (`marks.sh`), the watcher's wait between two polls
(`pollwait.sh`, the Board's own wait) and the shared functions they use (`lib.sh`).

A card that moves from one step to the next, as from build to review, gives no wake.

### Filing a plan

When you approve a plan, the Foreman files all of its issues with one command:
`foreman.sh ask <project> planissues <plan-file> <title 1> <body 1> <title 2> <body 2>...` (`conveyor.sh
planissues`). It files at most 40 issues, held, in the order given. The plan file is on the Foreman's machine, and
the command sends it to the project's machine. It can be at most 1 MiB.

Before it files an issue, the command finds each item of the plan in the bodies. An item is a line outside a fenced
code block that starts with `- `, `* ` or `<n>. `, after any indent. A table row and a heading are not items. The
item's text must be in a body. Runs of white space count as one space, but case and punctuation count, so a reworded
item is a missing item. When an item is in no body, the command files nothing and ends with exit 1. It shows each
missing item with its plan line number (at most 50 of them), then how many there are.

A plan can have a `## Not filed` section. Each bullet there gives an item by its exact text, and that item does not
need a body. When the command files the issues, it shows each of these items, so the Foreman tells you about them. A
bullet there that gives no item of the plan stops the command.

A plan made from a mockup gives the mockup's HTML file with `--mockup <file>` after the plan file:
`foreman.sh ask <project> planissues <plan-file> --mockup <file> <title 1> <body 1>...`. The mockup file is on the
Foreman's machine, and the command sends it to the project's machine. Each body that builds a part
of the mockup names its mockup lines on one line, `Mockup lines: M<a>-<b>, M<c>`, with `-` or `–` in a range. A line
of the mockup draws a control when it holds `<button`, `<h1` to `<h6`, `<a`, `<select`, `<summary` or `<nav` as a whole
tag name (not a longer tag such as `<abbr>`), or `role="tab"`, in any letter case, also in a script. When such a line is in no body's range, the command files nothing
and ends with exit 1. It shows each of those lines with its line number and its first 100 characters (at most 50
lines), then how many there are. Each control in a body's range must also have a bullet in that body's `## Controls`
section, with the control's text as its exact label. The text is the text that a browser shows in the control, also
on the next lines, with each run of white space made one space. For a `<select`, it is the option that the select
shows: the last one marked `selected`, or else the first one that is not `disabled`. Its text is its `label` attribute
when that is not empty, or else the option's text. A `<nav` has no label, because each of its links and buttons has its
own. A control in a `<script` counts too. The script can change its label when it runs, for example with a `${...}`
part, a `+` or a call such as `.replace()`, so no bullet can match it: the command refuses it. Write such a control as
text in the mockup. A `Mockup lines:` line in a fenced code block is an example and gives no range.
When a label has no bullet, the command files nothing and ends with exit 1. It shows each such mockup line
with its label and issue (at most 50), then how many there are. A part that you agreed not to build goes on a line of the plan that starts with
`Mockup not built:`, with the same ranges. When the command files the issues, it shows each of these lines, so the
Foreman tells you about them. A range past the mockup's last line, and a mockup over 5 MB or not an HTML document,
stop the command with exit 2 before it files an issue. If the mockup check itself fails, the command files nothing,
prints `conveyor: planissues: the mockup check failed: <reason>; nothing filed` on stderr and ends with exit 2. Without `--mockup`, the command refuses a plan that names a `.html` file,
and `foreman.sh ask` refuses the run when the Foreman's session opened an HTML file over 100 KiB. The check reads
the whole session transcript and counts a `Read` tool call or a Bash command that opens the file with `cat`, `sed`,
`head`, `tail`, `less`, `awk`, `grep`, `egrep`, `fgrep` or `rg`, as a source of `cp`, or on standard input (`<`).
When the check cannot read the transcript, it refuses the run. A file counts by the
larger of its size now and the part of it that the session saw, and a file removed since counts too. Each refusal names
`--mockup <file>`. If the HTML file belongs to another plan, you can clear the session check after the Foreman
opens this plan in the same session. Type `plan.md has no mockup` or answer Yes when the picker asks
"Does the plan `plan.md` have no mockup?" Use the actual file name. The Foreman can then run the ask again.
The Foreman still stores the mockup with `ask <project> mockup` for each filed issue with a
`Mockup lines:` line.

A body can write `Depends on: @<k>` for the k-th issue of the same command, where k is lower than the body's own
position. The command writes the issue's number in its place. A `Depends on:` line with an `@` holds only `@<k>`,
`#N`, `<owner>/<repo>#N` and `<repo> #N` items, with a comma or a space before each `@<k>`. Any other such line, or an `@<k>` that is not an earlier issue, stops
the command before it files an issue. Each body gets the checks of `foreman.sh ask <project> parts <parent> --new`, and
ends with the line `Plan: <plan file name> <first 12 hex of the plan's sha256>`. When the command fails after it filed
some issues, it names them. The filing hook refuses a `gh issue create` of a body with a `Plan:` line, and the
refusal names `ask <project> planissues`. Once all the issues are filed, the command also shows the line
`Plan filed: <the plan's full path> <the same 12 hex>`. The path is where the command read the plan: with no ssh
target, a relative plan path is read in the project's main checkout; over ssh, `foreman.sh ask` reads it in the
Foreman's current directory and copies it to a temporary folder on the project's machine. A plan whose full path holds a control character, such as a line break,
stops the command before it files an issue.

Conveyor saves a copy of the plan when it files the issues. When a card starts, Conveyor checks the copy against
the hash on the last `Plan:` line outside code blocks. The builder and reviewer get the path to the checked copy.
If the copy has changed or Conveyor cannot copy it, the card stops. Older issues with no saved plan still run.

Each issue of a plan gets the last priority label. It does not get the type label that `labels.type` in the pack sets
(such as `bug`), because the issues of a plan are usually features. When the pack sets `labels.areaPaths`, its area
label comes from the first file the body names, else the first word of the title that is a path, else
`labels.areaPaths.other`, as for a card the Foreman files. To change these labels, a body can have one `Labels:` line outside a fenced
block, for example `Labels: bug, area:engine`. The line holds the type label, one label that starts with
`labels.areaPrefix`, or both, with a comma between them. The issue gets the type label only when the line names it,
and gets the area label the line names. Any other `Labels:` line, or a second one in the same body, stops the command
before it files an issue.

In the terminal, name the project and the paths of your plan and mockup. Ask the Foreman to check the plan,
then select **Approve** once for the whole plan. If filing stops, the Foreman uses its record of the issues
it filed. With the same files and issue bodies, it can use your approval again. It checks all the bodies
and resumes at the first unfiled title.

A mockup over 100 KiB when read still needs coverage if it shrinks.
After reading a plan, the terminal Foreman can still file a separate card or add new parts to an issue
with `parts <parent> --new`.

In Claude Code the filing hook does not hold back a feature issue when the Foreman's session has opened a plan file. The Foreman
can still file a plan's issues one at a time with `gh issue create` or `foreman.sh ask <project> card`.
`foreman.sh plan-drop <plan-file>` still runs, but no filing waits for it.

Before `control release`, the Foreman checks each UI issue filed without `planissues --mockup`, including issues you or another session handed off.
The Foreman looks for a mockup in the issue body, including a reference to an `.html` or `.png` file or a local path.
The build machine may have no access to that path.

If the issue names a mockup, the Foreman runs `ask <project> mockup <issue> <file>` with the same HTML file you approved.
Once Conveyor confirms storage, the Foreman adds `Mockup: stored` to the issue body.
If the Foreman cannot find the HTML, the picker asks you for it.
The issue stays on hold until Conveyor confirms that it stored the mockup on the build machine.

### A blocked card that the Foreman takes

In **Needs you**, a failed push and its blocked fix share the **Push** row. **Ask the Foreman** sends
the project and the fix to the Foreman at its next wake. The row says **With the Foreman since** and
leaves the count on each device. A plain note means the Foreman is working on the fix. To put the row
back in the count, the Foreman uses `foreman.sh note <card> --ask <question>`. While you wait, you can choose
**Retry the fix** to keep the work or **Start the fix over** to drop it. While the fix runs, see **Push & Checks**.

The Foreman gets each blocked card first. While it has the card, the card leaves the **Needs you** count. The card
needs you in these cases:

- The Foreman asks you a question about it.
- No Foreman runs. The snapshot gives the reason `no Foreman runs`.
- The Foreman writes no note and no question in 10 minutes. The snapshot gives the reason `the Foreman did not
  respond`.

When no Foreman runs, **Start the Foreman on this card** in Needs you starts one that looks at that card first. See
[Needs you](board.md#needs-you).

The automatic steps come before the Foreman: a review retry, the one retry of a card with no issue, and the answers
that auto mode gives.

The Foreman asks with `foreman.sh note <card> --ask <question> --options <file>`. The file is one JSON object:

```json
{
  "does": "Adds the export button.",
  "wrong": "The build changed nothing: the issue names a table that is gone.",
  "answers": [
    {"label": "Use the orders table", "does": "Builds again on the orders table.", "step": "retry",
     "instruction": "Read from the orders table.", "adds": "requirement", "recommended": true},
    {"label": "Stop the card", "does": "Closes the card.", "step": "stop"}
  ]
}
```

If the card's host does not answer before the time limit, the command fails and tells you that the question may be stored
already. Run `conveyor.sh foreman status` before you ask again. A stored question shows there as
`asked the owner on <card> at <time>: <question>`.
If Conveyor did the step of your answer in the last hour, the question shows as
`the owner answered "<answer>" on <card> at <time>: <question>`.

Two cards cannot have an open question with the same text, so that your answer goes to one card alone. The command
refuses the second question. Put the card's ID in the question to make it different. When the first question ends, a
different card can use its text. If two such questions are open from an earlier
version, an answer in a picker goes to neither card. The Foreman must post them again. Give two to four answers, with
one recommended. The command refuses a file that breaks a rule, names the rule and changes nothing. Conveyor runs the
step of the answer that you choose:

| Step | What Conveyor does |
| --- | --- |
| `retry` | Gives the card back with its work. The next build and its reviews get the instruction. |
| `fresh` | Starts the card over. The next build and its reviews get the instruction. |
| `land` | Lands the kept work. The open findings become follow-ups. |
| `stop` | Closes the card. |
| `foreman` | Sends the answer to the Foreman. |

`retry` and `fresh` need an `instruction`. With it, `adds` can be `limit` or `requirement`. Needs you then says which of
the two your answer added to the card. An answer in your own words always goes to the Foreman. This is
also true on the Board, and in the picker of a terminal Foreman, when your words are the same as the text of an answer. Claude Code does not
always tell typed words from a selection. Thus an answer in its picker that has the step `land` or `stop` goes to the
Foreman, which then does what the answer says. To have Conveyor run that step itself, click the answer on the Board. `retry` and
`fresh` run from the picker of Claude Code, also when you type the exact text of the answer.

When you choose an answer with the step `retry` or `fresh`, Conveyor first adds its instruction to the card's text under
`## Owner decisions`, as `conveyor.sh decide` does. For a card of an issue, that text is the issue's body in your tracker. If
Conveyor cannot write it, the card stays blocked and the question shows the reason. You can then give the same answer
again, and the text gets the instruction one time only. When auto mode takes the answer, only
the next build gets the instruction.

A question from an older version of Conveyor can have an instruction that Conveyor now refuses, such as a blank one. Conveyor
does not run that answer. The card stays blocked and the question shows the reason. Choose another answer, or answer in
your own words.

The question is on the Board and in the Foreman's session. The first answer counts, and closes the question in the
other place. A second answer changes nothing, and tells you who answered and when. This is also true for an answer on a
card that is no longer blocked. If a step fails, the question stays open and shows the reason. A long reason shows
only its start and its end, and the loop's log has all of it. An answer from a Board tab that still shows the
question from before the failure changes nothing, and tells you to read the card again. An answer in the
Foreman's own picker goes to the card at once. If the card's host did not answer, the Foreman sends it again with
`foreman.sh note <card> --answer <answer>`. An answer that you gave before the Foreman posted the question does not
count. An answer in the picker of a session that no longer has the Foreman role does not count either: the question
stays open on the Board. If you answer on the Board while terminals are unlocked there, the Board also answers that
card's picker in the session of the project's Foreman. When your answer is for the Foreman, that picker gets only a
note that you answered, and the Foreman reads your words in its next wake. For a Claude Foreman, the question must contain the ID of that
card. It can also contain the ID of a related card. If a different card has a question with the same text, or had one
before, the picker stays open, because it can be the old picker of that card. The picker also stays open in all other
cases. Your answer there changes nothing, and tells you and the
Foreman who answered first and when.

When the Foreman takes a blocked card (it runs the card by hand, files a fix card, or asks you with a picker), it
writes one line about it with `foreman.sh note <card> <what it does>`. The start text names the
`foreman.sh procedures "<section>"` form for taking a blocked card, and this step uses the `"A blocked card you take"`
section. `/pulse` then
shows the card under `FOREMAN HAS IT`, with the note and its age, in place of the block reason, and not under
`NEEDS YOU`. On the Board, the card (or a failed push with a work note) leaves the **Needs you** count and shows in
**Foreman has it** after all other groups in Needs you, with a quiet count. Its row shows the card number and title,
the note and its age, and the folds **Why it blocked**, **Changes in this card** and **More**, which has the card's
actions. A card whose work is already on
main keeps **Shut card** (with `--done` for a split part), and a failed push keeps its push actions and failed-file
list in **Why it blocked**. With only such cards, the dock shows **Nothing needs you** above the group, and
**Blocked** stays openable. A card that waits for your answer to the
Foreman's picker gets `foreman.sh note <card> --ask <the question>`: it shows as a blocked card in
Needs you, with `Waits for your answer`, the note and the block reason. When the command saves either note, it tells you where to see it
in `/pulse` and on the Board. In Antigravity, run the command from a shell that the Foreman's session
started. Only the Foreman's own session can write a note, and only on a card that is
blocked: on a card that was retried, landed or was shut, the command fails and says so. It also fails on a card that
waits for your yes (a visible change or a lint policy change), as Needs you shows that card already. A new note on the same card
replaces the one before.

The note is kept with the card's project, on the machine where the belt runs (`foreman-notes` in that project's state
folder), so /pulse and the Board show it also when the Foreman runs on your own machine. A note shows only while its
card stays blocked and the Foreman keeps the note alive. The Foreman's Conveyor watcher does this at each poll, while
the terminal holds the role or the Claude process runs the session that holds it. The same poll tells each project that
a Foreman runs. The watcher also renews
the note once a minute while the Board is idle. When the card is retried or held, lands or is
shut, the note goes away at once. When the session ends, another session takes the role, or you open another session in the
Foreman's Claude process with `/resume`, the note goes away within five minutes. While the watcher is down, the notes
go away too. A note that went away does not come back, also when the same session starts again: the Foreman writes
it again.

The Foreman's reply to a wake says only what needs you, and the `Done without asking` line for each step it took on a
standing yes since its last reply. While a push is blocked, the reply can also have one line that says what blocks
the push and which card clears it, for example `Push blocked: typecheck-web failed after #12; cleared by <card>.`
After a wake about a slow push, the reply can have one line with the cause, what the Foreman did, and the fix, for
example `Slow push: one test hangs; stopped; filed as #42.` A
wake for a blocked push with the same check and the same error as an earlier one says that it is a repeat of that
block, not a new one. A new block on the same commit, with another check or error, gets a wake of its own. When that new
block has the same push wake key as a block already reported on that commit (same commit, fix card and fix-card state, or both
without a fix card), the wake says it replaced the earlier block as a new block. When it has a different key (for
example, another fix card or fix state, or no fix card after one with a fix card), it gets an ordinary blocked-push wake
that does not say it replaced the earlier block. While the fix card of a blocked push is on the belt, one wake names the card and its step, and
says that nothing is asked of you. When the push goes through after such a wake, one more wake comes, and the reply says
`Push went through: <what>.`, for example `Push went through: the push block of typecheck-web is cleared.` That line
does not say that the check passes, because Push anyway also clears the block and does not run the check.
If the reply leaves the line out or says that the check passes, the Foreman must write it again until it is right.
If none of these is owed, the reply is the one word Idle. When you type a message or
answer a picker in that turn, the reply answers you, and these limits do not apply to it. But while a wake names a
blocked card as `not yet reported`, or names it in its own first wake (`<project>: <card> is blocked since <time>:
<why>`), the Foreman cannot end its turn until it takes a step on that card: it logs an act
for it with `auto act`, you answer a question about it, or the card moves (retried, shut or landed).
If you cancel the picker, the wake stays pending. In a terminal, the Foreman checks the saved state and the reply
before it shows you the answer. It can correct the state once and the reply once. If a card still needs a step or
a plugin problem still needs an issue, it can try again, up to three corrections in all. Then it pauses and tells
you what still needs attention. The same rule for blocked cards holds on a turn
that you open, while `foreman status` names a card `not yet reported`, also when the build host is down and the
status shows the last snapshot. A `retry` of the card counts as a step also when its health does not read and the
last snapshot still shows it blocked. When the build host is down but the build host made the last snapshot after the wake and
does not show the card, the card has moved, and the turn can end. A card that has waited two minutes or more for your answer to the decision its build
session asked is named too, as `not yet reported: asks #N (card <id>)`, on any turn. The Foreman cannot end the turn
until it asks you about that card, you answer a question that names the card, or the card leaves its decision step.
With auto on in full, a card whose question `auto decide` lists under `## Waiting for the owner` in the auto log
also lets the turn end: the question waits for you. The auto log on the build host that has the card counts too.
A split part that is still held after you released its issue is named too, as `not yet reported: released but held
<card id> (issue #N)`, on any turn. A part filed as a GitHub issue is named by its number, as `released but held #M
(issue #N)`. This shows that your release did not reach the part. The Foreman cannot end the turn until it runs
`control release <card id>` (or `control release M`) on the part, holds it again because you said so (`control
hold <card id>` or `control hold M`), or asks you a question that names the card. A question names `#M` with its
project, as `alpha #M`, or with its repository, as `example/alpha#M`: a bare `#M` can be an issue of another project.
A part held for its own reason is not named: it waits for your yes to a visible change, it waits on another card or
issue, or you held it after the release. A wait that `control force` lets a part past does not count, so the hook still
names that part. To find a wait, the check makes a new snapshot when the turn ends, so it sees the same wait as the pick. The check allows
three minutes for the snapshot, or longer if you set `ASK_LIMIT` above 180 seconds. If the snapshot fails or runs
out of time, the Foreman names the part.
An act logged with `auto act`, or an answer you void, does not count for such a card. The act or the question
names the card by its id. A card that the wake names by its issue can also be named by its project and issue
together, as `alpha #7`, or by the project's GitHub repository and the issue, as `example/alpha#7` or the issue's
link. The repository is the one the build host's checkout has, so an issue of your fork names no card. A card's
name, or `#7` alone, names no card. A question that a hook refuses, as with auto on in full, does not count. A wake
text that you paste into your own message does not start this check. A problem that the Foreman finds in Conveyor itself always needs you. Who files it depends on the project:

- In any other project, you file it in the plugin's repository. The Foreman says it on a line of its own:

  `Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what it expected>[, cause not checked: <what the Foreman thinks the cause is>], card <card>, evidence <path>`

- In the plugin's own repository, the Foreman files it there at once, as it files any other issue. The issue is held
  until you say yes. The line names the issue number. Other words can come after the number:

  `Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what it expected>[, cause not checked: <what the Foreman thinks the cause is>], card <card>, evidence <path>, filed as #<n>`

  If the line has no issue number, the Foreman cannot end its reply. It gets the reason and files the issue. When the
  Foreman starts, it gets a list of the entries in `plugin-bugs.md` that have no issue number. The list holds only the
  entries that fit in the start. A line after them tells the Foreman to read `plugin-bugs.md` for the rest. When no
  entry fits, one line in place of the list tells it to read that file. For each entry, it first looks for an issue that already reports the problem, such as
  one that you filed, and uses that issue's number. It files only the entries that no issue reports.

The line says what the Foreman saw: the command or step, what it did and what the Foreman expected. A cause that the
Foreman checked in the code or the logs goes in what it did, with where it checked. A cause that it did not check goes
in the last part of the line before the card, as `cause not checked: <text>`. The line is never refused for that part.
A clause that holds `[likely]` outside the part is noted inside it. When the command or step itself holds `[likely]`,
it stays first in the line and also starts the part. The other parts stay where they are. The report that you file from the Board shows the
part on its own line, as `Cause (not checked): <text>`.

Each such problem also goes into `plugin-bugs.md` in the Foreman's folder, one line each: the time, the card, what the
Foreman saw and the evidence path. If the Foreman reports the same problem on the same card again, the new note
replaces the unfiled note in its place. A note on another card stays, even if it uses the same words.
If Conveyor refuses a reply, the Foreman can rewrite the report in the same turn. This also works in the terminal.
If the rewrite reports only unfiled problems, it replaces that turn's notes even if every word changes.
If the reply omits the report, the notes stay. A single filing for a single note clears it even if the words change.
When the Foreman files one problem and leaves another out, the omitted problem stays on the list
even if the reply adds a new problem.

A line with `filed as #<n>` does not go into the file. It removes the line of
the same card and the same command or step (the text before the first comma), and an older line of that problem that
already has an issue number. It also removes an older line that has the command after `cause not checked:` when
every part before its `cause not checked:` part matches a part of the filed line (after the command and before the filed
line's own `cause not checked:` part) in the same words. For example, `exits with status 1, it should pass, cause not
checked: setup fails` is removed by a filed line that says `setup fails, exits with status 1, it should pass`. Matching
only the first part is not enough: if any part before `cause not checked:` does not match the filed line, the older line
stays. A part of the filed line's own `cause not checked:` part does not count. A line for another card or another command stays. When
the line and the filed line both have a `cause not checked:` part after the first part, the line stays if it has a
part before its `cause not checked:` part that the filed line does not have before its own. Each part must use the
same words: a line that says `it should succeed` stays when the filed line says `it should pass`. For example,
`setup fails, exits with status 2, cause not checked: make all runs twice` stays when the filed line says
`exits with status 1`. Upper and lower case in a command are
different, except for its first letter: `git -C` and `git -c` are two commands. The Board's Health panel and `/pulse` then show "N plugin problems noted", with
the path of that file.

Before the first poll, the waiter switches to the project's Conveyor version if it is installed. If the project
changes versions later, the watchers stop within a minute and start again from the new version. A terminal session
keeps its version until it saves the active call and closes the connection.
A card that lands while the version changes still wakes the Foreman. An update does not delete a version
that the Foreman's watchers still use. A later update deletes it, after those watchers stop.

### One card's state

`foreman.sh ask <project> diag <card id | issue>` shows one card in one call: its steps, what it runs now, its last
review and, when it blocked or failed, the reason and the end of its newest error or test log. With an issue number,
it lists the cards of the issue and shows the newest. It changes nothing. The output is 2,500 characters at most. Add
`--full` to get all of it ([Commands](commands.md)).

## Is the Foreman listening?

`/pulse` and its pane show one Foreman line:

- **Foreman listening**, in the color for success: this session is the Foreman, its waiter runs from the Conveyor
  version that the project uses now, and its four watchers run. A watcher that the waiter has not started yet, or
  starts again after a short pause, shows as `starting`, and the line still says the Foreman is listening. While a
  stop replaces the waiter, each watcher shows as `starting`.
- **Foreman not listening**, in the color for a warning, with the reason:
  - `not the Foreman session`: another session has the Foreman role, or no session has it. In the Foreman's own
    session, run `/conveyor-belt:foreman` to take the role again.
  - `waiter starting again`: the waiter stopped less than a minute ago. The next one starts on its own (see below).
  - `waiter down: <why>`: no waiter has run for more than a minute. `<why>` is the reason the last one gave when it
    stopped. Your next message to the Foreman starts it again.
  - `watcher: down since <time> (<reason>)`: no waiter runs, so no watcher runs. `<time>` is when the first waiter of this
    stop ended, or stopped its watchers to move to a new install, in UTC. A new waiter that stops before it starts its
    watchers does not change it. `<reason>` is one of the two reasons above.
  - `no waiter running`: the waiter that runs is not this session's.
  - `waiter on an old install`: the waiter runs from a version that the project does not use now.
  - `watcher: down since <time> (<name>)`: one of the watchers (`conveyor`, `limit`, `alerts` or `idle`) stopped too
    many times in an hour. Claude Code starts it again at the next stop. A `WATCHER DOWN` wake names
    it. `<time>` is when the waiter wrote it down, in UTC.

`/pulse` and the pane show one more line under it: the session that has the role, the waiter's process and its
version, and the state of each watcher. A project where no session has the role and no Foreman is set up shows no
Foreman line. The line comes from
the files in the Foreman's folder and from the process list of this machine. It does not start the waiter, and it
does not ask the host.

## The watcher recovers by itself

In a terminal, the waiter stays open across turns. If it stops, check `waiter.log` and restart the terminal Foreman.

In Claude Code, the waiter wakes the Foreman by ending. Before it ends, it starts a new waiter. The new waiter listens while the
Foreman answers the wake. A wake that comes during that turn waits. The Foreman gets it when the turn ends, and gets
it once.

A Foreman session that Claude Code starts or resumes gets its waiter at once, when the session starts, also when no one
types into it. That waiter can wake the session. When a waiter that can wake the session already runs, the start
leaves it running. The waiter can still deliver and acknowledge wakes after the shell that started it
removes its temporary folder.

When the waiter stops for any other reason, the next prompt or successful tool call of the Foreman session starts it again. A
check of the waiter's process runs at each of them. It starts a waiter only when none runs, and only one. A session
can go on in a new Claude process. The waiter of the old process then stops, and the start of the new process, or its
next stop, prompt or successful tool call, starts a waiter for the new one. A wake that the old process did not get stays, and the new process gets it. When the
session is idle, no check runs. A waiter that stops in a way the next paragraph does not name then stays down until
your next message.

The waiter also starts again by itself when its watchers stop while the session runs, as when an update of the
engine stops the waiter, when the waiter of the new version does not start, or when the session no longer reads the
waiter's hook after Claude Code's `/restart`. It does not start again after
`/conveyor-belt:foreman off`, after another session takes the role, or when the session ends. Every 30 seconds it
checks if a waiter runs. When none runs, it starts one from the newest Conveyor version installed on this machine
(the newest folder under `versions/`). That waiter listens until the next stop, so a wake it finds comes when the
next turn ends. It tries 10 times at most. After that it writes one line to `waiter.log` that says the tries did not
keep a waiter running, and `/pulse` shows `waiter down` with that reason.

If another process still holds `waiter.lock` after a stop tries to take over, the stop records the process IDs and
commands it can see with the file open in `waiter.log`. The session can continue. When the lock is free, Conveyor
starts a listener if the session still has the role and no other waiter took over.

The file `waiter.log` in the
Foreman's folder (`foreman` in the folder that `conveyor.sh state-dir` prints) has a line each time a waiter starts and each time
one stops, with the reason. A waiter that was killed has no time to write its reason. When a stop, a session's
start or a check hook takes over from it, a line names the take-over and why. When that take-over kills it, the next
line says so: `the waiter <pid> did not stop in 10 s: killed`. When something
else kills it, its start line is the last line. The file `conveyor-polls.log` in the same folder has a line for each poll of the Conveyor watcher: when it
started and ended, how long it took, what it read for each project (the snapshot, health or nothing) and if it woke
the Foreman. After each project’s result it gives the snapshot time and the number of blocked cards in that snapshot.
It says `unavailable` for each reading it lacks. It keeps only its newest lines. Use it to find why a wake came late.

## The Foreman on your own machine

The Foreman can run on your own machine while the belt runs on a host. Give your machine's host file (its
settings file, `~/.config/conveyor/host.json`) the host's `ssh` target and the project's record as the host has it:

```json
{"ssh": "devhost", "records": [{"repo": "shop", "main": "/srv/repos/shop"}]}
```

A checkout here whose `origin` remote is that repo gets that record, even when its path is different. The Foreman then
asks the host about the record over ssh. Open decisions for that record come from the ledger of this checkout.

## Away and auto

- `/conveyor-belt:away`: the owner is away. The Foreman works by the owner's own away rules, the file that the host
  file names as `foreman.away`.
- `/conveyor-belt:auto on | narrow | off`: the Foreman decides the owner's open decisions (the Board's ledger) for
  them, by their recorded way of deciding. It logs each decision with its question, pick, reason, and until when its
  answer can be changed (and what stops the work after that), in `<state folder>/auto/<date>-<time>.md`. `on` decides every open decision that has a recommended option.
  `narrow` decides only formalities: an answer the owner already gave to the same question. It never decides what the
  pack's `auto.reserved` holds (the pack is the project's settings, `.conveyor/project.json`; by default production deploys, deletes, new feature flags, security and password
  settings, configured product values, and license or consent questions). Those are listed under "Waiting for the
  owner". It also never decides a question that starts with `ONE-WAY: ` (in capitals), including a build's question
  `Card <card> (#<issue>) asks: ONE-WAY: ...`. A session uses that mark when a wrong answer cannot be put right by a
  later change, for example a saved file format, a public name, data that is removed or a message that is sent.
  `auto decide` leaves a marked question open in both `on` and `narrow` under "Waiting for the owner" with the reason
  "hard to undo", even when it has a recommended option or your ruling log holds the same answer to the same question.
  The mark stays in the question everywhere it shows. A question that only has the words "one-way" in its text is not
  marked. A band above the prompt shows whether auto is on. Each open session checks the mode and decision
  count when it prepares a prompt and before it opens a picker.
- Three `needs you` items from the engine are open decisions too, so auto decides them like any other
  ([Cards](cards.md)). A card that is blocked with its work kept: the recommended step is "Retry keeping the work",
  which gives the card back as `conveyor.sh retry <issue>` does. Auto retries an issue once for one block reason: when
  the issue is blocked again for the same reason after that retry, auto leaves it under "Waiting for the owner". A retry you pick yourself counts when you chose "Retry keeping the work", and does not count when you chose "Fresh retry". An issue that the nightly whole test filed for a test
  that fails on main, and the engine holds: the recommended step is "Release it, first in the order". On `narrow`, auto
  decides one only when you gave that answer to the same question before. After an engine upgrade, the engine can ask
  this decision again with no recommended step, when it cannot tell if an older engine acted on your answer. Auto
  does not decide that one: it stays under "Waiting for the owner". A card that stops for your yes to a lint
  policy change or a visible change: the recommended step is "Approve and retry", which approves the card as
  **Approve** on the Board does (on its GitHub issue, when it has one) and gives it back (except a fast-lane landing
  whose kept branch is lane-held: auto cannot give it back, and it stays held for the owner). Auto leaves any of them under
  "Waiting for the owner" when its text holds a word of `auto.reserved`, such as `delete`. A main-red fix card is not
  a decision, so auto does not touch it.
- Auto goes on deciding on the build machine (the host that has the card record) while your machine is off or the
  Foreman session is not running. Each time the engine posts a new open decision, the engine decides it by the same
  rules as `auto decide`. It logs each decision in the auto log on that host, then takes the step that the answer
  names. When `review-retry` is on, the engine also retries eligible review blocks ([Standing yes](#standing-yes))
  and logs that step in the ruling log. When the Foreman runs on your own machine, `/conveyor-belt:auto on`,
  `narrow` and `off` set the same mode on the host, with a log of its own there. `on` and `narrow` first send your
  picker answers from the ruling log on your machine to the host, with the items of `owner-way.md` on your machine,
  and each `auto decide` of the Foreman sends them again. Typed messages, standing approvals, lane decisions and
  dashboard answers stay on your machine; their IDs, sources and text are not sent to the host.
  When the items of `owner-way.md` change, or when the record of the items last sent to a host cannot be read, the
  end of the Foreman's next turn sends the current items to the host (even when the list is empty). This also occurs
  while auto is off, because the watcher on the host holds a card for `review-retry` by the items it got last
  ([Standing yes](#standing-yes)). If the host does not get them, the Foreman tells you, because the engine and the
  watcher there decide by the items they got last.
  The Foreman tries again at each stop. If the host stays offline, you can still get the corrected reply.
  When the Foreman session starts again, it reads that log and
  tells you what the engine decided. What `auto.reserved` and `owner-way.md` hold, any `ONE-WAY: ` question, and anything
  against one of your rulings, still wait for you.
- `owner-way.md`: a project can keep a written profile of how its owner decides. Make it from the ruling log, and put
  it in the Foreman's folder, beside `rules.md`: `foreman` in the folder that `conveyor.sh state-dir` prints. For a
  group in `foreman.groups`, use the folder of the first project in the group. The
  Foreman keeps it current. While auto is on, the Foreman reads it before it decides. It keeps the file's "Never
  decide; ask" and "Hard lines" sections as it keeps `auto.reserved`. `auto decide` leaves a decision under "Waiting
  for the owner" when its text holds an item of those sections (a `- ` line under the heading), as it does for a word
  of `auto.reserved`. When the engine cut a long question, `auto decide` also reads the whole block reason or case
  list that the engine kept. So a question under "Waiting for the owner" can name no such word or item: it is in the
  part of the text that the question does not show. The plugin ships no such file. With no file,
  auto reads the ruling log, and on a host, the items of `owner-way.md` that your machine sent there.

## Standing yes

Some routine steps get the same yes from you each time. You can give that yes once, kind by kind. The Foreman then
takes those steps without asking. Each kind but `push-stop` starts off. Run `conveyor.sh auto standing <kind> on` to
turn one on, or replace `on` with `off` to turn it off. You can also use the Board: the Rules tab shows some of the
kinds, and **Autopilot** in Needs You shows all but `push-stop`. The pack keeps the list as
`auto.standing`, and `push-stop` as `auto.pushStop`. A kind works whether `/conveyor-belt:auto` is on or off.

- `asked-fix`: you report a problem or ask for a fix. The Foreman files the issue and queues it at once.
- `review-followup`: the review of a card you approved files a follow-up. The Foreman queues the follow-up when it
  only finishes or corrects that card's own change. While this kind is on, Conveyor does this itself for a follow-up
  on a pipeline file: when the finding names only files of its parent card's change and no word of `auto.reserved`,
  the follow-up is not held. Any other finding on a pipeline file, and every one while this kind is off, gets no
  follow-up: it goes on the self-heals list as a real bug ([Declined findings and follow-ups](cards.md#declined-findings-and-follow-ups)).
  A finding of a release fix card still gets a follow-up.
- `release-check`: a check fails in a release you asked for, such as a false privacy hit or a red test file. The
  Foreman runs `conveyor.sh release-run fixcards <version>` for the failed test files: their fix cards are bundled
  by area. It files one fix card for each other failure, with the line `Release fix: <version>` in its body. When the
  fix lands, the release goes on. After a failed suite, Conveyor runs the suite again itself when each fix card has landed
  ([Fix cards of a failed suite](releases.md#fix-cards-of-a-failed-suite)).
- `fixed-block`: a fix that landed removed the cause of a blocked card. The Foreman adds `Depends on: #<fix>` to the
  card's issue and runs `conveyor.sh retry <issue> --fresh`.
- `review-retry`: if a fix for a serious finding fails to hold at the review limit, the card stops.
  If any finding has the mark `[visible-unapproved]`, the watcher wakes the Foreman and asks you to check
  what `Visible change approved:` covers. The card stays blocked even with auto on.
  When the card lands, each open finding becomes a follow-up
  ([When the fix loop ends](cards.md#when-the-fix-loop-ends)). For an issue at the follow-up depth cap, a P0 or P1 gets a card
  of its own and a P2 or P3 goes on the self-heals list, in place of a follow-up. This kind acts only on a card that the card records
  still show blocked because the fix for a finding did not hold after its fix rounds. The Foreman's watcher runs
  `conveyor.sh retry <issue>` for that card on the host itself, one time for each issue, and logs the step in the
  ruling log. For a card with no GitHub issue, such as a split part or a review follow-up, it runs
  `conveyor.sh retry <card>`, and the log gives the name of the card. Each retry gives such a part a new card ID, but
  the part still gets only one retry. If the belt or the Foreman already retried a review block of that part, that was
  its one retry. You or the Foreman can still retry the work by hand. Only a landing starts the count again.
  If you reopen the issue after it lands, the watcher can retry it once again.
  A card whose work a later card took over is not retried. If you
  turn the kind off, or add a word to `auto.reserved`, the change holds for each retry after it, also when the watcher
  already has a list of cards. The same is true on a build host after it gets a new item of your profile. A retry made just before you turn the kind off still goes in the ruling log. The log gets one entry for each retried card, and only after the retry. If a line of the log is damaged, the engine does not add the entry. The message names the line to repair or remove. While auto is on, the engine on the host does this step too, also when the watcher is not running. The
  Foreman gets no wake for that card and does not tell you. If the retry fails, the blocked card wakes the Foreman, and
  the wake gives the reason of the failed retry. The engine does not retry a card whose block reason holds a word of
  `auto.reserved` (a finding tagged `[security]`, for example) or an item of the owner's profile, or when it cannot
  read `auto.reserved` or your profile on the host. Only a whole word counts: `rea` holds "the rea check", but not
  "already". The watcher then leaves the card blocked and wakes the Foreman with the block's reason. For a word or an
  item, the wake and each later reminder of the card also say that review-retry left the card for you, and name the word. The Foreman puts the card to you. The retried card goes through its review, its tests and
  its landing as any card does. If a fix fails to hold again, the card comes to you in **Needs you** with both
  block reasons. A card with no issue shows only the reason of its last block there. Auto leaves the decision to you. A review block of another form,
  such as "review <n> is NO-GO with no finding to fix", is not one that `review-retry` acts on. It gets the usual
  decision, and auto can answer it with a retry.
- `shut-on-main`: when Needs You says a change is already on main, the Foreman shuts the card. For a split part,
  it uses `shut <card> --done` so the parts that depend on it can start.
- `push-retry`: when Needs You marks the retry safe, the Foreman can run `push-now` once per failed head.
- `first-test-retry`: the first time tests block a card, the Foreman retries it once and records the failure in the
  ruling log. If the card has an issue, the Foreman also comments on it before the retry.
- `push-stop`: the Foreman looks at a slow push and can stop it in two cases only: a fix of its failure already landed,
  or its result is no longer needed. The Foreman gives the reason, and the stop writes it to the ruling log. This kind is
  on in every project until you turn it off. While it is off, the Foreman cannot stop a push: it gives you
  the reason, and you run `conveyor.sh push-stop` or turn the kind on. A stop whose reason names
  anything that `auto.reserved` holds goes to you too, even while the kind is on. The next push runs all its tests.

The Foreman can also push what landed with no tests (`conveyor.sh push-anyway`) in two cases only: the failure is in a
test and the changed product code is right, or the test run cannot end. It must give a reason, and it tells you in one
line. Conveyor refuses it unless the last push failed in Conveyor's own push tests and its result names a failed test
file. A pre-push hook that failed, stalled or timed out does not count, and nor does a Push anyway that failed. When the last push ended with no result in the card records, Conveyor refuses it too. It looks again when the push that runs has ended, as that push can fail in its hook meanwhile. To end a push that runs, or the full test run of
**Push landed**, it also needs `push-stop` on. In each other case, you press **Push anyway** yourself.

Some steps always go to you, whatever kinds are on: new engine behavior that you did not ask for, a design choice, a
release that you did not ask for, and anything that `auto.reserved` holds.

The Foreman's start text lists each kind that is on, with these limits. It reads the kinds from each project's pack
on the host that runs its belt, where the Board turns them on or off. The commands the Foreman runs for a kind also
run on that host, for that project. `conveyor.sh auto standing` is different: it reads the pack of the checkout where
you run it, not the pack on the host. Each step
taken under a kind goes into the ruling log with its kind (source `standing`). When the engine files a review
follow-up that `review-followup` lets through, its line names the follow-up (its issue, or its card when it has no
GitHub issue) and its parent card. It also gives the count of the findings that were not held, and each of them. A
step that the Foreman logs with `conveyor.sh auto act` keeps the text the Foreman gives. For each kind but `review-retry`, the
Foreman then tells you about it in one line.
