#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the snapshot's reviewerRates (reviewerrates(), lib/snapshot.sh), what the judge did with the findings
# of each reviewer model and effort.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# rrates <records file> <declined list>: reviewerrates() on the records' review lines as the snapshot summarizes them
# (JUDGEDLINE), at 2026-12-01T00:00:00Z. snapshot.sh alone, not the whole engine: it needs only HERE, CODE and STATE
# (the paths it names when sourced) and HEALSONE (lib/paths.sh) for the function under test. Called only in a subshell,
# which keeps them.
rrsrc() { export HERE=$SRC CODE=$SRC STATE=$T/$CASE/state/cards.jsonl; eval "$(grep -E '^HEALSONE=' "$SRC/lib/paths.sh")"; . "$SRC/lib/snapshot.sh"; }
rrates() {
  ( rrsrc || exit 9
    jq -cR "$JUDGEDLINE" "$1" > "$1.judged" && CONVEYOR_NOW=1796083200 reviewerrates "$2" "$1.judged" )
}

# Bug it catches: nothing added up the judge's rulings by reviewer, so no one could see which reviewer model's findings
# the judge declines most. Two reviewer models: each gets its own reviews, findings, accepted, declined, outside,
# declined share and declined kinds. The kind is the judge's ruling that the declined list's line for the card and
# finding (matched with the finding's spaces made one) held at the review's time, else the judge line's own, else
# "none"; a line of the list that the judge did not write gives no kind. Not counted: a review older than 30 days, one
# whose judge failed (it ruled nothing), one with no model, and a line that is no review.
# Bug it catches: the findings the judge sent to the self-heals list or the docs list (judge.selfheals) were dropped,
# so c2's two (one accepted, one OUTSIDE) were in no count. Bug it catches: a ruling made after the review (c1's z,
# ruled again as claim wrong at 12:00, as `conveyor.sh declined add` does) replaced the kind the review was counted
# with; the line keeps that earlier ruling (cannot happen) in was.
t_reviewerratestwo() {
  local d=$T/$CASE out want
  mkdir -p "$d"
  cat > "$d/cards.jsonl" <<'EOF'
{"card":"c1","issue":1,"step":"picked","time":"2026-11-30T09:00:00Z","model":"claude-opus-5-5"}
{"card":"c1","issue":1,"step":"review","time":"2026-11-30T10:00:00Z","model":"claude-opus-5-5","effort":"high","judge":{"model":"gpt-5.5","accepted":[{"n":1,"finding":"[P1] a.sh:1 x"}],"declined":[{"n":2,"finding":"[P2] a.sh:2 y","reason":"claim wrong: no","kind":"claim wrong"},{"n":3,"finding":"[P3]  a.sh:3   z","reason":"rare case: rare","kind":"rare case"}],"outside":[{"n":4,"finding":"[P2] b.sh:1 old"}]}}
{"card":"c2","issue":2,"step":"review","time":"2026-11-29T10:00:00Z","model":"claude-opus-5-5","effort":"high","judge":{"accepted":[{"n":1,"finding":"[P1] c.sh:1 a"},{"n":2,"finding":"[P2] c.sh:2 b"}],"declined":[],"selfheals":[{"n":3,"finding":"[P3] c.sh:3 h","effect":"self-heals"},{"n":4,"finding":"[P3] c.sh:4 d","effect":"docs drift","outside":true}]}}
{"card":"c3","issue":3,"step":"review","time":"2026-11-28T10:00:00Z","model":"gpt-5.5-codex","effort":"xhigh","judge":{"accepted":[],"declined":[{"n":1,"finding":"[P2] d.sh:1 w","reason":"no reason kind"}],"outside":[]}}
{"card":"c4","issue":4,"step":"review","time":"2026-10-01T10:00:00Z","model":"claude-opus-5-5","effort":"high","judge":{"accepted":[{"n":1,"finding":"[P1] e.sh:1 old"}],"declined":[]}}
{"card":"c5","issue":5,"step":"review","time":"2026-11-30T11:00:00Z","model":"gpt-5.5-codex","effort":"xhigh","judge":{"failed":"the judge call failed"}}
{"card":"c6","issue":6,"step":"review","time":"2026-11-30T11:00:00Z","judge":{"accepted":[{"n":1,"finding":"[P1] f.sh:1 q"}],"declined":[]}}
EOF
  cat > "$d/declined.jsonl" <<'EOF'
{"id":"a","time":"2026-11-30T09:59:59Z","card":"c1","issue":1,"finding":"[P3] a.sh:3 z","by":"judge","why":"claim wrong: ruled again","kind":"claim wrong","repo":"r","ruled":"2026-11-30T12:00:00Z","was":[{"time":"2026-11-30T09:59:59Z","by":"judge","why":"cannot happen: guarded","kind":"cannot happen"}]}
{"id":"b","time":"2026-11-28T10:00:01Z","card":"c3","issue":3,"finding":"[P2] d.sh:1 w","by":"code","why":"fixed: x","kind":"fixed","repo":"r"}
EOF
  out=$(rrates "$d/cards.jsonl" "$d/declined.jsonl") || fail "reviewerrates() failed on two reviewer models' records: $out"
  want='[{"key":"claude-opus-5-5/high","model":"claude-opus-5-5","effort":"high","reviews":2,"accepted":4,"declined":2,"outside":2,"byKind":{"claim wrong":1,"cannot happen":1},"findings":8,"declinedPct":25},'
  want+='{"key":"gpt-5.5-codex/xhigh","model":"gpt-5.5-codex","effort":"xhigh","reviews":1,"accepted":0,"declined":1,"outside":0,"byKind":{"none":1},"findings":1,"declinedPct":100}]'
  [ "$out" = "$want" ] || fail "reviewerRates of two reviewer models (records $d/cards.jsonl, declined list $d/declined.jsonl) is not what the records hold:
  want $want
  got  $out"
}

# Bug it catches: with no judged review the part must be an empty list (none yet), and with records that cannot be
# read it must fail, so the snapshot shows null (unknown) and never an empty list that reads as no review at all. A
# missing declined list leaves the kinds to the judge's lines.
t_reviewerratesodd() {
  local d=$T/$CASE out
  mkdir -p "$d" && : > "$d/none.jsonl"
  out=$(rrates "$d/none.jsonl" "$d/missing.jsonl") || fail "reviewerrates() failed on empty records: $out"
  [ "$out" = '[]' ] || fail "empty records (file $d/none.jsonl) give reviewerRates $out, not []"
  if out=$( ( rrsrc && reviewerrates "$d/missing.jsonl" "$d/gone.judged" ) 2>/dev/null); then
    fail "reviewerrates() on records that do not exist ($d/gone.judged) succeeded with $out"
  fi
  printf '%s\n' '{"card":"c1","step":"review","time":"2026-11-30T10:00:00Z","model":"m","judge":{"accepted":[],"declined":[{"finding":"f","kind":"cannot happen"}]}}' > "$d/one.jsonl"
  out=$(rrates "$d/one.jsonl" "$d/missing.jsonl") || fail "reviewerrates() failed with no declined list: $out"
  [ "$(jq -c '[.[0].key, .[0].byKind]' <<<"$out")" = '["m/",{"cannot happen":1}]' ] \
    || fail "a review with no effort and no declined list (records $d/one.jsonl) gives $out, not the key m/ with the judge line's kind"
}
