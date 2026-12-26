# Contributing

Thank you for helping. Everyone taking part follows the [Code of conduct](CODE_OF_CONDUCT.md).

## Proposing a change

Open an issue, from one of the [issue forms](.github/ISSUE_TEMPLATE/), that says what is wrong or missing today and
what should change. The [engine reference](conveyor/README.md) says how the engine works. Conveyor Belt builds itself: an
accepted issue becomes a card, built, reviewed, tested and landed by the belt (README.md). A pull request is welcome
too; it is reviewed against the same rules.

The owner approves every change to how the engine builds, reviews, fixes, tests, lands or pushes (the pack's
`pipelineFiles`), whoever proposes it. The same rule is in the card rules every card is given
(`conveyor/rules/card-core.md`).

## Sign-off

Every commit in a pull request is signed off under the Developer Certificate of Origin, version 1.1 ([DCO](DCO)). The
sign-off says that you wrote the change, or have the right to submit it, under the project's license. Sign a commit
off with `git commit -s`: git adds a last line `Signed-off-by: Your Name <your email>` with your name and email
as the commit's author. To sign off commits you made already, run `git rebase --signoff <base>` and push again.

## Rules

- Every source file the project writes (shell, Python, JavaScript, TypeScript, CSS, HTML and the YAML under
  `.github/`) starts with `SPDX-License-Identifier: Apache-2.0` in that language's comment form, after the shebang
  or the HTML doctype where there is one. Vendored files keep their own license. The checks of each card
  (`bash .conveyor/checks.sh`) fail, naming the file, on a source file the change adds or changes
  without it.
- The smallest change that fully solves the issue; no feature flags, no compatibility code for old data.
- shellcheck is the linter of the shell files: the pack's `lint` field runs `.conveyor/lint-shell.sh` on each changed
  `.sh` file, and only an error is a finding, not a warning. A file with no `#!` line is read as bash.
- `.conveyor/lint-funcs.sh` is the function-length linter of the shell files: a shell function can have at most 100
  lines. A shell, Python, JavaScript or TypeScript file can have at most 1000 lines (the pack's size entry; the files
  under `.claude/dashboard/vendor` and `conveyor/vendor` are not counted). A change that puts a file over this limit splits the file: it
  moves one whole part to a new file, and never packs the file by joined lines or cut comments to make it fit. The
  pack's `lint` field runs both checks, and every finding of them counts, on any line. The exempt file `.conveyor/size-exempt.txt` names the files (`<path>`) that are over the
  file limit now, and the functions (`<path><TAB><name>`) that are over the function limit or that the linter cannot
  measure (`lint-funcs.sh --list` says `not measured`). A change that splits an exempt file or function so it is in
  the limit removes its line from the exempt file. The function-length entry's `files` name the exempt file and leave
  out `.conveyor/lint-funcs.sh`, `.conveyor/lint-shell.sh`, `.conveyor/lint-js.sh` and `.conveyor/lint-traps.sh`: a
  change that only removes lines from a file those `files` match needs no owner's yes, which is right for the exempt
  file and wrong for a linter.
- ruff and `.conveyor/lint-py-traps.py` lint the Python files: the pack's `lint` field runs
  `.conveyor/lint-py-traps.py` on each changed `.py` file and `ruff` on each changed `.py` file outside
  `conveyor/vendor`. `ruff check` runs read only (`--no-fix`). Its config, `ruff.toml`, keeps ruff's default rules and
  adds
  the complexity rules `C901` and `PLR0915`, with their limits. ruff is a tool of the build machine, not a dependency
  of the Board or the engine. With no ruff on `PATH`, the command is skipped as `missing ruff`.
  `.conveyor/lint-py-traps.py` checks non-test Python files for `raw-fsync` (`os.fsync` in a function that does not
  ask for `F_FULLFSYNC`: call `flushed()` in `conveyor/pylib/tables.py` instead) and `realpath-contain` (an
  `os.path.realpath` result used in a containment check, except a path made from `__file__` alone). A line opts out
  with a `# lint-traps: <why>` comment on that line or the line above, with a reason required.
  In `conveyor/pylib/snapshot/upnext/`, `decision-io` also checks test files and has no opt-out. Get the data from
  the record server. Do not open files, import network modules or use `subprocess`, `os.system` or `os.popen` there.
  Import the parts you need from `snapshot`. Leave `lines`, `healthlines`, `control` and the modules `records`,
  `state` and `tables` to the record server.
  A change to `ruff.toml` or `.conveyor/lint-py-traps.py` is lint policy.
- ESLint is the linter of the Board's JavaScript: the pack's `lint` field runs `.conveyor/lint-js.sh` on each changed
  `.js` file under `.claude/dashboard` (not the files under `.claude/dashboard/vendor`), read only, and a warning is a
  finding too. Its config, `eslint.config.js`, keeps ESLint's recommended rules, adds the complexity rules
  `complexity`, `max-lines-per-function` and `max-depth`, with their limits, names the globals the Board's files
  share, and refuses a bare `.focus(` call in the Board's files (`no-restricted-syntax`). ESLint is a dev dependency in `package.json`; with no `node_modules/.bin/eslint` (`npm ci` installs it), the
  command is skipped as `missing eslint`. A change to `eslint.config.js` or `.conveyor/lint-js.sh` is lint policy.
- The engine is bash 5.1 and jq; the Board is Python 3's standard library unless an issue names a pinned library.
  Both run on macOS and Linux (`conveyor/lib/portable.sh`).
- The plugin is generic: no project's own names, paths or labels outside docs that name one as an example.
- This repository is public. No person's name, no email that is not a GitHub noreply address, no home path, no
  private host name or address goes into code, comments, tests, fixtures, docs or commit messages. A commit's
  author and its credit lines (such as `Co-Authored-By:`) are the exception: they may name a person. Fixtures use
  example.com addresses, `$HOME`-relative paths and 192.0.2.x addresses. The privacy check finds most of these:
  `git ls-files -z | xargs -0 bash conveyor/privacy/check.sh`.
- Every card is given the core card rules, `conveyor/rules/card-core.md` (with the rule `teststeponly` on, a shorter
  paragraph replaces its test-run paragraph), so each word in it costs every card, but the words of that paragraph
  cost only the cards that get it.
  The core file stays at 2,560 words or fewer (`wc -w`). A pack's card rules are the project's to size. A new rule
  goes in the first place that fits, in this order:
  1. A rule that a session can find by reading the code or the docs goes in none of the rule files below.
  2. A rule for every card of every project goes in `conveyor/rules/card-core.md`.
  3. A rule for every card of one project goes in that project's `.conveyor/card-rules.md`.
  4. A rule for the cards of one area goes in that area's rule file (the pack's `areas` setting in
     `.conveyor/project.json` maps a path to it).

  The Release Tier test `conveyor/tests/promptbudget.test.sh` counts the words and checks the byte limits for
  the core file and the build, review and judge prompts. The author and reviewer check where each rule belongs.

## Tests

A test says why the behaviour matters and fails when it breaks; an existing test is never weakened to pass.

- Tests come in two tiers. The Card Spine, the files of `test.cardSpine` in `.conveyor/project.json`, runs in each
  card's Test step with the card's own test files, unless the rule Skip the Test step is on; every other test file is
  the Release Tier, which a release runs whole. A feature card that changes no core path adds no new test by
  default. A change to a core path (a path or folder in the pack's `pipelineFiles`, or a path whose area rule file has
  the line `Core: yes` in its first 10 lines, as `.conveyor/rules/records-state.md` does) needs a check that runs the
  changed code through its real caller. A change with no code a caller can run (test files alone, test files and pages
  that no test reads, or
  comments alone in product files) needs no such check. A bug fix outside the core adds one focused case to the
  Release-Tier file that owns the behaviour, not a Spine file and not a new file. Each Spine file and the shared
  helpers and fixtures the Spine loads are in `pipelineFiles`, so a change to them needs the owner's approval.

- The test lint (`.conveyor/test-lint.sh`, part of every `bash .conveyor/checks.sh` run) fails a test that
  sleeps a set time and then checks, and a full-loop run (`loop run`, `loop serve`, `conveyor.sh run` or
  `conveyor.sh serve`) on a line the change added or changed with no `# loop: <why>` comment on that line or the line
  above. The comment says what only a whole loop run shows. A line the change did not touch is not checked.
  The test lint also fails a line of a shell test file or of a helper under a tests folder that pipes into a reader
  that ends early (`grep -q`, `head -1`, `head -n 1`, `sed q`, `sed -n '<n>{p;q}'`, or `awk` with `exit`). Under
  pipefail the writer can end by SIGPIPE, and the line fails by chance. Read the value first
  (`v=$(...); grep -q x <<<"$v"`), read the file (`grep -q x file`), or use a reader that reads to the end
  (`grep -c`, `sed -n 1p`). Where the writer cannot write more than one pipe buffer, put a `# pipe: <why>` comment on
  that line or the line above.
- A test waits for a file or a process with `wait_until` (`conveyor/tests/wait.sh`), and a script that an engine
  case writes waits with `wait_poll` (the text that `wait_fn` prints, `conveyor/tests/helpers/wait.sh`). Each has a
  ceiling and says what it waited for. The pack's `lint` field runs `.conveyor/lint-poll.sh` on the test files: a
  loop that waits for a file or for a command with only a pause (`until [ -e <file> ]; do sleep 0.1; done`,
  `while [ -e <file> ]; do sleep 0.1; done`, `until mkdir <lock>; do sleep 0.1; done`) has no ceiling and is a
  finding.
- ty is the type check of the engine's Python modules: the pack's `lint` field runs `ty check` on each `.py` file that git
  tracks under `conveyor/pylib/`, named one by one, so an ignore file or ty's own excludes cannot skip one. It runs when a
  card changes a `.py` file under `conveyor/pylib/` (a deleted one too) or `ty.toml`, and a card that changes none of
  them runs no ty. Its config, `ty.toml`, keeps ty's default rules, makes a warning a finding too, and resolves
  `pylib` from `conveyor/`, as `conveyor/unit/unit.sh` does. ty is a tool of the build machine (`uv tool install ty`),
  not a dependency of the engine: `conveyor/pylib/` uses Python's standard library alone. With no ty on `PATH`, the
  command is skipped as `missing ty`. A change to `ty.toml` is lint policy.
- A Board change keeps the Board's rules in functions that take data and return data, with no page. These rules are
  counts, eligibility, order, prices, labels, guards and what a state means. Test these functions with plain unit
  tests in `.claude/scripts/__tests__/dashboard-logic.<area>.test.mjs`. A jsdom test checks only a behaviour of the page itself:
  focus, keys, redrawing in place, scroll hold, the address bar and Back, overlays. This applies to new and changed
  Board code; a rule that a change does not touch stays where it is.
- The Board puts the keyboard on an element only with its two focus helpers (`.claude/dashboard/focus.js`), never
  with the element's own `focus()`: `focusQuiet(el)` for a draw, a redraw or a refresh, which must not scroll the
  page; `focusInto(el)` for a move the user asked for (a jump to a row, a link to a section), which lets the page
  scroll to it. A panel and the machine head have both on their `ctx` (`ctx.focusQuiet`, `ctx.focusInto`), and
  call them there; code with no `ctx` in reach calls them on `DASH_FOCUS`. Each does nothing for a missing element.
  The lint (`eslint.config.js`) refuses a bare `.focus(` call in the Board's files.

- An engine test that needs a `claude`, `codex`, `opencode` or `gh` uses the shared stub in `conveyor/tests/stubs/`
  (`conveyor/tests/lib.sh` puts it on `PATH`), set by files in `$STUB`, and does not write its own: the stub answers
  in the form the engine reads, and `clicontract.test.sh` fails when the engine's reading and the stub part. A stub
  that must do what the shared one cannot says why in a `# stub: <why>` comment on the line that writes it or the
  line above: the test lint fails a line the change added or changed that writes a file named `claude`, `codex`,
  `opencode` or `gh` (with `>`, `>>`, `tee`, `cp`, `mv` or `install`) with no such comment. A file the shared stub
  reads, such as `$STUB/build`, is not a stub.

- The project's checks, `bash .conveyor/checks.sh` (the pack's `test.checkCommand`), run no test file: the unit cases
  of the changed engine files (`conveyor/unit/unit.sh`), the test lint, no browser tests, no records split, no
  function name defined twice (`conveyor/tools/fnclash.sh`), the SPDX line, the page checks of `.conveyor/checks/` and
  `claude plugin validate` when the change touches the mod. `bash .conveyor/test-file.sh <file>` (the pack's
  `test.fileCommand`) runs one test file alone, by its kind. A change in one engine file that breaks a Release-Tier
  case is found by the whole suite at the next release (`conveyor.sh release-prep`), not by the card.
- No whole test runs on main: the whole test on main is off for this project (its pack, `.conveyor/project.json`,
  names no `test.main`). Its `test.full` runs `.conveyor/test-full.sh`, so the Board's Run full test suite and Push
  landed buttons are enabled.
- Each area file under `conveyor/tests/` is a test file of its own. A card's Test step runs each area file of its list
  in its own process and test slot, side by side with the other files on the machine's test slots. The runner,
  `conveyor/conveyor.test.sh`, runs them, given that file's cases alone. The result names the area file: a failure, a
  main-red record, a flaky entry, a Tests page row and a CPU time read as `conveyor/tests/<area>.test.sh: <case>`. A
  failed case runs again by name in its own area file. A record made before this that names
  `conveyor/conveyor.test.sh: <case>` still reads: the case counts for the area file that defines it.
  `bash conveyor/tests/<area>.test.sh` runs one area file by hand. The runner is whole-only (`wholeOnly` in
  `.conveyor/project.json`): no card runs it, and the full test suite runs its cases, each in its area file.
- `bash conveyor/conveyor.test.sh` runs the whole engine test by hand. A new engine case goes in its area's file under
  `conveyor/tests/` (no case file over 600 lines).
- A case uses no lock or folder that other cards share: cards test side by side on one machine, so a shared release
  lock or cards folder makes one card's case fail another's. Its engine calls name its own main under `$T/$CASE` and
  its own cards folder (`loop`, or `CONVEYOR_CARDS=$T/$CASE/cards`); `conveyor/tests/lib.sh` unsets the
  `CONVEYOR_CARDS` and `CONVEYOR_MAIN` the run starts with.
- On Linux, when the transparent huge page mode in `/sys/kernel/mm/transparent_hugepage/enabled` is `madvise` or
  `always`, the engine tests (`conveyor/tests/lib.sh`) add `glibc.malloc.hugetlb=1` to `GLIBC_TUNABLES` for the
  processes of their cases. Each fork then copies fewer page table entries, so the tests use less system time. A
  `glibc.malloc.hugetlb` entry that `GLIBC_TUNABLES` has already stays as it is. To turn the setting off, set
  `CONVEYOR_TEST_HUGETLB=0` before the run. On macOS, and with the mode `never`, the tests set nothing.
- `/pulse` (`hooks/units.tsx`): `claude plugin validate .` in the plugin's checkout. The project's checks run it when
  a change touches `hooks/`, `types/` or `.claude-plugin/`.
- To run one card in the foreground, with no service, run `CONVEYOR_MAIN="$PWD" conveyor.sh run 1` in the project's
  checkout. `CONVEYOR_MAIN` names the project, as the engine's own checkout is the default.
- This project runs no GitHub Actions. At each release, every test and the privacy check run on the build machine,
  before the tag (`conveyor.sh release-prep` and `conveyor.sh release`, [Releases](docs/releases.md)). No push or
  pull request starts a test run.

Conveyor supports Windows under WSL2. Keep checkouts, worktrees, state, versions, and `TMPDIR` on the Linux ext4
filesystem, not on `9p` or `drvfs` mounts. `conveyor.sh doctor` checks filesystem mounts, `bwrap` user namespaces,
`/dev/shm` size, optional `gcc` and `libjq.so.1`, Chromium, and `tmux` (3.2 or newer with `-D`/`-N` and
`tmux-256color`). Browser opening tries `wslview`, `cmd.exe`, and `xdg-open`, skipping `cmd.exe` when interop is
disabled, and prints the URL on failure. Without `systemd --user`, service setup stops no service and writes no unit
file, and prints foreground commands instead (`conveyor machine`, the resolved Board command with `CONVEYOR_MAIN`, and
`dashboard_term_service.sh run` when terminal mode is enabled). Verify WSL2 changes against the
[WSL2 acceptance checklist](docs/setup.md#wsl2-acceptance-checklist).

## Foreman live check

Get the owner's approval and use a disposable project for the [Foreman check](docs/foreman.md#foreman).
Conveyor compares the first `X.Y.Z` from `--version` with the driver's `MIN_VERSION`.
At or above that minimum, launch the Foreman normally. To test an older build, run
`codex --version`, `opencode --version` or `agy --version`. Set `CONVEYOR_FOREMAN_LIVE_CHECK`
to the CLI name, a colon and the exact output line. For example, if Codex prints `codex-cli 0.176.0`, run
`CONVEYOR_FOREMAN_LIVE_CHECK='codex:codex-cli 0.176.0' conveyor.sh foreman --cli codex`.
Use `opencode:` for OpenCode and `antigravity:` for agy. Keep the setting local to the command.
Check that an existing Codex or OpenCode sign-in, the Antigravity keyring or an API key
works without another login. Check that the CLI ignores host hooks, MCP servers and plugins.
If Conveyor asks you to sign in, use the command it shows and repeat the launch.
For the file check, ask about tracked source without naming the path. Check that the terminal Foreman
refuses an untracked plan even when you name it. Use a valid ruling to change a line in `rules.md`
or `owner-way.md`, then delete the line with its citation.
Check that an eligible retry records `review-retry` in `turns.jsonl` and that a retry without
standing approval offers Approve and Decline. With Codex and Antigravity, ask about a tracked
PNG, JPG, JPEG or WebP image up to 10 MiB and check the answer against the image.

## License

Contributions are licensed under Apache-2.0, the project's license (LICENSE).
