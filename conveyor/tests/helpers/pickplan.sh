# SPDX-License-Identifier: Apache-2.0
# Case helpers of pickplan.test.sh: the pick plan's fixture (the cards with no GitHub issue, the plan's GitHub read,
# the loop's pick turn) and a count of the picked lines.

# <id> [<worktree fields>]...: each entry's card set to its id, with its picked line and a blocked one: a card blocked
# on its first build, due to be given back (tcfirst(), lib/partwait.sh). An id's worktree fields (a JSON object, its
# process: {"pid": ..., "started": ...}), when given, add its worktree line between the two.
ppback() {
  local c w
  while [ $# -gt 0 ]; do
    c=$1 w=null; shift; [[ ${1:-} != '{'* ]] || { w=$1; shift; }
    jq -c --arg c "$c" '.cards |= map(if .id == $c then .card = $c else . end)' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" \
      && jq -cn --arg c "$c" --argjson w "$w" '{card: $c, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
        | (. + {step: "picked", reason: "", title: "card \($c)", noIssue: "Card", entry: $c}), (if $w then . + {step: "worktree", reason: ""} + $w else empty end),
          (. + {step: "blocked", reason: "the build failed"})' >> "$ST/cards.jsonl" \
      || fail "card $c was not blocked"
  done
}

# The cards with no GitHub issue: each "<id> <time> [<body>]" an entry that waits to be picked.
ppcards() {
  mkdir -p "$ST/testactions" && jq -Rcn '{cards: [inputs | split(" ") | {title: "card \(.[0])", body: (.[2:] | join(" ") | if . == "" then "Do it." else . end), time: .[1], id: .[0], card: null, label: "Card"}]}' \
    > "$ST/testactions/cards.json" || fail "the record of the cards with no GitHub issue was not written"
}
# The pick's GitHub read: by default the entry cF depends on other/repo#5, whose state the plan asks of gh
# (farstates(), testpick()); else the gh call <test> matches, answered <answer>. Its first read signals $STUB/ingh,
# then does <what the read does> (a slow GitHub, or a wait on $STUB/go, which it opens first so no signal is lost);
# each read does <what each read does> (with its count, n), then gives the answer, by default that the issue is open,
# so a card that depends on it waits. Each read counts in $STUB/ghreads. Other gh calls go to the fixture's stub.
ppgh() { # <what the read does> [<test: a bash test of the gh call's arguments> <answer> [<what each read does>]]
  local s m=${2:-'[ "$1 $2" = "issue view" ] && [[ " $* " == *" --repo other/repo "* ]]'} a=${3:-}
  [ -n "$a" ] || a='{"state":"OPEN"}'
  mv "$STUB/gh" "$STUB/gh.shared" || fail "the fixture's gh stub was not moved aside"
  s=$(printf '%s\n' '#!/usr/bin/env bash' \
    "if $m; then" \
    '  n=$(( $(cat "$STUB/ghreads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/ghreads"; '"${4:-:}" \
    '  if [ "$n" = 1 ]; then exec 3<> "$STUB/go"; printf "in\n" 1<> "$STUB/ingh"; '"$1"'; fi' \
    "  echo '$a'; exit 0" \
    'fi' 'exec "$STUB/gh.shared" "$@"')
  # stub: the shared stub cannot pause one GitHub read the pick makes (by default gh's issue view of another repository, which the plan makes outside the lock) at the point the case controls
  printf '%s\n' "$s" > "$STUB/gh" && chmod +x "$STUB/gh" || fail "the gh stub was not written"
}
# The loop's pick turn (turnpick: run()'s variables for a turn below a cap of 1 with no active or landed cards, so the same-file check
# sees one issue at most and returns before judging or calling a model; serve, so a failed pick does not end it), in the background, after <before> (in the turn's
# shell: a variable of the turn set, a function wrapped). Once the plan's GitHub read began (ingh), the case's other
# process does <commands> (as one, in this shell), then lets the read end (go). The turn's output is in turn.out, the
# issues it started in started.
ppturn() { # <commands> [<before>]
  local lim; lim=$(loadlimit 20)
  fx_in 'mkfifo "$STUB/ingh" "$STUB/go"; exec {ing}<> "$STUB/ingh"
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    '"${2:-}"'
    { turnpick; echo "turn: $?"; wait; } > "$T/$CASE/turn.out" 2>&1 &
    if read -r -t '"$lim"' -u "$ing" _; then '"$1"'; else echo "no GitHub read began"; fi
    printf "go\n" 1<> "$STUB/go"; wait'
}
# ppcount <issue>: the picked lines of <issue> in the card records.
ppcount() { jq -s --argjson n "$1" '[.[] | select(.step == "picked" and .issue == $n)] | length' "$ST/cards.jsonl"; }
