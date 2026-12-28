#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Standalone jq definitions for the four historical panels (landed, metrics, cost, declined) and shared helpers,
# sourced lazily by panels_jq_init() in dashboard_panels.sh so dashboard_panels.sh stays under the file-size limit.
_PANELS_HISTORY_DEFS_JQ='
  def total: if length == 0 then 0 elif any(. == null) then null else add * 10000 | round / 10000 end;
  # A project'"'"'s GOs of first reviews, whole: its cost.firstGoCount, or from an older snapshot its share (to 3 places) of firstGoOf rounded whole (0.14 of 559 is 78); null with none.
  def gocount: if (.firstGoOf | type) == "number" and .firstGoOf > 0 and (.firstGo | type) == "number" then (.firstGoCount | numbers) // (.firstGo * .firstGoOf | round) else null end;
  # The dollars per landed card of the records read: each project'"'"'s cost.perLanded weighed by its landed cards (landedAfter), to 4 places; null with none, or a project with landings and no figure. perlandedest: how many priced steps of that figure are estimates, of the projects its average holds alone (Cost and Metrics alike).
  def perlanded: [.[] | {n: (.snap.cost.landedAfter | add), usd: .snap.cost.perLanded} | select(.n > 0)] | if length == 0 or any(.usd == null) then null else (map(.usd * .n) | add) / (map(.n) | add) * 10000 | round / 10000 end;
  def perlandedest: [.[].snap.cost | select((.landedAfter | add) > 0) | .perLandedEstimate | numbers] | add // 0;
  def issueKey: (if (.issueKey | type) == "string" and .issueKey != "" then .issueKey
    elif (.issue | type) == "number" and .issue > 0 then "#\(.issue)"
    else null end);
  def link($r): if (type == "object" and has("issueUrl")) then (if (.issueUrl | type) == "string" and .issueUrl != "" then .issueUrl else null end)
    elif $r.repoUrl != null and (.issue | type) == "number" and .issue > 0 then "\($r.repoUrl)/issues/\(.issue)"
    else null end;
  # repoUrl too: a card with no GitHub issue (a main-red fix, a Tests page card) has no url to take the repository
  # from, and its review'"'"'s file paths link to their lines in it (the page'"'"'s repoOf).
  def tag($r): . + {repo: $r.repo, repoUrl: ($r.repoUrl // null), url: link($r)}
    + (issueKey as $k | if $k != null then {issueKey: $k} else {} end);
  # A card whose track the page draws carries the rule Skip the Test step of its own project (the snapshot'"'"'s
  # testSkip): true, false, or null when the snapshot does not say (from an older engine).
  def skips($r): . + {testSkip: ($r.snap.testSkip | if type == "boolean" then . else null end)};
  # From the first pick-up of the work of the card to its landing: totalSec of the snapshot, else the time in its card id.
  def took: (.totalSec | numbers) // (try ((.card | capture("^c(?<d>[0-9]{8}T[0-9]{6})-").d | strptime("%Y%m%dT%H%M%S") | mktime) as $s
    | ((.time | fromdate) - $s) | select(. >= 0)) catch null) // null;
  # The weekly limit at its reset, at the pace of the last 24 hours (the limit is the machine one, so every record
  # counts): ptsPerHour is the limitPts24h of every record (snapshot metrics.projection) over the hours of the 24 to
  # $nowt in which a bucket of any record (metrics.rates.h24) is a running hour, each hour counted once; every hour
  # ahead counts as a running hour. hoursToReset is the hours from $nowt to the limit resetsAt, and projectedPct the
  # usedPct plus ptsPerHour times hoursToReset, 100 at most. Each is null when the usedPct is null or no hour ran.
  def limproj($R; $l; $nowt):
    ([$R // [] | .[] | .snap.metrics.rates.h24.buckets? | arrays | .[] | objects | select((.runningHours | numbers) > 0)
      | .start | strings | fromdate? | select(. > $nowt - 86400 and . <= $nowt)] | unique | length) as $rh
    | (($l | objects | .usedPct | numbers) // null) as $u
    | (($l | objects | .resetsAt | strings | fromdate?) // null) as $at
    | if $u == null or $rh == 0 then {ptsPerHour: null, projectedPct: null, hoursToReset: null}
      else ([$R[] | .snap.metrics.projection.limitPts24h? | numbers] | add // 0) / $rh as $p
        | (if $at == null then null else [($at - $nowt) / 3600, 0] | max end) as $h
        | {ptsPerHour: ($p * 10000 | round / 10000), projectedPct: (if $h == null then null else [$u + $p * $h, 100] | min | . * 10 | round / 10 end),
           hoursToReset: (if $h == null then null else $h * 1000 | round / 1000 end)} end;
  # sliced: the card has filed the slices of its split, as GitHub issues (split.filed) or as cards with no GitHub
  # issue (split.cards, with filed []), as halt() and Landed today read them.
  def sliced: any(.split | objects | (.filed, .cards); type == "array" and length > 0);
  def issueIndex: reduce ([.snap.belt, .snap.landed, (.snap.queue | objects | .order, .holding, .waiting)]
      | .[] | arrays | .[] | objects | select((.issue | type) == "number" and .issue > 0)) as $x ({};
      if has($x.issue | tostring) then . else .[($x.issue | tostring)] = $x end);
  def withFollowupMeta($idx):
    if (.followups | type) == "array" and (.followups | length) == 1 and (.followups[0] | type) == "number" and .followups[0] > 0 then
      ($idx[(.followups[0] | tostring)] // null) as $ref
      | if $ref == null then . else
          (if has("followupKey") then {} else ($ref | issueKey | if . != null then {followupKey: .} else {} end) end) as $fk
          | (if has("followupUrl") or ($ref | has("issueUrl") | not) then {}
             else {followupUrl: (if ($ref.issueUrl | type) == "string" and $ref.issueUrl != "" then $ref.issueUrl else null end)} end) as $fu
          | . + $fk + $fu end
    else . end;
  def landed_cards($R): $R // [] | map(. as $r | ($r | issueIndex) as $idx | .snap.landed[] | tag($r) | skips($r) | withFollowupMeta($idx) | . + {tookSec: took, sliced: sliced}) | sort_by(.time) | reverse;
  def panel_landed($R; $cerr; $landed): if $R == null then {error: $cerr, data: null} else {error: null, data: {day: $R[0].snap.day, cards: $landed,
    count: ([$R[].snap.landedCount] | if all(.[]; type == "number") then add // 0 else null end), byRepo: ($R | map({key: .repo, value: {count: (.snap.landedCount | numbers // null)}}) | from_entries)}} end;
  # Declined: the declined list of every record (lines: the declined of its snapshot; rest: its declinedRest; none from an
  # older snapshot), newest first; review: the time of the review a line was declined in (its Reviewed lines fold).
  def panel_declined($R; $cerr): if $R == null then {error: $cerr, data: null} else {error: null, data: ({lines: "declined", rest: "declinedRest"} | map_values(. as $k
       | $R | map(. as $r | .snap[$k] | arrays | .[] | objects | tag($r)
       | {repo, repoUrl: ($r.repoUrl // null), id, time, card, issue, name: (.name // null), url, finding, by, why, built: (.built // null), dismissed: (.dismissed // null), round: (.round // null), findings: (.findings // null), review: (.review | strings // null)}) | sort_by(.time) | reverse))
       # heals: the self-heals list of each record that has one (the snapshot'"'"'s selfheals), its entries tagged; live and docs entries fill heal via healof (HEALOFJQ).
       # days: the rules.healsdays of the record, the days an entry stays unseen before it leaves the list (null when it has none).
       # dropped: the entries that left the list (its dropped record), each with its issue link (url) and left, the time it left.
       # droppedTotal: the count of dropped entries before capping (null on an older snapshot or a malformed value).
       + {heals: [$R[] | . as $r | .snap.selfheals | objects | {repo: $r.repo, repoUrl: ($r.repoUrl // null), readAt: ($r.readAt // null), sorted: (.sorted // null), areas: (.areas // []),
           days: ($r.snap.control.rules.healsdays // null), check: (.check // null), fix: (.fix // null), fixable: (.fixable // null), stepModels: (.stepModels // null), settings: ($r.snap.control.heals // null), seats: (($r.snap.modelSettings | objects | {reviewer, builder}) // null), ssot: (.ssot // null),
           fallbacks: (.fallbacks // null), guards: (.guards // null),
           entries: [.entries[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), heal: healof,
             from: (.from // null), seen: (.seen // null), sightings: (.sightings // null), expired: (.expired // null), file: (.file // null), check: (.check // null), fix: (.fix // null)}],
           batched: (.batched | objects // {}),
           docs: (.docs | objects | {areas: (.areas // []), batched: (.batched | objects // {}), entries:[.entries[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), heal: healof}]}) // {areas: [], batched: {}, entries: []},
           dropped: [.dropped[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), dropped: (.dropped // null), expired: (.expired // null), left: ((.dropped | objects | .time) // null), seen: (.seen // null), check: (.check // null), fix: (.fix // null)}],
           droppedTotal: (.droppedTotal | if type == "number" and . >= 0 and . == floor then . else null end)}]}} end;
  def panel_cost($R; $cerr; $lim): if $R == null and $lim.limit == null then {error: "Nothing could be read. Cards: \($cerr). Usage: \($lim.error).", data: null}
     else {error: null, data: {
       cards: (if $R == null then null else
         {day: $R[0].snap.day, todayTokens: ([$R[].snap.cost.todayTokens] | total), todayUsd: ([$R[].snap.cost.today] | total), weekUsd: ([$R[].snap.cost.week] | total),
          landedAfter: ([$R[].snap.cost.landedAfter | to_entries[]] | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) | from_entries),
          perLandedUsd: ($R | perlanded),
          # firstGoCount: every project'"'"'s GOs of first reviews (gocount) added, the count the page'"'"'s percent is of, as a share to 3 places is not exact (125 of 1004 is 0.125); firstGo: their share of all reviewed landings, to 3 places; null with none.
          firstGoCount: ([$R[].snap.cost | gocount | numbers] | if length == 0 then null else add end), firstGo: ([$R[].snap.cost | select(gocount != null)] | if length == 0 then null else (map(gocount) | add) / (map(.firstGoOf) | add) * 1000 | round / 1000 end),
          firstGoOf: ([$R[].snap.cost.firstGoOf | numbers] | add // 0),
          unpricedSteps: ([$R[].snap.cost.unpricedSteps] | add),
          # The figures above are the dollars of the priced steps: how many steps each leaves out, and which and why
          # (null from a snapshot from before it said so: there a figure with an unpriced step is null instead).
          todayLeftOut: ([$R[].snap.cost.todayLeftOut | numbers] | add // 0), weekLeftOut: ([$R[].snap.cost.weekLeftOut | numbers] | add // 0),
          perLandedLeftOut: ([$R[].snap.cost.perLandedLeftOut | numbers] | add // 0),
          # How many of the priced steps of each figure are priced as an estimate: the figure is then shown as one.
          todayEstimate: ([$R[].snap.cost.todayEstimate | numbers] | add // 0), weekEstimate: ([$R[].snap.cost.weekEstimate | numbers] | add // 0),
          perLandedEstimate: ($R | perlandedest),
          # The figures of each project on its own, shown in place of the sums when the page is filtered to one project.
          byRepo: ($R | map({key: .repo, value: (.snap.cost | {todayUsd: .today, todayTokens, weekUsd: .week, perLandedUsd: .perLanded, landedAfter, firstGo: (.firstGo | numbers // null), firstGoCount: gocount, firstGoOf: (.firstGoOf | numbers // 0), unpricedSteps,
            todayLeftOut: (.todayLeftOut | numbers // 0), weekLeftOut: (.weekLeftOut | numbers // 0), perLandedLeftOut: (.perLandedLeftOut | numbers // 0),
            todayEstimate: (.todayEstimate | numbers // 0), weekEstimate: (.weekEstimate | numbers // 0), perLandedEstimate: (.perLandedEstimate | numbers // 0)})}) | from_entries),
          unpriced: (if any($R[]; .snap.cost.unpriced | type != "array") then null
            else [$R[] as $r | $r.snap.cost.unpriced[] | tag($r) | {repo, card, issue, url, step, time, why} + (if .name then {name} else {} end)] end),
          # Every card with a step in the 7 days, the rows of each record in its own order (the one worked on last
          # first); null when the snapshot of a record is from before it carried the rows.
          perCard: (if any($R[]; .snap.cost.cards | type != "array") then null
            else [$R[] as $r | $r.snap.cost.cards[] | tag($r) | {repo, card, issue, title, url, state, runs, todayUsd: .today, weekUsd: .week,
              todayEstimate: (.todayEstimate | numbers // 0), weekEstimate: (.weekEstimate | numbers // 0)} + (if .name then {name} else {} end)] end),
          # The cards of the rule Pick settings by group and builder choice, the rows of each record with its repo; null when the
          # snapshot of a record is from before it carried them.
          picks: (if any($R[]; .snap.cost.picks | type != "array") then null else [$R[] as $r | $r.snap.cost.picks[] | {repo: $r.repo} + .] end),
          # Each record whose engine runs the judge replay study: its repoUrl, its last replay (null when none ran; each finding
          # where the two differ with its issue url, link) and its judge settings, whose models the replay can be asked on.
          replays: [$R[] as $r | select($r.snap.cost | has("replay")) | {repo: $r.repo, repoUrl: ($r.repoUrl // null), last: ($r.snap.cost.replay | if type == "object" and (.differ | type) == "array" then .differ |= map(if type == "object" then . + {url: link($r)} else . end) else . end), judge: ($r.snap.modelSettings.judge // null)}]} end),
       costAlerts: [$R[]? as $r | $r.snap.cost.alerts[]? | tag($r)],
       cardsError: $cerr,
       sessions: (if $lim.limit == null then null else {todayUsd: $lim.limit.today.spentUsd, todayComplete: ($lim.limit.today.complete // false), outside: $lim.limit.outside, outsidePartial: $lim.limit.outsidePartial,
         buildCosts: [$R[]?.snap.cost.outside], weekUsd: ($lim.limit.cost.week // null)} end),
       sessionsError: $lim.error}} end;
  # What Conveyor measured: the totals of each record for today, the 7 days and the 7 before them, each of the 7
  # days and the slots of today by hour, and every card of the 7 days with its own measurements; cards null when the
  # snapshot of a record is from before it carried them (and prev, days and slots null from one before those).
  # rates and projection: the sums by running hour of the snapshot (metrics.rates, metrics.projection), for the
  # sections of the panel; null from a snapshot from before them.
  # toReset: the cards and dollars of each record to the limit reset, at its h24 rates (null where one is null).
  def panel_metrics($R; $cerr; $lim; $at): if $R == null then {error: $cerr, data: null} else limproj($R; $lim.limit; $at | fromdate) as $lp | {error: null, data: {
       records: [$R[] | {repo, today: (.snap.metrics.today // null), week: (.snap.metrics.week // null), prev: (.snap.metrics.prev // null),
         days: (.snap.metrics.days // null), slots: (.snap.metrics.slots // null), reviewerRates: (.snap.reviewerRates | arrays // null),
         guardWindows: ((.snap.metrics.guardWindows | arrays) // []),
         rates: (.snap.metrics.rates | objects // null), projection: (.snap.metrics.projection | objects // null),
         toReset: ((.snap.metrics.rates.h24? // null) as $h | (($h | objects | .cardsPerHour | numbers) // null) as $c
           | (($h | objects | .usdPerHour | numbers) // null) as $d
           | {cards: (if $lp.hoursToReset == null or $c == null then null else $c * $lp.hoursToReset | . * 100 | round / 100 end),
              usd: (if $lp.hoursToReset == null or $d == null then null else $d * $lp.hoursToReset | . * 100 | round / 100 end)})}],
       # limitHistory: none from a limit part read before its reset passed (a --publish before the next cycle reuses it): its readings are the week before.
       limitProjection: $lp, limitHistory: (($lim.limit | objects | if (.resetsAt | strings | fromdate? // null) as $r | $r != null and $r <= ($at | fromdate) then [] else .history | arrays end) // null),
       cards: (if any($R[]; .snap.metrics.cards | type != "array") then null
         else [$R[] as $r | $r.snap.metrics.cards[] | tag($r) | {repo, card, issue, title, url, state, at, metrics} + (if .name then {name} else {} end)] end),
       # The steps of the last 25 h of every card, past the newest cards above (snapshot metrics.steps), for the cache-write alert.
       steps: [$R[] as $r | $r.snap.metrics.steps // [] | .[] | objects | tag($r) | {repo, card, issue, steps} + (if .name then {name} else {} end)],
       # The 7 days side by side: each project (projects, each naming its repo) and the machine. The time to land of the machine is the median over the landed cards of every project (an issue
       # already fixed, closed, is landed too, as in the median of each project; one closed while blocked has no time to land), never a mean of their medians; null when a record gave no cards.
       # usd is the dollars of the priced steps, usdLeftOut the steps it leaves out (weekLeftOut of cost). blocked and firstGo (the share of first reviews passed) are those of metrics.week, runHours, cardsPerRunH and usdPerRunH those of metrics.rates.d7,
       # perLandedUsd that of Cost (cost.perLanded; perlanded for the machine), and perLandedEstimate its steps priced as an estimate (of the landed cards alone, not the week of usdEstimate). The machine adds blocked and running hours, takes firstGo from every week'"'"'s firstReviewGo of firstReviewOf added (the cards of each project'"'"'s own share; one project'"'"'s own share where a snapshot kept from before the counts has none), and its rates from the sums, never a mean; each null where a project gave none.
       compare: (def d7: (.snap.metrics.rates | objects | .d7 | objects) // {}; def sum: if length == 0 or any(type != "number") then null else add end; def per($u; $n; $p): if ($u | type) == "number" and ($n | type) == "number" and $n > 0 then $u / $n * $p | round / $p else null end;
         {projects: [$R[] | .snap.metrics.week as $w | d7 as $h | {repo, landed: ($w.landed // null), blocked: ($w.blocked | numbers // null), firstGo: ($w.firstReviewPass | numbers // null), leadSec: ($w.leadSec.p50 // null), usd: .snap.cost.week,
           usdLeftOut: (.snap.cost.weekLeftOut | numbers // 0), usdEstimate: (.snap.cost.weekEstimate | numbers // 0), runHours: ($h.runningHours | numbers // null), cardsPerRunH: ($h.cardsPerHour | numbers // null), usdPerRunH: ($h.usdPerHour | numbers // null), perLandedUsd: (.snap.cost.perLanded | numbers // null), perLandedEstimate: (.snap.cost.perLandedEstimate | numbers // 0)}],
         machine: ({landed: ([$R[].snap.metrics.week.landed] | if any(. == null) then null else add end), blocked: ([$R[].snap.metrics.week.blocked] | sum), runHours: ([$R[] | d7.runningHours] | sum),
             firstGo: (per([$R[].snap.metrics.week.firstReviewGo] | sum; [$R[].snap.metrics.week.firstReviewOf] | sum; 1000)
               // ([$R[].snap.metrics.week.firstReviewPass | numbers] | if ($R | length) == 1 and length == 1 then .[0] else null end)),
             leadSec: (if any($R[]; .snap.metrics.cards | type != "array") then null else [$R[].snap.metrics.cards[] | select(.state | IN("landed", "closed")) | .metrics.leadSec | numbers] | sort
                 | if length == 0 then null else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 | round end end), usd: ([$R[].snap.cost.week] | total), usdLeftOut: ([$R[].snap.cost.weekLeftOut | numbers] | add // 0), usdEstimate: ([$R[].snap.cost.weekEstimate | numbers] | add // 0), perLandedUsd: ($R | perlanded), perLandedEstimate: ($R | perlandedest)} | . + {cardsPerRunH: per([$R[] | d7.landed] | sum; .runHours; 1000), usdPerRunH: per([$R[] | d7.usd] | sum; .runHours; 10000)})})}} end;
'
# The four historical panels alone, for --history: reads only $conv and $lim and skips the other 11 panels.
_PANELS_HISTORY_JQ='
  $conv.records as $R | $conv.error as $cerr
  | landed_cards($R) as $landed
  | {landed: panel_landed($R; $cerr; $landed),
     metrics: panel_metrics($R; $cerr; $lim; $at),
     cost: panel_cost($R; $cerr; $lim),
     declined: panel_declined($R; $cerr)}'
