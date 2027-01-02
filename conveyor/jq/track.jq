# SPDX-License-Identifier: Apache-2.0
# TRACK in conveyor.sh: the definitions the snapshot draws a card's track with (the comment above TRACK there).

    def reviews: .x.log as $log | [$log | to_entries[] | select(.value.step == "review")] as $rv
      | [range(0; $rv | length) as $i | $rv[$i] as $e | {round: ($i + 1), verdict: $e.value.result, counts: ($e.value.counts // null), sec: ($e.value.took // null), judge: ($e.value.judge // null),
          # loopEnd: a review line's, else that of a loopend line after it, before the next review (cardfix(), lib/card.sh).
          survived: ($e.value.survived // []), loopEnd: ($e.value.loopEnd // ([$log[$e.key + 1:($rv[$i + 1].key // ($log | length))][] | select(.step == "loopend") | .loopEnd | objects] | first)),
          # fixed: a fix line, or a fix's start (still running) with no loopend line after it: there the warm-only
          # fix round found its session cold and ran no fix (cardfix()).
          fixed: ($log[$e.key + 1:($rv[$i + 1].key // ($log | length))] | any(.step == "fix") or (any(.step == "start" and .of == "fix") and (any(.step == "loopend") | not)))}];
    # Where a step of this kind is drawn, from the state the card is in: after failed tests (tfix) the fix, its review
    # and the tests again are the tests step; so are the fix and the tests again after failed tests before the first review
    # (pretest: lines with before "review", pretest(), lib/cardland.sh), until they pass; from a rebuild on, everything is the landing step.
    def place($kind): if $kind == "file" then 16 elif $kind == "rebase" then 12 elif $kind == "land" or ($kind | IN("fit", "lint", "wait")) or .phase == "rebuild" then 13 elif $kind == "build" or $kind == "proof" then 5
      elif .phase == "tfix" or .phase == "pretest" or $kind == "test" then 11 elif $kind == "review" then [6, 8, 10][[.nrev, 2] | min] else [7, 9][[.nfix, 1] | min] end;
    # Why a card is back in Build after a landing conflict: the reason of a start line of its rebuild or port, "Conflict
    # in <files> with <issue or card>" (conflictof(), lib/claim.sh); "The change conflicts with main" for a line
    # with no reason, as an older card's or one whose conflict named no file (track.py conflictwhy).
    def conflictwhy: if (.reason | type) == "string" and .reason != "" then .reason else "The change conflicts with main" end;
    # The step of the priced step a journal line makes: a blocked line's, its spent session's (track.py lkey()).
    def lkey: (if .step == "blocked" then .failed else .step end) | if type == "string" then . else null end;
    # Line $i of $log's model, effort and dollars (as the metrics' timeline gives them) from card $c's priced step of
    # that line, and the line's own cli (the CLI its seat ran it on, as the engine wrote it; null on an older line): {}
    # for a line that ran no model; a line with no priced step that names its model (a keep-warm ping with no usage)
    # keeps its model and cli, with no effort or dollars. The n-th line of one step and time gets the n-th priced step of them, a blocked
    # line's counted from their end (track.py lpriced() and lmodel()).
    def lmodel($c; $log; $i): $log[$i] as $ln | ($ln | lkey) as $k | $ln.time as $t | ($ln.step == "blocked") as $bl
      | if $k == null or ($t | type) != "string" then {} else
          [range(0; $log | length) as $j | select($log[$j] | lkey == $k and .time == $t and (.step == "blocked") == $bl) | $j] as $same
          | [$c.steps[]? | objects | select(.step == $k and .time == $t)] as $cs
          | ([$same[] | select(. < $i)] | length) as $n
          | (if $bl then ($cs | length) - ($same | length) + $n else $n end) as $x
          | (if $x >= 0 and $x < ($cs | length) then $cs[$x] else null end) as $s
          | ($s | if . == null then null else .pricedAs // .model end) as $m
          | (if $s != null and ($s.tokens | type) == "object" and ($s.tokens.claude | type) == "number" and ($s.tokens.codex | type) == "number" and (($s.tokens.claude + $s.tokens.codex) > 0 or $s.unread == null) then $s.tokens.claude + $s.tokens.codex else null end) as $tk
          | if ($m | type) == "string" and $m != "" then {model: $m, effort: $s.effort, usd: $s.usd, tokens: $tk} else {model: $ln.model, effort: null, usd: null, tokens: null} end
          | if (.model | type) == "string" and .model != "" then . + {cli: ($ln.cli | if type == "string" and . != "" then . else null end)}
            + (if $s != null and ($s.account | type) == "string" and $s.account != "" then {account: $s.account} else {} end)
            + (if $s != null and ($s.attemptAccounts | type) == "array" and ($s.attemptAccounts | length) > 1 then {attemptAccounts: $s.attemptAccounts}
              + (if ($s.attemptReasons | type) == "array" and ($s.attemptReasons | length) > 0 then {attemptReasons: $s.attemptReasons} else {} end) else {} end)
            + (if $s != null and ($s.route | type) == "string" and $s.route != "" then {route: $s.route} else {} end) else {} end end;
    # The same four of the step in progress, from the card's live record when it names a model; cli its seatCli, the CLI
    # its seat runs it on (watch() writes it; null on an older record) (track.py lmodelnow()).
    def lmodelnow($c): $c.live.model as $m
      | if ($m | type) == "string" and $m != "" then {model: $m, effort: ($c.live.effort // null), usd: ($c.live.usd // null),
          cli: ($c.live.seatCli | if type == "string" and . != "" then . else null end)} else {} end;
    # The order of the log's lines (their indexes) the records come in: a review's judge line (step judge, of review),
    # written before its review line, goes directly after the review line that follows it, the next line of the two
    # kinds; any other line keeps its place (track.py lorder()).
    def lorder($log): def jr: .step == "judge" and .of == "review";
      ($log | length) as $n
      | reduce range(0; $n) as $i ({out: [], held: {}};
          (if $log[$i] | jr then first((range($i + 1; $n) | select($log[.] | .step == "review" or jr)), null) else null end) as $j
          | if $j != null and $log[$j].step == "review" then .held[$j | tostring] = $i
            else .out += [$i] + (if .held[$i | tostring] != null then [.held[$i | tostring]] else [] end) end)
      | .out;
      # The six steps every card is drawn with: Build (the set-up from the worktree on, then the build; never
      # the time the issue sat queued), Review and Fix (every round, with their count), Test, Land (the landing; the
      # rebuild or port after its conflict runs on Build again, $back below, but its seconds count on Land) and Push (the
      # push of main, the close of the issue and the follow-ups named on it).
      # The loop files the follow-ups before it lands: that filing is part of Land, so the track only ever moves on from
      # left to right (a filing drawn as Push would step back to Land when the landing begins).
      # Each is done, now, skipped, failed or todo, with its seconds.
      # A fix the Done-when check on a session's reply started (donewhen.sh checked(): its start right after a build,
      # fix or rebuild line whose Done-when check failed items (rows.jq checkFailed), its line's reason "the Done-when check failed") is part of the
      # step of the session it checks (last), never a Fix round of its own: after the build it is Build's, with a note
      # (replyFix: now while it runs, done after), so Fix is never ticked before the first review. rc: the start in
      # progress is one.
      # A lint fix (lintgate(), lib/lint.sh: its start right after a lint line with findings) is named by the gate on
      # that line (its lint.gate, rows.jq gate): the review gate's is the step of the session before it, as the reply check's is (after
      # the build, Build's, lintFix: now while it runs, done after; after a fix round Fix's, after a rebuild Land's,
      # lintFix: now while it runs); the landing gate's is a Fix round (lintFix: now on Fix while it runs). lg: the gate of the start in progress, else null; lk: that gate, kept until its fix line.
      def sixsteps($log; $last; $gate): reduce $log[] as $l ({s: [range(6) | {state: "todo", sec: null}], cur: null, rev: 0, fix: 0, pushed: false, issue: null, closed: false, filed: null, last: $last, prev: null, rc: false, lg: null, lk: $gate, pl: false};
          def add($i): .s[$i].sec = (.s[$i].sec // 0) + ($l.took // 0) | .cur = $i;
          .rc = ($l.step == "start" and $l.of == "fix" and .prev.checkFailed == true)
          | .lg = (if $l.step == "start" and $l.of == "fix" and .prev.step == "lint" and .prev.result == "findings" then .prev.gate // null else null end)
          | .lk = (.lg // .lk)
          | if $l.step | IN("worktree", "deps", "brief") then add(0)
          elif $l.step == "build" then add(0) | .s[0].state = "done" | .last = 0
          elif $l.step == "review" then add(1) | .s[1].state = "done" | .rev += 1
          elif $l.step == "fix" and .lk == "review" then add(.last) | if .last == 0 then .s[0].lintFix = "done" else . end
          elif $l.step == "fix" and ($l.reason | type == "string" and startswith("the Done-when check failed")) then add(.last) | if .last == 0 then .s[0].replyFix = "done" else . end
          elif $l.step == "fix" then add(2) | .s[2].state = "done" | .fix += 1 | .last = 2
          # Tests that failed are run again after their fix: the step is to come again, not failed. Tests that passed
          # only when the cases that did not pass ran again (tests()) are drawn so (rerun); a later reused pass
          # (card(): reused) keeps that badge, while a later non-reused first-time pass clears it once it runs every
          # file or case that had passed on re-run before review.
          # Its runs' seconds waiting for a test slot and running, added up (a line that does not give them adds none).
          # runs: the runs the lines record; a line with rerun (tests() ran the failed cases again at once) is two.
          # A pass before the first review (before: "review", pretest(), lib/cardland.sh) leaves the step to come: the Test step runs after the reviews.
          # ag: what of the last run before the review passed only on re-run, [{file, cases}] (rows.jq again); a later pass that went
          # first time (ranFiles, ranCases) and ran not each of them kept their pass (tests(): <worktree>.rerun), so it is drawn rerun too.
          # An entry was run again when that pass ran its file whole (no ranCases of it, or in ranWhole: a case a fix removed or
          # renamed is in none of its case lines), or ran each of its cases.
          elif $l.step == "test" then add(3) | .runs = (.runs // 0) + (if $l.rerun != null then 2 else 1 end) | .s[3].state = (if $l.result == "pass" and $l.before != "review" then "done" else "todo" end)
            | .s[3].rerun = (if $l.result == "pass" and $l.reused == true then .s[3].rerun == true
                elif $l.ranFiles != null then any((.ag // [])[]; . as $a | ($a.file | IN($l.ranFiles[]) | not)
                  or (($l.ranCases // {})[$a.file] as $rc | $rc != null and ($a.file | IN(($l.ranWhole // [])[]) | not)
                    and ($a.cases == [] or any($a.cases[]; IN($rc[]) | not))))
                else $l.result == "pass" and $l.rerun != null end)
            | .ag = (if $l.before == "review" then $l.again // [] else .ag end)
            | if ($l.wait | type) == "number" and ($l.run | type) == "number" then .s[3].wait = (.s[3].wait // 0) + $l.wait | .s[3].run = (.s[3].run // 0) + $l.run else . end
          # The landing that met a conflict ran until the rebuild began: those seconds are the landing's.
          elif $l.step == "start" and $l.of == "split" then .
          elif $l.step == "start" then (if $l.of == "rebase" then add(4) else . end) | .pl = ($l.of == "lint" and $l.before == "review")
            | .cur = (if .rc or .lg == "review" or .pl then .last else {build: 0, review: 1, fix: 2, test: 3}[$l.of] // 4 end)
          elif $l.step == "rebase" then add(4) | .last = 4
          elif $l.step == "filed" then add(4) | .filed = ($l.n // 0)
          elif $l.step == "landed" then add(4) | .s[4].state = "done"
          elif $l.step == "closed" then .closed = true
          elif $l.step == "pushed" then add(5) | .pushed = true
          elif $l.step == "issue" then add(5) | .issue = $l.result
          elif $l.step == "blocked" then ({worktree: 0, deps: 0, brief: 0}[$l.stop // ""] // .cur // 0) as $i
            | if $l.stop == "yes" then . else .s[$i].sec = (.s[$i].sec // 0) + ($l.took // 0) | .s[$i].state = "failed" end
          else . end | .prev = $l | if $l.step == "fix" then .lk = null else . end);
    def track($of; $perr): . as $c | .x.log as $log
      | ["queued", "picked", "worktree ready", "dependencies linked", "brief written", "building", "review 1", "fix 1", "review 2", "fix 2", "review 3",
         "tests", "rebuild", "landing", "pushed", "issue closed", "follow-ups filed"] as $names
      | (reduce $log[] as $l ({s: [range(17) | {state: "todo", sec: null}], phase: "main", nrev: 0, nfix: 0, cur: null, pl: false};
          def put($i; $st): .s[$i].sec = (.s[$i].sec // 0) + ($l.took // 0) | .s[$i].state = ($st // .s[$i].state) | .cur = $i;
          def main($st): if .phase == "main" then $st else null end;
          # A review, or its start, ends the pretest phase (below) with no pass line before it: a run again on a main that is
          # red now runs no test and goes on to the review (pretest(), lib/cardland.sh).
          (if .phase == "pretest" and ($l.step == "review" or ($l.step == "start" and $l.of == "review")) then .phase = "main" else . end)
          | if $l.step == "picked" then .s[1].state = "done" | .s[0] = {state: "done", sec: (try (($l.time | fromdate) - ($l.created | fromdate)) catch null)}
          elif $l.step == "worktree" then put(2; "done") elif $l.step == "deps" then put(3; "done") elif $l.step == "brief" then put(4; "done")
          elif $l.step == "build" then put(5; "done")
          elif $l.step == "review" then put(place("review"); main("done")) | .nrev += 1
          elif $l.step == "fix" then put(place("fix"); main("done")) | if .phase == "main" then .nfix += 1 else . end
          # A held test line (card(): the machine's failures, issue 221) is no failure: the step is neither failed nor done.
          # A test line before the first review (before: "review") leaves the tests step's state as it is (the Test step comes after the reviews):
          # its fail starts the pretest phase, and so does its held (cardfailed(): the card waits for the machine before
          # its first review, the start line after it unmarked), and its pass ends it, so the first review is drawn as
          # review 1 (a review ends it too: above).
          elif $l.step == "test" and $l.before == "review" then put(11; null)
            | if ($l.result | IN("fail", "held")) and .phase == "main" then .phase = "pretest" elif $l.result == "pass" and .phase == "pretest" then .phase = "main" else . end
          elif $l.step == "test" then place("test") as $i | put($i; if $l.result == "fail" then "failed" elif $l.result == "pass" and $i == 11 then "done" else null end)
            | if $l.result == "fail" and .phase == "main" then .phase = "tfix" else . end
          # The landing that met the conflict ran until the rebuild began: those seconds stay with the landing. The
          # seconds of the rebuild session, from its start line to its rebase line, are those of the rebuild step.
          elif $l.step == "start" and $l.of == "rebase" then put(13; null) | .phase = "rebuild" | .cur = 12
          # The split check's start line (splitcheck(), lib/slices.sh) comes before the worktree: no step of the track.
          elif $l.step == "start" and $l.of == "split" then .
          # pl: the review gate's lint before the first review (its start line before "review", lintgate(), lib/lint.sh): the card stays where it was.
          elif $l.step == "start" then .pl = ($l.of == "lint" and $l.before == "review") | if .pl then . else .cur = place($l.of) end
          elif $l.step == "rebase" then .phase = "rebuild" | put(12; "done")
          elif $l.step == "filed" then .s[16] = {state: "done", sec: ($l.took // null), n: ($l.n // 0)}
          elif $l.step == "landed" then put(13; "done") | (if .s[16].state == "todo" then .s[16].state = "skipped" else . end)
            | (if .s[12].state == "todo" then .s[12].state = "skipped" else . end)
            | if $c.issue == 0 then .s[15].state = "skipped" else . end
          elif $l.step == "closed" then .s[14].state = "skipped" | .s[15].state = "done" | .s[16].state = "skipped"
          elif $l.step == "pushed" then put(14; "done")
          elif $l.step == "issue" then .s[15] = {state: (if $l.result == "ok" then "done" else "failed" end), sec: ($l.took // null)}
          # A card that is blocked stopped in a step: the one that had begun (its start line), else the one its last
          # line ended, else the one its reason names (the worktree, the dependencies and the brief have no start
          # line). That step is failed, and the seconds it ran before the card was blocked are its seconds. A card
          # that waits for the yes of the owner failed nothing.
          elif $l.step == "blocked" then ({worktree: 2, deps: 3, brief: 4}[$l.stop // ""] // .cur) as $i
            | if $l.stop == "yes" or $i == null then . else .s[$i].sec = (.s[$i].sec // 0) + ($l.took // 0) | .s[$i].state = "failed" end
            # A card recorded when the worktree line came after the linking has none when the linking failed: the worktree was made.
            | if $l.stop == "deps" and .s[2].state == "todo" then .s[2].state = "done" else . end
          else . end)) as $t
      | ($log | last) as $last
      # pre: the card is in its tests before the first review (pretest(), lib/cardland.sh: their start line is marked
      # before "review"), or in the fix of them, so the reviews and fixes drawn ahead of the tests step are still to come, not skipped.
      | ([$log[] | select(.step == "start")] | last) as $begun
      | ($t.phase == "pretest" or ($begun.of == "test" and $begun.before == "review" and $c.result == "")) as $pre
      # A bug card's proof run (snapshot.sh: .proof) is drawn on Build, the step whose change it checks, never as the review after it.
      # A start line of the Test or Land step that opens a wait (waitFor: lib/waits.sh), but a test run's before the
      # first review: the card waits (wait), named by what it waits for ($waitfor). So does one with no waitFor whose
      # live record of that step waits on another card (waits.on), a wait at the claim (settle(), lib/claim.sh): named
      # "waiting on", never "waiting for", so the belt row names that card (waitWords(), belt-rules.js). $waitlabel: the label.
      # The caller gives the live record's wait as the belt row reads it: a stale one dropped (waitof(), Snap.track()).
      | {turn: "the landing turn", part: "another part to land", cap: "room under the card cap", release: "the release"} as $waitfor
      | (if $last.step != "start" or ($last.of | IN("test", "land") | not) or $last.before == "review" then null
         elif $last.waitFor == "turn" and $last.healsFix == true then "waits for the Self-heals fix run to land"
         elif ($last.waitFor | type) == "string" and ($waitfor | has($last.waitFor)) then "waiting for " + $waitfor[$last.waitFor]
         elif $last.waitFor != null then null
         elif ($c.live.waits.on | type == "string" and . != "") and $c.live.step == $last.of then "waiting on a card that changes the same files"
         else null end) as $waitlabel
      # A fit or lint line right after its own start line: that step is still what the card does, until the next start.
      | (if $c.result != "" then null
         elif ($last.step | IN("fit", "lint")) and ($log | length) > 1 and $log[-2].step == "start" and $log[-2].of == $last.step then $last.step
         elif $waitlabel != null then "wait"
         elif $last.step == "start" and $last.of != "split" then $last.of elif $c.proof then "proof"
         else {build: "build", review: "review", fix: "fix", tests: "test", landing: "land", fit: "fit", lint: "lint"}[$c.x.at] // null end) as $kind
      | ($kind != null and $last.step == $kind and $begun.of == $kind) as $finished
      | ($kind == "review" and $begun.of != "review") as $inferred
      | ($c.x.after // null) as $after
      # dec: the card's last line is a session's question to the owner (askowner(), lib/decision.sh): it waits for the
      # answer in the step it had reached (its start line's, else the brief), and no step runs: that step is drawn to
      # come (todo), never now, nor done from an earlier round of it (a second build after the bug proof). A later line ends it.
      | ($c.result == "" and $after == null and $last.step == "decision") as $dec
      # ready: what a card does between a passed review and its Test or Land step (a start line of the fit, of the lint
      # after a review, or of a wait): drawn on the next step, its label naming the work.
      # between: a running card with no step in work after its build (no start line, no step its row names): no
      # step is drawn running and the label is "between steps", never a step of the set-up before the build.
      | ($kind | IN("fit", "lint", "wait")) as $ready
      # lw: a lint with findings (lintline(), lib/lint.sh) is the last line, its fix not begun: the label is "Lint: fix
      # starts", never "between steps", on the step the card had reached (as a decision's) when no start line names one.
      | ($c.result == "" and $after == null and ($dec | not) and $last.step == "lint" and $last.result == "findings") as $lw
      # idle: no step in work after the build; between steps but for the wait for a lint fix, which keeps the last review.
      | ($c.result == "" and $after == null and ($dec | not) and $kind == null and any($log[]; .step == "build")) as $idle
      | ($idle and ($lw | not)) as $between
      # wait: landed, not pushed, with push off: no step runs until the owner presses Push landed.
      | (if $after == "wait" or $between then null elif $after then (if $after | IN("issue", "issuefail") then 15 else 14 end) elif $c.result != "" then null
         elif $dec or ($lw and $kind == null) or ($kind == "lint" and $t.pl) or ($finished and ($kind | IN("review","fix"))) then $t.cur // 4 elif $kind then ($t | place($kind))
         elif $last.step == "picked" or ($last.step == "start" and $last.of == "split") then 2 elif $last.step == "worktree" then 3 else 4 end) as $at
      | ($t.nrev + 1) as $r
      # The fix in progress is the next one of the card, counted like the reviews: over every fix, a fix after failed tests too.
      | ([$log[] | select(.step == "fix")] | length + 1) as $f
      | (if $after == "wait" then "Landed, waiting for Push landed" elif $between then "between steps" elif $at == null then "" elif $after then {push: "pushing", pushfail: "push failed; it is tried again", pushheld: "push failed its check and waits for a fix",issue: "waiting for GitHub to close the issue", issuefail: "GitHub did not close the issue"}[$after]
         elif $dec then "waiting for your decision" elif $lw then "Lint: fix starts"
         elif $inferred then "review" elif $kind == "review" and $finished then "review \($t.nrev)"
         elif $kind == null then ["making the worktree", "linking dependencies", "writing the brief"][$at - 2]
         elif $kind == "file" then "filing follow-ups" elif $kind == "rebase" then "rebuilding after a conflict" elif $kind == "land" then "landing" elif $kind == "build" then "building" elif $kind == "proof" then "proof run"
         elif $kind == "wait" then $waitlabel elif $kind == "fit" then "checking that the change still fits main" elif $kind == "lint" then "lint"
         elif $kind == "fix" and $t.phase != "main" then "fix after failed tests"
         elif $t.phase == "rebuild" then (if $kind == "review" then "review \($r) after the rebuild" else "tests after the rebuild" end)
         elif $t.phase == "tfix" then (if $kind == "review" then "review \($r) after the test fix" else "tests again" end)
         elif $kind == "review" then "review \($r)" + (if $r <= $of then " of \($of)" else "" end)
         elif $kind == "fix" and $t.nrev == 0 then "fix"
         elif $kind == "fix" then "fix after review \($t.nrev)" else "tests" end) as $label
      # The filing is the last step drawn and comes before the landing: it does not make the steps before it skipped.
      # Nor is the rebuild skipped by a landing that has only begun: that landing may yet meet a conflict.
      | ([(if $kind == "file" then null else $at end) // -1, ($t.s | to_entries | map(select(.value.state != "todo" and .key != 16) | .key) | max // -1)] | max | [., 14] | min) as $reached
      | [range(17) as $i | $t.s[$i] | {name: $names[$i], state: (if $i == $at then (if $dec then "todo" elif $label =="fix after failed tests" or ($after | IN("pushfail", "pushheld", "issuefail")) then "failed" else "now" end)
          elif .state == "todo" and $i < $reached and ($i != 12 or $reached > 13) and ($pre and $i >= 6 and $i <= 10 | not) then "skipped" else .state end), sec} + (if $i == 16 and .n != null then {n} else {} end)] as $detail
      | sixsteps($log; 0; null) as $u
      | (if $after == "wait" or $between then null elif $after then 5 elif $c.result != "" then null elif $dec or ($lw and $kind == null) then $u.cur // 0 elif $kind == null then 0 elif ($kind == "fix" and ($u.rc or $u.lg == "review")) or ($kind == "lint" and $u.pl) then $u.cur
         else {build: 0, proof: 0, rebase: 0, review: 1, fix: 2, test: 3}[$kind] // 4 end) as $base
      | ($ready and $base == 4) as $preparing
      | (if $idle or $preparing then $c | reviews | last | if . == null then null else {round, verdict: (.verdict // null)} end
         else null end) as $lastReview
      | ($preparing and $c.testSkip != true and (([$log | to_entries[] | select(.value.step == "review") | .key] | last // 0) as $k
          | [$log[$k:][] | select(.step == "test" and .before != "review")] | length == 0)) as $ahead
      | (if $ahead and $lastReview.verdict == "GO" then 3 else $base end) as $six
      # nx: the step whose round runs now, counted in its n: $six, but none for a lint run or the wait for a lint fix,
      # which draw the step the card had reached with no new round of it begun.
      | (if $lw or $kind == "lint" or $finished or $inferred then null else $six end) as $nx
      # back: the card rebuilds or ports its change after a landing conflict (landconflict(), lib/cardland.sh: its start
      # line of the rebase): it is back in Build, drawn in the warning colour, with the reason its last start line of the
      # rebase gives (conflictwhy).
      | ($kind == "rebase" and $six == 0) as $back
      # Push is done once main is pushed and the issue is closed: by GitHub (an issue line that is ok), or found closed
      # (x.shut) after GitHub did not close it, closed by hand; it stays failed only while the issue is open.
      | ($u.s | .[5].state = (if $u.closed or ($u.pushed and ($u.issue == "ok" or $c.issue == 0 or $c.x.shut == true)) then "done"
          elif $u.issue != null and $u.issue != "ok" then "failed" else "todo" end)
          | if $six == null then . elif $dec then .[$six].state = "todo" else .[$six].state = (if $after | IN("pushfail", "pushheld", "issuefail") then "failed" else "now" end) end) as $s6
      | ([$six // -1, ($s6 | to_entries | map(select(.value.state != "todo") | .key) | max // -1)] | max) as $top
      # Why the push step failed: the push of main (its error), or GitHub kept the issue open ("GitHub did not close
      # the issue", then what the issue line says).
      | (if $after | IN("pushfail", "pushheld") then ($perr // "the push of main failed") elif $s6[5].state == "failed" then ([$log[] | select(.step == "issue")] | last
           | if . == null then "GitHub did not close the issue: no close of it was recorded"
             else .reason // "" | "GitHub did not close the issue" + (if . == "" then "" else ": \(.)" end) end) else null end) as $why
      | {steps: [range(6) as $i | $s6[$i] | {name: ["Build", "Review", "Fix", "Test", "Land", "Push"][$i],
            # Land is skipped only on a card closed unlanded.
            state: (if .state == "todo" and $i < $top and ($i != 4 or $u.closed) and ($pre and ($i == 1 or $i == 2) | not) and ($ahead and $i == 3 | not) then "skipped" else .state end), sec}
          + (if $i == $six and $preparing then {ready: true} + (if $i == 3 then {sec: null} else {} end) else {} end)
          + (if $i == 0 and $back then {back: true} else {} end)
          + (if $i == 0 and $six == 0 and $u.rc then {replyFix: "now"} elif $i == 0 and .replyFix != null then {replyFix} else {} end)
          + (if $i == 0 and $six == 0 and $kind == "fix" and $u.lg == "review" then {lintFix: "now"} elif $i == 0 and .lintFix != null then {lintFix} else {} end)
          # A lint fix on Fix (the landing gate's, or the review gate's after a fix round) or on Land (the review gate's
          # after a rebuild).
          + (if ($i == 2 or $i == 4) and $six == $i and $kind == "fix" and $u.lg != null then {lintFix: "now"} else {} end)
          + (if $i == 1 then {n: ($u.rev + (if $nx == 1 then 1 else 0 end)), of: $of}
             elif $i == 2 then {n: ($u.fix + (if $nx == 2 and ($u.rc | not) and $u.lg != "review" then 1 else 0 end))}
             # A running Test step: n, the run that goes now (its sec is the earlier runs' seconds, added up: #433). A
             # run again of the failed cases in the same step (the live record's before, session.sh watch()) is one
             # more, and the first run's seconds are in sec: no test line has them yet.
             elif $i == 3 and ($six != 3 or ($preparing | not)) then (if .wait != null then {wait, run} else {} end) + (if .rerun == true and .state == "done" then {rerun: true} else {} end)
               + (if $nx == 3 then ($c.live.before | if $kind == "test" and type == "number" then . else null end) as $b
                   | {n: (($u.runs // 0) + 1 + (if $b == null then 0 else 1 end))} + (if $b == null then {} else {sec: ((.sec // 0) + $b)} end) else {} end)
             elif $i == 5 and $u.filed != null then {followups: $u.filed} else {} end)],
         at: $six, label: $label, since: (if $at == null then null elif $kind == "proof" then ($c.proof.at | strings) // $last.time
           elif $kind == "test" and ($c.live.before | type) == "number" and ($c.live.at | type) == "string" then $c.live.at
           elif $kind == $begun.of and $c.stepAt then $c.stepAt else ($c.live.at | strings) // $last.time end),
         reason: $why, lastReview: $lastReview, back: (if $back then {reason: ([$log[] | select(.step == "start" and .of == "rebase")] | last | conflictwhy)} else null end),
         # How the card took up its issue's kept patch, as its worktree line says ("resumed from the kept patch of card
         # <card>: ...", or why it was built from nothing); null for a card whose worktree line gives no reason.
         kept: ([$log[] | select(.step == "worktree") | .reason // "" | select(. != "")] | first),
         # The card split for its size (legacy records): the files of its change before and after; else null.
         grown: ([$log[] | select(.step == "grown" and .grown.after != null) | .grown] | last | if . == null then null else {before: .files, after} end),
         files: (if $kind == "test" then ($c.live // {} | .files // null) elif $kind == "proof" then $c.proof.files else null end),
         tests: (if $kind == "test" then ($c.live // {} | .tests // null) elif $kind == "proof" then $c.proof.tests else null end),
         # The list of tests the run was given (tests()): {mode: "changed", files, by, age} or {mode: "whole", why}.
         list: (if $kind == "test" then ($c.live // {} | .list // null) elif $kind == "proof" then $c.proof.list else null end),
         # The 17 steps the track once had, each with its seconds added up.
         detail: ($detail | if $c.x.shut == true and .[15].state == "failed" then .[15].state = "done" else . end), detailAt: $at,
         # Every recorded step, one for each line of the card in the order they were written (but a review's judge, after its review: lorder), with its own seconds
         # (the card opens to show them): a failed test run, its fix, the review after it and the tests again are each
         # their own step. The step in progress, if any, is the last. at is when a step ended (its line's time; the
         # queue's ends at the pick-up), so the Board draws each on a time axis; a review has its counts (findings by level) and its judge (as in reviews).
         records: ([{name: "queued", state: "done", sec: (($log[0] // {}) | try ((.time | fromdate) - (.created | fromdate)) catch null), at: ($log[0].time // null)}]
           + [$log | to_entries | . as $es | lorder($log)[] | $es[.] | .key as $k | .value as $l
              # The waits the line holds (line(), lib/records.sh), each {name, sec}: only those with a name and seconds
              # of 0 or more, so the Board never draws a wait as "undefined" (track.py lwaits()).
              | ($l.waits | if type == "array" then map(select(type == "object" and (.name | type) == "string" and .name != ""
                  and (.sec | type) == "number" and .sec >= 0) | {name, sec}) else [] end) as $ws
              # A start line is no step of its own, but for a rebase's, and a Test or Land step's that holds waits: the
              # time between the card's line before it and that step, its row "between steps".
              | select($l.step != "start" or $l.of == "rebase" or (($l.of | IN("test", "land")) and $ws != []))
              | ([$log[:$k][] | select(.step == $l.step)] | length + 1) as $nth
              # A row "between steps" holds only time outside every step (track.py records()): a fit or lint line's waits
              # ended before its step's start line, which holds none, a row before its own; so does a wait on another
              # card (`cards`, track.py CARDSWAIT) on any other line but a start line, as settle() ends it before the fit
              # begins (a fitting session's fix line holds it); every other wait is time in its own line's step, said on
              # its row with no seconds of their own. A wait on a card ends at the fit's start line when one is among the
              # start lines just before its line (a fitting session's: fit, then fix), not at the fix's start.
              | ($l.step | IN("fit", "lint")) as $between
              | (if $between then $ws elif $l.step == "start" then [] else [$ws[] | select(.name == "cards")] end) as $pre
              | ($ws - $pre) as $ws
              | (if $between then $k - 1 else (first(range($k - 1; -1; -1) | select($log[.].step != "start")) // -1) as $b
                  | [range($b + 1; $k) | select($log[.].of == "fit")] | first // ($k - 1) end) as $end
              | (if $pre != [] then {name: "between steps", state: "done", sec: ($pre | map(.sec) | add),
                  at: (if $end >= 0 then $log[$end].time // null else null end), chip: ["waiting", "warn"], waits: $pre} else empty end),
                {name: (if $l.step == "picked" then "picked" elif $l.step == "worktree" then "worktree ready" elif $l.step == "deps" then "dependencies linked"
                  elif $l.step == "brief" then "brief written" elif $l.step == "build" then "building"
                  elif $l.step == "review" then "review \($nth)" + (if ($l.result // "") == "" then "" else " (\($l.result))" end)
                  elif $l.step == "fix" then "fix \($nth)" elif $l.step == "test" then "tests " + (if $l.result == "pass" then "passed" elif $l.result == "held" then "held: the machine" elif $l.result == "skipped" then "skipped" else "failed" end)
                  elif $l.step == "start" and $l.of != "rebase" then "between steps" elif $l.step == "fit" then "fits main"
                  elif $l.step == "start" then "landing (met a conflict)" elif $l.step == "rebase" then "rebuild" elif $l.step == "landed" then "landing"
                  elif $l.step == "closed" then "landing (issue closed)"
                  # A push that went on over a pre-push hook that failed naming test files that each passed alone (pushone()).
                  elif $l.step == "pushed" then "pushed" + (($l.flaky | objects | " (flaky: passed alone: \(.files | join(", ")))") // "")
                  elif $l.step == "push" then (if $l.result == "ok" then "push" elif $l.result == "stopped" then "push stopped" else "push failed" end)
                  # An issue a card landed with unmet Done-when items (open, lib/dwopen.sh dwkept()) stays open.
                  elif $l.step == "issue" then (if $l.result != "ok" then "issue not closed" elif ($l.open | type) == "array" and $l.open != [] then "issue kept open" else "issue closed" end)
                  elif $l.step == "filed" then "follow-ups filed" elif $l.step == "blocked" then "stopped"
                  # The parent's one review of all its parts (wrrec(), lib/whole.sh).
                  elif $l.step == "whole" then "Whole review"
                  elif $l.step == "grown" then (if $l.grown.after != null then "split for its size: \($l.grown.files) files, \($l.grown.after) after"
                    # On, a split with no filed slices on its line (legacy records): the change was kept whole. Its slices
                    # were not filed, or were filed and withdrawn; why says which.
                    elif $l.result == "split" and $l.grown.mode == "on" and $l.grown.filed == null then "kept whole: \($l.grown.files) files"
                    elif $l.result == "split" then "would split for its size: \($l.grown.files) files" else "kept at its size: \($l.grown.files) files" end)
                  else $l.step end),
                 state: (if ($l.step == "test" and $l.result == "fail") or ($l.step == "issue" and $l.result != "ok") or ($l.step == "review" and ($l.result | IN("fail", "stopped")))
                   or (($l.step | IN("judge", "fit", "whole", "relnotes")) and $l.result == "failed") or ($l.step == "blocked" and $l.stop != "yes")
                   # A lint line of result error (lintline(), lib/lint.sh: a command that could not run) is failed, never done.
                   or ($l.step == "lint" and $l.result == "error") then "failed"
                   # A test line of result skipped (cardlanding(), lib/cardland.sh: no test ran) is skipped, never done.
                   elif $l.step == "test" and $l.result == "skipped" then "skipped" else "done" end),
                 # A fit's seconds are its own (fitrec(), lib/claim.sh), but never past the line before it: a fitting session's
                 # fix line comes first and holds the session's time (settle()). An older fit line with none, its time since the line before.
                 sec: (if $l.step == "picked" then null elif $l.step | IN("judge", "warm") then $l.sec // null elif $l.step == "fit" then [$l.sec, $l.took] | map(numbers) | min
                   else $l.took // null end),
                 # A judge's step ends when its call ended (judgedAt), not when its line was written after the lists' locks.
                 # A keep-warm ping ends when the ping ended (pingedAt), not when warmstop() wrote its line after the judge.
                 at: (if $l.step == "judge" then $l.judgedAt // $l.time elif $l.step == "warm" then $l.pingedAt // $l.time else $l.time end)}
                # A filed line's outside: the findings the judge found outside the card's change, each {finding, issue}.
                + (if $l.step == "filed" then {n: ($l.n // 0)} + (if $l.outside then {outside: $l.outside} else {} end) elif $l.step == "review" then {counts: ($l.counts // null), judge: ($l.judge // null)}
                   elif $l.step == "test" then (if $l.result == "pass" and $l.rerun != null then {rerun: true} else {} end)
                     # cases: how many cases the run counted as it ran them (testrec() caseTotal, never selected.cases, a log's count of the cases it selected), when above 0, so a run's total stays shown once its live record goes.
                     + ($l.caseTotal? | if type == "number" and . > 0 then {cases: .} else {} end)
                   # The result chip of the steps between a review and the landing, [word, kind]: a fit onto main, a lint
                   # run, and the waits before a Test or Land step (each {name, sec}).
                   elif $l.step == "fit" then {chip: (if $l.result == "failed" then ["conflict", "bad"] else ["fits", "ok"] end)}
                   elif $l.step == "lint" then ({pass: ["pass", "ok"], findings: ["findings", "warn"], error: ["error", "bad"]}[$l.result // ""] | if . then {chip: .} else {} end)
                   elif $l.step == "start" and $l.of != "rebase" then {chip: ["waiting", "warn"], waits: $ws} else {} end)
                # A blocked line's sentence (why) and the end of its output, the reason (why) for each test run,
                # a failed or stopped review, an issue that did not return ok or a failed judge or relnotes call,
                # a worktree line's reason (why: how the card took up a kept patch), a lint line's reason (why: each
                # command's result and seconds, `skipped: missing <tool>`, `tools ran as installed`), a NO-GO review's findings (output), a failed test run's failing files (failures) and the end of its output, and a
                # fix's reason: what started it when its line names it (a failed Done-when check, main moved), as the Board labels it.
                + ({why: (if $l.step == "blocked" or ($l.step == "test" and $l.result != "pass") or ($l.step == "issue" and $l.result != "ok")
                      or ($l.step == "review" and ($l.result | IN("fail", "stopped"))) or (($l.step | IN("judge", "relnotes")) and $l.result == "failed") or $l.step == "worktree" or $l.step == "lint" then $l.reason
                      # A test run that left linked test files out (testcap(), testrun.sh), or ran only the changed
                      # cases of its own test files (owncases(), testlist.sh): its list's note (rows.jq) says so.
                      elif $l.step == "test" then ([$l.reason, $l.list.why | select(. != null and . != "")] | if length > 0 then join("\n") else null end)
                      # A grown line of a split kept whole (On, no filed slices on its line): the judge's why and the reason it was kept whole.
                      elif $l.step == "grown" and $l.result == "split" and $l.grown.mode == "on" and $l.grown.filed == null then $l.grown.why else null end),
                    # A GO review's findings too when the judge found one outside the card's change, sorted one to its list or
                    # declined one (an OUTSIDE, SELFHEALS or DECLINED line of its tail, rows.jq).
                    output: (if $l.step == "blocked" or ($l.step == "test" and $l.result != "pass") or ($l.step == "review" and $l.result == "NO-GO") then $l.tail
                      elif $l.step == "review" and ($l.tail // "" | test("(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ")) then $l.tail else null end),
                    failures: (if $l.step == "test" and $l.result != "pass" then $l.failures else null end),
                    # A test run's changed lines no test reached, from its coverage report (uncovered(), testlist.sh).
                    coverage: (if $l.step == "test" then $l.coverage else null end),
                    reason: (if $l.step == "fix" then $l.reason else null end),
                    # A build, fix or rebase line whose Done-when check failed items (rows.jq checkFailed): the Board
                    # names the fix that starts next the reply check's, as the six steps do (rc), and no other one so.
                    checkFailed: $l.checkFailed,
                    # A lint line's gate (rows.jq gate): the Board numbers the lint fix after it as the six steps do.
                    gate: (if $l.step == "lint" then $l.gate else null end),
                    # A lint line's commands, {n, run, result, sec, findings}: the Board shows a row a command in place of the reason.
                    lint: (if $l.step == "lint" and ($l.lintCommands | length) > 0 then $l.lintCommands else null end),
                    # The Board's Hidden tests pill (app-steps.js hiddenPill), as track.py lmore gives it: a Test step's
                    # hidden run, a blocked line's mark that a session read the store (hiddenblocked(), lib/hidden.sh),
                    # and a landed change that is not the one the run checked (hiddenlanded()).
                    hidden: (if $l.step == "test" and ($l.hidden | type) == "object" then $l.hidden else null end),
                    hiddenSeen: (if $l.step == "blocked" and ($l.hidden | type) == "object" and $l.hidden.seen == true then true else null end),
                    landedDiffers: (if $l.step == "landed" and $l.landedDiffers == true then true else null end)}
                   + (if $ws != [] and $l.step != "start" and ($between | not) then {waits: $ws} else {} end)
                   | with_entries(select(.value != null and .value != "")))
                # A step that ran a model: its model, effort, dollars and CLI (the Card Inspector's pills).
                + lmodel($c; $log; $k),
                # The rebuild or port after a landing conflict: a row "back to Build" with its reason, once a rebuild (a
                # wait for room under the cap writes a start line of the rebase before began()'s, caphold(), lib/cardland.sh).
                (if $l.step == "start" and $l.of == "rebase" and ($k > 0 and $log[$k - 1].step == "start" and $log[$k - 1].of == "rebase" | not)
                 then {name: "back to Build", state: "done", sec: null, at: $l.time, chip: [($l | conflictwhy), "warn"]} else empty end)]
           + (if $label == "" or $after == "wait" then [] else [{name: $label, sec: null} + (if $after | IN("pushfail", "pushheld", "issuefail")
               # A failed push or close of the issue: when it was last seen (the last line's time) and why, as the push step says.
               then {state: "failed", at: $last.time, why: $why} | with_entries(select(.value != null and .value != "")) elif $dec then {state: "todo"} else {state: "now"} + lmodelnow($c) end)] end))};

