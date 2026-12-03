# SPDX-License-Identifier: Apache-2.0
# Case helpers from heals.test.sh that other case files use too: each file that uses one sources this file.

# An open issue <n> of area:engine with <title> and <body>, as gh lists it.
hissue() { # <n> <title> <body> [<label>...]
  jq -cn --argjson n "$1" --arg t "$2" --arg b "$3" '{number: $n, title: $t, body: $b, state: "OPEN", milestone: null, createdAt: "2026-01-01",
    labels: ($ARGS.positional | map({name: .})), authorAssociation: "OWNER"}' --args "${@:4}"
}
# A review follow-up's issue, as followups() files one: its body's "Follow-up depth: 1".
fubody() { printf 'Follow-up to #3 (Conveyor card c20261101T000000-main-3). The last review of that card said NO-GO.\n\nFinding: %s\nWhere: a.txt:1\nFollow-up depth: 1' "$1"; }
heals() { jq -rc "$1" "$ST/selfheals.jsonl" 2>/dev/null; } # <jq filter>: of each line of the self-heals list
# In the engine shell (an fx_in command): jq, given arguments that hold <text> or any further <text>, prints its answer,
# closes its output and runs on until <condition> holds (wait_until), as a jq a loaded machine has not yet ended. A
# process substitution in a block that holds the list's lock keeps its fd 9, so such a jq holds the lock past the block.
jqlinger() { # <text> <condition> [<text>...]
  local m t
  m="\$* == *$(printf %q "$1")*"
  for t in "${@:3}"; do m+=" || \$* == *$(printf %q "$t")*"; done
  eval "jq() { if [[ $m ]]; then command jq \"\$@\"; local r=\$?; exec >&-; wait_until $(printf %q "$2"); return \$r; fi; command jq \"\$@\"; }"
}
