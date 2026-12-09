# SPDX-License-Identifier: Apache-2.0
# Case helpers from revive.test.sh that other case files use too: each file that uses one sources this file.

# gonecard <card> <issue> <pid> <started> [<step>]: the lines of a card that the machine stopped mid-build (or mid-step).
gonecard() {
  jq -cn --arg c "$1" --argjson n "$2" --argjson p "$3" --arg s "$4" --arg o "${5:-build}" '{card:$c,issue:$n,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked"}), (. + {step:"worktree",pid:$p,started:$s}), (. + {step:"start",of:$o})' >> "$ST/cards.jsonl"
}
# landedgone <card> <findings>...: card <card> of #7 landed, its filing open, its process gone; its review has <findings>.
landedgone() {
  local ended c=$1; shift
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard "$c" 7 $ended "$(date)" land
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-01-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc1234", reason: "", step: "landed", filing: true}' >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"; printf '%s\n' "$@" 'VERDICT: NO-GO' > "$T/$CASE/cards/$c.review"
}
# wtchange <card>: a worktree for the card, with a change (a tracked edit, not staged): the work a block must keep.
wtchange() { git -C "$R" worktree add -q --detach "$T/$CASE/cards/$1" && echo two >> "$T/$CASE/cards/$1/a.txt" || fail "no worktree for $1"; }
