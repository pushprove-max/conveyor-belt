#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Foreman mode's shared reading (plan docs/plans/conveyor-plugin-2026-11-10.md, section 11b). Sourced, never run.
# It holds only what a bash file still calls: the hooks that stay bash (waiter.sh, hooks/units-fetch.sh,
# conveyor/guards/lib/rulings.sh), the watcher's wait between two polls (pollwait.sh) and the engine files that source it
# (commands/auto.sh, lib/standing.sh). Every other part of the Foreman is Python, in pylib/foreman/ (common.py, common_wake.py,
# common_claim.py and common_filing.py hold the twins of the functions that were here); pylib/tests/foreman/
# test_lib_callers.py fails on a function here that no bash file calls.
# The Foreman is the session in a project's main checkout that /conveyor-belt:foreman (or the launcher `conveyor.sh
# foreman`, or the owner's words: foreman.sh words) marks: it watches that project's Conveyor and brings the owner what needs them. There is one Foreman per
# project, never one for the machine: a Foreman watching several projects would mix their memory, rules, state and
# decisions in one context. The one exception is a group of linked projects (the host file's foreman.groups, lists
# of record names), whose work drives each other: they share one Foreman (mine, below). Nothing here names a project
# or a person: the Foreman's name is the host file's foreman.name (default "Foreman"), and its folder is `foreman` in
# its project's state folder (conveyor.sh state-dir of that checkout), for a group the first-named project's.
# FD: the Foreman's folder (CONVEYOR_FOREMAN_DIR, which the launcher and the settings setup writes both set).
# HOSTF: the host file. pending_put / pending_run: the one path of a wake (below).
FHERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
. "$FHERE/../lib/portable.sh" && require_bash 5.1 && p_tools || exit 1
. "$FHERE/marks.sh" || exit 1 # MARKS, markfile and markindex, for waiter.sh
. "$FHERE/../lib/issueform.sh" || exit 1 # issueform() and ISSUEFORM_WHY, for ask()
. "$FHERE/../lib/hostlocal.sh" || exit 1 # host_is_remote and host_foreman_main, for FD resolution
ENGINE=$FHERE/../conveyor.sh
HOSTF=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
# Keep the launch path through links. A waiter started from a checkout never moves.
waiter_install() {
  VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions
  FROM=${1%/waiter.sh}
  FROM=${FROM%/conveyor/foreman}
  [ "${FROM%/*}" = "$VERSIONS" ] && [[ ${FROM##*/} =~ ^[0-9a-f]{40}$ ]] && FROM=${FROM##*/} || FROM=''
}
# The terminal also needs to know about a missing pin so it leaves pending work alone.
moved() {
  local c
  [ -n "$FROM" ] || return 1
  c=$(jq -r '.plugin.commit // empty | strings' "$CONVEYOR_MAIN/.conveyor/project.json" 2>/dev/null)
  [ -n "$c" ] || c=$(jq -r '.commit // empty | strings' "$CONVEYOR_MAIN/.git/conveyor-engine.json" 2>/dev/null)
  [[ $c =~ ^[0-9a-f]{40}$ && $c != "$FROM" ]] || return 1
  [ -n "${1:-}" ] || [ -f "$VERSIONS/$c/conveyor/foreman/waiter.sh" ] || return 1
  printf '%s' "$c"
}
# LAUNCHER: the one command the start text gives for foreman.sh. Its path is the same in every version of the engine
# (it is not in a version folder, which a prune removes), and it runs foreman.sh of the project's current engine, found as
# shim.sh finds it: the pack's pin, or the commit of the project's engine record (a following pack), read at each run.
LAUNCHER=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/foreman.sh
# launcher: makes LAUNCHER when it is missing or differs from this engine's text, as the start runs it. The file is made
# beside its place and moved in, so a run of it never reads half of it. A pack with no plugin key (the plugin's own
# checkout) runs the checkout's own engine, as ask does. A text that could not be written whole (a full disk) is
# never moved in: the launcher there stays, and the failure is the return status, which context says in the start.
launcher() {
  local t bad="foreman: $LAUNCHER cannot be made new: the start's foreman.sh command may not run, or runs the launcher already there"
  t=$(mktemp "$LAUNCHER.XXXXXX" 2>/dev/null) || { mkdir -p "${LAUNCHER%/*}" && t=$(mktemp "$LAUNCHER.XXXXXX"); } || { echo "$bad" >&2; return 1; }
  cat > "$t" <<'EOF' || { rm -f "$t"; echo "$bad" >&2; return 1; }
#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Conveyor's Foreman command (written by the Foreman's start): runs foreman.sh of the engine this project runs.
set -uo pipefail
main=${CONVEYOR_MAIN:-}
[ -n "$main" ] || { main=$(git -C "${CLAUDE_PROJECT_DIR:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && main=${main%/.git}; } || main=
pack=$main/.conveyor/project.json
[ -n "$main" ] && [ -f "$pack" ] || { echo "foreman.sh: run it in a Conveyor project's checkout, or set CONVEYOR_MAIN" >&2; exit 1; }
if jq -e '.plugin == null' "$pack" > /dev/null 2>&1; then e=$main/conveyor/foreman/foreman.sh
else
  if jq -e .plugin.follow "$pack" > /dev/null 2>&1; then c=$(jq -er '.commit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$main/.git/conveyor-engine.json" 2>/dev/null)
  else c=$(jq -er '.plugin.commit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$pack" 2>/dev/null); fi
  [ -n "${c:-}" ] || { echo "foreman.sh: $main has no Conveyor engine commit; run /conveyor-belt:setup" >&2; exit 1; }
  e=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$c/conveyor/foreman/foreman.sh
fi
[ -f "$e" ] || { echo "foreman.sh: the project's engine $e is not installed; run /conveyor-belt:setup" >&2; exit 1; }
CONVEYOR_MAIN=$main exec bash "$e" "$@"
EOF
  if cmp -s "$t" "$LAUNCHER"; then rm -f "$t"; else chmod 755 "$t" && mv "$t" "$LAUNCHER" \
    || { rm -f "$t"; echo "$bad" >&2; return 1; }; fi
}
# The main checkout this runs for: the launcher's CONVEYOR_MAIN, else the checkout the session runs in, exported so
# the Foreman's folder and every watcher are this checkout's in a session started any way.
export CONVEYOR_MAIN=${CONVEYOR_MAIN:-$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null | sed 's|/\.git$||')}

# records: every record of the host file, "<repo> TAB <main>" one per line; a host file with no records, or no host file, has one, the
# main checkout this runs for, named for its folder (any name with no tab or line break, a space too; a host record's
# name is letters, digits, ., _ and - alone), its path any that starts with / (as the engine's projects() in
# lib/machine.sh reads it); an empty records list (the last project removed) has none. Nonzero, with the reason, when
# the records are not understood.
# The Board and doctor read every record; a Foreman watches only its own (mine), and reads every record only to
# hold an issue it files wherever it lands (foreman.sh filing and filed).
records() {
  local h
  h=$(hostjson) || { echo "the records of $HOSTF are not understood" >&2; return 1; }
  jq -r --arg m "$CONVEYOR_MAIN" '(if .records then [.records, "^/[A-Za-z0-9._/-]+$", "^[A-Za-z0-9._-]+$"] else [[{repo: ($m | split("/") | last), main: $m}], "^/", "^[^\t\n]+$"] end) as [$r, $p, $n]
    | $r | if type == "array" and all(type == "object" and (.repo | type == "string" and test($n))
        and (.main | type == "string" and test($p))) and (map(.repo) | unique | length) == length then .[] else error("records") end
    | "\(.repo)\t\(.main)"' <<<"$h" 2>/dev/null || { echo "the records of $HOSTF are not understood" >&2; return 1; }
}
# hostjson: the host file's text; with no host file, {} (no records, no foreman.groups), as pylib/foreman/common.py
# records and mine read it. Nonzero when a host file that is there does not read.
hostjson() {
  if [ -e "$HOSTF" ]; then cat "$HOSTF" 2>/dev/null; else echo '{}'; fi
}
# repo_name [<checkout>]: the repository name of that checkout (default this one), from the address of the remote
# its pack names (.remote, default origin): the last part of git@host:owner/name.git or https://host/owner/name.
# Empty when there is none.
repo_name() {
  local m=${1:-$CONVEYOR_MAIN} r u
  r=$(jq -r '.remote // "origin" | strings' "$m/.conveyor/project.json" 2>/dev/null) && [ -n "$r" ] || r=origin
  u=$(git -C "$m" remote get-url -- "$r" 2>/dev/null) || return 0
  u=${u%/}; u=${u%.git}; u=${u##*[/:]}
  [[ $u =~ ^[A-Za-z0-9._-]+$ ]] && printf '%s' "$u"
  return 0
}
# mine: the records this checkout's Foreman watches, as records prints them: its own record (the one whose main is
# this checkout; else the one named for this checkout's repository (repo_name), whose main is then on the host the
# Foreman asks (ask), as when the owner runs the Foreman on their own machine and the belt on another; a checkout no
# record names either way is its own, named for its folder), or, when a list of the host file's
# foreman.groups names that record, every record that list names, in its order; a name no record has is passed
# over. foreman.groups is lists of names with no name in two lists, or twice in one: a project in two groups would
# have two Foremen, so such groups are not understood. Paths are compared with their links resolved, so a record that
# names its checkout by a link is still this checkout's. mine own: that own record alone, never its group.
mine() {
  local recs repo main real h
  recs=$(records) && h=$(hostjson) || return 1
  recs=$(while IFS=$'\t' read -r repo main; do
    real=$(cd "$main" 2>/dev/null && pwd -P) || real=$main
    printf '%s\t%s\t%s\n' "$repo" "$main" "$real"
  done <<<"$recs")
  real=$(cd "$CONVEYOR_MAIN" 2>/dev/null && pwd -P) || real=$CONVEYOR_MAIN
  jq -er --arg m "$CONVEYOR_MAIN" --arg p "$real" --arg n "$(repo_name)" --arg recs "$recs" --arg only "${1:-}" '
    [$recs | split("\n")[] | select(. != "") | split("\t") | {repo: .[0], main: .[1], real: .[2]}] as $r
    | (.foreman.groups // []) as $gs
    | select($gs | type == "array" and all(type == "array" and all(type == "string")) and ([.[][]] | length == (unique | length)))
    | (first($r[] | select(.main == $m or .real == $p)) // first($r[] | select($n != "" and .repo == $n))
        // {repo: ($m | split("/") | last), main: $m, none: true}) as $own
    | if $own.none or $only == "own" then [$own]
      else (first($gs[] | select(any(.[]; . == $own.repo))) // [$own.repo]) as $g
        | [$g[] as $n | $r[] | select(.repo == $n)] end
    | .[] | "\(.repo)\t\(.main)"' <<<"$h" 2>/dev/null \
    || { echo "the Foreman's records in $HOSTF are not understood (foreman.groups must name each project once at most)" >&2; return 1; }
}
host_ssh() { # the host file's ssh target, empty when it names none (or one that is not a plain host name)
  jq -er '.ssh | select(type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._@-]*$"))' "$HOSTF" 2>/dev/null || :
}
FD=${CONVEYOR_FOREMAN_DIR:-}
if [ -z "$FD" ]; then
  # The folder of the first project mine names (this checkout's own, but for a group): when host_is_remote
  # (conveyor/lib/hostlocal.sh) is true, resolve via host_foreman_main (which delegates to
  # pylib.foreman.common_local.local_checkout, honoring remote-identities.json and calling host_identity once when
  # fork siblings are ambiguous); otherwise use its main when that folder exists here. Falls back to this checkout
  # when mine cannot be read (no claim is made: pylib/foreman/common_claim.py claim_) or no local checkout folder is
  # found: the Foreman's folder is always on the machine it runs on.
  FM_LINE=$(mine 2>/dev/null) && FM_LINE=${FM_LINE%%$'\n'*} && FM_REPO=${FM_LINE%%$'\t'*} && FM=${FM_LINE#*$'\t'} || { FM_REPO=; FM=; }
  if [ -n "$FM" ] && HOSTF=$HOSTF host_is_remote 2>/dev/null; then
    FM=$(HOSTF=$HOSTF CONVEYOR_MAIN=$CONVEYOR_MAIN host_foreman_main "$FM_REPO" "$FM" 2>/dev/null) || FM=''
  fi
  [ -n "$FM" ] && [ -d "$FM" ] || FM=$CONVEYOR_MAIN
  FD=$(CONVEYOR_MAIN=$FM bash "$ENGINE" state-dir)/foreman || exit 1
fi
# The Foreman is marked by session, one per project (or group): its folder FD holds session, "<session id> <time
# claimed>" (empty once turned off), so a session continued or resumed any way stays the Foreman, and a claim in
# another session of the same project (or of a project of its group) moves the role; a claim in another project
# moves nothing here. foreman <session id> (the hook input's session_id): 0 when
# that session is the marked one, or, while no session was ever marked, when the launcher set CONVEYOR_FOREMAN=1
# (the launcher's start marks its own session at once). Every hook stands down in any other session.
MARK=$FD/session
marked() { local s=; read -r s _ 2>/dev/null < "$MARK"; printf '%s' "$s"; }
foreman() {
  [ -n "${1:-}" ] && [ "$1" = "$(marked)" ] && return 0
  [ ! -e "$MARK" ] && [ "${CONVEYOR_FOREMAN:-}" = 1 ]
}
# await_start <session id>: waits, at most 10 s, until the session's start hook (foreman.sh start), which runs beside the
# caller, has ended: that hook writes the session to $FD/started, read only when written in the 5 s before this began or
# since, so an earlier start of the session never ends the wait.
await_start() {
  local _
  for _ in $(seq 50); do
    [ "$(cat "$FD/started" 2>/dev/null)" = "$1" ] && p_newer "$FD/started" $((SECONDS + 5)) && break
    sleep 0.2 # sleep: the poll of the file the session's start hook writes
  done
}
# claim.lock: held by each change of the mark or of former (a claim: pylib/foreman/common.py locked, the twin of
# lockturn and lockfree), and by the start hook waiter.sh --start, so two never mix.
# lockturn: takes claim.lock on fd 9, after however many turns before it, and writes the turn it takes to claim.turn.
# Every take and every free of claim.lock writes a turn (lockturn and lockfree, and their twins in common.py; a holder
# killed outright writes none, but its next taker's turn shows), so each change of hands shows. It
# gives up (status 1) only when no turn was written in a whole wait of CONVEYOR_FOREMAN_LOCK_WAIT seconds (30; set by
# the tests): one holder kept the lock all that time. Bug (issue 1687): a fixed 30 s wait made claims at once on a
# loaded machine give up before their turn, though no holder was stuck.
lockturn() {
  local was now
  was=$(cat "$FD/claim.turn" 2>/dev/null)
  until flock -w "${CONVEYOR_FOREMAN_LOCK_WAIT:-30}" 9; do
    now=$(cat "$FD/claim.turn" 2>/dev/null); [ "$now" != "$was" ] || return 1; was=$now
  done
  printf '%s\n' "$BASHPID $EPOCHREALTIME" > "$FD/claim.turn"
}
# lockfree: writes a new turn to claim.turn while it still holds claim.lock, then frees it (closes fd 9). A taker
# writes its turn only once its flock returns, so a wait that ended in that gap read the turn of the take before and
# gave up, though the lock had changed hands (the review finding of issue 1687); the free's turn is written first.
lockfree() { printf '%s\n' "$BASHPID $EPOCHREALTIME" > "$FD/claim.turn"; exec 9>&-; }

# ended_line <line>: 0 for a waiter.log end line, "<time> <pid> ended: <why>" (waiter.sh's, or waiter_state's for a
# waiter killed with no time to say why), as common_wake._ended reads it.
ended_line() { case ${1#* * } in 'ended: '*) return 0 ;; esac; return 1; }
# Skip the hook's shells.
session_pid() {
  local p c
  [ -z "${CONVEYOR_FOREMAN_SESSION_PID:-}" ] || return 0
  # Skip the short-lived Python claim command when it starts the check.
  p=${CONVEYOR_CLAIM_PARENT:-$PPID}
  while [ "${p:-1}" -gt 1 ]; do
    c=$(ps -o comm= -p "$p" 2>/dev/null) || break
    case ${c##*/} in
      bash | sh | dash | zsh | -bash | -sh | -zsh) p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ') ;;
      *) break ;;
    esac
  done
  export CONVEYOR_FOREMAN_SESSION_PID=${p:-1}
}
# held <pid>: 0 when that process is a waiter that listens until the next stop.
held() { [[ $1 =~ ^[0-9]+$ && $(ps -ww -o args= -p "$1" 2>/dev/null) == *"/conveyor/foreman/waiter.sh --held"* ]]; }

# Old Claude waiters wrote only the first line. New ones also identify the process by its start time.
waiter_matches() {
  # Return 2 only when ps identifies a different process, 1 when unsure.
  local pid birth='' written args actual
  {
    read -r pid _ || return 1
    if read -r birth; then [ -n "$birth" ] || return 1; fi
  } 2>/dev/null < "$FD/waiter.pid" || return 1
  [[ $pid =~ ^[1-9][0-9]*$ && $pid = "$1" ]] || return 1
  args=$(ps -ww -o args= -p "$pid" 2>/dev/null) && [ -n "$args" ] || return 1
  [[ $args = *"/conveyor/foreman/waiter.sh"* ]] || return 2
  if [ -z "$birth" ]; then
    [ "${2:-}" = signal ] || return 0
    # A legacy waiter must already have been running when it wrote its one-line record.
    written=$(p_stat "$FD/waiter.pid" | cut -d' ' -f2)
    birth=$(p_started "$pid") && [ -n "$birth" ] || return 1
    [ "$(LC_ALL=C p_date "$birth" +%s)" -le "$written" ] || return 1
  else
    # macOS ps puts spaces after lstart; the waiter writes it trimmed (waiter.sh started()), so trim it the same way.
    actual=$(ps -o lstart= -p "$pid" 2>/dev/null) && read -r actual <<<"$actual" && [ -n "$actual" ] || return 1
    [ "$actual" = "$birth" ] || return 2
  fi
  [ -f "$FD/waiter.lock" ] || return 1
  flock -n "$FD/waiter.lock" true && return 1
  [ "$?" = 1 ]
}
last_waiter_line() { grep -Ev '^[^ ]+ [0-9]+ Claude limit ' "$FD/waiter.log" 2>/dev/null | tail -n 1; }
# waiter_state: "listening" for a verified waiter. If verification fails, a pid change during the check gives
# "starting again" and an unidentified live pid gives "down: cannot verify the waiter". Neither writes an end line.
# For a gone waiter, the last waiter.log line (skip limit polls) gives "starting again" for a minute, then
# "down: <why the waiter ended>". A waiter killed with no chance to write leaves another line last, which says nothing
# of when it ended: the first read that finds it so writes its end line then, so the minute counts from that read.
waiter_state() {
  local pid='' current='' line t match
  { read -r pid _ < "$FD/waiter.pid"; } 2>/dev/null
  if waiter_matches "$pid"; then echo listening; return; else match=$?; fi
  line=$(last_waiter_line)
  # A takeover can change the pid during the check. A reused pid can still pass kill -0.
  { read -r current _ < "$FD/waiter.pid"; } 2>/dev/null
  [ "$current" = "$pid" ] || { echo 'starting again'; return; }
  if [[ $match != 2 && $pid =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; then
    echo 'down: cannot verify the waiter'
    return
  fi
  [ -n "$line" ] || { echo 'down: no waiter has run yet; the end of the next turn starts one'; return; }
  { ended_line "$line" || printf '%s %s ended: it was killed with no time to say why (its last line: %s)\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${pid:--}" "${line#* * }" >> "$FD/waiter.log"; } 2>/dev/null
  line=$(last_waiter_line)
  t=$(p_stat "$FD/waiter.log" | cut -d' ' -f2)
  [ $(( $(date +%s) - ${t:-0} )) -gt 60 ] || { echo 'starting again'; return; }
  echo "down: ${line#* * ended: }"
}
# down_since: with no waiter running, since when, UTC: the time of the first end line or move line (`moves to the
# install`: the watchers stopped, and the new copy may end with no end line) after the last `started from` line, which
# a waiter writes once its watchers run (a pre-fix waiter wrote `started from` before mktemp, so when that pid ends
# with `ended: no temporary file could be made`, its watchers never ran and the outage time from before that `started
# from` line is kept). Each other line (a try of `waiter.sh --revive`, a hook's note, a waiter that ends before it
# starts its watchers) leaves it as it is, so it does not move the start of one outage; empty when unknown. Read after
# waiter_state, which writes the end line of a waiter killed with no time to say why (common_wake.down_since).
down_since() {
  local line since='' prev='' spid='' rest pid
  while IFS= read -r line; do
    rest=${line#* * }
    pid=${line#* }; pid=${pid%% *}
    if ended_line "$line"; then
      if [ "$rest" = 'ended: no temporary file could be made' ] && [ -n "$spid" ] && [ "$pid" = "$spid" ]; then
        [ -n "$since" ] || since=${prev:-${line%% *}}
      else
        [ -n "$since" ] || since=${line%% *}
      fi
      prev='' spid=''
      continue
    fi
    case $rest in
      'moves to the install '*) [ -n "$since" ] || since=${line%% *}; prev='' spid='' ;;
      'started from '*) prev=$since spid=$pid since='' ;;
    esac
  done < <(tail -n 100 "$FD/waiter.log" 2>/dev/null)
  printf '%s\n' "$since"
}

# ask <repo> <main> <command> [<argument>...]: one Conveyor command (snapshot, health, control ...) of a record, by
# the commit its own pack pins (or its current engine, for a pack that follows the plugin's main), run over ssh at
# the host file's ssh target when it names one, else on this machine. testissue and suite-plan (`suite-plan file`) run
# with the Foreman's mark, CONVEYOR_FOREMAN=1, so each holds what it files: the engine on the host, or of another project of the group,
# cannot see this machine's mark file. push-stop has the mark too, so it stops a push only under its standing kind, and push-anyway, so its push names the Foreman. ask
# adds the mark to control as well and to no other command: a session one starts (a card's) would claim the role. CONVEYOR_REVIEWRETRY, when set (reviewretry(), watch-conveyor.sh: the card), goes to the command too: the
# host's `retry` marks its retry as review-retry's (commands/retry.sh). `retry` runs with CONVEYOR_RETRYBY=foreman, so
# the host does not take a Foreman's retry (a standing rule's, fixed-block) for the owner's own. A command run on this
# machine still inherits the Foreman session's own environment, mark included.
# The command reads nothing, unless ASK_IN names a file: the command then reads that file (`auto rulings`).
# CONVEYOR_FOREMAN_ASK, when set, runs in its place with CONVEYOR_REPO, CONVEYOR_MAIN and CONVEYOR_CMD (the command
# and its arguments, space-separated) set (the tests' seam).
# A card or testissue, an issue the Foreman files, is refused (exit 2, nothing filed) when its body (the last argument)
# has no line `Benefit: <text>` or `Guards: <text>` (benefit_line): the benefit hold reads why the issue is worth building.
# A split, `parts <parent> --new <title> <body>...`, or a plan's issues, `planissues <plan file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body>...`, is
# refused so when any of its bodies has none. Each of those bodies is
# then refused so when it has no `## Done when` section with a `- <text>` bullet (issueform, lib/issueform.sh).
benefit_line() { # <body> [<who>]: 0 when a line of it starts with `Benefit:` or `Guards:` and some text; else says so on stderr, after who ("issue <k>: ")
  grep -qE '^[[:space:]]*(Benefit|Guards):[[:space:]]*[^[:space:]]' <<<"$1" && return 0
  echo "foreman: not filed: ${2:-}"'the body has no line "Benefit: <the live case it fixes, or the gain as measured>" or "Guards: <the risk>". Add one and file it again.' >&2
  return 1
}
ask() {
  local cmd fm=
  case $3 in testissue | suite-plan | control | push-stop | push-anyway) fm='CONVEYOR_FOREMAN=1 ' ;; esac
  [ -z "${CONVEYOR_REVIEWRETRY:-}" ] || fm+="CONVEYOR_REVIEWRETRY=$(printf %q "$CONVEYOR_REVIEWRETRY") "
  [ "$3" != retry ] || fm+='CONVEYOR_RETRYBY=foreman '
  if [ -n "${CONVEYOR_FOREMAN_ASK:-}" ]; then CONVEYOR_REPO=$1 CONVEYOR_MAIN=$2 CONVEYOR_CMD="${*:3}" bash -c "$CONVEYOR_FOREMAN_ASK" < "${ASK_IN:-/dev/null}"; return; fi
  local i k=0 w plan=1
  # issueform's own text says why: no Done-when section, or a line the fence reader refuses (it names the line).
  case $3 in card | testissue) benefit_line "${@: -1}" || return 2; w=$(issueform "${@: -1}") || { echo "foreman: not filed: $w" >&2; return 2; } ;; esac
  if [ "$3" = parts ] && [ "${5:-}" = --new ]; then # parts <parent> --new <title> <body>...: each body is an issue's
    for ((i = 7; i <= $#; i += 2)); do k=$((k + 1)); benefit_line "${!i}" "part $k: " || return 2; w=$(issueform "${!i}") || { echo "foreman: not filed: part $k: $w" >&2; return 2; }; done
  fi
  if [ "$3" = planissues ]; then # planissues <plan file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body>...
    # The first title comes after the options, read in the order commands/parts.sh planissues() reads them.
    i=5; [ "${!i:-}" != --mockup ] || i=$((i + 2))
    if [ "${!i:-}" = --umbrella ]; then
      i=$((i + 1))
      [ "${!i:-}" = --check ] || plan=umbrella
    fi
    case ${!i:-} in --check) i=$((i + 1)) ;; --filed) i=$((i + 2)) ;; esac
    for ((i += 1; i <= $#; i += 2)); do k=$((k + 1)); benefit_line "${!i}" "issue $k: " || return 2; w=$(issueform "${!i}") || { echo "foreman: not filed: issue $k: $w" >&2; return 2; }; done
  fi
  printf -v cmd '%s && %sCONVEYOR_MAIN=%q bash "$e"' "$(engine_at "$2")" "$fm" "$2"
  printf -v cmd '%s%s' "$cmd" "$(printf ' %q' "${@:3}")"
  [ "$k" = 0 ] || [ "$3" != planissues ] || { ASKPARTS=$k ASKPLAN=$plan askfiling "$1" "$cmd"; return; }
  [ "$k" = 0 ] || { ASKPARTS=$k askfiling "$1" "$cmd"; return; }
  case $3 in card | testissue) askfiling "$1" "$cmd"; return ;; esac
  # Any other command stopped at the limit says so (askfiling's words), so an empty answer is not taken for a full one.
  # land-branch waits for the landing to finish with no ask limit. Over ssh, only the local ssh ends at the limit.
  local rc=0 target nolim=
  target=$(host_ssh)
  [ "$3" != land-branch ] || nolim=nolimit
  ASK_HOST=$target askrun "$cmd" "$nolim" || rc=$?
  if [ -z "$nolim" ]; then
    case $rc in
      124 | 137)
        if [ -n "$target" ]; then
          echo "foreman: the local ssh call for ${*:3:2} ended at its ${ASK_LIMIT:-45}-second limit; the remote command can still be running on $target. Check it with foreman.sh ask $1 health or ssh $target \"ps -ef | grep '[c]onveyor.sh'\"" >&2
        else
          echo "foreman: ${*:3:2} was stopped at its ${ASK_LIMIT:-45}-second limit" >&2
        fi
        ;;
    esac
  fi
  return "$rc"
}
# engine_at <main>: a shell command that goes to the record's main checkout and sets e to the engine ask runs there.
# A pin names a version folder, so only a full commit id may (as the shim requires): anything else could name a path
# outside versions/. A pack that follows the plugin's main runs that machine's current engine (as the shim). A pack
# with no plugin key (the plugin's own checkout) runs the engine of the checkout itself, as its loop does.
engine_at() {
  printf 'cd %q && if jq -e ".plugin == null" .conveyor/project.json >/dev/null 2>&1; then e=$PWD/conveyor/conveyor.sh; else p=$(if jq -e .plugin.follow .conveyor/project.json >/dev/null 2>&1; then jq -er %q .git/conveyor-engine.json; else jq -er %q .conveyor/project.json; fi) && e=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$p/conveyor/conveyor.sh; fi' \
    "$1" '.commit | select(type == "string" and test("^[0-9a-f]{40}$"))' '.plugin.commit | select(type == "string" and test("^[0-9a-f]{40}$"))'
}
# Idle ticks use the same holder check and claim lock as a full poll.
renewnotes() {
  [ -s "$FD/session" ] || return 0
  CONVEYOR_FOREMAN_DIR="$FD" python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.foreman import common, common_wake
common.init()
common_wake.renewnotes([line.split("\t", 1) for line in sys.argv[2].split("\n") if "\t" in line])
' "$FHERE/.." "$1"
}
askrun() { # <command> [nolimit]: run where the record is, stopped at the ask limit (exit 124, or 137 once killed) unless nolimit
  local target=${ASK_HOST-$(host_ssh)}
  if [ "${2:-}" = nolimit ]; then
    if [ -n "$target" ]; then
      ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "$1" < "${ASK_IN:-/dev/null}"
    else bash -c "$1" < "${ASK_IN:-/dev/null}"; fi
  elif [ -n "$target" ]; then
    timeout -k 2 "${ASK_LIMIT:-45}" ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "$1" < "${ASK_IN:-/dev/null}"
  else timeout -k 2 "${ASK_LIMIT:-45}" bash -c "$1" < "${ASK_IN:-/dev/null}"; fi
}
# A filing ask (card, testissue) prints its issue's link alone on a line as soon as the issue is made, before it holds it
# in the record (cardnew(), testissue(), lib/testaction.sh), and ends 0 once it has printed it. Only such a line is the
# filed issue: a card queued with no GitHub issue prints its title, which can name another issue's link. Its limit is
# the ask limit and GHWAIT more, gh_write()'s own limit on gh (lib/issues.sh), for each of its issue's GHWRITES gh_write()
# calls (its create, and the edit that takes its built label off at its hold): stopped while gh waits on GitHub, the
# issue could be made with no link printed. Failed after the link (stopped at its limit, or the ssh connection lost: 255), the issue is made: the
# ask prints the link, says the hold may not be in, and ends 0, so the Foreman does not file it again. Failed after the
# line "Card queued with no GitHub issue: <title>" (printed once the card is in the record), it says the card is queued
# and ends 0, so the Foreman does not order it again. Stopped, or the connection lost, before either, it says to look
# for the issue before it is filed again. A split (`parts <parent> --new`, ASKPARTS its number of parts) has GHWAIT
# more for each of each part's gh calls (also its attach to the parent: attachparts(), lib/slices.sh,
# which reads the part's id and then writes), and failed, it names the parts it filed and ends with the command's
# exit: the split is not done.
# A plan's filing (`planissues`, ASKPARTS its number of issues and ASKPLAN set) is the same, in a plan's words, with
# GHWRITES for each issue and GHATTACH for each child of an --umbrella plan.
GHWAIT=60 GHWRITES=2 GHATTACH=2
# fnclash: allow askfiling: the Foreman's own shell: an engine file sources this file only in a bash -c of its own (auto.sh)
askfiling() { # <repo> <command>
  local out rc u how children=0 lim
  case ${ASKPLAN:-} in
    '') children=${ASKPARTS:-0} ;;
    umbrella) children=$((ASKPARTS - 1)) ;;
  esac
  lim=$((${ASK_LIMIT:-45} + GHWAIT * (GHWRITES * ${ASKPARTS:-1} + GHATTACH * children)))
  out=$(ASK_LIMIT=$lim askrun "$2"); rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  [ "$rc" != 0 ] || return 0
  case $rc in 124 | 137) how="was stopped at its $lim-second limit" ;; 255) how='lost its connection to the host' ;; *) how="ended $rc" ;; esac
  # The issues a split or a plan filed, "#<n> " each, or "<key> " in a tracker that is not GitHub, whose receipt is
  # "conveyor: filed <key>[ <link>]" (heldissues(), commands/parts.sh).
  [ -z "${ASKPARTS:-}" ] || u=$(sed -nE -e 's|^[^[:space:]]*/issues/([0-9]+)$|#\1|p' \
    -e 's/^conveyor: filed (#[0-9]+|[A-Za-z][A-Za-z0-9_]*-[0-9]+)( [^[:space:]]+)?$/\1/p' <<<"$out" | tr '\n' ' ')
  if [ -n "${ASKPARTS:-}" ] && [ -n "${ASKPLAN:-}" ]; then # `planissues`: the issues filed before it stopped stay
    [ -n "$u" ] || case $rc in
      124 | 137 | 255) echo "foreman: the plan's filing $how before it printed an issue link: look for its issues in $1 before you file them again" >&2 ;;
      *) return "$rc" ;;
    esac
    [ -z "$u" ] || echo "foreman: the plan's filing $how after it filed ${u% }: do not file those again. Check each is held, and tell the owner which issues of the plan are not filed: a second planissues run checks the plan against its own bodies only" >&2
    [ "$ASKPLAN" != umbrella ] || echo "foreman: check the umbrella and attach any missing children with foreman.sh ask $1 parts <parent> <issue>..." >&2
    return "$rc"
  fi
  if [ -n "${ASKPARTS:-}" ]; then # `parts --new`: the parts filed before it stopped stay; only the rest are owed
    [ -z "$u" ] || echo "foreman: the split $how after it filed ${u% }: do not file those again. Check each is attached to the parent and held, file only the parts after them (each with a Depends on: line on the one before it), and attach each one you file before you hold it, with foreman.sh ask $1 parts <parent> <issue>..." >&2
    [ -n "$u" ] || case $rc in 124 | 137 | 255) echo "foreman: the split $how before it printed an issue link: look for its parts in $1 before you file them again" >&2 ;; esac
    return "$rc"
  fi
  u=$(grep -xE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1) # a line that is the link alone: a title can end in one
  if [ -n "$u" ]; then
    echo "foreman: the filing $how after it filed $u: do not file it again. Its hold may not be in: hold it (foreman.sh ask $1 control hold ${u##*/}) unless the owner has said yes, and take its built label off" >&2
    return 0
  fi
  if grep -q '^Card queued with no GitHub issue: ' <<<"$out"; then # printed once the card is in the record (testcard(), cardnew())
    echo "foreman: the filing $how after it queued its card with no GitHub issue: the card is in the record, do not order it again" >&2
    return 0
  fi
  case $rc in 124 | 137 | 255) echo "foreman: the filing $how before it printed an issue link: look for the issue in $1 before you file it again" >&2 ;; esac
  return "$rc"
}

# The pending items (a watcher's wake, owed to the session). $FD/pending holds one file per wake, written as
# <name>.tmp and renamed into place, so a reader sees a whole file or none. A watcher puts its wake here BEFORE it
# records the item as seen: a kill between the two repeats the item, never loses it. The waiter (waiter.sh) relays
# them and removes exactly what it relayed.
PENDING=$FD/pending
pending_put() { # stdin becomes one pending wake; nonzero when not written
  local f
  mkdir -p "$PENDING" && f=$(mktemp "$PENDING/.put.XXXXXX") && cat > "$f" \
    && mv "$f" "$PENDING/$(date -u +%Y%m%dT%H%M%SZ)-$$-${f##*.put.}.wake"
}
# pending_run <ack file> [<checked>]: prints each pending wake due this turn whole, oldest first, lists each in <ack file>; 0 when any.
# An empty ack path lists just the basenames for a consumer to read under claim.lock.
# With <checked> (idle-fresh.sh's list, a wake a line), a wake with an idle line it does not name waits. An idle line
# (any form: idle, or paused with released cards that wait, each with or without released cards held) ends as $IDLERE, idle.py's ERE (`idle-fresh.sh --text`),
# which the caller reads at its start (waiter.sh); when it is empty, every wake waits (nonzero, nothing printed): no
# wake can be told from an idle one.
# Of the wakes of a late push (named *-late.wake by pylib/foreman/common.py pending_put, as a wake's text can hold a
# project named like one), only the oldest goes: each is due a turn of its own, so the others wait in pending for the
# next turn.
pending_run() {
  local f n=0 late=''
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] || continue
    if [ $# -ge 2 ]; then
      [ -n "${IDLERE-}" ] || return 1
      ! grep -qE -- "$IDLERE" "$f" || grep -qxF -- "$f" <<<"$2" || continue
    fi
    if [[ $f == *-late.wake ]]; then [ -z "$late" ] || continue; late=1; fi
    if [ -z "$1" ]; then printf '%s\0' "${f##*/}"
    else cat "$f" && printf '%s\n' "$f" >> "$1" || continue; fi
    n=$((n + 1))
  done
  [ "$n" -gt 0 ]
}
# recmain <repo>: the main checkout of the record named <repo>; fails when none is named. mine first: a checkout no
# record names is watched as its own, named for its folder, and is in no record. awk reads to the end and the
# pipeline's status is not used: an awk that left at the first match would close the pipe on records, whose failed
# write (pipefail) failed the lookup of a record it had found.
recmain() {
  local m
  m=$({ mine; records; } 2>/dev/null | awk -F'\t' -v r="$1" '$1 == r && m == "" { m = $2 } END { if (m != "") print m }')
  [ -n "$m" ] && printf '%s\n' "$m"
}
# blocked_now: the blocked cards of each record named on stdin (a repo a line), as `conveyor.sh health` reads them now,
# as one JSON object, {<repo>: [{ref, card, since, why}]}, the $now that FRESH reads. A record whose health does
# not read, or gives no blocked list, is not in it. Its blocked cards are followed by health's asks (the cards that wait on the decision their build
# session asked; none from an older engine's health), why "asks: <the question, its first 200 characters>". With the argument "both" it gives {blocked: <that object>, waiting: <the same for the cards health holds waiting for the owner's yes>, loop: {<repo>: <boolean>}} from the one health read of each record.
blocked_now() {
  local repo main now='{}' wnow='{}' lnow='{}' cinow='{}' h n
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    main=$(recmain "$repo") && h=$(ASK_LIMIT=10 ask "$repo" "$main" health 2>/dev/null) || continue
    n=$(jq -ce --arg r "$repo" --argjson h "$h" 'def ref: (.name | strings) // "#\(.issue)"; ($h | objects | .blocked | arrays) as $b
        | .[$r] = [($b[] | objects | {ref: ref, card, since, why: (.reason | tostring | gsub("\\s+"; " ") | .[0:240])}), (($h.asks | arrays) // [] | .[] | objects | {ref: ref, card, since, why: ("asks: " + (.question | strings | gsub("\\s+"; " ") | .[0:200]))})]' <<<"$now" 2>/dev/null) \
      && now=$n
    n=$(jq -ce --arg r "$repo" --argjson h "$h" '($h | objects | .waiting | arrays) as $b
        | .[$r] = [$b[] | objects | {ref: ((.name | strings) // "#\(.issue)"), card, since, why: (.reason | tostring | gsub("\\s+"; " ") | .[0:240])}]' <<<"$wnow" 2>/dev/null) \
      && wnow=$n
    n=$(jq -ce --arg r "$repo" --argjson h "$h" '($h | objects | .loop | booleans) as $l | .[$r] = $l' <<<"$lnow" 2>/dev/null) \
      && lnow=$n
    n=$(jq -ce --arg r "$repo" --argjson h "$h" '($h | objects | .remoteCi | objects) as $c | .[$r] = $c' <<<"$cinow" 2>/dev/null) \
      && cinow=$n
  done
  if [ "${1:-}" = both ]; then jq -cn --argjson b "$now" --argjson w "$wnow" --argjson l "$lnow" --argjson c "$cinow" '{blocked: $b, waiting: $w, loop: $l, remoteCi: $c}'; else printf '%s\n' "$now"; fi
}
# pending_fresh: before a stop relays the pending wakes, each blocked card a wake names (its "<repo>: <ref> is blocked
# since" or "has been blocked for" line, or its "not yet reported: blocked <ref>" line) that its record no longer holds
# blocked as the line says, as `conveyor.sh health` reads it now (retried, landed or shut since the watcher put the
# wake, or retried and blocked again: a line whose since, or whose reason, is not health's), each card a wake names
# as needing the owner's yes ("<repo>: <ref> needs the owner's yes since") that health no longer holds waiting as the line
# says (the owner answered and the card was retried: #1752), and each "<repo>: no loop is running" line whose record's
# health now reports "loop": true, are taken out, along with their refs (or "no loop" segment) from the wake's first line;
# a wake left with no other line is removed. A record whose health does not read, or lacks a blocked/waiting list (or
# boolean loop for "no loop is running"), keeps those lines. First a question alert the owner answered since its wake was put is taken
# out (watch-alerts.sh --fresh), and a flaky push line's held issues are said as the control record holds them now (flaky-fresh.sh).
# PENDING_DROPPED: +1 a wake it removes whole, one put while it read health too (tells a watcher that put one from one that died).
PENDING_DROPPED=0
# fresh_alias: {<this checkout's folder name>: <this checkout's own record, as mine own matches it>} as JSON, so a
# wake the checkout queued under its folder name before a record named it reads that record's health; {} when no
# record is this checkout's, or the folder name is a record's own name (shared with pylib/foreman/unreported.py).
fresh_alias() {
  CONVEYOR_FOREMAN_DIR="$FD" CONVEYOR_MAIN="$CONVEYOR_MAIN" python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.foreman import common, unreported
common.init()
print(json.dumps(unreported.folder_alias(), separators=(",", ":"), ensure_ascii=False))
' "$FHERE/.."
}
pending_fresh() {
  local f repos now wnow lnow cinow t known alias
  # Close the lock in each read, including the shell waiting for its children. Keep TERM traps between reads.
  t=$(exec 7>&-; exec bash "$FHERE/watch-alerts.sh" --fresh 2>/dev/null) && [[ $t =~ ^[0-9]+$ ]] && PENDING_DROPPED=$((PENDING_DROPPED + t))
  bash "$FHERE/flaky-fresh.sh" 7>&- 2>/dev/null || :
  alias=$(exec 7>&-; fresh_alias) || alias='{}'
  # repos: each repo a card, noloop, or remote checks failed line can be of (FRESHFORMS splits), the folder name read as the record it links to (alias);
  # blocked_now passes over one with no record.
  repos=$(exec 7>&-; cat "$PENDING"/*.wake 2>/dev/null | jq -Rr --argjson alias "$alias" "$FRESHFORMS"'splits | select(.r != "" and (.rest | forms) != null) | $alias[.r] // .r' 2>/dev/null | sort -u)
  [ -n "$repos" ] || return 0
  now=$(exec 7>&-; blocked_now both <<<"$repos")
  [ "$(exec 7>&-; jq -c '[.blocked, .waiting, .loop, (.remoteCi // {})] | map(length) | add' <<<"$now")" != 0 ] || return 0
  wnow=$(exec 7>&-; jq -c .waiting <<<"$now") lnow=$(exec 7>&-; jq -c .loop <<<"$now") cinow=$(exec 7>&-; jq -c '.remoteCi // {}' <<<"$now") now=$(exec 7>&-; jq -c .blocked <<<"$now")
  # known: the repo of each record recmain reads (mine, then records), whether or not its health read, and this
  # checkout's folder name, the name mine gave it before a record named it: a wake it queued then keeps that name.
  known=$(exec 7>&-; { mine; records; printf '%s\n' "${CONVEYOR_MAIN##*/}"; } 2>/dev/null | cut -f1 | jq -Rcn '[inputs | select(. != "")]') || return 0
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] || continue
    t=$(exec 7>&-; jq -Rrs --argjson now "$now" --argjson wnow "$wnow" --argjson lnow "$lnow" --argjson cinow "$cinow" --argjson known "$known" --argjson alias "$alias" "$FRESH" "$f" 2>/dev/null) || continue
    if [ -z "$t" ]; then rm -f "$f" && PENDING_DROPPED=$((PENDING_DROPPED + 1)); elif [ "$t" != "$(exec 7>&-; cat "$f")" ]; then printf '%s\n' "$t" > "$f.tmp" && mv -f "$f.tmp" "$f"; fi
  done
}
# The wake (raw text) without the blocked cards $now (each repo's blocked cards, of the repos read: ref, since and the
# reason as the watcher's line gives it; an asks entry of blocked_now is no blocked card) no longer holds, and without the cards named as needing the owner's yes that
# $wnow (the same of the cards health holds waiting) no longer holds. A blocked line's reason is health's whole, but for the time of an
# older snapshot the watcher may put after it (watch-conveyor.sh $asof) and the note of a review-retry that failed
# after that (reviewretry), or of one that left the card for the owner (pylib/foreman/common_wake.py rrheld): an old reason with a note that the new one has not is another block. A needs-the-yes line's
# reason is health's whole, with nothing stripped: an approval reason may itself end in "(as of HH:MMZ)". A line whose
# review-retry worked but was not logged (its note "was retried (review-retry), but the act was not logged") is no
# block's line: the card was retried, and the line reports that its act is not in the log, which no later read undoes.
# A card named by its name has its card id after it, "<name> (card <id>)" (watch-conveyor.sh who): the follow-ups of
# one issue share a name, so such a line is health's card of that id alone. A line with no id matches by its ref. In
# the first line, a card taken out with no id takes out its ref; one with its id takes out one of its ref's names, in
# the part its line is of ("blocked" or "still blocked"; a needs-the-yes line, the "needs the owner's yes" part): the
# follow-ups of one issue are each named there by their shared name. A "not yet reported" line takes out nothing
# there: the watcher names its card in no wake's first line (watch_conveyor.py: the late cards are left out of it),
# so its stale line would take out the name of a fresh card of the same ref.
# FRESHFORMS: forms, the card and noloop forms of a line's text after "<repo>: ", each with its kind (null with none); splits, each
# way to read a line as "<repo>: <text>" at one of its ": ", the longest repo first. A repo is not read from the text
# alone: a checkout no record names is named for its folder, which can hold ": " or end in ":", so a line's repo is
# the first split whose repo is a known record ($known, whether or not its health read, or this checkout's folder name:
# a record "Alpha" read must not take the line of a checkout "Alpha: Work" whose read failed, or that a record names
# by another name since). The folder name reads the health of the record that names this checkout since ($alias,
# fresh_alias). A line is kept when that repo's health did not
# read ($now, $wnow for a needs-the-yes line, or $lnow for a noloop line; pylib/foreman/common_wake.py fresh_gone).
FRESHFORMS='def yes: "needs the owner'\''s yes"; def noloop: "no loop"; def rci: "remote checks failed";
  def forms: [(capture("^(?<ref>(?:(?! is blocked since | has been blocked for ).)+?) needs the owner'\''s yes since (?<t>[0-9T:-]+Z): (?<why>.*)$") | .k = yes),
    (capture("^(?<ref>.+?)(?: \\(card (?<id>[A-Za-z0-9._-]+)\\))? is blocked since (?<t>[0-9T:-]+Z): (?<why>.*)$") | .k = "blocked"),
    (capture("^(?<ref>.+?)(?: \\(card (?<id>[A-Za-z0-9._-]+)\\))? has been blocked for [0-9hm]+ \\(since (?<t>[0-9T:-]+Z)\\): (?<why>.*)$") | .k = "still blocked"),
    capture("^not yet reported: blocked (?<ref>.+?)(?: \\(card (?<id>[A-Za-z0-9._-]+)\\))?$"),
    (capture("^remote checks failed on (?<sha>[0-9a-f]{40,64})\\b") | .k = rci),
    (select(test("^no loop is running(?:, and the daily limit pauses picks: a loop started now picks no card)?$")) | {k: noloop})] | first;
  def splits: split(": ") as $p | range($p | length - 1; 0; -1) as $n | {r: ($p[:$n] | join(": ")), rest: ($p[$n:] | join(": "))};
'
FRESH=$FRESHFORMS'
  def line: first(splits | . as $s | .rest | forms | select(. != null) | .r = $s.r
    | select(.r as $r | any($ARGS.named.known[]; . == $r))) // null;
  def card: line
  | select(. != null and (.why == null or (.why | test("; (#[0-9]+|card [A-Za-z0-9._-]+) was retried \\(review-retry\\), but the act was not logged: ") | not))) | . as $c
  | ($ARGS.named.alias[$c.r] // $c.r) as $h
  | if $c.k == noloop then select($ARGS.named.lnow[$h] == true)
    elif $c.k == rci then ($ARGS.named.cinow[$h] // null) as $ci | select(($ci | type) == "object" and ($ci.mode != "on" or $ci.state != "red" or $ci.sha != $c.sha))
    else (if $c.k == yes then $ARGS.named.wnow else $now end) as $cur
    | select($cur[$h] != null and (any($cur[$h][]; . as $i | ($i.why | tostring | startswith("asks: ") | not) and $i.ref == $c.ref and ($c.id == null or $i.card == $c.id) and ($c.t == null or $i.since == $c.t)
        and ($c.why == null or ($c.why | if $c.k == yes then . else sub("; (the review-retry of (#[0-9]+|card [A-Za-z0-9._-]+) failed|review-retry left it for the owner): [\\s\\S]*$"; "")
          | sub(" \\(as of [0-9]{2}:[0-9]{2}Z\\)$"; "") end) == $i.why)) | not)) end;
  split("\n") | (if .[-1] == "" then .[:-1] else . end) as $l
  | [$l[1:][] | card] as $g
  | if $g == [] then $l | join("\n")
    else [$l[1:][] | select([card] == [])] as $keep
      | if $keep == [] then ""
        else ($l[0] | if startswith("Conveyor: ") then "Conveyor: " + (ltrimstr("Conveyor: ") | split(" | ") | map(. as $p | ([$g[].r | select(. as $r | $p | startswith($r + ": "))] | max_by(length)) as $r
            | if $r == null then . else (.[($r | length) + 2:] | split("; ") | map(
                if . == noloop and any($g[]; .r == $r and .k == noloop) then empty
                elif . == rci and any($g[]; .r == $r and .k == rci) and (any($keep[] | line; . != null and .r == $r and .k == rci) | not) then empty
                else index(": ") as $j
                | if $j != null and (.[:$j] | IN("blocked", "still blocked", yes)) then .[:$j] as $k
                  | (reduce ($g | map(select(.r == $r and .k != null and .k != noloop and .k != rci and (.id == null or .k == $k))) | unique_by([.ref, .id])[]) as $x (" \(.[$j + 2:]) ";
                      split(" \($x.ref) ") | if $x.id == null or length == 1 then join(" ") else .[0] + " " + (.[1:] | join(" \($x.ref) ")) end)
                    | ltrimstr(" ") | rtrimstr(" "))
                  | if . == "" then empty else "\($k): \(.)" end
                else . end end)) as $s | if $s == [] then empty else "\($r): \($s | join("; "))" end end) | join(" | "))
          else . end) as $h | [$h] + $keep | join("\n") end end'
# stop_key <transcript>: the uuid of the transcript's last assistant entry (the reply that stops), which names one stop:
# every Stop hook of that stop reads the same, a later stop of the session a newer one. Empty with none.
stop_key() {
  [ -f "${1:-}" ] || return 0
  grep -F '"type":"assistant"' "$1" | jq -r 'select(.type == "assistant") | .uuid // empty | strings' 2>/dev/null | tail -n 1
}
# wake_opened <transcript> <stop key> <wake's first line>: 0 when the wake relayed at that stop opened a turn: a user
# entry after the assistant entry of that key holds the line in its text (as pylib/foreman/stop.py _opens reads a wake
# turn). An empty key (a wake relayed before the session's first reply: waiter.sh deliver) reads from the transcript's
# start. Nonzero with no transcript or line, a key not in it, or no such entry.
wake_opened() {
  [ -f "${1:-}" ] && [ -n "${3:-}" ] || return 1
  jq -Rne --arg k "${2:-}" --arg w "$3" 'first(foreach (inputs | fromjson? | objects) as $e ($k == "";
      . or ($e.type == "assistant" and $e.uuid == $k);
      select(. and $e.type == "user" and ($e.message.content | if type == "string" then . elif type == "array"
        then [.[] | objects | select(.type == "text") | .text | strings] | join("\n") else "" end | contains($w))))) // false' "$1" >/dev/null 2>&1
}
