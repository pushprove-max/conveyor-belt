# SPDX-License-Identifier: Apache-2.0
# Case helpers of the Foreman's question on a blocked card: each foremanfirst*.test.sh file sources this file.
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

ffdec() { CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }
ffrow() { ffdec list | jq -c --arg id "blocked-$1" '.[] | select(.id == $id)'; }
# ffcard <issue> <seconds since its block> [<verdict of its kept review>]: a blocked card with its work kept; its id in FFC.
ffcard() {
  local t k; printf -v t '%(%s)T' -1; t=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' $((t - $2)))
  FFC=c20261101T000000-main-$1 k=$ST/kept/c20261101T000000-main-$1
  jq -cn --arg c "$FFC" --argjson n "$1" --arg t "$t" '{card: $c, issue: $n, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}
    | ., (. + {step: "blocked", result: "blocked", reason: "build: it changed nothing", kept: "kept/\($c)"})' >> "$ST/cards.jsonl" \
    && mkdir -p "$k" && printf '%s\n' 'diff --git a/a.txt b/a.txt' '--- a/a.txt' '+++ b/a.txt' '@@ -1 +1,2 @@' ' one' '+two' > "$k/$FFC.patch" || fail "card $FFC could not be written"
  [ -z "${3:-}" ] || printf '%s\n' '[P1] a.txt:2 a finding' 'USER-VISIBLE: no' "VERDICT: $3" > "$k/$FFC.review"
}
# ffask <card> <answers, a JSON array> [<question>]: the Foreman's question, as foreman.sh note sends it (pylib/foreman/note.py).
ffask() { jq -cn --argjson a "$2" '{does: "Adds a line.", wrong: "The build changed nothing.", answers: $a}' | loop foreman note s1 "$1" --ask "${3:-What now for $1?}" --options -; }

FFSAID=$'Set the rule.\n\nNo fix round and no block for it.'
# fftry <card> <step> [<label> [<question>]]: the Foreman's question, whose answer Try, or <label>, takes <step> with the instruction FFSAID.
fftry() {
  ffask "$1" "$(jq -cn --arg s "$2" --arg i "$FFSAID" --arg l "${3:-Try}" '[{label: $l, does: "Builds.", step: $s, instruction: $i, recommended: true}, {label: "Stop", does: "Stops.", step: "stop", recommended: false}]')" "${4:-}" > /dev/null \
    || fail "the question on $1 was refused"
}
