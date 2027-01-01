# SPDX-License-Identifier: Apache-2.0
. "${BASH_SOURCE[0]%/*}/issuereader.sh" || return 1
# Up to the cap in force of cards at once, each launched and waited on here: no panes, no relay, no watcher. Nothing to
# pick does not end the run while a card is in flight: that card may land on a NO-GO and so make its follow-ups
# pickable. A saved list can start work immediately. An empty pick ends a run only on a read begun after
# the run started and its last card ended, so the reader can see that card's follow-ups. While a builder slot is
# free it also asks at least every POLL seconds, so an issue given back by `retry` is taken without a restart and
# without waiting for a card to end. A retried card does not count toward max-cards: once the run has used them up it
# still picks, but retried issues only. A pick that fails while cards are in flight does not end the run under them.
# The loop tries again. A run limited by --only builds every issue of its
# list, however many cards that takes: max-cards is then how many build at once in it (never more than the cap in
# force), not how many it starts. It goes on while an issue of the list waits on a dependency or is held (pick says
# `wait`) and ends once nothing of the list is left to pick or waiting: each one has landed, closed or blocked, or will
# not be picked (it is said at the start). At its start it says which of its issues depend on an open issue outside the
# list (they wait until that closes), are in a dependency cycle, are held (it waits for their release), or will not be
# picked at all (excluded by a rule, kept off by a label, not open). `serve` is the same loop with no end and no
# max-cards: when nothing is in flight and no issue qualifies, or the pick fails, it looks again after IDLE seconds.
# A child of the loop, `run` or `serve`, sees to the push: when the last landed commit is in main
# and origin does not have it, and no push is running, it starts one (push, above) beside the cards, at once for a
# landing it has not tried yet and otherwise once PUSH_RETRY seconds have passed since the last try; but not while the
# last push failed its check on the commit main is at (checkheld(): it would fail the same way). The push is not
# a card: it is not counted against the builder cap. A `run` waits for a push under
# way before it ends (a failed pick does not end it under one either), then exits 1 if a push is still owed. With the
# control record's push rule off (land only, owed()), no push is owed: cards land on main one after another and the
# loop pushes none of them; the Board's Push landed (fulltest()) or Push now (pushnow()) does.
. "${BASH_SOURCE[0]%/*}/runjobs.sh" || return 1
. "${BASH_SOURCE[0]%/*}/runwake.sh" || return 1
tree() { # <pid>: it and every process under it, from the current batch or a single caller's own list
  local rows=${localprocs:-}
  [ -n "$rows" ] || rows=$(p_children) || return 1
  awk -v root="$1" '
    function walk(pid, i) {
      print pid
      for (i = 1; i <= n[pid]; i++) walk(child[pid,i])
    }
    { child[$2,++n[$2]] = $1 }
    END { walk(root) }' <<<"$rows"
}
# (stale(), samecode() and noengine(), the loop's look at whether its code is stale, are in lib/install.sh, beside enginepin().)
# <command...>, run under the card records' lock unless this process is stale: then "stale" (a landing takes the lock, so no
# pick follows one that moved the pin), but not in a release run (relunder()): it goes on, and a "stale" skips turnwait(). Nor in a `serve` that picks on until its restart on the new code (due, turnopen() and turncount(); the restart itself waits for new): the card it picks carries on on the code it started with and the new loop adopts it (turnrestart()), so free slots do not stay empty while the push ends (#1945).
fresh() { if stale && ! relunder && [ -z "${due:-}" ]; then echo stale; else "$@"; fi; }
# The pack's names, at each wake (run()), in run()'s own variables: one that does not read sets nopack to
# why, which holds the push and pick. Why is said when it changes (told), never at every wake: a loop held for
# hours has said it once.
packturn() {
  nopack=''; names 2>/dev/null || { nopack=$(names 2>&1) || :; nopack=${nopack:-conveyor pack: $PACK could not be read}; }
  if [ -n "$nopack" ] && [ "${#PACK_OK[@]}" = 2 ]; then
    nopack+=". No new card will start. A push in progress can use the last valid pack."
  fi
  [ -z "${inpushworker:-}" ] || return 0
  [ "$nopack" = "$told" ] || { told=$nopack; [ -z "$nopack" ] || printf '%s\n' "$nopack" >&2; }
}
# The issues, as a JSON list, of the cards a card on the belt waits on now (its live record's waits, at settle()) that
# `retry` gave back: their lines are out of the card records. Nothing when there are none. The loop picks one of them
# first, even with every slot taken: the cap counts every card that waits on it, and with the belt full of such cards
# it would never be picked. A card that waited once and went on starts nothing past the cap.
# A run with --only takes only the listed ones.
# The loop's cards that wait for their seat's CLI (seatwait(), lib/control.sh: alive, <worktree>.idle standing, their
# live record's cli naming it) whose step starts again in this check: each once the CLI is on PATH and the host's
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
  live | recordask urgent "${ONLY:-null}"
}
# A red main commit whose fix card is not picked yet, or was given back by `retry` (mainred.sh redpick(); not one with lines in the ended list, cardall():
# it ended and was archived, and named first, redpick() picked nothing for good, #1813): prints its commit; nothing when there is none, when a main-red fix
# card of the loop's own in progress does not wait for main, or with --only. While each such card waits for main (mainwait(): live mainWait), only an entry
# holding a case one waits on (issue 1688: a waiting fix card holds back no fix but the one that ends its wait). With the cap reached, the loop picks the fix card
# of that commit (redpick(): REDONLY) in one slot beyond it (issue 612): with every slot held by cards that wait for that fix, nothing would move. One at a time, but for one that ends such a wait; its slot ends with it. The machine's cap applies.
# Below the cap, the loop's picks take that commit's card too (REDONLY, turnpick()), not the oldest entry's: a free slot given to a fix that ends no wait left the one that does to wait for a slot (self-heals entry hec2744eafce5).
redfix() { # <the loop's own cards in progress, card ids one a line>
  local lv reds held
  [ -z "${ONLY:-}" ] && [ -s "$MAINRED" ] || return 0
  held=$(redprune) || return 1 # else it names a commit redpick() starts no card for
  reds=$(jq -c --argjson h "$held" '.reds |= map(select(.sha | IN($h[]) | not))' "$MAINRED") || return 1
  lv=$(live) || return 1
  recordask redfix "$1" <<<"[$reds,$lv]"
}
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
# last that names its process, pid and start (procline: its worktree line or its split check's start line), or none.
CARDPROCJQ=$OPENCARDS'
def procline: map(select((.step == "worktree" or (.step == "start" and .of == "split")) and (.pid | type) == "number" and (.started | type) == "string")) | last | select(.);'
: "$CARDPROCJQ" # Read by setup.sh, control.sh, mainred.sh and testrun.sh.
. "$HERE/lib/gonewt.sh" || return 1 # gonewt(): the worktree of a card whose process is gone, made ready for block() to keep
revive() { # <the loop's own cards, one a line>
  local c n p t step split x hd wt sp st back; shotbasesweep; back=$(restartnowcards); restartnowback "$back" # shotbasesweep(), lib/push.sh: a Before capture's checkout its killed block left; the cards of this project that machine-restart --now stopped; those a stopped look blocked, given back
  local rows
  rows=$(recordask revive </dev/null) || return 1
  while IFS=$'\t' read -r c n p t step split; do
    [ -n "$c" ] && ! grep -qxF "$c" <<<"$1" && ! p_alive "$p" "$t" || continue
    # A card a live `shut` is ending (its mark, shutopen()) is shut's: given back here, the issue the owner shut would
    # be picked again. Read before the read below: shut takes its mark away only once its blocked line is written.
    ! { read -r sp st < "$CARDS/$c.shut" && p_alive "$sp" "$st"; } 2>/dev/null || continue
    # Read again now its process is gone: a card writes its closing line before its process ends, so one that closed
    # since the read above (another process's: a land-branch) is closed, not gone.
    x=$(stdb ask ended "$c") || return 1
    [ "$x" != true ] || continue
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
  done <<<"$rows"
  restartnowdrop "$back"
  revivefiling "$1" # one gone while it filed (lib/gonewt.sh)
}
# A card of the loop: card() in a process of its own, under this one, which writes that process's exit status to
# <cards>/<card>.exit when it ends (128 + N when signal N killed it), so the loop can say why a card that wrote no
# closing line ended (cardgone()). LOOPCARD marks it as the loop's: a step whose seat's CLI stays gone waits for the
# loop to start it again (seatwait(), cliwake()). CONVEYOR_CARDRUN marks what it starts, for retry and shut (leftin()). Its end wakes the loop (wakeloop(), lib/control.sh): a loop that adopted the card (run()) has no job of it to wait on, and with no wake its slot stayed taken until the loop's timer ended. CARDNEW, when set: the commit whose copy it loads before card() (cardon(), copyon(), cardload(): lib/install.sh).
cardrun() { # <card> <issue> <picks the loop has left: below 0 for no limit, which marks the card LOOPFIX (redhere(): only that loop is sure to start the main-red fix card)>
  # Only the loop signals a failed dispatch. A matching card can use stdbrpc's fallback if it outlives the server.
  unset recorddir
  # Card functions pass the socket to stdb_rpc by argument. Keep it out of project commands.
  if [ -n "${CARDNEW:-}" ]; then unset CONVEYOR_STDB_SOCK
  else export -n CONVEYOR_STDB_SOCK; fi
  # shellcheck disable=SC2034 # LOOPCARD is read by seatwait() in lib/control.sh, LOOPFIX by redhere() in lib/mainred.sh
  ( LOOPCARD=1; [ "${3:--1}" -ge 0 ] || LOOPFIX=1; export CONVEYOR_CARDRUN=$1; [ -z "${CARDNEW:-}" ] || cardload "$CARDNEW" "$1" || { echo "conveyor: card $1: its copy of commit $CARDNEW did not load; the card ends before its first step" >&2; exit 1; }; startpicked "$1" "$2" "${issuequeue:+$issues}" ); echo $? > "$CARDS/$1.exit"; wakeloop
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
# Stuck-card detection, orphan lookup, and stopping/shutting open cards live in lib/stuck.sh (size split).
. "${BASH_SOURCE[0]%/*}/stuck.sh" || return 1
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
# loop's own card does, but one in its land step and not waiting, in its GitHub step, or parked on its decision (offcap(); the loop's own parked cards use parkfree()'s limit first). One counts by its worktree line, or its
# split check's start line, naming its process (pid and start), as revive() reads them. Bug: the loop left a
# land-branch card out of the count, and with the cap full started another card beside it. The records are read anew,
# not as the loop kept them (turncards()): the pick counts again under the records' lock (pick(), lib/pickserver.sh),
# where a card that another process started since the loop's count must be seen.
# Prints the ids of the cards it counts, one a line: loop.json names them (turnsay()), so the snapshot does not count
# one again as picked since its write (recordsnow(), commands/snapshot.sh).
cardsother() { # <the loop's own cards, one a line>
  local c n p t s rows parked=0
  rows=$(recordask cardsother </dev/null) || return 1
  for c in $1; do read -r s 2>/dev/null < "$CARDS/$c.nocap" && [ "$s" = decision ] && parked=$((parked + 1)); done
  while IFS=$'\t' read -r c n p t; do
    [ -n "$c" ] && ! grep -qxF -- "$c" <<<"$1" && p_alive "$p" "$t" || continue
    read -r s 2>/dev/null < "$CARDS/$c.nocap" && { [ "$s" = github ] || { [ "$s" = land ] && [ ! -e "$CARDS/$c.idle" ]; } || { [ "$s" = decision ] && parkfree "$cap"; }; } || echo "$c"
  done <<<"$rows"
}
# Wait for the timer, one of the loop's cards (mine), the
# machine hold's look (prober, which runends() waits for), the Self-heals upkeep job (keeper, which
# runends() waits for) or the sort the pick waits for (sorter, healsonce()) ends, at once when one has ended already. The other jobs (take, relfixes, needsask, maintest, idlemerge) never end it:
# A bare wait -n used to return for unrelated jobs and spin the loop.
# Bash retains a finished job's status. A wait on it always returns at once,
# so only include the prober while it runs.
# An adopted card is no job of this shell's;
# wait passes over it. A job that has gone from the shell's job table already (a `jobs` or `wait` took it) is no longer
# found by `wait -n` in bash 5.2: the wait would go on to the timer. So the wait first looks that each of them is alive
# (kill -0), and returns at once when one is not.
# A wake (wakeloop(), lib/control.sh) ends it too: the URG trap run() sets kills the timer and sets nudged, so a wake
# that came after the loop read the control record, and before its timer started, ends the wait at once as well.
# Optional pid arguments are jobs runends() saw live (RUNWAIT), waited on even if they ended before p_jobruns() runs here.
turnwait() {
  local j=("$@") p ended
  [ -z "${nudged:-}${issueready:-}" ] || return 0
  [ -z "${worker:-}" ] || j+=("$worker")
  [ -z "${reader:-}" ] || j+=("$reader")
  [ -z "${scanner:-}" ] || j+=("$scanner")
  [ -z "${batcher:-}" ] || j+=("$batcher")
  for p in "$prober" "${sorter:-}" "${keeper:-}"; do [ -z "$p" ] || ! p_jobruns "$p" || j+=("$p"); done
  # A progress record can interrupt wait even when the run has no starts or retries left.
  while [ -z "${dispatch:-}${nudged:-}${issueready:-}" ]; do
    for p in "$timer" "${j[@]}" "${!mine[@]}"; do kill -0 "$p" 2>/dev/null || return 0; done
    wait -n -p ended "$timer" "${j[@]}" "${!mine[@]}" 2>/dev/null
    [ "$?" -gt 128 ] && [ -z "${ended:-}" ] || break
  done
  if [ "${ended:-}" = "$timer" ]; then tick=1; fi
}
# A foreground run can end only when no pick waits, its jobs have finished and mine is empty.
# A card can exit after turnended() and disappear from the running count before the loop reaps it.
# Sets RUNWAIT to the live prober or keeper pids keeping the run open, so run() passes them to turnwait() and never
# sleeps IDLE when one ends between runends() and turnwait().
runends() {
  RUNWAIT=()
  [ "$running" = 0 ] && [ -z "${!mine[*]}" ] && [ -z "$serve" ] && [ -z "$waits" ] || return 1
  [ -z "$prober" ] || ! p_jobruns "$prober" || RUNWAIT+=("$prober")
  ! upkeeps || RUNWAIT+=("$keeper")
  # Even if the check just ended, dispatch once more with its results before exit.
  [ -z "${checker:-}" ] || RUNWAIT+=("$checker")
  [ -z "${batcher:-}" ] || RUNWAIT+=("$batcher")
  [ -z "${reviver:-}" ] || ! p_jobruns "$reviver" || RUNWAIT+=("$reviver")
  [ -z "${archiver:-}" ] || ! p_jobruns "$archiver" || RUNWAIT+=("$archiver")
  [ ${#RUNWAIT[@]} = 0 ]
}
# Sets due, in run()'s own variables: the script a `serve` restarts on once its code is stale (the pinned commit's
# install, or the checkout's own), so the loop goes on picking on its stale code until it restarts (fresh(),
# turnask(); the restart itself waits for new, turnopen()). Empty when not a `serve`, not stale, while a release run is
# under way (relwait(), lib/pick.sh), or while the pinned commit's install is not there. Set on the maintenance clock
# (turnopen()), and again by a pick that finds stale code (turnpicks(), lib/pick.sh). The loop then
# picks on, as the next one would (#2565).
turndue() {
  local p
  due=''; if [ -n "$serve" ] && stale && ! relunder; then
    if [ -n "$FOLLOW" ]; then due=$HERE/conveyor.sh
    elif enginepin p 2>/dev/null && installed "$p" ro && machined "$VERSIONS/$p/conveyor/conveyor.sh"; then due=$VERSIONS/$p/conveyor/conveyor.sh; fi
  fi; return 0
}
restartready() { [ -z "$FOLLOW" ] || [ "$SECONDS" -ge "$RESTARTGAP" ]; }
restartdue() {
  new=''
  turndue
  if restartready; then new=$due; fi
}
# At turnopen(), in run()'s own variables: the blocked cards with kept work, and the held issues the nightly whole test
# filed, put to the owner as decisions, the auto pass over a new one while auto is on, and the step each answer names
# (needsjob(), lib/needsask.sh): looked at once a minute, a job beside the cards as relfixes() is (asker). In a
# `run`, only the decisions of the questions of its own cards, keeping every card id it asked about (runseen: runasks(),
# lib/needsask.sh): a `run --only` acts on no other issue, and a card shut before the next minute still has its
# open ask-<card> decision closed at the next pass or when `run` exits (askend()).
askjob() {
  [ -z "$nopack" ] && [ $((SECONDS - atried)) -ge "$UPKEEPGAP" ] && { [ -z "$asker" ] || ! p_jobruns "$asker"; } || return 0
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
# At startup and on the maintenance clock, check the script a `serve`
# restarts on (new), the pack (packturn()), the machine hold, the jobs that take a commit and see to a red release run's
# fix cards, the seats' CLIs, the control record (cap, guard, pct, now and why) and the day's spend's file (dayspend).
turnopen() {
  swept=''
  check || return 1
  stdbkeeps || return 1
  pushensure open || return 1
  # A restart stops repeatable upkeep under the docs lock and waits for a review and its filing.
  # No new upkeep starts while a restart is due.
  # turnrestart joins the worker before exec. due: the script (turndue()). A loop from its checkout restarts only once this process has run RESTARTGAP seconds (lib/paths.sh; SECONDS starts again at each exec): till then it picks on, each card on the checkout's new code (cardon()), and pushes, so landings of engine code a few minutes apart make one restart, not one each.
  restartdue
  restartcheck
  if [ -n "${worker:-}" ] && [ -z "$firstturn" ]; then
    # A busy worker cannot drain the pipe. Keep the latest turn without counting it against the next batch.
    if pushbusy; then
      echo "$EPOCHSECONDS" > "$recorddir/pushturn.new" && mv -f "$recorddir/pushturn.new" "$recorddir/pushturn" || return 1
    else
      echo "turn $EPOCHSECONDS" >&"${PUSHWORK[1]}" || return 1
    fi
  fi
  firstturn=''
  packturn
  [ -n "$nopack" ] || { fullreap || :; relpaused || :; } # a full test or release run whose process is gone (fullreap(), lib/fulltest.sh; relpaused(), lib/pick.sh)
  # A pack that follows the plugin's main or its releases: its pushed main, or newest release, is looked at once a minute (take(),
  # lib/install.sh), a job beside the cards, never counted as one and given no run lock. A take wakes the loop
  # to restart unless the commit changes no engine code (stale()).
  if [ -n "$serve" ] && [ -z "$nopack" ] && [ $((SECONDS - ttook)) -ge "$UPKEEPGAP" ] && { [ -z "$taker" ] || ! p_jobruns "$taker"; } \
    && packget plugin.follow f && [ -n "$f" ]; then
    ttook=$SECONDS; ( take ) 8>&- < /dev/null & taker=$!
  fi
  # A red release run's fix cards (relfixes(), lib/fulltest.sh): looked at once a minute, a job beside the
  # cards as take() is; once each has landed and is in the commit release-prep tests (relhead(), lib/push.sh) and no card is open, it starts release-prep again.
  if [ -n "$serve" ] && [ -z "$nopack" ] && [ $((SECONDS - rtried)) -ge "$UPKEEPGAP" ] && { [ -z "$fixer" ] || ! p_jobruns "$fixer"; }; then
    rtried=$SECONDS; ( relfixes ) 8>&- < /dev/null & fixer=$!
  fi
  askjob
  pickcontrol
}
# Both paths have just read the pack. A machine hold or missing CLI stops either pick.
pickcontrol() {
  recordmark=$(dispatchmarks)
  printf -v pickday '%(%F)T' "${CONVEYOR_NOW:-$EPOCHSECONDS}"
  ghblocked='' ruleat=''
  mhold=''; [ -n "$nopack" ] || mhold=$(machineheld)
  [ "$mhold" = "$htold" ] || { htold=$mhold; [ -z "$mhold" ] || echo "conveyor: $mhold" >&2; }
  # The seats and the host's CLIs are worked out once in this shell (clis, its words dropped), so the check below,
  # the pick and the cards the loop starts find them kept (seat, hostclis, seatready).
  if [ -n "$nopack" ]; then
    nocli=''
  else
    clis >/dev/null 2>&1 || :
    nocli=$(clis && codexready) || : # a seat whose CLI is gone, or a reviewer model family that resolves to no model id, holds the pick
  fi
  # The control record, at every wake: the cap in force, the guard's reading (taken here, outside the lock:
  # it may go over the network), and a stop, which ends the loop's own cards in progress.
  # Read in this shell (ctlread), so the loop's subshells and the cards it starts find it kept while it stands.
  why=''; if ctlread 2>/dev/null; then
    ctl=$CTL_V
    if [[ $ctl == *'"mode":"pause"'* && $ctl == *'"pauseUntil":"'* ]]; then
      local pu
      if pu=$(jq -r --arg t "$(clock)" 'select(.mode == "pause" and .signin == null and (.pauseUntil | type) == "string"
        and (try (.pauseUntil | fromdate) catch null) != null and (.pauseUntil | fromdate) <= ($t | fromdate)) | .pauseUntil' <<<"$ctl") && [ -n "$pu" ]; then
        if pu=$(ctllocked pauseexpire) && [ -n "$pu" ]; then
          echo "conveyor: timed pause ended at $pu; resuming" >&2
          if ctlread 2>/dev/null; then ctl=$CTL_V; else ctl=''; why=$(notwhole); fi
        fi
      fi
    fi
  else ctl=''; why=$(notwhole); fi
  # A record that does not read keeps the last cap read; with none read, nothing is picked. One that names no cap
  # has the seed's.
  IFS=, read -r cap guard <<<"$(jq -r --argjson d "$CAP0" '"\(if . == null then "" else .cap // $d end),\(.guard // .guard5h // .codexGuard // .codexGuard5h // "")"' <<<"${ctl:-null}" 2>/dev/null)"
  if [ -n "$cap" ]; then base=$cap; else cap=${base:-0}; fi
  [ -z "$lim" ] || [ "$cap" -le "$lim" ] || cap=$lim
  # The guard reads the account the next card will use (a record that does not read keeps the last one read).
  local guardrow='' binding=''
  pct=''
  if [ -n "$guard" ] || { [ -n "$ctl" ] && guardpoolon "$ctl"; }; then
    guardrow=$(guardread "$ctl" ask)
    pct=$guardrow
    binding=$(jq -r '"\(.window) \(.account)"' <<<"$guardrow")
  fi
  dayspend=$STATE.day; : 2>/dev/null > "$dayspend" || dayspend=''; now=$(DAYNOTE=1 DAYSPENT=$dayspend state "$ctl" "$pct") # dayspend: the file of the day's spend (dayspent(), lib/records.sh: one loop a checkout, under the run lock), emptied here, so the first read after a wake, by its state or by a pick (turnpick() gives it as DAYSPENT) after a rule dayusd set since, is its only one but each pick's commit, which prices the day again under the records' lock (pick(), lib/pickserver.sh); "" for none. DAYNOTE: the daily limit's word on unpriced steps, once per wake (daywhy(), lib/records.sh); guardtell: the guard's hold, in the loop log as it starts and ends (lib/control.sh)
  guardtell "$binding" "$guardrow"
  case $now in
    paused) ruleat=$(jq -r 'select(.signin == null) | .pauseUntil | strings | fromdate' <<<"$ctl") ;;
    "paused by guard") guardclock "$guardrow" ;;
    running)
      machinepauseclock
      if [ -z "$nopack${old:-}${mhold:-}" ] && [ -f "$MAIN/.conveyor/pack-pending.json" ]; then
        packfollow || echo "conveyor: could not land the pending pack fields" >&2
      fi ;;
    "paused by quiet hours"*) ruleat=$(jq -r --arg t "$(clock)" '
      ($t | fromdate) as $s | (($t[:11] + .rules.quiet[6:] + ":00Z") | fromdate) | if . <= $s then . + 86400 else . end' <<<"$ctl") ;;
  esac
  local swline
  swarn=''; [ -n "$nopack" ] || [ -z "$ctl" ] || swarn=$(seatwarns "$ctl")
  if [ "$swarn" != "${stold:-}" ]; then
    stold=$swarn
    while IFS= read -r swline; do [ -z "$swline" ] || echo "conveyor: warning: $swline" >&2; done <<<"$swarn"
  fi
}
# The loop's own cards that ended or that stuckscan found stuck, then, at stop, the loop's other cards. A card
# of the loop whose process ended with no closing line (it was killed, or its shell stopped on an error) is recorded
# blocked, so it is not left open for good and `retry` takes it. Its line and its error output (<worktree>.err, kept
# with it) say why (cardgone()): its last step and action, and its exit status or signal. One stopped mid-batch has its
# own change put back first (gonewt()), or is left open when it cannot be. Its session, review or tests outlive it (no
# longer under it, they are found from the last check's list and by the card's mark in its folders, leftin()) and still use its worktree: they are ended, and gone,
# before block() takes the worktree away. They are stopped, all under them with them, then killed: one that ignores TERM
# never holds the loop, and none starts another on TERM that would outlive it unseen.
turnended() {
  local localprocs=''
  [ "${#mine[@]}" = 0 ] || localprocs=$(p_children) || return 1
  local frozen=() # the processes of an ended card, stopped and then killed
  for p in "${!mine[@]}"; do
    # One alive with no process of its step for STUCK and REVIEW_PAUSE seconds (stuckcard(), #466) is ended and blocked, naming that
    # step, so `retry` can take it.
    if [ -n "${stuck[$p]:-}" ] && kill -0 "$p" 2>/dev/null; then
      gs=${stuck[$p]}
      read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]' 'kids[$p]'
      gone=$(stuckwhy "$gs" stuck)
      endcard "$c" "$n" "$p" "$gs" "$gone" && [ -z "$ENDELSE" ] && echo "conveyor: card $c: $gone; it is blocked, and \`retry $n\` takes issue #$n again"
      wait "$p" 2>/dev/null
      slotended "$c"
      rm -f "$CARDS/$c.exit"; stdbkeeps; continue
    fi
    if kill -0 "$p" 2>/dev/null; then
      # Those of the last list still alive are kept: one killed during this look has none under it to be found.
      kids[$p]=$( { while read -r k t; do [ -n "$k" ] && p_alive "$k" "$t" && echo "$k $t"; done <<<"${kids[$p]:-}"
        for k in $(tree "$p"); do t=$(p_started "$k") && echo "$k $t"; done; } | sort -u)
      continue
    fi
    read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]'
    slotended "$c"
    k=${kids[$p]:-}; unset 'kids[$p]'
    # Its closing line is looked for in the whole lines only: a last line still being written (check() says why)
    # made the whole read fail, and a card that had landed was blocked; its push is the loop's, as for any landing.
    [ "$(stdb ask ended "$c" 2>/dev/null)" = true ] && { rm -f "$CARDS/$c.exit"; continue; }
    gs=$(cardstep "$c"); gone=$(cardgone "$c" "$gs"); rm -f "$CARDS/$c.exit"
    # No line left: `retry` ended it (unstick()) and moved its lines out; a blocked line now would stand alone.
    [ -n "$gs" ] || [ -n "$(stdb ask card "$c" 2>/dev/null)" ] || continue
    # With them, what the card started since that list that still works in its folders with its mark (leftin()), as
    # endcard() ends them: bug, a session it started after the last check ran on beside the card's next one.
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
  if [ "$now" = stopped ] && [ ${#mine[@]} != 0 ]; then
    while read -r p k; do
      [ -n "$p" ] || continue
      # An adopted card is no job of this shell's: wait cannot wait on it, so it is watched until it is gone.
      wait "$p" 2>/dev/null; while kill -0 "$p" 2>/dev/null; do sleep 0.1; done
      read -r c n <<<"${mine[$p]}"; unset 'mine[$p]' 'took[$p]' 'ranon[$p]' 'kids[$p]'
      slotended "$c"
      stoppedback "$c" "$n"
    done < <(for p in "${!mine[@]}"; do echo "$p ${mine[$p]% *}"; done | locked halt)
    stdbkeeps
  fi
}
# In run()'s own variables: the loop's code is stale (old) with no card of its own left, and a loop from its
# checkout has run RESTARTGAP seconds (turnopen()): the run ends, or the loop restarts (run()), once the machine hold's
# look under way (prober) has ended.
pinends() { [ -n "$old" ] && [ "$running" = 0 ] && [ -z "${!mine[*]}" ] && ! pushbusy && restartready; }
# pinends() with no machine hold's look (prober) and no Self-heals upkeep job (keeper) left to wait for, as runends()
# waits for them: run() then picks nothing this check (it ends, restarts or waits for the pinned install), and the stale
# notice (turncount()) says so.
pinskips() { pinends && [ -z "${reviver:-}${archiver:-}${checker:-}${batcher:-}" ] && { [ -z "${prober:-}" ] || ! p_jobruns "$prober"; } && ! upkeeps; }
# The loop's count of the cards, in run()'s own variables (running, idles, building, inuse; others: the cards of
# `land-branch` in building, cardsother()), the machine hold's look, the
# loop's notice that its code is stale (old), and what it says of itself (SAYS, loop.json).
# The count of the loop's cards, in run()'s own variables (running, runcards, building, others, othercards, idles, inuse, rev, tst):
# by turncount() with wake, then after each start in turnpicks() (where building and inuse are local copies) and after
# the picks in turnpickstep() (which refreshes run()'s building and inuse) without wake.
cardsbusy() { # [wake: a card that waits for its seat's CLI or for room under the cap is woken first]
  local p c on='' off='' past pidle marks previous="${landingcards:-} ${waitingland:-}"
  cardsrun
  # An exit since turnended frees no slot for turnpicked until the next dispatch processes it.
  unreaped=$((${#mine[@]} - running))
  othercards=$(cardsother "$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)") || return 1
  others=$(grep -c . <<<"$othercards")
  # The cap counts unreaped cards and all running cards except those that land or are parked on a decision (offcap()).
  # A card that waits for its seat's CLI starts its step again once the host lists the CLI (cliwake()). A card whose landing did not land works again once there is room under the cap (caphold(), lib/cardland.sh), counting active `land-branch` cards (others) too.
  # A stopped loop lets it go too: stop (halt(), in turnended() before this) ended each held card but one that has filed slices, which it leaves to finish, and the stopped loop starts no card that could take its room.
  for p in "${!mine[@]}"; do c=${mine[$p]% *}; grep -qxF -- "$c" <<<"$runcards" || continue; if [ -e "$CARDS/$c.nocap" ]; then off+="$p $c"$'\n'; else on+="$p $c"$'\n'; fi; done
  [ -z "${1:-}" ] || { cliwake "$off$on"; capfree "$off$on" "$cap" "$((others + unreaped))"; }
  read -r past pidle rev tst marks <<<"$(offcap "$off")"
  IFS='|' read -r landingcards waitingland <<<"$marks"
  building=$((running - past + others + unreaped))
  slotrecount "$previous" "$landingcards"
  idles=$(( $(idle "$on") + pidle )) # every waiting card, for the machine's count and loop.json
  # The machine's count (inuse, room()): every card that builds, reviews, tests or lands, the waiting ones left out.
  inuse=$((running - idles)); [ "$inuse" -ge 0 ] || inuse=0
}
# Prints a pick's refusal reason from roomwait() (ROOMWHYF) to stderr once until it changes.
# A restart marker is tracked per marker (RESTARTTOLD), so the same marker prints once even if another refusal
# happens in between, and a new marker logs even with the same reason text.
refusetell() {
  local w='' p='' mk='' idle=${1:-}
  [ ! -s "$ROOMWHYF" ] || w=$(<"$ROOMWHYF") || w=''
  if [ -z "$w" ]; then
    restarting >/dev/null || [ ! -e "$RESTARTTOLD" ] || rm -f "$RESTARTTOLD"
    if [ "$idle" = 1 ] || [ "${TURNEND:-}" = empty ]; then
      [ ! -e "$REFUSETOLD" ] || rm -f "$REFUSETOLD"
    fi
    return 0
  fi
  if [ "$w" = "$RESTARTWHY" ]; then
    p=$(restarting) || { [ ! -e "$RESTARTTOLD" ] || rm -f "$RESTARTTOLD"; return 0; }
    mk=$(jq -er --argjson p "$p" 'objects | select(.pid == $p and (.started | type) == "string" and (.since | type) == "string") | "\(.pid)\t\(.started)\t\(.since)"' "$RESTARTF" 2>/dev/null) || return 0
    if [ "$(cat "$RESTARTTOLD" 2>/dev/null)" = "$mk" ]; then
      if [ "$(cat "$REFUSETOLD" 2>/dev/null)" != "$w" ]; then
        printf '%s\n' "$w" > "$REFUSETOLD.new" && mv -f "$REFUSETOLD.new" "$REFUSETOLD" \
          || { rm -f "$REFUSETOLD.new"; echo "conveyor: $REFUSETOLD could not be written" >&2; }
      fi
      return 0
    fi
    if ! { printf '%s\n' "$mk" > "$RESTARTTOLD.new" && mv -f "$RESTARTTOLD.new" "$RESTARTTOLD"; }; then
      rm -f "$RESTARTTOLD.new"
      echo "conveyor: $RESTARTTOLD could not be written" >&2
      return 0
    fi
  else
    [ "$(cat "$REFUSETOLD" 2>/dev/null)" != "$w" ] || return 0
  fi
  if printf '%s\n' "$w" > "$REFUSETOLD.new" && mv -f "$REFUSETOLD.new" "$REFUSETOLD"; then
    echo "conveyor: $w" >&2
  else
    rm -f "$REFUSETOLD.new"
    echo "conveyor: $REFUSETOLD could not be written" >&2
  fi
}
# Picks after a wake, by run(): none when their inputs did not change (pickidle(), lib/turns.sh), else turnpicks()
# (lib/pick.sh), whose status it returns (1 for none). Once they started a card, what the loop says of itself
# (turnsay()), counted again whole (cardsbusy()): a card can end or start to wait during the picks.
# Bug: only running and cards were counted again, and loop.json said the loop's old building
# and waiting counts beside them.
turnpickstep() {
  local was=$started hb idle=''
  rm -f "$ROOMWHYF"; if pickidle; then hb=1 idle=1; else turnpicks; hb=$?; pickkept "$hb"; fi
  if [ "$started" = "$was" ]; then [ "$hb" != 1 ] || refusetell "$idle"; else rm -f "$ROOMWHYF" "$REFUSETOLD"; cardsbusy; turnsay; fi
  return "$hb"
}
turncount() {
  local p
  waits=''; cardsbusy wake || return 1
  # The machine hold's look (mainred.sh machineprobe()), at most once every POLL seconds (as often as a free loop would pick)
  # while the hold stands: a job beside the cards, never counted as one, and given no run lock; a `run` does not end
  # while it runs (runends()). When its files pass, the loop can pick and the cards can test again.
  # Stop probing once the pin has moved and nothing else holds the loop open (pinends()).
  # Otherwise a failing probe could start again
  # before that exit could see the last one end, so a run whose look kept failing never ended.
  if [ -n "$mhold" ] && [ $((SECONDS - htried)) -ge "$POLL" ] && { [ -z "$prober" ] || ! p_jobruns "$prober"; } && ! pinends; then
    htried=$SECONDS; ( machineprobe ) 8>&- < /dev/null & prober=$!
  fi
  # Looked at again at each check: a commit taken or landed later that brings the engine back to the code the loop runs
  # (the first take after a pin, when the pin's own code was not stale until then, or one that takes a change back)
  # makes it not stale, and the loop picks again (stale() moves RAN to it and says so). A release run under way holds the restart till it ends (relwait(), lib/pick.sh). old: "due" while due is set (the loop may pick on its stale code: turnopen()), so the loop still picks, else "held"; said again as it changes. A loop from its checkout is never held: a checkout that moved on after turnopen() read it sets due here, so the picks go on (fresh()), each card on the checkout's new code (cardon()), but when run() skips the pick (pinskips(): idle, with RESTARTGAP passed), and the notice says nothing new is picked; its restart still waits for new (the push and RESTARTGAP, turnopen()).
  if ! stale || relwait; then old=''
  elif { [ -n "$due" ] || [ -z "$FOLLOW" ] || due=$HERE/conveyor.sh; } && t=$([ -n "$due" ] && echo due || echo held) && [ "$old" != "$t" ]; then
    old=$t; enginepin p f 2>/dev/null || f=''; t=$([ -n "$due" ] && [ -z "$new" ] && ! pinskips && echo "cards are still picked until the restart" || echo "nothing new is picked") # new: restarts before the pick; pinskips: run() skips the pick
    if [ -n "$FOLLOW" ]; then echo "conveyor: the checkout has moved on from this loop's $RAN; $t, and the loop restarts on the checkout's new code once its push is done$([ "$SECONDS" -ge "$RESTARTGAP" ] || echo " and it has run $RESTARTGAP seconds")"
    elif [ -n "$f" ]; then echo "conveyor: $([ -n "$p" ] && echo "the project's engine is now Conveyor commit $p, not this loop's $OWN" || echo "the project follows the plugin's $f and has taken no commit of it on this machine yet"); $t, and the loop $([ -n "$serve" ] && echo "restarts on the project's engine once its push is done" || echo "ends once its cards and push are done")"
    else echo "conveyor: the pack pins another Conveyor commit than this loop's $OWN; $t, and the loop $([ -n "$serve" ] && echo "restarts on the pinned commit once its push is done" || echo "ends once its cards and push are done")"; fi
  fi
  [ -z "$why" ] || [ -z "$old" ] || why+="; the loop $([ -n "$serve" ] && echo "restarts on the $([ -n "$FOLLOW" ] && echo "checkout's new code" || echo "project's Conveyor commit") once its push is done" || echo "ends once its cards and push are done")"; blockhold; turnsay # blockhold: the pause of the picks after cards blocked in a row (lib/blockrun.sh)
  return 0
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

turnsay() { # Write loop.json when the counts or state change, including between starts.
  # building: live cards counted against the cap, excluding slots held for exits. waiting: those left out of the machine's count as they only wait (health()); reviewing and testing: those in their review (with the judge) or test step and not waiting (offcap());
  # running: every card of the loop in progress, waiting or not, in whatever step (the Foreman's count on the belt); cards: their card ids (cardsrun()), so the snapshot tells one landed since this check from one landed before it.
  # others: the ids of the `land-branch` cards building counts (cardsother()), so the snapshot does not count one again (recordsnow(), commands/snapshot.sh).
  # only: the issues of a run limited by --only (ONLY), null for none: such a loop picks no fix card (pick(), lib/pick.sh), which health says.
  # cap: the cap the loop counts at, which a run's own limit (lim) can set below the control record's: the snapshot takes the limit on parked cards from it (offcaps(), pylib/snapshot/livefiles.py).
  turnsleep
  say=$(jq -cn --argjson p "$$" --arg t "$self" --arg s "$now" --arg r "${why:-${issuewhy:-${nocli:-}}}" --arg c "$RAN" --arg h "$([ -n "$OWN" ] || echo "$HERE")" --argjson b "$((building - ${unreaped:-0}))" --argjson w "$idles" \
    --argjson rv "$rev" --argjson ts "$tst" --argjson n "$running" --arg cs "$runcards" --argjson br "$blockrun" --arg bp "$bhold" --argjson o "${ONLY:-null}" \
    --arg oc "${othercards:-}" --argjson since "${restartsince:-null}" --arg wait "${restartwhy:-}" --argjson k "${cap:-null}" \
    '{pid: $p, started: $t, state: $s, reason: (if $r == "" then null else $r end), commit: (if $c == "" then null else $c end), checkout: (if $h == "" then null else $h end), building: $b, waiting: $w, reviewing: $rv, testing: $ts, running: $n, cards: ($cs | split("\n") | map(select(. != "")) | sort), others: ($oc | split("\n") | map(select(. != "")) | sort), blockRun: $br, blockPause: (if $bp == "" then null else $bp end), only: $o, cap: $k}
    + (if $wait == "" then {} else {restart: {since: $since, reason: $wait}} end)')
  [ "$say" = "$said" ] || { printf '%s\n' "$say" > "$SAYS.new" && mv -f "$SAYS.new" "$SAYS" && said=$say; }
}
# What the loop says of itself (SAYS) outside a check (turncount()): its process and the commit a card of it reads as
# it begins a step, to run that step on it (switchcode(), lib/card.sh).
sayself() { # <commit, or ""> <checkout, or "">
  jq -cn --argjson p "$$" --arg t "$self" --arg c "$1" --arg h "$2" '{pid: $p, started: $t, commit: (if $c == "" then null else $c end), checkout: (if $h == "" then null else $h end)}' \
    > "$SAYS.new" 2>/dev/null && mv -f "$SAYS.new" "$SAYS" || rm -f "$SAYS"
}
# The restart on the new code (new), at a check where the loop's code is stale (old), in run()'s own variables; it does
# not return. Join the worker before exec so a push in flight ends before the new worker starts. The worker
# checks turndue() itself, even if the parent is still picking. The cards carry on
# in this same process on the code they started with (its install stays as it is) until their next step, which begins on
# the new code where the card can switch (switchcode(), lib/card.sh), and the new loop adopts them (CONVEYOR_ADOPT, with
# the run lock on fd 8): it counts them against the cap, keeps their claims (their process lives), sees to their ends
# and the push as for its own, and records one whose process ends without a result as blocked. A pin that is not
# installed ends the loop only once nothing of its own runs. A `run` ends then too. They carry on only while this
# process does: a stop of the loop, or of the machine's Conveyor over it (its service's restart too), ends them with all under it (machinestop, lib/machine.sh), and the restart's line says so (#1332). Called by run().
turnrestart() {
  # Keep the review and its filing intact. No new review can start between the check and stopping the reader.
  {
    flock -n 9 || { restartwait "the whole feature review"; turnsay; return; }
    trap '' USR1 USR2
    scanend
    issuesend
  } 9>>"$WHOLE.lock" || exit 1
  pushjoin stop || exit 1
  local localprocs=''
  [ "${#mine[@]}" = 0 ] || localprocs=$(p_children) || exit 1
  # The list of the last check is kept with what runs under each card now: a card killed since then has none under it.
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
  recordend
  trap - USR1 USR2
  # Without its copy of stderr (LOGFD): the new code makes its own, so each restart kept one more, and after some
  # hundreds every card's test runner got fd 255, bash's own.
  CONVEYOR_KIDS=$held CONVEYOR_ADOPT=$(for k in "${!mine[@]}"; do echo "$k ${mine[$k]} ${on[$k]}"; done) exec "$BASH" "$new" serve {LOGFD}>&-
}
# What the loop's pick reads, in run()'s own variables: the urgent and main-red cards, whether it asks (asking) and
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
# TERM to the loop alone does not reach its jobs. Stop keeper under DOCSDRIFT.lock so docs sweeps save their issue
# number; signal batcher with TERM and wait so any in-flight filing finishes healsholdnow() and prints its result.
upkeepend() {
  [ -z "${batcher:-}" ] || ! p_jobruns "$batcher" || kill -TERM "$batcher" 2>/dev/null
  if upkeeps; then
    local d=''
    if exec {d}>>"$DOCSDRIFT.lock" && flock "$d"; then
      ! upkeeps || endall "$keeper"
    else
      echo "conveyor: cannot lock $DOCSDRIFT to stop filing. Waiting for the job to finish." >&2
    fi
    while upkeeps; do wait "$keeper" 2>/dev/null; done
    [ -z "$d" ] || exec {d}>&-
  fi
  [ -z "${batcher:-}" ] || while p_jobruns "$batcher"; do wait "$batcher" 2>/dev/null; done
}
# The Self-heals upkeep job, started by turnask() in a subshell: the steps that change only the Self-heals list, each
# under the list's lock for its writes. Wait for the passes healsrejudgeturn() and healsfixedturn()
# start so no next job runs beside them.
turnupkeep() {
  healsparked "${#took[@]}"
  healsrejudgeturn
  healsfixedturn
  healscheck1203
  healsexpire
  [ "$now" != running ] || healssweep
  wait
}
issuesaved() {
  local data
  # The queue and the open issues waiting for a post-retry read belong to one answer.
  flock -s 6 || return 1
  if [ -s "$ISSUES.retry" ]; then
    [ -z "${issueafter:-}" ] || waits=1
  fi
  # A list saved before the first background read proves no control request predates it.
  issueseen='{}'
  if [ ! -e "$ISSUES" ]; then issuewhy="Waiting for the first list of open issues."
  elif [ -e "$ISSUES.seen" ] && ! issueseen=$(jq -cse 'select(length == 1) | .[0] | objects' "$ISSUES.seen"); then
    issuewhy="Conveyor cannot read the control values saved with the open issues. Waiting for the first readable list."
  elif ! data=$(issueslist); then
    issuewhy="Conveyor cannot read the saved list of open issues. Waiting for the first readable list."
  else
    issues=$data issuequeue=1
    return 0
  fi
  return 1
} 6>>"$ISSUES.lock"
turnask() {
  # Upkeep starts when none runs, no restart is pending, and UPKEEPGAP
  # seconds have gone since the last start (ktried). Picks do not wait for upkeep. A foreground run
  # about to end (runends()) with no job running sweeps the docs (healssweep(), which checks then whatever
  # the minute), so it does not end with a docs sweep ready that a card's drift made after the last job started.
  fudepthcap
  if [ "$(nowof "$ctl")" = '[]' ] && ! upkeeps; then
    if [ -z "${restartsince:-}${due:-}${new:-}" ] && [ $((SECONDS - ${ktried:--1000000})) -ge "$UPKEEPGAP" ]; then
      ktried=$SECONDS
      ( turnupkeep ) 8>&- < /dev/null & jobmark keeper "$!" || return 1
    fi
    if [ -z "${serve-x}" ] && ! upkeeps && runends; then [ "$now" != running ] || { healssweep; swept=1; }; fi
  fi # in the job: until its mark is written, the judge names the way of healing of each open self-heals entry that has none, in the background (healsrejudgeturn()); after a landing, the open entries main now fixes leave the list, in the background (healsfixedturn()); until its mark is written, the dropped entries the check of 3 Dec 2026 found fixed get that check's reasons (healscheck1203()); an entry of the self-heals list that nobody fixed or saw again, but a harm or parked cleanup one (healsexpiry()), leaves it at each job, whether or not the loop can pick; while the loop runs with rules.docsweeps on, an area of the docs list with an open entry, no docs sweep card open and none filed in the last day (healssweptnow()) gets one, between releases
  [ -z "${loopid:-}" ] || issuesstart "$loopid" "$running"
  turneligible || return 1
  # Only an idle bounded run needs the result before its last pick.
  if [ -z "${checker:-}${restartsince:-}" ]; then
    if [ -z "${serve:-}" ] && [ "$running" = 0 ]; then
      issuework
    else
      issuework 8>&- </dev/null & jobmark checker "$!" || return 1
    fi
  fi
  # The sample and the weekly limit reading run beside the loop.
  if [ $((SECONDS - sampled)) -ge "$SAMPLE" ]; then
    sampled=$SECONDS; ( sample "$building" "$cap" "$now" "$mhold" >/dev/null 2>&1 8>&- & )
    [ "$running" = 0 ] || ( reading >/dev/null 2>&1 8>&- & )
  fi
}
turneligible() {
  local lastwhy=${issuewhy:-}
  issuewhy='' issues='' issuequeue='' issueready=''
  asking=''; urgent=''; [ "$cap" -le 0 ] || urgent=$(urgent) || return 1
  red='' redtc=''; [ "$cap" -le 0 ] || { t=$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done); red=$(redfix "$t") || return 1; [ "$building" -lt "$cap" ] || [ -n "$red" ] || redtc=$(redtests "$t") || redtc=''; } # pick.sh redtests(), at the cap only; red below it too: the pick below the cap takes that entry's fix card (REDONLY, turnpick())
  # No card is picked while a session's API-side error is fresh (session(): its session would meet the same outage), nor before the sort (healsonce()), nor in a running loop before GitHub's limit for the account resets (ghwait(), lib/ghlimit.sh): the issues are not asked for then, as a refused ask would end a `run` before the reset.
  # A paused belt (`control pause`) asks as a running one, for the issues, the seats and a machine slot, while a red release lifts the pause for its fix cards and no other hold stands (pauselift(), lib/relfix.sh; pick(), lib/pickserver.sh).
  local ask=$now lift=${ctl:-} over=''; [ "$now" != paused ] || { lift=$(pauselift "${ctl:-}") && ask=$(DAYSPENT=${dayspend:-} state "$lift" "$pct"); } || { lift=${ctl:-}; ask=$now; }
  # At capacity a new now entry may be the only reason to ask. Keep ctl for the guard comparison.
  local latest
  if [ "$building" -ge "$cap" ] && [ "$cap" -gt 0 ]; then latest=$(ctl) || latest=''; fi
  asking=''; if { [ "$building" -lt "$cap" ] || [ -n "$urgent" ] || [ -n "$red" ] || [ -n "$redtc" ] || nowroom "${latest:-}" "$building" "$cap" "${t:-}"; } && { [ -z "$old" ] || [ -n "$due" ]; } && [ -z "$nopack" ] && [ -z "$nocli" ] && [ -z "$mhold" ] && [ -z "$bhold" ]; then
    if apifresh || acctqueueblocked "${ctl:-}" || ! healsonce; then waits=1
    elif [ "$ask" != running ] && { [ "$ask" != "paused by guard" ] || ! { guardoverrideready "$lift" && over=1; }; }; then asking=1
    elif ghwait >/dev/null; then waits=1 ghblocked=1
    else
      # shellcheck disable=SC2034 # turnpicks compares the wake count before each pick.
      ISSUESWOKE=${nudged:-}
      if issuesaved; then
        asking=1
        if [ -n "${issueafter:-}" ] && ! jq -e --argjson after "$issueafter" '.began >= $after and (.wholePending | not)' <<<"$issueseen" >/dev/null; then waits=1; fi
        if [ -n "${reportonly:-}" ]; then onlyreport "$issues"; reportonly=''; fi
        if [ -n "${ONLYNAMED:-}" ]; then
          ONLY=$(jq -ce --argjson n "$ONLYNAMED" 'if .named == $n then .parts | arrays else $n end' <<<"$issueseen") || return 1
        fi
      else waits=1
      fi
    fi
  fi
  if [ -z "${1:-}" ] && [ -z "$asking$issuewhy" ] && [ "$now" = running ] && [ -z "$nopack" ] && ! ghwait >/dev/null && issuesaved; then
    nowclosed "${ctl:-}" "$issues" "$issueseen"
  fi
  if [ "$lastwhy" != "$issuewhy" ]; then
    [ -z "$issuewhy" ] || echo "conveyor: $issuewhy" >&2
    turnsay
  fi
  # The accounts of the seats the record keeps for an open issue (`control card`) are asked for too, outside the lock:
  # pick holds that issue's card alone while one is at the guard (cardheld(), lib/pick.sh); the queue goes on.
  [ "$asking" != 1 ] || { [ "$ask" != running ] && [ "$ask" != "paused by guard" ]; } || { [ -z "$guard" ] && ! guardpoolon "$ctl"; } || [ -z "$issues" ] \
    || for n in $(seatissues "$ctl" "$issues"); do
      guardclock "$(SEATCARD=$n guardread "$ctl" ask)"
    done
  # The machine's count of this project's cards (room()): those in review or in their Test step count, as the
  # machine's cap is over every card that builds, reviews or tests; the waiting ones are left out as here, and no card
  # of it waits for a slot when it asks for none.
  # shellcheck disable=SC2034 # RUNNING is read by room() and slotput, from lib/pick.sh
  RUNNING=$inuse
  slotupdate "$([ "$asking" = 1 ] && { [ "$ask" = running ] || [ -n "$over" ]; } && echo 1)"
}
slotupdate() {
  # A card that waits for a machine slot to work again (roomheld, capfree()) asks for one also when no pick does.
  if ! slotturn "$inuse" "${1:-${roomheld:-}}"; then
    echo "conveyor: could not update the machine slot. The loop will try again." >&2
    asking='' waits=1
  fi
}
issuework() {
  # A blocked card whose issue was closed leaves the blocked lists (shut), and the issue leaves the open list this
  # pick reads. Closed is decided from the issue's own state on GitHub, never from its absence in the open
  # list (a filter or --only narrows that). Ask about missing issues on the maintenance clock,
  # in one GraphQL question for each 100 of them (closedissues(), lib/partwait.sh).
  # Keep a closed answer (shuts) for this pass. Without an answer,
  # nothing moves. The shut card ends closed in the card records, so pick does not take its issue from an open list
  # asked before it closed; once it is opened again, a later check gives it back (reopened(), below). The issue leaves
  # ISSUES too, so the sample does not count it queued.
  t=$(blockedissues) || { echo "conveyor: could not list the blocked issues" >&2; return 1; }
  for n in $(closedissues "$(for p in $t; do [ -n "${shuts[$p]:-}" ] || echo "$p"; done)" "$([ "$asking" != 1 ] || [ "$now" != running ] || printf '%s' "$issues")"); do shuts[$n]=1; done
  if [ ${#shuts[@]} != 0 ]; then
    t=$(printf '%s\n' "${!shuts[@]}" | jq -cs .)
    [ -z "$issues" ] || issues=$(issueswithout "$t" <<<"$issues")
    issuesdrop "$t" || echo "conveyor: could not remove shut issues from $ISSUES" >&2
    ! locked shut "$t" || shuts=(); stdbkeeps
  fi
  # A shut card's issue opened again is given back as `retry` gives it.
  [ "$asking" != 1 ] || [ -z "$issues" ] || reopened "$issues"
  # So is a card stopped for the owner's yes whose issue has an approval line added since (approved()).
  [ "$asking" != 1 ] || [ -z "$issues" ] || approved "$issues"
  # So is a card blocked by a session that never began its work, or that the model API refused at each try, once a check session starts (startagain()).
  [ "$asking" != 1 ] || [ -z "$issues" ] || startagain "$issues"
  redstale # A main-red fix card blocked with no change closes once newer fix cards on the belt hold each of its cases (bugproof.sh).
}
# Pick when the loop asks (asking), and track a card it starts in mine.
# Its status is 0 when it started a card, 1 when it started none (why: TURNWHY), and 2 when the pick found the loop's code stale (the next check says so, and stops picking unless its restart is due: due, turnopen()).
# shellcheck disable=SC2034 # TURNWHY is read by turnpicks() in lib/pick.sh
turnpick() {
  local pickat=${EPOCHREALTIME/[.,]/}
  local TURNBUILDING=$building TURNOTHER=${others:-} TURNOWN TURNOFF=${landingcards:-} mode='' p
  local pickentries=${pickentries:-} pickfarrows=${pickfarrows:-} NOWSEEN
  TURNWHY=none picked=''
  [ "$asking" = 1 ] || return 1
  pickslost || return 1
  TURNOWN=${runcards-$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)}
  [ "$left" != 0 ] || mode=retried
  turnchoice "$mode" "$pct" "${running:-}" || { picklost=1; pickslost; return 1; }
  case $picked in
    stale) return 2 ;;
    wait) waits=1; return 1 ;;
    empty) releases=(); TURNWHY=empty; return 1 ;;
    '') return 1 ;;
  esac
  read -r c n again <<<"$picked"
  local choice=${EPOCHREALTIME/[.,]/} kind at
  read -r kind at _ <<<"${releases[0]:-}"
  releases=("${releases[@]:1}")
  # The pick may have written the control record (adopt()): read again in this shell, so the card starts with it kept and does not check it again at each of its reads (#1542).
  local CTL_V; ctlread 2>/dev/null || :
  local on; on=$(cardon); DAYSPENT='' TURNBUILDING='' TURNOTHER='' CARDCTL=$ctl CARDNEW=$([ "$on" = "$RAN" ] && [ -z "${RANCOPY:-}" ] || echo "$on") cardrun "$c" "$n" "$left" & mine[$!]="$c $n"; ranon[$!]=$on # DAYSPENT: the picks held the day's spend (turnopen()); the card reads its own, as the loop's is old long before it ends
  dispatchlog start "$c" "${kind:-${eventkind:-pick}}" "${at:-${eventat:-$pickat}}" "$choice"
  [ "$again" = true ] || left=$((left - 1)); started=$((started + 1))
}
# Before a foreground `run` exits its loop (at runends() or pinskips()): sweeps ready docs drift once if turnask() did
# not already sweep this check (e.g. upkeep ended during the issue read, or pinskips() broke before turnask()), then
# closes open ask-<card> ledger decisions for cards this run tracked (askend()).
runfin() {
  # The last card can park findings after the last timer check, even with starts left.
  if [ "$now" = running ] && [ -z "$old$nopack" ]; then
    healsharmbatch final
    healsselfbatch final
  fi
  [ -n "${swept:-}" ] || [ "$now" != running ] || [ -n "$nopack" ] || healssweep
  askend
  if [ -n "$old" ]; then echo "conveyor: this run ends: the pack pins another Conveyor commit; start it again from that commit's install"
  elif [ "$started" = 0 ] && { [ -z "$tried" ] || [ "$triedat" -lt "$pushsince" ]; }; then
    if [ "$cap" = 0 ]; then echo "conveyor: $why; nothing recorded" >&2; exit 1
    elif [ -n "$nocli" ]; then echo "conveyor: $nocli; nothing recorded" >&2; exit 1
    elif [ -n "$mhold" ]; then echo "conveyor: the machine hold stands; nothing recorded" >&2; exit 1; elif [ -n "$bhold" ]; then echo "conveyor: picks paused: $bhold; nothing recorded" >&2; exit 1
    elif [ "$now" = running ]; then echo "conveyor: no issue qualifies; nothing recorded"
    else echo "conveyor: the loop is $now$([[ $now == "paused: free disk"* ]] || echo ' (the control record)'); nothing recorded"; fi
  fi
  if ! runpushed "$batchheld"; then
    [ -e "$recorddir/failed" ] || exit 1
    recordretry
    runpushed "$batchheld" || exit 1
  fi
}
pushensure() { # <open or event>
  if [ -n "${worker:-}" ] && ! kill -0 "$worker" 2>/dev/null; then
    echo "conveyor: the push worker exited unexpectedly. The loop starts it again." >&2
    pushstart || return 1
    # Skip the turn message only on open. An event must leave the next wake eligible.
    if [ "$1" = open ]; then firstturn=1; fi
  fi
}
runtraps() {
  # The private record server sends USR1 for records and USR2 for any other watched file. It stops before exec.
  trap 'if [ "$left" != 0 ] || [ -s "$RETRIED" ]; then dispatch=1; [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null; fi' USR1
  trap 'dispatch=1; [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null' USR2
  # A landing uses WINCH like the issue reader. dispatchready checks which cards released a slot.
  # Control, retry, queue and card wakes (wakeloop(), lib/control.sh) send URG. It kills the timer
  # and counts itself in nudged, which turnwait() and turnpicks() read. A trapped signal also cuts short a `wait` this shell runs, so no wait of
  # this shell's own may read its status as a job's (the cards' and other jobs' are subshells, where the trap is not set).
  trap 'issueready=1; [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null' WINCH
  trap 'nudged=$((${nudged:-0} + 1)); pushwake; [ -z "${reader:-}" ] || kill -URG "$reader" 2>/dev/null; [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null' URG
  # A stop (TERM) ends the loop's timer and the Self-heals upkeep job (upkeepend()); the loop then ends as a TERM ends it.
  trap 'p_inhibit_stop "${inhibitor:-}"; issuesend; scanend; [ -z "${checker:-}" ] || ! p_jobruns "$checker" || endall "$checker"; recordend' EXIT
  trap 'p_inhibit_stop "${inhibitor:-}"; inhibitor=""; [ -z "${timer:-}" ] || { kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null; timer=""; }; issuesend; upkeepend; trap - TERM; kill -TERM "$BASHPID"' TERM
}
dispatchclock() {
  local day at=${CONVEYOR_NOW:-$EPOCHSECONDS}
  printf -v day '%(%F)T' "$at"
  if [ -n "$ghblocked" ] && ! ghwait >/dev/null; then
    ghblocked=''
    [ -z "$reader" ] || kill -URG "$reader"
    return 0
  fi
  [ "$day" != "$pickday" ] || { [ -n "$ruleat" ] && [ "$at" -ge "$ruleat" ]; }
}
# Keep the original upkeep deadline across wakes. A quiet tick checks only the pick inputs.
runpause() {
  local tick
  { [ "$running" != 0 ] || pushbusy || [ -n "$waits" ]; } && t=$POLL || t=$IDLE
  jobtimer "$turnstart" "$deadline" '' "$lostat" "$reviver" "$scanat" "$scanner" "$archiveat" "$archiver" \
    "$((ktried + UPKEEPGAP))" "$keeper" "$((stried + UPKEEPGAP))" "$surveyor" \
    "$((mtried + UPKEEPGAP))" "$tester" \
    "$((utried + UPKEEPGAP))" '' \
    "$((gtried + UPKEEPGAP))" "$merger" "$((atried + UPKEEPGAP))" "$asker" \
    "$((rtried + UPKEEPGAP))" "$fixer" "$((ttook + UPKEEPGAP))" "$taker"
  deadline=$((SECONDS + t))
  while :; do
    tick=''
    sleep 1 8>&- & timer=$!
    turnwait "${RUNWAIT[@]}"
    kill "$timer" 2>/dev/null
    wait "$timer" 2>/dev/null
    timer=''
    [ -n "$tick" ] && [ -z "$nudged$issueready" ] && [ "$SECONDS" -lt "$deadline" ] || break
    if dispatchready mine "$landingcards" "$recordmark"; then dispatch=1; break; fi
  done
}
runlock() {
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
  # Said now (sayself()), for a card it adopted that begins a step before its first check: the commit read as its files loaded (RAN), which a checkout's HEAD can move past, not the one the loop before it restarted on (turnrestart()).
  self=$(p_started $$); sayself "$RAN" "$([ -n "$OWN" ] || echo "$HERE")"; exec {sl}>&-
  resumeactions
}
runaccel() {
  [ ! -f "$HERE/tools/sh-accel/load.sh" ] || . "$HERE/tools/sh-accel/load.sh" --startup "${CONVEYOR_TEST_CASE_ID:+--test-cmds}"
}
run() { # [max-cards] [serve]
  # Otherwise cardrun can unset our local and expose the socket inherited across exec.
  unset CONVEYOR_STDB_SOCK
  runaccel
  local inhibitor='' inhibitfailed=''
  local utried=-1000000
  local loopid=$BASHPID reader='' issuewhy='' issuequeue='' issueready='' issueseen reportonly='' issueafter=''
  local left=${1:--1} serve=${2:-} cap base='' picked picklost=1 running building idles started=0 c n again timer worker='' pushwoke='' tried='' batchheld='' ctl pct now='' p k lim='' waits sampled=-1000000 guard issues='' asking urgent red
  local redtc why say said='' old='' nopack told='' nocli self adopt='' held='' new due='' t tester='' mtried=-1000000 stried=-1000000 taker='' ttook=-1000000 f sorter='' nudged='' runcards='' runseen='' swept=''
  local dayspend='' blockrun='[]' bhold='' mhold htold='' swarn='' stold='' prober='' htried=-1000000 gone gs merger='' gtried=-1000000 keeper='' ktried=-1000000 fixer='' rtried=-1000000 asker='' atried=-1000000
  local landingcards='' others=0 othercards='' # the loop's count of the land-branch cards in building (turncount()), which its pick counts again (turnpick()), and their ids (loop.json's others)
  local inuse hb rev tst unreaped=0 roomheld='' # roomheld: a card waits for the machine's yes (capfree())
  local scanner='' reviver='' archiver='' surveyor='' checker='' scanat=0 lostat=0 archiveat=''
  : "$tester" "$surveyor" "$pushwoke" # Read by turnside in runjobs.sh and pushwake in runwake.sh.
  local -A stuck=()
  # The loop's own cards in progress: pid -> "card issue"; took: those it adopted at its start -> the commit they run;
  # ranon: those it started -> the commit it ran then (RAN), which stays theirs when a commit with no engine code
  # moves RAN on (samecode()); kids: a card's processes at the last check, as "<pid> <started>" lines; at a restart,
  # the list the loop before it took just before it restarted (CONVEYOR_KIDS), so a card that ends before this loop's
  # first check still has its review and tests ended before its worktree goes.
  local -A mine=() took=() ranon=() kids=() shuts=(); local -a RUNWAIT=(); RANCOPY=$(copyon) # RANCOPY: the cards' copies of RAN (lib/install.sh)
  runlock || return 1
  pricesmigrate || echo "conveyor: the machine's list of model prices was not made from the projects' packs: each pack's prices still count, and the next start tries again" >&2
  # The cards in flight of the loop this one restarted from, as "<pid> <card> <issue> <commit>" lines: still this
  # process's children, running the code they started on. They are this loop's own cards from here on.
  while read -r p c n k; do [ -z "$p" ] || { mine[$p]="$c $n"; took[$p]=$k; }; done <<<"$adopt"
  while read -r p k t; do [ -z "$p" ] || [ -z "${took[$p]:-}" ] || kids[$p]+="$k $t"$'\n'; done <<<"$held"
  # A push record a loop killed during its push left stays, for health to show it stale, until the next push writes its own (pushended(), lib/push.sh).
  sessionsweep || exit 1
  codesweep # the copies of cards no longer in flight (cardload(), lib/install.sh)
  locked nightlyask || : # one Needs you note when the nightly run is off in a record from before the rule (lib/control.sh)
  runtraps
  local CONVEYOR_STDB_SOCK recordtried='' failures=0
  recorddir=$(mktemp -d /tmp/conveyor-records.XXXXXXXX) || exit 1
  export CONVEYOR_STDB_SOCK=$recorddir/sock
  recordstart || recordfault "The record server failed to start. No card picked."
  rm -f "$ST/record.error" "$ST/testpasses.tsv" "$ST/testlines.tsv" || exit 1
  speedretry
  [ -n "$OWN" ] || [ -z "$RAN" ] || FOLLOW=$serve; for p in judgelines.jq linkslive.jq misses.jq; do jqran p "$p" || exit 1; done # the jq program files its picks and cards run, read once at RAN (jqran(), lib/paths.sh)
  if [ -n "$ONLY" ] && [ -z "$serve" ]; then
    [ "$left" -le 0 ] || lim=$left
    left=-1 ONLYNAMED=$ONLY
    if ghwait >/dev/null; then onlyreport "$issues"; else reportonly=1; fi
  fi
  local pushsince=$SECONDS triedat=0 firstturn=1 dispatch='' deadline='' turnstart recordmark='' ruleat='' ghblocked='' pickday=''
  local eventkind=run eventat releases=() waitingland='' failed
  local batcher='' btried=-1000000
  local restartwhy='' restartsince='' checkerstart batcherstart reviverstart archiverstart keeperstart
  pushstart || exit 1
  while :; do
    eventat=${EPOCHREALTIME/[.,]/}
    dispatch='' nudged='' issueready='' waits='' stuck=() TURNEND=nopick
    [ -z "${!mine[*]}" ] || issueafter=''
    if ! dispatchpick; then
      dispatchretry "$failed"
      continue
    fi
    failures=0 recordtried=''
    runends && break
    # A busy stream of wakes cannot move the maintenance deadline.
    if [ -n "$deadline" ] && (( SECONDS >= deadline )); then
      eventkind=timer
    else
      runpause
      if dispatchready mine "$landingcards" "$recordmark" || [ -n "$nudged$issueready" ]; then
        eventkind=wake
      elif (( SECONDS >= deadline )); then
        eventkind=timer
      else
        eventkind=job
      fi
    fi
  done
  scanend
  issuesend
  pushjoin finish && pushread || exit 1
  runfin
}
