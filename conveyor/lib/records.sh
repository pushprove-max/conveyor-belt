# SPDX-License-Identifier: Apache-2.0
# `pick --dry` writes nothing, so it makes no state folder either; its paths are read from where it was called.
# `install`, `install-service`, `board`, `setup` and `doctor` make none either: they run before a project has one,
# install-service and board for the project they were called from. (Setup's label creation goes through gh_write, which makes the
# folder's privacy/ for its record of what it checked.) `state-dir` names the folder and makes nothing: the review gate
# asks it on a machine Conveyor may not run on. `testmap` and `take stale` only read, for /units, which writes nothing, and the Foreman's start; `testmap build` and `stop` write only beside the pack
# (lib/testmap.sh). `lint` reads the tree of the worktree it was called in (CALLED) and makes no state folder: it changes
# neither that worktree nor its index, though `git add -A` on its index's copy puts the new files' objects in the repository.
# `size --list` reads the worktree it was called in too, and makes no state folder either; nor does `precheck` or `shots`, which a build session runs
# where it may write only in its worktree, its shot outputs and the temporary folders. `tuning` only reads this machine's settings.
# `lane research` makes the lane's folder. Research creation with flags and `lane ask` when it needs a host model
# can also write clis.json and clis.json.lock. `plan` writes only plans/ (lib/planrun.sh). CALLED is the caller's folder.
CALLED=$PWD
# Keeps the cards folder's name, and takes the name kept. One command at a time (the flock) keeps the name it chose
# when no name is kept, and a file that holds no name (an empty one, say) is no name kept: it is replaced, whole,
# never left for a command after a project is added beside to choose another folder by. So two commands that chose
# at one time, on each side of a project being added, both take the name of the one that kept its first, and
# neither writes to a folder the other does not read.
keepcards() {
  [ -z "${CONVEYOR_CARDS:-}" ] || return 0
  local kept
  ( flock 9 && { keptcards "$CARDSNAME" >/dev/null || { printf '%s\n' "${CARDS##*/}" > "$CARDSNAME.$$" && mv -f "$CARDSNAME.$$" "$CARDSNAME"; }; } ) 9>>"$CARDSNAME" \
    && kept=$(keptcards "$CARDSNAME") && CARDS=$(dirname "$MAIN")/$kept
}
{ [[ ${1:-} =~ ^(pick|install|install-service|board|setup|doctor|state-dir|machine|testmap|lint|size|precheck|shots|tuning|plan)$ ]] || [[ "${1:-}:${2:-}" =~ ^(lane:(research|ask)|take:stale)$ ]] || { mkdir -p "${STATE%/*}" && keepcards && mkdir -p "$CARDS" && : >> "$STATE" && : >> "$RETRIED"; }; } && cd "$MAIN" || exit 1

# Every append and every pick holds one flock on the state file itself, so lines never interleave.
# LOCKHELD tells what runs under it that the lock is held (check(), views.sh): a second flock on the file would wait for ever.
# shellcheck disable=SC2034 # read by check() in lib/views.sh
# The archive may have replaced the locked file while this writer waited on its old inode.
recordslock() {
  while flock 9; do
    p_fdis 9 "$STATE" && return 0
    exec 9>>"$STATE" || return 1
  done
  return 1
}
locked() { ( recordslock && LOCKHELD=1 && "$@" ) 9>>"$STATE"; }

# The three issue and merge gates keep the lock until the outside call returns.
recordsgate() {
  while { exec {GHGATEFD}>>"$STATE"; } 2>/dev/null && flock "$GHGATEFD"; do
    p_fdis "$GHGATEFD" "$STATE" && return 0
    exec {GHGATEFD}>&-
  done
  return 1
}
# The longest a pick, or a snapshot's hold of new issues (adopt), may hold that lock, in seconds: every card's record
# writes wait on it, and one jq that did not end there stopped the whole belt, with no word, until it was stopped by hand.
LOCKLIMIT=120
# How long a finished card stays in the live records, in days from its last line, and the most finished cards one
# archive run moves out. Their lines go to the archive (ARCHIVE, below); so do the loop's dispatch lines over ARCHIVE_DAYS
# old (archdispatch()).
# shellcheck disable=SC2034 # read by the archive run (lib/archive.sh)
ARCHIVE_DAYS=2
# shellcheck disable=SC2034 # read by the archive run (lib/archive.sh)
ARCHIVE_BATCH=2000
# locked, for <step>'s work, to LOCKLIMIT seconds. Past it, the work and every process under it are stopped (each
# one holds the lock's file open, and the lock is free only when all of them have ended), the log says which step ran
# out of time, and the status is 124: the step failed, as when it fails on its own. The watch has no stdout (a caller
# that reads the work's output reads to its end) and no lock: neither this one (fd 9) nor the loop's run lock (fd 8),
# which a sleep it leaves behind would hold after the loop is killed.
# LOCKAT is the clock, in microseconds, when the lock was taken: the pick's picked line carries lockSec (lockstamp()).
# shellcheck disable=SC2034 # LOCKHELD: read by check() in lib/views.sh; LOCKAT: read by lockstamp() below
lockedfor() { # <step> <command> [args]
  local step=$1; shift
  ( recordslock || exit 1
    LOCKHELD=1; LOCKAT=${EPOCHREALTIME//[!0-9]/}; "$@" & p=$!
    ( exec > /dev/null 9>&- 8>&-; s=''; trap 'kill "$s" 2>/dev/null; exit 0' TERM; sleep "$LOCKLIMIT" 2> /dev/null & s=$!; wait "$s" || exit 0; trap '' TERM
      echo "conveyor: $step ran out of time: it held the card records' lock for over $LOCKLIMIT s; it is stopped and the lock is free" >&2
      # shellcheck disable=SC2046 # the pids freeze() (lib/runjobs.sh, loaded with lib/run.sh by the pick and the snapshot) prints, one word each
      kill -KILL $(freeze "$p") 2>/dev/null; exit 3 ) & k=$!
    wait "$p"; rc=$?; kill "$k" 2>/dev/null; wait "$k"; [ $? != 3 ] || exit 124; exit "$rc" ) 9>>"$STATE"
}
# <line> with lockSec, the seconds since lockedfor() took the lock (LOCKAT), to the millisecond: the pick's picked line,
# taken as its last write before the lock is free (pickedput(), lib/control.sh; testpick(), lib/testaction.sh; the red
# pick, lib/mainred.sh), so the seconds run to the release. With no lock clock (land-branch's pick takes the lock with
# locked), a clock that is not a number or one later than now, or a line that is not one JSON object, <line> as it is.
lockstamp() { # <line>
  local line=$1
  [ -z "${OVLAHEAD:-}" ] || line=$(jq -c --arg why "$OVLAHEAD" '.overlapAhead = $why' <<<"$line") || return 1
  [ -z "${SERVER_US:-}" ] || line=$(jq -c --argjson us "$SERVER_US" '.serverSec = ($us / 1000000)' <<<"$line") || return 1
  clockstamp "${LOCKAT:-}" '.lockSec = (($us / 1000 | round) / 1000)' "$line"
}
# The review step's clock, in microseconds (REVIEWAT): began() (lib/card.sh) starts it as the review step begins.
reviewclock() { REVIEWAT=${EPOCHREALTIME//[!0-9]/}; }
# <review line> with bookSec: the seconds since began() (lib/card.sh) started the review step (REVIEWAT) outside its
# reviewer's calls (its sec, which already holds a failed first attempt's firstTry.spent.sec: BOTHTRIES in reviewed(),
# lib/reviewretry.sh, so that is not taken off again) and its judge's calls (judge.sec and firstTry.spent.judge.sec: judgecall()), to the millisecond and never below 0 (sec counts whole seconds): the review
# line that reviewlines() (lib/card.sh) and nochange() (lib/followups.sh) write, which `conveyor.sh history reviews` gives. With no review clock, a clock that is not a
# number or one later than now, or a line that is not one JSON object, <review line> as it is.
bookstamp() { # <review line>
  clockstamp "${REVIEWAT:-}" '.bookSec = ([$us / 1e6 - ([.sec, (.judge | objects | .sec), (.firstTry.spent.judge | objects | .sec)] | map(numbers) | add // 0), 0] | max | . * 1000 | round / 1000)' "$1"
}
# <line> with what <jq program> sets from $us, the microseconds since <clock> (an EPOCHREALTIME without its point):
# lockstamp() and bookstamp(). With an empty clock, one that is not a number or one later than now, or a line that is
# not one JSON object, <line> as it is.
clockstamp() { # <clock> <jq program> <line>
  local us
  [[ $1 =~ ^[0-9]+$ ]] && us=$((${EPOCHREALTIME//[!0-9]/} - 10#$1)) && [ "$us" -ge 0 ] \
    && jq -ces --argjson us "$us" "select(length == 1) | .[0] | objects | $2" <<<"$3" 2>/dev/null || printf '%s\n' "$3"
}
# How the engine runs its Python module pylib/<module>.py: `PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.<module>
# <arg>...`, as `python3 -S -m pylib.<module>` runs it (the same sys.argv), but never from the folder the call runs in:
# -m puts that folder first on the path, ahead of PYTHONPATH, so a pylib/ in a project checkout (the cwd of the watch,
# a card's worktree) would run in place of the engine's. -c puts it there as '', taken off before anything is imported
# (sys is built in). Python 3.11's -P does the same, but the engine runs on older Python 3 too. Bug (issue 1756 review).
PYMOD='import sys
if sys.path[:1] == [""]: del sys.path[0]
import runpy; runpy.run_module(sys.argv.pop(1), run_name="__main__", alter_sys=True)'
# The daemon's answer (stdb_rpc -m <module> <sock> <folder> [args], pylib/daemon.py) for stdb(), pyview(), ctlrun()
# (lib/control.sh), claimpy() (lib/claim.sh) and snappy() (commands/snapshot.sh). If no daemon listens on <sock> or
# its user cannot be verified as ours, stdb_rpc returns 69 having sent nothing and read no stdin, and
# the caller's own command (its <n> words: a python3 of its own) runs on <folder> and the args, as with no socket named
# (views' runs on the args alone: pylib.views run on its own takes no folder). So the call still answers while
# CONVEYOR_STDB_SOCK names a socket no daemon listens on. With no command (<n> 0) the 69 is the caller's.
stdbrpc() { # <module> <sock> <n> <the caller's command: n words> <folder> [args]
  local n=$3 rc
  if type -t stdb_rpc >/dev/null; then stdb_rpc -m "$1" "$2" "${@:4+n}"; rc=$?
  else rc=69; fi
  [ "$rc" = 69 ] && [ "$n" -gt 0 ] || return "$rc"
  if [ "$1" = views ]; then "${@:4:n}" "${@:5+n}"; else "${@:4:n}" "${@:4+n}"; fi
}
# The state database (pylib/state.py, run as the module pylib.state, PYMOD above): the only reader and writer of the history files (the card records, the retried
# lines, the declined list, the samples, the limit readings and guard transitions). Every line is appended, and every rewrite written,
# through it, to its table and its file both; every reader asks it, but check() (views.sh), which checks the card
# records file's own bytes.
# -S: it imports the standard library alone, and the site start-up was a fifth of each call's time.
# With CONVEYOR_STDB_SOCK set and CONVEYOR_STDB_DIRECT not, a call asks the daemon on that socket (`state.py --daemon`,
# through the stdb_rpc builtin of tools/sh-accel/) in place of a python3 of its own: the same answer, no process start.
# Where no daemon listens there, the call runs in a python3 of its own (stdbrpc() above).
#
# The answer to one question (`ask <question> <arg>...`, no -o) is kept in the shell that asked (ASKED_V, by the
# question) while the files of the tables it reads are unchanged since (ASKED_K: p_filekey of each, or that it is not
# there, read before the database was asked): each append and rewrite goes to the file too, and the database takes its
# lines from the files alone, so unchanged files get the same answer. A file that changed is asked again; an answer
# that failed is kept no more. A subshell finds what its shell kept: the loop keeps what it and its cards read
# most (stdbkeeps, run()), a card its issue's retried lines (card()), and a waiting card the card records before each
# look (settle()), so their readers, in subshells, ask the database once between two writes, not once each.
declare -A ASKED_K=() ASKED_V=()
stdb() {
  local q k='' t v rc run=(python3 -S -c "$PYMOD" pylib.state)
  [ -d "${CODE:-}" ] || CODE=$HERE # the card's copy, removed by its closing line written in a subshell (codeoff())
  [ -z "${CONVEYOR_STDB_SOCK:-}" ] || [ -n "${CONVEYOR_STDB_DIRECT:-}" ] || run=(stdbrpc state "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}")
  if [ "${1:-}" = ask ] && [ $# -ge 2 ] && [ "$2" != -o ] && [[ " $* " != *" -- "* ]]; then
    case $2 in lines|issue|tail) t=${3:-} ;; pushes) t='cards retried' ;; retriedcard) t=retried ;; samples|limit|declined) t=$2 ;; pickhist|hascard|pickcard) t='' ;; *) t=cards ;; esac
    for t in $t; do
      [[ $t =~ ^(cards|retried|declined|samples|limit)$ ]] || { k=''; break; }
      k+=$(p_filekey "${STATE%/*}/$t.jsonl" || echo "none ${STATE%/*}/$t.jsonl")$'\n'
    done
  fi
  # Only append, rewrite, and pickindex <source> append read stdin. stdb_rpc sends the daemon all the stdin it can read until the answer comes, so
  # each other call gets /dev/null: a caller's stdin (the card list control resume reads line by line) stays unread.
  if [ -z "$k" ]; then
    case ${1:-} in append|rewrite) PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" ;; pickindex) if [ "${3:-}" = append ]; then PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@"; else PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" < /dev/null; fi ;; *) PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" < /dev/null ;; esac
    return
  fi
  printf -v q '%q ' "${@:2}"
  # A table whose file is not there, or empty, holds no line (the database takes its lines from the file): its lines,
  # an issue's, its tail, a card's declines, its readings and its samples are none, asked of no database, and no older
  # answer is kept.
  if [[ $k == 0\ * || $k == none\ * ]]; then
    case $2:$# in lines:3|limit:3|samples:2) unset 'ASKED_K[$q]' 'ASKED_V[$q]'; return 0 ;;
      issue:4|tail:4|declined:5) [[ $4 =~ ^[0-9]+$ ]] && { unset 'ASKED_K[$q]' 'ASKED_V[$q]'; return 0; } ;; esac
  fi
  if [ "$k" != "${ASKED_K[$q]:-}" ]; then
    v=$(PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" < /dev/null && echo .) || { rc=$?; unset 'ASKED_K[$q]' 'ASKED_V[$q]'; printf '%s' "$v" 2>/dev/null; return "$rc"; }
    ASKED_K[$q]=$k ASKED_V[$q]=${v%.}
  fi
  # A reader may stop before the end (a jq given a bad --argjson stops before it reads its input). The service runs
  # with SIGPIPE ignored, so printf then says "write error: Broken pipe", and the loop's log fills with it: say nothing.
  printf '%s' "${ASKED_V[$q]}" 2>/dev/null
}
# Only the loop bounds each question and restarts the server. Matching cards use stdbrpc with direct fallback.
recordask() {
  local rc m run=(python3 -S -c "$PYMOD" pylib.recordserver)
  if [ "$1" != owed ] && m=$(checkedunknown "$STATE.checked"); then set -- "$@" "--unknown=$m"; fi
  if [ -n "${recorddir:-}" ] && [ -n "${CONVEYOR_STDB_SOCK:-}" ]; then
    PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.daemon --ask "$CONVEYOR_STDB_SOCK" "${STATE%/*}" "$@" && return 0
    rc=$?
    [ "$rc" != 69 ] || : > "$recorddir/failed"
  else
    [ -d "${CODE:-}" ] || CODE=$HERE
    [ -z "${CONVEYOR_STDB_SOCK:-}" ] || [ -n "${CONVEYOR_STDB_DIRECT:-}" ] || run=(stdbrpc records "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}")
    PYTHONPATH="$CODE" "${run[@]}" "${STATE%/*}" "$@" && return 0
    rc=$?
    [ "${run[0]}" = stdbrpc ] || return "$rc"
  fi
  echo "conveyor: record server $CONVEYOR_STDB_SOCK failed to answer $1 (exit $rc)" >&2
  return "$rc"
}
# Keep open cards for stuck checks and prime the parent shell's cache for history readers.
stdbkeeps() {
  local a
  TURNOPEN=$(recordask turncards </dev/null) || { unset TURNOPEN; return 1; }
  stdb ask lines cards >/dev/null || return 1
  {
    stdb ask lines declined
    if [ -s "${STATE%/*}/limit.jsonl" ]; then
      while IFS= read -r a; do stdb ask limit "$a"; done < <(printf '\n'; acctnames | jq -r '.[]')
    fi
  } >/dev/null 2>&1
  return 0
}
# The open cards when the loop reads them, updated after writes. Some readers need the whole history.
turncards() {
  if [ "${1:-}" = history ]; then
    ( stdb ask lines cards | skipunknown )
  elif [ "${TURNOPEN+x}" ]; then
    printf '%s\n' "$TURNOPEN"
  else
    recordask turncards </dev/null
  fi
}
# What the readers read (READ, READ_OLD): the state database's whole lines of the card records and of the retried
# lines, or the copy a snapshot or another folder gave in their place. A dry pick (DRYPICK, drypick()) reads the
# files themselves even when its folder is the state folder: the helper would write the database there.
# Read from the records themselves, the lines the last check refused only for a name it does not know are left out
# (skipunknown(), lib/views.sh), as a copy drops them.
recs() { if [ "$READ" = "$STATE" ] && [ -z "${DRYPICK:-}" ]; then ( stdb ask lines cards | skipunknown ); else cat -- "$READ"; fi; }
# The record check (check(), lib/views.sh): each card line on stdin that schema.check() (pylib/schema.py, run as
# `pylib.state <folder> check -`) refuses, as `<line number> TAB <field> TAB <kind>`, kind unknown or bad. Fails only
# when the check could not run.
reccheck() {
  [ -d "${CODE:-}" ] || CODE=$HERE
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.state "${STATE%/*}" check -
}
# The sum of the record check's rules (pylib/schema.py and the types it reads them by, pylib/jsontype.py), as cksum
# prints it: what checkpart() keeps in the checked file, so an engine copy of other rules checks the records again.
# Fails, printing nothing, when either file cannot be read.
checkver() {
  [ -d "${CODE:-}" ] || CODE=$HERE
  local s
  s=$(cat -- "$CODE/pylib/schema.py" "$CODE/pylib/jsontype.py") && printf '%s\n' "$s" | cksum
}
# The checked file's count, newest time and line numbers of the lines the check refused only for a name it does not
# know (checkpart(), lib/views.sh), as `<count> <newest: a JSON text, or null> <lines: comma-separated, or nothing>`;
# nothing when its second line is not one checkpart() writes with this check's rules (<sum>: checkver()).
CHECKEDMETA='^\{"check":"([0-9]+ [0-9]+)","unknown":\{"count":([0-9]+),"newest":(null|"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"),"lines":\[([1-9][0-9]*(,[1-9][0-9]*)*)?\]\}\}$'
checkedunknown() { # <checked file> [<sum>]: without a sum, just the line numbers, if any
  local meta=''
  { { read -r _; read -r meta; } < "$1"; } 2>/dev/null
  [[ $meta =~ $CHECKEDMETA ]] || return 1
  if [ $# = 1 ]; then
    [ -n "${BASH_REMATCH[4]}" ] && [ "${BASH_REMATCH[1]}" = "$(checkver)" ] && printf '%s' "${BASH_REMATCH[4]}"
  else
    [ "${BASH_REMATCH[1]}" = "$2" ] && echo "${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
  fi
}
# The card records on stdin (a reader of $STATE itself: recs(), turncards history), less the lines the last check of them
# ($STATE.checked) refused only for a name it does not know, as a reader of a copy drops them (check(), lib/views.sh).
# A line it names is dropped only while this check still calls it unknown: a rewrite since (`retry`, a put-back) moves
# lines, and the next check names them again. With none named, stdin passes as it is. A reader that stops early
# (turncards history | head) gets no "Broken pipe" line in the log, as from stdb.
skipunknown() {
  local m all pick nums drop
  m=$(checkedunknown "$STATE.checked") || { cat 2>/dev/null; return; }
  all=$(cat; echo .) || return 1; all=${all%.}
  pick='BEGIN { split(l, a, ","); for (i in a) s[a[i]] } FNR in s'
  nums=$(printf '%s' "$all" | awk -v l="$m" "$pick { print FNR }") \
    && drop=$(printf '%s' "$all" | awk -v l="$m" "$pick" | reccheck \
      | awk -F'\t' 'NR == FNR { n[FNR] = $1; next } $3 == "unknown" { print n[$1] }' <(printf '%s\n' "$nums") -) || return 1
  # Both writers stay silent when the reader stops early (stdb, above): the 2>/dev/null at the end is awk's only.
  printf '%s' "$all" 2>/dev/null | awk 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$drop") - 2>/dev/null
}
olds() { if [ "$READ_OLD" = "$RETRIED" ] && [ -z "${DRYPICK:-}" ]; then stdb ask lines retried; else cat -- "$READ_OLD"; fi; }
# True when picks read the live state files and may use state.db's pick history index without opening retried.jsonl or ended.jsonl.
pickhist_live() { [ -z "${UPREC:-}" ] && [ -z "${DRYPICK:-}" ] && [ "$READ" = "$STATE" ] && [ "$READ_OLD" = "$RETRIED" ] && [ -z "${READ_ENDED:-}" ]; }
pickretried() { if pickhist_live; then stdb ask pickhist retried; else olds; fi; }
pickended() { if pickhist_live; then stdb ask pickhist ended; else endedrecs; fi; }
# The lines of finished cards moved out of the live records: one gzip file a month, cards-YYYY-MM.jsonl.gz, each run
# a gzip member appended to it. archrecs prints them, oldest month first and each file's members in order; allrecs
# prints them and then the live records (recs). Only the all-time totals (the snapshot's cost, tokens, metrics and
# history: archrows(), lib/snapshot.sh) and the review lines of `conveyor.sh pitfalls` (pitfallgroups(),
# lib/pitfalls.sh) read allrecs, never a step under the card records' lock. cardarch() in lib/dwopen.sh reads the
# months a card needs with archsince(). willcheck() reads past findings with stdb findings, which indexes new
# archive members in state.db. Given a file of the archive files' keys
# (p_filekey) as the snapshot's copy took them, under the lock an archive run writes them under (snapcopy(),
# lib/snapshot.sh), it prints those files to those sizes only (a member appended since holds lines the copy holds),
# or whole one of another inode than its key's (written whole since, a set-aside record put back in it: qarchput()).
ARCHIVE=${STATE%/*}/archive
# shellcheck disable=SC2120 # archrows() in lib/snapshot.sh passes the keys
archrecs() { # [<the archive files' keys>]
  local f s i j
  if [ -n "${1:-}" ]; then
    while read -r s _ _ i f; do read -r _ _ _ j _ < <(p_filekey "$f") || j=''; if [ "$j" = "$i" ]; then head -c "$s" -- "$f" | gzip -dc; else gzip -dc -- "$f"; fi || return 1; done < "$1"; return
  fi
  for f in "$ARCHIVE"/cards-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do [ ! -e "$f" ] || gzip -dc -- "$f" || return 1; done
}
allrecs() { archrecs && recs; }
# The archive's lines of <kind> (cards: the card records', or retried) in its files of month <YYYY-MM> and later,
# oldest month first. A card's lines go to the month of its last line, so a line of that month or later is in one of
# them. The review index (pylib/reviewindex.py) uses the same month boundary.
archsince() { # <cards|retried> <YYYY-MM>
  local f m
  for f in "$ARCHIVE/$1"-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do
    m=${f##*/"$1"-}; m=${m%.jsonl.gz}
    [ ! -e "$f" ] || [[ $m < $2 ]] || gzip -dc -- "$f" || return 1
  done
}
# The landed list: one line a landed card, `<card> TAB <issue> TAB <sha> TAB <time>`, kept live when the card's lines
# go to the archive. landedall prints it (nothing when there is none). The pick (upnext(), lib/pick.sh) and adopted()
# (landedissues(), lib/control.sh) read it beside the live records' landed lines, so an archived issue stays landed.
LANDEDTSV=${STATE%/*}/landed.tsv
landedall() { [ ! -e "$LANDEDTSV" ] || cat -- "$LANDEDTSV"; }
# The ended list: the end lines of each card whose lines went to the archive (ENDSEL, lib/archive.sh: its picked,
# landed, relnotes, pushed, issue, closed, blocked, split and amend lines, and those that name follow-ups), and its test lines as the Tests
# page reads them (ENDTEST), kept live. endedrecs prints it (nothing when there is none; in a snapshot, the copy
# snapcopy() took with the records', READ_ENDED). The readers that ask whether a card or an issue ended read it beside
# the live records: the pick (upnext(), lib/pick.sh), the Tests page's pick and its history (testpick(),
# lib/testaction.sh; testlines(), lib/testfiles.sh), the facts of Judge and Explain the slowdown (testfacts() and
# tachanges(), lib/testaction.sh), umbrellas() (lib/slices.sh), reopened() and retry
# (lib/issues.sh), and, through cardall, the main-red fix cards (lib/mainred.sh, lib/redfix.sh, lib/bugproof.sh), the
# land-branch command (slicetake(), lib/lane.sh) and File on GitHub (cardissue(), lib/testaction.sh). A retry moves its
# card's lines from it to the retried file, as from the records (moveout()).
ENDED=$ARCHIVE/ended.jsonl
endedrecs() { local f=${READ_ENDED:-$ENDED}; [ ! -e "$f" ] || cat -- "$f"; }
# The lines of <card>: those of the ended list (older: its lines went to the archive), then those of the card records
# (a line the archive run read after it chose the card stays live). A line of the list begins with its card, as jq -c
# writes it.
cardall() { # <card>
  # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
  ( endedrecs | grep -F "{\"card\":\"$1\"," || [ $? = 1 ] ) && stdb ask card "$1"
}
# Of the cards on the input (one a line), those with a line in the ended list or the card records (as cardall()), as a
# JSON array: one read of each for all of them, not one cardall() each (95 cards took 5 s of each main-red pick, #2562).
cardsseen() {
  local ids=() cids=() o=() eo=() h=() e c i
  mapfile -t ids
  for c in "${ids[@]}"; do [ -z "$c" ] || cids+=("$c"); done
  [ ${#cids[@]} != 0 ] || { echo '[]'; return 0; }
  for c in "${cids[@]}"; do o+=(card "$c" --); done
  unset 'o[-1]'
  if pickhist_live; then
    for c in "${cids[@]}"; do eo+=(hascard ended "$c" --); done
    unset 'eo[-1]'
    e=$(stdb ask "${eo[@]}") || return 1
    mapfile -t h <<<"$e"
    [ "${#h[@]}" = "${#cids[@]}" ] || return 1
    e=''
    for i in "${!cids[@]}"; do [ "${h[i]}" != true ] || e+="${cids[i]}"$'\n'; done
    # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
    ( stdb ask "${o[@]}" | jq -Rcn --rawfile e <(printf '%s' "$e") --args '([inputs | fromjson? | objects | .card | strings] + ($e | split("\n") | map(select(. != ""))) | unique) as $h | [$ARGS.positional[] | select(IN($h[]))] | unique' "${cids[@]}" )
  else
    # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
    ( { endedrecs && stdb ask "${o[@]}"; } | jq -Rcn --args '([inputs | fromjson? | objects | .card | strings] | unique) as $h | [$ARGS.positional[] | select(IN($h[]))] | unique' "${cids[@]}" )
  fi
}
# The hourly archive job moves finished cards' lines there (archiverun()).
. "$HERE/lib/archive.sh" || exit 1
# The attempts record of each issue (attempt(), attempts()): its writers and readers are in several files.
. "$HERE/lib/attempts.sh" || exit 1
# A card with no GitHub issue that waits on a sibling shut without landing (partshut(), testpick(); partback(), retry()).
. "$HERE/lib/partwait.sh" || exit 1
# The count of the cards blocked in a row, which append() keeps, and the pause of the loop's picks it makes.
. "$HERE/lib/blockrun.sh" || exit 1
. "$HERE/lib/waits.sh" || exit 1 # a wait of a card that a kill can cut short (waitopen(), waitend()), which line() reads
# The findings the judge ruled OUTSIDE on the cards of an issue (and on a card), from their review lines: the
# judge.outside ones, and the judge.selfheals ones marked outside (an OUTSIDE ruling whose effect sends it to the
# self-heals list), the last 50, each with its effect and reason, as the judge is given them (judged(): a repeat of one
# gets its ruling again). OUTSIDEDEF is the jq function that reads them from a review line (outlines); the replay reads them with it too.
# It prints no closing blank line, as a command substitution drops it: judged() adds it.
# It asks the state database for the card's lines (no issue) or its issue's (a card's lines carry its issue), never
# for the whole card records or retried lines: each review read them whole, and grew with the history. Bug: a card
# with no issue asked for the retried lines of issue 0, every no-issue card's.
OUTSIDEDEF='def outlines: (.judge.outside[]?, (.judge.selfheals[]? | select(.outside == true))) | objects | select(.finding != null)
  | "- \(.finding) (ruled OUTSIDE: \(if .effect then "\(.effect): " else "" end)\(.reason))";'
outsideruled() { # <card> <issue>
  local l
  l=$({ if [ "$2" = 0 ]; then stdb ask card "$1"; stdb ask retriedcard "$1"; else stdb ask issue cards "$2"; stdb ask issue retried "$2"; fi; } 2>/dev/null | jq -rR --arg c "$1" --argjson n "$2" --arg repo "$REPO" "$OUTSIDEDEF"'fromjson? | objects | select(.step == "review" and (.card == $c or (.issue == $n and $n != 0 and .repo == $repo)))
    | outlines' 2>/dev/null | awk '!seen[$0]++' | tail -n 50)
  [ -z "$l" ] || printf '# Findings ruled OUTSIDE on the cards of this issue\n%s' "$l"
}
# Whether a judged review's fields (judged()) hold a ruling: a finding the judge declined or ruled OUTSIDE (judge.declined,
# judge.outside, or judge.selfheals marked outside). card() keeps the tree each ruled finding's citations were first ruled
# on (ftree, via rulingtrees()), so the judge of a later review can tell lines a fix round changed after that ruling.
judgeruled() { # <the review's fields>
  jq -e '.judge | objects | ((.declined // []) + (.outside // []) + [(.selfheals // [])[] | select(.outside == true)]) | length > 0' <<<"$1" >/dev/null 2>&1
}
# Appends `<file>\t<from>\t<to>\t<tree>` to <existing> for each file:line citation of the findings ruled in <review fields>
# (judgeruled()), keeping the earliest tree for each (file, from, to) so a later ruling never replaces an earlier one.
rulingtrees() { # <worktree> <the review's fields> <tree> [<existing>]
  local p a b out=${4:-} add
  add=$(jq -r '.judge | objects | ((.declined // []) + (.outside // []) + [(.selfheals // [])[] | select(.outside == true)])[] | .finding | strings' <<<"$2" 2>/dev/null) || { printf '%s' "$out"; return 0; }
  [ -n "$add" ] || { printf '%s' "$out"; return 0; }
  while IFS=$'\t' read -r p a b; do
    [ -n "$p" ] && [[ $a =~ ^[0-9]+$ ]] || continue
    a=$((10#$a)); [ "$a" -ge 1 ] || continue
    [[ ${b:-} =~ ^[0-9]+$ ]] && b=$((10#$b)) && [ "$b" -ge "$a" ] || b=$a
    out+=${out:+$'\n'}$p$'\t'$a$'\t'$b$'\t'$3
  done < <(excite "$1" <(printf '%s\n' "$add"))
  [ -z "$out" ] || awk -F '\t' '!seen[$1 FS $2 FS $3]++' <<<"$out"
}
# What a reader needs of each line of a records file of whole lines (READ, READ_OLD, or what recs or olds gave),
# written to <to>: the output of <filter> for each line, in the file's order, from a running summary of the file kept
# beside the history (<kept>): only the lines added since the last call are parsed. Health, the Tests part and the
# slow-test list read every line of the records whole on each call, and grew with the history. The summary's reader
# is the snapshot's (pylib/snapshot/linesum.py, which says its format), so the two keep one format, each in files of
# its own (the snapshot's are <kept>.copy, as retried.jsonl.health.copy): health's filter (HEALTHLINE, lib/views.sh) is its form health
# (the view health of pylib.views), the Tests part's (TESTLINE, lib/testfiles.sh) its form tests, any other filter is
# run as jq -cR.
linesum() { # <records file> <kept> <to> <filter>
  local form=(jq "$4")
  [ "$4" != "${HEALTHLINE:-}" ] || form=(health); [ "$4" != "${TESTLINE:-}" ] || form=(tests)
  [ -d "${CODE:-}" ] || CODE=$HERE
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.snapshot.linesum "$1" "$2" "$3" "${form[@]}"
}
# A card's line written that holds the waits noted for it (HOLDSWAITS, lib/waits.sh): the notes go, so no later line
# counts them again, whether record() or another writer of a line() (a landed line, a closed line) wrote it.
# With RECSYNC set (`RECSYNC=1 began ...`: a line that alone records the action outside that follows it, lib/slices.sh),
# the line is on disk before the append returns, else it fails with 3 (state.py append ... sync).
append() { # <line>
  printf '%s\n' "$1" | stdb append cards ${RECSYNC:+sync} || return
  [[ $1 =~ ^\{\"card\":\"([^\"/]+)\",\"issue\":(-?[0-9]+),\"step\":\"([^\"]+)\" ]] || return 0
  { [ "${BASH_REMATCH[3]}" = start ] && ! jq -e "$HOLDSWAITS" <<<"$1" >/dev/null 2>&1; } || rm -f "$CARDS/${BASH_REMATCH[1]}.waits" "$CARDS/${BASH_REMATCH[1]}.waits.cap"
  # A closing line counts in the count of the cards blocked in a row (blockstep(), lib/blockrun.sh), and removes the
  # card's copy of its commit (codeoff()). A count that cannot be written is said; the line stays written.
  case ${BASH_REMATCH[3]} in landed | closed | blocked) codeoff "${BASH_REMATCH[1]}"
    blockstep "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "$1" \
      || echo "conveyor: card ${BASH_REMATCH[1]}: the count of the cards blocked in a row could not be written to $BLOCKRUNF" >&2 ;; esac
  return 0
}
# A card that ended: its copy of the commit it ran (<worktree>.code, cardload(), lib/install.sh) goes, and a shell that
# read its Python files from it reads them from this engine folder again (CODE, lib/paths.sh).
codeoff() { # <card>
  rm -rf "$CARDS/$1.code" "$CARDS/$1.code.pid"; [[ $CODE != "$CARDS/$1.code/"* ]] || CODE=$HERE
}
# The pick a card's own lines hold (the newest), for a line written outside card(), which holds none: a card stopped
# (stopped(), lib/session.sh) or blocked by the loop when its process was gone or stuck (block(), lib/push.sh). Sets
# PICK and PICKCARD, which the caller declares local; a card with no pick leaves them as they were.
heldpick() { # <card>
  local p
  p=$(stdb ask card "$1" 2>/dev/null | jq -cs '[.[] | objects | .pick | objects] | last // empty' 2>/dev/null)
  [ -z "$p" ] || { PICK=$p; PICKCARD=$1; }
}
# The start line of a fit (lib/claim.sh) or a lint run (lib/lint.sh) names, for the Board, the fit or lint work a card runs before a
# review (at the review gate, including after its lint fix) or between its review and its Test or Land step; one of a lint run before any review has
# stood is marked before "review", and the Board keeps that card on the step it reached (pylib/snapshot/track.py prelint()). No step of the engine's, so halt() (lib/runjobs.sh) and stuckcard() (lib/stuck.sh) read past it (stepline): a landing card is still landing.
# shellcheck disable=SC2034 # STEPLINE: read in lib/runjobs.sh and lib/stuck.sh
STEPLINE='def stepline: .step != "start" or (.of | IN("fit", "lint") | not);'
# Of a card's lines (a jq array), the one that names its process: the last worktree line, or split judge's start line
# (splitpid(), lib/slices.sh), with a number pid and a text started; null when none has. The one rule of stuckcard()
# (lib/stuck.sh) and cardprocs() (lib/partwait.sh).
# shellcheck disable=SC2034 # PIDLINE: read in lib/stuck.sh and lib/partwait.sh
PIDLINE='def pidline: map(select((.step == "worktree" or (.step == "start" and .of == "split")) and (.pid | type) == "number" and (.started | type) == "string")) | last;'
betweenstart() { record "$1" "$2" start ok "{\"of\":\"$3\"${4:+,\"before\":\"review\"}}"; } # <card> <issue> <fit | lint> [<anything: before the card's first review>]
# A wait of the card, <seconds> long, noted for its next line that holds waits (HOLDSWAITS): line() sums the waits of
# each name into that line's waits, and append() removes the notes once the line is written.
waitnote() { # <card> <name> <seconds>
  [ -n "$2" ] && [[ $3 =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "conveyor: waitnote: no name or no seconds for card $1: '$2' '$3'" >&2; return 1; }
  jq -cn --arg n "$2" --argjson s "$3" '{name: $n, sec: $s}' >> "$CARDS/$1.waits"
}
# The terms file the host file names (terms; ~/ is the user's home), when it can be read; nothing otherwise. A name
# with a line break or a NUL byte is never read: the shell drops a NUL byte, and a line break at the end, so another
# file would be read (bug: "./terms\n" read an empty ./terms, and a public commit carried a term of the file named).
# A host file of more than one value names no file (bug: the second value's file was read in place of the first's).
# Here, not in lib/issues.sh with the privacy check that reads it, as line() reads it in every shell that writes a line.
termsfile() {
  local t
  t=$(jq -rs 'select(length == 1) | .[0].terms // empty | select(type != "string" or (test("\n|\u0000") | not))' "$HOST" 2>/dev/null)
  [[ $t != \~/* ]] || t=$HOME/${t#\~/}
  [ -r "$t" ] && [ ! -d "$t" ] && printf '%s' "$t"
}
# <terms file> <key>...: the one JSON object on standard input, printed with each term of the terms file in each
# string under the keys (at any depth) made [private]: a card's reply as line() keeps it, a blocked card's issue
# comment (block(), lib/push.sh). First each match as privacy/check.sh --mask finds it; then each word, or run of
# words, that the check still flags as a private term when gh_write reads it (privwords(), lib/issues.sh: the check's
# own grep, on each word and its string escapes decoded) is made [private] whole. Bug: a term written as a JSON escape,
# or before a combining accent, was left as it was, and gh_write refused the post. Fails when the mask cannot be made.
termmask() {
  local m t w tf=$1; shift
  m=$("$HERE/privacy/check.sh" --terms "$tf" --mask "$@") && [ -n "$m" ] || return 1
  t=$(jq -r '[.[$ARGS.positional[]] | .. | strings] | join("\n")' --args "$@" <<<"$m") || return 1
  # privwords() is loaded in each shell that writes a session's reply or a blocked card's comment (lib/issues.sh).
  [ -n "$t" ] && declare -F privwords >/dev/null || { printf '%s\n' "$m"; return 0; }
  w=$(privwords "$t") || return 1
  jq -c --arg w "$w" "$PRIVMARKS"'[$w | split("\n")[] | select(startswith("private term\t")) | ltrimstr("private term\t") | {key: ., value: 1}] as $e
    | reduce $ARGS.positional[] as $k (.; if has($k) then .[$k] |= walk(if type == "string" then privmarks($e; "[private]") else . end) else . end)' --args "$@" <<<"$m"
}
# The jq function privmask() (lib/issues.sh) and termmask() mask a text with: privmarks($e; mark), $e the words and
# runs of words privwords() flags, each {key: the word or run, value: what it is}, and mark the text put in place of
# one, given its value. First each run of several words, then each word.
PRIVMARKS='def privmarks($e; mark): reduce ($e[] | select(.key | test("\\s"))) as $r (.; split($r.key) | join($r.value | mark))
  | ($e | map(select(.key | test("\\s") | not)) | from_entries) as $m
  | [scan("\\s+|\\S+") | if $m[.] then ($m[.] | mark) else . end] | join("");'
# One step = one line, of no fixed size (a tail can hold many long lines), appended under the lock (locked, above),
# so another writer's line never lands inside it.
line() { # <card> <issue> <step> <result> [extra json]
  # The extra fields come on stdin, not as an argument: a tail of long lines can be more than one argument can hold.
  # A line of the card whose pick card() holds (PICK, PICKCARD: modelpick(), lib/modelpick.sh) carries it.
  local x=${5:-} p=null w='[]' tf='' m; [ -n "$x" ] || x='{}'
  # A session's reply is kept with each term of the host's terms file made [private] (termmask()), before the reason
  # is cut: the pull request body and the comments made from the line then pass the privacy check (#1988: a build
  # reply named a term, and every push failed to update the landing pull request until its merge). Release notes
  # go straight to the snapshot, so keep only a failure if masking fails. Other replies still face gh_write's check.
  [ ! -e "$HOST" ] || tf=$(termsfile)
  if [ -n "$tf" ]; then
    if m=$(printf '%s' "$x" | jq -c --arg r "$4" '{result: $r} * .' 2>/dev/null \
      | termmask "$tf" doneLines doneWhenItems reason result releaseNotes 2>/dev/null) && [ -n "$m" ]; then
      x=$m
    elif [ "$3" = relnotes ]; then
      x=$(jq -c 'del(.releaseNotes) | .result = "failed" | .reason = "The privacy check for the release notes failed."' <<<"$x") || return 1
    fi
  fi
  [ -z "${PICK:-}" ] || [ "${PICKCARD:-}" != "$1" ] || p=$PICK
  # The waits noted since the card's last line (lib/waits.sh: of a wait open, its ended seconds); a line that holds none (HOLDSWAITS) leaves them for the next line.
  # A start line has reloadSec: the seconds its code reload took (began(), lib/card.sh), 0 from a writer with no reload.
  { [ ! -s "$CARDS/$1.waits" ] && [ ! -s "$CARDS/$1.waits.cap" ]; } || w=$({ cat "$CARDS/$1.waits" "$CARDS/$1.waits.cap" 2>/dev/null || :; } | jq -cRn '[inputs | fromjson? | objects | select((.name | type == "string") and (.sec | type == "number")) | {name, sec}]' 2>/dev/null) || w='[]'
  printf '%s' "$x" | jq -c --arg c "$1" --argjson i "$2" --arg s "$3" --arg r "$4" --arg repo "$REPO" --argjson p "$p" --argjson w "$w" \
    '. as $x | {card:$c,issue:$i,step:$s,time:(now|todate),tokens:{claude:0,codex:0},result:$r,sha:"",reason:"",repo:$repo} * $x | .reason |= .[0:1500]
     | if $p != null then .pick = $p else . end
     | if $s == "start" then .reloadSec //= 0 else . end
     | if ('"$HOLDSWAITS"' | not) then . else
         ($w + (if $s == "test" and (.wait | type == "number") then [{name: "slot", sec: .wait}] else [] end)
          + (if $s == "review" and (.judge | type == "object") and (.judge.sec | type == "number") then [{name: "judge", sec: .judge.sec}] else [] end)
          | map(select(.sec > 0)) | group_by(.name) | map({name: .[0].name, sec: (map(.sec) | add)})) as $ws
         | if $ws == [] then . else .waits = $ws end end
     | if has("tail") then .tail |= '"($TAIL)"' else . end'
}
# A line's tail (a blocked line's output, the findings of a NO-GO review or of a GO with an OUTSIDE, SELFHEALS or DECLINED line): its last 60 lines, each whole, so no line loses what it says and identical lines stay
# identical (the Board folds them).
TAIL='split("\n") | .[-60:] | join("\n")'
# A build, fix or rebase line written with no price to read (no usage: its output held none, or the session's fields
# were lost and the line written bare; or unread) keeps that session's output, which clean() removes as the card
# ends, beside the card's kept work: $ST/kept/<card>/<card>.<step>.out (-2, -3 and so on for a later one), so the
# cause can be read. A step run again after a stall or the model API's refusal (lib/session.sh session1(),
# apitries()) wrote a new output over the try before; each try with no price to read left its own first (outfirst()),
# and these are kept first, in try order: the line's unread can be that try's (BOTHTRIES, APIFOLD).
UNPRICED='(.usage | type) != "object" or (.unread | type) == "string"'
# The output of a try with no price to read, before the next try writes over it: <worktree>.out.first for the first,
# then <worktree>.out.first-2 and so on, as outkeep() reads them. A Codex try's stderr too (session1()'s
# <worktree>.out.codex), as <worktree>.outerr.first (-2 and on alike): Codex can say the API's refusal there alone, and
# the next try writes over it (perf_streamread(), lib/perf.sh, reads it).
outfirst() { # <worktree>
  local f=$1.out.first n=1
  while [ -e "$f" ]; do n=$((n + 1)); f=$1.out.first-$n; done
  cp "$1.out" "$f" 2>/dev/null || :
  [ ! -e "$1.out.codex" ] || cp "$1.err" "$1.outerr${f#"$1.out"}" 2>/dev/null || :
}
# A failed review's first attempt's events and err that its kept folder does not hold, set aside before reviewed()
# (lib/reviewretry.sh) runs it again. Bug: with a kept folder that could not be written, the first attempt's events were
# removed and its err written over by the second attempt. <note> is reviewkeep()'s: none means the events were not
# kept, and its err is kept only when the kept folder has it beside them. Each goes to <worktree>.events.first and
# .err.first (.events.first-2 and on for a later review); block() moves them to the kept folder, as clean() does (leftkeep()).
reviewleft() { # <worktree> <reviewkeep()'s note, or "">
  local s='' i=1
  while [ -e "$1.events.first$s" ] || [ -e "$1.err.first$s" ]; do i=$((i + 1)); s=-$i; done
  if [ -z "$2" ] && [ -s "$1.events" ]; then mv -f "$1.events" "$1.events.first$s"; fi
  if ! kepterr "$2" && [ -s "$1.err" ]; then mv -f "$1.err" "$1.err.first$s"; fi
}
# The files reviewleft() set aside, moved to the card's kept folder as the card ends with no block() to move them
# (clean(), lib/push.sh): a run again that passed lands the card, and control stop ends it. clean() then removes the
# worktree's files, so these are moved first. One that cannot be moved stays where it is, and is said.
leftkeep() { # <worktree>
  local d=$ST/kept/${1##*/} f
  for f in "$1".events.first "$1".events.first-* "$1".err.first "$1".err.first-*; do
    [ -e "$f" ] || continue
    if ! { mkdir -p "$d" 2>/dev/null && mv -f "$f" "$d/" 2>/dev/null; }; then
      echo "conveyor: card ${1##*/}: a failed review's ${f##*/} could not be kept in $d; it is left at $f" >&2
    fi
  done
}
unpricedleft() { # <worktree>: an earlier try with no price left its output (outfirst()); a try refused on stderr alone leaves an empty one
  # A Codex try's empty output counts with its stderr kept beside it (<worktree>.outerr.first, -2 and on), as outkeep()
  # keeps the two. Bug: with every Codex try refused on stderr alone, a stop in a retry's wait wrote no line, and clean()
  # removed that stderr.
  local x
  for x in "$1".out.first "$1".out.first-*; do ! triedout "$x" "$1.outerr${x#"$1.out"}" || return 0; done
  return 1
}
# Whether a try's output <out> is one to keep (unpricedleft(), outkeep()): it has output, or it is there, empty, with
# the try's stderr <outerr> beside it not empty.
triedout() { # <out> <outerr>
  [ -s "$1" ] || { [ -e "$1" ] && [ -s "$2" ]; }
}
outkeep() { # <card> <step> <the line>
  local d=$ST/kept/$1 f n=1 o oe i=1 u='' j
  case $2 in build | fix | rebase) ;; *) return 0 ;; esac
  # Each <card>.out.first* is a try with no price to read, kept whatever the line says: a line stopped() writes in a
  # later try's wait reads that later try alone when it wrote output, or else the tries' fold ($wt.spent), either of
  # which can have a price.
  ! jq -e "$UNPRICED" <<<"$3" >/dev/null 2>&1 || u=1
  o=$CARDS/$1.out.first
  while :; do
    # oe: the Codex try's stderr that outfirst() kept beside it, kept with it as <card>.<step>.outerr (-2 and on alike);
    # with one, an empty output (the API refused it before its stream began) is kept too.
    oe=$CARDS/$1.outerr${o#"$CARDS/$1.out"}
    if triedout "$o" "$oe" && { [ -n "$u" ] || [ "$o" != "$CARDS/$1.out" ]; }; then
      f=$d/$1.$2.out; while [ -e "$f" ]; do n=$((n + 1)); f=$d/$1.$2-$n.out; done
      # An earlier try's output is removed only once it is kept: one that could not be (a full disk) is the only copy,
      # renamed beside the card to <card>.<step>.unkept.out (-2 and on), a name that neither clean() (lib/push.sh) nor a
      # later session() (lib/session.sh) removes, as each removes <card>.out.first*. A rename takes no disk space.
      # -p: the copy keeps the try's time, as perf_streams() (lib/perf.sh) puts the tries of a card in order by it; a copy
      # made once a later try is done would be read after that try.
      if mkdir -p "$d" 2>/dev/null && cp -p "$o" "$f" 2>/dev/null; then
        if [ -e "$oe" ] && ! cp "$oe" "${f%.out}.outerr" 2>/dev/null; then
          rm -f "${f%.out}.outerr"; echo "conveyor: card $1: the stderr of an earlier try of its $2 could not be kept in $d" >&2
        fi
        [ "$o" = "$CARDS/$1.out" ] || rm -f "$o" "$oe"
      else
        if [ "$o" != "$CARDS/$1.out" ]; then
          f=$CARDS/$1.$2.unkept.out j=1; while [ -e "$f" ]; do j=$((j + 1)); f=$CARDS/$1.$2.unkept-$j.out; done
          mv -f "$o" "$f" 2>/dev/null && o=$f
        fi
        echo "conveyor: card $1: its $2 line has no price to read, and its output could not be kept in $d$([ "$o" = "$CARDS/$1.out" ] || echo "; it is left at $o")" >&2
      fi
    elif [ "$o" != "$CARDS/$1.out" ]; then rm -f "$o" "$oe"
    fi
    [ "$o" != "$CARDS/$1.out" ] || break
    i=$((i + 1)); o=$CARDS/$1.out.first-$i; [ -e "$o" ] || o=$CARDS/$1.out
  done
}
# A step's line is always written: one whose extra fields are not one JSON object is written without them, and says so
# (unread, with the start of what they were), so the card goes on. A line that cannot be built, or appended (twice, a second apart), or that RECSYNC
# asks on disk and that is written and not synced (append's 3: written once, never again, as the file holds it), ends the card as blocked (block keeps its change as a patch and removes its worktree), so a card is never left open with its worktree behind; then this process stops.
# The block's reason names the part that failed and why (recwhy(); #3109: it named none). A build, fix or rebase line with no price to read keeps its session's output (outkeep).
record() { # <card> <issue> <step> <result> [extra json]
  local l u why rc; case $3 in landed | closed | blocked) [ -z "${kwp:-}" ] || warmoff "$1" ;; esac # the card's keep-warm pings (kwp: card()'s, lib/card.sh) end first, so their warm lines come before its end line (warmoff(), lib/claudelast.sh)
  l=$(line "$@" 2>/dev/null) || { u=$(jq -cn --arg x "${5:0:300}" '{unread: ("the fields of this line were not one JSON object, so they were left out: " + $x)}'); l=$(line "$1" "$2" "$3" "$4" "$u" 2>/dev/null) \
    || { l=''; why="building the line failed: $(recwhy "$(line "$1" "$2" "$3" "$4" "$u" 2>&1 >/dev/null)")"; }; } # its error read by building it again, on this failure alone
  [ -z "$l" ] || { rc=0; recappend "$l" || rc=$?; [ "$rc" = 0 ] || [ "$rc" = 3 ] || { sleep 1; rc=0; recappend "$l" || rc=$?; }
    [ "$rc" != 0 ] || { case $3 in landed | closed | blocked) codeoff "$1" ;; esac; outkeep "$1" "$3" "$l"; return 0; } # codeoff: append() ran in locked's subshell, CODE is this shell's
    why="the append failed twice, a second apart (exit $rc): $(recwhy "$RECERR")"; [ "$rc" != 3 ] || why="the line was written, but the sync to disk failed: $(recwhy "$RECERR" 'synced')"; } # the sync's own line (ondisk(), pylib/tables.py), not a cache warning state.py prints after it
  echo "conveyor: cannot record $1 $3: ${why:=building the line gave no line}" >&2
  [ "$3" != relnotes ] || return 1 # The commit has landed. A missing note cannot block it.
  [ "$3" = blocked ] || [ ! -d "$CARDS/$1" ] || block "$1" "$2" "$CARDS/$1" "conveyor: the engine could not write the $3 line of this card to the card records: $why"
  exit 1
}
recappend() { { RECERR=$(locked append "$1" 2>&1 >&3); } 3>&1; local rc=$?; [ -z "$RECERR" ] || printf '%s\n' "$RECERR" >&2; return "$rc"; } # <line>: record()'s append; RECERR its stderr, which still goes to stderr (the log)
recwhy() { local w; w=$(awk -v p="${2:-.}" 'NF { l = $0; if ($0 ~ p) m = $0 } END { print (m != "" ? m : l) }' <<<"$1"); w=${w:-it gave no message}; printf '%s' "${w:0:300}"; } # <text> [regex]: its last line that is not blank and matches the regex (else its last line that is not blank), cut at 300 characters
# The dollars of steps at list price (dashboard_limit.py work, the Board's price table with the pack's prices over it):
# steps [{step, model, usage, tokens, ...}] as a JSON array on stdin; null when one of them has no price, or the price
# could not be read. spent() and replayusd() (lib/replay.sh) price with it. stepswork prints the pricer's whole answer,
# {usd, state, unpriced, basis} (usd the priced steps' sum, unpriced how many have no price), or nothing when it failed. stepswork floor prices a step whose usage was read in part (unread: a try's usage unknown) at the usage it counted, unrounded (exact: true), as the pricer leaves such an estimate out and otherwise rounds to 4 places: what a build's cap (usdleft()) takes as spent at least. Each try on another model it holds (alsoUsed: APIFOLD, BOTHTRIES) is a step of its own there, as the pricer prices it on an unread step (bug: floor dropped those tries, as the pricer reads alsoUsed only with unread set).
stepswork() { # [floor]
  local pp; packget prices pp 2>/dev/null && [ -n "$pp" ] || pp='{}'
  jq -c --argjson p "$pp" --arg f "${1:-}" '{steps: (if $f == "floor" then map(. as $s | del(.unread, .alsoUsed), (if (($s.unread | strings) // "") != "" then $s.alsoUsed | arrays | .[] | objects | select((.usage | type) == "object") | {step: $s.step, model, usage, stats, time: $s.time} else empty end)) else . end), live: null, prices: $p, exact: ($f == "floor")}' 2>/dev/null | python3 "$CODE/../.claude/scripts/dashboard_limit.py" work 2>/dev/null
}
stepsusd() {
  local u; u=$(stepswork | jq -c 'if .state == "known" then .usd else null end' 2>/dev/null) || u=''
  printf '%s\n' "${u:-null}"
}
# What a card and the cards of its issue spent: {card, issue}, each the dollars at list price of the sessions, reviews
# and keep-warm pings (warm lines: warmstop(), lib/claudelast.sh; one with no usage reached no model and costs
# nothing, so it leaves no total unpriced), the judge calls of a grown change (grown lines: growcheck(), lib/slices.sh)
# and of the fast resolver (fit lines: fitrec(), lib/claim.sh), hidden tests and release notes, each with usage or unread (a call
# whose usage could not be read, so the total is unpriced), their step lines hold (stepsusd), a failed one a blocked line keeps (spent) too, and each judge call a review line (or that failed session) holds in its judge, a step of its own as the Board's trial cost prices it (swe_cost(),
# bench/swe.sh): a judge with no sec (judgecall() writes it once a call ran) ran no call and costs nothing. Each is at
# the rate of the day of its line (its time, which a blocked line's step and a judge call take from it; a review's judge call takes the time of the card's judge line right before the review line, as the snapshot dates it). The issue's
# are from the card records and the retried lines of the issue (this repository's). A total is null when one of its steps
# has no price or its lines could not be read, and the issue's is null for issue 0, which has no cards beside the card's
# own: no limit is checked on a null total (usdstop(), below). Both are rounded to the cent. SPENTMORE, when set, is
# one step line of the card not yet in the records (a build session that asked the owner: askowner(), lib/decision.sh),
# counted in both.
# jq: archless($a), of a list of card lines, the lines that are no copy of a line of the archive lines $a (the same
# card, step and time): the ended list, and the retried file once retry() moved a card's end lines there, copy an
# archived card's lines. usdcheck() (commands/retry.sh) and repeatcount() (lib/repeats.sh) add $a after it, so each
# line counts once.
# shellcheck disable=SC2034 # read by usdcheck() in commands/retry.sh and repeatcount() in lib/repeats.sh
ARCHLESS='def archless($a): ($a | map("\(.card)\t\(.step)\t\(.time)") | INDEX(.)) as $k | map(select($k["\(.card)\t\(.step)\t\(.time)"] == null));'
# Records a review's judge line (step judge, of review: model, effort, sec, tokens, usage, cacheFirst, stats, unread,
# judgedAt and cli; unread when sec is set with no usage object; result failed when failed is set) when .judge holds a
# non-empty model. With soft, uses line()+locked append so block() and stopuse() never recurse into block().
reviewjudge() { # <card> <issue> <fields json> [soft]
  local j r l
  j=$(jq -c '.judge | objects | select(.model | strings | . != "") | {of: "review"} + with_entries(select(.key | IN("model", "effort", "sec", "tokens", "usage", "cacheFirst", "stats", "unread", "judgedAt", "cli"))) + (if has("sec") and (.usage | type) != "object" then {unread: "the judge'"'"'s answer holds no token usage"} else {} end) + (if .failed then {reason: (.failed | tostring)} else {} end)' <<<"$3" 2>/dev/null)
  [ -n "$j" ] || return 0
  r=$(jq -r 'if .reason then "failed" else "ok" end' <<<"$j")
  if [ "${4:-}" = soft ]; then
    l=$(line "$1" "$2" judge "$r" "$j" 2>/dev/null) && locked append "$l" || echo "conveyor: cannot record $1 judge: the append failed" >&2
  else
    record "$1" "$2" judge "$r" "$j"
  fi
}
# shellcheck disable=SC2034 # SPENTSTEPS is read by repeatcount() in lib/repeats.sh
SPENTSTEPS='reduce (.[] | objects) as $x ({j: {}, out: []}; ($x.card | tostring) as $c | .j[$c] as $p
  | ($x.step == "review" and ($x.judge | type) == "object" and ($x.judge | has("sec"))) as $pair
  | (if $p != null and ($pair | not) and ($p | has("sec")) then .out += [{step: "judge", model: $p.model, usage: $p.usage, tokens: $p.tokens, time: $p.time}] else . end)
  | .j |= (del(.[$c]) | if $x.step == "judge" and $x.of == "review" then .[$c] = $x else . end)
  | ([$x | .time as $t
    | (if (.step | IN("seats", "build", "review", "fix", "rebase", "whole")) or ((.step | IN("warm", "grown", "fit", "hiddenauthor", "relnotes")) and (.usage | type) == "object") or ((.step | IN("grown", "fit", "hiddenauthor", "relnotes")) and (.unread | type) == "string") then . elif .step == "blocked" and (.spent | type) == "object" then {time: $t} + .spent else empty end)
    | ., (.judge | objects | select(has("sec")) | {step: "judge", model, usage, tokens, time: (if $pair and $p != null then $p.time else $t end)})]) as $em
  | .out += $em) | .out + [.j[] | select(has("sec")) | {step: "judge", model, usage, tokens, time}]'
# The views of the card records (pylib/views.py, the module pylib.views: its usage names each view and its args): the
# card lines on stdin, the view's JSON on stdout (one array, or for health a line of each card line). A line with a known field not of its type fails the view, the
# line and the field named on stderr; a field or step only a newer engine knows passes. With CONVEYOR_STDB_SOCK set
# and CONVEYOR_STDB_DIRECT not, the daemon on that socket answers (its module views, as stdb() asks it), but for the
# view day: the daemon has not the caller's TZ.
pyview() { # <view> [<arg>...]
  local run=(python3 -S -c "$PYMOD" pylib.views)
  [ -d "${CODE:-}" ] || CODE=$HERE
  [ "$1" = day ] || [ -z "${CONVEYOR_STDB_SOCK:-}" ] || [ -n "${CONVEYOR_STDB_DIRECT:-}" ] || run=(stdbrpc views "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}" "${STATE%/*}")
  PYTHONPATH="$CODE" "${run[@]}" "$@"
}
cardsteps() { # <card>: the card's steps spent() counts, one JSON array (with SPENTMORE); fails when its lines could not be read
  local c; c=$(stdb ask card "$1" 2>/dev/null) && pyview steps <<<"$c${SPENTMORE:+$'\n'$SPENTMORE}"
}
spent() { # <card> <issue>
  local c i='' l
  c=$(cardsteps "$1") && c=$(stepsusd <<<"$c") || c=null
  if [[ ${2:-0} =~ ^[1-9][0-9]*$ ]]; then
    l=$(usdparts "$2") && l=$(usdlines "$l") || return 1
    i=$(pyview issue "$REPO" <<<"$l${SPENTMORE:+$'\n'$SPENTMORE}" | stepsusd)
  fi
  jq -cn --argjson c "$c" --argjson i "${i:-null}" 'def cent: if . == null then null else (. * 100 | round) / 100 end; {card: ($c | cent), issue: ($i | cent)}'
}
# The dollar limits of a card and of its issue: the rules cardusd and issueusd of the control record (whole dollars,
# 0 for off), which this is the one place to read. A session (session(), lib/session.sh) whose card (named by its
# worktree) or issue (USDISSUE, the umbrella for a split part) has spent the limit or more (spent(): the step lines at list price) does
# not start: this prints why, the issue's limit first, and fails, and the caller blocks the card, which keeps its patch. A
# running session is never ended by the engine, so a card can pass a limit by one step; a Claude build is capped by its
# CLI (builder(), lib/session.sh). A total with no price (a step whose model has
# none) is not checked: the session starts and the loop log says so. Issue 0 has no issue limit except for split parts. An issue the owner
# raised the limit of (`retry <issue> --usd <dollars>`: the control record's usdraise."<issue>", which usdraise(),
# commands/retry.sh, writes) has that one value in place of both rules, for each card of it and for all of them together.
# USDBASE, set by each call, is the smaller of what is left under each limit that is on: the card limit less what the
# card spent (when a step of the card has no price, what its priced steps spent: stepswork's usd), and the issue limit
# less what its cards spent (the whole issue limit when that total is not known). It is empty when no limit is on
# or the control record could not be read. With less than
# USDFLOOR dollars left, too little for a session to finish its work, the session does not start: this prints why, as
# at a limit, and fails. usdleft() makes USDLEFT of it, which builder() passes to a Claude session as --max-budget-usd.
USDFMT='def usd: (. * 100 | round) as $c | "$\($c / 100 | floor)" + (if $c % 100 == 0 then "" else ".\($c % 100 | if . < 10 then "0\(.)" else "\(.)" end)" end);'
USDFLOOR=1
# The start of each reason usdstop() gives, which tcfirst() (lib/partwait.sh) reads so it does not retry such a card.
USDSTOPAT='stopped at the dollar limit'
# USDLEFT: USDBASE less [dollars] (what the earlier tries of this session spent: apitries(), lib/session.sh; 0 when
# not a number), down to the cent (1e-9: a float's error does not take a whole cent off), so never over what is left;
# empty when USDBASE is. It fails, with USDLEFT empty, when the tries left less than a cent of USDBASE: the next try
# does not run (apitries(), session1(), lib/session.sh). Bug: the cap was raised to one cent then (and $0.006 left
# rounded up to it), and the retry ran past the limit.
usdleft() { # [dollars]
  local d=${1:-0} l
  [[ $d =~ ^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]] || d=0
  # shellcheck disable=SC2034 # USDLEFT is read by builder(), lib/session.sh
  USDLEFT=''
  [[ ${USDBASE:-} =~ ^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]] \
    && l=$(jq -rn --argjson b "$USDBASE" --argjson d "$d" '($b - $d) * 100 + 1e-9 | floor / 100 | if . > 0 then . else "none" end') || return 0
  [ "$l" != none ] || return 1
  [[ $l =~ ^[0-9]+(\.[0-9]+)?$ ]] && USDLEFT=$l
  return 0
}
usdstop() { # <worktree>
  local c=${1##*/} n=${USDISSUE:-${SEATCARD:-0}} cl il r s p=0 rem
  # shellcheck disable=SC2034 # USDLEFT is read by builder(), lib/session.sh
  USDBASE='' USDLEFT=''
  [[ $n =~ ^[0-9]+$ ]] || n=0
  if [ "$n" = 0 ]; then
    n=$(growpart "$c") || { echo "could not read the split parent of card $c"; return 1; }
    n=${n:-0}
  fi
  ctlread 2>/dev/null && read -r cl il r <<<"$(jq -r --arg n "$n" '[.rules.cardusd // 0, .rules.issueusd // 0, (.usdraise // {} | .[$n] // 0)] | @tsv' <<<"$CTL_V" 2>/dev/null)" \
    && [[ $cl =~ ^[0-9]+$ && $il =~ ^[0-9]+$ && $r =~ ^[0-9]+$ ]] || return 0
  [ "$n" != 0 ] || { il=0; r=0; }
  [ "$r" = 0 ] || { cl=$r; il=$r; }
  [ "$cl" != 0 ] || [ "$il" != 0 ] || return 0
  s=$(spent "$c" "$n") || { echo "could not read the spend of card $c and the parts of issue #$n"; return 1; }
  if [ "$cl" != 0 ]; then
    p=$(jq -r '.card // empty' <<<"$s" 2>/dev/null)
    [ -n "$p" ] || p=$(cardsteps "$c" | stepswork | jq -r '.usd // empty' 2>/dev/null)
    [[ $p =~ ^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]] || p=0
  fi
  # What is left under each limit, [card, issue] (null for a limit that is off): USDBASE and the floor below read it.
  rem=$(jq -cn --argjson cl "$cl" --argjson il "$il" --argjson p "$p" --argjson s "$s" \
    '[if $cl > 0 then $cl - $p else null end, if $il > 0 then $il - ($s.issue // 0) else null end]') || rem='[null, null]'
  USDBASE=$(jq -n --argjson m "$rem" '$m | map(numbers) | min') || USDBASE=''
  usdleft
  jq -er --argjson cl "$cl" --argjson il "$il" --argjson n "$n" --argjson r "$r" --arg at "$USDSTOPAT" "$USDFMT"'
    if $il > 0 and .issue != null and .issue >= $il then "\($at) of issue #\($n)\(if $r > 0 then " (raised for this issue)" else "" end): its cards spent \(.issue | usd) of $\($il)"
    elif $cl > 0 and .card != null and .card >= $cl and $r > 0 then "\($at) of issue #\($n) (raised for this issue): the card spent \(.card | usd) of $\($cl)"
    elif $cl > 0 and .card != null and .card >= $cl then "\($at) of the card: it spent \(.card | usd) of $\($cl)"
    else empty end' <<<"$s" 2>/dev/null && return 1
  # Less than USDFLOOR left: the limit that leaves the least is named, the issue's when both leave the same.
  jq -ern --argjson cl "$cl" --argjson il "$il" --argjson n "$n" --argjson r "$r" --argjson m "$rem" --argjson f "$USDFLOOR" --arg at "$USDSTOPAT" "$USDFMT"'
    (if $r > 0 then " (raised for this issue)" else "" end) as $raised
    | $m[1] as $ir | $m[0] as $cr
    | if $ir != null and $ir < $f and ($cr == null or $ir <= $cr) then "\($at) of issue #\($n)\($raised): its cards have \([$ir, 0] | max | usd) of $\($il) left, less than the \($f | usd) a session needs"
      elif $cr != null and $cr < $f and $r > 0 then "\($at) of issue #\($n)\($raised): the card has \([$cr, 0] | max | usd) of $\($cl) left, less than the \($f | usd) a session needs"
      elif $cr != null and $cr < $f then "\($at) of the card: it has \([$cr, 0] | max | usd) of $\($cl) left, less than the \($f | usd) a session needs"
      else empty end' 2>/dev/null && return 1
  jq -e --argjson cl "$cl" --argjson il "$il" '($cl > 0 and .card == null) or ($il > 0 and .issue == null)' <<<"$s" >/dev/null 2>&1 \
    && echo "conveyor: card $c: its dollar limits were not checked: the cost of one of its steps, or of its issue's, is not known" >&2
  return 0
}
# What this project (REPO) spent today: {usd, unpriced}, usd the dollars, not rounded, of the steps spent() counts
# (SPENTSTEPS) in the card records and the retried lines whose line ended on the machine's local day (TZ; now is
# CONVEYOR_NOW when set), at spent()'s list prices; unpriced how many of those steps have no price, left out of usd.
# The lines are the readers' own (recs(), olds()): a dry pick's or a snapshot's copies, never the live database then.
# Fails when the lines or the prices could not be read. DAYSPENT, when set, is the loop's daily spend cache (turnopen(),
# lib/run.sh, empties it on the maintenance clock): the first call after that reads the spend and writes its reading there,
# "-" for one that failed, and each later call prints that reading and reads nothing.
# A pick prices the day again under the records lock (pickstart(), lib/pickserver.sh).
# The reading is written beside the file first and moved in only when that write's local day is the day its lines
# were chosen for (n): the readers of another project (machinedaywhy(); dayfile(), pylib/snapshot/healthin.py) take
# the file's time as the reading's day. Else the file stays empty, and the next call reads the day again. Bug: pricing
# that ran past midnight gave yesterday's spend today's file time, and paused other projects' picks.
dayspent() {
  local l w=- n=${CONVEYOR_NOW:-$(date +%s)} e
  if [ -s "${DAYSPENT:-/dev/null}" ]; then w=$(<"$DAYSPENT"); [ "$w" != - ] && printf '%s\n' "$w"; return; fi
  if [ "$READ" = "$STATE" ] && [ "$READ_OLD" = "$RETRIED" ] && [ -z "${DRYPICK:-}" ]; then
    local day start end prices
    if day=$(p_date "@$n" +%F) && start=$(p_date "$day" +%s) && end=$(p_date "$day +1 day" +%s) && packget prices prices; then
      [ -n "$prices" ] || prices='{}'
      l=$(recordask dayspent "$REPO" "$start" "$end" <<<"$prices") && w=$l
    fi
  else
    l=$({ recs && echo && olds; } 2>/dev/null) && l=$(pyview day "$REPO" "$n" <<<"$l" | stepswork) \
      && l=$(jq -ce '{usd: ((.usd // 0 | numbers) + 0),unpriced: (.unpriced | numbers)}' <<<"$l" 2>/dev/null) && w=$l
  fi
  if [ -n "${DAYSPENT:-}" ]; then
    { printf '%s\n' "$w" > "$DAYSPENT.new" && e=$(p_stat "$DAYSPENT.new") \
      && jq -en --argjson t "${e#* }" --argjson n "$n" '($t | strflocaltime("%F")) == ($n | strflocaltime("%F"))' >/dev/null \
      && mv -f "$DAYSPENT.new" "$DAYSPENT"; } 2>/dev/null || rm -f "$DAYSPENT.new"
  fi
  [ "$w" != - ] && printf '%s\n' "$w"
}
# The daily dollar limit, the rule dayusd of the control record (whole dollars, 0 for off): with it on and today's
# spend (dayspent()) at 90% or more of it, this prints why picks pause, "today's spend $<x> is 90% or more of the $<y>
# daily limit", and succeeds; state() (lib/control.sh) then says "paused by daily limit", and health gives this as its
# reason. Only new cards wait: a card in flight goes on to its next session (usdstop() has its own limits). It fails
# when the rule is off, the spend is under 90%, or the spend could not be read (that pauses nothing). With DAYNOTE set
# (the loop reads the state with it on the maintenance clock), it says in the loop's log when steps of today have no
# price, or when the spend could not be read.
daywhy() { # <control record>
  local d s
  d=$(jq -er '.rules.dayusd | numbers | select(. > 0)' <<<"${1:-null}" 2>/dev/null) || return 1
  if ! s=$(dayspent); then
    [ -z "${DAYNOTE:-}" ] || echo "conveyor: the daily dollar limit was not checked: today's spend could not be read" >&2; return 1
  fi
  [ -z "${DAYNOTE:-}" ] || jq -er '.unpriced | select(. > 0) | "conveyor: \(.) step\(if . == 1 then "" else "s" end) of today \(if . == 1 then "has" else "have" end) no price: the daily dollar limit counts only the priced ones"' <<<"$s" >&2 2>/dev/null || :
  # The spend is held against 90% as it is, not rounded first ($8.996 of $10 is under it); 1e-6 cent takes up the sum's float error.
  jq -er --argjson d "$d" "$USDFMT"'select(.usd * 100 >= $d * 90 - 1e-6) | "today'"'"'s spend \(.usd | usd) is 90% or more of the $\($d) daily limit"' <<<"$s" 2>/dev/null || return 1
}
# The state folder that the own commands of the host file's record with main <main> use: this checkout's (STATE's
# folder) for this checkout, links followed, else what `conveyor.sh state-dir` gives run in that main (the host file's
# stateDir for its main, links followed: lib/paths.sh). Fails when that does not read.
recordstate() { # <main>
  if [ "$1" = "$MAIN" ] || [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$(cd "$MAIN" 2>/dev/null && pwd -P)" ]; then printf '%s\n' "${STATE%/*}"
  else env -u CONVEYOR_CARDS CONVEYOR_MAIN="$1" "$BASH" "$HERE/conveyor.sh" state-dir 2>/dev/null; fi
}
# The all-projects daily dollar limit, the host file's dayUsd (whole dollars, 0 or none for off): daywhy() for the sum
# of today's spend of each record of the host file (hostrecords(), pylib/snapshot/healthin.py), its loop's <STATE>.day
# in that record's state folder (this checkout's, or what `conveyor.sh state-dir` gives for another). One that is
# missing, empty, not a spend, more than 15 minutes old or written before today's local midnight (the clock is
# CONVEYOR_NOW when set, as dayspent()'s) is read fresh (this project's with dayspent(), another's with
# healthin.otherspent(), priced with its own pack); one that still cannot be read counts as 0, and with DAYNOTE set
# the loop's log names the record. It fails, saying why, when the records do not read. state() then says "paused by
# all-projects daily limit". Shared with the snapshot's health (machinedaywhy(), pylib/snapshot/healthin.py).
machinedaywhy() {
  ! nohost && grep -q '"dayUsd"' "$HOST" 2>/dev/null || return 1
  [ -d "${CODE:-}" ] || CODE=$HERE
  local rc=0 s
  PYTHONPATH="$CODE" DAYNOTE="${DAYNOTE:-}" \
    python3 -S -c "$PYMOD" pylib.snapshot.healthin machinedaywhy "${STATE%/*}" "$MAIN" "$REPO" "$HOST" "${CONVEYOR_NOW:-}" "$BASH" || rc=$?
  [ "$rc" -eq 3 ] || return "$rc"
  s=$(dayspent) || s=-
  PYTHONPATH="$CODE" DAYNOTE="${DAYNOTE:-}" \
    python3 -S -c "$PYMOD" pylib.snapshot.healthin machinedaywhy "${STATE%/*}" "$MAIN" "$REPO" "$HOST" "${CONVEYOR_NOW:-}" "$BASH" "$s"
}

# The measurements (README.md). The newest weekly limit reading's percent, from the readings file
# only (nothing is asked here): nothing when none is younger than LIMIT_OLD. Each is the account's in use (ACCT): a
# line names its account, and one that names none is the default login's.
lastread() { guardlast telemetry; }
GUARDRESET='
      def reset:
        strings | capture("^(?<t>[0-9-]{10}T[0-9:]{8})(?<frac>[.][0-9]+)?(Z|[+]00:00)$")
        | (.t + "Z") as $iso | ($iso | fromdate?) as $sec
        | select(($sec | todate) == $iso) | $sec + (("0" + .frac) | tonumber);
'
# Only health needs to distinguish a passed reset from a missing reading.
guardlast() { # [telemetry | health | ask]
  { if [ "$LIMIT" = "${STATE%/*}/limit.jsonl" ] && [ -z "${DRYPICK:-}" ]; then stdb ask limit "$ACCT"; else cat "$LIMIT"; fi; } 2>/dev/null \
    | jq -cRn --arg a "$ACCT" --argjson old "$LIMIT_OLD" --arg mode "${1:-}" "$GUARDRESET"'
      last(inputs | fromjson? | objects
        | select((.account // "") == $a and (.pct | type == "number") and (.time | type == "string")))
      | now as $now | ($now - (.time | fromdate) > $old) as $stale
      | {time, pct, fiveHourAvailable: (.fiveHourPct | type == "number")} as $r
      | if $mode == "telemetry" then $r | select($stale | not)
        else ({window:"seven_day", pct, resetsAt},
              (select($mode != "" and $r.fiveHourAvailable)
               | {window:"five_hour", pct:.fiveHourPct, resetsAt:.fiveHourResetsAt}))
          | ((.resetsAt | reset) // null) as $end
          | if $end != null and (($ENV.CONVEYOR_NOW | tonumber?) // $now) >= $end then
              select($mode == "health") | {window, state:"reset-pending"}
            elif ($stale | not) or $end != null then
              $r + {account:$a, window, pct, stale:$stale, resetsAt:(if $end then .resetsAt else null end)}
            else empty end
        end' 2>/dev/null
}
lastpct() { lastread | jq -r .pct; }
# The fields a closing line (landed, closed, blocked) adds: {limit} when there is a reading, else {}.
ending() { local p; p=$(lastpct); if [ -n "$p" ]; then echo "{\"limit\":$p}"; else echo '{}'; fi; }
# The fields of a line that names a card's process <pid> (card()'s worktree line, splitpid()'s start line): {pid,
# started}, or none when ps does not say when it started; and {offService: true} when it runs outside the machine's
# service (no CONVEYOR_MACHINE_ID: a `land-branch` from a terminal), which restartnowafter() (lib/machine.sh) reads once
# the process is gone.
pidfields() { jq -cn --argjson p "$1" --arg t "$(p_started "$1")" --arg m "${CONVEYOR_MACHINE_ID:-}" '(if $t == "" then {} else {pid: $p, started: $t} end) + (if $m == "" then {offService: true} else {} end)'; } # <pid>
# The field a closed line adds: called in card(), {waitSec}, the seconds the card waited on other cards, for main to
# change and for the machine hold or the repair lane (card()'s waitsec and mainsec), as on its landed and blocked lines, for the drift watch (bench/drift.sh), which
# would leave a closed card out of the mean wait without it; outside card(), {}.
waited() { if [ -n "${waitsec+x}" ]; then echo "{\"waitSec\":$((waitsec + ${mainsec:-0}))}"; else echo '{}'; fi; }
# The size of a worktree's staged change, {files, added, removed}; a binary file is a file with no lines.
diffsize() { # <worktree>
  git -C "$1" diff --cached --numstat --no-renames 2>/dev/null \
    | awk -F'\t' '{f++; if ($1 != "-") a += $1; if ($2 != "-") r += $2} END {printf "{\"files\":%d,\"added\":%d,\"removed\":%d}\n", f, a, r}'
}
# The tests of a run, from the summary lines the runners print (scripts/test-changed.sh): files selected (root and
# web), and the tests, passed, failed (cancelled ones too) and skipped (todo too). A count no line gives is null, and
# so are all four when a half that ran gave no totals (its "totals unavailable", or no totals line at all): a sum of
# the other half alone would read as the whole run.
testcounts() { # <test output file>
  sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null | awk '
    function n(v) { return v == "" ? "null" : v + 0 }
    /^test-changed: [0-9]+ (root )?test file\(s\) selected/ { files += $2; sf = 1; if ($2 > 0) rsel = 1 }
    /^test-changed: [0-9]+ web test file\(s\) selected/ { files += $2; sf = 1; if ($2 > 0) wsel = 1 }
    /^test-changed: [a-z]+ totals unavailable/ || /^test-changed: web totals: .*Tests unavailable/ { gone = 1 }
    /^test-changed: root totals: tests / { rseen = 1 }
    /^test-changed: web totals: .*; Tests[[:space:]]+[0-9]/ { wseen = 1 }
    /^test-changed: root totals: tests / { l = $0; gsub(/,/, "", l); k = split(l, w, /[[:space:]]+/)
      for (i = 1; i < k; i++) { v = w[i + 1]; if (v !~ /^[0-9]+$/) continue
        if (w[i] == "tests") t += v; else if (w[i] == "pass") p += v; else if (w[i] == "fail" || w[i] == "cancelled") f += v; else if (w[i] == "skipped" || w[i] == "todo") s += v }
      seen = 1 }
    /^test-changed: web totals: .*; Tests[[:space:]]+[0-9]/ { l = $0; sub(/.*; Tests[[:space:]]+/, "", l)
      if (match(l, /\(([0-9]+)\)/)) t += substr(l, RSTART + 1, RLENGTH - 2)
      k = split(l, w, /[[:space:]]*\|[[:space:]]*/)
      for (i = 1; i <= k; i++) { split(w[i], x, /[[:space:]]+/)
        if (x[2] ~ /^passed/) p += x[1]; else if (x[2] ~ /^failed/) f += x[1]; else if (x[2] ~ /^(skipped|todo)/) s += x[1] }
      seen = 1 }
    END { if (!seen || gone || (rsel && !rseen) || (wsel && !wseen)) t = p = f = s = ""; else { t += 0; p += 0; f += 0; s += 0 }
      printf "{\"files\":%s,\"total\":%s,\"passed\":%s,\"failed\":%s,\"skipped\":%s}\n", (sf ? files + 0 : "null"), n(t), n(p), n(f), n(s) }'
}
# The two forms a blocked line's reason starts with when the card stops for the owner's yes (block(), lib/card.sh):
# YES, to a visible change, and LINTYES, to a change of lint policy (lintpolicy(), lib/lint.sh) and no visible change.
# Set by names() (lib/prompts.sh), and by the snapshot's reader of the card records (recordsnow(), commands/snapshot.sh),
# which runs before the pack is read.
# shellcheck disable=SC2034 # YES and LINTYES are read in lib/card.sh, lib/issues.sh, lib/views.sh and commands/snapshot.sh
yesforms() { # <owner>
  YES="visible to customers or staff: needs $1's yes: "
  LINTYES="lint policy: needs $1's yes: "
}
# The first line of the reason a card is blocked with when its session changed nothing and said why (nochange(),
# lib/followups.sh): NOCHANGE, for a main-red fix card whose cases still fail NCRED and those cases, the sentence of
# its kept folder (nckept()), NCREPLY and the session's last reply. Its cause is the one that reply names, one a card,
# so the repeat count (repeatfile(), lib/repeats.sh) leaves it out.
# shellcheck disable=SC2034 # NOCHANGE, NCRED and NCREPLY are read in lib/followups.sh and lib/repeats.sh
NOCHANGE='the session made no change, so there is nothing to review.' NCRED=' Its cases on main as it is now: ' NCREPLY=' Its last reply: '
nckept() { printf " Its session's output and errors are kept in kept/%s/." "$1"; } # <card>
# The reasons a card is blocked with, after "<step>: ", when its session changed nothing and waits for the owner
# (asks() and ownerwait(), lib/donewhen.sh): ASKSOWNER for older cards that ended in a question, NEEDSOWNER with the
# decision its `NEEDS-OWNER: <the decision>` line names. Neither card is given back by the engine (testpick()).
# shellcheck disable=SC2034 # read in lib/donewhen.sh, lib/push.sh and lib/testaction.sh
ASKSOWNER='the session changed nothing and asks the owner: ' NEEDSOWNER="the session changed nothing and waits for the owner's decision: "
# One loop and host sample (README.md), appended to SAMPLES; only the loop writes there. Kept to 14 days of
# minutes. A reading the host does not give is null.
# wait, while the loop runs or the weekly limit guard pauses it and an issue waits: {"<issue>": <cause>} for the issues
# of the line (upnext's whole list, less those a rule other than the guard leaves out, that wait for the owner's yes
# before their build or that are stuck) up to and with the first one the pick would take. Each issue before that one
# waits on its own cause: "held" (the control record holds it), "guard" (the usage guard holds its seats) or a
# dependency, "overlap" for a covering card or when this loop added its Depends on: line (overlap(), OVL_SEEN; after a
# restart it reads "Depends on"), else "Depends on". The one the pick would take waits on "guard" while the guard
# pauses the loop (state "paused by guard"), else on "machine hold" while the machine hold stands (a fault of the
# machine, not a red main: machineheld(), lib/mainred.sh), else on "cap" while every slot is taken or the machine
# holds it back (room(), ROOMF); with none of these it waits on nothing and is not named. A red main holds no pick
# back: a card that waits for main's fix leaves its slot (mainwait()). The metrics add these up per card (waitWhy,
# jq/metrics.jq).
sample() { # <slots in use> <cap> <loop state> [the machine hold, while one stands]
  local load mem disk queued='' issues line='' w='' ovl room k full
  # Count the same saved queue as the pick. Without a recent list the count is unknown.
  exec 6>>"$SAMPLES.lock" && flock -n 6 || return 0
  p_newer "$ISSUES" "$SAMPLE" && issues=$(issuesopen) && line=$(upnext "$issues" '' all 2>/dev/null) \
    && queued=$(jq -e 'map(select((.hold | not) and .rule == null and (.waits == [] or .forced) and (.before | not))) | length' <<<"$line" 2>/dev/null) || { queued=''; line=''; }
  if [ -n "$line" ] && { [ "$3" = running ] || [ "$3" = "paused by guard" ]; }; then
    ovl=$(for k in "${!OVL_SEEN[@]}"; do [[ ! $k =~ ^[0-9]+$ ]] || echo "$k"; done | jq -cs .) || ovl='[]'
    room=$(jq -r '.issue | numbers' "$ROOMF" 2>/dev/null) || room=''
    full=false; [[ ${2:-} =~ ^[0-9]+$ && $1 =~ ^[0-9]+$ ]] && [ "$2" -gt 0 ] && [ "$1" -ge "$2" ] && full=true
    local cover
    cover=$(ovlread) || return 1
    w=$(jq -c --argjson cover "$cover" --argjson ovl "$ovl" --arg room "$room" --arg st "$3" --arg mhold "${4:-}" --argjson full "$full" '
      def guarded: .rule | IN("the weekly limit guard", "the usage guard");
      def why: if .hold then "held" elif guarded then "guard"
        elif .waits != [] and (.forced | not) then $cover["#\(.number)"] as $ref | (if (.number | IN($ovl[])) or (.waits | index([$ref])) then "overlap" else "Depends on" end) else null end;
      [.[] | select((.rule == null or guarded) and (.stuck | not) and (.before | not))] as $l
      | ([range($l | length) | select($l[.] | why == null)] | first) as $i
      | [$l[:(if $i == null then ($l | length) else $i + 1 end)][]
        | {key: (.number | tostring), value: (why // (if $st == "paused by guard" then "guard" elif $mhold != "" then "machine hold" elif $full or (.number | tostring) == $room then "cap" else null end))}
        | select(.value != null)] | from_entries | select(. != {})' <<<"$line" 2>/dev/null) || w=''
  fi
  load=$(p_load); mem=$(p_mem)
  disk=$(diskfree) || disk=''
  jq -cn --argjson s "$1" --argjson c "${2:-null}" --arg st "$3" --arg l "$load" --arg m "$mem" --arg d "$disk" --arg q "$queued" --argjson w "${w:-null}" '
    def n: tonumber? // null;
    {time: (now | todate), slots: $s, cap: $c, state: $st, queued: ($q | n), load: ($l | n), memUsedKb: ($m | split(" ")[0] | n), memTotalKb: ($m | split(" ")[1] // "" | n),
     diskFreeKb: ($d | n)} + (if $w == null then {} else {wait: $w} end)' 2>/dev/null | stdb append samples 2>/dev/null || return 0
  stdb keep samples 30000 20160 2>/dev/null || return 0
}
