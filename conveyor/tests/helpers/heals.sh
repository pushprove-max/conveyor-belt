# SPDX-License-Identifier: Apache-2.0

# Give both the sort on main and the review worktree a real guard at a.txt:1.
hguard() {
  echo 'if busy; then exit 1; fi' > "$R/a.txt" && git -C "$R" commit -qm guard -- a.txt || fail "could not set up the guard"
}
# Case helpers from heals.test.sh that other case files use too: each file that uses one sources this file.

kturn() { fx_in 'declare -A shuts=() mine=() took=(); cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= guard= waits= issues= ctl=$(ctl)
    # With no saved issues, turnask calls turnsay before we can wait for upkeep.
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= runcards= bhold=
    turnask; result=$?
    wait "$keeper" && exit "$result"'
  [ "$RC" = 0 ] || fail "upkeep turn failed (rc $RC): $(cat "$T/$CASE/run.out")"
}

# An open issue <n> of area:engine with <title> and <body>, as gh lists it.
hissue() { # <n> <title> <body> [<label>...]
  jq -cn --argjson n "$1" --arg t "$2" --arg b "$3" '{number: $n, title: $t, body: $b, state: "OPEN", milestone: null, createdAt: "2026-01-01",
    labels: ($ARGS.positional | map({name: .})), authorAssociation: "OWNER"}' --args "${@:4}"
}
# A review follow-up's issue, as followups() files one: its body's "Follow-up depth: 1".
fubody() { printf 'Follow-up to #3 (Conveyor card c20261101T000000-main-3). The last review of that card said NO-GO.\n\nFinding: %s\nWhere: a.txt:1\nFollow-up depth: 1' "$1"; }
heals() { jq -rc "$1" "$ST/selfheals.jsonl" 2>/dev/null; } # <jq filter>: of each line of the self-heals list
# In the engine shell (an fx_in command): jq, given arguments that hold <text>, prints its answer,
# closes its output and runs on until <condition> holds (wait_until), as a jq a loaded machine has not yet ended. A
# process substitution in a block that holds the list's lock keeps its fd 9, so such a jq holds the lock past the block.
jqlinger() { # <text> <condition>
  local m
  m="\$* == *$(printf %q "$1")*"
  eval "jq() { if [[ $m ]]; then command jq \"\$@\"; local r=\$?; exec >&-; wait_until $(printf %q "$2"); return \$r; fi; command jq \"\$@\"; }"
}
# sbsetup <control rules...>: a fresh main with no issue, the rules set, and card c0-1 landed. The batch cards are
# cards with no GitHub issue (followupissues off), so they are read from the Tests page's record.
sbsetup() {
  setup '[]'; landed 1 >> "$ST/cards.jsonl"
  loop control rules followupissues=off "$@" >/dev/null || fail "control rules did not take followupissues=off $*"
}
