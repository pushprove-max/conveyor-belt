# SPDX-License-Identifier: Apache-2.0
# The kept-snapshot cases write the kept snapshot by hand and read it as a reader does (snapprint, commands/snapshot.sh),
# with no build. Each case file that uses them sources this file.
utcat() { (export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$1"); } # <epoch seconds>: that time as a record line has it
# keptsnap <json>: the kept snapshot <json>, one line as a build writes it, dated 20 s ago; KEPTAT is its snapshotAt.
keptsnap() {
  local e=$((EPOCHSECONDS - 20)) t
  printf -v t '%(%Y%m%d%H%M.%S)T' "$e"
  # shellcheck disable=SC2034 # read by the cases that source this file
  KEPTAT=$(utcat "$e")
  jq -c . <<<"$1" > "$ST/snapshot.json" && touch -t "$t" "$ST/snapshot.json" || fail "the kept snapshot $1 could not be written"
}
# keptline <card> <issue> <step> <time> [<json>]: a card line appended to the records, its fields after the line's own.
keptline() {
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg t "$4" --argjson x "${5:-{\}}" \
    '{card: $c, issue: $n, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r"} * $x' >> "$ST/cards.jsonl" \
    || fail "the line $3 of $1 could not be written"
}
# keptread: `loop snapshot` while the build lock and the GitHub lock are held: the writer the read starts ends at its
# GitHub ask (snapask nowait) and never replaces the kept snapshot written by hand.
keptread() {
  local a b rc
  exec {a}>>"$ST/snapshot.json.lock" {b}>>"$ST/snapgh.lock" && flock "$a" && flock "$b" || fail "the snapshot locks could not be held"
  loop snapshot; rc=$?
  exec {a}>&- {b}>&-
  return "$rc"
}
