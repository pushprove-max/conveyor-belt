#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# dashboard.sh [--install|--uninstall|--restart|--loop|--publish|--update|--history|--work|--tuning [--local]|--perf --range <range> [--local]|--older|--donewhen|--shot|--excerpts|--reviews|--diff|--debug|--bench] --the collector of the Conveyor dashboard (the
# strip-down to Conveyor). It writes one file, data.js in the project's external Board folder (`conveyor.sh state-dir --dashboard`)
# (`window.DASH = {...};`), which the static page in .claude/dashboard/ reads, through the page server's /events as it
# changes, or every 15 s when that stream is not open, and beside it limit.json, the usage limit alone, which the
# plugin's pane in Claude Code reads. No model call, ever.
# No argument collects once; --loop collects every 60 s (every 600 s while the live feed's idle.json says idle:
# pause), serves the page (dashboard_server.py), runs the live Conveyor feed (dashboard_stream.py) and is what
# --install runs as a user service; between cycles it also runs sync-install.sh when it is beside this script (a
# release folder has none), which reinstalls the main checkout's packages when they no longer match its lockfiles, and
# --update, which checks for service updates on the build machine. A checkout Board restarts on new code.
# It also fast-forwards main to origin/main when it has no installed engine or the build machine is remote.
# The live feed: Conveyor's part comes from one long-lived `conveyor.sh watch` per record, which
# dashboard_stream.py keeps in stream.json and publishes with --publish: data.js built again at once from that and
# the other parts as the last cycle read them (cache/part-*.json), so a card's step is on the page in seconds while
# the usage limit, the decisions and the lanes keep the cycle's pace. A cycle reads Conveyor itself (the one ssh
# command below) only when neither stream.json nor stream-alive.json is fresh (stream_conv): the feed is not running.
#
# What it reads, each read only:
#   conveyor  `conveyor.sh snapshot` for every record conveyor/host.json names, in one ssh command to that host
#             (to host.json's `ssh` target), or in one command here on one machine (hostof), with each record's
#             GitHub address, the time of its last push that worked.
#   decisions the open decisions (decision.sh list) of each record's ledger, the file the host file's records[].ledger
#             names on this machine, each with its record's repo; a record that names none has none. An answer that is recorded is done: there is no main session to
#             send it to any more, so nothing waits on its message.
#   limit     the account's usage limit and list-price cost (dashboard_limit.py), with its own cache under cache/, and
#             every Claude account's usage, this machine's and (over ssh, at most once a TTL) the Conveyor host's;
#             on one machine they are the same accounts, read once.
#   lanes     each record's Fast lane worktree and Research lane worktree on this machine: the folders the host
#             file's records[].lanes.fast.worktree and records[].lanes.research.worktree name.
#   foremen   each Foreman of this machine (foremen()): a project's, or a group's of the host file's foreman.groups.
#
# The data contract, {updatedAt, panels} with one part per panel of the page, is in dashboard_panels.sh, beside the
# Python panel builder call (pylib.snapshot.panels) and its standalone jq fallback (PANELS_JQ).
# Test seams: CONVEYOR_DASHBOARD_DIR, CONVEYOR_MAIN, CONVEYOR_WORKSPACES, CONVEYOR_SCRATCH, CONVEYOR_HOST_OS,
# XDG_CONFIG_HOME (where the host file is).
# Standalone (plan A9): the Board sources no support script of the project's (paths.sh, host-services.sh,
# peer-runtime.sh, .githooks/lib-workspaces.sh), so it runs from the release-1 files alone. The few values it took from
# them are resolved below, each by the same rule as its twin there.
set -uo pipefail
export GIT_OPTIONAL_LOCKS=0  # sampling never writes a worktree's index
HERE=$(cd "$(dirname "$0")" && pwd)
# The Mac's GNU tools (stat -c, date -d, xargs -d) lead PATH, ahead of a login shell's /usr/bin; --install writes this
# PATH into the job. Twin of paths.sh's Mac PATH repair.
if [ "$(uname -s)" = Darwin ]; then
  # Prepended even when already on PATH: one behind /usr/bin would leave Bash 3.2 and the BSD tools first.
  for d in /opt/homebrew/bin /opt/homebrew/opt/*/libexec/gnubin; do [ ! -d "$d" ] || PATH=$d:$PATH; done
  export PATH
fi
# The page server's Python: the Board's own virtualenv, which `conveyor.sh setup` fills from requirements.txt and
# `conveyor.sh doctor` checks (the same path in conveyor.sh's BOARD_VENV).
BOARD_PY=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
# This machine's host file (plan section 6): the Conveyor host, its ssh target and its checkout, read by conveyor().
HOST_FILE=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
# This machine's primary checkout: CONVEYOR_MAIN, which a Board installed outside any checkout is given (--install
# keeps it in the job); else this script's git common dir, so a worktree's copy and main's read the same checkout
# (twin of paths.sh's PP_MAIN). Never the host file's `main`: that is the Conveyor host's checkout, on another machine
# when the Board runs on the Mac. Resolved on first use so subcommands that need no checkout skip git.
PP_MAIN=${CONVEYOR_MAIN:-}
HERE_IN_GIT=''
ensure_main() {
  [ -z "$PP_MAIN" ] || return 0
  PP_MAIN=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || PP_MAIN=''
  case $PP_MAIN in
    */.git) PP_MAIN=${PP_MAIN%/.git}; HERE_IN_GIT=1 ;;
    *) echo "dashboard: cannot resolve the primary checkout from $HERE (git common dir: ${PP_MAIN:-none}); set CONVEYOR_MAIN" >&2; exit 1 ;;
  esac
}
# The worktrees folder whose sessions count in this project's cost (limit): CONVEYOR_WORKSPACES, else the parent of
# main's linked worktree Fast-lane, else of its first linked worktree; empty when there is none or two Fast-lane
# folders disagree. The lanes are not read from it: lanes() reads each record's from the host file. Twin of
# pp_workspaces_dir in .githooks/lib-workspaces.sh: a change to one is made to both. Deferred to limit().
workspaces_dir() {
  if [ -n "${CONVEYOR_WORKSPACES:-}" ]; then printf '%s\n' "$CONVEYOR_WORKSPACES"; return 0; fi
  local line wt first='' lane='' main=1
  while IFS= read -r -d '' line; do
    case $line in "worktree "*) wt=${line#worktree } ;; *) continue ;; esac
    if [ -n "$main" ]; then main=''; continue; fi
    [ -n "$first" ] || first=${wt%/*}
    if [ "${wt##*/}" = Fast-lane ]; then
      [ -z "$lane" ] || [ "$lane" = "${wt%/*}" ] || return 1
      lane=${wt%/*}
    fi
  done < <(git -C "$PP_MAIN" worktree list --porcelain -z 2>/dev/null)
  wt=${lane:-$first}
  [ -n "$wt" ] || return 1
  printf '%s\n' "$wt"
}
PP_WORKSPACES=${CONVEYOR_WORKSPACES:-}
PP_WORKSPACES_SET=${CONVEYOR_WORKSPACES:+1}
ensure_workspaces() {
  [ -z "$PP_WORKSPACES_SET" ] || return 0
  PP_WORKSPACES=$(workspaces_dir) || PP_WORKSPACES=''
  PP_WORKSPACES_SET=1
}
# The scratch folder dashboard_limit.py counts closing review copies in: one per primary checkout, so one project's
# closing-review spend is its own; a project may set its own. Deferred to limit().
PP_SCRATCH=${CONVEYOR_SCRATCH:-}
ensure_scratch() {
  [ -z "$PP_SCRATCH" ] || return 0
  local LC_ALL=C
  PP_SCRATCH=${TMPDIR:-/tmp}/conveyor/scratch/${PP_MAIN//[^A-Za-z0-9]/-}
}
# CONVEYOR_HOST_OS drives either branch in a test (twin of host-services.sh's hs_os and dashboard_term_service.sh's term_host_os).
host_os() { printf '%s' "${CONVEYOR_HOST_OS:-$(uname -s)}"; }
# The & is escaped: from Bash 5.2 a bare & in the replacement is the match (twin of dashboard_term_service.sh's term_xml).
xml() { local s=${1//&/\&amp;}; s=${s//</\&lt;}; printf '%s' "${s//>/\&gt;}"; }
# The cycle runs this script again as "$HERE/$NAME.sh"; the mark tells tools/closure.sh what that load reaches.
NAME=dashboard # closure: load
# The Board's folder: the project's external dashboard folder outside the checkout, as `conveyor.sh state-dir --dashboard`
# names it (the engine beside this Board's files). A folder that cannot be named (a host file that cannot be read)
# stops the Board, as it stops the engine. Resolved on first use so --check, --uninstall and --restart skip state-dir.
OUT=${CONVEYOR_DASHBOARD_DIR:-}
OUT_DEFAULT=0
CACHE=${OUT:+$OUT/cache}
ensure_out() {
  if [ -z "$OUT" ]; then
    OUT=$(CONVEYOR_MAIN=$PP_MAIN bash "${HERE%/*/*}/conveyor/conveyor.sh" state-dir --dashboard) && [ -n "$OUT" ] \
      || { echo "dashboard: the Board's folder cannot be named; set CONVEYOR_DASHBOARD_DIR" >&2; exit 1; }
  fi
  CACHE=$OUT/cache
}
# Each Claude account's usage reads and 429 deadline (dashboard_limit.py fetch and accounts): the machine's one folder,
# which the engine's guard and the Foreman's watcher use too, so no reader asks inside a wait another one was given.
ACCTS=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/accounts
# The Board's files the job runs and the page it copies: a Board in a git checkout takes the primary checkout's when
# that checkout carries the Board (a worktree's copy goes when the worktree does); a release install, a git clone or
# not, whose project carries no Board, and one outside any checkout, take their own. Resolved on first use.
BOARD='' VIEW_SRC=''
ensure_board() {
  [ -z "$BOARD" ] || return 0
  ensure_main
  if [ "${HERE%/*}" != "$PP_MAIN/.claude" ] && [ -d "$PP_MAIN/.claude/dashboard" ]; then
    if [ -z "$HERE_IN_GIT" ]; then
      git -C "$HERE" rev-parse --git-dir >/dev/null 2>&1 && HERE_IN_GIT=1 || HERE_IN_GIT=0
    fi
    if [ "$HERE_IN_GIT" = 1 ]; then BOARD=$PP_MAIN/.claude; else BOARD=${HERE%/*}; fi
  else
    BOARD=${HERE%/*}
  fi
  VIEW_SRC=$BOARD/dashboard
}
TTL=300          # the usage read: asked again once its copy is this old, so a 60 s collection stays under its rate limit
CYCLE_LIMIT=900  # --loop kills a cycle running longer (a hung read)
SSH_LIMIT=60     # the one ssh command; a snapshot lists GitHub's open issues, which takes seconds
ACTIVE=600       # a lane's session whose record moved in this many seconds is working (whole minutes: find -mmin)
HISTORY_TTL=60   # --history with no live feed (so no ledger key) gives the copy it built while it is this young
PUBLISH_LOCK_WAIT=10 # s to wait for another publish holding $CACHE/.publish.lock
PORT=${CONVEYOR_DASHBOARD_PORT:-8790}
RUN='' PUB='' SRV='' ALV='' STM='' LCK_FD=''
publish_unlock() {
  [ -n "${LCK_FD:-}" ] || return 0
  { exec {LCK_FD}>&-; } 2>/dev/null || true
  LCK_FD=''
}
# wait_srv <pid> -- wait up to 2 s for the page server to send WS close 1012 and exit; kill it if it hangs past 2 s.
wait_srv() {
  local p=$1 wd sp=''
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 0
  (
    # Reset cleanup's ignored SIGTERM and install the trap before spawning sleep 2 so kill -TERM kills and reaps it.
    trap - TERM
    trap '[ -z "$sp" ] || { kill "$sp" 2>/dev/null || true; wait "$sp" 2>/dev/null || true; }; exit 0' TERM
    sleep 2 &
    sp=$!
    wait "$sp" 2>/dev/null || true
    kill -KILL "$p" 2>/dev/null || true
  ) &
  wd=$!
  wait "$p" 2>/dev/null || true
  kill -TERM "$wd" 2>/dev/null || true
  wait "$wd" 2>/dev/null || true
}
cleanup() {
  local p
  trap '' TERM
  rm -rf "${RUN:-}" "${PUB:-}"
  publish_unlock
  for p in "$SRV" "$ALV" "$STM"; do [ -z "$p" ] || kill "$p" 2>/dev/null; done
  wait_srv "$SRV"
}
# The heartbeat, the page server and the live feed end with the loop, or the page would read a stopped collector as
# alive. A build's lock of data.js goes with it.
trap cleanup EXIT
trap 'exit 143' TERM

iso() { TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T\n' "$1"; }

# cached <key> <cmd>... -- the command's JSON, re-read once the copy is TTL old. Only a read that works and parses
# as JSON replaces the copy; a failed one keeps it. $RUN/st-<key> says which the caller got: fresh, stale (the last
# good copy) or not-measured (no copy: nothing is printed), and $RUN/why-<key> the reason. A failed read writes
# $CACHE/<key>.retry ("<retry-at epoch> <reason>"): until then the command is not run, so a 429 is not hit again
# every cycle. Retry-at is the `retry after <n> s` the command's stderr names, else the TTL. A shorter named wait is
# kept as named: dashboard_limit.py fetch names what is left of a 429 wait another reader of the account was given,
# and raised to the TTL it kept the first collect after that wait from asking.
cached() {
  local key=$1 f=$CACHE/$1 tmp=$RUN/cache-$1 err=$RUN/err-$1 m=$CACHE/$1.retry at='' why='' rc=0 n st=''
  shift
  [ ! -s "$m" ] || read -r at why < "$m" || true
  if [ -s "$f" ] && [ $((NOW - $(stat -c %Y "$f"))) -lt $TTL ]; then st=fresh
  elif [[ $at =~ ^[0-9]+$ ]] && [ "$at" -gt "$NOW" ]; then :
  elif { "$@" > "$tmp" 2>"$err"; rc=$?; [ $rc -eq 0 ] && jq -e . "$tmp" >/dev/null 2>&1; }; then
    mv -f "$tmp" "$f" && rm -f "$m" && st=fresh
  else
    why=$(tail -n 1 "$err" | cut -c1-120)
    [ -n "$why" ] || { [ $rc -eq 0 ] && why='malformed response' || why='read failed'; }
    n=$(grep -oE 'retry after [0-9]+ s' "$err" | tail -n 1 | grep -oE '[0-9]+') || n=0
    n=$((10#${n:-0}))  # a leading zero must not read as octal
    [ "$n" -gt 0 ] || n=$TTL
    printf '%s %s\n' $((NOW + n)) "$why" > "$RUN/retry-$key" && mv -f "$RUN/retry-$key" "$m"
  fi
  [ -n "$st" ] || { [ -s "$f" ] && st=stale || st=not-measured; }
  printf '%s' "$st" > "$RUN/st-$key"; printf '%s' "$why" > "$RUN/why-$key"
  [ ! -s "$f" ] || cat "$f"
}

# Conveyor's snapshot, read where conveyor/host.json says Conveyor runs (hostof): one fixed command each cycle, over
# ssh to the build machine, or here on one machine. Over ssh the host's clock comes first (`date +%s`, a whole number;
# any other line is no answer), read after this machine's clock at the start (t0). For every record, in order, three lines: `conveyor.sh snapshot`, the checkout's origin address (empty when it names
# none) and the time its last push that worked was recorded (0 when there is none). Then a marker line, so an answer
# cut short is no answer. The answer is one object: {host, local (true on one machine), reachable, error, records}; a record is {repo, snap, steered (it is the record on host.json's main: the
# one the Board steers through POST /control), repoUrl, lastPushAt, readAt (the snapshot's snapshotAt: when the build
# of the kept snapshot it printed began; null when it does not say; over ssh, by this machine's clock: less the most the
# host's clock can be ahead, the host's clock + 1 - t0, as dashboard_stream.py's clock_ahead(), so a snapshot built
# before a control's answer (X-Answered-At) is dated before it; one dated after the read ended once moved is dated t0)}. reachable is false when ssh itself did not get through (its exit 255, or
# the time limit) and true when the host answered, whatever it said; records is null, with the reason in error, unless
# every record answered with a snapshot: never an earlier answer, and never a part of the records.
# hostof -- what the one command of a read needs of the host file, as hostfile.sh (its one reader, which says the
# rules) gives it: host (the machine Conveyor runs on), main (the checkout of the record the Board steers), engine (the
# checkout whose conveyor.sh runs), target (host.json's own `ssh`; empty on one machine, where every read runs here)
# and recs (its records, [{repo, main}]); remote is 1 when the file names a build machine, even one it does not say
# all of. 1, with why naming the field that is wrong, when it does not say them.
hostof() {
  local r rc=0
  host='' main='' engine='' target='' recs='' why='' remote=''
  r=$(bash "$HERE/hostfile.sh" "$PP_MAIN") || rc=$?
  { IFS= read -r -d '' host; IFS= read -r -d '' main; IFS= read -r -d '' engine; IFS= read -r -d '' target
    IFS= read -r -d '' recs; IFS= read -r -d '' why; IFS= read -r -d '' remote; } < <(jq -j '(.host // ""), "\u0000", (.main // ""), "\u0000",
      (.engine // ""), "\u0000", (.target // ""), "\u0000", (.records | if . == null then "" else tojson end), "\u0000",
      (.error // ""), "\u0000", (if .local == false then "1" else "" end), "\u0000"' <<<"$r" 2>/dev/null)
  [ "$rc" = 0 ] || { why=${why:-the host file could not be read}; return 1; }
}
# shellcheck source=.claude/scripts/dashboard_ssh.sh
. "$HERE/dashboard_ssh.sh" || exit 1

# --check, for doctor (conveyor/lib/setup.sh): whether the Board reads the project where the host file says Conveyor
# runs (hostof), by the read every panel takes: the snapshot of every record (conveyor). Prints where, or why it
# cannot, and then fails. On one machine the Board's own copy of Conveyor must have its conveyor.sh.
check() {
  local host main engine target recs why remote out
  hostof || { echo "$why"; return 1; }
  [ -n "$target" ] || [ -f "$engine/conveyor/conveyor.sh" ] || { echo "the Board's copy of Conveyor at $engine has no conveyor/conveyor.sh"; return 1; }
  RUN=$(mktemp -d) || return 1
  out=$(conveyor)
  jq -e '.records | arrays' >/dev/null 2>&1 <<<"$out" || { jq -r '.error // "the Board read no snapshot"' <<<"$out" 2>/dev/null || echo "the Board read no snapshot"; return 1; }
  if [ -n "$target" ]; then echo "on the build machine $host, over ssh to $target"; else echo "on this machine ($host)"; fi
}

conveyor() {
  local host main engine target recs why remote cmd out rc=0 one=false read=0 t0 t1
  hostof || read=1
  [ -n "$remote" ] || one=true
  fail() { jq -cn --arg h "${host:-}" --argjson r "$1" --arg e "$2" --argjson l "$one" '{host: (if $h == "" then null else $h end), local: $l, reachable: $r, error: $e, records: null}'; }
  [ "$read" = 0 ] || { fail null "$why"; return 0; }
  cmd=$(jq -r --arg e "$engine/conveyor/conveyor.sh" 'map((.main | @sh) as $m | "CONVEYOR_MAIN=\($m) bash \($e | @sh) snapshot --live && { git -C \($m) remote get-url origin 2>/dev/null || echo; } && { stat -c %Y \"$(CONVEYOR_MAIN=\($m) bash \($e | @sh) state-dir)\"/pushed 2>/dev/null || echo 0; }") | join(" && ")
    + " && echo @@end"' <<<"$recs")
  [ -z "$target" ] || cmd="date +%s && $cmd && $(jq -r --arg c "$engine/conveyor" --arg s "$_REMOTE_GHHOST_SNIP" 'map("{ bash -c \($s | @sh) _ \($c | @sh) \(.main | @sh) 2>/dev/null || echo; }") | join(" && ")' <<<"$recs")"
  t0=$EPOCHSECONDS; out=$(onhost "$cmd" 2>"$RUN/err-conveyor") || rc=$?; t1=$EPOCHSECONDS
  case $rc in
    0) ;;
    255|124|137) fail false "$host did not answer: $(tail -n 1 "$RUN/err-conveyor" | tr -d '\r' | cut -c1-160 | grep . || echo "no answer in $SSH_LIMIT s")"; return 0 ;;
    *) fail true "$host answered, but its Conveyor gave no snapshot: $(tail -n 1 "$RUN/err-conveyor" | tr -d '\r' | cut -c1-200 | grep . || echo "exit $rc")"; return 0 ;;
  esac
  local snap_json
  snap_json=$(jq -ecRs --arg h "$host" --arg m "$main" --argjson recs "$recs" --argjson one "$one" --argjson ssh "$([ -n "$target" ] && echo true || echo false)" \
    --argjson t0 "$t0" --argjson t1 "$t1" --arg ghre "$GHURLRE" "$GHSLUGJQ"'
    def need(f): if f then . else error("shape") end;
    split("\n") as $a | (if $ssh then $a[1:] else $a end) as $l | ($recs | length) as $n
    | (if $ssh then $a[0] | need(test("^[0-9]{1,11}$")) | tonumber + 1 - $t0 else null end) as $ahead
    | need(($l | index("@@end")) == 3 * $n)
    | {host: $h, local: $one, reachable: true, error: null,
       records: [range(0; $n) as $i | ($l[3 * $i] | fromjson) as $s
         | $s | need(type == "object" and ([.needsYou.waiting, .needsYou.blocked, .belt, .landed] | all(type == "array"))
             and ([.queue, .health, .cost] | all(type == "object")))
         | {repo: $recs[$i].repo, snap: $s, steered: ($recs[$i].main == $m),
            repoUrl: ($l[3 * $i + 1] | ghurl),
            lastPushAt: ($l[3 * $i + 2] | tonumber? // 0 | if . > 0 then todate else null end),
            readAt: (if $ahead == null then ($s.snapshotAt | strings) // null
              else ($s.snapshotAt | strings | fromdate? | . - $ahead | if . <= $t1 then . else $t0 end | todate) // null end)}]}' <<<"$out" 2>/dev/null) \
    || { fail true "$host answered, but not with the snapshot of every record"; return 0; }
  _conveyor_record_urls "$snap_json" "$recs" "$out"
}

# What waits on the owner outside the cards: the open decisions of each project's ledger, the file the host file's
# records[].ledger names on this machine (never the Board's own checkout), each with its record's repo. A record that
# names no ledger has no decisions; a named ledger that does not read is a warning naming its record, beside the
# decisions of the ledgers that did. Also writes the owner's daily page (/digest.txt behind the login), one page a
# ledger, then the picker answers no ledger holds (empty with no ledger named); a run in which any named ledger failed
# keeps the last good page.
decisions() {
  local cfg=$HOST_FILE recs repo led got err='' errs=() leds=() named=0 nread=0 pages=true open=$RUN/decisions-open.jsonl
  [ -e "$cfg" ] || cfg=$PP_MAIN/conveyor/host.json
  recs='[]'
  if [ -e "$cfg" ]; then
    recs=$(jq -ec '[.records // [] | .[] | select(has("ledger")) | [(.repo | tostring), (.ledger | tostring)]]' "$cfg" 2>/dev/null) \
      || { jq -cn '{decisions: null, error: "conveyor/host.json records are not understood"}'; return 0; }
  fi
  : > "$OUT/.digest.txt.$$"; : > "$open"
  # NUL between fields: a path reaches decision.sh exactly as the host file has it (@tsv would double a backslash).
  # Each ledger's open decisions go to a file, never an argument: a long question would exceed the argument limit.
  while IFS= read -r -d '' repo && IFS= read -r -d '' led; do
    named=$((named + 1))
    if [ ! -e "$led" ]; then errs+=("no ledger for $repo at $led"); continue; fi
    if got=$(CONVEYOR_MAIN=$PP_MAIN CONVEYOR_LEDGER=$led bash "$HERE/decision.sh" list 2>"$RUN/err-decisions") \
        && got=$(jq -ce --arg r "$repo" 'arrays | map(select(.answeredAt == null) | {repo: $r, id, askedAt, question, options: (.options // null), proposedDefault: (.proposedDefault // null), source: (.source // null)})' <<<"$got" 2>/dev/null); then
      printf '%s\n' "$got" >> "$open"; nread=$((nread + 1)); leds+=("$led")
      { printf '# %s\n' "$repo" && CONVEYOR_MAIN=$PP_MAIN CONVEYOR_LEDGER=$led bash "$HERE/decision.sh" digest --no-picks 2>/dev/null && echo; } >> "$OUT/.digest.txt.$$" || pages=false
    else
      got=$(head -n 1 "$RUN/err-decisions" 2>/dev/null | cut -c1-200); errs+=("$repo: ${got:-the decision ledger could not be read}")
    fi
  done < <(jq -j '.[] | .[0], "\u0000", .[1], "\u0000"' <<<"$recs")
  # Picker answers name no project: one section after the projects, of those no read ledger holds a row for.
  [ "$nread" -eq 0 ] || { printf '# Picker answers no project ledger holds\n' && CONVEYOR_MAIN=$PP_MAIN bash "$HERE/decision.sh" digest --picks "${leds[@]}" 2>/dev/null; } >> "$OUT/.digest.txt.$$" || pages=false
  # The page is replaced only when every named ledger read: a page missing a project is a failed run. With no ledger
  # named, every one read and the page is empty: a removed ledger's decisions leave the page with it.
  if [ "${#errs[@]}" -eq 0 ] && $pages; then mv -f "$OUT/.digest.txt.$$" "$OUT/digest.txt"; else rm -f "$OUT/.digest.txt.$$"; fi
  [ "${#errs[@]}" -eq 0 ] || { err=$(printf '%s; ' "${errs[@]}"); err=${err%; }; }
  jq -cs --argjson none "$([ "$nread" -eq 0 ] && [ "$named" -gt 0 ] && echo true || echo false)" --arg e "$err" \
    '{decisions: (if $none then null else add // [] end), error: (if $e == "" then null else $e end)}' "$open"
}

# The usage limit and list-price cost. The usage read is Claude's own quota reading, the statusline's source, never a
# model call; dashboard_limit.py owns the math and keeps the only percent history there is, in cache/. The reading is
# one account's: after a switch the cached one and its retry deadline are dropped, so neither the other
# account's figure nor its 429 holds off this collect's read; each account's own 429 deadline, kept by
# dashboard_limit.py per account, still does. Prints {limit, error}.
# The Claude accounts of the Conveyor host (its host file's accounts and its own default login), each with its own
# usage, as the host's dashboard_limit.py reads them; over ssh to host.json's target, as conveyor() checks the host file.
# Prints the list.
hostaccounts() {
  local host main engine target recs why remote
  hostof && [ -n "$target" ] || { echo "no Conveyor host is named" >&2; return 1; }
  onhost "python3 $(jq -rn --arg p "$main" '$p | @sh')/.claude/scripts/dashboard_limit.py accounts \"\${XDG_CACHE_HOME:-\$HOME/.cache}/conveyor/accounts\"" | jq -ce 'arrays'
}
# Every Claude account the Board can read, each with its own usage: this machine's (dashboard_limit.py accounts, the
# account in use from claude-usage, which limit() has just read) and the
# Conveyor host's (hostaccounts, asked at most once a TTL: cached). Prints {here, host: {name, accounts, error}}. The
# emails are for the page alone.
accounts() {
  local here acc st host main engine target recs why remote
  # The account in use is shown from limit()'s reading, never read a second time (a second read kept it refused, 429).
  here=$(python3 "$HERE/dashboard_limit.py" accounts "$ACCTS" "$CACHE/claude-usage" 2>/dev/null | jq -ce 'arrays') || here=null
  # On one machine (the host file names no build machine: hostof) the Conveyor host is this machine: its accounts are
  # the ones just read, listed once, as the host's (no name: the page says "this machine"), so each shows what the
  # cards use it for.
  hostof
  if [ -z "$remote" ]; then
    jq -cn --argjson h "$here" '{here: [], host: {name: null, accounts: $h,
      error: (if $h == null then "the accounts on this machine were not read" else null end)}}'
    return 0
  fi
  acc=$(cached host-accounts hostaccounts) || acc=''
  st=$(cat "$RUN/st-host-accounts")
  jq -cn --argjson h "$here" --argjson a "${acc:-null}" --arg st "$st" --rawfile why "$RUN/why-host-accounts" --arg n "$host" \
    '{here: $h, host: {name: (if $n == "" then null else $n end), accounts: $a,
      error: (if $st == "fresh" then null elif $st == "stale" then "the accounts on the host were not read again (\($why)); showing the last read" else "the accounts on the host were not read: \($why)" end)}}'
}
limit() {
  ensure_workspaces
  ensure_scratch
  local st have now_in_use out acc cx=${CODEX_HOME:-$HOME/.codex}/sessions
  have=$(jq -r '.account.folder // empty' "$CACHE/claude-usage" 2>/dev/null)
  now_in_use=$(python3 "$HERE/dashboard_limit.py" account | jq -r .folder)
  # A reading of another account goes, with the retry deadline. A deadline beside no reading of an account goes too:
  # it cannot be told whose it is (a 429 of the account switched from would hold the read of the one in use back).
  if [ -z "$have" ]; then rm -f "$CACHE/claude-usage.retry"
  elif [ "$have" != "$now_in_use" ]; then rm -f "$CACHE/claude-usage" "$CACHE/claude-usage.retry"; fi
  # With the cache folder, fetch honours and keeps the account's own 429 deadline, which outlives the switch above.
  cached claude-usage python3 "$HERE/dashboard_limit.py" fetch "$now_in_use" "$ACCTS" > /dev/null
  st=$(cat "$RUN/st-claude-usage")
  acc=$(accounts) || acc=null
  # The pack's model prices, added models and aliases win over the built-in table here too (use_prices); a pack that
  # does not read has none.
  if out=$(PP_HOST="$HOST_FILE" PP_SCRATCH=$PP_SCRATCH PP_PRICES=$(jq -c '.prices // {}' "$PP_MAIN/.conveyor/project.json" 2>/dev/null) python3 "$HERE/dashboard_limit.py" build "$st" "$CACHE/claude-usage" "$NOW" "$CACHE" "$HOME/.claude/projects" "$cx" "$PP_MAIN" ${PP_WORKSPACES:+"$PP_WORKSPACES"} 2>"$RUN/err-limit") \
      && jq -e 'objects' >/dev/null 2>&1 <<<"$out"; then
    jq -c --arg st "$st" --rawfile why "$RUN/why-claude-usage" --argjson acc "$acc" '(.codex | objects) |= del(.history)
      | {limit: (. + {reading: $st}), error: (if $st == "fresh" then null elif $st == "stale" then "the usage read failed (\($why)); showing the last reading" else "the usage limit was not read: \($why)" end), accounts: $acc}' <<<"$out"
  else jq -cn --arg e "$(tail -n 1 "$RUN/err-limit" | cut -c1-200)" --argjson acc "$acc" '{limit: null, error: ("the usage limit could not be built" + (if $e == "" then "" else ": " + $e end)), accounts: $acc}'; fi
}

# latest_cwd <record> -- the folder a Claude session's record says it works in now: the cwd of the last of its lines
# that carry one, reading backward in growing tail chunks before falling back to a full-file scan so distant or
# boundary-straddling lines are never missed.
latest_cwd() {
  local f=$1 size chunk out
  local jqf='reduce (inputs | fromjson? | objects | .cwd? | strings | select(length > 0 and (contains("\n") | not))) as $c (null; $c) | strings'
  [ -r "$f" ] || return 0
  size=$(stat -Lc %s -- "$f" 2>/dev/null) && [ "$size" -gt 0 ] 2>/dev/null || return 0
  for chunk in 65536 262144 1048576; do
    [ "$size" -gt "$chunk" ] || break
    out=$(tail -c "$chunk" -- "$f" 2>/dev/null | tail -n +2 | grep -aF '"cwd":' | jq -rRn "$jqf" 2>/dev/null) || out=''
    [ -z "$out" ] || { printf '%s\n' "$out"; return 0; }
  done
  grep -aF '"cwd":' -- "$f" 2>/dev/null | jq -rRn "$jqf" 2>/dev/null || true
}

# Whether an untracked or ignored file in lane worktree <dir> collides with a path that main tracks (and HEAD does not),
# so `git checkout --no-overwrite-ignore -B <branch> main` (conveyor/lib/lane.sh lanereset()) would refuse.
lane_reset_blocked() { # <worktree>
  local d=$1 p q
  while IFS= read -r -d '' p; do
    [ -n "$p" ] || continue
    if [ -L "$d/$p" ] || { [ -e "$d/$p" ] && [ ! -d "$d/$p" ]; }; then return 0; fi
    if [ -d "$d/$p" ] && IFS= read -r _ < <(git -C "$d" ls-files --others -- "$p" 2>/dev/null); then return 0; fi
    q=$p
    while [[ $q == */* ]]; do
      q=${q%/*}
      if { [ -L "$d/$q" ] || { [ -e "$d/$q" ] && [ ! -d "$d/$q" ]; }; } && ! git -C "$d" cat-file -e "HEAD:$q" 2>/dev/null; then return 0; fi
    done
  done < <(git -C "$d" diff --no-renames -z --name-only --diff-filter=A HEAD main 2>/dev/null)
  return 1
}

# One lane's worktree on this machine: {present, branch, ahead, subject, first, dirty, tracked, resetBlocked, run}. ahead is the commits it
# has that main does not, subject the newest of them and first the oldest (the title Conveyor gives a card of a
# branch that names no issue); dirty counts its files with an uncommitted change, new files too, tracked those of
# them git already tracks (the changes lane fast land and reset refuse: lanehere, conveyor/lib/lane.sh), and
# resetBlocked is true when an untracked or ignored file collides with a path main tracks (checkout -B refuses it).
# run is the session updated last across all four CLIs. A folder that is not there is {present: false}.
lane() { # <worktree>
  local d=$1 br ahead=null subj='' first='' dirty=null tracked=null rb=false st f g c cwd run=null
  [ -e "$d/.git" ] || { echo '{"present":false}'; return 0; }
  br=$(git -C "$d" symbolic-ref -q --short HEAD 2>/dev/null) || br=''
  if ahead=$(git -C "$d" rev-list --count main..HEAD 2>/dev/null); then
    [ "$ahead" = 0 ] || { subj=$(git -C "$d" log -1 --format=%s 2>/dev/null); first=$(git -C "$d" log --reverse --format=%s main..HEAD 2>/dev/null | head -n 1); }
    ! lane_reset_blocked "$d" || rb=true
  else ahead=null; fi
  st=$(git -C "$d" status --porcelain --untracked-files=all 2>/dev/null)
  dirty=$(grep -c . <<<"$st") || dirty=${dirty:-0}
  [[ $dirty =~ ^[0-9]+$ ]] || dirty=null
  # A line of a new file starts ??; each other line is a tracked change.
  tracked=$(grep -c '^[^?]' <<<"$st") || tracked=${tracked:-0}
  [[ $tracked =~ ^[0-9]+$ ]] || tracked=null
  # The newest record in the folder's ~/.claude/projects entry (Claude Code's folder naming; twin of pp_session_log).
  f=$(ls -t "$HOME/.claude/projects/$(sed 's/[^a-zA-Z0-9]/-/g' <<<"$d")"/*.jsonl 2>/dev/null | head -1)
  # Claude Code files a session under the folder it began in, and each record carries the folder it works in now
  # (cwd): a session begun in the main checkout or in a folder of the lane, working in the lane, is filed elsewhere.
  # A newer record that moved in the last ACTIVE seconds, whose latest cwd is the lane or a folder in it, is the run;
  # a session filed under the lane whose latest cwd has left it is not. The records that moved in the last ACTIVE
  # seconds, each with its latest cwd, are LANE_ACTIVE, which lanes() lists once a cycle.
  cwd=''
  if [ -n "$f" ]; then
    g=''
    while IFS=$'\t' read -r g c; do [ "$g" != "$f" ] || { cwd=$c; break; }; done <<<"$LANE_ACTIVE"
    [ "$g" = "$f" ] || cwd=$(latest_cwd "$f")
  fi
  case $cwd in ''|"$d"|"$d"/*) ;; *) f='' ;; esac
  while IFS=$'\t' read -r g c; do
    [ -n "$g" ] || continue
    [ -z "$f" ] || [ "$g" -nt "$f" ] || continue
    case $c in "$d"|"$d"/*) f=$g ;; esac
  done <<<"$LANE_ACTIVE"
  # The record is read in whole lines, however long, up to its first timestamp and first prompt and no further.
  [ -z "$f" ] || run=$(jq -cRn --argjson last "$(stat -c %Y "$f")" --argjson now "$NOW" --argjson active "$ACTIVE" '
      def prompt: select(.type == "user" and .isSidechain != true) | .message.content
        | if type == "string" then . else (arrays | map(select(.type == "text") | .text) | join(" ")) end | strings | select(length > 0);
      (label $done | foreach ((inputs | fromjson? | objects), null) as $o ({s: null, t: null};
         if $o then .s //= ([$o.timestamp | strings][0]) | .t //= ([$o | prompt][0]) else . end;
         if $o == null or (.s and .t) then ., break $done else empty end)) as $r
      | {startedAt: $r.s, lastAt: ($last | todate), active: ($now - $last < $active),
         topic: ($r.t | if . then gsub("\\s+"; " ") | .[0:160] else null end)}' "$f" 2>/dev/null) || run=null
  jq -cn --arg b "$br" --argjson a "$ahead" --arg s "$subj" --arg f "$first" --argjson d "$dirty" --argjson t "$tracked" --argjson rb "$rb" --argjson run "${run:-null}" \
    --arg path "$d" --argjson runs "$LANE_RUNS" '
    def n: if . == "" then null else . end;
    {present: true, branch: ($b | n), ahead: $a, subject: ($s | n), first: ($f | n), dirty: $d, tracked: $t, resetBlocked: $rb,
     run: ([$runs[$path], $run] | max_by(.lastAt))}'
}
# The lanes of every record of the host file, in its order: {records: [{repo, fast, research}]}. A lane is read from
# the folder the record's lanes.fast.worktree or lanes.research.worktree names on this machine (a path starting ~/
# is under the home folder), and is null when the record names none: a lane is the owner's own worktree, wherever
# `conveyor.sh lane fast create` or `lane research create` made it, and each writes its folder into the host file.
lanes() {
  local cfg=$HOST_FILE recs='[]' repo f r out='[]' LANE_ACTIVE='' g
  local LANE_RUNS='{}' worktrees=()
  [ -e "$cfg" ] || cfg=$PP_MAIN/conveyor/host.json
  if [ -e "$cfg" ]; then
    recs=$(jq -ec --arg home "$HOME" 'def w: . // "" | if type != "string" then error("worktree")
        elif startswith("~/") then $home + .[1:] else . end;
        [.records // [] | .[] | [(.repo | tostring), (.lanes.fast.worktree | w), (.lanes.research.worktree | w)]]' "$cfg" 2>/dev/null) \
      || { jq -cn '{error: "conveyor/host.json records are not understood"}'; return 0; }
    mapfile -d '' -t worktrees < <(jq -j '.[] | .[1:][] | select(. != "") | ., "\u0000"' <<<"$recs")
    if (( ${#worktrees[@]} )); then
      LANE_RUNS=$(python3 "$HERE/dashboard_lane_run.py" --now "$NOW" --active "$ACTIVE" -- "${worktrees[@]}") || LANE_RUNS='{}'
    fi
  fi
  # The Claude records that moved in the last ACTIVE seconds, each with its latest cwd, one "<record><tab><cwd>" a
  # line: listed and read once a cycle, not once a lane.
  while IFS= read -r g; do
    LANE_ACTIVE+=$g$'\t'$(latest_cwd "$g")$'\n'
  done < <(find "$HOME/.claude/projects" -mindepth 2 -maxdepth 2 -name '*.jsonl' -mmin -$((ACTIVE / 60)) 2>/dev/null)
  while IFS= read -r -d '' repo && IFS= read -r -d '' f && IFS= read -r -d '' r; do
    f=$([ -z "$f" ] && echo null || lane "$f") && r=$([ -z "$r" ] && echo null || lane "$r") \
      && out=$(jq -c --arg repo "$repo" --argjson f "$f" --argjson r "$r" '. + [{repo: $repo, fast: $f, research: $r}]' <<<"$out") || return 1
  done < <(jq -j '.[] | .[] | ., "\u0000"' <<<"$recs")
  jq -c '{records: .}' <<<"$out"
}

# The Foremen of this machine, one a project or one a group (conveyor/foreman/lib.sh mine: a list of the host file's
# foreman.groups is one Foreman over the records it names; groups that name a project twice are not understood, and
# then each project has its own): {foremen: [{projects, group, held, session, waiter, watchers, since, lastWakeAt, waiting, pluginBugs,
# pluginBugsFile, pluginBugsUrl, pluginNotes}], error}; pluginBugs: how many plugin problems it noted (plugin-bugs.md,
# conveyor/foreman/stop.sh), pluginBugsFile: that file, pluginBugsUrl: its copy in the Board's folder
# (plugin-bugs/<first project>.txt, which the page server serves, as a browser opens no file:// link from an https
# page), pluginNotes: each note listed (a price note a filed line names is not, below) as {at, card, text, line} (stop.sh's "- <at> · card <card> · <text>"; at and card null
# for a line in no such form; line: the whole line, which the page's Dismiss names to POST /plugin-dismiss); all three
# null when it noted none. A Foreman's folder is foreman/ in the state folder of its first project (lib.sh's FD), which is the host file's stateDir for the host file's own checkout and that
# checkout's conveyor/state for any other (conveyor.sh's ST); the host file's own checkout is the one its main leads to, links followed, as the engine compares them. held: a session holds the role
# (its folder's mark names one), since: when the mark claimed it; lastWakeAt: when a wake was last relayed (last-wake.txt); waiting: the wakes owed to it, not relayed yet (pending/), the first line of
# each. The machine part adds its notes on blocked cards at each publish (fmlive, dashboard_panels.sh): with no mark and no note, no Foreman: held false, and the page says so. When the host file names
# an ssh target (host_is_remote, conveyor/lib/hostlocal.sh), the Foreman runs in a checkout here whose remote is that
# repository (host_local_main), so its folder is read there; with no such checkout, the host file's stateDir for its
# own checkout, else the Board's own foremen/<first project>/ (no Foreman runs here, and the host's notes need a folder
# on this machine). With an ssh target, the loop on
# the host notes a model with no built-in price in the host's folder (noprice(), conveyor/lib/control.sh), which this machine does not read: each such note the snapshot of one of the Foreman's projects
# gives (priceNotes, in <conveyor part>) is added to the folder read here, under the lock the loop takes. Once a model: price-notes.txt in the folder lists the models added, so a note dismissed or filed
# here does not come back; and none for a model a note in the file already names. A note so added whose model a snapshot names as filed or dismissed on the host (priceFiled) is taken out here, unless filed here or a snapshot of the Foreman's projects still gives its model a note; while no snapshot gives priceFiled, one whose model no snapshot of the Foreman's projects gives a note for is. A file can hold a filed line beside the note (stop.sh no longer adds one, but an older file can have it): the note of a model a filed line names is not listed (pluginNotes) or counted (pluginBugs), so Health does not offer File on GitHub for it again. The host's repeated-block notes (repeatnote(), conveyor/lib/repeats.sh; repeatNotes) are added the same way, once a signature (repeat-notes.txt), and none is taken out here.
# Resolve a remote host's local checkout for a Foreman group via conveyor/lib/hostlocal.sh.
foreman_remote_main() { # <host file> <repo>
  HOSTF=$1 CONVEYOR_MAIN=$PP_MAIN host_local_main "$2" 2>/dev/null
}
foremen() { # <conveyor part>
  local status
  local cfg=$HOST_FILE rows projects main hm sd here dir sid since wake f out='[]' waiting host engine target recs why remote bugs url away none fn is_rem=0 filed_ere
  # The model a price note (noprice()'s form) names, for each jq program below that reads one.
  local pm='def pmod: capture(" · No built-in price for (?<m>[^ :]+): ").m;'
  # The copies are made again each read: a Foreman whose notes are gone has none left.
  rm -rf "$OUT/plugin-bugs"
  [ -e "$cfg" ] || cfg=$PP_MAIN/conveyor/host.json
  [ -e "$cfg" ] || { echo '{"foremen":[],"error":null}'; return 0; }
  # hostof's main, ssh target and records (none from a file it cannot read): no records there is Needs you's "project".
  hostof || main='' recs=''
  HOSTF=$cfg host_is_remote 2>/dev/null && is_rem=1 || is_rem=0
  rows=$(jq -ec --arg hm "$main" --argjson dr "${recs:-[]}" '(.records // $dr) as $r | (.foreman.groups // []) as $g
      | select(($r | type == "array" and all(type == "object" and (.repo | type == "string") and (.main | type == "string")))
          and ($g | type == "array" and all(type == "array" and all(type == "string"))))
      | (if ([$g[][]] | length == (unique | length)) then $g else [] end) as $g
      | (if $hm == "" then null else $hm end) as $hm | (.stateDir | if type == "string" and . != "" then . else null end) as $sd
      | [$r[].repo] as $at
      | [$r[] | .repo as $n | (first($g[] | select(index($n))) // [$n]) | map(select(. as $x | $at | index($x)))]
      | unique_by(.[0]) | sort_by(.[0] as $n | $at | index($n))
      | map(. as $p | first($r[] | select(.repo == $p[0])) as $f
          | {projects: $p, main: $f.main, hm: ($hm // ""), sd: ($sd // "")})' "$cfg" 2>/dev/null) \
    || { jq -cn '{foremen: null, error: "conveyor/host.json records are not understood"}'; return 0; }
  while IFS= read -r -d '' projects && IFS= read -r -d '' main && IFS= read -r -d '' hm && IFS= read -r -d '' sd; do
    # With a remote host (hostlocal.sh), never probe records[].main locally; resolve via host_local_main.
    away='' none=''
    if [ "$is_rem" = 1 ]; then
      away=1
      here=$(foreman_remote_main "$cfg" "$(jq -r '.[0]' <<<"$projects")") && main=$here || none=1
    fi
    dir=$main/conveyor/state
    [ -z "$sd" ] || { [ "$main" != "$hm" ] && [ "$(cd "$main" 2>/dev/null && pwd -P)" != "$(cd "$hm" 2>/dev/null && pwd -P || echo "$hm")" ]; } || dir=$sd
    fn=$(jq -r '.[0]' <<<"$projects"); fn=${fn//[^A-Za-z0-9._-]/_}
    if [ -n "$none" ] && [ "$dir" != "$sd" ]; then dir=$OUT/foremen/$fn; else dir=$dir/foreman; fi
    # The host's notes for models with no built-in price (noprice()'s form) and its repeated-block notes (repeatnote()'s, lib/repeats.sh), one line each: once a model or signature, as the ledger (price-notes.txt, repeat-notes.txt) lists.
    filed_ere=$(tr -d '\n' < "${HERE%/*/*}/conveyor/foreman/filed-note.ere") || return 1
    [ -z "$away" ] || ( mkdir -p "$dir" && { flock -w 30 9 || exit 1
      while IFS= read -r -d '' k && IFS= read -r -d '' m && IFS= read -r -d '' n && IFS= read -r -d '' l; do
        ! grep -qxF -- "$m" "$dir/$k" 2>/dev/null || continue
        grep -qF -- "$n" "$dir/plugin-bugs.md" 2>/dev/null \
          || { [ -s "$dir/plugin-bugs.md" ] || printf '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n'; printf '%s\n' "$l"; } >> "$dir/plugin-bugs.md" || continue
        printf '%s\n' "$m" >> "$dir/$k"
      done < <(jq -j --argjson p "$projects" --arg filed "$filed_ere" "$pm"'.records | arrays | .[] | objects | select(.repo | IN($p[])) | .snap | objects | def one: strings | select(test("[\\r\\n]") or contains("\u0000") | not);
          ((.priceNotes | arrays | .[] | one | select(test("^- [^ ]+ · card - · No built-in price for (claude|gpt)-[A-Za-z0-9._\\[\\]-]+: ")) | pmod as $m | ["price-notes.txt", $m, " · No built-in price for \($m): ", .]),
           (.repeatNotes | arrays | .[] | one | select(test("^- [^ ]+ · card [^ ]+ · Repeated block: .+? \\([0-9]+ cards in [0-9]+ days\\): ") and (test($filed; "i") | not)) | capture(" · Repeated block: (?<s>.+?) \\([0-9]+ cards in [0-9]+ days\\): ").s as $s | ["repeat-notes.txt", $s, " · Repeated block: \($s) (", .])) | .[] | ., "\u0000"' "$1" 2>/dev/null)
      # A copy whose model a snapshot of the Foreman's projects still gives an open note for (priceNotes) stays: a
      # snapshot not rebuilt since two groups joined can name it in its old folder's priceFiled while it is open here.
      # A copy not filed here goes when a snapshot names its model as filed or dismissed on the host (priceFiled). While
      # no snapshot gives priceFiled, one whose model no snapshot of the Foreman's projects gives a note for goes instead: a
      # note they only stop giving may still be open on the host (the project that noted it left the group). The model, not
      # the line: another project of the group can give the same model's note with another time, which the loop above skips.
      cur=$(jq -ce --argjson p "$projects" "$pm"'[.records | arrays | .[] | objects | select(.repo | IN($p[]))]
          | select(length > 0 and all(.snap.priceNotes | type == "array")) | {n: [.[].snap.priceNotes[] | strings | pmod],
            f: any(.[]; .snap.priceFiled | type == "array"), g: [.[].snap.priceFiled | arrays | .[] | strings]}' "$1" 2>/dev/null) || exit 0
      b=$dir/plugin-bugs.md k=$dir/price-notes.txt
      [ -s "$b" ] && [ -s "$k" ] || exit 0
      gone=$(jq -Rnc --argjson c "$cur" --rawfile k "$k" --arg filed "$filed_ere" "$pm"'($k | split("\n")) as $k | [inputs
          | select(test("^- [^ ]+ · card - · No built-in price for [^ :]+: ") and (test($filed; "i") | not))
          | {l: ., m: pmod} | select(. as $o | ($k | index([$o.m]) != null)
            and ($c.n | index([$o.m]) == null) and (if $c.f then $c.g | index([$o.m]) != null else true end))]' "$b") || exit 1
      [ "$gone" != '[]' ] || exit 0
      # Its model leaves price-notes.txt too, so the note comes back when a snapshot gives it again (a group of the
      # Foreman's split for a time, and the note was in a project's snapshot this folder did not read). Each file is
      # written in a copy that keeps its mode, then moved over it.
      cp -p -- "$b" "$b.new" && jq -Rr --argjson g "$gone" '. as $l | select($g | any(.l == $l) | not)' "$b" > "$b.new" && mv -- "$b.new" "$b" || exit 1
      cp -p -- "$k" "$k.new" && jq -Rr --argjson g "$gone" '. as $m | select($g | any(.m == $m) | not)' "$k" > "$k.new" && mv -- "$k.new" "$k"; } 9>>"$dir/noprice.lock" ) \
      || echo "dashboard: the host's notes could not be added to or taken out of $dir/plugin-bugs.md" >&2
    sid='' since=''; { read -r sid since < "$dir/session"; } 2>/dev/null || true
    # Use /units' foreman line for this folder. With no role or settings it emits no status.
    status=''
    if [ -s "$dir/session" ] || [ -f "$dir/settings.json" ]; then
      status=$(CONVEYOR_FOREMAN_DIR="$dir" bash "${HERE%/*/*}/hooks/units-fetch.sh" foreman) || return 1
    fi
    [[ $since =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] || since=''
    wake=$(stat -c %Y "$dir/last-wake.txt" 2>/dev/null) && wake=$(iso "$wake") || wake=''
    waiting=$(PYTHONPATH="${HERE%/*/*}/conveyor" python3 -S -m pylib.snapshot.wakes "$dir") || return 1
    notes=$({ grep '^- ' "$dir/plugin-bugs.md" 2>/dev/null || true; } | jq -Rc '(capture("^- (?<at>[^ ]+) · card (?<card>[^ ]+) · (?<text>.*)$")
      // {at: null, card: null, text: ltrimstr("- ")}) + {line: .}' | jq -cs --arg filed "$filed_ere" "$pm"'def mod: (.line | pmod) // null; def filed: .line | test($filed; "i"); [.[] | select(filed) | mod | strings] as $f | map(select(filed or (mod as $x | $x == null or ($f | index([$x]) == null))))') || notes='[]'
    bugs=$(jq length <<<"$notes") || bugs=0
    url=plugin-bugs/$fn.txt
    [ "$bugs" -eq 0 ] || { mkdir -p "$OUT/plugin-bugs" && cp -- "$dir/plugin-bugs.md" "$OUT/$url" && chmod 644 "$OUT/$url"; } || url=''
    out=$(jq -c --argjson p "$projects" --arg sid "$sid" --arg s "$since" --arg w "$wake" --argjson q "$waiting" \
      --argjson nb "${bugs:-0}" --arg fb "$dir/plugin-bugs.md" --arg u "$url" --argjson nt "${notes:-[]}" \
      --arg status "$status" '
      def n: if . == "" then null else . end;
      ([$status | split("\n")[] | split("\t") | select(.[0] == "foreman")][0] // []) as $fm
      | . + [{projects: $p, group: ($p | length > 1), held: ($sid != ""), session: ($sid | n),
        waiter: {pid: ($fm[2] | tonumber? // null), commit: ($fm[3] | n), running: ($fm[5] == "1" and $sid != "" and $fm[4] == $sid), state: ($fm[8] | n)},
        watchers: [($fm[7] // "") | split(" ")[] | split(":") | {name: .[0], state: .[1]}],
        since: ($s | n), lastWakeAt: ($w | n), delivery: $q, waiting: $q.pendingSummary,
        pluginBugs: $nb, pluginBugsFile: (if $nb > 0 then $fb else null end), pluginBugsUrl: (if $nb > 0 then $u | n else null end),
        pluginNotes: (if $nb > 0 then $nt else null end)}]' <<<"$out") || return 1
  done < <(jq -j '.[] | (.projects | tojson), "\u0000", .main, "\u0000", .hm, "\u0000", .sd, "\u0000"' <<<"$rows")
  jq -c '{foremen: ., error: null}' <<<"$out"
}
# foreman_notes -- {<project>: when its Foreman last noted one of its blocked cards (a note's since, and the snapshot's foremanNoteAt, which a retry before the snapshot leaves)}: $CACHE/foreman-notes.json with the notes of $RUN/conveyor.json added, so the time stays once the note ends (a retry ends it). Writes $RUN/foreman-notes.json and .base so publish() commits it under .publish.lock without running jq again unless a concurrent build changed $CACHE/foreman-notes.json. A file that cannot be read, and a value that is no such time, count as none.
foreman_notes() { local f=$CACHE/foreman-notes.json old='' new
  [ ! -f "$f" ] || IFS= read -r -d '' old < "$f" || true
  new=$(jq -c --arg t '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' --arg o "$old" 'def ok: strings | select(test($t));
    # Keep the push note time separately so an expired note cannot revive an answered request.
    reduce (.records | arrays | .[] | objects | select(.repo | type == "string") | .repo as $p | .snap | objects |
      (.foremanNoteAt | ok | {p: $p, t: .}), (.needsYou | objects | .blocked | arrays | .[] | objects | . as $row
      | .foreman | objects | select(.note | type == "string") | .since | ok | {p: ($p, ("push/" + $p | select($row.push == true))), t: .})) as $x
      ((try ($o | fromjson | objects | with_entries(select(.value | ok))) catch null) // {}; .[$x.p] = ([.[$x.p] // "", $x.t] | max))' "$RUN/conveyor.json") || return 1
  if [ -n "${RUN:-}" ]; then
    printf '%s\n' "$new" > "$RUN/foreman-notes.json" || return 1
    printf '%s' "$old" > "$RUN/foreman-notes.base" || return 1
  fi
  printf '%s\n' "$new"
}
# foreman_notes_merge -- commits $RUN/foreman-notes.json into $CACHE/foreman-notes.json under .publish.lock (max-merging with jq only if another build modified $CACHE/foreman-notes.json since foreman_notes() read it).
foreman_notes_merge() {
  [ -s "$RUN/foreman-notes.json" ] || return 0
  local f=$CACHE/foreman-notes.json base='' cur='' new=''
  [ ! -f "$RUN/foreman-notes.base" ] || IFS= read -r -d '' base < "$RUN/foreman-notes.base" || true
  [ ! -f "$f" ] || IFS= read -r -d '' cur < "$f" || true
  IFS= read -r -d '' new < "$RUN/foreman-notes.json" || true
  [ "$new" != "$cur" ] || return 0
  if [ -f "$RUN/foreman-notes.base" ] && [ "$cur" = "$base" ]; then
    mv -f "$RUN/foreman-notes.json" "$f"
    return $?
  fi
  new=$(jq -c --arg t '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' --arg o "$cur" 'def ok: strings | select(test($t));
    reduce (objects | to_entries[] | select(.value | ok)) as $e
      ((try ($o | fromjson | objects | with_entries(select(.value | ok))) catch null) // {}; .[$e.key] = ([.[$e.key] // "", $e.value] | max))' "$RUN/foreman-notes.json") || return 1
  { printf '%s\n' "$new" > "$f.$$" && mv -f "$f.$$" "$f"; } || { rm -f "$f.$$"; return 1; }
}

# The data contract, the panel builder (pylib.snapshot.panels with standalone jq fallback PANELS_JQ) and the builds of data.js.
. "$HERE/dashboard_panels.sh" || exit 1
# The one parser of a GitHub remote's URL (GHURLRE, GHSLUGJQ), for the repoUrl of each record and the links of --older.
# shellcheck source=conveyor/lib/ghremote.sh
. "${HERE%/*/*}/conveyor/lib/ghremote.sh" || exit 1
# Shared local-checkout helpers for local and remote-SSH host.json setups (host_is_remote, host_local_main).
# shellcheck source=conveyor/lib/hostlocal.sh
. "${HERE%/*/*}/conveyor/lib/hostlocal.sh" || exit 1
# Shared host-reading portability helpers (p_mtimens).
# shellcheck source=conveyor/lib/portable.sh
. "${HERE%/*/*}/conveyor/lib/portable.sh" || exit 1

# publish_lock -- serializes the final staleness check, foreman-notes merge and atomic swap of data.js/limit.json
# (not the jq build). Uses a bounded flock on a persistent lock file under $CACHE so waiters never spin, the inode is
# never unlinked while contended, and a killed holder releases the lock immediately through the kernel. Released by
# publish_unlock (publish / EXIT trap).
publish_lock() {
  mkdir -p "$CACHE" || return 1
  local f=$CACHE/.publish.lock rc=0
  { exec {LCK_FD}>>"$f"; } 2>/dev/null || { echo "dashboard: could not open $f" >&2; return 1; }
  flock -w "$PUBLISH_LOCK_WAIT" "$LCK_FD" || rc=$?
  if [ "$rc" -eq 0 ]; then return 0; fi
  publish_unlock
  if [ "$rc" -eq 127 ]; then echo "dashboard: flock is required to lock $f" >&2
  else echo "dashboard: another build of data.js holds $f" >&2; fi
  return 1
}
# --history: the Landed, Metrics, Cost and Declined parts as data.js has them, but built from every entry: each
# record's `conveyor.sh history` (the lists whole, of which its snapshot holds the newest) laid into its record; its
# landings only when its day is the record's (near midnight the host's history can be of the next day, whose
# landings are not the record's day's). The page server gives it at GET /history, which the page asks for while one of those panels is shown, never with the
# live feed. Printed as {updatedAt, panels}, and kept in cache/history.json, with the ledger key it was built for in
# cache/history.key. The ledger key is cut from the live feed's records, with no host read
# (ledger_key). While the live feed's key is the kept one, the kept copy is printed; the page server's POST /control
# drops the kept copy and key, so the next ask builds again. With no key (no live feed, or a record with no
# historySum) the copy is printed while it is under HISTORY_TTL seconds old. The rest of each record is the live
# feed's (with none running, read as a cycle reads it), and the limit part is the one the last cycle kept. A host that gives no
# history of every record prints nothing: exit 1. The page server reads the same key and copy itself (kept_history).
# ledger_key <conveyor.json>: each record's repo, snapshot historySum (the cksum of its history less the Metrics cards'
# wait and run times, so any other change to an entry changes it, and the clock alone does not) and day, as one line;
# nothing and 1 when a record has no historySum.
ledger_key() {
  jq -ce '[.records[] | {repo, h: .snap.historySum, day: .snap.day}] | select(all(.[]; .h | type == "string"))' "$1"
}
history() {
  panels_use_py || panels_jq_init history || return 1
  local host main engine target recs why remote cmd f=$CACHE/history.json k=$CACHE/history.key at key='' live=''
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  stream_conv > "$RUN/conveyor.json" && live=1 && key=$(ledger_key "$RUN/conveyor.json") || key=''
  if [ -n "$key" ]; then  # the key before the copy: the copy is written before its key, and dropped after it
    [ "$(cat "$k" 2>/dev/null)" = "$key" ] && jq -ce 'objects' "$f" 2>/dev/null && return 0
  else
    at=$(stat -c %Y "$f" 2>/dev/null) && [ $(( $(date +%s) - at )) -lt $HISTORY_TTL ] && jq -ce 'objects' "$f" 2>/dev/null && return 0
  fi
  NOW=$(date +%s)
  hostof || { echo "dashboard: no history: $why" >&2; return 1; }
  cmd=$(jq -r --arg e "$engine/conveyor/conveyor.sh" 'map("CONVEYOR_MAIN=\(.main | @sh) bash \($e | @sh) history") | join(" && ") + " && echo @@end"' <<<"$recs")
  onhost "$cmd" > "$RUN/history" 2>"$RUN/err-history" \
    || { echo "dashboard: $host gave no history: $(hostwhy "$RUN/err-history" $?)" >&2; return 1; }
  { [ -n "$live" ] || conveyor > "$RUN/conveyor.json"; } && kept_parts limit || return 1
  jq -c --argjson recs "$recs" --rawfile h "$RUN/history" '($h | split("\n")) as $l | ($recs | length) as $n
    | if ($l | index("@@end")) != $n or (.records | type) != "array" then error("no history of every record") else . end
    | ([range(0; $n) as $i | {key: $recs[$i].repo, value: ($l[$i] | fromjson | objects)}] | from_entries) as $x
    | .records |= map($x[.repo] as $o | if $o == null then . else .snap |= ((if $o.day == .day then .landed = $o.landed else . end) | .metrics.cards = $o.metrics.cards
        | .cost.cards = $o.cost.cards | .cost.unpriced = $o.cost.unpriced | .declinedRest = $o.declinedRest) end)' \
    "$RUN/conveyor.json" > "$RUN/conveyor.whole" 2>"$RUN/err-history" && mv -f "$RUN/conveyor.whole" "$RUN/conveyor.json" \
    || { echo "dashboard: $host gave no history of every record" >&2; return 1; }
  panels history > "$RUN/out" && [ -s "$RUN/out" ] \
    && mv -f "$RUN/out" "$f" || return 1
  # The key of the copy now kept; none with no key, so a later live feed's key never matches a copy built without it.
  if [ -n "$key" ]; then printf '%s\n' "$key" > "$RUN/key" && mv -f "$RUN/key" "$k"; else rm -f "$k"; fi
  cat "$f"
}
# --work, --tuning [--local] and --perf --range <range> [--local], the Health panel's reads (work, tuning and perf, in
# dashboard_panels.sh): each is `conveyor.sh <kind> [<args>] --json` of the first record, or with <main> set of the host
# file's main, in one command to the host (firstread <kind> <1: on the Board's machine> <jq program> [<args>] [<main>];
# hostof, onhost), one JSON value or no reading. The page server gives each at GET /work, GET /tuning or GET /perf only
# when the page asks; no cycle and no live feed runs any of them, and none is kept.
# --work: what keeps the Conveyor host busy now, as {host, groups, other}: every record's busy cards (its groups), the
# heaviest first, and the busy processes no record's card owns, each command cut to 200 characters. --tuning: Machine
# tuning (lib/tuning.sh), or with --local the Board's own machine (this checkout's conveyor.sh), as {target (host or local),
# localAvailable (true only when the host file names a build machine), host, os, summary, scannedMs, command (the scan as run), items, fine}.
firstread() {
  local host main engine target recs why remote cmd a=false t=host e=${HERE%/*/*}/conveyor/conveyor.sh x=${4:+ $4}
  hostof || { echo "dashboard: no $1 reading: $why" >&2; return 1; }
  cmd=$(jq -er --arg e "$engine/conveyor/conveyor.sh" --arg k "$1$x" --arg m "${5:+$main}" 'if $m != "" then $m else first(.[] | .main) end | @sh | "CONVEYOR_MAIN=\(.) bash \($e | @sh) \($k) --json"' <<<"$recs") \
    || { echo "dashboard: no $1 reading: the host file names no record" >&2; return 1; }
  [ -z "$target" ] || a=true
  [ "$2" != 1 ] || { t=local host='this machine' target='' cmd="CONVEYOR_MAIN=${PP_MAIN@Q} bash ${e@Q} $1$x --json"; }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  onhost "$cmd" > "$RUN/$1" 2>"$RUN/err-$1" \
    || { echo "dashboard: $host gave no $1 reading: $(hostwhy "$RUN/err-$1" $?)" >&2; return 1; }
  jq -ces --arg h "$host" --arg t "$t" --arg c "$cmd" --argjson a "$a" "if length == 1 then .[0] | ($3) else error end" "$RUN/$1" 2>"$RUN/err-$1" \
    || { echo "dashboard: $host gave no $1 reading" >&2; return 1; }
}
# --older <repo> <test file>: the older runs and test edits of one test file of a record, which the snapshot leaves
# out: its `conveyor.sh history test <file>` and its origin's address, in one command to the host (hostof, onhost), as
# {file, olderRuns, olderEdits}, each run tagged with its card's issue and that issue's url as the Tests part's runs
# are. The page server gives it at GET /older, which the Tests page asks for when a file's Timeline is opened; never
# kept.
older() {
  local host main engine target recs why remote cmd
  hostof || { echo "dashboard: no older runs: $why" >&2; return 1; }
  cmd=$(jq -er --arg r "$1" --arg f "$2" --arg e "$engine/conveyor/conveyor.sh" 'first(.[] | select(.repo == $r) | .main | @sh)
      | "CONVEYOR_MAIN=\(.) bash \($e | @sh) history test \($f | @sh) && { git -C \(.) remote get-url origin 2>/dev/null || echo; }"' <<<"$recs") \
    || { echo "dashboard: no older runs: the host file names no record $1" >&2; return 1; }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  local rmain ghre rh=''
  rmain=$(jq -er --arg r "$1" 'first(.[] | select(.repo == $r) | .main)' <<<"$recs") || rmain=''
  [ -z "$target" ] || cmd="$cmd && $(jq -rn --arg c "$engine/conveyor" --arg m "$rmain" --arg s "$_REMOTE_GHHOST_SNIP" '"{ bash -c \($s | @sh) _ \($c | @sh) \($m | @sh) 2>/dev/null || echo; }"')"
  onhost "$cmd" > "$RUN/older" 2>"$RUN/err-older" \
    || { echo "dashboard: $host gave no older runs: $(hostwhy "$RUN/err-older" $?)" >&2; return 1; }
  [ -z "$target" ] || rh=$(jq -Rrs 'split("\n")[2] // ""' "$RUN/older")
  ghre=$(_ghurlre_for "$rmain" "$rh")
  jq -ceRs --arg r "$1" --arg ghre "$ghre" "$GHSLUGJQ"'split("\n") as $l | ($l[1] | ghurl) as $u
    | $l[0] | fromjson | objects | select((.olderRuns | type) == "array" and (.olderEdits | type) == "array")
    | .olderRuns |= map(objects | (.issue = ([.card | strings | capture("-(?<n>[1-9][0-9]{0,8})$").n | tonumber][0] // null))
        | . + {repo: $r, url: (if $u != null and .issue != null then "\($u)/issues/\(.issue)" else null end)})' "$RUN/older" 2>"$RUN/err-older" \
    || { echo "dashboard: $host gave no older runs" >&2; return 1; }
}
# --donewhen <repo> <card id>: a card's last Done-when check of a record, item by item, which the snapshot leaves out:
# its `conveyor.sh history donewhen <card id>`, in one command to the host (hostof, onhost), as {card, items: [{n, text,
# builder, reviewer}]}. The page server gives it at GET /donewhen, which the Board asks for when a card's Done-when line
# is opened; never kept.
# --excerpts <repo> <card id>: the lines a card's review findings cite, as each review kept them from the tree it read,
# which the snapshot leaves out: its `conveyor.sh history excerpts <card id>`, in one command to the host (hostof,
# onhost), as {card, excerpts: [{review, at, side, from, lines}]}. The page server gives it at GET /excerpts, which the
# Board asks for when a finding's place is opened; never kept.
# --reviews <repo> <card id>: a card's reviews, with their findings and answers, as --excerpts gives its lines: its
# `conveyor.sh history reviews <card id>`, as {card, reviews: [...]}. The page server gives it at GET /reviews.
# --diff <repo> <card id>: a card's unified diff, as --reviews gives its reviews: its `conveyor.sh history diff
# <card id>`, as {card, source, files: [{path, added, removed}], diff, truncated, totalBytes}. The page server gives
# it at GET /diff; never kept.
# --debug <repo> <round>: one debug run of the Tests page, which the snapshot leaves out: its `conveyor.sh history debug
# <round>`, in one command to the host, as {round, commit, main, moved, debuggers: [{id, text, diff, evidence}]}, each
# Evidence line compared on the host at the run's commit and on main now. The page server gives it at GET /debug,
# which the Tests page asks for when a file's Debug run box shows a round; never kept.
detail() { # <history kind> <what it is, for the messages> <the array the answer has> <repo> <its id>
  local host main engine target recs why remote cmd
  hostof || { echo "dashboard: no $2: $why" >&2; return 1; }
  cmd=$(jq -er --arg r "$4" --arg c "$5" --arg k "$1" --arg e "$engine/conveyor/conveyor.sh" 'first(.[] | select(.repo == $r) | .main | @sh)
      | "CONVEYOR_MAIN=\(.) bash \($e | @sh) history \($k) \($c | @sh)"' <<<"$recs") \
    || { echo "dashboard: no $2: the host file names no record $4" >&2; return 1; }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  onhost "$cmd" > "$RUN/$1" 2>"$RUN/err-$1" \
    || { echo "dashboard: $host gave no $2: $(hostwhy "$RUN/err-$1" $?)" >&2; return 1; }
  jq -ce --arg a "$3" 'objects | select(.[$a] | type == "array")' "$RUN/$1" 2>"$RUN/err-$1" \
    || { echo "dashboard: $host gave no $2" >&2; return 1; }
}
# --shot <repo> <card> <file>: one screenshot a card waiting for the owner's yes kept, in its kept folder on the host
# (shots/ of kept/<card> in the record's state folder: keepshots(), conveyor/lib/push.sh), as base64 on one ssh
# command. The page server (GET /shot) checks the card and file are of the shapes the snapshot names.
shot() {
  local host main engine target recs why remote cmd
  hostof || { echo "dashboard: no screenshot: $why" >&2; return 1; }
  cmd=$(jq -er --arg r "$1" --arg c "$2" --arg f "$3" --arg e "$engine/conveyor/conveyor.sh" 'first(.[] | select(.repo == $r) | .main | @sh)
      | "f=\"$(CONVEYOR_MAIN=\(.) bash \($e | @sh) state-dir)\"/kept/\($c | @sh)/shots/\($f | @sh) && [ -f \"$f\" ] && base64 < \"$f\""' <<<"$recs") \
    || { echo "dashboard: no screenshot: the host file names no record $1" >&2; return 1; }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  onhost "$cmd" 2>"$RUN/err-shot" || { echo "dashboard: $host gave no screenshot $3 of card $2: $(hostwhy "$RUN/err-shot" $?)" >&2; return 1; }
}
# --bench <repo> [<run>]: the Benchmarks tab's history (every run with each arm's figures, and the arms) or, with a
# run's id, that run's tasks by arm, which the snapshot leaves out: the record's `conveyor.sh bench swe history` or
# `bench swe show <run>`, in one command to the host (hostof, onhost). The page server gives it at GET /bench, which
# the tab asks for when it is shown and when a run is opened; it keeps a good reply for one bench state (bench_tag()).
bench() {
  local host main engine target recs why remote cmd
  hostof || { echo "dashboard: no benchmarks: $why" >&2; return 1; }
  cmd=$(jq -er --arg r "$1" --arg run "$2" --arg e "$engine/conveyor/conveyor.sh" 'first(.[] | select(.repo == $r) | .main | @sh)
      | "CONVEYOR_MAIN=\(.) bash \($e | @sh) bench swe \(if $run == "" then "history" else "show \($run | @sh)" end)"' <<<"$recs") \
    || { echo "dashboard: no benchmarks: the host file names no record $1" >&2; return 1; }
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  onhost "$cmd" > "$RUN/bench" 2>"$RUN/err-bench" \
    || { echo "dashboard: $host gave no benchmarks: $(hostwhy "$RUN/err-bench" $?)" >&2; return 1; }
  jq -ce 'objects' "$RUN/bench" 2>/dev/null || { echo "dashboard: $host gave no benchmarks" >&2; return 1; }
}
# view_files --the page's files, relative to .claude/dashboard: the page, its core, its tab icon and one file per panel.
view_files() { (cd "$VIEW_SRC" && page_files .); }
# copy_view -- copy each page file from the primary checkout into $OUT, skipping one that is already the same, then
# delete each installed one the checkout no longer has (prune_view). Each --loop cycle runs it too, so a landed page
# change is served without a reinstall. The checksum of the installed page files, alive.js's `view`, is worked out here,
# when a file was copied or the list changed, into $OUT/.view (the list in $OUT/.view-files): alive reads that.
copy_view() {
  local f list moved=''
  list=$(view_files)
  while IFS= read -r f; do
    [ -n "$f" ] || continue  # no page files: the one empty line <<< gives
    cmp -s "$VIEW_SRC/$f" "$OUT/$f" && continue
    { mkdir -p "$(dirname "$OUT/$f")" && cp "$VIEW_SRC/$f" "$OUT/$f.new.$$" && mv -f "$OUT/$f.new.$$" "$OUT/$f"; } 2>/dev/null \
      || { rm -f "$OUT/$f.new.$$"; echo "dashboard: could not copy $VIEW_SRC/$f into $OUT" >&2; return 1; }
    moved=1
  done <<<"$list"; prune_view "$list" || return 1
  [ -z "$moved" ] && [ -s "$OUT/.view" ] && [ "$list" = "$(cat "$OUT/.view-files" 2>/dev/null)" ] && return 0
  rm -f "$OUT/.view"  # a checksum that may be wrong is none, until the new one is in
  { printf '%s\n' "$list" > "$OUT/.view-files" \
    && (cd "$OUT" && xargs -d '\n' cat <<<"$list" 2>/dev/null) | cksum | cut -d' ' -f1 > "$OUT/.view.$$" \
    && mv -f "$OUT/.view.$$" "$OUT/.view"; } 2>/dev/null \
    || { rm -f "$OUT/.view.$$"; echo "dashboard: could not write the page's checksum into $OUT" >&2; return 1; }
}

# The user service and the page server's certificate.
. "$HERE/dashboard_service.sh" || exit 1

# alive -- the --loop heartbeat, $OUT/alive.js: the time now and the cycle stamps the loop left in $OUT/.cycle. The
# page tells a slow cycle (fresh heartbeat, old data.js) from a stopped collector (no heartbeat) by it. `view` is a
# checksum of the installed page files, as copy_view last worked it out ($OUT/.view; null before it has, which the
# page does not compare): a page left open reloads when it changes. No page file is read here. `stream` is the live feed's stream-alive.json ({heardAt, host}) while under STREAM_FRESH s old, else null: the page counts the stream's age from it. `idleSec` is IDLE_CYCLE while idle (dashboard_service.sh), else null: the page's Stale waits that much longer.
alive() {
  local now=$EPOCHSECONDS now_iso age=null view=null stream=null idle_sec=null
  local cycle='"cycleStartedAt":null,"lastCycleSec":null'
  local data_at='' stream_at='' st_line st_m st_p st_files=()
  [ ! -e "$OUT/data.js" ] || st_files+=("$OUT/data.js")
  [ ! -e "$OUT/stream-alive.json" ] || st_files+=("$OUT/stream-alive.json")
  if [ "${#st_files[@]}" -gt 0 ]; then
    while IFS= read -r st_line; do
      st_m=${st_line%% *}; st_p=${st_line#* }
      if [ "$st_p" = "$OUT/data.js" ]; then data_at=$st_m
      elif [ "$st_p" = "$OUT/stream-alive.json" ]; then stream_at=$st_m
      fi
    done < <(stat -c '%Y %n' -- "${st_files[@]}" 2>/dev/null)
  fi
  if [[ $data_at =~ ^[0-9]+$ ]]; then age=$((now - data_at)); fi
  if [ -f "$OUT/.view" ] && [ -r "$OUT/.view" ]; then
    IFS= read -r -d '' view < "$OUT/.view" || true
    while [[ $view == *$'\n' ]]; do view=${view%$'\n'}; done
    if [[ $view =~ ^[0-9]+$ ]]; then view="\"$view\""; else view=null; fi
  fi
  if [[ $stream_at =~ ^[0-9]+$ ]] && [ $((now - stream_at)) -le "$STREAM_FRESH" ]; then
    stream=$(jq -ces 'select(length == 1) | .[0] | select(type == "object" and keys == ["heardAt", "host"] and all(.[]; type == "string" or . == null))' "$OUT/stream-alive.json" 2>/dev/null) || stream=null
  fi
  if idle; then idle_sec=$IDLE_CYCLE; fi
  if [ -f "$OUT/.cycle" ] && [ -r "$OUT/.cycle" ]; then
    IFS= read -r -d '' cycle < "$OUT/.cycle" || true
    while [[ $cycle == *$'\n' ]]; do cycle=${cycle%$'\n'}; done
    [ -n "$cycle" ] || cycle='"cycleStartedAt":null,"lastCycleSec":null'
  fi
  TZ=UTC printf -v now_iso '%(%Y-%m-%dT%H:%M:%SZ)T' "$now"
  printf 'window.DASH_ALIVE = {"at":"%s","view":%s,"snapshotAgeSec":%s,"stream":%s,"idleSec":%s,%s};\n' \
    "$now_iso" "$view" "$age" "$stream" "$idle_sec" "$cycle" > "$OUT/.alive.js.$BASHPID" \
    && mv -f "$OUT/.alive.js.$BASHPID" "$OUT/alive.js"
}
# cycle <start-epoch> <seconds|null> -- stamp the cycle for alive.js; written whole, so alive never reads half.
cycle() {
  local at
  TZ=UTC printf -v at '%(%Y-%m-%dT%H:%M:%SZ)T' "$1"
  printf '"cycleStartedAt":"%s","lastCycleSec":%s' "$at" "$2" > "$OUT/.cycle.tmp" && mv -f "$OUT/.cycle.tmp" "$OUT/.cycle"
  alive
}

case "${1:-}" in
  --install) ensure_board; drop_legacy_dashboard_env; ensure_out
             install || { echo "dashboard: install FAILED" >&2; exit 1; }
             echo "dashboard installed; open $OUT/index.html, or https://<this host>.local:$PORT/ from the LAN"; exit 0 ;;
  --uninstall) uninstall; echo "dashboard uninstalled"; exit 0 ;;
  --restart) restart; exit $? ;;
  --update) ensure_board; ensure_out
            mkdir -p "$OUT" || exit 1
            update || exit 1 ;;
  --loop) [ -n "${CONVEYOR_DASHBOARD_DIR:-}" ] || OUT_DEFAULT=1
          ensure_board; ensure_out
          export CONVEYOR_MAIN=$PP_MAIN CONVEYOR_DASHBOARD_DIR=$OUT
          mkdir -p "$OUT" || exit 1
          rm -f "$OUT/.cycle"
          [ "$OUT_DEFAULT" != 1 ] || migrate_legacy_dashboard || :
          scrub_install || echo "dashboard: could not clear a previous install's Dashboard code row from data.js" >&2
          write_started_commit
          # Every 15 s while this loop lives; a cycle's start and end also write it at once.
          { while kill -0 $$ 2>/dev/null; do alive; sleep 15; done; } & ALV=$!
          last=null
          while :; do
            # Restarted here if it stopped. Its stderr stays in the log: "no certificate" must be seen. Before each
            # start, a certificate that is missing, empty or does not load is made again (cert): the server would
            # exit at once on it, every cycle.
            [ -n "$SRV" ] && kill -0 "$SRV" 2>/dev/null \
              || { cert; "$BOARD_PY" "$HERE/dashboard_server.py" "$PORT" "$OUT" >/dev/null & SRV=$!; }
            # The live feed, restarted here too; its stderr (a stream that keeps failing) stays in the log. The temp
            # files a feed that ended mid-write left are removed first: no feed writes them now.
            [ -n "$STM" ] && kill -0 "$STM" 2>/dev/null \
              || { rm -f "$OUT"/.stream.json.*; python3 "$HERE/dashboard_stream.py" "$OUT" "$PP_MAIN" >/dev/null & STM=$!; }
            copy_view && drop_legacy_dashboard "$OUT_DEFAULT" || echo "dashboard: page refresh FAILED; the page keeps the last copy" >&2
            t0=$EPOCHSECONDS; cycle "$t0" "$last"
            # The cycle is this script run once more, so a hung read can be killed from outside. TERM first,
            # KILL 10 s later; a KILLed cycle runs no exit trap, so its temporary files are cleared here.
            timeout -k 10 "$CYCLE_LIMIT" "$BASH" "$HERE/$NAME.sh"; rc=$?
            if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
              echo "$(date +%FT%T) dashboard: cycle killed after $CYCLE_LIMIT s; data.js keeps the last snapshot" >&2
              rm -rf "$OUT"/.run.* "$OUT"/.data.js.*
            fi
            last=$((EPOCHSECONDS - t0)); cycle "$t0" "$last"
            [ "$last" -le 60 ] || echo "$(date +%FT%T) dashboard: cycle took $last s" >&2
            # The shared installs follow main's lockfiles here, between cycles, where sync-install.sh is installed (a
            # release folder has none). A wait repeats every cycle, so only a changed line is logged.
            si=''; [ ! -e "$HERE/sync-install.sh" ] || si=$(timeout -k 10 "$CYCLE_LIMIT" "$BASH" "$HERE/sync-install.sh" 2>&1)
            [ -z "$si" ] || [ "$si" = "${si_last-}" ] || echo "$si" | sed "s/^/$(date +%FT%T) /" >&2
            si_last=$si
            timeout -k 10 "$CYCLE_LIMIT" "$BASH" "$HERE/$NAME.sh" --update
            pause; done ;;  # 60 s, 600 s while the live feed says idle (dashboard_service.sh)
  --publish) ensure_board; ensure_out
             mkdir -p "$CACHE" || exit 1
             republish || { echo "dashboard: publishing the live feed FAILED; data.js keeps the last snapshot" >&2; exit 1; } ;;
  --history) ensure_board; ensure_out
             mkdir -p "$CACHE" || exit 1
             history || exit 1 ;;
  --work) ensure_main; ensure_out
          mkdir -p "$OUT" || exit 1
          work || exit 1 ;;
  --tuning) ensure_main; ensure_out
            mkdir -p "$OUT" || exit 1; tuning "${@:2}" || exit ;;
  --perf) ensure_main; ensure_out
          mkdir -p "$OUT" || exit 1; perf "${@:2}" || exit ;;
  --bench) [ $# = 2 ] || [ $# = 3 ] || { echo "usage: dashboard.sh --bench <repo> [<run>]" >&2; exit 2; }
           ensure_main; ensure_out
           mkdir -p "$OUT" || exit 1
           bench "$2" "${3:-}" || exit 1 ;;
  --part) [ $# = 4 ] || exit 2
          ensure_main; ensure_out
          dashboard_part "$2" "$3" "$4" || exit 1 ;;
  --older) [ $# = 3 ] || { echo "usage: dashboard.sh --older <repo> <test file>" >&2; exit 2; }
           ensure_main; ensure_out
           mkdir -p "$OUT" || exit 1
           older "$2" "$3" || exit 1 ;;
  --donewhen|--excerpts|--reviews|--diff) [ $# = 3 ] || { echo "usage: dashboard.sh $1 <repo> <card id>" >&2; exit 2; }
              ensure_main; ensure_out
              mkdir -p "$OUT" || exit 1
              case $1 in --donewhen) set -- donewhen 'Done-when detail' items "$2" "$3" ;; --excerpts) set -- excerpts 'reviewed lines' excerpts "$2" "$3" ;; --reviews) set -- reviews reviews reviews "$2" "$3" ;; *) set -- diff diff files "$2" "$3" ;; esac
              detail "$@" || exit 1 ;;
  --shot) [ $# = 4 ] || { echo "usage: dashboard.sh --shot <repo> <card> <file>" >&2; exit 2; }
          ensure_main; ensure_out
          mkdir -p "$OUT" || exit 1
          shot "$2" "$3" "$4" || exit 1 ;;
  --debug) [ $# = 3 ] || { echo "usage: dashboard.sh --debug <repo> <round>" >&2; exit 2; }
           ensure_main; ensure_out
           mkdir -p "$OUT" || exit 1
           detail debug 'debug run' debuggers "$2" "$3" || exit 1 ;;
  --check) ensure_main; check || exit 1 ;;
  "") ensure_board; ensure_out
      mkdir -p "$OUT" || exit 1
      render || { echo "dashboard: collection FAILED; data.js keeps the last snapshot" >&2; exit 1; } ;;
  *) echo "usage: dashboard.sh [--install|--uninstall|--restart|--loop|--publish|--update|--history|--work|--tuning [--local]|--perf --range <range> [--local]|--older <repo> <test file>|--donewhen <repo> <card id>|--shot <repo> <card> <file>|--excerpts <repo> <card id>|--reviews <repo> <card id>|--diff <repo> <card id>|--debug <repo> <round>|--bench <repo> [<run>]|--check]" >&2; exit 2 ;;
esac
