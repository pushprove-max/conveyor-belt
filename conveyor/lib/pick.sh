# SPDX-License-Identifier: Apache-2.0
# Under the lock: the next qualifying issue that has no card yet: a follow-up (label conveyor-followup) before any
# other issue, then highest priority first, then oldest. An issue with any card is skipped: an open one is in
# flight or stopped mid-card, a blocked one waits on the owner, who gives it back with `retry`. An issue named in the
# retried file is a retried one: `pick retried` takes only those, and the answer says whether the pick is one
# ("<card> <issue> <true|false>"), because a retried card does not count toward a run's max-cards. A run limited by --only also takes the follow-ups
# filed from the issues it lists, and theirs: the filed and landed lines name them, the whole chain (ups() of DEPS, lib/prompts.sh).
# A follow-up Conveyor filed (its body opens "Follow-up to #N (Conveyor card ...") is taken only once its parent's
# filed line after its landed line names it (or the landed line itself, as an older engine wrote it). It is filed
# after its parent lands (landfile(), lib/cardland.sh); a follow-up an older engine filed before a landing that was
# refused, and could not withdraw, is never taken, as main may not hold the change it is to be built on. Any other
# open conveyor-followup issue, one given the label by hand, has no parent to wait for and is taken like the rest.
# No label but awaiting-deploy holds an issue back (no skip list); it holds every issue back, a follow-up
# too: its code is on main already.
# upnext() is that order as a list, every qualifying issue with no card: pick takes its first, the snapshot shows its
# first ten.
# The control record comes on top of all that. Each such issue gets hold (the record holds it) and rule (the
# rule that excludes it: an area label never built, "follow-ups", its priority, or the usage guard while an
# account of the seats the record keeps for it is at the guard (cardheld()); null for none); those are left out
# of the list unless it is asked for whole (`all`, the snapshot's). The issues of the order list come first, in its
# order, then the order above. pick takes nothing at all unless the loop is running (state, above): it is handed the
# reading's percent and the open issues, both asked for before the lock (each may wait on the network, and every
# card's line waits on the lock), and reads the record itself under the lock.
# Dependencies (DEPS above) come on top of that too: each issue gets waits (the open issues it depends on, and
# the open follow-ups filed from them and from theirs, less those whose newest card landed, push on or off) and,
# in the whole list, stuck (it waits, through the chain, on an issue in a cycle: nothing will ever clear it). An issue
# that waits is left out of the list unless it is asked for whole, like a held one. A dependency that is open and not
# landed is waited for whatever keeps it off the belt (held, a label, blocked, building, waiting for a yes). That is the dependency guard of the
# control record, on unless `control dep-guard off`: only then does an issue `control force` names (forced) go into the
# list while it waits; nothing else (a release, the order list, a retry) lets one through.
# Approve before build (SEE above): an issue whose section names a change and that has no approval line gets
# before (unless the control record's rule "visible changes need the owner's yes" is off), and is left out of the list unless it is asked for whole, like a held one.
# The benefit check (BENEFIT, jq: benefitwait, lib/benefit.sh) holds an issue for the owner's yes on its benefit: a
# line of its text, outside a code fence, starts `Benefit:` or `Guards:` and says `Not measured` or `No live case`, and
# it has no benefitYes (benefityes(), lib/benefit.sh): an approval line in the owner's comment, the label
# `benefit-approved` the owner added, or an approval line in a text no other account saved such a line in. A
# collaborator or member (OPENEDBY's collaborator) can write or edit an issue's text, so a line alone is no yes. A
# `Visible change approved:` line is no yes to the benefit, and the rule "visible changes need the owner's yes" does
# not turn it off. Such an issue gets the rule NOBENEFIT, as the run names it; the Board shows it as a rule of
# Conveyor's own (snapshot.sh), not one of Rules.
NOBENEFIT='no live benefit: a "Benefit:" or "Guards:" line says "Not measured" or "No live case"; the owner releases it with a "Benefit approved:" line in a comment, the label benefit-approved, or a "Benefit approved:" line in the issue text when no version of the text that another account saved has a line whose letters start with "Benefit" and that is no "Benefit: " line with whitespace after the colon (an approval line, a quote, a heading, a "Benefit:" line without a space after the colon, or a typo of one)'
# A run limited by --only that finds nothing to pick hears `wait` when an issue of its list is held, waits or
# waits for approval before its build (or for the owner's yes on its benefit, NOBENEFIT), and is not excluded or
# stuck: the run goes on polling for
# it instead of ending (a held one is neither landed, closed nor blocked: it is built once released).
# The weekly or monthly test-speed survey's card (lib/survey.sh) measures while the machine is quiet: its issue (titled
# "Test-speed survey, ...") gets the rule "the survey hour" outside the pack's test.surveyHour, local time
# (CONVEYOR_NOW when set), so it is picked only in that hour, on whichever day the loop has room for it then.
# UPREC and UPOLD, when set (the snapshot's), name files of what health reads of the card records and of the retried
# lines (HEALTHLINE, lib/views.sh: every field the order below reads), from their kept summaries: the snapshot then
# reads only the lines past them, not every line of the records each time (#398).
# Whether an issue in upnext.jq is ready to pick: defined once here so both jq/upnext.jq and upread()'s combined --only
# read use the same filter.
UPREADY='def upready: (.hold | not) and .rule == null and (.waits == [] or .forced) and (.before | not);'
upnext() { # <open issues json> [retried] [all] [the control record, when the caller has read it]
  local k
  # pick() reads the queue once a pass, its plan outside the records' lock and its commit under it (UPKEPT/UPALL/UPLANE,
  # set by upplanread(), lib/pickplan.sh): its pick, pickonly() and lanequeue() hit the cached result without a second read.
  upkey k "$@"; if [ -n "${UPKEPT:-}" ] && [ "${UPKEY:-}" = "$k" ]; then printf '%s\n' "$UPKEPT"; return 0; fi
  if [ -n "${UPALL:-}" ] && [ "${UPALLKEY:-}" = "$k" ]; then printf '%s\n' "$UPALL"; return 0; fi
  if [ -n "${UPLANE:-}" ] && [ "${UPLANEKEY:-}" = "$k" ]; then printf '%s\n' "$UPLANE"; return 0; fi
  upread "$@"
}
# upnext()'s reading of the queue, every time it is called. jq's status 3 is a compile error: upnext.jq does not fit the defs given with it (the file is read at the loop's commit, jqran(), lib/paths.sh, so a new commit's file no longer meets old defs: #2645); said in one line, and marked for the loop's turn (PICKJQ, run()), which restarts on the new code at once when its code is stale (turnbroke(), lib/run.sh).
upread() { # <open issues json> [retried] [all] [the control record, when the caller has read it]
  local c=${4:-} sh cards old gd n tsv e rc prog is off
  # While the release limit is on (RELONLY, set by pick(), overlap() and drypick() from rellimit()), only that release's issues:
  # filtered inside jq below so one upread() serves batch plan reads (UPREAD_ALL, UPREAD_RET, UPREAD_LN) too.
  [ -n "$c" ] || c=$(ctl) || return 1
  jqran prog upnext.jq && packget test.surveyHour sh && is=$(benefitmarked "$1") && is=$(ownbodied "$is") || return 1 # is: the issues as benefitwait reads them (lib/benefit.sh), and as bodylines reads a slice's note (lib/grow.sh); prog: upnext.jq of the loop's commit, which fitsits defs below (lib/paths.sh)
  # The open issues whose own seats' accounts are at the guard: the pick, the same-file check, the dry pick and the
  # Board's order all leave them out, so none of them names an issue the loop will not start.
  # None held starts no jq to write the empty list (#1542). The list goes to jq as a file, not an argument: a big list
  # (bodies included) is over the argument limit, and a jq that does not start must stop the pick, not read as none held.
  gd=$(jq -r --slurpfile i <(printf '%s' "$1") 'select((.guard // .guard5h) != null) | .cards // {} | keys[] | select(tonumber? | IN($i[0][].number))' <<<"$c" \
    | while read -r n; do ! cardheld "$c" "$n" || echo "$n"; done) || return 1
  [ -z "$gd" ] && gd='[]' || gd=$(jq -cs . <<<"$gd") || return 1
  # Read first, one after the other: a read that fails stops the pick (a process substitution's failure is not
  # passed back, and jq would read no cards at all, so every issue with a card would be picked again).
  if [ -n "${UPREC:-}" ]; then cards=$(<"$UPREC") && old=$(<"$UPOLD") || return 1
  else cards=$(recs) && old=$(olds) || return 1; fi
  # Each card of the landed list (landedall(), lib/records.sh) as its landed line, and the end lines of the ended list
  # (endedrecs()): their lines went to the archive, and their issues are still taken, landed or shut. They go before the
  # live lines, as older cards: an issue's newest card is a live one (landed(), DEPS; the issues filing slices).
  tsv=$(landedall) && e=$(endedrecs) || return 1
  [ -z "$e" ] || cards=$e$'\n'$cards
  [ -z "$tsv" ] || cards=$(jq -cR 'split("\t") | select(length >= 2 and (.[1] | test("^[0-9]+$")))
    | {card: .[0], issue: (.[1] | tonumber), step: "landed", sha: (.[2] // ""), time: (.[3] // "")}' <<<"$tsv")$'\n'$cards || return 1
  # The landed commits of the cards with no GitHub issue that main does not hold (offmain(), lib/lane.sh): such a card
  # is not done (upnext.jq). Main unread, or a read that fails: none, and each landed line is done, as slicetake() reads it.
  # A command that did not load lib/lane.sh is refused, not read as none: its pick counted every landing done.
  declare -F offlanded >/dev/null || { echo "conveyor: the pick needs offlanded() (lib/lane.sh), which this command did not load" >&2; return 1; }
  off=$(offlanded <<<"$cards") || off=''
  jq -c --slurpfile cards <(printf '%s' "$cards") --slurpfile retried <(printf '%s' "$old") --rawfile off <(printf '%s' "$off") --arg mode "${2:-}" --arg built "$BUILT" --argjson only "${ONLY:-null}" --argjson sh "$sh" \
    --argjson ctl "$c" --argjson ow "${PACKOWNERS:-[]}" --arg all "${3:-}" --arg fu "$FOLLOWUP" --argjson prio "$PRIOS" --arg area "$AREA" --argjson np "$NONPRODUCT" --argjson guarded "$gd" --arg nobenefit "$NOBENEFIT" \
    --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --argjson rel "${RELONLY:-null}" --arg upall "${UPREAD_ALL:-}" --arg upret "${UPREAD_RET:-}" --arg upln "${UPREAD_LN:-}" --argjson lonly "${UPREAD_LONLY:-null}" --arg lmode "${UPREAD_LMODE:-}" \
    "$DEPS$SEE$BENEFIT$BODYLINES$SPLITUNREC$LEVEL$OPENEDBY$UPREADY def tadone: $TADONE; def _run(\$only; \$mode; \$all): ($prog"$'\n'") | map(del(.benefitmarked, .ownbody)) | if \$rel == null then . else map(select(.number | IN(\$rel.issues[]))) end; (if \$upall != \"\" then _run(\$only; \$mode; \"all\") as \$a | (\$a | map(select(upready) | .stuck = false)), \$a else _run(\$only; \$mode; \$all) end), (if \$upret != \"\" then _run(\$only; \"retried\"; \"\") | map(.number) else empty end), (if \$upln != \"\" then _run(\$lonly; \$lmode; \"\") else empty end)" <<<"$is" || { rc=$?; [ "$rc" != 3 ] || { echo "conveyor: the pick's program $CODE/jq/upnext.jq does not compile on this loop's commit ${RAN:-(not known)}" >&2; [ -z "${PICKJQ:-}" ] || : > "$PICKJQ"; }; return "$rc"; }
}
# One Conveyor per machine (docs/setup.md, Run): the machine's settings are the host file's, over every project's loop.
# cap is the most cards building, reviewing or testing at once on this machine across every project (each project's
# own cap, its control record's, is its most at once on top); mode "pause" pauses every project (room()). Unset, each
# sets nothing: only the projects' own caps apply. Cards already running are never stopped by either.
# MACH holds, under MACH/lock, one file per project loop that asked (MACH/slots/<project>.json, a folder of their own,
# so no project's name takes the machine loop's own file, MACH/loop.json): {pid, started, running, wants, last}: its cards
# running at its last turn (or since, one more for each card granted), whether a card of it waits for a slot, and its
# place in the round-robin (last: the machine's count of slots granted when it last got one; MACH/seq is that count).
# A file whose loop is gone counts for nothing once no card of it runs (run: its project's run lock, which they hold). RUNNING is the loop's count of its cards running at this turn, set by
# run() before a pick; a pick outside a loop (none) never asks. A card a card on the belt waits on (urgent()), and a
# main-red fix (redfix()), go past their project's cap, never past the machine's.
MACH=${HOST%/*}/machine; MSLOT=$MACH/slots/$RTAG.json; RUNNING=''
# The restart's marker (machinerestart(), lib/machine.sh): {pid, started, since} of the machine-restart that waits for
# every project's cards to end. While that process lives, no project starts a new card (roomed()); one left by a
# machine-restart that was killed holds nothing. restarting prints the marker's pid when it holds.
RESTARTF=$MACH/restart.json
restarting() {
  local p t; [ -s "$RESTARTF" ] || return 1
  IFS=$'\t' read -r p t <<<"$(jq -r '[.pid, .started] | map(tostring) | join("\t")' "$RESTARTF" 2>/dev/null)" && p_alive "$p" "$t" && echo "$p"
}
ROOMF=${STATE%/*}/room.json # the card held back by the machine, while one is: {issue, reason, since}
# A host file that is there and does not read as one object is {unread: true}: the machine's cap and pause are
# not known, so no new card starts until it reads (roomed()). No host file (nohost(): a link that leads nowhere is
# a host file that does not read) sets nothing. Its dayUsd over 0 (the all-projects limit) is named for the Board.
mhost() {
  ! nohost || return 0
  local h; h=$(jq -cs 'if length != 1 or (.[0] | type) != "object" then {unread: true} else .[0]
    | {cap: (.cap | if type == "number" and . >= 1 then floor else null end), paused: (.mode == "pause")} + (.dayUsd | if type == "number" and . > 0 then {dayUsd: .} else {} end)
    | select(.cap != null or .paused or .dayUsd != null) end' "$HOST" 2>/dev/null) && echo "$h" || echo '{"unread":true}' # jq prints for no input, then fails
}
# <running> <wants> [<last>]: this loop's slot file, written under the machine lock; last is kept unless given.
slotput() {
  local l=${3:-}; [ -n "$l" ] || l=$(jq -r '.last // 0' "$MSLOT" 2>/dev/null) || l=0
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --argjson r "$1" --argjson w "$2" --argjson l "${l:-0}" --arg u "$STATE.run" \
    '{pid: $p, started: $t, running: $r, wants: $w, last: $l, run: $u}' > "$MSLOT.new" && mv -f "$MSLOT.new" "$MSLOT"
}
mlocked() { mkdir -p "$MACH/slots" && ( flock -w 30 4 || exit 1; "$@" ) 4>>"$MACH/lock"; }
# The loop's turn: its cards running now, and no card waiting for a slot when it does not ask for one (asking empty).
slotturn() { # <running> [asking]
  ! nohost || { rm -f "$MSLOT" "$ROOMF"; return 0; }
  [ -n "${2:-}" ] || rm -f "$ROOMF"
  mlocked slotput "$1" "$([ -n "${2:-}" ] && jq -r '.wants // false' "$MSLOT" 2>/dev/null || echo false)"
}
# The machine's yes to one more card of this project, for <issue>: 0 and its slot taken, or 1 with why on stdout
# (kept in ROOMF for health and the Board). The order: the machine paused, a restart that waits (restarting()), the cap, then the turn: among the
# projects with a card waiting for a slot, the one that got its last slot longest ago goes first. No host file holds
# nothing back. Once the slot is taken, the control record's mode is read again: one that is not the mode the pick
# read (PICKMODE, pickrun()) fails, with nothing on stdout. A `control pause` or stop takes the control record's lock
# alone, so it can be saved while this waits up to 30 s for the machine's lock; the next turn reads it. Bug: a pick
# that waited for another project's hold of that lock claimed a card after the pause was saved.
room() { # <issue>
  local h; [ -n "$RUNNING" ] && ! nohost || { rm -f "$ROOMF"; return 0; }
  h=$(mhost); [ -n "$h" ] || h='{"cap":null,"paused":false}'
  # The machine's lock not taken: no gate was read, so no card starts.
  local why; why=$(mlocked roomed "$h") || why=${why:-"waiting for a machine slot: the machine's lock could not be taken"}
  if [ -z "$why" ]; then
    rm -f "$ROOMF"
    [ -z "${PICKMODE:-}" ] || [ "$(ctl 2>/dev/null | jq -r '.mode // "run"' 2>/dev/null)" = "$PICKMODE" ] \
      || { echo "conveyor: the control record's mode changed while the pick waited for a machine slot; nothing is picked" >&2; return 1; }
    return 0
  fi
  jq -cn --argjson n "$1" --arg r "$why" --slurpfile o <(cat "$ROOMF" 2>/dev/null) \
    '{issue: $n, reason: $r, since: (($o[0] // {}) | if .issue == $n then .since else null end // (now | todate))}' > "$ROOMF.new" 2>/dev/null && mv -f "$ROOMF.new" "$ROOMF"
  echo "$why"; return 1
}
roomed() { # <machine settings>; under the machine lock: prints why not, else takes the slot
  local h=$1 r why='' used s p t mine f c
  if [ "$(jq -r .unread <<<"$h")" = true ]; then why="waiting for a machine slot: the host file could not be read, so the machine's cap and pause are not known"
  elif [ "$(jq -r .paused <<<"$h")" = true ]; then why="the machine's Conveyor is paused (the host file's mode)"
  elif restarting >/dev/null; then why="the machine's Conveyor restarts once every project's cards and release runs are done (conveyor.sh machine-restart): no new card starts until then"
  fi
  c=$(jq -r .cap <<<"$h")
  if [ -z "$why" ] && [ "$c" != null ]; then
    # The other loops alive: "<running> <wants> <last> <name>" each. A loop gone whose cards still run (each holds its
    # project's run lock, run() says why) keeps its slots until they end, and no card of it waits.
    s=$(for f in "$MACH"/slots/*.json; do
      [ -f "$f" ] && [ "$f" != "$MSLOT" ] || continue
      # Split on \037, not a tab: read joins tabs around an empty field, and a file a killed loop's last write left
      # with no start time ("started": "") gave its run lock as empty, so its cards still running were not counted.
      IFS=$'\037' read -r p t r w l u <<<"$(jq -r '[.pid, .started, .running, .wants, .last, .run] | map(if . == null then "" else tostring end) | join("\u001f")' "$f" 2>/dev/null)" || continue
      [ -n "$p" ] || continue
      p_alive "$p" "$t" || { w=false; [ -n "$u" ] && [ -e "$u" ] && ! ( flock -n 5 ) 5>>"$u"; } 2>/dev/null || continue
      f=${f##*/}; echo "$r $w $l ${f%.json}"
    done)
    used=$(( RUNNING + $(awk '{s += $1} END {print s + 0}' <<<"$s") ))
    mine=$(jq -r '.last // 0' "$MSLOT" 2>/dev/null) || mine=0; mine=${mine:-0}; t=${MSLOT##*/}; t=${t%.json}
    if [ "$used" -ge "$c" ]; then why="waiting for a machine slot: $used of the machine cap $c in use"
    else
      p=$(awk -v m="$mine" -v t="$t" '$2 == "true" && ($3 < m || ($3 == m && $4 < t)) {print $4; exit}' < <(sort -n -k3 <<<"$s"))
      [ -z "$p" ] || why="waiting for a machine slot: $p got its last slot before this project and goes first"
    fi
  fi
  if [ -n "$why" ]; then slotput "$RUNNING" true; echo "$why"; return 0; fi
  s=$(( $(cat "$MACH/seq" 2>/dev/null || echo 0) + 1 )); echo "$s" > "$MACH/seq"
  slotput "$((RUNNING + 1))" false "$s"
}
# Whether the card of issue <n> is held by the guard on the seats the record keeps for that issue (`control card`):
# an account they use (SEATCARD=<n> guardread, from its newest reading: the loop asked for it before the lock) is at
# the guard. Only that issue's card waits; the queue goes on. An issue with
# no seats of its own is never held here:
# the loop's guard reads the project's seats.
cardheld() { # <control record> <issue>
  jq -e --arg n "$2" '(.guard // .guard5h) != null and (.cards // {} | has($n))' <<<"${1:-null}" >/dev/null 2>&1 || return 1
  [ "$(state "$(pauselift "$1")" "$(SEATCARD=$2 guardread "$1")")" = "paused by guard" ] # a pause a red release lifts (pauselift(), lib/relfix.sh) holds its fix cards to their seats' guard
}
# With the cap reached and no commit from run.sh redfix(): the test files the loop's own cards that wait for main (live
# mainWait, its cases `<file>: <name>` or a file) fail on, as a json list, when a card with no GitHub issue about one of
# them (a Foreman Tests page card titled for the main failure: TAREDFIX) is released and not picked: the loop picks it
# (testpick() reads REDFILES) in the slot beyond the cap, as for redfix() (issue 1813: four cards waited for main, its
# fix card for a slot). Nothing when there is none, when such a card or a main-red fix card of the loop's own in progress
# does not wait for main itself (one at a time), or with --only.
redtests() { # <the loop's own cards in progress, card ids one a line>
  [ -z "${ONLY:-}" ] && [ -s "$TACARDS" ] || return 0
  # Not picked is as testpick() reads it: no card yet, or a card given back (retry() moved its lines out: no line in the
  # card records or the ended list). Those lines unread: only an entry with no card, as testpick() then takes only those.
  # The engine's own main-red fix cards (MAINRED's reds, run.sh redfix()) count as such a card too: one of the loop's in
  # progress that does not wait for main holds the slot beyond the cap (self-heals entry h5b3b634e0177).
  local had h=true fix; had=$(stdb ask issue cards 0 && echo && endedrecs) || { had=''; h=false; }
  fix=$(jq -c '[.reds[]?.card | strings]' "${MAINRED:-/dev/null}" 2>/dev/null) && [ -n "$fix" ] || fix='[]'
  jq -c \
    --slurpfile lv <(live) --rawfile had <(printf '%s' "$had") --argjson h "$h" --argjson fix "$fix" --argjson own "$(jq -Rsc '[splits("\n") | select(. != "")]' <<<"$1")" "$TAREDFIX"'select(all($own[] | select(IN($fix[])); $lv[0][.].mainWait? != null)) | ([$own[] | $lv[0][.].mainWait.cases[]? | strings
    | (index(": ") as $i | if $i then .[:$i] else . end)] | unique) as $f | select($f != []) | [.cards[]? | objects | select(redtest($f))] as $tc
    | ([$had | splits("\n") | fromjson? | objects | .card | strings] | INDEX(.)) as $lines
    | select(all($tc[] | .card | strings | select(IN($own[])); $lv[0][.].mainWait? != null))
    | select(any($tc[]; (.held | not) and (.card == null or ($h and (.card | strings | $lines[.] == null))))) | $f' "$TACARDS" 2>/dev/null
}
# The release limit (docs/releases.md): while a release run is under way (its record, $CARDS/release/run.json, has not
# ended, or makes its coverage map, coverage: "running", and its process runs conveyor.sh) or a red one waits on a fix
# card that is still open, pick takes only that release's fix issues and fix cards and their review follow-ups (the
# follow-ups the card records name, live or in the ended list, and the review follow-up cards with no GitHub issue, by
# the follow-up label, that follow up one of them or depend on its card; and the GitHub sub-issues of an issue among
# them, as upnext() never takes the parent itself), at any depth, after the main-red fix card, which it always takes.
# Prints {issues, cards}: the issues and card ids pick may take (none while a run is under way, also between the
# release-prep and the release of one `release-run`, while it holds the release hold, and while a red one whose fixes
# have all landed or closed waits to run again: until its record says restarted or waitStopped);
# nothing while the limit is off: no release, a run that ended or was stopped (`release-run stop`), or a record that
# does not read. Whether a fix is open is read now (relfixlist(), lib/fulltest.sh), from the open issues the pick was
# given, the Tests page's cards and the card records: a fix filed since relfixes() last wrote the record's fixes holds
# the queue at once, and an open issue or a card that no longer says `Release fix: <version>` is no fix at once. An
# issue the control record holds (held, with adopted()'s holds: one an outsider opened) cannot start, so it never turns
# the limit on: else anyone could hold the whole queue by filing an issue that says `Release fix: <version>`. An
# issue the owner released is read with the text of the yes (relfixtexts(), lib/relfix.sh). The
# record's fixes add only the fixes not read now (a landed fix closed on GitHub), for their follow-ups; those not read in the last IDLE seconds (fixesRead) are read first (`relfixes record`), as `run` never
# reads them, and read again when the limit would go off just after a pick that saw an open fix, or while the record
# lists a fix open that is missing from the open issues the pick was given (it closed since that read). A read that fails stops the pick. The loop log says why each time the limit changes (the last reason is
# in RELLIMITF). A card on the belt is never stopped. A dry pick (DRYPICK) reads only: no `relfixes record`, no log.
# While the control record says pause (`control pause`), the limit is never off: the fix cards of a red run that wait
# (pausefixes(), lib/relfix.sh) or nothing, so a pick the pause let through (pauselift(), lib/relfix.sh), and the
# same-file check that judges its queue (overlap()), take no other card, also when the run moved on since.
RELLIMITF=${STATE%/*}/release-limit.txt
# Whether a release run is under way: a process of it holds the release lock (CARDS/release/lock), which release-run
# takes before its release-prep and keeps to the end of its release (releasego(), commands/release-prep.sh).
relunder() { [ -e "$CARDS/release/lock" ] && ! ( flock -n 9 ) 9>>"$CARDS/release/lock" 2>/dev/null; }
# The loop's code is stale and it would restart on the new commit (turncount(), lib/run.sh), but a release run is under
# way: it waits for the run's end, as a restart can end the run's processes with the loop's and the run is lost
# (issue 1868). True while it waits; said once a wait, when it begins.
RELWAITED=''
relwait() {
  relunder || { RELWAITED=''; return 1; }
  [ -n "$RELWAITED" ] || { RELWAITED=1; echo "conveyor: the loop's code is stale, but a release run is under way: the loop goes on on its code, and restarts on the new code once the run ends$([ -z "$FOLLOW" ] || [ "$SECONDS" -ge "$RESTARTGAP" ] || echo " and it has run $RESTARTGAP seconds")" >&2; } # RESTARTGAP: a loop from its checkout (turnopen(), lib/run.sh)
}
# <the record's pid>: the record of a release run whose process is gone, with no end written (killed with the loop
# that ran it, or by the system), is written as ended: stopped, ended now, with why in its reasons, as releasestop()
# writes a stop. Only holding the release lock, so no run is under way, and only while the record is still of that
# pid, so a run started since keeps its own. A record whose end was written before its coverage map loses the map's
# mark, and its state is the one that end holds (endState). A run whose suite had started gets its stopped line of the
# whole-suite runs first (wholegone(), lib/fulltest.sh). Fails when the lock or the record cannot be written.
relgone() {
  local lk f=$CARDS/release/run.json rc=0
  { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null || return 1
  if flock -n "$lk"; then
    wholegone release "$(jq -c --arg p "$1" 'select((.pid // "" | tostring) == $p)' "$f" 2>/dev/null)" "$(wholefound "$f")" || echo "conveyor: the lost release run's line of $WHOLERUNS could not be written" >&2
    { declare -F relrunjq > /dev/null || . "${BASH_SOURCE[0]%/*}/relrun.sh"; } && relrunjq --arg p "$1" 'if (.pid // "" | tostring) != $p then . elif .ended != null then '"$RELCOVOFF"'
      else . + (.counts // {}) | del(.counts, .coverage) | .state = "stopped" | .ended = (now | todate)
        | .reasons = ((.reasons // []) + ["its process ended before it wrote its end: the run was lost, and must start again"]) end' || rc=1 # relrunjq(): under the record's own lock (lib/relrun.sh)
  fi
  exec {lk}>&-; return $rc
}
# Whether <the record's pid> is a live process of conveyor.sh: a release run under way (rellimit(), relpaused()).
relalive() { [[ $1 =~ ^[1-9][0-9]*$ ]] && kill -0 "$1" 2>/dev/null && [[ $(ps -o args= -p "$1" 2>/dev/null) == *conveyor.sh* ]]; }
# A paused pick (pickrun()) returns before rellimit(), and a turn with a machine hold (turnopen(), lib/run.sh) skips
# pickrun(): both write the end of a lost release run here, as rellimit() does, so the record does not say running for
# the whole pause or hold (self-heals entries hd388c73548fe, he5a7360f73ae). Not a dry pick.
relpaused() {
  local p
  [ -z "${DRYPICK:-}" ] && [ -e "$CARDS/release/run.json" ] && p=$(jq -er 'objects | select(.ended == null or .coverage == "running") | "p\(.pid // "")"' "$CARDS/release/run.json" 2>/dev/null) || return 0
  p=${p#p}; relalive "$p" || relgone "$p" || echo "conveyor: the record of the lost release run could not be written ended" >&2
}
rellimit() { # <the open issues json, as the pick was given them>
  local f=$CARDS/release/run.json r k p v why set='' fc ta hd rd='' ys pm
  pm=$(ctl) && pm=$(jq -r '.mode // "" | tostring' <<<"$pm") || { echo "conveyor: the release limit: the control record could not be read; nothing is picked this turn" >&2; return 1; }
  if [ -z "${DRYPICK:-}" ] && jq -e --argjson idle "${IDLE:-0}" 'objects | (.ended | type) == "string" and .restarted == null and .waitStopped == null and (.state | IN("failed", "waiting"))
    and (.fixesRead | numbers // 0) + $idle <= now' "$f" > /dev/null 2>&1; then
    rd=1; relfixes record || { echo "conveyor: the release limit: the fix cards of the red release could not be read; nothing is picked this turn" >&2; return 1; }
  fi
  if [ ! -e "$f" ]; then why="the release limit is off: no release has run; pick takes the queue in its order"
  elif ! r=$(jq -cer 'objects | [(if .ended == null or .coverage == "running" then "run" elif (.state | IN("failed", "waiting")) and .restarted == null and .waitStopped == null then "red" else "off" end),
      (.pid // "" | tostring), "\(.step // "release") \(.version // "")", (if .waitStopped != null then "failed, and its wait on its fix cards was stopped" else .state // "" end)] | join("\t")' "$f" 2>/dev/null); then
    why="the release limit is off: the release record $f could not be read; pick takes the queue in its order"
  else
    IFS=$'\t' read -r k p v r <<<"$r"
    # A record whose run died with no end written holds nothing: only a live run's process (as releasestop() checks it). It is written as ended (relgone()).
    if [ "$k" = run ] && ! relalive "$p"; then k=off r='ended with no record of its end'; [ -n "${DRYPICK:-}" ] || relgone "$p" || :; fi
    # `release-run` runs release-prep, then release, under one release hold (relhold(), lib/push.sh): between the two,
    # the record says release-prep ended (passed) and release has not written its start, but the run is still under way.
    # The file is read only when it is there, so a dry pick makes none.
    if [ "$k" = off ] && [ -e "$RELHOLD" ] && relheld; then k=held; fi
    if [ "$k" = red ]; then
      while :; do
      # Read first (a read that fails stops the pick), and given to jq as files: a long history is over the argument limit.
      fc=$(endedrecs) && fc=$fc$'\n'$(recs) && ta=$(jq -c '.cards | arrays' "${TACARDS:-/dev/null}" 2>/dev/null || echo '[]') \
        && hd=$(ctl) && hd=$(adopted "$hd" "${1:-[]}") && hd=$(jq -c '.held' <<<"$hd") && ys=$(relfixtexts "${1:-[]}") \
        && set=$(jq -c --arg fu "$FOLLOWUP" --argjson held "$hd" --slurpfile is <(printf '%s' "${1:-[]}") --slurpfile ys <(printf '%s' "$ys") --slurpfile lines <(printf '%s' "$fc") --slurpfile ta <(printf '%s' "${ta:-[]}") "$DEPS$RELFIXJQ"'
            $ta[0] as $ta | ($lines | map(select(.followups))) as $fc | def grow: . as $s
              | ($s.issues + [$fc[] | select((.issue | IN($s.issues[])) or (.card | IN($s.cards[]))) | .followups[] | numbers]
                  + [$is[0][] | select(.number | IN($s.issues[])) | (.parts // [])[] | .number | numbers]
                  + [$is[0][] | select(.umbrella | numbers | IN($s.issues[])) | .number] | unique) as $i
              | ($s.cards + [$ta[] | [.id, .card, (.was // [])[] | strings] as $ids | select(any($ids[]; IN($s.cards[])) or (.parent | IN($i[]))
                  or ((.labels // []) | index($fu) != null) and any(carddeps[]; IN($s.cards[])))
                  | $ids[]] | unique) as $c
              | {issues: $i, cards: $c} | if . == $s then . else grow end;
            ($is[0] | map(.number)) as $open | [$ta[] | .id, .card, (.was // [])[] | strings] as $tids
            | .version as $v | .ended as $e | (.notes.card // "") as $n
            | (.fixesOwn // [] | if type == "array" and all(.[]; type == "number") then . else error("its fixesOwn is not a list of issue numbers") end) as $own
            | (if .fixes | type == "array" then .fixes else [] end
              | map(select(if .issue | type == "number" then .issue | IN($open[]) | not else [.card, (.ids // [])[] | strings] | any(IN($tids[])) | not end))) as $old
            | (if $n != "" then [] else $ys[0] | map(.state = "OPEN") end | relfixlist($v; $e; $n; $lines; $ta)) as $now
            | if any($now[]; .state == "open" and (.issue | IN($held[]) | not)) then $old + $now
              | {issues: ([.[].issue | numbers] | unique), cards: ([.[] | .card, (.ids // [])[] | strings] | unique)} | grow
            elif any($old[], $now[]; .issue == null or (.issue as $i | ($i | IN($held[]) | not) and (($i | IN($own[])) or any($lines[]; .issue == $i)))) then "wait" else empty end' "$f") \
        || { echo "conveyor: the release limit: the fix cards of $v, the card records or the control record could not be read; nothing is picked this turn" >&2; return 1; }
      # No fix holds the limit, but the last pick saw an open fix, or the record's last read (within IDLE, as `run`
      # reads it in the background with no pick) lists a fix issue open that is no longer open: it closed since that
      # read, and who opened it (fixesOwn) is not yet known. The limit goes off only on a fresh read, once a call.
      [ -z "$set" ] && [ -z "${DRYPICK:-}" ] && [ -z "$rd" ] && { [[ $(cat "$RELLIMITF" 2>/dev/null) == "the release limit is on: $v waits on its fix cards;"* ]] \
        || jq -e --slurpfile is <(printf '%s' "${1:-[]}") '($is[0] | map(.number)) as $open
          | any(.fixes | arrays | .[]; .state == "open" and (.issue | numbers | IN($open[]) | not))' "$f" > /dev/null 2>&1; } || break
      rd=1; relfixes record || { echo "conveyor: the release limit: the fix cards of the red release could not be read; nothing is picked this turn" >&2; return 1; }
      done
      # Each fix landed or closed, and the run neither started again (restarted, relfixes()) nor its wait stopped: the
      # run is about to start again, so the limit stays on (issue 1846: the queue started between the two). Only a fix
      # the owner let start counts: a Tests page card, an issue a card record names, or one the record's fixesOwn lists
      # (relfixes(): the owner's, closed before a card took it), so an outsider's issue that says
      # `Release fix: <version>` and closed before adopted() held it holds nothing. A fixesOwn of another shape stops the pick.
      # An issue the owner released is read by the text of the yes (relfixtexts(), lib/relfix.sh), open or closed: a
      # `Release fix: <version>` line added to it after the yes holds nothing, and an edit that keeps the line keeps the fix.
      case $set in '') ;; '"wait"') set=''; k='wait' ;; *) k=fix ;; esac
      # Under a pause (`control pause`) the limit takes the fix cards alone (pausefixes(), lib/relfix.sh): no follow-up
      # of them, no other kind of card.
      [ "$k" != fix ] || [ "$pm" != pause ] || set=$(pausefixes "$f" "$ys" "${ta:-[]}" "$hd" "$fc") \
        || { echo "conveyor: the release limit: the fix cards of $v that pass the pause could not be read; nothing is picked this turn" >&2; return 1; }
    fi
    case $k in
      run) set='{"issues": [], "cards": []}'; why="the release limit is on: $v is under way; pick takes only a main-red fix card until it ends" ;;
      held) set='{"issues": [], "cards": []}'; why="the release limit is on: a release run holds the release hold ($v $r, the next command not yet started); pick takes only a main-red fix card until it ends" ;;
      wait) set='{"issues": [], "cards": []}'; why="the release limit is on: $v waits to run again after its fix cards; pick takes only a main-red fix card" ;;
      fix) why="the release limit is on: $v waits on its fix cards; pick takes only them, their review follow-ups and a main-red fix card"
        [ "$pm" != pause ] || why="the release limit is on: $v waits on its fix cards; the belt is paused, so pick takes only them" ;;
      *) why="the release limit is off: $v ${r:-ended}; pick takes the queue in its order" ;;
    esac
  fi
  [ -n "${DRYPICK:-}" ] || [ "$(cat "$RELLIMITF" 2>/dev/null)" = "$why" ] || { echo "conveyor: $why" >&2; printf '%s\n' "$why" > "$RELLIMITF"; }
  [ "$pm" != pause ] || [ -n "$set" ] || set='{"issues": [], "cards": []}' # paused: never off (above)
  [ -z "$set" ] || printf '%s\n' "$set"
}
# pick()'s read of the release limit: sets RELONLY (pick()'s) from rellimit(); 3 when it is not the limit the same-file
# check judged the queue under (RELSEEN, pick() below), saying so.
pickrel() { # <the open issues json, as the pick was given them>
  RELONLY=$(rellimit "$1") || return 1
  [ "${RELSEEN--}" = - ] || [ "$RELSEEN" = "$RELONLY" ] \
    || { echo "conveyor: the release limit changed after the same-file check; nothing is picked, and the next turn checks again" >&2; return 3; }
}
# The hold after an edit. An open issue not the owner's that the owner released (its released entry {at, sum}:
# relsums(), lib/control.sh), that the record does not hold, and whose body's sha256 is no longer that sum, is held
# again before it is picked, unless the verified editor is the owner. An owner edit replaces the approved sum and
# rehold() keeps the new text. Otherwise the issue joins
# held, and its entry gets changed: the login of who last edited the body (editor, openissues() in lib/issues.sh; else
# its author), which the Board names ("Changed by @<login> after your yes"). One picked since that release (a picked
# line of it, in the card records or the retried lines, dated at or after it) is left as it is, so a card on the belt
# is never stopped. The owner's next release keeps the new body's sum. Prints the record, changed or not: the records
# are read only when a body changed.
edited() { # <control record> <open issues json>
  local x n s ch='' cards old
  # No release keeps a sum: no jq for it (#1542).
  [[ $1 == *'"sum":"'* ]] || { printf '%s\n' "$1"; return 0; }
  x=$(jq -c --argjson c "$1" --argjson ow "${PACKOWNERS:-[]}" '[.[] | ($c.released[.number | tostring] // null) as $r
      | select(($r | type) == "object" and $r.changed == null and (.number | IN($c.held[]) | not))
      | (.editor // "" | ascii_downcase) as $editor
      | {n: .number, sum: $r.sum, at: $r.at, by: (.editor // .author.login? // "ghost"), body: (.body // ""),
         owner: ($editor != "" and any((.repoOwner, $ow[]) | strings; ascii_downcase == $editor))}]' <<<"$2") || return 1
  for n in $(jq -r '.[].n' <<<"$x"); do
    s=$(jq -j --argjson n "$n" '.[] | select(.n == $n) | .body' <<<"$x" | p_sha256) && [ -n "$s" ] || return 1
    [ "$s" = "$(jq -r --argjson n "$n" '.[] | select(.n == $n) | .sum' <<<"$x")" ] || ch+=",\"$n\":\"$s\""
  done
  [ -n "$ch" ] || { printf '%s\n' "$1"; return 0; }
  cards=$(recs) && old=$(olds) || return 1
  jq -c --argjson c "$1" --argjson ch "{${ch#,}}" --slurpfile cards <(printf '%s\n%s' "$cards" "$old" | jq -cR 'fromjson? | objects | select(.step == "picked")') \
    '[.[] | select($ch[.n | tostring]) | . as $e | select(any($cards[]; .issue == $e.n and (.time // "") >= $e.at) | not)] as $h
    | reduce $h[] as $e ($c; ($e.n | tostring) as $k
        | if $e.owner then .released[$k].sum = $ch[$k]
          else .held += [$e.n] | .released[$k].changed = $e.by end)
    | .held |= unique' <<<"$x"
}
saveedits() { # <issues json> <old control> <new control>
  local c=$2 new=$3 refreshed n f
  if [ "$c" != "$new" ]; then
    refreshed=$(jq -r --argjson c "$c" '.released | to_entries[] | select(.value | type == "object")
      | select(.value.sum != $c.released[.key].sum) | .key' <<<"$new") || return 1
    for n in $refreshed; do
      f=$RELBODIES/$n
      # The saved history position and any pending read refer to the old body.
      jq -ej --argjson n "$n" '.[] | select(.number == $n) | .body' <<<"$1" > "$f.md.new" &&
        rm -f "$f.rev" "$f.revtext" "$f.rev.pick" && mv -f "$f.md.new" "$f.md" || return 1
    done
  fi
  ctlput "$c" "$new"
}
# The pick's hold after an edit (edited()), saved; the places of kept texts with none read again (relrevs(), lib/relfix.sh); then the kept bodies (RELBODIES) removed of issues no longer open
# whose released entry has no sum now (a hold took it out) and that no open card builds (a card with no landed, closed
# or blocked line). One is kept while its entry has the sum (the release limit reads a closed fix with the text of the
# yes: relfixtexts(), lib/relfix.sh), while a card of it is open, and for good once a card split it (wassplit(), lib/paths.sh,
# as its parts read it: sliceget()): relbody() refuses its text while the body is kept with no sum, and reads an edit as approved once it is gone.
rehold() { # <open issues json> [put: relrevs() keeps the places the pick's plan read, and reads none]
  local c new f n o r
  c=$(ctl) && new=$(edited "$c" "$1") && [ -n "$new" ] || return 1
  saveedits "$1" "$c" "$new" || return 1
  relrevs "$1" "$new" "${2:-}"
  for f in "$RELBODIES"/*.md; do
    [ -e "$f" ] || continue
    [ -n "${o:-}" ] || o=" $(jq -r '[.[].number] | join(" ")' <<<"$1") $(jq -r '[.released // {} | to_entries[] | select(.value | objects | .sum | strings) | .key] | join(" ")' <<<"$new") " || return 1
    n=${f##*/}; n=${n%.md}; [[ $o == *" $n "* ]] && continue
    [[ $n =~ ^[1-9][0-9]*$ ]] || { rm -f "$f" "${f%.md}.rev" "${f%.md}.revtext" "${f%.md}.title"; continue; }
    wassplit "$n"; case $? in 0) continue ;; 1) ;; *) echo "conveyor: the records of #$n could not be read; the kept text of #$n is left as it is" >&2; return 1 ;; esac
    r=$(stdb ask issue cards "$n") || return 1
    jq -es --argjson n "$n" 'map(select(.issue == $n)) | group_by(.card) | any(all(.step | IN("landed", "closed", "blocked") | not))' >/dev/null <<<"$r"
    case $? in 0) ;; 1) rm -f "$f" "${f%.md}.rev" "${f%.md}.revtext" "${f%.md}.title" ;; *) echo "conveyor: the cards of #$n could not be read; the kept text of #$n is left as it is" >&2; return 1 ;; esac
  done
}
# The same-file check's own Depends on line (overlap()) keeps the owner's yes: when <issue>'s released entry {at, sum},
# not held again, still has the sum of the body depends() read before its edit (no one else changed the text since the
# release), the entry gets the sum of the body it wrote, and RELBODIES that body and its place (relrevnew(), lib/relfix.sh;
# none when it cannot be read, which the next pick reads again: relrevs()); else the pick holds the issue again for that edit (edited()).
# Any other entry (none, the owner's own issue's time, the sum of another text) is left as it is. Under the records' lock; a file that is not {was, now} with two strings is refused.
# Also for the owner's decision added to the body (carddecideissue(), lib/testcardact.sh), which reads the place before
# the lock and gives its file (relrevnew()'s; none when it did not read), so no read of GitHub runs under the lock; when
# the author changed the body after the release, its {was, now} are the kept text and that text with the decision, and
# its place file is the kept place, with [the text at that place] (relrevput(), lib/relfix.sh), so relyes() still
# counts the owner's lines from there. A place's file of - says it was not read, as the entry did not ask for it before
# the lock: such an entry that now asks for it fails with 3 and changes nothing (relkeepout()).
relkeep() { # <issue> <file: {was, now}, the bodies depends() read and wrote> [the place's file, read before, or -] [the text at that place]
  local c new s w f=$RELBODIES/$1
  jq -e '(.was | type) == "string" and (.now | type) == "string" and (keys == ["now", "was"])' "$2" >/dev/null 2>&1 \
    || { echo "conveyor: #$1: $2 is not the bodies the Depends on line was written over" >&2; return 1; }
  c=$(ctl) && w=$(jq -j .was "$2" | p_sha256) && s=$(jq -j .now "$2" | p_sha256) && [ -n "$w" ] && [ -n "$s" ] || return 1
  relkeeps "$1" "$w" <<<"$c" || return 0
  [ "${3:-}" != - ] || return 3
  { mkdir -p "$RELBODIES" && jq -j .now "$2" > "$f.md.new" && { [ -n "${3:-}" ] || relrevnew "$1" "$f.md.new"; } \
    && new=$(jq -c --arg k "$1" --arg s "$s" '.released[$k].sum = $s' <<<"$c") && ctlput "$c" "$new"; } || { rm -f "$f.md.new" "$f.rev.new"; return 1; }
  mv -f "$f.md.new" "$f.md" && relrevput "$1" "${3:-}" ${4:+"$4"} # after the record: a kept text not the new sum's only fails a build after a later edit (relbody())
}
# The control record on stdin has <issue>'s released entry {at, sum} of the text of <sum>, not changed since: the entry
# relkeep() moves to the text written, and the one relkeepout() reads the place for before the lock.
relkeeps() { jq -e --arg k "$1" --arg w "$2" '.released[$k] | objects | .sum == $w and .changed == null' >/dev/null; } # <issue> <sum>
# relkeep() for the same-file check (overlap()) when it does not hold the records' lock: the place of the text written
# (relrevnew(), lib/relfix.sh) is read of GitHub before the lock, only when the released entry asks for it, as relkeep()
# reads the entry; an entry that asks for it only once under the lock (the owner released meanwhile) makes relkeep()
# fail with 3, and the place is read once more here, before the lock. Bug: relkeep() read GitHub (gh api graphql, with
# no time limit) under the records' lock, and every card on the belt waited for it.
relkeepout() { # <issue> <file: {was, now}, the bodies depends() read and wrote>
  local r=- w rc
  w=$(jq -j .was "$2" 2>/dev/null | p_sha256) && [ -n "$w" ] \
    && ctl 2>/dev/null | relkeeps "$1" "$w" && r=$2.rev
  while :; do
    if [ "$r" != - ]; then jq -j .now "$2" > "$2.now" && relrevnew "$1" "$2.now" "" "$r" || { rm -f "$2.now" "$r"; return 1; }; fi
    locked relkeep "$1" "$2" "$r"; rc=$?
    [ "$rc" = 3 ] && [ "$r" = - ] || break
    r=$2.rev
  done
  rm -f "$2.now" "$2.rev"; return "$rc"
}
# The issue as a card is built from it (cardissueof(), lib/card.sh) and split (splitcheck(), lib/slices.sh). An issue not the owner's that the owner released
# (its released entry {at, sum}) whose body is no longer that sum has its body as it was at the release (RELBODIES): the
# body can change after the pick read it, while the same-file check runs or before the card's brief, and a change
# after the owner's yes never reaches the builder; the next pick holds the issue again (edited()), unless a card of it
# is on the belt. The `Visible change approved:` lines added since the release that the owner wrote follow that body
# (relyes(); also when the body is that sum again and has such a line, as a copy the owner added may stand for one the author took out), so visplan() and lintyes() (lib/card.sh, lib/lint.sh), and approved() (lib/issues.sh), which gives the
# card back for them, count the owner's later yes, and no line of anyone else. Fails when that body is not kept as
# released, and when the issue has a kept body but no released sum: a `control hold` after the pick takes the entry
# out and leaves the card on the belt, and the body GitHub shows then is not the one the owner said yes to. Such an issue has the title kept at the release (RELBODIES/<issue>.title, which edited() does not compare), so a title changed after the yes never reaches the builder; it fails with none kept (a release before titles were kept).
relbody() { # <issue> <the issue json, as gh issue view prints it>
  local r s k t
  r=$(ctl) && r=$(jq -r --arg k "$1" '.released[$k] | objects | .sum' <<<"$r") || return 1
  [ -n "$r" ] || [ ! -e "$RELBODIES/$1.md" ] || { echo "conveyor: #$1 was held after your yes, so its text is not read; release it again" >&2; return 1; }
  [ -n "$r" ] && s=$(jq -j '.body // ""' <<<"$2" | p_sha256) && [ -n "$s" ] && k=$(p_sha256 < "$RELBODIES/$1.md" 2>/dev/null || :) || { [ -z "$r" ] && printf '%s\n' "$2"; return; }; { t=$(cat -- "$RELBODIES/$1.title" 2>/dev/null) && [ -n "$t" ]; } || { echo "conveyor: #$1: its title at your yes is not kept, so its text is not read; release it again" >&2; return 1; }; set -- "$1" "$(jq -c --arg t "$t" '.title = $t' <<<"$2")"; [ -n "$2" ] || return 1
  [ "$s" != "$r" ] || { [ "$k" = "$r" ] && jq -e "$SEE"' approvals > 0' >/dev/null 2>&1 <<<"$2"; } || { printf '%s\n' "$2"; return 0; }
  [ "$k" = "$r" ] || { echo "conveyor: #$1 changed after your yes, and its text then is not kept" >&2; return 1; }
  relyes "$1" "$2"
}
# What an issue's `Depends on:` lines name as the pick reads them (DEPS, lib/prompts.sh): its #N, the issues of other
# repositories, the card ids and each line not in a form the pick reads (cardbaddeps, which holds the issue too), one
# list. The picked line of an issue's card keeps it (dependsOn: pickrun()), for depsback().
DEPSON='[needs[], farneeds[], carddeps[], cardbaddeps[]]'
# Just before the build session starts (cardbuild(), lib/card.sh: after the worktree, the deps and the brief, the last
# read of GitHub before the build), and before a split under the rule On files its slices (splitcheck(), lib/slices.sh):
# card <card> of <issue> stops when its issue got a `Depends on:` line after the pick. depends() (lib/control.sh: the same-file check, the Board's Depends on…) refuses an add to an issue whose card
# it reads as running, but a pick between that read and its write takes the issue, and the brief holds the text the pick
# read (ghissue()), so the build started on an issue that now waits. Bug: a card picked a minute before such an edit
# was built. The issue is asked of GitHub again (ghissue() fresh); a dependency the picked line's dependsOn does not name
# gives the card back as ghback() does (its lines to the retried file, no blocked line, its worktree gone), so the pick
# judges the issue again and takes it once it no longer waits. One the pick read is not judged here: the pick judged it,
# and a card given back for it would be picked again for ever. A picked line with no dependsOn (a card with no GitHub
# issue, a branch's, one an older engine picked) is not checked. Returns 1 when the card ended: given back (ghback() when
# GitHub's limit refused the read), or blocked when its lines or the issue cannot be read, or dependsOn is not a list of numbers and strings.
# <judge>, when given (splitcheck(), lib/slices.sh: the split judge's usage, with of split), is recorded as a judge line
# just before the card ends, so its lines, the retried ones too, keep the call's price. Bug: it was on no line.
depsback() { # <card> <issue> <worktree> [<judge line fields>]
  # shellcheck disable=SC2034 # GHRETRY is read by ghissue() and ghback() in lib/ghlimit.sh
  local p v e rc nw why='' how=block GHRETRY=$3.ghretry
  if ! { p=$(stdb ask card "$1" 2>&1) && p=$(jq -cn --arg c "$1" 'first(inputs | objects | select(.card == $c and .step == "picked")) | select(has("dependsOn")) | .dependsOn' 2>&1 <<<"$p"); }; then
    why="the engine could not read the picked line of card $1 to check for a dependency added after the pick: ${p:0:300}"
  elif [ -z "$p" ]; then return 0
  elif ! jq -e 'type == "array" and all(.[]; type == "number" or type == "string")' <<<"$p" >/dev/null 2>&1; then
    why="the picked line of card $1 has dependsOn ${p:0:300}, not a list of the issues and cards its Depends on lines name"
  elif ! e=$(mktemp); then why="the engine could not make a temporary file to read #$2 again"
  else
    v=$(ghissue "$2" fresh 2>"$e"); rc=$?; v=${v:-$(<"$e")}; rm -f "$e"
    if [ "$rc" = 3 ]; then how=gh why="GitHub's limit refused to read #$2 again to check for a dependency added after the pick, and the card could not be given back"
    elif ! nw=$([ "$rc" = 0 ] && jq -r --argjson p "$p" "$DEPS"'('"$DEPSON"' | unique) - $p | map(if type == "number" then "#\(.)" else . end) | join(", ")' <<<"$v" 2>&1); then
      why="the engine could not read #$2 again to check for a dependency added after the pick: ${v:0:300}"
    elif [ -z "$nw" ]; then return 0
    else how=back why="#$2 got a Depends on line for $nw after the pick, and the card could not be given back"; fi
  fi
  [ -z "${4:-}" ] || record "$1" "$2" judge ok "$4"
  if [ "$how" = gh ] && ghback "$1" "$2" "$3"; then return 1
  elif [ "$how" = back ] && locked moveout '.card == $c' --arg c "$1"; then
    clean "$3"
    echo "conveyor: card $1: #$2 got a Depends on line for $nw after the pick; the card is given back to the queue, and the pick takes #$2 again once it no longer waits"
    return 1
  fi
  block "$1" "$2" "$3" "$why"; return 1
}
# The release limit's fix list reads each issue the owner released by the text of the yes: relfixtexts() and relkept(). relyes() there adds the owner's `Visible change approved:` lines since the release to relbody()'s kept text.
. "${BASH_SOURCE[0]%/*}/relfix.sh" && . "${BASH_SOURCE[0]%/*}/benefit.sh" && . "${BASH_SOURCE[0]%/*}/ovlcards.sh" || return 1 # BENEFIT and benefitmarked(), which upread() gives benefitwait the issues through; overlapcall(), tcovl() and ovlended(), which overlap() runs
. "${BASH_SOURCE[0]%/*}/grow.sh" || return 1 # BODYLINES and ownbodied(), which upread() gives splitwait (jq/upnext.jq) the issues through
# The lanes (lib/cardlanes.sh): with LANESHELD (the lanes the loop's cards hold, lanestaken(): set by the loop's picks
# below the cap, turnpick(), lib/run.sh), a card starts only on a free lane that starts its kind (laneplan()), and its picked line names its kind and lane. A pick with no LANESHELD (past the cap, outside the loop, a dry pick) names none.
. "${BASH_SOURCE[0]%/*}/cardlanes.sh" || return 1
. "${BASH_SOURCE[0]%/*}/pickplan.sh" || return 1 # pick() runs pickrun() in two passes, PICKPASS: its plan outside the records' lock (plan), then its commit under it (commit). With no PICKPASS (the caller holds the lock), all of it at once.
pickread() { upplanread "$1" "$2" || return 1; [ -n "$2" ] || [ ! -s "${TACARDS:-}" ] || { [ -n "${NOWONLY:-}" ] && [[ $(nowof "$3") != *'"'* ]]; } || { TCKEPT=$(TCKEEP=1 testpick "$1") || TCKEPT=''; planput "tc${PAUSEONLY:+pause}" "$TCKEPT"; }; } # <open issues json> <retried or ""> <the control record>: reads the queue once in the plan (upplanread(), lib/pickplan.sh) and, when it may take a card with no GitHub issue, those cards (testpick() with TCKEEP: TCKEPT; none when the read fails), keeping them for the commit
# Fails, saying so, when the same-file check judged issues (JUDGED: overlap()'s OVLQ, given by turnpick()) and <the
# issue> the pick would take is not one of them, nor of the now list of <the control record> pickrun() read (the check
# never judges those). A change made while the check ran put it first: a `control hold` of a judged issue (self-heals
# entry hb9d0e95d08cd), or a `control order` that moved an issue it never judged ahead of them. The pick then takes
# nothing, and the next turn judges the queue again.
# A pick for the slot beyond the project's cap (BEYOND, set by run(): redfix(), redtests()) takes a main-red fix card or nothing:
# REDONLY's (redpick(), in pickrun(): the plan asks the commit for it), or a Tests page card about a file of REDFILES (testpick()); with NOWONLY (control now), an issue of now (pickrun()).
pickbeyond() { # <retried or ""> <the open issues, as asked() gives them>; in pickrun(), its variables
  local n
  [ "${PICKPASS:-}" != plan ] || { [ -z "${1:-}" ] || return 0; [ -z "${REDFILES:-}" ] || [ ! -s "${TACARDS:-}" ] || { planput tc "$(TCKEEP=1 testpick "$2")"; echo plan; return 0; }; [ -z "${REDONLY:-}" ] || [ -n "$ONLY" ] || [ ! -s "${MAINRED:-}" ] || echo plan; return 0; };[ -z "${1:-}" ] && [ -n "${REDFILES:-}" ] && [ -s "${TACARDS:-}" ] && n=$(tcq "$2") && [ -n "$n" ] && echo "$n"; return 0
}
# The issues the split lines name as filed (split.filed), of the card records, the retried file and the ended list
# (endedrecs(), lib/records.sh: a split card the archive moved), as a JSON list for cardorigin($fu; $filed)
# (lib/cardlanes.sh); read only when <issue> of <the open issues> contains a slice note, even without a follow-up
# label, so a slice whose label an owner took off keeps its origin (split-slice). [] for any other issue.
pickslices() { # <issue> <the open issues>
  jq -e --argjson n "$1" "$GROWSLICE"'map(select(.number == $n))[0] |
    (.body // "" | tostring | split("\n") | sliceby("[0-9]+")) != null' <<<"$2" >/dev/null 2>&1 || { echo '[]'; return 0; }
  { endedrecs; recs; olds; } 2>/dev/null | jq -cRn '[inputs | fromjson? | objects | select(.step == "split") | .split.filed? | arrays | .[] | numbers] | unique'
}
# The fields of <issue>'s picked line (pickrun()), from <the open issues>: its title, created time, origin
# (cardorigin(), with the slices pickslices() reads), what it depends on, beyond the cap why (BEYOND), and with the
# lanes (LANEOF) its kind and lane. Fails when they do not read as JSON.
pickfields() { # <issue> <the open issues>
  local sp is
  is=$(jq -c --argjson n "$1" 'map(select(.number == $n))' <<<"$2") && is=$(ownbodied "$is") || return 1
  sp=$(pickslices "$1" "$is") || sp='[]'
  jq -c --arg fu "$FOLLOWUP" --argjson of "${LANEOF:-null}" --arg b "${BEYOND:-}" --argjson sp "${sp:-[]}" "$DEPS$CARDKIND"'.[0] | cardkind($fu) as $k
    | {title: (.title // "")[0:200], created: (.createdAt // "" | tostring), origin: cardorigin($fu; $sp), dependsOn: ('"$DEPSON"' | unique)} + (if $b == "" then {} else {beyond: $b} end) + if $of == null then {} else {cardKind: $k} + ($of[$k] // null | if . == null then {} else {lane: .} end) end' <<<"$is" 2>/dev/null
}
pickjudged() { # <issue> <the control record>
  [ -z "${JUDGED:-}" ] || jq -e --argjson n "$1" --argjson q "$JUDGED" '(.now // []) as $w | $n | IN($q[]) or IN($w[])' <<<"$2" > /dev/null 2>&1 \
    || { echo "conveyor: #$1 was not among the issues the same-file check judged (a hold or an order changed after it); nothing is picked, and the next turn checks again" >&2; return 1; }
}
# The cap as pickrun() reads it again, on <the control record> it read and <the one the turn's reading was taken for>
# (or none): fails when the pick must wait for the next turn's count. Not a pick beyond the cap (BEYOND).
pickcap() { # <the control record now> [the control record the turn read]
  local ob
  [ -z "${2:-}" ] || [ "$1" = "$2" ] || [ -n "${BEYOND:-}" ] || jq -en --argjson a "$2" --argjson b "$1" --argjson d "$CAP0" --arg n "${TURNBUILDING:-}" '($b.cap // $d) as $k | $k >= ($a.cap // $d) or ($n != "" and $k > ($n | tonumber))' > /dev/null 2>&1 || return 1 # the turn picks below the cap it read in <the control record> (cap, CAP0 when none: turnpick(), lib/run.sh); a lower one read here (`control cap` since) waits for the next turn's count, unless it still has a slot free for the turn's cards on the belt (TURNBUILDING, turnpick())
  # The loop's turn (TURNOTHER set, turnpick(), lib/run.sh): a `land-branch` card started since its count (cardsother(), lib/run.sh, read anew; TURNOWN: the loop's own cards) takes a slot too, seen here under the records' lock in the commit pass, so one that starts during the same-file check is not missed.
  [ -z "${TURNOTHER:-}" ] || [ -n "${BEYOND:-}" ] || { ob=$(cardsother "${TURNOWN:-}" | grep -c .; true) && { [ "$ob" -le "$TURNOTHER" ] || jq -en --argjson b "$1" --argjson d "$CAP0" --argjson n "$((${TURNBUILDING:-0} + ob - TURNOTHER))" '($b.cap // $d) > $n' > /dev/null 2>&1; }; }
}
# The fix card of a red main commit (redpick(), lib/mainred.sh) goes ahead of the queue, as its P0 issue did; it counts
# toward max-cards (not in `pick retried`), and a run limited by --only takes none. One that cannot be picked leaves
# the queue to go on. The loop's pick of the record's now list (NOWONLY, turnpick(), lib/run.sh) takes one below the
# cap, ahead of the now issues, on a free lane that starts one, and none beyond the cap
# (BEYOND), whose slot is the main-red pick's own (turnpick()). Bug: a now issue took the free slot first (he2bb40c7a188).
pickred() { # <retried or "">
  [ -z "$1" ] && [ -z "$ONLY" ] && [ -s "${MAINRED:-}" ] || return 1
  if [ -n "${NOWONLY:-}" ]; then
    [ -z "${BEYOND:-}" ] && [ "${LANESHELD:-}" != - ]
  else
    [ -z "${BEYOND:-}" ] || [ -n "${REDONLY:-}" ]
  fi
}
pickrun() { # [retried or ""] [the weekly limit reading's percent] [the open issues, as asked() gives them] [the control record the reading was taken for]
  # shellcheck disable=SC2034 # TCKEPT: set by pickread(), read by tckept() (lib/pickplan.sh) through testpick() (lib/testaction.sh)
  local issues=${3:-} n card l again c u m='' f s red='' PICKMODE RELONLY LANEON='' LANEOF='' LANETAKE='' UPKINDS='' k UPKEPT='' UPKEY='' UPALL='' UPALLKEY='' UPLANE='' UPLANEKEY='' TCKEPT='' jd='' MAINRED=${MAINRED:-} PAUSEONLY=${PAUSEONLY:-}
  local -A ik=()
  check && c=$(ctl) || return 1
  # The loop's turn read <the control record> before its issues: what of its now they do not list has closed, unless `control now` asked for it since (adopted()). The plan saves these holds in a lockedfor step of its own, the places of kept texts read from GitHub before it (relrevs() read), and reads the record again, as the commit reads it; the commit then takes them as saved.
  [ -z "$issues" ] || [ "${PICKPASS:-}" = commit ] || if [ "${PICKPASS:-}" = plan ]; then relrevs "$issues" "$c" read; k=$(lockedfor pick fresh pickholds "$issues" "${4:-}" put) || return 1; [ "$k" != stale ] || { echo stale; return 0; }; c=$(ctl) || return 1; else pickholds "$issues" "${4:-}" || return 1; fi
  planstamp "$issues" "$c" || return 1 # the plan: what its commit checks each candidate against, read before its reads (lib/pickplan.sh)
  [ "${PICKPASS:-}" != commit ] || planorder "$c" || { echo again; return 0; } # a `control order` since the plan: the plan is stale (lib/pickplan.sh)
  # The accounts changed since the loop read the record: its reading is another account's, and a paused pick (below) too
  # judges the guard with it; the next turn reads again. The same record is not read again: no jq for it (#1542).
  [ -z "${4:-}" ] || [ "$c" = "$4" ] || [ "$(acctkey "$c")" = "$(acctkey "$4")" ] || { echo wait; return 0; }
  pickcap "$c" "${4:-}" || { echo wait; return 0; } # the cap, read again (above)
  PICKMODE=$(jq -r '.mode // "run"' <<<"$c") || return 1 # the mode on disk as read, a pause pickstate() lifts too (room(), above, reads it again)
  pickstate "${2:-}" "${1:-}"; [ "$s" = running ] || { relpaused; [ "$s" != paused ] || [ -n "${NOWONLY:-}${REDFIRST:-}" ] || [ -n "$(blocknow "$c")" ] || ghwait > /dev/null || pausepick "$c" "${2:-}" "${1:-}"; return; } # a pause lets the release's notes card alone through (pausepick(), lib/relfix.sh), never by the now or red-first pick (NOWONLY, REDFIRST), nor while the pause after cards blocked in a row stands (blocknow(), below), nor before GitHub's limit for the account resets (ghwait(), below)
  [ -n "$issues" ] || { echo wait; return 0; } # no list: the loop asked for none, the record not saying running a moment ago. It asks at its next turn.
  ! ghwait > /dev/null && ! nowjoined "$c" && [ -z "$(blocknow "$c")" ] || { echo wait; return 0; } # GitHub's limit for the account used up (lib/ghlimit.sh): no card before it resets, nor while an issue joined now after the loop's turn read the record (nowjoined(), lib/control.sh), nor while the pause after cards blocked in a row stands, read again here under the records' lock (lib/blockrun.sh: a card that wrote its block after the turn read the count, blockhold(), holds this pick too); the next turn asks again
  # The lanes (above). With a free lane that has kinds, what it starts hangs on the kinds queued: the release limit is
  # read first (pickrel(), below), then the queue (lanequeue()); each card below is passed over unless a free lane
  # starts its kind (LANETAKE), and the issues' kinds are kept by number (ik). LANEOF is the lane each kind starts on.
  # Lanes that are not those the same-file check judged the queue under (LANESEEN: lanekey(), given by turnpick()) start nothing, but those of a lower cap (lanesame()).
  # A now issue needs no lane, but a fix ahead of it competes with the whole queue.
  pickred "${1:-}" && red=1
  if [ -z "${BEYOND:-}" ] && [ -n "${LANESHELD:-}" ] && { [ -z "${NOWONLY:-}" ] || [ -n "$red" ]; }; then
    [ "${LANESEEN--}" = - ] || lanesame "$LANESEEN" "$c" \
      || { echo "conveyor: the lanes changed after the same-file check; nothing is picked, and the next turn checks again" >&2; echo wait; return 0; }
    l=$(lanejq "$c" "$LANESHELD" null) && LANEOF=$(jq -c .of <<<"$l") && k=$(jq -r .narrow <<<"$l") || return 1
    if [ "$k" = true ]; then
      LANEON=1
      pickrel "$issues" || { k=$?; [ "$k" = 3 ] || return 1; echo wait; return 0; }
      # The queue, read once (upnext()): lanequeue() and the pick below get this list; it ends with this pick. So are the cards with no GitHub issue, when the pick below asks for one (testpick(), lib/testaction.sh: TCKEPT): lanequeue()'s look and that pick read it. The commit reads neither: it takes the plan's (lib/pickplan.sh).
      [ "${PICKPASS:-}" = commit ] || NOWONLY='' pickread "$issues" "${1:-}" "$c" || return 1
      l=$(lanequeue "$c" "$LANESHELD" "$issues" "${1:-}") || return 1
      UPKINDS=${l#*$'\n'}; [ "$UPKINDS" != "$l" ] || UPKINDS=''; l=${l%%$'\n'*}
      LANEOF=$(jq -c .of <<<"$l") && LANETAKE=" $(jq -r '.take | join(" ")' <<<"$l") " || return 1
      while read -r l k; do [ -z "$l" ] || ik[$l]=$k; done <<<"$UPKINDS"
    fi
  fi
  if [ -n "$red" ] && [ "${PICKPASS:-}" != plan ] && { [ -z "$LANEON" ] || [[ $LANETAKE == *" red "* ]]; } \
    && { [ -z "${NOWONLY:-}" ] || [ "$LANEOF" != '{}' ]; } \
    && n=$(redpick) && [ -n "$n" ]; then echo "$n"; return 0; fi # the plan reads on: redpick() reads no GitHub, so the commit asks it
  if { [ -n "${BEYOND:-}" ] && [ -z "${NOWONLY:-}" ]; } || [ -n "${REDFIRST:-}" ]; then pickbeyond "${1:-}" "$issues"; return 0; fi # (pickbeyond(), above)
  # The release limit (rellimit(), above): while it is on, the cards with no GitHub issue and the issues below are only that release's.
  # The same-file check judged the queue under the limit it read (RELSEEN, its OVLREL, given by turnpick(): unset when
  # it judged nothing): a limit that changed since (a stop, a run that began or ended, a fix filed) gives other issues,
  # which it never judged. Nothing is picked; the next turn checks again. The lanes may have read it already (above).
  [ -n "$LANEON" ] || pickrel "$issues" || { k=$?; [ "$k" = 3 ] || return 1; echo wait; return 0; }
  if [ "${PICKPASS:-}" = plan ]; then [ -n "$LANEON" ] || pickread "$issues" "${1:-}" "$c" || return 1; [ -z "$ONLY" ] || planput onlywait "$(pickonly "$issues" "${1:-}" && echo 1)" || return 1; echo plan; return 0; elif [ -n "$ONLY" ] && [ -z "$LANEON" ] && [ "${PICKPASS:-}" != commit ]; then upplanread "$issues" "${1:-}" || return 1; fi # the readings made (with the lanes, above) and kept, the plan ends: what follows is the commit's, on the plan's candidates (tcq(), pickq(), lib/pickplan.sh); locked pick with --only also reads once for pickq() and pickonly()
  if [ -n "${NOWONLY:-}" ]; then LANEON='' LANEOF='' LANETAKE=''; fi
  # Then a card with no GitHub issue (testpick(), lib/testaction.sh), asked for at once, ahead of the queue, the same way.
  # A run limited by --only takes only the review follow-ups and split parts of the issues it names (testpick() reads ONLY).
  # It holds back a card as an issue is held: one that depends on an open issue, or has a label the owner set to never build.
  # One exception: the first issue upnext() gives is in the control record's order list (`control order`): ordered
  # issues and ordered cards go by their place in it, so testpick() is given that issue (m) and takes only a card placed
  # before it; with none, the issue starts before these cards, which the loop would otherwise start pick after pick
  # ahead of it. testpick() finds the issue's place in the order it reads itself: adopt() above may have taken pins out of the
  # order since $c was read, and a place from $c would then let a card jump the issue. With the lanes, that issue is the
  # first one a free lane starts: one no free lane starts holds back no card. The now pick (NOWONLY) takes only the ready cards with no GitHub issue of now (`control now <card id>`: testpick() given NOWCARDS, ahead of the pins and the queue), then the ready issues of now, in queue order.
  if [ -z "${1:-}" ] && [ -s "${TACARDS:-}" ] && { [ -z "${NOWONLY:-}" ] || [[ $(nowof "$c") == *'"'* ]]; }; then
    if [ -z "${NOWONLY:-}" ] && jq -e '.order != []' <<<"$c" >/dev/null; then
      u=$(pickq "$issues" "" | jq -r '.[] | "\(.number) \(.again)"') || return 1
      m=${u%%$'\n'*}; m=${m%% *}
      [ -z "$LANEON" ] || m=$(while read -r m _; do [ -n "$m" ] && [[ $LANETAKE == *" ${ik[$m]:-issue} "* ]] && { echo "$m"; break; }; done <<<"$u")
    fi
    if n=$(NOWCARDS=${NOWONLY:+$(nowof "$c")} tcq "$issues" "$m") && [ -n "$n" ]; then echo "$n"; return 0; fi
  fi
  [ -n "${u+x}" ] || u=$(pickq "$issues" "${1:-}" | jq -r --arg w "${NOWONLY:+$c}" '($w | if . == "" then null else fromjson.now end) as $w | .[] | select($w == null or (.number | IN($w[]))) | "\(.number) \(.again)"') || return 1
  [ -z "${NOISSUE:-}" ] || { ! ghmissed || { echo again; return 0; }; while read -r m; do [ -n "$m" ] && { [ -z "$LANEON" ] || [[ $LANETAKE == *" ${ik[${m% *}]:-issue} "* ]]; } || continue; { [ "${PICKPASS:-}" != commit ] || planissueas "${m% *}" "$issues"; } && { echo issue; jd=''; break; }; jd=1; done <<<"$u"; [ -z "$jd" ] || { echo judged; return 0; }; [ -z "${PICKEMPTY:-}" ] || ! pickempty "$u" "$issues" "${1:-}" || echo empty; return 0; } # a pick of a card with no GitHub issue only (NOISSUE, turnpick(), lib/run.sh: its next one after such a card) takes no issue of the queue: it says issue when one is next (a free lane takes it), else nothing (empty when PICKEMPTY asks and no issue is ready at all, below); in the commit, one changed since the plan (the turn's same-file check gave it a `Depends on` line: planissueas()) is no next issue, as the pick passes it over (planissue()), and saying issue ran the check again for it: with no other issue next, it says judged (jd), as the check stopped it (bug: the turn ended none)
  # The first issue whose fields for its picked line read as JSON: one that does not is named in the log and skipped,
  # and the next one is taken on this same pick, so it holds back no other ready issue. With the lanes, an issue no free
  # lane starts is passed over, and the line names the issue's kind and its lane (LANEOF); in the slot beyond the cap, why (BEYOND: control now).
  # The commit checks each of the plan's issues against what it reads under the lock (planissue(), lib/pickplan.sh):
  # one picked, held, shut or changed since is passed over; once 3 candidates failed, it picks nothing and the pick
  # plans again. The fields are read before that check, so an issue whose fields do not read as JSON is skipped as
  # above and is not counted as one of those 3. The queue it reads (pickq()) has no issue the turn took (on any of its plans: plantook()), so neither has `control order`.
  n=''
  while read -r m; do
    [ -n "$m" ] || continue
    [ -z "$LANEON" ] || [[ $LANETAKE == *" ${ik[${m% *}]:-issue} "* ]] || continue
    [[ ${m% *} =~ ^[0-9]+$ ]] || { echo "conveyor: the pick step read #${m% *}, which is no issue number; #${m% *} is skipped, and the next ready issue is picked" >&2; continue; }
    f=$(pickfields "${m% *}" "$issues") || { echo "conveyor: the pick step could not read the title and created time of #${m% *} as JSON; #${m% *} is skipped, and the next ready issue is picked" >&2; continue; }
    if [ "${PICKPASS:-}" = commit ]; then planissue "${m% *}" "$c" "$issues"; k=$?; [ "$k" = 0 ] || { [ "$k" = 1 ] || { echo again; return 0; }; u=$(grep -vxF -- "$m" <<<"$u") || u=''; continue; }; fi # one passed over is no ready issue for pickempty() either
    n=$m; break
  done <<<"$u"
  [ -z "$n" ] || pickjudged "${n% *}" "$c" || { echo wait; return 0; } # (below)
  # The machine's yes (room()): a card it holds back waits, and the loop asks again at its next turn.
  ! ghmissed || { echo again; return 0; }; [ -z "$n" ] || room "${n% *}" >/dev/null || { echo wait; return 0; } # a pick's commit that lacked a GitHub read (lib/pickplan.sh) picks nothing
  if [ -z "$n" ]; then
    [ -z "$RUNNING" ] || slotturn "$RUNNING" # nothing to pick: no card of it waits for a slot
    { [ -n "$ONLY" ] && pickonly "$issues" "${1:-}" && echo wait; } \
      || [ -z "${PICKEMPTY:-}" ] || ! pickempty "$u" "$issues" "${1:-}" || echo empty; return 0 # PICKEMPTY (turnpick(), lib/run.sh): say empty when no card or issue is ready at all; every other stop that picks nothing says nothing
  fi
  again=${n#* }; n=${n% *}
  # A card id is its second, its project and its issue. One retried within the second its blocked card was picked in waits for
  # the next: the two would share a kept folder, and the patch kept there is what the new card starts from.
  while card="c$(date -u +%Y%m%dT%H%M%S)-$CTAG-$n"; stdb ask lines retried | grep -F "\"card\":\"$card\"" >/dev/null; do sleep 1; done
  l=$(line "$card" "$n" picked ok "$f") && pickedput "$l" "$n" "$card" && plantook "$n" && echo "$card $n $again"
}

# `pick --dry` (plan section 13, A7: the shadow-comparison contract): the issue pick would take now, from frozen inputs:
# an open-issues file as asked() gives it and a state folder (its card records, retried file, control record, landed
# list, ended list, weekly limit readings and count of the cards blocked in a row; a file it lacks is read as the loop
# starts it, empty). While that count holds the picks (blocknow(), lib/blockrun.sh), as pickrun() reads it, no issue,
# paused or running. As in the loop, the guard uses a reading older than LIMIT_OLD only if the window's reset
# time is in the future.
# No new reading is asked for. It writes nothing, there or anywhere: no lock, no check mark, no hold of adopt() or edited() saved (the
# record is read with them) and no card. Prints the issue number, or nothing when pick would take none. The release
# limit (rellimit()) is applied as the pick applies it, from the project's release record, the folder's records and
# its Tests page's cards (testactions/cards.json), with no write: while a release runs, no issue.
drypick() { # <open issues file> <state folder>
  # shellcheck disable=SC2034 # DRYPICK is read by recs(), olds() and guardlast() in lib/records.sh
  # shellcheck disable=SC2034 # LANDEDTSV and ENDED are read by landedall() and endedrecs() in lib/records.sh: the folder's own lists
  local issues c bad w DRYPICK=1 LANDEDTSV=$2/landed.tsv ENDED=$2/archive/ended.jsonl TACARDS=$2/testactions/cards.json RELONLY BLOCKRUNF=$2/${BLOCKRUNF##*/}
  issues=$(jq -ce 'arrays' "$1") || { echo "conveyor: $1 is not a list of open issues" >&2; return 1; }
  READ=$2/$(basename "$STATE"); READ_OLD=$2/$(basename "$RETRIED"); CONTROL=$2/control.json; LIMIT=$2/$(basename "$LIMIT")
  [ -e "$READ" ] || READ=/dev/null; [ -e "$READ_OLD" ] || READ_OLD=/dev/null
  # Only the records' whole lines are read (check() says why), straight from the file: a copy would be a write.
  # A line the check refuses is left out, as the loop sets it aside (check(), views.sh) before it picks.
  w=$(($(wc -l < "$READ"))) || return 1
  bad=$(head -n "$w" "$READ" | reccheck) || return 1
  c=$(ctl) && c=$(adopted "$c" "$issues") && c=$(edited "$c" "$issues") && [ -n "$c" ] || return 1
  [ -z "$(blocknow "$c")" ] || return 0 # as pickrun() holds every pick, paused or running, while the count is at the rule blockrun
  c=$(pauselift "$c") && [ "$(state "$c" "$(guardread "$c")")" = running ] || return 0 # as pickrun() lifts a pause for a red release's fix cards
  RELONLY=$(READ=<(head -n "$w" "$READ" | awk -F'\t' 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") -) rellimit "$issues") || return 1
  READ=<(head -n "$w" "$READ" | awk -F'\t' 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") -) upnext "$issues" '' '' "$c" | jq -r '.[0].number // empty'
}

# The picks of the loop's turn (run(), lib/run.sh), in run()'s own variables: a card in every free slot, while the belt stays below the cap and each pick starts a card (the first pick that starts none ends the turn). Each pick after a start counts the card on the belt, reads the cap again from the control
# record (a `control cap` set since the turn began holds the next pick), stops while a session's API-side error is
# fresh (apifresh(), as turnask() does), reads the records the card started with (stdbkeeps), and after a wake since the turn's issue read (ISSUESWOKE) goes on picking on the turn's plan and the record's fresh now list (NOWCTL), with no new issue read (stops only when there is no shared plan: see below), then runs every check
# the first one ran (turnpick(): the lanes, the machine's room, the control record under the records' lock) but the
# same-file check: that runs on the first pick below the cap (OVLTURN), and judges the issues of every free
# slot in one model call (overlap()); the picks after it start those it judged, OVLN at most (after one that starts a card with no GitHub issue, which takes a lane, the next runs the check again, but only when no other such card comes first: OVLTURN again, turnpick(); so does the start of the last issue it judged). The turn's own control
# record (ctl) is kept: the guard's reading (pct) was taken for it. The picks share one plan (PICKTURN, pick(), lib/pickplan.sh), but in a turn that began while a release run was under way (relunder()), where each plans its own and the check runs again after each card with no GitHub issue or after the last judged issue, even before another card with no GitHub issue.
# Its status is 0 when it started a card, 1 when it started none, and 2 when a pick found the loop's code stale and the loop may not pick on it (no more picks this turn; the loop restarts once its restart is due: due and new, turnopen() and turncount(), lib/run.sh). A pick that finds it stale while due is empty (engine code landed after the turn began) works out due as the next turn would (turnpicked(), turndue()): set (the next turn would pick on the same stale code), it picks again at once and the turn goes on (#2565); still empty (not a `serve`, a release run under way, the pinned install not there), the turn ends.
# A wake after the turn's issue read began (nudged, run()'s URG trap: a count of wakes, not ISSUESWOKE, the count as the read began), whatever the age of that read, checked just before each pick, after stdbkeeps, or after a pick that started none, does not end the turn's picks while its plan has startable cards (issue 2689): the picks after it commit on the turn's plan alone (PLANONLY, pick(), lib/pickplan.sh), and its now pick reads the record's now list again before each pick (NOWCTL, turnpick(): the cards a `control now` added start first). A fresh now list that names an issue the turn's issue read does not list (one filed after it) ends the picks there (wake), as the now pick can start only an issue of that read: the next turn reads the issues again and starts it first. They go on until one starts none; run() then starts the next turn at once, which reads the issues again. A turn with no shared plan (a release run under way) still makes no pick after a wake. Why the picks stopped goes in TURNEND, the turn line's end (turnlog(), lib/turns.sh): full (the cap), api (apifresh), wake (a wake came, and the plan had no more to start), stale (status 2), else turnpick()'s TURNWHY (empty, judged or none).
# shellcheck disable=SC2034 # OVLTURN is read and set by turnpick() in lib/run.sh, PICKTURN by pick() in lib/pickplan.sh, TURNEND by turnlog() in lib/turns.sh, OVLCARDS by tcready() in lib/testaction.sh
turnpicks() {
  local -I building
  local r s k f inuse woke='' PLANONLY='' NOWCTL='' OVLTURN=open OVLN='' OVLCARDS='' PICKTURN=''; relunder || PICKTURN=$(mktemp -d) || PICKTURN=''
  turnpicked; r=$?; s=$r
  while [ "$r" = 0 ] || { [ "$r" = 1 ] && [ -z "$woke" ] && [ -n "$PICKTURN" ] && [ "${nudged:-}" != "${ISSUESWOKE:-}" ]; }; do
    # A card can end during overlap. Recount cards and slots together before the next pick.
    [ "$r" != 0 ] || { cardsbusy; RUNNING=$inuse; turnsay; }
    f=$(ctl 2>/dev/null) || f=''; k=$(jq -r --argjson d "$CAP0" '.cap // $d' <<<"$f" 2>/dev/null) && [ -n "$k" ] && cap=$k
    [ -z "${lim:-}" ] || [ "$cap" -le "$lim" ] || cap=$lim
    [ "$building" -lt "$cap" ] || { TURNEND=full; break; }; ! apifresh || { TURNEND=api; break; }
    stdbkeeps; [ "${nudged:-}" = "${ISSUESWOKE:-}" ] || [ -n "$PICKTURN" ] || { TURNEND=wake; break; }
    [ "${nudged:-}" = "${ISSUESWOKE:-}" ] || { woke=1 PLANONLY=1; }
    [ -z "$woke" ] || [ -z "$f" ] || NOWCTL=$(jq -c --argjson n "$(nowof "$f")" '.now = $n' <<<"${ctl:-null}" 2>/dev/null) || NOWCTL=''
    [ -z "$NOWCTL" ] || ! jq -e --argjson n "$(nowof "$NOWCTL")" '[.[]?.number] as $h | any($n[] | numbers; IN($h[]) | not)' <<<"${issues:-[]}" > /dev/null 2>&1 || { TURNEND=wake; break; }
    turnpicked; r=$?; case $r in 0) [ "$s" = 2 ] || s=0 ;; 2) s=2 ;; esac
  done
  case $r in 1) TURNEND=${woke:+wake}; TURNEND=${TURNEND:-${TURNWHY:-none}} ;; 2) TURNEND=stale ;; esac; [ -z "$PICKTURN" ] || rm -rf "$PICKTURN"; return "$s"
}
turnpicked() { local r; turnpick; r=$?; [ "$r" = 2 ] && [ -z "${due:-}" ] || return "$r"; turndue; [ -n "$due" ] || return 2; [ "${nudged:-}" = "${ISSUESWOKE:-}" ] || { TURNWHY=wake; return 1; }; turnpick; } # one pick of turnpicks(), above; its pick again after a stale answer is a pick after the first, so a wake since the turn's issue read stops it as it stops turnpicks()

# The same-file check before a pick (docs/commands.md, Issues), run by the loop outside the records' lock, as a model
# call takes seconds and every card's line waits on that lock. Cards on the belt that change the same lines of a file
# clash when the second lands, and that card goes back to a fix session; holding every card that might share a file
# waits far longer. So the issues the free slots would take now (upnext's first <free slots>, in queue order) are read
# beside the cards on the belt (a card of an issue with a picked line and no landed, closed or blocked one) and beside
# each other by one short judgement before the turn starts them (turnpick(), lib/run.sh; again if a card with no GitHub issue or the last judged issue starts and another check is needed): the builder's CLI on the
# last model the pack's models.allowed lists for that CLI (the pack lists them best first: the seed is the first; none
# listed, the builder's own) at low effort, with no tools, OVERLAP_TIMEOUT at most. Only when it answers that an issue
# and card #N, or an issue #N before it in that list, clearly change the same part of the same file does the issue get
# `Depends on: #N` (depends(), the Board's "Depends on…", which refuses a cycle) and a one-line comment naming the file
# and #N; the open issues the pick reads then hold that line, so it takes the next issue, and this one waits on #N as
# any dependency does. OVLN is the count of judged issues with no dependency added: the turn starts no more issues than
# that on this judgement (turnpick(); a card with no GitHub issue it starts does not count, and the next pick judges again, as it does once that many have started: an issue then next is judged before it starts). A call that fails, times out or answers anything else, or a dependency that cannot be written, leaves
# the issues to be picked as they are (OVLN empty: no count), unless the owner released a new text while the call ran
# (ovlrel(), lib/relfix.sh: the queue then starts no card in this turn). An issue is judged once against the same cards on the
# belt and beside the same issues (OVL_SEEN, ovlseen()), so a pick the machine holds back is not asked again at every
# turn; one that got a dependency is
# never judged again by this loop, so the owner's × on the Board is not undone. That line is the engine's own edit: an
# issue the owner released, whose text no one else changed, is not held again for it (relkeep()). CONVEYOR_OVERLAP_CMD runs in place of
# the CLI, the prompt on its stdin and the answer on its stdout (the tests' seam).
# Cards with no GitHub issue (a split part, a review follow-up) are in the same call: those on the belt (a picked line
# and no landed, closed or blocked one) by card id, and the ready ones the free slots would start (testpick() looking
# only as pick() takes them, its first <free slots>, each on its free lane, read only with a card on the belt) by entry id, each with its title
# and the first 4000 characters of its entry's body. A queued card waits only on a card on the belt: it gets
# `Depends on: <card id>` or `Depends on: #N` in its entry (tcovl(), lib/ovlcards.sh), which testpick() waits on,
# listed in its ovlDeps. When overlap() runs, ovlended() reads retried cards too and removes the line if the card
# or issue ended blocked, closed or shut, or if it names the split part's own parent, even while the parent is open.
# A full belt skips overlap(). The turn then starts only the cards
# the check read (OVLCARDS), as it does once a queued issue got its line. A queued issue never
# waits on a card id. A queued card is judged once against the same belt (OVL_SEEN, c:<entry id>): one judged before
# is not sent again. It does not count in OVLN. A call no valid answer line could come from is not made.
declare -gA OVL_SEEN=()
# Whether the check can skip this batch of issues against the same belt.
# OVL_SEEN[<issue> <belt>] keeps the issues it was judged beside: it counts as judged only when each issue of this batch
# was among them, as two issues judged in two batches (a machine hold, then `control order` or a cap change) were never
# compared, and would start side by side (self-heals entry h8cecfcb68914).
ovlseen() { # <space-separated issue numbers> <belt>
  local n m
  for n in $1; do
    [ -z "${OVL_SEEN[$n]+1}" ] || continue
    for m in $1; do [[ ${OVL_SEEN[$n $2]-} == *" $m "* ]] || return 1; done
  done
  return 0
}
# The ready cards with no GitHub issue the turn's picks would start, as overlap() judges them, by entry id, as a json
# list: testpick() looking only, on OVL, as pick() takes them (with narrow lanes, on the kept rows, TCKEPT). With an order,
# only a card placed before its first issue (<the issues judged>' first, given to testpick() as pick() gives it). The
# first <free slots> of them, with <the lanes' plan> (laneovl()) each on the free lane it starts on, as the picks take
# them before the issues (lanefirst()). Taking an issue can turn another lane to follow-ups, so simulate both
# queues and keep only the other candidates' kinds in rest. Bugs: the first <free slots> whose kind
# some free lane starts were sent, so two cards for one lane were judged and the card the other lane then started was
# not (self-heals entry h973df3690490); and with the rest the plan's own, a split part taken left its kind queued, so a
# lane that moves to its next kind once no issue is queued was not seen to start the review follow-up after it.
ovlqa() { # <the control record> <the issues judged json> <free slots> <the lanes' plan, or "">
  local m='' r
  ! jq -e '(.order // []) != []' <<<"$1" >/dev/null 2>&1 || m=$(jq -r '.[0] // empty' <<<"$2")
  r=$(RELONLY=$OVLREL TCPROBE=id testpick "$OVL" "$m" 2>/dev/null) || r=''
  r=$(grep -E '^c:[^ ]+ [^ ]+$' <<<"$r") || r=''
  if [ -n "$4" ]; then
    printf '%s\n' "$4" "$r" | jq -Rrnc 'input | fromjson | (.rest = .nocards | del(.issues)), inputs, .issues' \
      | lanefirst "$3" "$1" "$LANESHELD" | jq -Rcn '[inputs | select(startswith("c:")) | ltrimstr("c:")]'
  else jq -Rcn --argjson k "$3" '[inputs | capture("^c:(?<e>[^ ]+) ") | .e] | .[0:$k]' <<<"$r"; fi
}
# A failed call (its timeout too) judged nothing, but a release made while it ran still gives the pick its new text,
# and then the queue starts no card in this turn (ovlrel(): OVLN 0), which the log says in place of a pick without
# the check (bug: it said they are picked without it, self-heals entry hde0b8191d13b).
ovlfailed() { # <original control> <belt key> <issues> <cards> <error>
  local w='they are picked without it'
  OVLN=''
  ovlrel "$1" "$2" '[]'
  [ "$OVLN" != 0 ] || w='the queue starts no card in this turn'
  echo "conveyor: the same-file check of $(jq -rn --argjson q "$3" --argjson c "$4" '$q | map("#\(.)") + $c | join(", ")') failed ($5); $w" >&2
}
# shellcheck disable=SC2034 # waits is run()'s (lib/run.sh)
overlap() { # <open issues json> <retried or ""> <the control record> [<free slots>, 1 when not given]: sets OVL to the open issues, with the lines it added, OVLREL, OVLN and OVLCARDS
  local all n belt bc bk ans d f r ln c q qc qa='[]' tk='' nq=() k=${4:-1} w b m l=() o=$3 MAINRED=${MAINRED:-} p='' rd='' TCKEPT=''
  OVL=$1 OVLREL=- OVLN='' OVLCARDS='' OVLQ=''
  [ "$(pauselift "$3")" = "$3" ] || MAINRED='' # a pause a red release lifts starts no main-red fix card, as in pickrun() (pickstate(), lib/relfix.sh): no lane is kept for one
  [ -n "$1" ] && all=$(turncards 2>/dev/null) || return 0
  ovlended "$1" "$all"
  # The record with the hold after an edit applied (edited()), as the pick applies it from the same issues before it
  # takes one (rehold()): else the check judges an issue the pick then holds, and the pick takes the next one unjudged.
  # When it cannot be applied, the pick's own rehold() fails too, and nothing is picked.
  c=$(edited "$3" "$1" 2>/dev/null) && [ -n "$c" ] || c=$3
  set -- "$1" "$2" "$c"
  # The release limit, as the pick reads it (rellimit()), given to upnext() as RELONLY: it then gives the issue the
  # pick takes. OVLREL keeps it (- when none was read): the pick after this check takes nothing when it reads another
  # (pick(): RELSEEN).
  r=$(rellimit "$1") || return 0
  OVLREL=$r
  belt=$(jq -cs '[group_by(.card)[] | select(.[0].issue != 0 and any(.step == "picked") and all(.step | IN("landed", "closed", "blocked") | not)) | .[0].issue] | unique' <<<"$all" 2>/dev/null) || return 0
  # The cards with no GitHub issue on the belt (a split part, a review follow-up), by card id, with their picked line's title and entry.
  bc=$(jq -cs '[group_by(.card)[] | select(.[0].issue == 0 and any(.step == "picked") and all(.step | IN("landed", "closed", "blocked") | not))
    | first(.[] | select(.step == "picked")) | {card, title: (.title // ""), entry: (.entry // null)}]' <<<"$all" 2>/dev/null) || return 0
  bk="$belt $(jq -c 'map(.card)' <<<"$bc")" # the belt an item is judged against (OVL_SEEN)
  # With the lanes (LANESHELD, given by turnpick() as to the pick, lib/cardlanes.sh) and a free lane that has kinds, the
  # issues the picks take are the first ones a free lane starts (lanefirst()), so those are judged: under the lanes of
  # <the control record>, which each pick after this check compares with its own (LANESEEN, lanekey()). The cards with no GitHub issue are read below (testpick()), whether or not an issue is queued.
  ln=''; [ -z "${LANESHELD:-}" ] || ln=$(lanejq "$3" "$LANESHELD" null 2>/dev/null | jq -r .narrow) || return 0
  # With the lanes narrow, laneovl() gives the lanes' plan (p, with the kinds a free lane starts: tk) first, then the
  # issues.
  if [ "$ln" = true ]; then
    # Share the parent issue reads between lanequeue() and ovlqa(). With open lanes only ovlqa() needs the queue.
    if [ -z "$2" ] && [ -s "${TACARDS:-}" ] && [ "$bk" != '[] []' ]; then TCKEPT=$(RELONLY=$OVLREL TCKEEP=1 testpick "$OVL" 2>/dev/null) || TCKEPT=''; fi
    q=$(RELONLY=$OVLREL laneovl "$3" "$LANESHELD" "$OVL" "$2" "$k" 2>/dev/null)
    p=$(head -n 1 <<<"$q") && tk=$(jq -c '.take | arrays' <<<"$p" 2>/dev/null) && [ -n "$tk" ] || return 0; q=$(tail -n +2 <<<"$q")
  else q=$(READ=<(printf '%s\n' "$all") RELONLY=$OVLREL upnext "$OVL" "$2" '' "$3" 2>/dev/null | jq -r --argjson k "$k" '.[0:$k][].number') || return 0; fi
  # An issue of the control record's now list starts with no same-file check (turnpick()), so it is never judged here.
  # Bug: with the machine full the now pick waited, and this check gave the now issue a Depends on line.
  q=$(jq -Rcn --argjson w "$(nowof "$3")" '[inputs | select(test("^[0-9]+$")) | tonumber | select(IN($w[]) | not)]' <<<"$q") || return 0
  # The ready cards with no GitHub issue the turn's picks would start (qa: ovlqa(), above): none in a turn of retried
  # cards only (<retried>). They are read only beside the cards on the belt: with none there, that queue (and its
  # GitHub reads) is not read. Those judged against this belt before are not sent again (qc: OVL_SEEN). They do not
  # count in OVLN: the turn starts them as before. rd: they were read.
  if [ -z "$2" ] && [ -s "${TACARDS:-}" ] && [ "$bk" != '[] []' ]; then rd=1
    qa=$(ovlqa "$3" "$q" "$k" "$p") || qa='[]'
  fi
  for n in $(jq -r '.[]' <<<"$qa"); do [ -n "${OVL_SEEN[c:$n $bk]+1}" ] || nq+=("$n"); done
  qc=$(jq -cn '$ARGS.positional' --args "${nq[@]}") || return 0
  [ "$q" != '[]' ] || [ "$qc" != '[]' ] || return 0
  [ "$q" = '[]' ] || OVLN=$(jq length <<<"$q")
  # No answer line can be valid: no card to judge, no issue's card on the belt and one issue at most (a queued issue
  # waits only on a card of an issue, on the belt or queued before it). Every item judged against these cards already: no call.
  [ "$qc" != '[]' ] || [ "$belt" != '[]' ] || [ "$(jq length <<<"$q")" -gt 1 ] || return 0
  # The issues judged, which the pick reads (JUDGED, pickrun()): set only past the stop above, as an issue the pick takes
  # in place of one held there has nothing to wait on either. Bug: a hold of the one issue on an empty belt stopped the pick.
  OVLQ=$q
  local batch
  batch=$(jq -r 'join(" ")' <<<"$q") || return 0
  if [ "$qc" = '[]' ] && ovlseen "$batch" "$bk"; then return 0; fi
  ans=$(overlapcall "$q" "$belt" "$OVL" "$3" "$qc" "$bc") || { OVLQ=''; ovlfailed "$o" "$bk" "$q" "$qc" "$ans"; return 0; }
  for n in $batch; do OVL_SEEN[$n $bk]=" $batch "; done
  for n in "${nq[@]}"; do OVL_SEEN[c:$n $bk]=1; done
  ovlrel "$o" "$bk" "$q"
  [ "$ans" != NONE ] || return 0
  # One "<issue> TAB <#N> TAB <file>" line for each issue that waits, in queue order. Read from a list, not stdin:
  # depends() and gh_write ask GitHub.
  mapfile -t l <<<"$ans"
  for r in "${l[@]}"; do
    IFS=$'\t' read -r n d f <<<"$r"
    # A queued card with no GitHub issue: the line goes in its entry (no issue to comment on), and ovlDeps lists it, so
    # ovlended() can remove it if the card or issue ends without landing. tcovl() adds no line on a split part's own
    # parent. ovlended() removes any such line even while the parent is open. The turn then starts only the cards this
    # check read (OVLCARDS, tcready(), lib/testaction.sh): the card that now waits frees a slot, which the next ready
    # card, never judged, would take; the next turn judges it.
    if [[ $n == c:* ]]; then w=$d; [[ $d != [0-9]* ]] || w=#$d
      if tcovl add "${n#c:}" "$d"; then OVLCARDS=$qa; else echo "conveyor: card ${n#c:} changes $f as $w does, and the dependency could not be added; it is picked without it" >&2; fi
      continue; fi
    [ -z "${OVL_SEEN[$n]+1}" ] || continue # the owner's × on the Board is not undone
    c=$(ctl) || return 0 # the owner can put an issue on now while the check runs
    jq -e --argjson n "$n" '.now | index($n) == null' <<<"$c" >/dev/null || continue
    b=$(mktemp) || b=''
    ans=$(DEPSBODY=$b depends "$n" add "$d" 2>&1) || { rm -f "$b"; echo "conveyor: #$n changes $f as #$d does, and the dependency could not be added ($ans); it is picked without it" >&2; continue; }
    # The pick's first ready issue may now be one after it, and a card placed before that one in the order, which
    # this check never read, would start: the turn starts only the cards it read (bug: self-heals entry h465cf3059e6b).
    OVL_SEEN[$n]=1 OVLN=$((OVLN - 1)); [ -z "$rd" ] || OVLCARDS=$qa
    w='is being built'; jq -e --argjson d "$d" 'index($d) != null' <<<"$belt" >/dev/null || w='is queued before it'
    gh_write issue comment "$n" --body "Conveyor: this issue now waits on #$d, which $w and changes the same part of $f. If that is wrong, remove it with the Board's Depends on… ×." >/dev/null 2>&1 \
      || echo "conveyor: #$n now waits on #$d; no comment could be added to it" >&2
    # The body written (depends(): DEPSBODY; the body read when the line was there already), which the pick reads: a
    # released issue's kept sum follows it (relkeep()), else the pick holds it again for this edit and takes the next one
    # unjudged. The pick reads it only when depends() read the body the check judged: an edit made while the check ran is
    # not read by this turn (nor with no file): the line is added to the issue the pick reads. Unless the owner released
    # that edit meanwhile: relkeep() moved its sum to the body written, so the pick reads it, and waits (ovlrel(), lib/relfix.sh).
    if [ -n "$b" ] && [ -s "$b" ]; then
      if [ -n "${LOCKHELD:-}" ]; then relkeep "$n" "$b"; else relkeepout "$n" "$b"; fi \
        || echo "conveyor: #$n now waits on #$d; the sum of its released text could not follow the change, so the pick holds it again" >&2
      m=''; jq -e --argjson n "$n" --slurpfile b "$b" 'any(.[]; .number == $n and (.body // "") != $b[0].was)' <<<"$OVL" >/dev/null && m=$(jq -j .now "$b" | p_sha256) && [ -n "$m" ] && ctl 2>/dev/null | relkeeps "$n" "$m" && OVLN=0 waits=1 || m=''
      OVL=$(jq -c --argjson n "$n" --slurpfile b "$b" --arg l "Depends on: #$d" --arg m "$m" \
        'map(if .number == $n then .body = (if (.body // "") == $b[0].was or $m != "" then $b[0].now else (.body // "") + "\n" + $l end) else . end)' <<<"$OVL")
    else OVL=$(jq -c --argjson n "$n" --arg l "Depends on: #$d" 'map(if .number == $n then .body = ((.body // "") + "\n" + $l) else . end)' <<<"$OVL")
    fi; r=$?; rm -f "$b"; [ "$r" = 0 ] || return 0
  done
}
# One answer from a model with no tools: the builder's CLI on the last model the pack's models.allowed lists for that CLI (none
# listed, the builder's own), at <effort>, <seconds> at most, run in <folder> (a scratch folder the caller removes), the answer
# left in <folder>/answer. Returns the CLI's exit (124: the timeout); when no CLI could be started, a Claude seat sent back an
# error or an empty answer, or an Antigravity seat exited non-zero with error output, 1 (or its exit) with why on stdout (nothing else is printed there). With ASKSEAT=judge it runs on the
# judge's seat, its own CLI and model (the split check, lib/slices.sh); ASKSEAT=reviewer, the reviewer's (doctor's check,
# askcheck()). <a JSON schema> (its text) goes to a claude that takes --json-schema (claudedyn(), lib/control.sh): its answer is then its structured_output, as JSON, when it gives one;
# to a codex that takes --output-schema (codexcaps() schema), made strict (CXSTRICT), as <folder>/schema.json, its answer then that JSON. Other CLIs, and one without the flag, are asked as with none.
askmodel() { # <folder> <seconds> <effort> <the control record, or ""> <prompt> [<a JSON schema>]
  local d=$1 p=$5 s a agent model acct rc js=() so=false w e
  s=$(seat "${ASKSEAT:-builder}" "$4") && jqget "$s" agent agent model model && modelsallowed a \
    || { echo "no ${ASKSEAT:-builder} model"; return 1; }
  [ -n "${ASKSEAT:-}" ] || model=$(jq -r --arg g "$agent" --arg m "$model" "$OKMODELS"'okmodels("builder")[$g] // [] | last // $m' <<<"$a") || model=''
  case $agent in
    claude) acct=$(acctenv "$(ctlacct "$4")") || { echo "$acct"; return 1; }; claudebare "$d" || { echo "no settings file for the call"; return 1; } # CLAUDE_ARGS (lib/control.sh)
      [ -z "${6:-}" ] || [ "$CONVEYOR_CLAUDESCHEMA" != 1 ] || { js=(--json-schema "$6"); so=true; }
      (cd "$d" && proxyenv && cacheenv && acctrun "$acct" bare && exec timeout --kill-after=10 "$2" claude -p --model "$model" --effort "$3" "${CLAUDE_ARGS[@]}" \
        --no-session-persistence --output-format json "${js[@]}" <<<"$p" > "$d/raw" 2> "$d/err" 8>&- 9>&-); rc=$? ;;
    codex) model=$(codexmodel "$model") || { echo "$model"; return 1; }
      # The model id a family name resolved to, for a caller that records the call by the model it ran on (pickcall()); the schema, as the Codex can take it.
      printf '%s\n' "$model" > "$d/model"; codexcaps; [ -z "${6:-}" ] || [[ " $CODEX_CAPS " != *" schema "* ]] || { jq -c "$CXSTRICT" <<<"$6" > "$d/schema.json" && js=(--output-schema "$d/schema.json"); } || { echo "the JSON schema could not be written for Codex"; return 1; }
      # --json: its events go to err, the usage of each turn among them (codexread.jq), for a caller that records the call (pickcall()).
      (cd "$d" && codexargs && codexsb read-only sandbox && exec timeout --kill-after=10 "$2" codex exec --json --skip-git-repo-check "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$3\"" \
        -c 'web_search="disabled"' "${js[@]}" -o "$d/answer" - <<<"$p" > "$d/err" 2>&1 8>&- 9>&-); rc=$? ;;
    opencode) (REVIEW_TIMEOUT=$2 ocrun "$d" "$model" "$3" <<<"$p" > "$d/events" 2> "$d/err" 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$OPENCODEANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    # agy reads only, in the scratch folder (agyready readonly, lib/agy.sh).
    antigravity) s=$(agyready "$d" readonly) || { echo "$s"; return 1; }
      (REVIEW_TIMEOUT=$2 agyro "$d" "$model" "$3" <<<"$p" > "$d/events" 2> "$d/err" 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$AGYANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    *) rc=1 ;;
  esac
  # Its login failed and the proxy is the builder's fallback: asked again at once through the proxy.
  case $agent in claude) a=$d/raw ;; opencode|antigravity) a=$d/events ;; *) a=$d/answer ;; esac
  ! loginfallback "$rc" "$agent" "$a" "$d/err" || { PROXY_NOW=1 askmodel "$@"; return; }
  if [ "$agent" = antigravity ]; then
    if [ "$rc" != 0 ]; then
      w=$(cliwords "$(jq -rRn "$NOSTARTSAID" "$d/events" 2>/dev/null | tr -d '\000')" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
      e=$(cliwords "$(tail -n 20 "$d/err" 2>/dev/null | tr -d '\000')" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
      [ -z "$w$e" ] || jq -rn --arg s "${ASKSEAT:-builder}" --arg rc "$rc" --arg w "$w" --arg e "$e" '
        "the \($s) sent back an error (exit \($rc))"
        + (if $w == "" then "" else ": " + $w end)
        + (if $e == "" then "" else "; its error output: " + $e end)'
    fi
    return $rc
  fi
  [ "$agent" = claude ] || return $rc
  # Claude's JSON answer: its result is the answer (asked with a schema, its structured_output, as JSON, when it has one). One that is
  # an error, or an empty result, fails the call with why, as a Claude seat can exit 0 with an empty result and no error (issue 800); with no JSON, a call that failed returns its exit, for the caller to name.
  s=$(jq -Rn '[inputs | fromjson? | objects | select(has("result") or has("is_error"))] | last // empty' "$d/raw" 2>/dev/null) || s=''
  [ -n "$s" ] || [ "$rc" = 0 ] || return $rc
  if [ -n "$s" ] && jq -e --argjson so "$so" '(.is_error != true) and (($so and .structured_output != null) or (.result | type == "string" and test("\\S")))' <<<"$s" >/dev/null 2>&1; then
    jq -j --argjson so "$so" 'if $so and .structured_output != null then .structured_output | if type == "string" then . else tojson end else .result end' <<<"$s" > "$d/answer"; return $rc
  fi
  a=$(cliwords "$(tail -n 20 "$d/err" 2>/dev/null)" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
  jq -rn --argjson j "${s:-null}" --arg s "${ASKSEAT:-builder}" --arg rc "$rc" --arg w "$(cliwords "$(jq -r '.result | strings' <<<"${s:-null}")" | paste -sd ' ' -)" --arg e "$a" '
    ($j.num_turns | if . == null then "no count of turns" elif . == 1 then "1 turn" else "\(.) turns" end) as $t
    | if $j == null then "the \($s) sent back no answer that reads as Claude'"'"'s JSON output (exit \($rc))"
      elif $j.is_error == true then "the \($s) sent back an error (exit \($rc), \($t))\(if $w == "" then "" else ": " + $w end)"
      else "the \($s) sent back an empty answer (exit \($rc), \($t))" end
    + (if $e == "" then "; no error output" else "; its error output: " + $e end)'
  [ "$rc" = 0 ] && return 1 || return $rc
}
