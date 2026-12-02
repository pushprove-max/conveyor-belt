#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: which approval lines are yeses to a visible change after a stop for lint policy alone (visyes(),
# conveyor/lib/lint.sh), and the visible-change gate before the build and after the review that reads them (visplan(),
# visgate(), conveyor/lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs (review of #1853, F1 and F4): the gate capped the kept count (visibleyes) only by how many approval lines the
# issue has now, so a lint approval line took the place of a removed visible one; and a body kept with a policy hash
# but no visibleyes (by settle()'s fast-merge stop, or by an earlier engine) counted every line, the lint approval too.
# visyes() counts the kept body's visible lines that are still first in the issue, word for word, and a policy body
# with no count counts only the lines it held. A stop that asked the yes to a visible change (visible) counts them all.
t_visyes() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'v="Visible change approved: Dana 2026-01-01 (yes)" l="Visible change approved: Dana 2026-01-03 (lint)"
    now() { jq -cn --arg b "$1" "{number: 7, body: \$b}"; }
    try() { # <name> <kept body> <its path: k.body when empty, none for no path> <issue body>
      local p=${3:-$STUB/k.body}; [ "$p" != none ] || p=""
      printf "%s\n" "$2" > "$STUB/k.body"; r=$(visyes "$p" "$(now "$4")") && echo "$1: [$r]" || echo "$1: refused"; }
    try "swapped (F1)" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "" "$(printf "body of 7\nKeep a.txt short.\n%s" "$l")"
    try "kept, lint line added" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "" "$(printf "body of 7\n%s  \n%s" "$v" "$l")"
    try "first of two edited" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v + \"\n\" + \$v), policy: \"abc {}\", visibleyes: 2}")" "" "$(printf "body of 7\n%s, if red\n%s" "$v" "$v")"
    try "legacy policy body (F3, F4)" "{\"body\": \"body of 7\", \"policy\": \"abc {}\"}" "" "$(printf "body of 7\n%s" "$l")"
    try "legacy policy body, its line kept" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\"}")" "" "$(printf "body of 7\n%s\n%s" "$v" "$l")"
    try "visible stop" "{\"body\": \"body of 7\", \"policy\": \"abc {}\", \"visible\": true}" "" "$(printf "body of 7\n%s" "$l")"
    try "no policy" "{\"body\": \"body of 7\"}" "" "$(printf "body of 7\n%s" "$l")"
    try "no body" "" "$STUB/none.body" "$(printf "body of 7\n%s" "$l")"
    try "no path" "" none "$(printf "body of 7\n%s" "$l")"
    try "no json" "{" "" "$(printf "body of 7\n%s" "$l")"
    try "string count" "{\"body\": \"\", \"policy\": \"abc {}\", \"visibleyes\": \"0\"}" "" "body of 7"
    try "visible false" "{\"body\": \"\", \"policy\": \"abc {}\", \"visible\": false}" "" "body of 7"
    try "visible and a count" "{\"body\": \"\", \"policy\": \"abc {}\", \"visible\": true, \"visibleyes\": 0}" "" "body of 7"
    try "lines not a list" "{\"body\": \"\", \"visiblelines\": \"x\"}" "" "body of 7"
    try "lines and a count" "{\"body\": \"\", \"policy\": \"abc {}\", \"visiblelines\": [], \"visibleyes\": 0}" "" "body of 7"
    # Bug (review of this card, E1): a stop for a visible change after the lint yes kept no list, so the retry after
    # counted the lint line. Its list (visstopbody()) leaves the lint line out and counts a line added after the stop.
    vs=$(jq -cn --arg l "$l" "{body: (\"body of 7\n\" + \$l), visiblelines: [], visible: true}")
    try "visible stop after a lint yes (E1)" "$vs" "" "$(printf "body of 7\n%s" "$l")"
    try "visible stop, a yes added" "$vs" "" "$(printf "body of 7\n%s\n%s" "$l" "$v")"
    # Bug (review of this card, E2): the lint line with its note edited counted as a new line; it takes the place of
    # the lint line it was, so only the yes added beside it counts.
    try "visible stop, lint note edited, a yes added (E2)" "$vs" "" "$(printf "body of 7\n%s, if red\n%s" "$l" "$v")"
    # A lint stop after that: its list holds the visible lines on either side of the lint line; one removed and a new
    # lint line added is one yes, not two (a count of the first lines would take the lint line in the middle).
    try "lint stop, lines apart" "$(jq -cn --arg l "$l" --arg v "$v" "{body: \"\", policy: \"abc {}\", visiblelines: [\$v, \$v + \" again\"]}")" "" "$(printf "body of 7\n%s\n%s\n%s" "$v" "$l" "$l 2")"
    # A Test-step block after the lint yes keeps the visible count of the issue then (keepbody()): bug: a legacy body
    # kept on with no count made the lint line in it a visible yes at the retry after.
    n=7 c=c9 fromk=$STUB; for from in old mark; do
      jq -cn --arg f $from "{body: \"body of 7\", policy: \"abc {}\"} + (if \$f == \"mark\" then {visible: true} else {} end)" > "$STUB/$from.body"
      keepbody "$STUB/k$from" "$(now "$(printf "body of 7\n%s" "$l")")"; echo "keepbody $from: $(jq -c "del(.body)" "$STUB/k$from.body")"; done
    # The visible stop with no policy hash (Lint check off) keeps its list and mark too: none kept counted every line.
    from=lines; printf "%s\n" "$vs" > "$STUB/lines.body"; keepbody "$STUB/klines" "$(now "$(printf "body of 7\n%s" "$l")")"; echo "keepbody lines: $(jq -c "del(.body)" "$STUB/klines.body")"'
  local want; want=$(printf '%s\n' 'swapped (F1): [0]' 'kept, lint line added: [1]' 'first of two edited: [0]' 'legacy policy body (F3, F4): [0]' \
    'legacy policy body, its line kept: [1]' 'visible stop: []' 'no policy: []' 'no body: []' 'no path: []' 'no json: []' \
    'string count: refused' 'visible false: refused' 'visible and a count: refused' 'lines not a list: refused' 'lines and a count: refused' \
    'visible stop after a lint yes (E1): [0]' 'visible stop, a yes added: [1]' 'visible stop, lint note edited, a yes added (E2): [1]' 'lint stop, lines apart: [1]' \
    'keepbody old: {"policy":"abc {}","policyyes":0,"visiblelines":[]}' 'keepbody mark: {"policy":"abc {}","policyyes":0,"visible":true}' \
    'keepbody lines: {"visiblelines":[],"visible":true}')
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "visyes() on each kept body and issue gave, exit $RC:"$'\n'"$(cat "$T/$CASE/run.out")"$'\n'"not:"$'\n'"$want"
}
# Bugs (review of #1853, F2 and F5; F1 and F4 through the gate): the owner approved card c6's stop for lint policy
# alone, then added a section naming a Pay button and approved nothing more. visplan() took the lint approval for a
# yes to that section and held the card to it, and on a review saying `matches` visgate() let the change under web/
# land. It is not held, and it stops for the yes. So does a visible change after F1's swapped line and after a kept
# body with no count; a yes after a stop for a visible change still lands it.
t_visyesgate() {
  setup '[]'
  fx_wt 'mkdir -p web; echo pay > web/pay.ts' .lintrc old
  mkdir -p "$ST/kept/c6" && echo patch > "$ST/kept/c6/c6.patch" || fail "c6's kept patch"
  jq -cn '{card: "c6", issue: 7, step: "blocked", time: "2026-01-02T00:00:00Z", result: "blocked", reason: "lint policy: needs Dana'"'"'s yes: it changes lint policy: .lintrc", kept: "kept/c6"}' > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'v="Visible change approved: Dana 2026-01-01 (yes)" l="Visible change approved: Dana 2026-01-03 (lint)" sect=$'"'"'\n## What customers or staff will see\nGuests see a new Pay button.\n'"'"'
    gate() { # <name> <kept body> <issue body> <review answer>
      printf "%s\n" "$2" > "$ST/kept/c6/c6.body"
      local c=c9 n=7 br="" wt=$FXWT vrule=on seen=none sect="" nyes=0 heldto="" vmode="" ybase yfile="" inh="" ph="" pf="" vis=$4 vy vl from fromk err yesfrom="" more old
      issue=$(jq -cn --arg b "$3" "{number: 7, body: \$b, labels: []}"); visplan
      from=c6 fromk=$ST/kept/c6; vl=$(vislines "$(lintkept)" "$issue"); vy=$(visyes "$(lintkept)" "$issue"); visgate; echo "$1: held [$heldto] vy [$vy] gate $?"
    }
    gate "section after a lint yes (F2, F5)" "{\"body\": \"body of 7\", \"policy\": \"abc {}\", \"visibleyes\": 0}" "$(printf "body of 7%s\n%s" "$sect" "$l")" matches
    gate "section approved before the lint stop" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "$(printf "body of 7%s\n%s\n%s" "$sect" "$v" "$l")" matches
    # Bug it catches (a self-heals finding): a card held to the approved section that stops (its review says the
    # change differs) saved the count of every approval line (2, the lint line too) in .approvals, not its visible
    # yeses (1), so a visible yes added after the stop did not rise above it. Each case starts with no saved count, so
    # each reads its own write, not the case before it.
    rm -f "$FXWT.approvals"; gate "section approved before the lint stop, differs" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "$(printf "body of 7%s\n%s\n%s" "$sect" "$v" "$l")" "differs: guests see a Refund button"
    echo "held count: $(cat "$FXWT.approvals" 2>/dev/null || echo none)"
    rm -f "$FXWT.approvals"; gate "section approved before the lint stop, no answer" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "$(printf "body of 7%s\n%s\n%s" "$sect" "$v" "$l")" "yes: guests see a new Pay button"
    echo "held count: $(cat "$FXWT.approvals" 2>/dev/null || echo none)"
    gate "swapped line (F1)" "$(jq -cn --arg v "$v" "{body: (\"body of 7\n\" + \$v), policy: \"abc {}\", visibleyes: 1}")" "$(printf "body of 7\nKeep a.txt short.\n%s" "$l")" "yes: guests see a new Pay button"
    gate "legacy policy body (F3, F4)" "{\"body\": \"body of 7\", \"policy\": \"abc {}\"}" "$(printf "body of 7\n%s" "$l")" "yes: guests see a new Pay button"
    gate "yes after a visible stop" "{\"body\": \"body of 7\", \"policy\": \"abc {}\", \"visible\": true}" "$(printf "body of 7\n%s" "$v")" "yes: guests see a new Pay button"
    # Bug (review of this card, E1): the rebuild after the lint yes dropped the policy edit and stopped for its visible
    # change, and that stop kept a body with no visible yeses; the retry after, with no new approval line, took the
    # lint line for a yes to the section and a review saying `matches` landed it. The stop'"'"'s own body is what the
    # retry resumes, so each retry below reads the body the one before it wrote.
    i="$(printf "body of 7%s\n%s" "$sect" "$l")"
    gate "rebuild with no policy edit (E1)" "{\"body\": \"body of 7\", \"policy\": \"abc {}\", \"visibleyes\": 0}" "$i" "yes: guests see a new Pay button"
    gate "its retry, no new yes (E1)" "$(cat "$FXWT.body")" "$i" matches
    gate "its retry, a yes added" "$(cat "$FXWT.body")" "$(printf "%s\n%s" "$i" "$v")" matches
    # Bugs (review of this card, E2 and E3), on a section saying nothing visible changes: the visible stop after the
    # lint yes kept the count of every approval line (1, the lint line) in .approvals, so the yes added after it (a
    # visible count of 1) never rose above it and the card stopped again; and editing only the note of the lint line
    # made the edited line a new visible yes. Each stop'"'"'s count goes where the next card reads it (yesbase()).
    i="$(printf "body of 7\n## What customers or staff will see\nNothing visible changes.\n\n%s" "$l")"
    gate "nothing visible, rebuild (E3)" "{\"body\": \"body of 7\", \"policy\": \"abc {}\", \"visibleyes\": 0}" "$i" "yes: guests see a new Pay button"
    cp "$FXWT.approvals" "$ST/kept/c6/c6.approvals"; echo "kept count: $(cat "$FXWT.approvals")"
    gate "its retry, lint note edited (E2)" "$(cat "$FXWT.body")" "$i, if red" "yes: guests see a new Pay button"; cp "$FXWT.approvals" "$ST/kept/c6/c6.approvals"
    gate "its retry, a yes added (E3)" "$(cat "$FXWT.body")" "$(printf "%s, if red\n%s" "$i" "$v")" "yes: guests see a new Pay button"'
  local want; want=$(printf '%s\n' 'section after a lint yes (F2, F5): held [] vy [0] gate 1' 'section approved before the lint stop: held [1] vy [1] gate 0' \
    'section approved before the lint stop, differs: held [1] vy [1] gate 1' 'held count: 1' \
    'section approved before the lint stop, no answer: held [1] vy [1] gate 1' 'held count: 1' 'swapped line (F1): held [] vy [0] gate 1' 'legacy policy body (F3, F4): held [] vy [0] gate 1' 'yes after a visible stop: held [] vy [] gate 0' \
    'rebuild with no policy edit (E1): held [] vy [0] gate 1' 'its retry, no new yes (E1): held [] vy [0] gate 1' 'its retry, a yes added: held [1] vy [1] gate 0' \
    'nothing visible, rebuild (E3): held [] vy [0] gate 1' 'kept count: 0' 'its retry, lint note edited (E2): held [] vy [0] gate 1' 'its retry, a yes added (E3): held [] vy [1] gate 0')
  [ "$RC" = 0 ] && [ "$(grep -v '^conveyor: ' "$T/$CASE/run.out")" = "$want" ] \
    || fail "the visible-change gate on card c9 of #7, after c6's kept body, gave, exit $RC:"$'\n'"$(cat "$T/$CASE/run.out")"$'\n'"not:"$'\n'"$want"
}
