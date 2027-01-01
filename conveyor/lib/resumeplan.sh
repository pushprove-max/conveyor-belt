# SPDX-License-Identifier: Apache-2.0
# How a card takes up the kept work of a retried one, decided from facts alone (resumedecide(), for resumeplan(),
# lib/card.sh), and the ledger of a card's fix rounds and the reviews that answered them (roundstate()).
# Sourced by lib/card.sh.

# The resume mode and its gates, with no git call, file or global. <facts> is one JSON object, made by resumeplan():
#   patch: applied (plainly, or with m3 by the three-way try for a card that goes on to a session), merged (three ways,
#     for a card that would land with no review or whose review loop had finished), port (no longer applies), stale
#     (git cannot parse it) or none; from: its card; owner: the owner's name; rland: owner-land, review-land or ""
#   yeskept, testkept, dwunmetkept: what those functions say of it; wasRebaseConflict: a landing conflict blocked it
#   keptVerdict: GO, NO-GO or none; keptReviewOwn: the kept review is that card's own, so the review of that patch
#   keptway: keptway()'s word, "" with no issue or with rland; sameyes, conditional: of the issue as it is now
#   heldto: the card is held to the section approved before the build; visibleMatches: the kept review says it matches
#   mockupSame: the kept review read this card's mockup; inhFrom: the issue whose yes is inherited, or ""; inhPart: the
#   kept review says the change is part of that yes; hasNotes: the retry carries the owner's feedback
# It prints {mode: land, review, session, port, merge, stale or "" (built from nothing), fin: the kept verdict when one
# review of a port or merge is left, tland: start at the tests, dwtest: tests then one review, mg: merged for a card that
# had no session due, rland, resetPatch: take the kept patch out again, clearFinEnd: fin was dropped, note}.
resumedecide() { # <facts>
  jq -c '. as $f | "the kept patch of card \(.from)" as $kp | (.rland == "owner-land") as $ordered
    # The port of a patch the owner approved (yeskept): one review of it alone, where that patch would land unreviewed.
    | (.yeskept and .rland == "" and (.wasRebaseConflict | not)) as $yk
    | def fullloop: .fin = "" | .clearFinEnd = true;
      def kept($how): (if $f.m3 then "merged \($kp) onto main" else "resumed from \($kp)" end) + $how;
      def onto($how): "\($kp) no longer applies to main: one session brings it onto main\($how), then review";
      def rereview($why): .mode = "review" | .note = "reviewing \($kp)\($why)";
      {mode: "", fin: "", tland: false, dwtest: false, mg: false, rland: $f.rland, resetPatch: false, clearFinEnd: false, note: ""}
    | if $f.patch == "applied" then
        .mode = "session" | .note = kept(": one session, then review")
        | if $f.yeskept then .mode = "land" | .note = "landing from \($kp): no build and no review"
          elif $f.testkept then .mode = "land" | .tland = true | .note = "starting at the tests from \($kp): no build and no review"
          elif $f.dwunmetkept and ($f.m3 | not) then .mode = "review" | .dwtest = true | .note = "starting at the tests from \($kp): no build, one review after"
          else . end
        | if $f.rland != "" then .mode = "land" | .note = "landing from \($kp): no build and no review, its review\u0027s findings filed as follow-ups" else . end
      elif $f.patch == "merged" then
        # A clean merge gets the one review of a port with no session before it. One that would land as a plain apply does goes through the land checks below.
        .mg = true | .fin = $f.keptVerdict | .mode = "merge" | .note = "merged \($kp) onto main: no session, one review of the merged change"
        | if $f.rland != "" or $f.yeskept then .mode = "land" elif $f.testkept then .mode = "land" | .tland = true else . end
      elif $f.patch == "port" then
        .mode = "port" | .note = onto("")
        # Its loop finished: only a landing conflict blocked it, and the kept review is the review of that patch (a GO, or a last NO-GO whose follow-ups are filed once it lands); or a retry by an
        # order to land; or its card stopped for the yes of the owner after that review (bug: it went round the full loop again). One review of the port alone, then tests and landing.
        | if ($f.wasRebaseConflict or $f.rland != "" or $f.yeskept) and $f.keptReviewOwn and $f.keptVerdict != "none" then
            .fin = $f.keptVerdict | .note = "\($kp) finished its review loop and no longer applies to main: one session brings it onto main, then one review of that port alone"
          else . end
      elif $f.patch == "stale" then .mode = "stale" | .note = "\($kp) cannot be read: built from nothing"
      else . end
    # A kept patch lands unreviewed only on the issue its review read (keptway(): the body its card kept when it stopped for the yes, on a landing conflict, or in its Test step). A body changed
    # since: the patch is built on and reviewed against the issue as it is now. A section of what customers or staff will see changed since: the issue asks for another change, built from
    # nothing, a port too (bug: it ported the refused change). Not for a retry by an order to land: its card kept no body, and the order lands it.
    | if $f.rland != "" then .
      elif .mode == "land" and $f.keptway == "review" then
        .mode = "session" | .note = (if $f.m3 then kept(": one session, then review") else kept(": the issue changed since its review: one session, then review") end)
      elif (.mode | IN("land", "port", "merge")) and $f.keptway == "build" then
        .mode = "" | fullloop | .resetPatch = true
        | .note = "the issue\u0027s section of what customers or staff will see changed since the review of \($kp): built from nothing"
      else . end
    # The yes of the owner with a condition: the kept review was written before that line was, so nothing has held the change
    # against the condition. The reviewer does (an unmet condition is a finding, and its fix session builds it). Not so for a card blocked in its Test step on the issue as its review
    # read it, approval lines word for word (keptway wait, sameyes): that review came after the line and held the change to it.
    | if .mode == "land" and ($ordered | not) and $f.conditional and ((.tland and $f.keptway == "wait" and $f.sameyes) | not)
      then rereview(" against the condition of \($f.owner)\u0027s yes: no build") else . end
    # Held to the section approved before the build: a kept review that did not say the change matches it was
    # not asked (or said it differs, and no second yes has come since), so the kept patch is reviewed against it: no build.
    | if .mode == "land" and ($ordered | not) and $f.heldto and ($f.visibleMatches | not)
      then rereview(" against the change \($f.owner) approved before the build: no build") else . end
    # The approved mockup: the kept review read the copy its card kept (block(), lib/push.sh). Another copy now (or one where it read none) is a spec no review held the change to. Not for an order to land.
    | if .mode == "land" and $f.rland == "" and ($f.mockupSame | not)
      then rereview(" against the approved mockup stored since its review: no build") else . end
    # A follow-up whose parent (or an issue up its chain) has the yes of the owner: a kept review that gave no INHERITED
    # answer was not asked whether the change stays inside that yes, so the kept patch is reviewed again (no build):
    # the card neither lands unasked nor blocks on the same review at every retry. So is one whose answer was
    # "beyond": that answer was given against the approval line as it was then, and the yes up the chain may since
    # have grown to cover the change; only a kept "part" lands unreviewed.
    | if .mode == "land" and ($ordered | not) and $f.inhFrom != "" and ($f.inhPart | not)
      then rereview(": is its visible change part of the yes of #\($f.inhFrom)? No build") else . end
    # The port of an approved kept patch has one review of it alone only where that patch would land unreviewed: each check above that sends such a patch to a session or a review gives its port the full loop.
    | if .mode == "port" and $yk and .fin != "" and ($f.keptway == "review" or $f.conditional
          or ($f.heldto and ($f.visibleMatches | not)) or ($f.inhFrom != "" and ($f.inhPart | not)))
      then fullloop | .note = onto("") else . end
    # A kept patch merged three ways (mg) never lands unreviewed: one still land after the checks above gets the one review of the merged change, then its tests (not tland: no start at the
    # tests); one sent to a review or a session by them, or built from nothing, goes round the full loop (no fin).
    | if .mg and .mode == "land" then .mode = "merge" | .tland = false | .note = "merged \($kp) onto main: no session, one review of the merged change"
      elif .mg and .mode != "merge" then fullloop else . end
    # The feedback the owner wrote for the retry needs a session to read it.
    | if $f.hasNotes | not then .
      elif .mode | IN("land", "review", "merge", "session") then
        (if .mode == "session" then . else .note = kept(" with owner retry feedback: one session, then review") end)
        | fullloop | .mode = "session" | .tland = false | .dwtest = false | .mg = false | .rland = ""
      elif .mode == "port" and .fin != "" then fullloop | .rland = "" | .note = onto(" with owner retry feedback")
      else . end
    | if .mode | IN("", "stale") then .rland = "" else . end' <<<"$1"
}

# The fix rounds of a card and the reviews that answered them, in <worktree>.rounds/events.jsonl, one JSON line each, only
# ever added to: {"event": "round", "round": <n>} as round <n> is recorded (rounded(), lib/donewhen.sh) and {"event":
# "reviewed", "reused": true or false} as a review gives a verdict after it (cardreview(), lib/card.sh). <events> is
# that text. It prints {answered: a verdict stands since the last round, which a reused review gives too, untold: no
# review session was told the last round, as a reused review was written before it (bug: a retry's first review lost
# the round's finding ids and diff), round: its number or null}. A line of another shape is an error.
roundstate() { # <events>
  jq -cs 'map(if (.event == "round" and (.round | type) == "number") or (.event == "reviewed" and (.reused | type) == "boolean") then .
      else error("not a fix round event: \(tojson)") end)
    | (map(.event == "round") | rindex(true)) as $r
    | {answered: (last.event == "reviewed"), untold: (.[($r // -1) + 1:] | all(.event == "round" or .reused)), round: (if $r then .[$r].round else null end)}' <<<"$1"
}
# The two reads of it. A rounds folder kept before the ledger was there has none: its empty files answered and told, which
# nothing writes now, say the same. The ledger is read with cat: bash's $(<file) succeeds, empty, when the read itself fails.
roundanswered() { # <worktree>: 0 when a verdict stands since its last round; 1 when none does; 2 when the ledger cannot be read
  local s
  [ -e "$1.rounds/events.jsonl" ] || { [ -e "$1.rounds/answered" ]; return; }
  s=$(cat "$1.rounds/events.jsonl") && s=$(roundstate "$s") && s=$(jq .answered <<<"$s") || return 2
  [ "$s" = true ]
}
rounduntold() { # <worktree>: 0, with the number of its last round (nothing with no round), when no review session was told it; 1 when one was; 2 when the ledger or the findings cannot be read
  local s r=''
  if [ -e "$1.rounds/events.jsonl" ]; then
    s=$(cat "$1.rounds/events.jsonl") && s=$(roundstate "$s") && s=$(jq -r '"\(.untold) \(.round // "")"' <<<"$s") || return 2
    read -r s r <<<"$s"
    [ "$s" = true ] || return 1
  elif [ -e "$1.rounds/told" ]; then return 1; fi
  # The findings of a folder kept before the ledger.
  [ -n "$r" ] || [ ! -e "$1.rounds/findings.jsonl" ] || r=$(jq -rs 'last | .round // empty' "$1.rounds/findings.jsonl") || return 2
  [[ ! $r =~ ^[0-9]+$ ]] || echo "$r"
}
# Ends what rounded() (lib/donewhen.sh) began when its card ended after the last round's line went in the ledger and before
# the round's findings were renamed into place. Called on a retry's copy, before anything reads it.
roundsettle() { # <worktree>: fails when the ledger cannot be read or the rename fails
  local s f
  [ -e "$1.rounds/events.jsonl" ] || return 0
  s=$(cat "$1.rounds/events.jsonl") && s=$(roundstate "$s") && s=$(jq '.round // empty' <<<"$s") || return 1
  f=findings.$s.jsonl
  [ -z "$s" ] || [ ! -e "$1.rounds/$f" ] || roundin "$1" mv -fT -- "./$f" ./findings.jsonl
}
# Runs <command>, which names its files there as ./<name>, in the rounds folder; fails, and runs nothing, when that is not
# the real folder beside the worktree. A process a session left running can swap the folder for a symlink at any moment:
# so the folder is entered first, then where that led is asked of the system (env pwd: bash's own pwd says what it
# remembers), and a later swap changes nothing outside. Bug: a check of the path, then a write by it, wrote in the linked folder.
# It is asked again after <command>: a folder moved away meanwhile has the work where no later reader of the path finds it, so
# that fails too. It runs in this shell, not in a subshell, so a card ended in <command> ends here.
roundin() { # <worktree> <command...>
  local was=$PWD p r=1
  p=$(cd "${1%/*}" && env pwd -P) && cd "$1.rounds" || return 1
  p=${p%/}/${1##*/}.rounds
  [ "$(env pwd -P)" = "$p" ] && "${@:2}" && [ "$(env pwd -P)" = "$p" ] && r=0
  cd "$was" && return "$r"
}
# Writes what <command> prints to <name> in the rounds folder: whole to a new file, then renamed, or not at all. A session
# can leave any name there as a symlink: a write through it overwrote a file outside, and a rename replaces it (dwkeep(),
# lib/dwwhy.sh, does the same). And a card ended in a plain write left an empty ledger, which hid what the old empty files say.
roundput() { # <worktree> <name> <command...>
  roundin "$1" roundwrite "${@:2}"
}
# dd makes the new file, for its owner alone, and fails on a name that is there (conv=excl: O_EXCL), so it follows no symlink put
# at it. Bash's set -C does not do: it opens a FIFO or a device there, through a symlink too. When dd fails, cat takes the
# rest: <command> runs in this shell, which a closed pipe would end.
roundwrite() { # <name> <command...>: roundput()'s, in the rounds folder
  local f o w r=0
  f=$(mktemp -u ./new.XXXXXX) || return 1
  exec {o}> >(umask 077; dd of="$f" conv=excl status=none || { cat > /dev/null; exit 1; }) || return 1
  w=$! # before <command>, which may start others
  "${@:2}" >&"$o" || r=1
  exec {o}>&-
  wait "$w" || r=1
  [ "$r" = 0 ] && mv -fT -- "$f" "./$1" || { rm -f -- "$f"; return 1; }
}
# The text <name> there has now, for the write that adds to it; nothing when it is not there. A symlink is not the engine's file: an error.
roundold() { # <worktree> <name>
  [ ! -L "$1.rounds/$2" ] && { [ ! -e "$1.rounds/$2" ] || cat "$1.rounds/$2"; }
}
roundevents() { # <worktree> <new lines>: the ledger with them
  roundold "$1" events.jsonl && printf '%s\n' "$2"
}
# The two writes of it. Each fails when its line could not be written.
roundrecorded() { # <worktree> <round>
  roundput "$1" events.jsonl roundevents "$1" "{\"event\":\"round\",\"round\":$2}" && roundin "$1" rm -f ./told ./answered
}
# A reused review that starts the ledger of a folder kept before it, whose last round a review session was told, says so first: alone it would say untold.
roundreviewed() { # <worktree> <reused: true or false>
  local l=''
  [ "$2" = false ] || [ -e "$1.rounds/events.jsonl" ] || [ ! -e "$1.rounds/told" ] || l='{"event":"reviewed","reused":false}'$'\n'
  roundput "$1" events.jsonl roundevents "$1" "$l{\"event\":\"reviewed\",\"reused\":$2}"
}
