# SPDX-License-Identifier: Apache-2.0
# Stuck-card detection, orphan lookup, and stopping/shutting open cards (stuckcard(), leftin(), endcard(),
# unstick(), freezecard(), shutopen(), shutends()). Moved from lib/run.sh to stay under the 1000-line limit;
# sourced by lib/run.sh.
# A card stuck in flight (#466): open, its worktree line (or, before it, its split check's start line, lib/slices.sh)
# naming its process (pid and start), and either that process gone, or alive with no process of its step for a stall's
# time (below). Its step is the one its last start line begins, else the one after its last line, read past the start
# line of a fit or a lint run (stepline, lib/records.sh), which begins no step of the engine's. A step's process (a session, a review, a test run, a wait at the claim or for the machine or the model API,
# a bug card's run on main's code, the run on main of its failing cases, the repair lane's run or either run of the
# paired benchmark: $CARDS/mainrun/<card> with .unfixed.live, .live, .repair.live, .speed.base.live or .speed.change.live;
# hidden test runs: $CARDS/hiddenrun/<card>.*)
# keeps a live record while it runs, and watch() ends one that makes no progress for
# STUCK seconds; the step then waits REVIEW_PAUSE and runs once more, writing nothing meanwhile. So a card in its build,
# review, fix or test step with no live record, and with no new line and no write to its files for over STUCK and
# REVIEW_PAUSE on both wall and awake clocks, has no process of that step. Prints "<pid>
# <step> gone" or "<pid> <step> stuck"; fails otherwise. With `turn` it reads the records the loop kept
# (turncards()), which can lack the newest line: only a reading from the store (fresh) ends a card. Outside the loop
# (`retry`, `shut`), a process that a signal stopped (ps state T: `kill -STOP`, Ctrl-Z) does no work, so it prints
# "<pid> <step> stopped"; the loop never leaves one stopped (freeze() kills it). With `any` (`shut`), a card whose
# process runs prints "<pid> <step> running" too.
stuckcard() { # <card> [turn | any | retry] [fresh: with turn, the card's records are asked of the store]
  local c=$1 p t s at m f path anchor=$CARDS/$1.awake last seen now
  local compact=false
  [ "${2:-}" != turn ] || [ -n "${3:-}" ] || compact=true
  IFS=$'\t' read -r p t s at < <(if "$compact"; then turncards; else stdb ask card "$c"; fi | jq -rs --arg c "$c" --argjson compact "$compact" "$STEPLINE$PIDLINE"'map(select(.card == $c and .step != "push" and stepline)) as $l
    | ($l | last) as $z | (if $compact then $z | select(.pid != null) else $l | pidline end) as $w
    | select($w != null and all($l[]; .step | IN("landed", "closed", "blocked", "pushed") | not))
    | [$w.pid, $w.started, (if $z.step == "start" then $z.of elif $z.step | IN("build", "fix", "rebase") then "review" elif $z.step == "brief" then "build"
        elif $z.step == "review" then (if $z.result == "GO" then "test" else "fix" end) elif $z.step == "test" then (if $z.result == "fail" then "fix" else "land" end)
        elif $z.step == "github" then (if $z.result == "fail" then "fix" else "land" end)
        else $z.step end), ($z.time | fromdate? // 0)] | @tsv' 2>/dev/null) && [ -n "$p" ] || return 1
  p_alive "$p" "$t" || { echo "$p $s gone"; return 0; }
  [ "${2:-}" = turn ] || [[ $(ps -o stat= -p "$p" 2>/dev/null) != *T* ]] || { echo "$p $s stopped"; return 0; }
  [ "${2:-}" != any ] || { echo "$p $s running"; return 0; }
  [[ $s =~ ^(build|review|fix|test)$ ]] || return 1
  m=$at
  while read -r f path; do
    [[ $path != "$anchor" && $f =~ ^[0-9]+$ ]] && [ "$f" -gt "$m" ] && m=$f
  done < <(p_mtimes "$CARDS/$c" "$CARDS/$c".* "$CARDS/mainrun/$c".* "$CARDS/hiddenrun/$c".* 2>/dev/null)
  now=$(p_awake)
  if [[ -e $CARDS/$c.live || -e $CARDS/mainrun/$c.live || -e $CARDS/mainrun/$c.unfixed.live || -e $CARDS/mainrun/$c.repair.live ||
        -e $CARDS/mainrun/$c.speed.base.live || -e $CARDS/mainrun/$c.speed.change.live ]]; then
    echo "$m $now" > "$anchor"
    return 1
  fi
  if [[ ${2:-} == retry && ! -e $anchor ]]; then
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
# it as <card>.rv, mainrun/<card>.unfixed or .repair, hiddenrun/*) and carry its mark (CONVEYOR_CARDRUN: cardrun(), landbranch()
# in lib/lane.sh). An operator's shell in those folders has none and is never ended; nor is one this process runs under.
leftin() { # <card>
  local c p d up=' ' q=$BASHPID
  c=$(cd "$CARDS" 2>/dev/null && pwd -P) || return 0
  up+=$(LC_ALL=C ps -A -o pid= -o ppid= 2>/dev/null | awk -v q="$q" '{ pp[$1] = $2 } END { while (q > 1 && (q in pp) && n++ < 10000) { printf "%s ", q; q = pp[q] } }') # one ps: one a level cost the end of each try session.sh runs about 0.6 s, 20 levels deep
  p_cwds | while IFS=$'\t' read -r p d; do
    d=${d% (deleted)}; [[ $up != *" $p "* ]] && [[ $d == "$c/$1" || $d == "$c/$1"[/.]* || $d == "$c/mainrun/$1" || $d == "$c/mainrun/$1"[/.]* || $d == "$c/hiddenrun/"* ]] && [ "$(p_env "$p" CONVEYOR_CARDRUN)" = "$1" ] && echo "$p"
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
  # shellcheck disable=SC2034 # ENDELSE is read by turnended() in lib/run.sh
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
# and blocked with OWNSHUT, its work kept; shut() then closes it. A card in its land step is left as it is (shutends()): its change may be going onto main (but one waiting for another part to land, or one whose landing failed and that waits for room under the cap, caphold() in lib/cardland.sh, is ended: no landing of it is under way, and it has filed no follow-ups, as it files them once it has landed; its waitFor is part or cap then). So is one that has begun filing issues (its last start line is of file: the slices of a split, lib/slices.sh), as halt() leaves it: ended there, it would leave some of them open on GitHub, or a split's umbrella not held.
# A card that has filed them and begun its next step is ended as any other. Bug: shut ended a card while it filed the slices of a split, before splitwithdraw() could close the slices it had filed. The card's processes are stopped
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
  elif [[ $2 == land && $w != cap && $w != part ]]; then echo "conveyor: card $1 is in its land step; it is left to land" >&2; return 1
  elif [ "$q" = file ]; then echo "conveyor: card $1 has begun filing its follow-ups or the slices of its issue; it is left to finish" >&2; return 1; fi; echo "$n"
}
