# The Board

The Board is a local web page that shows the belt: what needs you, the cards on the belt and their steps, the queue,
what landed, the Declined Findings and why, what each card cost, and the loop's health. With more than one project on
the machine, it shows the machine's one Conveyor on every tab, each project in its own section of the Rules tab, each
Foreman, and a filter and a sort by project on every list.

When the Board refuses a change, it shows the reason in plain text. If you need to sign in again, the Board
asks you to log in.

## Pulse

Pulse shows the belt in a narrow pane you can put beside your CLI.
On desktop, choose the **Open Pulse** icon between **Preferences** and **Keys** in the top strip.
It looks like a window with a shaded pane on the right.
At 1380 pixels wide or less, choose **Menu → Open Pulse**. Both open Pulse in a new tab.
You can also open Pulse at `/pulse`, `/pulse/` or `/pulse.html`.
The pane shows all projects. **Pause** acts on the primary project unless you select a project.
Its tooltip names the project when the pane shows more than one.
The header adds the hourly rates for the projects in view and shows today's spend for the same projects.
A project with no running hours in the last 24 hours adds zero to the combined rates.
If the Board could not read a project's rate, the header shows a dash for that rate.
If Pulse cannot read another project's Board or Tests part, it shows a fault mark with the reason.
While the pane is visible, Pulse tries again every 15 seconds. The mark clears when the read succeeds.
Open `/pulse?project=sample` to see `sample` and its Foreman. The link keeps the project when you sign in.

If you use SSH and the host's checkout is absent from this machine, the Board looks for a local checkout
of the same project. It checks registered Foremen with a session first, then the other registered Foremen,
the checkout that holds the decision ledger and the folders beside the Board's checkout. For Fast and Research
lanes, it also checks the main checkout of a lane worktree recorded in `records[].lanes.research.worktree` or
`records[].lanes.fast.worktree`. If there is no local checkout, you can still start a **Foreman**, a **Fast lane** or a
**Research lane** from **+ New terminal**. The Board then copies the project to this machine first.

The header shows the cost and the work rate. The strip below it counts cards on the belt, ready,
waiting, landed but not pushed, and in need of your help. In the Claude Code side pane
([/pulse](units.md)), the count band also shows `TO MERGE` between `WAITING` and `NEEDS YOU` while
cards wait in an open landing pull request. Press **1** for **Board**, **2** for the actions tab,
**3** for **Belt**, **4** for **Needs** or **5** for **Landed**.
To open or close the machine details, press **m** or choose **Machine** at the bottom of the pane.

On **Board**, choose the bug count to read the Foreman's notes. Open **Machine** to check the waiter,
watchers, test map and weekly limit. Choose a **Needs you** row to open the card in **Needs**.
The weekly limit meter on **Board** and the **Used** percentage in **Rules** show the age of a
reading after 15 minutes, even if the page receives no new data. If Conveyor pauses at the limit
on an old reading, the age appears at once.
For Claude and Codex, the Board compares the readings on both machines and shows the newer one.
If the build machine read the same Claude account less than five minutes ago, the Board skips its
request. If Anthropic refuses a request, the Board keeps the last reading. The log gives the retry time.
Choose a **Build matrix** row for the live command or test count. When tests run one file at a time,
the bar counts finished files and the label shows the current file number. The six bars show Build, Review, Fix,
Test, Land and Push. **Belt** shows each open card and marks steps that have run for ten minutes or more.
When a step ends, its name stays on the card until the next step starts.
**Board** shows the last five landings. **Landed** shows all of today's landings in the feed.
Each row shows the cost and a tag for its push. A landed fix card reads **Fixed main** with the commit.
Choose **Push** in the top strip to see each project's push above Pick order. Open **In this push** or
**Waiting for the next push** to see the landings. Pulse and Live Floor show each split part with its own title.
Until Conveyor reads the landings in the push commit, you see only the total. Later landings wait for the next push.
**Preparing** shows when Conveyor gets the worktree ready, chooses test files and checks for files that
passed before with the same inputs. The bar counts the files checked. It starts again at **Testing**.
**Testing** shows how many files ran, how many Conveyor skipped and how many it needs to check again.
**Checking failures** runs those files again, each alone. You see how many finished, passed or failed again.
**Finding the cause** looks for the landing that broke each file that failed twice.
You see the number of the run and its commit, such as "run 2 of at most 6, at fb77d53dc". In this step, the time at the
end of the first line is the time of the whole search, and the bar counts runs. After each run, you see the
runs done, such as "3 of at most 8 runs done", until the next run starts.
Pulse and Live Floor list those files. **Now** names the current file and shows how long this run of it has taken.
In **Finding the cause**, **Now** shows only while the test runs, not when the next run waits for a landing to end.
The bar starts again at each step and disappears when the last file finishes.
When the checks pass, look for **Push to GitHub**.

After more than 60 seconds without a sign from the push, you see **No sign from the push for 3 min**
with the time since the last sign. If the process is gone, the Board says so at once.
If the Board cannot reach the build machine, it reports the connection problem instead.
If Conveyor cannot read the push records, Health, Push & Checks and Pulse show the error.
The Foreman waits for the push records before it confirms a push or tells you a landing is ready.
When it can read the records again, it skips alerts it already sent for the same push failure, refused merge or owed check.
If the push fails, check the first failure, the fix card and the next step. If landings wait, **Starts** gives
the project's rule. If automatic pushes are off, use **Push now** to try again after a failure.
When nothing waits and the last push succeeded, **Pushed** shows the commit and how long ago the push ended.
If **Send landed cards to** is **Pull request**, no landing waits and no push runs, the Push row on Pulse and Live
Floor says **1 pull request waits** and **Waits for merge**. The pull request number and card count link to the pull
request. If Conveyor merges it automatically, the row names the **Merge pull request** rule, **Release** or **Idle**.
After the merge, the row shows **Merged** and the time of the merge.
While landings wait, a push runs or a push has failed, the **To merge** row shows the same link, card count and rule.
Its count leaves out the landings that wait for the next push.
In card titles and section headings, the pane shows text between backticks as code.
Choose **Ready** or **Wait** to see Pick order. When Pulse shows more than one project, each Pick order row shows its
project tag. You can undo Pause or resume a paused project and undo that.
You cannot undo Resume on a stopped project.

Only admins can push landed cards or merge a landing pull request from the Board.
In Pulse, this also applies to the dock on `/terminal`.
With more than one project, look under **Push** for the project you want.
**Push now** shows how many landed cards wait for a push. With one project, use **Push** in the bottom bar.
Press the button, then **Confirm push** within five seconds.
When a landing pull request is open, **Merge PR #\<number\>** appears in the same section or bar.
To merge it, press that button, then **Confirm merge** within five seconds.
When remote checks are not green, the button tooltip and the confirmation notice show the check status and the note
"GitHub blocks this only if the check is required there."
The pane reads `data.js` every 15 seconds if the live feed stops.

The **Actions** tab groups push and merge buttons by project. The page's project comes first if it has work to do.
Press **p** to pause or resume the selected project and **a** for all projects.
Press **s** to stop. Check how many cards will return to the queue. If the count changes, confirm again.
Press **l** to test and push, **n** to push now, **t** to run the full suite or **g** to merge the pull request.
When a button asks you to confirm, press it again within five seconds. Press **u** while **Undo** shows.
When remote checks are not green, the actions tab shows the compact check status chip, a run or commit checks link
when available, and the note "GitHub blocks this only if the check is required there." beside **Merge the pull request**.
Manual merge stays enabled.

On **Needs**, choose a card to open or fold it. With focus on that card, press **a** to approve,
**d** to decline, **r** to retry, **f** to fix, **h** to hold or **c** to close it.
Choose a changed file, test, log or finding to open the evidence drawer in the pane.
If a read fails, the drawer shows the reason alongside any lines it could read.
Read the saved lines. For a file, choose **Copy Path** to copy its path. Choose **Before** or **After** to enlarge
a screenshot. Choose **Close** or press **Esc** to return to the card.

## Standalone terminals

`/terminal` opens interactive shells, Foremen and lane sessions in a page powered by `xterm.js`
(`@xterm/xterm` 6.0.0). When terminals are enabled (the default `local` mode), **Terminal** appears as the first tab in
the Board's top strip, before **Live Floor**, and opens by default on a bare Board address (without `?tab=`, `?view=`,
`?notesOf=`, `?notes=`, `?declined=`, `?rule=`, `?group=`, `?list=`, or a `#` anchor). Switching to **Live Floor**,
**Queue**, **3D View** or another tab keeps the Terminal frame mounted so active
shells stay connected. Inside the Board, duplicate **Board ↗** and **Pulse ↗** links stay hidden, **Pulse** opens the
Pulse dock inside the Terminal tab (closed at start), and **Pop out** opens the standalone page in a new tab with
the active session (`?session=`). After a reload with no `session=` or `open=` query, the Terminal opens the last session you opened in that browser when it still exists. You can also open it from **Menu → Terminal** at
1,380 pixels wide or less, or directly at `/terminal`, `/terminal/` or `/terminal.html`. Deep links also open the
**New terminal** modal with a target selected:

- **Open Foreman** switches to the in-Board **Terminal** tab with `open=foreman&repo=<project>` preselected (Shift-click
  or middle-click opens `/terminal?open=foreman&repo=<project>` in a new tab).
- **Start the Foreman on this card** and **Open the Foreman** in Needs you add `card=<card id>` to that address. The
  page opens the session of the project's Foreman when it runs on the Board. When that Foreman runs in another terminal, the
  page says so and starts nothing. With no Foreman, it opens **New terminal**, and the Foreman that you start there looks at that card first.
- **Open in Terminal** on a Fast lane or Research lane card switches to the in-Board **Terminal** tab with
  `open=lane-fast&repo=<repo>` or `open=lane-research&repo=<repo>` preselected (Shift-click or middle-click opens a new
  tab).
- `/terminal?open=shell-host&repo=<repo>` preselects **Shell** and **Build host (SSH)** when that project has a remote
  build host configured.
- `/terminal?pulse=1` opens the standalone terminal page with the Pulse dock open and without starting a shell.
- `/terminal?session=<id>&view=chat` or `view=terminal` opens that session in **Chat** or **Terminal** mode without
  changing the saved default.

**Terminal** stays hidden when terminal mode is `off` or when `/api/terms` fails before you open it, and **Live Floor**
then opens by default ([Standalone terminals](configuration.md#standalone-terminals)). A failed status refresh after
you open **Terminal** clears the running count and keeps the tab visible without moving you off it.

### Terminal policy

Admins can change terminal mode from `/terminal`. Select **Terminal policy** when terminals are disabled, or **Policy**
in the top bar when terminals are enabled.

- **Off** disables browser terminals, revokes active unlock grants and hides the **Terminal** link on the Board.
- **Local** allows signed-in Board admins on this machine and remotely, and allows **No login on this device** on
  loopback when no non-admin session is active. When you are not signed in and more than one admin account has a
  password, pick an owner admin before saving.
- **Remote** (`admin-mfa`) allows remote HTTPS access on an exact origin URL. It requires a signed-in named admin
  session and a fresh authenticator code before saving.

Saving updates the policy with `POST /api/terms/policy` and refreshes `/terminal` right away, without a reload. Server
errors appear in the modal. Authenticator codes are never saved to browser storage. Non-admins see a read-only notice
and cannot edit the policy. You can also set the policy from the command line with `dashboard_server.py terminals`.

### Access and locking

In `local` mode (the default), `/terminal` reuses your normal Board session with no separate terminal password prompt
and no 15-minute or 8-hour timeout. On this machine, signed-in Board admins (or **No login on this device** when no
non-admin session is active) open terminals directly. Remotely, signed-in Board admins open terminals with their normal Board session, and
Board restarts leave `conveyor-term` sessions reachable without a separate terminal unlock. Non-admin members receive
`403` with `admin access is required to use terminals` on `/api/terms` and `/api/terms/<id>/history`, and `/terminal`
shows that notice. The **Unlock** and **Lock** button in the top bar stays hidden in `local` mode and appears only in
`admin-mfa` mode.

HTTPS origin and `Host` checks for the Board and `/terminal` accept an IP literal, `localhost`, `*.local`, `*.ts.net`,
`*.lan`, `*.home.arpa`, or `*.internal` on the Board server's port, or the active enrolled HTTPS origin (including
another port, such as port 443 behind a proxy). Unknown cross-origin `Origin` headers and other hostnames return `403`.

In `admin-mfa` mode, select **Unlock** to open the **Unlock terminals** modal. Sign in as the enrolled admin and enter
an authenticator code on the enrolled HTTPS origin. Repeated wrong codes trigger only a per-user cooldown capped at 60
seconds and do not lock out Board sign-in. If your Board session ended on a trusted device, open `/login?next=/terminal`
to start a new session without revoking that device, even if you leave **Trust this device** unchecked. The unlock
grant (`pp_term`) stays active for that Board session and survives a Board restart on a trusted device. **Log out**
clears your session, trusted device and `pp_term` cookies. Select **Lock** to revoke the grant and close this window's
tabs right away. Other windows using the same `pp_term` cookie disconnect on their next recheck (up to 5 seconds later).

Each WebSocket connection uses a 15-second single-use ticket.

### Sessions and controls

The left rail lists active sessions managed by `conveyor-term`. Select **Hide rail** to collapse it, or **+ New
terminal** to open the **New terminal** dialog. Select a project's heading to collapse or expand the sessions under
it. The arrow points down when open and right when collapsed. A collapsed heading keeps its place, shows the number of
sessions after the project name (for example, `api (2)`), and shows an amber dot with the count of sessions waiting
for you and a lavender dot with the count of sessions that finished a turn and are unread. An open heading shows
neither. Each dot clears when its session no longer waits or you open the session. Collapse state is saved per project
in this browser, or kept until the page closes when browser storage is unavailable. Collapsing a project hides its
rows only: it keeps open sessions running and accepting input, keeps tabs and alerts unchanged, does not auto-expand
when a session opens or starts, and still lets you move the collapsed project with its handle. The phone session list
uses the same arrow, counts, indicators, and saved state. Use **Session** to pick **Foreman**, **Fast lane**, **Research lane**
or **Shell** (default: **Foreman**). For **Foreman**, **Fast lane** and **Research lane**, **CLI** lists only agent
CLIs (**Claude Code**, **Codex**, **OpenCode** and **Antigravity**). For **Shell**, the second field becomes
**Where** with **This machine** and **Build host (SSH)** (non-multiplexed SSH: `ControlMaster=no`, `ControlPath=none`),
each shown only when the project allows it. **Research lane** enables all four agent CLIs and selects
`lanes.research.cli` first when the project configures `lanes.research`. Use **Model** under **CLI** to pick
from the models the selected CLI reported on this host (`clis.json`). If the build machine is another host, the list
comes from the CLIs on the Board's machine, so it is there before the project has a local checkout. The Board reads
the list again when you open the dialog and the list is more than ten minutes old. If the Board cannot read a CLI's
models, the reason shows under **Model**. You can still start with **CLI default**, also in **Research lane**. If a new
list no longer has the model or effort you picked, your choice stays. For a model, a note asks you to select another
one, and the note goes when you do.
OpenCode models keep their `opencode:` prefix, and Antigravity effort variants are grouped under one model name. Use **Effort** under
**Model** to pick an effort that model takes; it starts on **CLI default** (no effort flag) and stays hidden when
**Model** is **CLI default**. **Foreman** and **Fast lane** start on **CLI default** (no model flag). **Research lane**
omits **CLI default** for **Model** when the Board could read the CLI's list, and selects `lanes.research.model` first when it is in the selected CLI's list, or
the first model in that list. When the selected CLI lists no models in **Research lane** and the build machine is this
host, **Model** and **Start terminal** are disabled; pick another CLI or run `conveyor.sh clis` to refresh the host CLI list. **Model** and **Effort** stay hidden and
disabled for **Shell** (**This machine** and **Build host (SSH)**) and unconfigured **Research lane** projects that offer no
setup option. For
agent sessions that support **YOLO**, use **Mode** to pick **Auto** (the default) or **YOLO**. Conveyor
guard hooks stay active in both modes. **Mode** stays hidden and disabled for **Shell** (**This machine** and
**Build host (SSH)**) and non-Claude Foremen. Non-Claude Foremen run with `deny_all`
and accept only **Auto**. One summary box below the fields says what will start. A second box appears only when a
Foreman already runs in another terminal or a check fails (such as no listed models for **Research lane** or a dirty
registered folder). On tablets and at widths of 820 pixels or less, the rail toggle button opens the rail
as an overlay. When a Foreman
already runs in another terminal, the rail row displays **Running in another terminal** with a **Take over** button.
Select **Take over** and pick a CLI to confirm. Conveyor starts `conveyor.sh foreman --cli <cli>` in `conveyor-term`,
transfers the Foreman claim and waiter to the new managed session, and leaves the old external shell untouched as an
ordinary terminal or chat. Orca structured chats are not raw PTYs and can only be replaced by a CLI Foreman in
`conveyor-term`. The external row disappears once the managed session is active.

Each project can have one live **Fast lane** session. While one is live, a new start or a **Resume** in that lane is
refused, and the message names the live session. Open that session, or end it and start again.

When a project has no `lanes.research` setting in either the host file or `.conveyor/project.json`, and its main
checkout is on this machine, **Research lane** shows **Set up Research lane** in place of the unconfigured notice.
**CLI**, **Model** and **Effort** default to **Claude Code** and the default Research lane model and effort
(or the first listed model and effort). The dialog names the folder Conveyor
will use (`<main checkout>-research`, or the folder already registered in the host file) and notes that setup saves
locally without committing to the project checkout. Select **Set up and start** to run
`conveyor.sh lane research create` with the selected CLI, model and effort, show the command's last output line while
it runs, and start the terminal. After setup, including after a reload, the dialog shows the lane as set up with the
chosen CLI and model. If a registered folder is on a branch with tracked changes, the dialog shows the branch name and
number of changed files with **Use a new folder** and **Cancel**. **Cancel** closes the dialog and leaves the folder
and host file unchanged. **Use a new folder** leaves the old folder untouched, registers the lane at a new folder in the
host file, and starts the terminal. If setup fails, the dialog shows the command's own reason with **Try again**, and a
failed first setup saves no choice in the host file. If the build machine is another host, setup copies a project that
has no main checkout on this machine first. Otherwise a project with no main checkout shows no setup option and says so.
A project with an invalid `lanes.research` setting shows its fault and no setup option. Setup uses the same
permission check, origin check, session lock and model validation as starting a terminal.

If the build machine is another host and the project has no checkout on this machine, the first start of a **Foreman**,
a **Fast lane** or a **Research lane** copies it. The dialog shows "Copying the project to this machine…", and you
cannot select **Start** again until the copy ends. The copy comes from the project's Git remote and goes in a folder
beside the Board's checkout, with the name of the project. Later starts use the same folder. If the folder of a **Fast
lane** or a configured **Research lane** is missing on this machine, a start of that lane makes it. Git uses this
machine's saved sign-in and asks no questions, so make sure this machine can clone the project. If the copy fails, the
dialog shows the reason and leaves no checkout. If the folder already holds something else, the dialog shows its path
and the Board does not change it. A project with no remote that this machine can reach shows "This project is only on
the build machine, so a Foreman cannot start here." If Git gave a reason, it follows that text. Claude Code trusts the
new copy without asking ([Add a project](setup.md#adding-a-project-from-the-board)). If the Board cannot save that
trust, the terminal opens, a notice shows the reason, and Claude Code asks.

If the build machine does not answer, a **Foreman** can still start in a checkout on this machine. The checkout must have
the Git address that the build machine gave the Board before, and a notice shows that address. If the Board has no such
address, the dialog shows the connection problem with the folder and Git address of the checkout that has the project's
name. Make sure that the address is the project's and not a fork's, then select **Start in this checkout**. The Board
does not save your answer, so it asks again at the next start until the build machine answers. The Foreman starts in the
checkout that you confirmed or does not start. If the build machine answers in the meantime with a different Git address,
the dialog shows that address, and **Start terminal** then starts in the project's own checkout. If there is no such
checkout, or checkouts of different repositories have that name, no Foreman starts. Connect to the build machine, then
try again.

For a project with only a remote build-host target, **+ New terminal** defaults to **Shell** and **Build host (SSH)**
and hides **This machine**. For a project without a remote build-host target, **Build host (SSH)** stays hidden. Active
build-host shell sessions show the
build host's name in place of `LOCAL` in the status bar and pane header, and in place of `local` in the left rail
header. If a build-host shell session has no host name, those labels show `REMOTE` and `remote`. When a project has both
local and remote sessions, the rail header shows each label separated by a comma. On a phone, each shell row
shows the host name, **remote** or **local**.

- **Find** opens a live search strip above the active terminal (`@xterm/addon-search`), so it never covers the first
  row of output. With focus in the terminal pane, press `Ctrl+Shift+F` (or `Cmd+F` on macOS) to open it. Plain
  `Ctrl+F` passes through to the program inside the terminal. The strip shows the active match count (for example,
  `3 / 12`), **1000+** when the search hits the 1,000-match cap, or **No matches**. Press `Enter`, `F3`, or
  `Cmd+G` (macOS) for the next match. Press `Shift+Enter`, `Shift+F3`, or `Shift+Cmd+G` (macOS) for the previous
  match. Select `Aa` to match case, or `.*` to search by regular expression. The search bar limits queries to 500
  characters. Invalid regular expressions show **Invalid regex** without stopping the terminal. Press `Escape` or
  select **×** to close the strip and clear highlights. Focus returns to the terminal, or to the **Find** button on
  phones and touch screens when the on-screen keyboard is off. In **Chat**, **Find** searches the loaded messages
  with the same bar, arrows, `Aa`, and `.*` buttons. It marks each match, opens a closed fold when the active match
  is inside it, and clears the marks on close. While earlier pages remain, **Search older messages** loads them one
  page at a time until it finds a match or reaches the start of the session.
- **Display** opens a preferences popover stored in this browser under `conveyor-terminal-prefs-1`. Changes apply
  live to open panes and stay after a reload.
  - **Tabs** sets the layout for this browser. A desktop starts with **Two rows**. Pick a project in the top row
    to return to the session you last used there. Its sessions appear above the pane. Select **+** beside the
    sessions to start one in that project. The **+** beside the projects opens **New terminal** without a project
    selection. Drag projects or sessions in the left rail to change their order in the tabs.
    **Groups** opens one project's sessions in the same row as the projects. **Menu** puts the projects under
    one button. Type words to find a session that matches all of them. Select **3 waiting →**, for example, to go
    to the next session that needs you in another project. A count such as **+2** opens the list when tabs do
    not fit. It turns amber if a hidden tab needs you.
    Tablets start in **Phone view** with the arrows and session list. You can choose any of the three other
    layouts on a tablet. The browser saves the desktop and tablet choices separately. Phones always use the switcher.
  - **Default view** picks **Chat** or **Terminal** for sessions that open later in this browser, for every CLI.
    With nothing saved, it is **Terminal**. Sessions with no Chat open in Terminal, and `?view=` in the address still
    wins. Changing this choice does not switch open sessions.
  - **Palette** sets the colors of **Terminal** and **Chat**, including code and diagrams. **Follow Board** tracks
    the Board theme. **Light** and **Dark** keep your choice when the Board theme changes. The bars, session list
    and menus keep the Board theme. In **Terminal**, **Light** uses a cool gray background (`#e6e9ef`) with dark
    text (`#2b3040`). Both palettes use 16 ANSI colors that keep yellow, cyan and green legible.
  - **Font size** steps from 8 px to 22 px with **−**, **+**, and **Reset** (default 15 px on desktop and 12 px on
    phones). It scales both the terminal and **Chat** in proportion. Diagrams and the buttons and bars around the
    conversation keep their sizes, and on a touch screen the **Chat** text box stays at least 16 px. With focus in the
    terminal or **Chat**, press `Cmd+=`, `Cmd+-`, or `Cmd+0` to zoom in, zoom out, or reset.
  - **Contrast** switches between **Standard** and **Enhanced**. In **Chat**, **Enhanced** raises the contrast
    of gray text to at least 7 to 1 in both palettes. In **Terminal**, on a dark background, `minimumContrastRatio` is `1`
    for **Standard** and `4.5` for **Enhanced**. On a light background, it is `4.5` for **Standard** and `7` for
    **Enhanced**. The ratio updates live when **Palette** or the Board theme changes under **Follow Board**.
  - **Cursor** picks **Block**, **Bar**, or **Underline**, with a **Blink** toggle.
  - **Ligatures** loads Fira Code for the terminal to join signs such as `=>` into one shape. If the font fails to
    load, the terminal keeps its font and tells you why. Clear **Ligatures** to use the usual font.
  - **Copy on select** lets you drag with the left mouse button to select text, even when the program uses the mouse.
    Conveyor copies the text once when you release the button. Clicks still go to the program. **Option as Meta**
    maps macOS `Option` to `Meta` inside the terminal.
- From 600 pixels wide, point to an icon in the top bar or use `Tab` to see its name. On a desktop at least
  1,200 pixels wide, **Chat**, **Terminal**, **Browser** and **Pulse** also show their names beside the icons.
  Select **Find**, **Upload**, **History**, **Display** or **Send key** in the bar. **Pop out** opens the session
  in a new tab.
  On a touch tablet, **Phone view** keeps all these icons in the bar. In **Two rows**, **Groups** and **Menu**,
  open **More** for **Upload**, **History**, **Send key**, **Pop out** and the link to the Pulse page.
  When the links on the left give way to the tabs, select the logo to go to the Board or open **More** for
  the Pulse page.
- **More** holds **Alerts**, **Copy session ID**, **Copy attach command**, **Rename session…**, **Continue in…**,
  **Clear context…**, **Reset terminal** and **Policy**.
- To start a fresh conversation in Chat or Terminal, select **Clear context** at the right end of the session
  tab row on desktop. You can also select **More ▾** → **Clear context…** in any layout. In Split, open the
  **⋯** menu on the pane you want to clear. On a phone, Terminal also has **Clear context** in **More Controls**.
  Check the session and command in the dialog before you confirm. Claude Code, Antigravity and OpenCode use
  `/clear`. Codex uses `/new`. The terminal stays open. Select **Cancel** or press **Escape** to send nothing.
  If Conveyor cannot read the CLI input box, the dialog shows the command status and the read error.
  Check the terminal before you try again.
  You cannot clear a shell, a locked or ended session, or a session where the agent is working.
- **History** opens a read-only overlay of plain-text scrollback (2,000 or 10,000 lines) with a search field. The live
  terminal stays attached. Wrapped lines appear as one line, and invalid UTF-8 bytes appear as replacement characters.
  If the history response exceeds 4 MiB, the server drops the oldest lines. If the last line alone does not fit, the
  server trims its start. The overlay does not show a notice for dropped text. When the active program uses the
  alternate screen (`#{alternate_on}`) and tmux still has lines, a notice tells you to use that program's own history
  controls. When the alternate screen is active, tmux has no lines, and the session supports Chat, the title says
  **History · Conversation**, a notice says `This CLI keeps no terminal lines, so History shows the conversation.`, and
  the overlay shows the conversation as plain text with the newest text at the bottom. Select **Load earlier** to add
  older messages until none remain; the button turns off when no earlier page is left. After `/clear` or `/new`,
  **History** keeps earlier messages from before the reset while that tab stays open. When the alternate screen is
  active, tmux has no lines, and the session has no Chat, **History** shows `This program keeps its own history` and
  hides the search field and the load button.
- **Send key** sends `Ctrl+W`, `Ctrl+T`, `Ctrl+N`, `Ctrl+C`, `Ctrl+D`, `Ctrl+L`, `Ctrl+V`,
  `Ctrl+Z` or `Esc`. Use `Ctrl+V` there to send a literal `^V`.
- Right-click inside a terminal pane to open only the page's context menu. The page keeps the right-button press and
  release away from tmux and the running program on both local and build-host sessions, even when mouse reporting is
  on. Left-click, middle-click, wheel scrolling, and text selection work as before. Hold `Shift` and right-click to
  open the browser's own menu (the session still gets no right-button events). Use the arrow keys, `Home`, `End`,
  `Enter`, and `Escape` to move through and close the menu. It offers **Copy link / path** (only when you right-click
  a link), **Copy selection**, **Paste**, **Select All**, **Copy context** (up to the last 800 rows with soft-wrapped
  lines joined), **Clear local scrollback**, **Reset terminal**, **Copy session ID**, and **Copy attach command**.
  **Reset terminal** clears stuck mouse, alternate-screen, bracketed-paste, synchronized-output, `modifyOtherKeys`,
  and Kitty keyboard modes inside the browser without closing the tmux session.
- Select **Upload** to send files to the active terminal on this machine or a build host. You can also drag files
  onto a connected pane. Check the session name and host before you drop them. In **Split**, the pane under the
  pointer becomes active and receives the files. Drops outside the workspace do nothing.
  Select up to 20 files at a time. A folder or more than 20 files stops the whole batch.
  Each file must contain data and be 25 MiB or smaller. Conveyor lists files it skips and pastes the saved paths into the prompt.
  It adds quotes where needed and a space at the end. **Cancel** stops the upload and leaves saved files in place.
  If you select **Disconnect**, the session exits or the connection drops during an upload, Conveyor shows
  the reason and the saved paths. It waits for the current file to finish, reports the result and lists any
  files it did not send. If the connection drops, wait for the terminal to reconnect before you insert the paths.
  If the page goes into the background or you open **Find** or a
  dialog, Conveyor also stops after the current file. Return to the same session and close **Find** or the dialog.
  Select **Insert path** to paste the saved paths or **Dismiss** to forget them. Locking the terminal, closing
  the session or leaving the page also clears the paths.
  On each upload, Conveyor removes files older than 24 hours from inactive sessions only.
  Shells and CLI sessions accept uploads. Of the managed Foremen, only Claude can read upload paths.
- Press `Ctrl+V` (or `Cmd+V` on macOS) or `Ctrl+Shift+V` to paste text or files into the active terminal.
  Pasting text with line breaks sends it straight to the terminal, with bracketed paste when the active program enables
  it. On macOS, `Ctrl+V` reads from the clipboard (and asks for permission if needed), while `Cmd+V` uses the browser's
  native paste. `Ctrl+Shift+V` also reads from the clipboard. If the browser blocks clipboard access or returns
  no text or image, the **Paste text** dialog opens. It shows the reason and a **Paste here** field.
- In a local session, paste one PNG, JPEG, GIF or WebP image up to 25 MiB. Conveyor saves it with mode `0600`
  under `conveyor-term-images/<session id>/` in the server's temporary folder. It pastes the path and a space
  into the prompt. Each image upload removes images older than 24 hours.
  If you paste a document, several files together or an image into a build host session, Conveyor sends the
  files to the active session with the same limits as **Upload**. Check the session and host before you paste.
  If a file paste cannot start, read the notice and paste again after you close **Find**, finish the current
  upload or insert or dismiss the saved paths. If your browser leaves files out, select **Upload** to choose them.
- To send a file to a build-host shell, use `POST /api/terms/<id>/upload` with the full `host-` session ID.
  Send up to 25 MiB as `application/octet-stream` and put the file name in `X-File-Name`. The reply gives the
  private path on the build host under `/tmp/conveyor-term-uploads/`. If the request times out, check that
  folder before you send the file again.
- Programs inside the terminal can display inline images with SIXEL or iTerm2's inline image protocol (IIP: PNG, JPEG
  and GIF). Kitty graphics protocol is not supported. Each pane loads `@xterm/addon-image` with bounded memory and size
  limits (`storageLimit` 64 MiB, `pixelLimit` 4096 × 4096, `sixelSizeLimit` and `iipSizeLimit` 16 MiB, and
  `enableSizeReports` off). `/terminal` has no `<meta>` Content-Security-Policy tag. The rest of the Board keeps
  `script-src 'self'` and `img-src 'self'` with no `'wasm-unsafe-eval'` or `blob:`. If the addon fails to load, the
  terminal still opens without inline image rendering.
- In a full-screen program that turns on mouse reporting (such as tmux with mouse on, vim or less), the mouse wheel
  sends wheel events to the program instead of arrow keys. When mouse reporting is off, the wheel sends Up or Down
  arrow keys.
- Hover over a link to see its destination and line number in a tooltip. Click a file path such as `reports/a.md` or
  `src/a.ts:42` to open the file in a page panel inside the pane, under the Board menu bar. A relative path starts in
  the current folder of the session's tmux pane. `~/` starts in your home folder on the session's machine. The path
  must have a slash and a file extension, with no spaces. A path can end with `:12`, `:12-20`, `#L12`, `#L12-L20`,
  `#L12-20` or `(12,5)`. Each form passes `line=12` and `#L12` to the session file route. A `file://` link with
  `#L12`, `#L12-L20` or `#L12-20` does the same. With `line`, the Board shows numbered lines of UTF-8 source
  and scrolls to the highlighted line. It escapes HTML, HTM and SVG tags so you can read them. Without `line`,
  the Board shows plain text as is and renders HTML, HTM and SVG mockups in a sandbox. Files in the sandbox
  cannot read the Board's login cookies.
- The page panel has **Close** on the left, the file name or site in the middle, and **New tab ↗** on the right. Select
  **Close** or press `Escape` to go back to the same session, scroll position and typed text while the session stays
  connected. A second link tapped inside that page opens in the panel; a link the page itself opens in a new tab does
  so. Pages of the Board that allow framing (such as `/pulse`) open in the panel too.
- A plain click on an `https:` link opens it in the panel when the site allows framing, inside a frame that blocks it
  from replacing the Board page. As a link comes into view in Chat or in the terminal, the Board
  server checks that site once with no cookies or login, a 4 s limit, and public addresses only (also after redirects).
  Your browser keeps the answer for that site for 7 days. On a local session, an `http:` or `localhost` link opens in
  the Virtual Browser. On a remote `host-` session, or for an `https:` site that refuses framing or has no answer yet,
  the link opens in a new tab with `noopener noreferrer` on the first tap, with no panel and no message.
  `Ctrl`-click, `Cmd`-click, middle-click and long press keep the browser's normal link actions. Both OSC 8 and
  plain-text `file://` links open the file from that session's machine in the panel through the Board when the host is
  empty, `localhost`, or the session's host name. Click any letter of a link, even in older messages
  you scroll back to. If the pointer stays
  on the link until you release the button, the link opens. You can move between rows of a wrapped link even
  while the program redraws it. Drag off the link to select text in tmux. To select
  text in the browser, hold `Shift` on Linux or Windows, or `Option` on macOS. The terminal ignores links with
  `javascript:`, `data:` or other schemes.

### Virtual Browser, Snapshot and Annotate

Each terminal session can open a live **Virtual Browser** dock next to Terminal or Chat (or full-pane in **Split**
mode and narrow windows). Opening the dock in an existing local session with no browser reservation yet reserves one
for that session and starts the browser service if it is not running. On a remote `host-` build-host session, Chromium
runs on that build host over an isolated `ssh -T` relay that never shares the terminal poll connection and never falls
back to a local browser. If the relay drops or the Board restarts, the relay reconnects without closing remote Chromium.

After a browser service update, the next use of **Browser** restarts the service on the machine that runs it.
Open views reconnect to the same pages. If the service cannot start, the dock shows the reason.

- Select **Browser** to open the dock. The **Browser** button stays visible in the terminal toolbar at every width,
  both in the Board and in its own tab. Below 600 px it sits in the compact view toggle. At 600 px and wider it sits
  on the right side of the toolbar. On narrow touch screens (600–639 px), Upload, History, Pop out, and Send key move
  into **More** so the row fits on one line. When terminals are locked or no session is active, the **Browser** button
  stays visible and disabled with the reason in its label and tooltip. On a wide screen, drag the divider to resize
  it. Select **Full size**
  to fill the pane or **Restore size** to return to the dock. **Back to the terminal** and **Hide the browser**
  both hide the dock. Hiding the dock or switching terminal tabs pauses the live view.
  On a busy page, the dock shows each picture as soon as it is ready unless a newer picture is already on screen.
  The status bar shows connection problems and agent actions. It disappears when the browser is ready.
  A page error clears when the same tab opens a page successfully. The address changes at once.
  **Back** and **Forward** keep their previous state until the browser reads the page history.
- **Navigation and tabs:** Use **Back**, **Forward**, **Reload**, and the URL field to browse any `http:` or `https:`
  address, including `localhost` and private network addresses. An address you enter while the dock is disconnected
  opens after it connects. If the connection is refused or closes with a code other than 1012, the status line shows
  `Could not connect to the browser.` with the reason when given, and the next address submit or **Reload** tries
  again. Loopback addresses show a **LOCAL** pill on local
  sessions and an **SSH · LOCAL** pill on remote build-host sessions. The tab strip follows `window.open()` popup
  windows (such as OAuth sign-in) and returns to the opener tab when the popup closes. Use **New tab** or **Close tab**.
  A lock marks an HTTPS address. On a small phone, **Reload** sits inside the address field and **Forward**
  appears only when you can go forward.
- **Links and polite auto-open:** On a local session, `http:` and `localhost` links clicked in Terminal or Chat open in
  the Virtual Browser. Board pages and session files continue to open in the page panel. On a wide single-pane desktop
  window, the dock opens once automatically when the agent navigates for the first time and you have been idle, without
  stealing focus. When auto-open is off or the window is narrow or split, the **Browser** button shows a dot badge
  instead.
- **Remote errors:** If the remote Conveyor engine lacks `browserd.py` relay support, Python 3.9+ is missing, or
  Chromium is not installed on the build host, the dock shows one inline banner explaining what is missing instead of
  starting a local browser. The remote terminal continues to open normally when browser reservation fails.
- **Input and native controls:** Click, scroll, type, copy, or paste directly inside the live view at any time with no
  takeover lock. A click does not wait for earlier pointer moves. It waits for a scroll only when the scroll
  can move a native input to the clicked place, so that the correct picker opens. If that check fails, the
  dock shows the error and the click waits for the scroll. A click or key during a scroll keeps the full scroll
  distance.
  On macOS, `Cmd` maps to `Ctrl` for shortcuts inside the page. `Escape` goes to the page; press `F6` or
  `Ctrl+Shift+Esc` to move focus out of the browser dock. JavaScript `alert`, `confirm`, and `prompt` dialogs show
  an inline bar with **Cancel** and **OK**. Main-frame HTTP 401 sign-in challenges show an inline bar with **Cancel**
  and **Sign in**. Click a drop-down field once to see its choices, before or after you scroll down or across the
  page. The menu opens at the clicked spot and updates that field. Disabled fields do not open a menu. Scroll the
  list and click a choice, or use the arrow keys and press Enter. Press Escape or click outside the list to cancel.
  Date, time and color fields open a picker at the field. When a page control such as a scroll button paints over a
  field, including by flex or grid `order`, the click goes to that control instead of opening the picker or menu.
- **Browser menu** (⋯) shows **Profile**, **Picture format**, **Open automatically**, the viewport switch, **Clear browsing data**,
  **Close browser** (frees browser memory while keeping the profile), and **Install browser** when Chromium is absent.
- On a desktop, **Snapshot**, **Annotate** and **Downloads** sit beside the address. **Downloads** shows the
  file count. Select **Snapshot** to capture the current page as a PNG and upload it with
  `POST /api/terms/<id>/upload`. Select **Annotate** to freeze the frame and draw with **Box**, **Arrow**, **Pen**, or
  **Numbered pin**. You can add a note to each pin. The tools replace the address row. Select **Undo** to
  remove the last mark or **Cancel** to leave the drawing. On a narrow screen, open **More annotation tools**
  to pick a color, **Clear** the drawing or **Insert in Terminal** to paste the saved file path.
  **Chat** adds the screenshot, page URL and pin notes to the Chat draft without sending it. After you cancel,
  add the screenshot to Chat or insert the path, you can tap links and swipe to scroll the page again.
- **Mobile and tablet controls:** On phones and narrow windows, the mobile header switcher shows **Term | Chat | Browser**
  (**Term | Browser** on plain shells) without closing the terminal connection. Touch tap, swipe scroll with momentum,
  and local two-finger pinch zoom work on the canvas. On a phone, the Browser starts in **Phone layout**
  to fit the page to the screen. If the Browser shrinks a wide page, you can still click or tap links
  where you see them. Select the phone icon in the address field for **Desktop layout**.
  Select the screen icon to switch back. Phones and slow connections
  request smaller JPEG frames. The bottom bar has **Keyboard** (opens the soft keyboard without resizing the page),
  **Paste**, **Snapshot**, **Annotate** and **Downloads**. When an agent opens a page while the
  browser is hidden on a phone, narrow window, or split pane, a chip shows **Agent opened** with **Open Browser**.
- **Downloads and file uploads:** Completed downloads appear in the **Downloads** drawer with **Save to device**
  (streams binary files as attachments through `GET /api/terms/<id>/browser/download/<dlId>` on local and remote SSH
  sessions) and **Copy host path**. When a page opens an `<input type="file">` chooser, an inline bar shows
  **Upload file to page** to pick local files, upload them with `POST /api/terms/<id>/upload`, and pass them to the
  page.

- Standard editing chords work inside the terminal: `Shift+Enter` (legacy, `modifyOtherKeys`, or Kitty encoding),
  `Ctrl+Enter` (`CSI 13;5u`), `Ctrl+Shift+C` (copy selection), and `Shift+Insert` (paste). On macOS, `Cmd+Backspace`
  deletes to the start of the line, `Cmd+Delete` deletes to the end, `Cmd+Left` and `Cmd+Right` jump to the line
  edges (using `CSI H` and `CSI F` when Kitty flags are active), and `Cmd+Up` and `Cmd+Down` scroll to the top or
  bottom of scrollback.
- When touch is the main way you point, the browser draws terminal text without WebGL. If a mouse is the main
  pointer, the terminal uses WebGL when available, even on a laptop with a touch screen. On desktop, a hidden tab
  releases its WebGL renderer after 30 seconds, and when more than four desktop tabs hold WebGL contexts the least
  recently used hidden contexts are released first. Revealing the tab reattaches WebGL without closing its connection
  or clearing scrollback. If a WebGL context is lost, Conveyor retries once after 100 ms and falls back to the DOM
  renderer if the retry fails or the replacement context is lost.
- When you turn your phone, the terminal stays above the keyboard. It fits the screen 150 ms after the
  last size change.
- If the terminal is visible and unlocked when you turn your phone, the Board checks the next 15 seconds.
  If two frames are at least a second apart, the Board records the longest gap, time spent on long tasks
  (if available), counts of fits and resize messages, bytes received, renderer, old and new window sizes,
  browser name and version, and whether the terminal is inside the Board. It saves no terminal text or session
  name. The Board keeps the last 200 records with their times in `term-perf.jsonl` beside `dashboard-auth.json`
  in the Board state folder. Only the file owner can read or write it.
- On touch screens, drag up or down with one finger on the terminal to scroll it. In tmux or another program with mouse
  reporting on, the drag sends mouse wheel events; otherwise it scrolls the terminal buffer. Press and hold on a word
  to select it (wrapped rows count as one word) and show two drag handles and a **Copy** button above or below the
  selection. Drag either handle, or keep dragging in the same hold touch, to change the selection; the **Copy** button
  hides while you drag and returns when you lift your finger. Tap **Copy** beside the selection to copy it and clear
  the selection (if the clipboard refuses, a notice says so and the selection stays). Tap elsewhere on the terminal to
  clear the selection without sending input. Changing sessions, resizing, opening a modal, **Find**, **History**, or
  ending the session also clears it. The **Copy** button in **More** on the touch bar copies the same selection.
- Programs inside the terminal can copy text to the clipboard with OSC 52 (write-only, up to 64 KiB). The terminal page
  ignores OSC 52 read queries (`?`), so it never reads your browser clipboard or replies to the pane. tmux uses
  `set-clipboard on` to allow plain program OSC 52 writes, so tmux answers `?` locally from its own top paste buffer.
- Programs inside the terminal can report progress with OSC 9;4. `/terminal` draws a thin bar along the bottom edge of
  that session's tab and rail row. Normal progress uses the theme's accent color. Error progress uses the error color
  (red), paused uses the warning color (amber), and indeterminate progress uses a moving info bar (static with reduced
  motion). The bar clears when the program sends state `0`, the connection drops or the session exits.
- The rail, tabs and split pane headers show agent activity, even for sessions you have yet to open.
  A dim green dot means **Idle**, a blue ring means **Working**, a lavender dot means **Finished turn**, and an amber dot means **Waiting for input**.
  While Antigravity waits for a background command, a subagent or a timer, the session shows **Working** with the note **Running background task**.
  One minute after the turn ends, **Finished turn** becomes **Idle**. This is the same for each CLI, and for sessions on a build host.
  If work continues after the turn, a dim ring and a count such as **3 in background** appear in the session list, on the project tab and on the status line.
  You still get the alert and the unread mark when the turn ends. You can send a message or use **Clear context**.
  The dialog tells you how many tasks still run.
  Work started before `/clear` belongs to the earlier conversation and is not counted in the new one.
  When an agent finishes a turn after working, a small lavender unread dot appears on its tab and rail row.
  The dot stays when the session becomes **Idle** or starts a new turn, and when another pane of a split session works or waits. It clears only while that session is open in a focused, visible window, never while hidden in an inactive tab.
  In a split session, a report of a finished turn with OSC 7501 does not name its pane, so Conveyor shows each such report as a new finished turn. If a report comes late or comes again, a turn that you already read can show **Finished turn** and the dot again.
  The rail shows the CLI, its state, and a one-line action preview below the session name. It highlights waiting sessions in amber.
  Hover over the marker for details.
  In a split tmux session with more than one live pane, tabs and rail rows show a **2 panes** (or **N panes**) badge.
  If a background pane waits for input while the active pane is idle, the badge turns amber and the session reports **Waiting for input** with the pane position.
  When a program sets a terminal title that differs from the session label, the rail, pane header, and tooltip show it as a secondary live title without replacing your label.
  Use **Rename session…** in **More** or the split pane **⋯** button to save a custom session label (1–64 characters).
  A Codex approval prompt shows **Waiting for input** after three quiet seconds.
  When Claude Code prints new output after approval, the session shows **Working**.
  On the Board, an amber **Terminal** badge shows how many agents need input. **Menu** shows the same count.
  The browser tab title shows **(1 waiting)** for one agent, or **(2 · 1 waiting)** if two Overview items also need attention.
  When no agent needs input, the blue badge shows the session count.
  While terminals are unlocked, Conveyor checks activity every five seconds in a visible tab.
  When you return to the tab, Conveyor checks again. If alerts are on, you can then get an alert for a session
  that started to wait while the tab was hidden, or that finished a turn in the last minute.
  An online build host with no open sessions shows no warning. If it refuses the connection, Conveyor shows a warning.
  If the build host takes too long to reply, Conveyor shows a warning and keeps the last activity for remote sessions.
  If you open `/terminal` in its own tab, the tab title shows how many sessions need input.
  A badge at the top left shows the Board's **Needs you** count when it is more than 0. Select it to open the list on
  the Board. If you open the page with **Pop out** while the Board shows one project, the badge counts that project only.
  If that project is no longer on the host, the badge counts every project, as the Board does.
  If Conveyor cannot read the full list, a notice above the terminal gives the reason. Select **×** to close it.
  Open **More** and click **Alerts** (inside the Board's **Terminal** tab or in `/terminal`) to get an alert when a background session needs input or finishes a turn.
  When you turn it on, the browser asks for permission. On a device that supports push (such as an iPhone home-screen app on iOS 18.4 or later), Conveyor also subscribes that device so alerts arrive when the screen is locked.
  If a step fails (permission, push key, browser subscribe, or saving on the Board), the notice names the step that failed.
  Inside the Board, the Board sends the alert, so each wait and each finished turn gives one alert. When a device has a push subscription, the page skips its own browser notification for the same event, and Conveyor skips pushing a session that is open and visible on that device.
  When only the program in the terminal reports the end of a turn (OSC 7501), Conveyor cannot push it. The page that is connected to the session shows that alert itself, also on a device with a push subscription. If the session is split or its CLI also reports to Conveyor, the page first checks that Conveyor does not have the same turn. This alert then usually comes 10 to 15 seconds after the turn ends, or about a minute later if the browser slows a hidden tab.
  If the browser has no notifications or blocks them, **Alerts** still turns on and shows a short notice because alerts inside the Board still work.
  In a separate `/terminal` tab, the alert shows `<session> needs input` and the reason (`permission`, `question`, or `auth`) when reported, without command text. On the Board, the alert also shows the reason when the session reports one.
  For a finished turn, the alert shows `<session> finished its turn`. It comes one time, in the minute after the turn ends. In a split session, the finished turn of each pane gives its own alert. An OSC 7501 report does not name its pane. If a program reports a turn with OSC 7501 and a different CLI in the session finishes at almost the same second, you can get one alert for the two. You get no alert when the session then becomes **Idle**, or for a turn that Conveyor first sees after that minute. A browser that was suspended when the turn ended also gives no late alert.
  If the connection drops and returns while the session still waits, you get no second alert for that wait.
  Click the alert to open that session. The Board and terminal tabs share this setting, and each updates when the other changes.
  If browser notifications were off, **Alerts** turns on only terminal alerts. Click **Alerts** again to turn them off and remove the push subscription when no other alert choice is on.
- While connected, a program can report its own status with OSC 7501. The rail and split pane header show
  the percentage when the program reports progress. The status bar still shows **Connected**.
  A disconnect, connection error or session exit replaces the activity dot with the connection status.
- When you resume OpenCode with `opencode --continue`, the first prompt sets the pane status to `working`,
  even if you used another CLI in that pane. A nested `opencode run` leaves the pane status alone,
  including when it uses the shared OpenCode service.
- **Chat ⇄ Terminal** switches any live Claude, Codex, OpenCode, Antigravity, or non-Claude Foreman session in place
  between a formatted transcript and the raw terminal without restarting the CLI or closing the tmux connection.
  Plain shells hide the toggle. On desktop, use the **[Chat | Terminal]** toggle in the toolbar (or in each pane header
  during **Split**, so one pane can show Chat while the other shows Terminal). On phones (390 px), use the compact
  **[Chat | Term]** pill in the header. Press `Cmd+Shift+J` on macOS or `Ctrl+Shift+J` on Linux and Windows to flip the
  active pane. A switch changes only that session until the page loads again. To pick the view sessions open in, set
  **Default view** in **Display**.
- While Chat covers a desktop pane, Conveyor pauses WebGL rendering and keeps output parsing active so the live session
  stays connected. On phones, Chat attaches passively (`?passive=1`, using `tmux attach-session -f ignore-size`) so
  opening Chat on a phone never shrinks a desktop tmux window.
- Chat renders Markdown headings, emphasis, lists, checklists, blockquotes, aligned and horizontally scrollable GFM
  tables, language-tagged fenced code blocks with **Copy code** and colors for known languages, colored diffs,
  clickable `http(s):` and `path:line` links, math formulas (`$$...$$`, `\[...\]`, `math` fences and `\(...\)`), and
  `mermaid` and `termaid` diagrams for both your messages and the agent's. Each drawing, code-coloring and math library
  loads once from the Board's own server when the first message near the view needs it. Code blocks with an unknown
  language, no language, or too many lines or bytes stay plain, and **Copy code** copies the exact source. Diagrams
  draw inside a frame with no network and `sandbox="allow-scripts"` only, in the page's light or dark theme, up to
  480 px high; select **Source** to switch between the drawing and the text, or tap the drawing to open it large.
  A diagram that fails to draw shows its source text and `Could not draw this diagram`. Single `$` signs (such as
  prices or shell variables) stay as text, math never runs inside code, formulas with errors show their source text,
  and wide formulas scroll sideways inside their own box. While the agent still writes a message, unclosed fences and
  formulas stay as text. When the agent updates a checklist, **Steps** shows the latest list above the closed line.
  It shows up to 20 steps, how many are done (✓) and which step the agent is working on (◐).
  Checklist updates do not add to the tool count. Other tool calls and thoughts with
  text between two messages fold into one closed line (for example `Ran 4 commands, thought once`) with the failure
  count, start time, and elapsed time at the right. Select it to open slim step lines with descriptions, diffs, failures,
  outputs, time (with no date inside an open run), and any pictures returned by a tool call (marked with a small picture
  icon on the step line). Each user message and each answer shows its date and time below it in muted text on its side.
  Hover over any time to see the full date and time with seconds. Times use the device's time zone and 12 or 24 hour
  format, and dates from another year include the year. Hook lines, question folds, and other machine lines show their
  time at the right end. Events without a timestamp show no time. Waiting messages show the time you sent them until
  the transcript replaces them. Every CLI uses the same
  step kinds (`run`, `read`, `edit`, `search`, `agent`, `other`) and labels (`Read <file>`, `Wrote <file>`,
  `Edited <file>`, `Searched <text>`, `Started agent <name>`, `Updated the steps`, or a command's description or first
  line). A Codex `exec` call counts as a command: a single plain-text `tools.exec_command` uses that command as its
  label, other scripts show `Script` with the tool names they call and open to the code, and `wait` sends its output
  to that script instead of adding a line. A running call shows below the run with a spinner and elapsed time until its
  result arrives or the turn ends. A command marked **Running in background** keeps its spinner and timer after
  the turn ends. It folds into the run when the result arrives or the session ends. When you scroll back to load a
  step that has already ended, it shows its end status right away.
  Above the Chat input, **running in background** counts commands and agents and shows how long the oldest has run.
  The count stays in view as you scroll. Select it to see each title and time. The **Agent** chip marks an agent.
  Select a title to go to its step, or press Esc to close the list.
  While a run goes on, its line
  shows the start time and the time so far. When the run ends, the timer shows how long it took.
  A step with no output (or only `OK` in Antigravity)
  shows no output box. Empty thoughts, start-up records (session IDs, instructions, and permissions), and empty system
  records show no row. A finished background command updates the step that started it with its output, time, and exit
  code and adds no line of its own; exit code 143 or 137 after a stop shows as `stopped`. When the starting step is not
  loaded, a success shows nothing and a failure or stop shows one quiet line (for example
  `Background command failed (exit code 1)`) that opens to the output. Hook feedback shows as one quiet closed line in
  the look of a run of steps: a wake from Conveyor shows as `Conveyor: <what happened>` (with the project name only when
  it differs from the session's project), another Stop hook shows as `Stop hook asked for a change: <first sentence>`,
  and other hooks show as `<name> hook: <first sentence>`. It opens to the full text with times in your time zone and
  without the command error frame. Agent messages keep their quiet line or closed fold instead of a user bubble, without
  raw tags. After a CLI shortens the conversation, one closed `Conversation shortened` line opens to the summary. Your bubbles show only what you typed: CLI wrappers around
  requests, instructions, and context do not show. Uploaded files named in Antigravity request metadata show as picture
  or file parts when the reader can open them. In Claude Code, slash commands show as `/name args`, shell commands show
  as `! command`, their output folds into a closed `Command output` line (empty output shows no line), and
  local-command caveats do not show. Single pictures
  show whole up to 480 × 360 px; two or more stand in a two-column grid up to 240 px
  high. Pictures stored in the transcript load through `/api/terms/<id>/chat/media` so they keep showing after a
  temporary file is gone, and messages that also name the file show it once. Video and sound files (MP4, WebM, MOV,
  MP3, M4A, WAV, OGG) show a player with browser controls, no autoplay, and byte-range support; PDF and other files
  show a card with kind icon, name, size, and **Open**. One 25 MiB limit applies to pasting, attaching, uploading,
  showing files, and decoded transcript images; files over the limit show `Too large to show here` with their size.
  Select any picture to open the zoom lightbox: tap again for real size with panning, pinch to zoom on a phone, use
  arrows when a message has more than one picture, and close with **Close**, a backdrop click, or `Escape`.
- The Chat composer is a native multiline text field that grows with your text up to 8 lines (and at most 40% of the
  visible height above the keyboard), scrolls inside after that, and returns to its first height after you send or clear
  the text. On desktop, press `Enter` outside IME composition to send, or `Shift+Enter` to add a line break. On touch
  screens, `Enter` starts a new line and **Send** sends. `Ctrl+Enter` and `Cmd+Enter` always send. On phones, Chat
  uses the system keyboard directly and hides the terminal touch bar until you select **Term**.
- In Chat mode, the bottom status line replaces the terminal size and `xterm.js` readout. The left side shows the status
  dot and state word (`Done`, `Idle`, `Working`, `Waiting`, `Disconnected`, `Exited`, or `Ready`), the current note or
  relative age (with a live elapsed timer while the agent works), and a queued message count when follow-ups wait.
  `Done` becomes `Idle` one minute after the turn ends and keeps the time since then. The right side shows the model
  and effort, the permission mode chip, a context meter when usage data is present (amber from 65% and red from 80%),
  the transcript sync state (`Live` or `Paused`), and **End**. The model and effort are those the session last recorded,
  so a change with `/model` or `/effort` shows from the next answer on. An Antigravity effort comes from the end of the
  model name, and an OpenCode effort is the variant of the model, when it has one. A Codex or OpenCode Foreman shows
  those of its own conversation. The line shows the model and effort picked at the launch before the first answer,
  for an Antigravity Foreman, and when the messages that Chat loads on opening name no model. A model with no effort
  shows alone, and with neither value this part is hidden. For Claude sessions, the context window comes from the
  newest `cache/model-catalog/*-cc.json` file under `CLAUDE_CONFIG_DIR` or `~/.claude` on the session's machine (a model
  ending in `[1m]` keeps 1,000,000). For Codex sessions, it comes from
  `model_context_window` in the session log. When no window is known (including OpenCode sessions, or when the model
  list cannot be read or has no entry) or when the token count is above the window, the line shows only the token
  count (for example, `246k tokens`) with no bar and no percentage. On screens 960 px wide or less, the permission
  mode chip and token totals hide. On screens 720 px wide or less, the sync chip also hides, and the model and effort
  are short (`claude-opus-5-6 · medium` shows as `Opus 5.6 · med`). A suffix in brackets stays
  (`claude-opus-5-6[1m]` shows as `Opus 5.6 [1m]`). The tooltip and the screen reader label keep the
  full text. When the row is too narrow, the detail of the state gets shorter first, then the model name. The effort
  always shows in full. An upright phone keeps this line when the screen is short. It hides while the phone keyboard is
  open and on a phone on its side. The terminal passive resize note stays hidden in Chat mode.
- Attach files with the paper clip button (**Attach a file**, or **Attach a photo or file** on phones), drag-and-drop
  onto the Chat pane, or clipboard image paste. Chat stages attachments as removable pills (with whole previews
  up to 96 px high for images and videos) and sends them through `/api/terms/<id>/chat/send`. Each picture path is
  pasted by itself with a trailing space before your text so the CLI attaches it as a picture, and other file paths
  stay in the text. Between two pastes, Conveyor waits until the pane screen changes, for up to 1 second, before it
  continues. Uploads in **Terminal** mode still paste paths directly into the prompt.
- On **Send**, your message appears at once in a dimmer bubble with its files, placed before transcript messages dated
  after its send, and the text box clears right away so you can keep typing. Conveyor then looks at the input box of the
  CLI. The bubble gets its normal look when your text left that box, or when the message is in the transcript. A message
  that starts with a slash command
  (one word after `/`, then a space or the end) shows `Command` with a small ring and leaves **Send** active. It clears
  at the first matching transcript message or a new session. After the CLI took it, it also
  clears at a newer user message, at turn end or after 10 seconds. Reloading the page never brings a waiting command back. For other messages,
  the page checks every 0.5 seconds for up to 10 seconds until a new transcript message ends with the text (including
  when consecutive sends are combined into one message), then replaces the bubble with the full transcript message. A
  message that the CLI took and that has no match clears after the next turn ends. If a send fails, the bubble
  disappears, your text and files return to the text box (before any new text you typed, on their own lines), and the
  error line shows.
- If your text stays in the CLI's input box, Conveyor presses `Enter` again, at most two more times. It never does this
  while a question or a permission prompt is open. When the text is still there, the bubble stays with the line
  **Not sent: the text is still in the terminal's input box.** Select **Send again** to press `Enter` without a second
  paste, at most three times while the text stays there, or **Open terminal** to look. **Send again** presses nothing if
  you changed the text in the input box, also when only white space in the text changed, or if the session shows another
  pane now. A plain space at the end of a line does not show on the screen, so it does not count. You can change the
  terminal width before you select **Send again**, if the input box still shows the whole text. If you typed text in the
  box before the message, a line break in it can look the same as a row that wraps. At a new width, **Send again** then
  first shows **Not sent: the terminal width changed. Check the line breaks in its input box, then select Send again.**
  It presses `Enter` only when you select it again. When Conveyor
  cannot confirm that the CLI took the text and the message is not in the transcript after 10 seconds, the line is
  **Not confirmed: look at the terminal.** It does not show while the CLI works.
  Both lines go away when the message comes in the transcript, also when you press `Enter` in the terminal. Until then,
  new messages wait in the queue, and **Send now** is off. If the message never reached the CLI, or if it is a command
  that the CLI does not write in the transcript, reload the page to remove the line and the queue.
- While the agent works, the composer swaps **Send** for **Queue** and shows **Stop** on touch screens or
  **Stop (Esc)** on desktop (which sends
  `POST /api/terms/<id>/chat/stop`). Right after a non-command send is accepted, Chat treats the agent as working until
  the Board reports a newer state, for up to 10 seconds, so **Queue** shows right away and a second message goes into
  the queue.
  You can queue more than one follow-up message; each row shows in order with
  **Edit** (**Save** or **Cancel**), **Send now** to send that row right away, and **×** to remove it. With more than
  three rows, the queue scrolls inside. **Edit** grows with the text up to 8 lines (then scrolls inside) and puts the
  cursor at the end; on a phone it uses full width with 16 px text and **Save** and **Cancel** below it. When the agent
  settles to idle or done, the first queued message sends once automatically; a message open in **Edit** pauses the
  queue there until **Save** or **Cancel**. While messages wait and the agent is idle, new messages from the text box
  join the end of the queue so the order holds. If a queued send fails, the message returns to its place with the error.
- A Markdown link to a `file://` address shows its label as a link to that file through the terminal file route, with
  no address visible.
- When an agent runs `research-file --plan`, Chat shows the full command with a green card for the plan below it, between
  the steps that ran before and after it. If a Codex script makes the command while it runs, Chat shows the script's
  label instead. Chat also shows the card when an agent puts a plan's address in its message. The card's title is the
  plan's name. If the address is in a Markdown link, the title is the link's label, unless the label is a plan address or
  starts with "Open in Plan". The card also shows the plan's ID, its repo, the spec file and its size, the newest mockup,
  and the spend, with the live spend of a planner turn. When Chat gets a new message, a card with details more than a
  minute old reads them again. If Chat cannot read these details, the card gives the reason and still opens the plan.
  Select **Open in Plan →** on the card to open that plan on the Board in a new tab.
  - The address starts with `/?repo=` or is a full address on this Board. It can be plain text, the address of a Markdown
    link, or the only text in a code span.
  - The card shows only when the address, link or code span stands alone, with a space, a line start or a line end directly
    before and after it. If other text touches it, such as a full stop, a parenthesis, a quotation mark, bold marks, the `>`
    of a quote or the `|` of a table, Chat shows no card. A full address or a link to one then stays a normal link, and a
    relative address stays text.
- A link to a `.md` or `.markdown` file in Chat shows the file's size. If Chat cannot read the size, it shows
  **Size not read**, with the reason in its tooltip. A link to an `.html` mockup shows its size and **HTML mockup**. Any
  other `.html` file is a normal link. Chat shows a file as a mockup only if one of these names it as a mockup:
  - The `research-file --plan` command that made a plan in that Chat gives the file to `--mockup`.
  - A spec that the same Chat links has the word "mockup" directly before the file, as in `Mockup: auth.html`.

  If Chat must read the two files to compare them and cannot, the link shows **HTML file**, with the reason in its
  tooltip.
- If you are an admin and the session still runs, Chat shows **→ Plan** beside a `.md` or `.markdown` link
  after it reads the file and finds a plan or spec. A name that ends in a word such as `plan` or `spec` counts
  even if the title says “Review”. Otherwise, Chat skips reviews and results and checks the title and headings
  for signs of a plan, such as **Done when**. **Continue in… → Plan page** lists every Markdown link in Chat,
  even those without a button. On a touch screen, you can also tap a few pixels above or below **→ Plan**.
  Select the button to open **Send spec to Plan**. The dialog shows the file's name, its size and its number of lines. It
  writes nothing before you confirm, and it runs no model.
  - Change the **Plan title** (1 to 80 characters) or the **Project** if necessary. The title comes from the spec.
  - If an HTML mockup is beside the spec, a checkbox attaches it. You can attach one mockup. A mockup over the size limit
    is off, and its row gives the reason.
  - If an open plan came from this file, select **Create new plan** or **Sync to existing (`<id>`)**. Sync is the default.
  - If the file changed after the plan read it, the dialog warns you that a sync makes saved drafts and reviews stale.
    If the plan already has the same text, the dialog shows **Already in sync**. A sync does not change the plan's title
    or its mockups.
  - If the file changes while the dialog is open, the dialog saves nothing when you confirm. It shows the new state of the
    file, and you confirm again.
  - If you close the dialog before the plan is saved and then open it again for the same file, the dialog waits. It then
    shows a card for the saved plan, so that you do not make a second plan.
    If the file or the brief changed after you sent it, you can send the new text.
  - Select **Open in Plan →** or **Update & open Plan →** to save the plan and open it on the Board in a new tab. If the
    browser blocks the tab, the dialog shows a card that opens the plan. Errors show in the dialog, which stays open.
- If an agent asks a question when it starts, such as whether you trust the folder, the session shows **Waiting**.
  After three seconds with no change on the screen, Chat shows the question and its choices. Select a choice and
  press **Submit answer**. Chat moves the arrow and checks that it points to your choice before it sends Enter.
  If Chat cannot read the choices or the arrow does not move, select **Answer in Terminal**.
  The card closes when you answer in either view. **Queue** holds your message until the agent is ready.
- When an agent asks for tool permission, poses a question, or opens a non-Claude Foreman picker, Chat docks a card
  directly above the composer. Permission cards show **Allow once**, **Allow session** (**Session** on phones), and
  **Deny**. Question and picker cards show numbered option rows, multi-select checkboxes when allowed, and an optional
  **Other** field with **Submit answer**; on desktop, keys `1`–`9` select an option while the composer is empty and
  focus is not in another input field. When Claude, Antigravity, Codex or OpenCode asks two to four questions
  in one call, the card shows one question at a time with its place in the heading (such as `2 of 3 · Colors`),
  **Back** after the first question, **Next**
  until the last question, and **Submit answer** on the last question. Choosing an option does not advance the card on
  its own, **Next** stays off until the question has an answer, and all chosen answers stay when you move back, when
  the page redraws, or when you switch tabs while the same prompt stays open. Nothing goes to the terminal until
  **Submit answer**. Chat waits for each new question and for the confirmation page if the CLI has one.
  If the page does not appear, Chat stops and keeps your answers on the card with the error.
  For Claude, Chat waits up to four seconds for each step. If Chat stops, press **Submit answer** again.
  Chat continues from the open question and skips answers that Claude has marked with a check.
  If Chat cannot tell which question is open, it sends nothing. Select **Answer in Terminal** to finish.
  Claude option descriptions show up to 600 characters. If the questions and options are too long to send
  together, Chat shortens the longest descriptions first. A shortened description ends with `…`.
  Codex takes one answer at a time. Chat waits for the question to have focus before it sends an answer.
  If it stops partway through,
  the card tells you which answers Codex received. Select **Answer in Terminal** to finish. Question text and option
  descriptions show line breaks, Markdown, and clickable `http(s):` links that open in the page panel or a new tab by
  the same link rules; opening a link in an option description does not select the option. A numbered list keeps the
  number that it starts with. If a card is taller than the space it has, the messages above it give way first, and then
  the card scrolls. It opens at its top and stays where you scrolled it when the page redraws. A question shows up to
  8,000 characters. A longer question, or one that is too large to send with its options, ends with `…` and the line
  `The rest is in Term.` **Copy code** leaves out this notice. If the same words are part of the code, it copies them.
  In the conversation, a
  Claude question fold uses the heading `Question` and shows the chosen answer under each question once you answer.
  Each button sends a semantic `POST /api/terms/<id>/chat/reply` with the prompt ID and
  revision; the server checks the active pane under its per-pane lock, sends the CLI's key sequence (including choice
  number plus `Enter` and `Tab` plus custom text plus `Enter` for the Foreman picker), consumes the prompt, and returns
  `409` on stale or duplicate replies without sending keys. Prompts without structured choices show a compact notice
  instead. Every card and notice includes **Answer in Terminal →** to switch that pane to the live terminal and focus
  it in one tap.
- Chat keeps each pane scrolled to the bottom across streaming updates, image loads, and height changes such as the
  phone keyboard, composer, queue, or screen rotation. Scrolling up detaches
  tail-follow and shows a floating **↓ Latest** button; a scrolled-up reader keeps their place when the height changes.
  Select **↓ Latest** or scroll back down to resume following.
- Chat opens with the newest 200 events. Scrolling within one screen of the top loads the previous 200 events while
  keeping the top visible message in place. That quiet line says `Loading older messages` while a page loads, `Could not
  load older messages` with **Try again** if a load fails, and `Start of the session` at the start.
- After `/clear` or `/new`, an empty new session shows one quiet `New session` line with the time. Earlier messages
  disappear from Chat and stay in **History** for that tab until you reload. A session with no transcript before any
  reset shows `No conversation yet` and `Messages show here when the agent starts.` A shell with
  no agent shows `This session has no agent. Use the terminal view.` with **Open Terminal**. Other errors keep their
  own text.
- **Split** shows two terminals side by side on viewports 1,100 pixels wide or wider. Drag the divider between the
  panes to resize them; the terminal sends one resize when you release the pointer. Focus the divider and press arrow
  keys to move it in 5% steps, or press `Home` or double-click the divider to reset to 50/50. Select **Rows ⇅** or
  **Cols ⇄** in the first pane header to switch between side-by-side and stacked layouts; the ratio and layout persist
  in your browser. Select **Zoom** on either pane header to expand that pane without leaving Split, and **Restore** to
  show both panes again. The pane **⋯** menu has **Rename session…**, **Continue in…**, **Clear context…**,
  **Replace session…** and **Remove from split**. The last two leave the former session running.
  Entering **Split** collapses the session rail, and the session rail button toggles it open again without
  closing **Split**. When **Pulse** is open on a desktop, the panes and **History** use the width that remains. If
  either side-by-side pane would be narrower than 360 pixels, the panes stack until you close **Pulse** or widen the
  space, and then your split direction and ratio return.
- On phones (700 pixels wide or less) and touch screens (coarse pointer), a touch bar above the status line shows 14
  keys, each 32 pixels high, and does not scroll horizontally. Below 600 pixels wide it shows two rows of seven keys.
  Row 1 has the keyboard icon button (**Toggle keyboard**), **Esc**, **Ctrl**, **^C**, **Tab**, **Paste** and **More**.
  Row 2 has the arrow keys (**←**, **↓**, **↑**, **→**), **⌫**, **Upload** and **Enter**. At 600 pixels wide and wider,
  all 14 keys sit in one row. On touch screens under 500 pixels high, the bottom status row hides and the touch
  bar puts all 14 keys in one 28-pixel row. On touch tablets the top bar has 44-pixel buttons.
  In phone view on touch screens 600 to 800 pixels wide, **Upload**, **History**, **Send key** and **Pop out ↗**
  move into **More ▾** while the **Needs you** badge shows. They return to the bar when the badge goes away.
  To see a tool's name, move the mouse over it or use the Tab key to focus it.
  On phones, top-bar buttons are 32 pixels high (30 pixels on screens under 500 pixels high; the session rail button
  is 44 pixels on upright phones and on screens 500 pixels high or taller, and 30 pixels in a 32-pixel bar on narrow
  phones on their side under 500 pixels high) and menu rows are 40 pixels high. Below 600 pixels wide, the top bar hides the logo and moves **Find**, **Upload**, **History**,
  **Pulse**, **Send key** and **Pop out ↗** into **More ▾** so the controls stay on one row. In the same width range, the bottom
  status row hides the lock state (such as `Board session`), truncates long session names with an ellipsis, and keeps
  the connection state and **End** visible. Tap **^C** to send `0x03` directly,
  or tap **⌫** to send `0x7f` directly. Tap **Upload** to choose files without opening the keyboard. Tap **Paste**
  for text, images or other files. If the browser blocks clipboard access or returns no text or image, the
  **Paste text** dialog opens. It shows the reason and a **Paste here** field. Paste into the field to send text or
  files at once, or enter text from the keyboard and select **Send to terminal**. If the session is no longer active
  or connected, the dialog stays open with your text and shows an error. **Cancel**, **Close** and Escape close the
  dialog without sending and clear the field.
- Tap **More** on the touch bar to open **More Controls** without opening the on-screen keyboard. It provides **Alt**,
  **⇧Tab**, **Ctrl+D**, **Copy**, **Find**, **History**, **Display**, **Clear context**, **Reset** and **Attach cmd**.
  Tap **Ctrl** or **Alt** once to arm it for the next key press. Tap it again within 400 ms to lock it, or tap a locked modifier to
  clear it. A badge strip above the touch bar shows armed or locked modifiers, so **Alt** stays visible after you close
  **More**. Tap a badge to clear that modifier. Switching sessions or disconnecting clears both modifiers. Press and
  hold an arrow key or **⌫** to repeat it. Repeat starts after 400 ms and runs every 45 ms. Moving your finger more
  than 8 px, releasing or canceling the touch, leaving the window, hiding the tab, or opening **More** cancels repeat.
- **More Controls** also includes the **Auto**, **Fit**, and **Wide (Passive)** viewport sizing selector. The choice is
  saved in your browser across reloads. Touch screens default to **Auto**: opening a session with no other viewer uses
  **Fit** (phone width), and opening a session with an active desktop viewer uses passive **Wide** (`?passive=1`, using
  `tmux attach-session -f ignore-size`). Passive **Wide** keeps the desktop grid, lets you pan sideways and vertically,
  shows the column count in a strip above the terminal, and offers **Fit phone** to switch to **Fit** with one tap.
  Passive connections and hidden tabs do not send resize requests.
- On phones and touch screens, touch scrolling on the normal screen coasts after you lift your finger and stops on your next touch. When you scroll above the bottom of the buffer, a **↓ Latest** button appears at the bottom right. Tap **↓ Latest** to jump back to the bottom without sending any keystrokes. In a writable local or remote session, **↓ Latest** also appears after a swipe up enters tmux copy mode. Tap it to leave copy mode and return to the newest line; leaving copy mode another way also hides it. A view without write access hides this button. When a program turns on mouse reporting, touch scrolling sends SGR wheel events only when DECSET `1006` is active and uses legacy X10 or VT200 wheel events otherwise, and tmux copy mode's **↓ Latest** button does not appear while that program handles the swipe.
- Press and hold inside the terminal on a touch screen to select text and show handles with **Copy**, **Select All** and **Cancel**. **Select All** selects the loaded buffer. Drag a selection handle into the top or bottom 40 px edge zone to auto-scroll while you drag.
- On phones and touch screens, the terminal keeps the on-screen keyboard closed by default so tapping tmux controls or
  touch-bar keys does not open it. Select the keyboard icon button (**Toggle keyboard**) to open the on-screen
  keyboard and focus the terminal. On an iPad or tablet with a hardware keyboard, pressing a physical key unlocks
  terminal typing without tapping the keyboard icon button, while touch-only taps keep the on-screen keyboard locked.
  Both the **Terminal** tab and standalone `/terminal` shrink to fit above the on-screen keyboard. While the keyboard is
  open on a touch screen, the status bar, the Wide strip, and the Board page tabs hide to give more room. In **Auto**,
  **Fit**, and passive **Wide**, the view keeps the cursor row at the bottom above the touch bar. If the cursor column
  moves out of view, the view pans sideways to show it. If you scroll by hand, the view stays where you put it until
  the next key press or a tap on **↓ Latest**. Select the keyboard icon button again to close it. When the keyboard
  closes, the hidden bars return and the terminal fills the pane down to the touch bar with the last row at the bottom.
  Opening **Find**, **History**, a modal or the Pulse sheet, or switching tabs, turns the on-screen keyboard off. Closing the system keyboard also turns it off so other buttons do not reopen it. On
  phones (700 pixels wide or less), the terminal also uses smaller text. When embedded in the Board, the terminal bars
  are more compact.
- On a phone or a tablet in **Phone view**, a switcher below the toolbar takes the place of the tabs. It shows the open project,
  the kind of terminal, the CLI, the state and the position in the list. An amber count shows how many other
  terminals need input. The arrows and desktop tabs follow the project order in the list.
  Tap **‹** or **›** to move between terminals, or **+** to start one.
  Tap the session rail button to open the side panel from the left. Tap the switcher to open the same list from the bottom. Tap a row to switch
  without opening the keyboard. Tap **×** or outside the list, or press Escape, to close it.
- On a phone or desktop, drag the grip on the left of a terminal to move it within its project. Drag the grip
  beside a project name to move the whole project. You can also focus a grip and press ↑ or ↓.
  A lone project or the only terminal in a project has no grip. **Running in another terminal** rows stay
  at the end and have no grip. The Board saves the order for all your devices. New projects and new shells
  go last in their lists. Foreman and Research keep their places when you restart them.
- Terminal colors follow the active dark or light Board theme and update when you switch themes.
- **Copy attach command** in the status bar copies a shell-safe `env -u TMUX tmux -N -S '<socket>' attach-session -t '=<session>'`
  command for a local session, or an `ssh -tt` attach command for a remote build-host session. Run it in Ghostty, iTerm,
  Orca or SSH to share the same live session while `/terminal` stays open. If clipboard write is unavailable, the
  notice bar displays the command. Select **Dismiss notice** (**×**) on the notice bar to clear a notice, such as a
  clipboard error or a failed action. Terminal status, Foreman list and build host errors stay visible.
- Select **×** on a tab or rail row, or **End** in the phone list, to see **Disconnect** and **End session** for that
  session. **Disconnect** closes this browser link and leaves the session running in `conveyor-term`. **End session**
  stops the process and deletes the tmux session.
- If a connection drops, the terminal keeps its text and shows **Reconnecting…**. While the pane is visible,
  the Board retries after 1 second, then 2 seconds, then 4 seconds, then every 8 seconds. If you select
  **Disconnect**, select **Reconnect** to open the link again. If the Board is locked, select **Unlock to reconnect**.
  If the connection fails to open, the **Error.** banner shows the error and offers **Retry**.
- Exited panes stay open in `conveyor-term` with their last output and exit code until you select **End session**. If a
  command exits while a terminal is open, the status updates to **Exited** (with the exit code when known) and shows the
  **Session exited** banner. When terminals are unlocked, the banner for an exited Foreman, Fast lane, Research lane,
  local shell, or remote build-host shell also offers **Start fresh** to launch a replacement session with its stored
  project, kind, CLI, and mode (with `--new` for a Foreman). In the left rail, exited sessions show an **exited**
  badge. When at least one exited session is listed, the rail footer shows **Clear exited (N)**; select it to open an
  inline confirmation list, then select **Remove N** to remove only sessions whose panes are all exited (live, mixed,
  or restarted sessions are kept). If a session is no longer
  in `conveyor-term`, the banner reads **Session ended.** and offers **Close**.
- Focusing or showing `/terminal` reloads the session list and closes tabs whose session is gone, including a tab
  showing the **Session ended.** banner.
- More than one window can attach to and type in the same session at the same time, with no limit on open terminals
  (see [Session limits and timing](configuration.md#session-limits-and-timing)). Closing one window leaves the other
  windows open and writable.
- Press `F6` or `Ctrl+Shift+Escape` to move keyboard focus from the terminal pane to the terminal toolbar. When
  embedded in the Board, press `Ctrl+Shift+Escape`, `Shift+F6`, or `F6` again from that toolbar button to move focus
  back to the Board shell.
- Keyboard focus on the first control in the top bar shows a **Skip to terminal** link that moves focus to the
  terminal workspace.

### Embedded Pulse side pane

Select **Pulse** in the top bar, or open `/terminal?pulse=1`, to show the live [Pulse](units.md) view beside your
terminals. The dock mounts an unsandboxed iframe of `/pulse` (Board, the actions tab, Belt, Needs, Landed, approvals
and saved-log evidence). `/terminal` does not open a second live event feed of its own. When `/terminal` is embedded
inside the Board tab, select **Pulse** to open the dock. A saved dock state does not open it there.

- Switch between **All projects** and **This repo** (`/pulse?project=<repo>`) in the dock bar.
- Drag the divider, or focus it and press arrow keys, to resize the dock between 280 and 560 pixels (capped at 45% of
  the viewport width).
- In **Split** mode on a desktop, Pulse docks beside the panes and **History** so it covers neither. When either
  side-by-side pane would be narrower than 360 pixels, the panes stack vertically until you close Pulse or widen the
  space. Your saved split direction and ratio return then.
- On a phone (700 pixels wide or less), Pulse opens as a full-height sheet over the terminal, moves focus inside the
  sheet, and disables input outside the sheet until closed.
- If your Board session expires (`401`), the dock displays **Board session expired (401)** with a **Sign in again** link.
  Live terminal sessions stay connected.
- Changing the light or dark theme updates the dock immediately. Choose **Close Pulse** (or **Pulse**) to close the
  pane, remove the iframe, and restore focus to the active terminal, or to the **Pulse** button on phones and touch
  screens when the on-screen keyboard is off.

### Mermaid diagrams

Conveyor includes [`termaid`](https://github.com/fasouto/termaid) in `conveyor/vendor/termaid/`, a pure-Python
renderer that requires Python 3.9 or later. It needs no `@xterm/addon-image`, no Chromium, and no separate install.

In a Conveyor project, the plugin's `MessageDisplay` hook draws fenced Mermaid blocks in Claude Code replies as
Unicode box-drawing art automatically. Do not install the separate `termaid` Claude Code plugin, or the same blocks
are drawn twice. The bundled `mermaid` skill guides Claude to write diagrams as fenced Mermaid blocks.

Each `/terminal` session (shell, Foreman, Fast lane, Research lane, and remote shell-host) puts the project's engine
install `bin/` folder first on `PATH`. That lets Codex, Antigravity, OpenCode, and shells run `termaid`, `ast-grep`,
`cb-ast`, and `conveyor` directly, with no path or separate install. Local shell sessions load your login shell
`PATH`, and Foreman, Fast lane, and Research lane sessions do the same when `SHELL` is a POSIX shell (`sh`, `bash`,
`zsh`, `dash`, `ksh`, `ash`, or `mksh`), so they can run installed CLIs such as `codex`, `claude`, `agy`, `opencode`,
and `orca`. Non-POSIX shells such as `fish` keep the terminal service's `PATH`. When set, the terminal service
forwards `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `CODEX_HOME`, `CLAUDE_CONFIG_DIR`,
`ANTIGRAVITY_APP_DATA_DIR`, and `ORCA_CLI_COMMAND` into the session environment.

For example, run `termaid` directly in `/terminal`:

```sh
termaid diagram.mmd
echo "graph LR; A-->B" | termaid
termaid --ascii diagram.mmd
termaid --theme <name> diagram.mmd
```

Outside `/terminal` and Claude Code, run `python3 "<plugin root>/conveyor/vendor/termaid/scripts/termaid.py"` with
the same arguments.

Use `--ascii` in terminals that lack Unicode box-drawing characters. Use `--theme` to pick a theme. See
[fasouto/termaid](https://github.com/fasouto/termaid) for theme options. `conveyor.sh doctor` reports the bundled
`termaid` version from `conveyor/vendor/termaid/VERSION` and whether Python 3.9 or later is on `PATH`. It never runs
`termaid` or `uvx`.

### Composer pickers, Quick Commands, Session History and CLI handoff

In `/terminal`, the Chat composer, session rail, and pane menus add cross-CLI authoring and recovery tools for local
sessions. Remote `host-` sessions do not support `@`/`/` suggestions or a handoff to another CLI; when selected, the UI
displays the refusal text inline. **Continue in… → Plan page** works for local and remote sessions.

- **@ Files and / Skills:** Type `@` or select **@ Files** to search tracked workspace files through
  `GET /api/terms/<id>/suggest?kind=file&q=`. Selecting a match inserts a backticked repo-relative path without
  sending the message. Type `/` or select **/ Skills** to search discovered commands and skills through
  `GET /api/terms/<id>/suggest?kind=command&q=`. Verified native entries insert their `/cmd` or `$skill` trigger;
  unverified entries insert plain prose text instead, without sending synthetic `Escape` keys. Use `ArrowUp`,
  `ArrowDown`, `Enter`, `Tab`, and `Escape` to move through and close the picker. The list includes the CLI's own
  commands after **/ Commands** has read them for the installed CLI.
- **/ Commands:** Select **/ Commands** to list the commands of the CLI in this session, such as `/model` or
  `/compact`, through `GET /api/terms/<id>/suggest?kind=builtin&q=`. Select a command to put it in the composer
  without sending it. Select **/ Commands** again to close the picker. The first time for each CLI version, the Board
  starts that CLI in the background, in an empty folder that it tells the CLI to trust, and reads its `/` menu. This
  usually takes less than 30 seconds and uses no tokens. Later requests use the saved list. The picker leaves out
  skills and command files that **/ Skills** finds. Commands from other CLI plugins can still show. In a Codex,
  OpenCode or Antigravity Foreman session, the Board starts the CLI with the Foreman's private profile. If the read
  fails, the picker shows the reason and **Try again**.
- **Quick Commands:** Select **Quick Commands** to open a popover on desktop or a bottom sheet above the keyboard on
  narrow phones (390 px). Commands sync per user through `GET` and `PUT /api/terms/commands`, split into **Global**
  and **Project** lists. Select **Insert** to add the text to the composer without sending. Select **Run** to send
  it immediately without overwriting your unsent draft. **Run** is disabled while a turn is active or the terminal is
  locked. Select **Manage** to add, edit, or delete commands inline. The form keeps your text and the keyboard stays
  open while the page updates.
- **Session History:** Select **Session History** in the rail footer to search past Claude, Codex, OpenCode, and
  Antigravity sessions through `GET /api/terms/history/search`. Admins and single-owner local users can switch between
  **Managed** and **All repo**; non-admin multi-user members see only **Managed**. Each result shows a CLI and lane
  chip, timestamp, title, matching snippet, and the actions valid for that session: **Open live**, **Resume**
  (`POST /api/terms/history/<ref>/resume`), **Start fresh with context**, or **Copy prompt**. When a recorded folder
  no longer exists, **Resume** is omitted and the missing path is shown.
- **Continue in…:** Open **Continue in…** from the Chat composer, the split pane menu (`⋯`), or **More**. At the top
  of the dialog, select **Another CLI** or **Plan page**. **Another CLI** is the default. Use it to hand
  off an idle local session to another CLI (`claude`, `codex`, `opencode`, or `antigravity`). The dialog loads an
  editable context brief (`POST /api/terms/<id>/handoff` with `preview: true`) showing the project, git SHA, changed
  file count, and warnings (for example, when Research startup moves to a newer `main`). If Git cannot read the changed
  files, the dialog shows **changed files not read**, and a warning in the dialog and the brief gives the reason. The
  **Plan page** shows the same warning when you select the brief. **Open in …** refuses while
  the source turn is running or when the Fast lane already has an active writer. After launch, the brief is staged in
  the target composer without pressing Enter; if staging fails, a notice explains why.
- **Continue in… → Plan page:** An admin can make a plan from the session at $0.00, with no model run. In **Spec source**,
  select a Markdown file that the Chat messages link, or **Extracted session summary brief**. The list shows the files of
  the newest messages first, then adds the files of the older messages as it reads them. Change the **Plan title** or the
  **Target project** if necessary. For a file, you can also attach an HTML mockup from the same folder. Select
  **Open in Plan →** to make a new plan and open it on the Board in a new tab. To update a plan that you already have,
  use the **→ Plan** button in Chat.

### Terminal browser

Each `/terminal` session (local shells, Foremen, Fast lanes, Research lanes, and remote SSH shells) reserves its own
loopback browser endpoint on the host where that terminal runs. Conveyor sets `CB_BROWSER_URL` and
`PLAYWRIGHT_MCP_CDP_ENDPOINT` in the session environment via `tmux new-session -e` and stores the URL in the
`@conveyor_browser` tmux option.

The browser manager runs in the lifetime of `conveyor-term`, so it survives Board restarts and Research lane shell
exits. Terminal creation never starts a browser binary. A terminal gets its endpoint even when no supported browser is
installed. The browser starts when you first use it. Browsers use persistent per-repo
profile slots across restarts, and they stay open while idle until you close them or all panes of the terminal end.

The Foreman with shell access and the Fast and Research lanes use the session's Virtual Browser by default.
You can watch them open, read or test a page in the Browser dock. To use another browser, name it in your request.
If `cb-browser` fails, the session reports the error before it switches browsers.

Run `cb-browser` inside `/terminal` to drive the session's browser:

```sh
cb-browser open http://127.0.0.1:3000
cb-browser watch reports/mockup.html
cb-browser watches
cb-browser unwatch
cb-browser snapshot
cb-browser click @e1
cb-browser status
cb-browser cdp-url
```

In a Foreman, Research lane or Fast lane session with a Virtual Browser, a local HTML mockup opens in the Browser dock
by itself at its first save. This works for file tools, shell commands and subagents across Claude Code, Codex,
Antigravity and OpenCode. A file counts as a mockup when it ends in `.html`, holds `<html`, and is either in the
project's or lane's reports folder or is untracked and not ignored by Git. Tracked pages, ignored build outputs and
test reports outside those folders do not open.

Each mockup opens by itself at most once per session. If you close the tab or run `cb-browser unwatch`, the next save
does not open it again in that session. It never replaces an open page, and on a narrow screen the Board shows the
browser chip only. Card sessions and sessions with no browser installed run no check and show no error. A mockup of the
Plan page keeps its own live preview. After updating Conveyor, run `foreman.sh setup`; already-open OpenCode sessions
still preview newly saved mockups through `pretool`, and a restart is needed only to load JS plugin changes.

Agents save a complete page with its frame first, then save again after each section by moving a temporary file from
the same folder over the mockup. Each save reloads the mockup in its own tab and keeps the scroll position and which
`<details>` parts are open (unless you pass `--no-preserve-scroll` to `cb-browser watch`).

You can still run `cb-browser watch <file>` by hand once the file exists, for example to watch a mockup again after
closing its tab. In a remote session, use a file on the build host. Use `--interval-ms <n>` to set how often Conveyor
checks the file in milliseconds.

Run `cb-browser watches` to list the files, tab IDs and reload counts. Add `--json` for JSON.
Run `cb-browser unwatch` to stop updates in the active tab. Give a tab ID to stop another tab
or use `cb-browser unwatch --all` to stop all updates. Updates also stop when you leave the page,
close the tab or end the session.

If `CB_BROWSER_URL` is unset inside a terminal pane, `cb-browser` looks up the endpoint through `$TMUX_PANE` and the
daemon's Unix control socket. Scripts using Playwright, Puppeteer, or MCP tools can connect straight to
`$PLAYWRIGHT_MCP_CDP_ENDPOINT`.

`conveyor.sh doctor` reports the detected browser binary (or the install hint) and whether the browser daemon socket
answers `/health`, without starting a daemon or browser.

### Browser policy

No automated test starts a real or headless browser. The Board uses jsdom for page behavior tests, and checks fail
any test run that adds a real-browser dependency or invokes a browser launcher. The browser-test check scans
`conveyor/`, `.claude/` and `bin/` with two exact-path exemptions: `conveyor/commands/shots.sh` (used by
`conveyor.sh shots`) and `conveyor/browser/launch.py` (used by the per-terminal browser manager). Tests may not
invoke `conveyor.sh shots` or the terminal browser manager (`cb-browser`, `browserd.py`, `launch.py`), except
stubbed and fake-CDP test files.

## Install the Board

By default, Conveyor and the Board run on one machine. The Board reads the belt, the queue, the costs, the usage and
the accounts on this machine, with no ssh. The host file that setup writes is all it needs. Health shows the
machine as **This machine**.

To read the belt from a separate build machine, set `host`, `ssh` and `main` in the host file on the Board's machine
([The host file](setup.md#the-host-file)). The `ssh` target must take a login by key from the Board's machine:
`ssh -o BatchMode=yes <target> true` must work. When the host file names no `ssh` target, or names this machine as
its `host`, the Board reads this machine.

When the Board cannot read the host file, each panel says that it could not read its part. Click its details to see
which part of the host file to correct. `conveyor.sh doctor` names the same fault.

`/conveyor-belt:setup` asks "Start the Board now?" when the Board is not running. Yes starts it. To start it
yourself, run this in your project's checkout:

```sh
conveyor.sh board
```

It installs the Board from the release of Conveyor that setup installed, with the virtualenv that setup filled. It
asks for no password, because **No login on this device** (below) lets you in from this machine. To log in from other
devices, click **Account** in the top strip and add an admin with **Add user** in **Account & Security**. The new user sets their password from a one-time link. Each action button in **Account & Security** shows its progress
and result in place. On a failure, the dialog stays open, keeps your typed text, and shows the reason beside the
button. **Account & Security** lists your trusted devices. Each device shows its
name and its id, so two devices with the same name do not look the same. A device with no name shows only its id. The
device you use now has the **This device** mark, so you do not revoke it by mistake. Text in backticks in a device
name shows as code, as on the Board. If another user logs in in a different tab, Account refuses any change for
the user that it still shows. It shows "another user is logged in now: open Account again". When a member logs in and
you submit an admin user-management change from a stale admin tab, it shows "only an admin manages users" instead.
When **No login on this device** takes over and you submit a personal account change from a stale tab, it shows "this
device has no password, authenticator or devices: it needs no login". A change from an older
Board page that does not send which user it shows gets "this page is out of date: reload it". The Board has no separate account
page: a request for `account.html` gets no page. The Board
runs as a user service and prints the address to open. `conveyor.sh doctor` also names the address, or says that the
Board is not running. When the project takes a new release, setup, `conveyor.sh install-service` and the engine's
own update start a Board on an older release again on the new one. They leave the Board as it is while a release run of
any project is in progress, or when Conveyor cannot read the project records in the host file. The loop reports the
reason once. It checks again on each look and restarts the Board when it can read the records and no release run is
in progress. To restart it yourself, wait for the run to end or correct the records, then run `conveyor.sh board`.
If the Board still runs older code than the
project, `conveyor.sh doctor` names both commits; `conveyor.sh board` moves the Board to the project's release.

On a Mac, read Board errors in `dashboard.log` in the Board's folder. Run `conveyor.sh state-dir --dashboard`
to find the default folder.

When **No login on this device** is off and no admin has a password, `conveyor.sh board` stops and names the fix. Then
setup asks you for an admin password in Claude Code's prompt. It runs `conveyor.sh board --password-file <file>`,
which adds the admin `admin` with that password (or gives it to an `admin` that has no password yet), deletes the file and starts the Board. The password is never on a
command line.

When a Claude Code session starts in a project with a Conveyor pack, the Board opens in your browser. It opens once
for each Claude Code session start. A `/clear`, a resume or a compact in that session opens no new tab. A Foreman
claim in that session opens no new tab either. On WSL2, the opener tries `wslview`, `cmd.exe` and `xdg-open` in that
order, skipping `cmd.exe` when interop is disabled. When the Board is already running and every opener fails or none can
run, or when the Board is down and no usable opener is on `PATH`, the session start prints
`conveyor: could not open the browser automatically; open <url>`. When the Board is down and a usable opener is on `PATH`
but every opener fails after the Board answers, that line goes to the start log named in the session output. To stop the
Board from opening automatically, set **Open at start** to Off in Preferences (below), or set the plugin option
`boardAutoOpen` to false in `/plugin`.

To open the Board in your browser from a terminal, run `conveyor.sh board --open` in your project's checkout. It
checks the Board's port (from 1 to 65535), starts the Board when nothing listens on that port, waits until the Board
answers with its login page under its own certificate, and opens `https://localhost:<port>/`. It ignores **Open at
start**, `boardAutoOpen`, and the once-per-session limit. It never opens a listener that fails the certificate check.
It uses the same opener order. If every opener fails or none can run, it prints the URL to open.

The address that opens in the browser is always `https://localhost:<port>/`. When the host file says
`{"board": {"lan": true}}` and **No login on this device** is off, `conveyor.sh board` names
`https://<this host>.local:<port>/`. While the setting is on, only `localhost` lets this machine in with no password.

## Users and authenticator codes

The Board is behind a login over HTTPS. Each user is an admin or a member. An admin adds users, who set their own
password from a one-time link. Each user can turn on codes from an authenticator app, with one-time recovery codes.
The login page asks for the user and the password first. For a user with codes on, it then asks for the code, under
"Signing in as" and the user's name. **Back** goes to the password again, with the password hidden. After the login,
the Board opens at the address that sent you to the login page, such as a link to the notes of a release.

**No login on this device** is on by default. The Board opened on the machine it runs on then needs no login, and acts
as an admin named "this device". This device is a connection from a loopback address (`127.0.0.0/8` or `::1`, as the
server's socket sees it) to `localhost` or a loopback address on the Board's port, with no forwarding or `Tailscale-*`
headers. While Conveyor's own Tailscale service runs, the Board also checks which program opened each loopback
connection (`lsof` on macOS, `/proc` on Linux). A connection from `tailscaled`, or from a program that cannot be found,
needs a login on pages, the API, the terminal and its WebSocket. Proxied HTTP requests with those headers never count as
this device, and requests with `Tailscale-Funnel-Request` are refused with `403`. Every other device logs in. Turn the
switch off when a raw TCP forward on the same machine serves the Board, because it adds no headers and its requests
still come from a loopback address.
An admin sets the switch in **Account &
Security**, on its **No login on this device** tab.

If the login store (`dashboard-auth.json`) holds invalid JSON or a value that is not a JSON object, the Board logs no
one in (even with **No login on this device** turned on) and refuses changes, leaving the file unchanged. Account
requests made after the store is damaged return `401`. Sign-in and changes that hit the damaged store return `503`
with a message that says the login store cannot be read or written, without the file name. The `add-user`,
`set-password`, `revoke` and `can-open` commands exit with an error that names the store, and Board uninstall leaves
the file unchanged and prints that error.

## Tabs and panels

On a narrow screen, the row of destination tabs in the top strip is wider than the screen and shows no scroll bar:
swipe it sideways to reach the other tabs.

At 1620 pixels wide or less, the destinations have a row of their own below the name and buttons.
On a tablet or phone, **Menu** holds the other buttons ([Control Tower v2](#control-tower-v2)).
On a phone, the panels are in one column. Each button, tab, field and fold is large enough to tap with a finger. A wide table scrolls sideways in its panel. A long
file path or command breaks onto the next line in its panel, for example in a Self-heals row, a Health row or a cell of
the Cost panel's **Cost by card group and builder model** table.

**User Guide**, in the top strip, opens the Conveyor user guide in a new browser tab. On a tablet or a phone, it is in **Menu**.

The Board's address opens Control Tower v2 ([Control Tower v2](#control-tower-v2)). Its destinations are **Terminal**
(first, when terminals are enabled), Live Floor, Queue, 3D View, Plan, Rules, Tests, Self-heals, System and
Benchmarks. On this page, a tab is the destination of the same name, and the live, queue and system panels are on
Live Floor, Queue and System. Live Floor is the live page: you see a thing and act on it there. Rules holds each
thing that you set once.

The head line has the tiles **Cost today**, **Cost, 7 days**, **Cost per landed card**, **Cards building**, **Waiting
to build**, **Landed today** and **Needs you**. On a phone, swipe sideways to see all the tiles.
On wider screens, the Board hides tiles as needed to leave room for the update time, even on the first page
you open from Terminal. **Cost today** and **Needs you** always show
(on a tablet or a phone, [Control Tower v2](#control-tower-v2) says
where they are). The machine head in Machine Pulse shows the machine's name under **Build machine** or **This
machine**, the machine's state as a chip, then two measures. **Slots** shows "N of M" with a bar under it: the slots
that all projects use, of the machine's limit. With no limit for the machine, **Slots** shows only the count with no
bar, and its hover text says there is no limit for the machine. A card that lands uses a slot, but **Cards building** does not count it against the card cap, so the two
figures can differ. **Cost today** and **Cost, 7 days** show all of Conveyor's costs: cards, Foreman, fast and research lanes across every CLI, plans, self-heals, research reviews, compare readings and test actions. Hover over a cost figure or tile to see the split by kind. A chip such as "2 calls have no price"
follows when calls or steps have no price. **Cost per landed card**, each card's own cost, and card and issue limits stay card costs only. Point at a measure to read its full words.

**Needs you** counts stopped cards and one item per project with issues that others opened. When
neither group has entries, the tile and pill count the other open items in the Action Dock.

When Codex resumes a session, the Board charges each round only for its own tokens. Conveyor subtracts the
previous thread total when Codex gives a running total. It uses a count for one turn as it stands.
In Metrics, expand a card to see **Safety checks** for the card and each step. Input includes cache
reads. The token total excludes cache reads. If the review model has no price, its row says **no price**
and the cost includes only the priced work. **Safety checks not counted** means Conveyor could not
match a saved review to a step.
When the all-projects daily dollar limit is on ([All projects](#all-projects)), the cost measure shows "$412.30 of
$800.00" with a bar, and the **Cost today** tile shows "of $800.00" after its figure. On a desktop the name, the state
chip and the two measures are one line. On a phone the same parts wrap onto more lines.
The **Landed today** tile counts each card that landed today in all projects. It shows a dash when a project does not
give its count. The card that split an issue into slices landed nothing, so no landed count or rate counts it. The
**Landed Today** panel shows the row of that card, but its count and its sum do not count it, so the panel and the
tile show the same count. The panel shows each card of the day at once: **Show all** gives every row, and the count, the
sum and the rows agree. If the build machine has an older Conveyor that does not give all the cards, the panel tells you
how many of the day's cards it shows, and its sum says "cost not read for every card yet". When **Show** names one project, the panel count is the count of that project.
Under the sum, each project has a line with its landed cards and their cost. When the panel has all the
project's landings for today, three chips show the findings that
the judge accepted, the findings that it declined and the fix rounds, each with its count, for example **3 findings
accepted**, **4 declined** and **4 fix rounds**. In the Control Tower, each row has **Inspect**, which opens the Card
Inspector of that card with no buttons. With every project shown, a row still shows its Done-when check and seats.

When the Board opens, it gets the data of the project that it shows (with every project shown, the project that it
steers). It gets another project's data when you show that project, the data of all projects when you open the Rules tab, and the Self-heals list when you open the
Self-heals tab. Until that data comes, the panels that need it
show their loading state. If the data does not come, the panels show the error. Show the project or open the tab again
to try again. The **Waiting to build** tile adds the issues of all projects. It shows a dash until the Board has the
data of each project.

The Board reads the counts from `snapshot --live`. The server reads the Self-heals list when it starts and
reads each project's entries again when they change. While you wait, the tab shows the last list and when
the server read it. When you show several projects, **List read** gives the age of the oldest list on the tab.
If a project has no list yet, the tab says **Reading the self-heals list** for that
project. You can still see the entries that the Board has for other projects.
The Self-heals tab shows when a filed issue enters the queue. The Tests tab shows when an Optimize issue
closes before a card takes it. Both lists update while you keep the tab open.
When you open a link to a project's Tests tab, the Board waits for that project's data before it shows the list.
If the live feed stops, the Board keeps the open Tests or Self-heals list on screen while it checks for changes.
When you use a compact Board snapshot with `shots` or `mockup-diff.mjs`, the tool reads both lists from the
project host before it draws the page.

A help line under a part of a panel says what that part means. In **On the Belt**, press **?** beside the
controls to read about the steps, the count and the pause buttons.

- **Live Floor, Queue and System**: these destinations hold the panels **Pause and stop**, **Needs you**, **Health**,
  **On the belt**, **Lanes**, **Held and queued issues**, **All open issues**, **Push & Checks**, **Metrics**, **Cost**,
  **Landed Today**, **Release**, **Declined Findings** and **Queue forecast** (see [Control Tower v2](#control-tower-v2)
  for which view holds each panel). The browser tab's title shows the count of items that need you, "(4) Conveyor Board",
  even in a background tab. A paused loop adds one to the count, including when a guard pauses it. When the count
  is zero, the title is "Conveyor Board".
  The same actions as Pause and stop, Pause all projects, Push & Checks and Needs you are on the actions tab of the
  `/pulse` pane in Claude Code ([The actions tab](units.md#the-actions-tab)).
  - The **Pause and stop** controls sit beside **List** and **Stages**. Use **Pause after current**,
    **Timed pause…** or **Stop now and requeue N cards**. The menu offers **1 hour**, **2 hours**, **4 hours**
    and **Until next 5h reset** when the Board knows the next reset time. Press **?** for the project's state and
    the weekly limit bars (**Claude weekly limit used**, **Codex weekly limit used**, and **Antigravity weekly limit used**
    when present or used by a seat), with "no automatic pause set" when no weekly pause is set on Claude. When a timed pause
    is active, a **Resumes in <remaining>** chip shows the live countdown beside the state chip (hover it for the end
    time). This is the one pause of a project. The pause is saved within seconds of your click, also while
    the loop picks cards. When the pause is not saved and you picked another project before the answer came, the line
    names the project of the pause: "Not done for <project>: ...". After it is saved, the loop picks no more cards, even if it started to pick before the pause. Cards
    that started before the pause go on to their end. A release that waits on its fix cards or its notes card still
    starts them while the belt is paused ([Releases](releases.md)). The machine head has **Pause all projects**, and its
    tiles show today's landed count and cost.
    When today's spend reaches 90% of the daily limit (the rule `dayusd`), the state shows **Paused by daily limit**, on
    **Pause and stop** and on the project's row of **Projects and Foremen**. A line under it shows today's spend and the
    limit: "Paused: today's spend $9.20 reached 90% of the $10.00 daily limit. Raise or turn off the limit on the Rules
    tab, or wait for midnight." When some of today's steps have an estimated price, the line shows no spend, because
    the daily limit counts only exact prices. The reason beside it (before the pause line in **Pause and stop**, and under
    it in **Projects and Foremen**) shows the spend that the limit counts. Cards in progress finish. Conveyor starts no new card until the next day, or until you
    raise or turn off the limit.
    When today's spend of every project reaches 90% of the all-projects daily limit, the machine head shows the chip
    **Paused by limit** (hover it for the full words, "Paused by the all-projects daily limit"), the link **Raise or turn off the limit**, which opens
    [All projects](#all-projects), and the line "Paused: today's spend of every project, $720.40, reached 90% of the
    $800.00 all-projects daily limit. The 3 cards running finish. No project starts a new card until midnight, or
    until you raise or turn off the limit on the Rules tab." **Cost today** shows its "of $800.00" in the warning
    color. Each project and Foreman that this limit pauses shows the chip
    **Paused by the all-projects daily limit** on its row of **Projects and Foremen**.
    When the weekly Claude reading reaches the percent of **Pause at the weekly Claude limit** (Rules tab), the state
    shows **Paused by guard**. A line under it shows the reading, the guard and when picks resume: "Picks held by the
    usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%, or the guard is set above 62% or
    turned off (conveyor.sh control guard, or Pause at the weekly Claude limit in Rules)." A guard of 55% does not
    resume picks at a reading of 62%. If Claude stops answering, an old reading can keep picks paused until
    the weekly reset time that Claude gave with the reading.
    Right after you save another guard or daily dollar limit in Rules, and until the
    Board gets new data, the state, the line and the guard's mark on the **Weekly Claude limit used** bar keep the guard and the limit that the Board's data was read with. The project's row of **Projects and Foremen** shows no reading, so it says to set
    the guard above the weekly reading, or to turn it off.
    When you click **Resume** after you change the guard or the daily limit in Rules, and until the Board gets new
    data, the state shows **Resuming**: Conveyor checks the guard and the daily limit at the next pick, and the Board
    shows the result in about a minute.
    When GitHub refuses to give a card its issue because the GitHub limit of the account is used up, the card goes back
    to the queue. It is not blocked, so you do not retry it. The state stays **Running**, with the reason beside it:
    "GitHub's limit for this account is used up; picking again at <time>". Conveyor starts no new card before that
    time, which is when GitHub resets the hourly limit. When the account still has calls left in that hour, GitHub's
    short-term limit refused the card. Then the time is the wait that GitHub gives, or one minute later when GitHub
    gives no wait. Until then, Conveyor does not ask GitHub for the open issues, and a
    `conveyor.sh run` waits for that time. It does not stop. The card's brief uses the issue text that the pick read, so a card asks
    GitHub for its issue only when that text is not there.
  - **Metrics** shows **Passed first review**: the share of cards whose first review passed. A first review counts as
    a pass when its verdict is `GO`. A `NO-GO` counts as a pass too when the judge accepted none of its findings: it
    declined each one, or found it outside the card's change. With no ruling of the judge, the verdict counts. The
    Split check row of Health counts its first-review GO rate the same way. That row excludes archived cards.
    To see this rule, put the pointer on or tap
    the **Passed first review** tile, its row in **All numbers** or the Split check row.
  - **Metrics** has two tabs in its head, **24 hours** and **7 days**. 7 days shows first. Each rate is per running
    hour: a clock hour in which a step ran, priced or not, or a card landed. **Cost by step** includes whole-feature
    reviews under **Judge**. If the review ran but has no recorded duration, only its last hour counts. A failed
    checkout adds no running hour. Idle hours show gray in the two
    trend charts and in the grid of the 7 days by hour. With no running hour, a tile shows a dash and "no running
    hour yet". The sections are, in this order: six tiles, **Previous period** (each figure of the period beside the
    same figure for the period before it; dollars that leave out a step not priced say so), the two trend charts, **Cost by step**, **Time in each step, per
    landed card** (with no card landed in the period, `Median: none · 90th percentile: none`), **Per landed card, by model**, **By project**, **Reviews to land**, **Quality and rework**, the grid
    with **Slots in use today, by hour**, **Projection** and **Most costly cards in the period**.
    The hour labels and the times you see when you point at the charts follow **Time** in **Customize**.
    When a cost per landed card leaves out steps with no price, the tile and **By project** show how many.
    **All numbers**, the
    side-by-side table and **Recent cards** come under them. The side-by-side table has a row for each project and
    one for the machine, with the 7 days' **Landed**, **Blocked**, **1st-GO %**, **Cost**, **Per landed**, **Run h**,
    **Cards / run h**, **Cost / run h** and the median time from an issue's opening to its landing. **Per landed** is
    the cost per landed card that **Cost** shows. On a narrow screen, scroll the table sideways. **Recent cards** is
    a table with a row for each card: **Card**, **Outcome**, **Builder**, **Spend**, **Lead / Run** and **Reviews /
    Fixes**. Click a card to see all its figures and its steps. Each figure is a measure with its label, such as
    **Lead** over 1 h 36 min, and each count is a count tile, such as **2** reviews. A figure with no value shows a dash
    in a dim color. **Diff** shows the changed files as a count tile, then the measures **Added** and **Removed**.
    The findings of a card show a count tile for each level, such as **2** P1.
    Each step is one line: the step name, then a chip for its result (a review's verdict, such as "changes asked"; a
    failed or blocked result is red), then measures such as **Time**, **Tokens**, **Cost**, **Model** and **Effort**,
    a chip for the route of a Claude session, count tiles for its findings, **Tests passed** (the tests that passed of
    all the tests, with a bar) with count tiles for the tests that failed and that were skipped, then **Model
    replies**, a count tile for the calls of each tool and **Cache hits** with a bar. In **All
    numbers**, **Cards ended** shows count tiles: the cards that ended, **landed** in green and **blocked** in red.
    **Block rate** shows the rate as a measure with a bar, then a count tile for each reason. **Cards at once** shows
    the share of the most cards at once, on average, with a bar. Each other row with more than one figure shows each
    figure as a measure with its label, and **Per landed card, by model** shows one line for each model. In **Per
    landed card** and in each model's line, the steps that the cost or the tokens leave out (with no price, or with
    usage not read) show as amber count tiles after the measure. In the panel's head, the period
    shows its landed cards as a green count tile, then the measures **Cost**, **Period** and **Running** (the running
    hours of all its hours, with a bar). In **Most costly cards in the period**, a card shows its state or verdict as a
    chip (a landed state green, a blocked state red), the measure **Round**, its reviews, fixes and rebuilds as count tiles, and the measure **Card limit** (its cost of the card limit, with a bar that turns amber at 80%). The panel's length counts only the rows of **Recent
    cards**. With no recent cards, the panel's length does not cut the sections. **24 hours** is the current hour and
    the 23 hours before it, by hour. **7 days** is today and the 6 days before it, by day. A day's rate is that day's
    sum over its running hours. The tiles and the two trend charts compare with the period before: the 24 hours or the
    7 days before those. **Projection** gives four figures: when the queue is empty, the day's spend at midnight, the
    weekly limit at the reset, and the cards before the reset, with a chart of the weekly limit since the last reset.
    For points per running hour, the Board adds the increases in each account's weekly readings over the last
    24 hours. When projects share an account, the Board combines their readings and counts each increase once.
    The Board keeps 30 days of weekly readings in `limit-history.jsonl` and five-hour readings in
    `limit-5h-history.jsonl` in its cache folder. Each five-hour reading includes the reset time and, when known,
    the account folder.
    The projection is the one estimate of what is to come in the panel. A `~` before dollars shows a price that is an
    estimate. It uses the rates of the last 24 hours, in both tabs, and
    counts every hour to come as a running hour. A project whose snapshot has no rates shows the 7-day tiles and charts
    in their place.
  - **Five-hour guard windows** shows the last 20 windows for the selected Conveyor in both **Metrics** tabs.
    Each row gives the account, reset time and highest readings of the five-hour and weekly limits during that window.
    A dash means no reading. **Guard wait** estimates time on hold from samples. **Holds** counts holds that began
    in the window. **Cold cache** counts how many keep-warm pings found the cache cold.
    The table stays hidden if the snapshot has no windows in `metrics.guardWindows`.
  - **Metrics** data also splits the cards of the 24 hours and the 7 days by origin. The card's picked line gives
    the origin: `github-issue`, `split-slice` (a split part, as a GitHub issue or a card with no issue),
    `review-followup` (a review follow-up, as a GitHub issue or a card with no issue), `main-red`, `release-fix`
    or `other` (a Tests page, self-heals, suite plan or `land-branch` card). A card picked before picked lines gave
    the origin is `main-red` or `split-slice` when its picked line names a main-red fix or a split part, and `other`
    when it does not. The origin is the same with lanes on or off. Each origin gives its cards, landed, blocked and dollars. A card
    counts when a line of its record falls in the period, its pick too, or when a step of it that runs now spent in the
    period. The dollars of the origins add up to the period's spend.
    `conveyor.sh snapshot` gives them as `byOrigin` under `metrics.rates.h24` and `metrics.rates.d7`.
    `conveyor.sh history` gives them as `metrics.origins`.
  - **Metrics** data also gives the spend of the cards that ended blocked or shut in the 7 days, as `blockedSpend`. A
    card's spend is the dollars of all its own steps: build, review, fix and the failed session that its blocked line
    names. An earlier card of the same issue is not counted again. The cards are grouped by why they blocked:
    `owner-shut` (you shut the card), `askfile` (the session asked you a question, or asked one that the engine
    refused), `cli-crash` (a session failed or the model API refused it), `timeout` (a timeout, or a build, review or
    judge session that stalled two times), `no-change`, `process-gone` (its process was gone, stopped or stuck) or
    `other` (also a review that gave NO-GO with no finding to fix). A blocked card that you shut later counts as
    `owner-shut`. A blocked card whose issue was closed counts under why it blocked. Each group has `blocked` (the cards that are still blocked or shut) and `retried` (the cards that
    `retry` took again), each with `cards`, `usd` and `leftOut` (the steps with no price).
  - **Metrics** data also gives `splitOutcome`: the full spend of the cards counted under split checks from the last 7
    days. It groups them by whether the check kept an issue whole (`kept`) or split it (`split`). A card counts under
    the last check of its issue before the card started, or under
    its own check, so a later check changes only the cards after it. Each has `cards` (the checked cards and the
    later cards of the same issue, also the cards of `retry`), `children` (the slice cards of the split, also their
    `retry` cards, or the cards of the issues that it filed), `parentUsd` (the spend of those checked and later
    cards), `childUsd` (the spend of the slice cards), `usd` (both) and `leftOut`.
    `conveyor.sh snapshot` gives `blockedSpend` and `splitOutcome` under `metrics`, and `conveyor.sh history` gives
    them as `metrics.blockedSpend` and `metrics.splitOutcome`.
  - **Metrics** data also gives `resume` and `warm` for the cards that ended in the 7 days. `resume` counts the fix
    sessions: `fixes`, `resumedFix` (the fixes that continued the review's session), `cold` (the fixes that started a
    new session), `resumeLost` (the fixes whose continued session was lost), `resumedFixRate`, `warmUsd` and `coldUsd`
    (the spend of each kind) and `leftOut` (the fixes with no price). `warm` counts the keep-warm pings that the model
    charged for: `pings`, `used` (the next fix of the card continued the session), `unused` (the next fix started a new
    session, or no fix came because the review said GO), `usedUsd`, `unusedUsd` and `leftOut`.
    `conveyor.sh snapshot` gives them under `metrics`.
  - **Metrics** has a **Reviewers (30 days)** table above **Recent cards**. It has one row for each reviewer model and effort
    of the last 30 days. Each row shows the reviews, the findings, and how many findings the judge accepted, declined
    and found outside the card's change. A finding that the judge sends to the self-heals list or the docs list
    counts as accepted, or as outside when the judge found it outside the change. The row also shows the declined
    share as a percent, and the declined findings by kind as count tiles, such as **2** claim wrong. A declined finding keeps the kind
    of the ruling it had at that review, also when it is ruled again later. Only a review that the judge ruled on
    counts. On a phone, each reviewer is a block with a label over each figure.
  - **Held and queued issues** stacks **Up Next, Build Order** above **Held Back**. Open a row to see its **Issue Inspector**. A card that Conveyor builds or reviews is in On
    the belt. A card that stops for you is in Needs you. A card that landed today is in Landed Today. In those three
    panels, a card of the project shown has its **Done when** line, its stalls, its split and its seats
    ([Settings for one card](#settings-for-one-card)) under its row. You can also read the items on an archived card.
    Open the **Done when** line to see each item in
    its own block. The block shows the item, then the builder's evidence with a **Met** or **Not met** pill, then the
    reviewer's verdict (**Evidence holds** when the evidence is good). When the builder gave no line for the item, the
    block says so, and when the review gave no verdict, the block has no Reviewer row. The left rule of the block is
    green for an item that is met, amber for an item that is not met or that the check failed, and gray when the
    builder gave no line. Code shows as code, and each sentence is on its own line. A **Likely** or **Uncertain** chip
    marks what the session did not verify. A finding's level (**P0** to **P3**) and ID (**E1**, **E2** and so on)
    show as chips too. With every project shown, these lines do not
    show: pick a project. In the Card Inspector of a card on the belt, a card that lets another card land first shows "Waiting behind #N". When that other card has no issue, it shows the card's name in place of
    #N. Hover
    over it or tap it to see what the card does while it waits. A main-red fix that takes a slot beyond the cap shows
    "beyond the cap" and why. A Tests page card without a GitHub issue can take that slot if the Foreman filed it
    for the file the other cards wait on, you released it and its title starts with `Fix ... on main` or is
    `Tests page: <file>`. For example, `Fix tests on main for the login page` qualifies. Optimize, Speed up,
    Rewrite as a direct check and Split it wait for a free slot.
    These two show with every project shown too.
  - **Queue** → **Umbrellas** is the only view that shows each open parent issue with its progress bar and parts
    (**All Open Issues** also lists each open parent issue as a row). It also lists each
    open issue whose split made parts as cards with no GitHub issue. The row shows the title, a progress bar, the
    number of parts done out of the total and the current step of each part on the belt. The count of the view and the
    count on the **Umbrellas** tab include both kinds. A GitHub sub-issue part is done when its issue is closed, or
    when its card landed and no card of it (a follow-up or a slice) is still open. When some done parts are still open on
    GitHub, the count says how many: `8 of 9 done, 5 not closed yet`. `/pulse` shows the same count in PICK ORDER. Open
    the row to see each part as **landed**, **building**, **blocked**, **held**, **queued** or **waiting**. A card part
    shows its card id and name in place of an issue number, with no **Not closed yet** chip. It is done when it is
    **landed** or **ended** (and may show **shut** if Conveyor shut it). Each done part shows as landed unless it ended.
    A GitHub sub-issue part in Held or Queue has **Show its card**. A blocked part is also in Needs you
    ([Issues](commands.md#issues)).
    When `land-branch` gives the part a new card, the old card leaves Needs you. Its history still shows why it blocked.
    In the Control Tower
    v2, a part that is building, blocked or landed has **Show its card** too. It opens the card in a drawer
    at the right: **Card #N** with its step, start time, cost and seats and **Open on Live Floor**; **Blocked #N**
    with the step that failed, its failure, the command output, **Open Needs you** and **Retry #N** (click it two
    times; it retries the card in the project that the drawer names); or **Landed #N** with its start time, landing
    time, overall time, reviews and cost and **Open Landed Today**. A card part uses its card id in place of `#N` in the
    drawer and on its retry button. A part that was split again shows **Split, not
    built**. Press Esc or **Close** to close the drawer.
  - **Landed Today** shows **In this push** for each landing in a running or failed push. Later landings show
    **Waits for the next push**. After a push succeeds, its landings show **Landed and pushed**.
    If GitHub did not close the issue, the card shows **Issue still open**.
  - In **Landed Today**, **What it built** lists what the commit changed. **Decisions & other changes** lists
    choices and changes outside the request, if any. A badge names the kind of each change. The two lists sit
    side by side on a wide screen and one above the other on a phone. If Conveyor could not write the notes, **Release notes not
    written** tells you why. If a card stops after it lands, the row tells you that Conveyor has
    not recorded the notes yet. Each **Before deploy · Rollout action** stays in view. **Action** tells you what
    to do and **Without it** tells you what fails if you skip the step. The file and line show where to check.
    The Board gets the release notes and the build details of an older row when you scroll to it. Until they come, the
    row shows **Loading details…**. If they do not come, it shows **Could not load the details.** Click **Retry** to ask
    again. The row, its state and its cost stay in view.
    Open **Build details** to see reviews, follow-ups, step times, Done when, stalls, splits and seats.
    This section starts closed.
  - Review rows: in **Landed Today**, each finished review of a card has one row. On the belt shows the reviews of a
    card in its Card Inspector. The row shows the review and its
    result, for example **Review 1: changes asked**. Then it shows a mark for each severity count, for example **2
    P1**, and a red chip for the findings that came back after their fix rounds. At the right are the judge's chips:
    **Accepted**, **Declined**, **Outside** and **Self-heals**, each with its count. A chip with a count of 0 does
    not show. On a phone, the chips go under the row. All parts of the row have the same text size. Press a judge chip to see those
    findings under the row, as in the Card Inspector. Press it again to close the list. A review shows one list at a
    time. If the Board does not keep the findings of a review, the list says so. A review that ended a fix loop
    shows **Fix loop ended** and the reason on a line under its row. On the belt, the card's cost in the line above its
    steps has the cost color. In **Landed Today**, each row's meta line lists the follow-ups the card filed
    (`follow-ups ...`), with any issues or no-issue follow-up card IDs filed by `FILE:` decision answers listed after
    the review follow-ups. When a card landed on a final NO-GO and its findings became follow-ups, a chip under the rows
    also shows the count, for example **1 became a follow-up**. With one follow-up, click the chip to open its issue.
    Outside findings filed after a GO appear in the meta line with no chip.
  - A GO counts P3 findings the reviewer listed as minor. If a GO lacks a required Done-when line,
    the block reason names the missing line.
  - Open a review row to see the findings of that review, each in its own block. The top
    of the block shows the priority, the ID (such as E1) when a review named the finding, the judge's kind, the
    first sentence and the file and line (or the file alone when the finding names no line). On a phone the file and
    line are on a second line. Then the block has three
    rows. **Reviewer** shows the proof and the code that it quotes, with **Reviewed lines** when the finding names a
    line (not when it names a file alone). **Judge** shows how the
    judge sorted the finding and why, or "No call" when the judge did not sort the findings of that review. **Fix**
    shows the result:
    - **✓ Fix holds**: the next review says that the fix holds.
    - **⚠ Came back**: the next review found the finding again.
    - **⚠ Not fixed**: no fix round came after this review. The row says why the fix loop ended, for example "No fix
      round came after this review: the fix loop ended at the review limit."
    - "Waiting for the next review.": the card still runs and has no later review.
    - "Review 2 did not say whether the fix holds.": the next review came, but it gave no answer for this finding.
    - "None: the judge declined it.": the judge declined the finding. The block is gray, and all of it except the
      Judge row is dimmed.
    - A finding that the judge found outside the change says "To be filed as a follow-up." until the card files it.
      Then it names the follow-up.
    - A finding that the judge sent to a list names the list: self-heals or docs.

    The left rule of the block is green when the fix holds, gray when the judge kept the finding off the card's fixes,
    and amber in all other cases. When the next review answered findings of this review, the line shows a chip such as
    "2 of 2 fixes hold". While the Board reads the findings, the line shows "Reading the findings…". When the read
    fails, it shows "The findings did not come:" and why. An open line stays open when the Board updates.
  - A chip beside **Stages** counts review follow-ups in the queue or on hold. It leaves out cards on the belt.
    The head of **Up Next, Build Order** shows a chip such as "3 follow-ups".
    It counts follow-up issues in Queue and follow-up cards that can start. Held cards stay in **Held**.
    Under Queue, one group lists the queued cards with no GitHub issue
    ([Queued cards with no GitHub issue](#queued-cards-with-no-github-issue)). Above the list, one row holds
    **Search # or title…**, **Status**, **Priority**, **Area**, **Label**, **Sort** and the direction button
    (`↑ Asc` or `↓ Desc`). **Status** shows the open issue count for the active view, such as **Status: All (12)**, and opens
    a menu for **All**, **Up Next**, **Parents of parts**, **New, not released**, **Held by you**, **Held again after an edit**, **Held**,
    **Held by a label or skipped by a rule** and **On the belt** (plus
    **Landed, not pushed** and **Landed, open for unmet items** when any exist). A bucket with a count of 0 is disabled.
    Choosing **On the belt** lists the open issues with a card in work, each with its step and **Show its card**. An
    issue with filed parts counts under **Parents of parts** even while a part is in work. An issue released on the
    Board counts under **Up Next**, and one held on the Board counts under **Held by you**, until the next update says
    otherwise. On a phone, choosing a held bucket opens **Held Back**. A filter hides empty lists and groups.
    A line above the filters names the active bucket, such as "Showing 2 held by you", with
    **Show all**. The **Status** counts always reflect all open issues and stay across updates. The selected filter
    clears when you leave **Held & Queued**. When an update cannot say how the open issues split, **Status** hides and a note explains why.
    **Follow-ups split** counts cards on the belt, queued cards and held cards. It lists queued follow-up
    issues separately. Beside it, **? Why held** explains each hold and how to move a card. It links to Rules.
  - **Time in column** sorts issues by when they entered the column. If you hold an issue and queue it again,
    its time in **Queue** starts when you queue it again. The Board keeps that time when you switch projects and come back.
  - In **On the Belt**, **Inspect** opens the Card Inspector on the first press and sends no command.
    Open the last tab for the card's commands under the seats. Each command button below shows only while its
    command can act on the card now, and acts on the second press. The first press changes its text to say what the
    second press does.
    - **Skip tests, land** shows while the test run of the card's Test step runs. It does not show while the card
      waits for a test slot, or while it runs its tests before its first review. It stops the test run, and the card
      lands with no more tests (`conveyor.sh skip-tests <card id> land`).
    - **Skip tests, fix** shows when that run has a failure: a test failed, a file went past its own time limit, or
      the run's first try failed before the run again. It stops the test run, and the card goes to a fix round with
      the failures that the run found (`conveyor.sh skip-tests <card id> fix`). A card that has had all its fix
      rounds for failed tests, or whose failures repeat those of a run before an earlier fix round on the same base
      commit, main commit and staged tree, is blocked with
      them instead.
    - **Land without it** shows to an admin while the card waits for its check on GitHub. It cancels the run, and
      the card lands without it (`conveyor.sh github-checks skip <card id>`).
    - **Stop, keep work** stops the card and keeps its work (`conveyor.sh shut <card id>`). The loop does not pick
      the card again until you retry it.
    - **Start over** stops the card, then builds it again without its kept work (`conveyor.sh shut <card id>`, then
      `conveyor.sh retry <issue> --fresh`, or `conveyor.sh retry <card id> --fresh` for a card with no GitHub issue).
    - **Stop, keep work** and **Start over** do not show on a card that `shut` leaves as it is: a card in its land
      step (unless it waits for room under the cap), or one that has begun filing its follow-ups or slices.

    The build machine's answer shows under the buttons. When the build machine refuses, the answer says why, and you
    can press the button again.
  - A card that waits for its check on GitHub shows the chip **Waiting on GitHub**. Under its title, a line names the
    workflow, the commit, the time so far and the jobs that are done. The card uses no place on the belt while it
    waits. **Open on GitHub** opens the run, and an admin also sees **Land without it** on the card.
    When the run fails and a session fixes the card, the chip is **Fixing**. The line then names the job and the step
    that failed, and the number of the fix.
- **3D View** opens the Factory Floor. Each crate moves along its lane from **Build** to **Push**. An amber arc
  shows a return to an earlier step or a review that sent a card to **Fix**. Stuck cards have red lanes.
  The four bays show up to three cards each. On a phone the bays form two rows.
  Select a state or step to filter the cards. **Find a card** searches by issue number, title or project.
  **Command** shows the whole floor. **Hero** looks along the lanes. **Top** looks down. **Focus** follows
  the selected crate. **Auto-Orbit** moves the camera. **Reset View** returns to **Command**.
  The clock and the times on a card use your local time zone and the **Time** setting.
  Hover over a crate for its title. Select it to open the inspector beside the floor or below it on a narrow screen.
  **Previous card** and **Next card** move through the filtered cards. **Focus Cam** shows the selected crate in 3D.
  **List** includes every card in the bays and opens the same inspector. The Board shows **List** if WebGL
  is unavailable. When the browser restores the WebGL context, the floor returns even after a draw error.
  If you chose **List**, the Board stays in **List**.
  You can hold a queued issue, release a held issue, retry a blocked card or approve a change.
  Under **Reviews**, each review is one row: its state chip, for example **Review
  2: changes asked**, and one mark for each severity count, for example **1 P1** and **2 P2**. The row has no judge
  chips, and nothing in it opens a list of findings. A card that waits on others has a chip with only its state,
  **Held** or **Waiting**. A card on the belt that waits for another card to land first also shows **Waiting**, in
  the color of the Waiting bay. Under **Waiting on** or **Held**, one line names each issue that the card waits on.
  Each issue is a link to it on GitHub, also an issue of another repository, when the card has a GitHub issue. When
  the Board has a card for that issue, in this project or in another, its title and its state as a chip follow, for
  example **Queued** or **Held**. The line shows 3 issues and a button such as **13 more** that shows the others. The
  inspector shows the measure **Cost so far** and, for a card on the belt, a count tile such as **3 turns in this
  step**.
- **Rules**: **All projects**, **Rules (7 groups)**, **Lanes**, **Presets**, **Setup Wizard**, **Model prices** and
  **Schedules**, one at a time: a bar at the top picks the view ([Rules](#rules), [All projects](#all-projects),
  [Rules presets](#rules-presets), [Schedules & Automations](#schedules--automations)).
  **System › Projects & Foremen** shows the rules and the builder, reviewer and judge for each project.
  The model chip takes the color of its CLI. The chip beside it shows the effort.
  Select **All-projects limits** to open **Rules › All projects**. Each project card shows the
  project's state line, with **Open its Board**, **Open its rules** and **Open Foreman**, and no pause button or card list for a project
  (pause a project in Pause and stop). When terminals are enabled, **Open Foreman** switches to the in-Board
  **Terminal** tab with that project picked in the **New terminal** dialog without starting a session (Shift-click or
  middle-click opens `/terminal?open=foreman&repo=<project>` in a new tab); when terminal mode is `off`, the button is
  hidden. Below the projects are the Foremen. A Foreman whose note on a
  blocked card shows in Needs you holds the role, and each card that Needs you marks **Foreman has it** counts as
  waiting on it. Its row shows the time of its last note, also after the note ends, lists each item waiting on it,
  and, when terminals are enabled, includes **Open Foreman** (one link per project for a group Foreman).
  The list, its count and the status strip leave out keepalive messages that refresh the cache.
  In that list, a card with a GitHub issue shows as `#<issue>`, and a card with no issue (such as a main-red fix) shows
  its card name, or its card id when it has no name. On Live Floor, Queue and Rules, the line that
  says what an action did, with its Undo, shows in the panel where you did it. An Undo of a change to the pins stays
  on that line and in **Last change here** when the pins change after it, in the other panel or in another tab of the
  Board, in the same browser or another. On Queue, an Undo of a drag or pinned-card action checks the pins that the
  action left (`--was`). If another save changed the pins after it, the build machine refuses the Undo and keeps the
  newer save; clicking Undo again sends that same check and is refused again while the newer save stands. On Rules,
  an Undo that must pin an issue again works out its order from the pins as they are when you click it, with those
  pins as `--was`. The build machine refuses it if its pins changed since the Board read them, for example after a
  change in another browser that the Board does not show yet, or from a tab open at another address of the Board, such
  as `127.0.0.1` in place of `localhost`. The line then says "Not done" and why, and no pin changes; for a Rules
  Undo, click it again when the Board shows the new pins. If the change only pinned issues without a saved order to
  check, its Undo only unpins them, so a pin set after it stays, even one from another browser that the Board does
  not show yet. If you click such an Undo while another
  project is on screen, it sends nothing and stays on the line: pick its project, then click it.
- **Tests**: the project's test files.
- **Self-heals**: the Self-heals list of each project on a page of its own ([Self-heals tab](#self-heals-tab)). The
  tab shows the count of entries on the list, "Self-heals · 5".
- **Benchmarks**: the project's SWE-bench runs and their arms ([Benchmarks tab](#benchmarks-tab)).

An address with `?tab=control` opens Live Floor.

Keys on the page:

- `1` to `9` open Live Floor, Queue, 3D View, Plan, Rules, Tests, Self-heals, System and Benchmarks.
- `n` shows or hides the Needs you dock.
- On **Tests**, `/` goes to the search field of the open view (**File Explorer**, **Diff Scan**, **Edits, Removed &
  Actions**, **Suite Reset** or **Trim Tests**).
  On Self-heals, `/` puts the cursor in the search field of the open view when it has one.
  In **Entries**, press `j` for the next row or `k` for the previous row. These keys leave you in a field while you type.
  Elsewhere, `/` goes to the Queue filter.
- `⌘K` (or `Ctrl+K`) opens the command palette. On an installed Board, it lists **Open Conveyor Update details**,
  **Auto-update settings (Rules › All projects)**, and **Open System › Health** for all users. Admins also get
  rollback, pin, unpin, sync, check, update, cancel, and retry entries. **Open Conveyor Update details** opens the
  Conveyor Update modal on its **Overview & Status** tab. The rollback and pin entries open the modal on its
  **Versions, Pin & Rollback** tab. Both tabs have **Auto-update settings →** to jump to **Rules › All projects**.
  - If the release check fails and Conveyor knows of no update, Pulse, Rules and Health show **Check failed**
    and the reason. In a blocked update, the scope table shows **Pre-check passed** only after step 2.
    Until then, it shows **Not checked** for projects without a pin or a failed pack check.
  - **Overview & Status** shows the current version, any active pin banner, drift warnings, the machine-wide update
    scope table, and collapsible release notes. While draining or applying, it shows a 5-step progress list. When
    blocked before restart, it shows the pre-check output and **Sync Board** when the Board differs from the build
    host. Admins get **Skip `<tag>`** when an update is scheduled or available, **Rollback to `<version>`…** when up to
    date or pinned, **Update now** and **Update when idle** when an update is ready, **Cancel drain** while draining,
    **Retry update** when blocked, and **Check now** otherwise.
  - **Versions, Pin & Rollback** lists available versions with a filter field for all users. Admins see **Switch &
    pin**, **Rollback & pin**, **Pin here**, or **Unpin** in the version table, plus a **Pin SHA** field for a
    40-character hexadecimal commit SHA (converted to lowercase) and **Pin at current** when unpinned. Rolling back or switching to a
    selected version automatically sets a machine-wide pin and pauses auto-update until an admin unpins it. Picking a
    version or SHA opens a confirmation box with an optional reason field and a choice between running now and running
    when idle. **Pin here** and **Pin at current** pin the running version with no restart. When cards are active,
    click the restart-now button a second time to confirm. While a release run is active, the restart-now button is
    disabled.
  - Members can open both tabs, filter versions, and read scope, drift, and release notes. Mutating buttons are
    hidden, and the modal shows an **Admin only** chip.
  - Each update button shows a ring and its action word while the request runs, and turns green with the result on
    success. When the modal closes after an action succeeds, the result and any queued or server reply show in a toast.
    On failure, the modal stays open with your entered text and shows the reason beside the button so you can retry.
- `t` switches between Dark and Light theme, and `d` switches between Comfortable and Compact density.
- `?` shows the list of keys, including the Plan shortcuts. `Esc` closes it, and the focus goes back to where it was.
- On **Plan** (**2. Decisions**), `Alt+1` to `Alt+8` pick an option, and `ArrowLeft` and `ArrowRight` step to the previous or next decision.
- On **Plan**, `Cmd+Enter` or `Ctrl+Enter` submits the plan brief, the customization note, a plan revision or a draft edit.

The single-key shortcuts do nothing while you type in a field, while a modal or a drawer is open, or with Ctrl, Alt or
Meta. Plan decision shortcuts (`Alt+1` to `Alt+8`, `ArrowLeft` and `ArrowRight`) also do nothing in a text field or
while a modal, dialog or drawer is open. `⌘K` (or `Ctrl+K`) opens the command palette from text fields and overlays
unless a native dialog is open or a modal is busy. `Esc` closes an open modal, drawer or popover.

The **Up Next, Build Order** section of **Held and queued issues** lists the issues that Conveyor builds next, in order. Under them is
the group **Built, waiting for your PROD deploy**, with its count: the open issues labeled `awaiting-deploy`, which
Conveyor never picks, each with how long it has waited. The group is closed until you click its heading.

A long list in Needs you, Landed Today, Declined Findings, Cost or Metrics shows as many rows as the panel's length. Under the
list are **Show 5 more** (the panel's length) and **Show all (N)**, where N is the number of items in the list. This is
the one **Show all** of the panel. It also shows all of a panel that you made shorter with its lower edge. The panel's
foot shows how many items it shows of all its items, for example "10 of 58". When the list shows all its items, the
foot has **Show fewer**, which shows the first rows again. A batch of cards is one item. In Needs
you and Declined, **Show 5 more** adds the new rows under the rows that you see, and those rows do not change: an
F-number explanation that you opened in Declined stays open.

The heading shows the view, its area in blue and the project scope. The page stays in the center of the window
and is at most 1360 pixels wide. A view with one panel stays open, even if you closed it on an earlier visit.
If the panel has a count, it appears beside the page title.
In **On the Belt**, press **?** to show the arrows that fold the controls and the cards. The count stays up to date.
Open it to see the latest data.

A running card's step changes on the Board at once. Its action, cost, tokens, reply count and time since its
last output can be up to 15 s behind. Pulse shows the new action at once. Its figures can be up to
10 s behind. If the page cannot keep its
live connection open, it reads the Board's data every 15 s, and the action and figures can be up to 30 s behind.

On the belt, a running card shows the model of its step with the effort beside it, for example "Claude Opus 5.6 at
high". When the effort is not known, it shows the model alone. The head of the card's row shows two measures:
**Started**, the time Conveyor picked the card, and **Overall**, its time from then to now. Beside the model, the
measure **Cost so far** shows the card's dollars, and a count tile shows its tokens, for example **412k tokens**.
Before Conveyor reads a token, the tile is not there.

A new issue shows in **Up Next** or **Held Back** within seconds of the feed reading it from GitHub or the local
tracker, with its title and priority. An issue filed from the Board, `plan file` or `planissues` wakes the feed to read
the open issues at once. Until a newer snapshot includes it, a new issue shows "just added" and sits at the end of its
priority, after pinned items and follow-ups. An issue whose hold changes moves between **Up Next** and **Held Back** at
once, without "just added". A snapshot whose build began after that update replaces it. An older snapshot keeps the row
in place. When the feed is down or stale, the Board shows the snapshot alone, with its age. A card that the loop picks
shows on the belt at once, with its title, issue and step, and its issue leaves Queue. Until the next snapshot is made,
it shows "new card: details come with the next snapshot" in place of its model, and it has no cost or track.
The Board and Pulse show step changes while the snapshot builds. A card leaves the running list when it
lands, blocks or closes. A landed card can still show on the belt while Conveyor pushes it or closes its
issue. The next snapshot replaces the list and keeps changes that came in while it read the cards.

While a loop runs, the Board reads the project's live data, history, host activity, CLI status and
benchmark results with the same copy of Conveyor as the loop.

If the Board cannot read the history, **Cost**, **Metrics** and **Declined** warn that
older entries can be missing or out of date. Point at the warning to read the reason.

If the Board cannot read the usage report, **Health** shows the reason beside **Usage limit**.
Projects that use only the API need no subscription reading. The report still supplies today's
cost and the Codex limit when available.

The belt list shows an idle message only when the snapshot has caught up
with the card records and Conveyor reports no cards building.

Live Floor and Pulse count from the last read or signal that confirmed the same cards for that project.
After 60 seconds, they show the age and why the cards are still on the screen.
On an idle project, the next refresh may still be minutes away. The line says when it is
not due yet. If Conveyor is building the card summaries again, the age applies to the last snapshot.
The current step and its start time still come from the card records.

In **Declined Findings**, **Open ≤7d** shows open findings from the last seven days. If the reason
says a line is introductory text or is no finding, and the line has no priority, file or line number,
Conveyor leaves it out of this list and its count. **Show every line** includes these lines.

Each row shows the priority, project, issue, who declined the finding, the time left, the claim and
the file and line when given. In the last two days, the time left changes from days to a countdown.
Click a finding to open its details just below the row. Read **Reviewer proof** when the reviewer gave
proof, **Why it was declined** and **Reviewed lines**. The first finding opens when you enter the list.
When the Board refreshes the same finding, **Reviewed lines** stays open or closed as you left it.
When a new finding arrives, keyboard focus stays on the issue link or finding you were on if it is
still in the list. If you open a local issue from the list or the details, press **Escape** to close
the drawer and return focus to the issue button.

Use the boxes to select open lines. **Select all visible** checks every open line in view.
**Invert** switches each of those boxes. **Clear** removes all selections. The bar at the bottom
shows how many lines you selected, even when you switch to **Show every line**.
Click **Dismiss n** twice to dismiss just those lines.

While a bulk dismiss runs (**Dismiss n**, **Dismiss all shown (n)**, or **Dismiss all (n)**), the button
counts each finding as the build machine answers (`Dismissing M of N`). Each row shows its state
(**Dismissing**, **Dismissed**, or **Not dismissed** with the refusal reason). If any finding fails,
the button changes to **Try again** or **Try the N again** and sends only the failed findings.
When you change your checkbox selection after a finished dismiss, the bar returns to its normal label.

**Build this finding (costs a build)** and single **Dismiss (do not build)** show inline progress
(`Filing` then `Filed`, or `Dismissing` then `Dismissed`), the build machine's answer beside the button,
and **Try again** on failure. When you scroll away or the row leaves, a toast shows the same status and
result.

**Dismiss all shown (n)** dismisses the open lines in view for good. **Dismiss all (n)** dismisses
every line in **Open ≤7d**, including lines beyond the current page.
Click the button, then click it again. If the lines that the button counts change before the second click,
the button shows the new count and you must click two times again. A new line changes the count of **Dismiss all**.
It changes the count of **Dismiss all shown** only if the panel shows the new line. The lines leave the open list and its count.
Open **Dismissed** to read them again. **Show every line** includes them too. A dismissed or filed line has no
Build or Dismiss button. **Dismiss all shown** does not count a line that is more than 7 days old.
**Show every line (n)** and **Open ≤7d (n)** change the view, and each shows the count of lines in that view. When
the panel shows the lines of one card, **Show all cards** shows the lines of every card again.

The Self-heals list, the Docs list and the dropped entries are on the
[Self-heals tab](#self-heals-tab).

A finding that the judge declined has **Reviewed lines** below the reason when it names a line.
This section opens with the finding and highlights the lines it cites in the code the reviewer saw.
A finding that names a file with no line,
or that you or a check declined, has no **Reviewed lines**.

**Build this finding (costs a build)** on a Declined line files the finding as an issue, and Conveyor builds it in its turn. Click it, then
click it again. If you do not click it again in 5 s, it shows **Build this finding (costs a build)** again and the next click only asks
again.

Preferences, in the top strip, sets how the Board writes times and dates, in this browser:

- **Time**: 12-hour ("3:04 PM", the default) or 24-hour ("15:04").
- **Date**: mm/dd/yyyy (the default) or dd/mm/yyyy.

To change the time zone, open **Account & Security**, then **Your account** and **Timezone**.
**Auto** uses the time zone your browser reports. To use another zone, choose **Manual** and pick an
IANA name such as `Asia/Tokyo` under **Your timezone**. Check the local clock and the offset from UTC.
The browser keeps your choice for your next visit. **Use detected** turns **Auto** back on.

The zone beside a schedule opens **Your account**. Enter times such as `9:30 PM` or `21:30`.
The Board converts update windows, quiet hours and batch push times to UTC when you save them.
These schedules keep the same UTC times when daylight saving time starts or ends. Their local times can change.

All the Board's times and dates use these settings, **Account & Security** and the Belt 3D clock too. A change shows at
once. The `/pulse` pane on the Board's machine also uses the last **Time** you set. **Time** shows a ring while it saves
to the Board's host and a check once saved. When the Board cannot send a **Time** change to its machine, it shows the
reason and sends it again the next time you open the Board in this browser. With two Board tabs open, a change in one tab
does not undo a choice that you made in the other.

Preferences also has **Open at start**: On (the default) or Off. With Off, a Claude Code session start does not open
the Board in the browser, in any project on this machine. The Board keeps this choice for all browsers, so each one shows the same value.
It shows a ring while it saves and a check once saved. If the save fails, the Board shows the reason beside the control
and selects the previous choice again.

Preferences also has **Notifications**. It is off by default and saved in this browser. Turn on **Browser notifications**
to get alerts across all tabs, including when the Board tab is in the background:

- **Needs you** (on by default): alerts for a new blocked card, question, approval, failed push, or main-branch test failure.
  If an item clears and comes back, you get another alert. After a failed read, the Board checks for new items
  against the last good read.
- **Suite finished** (on by default): alerts when a full-test or release suite moves from running to passed, failed, or flaky.
- **Belt idle** (off by default): alerts when the belt drops from at least one active card to zero with an empty queue.
- **Agent waiting or finished** (off by default) alerts you when an agent starts to wait for input, and when it
  finishes a turn.
  Conveyor skips the session you are viewing in the foreground. Click **Open** in the Board alert or click the
  browser notification to go to that session. **More › Alerts** in the Board's **Terminal** tab and in `/terminal` shares this setting.
- **Sound chime** (off by default): plays a short tone when an alert fires. If your browser blocks sound, the alert still shows.
- **Test alert**: sends one sample alert so you can check your browser settings and sound. The button shows **Sending**
  and then **Sent**, or **Try again** with the reason if it fails. On a device with a push subscription, it also sends
  a push through Apple's push service and shows the service's answer.

If more than five alerts arrive in one Board update, the fifth says how many more there are.

On the Board's **Terminal** tab, an alert shows in the status line at the bottom for eight seconds, so it does not
cover the message box or move the page. Select **Open** to go to the item, or **×** to close the alert. If you
press the alert or move the keyboard focus to it, it stays until you leave it. If more alerts arrive, one line shows how
many there are and the newest, such as `3 cards blocked · newest: #512`, and the eight seconds start again. If the
Board cannot tell which alert is the newest, for example because the connection to the build host was too slow to
compare the clocks, the line gives only the count, such as `2 agents waiting for input` or `3 alerts`. **Open** then
goes to **Needs you**. While the phone keyboard hides the status line, the alert waits until the line is back. A phone
on its side has no status line, so the alert shows near the top of the output or the messages,
clear of the session list, the top bar, the message box, the touch keys, **↓ Latest** and the **Start of the session**
row. If a long draft leaves no room for it there, the alert waits until there is room. While the terminal page loads,
the alert waits for it. If you leave the tab first, or the tab shows another page, such as the login page, the alert
shows in a box, as on the other tabs.

When you turn on **Browser notifications**, the Board asks your browser for permission if it has not asked yet. On an
iPhone home-screen app (iOS 18.4 or later) or another browser with `window.pushManager`, the same click subscribes the
device for encrypted Web Push notifications so alerts reach a locked screen without a service worker. Turning
**Browser notifications** off removes the subscription in the browser and on the Board. When you change any category,
the Board updates the subscription's choices. Removing a trusted device or user removes its subscriptions too.
A device with a push subscription skips its own browser notification for the same event, and skips pushes for the
session open and visible on that device; alerts inside the Board still show. If the Board starts again, the first read
sets a baseline and sends no alert for states already present. If a push service answers 404 or 410, the Board removes
that subscription. After any other push error, the Board retries once and then logs the failure. If a step fails when
you turn alerts on or off, Preferences names the step that failed.
If the browser blocks notifications or does not support them, Preferences shows a note and the Board still shows alerts inside
the page. Browsers without `window.pushManager` keep the in-page notifications. Click a notification to focus the Board
window and open the matching **Needs you** filter, **Live Floor › Release**, **Live Floor › Push & Checks**, or **Terminal**.

Under **Notifications**, **Set up on iPhone** adapts to how you reach the Board:

- On a `*.ts.net` address, or when Tailscale remote access is turned on, select **Set up on iPhone** to open **Account & Security › Remote access** and pair your iPhone without installing a certificate profile.
- When Tailscale remote access is off, **Set up on iPhone** lists the steps to open the Board as a trusted home-screen app over `.local`:

1. Open the Board by its `.local` name.
2. Select **Get certificate** to download the Board's public certificate.
3. Install the downloaded profile in Settings.
4. Turn on full trust in **Settings › General › About › Certificate Trust Settings**.
5. Add the Board to your home screen.
6. Open Conveyor from the home screen.

**Get certificate** serves only the public certificate (`application/x-x509-ca-cert`) to a signed-in user. The private
key is never served. Trust covers this Mac's key, and you can remove the profile in Settings at any time.

If the Board has an older certificate without `serverAuth`, the next start of the Board replaces it so iOS can trust
it. Each browser will ask about the new certificate once.

When you open a pairing link (`/login?pair=1#pair=...`) from **Remote access**, `/login` removes the `#pair=` code from
the address bar before it redirects and waits for you to confirm before it uses the code:

- In Safari on an iPhone or iPad, `/login` shows your 8-character code with **Copy code**, steps to tap **Share › Add to Home Screen › Add**, and **Just use Safari (skip push notifications)**.
- When you open **Conveyor** from your iPhone or iPad Home Screen while signed out, `/login` opens the pairing code form first with **Trust this iPhone** (or **Trust this iPad**) and **Sign in with password instead**.
- On Android, on a desktop browser, or after **Just use Safari**, `/login` shows **Trust this device?** with the computer name, an editable device name, **Trust this device**, and **Cancel**.
- After pairing succeeds, `/login` shows a connected status, **Enable push notifications** (when the browser supports Web Push), and **Open Conveyor**.
- If a pairing code is invalid, expired, or already used, `/login` shows a warning with **Enter a new code** and **Sign in with password**.

The Board and Pulse use a WebSocket for live changes. You can keep several tabs open without making a click
wait for a free HTTP connection.

**Updated** in the head shows the age of the oldest project on the Board. Pulse shows the age of each
project after a minute. A signal that confirms the cards have not changed counts as a new read for that
project. If a read fails, the cards keep their last read time. At five minutes, the Board and Pulse say
**Stale**. If you have several projects, the Board names the oldest one.

The status mark in the head tells you how new the data is:

- **Live**: the Board's feed is open and sends changes as they come, each panel at most once a second. When a
  panel's data changes again in that second, the panel shows only the newest data, at the end of that second.
- **Polling**: the feed is not open, and the page reads the Board's data again at each refresh. If the feed drops,
  the page tries to reconnect every three seconds.
- **Stale** or **No data**: the page does not get new data.
- **Feed stopped**: the feed's heartbeat stopped. The page can still show data that a feed message brings.

When the mark says **Stale**, **No data** or **Feed stopped**, a line under the head tells you what to do. When it
says **Live** or **Polling**, there is no line.

The **Age of the data on this page** row in Health says **Live** when all three of these are true:

- The stream from the build machine is live.
- The Board's feed heard from the build machine in the last 90 seconds.
- The page's own feed is open.

The build machine sends a short signal on its stream about every 10 seconds, also when no card changes. Each time the
Board's feed gets a line, it keeps the time in `stream-alive.json`, in the Board's folder. The Board copies that time
into `alive.js`, and the page reads it about every 15 seconds. The live feed rebuilds the Board's data only when a
stream message changes something, so the 10-second signals leave it alone. The Board's regular cycle still collects and
publishes every 60 seconds (or every 600 seconds while idle), and a belt with no work stays **Live**. When the build machine stops sending, or the Board's feed stops, the
row stops saying **Live**. It then shows how long ago the Board last heard from the build machine.

When the feed is live and no card changes for 300 seconds, the Board goes idle. The feed then sets the flag in
`idle.json`, in the Board's folder. While the Board is idle, it reads the usage limit, the lanes and the accounts every
600 seconds, not every 60 seconds, so they can be up to 600 seconds old. When the page has only the file time,
the mark waits 600 seconds more before it says **Stale**.

When you open the page with old cards, the mark shows **Loading** while the Board checks for a signal
that confirms the cards. The first read of `alive.js` also tells the page if the Board is idle. The page
waits up to 45 seconds for that read. If it takes longer, the mark shows **Stale**. When the page has
only the file time and the file is too old even for an idle Board, it shows **Stale** at once.

A new issue, a Board action and a card change
show on the page as before. The first card change clears the flag, and the Board reads those parts again within 60
seconds. When the stream from the build machine is down, or the feed stops, the Board does not go idle.
The Foreman's Conveyor watcher on the same machine reads the same flag. While the Board is idle, the watcher asks the
build machine for its state every 600 seconds, not every 60 seconds. Within 60 seconds after the flag clears, it asks
every 60 seconds again.

Sometimes a project's snapshot takes too long to make again. The feed then stays live, and the **Age of the data on
this page** row in Health shows "the <repo> snapshot", a yellow **rebuilding** chip, the measure **Behind** (for
example "5m") and "counts are live" while it is more than a minute behind. It says this also when the feed of another project is down. The counts on the belt are current. The other data of that project is as old as its last
snapshot.

When Conveyor cannot make a new snapshot of a project, the **Snapshot (state record of Conveyor)** row in Health shows
**Failing** and says `the snapshot could not be made since <time>: <error>`. The time is when the last snapshot was
made, and the error is the first line of the error. The page shows that last snapshot until Conveyor makes a new one.
Then the row goes away.

The same row shows **Old** when the snapshot is more than a minute old and its next read is late. The live feed reads
a project that does not change less often while no card is in progress. Each read that finds no change dates the snapshot again. The row shows **Old** only when no read comes
in that time plus an allowance for two builds and the wait between them. The Board uses the p95 of the last
50 recorded snapshot builds for each build. It allows three times that for the wait, up to 5 minutes.
The total allowance is at least 30 seconds. Until 5 builds have ended, it is 30 seconds.
Run `conveyor.sh snapshot --times` to see one summary row for each stage of the kept builds.
Without a live feed, the Board uses only the allowance and the one-minute minimum.

A refresh changes the data in place and never moves the page.
While you scroll the page, new data waits until you stop, and then the Board shows it. A click, or a key press that does not scroll the page, shows it at once.
When you come back to the Board's browser tab, the new data shows in the same way, and the scroll inside a panel stays where it was. On a phone, the address bar that shows and hides as you scroll does not move the page or redraw the 3D floor. In Needs you, On the belt, the 3D View, **Pause and stop**, **Push & Checks** and **Held and queued issues**, a refresh changes the words and figures in the rows you see: each row stays, with the text you typed, the folds you opened and the link or button you are on, and only the rows of cards that came or left are added or removed. On Tests and Test settings, a refresh keeps you on the chip, button or field you are on, and does not move you to the first one of its kind. A new Foreman note, a new step or a new review shows in the row that is there. A card you retry is shown again as **Retried**. In **Held and queued issues** this is true for each card in Held and Queue, each group of Held, each parent issue and its parts, and the filter row. In **Push & Checks** it is true for each push action, each check run, each lane of a check run and each failed case of the last full run: a lane or a case keeps its own row by its name. When two buttons do the same thing, such as **Show more** in Held and in Queue or **Move up** on two pins, the focus stays on the one you are on. On the Rules tab, **Presets**, **Rules** and **Model prices** keep their rows in the same way: each preset, each rule, each tile of a seat and each line of a model stays, and only the presets, rules and models that came or left are added or removed. A changed setting shows in its row. The buttons, lists and fields of a row use the data of the last refresh, and the one you are on keeps the focus and the text you typed. A list you opened stays open while its choices stay the same. The fold of the other models stays open with each of its lines, and each lane of **Lanes** stays, with its new forecast. On the Tests tab, **Tests** and **Test settings** keep their rows in the same way: each row of a test file and each setting stays, and only the files and settings that came or left are added or removed. New figures show in the cells of the row that is there. **Recent actions**, the list of test files not mapped, the details of a file you opened, and the Auto-file guards and rules stay open and keep their rows. Each action, test edit, failure, Timeline event, hollow case, file slow on purpose, Preview match and Auto-file log line keeps its own row, also when a new one comes above it. An Optimize keeps its row when its issue lands. The buttons, the tabs of a file you opened, the search box, the check boxes and the filter chips stay, and show their new counts. A tab keeps its scroll. The field of a setting with its **Save** and **Cancel**, the lists you pick from and the **Debug a case** box are drawn again at each refresh: the one you are on keeps the focus. On the Self-heals tab, each entry, area card, tile, kind chip and Docs entry keeps its row in the same way, and only the entries and areas that came or left are added or removed. New counts and days left show in the row that is there. The entry you picked stays in the detail panel, and its new facts show in place: the link or button you are on stays. The bar of the entries you checked, the rows in **Dropped & Harm** and a batch sheet you have open stay in the same way. In a batch sheet, the title you type keeps its text and the place of the cursor. In Health, Lanes, Cost, Landed Today, Release, Declined Findings, Metrics, Projects and Foremen and on the Benchmarks tab, a refresh changes the words and figures in the rows that are there in the same way: each check, lane, card, project, change, line, Foreman, run and arm keeps its row, and only the rows that came or left are added or removed. A Health check that starts or stops failing keeps its row when it moves into or out of **checks fine**. A field you are on shows the new value unless you typed in it, and it keeps the text you typed. A fold you opened stays open: **checks fine**, **Show output**, **Work now**, the time of every step of a card, **All numbers**, the steps of a recent card, the changes of a release and each fold of a Benchmarks page. The buttons and fields of a row use the data of the last refresh, and the one you are on keeps the focus and the text you typed.

**Restart the Board's feed** is in each place that tells you to press it:

- A panel that could not read its data shows the button next to its error text. When a panel already showing data or
  its empty state (such as an empty Self-heals view) hits a read error, it keeps its last view on
  screen under a read-error note ("The Board could not read <panel> just now, so it shows what it read last.") with
  **Restart the Board's feed** instead of clearing the panel.
- In Health, the button is in the **Age of the data on this page** row. When Health has no data age, the row is **Board's feed**. While a
  panel or a Health check has an error, this row stays out of **N checks fine**.
- When the status mark says **Stale**, **No data** or **Feed stopped**, the button is next to the mark. On a phone,
  it is in **Menu**.

After an update, Conveyor can build its card summaries again. If the data gets old during that build, the notice says
`Conveyor is building the card summaries again after an update. The data is <n> min old and updates by itself.` The
button is not next to the mark then, because a restart does not help. If the build fails, the usual notice and the
button come back.

Click the button, then click it again. The text next to the button shows that the feed restarts, and then the result.

When the Board gets a new version, an open page loads it again by itself if you are not using the page. You are
using it when a field has the cursor, a field has text that you typed (also on another tab), the release notes box
has an edit (also when you cleared the text), a button or a question
waits for you to confirm (a button in a collapsed panel does not count), or a request has no answer yet. The read of **Open at start** is the one request that does
not count, as the new version reads it again as it loads. It also waits to reload by itself while the page or the
Needs You deck is scrolled down, while a scroll or touch gesture is active, or while an overlay or dialog is open.
While you use the page, it shows **New version.** and a
**Reload** button next to the status mark, and keeps what you did. The page loads again by itself when you finish, for
example when you clear a text field (other than the release notes box) and move focus off it, when you return to the
top and close the overlay, or when you go to another
browser tab. For the release notes box, clearing the text keeps waiting until you click **Save and check** or
**Cancel** (or go to another browser tab). Click **Reload** to load the new version at once when nothing is lost
(being scrolled down or having an overlay open does not block **Reload**).
While a field has text that you typed, the release notes box has an edit, a button waits for you to confirm, or a
request has no answer yet, **Reload**
does not load the page, and the notice says that it loads when you finish.
A new version also removes each page file that it no longer has, so an old page does not stay at its address. The
Board's data stays.

If the Board cannot draw a panel after a version change, it reloads the page once, even if you scrolled down.
If the panel fails again, the Board shows the error. If a field has unsaved text, the Board shows the error
and waits to reload, even when you switch browser tabs. If the Release panel still fails, **Cancel** or
a successful **Save and check** closes the notes editor so the Board can reload.

When a script file that the whole page needs does not load, the page shows "The page could not load all of its files."
and a **Reload** button in place of the panels. Click **Reload** to try again. This holds for the files that
**app.js** lists and the page loads after it. When **app.js** itself does not load, the page shows no such message and
no button: reload the page in the browser. When only the file of one panel does not load, the other panels still draw,
and that panel says "This panel is missing". Reload the page to load it again.

A reload keeps these, in this browser tab only, until you close the tab or someone signs in again in any tab of
this browser:

- how many rows each list shows after a **Show N more** button (**Show 5 more**, **Show 10 more** or
  **Show 100 more**) or **Show all**, for each project that **Show** picks and for every project,
- an answer, a condition or a reason (**Why not**) that you typed in Needs you and did not send,
- the text in the Board's filter, for each project.

After any **Show N more** button, the cursor goes to the first new row. If that row is in a closed group, the
cursor goes to the heading of that group. On the Self-heals page, the buttons are above the list, and the cursor
stays on **Show 100 more**. When that press shows the last rows, the button goes, and the cursor goes to the
"Showing all N" line. The page does not scroll.

**Show**, in the top strip, picks the project that every destination shows.

**Pause and stop** and **Push & Checks** on **Live Floor**, **Held and queued issues**, **All open issues** and
**Queue forecast** on **Queue**, and the **Rules**, **Tests** and **Benchmarks** destinations hold one project at a
time. With **Show** at **All projects** and two or more projects on the machine, click the project name in the
page heading. Pick a project for this view. On **Live Floor**, **Push & Checks** also shows controls for each
project that has something to push or check. Click **Filter whole Board to <project>** in the same menu to set
**Show** to that project. **Projects & Foremen** on **System** lists every project's rows, so it stays as it is.

## Control Tower v2

The Board's address opens Control Tower v2. The old Board, with its panel grid, its head, its tab bar and
**Customize**, does not open.

The top left shows the Conveyor logo and the name **Conveyor** on its moving belt. Click it
to open **Live Floor**. On a small phone (420 pixels wide or less), only the name and its belt show. When your system asks for less motion, the belt
stands still.

The top strip shows **Terminal** first (when terminals are enabled), followed by **Live Floor**, **Queue**, **3D View**,
**Plan**, **Rules**, **Tests**, **Self-heals**, **System** and **Benchmarks**. The keys `1` to `9` open **Live
Floor** through **Benchmarks** in that order. Keys typed inside **Terminal** go to the shell frame and do not trigger
Board shortcuts. A badge on a destination counts what to look at there:

- **Terminal**: the number of agents waiting for input, or the total session count when none need input.
  The Board checks when you return and every five seconds while a session is live and unlocked.
  With terminals off, locked or empty, the Board checks every 30 seconds.
  In a background tab, it checks only if you turn on **Agent waiting or finished** under **Browser notifications**.
- **Live Floor**: the projects that are not running, and one more while the machine is paused.
- **Tests**: the active tracked test files that are flaky or slower than usual.
- **Self-heals**: the entries on its list for the project that **Show** picks, or for all projects when **Show** is at
  **All projects**.
- **System**: the Health checks that show a fault or a warning. The badge is red when at least one check is a
  fault, and amber when there are only warnings. These checks do not go into **Needs you**.
- **Rules**: what the Rules panels say needs you.

The ribbon under the tiles holds the views of the destination, each with its count where it has one. **Push &
Checks** counts the commits that landed and are not pushed. **Lanes** counts the lanes set up, of the project that
**Show** picks or of all projects. **Live Run** on Benchmarks says **LIVE** or **Idle**. Rules has seven views: **All projects**, **Rules (7 groups)**, **Lanes**, **Presets**, **Setup Wizard**,
**Model Prices** and **Schedules**. Its **Lanes** view
says how many cards run at once, and shows the lanes of the project (Rules tab, **Belt & lanes**). On its right, the ribbon
names the projects on the machine and the machine. **Projects & Foremen** is a view of System, and it opens its
panel. System's **Health Status**, **AI CLIs**, **Performance** and **Machine Tuning** views show the four tabs of the Health
panel, with no tab bar of the panel's own. AI CLIs, Performance and Machine Tuning read their own data, also when Health has
no reading. **Open Machine tuning** on Performance opens the **Machine Tuning** view. Each view of Tests shows its
own part of the Tests panel: **File Explorer** shows the figures and the table of active tracked test files, **Test Map & Suite Speed** the Test map and the Suite speed box, and the
view of the edits shows Test edits by cards, Removed by Optimize, Historical Deleted and Recent actions. **Suite Reset** shows the
[Suite reset](#suite-reset) view alone, and **Trim Tests** shows the [Trim tests](#trim-tests) view alone. The **Diff Scan** view shows the
[Diff Scan](#diff-scan) panel, and **Test Settings & Auto-file** shows the Test settings panel. The address keeps the destination and its view, so a reload or a link opens the same view.

On the right of the strip:

- **Show** (only with two or more projects) filters the whole page to one project, and sorts every list of more than
  one project by project.
- **Machine Pulse** shows the machine's state, the machine slots in use and today's cost of every project. Click it for
  **Pause all projects**, a **For…** timed-pause menu beside it (**1 hour**, **2 hours**, **4 hours**, and **Until next
  5h reset** when a future reset time is known), a **Resumes in <remaining>** countdown chip while a timed machine pause
  is active, a **Pause** or **Resume** for each project, the all-projects daily dollar limit, the weekly
  Claude limit against its project's guard, and **Restart feed**, which asks for a second click. **Pause all projects**,
  **Resume all projects**, each project's **Pause** or **Resume**, and **Restart feed** show a ring and their action
  word at the pressed control while the request runs, then the host answer, any **Undo** button, or a refusal reason
  through the shared toast and **Try again**. If the weekly
  reading is more than 15 minutes old, **Old reading** shows how long ago Conveyor read it. The pill also shows a
  badge for Conveyor update state: **Update blocked**, `<step>/5` while applying, **Draining → `<version>`** (or
  **Draining**), purple **Pinned `<version>`**, `<version>` when an update is available, or **Drift** when the Board
  and build host differ. In the popover, the **Conveyor version** block shows the installed version or the host and
  Board versions, the update policy chip, and when Conveyor last checked. Everyone gets **Versions & Rollback** (or
  **Details** when an update is available and unpinned for a member). Admins also get **Check now**, **Unpin**,
  **Sync Board**, and **Update / Rollback** (when an update is available and unpinned). Members see a read-only note
  that checks and updates need an Admin account.
- **Needs you** shows or hides the **Needs you** dock on the right of the page. Its count is of the project that
  **Show** filters to, or of every project when **Show** is at all projects.
- **⌘K** opens the command palette. Type a few words to find a view (such as **Tests › Diff Scan** or **Rules ›
  Lanes**), a Rules group (such as **Rule Group: Belt & lanes**), or a card or issue by its Board label (its `#`
  number, or a name such as **Main is red** for a card with no issue) or its title across **On the Belt**, **Needs
  you**, **Queue**, **Held** and **Landed Today**. Queries like `#42` or `42` put matching cards ahead of other
  labels. Select a **Needs you** card to open the Action Dock and focus it, a **Queue** or **Held** issue to open
  **Queue › Held & Queued** and its Issue Inspector, or a **Landed Today** card to open
  **Live Floor › Landed Today** and its Card Inspector. Search includes issues held by labels and rules.
  If a card landed today and its issue is still held, search shows both results.
  Queue clears filters and opens closed groups as needed to show the issue. You can also run quick actions: pause or resume the steered
  project (or all projects) with an **Undo** toast, jump to **Push landed** on **Push & Checks** with focus on its
  confirm button (no push runs on one press), switch project scope, open a Foreman, Fast lane or Research lane
  terminal when terminals are enabled, open **Pulse** in a new tab, toggle the theme or density, or open **Account**.
  Use `↑` and `↓` to move and `↵` to run. `⌘K` or `Ctrl+K` does nothing while a native dialog such as the full-size
  preview is open.
- **Account** opens **Account & Security**. **Your account** holds your details, **Log out**, your trusted devices,
  the authenticator codes and **Change password**. With the codes on, **Re-enroll authenticator** starts a new setup, on a
  second click. Your codes in use work until the new setup is verified, and **Cancel** keeps them. **Turn off
  authenticator codes** also ends a setup that is under way, and the setup goes off the page. An admin also has **Users (Admin)**, **No login on this
  device**, **Remote access**, and **Connectors**. On the machine the Board runs on, with no login, **Users** comes first. A change to another user, such as
  **Reset password** or the **Revoke** of one of their devices, needs a second click. A new setup link shows under
  **Add user** and under its user until the user sets a password with it, a newer link for that user replaces it, or
  Account reads a different signed-in account (including a recreated account with the same name). The last admin has no **Make
  member** and no **Remove**. The first click that turns **No login on this device** off puts the switch back on and
  shows a warning: click it again to turn it off. **Remote access** sets up private Tailscale Serve HTTPS for other
  devices. When this computer has no Tailscale yet, **Install Tailscale** installs, starts and connects it for the
  Board's user with no administrator password (Homebrew formula on macOS, or the stable static archive from
  `pkgs.tailscale.com` checked with its SHA-256 on Linux). It runs in four steps: get Tailscale, start a user service
  (`launchd` on macOS, `systemd --user` on Linux) in userspace mode with its own socket and state folder, show the
  `https://login.tailscale.com/` sign-in link while checking every 2 s, and turn on Serve. **Cancel** stops the step and
  leaves no service or state folder. If a step fails, **Try again** resumes at that step, and **Install it myself**
  shows the download links and command. With no Homebrew on macOS, the tab shows those links directly. A Tailscale that
  is already on the computer keeps the present flow: Conveyor never installs a second one or stops it. It checks
  Tailscale installation, sign-in, MagicDNS, HTTPS certificates, Linux operator permission, port 443
  conflicts (with an opt-in port 8443 fallback), and public Funnel or raw `--tcp` exposure alerts (which suspend
  pairing and show the command to turn them off). **Turn off** stops Serve and keeps Tailscale. When Conveyor installed
  Tailscale, **Remove Tailscale** asks once, then signs out, stops the service, deletes its state folder and removes
  the program (`dashboard.sh --uninstall` does the same). When connected, **+ Pair a device** (or **Pair a phone**) opens a 3-step guide with app
  download links and optional download QR codes, a one-time pairing QR code and 8-character code (with copy, countdown,
  **New code**, and **Cancel**), Home Screen steps for iPhone and iPad, and a security note that states whether the
  paired device gets terminal access. On this device with no users yet, pairing creates the first admin account inline;
  with multiple users, **Pair as** picks the account; accounts with MFA ask for an authenticator or recovery code before
  showing the QR. The trusted devices list lets an admin revoke paired devices. **Voice** configures voice dictation
  for Plan briefs, GitHub issue notes, plan revisions, mockup notes, `/terminal` Chat, Needs You `Custom…` answers, and
  diff or screenshot notes. Any signed-in user can open **Voice** and test the microphone; only an admin can change
  host settings and click **Save settings**. Choose one of three explicit modes: **Browser (Instant)** uses the
  browser's `SpeechRecognition` API directly with no host install; **Local Host Whisper** captures audio in the browser,
  encodes a 16 kHz mono WAV clip in memory (no `ffmpeg` needed), and posts it to this Board host's configured
  `whisper-cli`, `mlx_whisper`, or `faster-whisper` command; **OpenAI Endpoint** encodes the same WAV clip in memory
  and sends it through this Board host to the configured HTTPS endpoint (loopback HTTP is allowed). Conveyor never
  falls back silently from one mode to another. A saved API key stays masked; leave the key box blank to keep it, or
  click **Clear saved key** and save to remove it. With a mouse, the microphone button matches the height of the
  buttons beside it. On a touch screen, it is at least 44 pixels wide and high. Tap the microphone button to start
  and tap **Stop** to finish, or hold for at least 350 ms to talk after permission is granted. The recording bar shows
  live audio levels, the elapsed time against the 2-minute limit, **Insert text**, **Cancel**, and **Retry** (which
  resends the same in-memory clip after a transient error). **Insert text** places editable text at the saved cursor
  position, dispatches an `input` event so drafts stay in sync, and never sends the message for you. **Connectors**
  manages outbound-only two-way chat links for **Telegram**, **Slack**, **Discord**, and macOS **iMessage**. Only an
  admin or this device sees the tab. The Board fetches `GET /api/connectors` when the tab opens. Each provider opens no
  inbound ports. Select a provider button in the header to view its transport health, status chip (`Off`, `Connecting`,
  `Pairing`, `Connected`, `Needs wsproto`, `Needs FDA`, `Needs Automation`, `Unavailable`, or `Needs attention`),
  credentials, paired account, and four permission switches. Saved secrets stay masked and never fill the input box.
  Leave a secret box blank to keep the saved value, or click **Clear** and **Save settings** to remove it. Click
  **Generate pairing code** for a 10-minute `/pair` code with a copy button and countdown. Click **Test** to check
  credentials and send a test message when paired. Click **Revoke** twice to unpair an account and clear pending
  tokens. Turn each of the four capability switches on or off by itself: **Rich notifications & screenshots** (off
  sends a minimized link only), **Answer Needs You decisions** (single-use expiring tokens bound to `askedAt` and the
  paired owner ID), **Belt & Foreman commands** (`status`, `pause`, `resume`, `push`, `file`, `tell foreman`), and
  **Direct 2-tap approvals** (patch-hash bound approval with a second confirm tap). If `wsproto` is missing for
  **Slack** or **Discord**, the card tells you to run `/conveyor-belt:setup`. If macOS **Full Disk Access** or
  Messages **Automation** is missing for **iMessage**, the card lists the System Settings path to grant it. On Linux,
  the **iMessage** card notes that macOS is required.
- **Preferences** holds the theme, the density, the time, the date, **Open at start** and **Notifications**. The panels have a fixed
  order and width.
- **Keys** lists the keys of the page: `1` to `9`, `n` (show or hide the Needs you dock),
  `/` (search the open **Tests** view, search Self-heals, or filter the Queue elsewhere),
  `j` and `k` (step through Entries), `⌘K`, `t` (Dark or Light
  theme), `d` (Comfortable or Compact density), `?` (this list) and `Esc`. A note says what `t` or `d` changed.
  It appears at the top right while the decision dock is visible and at the bottom right otherwise.

On a narrower desktop window, the top destinations use tighter spacing, scroll sideways when they overflow, and fade on each edge that has hidden items.
At 1380 pixels wide or less, **Show** gives only the project's name, and **Machine Pulse** gives only the machine's state (click it for the rest).
**⌘K**, **Account**, **Preferences**, **Open Pulse**, **Keys** and **User Guide** move into **Menu**, along with a **Terminal** button that switches to the in-Board **Terminal** tab when terminals are enabled.
At 1620 pixels wide or less, the destinations fill a second row below the name and the buttons.

On a tablet or a phone, **Needs you** is always in the first row. At 0 it is green, with a check mark and "0". The
line of tiles omits **Needs you** on a tablet (701 to 1100 pixels wide).

On a phone (700 pixels wide or less), the strip has two rows. The first row holds the name, **Machine Pulse**,
**Needs you** and **Menu** (the button with three lines). The second row holds the destinations, which scroll
sideways. At 480 pixels wide or less, **Machine Pulse** shows a colored dot. Tap it to read the state.

On a closed iPhone Duo, the Board on your Home Screen fills the whole screen. Only the top right corner, where the
system shows the clock and the battery, stays free of text and buttons until you scroll. Below it, **Chat**, **Term**
and **Pulse** use the full width. In a Safari tab, the browser keeps the strip on the right for its own controls, so
the Board is narrower there.

On a phone, swipe the page tabs sideways to see more tabs. A faded edge shows where more tabs lie.
When you open a page, its tab scrolls into view. If you swipe to other tabs, the row stays where you left it
when a count changes. Swipe the line of figures to see all the tiles, the feed's
state and the time since the last update. Click **Cost today** to go to the cost.

**Show** is in the first row. On a phone, **All projects** omits the count from the button text.
At 380 pixels wide or less, the button follows the figures.
Click **Show** to pick a project. With one project, there is no **Show**.

On a tablet or a phone, when the page opens, and when you go to another destination, the strip scrolls to put that
destination's button in view. When you scroll the strip yourself, it stays where you put it until you go to another
destination.

One popover, modal or drawer shows at a time: the one you open closes the one before it. While a modal or a drawer
is open, `Tab` stays in it, the page behind it does not take a click, and the single-key shortcuts do nothing. `⌘K`
(or `Ctrl+K`) opens the command palette unless a native dialog is open or a modal is busy. A popover
under a button of the strip does not do this. `Esc` closes what is open (unless it is busy), and the focus goes back
to the button that opened it. When you open an overlay from inside one that it replaces, `Esc` sends the focus back to
the button that opened the earlier overlay. For example, when you open **Live Activity** from the Card Inspector's
**now:** button, `Esc` sends the focus back to **Inspect** (or whichever button opened the Card Inspector).

At 1380 pixels wide or less, **Menu** holds the command palette, **Account and security**,
**Preferences**, **Open Pulse**, **Terminal** (with the waiting or session count when terminals are enabled),
the keys and the user guide, and **Restart feed** during a feed fault.
Menu stays open after the first click on **Restart feed**, so you can give the second click.

**Needs You Command Deck**

At 720 pixels or less, the **Needs you** dock starts closed. It fills the screen when you open it.
When you open another Board view, the dock closes so you can see it. This also works when you
select **Open** in a notification or use a keyboard shortcut.
On wider screens, the dock stays closed until the Board reads the **Needs you** count for the projects
you selected. If the count is above zero, the dock opens on the right except on **Terminal** and **Plan**.
Later changes to the count leave the dock as you set it.

Use `dock=closed` or `dock=open` in the page's address (`index.html?dock=closed`) to set how the dock starts.
The page reads this part only when it opens, and does not change it in the address. The dock holds the Needs you
panel, with the same rows and buttons. Its sections are **Issues from others**, **Questions from the Foreman**, **Active Asks**, **Open Decisions**,
**Approve visible change**, **Approve before build**, **Blocked, no answer from the Foreman**, **Pipeline changes held for you**, **Held cards**, **Covered findings**,
**Pipeline & System Alerts**, **Answered** and **Foreman has it**, each with its count. When the Board cannot read Needs you, it keeps the last rows and each
count shows a dash. **Pipeline & System Alerts** holds the other kinds.
The dock header shows the count, the project that **Show** filters to, **Expand** and **Close**. **Expand** makes the dock
wider, and **Compact** makes it narrow again. **Close**, the **Needs you** button of the strip, the
**Needs you** tile and `n` hide the dock and show it again.
The dock and its push and dependency cards use the Board's light or dark theme.

The **Needs You** heading shows how many items are open. The five tabs show their counts, even when all are zero.
The tabs stay in view as you scroll.

| Tab | What you see |
| --- | --- |
| **All** | All open items |
| **Questions** | Questions from the Foreman, asks, decisions and your last answers |
| **Blocked** | Blocked cards and Foreman has it |
| **Ops & Deps** | Push failures, dependencies and system alerts |
| **Held Intake** | Approvals, held cards with no GitHub issue, held pipeline changes and issues from others |

**Act on one card**

Read the diagnosis to see what stopped the card. When Conveyor recommends an action, it shows the reason
and any earlier answer it used. For a question, Conveyor uses an earlier answer only if the two questions
share at least two keywords and those words cover more than half the keywords in the new question.
Choose **Inspect diag & logs** for details. If the card has a log, choose
**Show output** to read it. Choose **Inspect diag & logs** again to close the details.

Choose the green **Recommended** button or another action on the card. If the button opens an answer field,
type your answer and choose **Run**.
The pressed button shows the progress (for example **Retrying**), then the result (**✓ Retried**). If the row leaves view or the build machine sends a note or Undo, the shared message shows it. The card can still block again.

For a failed push, choose **Push now**, **Push anyway** or merge the open landing pull request.
**Always do this** saves `push-retry` so the Foreman can retry a safe push once per failed head.
For a shut dependency, you can close the waiting issue. If its `Depends on:` line names the shut issue,
you can also remove that dependency and release the waiting issue.
Conveyor waits for the removal to succeed before it sends the release.
If another card landed your change on main, choose **Shut card** to close the blocked card.
For a split part already on main, **Shut card** runs `shut <card> --done`, which lands the part with no commit so the parts that depend on it can start.
If a whole-feature review failed, follow the issue number to the parent issue. **Dismiss** hides that
failure at once and runs `conveyor.sh whole dismiss` so it stays hidden for every viewer and after a reload.
If the build machine refuses the dismiss, the row comes back with the reason.

**Custom instructions**

Choose **Custom…**, type up to 500 characters and choose **Run**. For a blocked card, **Run** sends your note privately
with `retry --notes -` and forces a build session. It posts on the issue only when you pass `--public` to `comment-retry`.
Blocked cards without an issue have no **Custom…** button.
For a question or decision, **Run** sends your text as the answer. Choose **Custom…** again to hide the field.
Keep your answer on one line. The Board accepts joined emoji and treats tabs and nonbreaking spaces as ordinary spaces.
For a question, you can type the option number. If you reload the page, the Board shows your unfinished decision answer.

When you answer a blocked card's question, the Board also answers the open Claude picker that asks it. The picker stays
open if a different card of the same Foreman group asked the same question, now or before. It also stays open if the
Board cannot read the questions of the other cards, for example when the build host does not answer. The Board then
saves your answer and shows the reason. Give your answer in the picker too.

When you record a decision with `decision.sh add`, use 1 to 500 printable characters on one line for the default
answer and each option. If an answer breaks a limit, the command names the limit and leaves the decision out of the ledger.
If a Claude picker recommends an answer that breaks a limit, the Board shows `none` as the default. You can type your answer.

**Safe Recommended batch bar**

The green bar counts safe actions across all tabs for the projects in **Show**. Conveyor skips items with a guardrail.
To review the whole batch, choose **All**. If the button reads **Run 3 Safe Recommended**, one click runs all three
actions, even if the current tab shows only one.
While the batch runs, the button counts answered actions (`Running M of N`) and lists each action with its state
(**Waiting**, **Running**, **Done**, **Failed**, or **Skipped**) and refusal reason.
If an action fails and the build machine did not take it, the button changes to **Try again** or **Try the N again**
and sends only the failed actions. An action that the build machine already took (including a `ruling NOT logged`
error) stays out of retries so the batch and row buttons cannot send it twice. Its failure reason stays visible.
The count drops when you send an action on a card. If the build machine refuses it, the count goes back up.
The bar disappears when no safe actions remain and no failure needs attention.

**Autopilot Log & Rulings drawer**

**Autopilot** shows whether it is on and how many items it handled today. When it is off and handled none, it shows no
count. Choose **Autopilot** to open the drawer.

- **Handled Today Without Asking** counts actions Autopilot took on its own today. The list shows
  recent actions with their local times, when available. Neither the count nor the list includes
  fixes you asked the Foreman to file. When the count is zero, the drawer reads
  “Nothing handled autonomously today.”
  Choose **Undo** to reverse a hold or release on one issue.
  When the change succeeds, that button reads **Undone** until you reload the page.
- Under **Standing-Yes Rules**, each rule explains what the Foreman or Conveyor can do without asking.
  Select or clear its checkbox to turn it on or off for the selected project. If the change fails,
  the checkbox returns to its previous setting.
- Under **Always Ask Me Keywords**, enter a word or phrase and choose **Add**.
  Choose **×** on a keyword to remove it from the project pack's `auto.reserved` list.
  Questions that mention a listed topic wait for your answer.
  Run `conveyor.sh auto reserved` to list the topics. Use `conveyor.sh auto reserved add <term>`
  or `conveyor.sh auto reserved remove <term>` to change the project's keywords.
  Choose the **Questions** tab to see open questions and decisions.
- **Recent Rulings Memory** shows the last 20 rulings.

When a card offers **Always do this**, choose it to save a standing rule for this project and open **Autopilot**. The card stays open.
Choose **Close**, press **Escape** or click outside the drawer to close it.

At 720 pixels wide or less, the dock fills the screen. Close it to change the project.
From 721 to 1100 pixels, the dock covers up to 440 pixels of the page, or 680 pixels for failed pushes and shut dependencies.
In **3D View** full screen, the dock is hidden. When you open **Plan**, the dock closes unless you load the page with `?tab=plan&dock=open`. `n` still shows and
hides it there. When you leave **Plan**, the dock stays closed at 720 pixels or less.
On wider screens it returns to the state it had before you opened **Plan**.

## Plan page

**Plan** opens on **1. Brief & Plans**, which holds the new-plan composer and the saved plans list. With several projects and **Show** at all projects, click the project name in the heading to switch projects. When **Show** filters the Board to one project, a project menu appears above the draft and changes only Plan.
To the right of **Start a Plan**, choose **New idea**, **Import spec** or **Load GitHub issue**.
The page names the project's own issue tracker. For a Jira project, the choice is **Load Jira issue**, the page shows
keys such as `ABC-12`, and links open Jira. If the tracker gives no issue list, the page shows the tracker's reason.
A filing stays in the tracker where it started. If you change the tracker before the filing ends, it can stop. Set the
tracker back to go on.
For a project with **Local Markdown** issues, only an admin can load the issue list. Only an admin can see a plan that
started from one of these issues, or a copy of it.
When you see all projects, use the project menu beside these buttons to choose where to start the plan.
If you have saved plans, click **Start a Plan** to fold or reopen the form.
The highlighted card shows which plan the steps open.

To the right of **Saved Plans**, choose **Active**, **Archived** or **Trash**.
The counts cover the whole project. Search by name, id,
description or issue number. The most recently changed plan comes first. When a search matches no plans,
**Clear search** clears the search box. When **Active** is empty while **Archived** or **Trash** holds plans,
the list shows **No active plans yet** and offers **View Archived** when archived plans exist. Empty **Archived**
and **Trash** lists show **No archived plans** and **Trash is empty**.

Each card shows the project beside the plan name. Below the name and description, you can see the CLI and model,
total spend and budget cap, stage (**Spec imported**, **Decisions 0/3**, **Decisions 3/3**, **Draft ready**, **Preflight passed**, **Filed**, **Running**, **Archived** or **Trash**) and time of the last change. The card also shows the issue number
and screenshot count when present. A plan with an attached spec also shows the spec's file name and size. A plan with no name shows the drafted plan heading, the first line of the brief, or **Plan** and the id.
Click **Open →** to read **2. Decisions** for free. **1. Brief & Plans** keeps your search and filter. On a phone or touch screen, a card's buttons are larger, and on a narrow screen they wrap onto more lines.
If the plan disappears, the Board takes you back to the list. Your unsent text stays with that plan.

On a plan card, click **Rename** to change the title or description. Enter 1 to 80 characters on one line for the title.
You can change the title and keep a long description, even one with 6,000 characters.
Click **Save changes** or **Cancel**. In an open plan, click **More**, then **Rename** and **Save name**.
Plans can share a name. The id, brief and review stay the same. Run **Preflight** again before you file.
From the command line, send the name without a final newline to `conveyor.sh plan rename <id> --rev <revision> -`.

In an open plan, click **More**, then **Move to…** to move the plan to another project on this Board.
Pick the target project and click **Move plan**. The plan keeps its id, messages and spend in the target project.
**Move to…** stays off when the plan has a filed issue, a run in progress, an unfinished filing, or no other project to move to, or when its project is no longer in the host file.
From the command line, run `conveyor.sh plan move <id> --to <project> --rev <revision>`.

After the planner replies, click **Duplicate** on a card to add a copy to **Active**. Wait for any run, review or filing to
finish first. In an open plan, click **More**, then **Duplicate**. Check the name and click **Duplicate** again.
The suggested name ends in ` (Copy)`. The copy keeps the conversation, picks, mockups, screenshots, description,
linked issue, planner and cap. It starts at $0. Drafts, reviews and issues filed from the plan stay with the original.
If the Board loses the reply from **Duplicate** on a card, it reads the plan list again and tells you to check **Saved plans** before duplicating again.
If it loses the reply from the open-plan **Duplicate** dialog, it reads the plan list again and keeps **Duplicate** and the name field off. It also tells you to check **Saved plans** before duplicating again.

**Archive** moves a plan to **Archived**. **Unarchive** returns it to **Active**. Both actions appear on plan cards and under **More** in an open plan.
**Delete** moves a plan to **Trash**. In an open plan, confirm with **Move to Trash**.
After you archive a plan, or delete a plan from its card, you have 5 seconds to click **Undo**.
In **Trash**, click **Restore** to return the plan to its previous list.
**Delete forever** opens a dialog that shows the plan name. If you confirm, the Board permanently deletes the plan, its saved drafts and its screenshots.
When **Trash** holds plans, a note reminds you that **Trash** does not auto-expire, and **Empty Trash** opens a confirmation dialog with the number of plans to delete permanently. Only admins can empty **Trash**.
Saved-plan buttons (**Rename**, **Duplicate**, **Move to…**, **Archive**, **Unarchive**, **Delete**, **Restore**, **Delete forever**, **Empty Trash**, **Edit limit**, and **Save draft**) show a ring and their action word while the request runs. When a dialog closes or a row leaves on success, the result, **Undo** (for **Archive** and **Delete**), and any server reply stay in the toast. On failure, the dialog stays open with your entered values and shows the reason beside the button.

Starting a plan does not change the issue tracker. Confirm before you file issues or update an existing issue. **Discard draft** stays off while the brief, imported files, steering notes, issue choice and screenshots are empty.
When you have text, imported files or screenshots in the draft, **Discard draft** asks you to confirm before clearing them. It keeps your **Planner** selection and loaded issues intact.
If the read fails, click **Retry list**.
If one automatic check times out or the host is busy, the Board marks the last list as stale.
You can still change plans. If the next check also fails, you can only read plans or click **Stop** until a check succeeds.
If the Board cannot refresh the list after a change, it blocks further changes at once. Only admins can change plans.

The four tabs at the top of **Plan** show the steps. Each tab has a count.

- **1. Brief & Plans** shows how many plans you have outside Trash.
- **2. Decisions** shows how many choices you made and how many there are.
- **3. Draft & Review** counts open findings in the latest review.
- **4. Preflight & File** counts the issues in the draft.

Open a step with its tab or add `#plan/brief`, `#plan/decisions`, `#plan/draft` or `#plan/file` to the Board address.
You need a selected plan for the last three tabs. The fourth tab stays off until you have a draft or filing record, unless a plan link opens it.

To link to one saved plan, use `/?repo=<repo>&plan=<id>#plan/<step>`, for example `/?repo=web-app&plan=0123456789ab#plan/decisions`.
`<repo>` is the project name, and `<id>` is the 12-character plan ID shown in the open plan's header. `<step>` is `brief`, `decisions`, `draft` or `file`.
The Board selects the project and opens the plan at that step after the plan list loads. `brief` selects the plan on **1. Brief & Plans**.
If the plan has no draft or filing record, a `file` link opens **4. Preflight & File** with its actions off. Draft the plan in **3. Draft & Review** first.
If you leave that step, its tab goes off, but your browser's Back button returns to it while the same plan is open.
If you pick another project before the list loads, the Board drops the link.
If the list cannot load, click **Retry list** and the link opens when the list loads.
After the link opens, the Board removes the plan ID from the address. To use the link again, open the original link.

If the link cannot open the plan, **1. Brief & Plans** shows an amber **Not opened** notice with the reason:

- `Plan <id> is in Trash — restore it to open.` Click **Trash** in the saved plans, restore the plan, then open it.
- `Plan <id> was not found in <repo>.` Check the project and the plan ID in the link.
- `The plan ID in this link is not valid.` Use the 12-character ID, with only digits and the lowercase letters `a` to `f`.
- `The project <repo> in this link is not on this Board.` Check the project name, or open the link on the Board that has the project.

To make a plan from a Markdown spec, choose **Import spec** and click **Choose .md spec file**. You can pick a `.md`, `.markdown` or `.txt` file.
You can also drop a `.md` or `.markdown` file anywhere on **1. Brief & Plans**. The Board then opens **Import spec** for you.
While the command palette is open, a dropped file or a pasted image does not change the draft. Close the palette first.
The file must be UTF-8 text. The drop area shows the size limit. If the Board refuses a file, it shows the reason there.

- **Plan title** starts with the first `#` heading of the spec, or with the file name when there is no such heading. You can change it. Enter 1 to 80 characters on one line.
- The preview under the title shows the spec as formatted Markdown.
- **+ Attach .html mockup** adds a starting mockup. You can also drop an `.html` file while **Import spec** is open. **Remove mockup** removes only the mockup.
- **Steering notes** tell the planner what to focus on. You can leave them empty.
- **Clear** removes the spec and the mockup. It keeps your steering notes and screenshots.

Images that you drop or paste are added as screenshots, except while the command palette is open.

- **Save to plans ($0)** saves the spec as a plan and opens it. No run starts, so the Board does not ask you to confirm. Your steering notes move to the open plan, ready for its first run. Reloading the page clears them.
- **Start planning →** is a paid run and asks you to confirm. The Board saves the plan, then the planner reads the spec and your notes and asks about the open choices.

If the first run cannot start, the message gives the ID of the saved plan. Open that plan to start it, so that you do not import the spec twice.
If the Board loses the reply, check **Saved Plans** before you try again.

A plan with an attached spec shows a **Source spec** card in **2. Decisions**, **3. Draft & Review** and **4. Preflight & File**.
The card gives the file name, the size, the first 8 characters of the file's SHA-256 hash and the newest mockup, if there is one.

- **Show preview** reads the spec and shows it as formatted Markdown. **Hide preview** folds it. If the read fails, the card shows the reason and **Retry**.
- **Download .md** saves the spec under its own file name.
- **Sync from file** reads the spec again from its source path. You see it only when the spec has a source path. Point to the button to see the path.
  The Board reads the file on the machine of the terminal session that the spec came from, and that session must still run. If it has ended, use **Update spec (.md)**.
- **Update spec (.md)** opens a dialog. Choose a `.md`, `.markdown` or `.txt` file, or drop one on the dialog, then click **Replace spec**. The file must be UTF-8 text. The dialog shows the size limit.

The dialog warns you when a new spec makes the saved draft outdated or the review stale.
If the plan changes while the dialog is open, **Replace spec** goes off. Click **Cancel** and open the dialog again.
A file you pick in the browser has no source path. After you replace the spec with a different text, **Sync from file** goes away.

**Sync from file** and **Update spec (.md)** are off in read-only mode, during a run and after filing starts. The preview and the download stay on.
They are also off when the Board's server cannot read its size limit for a spec. The card then shows the reason.
After a change, the Board reads the plans again and refreshes an open preview.
The card shows **Draft outdated** or **Review stale** when the draft or review no longer matches the plan.
If the spec is the reason, a banner above the card says so. When the draft is outdated, click **Re-draft plan & issues** in the banner to use the new spec.

A plan made with **Save to plans ($0)** or `conveyor.sh plan seed` has no run and no decisions at first. Its title row shows the revision and **Spec imported**. **2. Decisions** opens with the preview shown and two ways to continue.
You can type **Steering notes** first. The Board sends them with the run you choose.

- **Surface open decisions →** asks the planner for decisions only on the choices that the spec leaves open.
- **Draft plan & issues →** opens **3. Draft & Review** and drafts the plan and its issues without decisions.

Both are paid runs and ask you to confirm. If the plan has no planner yet, the run uses the **Planner** menus.

Click **3. Draft & Review** to read the saved draft, revise it or run an optional review. Click **Copy Markdown** to copy the saved plan Markdown, or **Download .md** to save it as a `.md` file. Both actions work in read-only mode and stay off until saved Markdown loads. Before filing starts, tell the planner what to change in **Revise**.
Click **Revise plan** or press Cmd+Enter or Ctrl+Enter. If a decision has an unsent customization note, confirm before the revision runs. The Board shows progress and opens the revised draft
when the planner finishes. When the plan has a saved mockup, **Saved Mockup** opens in **Design Mode (Pick)** inside a sandboxed preview frame (`sandbox="allow-scripts"` with no same-origin access and a closed Shadow DOM overlay).
Click **Interact** to scroll and use the mockup normally, or click **Design Mode (Pick)** to tap elements without navigating links or triggering buttons.
Selecting an element highlights its row in **Control Map & Notes**, and clicking a row highlights the element in the preview.
Script-drawn controls missing from the preview show **Not in preview** and still accept notes from their row.
Type a note and click **Pin note** to attach a numbered badge, or click **Remove** to delete it.
If you replace the mockup with a new version, notes from the earlier version stay visible and show a **Stale** chip with the old digest.
Click **Add N notes to Revise** to append each note as `M<line> <tag> "<label>"` into **Revise** without starting a revision run; review the text and click **Revise plan** when ready.
On narrow phone screens, use **Preview** and **Notes** to switch views while keeping the note editor pinned at the bottom.
To make the changes yourself, click **Edit draft**. The dialog shows a loading notice
while the Board reads the saved draft. Switch between **Write** and **Split preview** to see rendered Markdown beside the editor as you type. Click **Save draft** or press Cmd+Enter or Ctrl+Enter to save. Saving marks any prior review stale, and review remains optional.
Conveyor adds the plan items the planner assigns to each issue under **From the plan** if the body lacks them.
Conveyor saves the draft even if a filing check fails. **Draft & Review** lists the points to fix above the draft.
Click **Show more** to read a long point or open **Technical details** for the full check text.
For a plan item in no issue, click the issue that should include it or **Leave it out**.
For a bullet under **Not filed** that matches no item, click **Remove the bullet** or **Keep it as a note**.
These choices save the change without a model run. For other points, **Edit this issue** opens **Edit draft** at the issue.
When you save, the page stays at the points to fix.
For invalid item numbers, check the issue against the plan and click **Save draft**.
For points the planner can fix, click **Fix with the planner** for a paid turn.
The planner gets those points and only the issues they name.
Conveyor saves the changed issues and checks the draft again. The plan text and all other issues stay the same.
Each save updates the list. When it says **Ready to file**, open **4. Preflight & File** and click **Run preflight**. You can file only when all checks pass.

If Conveyor cannot read the answer as a plan, it shows the answer and keeps your last draft.
Click **Copy** to keep the text or **Ask the planner to send it again** to correct the format in a short paid turn.
For an older draft that failed a filing check, **Recover the draft** saves the answer without a paid run.
The button appears only if Conveyor can read the answer and no newer plan or batch would be lost.
**Re-draft** replaces the present draft. **Retry last turn** stays hidden for the saved draft.
If a chat, mockup, re-draft, resend or repair stops before the planner answers, click **Retry last turn**.
You can also retry a saved message if its run did not start.
If you changed a decision or fixed all the points that name an issue, retrying a repair replaces the draft with a new one.
You can still copy an earlier answer while you wait to retry.
**Save draft** and **Cancel** stay at the bottom as you scroll. If you changed the plan or an issue, Escape, **Cancel** and **Close** ask before discarding your edits.
Escape has no effect while the Board saves. If a save fails, your edits stay in the dialog and focus moves to **Copy my edits**.
Click **Copy my edits** to copy the plan and issues as JSON. Click **Load latest** and confirm to replace your edits with the saved draft.
On **1. Brief & Plans**, the short title below the tabs identifies the selected plan. In an open plan, click **Saved plans** to switch plans. A check mark shows each completed step.
Before you open a plan, the later steps target only an active plan: a running active plan first, else the first active plan.
After you open an active or archived plan, they keep it until you open another plan or delete it. Archiving that plan from its card on **1. Brief & Plans** also clears the target.
Use the **Planner** menus to pick a CLI, then a model and an effort. The choices depend on the previous menu.

The open plan header stays left-aligned across **2. Decisions**, **3. Draft & Review** and **4. Preflight & File**. It shows the plan title, a project chip before the plan id, actions, **Plan spend** and **Edit limit**. When an open plan's project is removed from the host file, the plan stays open read-only and the project chip shows its folder's project name followed by `(not on this Board)`. It adds a planner chip only when the plan's recorded CLI, model or effort differs from the **Planner** menus. The spend shows the cost so far (including the running planner turn's cost when known) and the cap. Point to **Plan spend** to see when the cap stops new paid runs and how to raise it. Click **Edit limit** on an idle plan to change its cost limit. Use the dollar field or the **+$5**, **+$10** and **+$25** buttons, then click **Save limit**. Both **Edit limit** and **Raise limit & continue** stay disabled while a run, review or filing is active or when the Board is read-only.

Choose **New idea** and write your **Brief**. When **Show** is set to **All projects** across multiple projects, choose a **Project** in the composer before you start a plan. The **Project** menu starts on **Choose a project**, and **Start planning →** stays off until you pick a project and write a brief (or pick an issue). When **Show** filters to one project, the composer has no **Project** menu and starts the plan in that project; **Start planning →** stays off until the plan brief has text. To start from an open issue, click **Load GitHub issue**.
Under **All projects**, choose a **Project** to see its saved plans and load its issues. Changing the project clears the selected issue and its notes.
When you switch projects in the heading or start a plan, **1. Brief & Plans** shows that project's saved plans.
If you open **2. Decisions** before you choose a project, **Project** shows the open plan's project when you return.
If you already chose a project, you keep that choice, the selected issue and your notes.
If you delete the open plan, the list tells you how to restore it from **Trash**. If the notice names another project, choose that project before you open **Trash**.
The list shows the open issue count and each open issue's number, labels and title. Search by number, title or label.
**Refresh issues** reads the open issues from the tracker again.
When the project changes to another issue tracker, the page clears the selected issue and reads the new list. If an issue came from the list of another tracker, **Refine** starts no plan and asks you to pick the issue again.
Pick an issue to read its formatted Markdown body in a scrollable box. **Load & refine issue →** changes to **Refine** with the issue number. Click **Clear** to remove the selection.
Enter any changes in **Refinement notes**, then click **Refine #3341 →** (for issue 3341) to open **2. Decisions**.
The plan brief or notes can have up to 20,000 characters including the source line.

On **1. Brief & Plans**, click **+ Attach image** to add a screenshot to the plan brief.
You can also drop screenshots or paste them anywhere on **1. Brief & Plans** with **⌘V** or **Ctrl+V**, except while the command palette is open.
You can attach up to eight PNG, JPEG or WebP images of up to 5 MiB each. Click a thumbnail to enlarge it.
Click **×** to remove it. **1. Brief & Plans** keeps the draft. **Discard draft** clears the plan brief and images after you confirm, and keeps your Planner choice and loaded issues.

The **Planner** menus use the builder's lists from the **Models** page.
For Claude and Codex, you must pick a listed model. If the saved model leaves the list, the seat shows
**Pick a model**. Choose a listed model before you start. The seat keeps its effort if the new model takes it.
If an Antigravity model ID ends with an effort suffix, such as `gemini-4-neon-high`, the seat uses that effort and locks the Effort menu.
The **Planner** seat runs the plan. On **1. Brief & Plans** and inside open plans, the seat shows the price of its model in dollars per 1M input and output
tokens, as **Model prices** on the Rules tab gives it, for example `$5 / $25 per 1M`. A model with no price shows
"No price (not listed)". A Claude planner uses the default login, or an account in the host file's `accounts`,
that the cards do not use. If the cards use each of them, the planner uses the default login, and the plan shows "This plan spends the same
Claude usage limit as the cards." under the planner. Then **Start planning →** is refused while the usage guard holds back
the cards. Through a Claude proxy, the planner uses the builder's account, and the plan shows no such line.

The build machine sets the spending cap. Late costs can exceed it.

Check the Planner and the screenshots. Click **Start planning →** (or press Cmd+Enter or Ctrl+Enter in the brief) to send the plan brief and images and start a paid run.
Each button that runs a model shows a cost cue: **Start planning →**, **Send note**, **Get 4 more options**, **Send choices**, **Send reply**, **Surface open decisions →**, **Draft plan →**, **Draft plan & issues**, **Draft plan & issues →**, **Re-draft plan & issues**, **Re-draft**, **Re-draft with N accepted findings**, **Draft again**, **Revise plan**, **Ask the planner to send it again**, **Retry last turn** and **Run optional review**. Buttons that draft, re-draft or revise a plan show **Paid run**. On other planner actions, the cue shows the plan's estimated run cost, such as `~$0.08`, when the plan has priced planner runs on the selected Planner seat. On **Run optional review**, it shows the build machine's estimated review cost for the selected reviewer seat when that seat has priced reviews. Otherwise the cue shows **Paid run**. Free actions show no cost cue.

The Board keeps **Start planning →** off while the plan brief is blank, and refuses a plan brief over the limit. The refusal tells you how many
characters to cut. When you clear the plan brief or leave it blank, the Board highlights the brief box and shows an error beside **Start planning →**. After a start, the plan brief is empty again, unless you changed it while the start was sent: then it keeps your text.
Until the Board reads the new plan, the workspace shows **Starting plan…** with a ring and a preview of the brief.
The Board opens **2. Decisions** when it reads the new plan. **1. Brief & Plans** returns to the list.
When spend reaches the cost limit, the bar shows **Cost limit reached** with spent versus limit. Click **Raise limit & continue** to open the cost limit dialog. It asks to raise the limit and continue, pre-fills a limit above current spend and offers **+$5**, **+$10** and **+$25** buttons. Enter a limit above current spend and confirm to save the new limit. If the refreshed plan still has an unanswered turn, the Board automatically resumes it on the selected **Planner** seat. **New plan** still opens the project's draft.
Status notices above the workspace match their tone: green for success, amber for warnings and red for errors. Click **Close** to dismiss a notice when no action is running. When an error notice appears off-screen, the Board scrolls it into view.

The running bar tells you what the run makes, when it started and how long it has run. The time
updates each second. For a live `start`, `chat`, `draft`, `mockup` or `review` run, the bar shows when it last wrote output,
the cost so far if known, and the latest activity with the read count.
Open **Activity** in the running bar to inspect recent activity while the run works.
For `start`, `chat`, `draft` and `mockup` runs, **Activity** lists start events, file reads or tool calls, saved artifacts and warnings.
For a `review` round, **Activity** lists the seat start rows (with lens or role), blind-safe phase or tool labels for reviewer seats, and the judge's phase, tool, status or reasoning lines when the judge runs. It omits planner events and reviewer prose.
Check **Notify when done** to opt into browser notifications when the browser grants permission. If browser notifications are unavailable or denied, the Board falls back to its own toast.
You can switch views while you wait. When a run finishes, the Board shows a completion toast with **Open** to jump straight to the plan, even from another tab or sub-view.
During a `start`, `chat`, `draft`, `mockup` or `review` run, `plan list` reports the current phase (`live.activity.phase`), read count (`live.activity.reads`) and up to 15 recent activity lines (`live.activity.recent`) in `live.activity`.
For a multi-seat review, `plan list` sums reads, chooses the most active phase and prefixes each recent line with the seat label (such as `[security]` or `[judge]`).
During a mockup run, `live.activity.files` lists the last five file paths from the root of the checkout.
`live.streams` tells you whether the planner can show a live preview.
With Claude Code, Antigravity or the Codex app-server, `plan list` gives the live preview in `live.preview` once the planner has
written the styles and started the page body. Conveyor discards the preview when the run ends.

If the planner stops before it answers, the bar says “the run's process is gone”.
Below the plan's spending cap, **Retry last turn** replaces **Stop** even if you have an earlier draft.
If the CLI still runs, Conveyor refuses the retry. Choose **Stop** to stop the CLI.
**Retry last turn** runs an unanswered turn again on the same plan. If you changed the **Planner** menus in the open plan, the retry uses that seat. You pay for the new run.
Click **Stop** beside the planner run or review round to end it. Both can run at the same time.
The Board sends **Stop** right away, even if it could not refresh the list. The host checks
the plan revision and the run or round number. A newer run or round keeps running.
You still pay for work already done. Only an admin can start, retry or stop a run.

The confirmation dialog opens in the center of the screen and keeps your place on the page.
Check the project, plan, revision, action and cost. To go back without sending the request,
choose **Cancel** or **Close**, press **Escape** or click outside the dialog.
Use **Confirm and run** for a paid run. The Board reads the
plans again before it sends the request. If the revision changed, check the plan and try again.
The build machine checks the revision on a retry or stop. A stop also names the run or round,
so it cannot stop a replacement. If the Board loses the reply, check the plan before you retry.

A small ring beside the status text marks a running plan. The ring stays still.
Each action button (start, review, stop, preflight, file, pick and decide) shows its own progress and result while the Board waits for a reply, and keeps factual replies in the shared message when the control disappears.
While you can see the Plan page, it reads the plan list again by itself. It reads the list every 2 seconds while a
plan, a review or a filing runs, and every 30 seconds when nothing runs. While a run is active, it also keeps checking
if you switch to another Board tab, or while the tab is hidden with **Notify when done** checked, so completion alerts can appear. It reads the list when a run ends, so
the state and a new decision show at once. When you go back to the page, it reads the list at once.

The Board waits up to 25 seconds for each Plan read. After a failed check, it tries again in 2 seconds,
then 4 seconds, then 8 seconds, then every 30 seconds. It returns to the usual interval as soon as a check succeeds.
If your session expires, the Board opens the login page.

The Board follows the log of the open plan. You can open another plan and send it a turn while the first
planner runs. When you return, the Board reads the log from where it stopped.

In **2. Decisions**, **Planner's reply** shows the latest written answer, even when the planner has no decisions for you.
Open **Earlier conversation** to read previous turns. For a draft retry, you see your changes without the filing instructions.
Type in **Reply to the planner** and click **Send reply**
or press Cmd+Enter or Ctrl+Enter. Click **Confirm and run** to start the paid turn.
If the host refuses the reply or the request fails, your text stays in the box.

Scroll the row of numbered questions and click a title to open it. A check mark means you picked an option.
If the planner gives a category, its label appears in gray below the question.
A decision shows **revisit** when a finding you accepted names it and its text has not changed since that review.
It does not count as decided.
When undecided questions have a recommended option, **Pick all recommended** appears in the header.
Click it to save each recommended option without changing decisions you already picked.

Each question has 2 to 8 cards, labeled **A** through **H** in order. Four cards form a 2 × 2 grid.
In a narrow window, the cards and each card's tradeoffs form one column. A card can show a visual preview, when the option works well and what to watch for.
The preview uses the Board’s light or dark theme and keeps the styles the planner supplied.
Cards with a supplied visual preview show a **Full size** button in the corner of the preview.
Click **Full size** to open the preview in a large modal without changing your pick. It stays available in read-only mode and while a run is active.
Use **Previous** and **Next** to see the other full-size previews for this decision. **Choose** saves the option on display when you can make a pick.
Choose **Close**, press `Esc`, or click outside the modal to close it and return focus to that card's **Full size** button.
If the planner supplies comparisons, the **How they compare** table shows one column per option.
The blue **Recommended** label marks the planner's suggestion. Only your pick has a green column.

To pick an option, click its card or its letter under **Quick pick** below the decision.
You can drag to highlight and copy text inside a card's description or tradeoffs without changing your pick.
You can also press `Alt+1` to `Alt+8`.
Press `ArrowLeft` or `ArrowRight` to step to the previous or next decision.
`Alt+1` to `Alt+8` use the same key positions on every keyboard layout.
These shortcuts do nothing while you type in a field or while a modal, dialog or drawer is open.
When you pick an option, the Board highlights the card and table column at once while it saves the pick, as
`conveyor.sh plan pick <id> <decision> <option> --rev <planRev>` does, and then reads the plans again. The card
shows **Chosen** and the table highlights the chosen column in bold. **Clear pick** removes the pick.
On narrow screens the buttons wrap to the next line. Use **1. Brief & Plans** above the sections to return to the list.
If the host refuses the pick, the highlight reverts and the bar shows the reason.
If a draft exists, changing a pick or typing a note marks the draft stale. If a review exists, it marks the review stale. A new plan with no draft or review shows no stale warning.

To change a decision, open **Customize** and type up to 800 characters in **Change this decision**. Click **Send note** (or press Cmd+Enter or Ctrl+Enter) and confirm to start a paid run. **Send note** works with or without a chosen option.
**Get 4 more options** asks the planner for four more visual options after you confirm, up to eight in all.
Point to the button to see the paid-run notice and the mean cost of the plan's runs so far when a run has a price.
Click **← Previous** to return to the previous question. It stays disabled on the first question.
Click **Next decision →** to open the next question. It uses neutral styling until the current decision has a pick, then turns green. **View plan →** opens **3. Draft & Review** without starting a draft. When an idle plan has all picks saved, no draft and budget left, the button says **Draft plan →**. Click it to open **3. Draft & Review** and confirm the first draft.

Picks and unsent notes cost nothing. Below the options, **Send choices** explains that it sends all saved picks and notes to the planner for follow-up questions before drafting.
When all decisions have a pick, **Send choices** asks you to confirm that paid message. If the Board cannot read the plans after a pick, wait for a
successful read before you send.

The chat keeps HTML declarations as text and leaves missing cells in a table row empty.
The planner gives each decision as a decision block in its answer.
When the turn ends, the engine saves each accepted block as a decision of the plan
(`conveyor.sh plan step`), and the next read of the plans shows it here. The engine does not save a block that is
unclosed, too long, not of the correct form, or over the turn or plan limit. It also skips a block whose ID matches
another saved decision's file name in any letter case.
If the Board cannot read a decision, it tells you how many it left out. It also disables **Send choices** and notes the unreadable decisions beside the button.

To start the first draft, click **Draft plan →** after you save all picks. You can also open **3. Draft & Review** and click **Draft plan & issues**.

The planner opens the draft with 3 to 5 sentences in plain English. They explain the problem, who it affects
and what changes. Look in `## Design` for file paths and code. Each open guess has its own line,
`Assumed: <reading>: <why>`. Product choices stay in decisions.

Use `## Out of scope` only when you want to rule something out. Give each exclusion one bullet.
Copy it word for word under the same heading in the issue so the reviewer can check it.
Filing checks the bullets and ignores the opening paragraph and plain `Assumed:` lines.

To replace a draft, click **Re-draft plan & issues** if it is out of date or **Re-draft** if it is current.
The banner above the draft counts accepted findings that no saved draft includes yet.
Click **Re-draft plan** to include all of them, even those from earlier reviews.
You can chat or update a mockup first. If the draft fails, the next draft gets those findings again.
Each of those draft and re-draft buttons asks you to confirm before it runs. The confirmation shows the Planner CLI, model, effort and plan spend against the cap. If you changed the **Planner** menus in the open plan, the draft uses that seat.
After a failed draft, **Draft plan & issues** uses the selected Planner seat. It asks for a format correction
if the answer is unreadable and you have not saved an edit since. After an edit it requests a new draft.
If the planner gave no answer to a draft request, it resumes that request.
If a draft already exists, **Re-draft plan & issues** and **Re-draft** do the same.
While a non-draft turn has no answer, those draft buttons stay off with "Retry the unanswered turn first."
If a message failed to start a run after a draft finished, click **Retry last turn** before you draft again.
If a decision has an unsent customization note, the confirmation warns you, and **Revise plan** asks you to confirm too. Cancel and use **Customize** then **Send note** or **Send choices** in **Decisions** first to send it.
While a draft runs, the running bar reports that the planner is drafting the plan and issues, and **Implementation tasks** shows that the draft is running.
The draft shows your attached screenshots, settled decisions and numbered tasks.
Click any row under **Settled decisions** to open that decision directly in **Decisions**.
Each task shows its title, any labels from `Labels:` as pills, and a summary.
The summary uses `Benefit:`, then the first prose line under `## Cause` or `## What to build`, then any other prose line or `Guards:`.
In Plan Markdown, headings, blockquotes, strikethrough, task-list checkboxes and scrollable tables render as formatted text. `__` inside paths or filenames such as `__tests__` or `__init__.py` stays literal text, and inline code and fenced blocks render in upright monospace. Task summaries format bold, italic, strikethrough and inline code too.
The start message disappears when the run ends. If the run fails, the Board shows the error.
**Attached reference screenshots** appears only if you attached images. Click a screenshot to enlarge it.
If the plan has a linked issue, click **Update GitHub issue** (the button names your tracker and the issue). Check the project and issue, then click **Confirm action**
to replace the issue body with the decisions and draft. The button is off when the linked issue is on GitHub but the project
now uses another tracker. Point to it to read why.

**Review with another model** stays disabled with a tooltip until a current draft exists and no run is active, unless
the plan already has a review round. For a second opinion, click **Review with another model**. The review drawer
slides over **3. Draft & Review**.
Before the first review, a dashed box shows where the findings will appear.
Choose a CLI, model and effort. If an Antigravity model ID ends with an effort suffix, the drawer uses that effort and locks the Effort menu. The drawer shows the selected model's price in dollars per 1M input and output
tokens, or "No price (not listed)". Click **Run optional review**.
The drawer stays open to show progress and findings. The start message clears when the Board sees that round
or a later one for the same plan.
Below the document title, you can see who is reviewing the plan, check the elapsed time or click **Stop review**.
When the round ends as **done**, the document and the review button show the total number of findings and how many are still open.
The drawer shows how many reviewers answered and why each failed or skipped seat gave no answer.
If no reviewer answers, the round is marked **failed**. The drawer shows how many open P0 findings from the
last completed round still block filing.
The document shows a reason for a failed or stopped round only if Conveyor recorded one for the round itself.
**Stale** means you need a new review. A decision, note, mockup or accepted finding makes the last review stale. An edit or a new draft that changes the saved plan or issue batch also makes it stale.
Click **Open review** to see the findings or try again.
Findings appear in order from P0 to P3. **P0 · Blocker** and **P1 · High** are red. P2 is amber and P3 is muted. Finding details use formatted Markdown.
Hover over a finding or press Tab to focus a control in it. The Board highlights the tasks it quotes. Follow a task link to close the drawer and move to that task.

**Dismiss** records a decline with the reason "Dismissed in Plan". **Accept finding** records your acceptance and
marks the finding **Accepted**. Accepting a finding marks the round stale, but the other open findings keep their
checkboxes, **Accept finding** and **Dismiss** buttons until you change the plan, a decision, a mockup or a note.
The drawer keeps its scroll position after an accept. Click **Reopen** on an accepted, dismissed or deferred
finding to take back your decision while the round still takes changes. If you clear an unsent decision note,
the finding controls return unless another change still blocks them. If you clear a note while **Send note** waits
for a reply, the review still becomes stale when the planner takes the note.

Each open finding has a checkbox before its title. A bar stays at the top of the drawer while the findings scroll,
with **Select all** (half-checked when only some are selected), the `<n> of <open> selected` count,
**Accept selected (<n>)** (disabled at 0 selected) and **Accept all <open> open**. Both buttons send one request with
no confirmation, and stay disabled while the request runs. Your selection lasts for that plan and round while the Plan
page is open, across redraws, closing the drawer and plan list refreshes; decided findings leave the selection. If the
host refuses the request, your selection stays and the drawer shows the error text. The bar is hidden when no finding
is open or when the round takes no decision (running, stopped, failed, stale from a plan change, already decided or
unread).

Click **Close** or click outside the drawer to return to the draft. You can still close the drawer if the Board
cannot confirm write access after a refresh. Once you accept at least one finding in a finished round, a sticky bar shows
at the top of the findings. It holds **Re-draft with 1 accepted finding** (or **Re-draft with N accepted findings**) and
the planner's cost cue. If other findings are still open, the bar tells you how many and keeps the button enabled.
Click it to close the drawer and open the draft confirmation dialog. Confirming starts the draft run with the accepted
findings. The button stays disabled and shows the reason beside it when the plan is busy, has an active run, started
filing, or reached its cap. The bar hides after the plan, a decision, or a mockup changes. Run the review again before
you decide on another finding.

For one standalone issue, the Board shows **Issue 1**. Click **File 1 held issue**.
For a batch, the first card shows **@1 · Parent**. The children start at **@2 · Child**. Point to a label to see how a `Depends on:` line refers to it when the batch uses those references.
Click **File N held issues** for that batch.
Beside the held filing button, at the end of the action row, the unfilled button **File and queue 1 issue** (or **File and queue N issues**, counting the parent) creates the issues and releases them so Conveyor builds them when a slot is free.
For a parent with children, the parent stays held as **Held as the parent** and each child with a live benefit is released as **Queued**.
While filing runs, both buttons are disabled. If you do not have permission to release an issue, the queue button is disabled with the reason.
A plan that is already filed shows no queue button; release its held issues from **Queue**.
Point to the filing button, the queue button, the revision chip or an issue badge (**Held once created**, **Queued**, **Held as the parent**, **No visible change (as the issue says)**, **No approval needed**, **Visible change not stated**, **Mockup attached**) to read what each means.
Once released, the receipt line says **queued** and names any issue left held for no live benefit.
Each issue card has one **Issue body (as filed)** disclosure that shows formatted Markdown.
A second **Draft source Markdown (differs from filed body)** disclosure appears only when the saved draft differs from the filed body beyond whitespace and the `Plan:` footer.
When a stopped filing journal shows an ambiguous issue body to check in the tracker, that body also renders as formatted Markdown.
**Mockup controls** shows the **Mockup control map** when the plan has a mockup, UI issues or a mockup refusal. When a mockup has no interactive controls, it states that none were detected.

Click **4. Preflight & File** or **Go to Preflight & File →** to move focus to **Issues**. Return to **3. Draft & Review** to read or revise the draft.
The bar stays in view as you scroll through the issues. It shows the preflight result, **Run preflight**, the filing buttons and why a button is disabled.
If the decisions or mockup changed, the bar shows **Plan · outdated** and **Re-draft plan & issues** in place of the filing buttons.
Conveyor runs preflight unless the current plan and review have already passed.
While preflight runs, the button shows **Checking** with a ring.
When preflight passes, the button turns green as **✓ Preflight passed** and shows a short summary of the issue count, benefit check, visible-change approval state and held-on-create state.
If you can edit the draft, click **Edit issue** on an issue card to open the draft at that issue.
If preflight names an issue you can edit, click **Edit issue N** in the bar. Save your changes and click **Run preflight**.
Neither step costs money. **Draft again** runs the planner and costs money.
Both filing buttons stay off until you click **Approve wording** for each visible change. If the wording changes, approve it again. Focus moves to the next issue that needs approval. Each approved issue keeps its wording in a green box marked **Approved ✓**.
The Board announces how many approvals remain. After the last approval, focus moves to **File N held issues**.
If you cannot file yet, focus moves to the filing bar.
Check the project and the issue count before you confirm filing. To check the batch alone, click **Run preflight**.
**File N held issues** keeps the issues on hold until you release them in Queue. **File and queue N issues** releases each eligible issue after filing.
The bar shows the current issue and elapsed time, for example **Filing 2 of 3 · 0m 12s**.
If you open the plan during filing, the timer starts when the Board first sees the run.
When filing ends, check the **Filing receipt**. Links to the issues and **Open Queue →** replace the buttons.
If filing stops, check the receipts and click **Continue filing**.
If an issue has no link and the Board asks you to check the tracker, look for it there first.

## Control Tower views and controls

With **Show** at all projects, click the project name in the heading of a view that works on one project. Pick a project to show
it in those panels. The rest of the page still shows every project. **Filter whole Board to** sets **Show** to that
project.

The alert strip under the top strip shows while the machine is paused, while the all-projects daily dollar limit holds
the picks, after the page reads its data with no live feed (**Polling**) for about 4 seconds or when it has a feed
fault, after a restart of the feed, and when a new version waits for a reload. It also shows a Conveyor update row when an update is scheduled,
available (in **Notify only** mode), draining, applying, blocked, or pinned. Everyone sees the read-only view actions
for that state: **What's new**, **Details**, **View progress**, **View details**, or **Versions & Rollback**. Admins
also get the action buttons for that state: **Drain & update** (or **Update now**), **Cancel**, **Sync Board**,
**Retry**, **Unpin & resume**, and **Hide**. **Hide** hides the row for this visit only, and you can reopen updates
from Machine Pulse. Members see no mutating buttons (including **Hide**) and see an **Admin only** chip in every state
except applying, where everyone sees only **View progress**.

Where a panel shows a count as a count tile, the number comes first, in bold, then its word, such as **12** open. A
failed count has a red number, a warning an amber one, and a good one a green one. Only the number takes the color.
A count of 0 is dim. A row of tiles goes on to the next line when the window is narrow, and each tile shows whole.
Where a panel shows a measure, its label is over its value, such as Wall time over 4 min. A measure of a part of a
whole, such as 7 of 12 test files, also shows a small bar of that share after its value. In these parts, an issue or
a card shows as a link chip, and a file, a test, a rule, a lane or a commit shows as code.

### On the Belt

**On the Belt** opens at **List**. The top row shows the loop state and the latest pick time among the cards
in view. Each square in **Active slots** is one slot up to the **Cards at once** limit. The line below shows
how many slots each project uses. **Today spend** shows the cost, how many cards landed today and how many
are active now. **LLM / CLI quotas** shows each weekly percentage or marks a 5-hour reading with **5h**.

**LLM & CLI Usage Limits** shows one card for each account. When projects share a Claude account, the card names
all the projects in view that use it. Each bar shows the share used for the week or the 5-hour window.
A guard mark stays on the bar even when the reading is missing. A reading of zero counts. Rows appear in Claude,
Codex, Antigravity order whenever a seat uses a CLI or it has a reading. Antigravity shows **Antigravity: Gemini Models**
and adds **Antigravity: Claude and GPT models** when a seat uses such a model or some of it is used; when its read fails
with no cached reading it shows **Not read**. OpenCode keeps one card that names the projects using it and shows
**This CLI gives no limits** in place of the bars.
**Not reported** means the Board has no reading from a CLI that reports limits.
If you set no weekly API cap and the Board priced every request, the API card shows **No cap set**.
The **LLM / CLI quotas** tile counts that reading.
A mark shows where the guard pauses picks. If the projects have different guards, the mark shows the lowest one.
Reset times and step times use your time zone and the clock you chose in **Preferences**.
Claude readings are for the accounts the cards use. Codex and the weekly API cap show readings from the Board
machine. Use **Guard limits** to open Rules or **Quota health** to check the readings.

Below the limits, switch between **List** and **Stages** or use **Timed pause…** to pause picks for a set time.
Cards in progress can finish. Press **?** for help. Open **Step models** in **List** to see the model, effort
and cost of each recorded step. **Stages** shows these chips on each card.

- **List** shows the project, issue, lane and step above the title. Below it are the model and effort, time in
  the current step, overall time, cost and step chips. Point to the time chip for the start time. Click **now:**
  for live activity. In windows 700 pixels wide or narrower, the buttons sit below the step chips.
  In wider windows, they sit on the right. **Inspect** opens the Card Inspector. **Stop & keep** stops the card
  on the second press and keeps its work. To discard that work, open **Inspect**, select the last tab and press
  **Start over** twice under the seats. Each running card appears once in the list, and extra rows for the same
  card clear on the next refresh. With no card, the list says "The belt is empty".
- A card's steps in **List** end at **Land**. One push takes all the landings that wait for that project.
  The push has its own row and does not add to the count of cards building. Open **In this push** or
  **Waiting for the next push** to see each landing's time, name, title and cost. Both lists start open.
  A fix for a red main shows as **Fixed main** with the commit after it lands.
- **Next push** shows how many landings wait, when the oldest landed and when the project's rule starts the push.
  A scheduled start uses your Board time zone and the **Time** setting in Preferences.
  Press **Push now** twice to start it. During a push, the row shows the commit, start time, test progress and
  failed file count. If the push fails, the row shows the first failure, the fix card and what happens next.
  **Open Push & Checks** opens that project's checks.
- **Stages** shows a column for each step: Build, Review, Fix, Test, Land and Push. A card is in the column of its
  step in work. It shows its time in the step, its cost and tokens, its model and effort, and **now:**. Click a card
  or its **Inspect** to open its Card Inspector. A column with no card says "Idle".
- The **Push** column has a box for each project that **Show** picks. Its heading counts the landed commits that are
  not pushed. A box shows "N unpushed" with each card and its commit, or "All pushed" with the time of the last push,
  for example "Last push 38 min ago". With no push recorded, it says "No push recorded". It also shows the state of
  the full test suite, the open Landing PR and the check run. Click the box, or its **Push & Checks**, to open that
  view for the project of the box.

In Pulse, **Worker activity** shows the step and what the worker does now, such as
**Fix 1 · Searching the code for "Depends on"**. Click the row to read the full action in code type.
You can also point at the row to see it. The time on the right shows how long the action has run.
After five minutes without output, a warning shows how long the worker has been silent.
At the next step, **Starting** takes the place of the old action. Before its tests run, Test shows **running product checks**,
**running project checks** or **running test selection**. Test shows progress when counts are available.

Click **now:** on a card or in the Card Inspector to open **Live Activity**. **Session Pulse** shows what the card
does now, the model replies and the time since the last output. A terminal box shows the raw command or action.
**Open Card Inspector** takes you to that card.

**Inspect** opens the **Card Inspector** of the card at the right of the page. Its head shows the card's project,
issue, lane, step and chips, and its title. For a card on the belt, the head also shows the step line and the live
line in full. The step line shows what the card waits on, for example "Waiting on #12 (landing)", and "Review 3
passed". For a card that went back to Build, it shows **Back to Build** and the reason. The live line shows the time
in the step, **now:** and what the card does, its model replies, "Push failed" and the reason, and the time since
its last output. The Card Inspector has five tabs. The arrow keys move between the tabs.

- **Steps & Timeline**: the steps of the card and every recorded step. A test step shows its wait and its run, for
  example "wait 40 s · run 1 min". A lint step has a fold for each lint command. A failed test step has a fold for
  each failing test file, with "Timed out" for a file its time limit stopped, and each case with its **Expected** and
  **Got** values. When Conveyor retries the card, the Inspector moves to the new attempt. An earlier attempt that
  you opened stays open. Under **Review** or **Judge**, click **All**, a level from **P0** to **P3**, or a Judge
  chip to read the matching findings. Each finding shows the reviewer's proof, the judge's decision and the result
  of the fix. Open **Reviewed lines** to see the code. **Open in Reviews tab** keeps the round and filter you chose.
- **Reviews (N)**: a block for each finished review. When a review has judge chips, a line above the blocks says
  "The judge decides which review findings the builder must fix." The first row of a block shows the review
  and one red chip for the findings that came back after their fix rounds. The severity filters follow. Its **Judge** row has four chips:
  **Accepted**, **Declined**, **Outside** and **Self-heals**, each with its count, a zero too. Press a chip with a
  count to see those findings under the row: each one with its severity, its file and line (or the file alone), the reviewer's text and
  the judge's reason. An outside finding names its follow-up when it is filed: an issue as a link, a card by its id. A self-heals finding links to the
  Self-heals list. Press the chip again to close the list. A review shows one list at a time. A chip with 0 is dim
  and does not open. If the Board does not keep the findings of a review, the list says so. The open lists stay while
  the Card Inspector shows the card, and close when you close it. **Fix loop ended** is the last line of the review.
  Open the review's line to see its findings. The **Fix** row of a finding says what came of its fix: the fix holds, it came back, it
  is not fixed, it is outside the change, it went to the self-heals or docs list, it waits for the next review, or
  none because the judge declined it. When a finding names a file and line, open **Reviewed lines** to see the lines
  that the review read. A finding that names a file alone has no **Reviewed lines**.
- **Diff**: shows the card's patch when you open the tab. It shows a source badge (**Live worktree**, **Kept patch**,
  **Landed commit**, or **No diff**), a file-change summary with total `+added / -removed` counts and each changed
  file, the patch SHA chip, and a **Copy diff** button. When the patch is larger than the size limit, a notice says
  that the diff is truncated, gives the total size, and marks the truncated region so you cannot annotate omitted
  lines. Untracked files carry an untracked label (cannot annotate) and have no note buttons. Click **Diff**,
  **Screenshots**, or **Brief preview** to switch views beside the **Review Notes** tray. Click a diff line to start a
  note on its old or new line number, or click a second line in the same hunk to select a contiguous range. Use
  **Clear range** to cancel the selection, **Edit** or **Remove** to change a note in the tray, and the custom note
  box for feedback that is not about one line. Unsent notes stay in memory per project, card, and full patch SHA while
  the page refreshes. **Brief preview** shows the exact quoted text that Conveyor gives the next build session.
  **Request changes · Retry (N)** sends the batch privately to `POST /api/cards/<card>/feedback`. Public issue
  commenting stays unchecked by default and is disabled for cards with no GitHub issue. If the kept patch changed
  (`409`), the tray keeps all draft notes and shows a stale-patch banner with **Reload diff**. If **Reload diff**
  loads a newer patch, the tray shows the earlier patch's notes so you can copy them as custom notes or discard them.
  The open tab reads the patch again when the card starts a step, repeats a step, lands or leaves the belt.
- **Done when (met/items)**: the card's last Done-when check, open to show each item. If you close it, it stays
  closed while the Card Inspector shows this card. On the Board's card rows the check stays closed until you open it.
- The last tab, of the seats and the card's buttons: the builder, the reviewer and the judge of the card, with the
  Judge's reason for each seat and "Clamped:" when a limit changed the Judge's choice. Notes show the weekly limit
  guard and any Shadow pick on an older card. **Pick for me** asks the judge for the seats. **Apply**
  sets them with one click. The card's buttons, such as **Stop, keep work**, are under the seats. Each acts on the
  second click. When the card leaves the belt, the Card Inspector says so and shows no buttons.

These two tabs also work for a card of a project that the Board does not steer. **Pick for me**, **Settings** and
**Apply** then act on the card's own project, and the Board keeps the project it steers. When the page does not have
the data of that project yet, it gets the data, and the two tabs say "Reading the Board data of" and the project.
When the data does not come, they say why.

## Needs you

Through `POST /control`, you can retry a card from scratch, raise an issue's dollar limit ($1 to $10,000) and retry it,
or retry without a decision. With `comment-retry`, the Board sends your note privately to the next builder with
`retry --notes -` and forces a build session. Pass `--public` to also post your note on the issue first.
If that comment fails, the card stays put. A `comment-retry` note can have up to 2,500 characters across multiple
lines. A written decision can have up to 500 characters on one line.
A number alone selects an option. Send it with `--asked` and the time of the question.
You can also shut a card, skip its tests to land or fix it, or switch a standing rule on or off.
Give `undo-auto` the ID of a ruling such as `release 42` to hold that issue again. For `hold 42`, it releases the issue.
The Board records each successful action in the Foreman's ruling log, `foreman/rulings.jsonl` in the state folder.
When auto sends picker answers to the build host, the Board's action records stay on your machine.
`decision.sh rulings` reads picker answers from that log. The Board's digest checks the log of each project
with a ledger. It reads a shared Foreman log once and lists any logs it could not read.

- **A card whose title is a finding.** When a card's title is a review finding, such as `[P1] lib/claim.sh:99 A claim
  is lost.`, the card shows the level (P0 to P3) as a chip, then the finding's ID (E1, E2 and so on) as a chip when the
  title has one, then the sentence, then the file and line as code. This
  is the same in each list of cards and on the Board.
- **Issues from others.** A held issue that a collaborator or someone outside the project opened waits for your yes.
  Needs you shows one line for each project, such as "2 issues from collaborators wait for your yes", with **Read
  them** and **Later**. The top band's Needs you count includes the line. **Read them** shows one issue at a time,
  with who opened it and its priority. **Queue #N** queues only that issue (`conveyor.sh control release N`) and goes
  to the next one. When a label also holds the issue, the release does not queue it, and the line under the buttons
  names the label. When Needs you no longer lists the issue, the line says that the Board cannot tell if a label
  holds it. **Next** goes to the next one and queues nothing. **Stop** ends the walk-through, and so does a
  change of **Show**, on any tab or with Back and Forward. **Later** hides the line until the issues that wait change.
- **A snapshot that is behind.** When a project's card records changed after its last snapshot was made, Needs you
  and On the belt each show "As of <time>, the belt has changed since." under what they show. Needs you then lists
  the cards that the card records hold blocked or waiting for your yes now, and On the belt counts the cards that the
  loop builds now (none when the loop does not run). When **Show** is set to that project, its row in **Projects and
  Foremen** on System shows the same count in its "cards building now" as On the belt.
- **A blocked card.** The Foreman gets each blocked card first, for 10 minutes. Needs you then shows the card in one
  of these groups:

  | Group | What it means | In the count |
  | --- | --- | --- |
  | **Questions from the Foreman** | The Foreman needs your answer. | Yes, under **Questions** |
  | **Blocked, no answer from the Foreman** | No Foreman runs, or it did not respond in 10 minutes. | Yes, under **Blocked** |
  | **Answered** | You answered, and Conveyor did the step. The item leaves the list after 1 hour. | No |
  | **Foreman has it** | The Foreman reads the findings, or works on the card. | No |

- **A question from the Foreman.** The item shows **What it does**, **What is wrong**, the question and two to four
  answers. The **Recommended** answer is first. One click sends an answer, and Conveyor does the full step in about a
  minute. To say something else, use **Or type your own answer** and **Send**: your words go to the Foreman, also
  when they are the same as the text of an answer. The answers
  are off until the build machine replies. If it refuses, the item says why and you can answer again. It refuses when
  the card has a newer question, has an answer already or is not blocked now. If the step of your answer fails, the
  question comes back with the reason. Under **Answered**, "Limit added to the card" or "Requirement added to the card" means
  that the next build gets the instruction of your answer. The line says "Instruction added to the card" when the
  Foreman did not say which of the two it is. "Question closed in the Foreman session too" means that the
  session no longer asks. "Question closed" alone means that the session did not report this: if it still asks, answer
  there too. That answer does not change the first one. A question that came with no answers is not in this group. It is a blocked card,
  which shows "Waits for your answer:", the question, the block reason and **Open the Foreman**.
- **The way to the Foreman.** A card with no question has one main button. **Start the Foreman on this card** opens
  [Terminal](#standalone-terminals) with the Foreman, your CLI for it and the card chosen. When you start the session, its first
  task is that card. When a Foreman runs, the button is **Open the Foreman** and opens its session. When that session
  is in a terminal outside the Board, the page cannot show it. It says so, names the card and changes nothing. Go to that
  terminal, or use **Take over** in the session rail to move the Foreman here. The message closes when the Foreman moves here or stops. A card from a Conveyor version that does not say who has the card shows **Blocked**, the block reason and
  **Start the Foreman on this card**.
- **Why it blocked.** Open this fold to read why the card failed, in one sentence (a card its tests stopped
  shows a red **Tests failed** chip, the count of failed tests, the count of fix rounds, and the first 3 test names as
  code, with an **N more** button that shows the other names in the line). Then it shows the first finding of its
  review, the first failed test file with its first failure line, or, when a run of the project's checks failed before
  any test ran, the output of those checks. The other findings and
  their full proof, the card's output, the step where it failed, its track, every step and its
  reviews come after them. It stays open or closed as you left it when the Board reads Conveyor again. The step where it failed shows as a red chip, such as
  **Failed at Test**, then **Step** (such as "4 of 6", with a bar) and, when Conveyor knows how long the step ran, **Ran for**.
  When a block needs you first, the fold says what to do, then "Then press Retry.". For example: sign in again on the
  build machine, install a tool that is missing, set a model the account can run, make the project's dependencies reach
  the card, finish or release an issue that it depends on, answer a decision or an approval, or add a missing model
  price.
- **More.** This fold of a blocked card with no question has **Retry** and **Stop this card**. It starts open when no
  Foreman runs or the Foreman did not respond, and closed for other cards. Where the card permits it, it also has **Land it**, a retry with a higher dollar limit, **Retry fresh**, **Fix**, **Hold**, **Change Done-when**, and, on a card with a
  GitHub issue, **Custom…**. It also shows the card's models and Done-when items.
- **Cards already on main, and failed pushes.** A card whose work is already on main keeps **Shut card** (with
  `--done` for a split part). A failed push keeps its push actions, and shows its failed files in **Why it blocked**
  while the Foreman has it. When nothing else waits, the dock shows **Nothing needs you** above **Foreman has it** and
  **Answered**. **Blocked** stays openable so you can view the cards that the Foreman has.
- **Push.** A failed push and its blocked fix share one row. It lists the failed files, the last failure
  line saved for each, why the fix stopped and how many landings wait. **Open the log** shows the output.
  **Retry the fix** (R) keeps the work. **Start the fix over** (F) drops it. **Ask the Foreman** (A)
  sends the request to the project's Foreman. **With the Foreman since** gives the time. The count leaves
  that row out on each device while the request waits or the Foreman works. A work note also takes
  the row out of the count. A question from the Foreman puts it back until the Foreman replaces or
  clears it, even if you ask again. With no question open, asking again updates the time to that of
  your new request. You can still retry or start over.
  If the fix needs your approval, use **Approve** or **Decline** on its approval row.
  When a fix is queued or runs, follow it in **Push & Checks**.
- **A push that fails while Conveyor tries again.** When nothing else needs you, a line under the check mark shows
  the green chip **Nothing needs you**, a tile with the count of pushes that fail and are tried again, and, when a fix
  card for one is on the belt, **Fix card** with the issue of each fix card as a link and the chip **on the belt**.
  Only the first three fix cards show. When there are more, a button such as **2 more** shows the others in its place.
  If a check stops a push, the Board tracks the fix even when the change landed more than 30 days ago.
  When the fix card of a push that fails a check has landed, the blocked card shows the check as code with the chip
  **on main**.
- **The whole test fails on main.** The row shows a tile with the count of failing cases, then the first three
  cases as code. When there are more, a button such as **4 more** shows the others in its place.
- **A card that asks you.** When a card's build session asks you a decision
  ([A decision the build asks you](cards.md#a-decision-the-build-asks-you)), the card shows under **Cards that ask
  you** with its question and one button for each option, in order. Until you answer, its track on the belt reads
  `waiting for your decision`, and no step shows as running. A click on an option runs `conveyor.sh decide
  <card id> <option number> --asked <time>`, with the time of the question that the row shows: the build session goes
  on with that option. When the card's dollar limit is spent, the answer blocks the card instead. The row then goes
  gray, and the Board shows which at its next read of Conveyor: the card leaves Needs you, or shows there as blocked. When
  the build machine refuses the answer, the buttons come back and the line under them says why. It refuses when the
  card has an answer already, or when the card does not wait on that question now: it asks another one, or it is shut
  or blocked.
- **An open decision.** An open decision in a project's ledger shows its question, one button for each option, a
  field and **Answer**. The button of the option that the decision proposes as its default has a **Default** chip.
  A button shows each space of its option: the spaces in a code span stay in it, and a space at the start or end of
  the option shows as ␣.
- **Retry and Stop this card.** **Retry** (`conveyor.sh retry`) starts the card again with the same instructions. A new
  session gets what stopped the card, and builds on the kept work when there is some. The card can stop on the same finding.
  **Stop this card** (`conveyor.sh shut`) keeps the work, and Conveyor does not build the card again until you retry it. Each asks once.
- **Land it** (`l`) sits beside **Retry** under **More** when Conveyor kept the patch and its review. Click twice to land the
  patch and release the open findings as follow-ups, for example when a fix did not hold.
  Conveyor runs the Test step. If a test fails, the card stays blocked and the row tells you why.
- **Hold.** Each blocked card of an issue has a **Hold** button under **More** (`conveyor.sh unblock <issue> --hold`). One click
  holds the issue and takes the card off the belt and out of Needs you. Conveyor keeps the card's work. **Undo**
  releases the issue. A released issue is built in its turn, from the kept work. A main-red fix card has no issue,
  so it has no Hold button.
- **Retry fresh and Change Done-when.** A blocked split part (`Split part of #<umbrella>`, or
  `Split part of #<umbrella> (<n> of <of>)` when numbered) also has these two.
  **Retry fresh** asks once, then runs `conveyor.sh retry <card id> --fresh`: a new card builds the part from nothing.
  A part that waits on a sibling part that was shut without landing has no **Retry fresh**. Its **Retry** retries
  that sibling, and the part then waits on the sibling again. When the build machine does not say whether a part
  waits on a sibling, the part has no **Retry fresh**. This can occur when a separate build machine has an older
  engine: update the engine there to get **Retry fresh** back.
  **Change Done-when** has a box for the part's new Done-when items. Put one item on each line, starting with a dash
  and a space. Use only plain spaces: the Board does not send a line with a tab or another space, such as a
  no-break space from a paste, and names that line. It runs `conveyor.sh part <card id> amend --done-when <file>`, with the items in the file. The part
  stays blocked: use **Retry**, or **Retry fresh** when the part has it, to build it against the new items. The line
  under the box names only the buttons that the part has. When the Board or the build
  machine refuses the items, the line under the box says why. A part cut from a grown change has no **Change
  Done-when**: the engine cannot change its items. Nor has a part that Needs you shows from the card records while
  the snapshot is behind: the box comes with the next snapshot.
- **Fix.** A blocked card shows a **Fix** button only when Conveyor can fix the reason itself. A line above the
  buttons says what Fix does. Fix asks once, then runs the fix. These reasons have a Fix:
  - "the kept patch of card ... could not be taken out of the worktree", and "the engine could not compare the
    port with the kept patch". Conveyor cannot use the kept work. Fix runs `conveyor.sh retry <issue> --fresh`: a
    new card builds the issue from nothing.

  A landing conflict ("rebase onto main conflicts") has no Fix button. **Retry** brings the kept patch onto
  main. If the issue's section of what customers or staff will see changed since the review, and the kept patch no
  longer applies to main, Retry builds the issue from nothing. If the kept patch applies, Retry builds on it and
  reviews it again. A push that fails a check needs a fix on main first. When the fix card for it has landed, the card tells you to use **Push now**. A card that waits for your yes to a visible change has
  **Approve** and **Decline**.
- **The Foreman has it.** The card is in this group from its
  block while a Foreman runs. When the Foreman takes a blocked card, it writes a note on it (`foreman.sh note`, see
  [The Foreman](foreman.md)). The card then shows the note and its age
  ("Foreman: traced run in progress, then hand land and retry · 5 min ago"). These cards come after the cards that
  wait for you. The Board reads the note from the
  snapshot, as /pulse does. A retried card shows "Retried, waiting for its turn" with no note. A card that you hold
  shows Blocked with no note, and keeps the Undo of the Hold. A landed or shut
  card leaves Needs you. When the Foreman session that wrote the note ends or loses the role, the note goes away
  within five minutes, and a card that is still blocked needs you again.
- **Remote checks beside Merge PR.** When a push failure row has an open landing pull request and remote checks are not
  green, Needs you shows the compact check status chip, the check name and short commit SHA, the note "GitHub blocks
  this only if the check is required there.", and a **View failed run**, **View run**, or **Open commit checks** link
  when available. **Merge PR #\<number\>** stays enabled and still merges the pull request when you click it.
- **Changes in this card, and Inspect diff.** A blocked card shows a collapsed **Changes in this card** fold, and a visible-change approval the same fold as **Inspect diff**. Opening it
  shows the same source badge, file-change summary, truncation notice, patch pane with **Copy diff**, **Diff** /
  **Screenshots** / **Brief preview** tabs, inline line and range annotations, and **Review Notes** tray as the Card
  Inspector **Diff** tab. **Request changes · Retry (N)** sends private notes to the next build through
  `POST /api/cards/<card>/feedback` with public commenting off by default. A stale patch (`409`) keeps every draft note
  with a recovery banner and **Reload diff**. On visible-change approvals, **Approve** and **Decline** stay separate
  actions that run the card's existing two-click controls. The Board reads the patch only when you open the fold, reads
  the latest patch each time you open it, and keeps the fold open without reading again when the row updates.
- **Retried.** After a retry, the card shows "Retried, waiting for its turn" in place of Blocked, with no buttons.
  The card leaves Needs you at the Board's next full read of Conveyor, and a new card builds the issue in its turn.
  This needs the live feed. Without it, the card shows as Blocked until that read. A card that you held is not shown
  as retried: it keeps **Undo** until the Board's next full read.
- **Screenshots.** When the pack sets `review.screenshots` ([Configuration](configuration.md#the-pack)), a card that
  waits for your yes shows the screenshots that your project's own run made of its change, above **Approve**. The
  Board shows only the screenshots made from the change that you approve. A screenshot made before a later change to
  the card does not show. When the pack also takes Before screenshots, each Before image shows on the left of its
  After image, or above it when the screen is too narrow for both side by side. A line above them gives the base commit that the Before images show. This commit can be older than
  main is now. A Before image with no base commit does not show. Your project's run can also make its own Before
  and After pairs: name the files `<name>.before.<ext>` and `<name>.after.<ext>`, or put them in the folders
  `before/` and `after/` with the same name. The Board shows each pair as one item with its name, Before first.
  When the two images are the same, the item shows "No visible change". On the
  [Control Tower v2 page](#control-tower-v2), click **Compare** or one of the two images to open the pair in
  a large view. Switch between **Side by side**, **Curtain**, and **Opacity**. **Curtain** places the After image over
  the Before image and uses the slider to control how much of each shows. **Opacity** blends the After image over the
  Before image from 0% to 100%. When the two images have different dimensions, the Board disables **Opacity** and
  shows both sizes in a note. Use **Pan**, **Pin**, or **Box** to view or mark screenshots. **Pan** is the default and
  keeps native scrolling and pinch zoom active. **Pin** disables touch panning on the image so you can tap to place a
  numbered pin. **Box** disables touch panning so you can drag with a mouse or pen, or tap two opposite corners on
  touch screens. A dashed preview shows the box while you draw, and **Cancel** drops the first corner. Drag any 44px
  corner handle to resize a box. Focus a pin or box and press the arrow keys to move it (hold **Shift** for larger
  steps), or press **Delete** to remove it. Press **Escape** to cancel an unfinished mark, then to clear selection,
  and again to close the dialog. Coordinates save on a 0 to 10000 scale inside the drawn image, excluding letterbox
  space. Screenshot notes share **Review Notes** with diff notes for the same project, card, and patch, and stay in
  place across refreshes. Remove marks from the tray or send diff and screenshot notes together with
  **Request changes · Retry**. Marked images stay private on the build host and are copied to
  `.shots.d/feedback/` for the next build session. Click **Done** to close the view. The view closes
  when the Board no longer shows the pair. A file that has no pair shows alone. On the Control Tower v2 page, click
  it to open it in a large view with the issue, the project, the annotation tools, and the file name. Click **Done**
  to close the view. The images stay on the machines of the Board and Conveyor. When `review.screenshots` sets a
  `command`, Conveyor runs it to take screenshots (and with `before: true`, runs it on the base commit for Before
  images); without a `command`, Conveyor only keeps screenshots written by the project's own run, so a project
  without them shows none.
- **Held Intake.** Each held card with no GitHub issue adds one to **Needs you**. Its row shows the title,
  where the card came from and why it waits. Click **Release** to queue it or **Shut** to drop it.
  For a pipeline change that Conveyor filed, click **Close as stale noise** to close it,
  **Release #N** to queue issue #N or **Keep held** to leave it on hold. Each takes one click. The pressed button shows
  progress and then the result, and notes appear in the shared message. Older snapshots without triage show **Queue** and **Close**.
- **Dependencies that cannot land.** An issue that waits for another issue whose card was shut shows here. No card
  builds that issue, so the wait does not end. The line says who shut the card and what to do: run
  `conveyor.sh retry <issue>` to build it, or remove it from the `Depends on:` line. When the shut issue is an open
  follow-up of an issue on that line, close the follow-up. An issue that `conveyor.sh control force` lets past its
  wait does not show here. A parent issue whose card was shut does not show here while the loop can pick one of its
  open parts now, builds one on the belt, or will pick one when the issues it waits on are built: the loop closes the
  parent when each of its parts lands.
- **Models with no price.** One line for the machine counts the models that ran with no price, in a step of a card, a
  lane or the Foreman of any project. It names no project. A model that a CLI only offers is not counted.
  **View in Model prices** opens the list on the Rules tab, where you add each price ([Models](configuration.md#models)).
- **Nightly run off.** One line shows when the loop starts for the first time in a project whose pack sets
  `test.main` and whose control record has no `rules.nightly`. It says that the whole test on main runs only when you
  start it. Choose **Enable nightly** to turn the rule on. The line goes when you set the rule, on or off, with
  `conveyor.sh control rules nightly=on|off` or on the Rules tab, or when the pack no longer sets `test.main`. It shows
  one time for a project.
- **Kinds no lane takes.** One line for each kind of queued card that no lane takes, with a **No lane** chip and the
  number of its cards in the queue. No lane starts these cards. **View in Lanes** opens the Lanes view of the Rules
  tab, where you give a lane that kind. [Lanes](configuration.md#lanes) tells when such a card starts on
  no lane.
- **Engine stopped.** When a stop signal has held a project's engine for more than a minute (state T in `ps`), the
  engine starts no card. One line says so and gives the command that resumes the engine and each stopped process
  under it: `kill -CONT` with their process IDs. Run it on the machine where the engine runs.
  **Resume loop** clears the loop's pause. It cannot clear a stop signal.

## Health and Lanes

- When the loop has waited more than 15 minutes to restart on new code, **Loop restart** shows **Waiting** and
  names the job or review that holds the restart. The loop lets cards run. A push waits up to five minutes for
  the restart. After that, the running loop can push with its current code.
- Action buttons in Board, Health, Release, Release notes, and Cost show a ring and their action word while the request
  runs, turn green with their result for 2.5 seconds on success, or change to **Try again** with the reason beside
  them on refusal. Pushes, suite runs, releases, **Run the replay**, and CLI updates report **Started** and leave
  later status to their existing views. When a control leaves view or disappears (such as **Pause after current**,
  **Save**, **Apply**, **Dismiss**, **File the issue**, **Save and check**, or **Run the replay**), the same result,
  host fact, or **Undo** shows in a toast.

- A fault's next step of 150 characters or more, with two sentences or more, shows the label **Next:** and then a list,
  one item for each sentence. A shorter next step shows on one line. The same is true for a rule's text on the Rules
  tab and in the setup, for the text under an empty or failed panel, and for a foot line or a hint. In these lists,
  code of more than 56 characters shows in its own box.
- **Flaky tests** in Health shows one line for each test file under **Show output**, with its cases below it. A case
  of a test runner shows under the runner and under the file that holds the case. Click **Fix failures** on a file
  line to open that file on the Tests page with its Fix failures preview, as its own **Fix failures** button does.
  The button shows only on a file that failed in a card's test step: a file that failed only in the pre-push hook, in
  the nightly run or by a Board user's mark has no failure to fix there. A failure from before **Test history starts
  at**, or one that failed in a card and passed on main, does not show the button either. With **Skip GitHub issues for: Tests page
  actions** On, the click only opens the file's row: click **Fix failures** there to start the card. Both the button
  and the link in the **Flaky Tests** heading pick the same project. Each case shows its name, a count ("3 times") and the issue filed
  for it, as a link, when there is one. Click **Keep this case off** on a case to keep it off card test steps, as **Keep a case off** on
  the Tests page does. Click **Show the flaky files on the Tests page** in the heading to open the Tests tab
  with only the Flaky files shown. An address with `?tab=tests&filter=flaky` opens the same view.
- **Plugin problems** in Health Checks shows when a Foreman noted a problem in Conveyor itself, in `plugin-bugs.md` in
  its folder. Each file has one row, with its notes under the first line, the line that says what the buttons do, and a
  link to the file in small text at the end of the row. There is no separate Plugin Problems section. Each note shows
  the time, the card and what the Foreman saw. A note about a model with no built-in
  price has no row when a note that says it was filed names the same model: the filed note shows in its place. Fix the
  problem, or file it as an issue
  in the repository of Conveyor. Then click **Dismiss** to remove that note from `plugin-bugs.md`, unless you filed it
  with **File on GitHub**, which removes the note. When the Board says it filed the issue but could not remove the
  note, click **Dismiss**. Dismiss does not file an issue, and it keeps the other notes. When you dismiss a filed note
  about a model with no built-in price, Dismiss also removes the note about that model that was filed. A Board that reads a build
  host over SSH copies the host's notes about a model with no built-in price. It removes such a copy, unless it was
  filed on this Board, by itself when it
  refreshes after the host filed or dismissed that note, or, for a host that does not say so, when the host no longer
  gives a note about that model. You do not click **Dismiss** for it. Such a Board also copies the host's repeated-block notes, one
  note for each repeated cause, so you can file or dismiss them here. A note you dismiss here does not come back from
  the host. When the host file names an `ssh` target, File on GitHub and Dismiss also remove the note from
  `plugin-bugs.md` of each project in the note's group on the build machine, with `conveyor.sh foreman note-drop`, so
  its repeated-block limit no longer counts it. If that fails, the note stays removed on this Board, and a line under
  the notes says why until the page loads again. For a filed note, that line also has the link to the issue. For a
  project that this machine has no checkout of, the Board keeps these copies in `<stateDir>/foreman/` when it is the
  host file's own project and the host file sets `stateDir`, and otherwise in `foremen/<project>/` in the Board's folder.
  With notes from more than one project, each project's row shows its own notes and results.
  When no note is left and no line shows under the notes (a link to a filed issue, or a warning), the row goes away.
- To file a note, click **File on GitHub** in its row. A preview opens below the note. The title is the first clause
  of the note. A note made only of an unchecked cause takes its title from the first clause of the cause. The body holds
  the note, the plugin version, the engine commit and the system, then a "## Done when" section with one bullet. Keep
  that section when you change the body: Conveyor files no issue without it. The cause, when the note has one, is the last line of
  the note in the body, as "Cause (not checked):". The card name names your project, so the body shows it as `<card>`.
  You can change the
  title and the body. Nothing is filed until you click **File the issue**. The issue goes to the repository that
  `.claude-plugin/plugin.json` names. Click **Cancel** to close the preview. A note that names its issue, as in
  `filed as #449`, `filed as conveyor-belt #449`, or `filed as <owner>/conveyor-belt#449` (with words before its
  evidence), is filed already, so it has no **File on GitHub**. A note that names an issue of another repository, as
  in `filed as other-repo #12`, keeps **File on GitHub**.
- Before the Board files the issue, `conveyor/privacy/check.sh` reads the title and the body. If it finds a private
  term, an email, a home path, or a token, the Board files nothing. The preview lists one row for each hit, with its
  kind, its field and line, and the matched text marked in the words around it. Click **Change it** to focus the field
  and select the match. When you remove the match, its row goes away. **File the issue** stays off until you
  change each token and change or accept each other hit. For a hit
  that is not a token, you can also click **Accept** to keep the text for this filing only. The row then shows
  **Accepted** and **Undo**. Click **Undo** to require a change or another accept. When you click **File the issue**,
  the Board checks the submitted text again. If you added a new hit or moved a hit to another field, the Board files
  nothing and shows the new row. Accepting a hit does not change the terms file, and the Board logs only the count of
  accepted hits for each kind. A token hit has no **Accept** button, and the Board refuses any request that accepts a
  token hit.
- When the issue is filed, the note leaves the list and `plugin-bugs.md`, and the row stays visible in Health Checks
  with a link to the new issue until you load the page again, also when no note is left. If the Board files the issue
  but cannot change `plugin-bugs.md`, the note stays, and
  the preview says so. Then click **Dismiss**. If `gh` fails, the note stays, and the preview shows its error. Each
  note is filed only from its own preview. The other notes stay as they are.
- **Issue tracker** in **System → Health** shows `Issue tracker (<provider>)` for each project, or `Issue tracker`
  when the snapshot does not name a known tracker. It reports whether
  the build machine is signed in, whether the tracker is reachable, and any rate-limit reading or active reset time
  reported by the tracker. Status chips are **Reachable**, **Offline** (for Local Markdown), **Not signed in**,
  **Not reached**, and **Rate limited**. Click **Configure** to open **Rules → Issue tracker** for that project.
- **Lint check** in Health counts the cards that landed with a lint command skipped because its tool is missing, as
  "2 unchecked". That command did not check their change. With no such card, the row does not show.
- **Test times** in Health warns when the last card test runs recorded no test times. Point to the check name to see what
  **Record test times** does for your test command. Only an admin can use it. When the test
  command is one that setup knows a report for, it sets `test.report` in the pack to that report. When the test
  command runs only one test file, it wraps that command in `conveyor/tools/testtime.sh`. When the pack sets
  `test.fileCommand`, it wraps that command too. When the test command runs
  a script of your project, it files a held card with no GitHub issue. The card asks to wrap each test file's run
  in that script, because the script is yours. Release the card when you agree. When no other plan fits the test
  command, such as a command with a pipe, the hint says "No plan fits your test command: Record test times files a card
  that changes it." The button then files a held card that names the test command. The button shows whenever the row
  shows. After it says Done, the button stays unavailable until the row's plan changes.
- **Records set aside** in Health names each line of the card records that the record check set aside as broken,
  with its line number and the field it refused. A line refused only for a field or a step that the check does not
  know is not set aside: it shows under **Records of a newer engine**. A line with a step that the check does not
  know and a known field of the wrong type is set aside. Each line is in `quarantined.jsonl` in the state folder. When the record is right
  and the check is wrong, fix `conveyor/pylib/schema.py`, which holds the check's rules, and keep the line: the next record check puts it back in the card
  records, in time order, and the row no longer names it. A line whose card was given back with `retry` goes into
  `retried.jsonl`, in time order with the other lines of its card. A line whose card was archived goes into the
  `archive/cards-YYYY-MM.jsonl.gz` file that holds the other lines of its card, in time order with them, and a test run in it shows on the
  Tests page and in `history test`. When no archive file holds them, the
  line stays set aside, and the output of a command says so once, not again at each later read. When the writer is wrong, fix the writer, then remove the line from that file.
- **Records of a newer engine** in Health shows how many lines of the card records have a field or a step that this
  engine does not know, and the time of the newest one. A newer copy of the engine wrote them, so they stay in the
  card records, and this engine leaves them out. No action is necessary. The row goes away when you update the engine.
- **Dashboard code** in Health says when the main checkout of the Board has commits that origin/main does not have,
  for example "main has 3 commits that origin/main does not. The Board updates itself after they are pushed." When
  Conveyor runs on this machine and a card that landed in this checkout waits for a push, the row has **Push landed**
  and **Push now**, the same buttons as in Push & Checks. They push the project of this checkout, whichever project
  the Board shows. They are grayed while a push of that project is under way. When they are on, click one, then click again.
  Open **Details** for the push instructions. The answer shows under the buttons. When no card that landed
  waits for a push, push main to origin/main by hand. A Board that the plugin installed for a project runs from the
  plugin's install and does not update the project's checkout. Its row shows **Installed** and the install it runs
  from, for example "The Board runs from the plugin's install 0123456789ab.", with no Next step. The project's
  cards that wait for a push show in its **Last push** row. On the build machine, an installed Board or a checkout
  Board with an [installed version of Conveyor](setup.md) runs
  `conveyor.sh self-update check --json` and writes `conveyor-update.json` in its output folder. That file holds the
  running and latest versions, the update policy, any pin, the launcher state, and any active worker progress. The
  Board also starts a machine-wide Conveyor update with `conveyor.sh self-update apply --auto` when all of these hold:
  `updates.mode` in `host.json` is `auto` (the default setting), `updates.pin` is `null`, no update worker holds
  `self-update.lock`, the target is not skipped in `update-dismissed.json` or refused by a project, the target is not
  an ancestor of the running commit and the commit order can be read (fetching the target into `mirror.git` first when
  local repositories do not hold it; otherwise it skips with `older` or `unknown-order`), the last entry for that target
  in `self-update-history.jsonl` is not an automatic attempt that ended `failed` (`failed-before`) or `idle` with error
  `cancelled` (`cancelled-before`, or `history-invalid` when the file is unreadable or a symlink), `updates.when` allows it
  (`idle`, or the UTC time is inside `updates.windowUtc`), and no project in `host.json` has a running card, release
  run, card waiting for a machine slot, or ready released issue or queued card (otherwise `self-update apply --auto`
  stops with state `idle` and reason `belt-busy`, writes no restart marker, and never enters the waiting drain). Outside
  `updates.windowUtc`,
  `conveyor-update.json` stays populated. After a failed automatic check, the Board waits one hour before it checks
  again. Admins manage updates, pins, rollbacks, skips in `update-dismissed.json`, and policy over HTTPS through the
  `/api/update` endpoints ([Board update endpoints](configuration.md#board-update-endpoints)). When an installed Board
  reports Conveyor update status, Health replaces **Dashboard code** with these rows:
  - **Conveyor version**: shows the running version (or build host and Board versions), the machine-wide channel, and
    any active pin, drain, apply step, or block reason. If the Board has no update record, it shows the build
    machine's policy, last check, `latest` result, and default version. When no `latest` result is present, the row
    says **Not checked** instead of **Up to date**. When the service runs an older version than the default one, the
    row names both versions and what it waits for (the belt to be idle, or the quiet window). Under the row, the line
    says how long ago the last check ran and whether auto-update is on, only notifies, or is off. A new check updates
    the Board even when no card runs.
    If the policy is missing, you see **Update policy not known**.
    Everyone gets **Versions / Rollback** (or **View details**
    when blocked). Admins also get **Unpin** (when pinned) and **Check now** in the Health Checks heading. Members see **Admin only**.
  - **Host / Board drift**: appears only when the Board and build host differ in version or commit. Admins get
    **Sync Board** to match the build host. Members see **Admin only**.
  - **CLI launcher**: shows whether `~/.local/bin/conveyor` is **Synced** (a regular file refreshed on each update),
    **Homebrew** (a symlink left unchanged), **Not found**, or **Unmanaged** (left unchanged with a warning). When
    the Board has no update record of its own, this row reports the build machine's launcher and names that machine.
    If the record omits `launcher`, this row does not appear.
  - **Board & Terminal service**: shows the read-only install that the Board and `conveyor-term` run from.
  - **Pinned projects**: lists each project that pins `plugin.commit` in `.conveyor/project.json`. Machine-wide
    updates leave pinned projects unchanged. If the record omits the project list, this row does not appear.

  On a checkout Board without update status, **Dashboard code** stays unchanged.
- **Last push** in Health shows "N not pushed" when cards landed and are not pushed. The row has **Push landed** and
  **Push now** for the project of the row, the same buttons as in Push & Checks. They are grayed while a push of that
  project is under way, as in Push & Checks. When they are on, click one, then click again. A click
  in one row does not prepare the buttons of another row or of another project. The answer shows under the buttons.
  When a push fails, the row has the same buttons while
  cards that landed wait for a push, also when the fix card is on main. When the fix card is on main and Conveyor
  does not run, the Next step says that Conveyor does not push it, and names the buttons to push it.
- **Usage guard** in Health shows whether the project's weekly reading includes five-hour usage.
  **No subscription** means no seat the guard checks uses a subscription. **Never read** means Conveyor has
  no reading for those accounts. **Fresh** means the reading is within `tunables.limitOld` in the project pack.
  If Claude stops answering, **Held until reset** means an older reading at or above the guard still pauses picks.
  **Awaiting reading after reset** means the weekly reset cleared that hold. **Waiting after 429** means Claude
  asked Conveyor to wait before it reads again and the guard does not hold picks.
- **Weekly spend** in Health shows for a machine that pays by API. With a weekly spending cap, it shows a pace chip,
  for example **Under pace**, and the measure **Weekly cap spent**, for example "$412.50 of $1,000.00", with a bar of
  the share spent. With no cap, it shows **No cap set** and the measure **Spent this week**.
- A fault has a **Next** line below the check. For a warning, tap or point to the name for advice, or open **Details**
  if the row has it. For the age of the data, tap or point to the age. **Records set aside** gives the steps to check the record and its writer under
  **Details**.
  **Dependency cycles** has no button. A cycle lists issues that wait on each other, also through follow-ups. It does
  not show which Depends on: line names which issue. Change one of those lines on GitHub.
- **Codex limit** and **Antigravity limit** show the shared readings from the Board or build machine, with the bar,
  **7d**, **5h** and reset time when available. When two or more Codex accounts have readings, each gets its own row
  and weekly meter with the account name in the label, such as **Codex limit (a@example.com)**. When the Board and
  build machine use the same Codex account, they share one row with the newest reading. A reading with no known account
  stays on the single **Codex limit** row. If a reading is more than 15 minutes old, the card shows **Old reading**
  with when it was read and how long ago. When Antigravity's read fails with no cached reading, the card shows
  **Not read**. With no `agy` installed and no seat using Antigravity, no card names Antigravity.
- A Health row whose error is one line says what failed in a short sentence, for example "The Board could not get
  main from GitHub." Click **Raw error** to read the error one row for each line, with **Copy the raw text** to copy
  it as it came.
- Click **Work now** in the Health Checks heading to see what keeps the Conveyor machine busy. Click **Hide** to close the list.
  Each card's busy processes come first, grouped by card and step, the heaviest CPU first. The head of each group
  shows the card's issue (or the card id when it has no issue), its project, its step as a chip, for example **test
  step**, and the measure **CPU**, for example "90% of a core". The issue is a link to it on GitHub when Health
  knows the GitHub address of that card's project, also on a Board of one project. With **Show** at one project,
  the issue of another project's card links to its own project, not to the project you show. Then come the busy
  processes that no card owns, such as another program or a stray test process. A closed card that still runs
  processes shows a yellow **closed: left over** chip. **Copy command** copies the command that stops those processes.
  **Read again** reads the machine again.
  It is the same list as `conveyor.sh work`.
- **System › Health Status** shows faults first, then warnings. Each row has a status chip, the check name,
  a short description and any buttons on the right. **Health Checks** counts faults, warnings and fine checks.
  The **Health Status** tab counts faults and warnings. With none, the tab has no count. The **System** badge shows
  faults plus warnings: red when at least one check is a fault, amber when there are only warnings, and none when there
  are neither. Open **N checks fine** to see the folded checks.
  **Accounts & API Billing Pace** shows one card for each Claude account, even when more than one machine signs in to
  it with the same email, alongside **Codex limit** and **Antigravity limit** when present or used by a seat. A reading
  with no email stays with its own machine and login name. The Claude title is **Claude limit**, or **Claude limit**
  with the email when there are two or more Claude accounts. The line under the title shows the email and each use
  across machines. The card is **Active** when cards run on the account on any machine. Each CLI card shows the bar,
  **7d**, **5h** and reset time from the newest reading. If a refresh fails on a machine, the card names that machine
  and shows the error when that login's reading is missing or old, so a good reading on another machine does not hide
  it. The bar mark shows the weekly guard you set in Rules on Claude only, even when the five-hour guard pauses picks.
  Reset times use your clock. A reading that needs attention appears with the faults or warnings above.
- Open **System › AI CLIs** to see which versions and binary paths the Conveyor service uses for `claude`, `codex`, `opencode`
  and `antigravity`. Each card has a colored CLI chip. A long path shows its start and end. Hold the pointer
  over it to read the full path. On an SSH setup, each CLI card shows **Host** and **Local**. **Drift across hosts** marks versions that
  differ. The badge counts updates and versions below the minimum on each machine. **Latest version unknown**
  adds nothing to the count. The live feed refreshes the cached versions. Open the view for a fresh status
  reading, including busy cards and other processes. Open **Update history** above the cards to see earlier updates.
  Members have read-only access.
  **Compact at** shows when Claude, Codex or Antigravity compacts a session. The defaults are 400,000 tokens
  for Claude and 240,000 for Codex. Antigravity uses its own limit. An admin can type a whole number from
  100,000 to 1,000,000 or clear the field to use the CLI's own limit. Select **Save** or press Enter.
  **Use default** restores the default. The change applies to new sessions on both machines.
  If a machine cannot save the change, the Board names it. That machine keeps its previous limit.
  Admins can select **Check now** to refresh the versions, badge and **Checked** time. The badge
  updates even if you open **Health Status** before the check ends. Only admins
  can open **Show output** in the history. For a manual update, **Copy command** copies the command
  for that machine. For an install inside your home folder, that command omits `sudo`. If Conveyor knows no command, the
  row shows the reason instead.
  To install a newer version, an admin selects **Update** in the column for the machine that needs it.
  Conveyor updates native `claude` (`versions/`), `opencode`, standalone `codex` (under `.codex/packages/standalone/` when
  `codex --help` lists `update`), writable `agy` with an update subcommand, global npm, pnpm or bun packages, and
  writable Homebrew installs.
  If a card, Foreman or another process uses the CLI, read the warning first. Conveyor also warns you
  when it cannot tell whether the CLI is busy. Select **Update anyway** twice to proceed.
  If a CLI becomes busy or another update starts before you click, Conveyor shows why it refused
  the update and checks the status again.
  The update runs in the background even if you leave the view or restart the Board. While it runs, the view
  checks progress every three seconds. **Update history** shows the version change, smoke test result and number
  of models refreshed. If the update fails before the smoke test, the history shows why it failed.
  Admins can still open **Show output** when a refresh changes only the busy list or the time of the next check.
- **Performance** shows the last start and push waits and the 95th percentile of each for each project.
  **Dispatch waits** gives these times in minutes and seconds. Long waits raise no warning.
  The six tiles show readings from the
  Conveyor machine, each with a small line chart: **CPU & forks/s**, **Memory & /tmp** (or **Memory & Swap**),
  **Disk I/O**, **AI Provider Speed**, **Cache & Context**, and **Hooks & Test Slots**. Pick **Live (5m)**, **1 hour**,
  **24 hours** or **7 days**. **Live (5m)** reads the machine again every few seconds, but only while the tab is open
  and the panel and the page are in view. **Pause** stops these reads, and **Resume** starts them again. The Board
  shows how long ago it read the other ranges. It reads the range you pick again when the reading is older than
  one step on the chart and the tab, panel and page are in view. When you pick a time range or leave the tab, the Board
  cancels the read that has not come back. The Board keeps the last reading of each time range for a short time. If you
  pick that range again in that time, the reading shows at once. When the host file names a build machine, pick
  **Build machine** or **This machine** to read that machine. The switcher also shows when the first read of the build
  machine fails, so you can read this machine. If a reading then says that the host file names no build machine, the
  switcher goes and the tab reads the build machine. Under the tiles, callouts show a problem in the
  reading. **AI provider: not this machine** shows retries after a 429 (rate limit) or 529 (overload) reply and a slow
  first token. The AI provider causes these, so Machine tuning cannot help. **The build machine is a bottleneck** (or
  **This machine is a bottleneck**, for the machine you picked) shows a busy CPU, a long wait for the disk, full
  memory, a /tmp (tmpfs) that is 40% full or more, a full disk or slow hooks. With none of these, **Host headroom looks
  clean** shows in its place. It names only the readings that the reading has, and names the readings it does not
  have apart (macOS gives no I/O wait and no /tmp reading). With no host reading at all, **No host reading** shows. Click **Open
  Machine tuning** in any one to open the **Machine tuning** tab for the same machine. Then **Card wall-clock time** shows the
  time of the cards' steps in the time range as one bar: **AI wait**, **Tests**, **Hooks & tools**, **Git/worktree**
  and **Slot/lock wait**, each with its time and share. Eight charts follow, in two columns (one on a narrow screen). Pick a lens to see only some of them:
  **All**, **AI & CLI**, **Conveyor Pipeline** or **Machine OS**. **AI Provider Speed** and **Cache & Context** cover
  Claude, Codex, OpenCode and Antigravity. They show an OpenCode or Antigravity speed only when the session file gives
  both the output tokens and the request time. When a CLI ran in the range and gave no reading for a card, that card
  shows **Not measured:** with the CLI's name. Speed is never estimated from the length of a step. The Claude readings
  exclude Antigravity sessions.
  Put the pointer on a point of a chart to see its
  time and value. A dashed line marks a change of the machine's tuning, with the words **Tuning applied**. The
  machine charts show the machine's samples. On **Live (5m)**, the machine charts also show the readings the tab got,
  and the AI and pipeline charts show the readings the tab got since you picked the time range or the machine. On the other time ranges, they show one point for each step
  of the range. **Top consumers now** lists the busy work: a row for each card and step, then a row for each process
  that no card owns. An active card shows the step from its record, as **On the Belt** does, and a closed card shows no
  step. Each row shows its CPU, RAM and disk I/O. A card's row also shows the context of its session's
  last request and the share of it read from the cache. A dash shows a reading that the machine does not give.
  **Machine tuning** shows the settings of a
  machine that slow down tools, hooks and tests, as `conveyor.sh tuning --json` reads them. The tab shows how long
  ago the Board read the settings. It keeps each machine's reading until you click **Check again**. The page server keeps a
  reading for a short time: two pages that ask at the same time, or a second ask soon after the first, get the same
  reading. **Check again** does not use the kept reading. It reads the machine again, so it shows a setting that you
  changed on the machine. When the host file names a
  build machine, pick **Build machine** or **This machine**. If the build machine gives no reading, you can still pick
  **This machine**, but not when Health says that the Board runs on one machine. A machine whose read failed is read
  again only when you click **Check again**. Each item shows **Found**, **Benefit** and **Risk**, and badges for sudo, a reboot,
  security and battery. The items under **Ready to fix** are checked at the start. The items under **Opt-in** have a
  trade-off and are not checked. If a new reading changes the steps or the risk of an item, the Board drops your
  choice for it and shows its default again. **Copy agent prompt** stays with the machine controls and shows how many
  items you selected. It copies a prompt for your coding agent with only the items you
  checked, the safety rules, and each item you did not check under "Do not apply". The safety rules tell the agent to
  keep the active card worktrees and the running test slots, and to undo at once a change that makes a measured value
  worse. The agent applies the items one at a time and takes a new reading after each one, so it undoes a bad item
  before the next item starts. At the end, the agent gives each item it applied a verdict: Improved, Unchanged or
  Reverted.
  **Preview prompt** shows the same prompt. With no item checked, or no item found, **Copy agent prompt** is off.
- The cache-write alert, which wakes the Foreman, shows where the cache writes of the last 24 hours came from. It
  names up to five card steps that wrote the most cache in that time, the largest first. Each shows the issue, the
  step (build, fix, rebase, review, judge or test), the model, and its 5-minute and 1-hour cache write tokens. A step
  shows only the tokens it wrote in those 24 hours. A Claude review or judge shows the tokens its card record gives,
  when the record is from those 24 hours. A step that has no record yet, such as one that still runs, shows
  as **(no step recorded)**. One more line shows the cache write tokens of those 24 hours that no card step accounts
  for, such as your own sessions.
  The alert shows what was written. It does not say that a write is waste.
- In **Lanes**, each lane is a card. It shows the project's tag, the lane, its branch, and how many commits are ahead
  of main and how many files are not committed, each as its own count. The last activity and CLI come from the session
  updated most recently in that worktree across Claude Code, Antigravity, Codex and OpenCode. Both the Fast lane
  and the Research lane show the CLI when the session names it.
  **Working** means the session is active. When it stops, the lane shows **Not committed** if files have
  changes and **Idle** if the worktree is clean. An idle lane can have commits ready to land.
  Under the counts is the command for the lane now,
  with **Copy**: `conveyor.sh lane fast land`, `conveyor.sh lane fast reset` after its card landed, or the `create`
  command of a lane that has no worktree. While the Fast lane has a change to a file that git tracks, it shows no
  `land` or `reset` command: commit the change first. A new file alone does not stop `land`, and stops `reset` only when `main` tracks that path. A project with no lane shows `conveyor.sh lane fast create` with **Copy**.
  When terminals are enabled, a Fast lane or Research lane card with a worktree also shows **Open in Terminal**, which switches to the in-Board **Terminal** tab with `open=lane-fast&repo=<repo>` or `open=lane-research&repo=<repo>` preselected (Shift-click or middle-click opens a new tab).
  The landing of the Fast lane shows the card that lands it, and code in its reason shows as code. While its card is
  in review, the measure **Review** shows the round, such as "1 of 3", with a bar. A landing that waits for your yes
  shows its reason in a reason block under its chip.
- A blocked landing in the Fast lane shows its reason on one line, in a reason block. Its log is under **Show output**, one row for each
  line, with **Copy the raw text**.

## Add a project

Set up the first project on a machine with `conveyor setup` ([Setup](setup.md#setup)). Once the Board is running, a
Board admin can add existing projects or create new projects on the Board. Non-admins see a note that an admin is
needed to add a project.

To open the wizard, click **Rules › + Add project**, or click **Add project** in the **Show** scope menu or in
**System › Projects & Foremen** (`?tab=rules&view=add-project`).

The wizard walks through six steps. Nothing changes on the build machine, in Git, or on the tracker until you confirm
**Review** and click **Set up project**.

1. **Start**: pick **Add an existing project** (connects an existing Git repository, and existing open issues start
   held so Conveyor builds nothing until you release them) or **Create a new project** (start empty or copy another
   repository). This step changes nothing. When you finish the wizard, Conveyor holds all open and
   new issues and clears any releases from an earlier setup. If the project is already on the Board, the wizard
   stops at **Check**.
2. **Repository**:
   - Click **Browse…** to see folders on the build machine. Open a folder by its name. Use **Up one folder**
     to go back up or **Show hidden folders** to see names that start with a dot. Check the path at the bottom
     and click **Use this folder**.
   - For **Add an existing project**, choose **Folder on build machine** and open a Git repository.
     Or choose **Address to clone**, enter the address and browse to the folder that will hold the clone.
     Conveyor adds the repository name to that path.
     **Next** inspects the repository in a private temporary copy, reads setup questions, the
     detected tracker, the commit SHA, and each runnable command in `.conveyor/project.json` at that commit without
     running any command, checks for uncommitted changes, and removes the temporary copy. Changes nothing.
   - For **Create a new project**, enter the project name. To change where Conveyor creates the project,
     click **Browse…**. Conveyor adds the project name to the folder you choose.
     **Empty project** is selected by default. It starts with a short README. Conveyor adds tests with the first
     code it builds. Under it, you can write what you will build and with which language or tools. The text goes
     unchanged into the first issue, which asks for the project skeleton.
     To copy files without their history, choose **Copy another repository** and enter its address.
     **Next** inspects that repository for setup questions. Choose where the new repository will live:
     **Create on GitHub** (checks `gh` sign-in, lets you pick Private or Public, and shows `conveyor login gh` when
     signed out plus **Open Terminal** when standalone terminals are on), **Use an empty repository**, or
     **Keep on this machine only**. Changes nothing.
3. **Issue tracker**: pick a provider, enter connection details and authentication, and run **Test connection** to
   check access without saving credentials to disk. Tokens are never saved in browser session storage.
   Choose **Use a saved login** to use its name without changing the login. To store a token or name an
   environment variable, choose **Save a new login**. The Board suggests a name such as `github-demo`.
   If that name is in use, it tries `github-demo-2`, then `github-demo-3`, until it finds a free name.
   If you enter a name that is in use, choose the saved login or enter another name.
   If the Board cannot load saved logins, choose **Try again** to reload the list.
   **Keep on this machine only** allows only **Local Markdown**. **Create on GitHub** uses `gh` to create the
   repository. You can choose any tracker and use a separate login for it. If the tracker uses the GitHub
   repository you plan to create, **Test connection** checks the login only.
4. **Project**: confirm the project name and answer the required setup questions. The Board fills in the answers it
   detects, such as the test command, the product paths and the lint command, and shows where it found them. If the
   project has no tests, set **No tests yet** to **yes**. For no lint, enter `no`. You can also choose to give the
   project's `CLAUDE.md` and `AGENTS.md` to each card. Open **Advanced** to change the defaults, including the owner's name (`owner`) and whether to make fast
   and research lanes. **Advanced** also asks where your API keys are kept. You need a key only to pay through an API
   and not with your login. For each key, choose **No key** (the default), **From the settings** (the `env` of Claude
   Code's settings file on the build machine) or **A key file**, and then enter the path of the file. When you name a
   key, the page also asks which route each role uses with it. When setup finds a key by itself, the page does not ask for it. The page never asks for the key itself.
   You can use the test file patterns that setup finds. If you select **yes** for the Card Spine, enter the test file
   paths separated by commas.
5. **Review**: check the summary of what the job will do. A banner states that nothing has changed yet (and for
   existing projects, that open issues start held). When an existing project's `.conveyor/project.json` names runnable
   commands, **Review** lists each command as plain text under "This project's files name commands that Conveyor runs on
   the build machine." with a checkbox "I have read these commands. Run them." off by default. When there are no commands,
   the list and checkbox stay hidden. The job always sends the inspected commit in `reviewed: {commit, commands}`
   (with `commands: false` when there are no commands or the checkbox is off), so Conveyor verifies that `HEAD` and
   `.conveyor/project.json` still match the inspection even for a project with no commands, and runs without the
   project's own commands (`doctor --no-project-commands`) when not approved. **Empty project** needs no approval.
   **Copy another repository** uses the inspection for setup questions only. Commands from the source repository
   do not run unless approved through `reviewed` in the CLI `--answers` file. If you reloaded the page with
   token authentication, enter the token again here. Click **Set up project** to start the background job.
6. **Set up**: tracks the background job in the address (`?job=<id>`) so a reload resumes progress. Each step shows
   its state (`waiting`, `running`, `done`, or `failed`), its last line of output on one row, and the full reason if
   it failed. Tap the row, or point at it, to read the whole line. If a step fails because the machine's service or
   the Board runs a Conveyor commit that cannot serve the project, click **Update Conveyor** under the reason. This
   opens the Conveyor Update modal. If the reason tells you to stop the service first, follow the reason. Setup never
   starts an update. After the update, click **Try again** to continue from that step.
   - **Add an existing project** runs `check` (checks record name, folder or clean checkout, Git name and email,
     Conveyor commit, and tracker before any write), `clone` (for an address), `credential` (saves a new login
     in `tracker-auth.json` at mode `0600`), `setup` (writes `.conveyor/project.json` and registers the project in
     `host.json`), `commit` (commits the pack and pushes that commit; [Setup](setup.md#setup) says when it does not
     push), and `doctor` (checks faults, readiness, and held open issues).
   - **Create a new project** runs `check`, `mkdir` (creates the folder), `copy` (writes `README.md` or copies validated
     files without `.git`), `first-commit` (initializes `main` and creates the initial commit), `repository`
     (creates the GitHub repo via `gh`, creates a bare repo at `$XDG_DATA_HOME/conveyor/repos/<name>.git` for
     **Keep on this machine only**, or connects the empty remote), `push` (pushes `main` and sets `origin/HEAD`),
     `credential` (when you save a new login), `setup`, `commit`, and `doctor`. For **Empty project**, it then runs
     `skeleton` (files the first issue and holds it).

The Board wizard has no control for a starting preset or skipping the pack commit. When you run
`conveyor.sh project add` or `conveyor.sh project create` from a terminal, the `--answers` file can set `preset` (which
adds a `preset` step) and `commitPack: false` (which skips the commit in `commit`).

Action buttons in the wizard (**Next**, **Test connection**, **Set up project**, and **Try again** and **Set up again** on a failed job)
show a spinner ring and **Checking**, **Testing**, **Starting**, or **Retrying** while a request runs. On success,
the button turns green with **Checked**, **Tested**, or **Started** for 2.5 seconds. On failure, the wizard keeps your
entered values and changes the button to **Try again** with the reason beside it. When the control leaves view, the
same status follows in a toast.

Only one project job runs at a time on a machine. If a step fails, the project folder and any repository created so far
stay in place. Click **Try again** to resume from the first unfinished step without repeating finished steps. The page
keeps the token you entered until the `credential` step is done, and you can change it before you retry. If another
tab already saved the login, **Try again** uses the saved login, not the token in this tab, and a notice above the
steps tells you so. If you reloaded the page, enter the token again.
When the setup step fails, or the project's name is taken, **Change the answers** shows beside **Try again**. It opens
the step **Project** with the answers of the job, also in another browser tab. Change them, then click **Set up again**:
the same job goes on from the failed step. **Back** returns to the failed job. You can change the name of a new project
only while its `check` step is not done. You cannot change an answer that setup already saved. To change other answers,
click **Add project** to start again.

When the job finishes (or when `doctor` fails), the finish page shows:

- The project name, folder, repository, and tracker.
- A banner that says the project is not ready to build, when `doctor` found a fault or the project has a Board-only hold.
  In all other cases, no warning banner shows.
- **Still to do**: what is missing, then the warnings, then the notes that `setup` and `doctor` printed, each with its
  fix when it has one. A missing `CLAUDE.md` or `AGENTS.md`, a warning, or a note does not make the project not ready. A
  line that both steps print shows once. **Try again** updates the lines that `doctor` checks. A warning that only
  `setup` gives, such as a terminal service that it could not install, stays as `setup` printed it. A line that the
  failed step already shows as its reason is not repeated here. When nothing is left to do, there is no list.
- The notice "The project's own commands were not run." when the project had runnable commands before setup and they were
  not approved.
- The number of open issues that were held, with a link to **Queue** when held issues exist.
- For **Empty project**, a link to the skeleton issue. Release that issue first, and let it land before you release
  other issues.
- **Set up rules** (opens the Rules Setup Wizard for the new project) and **Open Plan** (opens Plan for the new
  project) once the Board lists the project in `host.json`. On a remote build machine, the Board server tracks pending
  jobs in the background (even if you close the page or restart the Board) and shows **Adding it to the Board** until
  registration finishes, or shows the conflict reason if the name already points to another folder. If a setup fails,
  the Board keeps its job for 7 days and checks it every 5 minutes. When you retry the job in a terminal and it
  finishes, the Board adds the project.
- **Add it to the Board**, when the job is finished but the project is not on the Board and the Board is not waiting to
  add it. Click it to add the project. If another folder already uses the name, the page shows the reason and nothing
  changes.
- On a remote build machine, a last step, **Copy to this machine**. It copies the project to the Board's machine, so
  that a Foreman can start there. Until the copy succeeds, the page says that a Foreman cannot start here. If the copy
  fails, the step shows the reason and **Try again** ([details](setup.md#adding-a-project-from-the-board)).
- **Add another project** to start the wizard again.

A machine-only project (**Keep on this machine only**) needs no remote account, and it lacks:

- Any backup off this machine.
- Pull requests. Cards land straight on `main` without calling `gh`.
- Remote issue trackers. Only **Local Markdown** is allowed.

The wizard warns you about the missing backup and missing pull requests before you leave **Repository**.

## Set up a new repository

Until you set up a repository, the **Rules** tab opens on its **Setup Wizard** view, which shows the setup, and
the tab's mark shows 1. In the other views of the tab, the line above the panels says that the project is not set up:
click **Set up** on it to go back to the setup. No other
tab shows the setup, and the Board does not open the Rules tab by itself. With **All projects** under **Show**, the
Rules tab shows no setup: pick a project first. The setup asks every project rule that the Rules tab shows for the
project. Its title is **Set up Conveyor for <owner/repo>**. A checklist on the left names each step, with a circle
that becomes a tick when the step is done, how many of its rules are set, and a bar of the rules set. Click a step in
the checklist to show it. This saves nothing, as **Back** does. While a step saves, you cannot click the checklist or **Back**. On the last step, **Next** shows a step that has a
rule not set, and **Finish** shows only when each step is done. The step you are on shows on the right. On a
narrow window, the checklist is above the step. The first step is **Step 0: Starting preset or project**. Each other
step is a group of the Rules tab, with the same name, the rules of that group and the same part headings:

1. **Queue & intake**: Build issues, Never build, Wait for the issues it depends on,
   Follow-up depth, Your new issues start in, Collaborators' issues start in, Outside issues, Flaky-test issues start
   held, Split large issues and its limits.
2. **Models & AI**: Most reviews per card, Least reviews per card, Minor findings end the reviews, Builder, Build prompt, Reviewer,
   Judge, Findings the Judge always accepts, Fix P3 review findings, Auto-pick models by card group, Card account and Review account.
   The three review rules start at the value in force. The setup sends nothing for them unless you change one, or
   Step 0 picks a preset or project that sets it.
3. **Belt & lanes**: Cards at once, Quiet hours and Lanes.
4. **Testing & checks**: Lint check, What the review will check, Run the Test step,
   Skip Test step at 1 card at once,
   Card Spine, Run tests in the Test step only, Stop a card's tests at the first failure,
   Release suite mode, Test files at once, Release suite runs on and Nightly whole-suite test.
5. **Landing & push**: Approve visible changes, Auto-push landed cards, Send landed cards to, Merge pull request, Test before a push
   and Batch pushes after combined tests.
6. **Spend & limits**: Pause at the weekly or 5-hour Claude limit and set the dollar limits.
7. **Automation & Foreman**: the rules of Foreman acts without asking, the switches of Skip GitHub issues for,
   Self-heals expiry, Auto-file docs sweeps, Batch card size, Auto-file harm batches and Auto-file self-heals batches.
8. **Other rules**: a rule of the Rules tab that no group above has. This step shows only when there is such a rule.

A step shows only the rules that your Conveyor has. Each rule shows its name, what it does and the controls of the
Rules tab. When you review new rules without picking a preset or project on Step 0, each rule shows its current
value. If that value changes while the form is open, a row you have not touched shows the new value.
Click **Keep this value** or go to the next step to keep it. If the default differs, click **default: <value>**
to use the default instead. For example, if **Fix P3 review findings** is On, **Next** keeps it On and
**default: Off** turns it off.

During first setup, a rule with a saved value keeps it unless you pick a preset or project that sets it.
A rule with no default in the setup has a **Keep this value** button.
**Step 0: Starting preset or project** shows a card for **Factory defaults**, a card for each other preset of the
**Presets** panel, with what it does and chips of its main rules, and a card for each other project on this machine.
The **Factory defaults** card picks the built-in preset Factory default. Its text is "Each rule starts at the value
Conveyor recommends for a new project." When a project is not set up, the setup starts with this card picked. A
review of new rules starts with no preset picked. When the Presets panel does not list Factory default, the card
picks no preset, and each rule shows its default or the value that the project set.
A project's card says if the project is on the same build machine or on another one. The setup opens on Step 0 when
there is a preset or another project to pick and no rule is set yet. Otherwise it opens on the first group, or on the
step it showed last. Click **0. Starting preset or project** from any group to return to Step 0. Click a card to pick it. The checklist names
the card you picked. When you review new rules, click that card again to clear your choice. The checklist shows
**None** and each rule you have not changed shows its current value. Step 0 saves nothing. **Next** shows the
first group. Pick a preset, and each rule that the preset holds shows the preset's value. The setup does not copy
a preset's Lanes, Card account, Review account or Release suite runs on: they belong to this project and its build
machine. Each other rule shows its default, or the value that the project set. When the
preset holds only one of **Skip Test step at 1 card at once** and **Run tests in the Test step only**, and the other has a value now that the
engine does not accept with it, the other shows the value that it accepts: **Skip Test step at 1 card at once** Off, or **Run tests in the Test
step only** Off. Pick a project, and each step shows
that project's values in place of the defaults. Conveyor refuses **Run tests in the Test step only** On together with
**Skip Test step at 1 card at once** On or **Run the Test step** Off. When a copied rule conflicts with a rule already
set that way in this project and the setup does not ask that other rule, the setup does not copy it: that rule shows
this project's value or its default instead. When the source project holds both rules of a refused pair and the setup
asks both, the setup copies neither rule, and each shows this project's value or its default instead. You can change each value. Nothing is saved until you click **Next**
or a choice. When you click one choice of a rule, the other values of that rule shown from the project are saved
with it. A rule that the other project does not have shows its default, or the value that this project set. A rule that has the same value in both
projects is set with no change. Never build labels are copied with the area prefix of this project. **Auto-pick models by card group**
is copied with the model list of each seat, keeping only models in this host's catalog. **Check the box** is
off for a suite machine shown from the project until it is saved. Card account, Review
account and Release suite runs on are copied only from a project on the same build machine. When the project is on
another build machine, a line in the step says that these rules keep their defaults.
The Judge's **May decline as a rare case** switches are not part of its default: a click on a selected switch turns
that level off.
A rule is set when the build machine saves your choice, or when you click **Keep this value**. **Next** accepts the
values shown and opens the next step. On the last step, **Finish** confirms the rules. The footer says how many rules are set.
When **Test before a push** or **Send landed cards to** shows its default, the setup sets it to follow the pack.
The same occurs for **Test before a push**, **Send landed cards to** and **Merge pull request** at a preset's Pack's setting.
A later change to the pack's `push.check`, `push.landAs` or `push.prMerge` then takes effect.
The Lanes row has the heading "What each card on the belt may run". When Cards at once lets only one card run, the
row shows a chip that says so and one lane that runs every kind, with the card it would start now, and the queue through
it.
Lanes shows the lanes for the Cards at once in force now, or for the value copied from a project. The setup
copies no lanes from a preset, so with a preset Lanes shows the lanes for the value in force. If the value copied would remove
a lane that has kinds, Lanes shows the lanes for the value in force, so a change on Lanes keeps that lane. When you set Lanes, Cards at once is set too, at its value
now or at the value copied from a project, so that **Next** does not cut the lanes you set. A copied value that would
remove a lane with kinds is not copied: Cards at once stays at its value now.
If Lanes and Cards at once are both not set, and a lane past the Cards at once shown has kinds, **Next** does not set
them. This occurs when Cards at once shows its default, or a value from a preset. That value
would remove that lane. The setup names the lane. Click
**Keep this value** on Lanes, then click **Next** again. Do not change Cards at once first: its row shows that value,
and each change there removes the lanes past the value it saves.
The build machine makes the same check on the lanes it holds, so a lane given kinds after the Board last read the project
is not removed either: **Next**, or the change on Lanes that sets the copied Cards at once, says that it was not done
and names the lane.
When a rule shows a change that is not saved yet, such as an SSH box for **Release suite runs on** or models added in
**Auto-pick models by card group**, **Keep this value** and **Next** do not set it. The setup tells you to save or cancel that change
first. When you type the saved SSH target and folder again, there is no change to save.

Each choice is saved when you click it. A model is saved when you pick it, with no **Save**. If you leave before the
end, the rules you set stay set.
With **Show** at all projects, click the project name in the **Setup Wizard** heading to choose which project to set up.
When the wizard shows **Setup complete**, click **Back to Rules** to see the project rules.
**Set up later** hides the setup until the next time the Board opens and moves the focus to the page title.
While the repository is not set up, a line on the Rules tab, above the setup, says **Conveyor is not set up for
this repository yet**. Its **Set up** button shows the setup again and moves the focus to its title.

**Finish** records the setup in the project's control record. The setup closes and the focus moves to the page title.
When a newer Conveyor has a
rule that you did not set, the setup does not show by itself, and the Rules tab stays on the **Rules** view. The
**Setup Wizard** button shows **<n> new**. A line on the Rules tab says **<n> new rules to review**. Its
**Review** button, or the **Setup Wizard** button, shows the setup, titled **New rules for <owner/repo>**, with
only the steps that hold the new rules. It opens on the first of these steps. Click **Back** to show Step 0.
The setup changes only the rules it asks. A rule that you set before keeps its value, also when you pick a preset
or a project on Step 0. When the control record marks a rule as set while the setup
is open, for example after a setup on another page or `conveyor.sh control onboarded`, the setup stops asking that
rule and keeps the step that it shows. The build machine refuses a change from the setup to a rule that
is already set, and the setup shows its reason, such as **land-as is already set; the setup does not change it**.

When all the rules are set, **Setup Wizard** shows the completed steps beside **Setup complete**. Its **Back to Rules**
button shows the Rules view. The card changes no rule. When the project's engine keeps no setup, a line says so in place
of the card.

On a phone, each rule's controls are below its name and help, and the steps wrap.

The setup does not ask for the machine's setting, Reserved cores: it belongs to the build machine. It does not ask for Outside issues, which has one
choice only. The test
command, the product paths and the owner are set during `conveyor setup` (or `/conveyor-belt:setup`) or when you
choose **Add an existing project** in the **Add a project** wizard ([Add a project](#add-a-project)).

## Rules

When the Board refreshes, the first rule in view stays in place even if a rule above it takes more or less space.

When you change a switch or stepper, it shows the new value at once with a spinner ring beside it. On success, a green
check shows for 2.5 seconds. If the build machine refuses the change, the old value comes back and the reason shows
beside the control. A labeled button (such as **Save**, **Apply**, **Export**, **Import**, **Check now**, or
**Merge**) shows a ring and its action word while the request runs, turns green with its result for 2.5 seconds on
success, or becomes **Try again** with the reason beside it on refusal. If a dialog or edit form closes, or you scroll
away, the same status follows in a toast. Host facts and **Undo** stay in the panel's message line.

If the Board gets no answer within the time limit for the change plus 10 seconds, the controls come back on.
This limit also applies when you pause or resume all projects or change the daily limit for the machine.
On the Rules tab, the old value shows until the next snapshot gives the saved value. The Board shows this line.

> No answer from the Board. The change may not have been made. Look at the value again before you repeat it.

You also see this message when you save Test settings or the Card Spine and the time runs out.
If the machine accepts **Pause all projects** or **Resume all projects** but the reply text is lost,
the Board still shows the result and **Undo**.
If you drop entries in Self-heals, the Board lists the waves it finished and names the wave with no answer.
If the build machine accepted an issue from the Tests tab but the reply lost its text, the Board says **Done**
and closes the form. Check the issue list before you file it again.

Until you set up the project, the Rules tab opens on **Setup Wizard**
([Set up a new repository](#set-up-a-new-repository)).

The tabs at the top open **All projects**, **Rules (7 groups)**, **Lanes**, **Presets**, **Setup Wizard**,
**Model Prices** and **Schedules**. Admins can open **+ Add project** to start the project wizard.
The tabs show the daily dollar limit, the rules that differ from the preset, the cards at once, the presets,
the rules to review and the models with no price. The view you choose stays in the address (`?view=`),
so a reload or a link opens it again. Another tab removes `?view=` from the address. A link to a rule (`?rule=`) opens the Rules view at the group of that rule, and
opens the Rules panel if it is closed. A link to a group (`?group=`, for example `?group=automation`) does the same at
that group. `?view=settings` is a second name of the Rules view. **Setup Wizard** opens the setup, also when the project has new rules to
review.
**Set up later** and **Finish** show the Rules view, or the first view with a visible panel when Rules is hidden in
**Customize**. The **Lanes** view
shows the lanes of the project (**Belt & lanes**, below). In the
bar, type in **Search any rule** to go to the Rules view and show only the rules that match, from all the rules, also
when **Modified from preset** was on. The chip
beside the search box opens **Presets**. It shows the preset and version in use. The next chip shows how many rules differ. When you show all
projects, the bar is not shown, and the tab shows all its panels with the project choice.

Under the view buttons, a summary strip shows five tiles: **Active preset**, **Belt & lanes**, **Models & AI**,
**Landing & push** and **Spend & limits**. The tiles show the preset, the cards at once, the Builder and Reviewer models,
where landed cards go and the daily dollar limit. The second lines show the preset version, reserved cores and quiet
hours, Judge and Auto-pick, push settings and the weekly and 5-hour limits. **Active preset** opens Presets. **Belt & lanes** opens Lanes.
Each other tile opens its group in Rules.

For split limits, batch landings, dollar limits, Self-heals expiry and batch size, click **−** or **+** or type
a whole number. In Rules, press Enter or leave the field to save. In All projects, click **Save**.

### All projects

**All projects** shows the daily dollar limit and the update policy for this machine. Each color on the spend bar
shows one project's share. The table below shows each project's own limit and how much of it remains.
The bar turns amber at 80% of the project's limit.
The **Projects matrix** compares priorities, labels to skip, slots, cards landed today, spend, seats and state.
If a project pauses, its row says why and how to resume. If Conveyor cannot read the settings, the row tells you
which command to run. Open a project's Board
or its rules from its row. **Foremen & pending wakes** lists the wakes each Foreman has yet to answer.
**Raise or turn off the limit** in the machine head opens
that view.

- **Conveyor updates**: sets the machine-wide `updates` object in `host.json`
  ([Machine-wide updates](configuration.md#machine-wide-updates)). It applies to `conveyor-machine`, the Board,
  `conveyor-term`, `~/.local/bin/conveyor`, and non-pinned projects. Choose **Auto-update**, **Notify only**, or **Off**,
  plus **Machine channel** (**Stable releases** or **Main**) and **Check interval** (**15 min**, **30 min**,
  **1 hour**, or **6 hours**). Under **Auto-update**, choose **When idle** or **Quiet window**. Enter the start and end
  in your time zone and click **Save window**. Admins also get **Check now** and **Versions, Pin & Rollback…**. Members see
  the controls disabled with a read-only note. If someone changes a setting elsewhere, **All projects** shows
  the new value when the Board reads it.
- **Machine version pin**: shows whether this machine follows its channel or is pinned to one release or commit SHA.
  A pin pauses auto-update until an admin unpins it. Admins get **Pin at current** (pins the running version with no
  restart) when unpinned, **Unpin & resume** when pinned, and **Rollback / Pin specific…** to open the **Versions,
  Pin & Rollback** tab. Members see a note that an admin manages pins.

- **All-projects daily dollar limit**: **Off** or **On**, a `$` field in whole dollars from 1 to 100000, and **Save**.
  With the limit on, type an amount or select $50, $80, $120, $200 or $500. Click **Save** to apply it.
  When today's spend across all of Conveyor's costs (cards, Foreman, lanes, plans, self-heals, research reviews, compare readings and test actions) for every project on the machine together reaches 90% of the limit, no project starts a new card.
  Running cards, Foremen and lanes finish. Picking starts again at midnight, or when you raise or turn off the limit. A bar shows today's
  spend, with a mark at the 90% point, and three measures under it: **Today** "$412.30 of $800.00", **Of the limit**
  "52%" and **The pause comes at** "$720.00". The bar has a warning border when the limit paused the picks. When you save a higher limit, the bar
  leaves the warning color at once if today's exact-priced spend across all of Conveyor's costs is under its new mark. The pause
  counts only the calls
  with an exact price, so a day with estimated steps can pass the mark before it pauses. **Save** is off until you change
  the limit. **Save** runs `conveyor.sh machine daylimit` on the build machine. A line under the bar says what the
  build machine answered. A value that is not a whole number of dollars from 1 to 100000 is not sent.
- **Each project's own limit**: each project, its spend today and its own daily limit (the rule `dayusd`), or Off. You
  set a project's own limit on its Rules panel: **Edit project limit →** on the project's row opens the Rules view of
  that project at **Spend & limits**. Whichever limit is reached first pauses.

The note below the limit shows the default path of the build machine's host file. Each machine has its own `dayUsd`.

### The Rules panel

The **Rules** panel holds the settings. At its top, a line says when each change is saved. In every view of the Rules
tab, the search row shows the last change you made here, with **Undo** when you can undo it.
As an **Undo** of a setting saves, the build machine checks that
no other save changed that setting since your change. This includes the settings in the project's
`.conveyor/project.json`, such as the standing kinds, the split limits and the lists of **Auto-pick models by card
group**. When another save changed it (from another
tab, or with `conveyor.sh`), the **Undo** keeps that save, saves nothing and says so, and **Last change here** shows no
**Undo** for that change. The **Undo** of a lower **Cards at once** puts back the cap and the lanes it closed in one
save: both, or neither. **Undo** asks for a second click when it would skip queued issues. It does nothing if the lanes have changed since.
What happens to that **Undo** shows in the view you are in. In **All projects** and **Setup Wizard**, it shows in the bar. The bar stays until something else is said, also when no **Undo** is
left.

Above the rules is a row of group buttons, **Issue tracker** first, then the seven rule groups. A dot on a group button shows that a rule in that
group differs from the preset in force. Click a group to show its rules under the buttons. Under the group name, a
line shows how many rules and parts it shows, and the project, such as `9 rules · 3 sections · owner/repo`. In a
group, each part of its rules is a card with a heading of its own and the number of its rules that show. You change
each rule there, in its row. Click **?** beside a rule to read its longer help. Type in the search box to
find a rule in all the groups. Type a provider name such as GitLab and click **Open Issue tracker** to edit its settings.
The search reads the group name, the part heading, the rule name, the words under it,
the names of its choices, the rule key and some more words for the rule, such as `budget`, `PR`, `github`, `claude` or
`flaky`. Only the rules that match show, and a group with no match hides. When no rule matches, a line says so. Click
**Modified from preset** beside the groups to show only the rules that differ from the preset in force, in all
the groups. The button shows how many there are. Click it again to turn the filter off: the search, or the group you chose,
shows again. The group you chose, the
search text and this filter stay only while the page is open.

Some rules have an effect only through the rule above them. Such a rule shows indented under that rule. While that
rule is off, the rule under it is dimmed, and a line says why. You can still change it. These are the five limits of
**Split large issues** (in a grid), **Findings the Judge always accepts** under **Judge**, **Merge pull request** under
**Send landed cards to**, **Test files at once** under **Release suite mode**, **Skip Test step at 1 card at once**
under **Run the Test step**, and when and which tests of **Batch pushes after combined tests**.

Each row shows the rule name, one short line on what it does, and its control. A choice of two or more values is
one control, and the value in force is the selected part.

**Issue tracker** (before **Queue & intake**) sets the tracker for the selected project. Projects with no `tracker`
block in `.conveyor/project.json` show as **GitHub**. On Rules, Queue, Tests, On the Belt, Self-heals
and Health, labels that name the issue tracker use each project's tracker from the snapshot (`Jira issue`,
`GitLab issue`, `an Azure DevOps issue`, `Linear issue`, `local issue` for Local Markdown, or `issue` with no name
when the tracker is unknown or a text covers projects on different trackers). Texts about pull requests, checks,
commits, releases, `gh` logins, Conveyor's own bug-filing dialog and Plan's issue controls still say GitHub. So do
**Save a record on GitHub**, the click that removes a label in Queue, and the notes about an issue that was possibly
not filed: these actions use GitHub for every project. See
[Choosing an issue tracker](setup.md#choosing-an-issue-tracker) for the capability comparison table.

- Pick from **GitHub**, **GitLab**, **Azure DevOps**, **Linear**, or **Local Markdown**, or click **Auto-detect from
  git remote** to pre-fill coordinates from `origin`.
- Fill in the provider's connection fields, choose a sign-in method (CLI session, local token store, or environment
  variable), and open **Advanced mapping & defaults** for state maps and optional settings. For **Linear**, choose
  whether to pair a Git forge (**Auto from git remote**) or push plain Git commits (**Plain Git push only (Main)**).
  With **Local Markdown**, `tracker.forge` set to `auto` or `same` also uses the Git remote for pull or merge requests.
- For **Azure DevOps**, the Board shows the preset that matches the state map. Other maps show **Custom**.
  Choose **Legacy HTML compatibility** to turn off Markdown writes.
- Click **Test connection** to check auth, access, labels, and visibility without saving.
  If the Board cannot read credential profiles or running cards, it shows the error above the form.
  Action buttons (**Auto-detect from git remote**, **Test connection**, **Save tracker settings** or **Switch to
  <Provider>…**, and **Remove**) show a spinner ring and **Detecting**, **Testing**, **Saving**, **Switching**, or
  **Removing** while a request runs. On success, the button turns green with **Detected**, **Tested**, **Saved**,
  **Switched**, or **Removed** for 2.5 seconds. Factual results (such as held issue counts or removed profiles) also
  appear in a toast. On failure, the form keeps your values and changes the button to **Try again** with the reason
  beside it.
- You can save a change to the sign-in method or environment variable alone. If you choose **Local token store**,
  enter a token before you save unless the profile already has one for this provider. When you keep the same provider,
  Save keeps settings you set in the project file that have no field on the form.
- The preview separates what saves to `.conveyor/project.json` (no secrets) from what saves locally in
  `$XDG_CONFIG_HOME/conveyor/tracker-auth.json` (fallback `$HOME/.config/conveyor/tracker-auth.json`, mode `0600`).
  Admins can click **Save tracker settings**, **Discard**, or **Remove** on unused credential profiles. Non-admin users
  see a read-only summary with no token inputs, save buttons, or remove buttons.
- Switching `tracker.type` uses a two-click confirmation: the button reads **Switch to <Provider>…**, and the first
  click changes it to **Confirm switch to <Provider> (holds existing issues)**. Conveyor refuses to switch
  while cards run on that project and holds open issues on the new tracker so nothing starts until you release them.
- For a **Local Markdown** project, **Held and queued issues** shows **+ New issue (local)** to open the **New local issue**
  composer drawer. It includes **Title**, **Body (Markdown)**, **Labels**, and **Milestone**, checks the `## Done when`
  section as you type, and lets admins pick **Create in Held** or **Create & Queue**. Clicking any `#N` issue opens
  the inline Local Issue Drawer to view the issue, click **Edit** (then **Save changes** or **Cancel**), **Post
  comment**, **Close issue**, or **Reopen issue**. Local issue reads and edits require admin access.
  The drawer shows when the issue opened and closed and when each comment was posted in your Board time zone.
  Action buttons (**Create in Held**, **Create & Queue**, **Save changes**, **Close issue**, **Reopen issue**, and
  **Post comment**) show a spinner ring and **Creating**, **Saving**, **Closing**, **Reopening**, or **Posting** while
  a request runs. On success, the button turns green with **Created**, **Saved**, **Closed**, **Reopened**, or **Posted**
  for 2.5 seconds. When a result replaces the button (such as **Closed**, **Reopened**, or **Created**), the result
  stays visible in a toast. On failure, the drawer keeps your text and changes the button to **Try again** with the
  reason beside it.

1. **Queue & intake**
   - **Issue filtering**: **Build issues** (the P0 to P3 switches and Follow-ups), **Never build** (area labels),
     **Wait for the issues it depends on** and **Follow-up depth** (1 to 5, 3 at
     first: the card of a follow-up at this depth files no new follow-up; `conveyor.sh control rules
     followupdepth=<1-5>`; a project whose Conveyor does not have the rule shows 3 and the note "needs a newer
     Conveyor", and its buttons do not work).
     A main-red fix card is built whatever the P0 to P3 switches say, by design: held, every card that meets the red
     main would wait for good.
   - **Where new issues start**: **Your new issues start in** (Queue or Held), **Collaborators' issues start in** (Queue
     or Held: `conveyor.sh control start collaborator queue|held`), **Outside issues** (always Held: its one choice
     does nothing) and **Flaky-test issues start held** (On or Off).
   - **Large issue splitting**: **Split large issues** and its limits.
2. **Models & AI**
   - **Reviews**: the review rules of `conveyor.sh control rules` ([Commands](commands.md)). A rule that you have not
     set shows the pack's value, or the default, with a line that says which.
     - **Most reviews per card** (`reviewsmax`). Click 1, 2, 3, 4, 5, 6, 8 or 10, or
       type a whole number from 1 to 50 in **Custom** and click **Set**. The default is 3.
       At `reviewsmax`, Conveyor stops fixing P2 and P3 findings. After a GO or with only minor findings,
       the card goes to its tests and lands. Conveyor groups open minor findings into follow-ups and releases them
       unless a filing rule holds them or sends them to the self-heals list.
       It fixes open P0 and P1 findings and reviews each fix until none remain, except when two
       consecutive rounds past `reviewsmax` keep making no P0 or P1 progress on the files those fixes
       changed (`sameClass: true`). Then Conveyor blocks the card with its patch and findings kept
       (`repeat`) and never lands it. A later change, such as
       a test fix, lint fix or merge, still gets the review it needs.
       The dollar limits (`cardusd` and `issueusd`) still apply. A serious fix that does not hold blocks
       the card for its automatic retry. A failed test that a fix did not repair, a request for your yes
       or a session question can still stop the card.
     - **Least reviews per card** (`reviewsmin`): the least reviews a card with findings gets, with the same buttons
       and **Custom** field. Until then, minor findings do not end the reviews: the card fixes them and gets another
       review. A clean review always ends the reviews. The default is 1. A value over **Most reviews per card** is
       not saved, and the engine's reason shows under the row.
     - **Minor findings end the reviews** (`minorstop`): On, once the card has had **Least reviews per card**, a
       review whose findings are all new and all P2 or P3 ends the reviews, and each `harm` finding becomes a follow-up
       card (non-harm findings go to their list). When no other stop applies (such as **Most reviews per card**), a
       review with a `harm` P2 still gets one fix round per card while the build session is warm. Off, the card fixes
       them and gets another review, up to the most reviews. The default is On.
     - **Why the last 50 cards stopped reviewing**: a chip for each reason, with the count of this project's last 50
       cards that ended their reviews for it: **Clean review**, **Minor findings**, **Limit of <n> reached** (n is
       the most reviews in force), **Repeat finding**, and **Conflict or test fix** (a rebase, a test fix, a lint fix
       or a landing ended them).
   - **Card seats**: the rows **Builder**, **Build prompt**, **Fix session**, **Reviewer**, **Judge** and **Release notes**, in that
     order. The two rules of the Builder's session are directly under the Builder's row:
     - **Build prompt** (`control build-prompt`): **Full** gives each builder all card rules. **Lean** gives each
       builder the short rules and your project's own rules, or the path of a copy of them when they are long. Area rules always stay in the text. Only Claude Code also gets a short system prompt and just the tools Bash, Read,
       Edit and Write. The default is Full. A click on the value
       that is not in force sends it. A card keeps the value it started with
       ([The lean build start](cards.md#the-lean-build-start)).
     - **Fix session** (`control fix-session`): **Resume** or **Fresh**. A review fix or a test fix resumes the
       card's build session, or starts a new session with the same prompt.

     **Builder**, **Reviewer**, **Judge** and **Release notes** are each a CLI installed on the loop's machine, then a
     model, then an effort ([Models](configuration.md#models)). The CLIs are claude, codex, opencode and antigravity
     (`agy`). For opencode, the effort menu of each seat, the Builder too (and a preset's Fix seat and Test fix seat),
     lists minimal, low, medium, high, xhigh and max after **Default effort**. When the seat in force uses its
     default effort, **Default effort** can name it, such as "Default effort (medium)". It names none for an
     opencode Builder or an antigravity seat, as these use no effort by default, and it can name none after you
     pick another CLI. For antigravity, the model menu lists the models that `agy models` shows, such as the Gemini models, and
     the effort menu lists only the efforts that `agy models` shows for the model you pick or type under **Other…**.
     If `agy models` shows no efforts for that model, the menu lists each effort that `agy` takes. If the model you
     pick or type does not take the effort you chose, the effort goes back to the default. When a CLI lists more than
     50 models (OpenCode can list hundreds), the model menu is a find field, "Find a <cli> model". Type a part of the
     name, in any case: the first 12 models that hold it show under the field, then "and N more: type more" when more
     match. Click × to clear the filter and browse the list without changing the saved model. Click a model, or press Enter for the first one, to pick it. To set a model that the list does not have,
     type its full name and press **Save**: the field then shows "(not listed)" under it. A Fix seat and a Test fix
     seat of a preset work the same way. On a phone, the field and its list take the full width of the row. The
     Judge is also On or Off. With **Skip P0/P1** (the default), one P0 or P1 finding skips the Judge for the whole
     review. Conveyor keeps all findings for the fix or for follow-ups after the last review. Select **Judge P0/P1**
     to have the Judge check these reviews too.
     Under **May decline as a rare case**, turn P2 or P3 on
     to let the Judge decline a finding at that level as a rare case. P0 and P1 always stay. **Findings the Judge always accepts** lists the
     finding kinds the Judge accepts every time. A seat is saved only when you press its **Save**. While a seat has a
     change that is not saved, the row shows the model in force: the label **In force**, then the measures **CLI**,
     **Model** and **Effort**. A model that the CLI does not list has "(not listed)" after it, and then the line also
     shows when the seat has no change.

     **Release notes** is **On** by default. Conveyor writes notes when a card lands. It skips review follow-ups. Each part of a split issue gets its own notes.
     Select **Off** to stop these calls for this project. The Board saves the switch (`rules.relnotes`) at once.
     To set the `relnotes` seat, pick a CLI, model and effort, then press **Save**.
     To use a light model again, pick **Default** in the CLI menu and press **Save**.
     With **Default**, the Board leaves effort unset. Conveyor uses no effort for Antigravity and **low** for other CLIs.
   - **Automatic model routing**: **Auto-pick models by card group**.
   - **Accounts**: **Card account** and **Review account** pick the accounts ([Accounts](#accounts)).
   - **Self-heals**: the models of the two buttons of the Self-heals tab, **Run check now** and **Run
     comment fix**. The card lists five rows (count **5**): **Check: first reader**, **Check: second reader**, **Fix:
     fixer**, **Fix: judge** and **Fix: larger model**. Search rules matches each step row on its own. Each row uses
     the same CLI, model and effort menus as **Builder**, **Reviewer** and **Judge**. The CLI menu lists **Default**
     (with the step's default model) and each installed CLI. When you pick **Default**, the model and effort menus stay
     disabled (**Default model** and **Default effort**). When you pick a CLI, the model menu lists only that CLI's
     models and **Other…** for a custom name. When a CLI lists more than 50 models, the model menu is a find field. The
     effort menu lists the efforts for that CLI and model (for Antigravity, the efforts `agy models` lists for that
     model). A fix step's default uses the pack's model if set. Other steps use the defaults in `control-defaults.json`
     ([Self-heals fix](configuration.md#self-heals-fix)). Changing a menu marks the row
     **Unsaved** and sends nothing until you click **Save** (`conveyor.sh control heals <step> [<cli>] <model>
     [<effort>]`, or `default`, [Commands](commands.md)). **Cancel** discards the draft and restores the saved menus.
     **Undo** restores the previous step setting with conflict checking. If the build machine names no models yet, each
     row says so. The setup does not ask these rows.
3. **Belt & lanes**
   - **Belt concurrency**: **Cards at once**. It counts every card on the belt, in any step, a card that waits too. A
     card that lands or pushes, or has landed or pushed, does not count. The machine's test slots limit tests. The
     **Cards building** tile of the head line gives the same count. Under it, **Lanes** shows the lanes in short: the
     starting shape they are, or **Custom**, and the kinds of each lane, such as **Card 1: 2 kinds · Card 2: open**
     (the first six lanes, then how many more). Click **Open the Lanes view** to change them.

     The **Lanes** view shows **Cards at once**, **Quiet hours**, the kinds, the lanes and the queue. Click **+ Add lane** to raise
     **Cards at once** by one. **Lanes** shows one
     lane for each card at once, up to 100, with the kinds of card that each lane can start
     ([Lanes](configuration.md#lanes)). The lanes
     fill a row and go on to a new row when they do not fit. A change on Lanes, and its Undo, changes only the lanes
     it changes on the screen. Each other lane keeps the kinds the project holds for it: a lane past those shown, if
     the project holds more lanes than Cards at once (`conveyor.sh control lanes`), and a lane given kinds after the
     Board last read the project. A starting shape sets each lane shown, so a lane that had kinds before the Board
     read the project gets the shape too. On a screen 720 px wide or less, the lanes stack, one lane to a row, so each
     kind shows its full name and its ↑ ↓ × buttons.

     **The queue now, through these lanes** uses the lanes you see in Rules or in the preset editor. If you open a
     lane, a higher priority card that waited for a lane can start first. The preview shows the cards in three parts,
     each with its own heading: **1. Would start now**, **2. Waits for an open slot** and **3. Stays in the queue (no
     lane runs its kind)**. A part with no card is not shown. A part whose cards are all past the cards listed shows its
     first card. Chips above the parts count the cards of each part, such
     as `1 starts now`, `2 waits for slot` and `1 stays in queue`. No more cards start than Cards at once less the cards
     on the belt. A card in its land step does not count while it is actively landing, though it keeps its lane. A landing
     card that is waiting on main or another card still counts. When you lower Cards at once below the
     cards on the belt, a free lane that would start a queued card says that the belt is full.

     **Quiet hours** sets a daily window in your time zone (including overnight windows such as
     `22:00-06:00`) when Conveyor starts no new cards. Running cards finish. Clear the field and save or press **Off**
     to clear it. Conveyor stores both quiet hours and the update window in UTC. Check the local times after a clock change.
   - **Host resources**: **Reserved cores** shows the cores that card work does not use. Type a count or use **−** and
     **+** to preview a setting that keeps the highest-numbered cores free. **Default** previews zero.
     Copy the setting into the [host file](configuration.md#cores-kept-for-you) to apply it. Keep a list there
     if you want to reserve specific cores. The row also links to the Tests page, which holds the
     test limits.
4. **Testing & checks**
   - **Card checks**: **Lint check** runs lint before each review and at landing.
     **What the review will check** is On by default. Turn it Off to skip the scan of past findings
     and leave this section out of build and review fix prompts. **Stop a card's tests at the first
     failure** is On by default. On, a card's test step ends at its first failed case, and the step names the test
     files that did not run. Off, the step runs every case that it selects. A release runs every case with either
     setting. Conveyor turns off early stopping while main is red, for a main-red fix card, after GO and after a
     last review that leaves no P0 or P1, but it keeps off flaky cases and files that
     passed before with the same inputs ([Which tests a card runs](configuration.md#which-tests-a-card-runs)). **Run tests
     in the Test step only** is Off by default. On, the rules that a card's sessions get do not tell them to run
     tests. The rules say that the Test step runs the tests, and that a session reads the result of the last Test
     step. A session cannot run a test command. Off, the sessions get the usual rules and run the tests of their
     change. The row **Run the Test step** sets the rule `testskip` ([Which tests a card
     runs](configuration.md#which-tests-a-card-runs)). Its help says that with Off, a card lands after its review, and
     only the tests of its own sessions run. It is On by default, and On is `testskip=off`: a card's Test step runs
     the tests of the change. Off is `testskip=on`: a card's Test step runs no test, and the run of its tests before its
     first review does not run either. The card lands after its review, and its test line says that no test ran. The
     track of each card of the project shows five steps, with no Test step, unless its Test step failed or is in work.
     **Skip Test step at 1 card at once** is Off by default. On (`teststep=solo`), Conveyor skips the card's own tests
     while Cards at once lets only one card run. Hidden tests still run. When the limit rises, the Test step runs again.
     On the belt, a card whose Test step is skipped under either rule shows the
     Test step as skipped and "waiting to land" in Test and Landing, until a new Test run starts. The build and fix
     sessions still run their own tests. Conveyor refuses **Run the Test step** Off while Run tests in the Test step only is
     on, and it refuses **Skip Test step at 1 card at once** On while Run tests in the Test step only is on. So
     while **Run tests in the Test step only** is On, the **Off** button of **Run the Test step** and the **On**
     button of **Skip Test step at 1 card at once** are off. While **Run the Test step** is Off, or **Skip Test step
     at 1 card at once** is On, the **On** button of **Run tests in the Test step only** is off. The row of such a
     button says which rule stops it, and the pointer on the button shows Conveyor's reason. A project whose Conveyor does not have the rule shows the row with no
     choice selected and both buttons off, with "needs a newer Conveyor".
     **Card Spine**, under **Skip Test step at 1 card at once**, shows the setting `test.cardSpine` in `.conveyor/project.json`: the
     test files that the Test step of each card runs ([The Card Spine](configuration.md#the-card-spine)). Its chip
     shows the number of files and their total run time, such as "28 files, 96 s", or "Not set". A project with no test
     file shows "No test file found". **Choose files**, or **Change** when the Spine is set, opens the list of the
     project's test files on main. A test file that main no longer has is not in the list, and **Save** does not add it. Each file has a box and its run time, or "no run on record". The time of a Spine file is its
     median time in the suite runs. The time of another file is the median of its last runs. The boxes of the Spine
     files are checked. Type in **Find a test file** to show only the files whose path has that text. The list shows
     200 files at a time, and **Show more** shows 200 more. Under the list, "Picked" gives the number of files checked
     and their total time. The total is in the warning color when it is more than 120 s, because each card waits for
     these tests. The boxes you change stay as you set them until you click **Save** or **Cancel**. A box you did not
     change follows the Spine, also when the Spine changes in another tab. **Save** sends only the files you added and
     the files you removed. Conveyor runs them as one `conveyor.sh tests spine add <test file>... remove <test file>...`,
     with the same checks as in a terminal, and does not commit the pack. Until Conveyor answers, you cannot change a
     box or click **Cancel**. The row shows the new list at once. When Conveyor refuses a file, the row shows "Not
     saved:" with the reason, and the Spine does not change: no file is added and no file is removed. When the Spine
     is set and **Run the Test step** is Off (the rule Skip the Test step is on), no card runs the Spine, and the row
     shows the warning chip "The Spine is set, but cards do not run it: Skip the Test step is on". Click it to go to
     **Run the Test step**. A project whose Conveyor does not give the Spine to the Board shows no Card Spine row.
   - **Release test suite**: **Test files at once** is the most test files a parallel release suite runs together. The
     default is 2, and the next parallel run reads it. A **Run full test suite** or **Push landed** run holds at most
     this many test slots, its test files and their test cases together. If the number is above the machine's test
     slots, the row says the suite runs at the slots ([Releases](releases.md#a-release-from-the-board)). On a devbox
     or a Linux box, the row says the suite machine's slots cap it. **Release suite mode** is how a release runs its
     test files when its press asks no other: **One by one** (the default) or **In parallel**. **Release suite runs
     on** is a drop-down menu that picks the machine a release's full suite runs on: **This machine** (the default),
     **GitHub Actions**, **Namespace Devbox** or **Linux box over ssh**. Card test steps stay on the build machine. A
     change saves at once, and Undo puts the last one back. Only an admin changes it, because the release commit goes
     to that machine. Picking **GitHub Actions** adds or merges nothing by itself. With **GitHub Actions** chosen,
     these rows show below it:
     - **Set up GitHub Actions** (shown first below the menu while setup is needed, running, or just finished): when
       the workflow file is not on the default branch, it shows "The release suite cannot run on GitHub yet." with **Set
       it up**. When the file is older than Conveyor's template, it shows "The workflow file is older than Conveyor's."
       with **Update it**. Both buttons open a dialog with the file from `suite-machine workflow show` and explain that
       it adds the file through a pull request, merges that pull request, and runs one short test job. **Cancel**
       changes nothing. Confirming runs `suite-machine workflow add`, merges the pull request that it opened (with the
       same checks on branch, file, and head commit), and runs the full check to start the test job, with no second
       click. The row shows each step (**Workflow file added**, **Merged into <default branch>**, **Test job passed**),
       progress through the Board's inline feedback, and at the end "GitHub Actions is ready. Release suites run
       there." When a step fails, the row stops there with the reason and **Try again**, which continues from that step
       and reuses an open pull request. When the repository's rules block the merge, the reason says so with **Open
       pull request**. If you close or redraw the page during setup, the row shows the state that the check reads and
       offers **Continue setup** (starting at the merge for an open pull request, or at the test job after the merge).
       When Actions is off for the repository or the login cannot run these steps, the row names what is missing in
       place of the button. Only an admin can press the button; a member sees it off.
     - **GitHub machines at once**: a stepper that sets how many GitHub machines split the test files, longest first.
       Standard Linux machines are free for a public repository; a private one uses its Actions minutes.
     - **Workflow file**: the status of `.github/workflows/conveyor-suite.yml` on the default branch (**Not in this
       project**, **Update ready**, **In pull request #n**, or **On main**).
     - **GitHub connection**: chips for **Actions on** (or **Actions off**), **Login ready** (or **Login missing**),
       and **Test job passed** (or **Test job running**, or **Test job failed** with **Open job**), beside **Check
       now**. The Board runs a read-only check when it shows GitHub Actions, and **Check now** runs the full check.
     When everything is already ready on load, **GitHub machines at once**, **Workflow file** (**On main**), and
     **GitHub connection** show without the setup row.
     On a devbox the row
     shows the Namespace login, the box to use, the size with its CPUs, what happens after a run, the box (its tag, or
     the devbox you named, and when a run last set it up, or "set-up time not kept" until a run has) and its tools.
     **Use** lists the devboxes of your account, which the check reads, and **A new box for Conveyor**. Pick a box you
     already have when your account is at its devbox limit, and the suite runs on that box. Pick **A new box for
     Conveyor** to run on a box that Conveyor leases by its tag, as before. The Board reads the login with a check
     when it shows the devbox. This check never leases or creates a box. When you are not logged in, the row shows
     the command `devbox login` to run in a
     terminal on the build machine, and **Check the box** stays off. The Board reads the login again with each
     refresh, so the button comes on after you log in. For a Linux box, type the **ssh target** and the **Folder
     there**, then press **Use this box**. **Check the box** stays off while you edit the target and has not saved it. When you type the saved target and folder again, it comes on.
     **Check the box** shows each line of `suite-machine check` with "ok" or "missing". When the host does not run the
     check, the row shows its reply one line a row, with **Copy the reply**. For a devbox with a box named, the check
     reads the account's list and does not ask for a box. With no box named, only an admin who presses **Check the box**
     can lease a box under the tag. This can create a box. A missing tool shows **Set up now**,
     which is off until Conveyor can run `.conveyor/test-machine.sh` from the Board ([Where the suite
     runs](releases.md#where-the-suite-runs)). **Nightly whole-suite test** is **Off** by default. When it is
     **On**, the loop runs the pack's `test.main` on main beside the cards, on the pack's schedule. When it is **Off**,
     the loop runs none, and the release check (`release-prep`) and **Run full test suite** still run the suite
     (`conveyor.sh control rules nightly=on|off`; [Configuration](configuration.md#the-control-record)).
5. **Landing & push**
   - **Approvals & publishing**: **Approve visible changes**, **Auto-push landed cards**, **Send landed cards to** and
     **Merge pull request**.
   - **Pre-push verification**: **Test before a push**, **Batch pushes after combined tests** and **Push tests run on**.
     **Push tests run on** picks where the tests before a push run: **This machine** (the default) or **GitHub Actions**
     (`conveyor.sh control push-tests-on local|actions`). With **GitHub Actions** picked, a child row shows **Ready**
     and **Open Release test suite** once the release suite's GitHub Actions setup is complete; otherwise it shows
     **Set it up** to run that same setup. On GitHub, Conveyor sends the landed commits to the temporary branch
     `conveyor/push-test` after the privacy check passes, runs the same selected test files with the release suite's
     workflow and machine limit, and deletes the branch after the run. A public repository uses free Actions minutes;
     a private repository uses its own minutes. When GitHub does not start the run or its result cannot be read, the
     push waits on Live Floor with GitHub's reason, retries at the project's `pushRetry` time, and never moves to the
     build machine by itself; the push card offers **Try again** and **Test on this machine this time**
     (`conveyor.sh push-now --local`). While tests run there, the card offers **Open on GitHub**, **Cancel push** and
     **Push anyway**, and both stop buttons also cancel the GitHub run.
   - **GitHub checks**, for a project on GitHub: **Check each card on GitHub**, **Only for cards that change**, **Cards
     waiting on GitHub at once**, **Checks after a push**, **Repair a failed check** and **Deployment test before a
     release**.
6. **Spend & limits**
   - **Usage & dollar guards**: **Pause at the weekly Claude limit**: Conveyor starts no new card when your weekly Claude
     use reaches this percent. Beside it, the measure **Used** shows the use now, with a bar.

     **Pause at the 5-hour Claude limit** is **Off** by default. Pick a whole percent from 1 to 100 or select **Off**.
     When an account reaches this share of its 5-hour limit, Conveyor starts no new card, even if the weekly guard is off.
     Cards already at work continue.

     **Card dollar limit**, **Issue dollar limit** and
     **Project daily dollar limit** ([Dollar
     limits](configuration.md#dollar-limits)). The card and issue limits are Off, $5, $10, $20, $50 or $100. The daily
     limit is Off, $50, $100, $200, $500 or $1000: near it, no new card starts until the next day, or until you raise
     the limit or set it to Off. A different limit in force shows as one more choice. To review an amount before you save it, click
     **Other**, type a whole number of dollars from 1 to 100000 and click **Set**. The row does not send a different
     value, and shows the range. A click on Off or on an amount closes the field. On a phone, the field and **Set**
     show under the choices.
7. **Automation & Foreman**
   - **Foreman acts without asking & Skip GitHub issues**: the rules of Foreman acts without asking, **Requested
     fix**, **Review follow-up**, **Release check**, **Fixed block** and **Auto-retry review findings**, each On or
     Off. Then the switches of Skip GitHub issues for, **Tests page actions** and the other switches for cards with
     no GitHub issue, each On or Off.
   - **Self-heals & maintenance**: **Self-heals expiry** (the days an entry of the Self-heals list can go unfixed and
     unseen before it leaves the list. A **Real bug** does not expire), **Auto-file docs sweeps** (On or Off: `conveyor.sh control rules
     docsweeps=on|off`), **Batch card size** (the most entries one batch card or docs sweep card holds,
     from 1 to 20, set with `conveyor.sh control rules batchsize=<1-20>` or in the row),
     **Auto-file harm batches** (On or Off: `conveyor.sh control rules harmbatch=on|off`. On, the loop
     files a harm batch card for each area of the Self-heals list with no open harm batch card. The card holds parked
     harm entries, at most the Batch card size) and, under it, **Auto-file self-heals batches** (On or Off: `conveyor.sh control rules
     healbatch=on|off`. On, the loop files a Self-heals batch card for each area of the Self-heals list that has ready
     entries that are not harm batch entries and no open card holding one of those entries for that area. A card filed by
     hand with harm batch entries alone does not block it. The card holds those entries, at most the Batch card size).
     These two rows show the
     Batch card size in force.

You set the order of the issues in **Held and queued issues** on **Queue** (**Held & Queued**): **Move up**, **Move down**, or a drag. Its
Queue column also shows each pinned card ID at its place in the pinned order, with **Move up**, **Move down** and
**Unpin**. It shows a pinned card ID only while that card is in the queue and the Board's filter keeps it: a card that
started or landed does not show there. The Queue count includes the pinned card IDs, and shows "N of M" when the
filter hides some. **Move up** and **Move down** move it past the pinned issue or card ID next to it. A pinned issue that
waits on another issue shows after the issues that are not pinned. When you sort the columns, the issues keep the
sort and have no **Move up**, **Move down** or drag: choose **Column order** to move them. When you drag a card that
only you hold from Held onto the sorted Queue, the Board queues it without setting a new place in the order, and any
pin it already has stays. A card held by a label, a split, a rule or another hold stays in Held, and the Board says
why. The pinned card IDs show
first and move only past each other. The pin of an issue goes when its card lands or the issue closes. It stays while
that card files its review follow-ups, and while a follow-up card with no GitHub issue waits: that card gets the
issue's place in the order.
Each of these moves, and **Order first** in **All open issues**, sends all the pins of the order that the Board has with
the new order, also the pins that it does not show, for example of a card that landed. If the build machine has other pins, for example a pin set in another tab that the Board does not show yet, it
refuses the move and changes nothing: the line says "the pins changed since this order was worked out". Move the issue
again once the Board shows the new pins. **Undo** of one of these, or of **Order first** in **All open issues**, puts back only the issues that change moved,
pinned or unpinned. A pin that you set in the other panel or in another tab of the Board after that change stays.
**Order first** of an issue that is already first and that you do not hold changes nothing, so it has no **Undo**. Pick the project of the change before you click its **Undo**.
While a change is sending, the Board and the Rules panels turn off their buttons for that project only: pick another
project to change it at the same time. A queue order or **Unpin** also waits while another Board or Rules change is
still pending for that same project, and shows "Wait: the build machine did not answer the last change yet." until
that change finishes. A pending change in another project does not block it. An answer, a refusal or a failure that
comes after you picked another project
does not replace the line of the project on screen while that line has an **Undo** or a change of its own is sending.

**Order first** also queues each selected issue that only your hold keeps back, as **Queue** does.
If the Board cannot read which issues the host still holds after a step, **Order first** stops and keeps your selection.
**Undo** also stops if the Board cannot read which holds the host restored.
The steps the host accepted stay in effect. Check the issue list before you continue.

Conveyor does not build a held issue, pinned or not. These holds stay: the hold of a split issue, the hold on an issue that someone
outside the project opened, and your hold that came back when someone changed the issue after your release. That hold
stays even when it comes back while **Order first** is still queueing issues. The line
after **Order first** says how many of the pinned issues are still held. **Undo** of that **Order first** holds again
the issues that it queued, then puts back the pins. It does not hold an issue that you queued in another tab while
**Order first** was still queueing issues, or an issue that another tab held or queued again before **Order first**
read that batch's record, and it leaves those issues unnamed. It also does not hold an issue that you held or queued
again in another tab after **Order first** read that batch's record: the line after **Undo** and **Last change here**
name each issue that **Undo** sent to hold again and the host skipped. An **Order first** that
an older Board saved in **Last change here** has no **Undo**, as that **Undo** cannot do this check. The tag **Pinned, still held** on a row of **All open issues** and
on a card of **Held and queued issues** shows an issue that has a pin and that you still hold. Conveyor does not build
it until you queue it.

The other rules save when you change them. A setting changed there shows its new value at once. A value the host
refuses goes back, with the refusal beside it.

**Model prices** shows what each model in use costs, in dollars per million tokens, where each price comes from, and
how to change it. It is one list for all projects on the machine, whichever project the header shows. Conveyor prices
each step of a card with the prices in force when it ran. So a price that you save does not change the cost of earlier
steps, unless the model had no price then. Each release updates the built-in prices.
With no cache write price, a 5-minute cache write costs 1.25 times the input price. A 1-hour cache write costs twice
the input price. A price shows up to 4 decimal places.

- One tile for each seat: **Builder**, **Reviewer** and **Judge**. A tile shows the model of that seat, its ID, its
  input and output price in large figures ("$4 in", "$20 out"), and its cache read and cache write prices. A chip
  shows where the price comes from: "Built-in", "Set here" (your price, for every project), "Set in" with the name of
  the project (the price in the pack of the project that you see, which wins there) or "No price" (each figure is a dash). Two seats on one model show that model in both tiles. A seat with no model says "no model set".
- **Models in use** lists the seat models and says how many models in use have no price. In each price table,
  the bar shows the output price. **Est. card** compares models for a card with 100,000 input tokens,
  10,000 output tokens and no cache. A dash means the price is unknown.
- **Also ran in the last 30 days** has one line for each model that this project's card sessions used and that no seat
  has. A model that the Tests step or the research lane is set to, and that no card session used, is in the fold
  below. Click the model name to see its ID, marks, other IDs and fast mode details.
- **N other models, not in use** is a fold. Open it to see **Find a model**, **+ Add model** and the first 8 models.
  Type a model's ID, display name or one of its other IDs in **Find a model** to see up to 40 models that match. The
  fold lists first each model that a seat or the project's model list offers with no price
  ([Models](configuration.md#models)), then **Claude**, **OpenAI**, **Antigravity** and **Other** models by family,
  newest first, then the models that OpenCode can run on the build machine.
- **Antigravity** lists the Gemini models that antigravity (`agy`) runs. An `agy` model ID that ends in an effort, such
  as `gemini-4-neon-high` or `claude-opus-5-5-high`, has the price of its model, `gemini-4-neon` or `claude-opus-5-5`.
  A `claude-` model ID with a dot between digits, such as `claude-opus-5.5`, uses the price of its dashed ID,
  `claude-opus-5-5`. When Google changes a model's price on a given day, a step has the price of the day it ran, and
  the Board shows today's price.
- A model ID that card sessions used and that no model or alias prices is a line under **Also ran**, with "No price"
  and its session count. Needs you counts it ([Models](configuration.md#models)). A model that a seat is set to, or that
  ran in another project, a lane or the Foreman, shows "No price" too. Its tile or line has **This is…**, which marks the ID as a known model: pick the model (the Board picks the
  likely one first). **Add as new model** opens Add model with the ID filled in. An alias of a model with no price,
  or of a model with only its provider, has no price too. A seat on that alias, or card sessions that used it, show
  the alias, not its model. An alias of a fast mode with no price of its own counts as unpriced when offered. A
  built-in fast mode price counts only while its model has no price of yours. When that fast mode's model has a
  price, a seat on the alias shows the fast mode at twice its model's price, and card sessions that used it count on
  that model. When its model also has no price, the seat or sessions show the alias. When an unpriced alias is in
  your list, its tile or line has **Not <model>** in place of these buttons. It takes the alias off that model. If the ID has a built-in priced mapping, removing your alias restores
  that mapping and prices the ID, so its unpriced line goes away. If the ID still has no price, its tile or line then
  shows **This is…** and **Add as new model**.
- A model's fast mode is a line in its tile or open line, with **Edit :fast**. A fast mode whose model has no price
  has a tile or line of its own. A seat that is set to a fast mode, by its ID or by an alias, shows the fast mode's
  price in its tile, and **Edit** changes that price. When card sessions used that model at its
  standard price, the model is a line under **Also ran**.
- An OpenCode model says where its price comes from: "As OpenCode reports" (the default), "Set here" (**Set my
  price**; **Back to OpenCode's** undoes it), or the price of a known model, when you mark the ID with **This is…**.
  An OpenCode model that you add with **Add model** is like any added model.
- A model with an entry in a project's pack has the note "Set in" with the name of that project and the prices in that
  pack. That price counts for that project alone. **Use the machine's price** takes the entry out of that pack, and
  Undo puts it back. **Edit** and the other buttons change the list for all projects. When a pack does not read, a line
  at the top says so.

**Edit** opens the price in place, in its tile or line: the display name, other IDs, and the four prices
(Input, Output, Cache read and Cache write, each "$ per 1M"). **Save** saves the changes and **Cancel** drops them. A
price set here has **Reset to built-in**, which puts back the built-in price. When built-in prices change,
Conveyor recalculates stored card costs. When two seats have one model, a change
shows in both tiles at once. Your price wins over the built-in price for every prompt size, in step costs and in the cost of
the day. For example, **Reset to built-in** restores the higher rate for GPT-6.3 Astra prompts over 272,000 tokens.
With your own price, fast mode costs twice that price until you give it a price of its own with **Edit :fast** and
**Save :fast**.
**Reset :fast** takes that price off: fast mode costs twice your price again, or the built-in price when the model
has no price of yours. The button shows that price. **Remove :fast price** also takes your fast mode price off. It
shows on each fast mode price of yours, and beside **Reset :fast** when the fast mode has a built-in price. A step priced from your price says "priced from your
override" on its cost line. A step whose tokens could not be read in full can get an estimate
([Estimates and gaps](units.md#estimates-and-gaps)). The Board counts it with the priced steps, and puts `~` before
each cost that includes an estimate (`~$4.12`): the head tiles, Cost, Metrics,
Landed, the Belt and a project's cost today. Metrics also tells how the estimate was made on the step's cost line. A step that gets no
estimate, because its model has no price or no step of its kind with an exact price ran on its model in the last 30
days, has no price.

**+ Add model** adds a model that the Board does not know: its ID as sessions report it, a display name, a provider,
and its prices. "Same price as…" copies the prices of a known model. **Save model** saves it. You cannot add an ID that is an alias of
a model in your list: first open **Edit** on that model and remove the ID from its Other IDs. When the ID
belongs to a model with no line of its own (a fast mode, or a model with no price), there is no **Edit**
and no Other IDs: remove the ID with `conveyor.sh prices alias <model> remove <id>`. An added model is priced like a built-in one, has
an "added" mark when its line is open, and has **Remove**.

Other IDs (aliases) are for a model that comes back under another ID, for example through a proxy or another
provider (`anthropic/claude-sonnet-4-6`). A session with an alias is priced as its model and shows the model's display
name on the Board. A new display name does not change the model's ID. When two projects give one ID different
display names, a card shows the name from its own project.

Your prices, added models and aliases are saved in the host file (`prices` in `~/.config/conveyor/host.json`,
[Model prices for the machine](configuration.md#model-prices-for-the-machine)). Each project uses a change at its next
snapshot. Each change has Undo. Undo puts back the old value only when the list still holds the value your change left. When another save, for example from another tab, changed it after your change, Undo keeps that save and
tells you why it did nothing.

**Approve visible changes** is a switch per project, Off by default. On, a card whose change customers or staff
will see stops until its issue has a `Visible change approved:` line, or a parent issue that it inherits the yes from
(follow-ups and split slices) has one and the review says that the change is part of the change approved there. A card with no GitHub issue stops until its card has that line, or until it inherits a parent's yes as above. Approve in
Needs you adds the line to the issue, or, when there is no issue, to the card. Off, the reviewer still checks
the visible change the issue describes and any conditions on your approval. An unmet condition is a finding.
Conveyor posts any difference the reviewer reports on the issue when the card lands.

**Send landed cards to** is **Main** or **Pull request**. Until you set it, it shows the pack's `push.landAs`. Main pushes the
landed cards to the default branch. Pull request pushes them to the branch `conveyor/landing`, and one pull request
from there collects them until you merge it. The tab then says "one pull request from conveyor/landing collects the
cards; merge it to close their issues" ([Land as](configuration.md#land-as)).

**Merge pull request** is **Button**, **Release** or **Idle**. Until you set it, it shows the pack's `push.prMerge`. Button
leaves the merge to you, with **Merge the pull request** in **Push & Checks** on **Live Floor**. Release merges the pull request when you make a release.
Idle merges it when no card is on the belt and no issue or card with no GitHub issue can be picked. When **Test before a push** or **Batch pushes
after combined tests** is on, the test files
changed by its cards must pass first, when the pack can run one test file at a time ([Merge PR](configuration.md#merge-pr)).
Beside the choices, the measure **Merged** shows the choice in force, such as "when Conveyor is idle".

**Test before a push** is a switch per project, with buttons **Test before push On** and **Test before push Off**. On, before each push Conveyor runs the test files changed by the
landings since the last push, those that failed in that push, and (for cards without an issue that left their tests
to the push) the test files linked to their changes. A file that fails holds the push. Off, a push runs no test first, and the tab says
"off: a push runs no test first". While **Batch pushes after combined tests** is on, its tests still run before each
push, and the tab says "off: Batch pushes after combined tests is On, so its tests still run before each push". The switch shows the pack's `push.check` (on in a new project) until you change it
here. Your change goes in the control record and wins over the pack
([Which tests a card runs](configuration.md#which-tests-a-card-runs)).

**GitHub checks** shows for each project on GitHub, also before you choose anything. You set up all of it with choices:
no field asks for a path, a check name or YAML. Only an admin can change these rows.

- **Check each card on GitHub** runs a workflow on GitHub for each finished card before it lands. **Set it up** opens a
  dialog with two kinds of choice: **Make a new check**, or one of the workflows that the project has. A new check runs
  on Linux, Windows or macOS, as you choose; Linux and Windows are chosen at first. **Show the file** shows the new
  file, or the change that Conveyor makes to your workflow. A workflow that needs no change shows whole. The dialog also
  says what the check costs.
- **Set it up** in the dialog is the one confirmation. Conveyor then adds the file through a pull request, merges it and
  starts one test run. It also brings the merged file to the project's checkout on the build machine, so the next card
  has it. The row shows each step, and you can close the page meanwhile. The check applies to cards only
  after the test run passes. When a step fails, the row shows the reason, and **Try again** continues from that step.
  A test run that ends later than the test time limit after its start does not count, also when it succeeds. The time
  that GitHub needs to begin the run counts too. If it still runs at the limit, it is cancelled. **Try again** starts a new one, but only when the
  last one has ended on GitHub. Until then the row says what it waits for. A setup that you start anew never uses an
  earlier test run. **Cancel** changes nothing.
- When the check is set up, the row has a menu to use another workflow or turn the check off. If
  the workflows could not be read on GitHub, the row shows the error, and **Read again** repeats the read. **Only for cards that
  change** limits the check to the folders you pick with **Choose folders**; a card that changes no file there lands
  with no GitHub run. A file or folder that you pick matches by its exact name, also when the name has `*`, `?` or `[` in
  it. **Cards waiting on GitHub at once** sets how many cards wait for GitHub at the same time.
- **Checks after a push** lists the checks that must pass on GitHub before a release and before an automatic merge.
  **Choose checks** opens a list of the checks that GitHub reported on the last commits. Your choice replaces `push.ci`
  from `.conveyor/project.json`. When checks are chosen, the row also has **On** and **Off**. **Off** makes this machine
  use local tests only, and changes no file. If you remove the last check while the switch is **On**, no release and no
  automatic merge can start. The row says so, and **Off** stays there. When a chosen check fails on the pushed commit, Conveyor wakes the Foreman
  once for that commit.
- **Repair a failed check** files one fix card when a check fails after a push. It also lets Conveyor repair a card
  whose own check fails ([GitHub checks settings](configuration.md#remote-ci-checks)).
- **Deployment test before a release** keeps the workflow that deploys to staging and tests it. In its dialog, **Let
  Conveyor write it** starts one agent session, which reads how the project deploys. When the file is ready, **Set it
  up** on the row opens its summary, also when the row already uses another workflow. If GitHub does not have a key that the workflow needs, the dialog names the key.
  **Add the key on GitHub** opens the GitHub page for it in a new tab, and **Check again** looks for it. Conveyor never
  sees the key. **Set it up** adds the file that the dialog shows: if the file was written again since you opened the
  dialog, the setup stops, and **Try again** opens the new file. When the agent finds no staging target, the
  dialog says so. You can also use a workflow that the project has.

**Batch pushes after combined tests** is a switch per project, Off by default. Off, Conveyor pushes each card when it
lands. On, the cards that land wait until the combined run is due. Then Conveyor runs the tests on main, also when
**Test before a push** is off, and pushes the cards together when the tests pass. A file that fails holds every card,
and the push line names the landing that broke it. If the file failed before those landings too, the push line says
that and names no landing. While the switch is on, the tab says "on: the tests run even when
Test before a push is Off, and a file that fails holds every card". Below the switch, **After N landings** makes the
run due when that many landings are not pushed, and **At** makes it due at a time in your time zone. **Changed files** runs
the test files changed by the landings, those that failed in the last push, and (for cards without an issue that left
their tests to the push) the test files linked to their changes; **All files** runs every test file of main
([Which tests a card runs](configuration.md#which-tests-a-card-runs)).

**Lint check** is a switch per project, On by default. On, the pack's lint commands run on each card's change before
its review, and before its landing unless the last pass still stands ([Lint](cards.md#lint)). Off, no lint command runs, and the tab says "off: no lint command runs, and cards
land with no lint check". Under the switch, the tab lists the pack's lint commands, each as code, then "on" and the
files it reads, each as code: the first 3, then a button "N more" that shows the others. The list stays open when the tab refreshes, until its
files change. A command with no files says "no files". You
cannot change them here: they are set in the `lint` field of `.conveyor/project.json` ([Lint](configuration.md#lint)).

**Split large issues** has three settings per project: Off, Shadow and On. On is the default for a new project. A project that set the rule keeps its setting. Shadow records what
the Judge would split a large issue into, and builds the issue whole. The tab says "shadow: the verdict is recorded,
and the issue is built whole". On files the slices as follow-ups and as sub-issues of the issue, and holds the issue
as their umbrella until all its slices are closed. On files no slice, and builds the issue whole, when a slice of
the issue's grown change that you opened is still open or when it cannot read the open follow-ups of the issue. Off checks no issue ([Split large issues](configuration.md#split-large-issues)).

Under **Split large issues** are five rows, one for each limit: **Split an issue at this many Done-when items**, **Files
named**, **Areas named**, **Characters** and **Files per slice**. They show for each setting of the rule. With the rule
On or Shadow, an issue that reaches one of the first four limits goes to the Judge. **Files per slice** limits each
slice, not when an issue is split: the Judge is told to keep each slice to this many files, tests included and
documentation (`*.md`) left out. With the rule Off, the limits have no effect, and they show dimmed.
Each row shows the limit in force and says "set in the project files (.conveyor)" or "default". Type a number to set the limit in
`.conveyor/project.json`. **Use default** removes the limit from the pack, and the default counts again. Each click
does the same as `conveyor.sh split-limits`. With an older Conveyor on the build machine, the tab shows no limit rows, or only the first four.

**Auto-pick models by card group** has two settings, Off and On. Off is the default. With On, Conveyor records
each card's group, its builder and the Judge's choice of seats. The card uses those seats for the build and review.
A seat you set for the card always wins. With On, the row shows
the three seats side by side under the setting (one under another on a narrow screen): **Builder**, **Reviewer** and
**Judge**. Each seat has a box with the models that it is set to now, and a table of the models that the Judge can give
the seat. In the table, choose the lowest and the highest effort of each model (**Any** for no limit), or click
**Remove** to take a model off the list. The **Add a model** menu under the table lists the other models from every
installed CLI, antigravity models too. The effort menus of a model show the efforts of its CLI. For an antigravity model,
they show only the efforts that `agy models` lists for that model, or each effort that `agy` takes if it lists none.
A saved effort that the model does not take shows with "(not taken)" after it. **Save** sends it, and the seat is
refused until you choose another effort. One **Save** and one **Cancel** serve the three seats, and both are off until a seat changes, with "Unsaved
changes" beside them. **Save** sends each seat that changed, and no other. **Cancel** puts back the saved lists. If you
leave the tab, the changes stay until you save or cancel them. A seat with no model in its table shows **All models, any
effort**, and **Save** removes its list
([The judge's choice of seats](configuration.md#the-judges-choice-of-seats)). A
card shows its seats in one list ([Settings for one card](#settings-for-one-card)). The **Cost** panel counts the split check in the cost of a card.
For today and the last 7 days, it shows tokens and dollars for **Cards only**, **Foreman**, **Lanes**, **Plans**, **Self-heals**,
**Research reviews**, **Compare readings** and **Test actions**.
The last row adds those sessions to the cards in view. Only cards count toward card and issue dollar limits. Both daily dollar limits count all of Conveyor's costs.
If the Board cannot write `outside-cost.json` to a build machine, or the file is missing or unreadable, Health shows an **Outside cost** warning and daily limits count cards and local spend records until it reads.
If some requests have no price, the Board marks the session cost for this limit week as partial.
The Board reads Foreman and lane sessions on this machine. It gets the other session costs from each
project's snapshot on the build machine. If a snapshot lacks these costs, the Board shows a warning.
The token counts include cache writes and exclude cache reads. The Board reads Claude, Codex, Antigravity and OpenCode logs for
current and former Foreman sessions and lane work folders, including the Foreman's own Codex folder.
It also counts non-interactive Codex, Claude, Antigravity and OpenCode runs that a Foreman or a lane starts from a shell command, in any folder, including child sessions of those runs.
A run matches when it starts during the command or within 60 seconds after the command ends. A background command ends when its task ends, and a command with no end yet stays open while its session lives.
The command must name the CLI, or for Codex and Claude the run can work inside the Foreman's checkout or the lane's worktree.
When two starters match, the one whose checkout or worktree holds the run's folder wins; else the one whose command started last wins.
Each run counts once. Calls recorded in Conveyor's own spend files stay out here.
A Foreman of a group counts once for the first project of its group. Card worktrees stay out of outside rows, and CLI runs started by hand outside those commands stay out.
An Antigravity call with no model takes the model of the call before it in that session.
If you set a price for the model of an OpenCode call, or mark the model as another one, the call uses that price from then on. Other OpenCode calls use their reported cost when it is positive. They use the price table when the cost is 0 or missing.
If one call has no price, the row still shows the sum of the priced calls beside a chip counting the calls with no price.
If one session cannot be read, only its own part shows a warning and the known sum stays visible.
Conveyor records usage after each OpenCode or Antigravity Foreman call and each plan, self-heal or test action call.
If you stop a Self-heals check, Conveyor counts the calls that reported usage. Calls with no record stay out of these rows.

In **System › Cost & Judge Replay**, **Cost today** and **Cost, last 7 days** show the full Conveyor total with a split by kind on hover.
**Cost today** also shows what Claude and Codex sessions cost across all projects on the machine that runs the Board. The line names the machine.
It includes requests outside project folders. If there were no requests today, the Board hides the line.
If the Board cannot read all requests, it shows a warning. An unused CLI needs no session folder.
**Limit week** appears under the seven-day cost. A green **Landed** chip
marks each landed card in the table. **Retried** has a warning chip. **First review GO** appears beside the spend figures.
It shows the share of reviewed cards that passed on the first review and landed in the last 7 days.
The tile appears only if a reviewed card landed in that period.
Under **Landed in the last 7 days**, the tiles count cards that landed after 1, 2, 3 or more than 3 reviews.
**Unpriced steps** lists the steps that the figures leave out. Chips show how
many steps each figure leaves out, such as **1** today. **Per card, last 7 days** is a table with a row for each card: **Card**, **Status**, **Runs**, **Today** and
**7 days**. On a phone, scroll the table sideways to see all five columns.
The **Cost** panel then shows **Cost by card group and builder model**: one row for each group and
builder, with its cards, the spend per landed card, the share of cards that landed with no retry, the review rounds
per landed card and the cards still open. The spend is all the steps of those cards, also the steps of the earlier
blocked, stopped and retried cards of the same issue. A card is still open when it is on the belt or blocked; a card
that you retried or stopped is not. When one of the steps has no price, the spend is "unknown" ([Pick settings](configuration.md#pick-settings)).

Below that table, the project name follows **Judge replay**. The heading also shows the model, effort, time and review count of the last replay.
The ring shows how often the two judges agreed. The bars compare the cost of the replay with the cost
of the recorded judge on the same reviews. The panel counts findings with no answer and reviews left out.
When reviews were left out, a reason block **Left out** says why. Each finding where the
rulings are different shows its issue as a link, then the ruling of **The recorded judge** and the ruling of **The
replay**, each as a chip, and the replay judge's reason in a reason block. Choose a model and an effort, then click **Estimate the cost**. The panel shows the estimate, and **Run the
replay**. Click it two times to start the replay. Only an admin can start a replay. The result shows in the panel when the replay ends ([Judge replay](configuration.md#judge-replay)).

The **Foreman acts without asking** rules turn each standing kind of yes on or off ([Standing yes](foreman.md#standing-yes)).
All are Off until you turn them on. **Auto-retry review findings** On: the Foreman's watcher tries again, once for each
issue, a card that its review blocked because a fix did not hold, and the Foreman gets no wake for it. A retry that fails still wakes the Foreman, with the
reason.

The part **Foreman acts without asking & Skip GitHub issues**, under **Automation & Foreman**, has five switches of
Skip GitHub issues for, one per kind of card and
per project: **Tests page actions**, **Foreman orders**, **Review follow-ups**, **Release fix cards** and **Split
parts**. Each is Off by default. Off, that kind of card files a GitHub issue. On, it starts its card at once, with no
GitHub issue ([Cards with no GitHub issue](cards.md#cards-with-no-github-issue)). The first switch is described here: Off, an action on the Tests page that makes a card files a GitHub issue, and the belt
builds that issue as a card. The tab then says "off: an action on the Tests page files a GitHub issue, and the belt
builds that issue as a card". On, the action files no issue: it starts its card at once. The switch covers each such
action: Build on an Optimize plan, Optimize with this verdict, Rewrite as a direct check, Split it, Fix failures, Fix the waiting, Fix hollow cases, Make it run,
Make it run alone and Delete it. From a shell, `conveyor.sh control rules testissues=off` turns the switch On, and
`testissues=on` turns it Off. A project that set this switch before it moved keeps its choice.

**Foreman orders** On: a change that you order the Foreman to make (`foreman.sh ask <project> card <title> <body>`)
starts a held card with no GitHub issue. Off, the command files an issue and holds it. **Review follow-ups** On: each
follow-up that a review files is a card with no GitHub issue, and the card names its parent. Off, each follow-up is
filed as an issue. One follow-up holds all the findings of a card that are filed the same way, 8 at most
([Declined findings and follow-ups](cards.md#declined-findings-and-follow-ups)). **Release fix cards** On: the fix card of a red release suite starts with no GitHub
issue, and the suite starts again once each fix card has landed and its change is in the commit the suite tests. Off, it is an issue. **Split parts** On: the parts of a split issue
are cards with no GitHub issue under the umbrella issue. On the belt, in Needs you and in Landed, such a card shows as `Split part of #<umbrella> (<n> of <of>)`: part `<n>` of the `<of>` parts. When the build machine does not give the part's place, the card shows as `Split part of #<umbrella>`. Off, they are issues. From a shell, the switches are
`conveyor.sh control rules foremanissues=off`, `followupissues=off`, `releaseissues=off` and `splitissues=off`. As
for **Tests page actions**, `off` turns the kind On, and `on` turns it Off.

The switch **Flaky-test issues start held** is Off by default. The loop can pick a new issue for files that fail
before a push or in its hook and then pass alone. When the switch is On, Conveyor holds the new issue until you
release it. If the file already has an open issue, Conveyor adds a comment. A flaky-test issue
that Conveyor files for a case that failed in several places is not held by this switch, but while new issues start
held (`conveyor.sh control start held`), it starts held as any new issue does. From a shell,
`conveyor.sh control rules flakyheld=on` turns the switch On, and `flakyheld=off` turns it Off.

A card with no GitHub issue builds, is reviewed, is tested and lands as other cards do
([Cards with no GitHub issue](cards.md#cards-with-no-github-issue)). In **Landed Today**, its row keeps its title, its
steps and its result, and **Card text** shows the text that it came from, formatted: headings, lists, bold, code and
code blocks. A code block shows its language and its number of lines above the code, and a number on each line. Click
**Wrap** to wrap the long lines, and **No wrap** to scroll them again. **Copy** copies the code without the line
numbers. A **Likely** or **Uncertain** chip marks what the session did not verify, and a finding's level and ID at
the start of a line show as chips too. Other markup in the text shows as typed. When Conveyor has no text for the card, **Card text** shows
"no text".

Split parts have no **Save a record on GitHub** button. Other cards show it if they landed a commit, Conveyor still has
their record and they have no issue of their own. Beside the button, the row says: "Makes a closed issue with this
card's text and commit, so you can find it on GitHub later. It does not start new work." For a split part, click the issue number in its name to open the parent
issue. The name stays plain text if the Board has no repository address. A part filed earlier keeps its
**Filed as** link. **Save a record on GitHub** files an issue with the title and text of the
card. When the text has no Done-when section, Conveyor appends one that names the card and its commit on main.
Conveyor closes that issue at once with a comment that names the commit, because the work
is already on main. The row then links the issue. A card that shows **Already fixed** landed no commit, so its row has
no **Save a record on GitHub**. The card of an issue that Split large issues split shows **Split, not built**, not **Already
fixed**: its slices must land before Conveyor closes the issue. The line under it says "Split into" and names the
slices: the issues filed, or the card ids when the slices are cards with no GitHub issue. A split part shut with `conveyor.sh shut <card id> --done` shows **Already on main**. It has no
commit to push, so its row has no **Save a record on GitHub** either.

### Rules presets

The **Presets** panel is the first panel of the Rules tab, above the **Rules** panel. It holds every preset on the
machine ([Rules presets](configuration.md#rules-presets)).

A preset holds the rules of the Rules tab: Cards at once, Lanes and whether lanes lend themselves, the seats (builder,
reviewer, judge, Tests, fix and test fix), the Card account and the Review account, Release suite runs on, where new
issues and a collaborator's new issues start, and the rules of each group, including Never build. It never holds
the settings of one card, or the held, released, forced or pinned issues. **Apply** keeps an account that the host
file does not list, a seat whose CLI is not installed and a devbox for Release suite runs on when this machine has no
`devbox` command or the account has no devbox of that name. Only an admin changes Release suite runs on: a member's
**Apply** and **Put back the preset** keep it, and a member's **Undo** of an apply that changed it is refused.

The line **Preset in use** shows the preset that this project has applied, or **None**. When you changed a rule of the
preset after you applied it, the line counts those rules and shows **Put back the preset**. The count excludes
rules that Conveyor no longer uses. When the preset is no
longer in the list, the line names it by its id and says **no longer in the list**. When it is a preset that is no
longer a built-in preset, such as `solo`, the line says **no longer a built-in preset**. Such a preset has no card in
the list and is not in the **Change preset** menu, so you cannot apply it again. **Put back the preset** still works.
The buttons **Save as new preset**, **Export these rules**, **Import** and **New preset** follow.
If an export or import times out, the Board says it cannot read the answer from the host. Your rules stay the same.

**Overwrite** saves the rules of this project over one of your presets. Choose the preset in the menu after **New
preset**. The menu shows only your presets. A built-in preset is not in it. Until you choose a preset,
**Overwrite** is off. The first click asks again and names the preset. The second click saves the rules as the next
version of the preset. The preset keeps its 20 newest versions, and a save after the 20th removes the oldest. The line above the list then says "saved <repo>'s
rules over <name> as version <n>". When another save made a newer version of the preset since the page showed it, the
Board shows the reason that the host gives and changes nothing. When you have no preset of your own, **Overwrite** is
not shown. On a phone, the menu and **Overwrite** are on a line of their own.

The list of presets is on the left. Type in **Find a preset** to show only the presets with those words in the name or
the description. **All**, **Built-in** and **Saved** choose the kind, and each shows its count. Each preset is a card.
A card shows the name and version, a **Built-in** or **Saved** chip, an **Active here** chip when this project uses the preset, all of
the description, model chips in the colors of their programs, and up to 4 chips for rules such as "2 cards", "Start: Held", "Target:
PR" or "$20/card". It also shows the changes of the preset against the rules now (**Same as now** when it has none)
and **Used by**: the projects on this machine that use it. When **Show** picks one project, it leaves out the names of
other projects and counts them (such as "1 other project"). Click a card to pick the preset. A long list scrolls in its
place.

A card of your preset also has **Delete**, and so has your preset on the right. A built-in preset has no **Delete**.
The first click asks again and says how many projects use the preset. The second click deletes the preset. A click on
**Delete** does not pick the card. When the preset is open on the right, it closes. The line above the list then says
"deleted the preset <name>". The editor of your preset has its own **Delete**, which does the same.

The preset that you picked is on the right. In a wide window, it stays in view while you scroll the cards. A table
shows each rule that the preset changes, under the same 7 groups as the Rules tab, with the value
now and the value with the preset. When **Apply** cannot change a rule, its row shows the value of the preset and the
reason. For **Release suite runs on**, the Board asks the host if **Apply** changes it. **Apply** is off while the
Board waits. If the Board cannot read the answer, it keeps the current machine. Pick the preset again or reopen
the panel to retry. **Also apply to** lets each other project's
host decide for its own machine. When the preset has fewer lanes than this project, the **Lanes** row names each
lane with kinds that **Apply** removes, as "removes Card 3: Test fixes". Clear the box of a row to keep that rule as it is.
**Apply** writes the changes to this project. Nothing
changes until you press it. Once the build machine saves the write, the **Last change here** line above the list says
what changed, with **Undo**. When the build machine refuses the write, that line does not change and keeps any earlier
saved change and its **Undo**. After **Undo** succeeds, the line says what was undone. The line stays after you reload the page. **Also apply to** applies the preset to the other projects
on this machine too, each with its own write and its own Undo. When you pick another project, or when a project joins
or leaves the Board, the **Also apply to** box is clear again. **Edit** opens your preset in the editor. A built-in preset has **Duplicate to edit**, which opens a copy. **Export**
downloads the preset file, and **Copy the command** copies the `conveyor.sh preset apply` command. The file can name
an account and the machine of the release suite: read it before you share it. **Used by** lists the projects that use
the preset, counting other projects when **Show** picks one.

**Presets on this machine**, under the list, shows each project on this machine (or only the project that **Show**
picks) and the preset that it uses.
**Rule Drift** shows how many rules differ from the preset version that the project applied. A project
with no preset shows **Custom rules**. Choose a preset in the menu of a project and press **Change preset**. This
applies that preset to that project with none of its rows cleared, and with its own **Undo**. As with **Apply**, the
build machine still keeps any rule it cannot change, such as a refused test-rule pair or a seat whose CLI is not
installed. The row shows the new preset when the build machine answers. A later change to that project, such as `conveyor.sh preset undo`, shows at the next
refresh.

The editor opens on the right, in place of the preset that you picked, and shows the rules under the same 7 groups. Each group name shows how many of its rules are in the preset. Click a group name to close or open its rules. In the editor, each rule shows its name and what it does, as on the Rules tab, with its own control and an **In preset** box. The control of a rule that is not in the preset is off: select **In preset** first. A line under the name shows the preset that it is
a copy of, its version and the projects that use it (counting other projects when **Show** picks one). When you edit your preset, the title is "Edit preset: <name>",
and a count shows how many rules you changed. **Save as version N** saves your changes as the next version. If another
save made a newer version since you opened the preset, the host refuses the stale draft, saves nothing and tells you to
open the preset again. **Save** saves a new
preset, and **Save as new preset** saves a copy of yours. **Discard changes** closes the editor and saves nothing.
When **Release suite runs on** is a Linux box over ssh, the save buttons stay off until you type an **ssh target** and
a folder in **Folder there**. **Namespace Devbox** starts from the devbox of this project, with the **Size** and **Use**
menus of the Rules tab. When this project has no devbox, it starts as a new box of the default size, and the save gives
it the tag and idle stop that `conveyor.sh control suite-machine devbox` gives a box. **Lanes**, **Never build**,
**Project daily dollar limit** and the accounts have the same controls as on the Rules tab. These controls change
the preset, not the project. When the preset holds **Cards at once**, it keeps only the lanes that the editor shows for
it. When it does not, a save keeps all of its lanes. A
**Fix seat** or **Test fix seat** with the **Default** CLI can name a model alone. A preset can hold settings that have
no row in the editor. A line names them, and a save keeps them as they are.

In a narrow window, the preset that you picked shows under the list. When the presets file cannot be read, a line
above the list says so, and the list has only the built-in presets. When you have no saved presets yet, a line above
the list says "No saved presets yet."

### Schedules & Automations

Open **Schedules** in the **Rules** tab (`?tab=rules&view=automations`) to manage gate-checked scheduled automations
for the active project. Each schedule runs a shell **Gate command** in a detached worktree of `HEAD` before any model
call. Exit `0` runs the read-only investigation and passes the gate output as evidence. Exit `1` skips the run at `$0`. Any
other exit code marks the run as **Gate failed · $0**.

The list on the left shows each schedule's name, cadence, CLI and model, output action (**Findings → Plan** or **File
1 held issue**), and last status chip (**Findings**, **Skipped · $0.00**, or **Gate failed · $0.00**). On narrow
screens (`700px` and below), the list and detail pane stack in one column.

Select a schedule to inspect its settings and run history:

- Admins can click **New schedule** to create one, edit cadence (`daily` or `weekly`), time, timezone, CLI, model,
  effort, daily budget, gate preset or custom **Gate command**, prompt, and **Output action** (**Findings report
  (Open in Plan)** or **File 1 held issue**), then click **Save**.
- Admins can click **Run now** to run the gate and schedule immediately, **Pause** or **Resume** to toggle scheduled
  runs, and **Delete** twice to confirm deletion of the schedule and its history.
- Run history shows each run's status chip, cost, duration, trigger, short commit SHA, and findings summary or error.
  Completed findings runs show **Open findings in Plan**, which opens the Plan tab with the report prefilled in the
  brief composer and files no issue.
- Non-admin viewers see read-only schedules, gate commands, and run findings. The Board hides **New schedule**,
  **Save**, **Run now**, **Pause**, **Resume**, and **Delete**.

## Queued cards with no GitHub issue

Some cards wait to be picked and have no GitHub issue, for example review follow-ups and docs sweep cards
([Cards with no GitHub issue](cards.md#cards-with-no-github-issue)). You find them in **Queue forecast** and **Held and queued issues** on
**Queue**. Each one shows its kind, for example "Review follow-up of #12", and its title.

- **Queue forecast** counts them with the issues. A card that is ready counts in "ready to build". An unheld card that
  waits for a release, with no skipping rule and no dependencies, is in none of the Queue forecast counts or lists.
- The dollar forecast prices only the queued issues. When a dollar forecast is known and cards with no GitHub issue are
  ready, the line says how many issues it prices and how many cards it does not price. When no dollar forecast is known,
  the line shows only "Forecast for the queue: not known." with no counts.
- **Skipped by rules** counts the same issues that **All open issues** shows as Skipped by a rule, and the cards that
  a rule skips.
- **Builds next, in this order** shows the cards that are ready, at their place in the pick order.
  A repair of main can go first. An urgent retry can go before **Start now** when another card waits for it.
- **Waiting on another card** hides or shows the list of cards that wait. Each one says what it waits on.
- **Skipped by project rules** shows each card that a rule skips, with the rule.
- The Held column of **Held and queued issues** shows the held cards in the group **Held cards with no GitHub
  issue**. Each has a **Waiting for release** chip. Open **Held Intake** in **Needs you** to release or shut it.
- Under its issues, Queue shows **Cards with no GitHub issue to build next (N)**. This group lists review
  follow-ups and other cards, such as parts of a split issue, that can start. With **Column order**, Conveyor lists
  them in pick order, and a card that you pinned comes first. When you choose another sort, the list uses that sort
  instead. The Board's filter applies to these rows too, and the count shows "N of M" when the filter hides some.
  A group with no card does not show. When Queue has no issue but a card to build next, it does not show "Nothing
  queued". When the filter hides every issue and card in Queue, Queue shows "Nothing queued
  matches the filter". Each follow-up row
  shows the card's finding: its level as a chip, its ID (E1, E2 and so on) as a chip when the finding has one, its words, and
  the file and line at the end. Under it are the card's kind, the project and the **Follow-up** chip. Other cards in the
  group show their title, with their kind and the project under it, and no **Follow-up** chip.

When a list has more than five of these cards, they are one row with their count. Click the row to see them. When the
Board cannot read these cards, it shows the issues and the line "Conveyor could not read the cards with no GitHub
issue." When GitHub does not list the open issues, Queue forecast and the Held column still show these cards. `/pulse` shows how many of
these cards wait.

## Held issues and dependencies

**Held & Queued** lists **Up Next, Build Order** above **Held Back**. The numbered rows show the issue,
priority, area and state above the title. Click a row or press Enter or Space on it to open the
**Issue Inspector** below it. Do the same to close it. On a narrow screen the inspector opens in a drawer.

**Held Back** groups issues by the reason they wait. Empty groups stay hidden. Choose a group in **Status** to see its issues.

- **Parents of parts** lists parents from a plan, a split or `parts --new`. The tag says **Parent: closes when its parts land**.
- **New, not released** lists issues that wait for their first release. This includes issues the Foreman filed and issues from outside the project.
- **Held by you** lists issues you held on the Board or with `conveyor.sh control hold <issue>`.
- **Held again after an edit** lists issues someone changed after you released them.

If the record does not say who held an issue, the Board shows **Held**. In **All open issues**, the state filter
uses the same names for new issues, issues you held, issues held again after an edit and holds of unknown origin.
Choose **Parents of parts** to find held plan parents.
Other reasons include **Held by a label**,
**Skipped by a rule** or **Waiting on #N**. "Waiting on" shows a yellow **Waiting** chip, then each issue as a link to it.
An issue in another repository ("owner/repo#7", or "repo #7" for a repository of the same owner) is a link to that
repository's issue. Each issue that the snapshot
gives a state for shows that state as a chip after it, for example **blocked** in red. A wait is a yellow chip:
**waiting for a yes** is one chip, and a state that names what that issue waits for ("waiting for #5, owner/repo#2")
shows a **waiting for** chip, then each issue as a link and each card by its name. An issue name that the Board
cannot read, such as "tools #0", shows as plain text. A wait that names no issue or card, such as "waiting for a
fresh issue list" while that issue files its follow-ups, is one chip. A
card that waits on more than 3 issues shows 3 and an **N more** button that shows the others in the line. A list
that you opened stays open when the Board updates. Another list with the same issues stays closed. A rule that
skips an issue shows its name as code. "Why an issue is held, and how to free it", in the **? Why held** popover above the filters, says where to change each. It names the rules that skip issues: Build issues and Never build, on the Rules page.
With the rule **Auto-push landed cards** off, or while a landed card is in a push, an open issue whose card landed is
not work to build. All open issues shows it as **Landed, not pushed**, and the count of open issues names it apart.
"Holds keep N issues back" does not count it, and the row of its parent issue shows it as landed. The push closes it.
An issue whose card landed and was pushed, and that stays open only for Done-when items that are not met, does not
wait for you. Held Back shows it after the other issue groups (before **Held cards with no GitHub issue**,
when there are any), in the group **Landed, open for unmet items**, with the chip
**Landed, open for <n> item(s)**. **All open issues** shows the same chip, and **Queue forecast** does not count it as
skipped by a rule. The count of open issues names it apart, and "Holds keep N issues back" does not
count it. The issue stays there when GitHub refuses the comment that names its items. When something else also holds
the issue, such as your hold or a label, it stays in the group of that hold, with the same chip.
**Skipped by a rule** shows only when a rule is named. An issue whose hold reason is unknown or names no rule shows
**Held: reason not known**.
An issue whose first hold reason is an existing card that landed, is blocked or was stopped (other than one in
**Landed, open for unmet items**) is in the group **Already has a card**. When another hold also applies, such as
your hold or a label, the issue goes in that hold's group instead. The line under **Already has a card** says what
the group holds, and the chip on each issue, such as **Card landed**, says which card state it has.
After **Queue** in All open issues, the row says "Queued: this shows in about a minute." until the next snapshot has it. A row
that you queued by removing its label says "Label removed: it goes into the queue in about a minute." instead. If
the host refuses, the row shows the reason.
An issue that someone outside the project opened shows **Opened by someone outside the project: release it to build
it** in place of **Held by you** ([The control record](configuration.md#the-control-record)).
If you hold a new issue by hand, it moves to **Held by you** even if nobody released it first.
Choose **Queue** or run `conveyor.sh control release <issue>` to release it.
An issue that Conveyor held again because someone changed its text after your release shows **Changed by @login after
your yes: read it again to build it** ([Held again after an edit](configuration.md#held-again-after-an-edit)).
When Conveyor reads the open issues and a held issue is closed, it leaves the held list (a number above every open
issue stays, as it can be newer than the list). When a closed issue is reopened, it comes back in **Held Back**
if Conveyor read the open issues while it was closed. If Conveyor did not read them in that time, an issue you already
released stays released. Use **Queue** or `conveyor.sh control release <issue>` to release a reopened issue again.

A card that Conveyor held again after an edit shows the warning chip **Changed by @login after your yes: read it again
to build it** in Held Back and a **Show the change** button in its **Issue Inspector**. The button shows the text at your release (**At
your yes**) beside the text now (**Now**), each one row for each line, with **Copy the text**. On a phone, **At your
yes** is above **Now**. In the Control Tower, the two texts show side by side as a diff: each line is
beside its line, a changed line is marked, and the right side is **Now (edited by @login)**. Click it again (**Hide
the change**) to close them. Read
the new text, then
use **Release hold** in the **Issue Inspector** to release the issue again.

If an issue will stay in **Held Back** after you release your hold, the **Issue Inspector** says
“Release hold. It stays held:” and lists the remaining reasons, such as **Held by a label: hold**.

**All Open Issues** shows one line per issue on wide screens. Point to a title that ends in an ellipsis
to see the full title. Use **Anyone**, **You**, **Collaborators** or **Outside** to filter by who opened
the issue. The address keeps your choice after a reload. Sort by **Opened by** to list outside issues first,
then issues that collaborators opened, then yours.

Press `/` to search **All Open Issues**. Filter by state, priority, label, area or who opened the issue.
**Select all visible** checks the matches. **Invert** switches their checks. Issues you checked before you
filtered stay checked. **Clear** clears all checks. The action bar stays in view as you scroll through
the issues. It counts the issues each action can take.
**Hold** counts issues you do not hold. **Queue** counts your holds except split umbrellas.
**Order first** leaves out issues under construction. **Retry** counts blocked cards and takes two clicks.

The sort of **All open issues** opens on **Age**, newest first. Its choices are **Age**, **Issue #**, **Priority**,
**Area**, **State** and **Opened by**. **Ascending** lists the whole view: **Age** newest first, **Issue #** lowest
number first, **Priority** P0 to P3 and **Area** A to Z. It lists **State** and **Opened by** in the order of their
filters. **Descending** reverses the whole list, including the groups. A new sort starts at **Ascending**.

Rows with the same key sort by age in the same direction: newest first in **Ascending**, oldest first in **Descending**.
Rows with the same time sort by issue number: highest first in **Ascending**, lowest first in **Descending**. A row with
no opening time stays last in **Age** in both directions. A row with no area stays last in **Area** in both directions.

In **Umbrellas**, press `/` to find a parent or split issue by number or title. **Has Blocked** shows rows with a
blocked part. **Not Closed** shows GitHub parents with parts that landed but are still open. The progress bar
counts done parts. Green shows parts that are done, blue shows parts under construction and red shows blocked parts.
Open a row to see each part and its state. A split part with no GitHub issue shows its card id and name.
**Select all visible** checks the parts of matching rows, including folded lists. Use **Queue held parts** to release
your holds (or held card parts by card id). Press **Retry blocked** twice to retry the blocked cards (by card id for
card parts).

An issue that [Split large issues](configuration.md#split-large-issues) split is the umbrella of its slices. It stays
in Held until each slice lands, and then Conveyor closes it. Its card says "Split into #a, #b; closes when they land"
and lists each slice with its state as a chip: landed, building with its step (for example "building: testing"),
blocked, waiting or held. A part of a parent that the parent's row shows as landed is landed here too. Each slice number is a link to its issue. The umbrella has no **Queue**, and
a drag to Queue does not release it: queue its slices, which keep their own **Queue**. An issue that waits on an umbrella says so, as "Waiting on #12 (its slices
#20, #21)". Each slice is a link to it. More than 3 slices show 3 and an **N more** button that shows the others in the line. When the slices are cards with no GitHub issue, the compact row shows **Split · N parts** (or **Split · done**), and the **Issue Inspector** shows **Split into parts** and "waits
for <n> parts" with their card ids, and has no **Queue**. Each card id is a chip. The card ids are the slices that the umbrella
waits for: a slice whose current card you shut with a plain `conveyor.sh shut <card id>` is not in the list. A slice
that a grown slice was cut into stays in the list until it lands, and so does a slice whose card Conveyor shut. While the split holds the umbrella,
`conveyor.sh control release <umbrella issue>` of a split into GitHub issues refuses it and changes nothing, as does a **Queue** pressed on the Board
before it showed the split, and a release that names the umbrella with card ids: it says "#<umbrella issue> is the umbrella of the split of card <card id>", and you queue its slices instead.
When the slices are cards with no GitHub issue, **Order first** refuses the umbrella in the same way. A plain release saves your release on the umbrella, which stays held, and releases each slice
that the umbrella's hold held: it prints one line for each slice with its card id. A slice that waits on another slice that has not landed stays held by that wait,
and its line says so: it is picked after that slice lands. A slice that has a hold of its own, or whose card waits for your yes to a visible change, stays as it is, and its line says why. A slice whose card is blocked on a slice that was shut without landing stays blocked: its line names that card, and you retry it or shut the slice. A shut slice that the umbrella still waits for has "(shut)" after its id. The umbrella is
in **Parents of parts**. **All open issues** shows **Split into parts**. If you held it before the split, it keeps your hold too. When each
slice has landed, it says "each slice landed", or "each slice landed or was shut"
when you shut one. If a slice's landed commit is not on the default branch (`defaultBranch` in `.conveyor/project.json`),
the Board can still show that line, while the loop keeps the umbrella open and names the umbrella and that slice in its
log as not landed.

In **Queue Forecast**, **Ready to build** and **Held** show how many GitHub issues and other cards each
count includes. Below the cost estimate, each group has its own box. A yellow line marks the issue
where Conveyor expects to pause at the weekly limit. If the issue is beyond the list, the warning
appears above it. Under **Builds next**, select issues to **Hold** or **Order first**.

The waiting list opens with the forecast. Type an issue number in **+ Add dep #** and click **Add**.
Use **×** to remove a dependency. On a skipped issue, **Rule →** opens Rules.
The list shows each waiting card with the cards it waits
on, as "waits on #12 (testing), #13 (landed)". A review follow-up waits on its parent's `Depends on:` lines when
Conveyor cannot read them, as "waits on the Depends on: lines of #7, which Conveyor cannot read".
Conveyor keeps a closed parent's lines for five minutes. If you edit them, a pick in that time can still use the old lines.
The **Wait for the issues it depends on** row sets the guard On or Off. With it Off,
each waiting GitHub issue that nothing else holds or skips has **Queue anyway**, which asks once and then sends `control force`.
If another hold applies, the waiting list shows it too. For example, a new issue that still needs its first release
shows "also new, not released". Waiting cards with no GitHub issue have no **Queue anyway**.

Select a card in **Up Next, Build Order** or **Held Back** to open its **Issue Inspector**, which has **Depends on…**: type or pick open issues, or remove one (×). The host
writes the issue's `Depends on: #N` line on GitHub (`conveyor.sh control depends`). It refuses a self-dependency, an
issue that is not open, a cycle, or an issue whose card already runs.

The **Issue Inspector** also has **Start now**, at every screen width. On a phone, the row of each card that can start
in **Up Next, Build Order** and **Held Back** also has **Start now** at the end of its buttons. Use it to build one issue next.
If quiet hours, low disk space or the daily limit for all projects stops picks, the pause line and the reply to
**Start now** tell you why.
Click it. It shows "Click again to start #N now". Click it again: the Board sends `conveyor.sh control now` for the
issue. For an issue held only by `no live benefit`, the first click sends `conveyor.sh control now` right away. Queue replaces the button with **Waiting for a pick, asked 5 s ago** until the first step appears.
Live Floor shows the same message beside the issue number at the top of **On the Belt**.
The seconds count from the time Conveyor accepted the request. A second request leaves the time and place unchanged.
While release tests hold the card, both pages show **Waits for the release tests of 1.70.0**
with the version under test. Conveyor starts ready requests side by side in the order you made them
while slots are free. Split parts and follow-ups wait their turn too.

Conveyor releases the issue and builds it at the first pick with room for it, before the queue order. Room is
a free slot under **Cards at once**, or else a slot beyond it. Only a few **Start now** cards run beyond **Cards at
once** at a time. When that many already run and no slot under **Cards at once** is free, the issue waits for a slot to free. The line above the Held and Queue
columns says this rule. It does not promise a pick, because the Board cannot see each slot that is in use. When the
Board shows that many **Start now** cards beyond **Cards at once**, the line also says that the issue starts ahead of the
queue, in the order you asked for **Start now**, and what frees room: fewer running cards than **Cards at once** (for
example after you raise it or enough cards end), or one of those **Start now** cards ending. The
umbrella of a split has no **Start now**. An issue that waits on
an open issue in its `Depends on:` lines has none either, unless `control force` sent it past them. When Conveyor
refuses the issue, the line above the Held and Queue columns shows its message. **Pause all projects**, a paused or
stopped project, a loop that does not run, the weekly-limit guard and the daily dollar limit still stop the pick. In that case the line says
which one stops it and how to start the picks again.

A card with no GitHub issue also has **Start now**, in the group **Held cards with no GitHub issue** of Held and in the
groups of Queue. It shows `Click again to start <card id> now`, and the second click sends `conveyor.sh
control now` with the card id. A card that waits on an open issue has no **Start now**. When the card takes a slot
beyond **Cards at once**, its Card Inspector shows "beyond the cap: control now" and the card id.

### Select several issues

In **Held & Queued**, press `/` to search. Filter by status, priority, area or label. Pick a sort and
use **↑ Asc** or **↓ Desc** to reverse it. **? Why held** explains eight reasons an issue can wait.
**Select all visible** checks the rows loaded in the matching groups, including folded groups.
**Invert** switches those checks. **Clear** clears all checks, including rows hidden by a filter.

Every actionable row in **Up Next, Build Order** and **Held Back** has a checkbox on the left, with no Select mode
to turn on first. Rows of cards with no GitHub issue and pinned card rows have checkboxes too.

- Click a row's checkbox, or focus the checkbox and press Space or Enter, to check or clear that row. Clicking the
  row body of a GitHub issue opens it in the **Issue Inspector**; cards with no GitHub issue and pinned card rows
  do not open in the Inspector. Drag, arrow-key moves, and row buttons keep working while rows are checked.
- Each group heading and the **Up Next, Build Order** heading show **Select all <n>**. Click it to check the rows
  shown in that group. When all of them are checked, the button reads **Clear these <n>** and clears them.

When one or more rows are checked, a sticky bar stays above the list. It shows "<n> selected", then
**Start now**, **Queue**, **Hold**, **Depends on…**, **Close issue** and **Clear**. On a narrow screen, the
buttons wrap onto a second line. A selection holds at most 50 rows. At 50, checking another row does nothing, and the
bar says "50 is the most in one selection".

**Start now**, **Queue** (Release hold), **Hold** and **Depends on…** run the same action as the **Issue Inspector** for each
checked row. **Close issue** is on the bulk bar only. Each action runs on the checked rows one after the other, in
the project shown when you pressed it.

For an issue held only by `no live benefit` (or a selection where every checked issue that can start is held only by `no live benefit`), the first press sends **Start now** right away. Otherwise, press **Start now** twice. The first press shows "Click again to start <n> issues". The count includes only checked
rows that can start. If you change the selection (unless every checked issue that can start is held only by `no live benefit`) or switch projects, press **Start now** twice again.
Queue sends the cards together. **Accepted** means the request reached the build machine. The card waits
for a pick with room. You can leave Queue while it waits. The result lists cards that already wait for a
pick and cards that Conveyor already picked. If the reply is lost, Queue marks the requests **Unconfirmed**.
Check Queue and Live Floor before you ask again. **Try again** sends only requests that failed.

**Depends on…** opens a field: type the
issue numbers, then press **Add**. **Close issue** closes each checked GitHub issue with the comment "Closed from the
Board by the owner.", and first stops the card of the issue if one waits or runs. It needs a second press: the first
press changes it to "Click again to close <n> issues". For both **Start now** and **Close issue**, the first press
expires after 6 seconds or when you press
anything else. **Clear** unchecks all rows and hides the bar. An action that does not apply to a row skips it:

- **Start now** skips the umbrella of a split and an issue that waits on another issue.
- **Queue** skips an issue that you do not hold.
- **Hold** skips an issue that is held already.
- **Depends on…** skips a card with no GitHub issue, and an issue that is in the list you typed.
- **Close issue** skips a card with no GitHub issue.

**Start now**, **Hold** and **Queue** act on a card with no GitHub issue by its card id. While an action runs on
multiple rows, the pressed button counts answered items (**Requesting M of N**, **Queuing M of N**, **Holding M of N**,
**Updating M of N**, or **Closing M of N**) and each row shows its state (**Waiting**, the active or done state,
**Skipped** with its reason, or the failed state with the build machine's reason). After the action ends, the
line above the columns says which issues it did, which it skipped and why, and each issue that failed with the
reason from the build machine. If any row failed, the button changes to **Try again** or **Try the N again** and
sends only the failed rows. Changing the selection clears a completed button label so you can start the next action
at once. When you picked another project before the action ended, the line starts with the tag of
the project the action acted in. The issues that it did leave the selection. The others stay selected. The selection
stays when the Board updates. An issue that is no longer in Held or Queue leaves it. When GitHub does not list the
open issues, the selected issues stay selected, and an action skips them and says why. The cards with no GitHub
issue are acted on as usual.

## Settings for one card

Each issue that Conveyor can build in **Up Next, Build Order** and **Held Back** shows a compact model summary (**Project models**, **Custom models** or **Judge's pick**). Select a row to see and edit its builder, reviewer and judge in the **Issue Inspector**. Each card of
the project shown in On the belt and in Needs you shows its builder, reviewer and judge under its row, or under **More** on a blocked card. You can change a blocked card's settings before you
retry it. Some cards that the rule Auto-pick models by card group picked show the same list, with no buttons: a card that landed (in
Landed Today, or on the belt for its push), a retried card, a push that fails in Needs you, and a card of another
project. When you save from a card's row, the result shows under that card. The list has one row for each seat. A row shows the seat name, the model and effort (for example
"claude-opus-5-6 · high"), and who chose the seat:

- **this card**: you set the seat for the card. Your setting always wins.
- **Judge's pick**: the rule Auto-pick models by card group is On and the Judge chose the seat.
- **project's**: the project's seat. When the Judge's pick failed, or the weekly limit guard stopped it, a box under
  the list says why the card runs on the project's seats.

When the rule picked the card, a box under each row, labeled **Why the Judge chose it**, shows the Judge's reason
for the seat. When a limit of the pack changed the seat, the box says what changed. When the card does not run on
the Judge's seat, the box names the seat that the Judge chose.

- **Edit** (**Settings** on cards in On the belt and Needs you) opens a group for each seat: the seat name, its model list, and an effort list labeled **Effort**.
  Pick **Project's** to use the project's seat. The effort list shows only once you pick another model. Until then
  the line says "the project's effort".
  The CLI menu lists every installed CLI. When you pick a CLI, its model menu shows every model of that CLI and no
  model of another CLI, then **Other…**. **Save changes** (**Save** on cards in On the belt and Needs you) sends each changed seat
  (`conveyor.sh control card`).
- **Pick for me** asks the project's judge to choose the three seats for the issue. The card shows the judge's model,
  effort and reason for each seat. Each call counts toward the day's spend, even if Conveyor refuses the answer.
  A queued issue keeps its place in **Up next**. The settings change when you press **Apply**.
  **Discard** drops the choice.

A step that already runs keeps its settings. The next step uses the new ones. [Configuration](configuration.md#settings-for-one-card)
tells more.

## Push landed and Run full test suite

The Rules tab's **Auto-push landed cards** rule is Off by default. Conveyor lands each card on main and pushes when you
press **Push landed** or **Push now**. Turn the rule On, and Conveyor pushes each card on its own after it lands.
With **Batch pushes after combined tests** On too, it pushes the cards together after their combined test run passes.

With the rule Off, a card that landed leaves Belt 3D and `/pulse` ON THE BELT. In **Live Floor**, the project's
push row lists the landings that wait with the rule On or Off. **Push & Checks** counts them in "N landed, not
pushed", including cards that landed on an earlier day. When a GitHub issue is still open, the Held column of
Held and queued issues shows it as **Landed, not pushed**.

In **Push & Checks** on **Live Floor**, each project starts with four tiles. **Waiting for a push** shows how many
landed cards wait for a push (with the oldest card's age, and commits ahead when main is ahead by a different count),
or **Unknown** when the Board has no list. **Last push** shows the current push or the last push result and age.
**Last full test run** shows the current run or latest result, with its age and how many commits behind main the run is
when the snapshot knows it. **Landing pull request** links to the open pull request, or says **None** and "Nothing to
merge". Any check run appears in its own card below the push controls.

Each landing has a row with its short commit ID, issue number, title and age. Below the rows are **Push landed** and
**Push now**, with **Run full test suite** there unless the failed-tests action box shows it. **Push anyway** is on the same row while a push runs its tests, after a push failed, and after a failed full run that holds landed commits.
Click an action twice to confirm it.

With every project shown, **Push & Checks** shows these controls for each
project that has something to push or check: landed cards not pushed, a push under way, a full test run under way or
red, a release's suite under way or red, an open Landing PR, or a check run. Each project's name is above its controls, and each button acts on that
project. Below the push controls, a check run shows the time left when the machine can estimate it.
The bar and chips show how many lanes passed, failed, are running, were reused or are queued. Each failed or running lane shows as code.
**Every lane** lists the lanes a few at a time: **Show more** shows more of them, and **Show all** shows all of them. When no project has something to push or check, each project shows its controls. While the Board asks the
build machine for another project's data, a line says so. Push landed runs
the project's full test suite, the `test.full` of the pack (the project's settings, `.conveyor/project.json`), on main.
Setup sets `test.full` to your test command in a new pack. Green, it pushes the landed commits that the run tested. Red,
it runs each failed case again one time, at once, and judges it. Only an engine case, a case of a node test file, or a
case of a Python test file runs by itself: another shell test file runs whole. A suite that stops at its time limit
ends as cut: it lists its failed cases, runs none of them alone, and does not run the suite again. A case that passes its rerun
goes on the flaky-test record. A timeout, a killed rerun or a failure of the machine, network or a missing
program gets no issue. The result gives the reason. Conveyor also files nothing when the cause stays unknown.

If the case fails again in the code, Conveyor files a fix even when it cannot name a landed card as the cause.
Each P1 issue covers up to 10 cases in one area. Conveyor skips cases that an open fix card or issue already names.
It adds new cases to the area's open full test issue as comments. Each run opens at most 5 issues.
The run record lists the cases left out. The last log line says how many batches were left out.

When each failed case passes its rerun, Push landed pushes, and the result says
"Flaky". Else it pushes nothing. A flaky case's row says "passed its one rerun". When a saved result ran a case again
more than one time, or with the other failed cases, the row says that. **Push anyway** pushes what landed now, with no tests.
Push landed leaves out the test files that Push anyway skipped, until a landing changes them. If the suite runs them all the
same and they fail, the result says **Failed**, lists them and says that the commit was pushed.
With Batch pushes after combined tests On, Push landed
requires the batch checks to pass on the selected commit. **Run full
test suite** runs the suite and pushes nothing. While a card's tests wait for a test slot, either run starts no new
test file. The files that run go on. A run that waited shows "Waited <time> for card test runs to get a test slot" in
its result. A release's suite does not wait for cards. A project with no `test.full` shows both buttons grayed
(`conveyor/README.md`, The full test suite).

The suite results have a separate box below the push controls and any landing PR and check run. The first result
is the newest run from **Run full test suite**, **Push landed** or a release. It shows the run's chip, "Passed on <commit>: 1043 done, 0 failed"
(leaving out any count the record does not hold instead of printing 0),
what started it ("by release 1.36.0" or "by Run full test suite") and its age at the end, for example "2 h 00 min
ago". The failed-test rows and the note on the wait for a test slot
belong to a run of the action: they show only under that very run, not under a later **Push landed** that reused its
pass. A record from the engine before the run's start was kept in it shows under the run it ended within, on the same
commit. After a release run, **Push anyway** still shows while the action's last run is red and a landed commit that landed before that run ended waits.
When the newest run is a release's red run, the line names its red files, at most 5, then "and N more", with a
link **Open the Release panel**, which opens that project's Release panel. A later release that skips the suite does
not remove them. For an older release row with no record of which file was flaky, the tile says **Failed** with
"N files listed, M flaky" under it, and the list title says "Listed files (M flaky)" instead of "Red files". A suite running for a
release shows "running on <commit> for release <version>", as a run of the action shows "running on <commit>". An
engine from before this list of runs shows the newer of the action's last run and the release's suite, by when the
suite started: a release cut on an earlier **release-prep** pass is not newer than a run of the action after that
pass.
Under the line, a closed fold **Earlier runs (N) ›** lists the other whole-suite runs that Conveyor keeps, at most 9,
newest first. The table shows the commit, result, what started the run, recorded file counts (or a dash when none are
stored), duration and age.
A run that passed after a rerun shows the flaky count beside the result when the run reports it.
On a phone the source, counts and duration wrap below the commit, result and age. With one
run or none, there is no fold. A fold you open stays open when the Board refreshes.
A run of the action that
ended with no result shows an `error` chip for 24 hours. After that, it shows as plain gray text with no chip: "The last
full test, 18 days ago, ended without a result: <reason>". The Board counts the 24 hours to the time Conveyor read
the project. A run that its time limit stopped shows a `cut` chip and says how many cases ran: "Cut short on <commit>:
<reason>, and Conveyor pushed nothing". A failed run keeps its `failed` chip at any age.
When the newest action run has failed or flaky cases, Push & Checks draws the same **Failed tests** and **Flaky tests**
file rows used on Release, counting tests in each heading. Above failed tests, an action box shows open fix cards when
cases have them (including open issue-free cards from the Tests page), or says how many tests failed with no open fix
card, shows any recorded reason a fix issue was not filed or could not be updated (`Issue #N: <reason>`, marking the box
as needing attention), and holds **Run full test suite** (even when every failure has a fix card). A run with only flaky
cases shows **Flaky tests** with no action box. Each file row opens to show the test name, a single-line reason (or
"Failed with no message. Its output has the details.", or "Failed with no message. No output was kept." when none was
kept), a **Fix card #N** link (or **Fix card `<card id>`** for an issue-free Tests page card, tagged `(reused)` or
`(closed)` when that applies; closed cards do not count as open), **Show output** (which says when no output was kept),
and **Open in Tests**. The first failed file starts open and all others closed, showing up to 20 files and **Show more**.

Push landed, Run full test suite and Release share their results for each commit. When one of them passed on the
commit, the next runs no test: Push landed pushes at once, and the result says "Reused the green run of <time> on
<commit>". After a run on an earlier commit, the files that failed there run again, and so do the files that the
commits since then add or change, and the files that `test.command` picks for those changes. The result says "Reran 1
file, reused 2 passed files from <commit>". A change to the `test` settings of the pack, or to a file that its test
commands name, runs the whole suite ([Releases](releases.md)).

**Push anyway** pushes what landed now and runs no test file. Use it when a test holds the push and the product code is
right, or when the tests do not end. It shows while a push runs its tests, also those of its pre-push hook, and after a push failed. The full test run that **Push landed** starts is a part of
its push: the button shows while it runs, and after it failed, reached its time limit or ended in an error. Needs
You has the same button in these cases. When the failed push waits for you, it is in the Push row. Else it is under
**Pushes not finished**, which adds nothing to the count of open items: for a push that runs, and for a failed push that
Conveyor still works on, for example while its fix card builds. The first click changes the button. It then gives the number of landed commits and the
failed tests, or says that the tests did not end. After a full test run ends, it names each failed test file once. It
leaves out a file when all its failed tests passed when they ran again. While the full test run of Push landed runs, the
button names the failed tests of that run, also in the Push row of an earlier failed push. The second click pushes. When the number or the failed tests change
between the two clicks, the button asks again. The second click pushes the commits that the button showed. When a card
landed that the page does not show yet, nothing is pushed and the Board says so: click again. A push that runs, or the full
test run of Push landed, stops first. Conveyor still scans each commit that it pushes for private
data, and the newest commit of Conveyor itself must start. If one of these checks fails, or git does not push to the one
address that it fetches from, nothing is pushed and the Board gives the reason. In the last case, a push that runs goes on. The skipped test files stay on record, and the next release runs them. During the test suite of a release,
Push anyway pushes nothing and says so.

**Push now**, beside Push landed, pushes the landed commits at once, with no full test run. Click it, then click again.
It pushes main as Conveyor does after each card when the rule is On. When **Test before a push** or **Batch pushes
after combined tests** is On, the test files changed by the landings and those that failed in the last push run first
(along with linked test files for cards without an issue that left their tests to the push).
With batching on and `pushbatchtests` set to `all`,
every test file of the commit runs except the runners of the whole suite. The batch checks follow the tests.
Then the push goes through the project's pre-push hook. If a test file or the hook fails, nothing is pushed and the
card shows in Needs you with the failed check. It is grayed while a full test run is under way, or when nothing waits
for a push. Push landed and Push now are both grayed while a push is under way, as one push runs at a time. A stale
push does not gray them. Under the reason a button is grayed, a line says how Conveyor pushes with **Auto-push landed
cards** On: each card by itself, or, with **Batch pushes after combined tests** On too, the cards together after their
combined test run passes. Use Push now for a small change that the card's own tests and the pre-push hook cover. Use Push landed when you want the whole suite to run before the push: it pushes when
the suite is green, or when each failed case passes its rerun.

Under the buttons, the Board shows the push. While it runs: the commit, what runs ("Getting the worktree ready",
"Choosing the test files", "Checking which test files can be skipped", **Testing**, **Checking failures**,
**Finding the cause**, "Tests before the push running" for checks without files,
"Getting the push ready (worktree, dependencies, test slot)", "Pre-push hook running", "Push running with no pre-push
hook", "git push ended, finishing the push", or "Pushed, waiting for GitHub") and since when, its process, the time it
has run. Below that are the cards in the push and when the push
started, with the time since then, also for a hook that writes nothing. The **Push log** box shows the start time in your time zone and the last 20
lines of the push's log that are not blank, so you can read each line the pre-push hook writes. When the newest
"N/M passed" line of a test run is older than those lines, it shows above the box. If the push stops without
a result, you see **No sign from the push** and the path of its log. After the push: passed, or failed with the failed test and the path of its log, or
"was stopped" when `push-stop` ended it, or "started no push" and why. If Conveyor could not save the result, for example on a full disk, you see "The result of the last push could not be written", and the **Last push** tile says **Unknown**. "Main is still N commits ahead of the remote" shows when it is, also while a push runs.
While a push runs, N counts each commit on main that the remote does not have, also on a first push. Each push has its own log in
the state folder ([Push](cards.md#push)).

**Merge the pull request** shows while the pull request of Send landed cards to `pr` is open, whatever the rule Merge pull request says. Its line
**Landing PR** names the pull request, for example "PR #12" as a link to it on GitHub, and how many landed cards it
holds, for example "(3 landed cards)". Click it, then click again: Conveyor
merges the pull request at once, with a merge commit. While the merge runs, the button is off. When GitHub merges
it, or it was merged already, the pull request and its button go from Push & Checks at once, and the line under them
shows Conveyor's reply. They do not come back while the Board's data still names that pull request. When GitHub merges
it but Conveyor cannot then bring main up to date or close an issue, the pull request goes too, and the line also
shows what failed. When GitHub refuses the merge (a failed check, a conflict), the
pull request stays open, and GitHub's reason shows above the push buttons ([Merge PR](configuration.md#merge-pr)).
When the GitHub limit of the account is used up, the reason starts with "GitHub's limit for this account is used up;
it resets at HH:MM", in your Board time zone. Click **Merge the pull request** again after that time.

When `.conveyor/project.json` sets `push.ci`, **Push & Checks** adds a compact **Remote checks** strip inside the
**Landing PR** card, or in its own row for projects that push directly to `main`. Projects without `push.ci` show no
strip. Older remote snapshots that omit remote check data show **Unknown**, never **Passed**. The strip shows the state
chip (**Passed**, **Running**, **Failed**, **Missing**, **Unavailable**, **Off (local only)** or **No push yet**),
the short commit SHA, and any landed commits not pushed yet. It links to **View run**, **Open commit checks**, or
**Change in Rules** when **Checks after a push** is Off. After a failed check, the button **View failed run** opens the
run on GitHub in a new tab. A direct-main project with failed remote
checks stays visible in the multi-project view. Manual **Merge the pull request** stays clickable in every state. When
you arm it while remote checks are failed, running, missing or unavailable, an inline warning shows the commit SHA and
notes that GitHub blocks the merge only if the check is required there. The Board updates the strip automatically when
the feed refreshes.

When a check fails after a push, the chip names the check, such as **build failed**. The text gives the commit and how
many landed cards were in that push. Under it, the row **Repair** shows what Conveyor does about the failure:

- It names the fix card, its title and its count, such as "Fix 1 of 2 for this check". A chip shows the step the card
  is in. **Open the card** opens the Card Inspector, or goes to the card's row on the Board when it is queued or held.
  A queued card that Conveyor does not pick, for example because of a rule, has no row and no button.
- When the fix card lands, the row says that it waits for the next push.
- When the last fix card in the count lands and the check still fails, the chip is **Needs you** and the row says that
  it waits for you. **Needs You** then shows the check with the link to the run.
- When Conveyor files no fix card, the row gives the reason.

## Release

On Live Floor, **Release** shows one card for each project whose `main` has a `docs/releases/` folder.
With **Show** at one project, it shows only that project, or says "<project> does not release with Conveyor." when that
project does not release. Each button acts on its own project. When **Show** is at **All projects** and no project releases
with Conveyor, the panel says "No project releases with Conveyor."

The answer in the version box clears when a run starts or ends. While a request runs, the pressed button shows its
progress and the result shows on the button and in a toast. **Draft notes**, **Run the full test suite**,
**Release**, **Release anyway**, **Release without tests**, and **Run on this machine instead** report **Started**,
and the steps below track the run.

An address that ends with `#release-notes` opens the Release panel. The release
notes link in `/pulse` has this address. When `?notesOf=` names a project that **Show** excludes, opening the link
sets **Show** to that project. With `?notes=<version>` in the address, the version field of the project that
`?notesOf=` names shows that version, while its notes draft is in the state folder. With no `?notesOf=`, each project
with that draft shows it. The other projects show their next version. The page then goes to the notes of the project
that `?notesOf=` names (for that version, or for its next version when that draft is gone). With no `?notesOf=`, it goes
to the first project that shows that version, or, when none shows it, to the first project in the list that shows notes.

The version box shows the project, **Current tag** (or "No release yet"), **Next version**, the number of commits
since the tag and the status chip. The box centers the version details above the release buttons.
The status chip shows the first of these that applies: Suite failed or Suite passed while the run makes
the coverage map or `release-prep` ends after its suite, Suite running (only while its tests run), Drafting notes (or Checking main when the version has
notes, Setting up the suite while `release-prep` sets up the machine of its suite or uses a pass with no test run, or
Release under way while `release` runs no tests), Suite failed, Main moved since the suite, Waits on its
notes card, Released, Notes missing, Suite not run, Deployment test failed (or another result that is not a pass),
Ready to release.

Below the version box and any Diff Scan warnings, three numbered steps each have a status chip. A project with a
[deployment test](releases.md#the-deployment-test) has four: **Deployment test** is step 3, and **Release** is step 4.

1. **Release notes** has **Preview & Edit Notes** when notes exist and **Show N changes** when there are changes.
   The step shows the notes draft `<version>.md` in the state folder, "drafted", or
   `docs/releases/<version>.md` on `main`, "written". With neither, the step says "missing: Draft notes writes it".
   The release writes the draft into its release commit as `docs/releases/<version>.md`. A run that an older version
   of Conveyor started can still wait for a card that adds the notes to `main`. Then the step is in progress, names
   the card and shows **Stop**.
2. **Full test suite**: the whole suite on the head of `main`. It shows passed or failed, with the commit and the time, or
   "Not run". A release made with `release-run skip` ran no suite, so the step shows "Not run". When the suite ended and the run makes the coverage map, the step shows passed or failed with the
   commit, and its failed test files, and says that the run makes the coverage map. This is also true while the map runs
   after the suite's status could not be posted. When the suite passed on `main`'s head and the version has release notes,
   a status-post failure still leaves the suite result as passed while the map runs. The step then shows "Runs the suite
   first" (with "(about N min)" when the suite took at least a minute) because **Release** cannot reuse that run.
   **Stop** still shows, and stops only the map. **Release** and **Release anyway** wait until the map is made. Once the
   map ends or stops, the suite's result stays, except when the suite's status could not be posted: then the run ends
   refused, the failure reason shows under Full test suite, and **Release** does not count that run as a passed suite. While the suite runs, the measure **Test files** shows the test files done of all the test files, with a bar. A **Release** that uses
   a suite that passed or failed before runs no test file. It shows this bar from that suite's log when the release log
   has file totals. When `release-prep` reused an earlier green run and wrote no release log, the Board has no file
   total and shows no bar. When the suite ends with file totals, the bar shows how many files passed, failed or
   did not run. When release-prep runs the failed cases again, the step shows how many are done, what runs now
   and when it last moved.
   Each failed case runs again one time. The bar then shows the test files of the run now. Under it, a "First run:" heading shows. Below the heading are the number of test
   files done and failed, and the names of the failed files. When the run under way, or the last run,
   runs test files, the step says how: one by one or in parallel. A **Release** that uses the suite that passed or
   failed before shows the mode of that suite. It says no mode for a run that runs no test files and keeps the
   passes of an earlier run, on the same commit or an earlier one. A run that runs only some files again, and keeps
   the passes of the other files, shows its mode. A full test run in progress shows here too. When **Release** is
   enabled (or waits on the coverage map after a passed suite), the step also says what it does: "Uses the suite that
   passed at <time> on <commit>", or "Runs the suite first (about N min)".
   When `push.ci` is configured and **Checks after a push** is On, Step 2 shows the **Remote checks** strip and stops before
   running the local suite if remote checks failed on the pushed commit.
3. **Release** shows what happens to the tag and the GitHub release. When the suite fails, the version box
   holds the buttons to run the suite again or to release over the failure. When `push.ci` is configured, this step shows
   the **Remote checks** strip for the candidate commit, including an identical-tree landing parent match on a merge
   commit. Running or failed remote checks refuse the release with a run or commit checks link. **Release without
   tests** skips the local full suite, remote checks and the deployment test.

The step **Deployment test** shows the workflow, the commit and the time it takes. **Open on GitHub** opens the GitHub
run. While the test runs, the step also shows the jobs done, and **Stop** cancels it on GitHub and ends the release run. After a
failure, the step names the job and the step that failed, and **Release** waits. **Run it again** runs the release again
with one new GitHub run. **File a fix card** files a release fix card with the link of the GitHub run and the failure.
When the card lands, the test does not start by itself: click **Run it again**
([After a failed deployment test](releases.md#after-a-failed-deployment-test)). With no workflow set, **Release**
shows three steps. A test that failed before does not block it, and its reason shows in step 3. If you clear the
workflow while the test runs, step 3 shows the test with its jobs and **Open on GitHub**, and **Stop** is at the top.
When the suite failed, the second click of **Release anyway** says that the deployment test must still pass.

Below the steps, **Open card** shows a fix card. Conveyor runs the suite again when the fixes have landed,
their commits are on the branch it tests and no other card is open. With no fix card, click **Run full test suite**
to check the latest commit.

**Failed tests** and **Flaky tests** group the results by file. The first failed file opens for you.
Open a row to read each test name and its first failure line. **Show output** opens the output (or notes when none
was kept). **Open in Tests** opens the file in File Explorer, or opens File Explorer with no file selected for a whole
check. After 20 files, click **Show more** for the rest.
A flaky test passed when it ran again. It does not stop the release.

Other reasons stay under the step that stopped. The reasons show only while the version field has the version of that run.

The version field has the version to release. This is the newest `docs/releases/<version>.md` on `main` that is higher
than the newest tag. If there is none, it is the next minor version after the newest tag. When you type another
version, the card shows the steps and the buttons for that version. When the version has no notes draft in the state
folder and no notes on `main`, a line under the field says so.

The first button in the version box writes the notes draft and runs the suite, or runs the suite. Its label follows the state:
**Draft notes**, **Run the full test suite**, **Run suite again** or **Run again on the new main**.
**Release** shows the version (for example **Release 1.0.0**). Click the same button twice.

When the button runs the suite, the second click asks "Run the test files one by one or in parallel?". This applies to
**Draft notes**, **Run the full test suite**, **Run suite again**, **Run again on the new main**, and **Release** when it runs the suite first. Click
one of the two choices, or **Cancel**:

- **One by one**: slower, with the least load on the build machine. Conveyor adds `--serial` to the command.
- **In parallel**: faster, with more load on the build machine. The belt is slower while the suite runs. Conveyor adds
  `--parallel` to the command.

When the chosen machine is the devbox or the ssh box of the rule, the two lines name that box in place of the build
machine, and **In parallel** does not say that the belt is slower.

The choice that matches the rule **Release suite mode** (Rules tab, **Testing & checks**) is pressed already and says "The rule's
choice". A suite that starts with no mode given uses the rule's mode.

When the project's rule sends the suite to another machine (GitHub Actions, a Namespace Devbox or a Linux box over ssh; see
[Where the suite runs](releases.md#where-the-suite-runs)), the question also asks "On which machine?". The two choices
are **This machine** (the belt is slower meanwhile) and the machine of the rule, with "the rule's choice" and, when the
newest run was on that machine, when it ended. The rule's machine is the one chosen at first, and the chosen one shows
in a frame. A click on **This machine** makes Conveyor add `--machine local` to the command, for that one run. With the
rule on this machine, the question has no machine part.

While a run goes on GitHub Actions, step 2 shows **GitHub Actions**, the commit and the time so far, the count of
files done, a progress bar, chips for machines done, running and failed, **Open on GitHub** and **Stop**. After a
GitHub Actions run fails, step 2 shows the commit, the duration, the failed file count, a red bar, each failed file
with why it failed, **File fix cards** and **Open on GitHub**.

While a run goes on a devbox or a box over ssh, step 2 shows a line with the machine, the box (the lease of a devbox,
the address of an ssh box), the commit and when the run started. Under it are the steps of that machine, each a chip:
**Start**, **Set up**, **Check out**, **Run suite**, **Coverage map** (only when the run makes one), **Bring back**
and **Give back box**. The chips show the time for each step that has one. A finished step is green, the current
step is blue and a failed step is red. After the suite ends, step 2 keeps the machine name and chips.
A run on this machine shows no machine chips.

When the machine fails to start, set up or check out, no test runs. The status is Suite not started. The chip of the
failed step says why, for example "Start · not logged in to Namespace". One line says what to do. For a login, it says
to run `devbox login` once in a terminal on the build machine, then click **Run suite again**. Two buttons show:
**Run on this machine instead**, which runs the suite on this machine for that one time, and **Run suite again**. The
suite never moves to another machine by itself. When it is this machine that fails (its worktree cannot be made), the
reason shows as a line, and only **Run suite again** shows.

To release from the panel:

1. Make sure that the field has the version to release.
2. If **Release** says "needs the release notes draft <version>.md in the state folder", click **Draft notes**.
   Conveyor writes the draft to `release/<version>.md` in the state folder, then runs the suite on the head of `main`.
   No card starts, and nothing waits. In step 1, click **Preview & Edit Notes** to read the notes. In `/pulse`, the line `Release notes <version>`
   on the actions tab ends with a Board address that names the project and the version and ends in
   `#release-notes`. That address opens this panel at those notes, under step 1 of that project
   ([/pulse](units.md#the-actions-tab)). For a version whose notes are already on `main`,
   step 1 shows `docs/releases/<version>.md`. When the Board sees a change to the draft or a new commit on
   `main`, it reads the notes again. An open edit keeps your text. To change the notes, click **Edit**, change the text in the box, then
   click **Save and check**. **Edit** opens the notes as they are saved now, with the edits from other tabs. Above the box, the
   **Edit | Preview** switch shows the text in the box as the notes show, or the box again. The box opens at
   **Edit**. When the notes have no text, the panel says that they are empty. **Save and check** writes the
   text to `release/<version>.md` in the state folder, and the release writes it into the release commit. **Cancel**
   closes the box and keeps the notes as they were. After each save, the style check lists under the notes each break
   of the notes style, with its line. When the text in the box is no longer the text saved, the Board removes the list, and a line
   says that the text changed after the last save. These breaks do not stop the save. The release checks the notes style again and
   refuses notes that break it.
3. If **Release** says "needs the whole suite to succeed on main's head (<commit>)", click **Run the full test suite**.
4. Wait for the suite. While it runs, **Release** says "the suite is running (N of M files)". If it fails,
   check the fix cards and the failed tests below the steps.
5. When the version has notes and the suite passed on the head of `main`, **Release** is enabled. Click it, then
   click again. A **Run full test suite** that passed on the head of `main` also counts: step 2 says "The full test
   suite passed on <commit>", and the release uses that pass.

**Release** is disabled until it can run. The button in the version box says what it waits for. For a version that is released already, it
says "v<version> is already released". After a run ends, it can still give back its box and remove its work folder.
Until then, the run button and **Release** stay disabled, and **Release** says "the run of <version> still ends".
**Release anyway** does not show, and **Release without tests** is off.

`release-prep` scans the changes since the newest tag for known bug patterns ([Releases](releases.md#making-a-release)).
A yellow **Diff Scan Warnings** line below the version box shows the count and a summary of the warnings.
It gives the kind, pattern, severity when known, file and line. On GitHub, each file link goes to the line in
the commit that the scan read. Click **Open the Diff Scan** to read the full list in [Diff Scan](#diff-scan) on the Tests tab.

Read the warnings before you release. They do not stop the release. The line does not show when the scan
found no warnings, when the scan failed or when the project has no release tag.

- **Draft notes**, **Run the full test suite**, **Run suite again** and **Run again on the new main** run `conveyor.sh release-run prep <version>`. Conveyor
  runs `conveyor.sh release-prep <version>` and nothing more. If the version has no notes in the state folder and none
  on `main`, it writes a draft of them to the state folder. Then it runs the suite on the head of `main`: the whole suite, or only some of its files
  ([Releases](releases.md)). An earlier suite run is a release's, a Run full test
  suite's or a Push landed's. When one of them passed on that same commit, no test runs. Step 2 says which: "Reused
  the green run of <time> on <commit>", "Reran 1 file, reused 2 from <commit>" or "Ran the whole suite".
  These buttons do not release.
- **Release** with the version runs `conveyor.sh release-run <version>`. The second click is your yes to the release.
  When the suite of that version passed on the head of `main`, and `main` did not move after it, Conveyor uses that
  pass and runs `conveyor.sh release <version>` ([Releases](releases.md)). Else Conveyor runs
  `conveyor.sh release-prep <version>`, which runs the whole suite first, and runs `conveyor.sh release <version>` when
  the suite passes. The second click's text says which of the two occurs. When remote checks are set up for the
  project, step 2 shows a stop notice if `release-prep` refused before the suite for red or pending checks, and the step
  **Release** shows the candidate's remote check status, any accepted identical-tree landing parent match, and a link to checks
  when pending or red. A live pending or red check refuses a normal release before the suite runs, with the check link.
  Release anyway and Release without tests, below, also start a release.
- **Release without tests** sits in the step **Release**, beside the button **Release** (and in the version box after a failed suite). It acts
  on the version of the last release run while that run is not released. Otherwise it acts on the version in the box.
  It skips the local full suite, remote checks and the deployment test, and a line below it says so. It does not show when that version
  is not higher than the newest tag, or when it is the version of the last release run and that run is released. It is
  off while its request is sent, while the release step of that version runs, and while the last run still gives back
  its box. The first click reads `Release <version> without tests: click again`. A second click within 5 seconds runs
  `conveyor.sh release-run skip <version>`, with you as `<who>`. After 5 seconds the button forgets the first click.
  The head of the panel then says "released without the test suite". See
  [A release without the test suite](releases.md#a-release-without-the-test-suite).
- **Release anyway** shows in the version box and the step **Release** for a failed suite on the head of `main`. A release that was refused after that failed
  suite keeps it: step 2 still shows the suite as failed, with its mode. The first click shows the failed files and
  cases. The second click is your yes to release over them: Conveyor runs `conveyor.sh release-run anyway <version>`,
  and the release names you and the failures. The status of the suite stays failed
  ([A release over a failed suite](releases.md#a-release-over-a-failed-suite)).

**Stop** shows in the version box while a run is in progress. A second click stops the processes of that run.
Conveyor itself continues. For a devbox, step 2 says that Stop stops the run and gives the box back.
**Stop** also shows while a run waits for other open cards.

While a run that an older version of Conveyor started waits for its notes card, **Stop** shows in the notes step.
After a second click, the wait ends. If the run started again before the click arrived, Conveyor stops nothing and the
panel shows the reason. The card is not closed and can still land: `conveyor.sh shut` closes it.

When a card lands while the suite runs, the status stays Suite running, and the suite step says that `main` moved. The
two buttons stay disabled until the suite ends. Then the status is Main moved since the suite, and the button is **Run again
on the new main**. The run does not start again by itself.

**Show N changes** opens up to the 50 newest changes on `main` since the tag, newest first, 10 at a time. When there are
more than 50, a line at the end says how many older changes are not listed. Each change is one line: the
issue number, as a link, and the issue title.

## Card steps

- In Landed Today, open **Build details**, then **Show the time of every step** to see each step on one time axis. For a card in
  On the belt, open its Card Inspector: **Steps & Timeline** shows the same steps. The judge of a review has a bar
  of its own, with its own time. Its **Judge** row is below the row of the review it judges. The review's time already includes the judge's time, so the time in steps under the axis counts the judge's time one time only.
- An earlier attempt of the card is one closed line above its steps. An attempt that ended shows **Earlier attempt**,
  its start and end times, its time, a red **Ended** chip, and under them the part **Ended because** with the first
  sentence of the reason. An attempt that a review blocked shows "Earlier attempt: <times>, <time>, blocked:" and what
  blocked it, with "blocked" as a red chip. Hover over a step's row to see its name, its state as a chip, its time
  and, for a failed step, why it failed. Open the line to see the full reason and the attempt's own steps.
- A file and line in a step's reason shows as code. After the card is pushed, it is also a link to that line on
  GitHub. Before the push, the file may not be on the main branch yet, so it has no link.
- In Metrics, a step line of 110 characters or more whose parts are joined with " · " or "; " shows one small item for
  each part, the first in bold. The same is true for such a cell in a Metrics or Cost table.
- Each step is one row: its name, a chip with its state (Done, Running, Failed, To come or Skipped), its pills, its
  bar and its time at the right. A step with no time shows no time and no bar. The time of a running step counts on.
  On a phone, the name, chip and time are on one line, the pills are on the next line, and the bar is under them.
- A step that ran a model (Build, Judge, Review, Fix) has up to four pills, in this order:
  - The model, without a leading `claude-` (for example `opus-5-6`). Its color is the color of the CLI that ran it:
    orange for Claude Code, magenta for Codex, blue for Gemini, and gray for another CLI or a step recorded before the
    CLI was recorded.
  - The effort: gray for low, light blue for medium, amber for high, and red for xhigh and max.
  - The cost of the step, for example `$1.92`. The running step shows the card's cost less the cost of the finished
    steps that cost counts, for example `$0.94 so far`, and shows no cost when the card has no cost yet. A step with no known cost has no cost pill.
  - The token count of the step in the same short form as the belt row (`claude` plus `codex`, which leaves out cached
    reads), for example `412k tokens`. The running step shows the card's tokens less the finished steps' tokens, for
    example `12k tokens so far`, once it has read usage. A step with no token record shows no token pill, a finished
    step whose count was read as 0 shows `0 tokens`, and a step with tokens but no known cost still shows its tokens.
    Step pills on the belt do not include the token pill because the belt row already shows the card's count.
  Hover over a pill, or tap it on a phone, to see what it is. A model name too long for its pill is cut. Hover over
  it or tap it to see it whole. Tap the pill again, tap elsewhere or press Escape to close the tip. A step that ran
  no model (Setup, Lint, Tests, Land, Push) has none of these pills. The rows of an earlier attempt have the same
  pills.
- A Tests row that ran the issue's hidden test files (stored with `conveyor.sh hidden put`,
  [Commands](commands.md)) has one pill, `Hidden tests <passed> of <files>`, for example `Hidden tests 1 of 2`. It is
  green when each file passed and red when one failed. Hover over it, or tap it on a phone, to see each file's
  sentence and its result. The
  tip also says "the builder read the hidden files" when a build or fix session named the store's folder, and "the
  landed change differs from the checked one" when the change that landed is not the change that the run checked. The
  pilot does not block a read of the hidden files: it only marks it. It is not a security boundary
  ([How a card goes](cards.md#tests)).
- In the Card Inspector, the line above the steps (the card's time on the axis and its wait in the queue) ends with the
  card's total cost and token count: `· $0.10 · 38k tokens so far` while the card is in flight, and `· $3.63 · 1.2M tokens`
  once it has ended (each of its steps is done, skipped or failed). The token count matches the card's belt row
  (`claude` plus `codex`, which leaves out cached reads). A card with no step running can still be in flight: a landed
  card that waits for Push shows `so far`. When the card has no reading yet, no tokens show. When only the cost or only
  the tokens are known, only that part shows; when neither is known, nothing is added. The line is one line high and may
  be cut; hover over it to see it whole.
- After a review passes, more rows come before the Test or Land step. **Fits main** shows if the change still
  fits `main` ("fits" or "conflict") and its time. **Lint** shows the result of the lint commands ("pass", "findings"
  or "error") and its time. **Between steps** shows how long the card waited for its next step, and each thing it
  waited for with its time. A wait for another card to land comes before **Fits main**. When a session fits the
  change onto `main` after that wait, the wait comes before the **Fix** row of that session. A wait in a step, such as
  a wait for a test slot, has no **Between steps** row: its name and time show on the row of that step. When a session fits the change
  onto `main`, its time is on the **Fix** row only. An older card that has no record of its fit check has no **Fits main** row. A card on a
  project whose rule skips lint has no **Lint** row.
- The bar of a review step is named only "Review 2". Under the bar, a finished review has one line: its state chip,
  **Review 2: passed** or **Review 2: changes asked**, then one mark for each severity count, for example **1 P1** and
  **2 P2**, each in the color of its level. A review the judge read then says "judge: N accepted, M declined". This
  line has no judge chips. Each finding has an id, E1, E2 and so on, that it keeps from one review
  to the next. A finding that came back after its fix says so, for example "E2 came back after 2 fix rounds".
- A review with findings is closed under its bar. Its line (verdict, counts and judge) is what you click to open it.
  Open it to see its findings, one row each, in the order the reviewer gave them. A review with no findings shows
  only its line.
- Each finding is closed too, on one line: the priority (P0 to P3), its ID (E1, E2 and so on) when it has one, the judge's kind (for example **Harm**),
  **Declined**, **Outside the change** or the list the judge sent it to, the first sentence, and the file and line, or
  the file alone when the finding names no line. On a phone the file and line are on a second line. A declined finding
  is dimmed.
- Open a finding to see its parts, each with its label: **Finding** (the whole text), **Where** (the file and line, and
  **Reviewed lines**; a finding that names a file and no line shows the file alone, with no **Reviewed lines**), **Proof** (one item a sentence), **Code** (each line the proof quotes, with its code in a box)
  and **Judge's reason** (how the judge sorted it, then why). A part with nothing to show is not there. Click
  **Reviewed lines** to read the lines that the finding names, as that review read them. When the finding names lines
  that the change or a fix round deleted, you also see the deleted lines. These lines stay after the card's worktree is removed. The
  file link goes to main, which can show different code.
- An open review or finding stays open when the Board updates.
- Under a review's findings, **Copy the raw review text** copies the review's text. It reads **Copied** for 2 s. When
  the browser gives no clipboard, it reads **Copy is not available in this browser**.
- Each other step's output shows under **Show output** one row for each line, with its failures first. In these rows,
  code and a file path with a line number show as code. A file path with no line number shows as text. The Board shows
  no output as a raw text block. A line with a quoted command, such as `Command 'git fetch origin main' returned
  non-zero exit status 128.`, shows its other words and then the part **Command**, with the command as code. A line
  such as `fatal: unable to access` shows its label (the words before the first colon, under 40 characters) and its
  value. Any other line shows as a list item. The last part of the output is **Copy the raw text**: it copies the
  output as plain text and acts as **Copy the raw review text** does. This is the same in On the belt, Landed Today,
  Needs you, the Fast lane and Health. In Needs you, the section of an issue that waits for your yes, and the `Depends on:` line of an issue
  that waits on another repository, also show one row for each line that has text, with **Copy the section** or
  **Copy the line**.
- A fix session shows what started it: **Fix 2: review findings**, **Fix 1: reply check**, **Fix 3: main changed under it**,
  **Fix 4: tests failed** or **Fix 5: lint findings**. Hover over the label for the full reason. The number is the
  Fix round that the Fix step shows. A fix and the lint fix before the review after it have the same number. A lint fix
  before the landing starts a new Fix round, so it has the next number.
- A reply-check fix after the build shows on the Build step, "Build · reply check fix" and then "Build · reply check
  fixed". The Fix step shows the other fixes.
- A lint fix before a review, after the build, also shows on the Build step: "Build · lint fix" while it runs, then
  "Build · lint fixed". A lint fix before the landing, or before a review after a fix, is a Fix step: "Fix 2: lint
  findings". A lint fix before a review after a rebuild shows on the Land step: "Land · lint fix"
  ([Lint](configuration.md#lint)).
- After a review passes, the card checks that its change still fits main, runs lint and can wait for room.
  If the Test step is still to come, the Board shows "Test: getting ready". No tests run yet.
  If the Test step ran after the last review or the rule **Skip the Test step** is on, the Board shows
  "Land: getting ready". Build stays done. The Card Inspector shows a chip such as "Review 3 passed", then a chip that says what the card does:
  "Checking that the change still fits main", "Lint", "Waiting for" and what it waits for (room
  under the card cap or the release), or "Waiting on a card that changes the same files".
- When lint finds problems and the lint fix has not started yet, the row says "Lint: fix starts" on the step that
  the card is in.
- When the card's records do not say what it does, as for a card from before these records, the row says "Between
  steps". No step shows as running: each step that ended shows as done. A card that has built never shows Build with
  "Writing the brief".
- When the change no longer fits `main` at the landing, the card builds its change again on the new `main` (or ports
  it). The card goes back to Build. While it builds again, the Build step shows "Build: rebuilding after a conflict"
  in the warning color, with the mark ↩. The Card Inspector shows the chip "Back to Build" and a chip with the reason:
  the files that conflict and the issue or card that changed them on `main`, such as "Conflict in a.txt with #5". When the records do not name the files, the reason is "The change conflicts with main". The timeline has a
  **Back to Build** row with the same reason. Conveyor reviews the new build again. The previous review can
  stand only if the conflicts were all in Markdown files (`*.md`), those files match both main and the reviewed
  change, the rest of the patch stayed the same and the merge is free of doubt.
- Each lint check shows in the card's steps as **lint**, closed under its bar, on one line: "5 lint commands · 3 pass
  · 2 with no file or no finding of this change". Open it to see a row for each command: a short name (the
  script's file name, such as `lint-shell.sh`; the size check as "Size, limit <n> lines", with the limit of that
  lint run; for an inline command, its
  first program after a guard, such as `ruff`), a chip for its result (Pass, No files, "Findings: 2 of this change",
  Error, or "Skipped: missing <tool>" when its tool is missing) and its time. On a phone the name is on one line, and
  the chip and the time are under it. "Findings: 0 of this change" is gray,
  not red: this command found problems only on lines the change did not touch. The step can still fail when another
  command found problems of the change. Hover over the name, or focus it, to see
  the whole command; "Show command" shows it in a box. A command with a red chip (findings of this change, or an
  error) comes first, and is closed. Open it to see its parts: **Command** (the command in a box), **Output** (one item
  a finding, with its file and line, or the error) and **Files** (each file its findings name). When the change changed
  a trigger of a command that ran, the rows end with "Tools ran as installed". A lint check recorded without its
  commands shows its reason as one line: each command's result and seconds.
- A failed test run shows a line, such as "2 of 41 test files failed", then a row for each failed test file: its
  name, a chip (Failed, or Timed out for the file the run stopped in and for each file its own time limit stopped)
  and its time when the run gives one. A row with no case and no output to show, such as a file its own time limit
  stopped, is the row alone. Each other row is closed. Open it to see, for each failed case, its parts: **Case**
  (its name), **Expected** and **Got** (the `expected` and `actual` values of a TAP result, or when its first failure
  line says "expected ..., got ..."; an array or an object shows in a box, one line for each key, and an empty one
  shows "Empty"), and
  **Output** (one item a line: its first failure line, then the place it failed at). A failed file with no named case
  opens to **Output** with its first `FAIL: ` line and the place it failed at. The last lines of the output are under
  **Show full output**.
- A card in its Test step shows how many tests have run, "142 of 205 tests", and " · 2 failed" when any failed. A test
  command gives the count when it prints `TESTRUN cases=N`, and names each case as it ends with an empty file in
  `cases/ok` or `cases/failed` of its test log folder (`conveyor/README.md`, The test step). With no case count, the
  card shows its test files, "3 of 6 test files". Each test file counts once. If the run ran more test files than it
  selected, the card shows the extra files after the count, "86 of 86 test files · 15 more files than selected". The
  text starts with the list that the run got: "changed: 7 files" ([Which tests a card runs](configuration.md#which-tests-a-card-runs)).
  After the run ends, the card's Tests bar in its track shows a chip with the number of cases that its last run ran,
  "205 tests". A run whose runner did not count its cases has no chip.
- A push or post-landing repair shows "Proof run" at Build while its tests run on main without its fix, with its test files
  run, "297 of 1161 test files". While all the test slots are in use, it shows "waiting for a test slot". No review
  runs then.
- The card shows `lint` while lint runs, including at landing. It says "waiting for a test slot (n of N in use)"
  until the command starts. The time in lint includes all its commands and their waits. On the Rules tab, an
  issue that waits on this card shows its step, for example "waits on #20 (lint)".
  Performance counts the lint record's `slotWait` with test waits. It gives the total
  seconds the lint commands waited, zero if a slot was free each time. The slot order, commands and time limits
  stay the same. The wait does not count against a command's time limit.

## Tests page

The Tests page shows the rows from the last read while Conveyor reads new ones.
If the tests have changed since that read, each Tests view shows "Data from <time>. The Board reads the new data now." at the top. The page asks again every 5 seconds while the build runs. The line goes away when the new data comes.
If the read fails, the Board shows the reason and tries again after a minute while you keep the page open.
If Conveyor has no rows to show yet, the page says **Reading the tests**.

On **Tests**, **Benchmarks** and **Cost**, a button that needs an admin is off for other users.
Point to it to see “Only an admin can do this”. You can still estimate the cost of a judge replay.

When `test.command` in `.conveyor/project.json` is empty, the Tests tab shows **no tests yet**.
Conveyor records the Test step as skipped and gives the reason. It skips the push checks at landing and
the release suite. Git still runs the project's pre-push hook at the push.

The Tests tab splits into seven views in its ribbon:

- **File Explorer**: the figures and the table of active tracked test files.
- **Diff Scan**: the [Diff Scan](#diff-scan) panel.
- **Test Map & Suite Speed**: the Test map with the Suite speed box beside it.
- The view of the edits: Test edits by cards, Removed by Optimize, Historical Deleted, and Recent actions.
- **Suite Reset**: the [Suite reset](#suite-reset) view.
- **Trim Tests**: the [Trim tests](#trim-tests) view.
- **Test Settings & Auto-file**: the Test settings panel.

**Test Map & Suite Speed** shows map coverage, wall time and CPU time for the last whole run, and how many
accelerators are on. In the list of files that used the most CPU in seven days, click **Inspect** to open a file
in File Explorer. Above the cards in a speed plan, **Select all visible** checks the cards in all waves.
**Invert** reverses the checks and **Clear** removes them. These buttons skip cards already filed.

The Test map part shows the state of the [test map](configuration.md#the-test-map). A made map shows how many source
files and test files it maps, how many commits it is behind main, when it was made and how long its run took. It
also shows how many test files the map could not map. A folded list gives each of these files with the reason. The
map does not use these files to pick the tests of a card. The other states are "Not made yet", "Off" and "Failed", with the reason. An admin can click **Build the test map** to
make the map now. Before you click, the part names the coverage tool and the time of the last whole-suite run. The
build runs your whole suite once on the build machine, on a test slot. While it runs, a bar shows how many test files
have run, and **Stop** ends the build. When the build ends, the part shows its result as a chip, then the measures
Took and Ended, and the reason when it failed. The Board refuses the button to
a member. When the map is off, when `test.map` names a map that your project keeps itself, or when your language has no coverage tool, the part tells you and shows no button.
A map that your project keeps itself shows as "Project-maintained map", with how many source files and test files it maps.

When a made map is behind main, the part shows **Update map** before **Rebuild**. This is
also true after a failed run that kept the map. An
update runs again only the test files that changed or cover a changed file
(`conveyor.sh testmap update`, see [commands](commands.md)). Some changes make the update build the whole map. While
a build or an update runs, both buttons give way to **Stop**. When an update ends, the part shows "Last update" and
the measure Ran again, with the number of test files it ran again. Only an admin can update the map. A map at the head of main shows no update button.

The Suite speed box shows the newest full-suite run that ran every file, under the label "Latest full-suite run", as
four measures: Wall time (the time it took from start to end), CPU (its CPU seconds), Files and Ended. A run again of only some files does not count. With no such run, it shows "No
full-suite run timed yet." When that run is a Board full test run that waited for card tests, the box shows "Waited
<time> for card test runs to get a test slot" below it.

Under the latest run, two side-by-side sparklines show **Wall time** and **Recorded CPU** for up to the 20 newest
eligible full-suite runs (hand runs, partial runs, runs without numeric wall time and runs before the time set in
**Test history starts at** do not
count). A hollow amber ring marks a run that waited for card test runs. When fewer than two eligible runs exist, the
box shows a short note instead of sparklines or a comparison. When a metric has fewer than two recorded values, that
card shows a note instead of an empty chart.

With at least two eligible full-suite runs, **Since the previous full run** shows counts for **Started failing**,
**Passed again**, **Newly present**, **Absent**, **Skipped** and **Todo**. Missing or null skip and todo counts show
as `unknown`, not `0`. A line below states `Counts from X of Y files.` so you can see reporting coverage. When file
results are unknown, a note says that they did not count as passing or as pass/fail transitions. When the file sets
differ between the two runs, a note names the change.

Open **Changes since previous run** to list the bounded preview of files in each bucket (up to ten per bucket, with
`Showing X of Y.` when truncated) and **Largest timing increases** (up to five files with valid timings in both runs).
A note explains that suite outcomes are recorded before isolated reruns, so they differ from causal verdicts. Click an
active tracked file name to open its row in **File Explorer**. Files no longer tracked there (such as deleted or renamed
tests) show as plain text. Deleted tests appear under **Historical Deleted**, or **Removed by Optimize** if a landed
Optimize card deleted or merged them, in the view of the edits.

Type a number of minutes in **Target (min)** (10 at first). The box shows the CPU budget of
that target: the cores of this machine, less the cores that `reserveCores` in the host file keeps for you, times the
minutes. The chips show whether tmpfs, the worker pool and the manifest cache are on now. A setting that you apply
shows in its chip at once.

Below **Test Map** and **Suite Speed Trends**, **Most CPU used by card tests · 7 days** shows up to five tracked test files
ranked by total recorded CPU seconds for card tests over the last seven days. If **Test history starts at** in the
Test settings gives a later time, the list counts only tests since then. It has three
columns: **File** (with the **Spine** chip when the file is in the Card Spine), **Recorded CPU** and **Timed card
runs**. Click a file name to open its row in **File Explorer**. The totals sum recorded card-test CPU only: surveys,
hand runs, whole-suite runs, reused passes and carried timings are excluded. When card runs in the window had no CPU
measurement (wall-only or untimed runs), the note under the table states how many. When no card-test CPU was recorded
in the last seven days, the list shows "No card-test CPU was recorded in the last 7 days."

**Plan suite speed** starts a session on the Tests model. The session reads the suite and plans the settings to
change and the cards to file for the target (`conveyor.sh testaction suite-plan`, in
[commands](commands.md)). It changes nothing. With no Tests model, the button is off and says "Set the Tests model
first." While the plan runs, the box shows the time used. Select **Show output** to read the session log.
Only an admin can start or stop a plan.

When a plan is done, its drawer opens in the box. Each setting that the plan switches has a checkbox, with its value
and the reason. **Apply N settings** sets the settings that you checked (`conveyor.sh suite-plan apply`). The cards are
in groups by wave. Each card has a checkbox, the CPU seconds that it saves, and a fold where you can edit its title and
text. **File N selected cards** files the cards that you checked, with your edits (`conveyor.sh suite-plan file`). While cards
file, the button shows a ring, a fill bar and the real count from the plan record (`Filing 3 of 6`), and the Board asks
for the Tests data every 2 s until the request ends. Each card row shows **Waiting**, **Filing**, **Filed** with a link
to its card or issue, **Not filed** with the reason, or **Not sent**. On success, the button turns green with the count
for 2.5 s. If a card fails part way through, the button becomes **Try the N again** and sends only the cards that were
not filed or not sent. If no answer comes back, the Board shows how many cards are filed and completes the count from
the next snapshots without calling the request failed. If you reload while some cards of a plan are already filed, each
row shows its state from the record with no progress bar. When the button is out of view or you open another view, a
toast at the bottom shows the same count, a bar and **Show**, which brings the button into view. At the end, the toast
offers **Open Queue** and clears after 6 s; a failure or unknown result stays until you close it. On a phone, the toast
uses the full width above the safe area. The same button feedback shows on Tests settings **Save**, the selection bar,
**Apply N settings**, **Run scan**, **Stop**, **Confirm dismiss**, **Move N up to harm**, **Drop N stale/duplicate**,
and the Debug controls: a ring while running, green on success for 2.5 s, and **Try again** with the reason on failure.
If an edited card has an empty title, a title of more than one line or empty text, the Board says so and sends nothing. The build
machine checks all selected cards before it files any. If it refuses a card, it files none and shows the reason (for example,
no `## Done when` section with an item, more than one `## Done when` heading with their line numbers, or a fenced code line
inside `## Done when` that changes its items). When a card's `## Done when` item matches the engine's patterns for a measured time or CPU
figure (such as a suite time limit with digits or a request to report CPU seconds), for a note on an issue, or for a
request only that whole test files pass, the build machine moves that item to `## Measured by Conveyor` at the end of
the card's text. An item written another way (such as a spelled-out time limit like "five minutes") stays in
`## Done when`. When every item moves, one item stays in `## Done when`. A
card filed before shows its issue or card, and you cannot check its checkbox. A checkbox or an edit changes nothing:
only these two buttons change a setting or file a card. When all the filed cards have landed, the drawer shows the
wall time and the CPU seconds of the newest full-suite run before the plan and of the newest one that tested a commit
with all the cards in it, and compares the CPU seconds saved with the sum of `SAVES` on the filed cards. A run that started before the last card landed does not count, even when it ended after it.
The times after show once a full-suite run tests a commit that contains all the landed cards. With no full-suite run before the plan, the drawer says that there
are no times to compare.

**Commit Patterns** sits inside **Self-heals › Code Audits** (`audit=patterns`, and legacy `?tab=tests&view=patterns` redirects there). It finds bugs that come back in your git history and proposes cards to stop them.
The heading shows the saved commit and how many commits came after it.
Four tiles sit above the scan controls. **Pending Review** opens **Proposals** and shows how many cards you can file,
how many are P0 or P1 and how many tiers have cards. **Self-Heal Triage** shows how many entries you can promote
or drop, or the number of clusters. **Landed Impact** shows how many measured patterns recur less often. Click
either tile to open its tab. **Scan Freshness** shows the commits since the saved watermark. Click it to go to
the scan controls. The fourth tab, **History**, lists earlier and closed patterns.

Pick the commits to scan in **Scan**:

- **Incremental**: the commits since the saved watermark commit, or all commits when no watermark commit is saved or
  that commit is missing from the checkout.
- **Last 30d**: the commits of the last 30 days.
- **All commits**: the whole history.
- **Area / file**: the whole history of one path. Type the path, such as `src/`.
- **Diff scan**: the commits of one range. Type `base..head`, or the SHA of one commit.

Pick what the scan reads in **Source**: **Commits + Self-heals**, **Commits only** or **Self-heals only**. When you
do not pick one, a Diff scan reads the commits only, and the other modes read both. A scan of the self-heals reads
the Self-heals list, its dropped entries and the docs list. It does not change them.

The scan uses the Tests model. **CLI**, **Model** and **Effort** show the settings for this scan.
**Default effort** lets the CLI choose the effort. If you change the model for one scan, the Board
shows the effort it will send. You can change it before you click **Run scan**
(`conveyor.sh testaction pattern-scan`, in [commands](commands.md)). With no model, the button is off.
On a Board with no list of CLIs, leave **CLI** on the Tests model. When you click **Run scan**, the box
shows a bar at once, with "sent to the build machine, waiting for its answer." When the build machine starts the scan,
the box shows "Started." with its answer, until the scan shows as running. If you show another project and then come
back, the box is still there, also when you started a scan in the other project. If the build machine refuses the scan,
**Run scan** comes back with "Not started:" and the reason under it. If the Board loses the reply to **Run scan**
or **Continue**, it shows "The audit may have started." Select **Check status** to check the scan.
While the scan runs, the bar shows the current window and how many evidence windows are reviewed. If the count is unknown,
the bar shows activity only. Select **Show output** to read the scan log. Only an admin can start or stop a
scan. The summary above the scan box uses the same **Review details** disclosure as the other Code Audits, with commit
and evidence-window counts.

The scan box gives the last scan time and the pattern and card counts. It leaves out closed and landed patterns.
Each tab shows its count. The line under the active tab marks your place. The date beside the tabs tells you
when the scan read the counts. They can change after that day.

**Proposals** shows the newest scan. Each tier shows its pattern count. Pick a tier to see its cards.
The Board lists empty tiers together. A **Multi-card pattern** chip shows each card's place in its group.
For a pair, it also gives the other card number, even if a filter hides that card.
Press `/` to search. Sort by **Highest recurrence**, **Severity** or **Card #**.
When you filter or search, **Reset filters** appears. It restores the
full list and the original order. Each pattern shows its severity, how often it comes back in a week and its
status when filed or dismissed. A dismissed pattern also shows the reason. You
cannot choose or edit a card of a dismissed or closed pattern. A `LINT` pattern with no
signature can have a match: a line `MATCH: <glob> | <regular expression>` under its PATTERN line, which the scan
tests on the commits that the pattern's cards cite. A fix shows the pattern when the match finds a line that the fix
removed and no line that it added. Another commit shows it when the match finds a line that the commit added and no
line that it removed. The match must show in 2 or more of these commits, and find 5% or less of the lines of its
files now. Lines under a `fixtures`
folder, lines of a moved file, and test files (unless the glob fits only test files) do not count. A pattern whose
match passes shows `Matches <n> of <m> proof commits`. A match that does not pass is in the scan's skipped lines, with
the reason, and its pattern stays.

The chips and path come first. Below the title, the card explains the problem and shows the rule it guards.
The proof commits and the **Also fits** count, when available, sit beside the card buttons.
Each commit links to GitHub when the project's origin is on
GitHub. The card text starts folded. Click **Preview spec** to read the formatted text and any **Also fits**
samples, or **Expand all specs** to read every visible card. **Edit** opens the title and text on that card.
The card shows **Edited** until you restore both the original title and the original text.
While you type, the card stays in view even if you remove the last word that matched your search.
**Copy** copies its text. **Guards** shows the rule the card proposes. Each card can have a line
`RULE: <one sentence>`: what the card makes sessions do or not do. The scan compares that sentence with each paragraph
and list item of your rule files: the core card rules, your project's card rules, and an area rule file when the
card's target is that file or a proof commit changed a file of that area. The scan counts content words. It leaves out
common words such as "the" and "a", keeps "not", "never" and "without", cuts plural and tense endings (and a trailing
"e") so forms such as "write" and "writing" count as one word, and counts each different word once. When 60%
or more of the sentence's content words are in one rule, the card shows a **Rule overlap** note below **Guards**:
`Similar to a rule you have, in <file>: <the first 100 characters of that rule>`. When that cut ends in a code span, the note stops before the span. For a `LINT`, `TEST-INVARIANT` or
`REFACTOR` card, the note also says "If this check replaces that rule, say so in the card's text before you file it."
The note changes nothing: you decide. A card with no `RULE` line, a `RULE` of fewer than 5 content words and a
`RULE-AUDIT` card get no note.

**Select all visible** checks the cards you can file in the current list. **Invert** reverses those checks.
**Clear** clears all checks. A checked card has a blue border. The bar at the foot of the page shows the
count and numbers of the checked cards and how many the filters hide. **File N selected cards** files all checked cards with your edits, including
those hidden by filters (`conveyor.sh pattern-scan file`). The Board sends
up to 15 cards per request, in wave order. It waits for each request to finish before it sends the next.
You can still search, sort and read cards while the Board files them. Changes to your selection apply to the next filing.
The button and each card row show the same filing count, retry and lost-answer states as Suite speed, and a toast
follows the filing when the button is out of view or another view is open.
If you switch projects, the Board continues filing in the original project. If a request fails, the Board stops
and shows the earlier results with the reason. If the Board gets no answer, the Board shows how many cards are filed
and completes the count from the next snapshots. Cards already filed stay filed. A card that is filed shows "Filed"
with a link to its issue or card. You cannot check it or edit it again. Click **Dismiss** to show a reason field on the pattern.
Type one line and click **Confirm dismiss**
(`conveyor.sh pattern-scan dismiss`). A later scan does not propose a dismissed pattern again, and you cannot file its
cards. A checkbox, an edit or a reason changes nothing: only **Run scan**, **Stop scan**, **Confirm dismiss**, **File N selected
cards** and the buttons of the self-heal parts below send to the build machine.

A closed pattern is a proposed pattern that no longer applies. The build machine does not file its cards. A scan closes
a proposed pattern in four ways:

- The file that the pattern targets is no longer in the project.
- The scan gives a line `GONE: <pattern id> | <reason>` for it.
- An **All commits** scan, or an **Incremental** scan when no watermark commit is saved or that commit is missing from the checkout, with the source **Commits + Self-heals**, does not find it
  again, and no scan found it in the 14 days before. The reason is "not found again by the scan of <date>".
- An **All commits** scan, or an **Incremental** scan when no watermark commit is saved or that commit is missing from the checkout, with any source, does not find it again
  with a card it can read, and the scan's prompt named it as a known pattern. The reason is "the newest scan did not find it again".

A scan does not close a pattern that it also finds again. The pattern stays proposed, also when the scan gives a `GONE`
line for it or its target file is gone.

A later scan that finds a closed pattern again proposes it again. In **History**, choose **Closed** for closed
patterns, newest closure first. **Earlier** lists proposed, filed and dismissed patterns that the newest scan
omits, newest first. **All** shows both lists. Filter by tier or search the rows. Use **Show more** or **Show all**
to read a long list. Each row gives the pattern, tier, severity, summary, status and date. A closed pattern
shows the date and reason it closed. Other dates are when the scan last wrote the pattern. A dismissed pattern
stays in **Proposals** until the newest scan omits it. Landed patterns appear in **Landed Impact**.

When the scan counted recent commits for a pattern with a match or a signature, a line in the preview says how many
it also fits: `Also fits <hits> of the <commits> commits through <short head> (<days> days)`. The scan reads up to
the newest 500 commits of its head commit. It does not read merges or the proof commits of the pattern. With no hit,
the line is `Fits no other commit of the <commits> through <short head> (<days> days)`. When the time limit stopped
the count, the line ends with "stopped at the time limit", and the numbers are of the commits that it read before the
stop. Under the line are up to 3 of these commits, the newest first. Each shows its short SHA and the file and line
that the pattern fits. When the project's origin is on GitHub, the SHA is a link to the commit, and the file and line
are a link to that line in that commit. No line shows when a pattern has no match and no signature, when the detector
could not run or failed, when the pass read no commit, or on a scan saved before this count was recorded. Many hits
in commits that fixed nothing can show that its match or signature is wrong.

Open **Self-Heal Triage** after a scan that read the self-heals. Each queue has its own **Select all** and
**Clear** buttons. An empty queue shows **All clear**.

- **Promote to Harm**: the self-heals that the scan finds to be real bugs, then the open P0 and P1 harm entries and
  the entries on a file or of a kind that often moved up to harm before. Each shows its id, its severity and why.
  **Move N up to harm** moves the entries that you checked up to harm (`conveyor.sh heals harm`). Click it, then
  click it again. Each entry gets its own follow-up card at once and leaves the list.
- **Drop Stale / Duplicate**: the self-heals whose file is gone, whose quoted line is gone, or that repeat a newer
  entry on the same file and line. A duplicate names the newer entry that stays. The Board checks all the open
  entries in this group, even when the scan gives the model only the first 50. Clear any that you want to keep.
  Click **Drop N stale/duplicate**, then click it again. Conveyor drops the checked entries that are still open
  (`conveyor.sh heals drop`). It skips entries that left the list or that a batch card holds.
- **Root-Cause Clusters** shows the number of entries and areas in each family. Click a family to filter the
  proposed batches by name or sample entry. Click it again to clear the filter. Click **N entries** to see a
  batch's IDs and **Copy IDs**, or use **Expand all IDs**.
  Below the counts are the batches that the scan proposes, with their area (or
  many areas), their ids and the cause. When a card of a pattern in a tier cites an entry of the group in its proof, **File
  prevention card** files that card. When batch cards already hold or fixed every entry of the group, the row shows
  **Batch cards filed** even after a reload. Otherwise, **Batch-fix cluster** files batch cards of the remaining entries
  (`conveyor.sh heals batch`). Click it, then click it again. A large group gets more than one batch card.
- **Escalation Radar** ranks areas, files and families by how many self-heals moved up to harm before.
  The number beside each column title counts all rows, including those hidden until you choose **Show all**.
  Use **Show all** to see more than six per list. The scan puts these patterns before P3 cleanup.

For **Promote to Harm**, only the open entries that the model names are checked at first. A change
of the entries that a button acts on ends its first click, and so does a wait of 5 s. Other changes on the page keep
its question. For a large selection the Board sends one request at a time, with up to 400 entries per drop.
The Board shows progress, the result or a refusal beside the button for each move or drop.
To start a scan of the self-heals alone from the Self-heals tab, use **Audit patterns**
([Self-heals tab](#self-heals-tab)).

**Landed Impact** shows the share of each outcome in a bar. Filter by outcome, search the table or click
**Reset** to see all landed patterns. Each row gives the pattern, summary, counts and outcome.
When no pattern has landed, the table says "No landed patterns measured yet." A scan counts the commits after the
landing commit, and the same number of commits before it (or fewer when the history is shorter). The landing commit is
on neither side. When the card was filed from a scan of one area, the scan counts only the commits and lines of that
area. On each side, an exposed commit is one that adds or removes a line in a file that the pattern's signature or
match reads, and a hit is an exposed commit with a line that the signature or match finds. For a match, only an
added line counts as a hit. **Before → After** shows hits out of exposed commits on each side. The percentage
is the relative change in the share of hits. It needs exposed commits on both sides and at least one hit before
landing. The outcome chip shows one state:

- "Not enough commits": a side has fewer than 30 exposed commits.
- "No hits before or after": both sides have 0 hits.
- "Lower after": the share of hits after the landing is lower than before.
- "Not lower after": it is not lower.

The words say what the scan counted, not what caused it. A count that runs for more than 10 seconds is stopped. Its
pattern shows "Rate not available: time limit" and no numbers, and the scan goes on. A pattern whose record keeps
only the old rates a week shows them with the word "estimate". The outcome says "Waiting for
commits" until a scan counts the pattern. A pattern with no signature shows "Not measured" until a scan counts it with
its match. A pattern with no signature and no match stays "Not measured": a scan cannot count it. A
pattern whose signature a scan does not know shows "Not measured" too, with "no scan counts its signature".

"Test history starts at" in Test settings uses the time zone from Account & Security and the date and clock from Preferences.
Conveyor saves the time in UTC. Enter the date and time, including seconds, in the format shown in the field. The page counts only the
runs, failed steps and flaky entries on or after it: the table, the figures (with the slot wait and run time of the
card Test steps), the whole-suite run, the runs in the Suite speed box and its drawer, the Fix failures and Fix the waiting drafts, the test rules, and the facts that
Judge gives the Tests model. It deletes nothing. Older runs stay on record,
and an empty value counts every run again. A change is saved in the control record
(`conveyor.sh test-settings history-start`). Use it after a change of machine or of test command, when the old runs no
longer say how fast the tests are.

The figures count the active tracked timed files, the active files slower than usual and the active files that wait more than they work, and give
the slot wait and run time of the card Test steps of 7 days. No test file has a CPU budget. Click the figure of files
slower than usual or that wait, and the table shows those files only, as their filter chip does. When the pack sets
`test.main` and the rule `rules.nightly` is off, click **Nightly off** to open **Nightly whole-suite test**
on the Rules tab. When the Spine is set and **Run the Test step** is off, click **Spine off** to open that rule.
Point at either chip for the reason. When the pack sets a Card Spine (`test.cardSpine`), another chip
says, for example, "Release Tier: 40 files · last whole run 11/16/2026": the number of test files that the Spine does
not list, and the date of the last whole-suite run. The chip is a warning when that run is more than 14 days old or there is none. The date
is the last time that every file ran together in Run full test suite, Push landed or a release (without reusing
cached passes). A card, a run of chosen files by hand or a nightly whole run can have run files since then without
moving that date, and the table shows the last run of each file. `conveyor.sh doctor` says the same in that case
([The Card Spine](configuration.md#the-card-spine)). With no Spine, the chip does not show.

When the search box is visible in **File Explorer**, **Diff Scan**, the view of the edits, **Suite Reset** or **Trim Tests**,
press `/` to search. In **File Explorer**, **Reset filters** clears the search and shows all statuses.
**Timed Files** clears the status filter and keeps your search. **Slot Wait (7d)** and **Run Time (7d)**
show how long card Test steps waited for a slot and ran tests. Each gives its share of the total.
When the last run with the cache has a count, **Passes Not Kept** in the **File Explorer** header
shows how many passes Conveyor could not save.

Tests and Self-heals show scan and audit times in the time zone you select in **Account & Security**.
Use **Time** and **Date** in **Preferences** to set the clock and date formats.

**Select all visible** checks all files that match, including those past the first page. **Invert** reverses
those checks. **Clear** also clears checks on files the filters hide. Open a row and click **Copy path** to copy its file name and path.

The File Explorer table shows the active tracked test files on `main`. **CPU Now** and **Median** give CPU seconds.
**vs Med** shows the change in red above 20% and green below −5%. **Last Runs** shows the times as bars.
**Runs** counts timed runs. **Last Took** gives the clock time of the newest run. Point at it for the date.
Then come **Clock/CPU**, **Caught**, **Mutants** and the status chips. A file with an issue links to it.
Click a file to open **Overview**, **Timeline**, **Judge** and **Mutation** below the row.
Each row shows the date and time of the last run and how long it took. If the runner gave no duration,
the row says "no time recorded". A file with no run says "No run on record".
For a whole suite, Conveyor checks file names against the commit that ran. A name without a folder
counts only if one test file has that name. A failed step still appears in the suite result.

The runs are those of card Test steps, of
whole-suite runs (Run full test suite, Push landed, and the suite of a release) and of runs of chosen files by hand,
and the times the test-speed survey saved in `.conveyor/test-times.json`. A file that only a run by hand ran shows as
run, with its result, and the page says "run by hand" for that run. The page names only a run of the whole suite as the
last whole-suite run, never a run by hand. A file with no time yet shows
"Not timed yet" in place of its timing figures and comes after the timed files. It still shows **Mutants**,
and a sort by **Mutants** puts it among the other files. A file with clock times only shows "Wall
only": its test runner's report gives no CPU seconds, so its CPU columns and Last runs show a dash. A file that only whole-suite runs run
(`wholeOnly` in the pack's `test.files`) shows "Whole suite only". Such a file starts other test files, and each of
them is timed on its own. It shows "Runs other test files". It never shows Slower than usual or Waits, and you cannot
optimize it or mark it slow on purpose.

Each file of the Card Spine (the pack's `test.cardSpine`, see
[The Card Spine](configuration.md#the-card-spine)) shows the chip "Spine". Click **Spine** to show those
files only. All 15 status filters stay in view. A filter with no matching files shows zero.

The table shows its first 50 rows. Under them, **Show 50 more** adds 50 rows and **Show all (N)** shows all N
files. The search, the filter chips and the sort use all the files, not only the rows on the page. The row of a file
that you open stays in the table, also when it comes after the first rows.

A Wall only file has no CPU seconds because no test runner's report gives CPU time. Overview says why and names the
runner from the pack's `test.report`. With no `test.report`, the clock time came from a `TESTRUN sec` line of your test
command with no CPU seconds. CPU seconds come from a `TESTRUN sec` line that `conveyor/tools/testtime.sh` prints, or
that the pool worker of `test.poolCommand` prints for each file.
When your test command runs only this one test file, is one plain command and gets no test list (`test.list` not set,
or `none`), the row has **Record CPU time**. It shows your test command now and the same command wrapped in the
helper. Click **Save the test command** to save it in the pack's `test.command`. Conveyor also wraps the pack's
`test.fileCommand`, the command a card runs each test file with, when it is one plain command. Only an admin can save it. The next
run of the file records its CPU seconds, and Wall only goes away. In all other cases the row says why no action can
apply, and shows none. Then wrap each test file's run with the helper in your test script (`conveyor/README.md`, Test
file times).

A Whole suite only file costs more than its own time. A card's Test step never runs it, so a change to it is tested
only by a whole-suite run. Overview gives the CPU seconds of the newest whole-suite run on record. To fix it, open
its row and click **Make it run alone**. The issue asks a card to make the file run by itself, or to move what it runs
into test files that the runner can list, and to keep what it tests. Before the card goes to review, Conveyor checks
two things. The pack must no longer mark the file `wholeOnly`. The file must pass when it runs alone with the change,
on a test slot, through the pack's `test.fileCommand`. When the change removes
the file, Conveyor runs the test files that the change adds or changes. When a check fails, the card is blocked, and
the reason says why. After the card lands, the row no longer shows Whole suite only, and a card's Test step can run
the file.

The Caught column shows how often a test file caught a real bug. Conveyor counts it from the card records: a card
Test step failed in the file, the card landed, and its landed change did not change the file. So the fix went into
the code. When the landed change did change the file, the file was changed to pass. Point at the count to see how
often that happened. A step of a card that did not land counts neither way. A step whose failed cases in the file
all have the verdict Main, Slow or Flaky (see Fails often below) also counts neither way, as the card's change did not make
them fail. A file with 20 runs on record or more and no catch shows "Never caught anything" in gray text, which is not a status chip. A file that never fails may
check nothing.

A file shows "Fails often" when 2 or more card Test steps failed in it for a reason outside the card's own change.
Conveyor gives each failure a verdict. Flaky: the case failed, then passed when it ran again. Main: the case failed on
main too. Slow means the case ran out of time in a file the card did not change.
Card: the card's own change made it fail, so the test did its job. Fails often counts the flaky, slow and main
failures, and the failures from before Conveyor kept verdicts ("no verdict on record"). It never counts a card
failure. Overview shows the kinds as count tiles after "Failed:", for example **1** flaky and **1**
failed on main too. A flaky count is amber and a failed on main too count is red.
Overview gives the Caught count, for example "caught 3 card changes". Card failures show
apart, as "failed on 3 card changes". Point at that text to see the cards. A card failure counts in Caught only when
its card landed and its landed change did not change the file. A case can also have the
verdict "a build machine fault": it failed on main too, but its inputs did not change since it last passed, or the
control tests on the same build machine failed with it and no change on main to its test file, or to a file linked
to it, explains the failure. Fails often does not count it. Overview of an open row lists the failed steps, each row
with its time, its card, and a verdict with the cases that have it. A step whose cases have several verdicts can show
as several rows, for example one case as "failed on main too" and another as "caught a card change".
Each failed step with kept output has a collapsed **Show output · End of failed output** toggle that opens the end of
that step's failed output in a scrollable text box. A step split into several verdict rows shows that toggle once.
The box stays open when the Board refreshes. It can include output from another file in the same step when no output
was kept for this file alone. Older failures with no kept output show "No output kept" and no toggle.

To fix a file that fails often, open its row and click **Fix failures**. The button shows when the file has a flaky or
main failure. It opens an issue preview, with the title "Fix the failures of the test file
<file>". The issue lists the failing cases, their kinds and the end of their output (as a quote), and the causes that Judge found.
When the file failed with no case line, the quote is the end of what that file printed, or the end of the run's
output when the file printed nothing.
It asks a card to make the file pass every time and keep what it tests. Its Done-when asks that the failing cases
pass in 10 runs in a row of the file alone on a test slot, and in a run with the other files of the suite. Before
the card goes to review, Conveyor runs the file alone 10 times in a row with the change. When one run fails, the card
is blocked, and the reason names that run. Judge can help first: it reads the recent failures of the file, and its
verdict is stabilize when it finds the cause in the test (shared state, timing, order, environment or a fixture).

A file with hollow cases shows "Hollow". A hollow case passes but proves nothing. The kinds are `mock-echo` (it only
checks that a mock gives back what the mock was told to give), `text-only` (it only checks that a file contains some
text), `no-assert` (it has no assertion) and `defined-only` (it only checks that a value is defined or truthy). For a
JavaScript or TypeScript test file, Conveyor finds the clear cases with no model: a case with no `expect` or `assert`
call, and a case whose only assertions are `toBeDefined` or `toBeTruthy`. When Judge this test ends, its hollow cases
replace these. Click the "Hollow N" filter chip to see only these files. The Judge tab of an open row lists its
hollow cases, each with its kind and the reason.

To fix the hollow cases of a file, open its row and click **Fix hollow cases**. The issue preview lists each hollow
case with its kind and reason. The issue asks a card to make each case assert the behavior that it names. When
another test already proves that behavior, the card can delete the case. It then names that test on a line
`COVERED-BY: <test file>: <its case> | <the deleted case>`. Before the card goes to review, Conveyor runs the hollow
check of Judge on the changed file. When a model of another family than the builder's is set up, the check runs on
that model. Each check counts toward the card's cost and USD limit, even if the call fails. If the judge stalls
and tries again, the cost is an estimate because the first try's usage is missing.

When the check still finds a hollow case that the issue names or that the card adds or changes, or a
deleted case has no COVERED-BY line, the card is blocked, and the reason names the cases. A hollow case in another
part of the file does not block the card. It goes to the Declined list of the card. The file stops showing Hollow when a later run of Judge names no hollow case.

A file shows "Waits" when its last run took more than 2 times its CPU seconds on the clock. The file waits more than
it works: it sleeps, polls, or waits for a timeout, a lock or the network. Judge reads the clock and CPU seconds of
its recent runs and names each wait on a line `WAIT: <case> | <kind> | <file:line> | <reason>`. To fix the file, open
its row and click **Fix the waiting**. The issue holds the clock and CPU seconds of its recent runs and the waits that
Judge named. It asks a card to remove or shorten the waits and keep what the cases test. Before the card goes to
review, Conveyor runs the file alone 3 times in a row with the change, each run on a test slot. Each run must pass
and take at most 2 times its CPU seconds on the clock. When a run does not, the card is blocked, and the reason names
that run.

A test must check what it protects directly. Some files check it through a proxy: they run other test files or the
suite runner, run the real loop, or wait for a real process with a poll such as `wait_until`. An earlier Judge
report can have the verdict indirect. It lists proxy checks on lines that start with
`DIRECT: <what it protects> | <the direct check> | <the cases that must keep passing>`. The cases are the text
after the last `|` of the line. A DIRECT line keeps only the cases that the file has. The record lists the other
names as dropped. With that verdict,
**Rewrite as a direct check** is the step that the Board suggests. A Whole suite only file does not get it, because
the check of the card runs the file alone: make it run alone first. The button opens the issue preview, with the title
"Rewrite the test file <file> as direct checks" and the DIRECT lines in its text. A `|` inside a field shows as
`/`. You can edit both before you file it. The text keeps every DIRECT line and the line of the last runs. When they
do not all fit in one issue, the button opens no preview, and the line under it says why. When a new "Test history
starts at" counts more runs and the text then does not fit, the open preview closes, and the line says why. Conveyor checks the card as an Optimize card. The change must keep the
file and each case that a DIRECT line names and the file had before the change, and add or remove no other test
file. The check skips a name that is not a case of the file. When it drops one of those cases, the card is blocked, and the reason
names the case. The file must also pass alone with the change, in fewer CPU seconds than on main's code in the same
step (than its last runs, when the run on main's code gives no CPU seconds).

Conveyor also finds proxy checks with no model and no test run: it reads each test file of the default branch. A line
that starts another test file or the suite runner is a proxy check. The suite runner is the pack's `test.command` or
`test.full`, `.conveyor/test-full.sh`, or the suite runner of the Conveyor engine, and a test file is a path with `.test.` in its name. A line that calls a poll helper is a proxy check too. The poll helpers are in the pack's `test.pollHelpers`
(`wait_until` when it is not set). Point at the "Proxy checks" chip for the line numbers and text.
In Overview, each line says what it does and gives the comment that
says why: the comment at the end of the line, or the comment lines just above it. When there is no such comment, the
line says so. When the table is
wider than the panel (for example, a Small panel), the other columns (including File) scroll sideways while the Status
column stays at the right edge of the panel, so you can read it without scrolling. Click the "Proxy checks N" filter chip to see only these files. A command that is only text in a
heredoc can also show as a proxy check.

A file with no run on record shows "Never run". A file whose runs are all before the test history start ran, so it
does not show "Never run". When Conveyor can tell why, Overview gives the reason. The pack's
`tests.patterns` or the test command do not match the file, loading the file fails (with the error), or the file is
skipped (with its skip markers). Open its row for two actions. **Make it run** opens an issue that asks a card to
make the test command run the file, or to fix what stops it. After the Test step of the card, Conveyor checks that
the step ran the file and that the file passed. When it did not, the card is blocked. **Delete it** opens an issue
that asks a card to delete the file. For each case that matters, the card names the test that proves it on a
`COVERED-BY` line. The review of the card checks these lines, as it does for an Optimize card that deletes a file.

A test file that you run yourself counts as run when you record its result. `conveyor.sh tests run <test file>...`
runs each file that you name, one at a time, with the pack's `test.fileCommand` on a test slot, and records the
results. It runs no file that the pack marks `wholeOnly`. `conveyor.sh tests record <results file>` records the
results of files that you ran with another command. The page shows such a run as "run by hand", with its result. The
two commands are in [Commands](commands.md).

The Mutants column shows the newest mutation check of a file, as "14 / 20": the check made 20 small changes
(mutants) to the code that the file tests, and the file failed on 14 of them. The column shows a dash until a check of
the file finishes with at least one mutant. It also shows a dash after a failed check or a check that ends with no
mutants. Point at the count to see when the check ran and on which commit. A check that runs, waits in the
queue or is paused also shows "running", "queued" or "paused". The Mutation tab of an open row shows the state of its check: queued, with
its place in the queue; running, with the mutant it runs ("mutant 4 of 20"); paused for a card; or done. Once a check
has generated mutants and is not queued, the tab shows the generated and no-result counts beside the state (such as
"20 generated · 3 gave no result"). Older snapshots without `noresult` show only the generated count. When the check could not mutate one or more source files, the tab shows them
in a folded **Sources that could not be mutated (N)** list. It lists each mutant that survived: the source file and
line, the line before and after the change, and "tests still passed". When the project has a valid repository URL and
the check records a full 40-character commit SHA, the source file and line link to that exact line at that commit.
Otherwise they show as plain code. A surviving mutant shows a change that the tests do not see.

Point at a column heading, or move the keyboard focus to it, to see what the column shows. Click a column heading to
sort the table by that column. Click it again to reverse the order. An arrow shows the column and the direction. Until
you pick a column, the files that need a look come first, then the highest CPU seconds. Type part of a file's path, or
part of a case name, in the search box to see only the files that match it. The search matches file paths and case
names. A row that a case name found shows that case beside the file name. The search and a filter chip work together.

On a phone, the table has no heading row. Each test file is a block. The first line has the checkbox and the file's
name. Then come the figures, three to a line, each under the name of its column. Then comes the status, on its full
width. Open the file to read its notes in Overview. The bar above the
table has the checkbox that selects every file that matches. To sort the table on a phone, pick a column in the
**Sort by** list in that bar. It sorts as a first click on that column heading does. Click **Reverse** to reverse
the order, as a second click on the heading does.

Click a file's name to open its row. The row has four tabs: Overview, Timeline (with its count of events), Judge and
Mutation. Overview shows first. Use the left and right arrow keys to move between the tabs.

Overview starts with a box that says what state the file is in: its CPU seconds now, after which Optimize
cards and by how much each one changed it, and whether its runs are slower or faster than usual. Under it is the
verdict of Judge as a chip with its reason in one line, and **Full report**, which opens the Judge tab. Then come the
buttons for the next step: Judge, Optimize (**Optimize again** after an Optimize landed), **Fix failures** (on a file
with a flaky, slow or main failure), **Fix hollow cases** (on a Hollow file), **Fix the waiting** (on a file that Waits),
**Make it run** and **Delete it** (on a file Never run), **Make it run alone** (on a Whole suite only file), **Rewrite as a direct check** (when an earlier verdict is indirect, on a file that is not Whole suite only), **Split it**
(when the newest verdict is split, on a file that is not Whole suite only), Run and More. The step that the Board suggests is the primary
button. Six tiles follow: the CPU seconds now with the median, the last 4 runs as bars, the last Optimize as a
percentage with its issue and its CPU seconds before → after, the clock time with its clock / CPU ratio, the bugs
caught and the mutants caught (or "not checked"). Point at a bar, or move the keyboard focus to it, to see its CPU
seconds. The failures of the file come next, when it has any. Last, the 3 latest events, with a button that opens
the Timeline.

The Timeline lists every event of the file, newest first: its runs (each with its card's issue, "whole suite" and
its result, "run by hand" and its result, or "test-speed survey"), its Optimize issues, the test edits of landed cards and the runs of Judge. The filter chips All, Runs,
Optimize, Test edits and Judge show one kind of event. A test edit shows the issue of its card, as a link, and its
time. A weakened edit has the chip "Weakened". When you open the Timeline, the Board reads the older runs and test
edits of the file from the machine Conveyor runs on, and adds them below the newest. While it reads, the Timeline says
so. If the read fails, the Timeline gives the reason, and the Board reads again the next time you open the Timeline.

The Judge tab shows the newest result of Judge: its verdict once at the top, then its full report. When Judge names
the causes of the failures, the tab lists each one as "<case> | <kind> | <reason>". The Mutation tab
shows the mutation check of the file. A tab's content is never taller than the window under the page head: a long
one scrolls inside its tab.

Judge (Judge this test) and Run (Run this file now) start at once.
Click **Optimize** to measure the file and ask for a read-only plan. Overview shows the wait and the
time used. **Optimize Plan** shows the top five cases by elapsed time and by CPU seconds. It gives the
file and line of the cause, changes to try, helpers the card may edit, expected savings, checks to keep
and the challenger's objections. Confidence tells you whether Conveyor measured each case or only the file.
With a `file-only` profile, you can still build a plan if it points to the file and line where the
test spends time, such as a fixed wait or setup that runs for each case.

- **Build** queues a card for the proposed change. If main has changed, click **Optimize** again.
- **Keep** closes the plan in this tab. **Show kept plan** opens it again. Neither files a card.
- **Mark slow on purpose** opens the reason for you to edit. Click **Save** to stop the CPU rules
  from filing issues about the file. A plan that says KEEP gives you the reason.

The latest card's paired proof shows the median before and after, and CPU seconds saved in each pair.
A negative saving means the change cost more. CPU time, the sum of case times and wall clock time
are separate. Cases can run together. A dash means the measurement is missing. See Timeline for
earlier cards. Conveyor alternates the order of the runs. A change wins a pair if CPU time or
wall time falls. Conveyor leaves out pairs where either run seems to reuse a saved result.
All remaining pairs must improve. If 2 of 3 improve, Conveyor runs 2 more and requires 4 wins in 5.

The target is a cut of at least 20% and 1 second in median CPU time. The same cut in median
wall time counts if median CPU time does not rise. If neither median rises, a smaller saving
also passes. The proof shows **small gain** and the card goes on to tests and review.
An **inconclusive** result keeps the change for review.

More holds Explain the slowdown,
Mutation check, Split it, Keep a case off, Close its issue as done and Mark as slow on purpose
(`conveyor.sh test-settings`). Use the arrow keys to move in the More menu, and Escape to close it.

An issue that you file from the Tests page goes to the queue. When the Rules tab's Your new issues start in is Held, the
issue is held. `conveyor.sh testissue <test file> <title> <body>` files the same issue from a shell. A Foreman
session runs it as `foreman.sh ask <project> testissue`: the issue is held too, and the command says so.

When the Rules tab's **Tests page actions** (under **Foreman acts without asking & Skip GitHub issues**)
is On, issue buttons start a card without a preview. Optimize still waits for **Build**. The row
says "Card queued with no GitHub issue". The loop picks
such a card before the queue. On the belt the card shows as "Tests page: <file>", with its title. `conveyor.sh
testissue` does the same when the switch is On, also while Your new issues start in is Held: you asked for the card. For a
Foreman session it files no issue either, but the card starts held, and the command says so. The card waits for your
yes: `conveyor.sh control release <card id>` releases it.

Split it shows the issue first, with the title "Split the test file <file>". Its text asks for two or more test files
of the same area, with each case kept once and unchanged, each new file under 600 lines, and the test map updated. When the newest verdict of Judge is split, the text also gives
the reason of Judge. Edit it, then click "File this issue". On a Whole suite only file, Split it is disabled: the file
runs other test files, so split one of those. The reason shows under the menu, and the arrow keys still reach the item. When the newest verdict is split, Split it is a button of the row and
not in More.

Explain the slowdown gives the model the file's recorded times and the window where its time went up: from the last
run at its usual time to the first slower run. The model gets each commit made in that window that changed the test
file, a file that the test map links to the test file, or a file that the map shares with most tests (such as a shared
test helper). When a card's test step is the first slower run, the commit that landed that card is in the list too,
if it changed one of these files. Commits that changed only other files are not in the list. For each commit, the
model gets its card and issue, its time, its subject, its changed files with their line counts, and its diff of these
files. The commit of the card of the first slower run comes first. The other commits come oldest first. When no such
commit was made in the window, the facts say so. The model must weigh every commit in the window. It must not blame
a card only because that card's run was the first slower one. The model cannot run git. When the diffs are too long,
the model gets their start and a note that says which lines and files are left out. All times are in the time zone
you chose in **Account & Security**, on the clock that is set in **Time** in Preferences when you click Explain the slowdown.

Mutation check queues the files you choose (`conveyor.sh mutate ask`). Each file waits until no card is building
or testing and no test run needs a slot. The loop checks the queue once a minute so queued files still run
after the Board restarts. If you run `conveyor.sh mutate` on the same file while a build keeps it waiting,
the file stays in the queue. Conveyor checks one file at a time. If a running check pauses for a card,
choose Mutation check again to resume at the next mutant.

An open row also shows its newest action, in a box under its buttons. When Judge ends, its result moves to the Judge tab. When you click Judge, Run or Explain the
slowdown, the box shows at once, with a bar and "Starting", until the build machine answers. When the build machine
takes the action, the box shows "Asked" until the next update says whether the action runs or waits. A queued action shows a
bar, "Queued, N ahead" and Stop. While it runs, you see its time bar, the time it used and Stop.
When the action writes a log, select **Show output** to read it. The open log updates with the Tests list.
Select **Copy** to copy the text. When the action ends, you see its result in the same box. When the build machine refuses the action, the box shows "Not
started" and the reason. With no model for the test actions, Judge and Explain the slowdown send nothing, and the box
says "Set the Tests model first.". Mutation check shows its place in the queue, its mutants and time
as it runs, then its result. Optimize leaves out files that run other test files.
The text of Judge and Explain the
slowdown shows as formatted text: paragraphs, bold, lists and code. Copy copies the text as the model wrote it. A
Judge result starts with "Verdict:" and gives keep, delete or stabilize. For delete, or for an earlier verdict of speed up, split or merge, click
"Optimize with this verdict" to open the Optimize issue with that verdict and its text. When the verdict is
stabilize, the same button opens the Fix failures issue, with the causes that Judge found. The page scrolls to the
issue, which shows the verdict, and the cursor is in its text.

An open row shows each of its cases that is kept off as flaky, with a **Put back** button. Put back closes the
case's flaky issue, and the case runs on card test steps again. A flaky issue can hold more cases of the same area.
Then the button names each case of the issue, and so does its result, because they all run again.

Each case on a line of the Failures list of an open row, and each case that is kept off as flaky, has a Debug button.
Debug opens the "Debug a case" box under that list. The box has 1 to 3 [debugger](tests.md) rows, each with a CLI
on the build machine, a model and an effort. The first row shows the Tests model when it uses one
of these CLIs. If a model is not in force for its CLI, Conveyor lists the models you can use and starts no
debuggers. Under the rows, the box says how many debuggers you can start and how long each can run. Click
"Start <n> debuggers" to start one debugger for each row (`conveyor.sh testaction debug`). Cancel starts
nothing. The Debug run box of the file then shows the report of each debugger side by side (on a phone, one under
the other): its CLI, model, effort and state, the Fault and Runs of its report as chips ("fault in the test",
"fix: 10 of 10 passed", "before: 9 of 20 failed"), its Cause, and its Evidence lines. A running debugger shows
"running <mm:ss> of <limit>" with a bar, and "No report yet" until the first part of its report shows. "▸ Show the fix (<n> lines, <k> file)"
opens the diff of the fix in place.
The build machine compares each Evidence line at the commit that the run used with main now, and the line shows "matches main" or "changed on main"
before its text. The box compares again each minute while it shows.
When main has new commits since the run, the box shows "Main moved <n> commits since this run". A report that does
not have one of the headings Cause, Evidence, Fault, Runs and Fix shows "the report has no <heading>". Stop stops one
debugger, and Stop all stops all of them. Full report shows the whole report and the diff. A long diff line scrolls sideways in its box. File this fix files an
issue with the title "Fix <case> in <file>". Its body starts with a "## Done when" section: the case fails no more
for the cause found. Under the heading "## The debug report" come the Cause, Evidence,
Fault, Runs and diff of the report. After filing succeeds, the button reads "Filed" and stays off so you cannot file
the same fix twice. It does the same when the build machine accepts the filing but its reply body is lost on the way.
The list under the reports shows the earlier debug runs of the file. Click one to show it.

The Timeline lists each Optimize issue filed for the file, each older "Speed up the test file" issue, and each card
that an action on the Tests page started for the file with no GitHub issue. Each shows its link and its state as a
chip: open, building, blocked (with the reason after it), landed (with the commit), or closed without landing. A card
with no issue shows "No issue" in place of the link. A landed issue or card also shows the measure Fix (sped up,
split, merged into a file, or deleted, with each file that took its cases as code), the measure CPU (the CPU seconds of the file before → after the fix with the
change as a percentage), and "Helped" or "Did not help". When the file ran since the fix landed, the measure Since it
landed shows the median CPU seconds of those runs. The first run after the fix has a mark in the table's Last runs and
in the Timeline, while the row still shows that run. When a mutation check of the file ended before the fix landed and
another ended after it, the Timeline also shows the measures **Mutants caught (of generated) before** and **Mutants
caught (of generated) after**, such as 9 of 20, each with a bar. Those historical records store only caught and
generated counts.

Test edits by cards shows what each landed card did to a test file that the project already had, newest first. A
new test file is not in it. Each entry shows the issue of the card, the file, when the card landed and the counts as
red count tiles: assertions removed, expected values changed in kept assertions, skip, only or todo marks added,
timeouts raised and cases deleted. An edit with none of these counts shows the chip "Edited, nothing weakened".
Conveyor reads shell test files and JavaScript and TypeScript test files. A file of another kind shows the chip
"Edited, not read". The Weakened filter, which shows first, shows the edits with one of these counts above zero. All
edits shows every edit. Weakened edits on many cards show a pattern: tests that were made weaker to get green. The
Timeline of an open row lists the edits of its own file.

A file that an Optimize deleted, or merged into another file, is not in the table. "Removed by Optimize", in the view
of the edits, shows **Its last run** and **Its median** in CPU seconds. **Action** tells you whether the card
deleted or merged the file. **Landed** gives the time the card landed. **Destination / Coverage** names the
files that now have its cases. The last column links to the issue.

A test file deleted from `main` outside Optimize is not in the File Explorer table. It does not count in the Explorer
figures or the Tests tab badge, and it has no selection checkbox. **Historical Deleted** shows the file, its last recorded CPU time, last run and notes in the view of
the edits, separate from **Removed by Optimize**. Click its name to open its read-only history. You can inspect its
runs, Timeline, test edits, past Judge reports, mutation records and kept failure output, with no action buttons that run or change the file.

In the edits view, each list opens with up to 50 rows. Click **Show 50 more** for the next page.
Click a count or its tab to open **Test Edits**, **Removed by Optimize**,
**Historical Deleted** or **Recent actions**. All except Historical Deleted share a search box. The tabs keep
your search and filters. Click a tracked file in an edit or a merge to open it in File Explorer.

In **Recent actions**, choose **Optimize**, **Judge**, **Run**, **Mutation** or **Debug** to see one kind of action.
**All** shows the test actions, the latest mutation check for each file, the Optimize issues and the cards
with no GitHub issue, newest first. The heading counts running and queued actions. A test
action that runs shows the measures CLI, Model and Effort, and the measure Runs: the time it used of its time limit,
with a bar. Run this file now uses an engine command and no model, so it shows "engine command, no session" in place of
CLI, Model and Effort. A card
with no issue shows "No issue" in place of the issue link. Click a file name in it to open the row of that file. In a
Tests view with no table of test files, the click opens **File Explorer** with that row open. The name of a file that Optimize removed or that is no longer tracked on `main` is plain text, as that
file has no active Explorer row.

Each row has a checkbox. The checkbox in the heading selects every file that the search and the filter show. With one
file or more selected, a bar at the bottom of the screen shows how many, with Judge, Optimize, Run, Mutation check and
Clear. After Mutation check, the rows show
"queued", and the bar says that a check starts only when no card needs a test slot.
For **Bulk Optimize**, click **Optimize** in the bar. The Board sends the first five eligible files
in table order in one request. The build machine ranks them by CPU cost. Open each file to read
its plan and click **Build** only for the changes you want.

For Judge and Run, the bar shows the reply for each file, and each file
that it left out, with the reason: Optimize leaves out a file that runs other test files, and Judge needs a model for
the test actions. For each Judge and Run that started, the bar shows its state: queued with how many are before it,
running with its time bar, and then its result (the verdict, or passed or failed). Open "Its text" to read the text.
For each Mutation check, the bar shows the state of the check of that file.
For Judge, Run and Mutation check, the Board sends up to 20 files per wave. It shows "Wave 1 of 3…" and waits for each reply before it sends the
next wave. If the build machine refuses a file or a wave, the bar shows how many files it took and why it stopped.
The files it refused and the files the Board did not send stay selected.
If you switch projects, the Board continues to send waves to the original project.
When no reply comes back for Judge or Run, the bar marks no file as refused. It says that
the build machine may have done some of them, and that you must check the row of each file before you click again. When no reply comes back for Mutation check, the bar shows each file as refused.

**Optimize with this verdict** opens an issue draft for a verdict of delete or an earlier verdict
of speed up, split or merge. Fix failures and a verdict of stabilize use the Fix failures draft.
An Optimize card without a plan does not need a test that fails on main. The card must do what the
judge's verdict in the issue asks, address the real bottleneck, and keep every protected behavior and real caller
covered without weakening assertions or copying production logic. A file it keeps runs
alone on main's code and then with the change, in the same step. Other cards can start or end between the two runs, so
the load on the machine can be different for each run. With the change, it
must pass in fewer CPU seconds than on main's code, else the card is blocked with a reason that names the verdict and
both numbers (`conveyor/README.md`, Bug cards: the new tests fail without the fix). When the run on main's code fails
or gives no CPU seconds, the file must pass in fewer CPU seconds than the median of the last runs that the issue lists,
and the reason says so. For the verdict stabilize, the file may cost up to 1.10 times its cost on main's code (else as
much as those runs), and the build's reply must name the cause of each flaky case and how the change removes it. For the verdict merge, a file that takes in another test file runs with the
change, together with each other test file that the change modifies. These files may cost as much as they cost without
the change, run with the test files that the change removes. When the file goes into another test file, that file must pass with the change
and may cost as much as it did without the change plus the median of the last runs of the file it takes in, else the
card is blocked with a reason that names the failure or both numbers. Each file of a split must pass, and the files' CPU seconds summed must be at most the old file's plus a
start-up allowance for each new file. For a delete or a merge, the review names the
test that still covers each case of the file. Each file of an action on many files gets its own action or issue, and
its own answer. At most 3 test actions run at once. The others wait as queued and start in the order asked. Stop
takes a queued one off before it starts.

**Test Settings & Auto-file** puts the model seat beside the limits and survey. The rule cards are below them.
Each box shows where its settings are saved. To change the seat, pick the CLI, model and effort, then click **Save seat**.

- **Tests Model Seat** shows the CLI, model and effort that Judge and Explain the slowdown use. It
  is saved in the control record. "In force" shows the saved model, as the measures CLI, Model and Effort, only while
  you have a change that is not saved, or while the saved CLI is not on this machine. Then the CLI menu shows it as
  "<cli> (not installed)".
  A suite plan (`conveyor.sh testaction suite-plan`) uses the same model. When a card runs 20 or more test files with
  `node --test` or pytest from the checkout's root, and `test.poolCommand` is not set, the plan gives the built-in worker of that runner as a
  `test.poolCommand` toggle. For files that a card runs with Vitest, Jest, Go or Rust, it gives a card instead
  ([configuration.md](configuration.md#which-tests-a-card-runs)).
- **Pack Test Settings & Survey** shows the hard box and the files marked **Slow on purpose**.
  Both are read-only here. The hard box stays **On (pack-owned)**.
  To change a file's mark, open its row in **File Explorer**.
- **Test history**: "Test history starts at", saved in the control record (see [Tests page](#tests-page)).
- For **Test-speed survey**, pick Off, Weekly or Monthly and click **Save**. The schedule starts off.
  The pack stores `test.survey` and `test.surveyHour` (0 to 23 on the build machine).
  The Board shows the hours in your time zone for the next survey day, or today if the survey is off.
  **Last and next** gives the last issue and when the next survey is due.
- **Auto-File Rules** has a switch for each rule. Click **Enabled** or **Paused** to change it, then **Save**.
  The main switch for the test rules (`conveyor.sh testrules`), their guards and their fields are saved in the
  pack file. The preview of what the rules matched is under the switch. **Guards and filing log** opens below the rules.
  A rule with the measure `budget` shows no fields, only a line that says it is ignored: no test file has a CPU budget.
  Each log line shows its time, the chip "Filed" with the issue link or the chip "Stopped" with the measure By (the
  guard), the measure Rule and the file, with the rule and the file as code, then the reason. Each is in a box of its own (`conveyor/README.md`, Test actions).

### Suite reset

The **Suite Reset** view of Tests helps you move a large test suite to the Card Spine and the Release Tier. It does
what the `tests reset` commands do ([Commands](commands.md)), and it uses the same plan file,
`.conveyor/tests-reset.plan.json`. A plan that you make with `tests reset plan` opens here, and a plan that you save
here is the one the commands read. The view changes nothing on main. The view has no replay step: run
`conveyor.sh tests reset replay` from a shell before you apply. The view shows the result of the last replay.

When you open the view, or go back to it from another page of the Board, it asks the build machine for a new report. The report shows with the next update of the page.
The date above the file list tells you when the build machine made the report. If the request fails, the view shows
the reason and keeps the last report if one exists.
The Board shows the last report until the new one is ready. The head of the view gives the number of test
files and of whole-suite runs on record. Under it, three steps show where you are: **1. Report**, **2. Your plan** and
**3. Apply**.

Four tiles count the test files of each class: **Spine candidates** (with their total run time), **Release Tier**,
**Never failed** and **No run on record**. A file with too few runs counts with no run on record, and the plan keeps
it. The list starts with all classes, 50 files at a time, with **Show 50 more** and **Show all**. Press a tile
to see one class. Press it again or pick **All shown** to see all classes. Each file shows its run time, its runs
and failures, the cards that changed it and the date of its last change.

**Bulk assign** changes all files in the open class, or all classes if none is open. Search by path to narrow
the list first. Choose **Spine**, **Keep** or **Remove**. Remove skips files that a kept file loads.
**Reset draft to defaults** restores the saved plan, or the choices from the report if you have no saved plan.
The totals, **Save plan** and **Review and apply** stay at the foot of the screen.

Under the tiles, the view shows the result of the replay of past bugs: "<n> of <m> past bugs would be missed by this
plan". The count follows the switches: when you move the test file of a missed bug to Keep, the count goes down. A
test file that main no longer has counts as removed, also when the plan keeps it. Under
the line, each missed bug shows its commit and subject, and its test files, each with the same switch. A bug that a
switch makes missed shows the chip "Missed". A bug in the list stays in the list when you keep it with a switch, with
the chip "Kept now". After a new replay, the list shows only the bugs of the new replay. When no replay was run, the view shows "No replay yet" and the command `conveyor.sh tests reset replay`.

Each file has a switch with three parts: **Spine**, **Keep** and **Remove**. Without a plan file, a Spine candidate
starts on Spine, a Release-Tier file on Keep and a file that never failed on Remove. A file that another kept test
file loads cannot go to Remove: its **Remove** is not active, and the row names the kept files that load it. When you
move a file that loads it to Remove, its Remove becomes active again. Under the list, the plan's totals show the
Spine's files and run time, the files you keep and the files you remove, with their share of all the test files.

**Save plan** writes the plan file in main's checkout on the build machine. The build machine refuses a plan that
removes a file a kept test file loads, that removes a file the pack names in `test.cardSpine`, `test.spineHelpers`, `pipelineFiles` or
`test.control`, or that names a file twice. Only an admin can save the plan.

**Review and apply** shows what the apply does: the tag `archive/pre-test-reset` on main's head, then a new branch
`tests-reset` with the files to remove taken out and the Spine set. While the switches differ from the saved plan
file, **Review and apply** is not active and the view says "Save the plan first". The apply reads the plan file as it
is committed on main, so while the saved plan differs from the committed plan, **Review and apply** is not active and
the view says "Commit the plan file". After you commit it, open the view again to get a new report. A second press,
**Click again to make the branch**, starts `tests reset apply`. **Back** closes the review and does nothing. Only an admin can apply the plan. After the apply, the
view shows the chip "Branch made", the branch, the number of files removed and the command that lands the branch.
It also lists each line of the branch that still names a removed file, so that you can correct it on the branch. When
the build machine refuses the apply, the view shows the reason. For example, the apply needs a replay of past bugs
against this plan (`tests reset replay`) and refuses a plan that removes most of the test files. The apply also
refuses when the plan committed on main is not the plan that the review shows, for example after a commit that
changes or reverts the plan file. Then open the view again to get a new report.

When fewer than 3 whole-suite runs are on record, the view shows the reason, "Not enough runs on record to judge the
test files", and no tiles and no plan. Run the whole suite, or wait for the next release.

### Trim tests

The **Trim Tests** view of Tests finds the test cases that nobody needs, lets you review them, and makes cards that
remove them. Nothing changes in the project until such a card lands. Only an admin can press its buttons. Three steps
at the top show where you are: **1. Choose**, **2. Review** and **3. Trim**. Press a step to go back to it.

**1. Choose** picks the test files to look at. **Slow files** groups the files that took 60 seconds or more in their
last run. **By area** groups all the files, and **Files I choose** lists them one by one with a search box. The
groups are the project's areas. A project with no areas shows the folders of its test files. The slowest groups
are chosen first, up to 40 files. The line at the end shows how many files you chose, their time, and the number of
model calls. **Find unneeded tests** starts the scan. Without a Tests model, the button is off and the view says where
to set one.

The scan asks the Tests model about one file at a time, in a session that can only read. While it runs, the view shows
how many files it has read. **Stop** ends it, and the files that are done keep their result. A result stays valid until
its test file changes, so a second scan of the same files makes no call. When the scan cannot read a file, or the
model's answer does not fit the file, the file shows **Not read** with the reason and no verdict. Scan it again.

**2. Review** shows the files of your last scan. To see a file of an earlier scan again, choose it and scan again: it
makes no call if the file did not change. Each case has a reason in one line, its time when it is known, and what it protects. Each case has
one of three choices:

- **Keep**: the case protects something real, such as a secret, your files, money, an approval, or the way a card is
  built, reviewed, landed or pushed.
- **Direct check**: the case protects something real, but it runs steps it does not need. The card writes it again as
  a short check.
- **Remove**: another case makes the same check, or the case checks a wording or one more input of the same kind.

The scan never marks a case with a real risk as Remove, and it picks Keep when it is not sure. A file whose cases the Board cannot
list gets one choice for the complete file. You can change each choice, show one kind only, and search by test or
file. **Save for later** keeps your choices on the build machine. **Trim tests** makes the cards.

**3. Trim** shows the cards. One card holds the files of one area, three at most. Each card can only remove or rewrite
the cases on its list. In other files, it can only take out a line that holds a removed file or case alone. If it
changes more, Conveyor blocks the card. Its review checks the list, and checks that each risk you kept still has its case. **Before**
and **Now** compare the time of the files. A file counts with its new time after its card lands and the file runs
again. **Removed tests** lists the cases that landed cards removed, with the reason for each. **Put back** makes a card that
restores one case.

The same steps are in the shell commands `tests trim` ([Commands](commands.md)).

### Diff Scan

The Diff Scan panel, in the **Diff Scan** view of the Tests tab, shows the last diff scan of `release-prep` for each project that releases with
Conveyor ([Release](#release)). With **Show** at one project, it shows only that project, or says "<project> does not release with Conveyor." when that
project does not release. A row names the project, the tag and the commit of the scan, when `release-prep`
started and how many warnings the scan found. Under that, cards show the warnings in `items` of `release/run.json`
(at most 20). The record keeps any further warnings in `more`. Each card shows the kind, pattern, file and line,
and what the scan found. When a warning has a severity, the cards show it or a dash for one with none. When the project is on GitHub,
the file and line is a link to that line in the commit of the scan. When the scan found more warnings than the table lists, the last line says how many it does not list.
The **Diff Scan** page heading shows the total number of warnings for the projects shown.
If the project has a Card Spine, the Release Tier notice appears below the heading.
If no scan found a warning, the heading shows no number. Read each row to see if its scan ran.

When the scan found no warnings, the row says "no scan warnings". The row also says when no scan ran yet, when the
last run was a `release`, which runs no scan, when the last run is a `release-prep` that has not written its scan yet,
when the project has no release tag and when the scan failed, with the reason. The **Open the Diff Scan** link in the
Release panel's **Diff Scan Warnings** line opens this panel.

When the scan has a warning, the row says "These warnings do not stop a release. File a fix card for the real ones and
dismiss the false ones." Under that line, a legend explains each kind that the table holds: a **Trap** is a pattern
built into `commitaudit.py`, a **Pattern** is one of the patterns file, and a **Cascade** is a file whose review
findings came in a burst.

The tiles show the range of commits and the counts of active and dismissed warnings. **Active Warnings** shows
all kinds and keeps your search. Choose a kind or search
the warnings. **Reset** clears both filters. **Copy ref** copies the file path and line number when there is one.
**Select all visible** and the box above the warnings check all matches that can go in a card, across pages.
For a long list of dismissed warnings, click **Show 50 more** to see the next page.
**Invert** reverses those checks. With a row checked, a bar at the foot of the screen shows the project,
"N selected", **File a fix card** and **Clear**. Click **File a fix card**
twice: the first click asks "Click again to file 1 fix card", and the second sends `conveyor.sh release-scan file` with
the checked warnings ([Commands](commands.md)). It files one card for all of them, and the row says the card and
names each warning it left out because a card already holds it. When the new card is held, the row also shows why it
is held. **Clear** clears the checks. A
warning that a card holds, while that card has not ended, shows the chip "in card <card>" in place of its check box,
and it goes in no second card. A cascade warning has no line, so it has no check box.

When a warning is a false hit, click **Dismiss** in its row. A field opens in the
row: type why the warning is a false hit, on one line of at most 200 characters, and click **Dismiss** beside it. With
an empty field, nothing is sent. The Board sends `conveyor.sh release-scan dismiss` ([Commands](commands.md)), and the
row leaves the table at once. The next diff scan leaves the warning out while its line stays the same. A cascade
warning has no line, so it has no **Dismiss**. Under the table, **Dismissed Warnings** lists the dismissed warnings, each
with its reason and a **Keep** button. **Keep** sends `conveyor.sh release-scan keep`, and the warning goes back in the
table until the next refresh shows the updated record (when more than 20 active warnings remain, a kept warning past
the first 20 moves into `more` and counts under the last line instead of the table). When the build machine refuses a dismiss or a keep, the row goes back where it was and the button shows
**Try again** with the refusal reason beside it. A refused **File a fix card** restores your checked rows
and shows **Try again** with the reason. **Dismiss**, **Keep**, and **File a fix card** show inline progress
(`Dismissing` then `Dismissed`, `Keeping` then `Kept`, or `Filing` then `Filed`) and show the build machine's
result beside the button, or in a toast when the button is out of view. Each
sends the commit and the tag of the scan the page shows, so the build machine refuses it once a scan of another
commit or tag has run: reload and check the warning again. A dismiss of a warning that is already dismissed is refused too, so it never replaces the
reason given first. A dismiss or a keep also moves the warning in the last scan's record, so every tab shows it once
the Board refreshes. A page keeps showing its own dismiss or keep until a refresh shows it too, or shows a later dismiss
or keep from another tab; after that, the table
shows what `items` in the last scan's record holds, so a keep from another tab, or a new scan, shows on this page as well.

On a phone (700 px wide or less), each warning is a stacked row: the check box, the kind, the Id and the severity, then the file and
line, then what it found, then **Dismiss**. The Id is a chip that never breaks inside its word.

## Benchmarks tab

The Benchmarks tab shows the [SWE-bench Verified](benchmarks.md) runs of the project and their arms. A row of buttons
at its top opens its seven pages (the left and right arrow keys, Home and End also move between them): **Scoreboard**, **Versions & Drift**, **Compare**, **Live Run**, **Task**, **Task Map** and
**Plan a Run**. On the Control Tower page, the view ribbon under the destinations opens these pages, in
place of that row. The **This page answers** banner gives the question for each page. The verdict gives the
answer and the reason. On a phone, the four figures fill two rows and the task facts stack in one column. The tab reads the runs from the build machine when you open it, and again
when a run moves on. The Board keeps the runs that it read for some minutes: until a run moves on, a run is archived, restored or
deleted, or a button of the Board changes something, it shows them again at once. Only an admin can start, stop, check, archive or delete a run. The Board refuses these buttons to
a member. Each action button (**Archive**, **Restore**, **Delete**, **Start the run**, **Check the arms first**,
**Stop the run** and **Run this task again**) shows its progress, result and refusal at the button. A toast carries
the result when the button leaves the screen or the view changes. **Archive**, **Restore** and **Delete** send one
request and show an unnumbered ring until the run list confirms any run. If the request fails, each run shows its
state and retry sends only the failed runs.

The Board waits up to 60 seconds for the history or a run. If the read fails, the Board says why and keeps
the last figures it read. Select **Try again** to repeat the read. If Conveyor cannot read the control
record, you can still see past runs. The seat defaults and the weekly guard threshold are unavailable.
If the Board already read history while the record was unreadable, returning from another tab before the next
snapshot keeps that cached answer. Reload the page, or wait for a snapshot that changes the guard, run or runs key,
to check both guards again.

**Versions & Drift** loads the steps and commits automatically. It calls no model.
**Compare** asks for readings only for the flipped tasks it shows (up to 12). It calls the model once for each
of those tasks with no saved reading. If you swap the two sides, **Compare** reuses the saved readings.

Each page keeps its own answer from `bench swe diff` for each pair of results while the Board is open.
When you return to the page or the Board redraws it, the page uses that answer.
A new pair asks once more: a new version on **Versions & Drift**, or a changed picker on **Compare**. A pair also asks
once more when a later run adds a flipped task that its diff does not have, also after an ask that did not come. When a run is
deleted, from the Board or on the build machine, a page asks again only for the diffs of the results that the run took
away. The other diffs stay. A change to another project and back keeps the diffs of each project. A diff or a
reading that did not come is not asked for again by itself. Both pages show "Reading the diff…" while they wait
and give the reason if the diff fails. When the Board asks again, it keeps the steps, commits and readings
that still match the results. Only the empty cells show the wait or the failure.
If the diff lists no changed steps, **Versions & Drift** shows a dash.
If the diff has no reading for a task, **Compare** shows "not kept". **Compare** asks once more when you change a picker, and every page asks
again when the Board starts again.

The address keeps the page (`?view=`), the task that **Task** shows (`?task=`) and the two sides of **Compare**
(`?cmpa=` and `?cmpb=`). A reload, a link or **Back** opens them again. Each page, task or side that you open is a
new step for **Back**. On the Control Tower page, a return to Benchmarks from another destination also opens the
page that you left. When you pick another project, the address loses them. **Back** to the project before opens its
page, task and sides again. When the address names no page, the tab opens on **Live Run** while a run goes. When no run goes, it
opens on **Scoreboard**. On the Control Tower page, a link can also name the destination in the tab, for example
`?tab=benchmarks&view=compare`.

A difference between two arms is real only when it is larger than the noise. With n shared tasks, a difference under
about the square root of 2n tasks can come from chance (see [What the numbers mean](benchmarks.md#what-the-numbers-mean)).
The pages round the noise up to whole tasks, as `bench swe diff` does. With 50 tasks, the noise is 10 tasks. Each arm
has the same color on every page. With fewer than 3 shared tasks, the pages say that nothing can be told yet, and
show what the runs have. A figure that a result did not keep shows "not kept", never 0. For example, a result kept
before the harness report was kept has no hidden tests, lint or size. A cost that cannot be priced shows "not priced".
Where a page has no data at all, it shows its section with "not kept" in place of the figure, and says nothing more.
When **Versions & Drift**, **Compare**, **Live Run** or **Task** has nothing to show, its verdict says what is missing, never
"not kept". With no run at all, it says "No runs yet.". When each run is archived, it says "Every run is archived.".

**Scoreboard** reads the results of each arm from the runs that ended. The newest run of an arm sets its results key.
Each other run of the arm on that key adds the tasks that it has, so a short run after a long one keeps the other
tasks. The page judges the arms on the tasks that every arm graded (the shared tasks). **Compare**, **Task** and **Task
map** read the arms in the same way. An archived run is not in it.

- The verdict: the arm that resolves the most tasks, against Claude alone and against the next arm, judged against the
  noise. It also gives the cheapest arm for each resolved task, and how many fixes are clean. With one arm that has
  results, there is nothing to judge it against, and the verdict shows "not kept".
- **Plan next run** opens **Plan a Run**. The four figures show the best resolve rate, with the change from the version before; the Conveyor arm's cost for each
  resolved task; its median minutes for each task; and the tasks that no arm resolves.
- **Jump to**: a button for each section below. A click scrolls to that section. **Run History** also opens the run
  history. After the buttons, count tiles give the shared tasks and the arms.
- **Leaderboard**: the arms in tiers. An arm is in the same tier as the leader of its tier when the difference is
  under the noise. Each row shows the resolved tasks, the 95% range of the resolve rate, the clean fixes, the tasks
  where the patch broke other tests, how often the arm fired, the cost for each resolved task and the median minutes.
  "From tokens" marks the cost of an agent arm, an estimate from its tokens. Click an arm to compare it with Conveyor.
- **Value & Pareto frontier**: each arm's resolve rate, with its 95% range, against its cost for each task.
  A dashed line joins the arms that no other arm beats on both.
- **Hidden tests**: for each arm, a bar of its tasks by class: resolved, fixed but broke other tests, partial fix, no
  fix and no patch. Over the bar, count tiles give the resolved tasks in green and the tasks that broke tests in red.
  When the results keep no hidden tests, **Hidden tests** shows "not kept" in place of the red tile. A table gives the fail-to-pass tests that succeeded, the pass-to-pass tests that broke and the
  partial fixes.
- **Patch quality**: for the resolved tasks, the clean fixes, and the share of patches that are lint clean, at most
  twice the size of the reference fix, change a file that the reference fix does not change (strays), and prove the fix.
  Lint clean means no new pyflakes finding (ruff, rules F) in the Python files that the patch changes.
- **Lines of code**: the median code lines, test lines and files of the resolved patches, and their size against the
  reference fix.
- **Effort and steadiness**: the tokens for each fix, the sessions for each task, the review findings fixed and the fix
  rounds of a Conveyor arm, the tasks that reached the time limit, and the share of tasks run twice with the same
  result.
- **Where Conveyor loses tasks**: the first step where each task that the Conveyor arm did not resolve went wrong: the
  build, a review, a fix round, the test step, or a block. With no Conveyor arm in the runs, this box does not show.
- **What arms agree on**: the shared tasks by how many arms resolve them.
- **Next run to make**: the run that answers the biggest open question, with its cost and machine time ("not kept"
  where a result did not keep one), and each arm that did not always fire. When no arm has a result for the next tasks
  of the pinned order, **No result yet for any arm** gives them, for example "Tasks 51 to 100". **Plan this run** opens **Plan a Run** with that run set.
- **Run history**: folded at the foot of the page. Each run, newest first, with what ran, its tasks, its state, its
  start and its cost. A run that you stopped shows "stopped at" and the number of tasks it reached, for example
  "stopped at 31". An archived run shows "archived". Tick runs to **Archive**, **Restore** or **Delete** them. With
  fewer than 3 shared tasks, the page keeps the same folded run history. With fewer than 3 shared tasks, the note on
  the patches says, for example, "All five made a one-line change to the same code file" when every arm changed the
  same code files by the same line counts. The size is the sum over those files of each file's larger count, added
  or removed. When an arm keeps the harness report for only some of its tasks, the hidden-tests note names that arm
  apart and does not say that its report is removed. Each next run has a count tile for its tasks, a count tile for its arms (or **Arms** "Conveyor only"), then
  **Cost** and **Machine time**, or **Cost and machine time** "not kept" when a result did not keep them.

**Versions & Drift** compares the versions of the Conveyor arm in the order of their releases. A version named by a commit
comes after the releases. Each version reads its runs as **Scoreboard** reads an arm. The verdict judges the newest
version against the version before it, on the tasks that both versions ran. With fewer than 3 such tasks, no change
is past the noise, so the verdict says "inside the noise" and the table says "noise". With no such task, both say
"not kept". The verdict starts with "No regression." unless the newest version resolves fewer tasks by at least the
noise: then it gives the two counts and no such word. A chart shows the resolve rate of each
version with its 95% band, and a dashed line for Claude alone. A table gives each version's tasks and resolved count,
and its change from the version before on the tasks that both ran: better, worse, or noise. **Changed steps** shows,
for each version after the first, the steps whose engine files changed since the version before, whether a task
flipped or not. It shows a dash when no step changed, or when the page has not read them. The **Drift watch** compares the project's own cards before and after the last engine change
(see [Drift watch](benchmarks.md#drift-watch)). Each figure shows **Moved, better** or **Moved, worse** when the two
means are more than two standard errors apart, and **In its usual range** when they are not. It shows "not kept" when
a group has no spread for the figure, or fewer than 5 cards. The verdict's row **On the belt** shows each figure that
moved past its usual range: its label over the newer mean against the older mean, and a chip with what it did, green
when better and red when worse. The line after it adds that the other figures stayed in it only when every figure is judged. When none moved, or the drift watch has not run, the line says "not kept". **Tasks that flipped** lists each task that one of the two newest versions resolved and
the other did not, with the first step where the two runs went apart. The page sends `bench swe diff` for
each version and the version before it, the newest first and one at a time: then each task shows the engine commits that
changed that step. `bench swe diff` reads the kept result of a task. A run with `--again` shows its own result, from another try, even when the outcome is the same. A task
where the result shown is that run's own, or where the two outcomes differ, shows "not kept" in place of its commits, also when no commit changed that step. With one version only, the page says
that no version can be compared yet. With none, the verdict says "No version has a result yet." when at least one
unarchived run exists, "Every run is archived." when every run is archived, or "No runs yet." when there are no runs.

On **Compare**, pick **Arm A** and **Arm B**. You can also pick an older version of any Conveyor arm of the study.
The four counts and the five pairs of bars use the tasks that both arms graded. The
verdict says which one is better, when the difference is past the noise, and else how many tasks would show the
difference. When that is more than the tasks of the set, it gives the size of the set as the number and says that the
set has fewer, so treat the two as equal. A gap of 0 tasks is that case. With fewer than two arms that have results, the verdict says
"Fewer than two arms or versions have results to compare." when at least one unarchived run exists, "Every run is
archived." when every run is archived, or "No runs yet." when there are no runs. While the page has not read the two sides, it says "not kept". With one shared task, which both resolved, the verdict says so; for any other result on fewer than 3 shared tasks it says "not kept". Four boxes put each task in one place: both resolve, only the first, only the second, or neither. They add
up to the shared tasks. **The flipped tasks** lists the tasks that only one resolved, with the first step where the two
runs went apart. The list shows at most 12 tasks. **Why, in short** has the model's reading of each task shown, from
`bench swe diff`, which the page asks for by itself. The page marks it as the model's reading, not a fact. When
`bench swe diff` read another result of a task than the one shown (the result shown is a run with `--again`'s own),
or gave no reading, the task shows "not kept" in place of the reading. Click a flipped task to open it on **Task**.
**Cost and time** shows the cost, the cost for each resolved task, the machine time, the tokens and the sessions of the
two side by side. With fewer than 3 shared tasks it shows only the tokens, the minutes and the sessions.

**Live Run** shows the run that goes now. The verdict says whether the run is on time and on budget against its
estimate, with the tasks done, the time left at this pace, the cost so far and the usage guard: the share of the week
that the guard has left, and the share that the rest of the run needs at the pace of its tasks so far. Both are "not
kept" for a run from before the engine kept them. When the cost so far is "partial", the verdict does not say whether
the run is on budget: it says that the run spent at least that cost, and the cost spent so far says "partial" in
place of its share of the estimate. A result that the run
reuses takes no time and costs nothing: the time left and the estimate count only the tasks that the run runs. A run
with `--again` reuses no result, so they count each of its tasks. Four figures give the same: the task runs done, the
time left at this pace, the cost spent so far, and **Not run**, the number of task runs that did not run. When there are
some, **Not run** has a chip for each cause and "tried again next run". **Score so far** gives each arm's resolved count and rate on the tasks
that every arm graded. The dot marks the rate and the band shows its 95% range. A task that an arm did not run is
left out for every arm. With no shared task, the range has no point. **In flight** counts the tasks that each arm
is working on now.
**Tasks by arm** has one square for each task and arm. Point at it for the task, arm and state. Open **Task and arm names**
for a row per task and a column per arm. Each cell shows resolved, unresolved, not run, waiting, or the step and
minutes of the work now. The task ID stays in place when you scroll sideways. **Events tail**, under the two boxes, is a terminal box with the last events of the run, newest first: a line for each event, with its time, arm, task and result. When a new event comes, the box stays where you scrolled it. **Stop the run** stops the
whole run: the work in progress and the tasks that it did not reach yet. Finished results stay. After you click it,
the button stays off until the build machine has ended the run and its containers. The page shows no answer to it, only a refusal. A
Stop names its run, so a late Stop never stops a newer run.
**Live Run** in the page row shows the run that goes, or else the last run. When no run
goes, the page shows the last run: how it ended, and each arm's result, sessions, tokens, minutes and cost. When the
run had more than 1 task, the verdict gives each arm's resolved tasks as a measure with a bar, for example "3 of 5". A task
that has no grade shows "not kept", never unresolved. When the run did not start, or its process ended with no end
recorded, the verdict shows "not kept" for the end, and the run history shows its state ("did not start" or
"interrupted"). A run with no estimate to judge it by, or a figure that is not known, shows "not kept" in that place.

**Task** shows one task across every arm. Open it from **Compare**, **Versions & Drift**, **Task Map** or **Live Run**. The
verdict gives how many arms resolve the task, and what that says: no arm resolves it (look at the task first), every
arm does (it tells the arms apart only on cost and time), or some do. A table gives each arm's result, minutes, hidden
tests (for example "2 of 2 fail-to-pass · 41 of 41 pass-to-pass") and a note: the step where a Conveyor arm went wrong, or "did not fire" for another arm that did not fire.
**Conveyor's card, step by step** shows the card's steps as a bar: the width of each step is its time ("Width is time:
not kept" when the steps keep no time). Each part of the bar shows the step's name. Under the bar, each step shows its
name, the result of a review or a test as a chip, and **Time**, **Model** and **Tokens**, for example "300k tok", when they are
kept. **The review, in full** is folded. **This task over time** has a dot for each
of the newest runs of the Conveyor arm that graded the task, by version, and a dot for the newest run of each older version. The facts give the repository, the difficulty, the size of the
reference fix and the task image, for example "4.1 GB, kept", or "not kept" for a result from before the engine kept
the size. Above the verdict, **Back to** opens the page that you opened the task from, or **Scoreboard** when you open
the task from a link. After the browser's Back or Forward, it names the page of the task shown. **Switch task** opens another shared task. Three more buttons follow:

- **Open the patch** shows the files of one patch, each file as code with the lines it adds and removes: the Conveyor arm's, or
  the first arm's that kept one. Click it again to close it.
- **Open the logs** shows the end of the log that each arm kept for the task: the output of its run on the task, in
  a terminal box with numbered lines, **Copy** and **Wrap**, and its failure lines on top. An arm that kept no log is
  left out. Click it again to close it.
- **Run this task again** queues a run of this one task on the arms that ran it, on the engine that they ran and with
  the task set and limits of their run, as **Start the run** does, and shows no line when it starts. The run keeps its results apart from the saved
  ones, and does not replace them. When it ends, the Board reads its result of the task as the newest of each arm, so
  the pages and the Scoreboard show it. It stays off in these cases:
  - A run goes.
  - The task is not in the pinned order of the default task set, and the run takes that set.
  - No arm reached the task.
  - The Conveyor arms ran the task on two engines, or on one that is not known: a run takes one engine.
  - The arms ran the task with different task sets or limits: a run takes one of each.
  - The Board waits for the answer to an action that you sent.

  When it is off, a line under the buttons says why. When the build machine refuses the run, a line under the buttons
  gives the refusal.

  Only an admin can use it.

**Task Map** shows all the tasks of SWE-bench Verified, grouped by repository, a square for each task. Each repository's name has count tiles for its tasks and for the tasks that ran. A square is
green when every arm that graded the task resolved it, blue when some did and red when none did.
Pick one arm in **Color by** to see its results in green and red. A gray square
has not run yet. Point at a square to see the task. Click a square to open the task on **Task**. On a phone or touch screen, the task squares are larger. When the build
machine has no task list for the default task set, the map shows only the tasks of the runs, and its heading says so.

**Plan a Run** starts with three questions. **Does it work at all?** (5 tasks, the Conveyor arm), **Is one better than
another?** (50 tasks, Conveyor and Claude alone) or **Which arm gives the most per dollar?** (30 tasks, up to 6 ready
arms). Pick a question to set the tasks and the arms. The plan shows the two counts and the smallest
difference that the tasks can show. You can change both counts after that. **Arms** gives each arm's state
(**ready**, **changed**, **expired**, **checking** or **unchecked**), its
cost and minutes for each task, and the results kept for it, which the run reuses at no cost. Every arm has a row.
An arm that the project does not offer shows "not kept" and has its box off. In **Tasks**, click 5, 30, 50, 100, 250
or 500 (each count that the set has), or drag the slider, to set the number of tasks. It shows the smallest difference
that this number can show. **Before you start** gives the usage guard beside its title, a
verdict on the size for your question, and four tiles: the cost at list prices, the machine time, the usual and worst-case sessions, and
the kept results reused. The usage guard is "fits in the week left" or "would reach the guard; the run stops there", from
the share of the week left, the share at which the guard stops and the share that earlier runs used for each task: the
plan fits when it leaves more than the stop, and it fits whatever it uses when the guard is off; "not kept" when the share left is not kept,
or the arms have no guard, or, with the guard on, when no earlier run kept the share a task used. Beside the buttons are the container limits of the belt ("not kept" when they are not kept).
Under them is the command that the run sends, with **Copy command** (off with no arm picked). **Start the run** asks for a
second click that names the cost ("not priced" when no session can be priced), then sends that command,
with the engine's default settings, and opens **Live Run** when the build machine accepts the run. It stays off while a run goes, with no arm picked, while an arm that you picked is
not ready, while the usage guard holds an arm that you picked, and while an action that you sent has no answer yet.
**Check the arms first** runs the preflight of each arm that you picked and that is not ready. An arm that is being
checked gets no new preflight. When all the other arms that you picked are ready, it runs the preflight of each of them
again. It stays off with no arm picked, while all the arms that you picked are being checked, and
while an action that you sent has no answer yet. After a check, the Board reads the arms again, so the arms show their
new state, until a read answers and no arm is being checked. The **Arm check** report names the arms
while they are being checked, then says that they are ready. Else it shows **Ready**, the arms that are ready (no
**Ready** when no arm is ready), and **Not ready**, each arm that is not ready with its state as a chip. A failed check says why it failed. A
refused check shows no report, and the report goes when you change the question or an arm. When a button is off, one line
under the buttons says why. The cost is an estimate: each session costs the mean of
this project's own priced card sessions, or of those on the arm's model when the arm has a model. When no session of
the project ran on the arm's model, the tokens of those sessions are priced at the model's list price, with your
own prices first, and the cost of the arm shows "estimate, list rate" under it. With no price for the
model, it shows "not priced".

**Archive**, **Restore** and **Delete** are in the run history of **Scoreboard**.
An archived run keeps its records, and it is in no figure, **Compare** or plan. **Delete** asks for a second click,
which names the runs and says how many results stay because a run that you do not delete shows them. A run that has
not ended cannot be archived or deleted: stop it first.

The cost of a run, an arm or a task is its [cost at list prices](benchmarks.md#results), as the build machine
recorded it. A cost marked "estimate" is an agent arm's tokens, priced as input tokens at its model's list price, as
the agent reports no split by kind. A cost marked "partial" is a subtotal: only some of the work could be priced, so
the figure is not the whole cost of the run. The run history and the table of a finished run show both marks. "Not
priced" means that a session has no usage that can be priced. Runs from before costs were recorded are not priced,
never $0.

## Self-heals tab

The Self-heals tab shows the Self-heals list ([Harm or self-heals](cards.md#harm-or-self-heals)): real findings
whose failure heals by itself. A card waits longer, a step runs again, or text is wrong until the next check. Conveyor
does not build them one by one. Batch cards fix the entries of an area, at most `rules.batchsize` (10 at first) entries in each card. The list also keeps real bugs
that wait for you, with the kind harm: for example, a review finding that names one of the pack's `pipelineFiles`
comes here and gets no follow-up card, except for a finding of a release fix card ([Declined findings and follow-ups](cards.md#declined-findings-and-follow-ups)).
With no active entry, **Overview & Areas** and **Entries** explain what the list is for, while **Docs**, **Code Audits**, **Checks & Auto-Fix**, and **Dropped & Harm** stay usable.

- Each view starts with its name, the project and the active count. The line below gives the expiry
  and when the Board read the list. Real bugs never expire. **What is a self-heal?** opens the guide.
  **Rules › Self-heals** opens **Automation & Foreman** for the project in **Show**. Set **Self-heals expiry** there.
  When the list is from an older revision, the tab shows "Data from <time>. The Board reads the new data now." at the top and asks again every 5 seconds while the build runs. The line goes away when the new data comes.
  When a read fails, the tab keeps the last list and its read time.
- **Checks & Auto-Fix** actions (`view=tools`): holds **Audit patterns**, **Run check now**, **Run comment fix with <fixer>**, their run boxes, and the **Queued follow-up sort log** outside the title line.
  With several projects in **Show**, the two tools list the last run and cost for each project. Choose one project to start a run.
  A dash means the run has no result for that count. A stopped check has no results. A stopped fix shows what landed before it stopped.
  **Check Which Are Fixed** shows how many entries the check dropped, how many are still open and how many it marked fixed with no file change.
  **Fix Comments & Docs Pass** counts fixes that landed from either model. **Escalated larger** counts entries sent to the second model.
  **Judge rejected** counts entries the judge graded other than correct. The second model can fix an entry the judge rejected.
  **Open results** takes you to **Self-heals** › **Code Audits** › **Commit Patterns** without starting a scan.
  **Audit patterns** starts a pattern scan of the Self-heals list alone, for the project that the tab shows:
  click it, then click it again. **Self-heals** › **Code Audits** › **Commit Patterns** then opens for that project, and its Commit patterns box shows the scan
  ([Tests page](#tests-page)). When the tab shows more than one project, the button is off: pick one project in
  **Show**. When the build machine refuses the scan, the reason shows beside **Audit patterns**.
  **Run check now** checks each open entry of the Self-heals list and of the Docs list against main as it is
  now, and drops the fixed entries whose file main changed (`conveyor.sh heals check`,
  [Harm or self-heals](cards.md#harm-or-self-heals)). A fixed entry whose file did not change stays on its list,
  marked for you to read. N in the ask, and the step cards, count the entries of the two lists. Click it, and it says "Click again
  to check N entries (about $X)". The cost is that of the last check for each entry it read, when that check ran on
  the models, at the efforts, that a check uses now. Otherwise, with both readers at the default, it is an estimate for the default
  models. When a reader is set to another model on the Rules tab (**Self-heals**, under **Models & AI**), the ask says
  "no estimate for this model" until a check on that model is done. A reader set to its default model, at no effort
  or at medium, counts as the default. Click
  again to start the check. While a check runs, the button is **Stop check**: click it,
  then click it again. It stops only the check that the tab shows: when another check started since, it stops nothing
  and the reason shows beside **Stop check**. A stopped check drops nothing and marks nothing. A model call of the check that fails is
  tried one more time, 20 seconds later, while the other calls go on. A call on Claude is not tried again when its
  output says a usage limit or a refused login. When a call fails for good, the check is **Failed**, and its reason gives the call's
  own words, with what looks like a credential left out. That call's prompt, output and error output are kept, readable
  by the build machine's user alone, in `healscheck-failed/` (`ask`, `out` and `err`) beside `healscheck.json` in the
  state folder, until a later check fails. When they cannot be kept, the reason says so. When the tab shows more than one project, the
  button is off, as **Audit patterns** is. When the build machine refuses, the reason shows beside the button.
  After a check, the line "last check <date> <time>, N fixed of M, K of them docs" shows under the button. N and M
  count the two lists, and K is the part of N from the Docs list. A check that did not read the Docs list shows no
  "of them docs".
  **Run comment fix with <fixer>** fixes the open `cleanup` entries about a comment, a file header or doc text, with no
  card (`conveyor.sh heals fix`, [Commands](commands.md)). The button names the fixer's model, such as **Run comment fix
  with Haiku**. Click it, and it says "Click again to fix N comment entries
  (about $X)". N counts the entries that a run takes now: the entries of kind cleanup that name a file on main and
  have one of the words "comment", "header says", "doc says", "docs say" or "describes". The cost is N times the
  pack's `heals.fix.estimate`. When a step of the run is set to another model on the Rules tab, the cost is that of
  the last done run for each entry when that run used the same three models at the same efforts, and before such a
  run the ask says "no estimate for this model". When the Board cannot read the files on main, the button is off. Click again to start
  the run. While a run is on, the button is **Stop the fix
  run**: click it, then click it again. It stops only the run that the tab shows, and it lands what passed so far.
  When a run has a saved branch, click **Land the saved work**. The button shows how many entries can land.
  Click again to start, or run `conveyor.sh heals fix land <run id>`. Conveyor keeps failed branches for up to
  three runs. The same dollar limit, models and judge apply.
  When no entry is open for it, the button is off and says "No comment or doc entry is open". When the tab shows more
  than one project, the button is off. Under it, the line "N open comment and doc entries" shows before a run, and
  "last fix run <date> <time>: N landed of M" after one. Under the run boxes, **Queued follow-up sort log** shows, for
  each project, when the sort of the queued follow-ups last ran and how many findings it moved to the lists, or that it
  has not run yet. The three tools sit side by side in a wide window. Search the log by project or message.
  **Harm**, **Self-heals** and **Docs** show projects with entries of that kind now. **All** shows every project.
  The figures cover the whole sort. They do not give a count for each kind.
- **What is a self-heal?**: under the title, closed until you click it. It says what a self-heal is, which kinds go
  to a follow-up card and which come to this list, why an entry gets no fix round, when an entry leaves the list, and
  why a finding seen in real logs is harm. Beside the guide, **Harm or self-heals** opens a help dialog with these
  rules and a link to [Harm or self-heals](cards.md#harm-or-self-heals). On the other Board, it is that link.
- **Sub-views**: the view ribbon splits **Self-heals** into six views with live counts: **Overview &
  Areas** (`view=areas`), **Entries** (`view=entries`), **Docs** (`view=docs`), **Code Audits** (`view=audits`), **Checks &
  Auto-Fix** (`view=tools`), and **Dropped & Harm** (`view=dropped`). A legacy address with `list=docs` maps to
  `view=docs`. A legacy address with `view=ssot`, `view=fallbacks`, `view=guards`, `view=deadcode`, `view=contracts`, `view=security`, `view=leaks`, `view=concurrency` or `view=perf` maps to `view=audits` with
  `audit=<scanner>`. When the active Self-heals list is empty, only **Overview & Areas** and **Entries** show the empty-list
  message; **Docs**, **Code Audits**, **Checks & Auto-Fix**, and **Dropped & Harm** stay usable.
- **Overview & Areas** has six tiles. **Active** opens all entries. **Ready to batch** counts areas
  with at least 10 entries and shows the total entries in those areas.
  **Seen Again** counts entries seen again in the last 7 days. **Leave in 7d** counts those with 7 days or less
  left. **Unchanged** counts entries marked fixed whose file has not changed. Click one of these three tiles to
  open **Entries** with that filter. **× clear** removes it.
  **To Harm (30d)** opens **Dropped & Harm**. It counts findings moved up in the last 30 days whose card has
  not landed or closed, including findings a review found again. The chip counts stuck cards.
  In **Dropped & Harm**, **Moved up to harm (30d)** lists blocked cards and cards with no record first.
  After the card id, a badge shows the card's state: **in flight** or **queued** (gray), or **blocked** or **no
  record** (red). A blocked card or one with no record gets **Queue again**: click it, then click it again. It runs
  `conveyor.sh heals harm --again <id>`, which puts a blocked card back in the queue or files a new card, and the
  note line under the header shows the answer. A snapshot of an older engine has no state: the row shows no badge and no button.
  A move that a later review listed again keeps its badge but has no **Queue again**: that review took its finding out
  of the dropped record, so `heals harm --again` has nothing to queue.
- **Checks & Auto-Fix** (`view=tools`): **Run check now**, **Stop check**, **Run comment fix with <fixer>**,
  **Stop the fix run**, **Land the saved work**, and **Audit patterns** show their running state on the button and
  any refusal beside it. A successful **Audit patterns** start opens **Commit Patterns** in **Self-heals** › **Code Audits** and
  shows the host answer in a toast.
- **Check which are fixed** box: on **Checks & Auto-Fix**, after a check started. It shows the state (**Running** and its
  minutes, **Done** with its date, time and duration, **Stopped** or **Failed**), main's commit and the cost (so far,
  while it runs). Until the check is done, three step cards show how far each step is, with "done / of" and a bar:
  **1. Haiku reads each entry**, **2. Sonnet reads again** (each entry that Haiku did not call open) and **3. Did the
  file change?** (for each fixed entry). When it is done, four tiles give the result: **Fixed on main, dropped**,
  **Fixed, file unchanged**, **Still open** (how many Haiku and how many Sonnet called open, also the entries that
  left the list since or went to a batch card) and **Unsure**. Under
  them, the entries that the first and second readers read with their cost, and the cost for each entry. The engine's
  default readers are set in `control-defaults.json`. The Board names the models the check used, even if you
  changed the settings later. A check
  that does not record its models names them "the first reader" and "the second reader".
- **Fix comments with <fixer>** box: under the check's box, after a run started. It shows the state, main's commit
  ("main" and the commit) and the cost (so far, while it runs). While the run is on, or when it failed, four step
  cards show "done / of" and a bar: **1. Haiku fixes** (a session for each file), **2. No code changed?** (the files
  that the proof and size checks read), **3. Haiku judges** (each fixed entry) and **4. Opus takes the rest** (each
  entry that did not pass). The step names give the models that the run uses. Step 2 rejects a change to another
  file, to code or to a tool instruction in a comment. It checks the file size. Step 4 can start on one file
  while the fixer or judge works on another.
  Before each landing, Conveyor runs the project checks once on the changes together on current main. If they
  fail, Conveyor checks main alone. If main passes, Conveyor checks smaller groups to find the files that fail.
  Their entries stay open with the reason. If main fails or all files fail, Conveyor keeps the branch.
  The other files land if they pass together. The models, prompts, judge rules, size limits and card checks
  stay the same.
  When the run ends, each step that ran shows its start and end times and how long its sessions and checks took.
  When the run is done or stopped, four tiles
  give the result: **Landed after the Haiku judge**, **Landed, fixed by Opus**, **Already fixed, dropped** and **Still
  open**. **Still open** counts each reason. **Not landed** names the files that changed on main.
  Each step lands the files that fit. Conveyor checks merged text against main and never chooses a side in a
  conflict. The second model takes the files that did not fit once more on the current text. Only comment and doc
  changes that pass the checks land in the last commit. A failed commit leaves the other results alone.
  Under the tiles come the cost
  lines: the entries that each model fixed, judged or took with its cost, the cost for each entry, and the commits
  that landed. A landing that failed shows its reason. Under them, the entries that the run took off the list, each
  as the dropped entries show it, with its chips and the comment before and after.
- **Overview & Areas** (`view=areas`) groups areas under **Ready to Batch** (10 entries or more) and
  **Below Threshold**. Each card gives the group, area, entry count and how many more entries would reach 10.
  The age bar splits the expiry period into thirds. For 30 days, the groups start at 0, 10 and 20 days.
  Click **Review batch** to open the batch sheet. **Entries →** shows all kinds of entries
  for that project and area. An entry has the area of the file that its finding names
  ([Harm or self-heals](cards.md#harm-or-self-heals)). The **No area** card shows only when an entry has no area.
  Search by area name or group. Sort each group by **Most entries**, **Most real bugs** or **Area name**.
  The bar above the kind buttons shows the share of each kind. Click the **Ready to batch** tile to clear the
  search and go to the first area ready for a batch.
  Click a kind pill on an area card to jump to **Entries** filtered to that area and kind. The line above the rows names
  the area and the kind, and the toolbar's area menu and kind chip match them. A pill and a tile do not filter together:
  a click on one ends the other. Click **× clear** on that line to show all entries. The filter works with the search
  and the sort. When **Show** picks another project, the filter ends.
- **Entries** (`view=entries`): a search (finding, file or card), **Area** filter, **Sort** (**Leaves soonest**, **Newest**, **Seen most**, **Area**)
  and a filter chip for each kind with its count: **Waits longer**, **Runs again**, **Text fixes itself**, **Extra
  work only**, **Docs or comment**, **Cleanup** and **Already guarded**. **All kinds** shows the entries of every kind, in the tile filter when a tile is pressed. Right after **All kinds**, a chip with a red dot, **Real bugs N**, shows only the entries of kind harm: those the judge marked as harm, and the findings parked at the follow-up depth cap or as a follow-up's P2 or P3. The kind pill of each one reads **Real bug**. Each list row shows the
  finding's level, kind and area above its title, then its file and line, the issue it was found on (the card, for a card
  with no GitHub issue) and, when it was seen again, a green count tile such as **2×** seen.
  A ring shows the days left. It turns amber at 7 days. A **Real bug** shows **∞** because it never expires.
  It stays out of **Leave in 7d** and comes last in **Leaves soonest**. When more
  than 50 rows match (the search, the area menu, the chips, the tiles and the sort use all the entries), a line above the first row
  shows "Showing N of M" (the N rows on the page, of the M rows that match), **Show 50 more** and **Show all (M)**.
  **Show 50 more** adds the rows under the last row and the page does not scroll. When all rows show, the line reads
  "Showing all M".
- **Dropped & Harm** (`view=dropped`): promotes **Moved up to harm (30d)** with blocked and no-record harm cards
  (**Queue again**) first, above a searchable **Dropped History** table with reason filters (**All**, **Moved up to harm**,
  **Fixed on main**, **Expired**, **Dropped by you**), newest first.
  The stripe on each harm card shows its level. **Stuck only** hides cards that need no action.
  In **Dropped History**, **Reset filters** clears the search and reason. **Copy** copies the file, line and title.
  Expand a finding to read its notes and proof when available.
  When there are more than 50 matching dropped entries, it shows the newest 50 rows first. A line at the bottom shows
  "Showing N of M" and **Show 50 more** (or the remaining count) to load the next page. Live refreshes keep your open
  rows and page size. When you change the filter or pick another project in **Show**, the list returns to the first 50
  rows. The live snapshot keeps all 30-day **Moved up to harm** entries, every row from the latest fix run, and the
  newest 200 remaining dropped entries. The badge, header and reason filters count all entries. Search covers only
  the loaded rows. When entries are left out, the header shows how many are loaded and the footer shows how many
  are not loaded. The **To Harm (30d)**
  tile and section read all 30-day harm entries (from both dropped and re-listed expired marks). In Dropped History,
  **Reason** shows a chip (expired, dropped by you, moved up to harm in red, or fixed on main in green) and
  **Issue / Card** shows the issue link, such as #77, or a card ID with no link. The card is the one filed for
  the entry or the one that fixed it. When neither is set (such as an expired entry with no filed or fixing card),
  it shows `from` and the issue or card where the entry was found. Each row shows the file and line. Expand the finding to read the judge's reason
  and the proof. An entry that a check dropped shows "Fixed on main · check of <date>" and the second reader's reason,
  such as Sonnet's.
  An entry that a landed card fixed does not, also when a check marked it before.
  After the kind and area of a checked entry, a chip gives the check's mark: "Check: fixed, file unchanged", or "Check: open"
  or "Check: unsure" with the date of the check.
  An entry that a fix run left open has the chip **Still open**, with "not a comment job" when its fix needs a code
  change. An entry that a fix run fixed shows in the dropped entries with **Landed · Haiku, judged** or **Landed ·
  fixed by Opus**. An entry whose change main held already (the run landed no commit for it) shows **Already on
  main**, and an entry already fixed shows **Already fixed · dropped** and **Opus agreed**. After a later run replaces
  the run's result lines, a landed entry shows only **Landed**, an **Already on main** entry keeps **Already on main**,
  and a stale entry keeps **Already fixed · dropped** without the second model's chip. When the judge
  gave a grade other than correct, a chip gives it, such as **Judge: not true**. Under a landed entry, **Was** gives
  the comment lines before the change, struck through, and **Now** gives them after it.
- **Detail panel**: **Entries** opens the first matching row beside the list. Click another row to read it. Rows in **Dropped & Harm** do not open the detail panel: they show their reason and proof in the row. In a wide window, it stays in view while you scroll the
  list, and a panel taller than the window scrolls in itself. In a narrow window or column, clicking a row opens the
  detail in a drawer over the list. **Back to list** or **Esc** closes it and returns focus to that row without moving
  your place in the list. It shows the
  level, the kind, the days left, the area, the review that found it, the file (a link to the line), how often it
  was seen again, **The judge's reason**, the guard for an Already guarded entry (**Guarded by**),
  the **Proof**, the **Suggested Fix** if the review gives one, and the entry's history.
  In the entry detail panel, **Copy** copies `file:line — title`. **Reset filters** clears the search and all entry filters. For a checked entry, **Last check** gives the verdict, who read it ("Haiku,
  then Sonnet" or "Haiku" with the default readers; "the first reader" and "the second reader" when no model of
  that check is on record; the date and main's commit), why, and for a fixed entry its file with "no change since the
  entry". For an entry that a fix run left open, **Last fix run** gives its chips, the reason and, when there is one,
  the comment before and after. A **Fixed, file unchanged** entry has two buttons. **Drop as fixed** (click it, then click it again) moves
  it to the dropped entries as fixed (`conveyor.sh heals fixed`). **Keep (clear the mark)** keeps it on the list and
  clears the mark (`conveyor.sh heals check keep`). Both buttons show their running state, result or refusal beside
  the button, and a toast shows the result when the row leaves the list.
- **Move up to harm**: use it when the finding shows up in real logs or records. Click it, then click it again. The
  entry gets its own follow-up card at once and leaves the list. A card whose finding names a pipeline file is held
  for your yes, as a review follow-up is. A Real bug entry is already a harm finding, so on its row and in its
  detail panel the button reads **Queue harm card**: click it, then click it again, and it runs `conveyor.sh heals
  harm <id>` as **Move up to harm** does. **Drop entry** takes the entry off the list now, and it
  stays in the dropped entries. Click it, then click it again. Check rows to act on many: the bar "N selected" has
  **Batch fix**, **Move up to harm**, **Drop selected** and **Clear**. With only Real bug rows checked,
  **Move up to harm** reads **Queue N harm cards**. The second click confirms the full count. The Board sends up
  to 10 entries per wave and waits for each reply. If a wave fails, the Board shows how many entries it moved and
  why it stopped. The remaining entries stay selected. **Drop selected** asks
  for a second click and drops checked entries in waves of up to 400. Above the rows, **Select all visible (N)**
  checks or unchecks the rows drawn on the current page while keeping off-page checks. Beside it, **First 400
  (1 wave)** picks the first 400 matching entries, **All matching (M)** picks every matching entry across pages, and
  **Clear (M)** unchecks all rows. **Invert** switches each visible check box and leaves other pages alone.
  The actions for checked rows stay at the foot of the window in **Entries** and **Docs**.
- **Docs** lists entries by area. Search by finding, file or card. Pick **Fixed-unchanged** to see only entries
  marked fixed whose file did not change. **All docs** keeps your search. **Reset filters** clears both filters. Its entries do not expire, so they have no ring. Each row shows the finding's
  level, its title, its file and line, the issue it was found on, the judge's reason and the proof. A checked row has
  the same check chip as a Self-heals row. A **Fixed, file unchanged** row also shows **Last check** and its two
  buttons, **Drop as fixed** and **Keep (clear the mark)**, as the detail panel does. **Review batch** on an
  area opens the batch sheet for a docs sweep card of its entries. Each row has a check box, and each area's head has
  one that checks or clears all matching rows of that area. Above the areas, **Select all visible (N)**, **First 400
  (1 wave)**, **All matching (M)**, **Invert** and **Clear (M)** pick rows across areas in the same way as on **Entries**. When an area has more than 50 rows, a line above its rows shows
  "Showing N of M", **Show 50 more** and **Show all (M)**; the area's check box and **Review batch (M)** still act
  on all M matching entries of that area. With one row or more checked, a bar shows "N selected", **File docs
  sweep card** and **Clear**. Its **File docs sweep card** opens the batch sheet with the checked entries only, named
  after the area with the most of them; the checked entries of other areas go in too. Rows checked in two projects
  turn the button off, as a docs sweep card is for one project. **Clear** unchecks every row. On a phone the bar wraps, and each check box and button is 44 px high or more. The Rules setting **Auto-file docs sweeps**, in
  the group Automation & Foreman, is Off by default. When it is On, the loop also files docs sweep cards of at most `rules.batchsize` entries each for each area of the
  Docs list with an open entry, at most one sweep in a day for each area. While any docs sweep card of an area is still
  open, the loop files no other docs sweep for that area. Off, the loop files none.
- **Code Audits** (`view=audits`) opens **Security** unless the link names an audit.
  Above the buttons, the Board says “Recommended order, first to last. Land the fixes from one audit before you start the next.”
  On narrow screens, the audit buttons stay in one horizontally scrollable row with faded edges where more choices sit off screen, and the active audit scrolls into view when you open it or resize the window.
  The ribbon badge shows **LIVE** while any scanner runs or waits in
  the queue, or the sum of open findings and open Commit Patterns proposals across all scanners. Switch scanners with the pills (`audit=<key>`).
  Each scanner keeps its own unsaved form choices, card edits, filters, expanded cards and selections when you switch pills.
  Each scanner keeps the scan bar, count tiles and tabs even with no findings. Use the tiles or tabs to see open,
  filed or dismissed findings. **Open** lists findings by highest priority first across all pages using each audit's
  priority rules, including **Measured hot** while a performance profile is current. Newer findings and then pair IDs
  break ties. If a saved snapshot lacks priority rules, the Board notes it and orders open findings by recency.
  **Filed & Landed** and **Dismissed** keep their existing order: store order when unpaged within the snapshot limit,
  or newest first when paged or over that limit. If results change between pages (for example, a performance profile
  expires), reload page 1 before moving further. Filter open findings by condition or search their text.
  Each page shows up to 50 findings. **Previous** and **Next** replace the visible page (the bar also shows the range, such as `1–50 of 51`).
  If a page fails to load because of a temporary error, select **Retry** to load that same page again without returning to page 1.
  With all projects in **Show**, you can read findings across projects. Pick one project to run an audit or change a finding.
- **Security** (`audit=security`, or legacy `view=security`) checks a pinned commit for injection, access-control, path, URL, decoding, verification, CI privilege and exposed-secret issues.
  Choose one project and enter an optional area path. Select **Run Security audit** twice to start a scan.
  Hardcoded secrets and privileged CI configs report directly as **Direct · 0 LLM** findings with redacted quote spans.
  The count tiles and tabs show **Open**, **Filed & Landed**, **Dismissed** and **Unjudged** counts.
  Filter verified findings by **Anyone**, **Exposed secret**, **Signed-in user** or **Local or CI input**.
  Each finding shows its **CWE**, **Trust boundary**, **Dataflow**, **Checked** and verified quotes (**Site (Redacted)** for secrets and **Context (Protected sibling)** for route parity).
  On a public repository, a badge notes that filing creates local cards instead of public GitHub issues.
  Open **Edit card** to edit the title, priority and body, then select **File held** or **File & queue** twice.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for verification results.
- **Dead Code** (`audit=deadcode`, or legacy `view=deadcode`) finds test-only helpers, unreferenced production symbols and orphan modules at a pinned commit.
  Choose one project and enter an optional area path to filter candidates. Select **Run Dead Code audit** twice to start a scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by **Test-only** or **Unreferenced**.
  Read **Checked** above the verified quotes. The test caller appears beside the dead site when one exists.
  Edit the title, priority and body, then select **File held** or **File & queue** twice. Select several findings to file a batch.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for deletion verification results.
- **SSOT Drift** (`audit=ssot`, or legacy `view=ssot`) compares copies with their source at one commit
  ([Harm or self-heals](cards.md#harm-or-self-heals)). Enter a repository path such as `app/[slug]` to scan one area.
  Click **Run SSOT Drift audit** twice. Step cards show progress above earlier results.
  You can also stop the audit with **Stop** on the Tests tab.
  The coverage banner counts the groups the judge reviewed and lists skipped file counts.
  Filter by **Diverged**, **Bypass** or **Exact copy**.
  Select two or more findings and click **File N selected as batch** to file held cards.
  Conveyor groups findings by area up to `rules.batchsize` per card. Each card takes the highest priority in its group.
  For one finding, open **Preview card spec** and select **File held** or **File & queue** twice.
- **Contract Drift** (`audit=contracts`, or legacy `view=contracts`) finds route, JSON payload, CLI flag and environment-name mismatches between producers and consumers at a pinned commit.
  Choose one project and enter an optional area path to filter candidates. Select **Run Contract Drift audit** twice to start a scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by **Breaks call**, **Missing requirement** or **Incompatible response**.
  Read **Mismatch** and **Impact** above the verified **Producer** and **Consumer** quotes.
  Edit the title, priority and body, then select **File held** or **File & queue** twice. Select several findings to file a batch.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for witness verification results.
- **Concurrency** (`audit=concurrency`, or legacy `view=concurrency`) checks a pinned commit for missing timeouts, torn writes, lost updates, blocking calls inside locks or event loops and stale async writes.
  Choose one project and enter an optional area path to filter candidates. Select **Run Concurrency audit** twice to start a scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by **Corrupts state**, **Hangs forever**, **Stale response** or **Stalls work**.
  Read **Trigger** and **Impact** above the verified **Risky site** quote. The **Contender** quote appears when that evidence is present.
  Open **Preview card spec** to edit the title, priority and body, then select **File held** or **File & queue** twice. Select several findings to file a batch.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for witness verification results.
- **Silent Fallbacks** (`audit=fallbacks`, or legacy `view=fallbacks`) checks a pinned commit for code that hides failures or missing values.
  Choose one project and enter an optional area path. Select **Run Silent Fallbacks audit** twice to start a bounded scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by **Hides failure**, **Masks missing** or **Silent degrade**.
  Read **Trigger** and **Hidden effect** above the verified code. The caller appears when available.
  Edit the title, priority and body, then select **File held** or **File & queue** twice. Select several findings to file a batch.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for verification results.
- **Resource Leaks** (`audit=leaks`, or legacy `view=leaks`) checks a pinned commit for undisposed listeners, unreleased handles, unreaped subprocesses, orphaned temp files and unbounded collections.
  Choose one project and enter an optional area path to filter candidates. Select **Run Resource Leaks audit** twice to start a scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by **Never released**, **Error path leaks** or **Grows forever**.
  Read **Trigger** and **Impact** above the verified **Acquire / growth site** quote. The **Lifecycle / teardown** quote appears when that evidence is present.
  Open **Preview card spec** to edit the title, priority and body, then select **File held** or **File & queue** twice. Select several findings to file a batch.
  Use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for witness verification results.
- **Guard Conflicts** (`audit=guards`, or legacy `view=guards`) shows where a guard blocks a feature or conflicts with another guard.
  Choose a project and select **Run Guard Conflicts audit** twice.
  Filter by **Breaks feature**, **Contradicts guard** or **False positive**.
  Read **Trigger** and **Broken functionality**, then compare the two verified quotes.
  Edit the card or select several findings to file a held batch. If a fix relaxes a security guard or
  adds an exception, Conveyor shows **Files held** and disables **File & queue**. Use **File held** for owner review.
  For a deliberate restriction, give a reason and select **Dismiss as intentional**.
  Use **Restore** under **Dismissed** to reopen it. Check **Filed & Landed** for verification results.
- **Performance** (`audit=perf`, or legacy `view=perf`) checks a pinned commit for repeated work that wastes CPU, RAM, disk I/O or startup time. It reads the code and never runs or times it.
  Choose one project and enter an optional area path to filter candidates. Select **Run Performance audit** twice to start a scan.
  The tab and scanner pill show **LIVE** during the run and the open count afterward. You can stop the audit.
  Filter by one resource: **CPU**, **RAM**, **Disk I/O** or **Responsiveness**. **Measured hot** and **Disputed** narrow the list further, and **All** removes these filters. Disputed findings are in the list from the start.
  Each chip counts all open findings. If the Board shows only part of them, the chip reads, for example, `200 of 250`.
  Each card shows the cost before and after the fix, such as `O(n*m) → O(n+m)`, and one of these measured costs:
  - The cost of the function and its share of the profile, such as `480 ms CPU in this function · 24% of profile`. The finding is **Measured hot** and P1 only if it meets [all the conditions](commands.md): for example, the profile must name the audited commit. In all other cases, the finding keeps the priority of its condition.
  - **Profile is out of date**: the profile is more than 7 days old, or the file changed since. It makes no finding P1.
  - **Static only**: no profile gave a cost for this finding.

  The line above the tabs says what the profile did in the latest audit. To use a profile, run [`testaction perf-audit --profile <name>`](commands.md) in a terminal. The Board takes no profile name or path.
  **Cost & Safety Invariant** shows what makes the cost grow (**Amplifier**), the cost (**Measured**) and the behavior that the fix must keep (**Keep invariant**). Click it to close or open it.
  Read the **Site** quote. The **Context** quote appears when that evidence is present.
  Open **Edit proposed card** to edit the title, priority and body. **File held** and **File & queue** are on each card. Select one twice. Select several findings to file a batch.
  **Priority** of a **Measured hot** finding starts at **Automatic (P1)**: if the profile expires before you file the finding, the card gets the priority of its condition. To keep P1, pick **P1**.
  A batch puts findings of one area and priority in one card, also when only some of them are **Automatic**. The card gets the highest priority of its findings.
  Open **Dismiss** and use **Dismiss as intentional** to record a reason. You can restore the finding under **Dismissed**.
  Check **Filed & Landed** for verification results.
- **Commit Patterns** (`audit=patterns`, or the older `?tab=tests&view=patterns`) looks for recurring bugs in commit history and self-heals.

For one project, select **Open Verified**, **Filed & Landed** or **Dismissed** to see the findings in that group.
The **Filed & Landed** tile counts all tracked findings across every result page as filed, landed awaiting verification,
verified, still present and could not verify. Recording a landing or finishing an audit with no open findings does not
verify a fix. Run the audit's [`verify` command](commands.md) (for example `conveyor.sh deadcode-audit verify`) to check
landed fixes. Under **Open**, search the findings, paths and code as you type. **Reset** clears the search and the other
filters.

Compare the verified quotes side by side. **Copy** copies the code without the line numbers.
If an audit view warns that a quote may be cut, open the source file to copy the full code.
Open **Preview card spec** to edit one card, or select **Expand all specs** to review all visible cards.
To dismiss a finding, open **Dismiss**, enter a reason and select **Dismiss as intentional**.

**Select all visible** checks the matching findings. **Invert** switches the checks on those findings.
Both keep selections outside the filter. The filing bar counts all selected findings. **Clear** removes all checks.

In each scanner under **Code Audits**, enter an area path to limit the scan or leave it blank for the whole repository.
Click **Models** to open the inline **Audit models** drawer without starting a run. By default, every scanner runs with the
**Tests model**. Inside the drawer, pick a **Primary** CLI, model (including custom or local `provider/model` names), and effort
(including OpenCode `default`), and add up to two fallback models with **+ Add fallback** and **Remove**.
Select **Save as default** to save the chain for that scanner (`control audits`), or **Use Tests model** to clear it.
When you edit rows without saving, the next **Run ... audit** sends those `--model` and `--fallback` flags for that run.
Check **Skeptic** inside the **Audit models** drawer to turn on an optional findings-only cross-check pass (`~1.2x` cost,
one read-only session in the same worktree). When **Skeptic** is on, the collapsed **Models** pill shows `Skeptic: <model>`,
and saving sends `--skeptic <cli>:<model>:<effort>` (or `--skeptic off` when you turn it off).
Cards show **2/2 Confirmed** (green), **Disputed by Skeptic** (amber, with the verified counter-evidence quote), or
**Not cross-checked** (when the Skeptic refuses, times out or fails). When disputed findings exist, use
**Show Disputed (N)** (**Disputed** in **Performance**) in the filter bar to show or hide them. Disputed findings stay in **Open** so you can dismiss,
**File held** or **File & queue** them.
**Review incomplete** sits below the tabs and shows the unjudged count, cause, and watermark hold.
When verified results exist, it starts collapsed with **Show N outstanding** so results stay reachable without scrolling past every item.
Expand it to inspect each candidate’s endpoints, `path:line`, detector, cause and model.
**Retry selected** uses the displayed alternate (or your chosen model) for selected IDs without changing saved defaults.
**Continue** uses the saved model for remaining work (Security supports retrying selected IDs only).
Your toggle, focus, selection, and chosen model persist across refreshes for the same run and clear when the run changes.
When no open findings remain but filed findings exist, the empty state links to **Filed & Landed** and reports any incomplete coverage.
**View findings** jumps to the results clear of the sticky header.
**Dismiss** hides a candidate locally.
Click **Stop audit** twice to stop. The button stays **Stopping…** until the build machine confirms the run
ended or reports a failure. Elapsed time stops at the recorded end, and the Board keeps checking active runs
while the audit tab is visible (including **Commit Patterns**). It pauses checks while the tab is hidden,
backs off on read errors, refreshes when you return, and refreshes results once when the run ends. The hub pill,
subribbon badge, timer, and counts follow the same run: a new start resets elapsed time and progress age, and
when the summary lags behind a finished run, the Board reads the matching scoped results instead of showing old
rows (showing **…** on the pill until those counts arrive, or **Loading findings…** until the saved results match).
When an audit stops before saving new results (including a continued audit stopped before its first new save), the
Board keeps showing the earlier run's findings and labels them **Previous audit results**. If another audit wrote the
findings store after this run started, the Board hides those rows, keeps **…** on the pill, and leaves the run button
ready. When a status
read fails, the coverage heading says **Status unavailable**. A pending Stop toast shows **Status unavailable** and
the error reason. **Audit progress** shows the run's cost in USD next to the active model (including fallback and
Skeptic calls), updated on the normal progress read without resetting review progress age or focus. It shows `est.`
for live or partial estimates, `<$0.01` for positive amounts below one cent, `$0.00` only for a verified zero,
**Waiting for usage** before usage arrives, **Active call pending** while an active call has no live usage yet
(keeping any confirmed subtotal), `partial` when some calls lack usage or prices, **Pricing unavailable** when
no price is available, and **Usage unavailable** when a usage snapshot cannot be read (hover for the reason). The final cost stays visible in the run summary when an audit completes, fails, times out or
stops. Conveyor
saves findings, draft cards and skips after each wave.
Run, Stop, File, Dismiss, Restore and batch filing show their progress, result or refusal on the button you pressed,
with no separate status line below the scan bar. When a row leaves the list, an editor closes or you scroll away, a
toast shows the result and any message from the build machine. While a batch runs, the Board reads live status and updates confirmed progress before each request ends. A single
request shows an unnumbered ring until live status confirms items, then counts confirmed items. A split batch shows
the active group and the last confirmed count (for example, `Filing · group 1 of 2`, then `Filing 7 of 8 · group 2 of 2`).
A compact receipt above the list shows each unique card reference once with its finding count, a link when supported,
and its status (**Saved**, **Queued**, **Held**, or **Not queued**). Each row in a batch shows its state
(**Waiting**, **Filing**, **Saved**, **Queued**, **Held**, **Not queued**, **Not filed** with its reason, or
**Not sent**). A batch of local cards omits `0 issues` from its summary. A partial failure or late reply never rolls
back confirmed work. Queue failures appear apart from filing failures. Before **Try the N again** sends a retry, the
Board reconciles live status and sends only outstanding findings. If live status confirms the final finding during that
check, the Board clears any late read error and keeps the completed receipt visible.
The result summary starts with a short outcome heading, one line for what the run reviewed, and compact metadata
for files scanned and run time (commits scanned and revision for **Commit Patterns**). In **Commit Patterns**, the
outcome heading counts the patterns the scan found, before closed or landed entries are filtered out. A continued
audit labels its findings and reviewed counts as including saved results. Open **Review details** to read aligned counts for groups, pairs and skipped files (or evidence windows in **Commit Patterns**).
In the Code Audits that review candidate pairs, **Accepted review skips** inside **Review details** shows the count, source reference and reason for each candidate the reviewer accepted as skipped in that run, with **Previous** and **Next** paging for large lists.
It loads when you open **Review details** and stays separate from skipped files, already handled work, invalid or missing replies, and dismissals.
If an earlier run did not record skip reasons, or the findings store cannot be read, the section says **Unavailable** instead of `0`.
Unknown counts say **Unknown** instead of `0`. Stored open findings stay in the **Open Verified** tile and **Open** tab rather than
inside the run summary. An incomplete run keeps remaining work, the cause and the next action visible without opening
**Review details**. An active run keeps the wave or window and reviewed progress visible without repeating the wave
or file count already shown in **Audit progress**.
The `SKIP` ledger keeps a pair out of later reviews until its evidence fingerprint changes.
If the coverage banner says the scan stopped at a limit, the remaining groups still need review.

After a fix lands, run the audit's [`verify` command](commands.md). Read the **Verification** column in **Filed & Landed**.
**Previous** and **Next** move focus to the first finding on the new page, or to the first enabled pager button when no finding row is shown, even when **Show** lists all projects.
**Verified** means the check found no match in the original symbols or the guard accepted both saved and
current inputs. **Still present** means the problem remains. **Could not verify** means the check lacked
evidence or could not finish. A finding stays open if a later scan leaves it out.

### Batch sheet

The batch sheet files the entries you keep in batch cards or docs sweep cards of at most `rules.batchsize` (10 at first) entries each. It opens from an area card's
**Review batch**, from **Batch fix** in the "N selected" bar, from **Add to the <area> batch** in the detail
panel and from **Review batch** or **File docs sweep card** in the Docs section. On Control Tower v2 it opens in a drawer at the right, over
the list, and the list keeps its scroll. The address names the open sheet: **Close**, **Back** or **Esc** closes it, and
**Forward** or a reload opens it again with the same entries, and an entry you left out stays out. A link to it opens it with the entries of its area. When you leave out or add an entry there, a reload keeps that too. When **Show** picks another project, the sheet closes. On the other Board it opens in place of the page. From the bar, the sheet holds the rows you checked. It
has the label of the area with most of them, and the card you file gets that area. When No area has the most of them,
the sheet shows No area, and the card gets the area of the file that its first entry names, else the map's
`other` area. When you check rows of two projects, **Batch fix** is off, and
the bar says to check the entries of one project only.

- **Top**: the path **Self-heals list › group › area** and the title.
- **Bottom**: a bar at the bottom of the drawer that stays in view while you scroll the entries. It shows the measure **Project**, a count tile
  of the entries you keep, such as **2** entries kept, and once they are counted a count tile of the cards they make,
  such as **1** card estimated. It holds **Cancel**, **File held** and **File N batch cards and
  queue** (**File N docs sweep cards and queue** for a docs sweep), where N is the number of cards that the kept entries make.
  The build machine gives N: the sheet asks `conveyor.sh heals batch <area> --count` or `conveyor.sh heals docs <area> --count` with the ids of the kept entries
  one time for each set of kept entries. New data from the Board asks again only when it changes that set, such as
  when a kept entry leaves the list. The sheet does not ask while a filing is on its way. Until the first answer comes, or when the build machine refuses, the button shows no number. A new
  answer does not cancel a first click on **File held**, **File N batch cards and queue** or **File N docs sweep cards and queue**.
  When you keep more than 400 entries, the sheet groups kept entries by primary file and splits both `--count` and
  filing into sequential waves of at most 400 entries, showing live wave progress. If a later wave fails, already
  filed waves leave the sheet and only unfiled entries remain kept. A note at the bottom shows the wave count and a
  **Keep first 400** button to trim kept entries to one wave.
  **Cancel** and **Self-heals list** go back to the page. The focus goes back to the control that opened the sheet. When a reload or **Forward** opened it, the focus goes to **Review batch** for the area.
- **Entries**: "Entries kept N of M". Each entry has a checkbox, its id, level, title, kind, file and line,
  days left, for an audit's entry its "Fix:" line, and the judge's reason and the proof. An entry of a docs sweep
  shows no kind and no days left: each is docs drift, and the docs list never expires. Clear the checkbox to leave an entry out. The entry stays in
  the sheet, dimmed. **Keep: First 100 / First 400 / All / None** picks how many entries to keep in one click. **Add from other areas** lists the entries of the
  project's other areas. **Add** puts one among the entries kept, and the focus goes to its checkbox. An entry you leave out stays on the list with its days left.
- **The card**: its title, which you can edit. It starts as "Self-heals batch: <area> (N entries)", or "Docs sweep:
  <area> (N entries)", and follows the count until you edit it. When a filing splits into waves, each wave's title
  names its wave and entry count, or adds the wave number to a title you edited. **Priority** starts at P2. You can also choose P1 or P3. The card gets the area's
  label. A card of No area entries gets the area of the file that its first entry names, else the map's `other` area. **Files it touches** gives each file with the count of entries kept in it. **How this card is reviewed**
  says when an entry is done. The drawer puts **Card Title** and **Priority** above the entries.

**File and queue** files the card, or cards, with only the entries you keep, and the loop builds each in its turn,
also when new issues start in Held. **File held**
files them held: the loop does not build them until you release them. Click the button, then click it again. With
`followupissues` off in Rules, the card has no GitHub issue. A self-heals batch or docs sweep of more than `rules.batchsize` entries (10 at first) files cards
of at most that many entries. The `cleanup` entries go on cards of their own. Each card holds entries that touch the
same code:

- Entries close together in one file go in one card. A run of entries, each within 40 lines of the one before, is cut
  only when it has more than `rules.batchsize` entries, in line order.
- The entries of a source file go with the clusters of the test files that the pack's `test.map` gives it, source
  entries first. Each source cluster starts a part, and each mapped test cluster joins a part for that source file that
  has room, so it can go with a later cluster of that source file. When none of those parts has room, the test cluster
  becomes a part of its own and can share a card with other parts that fit.
- A card then takes the entries in the same folder first, then the entries that leave the list soonest.
- An entry with no file and line, or in a file that the test map does not name, goes with the other entries of its file.

The card merges duplicate findings. When two or more entries in a card name the same file:line first, and have the
same text after it when you ignore case, punctuation and extra spaces, the card shows one finding line with the ids of
all of them. A clock time, such as 10:02, is not a file:line. A path in a card's worktree is the same file as its
path from the repository root. Each of these entries goes in the card and leaves the list. The note on the page counts
the finding lines, not the entries.

**File N batch cards and queue** (**File N docs sweep cards and queue** for a docs sweep) shows the number of cards that the filing makes by these rules, for the entries you
keep. An entry whose card has not ended (landed, closed or finished a whole-feature review) is not in that number. The sheet asks the build machine for this
number one time for each set of entries you keep. A new read of the list asks again only when it changes that set, and
the sheet does not ask while a filing is on its way. Until the number comes, the button reads **File batch cards and queue** (or **File docs sweep cards and queue**). Each card gets the title with
"(1 of 2)" and the next number at its end. Multi-wave filing counts entries across waves in the button and marks
each entry with its outcome. A single multi-item request counts confirmed entries from snapshot marks and shows an
unnumbered ring otherwise. When the build machine refuses, the sheet stays open with the item counts beside the
button and the failure reason on each failed entry row, and retry sends only the failed or unsent entries. When filing finishes, the sheet closes and a toast keeps
the result. Filed entries leave the list with the next read. An
entry whose card has not ended waits for a later batch card, and the answer says so.

When the filing gets no answer, the cards can still be filed. This is also true when the Board says that the build
machine did not answer or did not finish in time, or when the answer cannot be read. The sheet does not say "Not
filed". It reads the list again. A list from before the filing can still show the entries, so the sheet waits for a
list from a snapshot that the build machine began after the Board answered. Until then, the note says that it is
waiting. Then the note says what the sheet finds. The note also shows on the Docs tab and when the list is empty:

- No kept entry left the list: the note says that the build machine can still have made a GitHub issue for them.
  Look for that issue on GitHub before you file the entries again.
- A batch card holds each kept entry, or a batch card that already ended took the entry off the list: the sheet
  closes, and the note on the page says that they were filed and gives the number of batch cards they were filed in
  (including any card that already ended). An entry
  that left the list because a different card fixed it does not count as filed.
- Some kept entries are still on the list: the note says "<n> of <m> entries were filed; <k> are still on the list",
  and gives the number of batch cards those filed entries were filed in (including any card that already ended). The
  sheet keeps only the entries that are still on the
  list. Conveyor can have made a GitHub issue for those entries before it stopped, so the note tells you to look for
  that issue on GitHub before you file them again.
- The list cannot be read, or no new read comes: the note says that the result is not known. Open the Self-heals list
  again to see which entries are still on it.

The kind of a Real bug, Cleanup or Already guarded entry is the judge's. For a self-heals entry, the kind comes from the entry's
way of healing: Waits longer, Runs again, Text fixes itself, Extra work only or Docs or comment. When the entry names no way,
Conveyor finds the way from the words of the judge's reason. The kind shows "not read" only when the entry names no way and no
words of its reason match. Older entries were filled once: the judge was asked for the way of each open self-heals entry
that had none. An entry still shows "not read" when the judge gave it no clear way. An entry with no date shows "not read" for its days left and its age.

## Accounts

Conveyor manages CLI accounts inside existing Board tabs with no new top-level tab.

- **System › Health:** Shows a four-tile summary strip (Claude pool, Codex pool, Antigravity & OpenCode status, and build-host credential boundary) and grouped rows for all four CLIs on the active build host. Each row shows the label, status chip (`In use`, `At guard`, `Ready`, `Limit until HH:MM`, `Sign in needed`, or `Standby`), weekly and five-hour usage bars with guard ticks, and admin-only actions (`+ Add Claude account`, `+ Add Codex account`, `Sign in` / `Re-sign in`, and two-click `Remove` for named accounts). If removal fails because a project references the account, Health shows the affected projects and leaves other projects' rules untouched. Non-admin members see usage and status only, with no sign-in controls, OAuth links, or email addresses.
- **Rules › Models & AI › Accounts:** Shows one reorderable account list for Claude and one for Codex with `↑`, `↓`, and `On` / `Off` controls. Newly added accounts start `Off` (standby) and do not spend on a project until an admin turns them `On` and saves. The **Claude review preferred first account** menu distinguishes **Follow Claude order**, **Default (native `~/.claude`)** (only when the default login is included), and each included named account. Turning off the selected review account resets it to **Follow Claude order** and shows a notice. Both Claude and Codex have weekly and five-hour usage guard buttons; Codex guards default to `Off`. If loading the full host account inventory fails, the warning shows the server's JSON or plain-text error message (or the HTTP status when the reply is empty) and Rules shows accounts from the project snapshot. **Save rules** sends one compare-and-swap `account-policy` update, refuses empty pools, and rejects stale saves (HTTP 412) without overwriting newer saves. **Cancel** restores the last saved policy.
- **Needs You:** Shows scoped pool alerts when one CLI has no usable account (including earliest recovery across mixed login and limit states), names the CLIs that keep running, and gives admins direct **Sign in to `<CLI>`** and **+ Add backup `<CLI>` account** buttons.
- **Sign-In Modal:** Supports Claude (stdout link and one-time pasted code, rejecting localhost redirects), Codex (empty-stage device code with host/account confirmation banner), Antigravity (Google OAuth link, `https://antigravity.google/oauth-callback`, and restartable verification handling), and OpenCode (ephemeral non-tmux PTY at `/ws/accounts/login`, or a copyable `conveyor.sh login opencode` command when terminals are unavailable). Account names must match `[A-Za-z0-9][A-Za-z0-9._-]{0,63}`, reserving `default` for both CLIs and `review` for Codex. Pasted codes clear on submit, close, and tab switch, and switching tabs or closing cancels the active host worker.
- **Card Inspector › Steps & Timeline:** Shows each step's CLI and account chip and renders multi-attempt rollover timelines from persisted step records after worktree cleanup: each attempt's CLI and account, the rollover reason, fresh-session continuation note, combined step spend, and `$0.00 paid API fallback` when no paid API fallback route ran (`conveyor/README.md`, Accounts).
