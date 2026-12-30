# SPDX-License-Identifier: Apache-2.0
# Helpers of releaselimit.test.sh (kept here so releaselimit.test.sh stays within the 600-line test file limit).

# rlpick: one pick, as the loop's turn asks it, of the open issues of the stub; prints the number of the issue it took
# (0 for a card with no issue) and its card id, or nothing. A pick that fails fails the case. Its log lines are in $T/$CASE/run.out.
# RLPRE, when the case sets it: shell run first in the pick's shell (the loop's tunables, as IDLE).
rlpick() {
  fx_in "${RLPRE:-}"'cd "$R" && locked pick "" "" "$(jq -c "map(select(.state != \"CLOSED\"))" "$STUB/issues.json")"'
  [ "$RC" = 0 ] || fail "the pick failed (exit $RC): $(cat "$T/$CASE/run.out")"
  sed -n 's/^\(c[0-9]\{8\}T[0-9]\{6\}-[^ ]*\) \([0-9]*\) .*/\2 \1/p' "$T/$CASE/run.out"
}

# rlrun <jq changes>: the record of release-prep 1.1.0, red, ended at 10:00, with the changes made to it (RUN).
rlrun() {
  RUN=$T/$CASE/cards/release/run.json
  mkdir -p "${RUN%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
    state: "failed", restarted: null, sha: "abc", pid: 1, reasons: []} | '"$1" > "$RUN" || fail "the fixture could not be made"
}
# rlfix <number> <OPEN|CLOSED>: a fix issue of release 1.1.0, filed after its run ended, as gh gives it.
rlfix() { issue "$1" 2026-11-19T11:00:00Z P1 | jq -c --arg s "$2" '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = $s'; }
# rlline <issue> <card> <step>: a line of the card records (a landed one with its commit, as the records' check needs).
rlline() { jq -cn --argjson n "$1" --arg c "$2" --arg s "$3" '{card: $c, issue: $n, step: $s, time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
  + if $s == "landed" then {sha: "abc", product: false} else {} end' >> "$ST/cards.jsonl"; }
# rlcards <card>...: the Tests page's cards (testactions/cards.json), in that order, each given as
# "<id>|<title>|<body, \n for a new line>|<card or ''>|<time>".
rlcards() {
  mkdir -p "$ST/testactions" && printf '%s\n' "$@" | jq -Rn '{cards: [inputs | split("|") | {file: null, label: .[1], labels: [], parent: null, title: .[1],
    body: (.[2] | gsub("\\\\n"; "\n")), time: .[4], id: .[0], card: (if .[3] == "" then null else .[3] end), held: false}]}' > "$ST/testactions/cards.json" \
    || fail "the fixture could not be made"
}
# rlyes <issue> <body>: the owner released the outsider's <issue> with the sum of <body>, and <body> kept (relsums(),
# lib/control.sh). With <body> empty, the release kept the time alone (a closed issue, or an older copy of the engine).
rlyes() {
  local v='"2026-11-19T10:30:00Z"'
  [ -z "$2" ] || { v=$(jq -cn --arg s "$(printf '%s' "$2" | p_sha256)" '{at: "2026-11-19T10:30:00Z", sum: $s}') \
    && mkdir -p "$ST/released-bodies" && printf '%s' "$2" > "$ST/released-bodies/$1.md" || fail "the kept body could not be made"; }
  jq -c --arg n "$1" --argjson v "$v" '.startSeen = (.startSeen + [$n | tonumber] | unique) | .released[$n] = $v' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
}
# RLFIXGO: fx_in snippet running relfixes() with release-run stubbed to record its arguments in $STUB/release-run.
RLFIXGO='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
# rlsplitlines <records json>: append card record lines to cards.jsonl with default token/result/sha/reason fields.
rlsplitlines() {
  jq -cn --argjson recs "$1" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .; $recs[] | line' \
    >> "$ST/cards.jsonl" || fail "could not write split card records"
}
# rlsplitfx <issue> <time> <part-ids json> <tacards json> [part-recs json] [run jq] [extra issues json]:
# shared split release-fix fixture (issue, TACARDS, split/closed/part card records, release record).
rlsplitfx() {
  local n=$1 tm=$2 pc=$3 ta=$4 recs=${5:-[]} rjq=${6:-} ex=${7:-} iss
  [ -n "$rjq" ] || rjq=".fixes = [{issue: $n, state: \"open\"}]"
  iss=$(rlfix "$n" CLOSED | jq -c --arg t "$tm" '.createdAt = $t') || fail "could not build split issue #$n"
  if [ -n "$ex" ]; then
    setup "$(jq -cs '[.[0]] + (.[1] | if type == "array" then . else [.] end)' <<<"$iss"$'\n'"$ex")"
  else
    setup "[$iss]"
  fi
  mkdir -p "$ST/testactions" && jq -n --argjson cards "$ta" '{cards: $cards}' > "$ST/testactions/cards.json" \
    || fail "could not write TACARDS"
  jq -cn --argjson n "$n" --arg tm "$tm" --argjson pc "$pc" --argjson recs "$recs" \
    'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
     ({card: "c\($n)", issue: $n, step: "picked", time: $tm},
      {card: "c\($n)", issue: $n, step: "split", result: "split", time: ($tm | sub(":00Z$"; ":01Z")),
       split: {hash: "h", mode: "on", size: {areas: 1, chars: 1, doneWhen: 1, files: 1}, verdict: "split", why: "parts", cards: $pc, filed: []}},
      {card: "c\($n)", issue: $n, step: "closed", time: ($tm | sub(":00Z$"; ":02Z"))},
      $recs[]) | line' >> "$ST/cards.jsonl" || fail "could not write split card records"
  rlrun "$rjq"
}
# rlfufix: fixture for landed release fixes (#20 and TACARDS x1/y1) with unheld follow-ups (#30, b), held follow-ups
# (#32, b2), and unrelated queued work (#5, #31, a, o); sets RLFU_B to follow-up card b's id.
rlfufix() {
  local x1=c20261119T090000-p-0 y1=c20261119T100100-p-0 z=c20261119T100000-p-0 a=c20261119T110000-p-0 b2=c20261119T110250-p-0 o=c20261119T110300-p-0 fu
  RLFU_B=c20261119T110200-p-0
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 31 2026-01-02 P1) <(issue 30 2026-11-19T12:00:00Z P1) <(issue 32 2026-11-19T12:01:00Z P1) <(rlfix 20 CLOSED))"
  mkdir -p "$ST/archive" && landed 20 '[30, 32]' >> "$ST/archive/ended.jsonl"; landed 41 '[31]' >> "$ST/cards.jsonl"
  fx_in 'printf "%s\n" "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  jq -c --arg fu "$fu" 'map(if .number | IN(30, 31, 32) then (if .number == 31 then 41 else 20 end) as $p
    | .labels += [{name: $fu}] | .body = "Follow-up to #\($p) (Conveyor card c0-\($p)). The last review of that card said NO-GO." else . end)' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the issue fixture could not be made"
  loop control hold 32 > /dev/null || fail "could not hold #32"
  mkdir -p "$ST/testactions" && jq -n --arg x1 "$x1" --arg y1 "$y1" --arg z "$z" --arg a "$a" --arg b "$RLFU_B" --arg b2 "$b2" --arg o "$o" --arg fu "$fu" \
    'def e($id; $t; $body; $l; $h): {file: null, label: $t, labels: $l, parent: null, title: $t, body: $body, time: "2026-11-19T11:00:00Z", id: $id, card: null, held: $h};
    {cards: [e($a; "follow-up of another card"; "Fix it.\nDepends on: \($z)"; [$fu]; false), e($o; "ordinary card"; "Do it.\nDepends on: \($y1)"; []; false),
      e($b; "follow-up of fix a"; "Fix it.\nDepends on: \($y1)"; [$fu]; false), e($b2; "held follow-up of fix a"; "Fix it.\nDepends on: \($y1)"; [$fu]; true),
      (e($x1; "fix a"; "Fix a.\n\nRelease fix: 1.1.0"; []; false) | .card = $y1)]}' > "$ST/testactions/cards.json" || fail "the card fixture could not be made"
  rlline 0 "$z" picked; rlline 0 "$z" landed; rlline 0 "$y1" picked; rlline 0 "$y1" landed
  rlrun .
}
