# SPDX-License-Identifier: Apache-2.0
"""The jq programs of the Foreman's Conveyor watcher (watch_conveyor.py), as watch-conveyor.sh held them, run by jq on
a snapshot: they make the text of each wake line and status line, which stay the same byte for byte. Each is a raw
string, so it is the jq text itself, with no shell quoting. The idle test is not here: idle.py reads the snapshot and
the watcher gives PROBLEMS its verdict as $idle and the idle row's key and text as $idlekey and $idletext."""

# A whole-suite run of the snapshot's suites (a release's or the full test's) on one line: under way, its commit, how
# long it has run, the cases done of the cases selected (the total when its runner gives it) and failed; ended, its
# result ("released without the test suite" for release-run skip's, its record's skipped) and commit; a release-prep
# that the fix cards' restart started (by "fixes landed", relfixes(), lib/fulltest.sh) is "suite of release <version>",
# and "nothing released" when it was a `prep` run (no full); either way the failed cases by name. The names are the cases its runner named as ended (fulltest.sh suiteprog()): an engine case by
# its own name, never its file, so the line says cases, not files. A case stopped at its file's time limit
# (suiteprog()'s timedout) is named "<case> (timed out)", not as a plain failure. While its failed cases run again
# (its rerun, fulljudge()), the line ends with the failed cases whose rerun has ended of them all, and what runs now (#1875).
SUITE = r'''def took: if . < 3600 then "\(. / 60 | floor)m" else "\(. / 3600 | floor)h\(. % 3600 / 60 | floor)m" end;
  def suiteline($now): (if .kind == "release" then "release \(.version // "")" else "full test" end) as $k
    | (.sha // "" | if . == "" then "no commit yet" else .[0:12] end) as $c
    | [.timedout | arrays | .[] | tostring] as $late
    | ([.cases | arrays | .[] | tostring | if IN($late[]) then "\(.) (timed out)" else . end] | if length > 20 then "\(.[:20] | join(", ")) and \(length - 20) more" else join(", ") end) as $f
    | if .ended == null then "\($k) running on \($c) for \((.since | fromdate? | $now - .) // null | if . == null then "?" else took end): \(.done // 0)\(if .of == null then "" else " of \(.of)" end) cases done, \(.failed // 0) failed\(if $f == "" then "" else ": \($f)" end)\((.rerun | objects | select(.round | numbers) | "; failed cases run again: \(.judged // 0) of \(.total // "?") done\(if (.case // "") == "" then "" else ", now \(.case)" end)") // "")"
      else (.kind == "release" and .by == "fixes landed" and .step == "release-prep") as $fixed
      | "\(if $fixed then "suite of " else "" end)\($k) \(.state // "ended")\(if .skipped | type == "object" then " without the test suite" else "" end) on \($c) at \(.ended)\(if $fixed and .full != true then ", nothing released" else "" end)\([.reasons | arrays | .[] | tostring] | if . == [] then "" else ": \(join("; "))" end)\(if $f == "" then "" else "; failed cases: \($f)" end)" end;'''

# The issues of a snapshot, or of its history ($hist: `conveyor.sh history`, null when not read), whose card pushed:
# landed and not in health's unpushed, or in pushedCards. The snapshot holds only the newest of both lists (#544:
# with 110 pushed today an awaited issue among the oldest was in neither, and never woke the Foreman).
PUSHED = r'''def pushunknown: .health.pushing.unknown != null;
def pushed($hist): if pushunknown then [] else
  (.health.unpushed | type == "array") as $known |
  [.health.unpushed | arrays | .[] | objects | .card] as $unpushed
  | [(., ($hist | objects)) | (select($known) | .metrics.cards | arrays | .[] | objects | select(.state == "landed" and (.card | IN($unpushed[]) | not)) | .issue | numbers),
     (.pushedCards | arrays | .[] | objects | .issue | numbers)] end;'''

# A card by its issue, "#n"; a main-red fix card, which has no issue (issue 0), by its name, "Main is red (<commit>)"
# (rows.jq), its blocked and stuck lines (who) with " (card <id>)", as follow-ups share a name; one of no name by its card ID.
REF = r'''def ref: (.name | strings) // (.issue | numbers | select(. > 0) | "#\(.)") // (.card | strings) // "#\(.issue)"; def who: ref + (if (.name | type) == "string" and (.card | type) == "string" then " (card \(.card))" else "" end);'''

# A line's text on one line (squeeze), cut at onecap characters (one): a check of whether a text fits uses the same two.
ONE = r'''def squeeze: tostring | gsub("\\s+"; " "); def onecap: 240; def one: squeeze | .[0:onecap];'''

# The key of the row PROBLEMS makes of a health stuck entry (not one the stopped engine holds): its own stopped
# process (its pid), what the engine did of it (did: "ended and retried"), else the card alone. restuck()
# (common_wake.py) keeps a row only while health now gives its card that key: a card restarted since has a new
# problem, not the row's old one; and a row whose text names its process alive ($alive in PROBLEMS) only while health
# gives that pid alive (common_wake._stuckalive(), which reads the end of that text).
STUCKKEY = r'''def stuckkey: if ((.stopped | objects | .pid) // null | type) == "number" then "stopped:\(.card):\(.stopped.pid)"
  elif .did then "stuck:\(.card):\(.did)" else "stuck:\(.card)" end;'''

# The row PROBLEMS makes of a health stuck entry ([<key>, <kind>, <issues>, <text>]; none of one the stopped engine
# holds), and cont, the command that resumes a stopped process. restuck() (common_wake.py) makes a kept row's text
# again with it from health read now, so its wake gives the reason health gives now, not the poll's. Needs REF, ONE
# and STUCKKEY before it.
STUCKROW = r'''def cont: ([.pids | arrays | .[] | numbers] | if . == [] then null else . end) as $p | "`kill -CONT \($p // [.pid] | map(tostring) | join(" "))`";
  def stuckrow: (if (.alive.pid? | type) != "number" then "" elif .alive.shut != true then "; its own process \(.alive.pid) is alive, in a step `conveyor.sh shut` leaves to finish" else "; its own process \(.alive.pid) is alive: `conveyor.sh shut \(.card)` ends it, then `conveyor.sh retry \(if (.issue | type) == "number" and .issue > 0 then .issue else .card end)` takes the card" end) as $alive | if .stopped.of? == "engine" then empty
      elif ((.stopped | objects | .pid) // null | type) == "number" then [stuckkey, "stopped", ref,
        "\(who): its process is stopped (state T) since \(.stopped.since // .since): \(.stopped | cont) resumes it" + (if .process == "busy" and (.cpuAt | type) == "string" then "; a program under it last used CPU at \(.cpuAt)" else "" end)] # busy: health gives it only to a card listed for a stopped process (not late)
      elif .did then [stuckkey, "stuck", ref, "\(who) is stuck: no progress since \(.since) at \(.step); the engine \(.did) it\($alive)"]
      else [stuckkey, "stuck", ref, "\(who) is stuck: " + (
      # A case list kept with health not read (casesAsOf, common_wake RECHECK) says when it was read (earlier health read or snapshot).
      if (.cases | type) == "array" then "its test step has had \(.cases | map(tostring) | join(", ") | one) running since \(.since)"
        + ((.casesAsOf | strings | " (as of \(.[11:16])Z)") // "")
      # A wait on a card that is gone (health's late is not on it): the card it waits on, and how long it has waited in all.
      elif (.waitsOn | type) == "object" and .late != true then "it waits on \(.waitsOn | ref), which is gone, since \(.since)"
        + (if (.waitedOn | type) == "array" and (.waitedMin | type) == "number"
           then "; it has waited \(.waitedMin) minutes in all on \([.waitedOn[] | objects | ref] | join(", "))" else "" end)
      # A session says which signs of life it lacks: live output (none recorded in the step) and a working process.
      else "no new step and \(if has("outputAt") and .outputAt == null then "no live output recorded" else "no output" end) since \(.since) (last step: \(.step))"
        + (if .process == "gone" then "; its process is gone" elif .process == "idle" then "; its process has used no CPU"
          + (if (.cpuAt | type) == "string" then " since \(.cpuAt)" else "" end) elif .process == "none" then "; it runs no session now" else "" end) end) + $alive] end;'''

# The row PROBLEMS makes of a health longWait entry ([<key>, <kind>, <issues>, <text>]), shared with restuck()
# (common_wake.py). Its own key prefix longwait: never collides with health.waiting's waiting: ("needs the owner's yes").
LONGWAITROW = r'''def longwaitrow: select((.card | type) == "string" and (.waitedMin | type) == "number" and (.waitedOn | type) == "array")
  | ["longwait:\(.card)", "waiting", ref, "\(who) has waited \(.waitedMin) minutes on \([.waitedOn[] | objects | ref] | join(", "))"];'''

# A snapshot's problems, one per line: <key> TAB <kind> TAB <issue numbers, "#n" by spaces> TAB <text>. Fails for
# anything but a snapshot holding a health record. idle is a candidate here: record() reports it on its second poll.
# An awaited issue that landed names its commit (the snapshot's or the history's landed, pushedCards or metrics.cards
# line of it: a landing of an earlier day pushed today is in landed no more, and in pushedCards only once the engine
# writes its pushed line, which can come after metrics.cards reads it pushed); a whole-suite run
# that ended (snapshot suites) is one item, its line as the status command prints it, the failed cases named.
# The command that resumes a stopped process health names ({pid, pids}): a SIGCONT to each stopped process of its
# tree (pids), as one sent to it alone leaves those under it, the builder among them, stopped.
# Its arguments: push, now, poll, await, hist (a slurped file, or [null]), kinds (dashboard_needs.json, slurped), idle
# (whether the snapshot has an idle row), idlekey and idletext (that row's key and text from idle.py idlerow(),
# including any count waiting for release), and, named, kept and owed. OWED comes between ONE and this (problems()).
PROBLEMS_BODY = r'''
  # $idle: the idle test of the snapshot (idle.py), which reidle() makes again, a record at a time, and a record still
  # idle wakes at once in a wake of its own (putnow()).
  pushed($hist[0]) as $pushed
  | . as $snap
  # The push the Board lists under blocked (snapshot.sh: a push that failed twice), which health holds only as pushFailingSince.
  | any(.needsYou | objects | .blocked | arrays | .[]; objects | .push == true) as $pushheld
  # A blocked line of a snapshot made before the last change to the card records says when that snapshot was made (#1114),
  # but for one the status took from the card records now (NOWBLOCKED).
  | (if .recordsNewer == true and .blockedNow != true then (.snapshotAt | strings | " (as of \(.[11:16])Z)") // "" else "" end) as $asof
  | .health
  | if type == "object" and ([.loop, .gh] | all(type == "boolean")) and ([.blocked, .waiting, .stuck] | all(type == "array" and all(type == "object")))
    and (.time | fromdate | type == "number") and (.pushFailingSince | type == "null" or (fromdate | type == "number"))
  then . else error("not a health record") end
  | (.waiting[] | ["waiting:\(.card)", "needs the owner's yes", ref, "\(ref) needs the owner's yes since \(.since): \(.reason | one)"]),
    (.before | arrays | .[] | objects | select(.issue | numbers)
      | ["before:\(.issue)", "needs the owner's yes", "#\(.issue)", "#\(.issue) needs the owner's yes before its build since \(.since): \(.title | one)"]),
    ($snap.open.held | arrays | .[] | objects | select(.issue | numbers) | .issue as $i | .reasons | arrays | .[] | objects | select(.kind == "standing") | ["benefit:\($i)", "needs the owner's yes", "#\($i)", "#\($i) waits for the owner's yes: its text says that the gain is not measured or that no live case is known. On a yes, run control release \($i) in its record or comment \"Benefit approved: <reason>\" on the issue."]), # an issue the benefit hold keeps (open.held, a standing reason: NOBENEFIT, lib/pick.sh); rules on who may write the approval line stay in docs/configuration.md and conveyor/README.md
    # An issue the start rule held at its first sight and nobody released (open.held, a you reason with new: snapopen.py
    # yourhold()) that the Foreman did not file ($ARGS.named.filed: common.filed_of(), as Record.readsnap() and
    # status_needs() pass it): one row each, so the issues one poll finds share one wake, and the reported key names
    # each in a wake once (keepkeys() keeps it always).
    (($ARGS.named.filed // []) as $filed | $snap.open.held | arrays | .[] | objects | select(.issue | numbers) | .issue as $i
      | select((IN($filed[]; $i) | not) and any(.reasons | arrays | .[]; objects | .kind == "you" and .new == true))
      | ["newheld:\($i)", "new, not released", "#\($i)",
        "#\($i) is held as new, not released, and the Foreman did not file it: \(.title | one) (opened by @\((.by | objects | .login | strings) // "unknown"))\(if .mockupNote then " " + (.mockupNote | one) else "" end); ask the owner, then conveyor.sh control release \($i) in its record builds it"]),
    (.blocked[] | ["blocked:\(.card)", "blocked", ref, "\(who) is blocked since \(.since): \(.reason | one)\($asof)"]),
    # A stopped engine is one item, idle or not, naming the cards it holds; a card under it is not listed again.
    # A held card whose own process is stopped too names that one as well: resuming the engine leaves it stopped.
    (([.stuck[] | select(.stopped.of? == "engine")] | unique_by(.card)) as $h | [$h[] | ref] as $held
      | [$h[] | select((.stopped.own | objects | .pid | numbers) != null) | "; \(ref)'s own process is stopped too since \(.stopped.own.since): \(.stopped.own | cont) resumes it"] as $own
      | .engineStopped | objects | select(.pid | numbers)
      | ["stopped:engine:\(.pid)", "stopped", ($held | join(" ")), "the engine is stopped (state T) since \(.since): \(cont) resumes it"
        + (if $held == [] then "" else " (it holds \($held | join(", ")))" end) + ($own | join(""))]),
    (.stuck[] | stuckrow),
    # A card that has waited on other cards, the one it waits on now alive, for more than waitLimitMin minutes in all (health's longWait): a wait, worded
    # as one, never as a stuck card (issue 3152). An entry with no minutes or no cards is no such wait.
    (.longWait | arrays | .[] | objects | longwaitrow),
    ($snap.belt | arrays | .[] | objects | select(.landed != true and ($snap.recordsNewer != true))
      | (.reviewRounds | objects) as $r
      | (($now - ($r.since | fromdate)) / 60 | floor) as $m
      | (if $m >= 60 then "\($m / 60 | floor) h " else "" end + "\($m % 60) min") as $age
      # Match whole code spans first, as in app-text.js firstRaw, so only prose can end the claim.
      | ($r.last | map(squeeze | gsub("(?<code>(?<!`)(?<ticks>`+)(?!`).*?(?<!`)\\k<ticks>(?!`))|(?<=[.!?]) .*| Proof:.*"; .code // ""))
         | join("; ")) as $last
      | ["rounds:\(.card)\(if $r.count >= 4 then ":4" else "" end)", "NO-GO", ref,
         "\(ref) (card \(.card)): \($r.count) reviews with NO-GO in \($age); the last: \($last)"]),
    # An awaited landing while another awaited issue of this record is on the belt, not blocked, is "held landing": poll() sends
    # the held ones in one wake once none is left (holdlandings()). A held landing kept in conveyor-held.txt that this
    # snapshot and its history no longer list (kept, which record() gives unless the history was asked for and did not
    # read: it landed over 7 days ago) is made again from the kept row, so it still goes, but only while its issue is still
    # awaited at that count ($await): a "-<issue>" line ends the wait of a landing already held too.
    (([$snap.belt | arrays | .[] | objects | select(.landed != true) | .issue | numbers | select(IN($await[][0]) and IN($pushed[]) == false)]
        - [$snap.health.blocked | arrays | .[] | objects | .issue | numbers]) as $flying
      | (if ($flying | length) > 0 then "held landing" else "landed" end) as $kind
      | ($await[] | select(.[0] | IN($pushed[])) | .[0] as $i
        | (first($snap, ($hist[0] | objects) | .landed, .pushedCards, .metrics.cards | arrays | .[] | objects | select(.issue == $i and (.state | IN(null, "landed")))
            | .sha | strings | select(. != "")) // "") as $sha
        | ["landed:\(.[0]):\(.[1])", $kind, "#\(.[0])", "#\(.[0]) landed\(if $sha == "" then "" else " as \($sha[0:12])" end): your step is due"]),
        ([$await[] | select(.[0] | IN($pushed[])) | "landed:\(.[0]):\(.[1])"] as $fresh
        | $ARGS.named.kept // [] | .[] | select(.key | IN($await[] | "landed:\(.[0]):\(.[1])") and (IN($fresh[]) | not)) | [.key, $kind, .issues, .text])),
    # Absence only counts after a history read and a complete listing. A held landing can age out of history.
    ($await[] | select((.[0] | IN(($ARGS.named.closed // [])[]) and (IN($pushed[]) | not))
        and ("landed:\(.[0]):\(.[1])" | IN(($ARGS.named.kept // [])[].key) | not))
      | ["closed:\(.[0]):\(.[1])", "closed without landing", "#\(.[0])", "#\(.[0]) closed without landing"]),
    owed($pushed), # an owed-check line of state.md whose issue landed (OWED), once a line
    # A held follow-up card not on the belt whose `Where:` file has a commit on main since the card was made (the
    # snapshot's queue.cards fileChanged, pylib/snapshot/parts.py fufiles()): once a card and commit, as its key holds
    # both, so one more commit to the file wakes again. Only a wake: a changed file does not prove the finding fixed,
    # so the engine shuts and releases nothing.
    ([$snap.belt | arrays | .[] | objects | .card] as $on | $snap.queue | objects | .cards | arrays | .[] | objects
      | select(.held == true and (.card | type) == "string") | .card as $c | select($c | IN($on[]) | not)
      | .fileChanged | objects | .commit | strings | select(test("^[0-9a-f]{7,64}$"))
      | ["fuchanged:\($c):\(.)", "check owed", $c,
        "check owed: the file of the held follow-up \($c) changed on main (\(.[0:12])) after the card was made: see if its finding still holds, then release or shut it"]),
    ($snap.suites | arrays | .[] | objects | select(.ended != null)
      | ["suite:\(.kind | tostring | gsub("\\s"; "-")):\(.ended)", "suite ended", "", suiteline($now) | gsub("\\s+"; " ")]),
    # The fix cards of a red release run (the release record's fixes, each {issue, state} or {issue: null, card, state}, and restarted, which the
    # engine's relfixes() writes, conveyor/lib/fulltest.sh; a run it started has by "fixes landed"): once a run. A started
    # run that ends red is read for its own fixes as any red run is; one whose wait the owner stopped (waitStopped) not.
    ($snap.suites | arrays | .[] | objects | select(.kind == "release") | (.version | tostring) as $v
      # A fix is an issue's ({issue: <number>}) or a Tests page fix card's with no issue ({issue: null, card}): key is
      # its number or card, name its ref. Any other shape is left out.
      | [.fixes | arrays | .[] | objects
          | if (.issue | type) == "number" then . + {key: .issue, name: ref}
            elif .issue == null and (.card | type) == "string" and .card != "" then . + {key: .card, name: ref} else empty end] as $fx
      | ($fx | map(.name) | join(", ")) as $all
      # The run to start by hand is the kind of the failed one: a full release-run (full true) releases too, else prep.
      | (if .full == true then "release-run \($v)" else "release-run prep \($v)" end) as $run
      | if .by == "fixes landed" and .ended == null then ["relfix:\($v):\(.since)", "release started again", "",
          "every fix card of release \($v)'s failed suite has landed: release-prep \($v) started again at \(.since)\(if .full == true then ", then release \($v) once its suite passes" else "" end)"]
        elif .step != "release-prep" or .state != "failed" or .waitStopped != null or $fx == [] then empty
        elif all($fx[]; .state == "landed") then
          # relfixes() writes fixes and restarted in one go: all landed with no restarted is a hold it found. A card on
          # the belt, or a push owed, ends by itself and wakes nothing, unless the rule "Push when a card lands" is off
          # (the snapshot's control.rules.push false): then nothing pushes until the owner does. A restart with no run
          # of its own two polls on is a run that did not begin. With Land as pr and Merge PR button (the control
          # record's landAs and prMerge, else the pack's), a push goes to the landing pull request and the suite runs
          # on the branch it goes into (relhead(), lib/push.sh): the owner must merge it too. Each reason has its own
          # key, so the merge still owed after the push wakes again.
          (($snap.health.unpushed | arrays | length) > 0) as $owed
          | ([$snap.control | objects | .rules | objects | .push] == [false]) as $pushoff
          | ((($snap.control | objects | .landAs) // $snap.packLandAs) == "pr"
              and (($snap.control | objects | .prMerge) // $snap.packPrMerge) == "button") as $bymerge
          | ([$snap.health.landingPr | objects | select(.merged == null and .closed == null) | .number | numbers][0]) as $pr
          # landingMerged: the last landing pull request merged (landingPr drops it), named only if each fix is in it: an
          # issue's in its issues, a fix card's with no issue by one of its card IDs (ids) in its cards (health's
          # landingMerged.issues and .cards: those of its pushes, or an earlier one's, and of the cards it carried).
          | ([$snap.health.landingMerged | objects | select((.issues | arrays) as $in | [.cards | arrays | .[]] as $cs
              | all($fx[]; if .issue == null then any(.ids // [.card] | arrays | .[]; IN($cs[])) else .issue | IN($in[]) end)) | .number | numbers][0]) as $merged
          | (if .restarted != null then select($now - (.restarted | fromdate? // $now) >= 2 * $poll)
              | ["restart", "release-prep was started again at \(.restarted), but no run began: run `conveyor.sh \($run)`"]
            elif ($snap.belt | arrays | length) > 0 then empty
            elif $owed and $pushoff then ["push", "the landed commits are not pushed, and the rule Push when a card lands is off: press Push landed on the Board's Control tab"
              + (if $bymerge then ", then Merge there, as the rule Land as is pr and the rule Merge PR is button: the suite runs on the branch the landing pull request goes into" else "" end)]
            elif $owed then empty
            elif $bymerge and $pr != null then ["merge", "landing pull request #\($pr) is not merged, and the rule Merge PR is button: press Merge on the Board's Control tab"]
            elif $merged != null then ["merged", "landing pull request #\($merged) is merged, and release-prep starts again only at the loop's next look at its fixes"
              + (if $snap.health.loop == true then "" else ": no loop is running, so start the loop" end)]
            # held: the engine's hold for a fix commit (relfixgo(), lib/fulltest.sh), with looks, its looks in a row. At
            # its first look the push may end before the next, which then starts the run: only the second wakes. held
            # null: no such hold at its last look, or none yet (`relfixes record`): the loop's next look decides, so
            # nothing wakes while a loop runs. A record with no held (an older engine's), one with no count of looks,
            # wakes as before. held null with no loop running wakes to start one: no look comes (`run` only records the
            # fixes, `serve` looks), and main may hold each fix commit already.
            elif has("held") and .held == null then if $snap.health.loop == true then empty
              else ["wait", "no loop is running to look at the fix cards' commits and start it again: start the loop"] end
            elif (.held | type) != "object" or (.held.looks | type) != "number" then ["wait", "the commit the suite runs on does not hold each fix card's commit yet (a landing pull request not merged, or the remote not read)"]
            elif .held.looks < 2 then empty
            else .held | ["wait", "the commit the suite runs on (\((.head | strings | .[0:12]) // "not read")) does not hold \([.missing | arrays | .[] | strings | .[0:12]] | join(", "))",
              " after \(.looks) looks"] end) as [$tag, $why, $after]
          | ["relfix:\($v):\(.since):\($tag)", "release fixes landed", "", "every fix card of release \($v)'s failed suite has landed (\($all)), but release-prep \($v) did not start again\($after // ""): \($why)"]
        else $fx[] | select(.state == "closed")
          | ["relfixclosed:\($v):\(.key)", "release fix closed", .name,
             "fix card \(.name) of release \($v)'s failed suite was closed with no landed card: release-prep \($v) does not start again by itself; run `conveyor.sh \($run)` when its failure is fixed"]
        end),
    # The daily limit (health.state, statenow()) pauses picks whether a loop runs or not: a loop started now picks no card.
    # Only before health's dayEnds (the build host's next local midnight, healthrun.py, as the limit's day ends there,
    # not at the Foreman's midnight) says so: a kept snapshot of the day before still holds yesterday's pause. A record
    # with no dayEnds (an older engine's) says so only while its health time is within 6 * $poll of $now,
    # so a kept snapshot from the evening before does not carry its pause past midnight.
    (select(.loop | not) | ["noloop", "no loop", "", "no loop is running"
      + (if (.state | type) == "string" and (.state | startswith("paused by daily limit") or startswith("paused by all-projects daily limit"))
            and (if has("dayEnds") then $now < ((.dayEnds | strings | fromdate?) // 0)
                 else $now - (.time | fromdate) < 6 * $poll end)
         then ", and the daily limit pauses picks: a loop started now picks no card" else "" end)]),
    (select(.pushFailingSince != null) | .pushError as $e
      | if ($e | type) == "object" and $e.kind == "check" then ($e.fix | objects // null) as $f | ($f != null and $f.needsYou != true and .loop == true) as $calm | ($calm and ($f.card | type) == "string" and ($f.state | type) == "string" and $f.state != "" and ($f.state | IN("queued", "landed", "blocked", "closed", "gone") | not)) as $fly | select(($calm | not) or $fly) # $calm: the owner need not act, as health says, and only while a loop runs (the loop of a kept snapshot can be newer than its needsYou: snapprint()); $fly: then the fix card in flight, named with its step, once a card (its key leaves the step out), asking for nothing (issue 2061)
          | ["push:\($e.sha)\(if $fly then ":\($f.card):flight" elif $f then ":\($f.card):\($f.state)" else "" end)", (if $fly then "push fix in flight" else "push blocked" end), ($e.name | strings) // ($e.issue | numbers | select(. > 0) | "#\(.)") // "",
           "push blocked: \($e.check // "a check" | one) failed after \(($e.name | strings) // ($e.issue | numbers | select(. > 0) | "#\(.)") // ($e.card // "the last landing" | one))"
           # Not "will not pass on a retry" once its fix card landed: the next push holds the fix.
           + (if $f.state == "landed" then "" else "; it will not pass on a retry" end)
           + if $fly then "; its fix card \($f.card | one) is in flight, in its \($f.state | one) step: the push waits until it lands on main, and nothing is asked of you" elif $f == null then "" else (if $f.card == null then "; its fix card is not picked yet" elif $f.state == "landed" then "; its fix card \($f.card | one) landed" else "; its fix card \($f.card | one) is \($f.state)" end) + if $f.state == "landed" and ([$snap.control | objects | .rules | objects | .push] == [false]) then ", and the rule Push when a card lands is off: push main (Push now)" elif .loop != true then (if $f.state == "landed" then ", and no loop is running to push main: start the loop" else ", and no loop is running to pick it or push main: start the loop" end) elif $f.only == true then ", and the loop runs only the issues given to --only, so it picks no fix card: stop it and start the loop without --only" elif $f.state == "queued" and .state != "running" then ", and the loop is \(.state), so it picks no card\(if .state | IN("paused", "stopped") then ": resume the loop" else "" end)" else ": the push waits until a fix lands on main" end end
           # The end of the failed test files' output in the check's (pushError.excerpt, conveyor/lib/pushrun.sh
           # hookexcerpt()), whole, on one line: so the
           # Foreman can judge the failure with no run again (issue 2707).
           + (($e.excerpt | strings | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "") | select(. != "") | "; the end of its output: " + .) // "")]
        # A push whose pre-push hook ended at its own time budget (health pushError kind timeout, conveyor/lib/push.sh
        # pushone()): the check it stopped gave no result, so no fix card; once a failure, naming when the hook
        # killed its checks and the host's load1 when its over-budget line gives them. From the third in a row on one
        # commit (timeouts), once a commit: the machine is too busy for the push checks (issue 3161). It says only what
        # happened, never that a push comes again: whether one does rests on the loop, the push rules and holds
        # (owed(), pushturn(), conveyor/lib/push.sh), which this wake cannot see whole. With no loop running it does not
        # say that nothing is asked: the noloop item asks for a loop once Record.confirm_noloop() confirms no loop.
        elif ($e | type) == "object" and $e.kind == "timeout" then
          ([$e.reason | strings | scan("over budget: killed at ([0-9]+)s")] | last | .[0]?) as $at
          | ([$e.reason | strings | scan("\"load1\":([0-9.]+)")] | last | .[0]?) as $ld
          | ((if $at then " at \($at)s" else "" end) + (if $ld then " (host load \($ld))" else "" end)) as $how
          | if ($e.timeouts | numbers) >= 3 then ["pushbusy:\($e.sha)", "push too busy", "",
              "push timed out \($e.timeouts) times in a row on \(($e.sha | strings | .[0:12]) // "main's commit"): the pre-push hook killed its checks\($how), so the machine is too busy for the push checks"]
            else ["pushtimeout:\($e.sha):\($e.time)", "push timed out", "",
              "push ran out of time: the pre-push hook killed its checks\($how), so the check it stopped gave no result and no fix card is made\(if .loop == true then ", and nothing is asked of you" else "" end)"] end
        elif $pushheld or (.time | fromdate) - (.pushFailingSince | fromdate) > $push then ["push", "push failing", "", "the push has failed since \(.pushFailingSince): \(.pushError.reason // "" | one)"]
        else empty end),
    # A push that has run for the pack's tunables.pushSlowMin minutes (health pushSlow, pylib/snapshot/health.py
    # pushslow()), in any stage: once each time it has run that long again (turn), by the time health was read.
    (. as $h | .pushSlow | objects | (.failed | map("\(.file) ("
          + ((if .commits == null then ["the later commits could not be read"] elif .commits == [] then [] else ["later commit \(.commits | map(.[0:12]) | join(", "))"] end)
             + (.cards | map("fix card \(if .card == null then "not picked yet" else "\(ref), \(.state)" end)"))
             | if . == [] then "no later commit or fix card" else join("; ") end) + ")")) as $failed
      | ["pushslow:\($h.pushing.started):\($h.pushing.pid):\(.turn)", "slow push", "",
         ("a push has run for \(.minutes) minutes: commit \($h.pushing.sha | tostring | .[0:12]), stage \($h.pushing.stage); "
          + (if .running != [] then "running \(.running | join(", "))" else "its record names no running test file" + (($h.pushing.line | strings | "; its last output: " + one) // "") end)
          + "; failed files: \(if $failed == [] then "none recorded" else $failed | join(", ") end); waiting: "
          + (if $h.pushing.ahead == null then "the count of commits is not known" else "\($h.pushing.ahead) commit(s) not pushed" end)
          + (($h.unpushed | arrays | select(. != []) | " (\(map(ref) | join(", ")))") // "") | squeeze)]),
    # Landed work that waits past the pack's tunables.pushWaitMin while pushes fail (health pushLate, health.py
    # pushlate(); a hold of the owner, a release or the batch rule gives none, healthrun.py latehold()): once each time
    # it has waited that long again.
    (.pushLate | objects
      | ["pushlate:\(.card):\(.turn)", "landed work waits", ref,
         ("\(ref) landed \(.minutes) minutes ago as \(.sha | tostring | .[0:12]) and is not pushed; \(.tries | length) pushes failed or were stopped since: "
          + (.tries | map("\(.time) of \((.sha | strings | select(. != "") | .[0:12]) // "a commit not recorded"): \(.why)") | join("; ")) | squeeze)]),
    # A file can pass alone after failing before the push or in its hook. Wake once per push. Only an issue
    # its held list names (the issues of the push that the control record holds now: health() in conveyor/lib/views.sh,
    # and, for a kept snapshot read after a `control release`, snapprint() in conveyor/commands/snapshot.sh) is
    # "held for the owner"; a snapshot without that list (of an older engine) holds none.
    (.pushFlaky | objects | [.held | arrays | .[] | numbers] as $h | (.issues | arrays | map("#\(.)")) as $i
      | ($i - ($i - ($h | map("#\(.)")))) as $hi | ($i - $hi) as $fi
      | ["pushflaky:\(.time)", "push flaky", ($i | join(" ")),
         "push went on: failed tests: \(.files | arrays | join(", ")), flaky: passed alone\(if $fi == [] then "" else "; flaky issue: \($fi | join(", "))" end)\(if $hi == [] then "" else "; held for the owner: \($hi | join(", "))" end)" | one]),
    (.refused | arrays | .[] | objects | ["refused:\(.card):\(.since)", "full test run refused", ref, "\(ref): the test step \(.reason | one)"]),
    # The machine hold (health machineHold, conveyor/lib/mainred.sh machinehold()): once a hold, by when it began,
    # naming the failing cases too (issue 1613), each whole: one cuts only the part before them, as a case name cut
    # short names no case.
    (.machineHold | objects | ["machine:\(.since)", "machine held", "",
      ("the machine fails \(.controls | arrays | map(tostring) | join(", ")) on main, with no change to main that explains it: the loop picks no card until they pass again (found by \(.card // "a card")" | one)
        + ((.cases | arrays | map(tostring | gsub("\\s+"; " ")) | select(. != []) | "; failing: " + join(", ")) // "") + ")"]),
    # A merge of the landing pull request that GitHub refused (health landingPr, conveyor/lib/push.sh mergeone()): once a refusal.
    (.landingPr | objects | select(.merge.result == "refused") | ["prmerge:\(.number):\(.merge.time)", "merge refused", "",
      "GitHub refused the merge of landing pull request #\(.number), which stays open: \(.merge.reason // "" | one)"]),
    # Remote CI red on pushed commit: once per (repo, full_sha), persisted in watch_record.keepkeys() across transitions.
    (($snap.remoteCi // .remoteCi) | objects
      | select(.mode == "on" and .state == "red" and (.sha | strings | test("^[0-9a-f]{40,64}$")))
      | .sha as $sha
      | ([.names | arrays | .[] | strings | select(. != "")] | join(", ") | if . == "" then "check" else . end) as $names
      | ((.url | strings | select(test("^https://"))) // "") as $url
      | ((if (.repair | type) == "object" then .repair else null end) as $rep
          | if $rep == null then ""
            elif $rep.enabled == false then "no fix card filed: automatic check repair is off"
            else ([$rep.checks | objects | to_entries[] | select(.value | objects)
              | .key as $cn | .value as $v
              | (($v.card | type) == "string" and ($v.card | length) > 0) as $hascard
              | if $v.status == "filed" and $hascard then "fix card \($v.card) filed for \($cn)"
                elif $v.status == "error" and $hascard then "fix card \($v.card) filed for \($cn) (\(($v.reason | strings | select(. != "")) // "state write failed"))"
                elif $v.status == "green" or $v.status == "pending" then empty
                elif $v.status == "off" then "no fix card filed for \($cn): automatic check repair is off"
                else "no fix card filed for \($cn): \(($v.reason | strings | select(. != "")) // $v.status)" end] | join("; ")) end) as $rnote
      | ["remoteci:\($sha)", "remote checks failed", "",
         ("remote checks failed on \($sha) (\($names)): \((.reason | strings | select(. != "")) // "check failed")" | one)
         + (if $rnote == "" then "" else "; \($rnote)" end)
         + (if $url == "" then "" else " (\($url))" end)]),
    # A card records line the check set aside (health quarantined, conveyor/lib/views.sh check()).
    (.quarantined | arrays | .[] | objects | ["quarantined:\(.line):\(.time)", "record set aside", "",
      "the card records line \(.line) is set aside in quarantined.jsonl: the record check refused its field \(.field | one)"]),
    # Signed out, with why (health ghWhy): a candidate, as ghreach is; record() reports it on its third poll in a row,
    # as one read can fail while gh holds its token (#490).
    (select(.gh | not) | ["gh", "gh signed out", "", "gh is signed out\((.ghWhy | strings | select(. != "") | ": " + one) // "")"]),
    # Local credentials passed, but the live check failed. Health does not say which command ran.
    (select(.gh and .ghReached == false) | ["ghreach", "GitHub check failed", "", "GitHub check failed: Conveyor found credentials but could not verify them with GitHub"]),
    (select(.state == "control record unreadable") | ["control", "picks nothing", "", "the loop picks nothing: \(.reason // "the control record does not read" | one)"]), (.blockPause | strings | ["blockpause:\(.)", "picks paused", "", "the loop picks no card: \(one); conveyor.sh control resume clears the count"]),
    (.cycles | arrays | .[] | arrays | map(tostring) | ["cycle:\(join("-"))", "dependency cycle", (map("#" + .) | join(" ")),
      "issues \(map("#" + .) | join(", ")) depend on each other: none of them will be picked"]),
    # A card that has waited $wake minutes (the pack's foreman.waitWake, the snapshot's waitWake: read on the belt's host, as a remote
    # belt's pack is not on this machine; 10 when it gives none) on another card (health waitingOnCard: only while that card has stopped moving, stopped(): blocked, off the belt, or its last action, the newer of its belt live.at and live.lastOutputAt, $wake minutes old or more; in an engine wait, its action "waiting ..." or "queued for the next batch: ...", lastOutputAt is the heartbeat of that wait (push.sh releasewait()) and live.at its start, so live.at alone; one with neither is still moving) or for main to change (its live action,
    # mainred.sh mainwait(); the snapshot's belt live.at is when that wait began): what it waits on, with that card's step and last action, or, for
    # main, each main-red fix card open or blocked, named "Main is red (<commit>)" (red: not a named follow-up or Tests page card), and each queued card
    # held for the owner whose test file (queue.cards file) fails there (#1813), then the failing tests last. Only that case list (or the waited card's step and last action) is cut, to what keeps the line within 600 characters, so a card it names is never dropped, however many there are. Its key holds the wait's start and how many times $wake it has lasted, so each wait wakes once, and again after each further $wake minutes.
    (.blocked as $hb | (($snap.waitWake | numbers | select(. >= 1)) // 10) as $wake
      | def about($h): ($h | ref) as $r | ([$snap.belt | arrays | .[] | objects | select(.card == $h.card)] | first) as $b
          | ([$hb[] | select(.card == $h.card)] | first) as $x
          | if $b then "\($r) (at \($b.step), last action: \($b.live.action // "none"))"
            elif $x then "\($r) (blocked: \($x.reason))" else "\($r) (\($h.state // "gone"))" end; def red: .name | strings | startswith("Main is red (");
      def stopped($h): ([$snap.belt | arrays | .[] | objects | select(.card == $h.card)] | first) as $b | any($hb[]; .card == $h.card) or $b == null or (([$b.live | objects | .at, (select((.action | strings) // "" | test("^(waiting |queued for the next batch: )") | not) | .lastOutputAt) | strings | fromdate?] | max) as $la | $la != null and ($now - $la) / 60 >= $wake);
      ([$snap.belt | arrays | .[] | objects | select(red and (.landed | not)) | about(.name = who)] + [$hb[] | select(red) | about(.name = who)]
        | if . == [] then [] else ["main-red fix card " + join(", ")] end) as $reds
      | ((.waitingOnCard | arrays | .[] | objects | (.waitsOn | objects) as $w | select(stopped($w)) | {c: ., since, on: "", tail: about($w)}),
         ($snap.belt | arrays | .[] | objects | select(.live.action | strings | startswith("waiting for main to change")) | (.live.action | ltrimstr("waiting for main to change: ")) as $a
           | [$snap.queue.cards | arrays | .[] | objects | select(.held == true and (.file | strings | . as $f | ", " + ($a | sub(" fail on main at [0-9a-f]+ too$"; "")) + "," | contains(", " + $f + ":") or contains(", " + $f + ",")))
             | "fix card \(.card) is held for the owner"] as $held | {c: ., since: .live.at, on: "main to change; \($reds + $held | if . == [] then "no main-red fix card is open" else join("; ") end)", tail: "; \($a)"}))
      | (.since | strings | fromdate?) as $t | (($now - $t) / 60 | floor) as $m | ($m / $wake | floor) as $n | select($n >= 1)
      | (.c | ref) as $r
      | ["wait:\(.c.card):\(.since):\($n)", "card waiting", $r,
          ((if $n == 1 then "\($r) has waited \($m) minutes on " else "\($r) is still waiting, \($m) minutes now, on " end) + .on | gsub("\\s+"; " ")) as $p | $p + (.tail | gsub("\\s+"; " ") | .[0:([600 - ($p | length), 0] | max)])]),
    # Every other kind of Needs you on the Board, from the list the Board reads too (.claude/scripts/dashboard_needs.json), each
    # read from the snapshot field the list names: waiting, before, blocked and stopped (the stopped engine) are read
    # from health, above (the push the Board lists under blocked wakes as "push failing"). A kind added to the list
    # later wakes under its name. Each line is cut alone (one). An item of issue 0 names none: a card asking is named by who.
    ($kinds[0][] | objects | select(.kind | IN("waiting", "before", "blocked", "stopped", "remoteCi") | not) | (.kind | one) as $k | .from as $from
      | $snap | (try getpath($from) catch null) | (if type == "array" then .[] else . end) | objects
      | ((.issue | numbers | select(. > 0) | "#\(.)") // "") as $n
      | ([.issue, .ref, .commit, .time, .card] | map(select(. != null) | one) | join(":") | if . == "" then "" else ":" + . end) as $id
      | if $k == "heldCards" then ["heldCards\($id)", "held card, not released", .card,
          "held card, not released: \(.card): \(.title | one). Release: conveyor.sh control release \(.card). Shut: conveyor.sh shut \(.card)"]
        elif $k == "pipeline" then ["pipeline:\(.issue)", "pipeline change held", $n,
          "pipeline change held: \($n)\((.parent | numbers | " (follow-up of #\(.))") // ""): \(.title // "")" | one]
        elif $k == "farDeps" then ["farDeps\($id)", "dependency unreadable", $n, "\($n) waits on \(.ref // "") in another repository, which cannot be read: \(.reason // "")" | one]
        elif $k == "shutDeps" then ["shutDeps\($id)", "dependency cannot land", $n, .reason // "" | one]
        elif $k == "engines" and .packNotice then ["pack\($id)", "unknown pack fields", "", .reason | one]
        elif $k == "engines" then ["engines\($id)", "engine update not taken", "", "the plugin commit \(.commit // "") was not taken: \(.reason // "")" | one]
        elif $k == "testRules" then ["testRules\($id)", "test issues held", "", "the test rules matched \(.matched) files, over the cap of \(.cap) a day, so they filed none" | one]
        elif $k == "prices" then (.models | arrays | map(tostring) | select(. != [])) as $m | ($m | length) as $c | "\($c) models the belt ran have no price; add them on the Board (Rules, Model prices) or with conveyor.sh prices add or prices alias" as $h | " (conveyor.sh prices missing lists them)" as $w
          | def names($i): if $i == 0 then $h + $w elif $i == $c then "\($h): \($m | join(", "))" else "\($h): \($m[0:$i] | join(", ")) and \($c - $i) more\($w)" end; ([range(1; $c + 1) | select(names(.) | squeeze | length <= onecap)] | last // 0) as $n | ["prices:\($m | join(","))", "models with no price", "", names($n) | one] # advice first, then whole names that fit in 240 characters (#2008)
        elif $k == "asks" then ["asks\($id)", "card asks you", $n, "\(if $n == "" then who else "\($n) (card \(.card // ""))" end) asks you: \(.question // "")" | one] elif $k == "unserved" then ["unserved:\(.kind)", "kind no lane takes", "", "no lane takes \(.kind) cards: \(.count) queued (Rules, Lanes)" | one]
        elif $k == "tests" then ["tests:\(.issue)", "tests failing on main", $n,
          "the whole test fails on main (\(if $n == "" then "no issue filed" else $n end)): \(.cases | if type == "array" then map(tostring) | join(", ") else "no case named" end)" | one]
        else ["\($k)\(if $id == "" then ":" + (tojson | one) else $id end)", $k, $n, "\($k): \($n) \(.title // .reason // tojson)" | one] end),
    (select($idle) | [$idlekey, "idle", "", $idletext])
  | join("\t")'''


# def owed($pushed): the wake rows of the owed-check lines of state.md (the named argument owed:
# common_wake.owed_lines) whose issue is pushed, "<key> TAB check owed TAB #<n> TAB <text>"; none with no owed.
OWED = r'''def owed($pushed): $ARGS.named.owed // [] | .[] | select(.[0] | IN($pushed[]))
  | ["owed:\(.[0]):\(.[2])", # the issue and the cksum of the line: a line added above another takes none of its key
    "check owed", "#\(.[0])", "a check is owed for #\(.[0]): \(.[1] | one)"];'''


def problems():
    """PROBLEMS, with the owed-check rows' def (OWED) in its place."""
    return SUITE + PUSHED + REF + ONE + STUCKKEY + STUCKROW + LONGWAITROW + OWED + PROBLEMS_BODY


# Ask for history only when the snapshot does not show an awaited or owed issue as pushed.
HISTNEED = PUSHED + r'''pushed(null) as $p | (pushunknown | not) and any($await[], $owed[]; .[0] | IN($p[]) | not)'''

# The snapshot once ps shows the engine it names stopped (health engineStopped) runs or has ended: a card it held is
# no longer held by it (one whose own process is stopped stays, as that stop; one with an overdue test or a
# retry stays as that, and so does one stuck before the stop, its process gone or silent past its limit: health's late).
ENGSTOP = r'''.health.stuck |= map(if .stopped.of? == "engine" then
          ((.stopped.own | objects | select(.pid | numbers) | {pid, since, pids, of: "card"}) // null) as $o
          | if $o then .stopped = $o elif (.cases | type) == "array" or .did != null or .late == true then del(.stopped) else empty end
        else . end)
        | .health.engineStopped = null'''

# The engine the snapshot names stopped: "<pid> TAB <since>".
ENGPID = r'''.health.engineStopped | objects | select(.pid | numbers) | [.pid, .since // "an unknown time"] | @tsv'''

# --status: each record's state now as short plain text (watch_conveyor.py status() says what each line is). Its
# arguments: repo, now, oldafter (the age in seconds past which the snapshot is behind: facts.old_after()) and kept (the
# seconds since a kept snapshot the status falls back to was read, 0 for one read now, null when not known).
# common_wake.py HEALSDEF comes between REF and this (status()).
# HELDWHY, its first part, is the text of each held issue's reasons (open.held), which the review of a DONE-OUTSIDE
# line words the same way (outsideholds(), lib/outsidehold.sh).
HELDWHY = r'''def num: if type == "number" then "#\(.)" else tostring end;
  # A split issue (its parts, or its slices made cards with no GitHub issue: sliceCards; and its last card closed) is held by Conveyor until they finish; a release of it would
  # build nothing (the Board gives it no Queue), so its own hold adds no text and the split reason says what it waits for: the slice cards it still waits for, a shut one as shut (a landed one and one a plain shut ended are not: each so, umbrellas() closes it).
  # A parent with parts and no closed card is not split: its hold is the owner's, and shows as such. One the pick held again after an edit (its you reason's changed, edited() in lib/pick.sh) names who changed it. The benefit hold (standing: NOBENEFIT, a rule of Conveyor's own that no rule change releases) shows by the name the procedures give it.
  def heldwhy($h): ($h.reasons | arrays | any(.[]; objects | .kind == "card" and .step == "closed")) as $closed | ((($h.sliceCards // []) | length > 0) and ($closed or .kind == "split")) as $cards | ($cards or ((($h.umbrella // []) | length > 0) and $closed)) as $split
    | if .kind == "you" then (if $split then empty elif (.changed | type) == "string" then "changed by @\(.changed) after your yes: read it again, then control release" else "your hold: control release" end)
    elif .kind == "label" then "label \(.label): remove the label"
    elif .kind == "rule" then "rule \(.rule): \(if ((.rule | strings | startswith("the line \"")) // false) then "edit the Depends on: line of \($h.issue | num)" else "change the rule" end)" elif .kind == "standing" then "rule no live benefit: ask the owner, and on yes run control release or comment a \"Benefit approved: <reason>\" line on the issue"
    elif .kind == "waits" then "waits for \(.waitsFor | arrays | map(num) | join(" "))"
    elif .kind == "approve" then "waits for your yes"
    elif .kind == "split" or (.kind == "card" and .step == "closed" and $split) then (if $cards then ($h.sliceCards | map(select(.state | IN("landed", "ended") | not) | .card + (if .state == "shut" then " (shut)" else "" end)) | "held as the umbrella of a split: \(if . == [] then "each slice landed\(if any($h.sliceCards[]; .state == "ended") then " or was shut" else "" end)" else "waits for \(join(" "))" end)") else "split: waits for its parts \($h.umbrella | map(num) | join(" "))" end)
    elif .kind == "card" and .step == "blocked" then "card blocked: retry"
    elif .kind == "card" then "card \(.step)\(if .notPushed == true then ", not pushed" else "" end)"
    elif .kind == "parent" then "follow-up of a held issue"
    else .kind end;
  # The whole text of a held issue <h> (an open.held row): each reason (heldwhy), then when the owner released it
  # (released, #1627), joined with "; "; "" for none. foreman status and the review of a DONE-OUTSIDE line both use it.
  def heldtext($h): [($h.reasons | arrays | .[] | objects | heldwhy($h)), ($h.released | strings | "you released it \(.)")] | join("; ");'''
STATUS_BODY = HELDWHY + r'''
  (.belt | if type == "array" then length else 0 end) as $n
  # While the snapshot is behind the card records and the loop runs, the count on the belt is the one of now: loop.json's
  # cards in progress (running: every card in any step), and the landed cards still on the
  # belt for their push (recordsNow), and the line says the snapshot the card lines below come from is behind (#1107:
  # "0 on the belt" while 5 built). It says so only once the snapshot's age now (snapshotAge, plus $kept for a kept
  # snapshot read earlier) is over $oldafter, the age the Health panel calls it Old at (facts.old_after():
  # watch_conveyor.status_belt()); one of no known age is behind.
  | ([.recordsNow | objects | select(.running | numbers) | .running + (.landed | numbers // 0)][0]) as $live
  | (if .recordsNewer == true and $live != null then
      "\($repo): \($live) on the belt now, from loop.json and the card records"
      + (if (.snapshotAge | if type == "number" and ($kept | type) == "number" then . + $kept > $oldafter else true end) then
          " (the snapshot, as of \(.snapshotAt // "an unknown time"), is behind the card records: it lists \($n))" else "" end)
    else "\($repo): \($n) on the belt"
      + (if .recordsNewer == true then " (as of \(.snapshotAt // "an unknown time"), the belt has changed since)" else "" end) end)
    + (if (.tests // .testSummary).noTestsYet? == true then ", no tests yet" else "" end)
    # While the card records changed after the snapshot was made (whether or not the line calls it behind), the loop's
    # count is the one loop.json gives now (recordsNow).
    + (((if (.recordsNow | type) == "object" then .recordsNow | {building} else (.health | objects) // {} end) as $b
      | .health | objects | select(($b.building | type) == "number" and (.builderCap | type) == "number")
      | "; \($b.building) of the cap \(.builderCap)") // ""), (.health | objects | .state | strings | select(startswith("paused: free disk")) | "loop: \(.)"), (.snapshotFailed | objects | select(.error | strings) | "the snapshot could not be made since \((.since | strings) // "an unknown time"): \(.error)"),
  # While the usage guard holds back the picks: its line, as health gives it (guard.said: guardhold(), lib/control.sh).
  (.health | objects | .guard | objects | .said | strings),
  # A decision row the snapshot marks answered (its answer given and not yet read: snapprint(), commands/snapshot.sh) resumes;
  # with its answeredAt, how long ago decide took the answer, so a slow resume shows apart from a late answer.
  (.belt | arrays | .[] | objects | "  \(ref) \(if .step != "decision" then .step elif .answered == true then "answered\((.answeredAt | strings | fromdate? | " \($now - . | if . < 0 then 0 else . end | took) ago") // ""), resumes" else "waits for your decision" end)\((.waitsOn | objects | select(.issue | numbers) | " on \(ref)") // "")"
    + " \((.stepAt | fromdate? | $now - .) // null | if . == null then "?" else took end) \(.title // "" | tostring | gsub("\\s+"; " ") | .[0:60] | sub(" $"; ""))"),
  # Each question the Foreman put to the owner on a blocked card (foremanhas(), lib/foremanfirst.sh, read at each print of
  # the snapshot): after a note --ask that passed its time limit, this line says whether the host stored it (note.py LATE).
  (.needsYou | objects | .blocked | arrays | .[] | objects | select(.foreman | objects | .ask == true)
    | "asked the owner on \(.card) at \(.foreman | .askedAt // .since // "an unknown time"): \(.foreman.note)"),
  # Each such question whose answer's step worked in the last hour (FOREMANDONE, lib/foremanfirst.sh): that step took its
  # card off the blocked cards, so the line above no longer shows that the host stored it.
  (.needsYou | objects | .answered | arrays | .[] | objects
    | "the owner answered \"\(.answer)\" on \(.card) at \(.at): \(.question)"),
  (.queue.waiting | arrays | select(length > 0) | "waiting: " + (map(objects | "\(.issue | num) on \(.waitsFor | arrays | map(num) | join(" "))") | join(", "))),
  ([.queue.cards | arrays | .[] | objects | select(.fromParent | objects | (.waitsFor | arrays | length > 0) or .unread == true)] | select(length > 0) | "waiting: " + (map("\(.card) on " + (.fromParent.parent as $p | if .fromParent.unread == true then "the Depends on: lines of \($p | num), which do not read" else .fromParent.waitsFor | map("\(num) (from \($p | num))") | join(" ") end)) | join(", "))),
  # Each queued kind no lane takes while laneLend is off (queue.unserved, snapshot.sh). Not "cannot start": the loop can still start one with no lane (a retried issue a card waits on, a main-red fix past the cap: lib/run.sh turnpick()).
  (.queue.unserved | arrays | .[] | objects | "no lane takes \(.kind) cards: \(.count) queued (Rules, Lanes)"),
  ([((.queue.order | arrays | .[] | objects | select(.release | strings | . != "") | {r: .release, id: (.issue | num)}),
     (.queue.cards | arrays | .[] | objects | select((.release | strings | . != "") and .held != true and (.card | strings | . != "")) | {r: .release, id: .card}))]
    | group_by(.r)[] | "waits for release \(.[0].r): " + (map(.id) | join(" "))), (.control.order | arrays | select(length > 0) | "pinned: " + (map(num) | join(" "))), (.control.now | arrays | select(length > 0) | "now: " + (map(num) | join(" "))), # the pinned order (control order), first to last, then the now list (control now) the next pick starts before it: an issue as #<n>, a card id as its text
  # A snapshot built before the last change of the control record (controlNewer, snapprint() in commands/snapshot.sh):
  # snapheld() lays the record's order and now lists over the kept ones, but keeps them when the record does not read.
  (select(.controlNewer == true) | "the control record changed after the snapshot (as of \(.snapshotAt // "an unknown time")): its pinned and now lines can be behind"),
  # Each held issue with what holds it and the step that clears it, from its reasons (snapshot.sh, open.held), then when the owner released it (released, #1627); none: the number alone. Then each other open issue the owner released (control.released): one released into the queue.
  # An issue whose landed card is all that holds it and that stays open for unmet Done-when items (landedOpen, a whole number of 1 or more:
  # snapopen.py) waits for no one: it is on a line of its own, not in the held line.
  def lopen: [.landedOpen | numbers | select(. >= 1 and . == floor)] != [];
  ([.open.held | arrays | .[] | objects | select(lopen | not)] | select(length > 0) | "held: " + (map(. as $h | heldtext($h) as $w | ($h.issue | num) + (if $w == "" then "" else " (\($w))" end)) | join(" "))),
  # open null: gh did not list the open issues (snapshot.sh), so no held line can be made, and the status says so.
  (select(type == "object" and has("open") and .open == null) | "held: unknown, the open issues could not be read"),
  ([.open.held | arrays | .[] | objects | select(lopen)] | select(length > 0) | "landed, open: " + (map("\(.issue | num) (landed, open for \(.landedOpen) item(s))") | join(" "))),
  ([.open.held | arrays | .[] | objects | .issue] as $hn | [.open.issues | arrays | .[] | objects | .issue] as $on | [.control.released | objects | to_entries[] | (.key | tonumber?) as $n | select(($n | IN($on[])) and ($n | IN($hn[]) | not)) | {n: $n, at: (.value | if type == "object" then .at else . end)}] | sort_by(.n) | select(length > 0) | "released by you: " + (map("\(.n | num) at \(.at)") | join(", "))),
  (.selfheals | objects | healsline), # never a "needs you" (common_wake.py HEALSDEF)
  ([.suites | arrays | .[] | objects] as $s | ($s | map(select(.ended == null))) as $run
    | if $run != [] then $run[] | suiteline($now)
      else $s | map(select(.ended != null)) | max_by(.ended) | objects | "last " + suiteline($now) end),
  # A release that waits on its notes card (state waiting, notes.card: a record an older engine left) while the loop is
  # paused, with that card still queued and not picked 2 minutes after release-prep queued it: an older engine picks
  # no card under a pause, and the release waits on it with no reason shown.
  (select(.control | objects | .mode == "pause") | (.queue.cards | arrays) as $q
    | (.suites | arrays | .[] | objects | select(.kind == "release" and .state == "waiting") | .notes | objects | .card | strings) as $k
    | first($q[] | objects | select(.card == $k and ((.created | fromdate? | $now - . >= 120) // false)))
    | "release: notes card \($k) waits for the paused loop")'''


def status(heals_def):
    """STATUS, with the self-heals line's def (common_wake.healsdef()) in its place."""
    return SUITE + REF + heals_def + STATUS_BODY
