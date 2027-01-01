# SPDX-License-Identifier: Apache-2.0
# The shared setup of the engine cases, sourced once by the runner (../conveyor.test.sh) before the case files
# (tests/*.test.sh): the scratch folder, the environment, the stubs, setup, loop, st, fail and the case runner.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# The cases' own sed -i and flock are GNU calls: on macOS they run Homebrew's, as the engine's do (portable.sh). The
# cases' processes ask glibc for huge pages where the host lets them (p_hugetlb; CONVEYOR_TEST_HUGETLB=0 turns it off;
# CONVEYOR_TEST_HOSTROOT: a case's fixture host, whose /sys is read in place of the host's). Under the read-manifest
# tracer (CONVEYOR_DEPS_OUT, lib/fileeach.sh) the host's mode is not read: the read would keep the pass out of the
# test cache, and the mode changes only how fast the cases run.
. "$SRC/lib/portable.sh"; p_tools; [ -n "${CONVEYOR_DEPS_OUT:-}" ] || P_HOSTROOT=${CONVEYOR_TEST_HOSTROOT:-} p_hugetlb
# AGYUSE (lib/agy.sh) and CODEXUSAGE (jq/codexusage.jq): the jq helpers that watch() splices in, for the cases that
# take watch() alone from lib/session.sh.
eval "$(grep '^AGYUSE=' "$SRC/lib/agy.sh")"
# shellcheck disable=SC2034 # read by watch() in cases that take watch() alone from lib/session.sh
CODEXUSAGE=$(<"$SRC/jq/codexusage.jq") || exit 1
# CPDEFS (lib/claudelast.sh): the jq compaction tests that go before jq/sessionread.jq and jq/codexread.jq, for the
# cases that run those files alone.
eval "$(grep '^CPDEFS=' "$SRC/lib/claudelast.sh")"
# wait_until: a case waits for a condition, never a set time (wait.sh).
. "$SRC/tests/wait.sh"
# The cases' folder: in TMPDIR, but under /tmp when TMPDIR is under $HOME. The cases write their folder into tracked
# files and run the privacy check on them, which names a home path (checkblock, relreuseset failed so).
case ${TMPDIR:-/tmp}/ in "$HOME"/*) T=$(mktemp -d /tmp/tmp.XXXXXXXXXX) ;; *) T=$(mktemp -d) ;; esac
# u+w: the installs are read-only. The slots' Zygotes (zyg_up) are told to end first; one the trap misses ends by itself
# within a second of the runner.
trap 'kill $(cat "${ZYG_DIR:-$T/zyg}"/*.pid 2>/dev/null) 2>/dev/null; [ -z "${ZYG_DIR:-}" ] || [ "$ZYG_DIR" = "$T/zyg" ] || { chmod -R u+w "$ZYG_DIR" 2>/dev/null; rm -rf "$ZYG_DIR"; }; chmod -R u+w "$T"; rm -rf "$T"' EXIT
# The cases read no file of the user's home or of the system's Git config (the owner's choice): under the read-manifest
# tracer each such read keeps the case file's pass out of the test cache. Git reads no system config or attributes,
# and as its global config a file of this run's own with the fast settings of a test run (testgit(), lib/testgit.sh:
# no disk flush, no automatic gc), which includes no file of the user's. HOME is a folder of the run's own (jq looks
# for ~/.jq at each call). Keep the caller's config and cache paths. In a per-file run these are private,
# and testhome copies the machine's slot and space limits into the private host file for slot_pool below.
export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 XDG_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config} XDG_CACHE_HOME=${XDG_CACHE_HOME:-$HOME/.cache}
# BOARDPY: the Python of the machine's Board virtualenv (conveyor.sh setup makes it), named before HOME changes, for
# the cases that run the Board's page server (patternstoreroute). XDG_DATA_HOME is then unset, also when the runner
# exports a private data folder with a link to the Board virtualenv. The cases' own data stays under their HOME,
# and the engine they load looks for no folder of the machine's (its versions folder, VERSIONS in lib/paths.sh).
# shellcheck disable=SC2034 # read by the cases that call the page server
BOARDPY=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
unset XDG_DATA_HOME
export HOME=$T/home; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null; . "$SRC/lib/testgit.sh"; testgit "$T/gitconfig" || { echo "lib.sh: the cases' git config $T/gitconfig could not be made" >&2; exit 1; }
# Git reaches only the scratch folder's repos (tests/helpers/gitfence.sh): under the GIT_DIR `git bisect run` exports, the
# fixture's `git -C "$R" init`, `commit -qm init` and `git init --bare .../origin` (fixture(), below) worked on the
# checkout the run was started in. Each case starts in its own folder, $T/$CASE (case_keep). With no fence (gitfence()
# failed), no case runs.
. "$SRC/tests/helpers/gitfence.sh" && gitfence "$T" || exit 1
# The private /tmp would hide the fixture's CLIs and HOME. In a read-only review only the
# CLI stubs need to write their call counts and arguments, even when T is outside /tmp.
if realbox=$(command -v bwrap); then
  mkdir "$T/bin" || exit 1
  {
    printf '#!/usr/bin/env bash\nbox=%q\nroot=%q\nportable=%q\n' "$realbox" "$T" "$SRC/lib/portable.sh"
    cat <<'EOF'
args=()
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
  if [ "$1" = --bind ] && [ "$3" = /tmp ]; then
    args+=("$1" "$2" "$3")
    if [ "${args[0]}" = --ro-bind ]; then
      [[ $root != /tmp/* ]] || args+=(--ro-bind "$root" "$root")
      args+=(--bind "$STUB" "$STUB")
      if [ -n "${CONVEYOR_DEPS_OUT:-}" ]; then
        . "$portable"
        for tf in "$CONVEYOR_DEPS_OUT" "$CONVEYOR_DEPS_OUT.status" "$CONVEYOR_DEPS_OUT.calls"; do
          [ -e "$tf" ] && rtf=$(p_realpath "$tf") && args+=(--bind "$rtf" "$rtf")
        done
      fi
    elif [[ $root == /tmp/* ]]; then
      args+=(--bind "$root" "$root")
    fi
    # A traced fileeach() run puts HOME (and so XDG_CACHE_HOME/LD_PRELOAD) under /tmp/conveyor-path.* outside $root.
    if [ -n "${LD_PRELOAD:-}" ]; then
      declare -F p_realpath >/dev/null || . "$portable"
      IFS=': ' read -r -a lps <<<"$LD_PRELOAD"
      for lp in "${lps[@]}"; do
        [[ $lp == /* && -e $lp ]] || continue
        rlp=$(p_realpath "$lp") && [[ $rlp == /tmp/* && $rlp != "$root"/* ]] && args+=(--ro-bind "$rlp" "$rlp")
      done
    fi
    shift 3
    break
  fi
  args+=("$1")
  shift
done
exec "$box" "${args[@]}" "$@"
EOF
  } > "$T/bin/bwrap" && chmod +x "$T/bin/bwrap" || exit 1
  PATH=$T/bin:$PATH
fi
# The engine folder and its HEAD, read once per run: each engine a case starts from this folder takes its commit (RAN,
# lib/paths.sh) from these and starts no git for it (herehead.test.sh). No case commits to this checkout (the fence).
CONVEYOR_HERE_HEAD=$(git -C "$SRC" rev-parse -q --verify HEAD 2>/dev/null) || CONVEYOR_HERE_HEAD=''
export CONVEYOR_HERE_DIR=$SRC CONVEYOR_HERE_HEAD
# The machine's test slots (lib/slots.sh), which each case takes one of (the runner; run_case): the pool of the
# runner's own host file (the machine's, or the testSlotsDir it names) and this run's home slot, read before the
# cases' environment below names a host file of their own. A loop a case runs is told the case's slot
# (CONVEYOR_TEST_SLOT, run_case) and this pool (CONVEYOR_TEST_POOL, read where the case's host file names no pool of
# its own), and runs its tests on that slot, taking none: never waiting for one of the machine's slots.
. "$SRC/lib/slots.sh"; slot_pool || exit 1
if [ -n "${CONVEYOR_PFR_WORKERS:-}" ]; then
  [[ $CONVEYOR_PFR_WORKERS =~ ^[1-9][0-9]{0,5}$ ]] || { echo "invalid engine worker count: $CONVEYOR_PFR_WORKERS" >&2; exit 1; }
  # The home slot needs no permit. Keep any tighter session limit.
  permits=$CONVEYOR_PFR_WORKERS
  [ -z "$SLOT_HOME" ] || permits=$((permits - 1))
  if [ -z "$SLOT_CAP" ] || [ "$permits" -lt "$SLOT_CAPN" ]; then
    SLOT_CAP=${SLOT_CAP:-$T}
    SLOT_CAPN=$permits
  fi
  unset CONVEYOR_PFR_WORKERS
fi
export CONVEYOR_TEST_POOL=$SLOT_N:$SLOT_DIR
# A run kept to one slot (CONVEYOR_TEST_ONESLOT) keeps this runner's cases on its slot, and a full run's budget (CONVEYOR_TEST_BUDGET) to its
# permits (slot_pool read both): the loops the cases run, on pools of their own too, take slots as any other run does.
unset CONVEYOR_TEST_ONESLOT CONVEYOR_TEST_BUDGET CONVEYOR_CARDRUN # CARDRUN: a case's decide is no card's (decideanswer())
# The test slots' Zygotes, where the pack's test.shellAccel is on (zygcall.sh): a case's fx_in and Zygote-safe loop
# commands run in a fork of its slot's.
. "$SRC/tests/zygcall.sh"
# A case's running mark at its end, its own or a stop's (run_case: case_named, case_stopped).
. "$SRC/tests/casemarks.sh"
# The file a case's keeper makes as soon as its case fails (case_keep), in a card's run of files that stops at its
# first failure (CONVEYOR_TEST_RED, lib/fileeach.sh). The runner's own, not its cases' (case_keep unsets it for the case): a case's own run fails on purpose.
CASE_RED=${CONVEYOR_TEST_RED:-}; unset CONVEYOR_TEST_RED
# A run inside a Conveyor card inherits the loop's own environment. CARDCTL is the loop's control record (run.sh hands
# it to each card): a case's card read the belt's rules for its own (with the belt's "visible changes need the owner's
# yes" off, t_branchvisible's card landed).
# CONVEYOR_MAIN and CONVEYOR_FOREMAN_DIR (the Foreman's launcher sets them) and CLAUDE_PROJECT_DIR (Claude Code's) name
# the real main checkout: a case that calls the engine with none of its own would read and write that checkout's state
# (issue 452). CONVEYOR_CARDS, where a shell or launcher exports it, names a machine's cards folder: a case that calls
# the engine with none of its own would take that folder's release lock, claims and live files, shared with every
# card that tests at the same time (caselocks.test.sh). Without it, a case's cards folder is beside its own main.
# TEST_STILL, TEST_PACKONLY, TEST_HARD, TEST_GIVEN, PACK and MUT_RUN are the engine's own settings. An engine before
# testonce() cleared them passed them to every test file it started: a case's own engine then ran the loop's check,
# found its fixture's main red and ran no test (mainredreplaced.test.sh failed in every pre-review run).
# CONVEYOR_TEST_SHARES is the shares folder a traced run of this file was given (fileeach()): a case's runner finds its own.
unset CARDCTL CONVEYOR_CARD_SETTINGS CONVEYOR_OPENCODE_PLUGIN CONVEYOR_CODEX_GUARD CONVEYOR_CARD_RULES CONVEYOR_CARD CONVEYOR_FOREMAN CLAUDE_CODE_SESSION_ID CONVEYOR_TEST_SLOTS \
  CONVEYOR_TEST_SHARES CONVEYOR_MAIN CONVEYOR_FOREMAN_DIR CLAUDE_PROJECT_DIR CONVEYOR_CARDS TEST_STILL TEST_PACKONLY TEST_HARD TEST_GIVEN PACK MUT_RUN
# `release-run ... --machine local` exports CONVEYOR_RELEASE_MACHINE to the suite it runs, this one included: a case
# that reads the suiteMachine rule (hostrule) would take this machine, whatever its fixture's rule says. A case that
# wants it passes `--machine local` to the engine.
unset CONVEYOR_RELEASE_MACHINE
# The load factor of the test run this runner is part of (CONVEYOR_LOAD_FACTOR, lib/loadfactor.sh loadfactor(); when
# unset, a run by hand, the machine's own, read as an engine run reads it: a by-hand run on a busy machine kept the
# limits of an idle one, and t_stall failed at its 45 s) scales each case's time limit (run_case). The cases get 1,
# which a loop a case runs keeps (loadfactor()): a time limit a case checks is the same on a busy machine as on an idle one.
. "$SRC/lib/loadfactor.sh"; CASE_LOAD=$(loadfactor)
export CONVEYOR_LOAD_FACTOR=1
# The file this runner runs (CONVEYOR_TEST_FILE, which the run names; else the case file run alone, whose self-exec line
# names it in CONVEYOR_SHELL_TEST_FILE; else the runner), for its cases' records (run_case). In a loop's test step it says, as it starts, that it writes them: a record {file} with no case in
# results/ of the run's log folder, so the loop reads a file of it whose filter ran no case as no result (testrun.sh
# nocases()); a file whose runner wrote no such record is never read so.
CASE_RUNFILE=${CONVEYOR_SHELL_TEST_FILE:-$0}; CASE_RUNFILE=${CONVEYOR_TEST_FILE:-${CASE_RUNFILE#./}}
[ ! -d "${CONVEYOR_TEST_LOG:-}" ] || { mkdir -p "$CONVEYOR_TEST_LOG/results" && jq -cn --arg f "$CASE_RUNFILE" '{file: $f}' > "$CONVEYOR_TEST_LOG/results/runner.$$"; }
# A time limit a case checks (seconds, or ms): <limit> times CASE_LOAD, rounded up, and under <below> when it is given,
# the wait the check tells a run apart from (a hang, a sleep), so on a busy machine the check still fails a run that
# waited it out; never under <limit>. A failure names the factor: "(limit <it>: <limit> times the load factor <f>)".
loadlimit() { # <limit> [<below>]
  awk -v n="$1" -v f="$CASE_LOAD" -v c="${2:-0}" 'BEGIN { x = n * f; x = (x == int(x)) ? x : int(x) + 1; if (c > 0 && x >= c) x = c - 1; if (x < n) x = n; print x }'
}
# The ceiling of a case's waits (wait_until, ev_wait) that name none of their own grows with the load too, as the case's
# time limit does: at a fixed 120 s, redcap failed on a full machine while main was good, and its card waited for main.
WAIT_CEILING=${WAIT_CEILING:-$(loadlimit 120)}
# The Foreman's mark (the session it is) is never this machine's own.
export XDG_STATE_HOME=$T/state
# The loop asks for a weekly limit reading while a card runs: never Claude's own here; a case sets its own.
export CONVEYOR_LIMIT_CMD=false
# `serve` asks which models have no price (noprice(), lib/control.sh): here the answer fails, so no loop lists the
# stub models the test pack lists as having none; a case of that look sets its own.
export CONVEYOR_NOPRICE_CMD=false
# Codex's models cache (climodels(), lib/control.sh) is never this machine's own. The shared one is read-only: a case
# that writes a cache exports its own CODEX_HOME under $T/$CASE, as cases run side by side and one case's cache there
# changed the models another case's snapshot read (clis.test.sh).
export CODEX_HOME=$T/codex-home; mkdir -p "$CODEX_HOME"; chmod a-w "$CODEX_HOME"
# Dedicated credential-only dir for Linux Codex review stubs so cxreviewcred() does not reject read-only $CODEX_HOME.
export CONVEYOR_CODEX_LOGIN_HOME=$T/codex-auth; mkdir -p -m 700 "$CONVEYOR_CODEX_LOGIN_HOME"
# The Antigravity CLI (agy) is never this machine's own: doctor asks an agy it finds on PATH for its sign-in with one
# real call, of up to 60 s, and prints the answer (agysignin(), lib/agy.sh). On a machine with agy and no sign-in,
# t_setupfresh's doctor printed that warning, a line the case does not allow, and t_followdoctor's three doctors ran
# on after the 60 s of the process that stands in for its loop. Each folder of PATH that holds an agy gives way to a
# folder of links to its other programs; a case that runs agy has a stub of its own ($STUB/agy, antigravity.test.sh).
nocmd() { # <command> <folder for the link folders>: a case hides one CLI so (in a subshell), its neighbours stay
  local d f i=0 ds=() p=()
  IFS=: read -ra ds <<<"$PATH"
  for d in "${ds[@]}"; do
    if [ -n "$d" ] && [ -e "$d/$1" ]; then
      i=$((i + 1)); mkdir -p "$2/$i" || return 1
      for f in "$d"/*; do [ "${f##*/}" = "$1" ] || ln -s "$f" "$2/$i/" || return 1; done
      d=$2/$i
    fi
    p+=("$d")
  done
  PATH=$(IFS=:; printf %s "${p[*]}")
}
! command -v agy > /dev/null || nocmd agy "$T/noagy" || { echo "the machine's agy could not be left out of the cases' PATH" >&2; exit 1; }
# So is the judge of the rule Split large issues (splitcheck(), lib/slices.sh): a case of that rule sets its own
# (slices.test.sh).
export CONVEYOR_SPLIT_CMD=false
# setup looks for a local API proxy on no port of this machine's (findproxy(), lib/setup.sh): a proxy running here
# would make every setup case ask for --builder-route and --reviewer-route. A case of that search names its stub proxy's port.
export CONVEYOR_PROXY_PORTS=
# Nor does it find this machine's own API keys, in the environment or in the env of Claude Code's settings file
# (routekey(), lib/control.sh): one found would make every setup case ask the routes, and check the key with a real
# call. A case of the API route names its own settings file and stub API.
unset ANTHROPIC_API_KEY OPENAI_API_KEY
export CONVEYOR_CLAUDE_SETTINGS=$T/no-claude-settings.json CONVEYOR_CLAUDEDYN=0 CONVEYOR_CLAUDESCHEMA=0 CONVEYOR_CLAUDEHEADLESS=00000 CONVEYOR_CLAUDEAPPEND=0 # CLAUDEDYN, CLAUDESCHEMA, CLAUDEAPPEND, CLAUDEHEADLESS: no claude stub is asked --help (claudedyn(), lib/control.sh), which a stub that counts its calls would count; sessionenv.test.sh's cases of the flag unset it, judgesnap.test.sh's of --json-schema set it
# The host file (the state folder, the terms file) is never this machine's own; a case writes its own, in a folder of
# its own (case_keep).
export XDG_CONFIG_HOME=$T/config
# An address is put together with AT, so this file holds none itself (the privacy check runs over it).
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
st() { jq -r "$1" "$ST/cards.jsonl"; }
# Event barriers, with no poll: ev_signal <name> writes a line to the pipe $T/$CASE/ev/<name>; ev_open <name> opens it
# in EV_FD (reopening when its path was made anew) so writes never block or drop; ev_wait <name> [<seconds>] takes one,
# blocked in `read -t` at 0% CPU, or at its ceiling (default WAIT_CEILING) names the event and returns 1.
# A shell's first ev_open or ev_wait of a name keeps its pipe open until that shell ends, or until the pipe at its path
# is made anew (its folder removed), when the next call opens the new one: a signal is kept for its next ev_wait; with
# no shell, it waits for an ev_wait. A name not of [A-Za-z0-9_-], or a ceiling not over 0 (`read -t 0` takes none): 2.
declare -gA EV_FD=() # each pipe ev_open/ev_wait keeps open, by its path
ev_pipe() { # <name>: sets the caller's evp to that pipe, made when no process has
  [[ $1 =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ev: the event name '$1' is not letters, digits, _ and -" >&2; return 2; }
  evp=$T/$CASE/ev/$1; mkdir -p "${evp%/*}" && { [ -p "$evp" ] || mkfifo "$evp" 2>/dev/null || [ -p "$evp" ]; } \
    || { echo "ev: $evp is not a named pipe and could not be made one" >&2; return 2; }; }
ev_open() { # <name>: sets the caller's evp and keeps its pipe open in EV_FD (reopening when its path was made anew)
  local fd
  ev_pipe "$1" || return; fd=${EV_FD[$evp]:-}
  [ -n "$fd" ] && p_fdis "$fd" "$evp" || { [ -z "$fd" ] || exec {fd}<&-; exec {fd}<> "$evp" || return 2; EV_FD[$evp]=$fd; }; }
ev_signal() { local evp; ev_pipe "$1" && echo "$1" > "$evp"; }
ev_wait() { local evp t=${2:-${WAIT_CEILING:-120}}
  [[ $t =~ ^[0-9]*\.?[0-9]+$ && $t =~ [1-9] ]] || { echo "ev_wait: the ceiling '$t' of $1 is not a number of seconds over 0" >&2; return 2; }
  ev_open "$1" || return
  read -r -t "$t" -u "${EV_FD[$evp]}" _ || { echo "ev_wait: no ev_signal $1 within $t s ($evp)" >&2; return 1; }; }
# The virtual clock: clock_advance <sec> moves CONVEYOR_NOW (what clock() in lib/control.sh reads) on by <sec> whole seconds at once, with no wait; unset or empty, it starts at now. Seconds or a CONVEYOR_NOW that are not whole: 2.
clock_advance() { [[ $1 =~ ^[0-9]+$ && ${CONVEYOR_NOW:-0} =~ ^[0-9]+$ ]] || { echo "clock_advance: '$1' s on from CONVEYOR_NOW '${CONVEYOR_NOW:-}': each must be whole seconds" >&2; return 2; }; export CONVEYOR_NOW=$((10#${CONVEYOR_NOW:-$EPOCHSECONDS} + 10#$1)); }
# Fails naming each line of the records file the record check refuses, with its field. A case that proves a writer's
# line checks calls this, not `loop check`: that sets a refused line aside and exits 0. checkrecs: that check alone.
checkrecs() { python3 -S "$SRC/pylib/state.py" - check -; }
recok() { local bad # <records file> <what wrote them>
  bad=$(checkrecs < "$1") || fail "the record check did not run on the records of $2"
  [ -z "$bad" ] || fail "$2 wrote a record the check refuses: $(while IFS=$'\t' read -r l f _; do
    printf '\nline %s: the field %s is not in pylib/schema.py or has a type it refuses: %s' "$l" "$f" "$(sed -n "${l}p" "$1" | cut -c1-400)"; done <<<"$bad")"
}
# A card's lines apart from the marks (deps, start, filed, pushed, issue) and its land and fit records: the steps of the review rule.
export NOMARK='(.step | IN("deps", "start", "filed", "pushed", "issue", "land", "fit") | not)'
# The changed tests a card runs before it lands are $STUB/test-cmd, the test.command of main's pack (setup): it
# passes unless a case writes its own. The run of a card's failing cases on main (mainred.sh verdicts(): a worktree under
# cards/mainrun/) runs $STUB/mainrun-cmd, and with none passes, running nothing: a case that fails on a card is the card's
# to fix, as before main was asked, unless a case writes one. So does the run of a bug card's test files on main without
# the fix (bugproof.sh bugproof(), in the same folder).
# A bug card's build, for a case of a bug card that goes on to review (one whose issue has the label `bug`): it fixes
# a.txt (one line more) and writes a.test.sh, which holds that a.txt has at least the lines it has with the fix, so the
# test fails on main's code without the fix, wherever main is (bugproof.sh bugproof()). With the rule on, without this test the card is sent back to build
# and blocked, never reviewed.
provenbug() { echo 'echo two >> a.txt; echo "[ \$(wc -l < a.txt) -ge $(wc -l < a.txt) ]" > a.test.sh' > "$STUB/build"; echo 'bash a.test.sh' > "$STUB/mainrun-cmd"; }
# One poll (--once) of the Foreman's Conveyor watcher on the snapshot in <T>/<case>/snap, <n> minutes after the first;
# wake: the wake it put in pending, or empty. Its own Foreman folder, host file and main checkout, set for the watcher
# alone: the engine's own commands in the case keep the state folder setup gave them.
watchpoll() { # <n>
  local w=$T/$CASE/watch fd=$T/$CASE/watch/foreman
  if [ ! -d "$w/main" ]; then
    mkdir -p "$w/home" "$w/config/conveyor" && jq -n --arg m "$w/main" '{records: [{repo: "alpha", main: $m}]}' > "$w/config/conveyor/host.json" \
      && git init -q "$w/main" && mkdir -p "$w/main/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$w/main/.conveyor/project.json" \
      || fail "the watcher's fixture was not made"
  fi
  rm -f "$fd"/pending/*.wake
  env -u CONVEYOR_FOREMAN -u CLAUDE_PROJECT_DIR HOME="$w/home" XDG_CONFIG_HOME="$w/config" CONVEYOR_FOREMAN_DIR="$fd" CONVEYOR_MAIN="$w/main" \
    CONVEYOR_FOREMAN_NOW=$(($(date +%s) + 60 * $1)) CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in snapshot) cat '$T/$CASE/snap' ;; *) exit 3 ;; esac" \
    bash "$SRC/foreman/watch-conveyor.sh" --once 2>> "$T/$CASE/watch.err"
  # shellcheck disable=SC2034 # read by the cases that call it
  wake=$(cat "$fd"/pending/*.wake 2>/dev/null)
}
# engine_once <commands>: <commands> run (eval) with the engine loaded as fx_in loads it (CONVEYOR_MAIN=$R, cards under
# the case's folder, `names` run), but loaded once per case: an engine load of the libraries is about as slow as a
# new engine start, so a case that called the engine many times paid for many loads. The first call starts one shell
# that loads the engine and then waits; each call is a fork of that shell, with the caller's exported environment
# and folder and stdin /dev/null; it prints the call's output and error output (in that order, each whole) and
# returns the call's exit. The load is kept per main and pack text: a call after the pack changes ends the shell
# and loads again, as a load reads the pack. The control record is read at each call, not at the load. Exit 9:
# the engine could not be loaded (its output on stderr). It uses no other helper, so a shell the case starts (a
# hook's CONVEYOR_FOREMAN_ASK, filedhold.test.sh) can run it, from `declare -f engine_once`, with R, T, CASE and SRC.
engine_once() { # <commands>
  local d k x rc
  k=$(set -o pipefail; { printf '%s\n' "$R"; cat "$R/.conveyor/project.json"; } | cksum) || { echo "engine_once: no pack in $R" >&2; return 9; }
  d=$T/$CASE/engine/${k%% *}
  if [ ! -p "$d/in" ]; then
    # The load of the pack before is ended, and its FIFO taken away: a pack set back to that text loads again.
    for x in "$T/$CASE"/engine/*/pid; do [ ! -f "$x" ] || { kill "$(cat "$x")" 2>/dev/null; rm -f "$x" "${x%/pid}/in"; }; done
    mkdir -p "$d" && mkfifo "$d/in" "$d/ready" || return 9
    # The shell holds none of the caller's descriptors (a lock, a pipe a $( ) waits on), as it outlives the call, but
    # two: the case's test slot (CONVEYOR_TEST_SLOT), which a call's tests() would else wait for another slot in place
    # of, and the trace (BASH_XTRACEFD, the coverage log), which would else lose each call's lines.
    ( ok='' pre=$PATH fd='' q='' v='' s=${CONVEYOR_TEST_SLOT:-} t=${BASH_XTRACEFD:-}
      s=${s%%.*}
      for x in /dev/fd/*; do
        x=${x##*/}; [ "$x" -le 2 ] 2>/dev/null || [ "$x" = "$s" ] || [ "$x" = "$t" ] || eval "exec $x>&-" 2>/dev/null
      done
      trap '[ -n "$ok" ] || echo 9 > "$d/ready"' EXIT
      echo "$BASHPID" > "$d/pid"
      export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
      . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 9
      ok=1; trap - EXIT; echo 0 > "$d/ready"
      pre=${PATH%"$pre"} # what the load put before PATH (p_path, on macOS), put before each caller's PATH
      exec {fd}<> "$d/in"
      while read -r -u "$fd" q; do
        ( exec {fd}<&-
          for v in $(compgen -e); do unset "$v"; done 2> /dev/null
          # shellcheck disable=SC1090 # the caller's environment, written by the call below
          . "$q.env" 2> /dev/null; PATH=$pre$PATH; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
          # shellcheck disable=SC2034 # LOGFD is the engine's own stderr (conveyor.sh): the call's, not the first caller's
          exec {LOGFD}>&2; eval "$(< "$q.cmd")" ) > "$q.out" 2> "$q.err" < /dev/null
        echo $? > "$q.rc"
      done ) > "$d/log" 2>&1 < /dev/null &
    read -r rc < "$d/ready"
    [ "$rc" = 0 ] || { cat "$d/log" >&2; rm -f "$d/in" "$d/pid"; return 9; }
  fi
  x=$d/c$BASHPID.${EPOCHREALTIME//[!0-9]/}
  printf 'cd -- %q || exit 9\n%s\n' "$PWD" "$1" > "$x.cmd" && mkfifo "$x.rc" || return 9
  for k in $(compgen -e); do printf 'export %s=%q\n' "$k" "${!k}"; done > "$x.env"
  echo "$x" > "$d/in"
  read -r rc < "$x.rc"
  cat "$x.out"; cat "$x.err" >&2; rm -f "$x".*
  return "$rc"
}
# The checks of the Board's fix cards (fixcheck.test.sh, runcheck.test.sh): the engine as the loop loads it, in a shell
# of the case's main ($R), cards under the case's folder, with <commands> run there (eval); its output in run.out, its
# exit in $RC, the first line of what the review is shown (<worktree>.unfixed of $FXWT) in $WHY.
# FXWT is none until a case's fx_wt makes its worktree: set here, as a case file run alone sources no other file's.
# Where the case's slot has a Zygote (zyg_ok) on $SRC, the shell is a fork of it (zyg_fx) that keeps preloaded
# functions and replays only top-level code when available; else it loads the engine in full.
FXWT=$T/none
fx_load() { # <commands>
  export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
  . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 9
  names || exit 9
  eval "$1"
}
fx_in() { # <commands>
  # Stage fixtures that start after cardopen have no review brief.
  set -- "rprompt=''; $1"
  if zyg_ok && [ "$SRC" = "${ZYG_SRC:-}" ]; then zyg_fx "$1" > "$T/$CASE/run.out" 2>&1; RC=$?
  else ( fx_load "$1" ) > "$T/$CASE/run.out" 2>&1; RC=$?; fi
  [ "$RC" != 9 ] || fail "the engine could not be loaded: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2034 # read by the cases of fixcheck.test.sh and runcheck.test.sh
  WHY=$(head -n 1 "$FXWT.unfixed" 2>/dev/null)
}
# Run cardopen through the real brief step with no kept work or split.
fx_cardbrief() {
  fx_in 'c=c1-5 n=5 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline="" yfile="" note="" mode="" from=""
    visplan() { :; }; slicepre() { SLICEP=""; }; inherit() { :; }; cardmockup() { :; }; resumeplan() { :; }
    splitcheck() { :; }; modelpick() { :; }; testlinks() { :; }; deps() { :; }; record() { :; }
    block() { echo "block: $4"; }
    '"$1"
}
fx_settings() { echo '{}' > "$FXWT.settings" || fail "could not write the card's session settings"; }
# Card c7's worktree on main ($FXWT), with <change> made in it and staged; main holds the <file> <content> pairs first.
fx_wt() { # <change> [<file> <content>]...
  local c=$1; shift
  while [ $# -gt 1 ]; do printf '%s\n' "$2" > "$R/$1"; git -C "$R" add "$1"; shift 2; done
  git -C "$R" commit -qm 'tests' || fail "main's files"
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" && (cd "$FXWT" && eval "$c") && git -C "$FXWT" add -A || fail "the card's change could not be staged"
}
# The engine, as `bash conveyor.sh <command>`; a Zygote-safe command (ZYG_LOOP) in a fork of the case's slot Zygote
# where there is one (zyg_ok, zyg_loop).
loop() {
  if [[ $ZYG_LOOP == *" ${1:-} "* ]] && zyg_ok && [ "$SRC" = "${ZYG_SRC:-}" ]; then zyg_loop "$@"; return; fi
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" "$@"
}
# The tunables, models and checks are the pack's: a case changes them in main's pack, for the rest of the case
# (tune), or for one command (tuned).
tune() { jq "$@" "$R/.conveyor/project.json" > "$STUB/pack.new" && mv "$STUB/pack.new" "$R/.conveyor/project.json"; } # [jq options] <jq filter>
tuned() { # <jq filter> <command...>
  local rc; cp "$R/.conveyor/project.json" "$STUB/pack.was"; tune "$1"; shift; "$@"; rc=$?; mv "$STUB/pack.was" "$R/.conveyor/project.json"; return $rc
}
# The control record, the only home of the cap and the two seats' models: as the fixture seeds it (seed, once a run;
# setup copies it, and a case that changed the state may seed it again with $ST set), or with one
# seat's model changed and its effort kept (seatset). The judge off, visible changes waiting for the owner's yes and
# a push after each landing are set here, not left to control-defaults.json (judge on, visible off, push off): a case
# turns them as it needs. The rule Split large
# issues is off (its default is on): a card's lines are those of today's cards; its cases (slices.test.sh) turn it on.
seed() {
  mkdir -p "$ST"
  echo '{"mode":"run","cap":5,"guard":null,"held":[],"order":[],"rules":{"P0":true,"P1":true,"P2":true,"followups":true,"push":true,"visible":true,"split":"off","never":[]},"model":{"cli":"claude","model":"m","effort":"medium"},"reviewer":{"cli":"codex","model":"x","effort":"medium"},"judge":null,"judgeOn":false,"start":"queue","startHeld":[],"startSeen":[]}' \
    > "$ST/control.json"
  # The sort of the work filed before the self-heals list, logged as run: a loop picks nothing before one is
  # (healsonce(), lib/heals.sh); and the pass that fills heal, marked as run (healsrejudge()), so it takes no stub judge answer. Their cases remove them.
  echo '{"time":"2026-01-01T00:00:00Z","ended":"2026-01-01T00:00:00Z","judge":null,"items":[]}' > "$ST/healssort.jsonl"; echo 1 > "$ST/selfheals.healed"
}
# watchturns (after setup, before the loop starts) notes each one-second tick of runpause() in $TURNS
# with a line holding the main checkout. One wait can have several ticks. Set poll and idle to 1 to count turns.
# turns <n> [<main>] (default: $R) returns once that loop has begun <n> more ticks.
# atturn <commands>: a loop's next tick runs them (bash) before it is noted, so `turns 1` after it returns once
# they ran. They run between two turns, never in one: a file one part of a turn read and a later part reads again
# reads the same to both. A wait ended before they ran or were cleared runs them again: they must do no harm twice.
# The machine's Conveyor (machineloop) notes the wait that ends each of its turns as a line `machine`: turns <n> machine.
# That wait is 1 s here, not its 5 s (MACHINE_POLL): a case waits for its turns, never for their seconds, and five
# seconds a turn made the machine's cases sit out a minute each.
# A step's pause between two checks of its seat's CLI (seatwait(), SEAT_PAUSE) is noted as a line `seatwait` and not
# waited out: four of them would hold a card two minutes.
watchturns() {
  export TURNS=$T/$CASE/turns; : > "$TURNS"
  sleep() { case ${FUNCNAME[1]:-} in runpause) [ ! -e "$TURNS.at" ] || { bash "$TURNS.at" && rm -f "$TURNS.at"; }; echo "${CONVEYOR_MAIN:-}" >> "$TURNS" ;; machineloop) echo machine >> "$TURNS"; set -- 1 ;; seatwait) [ "$1" != "${SEAT_PAUSE:-}" ] || { echo seatwait >> "$TURNS"; set -- 0; } ;; esac; command sleep "$@"; } # sleep: the engine's own, passed on as called
  export -f sleep
}
atturn() { printf '%s\n' "$1" > "$TURNS.new" && mv "$TURNS.new" "$TURNS.at"; } # <commands>
turns() { # <n> [<main>]
  local m=${2:-$R} n; n=$(( $(grep -cxF "$m" "$TURNS") + $1 ))
  wait_until "[ \"\$(grep -cxF '$m' '$TURNS')\" -ge $n ]" || fail "the loop of $m did not take $1 more turns"
}
# One project of the machine under $T/<case>/<name>: setup() there, polling every second, every review a GO, and
# a build that marks its card running ($SH/run/<name>-<issue>) and waits for $SH/go-<name>-<issue> (or $SH/go) before
# it writes a file of its own, so no two cards share a file. Sets P_<name> to its main checkout. For the machine's
# cases, machine.test.sh and machineend.test.sh.
project() { # <name> <issues json>
  local c=$CASE; CASE=$c/$1; setup "$2"; CASE=$c
  tune '.tunables.idle = 1 | .tunables.poll = 1'
  for i in $(seq 1 20); do echo "$GO" > "$STUB/review.$i"; done
  printf 'n=${PWD##*-}; k=%s-$n; echo "$k" >> %q; [ "$n" != 23 ] || exit 1; : > %q/run/$k
for i in $(seq 600); do [ -e %q/go-$k ] || [ -e %q/go ] && break; sleep 0.1; done; rm -f %q/run/$k; echo "$n" > "f$n.txt"\n' \
    "$1" "$SH/started" "$SH" "$SH" "$SH" "$SH" > "$STUB/build"
  printf -v "P_$1" %s "$R"
}
# gh, claude and codex as each project's own stubs: the project is the one whose checkout the call runs in (its main
# checkout, or a card's worktree of it).
dispatch() {
  mkdir -p "$SH/bin" "$SH/run"
  for p in gh claude codex; do
    printf '#!/usr/bin/env bash\nm=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 9\nm=${m%%/.git}; export STUB=${m%%/main}/stub\nexec "$STUB/%s" "$@"\n' "$p" > "$SH/bin/$p"
    chmod +x "$SH/bin/$p"
  done
  PATH=$SH/bin:$PATH
}
# The card of the case's one picked issue, run by card() in a shell of the engine (fx_in), not by a loop run: the
# pick takes the issue, and card() runs it to its end. A case calls this only for what card() alone makes as it goes.
# For rules.test.sh and testruns.test.sh. [commands]: run first in that shell, as fulanded.test.sh wraps an engine function.
rulecard() { # <issue> [commands]
  fx_in "${2:-}"$'\n''cd "$R" && read -r c n _ <<<"$(locked pick "" "" "$(asked)")" && [ "$n" = '"$1"' ] || { echo "pick took ${n:-nothing}"; exit 3; }; card "$c" "$n"'
  [ "$RC" != 3 ] && [ -s "$ST/cards.jsonl" ] || fail "#$1 was not picked (exit $RC): $(tail -n 20 "$T/$CASE/run.out")"
}
# A worktree of main, $T/$CASE/cards/<name>, with <change> made in it and staged, as a card's change is staged.
rulewt() { # <name> <change>
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$1" && (cd "$T/$CASE/cards/$1" && eval "$2") && git -C "$T/$CASE/cards/$1" add -A \
    || fail "the worktree $1 and its change"
}
seatset() { # <model|reviewer> <model> [cli]
  jq -c --arg k "$1" --arg m "$2" --arg c "${3:-}" '.[$k].model = $m | if $c != "" then .[$k].cli = $c elif ($m | startswith("opencode:")) then .[$k].cli = "opencode" elif ($m | startswith("claude-")) then .[$k].cli = "claude" elif ($m | startswith("gpt-")) then .[$k].cli = "codex" elif ($m | startswith("gemini-")) then .[$k].cli = "antigravity" else . end' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
}
GO=$'USER-VISIBLE: no\nVERDICT: GO'
NOGO=$'[P1] a.txt:1 wrong word\nNEW CARD: b.txt is stale\nUSER-VISIBLE: no\nVERDICT: NO-GO'
NOGO3=$'[P0] a.txt:1 wrong word\nb.txt:22 no mark here\n[P2] c.txt:3 a nit\nNEW CARD: b.txt is stale\nUSER-VISIBLE: no\nVERDICT: NO-GO'
# A review with each finding moved to other lines (a.txt:1 becomes a.txt:<k>1): the review of round <k> in a case
# whose rounds must not repeat a finding (one that comes back after its fix round ends the loop early).
moved() { sed -E "s/\.txt:([0-9]+)/.txt:$1\1/g" <<<"$2"; } # <k> <review>
# The review on stdin, as review <k> of a case whose loop runs on past review 2: a NO-GO of new P2 findings alone ends
# the loop (loopstop(): new-p2), so reviews 1 and 2 have their first P2 made a P1 and get a fix round.
p1at2() { if [ "$1" = 1 ] || [ "$1" = 2 ]; then awk '!d && sub(/\[P2\]/, "[P1]") { d = 1 } 1'; else cat; fi; } # <k>
# NOGO3 with each finding a P2 (its P0, and the line with no level, which counts as a P1): a last NO-GO that lands with its follow-ups filed (one with a P0 or a P1 does not land).
PORTNOGO=${NOGO3/\[P0\]/[P2]}; PORTNOGO=${PORTNOGO/$'\n'b.txt:22/$'\n'[P2] b.txt:22}
# rebasesetup <issue>: a fresh main with that one issue, every review a GO; the build adds a line, and its rebuild
# after a landing conflict ($STUB/rebuild) keeps what it was handed.
rebasesetup() {
  setup "[$(issue "$1" 2026-01-01)]"; for i in 1 2 3 4; do echo "$GO" > "$STUB/review.$i"; done
  # The build adds a line; meanwhile main changes the line beside it. The rebuild holds both.
  cat > "$STUB/build" <<'EOF'
if grep -q '^# Landing conflict' "$STUB/brief"; then cat a.txt > "$STUB/started-from"; eval "$(cat "$STUB/rebuild")"
else echo two >> a.txt; fi
EOF
}
# conflicted <issue> <commands>: card c7 of <issue> as card() holds it when land() (lib/claim.sh) says its change no
# longer applies to main, with no card run: its worktree ($FXWT, fx_wt) on main's earlier commit with the build's line
# two staged in a.txt, main's a.txt then changed to ONE, and card()'s locals after a GO that let it land. <commands>
# run in that shell: land1 is land()'s answer (it writes <worktree>.patch from the staged change, t the conflict), and
# outcome adds what card() acts on after landconflict() (go, and the rebased, ported, parsecheck, kept and pass it
# sets) to $OUTCOME, one JSON line a call.
conflicted() {
  fx_wt 'echo two >> a.txt' b.txt b
  echo ONE > "$R/a.txt"; git -C "$R" commit -qam other || fail "main could not be moved"
  fx_in 'cd "$R" || exit 3; n='"$1"' c=c7 br="" wt=$CARDS/c7
    issue=$(gh issue view "$n" --json number,title,body,labels,milestone) || exit 3
    sprompt="the card prompt"
    was="" res=GO ended="{}" rebased="" ported="" ups="" dec="" left="" tfix="" caught="" pass=1 rounds=0 last="" docs="" docpass="" kept="" parsecheck="" fin="" finend="{}" kp="" why="" old="" err=""
    land1() { git -C "$wt" add -A && git -C "$wt" diff --cached --binary --no-renames > "$wt.patch"; t="rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt"; }
    outcome() { jq -cn --arg go "$go" --arg r "$rebased" --arg p "$ported" --arg pc "$parsecheck" --arg k "$kept" --argjson pass "$pass" \
      "{go: \$go, rebased: \$r, ported: \$p, parsecheck: \$pc, kept: \$k, pass: \$pass}" >> "$T/$CASE/outcome"; }
    '"$2"
  # shellcheck disable=SC2034 # OUTCOME is read by the cases that call conflicted (port.test.sh, resume.test.sh)
  OUTCOME=$(cat "$T/$CASE/outcome" 2>/dev/null)
  [ "$RC" = 0 ] || fail "landconflict could not be called on #$1, or the commands after it failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
setup() { # <issues json>: a fresh main repo, the three stubs, one billing and one prism ruling
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST
  # The fixture of this run (fixture, below), copied whole in one cp: main, with its per-file test links committed and
  # its state seeded, the stubs and origin. Merged into what the case may have made there before. Setup starts no git
  # and no jq (setupspawn.test.sh): each was a process start in every one of thousands of cases.
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE/main" "$FIXTURE/stub" "$FIXTURE/origin" "$T/$CASE/" \
    || fail "the run's fixture could not be copied into the case's folder"
  caseown
  casestate
  echo "$1" > "$STUB/issues.json"; PATH=$STUB:$PATH; clireport
}

. "$SRC/tests/helpers/engine.sh"

# A fresh report of the installed CLIs in the case's state folder, with the fixture's seats' models: names() then asks no
# stub for its models. Bug: since #4037 it asked each one, so its warnings stood before the output a case reads, a stub
# recorded a call of its own and one that waits held the case for 20 s; main was red in one test file after another. A
# case about the report itself writes its own, or removes this one. Written with no process start, as setup is.
clireport() {
  printf '{"at":%d,"clis":{"claude":["m"],"codex":["x"],"opencode":null,"antigravity":null},"px":false}\n' "$EPOCHSECONDS" > "$ST/clis.json" \
    || fail "the CLIs' report could not be written to $ST/clis.json"
}
# The state folder of a case's fixture copy, as every reader finds it: with no host file (a case writes one into its
# own folder before setup, if any), it is $R/conveyor/state (lib/paths.sh), where the fixture seeded it, and asking the
# engine cost each case 0.08 s. With one, the seeded state moves to the folder the engine names.
casestate() {
  ST=$R/conveyor/state
  if [ -e "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json" ]; then
    ST=$(loop state-dir) && [ -n "$ST" ] || fail "loop state-dir named no state folder for the case's host file"
    [ "$ST" = "$R/conveyor/state" ] || { mkdir -p "$ST" && cp -a "$R/conveyor/state/." "$ST/" && rm -rf "$R/conveyor/state"; } \
      || fail "the fixture's state could not be moved to $ST, the state folder of the case's host file"
  fi
}
# Main's origin and pack made the case's own, in a copy of the fixture (setup) or of a checkpoint (ckpt, tests/ckpt.sh)
# in $T/$CASE, which names origin as ../origin and has no pack of its own. Starts no git and no jq (setupspawn.test.sh).
caseown() {
  local sp sj gc og ou=$'\turl = ../origin\n'
  # Main's origin, ../origin in the fixture, named by its whole path in main's git config, as a quoted git config
  # value: git takes a relative URL from the folder it runs in, and the engine pushes from worktrees elsewhere (the
  # push worktree, a lanesDir lane), where ../origin is no repo.
  og=$T/$CASE/origin; og=${og//\\/\\\\}; og=${og//\"/\\\"}
  { IFS= read -r -d '' gc < "$R/.git/config"; [[ $gc == *"$ou"* ]]; } || fail "main's git config $R/.git/config names no origin at ../origin"
  printf %s "${gc/"$ou"/$'\turl = "'"$og"$'"\n'}" > "$R/.git/config" || fail "main's origin could not be set to $T/$CASE/origin"
  # The pack (fixture): its __STUB__ is the case's stub folder, as a JSON string's text (jsonstr, its quotes off). Then the repository's kept visibility (privmode()): private, the test pack's old privacy.mode, read long ago, so a case's own gh stub that gives no visibility keeps it and the shared stub's answer ($STUB/visibility) replaces it.
  { IFS= read -r -d '' sp < "$FIXTURE/project.json.tmpl"; [ -n "$sp" ]; } || fail "the fixture's pack $FIXTURE/project.json.tmpl could not be read"
  jsonstr sj "$STUB"; sj=${sj:1:${#sj}-2}
  printf %s "${sp//__STUB__/"$sj"}" > "$R/.conveyor/project.json" && jsonstr og "$T/$CASE/origin" && printf '{"repo":%s,"visibility":"private","at":"1970-01-01T00:00:00Z"}\n' "$og" > "$R/conveyor/state/privacy-visibility.json" || fail "the case's pack, or its kept visibility, could not be written"
}
# The per-file fixture, every case's, made once a run in $FIXTURE (fixture(); a case may call it again with $R and
# $STUB set), as a card runs each test file alone (tests(), lib/testrun.sh): main commits
# a.txt's stub test file a.test.sh and .conveyor/test-links.json linking a.txt to it, and pushes them; the pack's
# test.fileCommand is the stub $STUB/file-cmd ($STUB/mainrun-cmd on main, else
# $STUB/test-cmd), and test.command is that stub too. push.check is false, so a landing runs no linked test before its
# push (a case of that check turns it on). So a card that changes a.txt runs a.test.sh alone, through test.fileCommand.
# The run of a card's tests before its first review (cardland.sh pretest(): in the card's worktree, cards/<card>,
# whose last start line is of the test step and marked before "review") passes and runs nothing, unless a case writes
# $STUB/pretests: the cases of the Test step keep their runs of $STUB/test-cmd, counted in $STUB/tests, and the main
# moves those runs make ($STUB/move) after the review. That run's own log in the run's log folder names the file
# `-- notrun` (testfails() notRun), so the run keeps no pass of it (rerunlist()) and the Test step runs it: bug, the
# skipped run was kept as a pass, and the Test step of an unchanged change ran no $STUB/test-cmd. Every other run, a
# retry's Test step from a kept review or a case's own call of tests() with no records, runs $STUB/test-cmd: a bug
# guessed the run before the review from the records (a start of the test step and none of a review), so those runs
# passed with no test run.
filemode() {
  echo 'case $PWD in */mainrun/*) [ ! -f "$STUB/mainrun-cmd" ] || . "$STUB/mainrun-cmd" ;; */cards/c*) if [ ! -e "$STUB/pretests" ] && jq -se --arg c "${PWD##*/}" '"'"'[.[] | select(.card == $c and .step == "start")] | last | .of == "test" and .before == "review"'"'"' "$ST/cards.jsonl" > /dev/null 2>&1; then echo "-- notrun $CONVEYOR_TEST_FILE" >> "$CONVEYOR_TEST_LOG/pretest-stub"; else . "$STUB/test-cmd"; fi ;; *) . "$STUB/test-cmd" ;; esac' > "$STUB/file-cmd"
  echo '# The stub test file of a.txt: the pack'"'"'s test.fileCommand runs $STUB/file-cmd for it.' > "$R/a.test.sh"
  git -C "$R" add a.test.sh || fail "main's stub test file a.test.sh could not be staged"
  linkset '{"a.txt": ["a.test.sh"]}'
  tune '.test.fileCommand = ". \"$STUB/file-cmd\"" | .push.check = false | .test.command = .test.fileCommand'
}
# Main's committed test links (.conveyor/test-links.json, which the fixture's .gitignore leaves out, so added by
# force) set to <json>, committed with anything staged and pushed: after setup, a case's links of its own.
linkset() { # <links json>
  echo "$1" > "$R/.conveyor/test-links.json" && git -C "$R" add -f .conveyor/test-links.json && git -C "$R" commit -qm 'test links' \
    && git -C "$R" push -q origin main || fail "main's test links could not be set to $1"
}
# The fixture every case's setup copies (cp -a), made once per run, as this file is read, in $FIXTURE: main's repo
# (a.txt and .gitignore committed, then the per-file fixture's a.test.sh and test links: filemode; its pack's card
# rules and hooks, untracked; its state seeded in conveyor/state: seed, and the release limit's reason), origin (a
# bare repo main is pushed to), the stubs, and the pack as project.json.tmpl beside them. Made afresh by each case it
# cost the case about 0.15 s; copied, about 0.03 s. Nothing in it names its own folder: the stubs find the case's by
# $STUB and $R, main names origin as ../origin (its folder's sibling), which setup makes the case's origin's whole
# path, and the pack names the stub folder as __STUB__, which setup fills in.
fixture() { # <folder>
  local R=$1/main STUB=$1/stub ST=$1/main/conveyor/state
  mkdir -p "$R/.claude/metrics" "$R/.conveyor" "$STUB" || return 1
  git -C "$R" init -q -b main; echo one > "$R/a.txt"
  cp "$SRC/lib/test-card-rules.md" "$R/.conveyor/card-rules.md"; cp "$SRC/lib/test-hooks.json" "$R/.conveyor/hooks.json"
  # The pack is left untracked, so a case that changes it (tune) leaves main's checkout clean.
  printf 'conveyor/\n.conveyor/\n' > "$R/.gitignore"; git -C "$R" add -A; git -C "$R" commit -qm init || return 1
  # The loop pushes each landing: origin is a bare repo beside main.
  git init -q --bare -b main "$1/origin"; git -C "$R" remote add origin ../origin; git -C "$R" push -q origin main || return 1
  echo 'echo two >> a.txt' > "$STUB/build"
  # $STUB/move ("<line> <subject>"): the next test run sets main's a.txt to that line, so a card's landing conflicts
  # after its review (main moving before a review or landing is caught there, not at the landing).
  echo 'echo x >> "$STUB/tests"; [ ! -e "$STUB/move" ] || { read -r l m < "$STUB/move"; rm "$STUB/move"; echo "$l" > "$R/a.txt"; git -C "$R" commit -qam "$m"; }' > "$STUB/test-cmd"
  printf '%s\n' '{"id":"r-1","question":"billing export rule?","answer":"yes"}' '{"id":"r-2","question":"prism rule?","answer":"no"}' > "$STUB/rulings"
  # The CLIs are the shared stubs (stubs/README.md): a case sets their answers with files in $STUB.
  cp "$SRC/tests/stubs/gh" "$SRC/tests/stubs/claude" "$SRC/tests/stubs/codex" "$SRC/tests/stubs/opencode" "$STUB/" || return 1
  # The project pack: the test pack (lib/test-pack.json, no checks) with its own card rules and hooks
  # (lib/test-card-rules.md, lib/test-hooks.json, above), never this repo's .conveyor/, the stub as its test command (filemode, above), the case's stub's ruling log, the stub models m and x allowed, a live record every
  # 0.2 s, no wait for GitHub to close an issue, no pause before a review with no verdict runs again, a made-up owner,
  # Dana, and no monthly test-speed survey (a `serve` run at 03:00 on the 1st would file one: tests/survey.test.sh turns it on). The ruling
  # log is in the case's stub folder, __STUB__ until setup names it.
  jq '.test.survey = false | .rulings.log = "__STUB__/rulings" | .owner.name = "Dana"
      | .tunables += {live: 0.2, closeWait: 0, reviewPause: 0}' \
    "$SRC/lib/test-pack.json" > "$R/.conveyor/project.json" || return 1
  filemode
  seed
  # The release limit's reason as a loop logs it once, on its first turn with no release (rellimit(), lib/pick.sh,
  # RELLIMITF): a case that reads what pick or the loop prints does not get that line first; releaselimit.test.sh
  # reads the other reasons, which differ from it and so are still logged.
  echo 'the release limit is off: no release has run; pick takes the queue in its order' > "$ST/release-limit.txt" || return 1
  mv "$R/.conveyor/project.json" "$1/project.json.tmpl"
}
# FIXTURE is named once, here: a case that runs a case of its own under another scratch folder (machineend.test.sh
# t_machineleft: T=$d/in) copies this run's fixture, as $T/fixture is none there.
FIXTURE=$T/fixture; fixture "$FIXTURE" || { echo "the engine cases' fixture could not be made in $FIXTURE" >&2; exit 1; }
# A fixture only some cases copy (install.test.sh's code repo, setup.test.sh's sample), made once per run by the first
# case that asks for it, in $FIXTURE.<name> (a link to the folder <make> <folder> filled), and copied by every case
# after it. Some callers already hold "$t.lock", so builders wait on a separate lock until the link is ready.
template() { # <name> <make>
  local t=$FIXTURE.$1 b=$FIXTURE.$1.$BASHPID
  [ ! -e "$t" ] || return 0
  {
    flock 9 || return 1
    [ ! -e "$t" ] || return 0
    rm -rf "$b" || return 1
    if ! "$2" "$b" 9>&- || ! ln -s "${b##*/}" "$t"; then
      rm -rf "$b"
      return 1
    fi
    [ -e "$t" ]
  } 9>"$t.build.lock"
}
# The stage checkpoints (ckpt_after_build, ckpt_after_nogo, ckpt_ready_to_land, ckpt_blocked_kept), templates made by
# the first case that copies one (ckpt): a run with no such case makes none.
. "$SRC/tests/ckpt.sh"
issue() { # <number> <created> <label>...: an open issue as asked() gives it, opened by the owner
  local n=$1 d=$2; shift 2
  jq -cn --argjson n "$n" --arg d "$d" '{number:$n,title:"title \($n)",body:"body of \($n)",milestone:null,createdAt:$d,labels:($ARGS.positional|map({name:.})),authorAssociation:"OWNER"}' --args "$@"
}
landed() { # <issue> [follow-ups json]: the landed line of an earlier card for that issue
  jq -cn --argjson n "$1" --argjson f "${2:-null}" '{card:"c0-\($n)",issue:$n,step:"landed",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"abc",reason:"",product:false}
    + if $f then {leftover:true,followups:$f} else {} end'
}
# <text> as a JSON string, quotes and all, in bash alone: run_case writes a record for each of thousands of cases, and a
# jq for each was one process start more for every case. Backslash and quote first, then each control character as
# \uXXXX (a bash string holds no NUL). Set in <variable>, so no subshell is started either.
jsonstr() { # <variable> <text>
  local js_s=$2 js_c js_h js_re='[[:cntrl:]]' # its own names all js_: a name of the caller's it shadowed could not be set
  js_s=${js_s//\\/\\\\}; js_s=${js_s//\"/\\\"}
  while [[ $js_s =~ $js_re ]]; do js_c=${BASH_REMATCH[0]}; printf -v js_h '\\u%04x' "'$js_c"; js_s=${js_s//"$js_c"/"$js_h"}; done
  printf -v "$1" '"%s"' "$js_s"
}
# A case's record (run_case), with elapsed and optional CPU time in seconds.
caserec() { # <file> <case> <end> <microseconds> [CPU milliseconds]
  local r=fail u=$4 f c cpu=''
  [ "$3" != ok ] || r=ok
  [[ $u =~ ^[0-9]{1,15}$ ]] || u=0
  u=$((10#$u))
  jsonstr f "$1"; jsonstr c "$2"
  if [[ ${5:-} =~ ^[0-9]+$ ]]; then
    printf -v cpu ',"cpu":%d.%03d' $((10#$5 / 1000)) $((10#$5 % 1000))
  fi
  printf '{"file":%s,"case":%s,"result":"%s","sec":%d.%06d%s}\n' "$f" "$c" "$r" $((u / 1000000)) $((u % 1000000)) "$cpu"
}
# Cases run several at a time, the slowest first (one after another the file ran past its 300 s budget; the runner
# starts one for each test slot it gets); each has its own $T/$CASE. A
# case's output, its ok line included, is printed whole under one lock when it ends, so two cases never interleave,
# and a red case hides no later one. The slot the runner took for the case is held by this process, the case and all
# the case starts, on the slot's core (slot_mine): it comes back when the last of them has ended, each however it ends.
# A process the case leaves that closed the slot's descriptor still keeps the slot: a process started before the case
# holds it until the case and all it left have ended (slot_watch), so it does whenever and however this process ends.
# The case runs in a shell of its own, given shared and its own file's variables (not batch tables or other files'), functions (shared
# setup, its own file's helpers and itself) and options down a pipe. That shell is the case's keeper (case_keep): it starts the case, writes its exit status, and then ends every
# process the case left before the case is reported (case_end): a loop a case started in the background
# (`conveyor.sh machine`, `serve`, `run`) and did not stop, its exit trap not run, wrote on for hours to a file of the
# deleted scratch folder, until /tmp was full. On Linux the case's keeper is the child subreaper of all the case
# starts (prctl: the subreaper builtin where it is loaded, else set through python3 and kept by the bash it then
# becomes), so a process left with
# no parent, whatever group or session it made and whatever it took out of its environment, is the keeper's own
# child; a case whose keeper cannot be made that does not start. Elsewhere (macOS) no process can be made that: the
# processes left are those under the keeper, those of the case's process group, and those that are in no group of the
# case's but still carry its mark, name its scratch folder or have a file of the case open (case_far).
# The case's keeper is a process group of its own (set -m, for its start alone), so a signal to the runner's
# group, one that cannot be caught too (KILL), does not end it: it ends the case the same way when
# this worker is gone, as it does when this worker is told to end (the runner passes its own TERM on) and tells that
# group to. A process that outlives the case's keeper (the keeper was killed outright) keeps the slot while it is in
# the keeper's group or carries the case's mark (slot_watch).
run_case() {
  local k='' s w mark='' end t0 z0 sub=() CASE_WORKER=$BASHPID CASE_MARK=CONVEYOR_TEST_CASE_ID=$BASHPID.$RANDOM$RANDOM
  local CASE_RUNFILE=$CASE_RUNFILE
  [ -z "${PFR:-}" ] || CASE_RUNFILE=${PFR_FILES[${PFR_OF[$CASE]}]}
  local CASE_LIMIT=${CASE_LIMITS[$CASE]:-} # its file's `# timeout:` line (the runner), for its keeper (case_keep)
  local CASE_OWN=$CASE_LIMIT # that line's seconds; CASE_LIMIT is them times the run's load factor (CASE_LOAD), rounded up
  [ -z "$CASE_LIMIT" ] || [ "$CASE_LOAD" = 1 ] || CASE_LIMIT=$(loadlimit "$CASE_LIMIT")
  slot_mine
  zyg_up
  exec {w}> >(slot_watch "$CASE_MARK" > /dev/null 2>&1)
  # In a loop's test step, the case is named as running from here until it ends (conveyor.sh testcases()), so the
  # loop's health names a case that hangs while the others go on; once it ends, as done (below).
  [ ! -d "${CONVEYOR_TEST_LOG:-}" ] || { mark=$CONVEYOR_TEST_LOG/cases/$CASE; mkdir -p "${mark%/*}" && : > "$mark"; }
  # With the subreaper builtin loaded (tools/sh-accel/load.sh, which its BASH_ENV loads in the keeper's bash too), the
  # keeper makes itself the subreaper with it (case_keep, CASE_REAP), with no python3 started for each case.
  # python3 starts with SIGPIPE and SIGXFSZ ignored, and what it becomes would start every program of the case so: a
  # `grep | head` whose grep is to end on the closed pipe would write an error and go on. Each is as this worker has
  # it.
  local CASE_REAP=''
  # type, not enable: an enable of a builtin not loaded looks for a file of that name in each BASH_LOADABLES_PATH
  # folder (bash 5.2), each a read the tracer records.
  [ "$(uname -s)" != Linux ] || [ "$(type -t subreaper)" != builtin ] || CASE_REAP=1
  [ "$(uname -s)" != Linux ] || [ -n "$CASE_REAP" ] || sub=(python3 -I -c 'import ctypes, os, signal, sys
if ctypes.CDLL(None).prctl(36, 1): sys.exit(1)  # PR_SET_CHILD_SUBREAPER
ign = int(next(l for l in open("/proc/%s/status" % sys.argv[1]) if l.startswith("SigIgn")).split()[1], 16)
for s in signal.SIGPIPE, signal.SIGXFSZ:
    if not ign >> (s - 1) & 1: signal.signal(s, signal.SIG_DFL)
os.execvp(sys.argv[2], sys.argv[2:])' "$BASHPID")
  # Told to end, it ends the case's keeper, drops the case's running mark (case_stopped) and still prints what the case
  # wrote (the keeper guard's note among it), as at the end below: a case stopped so is not left with no output.
  trap 'trap "" TERM INT HUP; [ -z "$k" ] || { kill -TERM -- "-$k" 2>/dev/null; wait "$k"; }; case_stopped "$mark"
    [ ! -s "$T/$CASE.out" ] || flock "$T/print.lock" cat "$T/$CASE.out"; exit 143' TERM INT HUP
  # Only shared setup functions, this case's own file's helpers and variables, and t_$CASE (not other files' helpers,
  # variables or cases), and unset the runner's batch-sized tables so the data sent to each case does not grow with the batch.
  exec {s}< <(
    set -- "$T/casefns/shared.sh" "$T/casefns/${CASE_FILE_IDX[$CASE]}.sh" "$T/casefns/t/t_$CASE.sh"
    unset CASE_SHARED_FN CASE_KEEP_FN CASE_KEEP_VAR CASE_FILE_IDX CASE_PREV_FNS CASE_PREV_VARS CASEFILES PFR_FILES PFR_CASES PFR_OF CASE_LIMITS ALL SEL FIRST REST RUN
    declare -p; set +o
    cat "$@")
  t0=${EPOCHREALTIME//[!0-9]/}; times > "$T/$CASE.cpu"; zyg_ticks; z0=$ZYG_T
  # 2>/dev/null: the variables that are the shell's own, and read-only, refuse to be set again.
  set -m; ( set +m; echo "$BASHPID" >&"$w"; exec "${sub[@]}" bash -c '. "/dev/fd/$1" 2>/dev/null; eval "exec $1<&-"; case_keep' "$0" "$s" ) > "$T/$CASE.keeper" 2>&1 < /dev/null & k=$!; set +m
  exec {s}<&-
  wait "$k"
  # Its own time in microseconds, its keeper's start to its end, and this worker's children's user and system times
  # (`times`) before and after, its keeper's tree, each process counted as it is waited for, for its
  # file's time and CPU seconds (case_times()). The keeper reaps what the case left on Linux alone, where it is their subreaper.
  # What its calls in the slot's Zygote took, which the Zygote reaps, not the keeper, is a line `zygote <ms>` after them
  # (zyg_ticks, before and after).
  echo $(( ${EPOCHREALTIME//[!0-9]/} - t0 )) > "$T/$CASE.sec"; times >> "$T/$CASE.cpu"
  [ -z "$z0" ] || { zyg_ticks && [ -n "$ZYG_T" ] && echo "zygote $(( (ZYG_T - z0) * 1000 / ZYG_HZ ))" >> "$T/$CASE.cpu"; }
  exec {w}>&-
  # Keep the output and status for pfr_report, but release the scratch space even on failure.
  chmod -R u+w "$T/$CASE" 2>/dev/null
  if ! rm -rf "${T:?}/${CASE:?}"; then
    echo "FAIL [$CASE]: could not remove $T/$CASE" >> "$T/$CASE.out"
    echo 1 > "$T/$CASE.rc"
  fi
  # A case that ended is named in cases/ok, cases/failed and cases/timedout before its running mark goes (case_named).
  [ -z "$mark" ] || case_named "$mark"
  # Its record, which the loop reads before the output's lines (testrun.sh testfails()): {file, case, result, sec, cpu},
  # its file CASE_RUNFILE (in a --per-file-report run, its case file as named, the name of its `== <file>` block:
  # pfr_report()), in a file of its own under results/, so no other worker's output can mix with it or take its case.
  if [ -n "$mark" ]; then
    local CASE_CPU
    case_cpu "$T/$CASE.cpu" || CASE_CPU=''
    mkdir -p "$CONVEYOR_TEST_LOG/results" && caserec "$CASE_RUNFILE" "$CASE" "$end" "$(<"$T/$CASE.sec")" "$CASE_CPU" >"$CONVEYOR_TEST_LOG/results/$CASE"
  fi
  [ -e "$T/$CASE.rc" ] || echo "FAIL [$CASE]: the case's keeper did not start, or was ended before the case was: $(cat "$T/$CASE.keeper" 2>/dev/null)" >> "$T/$CASE.out"
  [ "$(cat "$T/$CASE.rc" 2>/dev/null)" != 0 ] || echo "ok $CASE" >> "$T/$CASE.out"
  # Told to end from here, it prints the output once, here, and then ends as told: the trap above would print it again
  # once this print had ended. Its flock and cat ignore those signals: a file's timeout sends TERM to the file's whole
  # process group (fileeach.sh), and it would stop them with the output part printed or not at all; its
  # --kill-after still ends a print that never gets the lock.
  local stop=
  trap 'stop=1' TERM INT HUP
  # In a --per-file-report run (PFR, the runner) the case's file prints its cases' output once its last case ends
  # (pfr_done()), so a file's output is never split by another file's.
  if [ -n "${PFR:-}" ]; then ( trap '' TERM INT HUP; pfr_done )
  else ( trap '' TERM INT HUP; exec flock "$T/print.lock" cat "$T/$CASE.out" ); fi
  [ -z "$stop" ] || exit 143
}
# The time of each case file <file>... whose every case the run selected (SEL) and timed (run_case: $T/<case>.sec and
# $T/<case>.cpu), one a line, `<file's name><TAB><seconds><TAB><CPU seconds>`: the sums of its cases' own times, as
# they run at once and the run's time is no one file's. For the times the loop records of a test file (README.md, The
# test step; the runner, CONVEYOR_TEST_TIMES).
case_times() { # <case file>...
  local f c x u m n
  for f; do
    u=0; m=0; n=''
    for c in $(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$f"); do
      case " $SEL " in *" $c "*) ;; *) n=''; break ;; esac
      { read -r x < "$T/$c.sec"; } 2>/dev/null && [[ $x =~ ^[0-9]+$ ]] && case_cpu "$T/$c.cpu" || { n=''; break; }
      u=$((u + x)); m=$((m + CASE_CPU)); n=1
    done
    [ -z "$n" ] || printf '%s\t%d.%d\t%d.%d\n' "${f##*/}" $((u / 1000000)) $((u % 1000000 / 100000)) $((m / 1000)) $((m % 1000 / 100))
  done
}
# A case's CPU milliseconds, into CASE_CPU (no subshell: the runner calls it for every case after its last ends): in
# <file>, two outputs of `times` (run_case), the second line of each the children's user and system times
# (`<m>m<s>.<ms>s`, the point the locale's); the second's sum less the first's. A fifth line, `zygote <ms>`, is what the
# case's calls in its slot's Zygote took (run_case), added. Any other line makes the file unread (1).
case_cpu() { # <file>
  local l i=0 w s=0
  [ -r "$1" ] || return 1
  while read -r l; do
    i=$((i + 1))
    if [ $i = 5 ]; then [[ $l =~ ^zygote\ ([0-9]+)$ ]] || return 1; s=$((s + 10#${BASH_REMATCH[1]})); continue; fi
    [ $i = 2 ] || [ $i = 4 ] || continue
    for w in $l; do
      [[ $w =~ ^([0-9]+)m([0-9]+)[.,]([0-9]{3})s$ ]] || return 1
      w=$(( (10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]}) * 1000 + 10#${BASH_REMATCH[3]} ))
      if [ $i = 2 ]; then s=$((s - w)); else s=$((s + w)); fi
    done
  done < "$1"
  { [ $i = 4 ] || [ $i = 5 ]; } && CASE_CPU=$s
}
# The keeper of one case (run_case), in a shell of its own. The case is a process group of its own (what it starts in
# the background stays in it), with the case's mark in its environment. A watcher tells the keeper to end when the
# worker that started it is gone. The watcher waits with no sleep process: a sleep left behind was the keeper's child
# on Linux, so case_end found it, ended it and looked again, some 0.2 s more for every case.
case_keep() {
  local p='' watch timer='' rc guard='' tick
  # Made the case's subreaper in this process (run_case, CASE_REAP); a keeper that cannot be one does not start the case.
  [ -z "${CASE_REAP:-}" ] || { enable subreaper 2>/dev/null && subreaper; } \
    || { echo "the keeper could not be made the case's subreaper: the subreaper builtin is not loaded in its bash or failed" >&2; exit 1; }
  # Told to end, it ends what the case left in its slot's Zygote too (zyg_end), once the case's own processes are
  # gone, so the case starts no call after it.
  trap 'trap "" TERM INT HUP; [ -z "$p" ] || case_end "$p"; zyg_end; case_guardoff; exit 143' TERM INT HUP
  # The watch's, timer's and guard's clock below: `read -t` on a FIFO that only this keeper writes (tick), and only to
  # end its guard (case_guardoff), which waits as a sleep does with no process of its own (#1700). Each once waited on
  # a background sleep and, told to end, ended it in its trap by `kill $(jobs -p); wait`: one, told TERM so, spun at
  # full CPU with no child, and the keeper's wait for it held a case that passed past its file's time limit, until the
  # guard's. Now the watch ends at once (KILL), and leaves nothing for case_end. The keeper makes the FIFO, so neither
  # starts a process a TERM could leave.
  { mkfifo "$T/$CASE.tick" && exec {tick}<> "$T/$CASE.tick" && rm -f "$T/$CASE.tick"; } \
    || { echo "FAIL [$CASE]: its keeper could not make its clock, the FIFO $T/$CASE.tick" >> "$T/$CASE.out"; echo 1 > "$T/$CASE.rc"; exit 0; }
  ( while kill -0 "$CASE_WORKER" 2>/dev/null; do
      read -rt 0.5 -u "$tick" # the gap between looks at the worker, which tells no one when it ends
    done; kill -TERM $$ ) > /dev/null 2>&1 & watch=$!
  # Without the runner's test log: a case that runs a case of its own (run_case: t_machineleft) is one case of the run,
  # and its inner one is not named in the run's records (cases/, conveyor.sh watch()). Without the run's failed mark
  # (CASE_RED) too: a failure its inner case is made to have is not its file's.
  # Each case has a host file folder of its own: a case that wrote its host file into one the cases shared (t_codexbuild:
  # a pool of one slot, testSlotsDir its own) gave every case's loop after it that pool, which held no slot of theirs,
  # and each card's test step waited for that one slot, "1 of 1 in use", for ever (the owner, 2026-11-14).
  # It starts in its own folder, never the runner's, which may be a checkout (gitfence, above), without the keeper's clock.
  set -m; ( set +m; exec {tick}<&-; export "${CASE_MARK?}" XDG_CONFIG_HOME=$T/$CASE/config; unset CONVEYOR_TEST_LOG CASE_RED PFR
    { mkdir -p "$T/$CASE" && cd "$T/$CASE"; } || { echo "FAIL [$CASE]: the case's folder $T/$CASE could not be made" >&2; exit 1; }
    "t_$CASE" ) > "$T/$CASE.out" 2>&1 & p=$!; set +m
  # Its limit (CASE_LIMIT: its file's `# timeout:` line, run_case): past it, the case's group is told to end and
  # killed 3 s later, and the case fails as timed out ($T/$CASE.late), its exit 124. The others go on.
  [ -z "${CASE_LIMIT:-}" ] || { ( trap 'exit 0' TERM
      read -rt "$CASE_LIMIT" -u "$tick" # the case's time limit
      : > "$T/$CASE.late"; kill -TERM -- "-$p" 2>/dev/null
      read -rt 3 -u "$tick"; kill -KILL -- "-$p" 2>/dev/null ) > /dev/null 2>&1 & timer=$!; } # the grace after TERM
  wait "$p"; rc=$?
  # KILL, not TERM: the timer is a subshell of this keeper, which traps TERM, and a TERM that came before the timer had
  # set its own trap was lost (the case ended at once, or the timer was slow to start on a busy core); the timer then
  # ran to the case's limit, the same as its file's, and the file was stopped with this passed case unprinted. The
  # timer has no child, and what it writes past the limit (late) means nothing once the case has ended.
  [ -z "$timer" ] || { kill -KILL "$timer" 2>/dev/null; wait "$timer" 2>/dev/null; }
  local own="its file's # timeout: line"; [ "$CASE_LIMIT" = "$CASE_OWN" ] || own+=", $CASE_OWN s, times the load factor $CASE_LOAD"
  [ ! -e "$T/$CASE.late" ] || { rc=124; echo "FAIL [$CASE]: timed out after $CASE_LIMIT s ($own); the case and its process group were stopped" >> "$T/$CASE.out"; }
  echo "$rc" > "$T/$CASE.rc"
  # A failed case's mark for the run of files (CASE_RED), made now: the cleanup below can take seconds.
  [ "$rc" = 0 ] || [ -z "${CASE_RED:-}" ] || : 2> /dev/null > "$CASE_RED"
  # Its own end has the same limit from here (#1671): a subshell of this keeper that did not end (one at 90% CPU that
  # ignored TERM, with no child, in case_end) held a passed case's run for 17 minutes. A guard past the limit and its
  # 3 s grace says so in the case's output, stops this keeper, kills every child of it (wait_end) and the case's
  # group, and kills the keeper: the case keeps the status it wrote, and the run goes on. The guard is no process the
  # case left (case_kids). It ignores TERM: the runner, told to end, tells this keeper's whole group to
  # (run_case), and waits for this keeper, which may be the one that does not end. Only this keeper ends it, with a
  # line on the keeper's clock (tick, above; case_guardoff), and once it acts it reads no more, so it never leaves this
  # keeper stopped. A keeper gone before then (its parent is no longer this one) is not looked for: its pid may be
  # another process's. It has no sleep and runs no `wait` (#1700): this keeper's `wait "$guard"` never hangs.
  [ -z "${CASE_LIMIT:-}" ] || { ( trap '' TERM
      ! read -rt $((CASE_LIMIT + 3)) -u "$tick" || exit 0 # the keeper's time to end; a line: it ended in time
      local g=$BASHPID k
      [ "$(ps -o ppid= -p "$g" | tr -d ' ')" = $$ ] || exit 0
      echo "note [$CASE]: the case's keeper had not ended $((CASE_LIMIT + 3)) s after the case ended (its time limit and 3 s); it and its subshells were killed" >> "$T/$CASE.out"
      kill -STOP $$; for k in $(case_kids "$g"); do wait_end "$k"; done
      kill -KILL -- "-$p" 2>/dev/null; kill -KILL $$ ) > /dev/null 2>&1 & guard=$!; }
  kill -KILL "$watch" 2>/dev/null; wait "$watch" 2>/dev/null; watch='' # KILL, as the timer's above: a TERM to it can be lost
  # What the case left in its slot's Zygote is ended first (zyg_end), as case_end ends the rest.
  zyg_end
  # Nothing left (case_none): no look for what the case left, and the slot's watcher is told so on its pipe (w,
  # run_case), so it ends with no look either (slot_watch). A watcher already gone does not end this keeper (PIPE).
  if case_none; then trap '' PIPE; { echo "$SLOT_NONE_LEFT" >&"$w"; } 2>/dev/null; else case_end "$p"; fi
  case_guardoff
  exit 0
}
# The end of the keeper's guard (case_keep), at the keeper's own end or as it is told to end: a line on the keeper's
# clock (tick) ends the guard's read, and the keeper waits for the guard. The watch, the only other reader of that clock
# by then (the timer ended before the guard began), is ended first where it may still run (the keeper told to end just
# after the guard began). Bug (#3229): the keeper ended the guard with USR1, and one that came after the guard's last
# look for traps but before its read began was not acted on until that read timed out: the keeper, its case's slot and
# its file waited the case's time limit and 3 s more after the case had passed, and a file was stopped at its own limit
# with no case failed. A line written before the read begins waits in the FIFO for it.
case_guardoff() {
  [ -n "${guard:-}" ] || return 0
  [ -z "${watch:-}" ] || { kill -KILL "$watch"; wait "$watch"; } 2>/dev/null
  { echo >&"$tick"; wait "$guard"; } 2>/dev/null
}
# True when the case left no process, read in this keeper with no process started: on Linux the keeper is the
# subreaper of all the case started (run_case), so a process the case left is a child of the keeper or under one,
# and a keeper whose children (/proc/<pid>/task/<pid>/children) are none but its guard (case_keep) and zombies has
# nothing left to end. False where that file cannot be read (macOS; a kernel without it): case_end looks.
case_none() {
  local k s kids='' fd
  # Opened first: a file that cannot be opened is no empty list. It ends with no newline, so read returns 1 at its end.
  { exec {fd}< "/proc/$$/task/$$/children"; } 2>/dev/null || return 1
  read -r kids <&"$fd" || :; exec {fd}<&-
  for k in $kids; do
    [ "$k" != "${guard:-}" ] || continue
    { read -r s < "/proc/$k/stat"; } 2>/dev/null || continue # gone since the list was read
    s=${s##*) }; [ "${s%% *}" = Z ] || return 1
  done
}
below() { local k; echo "$1"; for k in $(pgrep -P "$1"); do below "$k"; done; } # <pid>: it and every process under it
# case_kids <the asking $( )'s own BASHPID>: the keeper's children that still run, but that one and the keeper's guard
# (case_keep), which is the keeper's own, not the case's.
case_kids() { ps -axo pid=,ppid=,stat= | awk -v p=$$ -v me="$1" -v g="${guard:-}" '$2 == p && $1 != me && $1 != g && $3 !~ /^Z/ { print $1 }'; }
# The processes that are the case's by what they carry, wherever they are (no parent, a session of their own): those
# with the case's mark in their environment (every program the case started and every one those started, where they
# kept it), those whose environment or command names the case's scratch folder (a program started after the case's
# setup has it in its PATH, a loop in its CONVEYOR_MAIN: one that took the mark out still has those), and those whose
# working folder is in it (one started there with an empty environment). A loop left by a case is one of them
# whatever it changed: it finds the case's checkout by one of the three. The rows are matched in this shell: a
# search started for the mark or the folder would carry it itself.
# One with an empty environment, started outside the scratch folder (a daemon with an environment of its own:
# Python's subprocess with env={}), carries none of the three. It is found by a file it has open: one in the scratch
# folder, or the case's output file ($T/$CASE.out), which is the error output of every program the case starts and
# of each one those start that did not point its own elsewhere. Only what a process holds of the case makes it the
# case's: one that merely began while the case ran, with no parent and no environment, may be anyone's, and is left.
# So one that kept none of these (no mark, no folder, every descriptor closed or pointed elsewhere) is not found.
case_far() {
  local pid a d=$T/$CASE r
  r=$(cd "$T" 2>/dev/null && pwd -P)/$CASE || r=$d
  while read -r pid a; do
    [[ " $a " != *" $CASE_MARK "* && $a != *"$d/"* && $a != *"$r/"* ]] || echo "$pid"
  done < <(ps axeww -o pid=,args=)
  while read -r a; do
    case $a in p*) pid=${a#p} ;; n"$r"|n"$r"/*|n"$r.out") echo "$pid" ;; esac
  done < <(lsof -a -u "$UID" -Fpn 2>/dev/null)
}
# case_left <the case's process group>, asked in a $( ) of the keeper's own: every process the case left. Those under
# the keeper, which on Linux is all of them (the keeper is their subreaper); those of the case's group; and, where
# the keeper is no subreaper, those found by what they carry (case_far).
case_left() {
  local me=$BASHPID k
  { for k in $(case_kids "$me"); do below "$k"; done; pgrep -g "$1"
    [ "$(uname -s)" = Linux ] || case_far; } | sort -u
}
# case_end <the case's process group>: ends every process the case left: TERM, then KILL for those still there 3 s
# later by the clock. Counted in looks (30 of 0.1 s), the wait was each look's time too, a `ps` of the machine and a
# `pgrep` a process: 11 to 24 s on a busy machine for a process that ignores TERM (slots.test.sh t_slotcaseterm).
# Each child of the keeper is then stopped before the processes under it are listed and killed (wait_end), so
# it starts none unseen, again until the keeper has none: one left with no parent as its parent was killed is the
# keeper's child by then.
case_end() {
  local k left end=$(( ${EPOCHREALTIME//[!0-9]/} + 3000000 ))
  left=$(case_left "$1"); [ -n "$left" ] || return 0
  kill -TERM $left 2>/dev/null
  while [ -n "$(case_left "$1")" ] && [ "${EPOCHREALTIME//[!0-9]/}" -lt "$end" ]; do
    command sleep 0.1
  done
  # lint-traps: case_kids leaves out this subshell, a child of the keeper while it lists them
  while left=$(case_kids "$BASHPID"); [ -n "$left" ]; do for k in $left; do wait_end "$k"; done; done
  kill -KILL -- "-$1" $(case_left "$1") 2>/dev/null || :
}
# Shared setup function names, snapshotted before the runner and case files load.
declare -gA CASE_SHARED_FN=() CASE_KEEP_FN=() CASE_KEEP_VAR=() CASE_FILE_IDX=()
CASE_PREV_FNS=()
CASE_PREV_VARS=()
while read -r _ _ _cf_fn; do CASE_SHARED_FN[$_cf_fn]=1; done < <(declare -F)
unset _cf_fn
# Runner-only helpers (not in CASE_SHARED_FN, so cases do not receive them).
case_fns_begin() {
  local _cf_fn
  mkdir -p "$T/casefns/t" || return 1
  declare -F > "$T/casefns/.f" || return 1
  while read -r _ _ _cf_fn; do CASE_KEEP_FN[$_cf_fn]=1; done < "$T/casefns/.f"
  compgen -v > "$T/casefns/.v" || return 1
  while read -r _cf_fn; do CASE_KEEP_VAR[$_cf_fn]=1; done < "$T/casefns/.v"
  # Write shared functions once so run_case() streams a file instead of running compgen/awk/declare -f per case.
  declare -f "${!CASE_SHARED_FN[@]}" > "$T/casefns/shared.sh"
}
case_fns_clear() {
  [ ${#CASE_PREV_FNS[@]} = 0 ] || unset -f "${CASE_PREV_FNS[@]}"
  [ ${#CASE_PREV_VARS[@]} = 0 ] || unset -v "${CASE_PREV_VARS[@]}"
  CASE_PREV_FNS=(); CASE_PREV_VARS=()
}
case_fns_load() { # <idx> <case file>
  local _cf_idx=$1 _cf_file=$2 _cf_fn _cf_h=() _cf_v=()
  # Clear the previous file's functions and variables so the data sent to each case does not grow with the batch, a
  # helper sourced by two files (even with a declare -F or unset-variable guard) is recorded for both, and two files
  # defining one name differently stay separate.
  case_fns_clear
  # shellcheck disable=SC1090 # case files are chosen at run time (CASEFILES); each is linted on its own
  . "$_cf_file"
  declare -F > "$T/casefns/.f" || return 1
  while read -r _ _ _cf_fn; do
    [[ -n ${CASE_KEEP_FN[$_cf_fn]+x} ]] && continue
    CASE_PREV_FNS+=("$_cf_fn")
    if [[ $_cf_fn =~ ^t_[a-z0-9]+$ ]]; then
      CASE_FILE_IDX[${_cf_fn#t_}]=$_cf_idx
      declare -f "$_cf_fn" > "$T/casefns/t/$_cf_fn.sh" || return 1
    else _cf_h+=("$_cf_fn"); fi
  done < "$T/casefns/.f"
  if [ ${#_cf_h[@]} -gt 0 ]; then declare -f "${_cf_h[@]}" > "$T/casefns/$_cf_idx.sh"
  else : > "$T/casefns/$_cf_idx.sh"; fi
  compgen -v > "$T/casefns/.v" || return 1
  while read -r _cf_fn; do
    [[ -n ${CASE_KEEP_VAR[$_cf_fn]+x} || $_cf_fn == _cf_* || $_cf_fn == BASH_REMATCH ]] && continue
    CASE_PREV_VARS+=("$_cf_fn")
    _cf_v+=("$_cf_fn")
  done < "$T/casefns/.v"
  [ ${#_cf_v[@]} = 0 ] || declare -p "${_cf_v[@]}" >> "$T/casefns/$_cf_idx.sh" || return 1
}
