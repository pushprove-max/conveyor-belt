# Conveyor Belt project rules

- This repository will be public. Never write a person's name, an email that is not a GitHub noreply address, a home
  path, a private issue number from another repository, or a ruling id into code, comments, tests, fixtures, docs or
  commit messages. Test fixtures use example.com addresses and $HOME-relative paths.
- The plugin is generic: no host-project names (a host project's name, its env names, paths or labels) outside docs that name a
  project only as an example.
- bash 5.1 + jq for the engine, Python 3 standard library for the Board unless a card names a pinned library; macOS and
  Linux both supported (lib/portable.sh).
- A test encodes why the behavior matters and fails if the behavior breaks.
- Tests come in two tiers. The Card Spine (`test.cardSpine` in `.conveyor/project.json`) runs in each card's Test
  step, unless the rule Skip the Test step is on; every other test file is the Release Tier, which a release runs
  whole. Which tests a change needs is the core card rule `Tests a change needs`; here the area rule file
  `.conveyor/rules/records-state.md` has the line `Core: yes`. A change with no code a caller can run
  (test files alone, test files and pages that no test reads, or comments alone in product files) needs no
  check. Outside the core, the one check that a risk or a bug fix needs goes in the Release-Tier file that owns the
  behavior, in a present case when one covers it, not in a Spine file and not in a new file.
- A new engine test case goes in the area file it belongs to under `conveyor/tests/`, or a new file there; never in
  the runner, `conveyor/conveyor.test.sh`. No case file over 600 lines.
- A new engine test case of one stage's behavior (a review, a landing, a block) prefers a stage checkpoint
  (`ckpt after_build`, `after_nogo`, `ready_to_land` or `blocked_kept`, in `conveyor/tests/ckpt.sh`) and a direct call
  of that stage's engine function through `fx_in`, not a `loop run` from the pick to get there. A stage with no
  checkpoint before it (a pick) starts from `setup`. A full `loop run` stays for a case of many steps together: the
  order of the steps, or the next card after one ends.
- A build or fix that changes a lock, a retry, a snapshot or a merge decision names what must stay true and the other
  reader or writer, and its test forces that one to act at the weak point through the real caller: for example, pause
  the idle merge after its last rule read, change the rule, resume, and assert no merge was asked. The test asserts the
  stored state or the outside action, never after a sleep, and never by forcing the order inside a helper: the real
  command can stay racy while such a test passes.
- A card changes the suite's runner `.conveyor/test-full.sh`, the engine's runner `conveyor/conveyor.test.sh` or the
  pack's `test` settings only when its issue names that file or setting: such a change makes the next release run
  every test file, not only the files that changed or failed (`conveyor/commands/release-prep.sh`). When the card must
  make one, its reply says why no other place works. The reviewer reports a change to one of them that the issue does
  not name as a P2 finding.
- Board texts, engine reason texts, `README.md`, `conveyor/README.md` and the pages under `docs/` follow
  `conveyor/rules/ste80.md` (the pinned STE80 Humanizer, both passes, no AI tells), in place of the ASD-STE100 rules.
  Keep the form a line must have, and the names of files, commands and settings. The pages say what a user can see or
  do: no account of how a file is made, how this repository's own tests work, or history. A setting is named as a
  setting, with where it is set, never as a fixed number. `.conveyor/checks/readme-pages.sh` checks the tells it can read.
- No browser tests, by the owner's order of 2026-11-14: no test starts a real or headless browser (Chromium, Chrome,
  playwright, puppeteer), and no Done-when asks for one. The Board's layout is not tested; its tests use jsdom.
  `.conveyor/no-browser-tests.sh` scans `conveyor/`, `.claude/` and `bin/` and fails any run that adds a browser test
  or launch string outside two exact-path exemptions: `conveyor/commands/shots.sh` (for `conveyor.sh shots`, the
  owner, 2026-12-05) and `conveyor/browser/launch.py` (for the per-terminal browser manager, the owner, 2026-12-30).
  The check also fails a test that runs `conveyor.sh shots` (except `conveyor/tests/shotscmd.test.sh`, whose cases
  stub the browser) or invokes `cb-browser`, `browserd.py` or `launch.py` (except the fake-CDP test
  `.claude/scripts/__tests__/dashboard-term-browser.test.py`).
- A Board change keeps the Board's rules in functions that take data and return data, with no page. These rules are
  counts, eligibility, order, prices, labels, guards and what a state means. A test of these functions is a plain unit
  test in `.claude/scripts/__tests__/dashboard-logic.<area>.test.mjs`. A jsdom test checks only a behavior of the page itself:
  focus, keys, redrawing in place, scroll hold, the address bar and Back, overlays. This applies to the code a change
  adds or changes: do not move a rule that the change does not touch, and do not change an existing test for it.
- A Board change shows every text the Board draws (a finding, a reason, code, a Done-when item, a builder's or
  reviewer's line) through the Board's shared text parts (`DASH_APP.text.fill` in `parts/app-text.js`, `findingEl()`
  in `panels/declined.js`) and its existing parts (badges, pills, chips, `.why-block`, code spans), never as plain
  text of its own: text in backticks shows as a code span, never with its backticks.
- To find a bash function of the engine, its callers and its tests, run `bash .conveyor/where.sh <function>` before you
  grep.
- A change to what a user sees changes its page under `docs/`, or `README.md` or `conveyor/README.md`, in the same
  change.
- By the owner's order of 2026-12-13, never add hand-rolled HTML/CSS/SVG sanitization or strip tags or attributes
  from Plan decision option `visualHtml` previews without the owner's explicit written permission. This includes
  `mockup_clean()` on the server and `<template>` stripping on the client. Rely on `<iframe sandbox="" inert="">`
  and CSP `default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'`. Keep `mockup_clean()` for
  `GET /plan/mockup` because users can open it directly in a browser tab outside the sandbox.

- The test lint checks `loop run`, `loop serve`, `conveyor.sh run` and `conveyor.sh serve` for the `# loop: <why>` comment.

- When a card adds or changes a CLI (`claude`, `codex`, `opencode`, `antigravity`), a `pack.schema.json` enum or setting,
  a wake kind (`watch_jq.py`, `pending_fresh()`, `stop.py`), a Board control action (`triage.sh`, JS,
  `dashboard_server_control.py`, `dashboard_server_base.py`), a guard input shape (`MultiEdit`, `apply_patch`), or a
  path reader touching `records[].main` or SSH wrappers: check every sibling producer and consumer, test the real
  handoff between them (not hand-crafted single-line or local-only mocks), and verify remote-SSH behavior
  (`records[].main` not existing locally, non-interactive macOS SSH `PATH`).

- Before adding logic or probes, check for an existing rule or helper and reuse it instead of copying it (even across languages), and stub any newly called host command in every existing test that runs that path.

- Before editing dashboard scripts, check for and reuse existing shared helpers and patterns instead of reimplementing them, and make any facade forward patches to every split module that holds the name rather than stopping at the first match.

- New Conveyor GitHub Actions publish `*-job.json` (or existing snapshot records) so Web Pulse and Terminal Pulse render them automatically. Pulse changes put shared view logic in `.claude/dashboard/parts/` and update `.claude/scripts/__tests__/dashboard-logic.pulse-parity.test.mjs`.

- In tests, pull repeated stub and fixture setup into shared file-level helpers instead of copying it, prove each assertion fails when the bug it targets is present, and run the affected test files to verify every case passes.

Your own test runs, in a build or fix session:
- Chosen engine cases: `timeout 240 bash conveyor/conveyor.test.sh <case> [<case> ...]` (the case is the name after
  `t_`); a Board test by its own file under `.claude/scripts/__tests__/` (`bash`, `node --test` or `python3` on it).
- The project's checks: `bash .conveyor/checks.sh` (the loop runs them at the Test step too). Do not run the whole
  `conveyor/conveyor.test.sh`: the Test step
  runs the card's own test files and the Card Spine before the card lands, unless the rule Skip the Test step is on.
