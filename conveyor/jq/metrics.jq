# METRICS in conveyor.sh: the definitions of a card's measurements and a window's totals (the comment above METRICS there).

    def med: sort | if length == 0 then null else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 end;
    def spread: sort | if length == 0 then {p50: null, p90: null} else {p50: (med | round), p90: (.[([((length * 0.9) | ceil) - 1, 0] | max)] | round)} end;
    def r3: if . == null then null else . * 1000 | round / 1000 end;
    def share(f): if length == 0 then null else (map(select(f)) | length) / length | r3 end;
    def pos($a; $x): $a | bsearch($x) | if . < 0 then -1 - . else . end;
    # A first review's verdict (.) on the card's own change, given $accepted, how many of its findings the judge accepted:
    # a NO-GO whose judge accepted none (each declined or outside) is GO, one with one or more stays NO-GO; with no count
    # ($accepted not a number: no judge, or one that failed or is off), the verdict. The one reader of this rule:
    # firstReviewOwn below and Health's split rate (SPLITM, lib/views.sh, which loads this file) call it.
    def ownverdict($accepted): if . == "NO-GO" and ($accepted | type) == "number" then (if $accepted == 0 then "GO" else "NO-GO" end) else . end;
    # Whether a card row (.) is a split umbrella: the rule Split large issues ends its card closed straight after the
    # split line that filed its slices (splitcheck(), lib/slices.sh). It landed nothing: its slices build the issue.
    # (Not named umbrella: the snapshot has a def of that name, lib/snapshot.sh, that would hide this one there.)
    def splitroot: .step == "closed" and ([.x.log[]? | select(.step != "closed")] | last | .step == "split" and .result == "split");
    # Whether a card row (.) landed: its last line is landed, or closed as already done on main. A card whose issue was
    # closed while it was blocked (x.blockedAt) landed nothing, nor did a split umbrella. The one rule of a landing:
    # totals(), rates(), a card's land, lead and cycle times (cardm()), the cards summary (cards(), lib/views.sh) and the
    # snapshot's runs of an issue, landed rows, branches and picks (lib/snapshot.sh).
    def landed: (.step | IN("landed", "closed")) and .x.blockedAt == null and (splitroot | not);
    # Where a card row (.) came from: the origin its picked line names (x.origin, jq/rows.jq), which the picker works
    # out by the one rule cardorigin() (lib/cardlanes.sh), the lanes on or off. A card picked before picked lines named
    # it is main-red when its name (jq/rows.jq) is its mainRed's, "Main is red (<sha>)", split-slice when it is a split
    # part's noIssue, "Split part of #<n>", else other: its line keeps no more of where it came from. Bug: those cards
    # counted as other. The one reader: rates() byOrigin.
    def origin: .x.origin // (.name | strings // "" | if startswith("Main is red (") then "main-red" elif startswith("Split part of #") then "split-slice" else "other" end);
    # The class a blocked line names (block()'s BLOCKCLASS: "proof check" for a check that proves the change, whose
    # reason starts as a failed session's does; api error, stall or timeout for a failed build session, lib/push.sh
    # failclass()) comes first; else the class is read from the reason.
    def blockclass($yes; $tail; $class): if ($class | type) == "string" then $class elif startswith($yes) then "visible change"
      elif test("prompt is too long"; "i") or ($tail | test("prompt is too long"; "i")) then "prompt too long"
      elif test("exit 124[^0-9]") then "timeout" elif test("changed tests") then "tests failed" elif test("conflict") then "conflict"
      elif test("no change|changed nothing") then "no change" elif startswith("lint:") then "lint" elif test("^(worktree|brief):") then "setup"
      elif startswith("a product check failed") then "product check" elif test("the engine could not"; "i") then "engine error"
      elif test("^(build|fix|rebase|review [0-9]+|review of)[: ]|session failed|review failed|without one clear verdict") then "session failed" else "other" end;
    # The category of blockedSpend (lib/snapshot.sh) a block (.: {reason, class, tail, failed} of a blocked line, as
    # logline() keeps it, jq/rows.jq) counts under, the first that holds: owner-shut (the reason starts with
    # $why.ownshut: OWNSHUT, lib/issues.sh), process-gone (it holds one of $why.gone: GONE and the stopped and stuck
    # reasons of stuckwhy(), lib/stuck.sh), askfile (it holds one of $why.asks: ASKSOWNER, NEEDSOWNER, ASKFILE or a refused
    # ask of askowner(), lib/decision.sh: the session asked the owner), timeout (it holds $why.stall: a build, review or
    # judge session that stalled twice, whatever step's prefix it has), then by its blockclass(): cli-crash (a failed
    # session or an API error, only when the line's spent names the session that failed: block(), lib/push.sh; a review
    # that gave its verdict reads as a failed session by its prefix alone), timeout (a timeout or a stall), no-change,
    # else other.
    def blockcat($why; $yes): (.reason // "") as $r | .failed as $f | (.tail // "") as $t | .class as $c
      | if $r | startswith($why.ownshut) then "owner-shut"
        elif any($why.gone[]; . as $g | $r | contains($g)) then "process-gone"
        elif any($why.asks[]; . as $a | $r | contains($a)) then "askfile"
        elif $r | contains($why.stall) then "timeout"
        else ($r | blockclass($yes; $t; $c)) as $k
          | if $k | IN("session failed", "api error") then (if $f != null then "cli-crash" else "other" end)
            else {timeout: "timeout", stall: "timeout", "no change": "no-change"}[$k] // "other" end end;
    # The spend of card rows (.): how many, their priced dollars over every step of each (metrics.usdKnown: its build,
    # rebuild, reviews, judge calls, fixes, and the failed session its blocked line's spent names) and the steps with no
    # price (metrics.unpriced), so a part sum is never read as the whole. A card of an issue's later run reads its own
    # run (metrics.thisRun): its metrics sum every run of the issue since the last landing (CARDRUNS, lib/snapshot.sh),
    # which would charge an earlier card's spend to it again.
    def spendof: map(.metrics.thisRun // .metrics) | {cards: length, usd: (map(.usdKnown // 0) | add // 0 | . * 10000 | round / 10000), leftOut: (map(.unpriced // 0) | add // 0)};
    # blockedSpend: the cards of $cs that ended blocked: a blocked end, or a closed end whose reason is a shut ($shuts:
    # SHUT, OWNSHUT, ENGSHUT, shut(), lib/issues.sh: a blocked card shut, or a card the owner shut), by blockcat() of
    # the closed line when it is the owner's, else of the card's last blocked line (a shut card's block before the
    # shut). Each category is split into blocked (still blocked or shut) and retried (`retry` took the card again
    # since), with spendof. Every category is there, with 0 cards when none is.
    def blockedspend($cs; $why; $yes; $shuts): [$cs[] | (.reason // "") as $r
        | select(.step == "blocked" or (.step == "closed" and any($shuts[]; . as $s | $r | startswith($s))))
        | ([.x.log[]? | select(.step == "blocked")] | last) as $bl
        | . + {_k: (if .step == "closed" and ($r | startswith($why.ownshut)) then {reason: $r} else $bl // {} end | blockcat($why; $yes))}] as $b
      | ["owner-shut", "askfile", "cli-crash", "timeout", "no-change", "process-gone", "other"]
      | map(. as $k | [$b[] | select(._k == $k)] as $g
          | {key: $k, value: {blocked: ([$g[] | select(.x.retried | not)] | spendof), retried: ([$g[] | select(.x.retried)] | spendof)}})
      | from_entries;
    # splitOutcome: the cards of $gs (each {result: the split verdict in force for them, kept or split; parents: cards
    # that verdict rules, the checked card or a later card of its issue; kids: slice cards it made}) by result: cards
    # (the parents), children (the slice cards), the spend of the parents, of the slices (children) and both (usd,
    # leftOut).
    def splitoutcome($gs): ["split", "kept"]
      | map(. as $v | [$gs[] | select(.result == $v)] as $g | ([$g[].parents[]] | spendof) as $pp | ([$g[].kids[]] | spendof) as $ks
          | {key: $v, value: {cards: $pp.cards, children: $ks.cards, parentUsd: $pp.usd, childUsd: $ks.usd,
              usd: ($pp.usd + $ks.usd | . * 10000 | round / 10000), leftOut: ($pp.leftOut + $ks.leftOut)}})
      | from_entries;
    # The fix sessions and keep-warm pings of card rows $cs, each card's own steps (.steps, in the order of its lines).
    # resume: fixes, resumedFix (the fixes that resumed the review's session: rows.jq keeps a fix step's resumedFix and
    # resumeLost), cold (the other fixes, a new session with the whole brief), resumeLost (the fixes whose resume was
    # lost), resumedFixRate (resumedFix of fixes, null with no fix), warmUsd and coldUsd (the priced dollars of each kind)
    # and leftOut (the fixes with no price). warm: the paid pings (a warm step: a warm line with a usage, rows.jq), each
    # paired with the next fix step of its card: used when that fix has resumedFix, else unused (that fix ran cold, or no
    # fix came: the review said GO, or the loop ended); with usedUsd, unusedUsd and leftOut, as resume's.
    def resumeroll($cs):
      def usd: [.[].usd | numbers] | add // 0 | . * 10000 | round / 10000;
      [$cs[] | [.steps[]? | select(.step | IN("fix", "warm"))] as $s | range($s | length) as $i | $s[$i]
        | if .step == "warm" then .used = ([$s[$i + 1:][] | select(.step == "fix")][0].resumedFix == true) else . end] as $x
      | [$x[] | select(.step == "fix")] as $f | [$f[] | select(.resumedFix == true)] as $w | [$f[] | select(.resumedFix != true)] as $c
      | [$x[] | select(.step == "warm")] as $p | [$p[] | select(.used)] as $u | [$p[] | select(.used | not)] as $n
      | {resume: {fixes: ($f | length), resumedFix: ($w | length), cold: ($c | length), resumeLost: ([$f[] | select(.resumeLost == true)] | length),
          resumedFixRate: ($f | share(.resumedFix == true)), warmUsd: ($w | usd), coldUsd: ($c | usd), leftOut: ([$f[] | select(.usd == null)] | length)},
         warm: {pings: ($p | length), used: ($u | length), unused: ($n | length), usedUsd: ($u | usd), unusedUsd: ($n | usd),
           leftOut: ([$p[] | select(.usd == null)] | length)}};
    # $sw: the samples' wait causes by issue ({"<issue>": [{t, why}]}, t in epoch seconds: sample(), lib/records.sh).
    def cardm($now; $blocks; $st; $sf; $sw; $every; $yes): . as $c | .x.log as $log | ($log[0] // {}) as $p
      | def secs($k): [$log[] | select(.step == $k or .failed == $k) | .took | numbers] | if length == 0 then null else add end;
      ([.steps[] | select(.step == "review" and (.result | IN("fail", "stopped") | not))]) as $rv
      | ([$blocks[] | select(.issue == $c.issue and .end <= $c.startedAt)]) as $before
      | (try ($p.created | fromdate) catch null) as $cr | ($c.startedAt | fromdate) as $pk
      | ($c.x.limit // {before: null, after: null}) as $lim
      | {queueSec: (if $cr == null then null else $pk - $cr end),
         slotSec: (if $cr == null or $cr > $pk then null elif pos($st; $pk + 0.5) - pos($st; $cr - 0.5) == 0 then null
           else (pos($sf; $pk + 0.5) - pos($sf; $cr - 0.5)) * $every end),
         # waitWhy: of that time, the seconds of each cause the samples name for its issue (sample()'s wait).
         waitWhy: (if $cr == null or $cr > $pk then null
           else [$sw[$c.issue | tostring][]? | select(.t >= $cr and .t <= $pk)] | group_by(.why) | map({key: .[0].why, value: (length * $every)}) | from_entries end),
         buildSec: secs("build"), reviewSec: secs("review"), fixSec: secs("fix"), testSec: secs("test"), rebuildSec: secs("rebase"),
         # A landing that met a conflict ran until the rebuild began (the start line of the rebuild): those seconds are
         # landing seconds too, added to those of the landing that landed.
         # A card whose issue was closed while it was blocked (x.blockedAt) landed nothing: the time to its closed line
         # is time waiting on the owner (waitMaxSec), not a landing's, a lead's or a cycle's. Nor is a split umbrella's.
         landSec: ([$log[] | select($c.x.blockedAt == null and ($c | splitroot | not) and (.step | IN("landed", "closed"))) | .took | numbers] | first
           | if . == null then null else . + ([$log[] | select(.step == "start" and .of == "rebase") | .took | numbers] | add // 0) end),
         pushSec: (([$log[] | select(.step == "pushed")] | first) as $pu | ([$log[] | select(.step == "landed")] | first) as $l
           | if $pu != null and $l != null then ($pu.time | fromdate) - ($l.time | fromdate) else null end),
         waitMaxSec: ([($before | max_by(.end) | select(. != null) | ([(.to // $c.startedAt), $c.startedAt] | min | fromdate) - (.end | fromdate)),
             (if $c.step == "blocked" and ($c.x.retried | not) then $now - ($c.x.endAt | fromdate) else empty end),
             (if $c.x.blockedAt != null then ($c.x.endAt | fromdate) - ($c.x.blockedAt | fromdate) else empty end)] | if length == 0 then null else add end),
         leadSec: (if ($c | landed) and $cr != null then ($c.x.endAt | fromdate) - $cr else null end),
         cycleSec: (if $c | landed then ($c.x.endAt | fromdate) - $pk else null end),
         # runSec: the card's pick-up to its end (to now while it is open); fixes and testRuns: its fix and test lines, but for the test line of a step that ran no test (result skipped).
         runSec: ([(($c.x.endAt | if . == null then $now else fromdate end) - $pk), 0] | max),
         fixes: ([$log[] | select(.step == "fix")] | length), testRuns: ([$log[] | select(.step == "test" and .result != "skipped")] | length),
         reviews: ($rv | length), firstReview: ($rv[0].result // null),
         # firstReviewOwn: the first review's verdict on the card's own change (ownverdict), from the count of findings the
         # log's judge accepted (jq/rows.jq logline), none when it did not rule (ran false: no judge, failed or off).
         firstReviewOwn: (($rv[0].result // null) | ownverdict([$log[] | select(.step == "review" and (.result | IN("fail", "stopped") | not))][0].judge
           | if type == "object" and .ran == true then .accepted else null end)),
         findings: (if ($rv | length) == 0 or any($rv[]; .counts == null) then null
           else reduce $rv[].counts as $k ({P0: 0, P1: 0, P2: 0, P3: 0}; with_entries(.value += $k[.key])) end),
         rebuilds: ([$log[] | select(.step == "rebase")] | length), retries: ($before | length),
         blockClass: (if $c.step == "blocked" then ($c.reason | blockclass($yes; $c.tail // ""; [$log[] | select(.step == "blocked")] | last | .class)) else null end),
         # brokeMain: the card whose landing turned main red, as its last test line that found main red names it (verdicts()).
         brokeMain: ([$log[] | select(.step == "test") | .brokeMain | strings] | last),
         depth: $c.x.depth, followups: ($c.x.followups | length), diff: $c.x.diff,
         # A reading lower at the end than at the start means the weekly limit reset during the card: what it took
         # before the reset is not known, so used is null, never a negative figure.
         limit: ($lim + {used: (if $lim.before != null and $lim.after != null and $lim.after >= $lim.before
           then ($lim.after - $lim.before) * 100 | round / 100 else null end)}),
         usd: $c.usd, tokens: (if any($c.steps[]; .unread != null) then null else [$c.steps[] | (.tokens.claude // 0) + (.tokens.codex // 0)] | add // 0 end),
         unpriced: ([$c.steps[] | select(.usd == null)] | length),
         # usdKnown: the dollars of the steps that are priced (what Pulse shows beside the steps not priced);
         # estimate: whether one of them is priced as an estimate.
         usdKnown: ([$c.steps[].usd | numbers] | add // 0 | . * 10000 | round / 10000), estimate: any($c.steps[]; .estimate != null),
         timeline: [$c.steps[] | {step, result, time, sec: (.ran // .sec),
           tokens: (if .unread != null then null else (.tokens.claude // 0) + (.tokens.codex // 0) end), usd,
           model: (.pricedAs // .model), effort, counts, tests, stats, unpriced: (.unpriced // null)} + (if .override == true then {override: true} else {} end)
           + (if .usd != null and .estimate != null then {estimate} else {} end)
           # The cache writes of a review's reviewer (writes) and judge (judgeWrites), {model, write, write1h}, when they
           # wrote any: a Claude reviewer or judge keeps no transcript (--no-session-persistence), so the cache-write
           # alert reads them here.
           + (if .step == "review" and (.usage | type) == "object" and ((.usage.write | numbers // 0) + (.usage.write1h | numbers // 0)) > 0
              then {writes: {model, write: (.usage.write | numbers // 0), write1h: (.usage.write1h | numbers // 0)}} else {} end)
           + (if .judgeWrites then {judgeWrites} else {} end)
           # The route a Claude or Codex session took (session1(), claudereview(), codexreview()): subscription or proxy, when a proxy is set.
           + (if .route then {route} else {} end)
           + (if (.account | type) == "string" and .account != "" then {account} else {} end)
           + (if (.attemptAccounts | type) == "array" and (.attemptAccounts | length) > 1 then {attemptAccounts}
              + (if (.attemptReasons | type) == "array" and (.attemptReasons | length) > 0 then {attemptReasons} else {} end) else {} end)]};
    # The totals of the cards that ended in a window, with the loop and host samples and the pushes of that window.
    # waitMaxSec of a window is every stretch waiting on the owner ($waits: {from, to} in epoch seconds, from a blocked card
    # ending to its issue next being picked, or to now) clipped to the window, $t0 to $t1: a card blocked yesterday
    # and still blocked counts today from midnight, and only the part of a long wait that fell in the window counts.
    def totals($cs; $smp; $pu; $every; $waits; $t0; $t1):
      # A card whose issue was closed while it was blocked (x.blockedAt) landed nothing: it is in cards, not in landed.
      # A landed card's dollars and tokens are those of every run of its issue (runSteps: the runs before a retry too).
      ($cs | map(select(landed))) as $l | ($cs | map(select(.step == "blocked"))) as $b | [$l[] | (.runSteps // .steps)[]] as $ls
      | def tok: (.tokens.claude // 0) + (.tokens.codex // 0);
      {cards: ($cs | length), landed: ($l | length), blocked: ($b | length),
       leadSec: ([$l[].metrics.leadSec | numbers] | spread), cycleSec: ([$l[].metrics.cycleSec | numbers] | spread),
       firstReviewPass: ([$cs[].metrics.firstReviewOwn | strings] | share(. == "GO")),
       findingsPerCard: ([$cs[].metrics.findings | objects | add] | if length == 0 then null else add / length | r3 end),
       followupRate: ($l | share(.metrics.followups > 0)), blockRate: ($cs | share(.step == "blocked")),
       blocks: ($b | group_by(.metrics.blockClass) | map({key: .[0].metrics.blockClass, value: length}) | from_entries),
       rebuildRate: ($cs | share(.metrics.rebuilds > 0)),
       # The test failures by verdict (mainred.sh verdicts()): card, main, slow or flaky; and mainSec,
       # the seconds the runs of failing cases on main took, the time that check cost: those of the test lines and of the
       # waits for main (rows.jq: a start line's mainSec).
       testFailures: ([$cs[].x.log[] | select(.step == "test")] as $t | [$t[].verdicts[]?.verdict] as $v
         | {card: ($v | map(select(. == "card")) | length), main: ($v | map(select(. == "main")) | length),
            slow: ($v | map(select(. == "slow")) | length), flaky: ($v | map(select(. == "flaky")) | length), mainSec: ([$cs[].x.log[].mainSec | numbers] | add // 0)}),
       # The dollars are those of the priced steps; leftOut counts the steps with no price (each says why in the
       # timeline of its card), so a figure with steps left out is never read as complete. The tokens are those of
       # the steps whose usage was read; tokensLeftOut counts the steps whose usage was not (unread: their tokens are
       # missing, not 0). By model, a priced step is split between the models that ran it (pricedBy); an unpriced
       # one counts under the model its line names. estimate counts the priced steps priced as an estimate (the figure
       # is then shown as one).
       perLanded: (if ($l | length) == 0 then null else ($l | length) as $n | {
         usd: ([$ls[].usd | numbers] | add // 0 | . / $n * 10000 | round / 10000), leftOut: ([$ls[] | select(.usd == null)] | length),
         estimate: ([$ls[] | select(.usd != null and .estimate != null)] | length),
         tokens: (([$ls[] | select(.unread == null) | tok] | add // 0) / $n | round), tokensLeftOut: ([$ls[] | select(.unread != null)] | length),
         byModel: ([$ls[] | select(.step != "test") | (.usd != null and .estimate != null) as $e | (.unread != null) as $u
             # An unread step's tokens are only part of what it used: left out of its model's tokens, as of the total's.
             # k: the step kind, so each model names the kinds it ran (steps, sorted).
             | .step as $k | if (.pricedBy | type) == "object" then .pricedBy | to_entries[] | {m: .key, k: $k, usd: .value.usd, tokens: (if $u then null else .value.tokens end), e: $e}
               else {m: (.pricedAs // .model // "no model"), k: $k, usd: null, tokens: (if .unread != null then null else tok end), e: false} end]
           | group_by(.m) | map({key: .[0].m, value: {
           usd: ([.[].usd | numbers] | add // 0 | . / $n * 10000 | round / 10000), leftOut: (map(select(.usd == null)) | length), estimate: (map(select(.e)) | length),
           tokens: ([.[].tokens | numbers] | add // 0 | . / $n | round), tokensLeftOut: (map(select(.tokens == null)) | length),
           steps: (map(.k) | unique)}}) | from_entries)} end),
       waitMaxSec: ([$waits[] | [([.from, $t0] | max), ([.to, $t1] | min)] | select(.[1] > .[0]) | .[1] - .[0]] | add // 0),
       limitPerCard: ([$cs[].metrics.limit.used | numbers] | med),
       loop: (if ($smp | length) == 0 then null else {samples: ($smp | length),
         utilisation: ([$smp[] | select((.cap | type) == "number" and .cap > 0) | .slots / .cap] | if length == 0 then null else add / length | r3 end),
         slotsMax: ([$smp[].slots] | max),
         idleSec: ([$smp[] | select(.slots == 0 and (.queued | type) == "number")] | if length == 0 then null else map(select(.queued > 0)) | length * $every end),
         idleUnreadSec: ([$smp[] | select(.slots == 0 and (.queued | type) != "number")] | length * $every),
         heldSec: ([$smp[] | select(.state != "running" and (.cap | type) == "number" and .slots < .cap)] | length * $every)} end),
       pushes: {ok: ([$pu[] | select(.step == "pushed") | .head // .time] | unique | length), failed: ([$pu[] | select(.step == "push" and .result != "stopped")] | length),
         sec: ([$pu[] | select(.step == "pushed")] | group_by(.head // .time) | map(.[0].sec | numbers) | spread),
         failSec: ([$pu[] | select(.step == "push" and .result != "stopped") | .sec | numbers] | spread)},
       host: (if ($smp | length) == 0 then null else {loadMax: ([$smp[].load | numbers] | max), memUsedMaxKb: ([$smp[].memUsedKb | numbers] | max),
         diskFreeMinKb: ([$smp[].diskFreeKb | numbers] | min)} end)};
    # The figures by running hour (metrics.rates): h24 (the current clock hour and the 23 before it, a bucket an hour)
    # and d7 (today and the 6 days before it, a bucket a local day), each with prev, the same period before it; and
    # heat, the 7 days by hour. An hour is a clock hour of local time. A running hour is one in which a card landed or
    # a step ran, priced or not, the current hour as a whole one; every other hour is idle and in no rate, and a bucket
    # with no running hour has null rates. A step that ran is a model step (build, rebase, review, whole, judge, seats, split, fix, warm) or
    # a test with seconds, less its wait for a test slot, at the times it waited (waitAt: rows.jq), else at its start
    # (bug: the wait was always taken from its start, so a run, a wait and a run read as one run at the end); a test that did not run (skipped, no seconds) and every other
    # line run no hour. A step's seconds end at its line's time, a test's at its runEnd when it has one, not later (bug: a
    # failed test's line is written after the check of the failure on main, so its run read as hours later than it ran).
    # For whole, ran is the duration. A failed checkout (ran: false) runs no hour. Without a duration, count only
    # the end hour: sec can include days since the parent's last line.
    # A step's dollars are spread evenly over its seconds, to its end (all in the hour of its end when it has no seconds), each
    # hour's part uncut. A window's usd is its hours' sum cut to 4 places; its buckets', byStep's and byOrigin's are cut
    # so that they add up to it (r4parts: largest remainder). Bug: each hour's part was cut first, so a window that held
    # 60% of a $0.0001 step counted all of it; a step
    # running now (a belt card's live step) from its start to now, with its dollars so far: a model step or a test,
    # after a start line of it with no waitFor, its live record with no cli and no waitFor (a card that waits for room
    # under the cap, for the release, for the landing turn, for its seat's CLI or for a test slot runs no hour). A step
    # with no price adds no dollars and 1 to leftOut of the hour of its end, one priced as an estimate 1 to estimate. A rate is a sum over the
    # running hours, null with none. byStep: build (a rebuild too), review, judge (whole-feature reviews, whole,
    # the judge of a review as a separate step, Pick settings calls, seats, and Split large issues calls,
    # split lines with sec: rows.jq) and
    # fix (a keep-warm ping too: a warm line with a usage, rows.jq, keeps warm the session the fix resumes); a test runs no model. byOrigin (h24 and d7, not prev): the cards, landed, blocked and usd of each card origin.
    # Only the 14 days from $t0p are read.
    # $cs: every card (the retried ones too), with its metrics and its runs' sums; $laterk: the cards a later run of their
    # issue follows, as an object keyed by card ({"<card>": true}); $now; $t0w, $t0p: the midnights that start the 7 days
    # and the 7 before them; $week, $prevw: totals() of those two; $cardusd: the rule cardusd in force (null when off).
    def rates($cs; $laterk; $smp; $pu; $every; $waits; $now; $t0w; $t0p; $week; $prevw; $cardusd):
      def hstart: floor | . - ((. + ((localtime | mktime) - .)) % 3600);
      def r4: . * 10000 | round / 10000;
      # r4parts: an array of dollars, each cut to 4 places so that they add up to their sum cut to 4 places: each is cut
      # down, then the ones that lost the most are cut up, a ten-thousandth each, till they do (the first one on a tie).
      def r4parts: map(. * 10000 * 1000000 | round / 1000000) as $u | ($u | map(floor)) as $f
        | ([((add // 0) * 10000 | round) - ($f | add // 0), 0] | max) as $k
        | ([range($u | length)] | sort_by($f[.] - $u[.]) | .[:$k]) as $up
        | [range($u | length) as $i | ($f[$i] + (if any($up[]; . == $i) then 1 else 0 end)) / 10000];
      def lday: strflocaltime("%Y-%m-%d");
      ($now | hstart) as $h0 | ($t0p | hstart) as $hp
      # Past cards can still have a paid hiddenauthor call.
      | {build: "build", rebase: "build", review: "review", whole: "judge", judge: "judge", seats: "judge", split: "judge", grown: "judge", fit: "judge", hiddenauthor: "judge", relnotes: "judge", fix: "fix", warm: "fix"} as $kind
      # Each hour a step that ran in the stretches $iv ([[<from>, <to>], ...], oldest first) ran in, with the share of its
      # seconds in it; with no seconds, all in the hour of its end.
      | def spans($iv): ($iv | map(.[1] - .[0]) | add) as $t
          | if $t <= 0 then {h: ($iv[-1][1] | hstart), f: 1}
            else [$iv[] | . as [$b, $e] | range([($b | hstart), $hp] | max; $e; 3600) as $h | {h: $h, o: (([$h + 3600, $e] | min) - ([$h, $b] | max))}
              | select(.o > 0)] | group_by(.h)[] | {h: .[0].h, f: (map(.o) | add / $t)} end;
        # The stretches a step from $b to $e ran in: the time between its waits for a test slot $w (its waitAt), null
        # when it has none or they leave none.
        def runs($b; $e; $w): if ($w | type) != "array" then null else
            reduce ($w | sort_by(.[0]))[] as $x ({at: $b, iv: []}; if $x[1] <= .at or $x[0] >= $e then .
              else (if $x[0] > .at then .iv += [[.at, $x[0]]] else . end) | .at = $x[1] end)
            | (if .at < $e then .iv + [[.at, $e]] else .iv end) | if . == [] then null else . end end;
        def ran: if .step == "whole" then .ran != false else $kind[.step] != null or .step == "test" end;
      ([$cs[] | origin as $o | .card as $cd | (.steps[] | select(ran)
          | ((if .step == "whole" then .ran else .ran // .sec end) | if type == "number" then . else 0 end) as $all
          | ($all - (.wait | numbers // 0) | if . > 0 then . else 0 end) as $sec
          | select(.step != "test" or ($sec > 0 and .result != "skipped")) | (.time | fromdate) as $e | ([(.runEnd | numbers), $e] | min) as $re
          | {e: $e, iv: (runs($re - $all; $re; .waitAt) // [[$re - $sec, $re]]), usd, est: (.usd != null and .estimate != null), k: .step, o: $o, c: $cd}),
        # A live step whose usage was read and could not be priced has no price; one with nothing read yet has spent
        # nothing. Its start is read from its live file, not from the checked records: one that is no time is left out.
        (select(.result == "" and (.live | type) == "object" and (.live | ran) and .live.cli == null and .live.waitFor == null
            and (.live.step as $s | .x.log // [] | last | type == "object" and .step == "start" and .of == $s and .waitFor == null))
          | .live | (try (.at | fromdate) catch null) as $b | select($b != null)
          | {e: $now, iv: [[$b, $now]], usd: (if .usd == null and .usage != null then null else .usd // 0 end), est: false, k: .step, o: $o, c: $cd})]
        | map(select(.e >= $t0p))) as $steps
      | [$cs[] | select(.x.endAt != null) | (.x.endAt | fromdate) as $e | select($e >= $t0p) | . + {_h: ($e | hstart), _d: ($e | lday)}] as $ended
      | reduce (($steps[] | . as $s | [spans($s.iv)] as $sp
            | ($sp[] | {h, run: 1, k: $kind[$s.k], o: $s.o, usd: (if $s.usd == null then 0 else .f * $s.usd end)}),
            {h: ($s.e | hstart), left: (if $s.usd == null then 1 else 0 end), est: (if $s.est then 1 else 0 end)}),
          ($ended[] | select(landed) | {h: ._h, landed: 1})) as $x
        ({}; ($x.h | tostring) as $key | .[$key].usd += ($x.usd // 0) | .[$key].run += ($x.run // 0) | .[$key].landed += ($x.landed // 0)
          | .[$key].leftOut += ($x.left // 0) | .[$key].estimate += ($x.est // 0)
          | if $x.k != null and ($x.usd // 0) != 0 then .[$key].by[$x.k] += $x.usd else . end
          | if $x.o != null and ($x.usd // 0) != 0 then .[$key].org[$x.o] += $x.usd else . end) as $tab
      | [range($hp; $h0 + 1; 3600) as $h | ($tab[$h | tostring] // {}) as $t
          | {h: $h, day: ($h | lday), hour: ($h | strflocaltime("%H") | tonumber), usd: ($t.usd // 0), running: (($t.run // 0) + ($t.landed // 0) > 0),
             landed: ($t.landed // 0), leftOut: ($t.leftOut // 0), estimate: ($t.estimate // 0), by: ($t.by // {}), org: ($t.org // {})}] as $hrs
      | def fig($hs): ($hs | map(select(.running)) | length) as $rh | ($hs | map(.landed) | add // 0) as $n | ($hs | map(.usd) | add // 0) as $u
          | {runningHours: $rh, landed: $n, usd: ($u | r4), leftOut: ($hs | map(.leftOut) | add // 0), estimate: ($hs | map(.estimate) | add // 0),
             cardsPerHour: (if $rh == 0 then null else $n / $rh | r3 end), usdPerHour: (if $rh == 0 then null else $u / $rh | r4 end),
             perLandedUsd: (if $n == 0 then null else $u / $n | r4 end)};
        # A window: $n hours, its hour rows $hs, its buckets $bk ({hs, cs}: their hour rows and the cards that ended in
        # them), the cards that ended in it and their totals; $full: the current period, else the one before it.
        def window($n; $hs; $bk; $cards; $tot; $full):
          ($cards | map(select(landed))) as $l | fig($hs) as $f | ["build", "review", "judge", "fix"] as $ks
          | ($ks | map(. as $k | $hs | map(.by[$k] // 0) | add // 0)) as $bu | ($bu | r4parts) as $bp
          | ([$bk[] | .hs | map(.usd) | add // 0] | r4parts) as $kp
          | {hours: $n} + $f + {totals: $tot,
             byStep: ([range($ks | length) as $i
               | {key: $ks[$i], value: {usd: $bp[$i], perLandedUsd: (if $f.landed == 0 then null else $bu[$i] / $f.landed | r4 end)}}] | from_entries),
             landedAfter: ($l | {"1": (map(select(.reviews == 1)) | length), "2": (map(select(.reviews == 2)) | length),
               "3": (map(select(.reviews == 3)) | length), more: (map(select(.reviews > 3)) | length)}),
             buckets: [range($bk | length) as $i | $bk[$i] | {start: (.hs[0].h | todate)} + (.cs as $c | fig(.hs) | .usd = $kp[$i]
               | if $full and .runningHours == 0 then . + {cycleSec: null, firstReviewPass: null, blockRate: null}
                 elif $full then . + {cycleSec: ([$c[] | select(landed) | .metrics.cycleSec | numbers] | spread | .p50),
                   firstReviewPass: ([$c[].metrics.firstReview | strings] | share(. == "GO")), blockRate: ($c | share(.step == "blocked"))}
                 else {runningHours, cardsPerHour, usdPerHour} end)]}
          + (if $full then {stepSec: ({slotWait: "slotSec", build: "buildSec", review: "reviewSec", fix: "fixSec", tests: "testSec", landing: "landSec",
              toPush: "pushSec", queue: "queueSec"} | map_values(. as $k | [$l[].metrics[$k] | numbers] | spread)),
              # byOrigin: each origin (origin, above) with its cards (a line of its record in the window, its picked
              # or worktree line too, or dollars in it: a step running now), landed and blocked (the cards that
              # ended in it), and usd (its part of the window's hours, so the origins add up to the window's usd).
              byOrigin: (($hs[0].h // $now) as $ws | ([$steps[] | select(.e >= $ws and .usd != 0) | .c] | INDEX(.)) as $spent
                | [$cs[] | select($spent[.card | tostring] != null or any(.x.log[]?; ((.time | fromdate?) // 0) >= $ws)) | origin] as $in
                | ["github-issue", "split-slice", "review-followup", "main-red", "release-fix", "other"] as $os
                | ($os | map(. as $o | $hs | map(.org[$o] // 0) | add // 0) | r4parts) as $op
                | [range($os | length) as $i | $os[$i] as $o | {key: $o, value: {cards: ([$in[] | select(. == $o)] | length),
                    landed: ($l | map(select(origin == $o)) | length), blocked: ($cards | map(select(.step == "blocked" and origin == $o)) | length),
                    usd: $op[$i]}}] | from_entries)} else {} end);
        # The 5 cards with the most dollars (those of every run of the issue) among the cards with a step that ended from $c0 to $c1.
        def costly($c0; $c1): [$cs[] | select($laterk[.card | tostring] | not) | select(any((.runSteps // .steps)[]; (.time | fromdate) as $t | $t >= $c0 and $t < $c1))]
          | sort_by(-(.metrics.usdKnown // 0)) | .[:5]
          | map({card, issue, title, state: (if .x.retried then "retried" elif .result == "" then "on the belt" else .step end),
              verdict: ([(.runSteps // .steps)[] | select(.step == "review")] | last | .result // null), round: .reviews, reviews: (.runReviews // .reviews),
              fixes: (.runFixes // .metrics.fixes), rebuilds: .metrics.rebuilds, runs: .metrics.runs, usdKnown: .metrics.usdKnown,
              notPriced: .metrics.unpriced, estimate: .metrics.estimate});
        def inn($a; $b): map(select((.time | fromdate) as $t | $t >= $a and $t < $b));
      ($h0 - 82800) as $c24
      | ($hrs | map(select(.h >= $c24))) as $hs24 | ($hrs | map(select(.h >= $c24 - 86400 and .h < $c24))) as $hp24
      | [$ended[] | select(._h >= $c24)] as $e24 | [$ended[] | select(._h >= $c24 - 86400 and ._h < $c24)] as $ep24
      | ($hrs | map(select(.h >= $t0w))) as $hs7 | ($hrs | map(select(.h < $t0w))) as $hp7
      | [$ended[] | select(._h >= $t0w)] as $e7 | [$ended[] | select(._h < $t0w)] as $ep7
      | def hourly($hs; $cards): [$hs[] as $x | {hs: [$x], cs: [$cards[] | select(._h == $x.h)]}];
        def daily($hs; $cards): [$hs | group_by(.day)[] as $g | {hs: $g, cs: [$cards[] | select(._d == $g[0].day)]}];
      ($hs7 | group_by("\(.day) \(.hour)") | map({key: "\(.[0].day) \(.[0].hour)", value: {landed: (map(.landed) | add), running: any(.[]; .running)}}) | from_entries) as $hm
      | {h24: (window(24; $hs24; hourly($hs24; $e24); $e24; totals($e24; $smp | inn($c24; $now + 1); $pu | inn($c24; $now + 1); $every; $waits; $c24; $now); true)
           + {costly: costly($c24; $now + 1), cardUsdLimit: $cardusd,
              prev: window(24; $hp24; hourly($hp24; $ep24); $ep24; totals($ep24; $smp | inn($c24 - 86400; $c24); $pu | inn($c24 - 86400; $c24); $every; $waits; $c24 - 86400; $c24); false)}),
         d7: (window(168; $hs7; daily($hs7; $e7); $e7; $week; true)
           + {costly: costly($t0w; $now + 1), cardUsdLimit: $cardusd, prev: window(168; $hp7; daily($hp7; $ep7); $ep7; $prevw; false)}),
         # An hour that has not come yet has landed and running null.
         heat: [$hs7 | map(.day) | unique[] as $d | range(0; 24) as $hr | $hm["\($d) \($hr)"] as $x
           | {day: $d, hour: $hr, landed: (if $x == null then null else $x.landed end), running: (if $x == null then null else $x.running end)}]};

