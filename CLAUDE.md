# Conveyor Belt

This repository is the Conveyor Belt plugin for Claude Code. It turns GitHub issues into cards that a loop builds,
reviews, tests and lands. The belt builds itself: most changes here arrive as cards. `README.md` says what a user
sees, `conveyor/README.md` is the engine reference, and the pages under `docs/` cover each part. This file holds only
what the code does not tell you.

`AGENTS.md` is a link to this file, so the Codex reviewer and the other reviewers read the same text.

## Layout

- `conveyor/`: the engine. `conveyor/conveyor.sh` is its entry point and command table, `conveyor/lib/` its parts,
  `conveyor/tests/` its test cases (run by `conveyor/conveyor.test.sh`), `conveyor/rules/` the rules a card session
  and a review are given, `conveyor/foreman/` and `conveyor/lanes/` the Foreman and the lanes.
- `.claude/dashboard/` (the page) and `.claude/scripts/` (its server and `dashboard.sh`): the Board. Its tests are
  under `.claude/scripts/__tests__/`.
- `commands/`: the plugin's slash commands. `hooks/`: its hooks (`hooks/hooks.json`) and its mod (the Pulse views
  and the auto band, `hooks/index.tsx`). `conveyor/guards/`: the shared guards (`conveyor/card-settings.json` names a
  card's). `shim.sh` runs a plugin hook or command from the project's engine install, not from the plugin's own copy.
- `.conveyor/`: this project's pack. `.conveyor/project.json` holds the test commands, the Card Spine and the
  owner-approved files, `.conveyor/checks.sh` runs the project's checks, `.conveyor/card-rules.md` adds this
  project's rules to every card.

## Rules

The rules are in `CONTRIBUTING.md` (Rules and Tests). A card session gets `conveyor/rules/card-core.md` and
`.conveyor/card-rules.md`, not this file: a rule every card must keep goes in one of those two.

These points cost the most when missed:

- The repository is public. A name, a non-noreply email or a home path in any file fails the privacy check
  (`conveyor/privacy/check.sh`). Fixtures use example.com and `$HOME`-relative paths.
- The plugin runs in other people's projects. No host project's names, paths or labels in code.
- The owner approves every change to how the engine builds, reviews, fixes, tests, lands or pushes (the pack's
  `pipelineFiles`). Change those files only where the issue asks for it.
- `tests reset` protects the tests in `test.cardSpine` and the shared helpers in `test.spineHelpers`. Neither list
  makes a file a pipeline path.
- The engine is bash 5.1 and jq, on macOS and Linux. A reading of the host that differs by system (`date -d`,
  `stat -c`, files under /proc) goes through a helper in `conveyor/lib/portable.sh`. The Board is the Python 3
  standard library.
- Each source file starts with the SPDX header; the checks (`bash .conveyor/checks.sh`) name a file the change adds
  or changes without one.
- A change to what a user sees changes its page in `docs/` or `README.md` in the same change. Those pages, the
  Board's texts and the engine's reason texts follow `conveyor/rules/ste80.md`; `.conveyor/checks/readme-pages.sh`
  and `.conveyor/checks/readme.sh` check them on every card. On those pages the product is Conveyor, not Conveyor Belt (the plugin's name).

## Filing an issue

A card builds from its issue alone, on another machine. It has no access to your session, your reports or your files.
These rules hold for each session that files an issue here: a lane, the Foreman or another CLI.

- Put in all that the builder needs: the owner's words, `Benefit:` or `Guards:`, `## Design` for `## What to build`,
  `## Cause` for a fix, and `## Done when` lines that a person can check.
- A mockup or a picture that the owner approved is the spec. An issue for a page that has one is not complete without
  it. File the issue held, store the HTML with `conveyor.sh mockup <issue> <file>` on the project's record (from another
  machine: `foreman.sh ask <project> mockup <issue> <file>`), and only then write `Mockup: stored` on a line of its own
  in the body. When you cannot store it, leave the issue held and send its number and the file's path to the Foreman.
- When you change a mockup after that, store it again for each issue that is not built yet.
- With no mockup for a change to how a page looks, write `Mockup: none (<reason>)`.
- Do not name a path that only your machine has. Put the content in the body.
- Write a dependency as `Depends on: #<n>` on a line of its own, with no other text.
- Before you say that an issue is filed, read it again as its builder: is each file, picture, number and decision there?

## Tests

- Tests run on the build machine, by the loop or by hand there. A session on the owner's Mac does not run them.
- Run only the tests your change touches: `bash conveyor/conveyor.test.sh <case>` for an engine case, a Board test by
  its own file (`bash .conveyor/test-file.sh <file>` runs any test file alone). Never run the whole engine test
  (`conveyor/conveyor.test.sh` with no case) in a session: a card's Test step runs the card's own test files and the
  Card Spine (`test.cardSpine` in `.conveyor/project.json`) unless the rule Skip the Test step is on, and a release
  runs every test.
- Two tiers: a feature card that changes no core path and no risk (a secret or sign-in, user data or files, money, a
  command that runs without approval) adds no test; a change to a risk needs one check; a change to a core path (the
  pack's `pipelineFiles`, or a path `.conveyor/rules/records-state.md` covers) needs a check through its real caller,
  unless it has no code a caller can run (test files alone, test files and pages that no test reads, or comments
  alone in product files); a bug fix outside the core adds one check to the Release-Tier file that owns the
  behavior, in a present case when one covers it.
- `node --test` needs `--max-old-space-size=4096`, or use `npm run test:files`.
- A new engine case goes in its area's file under `conveyor/tests/` (600 lines at most per file), never in
  `conveyor/conveyor.test.sh`.
- Each area file is a test file of its own: `bash conveyor/tests/control.test.sh` runs one by hand. A card's Test
  step runs each file of its list in its own process and test slot, as many side by side as it holds slots
  (`conveyor/lib/fileeach.sh`). Its output prints each file whole, and its results, failures, flaky entries and CPU
  time name the area file, not the case.
- No test starts a browser; Board tests use jsdom (`.conveyor/no-browser-tests.sh` fails a run that adds one). Only two
  exact paths are exempt from the browser-string scan: `conveyor/commands/shots.sh` (for `conveyor.sh shots`, owner
  ruling 2026-12-05) and conveyor/browser/launch.py (for the per-terminal browser manager, owner ruling 2026-12-30).
  Tests may not invoke `conveyor.sh shots` (except `conveyor/tests/shotscmd.test.sh`) or the terminal browser manager
  (cb-browser, browserd.py, launch.py; except the fake-CDP test .claude/scripts/__tests__/dashboard-term-browser.test.py).
