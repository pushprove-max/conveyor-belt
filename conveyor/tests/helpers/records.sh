# SPDX-License-Identifier: Apache-2.0
# Case helpers of records.test.sh, most of which other case files use too: each file that uses one sources this file.

# The dollar limits: the rules cardusd and issueusd, the check before each build, fix or rebase session (usdstop()
# and the totals it reads, spent(), lib/records.sh; session(), lib/session.sh, calls it). Each case runs the engine as the loop loads it
# (fx_in), with session() and block() as card() runs them, on step lines that cost whole dollars (usdline).
usdline() { # <card> <issue> <step> <dollars> [<records file>]: a step line, appended to the card records, that cost <dollars> at $20 per million output tokens; USDMODEL and USDREPO name another model or repository
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --argjson o "$(jq -n --argjson d "$4" '$d * 50000 | round')" --arg repo "${USDREPO:-${R##*/}}" --arg m "${USDMODEL:-claude-opus-5-5}" \
    '{card:$c,issue:$n,step:$s,time:"2026-11-01T00:00:00Z",tokens:{claude:$o,codex:0},result:"ok",sha:"",reason:"",repo:$repo,model:$m,usage:{input:0,write:0,write1h:0,read:0,output:$o}}' >> "${5:-$ST/cards.jsonl}"
}
usdcard() { # <issue> <card>: the card's worktree on main with a change staged, and its picked line
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/$2" refs/heads/main && (cd "$CARDS/$2" && echo two >> a.txt) && git -C "$CARDS/$2" add -A \
    || fail "the change of card $2 could not be staged"
  landed "$1" | jq -c --arg c "$2" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
}
usdsession() { # <issue> <card> <build|fix>: session() for the card (SEATCARD its issue), then block() when it fails; run.out ends with "step: <exit>"
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  USDN=$1 USDC=$2 USDS=$3
  fx_in 'SEATCARD=$USDN; w=$CARDS/$USDC; cd "$R" && began "$USDC" "$USDN" "$USDS" || exit 1
    t=$(session "$w" "Do it." "$USDS"); rc=$?; [ $rc = 0 ] || block "$USDC" "$USDN" "$w" "$USDS: $t"; echo "step: $rc"'
}
# A card picked on <lane> of <issue>, as the loop's pick writes its line, in the card records or <file>.
heldline() { # <card> <issue> <lane> [<file>]
  jq -cn --arg c "$1" --argjson n "$2" --argjson l "$3" '{card: $c, issue: $n, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "on the belt", lane: $l}' >> "${4:-$ST/cards.jsonl}"
}
# qrec <n> [<,"field":value ...>]: a picked line of card c0-<n>, issue <n>, at 2026-11-01T0<n>:00:00Z, with the fields
# after the line's own.
qrec() { echo "{\"card\":\"c0-$1\",\"issue\":$1,\"step\":\"picked\",\"time\":\"2026-11-01T0$1:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"\"${2:-}}"; }
# cardrecline <card> <issue> <step> <time> [<json>]: a card line appended to the card records, its fields after the line's own.
cardrecline() {
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg t "$4" --argjson x "${5:-{\}}" \
    '{card: $c, issue: $n, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r"} * $x' >> "$ST/cards.jsonl" \
    || fail "the line $3 of $1 could not be written"
}
# The same-file check's model for a turn a case runs (CONVEYOR_OVERLAP_CMD): it keeps the prompt in $T/$CASE/asked and
# answers NONE, so the check holds no issue back.
asknone() { printf 'cat > %q; echo NONE' "$T/$CASE/asked"; }
