# SPDX-License-Identifier: Apache-2.0
# Up to the cap in force of cards at once, each launched and waited on here: no panes, no relay, no watcher. Nothing to
# pick does not end the run while a card is in flight: that card may land on a NO-GO and so make its follow-ups
# pickable. The loop asks again each time a card ends, and stops only when a pick finds nothing and no card was running
# when that pick began. The running cards are counted before the pick, not after it: a card that lands while the pick is
# asking, or just after, is then still followed by one more pick, which sees its follow-ups. While a builder slot is
# free it also asks at least every POLL seconds, so an issue given back by `retry` is taken without a restart and
# without waiting for a card to end. A retried card does not count toward max-cards: once the run has used them up it
# still picks, but retried issues only. A pick that fails while cards are in flight does not end the run under them (gh
# is asked far more often now): it is asked again at the next turn. A run limited by --only builds every issue of its
# list, however many cards that takes: max-cards is then how many build at once in it (never more than the cap in
# force), not how many it starts. It goes on while an issue of the list waits on a dependency or is held (pick says
# `wait`) and ends once nothing of the list is left to pick or waiting: each one has landed, closed or blocked, or will
# not be picked (it is said at the start). At its start it says which of its issues depend on an open issue outside the
# list (they wait until that closes), are in a dependency cycle, are held (it waits for their release), or will not be
# picked at all (excluded by a rule, kept off by a label, not open). `serve` is the same loop with no end and no
# max-cards: when nothing is in flight and no issue qualifies, or the pick fails, it looks again after IDLE seconds.
# At the top of each turn the loop, `run` or `serve`, also sees to the push: when the last landed commit is in main
# and origin does not have it, and no push is running, it starts one (push, above) beside the cards, at once for a
# landing it has not tried yet and otherwise once PUSH_RETRY seconds have passed since the last try; but not while the
# last push failed its check on the commit main is at (checkheld(): it would fail the same way). The push is not
# a card: it is not counted against the builder cap, and its end only turns the loop. A `run` waits for a push under
# way before it ends (a failed pick does not end it under one either), then exits 1 if a push is still owed. With the
# control record's push rule off (land only, owed()), no push is owed: cards land on main one after another and the
# loop pushes none of them; the Board's Push landed (fulltest()) or Push now (pushnow()) does.
# stop, under the lock: which of the loop's cards in progress end, given as "<pid> <card>" lines. A card that
# has begun filing its follow-ups or landing (read past a fit's or lint's start line: stepline, lib/records.sh) is
# left to finish: stopped there, it could leave filed issues with no landing. So is a card that has begun filing the slices of a split (splitcheck(), growcheck(): lib/slices.sh) or has
# filed them: stopped, its issue would go back to the queue with its slices open. Under the lock, none of them can
# begin either while this asks. A card that waits at its land step for a release run (releasewait(), lib/push.sh) or for another card's landing turn (landwait(), lib/claim.sh),
# or after a landing that failed waits for room under the cap (caphold(), lib/cardland.sh), or waits for its seat's CLI (seatwait(), lib/control.sh: its live record names the CLI, so a filed line before it does not spare it), has begun neither (it files its follow-ups only once it has landed), and ends (bug #1076:
# left, it landed after the stop once the run ended), unless it has filed slices: then it is left to finish, and the stopped loop's turn lets it go from its wait for room
# (capfree(), lib/cardland.sh, in turncount()). Each card that ends has its processes killed here, all of them (the card, its session or review, the timeout around it), and prints its card id.
halt() { # <pid> <card> lines
  local p c
  while read -r p c; do
    [ -n "$p" ] && kill -0 "$p" 2>/dev/null || continue
    stdb ask card "$c" 2>/dev/null | jq -es --arg c "$c" --argjson s "$(jq -e '.cli | strings' "$CARDS/$c.live" >/dev/null 2>&1 && echo true || echo false)" "$STEPLINE"'map(select(.card == $c and stepline)) | ((last | .step == "start" and (.waitFor | IN("release", "turn", "cap"))) or $s) as $w
      | ($w | not) and (any(.step | IN("filed", "landed", "closed", "blocked")) or (last | .step == "start" and (.of | IN("file", "land"))))
      or any(.[]; (.split, .grown) | objects | (.filed, .cards) | type == "array" and length > 0)' >/dev/null 2>&1 && continue
    kill -TERM $(tree "$p") 2>/dev/null; echo "$p $c"
  done
}
onlyreport() { # what a run limited by --only will not build by itself, said at its start
  local issues q w # q goes to jq as a file: as an argument it is over the kernel limit with a few hundred open issues
  if w=$(ghwait); then
    echo "conveyor: $w; the dependencies of the listed issues are not checked" >&2; return 0
  fi
  issues=$(openissues "$FIELDS") && q=$(upnext "$issues" '' all) \
    || { echo "conveyor: the open issues could not be read: the dependencies of the listed issues are not checked" >&2; return 0; }
  jq -r --argjson only "$ONLY" --slurpfile qs <(printf '%s\n' "$q") --slurpfile cards <(recs) "$DEPS"'$qs[0] as $q |
    map(.number) as $open | (cycles($cards) | add // []) as $cyc | ($q | INDEX(.number)) as $in | ($cards | map(.issue)) as $taken
    | ($only[] | select(IN($open[]) | not) | "conveyor: #\(.) is not open: nothing to build"),
      (.[] | select(.number | IN($only[])) | .number as $n | $in[$n | tostring] as $e
        | ([needs[] | select(IN($open[]) and (IN($only[]) | not)) | "#\(.)"] + [farneeds[] as $r | select(.far[$r].open != false) | $r]) as $out
        | (select($out != []) | "conveyor: #\($n) depends on \($out | join(", ")), outside this run: it waits until \(if ($out | length) == 1 then "that issue closes" else "those close" end)"),
          (select($n | IN($cyc[])) | "conveyor: #\($n) is in a dependency cycle: it will not be picked"),
          (select($n | IN($taken[]) | not) | if (.parts // []) != [] then "conveyor: #\($n) is a parent: it is not built, " + ([.parts[] | select(.open) | .ref]
              | if . == [] then "and its parts are all closed: the loop closes it at its next turn" else "its open parts \(join(", ")) are built in its place, and it closes when each is closed or landed" end)
            elif $e == null then "conveyor: #\($n) is kept off the belt by a label: it will not be picked"
            elif $e.hold then "conveyor: #\($n) is held: the run waits until it is released"
            elif $e.rule != null then "conveyor: #\($n) is excluded by the rule \($e.rule): it will not be picked" else empty end))' <<<"$issues"
}
tree() { local k; echo "$1"; for k in $(pgrep -P "$1"); do tree "$k"; done; } # <pid>: it and every process under it
# <pid>: it and every process under it, each stopped before the processes under it are looked for, so none can start
# another unseen; KILL then ends them all, and none of them runs a handler that starts one more.
freeze() { local k; kill -STOP "$1" 2>/dev/null; echo "$1"; for k in $(pgrep -P "$1"); do freeze "$k"; done; }
# (stale(), samecode() and noengine(), the loop's look at whether its code is stale, are in lib/install.sh, beside enginepin().)
# <command...>, run under the card records' lock unless this process is stale: then "stale" (a landing takes the lock, so no
# pick follows one that moved the pin), but not in a release run (relunder()): it goes on, and a "stale" skips turnwait(). Nor in a `serve` that picks on until its restart on the new code (due, turnopen() and turncount(); the restart itself waits for new): the card it picks carries on on the code it started with and the new loop adopts it (turnrestart()), so free slots do not stay empty while the push ends (#1945).
fresh() { if stale && ! relunder && [ -z "${due:-}" ]; then echo stale; else "$@"; fi; }
# The pack's names, at every turn of the loop (run()), in run()'s own variables: one that does not read sets nopack to
# why, which holds the turn's push and pick. Why is said when it changes (told), never at every turn: a loop held for
# hours has said it once.
packturn() {
  nopack=''; names 2>/dev/null || { nopack=$(names 2>&1) || :; nopack=${nopack:-conveyor pack: $PACK could not be read}; }
  [ "$nopack" = "$told" ] || { told=$nopack; [ -z "$nopack" ] || printf '%s\n' "$nopack" >&2; }
}
# <conveyor.sh>: true when that script has the machine's Conveyor (its machine command, and room() under it). A pin older
# than that would start cards past the machine's cap, pause and room: no loop restarts on it, and install-service
# refuses it. The command is its line of the command table (`cmd machine `), or in a commit from before the table, its
# arm of the dispatch case (`  machine) `).
machined() { grep -qE '^(cmd machine |  machine\) )' "$1" 2>/dev/null; }
# The issues, as a JSON list, of the cards a card on the belt waits on now (its live record's waits, at settle()) that
# `retry` gave back: their lines are out of the card records. Nothing when there are none. The loop picks one of them
# first, even with every slot taken: the cap counts every card that waits on it, and with the belt full of such cards
# it would never be picked. A card that waited once and went on starts nothing past the cap.
# A run with --only takes only the listed ones.
# How many of the loop's cards in progress only wait now: alive, with <worktree>.idle standing. A card stands it while
# it sleeps out a wait on a same-file card (settle()), or for main to change on a
# red main (mainred.sh mainwait()), or for the machine hold to go (mainred.sh holdwait()), or for its seat's CLI to come back (seatwait()); never while it runs its checks or tests. The machine's count (room()) leaves
# them out; the cap on the loop's cards counts them.
idle() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c n=0
  while read -r p c; do [ -n "$c" ] && [ -e "$CARDS/$c.idle" ] && kill -0 "$p" 2>/dev/null && n=$((n + 1)); done <<<"$1"
  echo "$n"
}
# The mark of a card that runs no builder session now: <worktree>.nocap, holding the step, from the start of its
# review (with the judge), test or land step (began(), lib/card.sh) to the start of its next build, fix, rebase or file
# step. Only a card in its land step, not waiting on another card or on main, is left out of the loop's count against
# the cap (offcap()): every other card on the belt counts; one that files its follow-ups after its landing (landfile()) is in its land step.
# A card that wakes from a wait at its claim (settle(), lib/claim.sh) to run its lint, checks or tests takes the mark
# away until its next step begins: those run before the landing. So does a card in its landing turn while its checks
# run on main (landturn(), lib/claim.sh), until they pass; they start once it has room (capask(), lib/cardland.sh).
# A card whose mark becomes land frees its place under the cap, so the mark, once written, wakes the loop (wakeloop(),
# lib/control.sh) to fill it: once, not again while the mark stays land. Bug: the loop slept on to its turn's timer.
capmark() { # <card> <the step it begins>
  local o=''
  case $2 in
    land) read -r o 2> /dev/null < "$CARDS/$1.nocap" || :; printf '%s\n' land > "$CARDS/$1.nocap" && { [ "$o" = land ] || wakeloop; } ;;
    review|test) printf '%s\n' "$2" > "$CARDS/$1.nocap" ;;
    *) rm -f "$CARDS/$1.nocap" ;;
  esac
}
# How many of the loop's cards in progress run no builder session: alive, with <worktree>.nocap standing (capmark()).
# Prints "<those in their land step, not waiting> <those that wait (<worktree>.idle)> <in their review step, not
# waiting> <in their test step, not waiting>".
offcap() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c s n=0 w=0 r=0 t=0
  while read -r p c; do
    [ -n "$c" ] && kill -0 "$p" 2>/dev/null || continue
    read -r s 2>/dev/null < "$CARDS/$c.nocap" || continue
    if [ -e "$CARDS/$c.idle" ]; then w=$((w + 1)); else
      case $s in land) n=$((n + 1)) ;; review) r=$((r + 1)) ;; test) t=$((t + 1)) ;; esac
    fi
  done <<<"$1"
  echo "$n $w $r $t"
}
# The loop's cards that wait for their seat's CLI (seatwait(), lib/control.sh: alive, <worktree>.idle standing, their
# live record's cli naming it) whose step starts again in this turn: each once the CLI is on PATH and the host's
# report, read fresh, lists it. Each has its idle mark taken away here and the card starts its step.
cliwake() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c a h=''
  while read -r p c; do
    [ -n "$c" ] && [ -e "$CARDS/$c.idle" ] && kill -0 "$p" 2>/dev/null && a=$(jq -r '.cli | strings' "$CARDS/$c.live" 2>/dev/null) \
      && [ -n "$a" ] && command -v "$a" >/dev/null || continue
    [ -n "$h" ] || h=$(hostclis fresh) || h=''
    jq -e --arg a "$a" 'has($a)' <<<"${h:-null}" >/dev/null 2>&1 || continue
    rm -f "$CARDS/$c.idle"
  done <<<"$1"
}
urgent() {
  live | jq -c --slurpfile s <(turncards) --argjson only "${ONLY:-null}" '[$s[] | select(.step == "picked") | .card] as $on
    | [$s[] | select(.step | IN("landed", "closed", "blocked")) | .card] as $ended
    | [to_entries[] | select((.key | IN($on[])) and (.key | IN($ended[]) | not)) | .value.waits.on // empty
      | select(IN($on[]) | not) | capture("-(?<n>[0-9]+)$").n | tonumber | select($only == null or IN($only[]))] | unique | select(. != [])' 2>/dev/null
}
# A red main commit whose fix card is not picked yet, or was given back by `retry` (mainred.sh redpick(); not one with lines in the ended list, cardall():
# it ended and was archived, and named first, redpick() picked nothing for good, #1813): prints its commit; nothing when there is none, when a main-red fix
# card of the loop's own in progress does not wait for main, or with --only. While each such card waits for main (mainwait(): live mainWait), only an entry
# holding a case one waits on (issue 1688: a waiting fix card holds back no fix but the one that ends its wait). With the cap reached, the loop picks the fix card
# of that commit (redpick(): REDONLY) in one slot beyond it (issue 612): with every slot held by cards that wait for that fix, nothing would move. One at a time, but for one that ends such a wait; its slot ends with it. The machine's cap applies.
# Below the cap, the turn's picks take that commit's card too (REDONLY, turnpick()), not the oldest entry's: a free slot given to a fix that ends no wait left the one that does to wait for a slot (self-heals entry hec2744eafce5).
redfix() { # <the loop's own cards in progress, card ids one a line>
  local c e s k; [ -z "${ONLY:-}" ] && [ -s "$MAINRED" ] || return 0
  c=$(jq -r --slurpfile s <(turncards) --slurpfile lv <(live) --argjson own "$(jq -Rsc '[splits("\n") | select(. != "")]' <<<"$1")" '[.reds[]?.card | strings] as $fix
    | [$own[] | select(IN($fix[]))] as $mine | select(all($mine[]; $lv[0][.].mainWait? != null)) | [$mine[] | $lv[0][.].mainWait.cases[]?] as $wc | [$s[].card] as $taken
    | .reds[]? | select(.card == null or (.card | IN($taken[]) | not)) | select($mine == [] or any(.cases[]?; .case | IN($wc[]))) | [.sha, .card // ""] | @tsv' "$MAINRED" 2>/dev/null) && [ -n "$c" ] || return 0
  e=$(endedrecs | grep -oF -f <(cut -f 2 <<<"$c" | sed -n 's/^\(..*\)$/{"card":"\1",/p')) || e='' # those cards' lines of the ended list, read once: each begins with its card
  while IFS=$'\t' read -r s k; do { [ -n "$k" ] && grep -qF -- "{\"card\":\"$k\"," <<<"$e"; } || { echo "$s"; return 0; }; done <<<"$c"; }
. "$HERE/lib/speedretry.sh" || return 1 # speedretry(): retries cards blocked by an older speed check at loop start
# The cards with an open record whose process is gone, at the loop's start and at each look: the machine or the loop
# stopped under them (a power cut, a reboot, a loop killed with its cards), and nothing would ever close them. Only a
# card whose worktree line or split check's start line (stuckcard()) names its process (pid, start) counts, none of the
# loop's own (given, one a line): one with neither is still starting. One whose process runs is never touched.
# Each is blocked as a card that stops is (block()): its worktree's change, staged, unstaged and untracked, kept as a
# patch. One stopped in its test run keeps what that run had passed, as a run cut short does (testlist.sh rerunlist()), and the commit it passed on (testlist.sh keptadd(), read with the run's own list), beside the
# patch: its next card's run goes on from there (card()); so does a list an earlier run of it left. Then its issue is
# given back as `retry` gives it, with no one asked, so it is picked again from its kept work, or from the start when
# its worktree was gone too. A card of issue 0 (a review follow-up, a branch, a land-branch: no issue to pick again) is given back by its card id, as `retry <card>` gives it (#2644: a stop of the machine's service left each one blocked, its work lost to the belt); one `machine-restart --now` stopped (restartnowcards(), lib/machine.sh) is named so, and its entry goes once open no more (restartnowdrop()); one a stopped look blocked but did not give back is given back by the next (restartnowback()).
# One whose change could not be kept stays blocked, its worktree where it is, and so does one whose split line filed slices (splitcheck(), lib/slices.sh): its issue is held as their umbrella, before its blocked line (a later revive() skips a blocked card), and never given back (`retry` moves the split line that umbrellas() closes it by). Bugs: held after that line, a stop between left it unheld; given back unheld, it was built whole beside its slices; given back held, it stayed open after they landed.
GONE='its process was gone: the machine or the loop stopped'
# The card records' open cards (no landed, closed or blocked line), each as its lines (opencards), and of a card's lines the
# last that names its process, pid and start (procline: its worktree line or its split check's start line), or none:
# read by revive() and cardsother().
CARDPROCJQ='def opencards: group_by(.card)[] | select(all(.step | IN("landed", "closed", "blocked") | not));
def procline: map(select((.step == "worktree" or (.step == "start" and .of == "split")) and (.pid | type) == "number" and (.started | type) == "string")) | last | select(.);'
. "$HERE/lib/gonewt.sh" || return 1 # gonewt(): the worktree of a card whose process is gone, made ready for block() to keep
revive() { # <the loop's own cards, one a line>
  local c n p t step split x hd wt sp st back; shotbasesweep; back=$(restartnowcards); restartnowback "$back" # shotbasesweep(), lib/push.sh: a Before capture's checkout its killed block left; the cards of this project that machine-restart --now stopped; those a stopped look blocked, given back
  while IFS=$'\t' read -r c n p t step split; do
    [ -n "$c" ] && ! grep -qxF "$c" <<<"$1" && ! p_alive "$p" "$t" || continue
    # A card a live `shut` is ending (its mark, shutopen()) is shut's: given back here, the issue the owner shut would
    # be picked again. Read before the read below: shut takes its mark away only once its blocked line is written.
    ! { read -r sp st < "$CARDS/$c.shut" && p_alive "$sp" "$st"; } 2>/dev/null || continue
    # Read again now its process is gone: a card writes its closing line before its process ends, so one that closed
    # since the read above (another process's: a land-branch) is closed, not gone.
    [ "$(stdb ask ended "$c" 2>/dev/null)" != true ] || continue
    wt=$CARDS/$c
    gonewt "$c" "$wt" "$step" || continue
    hd=''; [ "$split" != true ] || { x=$(CONVEYOR_HOLDBY=split CTLSYNC=1 locked control hold "$n" 2>&1 >/dev/null) && hd=held || hd=unheld; } # a split's umbrella, on disk (CTLSYNC), its released entry kept (CONVEYOR_HOLDBY=split, control()): above
    ( block "$c" "$n" "$wt" "$GONE" ) || continue # blocked meanwhile by another process (block() leaves it): that one gives it back
    if [ -d "$wt" ] || { [ "$n" = 0 ] && [ -n "$hd" ]; }; then
      echo "conveyor: card $c had an open record and its process was gone; it is blocked$([ "$n" = 0 ] || echo ", its change left in its worktree: \`retry $n\` takes issue #$n again")"
    elif [ "$hd" = held ]; then echo "conveyor: card $c had an open record and its process was gone after it split issue #$n; it is blocked, and #$n stays held as the umbrella of the slices that card filed: Conveyor closes it once each of them lands or is done on main; a slice with no GitHub issue also ends when you shut its current card, unless it was cut from a grown slice"
    elif [ -n "$hd" ]; then echo "conveyor: card $c had an open record and its process was gone after it split issue #$n; it is blocked, and #$n could not be held (${x:0:300}). Hold it with \`conveyor.sh control hold $n\`, and do not retry it: given back, it would be built whole beside its slices. Held, Conveyor closes it once each of them lands or is done on main; a slice with no GitHub issue also ends when you shut its current card, unless it was cut from a grown slice"
    # Given back only once `retry` did it: a retry that failed (its error says why) leaves the card blocked.
    elif [ "$n" = 0 ]; then x="conveyor: card $c had an open record and its process was gone$(! grep -qxF "$c" <<<"$back" || echo ': machine-restart --now stopped it'); it is blocked, its work kept"
      if locked retry "$c"; then echo "$x, and it is given back"; else echo "$x; it was not given back: \`retry $c\` gives it back"; fi
    elif locked retry "$n"; then echo "conveyor: card $c had an open record and its process was gone; it is blocked, its work kept, and issue #$n is given back"
    else echo "conveyor: card $c had an open record and its process was gone; it is blocked, its work kept; issue #$n was not given back: \`retry $n\` takes it again"; fi
    stdbkeeps
  done < <(jq -rs "$CARDPROCJQ"'[opencards
      | (last | if .step == "start" then .of else .step end) as $s | any(.[]; .step == "split" and (.split.filed // false) != false) as $split
      | procline | [.card, .issue, .pid, .started, $s, $split] | @tsv] | .[]' < <(turncards) 2>/dev/null); restartnowdrop "$back"; revivefiling "$1" # one gone while it filed (lib/gonewt.sh)
}
# A card of the loop: card() in a process of its own, under this one, which writes that process's exit status to
# <cards>/<card>.exit when it ends (128 + N when signal N killed it), so the loop can say why a card that wrote no
# closing line ended (cardgone()). LOOPCARD marks it as the loop's: a step whose seat's CLI stays gone waits for the
# loop to start it again (seatwait(), cliwake()). CONVEYOR_CARDRUN marks what it starts, for retry and shut (leftin()). Its end wakes the loop (wakeloop(), lib/control.sh): a loop that adopted the card (run()) has no job of it to wait on, and with no wake its slot stayed taken until the turn's timer ended. CARDNEW, when set: the commit whose copy it loads before card() (cardon(), copyon(), cardload(): lib/install.sh).
cardrun() { # <card> <issue> <picks the loop has left: below 0 for no limit, which marks the card LOOPFIX (redhere(): only that loop is sure to start the main-red fix card)>
  # shellcheck disable=SC2034 # LOOPCARD is read by seatwait() in lib/control.sh, LOOPFIX by redhere() in lib/mainred.sh
  ( LOOPCARD=1; [ "${3:--1}" -ge 0 ] || LOOPFIX=1; export CONVEYOR_CARDRUN=$1; [ -z "${CARDNEW:-}" ] || cardload "$CARDNEW" "$1" || { echo "conveyor: card $1: its copy of commit $CARDNEW did not load; the card ends before its first step" >&2; exit 1; }; card "$1" "$2" ); echo $? > "$CARDS/$1.exit"; wakeloop
}
# The Conveyor commit a card of the loop runs now: the one its last switch to new code named on its start line
# (began(), lib/card.sh), else the one it started on (took, or ranon: run()).
cardcode() { # <card> <the commit it started on>
  local t
  t=$(stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(select(.card == $c and .step == "start" and .engine)) | last | .engine // empty' 2>/dev/null) \
    && [ -n "$t" ] && echo "$t" || echo "$2"
}
# A card's last step: its last record line's (the step a start line opens).
cardstep() { # <card>
  stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(select(.card == $c)) | last | if .step == "start" then .of else .step end | strings' 2>/dev/null
}
# Why a card of the loop ended with no closing line, for its blocked line and its error output: its last step
# (cardstep()), its last action in that step (<worktree>.live, when it is of that step) and its exit status or the
# signal that killed it (<cards>/<card>.exit, cardrun()). A card that an older loop started has no exit status.
cardgone() { # <card> <its last step>
  local s=$2 a='' rc why
  [ -z "$s" ] || a=$(jq -r --arg s "$s" 'select(.step == $s) | .action | strings' "$CARDS/$1.live" 2>/dev/null)
  why="its process ended without a result${s:+ in its $s step}${a:+ (last action: ${a:0:300})}"
  read -r rc 2>/dev/null < "$CARDS/$1.exit" || rc=''
  if [[ ! $rc =~ ^[0-9]{1,3}$ ]]; then echo "$why; its exit status is not known"
  elif [ "$rc" -gt 128 ] && a=$(kill -l $((rc - 128)) 2>/dev/null); then echo "$why; signal $a killed it (exit status $rc)"
  else echo "$why; it exited with status $rc"; fi
}
# A card stuck in flight (#466): open, its worktree line (or, before it, its split check's start line, lib/slices.sh)
# naming its process (pid and start), and either that process gone, or alive with no process of its step for a stall's
# time (below). Its step is the one its last start line begins, else the one after its last line, read past the start
# line of a fit or a lint run (stepline, lib/records.sh), which begins no step of the engine's. A step's process (a session, a review, a test run, a wait at the claim or for the machine or the model API,
# a bug card's run on main's code, the run on main of its failing cases, the repair lane's run: $CARDS/mainrun/<card>
# .unfixed.live, .live, .repair.live) keeps a live record while it runs, and watch() ends one that makes no progress for
# STUCK seconds; the step then waits REVIEW_PAUSE and runs once more, writing nothing meanwhile. So a card in its build,
# review, fix or test step with no live record, and with no new line and no write to its files for over STUCK and
# REVIEW_PAUSE on both wall and awake clocks, has no process of that step. Prints "<pid>
# <step> gone" or "<pid> <step> stuck"; fails otherwise. With `turn` it reads the records the loop's turn kept
# (turncards()), which can lack the newest line: only a reading from the store (fresh) ends a card. Outside the turn
# (`retry`, `shut`), a process that a signal stopped (ps state T: `kill -STOP`, Ctrl-Z) does no work, so it prints
# "<pid> <step> stopped"; the loop never leaves one stopped (freeze() kills it). With `any` (`shut`), a card whose
# process runs prints "<pid> <step> running" too.
stuckcard() { # <card> [turn | any | retry] [fresh: with turn, the card's records are asked of the store]
  local c=$1 p t s at m f path anchor=$CARDS/$1.awake last seen now
  IFS=$'\t' read -r p t s at < <(if [ "${2:-}" = turn ] && [ -z "${3:-}" ]; then turncards; else stdb ask card "$c"; fi 2>/dev/null | jq -rs --arg c "$c" "$STEPLINE$PIDLINE"'map(select(.card == $c and .step != "push" and stepline)) as $l
    | ($l | pidline) as $w | ($l | last) as $z
    | select($w != null and all($l[]; .step | IN("landed", "closed", "blocked", "pushed") | not))
    | [$w.pid, $w.started, (if $z.step == "start" then $z.of elif $z.step | IN("build", "fix", "rebase") then "review" elif $z.step == "brief" then "build"
        elif $z.step == "review" then (if $z.result == "GO" then "test" else "fix" end) elif $z.step == "test" then (if $z.result == "fail" then "fix" else "land" end)
        else $z.step end), ($z.time | fromdate? // 0)] | @tsv' 2>/dev/null) && [ -n "$p" ] || return 1
  p_alive "$p" "$t" || { echo "$p $s gone"; return 0; }
  [ "${2:-}" = turn ] || [[ $(ps -o stat= -p "$p" 2>/dev/null) != *T* ]] || { echo "$p $s stopped"; return 0; }
  [ "${2:-}" != any ] || { echo "$p $s running"; return 0; }
  [[ $s =~ ^(build|review|fix|test)$ ]] || return 1
  m=$at
  while read -r f path; do
    [[ $path != "$anchor" && $f =~ ^[0-9]+$ ]] && [ "$f" -gt "$m" ] && m=$f
  done < <(p_mtimes "$CARDS/$c" "$CARDS/$c".* "$CARDS/mainrun/$c".* 2>/dev/null)
  now=$(p_awake)
  if [[ -e $CARDS/$c.live || -e $CARDS/mainrun/$c.live || -e $CARDS/mainrun/$c.unfixed.live || -e $CARDS/mainrun/$c.repair.live ]]; then
    echo "$m $now" > "$anchor"
    return 1
  elif [[ ${2:-} == retry && ! -e $anchor ]]; then
    # Only an explicit retry can count time before the first check, at most this boot's awake time.
    seen=$((now - (EPOCHSECONDS - m)))
    (( seen >= 0 )) || seen=0
    echo "$m $seen" > "$anchor" || return 1
  elif ! read -r last seen 2>/dev/null < "$anchor" || [[ ! $last =~ ^[0-9]+$ || ! $seen =~ ^[0-9]+$ ]] ||
    (( m > last || now < seen )); then
    echo "$m $now" > "$anchor"
    return 1
  fi
  (( EPOCHSECONDS - m > STUCK + REVIEW_PAUSE && now - seen > STUCK + REVIEW_PAUSE )) || return 1
  if [ "${2:-}" = turn ] && [ -z "${3:-}" ]; then stuckcard "$c" turn fresh; else echo "$p $s stuck"; fi
}
# The reason a card stuck in flight is blocked with: <step> <gone | stopped | stuck>, as stuckcard() prints them.
stuckwhy() { # <step> <gone | stopped | stuck>
  if [ "$2" = gone ]; then echo "$GONE"; elif [ "$2" = stopped ]; then echo "$1: its process was stopped by a signal, so the engine ended the card"; else echo "$1: no process of this step ran for $((STUCK + REVIEW_PAUSE))s (the pack's stuck and reviewPause), so the engine stopped the card"; fi
}
# The processes a card started that still work in its folders (as busy.sh finds them: <cards>/<card>, under it, beside
# it as <card>.rv, mainrun/<card>.unfixed or .repair) and carry its mark (CONVEYOR_CARDRUN: cardrun(), landbranch()
# in lib/lane.sh). An operator's shell in those folders has none and is never ended; nor is one this process runs under.
leftin() { # <card>
  local c p d up=' ' q=$BASHPID
  c=$(cd "$CARDS" 2>/dev/null && pwd -P) || return 0
  up+=$(LC_ALL=C ps -A -o pid= -o ppid= 2>/dev/null | awk -v q="$q" '{ pp[$1] = $2 } END { while (q > 1 && (q in pp) && n++ < 10000) { printf "%s ", q; q = pp[q] } }') # one ps: one a level cost the end of each try session.sh runs about 0.6 s, 20 levels deep
  p_cwds | while IFS=$'\t' read -r p d; do
    d=${d% (deleted)}; [[ $up != *" $p "* ]] && [[ $d == "$c/$1" || $d == "$c/$1"[/.]* || $d == "$c/mainrun/$1" || $d == "$c/mainrun/$1"[/.]* ]] && [ "$(p_env "$p" CONVEYOR_CARDRUN)" = "$1" ] && echo "$p"
  done; return 0
}
# Ends a card stuck in flight (stuckcard()) as a block ends a card: a process that is still alive is stopped with
# every process under it, then all are killed, so none writes a line after; then the card is blocked with <reason>,
# its work kept (gonewt(), block()). Fails, leaving the card open, when its change cannot be put back (gonewt()).
# When its process is gone, what it started that still works in its folders (leftin()) is ended so, before block()
# takes the worktree away, as the loop ends what it kept of a card of its own (turnended()).
# The wait for the killed processes to leave ends after ENDWAIT s: each one still there is named on stderr, and the
# card is ended all the same. A git command in its worktree that does not end (gonewt(): GONEHUNG) leaves the card
# blocked with its work in the worktree, no patch kept (block()'s BLOCKLEAVE), and the reason says which git command.
# Bug: a process that never left the kill, or such a git call, kept `shut` waiting for good.
# ENDELSE: set to 1 when another process closed or blocked the card meanwhile (it still returns 0), else empty: the
# loop then says nothing of a block it did not make (turnended()). Bug: it said the card was blocked and that `retry`
# takes its issue again, after `retry` had given the issue back already.
ENDWAIT=30
endcard() { # <card> <issue> <pid, or "" when its process is gone> <its step> <reason>
  local k p s d=$((EPOCHSECONDS + ENDWAIT))
  ENDELSE=''
  k=$(if [ -n "$3" ]; then freeze "$3"; else for p in $(leftin "$1"); do freeze "$p"; done; fi)
  [ -z "$3" ] || waitend "$1" cap || :; [ -z "$k" ] || kill -KILL $k 2>/dev/null # a wait for room (caphold()) ends at the kill, not when block() writes the line
  for p in $k; do while s=$(ps -o stat= -p "$p" 2>/dev/null) && [ -n "$s" ] && [[ $s != *Z* ]]; do
    [ "$EPOCHSECONDS" -lt "$d" ] || { echo "conveyor: card $1: process $p was still there $ENDWAIT s after it was killed; the card is ended all the same" >&2; break; }
    sleep 0.1; done; done
  # Closed meanwhile (a card writes its closing line before its process ends): closed, not stuck.
  [ "$(stdb ask ended "$1" 2>/dev/null)" != true ] || { ENDELSE=1; return 0; }
  gonewt "$1" "$CARDS/$1" "$4" || [ -n "$GONEHUNG" ] || return 1
  if [ -n "$GONEHUNG" ]; then
    ( BLOCKLEAVE=1 block "$1" "$2" "$CARDS/$1" "$5; git $GONEHUNG in its worktree did not end in $WTGITWAIT s, so its work stays in the worktree" )
  else ( block "$1" "$2" "$CARDS/$1" "$5" ); fi || { [ $? = 2 ] && ENDELSE=1; } # 2: blocked meanwhile by another process (block()): ended, as one closed meanwhile is
}
# `retry <issue>` (#466): each open card of the issue stuck in flight, or whose process a signal stopped
# (stuckcard()), is ended first, as the loop ends one (endcard()), outside the records' lock, which block() takes.
# retry then takes the issue as it takes a blocked card's; a card with a step running, or not yet started, is left,
# and retry refuses it, naming `shut`. With a <check> command (`retry --usd`'s usdcheck(), commands/retry.sh), the
# check runs once each stuck card's process can write nothing more (gone, stopped by a signal, or stopped here by
# freezecard()), before any card is ended: when it fails, the processes stopped here go on, no card is ended, and
# unstick fails. Bug: the raise was checked only before unstick(), so a worker that wrote its spend to <card>.spent
# after that check and then died was blocked with it, and the check under the lock refused the raise.
unstick() { # <issue> [<check command...>]
  local c p s how w k='' l=''
  [ -n "${NAMED:-}" ] || names || return 1
  for c in $(stdb ask issue cards "$1" 2>/dev/null | jq -r '.card' 2>/dev/null | sort -u); do
    read -r p s how < <(stuckcard "$c" retry) || continue
    [ $# -lt 2 ] || [ "$how" != stuck ] || k+=" $(freezecard "$p")"
    l+="$c $p $s $how"$'\n'
  done
  [ -n "$l" ] || return 0
  if [ $# -ge 2 ] && ! "${@:2}"; then [ -z "${k// /}" ] || kill -CONT $k 2>/dev/null; return 1; fi
  while read -r c p s how; do
    [ -n "$c" ] || continue
    [ "$how" != gone ] || p=''
    case $how in gone) w="its process gone" ;; stopped) w="its process stopped" ;; *) w="no process of its $s step for $((STUCK + REVIEW_PAUSE))s" ;; esac
    endcard "$c" "$1" "$p" "$s" "$(stuckwhy "$s" "$how")" && echo "conveyor: card $c was open with $w; it is blocked, its work kept"
  done <<<"$l"; return 0 # a card endcard() left open is refused by retry() under the lock, naming why
}
# <pid>: freeze() of a card's process, all of them printed, but a database call of it (pylib.state; state.py on an
# older engine) is let finish: it starts no other, and stopped, it would hold the database's write transaction, so the
# reads that follow would wait for it until they time out.
freezecard() {
  local k q
  k=$(freeze "$1")
  for q in $k; do case $(ps -o args= -p "$q" 2>/dev/null) in *pylib.state*|*/state.py*) kill -CONT "$q" 2>/dev/null ;; esac; done
  echo "$k"
}
# `shut <issue | card id>` (#1030): each open card named, every one of the issue's or the one card, is ended as
# endcard() ends a card stuck in flight, whatever its step and whether its process runs, outside the records' lock,
# and blocked with OWNSHUT, its work kept; shut() then closes it. A card in its land step is left as it is (shutends()): its change may be going onto main (but one whose landing failed and that waits for room under the cap, caphold() in lib/cardland.sh, is ended: no landing of it is under way, and it has filed no follow-ups, as it files them once it has landed; its waitFor is cap then). So is one that has begun filing issues (its last start line is of file: the slices of a split, lib/slices.sh), as halt() leaves it: ended there, it would leave some of them open on GitHub, or a split's umbrella not held.
# A card that has filed them and begun its next step (a grown split's fix, growcheck()) is ended as any other. Bug: shut ended a card while it filed the slices of a split, before splitwithdraw() could close the slices it had filed. The card's processes are stopped
# (freeze()) before its step is read, so a card that runs writes no line between that read and its end; one left is
# started again (unless a signal had stopped it before). A database call of the card's (pylib.state; state.py on an older engine) is let finish: it
# starts no other, and stopped, it would hold the database's write transaction, so the reads here would wait for it
# until they time out. Bug (issue 1385): shut read the step, the card then began filing, and shut ended it with a slice
# filed. Prints a line for each card it ended; a card left in its land or filing step is said on stderr, as is one whose records cannot be read. Fails (1), the others ended, when endcard() could not end one: gonewt() left it open, saying so on stdout, among the lines of the cards ended.
shutopen() { # <issue | card id>
  local c n p s t how k rc=0
  [ -n "${NAMED:-}" ] || names || return 1
  if [[ $1 =~ ^[0-9]+$ ]]; then c=$(stdb ask issue cards "$1" 2>/dev/null | jq -r '.card' 2>/dev/null | sort -u)
  else c=$1; fi
  for c in $c; do
    read -r p s how < <(stuckcard "$c" any) || continue
    k=''; [ "$how" = gone ] || k=$(freezecard "$p")
    # A card the loop blocked meanwhile has no step now: it is ended as before (endcard() reads it closed), shut's own.
    ! read -r _ t _ < <(stuckcard "$c" any) || s=$t
    n=$(shutends "$c" "$s") || s=''
    [ -n "$s" ] || { [ "$how" != running ] || [ -z "$k" ] || kill -CONT $k 2>/dev/null; continue; }
    [ "$how" != gone ] || p=''
    { printf '%s %s\n' "$$" "$(p_started $$)" > "$CARDS/$c.shut"; } 2>/dev/null # shut's from before the kill till blocked: revive() leaves it
    if endcard "$c" "$n" "$p" "$s" "$OWNSHUT"; then echo "conveyor: card $c was open in its $s step ($([ "$how" = gone ] && echo "its process gone" || echo "its process $how, now ended")); it is blocked, its work kept"; else rc=1; fi
    rm -f "$CARDS/$c.shut"
  done; return $rc
}
# shutopen()'s check (above) of an open card in that step (stuckcard()'s): prints its issue when shut ends it; else fails, saying why on stderr. The Board shows Stop, keep work and Start over only then (actsnap(), lib/snapshot.sh).
shutends() { # <card id> <step>
  local n q w; read -r n q w < <(stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(select(.card == $c)) | "\(first | .issue) \(map(select(.step == "start")) | last | .of // "none") \(last | if .step == "start" then .waitFor // "none" else "none" end)"' 2>/dev/null)
  if [[ ! $n =~ ^[0-9]+$ ]]; then echo "conveyor: card $1: its records could not be read; it is left as it is" >&2; return 1
  elif [ "$2" = land ] && [ "$w" != cap ]; then echo "conveyor: card $1 is in its land step; it is left to land" >&2; return 1
  elif [ "$q" = file ]; then echo "conveyor: card $1 has begun filing its follow-ups or the slices of its issue; it is left to finish" >&2; return 1; fi; echo "$n"
}
# run()'s cards in progress (running), set in run()'s own variables: the cards it holds (mine) whose job still runs, and the cards it took over (took) whose process is still alive (not gone or zombie).
# Any other job (the push, the heal passes, the timer, a job no name holds) is no card: a push leaves its builder slot free, and a `run` with no card
# left may end (runends()). runcards: the card ids it counts, one a line, from the same read of the jobs: one whose job ended, not yet reaped, is not counted.
cardsrun() {
  local p s; p_jobs; runcards=''; running=0
  for p in "${!mine[@]}"; do
    { { [[ -v took[$p] ]] && s=$(ps -o stat= -p "$p" 2>/dev/null) && [ -n "$s" ] && [[ $s != *Z* ]]; } || grep -qxF -- "$p" <<<"$P_JOBS"; } \
      && { runcards+=${mine[$p]%% *}$'\n'; running=$((running + 1)); }
  done
}
# How many open cards of the project that are not the loop's own run in a process of their own, alive: a `land-branch`
# card runs in that command's process (landbranch(), lib/lane.sh). Each counts against the cap (turncount()), as the
# loop's own card does, but one in its land step and not waiting (offcap()). One counts by its worktree line, or its
# split check's start line, naming its process (pid and start), as revive() reads them (CARDPROCJQ). Bug: the loop left a
# land-branch card out of the count, and with the cap full started another card beside it. The records are read anew,
# not as the turn kept them (turncards()): the turn's pick counts again under the records' lock (pickrun(), lib/pick.sh),
# where a card that another process started since the turn's count must be seen.
# Prints the ids of the cards it counts, one a line: loop.json names them (turnsay()), so the snapshot does not count
# one again as picked since its write (recordsnow(), commands/snapshot.sh).
cardsother() { # <the loop's own cards, one a line>
  local c p t s
  while IFS=$'\t' read -r c p t; do
    [ -n "$c" ] && ! grep -qxF -- "$c" <<<"$1" && p_alive "$p" "$t" || continue
    { read -r s < "$CARDS/$c.nocap" && [ "$s" = land ] && [ ! -e "$CARDS/$c.idle" ]; } 2>/dev/null || echo "$c"
  done < <(jq -rs "$CARDPROCJQ"'[opencards | procline | [.card, .pid, .started] | @tsv] | .[]' < <(stdb ask lines cards | skipunknown) 2>/dev/null)
}
# The wait that ends a turn, in run()'s own variables: until the turn's timer, one of the loop's cards (mine), the
# push (pusher), the machine hold's look (prober, which runends() waits for), the Self-heals upkeep job (keeper, which
# runends() and a restart wait for) or the sort the pick waits for (sorter, healsonce()) ends, at once when one has ended already. The other jobs (take, relfixes, needsask, maintest, mutnext, idlemerge) never end it:
# relfixes, started every IDLE seconds, ended during each turn, so a bare `wait -n` returned at once and the loop ran
# turn after turn with no wait (issue 881). A job named that ended before is waited no more: bash keeps its status,
# and a wait on it returns at once at every turn. The prober is named only while it runs, as nothing clears it (the
# push is cleared at the turn's start, pushended(); a card leaves mine). An adopted card is no job of this shell's;
# wait passes over it. A job that has gone from the shell's job table already (a `jobs` or `wait` took it) is no longer
# found by `wait -n` in bash 5.2: the wait would go on to the timer. So the wait first looks that each of them is alive
# (kill -0), and returns at once when one is not.
# A wake (wakeloop(), lib/control.sh) ends it too: the URG trap run() sets kills the timer and sets nudged, so a wake
# that came after the turn read the control record, and before its timer started, ends the wait at once as well.
turnwait() {
  local j=() p
  [ -z "${nudged:-}" ] || { nudged=''; return 0; }
  [ -z "$pusher" ] || j+=("$pusher")
  for p in "$prober" "${sorter:-}" "${keeper:-}"; do [ -z "$p" ] || ! p_jobruns "$p" || j+=("$p"); done
  for p in "${j[@]}" "${!mine[@]}"; do kill -0 "$p" 2>/dev/null || return 0; done
  wait -n "$timer" "${j[@]}" "${!mine[@]}" 2>/dev/null; nudged=''
}
# A `run` (not a serve) may end at this turn, read in run()'s own variables: no card of its own runs or is left in mine (one
# whose job ended after turnended() is in no count until the next turn ends it), no push (pusher), machine-hold look (prober) or Self-heals upkeep job (keeper) is under way, and no pick waits.
runends() {
  [ "$running" = 0 ] && [ -z "${!mine[*]}" ] && [ -z "$serve" ] && [ -z "$pusher" ] && [ -z "$waits" ] && { [ -z "$prober" ] || ! p_jobruns "$prober"; } && ! upkeeps
}
# Sets due, in run()'s own variables: the script a `serve` restarts on once its code is stale (the pinned commit's
# install, or the checkout's own), so the loop goes on picking on its stale code until it restarts (fresh(),
# turnask(); the restart itself waits for new, turnopen()). Empty when not a `serve`, not stale, while a release run is
# under way (relwait(), lib/pick.sh), or while the pinned commit's install is not there. Set at the turn's start
# (turnopen()), and again by a pick of the turn that finds the code stale (turnpicks(), lib/pick.sh): that turn then
# picks on, as the next one would (#2565).
turndue() {
  local p
  due=''; if [ -n "$serve" ] && stale && ! relunder; then
    if [ -n "$FOLLOW" ]; then due=$HERE/conveyor.sh
    elif enginepin p 2>/dev/null && installed "$p" ro && machined "$VERSIONS/$p/conveyor/conveyor.sh"; then due=$VERSIONS/$p/conveyor/conveyor.sh; fi
  fi; return 0
}
# At turnopen(), in run()'s own variables: the blocked cards with kept work, and the held issues the nightly whole test
# filed, put to the owner as decisions, the auto pass over a new one while auto is on, and the step each answer names
# (needsjob(), lib/needsask.sh): looked at once every IDLE seconds, a job beside the cards as relfixes() is (asker). In a
# `run`, only the decisions of the questions of its own cards, keeping every card id it asked about (runseen: runasks(),
# lib/needsask.sh): a `run --only` acts on no other issue, and a card shut before the next IDLE interval still has its
# open ask-<card> decision closed at the next pass or when `run` exits (askend()).
askjob() {
  [ -z "$nopack" ] && [ $((SECONDS - atried)) -ge "$IDLE" ] && { [ -z "$asker" ] || ! p_jobruns "$asker"; } || return 0
  if [ -n "$serve" ]; then atried=$SECONDS; ( needsjob ) 8>&- < /dev/null & asker=$!
  elif [ -n "$runcards${runseen:-}" ]; then
    local cs; cs=$(printf '%s\n' "${runseen:-}" "$runcards" | sort -u | grep .) || return 0
    runseen=$cs; atried=$SECONDS; ( runasks "$cs" ) 8>&- < /dev/null & asker=$!
  fi
}
# Final ledger pass when a standalone `run` exits: waits for any in-flight askjob() and closes open ask-<card> decisions
# for cards this run tracked (runseen) that no longer wait.
askend() {
  [ -z "${serve:-}" ] && [ -n "${runseen:-}" ] || return 0
  [ -z "${asker:-}" ] || wait "$asker" 2>/dev/null || :
  runasks "$runseen" || :
}
# The parts of a turn of the loop, called in order by run(), in run()'s own variables (the only locals of their own are
# turnended()'s frozen and turnrestart()'s on): turnopen(), turnended(), turnside(), turncount(), turnrestart(),
# turnask() and turnpick(). The turn's start, in run()'s own variables: the push that ended, the script a `serve`
# restarts on (new), the pack (packturn()), the machine hold, the jobs that take a commit and see to a red release run's
# fix cards, the seats' CLIs, the push, the control record (cap, guard, pct, now and why) and the day's spend's file (dayspend).
turnopen() {
  swept=''
  stdbkeeps # the turn's readers, and the cards it starts, find the records kept until they change (lib/records.sh)
  pushended
  # The script a `serve` restarts on, once no push and no Self-heals upkeep job (keeper, turnask()) runs: the pinned
  # commit's install, or the checkout's own (its new code); no push or upkeep job starts then, as the restart would
  # wait for it (the new loop makes the push). due: that script while a push still runs too (turndue()). A loop from its checkout restarts only once this process has run RESTARTGAP seconds (lib/paths.sh; SECONDS starts again at each exec): till then it picks on, each card on the checkout's new code (cardon()), and pushes, so landings of engine code a few minutes apart make one restart, not one each.
  new=''; turndue; [ -n "$pusher" ] || upkeeps || { [ -n "$FOLLOW" ] && [ "$SECONDS" -lt "$RESTARTGAP" ]; } || new=$due
  packturn
  [ -n "$nopack" ] || { fullreap || :; relpaused || :; } # a full test or release run whose process is gone (fullreap(), lib/fulltest.sh; relpaused(), lib/pick.sh)
  # The machine hold (mainred.sh machinehold(), issue 221), at every turn: while it stands, this turn picks no card. Said when it
  # changes, as above.
  mhold=''; [ -n "$nopack" ] || mhold=$(machineheld)
  [ "$mhold" = "$htold" ] || { htold=$mhold; [ -z "$mhold" ] || echo "conveyor: $mhold" >&2; }
  # A pack that follows the plugin's main or its releases: its pushed main, or newest release, is looked at once every IDLE seconds (take(),
  # lib/install.sh), a job beside the cards, never counted as one and given no run lock; a commit it takes is restarted
  # on at a later turn unless it changes no engine code (stale()).
  if [ -n "$serve" ] && [ -z "$nopack" ] && [ $((SECONDS - ttook)) -ge "$IDLE" ] && { [ -z "$taker" ] || ! p_jobruns "$taker"; } \
    && packget plugin.follow f && [ -n "$f" ]; then
    ttook=$SECONDS; ( take ) 8>&- < /dev/null & taker=$!
  fi
  # A red release run's fix cards (relfixes(), lib/fulltest.sh): looked at once every IDLE seconds, a job beside the
  # cards as take() is; once each has landed and is in the commit release-prep tests (relhead(), lib/push.sh) and no card is open, it starts release-prep again.
  if [ -n "$serve" ] && [ -z "$nopack" ] && [ $((SECONDS - rtried)) -ge "$IDLE" ] && { [ -z "$fixer" ] || ! p_jobruns "$fixer"; }; then
    rtried=$SECONDS; ( relfixes ) 8>&- < /dev/null & fixer=$!
  fi
  askjob
  # The seats and the host's CLIs are worked out once in this shell (clis, its words dropped), so the check below,
  # the pick and the cards this turn starts find them kept (seat, hostclis, seatready).
  [ -n "$nopack" ] || clis >/dev/null 2>&1 || :
  nocli=''; [ -n "$nopack" ] || nocli=$(clis && codexready) || : # a seat whose CLI is gone, or a reviewer model family that resolves to no model id, holds this turn's pick
  pushturn # the push, when one is owed and due (lib/push.sh)
  # The control record, at every turn: the cap in force, the guard's reading (taken here, outside the lock:
  # it may go over the network), and a stop, which ends the loop's own cards in progress.
  # Read in this shell (ctlread), so the turn's subshells and the cards it starts find it kept while it stands.
  why=''; if ctlread 2>/dev/null; then ctl=$CTL_V; else ctl=''; why=$(notwhole); fi
  # A record that does not read keeps the last cap read; with none read, nothing is picked. One that names no cap
  # has the seed's.
  IFS=, read -r cap guard <<<"$(jq -r --argjson d "$CAP0" '"\(if . == null then "" else .cap // $d end),\(.guard // .guard5h // "")"' <<<"${ctl:-null}" 2>/dev/null)"
  if [ -n "$cap" ]; then base=$cap; else cap=${base:-0}; fi
  [ -z "$lim" ] || [ "$cap" -le "$lim" ] || cap=$lim
  # The guard reads the account the next card will use (a record that does not read keeps the last one read).
  local guardrow='' binding=''
  pct=''
  if [ -n "$guard" ]; then
    guardrow=$(guardread "$ctl" ask)
    pct=$guardrow
    binding=$(jq -r '"\(.window) \(.account)"' <<<"$guardrow")
  fi
  dayspend=$STATE.day; : 2>/dev/null > "$dayspend" || dayspend=''; now=$(DAYNOTE=1 DAYSPENT=$dayspend state "$ctl" "$pct") # dayspend: the file of the turn's day's spend (dayspent(), lib/records.sh: one loop a checkout, under the run lock), emptied here, so the first read of the turn, by its state or by a pick (turnpick() gives it as DAYSPENT) after a rule dayusd set since, is its only one but each pick's commit, which prices the day again under the records' lock (pick(), lib/pickplan.sh); "" for none. DAYNOTE: the daily limit's word on unpriced steps, once a turn (daywhy(), lib/records.sh); guardtell: the guard's hold, in the loop log as it starts and ends (lib/control.sh)
  guardtell "$binding" "$guardrow"
}
# The loop's own cards that ended, or stuck, since the last turn, in run()'s own variables (mine, took, kids), then the
# other open cards whose process is gone (revive()), and with the control record at stop, the loop's own cards. A card
# of the loop whose process ended with no closing line (it was killed, or its shell stopped on an error) is recorded
# blocked, so it is not left open for good and `retry` takes it. Its line and its error output (<worktree>.err, kept
# with it) say why (cardgone()): its last step and action, and its exit status or signal. One stopped mid-batch has its
# own change put back first (gonewt()), or is left open when it cannot be. Its session, review or tests outlive it (no
# longer under it, they are found from the last turn's list and by the card's mark in its folders, leftin()) and still use its worktree: they are ended, and gone,
# before block() takes the worktree away. They are stopped, all under them with them, then killed: one that ignores TERM
# never holds the loop, and none starts another on TERM that would outlive it unseen.
turnended() {
  local frozen=() # the processes of an ended card, stopped and then killed
  for p in "${!mine[@]}"; do
    # One alive with no process of its step for STUCK and REVIEW_PAUSE seconds (stuckcard(), #466) is ended and blocked, naming that
    # step, so `retry` can take it.
    if kill -0 "$p" 2>/dev/null && read -r _ gs gone < <(stuckcard "${mine[$p]% *}" turn) && [ "$gone" = stuck ]; then
      read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]' 'kids[$p]'
      gone=$(stuckwhy "$gs" stuck)
      endcard "$c" "$n" "$p" "$gs" "$gone" && [ -z "$ENDELSE" ] && echo "conveyor: card $c: $gone; it is blocked, and \`retry $n\` takes issue #$n again"
      wait "$p" 2>/dev/null; rm -f "$CARDS/$c.exit"; stdbkeeps; continue
    fi
    if kill -0 "$p" 2>/dev/null; then
      # Those of the last list still alive are kept: one killed during this look has none under it to be found.
      kids[$p]=$( { while read -r k t; do [ -n "$k" ] && p_alive "$k" "$t" && echo "$k $t"; done <<<"${kids[$p]:-}"
        for k in $(tree "$p"); do t=$(p_started "$k") && echo "$k $t"; done; } | sort -u)
      continue
    fi
    read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]'
    k=${kids[$p]:-}; unset 'kids[$p]'
    # Its closing line is looked for in the whole lines only: a last line still being written (check() says why)
    # made the whole read fail, and a card that had landed was blocked; its push is the loop's, as for any landing.
    [ "$(stdb ask ended "$c" 2>/dev/null)" = true ] && { rm -f "$CARDS/$c.exit"; continue; }
    gs=$(cardstep "$c"); gone=$(cardgone "$c" "$gs"); rm -f "$CARDS/$c.exit"
    # No line left: `retry` ended it (unstick()) and moved its lines out; a blocked line now would stand alone.
    [ -n "$gs" ] || { stdb ask card "$c" 2>/dev/null | grep -q . || continue; }
    # With them, what the card started since that list that still works in its folders with its mark (leftin()), as
    # endcard() ends them: bug, a session it started after the last turn ran on beside the card's next one.
    k=$( { while read -r p t; do [ -n "$p" ] && p_alive "$p" "$t" && echo "$p $t"; done <<<"$k"
      leftin "$c" | while read -r p; do t=$(p_started "$p") && echo "$p $t"; done; } | sort -u)
    mapfile -t frozen < <(while read -r p t; do [ -z "$p" ] || freeze "$p"; done <<<"$k")
    kill -KILL "${frozen[@]}" 2>/dev/null
    while read -r p t; do while [ -n "$p" ] && p_alive "$p" "$t"; do sleep 0.1; done; done <<<"$k"
    printf 'conveyor: card %s: %s\n' "$c" "$gone" >> "$CARDS/$c.err"
    gonewt "$c" "$CARDS/$c" "$gs" || continue
    ( block "$c" "$n" "$CARDS/$c" "$gone" ); t=$?; stdbkeeps # 2: another process blocked it meanwhile (`retry` may have given its issue back already): it says so, not the loop
    [ "$t" = 2 ] || echo "conveyor: card $c ended without a result: $gone; it is blocked, and \`retry $n\` takes issue #$n again"
  done
  # Any other open card whose process is gone (revive()): blocked, its work kept, and picked again.
  revive "$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)"
  if [ "$now" = stopped ] && [ ${#mine[@]} != 0 ]; then
    while read -r p k; do
      [ -n "$p" ] || continue
      # An adopted card is no job of this shell's: wait cannot wait on it, so it is watched until it is gone.
      wait "$p" 2>/dev/null; while kill -0 "$p" 2>/dev/null; do sleep 0.1; done
      read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]' 'kids[$p]'
      stopped "$c" "$n"; clean "$CARDS/$c"; rm -f "$CARDS/$c.exit"
      locked moveout '.card == $c' --arg c "$c" && echo "conveyor: stopped card $c; issue #$n is back in the queue" \
        || echo "conveyor: stopped card $c, but its lines could not be moved out of the card records: retry #$n by hand" >&2
    done < <(for p in "${!mine[@]}"; do echo "$p ${mine[$p]% *}"; done | locked halt)
    stdbkeeps
  fi
}
# The jobs a `serve` starts beside the cards once a minute, in run()'s own variables: the whole test on main, the idle
# mutation checks and the test-speed survey.
turnside() {
  # The whole test on main (maintest()), looked at once a minute: a job beside the cards, never counted as one, and
  # given no run lock (fd 8), so a loop that ends while it runs leaves the checkout free for the next loop.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - mtried)) -ge 60 ] && { [ -z "$tester" ] || ! p_jobruns "$tester"; }; then
    mtried=$SECONDS; ( maintest ) 8>&- < /dev/null & tester=$!
  fi
  # The idle mutation checks (mutnext(), lib/mutate.sh), looked at once a minute: a job beside the cards, never
  # counted as one, and given no run lock. No card's step runs one.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - utried)) -ge 60 ] && { [ -z "$muter" ] || ! p_jobruns "$muter"; }; then
    utried=$SECONDS; ( mutnext ) 8>&- < /dev/null & muter=$!
  fi
  # The weekly or monthly test-speed survey's issue (survey(), lib/survey.sh, by the pack's test.survey), looked at
  # once a minute, in the loop itself: a look is a date and a pack read, and files at most one issue a week or a month,
  # as test.survey names. With it, the models with no price (noprice(),
  # lib/control.sh), in this shell, which keeps what it last looked at: the list Needs you counts, and no issue.
  if [ -n "$serve" ] && [ -z "$new" ] && [ -z "$nopack" ] && [ $((SECONDS - stried)) -ge 60 ]; then
    stried=$SECONDS; survey 8>&- < /dev/null; noprice 8>&- < /dev/null || :
  fi
}
# In run()'s own variables: the loop's code is stale (old) with no card of its own and no push left, and a loop from its
# checkout has run RESTARTGAP seconds (turnopen()): the run ends, or the loop restarts (run()), once the machine hold's
# look under way (prober) has ended.
pinends() { [ -n "$old" ] && [ "$running" = 0 ] && [ -z "${!mine[*]}" ] && [ -z "$pusher" ] && { [ -z "$FOLLOW" ] || [ "$SECONDS" -ge "$RESTARTGAP" ]; }; }
# pinends() with no machine hold's look (prober) and no Self-heals upkeep job (keeper) left to wait for, as runends()
# waits for them: run() then picks nothing this turn (it ends, restarts or waits for the pinned install), and the stale
# notice (turncount()) says so.
pinskips() { pinends && { [ -z "${prober:-}" ] || ! p_jobruns "$prober"; } && ! upkeeps; }
# The turn's count of the cards, in run()'s own variables (running, idles, building, inuse; others: the cards of
# `land-branch` in building, cardsother()), the machine hold's look, the
# loop's notice that its code is stale (old), and what it says of itself (SAYS, loop.json).
# The count of the loop's cards, in run()'s own variables (running, runcards, building, others, othercards, idles, inuse, rev, tst):
# by turncount() with wake, then after each start in turnpicks() (where building and inuse are local copies) and after
# the picks in turnpickstep() (which refreshes run()'s building and inuse) without wake.
cardsbusy() { # [wake: a card that waits for its seat's CLI or for room under the cap is woken first]
  local p c on='' off='' past pidle
  cardsrun
  othercards=$(cardsother "$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)"); others=$(grep -c . <<<"$othercards")
  # The cards counted against the cap (building): every card running, in any step and waiting or not, but a card that lands (offcap()). running still counts every card: the loop ends only once none is left.
  # A card that waits for its seat's CLI starts its step again once the host lists the CLI (cliwake()). A card whose landing did not land works again once there is room under the cap (caphold(), lib/cardland.sh), counting active `land-branch` cards (others) too.
  # A stopped loop lets it go too: stop (halt(), in turnended() before this) ended each held card but one that has filed slices, which it leaves to finish, and the stopped loop starts no card that could take its room.
  for p in "${!mine[@]}"; do c=${mine[$p]% *}; grep -qxF -- "$c" <<<"$runcards" || continue; if [ -e "$CARDS/$c.nocap" ]; then off+="$p $c"$'\n'; else on+="$p $c"$'\n'; fi; done
  [ -z "${1:-}" ] || { cliwake "$off$on"; capfree "$off$on" "$cap" "$others"; }
  read -r past pidle rev tst <<<"$(offcap "$off")"
  building=$((running - past)); [ "$building" -ge 0 ] || building=0; building=$((building + others)) # a land-branch card's too
  idles=$(( $(idle "$on") + pidle )) # every waiting card, for the machine's count and loop.json
  # The machine's count (inuse, room()): every card that builds, reviews, tests or lands, the waiting ones left out.
  inuse=$((running - idles)); [ "$inuse" -ge 0 ] || inuse=0
}
# A turn's picks, by run(): none when their inputs did not change (pickidle(), lib/turns.sh), else turnpicks()
# (lib/pick.sh), whose status it returns (1 for none). Once they started a card, what the loop says of itself
# (turnsay()), counted again whole (cardsbusy()): a card can end or start to wait during the picks (the same-file check
# can take OVERLAP_TIMEOUT). Bug: only running and cards were counted again, and loop.json said the turn's old building
# and waiting counts beside them.
turnpickstep() {
  local was=$started hb
  rm -f "$PICKJQ"; if pickidle; then hb=1; else turnpicks; hb=$?; pickkept "$hb"; fi; turnbroke
  [ "$started" = "$was" ] || { cardsbusy; turnsay; }
  return "$hb"
}
turncount() {
  local p
  waits=''; cardsbusy wake
  # The machine hold's look (mainred.sh machineprobe()), at most once every POLL seconds (as often as a free loop would pick)
  # while the hold stands: a job beside the cards, never counted as one, and given no run lock; a `run` does not end
  # while it runs (runends()). Once its files pass on main the hold goes, so the next turn picks again and the cards on
  # hold test again. None starts once a turn found the pin moved with nothing left to wait for (pinends(): old, read
  # below, so from the next turn on): the run ends once the look under way ends. Bug: each turn started a new look
  # before that exit could see the last one end, so a run whose look kept failing never ended.
  if [ -n "$mhold" ] && [ $((SECONDS - htried)) -ge "$POLL" ] && { [ -z "$prober" ] || ! p_jobruns "$prober"; } && ! pinends; then
    htried=$SECONDS; ( machineprobe ) 8>&- < /dev/null & prober=$!
  fi
  # Looked at again at each turn: a commit taken or landed later that brings the engine back to the code the loop runs
  # (the first take after a pin, when the pin's own code was not stale until then, or one that takes a change back)
  # makes it not stale, and the loop picks again (stale() moves RAN to it and says so). A release run under way holds the restart till it ends (relwait(), lib/pick.sh). old: "due" while due is set (the loop may pick on its stale code: turnopen()), so the loop still picks, else "held"; said again as it changes. A loop from its checkout is never held: a checkout that moved on after turnopen() read it sets due here, so this turn's picks go on (fresh()), each card on the checkout's new code (cardon()), but when run() skips this turn's pick (pinskips(): idle, with RESTARTGAP passed), and the notice says nothing new is picked; its restart still waits for new (the push and RESTARTGAP, turnopen()).
  if ! stale || relwait; then old=''
  elif { [ -n "$due" ] || [ -z "$FOLLOW" ] || due=$HERE/conveyor.sh; } && t=$([ -n "$due" ] && echo due || echo held) && [ "$old" != "$t" ]; then
    old=$t; enginepin p f 2>/dev/null || f=''; t=$([ -n "$due" ] && [ -z "$new" ] && ! pinskips && echo "cards are still picked until the restart" || echo "nothing new is picked") # new: restarts before this turn's pick; pinskips: run() skips this turn's pick
    if [ -n "$FOLLOW" ]; then echo "conveyor: the checkout has moved on from this loop's $RAN; $t, and the loop restarts on the checkout's new code once its push is done$([ "$SECONDS" -ge "$RESTARTGAP" ] || echo " and it has run $RESTARTGAP seconds")"
    elif [ -n "$f" ]; then echo "conveyor: $([ -n "$p" ] && echo "the project's engine is now Conveyor commit $p, not this loop's $OWN" || echo "the project follows the plugin's $f and has taken no commit of it on this machine yet"); $t, and the loop $([ -n "$serve" ] && echo "restarts on the project's engine once its push is done" || echo "ends once its cards and push are done")"
    else echo "conveyor: the pack pins another Conveyor commit than this loop's $OWN; $t, and the loop $([ -n "$serve" ] && echo "restarts on the pinned commit once its push is done" || echo "ends once its cards and push are done")"; fi
  fi
  [ -z "$why" ] || [ -z "$old" ] || why+="; the loop $([ -n "$serve" ] && echo "restarts on the $([ -n "$FOLLOW" ] && echo "checkout's new code" || echo "project's Conveyor commit") once its push is done" || echo "ends once its cards and push are done")"; blockhold; turnsay # blockhold: the pause of the picks after cards blocked in a row (lib/blockrun.sh)
}
# The loop's own running count includes cards it took over and excludes other loops' cards.
turnsleep() {
  [ -z "${inhibitfailed:-}" ] || return 0
  if [ -n "${inhibitor:-}" ] && ! p_jobruns "$inhibitor"; then
    wait "$inhibitor" 2>/dev/null || :
    inhibitor='' inhibitfailed=1
    echo "conveyor: cannot prevent idle sleep on this host. Cards will continue." >&2
  elif [ "${PREVENTSLEEP:-}" != true ] || [ "$running" = 0 ]; then
    p_inhibit_stop "${inhibitor:-}"
    inhibitor=''
  elif [ -z "${inhibitor:-}" ]; then
    p_inhibit_start "$BASHPID" >/dev/null
    inhibitor=$!
  fi
}

turnsay() { # What the loop says of itself (SAYS, loop.json), from run()'s own variables: by turncount(), after each pick that starts a card (turnpicks(), lib/pick.sh), and again after a turn's picks (turnpickstep()), so the cards they started count before the next pick and the next turn. Written only when it changed (said).
  # building: the cards counted against the cap, and waiting: those left out of the machine's count as they only wait (health()); reviewing and testing: those in their review (with the judge) or test step and not waiting (offcap());
  # running: every card of the loop in progress, waiting or not, in whatever step (the Foreman's count on the belt); cards: their card ids (cardsrun()), so the snapshot tells one landed since this turn from one landed before it.
  # others: the ids of the `land-branch` cards building counts (cardsother()), so the snapshot does not count one again (recordsnow(), commands/snapshot.sh).
  # only: the issues of a run limited by --only (ONLY), null for none: such a loop picks no fix card (pick(), lib/pick.sh), which health says.
  turnsleep
  say=$(jq -cn --argjson p "$$" --arg t "$self" --arg s "$now" --arg r "$why" --arg c "$RAN" --arg h "$([ -n "$OWN" ] || echo "$HERE")" --argjson b "$building" --argjson w "$idles" \
    --argjson rv "$rev" --argjson ts "$tst" --argjson n "$running" --arg cs "$runcards" --argjson br "$blockrun" --arg bp "$bhold" --argjson o "${ONLY:-null}" \
    --arg oc "${othercards:-}" \
    '{pid: $p, started: $t, state: $s, reason: (if $r == "" then null else $r end), commit: (if $c == "" then null else $c end), checkout: (if $h == "" then null else $h end), building: $b, waiting: $w, reviewing: $rv, testing: $ts, running: $n, cards: ($cs | split("\n") | map(select(. != "")) | sort), others: ($oc | split("\n") | map(select(. != "")) | sort), blockRun: $br, blockPause: (if $bp == "" then null else $bp end), only: $o}')
  [ "$say" = "$said" ] || { printf '%s\n' "$say" > "$SAYS.new" && mv -f "$SAYS.new" "$SAYS" && said=$say; }
}
# What the loop says of itself (SAYS) outside a turn (turncount()): its process and the commit a card of it reads as
# it begins a step, to run that step on it (switchcode(), lib/card.sh).
sayself() { # <commit, or ""> <checkout, or "">
  jq -cn --argjson p "$$" --arg t "$self" --arg c "$1" --arg h "$2" '{pid: $p, started: $t, commit: (if $c == "" then null else $c end), checkout: (if $h == "" then null else $h end)}' \
    > "$SAYS.new" 2>/dev/null && mv -f "$SAYS.new" "$SAYS" || rm -f "$SAYS"
}
# The restart on the new code (new), at a turn where the loop's code is stale (old), in run()'s own variables; it does
# not return. Restarted as soon as the push job (if any) has ended, without waiting for the cards in flight: the new
# loop would start a second push beside one still running, and cards are still picked meanwhile (due, fresh()), each on the commit cardon() names, as the cards before it; no other push starts once
# the restart is due (new, turnopen()), so it never waits for a push of a card that landed meanwhile. The cards carry on
# in this same process on the code they started with (its install stays as it is) until their next step, which begins on
# the new code where the card can switch (switchcode(), lib/card.sh), and the new loop adopts them (CONVEYOR_ADOPT, with
# the run lock on fd 8): it counts them against the cap, keeps their claims (their process lives), sees to their ends
# and the push as for its own, and records one whose process ends without a result as blocked. A pin that is not
# installed ends the loop only once nothing of its own runs. A `run` ends then too. They carry on only while this
# process does: a stop of the loop, or of the machine's Conveyor over it (its service's restart too), ends them with all under it (machinestop, lib/machine.sh), and the restart's line says so (#1332). Called by run() and turnbroke().
turnrestart() {
  # The list of the last turn is kept with what runs under each card now: a card killed since then has none under it.
  held=$(for k in "${!mine[@]}"; do
    while read -r p t; do [ -z "$p" ] || echo "$k $p $t"; done <<<"${kids[$k]:-}"
    for p in $(tree "$k"); do t=$(p_started "$p") && echo "$k $p $t"; done
  done | sort -u)
  local -A on=() # the commit each card runs now (cardcode())
  for k in "${!mine[@]}"; do read -r c _ <<<"${mine[$k]}"; on[$k]=$(cardcode "$c" "${took[$k]:-${ranon[$k]:-$RAN}}"); done
  # The new commit, named before the exec (sayself()): no record names the old one under this pid from then on.
  local c=${new%/conveyor/conveyor.sh}
  if [ -n "$FOLLOW" ]; then sayself "$(git -C "$HERE" rev-parse -q --verify HEAD 2>/dev/null)" "$HERE"; else sayself "${c##*/}" ''; fi
  echo "conveyor: restarting on the new code; ${#mine[@]} cards in flight carry on on $( (for k in "${!mine[@]}"; do echo "${on[$k]}"; done; [ ${#mine[@]} != 0 ] || echo "$RAN") | sort -u | paste -sd' ' - | sed 's/ /, /g')$([ ${#mine[@]} = 0 ] || echo "; a stop of this loop or of the machine's Conveyor, or a restart of its service, ends them")"
  p_inhibit_stop "${inhibitor:-}"
  # Without its copy of stderr (LOGFD): the new code makes its own, so each restart kept one more, and after some
  # hundreds every card's test runner got fd 255, bash's own.
  turnlog; CONVEYOR_KIDS=$held CONVEYOR_ADOPT=$(for k in "${!mine[@]}"; do echo "$k ${mine[$k]} ${on[$k]}"; done) exec "$BASH" "$new" serve {LOGFD}>&-
}
turnbroke() { [ -e "$PICKJQ" ] || return 0; rm -f "$PICKJQ"; turndue; [ -n "$due" ] && [ -z "$pusher" ] && ! upkeeps || return 0; new=$due; turnrestart; } # after the turn's picks, in run()'s own variables: a pick whose program did not compile (PICKJQ, upread(), lib/pick.sh) on stale code is a fault of this loop's own code, as the program is read at this loop's commit (jqran(), lib/paths.sh), and each pick on this code fails so (#2645): the loop restarts on the new code at this turn (turnrestart()), not after RESTARTGAP, its cards in flight carrying on; a push that runs still goes first, and a later turn whose pick fails again restarts
# What the turn's pick reads, in run()'s own variables: the urgent and main-red cards, whether it asks (asking) and
# the open issues (issues), the seats' accounts, the machine's count (slotturn()), the blocked cards whose issue was
# closed (shuts), the cards given back, and the sample of the minute.
# The open issues (a json list) that the control record keeps seats for (`control card`), one number a line. The list
# goes to jq as a file: with the bodies it passes 128 KiB, and Linux refuses one argument that long, so jq never started
# (issue 1581).
seatissues() { # <control record> <open issues, a json list>
  jq -r --slurpfile i <(printf '%s' "$2") '$i[0] as $i | .cards // {} | keys[] | select(tonumber | IN($i[].number))' <<<"$1" 2>/dev/null
}
# Whether the Self-heals upkeep job (keeper, in run()'s own variables) runs.
upkeeps() { [ -n "${keeper:-}" ] && p_jobruns "$keeper"; }
# Ends the Self-heals upkeep job and every process under it (endall(), lib/session.sh), when it runs: run()'s TERM
# trap. A stop that sends TERM to the loop's process alone (machine.sh, a project taken off the machine) reaches no
# other process of the loop's group, and the job holds no run lock that a next loop would reap (runreap()).
# It takes the docs list's lock (DOCSDRIFT.lock): the job's only filing is the docs sweep (healssweep(), healsbatch()
# docs), which holds that lock from before it asks GitHub for the issue until the list keeps its number, so the job is
# never ended between the two, which left the entries open for a second issue. It never moves an entry up to harm
# (healsparked() runs in the turn), so it does not wait on SELFHEALS.lock. A lock that cannot be opened is not waited
# for. The lock is let go once the job has ended.
upkeepend() {
  upkeeps || return 0
  local d=''
  { exec {d}>>"$DOCSDRIFT.lock" && flock "$d"; } 2>/dev/null
  endall "$keeper"
  [ -z "$d" ] || exec {d}>&-
}
# The Self-heals upkeep job, started by turnask() in a subshell: the steps that change only the Self-heals list, each
# under the list's lock for its writes, each a part of its own (turnmark, lib/turns.sh). It waits for the judge's
# passes healsrejudgeturn() and healsfixedturn() start, so no next job starts beside them, then writes the seconds of
# each step to UPKEEPPARTS for the turn that finds it ended (turnkept()).
turnupkeep() {
  # shellcheck disable=SC2034 # TURN_AT, TURN_PART and TURN_MARK are read and set by turnmark() (lib/turns.sh)
  local TURN_AT=1 TURN_PART='' TURN_MARK=0 p; local -A TURN_US=()
  turnmark healsrejudge; healsrejudgeturn
  turnmark healsfixed; healsfixedturn
  turnmark healscheck; healscheck1203
  turnmark healsexpire; healsexpire
  turnmark healssweep; [ "$now" != running ] || healssweep
  turnmark end; wait
  { for p in $TURNKEPT; do echo "$p ${TURN_US[$p]:-0}"; done > "$UPKEEPPARTS.new" && mv -f "$UPKEEPPARTS.new" "$UPKEEPPARTS"; } 2>/dev/null || rm -f "$UPKEEPPARTS.new"
}
turnask() {
  # healsparked() stays in the turn: this turn's pick reads what it writes. The rest of the upkeep is a job beside the
  # turns (turnupkeep()), as idlemerge() is in run(): started when none runs, no restart is due (new), and UPKEEPGAP
  # seconds have gone since the last start (ktried); the turn never waits for it. A `run` (not a serve) that may end at
  # this turn (runends()) with no job running sweeps the docs in the turn (healssweep(), which checks then whatever
  # the minute), so it does not end with a docs sweep ready that a card's drift made after the last job started.
  turnmark healsparked; fudepthcap; healsparked "${#took[@]}" # took: run()'s cards it took over; first when no adopted or land-branch card still runs older code, then at each turn, the parked findings of the self-heals list become harm (healsparked())
  if ! upkeeps; then
    turnkept
    if [ -z "${new:-}" ] && [ $((SECONDS - ${ktried:--1000000})) -ge "$UPKEEPGAP" ]; then ktried=$SECONDS; ( turnupkeep ) 8>&- < /dev/null & keeper=$!; fi
    if [ -z "${serve-x}" ] && ! upkeeps && runends; then turnmark healssweep; [ "$now" != running ] || { healssweep; swept=1; }; fi
  fi # in the job: until its mark is written, the judge names the way of healing of each open self-heals entry that has none, in the background (healsrejudgeturn()); after a landing, the open entries main now fixes leave the list, in the background (healsfixedturn()); until its mark is written, the dropped entries the check of 3 Dec 2026 found fixed get that check's reasons (healscheck1203()); an entry of the self-heals list that nobody fixed or saw again, but a harm or parked cleanup one (healsexpiry()), leaves it at each job, whether or not this turn can pick; while the loop runs with rules.docsweeps on, an area of the docs list with an open entry, no docs sweep card open and none filed in the last day (healssweptnow()) gets one, between releases
  turnmark issues
  # The open issues a pick reads, asked before the sample starts, so the sample reads them from ISSUES, never from GitHub under the records' lock.
  urgent=''; [ "$cap" -le 0 ] || urgent=$(urgent) || urgent=''
  red='' redtc=''; [ "$cap" -le 0 ] || { t=$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done); red=$(redfix "$t") || red=''; [ "$building" -lt "$cap" ] || [ -n "$red" ] || redtc=$(redtests "$t") || redtc=''; } # pick.sh redtests(), at the cap only; red below it too: the pick below the cap takes that entry's fix card (REDONLY, turnpick())
  # No card is picked while a session's API-side error is fresh (session(): its session would meet the same outage), nor before the sort (healsonce()), nor in a running loop before GitHub's limit for the account resets (ghwait(), lib/ghlimit.sh): the issues are not asked for then, as a refused ask would end a `run` before the reset.
  # A paused belt (`control pause`) asks as a running one, for the issues, the seats and a machine slot, while a red release lifts the pause for its fix cards and no other hold stands (pauselift(), lib/relfix.sh; pickrun(), lib/pick.sh).
  local ask=$now NOWISSUES=''; [ "$now" != paused ] || ask=$(DAYSPENT=${dayspend:-} state "$(pauselift "${ctl:-}")" "$pct") || ask=$now
  asking=''; if { [ "$building" -lt "$cap" ] || [ -n "$urgent" ] || [ -n "$red" ] || [ -n "$redtc" ] || nowroom "${ctl:-}" "$building" "$cap" "$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)"; } && { [ -z "$old" ] || [ -n "$due" ]; } && [ -z "$nopack" ] && [ -z "$nocli" ] && [ -z "$mhold" ] && [ -z "$bhold" ]; then
    # shellcheck disable=SC2034 # ISSUESWOKE (the wakes before the issues' read began) is read by turnpicks() in lib/pick.sh
    if apifresh || ! healsonce || { [ "$ask" = running ] && ghwait > /dev/null; }; then waits=1; else asking=1; [ "$ask" != running ] || ISSUESWOKE=${nudged:-} issues=$(asked) || asking=failed; fi
    [ "$asking" != 1 ] || [ "$now" != running ] || [ -z "${ONLYNAMED:-}" ] || ! t=$(onlyparts "$ONLYNAMED") || ONLY=$t; fi; [ "$asking" = 1 ] || [ "$now" != running ] || [ -n "$nopack" ] || ghwait > /dev/null 2>&1 || nowclosed "${ctl:-}" # --only's closed parts, read again as they close or move; a turn with no pick drops the closed issues of now (nowclosed(), lib/control.sh: NOFAR=1, never running farstates() in the foreground), but not before GitHub's limit resets (ghwait(): no open issues are asked for then)
  # The accounts of the seats the record keeps for an open issue (`control card`) are asked for too, outside the lock:
  # pick holds that issue's card alone while one is at the guard (cardheld(), lib/pick.sh); the queue goes on.
  [ "$asking" != 1 ] || [ "$ask" != running ] || [ -z "$guard" ] || [ -z "$issues" ] \
    || for n in $(seatissues "$ctl" "$issues"); do
      SEATCARD=$n guardread "$ctl" ask >/dev/null
    done
  # The machine's count of this project's cards (room()): those in review or in their Test step count, as the
  # machine's cap is over every card that builds, reviews or tests; the waiting ones are left out as here, and no card
  # of it waits for a slot when it asks for none.
  # shellcheck disable=SC2034 # RUNNING is read by room() and slotput, from lib/pick.sh
  RUNNING=$inuse; slotturn "$inuse" "$([ "$asking" = 1 ] && [ "$ask" = running ] && echo 1)"
  # A blocked card whose issue was closed leaves the blocked lists (shut), and the issue leaves the open list this
  # turn's pick reads. Closed is decided from the issue's own state on GitHub, never from its absence in the open
  # list (a filter or --only narrows that): each blocked card's issue that is not in the open list read this turn is
  # asked at every turn until it is seen closed, in one GraphQL question for each 100 of them (closedissues(), lib/partwait.sh), so it
  # leaves within one turn of closing; a closed answer is kept (shuts) until its card is shut. No answer is no answer:
  # nothing moves. The shut card ends closed in the card records, so pick does not take its issue from an open list
  # asked before it closed; once it is opened again, a later turn gives it back (reopened(), below). The issue leaves
  # ISSUES too, so the sample does not count it queued.
  t=$(jq -rs 'map(select(.step != "push")) | group_by(.card)[]
    | select((map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | . as $e
        | [range(length) as $i | $e[$i] | select(.step != "pushed" and (.step != "blocked" or ($e[$i + 1:] | all(.step == "blocked"))))] | last | .step) == "blocked")
    | .[0].issue' < <(turncards) 2>/dev/null | sort -un)
  for n in $(closedissues "$(for p in $t; do [ -n "${shuts[$p]:-}" ] || echo "$p"; done)" "$([ "$asking" != 1 ] || [ "$now" != running ] || printf '%s' "$issues")"); do shuts[$n]=1; done
  if [ ${#shuts[@]} != 0 ]; then
    t=$(printf '%s\n' "${!shuts[@]}" | jq -cs .)
    [ -z "$issues" ] || issues=$(jq -c --argjson s "$t" 'map(select(.number | IN($s[]) | not))' <<<"$issues")
    [ -z "$NOWISSUES" ] || NOWISSUES=$(jq -c --argjson s "$t" 'map(select(.number | IN($s[]) | not))' <<<"$NOWISSUES")
    [ ! -s "$ISSUES" ] || { jq -c --argjson s "$t" 'map(select(.number | IN($s[]) | not))' "$ISSUES" > "$ISSUES.new" && touch -r "$ISSUES" "$ISSUES.new" && mv -f "$ISSUES.new" "$ISSUES"; } 2>/dev/null
    ! locked shut "$t" || shuts=(); stdbkeeps
  fi
  # A shut card's issue opened again is given back as `retry` gives it, before this turn's pick reads the open list.
  [ "$asking" != 1 ] || [ -z "$issues" ] || reopened "$issues"
  # So is a card stopped for the owner's yes whose issue has an approval line added since (approved()).
  [ "$asking" != 1 ] || [ -z "$issues" ] || approved "$issues"
  # So is a card blocked by a session that never began its work, or that the model API refused at each try, once a check session starts (startagain()).
  [ "$asking" != 1 ] || [ -z "$issues" ] || startagain "$issues"
  redstale # A main-red fix card blocked with no change closes once newer fix cards on the belt hold each of its cases (bugproof.sh).
  # A parent whose GitHub sub-issues are each closed or landed, and an umbrella of a split issue whose slices have all landed, are already done on main or had their card shut (a plain `shut <card>`), is closed (umbrellas(), lib/slices.sh).
  [ "$asking" != 1 ] || [ -z "$issues" ] || umbrellas "$issues"
  # A turn that asks GitHub for nothing (the cap full, a hold) closes them too. When nowclosed() already read the open
  # issues this turn (NOWISSUES, with parts), umbrellas() closes from that list directly without a second read; else
  # ISSUES only tells whether one could close (umbrellas()'s reader, with a done line that names no card), as its parts
  # can be old, and GitHub is asked once (asked()) before umbrellas() closes. Bug: the close waited for a free slot.
  if [ -z "$asking" ] && [ "$now" = running ] && [ -z "$nopack" ]; then
    if [ -n "$NOWISSUES" ]; then umbrellas "$NOWISSUES"
    elif [ -s "$ISSUES" ] && ! ghwait > /dev/null 2>&1 \
      && t=$(umbrellas "$(cat "$ISSUES")" '{}' 2>/dev/null) && [[ $'\n'$t =~ $'\n'(parts|split)$'\t' ]] \
      && t=$(asked); then umbrellas "$t"; fi
  fi
  # The sample of the minute, and while a card is in progress a weekly limit reading (reading() asks at
  # most every LIMIT_TTL seconds). Both are taken out of the loop's job list (they may take seconds: the sample asks
  # GitHub for the queue, and no turn waits for them).
  if [ $((SECONDS - sampled)) -ge "$SAMPLE" ]; then
    sampled=$SECONDS; ( sample "$building" "$cap" "$now" "$mhold" "$NOWISSUES" >/dev/null 2>&1 8>&- & )
    [ "$running" = 0 ] || ( reading >/dev/null 2>&1 8>&- & )
  fi
}
# The pick of a turn where the loop asks (asking), in run()'s own variables; a card it picks is started (mine).
# Its status is 0 when it started a card, 1 when it started none (why: TURNWHY), and 2 when the pick found the loop's code stale (the next turn says so, and stops picking unless its restart is due: due, turnopen()).
# shellcheck disable=SC2034 # TURNWHY is read by turnpicks() in lib/pick.sh
turnpick() {
  # A main-red or push fix card goes first (at the cap in BEYOND, and below it ahead of urgent via REDFIRST when urgent is also set). A queued card a card on the belt waits on (urgent) goes next, past the cap; the rest only below the cap. Each pick plans outside the records' lock and holds it for LOCKLIMIT seconds at most (lockedfor) to commit (lib/pickplan.sh): one stopped there fails as any failed pick. Below the cap each pick, and the same-file check, is given the lanes the loop's cards hold (lh: lanestaken(), lib/cardlanes.sh; - when the records cannot be read): there the urgent card starts on a free lane that runs its kind, and with none only when the pick below starts nothing (else no card would end its wait). The urgent pick's lanes read the kinds of the queue the pick below reads, the run's --only too (LANEMODE, LANEONLY: lanequeue()).
  local lh='' lo=${ONLY:-} ovl='' nx='' qe='' tj='' && local -x DAYSPENT=${dayspend:-} TURNBUILDING=$building TURNOTHER=${others:-} TURNOWN; TURNOWN=$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done) # TURNOTHER, TURNOWN: the turn's count of the land-branch cards and the loop's own cards, for the pick's count under the lock (pickrun(), lib/pick.sh)
  [ "$asking" != 1 ] || [ "$building" -ge "$cap" ] || lh=$(lanestaken "$(for p in "${!mine[@]}"; do echo "$p ${mine[$p]% *}"; done)") || lh=-; picked=''
  # With the cap reached, a main-red fix card takes the one slot beyond it: red's commit's, else a Tests page card of redtc (pick.sh redtests()); no queued issue does. Below the cap, when urgent is also set, REDFIRST tries red's fix card on a free lane ahead of urgent.
  [ "$asking" != 1 ] || [ "$building" -lt "$cap" ] || [ -z "$red${redtc:-}" ] || { picked=$(BEYOND='main is red' REDONLY=$red REDFILES=${redtc:-} fresh pick "$([ "$left" != 0 ] || echo retried)" "$pct" "${issues:-}" "${ctl:-null}") && [ "$picked" != wait ]; } || picked=''
  [ -n "$picked" ] || [ "$asking" != 1 ] || [ "$building" -ge "$cap" ] || [ "$left" = 0 ] || [ -z "$red" ] || [ -z "$urgent" ] || [ "$lh" = - ] || { picked=$(REDFIRST=1 REDONLY=$red LANESHELD=$lh fresh pick "" "$pct" "${issues:-}" "${ctl:-null}") && [ "$picked" != wait ]; } || picked=''
  [ -n "$picked" ] || [ "$asking" != 1 ] || [ -z "$urgent" ] || [ "$lh" = - ] || { picked=$(LANESHELD=$lh LANEMODE=$([ "$left" != 0 ] || echo retried) LANEONLY=$lo ONLY=$urgent fresh pick retried "$pct" "${issues:-}" "${ctl:-null}") && [ "$picked" != wait ]; } || picked=''
  # Then a ready card or issue of the record's now list (`control now`, NOWONLY; after a wake, the list read again before each pick: NOWCTL, turnpicks(), lib/pick.sh) goes ahead of the queue, with no lane or same-file check, beyond the cap (BEYOND) when no slot is free: NOWMAX cards of it beyond the cap at most (nowroom(), lib/control.sh). Below the cap, red's main-red fix card goes ahead of it on a free lane that starts one (LANESHELD: pickrun(), lib/pick.sh). A pause still holds it (pick()).
  [ -n "$picked" ] || [ "$asking" != 1 ] || ! nowroom "${NOWCTL:-${ctl:-}}" "$building" "$cap" "$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)" || { picked=$(NOWONLY=1 REDONLY=$red LANESHELD=$lh BEYOND=$([ "$building" -lt "$cap" ] || echo 'control now') fresh pick "$([ "$left" != 0 ] || echo retried)" "$pct" "${issues:-}" "${ctl:-null}") && [ "$picked" != wait ]; } || picked=''
  # Below the cap, the issues the free slots would take are first read beside the cards on the belt and each other (overlap(), outside the lock) on the first pick below the cap (OVLTURN, turnpicks(), lib/pick.sh): later picks of the turn reuse its open issues, OVLREL and OVLN. A pick takes nothing when the release limit (OVLREL) or the lanes of $ctl (LANESEEN) it judged under changed since, or an issue joined the now list of $ctl (NOWSEEN: the now pick above never saw it), nor once the turn has started as many as that check judged with no dependency added (OVLN), until the check runs again (below). An issue this pick starts (ovl) takes one off OVLN once started (n, below): when overlap() set OVLQ (past its empty-belt lone-issue stop), the pick starts only an issue it judged (JUDGED, pickrun()); on an empty belt with one issue at most, overlap() leaves OVLQ empty and calls no model, as an issue started there has nothing to wait on. A card with no GitHub issue (n 0: a review follow-up or a split part) was never judged, so it leaves OVLN as it is (issue 2031); it still takes a slot under the cap, and a lane: the lanes held and the queue are then not those the check judged under, and a free lane may now start an issue it never judged, so the next pick of the turn judges again (OVLTURN open), also when the check set no count (OVLN empty: no issue fitted a free lane before the follow-up took one, or the check could not be run or its call failed or timed out, overlap(), lib/pick.sh, so the issues it found are picked unjudged). With the turn's shared plan (PICKTURN, turnpicks(), lib/pick.sh) OVLTURN is again: that pick first takes only a card with no GitHub issue (NOISSUE, on the same plan) and judges nothing; it judges again only when the next one is an issue (nx issue), and with none next (nx none) it picks nothing more. The start of the last issue the check judged (OVLN down to 0) sets OVLTURN the same way, as a card with no GitHub issue needs no judging (issue 2564): the turn goes on starting such cards, and an issue next is judged again before it starts. Without a shared plan (a release-run turn), OVLTURN becomes open instead, so the check runs again before the next pick even when a card with no GitHub issue is next.
  [ -n "$picked" ] || [ "$building" -ge "$cap" ] || [ "$asking" != 1 ] || [ "${OVLTURN:-}" != again ] || [ "$lh" = - ] || { picked=$(LANESHELD=$lh RELSEEN=${OVLREL--} JUDGED=${OVLQ:-} LANESEEN=$(lanekey "${ctl:-null}") NOWSEEN=$(nowof "${NOWCTL:-${ctl:-null}}") NOISSUE=1 PICKEMPTY=1 REDONLY=$red fresh pick "$([ "$left" != 0 ] || echo retried)" "$pct" "${issues:-}" "${ctl:-null}") && { [ "$picked" != issue ] || picked='' nx=issue; [ "$picked" != empty ] || picked='' qe=1; [ "$picked" != judged ] || picked='' tj=1; [ -n "$picked$nx" ] || nx=none; }; } || picked=''
  [ -n "$picked" ] || [ "$nx" = none ] || [ "$building" -ge "$cap" ] || [ "$asking" != 1 ] || [ "${OVLTURN:-}" = 'done' ] || { turnmark overlap; LANESHELD=${lh#-} overlap "${issues:-}" "$([ "$left" != 0 ] || echo retried)" "$ctl" "$((cap - building))"; turnmark picks; issues=$OVL; [ -z "${OVLTURN+x}" ] || OVLTURN='done'; }
  [ -n "$picked" ] || [ "$nx" = none ] || [ "$building" -ge "$cap" ] || [ "${OVLN:-1}" -le 0 ] || { picked=$([ "$asking" = 1 ] && [ "$lh" != - ] && LANESHELD=$lh RELSEEN=${OVLREL--} JUDGED=${OVLQ:-} LANESEEN=$(lanekey "${ctl:-null}") NOWSEEN=$(nowof "${NOWCTL:-${ctl:-null}}") PICKEMPTY=1 REDONLY=$red fresh pick "$([ "$left" != 0 ] || echo retried)" "$pct" "${issues:-}" "${ctl:-null}") && { [ "$picked" != empty ] || picked='' qe=1; } || { [ "$running" != 0 ] || [ -n "${!mine[*]}" ] || [ -n "$serve" ] || [ -n "$pusher" ] || { askend; turnlog; exit 1; }; picked=''; }; [ -z "$picked" ] || ovl=1; }
  [ -n "$picked" ] || [ -z "$urgent" ] || [ -z "$lh" ] || [ "$lh" = - ] || { picked=$(ONLY=$urgent fresh pick retried "$pct" "${issues:-}" "${ctl:-null}") && [ "$picked" != wait ]; } || picked=''
  [ "$picked" != stale ] || return 2 # the turn works out due and picks again when it is set (turnpicked(), lib/pick.sh); else the next turn says so, and picks again only while due is set (it may pick on its stale code: turnopen(), turncount())
  [ "$picked" != wait ] || { waits=1; picked='' nx=none; }
  [ -n "$picked" ] || { if [ -n "$qe" ]; then TURNWHY=empty; elif [ -n "$tj" ] || { [ "$nx" != none ] && [ "$building" -lt "$cap" ] && [ "${OVLN:-1}" -le 0 ]; }; then TURNWHY=judged; else TURNWHY=none; fi; return 1; } # why it started none (TURNWHY, read by turnpicks(), lib/pick.sh, for the turn line's end): a pick said empty, no card or issue ready at all (qe: PICKEMPTY, pick()), else the same-file check let no more issues start this turn (OVLN 0: those it judged started or got a dependency, or a release of new text came during the check, ovlrel(), lib/relfix.sh; or the NOISSUE pick said judged, tj: the issue next got the check's Depends on line since the plan: judged), but not when a pick after it stopped for a reason of its own (nx none: it found no card and no issue next, or said wait, a pause read since among them), else any other reason, a pause or a limit among them (none)
  read -r c n again <<<"$picked"; [ -z "$ovl" ] || { [ "$n" = 0 ] || [ -z "${OVLN:-}" ] || OVLN=$((OVLN - 1)); { [ "$n" != 0 ] && [ "${OVLN:-1}" -gt 0 ]; } || [ "${OVLTURN:-}" != 'done' ] || { OVLTURN=${PICKTURN:+again}; OVLTURN=${OVLTURN:-open}; }; }
  # The pick may have written the control record (adopt()): read again in this shell, so the card starts with it kept and does not check it again at each of its reads (#1542).
  local CTL_V; ctlread 2>/dev/null || :
  local on; on=$(cardon); PICKTURN='' DAYSPENT='' TURNBUILDING='' TURNOTHER='' CARDCTL=$ctl CARDNEW=$([ "$on" = "$RAN" ] && [ -z "${RANCOPY:-}" ] || echo "$on") cardrun "$c" "$n" "$left" & mine[$!]="$c $n"; ranon[$!]=$on # DAYSPENT: the picks held the turn's day's spend (turnopen()); the card reads its own, as the turn's is old long before it ends
  [ "$again" = true ] || left=$((left - 1)); started=$((started + 1))
}
# Before a foreground `run` exits its loop (at runends() or pinskips()): sweeps ready docs drift once if turnask() did
# not already sweep this turn (e.g. upkeep ended during the issue read, or pinskips() broke before turnask()), then
# closes open ask-<card> ledger decisions for cards this run tracked (askend()).
runfin() {
  [ -n "${swept:-}" ] || [ "$now" != running ] || [ -n "$nopack" ] || { turnmark healssweep; healssweep; }
  askend
}
run() { # [max-cards] [serve]
  local inhibitor='' inhibitfailed=''
  local left=${1:--1} serve=${2:-} cap base='' picked running building idles started=0 c n again timer pusher='' owed tried='' triedat=0 ctl pct now='' p k lim='' waits sampled=-1000000 guard issues='' asking urgent red
  local redtc why say said='' old='' nopack told='' nocli self adopt='' held='' new due='' t tester='' mtried=-1000000 stried=-1000000 taker='' ttook=-1000000 f muter='' sorter='' utried=-1000000 nudged='' runcards='' runseen='' swept=''
  local dayspend='' blockrun='[]' bhold='' mhold htold='' prober='' htried=-1000000 gone gs merger='' gtried=-1000000 keeper='' ktried=-1000000 fixer='' rtried=-1000000 asker='' atried=-1000000
  local others=0 othercards='' # the turn's count of the land-branch cards in building (turncount()), which its pick counts again (turnpick()), and their ids (loop.json's others)
  local inuse hb rev tst PICKJQ=$STATE.pickjq # the machine's count of the turn (turncount()), and its cards in review and in their test step (rev, tst: turnsay()); the turn's pick status (turnpicks()), 0 too when the rule Harm batches filed a card; PICKJQ: left by a pick whose program did not compile (turnbroke())
  # The loop's own cards in progress: pid -> "card issue"; took: those it adopted at its start -> the commit they run;
  # ranon: those it started -> the commit it ran then (RAN), which stays theirs when a commit with no engine code
  # moves RAN on (samecode()); kids: a card's processes at the last turn, as "<pid> <started>" lines; at a restart,
  # the list the loop before it took just before it restarted (CONVEYOR_KIDS), so a card that ends before this loop's
  # first turn still has its review and tests ended before its worktree goes.
  local -A mine=() took=() ranon=() kids=() shuts=(); RANCOPY=$(copyon) # RANCOPY: the cards' copies of RAN (lib/install.sh)
  # One loop per checkout: the cap counts this loop's own cards, so a second loop beside it would double it.
  # A loop restarted on new code with cards in flight (CONVEYOR_ADOPT, below) keeps the lock it was given on fd 8:
  # those cards hold it too, so a lock taken anew would be refused. Only an fd 8 open on this run file is kept, and
  # flock still refuses one opened anew beside a running loop: the variable alone never passes the lock. No hook,
  # session, review or test under the loop is given fd 8 (git(), above, and the 8>&- where each starts), so one that
  # sets the variable opens the file anew and is refused.
  # The start lock (sl), from before the run lock to the loop's first loop.json: runreap() (lib/machine.sh) runs under it, so it never takes a loop that has just taken the lock, and not yet said so, for one left by a gone loop.
  local sl; exec {sl}>>"$STATE.runstart" && flock -w 30 "$sl" || { echo "conveyor: another loop has been starting here for 30 seconds" >&2; exit 1; }
  if [ -n "${CONVEYOR_ADOPT:-}" ] && [ /dev/fd/8 -ef "$STATE.run" ]; then adopt=$CONVEYOR_ADOPT; held=${CONVEYOR_KIDS:-}; else exec 8>>"$STATE.run"; fi; unset CONVEYOR_ADOPT CONVEYOR_KIDS
  flock -n 8 || { [ -z "$adopt" ] && runreap; } || { echo "conveyor: a loop is already running here; a second one would pass the builder cap" >&2; exit 1; }
  rm -f "${STATE%/*}/trial.card" || return 1
  ( . "$HERE/lib/planmock.sh" && planpreviewclean ) || :
  # Said now (sayself()), for a card it adopted that begins a step before its first turn: the commit read as its files loaded (RAN), which a checkout's HEAD can move past, not the one the loop before it restarted on (turnrestart()).
  self=$(p_started $$); sayself "$RAN" "$([ -n "$OWN" ] || echo "$HERE")"; exec {sl}>&-
  # The cards in flight of the loop this one restarted from, as "<pid> <card> <issue> <commit>" lines: still this
  # process's children, running the code they started on. They are this loop's own cards from here on.
  while read -r p c n k; do [ -z "$p" ] || { mine[$p]="$c $n"; took[$p]=$k; }; done <<<"$adopt"
  while read -r p k t; do [ -z "$p" ] || [ -z "${took[$p]:-}" ] || kids[$p]+="$k $t"$'\n'; done <<<"$held"
  # A push record a loop killed during its push left stays, for health to show it stale, until the next push writes its own (pushended(), lib/push.sh).
  codesweep # the copies of cards no longer in flight (cardload(), lib/install.sh)
  locked nightlyask || : # one Needs you note when the nightly run is off in a record from before the rule (lib/control.sh)
  # A wake (wakeloop(), lib/control.sh, on control hold/release/now/order/resume/adopt/start/cap/guard/guard-5h/dep-guard/force/rules/unpin, preset apply/undo, an unheld retry, a filing, a card's end (cardrun()), a ready card queued (tcadd()), a card entering land (capmark()), or a card waiting for cap room (caphold()/capask())) is URG: it kills the turn's timer, as the turn's own end does,
  # and counts itself in nudged, which turnwait() and turnpicks() read. A trapped signal also cuts short a `wait` this shell runs, so no wait of
  # this shell's own may read its status as a job's (the cards' and other jobs' are subshells, where the trap is not set).
  trap 'nudged=$((${nudged:-0} + 1)); [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null' URG
  # A stop (TERM) ends the turn's timer and the Self-heals upkeep job (upkeepend()); the loop then ends as a TERM ends it.
  trap 'p_inhibit_stop "${inhibitor:-}"' EXIT
  trap 'p_inhibit_stop "${inhibitor:-}"; inhibitor=""; [ -z "${timer:-}" ] || { kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null; timer=""; }; upkeepend; trap - TERM; kill -TERM "$BASHPID"' TERM
  speedretry
  [ -n "$OWN" ] || [ -z "$RAN" ] || FOLLOW=$serve; for p in upnext.jq judgelines.jq ranlines.jq linkslive.jq mutants.jq misses.jq; do jqran p "$p" || exit 1; done # the jq program files its picks and cards run, read once at RAN (jqran(), lib/paths.sh)
  if [ -n "$ONLY" ] && [ -z "$serve" ]; then [ "$left" -le 0 ] || lim=$left; left=-1; onlyreport; ONLYNAMED=$ONLY; fi
  while :; do
    turnmark open; turnopen # turnmark: each part's seconds, in the turn's line (lib/turns.sh)
    turnmark ended; turnended
    turnmark side; turnside
    turnmark count; turncount
    turnmark restart; [ -z "$old" ] || [ -z "$new" ] || turnrestart
    if pinskips; then # a machine hold's look that runs (prober) and the Self-heals upkeep job (keeper) are waited for, as runends() waits for them; a loop from its checkout short of RESTARTGAP seconds (turnopen()) picks and waits as any turn does: a turn at once (the continue below) would only find its restart not due again, with no wait between
      # A `run` ends here; a card that landed after this turn's push check is owed a push first, as below.
      [ -n "$serve" ] || { pushdecided || continue; break; }
      # A pin, or a checkout's HEAD, first seen to move after this turn began (new is read at its start) is restarted
      # on at the next turn.
      [ -z "$FOLLOW" ] || continue
      enginepin p f || { p=''; f=''; }
      if installed "$p" ro && [ -f "$VERSIONS/$p/conveyor/conveyor.sh" ]; then
        machined "$VERSIONS/$p/conveyor/conveyor.sh" && continue
        echo "conveyor: the pack pins Conveyor commit $p, which has no machine's Conveyor: its cards would pass the machine's cap, pause and room; pin a newer commit" >&2; turnlog; exit 1
      fi
      # Following the plugin's main with no commit taken yet: the loop waits, picking nothing, for take() to take one.
      if [ -n "$p" ] || [ -z "$f" ]; then
        echo "conveyor: the pack pins Conveyor commit ${p:-(none readable)}, which is not installed and verified: run conveyor install <commit>" >&2; turnlog; exit 1
      fi
    fi
    turnmark issues; archiverun; turnask # finished cards' lines leave the live records before the pick reads them (lib/archive.sh); turnask() marks its own parts
    turnmark picks; if [ -n "$asking" ]; then turnpickstep; hb=$?; [ "$hb" = 2 ] || [ "$asking" != 1 ] || [ "$now" != running ] || [ "$building" -ge "$cap" ] || ! { healsharmbatch && { healsselfbatch; :; } || healsselfbatch; } || hb=0; [ "$hb" = 1 ] || continue; fi # an empty turn whose pick inputs did not change makes no pick (pickidle(), lib/turns.sh); the cards the picks started are said at once (turnpickstep(): every count of the cards is counted again); after the pick, a card started or not, with a slot still free: the rule Harm batches files queued harm batch cards (lib/healsharmbatch.sh), then the rule Auto-file self-heals batches queued Self-heals batch cards (lib/healsselfbatch.sh), each step at each such turn; one filed takes one more turn, whose picks (turnpicks(), lib/pick.sh) may start the filed cards, one in each free slot while the cap and the run's card limit (left) allow, a card with no slot left waiting for a later turn; a `run` whose limit is spent picks only retried cards then, and leaves it to a later run
    # Nothing was picked. With none of the loop's cards running and no push under way, the rule Merge PR idle
    # (idlemerge(), lib/push.sh, which checks the rule and the card records) is looked at once every IDLE seconds: a job
    # beside the cards, never counted as one, and given no run lock.
    if [ -n "$serve" ] && [ -z "$nopack" ] && [ -z "$new" ] && [ "$running" = 0 ] && [ -z "$pusher" ] && [ $((SECONDS - gtried)) -ge "$IDLE" ] \
      && { [ -z "$merger" ] || ! p_jobruns "$merger"; }; then
      gtried=$SECONDS; ( idlemerge ) 8>&- < /dev/null & merger=$!
    fi
    # A card that landed after this turn's push check is owed a push no turn has tried: one more turn makes it.
    if runends; then
      pushdecided || continue
      break
    fi
    # The wait (turnwait()) returns at once when a card has already ended; the next turn then counts it as gone.
    # A timer ends the wait too, even with every slot taken, so a push that is owed is tried on time; it is gone
    # again before the cards are next counted. Its length is worked out here, not in the timer: one ended while it
    # still worked that out wrote an error (a broken pipe) into the loop's output, at any turn.
    turnmark wait; { [ "$running" != 0 ] || [ -n "$pusher" ] || [ -n "$waits" ]; } && t=$POLL || t=$IDLE
    sleep "$t" 8>&- & timer=$!
    # The timer is cleared once it is waited for: a wake then kills no other process given its pid.
    turnwait; kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null; timer=''
  done; runfin; turnlog
  if [ -n "$old" ]; then echo "conveyor: this run ends: the pack pins another Conveyor commit; start it again from that commit's install"
  elif [ "$started" = 0 ] && [ -z "$tried" ]; then
    if [ "$cap" = 0 ]; then echo "conveyor: $why; nothing recorded" >&2; exit 1
    elif [ -n "$nocli" ]; then echo "conveyor: $nocli; nothing recorded" >&2; exit 1
    elif [ -n "$mhold" ]; then echo "conveyor: the machine hold stands; nothing recorded" >&2; exit 1; elif [ -n "$bhold" ]; then echo "conveyor: picks paused: $bhold; nothing recorded" >&2; exit 1
    elif [ "$now" = running ]; then echo "conveyor: no issue qualifies; nothing recorded"
    else echo "conveyor: the loop is $now$([[ $now == "paused: free disk"* ]] || echo ' (the control record)'); nothing recorded"; fi
  fi
  ! owed=$(owed) || { echo "conveyor: main (${owed##* }) is not pushed$([ "$owed" = "${batchheld:-}" ] && echo ": $PUSHBATCHWAIT" || echo '; the push line in the card records has the reason')" >&2; exit 1; }
}
