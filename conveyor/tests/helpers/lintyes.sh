# SPDX-License-Identifier: Apache-2.0
# Case helpers from lintyes.test.sh that other case files use too: each file that uses one sources this file.

# Card #7 on a main whose pack makes .lintrc lint policy, with a lint command that passes: its build runs <build>
# and notes `build` in $STUB/did; review 1 is <review> (a GO by default).
yessetup() { # <build> [<review>]
  setup "[$(issue 7 2026-01-01)]"
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}], policy: [".lintrc"]}'
  printf '%s\n' "${2:-$GO}" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  printf '%s\n' 'echo build >> "$STUB/did"' "$1" > "$STUB/build"
}
yesdid() { paste -sd' ' "$STUB/did" 2>/dev/null; }
yessteps() { st 'select(.issue == 7) | "\(.step) \(.result) \(.reason // "" | .[0:200])"' | paste -sd, -; }
# The reasons of #7's blocked lines, those `retry` moved out of the card records first.
blocks() { allblocks 'and .issue == 7'; }
allblocks() { cat "$ST/retried.jsonl" "$ST/cards.jsonl" 2>/dev/null | jq -r "select(.step == \"blocked\" ${1:-}) | .reason"; } # [<more of the select>]: of every card
approve() { issue 7 2026-01-01 | jq -c --arg a "${1:-}" '[.body += "\n\(if $a == "" then "" else $a + "\n" end)\nVisible change approved: Dana 2026-01-02 (yes)\n"]' > "$STUB/issues.json"; } # [another line of the ask]
# Named apart from lib.sh's landed(), which the runner's other case files call after sourcing this one.
yeslanded() { [ "$(st 'select(.issue == 7 and .step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ]; }
