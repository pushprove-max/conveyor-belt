# upnext() in conveyor.sh, after DEPS, SEE, BENEFIT and LEVEL: the open issues with no card, in pick order. Its arguments are named there.
# The issues a card has, keyed by issue, so each open issue's lookup is one step, not a scan of every card line.
($cards | map({key: (.issue | tostring), value: true}) | from_entries) as $takenk
    # The graph, the landed issues and the lines that name follow-ups, each worked out once (DEPS): worked out again
    # for each open issue, they were most of a snapshot's time.
    | map(.number) as $open | graph($cards) as $g | (if $all == "" then [] else cyclesof($g) | add // [] end) as $cyc
    # A slice that a grown change's filing closes (replaces, on its start line: growcheck(), lib/slices.sh) counts as
    # filed from its parent: an issue that depends on it waits on that parent until it lands. The line is written
    # before the close and is read under the lock: no pick between the close and the edits that move the waits
    # (growafter()) takes such an issue, also one filed after the filing read the open issues. Bug: a pick there took it.
    | landed($cards) as $done | filingnow($cards; readat) as $now # the issues still filing as this list was read (DEPS)
    # The cards a `Depends on: <card id>` line names (carddeps, DEPS) that are done (tadone: TADONE, lib/paths.sh,
    # as testpick() reads them): a card id is done once it, or a later card picked with the same entry, is. A card that
    # `retry` gave back has its lines, its picked line too, in the retried lines, and is not done until a card picked
    # with its entry is. A card split under the rule Split large issues (its split line's result split) closes with
    # its work not built: it is not done. A card of a GitHub issue N has no entry: it is done once a card of N picked
    # after it is, or once N is no longer open, as `Depends on: #N` reads N (its split's umbrella closes N when its
    # slices are done). Bug: an issue that named a card read the line as one not a list of #N, so its wait did not
    # name the card, and it was not picked once the card landed; a card given back or split read as done.
    | ([$cards[], $retried[] | select(.step == "split" and .result == "split") | .card | strings] | INDEX(.)) as $splitc
    | ([$cards[], $retried[] | select(.step == "picked" and (.card | type) == "string" and (.entry | type) == "string") | {key: .card, value: .entry}]
      | from_entries) as $entryof
    | ([$cards[], $retried[] | select((.card | type) == "string" and (.issue | type) == "number" and .issue > 0) | {key: .card, value: .issue}]
      | from_entries) as $issueof
    # A landed line of a card with no GitHub issue whose commit main does not hold ($off: offmain(), lib/lane.sh, of
    # those lines) is not done, as slicetake(), umbrellas() and the Board's split cards read it. Bug: with push off and
    # defaultBranch set to a branch from before a split part landed, the Board showed the part waiting while the pick
    # let an issue that depends on it go ahead.
    | ($off | split("\n") | map(select(. != "")) | INDEX(.)) as $offc
    | ([$cards[] | select(tadone and ((.step == "landed" and $offc[(.sha | strings) // ""] != null) | not)) | .card | strings
      | select($splitc[.] == null)]) as $donec
    | ([$donec[] | ., ($entryof[.] // empty)] | INDEX(.)) as $carddone
    | ([$donec[] | select($issueof[.] != null) | {k: ($issueof[.] | tostring), t: .[1:16]}] | group_by(.k) | map({key: .[0].k, value: (map(.t) | max)})
      | from_entries) as $issuedone
    | def depdone: . as $d | $carddone[$d] != null or $carddone[$entryof[$d] // ""] != null
        or ($issueof[$d] // null | . != null and ((IN($open[]) | not) or ($issuedone[tostring] // "") > $d[1:16])); .
    | ($cards | map(select(.followups)) + [$cards[], $retried[] | .issue as $p | .replaces // empty | .[] | {issue: .n, followups: [$p]}]) as $fc
    # The follow-ups of the cards that landed: on the filed line of a card that has a landed line (cardland(),
    # lib/cardland.sh, files them after the landing) after that line, or on the landed line itself (records written
    # before that order). Bug: a filed line before the landing (an older engine's, withdrawn when that landing was
    # refused) made its withdrawn follow-ups ready once the card landed.
    | ([$cards | to_entries[] | select(.value.step == "landed" and (.value.card | type) == "string") | {key: .value.card, value: .key}] | reverse | from_entries) as $landat
    # So are those of a parent's whole-feature review, on its whole line (wrrec(), lib/whole.sh): its parts landed first.
    | ($cards | to_entries | map(select(.value.step == "landed" or .value.step == "whole" or (.value.step == "filed" and (.key as $k | $landat[(.value.card | strings) // ""] | . != null and . < $k)))
        | .value.followups // [] | .[])) as $ready
    # The issues whose card is filing the slices of their split now: its newest line is the start of file (splitcheck(),
    # lib/slices.sh), written before the first slice is created; the split line comes once each is held or placed.
    | (reduce ($cards[] | select(.issue | type == "number")) as $l ({}; .[$l.issue | tostring] = ($l.step == "start" and $l.of == "file"))) as $filing
    # The cards whose plan of a split (on the start line of their filing) no split line records, neither theirs nor
    # that of a card that finished it (split.resumed), in the live and the retried records, as splitplan() reads them:
    # a card that stopped as it filed, also once `retry` gave it back. Their slices wait until the parent's next card
    # finishes the plan (a kept slice is first made to wait on one filed in place of a withdrawn one it depends on,
    # splitfile()); a plan ended (splitend()) leaves no line, and each of its slices is withdrawn or its card blocked.
    # Bug: after `retry`, a kept slice whose dependency was closed as not planned started before that edit, as nothing
    # held it. (SPLITUNREC, lib/grow.sh, given with this program by upread(), lib/pick.sh.)
    | ($cards + $retried | unrecorded) as $unrecorded
    # The issues each card's split keeps, by the card named in a slice's note: those its own split line and the split
    # lines of cards that finished or ended its plan (split.resumed) filed. A slice of a recorded split that it does not
    # keep (a split not filed, a plan ended, or a failed finish: splitfile() withdraws the kept slices filed before the
    # failure too) is not picked, as the open issues this pick reads can be older than its close. Splits of cards with no GitHub
    # issue (split.cards) file no issue and are not read. Bug: a finish that failed and withdrew the slices recorded the
    # plan, so a pick that read the issues before the close started a withdrawn slice, its one dependency closed.
    | (reduce ($cards[], $retried[] | select(.step == "split" and (.split.cards? | not)) | [.split.filed? | arrays | .[] | numbers] as $f
        | (.card, (.split.resumed? // empty)) | strings | {c: ., f: $f}) as $k ({}; .[$k.c] += $k.f)) as $kept
    # The slices a card that finished such a plan (split.resumed) recorded, each with the slices now in the places it
    # depends on (split.filed by split.slices[].dependsOn) and the time of its split line. The card makes a kept one wait
    # on a slice filed in place of a withdrawn one before its split line (splitfile()), but the open issues this pick
    # reads can be older than that line: a slice whose Depends on: lines, as read here, do not name each of them is not
    # picked, unless the read of the issues began in a second after that line's (readAt, openissues(), lib/issues.sh:
    # this host's clock, as the line's time): then the read is newer than the edit, and its Depends on: lines are the
    # owner's. A read with no readAt, or one in the line's own second, can be older than the edit (GitHub's updatedAt
    # cannot say: an edit in that second before the card's has the same time), so it holds the slice until the next
    # read. Bugs: a pick that read the open issues before that edit and the records after the split line started the
    # slice before its dependency; a dependency the owner took off (`control depends <issue> remove`) held the slice
    # until someone wrote it back.
    | (reduce ($cards[], $retried[] | select(.step == "split" and (.split.resumed? | type == "string")) | .time as $t | .split
        | (.filed | arrays) as $f | .slices | arrays | to_entries[] | ($f[.key] | numbers) as $n
        | {n: $n, t: $t, d: [.value.dependsOn | arrays | .[] | numbers | select(. >= 1) | $f[. - 1] | numbers]}) as $s ({}; .[$s.n | tostring] = {d: $s.d, t: $s.t})) as $resumed
    # The lines of an issue's own text are bodylines, as splitmade() reads them (BODYLINES, lib/grow.sh, given with this
    # program by upread(), lib/pick.sh, which reads the issues through ownbodied()): not in a fenced code block, as the
    # one fence reader (pylib/fences.py) reads it, and not quoted. Bug: an issue that quoted a slice's note was held as
    # that slice.
    | # Why a slice of a split is not picked yet (null: it may be): its split is being filed now, it is of a plan not
      # recorded, its split was recorded without it, or its recorded dependencies are not yet in the issue
      # read. A rule, so a list of all issues, the Board and a run limited by --only show it and name why. Its note is
      # read on any line of its own text, as splitmade() finds it there: an owner may write above it.
      def splitwait: .number as $no | [bodylines[] | splitnote] as $s
        | (first($s[] | select($filing[.p] == true) | "the split of #\(.p), whose slices are being filed now")
          // first($s[] | select($unrecorded[.c // ""] == true) | "the split of #\(.p) that card \(.c) stopped filing, until a card of #\(.p) records it or withdraws this slice")
          // first($s[] | select(.c != null and ($kept[.c] | arrays | any(.[]; . == $no) | not)) | "the split of #\(.p) by card \(.c), whose records do not keep this slice")
          // (needs as $h | $resumed[$no | tostring] as $r
              | if $r == null or (($r.t | type == "string") and (.readAt | type == "string") and .readAt > $r.t) then null else $r.d - $h end
              | if . == null or . == [] then null
              else "the split that a later card finished, until this issue's Depends on: lines name \(map("#\(.)") | join(", "))" end)); .
    # --only takes the slices of a split for size too (a grown line's filed, growcheck()), with those of a card `retry`
    # gave back (approved(): a parent blocked for the owner's yes), whose grown line is in $retried; they are no
    # followups for waits(), as each such slice depends on its parent, and would wait on itself. They are taken only once
    # their parent has landed: until then they wait on it, and a parent that blocked (for the owner's yes) kept the run
    # polling for a slice it could not build.
    # It takes the parts of a parent it names too (its GitHub sub-issues): the parent itself is never built, so without
    # them the run had nothing to build. Follow-ups and parts are taken in turn until neither adds an issue, so the
    # follow-up a part filed (a closed part too: it is not picked, as it is not open), and the parts of a follow-up, are
    # taken as well.
    # The records it grows from are built only for --only: a pick or snapshot without it never reads them.
    | . as $is | (if $only == null then null else
        ($cards | map(.followups //= (if .issue | IN($done[]) then .grown.filed else null end))
          + [$retried[] | select(.grown.filed and (.issue | IN($done[]))) | {issue, followups: .grown.filed}]) as $upc
        # An open issue whose parent (umbrella, as GitHub has it now) is in it: a part of a closed one (lib/issues.sh onlyparts()).
        | def withparts: . as $o | . + [$is[] | select(.number | IN($o[])) | (.parts // [])[] | .number | numbers]
            + [$is[] | select(.umbrella | numbers | IN($o[])) | .number] | unique;
          def grow: . as $o | (ups($upc; $o) | withparts) as $n | if $n == ($o | unique) then $n else $n | grow end;
          $only | grow end) as $only
    | ($retried | map(.issue) | unique) as $again
    | ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | localtime | .[3] != $sh) as $loud
    | map((.labels | map(.name)) as $l
      | select($only == null or (.number | IN($only[])))
      | select($l | index($built) | not)
      | select($takenk[.number | tostring] | not)
      # A parent (an issue with GitHub sub-issues, parts: openissues()) is never built: its parts are the work, and
      # umbrellas() closes it once each is closed or landed.
      | select((.parts // []) == [])
      | select($mode != "retried" or (.number | IN($again[])))
      | select(($l | index($fu) | not) or (.number | IN($ready[])) or (.body // "" | test("^Follow-up to #[0-9]+ \\(Conveyor card ") | not))
      | . + {later: ($l | index($fu) | not), p: level($l; $prio), rank: rank($l; $prio), again: (.number | IN($again[])),
             waits: (waitsof($fc; $open; $done; $now) + [carddeps[] | select(depdone | not)] +
               [select(.number | IN($ctl.now[]?) | not) | $cover["#\(.number)"] | strings]),
             before: ($ctl.rules.visible != false and before($area; $np)), stuck: ($all != "" and (reach($g; .number) | any(IN($cyc[]))))})
    # forced: `control force` lets it past its open dependencies, only while the dependency guard is off.
    # hold: the control record holds it, or someone outside the project opened it (OPENEDBY), or a collaborator while
    # startCollaborator is held, or it is a follow-up filed held (filedheld), and the owner has not released it
    # (startSeen): held here too, before adopted() or askfiled() (lib/decision.sh) saves the hold, or when it cannot
    # know who opened it.
    | map(. + {forced: (.waits != [] and $ctl.depGuard == false and (.number | IN($ctl.forced[]))),
        hold: ((.number | IN($ctl.held[])) or ((heldnew($ow; $ctl) or filedheld($fu)) and (.number | IN($ctl.startSeen[]) | not))), rule: (([.labels[].name | select(IN($ctl.rules.never[]))] | sort | .[0])
        // (if .later | not then (if $ctl.rules.followups then null else "follow-ups" end) elif $ctl.rules[.p] == false then .p else null end)
        // (if $loud and (.title // "" | startswith("Test-speed survey, ")) then "the survey hour" else null end)
        // (if .number | IN($guarded[]) then (if $ctl.guard5h then "the usage guard" else "the weekly limit guard" end) else null end)
        # A slice of a split not yet held or placed as its parent is (splitplace()), or not yet known to wait on what it
        # depends on (splitwait).
        // splitwait
        # A Depends on: line it cannot read (baddeps, DEPS) would otherwise count as only the #N it holds (none for
        # `# 2 3`, #2 alone for `#2 3`), and the issue would start before the other issues it names. A line of one
        # card id (cardbaddeps) is read: the issue waits on that card (waits, above).
        // (cardbaddeps | badrule)
        # Last: the benefit hold (BENEFIT) is the one rule a run limited by --only waits on (pick.sh), so a rule that no
        # approval clears, above, is named first, not hidden behind it.
        // (if benefitwait then $nobenefit else null end))})
    # named: the issues another open issue waits on (a Depends on line), read before the filter below drops the waiting
    # issues. Of equal owner order, follow-up position and priority, one of them is picked first: it unblocks others.
    | (reduce (.[] | .number as $m | .waits[] | numbers | select(. != $m)) as $d ({}; .[$d | tostring] = true)) as $named
    | map(select($all != "" or upready))
    | sort_by(.number as $n | ($ctl.order | index($n)) // ($ctl.order | length), .later, .rank, ($named[.number | tostring] | not), .createdAt)
