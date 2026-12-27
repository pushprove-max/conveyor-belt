# Replay table: the 2026-12-03 regressions and the `[P0]` commits

This page records which kept test file catches each bug of two sets. Issue #2995 asks for this table before any test is
deleted. The page also gives the candidate `test.cardSpine` list for issue #3000.

## The two sets

- Regressions of the full test of 2026-12-03. The commits that fixed a failure of that run have the subject
  `Full test 2026-12-03: …` or `Full test 2026-12-03 rerun: …`. There are 66 such commits, and 40 of them changed only
  tests. Each of the other 26 changed code outside the tests. Some of them fix more than one fault in one commit, so
  the table has one row group for each fault, not for each commit: 30 regressions in all. Four more code changes of
  `590073a54` are not regressions, and the list after the table gives them with the reason. Issue #2995 counts 22
  regressions, but no record names which 22. Each row whose fault stays in main names a kept file that catches it.
  Row 30 is Retired because the test reset (issue #3001) removed both the code that had the fault and its test file.
  So the 22 are covered whichever of the 30 they are.
- The `[P0]` commits. These are the 45 commits on main whose subject starts with `<type>(<scope>): [P0]`.

## How the replay ran

Each row names one commit, one test file and one case. The replay made a scratch worktree at the commit and ran the
case there. Then it put the code files of that one fault (not the tests, and not the files of another fault of the
same commit) back to the parent commit and ran the case again. The row says "fails without the fix, passes with it"
when the case passed first and failed second. A commit that changed no code has nothing to put back, and its row says
so.

When the code of a fix is gone from main, and its case of that time is gone too, the replay took the fix out of the
code on main instead: it put back the old rule in a scratch worktree of main and ran the case of main. The row says
which rule it put back.

When the first case tried passed without the fix too, the replay tried other cases of the same commit. A row shows the
first case that failed without the fix.

Then each test file that the table names ran whole on main at `2153dc332`, with the runner that the suite uses for its
kind:

| Kind of file | Command |
|---|---|
| `conveyor/tests/*.test.sh` | `bash conveyor/conveyor.test.sh --per-file-report <file>...` |
| `*.test.mjs` | `node --max-old-space-size=4096 --test <file>` |
| `conveyor/pylib/tests/*.py` | `python3 -S -m unittest <module>` in `conveyor/`, as `conveyor/unit/unit.sh` runs it |
| `*.test.py` | `python3 <file>` |
| Other `*.test.sh` | `bash <file>` |

The seconds in the "On main" column are, for a `conveyor/tests/` file, the time its cases ran, from the runner's
`TESTRUN sec` line (with no wait for a test slot). For any other file, they are the wall time of its run on the build
machine, while other tests ran beside it. Use them to compare files, not as a limit.

The files of the cases `shaccelchain`, `pickplannoissue`, `reviewagentshop`, `reviewagentslink`, `startoutyes` and
`v2 Setup: a preset's Cards at once 2 and a Lanes edit at cap 2 keep Card 3's Test fixes saved past the cap` ran whole
again on main at `ee9e455cb`, with the two new cases added, and passed. The time of
`conveyor/tests/reviewprompt.test.sh` is from that run.

## The layers

- Card Spine: a file of the pack's `test.cardSpine`. A card's Test step runs it, unless the rule Skip the Test step is on.
- Release Tier: a kept file that the full test and `release-prep` run. A card runs it only when its change selects it.
- Static check: a check under `.conveyor/checks/` that `bash .conveyor/checks.sh` runs. No row of this
  replay is caught by a check of this layer. A test file that the full test selects is in the Release Tier, also when
  it tests a reader of a check.
- Retired: the test reset (issue #3001) removed the code that had the fault, and the test file of the row with it.
- No fault: the commit fixed no fault, so no file can catch one. The section "Commits with no fault to catch" gives
  the reason.

## Regressions of the full test of 2026-12-03

| # | Commit | What broke | Test file on main | Case | Layer | Replay | On main |
|---|---|---|---|---|---|---|---|
| 1 | `cfe2884ff` | The usage-limit question had a fixed 30 s limit, so on a busy machine it was cut off before it answered (`conveyor/lib/control.sh`) | `conveyor/tests/redcap.test.sh` | `turnaskbig` | Release Tier | fails without the fix, passes with it | passes, 45 s |
| 2 | `e3bcff179` | The claim loop took away a batch card's mark after that card had landed or failed it (`conveyor/lib/claim.sh`) | `conveyor/tests/batchmain.test.sh` | `batchlandedgone` | Release Tier | fails without the fix, passes with it | passes, 129 s |
| 3 | `2ffe62c57` | A card that ended with no change, or by its decision's answer, returned a failure status (`conveyor/lib/followups.sh`) | `conveyor/tests/repeats.test.sh` | `repeatnochange` | Release Tier | fails without the fix, passes with it | passes, 51 s |
| 4 | `08ab6a859` | A follow-up given back by the pick was read without its parent issue's `Depends on:` lines (`conveyor/lib/pickplan.sh`) | `conveyor/tests/pickplan.test.sh` | `pickplanbackparents` | Release Tier | fails without the fix, passes with it | passes, 30 s |
| 5 | `79b239f5e` | An issue whose fields did not read as JSON was counted as a planned issue, not skipped (`conveyor/lib/pick.sh`) | `conveyor/tests/pick.test.sh` | `pickjson` | Release Tier | fails without the fix, passes with it | passes, 47 s |
| 6 | `dab370c02` | bash 5.3 can list an ended job as running, so the loop waited on heals jobs that had ended (`conveyor/lib/heals.sh` and others) | `conveyor/tests/turnwait.test.sh` | `runghostjob` | Release Tier | fails without the fix, passes with it | passes, 10 s |
| 7 | `134a5cad6` | A process substitution held the heals lock past its block, so the turn's expiry expired nothing (`conveyor/lib/heals.sh`) | `conveyor/tests/healsrejudge.test.sh` | `healsfixedlockfree` | Release Tier | fails without the fix, passes with it | passes, 32 s |
|  | `134a5cad6` | (same commit) | `conveyor/tests/healsexpire.test.sh` | `healsexpireturn` | Release Tier | fails without the fix, passes with it | passes, 36 s |
| 8 | `029f7ba01` | The jq builtin ran `localtime` filters with the time zone of the shell's start (`conveyor/tools/sh-accel/conveyor_builtins.c`) | `conveyor/tests/shaccel.test.sh` | `shacceljqtz` | Card Spine | fails without the fix, passes with it | passes, 3 s |
| 9 | `eca40adf0` | An unset `MUTWHY` stopped the landing step under `set -u` (`conveyor/lib/cardland.sh`) | `conveyor/tests/mainredhold.test.sh` | `mainredfailclaim` | Release Tier | fails without the fix, passes with it | passes, 13 s |
| 10 | `f85568251` | `doctor` took the jq builtin for the jq program, so a host with no jq file passed (`conveyor/lib/setup.sh`) | `conveyor/tests/doctorchecks.test.sh` | `doctortools` | Release Tier | fails without the fix, passes with it | passes, 84 s |
| 11 | `b3a550a07` | The bench replay counted the engine's CLI probes (`--help`, `features`) as review sessions (`conveyor/bench/replay.sh`) | `conveyor/tests/bench.test.sh` | `benchreplay` | Release Tier | fails without the fix, passes with it | passes, 8 s |
| 12 | `bc4ce9f5f` | The release file set left out the files that Foreman modules reach through `CODE` (`conveyor/tools/closure.sh`) | `conveyor/tests/closuretables.test.sh` | `closureforeman` | Release Tier | fails without the fix, passes with it | passes, 52 s |
| 13 | `5f1dbe626` | The snapshot looked for CLIs on its own `PATH`, not the caller's (`conveyor/pylib/snapshot/hostcli.py` and others) | `conveyor/pylib/tests/test_snapshot_reads.py` | `test_clis_on_callers_path` | Release Tier | fails without the fix, passes with it | passes, 2 s |
|  | `5f1dbe626` | (same commit) | `conveyor/tests/clis.test.sh` | `clislist` | Release Tier | fails without the fix, passes with it | passes, 42 s |
| 14 | `98f26ca10` | The full test wrote its step output into a folder that a new state did not have yet (`conveyor/lib/fulltest.sh`) | `conveyor/tests/fulltest.test.sh` | `fullbigcases` | Release Tier | fails without the fix, passes with it | passes, 78 s |
| 15 | `d0f94937d` | A card's copy of the sh-accel loader and the checkout's copy sourced each other until bash ran out of stack (`conveyor/tools/sh-accel/load.sh`) | `conveyor/tests/shaccel.test.sh` | `shaccelchain` | Card Spine | fails when the fix is taken out on main, passes with it. On main, the name check of `0559eddcb` (row 17) also passes over a loader whose path ends in `tools/sh-accel/load.sh`, so the case's check of a copy at that path still passes. Its check of a copy at another path (`copy.sh`), made BASH_ENV before the checkout's loader is sourced, fails with the `CONVEYOR_SH_ACCEL_LOADER` check taken out: the child bash crashes with exit 139 | passes, 3 s |
| 16 | `e504373c4` | A card that loaded the loop's copy of the code dropped the names the loop had read (`conveyor/lib/install.sh`) | `conveyor/tests/switchlight.test.sh` | `cardloadnames` | Release Tier | fails without the fix, passes with it | passes, 30 s |
| 17 | `0559eddcb` | A second copy of the sh-accel loader was kept as the file to run after, so a child shell ran the copies with no end (`conveyor/tools/sh-accel/load.sh`) | `conveyor/tests/shaccel.test.sh` | `shaccelchain` | Card Spine | fails without the fix, passes with it | passes, 3 s |
| 18 | `620591933` | The snapshot marked its notes as said when the caller's stderr was `/dev/null` (`conveyor/lib/snapshot.sh` and others) | `conveyor/tests/recwriters.test.sh` | `recmovedsnapquiet` | Release Tier | fails without the fix, passes with it | passes, 56 s |
| 19 | `e59350a44` | A push block still said it waits for a fix after the fix had landed (`conveyor/pylib/snapshot/snapneeds.py`) | `conveyor/tests/pushblockfix.test.sh` | `pushblockneeds` | Release Tier | fails without the fix, passes with it | passes, 44 s |
| 20 | `54d63dff3` | The turn read `took` as a count when it was not an associative array (`conveyor/lib/run.sh`) | `conveyor/tests/healskinds.test.sh` | `kindsturntook` | Release Tier | fails without the fix, passes with it | gone: only test fixtures left `took` unset, so the check and its case were taken out, and the fixtures (`kturn()` and the `turnask()` cases) now set `took` |
| 21 | `af5df64fa` | The release check ran on the daemon's main, not the snapshot's (`conveyor/pylib/snapshot/release.py`) | `conveyor/pylib/tests/test_snapshot_checkrun.py` | `test_the_command_runs_on_the_snapshots_main_not_the_daemons` | Release Tier | fails without the fix, passes with it | passes, 1 s |
| 22 | `af5df64fa` | The pick judged a no-issue card on issues the plan had not read (`conveyor/lib/pick.sh`, `conveyor/lib/pickplan.sh`) | `conveyor/tests/pickplan.test.sh` | `pickplannoissue` | Release Tier | fails when the fix is taken out on main, passes with it. On main, with the `planissueas()` condition taken out of the no-issue pick in `pickrun()` (`conveyor/lib/pick.sh`), the second pick on the turn's plan, with #7's body changed since the plan, says `issue` and not `judged` | passes, 30 s |
| 23 | `70e8b3279` | The bench part kept a runs key that did not change when the runs file was archived (`conveyor/pylib/snapshot/bench.py`) | `conveyor/tests/swebenchruns.test.sh` | `swerunskey` | Release Tier | fails without the fix, passes with it | passes, 22 s |
| 24 | `ccab13aab` | The setup had no reason for two control keys that no row sets (`.claude/dashboard/parts/rules-setup.js`) | `.claude/scripts/__tests__/dashboard-view.ct2-onboard-rows.test.mjs` | `v2 Setup: each key of control-defaults.json is set by a Rules panel row or in NOT_ASKED with a reason` | Release Tier | fails without the fix, passes with it | passes, 28 s |
| 25 | `ccab13aab` | A refresh of the Tests panel did not keep its Show more box in place, so the panel was not drawn again in place (`.claude/dashboard/parts/tests-rows.js`) | `.claude/scripts/__tests__/dashboard-inplace.test.mjs` | `tests: a refresh changes each kept row's text in place, and adds and takes out only the rows that came or left` | Release Tier | fails without the fix, passes with it | passes, 5 s |
| 26 | `590073a54` | A Board run from its release folder, which has no `conveyor/lib/paths.sh`, died before it served a page (`.claude/scripts/dashboard_server_patterns.py`) | `.claude/scripts/__tests__/dashboard-server-patterns.test.py` | `test_release_folder_has_no_efforts` | Release Tier | fails without the fix, passes with it | gone: #3812 moved `EFFORTS` to `conveyor/lib/efforts.json` (bundled with standalone Board installs, failing closed when missing) and replaced this case with `test_release_folder_loads_bundled_efforts_and_fails_closed` |
| 27 | `590073a54` | One `--publish` ran jq 4 times, not at most 3: it read `update.json` in a jq run of its own (`.claude/scripts/dashboard_panels.sh`) | `.claude/scripts/__tests__/dashboard.test.sh` | whole file (its check that one `--publish` runs jq at most 3 times) | Release Tier | fails without the fix, passes with it | passes, 5 s |
| 28 | `590073a54` | `watch-limit.sh` replaced the caller's `PYTHONPATH`, so the watcher's 429 answer was not asked once and kept (`conveyor/foreman/watch-limit.sh`) | `.claude/scripts/__tests__/dashboard-limit-wait.test.sh` | whole file (its check that the 429 is asked once and kept) | Release Tier | fails without the fix, passes with it | passes, 3 s |
| 29 | `dc7ebb76d` | A decision on a card with no GitHub issue took the records lock twice and waited for ever (`conveyor/lib/decision.sh`) | `conveyor/tests/decisionkept.test.sh` | `decidekept` | Release Tier | hangs without the fix until its 200 s limit, passes with it | passes, 9 s |
| 30 | `6bdcb1004` | A test map that jq could not read stopped the run with no line that named the break (`.conveyor/test-changed.sh`) | `.conveyor/test-changed-lines.test.sh` | whole file | Retired | fails without the fix, passes with it | passes, 71 s |

These code changes of `590073a54` are not regressions, so the table has no row for them:

- `.claude/dashboard/parts/tests-debug.js`: the Debug run chip says `passed` in place of `pass`. The same commit changed
  the test to expect the new text, and no other test fails with the old text.
- `.claude/dashboard/panels/release.js`: only comments changed.
- `.claude/scripts/dashboard_server_handler.py`: GET /work and the tuning and performance reads call
  `Handler.health_read(self, …)` in place of `self.health_read(…)`, and `health_read` does the same for `dash_read` and
  `send_read`. The server sends each request to a `Handler`, which had these methods before the commit too, so a real
  request did not fail. Only the stand-in `Page` of `.claude/scripts/__tests__/dashboard-server-feed.test.sh` has no
  such methods, and only that test failed.
- `.claude/scripts/dashboard.sh`: the check in `.claude/scripts/__tests__/hostfile.test.sh` took the `.host` key of
  `stream-alive.json` for a read of the host file. The code was correct. The commit wrote the same filter in a form
  that the check does not match.

## The `[P0]` commits

| # | Commit | What broke | Test file on main | Case | Layer | Replay | On main |
|---|---|---|---|---|---|---|---|
| 1 | `0d7bb3649` | The review gate still trusts a mark the card session can write | `conveyor/tests/lint.test.sh` | `lintstopforged` | Release Tier | fails without the fix, passes with it | passes, 10 s |
| 2 | `429038f92` | `release` can push unchecked saved notes after the repository becomes public during the suite | `conveyor/tests/releaseprivate.test.sh` | `relturnspublic` | Release Tier | fails without the fix, passes with it | passes, 4 s |
|  | `429038f92` | (same commit) | `conveyor/tests/privacy.test.sh` | `privmodefresh` | Card Spine | fails without the fix, passes with it | passes, 39 s |
| 3 | `36e59535e` | The authenticator QR request still uses the current cookie instead of the account that started setup | `.claude/scripts/__tests__/dashboard-handlers-users.test.py` | `test_the_qr_for_another_user_than_the_login_is_refused` | Card Spine | fails without the fix, passes with it | passes, 4 s |
| 4 | `8dad41510` | Account checks the last displayed user, not the user who made the request | `.claude/scripts/__tests__/dashboard-handlers-users.test.py` | `test_a_write_for_another_user_than_the_login_is_refused` | Card Spine | fails without the fix, passes with it | passes, 4 s |
| 5 | `ceb2f62cc` | `plan-drop` still accepts approval for a different file inside double backticks | `conveyor/pylib/tests/foreman/test_filing_plan.py` | `test_a_name_quoted_inside_another_quoted_name_is_no_yes` | Release Tier | fails without the fix, passes with it | passes, 1 s |
| 6 | `2de6c914f` | `plan-drop` still accepts approval for a different plan | `conveyor/pylib/tests/foreman/test_filing_plan.py` | `test_a_name_inside_a_longer_quoted_name_is_no_yes` | Release Tier | fails without the fix, passes with it | passes, 1 s |
| 7 | `90a2140b9` | A revoked Board session can still remove a note from the build machine | `.claude/scripts/__tests__/dashboard-handlers-users.test.py` | `test_plugin_note_rechecks_its_login_after_the_body` | Card Spine | fails without the fix, passes with it | passes, 4 s |
| 8 | `242e72974` | Project code can still make a failing file pass | `conveyor/tools/reporters/conveyor_pytest_worker.test.py` | `test_project_code_holds_no_stream_descriptor` | Card Spine | fails without the fix, passes with it | passes, 1 s |
| 9 | `d8932e51f` | A retried slice can still read unapproved edits from a collaborator’s closed umbrella if an earlier pick already deleted the saved release text | `conveyor/tests/parentbrief.test.sh` | `parentcollab` | Card Spine | fails without the fix, passes with it | passes, 9 s |
| 10 | `1cf18b8e4` | The pytest pool still shares its result stream with project code | `conveyor/tools/reporters/conveyor_pytest_worker.test.py` | `test_conftest_cannot_forge_end_line` | Card Spine | fails without the fix, passes with it | passes, 1 s |
| 11 | `109b7233d` | F2 still lets `gh` submit a body the hook did not check | none | none | No fault | no code to put back: the commit adds only a comment, which records that the owner left this gap open (see "Commits with no fault to catch") | none |
| 12 | `8960573d7` | A retried split part can still get an outside author’s unapproved title | `conveyor/tests/slicesrelbody.test.sh` | `slicesrelbodysplit` | Release Tier | fails without the fix, passes with it | passes, 5 s |
|  | `8960573d7` | (same commit) | `conveyor/tests/splitrevive.test.sh` | `splitreviverelkept` | Release Tier | fails without the fix, passes with it | passes, 12 s |
| 13 | `1e19e0658` | A collaborator can still get an unmeasured issue released when the owner only fixes a typo | `conveyor/tests/benefit.test.sh` | `benefitowner` | Card Spine | fails when the fix is taken out on main, passes with it. The commit's word rule and its case are gone from main (`7ee36eb0d`). On main, `benefitadded()` in `conveyor/lib/benefit.sh` gives an owner's edit as a new line only when it keeps each line of the version before. With that condition taken out, `benefitowner` fails on its issue where the owner fixes a typo in the word Benefit of a collaborator's line | passes, 18 s |
| 14 | `c7338d21d` | The newline fix can still scan the wrong directory | `conveyor/tests/antigravity-opt.test.sh` | `agyserenano` | Release Tier | fails without the fix, passes with it | passes, 20 s |
| 15 | `5811f9bbf` | Serena can still follow a symbolic link outside the read-only session’s folders | `conveyor/tests/antigravity-opt.test.sh` | `agyserenano` | Release Tier | fails without the fix, passes with it | passes, 20 s |
| 16 | `bcfd23f8b` | `noshell()` can still put a host file in an Antigravity, Claude or OpenCode review prompt | `conveyor/tests/reviewprompt.test.sh` | `reviewagentshop` | Release Tier | fails when the fix is taken out on main, passes with it. On main, with the compare of the open file to the path's target by `-ef` put back in `noshell()` (`conveyor/lib/review.sh`) in place of the walk by device and inode, the case fails: an `AGENTS.md` that links through `RULES.md`, a regular file only while the path resolved, to a file outside the worktree is not refused | passes, 47 s |
| 17 | `7052a3d8b` | The active builder file tools can bypass `.agents/` protection through a symlink | `conveyor/tests/antigravity-hooks.test.sh` | `agyhookslink` | Release Tier | fails without the fix, passes with it | passes, 65 s |
| 18 | `439737534` | The filing hook can mistake a GitHub issues URL for an output filename | `conveyor/foreman/files.test.sh` | whole file | Card Spine | fails without the fix, passes with it | passes, 16 s |
| 19 | `04dd33ef9` | The guard can still screen only part of a patch | `conveyor/tests/opencode.test.sh` | `opencodepatchodd` | Release Tier | fails without the fix, passes with it | passes, 67 s |
| 20 | `6d1b6e59b` | The v2 patch guard lets OpenCode apply file changes that the guard never sees | `conveyor/tests/opencode.test.sh` | `opencodepatchodd` | Release Tier | fails without the fix, passes with it | passes, 67 s |
| 21 | `4f6fdb2b2` | Undo of a lower cap can still erase lanes before the host checks them | `.claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs` | `Rules lanes: Undo of a lower cap puts back the lanes it dropped` | Release Tier | fails without the fix, passes with it | passes, 31 s |
| 22 | `184c8ca58` | An Antigravity review can receive host files that its read-only guard would refuse | `conveyor/tests/reviewprompt.test.sh` | `reviewagentslink` | Release Tier | fails when the fix is taken out on main, passes with it. On main, with `noshell()` (`conveyor/lib/review.sh`) put back to read `AGENTS.md` by its path with no check, the case fails: an `AGENTS.md` that links to a file outside the worktree is not refused | passes, 47 s |
| 23 | `4f1c8f093` | Undo cannot restore lane kinds that a starting shape erased after the Board last refreshed | `.claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs` | `Rules lanes: a starting shape sends every lane drawn, and its Undo only the lanes it changed` | Release Tier | fails without the fix, passes with it | passes, 31 s |
| 24 | `659543baa` | `relyes()` can still count an outside author’s duplicate as a fresh approval when the released revision was deleted | `conveyor/tests/startrule.test.sh` | `startoutyes` | Release Tier | fails without the fix, passes with it | passes, 117 s |
| 25 | `87b025365` | Editing Card 1 can still erase Card 3’s Test fixes setting without Undo | `conveyor/tests/cardlanes.test.sh` | `lanesedit` | Release Tier | fails without the fix, passes with it | passes, 39 s |
| 26 | `ae8d96b3e` | Undo overwrites saved lanes that changed after the edit | `conveyor/tests/cardlanes.test.sh` | `lanesfrom` | Release Tier | fails without the fix, passes with it | passes, 39 s |
|  | `ae8d96b3e` | (same commit) | `.claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs` | `Rules lanes: Undo of a Lanes change sends nothing once the lanes changed after it` | Release Tier | fails without the fix, passes with it | passes, 31 s |
| 27 | `6712714fe` | Editing Lanes can now erase a saved lane past the current Cards at once without Undo | `.claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs` | `Rules lanes: at 2 cards at once, a change and its Undo keep the lanes saved past them` | Release Tier | fails without the fix, passes with it | passes, 31 s |
|  | `6712714fe` | (same commit) | `.claude/scripts/__tests__/dashboard-view.ct2-onboard-rows.test.mjs` | `v2 Setup: Factory default and a Lanes edit at cap 2 keeps Card 3 saved past it` | Release Tier | fails without the fix, passes with it | passes, 28 s |
| 28 | `5196a6e5d` | Editing Card 1 in setup deletes Card 3’s Test fixes setting without Undo | `.claude/scripts/__tests__/dashboard-view.ct2-onboard-rows.test.mjs` | `v2 Setup: a preset's Cards at once 2 and a Lanes edit at cap 2 keep Card 3's Test fixes saved past the cap` | Release Tier | fails when the fix is taken out on main, passes with it. The commit's cap rule in `onbLaneCap()` no longer guards this on main: Setup now draws Lanes at the cap in force for a preset, and a Lanes change sends only the lanes it changes (`['edit', …]`, `sendLanes` in `.claude/dashboard/parts/rules-lanes.js`), so the host keeps Card 3. With that send put back to the whole list drawn, the case fails: under Careful at cap 2, GitHub issues on Card 1 sends `lanes '[["issue"],[]]'`, the send of the finding's proof, and Card 3's Test fixes is lost | passes, 28 s |
| 29 | `50845fa81` | Editing Lanes under Careful still deletes Card 3’s Test fixes setting without Undo | `.claude/scripts/__tests__/dashboard-view.ct2-setup-preset.test.mjs` | `Setup preset: a drop on Lanes sends every lane of the Cards at once in force, not of a preset's` | Release Tier | fails without the fix, passes with it | passes, 15 s |
| 30 | `9f13643bd` | `relyes()` can count an outside author's approval after the owner removes their own | `conveyor/tests/startrule.test.sh` | `startoutyes` | Release Tier | fails when the fix is taken out on main, passes with it. The commit changes only the test: the rule it pins was in `relyes()` (`conveyor/lib/relfix.sh`) already. There an owner's save that removes a copy of a line takes off one of the owner's copies first. With that step taken out (an owner's removal takes off none), `startoutyes` fails: n5 adds an approval line, the owner adds the same line and then removes one copy, and n5's copy counts as the owner's yes | passes, 117 s |
| 31 | `cad8a9812` | The guard misses an unquoted here-document when Bash joins the two halves of its opener | `.claude/hooks/__tests__/machine-service-guard.test.sh` | whole file | Card Spine | fails without the fix, passes with it | passes, 5 s |
| 32 | `9a86b2cd5` | The guard can miss a live substitution in an unquoted here-document | `.claude/hooks/__tests__/machine-service-guard.test.sh` | whole file | Card Spine | fails without the fix, passes with it | passes, 5 s |
| 33 | `3010a958f` | An outside issue can still stop the queue without approval as a release fix | `conveyor/tests/releaselimit.test.sh` | `rellimitedited` | Release Tier | fails without the fix, passes with it | passes, 44 s |
| 34 | `06da8667d` | `testowners` can still read through a link outside the checkout | `conveyor/tests/testowners.test.sh` | `toownlinklate` | Card Spine | fails without the fix, passes with it | passes, 1 s |
| 35 | `6b2b3e5eb` | The fifth refusal can still put Codex’s raw error text in a GitHub comment | `conveyor/tests/codex.test.sh` | `codexapiswitch` | Release Tier | fails without the fix, passes with it | passes, 97 s |
| 36 | `1172e852b` | Claude can still write to the main checkout’s Git data | `conveyor/tests/testactdebug.test.sh` | `tadebug` | Release Tier | fails without the fix, passes with it | passes, 54 s |
| 37 | `d0626323e` | A Foreman can give back a blocked fast-lane landing without the owner | `conveyor/tests/branchretry.test.sh` | `branchretrylaneby` | Release Tier | fails without the fix, passes with it | passes, 68 s |
| 38 | `6d9b43a75` | A manual slice landing can publish a private term from the slice title | `conveyor/tests/branch.test.sh` | `branchprivmsg` | Card Spine | fails without the fix, passes with it | passes, 30 s |
| 39 | `8ecdfd279` | The fifth API refusal can still send Codex's raw error text to GitHub | `conveyor/tests/codex.test.sh` | `codexapiwords` | Release Tier | fails without the fix, passes with it | passes, 97 s |
| 40 | `270c74bcb` | `linksonly()` can delete `test-links.json` outside the worktree | `conveyor/tests/mainredlinkput.test.sh` | `mainredlinkputrmswap` | Card Spine | fails without the fix, passes with it | passes, 0 s |
| 41 | `9e2a343be` | `linkput()` can replace a file outside the worktree | `conveyor/tests/mainredlinkput.test.sh` | `mainredlinkputswap` | Card Spine | fails without the fix, passes with it | passes, 0 s |
| 42 | `d7f668cfc` | Public commits can expose terms from a configured privacy file when that file cannot be read | `conveyor/tests/privacy.test.sh` | `privtermsopen` | Card Spine | fails without the fix, passes with it | passes, 39 s |
| 43 | `3afbf93b2` | The lock leaves a batch card's patch at risk when `retry` and the loop end it together | `conveyor/tests/revive.test.sh` | `gonetwice` | Release Tier | fails without the fix, passes with it | passes, 209 s |
| 44 | `d8cf9f5c6` | A public rollout can publish private terms when the configured terms file is unreadable | `conveyor/tests/privacy.test.sh` | `privterms` | Card Spine | fails without the fix, passes with it | passes, 39 s |
| 45 | `983b0a8df` | Conveyor can merge a fork's pull request with its own credentials | `conveyor/tests/landas.test.sh` | `prfork` | Card Spine | fails without the fix, passes with it | passes, 34 s |

## The candidate `test.cardSpine` list

The list holds only files whose cases this replay showed failing without a fix. A file is in the list when all of
these are true:

- Its rows show "fails without the fix, passes with it", or "fails when the fix is taken out on main, passes with
  it", for a `[P0]` commit, or for two or more commits.
- Its cases ran in 45 s or less on main in the run above.
- It is a test file that the card's test runner runs by name (`*.test.sh`, `*.test.mjs` or `*.test.py`). A module
  under `conveyor/pylib/tests/` runs only through `conveyor/unit/unit.test.sh`, so it stays in the Release Tier.

```json
{
  "test": {
    "cardSpine": [
      ".claude/hooks/__tests__/machine-service-guard.test.sh",
      ".claude/scripts/__tests__/dashboard-handlers-users.test.py",
      ".claude/scripts/__tests__/dashboard-view.ct2-onboard-rows.test.mjs",
      ".claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs",
      ".claude/scripts/__tests__/dashboard-view.ct2-setup-preset.test.mjs",
      "conveyor/foreman/files.test.sh",
      "conveyor/tests/antigravity-opt.test.sh",
      "conveyor/tests/benefit.test.sh",
      "conveyor/tests/branch.test.sh",
      "conveyor/tests/cardlanes.test.sh",
      "conveyor/tests/landas.test.sh",
      "conveyor/tests/lint.test.sh",
      "conveyor/tests/mainredlinkput.test.sh",
      "conveyor/tests/parentbrief.test.sh",
      "conveyor/tests/pickplan.test.sh",
      "conveyor/tests/privacy.test.sh",
      "conveyor/tests/releaselimit.test.sh",
      "conveyor/tests/releaseprivate.test.sh",
      "conveyor/tests/shaccel.test.sh",
      "conveyor/tests/slicesrelbody.test.sh",
      "conveyor/tests/splitrevive.test.sh",
      "conveyor/tests/testowners.test.sh",
      "conveyor/tools/reporters/conveyor_pytest_worker.test.py"
    ]
  }
}
```

The cases of these 23 files ran for 398 s in all, one file after the other, in the run above.

These files have rows of the kind above but fail the time or runner rule, so they stay in the Release Tier:

- `conveyor/pylib/tests/foreman/test_filing_plan.py` (a `conveyor/pylib/tests/` module)
- `conveyor/tests/antigravity-hooks.test.sh` (65 s)
- `conveyor/tests/branchretry.test.sh` (68 s)
- `conveyor/tests/codex.test.sh` (97 s)
- `conveyor/tests/opencode.test.sh` (67 s)
- `conveyor/tests/reviewprompt.test.sh` (47 s)
- `conveyor/tests/revive.test.sh` (209 s)
- `conveyor/tests/startrule.test.sh` (117 s)
- `conveyor/tests/testactdebug.test.sh` (54 s)

The pilot list of issue #3000 also names `conveyor/tests/readyfirst.test.sh`, `conveyor/tests/landturn.test.sh`,
`conveyor/tests/control.test.sh`, `conveyor/tests/snapshot.test.sh` and `conveyor/tests/guardhold.test.sh`. No row of
this replay names them, so they are not in the candidate list. The pack's `test.cardSpine` now keeps
`conveyor/tests/landturn.test.sh`, `conveyor/tests/snapshot.test.sh`, `conveyor/tests/guardhold.test.sh`,
`conveyor/tests/corestate.test.sh` and 12 of the 23 candidate files. The four files in rows 1, 2 and 12 of the
`[P0]` table are in the Release Tier. Nine other files (the two remaining pilot
files `conveyor/tests/readyfirst.test.sh` and `conveyor/tests/control.test.sh`, plus
`conveyor/tests/antigravity-opt.test.sh`, `conveyor/tests/cardlanes.test.sh`, `conveyor/tests/pickplan.test.sh`,
`conveyor/tests/releaselimit.test.sh` and the three `dashboard-view.ct2-*.test.mjs` candidate files) moved from
`test.cardSpine` to the Release Tier (they stay in `test.spineHelpers`).

## Files the deletion pass must keep

Issue #2995 deletes redundant `dashboard-view.ct2-rules-*.test.mjs` files. The Board files below hold cases that catch
rows above, so they are not redundant:

- `.claude/scripts/__tests__/dashboard-view.ct2-rules-lanes.test.mjs`: the Lanes Undo and lane-edit cases of 4 `[P0]` rows (`4f6fdb2b2`, `4f1c8f093`, `ae8d96b3e`, `6712714fe`).
- `.claude/scripts/__tests__/dashboard-view.ct2-onboard-rows.test.mjs`: the setup cases of `6712714fe`, `5196a6e5d` and `ccab13aab`.
- `.claude/scripts/__tests__/dashboard-view.ct2-setup-preset.test.mjs`: the preset Lanes case of `50845fa81`.

The owner kept these Release-Tier files too, after the replay: each one caught a failure on main in the day before
the test reset (issue #3001).

- `.claude/scripts/__tests__/dashboard-view.ct2-keep-place.test.mjs`
- `.claude/scripts/__tests__/dashboard-view.ct2-measure.test.mjs`
- `.claude/scripts/__tests__/dashboard-view.ct2-layout.test.mjs`
- `.claude/scripts/__tests__/dashboard-view.ct2-page-panels.test.mjs`
- `.claude/scripts/__tests__/dashboard-view.ct2-page-states.test.mjs`
- `.claude/scripts/__tests__/dashboard-view.ct2-tests-phone-rows.test.mjs`
- `.claude/scripts/__tests__/hostfile.test.sh`
- `hooks/units-fetch-act.test.sh`
- `conveyor/foreman/filing-cause.test.sh` (not its case `linked`, which checked the retired selection script and
  test links)
- `conveyor/foreman/filing-target.test.sh`
- `conveyor/foreman/filing-hook.test.sh`
- `conveyor/tests/rerunkept.test.sh`
- `conveyor/tests/review.test.sh`

## Commits with no fault to catch

- `109b7233d` (`[P0]` 11): the commit adds only a comment, in `conveyor/foreman/filing-cause.sh`. The comment records
  that the owner left this gap open: `gh` opens the body file again after the filing hook ends, so a file swapped or
  rewritten after that point reaches `gh` unchecked. The commit fixed no fault, so no test can fail without it. A
  deletion pass has no case to keep for it. The race cases of `conveyor/pylib/tests/foreman/test_filing_cause.py`
  check a change while the hook reads the file.
