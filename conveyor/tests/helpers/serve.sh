# SPDX-License-Identifier: Apache-2.0
# Case helpers from serve.test.sh that other case files use too: each file that uses one sources this file.

# The end of the loops a case started, waited for: [pid] (a loop the case started in the background) is ended with a
# TERM, as an owner ends one, then the case waits until that process is gone and the loop's run lock is free. The
# loop's cards and its push hold that lock too (fd 8: run(), lib/run.sh) and end on their own a while after the loop's
# own process: a loop started before then is refused ("a loop is already running here"). With no pid (the case's
# loops ran in the foreground), only the lock is waited for. Called before a case starts its next loop, and at its end.
loopend() { # [pid]
  [ -z "${1:-}" ] || { kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
  wait_until "${1:+! kill -0 $1 2>/dev/null && }flock -n '$ST/cards.jsonl.run' true" \
    || fail "the loop's process${1:+ ($1)}, or a card or push of it, still runs and holds the loop's run lock"
}

# serveeng <engine folder> <commands>: the commands (shell text), in a shell of their own that has loaded that engine as
# `serve` loads it (conveyor.sh's start, then codeload(), lib/card.sh), for the case's main checkout and cards folder.
# The case calls the loop's own functions there, run() among them, with no loop process to wait on. The shell's
# output is its own; when a case's KILL ends it (t_serve), the case's shell does not report it ("Killed").
serveeng() {
  { ( exec 2>&3 3>&-; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; set -o pipefail
      # Not a loop's: the t_ functions, half the shell's, each read twice by a code switch (codediff(), lib/codediff.sh).
      mapfile -t fs < <(compgen -A function t_); unset -f "${fs[@]}"
      eval "$(sed -n '/^envof() {/,/^}/p' "$1/conveyor.sh")"; envof < <(env -0)
      eval "$(sed -n '/^codeload() {/,/^}/p' "$SRC/lib/card.sh")"
      # shellcheck disable=SC2034 # LOGFD is read by the engine code codeload() loads (its log lines go to it)
      exec {LOGFD}>&2; git() { command git "$@" 8>&-; }
      # records.sh declares the answers it keeps with no -g: loaded in a function, they were its locals, gone after it.
      # shellcheck disable=SC2034 # ASKED_K and ASKED_V are read by records.sh, loaded by codeload()
      codeload "$1" && declare -gA ASKED_K=() ASKED_V=() && p_path && p_tools && names || exit 1
      eval "$2" ); } 3>&2 2>/dev/null
}
# In serveeng(): the jobs a loop starts beside its cards at a turn (the whole test on main, the idle mutation checks, a
# red release run's fix cards, Merge PR idle) do nothing. None is under test, and each would outlive the shell.
nojobs() { maintest() { :; }; mutnext() { :; }; relfixes() { :; }; idlemerge() { :; }; }
# Turns with a fixed issue fixture need neither a reader nor its wakes.
stubissues() {
  issuesstart() { :; }
  issuesaved() { issues=$(<"$STUB/issues.json") && [ -n "$issues" ]; }
}
# stubland <n> [file], in serveeng(): card c<n> of issue <n> lands with no card run, as land() (lib/claim.sh) leaves it:
# a commit on main adding the line <n> to the file (f<n>), and picked, review (GO) and landed lines (dashboard stage 5).
# For the cases of a push, not of the card (whole cards land #7 in t_serve and the three cards of t_heldpush).
stubland() { echo "$1" >> "$R/${2:-f$1}" && git -C "$R" add "${2:-f$1}" && git -C "$R" commit -qm "$1" \
  && record "c$1" "$1" picked ok && record "c$1" "$1" review GO && record "c$1" "$1" landed ok "$(jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{sha: $s, product: false}')"; }
# The program a restart starts in serveeng() with BASH set to it (run()'s exec "$BASH" <the new conveyor.sh> serve): it
# writes the arguments it was given to $STUB/newloop.args, in place of a new loop.
newloop() { printf '#!/bin/sh\necho "$*" > "%s/newloop.args"\n' "$STUB" > "$STUB/newloop" && chmod +x "$STUB/newloop"; }

# In serveeng(): run()'s push variables as a new loop sets them (a retry time of 600 s), and push() a stub that adds
# "<card> <issue> <its own pid>" to $STUB/pushcalls in place of a push. turn: one turn's push decision (pushturn(),
# lib/push.sh); a push it starts has ended by the next turn, as run() sees at a turn's top.
# shellcheck disable=SC2034 # nopack, new, tried, triedat and PUSH_RETRY are read by pushturn(), from the sourced lib/push.sh
pushstub() { nopack='' new='' pusher='' tried='' triedat=0 PUSH_RETRY=600; : > "$STUB/pushcalls"; push() { echo "$* $BASHPID" >> "$STUB/pushcalls"; }; }
turn() { pushturn; [ -z "$pusher" ] || wait "$pusher"; pusher=''; }
