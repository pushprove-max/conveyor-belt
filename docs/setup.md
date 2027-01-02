# Setup

This page lists what Conveyor needs, and how to install, set up, run and remove it. The front page,
[README.md](../README.md), has the short form of each step.

## Requirements

`conveyor setup` (or `/conveyor-belt:setup` inside the optional Claude Code plugin) checks each requirement below at its
minimum version. It installs each core requirement that is
missing or too old, with Homebrew on macOS and with the system's package manager (`apt-get` or `dnf`) on Linux. It does
not install the AI CLIs (`claude`, `codex`, `opencode`, `agy`). When the package manager needs `sudo` and `sudo` asks
for a password, setup asks you for it. On macOS, setup needs Homebrew.

Setup checks the copy of each program that Conveyor runs: the first one on Conveyor's PATH. On macOS, Conveyor, its
service and the Board put Homebrew's folders first on their PATH, before `/usr/bin`. A newer copy in another folder
does not count. When an install fails, or leaves a program below its minimum version, setup stops and names the
requirement and the reason. Standalone fix hints point to `conveyor setup`; plugin invocations point to
`/conveyor-belt:setup`. `conveyor.sh doctor` names each requirement below its minimum version, with the version it
found and where. The AI CLIs (`claude`, `codex`, `opencode`, `agy`) are each optional globally: core checks pass with
no AI CLI installed. Sign in to any CLI (or `gh`) from a terminal with `conveyor login <claude|codex|opencode|agy|gh>`.

- bash 5.1 or newer.
- jq 1.8 or newer. Apple's `/usr/bin/jq` 1.7.1 is too old.
- git.
- `flock` (on Linux, from util-linux).
- Python 3 with its `venv` module (on Debian or Ubuntu, the `python3-venv` package), for the Board's virtualenv. Setup
  installs the Board's Python packages there (`pyotp`, `segno`, `cryptography`, `wsproto` and `h11`) and checks that
  each imports. When terminal mode is `off`, setup, Board installs and `conveyor.sh doctor` do not require `wsproto` or
  `h11`, and `conveyor.sh doctor` reports them as `not checked:` instead of `missing:`.
- The GitHub CLI, `gh`, signed in, only when the project uses GitHub as its tracker or forge (or when no project pack
  or tracker file is known yet). For non-GitHub projects with a non-GitHub forge, setup and `conveyor.sh doctor` skip
  `gh` and its sign-in. Before a pack has a `tracker` block, `/conveyor-belt:setup --tracker-file <file>` skips them
  only if neither the tracker nor the forge uses GitHub. For example, with Linear and a GitHub `origin`, setup
  still needs `gh` unless the file sets `forge` to `none`.
  When `gh` is required and the project uses the `gh` login (no `tracker.authRef`, or one with method `cli`),
  setup starts `gh auth login` if `gh` is not signed in. For a `token` or `env` `tracker.authRef`, setup keeps `gh`
  installed, skips `gh auth login`, and checks the profile instead (a missing or refused profile fails naming it, with
  no fallback to `gh auth login`). For tracker calls, other providers
  use `glab` or `GITLAB_TOKEN` (GitLab), `az` or `AZDO_PAT` (Azure DevOps), `LINEAR_API_KEY` (Linear),
  `JIRA_API_TOKEN` or `JIRA_PAT` (Jira), or no tracker
  credentials (Local Markdown). See [Choosing an issue tracker](#choosing-an-issue-tracker).
- The Claude Code CLI, optional globally (`npm install -g @anthropic-ai/claude-code`). Card guard hooks and guarded
  Claude sessions need Claude Code 2.1.329 or newer: on those versions, a guard that fails to run (it crashes, times
  out or is missing) blocks the call. Launching a guarded Claude session refuses a missing, unreadable or older
  version. `conveyor.sh doctor` fails when an installed `claude` is unreadable or older than 2.1.329. Claude Code
  2.1.337 or newer is needed only for the optional `/pulse` plugin pane (`conveyor.sh doctor` warns when an installed
  `claude` is between 2.1.329 and 2.1.336). When `claude` is installed and not signed in, setup starts
  `claude auth login`.
- The Codex CLI, optional globally, signed in, for the Codex reviewer and the Codex builder models (`npm install -g
  @openai/codex`). When `codex` is installed and not signed in, setup starts `codex login`.
- Node.js (`node`), only when Codex or Antigravity guards are enabled: a Codex builder, fix, test-fix or research
  lane, or any Antigravity seat or research lane. Setup and `conveyor.sh doctor` skip `node` when none of those guards
  are enabled.
- For the Board, an `openssl` whose `req` takes `-addext`: OpenSSL 1.1.1 or newer, or the LibreSSL in macOS's `/usr/bin/openssl`. It makes the Board's certificate.
- On macOS, Homebrew's coreutils, findutils, gnu-sed and grep. To install the Homebrew requirements by hand:
  `brew install bash jq coreutils findutils gnu-sed grep flock tmux`.
- ast-grep, a code search that matches syntax, not text. Setup installs it in the Board's virtualenv. While the plugin
  is on, a Claude Code session runs it as `ast-grep`. When the project tracks a file in a language that ast-grep
  reads, the session starts with a line that tells how to call it. Without ast-grep, the session gets no such
  line, and `conveyor.sh doctor` shows a warning with the command that installs it.
- OpenCode 2.x, only for OpenCode models (`npm install -g @opencode/cli`). `opencode run --help` must show
  `--standalone` and `--archived`. OpenCode 1.x is no longer supported: a 1.x is refused, and `conveyor.sh doctor`
  names the 2.x install command. Setup does not install it. See
  [Models](configuration.md#models).
- The Antigravity CLI (`agy`), only for a seat on antigravity (`conveyor.sh control model|reviewer|judge|tests
  antigravity <model>`).
  Setup does not install it. Sign in once: run `agy` in a terminal. To use a Gemini API key, set `modelProvider` to
  `gemini` in `~/.gemini/antigravity-cli/settings.json` and set `GEMINI_API_KEY`. When `agy` is installed, setup and
  `conveyor.sh doctor` check its sign-in and show the command to run when it has none. If they cannot prepare the
  read-only call (for example, when `node` is missing or the guard hooks file cannot be written), they print a warning
  with the reason and leave the sign-in unchecked. A missing sign-in is a
  warning until a seat runs on antigravity. While a seat runs on antigravity, `conveyor.sh doctor` also warns about
  the global MCP servers in `~/.gemini/config/mcp_config.json` that are not disabled, `~/.gemini/config/hooks.json`
  and `~/.gemini/config/plugins/`: `agy` loads them into each session that Conveyor starts. An `agy` session needs `node`: the card guards run before each of its tool
  calls, from the file `.agents/hooks.json` that Conveyor writes in the folder where the session runs: the card's
  worktree, a copy of main for a test action or a scratch folder for a judge call. A project that tracks its own
  `.agents/hooks.json` cannot run an `agy` session. Neither can a folder whose `.agents` or `.agents/hooks.json` is a
  symbolic link. The guard checks paths in commands, including commands in interpreter strings. A builder can
  search for text such as `\.agents/.*json` with `grep --max-count=1` or `rg --max-depth 2`. The guard still
  refuses searches in the worktree's `.agents` folder. It also refuses an interpreter string
  that holds a Docker or Podman command with an option that the guard does not know.
- `tmux` 3.2 or newer (with `-D` and `-N` support), for standalone terminals on
  `/terminal` (enabled by default in `local` mode on loopback when `dashboard-term.json` is absent, or when set to `local`
  or `admin-mfa` in `dashboard-term.json` beside the Board's login store). Setup installs `tmux` and
  the `conveyor-term` user service when terminal mode is not `off`. Board installs and updates refresh the Board's virtualenv when a required Python
  package is missing or `requirements.txt` changes, and install or refresh `conveyor-term` when terminal mode is not
  `off` and `tmux` 3.2 or newer is available. If `tmux` is missing, lacks `-D` support, `dashboard-term.json` is
  invalid, or `jq` is missing during an install or update, Conveyor prints a warning and leaves the Board running.
  When `dashboard-term.json` is absent, setup and `conveyor.sh doctor` report that standalone terminals default to
  `local` on loopback and check `tmux` and `conveyor-term`. When terminal mode is `off`, setup and `conveyor.sh doctor`
  skip `tmux` and the `conveyor-term` terminal checks. `conveyor.sh doctor` fails if `dashboard-term.json` is not valid (including an incomplete policy or
  `admin-mfa` with no `origin`), `tmux` is missing, not executable, or lacks `-D` or `-N` support, or `conveyor-term`
  is stopped. When the `tmux-256color` terminfo entry is missing,
  `conveyor.sh doctor` prints a warning (`conveyor-term` uses `screen-256color`).
- `termaid` is bundled in `conveyor/vendor/termaid/` (pure Python, requires Python 3.9 or later). It draws Mermaid
  diagrams as Unicode or ASCII box-drawing art with no `@xterm/addon-image`, no Chromium, and no separate install. In a
  Conveyor project, the plugin's `MessageDisplay` hook draws fenced Mermaid blocks in Claude Code replies
  automatically. Do not install the separate `termaid` Claude Code plugin, or the same blocks are drawn twice. Each
  `/terminal` session (shell, Foreman, Fast lane, Research lane, and remote shell-host) puts the project's engine
  install `bin/` folder first on `PATH`, so Codex, Antigravity, OpenCode, and shells can run `termaid`, `ast-grep`,
  `cb-ast`, and `conveyor` directly (for example, `termaid diagram.mmd`, `--ascii` for terminals without box-drawing
  characters, or `--theme` for themes). Outside `/terminal` and Claude Code, run
  `python3 "<plugin root>/conveyor/vendor/termaid/scripts/termaid.py"` with the same arguments. See
  [fasouto/termaid](https://github.com/fasouto/termaid) for theme options. `conveyor.sh doctor` reports the bundled
  `termaid` version from `conveyor/vendor/termaid/VERSION` and whether Python 3.9 or later is on `PATH`, without
  running `termaid` or `uvx`.

Conveyor runs on macOS, Linux, and Windows under WSL2.

### WSL2

Conveyor supports Windows through WSL2. Keep your project checkout, worktrees (the `cards` folder), state folder,
versions folder (`~/.local/share/conveyor/versions`, under `$XDG_DATA_HOME` when that is set), and `TMPDIR` on the Linux
ext4 filesystem inside WSL2 (for example under
`$HOME` or `/tmp`), not on Windows-mounted filesystems (`9p` or `drvfs`, such as `/mnt/c`).

On WSL2, `conveyor.sh doctor` runs these checks (in addition to `tmux` 3.2 or newer with `-D` and `-N` support and the
`tmux-256color` terminfo entry when terminal mode is not `off`):

- Filesystem mounts for the checkout, worktree, state, versions, `TMPDIR`, and the current worktree. It reads the
  actual mount type (`9p` or `drvfs`) through `findmnt` or `/proc/mounts`, and resolves missing paths through their
  nearest existing ancestor. When a folder sits on a Windows-mounted filesystem, `doctor` warns and tells you to move
  it to the Linux ext4 filesystem.
- `bwrap` (bubblewrap) availability and user-namespace support, for isolated sessions (`research-bash` and
  `buildersandbox.sh`). When `bwrap` is missing or cannot create user namespaces, `doctor` prints a warning with the
  fix.
- `/dev/shm` writability and free space against `testTmpfs` and `testTmpMB` in the host file. When `testTmpfs` is
  `"auto"`, `doctor` reports whether `/dev/shm` meets the size that test runs need or falls back to `/tmp`. When
  `testTmpfs` is a folder path, `doctor` reports that path without a size check. When `testTmpfs` is `false`, `doctor`
  prints a note.
- Optional `gcc` and `libjq.so.1`, for optional built-in accelerators. When `python3` is missing, `doctor` reports
  `libjq.so.1` as `not checked`.
- Chromium for `conveyor.sh shots`. On WSL2, `doctor` reports it once (`ok:` or the shots `note:`).

On WSL2, Conveyor detects WSL from `/proc/sys/fs/binfmt_misc/WSLInterop` or `/proc/version`, not `WSL_INTEROP` alone
(which can be absent in services). When opening the Board, Conveyor accepts only `https://localhost:<port>/` with a port
from 1 to 65535 and verifies the Board's TLS certificate first. It tries `wslview`, `cmd.exe /d /c start "" "<url>"`,
and `xdg-open` in that order, skipping `cmd.exe` when `/proc/sys/fs/binfmt_misc/WSLInterop` reads `disabled`. When
every opener fails or none can run, it prints `conveyor: could not open the browser automatically; open <url>`. See
[Install the Board](board.md#install-the-board).

When `systemd --user` is not available (for example, WSL2 without `systemd=true`), `conveyor.sh install-service`,
`conveyor.sh board`, `dashboard.sh --install`, and `dashboard_term_service.sh install` probe for a working
`systemd --user` manager before stopping any service or writing any unit file. `conveyor.sh board` and
`dashboard.sh --install` still check that the Board can be opened first. When `systemd --user` is absent, no unit is written and no service is stopped. `install-service` also adds no
host-file record, and `dashboard.sh --install` skips copying the view and making a certificate. Conveyor then prints
foreground commands to run instead:

- Conveyor (multi-project, from `install-service`): `conveyor machine` (or `<bash> <path/to/conveyor.sh> machine`), not
  single-project `serve`.
- The Board: the resolved `dashboard.sh --loop` command with the project's main checkout and active environment
  overrides.
- Standalone terminals (`conveyor-term`, when terminal mode is not `off` and `dashboard-term.json` is readable):
  `<bash> <path/to/dashboard_term_service.sh> run`. If `dashboard-term.json` cannot be read or `jq` is missing,
  Conveyor tells you to run `conveyor.sh doctor` first.

During a Board install or update without `systemd --user`, Conveyor prints a warning with the foreground
`dashboard_term_service.sh run` command and leaves the Board running.

### WSL2 acceptance checklist

Run these checks on a real WSL2 machine when validating WSL2 support or changes to WSL2 handling:

1. Verify WSL2 and ext4 mounts. Run `wsl --list --verbose` from PowerShell or Command Prompt and confirm your
   distribution shows `VERSION 2`. Keep the checkout, worktrees, state folder, versions folder, and `TMPDIR` on ext4.
   Run `conveyor.sh doctor` and confirm there are no `9p` or `drvfs` mount warnings, and review its `bwrap`, `/dev/shm`,
   optional `gcc` and `libjq.so.1`, Chromium, and `tmux` lines.
2. Check with `systemd=true` on. Set `systemd=true` under `[boot]` in `/etc/wsl.conf` and restart WSL with
   `wsl --shutdown`. Run `conveyor.sh install-service`, `conveyor.sh board`, and (when terminal mode is not `off`)
   `dashboard_term_service.sh install`. Confirm the user services install and start, and `conveyor.sh doctor` passes.
3. Check with `systemd=true` off. Set `systemd=false` under `[boot]` in `/etc/wsl.conf` and restart WSL with
   `wsl --shutdown` (confirm no `systemd --user` manager answers). Run `conveyor.sh install-service`,
   `conveyor.sh board`, and (when terminal mode is not `off`) `dashboard_term_service.sh install`. Confirm no service is
   stopped and no unit file is written. Confirm `install-service` prints `conveyor machine` (not `serve`), the resolved
   Board command with the project's main checkout, and `dashboard_term_service.sh run` when terminal mode is enabled.
   Run the printed commands in separate terminals and confirm Conveyor, the Board, and (when enabled) `/terminal` work.
4. Check `noLoginHere` on from a Windows browser. Leave **No login on this device** (`noLoginHere`) on and open
   `https://localhost:<port>/` from a Windows browser. Confirm it opens without a password over `localhost`. Confirm a
   request with a non-loopback `Host` header or a spoofed forwarding header (`X-Forwarded-For`) does not bypass login.
5. Check `noLoginHere` off with MFA from a Windows browser. Turn **No login on this device** off and enable
   authenticator app MFA for an admin account. Open `https://localhost:<port>/` from a Windows browser, confirm the
   login page appears, sign in with the admin username and password, confirm a wrong code is rejected, and confirm a
   valid authenticator or recovery code signs in. When terminal mode is `admin-mfa`, also unlock `/terminal` with the
   enrolled admin session and authenticator code on the enrolled HTTPS origin.
6. Check disabled interop. Set `enabled=false` under `[interop]` in `/etc/wsl.conf` (or confirm
   `/proc/sys/fs/binfmt_misc/WSLInterop` reads `disabled`) and restart WSL with `wsl --shutdown`. Run
   `conveyor.sh board --open`. Confirm WSL2 is still detected (through `/proc/sys/fs/binfmt_misc/WSLInterop` when the
   file exists, or `/proc/version` when it does not), `cmd.exe` is skipped when
   `WSLInterop` reads `disabled` (or is absent from `PATH`), `wslview` and `xdg-open` are tried in order without
   hanging or interop errors, and `conveyor: could not open the browser automatically; open <url>` prints when no
   opener succeeds.
7. Check disabled localhost forwarding. Set `localhostForwarding=false` under `[wsl2]` in `%USERPROFILE%\.wslconfig`
   and restart WSL with `wsl --shutdown`. Confirm the Board still serves inside WSL2 and `conveyor.sh board --open`
   still verifies the certificate on `https://localhost:<port>/`, while the Windows browser cannot reach
   `https://localhost:<port>/`. Restore `localhostForwarding=true` (the default), restart WSL with `wsl --shutdown`,
   and confirm the Windows browser reaches the Board again.

## Install

To install from a terminal without Claude Code, run `sh install.sh` from this repository (optional `--repo <url>`
and `--ref <tag|branch|sha>`). It downloads into a private temporary directory, runs `requires.sh` for core tools
(noting macOS `flock` and GNU tools), installs a verified read-only engine checkout under
`${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/<commit>`, updates the per-user default pointer, and installs
the `conveyor` launcher to `~/.local/bin/conveyor`. If `~/.local/bin` is not on your `PATH`, it prints the `export`
line to add. Later machine-wide updates atomically refresh a regular-file `~/.local/bin/conveyor` launcher, and leave
symlinked (Homebrew) or absent launchers unchanged ([Machine-wide updates](configuration.md#machine-wide-updates)).
The plugin files (`.claude-plugin/`, `hooks/`, `commands/`) stay intact inside the installed tree, so
Claude Code plugin activation stays optional. An existing pinned project and any running loop stay on their pinned
commit until you move them.

To install with Homebrew, run `brew tap pushprove-max/conveyor-belt https://github.com/pushprove-max/conveyor-belt`,
then `brew install --HEAD pushprove-max/conveyor-belt/conveyor`. The formula installs only the `conveyor` launcher
under Homebrew's prefix and keeps no engine checkout there. On first run, when no per-user default pointer exists
yet, the launcher runs `install.sh --no-launcher` from a temporary clone (outside Homebrew's sandbox, using your
current `XDG_DATA_HOME`) to bootstrap your first engine into
`${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/<commit>`. You can pass `--no-launcher` when running
`install.sh` directly to leave launcher management to Homebrew.

### Optional Claude Code plugin

If you use Claude Code, you can also add the plugin for the `/pulse` side pane, slash commands and session hooks.
Add it with `/plugin marketplace add pushprove-max/conveyor-belt`, then
`/plugin install conveyor-belt@conveyor-belt`. This installs the newest release, not what is on `main`. To get a new
release at once, run `/plugin marketplace update conveyor-belt`.

Setup turns on auto-update for the `conveyor-belt` marketplace, so Claude Code gets each new release. It writes
`extraKnownMarketplaces.conveyor-belt.autoUpdate: true` in `~/.claude/settings.json` (or `settings.json` in
`$CLAUDE_CONFIG_DIR`), with the marketplace's `source`. When that file is a link, setup writes the file that the link
points to. Setup writes the key only when it is not there, and it does not change a value that you set. Each time
Conveyor installs a new version on this machine, it does the same. Setup shows one of these lines:

- `Auto-update for the conveyor-belt marketplace: on (written to <file>)`
- `Auto-update for the conveyor-belt marketplace: already set by you`
- `Auto-update for the conveyor-belt marketplace: skipped: Claude Code is not installed`
- `Auto-update for the conveyor-belt marketplace: not written: no marketplace named conveyor-belt`. You added the
  marketplace with a different name, or from a local folder. To get a new release, run
  `/plugin marketplace update <name>`.

The `/plugin` toggle cannot turn this setting off. To turn auto-update off, change
`extraKnownMarketplaces.conveyor-belt.autoUpdate` to `false` in your settings file. If you remove the key, the next
setup or new version writes it again. `conveyor.sh doctor` shows whether auto-update is on and the file it read, or
reports the check as skipped when Claude Code or the `conveyor-belt` marketplace is absent.

The plugin does nothing in a project until setup runs there (`conveyor setup`, or `/conveyor-belt:setup` inside Claude
Code). A project with no
`.conveyor/project.json` keeps its Bash, Edit, Write and AskUserQuestion calls as they were. In a project whose
pinned commit is not installed on this machine, the guards are off, and each session shows one line that says so
until setup installs the commit. When the plugin has a guard that the pinned commit does not have, that guard does
not run, the other guards still run, and no line shows. A project that follows releases or `main` installs its engine again
([Following releases or main](#following-releases-or-main-or-pinning-a-commit)).

Setup installs the newest release of the engine, and the loop runs from it. You do not clone the repository for
the loop. The shell commands in these pages are that release's `conveyor/conveyor.sh`, in
`~/.local/share/conveyor/versions/<commit>` (under `$XDG_DATA_HOME` when that is set), run in your project's checkout.
`conveyor.sh doctor` names the commit.

## The host file

The host file, `~/.config/conveyor/host.json`, holds this machine's settings
([Configuration](configuration.md#the-host-file)). Setup writes it and adds your project to it. Change it only to
set one of these keys:

By default, Conveyor and the Board run on one machine. The host file that setup writes holds only `records`, and the
Board reads every project on this machine. To read the belt from a separate build machine instead, set `host`, `ssh`
and `main` in the host file on the Board's machine.

- `terms`: the terms file. It is optional ([Privacy](configuration.md#privacy)).
- `host`: the name of the build machine, for the Board to show. A `host` that is this machine's name means one
  machine.
- `ssh`: the target the Board reads the build machine through. With no `ssh`, the Board reads this machine.
- `main`: the folder of the Conveyor checkout on the build machine ([The Board](board.md#install-the-board)).
- `records`: each project the loop serves. A record's `ledger` is that project's decision ledger. The Board shows its
  open decisions and answers them. A record's `lanes` are the folders of its lanes, which `conveyor.sh lane ... create`
  writes.
- `dayUsd`: the all-projects daily dollar limit, in whole dollars, for every project of the host file together. When
  today's spend of all of them is 90% or more of it, no project starts a new card, and cards that run go on to the
  end. Health shows the state `paused by all-projects daily limit` and the spend. A project's own `dayusd` limit also
  applies. Set it with `conveyor.sh machine daylimit` ([Commands](commands.md)). 0 or no key means off.
- `prices`: your model prices, added models and aliases, for every project
  ([Configuration](configuration.md#model-prices-for-the-machine)).
- `claudeProxy` and `codexProxy`: the route of Claude's and Codex's sessions, and when they use it
  ([Configuration](configuration.md#the-control-record)). Setup writes them when it finds a second route (below).

## Setup

Run `conveyor setup` in your project's checkout (or `/conveyor-belt:setup` inside the optional Claude Code plugin).
Set up the first project on a machine with `conveyor setup` so the host file and the Board are ready. After that, a
Board admin can add existing projects or create new ones on the Board with **Add project**
([Add a project](board.md#add-a-project)), or from a shell with `conveyor.sh project add` and
`conveyor.sh project create` ([Commands](commands.md)).
When the machine's service or the Board runs an older Conveyor commit than the new project's target commit, `project add`
and `project create` check compatibility before changing the project. A compatible older machine service can start the
new project's loop on the target commit, so setup continues without restarting the service. If the target version is not
installed on the machine yet, setup installs it and keeps the running service and Board as they are. An older Board also
passes when it can read the project's records.

You must update by hand in these cases:

- The running service cannot start a loop on another commit, or cannot read the project's pack. For example, the project
  uses an issue tracker that the service's commit does not know.
- The service runs from a checkout that does not have the target commit in its history. Stop it before you update.
- The running Board cannot read the project's records.

Setup then stops with one reason. The reason tells you to run `conveyor.sh install-service` or `conveyor.sh board` in the
checkout of a project that the machine already serves. For an installed service or Board, you can also use **Update
Conveyor** on the Board. If the folder of the target version was changed after its installation, the reason names the
folder. Move it away and try again: setup installs the version again.

`project add`, `project create` and `project retry` run on the machine's default version when you start them from an older
installed version, as a Board that was not updated yet does. A Board on a version from before this rule still makes its
own older check. Update that Board once.

On an interactive terminal, bare `conveyor setup` prompts for each unanswered value without making model calls. Sign
in to GitHub or an AI CLI with `conveyor login <claude|codex|opencode|agy|gh> [--account <name>]`. To run only the
Board with no AI CLI signed in, pass `--board-only`. To start and open the Board, run `conveyor board --open`. It
asks three things first:

- who approves a change that customers or staff will see,
- the path prefixes of product code,
- the command that runs a change's tests.

When the project has a test file and the pack sets no Card Spine, setup then asks "Run a short list of core tests on
each card (the Card Spine), and every test at a release?" (yes, no or later). On yes, it proposes a first list for
you to confirm or edit ([Setup's Spine question](configuration.md#setups-spine-question)).

Setup does not file a test-speed survey unless you ask for one. Run `/conveyor-belt:setup --survey` to get the
question "Run a first test-speed survey now?", or `setup --survey yes` from a shell. Yes files one test-speed survey
issue. Its card measures every test file alone and names the slow ones (The first survey, in
[conveyor/README.md](../conveyor/README.md)). The pack, the project's settings file `.conveyor/project.json`, keeps
the answer (`test.firstSurvey`). Without `--survey`, setup files no survey. It keeps an answer that the pack already
has, and saves no when the pack has none.

Setup also asks "Turn off Claude Code's prompt suggestions and away summaries, and cap skill descriptions at 400
characters, in your Claude settings on this machine?". The
answer is for this machine, not for one project. With yes (`setup --lean-settings yes`), setup adds these settings to
your Claude Code settings file, `~/.claude/settings.json` (or `settings.json` in `$CLAUDE_CONFIG_DIR`):

- `env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION` set to `"false"`: Claude Code does not suggest your next prompt. Each
  suggestion sends the whole conversation again.
- `env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY` set to `"0"`: Claude Code does not write a summary of a session when you come
  back to it.
- `skillListingMaxDescChars` set to `400`: each skill's description in the list of skills that a session gets has
  400 characters or fewer, so each request is smaller.

Setup adds a setting only when your file does not have it, and it does not change a value that you set. Before it
changes the file, it copies the file to `settings.json.conveyor-<UTC time>.bak`. If a copy with that name is there,
setup keeps it and uses `settings.json.conveyor-<UTC time>.<n>.bak`. When the file is not valid JSON,
setup does not change it and shows `Claude settings not changed: <path> is not valid JSON`. Card sessions do not read
this file: the settings change only your own Claude Code sessions.

After you answer yes, each time Conveyor installs a new version on this machine, it adds each of these settings that
it did not add before. After you answer no, or when you did not answer, it adds none. It does not add a setting
again after you remove it. To undo them, run `conveyor.sh setup --lean-settings no` in your project's checkout.
Given alone, `--lean-settings` changes only these settings. It removes each setting that still has the value that
Conveyor wrote (and if an older record named `serena:web_dashboard`, sets Serena's `web_dashboard` line back to `true`
while it is still `false`). An update adds the
Claude Code settings to the `settings.json` of the `CLAUDE_CONFIG_DIR` that is set when it runs, so each Claude Code
folder that you use gets them. The undo removes them from each Claude settings file that Conveyor changed. When
you point a settings link at another file, the undo uses the file that Conveyor changed. A setting that you changed stays as it is. When you put a link in place of
a file that Conveyor changed, Conveyor cannot know which file it changed. The updates and the undo then change no
file and show the record, the file name and the file the link goes to. Conveyor keeps the record in
`conveyor/lean-settings.json` under `$XDG_DATA_HOME` (by default `~/.local/share`). It keeps the settings that it added
in other Claude Code folders in `conveyor/lean-profiles.json` beside it. When the record does not have `"v": 2` and
its `added` list names a setting, a version of Conveyor from before the record had `v` saved it, and Conveyor cannot
know which files it changed. The updates and the undo then change no file and show the record and the file name. To undo the settings
in that case, remove only the settings that still hold the value Conveyor wrote (above) from the files Conveyor
changed: the ones in `added`, and each file's list in `conveyor/lean-profiles.json` if it is there. A setting that
you changed since then stays. Keep your other changes in that file.
Then remove `conveyor/lean-settings.json`, and `conveyor/lean-profiles.json` if it is there. When `added` is empty,
Conveyor still reads `conveyor/lean-profiles.json` if it is there, so an undo still removes the settings listed
there and updates keep them recorded for those folders. Only when `added` is empty and `conveyor/lean-profiles.json`
is absent or empty do the updates and the undo work as they do for a new record. `conveyor.sh
doctor` shows your answer, and each setting as `set`, `set by the user` or `missing`.

Setup also asks "Let Claude Code's auto mode run Conveyor's commands (conveyor.sh, foreman.sh, shim.sh) without
blocking them, in your Claude settings on this machine?". This answer is for this machine, not for one project. Setup
asks it when `conveyor/auto-allow.json` under `$XDG_DATA_HOME` (by default `~/.local/share`) is not there. With yes
(`setup --auto-allow yes`), setup adds one allow sentence to `autoMode.allow` in `~/.claude/settings.json` (or
`settings.json` in `$CLAUDE_CONFIG_DIR`). The sentence starts with `Conveyor commands (conveyor-belt plugin):` and
allows `conveyor.sh`, `foreman.sh` (including `foreman.sh ask <project> ...`), and the plugin's `shim.sh` with any
subcommand, in any project or worktree, locally or over ssh to the build host, with env-var prefixes.

When `autoMode.allow` is absent or empty, setup sets it to `["$defaults", <sentence>]`. Otherwise it removes entries
that start with `Conveyor commands (conveyor-belt plugin):` and appends the current sentence. Setup keeps all other
entries and keys in the file. Before it changes the file, it copies the file to
`settings.json.conveyor-<UTC time>.bak`. When the file is not valid JSON, setup does not change it and shows
`Claude settings not changed: <path> is not valid JSON`. Card sessions do not read this file.

After you answer yes, each time Conveyor installs a new version on this machine, it replaces any older entry that
starts with the marker with the new sentence. It never adds a second entry. To undo this, run
`conveyor.sh setup --auto-allow no` in your project's checkout. Given alone, `--auto-allow` changes only this setting.
It removes each entry that starts with the marker. When only `"$defaults"` or nothing remains, it removes
`autoMode.allow` (and removes `autoMode` if it is empty). Conveyor saves the answer, the resolved settings path, and
the UTC time in `conveyor/auto-allow.json`. `conveyor.sh doctor` shows your answer and whether the sentence is in the
file now.

Setup also reads the names of your project's tracked files and your test command, to find how your test files are
named ([How test files are found](configuration.md#how-test-files-are-found)). It also reads the config of your test
runner in the root of the main checkout:

- the globs in your test command, and in the `package.json` script that it runs, for example `npm test`
- Jest's `testMatch`, in `package.json` or a `jest.config` file
- Vitest's `include`, in a `vitest.config` or `vite.config` file (not the `include` of its `coverage` block)
- pytest's `testpaths` and `python_files`, in `pytest.ini` or in the `[tool.pytest.ini_options]` table of
  `pyproject.toml`
- `*_test.go`, when the project has Go test files.

Setup uses each of these patterns that matches a tracked file. A Jest or Vitest pattern with `[...]`, `?(...)` or
`!` has no form in `tests.patterns`, so setup does not use it. When no pattern of the runner's config matches a file,
setup uses the default patterns. Then it adds patterns for files that look like tests and that those patterns miss.

Setup shows each pattern that it found, how many tracked files it matches, and where setup found it. Then it asks if
it can write them in the pack as `tests.patterns` (`--test-patterns yes|no`). With `no`, setup does not write `tests.patterns`.
When your pack has no `tests.patterns`, setup does not ask when it found no pattern of your runner's config and the
default patterns miss no file that looks like a test. When your pack already sets `tests.patterns`, setup asks only if
those patterns match no tracked file or miss a test file that your test command runs. It keeps each existing pattern
that matches a tracked file, adds patterns it finds for the missed files, and names any pattern with no tracked file
that it would remove.

Setup also finds the test runner that your test command starts. For `npm test` and the other package scripts, it
reads the script in `package.json`. For node --test, vitest, jest, mocha, pytest and rspec, it asks if it can set
`test.fileCommand` to your test command. A card runs each of its test files alone with that command, the file's path
at its end ([Which tests a card runs](configuration.md#which-tests-a-card-runs)). If the command already names its test
files, for example `node --test checks/*.js`, setup does not ask. Go test and cargo test take packages and test
targets, not test files, so setup does not ask for them. The answer is `--file-command yes|no`. If your pack already
sets `test.fileCommand`, setup does not ask.

In `.conveyor/project.json`, list the [Card Spine](configuration.md#the-card-spine) tests in `test.cardSpine`.
List up to 100 shared files they load in `test.spineHelpers`. Give each path from the repository root.
`tests reset` keeps both lists of files. A helper needs no entry in `pipelineFiles` for this protection.

Setup also tells you when the project has no `.conveyor/test-machine.sh`. That bash script installs what your suite
needs on a bare Linux box. Conveyor runs it on the machine that runs a release's suite, when you set that machine to an
ssh box or a Namespace devbox ([Where the suite runs](releases.md#where-the-suite-runs)). It runs as the box's user, which
can use `sudo`. Setup does not run it. Conveyor runs it on the box again only when the script changes. Answer
`--test-machine yes` to have setup write one from your pack's test commands. It holds a `# needs: <tool> [<version>]`
line for each tool that your test commands start with (not `bash`, `sh`, `jq` or `git`, which a box has), which
`conveyor.sh suite-machine check` reads, and no install commands:
your project must add those, and commit the script. `--test-machine no` writes nothing and says nothing. Setup never changes a script that is there.

Setup then offers to make the test map ([The test map](configuration.md#the-test-map)). The map tells which test
files cover which source files, so a card runs only the tests that cover its change. To make it, setup runs your
whole suite once with the coverage tool of your language: V8 coverage for Node, coverage.py for Python,
`go test -coverprofile` for Go, `cargo llvm-cov` for Rust, or SimpleCov for Ruby. Before the run, setup names the
tool and the time of your last whole-suite run, if it knows it. The answer is `--test-map yes|no`. Yes runs the
suite and writes `.conveyor/test-map.json`, then shows how many source files and test files it mapped and how long
the run took. No sets `test.map` to `off` in the pack, and setup does not ask again. If your language has no tool in
this list, or if the tool is not installed, setup tells you and does not ask. Your cards then find their tests by
name.

From the same runner, setup finds how to read the times of each test file from the runner's own report. It does not
ask. When the test command already writes a report that Conveyor can read, for example `pytest --junitxml=report.xml`
or `go test -json ./...`, setup writes `test.report` in the pack with the report's `format` and `path`. Conveyor then
records each test file's clock seconds after each card test run. When the command writes no report, for example
`npm test` that runs `node --test`, jest, mocha or go test, setup has Conveyor ask the runner for one at each card
test run and each full test suite run, and your test command stays as it is. cargo test needs no report: its usual output gives the times. When
Conveyor cannot ask for a report, for example for jest followed by another command, setup writes the runner and the
report option that would give one (`option`). The Board's Health shows "Test times: Not recorded" with the **Record test
times** action when the engine supplies a plan (or with that option when no plan is supplied). Add the option to your test command and run setup
again. For a runner that setup does not know, set `test.report` yourself, for example
`{"runner": "make test", "format": "junit", "path": "reports"}` for JUnit XML files in the folder `reports`. The
section "Test file times" in `conveyor/README.md` lists each runner, its report option and its format.

Each time it runs, setup also asks if you want a fast lane and a research lane ([Lanes](lanes.md)). On yes, it makes
the lane, or keeps the lane that is already there.

Only a package new to the project needs your approval. A session can install packages in the project manifest,
install or update global tools, install code from the checkout and update `pip` itself. This also applies over SSH.
For example, `pnpm install -F web` selects a workspace. Only `left-pad` needs approval in
`pnpm -F web install left-pad` if the manifest omits it.
Outside a virtual environment, `pip install requests` still needs your approval if the manifest omits `requests`.
The guard names the package that needs approval.

Each card works in a worktree of its own, and a new worktree has no installed dependencies. Setup looks in your
checkout for the dependency folders that git ignores, such as `node_modules` (also in each package of a workspace),
`.venv`, `venv`, `vendor`, `target`, `.gradle` and `Pods`. It shows the list and asks if each card's worktree links
them from your checkout (`--link yes` or `--link no`). On yes, it writes the list as the pack's `linkFromMain`. A
link is not safe when a card can change a lockfile, because the card's tests then run on your checkout's packages.
The question names the lockfiles it finds. In that case, give the install command instead, for example
`--worktree-setup "npm ci"`. Setup writes it as the pack's `worktree.setup`, and each card's worktree runs it before
the build and the tests. Setup asks again on each run until the pack has `linkFromMain` or `worktree.setup`. It never
changes them after that, so your own edits stay.

For a project with no pack, setup reads your files and proposes the first answers. It shows where it found each one,
and you confirm or change it:

- The test command: the `test` script in `package.json`, `cargo test` for `Cargo.toml`, `go test ./...` for `go.mod`,
  or `pytest` when its settings or its tests are there. When two fit, setup names both and picks none.
- The product paths: the top folders with code that git tracks, without the test, docs and hidden folders.
- **No tests yet**: answer **yes** when your project has no tests. Setup then asks for no test command and no product
  paths. In a shell the flag is `--no-tests`.

When the pack has no `ruleFiles` and git tracks a `CLAUDE.md` or an `AGENTS.md` at the top of your project, setup asks
if it should give the files to each card (`--rule-files yes` or `--rule-files no`). On yes, it writes them in the pack's
[`ruleFiles`](configuration.md#the-pack), and each card then uses tokens to read them. When the files are over
the `ruleFiles` size limit, the question says so and starts at no. Setup refuses a yes until the files fit.

When the pack has no `lint` field and none of the ready entries below fits, setup asks for your project's own lint
command and the files it reads ([Lint](configuration.md#lint)). It proposes the `lint` script in `package.json`, or
`cargo clippy` for `Cargo.toml`. The answer is `--lint <command>` with `--lint-files <pathspec>`, one for each git
pathspec, or `--lint no` for no lint. Setup tries the command once, as `conveyor.sh doctor` does, and shows the result:

- `ok` or `findings: <n>`: setup writes the command in the pack's `lint.commands`.
- `missing: <tool>`: the tool is not installed. Setup writes nothing. Install the tool, then run setup again.
- `error: <first line>`: the command ends in a way that Conveyor cannot read. Setup writes nothing. Write a wrapper
  script for it. The script ends 0 with no finding, 1 to 125 with finding lines (`<path>:<line>: <text>`), or 127 with
  the first line `lint: missing <tool>`. Then give the script to setup as `--lint`.
- `empty`: no tracked file matches `--lint-files`. Setup writes nothing.

When the pack already has the command, setup does not try it again or write it again.

When the pack has no `lint` field, setup also offers a ready entry for each of these tools whose config file your
checkout tracks at its top:

- shellcheck, for `.shellcheckrc`: on `*.sh` files.
- ruff, for `ruff.toml`, `.ruff.toml`, or a `pyproject.toml` with a `[tool.ruff]` table: on `*.py` files.
- ESLint, for `eslint.config.js` (or `.mjs`, `.cjs`, `.ts`, `.mts`, `.cts`): on `*.js`, `*.mjs` and `*.cjs` files.

The question names each tool with its config files. The answer is `--lint-ready yes` or `--lint-ready no`. When your
project has none of these config files, setup does not ask. On yes, setup writes each entry in the pack's
`lint.commands`:

- The entry only reads the files. ruff runs with `--no-fix` and `--force-exclude`. ESLint runs with no `--fix`, with
  `--max-warnings 0`, and gives no finding for a file that its config ignores.
- When the tool is not installed, the entry's first line is `lint: missing <tool>`, so the check is skipped.
- The entry adds no rule. Your linter's config sets the rules. Setup does not change the config, and reads no rule from
  it: it only looks in `pyproject.toml` for a `[tool.ruff]` table. Setup shows the rules that measure complexity, in
  one line: for ruff `C901` and `PLR0915`, and for ESLint `complexity`, `max-lines-per-function` and `max-depth`. To
  check them, turn them on in your linter's config.
- The tool's config files are the entry's `triggers`.

Setup puts each tool's own config files in the pack's `lint.policy`, so that a card that changes one stops for your
yes. Setup adds nothing to `pipelineFiles`. A `pyproject.toml` also holds settings that are not lint settings, so
when it holds ruff's config, setup asks before it puts the file in `lint.policy` (`--lint-shared yes` or
`--lint-shared no`).

When your project has files of a language with no ready entry, such as Go or Rust, and no lint command in the pack
reads them, setup says what checks them. When a size entry in the pack's `lint.commands` reads them, only file length
is measured. When no size entry reads them, nothing checks them. To check more, give your own command as `--lint`.

When the pack has no `lint` field, setup also asks if you want a limit on the length of files, and which folders to
leave out. The answer is `--size <lines>` (the most lines a file may have) or `--size no`. With a limit, give
`--size-files <pathspec>` for the files it reads, one for each pathspec, and `--size-skip <folder>` for each folder to
leave out, such as `vendor`. On a limit, setup writes:

- A size entry in the pack's `lint.commands` ([The size entry](configuration.md#the-size-entry)). Each folder to leave
  out is an `:(exclude)<folder>/*` pathspec of the entry, so no file under it is read.
- The exempt file `.conveyor/size-exempt.txt`. It names each file that the entry reads and that is over the limit now,
  so the limit stops only what grows past it. A file in a folder that you left out is not named. A line that the file
  already has stays. At the end of the run that writes the entry, setup also names the pack and the exempt file, when
  the entry reads them and they are over the limit by then. Setup commits the file with the pack, when you say yes to committing it.
- The exempt file in the pack's `lint.policy`, so that a card that changes it stops for your yes.

When the pack already has a size entry, setup writes no new entry and leaves existing names in the exempt file alone. If
a later run creates `.conveyor/test-machine.sh` and an entry with `.conveyor/size-exempt.txt` finds it over the limit,
setup adds `.conveyor/test-machine.sh` to `.conveyor/size-exempt.txt`. If that line puts `.conveyor/size-exempt.txt`
over the limit when it was within the limit before, setup adds `.conveyor/size-exempt.txt` too.

Setup asks these questions again on each run until the pack has a `lint` field.

For Antigravity and OpenCode, set a second route by hand. By default, if the CLI cannot sign in before work starts,
Conveyor tries the call once more on that route.

- For direct API access, put the key on the first line of `~/.config/conveyor/keys/antigravity.key` or
  `~/.config/conveyor/keys/opencode.key`. You must own the file. Set its mode to `600` with `chmod`.
  Conveyor sets `modelProvider` to `gemini` and supplies `GEMINI_API_KEY` for the Antigravity retry.
  For OpenCode, use a key for the provider in the model name. Conveyor supplies it through `OPENCODE_API_KEY`.
- For a proxy, add the entry for your CLI to `~/.config/conveyor/host.json`. The proxy must accept requests
  for Gemini or for the selected OpenCode provider. A proxy takes precedence over the direct key file.
  If it needs a key, add `keyFile` with the path of its own mode 600 file inside the proxy entry.

```json
{
  "antigravityProxy": {"kind": "proxy", "baseUrl": "http://localhost:4141"},
  "opencodeProxy": {"kind": "proxy", "baseUrl": "http://localhost:4242"}
}
```

To use the proxy from the first call, add `"roles": {"builder": "proxy", "reviewer": "proxy"}` inside the
CLI's proxy entry. Set a role to `subscription` to use only the login. If you omit a role, it uses `fallback`.

For Claude and Codex, setup looks for a second route for the CLI of each role, the builder and the reviewer, when that CLI has no route
in the host file. Before you have a pack, setup uses the first [model in force](configuration.md#models) for each role.
For Codex, it looks only when Codex is installed. A second route is one of these:

- A local API proxy. This is a proxy that listens on this machine, for example on port 4141. For Claude, it must
  answer the Anthropic Messages API. For Codex, it must answer the OpenAI Responses API. Setup looks at each proxy
  that it finds.
- The provider's own API with your own key: for Claude, the Anthropic API with `ANTHROPIC_API_KEY`; for Codex, the
  OpenAI API with `OPENAI_API_KEY`. Setup finds the key in the `env` of Claude Code's settings file
  (`~/.claude/settings.json`), in the environment that setup runs in, or in the key file that you give it.

You need an API key only to pay through an API and not with your login. When setup finds no key for a CLI, it takes
`none` for `--claude-key` or `--codex-key` and prints that it did. To use a key, give `settings` or the path of a key
file (below).

For a new project, setup does this for both CLIs, also for one that you do not have. If you name a key for a CLI that
runs neither role, or that already has a route through a proxy or an API, setup says that it does not use the key.
Setup keeps such a route. If a role on that CLI takes the fallback and you give only `--fallback-route`, setup says that
it does not use the answer, because the route stays.

With `none`, a CLI whose own login works gets the route `subscription`. Setup does not ask about its route, and makes no
call through a local proxy. To use
a local proxy with it, give `--builder-route` or `--reviewer-route`, or the proxy's base URL. When the login fails and
there is no key and no proxy, setup names the CLI and writes no route for it. When a CLI already has the route
`subscription` and you name a key, setup checks its routes again and asks which one to use.

In a script, setup waits for the early answers, including `--fast-lane` and `--research-lane`, before it asks
about routes or makes a model call to check them.
Setup checks each route with one real call before it offers it: the CLI's own login, each proxy through the CLI, and
the API with your key. It shows each route that it checked. A route that fails is shown with the reason, and is not
offered. Each role is offered only the routes of its own CLI. When a role has more than its CLI's own login, setup
asks which route it uses, the builder (`--builder-route`) and the reviewer (`--reviewer-route`):

- `fallback`: the role's sessions run on the CLI's own login first. If that login fails before work starts,
  Conveyor runs the step again at once on the second route. It also retries a Codex build, fix or review if
  Codex loses its sign-in during the work. When a CLI has both a proxy and the API, setup also
  asks which of the two is the second route (`--fallback-route proxy` or `--fallback-route api`).
  If the route that you name does not work, setup stops and names the one that does. One answer counts for both CLIs:
  when only the other CLI can take it, setup uses the route that works for this one and says so.
  A CLI has one second route for both roles. When both roles run on the same CLI and the other role uses `proxy` or
  `api`, name that same route here, or give no answer. Setup stops when you name the other one. When no role takes the
  fallback, setup says that it does not use this answer.
- `proxy`: the role's sessions always run through the proxy. When more than one proxy works for the CLI, setup asks
  which one (`--claude-proxy`, `--codex-proxy`, with the proxy's base URL as setup shows it).
- `api`: the role's sessions always run on the provider's API with your key.
- `subscription`: the role's sessions run on the CLI's own login only.

`--claude-key` and `--codex-key` say where the API key is kept. Setup asks for this only when it finds the key in your
shell's environment alone, because the machine's service cannot read it there. The answers are `none` and:

- `settings`: in the `env` of Claude Code's settings file, `~/.claude/settings.json`.
- The path of a key file. The file holds the key as its first line. It must be yours, and only you may read or
  write it (mode 600). Setup refuses a file with a looser mode. Setup also refuses a key file when the `env` of
  `~/.claude/settings.json` holds another key in the same variable, as sessions read the settings first: remove the
  key there, or answer `settings`. `/conveyor-belt:setup` can make the file for you: it
  asks for the key and writes it.

For a CLI that takes a proxy, setup asks where the proxy's key is kept (`--claude-proxy-key`, `--codex-proxy-key`),
when setup found that key only in your shell's environment. The answer is `settings` (the `CLAUDE_PROXY_KEY` or
`CODEX_PROXY_KEY` in the `env` of `~/.claude/settings.json`) or the path of a key file, as for the API key. Setup
checks the proxy with the key from there.

A proxy that needs no key works with no key set. Its sessions and checks send it a stand-in key, not the CLI's own
login.

Do not keep a key only in your shell's environment. The machine's service starts with a bare environment, so its
cards do not get a key from there.

Setup then writes the route of each CLI in the host file: `claudeProxy` for Claude, and `codexProxy` for Codex. Its
`kind` is `subscription`, `proxy` or `api` ([Configuration](configuration.md#the-control-record)). A `proxy` route
has the proxy's base URL, the name of the variable that holds the proxy's key (`CLAUDE_PROXY_KEY` or
`CODEX_PROXY_KEY`) and, when you gave one, the key file's path. An `api` route has the API's base URL, the name of the key's variable and, when you gave one, the
key file's path. Setup never writes a key. Setup does not ask again for a CLI whose route is in the host file.
Conveyor gives `codexProxy` to each Codex session as Codex's own provider settings, and does not change Codex's
`config.toml`.

`conveyor.sh doctor` shows each role's route, and checks it as the machine's service runs it: it reads the key from
the places that the service reads, not from your shell. For Claude and Codex, it then makes one real call on each part
of the route that the role uses: the CLI's own login, the proxy through the CLI, or the API with the key. For
Antigravity, it reports the route (direct, its own login, the `GOOGLE_GEMINI_BASE_URL` environment variable, the Gemini
API, or a proxy) and checks that the service can read any required key, with no call.

Then setup writes the pack, sets the project to follow the plugin's releases, installs the newest release, adds the
project to the host file (unless the host file names a remote build machine), adds `/conveyor/state/` to
`.git/info/exclude` so that git does not list the state folder,
creates the labels the pack names and runs `conveyor.sh doctor`. Conveyor keeps the engine code cache and the Board's
files in a per-project folder under `${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/projects/`, outside the checkout, so
`conveyor/state/` holds only records. When a project has an ESLint flat config (`eslint.config.js`, `.mjs`, `.cjs`,
`.ts`, `.mts` or `.cts`) that does not leave out `conveyor/state/**`, setup and `conveyor.sh doctor` print a `note:`
line with `{ ignores: ['conveyor/state/**'] }` to add to it. When the pack, `.conveyor/project.json`, is not
committed or setup changed it, setup shows you the change and asks "Commit the Conveyor pack (.conveyor/project.json)
on <default branch> now?". On yes, it commits only that file, and the exempt file of a size entry, on your default branch, in your main checkout, and
pushes it when the Rules tab's **Push on landing** rule is On. Your other changes stay as they are. On no, the
pack stays on this machine: cards read the pack from the default branch, so they do not get it until you commit it.
When your checkout is on another branch, or the pack has a conflict, setup says so and does not ask. The Foreman asks
the same question when it finds the pack not committed. `doctor` prints one `ok:` line for each thing in place. It prints a
`missing:` line, with its fix, for each thing that is not. It prints a `warning:` line for a non-blocking problem
(with a fix when there is one), a `not checked:` line for a check it could not run (for example, the host file when
`jq` is not on `PATH`, or the Board without `curl`), and a `note:` line for optional status or unused settings. You
can run `setup` again: it changes only what is not there yet.

Setup also turns on Git settings that make Git faster in your main checkout and in each card's worktree. It writes
them only in the main checkout's own Git config, never in `~/.gitconfig`. It does not change a key that this config
already sets. It sets `core.commitGraph`, `gc.writeCommitGraph`, `fetch.writeCommitGraph` and `core.preloadIndex` to
`true`. It sets `core.untrackedCache` to `true` only when Git's own test of your file system passes. This test takes
some seconds. Then setup writes Git's commit-graph, which all the worktrees use. When you set `core.commitGraph` to
`false`, setup writes no commit-graph. When Git cannot write it, setup shows a warning and continues.
`conveyor.sh doctor` shows a `warning:` line, with the command that fixes it, when `core.commitGraph` is not `true` or
the repository has no commit-graph.

Setup and `doctor` also check the root of your main checkout for the two files that give Conveyor's sessions your
project's context. When you run setup from a linked worktree, that is the main checkout, not the worktree.
`conveyor.sh setup` only reports a missing file. `/conveyor-belt:setup` writes it in the main checkout when you say
yes (below). `CLAUDE.md` is read by the Foreman and the lanes. The builder and the fixer do not read it: they read
the card rules: Conveyor's core rules, and your `.conveyor/card-rules.md` when you have one. When the pack's `ruleFiles`
name `CLAUDE.md` or `AGENTS.md`, each card reads that file too. `AGENTS.md` is read by the Codex reviewer. Each one gets an `ok:` line when it is there and a `missing:` line when it is not. A missing one
does not stop Conveyor, but its sessions then know your project only from the card rules. For each missing one,
`/conveyor-belt:setup` asks if it should write an optimized one. On yes, it writes the file from your project: what
the project is, its layout, its languages, how its tests run, its conventions and where its other docs are. It keeps
only what a session cannot learn from the code, and `AGENTS.md` points to `CLAUDE.md` instead of repeating it. It
shows you the files it wrote and asks if you want to commit them. On yes, setup commits only those files if the
main checkout is on the default branch. On no, it leaves them uncommitted. If you decline to write a file, setup
skips it. Setup never changes a `CLAUDE.md` or an `AGENTS.md` that is already there. Under Conveyor's core card rules,
a card changes `CLAUDE.md`, `AGENTS.md`, or a file they link only to correct text that its change made wrong, or where
the issue asks for that change.

- `/conveyor-belt:setup --foreman` also sets up the [Foreman](foreman.md). On a project that already has
  `.conveyor/project.json`, `conveyor.sh setup --foreman` runs alone without asking the whole-project setup questions.
- `--board-only` sets up the project for the Board with zero AI CLIs authenticated. It skips AI CLI probes, route
  checks, and build-only setup questions. It keeps an existing control record unchanged. For a new
  project with no control record, it pauses the project with a reason, leaves the seats unset, holds the open issues,
  and starts new issues held before registering the project in the host file, so no card starts until you configure
  seats and run `conveyor.sh control resume`. When the project has no pack yet, give `--product` and `--test`, or use `--no-tests` in place of both if the project has no tests yet.
- `--pin` pins a new project to the commit of the plugin copy, in place of following releases (below).

`conveyor.sh doctor` ends with two separate status lines:

- `board readiness: ready` or `board readiness: not ready`
- `build readiness: ready`, `build readiness: not ready`, `build readiness: not ready (Board-only hold; seats are not configured yet)`, or `build readiness: not checked (jq and git are required)`

`conveyor.sh doctor` also looks for the programs that your project's cards need: the program that each command in
`.conveyor/project.json` starts (`test.command`, `test.fileCommand`, `test.full`, `worktree.setup` and the lint
commands), `cargo` when the project's root has a `Cargo.toml`, and `go` when it has a `go.mod`. It does not start
them. It looks on the `PATH` that the `conveyor-machine` service runs with, not on your shell's, and it looks for a
path such as `./gradlew` in the project. For each program it cannot find, it prints a `missing:` line with the
program, what needs it and the fix, and build readiness is `not ready`. If your login shell finds the program, the
line names the folder. When the machine has no service, `doctor` looks on your shell's `PATH` and says so. When the
host file names a separate build machine, `doctor` makes this check there over ssh, and each line names that machine. If
the build machine does not answer, build readiness is `not ready`. When `doctor` cannot tell which program a command
starts, for example `cd app && npm test`, it prints a `not checked:` line.

When a project has a Board-only hold, `conveyor.sh doctor` skips AI CLI, seat, route, and live
judge or reviewer checks so it can verify the Board without authenticated AI CLIs.

From a shell, in your project's checkout, the same steps are
`conveyor.sh setup [--questions --json] [--board-only] [--owner <name>] [--no-tests | --product <path>... --test <command>] [--tracker-file <file>] [--spine yes|no|later [--spine-files <test file>]...] [--survey yes|no] [--test-patterns yes|no] [--file-command yes|no] [--test-machine yes|no] [--test-map yes|no] [--fast-lane yes|no] [--research-lane yes|no] [--link yes|no] [--worktree-setup <command>] [--lint no | --lint <command> --lint-files <pathspec>...] [--rule-files yes|no] [--lint-ready yes|no] [--lint-shared yes|no] [--builder-route subscription|fallback|proxy|api] [--reviewer-route subscription|fallback|proxy|api] [--fallback-route proxy|api] [--claude-key none|settings|<key file>] [--codex-key none|settings|<key file>] [--claude-proxy <base URL>] [--codex-proxy <base URL>] [--claude-proxy-key settings|<key file>] [--codex-proxy-key settings|<key file>] [--lean-settings yes|no] [--auto-allow yes|no] [--pin] [--foreman]`,
then `conveyor.sh doctor`. Pass `--questions --json` to print the setup questions as a JSON array with each flag, text, kind (`text`, `choice`, or `list`), choices, detected answer, `required`, and `safeDefault`, without writing files or making model calls; it skips live route probes and uses static text and choices for route questions (`--builder-route`, `--reviewer-route`, `--fallback-route`, `--claude-proxy`, `--codex-proxy`, `--claude-proxy-key`, `--codex-proxy-key`).
When setup finds no key for a CLI, the list has `--claude-key` or `--codex-key`, with the default `none`, and leaves out the other route questions of that CLI.
Run `conveyor.sh setup --questions --json` again with the key answers to see the other route questions.

Run bare `conveyor setup` on an interactive terminal to answer the setup questions at prompts. It does not ask the route and key questions (`--builder-route`, `--reviewer-route`, `--fallback-route`, `--claude-key`, `--codex-key`, `--claude-proxy`, `--codex-proxy`, `--claude-proxy-key`, `--codex-proxy-key`). When it finds no API key for a CLI, it takes `none`, prints that it did, and checks the CLI's own login with one call. If the login works, it writes the route `subscription`. When it finds an API key, it makes no model call for that CLI, writes no route, and names the flags that set one. When you pass flags or run without a TTY, setup does not prompt; it takes `owner` for `--owner` and `none` for the two API keys when you do not give them, and prints each default that it took. If any required answer is missing, it prints the missing flags and exits 2.

To sign in to GitHub or an AI CLI (this works outside a Git checkout without creating a state folder), run
`conveyor login <claude|codex|opencode|agy|gh> [--account <name>]`. It runs that CLI's native interactive login with
inherited terminal input and output. `--account <name>` works with `claude` only and reads the account's folder from
`accounts` in `~/.config/conveyor/host.json`.

To start the Board (if it is not running) and open it in your browser, run `conveyor board --open`. It checks that
the Board port is in range (`1` to `65535`), waits for a verified TLS response before opening, bypasses automatic-open
preferences and per-session dedupe, and prints the URL if opening the browser fails.

In Claude Code, run [`/pulse`](units.md#in-claude-code) to see the board.
With any CLI, you can open [Pulse on the Board](board.md#pulse) at `/pulse`.
For one project, replace `sample` in `/pulse?project=sample` with the project name.

To see the board in the Chat tab of Claude Desktop, run `conveyor.sh setup desktop` in your project's checkout
([In Claude Desktop](units.md#in-claude-desktop)).

### Adding a project from the Board

Set up the first project on a machine with `conveyor setup` (or `/conveyor-belt:setup`). Once the Board is running, an
admin can open **Add project** from the **Show** menu in the top bar or from **System › Projects & Foremen**
(`?tab=rules&view=add-project`).

The wizard has six steps. Nothing changes on the build machine, in Git, or on your issue tracker until you confirm
**Review** and click **Set up project**.

1. **Start**: choose **Add an existing project** or **Create a new project**. Existing open issues start held so
   Conveyor builds nothing until you release them. This step changes nothing.
2. **Repository**: for an existing project, pick a folder on the build machine or an `https` or `ssh` address to clone
   with a target folder. On **Next**, Conveyor inspects a private temporary copy without changing your folder, records
   the commit SHA and each runnable command in `.conveyor/project.json` without running any command, and removes the
   copy when done. For a new project, choose a name and a folder on the build machine. **Empty project** is
   selected by default and starts with a short README. Under it, you can write what you will build and with which
   language or tools. The text goes unchanged into the first issue, which asks for the project skeleton: the folders, a
   small working feature, a test, the lint command, the test settings with the full test command (`test.full`),
   `.gitignore`, `.conveyor/card-rules.md`, `CLAUDE.md` and `AGENTS.md`. If you leave the field empty, add this to the issue before you release it. To copy files without their history, choose
   **Copy another repository** and enter its address. **Next** inspects that repository for setup questions.
   Choose where the new repository lives (**Create on GitHub**,
   **Use an empty repository**, or **Keep on this machine only**). If project options fail to load, you can
   still copy a repository to an empty repository or keep the copy on this machine. This step changes nothing.
3. **Issue tracker**: choose a tracker, enter connection details and authentication, and run **Test connection** if you
   want to check access. Tokens are not saved during the test or kept in browser session storage. **Keep on this
   machine only** allows only **Local Markdown**. **Create on GitHub** uses `gh` to create the repository.
   You can choose any tracker and use a separate login for it. If the tracker uses the GitHub repository you
   plan to create, **Test connection** checks the login only.
4. **Project**: confirm the project name and answer the required setup questions. The Board fills in the answers it
   detects, such as the test command, the product paths and the lint command, and shows where it found them. Check each
   one. If the project has no tests, set **No tests yet** to **yes**. For no lint, enter `no`.
   Open **Advanced** to change the defaults, including the owner's name and where your API keys are kept. If you enter a test command, you can choose whether Conveyor uses it
   for individual files when the command accepts file names. You can also use the test file patterns that setup finds.
   If you select **yes** for the Card Spine, enter the test file paths separated by commas.
5. **Review**: check the summary and click **Set up project**. When an existing project's `.conveyor/project.json`
   names runnable commands, **Review** lists them as plain text and asks you to check "I have read these commands. Run
   them." before Conveyor runs them. The checkbox starts off, and leaving it off completes setup without running the
   project's own commands (`doctor --no-project-commands`); the finish page then says "The project's own commands were
   not run." Before setup and before doctor, the job verifies that `HEAD` and `.conveyor/project.json` still match the
   inspected commit and stops with "The project changed after you read it: inspect it again" if they differ.
   **Empty project** needs no approval. With **Copy another repository**, commands from the source repository
   run only if you approve them through `reviewed` in the CLI `--answers` file.
   If you reloaded the page and chose token authentication, enter the token again here. Clicking
   **Set up project** starts a background job.
6. **Set up**: follows each job step and shows the finish page when done or when `doctor` fails.
   - Adding an existing project runs `check` (verifies the record name, folder or clean checkout, Git name and email,
     Conveyor commit, and tracker before changing anything), `clone` (for a repository address), `credential` (saves
     the tracker `authRef` in `tracker-auth.json` at mode `0600`), `setup` (writes `.conveyor/project.json` and
     registers the project in `host.json`), `commit` (commits the pack and pushes that commit), and `doctor` (checks
     readiness, faults, and held open issues).
   - Creating a new project runs `check`, `mkdir` (creates the target folder), `copy` (writes `README.md` or copies
     validated files without `.git`), `first-commit` (initializes `main` and commits the files), `repository`
     (creates the GitHub repo via `gh`, creates a bare repo at `$XDG_DATA_HOME/conveyor/repos/<name>.git` for
     **Keep on this machine only**, or connects the empty remote), `push` (pushes `main` and sets `origin/HEAD`),
     `credential` (when you save a new login), `setup`, `commit`, and `doctor`. For **Empty project**, it then runs
     `skeleton` (files the first issue and holds it).

The Board wizard has no control for a starting preset or skipping the pack commit. Only the `--answers` file of
`conveyor.sh project add` and `conveyor.sh project create` can set `preset` (adding a `preset` step) or
`commitPack: false` (skipping the commit in `commit`).

`commit` pushes the pack to the project's remote even when the rule **Push when a card lands** is off, so a clone of the
project has the pack. The rule does not change. If the remote refuses the push, the step fails with git's reason and
keeps the commit. Click **Try again** to push the same commit. In these cases the step ends without a push, and its last
line says why:

- The project has no remote.
- You add an existing project, and its default branch has other commits that the remote does not have. The line names
  each of them. Push the branch yourself.

If you add an existing project and do not approve its commands, the job does not run the project's `pre-push` hook. If
the project has this hook and the pack is not on the remote, the step fails and keeps the commit. Push the branch
yourself, then click **Try again**.

Without that approval, the job also does not run a command that the project's own Git config names, such as
`core.sshCommand` or a credential helper. It pushes with your own Git settings and the project's remote address. If the
remote then refuses the login, the step fails with git's reason. Add the login to your own Git config, then click
**Try again**.

Without that approval, the job does not push to a folder on the build machine, because a push can run a hook in that
folder. The step fails and keeps the commit. Push the branch yourself, then click **Try again**. The job does use a Git
remote helper that you installed, such as `git-remote-codecommit`. It refuses an `ext::` address, because that address
is a command.

On a remote build machine, the Board server tracks the job and adds the finished project to its own `host.json`, even
when the page is closed or the Board restarts. The finish page shows **Adding it to the Board** until `host.json` has
the project, or shows the conflict reason if that name already points to another folder.

The Board then copies the project to its own machine, so that a Foreman can start there from **+ New terminal**. The
last step, **Copy to this machine**, shows this. If the machine already has a checkout of the project, the Board uses
it. The step installs the Conveyor commit that the project uses, so that the hooks of each CLI run there. If that
fails, the step fails and shows the reason. The step also turns on the Conveyor plugin for Claude Code in the checkout,
with the entry that the Board's own project uses. It is done only when the plugin is on in the Claude account that **+ New terminal** uses, also when your
login profile names that account with `CLAUDE_CONFIG_DIR`. If Claude Code is not installed on that machine, the step
fails and says so. Until the step succeeds, the finish page says that a Foreman cannot start here, and **Set up** is not
marked as done.
If the step fails, the project stays on the Board and builds cards, and the step shows the reason. Correct the cause and
click **Try again** in that step. This repeats only the copy, not the job. If you open the job again and a new check of
the checkout fails too, the step shows both reasons. If the Board restarts before the copy succeeds, it makes the copy
again without a click.

When the Board runs on the build machine, there is nothing to copy. The last step is then **Turn on the Conveyor
plugin**. It has the same check, the same reasons and the same **Try again**. Until it is done, the finish page says that
a Claude Code Foreman cannot start here.

Claude Code asks whether to trust a folder the first time it runs there. For the copy that it makes, the Board saves
your trust in Claude Code's own settings, so the first Foreman starts without the question. **Review** tells you this
before you click **Set up project**: "If the Board's machine has no checkout of this project, the Board makes a copy and
Claude Code will trust the copy. The project's own settings and hooks can run commands. A checkout that is there already
keeps its trust setting." You can click **Set up project** when the Board knows whether it makes copies. If it cannot
find out, **Review** shows the reason and what Claude Code does if there is a copy. The Board saves your trust for each
Claude account that it finds on its machine: the default login, the accounts in `host.json`, and the
`CLAUDE_CONFIG_DIR` folder of the Board, of the terminal service and of your login shell's profile. To read these
folders, the Board runs your login shell, and starts the terminal service if terminals are on and the service is down.
An answer that you gave for the folder does not change. A checkout that you put in place of the copy,
for example from a backup, keeps its trust setting. If you replace the copy while the Board saves your trust, the Board
takes the trust back. If it cannot, the start stops, and the message names the setting to remove. The next start, or
resume of a Claude Code session in that folder, tries again before Claude Code opens, also after the Board restarts. If
the settings file is missing or changed since then, the Board does not change it: Claude Code does not start, and the
message says what to do. The other CLIs start as usual.

If the Board cannot save the setting, **Copy to this machine** shows the reason, also after the Board restarts, and
setup continues. Claude Code then asks, and the terminal shows **Waiting for input**. Each later start of Claude Code in
that copy tries to save the setting again, and shows the reason above the terminal if it fails. If an older version of
the Board made the copy, the Board may be unable to tell it from a restored snapshot. The Board then does not try again,
and the message names the file to delete after you answer Claude Code. When the Board runs on the build machine, it
makes no copy and Claude Code asks as usual.

If a step of the job fails, the folder and any files or repository created so far stay in place. Click **Try again** to
resume from the first unfinished step. If the step failed because of an answer, such as a key file that is not there,
click **Change the answers**.

The finish page lists what was created, what is **Still to do**, how many open issues are held with a link to
**Queue**, and links to **Set up rules** (the Setup Wizard in Rules) and **Open Plan**. **Still to do** shows
what is missing, then the warnings and the notes of `setup` and `doctor`, each with its fix when it has one. Only a
`doctor` fault or a Board-only hold marks the project not ready to build. A missing `CLAUDE.md` or `AGENTS.md`, a
warning, or a note does not. For **Empty project**, the finish page also links the skeleton issue. Release that issue
first, and let it land before you release other issues.

A machine-only project (**Keep on this machine only**, or `--home local`) needs no remote account, and it lacks
these features:

- Any backup off this machine.
- Pull requests. Cards land straight on `main` without calling `gh`.
- Remote issue trackers. It must use **Local Markdown** (`storage: "state"` by default, or `storage: "repo"`, with
  `forge: "none"`).
- Support for the `--public` or `--token-stdin` options.

Its bare repository lives at `$XDG_DATA_HOME/conveyor/repos/<name>.git` (or `$HOME/.local/share/conveyor/repos/<name>.git`).
When the running Conveyor is its own Git clone and `setupArgs` omits `--pin`, `project create` adds `--pin` so it does
not call `gh` to look up releases.

### Choosing an issue tracker

Conveyor supports five issue trackers per project: GitHub (including GitHub Enterprise Server), GitLab, Azure DevOps,
Linear, and Local Markdown. Legacy projects that omit `tracker` in `.conveyor/project.json` keep defaulting to `github`
with no migration step.

During or after setup, choose a tracker in one of three ways:

1. Pass `--tracker-file <file>` to `conveyor.sh setup`, where `<file>` holds the pack's `tracker` JSON object with no
   secrets (only `authRef`). When `origin` is a folder on this machine, setup sets `forge` to `"none"`; without
   `--tracker-file`, it sets the tracker to Local Markdown (`storage: "state"`, `forge: "none"`).
2. Open the Board and go to **Rules → Issue tracker**. Pick a provider or click **Auto-detect from git remote**, enter
   the connection fields, run **Test connection**, and save.
3. Run `conveyor.sh tracker detect` in your checkout, add the `tracker` block to `.conveyor/project.json`
   ([The pack](configuration.md#the-pack)), save any credentials with `conveyor.sh tracker auth set`, and verify with
   `conveyor.sh tracker test` ([Commands](commands.md)).

> Never put tokens, API keys, PATs, or passwords in `.conveyor/project.json`. Store credentials outside the repository
> in `$XDG_CONFIG_HOME/conveyor/tracker-auth.json` (fallback `$HOME/.config/conveyor/tracker-auth.json`, mode `0600`),
> or use a CLI login or environment variable.

Switching `tracker.type` on an existing project refuses while cards are running on that project. After you confirm the
switch, Conveyor holds open issues on the new tracker so nothing starts until you release them. Conveyor clears the old
tracker’s list of issues it has seen and its release times. Running setup with `--board-only` keeps the seats and
run mode of a project you already set up.

#### Tracker capability comparison

Default capability flags reported by `conveyor.sh tracker capabilities` for each tracker today (text output prints
`yes` or `no`; `--json` prints `true` or `false` nested under `capabilities`):

| Tracker | Close on push | Approval verification | Sub-issues | PR / MR support (`forge`) | Authentication |
| --- | --- | --- | --- | --- | --- |
| GitHub / GHES (`github`) | Yes (`close_on_push: yes`) | Body, comment, and label with edit history (`edit_history: yes`) | Native sub-issues (`subissues: yes`) | Integrated PRs (`forge: yes`) | `gh` CLI login or `authRef` |
| GitLab (`gitlab`) | Yes (`close_on_push: yes`) | Comment and label. Body edit history is unavailable on Free/CE (`edit_history: no`) | Work Item Tasks (`useWorkItems: true`) with `Follow-up of #N` fallback (`subissues: yes`) | Integrated MRs (`forge: yes`) | `GITLAB_TOKEN`, `glab` CLI, or `authRef` |
| Azure DevOps (`azure-devops`) | No today (`close_on_push: no`) | Comment and tags (`edit_history: no`) | Parent/child hierarchy links (`subissues: yes`) | Integrated Azure Repos PRs (`forge: yes`) | `AZDO_PAT` or `az` CLI on `dev.azure.com`, or host-scoped `authRef` |
| Linear (`linear`) | No. Moves issue to `done` and comments after push or merge (`close_on_push: no`) | Comment and label (`edit_history: no`) | Native GraphQL parent/child and `blocks` links (`subissues: yes`) | Pair `forge: "auto"` or `"same"` with GitHub, GitLab, or Azure Repos, or `"none"` for plain git push | `LINEAR_API_KEY` on `api.linear.app`, or host-scoped `authRef` |
| Jira (`jira`) | No. Moves issue through the `done` transition and comments after push (`close_on_push: no`) | Comment and label (`edit_history: no`) | Parent/subtask and link metadata (`subissues: yes`) | Pair `forge: "auto"` or `"same"` with GitHub, GitLab, or Azure Repos, or `"none"` for plain git push | `JIRA_API_TOKEN` + `JIRA_EMAIL` (Cloud v3) or `JIRA_PAT` (Server/DC v2), or host-scoped `authRef` |
| Local Markdown (`local`) | No remote push close. Updates local frontmatter state (`close_on_push: no`) | Owner local trust (`edit_history: no`) | No (`subissues: no`) | `forge: "none"` (plain git push only) | None (`auth_required: no`) |

Azure DevOps reports `create_label: no`. Jira reports `create_label: no`, `edit_history: no`, `close_on_push: no`, and `forge: no`. Local Markdown reports `rate_limit: no` and `issue_url: no`.

#### Provider setup notes

- **GitHub / GHES**: sign in with `conveyor login gh` (or `gh auth login`). For GitHub Enterprise Server, set
  `tracker.host` and `tracker.repo`, or detect them from `origin`.
- **GitLab**: supports `gitlab.com`, self-hosted hosts, and nested subgroups (such as `group/sub/repo`). Set
  `GITLAB_TOKEN`, sign in with `glab`, or store an `authRef`. Leave `useWorkItems` on `true` to try GraphQL Work Item
  hierarchy links before falling back to `Follow-up of #N` notes.
- **Azure DevOps**: supports `https://dev.azure.com/<org>/<project>` and on-prem Azure DevOps Server base URLs. On
  `dev.azure.com`, set `AZDO_PAT` or sign in with `az`. For any other host, save an `authRef` with `--host <base_url>`.
  Use `stateMap` for `Agile` (default), `Basic`, `Scrum`, or custom states.
- **Linear**: set `tracker.team` (and optional `tracker.project`). Conveyor uses `ENG-N` display keys and syncs
  `P0` to `P3` labels with Linear priorities by default (`syncPriority: true`). On `https://api.linear.app`, set
  `LINEAR_API_KEY`. For another host, save an `authRef` with `--host <base_url>`. Conveyor never forwards Linear's
  `tracker.authRef` to a paired Git forge.
- **Jira**: supports Jira Cloud (REST v3 with ADF and Basic email + API token auth) and Jira Server or Data Center
  (REST v2 with text bodies and Bearer PAT auth). Set `tracker.host`, `tracker.project` (uppercase key such as `CHK`),
  optional `tracker.queueFilter` (a saved numeric filter ID or JQL clause without `ORDER BY`, scoped to
  `project = "<KEY>"`), optional `stateMap.done` / `stateMap.canceled` transition names, and `forge` (`auto` or
  `none`). In **Rules → Issue tracker**, pick **Jira Cloud (v3)** to enter your email or **Server / Data Center (v2)**
  to hide it and send a PAT. Pack labels may not contain spaces in Jira; **Test connection** warns when any do and
  shows how many open issues match.
- **Local Markdown**: works offline with zero credentials and zero API rate limits. Default `storage` is `"state"`
  (under Conveyor's state folder as `local-issues`). Set `storage: "repo"` to store files inside the checkout
  (`.conveyor/issues` by default). Create and edit issues from the Board's **+ New issue** composer and issue drawer.

## Following releases or main, or pinning a commit

The pack's `plugin` names the engine the project runs, in one of three ways:

```json
"plugin": {"follow": "releases"}
"plugin": {"follow": "main"}
"plugin": {"commit": "<a full commit id>"}
```

- `{"follow": "releases"}`, the default for a new project. The project runs the plugin's newest published release, a
  `vX.Y.Z` tag with a GitHub release that is not a draft or a prerelease. The loop looks for a new release about once a
  minute. It installs and checks a new release, then takes it. When `gh` is missing or signed out, `take` and `doctor`
  use the newest `vX.Y.Z` Git tag. The doctor report tells you when it used tags.
- `{"follow": "main"}`, to test changes before they are released. When Conveyor merges a landing pull request here,
  it checks the plugin's `main` at once. The loop also checks about once a minute for merges made elsewhere.
- `plugin.commit`: the project runs exactly that commit. Nothing changes when `main` moves or a release is published.
  Repo-level `plugin.commit` takes precedence over machine-wide `updates` settings and `updates.pin` in
  `~/.config/conveyor/host.json`. Machine-wide updates, rollbacks, and pins skip projects that set `plugin.commit`.

For projects using `plugin.follow`, the machine-wide `updates` object in `~/.config/conveyor/host.json` controls
automatic updates across the machine (`mode`, `channel`, `when`, `windowUtc`, `checkMinutes`, `keepVersions`, and
`pin`). See [Machine-wide updates](configuration.md#machine-wide-updates) for every key and where to change it.

On the build machine, both an installed Board and a Board that runs from a checkout check for updates.
With `updates.mode` set to `auto`, the Board starts the update when the policy allows it and all projects are idle.
A checkout Board uses the newest installed version of Conveyor. It leaves the checkout and any service that runs
from a checkout alone. The Board still restarts when a pull or a landing changes its server code.
If `host.json` points to another machine over SSH, the Board skips the service check and update.
On an SSH client or without an installed engine, a checkout Board still fast-forwards `main` to `origin/main`.

- When `updates.pin` is set or `updates.mode` is `notify` or `off`, background `take` only records the remote head and
  leaves running commits unchanged. `take wait` still installs a missing first commit (using `updates.pin.commit` when
  pinned) without switching an existing commit.
- When `updates.pin` is `null` and `updates.mode` is `auto`, an explicit `updates.channel` in `host.json` overrides
  `plugin.follow` for that project. Otherwise the project uses its own `plugin.follow` value.
- On two machines over SSH, updates run and pass checks on the build host first. Only then does the Board device
  install the commit, refresh its own `~/.local/bin/conveyor`, and restart the Board and `conveyor-term`.
- On the Board, **Rules › All projects** holds the machine-wide update and pin controls. Only a Board admin can run
  update actions, change policy, pin, unpin, or roll back ([Board](board.md#all-projects)).

When Conveyor takes a commit, it wakes the loop. The loop restarts if the commit changes engine code or the loop
cannot read which files changed. It stops Self-heals upkeep that can run again. A whole-feature review can finish
and file its findings. If you change `plugin.commit`, a loop that runs from an installed commit checks the new pin
at its next pick ([Configuration](configuration.md#the-pack)). A card in flight goes on with the new engine
from its next step. The step in progress ends on the old engine, and the card keeps its worktree, its files and the
steps it passed. No passed step runs again, and the card is not stopped or retried. A loop that runs from a checkout
with no uncommitted engine changes gives each card it starts a copy of the engine files of its commit. A commit that
lands in the checkout during a step does not change the files that the step reads. The card's log says when it
changed: "Conveyor took commit <sha>; the card goes on with the new code from its <step> step, and no passed step runs
again". From that step, the card's sessions use the new engine's hooks and rules. From a checkout, the card gets a
copy of the new commit's engine files, so a commit that lands later does not change them. When the new commit changes no
engine code, the card does not load the engine again, and its log says: "Conveyor took commit <sha>, which changes no
engine file; the card goes on from its <step> step with no reload". From that step, the card's sessions still use the
project's current `.conveyor/card-rules.md` and `.conveyor/hooks.json`. The card ends on the old engine,
and its log says why, when the new engine cannot read the files that the old engine saved for the card's steps, or when the new engine changes
the part of the engine that runs the card's steps. `conveyor doctor` says which release or commit the project is on, and whether a newer one is out.

A machine that runs no loop moves too. The plugin's hooks and commands run from the engine the project took on that
machine. At most once a minute, a hook starts a take in the background. The next hook runs on the new engine. When that
take fails, the plugin's own copy of the engine does the take again, in case the fault is in the old engine. Each
background take writes its output and exit code to `.git/conveyor-engine.log` in the main checkout, which keeps the
last 10 takes and the last take that worked.

If the engine the project took is no longer installed on that machine, the next hook does not turn the guards off. It
does a take first and waits for it. The take installs the newest commit it can, and the hook then runs on that
commit. The hook shows one line that says so.

When the project runs an older commit than the newest one it can take, `conveyor.sh doctor`, the Foreman's start and
`/pulse` show one line:

```text
Conveyor runs an old engine here: commit 0543507, and the plugin's main is at 9f8e7d6 · last take that worked: 2026-11-16T05:10:00Z · last failure: <the reason> · to take it, run: cd <the main checkout> && bash <conveyor.sh> take
```

The line gives the commit the project runs, the newest commit, the time of the last take that worked, the reason the
last background take failed, and the command that takes the newest commit now. The failure includes all the lines
of output that the log kept for that take. Run that command in a terminal. If it
fails too, its output says why. `doctor` reads the newest commit from GitHub. The Foreman and `/pulse` use the newest
commit that the last take found.

One take runs at a time. A take that starts while another one runs stops at once and does not wait. A later take
gets any newer commit. While a take runs, the same places show this line in place of the old-engine line:

```text
Conveyor takes the plugin's main now: commit 9f8e7d6; the project runs commit 0543507 until the take ends
```

The line names no commit until the take reads the newest commit from the remote. When the take refuses that commit,
the places show the old-engine line again while the take finishes.

When a new commit or release fails its check, or lacks a hook that the project's `.claude/settings.json` calls through
`shim.sh`, the project stays on the engine it has. Needs you on the Board names the commit and the reason. The entry
goes when a later commit or release is taken.

Conveyor keeps five retired hooks so projects with older settings can still take updates. The hooks
`bash-write-rules.sh`, `file-size-cop.sh`, `literal-secret-warning.sh`, `new-test-file-guard.sh` and
`suite-rerun-guard.sh` exit without checking tools. You can leave their entries in `.claude/settings.json`.

To pin a commit, or to pin another one:

1. Install the commit on every machine that runs the project: `conveyor.sh install <commit>`.
2. Set the pack's `plugin` to `{"commit": "<that id>"}` and commit it. Each loop moves to that commit at its next pick.

To follow again, set `plugin` back to `{"follow": "releases"}` or `{"follow": "main"}`.

## Run

Conveyor runs once per machine, and each project is a record of the host file. Setup adds the project as a record
(`{"records": [{"repo": "<name>", "main": "<its main checkout>"}]}`). The machine's one service, `conveyor-machine`
(`conveyor.sh machine`), keeps a loop running for every record. `conveyor.sh install-service` installs it: a systemd
user unit on Linux, a launchd agent on macOS. On Linux or WSL2 without `systemd --user`, it stops no service, writes
no unit file, and prints foreground commands instead ([WSL2](#wsl2)). Install it while no card is in flight.

When the service already runs, `install-service` writes its file on the project's commit. It leaves out of the
service's `PATH` every folder under `~/.claude/` and every folder that does not exist. When the unit file already
exists, `install-service` starts from its `PATH` and appends only existing folders outside `~/.claude/` that hold a
tool Conveyor needs and that the old `PATH` lacks. At the end of the `PATH`, it adds the standard folders of language
tools that exist: `$CARGO_HOME/bin` (or `~/.cargo/bin`), `$GOPATH/bin` (or `~/go/bin`) and `/usr/local/go/bin`. A
service that already runs uses a new `PATH` only after it starts again. If a folder under `~/.claude/` is the only place that holds a tool
Conveyor needs, `install-service` still leaves it out and prints a warning naming the missing tool. If the running service is
on an older commit, or runs with no commit (for example from a checkout), `install-service` starts it again on the new one: `systemctl --user restart` on Linux, `launchctl
bootout` and `launchctl bootstrap` on macOS. For an older commit, the restart stops every project's loop and the cards the service runs. Conveyor
picks those cards again, and their work is kept. If the old service left a loop or a card process behind, for example
stopped (state T in `ps`) because the service manager killed it during its stop, the new service stops those processes
when it starts. The log then shows the line `the machine's Conveyor before this one (pid <pid>) left processes of its
own (<count>): they are ended`. Then `install-service` checks the commit that the service runs. It
prints `the machine's Conveyor runs Conveyor commit <commit> now`. If the service is not on the new commit, it prints
why and where the service's log is, and it exits with an error. Setup and `conveyor.sh take` do the same when they move
the project to a newer commit than the service's. Setup does this before it writes a new field in the pack. An older
Conveyor does not know a new field, and it does not run a project whose pack has one. When the service runs a
command such as `take` itself, the command does not stop the service. It prints the `install-service` command to run.
While a release run of any project of the service is in progress, `install-service`, setup and `take` do not start
the service again, because the restart would stop the run. They print the `install-service` command to run when the run ends, and they exit with an
error. Setup then writes no new field in the pack. When the running service has no commit, `install-service` also does not restart it while any card runs, because the restart would stop the card. It prints the `install-service` command to run when the cards end, and it exits with an error. When the host file's project records cannot be read,
`install-service` also leaves the service file unchanged and does not restart an older service or one with no commit, because a project might
have a card or release run in progress. It tells you to correct the records and run `install-service` again, and it exits with
an error.

To restart the service and stop no card, run `conveyor.sh machine-restart`. From then on, no project running an engine
that reads the restart marker starts a new card, and the cards in flight go on to their end (a project pinned to an
older engine that ignores the marker can still start cards during the wait, and the command counts and waits for them
too). When no project has a card running, the command restarts the
service once (`systemctl --user restart` on Linux, `launchctl kickstart` on macOS), and each project picks cards
again. A loop with cards counts until it stops, also after you remove its project's record from
the host file, rename the record, or give its name to a different checkout. It counts under its old name while it runs
under that name. If that loop restarts under a new name, such as its checkout's name, `machine-restart` counts and
names it under the new name instead. A loop with no cards does not hold the
restart. A release run in progress holds the restart too, also when no card runs, because the restart would stop the
run. If cards or a release run still run after the restart wait limit (120 minutes by default, `conveyor/README.md`,
Machine restart), the command does not restart the service. It names each
project that has cards or a release run, the projects start new cards again, and the command exits with an error. `conveyor.sh machine-restart
--cancel` stops a restart that waits, and the projects start new cards again. When the restart has started, `--cancel`
cannot stop it, and it says so. `conveyor.sh machine-restart --now`
restarts the service at once: the cards the service runs stop, and Conveyor picks them again with their work kept. A
card started in a terminal, such as `conveyor.sh land-branch <branch>`, keeps running through the restart.
A reboot stops every card in flight, and stopping or restarting the service by hand stops the cards the service runs. When the loop starts again, it
blocks each one with the reason "its process was gone: the machine or the loop stopped", keeps its work and gives it
back. This includes a card with no GitHub issue, such as a review follow-up. Two kinds of card stay blocked: a card
whose change could not be kept, with its worktree left where it is, and a card that split its issue into slices. The
issue of that second card stays held until its slices are done.
In a Research or Fast lane, you can restart or stop `conveyor-machine.service` with `systemctl`.
In card sessions and the main checkout, Conveyor blocks both commands, even through `ssh`.
The refusal names `conveyor.sh machine-restart`.
`machine-restart` starts the service again on the Conveyor commit it runs now. To move the service to a newer
commit, use `install-service`, as above. To move it and stop no card:

1. Look at `mode` in the host file. If it is `"pause"` already, the owner paused the machine: skip steps 2 and 6, so
   the machine stays paused.
2. Run `conveyor.sh machine pause`. No project starts a new card.
3. Run `conveyor.sh machine-restart`. It waits until no project has a card or a release run in progress.
4. If `machine-restart` fails, because cards or a release run still run at its limit or `machine-restart --cancel` stopped the wait,
   do not run `install-service`. Go to step 6 and try again later.
5. Move the project to the new commit. When its pack follows `main` or the releases, run `conveyor.sh take wait` in
   its checkout: it waits for a take that runs now, then takes the newest commit. When its pack pins a commit, run
   `conveyor.sh install <commit>` for the new commit, then set the pack's `plugin` to it. If `take wait` or `install`
   fails, do not run `install-service`: go to step 6. If `take wait` printed `the machine's Conveyor runs Conveyor
   commit <commit> now` for the new commit, it already moved the service: go to step 6. Else run
   `conveyor.sh install-service` in its checkout. A paused
   machine still starts the release run of a failed release whose fixes have landed, but not while `install-service`
   or `machine-restart` restarts the service: that run starts after the restart. If `install-service` says that cards or a
   release run are in progress, or that the host file's project records cannot be read, it did not change or restart the
   service: go to step 6, and try again when they end or after you correct the records.
6. Run `conveyor.sh machine resume`.

If the service runs a Conveyor that does not read the pack, its log names each field it does not know and the
project's commit. `doctor` prints a `missing:` line, and the Board's Health shows "Conveyor's version" as "Too old for
the pack". Each tells you to run `conveyor.sh install-service` in the project's checkout.

In the optional Claude Code plugin, `/conveyor-belt:setup`'s last question is "Start Conveyor now as this machine's service?". Yes runs `install-service`. Beside it,
when the Board is not running, it asks "Start the Board now?". A Board that runs an older release than the
project is not asked about: setup starts it again on the project's release. While a release run of any project of the
Board is in progress, setup does not start the Board again and prints the `conveyor.sh board` command to run when the
run ends. When the host file's project records cannot be read, setup also leaves the Board as it is and tells you to
correct the records, then run `conveyor.sh board`. Yes runs `conveyor.sh board`, which starts the
[Board](board.md) as this machine's user service. It asks for no password: **No login on this device** lets you in
from this machine. When that setting is off and no admin has a password, setup asks you for one in Claude Code's
prompt and gives it to `conveyor.sh board` in a file that it deletes. To log in from another device, add a user on the
Board's account page. From a terminal, run `conveyor install-service` in your project's checkout to start the service,
or `conveyor board --open` to start and open the Board. With the optional Claude Code plugin, run `/conveyor-belt:setup`
again in your project's checkout and answer yes to start either one later.

`doctor` names the Board's address when it runs. When it does not run, `doctor` prints a `warning:` line with the fix.

The Board makes its certificate again each time it starts and finds the certificate missing or damaged. It writes one
line to its log that says so. A browser that trusted the old certificate shows a warning once for the new one.

When Conveyor runs on a build machine, the host file names it with `ssh` and a `host` that is not this machine. On a
client machine, setup does not change that host file: it prints
`conveyor: <file> targets the build machine <host>: did not add <checkout> to its records` and leaves the records as
they are. If a record has your project's name (the name of its checkout's folder), `doctor` prints `ok: the project <name> is served
on the build machine <host>`. It prints the same line when a record of any name has a `main` that is this checkout's
path, as when the build machine keeps the checkout at the same path. That record's `main` is the checkout on the build
machine, so `doctor` prints no `missing:` line for this checkout. When no record names this project on the build
machine, `doctor` prints a `missing:` line that tells you to add the project's record with its checkout path on the
build machine to the host file on both machines. Do not add a record for this client checkout's path: Conveyor on this
machine would then run a second loop on the same repository. Setup does not ask to start Conveyor as this machine's
service. It says once that Conveyor for this project runs on the build machine.

Before it adds the project to the host file, setup writes the project's control record. By default, new issues start
held, and each issue that is open at setup is held. Thus the first loop builds nothing: it does not queue the backlog
of the project. Setup and `conveyor.sh doctor` say
"N open issues held; release one with `conveyor.sh control release <issue>` or on the Board". To let new issues go into the Queue by themselves, run `conveyor.sh control start queue`.
If `doctor` cannot read the control record or list the open issues, it reports that the project is not ready to build.
When the project had no control record, `/conveyor-belt:setup` then runs `conveyor.sh preset apply factory-default`
and says what it applied: the rules Conveyor recommends for a new project ([Rules presets](configuration.md#rules-presets)).
A second setup does not change the record ([The control record](configuration.md#the-control-record)).
To file a review finding by hand so that the self-heals sort reads it, see [Harm or self-heals](cards.md#harm-or-self-heals).

Each project keeps its own pack, pin, checkout, state folder, control record, issue repo and push. Its cards folder is
`conveyor-cards` beside its checkout, or `conveyor-cards-<repo>` when another project shares that folder
(`conveyor-cards-<repo>-2` and on after that). Pausing or capping a project touches only that project.

The host file holds the machine's settings. Each is unset by default:

- `cap`: the most cards that build, review or test at once on this machine, across every project. Projects with work
  waiting take the free slots in turn.
- `"mode": "pause"` pauses every project. `conveyor.sh machine pause [--for <duration> | --until <UTC|HH:MM>]` and
  `machine resume` write it, and so does the Board's machine head.
- `pauseUntil`: the UTC ISO-8601 time when a timed machine pause ends. `conveyor.sh machine pause --for <N>m|<N>h`
  (1 to 1440 minutes, or 1 to 168 hours) and `--until <YYYY-MM-DDTHH:MM:SSZ|HH:MM>` set it beside `"mode": "pause"`.
  Plain `machine pause` and `machine resume` clear it. Once that time passes, the machine's Conveyor clears `mode` and
  `pauseUntil`, resumes, and logs `conveyor: timed pause ended at <time>; resuming`.
- `testSlots`: the size of the machine's pool of test slots, one core each (`conveyor/README.md`, Test slots).
- `testTmpMB`: 2048 when unset. This is the most each test file can write in MB, both in the full suite and in
  a card's test step ([Releases](releases.md)). Before the first run, Conveyor reserves that much space.
  After that, it reserves twice the largest temp folder size it saw in the last 10 runs of the whole file. It reserves at
  least 128 MB, but never more than `testTmpMB`. A smaller reservation leaves the write limit unchanged.
  In the full suite, the engine test batch reserves and can use `testTmpMB` times its number of workers.
  If space is short, the batch uses fewer workers, down to one. A file run alone keeps its own limit.
- `testCacheSpotCheck`: 5 when unset. A whole number from 0 to 100: the percentage of the test files that the test
  cache keeps as passed that the full test suite runs anyway, chosen at random. When one of them fails, the run gives
  a cache-integrity warning and runs each file again with no cache. Any other value turns the cache off, and the
  run gives the value ([The test cache of the full test suite](configuration.md#the-test-cache-of-the-full-test-suite)).
- `testTmpWaitSec`: 300 when unset. This setting limits the wait in seconds only when the runner has no folder
  for test shares. Set it to 0 to skip that wait. With a shares folder, a card waits while another test file
  holds a share on the same disk. The card shows how much room is free and how much it needs. The file's
  time limit excludes the wait. The Test step's clock keeps running while another file in the same run works.
  If no file holds a share and there is still too little room, the Test step stops. **Needs you** shows the
  machine problem, the free and required space and the five largest entries in the temp folder. Check those
  entries and free space before you retry the card. A full suite or release lists a file it could not start
  as `-- notrun <file>`. The run does not pass.
- `testTmpfs`: `"auto"` when unset. The folder where test runs write their temp files, when `TMPDIR` is not set. With
  `"auto"` on Linux, test runs use `/dev/shm` (a RAM disk) when you can write to it and it has at least 2 x
  the number of test slots x `testTmpMB` free. Otherwise, and on macOS, they use `/tmp`. Set `false` to always use `/tmp`, or
  set the full path of a folder that you can write to, outside your home folder. The same reservations and write limits apply there.
  If the value is not one of these, no test runs, and the reason gives the value.
- `reserveCores`: 0 when unset. The cores that card work never uses, so that you always have free cores. A number
  keeps that many of the highest-numbered cores, and a list of core numbers keeps those cores
  ([Cores kept for you](configuration.md#cores-kept-for-you)).

None of these stops a card that already runs. While the host file is there and cannot be read, no new card starts.
Conveyor ignores `maxLoad`, `minFreeMemMB` and `pressure` in the host file. No card or test waits for the machine's
load, pressure or free memory. `conveyor.sh doctor` warns when the host file still sets one of them.
`conveyor.sh doctor` names a second loop that runs beside the machine's.

## Troubleshooting

A card is blocked with `tests: node_modules is missing in the card's worktree; add it to linkFromMain or set
worktree.setup`: your checkout has that dependency folder, the card's worktree does not, and the failed test output
points to a missing dependency or that folder. Add the folder to the pack's `linkFromMain`, or set `worktree.setup` to
the command that installs it ([Configuration](configuration.md#the-pack)). `conveyor.sh doctor` makes a test worktree
and names each folder that is missing there, with the same fix.

Pick for me, the split check or the release notes draft fails with `the judge sent back an empty answer (exit 0, 2
turns)` (or names the builder or the reviewer): that seat's Claude Code ended its call with no answer and no error.
On some machines a call with no tools does this, and the cause depends on that machine's account, profile or
route. `conveyor.sh doctor` asks the judge and the reviewer on Claude one such question and names the seat that sends
back nothing. To work around it, move that seat to another CLI, such as Codex: `conveyor.sh control judge codex
<model>`, or Rules on the Board.

`/plugin install conveyor-belt@conveyor-belt` fails with `git@github.com: Permission denied (publickey)`: release
1.1.0 and older clone the plugin over SSH, and this machine has no GitHub SSH key. Run this command once, then install
again. Git then fetches the plugin over HTTPS:

```sh
git config --global url."https://github.com/pushprove-max/conveyor-belt".insteadOf "git@github.com:pushprove-max/conveyor-belt"
```

## Uninstall

1. Stop the loop: `systemctl --user disable --now conveyor-machine.service` on Linux, or
   `launchctl bootout gui/$(id -u)/conveyor-machine` on macOS. Then delete that unit or agent file
   (`install-service` printed its path).
2. Stop the Board: `systemctl --user disable --now dashboard.service` on Linux, then delete
   `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dashboard.service`; or `launchctl bootout gui/$(id -u)/com.conveyor.dashboard` on macOS,
   then delete `~/Library/LaunchAgents/com.conveyor.dashboard.plist`.
3. Remove the plugin: `/plugin uninstall conveyor-belt@conveyor-belt` in Claude Code.
4. Remove the installed commits (they are read-only) and the host file:

   ```sh
   chmod -R u+w ~/.local/share/conveyor && rm -rf ~/.local/share/conveyor ~/.config/conveyor
   ```

5. In your project, delete `.conveyor/`, the `conveyor/state` folder and the `conveyor-cards` (or
   `conveyor-cards-<repo>`) folder beside the checkout. The labels that setup created stay on GitHub until you delete
   them.
