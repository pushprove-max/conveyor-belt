# SPDX-License-Identifier: Apache-2.0
# The control record, whole: the file's keys over CTL0's, so a record written before a key existed still reads.
# mode is run, pause or stop; cap, guard and guard5h are a number or null; held is issue numbers, order issue numbers and card ids (a card id is a string, CARDIDRE); now (`control now`) is at most NOWMAX issue numbers and card ids of cards with no GitHub issue (a string, CARDIDRE that ends in -0), and nowAsked null or how many `control now` asks it took, and nowAt null or each issue of now's nowAsked at its latest ask (adopted()); rules.never is
# the area labels never built, rules.healsdays the days an entry of the self-heals list may go unfixed and unseen before it leaves the list (healsexpire(), lib/heals.sh; a whole number from 1 to 3650, 30 at first), rules.batchsize the most entries one batch card of the self-heals list holds (healsbatchmax(), lib/heals.sh; a whole number from 1 to 20, 10 at first),rules.followupdepth the rule Follow-up depth, the follow-up depth cap (MAX_DEPTH: fudepthcap(), lib/paths.sh; a whole number from 1 to 5, 3 at first), rules.blockrun how many cards blocked in a row pause the loop's picks (blockhold(), lib/blockrun.sh; a whole number from 0, off, to 100, 3 at first), rules.cardusd and rules.issueusd the dollars a card, and all the cards of one issue, may spend before a session does not start and the card is blocked (usdstop(), lib/records.sh; a whole number from 1 to 100000, 0 for off, 10 and 25 at first; usdraise, absent at first, maps an issue to the whole dollars from 1 to 100000 that replace both for it: usdraise() in commands/retry.sh, `retry <issue> --usd`),rules.push whether a card that lands is pushed (off: land only, owed()), rules.visible whether a visible change
# needs the owner's yes (yesrule()), rules.lint the rule Lint check (lintgate(), lib/lint.sh), rules.failfast the rule Stop a card's tests at the first failure (failfast(), lib/testrun.sh), rules.teststeponly the rule Only the Test step runs tests (teststeponly(), lib/prompts.sh), rules.testskip the rule Skip the Test step (testskip(), lib/testrun.sh), rules.pushbatch the rule Push after a combined test run (pushbatch(), lib/push.sh), rules.pushbatchwhen when its run starts (a number of landings or a UTC time of day, batchdue()), rules.pushbatchtests which tests it runs (linked or all, pushtests(), lib/pushrun.sh), rules.flakyheld whether a flaky-test issue the engine files is held (flakypush(), lib/flaky.sh; false at first: not held), rules.docsweeps whether the loop files a docs sweep card for each area of the docs list (healssweep(), lib/heals.sh; false at first: only `conveyor.sh heals docs <area>` files one), rules.harmbatch whether the loop files a harm batch card for each area of the self-heals list with parked harm entries (healsharmbatch(), lib/healsharmbatch.sh; false at first: only `conveyor.sh heals batch <area>` files one),rules.testissues, foremanissues, followupissues, releaseissues and splitissues the Rules tab's Cards with no GitHub issue: Tests page actions, the Foreman's orders, review follow-ups, release fix cards and split parts, each On while its rule is false (testissue(), cardnew(), lib/testaction.sh; followups(), lib/followups.sh; relfixes(), lib/fulltest.sh; splitcheck(), lib/slices.sh), rules.split the rule Split large issues, off, shadow or on (splitcheck(), lib/slices.sh), rules.pick the rule Pick settings, off or on (modelpick(), lib/modelpick.sh); nightlyAsked true once a loop's start wrote the nightly run's note, and nightlyNote null or {at, reason}, that note (nightlyask()); model, reviewer and judge (the review's judge, judgeseat()) are null or {cli: the
# CLI that runs the seat (claude, codex, opencode or antigravity), model, effort (null: the seed's)}, cli left out of one that names
# a model alone (resolved by catalog or prefix: seatnow()); fix (the session that repairs review
# findings) and testFix (the one that repairs failed changed tests) are null, the card's builder, or a builder seat of
# their own, as model is (seat()); tests (the Tests seat, the test actions'
# sessions: testaction(), lib/testaction.sh) is null or {cli, model, effort}, always with its CLI; cards holds the
# per-card seats by issue number ({"<issue>": {builder, reviewer, judge}}, each left out or {model, effort (null: the
# project's)}, `control card`), which that issue's card runs on in place of the project's (seat(), SEATCARD);
# judgeSkipP01 skips reviews with a P0 or P1 finding. judgeOn enables the judge (judged()),
# judgeAlways names the finding kinds it always accepts and judgeRare
# the levels (P2 or P3, none by default) at which it may decline a finding as a rare case (judgerare()); judgeLight
# is null (the default: off) or the light judge {cli, model, effort (none: medium; agy's default for an Antigravity
# model)}, `control judge light`, which judges a
# review with no P0 finding of a change to no pipeline file in place of judge (judgelight(); judged()); heals is
# absent or the models of the Self-heals steps, {check: {first, second}, fix: {fixer, judge, second}}, each left out
# or {cli, model, effort (null: the default)} (`control heals`, healsmodel(), lib/healscheck.sh); account and
# reviewAccount are null or the name of one of the host file's accounts (ACCT, above); start is where
# the owner's new issues start, queue or held (startCollaborator, held by default, is where a collaborator's start:
# openedby, lib/paths.sh; an outside issue always starts held), startHeld the spans it was held ({from, to}: the newest issue number at each switch;
# to is null for the one in force, the last), startSeen the issues this setting has had its say on: held by adopt(),
# held by the tracker, held as a plan's parent (`CONVEYOR_HOLDBY=plan`), or released.
# handHeld lists the owner's `control hold` issues, including those that went straight to the queue.
# planHeld lists the parents held by `plan file --queue`.
# Both omit released issues. The Board does not call either kind new (handheld(), pylib/control/core.py).
# released is when the owner last released each issue the record or a label held (`control release`, the Board's
# Queue, its "Remove the label and queue it"), keyed
# by its number: foreman status shows it, so the Foreman takes the hold gone for the owner's release, not a fault. A
# hold of the issue takes its entry out, unless a split holds it as its umbrella (control hold, below); a closed issue
# keeps it, so the release still shows if the issue is reopened.
# The entry of an issue not the owner's (openedby's role collaborator or outside, lib/paths.sh) is {at, sum: the sha256
# of its body then}. RELBODIES keeps its body and title (relsums()). The changed field names who edited the body after
# the release, once the pick holds it again for that (edited(), lib/pick.sh). The owner's own issue keeps the time alone.
# filing is null, or the newest issue's number when the Foreman's filing hooks began a command that may file an issue
# (`control filing on`): while it is set, adopt() holds a follow-up opened after it too.
# depGuard is the dependency guard (true, the seed's, for a record written before it: no issue is picked while an
# issue it depends on is open) and forced the issues `control force` lets past their open dependencies while it is
# off (adopted() drops each once it lands or its issue closes). landAs is null (the pack's push.landAs) or the rule
# "Land as", main or pr (landas(), lib/push.sh). prMerge is null (the pack's push.prMerge) or the rule "Merge PR",
# button, release or idle (prmergerule(), lib/push.sh). pushCheck is null (the pack's push.check holds) or whether the run before a push runs
# (`control push-check`, over the pack's: pushcheck(), lib/pushrun.sh). pushCi is null (follows the pack's push.ci) or whether remote CI checks run on this machine (`control push-ci`). signin is null, or why the loop paused itself: a session
# whose sign-in failed, with no fallback route left (signinpause()); resume clears it. A key this copy of the engine does not know, at the top
# or in rules (one a newer copy added, while a card runs on the older copy in its worktree), is passed through
# unchecked, so a control action keeps it when it writes the record. Anything else is not a record: the reason on
# stderr and exit 1.
# The file is read at every use; what this check made of it is kept, keyed on its exact text (CTL_K), so the same
# text, a copy's too (the snapshot's), is not checked again and any other is; a record that fails is never kept. A
# read in a subshell keeps nothing: ctlread sets CTL_V in the shell that calls it, and a subshell started after it
# finds what it kept. A file with a NUL byte is checked as before and not kept (a bash variable cannot hold it).
CTL_K=()
# The record when there is no file, and each key's default where a record leaves the key out: control-defaults.json
# beside this file, one key a line, read here into CTL0 (compact). A new key is a new line there; ctlcheck gives it to
# every record that leaves it out. The defaults are the settings the plugin's own project runs on: nothing paused,
# held, ordered or excluded; new issues start in the Queue; six cards at once; no new card starts at 98% of the
# account's weekly usage (guard), with the five-hour guard off; the builder, judge and reviewer on the models in control-defaults.json, each at
# medium effort and named by its model alone, so it runs on the CLI whose catalog lists it or by prefix (one whose
# CLI is not installed does not start, and doctor names it); the
# judge reads the reviews (judgeOn) and always accepts no kind. A cap, seat or effort the record sets null is the
# seed's: six cards at once (CAP0), and for a seat the first model of the catalog in its CLI order (seed()) at
# medium effort (an OpenCode builder at none: no variant, unless the record names its effort, seatnow). The dependency guard is on: no issue is
# picked while an issue it depends on is open; nothing is forced past it. The pack's push.check says whether the run
# before a push runs (pushCheck null). A card that lands is not pushed (rules.push
# off: land only, owed()): it waits for the Board's Push landed, or for the owner to turn the rule on. A visible change needs no yes from the owner (rules.visible off; on: a card waits for a
# `Visible change approved:` line, yesrule()). The rule Stop a card's tests at the first failure is on (rules.failfast: failfast(),
# lib/testrun.sh). The rule Only the Test step runs tests is off (rules.teststeponly: a session's card rules keep their test runs, cardrules()). The rule Skip the Test step is off (rules.testskip: a card's Test step runs its tests, testskip(), lib/testrun.sh). The review rules are not set (rules.reviewsmax, reviewsmin and minorstop are left out here, as null: the pack's review.maxReviews, minReviews and minorStop hold, reviewrules()). The rule Test step is On (rules.teststep on; solo: no Test step while Cards at once is 1, testskip()). No Rules preset is in force (preset null; `conveyor.sh preset apply` sets {id, version, at, set, was}, lib/preset.sh). The rule Push after a combined test run is off (rules.pushbatch: the loop pushes each landing as it comes, pushturn()); turned on, its run starts after 2 landings (rules.pushbatchwhen) and runs the test files changed by the landings and those that failed in the last push (rules.pushbatchtests linked). The rule Lint check is on (rules.lint: the pack's lint commands run at
# the review gate, lintgate(), lib/lint.sh). rules.testissues, foremanissues, followupissues, releaseissues and splitissues are on (each of those kinds of card files a GitHub issue; off, the Rules tab's
# Cards with no GitHub issue: that kind On, its card starts with none). The rule Split large issues is on (rules.split: the judge's
# verdict on a large issue that is too big is acted on: its slices are filed, splitcheck()). The rule Pick settings is off
# (rules.pick: no card's group and builder choice is recorded, modelpick()). No Tests seat is set: no test action starts (testaction()). The project
# is not onboarded (onboarded null; `control onboarded` sets {at, rules}: when the owner finished the Board's setup and
# the rules confirmed there), so the Board opens its setup. A release suite runs its files one by one or in parallel as suiteMode says (serial; `control suite-mode`, the mode a release-prep or release-run given no flag takes), and in parallel runs at most suiteAtOnce
# test files at once, 2 (`control atonce <n>`, or Test files at once on the Rules tab; a whole number from 1; at most the test slots of the machine it runs on: relsuite(), commands/release-prep.sh). That
# suite runs on this machine (suiteMachine {kind: "local"}; `control suite-machine`, lib/suitehost.sh; a devbox's record also keeps
# setupAt, when the box's .conveyor/test-machine.sh last ran there, as each run reads it from the box: hostsetup()). Empty when
# the file cannot be read, or there is no jq (doctor says so): then no record is read.
# testsFrom (null: every run counts) is the test history's start, a UTC time (`control tests-from`, `test-settings history-start`).
# fixSession is resume (a review fix or a test fix resumes the card's warm session) or fresh (it starts a new one:
# `control fix-session`, session1() in lib/session.sh).
# buildPrompt is not in the defaults: a record without it reads as full (`control build-prompt full|lean`, buildlean()
# in lib/buildprompt.sh).
# Keep model defaults out of the control record, as pylib.control.core.defaults does.
CTL0=$(jq -c . "$CODE/lib/control-defaults.json" 2>/dev/null) || CTL0=
MODELDEFAULTS=$(jq -c '.defaults' <<<"$CTL0")
CTL0=$(jq -c 'del(.defaults)' <<<"$CTL0")
SUITESIZE='' SUITEIDLE='' SUITEDIR='' SUITEMACHINES=''
# Suite-machine defaults from control-defaults.json (defaults.suiteMachine), shared with the Board via the snapshot.
{ IFS= read -r SUITESIZE; IFS= read -r SUITEIDLE; IFS= read -r SUITEDIR; IFS= read -r SUITEMACHINES; } < <(jq -r '(.suiteMachine | (.size // ""), (.idleStop // ""), (.dir // "")), (.suiteActions.machines // "")' <<<"$MODELDEFAULTS" 2>/dev/null) || :
ctl() { local CTL_V; ctlread || return 1; printf '%s\n' "$CTL_V"; }
ctlread() { # sets CTL_V to the control record, as ctl prints it
  local t a=''
  [ -n "$CTL0" ] || { echo "conveyor: the control record's defaults, $CODE/lib/control-defaults.json, cannot be read" >&2; return 1; }
  [ -s "$CONTROL" ] || { CTL_V=$CTL0; return; }
  { IFS= read -r -d '' t; a=$?; } 2>/dev/null <"$CONTROL"
  [ "$a" = 1 ] && [ "${#CTL_K[@]}" = 2 ] && [ "${CTL_K[0]}" = "$t" ] && { CTL_V=${CTL_K[1]}; return 0; }
  if [ "$a" = 1 ]; then CTL_V=$(ctlcheck <<<"$t"); else CTL_V=$(ctlcheck "$CONTROL"); fi \
    || { echo "conveyor: $(notwhole)" >&2; return 1; }
  if [[ $CTL_V == *'"handHeld"'* && $CTL_V != *'"planHeld"'* ]]; then
    [ -s "${CONTROL%/*}/issues.json" ] || return 0
    CTL_V=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.control.__main__ parents "${CONTROL%/*}" "$REPO" <<<"$CTL_V") || return 1
  fi
  if [ "$a" = 1 ]; then CTL_K=("$t" "$CTL_V"); fi
}
# A card id in the control record's order (`control order`, testpick(), lib/testaction.sh): c<date>T<time>-<project>-<issue>.
CARDIDRE='^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$'
# prompts.sh loads first. DEPS matches the id inside a line, without the anchors.
if [ -n "${DEPS-}" ]; then DEPS=${DEPS/@CARDIDRE@/${CARDIDRE:1:-1}}; fi
# The kinds of card a lane may name (lanes, `control lanes`: lib/cardlanes.sh, cardkind()), and the most lanes the
# record keeps: a lane for each card at once, up to the cap's most (its range check in ctlcheck(), `. <= 100`, states
# the same number); a lane past them is open.
LANEKINDS='["issue","followup","test","red","release","hand","heal"]'
LANESMAX=100
# The most issues the record's now list keeps (`control now`, nowrefuse()), and so the most cards of it that run beyond
# the cap at once (nowroom()).
NOWMAX=10
# Only nowbatch sets this for the duration of a locked selection.
NOWOPEN=''
# Include the applied preset and its Undo values so neither can restore a retired pick.
PICKOLD='def oldpick: .rules? | objects | .pick | select(. == "shadow");
  def oldpicks: (., .preset?.set?, .preset?.was?, .preset?.was?.preset?.set?) | oldpick;'
PICKNOTE="Pick settings was Shadow. Conveyor reads it as Off."
ctlcheck() { # [--names] [<file>]: the record on the input, or in the file, whole, or exit non-zero
  # --names: in place of the record, the line notwhole() adds of the entries to fix (none: no line). An entry whose
  # removal alone makes the record whole is named; when none is, each entry that is not whole over the defaults, alone
  # or with any one other entry of the record (a pair that is whole only together, as start and startHeld, is not named).
  local o=(-ce) main='($d * .) | del(.picks, .pickBack, .noMockup, .rules.hiddenauthor, .rules.overlap, .rules.serena) | ((.preset?.set?.rules?, .preset?.was?.rules?, .preset?.was?.preset?.set?.rules?) | objects) |= del(.serena) | .rules = ($d.rules * .rules) | select(whole)'
  [ "${1:-}" != --names ] || { shift; o=(-r); main='def ok: try (($d * .) | .rules = ($d.rules * .rules) | whole) catch false;
    if type != "object" then "it is not a JSON object" else . as $r
      | ([keys_unsorted[] | select(. != "rules" or ($r.rules | type) != "object") | [.]] + [$r.rules | objects | keys_unsorted[] | ["rules", .]]) as $ps
      | [$ps[] | . as $p | select($r | delpaths([$p]) | ok)] as $one
      | (if $one != [] then $one else [$ps[] | . as $p
          | select(any($ps[]; reduce ($p, .) as $q ({}; setpath($q; $r | getpath($q))) | ok) | not)] end)
      | map(join(".") | gsub("[^A-Za-z0-9_.-]"; "?")) | select(length > 0)
      | "check \(if length == 1 then "the entry" else "the entries" end) \(.[:5] | join(", "))\(if length > 5 then ", and more" else "" end)" end'; }
  # The cap's most (`.cap ... . <= 100`) is LANESMAX's number: a lane for each card at once.
  jq "${o[@]}" --argjson d "$CTL0" --arg cid "$CARDIDRE" --argjson lk "$LANEKINDS" --argjson lm "$LANESMAX" --argjson nm "$NOWMAX" "$PICKOLD"'def whole: (.mode | IN("run", "pause", "stop")) and (.pauseUntil == null or (.pauseUntil | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") and (try fromdate catch null) != null)) and (.cap == null or (.cap | type == "number" and . >= 1 and . <= 100 and . == floor))
      and (.lanes == null or (.lanes | type == "array" and length <= $lm and all(type == "array" and all(IN($lk[])) and length == (unique | length))))
      and (.laneLend == null or (.laneLend | type == "boolean"))
      and (.usdraise == null or (.usdraise | type == "object" and all(to_entries[]; (.key | test("^[1-9][0-9]{0,8}$")) and (.value | type == "number" and . >= 1 and . <= 100000 and . == floor))))
      and (.guard == null or (.guard | type == "number" and . >= 1 and . <= 100))
      and (.guard5h == null or (.guard5h | type == "number" and . >= 1 and . <= 100 and . == floor))
      and (.codexGuard == null or (.codexGuard | type == "number" and . >= 1 and . <= 100 and . == floor))
      and (.codexGuard5h == null or (.codexGuard5h | type == "number" and . >= 1 and . <= 100 and . == floor))
      and (.held | type == "array" and all(type == "number"))
      and (.now | type == "array" and length <= $nm and all((type == "number" and . >= 1 and . == floor) or (type == "string" and test($cid) and endswith("-0"))) and length == (unique | length))
      and (.nowAsked == null or (.nowAsked | type == "number" and . >= 1 and . == floor))
      and (.nowAt == null or (.nowAt | type == "object" and all(to_entries[]; (.key | test("^[1-9][0-9]{0,8}$")) and (.value | type == "number" and . >= 1 and . == floor))))
      and (.nowSince == null or (.nowSince | type == "object" and all(to_entries[];
        (.key | test("^[1-9][0-9]{0,8}$") or (test($cid) and endswith("-0"))) and (.value | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")))))
      and (.order | type == "array" and all(type == "number" or (type == "string" and test($cid))))
      and (.pushCheck == null or (.pushCheck | type == "boolean"))
      and (.pushTestsOn | IN("local", "actions"))
      and (.pushCi == null or (.pushCi | type == "boolean"))
      and (.cardChecksWorkflow == null or (.cardChecksWorkflow | type == "string" and test("^\\.github/workflows/[A-Za-z0-9._-]+\\.(yml|yaml)$")))
      and (.cardChecksPaths == null or (.cardChecksPaths | type == "array" and all(type == "string" and length > 0 and (test("[\\n\\r]") | not))))
      and (.cardChecksWait == null or (.cardChecksWait | type == "number" and . >= 1 and . <= 20 and . == floor))
      and (.cardChecksRepair == null or (.cardChecksRepair | type == "boolean"))
      and (.deployChecksWorkflow == null or (.deployChecksWorkflow | type == "string" and test("^\\.github/workflows/[A-Za-z0-9._-]+\\.(yml|yaml)$")))
      and (.pushChecks == null or (.pushChecks | type == "array" and all(type == "string" and length > 0 and (test("^\\s|[\\n\\r]") | not))))
      and (.start | IN("queue", "held")) and (.startCollaborator | IN("queue", "held")) and (.startSeen | type == "array" and all(type == "number"))
      and (.handHeld == null or (.handHeld | type == "array" and all(type == "number")))
      and (.planHeld == null or (.planHeld | type == "array" and all(type == "number")))
      and (.filing == null or (.filing | type == "number"))
      and (.startHeld | type == "array" and all(type == "object" and keys == ["from", "to"] and (.from | type == "number") and (.to == null or (.to | type == "number"))))
      and ((.start == "held") == (.startHeld | length > 0 and (last.to == null)))
      and (.rules | (.never | type == "array" and all(type == "string")) and ([.P0, .P1, .P2, .P3, .p3fix, .followups, .push, .visible, .lint, .willcheck, .failfast, .teststeponly, .testskip, .pushbatch, .flakyheld, .docsweeps, .harmbatch, .healbatch, .nightly, .testissues, .foremanissues, .followupissues, .releaseissues, .relnotes, .splitissues] | all(type == "boolean"))
        and (.split | IN("off", "shadow", "on")) and (.pick | IN("off", "on"))
        and (.healsdays | type == "number" and . >= 1 and . <= 3650 and . == floor)
        and (.batchsize | type == "number" and . >= 1 and . <= 20 and . == floor)
        and (.followupdepth | type == "number" and . >= 1 and . <= 5 and . == floor)
        and (.blockrun | type == "number" and . >= 0 and . <= 100 and . == floor)
        and ([.cardusd, .issueusd, .dayusd] | all(type == "number" and . >= 0 and . <= 100000 and . == floor))
        and (.pushbatchwhen | type == "number" and . >= 1 and . <= 100 and . == floor or type == "string" and test("^([01][0-9]|2[0-3]):[0-5][0-9]$"))
        and (.pushbatchtests | IN("linked", "all")) and (.teststep | IN("on", "solo")) and (.p2followups | IN("queue", "hold", "batch"))
        and ([.reviewsmax, .reviewsmin] | all(. == null or (type == "number" and . >= 1 and . <= 50 and . == floor))) and (.minorstop == null or (.minorstop | type == "boolean"))
        and (.quiet == null or ((.quiet | type == "string" and test("^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$")) and ((.quiet | split("-")) | .[0] != .[1]))))
      and ([.model, .reviewer, .judge, .tests, .relnotes, .fix, .testFix] | all(. == null or (type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string")
        and (.effort == null or (.effort | type == "string")) and (.cli == null or (.cli | IN("claude", "codex", "opencode", "antigravity"))))))
      and (.tests == null or .tests.cli != null)
      and (.relnotes == null or .relnotes.cli != null)
      and (.cards | type == "object" and all(to_entries[]; (.key | test("^[1-9][0-9]{0,8}$")) and (.value | type == "object" and length > 0
        and (keys - ["builder", "reviewer", "judge"]) == [] and all(.[]; type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string")
          and (.effort == null or (.effort | type == "string")) and (.cli == null or (.cli | IN("claude", "codex", "opencode", "antigravity")))))))
      and (.audits == null or (.audits | type == "object" and all(to_entries[]; (.key | test("^(default|[a-z][a-z0-9-]{0,31})$"))
        and (.value | type == "object" and (keys - ["fallbacks", "skeptic"]) == ["model"]
          and (.model | type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string")
            and (.cli | IN("claude", "codex", "opencode", "antigravity")) and (.effort == null or (.effort | type == "string")))
          and ((has("skeptic") | not) or (.skeptic == null) or (.skeptic | type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string")
            and (.cli | IN("claude", "codex", "opencode", "antigravity")) and (.effort == null or (.effort | type == "string"))))
          and ((has("fallbacks") | not) or (.fallbacks | type == "array" and length <= 2
            and all(.[]; type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string")
              and (.cli | IN("claude", "codex", "opencode", "antigravity")) and (.effort == null or (.effort | type == "string")))))))))
      and (.judgeLight == null or (.judgeLight | type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string") and (.effort == null or (.effort | type == "string")) and (.cli == null or (.cli | IN("claude", "codex", "opencode", "antigravity")))))
      and (.heals == null or (.heals | type == "object" and (keys - ["check", "fix"]) == []
        and ((has("check") | not) or (.check | type == "object" and (keys - ["first", "second"]) == []))
        and ((has("fix") | not) or (.fix | type == "object" and (keys - ["fixer", "judge", "second"]) == []))
        and ([(.check // {}, .fix // {}) | .[]] | all(type == "object" and (keys - ["effort", "cli"]) == ["model"] and (.model | type == "string") and (.effort == null or (.effort | type == "string")) and (.cli == null or (.cli | IN("claude", "codex", "opencode", "antigravity")))))))
      and (.judgeOn | type == "boolean") and (.judgeSkipP01 | type == "boolean")
      and (.judgeAlways | type == "array" and all(type == "string"))
      and (.judgeRare | type == "array" and all(IN("P0", "P1", "P2", "P3")))
      and (.depGuard | type == "boolean") and (.forced | type == "array" and all(type == "number"))
      and (.released | type == "object" and all(to_entries[]; (.key | test("^[1-9][0-9]{0,8}$")) and (.value | type == "string" or (type == "object"
        and (keys - ["changed"]) == ["at", "sum"] and (.at | type == "string") and (.sum | type == "string" and test("^[0-9a-f]{64}$"))
        and (.changed == null or (.changed | type == "string"))))))
      and (.signin == null or (.signin | type == "string")) and (.landAs == null or (.landAs | IN("main", "pr")))
      and (.prMerge == null or (.prMerge | IN("button", "release", "idle")))
      and (.onboarded == null or (.onboarded | type == "object" and keys == ["at", "rules"] and (.at | type == "string") and (.rules | type == "array" and all(type == "string"))))
      and (.nightlyAsked == null or (.nightlyAsked | type == "boolean"))
      and (.nightlyNote == null or (.nightlyNote | type == "object" and keys == ["at", "reason"] and all(.[]; type == "string")))
      and (.suiteAtOnce | type == "number" and . >= 1 and . == floor) and (.suiteMode | IN("serial", "parallel")) and (.fixSession | IN("resume", "fresh"))
      and (.buildPrompt == null or (.buildPrompt | IN("full", "lean")))
      and (.testsFrom == null or (.testsFrom | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") and (try fromdate catch null) != null))
      and (.suiteMachine | type == "object" and if .kind == "local" then keys == ["kind"]
        elif .kind == "devbox" then (keys - ["setupAt", "box"]) == ["idleStop", "kind", "size", "tag"] and (.box == null or (.box | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]*$"))) and (.setupAt == null or (.setupAt | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))) and (.size | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]*$"))
          and (.tag | type == "string" and test("^conveyor-suite-[A-Za-z0-9._-]+$")) and (.idleStop | type == "string" and test("^[1-9][0-9]*[smh]$"))
        elif .kind == "actions" then keys == ["kind", "machines"] and (.machines | type == "number" and . >= 1 and . <= 256 and . == floor)
        else .kind == "ssh" and keys == ["dir", "kind", "target"]
        and (.target | type == "string" and test("^[A-Za-z0-9._][A-Za-z0-9._@-]*$")) and (.dir | type == "string" and test("^(~$|~/|/)") and (contains("\n") | not)) end)
      and (.preset == null or (.preset | type == "object" and (keys - ["was"]) == ["at", "id", "set", "version"] and (.id | type == "string") and (.version | type == "number")
        and (.at | type == "string") and (.set | type == "object") and (.was == null or (.was | type == "object"))))
      and ([.account, .reviewAccount] | all(. == null or (type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"))))
      and (.accountOrder == null or (.accountOrder | type == "object" and (keys - ["claude", "codex"]) == []
        and all(.[]; . == null or (type == "array" and length > 0 and length == (unique | length)
          and all(.[]; . == null or (type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")))))))
      and ((.reviewAccount != "default") or ((.accountOrder.claude | type) == "array" and (.accountOrder.claude | any(.[]; . == null))))
      and ((.accountOrder.claude | type) != "array" or .reviewAccount == null
        or (.reviewAccount as $ra | .accountOrder.claude | index($ra) != null)
        or (.reviewAccount == "default" and (.accountOrder.claude | any(.[]; . == null)))); (oldpicks = "off") | '"$main" \
    "$@" 2>/dev/null
}
# Why the record is not whole, for the operator: the file, and the entries to fix (ctlcheck --names) when it names any.
notwhole() {
  local e; e=$([ ! -s "$CONTROL" ] || ctlcheck --names "$CONTROL")
  echo "$CONTROL is not a whole control record${e:+ ($e)}; nothing is picked while it stands"
}
# The newest Claude weekly limit reading (time, pct, fiveHourAvailable), within LIMIT_OLD for telemetry
# or until reset for the guard.
# It first asks for a new one when the last asking is LIMIT_TTL old; one asker at a time, and never under the card
# records' lock (the question goes over the network). A question that fails leaves no line. With fresh (the after
# reading of a closing line) it asks whatever the age of the last asking, waiting for an asker already at it,
# unless that asker began after this call did: a card that ends within LIMIT_TTL of its before reading would
# otherwise end on that same reading and show no use of the limit. A snapshot of `watch` (GITHUB set) never asks.
# The reading is the account's in use (ACCT): each account is asked for on its own, and its line names it.
# The question has 30 s times the load factor (loadfactor(), LOADSCALE: lib/testrun.sh), as a push has its pushTimeout:
# a busy machine answers more slowly, and a question cut off leaves no reading. A fresh caller waits
# 10 s more than that for an asker already at it. Where testrun.sh is not loaded, the limit stays 30 s.
# A non-fresh check whose last asking is under LIMIT_TTL skips loadfactor() and flock in pure bash. With refresh, no
# trailing lastread() or guardlast() query runs.
reading() { # [fresh] [guard | health | ask | refresh]
  local t0=$EPOCHSECONDS asked=$LIMIT.asked${ACCT:+.$ACCT} last_asked='' skip=''
  if [ -z "$GITHUB" ]; then
    if [ "${1:-}" != fresh ] && [ -r "$asked" ] && { IFS= read -r last_asked < "$asked" 2>/dev/null || [ -n "$last_asked" ]; } \
      && [[ $last_asked =~ ^[0-9]+$ ]] && [[ ${LIMIT_TTL:-} =~ ^[0-9]+$ ]] \
      && (( LIMIT_TTL > 0 && EPOCHSECONDS >= last_asked && EPOCHSECONDS - last_asked < LIMIT_TTL )); then
      skip=1
    fi
    [ -n "$skip" ] || ( lim=$(awk -v n=30 -v f="$(loadfactor 2>/dev/null)" "${LOADSCALE:-}" 2>/dev/null) && [[ $lim =~ ^[0-9]+$ ]] || lim=30
    if [ "${1:-}" = fresh ]; then flock -w $((lim + 10)) 7 || exit 0; [ "$(cat "$asked" 2>/dev/null || echo 0)" -le "$t0" ] || exit 0
    else flock -n 7 || exit 0; [ $(($(date +%s) - $(cat "$asked" 2>/dev/null || echo 0))) -ge "$LIMIT_TTL" ] || exit 0; fi
    date +%s > "$asked"
    if [[ ${ACCT:-} == codex:* ]]; then
      cxname=${ACCT#codex:}
      cstore=0
      if [ -n "$cxname" ]; then
        cxhome=$(cxloginhome "$cxname") || exit 0
        cstore=1
      else
        cxhome=$(cxloginhome "") || exit 0
        if [ -n "${HOST:-}" ] && [ -f "$HOST" ] && declare -F ctlask >/dev/null; then
          cxd=$(ctlask codexauth host="$HOST" home="$HOME" data="$(_cx_data_dir)" st="${ST:-}" 2>/dev/null) && [ -n "$cxd" ] && cstore=1 || :
        fi
      fi
      cxcache=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/accounts
      row=$(PYTHONPATH="$CODE" timeout "$lim" python3 -S -c "$PYMOD" pylib.snapshot.hostcli codexread "$ACCT" "$cxhome" "$cxcache" "$t0" "$cstore" 2>/dev/null) || exit 0
      [ -n "$row" ] || exit 0
      prevt=$(stdb ask limit "$ACCT" 2>/dev/null | tail -n 1 | jq -r '.time // ""' 2>/dev/null || :)
      [ "$prevt" != "$(jq -r '.time // ""' <<<"$row" 2>/dev/null)" ] || exit 0
    else
      # An account the host file no longer lists has no folder to read: no reading. The default login is ~/.claude, the
      # folder a session started with no account uses (acctrun), never the one whose metadata was written last nor a
      # CLAUDE_CONFIG_DIR the engine inherited: the Board marks ~/.claude as the default.
      if [ -n "$ACCT" ]; then CLAUDE_CONFIG_DIR=$(acctdir "$ACCT") || exit 0; else CLAUDE_CONFIG_DIR=$HOME/.claude; fi
      export CLAUDE_CONFIG_DIR
      row=$(CODE=$CODE timeout "$lim" bash -c "$LIMIT_CMD" 2>/dev/null 7>&- 8>&- < /dev/null | jq -cse --arg a "$ACCT" "$GUARDRESET"'
        select(length == 1) | .[0] | (.seven_day | objects // {}) as $seven | (.five_hour | objects // {}) as $five
        | ($seven.utilization | numbers // null) as $pct
        | ($five.utilization | numbers // null) as $fpct
        | select($pct != null or $fpct != null)
        | {time: ((.readAt | select((reset? // null) != null)) // (now | todate)), pct: $pct, account: ($a | select(. != "") // null),
           resetsAt: ($seven.resets_at | strings // null), fiveHourPct: $fpct,
           fiveHourResetsAt: ($five.resets_at | strings // null)} | map_values(select(. != null))' 2>/dev/null) || exit 0
    fi
    stdb append limit <<<"$row"
    stdb keep limit 4000 2000
  ) 7>>"$LIMIT.lock"
  fi
  case ${2:-} in
    refresh) return 0 ;;
    '') lastread ;;
    *) guardlast "$2" ;;
  esac
}
# What a pick does now, from the control record ("" when it does not read) and the guard reading or weekly percent ("" for none):
# running, paused, stopped, "paused by guard", "paused by daily limit" (below), "paused: free disk <n> GB under the <floor> GB floor" (the card folder's
# free space, diskfree(), is under the pack's tunables.minFreeDiskGb; a free space that does not read pauses nothing),
# "paused by quiet hours (until <HH:MM> UTC)" (when rules.quiet is set and the UTC clock is inside that window),
# or "control record unreadable". The loop, health and the snapshot all ask here. Only a stop ends cards in flight.
# A caller that also shows the free space passes the one reading it shows (KB, "" for none), so the two agree. The floor
# is read as jq reads a number, so a floor packget gives as 1E+1 is 10 GB and shows as 10; when packget cannot read it
# (packok(): the pack's schema takes only a number of 0 or more, and gives the default), it is 3. A loop that would run, with the rule dayusd on, is "paused by daily limit" when today's spend across all of Conveyor's costs is
# 90% or more of it (daywhy(), lib/records.sh): read only then, as it prices the day's steps. A loop that would still
# run is "paused by all-projects daily limit" when the host file's dayUsd is on and the spend of all its records across all of Conveyor's costs is 90%
# or more of it (machinedaywhy(), lib/records.sh). Only new cards wait for either.
state() { # <control record> <guard reading or weekly percent> [<free KB>]
  local f fl='' s; if [ $# -ge 3 ]; then f=$3; else f=$(diskfree) || f=''; fi
  packget tunables.minFreeDiskGb fl 2>/dev/null || fl=''
  s=$(jq -rn --argjson c "${1:-null}" --argjson r "${2:-null}" --arg f "$f" --argjson fl "${fl:-3}" '
    def quietuntil:
      (.rules | objects | .quiet | strings) as $q
      | ($q | capture("^(?<s>([01][0-9]|2[0-3]):[0-5][0-9])-(?<e>([01][0-9]|2[0-3]):[0-5][0-9])$")) as $m
      | select($m.s != $m.e)
      | ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | strftime("%H:%M")) as $hm
      | select(if $m.s < $m.e then $hm >= $m.s and $hm < $m.e else $hm >= $m.s or $hm < $m.e end)
      | $m.e;
    ($fl + 0) as $fl
    | (if ($r | type) == "object" then $r else {pct: $r} end) as $p
    | (if $p.window == "five_hour" then $p.weeklyReading else $p.pct end) as $week
    | (if ($p.fiveHourReading | type) == "number" then $p.fiveHourReading
       elif $p.window == "five_hour" then $p.pct else null end) as $five
    | (if $p.cli? == "codex" then $c.codexGuard else $c.guard end) as $wt
    | (if $p.cli? == "codex" then $c.codexGuard5h else $c.guard5h end) as $ft
    | (if ($c | type) == "object" then ($c | first(quietuntil, null)) else null end) as $qu
    | if $c == null then "control record unreadable" elif $c.mode == "pause" then "paused"
    elif $c.mode == "stop" then "stopped"
    elif ($wt != null and ($week | type) == "number" and $week >= $wt)
      or ($ft != null and ($five | type) == "number" and $five >= $ft) then "paused by guard"
    elif $f != "" and ($f | tonumber) < $fl * 1048576 then "paused: free disk \($f | tonumber * 10 / 1048576 | floor / 10) GB under the \($fl) GB floor"
    elif $qu != null then "paused by quiet hours (until \($qu) UTC)"
    elif [$c.rules | objects | .dayusd | numbers | select(. > 0)] != [] then "day" else "running" end') || return
  if [ "$s" = day ]; then if daywhy "$1" >/dev/null; then s="paused by daily limit"; else s=running; fi; fi
  [ "$s" != running ] || ! machinedaywhy >/dev/null || s="paused by all-projects daily limit"
  printf '%s\n' "$s"
}
# GitHub's limit used up: the time it resets, which the pick waits for (ghwait()) and health names as its reason.
. "$HERE/lib/tracker.sh" || return 1
. "$HERE/lib/ghlimit.sh" || return 1
# The line that says the usage guard holds back the picks, with its reading and when picks resume; nothing unless the
# state (state(), above) is "paused by guard". The loop log (guardtell(), below) and health's guard.said, which
# `foreman status` prints (watch-conveyor.sh STATUS), both take it from here.
guardhold() { # <state> <selected reading>
  [ "$1" = "paused by guard" ] || return 0
  jq -r '((.cli == "codex") or ((.account // "") | startswith("codex:"))) as $cx |
    "picks held by the usage guard: \(.pct)% of \(.threshold)%; " +
    (if .window == "five_hour" then "picks resume when the five-hour reading falls under \(.threshold)% or you turn off the guard (conveyor.sh control \(if $cx then "codex-guard-5h" else "guard-5h" end) off)"
     else "picks resume when the weekly reading falls under \(.threshold)%, or the guard is set above \(.pct)% or turned off (\(if $cx then "conveyor.sh control codex-guard" else "conveyor.sh control guard, or Pause at the weekly Claude limit in Rules" end))" end)
    + (if .resetsAt then " (\(.window) resets at \(.resetsAt))" else "" end)' <<<"$2"
}
# The loop log's word on the usage guard, on the maintenance clock (turnopen(), lib/run.sh), in run()'s own variables (now, guard,
# pct) and the file GUARDTOLD (there while a hold has been said): one line as the guard starts to hold back the picks
# (guardhold()) and one as it stops, never on each wake: a hold of hours, its reading going up, is said once. The mark
# is a file, not a variable, so a loop that restarts on new code (turnrestart(), lib/run.sh), or a `run` after
# another, does not say the same hold again.
# GUARDTOLD names the window and account so a change also goes to the history, without another loop log line.
# shellcheck disable=SC2154 # run() and turnopen() supply the state and the selected reading
guardtell() { # <binding window and account> <reading>
  local binding=$1 guardrow=$2 event previous='' row
  if [ -e "$GUARDTOLD" ]; then
    previous=$(<"$GUARDTOLD") || return 1
    # Older loops marked a hold with an empty file. Learn its binding without announcing a transition.
    if [ -z "$previous" ] && [ "$now" = "paused by guard" ]; then
      echo "$binding" > "$GUARDTOLD"
      return
    fi
    event=clear
  else
    [ "$now" = "paused by guard" ] || return 0
    event=hold
  fi
  if [ "$now" = "paused by guard" ]; then
    [ "$previous" != "$binding" ] || return 0
    [ "$event" = hold ] || event=change
  fi
  row=$(jq -cen --argjson r "${guardrow:-null}" --arg event "$event" --arg prev "$previous" "$GUARDRESET"'
    now as $t | $r
    | if $event == "clear" and ($prev | startswith("five_hour ")) and .window != "five_hour" then .fiveHour else . end
    | .threshold as $threshold | {time: ($t | todate), event: $event,
      account: (.account // ($prev | split(" ")[1] | strings | select(test("^(codex:[A-Za-z0-9._-]{0,64}|[A-Za-z0-9][A-Za-z0-9._-]{0,63})$"))) // ""),
      window: (.window // (if $prev | startswith("five_hour ") then "five_hour" else "seven_day" end)),
      pct, threshold: $threshold, ageSec: (if .time then [0, ($t - (.time | reset) | floor)] | max else null end),
      state: (if .stale == false then "fresh" elif .stale and .pct >= $threshold then "stale-held" else null end),
      resetsAt}') || return 1
  stdb append guardlog <<<"$row" || return 1
  if [ "$event" = clear ]; then
    rm -f "$GUARDTOLD"
    jq -r '"conveyor: the usage guard no longer holds back the picks" +
      (if .pct then ": the \(if .window == "five_hour" then "five-hour" else "weekly" end) reading is \(.pct)% of \(.threshold)%" else "" end)' <<<"$row"
  else
    echo "$binding" > "$GUARDTOLD"
    [ "$event" != hold ] || echo "conveyor: $(guardhold "$now" "$guardrow")"
  fi
  stdb keep guardlog 2000 1000
}
# The free space of the card folder ($CARDS), in KB, as df -Pk reads it (p_dfk); fails when df gives no number.
diskfree() {
  local d; d=$(p_dfk "$CARDS") && echo "${d##* }"
}
# The model and effort a seat runs on now, as {model, effort, agent}: the control record's over the seed's. agent is
# the CLI that runs the model: the one the record names with it (cli), else the CLI whose catalog lists it, else by
# prefix (cliof() of MODELCAT). Nothing when neither the record nor the catalog names a model for the seat.
# Whether the seat's CLI and model are on this host is seatready()'s. An OpenCode model is named opencode:<provider>/<model>
# (ocmark). seatnow($s; $c) is that answer in jq, from the catalog (its input) and the control record $c.
SEATNOW="$MODELCAT"'def ocmark: if .agent == "opencode" and (.model | startswith("opencode:") | not) then .model = "opencode:" + .model else . end;
  def seatnow($s; $c): . as $a | seed($s) as $d
    | ($c // {} | .[{builder: "model", reviewer: "reviewer"}[$s]] // {}) as $o
    | (if ($o.model | type) == "string" and $o.model != ""
         and ($o.cli != null or (($a | cliof($o.model)) as $og | $og != null and ($a | has($og))))
       then $o else {} end) as $o
    | ($o.model // $d.model) as $m
    | select(($m | type) == "string")
    | ($o.cli // ($a | cliof($m))) as $g
    | select($g != null)
    | {model: $m, effort: ($o.effort // $d.effort), agent: $g} | ocmark
    | if .agent == "antigravity" or ($s == "builder" and .agent == "opencode") then .effort = ($o.effort // "") else . end
    | select((.model | type) == "string" and (.effort | type) == "string" and .agent != null);'
# Several values of one JSON object, as `jq -r .<key>` prints each, read in one jq run (each ended by a NUL), so a step
# that needs a seat's model, effort and agent starts one program, not three. Fails when the object does not read.
jqget() { # <json> <key> <variable> [<key> <variable>]...
  local j_=$1 k_=() v_=() x_=() i_; shift
  while [ $# -ge 2 ]; do k_+=("$1"); v_+=("$2"); shift 2; done
  mapfile -d '' -t x_ < <(jq -j '. as $o | $ARGS.positional[] | $o[.] | (if type == "string" then . else tojson end) + "\u0000"' \
      --args "${k_[@]}" <<<"$j_" 2>/dev/null) && [ "${#x_[@]}" = "${#k_[@]}" ] || return 1
  for i_ in "${!v_[@]}"; do printf -v "${v_[i_]}" '%s' "${x_[i_]}"; done
}
healsdefault() { # <step>
  jq -er --arg k "$1" '.heals[$k] // error("no Self-heals step \($k)")' <<<"$MODELDEFAULTS"
}
# What `heals fix` takes (healsfixentries(), lib/healsfix.sh): a finding that holds one of HEALSFIXRE, case ignored; and
# its usd an entry when the pack sets no heals.fix.estimate. Given to the snapshot as its facts healsfixre and
# healsfixest (snapfacts(), lib/snapshot.sh; its selfheals.fixable), so the Board's button offers what a run takes.
# shellcheck disable=SC2034 # read by lib/healsfix.sh and lib/snapshot.sh, which are sourced beside this file
HEALSFIXRE='comment|header says|doc says|docs say|describes' HEALSFIXEST=0.10
# The seats in force, worked out together in one call and kept, keyed on the exact text of the control record and of
# the catalog (SEAT_K).
# Within a card (SEATCARD: its issue, set by card()), the seats the record keeps for that issue (cards, `control card`)
# stand in for the project's (percard() of pylib/control/seats.py), each read when its step starts.
# A card with no judge of its own has the project's: the default judge follows the project's reviewer ($rj), not the
# card's, as the Board shows it. fixseat($c; $k; $b) is that seat in jq ($k: fix or testFix, $b the builder's seat;
# needs SEATNOW), so the benchmark's logins name the same CLI.
# shellcheck disable=SC2034 # FIXSEAT is read by bench/swe_arms.sh
FIXSEAT='def fixseat($c; $k; $b): ($c // {})[$k] as $o
  | if ($o | type) == "object" and ($o.model | type) == "string" and $o.model != "" then ([try seatnow("builder"; {model: $o})] | first) // $b else $b end;'
# pylib.control works the seats out (seats() of pylib/control/seats.py, the question seats: seatpy()).
# Fails with no output when the seat is empty. A lookup that could not be done (modelcatalog() failed, the ctlask seats
# seatpy() runs failed, or the answer was not 5 parts) fails too, with a last stderr line that names that step.
declare -gA SEAT_V=(); SEAT_K='' SEAT_JL_K='' SEAT_TS_K=''
seat() { # <builder|reviewer|judge|judgeLight|fix|testFix|tests|relnotes> [the control record, when the caller has read it]
  local a c=${2:-} x k CTL_V n=${SEATCARD:-} rc jl_m jl_rc; [ -n "$c" ] || { if ctlread 2>/dev/null; then c=$CTL_V; else c=null; fi; }
  if [ "$1" = relnotes ]; then
    a='{}'
    if jq -e '.relnotes == null' <<<"$c" >/dev/null; then
      modelcatalog a || return 1
    fi
    jq -ce --argjson defaults "$MODELDEFAULTS" --argjson cat "$a" "$SEATNOW"'
      objects | select(.rules.relnotes != false) | . as $c
      | (.relnotes // (
          $cat | (seatnow("builder"; $c).agent // $defaults.relnotes.cli) as $preferred
          | first(([$preferred] + catorder("builder"))[] as $cli
              | if $cli == $defaults.relnotes.cli and has($cli) then $defaults.relnotes
                elif $cli == "codex" and has($cli) and (.codex | length == 0)
                  then {cli: $cli, model: $defaults.relnotesCodex}
                else .[$cli][]? | select(split("/") | last | test("(^|[-:.])(luna|terra|mini|nano|haiku|flash|lite|small)([-:.]|$)"; "i"))
                  | {cli: $cli, model: .} end)
          // error("No light model found. Set the release notes seat with conveyor.sh control relnotes <cli> <model>.")))
      | {model, effort: (.effort // (if .cli == "antigravity" then "" else "low" end)), agent: .cli} | ocmark' <<<"$c"
    return
  fi
  if [ "$1" = tests ]; then
    if [ "$SEAT_TS_K" != "$c" ]; then
      SEAT_V[tests]=$(jq -ce "$SEATNOW"'select(type == "object") | .tests | select(type == "object" and (.cli | type == "string") and (.model | type == "string"))
        | {model, effort: (.effort // (if .cli == "antigravity" then "" else "medium" end)), agent: .cli} | ocmark' <<<"$c" 2>/dev/null) || SEAT_V[tests]=''
      SEAT_TS_K=$c
    fi
    [ -n "${SEAT_V[tests]:-}" ] && printf '%s\n' "${SEAT_V[tests]}"
    return
  fi
  modelcatalog a || { echo "conveyor: seat(): modelcatalog() failed: the model catalog could not be worked out" >&2; return 1; }
  if [ "$1" = judgeLight ]; then
    k=$c$'\037'$a
    if [ "$SEAT_JL_K" != "$k" ]; then
      jl_rc=0
      SEAT_V[judgeLight]=$(jq -ce --argjson c "$c" "$SEATNOW$JUDGENOW"'$c.judgeLight // null | select(type == "object" and (.model | type == "string") and .model != "")
        | judgeat(.)' <<<"$a" 2>/dev/null) || jl_rc=$?
      if [ "$jl_rc" != 0 ]; then
        SEAT_V[judgeLight]=''
        jl_m=$(jq -er 'select(type == "object") | .judgeLight | select(type == "object" and (.model | type) == "string" and .model != "") | select(.cli == null or .cli == "") | .model' <<<"$c" 2>/dev/null) || jl_m=''
        if [ -n "$jl_m" ]; then
          echo "conveyor: judgeLight names $jl_m with no CLI, and cannot tell which CLI runs $jl_m: name its CLI (${CLINAMES// /, })" >&2
          return 2
        fi
      fi
      SEAT_JL_K=$k
    fi
    [ -n "${SEAT_V[judgeLight]:-}" ] && printf '%s\n' "${SEAT_V[judgeLight]}"
    return
  fi
  # A record with no key "<issue>" keeps no seats for the card: the project's, worked out (and kept) once for all cards
  # with no pick seats of their own (PICKSEAT, PICKSEATS: seats() of pylib/control/seats.py).
  [ -n "${PICKSEAT:-}${PICKSEATS:-}" ] || [[ $c == *"\"$n\":"* ]] || n=''
  k=$n$'\037'$c$'\037'$a$'\037'${PICKSEAT:-}$'\037'${PICKSEATS:-}
  if [ "$SEAT_K" != "$k" ]; then
    mapfile -d '' -t x < <(seatpy "$a" "$c" "$n"); wait $!; rc=$?
    [ "$rc" = 0 ] || { echo "conveyor: seat(): seatpy (ctlask seats) failed with exit $rc" >&2; return 1; }
    [ "${#x[@]}" = 5 ] || { echo "conveyor: seat(): seatpy (ctlask seats) gave ${#x[@]} parts, not 5" >&2; return 1; }
    SEAT_V=([builder]=${x[0]} [reviewer]=${x[1]} [judge]=${x[2]} [fix]=${x[3]} [testFix]=${x[4]}); SEAT_K=$k; SEAT_JL_K=''; SEAT_TS_K=''
  fi
  [ -n "${SEAT_V[$1]:-}" ] && printf '%s\n' "${SEAT_V[$1]}"
}
# The seats of seat(): the builder's, reviewer's, judge's, fix's and testFix's, each as JSON ("": none) and ended by a
# NUL; nothing when they cannot be worked out.
seatpy() { # <catalog> <control record> <issue or "">
  ctlask seats a="$1" c="$2" n="$3" e="$EFFORTS" pick="${PICKSEAT:-}" picks="${PICKSEATS:-}"
}
# The model and effort the review's judge (judged()) runs on now, as {model, effort, agent}. The control record's
# judge is the one when it names a model, on its CLI (cli, else cliof()); else the first model of the catalog on
# another CLI than the reviewer's, at medium effort (an Antigravity judge: "", agy's default).
JUDGENOW='def judgeat($o): ($o.cli // cliof($o.model)) as $a | select($a != null)
    | {model: $o.model, effort: ($o.effort // (if $a == "antigravity" then "" else "medium" end)), agent: $a} | ocmark;
  def judgenow($c; $r): . as $all | ($all | del(.[$r.agent])) as $ok
    | ($c // {} | .judge // {}) as $o
    | first(if ($o.model | type) != "string" or $o.model == "" then empty
            else ($all | judgeat($o)) | select($o.cli != null or (.agent as $g | $all | has($g))) end)
      // (($ok | catmodels("judge") | first) as $m | select($m != null) | ($ok | cliof($m)) as $g | select($g != null) | {model: $m, effort: (if $g == "antigravity" then "" else "medium" end), agent: $g});'
judgeseat() { seat judge; }
# The light judge (the control record's judgeLight, `control judge light`) as {model, effort, agent}. Fails with no
# output when unset; prints an error and returns 2 when set to a model with no CLI that cannot be resolved.
judgelight() { seat judgeLight "${1:-}"; }
# The light judge seat for <worktree>, or empty when unset or lightok() does not hold.
# When lightok() holds and judgeLight is set to an unresolvable model with no CLI, prints {failed: <reason>} and returns 2.
judgelightfor() { # <worktree>
  local s rc=0 err
  lightok "$1" || return 0
  s=$(judgelight 2>"$1.jl.err") || rc=$?
  err=$(cat "$1.jl.err" 2>/dev/null) || err=''; rm -f "$1.jl.err"
  if [ "$rc" -eq 2 ]; then jq -cn --arg r "${err#conveyor: }" '{failed: $r}'; return 2; fi
  [ "$rc" = 0 ] && printf '%s\n' "$s"
  return 0
}
# The finding kinds always accepted (a JSON array), when the control record's judge is on (`control judge on`).
# Failure with false for a skipped review, with no output when off or the record does not read.
judgeon() { # [review file: skip only explicit P0/P1 marks, not the P1 default for untagged findings]
  local c
  c=$(ctl 2>/dev/null) && jq -ce --rawfile review "${1:-/dev/null}" --arg nf "${NOTFINDING:-}" '
    select(.judgeOn)
    | if .judgeSkipP01 and any($review | split("\n")[] | select(test($nf) | not);
        capture("\\[(?<p>P[0-3])\\]").p | IN("P0","P1"))
      then false else .judgeAlways end' <<<"$c"
}
# The per-CLI model catalog in force, in the variable named, from the host report for all logins.
# Worked out in one pylib.control call (catalog() of pylib/control/seats.py: catalogpy()) and kept, keyed on the
# report's text (MODELS_K).
MODELS_K=()
modelcatalog() { # <variable>
  local m_
  hostclis >/dev/null || return 1
  if [ "${#MODELS_K[@]}" = 2 ] && [ "${MODELS_K[0]}" = "$HOST_R" ]; then m_=${MODELS_K[1]}
  else
    m_=$(catalogpy "$HOST_R") || return 1
    MODELS_K=("$HOST_R" "$m_")
  fi
  printf -v "$1" '%s' "$m_"
}
catalogpy() { ctlask catalog report="$1"; } # <the host's report>

defaultmodel() { # <CLI list key> <default name>
  local cat
  if modelcatalog cat; then
    jq -er --arg c "$1" --arg m "$2" -f "$CODE/jq/defaultmodel.jq" <<<"$cat" || printf '%s\n' "$2"
  else
    printf '%s\n' "$2"
  fi
}
# A model the belt ran that has no price (docs/configuration.md, Models): the Board cannot show its cost.
# The Board lists it under Rules, Model prices, and Needs you counts it: $NOPRICE keeps {missing: [model ID]}, which
# the snapshot gives as needsYou.prices. Conveyor files no issue for it in the project's repository: a missing price
# is a gap in Conveyor's own price table or a setting of the Board, no work of the project. A Claude or Codex model
# the belt ran (an ID that starts claude- or gpt-, the built-in table's reach) that the built-in table does not price,
# whatever the owner's prices, is also noted as a plugin problem, in the Foreman's plugin-bugs.md (foremandir(); foreman/stop.sh's form),
# which the Overview's Plugin problems pane files to the plugin's repository on the owner's yes: once for each model
# whatever the loop's wakes or restarts ($NOPRICE's noted), the projects of its group (a note in that file counts) and
# a note filed or dismissed since (that folder's noprice-noted).
# Each such note's line, or the line another project of the group noted, is kept too ($NOPRICE's notes): the snapshot
# reads the models they name, and gives the notes for them as the Foreman's plugin-bugs.md holds them now (priceNotes),
# so a Board on another machine than the belt adds them to the Foreman's folder it reads.
# The models: each ID the card steps of the last 30 days ran (modelsran()), and each the Foreman or a lane ran (outsideran()).
# A model only chosen for a seat or offered by a CLI is none of them: it shows "No price" in Model prices, and asks
# nothing of the owner. Which have no price is dashboard_limit.py's (unpriced: the built-in table with the prices in
# force over it, pricesget(); an OpenCode model keeps the cost OpenCode reports, so it is never one, nor is
# codex-auto-review, the name Codex gives its own approval checks). `serve` looks once a minute
# (run()), and asks that only when the models or those prices changed since the last look that did all it had to
# (noprice.json's key). One look at a time (a lock of its own). CONVEYOR_NOPRICE_CMD, when set, runs in place of
# dashboard_limit.py unpriced, as bash -c; one that fails changes nothing.
# First, each issue an older Conveyor filed for a missing price ($NOPRICE's filed: [{model, issue, at}]) is closed, with
# a comment that the price shows on the Board now, and taken off filed, so a later look closes nothing; one GitHub
# deleted or does not find (noprice_()) is taken off filed too, unclosed; one whose close failed for any other reason
# stays on filed, tried again at the next look. No other issue is closed.
# The Foreman's folder for this project, printed, as foreman/lib.sh names it (mine, FD): for a project in a list of
# the host file's foreman.groups, the folder of that list's first project that a record names (a name no record has is
# passed over, as lib.sh and the Board pass it over), whose Foreman watches the whole group and whose plugin-bugs.md
# the Board reads; else, when the groups name a project twice (not understood: each project has its own), or when
# that project's checkout is not on this machine, this project's own.
foremandir() {
  local m
  m=$(jq -r --arg r "$REPO" '(.records | arrays | map(objects)) as $rs | (.foreman.groups | arrays) as $gs
    | select($gs | all(type == "array" and all(type == "string")) and ([.[][]] | length == (unique | length)))
    | first($gs[] | select(index([$r]))) | first(.[] as $n | $rs[] | select(.repo == $n) | .main | strings) // empty' "$HOST" 2>/dev/null)
  if [ -n "$m" ] && [ -d "$m" ] && ! [ "$m" -ef "$MAIN" ]; then
    m=$(env -u CONVEYOR_CARDS CONVEYOR_MAIN="$m" bash "$HERE/conveyor.sh" state-dir 2>/dev/null) && [ -n "$m" ] && printf '%s/foreman\n' "$m"
  else
    printf '%s/foreman\n' "${STATE%/*}"
  fi
}
# The first line of a plugin-bugs.md, as foreman/stop.sh writes it: noprice() and repeatnote() (lib/repeats.sh) put it
# over the first note of an empty file.
PLUGINNOTESHEAD='# Plugin problems the Foreman noted (for the conveyor-belt repo)'
# `conveyor.sh foreman note-drop <line>` (commands/foreman.sh): each line of the Foreman's plugin-bugs.md equal to
# <line>, as a whole line, taken out, under the lock noprice() and repeatnote() append under (noprice.lock beside it),
# so a note appended meanwhile is not lost; prints how many were taken out, 0 (no such line, or no file) not an error.
# It is for a Board on another machine to run here after its own File or Dismiss, so repeatnotesigs() (lib/repeats.sh)
# stops counting the note. Only a note line ("- ...", one line) is taken: an empty <line> would take the blank lines
# out. The new copy is made from the file with its mode (cp -p) before it is cut, so a file of private notes stays so.
notedrop() { # <line>
  local d f n
  [[ $1 == "- "* && $1 != *$'\n'* && $1 != *$'\r'* ]] \
    || { echo "conveyor: foreman note-drop takes one note line, \"- \" then its text on one line; nothing changed" >&2; return 2; }
  d=$(foremandir) && [ -n "$d" ] || { echo "conveyor: the Foreman's folder could not be found; nothing changed" >&2; return 1; }
  f=$d/plugin-bugs.md
  [ -e "$f" ] || { echo 0; return 0; }
  n=$( { flock -w 30 9 || exit 1
      n=$(grep -cxF -- "$1" "$f"); [ $? -le 1 ] || exit 1
      if [ "$n" != 0 ]; then
        cp -p "$f" "$f.drop" && { grep -vxF -- "$1" "$f" > "$f.drop"; [ $? -le 1 ]; } && mv -f "$f.drop" "$f" || { rm -f "$f.drop"; exit 1; }
      fi
      echo "$n"; } 9>>"$d/noprice.lock" 2>/dev/null) \
    || { echo "conveyor: $f could not be rewritten; nothing changed" >&2; return 1; }
  echo "$n"
}
NOPRICE=${STATE%/*}/noprice.json
NOPRICE_CMD=${CONVEYOR_NOPRICE_CMD:-'python3 "$CODE/../.claude/scripts/dashboard_limit.py" unpriced'} # run as LIMIT_CMD is (lib/paths.sh)
NOPRICE_RUN=$EPOCHREALTIME # Share the key between jobs, but check built-in prices again after a restart.
noprice() {
  local lock rc
  { exec {lock}>>"$NOPRICE.lock"; } 2>/dev/null || return 1
  flock -n "$lock" || { exec {lock}>&-; return 0; }
  noprice_; rc=$?
  exec {lock}>&-
  return $rc
}
# The model IDs, a JSON array, that the lines <command> prints ran since <since>, for noprice(): each card step that ran a
# model (SPENTSTEPS, lib/records.sh: a split judge's, a judge's, a warm or a fit call too; a failed step is its blocked
# line's spent, at that line's time) and each Foreman check, with its earlier tries on another model (alsoUsed) and its
# safety checks (approvals). A step's are the models its result names, as the Board counts them (ran(),
# dashboard_limit_pricing.py: stats.byModel, else stats.models when it names one; <synthetic>, the name of a message no
# model answered, is none), else the model it was run on; a review's is its own model. Only the lines that name a model
# are parsed, and a line that is no JSON is skipped.
# The answer is kept in <kept> while the <files> are as they were, as a record write or an expired session can leave the
# same models in use; a restart reads them again (NOPRICE_RUN).
modelsran() { # <kept> <since> <files>... -- <command...>
  local kept=$1 since=$2 files=() key out; shift 2
  while [ "$1" != -- ]; do files+=("$1"); shift; done; shift
  key=$NOPRICE_RUN$'\n'$(p_filekeys "${files[@]}") || return 1
  [ -f "$kept" ] && jq -ce --arg f "$key" --arg s "$since" '
    select(.files == $f and .since <= $s and (.first == null or .first >= $s)) | .models | arrays' "$kept" && return 0
  out=$("$@" | { grep -hF '"model' || [ $? = 1 ]; } | jq -nRc --arg f "$key" --arg s "$since" '[inputs | try fromjson catch null | objects | select((.time | strings) >= $s)] as $l
    | [(($l | map(select(.step | type == "object") | {time} + .step)) + ($l | map(select(.step | type == "string")) | '"$SPENTSTEPS"'))[]
      | .time as $t | .step as $k | (., (.alsoUsed | arrays | .[] | objects), (.stats | objects | .approvals | objects | .parts | arrays | .[] | objects))
      | ((if $k != "review" then .stats | objects | ((.byModel | objects | keys | map(select(. != "<synthetic>")) | select(length > 0)) // (.models | arrays | map(select(. != "<synthetic>")) | select(length == 1))) else empty end) // [.model])
      | .[] | strings | select(. != "" and (test("^[a-z]{2,}$") | not)) | [$t, .]]
    | {files: $f, since: $s, first: (map(.[0]) | min), models: (map(.[1]) | unique)}') \
    && printf '%s\n' "$out" > "$kept.new" && mv -f "$kept.new" "$kept" && jq -c .models <<<"$out"
}
catthere() { local f; for f in "$@"; do [ ! -e "$f" ] || cat -- "$f" || return 1; done; } # <file that may not be there>...
archran() { archsince cards "$1" && archsince retried "$1"; } # <YYYY-MM>
# The model IDs, a JSON array, this project's Foreman and lanes ran this week in sessions on this machine
# (dashboard_limit.py ran). Every project's are read in one go, at most once in 10 minutes for the machine, as a week of
# transcripts is large; what did not read is said on stderr by the read that missed it.
outsideran() {
  local d=${XDG_STATE_HOME:-$HOME/.local/state}/conveyor/outside-models
  ( umask 077; mkdir -p "$d" ) || return 1
  ( flock -w 300 9 || exit 1; umask 077
    [ -n "$(find "$d/ran.json" -mmin -10 2>/dev/null)" ] \
      || { timeout 1200 python3 "$CODE/../.claude/scripts/dashboard_limit.py" ran "$HOST" "$MAIN" "$d" "$HOME/.claude/projects" "${CODEX_HOME:-$HOME/.codex}/sessions" > "$d/ran.json.new" \
        && mv -f "$d/ran.json.new" "$d/ran.json"; } || { rm -f "$d/ran.json.new"; exit 1; }
  ) 9>>"${d%/*}/outside-models.lock" 7>&- 8>&- || return 1
  jq -ce --arg r "$REPO" '.[$r] // .project // []' "$d/ran.json"
}
# noprice()'s look, under its lock.
noprice_() {
  local p q ms k miss gaps m n l out y ran arch='[]' since st notes gone mine o='[]' rc=0 noted=() lines=() old=()
  while IFS=$'\t' read -r n m; do
    # A close that fails as the issue was deleted (HTTP 410) or is not found (HTTP 404, GraphQL's "Could not resolve to
    # an issue", gh's "issue was not found", REST's "Not Found"; in any case) can never work: the issue leaves filed all
    # the same. Any other failure keeps it, a shell's "gh: command not found" among them.
    gone=''
    out=$(gh_write issue close "$n" --comment "Conveyor no longer files an issue for a model with no price: the price now shows on the Board. When the belt runs \`$m\` with no price, the Board lists it under Rules, Model prices, and Needs you counts it until its price is added there." 2>&1 </dev/null) \
      || { grep -Eiq 'HTTP 410|was deleted|HTTP 404|could not resolve to an|(issue was|^gh:) not found' <<<"$out" && gone='found gone on GitHub'; } \
      || { echo "conveyor: #$n, the issue for the price of $m, could not be closed: ${out:0:300}" >&2; rc=1; continue; }
    jq -c --argjson n "$n" '.filed |= map(select(type != "object" or .issue != $n))' "$NOPRICE" > "$NOPRICE.new" 2>/dev/null && mv -f "$NOPRICE.new" "$NOPRICE" \
      || { rm -f "$NOPRICE.new"; echo "conveyor: #$n, the issue for the price of $m, was ${gone:-closed}, but $NOPRICE could not be written" >&2; rc=1; continue; }
    [ -z "$gone" ] || { echo "conveyor: #$n, the issue for the price of $m, is gone on GitHub: taken off the list"; continue; }
    echo "conveyor: closed #$n, Model price missing: $m (the Board shows it now)"
  done < <(jq -r '.filed | arrays | .[] | objects | select(.issue | type == "number" and . >= 1 and . == floor) | [.issue, (.model | tostring)] | @tsv' "$NOPRICE" 2>/dev/null)
  pricesget p || return 1
  # The model IDs the card steps of the last 30 days ran, and those of the Foreman's OpenCode and agy checks, lines of its
  # ledgers here (pylib/foreman/step.py). A card keeps its models when its lines go to the archive, read after the live
  # records, so a card that moves between the two reads is in one of them.
  since=$(jq -rn '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) - 30 * 86400 | todate') || return 1
  local live=("$STATE" "$RETRIED" "${STATE%/*}"/foreman/{opencode,antigravity}-spend.jsonl) board=${STATE%/*}/outside-models.json
  ran=$(modelsran "$NOPRICE.scan" "$since" "${live[@]}" -- catthere "${live[@]}") \
    && mapfile -t old < <(compgen -G "$ARCHIVE/cards-*.jsonl.gz"; compgen -G "$ARCHIVE/retried-*.jsonl.gz") \
    && { [ "${#old[@]}" = 0 ] || arch=$(modelsran "$NOPRICE.scan-archive" "$since" "${old[@]}" -- archran "${since:0:7}"); } \
    || { echo "conveyor: the models the cards ran were not checked for a price: their records do not read" >&2; return 1; }
  # The Foreman's Claude and Codex sessions and the lanes' are in those CLIs' own records: on this machine the engine
  # reads them (outsideran()), with no Board; where the Board is on another, outside-models.json has those it read
  # there (sync_outside_cost(), .claude/scripts/dashboard_limit.sh).
  [ ! -e "$board" ] || { o=$(jq -ce 'if type == "array" and all(type == "string") then . else error("not a list of model IDs") end' "$board") \
    || { echo "conveyor: the models the Foreman and the lanes ran were not checked for a price: $board does not read" >&2; return 1; }; }
  mine=$(outsideran) || { echo "conveyor: the models the Foreman and the lanes ran here were not checked for a price" >&2; return 1; }
  ms=$(jq -cn '[$ARGS.positional[][]] | unique' --jsonargs "$ran" "$arch" "$o" "$mine") || return 1
  k=$NOPRICE_RUN$'\037'$ms$'\037'$p
  st=$(jq -ce 'objects' "$NOPRICE" 2>/dev/null) || st='{}'
  [ "$k" != "$(jq -r '.key' <<<"$st")" ] || return $rc
  # miss: those with no price, the prices in force put over the built-in table (what the Board lists). gaps: those
  # that the built-in table alone does not price: the owner's price for one leaves the table's gap.
  # The check reads its input from a here-string, not a pipe: a check that ends without reading it (one that fails to
  # start) left jq writing into a closed pipe, and with SIGPIPE ignored (the loop under systemd) jq wrote "Broken pipe"
  # into the loop's output.
  q=$(jq -cn --argjson m "$ms" --argjson p "${p:-null}" '{prices: $p, models: $m}') \
    && miss=$(CODE=$CODE timeout 30 bash -c "$NOPRICE_CMD" <<<"$q" 2>/dev/null 7>&- 8>&-) && miss=$(jq -ce 'arrays | map(strings | select(. != ""))' <<<"$miss" 2>/dev/null) || return 1
  q=$(jq -cn --argjson m "$ms" '{prices: null, models: $m}') \
    && gaps=$(CODE=$CODE timeout 30 bash -c "$NOPRICE_CMD" <<<"$q" 2>/dev/null 7>&- 8>&-) && gaps=$(jq -ce 'arrays | map(strings | select(. != ""))' <<<"$gaps" 2>/dev/null) || return 1
  # A Claude or Codex model run with no built-in price and no note yet: one plugin problem each, in stop.sh's form,
  # under the header stop.sh writes, in the Foreman's folder (foremandir()). Only an ID of the built-in table's form is
  # noted: a note is one line. The projects of a group share that file, so a model another one noted there already
  # gets no second note (it is put on noted all the same). Filing or dismissing a note on the Board takes it out of
  # that file, so each model noted is also kept in noprice-noted in the same folder, one ID a line: a model on it gets
  # no second note either, though the group's other projects have it on no noted of their own. The look and the note
  # are made under a lock of the folder, so two loops of a group never both note one model; the Board's Dismiss and
  # File rewrite that file under the same lock (plugin_note(), dashboard_server_pages.py), so no note made meanwhile is lost.
  notes=$(foremandir)/plugin-bugs.md || return 1
  y=$(jq -r --argjson st "$st" '.[] | select(test("^(claude|gpt)-[A-Za-z0-9._\\[\\]-]+$")) | select(. as $m | $st.noted | arrays // [] | index([$m]) | not)' <<<"$gaps") || return 1
  if [ -n "$y" ]; then
    out=$(mkdir -p "${notes%/*}" 2>/dev/null && { flock -w 30 9 || exit 1
      while IFS= read -r m; do
        l=$(grep -m 1 -F -- " · No built-in price for $m: " "$notes" 2>/dev/null) \
          || grep -qxF -- "$m" "${notes%/*}/noprice-noted" 2>/dev/null \
          || { l=$(printf -- '- %s · card - · No built-in price for %s: the belt ran this %s model, and the built-in price table (dashboard_limit.py) has no price for it, so the Board cannot show what it costs · evidence: -' \
              "$(clock)" "$m" "$([[ $m == claude-* ]] && echo Claude || echo Codex)") \
            && { [ -s "$notes" ] || printf '%s\n\n' "$PLUGINNOTESHEAD"; printf '%s\n' "$l"; } >> "$notes"; } 2>/dev/null || continue
        grep -qxF -- "$m" "${notes%/*}/noprice-noted" 2>/dev/null || { printf '%s\n' "$m" >> "${notes%/*}/noprice-noted"; } 2>/dev/null || continue
        printf '%s\t%s\n' "$m" "$l"
      done <<<"$y"; } 9>>"${notes%/*}/noprice.lock")
    # One line a model noted: the model, a tab, then its note (none for a model on noprice-noted whose note was filed
    # or dismissed: a second line, empty, would be cut off with the output's last newline).
    while IFS=$'\t' read -r m l; do [ -z "$m" ] || { noted+=("$m"); lines+=("$l"); }; done <<<"$out"
    [ "${#noted[@]}" = "$(wc -l <<<"$y")" ] || { echo "conveyor: a plugin problem for a model with no price could not be noted in $notes" >&2; rc=1; }
  fi
  l=$(printf '%s\n' "${lines[@]}" | jq -Rsc '[splits("\n") | select(. != "")]') || return 1
  [ "$rc" = 0 ] || k=''
  jq -c --arg key "$k" --argjson m "$miss" --argjson l "$l" '.key = $key | .missing = $m | .noted = ((.noted | arrays // []) + $ARGS.positional | unique) | .notes = ((.notes | arrays // []) + $l)' \
      --args "${noted[@]}" <<<"$st" > "$NOPRICE.new" 2>/dev/null \
    && mv -f "$NOPRICE.new" "$NOPRICE" || { rm -f "$NOPRICE.new"; echo "conveyor: the models with no price could not be written to $NOPRICE" >&2; return 1; }
  return $rc
}
# progs: the CLIs doctor checks, one per line.
progs() {
  printf '%s\n' claude codex opencode
}
# The same model probe and report writer as the Board. A single probe prints its array. A refresh
# prints the host report and writes each fault to stderr so clis keeps its JSON output.
climodels() { # <cli> [count] | <fresh | due | cli> <installed CLIs>
  local CTL_V account
  ctlread && account=$(ctlacct "$CTL_V") || return 1
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.snapshot.hostcli "$HOST" "$account" "$CLIS" "$CLI_TTL" "${CLIBIN[antigravity]}" "$@"
}
# Keep reads between probes cheap, keyed on the installed CLIs and the exact report text.
# A due read retries a failed probe even within CLI_TTL. Plain reads only consult the report.
HOST_K=()
hostclis() { # [fresh | due | <cli>]
  local c k='' t='{}' a=1 x one=${1:-}
  HOST_R=''
  for c in $CLINAMES; do command -v "${CLIBIN[$c]:-$c}" >/dev/null && k+=" $c"; done
  if [ -z "$one" ] || [ "$one" = due ]; then
    [ ! -e "$CLIS" ] || { IFS= read -r -d '' t; a=$?; } <"$CLIS"
    [ "$a" = 1 ] || { echo "conveyor: cannot read $CLIS" >&2; return 1; }
    if [ "${#HOST_K[@]}" != 3 ] || [ "${HOST_K[0]}" != "$k"$'\037'"$t" ]; then
      mapfile -t x < <(jq -cn --argjson o "$t" '($o.at // 0 | floor),
        ([$ARGS.positional[] | {key: ., value: ($o.clis[.] // null)}] | from_entries)' --args $k)
      [ "${#x[@]}" = 2 ] || return 1
      HOST_K=("$k"$'\037'"$t" "${x[@]}")
    fi
    if [ -z "$one" ] || { (( HOST_K[1] + CLI_TTL > EPOCHSECONDS )) && [[ $t != *'"faults"'* ]]; }; then
      HOST_R=${HOST_K[2]}
      printf '%s\n' "$HOST_R"
      return 0
    fi
  fi
  HOST_R=$(climodels "$one" "$k") || return 1
  printf '%s\n' "$HOST_R"
}
# Whether a seat's API proxy or subscription-fallback route is locally valid (no network or paid probes).
# Returns 0 when no route is set, the role uses its own subscription login, or the route's shape and required key
# are readable locally; returns 2 with a reason on stdout otherwise.
seatrouteok() { # <role> <its seat>
  local a p w b KEY_V KEY_FROM PROXY_ROLE=builder
  case $1 in reviewer|judge|judgeLight|"light judge"|*" reviewer"|*" judge") PROXY_ROLE=reviewer ;; esac
  a=$(jq -r '.agent | strings' <<<"$2" 2>/dev/null) || return 0
  case $a in
    antigravity|opencode)
      p=$(cliproxy "$a" 2>/dev/null) || { echo "the $1 uses $a, and ${a}Proxy in $HOST could not be read"; return 2; }
      [ -n "$p" ] || return 0
      jq -e --arg r "$PROXY_ROLE" 'type == "object"
        and ((has("roles") | not) or .roles == null or (.roles | type == "object" and ((has($r) | not) or .[$r] == null or (.[$r] | IN("proxy", "api", "fallback", "subscription")))))' <<<"$p" >/dev/null 2>&1 \
        || { echo "the $1 uses $a, and ${a}Proxy in $HOST has an invalid role"; return 2; }
      w=$(proxyrole "$a" 2>/dev/null) || { echo "the $1 uses $a, and ${a}Proxy in $HOST could not be read"; return 2; }
      [ "$w" != subscription ] || return 0
      b=$(cliproxyurl "$p" 2>/dev/null) || { echo "the $1 uses $a ($w route), and ${a}Proxy in $HOST has an invalid kind or baseUrl"; return 2; }
      routekey "$p"
      if [ -z "$KEY_V" ] && { [ -z "$b" ] || jq -e '(.keyFile != null) or (.keyEnv != null)' <<<"$p" >/dev/null 2>&1; }; then
        echo "the $1 uses $a ($w route through ${b:-the API}), and the route has no readable key: $KEY_FROM"; return 2
      fi ;;
    claude|codex)
      if [ -e "$HOST" ]; then
        jq -e --arg k "${a}Proxy" 'type == "object" and ((has($k) | not) or .[$k] == null or (.[$k] | type == "object"))' "$HOST" >/dev/null 2>&1 \
          || { echo "the $1 uses $a, and ${a}Proxy in $HOST could not be read"; return 2; }
      fi
      if [ "$a" = claude ]; then p=$(claudeproxy); else p=$(codexproxyset); fi
      [ -n "$p" ] || return 0
      jq -e --arg r "$PROXY_ROLE" 'type == "object"
        and ((has("kind") | not) or .kind == null or (.kind | IN("proxy", "api")))
        and ((has("baseUrl") | not) or .baseUrl == null or (.baseUrl | type == "string" and test("^https?://[^/\\s@]+(/[^\\s]*)?$")))
        and ((has("roles") | not) or .roles == null or (.roles | type == "object" and ((has($r) | not) or .[$r] == null or (.[$r] | IN("proxy", "api", "fallback", "subscription")))))' <<<"$p" >/dev/null 2>&1 \
        || { echo "the $1 uses $a, and ${a}Proxy has an invalid kind, baseUrl, or role"; return 2; }
      w=$(proxyrole "$a" 2>/dev/null) || { echo "the $1 uses $a, and ${a}Proxy in $HOST could not be read"; return 2; }
      [ "$w" != subscription ] || return 0
      b=$(jq -r '.baseUrl // empty' <<<"$p" 2>/dev/null)
      routekey "$p"
      if [ -z "$KEY_V" ] && { [ "$(jq -r '.kind // "proxy"' <<<"$p" 2>/dev/null)" = api ] || jq -e '.keyFile != null' <<<"$p" >/dev/null 2>&1; }; then
        echo "the $1 uses $a ($w route through ${b:-the API}), and the route has no readable key: $KEY_FROM"; return 2
      fi ;;
  esac
  return 0
}
# Whether a seat ({model, effort, agent}) can start on this host: its CLI is installed (MISSING; a model the CLI
# does not list is tried, and fails in the card when the CLI cannot run it) and its local API proxy or
# subscription-fallback route is valid (seatrouteok(), no network or paid probes). Prints why not, naming the seat,
# its CLI and model or route error, and returns 1 for a missing CLI (waitable by seatwait()) or 2 for a bad route.
# The report is read again once it is CLI_TTL old (hostclis due), so `run` and `serve`, with no `watch` beside them to
# read it, never start a CLI removed longer ago than that. Why a seat's CLI is missing is kept for each seat while the
# host's report is the one it was worked out on (READY_H), so a step that asks again starts no program.
declare -gA READY_V=(); READY_H=''
seatready() { # <role> <its seat> [installed-only]
  local why h
  # missing() needs only the installed CLI names, which even a plain read checks on PATH.
  if [ "${3:-}" = installed-only ]; then
    hostclis >/dev/null || { echo "cannot read the CLI report $CLIS"; return 1; }
  else
    hostclis due >/dev/null
  fi
  h=$HOST_R
  [ "$h" = "$READY_H" ] || { READY_V=(); READY_H=$h; }
  if [ -n "${READY_V[$2]+1}" ]; then why=${READY_V[$2]}
  else why=$(jq -r --argjson h "$h" "$MISSING"'missing($h) // empty' <<<"$2" 2>/dev/null) || why=''; [ -z "$h" ] || READY_V[$2]=$why; fi
  [ -z "$why" ] || { echo "the $1 is set to $(jq -r "$MISSING"'"\(.agent) \(bare)"' <<<"$2"), and $why: the $1 does not start; set it to a CLI and model this host has (conveyor.sh control, or Rules on the Board)"; return 1; }
  why=$(seatrouteok "$1" "$2") || { echo "$why: the $1 does not start; fix the route in $HOST or the pack (conveyor.sh doctor shows the routes)"; return 2; }
}
# A step's check of its seat before its session starts (session1(), review(), judgecall()). A CLI that an update or a
# reinstall takes away for a moment must not block the card for good (issue 839): when seatready fails on a CLI that a
# report of this host has listed (its seen, or the clis of a report written before seen was, with a list for it: a
# null there meant not installed, except that engines up to v1.9 also wrote null for an installed Claude Code),
# the host's CLIs are read again SEAT_TRIES times, SEAT_PAUSE seconds apart, the card keeping its build slot. When the CLI is
# still missing, a card of the loop (LOOPCARD, cardrun()) waits in its step: its live record names the CLI (its cli
# and action) and <worktree>.idle stands, so the machine's count leaves it out (the card cap counts it), until the loop takes
# that mark away once the host's report lists the CLI again, with no look at the free slots (cliwake(), lib/run.sh); the step then starts, or waits again
# when the CLI is gone again. Outside the loop (a lane's preview review), and for a CLI that no report of this host
# has listed, it fails with seatready's reason. A clis.claude null with no claude on seen is no proof Claude Code was
# ever installed (an engine up to v1.9 wrote it for a `control` request that named claude on a host without it), so it
# gets the reads again but not the wait: on a host that never had Claude Code, no card waits for it with no end.
# A route configuration error (seatready exit 2) fails immediately with no wait or idle mark.
SEAT_TRIES=4 SEAT_PAUSE=30
seatwait() { # <role> <its seat> <worktree> <step>
  local why a i=0 at w rc
  why=$(seatready "$1" "$2"); rc=$?
  [ "$rc" != 0 ] || return 0
  [ "$rc" = 1 ] || { printf '%s\n' "$why"; return 1; }
  a=$(jq -r '.agent | strings' <<<"$2" 2>/dev/null)
  # w: seen, a report of this host listed the CLI; null, only the clis.claude null of an engine before seen.
  [ -n "$a" ] && w=$(jq -r --arg a "$a" 'if [(.seen | arrays | .[]), (.clis | objects | with_entries(select(.value != null)) | keys[])] | index($a) then "seen"
      elif $a == "claude" and ([.clis | objects | has("claude")] == [true]) then "null" else empty end' "$CLIS" 2>/dev/null) && [ -n "$w" ] \
    || { printf '%s\n' "$why"; return 1; }
  at=$(date -u +%FT%TZ)
  while [ "$i" -lt "$SEAT_TRIES" ]; do
    seatlive "$1" "$3" "$4" "$a" "$at"; i=$((i + 1)); sleep "$SEAT_PAUSE"; hostclis fresh >/dev/null
    why=$(seatready "$1" "$2"); rc=$?
    [ "$rc" != 0 ] || { rm -f "$3.live"; return 0; }
    [ "$rc" = 1 ] || { rm -f "$3.live"; printf '%s\n' "$why"; return 1; }
  done
  [ -n "${LOOPCARD:-}" ] && [ "$w" = seen ] || { rm -f "$3.live"; printf '%s\n' "$why"; return 1; }
  until [ ! -e "$3.idle" ] && why=$(seatready "$1" "$2"); do
    rc=$?; [ "$rc" = 1 ] || { rm -f "$3.live" "$3.idle"; printf '%s\n' "$why"; return 1; }
    seatlive "$1" "$3" "$4" "$a" "$at"; : > "$3.idle"
    while [ -e "$3.idle" ]; do sleep "$LIVE"; seatlive "$1" "$3" "$4" "$a" "$at"; done
  done
  rm -f "$3.live"
}
# The live record of a step that waits for its seat's CLI (seatwait()): cli names the CLI for cliwake() (lib/run.sh).
seatlive() { # <role> <worktree> <step> <cli> <since>
  jq -cn --arg s "$3" --arg at "$5" --arg a "$4" --arg r "$1" '{step: $s, at: $at, last: (now | todate), turns: 0, cli: $a,
    action: "waiting for \($a): the \($r) is set to \($a), and \($a) is not on PATH on this host now; the \($s) starts once the host'"'"'s CLIs list \($a) again"}' \
    > "$2.live.tmp" 2>/dev/null && mv -f "$2.live.tmp" "$2.live"
}
# Effective seats to validate (builder, reviewer, fix, testFix, judge, judgeLight, tests; with `cards` as $2 and
# SEATCARD unset, .cards overrides too). Emits "<role>\t<proxy_role>\t<seat_json>" lines. Callers run this in a
# subshell (process substitution or pipe) so SEATCARD and SEAT_* changes do not leak.
# Used by clis(), usedclis() and doctor() so all share one definition of the effective seats.
# When judgeLight names a model with no CLI that cannot be resolved, emits {"failed": <reason>} as its seat JSON.
seatseffective() { # [control record] [cards]
  local c=${1:-} inc=${2:-} CTL_V r n k s sr judgeon
  [ -n "$c" ] || { if ctlread 2>/dev/null; then c=$CTL_V; else c=null; fi; }
  judgeon=$(jq -r 'if type == "object" and .judgeOn == false then "0" else "1" end' <<<"$c" 2>/dev/null) || judgeon=1
  for r in builder reviewer; do
    seat "$r" "$c" >/dev/null || continue
    printf '%s\t%s\t%s\n' "$r" "$r" "${SEAT_V[$r]}"
  done
  for r in fix testFix; do
    seat "$r" "$c" >/dev/null || continue
    [ "${SEAT_V[$r]}" != "${SEAT_V[builder]:-}" ] || continue
    printf '%s\tbuilder\t%s\n' "$r" "${SEAT_V[$r]}"
  done
  if [ "$judgeon" = 1 ]; then
    for r in judge judgeLight; do
      if [ "$r" = judgeLight ]; then
        sr=0
        s=$(seat "$r" "$c" 2>&1) || sr=$?
        if [ "$sr" = 0 ]; then
          [ -n "$s" ] && printf '%s\treviewer\t%s\n' "$r" "$s"
        elif [ "$sr" = 2 ]; then
          printf '%s\treviewer\t%s\n' "$r" "$(jq -cn --arg f "${s#conveyor: }" '{failed: $f}')"
        elif [ -n "$s" ]; then
          printf '%s\n' "$s" >&2
        fi
        continue
      fi
      seat "$r" "$c" >/dev/null || continue
      printf '%s\treviewer\t%s\n' "$r" "${SEAT_V[$r]}"
    done
  fi
  if seat tests "$c" >/dev/null; then
    printf 'tests\tbuilder\t%s\n' "${SEAT_V[tests]}"
  fi
  if [ "$inc" = cards ] && [ -z "${SEATCARD:-}" ]; then
    while IFS=$'\t' read -r n k; do
      [ -n "$n" ] && [ -n "$k" ] || continue
      [ "$k" != judge ] || [ "$judgeon" = 1 ] || continue
      SEATCARD=$n
      seat "$k" "$c" >/dev/null || continue
      s=${SEAT_V[$k]}
      printf 'card %s %s\t%s\t%s\n' "$n" "$k" "$([ "$k" = builder ] && echo builder || echo reviewer)" "$s"
    done < <(jq -r 'select(type == "object") | .cards | objects | to_entries[] | .key as $n | .value | objects | keys[] | select(IN("builder", "reviewer", "judge")) | [$n, .] | @tsv' <<<"$c" 2>/dev/null)
  fi
}
# Unique CLI names used by the effective seats (seatseffective()), one per line.
usedclis() { # [control record] [cards]
  seatseffective "${1:-}" "${2:-}" | cut -f3 | jq -r '.agent | strings' 2>/dev/null | sort -u
}
# Warnings for builder or reviewer seats in control record $1 (default: read via ctlread) whose model has no CLI
# and cannot be resolved from the model catalog or by prefix (cliof()). Prints one line per seat, naming the
# seat and model and telling the owner to name its CLI; prints nothing when all resolve or have a CLI.
seatwarns() { # [control record]
  local c=${1:-} a CTL_V
  [ -n "$c" ] || { if ctlread 2>/dev/null; then c=$CTL_V; else return 0; fi; }
  modelcatalog a 2>/dev/null || return 0
  jq -r --argjson c "$c" --arg clinames "${CLINAMES// /, }" "$MODELCAT"'
    [["builder", "model"], ["reviewer", "reviewer"]][] as [$s, $k]
    | ($c | objects | .[$k] | objects) as $o
    | select(($o.model | type) == "string" and $o.model != "" and $o.cli == null)
    | select(cliof($o.model) == null)
    | "\($s) names \($o.model) with no CLI, and cannot tell which CLI runs \($o.model): name its CLI (\($clinames)); running on the default seat"
  ' <<<"$a" 2>/dev/null || return 0
}
# The preflight of plan section 6: all 7 effective seats (builder, reviewer, fix, testFix, judge, judgeLight, tests;
# when SEATCARD is set, seat() applies that card's .cards overrides) can start on this host with valid local routes
# (seatready), so the loop starts no card on a missing CLI or broken route. Unrelated .cards entries are skipped so a
# stale override from a landed issue never holds every card in the loop. Prints why not and fails; prints nothing on
# stdout when all effective seats can start.
clis() {
  local c r pr s key rc=0 CTL_V
  local -A checked=()
  if ctlread 2>/dev/null; then c=$CTL_V; else c=null; fi
  # Warm the project seats in the calling shell first (run.sh expects SEAT_V populated).
  for r in builder reviewer fix testFix judge judgeLight tests; do
    if [ "$r" = judgeLight ]; then
      seat "$r" "$c" >/dev/null 2>/dev/null || :
    else
      seat "$r" "$c" >/dev/null || :
    fi
  done
  while IFS=$'\t' read -r r pr s; do
    [ -n "$r" ] && [ -n "$s" ] || continue
    if [[ $s == '{"failed":'* ]]; then
      jq -r '.failed' <<<"$s"; rc=1; continue
    fi
    key=$pr$'\037'$s
    if [ -n "${checked[$key]+1}" ]; then
      [ "${checked[$key]}" = 0 ] || rc=1
      continue
    fi
    if seatready "$r" "$s"; then checked[$key]=0; else checked[$key]=1; rc=1; fi
  done < <(seatseffective "$c")
  return $rc
}
# The prompt cache lifetime of a Claude call that runs without the card hooks:
# the judges, a Claude review, the short checks. Without it such a call writes its cache at the 1-hour
# price. The value is the one the card settings give a build or fix session (env.CLAUDE_CODE_PROMPT_CACHE_TTL); a
# call with no such value in them keeps the environment it has. With it goes the Bash tool's wait cap for that
# lifetime (BASH_MAX_TIMEOUT_MS, bashcap()), the one cardsettings() gives a build or fix session.
cacheenv() {
  local t c; t=$(cardttl); c=$(bashcap "$t")
  [ -z "$t" ] || export CLAUDE_CODE_PROMPT_CACHE_TTL=$t
  [ -z "$c" ] || export BASH_MAX_TIMEOUT_MS=$c
}
cardcompact() {
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.cardcompact "$@"
}
compactset() {
  [ "$#" = 2 ] || { echo 'usage: conveyor.sh control compact <claude|codex|antigravity> <tokens|cli|default>' >&2; return 2; }
  local change
  change=$(cardcompact change "$@") || return 2
  hostset '($a | fromjson) as $x |
    if has("compact") and (.compact | type) != "object" then error("compact in host.json must be an object")
    elif $x.value == "default" then del(.compact[$x.cli])
    else .compact[$x.cli] = $x.value end' "$change"
}
# Claude Code's --exclude-dynamic-system-prompt-sections, as the array CLAUDE_DYN, when the claude on PATH lists it in
# its --help: the flag keeps the worktree's path and git status out of the system prompt, so a session of one kind (a
# build, a Claude review, a Claude judge or a Claude test action) starts on the same cached prefix in any card's
# worktree as one of that kind in another. A claude that does not list it (an older one would refuse a flag it does not
# know), or gives no help, gets an empty array. The help is read once, in an empty scratch folder (a claude stand-in
# that does work on any call does it there, not in a checkout), or not at all when no folder can be made:
# CONVEYOR_CLAUDEDYN (1 with the flag, 0 without) keeps the answer, exported for each shell started after. The same
# help says whether the claude takes --json-schema (a Claude judge, judgecall(), and askmodel() with a schema, lib/askmodel.sh):
# CONVEYOR_CLAUDESCHEMA, and --append-system-prompt for full builds and Claude reviews: CONVEYOR_CLAUDEAPPEND (both 1 or 0,
# kept and exported as CONVEYOR_CLAUDEDYN is). It also says, in CONVEYOR_CLAUDEHEADLESS
# (five digits, 1 or 0 each, kept and exported the same way), whether the claude takes --disable-slash-commands,
# --no-chrome, --permission-prompts, --max-budget-usd and --restricted: the array CLAUDE_HL holds each of the first two it
# takes (a build, a Claude review, a Claude judge, a Claude test action and askmodel(), lib/askmodel.sh, run headless, with no
# slash command and no Chrome), CLAUDE_PP holds --permission-prompts none when it takes that one (reviewtools(),
# lib/review.sh), CLAUDE_MB is 1 when it takes --max-budget-usd, else 0 (a build capped at the dollars its card and issue
# limits leave, usdstop() in lib/records.sh: builder(), lib/session.sh), and CLAUDE_RESTRICT holds --restricted when it
# takes that one (claudebare(), reviewtools(), planexec(), read-only healsrun(), and non-debug tasess()). Any one of the answers
# not of its form reads the help again.
claudedyn() {
  local h='' d f hl=''
  if [[ ${CONVEYOR_CLAUDEAPPEND:-} != [01] || ${CONVEYOR_CLAUDEDYN:-} != [01] || ${CONVEYOR_CLAUDESCHEMA:-} != [01] || ${CONVEYOR_CLAUDEHEADLESS:-} != [01][01][01][01][01] ]]; then
    if d=$(mktemp -d 2>/dev/null); then h=$(cd "$d" && timeout 60 claude --help 2>/dev/null < /dev/null) || :; rm -rf "$d"; fi
    grep -qE -- '(^|[[:space:],])--exclude-dynamic-system-prompt-sections([[:space:],=]|$)' <<<"$h" && CONVEYOR_CLAUDEDYN=1 || CONVEYOR_CLAUDEDYN=0
    grep -qE -- '(^|[[:space:],])--json-schema([[:space:],=]|$)' <<<"$h" && CONVEYOR_CLAUDESCHEMA=1 || CONVEYOR_CLAUDESCHEMA=0
    grep -qE -- '(^|[[:space:],])--append-system-prompt([[:space:],=]|$)' <<<"$h" && CONVEYOR_CLAUDEAPPEND=1 || CONVEYOR_CLAUDEAPPEND=0
    for f in --disable-slash-commands --no-chrome --permission-prompts --max-budget-usd --restricted; do
      grep -qE -- "(^|[[:space:],])$f([[:space:],=]|\$)" <<<"$h" && hl+='1' || hl+='0'
    done
    CONVEYOR_CLAUDEHEADLESS=$hl
    export CONVEYOR_CLAUDEDYN CONVEYOR_CLAUDESCHEMA CONVEYOR_CLAUDEHEADLESS CONVEYOR_CLAUDEAPPEND
  fi
  # CLAUDE_DYN and CLAUDE_HL are read by claudeargs(), lib/claudelast.sh, lib/judgerun.sh, lib/review.sh,
  # lib/planexec.sh, lib/healscheck.sh, lib/testaction.sh and lanes/research-ask.
  # lib/session.sh reads CLAUDE_MB and uses CLAUDE_ARGS from claudeargs(). lib/review.sh and lanes/research-ask
  # read CLAUDE_PP and CLAUDE_RESTRICT. claudebare(), lib/planexec.sh, lib/healscheck.sh and lib/testaction.sh
  # also read CLAUDE_RESTRICT.
  # shellcheck disable=SC2034
  if [ "$CONVEYOR_CLAUDEDYN" = 1 ]; then CLAUDE_DYN=(--exclude-dynamic-system-prompt-sections); else CLAUDE_DYN=(); fi
  CLAUDE_HL=() CLAUDE_PP=() CLAUDE_MB=0 CLAUDE_RESTRICT=()
  [ "${CONVEYOR_CLAUDEHEADLESS:0:1}" != 1 ] || CLAUDE_HL+=(--disable-slash-commands)
  [ "${CONVEYOR_CLAUDEHEADLESS:1:1}" != 1 ] || CLAUDE_HL+=(--no-chrome)
  # shellcheck disable=SC2034
  [ "${CONVEYOR_CLAUDEHEADLESS:2:1}" != 1 ] || CLAUDE_PP=(--permission-prompts none)
  # shellcheck disable=SC2034
  [ "${CONVEYOR_CLAUDEHEADLESS:3:1}" != 1 ] || CLAUDE_MB=1
  [ "${CONVEYOR_CLAUDEHEADLESS:4:1}" != 1 ] || CLAUDE_RESTRICT=(--restricted)
}
# The arguments every engine `claude -p` shares, a build or fix session's (builder(), lib/session.sh) and each call with
# no tools' (claudebare()), as the array CLAUDE_ARGS: no settings source but <settings file>, no MCP server it does not
# name, then CLAUDE_DYN and CLAUDE_HL (claudedyn(), run here, which sets CLAUDE_PP, CLAUDE_MB and CLAUDE_RESTRICT too).
claudeargs() { # <settings file>
  claudedyn
  CLAUDE_ARGS=(--setting-sources "" --strict-mcp-config --settings "$1" "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}")
}
# A call with no tools (askmodel(), lib/askmodel.sh; startcheck(), lib/session.sh; routecall()) starts as a session does
# (issue 3059: `--tools ""` with `--setting-sources ""` came back empty through a proxy): CLAUDE_ARGS (claudeargs()) on
# the settings file <folder>/claude-settings.json with the compact limit, after permission mode default, every built-in
# tool disallowed (CLAUDENOTOOLS, lib/session.sh, which each command that makes such a call loads; without it, the call
# fails), and CLAUDE_RESTRICT (claudedyn()). A tool the list misses is still refused: mode default has no terminal to ask.
claudebare() { # <the call's scratch folder>
  [ -n "${CLAUDENOTOOLS-}" ] || { echo "CLAUDENOTOOLS is empty for the call" >&2; return 1; }
  cardcompact "$HOST" claude > "$1/claude-settings.json" || return 1
  claudeargs "$1/claude-settings.json"
  CLAUDE_ARGS=(--permission-mode default --disallowedTools "$CLAUDENOTOOLS" "${CLAUDE_RESTRICT[@]}" "${CLAUDE_ARGS[@]}")
}
# Models through an API proxy. Claude's: card sessions run with --setting-sources "", so a base URL in the user's
# settings.json never reaches them; the host file's claudeProxy, else the pack's models.claudeProxy, names it and the
# NAME of the variable that holds its key (never the key). Prints that object as JSON; nothing when neither names one.
# Its roles, {builder, reviewer}, set each role's route (proxyrole()): "subscription", never through it; "fallback",
# on the subscription login, and a build, fix, rebase or review runs again through the proxy when that login fails
# before any turn; "proxy" (or "api"), always through it. A role it does not name, or no roles at all, is "proxy".
# Its kind is the route's: "proxy" (the default), a proxy sent its key as a Bearer token; "api", the provider's own
# API sent its key as the API expects it (Anthropic's x-api-key); "subscription", the host file's word that the CLI runs
# on its own login only, which prints nothing, as no route is set.
claudeproxy() {
  local p; p=$(jq -ce '.claudeProxy | objects' "$HOST" 2>/dev/null) || packget models.claudeProxy p 2>/dev/null || :
  [ "$p" = null ] || [[ $p == *'"kind":"subscription"'* ]] || printf '%s' "$p"
}
# claudeproxy() runs in a subshell ($(claudeproxy), and $(proxyrole) and $(proxyroute) around it), which keeps no check
# of the pack (packok, lib/packread.sh). Called in the shell that starts those subshells, it checks the pack's text there
# once, so each read after it takes that check and does not check the same text again. A pack that fails is left for
# the read to fail.
proxypack() { packok 2>/dev/null || :; }
# Codex's, as setup writes it in the host file: codexProxy, {kind, baseUrl, keyEnv, keyFile, roles} as claudeProxy's.
# A Codex session whose role's route takes it through the proxy, or the OpenAI API (kind api), is given it as its own
# provider settings (codexargs()).
codexproxyset() { local p; p=$(jq -ce '.codexProxy | objects | select(.kind != "subscription")' "$HOST" 2>/dev/null) && printf '%s' "$p"; }
# A route's key, read at session start from where the owner keeps it, in this order: the env of Claude Code's settings
# file (CLAUDE_SETTINGS) under the route's keyEnv; the key file its keyFile names (keyfile()); and, unless <service> is
# given, the environment Conveyor runs in (envof), which the machine's service starts bare. Sets KEY_V to the key and
# KEY_FROM to where it was found; with none, KEY_V is empty and KEY_FROM says why. The key is never printed.
CLAUDE_SETTINGS=${CONVEYOR_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}
# pylib.control reads the first two (routekey() of pylib/control/routes.py: routekeypy()), and names the variable the
# shell reads in the environment Conveyor runs in.
routekey() { # <route JSON> [service]
  local x=()
  KEY_V='' KEY_FROM=''
  mapfile -d '' -t x < <(routekeypy "$@") && [ "${#x[@]}" = 2 ] \
    || { KEY_FROM="the route's key could not be looked for: pylib.control gave no answer"; return 0; }
  KEY_V=${x[0]} KEY_FROM=${x[1]}
}
# routekey()'s KEY_V and KEY_FROM, each ended by a NUL.
routekeypy() { # <route JSON> [service]
  local x=() v
  mapfile -d '' -t x < <(ctlask routekey route="$1" settings="$CLAUDE_SETTINGS" service="${2:-}" cwd="$PWD") && [ "${#x[@]}" = 3 ] || return 1
  if [ -z "${x[0]}" ] && [ -n "${x[2]}" ] && v=$(envof "${x[2]}") && [ -n "$v" ]; then x=("$v" "${x[2]} in the environment Conveyor runs in"); fi
  printf '%s\0' "${x[0]}" "${x[1]}"
}
# A key file's key, in KEY_V: its first line, when it is a file of this user's that no one else may read or write
# (mode 600 or tighter); else KEY_V is empty and KEY_FROM says why, and the key is not read. KEY_FROM names the file.
keyfile() { # <path>
  local m
  KEY_V='' KEY_FROM="the key file $1"
  # lint-traps: GNU stat, which p_tools puts first on macOS as p_stat needs; portable.sh has no mode and owner helper
  m=$(stat -L -c '%a %u' -- "$1" 2>/dev/null) && [ -f "$1" ] || { KEY_FROM="the key file $1 is not there"; return 1; }
  [ "${m#* }" = "$(id -u)" ] || { KEY_FROM="the key file $1 is not yours"; return 1; }
  (( (8#${m%% *} & 8#077) == 0 )) || { KEY_FROM="the key file $1 has mode ${m%% *}, which lets others read or write it: run chmod 600 on it"; return 1; }
  IFS= read -r KEY_V < "$1"; KEY_V=${KEY_V%$'\r'}
  [ -n "$KEY_V" ] || { KEY_FROM="the key file $1 is empty"; return 1; }
}
# One real call to a provider's own API with a key, as a session makes it: anthropic, GET <base>/v1/models with the key
# as x-api-key; openai, GET <base>/models with it as a Bearer token. The key goes to the call in its environment, never
# on a command line, and is not sent on to a redirect. Prints "works", else "fails (<why>)", with what looks like a
# credential in the API's words left out. A progress line on stderr first, as the call can take up to 40 s.
apicheck() { # <anthropic|openai> <base URL> <key>
  echo "conveyor: checking the $([ "$1" = anthropic ] && echo Anthropic || echo OpenAI) API at $2 with one call (up to 40 s)..." >&2
  CONVEYOR_APIKEY=$3 timeout 40 python3 -I -c 'import json, os, re, sys, urllib.error, urllib.request
api, base = sys.argv[1], sys.argv[2].rstrip("/")
key = os.environ.pop("CONVEYOR_APIKEY")
def plain(w):
    w = str(w).replace(key, "[left out]") if key else str(w)
    return re.sub(r"[A-Za-z0-9_*-]{20,}", "[left out]", w).replace(";", ",")[:200]
if api == "anthropic": url, head = base + "/v1/models", {"x-api-key": key, "anthropic-version": "2023-06-01"}
else: url, head = base + "/models", {"Authorization": "Bearer " + key}
class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a): return None
try:
    with urllib.request.build_opener(Stay).open(urllib.request.Request(url, headers=head), timeout=30) as r: print("works")
except urllib.error.HTTPError as e:
    try: said = json.loads(e.read()).get("error") or {}
    except Exception: said = {}
    msg = said.get("message") if isinstance(said, dict) else None
    print("fails (HTTP %d%s)" % (e.code, ": " + plain(msg) if msg else ""))
except Exception as e: print("fails (%s)" % plain(getattr(e, "reason", e)))' "$1" "$2" 2>/dev/null || echo "fails (no answer)"
}
# A host proxy takes precedence over the CLI's direct API key. Never send that key to a proxy.
cliproxy() { ctlask cliproxy host="$HOST" cli="$1"; } # <antigravity|opencode>
# The base URL of a cliproxy() object: empty for direct kind api, validated http(s) URL for proxy; fails on any other shape.
cliproxyurl() { # <route JSON>
  jq -er 'if .kind == "api" and .baseUrl == null then ""
    elif .kind == "proxy" or (has("kind") | not) then .baseUrl | strings | select(test("^https?://[^/\\s@]+(/[^\\s]*)?$"))
    else empty end' <<<"$1"
}
# Apply the selected route in the process that will exec the CLI.
clifallback() { # <antigravity|opencode> [opencode:provider/model]
  local p b provider KEY_V KEY_FROM
  if [ -z "${PROXY_NOW:-}" ]; then
    p=$(proxyroute "$1") || { echo "check ${1}Proxy in $HOST: it does not read" >&2; return 1; }
    [ "$p" = proxy ] || return 0
  fi
  p=$(cliproxy "$1") && [ -n "$p" ] || { echo "no $1 fallback route" >&2; return 1; }
  b=$(cliproxyurl "$p") || { echo "check ${1}Proxy kind and baseUrl in $HOST" >&2; return 1; }
  routekey "$p"
  if [ -z "$KEY_V" ]; then
    [ -n "$b" ] && jq -e 'has("keyFile") or has("keyEnv") | not' <<<"$p" >/dev/null || { echo "$KEY_FROM" >&2; return 1; }
    KEY_V=$NOKEY
  fi
  if [ "$1" = antigravity ]; then
    export GEMINI_API_KEY=$KEY_V
    unset GOOGLE_GEMINI_BASE_URL
    [ -z "$b" ] || export GOOGLE_GEMINI_BASE_URL=$b
    AGYSETTINGS=$(jq -c '.modelProvider = "gemini"' <<<"$AGYSETTINGS") || return 1
  else
    provider=${2#opencode:}
    export OPENCODE_API_KEY=$KEY_V
    [ -n "${OPENCODE_CONFIG_CONTENT:-}" ] || OPENCODE_CONFIG_CONTENT='{}'
    OPENCODE_CONFIG_CONTENT=$(jq -c --arg p "${provider%%/*}" --arg b "$b" '
      .provider[$p].options.apiKey = "{env:OPENCODE_API_KEY}"
      | if $b == "" then . else .provider[$p].options.baseURL = $b end' <<<"$OPENCODE_CONFIG_CONTENT") || return 1
    export OPENCODE_CONFIG_CONTENT
  fi
}
# The route set for the role a session started now runs as (PROXY_ROLE: builder, the default, or reviewer) on <cli>
# (claude by default): subscription, fallback or proxy; nothing when no proxy is set for that CLI.
proxyrole() { # [cli]
  local p
  if [[ ${1:-} == @(antigravity|opencode) ]]; then p=$(cliproxy "$1") || return 1
  elif [ "${1:-claude}" = codex ]; then p=$(codexproxyset)
  else p=$(claudeproxy)
  fi
  [ -n "$p" ] || return 0
  ctlask proxyrole proxy="$p" role="${PROXY_ROLE:-builder}" cli="${1:-claude}"
}
# The route a session started now takes: proxy, subscription (a fallback proxy not in use yet, or a role set to the
# subscription), or nothing when no proxy is set. PROXY_NOW set: this try is the one through the fallback proxy.
# pylib/control/routes.py resolves it.
proxyroute() { # [cli]
  local m=''; [ "${1:-claude}" = codex ] || packget models.claudeProxy m 2>/dev/null || m=''
  routepy "${1:-claude}" "$m"
}
routepy() { ctlask route host="$HOST" pack="$2" cli="$1" role="${PROXY_ROLE:-builder}" now="${PROXY_NOW:-}"; } # <cli> <claudeProxy>
# Each Claude route's state as the last session on it found it (routeset(), session.sh); health() reads it (routesnow()).
ROUTES=${STATE%/*}/routes.json
# For health: {subscription, proxy}, each {state, at} as ROUTES has it, else {state: "not checked"}; the proxy's
# {state: "not set"} when no proxy is set, else with its baseUrl, its roles (each role's route) and route: "fallback"
# when a role uses it as the fallback, else "proxy"; the subscription's {state: "not used"} when every role runs
# through the proxy. The subscription's roles: the roles whose sessions run on the subscription login now, so its usage
# limit and account are theirs alone (subroles()): a role on "subscription", or on "fallback" (each of its sessions starts
# on the login, proxyroute(), even after a login that failed before); every role when no proxy is set.
# Worked out in two jq runs (claudeproxy's and this) and kept, keyed on what they read: the host file's text, the
# pack's models.claudeProxy and ROUTES's text (ROUTES_K), so a subshell started after asks again with no program.
ROUTES_K=() # the key, then the answer
routesnow() {
  local p r h='' m='' k a=1
  [ ! -e "$HOST" ] || { IFS= read -r -d '' h; a=$?; } 2>/dev/null <"$HOST"
  packget models.claudeProxy m 2>/dev/null || m=''
  { r=$(<"$ROUTES"); } 2>/dev/null || r=null
  # A host file with a NUL byte (read stops there, exit 0) is read as before and never kept: a bash variable cannot hold it.
  k=$h$'\037'$m$'\037'$r
  [ "$a" = 1 ] && [ "${#ROUTES_K[@]}" = 2 ] && [ "${ROUTES_K[0]}" = "$k" ] && { printf '%s\n' "${ROUTES_K[1]}"; return 0; }
  p=$(claudeproxy); [ -n "$p" ] || p=null
  p=$(jq -c --argjson p "$p" 'if type == "object" then . else {} end
    | ($p | if . == null then null else [.roles // {} | (.builder, .reviewer) | if IN("subscription", "fallback") then . else "proxy" end] end) as $r
    | ["builder", "reviewer"] as $n
    | (if $r == null then $n else [range(2) | select($r[.] != "proxy") | $n[.]] end) as $on
    | {subscription: ((if $r != null and ($r | all(. == "proxy")) then {state: "not used"} else .subscription // {state: "not checked"} end) + {roles: $on}),
       proxy: (if $p == null then {state: "not set"} else (.proxy // {state: "not checked"})
         + {baseUrl: $p.baseUrl, roles: {builder: $r[0], reviewer: $r[1]}, route: (if $r | any(. == "fallback") then "fallback" else "proxy" end)} end)}' <<<"$r" 2>/dev/null) || p=null
  [ "$a" != 1 ] || ROUTES_K=("$k" "$p")
  printf '%s\n' "$p"
}
# The roles whose Claude sessions run on the subscription login now (routesnow()), one a line: the guard reads the
# usage limit of their accounts alone, as a role on an API route has no usage limit (billed per token).
subroles() { # [cli]
  if [ "${1:-claude}" = codex ]; then
    local p; p=$(codexproxyset 2>/dev/null) || p=''
    if [ -z "$p" ]; then printf 'builder\nreviewer\n'
    else jq -r '(.roles // {}) as $r | ("builder", "reviewer") | select($r[.] == "subscription" or $r[.] == "fallback")' <<<"$p" 2>/dev/null; fi
  else
    routesnow | jq -r '(.subscription.roles // ["builder", "reviewer"])[]' 2>/dev/null
  fi
}
# Run in a card session's subshell before claude starts: the route's base URL, its key (routekey()), and with a base
# URL that is not api.anthropic.com, ENABLE_TOOL_SEARCH (true unless toolSearch names otherwise). A proxy (kind proxy)
# is sent the key as a Bearer token (ANTHROPIC_AUTH_TOKEN); the Anthropic API (kind api) as its own API key
# (ANTHROPIC_API_KEY, sent as x-api-key), never as a Bearer token. Any other Anthropic key in the environment is
# dropped first, so the route is never sent a key it was not named. A session on the subscription (proxyroute
# subscription) is given none of it, and the base URL and keys it inherits are dropped, so it does not go through a
# URL from the engine's environment while it is counted as the subscription. With no key, a proxy (and the fallback route of either kind) is given a stand-in
# key (NOKEY): with none, Claude Code sends the machine's own login, which a proxy that needs no key does not take,
# and which on the fallback is the one that failed. The API (kind api, not the fallback) with no key is given none.
NOKEY=no-key
# Optional <route json> (cltools()'s .route: "", "subscription", or a claudeProxy object) applies that route snapshot
# directly instead of re-reading $HOST/$PACK, so builder() and warmping() run on the exact route cltools() checked.
proxyenv() { # [<route json>]
  local p b t v r ts='' kind
  if [ $# -gt 0 ]; then
    kind=$(jq -r 'if . == "" then "none" elif . == "subscription" then . elif type == "object" then "proxy" else "bad" end' <<<"$1" 2>/dev/null) || return 1
    case $kind in
      none) return 0 ;;
      subscription) unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY; return 0 ;;
      proxy) r=proxy p=$1 ;;
      *) return 1 ;;
    esac
  else
    proxypack; r=$(proxyroute)
    [ "$r" != subscription ] || { unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY; return 0; }
    [ "$r" = proxy ] || return 0
    p=$(claudeproxy)
  fi
  b=$(jq -r '.baseUrl // "https://api.anthropic.com"' <<<"$p"); ! t=$(proxytoolsearch "$p") || ts=1
  routekey "$p"; v=$KEY_V
  [ -n "$v" ] || { [ -z "${PROXY_NOW:-}" ] && [ "$(jq -r .kind <<<"$p")" = api ]; } || v=$NOKEY
  unset ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
  export ANTHROPIC_BASE_URL=$b
  if [ -z "$v" ]; then :
  elif [ "$(jq -r .kind <<<"$p")" = api ]; then export ANTHROPIC_API_KEY="$v"
  else export ANTHROPIC_AUTH_TOKEN="$v"; fi
  [ -z "$ts" ] || export ENABLE_TOOL_SEARCH=$t
}
# The ENABLE_TOOL_SEARCH proxyenv() gives a Claude session through <claudeProxy json>: its toolSearch ("true" unless
# it names otherwise) when its base URL is not api.anthropic.com; else it gives none and returns 1.
proxytoolsearch() { # <claudeProxy json>
  local b; b=$(jq -r '.baseUrl // "https://api.anthropic.com"' <<<"$1")
  ! [[ $b =~ ^https?://api\.anthropic\.com(:[0-9]+)?(/|$) ]] || return 1
  jq -r '.toolSearch // "true"' <<<"$1"
}
# A Codex session's provider settings, in the array CODEX_PX: none on the subscription; through the proxy or the OpenAI
# API (proxyroute codex), Codex's -c settings of a provider, conveyor-proxy, at codexProxy's baseUrl on the Responses
# API, its env_key the variable keyEnv names when its key is found (routekey()), exported in the session's subshell
# this is called in, so a key the service's bare environment lacks still reaches Codex. A proxy (not kind api) with no
# key found is given the stand-in key (NOKEY) in NOKEYENV, so Codex never sends it the machine's own login. On every
# route the session is kept apart from the host user's Codex setup (codexiso()): a Codex that can reads no
# $CODEX_HOME/config.toml (its notify hooks, MCP servers, plugins and provider) and gives no skill, else each MCP server the Codex
# config files name is turned off (codexmcpoff()).
CODEXPROV=conveyor-proxy
# The provider of a session on Codex's own login when Codex reads no user config: Codex's built-in OpenAI provider
# (no base_url: Codex picks it by the login, as for its own) with a bounded wait for a silent stream (CODEXIDLEMS), as
# the built-in one cannot be given (Codex refuses a setting of a built-in provider id).
CODEXLOGIN=conveyor-openai
CODEXIDLEMS=60000 # a stream that sends nothing for this long is cut and retried (Codex's own default is 300000)
codexcompact() {
  local flags
  flags=$(cardcompact "$HOST" codex) || return 1
  [ -z "$flags" ] || mapfile -t -O "${#CODEX_PX[@]}" CODEX_PX <<<"$flags"
}
# Adds the line <pattern> once to git's exclude file for the repository of <worktree>, read by every worktree of it
# (the bug-card lock, bugproof.sh buglock(); the whole-feature review mockup copy, whole.sh wrrun()).
excludeadd() { # <worktree> <pattern>
  local x; x=$(git -C "$1" rev-parse --path-format=absolute --git-path info/exclude) && mkdir -p "${x%/*}" \
    && { grep -qxF -- "$2" "$x" 2>/dev/null || { { [ ! -s "$x" ] || [ -z "$(tail -c 1 "$x")" ] || echo >> "$x"; } && printf '%s\n' "$2" >> "$x"; }; }
}
NOKEYENV=CONVEYOR_PROXY_NOKEY
# pylib.control works the route out (codexroute() of pylib/control/routes.py: its base URL, the variable its key goes
# in, its kind and the proxy: codexroutepy()). The key (routekey()) and the variables exported stay the shell's: they
# go in the session's own environment.
codexargs() {
  local x=() k
  CODEX_PX=()
  mapfile -d '' -t x < <(codexroutepy)
  [ "${#x[@]}" = 4 ] || { codexiso; return 0; }
  routekey "${x[3]}"; k=${x[1]}
  if [ -n "$k" ] && [ -n "$KEY_V" ]; then declare -gx "$k=$KEY_V"
  elif [ -z "$KEY_V" ] && [ "${x[2]}" != api ]; then k=$NOKEYENV; declare -gx "$k=$NOKEY"; else k=''; fi
  codexpx "${x[0]}" "$k" && codexiso
}
codexroutepy() { ctlask codexroute host="$HOST" role="${PROXY_ROLE:-builder}" now="${PROXY_NOW:-}"; }
# What the Codex on PATH can do, in CODEX_CAPS, words of: isolate (its exec has --ignore-user-config and
# --ignore-rules), plugins and skill_search (features it lists and has not removed, so --disable takes them), schema
# (its exec has --output-schema: judgecall(), lib/review.sh, and askmodel(), lib/askmodel.sh). Read
# with exec --help, then features list on an empty CODEX_HOME (a config.toml that Codex cannot load makes features
# list fail, and a session on a Codex that can isolate reads no such file), each within 60 s. A full read is kept, keyed on the file the codex on
# PATH leads to (p_filekey of p_realpath) after the word caps2, in CODEX_CAPS_K for this shell and in the state folder's codexcaps file
# (the key's line, then the answer's) for the sessions' subshells: a Codex updated in place is read again, and so is a
# read an engine kept before it read schema (its key has no caps2). A Codex that
# is not there, or whose help cannot be read, can do none of it; such a read is not kept.
CODEX_CAPS_K=() # the key, then the answer
codexcaps() {
  local p k h f d c='' ok=1 a b s=${STATE:+${STATE%/*}/codexcaps}
  CODEX_CAPS=''; p=$(type -P codex) || return 0
  k=$(p_filekey "$(p_realpath "$p")") && k="caps2 $k" || k=''
  if [ -n "$k" ]; then
    [ "${#CODEX_CAPS_K[@]}" = 2 ] && [ "${CODEX_CAPS_K[0]}" = "$k" ] && { CODEX_CAPS=${CODEX_CAPS_K[1]}; return 0; }
    [ -n "$s" ] && { IFS= read -r a && IFS= read -r b; } 2>/dev/null < "$s" && [ "$a" = "$k" ] \
      && { CODEX_CAPS=$b; CODEX_CAPS_K=("$k" "$b"); return 0; }
  fi
  # Read whole first, as cxready() does: a grep that stops at its first match would end Codex's output early.
  h=$(timeout 60 codex exec --help 2>/dev/null) || h=''
  if grep -qE -- '(^|[[:space:]])--ignore-user-config([[:space:],=]|$)' <<<"$h" && grep -qE -- '(^|[[:space:]])--ignore-rules([[:space:],=]|$)' <<<"$h"; then
    c=isolate; f='' ok=''
    d=$(mktemp -d) && { f=$(CODEX_HOME=$d timeout 60 codex features list 2>/dev/null) && ok=1; rm -rf "$d"; }
    c+=$(awk '($1 == "plugins" || $1 == "skill_search") && NF >= 2 && $2 != "removed" && !s[$1]++ { printf " %s", $1 }' <<<"$f")
  fi
  ! grep -qE -- '(^|[[:space:]])--output-schema([[:space:],=]|$)' <<<"$h" || c+=' schema'
  CODEX_CAPS=$c
  [ -n "$k" ] && [ -n "$h" ] && [ -n "$ok" ] || return 0
  CODEX_CAPS_K=("$k" "$c")
  [ -z "$s" ] || { printf '%s\n%s\n' "$k" "$c" > "$s.$BASHPID" && mv -f -- "$s.$BASHPID" "$s"; } 2>/dev/null || rm -f -- "$s.$BASHPID"
}
# A JSON schema as Codex's --output-schema takes it (codexcaps() schema): Codex asks for OpenAI's strict structured
# outputs, where each object lists all of its properties as required. Each property an object did not require is made
# required, and one with a type may then be null too (with an enum, null joins its values: else null is refused).
# shellcheck disable=SC2034 # CXSTRICT is read by judgecall() in lib/review.sh and askmodel() in lib/askmodel.sh
CXSTRICT='walk(if type == "object" and (.properties | type) == "object" then (.required // []) as $r
  | .properties |= with_entries(if (.key | IN($r[])) or (.value | type != "object" or (has("type") | not)) then .
      else .value.type |= (if type == "array" then . - ["null"] + ["null"] else [., "null"] end)
        | if .value.enum | type == "array" then .value.enum |= . - [null] + [null] else . end end)
  | .required = (.properties | keys_unsorted) else . end)'
# Appends to CODEX_PX what keeps a session apart from the host user's Codex setup: -c notify=[] (no notify hook of the
# user's runs on a card's turns) on every Codex; and, on a Codex that can (codexcaps()), --ignore-user-config (no
# $CODEX_HOME/config.toml: its MCP servers, plugins and provider; the login is still read from CODEX_HOME),
# --ignore-rules (no execpolicy .rules files), --disable plugins and --disable skill_search when it has them, no skill
# in the model's context (Codex still finds the skills of $HOME/.agents/skills and $CODEX_HOME/skills, and its bundled
# ones: skills.include_instructions=false keeps their list out, skills.bundled.enabled=false the bundled ones), and, on
# Codex's own login (no provider in CODEX_PX yet), the provider CODEXLOGIN; then only the project's .codex/config.toml
# servers are turned off (codexmcpoff project). Older versions read the selected home's config, and each server of both
# files is turned off (codexmcpoff).
codexiso() {
  local c
  codexcaps; CODEX_PX+=(-c 'notify=[]' -c cli_auth_credentials_store=file)
  [[ " $CODEX_CAPS " == *" isolate "* ]] || { codexmcpoff; return 0; }
  CODEX_PX+=(--ignore-user-config --ignore-rules)
  for c in plugins skill_search; do [[ " $CODEX_CAPS " != *" $c "* ]] || CODEX_PX+=(--disable "$c"); done
  CODEX_PX+=(-c skills.include_instructions=false -c skills.bundled.enabled=false)
  [[ " ${CODEX_PX[*]} " == *' model_provider='* ]] \
    || CODEX_PX+=(-c "model_provider=\"$CODEXLOGIN\"" -c "model_providers.$CODEXLOGIN={name = \"OpenAI\", wire_api = \"responses\", requires_openai_auth = true, stream_idle_timeout_ms = $CODEXIDLEMS}")
  codexmcpoff project
}
# A card session loads no MCP server of the Codex config, as a Claude one loads none of the user's (--strict-mcp-config).
# Codex reads [mcp_servers.<name>]
# from its home's config.toml (CODEX_HOME, else ~/.codex) and from .codex/config.toml in the folder it starts in (the
# current one, when that file is there), so each such name, at most 50, gets -c mcp_servers.<name>.enabled=false at
# the end of CODEX_PX. Codex reads the project file only in a project it trusts, and it does not start when a -c
# setting makes a server with no command or url; so a name that only the project file has also gets a stand-in of its
# own kind before that (command="true", or url="http://127.0.0.1:9" for a server with a url): a server that is turned
# off and never starts, whether Codex reads that file or not. With project, for a Codex that reads no home config
# (codexiso()), the home file is not read and each project server gets its stand-in.
codexmcpoff() { # [project]
  local n k h='' p
  [ "${1:-}" = project ] || h=$(codexmcpnames "${CODEX_HOME:-$HOME/.codex}/config.toml" | sed 's/ .*/ -/')
  p=$(codexmcpnames "$PWD/.codex/config.toml")
  while read -r n k; do
    [ "$k" = - ] || CODEX_PX+=(-c "mcp_servers.$n.$k")
    CODEX_PX+=(-c "mcp_servers.$n.enabled=false")
  done < <(printf '%s\n%s\n' "$h" "$p" | awk 'NF && !s[$1]++' | sort | head -n 50)
}
# Each server that the Codex config file <file> names, one a line, as "<name> <stand-in>": command="true", or
# url="http://127.0.0.1:9" when its table has a url. A header is read as TOML allows it: with spaces around its parts,
# either part quoted and a comment after it ([ "mcp_servers".'x' ] # note). A sub-table ([mcp_servers.<name>.env]) is
# no server. No file prints nothing; a file that is there but cannot be read prints nothing, and "codex config not
# read: <file>" goes to stderr, the session's log.
codexmcpnames() { # <file>
  [ -e "$1" ] || return 0
  { [ -f "$1" ] && [ -r "$1" ] && awk -v q="'" '
    function key(s) { return "(" s "|\"" s "\"|" q s q ")" }
    BEGIN { sp = "[ \t]*"; hd = "^" sp "\\[" sp key("mcp_servers") sp "\\." sp key("[A-Za-z0-9_-]+") sp "\\]" sp "(#.*)?$"
      ur = "^" sp key("url") sp "=" }
    /^[ \t]*\[/ { c = ""
      if ($0 ~ hd) { c = $0; sub(/^[^.]*\.[ \t]*/, "", c); sub(/[ \t]*\].*$/, "", c); gsub("[\"" q "]", "", c)
        if (!(c in t)) { t[c] = "command=\"true\""; o[++m] = c } }
      next }
    c != "" && $0 ~ ur { t[c] = "url=\"http://127.0.0.1:9\"" }
    END { for (i = 1; i <= m; i++) print o[i], t[o[i]] }' "$1" 2>/dev/null; } || echo "codex config not read: $1" >&2
}
# Linux builds use bwrap and set CODEX_SB in builder(). For macOS builds, reviews and other callers, use Codex's
# own (-s <mode>), with Codex's automatic approval reviewer (no person answers `codex exec`: since Codex 0.176.0 an
# approval request goes to a person by default and fails, and under the approval policy never Codex refuses an `rm -f`,
# which the Bash guard's output wrapper puts in each command; codexiso() keeps the user's config.toml, where one could
# set it, away), except in a benchmark's task
# container (CONVEYOR_BENCH_BOX, which the bench sets on a conveyor arm's
# run, bench/swe_arms.sh swe_trial()): there Codex's Linux sandbox cannot start a command, and the container, with only
# the task mounted, is the sandbox, so the session runs without Codex's (a review's or judge's worktree is put back
# after it, codexreview() and judgecall()).
codexsb() { # <sandbox mode: read-only or workspace-write> [sandbox: keep it even in a benchmark]
  # shellcheck disable=SC2034 # read by lib/review.sh and lib/session.sh
  if [ -z "${2:-}" ] && [ -n "${CONVEYOR_BENCH_BOX:-}" ]; then CODEX_SB=(--dangerously-bypass-approvals-and-sandbox); else CODEX_SB=(-s "$1" -c 'approvals_reviewer="auto_review"'); fi
}
# Codex's -c settings of the provider conveyor-proxy at <base URL> on the Responses API, in CODEX_PX, its env_key the
# variable named when one is.
codexpx() { # <base URL> [key variable]
  # CODEX_PX is read by codexiso(), routecall(), lib/askmodel.sh, lib/healscheck.sh, lib/judgerun.sh,
  # lib/planexec.sh, lib/review.sh, lib/session.sh, lib/startcheck.sh, lib/testaction.sh and lanes/research-ask.
  # shellcheck disable=SC2034
  CODEX_PX=(-c "model_provider=\"$CODEXPROV\"" -c "model_providers.$CODEXPROV={name = \"$CODEXPROV\", base_url = $(jq -rn --arg b "$1" '$b | @json')$([ -z "${2:-}" ] || printf ', env_key = "%s"' "$2"), wire_api = \"responses\", stream_idle_timeout_ms = $CODEXIDLEMS}")
}
# One real call on <cli> (claude or codex), as a check session makes it: in an empty folder, under 120 s, with no
# project settings, Claude on the account folder in CALL_ACCT (acctrun(); none: the default login), and with none of
# the environment's Anthropic or OpenAI keys and base URLs, which the machine's service does not have. With a route (its JSON), through it, sent <key> as a
# session is: Claude's proxy as a Bearer token (ANTHROPIC_AUTH_TOKEN), its API (kind api) as ANTHROPIC_API_KEY;
# Codex's in the variable keyEnv names, through its provider settings (codexpx()). The key goes in the call's
# environment, never on a command line. A proxy (not kind api) with no key is sent the stand-in key (NOKEY), as a
# session is (proxyenv(), codexargs()). Prints "works", else "fails (<the first line it wrote with an authentication status, else that reads as an error and is not a retry, else its first line>)", with the key and what
# looks like a credential left out, and fails. A progress line on stderr first, as the call can take up to 120 s; for
# Claude, a "warning:" line on stderr after it when the call works and every answer of its stream reports usage 0.
routecall() { # <claude|codex> <model, or "" for the CLI's own default> [<route JSON> <key>]
  local d o rc k='' v=${4:-}
  echo "conveyor: checking $1${2:+ ($2)} $([ -z "${3:-}" ] && echo "on its own login" || jq -r '"through \(.baseUrl // "https://api.anthropic.com")"' <<<"$3") with one call (up to 120 s)..." >&2
  d=$(mktemp -d) || { echo "fails (no folder for the call)"; return 1; }
  [ -z "${3:-}" ] || { k=$(jq -r '.keyEnv | strings' <<<"$3"); [[ $k =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || k=''; }
  if [ -n "${3:-}" ] && [ -z "$v" ] && [ "$(jq -r .kind <<<"$3")" != api ]; then v=$NOKEY; [ "$1" = claude ] || k=$NOKEYENV; fi
  o=$(cd "$d" && unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY ENABLE_TOOL_SEARCH CLAUDE_CONFIG_DIR ${k:+"$k"}
    if [ "$1" = claude ]; then acctrun "${CALL_ACCT:-}" bare; cacheenv
      if [ -n "${3:-}" ]; then export ANTHROPIC_BASE_URL; ANTHROPIC_BASE_URL=$(jq -r '.baseUrl // "https://api.anthropic.com"' <<<"$3")
        if [ -z "$v" ]; then :; elif [ "$(jq -r .kind <<<"$3")" = api ]; then export ANTHROPIC_API_KEY="$v"; else export ANTHROPIC_AUTH_TOKEN="$v"; fi
      fi
      claudebare "$d" 2>&1 || exit 1 # CLAUDE_ARGS
      exec timeout --kill-after=10 120 claude -p ${2:+--model "$2"} "${CLAUDE_ARGS[@]}" --no-session-persistence --output-format stream-json --verbose <<<"Reply with the one word OK." 2>&1
    fi
    CODEX_PX=()
    if [ -n "${3:-}" ]; then { [ -n "$k" ] && [ -n "$v" ] && export "$k=$v"; } || k=''; codexpx "$(jq -r '.baseUrl | strings' <<<"$3")" "$k"; fi
    codexiso # apart from the user's Codex setup, as a session (codexargs())
    codexcompact 2>&1 || exit 1
    codexsb read-only sandbox
    exec timeout --kill-after=10 120 codex exec --skip-git-repo-check "${CODEX_SB[@]}" "${CODEX_PX[@]}" ${2:+-m "$2"} - <<<"Reply with the one word OK." 2>&1); rc=$?
  rm -rf "$d"
  if [ "$1" = claude ]; then
    # Claude's call streams as a session does (stream-json): a stream whose answers all report usage 0 gives a card
    # no cost while its step runs (#391), so it is named on stderr, as setup and doctor show it. The stream's other
    # lines are read as its text: a result's message, and every line that is not JSON.
    if [ $rc = 0 ] && jq -Rne '[inputs | try fromjson catch null | objects | select(.type == "assistant") | .message.usage | objects
        | [.[] | numbers] | add // 0] | length > 0 and all(. == 0)' <<<"$o" >/dev/null 2>&1; then
      echo "warning: claude$([ -z "${3:-}" ] || jq -r '" through \(.baseUrl // "https://api.anthropic.com")"' <<<"$3") reports token usage 0 in every answer of its stream: a card's cost on /pulse and the Board is shown only when its step ends" >&2
    fi
    o=$(jq -Rr '. as $l | (try fromjson catch null) as $e | if ($e | type) != "object" then $l elif $e.type == "result" then ($e.result // empty | tostring) else empty end' <<<"$o" 2>/dev/null) || :
  fi
  [ $rc != 0 ] || { echo works; return 0; }
  [ -z "${4:-}" ] || o=${o//"$4"/[left out]}
  # The first line that gives an authentication status, else the first other line that reads as an error and is not a
  # retry, else the first line: Codex prints its banner before it sends the call, and "ERROR: Reconnecting... 1/5"
  # (no status) before its last error, so routecheck() can read a 401.
  o=$({ grep -m 1 -iE 'unauthori|forbidden|\b40[13]\b' <<<"$o" || grep -iE 'error' <<<"$o" | grep -m 1 -viE 'reconnecting' || grep -m 1 '[^[:space:]]' <<<"$o"; } | sed -E 's/[A-Za-z0-9_-]{24,}/[left out]/g; s/;/,/g' | cut -c 1-200)
  echo "fails (${o:-exit $rc})"; return 1
}
# Codex's: the top-level model_provider of Codex's config.toml and that provider's base_url and env_key, as
# "<name>\037<base_url>\037<env_key>"; nothing when the file names no provider. A provider with no base_url is direct.
# A session the host file's codexProxy routes (proxyroute codex) is given that one instead (codexargs()). A Codex that
# reads no config.toml in a session (codexcaps() isolate) runs on its own login there (codexiso()), so nothing.
codexproxy() {
  local f=${CODEX_HOME:-$HOME/.codex}/config.toml
  [ "$(proxyroute codex)" != proxy ] || { jq -j --arg n "$CODEXPROV" '"\($n)\u001f\(.baseUrl // "")\u001f\(.keyEnv // "")\n"' <<<"$(codexproxyset)"; return 0; }
  codexcaps; [[ " $CODEX_CAPS " != *" isolate "* ]] || return 0
  [ -r "$f" ] || return 0
  # Each line as tokens: a quoted string (s), a bare word (b) or one of {}[]=,. ; a key is dotted and quoted or not, a
  # value an inline table (read into its keys, at any depth), an array (skipped) or a scalar.
  # A multiline string ("""...""" or '''...''') is read as one statement with the lines up to its close. A basic
  # (double-quoted) string's escapes are decoded, \u and \U to UTF-8 (awk in the C locale, so %c writes one byte).
  LC_ALL=C awk 'function utf8(c) {
      if (c < 128) return sprintf("%c", c)
      if (c < 2048) return sprintf("%c%c", 192 + int(c / 64), 128 + c % 64)
      if (c < 65536) return sprintf("%c%c%c", 224 + int(c / 4096), 128 + int(c / 64) % 64, 128 + c % 64)
      return sprintf("%c%c%c%c", 240 + int(c / 262144), 128 + int(c / 4096) % 64, 128 + int(c / 64) % 64, 128 + c % 64) }
    function unesc(w, ml,   r, i, c, n, k, h, cp) { r = ""; i = 1
      while (i <= length(w)) { c = substr(w, i, 1)
        if (c != "\\") { r = r c; i++; continue }
        c = substr(w, i + 1, 1)
        if (ml && match(substr(w, i + 1), /^[ \t\r]*\n[ \t\r\n]*/)) { i += 1 + RLENGTH; continue }
        n = c == "u" ? 4 : c == "U" ? 8 : c == "x" ? 2 : 0
        if (n) { cp = 0; for (k = 1; k <= n; k++) { h = index("0123456789abcdef", tolower(substr(w, i + 1 + k, 1))); cp = cp * 16 + h - 1 }
          r = r utf8(cp); i += 2 + n; continue }
        k = index("btnfre\"\\", c); r = r (k ? substr("\b\t\n\f\r\033\"\\", k, 1) : c); i += 2 }
      return r }
    function lex(s,   i, j, c, w) { N = 0; P = 1; i = 1; split("", Y)
      while (i <= length(s)) { c = substr(s, i, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") { i++; continue }
        if (c == "#") break
        if ((c == "\"" || c == "\047") && substr(s, i, 3) == c c c) { j = i + 3
          while (j <= length(s) && substr(s, j, 3) != c c c) j += c == "\"" && substr(s, j, 1) == "\\" ? 2 : 1
          if (j > length(s)) return 0
          w = substr(s, i + 3, j - i - 3); sub(/^\r?\n/, "", w); if (c == "\"") w = unesc(w, 1)
          T[++N] = w; Y[N] = "s"; i = j + 3; continue }
        if (c == "\"" || c == "\047") { j = i + 1
          while (j <= length(s) && substr(s, j, 1) != c) j += c == "\"" && substr(s, j, 1) == "\\" ? 2 : 1
          w = substr(s, i + 1, j - i - 1); if (c == "\"") w = unesc(w, 0)
          T[++N] = w; Y[N] = "s"; i = j + 1; continue }
        if (index("{}[]=,.", c)) { T[++N] = c; Y[N] = c; i++; continue }
        j = i; while (j <= length(s) && !index(" \t\r\n{}[]=,.#\"\047", substr(s, j, 1))) j++
        T[++N] = substr(s, i, j - i); Y[N] = "b"; i = j }
      return 1 }
    function keypath(   k) { k = T[P++]; while (Y[P] == "." && P < N) { P++; k = k "." T[P++] } return k }
    function value(pre,   k, d) {
      if (Y[P] == "{") { P++
        while (P <= N && Y[P] != "}") { k = keypath(); if (Y[P] != "=") return; P++; value(pre "." k); if (Y[P] == ",") P++ }
        P++; return }
      if (Y[P] == "[") { d = 0; do { if (Y[P] == "[") d++; else if (Y[P] == "]") d--; P++ } while (d > 0 && P <= N); return }
      v[pre] = T[P++]; while (P <= N && Y[P] != "," && Y[P] != "}" && Y[P] != "]") P++ }
    { L = L $0; if (!lex(L)) { L = L "\n"; next } L = "" }
    N && Y[1] == "[" { P = 1; while (Y[P] == "[") P++; t = keypath(); next }
    N && (Y[1] == "s" || Y[1] == "b") { P = 1; k = keypath(); if (Y[P] == "=") { P++; value((t == "" ? "" : t ".") k) } }
    END { p = v["model_provider"]
      if (p != "") printf "%s\037%s\037%s\n", p, v["model_providers." p ".base_url"], v["model_providers." p ".env_key"] }' "$f"
}
# The model id Codex runs a reviewer model as. One named in full is used as written. A family name (a word of two or
# more letters, such as sol; real Codex model ids hold a digit or a dash) is the newest gpt-<version>-<family> in the proxy's own GET <base>/models list (a GitHub Copilot API
# proxy is asked with no key), else in Codex's models_cache.json. Fails, printing the setting to set, when none matches.
codexmodel() { # <model>
  [[ $1 =~ ^[a-z]{2,}$ ]] || { echo "$1"; return 0; }
  local name='' base='' env='' key='' m=''
  # GET of the URL on stdin's first line, with the bearer key on its second when there is one: the key never on argv.
  # A redirect to another origin is followed without the key. A local, so a variable the user holds as FETCH (a
  # provider's env_key, say) reaches Codex as it was.
  local fetch='import sys, urllib.parse, urllib.request
url, key = sys.stdin.readline().strip(), sys.stdin.readline().strip()
origin = lambda u: urllib.parse.urlsplit(u)[:2]
class SameOrigin(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and origin(new.full_url) != origin(req.full_url): new.remove_header("Authorization")
        return new
req = urllib.request.Request(url, headers={"Authorization": "Bearer " + key} if key else {})
sys.stdout.write(urllib.request.build_opener(SameOrigin).open(req, timeout=10).read().decode())'
  local newest='map(strings | select(test("^gpt-[0-9]+(\\.[0-9]+)*-" + $f + "$")))
    | max_by(sub("^gpt-"; "") | split("-")[0] | split(".") | map(tonumber)) // empty'
  IFS=$'\037' read -r name base env < <(codexproxy)
  if [ -n "$base" ]; then
    # The host file's codexProxy: its key where a session finds it (routekey()), a key file's included.
    if [[ $name$base == *[Cc]opilot* ]]; then :
    elif [ "$(proxyroute codex)" = proxy ]; then local KEY_V KEY_FROM; routekey "$(codexproxyset)"; key=$KEY_V
    elif [[ $env =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then key=$(envof "$env"); fi
    m=$(printf '%s\n%s\n' "${base%/}/models" "$key" | timeout 20 python3 -I -c "$fetch" 2>/dev/null | jq -r --arg f "$1" "[.data[]?.id, .models[]?.id] | $newest" 2>/dev/null) || m=''
  fi
  # The proxy unreachable, or listing no model of this family: Codex's models_cache.json answers.
  [ -n "$m" ] || m=$(jq -r --arg f "$1" "[.models[]? | .slug // .id] | $newest" "${CODEX_HOME:-$HOME/.codex}/models_cache.json" 2>/dev/null) || m=''
  [ -n "$m" ] || { echo "the reviewer model $1 is a family name and no gpt-<version>-$1 is in $([ -n "$base" ] && echo "the models of ${base%/}/models or ")Codex's models_cache.json: set the control record's reviewer to the full model id"; return 1; }
  echo "$m"
}
# Doctor's answers of codexmodel() for Codex's family names, by "<role>:<family>", a failed one too: modelswarn()
# (lib/setup.sh) fills it as it resolves them, and routes() takes a role's from it, so one doctor asks for each family
# once for each route.
declare -gA CODEXMODEL_V=()
# Before a card starts: the reviewer in force, when Codex runs it, resolves to a model id (codexmodel).
codexready() {
  local s m a PROXY_ROLE=reviewer # the reviewer's route (proxyroute())
  s=$(seat reviewer) && jqget "$s" agent a model m || return 0
  [ "$a" = codex ] || return 0
  m=$(codexmodel "$m") || { echo "$m"; return 1; }
  cxreviewready "$a" || return 1
}
# For doctor, a part of a role's route line: what one real call on <cli> gives, as the machine's service makes it.
# login: on the CLI's own login (routecall()). route: through the route set for the CLI (its JSON), with its key as the
# service finds it (routekey() with no environment of the caller's): the provider's own API (kind api) called with that
# key (apicheck()), a proxy through the CLI (routecall()). A proxy the service finds no key for is called with none:
# when that call works, the proxy needs none and the line says so. When the API has no key, or a proxy refuses the call
# with no key (an authentication error, not a proxy that is stopped), a second line follows: "missing: <the key>; fix: <where to put it>". Fails when the call fails, or for
# the API when the service finds no key.
routecheck() { # <claude|codex> <model> <login|route> [<route JSON>]
  local s kind
  if [ "$3" = login ]; then s=$(routecall "$1" "$2"); printf '; its login %s' "$s"; [ "$s" = works ]; return; fi
  kind=$(jq -r .kind <<<"$4"); routekey "$4" service
  if [ -n "$KEY_V" ]; then printf '; the service reads the key from %s' "$KEY_FROM"
  elif [ "$kind" != api ] && s=$(routecall "$1" "$2" "$4" ""); then printf '; the proxy needs no key: one call through it with none %s' "$s"; return 0
  else printf '; the service finds no key: %s%s' "$KEY_FROM" "${s:+, and one call through it with none $s}"
    # A proxy that fails for another reason (stopped, unreachable) is not shown as a missing key.
    [ "$kind" = api ] || grep -qiE '401|403|unauthori|authenticat|forbidden|api key|x-api-key' <<<"$s" || return 1
    printf '\nmissing: a key the service can find for the %s route through %s; fix: put it in %s in the env of %s, or name a key file of mode 600 as keyFile of %s in %s' \
      "$1" "$(jq -r .baseUrl <<<"$4")" "$(jq -r '.keyEnv // "the variable that keyEnv names"' <<<"$4")" "$CLAUDE_SETTINGS" "$([ "$1" = claude ] && echo claudeProxy || echo codexProxy)" "$HOST"
    return 1; fi
  if [ "$kind" = api ]; then s=$(apicheck "$([ "$1" = claude ] && echo anthropic || echo openai)" "$(jq -r .baseUrl <<<"$4")" "$KEY_V"); printf ', and the API %s' "$s"
  else s=$(routecall "$1" "$2" "$4" "$KEY_V"); printf ', and one call through it %s' "$s"; fi
  [ "$s" = works ]
}
# Whether the host file sets <cli>'s route to its own login only ({kind: "subscription"}, as setup writes it).
routesub() { # <claude|codex|antigravity>
  jq -e --arg n "${1}Proxy" '.[$n].kind? == "subscription"' "$HOST" >/dev/null 2>&1
}
# For doctor: each role's model and its route, direct or through which proxy or API; a route the host file or the pack
# sets, its own login only included, is checked as the service runs it (routecheck()). The builder's seat runs build,
# fix and rebase. A Claude role is checked on the account its cards run on (cardaccts()): the builder's the control
# record's account, the reviewer's its reviewAccount, else that account.
routes() {
  local r s m a p b name base env rc=0 PROXY_ROLE w c l k v CALL_ACCT KEY_V KEY_FROM
  proxypack; k=$(ctl 2>/dev/null) || k=null
  for r in builder reviewer; do
    PROXY_ROLE=$r
    s=$(seat "$r") || { echo "$r: no $r model could be resolved"; rc=1; continue; }
    jqget "$s" model m agent a || m='' a=''
    if [ "$a" = claude ]; then
      CALL_ACCT=$(acctenv "$(jq -r --arg r "$r" 'if $r == "reviewer" then (if .reviewAccount == "default" then "" else .reviewAccount // .account end) else .account end // ""' <<<"$k")") \
        || { echo "$r: $m (claude): $CALL_ACCT"; rc=1; continue; }
      p=$(claudeproxy); w=$(proxyrole); c=''
      # A route setup set: each part the role takes checked with one real call, as the service makes it; a fallback
      # works when either of its two parts does.
      if [ -n "$p" ] && [ "$w" != subscription ]; then
        l=0; [ "$w" != fallback ] || { c=$(routecheck claude "$m" login) && l=1; }
        c+=$(routecheck claude "$m" route "$p") && l=1; [ $l = 1 ] || rc=1
        echo "$r: $m (claude) $([ "$w" != fallback ] || echo "on the subscription login, then when its login fails ")$(jq -r '"through \(if .kind == "api" then "the Anthropic API at " else "" end)\(.baseUrl), key in \(.keyEnv // "no variable")"' <<<"$p")$c"
      elif [ -n "$p" ] || routesub claude; then c=$(routecheck claude "$m" login) || rc=1; echo "$r: $m (claude) on the subscription login$c"
      # None named: a card session inherits the engine's own environment, base URL and all.
      elif [ -n "${ANTHROPIC_BASE_URL:-}" ]; then echo "$r: $m (claude) through $ANTHROPIC_BASE_URL, from the environment Conveyor runs in"
      else echo "$r: $m (claude) direct"; fi
    elif [ "$a" = opencode ]; then p=${m#opencode:}; echo "$r: $m (opencode) through its provider ${p%%/*}, as OpenCode's own config and sign-in set it"
    elif [ "$a" = antigravity ]; then
      p=$(cliproxy antigravity 2>/dev/null) || { echo "$r: $m (antigravity): could not read antigravityProxy in $HOST"; rc=1; continue; }
      if [ -z "$p" ]; then
        if routesub antigravity; then echo "$r: $m (antigravity) on its own login"
        elif [ -n "${GOOGLE_GEMINI_BASE_URL:-}" ]; then echo "$r: $m (antigravity) through $GOOGLE_GEMINI_BASE_URL, from the environment Conveyor runs in"
        else echo "$r: $m (antigravity) direct"; fi
        continue
      fi
      w=$(proxyrole antigravity 2>/dev/null) || { echo "$r: $m (antigravity): check antigravityProxy in $HOST"; rc=1; continue; }
      if [ "$w" = subscription ]; then echo "$r: $m (antigravity) on its own login"; continue; fi
      b=$(cliproxyurl "$p" 2>/dev/null) || { echo "$r: $m (antigravity): check antigravityProxy kind and baseUrl in $HOST"; rc=1; continue; }
      routekey "$p" service; c=''
      if [ -n "$KEY_V" ]; then c=", key in $KEY_FROM"
      elif [ -z "$b" ] || jq -e 'has("keyFile") or has("keyEnv")' <<<"$p" >/dev/null; then c="; the service finds no key: $KEY_FROM"; rc=1
      else c=' (no key)'; fi
      echo "$r: $m (antigravity) $([ "$w" != fallback ] || echo "on its own login, then when its login fails ")through ${b:-the Gemini API}$c"
    elif [ "$a" = codex ]; then
      name='' base='' env=''; IFS=$'\037' read -r name base env < <(codexproxy)
      if [ -n "${CODEXMODEL_V[$r:$m]:-}" ]; then # "<codexmodel's exit status>\037<what it printed>"
        v=${CODEXMODEL_V[$r:$m]}; m=${v#*$'\037'}; [ "${v%%$'\037'*}" = 0 ] || { echo "$r: $m"; rc=1; continue; }
      else m=$(codexmodel "$m") || { echo "$r: $m"; rc=1; continue; }; fi
      p=$(codexproxyset); w=$(proxyrole codex); c=''
      if [ "$w" = fallback ]; then
        l=0; c=$(routecheck codex "$m" login) && l=1; c+=$(routecheck codex "$m" route "$p") && l=1; [ $l = 1 ] || rc=1
        echo "$r: $m (codex) on its own login, then when its login fails through $(jq -r '"\(if .kind == "api" then "the OpenAI API at " else "" end)\(.baseUrl), key in \(.keyEnv // "no variable")"' <<<"$p")$c"
      else
        if [ -n "$p" ] && [ "$w" != subscription ]; then c=$(routecheck codex "$m" route "$p") || rc=1
        elif [ -n "$p" ] || routesub codex; then c=$(routecheck codex "$m" login) || rc=1; fi
        if [ -n "$base" ]; then echo "$r: $m (codex) through $base, Codex's model_provider $name, key in ${env:-no variable}$c"
        elif [ -n "$c" ]; then echo "$r: $m (codex) on its own login$c"
        else echo "$r: $m (codex) direct"; fi
      fi
    else
      echo "$r: $m ($a): unsupported CLI"; rc=1; continue
    fi
    # A missing: line fails doctor, as every one does, a fallback's whose login works too.
    [[ ${c:-} != *$'\nmissing: '* ]] || rc=1
  done
  return $rc
}
# The models and efforts in force, as the readers name them, in one jq run: {models: {claude: the sessions', codex:
# the review's, whichever program runs it}, efforts: the same}.
inforce() { # [the control record, when the caller has read it]
  local a c=${1:-}; [ -n "$c" ] || c=$(ctl 2>/dev/null) || c=null
  modelcatalog a || a=null
  jq -c --argjson c "$c" "$SEATNOW"'(first(seatnow("builder"; $c)) // {}) as $b
    | (first(seatnow("reviewer"; $c)) // {}) as $r | {models: {claude: ($b.model // null), codex: ($r.model // null)},
      efforts: {claude: ($b.effort // null), codex: ($r.effort // null)}}' <<<"$a"
}
# The model settings of the two seats, as the Board sets them: {builder, reviewer}, each {model, effort: the
# ones in force (seat()), modelFrom, effortFrom: "control" when the control record sets it, else "seed" (the seed's,
# seed()), choices: the models of the catalog in force in the seat's CLI order, models: the same by CLI (OpenCode's
# without the opencode: mark), efforts: the efforts the program of the model in force takes, agent: that program (null
# when no model is in force), modelEfforts: {<model>: the efforts it takes (modeleffs())}, clis: the installed CLIs
# with their reported models and efforts, and missing: why the seat in force cannot start on this host (MISSING; null
# when it can). judge carries default: the first model of another CLI than the reviewer's.
# settings($c; $e; $h) is that answer in jq, from the catalog (its input), the control record $c, EFFORTS ($e) and
# the host's report $h (hostclis()). The snapshot's settings are pylib.control's (settings() of pylib/control/seats.py).
# shellcheck disable=SC2034 # SETTINGS is read by homes() in lib/views.sh
SETTINGS="$SEATNOW$JUDGENOW$MISSING"'def settings($c; $e; $h): . as $a | (first(seatnow("builder"; $c)) // null) as $b | (first(seatnow("reviewer"; $c)) // null) as $r
    | def offer($s; $x): $x | with_entries(.value = {models: .value, efforts: $e[.key]});
      def gone($now): if $now == null then null else $now | missing($h) end;
      def bycli($m): $m | with_entries(.value |= map(sub("^opencode:"; "")));
      def byagy($cat): reduce (($cat.antigravity // []) + (($h | objects | .antigravity) // [] | arrays | map(strings | ., sub("-(\($e.antigravity | join("|")))$"; ""))))[] as $m
        ({}; .[$m] = ($m | modeleffs("antigravity"; $e; $h)));
      def one($s; $k; $now): ($a | catmodels($s)) as $ok | ($c // {} | .[$k] // {}) as $o
        | (($o.model | type) == "string" and $o.model != "" and (($o.cli // ($a | cliof($o.model))) != null)) as $set
        | {model: ($now.model // null), effort: ($now.effort // null), modelFrom: (if $set then "control" else "seed" end),
           effortFrom: (if $set and $o.effort != null then "control" else "seed" end), choices: $ok, models: bycli($a),
           efforts: $e[$now.agent // {builder: "claude", reviewer: "codex"}[$s]], agent: ($now.agent // null),
           modelEfforts: byagy($a), clis: offer($s; $h), missing: gone($now)};
    {builder: one("builder"; "model"; $b), reviewer: one("reviewer"; "reviewer"; $r),
     judge: (if $r == null then null else ($a | del(.[$r.agent]) | catmodels("judge")) as $ok | ($a | first(judgenow($c; $r)) // null) as $j
       | ($c // {} | .judge // {}) as $o | ($j != null and $o.model != null and ($o.cli == null or $o.cli == $j.agent) and ({model: $o.model, agent: $j.agent} | ocmark | .model) == $j.model) as $set
       | ($j // {model: null, effort: null, agent: null}) + {modelFrom: (if $set then "control" else "seed" end), effortFrom: (if $set and $o.effort != null then "control" else "seed" end),
           choices: ($a | catmodels("judge")), models: bycli($a), efforts: (if $j == null then [] else $e[$j.agent] end), default: $ok[0], modelEfforts: byagy($a), clis: offer("judge"; $h), missing: gone($j)} end)};'
# Why a seat (card, judgeLight, heals, replay, pick models) is refused, on stdout, or nothing when it is taken.
# Checks model shape, CLI resolution (explicit cli, catalog, or prefix), installed CLI, and effort (modeleffs()).
# Never refuses a model because a list lacks it.
seatok() { # <builder|reviewer|judge> <model> [effort] [cli]
  local a h s=$1 m=$2 f=${3:-} cli=${4:-}
  modelname "$m" || { printf '%s is not a well-formed model name\n' "$m"; return 0; }
  modelcatalog a || { echo "conveyor: the model catalog cannot be read; nothing changed" >&2; return 1; }
  h=$(hostclis 2>/dev/null) && [ -n "$h" ] || h=null
  jq -r --arg s "$s" --arg m "$m" --arg f "$f" --arg cli "$cli" --argjson e "$EFFORTS" --argjson h "$h" "$MODELCAT$MISSING"'
    (if $cli != "" then $cli else cliof($m) end) as $g
    | if $cli != "" and ($cli | IN("claude", "codex", "opencode", "antigravity") | not) then "unknown CLI \($cli) (use claude, codex, opencode, antigravity)"
      elif $g == null then "cannot tell which CLI runs \($m): name its CLI (claude, codex, opencode, antigravity)"
      elif ($h | type) == "object" and ({model: $m, agent: $g} | missing($h)) != null then ({model: $m, agent: $g} | missing($h))
      elif $f == "" then empty
      else ($m | modeleffs($g; $e; $h)) as $t | if ($t | index($f)) == null then "\(if $t == $e[$g] then $g else $m end) takes no effort \($f) (it takes \($t | join(", ")))" else empty end end' <<<"$a"
}
# Pick for me (`control card <issue> pick`, the Board's): one call to the project's judge (the judge seat, never the
# issue's own), with no tools and PICK_TIMEOUT at most, that chooses the builder, reviewer and judge settings for the
# issue from the models listed for each seat, given the issue's title and body, its size and areas (SPLITSIZE,
# lib/slices.sh), the project's seats in force and each listed model's price (the price table the Board shows,
# dashboard_limit.py, with the prices in force over it, a model named by an alias priced as its model). Prints one JSON line, {issue, builder, reviewer, judge, model:
# the judge's} with the call's usage, each seat {model, effort (null: none, as an OpenCode builder takes), why}.
# Only the spend is recorded until the owner applies it (`control card`). An answer
# with a seat missing, a model or effort the seat does not take (seatok), or no reason, is refused with why: exit 1.
PICK_TIMEOUT=300
PICKASK='Choose the settings for the one issue below: the model and effort of its builder (the coding session that
builds and fixes the change), its reviewer (who reviews each round of the change) and its judge (who decides which
review findings count). Choose each from the models listed for that seat, and an effort that model'"'"'s program takes
(null where it takes none).
Fit the choice to the issue: a small, clear change needs no large model or high effort; a large or risky one may.
Weigh the price of each model. Answer with one JSON object and nothing else:
{"builder": {"model": "...", "effort": "...", "why": "one line"}, "reviewer": {...}, "judge": {...}}'
cardpick() { # <issue>
  local n=$1 c issue result=ok PICKANS='' PICKMODEL='' PICKUSE='' PICKWHY='' PICKPRICES=''
  c=$(ctl) || return 1
  names || return 1
  issue=$(gh_run issue view "$n" --json number,title,body,labels 2>/dev/null) && jq -e 'objects | .number' <<<"$issue" >/dev/null 2>&1 \
    || { echo "conveyor: issue #$n cannot be read" >&2; return 1; }
  if ! pickcall "$issue" "$c"; then
    echo "conveyor: $PICKWHY" >&2
    result=failed
  elif ! pickanswer "$PICKANS"; then
    result=failed
  fi
  # Group the presses by issue, apart from any card's own seats line.
  [ -z "$PICKUSE" ] || record "seats-$n" "$n" seats "$result" "$PICKUSE"
  [ "$result" = ok ] || return 1
  jq -c --argjson n "$n" --argjson u "$PICKUSE" --arg m "$PICKMODEL" '{issue: $n} + . + $u + {model: $m}' <<<"$PICKANS"
}
pickanswer() { # <the three seats from pickcall>
  local out=$1 s x
  for x in builder reviewer judge; do
    jqget "$out" "$x" s || return 1
    jq -e '(.model | type == "string") and (.effort == null or (.effort | type == "string")) and (.why | type == "string" and test("\\S")) and (.why | test("\n") | not)' <<<"$s" >/dev/null 2>&1 \
      || { echo "conveyor: the judge's answer gave the $x no model, effort and one line of reason: ${s:0:300}" >&2; return 1; }
    s=$(seatok "$x" "$(jq -r .model <<<"$s")" "$(jq -r '.effort // ""' <<<"$s")") || return 1
    [ -z "$s" ] || { echo "conveyor: the judge's choice for the $x is refused: $s" >&2; return 1; }
  done
}
# The usage of one askmodel() call (lib/askmodel.sh) on <agent>, read from its <folder> before the caller removes it, as the
# fields of the call's own card line: {model, effort, sec} and {tokens, usage} as a session's line on its program has
# them. Missing token usage sets unread. If modelUsage lacks a single Claude model ID for haiku, askuse() sets
# model to null and unread even when it can read the tokens. A Claude call's from its JSON output (askmodel() keeps it in
# raw), split as sessionread.jq splits a session's; a Codex call's from its events (err), as codexread.jq reads a
# session's; an OpenCode call's from its events, with OpenCode's cost, as opencoderead.jq reads them; an agy call's
# from its events, as agyread.jq reads them. A Codex call cut off before its turn completed (the timeout) has its
# running total read from the session file Codex kept (rollout()), as judgecall() (lib/review.sh) reads a review
# judge's. The file is kept: the Board reads Codex's session files for its usage reading and API spend. Its callers:
# pickcall() (below), splitcall() (lib/slices.sh) and cardnotesask() (lib/relnotes.sh).
askuse() { # <agent> <folder> <model> <effort> <seconds>
  local s run u=''
  case $1 in
    codex) run=''; s=$(rollout "$2/err"); [ -z "$s" ] || run=$(cxtotal "$s")
      u=$(jq -Rcn --arg m "$3" --arg e "${4:-medium}" --argjson s "$5" --argjson run "${run:-null}" --argjson approvals "$(cxchecks "$s")" "$CODEXREAD"' | {model, effort, sec, stats} + (({tokens, usage} | select(.tokens != null)) // {unread})' "$2/err" 2>/dev/null) ;;
    opencode) u=$(jq -Rcn --arg m "$3" --argjson s "$5" "$OPENCODEREAD"' | {model, sec} + (({tokens, usage} | select(.tokens != null)) // {unread})' "$2/events" 2>/dev/null) ;;
    antigravity) u=$(jq -Rcn --arg m "$3" --arg e "$4" --argjson s "$5" "$AGYREAD"' | {model, effort, sec} + (({tokens, usage} | select(.tokens != null)) // {unread})' "$2/events" 2>/dev/null) ;;
    *) u=$(jq -Rcn --arg m "$3" --arg e "${4:-medium}" --argjson s "$5" '
    [inputs | fromjson? | objects | select(has("result") or has("is_error"))] | last
    | ((.modelUsage | objects | keys) // []) as $ids
    | {effort: $e, sec: $s}
    + ((.usage | objects
       | {i: (.input_tokens | numbers), w: (.cache_creation_input_tokens | numbers), r: (.cache_read_input_tokens | numbers), o: (.output_tokens | numbers),
          h: ((.cache_creation | objects | .ephemeral_1h_input_tokens | numbers) // 0)}
       | select(.i != null and .w != null and .r != null and .o != null)
       | {tokens: {claude: (.i + .w + .o), codex: 0}, usage: {input: .i, write: (.w - .h), write1h: .h, read: .r, output: .o}})
       // {unread: "the judge'"'"'s answer holds no token usage"})
    + (if $m != "haiku" then {model: $m}
       elif ($ids | length) == 1 and ($ids[0] | test("^claude-\\S+$")) then {model: $ids[0]}
       else {model: null, unread: "Claude did not report a single model ID in modelUsage"} end)' "$2/raw" 2>/dev/null) ;;
  esac
  [ -n "$u" ] || u=$(jq -cn --arg m "$3" --arg e "$4" --argjson s "$5" '{model: $m, effort: $e, sec: $s, unread: "the judge'"'"'s answer holds no token usage"}')
  [ -z "$1" ] || u=$(jq -c --arg a "$1" '. + {cli: $a}' <<<"$u" 2>/dev/null || printf '%s\n' "$u") # cli: the CLI the seat ran it on (the Card Inspector's model pill)
  printf '%s\n' "$u"
}
# The judge's call of Pick for me (cardpick()) and of the rule Pick settings (pickjudge(), lib/modelpick.sh), on the
# issue <issue json> ({number, title, body, labels}). Sets the caller's PICKANS, the answer: {builder, reviewer,
# judge}, each {model (null for a blank one), effort (null for none), why} as the judge gave them (nothing else
# checked) or null; PICKMODEL, the judge's model; PICKUSE once the judge was called, the fields of the call's own
# card line from askuse() above, including unread for missing usage or an unresolved haiku ID;
# PICKPRICES, the price table the prompt names ({<model>: {input,
# output}}); and PICKWHY, why it failed: exit 1. With [<seats' models>] ({builder, reviewer, judge}, each [{model, g:
# its program, efforts}], chosen() of lib/modelpick.sh: the pick lists), the prompt lists those models and efforts
# for each seat; else each model in the catalog for the seat's CLI order, at every effort it takes (modeleffs(): an Antigravity
# model's are those the host's report lists it with, else its program's).
# shellcheck disable=SC2034 # PICKANS, PICKMODEL, PICKUSE, PICKPRICES and PICKWHY are the caller's, read by cardpick() and pickjudge()
pickcall() { # <issue json> <control record> [<seats' models>]
  local c=$2 issue=$1 k=${3:-null} a s x h size prices pp p d rc ans out effort model agent t0
  PICKANS='' PICKMODEL='' PICKUSE='' PICKWHY='' PICKPRICES=''
  modelcatalog a || { PICKWHY="the model catalog cannot be read"; return 1; }
  size=$(jq -c --arg area "$AREA" "$SPLITSIZE"' | .doneWhen |= length | .files |= length' <<<"$issue") || { PICKWHY="the issue's size cannot be read"; return 1; }
  pricesget pp || pp='{}'
  prices=$(jq -cn --argjson p "$pp" '{cards: [], prices: $p}' | python3 "$CODE/../.claude/scripts/dashboard_limit.py" cards 2>/dev/null \
    | jq -c --argjson p "$pp" '(.table | with_entries(.value = {input: .value[0], output: .value[1]}) + ($p | with_entries(select(.value.input != null and .value.output != null) | .value |= {input, output}))) as $t
      # Each alias (the built-in ones, then the owner'"'"'s, the first naming one kept, as dashboard_limit.py does) is
      # priced as its model, unless it is a model itself: so the clamp and the prompt price a model named by an alias.
      | reduce ((.aliases // {} | to_entries[]), ($p | to_entries[] | .key as $m | .value | objects | .aliases | arrays | .[] | strings
          | select(. != "" and . != $m) | {key: ., value: $m})) as $x ({}; if has($x.key) then . else . + {($x.key): $x.value} end)
      | $t + with_entries(.key as $a | .value as $m | select(($t | has($a) | not) and ($p | has($a) | not) and ($t | has($m))) | .value = $t[$m])' 2>/dev/null) \
    && [ -n "$prices" ] || prices='{}'
  PICKPRICES=$prices
  s=$(SEATCARD='' seat judge "$c") && jqget "$s" model model effort effort agent agent || { PICKWHY="the project has no judge to ask"; return 1; }
  PICKMODEL=$model
  [ -n "$k" ] || k=null
  h=$(hostclis 2>/dev/null) && [ -n "$h" ] || h=null
  p=$PICKASK$'\n\n'$(jq -r --argjson s "$size" --argjson pr "$prices" --argjson e "$EFFORTS" --argjson h "$h" --argjson i "$issue" --argjson k "$k" \
      --argjson now "$(for x in builder reviewer judge; do SEATCARD='' seat "$x" "$c" || echo null; done | jq -cs '{builder: .[0], reviewer: .[1], judge: .[2]}')" "$MODELCAT"'
    def models($s): if $k == null then . as $a | [catorder($s)[] as $g | ($a[$g] // [])[]
        | {model: ., g: $g, efforts: (if $s == "builder" and $g == "opencode" then [] else modeleffs($g; $e; $h) end)}] else $k[$s] // [] end;
    def list($s): models($s) | map("- \(.model) (\(.g); efforts: \(if .efforts == [] then "none" else .efforts | join(", ") end); "
      + ((.model | priced($pr)) as $x | if $x == null then "no price" else "$\($x.input) input, $\($x.output) output per million tokens" end) + ")") | join("\n");
    "# Models for the builder\n\(list("builder"))\n\n"
    + (if models("reviewer") == models("judge") then "# Models for the reviewer and the judge\n\(list("reviewer"))\n\n"
       else "# Models for the reviewer\n\(list("reviewer"))\n\n# Models for the judge\n\(list("judge"))\n\n" end)
    + "# The project'"'"'s settings now\n" + ($now | to_entries | map("- \(.key): \(.value.model // "none") at \(.value.effort // "no effort")") | join("\n"))
    + "\n\n# The issue'"'"'s size\n\($s.doneWhen) Done-when items, \($s.files) file paths named, \($s.areas) areas, \($s.chars) characters; labels: \([$i.labels[]?.name] | join(", "))"
    + "\n\n# The issue\n#\($i.number) \($i.title // "")\n\n\($i.body // "")"' <<<"$a") || { PICKWHY="the judge's prompt could not be made"; return 1; }
  d=$(mktemp -d) || { PICKWHY="no scratch folder for the judge's call"; return 1; }
  # The judge is the review's, as judgecall() (lib/review.sh) runs it: on the reviewer's route (proxyroute()) and on
  # the account a card's review uses (cardaccts(): its second line, the reviewAccount, only with a Claude reviewer;
  # else the builder's account, as RACCT is then unset).
  mapfile -t x < <(SEATCARD='' cardaccts "$c")
  t0=$SECONDS
  # The project's judge, as the prompt names it: never the issue's own (SEATCARD empty), whose model the line would misname.
  out=$(SEATCARD='' PROXY_ROLE=reviewer ASKSEAT=judge askmodel "$d" "$PICK_TIMEOUT" "$effort" "$(jq -c --arg a "${x[1]-${x[0]-}}" '.account = (if $a == "" then null else $a end)' <<<"$c")" "$p"); rc=$?
  ans=$(cat "$d/answer" 2>/dev/null)
  # A Codex judge set by family name runs on the model id askmodel() resolved it to: the line names that one, which
  # the Board has a price for.
  [ ! -s "$d/model" ] || { model=$(head -n 1 "$d/model"); PICKMODEL=$model; }
  # The call's usage, as a session's line has it (askuse(), above).
  PICKUSE=$(askuse "$agent" "$d" "$model" "$effort" $((SECONDS - t0)))
  rm -rf "$d"
  [ "$rc" = 0 ] && [ -z "$out" ] || { PICKWHY="the judge ($model) did not answer: ${out:-exit $rc; 124 is the ${PICK_TIMEOUT}s timeout}"; return 1; }
  # The answer's JSON object: from its first { to its last }.
  PICKANS=$(jq -Rsc '(index("{")) as $i | (rindex("}")) as $j | if $i == null or $j == null then error("no JSON object") else .[$i:$j + 1] | fromjson end
      | {builder, reviewer, judge} | map_values(if type == "object" then {model: (.model | if type == "string" and (test("\\S") | not) then null else . end), effort: (.effort | if . == "" then null else . end), why} else null end)' <<<"$ans" 2>/dev/null) \
    || { PICKANS=''; PICKWHY="the judge's answer held no JSON object of the three seats: ${ans:0:300}"; return 1; }
}
# The tag of this project's devbox suite machine, which `control suite-machine devbox` leases it under and a preset's
# apply writes (lib/preset.sh): a box leased for one project is never another's.
suitetag() { printf 'conveyor-suite-%s\n' "${REPO//[^A-Za-z0-9._-]/-}"; }
# How long a devbox suite machine idles before it stops itself (SUITEIDLE), its default size (SUITESIZE) and ssh folder
# (SUITEDIR) are read above from control-defaults.json (defaults.suiteMachine).
# suitekeep($o): the devbox suite machine given with the setupAt of the record's machine $o when it is the same box: the
# same tag and box, and with no box named the same size (a named box has its own size; a new box, or a new size of a
# tagged box, is a new box). `control suite-machine devbox` and a preset's apply (lib/preset.sh) keep it so.
SUITEKEEP='def suitekeep($o): if $o.kind == "devbox" and $o.tag == .tag and ($o.box // "") == (.box // "") and ((.box // "") != "" or $o.size == .size) and $o.setupAt then .setupAt = $o.setupAt else . end; '
# The rule Test step at solo (no Test step while Cards at once is 1) with the rule Only the Test step runs tests on: no
# test would run before a card lands, so control() and a preset's apply (lib/preset.sh) refuse a record that has both.
SOLOBAD='teststep=solo with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two back'
solobad() { jq -e '.rules.teststep == "solo" and .rules.teststeponly == true' <<<"$1" >/dev/null 2>&1; }
# The rule Skip the Test step with the rule Only the Test step runs tests on: the same, in either order.
TESTSKIPBAD='testskip=on with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two off first'
testskipbad() { jq -e '.rules.testskip == true and .rules.teststeponly == true' <<<"$1" >/dev/null 2>&1; }
# Whether `serve` runs the whole test on main (maintest(), lib/followups.sh): the control record's rules.nightly
# (`control rules nightly=on|off`), off by default and in a record without it. A record that cannot be read is off.
nightlyon() { local c; c=$(ctl 2>/dev/null) && jq -e '.rules.nightly == true' <<<"$c" >/dev/null 2>&1; }
# The nightly run's notice, one text for doctor's line (doctor(), lib/setup.sh), the Tests page's chip and the loop
# start's Needs you note (nightlyask()), which the snapshot gets as its fact nightlyoff (snapfacts(), lib/snapshot.sh).
NIGHTLYOFF='test.main is set, but the nightly run is off (rules.nightly): the whole test on main runs only when you start it'
# Whether the notice holds: the pack names test.main and the rule is off (nightlyon()). A pack that cannot be read names none.
nightlyoff() { local m; packget test.main m 2>/dev/null && [ -n "$m" ] && ! nightlyon; }
# Under the lock, at the loop's start (run(), lib/run.sh): a record on disk with no rules.nightly key (one an older
# engine wrote, from before the rule) and no nightlyAsked, in a project where the notice holds, gets one Needs you note,
# nightlyNote {at, reason: the notice and the commands of the rule}, and nightlyAsked true, so no later start writes
# it again. The write puts the rule's default in the record too. The owner's `control rules nightly=on|off` clears the
# note (pylib/control/rules.py), as the snapshot hides it while the rule is on. It starts no run.
nightlyask() {
  local c new
  [ -s "$CONTROL" ] && jq -e '((.rules // {}) | has("nightly")) or .nightlyAsked == true | not' "$CONTROL" >/dev/null 2>&1 && nightlyoff || return 0
  c=$(ctl) && new=$(jq -c --arg t "$(clock)" --arg r "$NIGHTLYOFF. Turn it on with \`conveyor.sh control rules nightly=on\`, or keep it off with \`conveyor.sh control rules nightly=off\`." \
    '.nightlyAsked = true | .nightlyNote = {at: $t, reason: $r}' <<<"$c") && ctlput "$c" "$new"
}
# Why the record <new> is refused for its test rules: TESTSKIPBAD and SOLOBAD, each that holds, on one line; nothing
# when neither holds. With <old>, a record whose teststep, teststeponly and testskip are as in <old> passes: an action
# that changes none of them (a read, stop) is not refused for a pair an older engine saved. control() leaves <old>
# out for a rules command that names one of the three, so that command is checked whole.
testrulesbad() { # <new record> [<old record>]
  local w=''
  [ -z "${2:-}" ] || ! jq -en --argjson a "$1" --argjson b "$2" '[$a.rules | .teststep, .teststeponly, .testskip] == [$b.rules | .teststep, .teststeponly, .testskip]' >/dev/null 2>&1 || return 0
  ! testskipbad "$1" || w=$TESTSKIPBAD
  ! solobad "$1" || w=${w:+$w; }$SOLOBAD
  printf '%s' "$w"
}
# The review rules in force, as one line `<reviewsmax> <reviewsmin> <on|off>`: each the control record's rule
# (rules.reviewsmax, rules.reviewsmin, rules.minorstop; null is not set), else the pack's review.maxReviews,
# review.minReviews or review.minorStop, else the schema's default (3, 1 and on: the review rounds of before these rules).
# Read by reviewsnow(), for afterreview()'s loopstop() (lib/card.sh), by snapfacts() and rows(), and, with a record of no
# rules (the pack's values alone), by ctlpy() for `control rules`, which refuses a reviewsmin over reviewsmax by the same
# order (reviewsbad(), pylib/control/rules.py). Each number is printed whole (a pack's 2.0 as 2), and the reviewsmin is at
# most the reviewsmax (a record's reviewsmin over a pack's review.maxReviews lowered since reads as that reviewsmax; each
# other rule stays as set). Fails only when the record or the pack does not read.
reviewrules() { # [the control record, when the caller has read it]
  local c=${1:-} mx mn ms
  packget review.maxReviews mx review.minReviews mn review.minorStop ms || return 1
  [ -n "$c" ] || c=$(ctl 2>/dev/null) || return 1
  jq -er --argjson mx "$mx" --argjson mn "$mn" --argjson ms "$ms" 'objects | .rules
    | ((.reviewsmax // $mx) | floor) as $x | ([((.reviewsmin // $mn) | floor), $x] | min) as $n
    | "\($x) \($n) \(if (if .minorstop == null then $ms else .minorstop end) then "on" else "off" end)"' <<<"$c" 2>/dev/null
}
# The review rules a review of <card> is read by (afterreview(), lib/card.sh): reviewrules()'s line, or, when the
# record or the pack does not read, MAX_REVIEWS, 1 and on (the rules' defaults), said on stderr.
reviewsnow() { # <card>
  reviewrules && return
  echo "conveyor: card $1: the review rules could not be read (the control record or the pack's review fields); this review is read as at reviewsmax $MAX_REVIEWS, reviewsmin 1, minorstop on" >&2
  echo "$MAX_REVIEWS 1 on"
}
# The cap in force: the control record's, else the seed's (CAP0); nothing when the record does not read.
capnow() { # [the control record, when the caller has read it]
  local c=${1:-}; [ -n "$c" ] || c=$(ctl 2>/dev/null) || c=null
  jq -e --argjson d "$CAP0" 'objects | .cap // $d' <<<"$c" 2>/dev/null
}
# The Board's Setup box (POST /control with setup: true) sets CONVEYOR_SETUP_KEYS to the rules its action changes, as
# onboarded.rules names them (setup_rules(), dashboard_server_base.py; conveyor.sh keeps it as SETUPKEYS): the first of
# them the record <c>, read under the records' lock, holds as confirmed refuses the action (exit 1), so a confirmation
# saved while the setup waited for the lock is never overwritten. Unset: no check. Any value but a JSON array of rule
# names, or a record whose onboarded.rules is not one, is refused too.
setupkept() { # <c>
  local k
  [ -n "${SETUPKEYS+x}" ] || return 0
  k=$(jq -nr --argjson c "$1" --arg k "$SETUPKEYS" '($k | try fromjson catch null) as $k | ($c.onboarded.rules // []) as $r
    | if ($k | type) != "array" or ($k | any(type != "string")) or ($r | type) != "array" then error("bad")
      else first($k[] | select(IN($r[]))) // empty end' 2>/dev/null) \
    || { echo "conveyor: the setup's rules $SETUPKEYS (CONVEYOR_SETUP_KEYS) are not a JSON array of rule names, or the record's onboarded.rules is not one; nothing changed" >&2; return 1; }
  [ -z "$k" ] || { echo "$k is already set; the setup does not change it" >&2; return 1; }
}
# The Board's Undo of a setting (POST /control with undoes: undoes_script(), dashboard_server_base.py) sets
# CONVEYOR_UNDOES to the change it undoes, its steps of settings, each [action, [arguments]] (conveyor.sh keeps it as
# UNDOES). What stays true: an Undo writes a value only while that change, made again now, would leave the value as
# it is, so a save made since (another tab, a command) is never overwritten, and a value no step of the change sets is
# never checked. Under the lock of the Undo's write (control()'s, or the pack's: conveyor.sh), the Undo and then the
# change are each made on a copy of the control record and the pack (undodry()); at each value the Undo would change
# where the change made again leaves another, or when the change cannot be made again, the Undo is refused (exit 3).
# Unset, or no action (a read, as the host's `control` after the Undo): no check. Steps of no shape it reads, an action
# that is no setting of the Rules tab (as UNDO_ACTIONS, dashboard_server_base.py), are refused (exit 1).
UNDOACTS='^(rules|cap|lanes|guard|guard-5h|codex-guard|codex-guard-5h|atonce|suite-mode|fix-session|build-prompt|suite-machine|judge|model|reviewer|relnotes|heals|account|review-account|account-order|start|dep-guard|land-as|pr-merge|push-check|push-tests-on|push-ci|push-checks|card-checks|deploy-checks|standing|split-limits|pick-models)$'
undokept() { # [action [arguments]]: the Undo about to be made
  local d n i k='' f st=()
  [ -n "${UNDOES+x}" ] && [ -n "${1:-}" ] || return 0
  n=$(jq -r --arg re "$UNDOACTS" 'if type == "array" and length > 0 and length <= 100 and all(.[]; type == "array" and length == 2
      and (.[0] | type == "string" and test($re)) and (.[1] | type == "array" and all(.[]; type == "string"))) then length else error("bad") end' <<<"$UNDOES" 2>/dev/null) \
    && [ -n "$n" ] && [[ ${1:-} =~ $UNDOACTS ]] \
    || { echo "conveyor: the change $UNDOES (CONVEYOR_UNDOES) is not a JSON array of [action, [arguments]] steps of settings, or $1 is no setting; nothing changed" >&2; return 1; }
  # Each copy as undodry() names it: <dir>/control.json and <dir>/.conveyor/project.json.
  d=$(mktemp -d) || return 1
  for f in u r; do mkdir -p "$d/$f/.conveyor" && { [ ! -e "$CONTROL" ] || cp "$CONTROL" "$d/$f/control.json"; } \
    && { [ ! -e "$PACK" ] || cp "$PACK" "$d/$f/.conveyor/project.json"; } || { rm -rf "$d"; return 1; }; done
  undodry "$d/u" "$@"  # an Undo its own run refuses is refused there, with its reason
  for ((i = 0; i < n; i++)); do
    mapfile -d '' st < <(jq -j --argjson i "$i" '.[$i] | .[0], "\u0000", (.[1][] | ., "\u0000")' <<<"$UNDOES")
    undodry "$d/r" "${st[@]}" || { k="the change $(jq -c --argjson i "$i" '.[$i]' <<<"$UNDOES") cannot be made again now"; break; }
  done
  if [ -z "$k" ]; then for f in "$CONTROL:control.json" "$PACK:.conveyor/project.json"; do
    [ ! -e "$d/u/${f##*:}" ] || k=$(jq -nr --slurpfile a "${f%:*}" --slurpfile u "$d/u/${f##*:}" --slurpfile r "$d/r/${f##*:}" "$UNDODIFF") || k="${f%:*} does not read"
    [ -z "$k" ] || break
  done; fi
  rm -rf "$d"
  [ -z "$k" ] || { echo "conveyor: another save changed this setting since the change this undoes ($k); nothing changed" >&2; return 3; }
}
# undokept()'s check of one file, as it is ($a), with the Undo made ($u) and with the change made again ($r): the first
# value the Undo changes that the change made again leaves another, as "<path> is <now> now, not <the change's>"; none
# when there is none. A value is a leaf: an object is compared key by key, a list whole.
# shellcheck disable=SC2016 # jq's variables
UNDODIFF='def d($x; $y; $p): if ($x | type) == "object" and ($y | type) == "object" then ([$x, $y] | map(keys[]) | unique[]) as $k | d($x[$k]; $y[$k]; $p + [$k])
  elif $x == $y then empty else $p end;
  $a[0] as $a | $r[0] as $r | first(d($a; $u[0]; []) as $p | select(($r | getpath($p)) != ($a | getpath($p)))
    | "\($p | join(".")) is \($a | getpath($p) | tojson) now, not \($r | getpath($p) | tojson)") // empty'
# The action <action> made on the copies of the control record and the pack in <dir> (undokept()), its output dropped:
# the pack commands as conveyor.sh runs them, with <dir> as main, as each loads the pack's path again (PACK,
# lib/packread.sh); and none of the Undo's check again.
undodry() { # <dir> <action> [arguments]
  # shellcheck disable=SC1091,SC2034 # the engine's own commands; the paths are read by what they run
  ( unset UNDOES CTLSYNC; CONTROL=$1/control.json PACK=$1/.conveyor/project.json HOLDLOG=$1/holds.jsonl PACKLOCKED=1
    a=$2; d=$1; shift 2
    case $a in
      split-limits) MAIN=$d; set -- split-limits "$@"; . "$HERE/commands/split-limits.sh" ;;
      standing) MAIN=$d; set -- auto standing "$@"; . "$HERE/commands/auto.sh" ;;
      pick-models) MAIN=$d; set -- pick models "$@"; . "$HERE/commands/pick.sh" ;;
      *) control "$a" "$@" ;;
    esac ) > /dev/null 2>&1
}
# The check of an OpenCode builder, fix or test-fix seat as it is set (`control model|fix|test-fix opencode <model>
# [effort]`), and of a Self-heals step set to an OpenCode model (`control heals
# <step> opencode:<model> [effort]`), before the lock (commands/control.sh): one OpenCode run of the model at the effort as its variant
# (ocmodel(), lib/paths.sh), "Reply with the one word OK.", 60 s at most, --standalone --archived, in a folder of its
# own with no project config and every tool denied. It runs when an effort is given, or with none when the model is
# not in the host's OpenCode list (hostclis()); with no effort and a listed model, none runs. OpenCode's "Invalid model
# reference" and "Variant unavailable" refuse the set (exit 2, nothing written); any other end (a timeout, no sign-in)
# lets it go on, as a model that cannot run fails in the card. An effort none of EFFORTS.opencode, a model name
# control() refuses and an OpenCode not on PATH are left to control(), which says why.
# A model name a seat takes (control(), occheck()): one word that starts with a letter or a digit, so no CLI reads it
# as an option.
modelname() { local re='^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$'; [[ $1 =~ $re ]]; }
occheck() { # <the host's OpenCode models, a JSON list, or null> <model> [effort]
  local d o
  [ $# -ge 2 ] && [ $# -le 3 ] && modelname "$2" && command -v opencode >/dev/null || return 0
  if [ $# = 3 ]; then jq -en --argjson e "$EFFORTS" --arg x "$3" '$e.opencode | index($x)' >/dev/null || return 0
  elif jq -en --argjson l "${1:-null}" --arg m "${2#opencode:}" '$l | arrays | any(.[]; . == $m)' >/dev/null 2>&1; then return 0; fi
  d=$(mktemp -d) || return 1
  o=$(cd "$d" && OPENCODE_CONFIG_CONTENT='{"permission": {"*": "deny"}}' OPENCODE_DISABLE_PROJECT_CONFIG=1 \
    timeout --kill-after=10 60 opencode run --standalone --archived --format json -m "$(ocmodel "$2" "${3:-}")" <<<'Reply with the one word OK.' 2>&1)
  rm -rf "$d"
  if [[ $o == *'Invalid model reference'* ]]; then
    echo "conveyor: OpenCode has no model ${2#opencode:}. A model is <provider>/<model>, as \`opencode models\` lists it." >&2; return 2
  elif [[ $o == *'Variant unavailable'* ]]; then
    echo "conveyor: ${2#opencode:} has no effort $3 on OpenCode. Pick another effort, or Default effort." >&2; return 2
  fi
}
# Highest issue number in the active tracker (0 when there are none); fails if the list cannot be read.
newestissue() {
  local raw tt=github
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" = github ]; then
    raw=$(gh_run --timeout 60 issue list --state all --limit 1 --json number 2>/dev/null) \
      && jq -e '.[0].number // 0 | numbers' <<<"$raw"
  else
    raw=$(TRACKER_TIMEOUT=60 tracker_call list_issues '{"state":"all"}' 2>/dev/null) \
      && jq -e 'arrays | map(.number | numbers) | max // 0' <<<"$raw"
  fi
}
# Under the lock: one change to the control record, written whole beside it and moved into place, so a reader finds
# the old record or the new one. With no action, prints the record as it now stands; an action prints one line,
# `conveyor: control <action> <arguments>: saved` (ctlsaid()). A bad action or argument changes nothing: exit 2.
# ctlsaid: that one line, also printed by commands/control.sh for a hold or release of card ids and issue numbers.
ctlsaid() { local IFS=' '; printf 'conveyor: control %s: saved\n' "$*"; } # <action> [arguments]
control() { # [action [arguments]]
  local c a=${1:-} f=. new x o ag es bx sz by said top=0 p='' ov='' open='' hc='' ma='' pw='' um='' bf='[]' reliss='' rben=0 fl=0 lw=() rl=() ul=()
  c=$(ctl) || return 1
  setupkept "$c" || return 1
  undokept "$@" || return
  [ $# = 0 ] || shift
  # An action's one line on success, its arguments as given (some branches below change $@).
  said=$(ctlsaid "$a" "$@")
  bad() { echo "usage: conveyor.sh control [pause [--for <duration> | --until <UTC|HH:MM>] | resume | stop | cap <1-100|off> [keep [edit <json array, null for a lane kept> from <json array>]] | lanes <json array> [from <json array>] | lanes edit <json array, null for a lane kept> [from <json array>] | lanes lend <on|off> | guard <1-100|off> | guard-5h <1-100|off> | codex-guard <1-100|off> | codex-guard-5h <1-100|off> | atonce <number> | suite-mode <serial|parallel> | fix-session <resume|fresh> | build-prompt <full|lean> | tests-from <UTC time | clear> | suite-machine <local | ssh <target> [--dir <d>] | devbox [--size <s>] [--box <name>] [--setup-at <time>] | actions [--machines <1-256>]> | hold [--released <UTC time>] <issue>... | release [--plain | --benefit | --undo <UTC time>] <issue>... | refresh <issue> | now [--undo <UTC time>] <issue | card id> | adopt <issue>... | adopt since <UTC time> | filing <on|off> | order [--was <json list>] <issue | card id>... | unpin <issue | card id>... | rules <P0|P1|P2|P3|p3fix|followups|push|visible|lint|willcheck|failfast|teststeponly|testskip|pushbatch|flakyheld|docsweeps|harmbatch|healbatch|nightly|testissues|foremanissues|followupissues|releaseissues|relnotes|splitissues|<areaPrefix><name>>=<on|off>... | rules split=<off|shadow|on> | rules pick=off | rules pick=on | rules healsdays=<1-3650> | rules batchsize=<1-20> | rules followupdepth=<1-5> | rules blockrun=<0-100> | rules <cardusd|issueusd|dayusd>=<1-100000|off> | rules pushbatchwhen=<1-100|HH:MM> | rules quiet=<HH:MM-HH:MM|off> | rules pushbatchtests=<linked|all> | rules teststep=<on|solo> | rules p2followups=<queue|hold|batch> | rules <reviewsmax|reviewsmin>=<1-50> | rules minorstop=<on|off> | model <cli> <model> [effort] | model default | reviewer <cli> <model> [effort] | reviewer default | judge <cli> <model> [effort] | judge default | tests <cli> <model> [effort] | tests default | relnotes <cli> <model> [effort] | relnotes default | fix <cli> <model> [effort] | fix default | test-fix <cli> <model> [effort] | test-fix default | judge <on|off> | judge skip-p01 <on|off> | judge always [<kind>...] | judge rare <P2|P3>... | judge rare none | judge light <model> [effort] | judge light default | account [<name>] | review-account [<name>] | account-order <claude|codex> <default|name>... | account-order <claude|codex> --clear | account-policy <json> | start <queue|held> | start queue filed | start collaborator <queue|held> | dep-guard <on|off> | flakyheld <on|off> | land-as <main|pr|default> | pr-merge <button|release|idle|default> | push-check <on|off|default> | push-tests-on <local|actions> | push-ci <on|off|default> | card-checks <workflow <path|clear> | paths <path>... | paths clear | wait <1-20> | repair <on|off>> | deploy-checks workflow <path|clear> | push-checks <name>... | push-checks clear | force <issue> | depends <issue> <add|remove> <issue>... | onboarded <rule>... | card <issue> <builder|reviewer|judge> <model> [effort] | card <issue> [builder|reviewer|judge] clear | card <issue> pick | heals <check.first|check.second|fix.fixer|fix.judge|fix.second> [<cli>] <model> [effort] | heals <check.first|check.second|fix.fixer|fix.judge|fix.second> default | audits <scanner|default> --model <cli>:<model>:<effort> [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | audits <scanner|default> --skeptic <cli>:<model>:<effort>|off | audits <scanner|default> --reset]" >&2; return 2; }
  nums() { local x; for x; do [[ $x =~ ^[1-9][0-9]{0,8}$ ]] || return 1; done; }
  # A main-red fix card is of no issue (issue 0), named by its card id: there is nothing of it to hold or release.
  case $a in hold | release) for x; do [[ ! $x =~ ^(0+|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0)$ ]] || {
    echo "conveyor: a main-red fix card, shown as \"Main is red (<commit>)\", has no issue to $a ($x). Give back a blocked one with \`conveyor.sh retry <card id>\`, or close it with \`conveyor.sh shut <card id>\`; nothing changed" >&2; return 2; }; done ;; esac
  case $a in
    '') [ $# = 0 ] || { bad; return; } ;;
    pause) { [ $# = 0 ] || { [ $# = 2 ] && { [ "$1" = --for ] || [ "$1" = --until ]; }; }; } || { bad; return; } ;;
    resume | stop) [ $# = 0 ] || { bad; return; }; f='.mode = {resume: "run", stop: "stop"}[$a] | .pauseUntil = null | if $a == "resume" then .signin = null else . end' ;;
    # A lower cap drops the lanes past it, their kinds with them (cap off: past the seed's, CAP0); a higher one adds
    # open lanes, as a lane the record does not list is open. With keep (the Board's setup Next and its Undo of a
    # Cards at once change, which read the lanes from a snapshot or an answer that can be older than the record), a
    # cap that would drop a lane with kinds changes nothing:
    # checked here on the record read under the lock, so a `control lanes` saved after that snapshot is never cut.
    # `cap <n> keep edit <lanes> from <lanes>` (the Board's Undo of a lower cap) also puts back the lanes that cap cut,
    # as `lanes edit ... from` does, in the same write (cap() of pylib/control/core.py, which checks both lists): both
    # or nothing is saved.
    cap) { [ $# = 1 ] || { [ $# = 2 ] && [ "$2" = keep ]; } || { [ $# = 6 ] && [ "$2 $3 $5" = 'keep edit from' ]; }; } \
      && [[ $1 =~ ^(100|[1-9][0-9]?|off)$ ]] || { bad; return; }
      if [ $# = 2 ]; then
        x=$(jq -r --argjson c0 "$CAP0" --arg v "$1" '(if $v == "off" then $c0 else ($v | tonumber) end) as $n
          | [(.lanes // []) | to_entries[] | select(.key >= $n and (.value | length) > 0) | "Card \(.key + 1)"] | join(", ")' <<<"$c") || return 1
        [ -z "$x" ] || { echo "conveyor: control cap $1 keep: it would cut the kinds of $x (control lanes); nothing changed" >&2; return 2; }
      fi
      f='.cap = ($v[0] | if . == "off" then null else tonumber end) | if .lanes then .lanes = .lanes[:(.cap // $c0)] else . end' ;;
    # lanes: what kinds of card each card at once may start, Card 1 first, each lane's kinds in priority order ([]: open;
    # lib/cardlanes.sh); `lanes lend on|off`: whether a lane none of whose kinds is queued starts any card meanwhile.
    # With from <lanes> (the Board's Undo, made over the lanes its change left), the lanes change only while the record
    # holds those (none listed: []): checked on the record read under the lock, so a `control lanes` saved since that
    # change is never overwritten.
    # `lanes edit <array>` (the Board's Lanes edits and their Undo, drawn from a snapshot, at most the cap shown): Card 1
    # first, each item a lane to save or null for a lane it leaves as the record holds it, read here under the lock, as
    # is each lane past the array: a `control lanes` saved after that snapshot, or a lane past the cap shown, is never
    # dropped. An item may also hold a lane the edit leaves as it was (All open sends [] for every lane shown, open ones
    # too); the array holds 1 to LANESMAX items. `lanes edit <array> from
    # <lanes>` (the Board's Undo of an edit) changes them only while the record holds those lanes, as above.
    lanes) if [ "${1:-}" = lend ]; then [ $# = 2 ] && [[ $2 =~ ^(on|off)$ ]] || { bad; return; }; f='.laneLend = ($v[1] == "on")'
      else
        if [ "${1:-}" = edit ]; then { [ $# = 2 ] || { [ $# = 4 ] && [ "$3" = from ]; }; } || { bad; return; }
          jq -se --argjson k "$LANEKINDS" --argjson m "$LANESMAX" 'length == 1 and (.[0] | type == "array" and length >= 1 and length <= $m and all(. == null or (type == "array" and all(type == "string" and IN($k[])) and length == (unique | length))))' <<<"$2" >/dev/null 2>&1 \
            || { echo "conveyor: control lanes edit: \"$2\" is not a JSON array of 1 to $LANESMAX items, each null (a lane kept) or an array of kinds with none twice, of $(jq -r 'join(", ")' <<<"$LANEKINDS"); nothing changed" >&2; return 2; }
          f='($v[1] | fromjson) as $e | (.lanes // []) as $r | .lanes = [range([($e | length), ($r | length)] | max) as $i | ($e[$i] // $r[$i] // [])]'
          [ $# = 2 ] || lw=("$4")
        else { [ $# = 1 ] || { [ $# = 3 ] && [ "$2" = from ]; }; } || { bad; return; }
          f='.lanes = ($v[0] | fromjson)'
          lw=("$1"); [ $# = 1 ] || lw+=("$3")
        fi
        # lw: each whole list of lanes named, the one saved and the one after from (the last argument).
        for x in "${lw[@]}"; do
          jq -se --argjson k "$LANEKINDS" --argjson m "$LANESMAX" 'length == 1 and (.[0] | type == "array" and length <= $m and all(type == "array" and all(type == "string" and IN($k[])) and length == (unique | length)))' <<<"$x" >/dev/null 2>&1 \
            || { echo "conveyor: control lanes: \"$x\" is not a JSON array of at most $LANESMAX lanes, each an array of kinds with none twice, of $(jq -r 'join(", ")' <<<"$LANEKINDS"); nothing changed" >&2; return 2; }
        done
        if [ $# -ge 3 ] && ! jq -e --argjson w "${!#}" '(.lanes // []) == $w' <<<"$c" >/dev/null; then
          echo "conveyor: control lanes from: the lanes are $(jq -c '.lanes // []' <<<"$c") now, not ${!#}: they changed since; nothing changed" >&2; return 2
        fi
      fi ;;
    guard | guard-5h | codex-guard | codex-guard-5h)
      [ $# = 1 ] && [[ $1 =~ ^(100|[1-9][0-9]?|off)$ ]] || { bad; return; }
      case $a in
        guard) f='.guard = ($v[0] | if . == "off" then null else tonumber end)' ;;
        guard-5h) f='.guard5h = ($v[0] | if . == "off" then null else tonumber end)' ;;
        codex-guard) f='.codexGuard = ($v[0] | if . == "off" then null else tonumber end)' ;;
        codex-guard-5h) f='.codexGuard5h = ($v[0] | if . == "off" then null else tonumber end)' ;;
      esac ;;
    # atonce: the most test files a parallel release suite runs at once, and the slot limit for full-suite and Push landed runs (suiteAtOnce; relatonce() caps it at the test slots).
    atonce) [ $# = 1 ] || { bad; return; }
      [[ $1 =~ ^[1-9][0-9]{0,2}$ ]] || { echo "conveyor: control atonce: \"$1\" is not a whole number from 1 to 999 (the most test files a parallel release suite runs at once, and the slot limit for full-suite and Push landed runs); nothing changed" >&2; return 2; }
      f='.suiteAtOnce = ($v[0] | tonumber)' ;;
    # suite-mode: how a release's suite runs its test files when the command names no mode (suiteMode, release-prep.sh).
    suite-mode) [ $# = 1 ] || { bad; return; }
      [[ $1 =~ ^(serial|parallel)$ ]] || { echo "conveyor: control suite-mode: \"$1\" is not serial or parallel; nothing changed" >&2; return 2; }
      f='.suiteMode = $v[0]' ;;
    # fix-session: whether a review fix or a test fix resumes the card's warm session (resume) or starts a fresh one
    # (fixSession, session1() in lib/session.sh).
    fix-session) [ $# = 1 ] && [[ $1 =~ ^(resume|fresh)$ ]] || { bad; return; }; f='.fixSession = $v[0]' ;;
    # build-prompt: all card rules (full) or the short rules (lean) for each builder (buildlean() in lib/buildprompt.sh).
    build-prompt) [ $# = 1 ] && [[ $1 =~ ^(full|lean)$ ]] || { bad; return; }; f='.buildPrompt = $v[0]' ;;
    # tests-from: the test history's start (testsFrom, histstart() in lib/testfiles.sh): a UTC time, 2026-11-21T00:00:00Z,
    # or clear. Nothing is deleted; the readers of the test history count only what is on or after it.
    tests-from) [ $# = 1 ] || { bad; return; }
      [ "$1" = clear ] || { [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && jq -en --arg t "$1" '$t | fromdate' >/dev/null 2>&1; } \
        || { echo "conveyor: control tests-from: \"$1\" is not a UTC time like 2026-11-21T00:00:00Z, or clear; nothing changed" >&2; return 2; }
      f='.testsFrom = ($v[0] | if . == "clear" then null else . end)' ;;
    # suite-machine: where a release's whole suite runs (suiteMachine, lib/suitehost.sh): here, or a Linux box over ssh,
    # its folder there ~/conveyor-suite unless --dir names one (~, a path under ~/, or a full path). A target is
    # user@host or a host (an ssh config name too), never one that ssh would read as an option. devbox: a Namespace
    # Devbox of --size (4x8 unless given), leased under the tag conveyor-suite-<project>, and stopped when idle for 15m; with --box <name>, the
    # devbox of that name that the account already has, started and used as it is, with no devbox acquired. Saved again
    # with the same box, or with no box named and the same size, it keeps the setupAt of the box (a named box has its own size; a new box, or a new size of a tagged box, is a new box); --size <s> --setup-at <time> sets it (the Board's Undo).
    suite-machine) if [ "$*" = local ]; then f='.suiteMachine = {kind: "local"}'
      elif [ "${1:-}" = devbox ]; then
        # --setup-at <time>: the Board's Undo puts back the setupAt of the box the record had before this machine was chosen, and
        # needs the --size beside it. --box <name>: a devbox the account already has, used as it is (no devbox is acquired).
        x=$SUITESIZE es='' bx='' sz=''
        shift
        while [ $# -gt 0 ]; do
          [ $# -ge 2 ] || { bad; return; }
          case $1 in --size) x=$2 sz=1 ;; --box) bx=$2 ;; --setup-at) es=$2 ;; *) bad; return ;; esac
          shift 2
        done
        [ -z "$es" ] || [ -n "$sz" ] || { bad; return; }
        [[ $x =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "conveyor: control suite-machine: \"$x\" is not a devbox size (such as 4x8); nothing changed" >&2; return 2; }
        [[ -z $bx || $bx =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "conveyor: control suite-machine: \"$bx\" is not a devbox name; nothing changed" >&2; return 2; }
        [[ -z $es || $es =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] || { echo "conveyor: control suite-machine: \"$es\" is not a time such as 2026-11-20T15:04:00Z; nothing changed" >&2; return 2; }
        # jq reads a --size among its arguments as its own option: the values alone are given.
        set -- devbox "$x" "$(suitetag)" "$es" "$bx" "$SUITEIDLE"; f="$SUITEKEEP"'.suiteMachine as $o | .suiteMachine = {kind: "devbox", size: $v[1], tag: $v[2], idleStop: $v[5]}
          | if $v[4] != "" then .suiteMachine.box = $v[4] else . end
          | if $v[3] != "" then .suiteMachine.setupAt = $v[3] else .suiteMachine |= suitekeep($o) end'
      elif [ "${1:-}" = actions ]; then
        x=$SUITEMACHINES
        shift
        while [ $# -gt 0 ]; do
          [ $# -ge 2 ] || { bad; return; }
          case $1 in --machines) x=$2 ;; *) bad; return ;; esac
          shift 2
        done
        [[ $x =~ ^([1-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-6])$ ]] \
          || { echo "conveyor: control suite-machine: \"$x\" is not a whole number from 1 to 256 (GitHub's limit for a matrix); nothing changed" >&2; return 2; }
        set -- actions "$x"; f='.suiteMachine = {kind: "actions", machines: ($v[1] | tonumber)}'
      elif [ "${1:-}" = ssh ] && { [ $# = 2 ] || { [ $# = 4 ] && [ "$3" = --dir ]; }; }; then
        [[ $2 =~ ^[A-Za-z0-9._][A-Za-z0-9._@-]*$ ]] || { echo "conveyor: control suite-machine: \"$2\" is not an ssh target (user@host or a host); nothing changed" >&2; return 2; }
        [ $# = 2 ] || { [[ $4 =~ ^(~$|~/|/) ]] && [[ $4 != *$'\n'* ]]; } || { echo "conveyor: control suite-machine: \"$4\" is not ~, a folder under ~/ or a full path; nothing changed" >&2; return 2; }
        # jq reads a --dir among its arguments as its own option: the folder alone is given.
        set -- ssh "$2" "${4:-$SUITEDIR}"; f='.suiteMachine = {kind: "ssh", target: $v[1], dir: $v[2]}'
      else bad; return; fi ;;
    # hold: each issue named held, and its released entry taken out, unless a split holds it as its umbrella
    # (CONVEYOR_HOLDBY=split: splitcheck(), lib/slices.sh, and revive(), lib/run.sh): the entry keeps the sum of the
    # text the owner said yes to, which its parts read (relbody(), lib/pick.sh). Bug: without it a part lost the
    # approved text, and after a later pick removed the kept body (rehold()), got the title and body edited after the yes.
    # So does the hold of a card's question (CONVEYOR_HOLDBY=ask: askhold()), which a retry not the owner's releases
    # with no new yes. Bug: the next card's relbody() refused the issue the owner had said yes to.
    # Any other hold (the owner's) leaves out each umbrella a split holds already (splitholds()): it is held, and its
    # entry stays. Bug: the owner's `control hold` of such an umbrella took the entry out, with the same outcome.
    # hold --released <UTC time> (the Board's Undo of Order first: orderBack(), parts/rules-produce.js): of the issues
    # named, only those the record read here, under the lock, does not hold and shows released at that time (released
    # .<n>, or its at) are held; the others stay as they are. Another tab that held or queued one again after Order
    # first released it has its say: that hold or Queue stays. Its line names only the issues it held
    # (`conveyor: control hold --released <time> 7 9: saved`); with none, the record is not changed.
    hold) if [ "${1:-}" = --released ]; then
        [ $# -gt 2 ] && [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && nums "${@:3}" || { bad; return; }
        x=$(jq -r --arg t "$2" '.held as $h | (.released // {}) as $r | [$ARGS.positional[] | select((tonumber | IN($h[]) | not)
          and ($r[.] | if type == "object" then .at else . end) == $t)] | join(" ")' --args "${@:3}" <<<"$c") || return 1
        read -r -a rl <<<"$x"; said=$(ctlsaid "$a" --released "$2" "${rl[@]}")
        [ ${#rl[@]} != 0 ] || { printf '%s\n' "$said"; return 0; }; set -- "${rl[@]}"; rl=()
      fi
      [ $# != 0 ] && nums "$@" || { bad; return; }
      if [ "${CONVEYOR_HOLDBY:-}" != split ]; then x=$(splitholds "$c" "$@") || return 1
        [ -z "$x" ] || { x=" $(cut -f1 <<<"$x" | tr '\n' ' ')"; for o in "$@"; do [[ $x == *" $o "* ]] || rl+=("$o"); done
          [ ${#rl[@]} != 0 ] || { printf '%s\n' "$said"; return 0; }; set -- "${rl[@]}"; }
      fi; f='.held = (.held + ($v | map(tonumber)) | unique)'
      [[ ${CONVEYOR_HOLDBY:-} =~ ^(split|ask)$ ]] || f+=' | .released |= with_entries(select(.key | IN($v[]) | not))' ;;
    refresh)
      [ $# = 1 ] && nums "$@" || { bad; return; }
      names && open=$(NOFAR=1 openissues "$FIELDS") &&
        x=$(jq -c --argjson n "$1" 'map(select(.number == $n))' <<<"$open") &&
        new=$(edited "$c" "$x") && [ -n "$new" ] && saveedits "$x" "$c" "$new"
      return ;;
    # adopt: the filing hooks' hold (foreman/foreman.sh filed) of the issues named: each one opened in a span of
    # startHeld, or after the filing mark (the owner may select Queue while a command files several), that
    # startSeen does not have yet (an older issue opened in the queue, which the command's output may link too, is
    # left as it is), whatever its labels (adopted() also passes over a follow-up). One released already,
    # even a moment after it was filed, or held once, is left as it is, so a release is never undone.
    # `adopt since <UTC time>`: the same for every open issue created at or after that second (the filing hooks' hold
    # in a record that started new issues held before the filing began, when the command's output links no issue): a
    # follow-up filed then too, which adopted() passes over. createdAt is in whole seconds, so an issue opened in that
    # second just before the filing is held too; one opened earlier, as an engine's follow-up, is left as it is.
    adopt) if [ "${1:-}" = since ]; then
        [ $# = 2 ] && [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || { bad; return; }
        names && x=$(openissues number,createdAt) && x=$(jq -er --arg t "$2" 'arrays | [.[] | select(.createdAt >= $t) | .number] | join(" ")' <<<"$x") \
          || { echo "conveyor: cannot read the open issues; nothing changed" >&2; return 1; }
        local -a ids; read -ra ids <<<"$x"; set -- "${ids[@]}"
      else [ $# != 0 ] && nums "$@" || { bad; return; }; fi
      # While collaborators start in Queue, a span holds none of theirs (ownstart, lib/paths.sh), as in adopted(): p
      # is the open issues a collaborator opened, asked of GitHub only then.
      p='[]'; [ "$(jq -r .startCollaborator <<<"$c")" != queue ] \
        || { names && p=$(openissues number,authorAssociation | jq -ce --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'arrays | [.[] | select(ownstart($ow) | not) | .number]'); } \
        || { echo "conveyor: cannot read who opened the open issues; nothing changed" >&2; return 1; }
      f='. as $c | ($p | fromjson) as $cb | [$v[] | tonumber | select(. as $i | (IN($c.startSeen[]) | not)
           and (($i | IN($cb[]) | not) and ($c.startHeld | any($i > .from and (.to == null or $i <= .to))) or (($c.filing | numbers) as $m | $i > $m)))] as $n
         | .held = (.held + $n | unique) | .startSeen = (.startSeen + $n | unique)' ;;
    # filing: the filing hooks' mark (foreman/foreman.sh filing and queue_again) while a command that may file an issue
    # runs, in a record that starts new issues held (the hooks' Held or the owner's). on sets filing to the newest
    # issue's number, unless another filing set it already: adopted() then holds every issue opened after it from its
    # first sight, a follow-up too (which it otherwise passes over), so the loop cannot pick one before the command ends
    # and filed holds it. An engine's follow-up opened then is held too. off holds every open issue opened after it that
    # startSeen does not have, as adopted() would, and clears it; `start queue filed` does the same. When the number or
    # the open issues cannot be read, nothing changes.
    filing) [ $# = 1 ] && [[ $1 =~ ^(on|off)$ ]] || { bad; return; }
      if [ "$1" = on ] && [ "$(jq -r .filing <<<"$c")" = null ]; then
        top=$(newestissue) \
          || { echo "conveyor: cannot read the newest issue number; nothing changed" >&2; return 1; }
      elif [ "$1" = off ] && [ "$(jq -r .filing <<<"$c")" != null ]; then
        names && open=$(openissues number 2>/dev/null | jq -ce 'arrays') || { echo "conveyor: cannot read the open issues; nothing changed" >&2; return 1; }
      fi
      f='if $v[0] == "off" then .filing = null else .filing //= $n end' ;;
    # release: one released is not held again by adopted(), whatever the setting or who opened it, unless the loop saw
    # it closed while an open issue had a higher number (with no hold or release since that read started, so startSeen drops it) and it is reopened. The owner's
    # release (the command line, the Board's Queue) dates each issue the record held in released (foreman status: "you
    # released it <time>"), and each issue named when CONVEYOR_UNLABELED is set: the Board's "Remove the label and
    # queue it" took the label that held it off first, so the record need not have held it. The engine's own
    # (CONVEYOR_RELEASEBY names it: a retry not by the owner, a follow-up, a closed umbrella, a decision's answer)
    # dates none, as it is no act of the owner. Each hold it drops, the owner's or the engine's, has a line in HOLDLOG
    # that names who (ctlput()). An issue it dates that is not the owner's is dated with the sum of its body (relsums()).
    # release --plain (the Board's Order first: bulk(), parts/rules-produce.js): of the issues named, only those the
    # record read here, under the lock, holds with no changed in released (held again after an edit, edited() in
    # lib/pick.sh) are released; the others stay as they are, with no line. The Board picks them from a record it read
    # before, and a hold set again after an edit since then must stay. With none left, the record is not changed. Its
    # line names only the issues it released and the one time it wrote for them all (pw, in UTC:
    # `conveyor: control release --plain --at 2026-01-01T00:00:00Z 7 9: saved`; none: `... --plain: saved`; with
    # CONVEYOR_RELEASEBY it dates none, and its line has no --at): the Board's Undo holds again those alone, and only
    # while the record still shows them released at that time (hold --released, above). The time comes from this line,
    # not from a record read after it: another tab can release one of them again before that read. It keeps the lock
    # until that second ends (below), so a later release of one of them (another tab's hold and Queue) writes a later
    # time, never that one.
    # now <issue> (the owner's): the issue goes in the record's now list, which the loop's next pick takes first, beyond
    # the cap when no slot is free (turnpick(), lib/run.sh), and it is released as release releases it (below, with its
    # date and its log line), and the loop is woken. A refusal (nowrefuse()) changes nothing.
    # now <card id> (a card with no GitHub issue, named by its entry's id or its card, as `control release <card id>`
    # names it): the card id goes in now, which the now pick takes first (testpick(), lib/testaction.sh), and a held
    # card is released as `control release <card id>` releases it (testcardact(), its line on stderr; the owner's
    # release clears the count of the cards blocked in a row, blockclear(), as commands/control.sh does for it); no
    # issue changes.
    now)
      if [ "${1:-}" = --batch ]; then
        shift
        [ $# -ge 1 ] && [ $# -le 50 ] || { bad; return; }
        local seen=' '
        for x; do
          { nums "$x" || [[ $x =~ $CARDIDRE && $x == *-0 ]]; } && [[ $seen != *" $x "* ]] || { bad; return; }
          seen+="$x "
        done
        nowbatch "$@"
        return
      fi
      if [ "${1:-}" != --undo ]; then
        [ $# = 1 ] && { nums "$1" || [[ $1 =~ $CARDIDRE && $1 == *-0 ]]; } || { bad; return; }
        if jq -e --arg id "$1" 'any(.now[]; tostring == $id)' <<<"$c" >/dev/null; then
          [ -z "$NOWOPEN" ] || { echo pending; return 0; }
          printf '%s\n' "$said"
          return 0
        fi
        if [ -z "$NOWOPEN" ] && [[ $1 != c* ]]; then
          names && reliss=$(openissues "$FIELDS" 2>/dev/null) && jq -e 'arrays' <<<"$reliss" >/dev/null \
            || { echo "conveyor: control now: cannot read the open issues, so whether #$1 is open and ready is not known; nothing changed" >&2; return 1; }
        fi
        o=$(nowrefuse "$c" "$1") || return
        [[ $1 != c* ]] || ! jq -e --arg c "$1" 'any(.cards[]?; (.id == $c or .card == $c) and .held == true)' "$TACARDS" >/dev/null 2>&1 \
          || { testcardact release "$1" >&2 && { [ -n "${CONVEYOR_RELEASEBY:-}" ] || blockclear; }; } || return
      fi ;&
    release)
      if [ "${1:-}" = --undo ]; then
        [ $# -gt 2 ] && [[ $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && nums "${@:3}" || { bad; return; }
        # Undo a benefit-only release or Start now without adding a hold: core.py checks held (and now) and released.<n>.at under the lock.
        new=$(ctlpy "$CONTROL" "$HOLDLOG" "control $a" "$@") || return
        [ -z "${CTLSYNC:-}" ] || ctlsync || return 1
        wakeloop
        printf '%s\n' "$said"
        return 0
      fi
      [ "$a" != release ] || [ -n "${CONVEYOR_RELEASEBY:-}" ] || ! declare -F lanefastcheck >/dev/null || lanefastcheck "$MAIN" fl || return
      if [ "$a" != now ] || [[ $1 != c* ]]; then
      [ "${1:-}" != --benefit ] || { [ "$a" = release ] || { bad; return; }; rben=1; shift; [ $# != 0 ] && nums "$@" || { bad; return; }; }
      [ "${1:-}" != --plain ] || { [ "$rben" = 0 ] || { bad; return; }; shift; [ $# != 0 ] && nums "$@" || { bad; return; }
        x=$(jq -r '.held as $h | (.released // {}) as $r | [$ARGS.positional[] | select((tonumber | IN($h[]))
          and (($r[.] | type) != "object" or $r[.].changed == null))] | join(" ")' --args "$@" <<<"$c") || return 1
        read -r -a rl <<<"$x"
        [ ${#rl[@]} != 0 ] || { ctlsaid "$a" --plain; return 0; }; set -- "${rl[@]}"
        [[ ${CONVEYOR_NOW:-} =~ ^[0-9]+$ ]] && pw=$CONVEYOR_NOW || printf -v pw '%(%s)T' -1
        local -x CONVEYOR_NOW=$pw; x=''
        [ -n "${CONVEYOR_RELEASEBY:-}" ] || x=$(clock) || return 1
        said=$(ctlsaid "$a" --plain ${x:+--at "$x"} "$@"); }
      [ $# != 0 ] && nums "$@" || { bad; return; }
      # The owner's release (no CONVEYOR_RELEASEBY) of an umbrella a split holds is refused (splitrefuse()), whatever
      # the Board showed when Queue was pressed: the umbrella is never queued; its slices are. The release of one whose
      # slices are cards with no GitHub issue (um, splitrefuse --cards) is saved on it, dated in released, but it stays
      # held (pylib.control's umbrellas key); after the write, its parts held by its hold are released (umbrellaparts()).
      # Not a release --plain (pw set): its Undo, hold --released, skips an issue still held, so it could not hold the
      # parts again; such an umbrella is refused. Bug: Order first released the parts, and its Undo left them released.
      if [ -z "${CONVEYOR_RELEASEBY:-}" ] && [ "$a" = release ] && [ -z "$pw" ]; then um=$(splitrefuse --cards "$c" "$@") || return
        [ -z "$um" ] || declare -F umbrellaparts >/dev/null \
          || { echo "conveyor: the release of an umbrella needs umbrellaparts() (lib/testcardact.sh), which this command did not load; nothing changed" >&2; return 1; }
      elif [ -z "${CONVEYOR_RELEASEBY:-}" ]; then splitrefuse "$c" "$@" || return; fi
      ov=$(ovlsums "$c" "${um:-[]}" "$@") || return 1
      local notice=$a
      if [[ $1 != c* ]] && { [ -n "${CONVEYOR_LANE:-}" ] || [ "${CONVEYOR_FOREMAN:-}" = 1 ] ||
        { [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] && ! owneronly release 2>/dev/null; }; }; then
        names || return 1
        (set -o pipefail; openissues number,title,body,labels,authorAssociation |
          PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.releaseoverlap "$ST" "$CARDS" "$MAIN" \
            "$FOLLOWUP" "${PACKOWNERS:-[]}" "$a" "$@" 3<<<"$c") || return 1
        notice=''
      fi
      if [ -z "${CONVEYOR_RELEASEBY:-}" ]; then
        if [ -z "$pw" ] && { [ "$a" = now ] || [ "$rben" = 1 ]; }; then
          benefitunheld "$c" "$@" || return 1
          # Hold the lock until this second ends (like release --plain) so dated() and nowlist() share one UTC time, print --at, and keep a later release in a newer second.
          if [ -n "$bf" ] && [ "$bf" != '[]' ]; then
            [[ ${CONVEYOR_NOW:-} =~ ^[0-9]+$ ]] && pw=$CONVEYOR_NOW || printf -v pw '%(%s)T' -1
            local -x CONVEYOR_NOW=$pw
            x=$(clock) || return 1
            said=$(ctlsaid "$a" --at "$x" "$@")
          fi
        fi
        p=$(CONVEYOR_RELBENEFIT=$bf relsums "$c" "$@") || return 1
      fi
      fi ;;
    # order and unpin take issue numbers and card ids (CARDIDRE); a card id stays a string in the record. order sets
    # the whole list, so an order with none is refused: it would clear the list (`control` alone prints it).
    # order --was <pins> (each order the Board sends, and its Undo: parts/app-pins.js): the whole list the order was worked out from, a JSON
    # list of issue numbers and card ids, each a string. When the record read here, under the lock, holds other pins
    # (a change from another tab or device since), nothing changes: the order would drop or move a pin set since.
    # It is checked under the lock, so no pin can come between the check and the write.
    order | unpin) if [ "${1:-}" = --was ]; then
        [ $# -ge 3 ] || { bad; return; }
        x=$(jq -r --argjson w "$2" 'if ($w | type == "array" and all(.[]; type == "string")) | not then "bad"
          elif ((.order // []) | map(tostring)) == $w then "same" else "changed" end' <<<"$c" 2>/dev/null) || x=bad
        [ "$x" != bad ] || { echo "conveyor: control $a --was: \"$2\" is not a JSON list of pins; nothing changed" >&2; return 2; }
        [ "$x" = same ] || { echo "conveyor: control $a: the pins changed since this order was worked out; nothing changed" >&2; return 2; }
        shift 2
      fi
      [ $# != 0 ] || { bad; return; }
      for x; do [[ $x =~ ^[1-9][0-9]{0,8}$ || $x =~ $CARDIDRE ]] || { echo "conveyor: control $a: \"$x\" is not an issue number or a card id; nothing changed" >&2; return 2; }; done
      f='($v | map(tonumber? // .)) as $o | if $a == "unpin" then .order -= $o else .order = reduce $o[] as $n ([]; if index([$n]) then . else . + [$n] end) end' ;;
    # The dependency guard; with it off, `force` lets one issue be picked while issues it depends on are open.
    dep-guard) [ $# = 1 ] && [[ $1 =~ ^(on|off)$ ]] || { bad; return; }; f='.depGuard = ($v[0] == "on")' ;;
    # Whether a flaky-test issue the engine files is held (rules.flakyheld, flakypush(), lib/flaky.sh), as
    # `rules flakyheld=<on|off>` sets it.
    flakyheld) [ $# = 1 ] && [[ $1 =~ ^(on|off)$ ]] || { bad; return; }; f='.rules.flakyheld = ($v[0] == "on")' ;;
    # Land as: main pushes main to the pack's branch, pr to one pull request (landas(), lib/push.sh); default clears
    # it, so the pack's push.landAs holds.
    land-as) [ $# = 1 ] && [[ $1 =~ ^(main|pr|default)$ ]] || { bad; return; }; f='.landAs = (if $v[0] == "default" then null else $v[0] end)' ;;
    # Merge PR: who merges the pull request of Land as pr (prmergerule(), lib/push.sh); default clears it, so the
    # pack's push.prMerge holds.
    pr-merge) [ $# = 1 ] && [[ $1 =~ ^(button|release|idle|default)$ ]] || { bad; return; }; f='.prMerge = (if $v[0] == "default" then null else $v[0] end)' ;;
    # The Board's setup finished: when, and the rules the owner confirmed there (each a rule's key on the Board, as
    # dep-guard); a rule the Board has that this list lacks opens the setup again, at that rule's step. The rules given
    # are added to those the record, read under the lock, already holds: a Finish built from an older snapshot never
    # drops a rule confirmed since, so the next setup cannot overwrite it (setupkept()).
    onboarded) [ $# -ge 1 ] && [ $# -le 100 ] || { bad; return; }
      for x; do [[ $x =~ ^[a-z][A-Za-z0-9-]{0,39}$ ]] || { bad; return; }; done
      f='.onboarded = {at: (now | todate), rules: reduce $v[] as $k (.onboarded.rules // []; if index($k) then . else . + [$k] end)}' ;;
    force) [ $# = 1 ] && nums "$@" || { bad; return; }
      [ "$(jq -r .depGuard <<<"$c")" = false ] \
        || { echo "conveyor: the dependency guard is on: #$1 is not built before the issues it depends on; turn the guard off first (control dep-guard off); nothing changed" >&2; return 2; }
      f='.forced = (.forced + ($v | map(tonumber)) | unique)' ;;
    # The run before a push (pushtests(), lib/pushrun.sh), on or off over the pack's push.check; default clears it, so the pack's holds.
    push-check) [ $# = 1 ] && [[ $1 =~ ^(on|off|default)$ ]] || { bad; return; }; f='.pushCheck = (if $v[0] == "default" then null else $v[0] == "on" end)' ;;
    # Where the tests before a push run (pushtests(), lib/pushrun.sh): this machine (local, the default) or GitHub Actions (actions).
    push-tests-on) [ $# = 1 ] && [[ $1 =~ ^(local|actions)$ ]] || { bad; return; }; f='.pushTestsOn = $v[0]' ;;
    # Machine-local override for remote CI checks (push.ci, lib/ci.sh); refused from card sessions and Foreman.
    push-ci)
      if ! owneronly push-ci 2>/dev/null; then
        echo "conveyor: control push-ci is refused from a card session or Foreman; nothing changed" >&2; return 2
      fi
      [ $# = 1 ] && [[ $1 =~ ^(on|off|default)$ ]] || { bad; return; }
      if [ "$1" = on ]; then
        if ! jq -e '(.pushChecks // []) | arrays and length > 0' <<<"$c" >/dev/null 2>&1; then
          packget push.ci x || return 1
          [ -n "$x" ] && jq -e 'arrays and length > 0' <<<"$x" >/dev/null 2>&1 \
            || { echo "conveyor: control push-ci on requires push.ci to be set in .conveyor/project.json or control push-checks; nothing changed" >&2; return 2; }
        fi
      fi
      f='.pushCi = (if $v[0] == "default" then null else $v[0] == "on" end)' ;;
    card-checks)
      if ! owneronly card-checks 2>/dev/null; then
        echo "conveyor: control card-checks is refused from a card session or Foreman; nothing changed" >&2; return 2
      fi
      case ${1:-} in
        workflow)
          [ $# = 2 ] || { bad; return; }
          if [ "$2" = clear ]; then f='.cardChecksWorkflow = null'
          else
            [[ $2 =~ ^\.github/workflows/[A-Za-z0-9._-]+\.(yml|yaml)$ ]] \
              || { echo "conveyor: control card-checks workflow: \"$2\" is not a workflow path under .github/workflows/; nothing changed" >&2; return 2; }
            f='.cardChecksWorkflow = $v[1]'
          fi ;;
        paths)
          if [ $# = 2 ] && [ "$2" = clear ]; then f='.cardChecksPaths = []'
          else
            [ $# -ge 2 ] || { bad; return; }
            for x in "${@:2}"; do [[ -n $x && $x != *$'\n'* && $x != *$'\r'* ]] || { echo "conveyor: control card-checks paths: empty or invalid path; nothing changed" >&2; return 2; }; done
            f='.cardChecksPaths = (reduce $v[1:][] as $k ([]; if index([$k]) then . else . + [$k] end))'
          fi ;;
        wait)
          [ $# = 2 ] && [[ $2 =~ ^([1-9]|1[0-9]|20)$ ]] \
            || { echo "conveyor: control card-checks wait: \"${2:-}\" is not a whole number from 1 to 20; nothing changed" >&2; return 2; }
          f='.cardChecksWait = ($v[1] | tonumber)' ;;
        repair)
          [ $# = 2 ] && [[ $2 =~ ^(on|off)$ ]] || { bad; return; }
          f='.cardChecksRepair = ($v[1] == "on")' ;;
        *) bad; return ;;
      esac ;;
    deploy-checks)
      if ! owneronly deploy-checks 2>/dev/null; then
        echo "conveyor: control deploy-checks is refused from a card session or Foreman; nothing changed" >&2; return 2
      fi
      [ "${1:-}" = workflow ] && [ $# = 2 ] || { bad; return; }
      if [ "$2" = clear ]; then f='.deployChecksWorkflow = null'
      else
        [[ $2 =~ ^\.github/workflows/[A-Za-z0-9._-]+\.(yml|yaml)$ ]] \
          || { echo "conveyor: control deploy-checks workflow: \"$2\" is not a workflow path under .github/workflows/; nothing changed" >&2; return 2; }
        f='.deployChecksWorkflow = $v[1]'
      fi ;;
    push-checks)
      if ! owneronly push-checks 2>/dev/null; then
        echo "conveyor: control push-checks is refused from a card session or Foreman; nothing changed" >&2; return 2
      fi
      if [ $# = 1 ] && [ "$1" = clear ]; then f='.pushChecks = []'
      else
        [ $# -ge 1 ] || { bad; return; }
        for x; do [[ -n $x && ! $x =~ ^[[:space:]] && $x != *$'\n'* && $x != *$'\r'* ]] \
          || { echo "conveyor: control push-checks: invalid check name \"$x\"; nothing changed" >&2; return 2; }; done
        f='.pushChecks = (reduce $v[] as $k ([]; if index([$k]) then . else . + [$k] end))'
      fi ;;
    rules) [ $# != 0 ] || { bad; return; }
      # An area rule is the pack's area prefix and a name; push is whether a card that lands is pushed, visible whether
      # a change customers or staff will see needs the owner's yes, lint the rule Lint check (lintgate(), lib/lint.sh),
      # failfast the rule Stop a card's tests at the first failure (failfast(), lib/testrun.sh), teststeponly the rule Only
      # the Test step runs tests (teststeponly(), lib/prompts.sh), testskip the rule Skip the Test step (testskip(),
      # lib/testrun.sh; on with teststeponly on is refused, in either order: testrulesbad()), teststep the rule Test
      # step (on, or solo: none while Cards at once is 1, testskip(); solo with
      # teststeponly on is refused, in either order: no test would run before a card lands), pushbatch the rule Push after a combined test run
      # (pushbatch(), lib/push.sh), pushbatchwhen when its run starts (a number of landings, 1 to 100, kept as a number, or
      # a UTC time of day, HH:MM, kept as that text: batchdue()) and pushbatchtests which tests it runs (linked or all,
      # kept as that word: pushtests(), lib/pushrun.sh), flakyheld whether a flaky-test issue filed is held
      # (flakypush(), lib/flaky.sh), docsweeps whether the loop files docs sweep cards (healssweep(), lib/heals.sh), harmbatch whether it files harm batch cards (healsharmbatch(), lib/healsharmbatch.sh), healbatch whether it files Self-heals batch cards (healsselfbatch(), lib/healsselfbatch.sh),
      # nightly whether `serve` runs the whole test on main (nightlyon(), maintest() in lib/followups.sh),
      # testissues, foremanissues, followupissues, releaseissues and splitissues whether a Tests page action, a Foreman order, a review follow-up, a release fix card or a split part files a GitHub issue for its card (testissue(), cardnew(), lib/testaction.sh); split (Split large issues) and pick (Pick
      # settings) keep their word (off or on, also shadow for split); cardusd, issueusd and dayusd (the daily limit: daywhy(),
      # lib/records.sh) are 1 to 100000 dollars, or off, kept as 0;
      # blockrun
      # how many cards blocked in a row pause the loop's picks, 0 (off) to 100, kept as a number (blockhold(), lib/blockrun.sh);
      # p2followups what becomes of a review's follow-ups with no P0 or P1 finding, queue, hold or batch, kept as that word (followups(), lib/followups.sh);
      # reviewsmax and reviewsmin the most and the least reviews of a card, 1 to 50, kept as a number, and minorstop whether
      # a review with only new P2 or P3 findings ends them, on or off, kept as true or false (reviewrules(); a reviewsmin
      # over the reviewsmax in force is refused: reviewsbad(), pylib/control/rules.py).
      packget labels.areaPrefix p || return 1
      for x; do [[ $x =~ ^(P[0-3]|p3fix|followups|push|visible|lint|willcheck|failfast|teststeponly|testskip|pushbatch|flakyheld|docsweeps|harmbatch|healbatch|nightly|testissues|foremanissues|followupissues|releaseissues|relnotes|splitissues|minorstop|pick)=(on|off)$ || $x =~ ^split=(off|shadow|on)$ || $x =~ ^healsdays=([1-9][0-9]{0,2}|[1-2][0-9]{3}|3[0-5][0-9]{2}|36[0-4][0-9]|3650)$ || $x =~ ^batchsize=([1-9]|1[0-9]|20)$ || $x =~ ^followupdepth=[1-5]$ || $x =~ ^blockrun=(0|[1-9][0-9]?|100)$ \
        || $x =~ ^(cardusd|issueusd|dayusd)=([1-9][0-9]{0,4}|100000|off)$ || $x =~ ^pushbatchwhen=([1-9][0-9]?|100|([01][0-9]|2[0-3]):[0-5][0-9])$ || $x =~ ^pushbatchtests=(linked|all)$ || $x =~ ^teststep=(on|solo)$ || $x =~ ^p2followups=(queue|hold|batch)$ \
        || $x =~ ^(reviewsmax|reviewsmin)=([1-9]|[1-4][0-9]|50)$ ]] || { [[ $x =~ ^quiet=(off|(([01][0-9]|2[0-3]):[0-5][0-9])-(([01][0-9]|2[0-3]):[0-5][0-9]))$ ]] && { [ "${BASH_REMATCH[1]}" = off ] || [ "${BASH_REMATCH[2]}" != "${BASH_REMATCH[4]}" ]; }; } || { [[ $x == "$p"* ]] && [[ ${x#"$p"} =~ ^[^=[:space:]]+=(on|off)$ ]]; } || { bad; return; }; done
      f='reduce ($v[] | capture("^(?<k>[^=]*)=(?<o>.*)$")) as $r (.; if $r.k | IN("healsdays", "followupdepth", "blockrun", "pushbatchwhen", "reviewsmax", "reviewsmin") then .rules[$r.k] = ($r.o | tonumber? // .) elif $r.k | IN("cardusd", "issueusd", "dayusd") then .rules[$r.k] = (if $r.o == "off" then 0 else $r.o | tonumber end) elif $r.k | IN("split", "pick", "pushbatchtests", "teststep", "p2followups") then .rules[$r.k] = $r.o elif $r.k == "quiet" then .rules.quiet = (if $r.o == "off" then null else $r.o end) elif $r.k | startswith($p) | not then .rules[$r.k] = ($r.o == "on")
           elif $r.o == "off" then .rules.never = (.rules.never + [$r.k] | unique) else .rules.never -= [$r.k] end)' ;;
    pick) echo "conveyor: the trials of Pick settings were removed; nothing changed" >&2; return 1 ;;
    # The judge's on or off, the finding kinds it always accepts (no kind clears them) and the levels at which it may
    # decline a finding as a rare case (none clears them) are the record's too. The
    # Tests seat is set as the others are; default is none, and no test action starts. fix and test-fix set the fix and
    # testFix seats (default: the card's builder) as model sets the builder's.
    model | reviewer | judge | tests | relnotes | fix | test-fix)
      if [ "$a" = judge ] && [[ ${1:-} =~ ^(on|off)$ ]]; then [ $# = 1 ] || { bad; return; }; f='.judgeOn = ($v[0] == "on")'
      elif [ "$a" = judge ] && [ "${1:-}" = skip-p01 ]; then
        [[ $# = 2 && $2 =~ ^(on|off)$ ]] || { bad; return; }
        f='.judgeSkipP01 = ($v[1] == "on")'
      elif [ "$a" = judge ] && [ "${1:-}" = always ]; then
        for x in "${@:2}"; do [[ $x =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || { bad; return; }; done
        f='.judgeAlways = reduce $v[1:][] as $k ([]; if index($k) then . else . + [$k] end)'
      elif [ "$a" = judge ] && [ "${1:-}" = rare ]; then
        if [ $# = 2 ] && [ "$2" = none ]; then f='.judgeRare = []'
        else [ $# -ge 2 ] || { bad; return; }
          for x in "${@:2}"; do [[ $x =~ ^P[23]$ ]] || { bad; return; }; done
          f='.judgeRare = ($v[1:] | unique)'
        fi
      # The light judge (judgeLight, judgelight()): default takes it off, so every review has the judge.
      elif [ "$a" = judge ] && [ "${1:-}" = light ]; then
        if [ $# = 2 ] && [ "$2" = default ]; then f='.judgeLight = null'
        else [ $# -ge 2 ] && [ $# -le 4 ] || { bad; return; }
          modelcatalog ma 2>/dev/null || ma=''
          hc=$(hostclis 2>/dev/null) || hc=''
          f='.judgeLight = {}'
        fi
      else [ $# -ge 1 ] && [ $# -le 3 ] || { bad; return; }
      x=$a; [ "$a" != test-fix ] || x=testFix # the record's key of the seat
      if [ "$1" = default ]; then [ $# = 1 ] || { bad; return; }; f=".$x = null"; else
      # A CLI installed on this host (hostclis(), which conveyor.sh read afresh for that CLI before the lock) and any
      # model, listed by the CLI or not (the Board's Other…). A model is one
      # word that starts with a letter or a digit, so no CLI reads it as an option. Its effort is one that model takes
      # (modeleffs(): an Antigravity model's are those the host's report lists it with, else its CLI's).
      ag=$1; f=".$x = {cli: \$v[0], model: \$v[1], effort: (\$v[2] // null)}"
      [ $# -ge 2 ] && [[ " $CLINAMES " == *" $ag "* ]] && modelname "$2" || { bad; return; }
      hc=$(hostclis) && x=$(jq -rn --argjson h "$hc" --arg c "$ag" --arg m "$2" "$MISSING"'{model: $m, agent: $c} | missing($h) // empty') || return 1
      [ -z "$x" ] || { echo "conveyor: $x; nothing changed" >&2; return 2; }
      es=$(jq -cn --arg a "$ag" --arg m "$2" --argjson e "$EFFORTS" --argjson h "$hc" "$MODELCAT"'$m | modeleffs($a; $e; $h)') || return 1
      [ $# = 2 ] || jq -en --argjson e "$es" --arg x "$3" '$e | index($x)' >/dev/null \
        || { echo "conveyor: $(jq -r --arg a "$ag" --arg m "$2" --argjson e "$EFFORTS" 'if . == $e[$a] or . == [] then $a else $m end' <<<"$es") takes no effort $3 (it takes $(jq -r 'if length == 0 then "none: name the model alone" else join(", ") end' <<<"$es")); nothing changed" >&2; return 2; }
      fi; fi ;;
    # One issue's own seats (cards, by issue number; percard()): its builder, reviewer or judge set to [<cli>] <model>
    # [effort]; clear takes one seat off, or all of them, so the project's stands again.
    card) [ $# -ge 2 ] && nums "$1" || { bad; return; }
      if [ "$2" = clear ]; then [ $# = 2 ] || { bad; return; }; f='del(.cards[$v[0]])'
      else [[ $2 =~ ^(builder|reviewer|judge)$ ]] && [ $# -ge 3 ] && [ $# -le 5 ] || { bad; return; }
        if [ "$3" = clear ]; then [ $# = 3 ] || { bad; return; }
          f='if .cards[$v[0]] == null then . else del(.cards[$v[0]][$v[1]]) | if .cards[$v[0]] == {} then del(.cards[$v[0]]) else . end end'
        else modelcatalog ma 2>/dev/null || ma=''
          hc=$(hostclis 2>/dev/null) || hc=''
          f='.cards[$v[0]][$v[1]] = {}'; fi
      fi ;;
    # The model of a Self-heals step (heals.check.first or second, heals.fix.fixer, judge or second, healsmodel(),
    # lib/healscheck.sh): [<cli>] <model> [effort], or default to clear.
    heals) { [ $# -ge 2 ] && [ $# -le 4 ]; } && [[ $1 =~ ^(check\.(first|second)|fix\.(fixer|judge|second))$ ]] && { [ "$2" != default ] || [ $# = 2 ]; } || { bad; return; }
      if [ "$2" != default ]; then
        modelcatalog ma 2>/dev/null || ma=''
        hc=$(hostclis 2>/dev/null) || hc=''
      fi ;;
    # Saved per-audit model chain (audits.<scanner|default>): --model <spec> [--fallback <spec>]... [--skeptic <spec>|off] or --reset.
    audits) [ $# -ge 2 ] && [[ $1 =~ ^(default|[a-z][a-z0-9-]{0,31})$ ]] || { bad; return; }
      if [ "$2" != --reset ]; then
        hc=$(hostclis 2>/dev/null) || hc=''
      fi ;;
    # An account the host file lists, by name; with no name, none: the host's default login (for a review, the
    # builder's account). No word stands for none, so every name the host file lists can be chosen, default too.
    account | review-account) [ $# -le 1 ] || { bad; return; }
      x=$([ "$a" = account ] && echo account || echo reviewAccount)
      [ $# = 0 ] || { [ "$a" = review-account ] && [ "$1" = default ] && jq -e '(.accountOrder.claude | type == "array") and (.accountOrder.claude | index(null) != null)' <<<"$c" >/dev/null; } \
        || { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && acctdir "$1" >/dev/null; } \
        || { echo "conveyor: $1 is not one of the accounts the host file $HOST lists; nothing changed" >&2; return 2; }
      f='.'$x' = ($v[0] // null)' ;;
    account-order) { [ $# -ge 2 ] && [[ $1 =~ ^(claude|codex)$ ]]; } || { bad; return; } ;;
    account-policy) [ $# = 1 ] || { bad; return; } ;;
    # Held opens a span and Queue closes it: adopt() holds every issue opened in any span, whenever it first sees it.
    # Each end is the newest issue's number at the switch, not a time: createdAt is in whole seconds, so a time cannot
    # tell an issue opened in the switch's second before it from one opened after it, and GitHub numbers issues in the
    # order they are opened. When the number cannot be read, nothing changes. `start queue filed` is the filing hooks'
    # Queue (foreman/foreman.sh filed, once a filing ends): it first holds every open issue opened in the span it
    # closes that startSeen does not have, a follow-up too, as adopt does with the issues named, so an issue the
    # Foreman filed is held however the command that filed it printed it (no link to it, only its number), and one
    # released already stays released. It also ends the filing hooks' mark, as `filing off` does. When the open issues
    # cannot be read, nothing changes either. `start collaborator queue|held` sets where a collaborator's new issues
    # start (startCollaborator): adopt() holds one, when first seen, while it is held; no span is kept.
    start) if [ "${1:-}" = collaborator ]; then
        { [ $# = 2 ] && [[ $2 =~ ^(queue|held)$ ]]; } || { bad; return; }
        # Queue to Held leaves the collaborators' issues open now where they are: each joins startSeen (Queue had its
        # say on it), so neither adopted() nor the pick holds one, as an issue opened before the owner's switch keeps
        # its place. One opened after the filing hooks' mark is left out: `filing off` or adopted() holds it, as the
        # filing hold says. When who opened them cannot be read, nothing changes.
        p='[]'; [ "$2" = queue ] || [ "$(jq -r .startCollaborator <<<"$c")" != queue ] \
          || p=$(collabopen) \
          || { echo "conveyor: cannot read who opened the open issues; nothing changed" >&2; return 1; }
        f='.filing as $m | .startCollaborator = $v[1]
           | .startSeen = (.startSeen + ($p | fromjson | map(select($m == null or . <= $m))) | unique)'
      elif [ "$*" = "held" ] && [ "${CONVEYOR_HOLDBY:-}" = tracker ]; then
        # The old tracker's issue numbers do not identify issues on the new tracker.
        top=$(newestissue) || { echo "conveyor: cannot read the newest issue number; nothing changed" >&2; return 1; }
        f='.start = "held" | .startHeld = [{from: $n, to: null}] | .startSeen = [] | .released = {}'
      else
        { [ $# = 1 ] && [[ $1 =~ ^(queue|held)$ ]]; } || [ "$*" = "queue filed" ] || { bad; return; }
        if [ "$(jq -r .start <<<"$c")" != "$1" ]; then
          top=$(newestissue) \
            || { echo "conveyor: cannot read the newest issue number; nothing changed" >&2; return 1; }
        fi
        [ $# = 1 ] || { [ "$(jq -r .start <<<"$c")" = "$1" ] && [ "$(jq -r .filing <<<"$c")" = null ]; } \
          || { names && open=$(openissues number,authorAssociation 2>/dev/null | jq -ce 'arrays'); } || { echo "conveyor: cannot read the open issues; nothing changed" >&2; return 1; }
        f='if .start == $v[0] then . elif $v[0] == "held" then .start = "held" | .startHeld += [{from: $n, to: null}]
           else .start = "queue" | .startHeld[(.startHeld | length) - 1].to = $n end | if $v[1] == "filed" then .filing = null else . end'
      fi ;;
    *) bad; return ;;
  esac
  # A hold this drops is logged as the release's (holdlog), now's too: CONVEYOR_RELEASEBY's, else the owner's.
  by=$([[ $a =~ ^(release|now)$ ]] && echo "${CONVEYOR_RELEASEBY:-owner}" || echo "control $a")
  if [[ $a =~ $CTLPY ]]; then new=$(ctlpy "$CONTROL" "$HOLDLOG" "$by" "$@") || return; else new=$(ctljq "$by" "$@") || return; fi
  # On disk, changed or not, as ctlput() syncs it (CTLSYNC).
  [ -z "${CTLSYNC:-}" ] || ! [[ $a =~ $CTLPY ]] || ctlsync || return 1
  if [ "$a" = rules ] && [[ " $* " =~ \ (p2followups|harmbatch)= ]] \
    && jq -e '.rules.p2followups == "batch" and .rules.harmbatch != true' <<<"$new" >/dev/null 2>&1; then
    echo "conveyor: warning: $P2BATCHOFF" >&2
  fi
  case $a in pause | resume | stop) snapmode ;; esac
  # A hold of a slice that a withdrawal held is no longer the withdrawal's (splitunnote()), but the withdrawal's own
  # (CONVEYOR_HOLDBY=withdrawal: splitfence(), lib/splithelpers.sh), nor unblock's before its retry is taken
  # (CONVEYOR_HOLDBY=unblock: commands/unblock.sh takes the note away then). Bugs: an owner's hold of such a slice was
  # dropped by the card that kept it; a refused unblock took the note away, so the slice stayed held for good.
  [ "$a" != hold ] || [[ ${CONVEYOR_HOLDBY:-} =~ ^(withdrawal|unblock)$ ]] || splitunnote "$@"
  # So a hold of an issue is not a card's question's (askother()), but the question's own (CONVEYOR_HOLDBY=ask:
  # askhold()), and a release (a now too) takes the note away (askunnote()). Bug it stops: an owner's hold on top of
  # the question's, or a hold set after a release, was released by a Foreman's retry (retryagain(), commands/retry.sh).
  case $a in hold) [ "${CONVEYOR_HOLDBY:-}" = ask ] || askother "$@" ;; release | now) askunnote "$@" ;; esac
  [ "$a" != hold ] || [ -n "${CONVEYOR_HOLDBY:-}" ] || holdflight "$@"
  # Warn on stderr (exit 0 stays), so the one who ran it does not take the issue for released. The Board's
  # release after it took the label off (CONVEYOR_UNLABELED) changed the label and released, so it says nothing.
  # Unheld issues held by a benefit claim (bf) are dated in released, so they are not warned either.
  if [ "$a" = release ] && [ -z "${CONVEYOR_UNLABELED:-}" ]; then
    for x in $(jq -r --argjson b "${bf:-[]}" '.held as $h | $ARGS.positional[] | select((tonumber | IN($h[]) | not) and (tonumber | IN($b[]) | not))' --args "$@" <<<"$c"); do
      echo "conveyor: #$x is not held in this record, so nothing changed; foreman status says what holds it (for no live benefit, run control release --benefit $x)" >&2
    done
  fi
  # A release (a now too) dates only the issues the record held (or unheld benefit-held ones in bf); an adopt, or the filing hooks' Queue, only those it held now.
  # A hold not by a split or a card's question (CONVEYOR_HOLDBY) is the owner's (own).
  case $a in hold) x=own; [[ ! ${CONVEYOR_HOLDBY:-} =~ ^(split|ask)$ ]] || x=hold; movedlocked movedhold "$x" "$new" "$@" ;; adopt | start | filing) x=$(jq -r --argjson c "$c" '.held - $c.held | .[]' <<<"$new")
    [ -z "$x" ] || movedlocked movedhold hold "$new" $x ;; release | now) x=$(jq -r --argjson u "${um:-[]}" --argjson b "${bf:-[]}" '.held as $h | $ARGS.positional[] | select(tonumber? // "" | (IN($h[]) or IN($b[])) and (IN($u[]) | not))' --args "$@" <<<"$c")
    [ -z "$x" ] || movedlocked movedhold release "$new" $x ;; esac
  # The parts of each umbrella released (um, above), once the release is saved on it: a failure here leaves held
  # parts that a rerun of the same release releases.
  [ -z "$um" ] || [ "$um" = '[]' ] || { mapfile -t ul < <(jq -r '.[]' <<<"$um") && umbrellaparts "${ul[@]}"; } || return 1
  # A resume, and the owner's release (not the engine's: CONVEYOR_RELEASEBY), set the count of the cards blocked in a
  # row back to none (blockclear(), lib/blockrun.sh), so the loop's picks go on when it wakes.
  if [ "$a" = resume ] || { [ "$a" = release ] && [ -z "${CONVEYOR_RELEASEBY:-}" ]; }; then blockclear || return 1; fi
  # The owner's release of a held issue whose prior cards all ended shut gives those shut cards back (shutback(),
  # lib/issues.sh) before waking the loop, so the next pick starts a new card instead of skipping the issue.
  if [ "$a" = release ] && [ -z "${CONVEYOR_RELEASEBY:-}" ]; then
    mapfile -t ul < <(jq -r --argjson u "${um:-[]}" --arg un "${CONVEYOR_UNLABELED:-}" --argjson b "${bf:-[]}" \
      '.held as $h | [$ARGS.positional[] | tonumber | select((IN($h[]) or IN($b[]) or $un != "") and (IN($u[]) | not))] | unique[]' \
      --args "$@" <<<"$c")
    [ ${#ul[@]} = 0 ] || shutback "${ul[@]}"
  fi
  [ "$fl" != 1 ] || [ "$a" != release ] || lanefastlog "$@" || return 1
  # A hold, a release, a now, an order, a resume, the filing hooks' own actions (adopt, start: foreman/foreman.sh filing
  # and filed), and a cap, guard, dep-guard, force, rules or unpin, which can give the cards more room or let an issue be
  # picked, wake the running loop, so it picks from the new record now, not once its timer or its slot fill ends.
  case $a in hold | release | now | order | resume | adopt | start | cap | guard | guard-5h | codex-guard | codex-guard-5h | dep-guard | force | rules | unpin | account-order | account-policy) [ -n "$NOWOPEN" ] || wakeloop ;; esac
  # A resume puts back the cards a sign-in failure blocked (signinback()): once an issue, once a red main commit for
  # its main-red fix cards (startonce(), lib/session.sh), and never a Tests page card.
  [ "$a" != resume ] || signinback
  # The rule Skip the Test step turned on with a Spine set (test.cardSpine lists a file) is saved, not refused, with a
  # warning: no card runs the Spine then, and spinetext() (lib/spine.sh) gives the cards no Spine text.
  if [ "$a" = rules ] && [[ " $* " == *' testskip=on '* ]] && packget test.cardSpine x 2>/dev/null \
    && jq -e 'arrays | length > 0' <<<"${x:-null}" >/dev/null 2>&1; then echo "warning: $SPINESKIPPED" >&2; fi
  # With no action, the record as it now stands; an action prints its one line: a caller that needs the record reads
  # it with `control` after the action (a whole record of hundreds of held issues filled the Foreman's context).
  # A release --plain that released issues at pw holds the lock (the caller's) until that second ends: a write in the
  # same second would date a release of the same issue with that time, and its Undo would hold that issue again.
  [ -z "$pw" ] || ! x=$(jq -rn --argjson t "$pw" '$t + 1 - now | [., 1] | min | if . > 0 then . * 1000 | ceil / 1000 else 0 end') \
    || sleep "$x"
  if [ -z "$a" ]; then printf '%s\n' "$new"; else printf '%s\n' "$said"; fi
}
# The owner's hold of an issue whose card is in flight (open: no landed, closed or blocked line, opencards in
# CARDPROCJQ, lib/run.sh) does not stop that card, unless it is a released issue with a kept body ($RELBODIES/<n>.md)
# whose card has not reached `worktree` yet: the hold drops the released entry so relbody() (lib/pick.sh) fails in
# cardopen() and blocks the card before the build, asking for another release. One line on stderr for each such issue,
# as control()'s other notes after a save, so the one who held it does not take the card for stopped. The split reads
# the hold once, so parts already queued can stay queued. Bug: the Foreman held issues a few seconds after the loop
# picked them, and read the plain "saved" line as a stop; and a held collaborator issue still said the card runs on.
# Records that do not read: no line.
holdflight() { # <issue>...
  local n c st
  for n; do
    c=''; st=''
    IFS=$'\t' read -r c st < <(stdb ask issue cards "$n" 2>/dev/null | jq -rs --argjson n "$n" "$CARDPROCJQ"'map(select(.issue == $n))
      | [opencards] | select(length > 0)
      | [(map(.[0].card) | join(" ")), (if any(.[]; any(.[]; .step == "worktree") | not) then "pre" else "run" end)] | @tsv' 2>/dev/null) || continue
    [ -n "$c" ] || continue
    if [ -e "$RELBODIES/$n.md" ] && [ "$st" = pre ]; then
      echo "conveyor: #$n has card $c in flight: the hold drops your release, so if the card has not read its brief yet it will block before the build and ask for another release; else it runs on. The hold counts for the next card of #$n." >&2
    else
      echo "conveyor: #$n has card $c in flight, and the hold does not stop it: the card runs on. The hold counts for the next card of #$n. Split parts inherit it only if the split has yet to read the hold." >&2
    fi
  done
}
# control()'s write of an action it makes with jq (not CTLPY): the change f of the record c as read, checked for its
# test rules, the span and issues of open added, and written (ctlput(), its dropped holds logged as <by>'s). Prints the
# record as it now stands. It reads control()'s locals (a, c, f, p, top, open).
ctljq() { # <by> [args]
  local new o x by=$1; shift
  new=$(jq -c --arg a "$a" --arg p "$p" --argjson n "$top" --argjson c0 "$CAP0" "\$ARGS.positional as \$v | $f" --args "$@" <<<"$c") && [ -n "$new" ] || return 1
  # A rules command that names a test rule is checked whole, so `testskip=on` onto a pair an older engine saved is
  # refused too; any other command passes that pair (testrulesbad() with the record as read).
  o=$c; [ "$a" != rules ] || for x; do [[ ! $x =~ ^(teststep|teststeponly|testskip)= ]] || o=''; done
  x=$(testrulesbad "$new" "$o"); [ -z "$x" ] || { echo "conveyor: control $a: $x; nothing changed" >&2; return 2; }
  # The span a Queue of the hooks closed (none of a collaborator's: ownstart, lib/paths.sh), and the issues opened
  # since the mark it or `filing off` clears.
  [ -z "$open" ] || { new=$(jq -c --argjson o "$open" --argjson c "$c" --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'(if $c.start != .start then .startHeld[-1] else {from: 0, to: 0} end) as $s
    | ([$o[] | select(ownstart($ow) and .number > $s.from and .number <= $s.to or ($c.filing != null and .number > $c.filing)) | .number] - .startSeen) as $h
    | .held = (.held + $h | unique) | .startSeen = (.startSeen + $h | unique)' <<<"$new") && [ -n "$new" ]; } || return 1
  ctlput "$c" "$new" "$by" || return 1
  printf '%s\n' "$new"
}
# The open issues a collaborator opened (not the owner's: ownstart, lib/paths.sh), as a JSON list of their numbers;
# exit 1 when who opened them cannot be read. `start collaborator held` and a preset apply that sets it (presetseen(),
# lib/preset.sh) add them to startSeen.
collabopen() {
  names && openissues number,authorAssociation 2>/dev/null | jq -ce --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'arrays | [.[] | select(ownstart($ow) | not) | .number]'
}
# p2followups=batch warning shared by control rules and p2rule() (lib/followups.sh).
P2BATCHOFF="rules.p2followups is batch while rules.harmbatch is off; P2/P3 follow-ups parked on the self-heals list wait until harmbatch=on or a manual batch"
# The actions control() has pylib.control make (pylib/control/, part 1 of its port to Python): it reads and checks the
# record again, makes the change f makes, checks its test rules and writes it as ctljq() does, but its sync, which
# control() makes (ctlsync()).
# Part 2 of the port: the seats' and accounts' actions (pylib/control/seats.py and routes.py).
CTLPY='^(pause|resume|stop|cap|guard|guard-5h|codex-guard|codex-guard-5h|hold|release|now|order|unpin|rules|model|reviewer|judge|tests|relnotes|fix|test-fix|card|heals|audits|account|review-account|account-order|account-policy)$'
# pylib.control (pylib/control/) called with <args> after the state folder. With CONVEYOR_STDB_SOCK set and
# CONVEYOR_STDB_DIRECT not, as stdb() (lib/records.sh), it asks the daemon on that socket (its module control,
# pylib/daemon.py), through the stdb_rpc builtin, in place of a python3 of its own. Else it runs the package by its
# __main__ (python3 -m pylib.control runs the same), as the release closure (tools/closure.sh) follows a module run by
# name to its file.
ctlrun() { # <apply | preset | ask> [args]
  local run=(python3 -S -c "$PYMOD" pylib.control.__main__)
  # The daemon cannot see the caller's ruling log override when it migrates parent holds.
  if [[ -n ${CONVEYOR_STDB_SOCK:-} && -z ${CONVEYOR_STDB_DIRECT:-} && ($1 == ask || -z ${CONVEYOR_RULING_LOG:-}) ]]; then
    run=(stdbrpc control "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}")
  fi
  PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" < /dev/null
}
# pylib.control's answer to <question> (part 2 of its port: the seats, routes and accounts a session runs on, which the
# helpers below and acctdir() and acctenv() of lib/paths.sh ask it), given what the shell has to work it out.
ctlask() { ctlrun ask "$@"; } # <question> [<key>=<value>]...
# The answer of a helper ported to pylib.control (pysame()), and pylib.control's write beside the shell's (pyboth(),
# pyonce()), as CONVEYOR_PY_VERIFY checks them.
. "$HERE/lib/pyverify.sh" || return 1
# pylib.control's write of control()'s action to <file> (CONTROL, or a copy of it), each hold it drops logged to
# <hold log> as <by>'s. Prints the record as it now stands. It reads control()'s locals: a, p (relsums()'s sums for a
# release or now, the area prefix for rules), um (a release's umbrellas that stay held), o (now's open issues and the
# card ids of now that count, nowrefuse()),
# hc (the host's report, hostclis(), for a seat set to a CLI) and ma (the model catalog in force, modelcatalog(), for
# a card's seat, the light judge or a Self-heals step set to a model).
ctlpy() { # <file> <hold log> <by> [args]
  local k=() rv _ddir
  case $a in release | now) [ -z "$p" ] || k=("sums=$p"); [ -z "${ov:-}" ] || k+=("ovlsums=$ov"); [ "$a" != now ] || [ "${4:-}" = --undo ] || k+=("open=$o"); [ -z "${um:-}" ] || k+=("umbrellas=$um"); [ -z "${bf:-}" ] || [ "$bf" = '[]' ] || k+=("benefit=$bf") ;;
    # The pack's review.maxReviews and minReviews, as reviewrules() reads them, for a rules command that sets reviewsmax or reviewsmin (rules.reviewsbad(): one that does not read refuses it).
    rules) k=("prefix=$p"); [[ ! " ${*:4} " =~ \ reviewsm(ax|in)= ]] || ! rv=$(reviewrules '{"rules": {}}') || k+=("reviews=${rv% *}") ;;
    hold) case ${CONVEYOR_HOLDBY:-} in
      split|ask|plan|tracker) k=("holdby=$CONVEYOR_HOLDBY") ;;
      '') [ "${CMD_RUN:-}" != control.sh ] || k=("holdby=owner") ;;
    esac ;;
    model | reviewer | judge | tests | relnotes | fix | test-fix) k=("clinames=$CLINAMES" "efforts=$EFFORTS"); [ -z "$hc" ] || k+=("clis=$hc"); [ -z "$ma" ] || k+=("catalog=$ma") ;;
    card | heals) k=("clinames=$CLINAMES" "efforts=$EFFORTS"); [ -z "$hc" ] || k+=("clis=$hc"); [ -z "$ma" ] || k+=("catalog=$ma") ;;
    audits) k=("clinames=$CLINAMES" "efforts=$EFFORTS"); [ -z "$hc" ] || k+=("clis=$hc") ;;
    account | review-account | account-order | account-policy)
      _ddir=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor
      [ -z "${VERSIONS:-}" ] || _ddir=${VERSIONS%/*}
      k=("host=$HOST" "home=${HOME:-}" "data=$_ddir" "st=${ST:-}") ;; esac
  [ -z "${CTLHELD:-}" ] || k+=("ctlheld=1") # the daemon that may run it has not this shell's environment
  ctlrun apply "$1" "$CODE/lib/control-defaults.json" \
    repo="$REPO" cap0="$CAP0" nowmax="$NOWMAX" lanesmax="$LANESMAX" lanekinds="$LANEKINDS" cardidre="$CARDIDRE" \
    holdlog="$2" by="$3" clock="${CONVEYOR_NOW:-}" releaseby="${CONVEYOR_RELEASEBY:-}" unlabeled="${CONVEYOR_UNLABELED:-}" "${k[@]}" \
    -- "$a" "${@:4}"
}
# A landing sends WINCH at once. For other wakes the process loop.json (SAYS) names is sent URG, which ends
# its wait at once (run() and turnwait(), lib/run.sh). A loop on an engine before this one ignores URG, as its
# default is. With no loop running, nothing is sent. Wakes are coalesced: at most one is sent each 2 s. The stamp
# loop.wake, beside loop.json, holds when the last one was sent (microseconds, $EPOCHREALTIME). A call within 2 s of it
# sends no wake now: it starts one wake, sent once those 2 s end, in a process of its own that holds the stamp's flock
# until then and no other descriptor of the caller's (closefds(), lib/slots.sh). Bug: such a call sent nothing, so a
# card that ended just after a wake, with the loop waiting again, waited for the timer. A stamp that is
# empty, not a number or later than now is read as no stamp. A call while another one holds the stamp's flock sends
# nothing: that one sends the wake now, or once its 2 s end, after this call.
wakeloop() {
  local e t
  IFS=$'\t' read -r e t < <(jq -r '[.pid, .started] | @tsv' "$SAYS" 2>/dev/null) && [[ $e =~ ^[1-9][0-9]*$ ]] && p_alive "$e" "$t" || return 0
  if [ "${1:-}" = land ]; then kill -WINCH "$e"; return; fi
  (
    flock -n 9 || exit 0
    s='' n=${EPOCHREALTIME//[!0-9]/}
    read -r s < "${SAYS%.json}.wake" || :
    if [[ $s =~ ^[1-9][0-9]{0,17}$ ]] && ((n >= s && n - s < 2000000)); then
      w=$((s + 2000000 - n))
      ( { declare -F closefds > /dev/null || . "$HERE/lib/slots.sh"; } || exit 1; closefds 9; sleep "$((w / 1000000)).$(printf '%06d' $((w % 1000000)))" \
        && p_alive "$e" "$t" && kill -URG "$e" && printf '%s\n' "${EPOCHREALTIME//[!0-9]/}" > "${SAYS%.json}.wake" ) < /dev/null > /dev/null 2>&1 &
      exit 0
    fi
    kill -URG "$e" 2>/dev/null && printf '%s\n' "$n" > "${SAYS%.json}.wake"
  ) 2>/dev/null 9>> "${SAYS%.json}.wake"
  return 0
}
# Touch the loop's wake file (loop.wake beside loop.json) so the live watch feed reads the open issue list at once,
# whether or not a loop runs. Wake the loop too so its reader sees the new issue.
waketouch() {
  [ -n "${SAYS:-}" ] && [ -d "${SAYS%/*}" ] || return 0
  touch "${SAYS%.json}.wake" 2>/dev/null || :
  wakeloop
}
# Patch both kept snapshots (or, under snapkeep()'s $KEPT.pub.lock, a staged build file passed as $1) with the
# live control mode fields under each file's publication lock (refreshmode_file(), pylib/snapshot/healthin.py) so Pulse and
# the Board reflect pause/resume/stop before the next snapshot build runs.
# Skips quietly when STATE/target/CONTROL are missing, empty, or redirected (e.g. undodry()).
snapmode() {
  local st=${STATE%/*} target=${1:-}
  [ -n "${STATE:-}" ] && [ "${CONTROL%/*}" = "$st" ] && [ -s "$CONTROL" ] || return 0
  [ -s "${target:-$st/snapshot.json}" ] || [ -s "$st/snapshot.live.json" ] || return 0
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.snapshot.healthin refreshmode \
    "$st" "$MAIN" "${REPO:-}" "${HOST:-}" "${CONVEYOR_NOW:-}" \
    "$CONTROL" "$CODE/lib/control-defaults.json" "$LANEKINDS" "$LANESMAX" "$NOWMAX" "$CARDIDRE" \
    ${target:+"$target"} < /dev/null > /dev/null || :
}
# Under the lock: a timed pause whose pauseUntil has passed (and signin is null) transitions back to mode "run" and
# clears pauseUntil atomically, printing the ended pauseUntil timestamp.
pauseexpire() {
  local c new pu t
  t=$(clock) || return 1
  c=$(ctl) || return 1
  pu=$(jq -r --arg t "$t" 'select(.mode == "pause" and .signin == null and (.pauseUntil | type) == "string"
    and (try (.pauseUntil | fromdate) catch null) != null
    and (.pauseUntil | fromdate) <= ($t | fromdate)) | .pauseUntil' <<<"$c") || return 0
  [ -n "$pu" ] || return 0
  new=$(jq -c '.mode = "run" | .pauseUntil = null' <<<"$c") && ctlput "$c" "$new" "timed pause" || return 1
  snapmode
  printf '%s\n' "$pu"
}
# Under the lock: a step whose session never began its work because its sign-in failed (nostart(): NOSTART_SIGNIN),
# with no fallback route left, pauses the loop as `control pause` does, so no further card meets the same failure;
# signin holds the reason, the first one while it stands. Cards already started go on. A stopped loop stays stopped.
signinpause() { # <reason>
  local c new; c=$(ctl) || return 1
  new=$(jq -c --arg r "$1" 'if .mode == "stop" then . else .mode = "pause" | .signin //= $r end' <<<"$c") && ctlput "$c" "$new"
}
# `control depends <issue> add|remove <issue>...` (the Board's "Depends on…"): the issue's `Depends on: #N` lines, the
# ones pick reads (DEPS, prompts.sh), changed on GitHub through gh_write; the control record is not touched, and the
# records' lock is not taken (it asks GitHub). add puts the numbers it does not depend on yet at the end of the body's
# last such line that is a list of #N (baddeps names none of it: never a line of one card id, which a #N would make one pick
# refuses), or writes one at the end of the body; remove takes the numbers off every such line (never another
# repository's owner/repo#N), and drops a line left with none. The rest of the body stays byte for byte, so an add and then its remove give the body back. Refused,
# each with its reason and the body unchanged (exit 2): an issue that depends on itself, an issue or a dependency not
# open in the project, a dependency that would make a cycle (cycles(), DEPS), an add to an issue whose card is running
# (the dependency would not stop it), and a remove of a number the issue's lines do not name. Runs in the main
# checkout, so gh reads and writes that project's issues.
depends() ( # <issue> <add|remove> <issue>...
  local n=${1:-} how=${2:-} x open body new d cyc
  [ $# -ge 3 ] && [ $# -le 22 ] && [[ $how =~ ^(add|remove)$ ]] || { echo "usage: conveyor.sh control depends <issue or part> <add|remove> <issue or card>..." >&2; exit 2; }
  if [[ $n =~ $CARDIDRE && $n == *-0 ]]; then
    for x in "${@:3}"; do [[ $x =~ $CARDIDRE ]] || { echo "conveyor: $x is not a card id" >&2; exit 2; }; done
    partedit "$@"
    exit $?
  fi
  for x in "$n" "${@:3}"; do [[ $x =~ ^[1-9][0-9]{0,8}$ ]] || { echo "usage: conveyor.sh control depends <issue> <add|remove> <issue>..." >&2; exit 2; }; done
  shift 2
  if [ "$how" = add ]; then for x; do [ "$x" != "$n" ] || { echo "conveyor: #$n cannot depend on itself; nothing changed" >&2; exit 2; }; done; fi
  cd "$MAIN" || exit 1
  open=$(openissues number,body) || { echo "conveyor: the open issues could not be read; nothing changed" >&2; exit 1; }
  body=$(jq -ec --argjson n "$n" '.[] | select(.number == $n) | .body // ""' <<<"$open") \
    || { echo "conveyor: #$n is not an open issue of this project; nothing changed" >&2; exit 2; }
  if [ "$how" = add ]; then
    for x; do jq -e --argjson x "$x" 'any(.[]; .number == $x)' <<<"$open" >/dev/null \
      || { echo "conveyor: #$x is not an open issue of this project; #$n cannot depend on it; nothing changed" >&2; exit 2; }; done
    # A card of the issue with no closing line is running: it was picked already, and the pick read the issue's Depends
    # on lines. A card picked between this read and the write below reads them again just before its build session
    # starts, and is given back (depsback(), lib/pick.sh).
    ! stdb ask issue cards "$n" 2>/dev/null | jq -es --argjson n "$n" 'map(select(.issue == $n)) | group_by(.card) | any(all(.step | IN("landed", "closed", "blocked", "pushed") | not))' >/dev/null 2>&1 \
      || { echo "conveyor: #$n: its card is already running; the dependency would not stop it; nothing changed" >&2; exit 2; }
  else
    x=$(jq -nr --argjson b "$body" "$DEPS"'({body: $b} | needs) as $h | [$ARGS.positional[] | select(tonumber | IN($h[]) | not) | "#\(.)"] | join(", ")' --args "$@") || exit 1
    [ -z "$x" ] || { echo "conveyor: #$n has no Depends on: line naming $x; nothing changed" >&2; exit 2; }
  fi
  # The body's line ending is its own (\r\n when it has one); a line is the text between two \n, its \r kept. Both
  # bodies stay JSON strings until the write: a command substitution would drop a trailing newline.
  new=$(jq -nc --argjson b "$body" --arg how "$how" "$DEPS"'def dep: test("^\\s*Depends on:");
      ($ARGS.positional | map(tonumber) | unique) as $v | ($b | split("\n")) as $l
      | if $how == "add" then ({body: $b} | needs) as $h | ([$v[] | select(IN($h[]) | not) | "#\(.)"] | join(", ")) as $t
        | ([range($l | length) | select($l[.] | dep and ({body: .} | baddeps == []))] | last) as $i | (if $b | test("\r\n") then "\r\n" else "\n" end) as $e
        | if $t == "" then $b
          elif $i != null then $l | .[$i] |= sub("(?<e>\r?)$"; ", \($t)\(.e)") | join("\n")
          elif $b == "" then "Depends on: \($t)"
          elif $b | endswith("\n") then $b + "Depends on: \($t)" + $e
          else $b + $e + "Depends on: \($t)" end
      # Another repository named as "repo #N" (deprepo) keeps its # as \u0001 while the #N of this one are taken out.
      else [$l[] | if dep then (gsub("(?<r>\(deprepo))#"; "\(.r)\u0001") | reduce $v[] as $k (.; gsub(",\\s*(?<![A-Za-z0-9_./-])#\($k)(?![0-9])"; "")
            | gsub("(?<![A-Za-z0-9_./-])#\($k)(?![0-9])\\s*,?\\s*"; "")) | gsub("\u0001"; "#")) as $d
          | if $d == . then . elif $d | test("#[0-9]") then $d else empty end else . end] | join("\n") end' --args "$@") || exit 1
  [ "$new" != "$body" ] || {
    echo "conveyor: #$n already depends on $(printf '#%s, ' "$@" | sed 's/, $//'); nothing changed"; exit 0; }
  if [ "$how" = add ]; then
    # A cycle this change makes: one that holds the issue and was not there before it. The cards are read as the pick
    # reads them (pick(), lib/pick.sh): the ended list's lines (endedrecs(), lib/records.sh) before the live ones. Bug:
    # the live ones alone missed the follow-up link of a parent the archive moved, and the pick then held a cycle.
    cyc=$(jq -r --argjson n "$n" --argjson b "$new" --slurpfile cards <({ endedrecs; recs; } 2>/dev/null) "$DEPS"'(cycles($cards)) as $was
        | [map(if .number == $n then .body = $b else . end) | cycles($cards)[] | select(index($n)) | select(. as $c | $was | index([$c]) | not)]
        | first // empty | map("#\(.)") | join(", ")' <<<"$open") || exit 1
    [ -z "$cyc" ] || { echo "conveyor: #$n depending on $(printf '#%s, ' "$@" | sed 's/, $//') would make a dependency cycle ($cyc): none of them would ever be picked; nothing changed" >&2; exit 2; }
  fi
  jq -j . <<<"$new" | gh_write issue edit "$n" --body-file - >/dev/null || { echo "conveyor: the body of #$n could not be written; nothing changed" >&2; exit 1; }
  # A first dependency it waits on, added after a release the snapshot has not judged yet (movedsaw(), snaptail.py), is not what held
  # it then. What it waited on before is read as the snapshot reads it (waits(): open and not landed, and its follow-ups,
  # with another repository's issue in its state as asked (far); baddeps: a line that is not a list of #N holds it too).
  if [ "$how" = add ] && jq -e --argjson n "$n" --slurpfile cards <(recs 2>/dev/null) "$DEPS"'map(.number) as $o | .[] | select(.number == $n)
      | waits($cards; $o) == [] and baddeps == []' <<<"$open" >/dev/null; then
    movedlocked moveddep "$n"; fi
  if [ "$how" = add ]; then echo "conveyor: #$n now waits on $(printf '#%s, ' "$@" | sed 's/, $//')"
  else echo "conveyor: #$n no longer depends on $(printf '#%s, ' "$@" | sed 's/, $//')"; fi
)
# Each issue the record on disk holds that the new record does not is logged as dropped, with who or what dropped it
# (holdlog): <by>, else the function that called ctlput. The record on disk, not <the record as read>: a writer whose
# copy is older than the file drops the holds added since too, and that drop is logged as well (#1676: the owner's
# holds left `held` with no trace of who released them).
# With CTLSYNC set (a split's hold of its umbrella: splitcheck(), lib/slices.sh, and revive(), lib/run.sh), the record
# is on disk (state.py sync) before it returns, changed or not: a hold an earlier write left unsynced is synced too; one
# that cannot be synced fails (1). Bug: the split line was on disk and the hold not, so a power cut could lose the hold,
# and the pick built the umbrella whole beside its slices. control() syncs a CTLPY action's write (that hold's too) the
# same way, after pylib.control writes it.
# A new record whose held, startSeen or released differ from the record on disk (else <the record as read>; with
# neither read, they count as changed), each side with the defaults (CTL0) as ctlcheck() reads it, is stamped first
# (ctlstamp()). Bug: an older record with no released key counted as changed against the default {}. One with the same lists and no stamp yet (a record
# from before stamps) is stamped at the record file's own time, which its lists are no newer than. Bug: `control cap`
# after an upgrade left no stamp and made the file newer than a list read before it, so the snapshot kept a closed
# issue in startSeen.
# The write is made under the control record's own lock (ctllocked(), below), and keeps the mode and pauseUntil on
# disk when they differ from <the record as read>'s and <the new record> keeps the ones read: a `control pause` saved
# after this writer's read (it takes no card records' lock) is not undone by it. A writer that sets the mode or
# pauseUntil itself wins.
ctlput() { # <the record as read> <the new record> [<who or what drops a hold>]: written only when it changed
  [ "$2" != "$1" ] || { [ -z "${CTLSYNC:-}" ] || ctlsync; return; }
  set -- "$1" "$2" "${3:-${FUNCNAME[1]:-the engine}}"
  if [ -n "${CTLHELD:-}" ]; then ctlwrite "$@"; else ctllocked ctlwrite "$@"; fi
}
# <command> [args], run under the control record's lock (CONTROL.lock), which each write of the record takes (ctlput()
# and pylib/control/core.py write(), told by CTLHELD that the caller holds it). `control pause` takes this lock alone
# (commands/control.sh), not the card records' one, which a pick holds while it commits: a pause given during a
# pick is saved at once. Never take the card records' lock under it: their writers take this one under theirs.
ctllocked() {
  ( { exec {CTLFD}>>"$CONTROL.lock"; } 2>/dev/null && flock "$CTLFD" || { echo "conveyor: the control record's lock $CONTROL.lock could not be taken; nothing changed" >&2; exit 1; }
    export CTLHELD=1; "$@" )
}
ctlwrite() { # ctlput()'s write, under the control record's lock: <the record as read> <the new record> <who or what drops a hold>
  local migrated d ch t new=$2 mp f="$PICKOLD"'($o | any(oldpicks; true)),
    ([($o.held // []) - ($n.held // []) | .[] | numbers] | tojson),
    ([$d * $o | .held, .startSeen, .released] != [$d * $n | .held, .startSeen, .released])'
  if mp=$(jq -ces --argjson a "$1" --argjson n "$2" '
      if length != 1 or (.[0] | type) != "object" or $n.mode != $a.mode then empty
      else .[0] | .mode as $dm | .pauseUntil as $dp
        | {}
        | if ($dm | type) == "string" and $dm != $a.mode then .mode = $dm else . end
        | if ($dp == null or ($dp | type) == "string") and $dp != ($a.pauseUntil // null) and ($n.pauseUntil // null) == ($a.pauseUntil // null) then .pauseUntil = $dp else . end
        | select(length > 0)
      end' "$CONTROL" 2>/dev/null); then
    new=$(jq -c --argjson p "$mp" '. + $p' <<<"$2") || return 1
  fi
  # Keep only the issues held still, as handheld() (pylib/control/core.py) does: a writer that drops a hold
  # (adopted()'s closed issue, splitplace()) drops it there too.
  [[ $new != *'"handHeld"'* && $new != *'"planHeld"'* ]] \
    || new=$(jq -c '(.held // []) as $h | reduce ("handHeld", "planHeld") as $k (.;
      if .[$k] | type != "array" then . else .[$k] |= map(select(IN($h[])))
      | if .[$k] == [] and ($k == "handHeld" or .handHeld == null) then del(.[$k]) else . end end)' <<<"$new") \
    || return 1
  set -- "$1" "$new" "${@:3}"
  d=$(jq -rn --slurpfile o "$CONTROL" --argjson n "$2" --argjson d "$CTL0" "\$o[0] as \$o | $f" 2>/dev/null) \
    || d=$(jq -rn --argjson o "$1" --argjson n "$2" --argjson d "$CTL0" "$f" 2>/dev/null) || d=$'false\n[]\ntrue'
  migrated=${d%%$'\n'*} d=${d#*$'\n'}
  ch=${d#*$'\n'} d=${d%%$'\n'*}
  if [ "$ch" != false ]; then ctlstamp || return 1
  elif [ ! -e "$CONTROL.heldat" ]; then
    t=$(p_stat "$CONTROL") || t="- ${CONVEYOR_NOW:-}"
    CONVEYOR_NOW=${t#* } ctlstamp || return 1
  fi
  { printf '%s\n' "$2" > "$CONTROL.new" && mv -f "$CONTROL.new" "$CONTROL"; } \
    || { echo "conveyor: cannot write $CONTROL; the control record is unchanged" >&2; return 1; }
  [ "$migrated" != true ] || echo "conveyor: $CONTROL: $PICKNOTE" >&2
  [ "$d" = '[]' ] || holdlog "$d" "$3"
  [ -z "${CTLSYNC:-}" ] || ctlsync
}
# The time (clock()) of a write that changes held, startSeen or released (or, with none yet, of the record's last
# write: ctlput()), in CONTROL.heldat, on disk before the record
# is written (pylib/control/core.py stamp() writes it the same way). The Board's snapshot reads it after the record: a
# time before its list of open issues was read means no hold or release since that read, so a closed issue leaves
# held and startSeen though another write (`control cap`) came after the read (listsseen(), pylib/snapshot/records.py).
# Fails (1), the record unchanged, when it cannot be written or synced.
ctlstamp() {
  { clock > "$CONTROL.heldat.new" && mv -f "$CONTROL.heldat.new" "$CONTROL.heldat" && stdb sync "$CONTROL.heldat"; } 2>/dev/null \
    || { rm -f "$CONTROL.heldat.new"; echo "conveyor: cannot write $CONTROL.heldat; the control record is unchanged" >&2; return 1; }
}
ctlsync() { stdb sync "$CONTROL" || { echo "conveyor: $CONTROL could not be synced to disk, so a power cut may lose its change" >&2; return 1; }; }
# Appends a line to HOLDLOG for each issue in <issues> (a JSON list): {at, issue, by}. One it cannot write is said on
# stderr; the record is written already, so it does not fail.
holdlog() { # <issues json> <by>
  jq -cn --argjson d "$1" --arg by "$2" --arg t "$(clock)" '$d[] | {at: $t, issue: ., by: $by}' >> "$HOLDLOG" \
    || echo "conveyor: cannot write $HOLDLOG; the hold of $(jq -r 'map("#\(.)") | join(", ")' <<<"$1") was dropped by $2 with no line there" >&2
}
# Reads HOLDLOG (holdlog()) as a JSON array of {issue, at} objects ([] when HOLDLOG does not exist). With an optional
# JSON list of issue numbers, keeps only entries for those issues while still checking every line. Fails when HOLDLOG
# cannot be read or any line is not an object with numeric issue and string at.
holddrops() { # [<issues json>]
  [ -e "$HOLDLOG" ] || { echo '[]'; return 0; }
  jq -cn --argjson k "${1:-null}" '[inputs | if type == "object" and (.issue | type) == "number" and (.at | type) == "string"
    then if $k == null or (.issue | IN($k[])) then {issue, at} else empty end
    else error("a line is not {at, issue}") end]' "$HOLDLOG" 2>/dev/null
}
# Under the lock: the notes of <issue> go from SPLITHELD (splitfence(), lib/splithelpers.sh), so their holds are no longer a
# withdrawal's, and a later card that keeps one leaves its hold (splitmine()). A note that cannot be read or written
# is said on stderr.
splitunnote() { # <issue>...
  local m
  [ ! -e "$SPLITHELD" ] || { m=$(jq -ce 'objects | delpaths($ARGS.positional | map([.]))' --args "$@" < "$SPLITHELD") \
    && printf '%s\n' "$m" > "$SPLITHELD.new" && mv -f "$SPLITHELD.new" "$SPLITHELD"; } 2>/dev/null \
    || echo "conveyor: $SPLITHELD could not be read or written, so it may still name $(printf '#%s, ' "$@" | sed 's/, $//') as held by a withdrawal" >&2
}
# ASKHELD (lib/paths.sh) as one JSON object of strings, {} when it is not there. Fails on any other content: another
# type, a value not a string, or more than one JSON value (a second line). Bug: a second object on its own line was
# read as no fault, so a note of the first was taken.
asknotes() {
  [ -e "$ASKHELD" ] || { echo '{}'; return 0; }
  jq -cse 'if length == 1 and (.[0] | type == "object" and all(.[]; type == "string")) then .[0] else error end' "$ASKHELD" 2>/dev/null
}
# Under the lock: ASKHELD written with <jq filter> run on it for each <issue> ($k, and $c the <card>). One that cannot
# be read or written is said on stderr, ending with <what then>.
asknote() { # <jq filter> <card> <what then> <issue>...
  local m f=$1 c=$2 w=$3; shift 3
  { m=$(asknotes) && m=$(jq -c --arg c "$c" "reduce \$ARGS.positional[] as \$k (.; $f)" --args "$@" <<<"$m") \
    && printf '%s\n' "$m" > "$ASKHELD.new" && mv -f "$ASKHELD.new" "$ASKHELD"; } 2>/dev/null \
    || echo "conveyor: $ASKHELD could not be read or written, so $w" >&2
}
# Under the lock: a hold of <issue> not the question's: noted "" in ASKHELD, so a retry not the owner's leaves it held
# (retryagain(), commands/retry.sh), and does not take it for a question's hold an engine before ASKHELD made.
askother() { asknote '.[$k] = ""' '' "it may name $(printf '#%s, ' "$@" | sed 's/, $//') as held for a card's question" "$@"; } # <issue>...
# Under the lock: a release of <issue>: its note goes from ASKHELD.
askunnote() { asknote 'del(.[$k])' '' "it may still name $(printf '#%s, ' "$@" | sed 's/, $//')" "$@"; } # <issue>...
# Under the lock: <issue> held for the question of its card <card> (ownerwait(), lib/donewhen.sh), noted in ASKHELD
# as that question's hold, so a retry after the owner's decision releases it (retryagain(), commands/retry.sh). The hold
# keeps the issue's released entry (CONVEYOR_HOLDBY=ask, control()). An issue held already keeps that hold, not
# noted: it is someone else's, and stays theirs. Fails when the control record cannot be read or the hold fails. A
# note that cannot be written is said on stderr: the hold then stays until the owner releases it.
askhold() { # <card> <issue>
  local h
  h=$(ctl | jq -r --argjson n "$2" '.held | index($n) != null') || return 1
  [ "$h" = false ] || return 0
  CONVEYOR_HOLDBY=ask control hold "$2" || return 1
  asknote '.[$k] = $c' "$1" "#$2, held for card $1's question, stays held until the owner releases it" "$2"
}
# Under the lock: what ASKHELD notes of <issue>'s hold, as JSON: the card whose question holds it, "" for a hold not
# the question's since, or null for no note. Fails when ASKHELD is not one object of strings (asknotes()).
askheldby() { # <issue>
  local m; m=$(asknotes) && jq -c --arg k "$1" '.[$k]' <<<"$m"
}
# Now, as the health record has it (CONVEYOR_NOW when set).
clock() { jq -rn '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | todate'; }
movedread() { jq -ce 'objects' "$MOVED" 2>/dev/null || echo '{}'; }
movedwrite() { printf '%s\n' "$1" > "$MOVED.$$" && mv -f "$MOVED.$$" "$MOVED" || { rm -f "$MOVED.$$"; return 1; }; }
# moved.json has a lock of its own, so a snapshot dating its sight never waits on the records' lock: the loop's
# cards hold that one most of the time on a busy host, and each wait cost a snapshot seconds. `control` takes it
# inside the records' lock, a snapshot alone; nothing takes the records' lock while it holds this one. A call made
# while this shell holds it already (movedheld's `control hold`) runs in that lock: a second flock would wait for ever.
movedlocked() { if [ -n "${MOVED_IN:-}" ]; then ( "$@" ); else ( flock 3 && MOVED_IN=1 && "$@" ) 3>>"$MOVED.lock"; fi; }
# An issue's moved.json entry or snapshot sight ({by: {labels, fu, p}}) that a rule of the control record <c> excludes.
RULED='def ruled($c): .by != null and ((.by.labels | any(IN($c.rules.never[])))
  or (if .by.fu then $c.rules.followups | not else $c.rules[.by.p] == false end));'
# Under moved.json's lock: `control hold` dates each issue in Held from now, unless it was there already and not released
# since; `control release` marks when it left, unless the last snapshot saw something besides your hold and the rules
# keep it in Held, or a rule of the record as it now stands excludes it (a rule turned on since that snapshot no longer
# keeps it), so a hold before the next snapshot dates it anew only when it had left. A hold keeps what the snapshot
# read of the issue (by, other), so a rule turned off before its release still keeps it in Held. A release of an issue
# with no `by` (no entry yet, or one a hold wrote) cannot judge the rules or what else holds it: it marks left and keeps
# the rules it saw, and the next snapshot judges both by what it saw (movedsaw(), pylib/snapshot/snaptail.py).
# own is the owner's hold (`control hold` not by a split or a card's question): it is a hold that also dates owned, the
# owner's last hold of the issue while it stays in Held, as a hold of an issue there already keeps at. The Foreman's
# released-but-held check reads it (pylib/foreman/relheld.py); a hold after the issue left Held drops an older one.
movedhold() { # <hold|own|release> <the control record as it now stands> <issue>...
  local m new a=$1 c=$2; shift 2; m=$(movedread)
  new=$(jq -c --arg a "$a" --argjson c "$c" --arg t "$(clock)" "$RULED"'
    def own: if $a == "own" then .owned = $t else . end;
    reduce $ARGS.positional[] as $k (.; .[$k] |= if $a == "release" then (if .other or ruled($c) then . else . + {left: $t, seen: $t}
        + if .by == null then {rules: $c.rules} else {} end end)
      elif .col == "held" and .left == null then .seen = $t | own else . + {col: "held", at: $t, seen: $t} | del(.left, .rules, .dep, .owned) | own end)
      | with_entries(select(.value != null))' --args "$@" <<<"$m") \
    && movedwrite "$new" || echo "conveyor: cannot write $MOVED; Held's time for $* is dated by the next snapshot" >&2
}
# Under moved.json's lock: `control depends <issue> add` gave the issue its first dependency it waits on. An entry
# released with no `by` (rules), which no snapshot has judged yet, is marked dep: the dependency came after the release,
# so movedsaw() does not take it as something that kept the issue in Held all along (nodep). No entry: nothing changes.
moveddep() { # <issue>
  local m new; m=$(movedread)
  new=$(jq -c --arg k "$1" 'if .[$k] | type == "object" and .left != null and .rules != null then .[$k].dep = true else . end' <<<"$m") \
    && { [ "$new" = "$m" ] || movedwrite "$new"; } || echo "conveyor: cannot write $MOVED; Held's time for #$1 may not count its new dependency" >&2
}
# Under moved.json's lock: `control hold <issue>`, and the issue's entry in moved.json just before it (JSON, null for
# none), printed for movedundo. Both in one lock, so a snapshot cannot write the entry between the read and the hold:
# an undo would put back an older entry and erase the snapshot's.
movedheld() { # <issue>
  local e; e=$(movedread | jq -c --arg k "$1" '.[$k]') || { echo "conveyor: cannot read $MOVED; nothing changed" >&2; return 1; }
  control hold "$1" >/dev/null || return 1
  printf '%s\n' "$e"
}
# Under moved.json's lock: the issue's own entry put back as it was (<entry> is the JSON movedheld printed for it, null
# for none), so a hold that is taken back leaves no move to Held in the history. Other issues' entries stay as they are.
movedundo() { # <issue> <entry>
  local m; m=$(movedread)
  movedwrite "$(jq -c --arg k "$1" --argjson v "$2" '.[$k] = $v | with_entries(select(.value != null))' <<<"$m")" \
    || echo "conveyor: cannot write $MOVED; Held's time for #$1 is dated by the next snapshot" >&2
}
# Under the lock (where new issues start is a setting, Queue by default): every open issue
# opened in a span of startHeld joins held, unless it is a follow-up (it builds as before: it inherits its parent's
# yes), a collaborator's (startCollaborator says where it starts: ownstart, lib/paths.sh) or startSeen already has
# it (held once, or released), which it then joins. So an issue opened while the
# setting is Held is held from its first sight, even when the setting is Queue again by then; one released, before
# its first sight or after, is not held again while it stays open (a loop that sees it closed while an open issue has a
# higher number, with no hold or release since that read started, drops it from startSeen, so a reopened one is held again: adopted()); and one opened before the switch keeps its place. Whatever the
# setting, an open issue opened while the filing hooks' mark is set (filing, `control filing`), a follow-up too, one
# opened by someone outside the project (its authorAssociation known, and openedby's role outside), and, while
# startCollaborator is held, one opened by a collaborator (role collaborator) join held and startSeen the same way,
# until the owner releases it. pick and snapshot call it with the open issues they read.
adopt() { # <open issues json> [<seen: the control record read before the list was asked for (adopted())>]
  local c new
  c=$(ctl) && new=$(adopted "$c" "$1" "${2:-[]}") && [ -n "$new" ] || return 1
  ctlput "$c" "$new"
}
# The record with adopt's holds added, saved nowhere: adopt saves it, and `pick --dry` reads it as the record. A
# forced issue (`control force`) leaves forced, and a pinned one (`control order`) leaves order, once a card of it has
# landed or it is no longer open. With <seen>, a pin already in <seen>.order leaves order when it is not open (even
# above every open issue or on an empty list), while a pin added after <seen> (not in <seen>.order) stays; with no
# <seen>, a pin numbered above every open issue stays (the issue may be newer than the list) until a newer issue is open
# or its card has landed. A pin of an issue
# that an entry of TACARDS not picked yet follows up (its parent: a review follow-up) stays, landed or closed, as that
# card takes its place in the order from it (testpick()); it goes once the card is picked (fuparents()). So does the pin
# of an issue whose card still files its follow-ups (filingissues()): until they are filed, no entry names it. A card id stays
# until `control order` or `unpin` takes it out. An issue of now (`control now`) leaves it when a list of open issues
# omits it but lists a higher number (the issue may be newer than the list), and only if its nowAt (the nowAsked that ask gave it,
# control()) is at most the nowAsked of <seen>, the control values the reader saved with the list.
# One asked after that read stays, whether it joined now then or was in now already
# (reopened since the list was read), and whatever other issue was asked: the owner may have put it there after the
# list. One with no nowAt (put there before nowAt was kept) counts as asked before every read. One a card was picked for
# left it then (pickedput()). With no <seen>, or one that is not a record, none leaves. A card id of now (`control now
# <card id>`) leaves it when no entry of TACARDS names it (its id, card or a card given back, was): the card was shut,
# or its entry left the queue; one picked left it then (nowpicked()). With TACARDS unknown or unreadable, each stays. The landed issues
# are read only while forced or order lists one (landedissues). When they cannot be read, forced and order keep every
# issue they list, and stderr says so. A number of held or startSeen that is not an open issue leaves both: its issue
# is closed. One above every open issue stays (an issue filed after the list was read), so an empty list drops none.
# None leaves while held, startSeen or released differ from <seen>'s, or with no <seen>: a hold or release made after
# the list was read may be of an issue reopened since, and the next list read after it drops the closed ones.
# An open issue that startSeen does not have and whose stateReason is REOPENED (asked() reads it) joins held and
# startSeen: a closed issue opened again is held again, and a release of it after that sticks.
adopted() { # <control record> <open issues json> [<seen: the control record read before the list was asked for>]
  local l='' ok=true tc fp
  [[ $1 == *'"forced":[]'* && $1 == *'"order":[]'* ]] || l=$(landedissues 2>/dev/null) \
    || { ok=false; echo "conveyor: the landed issues cannot be read from the card records; forced and order keep every issue they list until they can" >&2; }
  tc=$(nowcards "$1"); fp=$(fuparents "$1") \
    || { ok=false; fp='[]'; echo "conveyor: the issues that still file their follow-ups cannot be read from the card records; forced and order keep every issue they list until they can" >&2; }
  jq -c --argjson c "$1" --arg seen "${3:-}" --arg fu "$FOLLOWUP" --argjson ok "$ok" --argjson tc "$tc" --argjson fp "$fp" --argjson ow "${PACKOWNERS:-[]}" --slurpfile landed <(printf '%s' "$l") "$OPENEDBY"'[.[] | select((.number | IN($c.startSeen[]) | not)
      and (((.labels // [] | any(.name == $fu) | not) and ownstart($ow) and (.number as $i | $c.startHeld | any($i > .from and (.to == null or $i <= .to))))
        or ($c.filing != null and .number > $c.filing)
        or (.authorAssociation | type == "string") and heldnew($ow; $c)
        or .stateReason == "REOPENED")) | .number] as $n
    | map(.number) as $open | ($open | max // 0) as $top | ((try ($seen | fromjson) catch null) | objects // null) as $s
    | if $n == [] then $c else $c | .held = (.held + $n | unique) | .startSeen = (.startSeen + $n | unique) end
    | if $s != null and [$s.held, $s.startSeen, $s.released] == [$c.held, $c.startSeen, $c.released]
      then (.held, .startSeen) |= map(select(IN($open[]) or . > $top)) else . end
    | if $ok then .forced |= map(select((IN($open[]) or ($s != null and (IN(($s.forced // [])[]) | not))) and (IN($landed[]) | not)))
        | .order |= map(select(type == "string" or IN($fp[]) or ((IN($open[]) or (if $s != null then (IN(($s.order // [])[]) | not) else . > $top end)) and (IN($landed[]) | not)))) else . end
    | if $s == null then . else ($s.nowAsked // 0) as $cut | (.nowAt // {}) as $at | .now |= map(select(type == "string" or IN($open[]) or . > $top or ($at[tostring] // 0) > $cut))
        | .now as $n | if .nowAt == null then . else .nowAt |= with_entries(select(.key | tonumber | IN($n[]))) end end
    | if $tc == null then . else .now |= map(select(type != "string" or IN($tc[]))) end
    | if .nowSince == null then . else (.now | map(tostring)) as $ids | .nowSince |= with_entries(select(.key | IN($ids[]))) end' <<<"$2"
}
# The names (each entry's id, card and cards given back, was) of the entries of TACARDS, a JSON list, while <the
# control record>'s now lists a card id: a card id of now that it does not name was shut or left the queue (adopted(),
# nowrefuse()). null when now lists no card id, TACARDS is unset or it cannot be read (each card id stays); [] when
# there is no TACARDS file.
nowcards() { # <control record>
  local tc=null
  if [[ $(nowof "$1") == *'"'* ]] && [ -n "${TACARDS:-}" ]; then
    if [ -e "$TACARDS" ]; then tc=$(jq -ce '[.cards[]? | .id, .card, (.was // [])[] | strings]' "$TACARDS" 2>/dev/null) || tc=null; else tc='[]'; fi
  fi
  printf '%s\n' "$tc"
}
# The issues whose pins adopted() keeps, a JSON list, while <the control record>'s order lists an issue: those the
# entries of TACARDS not picked yet follow up (parent; none when TACARDS is unset, missing or unreadable), and those
# whose card still files its follow-ups (filingissues()), as a refresh between a landed line and its filed line would
# drop the pin before the follow-up is an entry. [] when order lists none; fails when the filing issues do not read.
fuparents() { # <control record>
  local fp='[]' fl
  [[ $1 != *'"order":[]'* ]] || { echo '[]'; return 0; }
  fl=$(filingissues) || return 1
  [ -z "${TACARDS:-}" ] || [ ! -e "$TACARDS" ] \
    || fp=$(jq -ce '[.cards[]? | select(.card == null) | .parent | numbers]' "$TACARDS" 2>/dev/null) || fp='[]'
  jq -cn --argjson a "$fp" --argjson b "$fl" '$a + $b | unique'
}
# FIELDS includes the title, body and author that release and overlap checks read.
controlissues() {
  if [ -n "$NOWOPEN" ]; then printf '%s\n' "$NOWOPEN"
  elif [ -n "${reliss:-}" ]; then printf '%s\n' "$reliss"
  else openissues "$1"; fi
}
# Keep the pick outside the whole selection. Each control reads the preceding write
# (including its use of NOWMAX). Share the issue read and wake the loop once.
# In a batch nowrefuse returns 4 for an ineligible row and 5 for a prior pick.
nowbatch() {
  local NOWOPEN id reply state row rows='' record wake=''
  names && NOWOPEN=$(openissues "$FIELDS") && jq -e 'arrays' <<<"$NOWOPEN" >/dev/null \
    || { echo "conveyor: control now: cannot read the open issues; nothing changed" >&2; return 1; }
  for id; do
    if reply=$(control now "$id" 2>&1); then
      if [ "$reply" = pending ]; then state=pending
      else state=accepted; wake=1; fi
    else
      case $? in
        4) state=skipped ;;
        5) state=picked ;;
        *) state=failed ;;
      esac
    fi
    row=$(jq -cn --arg id "$id" --arg state "$state" --arg reason "$reply" '{$id, $state, $reason}') || return 1
    rows+="$row"$'\n'
  done
  [ -z "$wake" ] || wakeloop
  record=$(control) || return 1
  jq -cs --slurpfile record <(printf '%s\n' "$record") '{results: ., record: $record[0]}' <<<"$rows"
}
# The refusal of `control now <issue>` (control()), under the lock, before the record changes: a line on stderr and 2
# when the issue is the umbrella of a split (splitrefuse()), when the queue would not pick it once released (the one
# reading of that: upnext() in all mode, given the record with the issue released, as control() releases it), or when
# NOWMAX other open issues are in now (a closed one is not counted: the change drops it, control()); 1 when the open
# issues, the queue or the card records cannot be read. The line names why the queue leaves the issue out: not open,
# the parent of GitHub sub-issues, a card of it in the card records or the ended list, a label, a rule (snapshot/upnext/:
# a `Depends on:` line that is not a list of #N too), its open dependencies (each one named), or the owner's yes to a
# visible change. Each of these would keep the issue in now with no pick. Of a card id (`control now <card id>`), the
# line says why nowcardwhy() gives. A card id of now counts toward NOWMAX while an entry of TACARDS names it
# (nowcards()): a shut card's does not. A repeat of an issue or card id in now needs no new place. Else prints the open
# issues' numbers, read now, and the card ids of now that count, a JSON array: the ones control() keeps in now.
nowrefuse() { # <control record> <issue | card id>
  local o q x w="#$2" refusal=2
  [ -z "$NOWOPEN" ] || refusal=4
  [[ $2 != c* ]] || w=$2
  # names() here, not in the read's subshell: upnext() reads the pack's labels it sets (BUILT, FOLLOWUP...).
  names && o=$(controlissues "$FIELDS" 2>/dev/null) && jq -e 'arrays' <<<"$o" >/dev/null \
    || { echo "conveyor: control now: cannot read the open issues, so whether $w is open and ready is not known; nothing changed" >&2; return 1; }
  if [[ $2 == c* ]]; then
    x=$(nowcardwhy "$2" "$o" "$1") || return
  else
    splitrefuse "$1" "$2" || {
      [ "$?" = 2 ] || return 1
      return "$refusal"
    }
    q=$(upnext "$o" '' all "$(jq -c --argjson n "$2" --arg rb "${CONVEYOR_RELEASEBY:-}" '.held -= [$n] | .startSeen = (.startSeen + [$n] | unique) | if $rb == "" then .released[$n | tostring] //= "1970-01-01T00:00:00Z" else . end' <<<"$1")") \
      || { echo "conveyor: control now: cannot read the queue, so whether #$2 is ready is not known; nothing changed" >&2; return 1; }
    # The queue goes in as a file, not an argument: with a few hundred open issues it is over the kernel's limit for one
    # argument ("Argument list too long"), and control now failed.
    x=$(jq -r --argjson n "$2" --slurpfile qs <(printf '%s\n' "$q") '$qs[0] as $q | first(.[] | select(.number == $n)) // null | . as $i | (first($q[] | select(.number == $n)) // null)
      | if $i == null then "is not an open issue"
        elif ($i.parts // []) != [] then "is the parent of GitHub sub-issues (\($i.parts | map(.ref) | join(", "))), which are built in its place"
        elif . == null then "-"
        elif .rule != null then "is left out of the pick: \(.rule)"
        elif .waits != [] and (.forced | not) then "depends on open issues: \(.waits | map(if type == "number" then "#\(.)" else . end) | join(", "))"
        elif .before then "is a visible change that waits for the owner'"'"'s yes"
        else empty end' <<<"$o") || return 1
    # Left out of the queue with no rule: a card of it (live, or in the ended list: endedrecs()), else a label.
    if [ "$x" = - ]; then
      x=$({ endedrecs && turncards history; } | jq -Rrn --argjson n "$2" '[inputs | fromjson? | objects | select(.issue == $n) | .card | strings] | unique | join(", ")') \
        || { echo "conveyor: control now: cannot read the card records, so why the queue leaves #$2 out is not known; nothing changed" >&2; return 1; }
      if [ -z "$x" ]; then x="is kept off the belt by a label"
      else
        x="already has a card ($x), so the pick does not take it again"
        [ -z "$NOWOPEN" ] || refusal=5
      fi
    fi
  fi
  [ -z "$x" ] || { echo "conveyor: control now: $w $x; nothing changed" >&2; return "$refusal"; }
  o=$(jq -c --argjson c "$1" --argjson tc "$(nowcards "$1")" 'map(.number) + [$c.now[] | strings | select($tc == null or IN($tc[]))]' <<<"$o") || return 1
  x=$(jq -r --arg n "$2" --argjson m "$NOWMAX" --argjson o "$o" '($n | tonumber? // $n) as $n | [.now[] | select(IN($o[]))]
    | select((any(.[]; . == $n) | not) and length >= $m) | map(if type == "string" then . else "#\(.)" end) | join(", ")' <<<"$1") || return 1
  [ -z "$x" ] || { echo "conveyor: control now: $NOWMAX $([[ $x == *c[0-9]* ]] && echo 'issues and cards' || echo issues) are in now already ($x); nothing changed" >&2; return 2; }
  printf '%s\n' "$o"
}
# Why the pick would not take the card with no GitHub issue <card id> once it is released (nowrefuse()), or nothing:
# no entry of TACARDS names it (by its id or its card, as `control release <card id>` names one), and no card of it
# has a line; its card was picked already (a line of that card in the card records or the ended list: live or ended,
# an entry trimmed after its card landed too); or the pick does not list it as ready: testpick(), looking only (TCPROBE,
# with no retry and no write: LOCKHELD unset) at a copy of the record with the entry not held, as control() releases
# it. Then the line names the labels the owner set to never build that it has (rules.never), the rule followups when
# it is off for a review follow-up, else what its `Depends on:` lines name, read as the pick reads them (DEPS,
# lib/prompts.sh): the open issues of this repository (#N), each issue of another repository (owner/repo#N) not closed
# (its far state in the record testpick() read), outstanding card ids and split parts that hold it; else that it
# waits on its parent issue's lines. A card has no `control force`, so what it waits on always keeps it out. With
# <control record>, the record control() read. Fails, with a line on stderr, when a record cannot be read.
nowcardwhy() { # <card id> <open issues json> <control record>
  local rec='[]' have i c d rows=''
  [ ! -e "$TACARDS" ] || rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: control now: cannot read the record of the cards with no GitHub issue, so whether $1 is ready is not known; nothing changed" >&2; return 1; }
  have=$(stdb ask issue cards 0 && echo && endedrecs) \
    || { echo "conveyor: control now: cannot read the card records, so whether $1 was picked is not known; nothing changed" >&2; return 1; }
  i=$(jq -r --arg c "$1" 'first(to_entries[] | select(.value.id == $c or .value.card == $c) | .key) // ""' <<<"$rec") || return 1
  c=$(jq -r --arg c "$1" --argjson i "${i:-null}" 'if $i == null then $c else .[$i].card // "" end' <<<"$rec") || return 1
  if [ -n "$c" ] && jq -Rne --arg c "$c" 'any(inputs | fromjson? | objects; .card == $c)' <<<"$have" >/dev/null; then
    if [ -n "$NOWOPEN" ]; then echo "Already picked (card $c)" >&2; return 5; fi
    echo "was picked already (card $c), so the pick does not take it again"; return 0
  fi
  [ -n "$i" ] || { echo "is no card with no GitHub issue that waits to be picked"; return 0; }
  d=$(mktemp -d) || return 1
  jq -c --argjson i "$i" '{cards: (.[$i] |= del(.held))}' <<<"$rec" > "$d/cards.json" \
    && rows=$(TACARDS=$d/cards.json PICKPARENTS=$d/pickparents TCPROBE=1 TCKEEP=1 LOCKHELD='' testpick "$2" '' "$i" 2>/dev/null)
  rm -rf "$d"
  # With an entry index, testpick gives its readiness and waits after the TCKEEP key, order and record.
  rows=$(sed -n 4p <<<"$rows")
  [ -n "$rows" ] || { echo "conveyor: control now: cannot read the queue, so whether $1 is ready is not known; nothing changed" >&2; return 1; }
  jq -r --argjson c "$3" --arg fu "$FOLLOWUP" --argjson open "$(jq -c 'map(.number)' <<<"$2")" "$DEPS"'select(.ready | not) | .deps as $deps | .parts as $parts | .entry | (.labels // []) as $l | ($c.rules.never // []) as $nv
    | if any($l[]; IN($nv[])) then "has a label you set to never build (\([$l[] | select(IN($nv[]))] | join(", ")))"
      elif $c.rules.followups == false and ($l | index($fu)) != null then "is a review follow-up, and the rule followups is off"
      else ([(needs[] | select(IN($open[])) | "#\(.)"), (farneeds[] as $x | select(.far[$x].open != false) | $x), $deps[]] | unique) as $wait
        | [(if $wait != [] then "waits on what its `Depends on:` lines name (\($wait | join(", "))) until each lands or closes" else empty end),
           (if $parts != [] then "waits until the split parts of #\(.parent) that are on the belt or ready have landed (\($parts | join(", ")))" else empty end)]
        | if . != [] then join(" and ") else "waits on an open issue its parent issue'"'"'s `Depends on:` lines name, or on a line of its own that is not a list of #N or one card id" end end' <<<"$rows"
}
# Whether the loop picks from the now list (turnask() and turnpick(), lib/run.sh): the record lists an issue
# or a card id there, the cap is above 0, and a slot under the cap is free or fewer than NOWMAX of the loop's own cards in progress
# took a slot beyond it for control now (their picked lines' beyond): the other cards beyond the cap (a main-red fix)
# take none of NOWMAX. The record is read in bash with no jq for each pick; the card records only at the cap.
nowroom() { # <control record> <cards counted against the cap> <cap> <the loop's own cards in progress, card ids one a line>
  local n
  [[ $1 == *'"now":['[1-9]* || $1 == *'"now":["'* ]] && [ "$3" -gt 0 ] || return 1
  [ "$2" -ge "$3" ] || return 0
  n=$(turncards history | jq -Rn --arg own "${4:-}" '($own | [splits("\n") | select(. != "")]) as $o
    | [inputs | fromjson? | objects | select(.step == "picked" and .beyond == "control now" and (.card | IN($o[]))) | .card] | unique | length') || return 1
  [ "$n" -lt "$NOWMAX" ]
}
# The loop, even without a pick, still drops closed issues from now, using the reader's list and the control record it saw.
nowclosed() { # <control record> <saved open issues> <control values before the read>
  [ "$(nowof "$1")" != '[]' ] || return 0
  lockedfor "the now list's adopt" adopt "$2" "$3" \
    || echo "conveyor: could not update the now list. Closed issues stay there until the next check." >&2
}
# The now list of a control record (ctl() prints it whole on one line), a JSON array: [] for none, or for no record.
# Read in bash with no jq, as the loop reads it at each pick: issue numbers and card ids, none with a "]".
nowof() { # <control record>
  if [[ $1 =~ \"now\":(\[[^]]*\]) ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; else echo '[]'; fi
}
# Only additions since turnchoice planned this pick need another pass. A start removes its own entry.
nowjoined() { # <control record>
  [ -n "${NOWSEEN:-}" ] && [ "$(nowof "$1")" != "$NOWSEEN" ] && jq -e --argjson s "$NOWSEEN" '((.now // []) - $s) != []' <<<"$1" >/dev/null
}
# Under the lock: a picked line appended, and its issue out of the record's now list. Each writer of a picked line of an
# issue calls it (pick(), lib/pick.sh; pickbranch(), lib/lane.sh), so an issue leaves now, and its key leaves nowAt,
# once a card of it is picked, by the now pick or any other. adopted() also removes a closed issue when a list read
# after its latest control now includes a higher issue number, even without a pick (nowclosed()).
# The picked issue leaves now first, and the line, with the seconds the pick held the lock
# (lockstamp(), lib/records.sh), is the last write before the lock is free. Fails only when the line is not appended:
# the issue is then put back in now, with its nowAt. A now list it cannot write is said on stderr.
pickedput() { # <picked line> <issue> <card>
  local c n new left='' at l=$1
  c=$(ctl) && n=$(nowof "$c") && { [[ ,${n:1:-1}, != *",$2,"* ]] \
    || { l=$(jq -c '.now = true' <<<"$1") || return 1
      at=$(jq -c '{now} + (if .nowAt then {nowAt} else {} end) + (if .nowSince then {nowSince} else {} end)' <<<"$c") &&
      new=$(jq -c --argjson n "$2" '.now -= [$n] | del(.nowAt[$n | tostring], .nowSince[$n | tostring])' <<<"$c") \
      && [ -n "$new" ] && ctlput "$c" "$new" && left=1; }; } \
    || echo "conveyor: #$2 stays in the control record's now list, though card $3 of it was picked" >&2
  append "$(lockstamp "$l")" && return 0
  # Put back with its nowAt (the ask's number), so adopted() does not take the request as older than every read.
  [ -z "$left" ] || { c=$(ctl) && new=$(jq -c --argjson at "$at" '. + $at' <<<"$c") \
    && [ -n "$new" ] && ctlput "$c" "$new"; } \
    || echo "conveyor: card $3 of #$2 could not be recorded, and #$2 could not be put back in the control record's now list" >&2
  return 1
}
# Under the lock, as pickedput() for an issue: once testpick() (lib/testaction.sh) picked the card of an entry of
# TACARDS, by the now pick or any other, each of <names> (the entry's id, its cards before and the new card) leaves the
# record's now list. A now list it cannot write is said on stderr.
nowpicked() { # <names, a JSON list> <card> <picked line>
  local c new='' l=$3
  c=$(ctl) || return 1
  if [[ $(nowof "$c") == *'"'* ]]; then
    new=$(jq -c --argjson k "$1" '.now -= $k | del(.nowSince[$k[]])' <<<"$c") || return 1
    if [ "$(nowof "$new")" != "$(nowof "$c")" ]; then l=$(jq -c '.now = true' <<<"$l") || return 1; fi
  fi
  append "$(lockstamp "$l")" || return 1
  [ -z "$new" ] || ctlput "$c" "$new" \
    || echo "conveyor: card $2 stays in the control record's now list, though it was picked" >&2
}
# The sha256 of an issue's or queued card's title and body (compact JSON [title, body]):
# ovlsums() and tcovlsums() must hash the same text on release.
ovlsum() { # stdin: JSON object -> sha256 of [title, body]
  local j s
  j=$(jq -ce '[.title, (.body // "")] | select(all(type == "string"))') || return 1
  s=$(printf '%s\n' "$j" | p_sha256) && [ -n "$s" ] && printf '%s\n' "$s"
}
# The present [title, body] sha256 of each issue in <issue>... that <control record> holds in
# .covered (and is not in <umbrellas json>): release and now store it in ovlBuild so editing
# an issue while held does not leave Build it anyway pointing at the stale pre-edit hash.
ovlsums() { # <control record> <umbrellas json> <issue>...
  local d x n s out='{}'
  d=$(jq -c --argjson u "$2" '(.covered // {}) as $cov | [$ARGS.positional[] | select(($cov[.] != null) and ((tonumber | IN($u[])) | not))]' --args "${@:3}" <<<"$1") || return 1
  [ "$d" != '[]' ] || { echo '{}'; return 0; }
  x=$(controlissues number,title,body 2>/dev/null | jq -ce --argjson d "$d" 'arrays | [.[] | select((.number | tostring) | IN($d[])) | {n: .number, title, body: (.body // "")}]') \
    || { echo "conveyor: cannot read the open issues, so the current text of the covered issue cannot be hashed; nothing changed" >&2; return 1; }
  for n in $(jq -r '.[].n' <<<"$x"); do
    s=$(jq -ce --argjson n "$n" '.[] | select(.n == $n)' <<<"$x" | ovlsum) \
      && out=$(jq -c --arg k "$n" --arg s "$s" '.[$k] = $s' <<<"$out") \
      || { echo "conveyor: cannot hash the current text of #$n; nothing changed" >&2; return 1; }
  done
  printf '%s\n' "$out"
}
# Unheld issues among <issue>... that have no entry in .released yet and that pylib.snapshot.benefitwait holds (outside
# a code fence, or in a text the fence reader refuses). Reads controlissues once into reliss (reusing a read from
# control now) so relsums() reuses it with no second GitHub call. Sets bf to their JSON list (none: []). Only runs for
# control now or control release --benefit when CONVEYOR_UNLABELED is empty and at least one issue is neither in .held nor already released.
benefitunheld() { # <control record> <issue>...
  local u
  bf='[]'
  [ -z "${CONVEYOR_UNLABELED:-}" ] || return 0
  u=$(jq -c '.held as $h | (.released // {}) as $r | [$ARGS.positional[] | tonumber | select((IN($h[]) | not) and (($r[tostring] | not) or $r[tostring] == ""))] | unique' --args "${@:2}" <<<"$1") || return 1
  [ "$u" != '[]' ] || return 0
  [ -n "${reliss:-}" ] || { names && reliss=$(controlissues number,title,body,authorAssociation 2>/dev/null) \
    && jq -e 'arrays' >/dev/null <<<"$reliss"; } \
    || { echo "conveyor: cannot read the open issues, so the text you said yes to cannot be kept; nothing changed" >&2; return 1; }
  bf=$(PYTHONPATH="$CODE" python3 -S -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.benefitwait import benefitwait
want = set(json.loads(sys.argv[2]))
print(json.dumps([x["number"] for x in json.load(sys.stdin) if isinstance(x, dict) and x.get("number") in want and benefitwait(x)]))
' "$CODE" "$u" <<<"$reliss") || return 1
}
# For the owner's `control release`: {"<issue>": the sha256 of its body} for each issue the release dates (one the
# record holds, an unheld issue in CONVEYOR_RELBENEFIT, or each one named under CONVEYOR_UNLABELED) that is open and
# not the owner's (openedby, lib/paths.sh), its body written to RELBODIES/<issue>.md first; {} when it dates none, with
# no question to GitHub. When the open issues cannot be read, or a body cannot be kept, it fails and the release changes
# nothing: an issue released with no
# sum would never be held again after someone else changed its text (edited(), lib/pick.sh). The kept text's place in
# the issue's edit history (relrevnew(), lib/relfix.sh), where relyes() starts its count, is read too; when it cannot
# be read, or the history has more than 100 versions, the release still goes on (said on stderr), with no place, which
# the next pick reads again, also after the owner's yes changed the text (relrevs(), lib/relfix.sh), or an empty one. Each text and
# place is written beside the kept ones first, and they replace them only once all are written.
relsums() { # <control record> <issue>...
  local d x n m ns='' s out='{}' issues
  d=$(jq -c --arg u "${CONVEYOR_UNLABELED:-}" --argjson b "${CONVEYOR_RELBENEFIT:-[]}" \
    '.held as $h | [$ARGS.positional[] | tonumber | select(IN($h[]) or IN($b[]) or $u != "")]' --args "${@:2}" <<<"$1") || return 1
  [ "$d" != '[]' ] || { echo '{}'; return 0; }
  # names: the pack's owners list (PACKOWNERS), which a `control release` from the shell has not read yet.
  { [ -n "${reliss:-}" ] && issues=$reliss || { names && issues=$(controlissues number,title,body,authorAssociation 2>/dev/null); }; } &&
    x=$(jq -ce --argjson d "$d" --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'arrays
      | [.[] | select((.number | IN($d[])) and openedby($ow).role != "you") | {n: .number, title: (.title // ""), body: (.body // "")}]' <<<"$issues") \
    || { echo "conveyor: cannot read the open issues, so the text you said yes to cannot be kept; nothing changed" >&2; return 1; }
  if [ "${notice:-}" = release ]; then
    PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.releaseoverlap --notices "$MAIN" "$d" <<<"$issues" \
      || echo "conveyor: release continues without the list of waits" >&2
  fi
  for n in $(jq -r '.[].n' <<<"$x"); do
    ns+=" $n"
    { mkdir -p "$RELBODIES" && jq -j --argjson n "$n" '.[] | select(.n == $n) | .body' <<<"$x" > "$RELBODIES/$n.md.new" \
      && jq -j --argjson n "$n" '.[] | select(.n == $n) | .title' <<<"$x" > "$RELBODIES/$n.title.new" \
      && s=$(p_sha256 < "$RELBODIES/$n.md.new") && relrevnew "$n" "$RELBODIES/$n.md.new" \
      && out=$(jq -c --arg k "$n" --arg s "$s" '.[$k] = $s' <<<"$out"); } \
      || { for m in $ns; do rm -f "$RELBODIES/$m.md.new" "$RELBODIES/$m.title.new" "$RELBODIES/$m.rev.new"; done
        echo "conveyor: cannot keep the text of #$n and its place in its edit history in $RELBODIES; nothing changed" >&2; return 1; }
  done
  for n in $ns; do
    mv -f "$RELBODIES/$n.title.new" "$RELBODIES/$n.title" && mv -f "$RELBODIES/$n.md.new" "$RELBODIES/$n.md" && relrevput "$n" \
      || { echo "conveyor: cannot keep the text of #$n in $RELBODIES; nothing changed" >&2; return 1; }
  done
  printf '%s\n' "$out"
}
# The issues given that the control record holds and a split holds too (splitcheck(), lib/slices.sh: the umbrella,
# held with `control hold` once its slices were filed or made), one "<issue>\t<card of the split>\t<cards | filed>" a
# line: the last split line of the issue in the card records (the ended list first, as umbrellas() reads them) names
# slices, cards with no GitHub issue (cards) or GitHub issues, some or all (filed). An owner's release of one never
# clears its hold (control release): the Board's Queue sent from a snapshot read before the split took the hold would
# clear it. A split line of a shape not read here (its split not an object, its filed or cards
# neither absent nor a list), or card records that cannot be read, fail with the line named: nothing is released.
splitholds() { # <control record> <issue>...
  local d cs x
  d=$(jq -c '.held as $h | [$ARGS.positional[] | tonumber | select(IN($h[]))]' --args "${@:2}" <<<"$1") || return 1
  [ "$d" != '[]' ] || return 0
  cs=$(endedrecs && echo && turncards history) || { echo "conveyor: cannot read the card records, so whether a split holds the issues is not known; nothing changed" >&2; return 1; }
  [[ $cs == *'"split"'* ]] || return 0
  x=$(jq -Rrn --argjson d "$d" 'reduce (inputs | fromjson? | objects | select(.step == "split" and (.issue | IN($d[])))) as $l ({}; .[$l.issue | tostring] = $l)
    | .[] | if (.split | type) != "object" or any(.split.filed, .split.cards; . != null and type != "array")
      then "bad\tthe split line of card \(.card) at \(.time) for #\(.issue)" elif (.split.filed // []) + (.split.cards // []) != [] then "\(.issue)\t\(.card)\t\(if (.split.filed // []) == [] then "cards" else "filed" end)" else empty end' <<<"$cs") \
    || { echo "conveyor: cannot read the split lines of the card records, so whether a split holds the issues is not known; nothing changed" >&2; return 1; }
  [[ $x != bad$'\t'* && $x != *$'\n'bad$'\t'* ]] || { echo "conveyor: $(grep -m1 '^bad' <<<"$x" | cut -f2) is not one this release reads (its split is not an object, or its filed or cards not a list); nothing changed" >&2; return 1; }
  [ -z "$x" ] || printf '%s\n' "$x"
}
# The refusal of an owner's release of an umbrella a split holds (splitholds()): a line on stderr for each, and 2; 1
# when the split lines cannot be read; 0 when none of the issues is one. control release runs it under the lock, and
# commands/control.sh before it releases a card id given with the issue numbers, so a refusal changes nothing. retry()
# (lib/issues.sh) runs it too, with the issue as held whether it is held now or not, before it moves any line: an
# umbrella's retry is refused (2). Bug: revive() blocked a card stopped after its split line, and the Board's Retry
# moved that line to the retried file, so umbrellas() never closed the issue once its slices landed.
# With --cards (the owner's control release), an umbrella whose slices are all cards with no GitHub issue is not
# refused: its numbers are printed as a JSON list (none: nothing), for control() to save the release on it while it
# stays held, and to release its parts (umbrellaparts(), lib/testcardact.sh). Bug: the release of such an umbrella
# was refused, so its parts kept the hold they were made with, and the loop went idle with the released work not built.
splitrefuse() { # [--cards] <control record> <issue>...
  local x p ag k cards='' um=() bad=''
  [ "${1:-}" != --cards ] || { cards=1; shift; }
  x=$(splitholds "$@") || return 1
  [ -n "$x" ] || return 0
  while IFS=$'\t' read -r p ag k; do
    if [ -n "$cards" ] && [ "$k" = cards ]; then um+=("$p"); continue; fi
    echo "conveyor: #$p is the umbrella of the split of card $ag: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed" >&2
    bad=1
  done <<<"$x"
  [ -z "$bad" ] || return 2
  jq -cn '$ARGS.positional | map(tonumber)' --args "${um[@]}"
}
# What landedissues reads of each line of the card records (linesum(), lib/records.sh): the issue of a landed line.
LANDEDLINE='fromjson? | objects | select(.step == "landed") | .issue'
# The issues of the card records' landed lines, one a line, from their running summary beside the records
# ($STATE.landed, linesum()): only the lines written since the last read are parsed, so the cost does not grow with the
# history. Parsing the whole records as one jq string, under the records' lock, ran for minutes on a long history and
# held every card's record writes. A dry pick writes nothing, so it parses each line of its file in place (a line
# not whole yet is skipped). The issues of the landed list (landedall(), lib/records.sh) follow: a card whose lines
# went to the archive is still landed.
landedissues() {
  local d rc=0
  if [ -n "${DRYPICK:-}" ]; then jq -cR "$LANDEDLINE" "$READ" && landedtsv; return; fi
  if [ -n "${recorddir:-}" ] && pickhist_live; then recordask landedissues </dev/null; return; fi
  d=$(mktemp -d) || return 1
  { recs > "$d/rec" && linesum "$d/rec" "$STATE.landed" "$d/l" "$LANDEDLINE" && cat "$d/l" && landedtsv; } || rc=1
  rm -rf "$d"; return "$rc"
}
# What filingissues reads of each line of the card records: the issue of a landed, filed or blocked line, and whether
# it is a landed line with filing (cardland(), lib/cardland.sh: its follow-ups are filed after it).
FILINGLINE='fromjson? | objects | select((.issue | type) == "number" and (.step | IN("landed", "filed", "blocked"))) | [.issue, (.step == "landed" and .filing == true)]'
# The issues whose card still files its follow-ups, a JSON list: their last landed, filed or blocked line is a landed
# line with filing. A filed line ends it, and a blocked one too (its filing failed, and what it filed was withdrawn:
# landfail(), lib/cardland.sh). Read from a running summary beside the records ($STATE.filing), as landedissues reads.
filingissues() {
  local d rc=0 last='reduce .[] as [$i, $f] ({}; .[$i | tostring] = $f) | [to_entries[] | select(.value) | .key | tonumber]'
  if [ -n "${DRYPICK:-}" ]; then jq -cR "$FILINGLINE" "$READ" | jq -cs "$last"; return; fi
  if [ -n "${recorddir:-}" ] && pickhist_live; then recordask filingissues </dev/null; return; fi
  d=$(mktemp -d) || return 1
  { recs > "$d/rec" && linesum "$d/rec" "$STATE.filing" "$d/l" "$FILINGLINE" && jq -cs "$last" "$d/l"; } || rc=1
  rm -rf "$d"; return "$rc"
}
# The issue of each line of the landed list, one a line.
landedtsv() { local l; l=$(landedall) || return 1; [ -z "$l" ] || awk -F'\t' '$2 ~ /^[0-9]+$/ { print $2 + 0 }' <<<"$l"; }
