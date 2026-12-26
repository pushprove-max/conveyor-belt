#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the entries of the self-heals list leave it only for an end that still stands: a batch card that
# ended (healsbatchgone(), lib/healsrejudge.sh, at each turn's healsexpire(), lib/heals.sh), or the owner's `heals fixed`
# of a check's mark (lib/healscheck.sh) that no later sighting of the finding (healsagain(), lib/healslist.sh) undid.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# The clock of these cases: 2026-12-01T00:00:00Z. Every entry is dated the day before, so none expires.
HNOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
# One list line: <id> <batched: JSON> [<jq object merged in>]
bline() { jq -cn --arg i "$1" --argjson b "$2" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F \($i)", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: $b}
  + ($ARGS.positional[0] | if . == "" then {} else fromjson end)' --args "${3:-}"; }
# One card record line: <card> <issue> <step>
brec() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" '{card: $c, issue: $n, step: $s, time: "2026-11-30T12:00:00Z", tokens: {claude: 0, codex: 0},
  result: "ok", sha: (if $s == "landed" then "abc1234" else "" end), reason: "", repo: "main"}'; }

# Self-heals entry hc97116a2123b. Bug it catches: a batch card with no GitHub issue picked before the engine wrote
# entry on its picked line was never found (healsbatchcards()): its entries stayed on the list after it landed. The
# Tests page record still links the entry to its card (TACARDS: id, card), and the turn finds it there. Its drop names
# the batch (batch: its batched), so the Board's batch sheet counts it as filed, as no healsfixed() drop is.
t_healsbatchnoentry() {
  local c=c20261101T000000-main-0
  judging '[]'
  mkdir -p "$ST/testactions"
  { brec "$c" 0 picked; brec "$c" 0 landed; } >> "$ST/cards.jsonl"
  jq -cn --arg c "$c" '{cards: [{id: "abcabcabcabc", card: $c, title: "Self-heals batch", body: "b", time: "2026-11-30T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  { bline h-t '"abcabcabcabc"'; bline h-open null; } > "$ST/selfheals.jsonl"
  fx_in "export CONVEYOR_NOW=$HNOW; healsexpire"
  [ "$RC" = 0 ] && [ "$(jq -rs 'map(.id) | join(" ")' "$ST/selfheals.jsonl")" = h-open ] \
    && [ "$(jq -cs 'map([.id, .dropped.why, .dropped.filed, .dropped.batch])' "$ST/healsdropped.jsonl" 2>&1)" = "$(jq -cn --arg c "$c" '[["h-t","fixed",$c,"abcabcabcabc"]]')" ] \
    || fail "the entry of the landed batch card whose picked line names no entry did not leave the list as fixed by it (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# Self-heals entry h9faaf3c1a4cb. Bug it catches: `heals fixed` dropped an entry a check marked fixed-unchanged, a
# later review listed the finding again (healsagain() took the entry back with its id and its check), and `heals
# fixed` dropped it again on that old mark, as `heals check keep` kept it on it. A sighting after the check undoes the
# mark: both commands then refuse the entry.
t_healsfixedseen() {
  local out rc mark='{"check": {"run": "r1", "time": "2026-11-30T06:00:00Z", "sha": "abc", "verdict": "fixed-unchanged", "why": "w", "by": "sonnet", "file": "a.sh"}}'
  setup '[]'
  bline h-1 null "$mark" > "$ST/selfheals.jsonl"
  out=$(loop heals fixed h-1 2>&1) && [ ! -s "$ST/selfheals.jsonl" ] || fail "heals fixed h-1 did not drop the marked entry: $out"
  fx_in "healsagain \"\$SELFHEALS\" '' '{\"card\": \"c2-8\", \"issue\": 8, \"repo\": \"r\", \"finding\": \"F h-1\", \"effect\": \"self-heals\", \"why\": \"w\", \"from\": \"review\"}' 2026-12-01T00:00:00Z 1"
  [ "$RC" = 0 ] && [ "$(jq -r .id "$ST/selfheals.jsonl")" = h-1 ] || fail "the review's listing did not take h-1 back to the list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
  out=$(loop heals fixed h-1 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(jq -r .id "$ST/selfheals.jsonl")" = h-1 ] || fail "heals fixed h-1 dropped the entry again on the mark made before the review listed it again (exit $rc): $out"
  out=$(loop heals check keep h-1 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "heals check keep h-1 kept the entry on the mark made before the review listed it again (exit $rc): $out"
}

bmap() { jq -cn --arg c "$1" '{cards:[{id:"e1",card:$c}]}' > "$ST/testactions/cards.json"; }
bscanstart() {
  setup '[]'
  mkdir -p "$ST/testactions"
  bline h-a '"e1"' > "$ST/selfheals.jsonl"
}
# A failed mapping read must not count as a clean batch scan.
t_healsbatchbadmap() {
  bscanstart
  brec c1-2 0 landed >> "$ST/cards.jsonl"
  echo '{' > "$ST/testactions/cards.json"
  fx_in 'healsbatchgone "$SELFHEALS"'
  [ "$RC" = 1 ] && [ ! -e "$ST/selfheals.jsonl.batchscan" ] || fail "unreadable mapping counted as clean"
  bmap c1-2
  fx_in 'healsbatchgone "$SELFHEALS"'
  [ "$RC" = 0 ] && [ "$(jq -r .dropped.filed "$ST/healsdropped.jsonl")" = c1-2 ] || fail "corrected mapping not read"
}

# Unchanged turns must skip both histories, but a same-size edit of the batch mapping must wake the scan.
t_healsbatchscan() {
  bscanstart
  mkdir -p "$ST/archive"
  bmap c1-1
  touch -t 200001010000 "$ST/testactions/cards.json"
  brec c1-2 0 landed > "$ST/archive/ended.jsonl"
  fx_in 'healsbatchgone "$SELFHEALS" && [ -s "$SELFHEALS" ] || exit 1
    endedrecs() { return 1; }
    stdb() { return 1; }
    healsbatchgone "$SELFHEALS"'
  [ "$RC" = 0 ] || fail "unchanged batch scanned history: $(cat "$T/$CASE/run.out")"
  bmap c1-2
  fx_in 'healsbatchgone "$SELFHEALS"'
  [ "$RC" = 0 ] && [ "$(jq -r .dropped.filed "$ST/healsdropped.jsonl")" = c1-2 ] || fail "new mapping missed ended card c1-2: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3164): healsbatchgone() read the card records and the ended list again for each batch card the
# list holds (a healsbatchcard() call for each, and cardall() for a Tests page entry), so with hundreds of batch cards the
# turn's healsexpire step took minutes on a loaded machine. 200 batch cards: 100 with an issue (20 of them archived to
# the ended list) and 100 with a Tests page entry, the even ones landed and the odd ones open or blocked. The step reads
# the card records and the ended list once for all of them, and the entries of each landed card leave as fixed by it.
t_healsbatchgonereads() {
  local all=$T/$CASE/all.jsonl want
  setup '[]'
  mkdir -p "$ST/testactions" "$ST/archive"
  echo '{"cards": []}' > "$ST/testactions/cards.json"
  jq -cn 'range(1; 201) as $i | "c20261101T000000-main-\($i)" as $c | (if $i <= 20 then "ended" else "cards" end) as $f
    | (if $i <= 100 then {n: (200000 + $i), b: (200000 + $i)} else {n: 0, b: "e\($i)", entry: "e\($i)"} end) as $k
    | {card: $c, issue: $k.n, time: "2026-11-30T12:00:00Z", result: "ok", reason: "", repo: "main"} as $r
    | {f: $f, l: ($r + {step: "picked"} + ($k | del(.n, .b)))},
      (if $i % 2 == 0 then {f: $f, l: ($r + {step: "landed", sha: "abc1234"})}
       elif $i > 100 then {f: $f, l: ($r + {step: "blocked", result: "fail", reason: "r"})} else empty end),
      {f: "list", l: {id: "h-\($i)", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F \($i)", why: "w",
        effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: $k.b}}' > "$all"
  jq -c 'select(.f == "cards") | .l' "$all" >> "$ST/cards.jsonl"
  jq -c 'select(.f == "ended") | .l' "$all" > "$ST/archive/ended.jsonl"
  jq -c 'select(.f == "list") | .l' "$all" > "$ST/selfheals.jsonl"
  want=$(jq -cn '[range(2; 201; 2) | ["h-\(.)", "fixed", "c20261101T000000-main-\(.)"]] | sort')
  fx_in 'eval "real_$(declare -f stdb)"; eval "real_$(declare -f endedrecs)"
    stdb() { [ "${1:-}" != ask ] || echo "stdb $*" >> "$STUB/reads"; real_stdb "$@"; }
    endedrecs() { echo endedrecs >> "$STUB/reads"; real_endedrecs; }
    healsbatchgone "$SELFHEALS"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/reads")" -le 2 ] \
    || fail "healsbatchgone of 200 batch cards read the card records or the ended list more than once each (rc $RC, $(wc -l < "$STUB/reads" 2>&1) reads): $(head -n 5 "$STUB/reads" "$T/$CASE/run.out" 2>&1)"
  [ "$(jq -cs 'map([.id, .dropped.why, .dropped.filed]) | sort' "$ST/healsdropped.jsonl" 2>&1)" = "$want" ] \
    && [ "$(jq -cs 'map(.id | ltrimstr("h-") | tonumber % 2) | unique' "$ST/selfheals.jsonl")" = '[1]' ] \
    && [ "$(jq -s length "$ST/selfheals.jsonl")" = 100 ] \
    || fail "the entries of the 100 landed batch cards did not all leave as fixed by them, or an open one left: $(jq -c . "$ST/healsdropped.jsonl" 2>&1 | head -n 3)"
}

# Self-heals entries h4ffe8764edcb and hc8bccdd27e51. Bug it catches: HEALSSAME required .batched == null, so after
# healstake() restored an expired entry with .batched = 100101, a repeat review on another card skipped the held row
# and healsadd() appended a duplicate unbatched row that `heals batch` could file in a second batch card.
t_healsretryrepeat() {
  local out rc
  judging '[]'; rm -f "$STUB/filed"
  : > "$ST/selfheals.jsonl"
  jq -cn '{id: "h-a", card: "c1-7", issue: 7, repo: "main", area: "area:engine", finding: "[P2] a.sh:1 stale state", why: "w", effect: "self-heals", from: "review", freed: [100101], time: "2026-09-01T00:00:00Z", dropped: {time: "2026-10-01T00:00:00Z", why: "expired"}}' > "$ST/healsdropped.jsonl"
  fx_in "export CONVEYOR_NOW=$HNOW; healstake '' 100101 && healsadd c2-9 9 area:engine w '[P2] a.sh:1 stale state. Proof: a.sh:1' review self-heals"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = h-a ] \
    && [ "$(jq -cs 'map([.id, .batched, .card, .sightings])' "$ST/selfheals.jsonl")" = '[["h-a",100101,"c1-7",1]]' ] \
    || fail "repeat review after healstake did not reuse batched row h-a without appending a second row (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
  out=$(loop heals batch area:engine 2>&1); rc=$?
  [ "$rc" = 2 ] && [ ! -e "$STUB/filed" ] || fail "heals batch filed a second batch card for a finding already held by 100101 (rc $rc): $out"
}

# Self-heals entry h417cbe4bfe1a. Bug it catches: with `control judge off`, judged() returned before healsseenput(),
# so a later review with a log sighting did not reset the entry's expiry date on SELFHEALS and it expired on its old date.
t_healslogjudgeoff() {
  local listed='[P2] a.txt:2 a slot stays over its cap. Proof: a.txt:2' seen='[P2] a.txt:3 a slot stays over its cap. Proof: seen in the logs of card c5 at 10:02'
  judging '[]'
  : > "$ST/selfheals.jsonl"
  fx_in "export CONVEYOR_NOW=$HNOW; healsadd c4 4 area:engine w '$listed' review self-heals"
  [ "$RC" = 0 ] || fail "healsadd failed: $(cat "$T/$CASE/run.out")"
  jq -c '.time = "2026-01-01T00:00:00Z"' "$ST/selfheals.jsonl" > "$ST/selfheals.new" && mv -f "$ST/selfheals.new" "$ST/selfheals.jsonl" || fail "could not backdate entry"
  loop control judge off >/dev/null || fail "control judge off failed"
  printf '%s\n' "$seen" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review"
  JUDGEWRAP="export CONVEYOR_NOW=$HNOW" judgeone 7 "$STUB/review" fix
  [ "$(jq -cs 'map([.time, .seen, .card, .issue])' "$ST/selfheals.jsonl")" = '[["2026-01-01T00:00:00Z","2026-12-01T00:00:00Z","c7",7]]' ] \
    || fail "with judge off, log sighting did not reset .seen on SELFHEALS: $(cat "$ST/selfheals.jsonl")"
}

# Self-heals entry hf4fe97d91cd6. Bug it catches: healsapply() ruled a queued follow-up card harm and called healsseen
# with the already-landed parent card instead of the queued card's TACARDS id, and healsbatch() ignored unpicked
# TACARDS entries, so `heals batch area:engine` filed a duplicate batch card while the harm follow-up was queued.
t_healssortqueuedbatch() {
  local f='[P2] a.txt:1 a slow poll until the next turn. Proof: a.txt:1' out rc tcid
  judging '[]'; rm -f "$ST/healssort.jsonl" "$STUB/filed"
  fubody "$f" > "$T/$CASE/b1"
  fx_in 'tcadd "" "finding 1" "$(cat "$T/$CASE/b1")" "" "Review follow-up of #3" "[\"conveyor-followup\",\"bug\",\"area:engine\"]" 3 || exit 1'
  [ "$RC" = 0 ] || fail "queued follow-up card could not be made: $(cat "$T/$CASE/run.out")"
  tcid=$(jq -r '.cards[0].id' "$ST/testactions/cards.json")
  : > "$ST/selfheals.jsonl"
  fx_in "export CONVEYOR_NOW=$HNOW; healsadd c5 5 area:engine w '$f' review self-heals"
  [ "$RC" = 0 ] || fail "healsadd failed: $(cat "$T/$CASE/run.out")"
  printf '%s\n' 'F1 HARM: the poll is wrong again, as before.' > "$STUB/judge.1"
  out=$(loop heals sort 2>&1) || fail "heals sort failed: $out"
  out=$(loop heals batch area:engine 2>&1); rc=$?
  [ "$rc" = 2 ] && [ ! -e "$STUB/filed" ] && grep -qF '(1 wait for theirs to end)' <<<"$out" \
    || fail "heals batch filed a batch card while the harm follow-up $tcid was still queued (rc $rc): $out $(cat "$ST/selfheals.jsonl")"
  jq --arg c "$tcid" '.cards[0].card = $c' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json"
  { brec "$tcid" 0 picked; brec "$tcid" 0 closed; } >> "$ST/cards.jsonl"
  out=$(loop heals batch area:engine 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "after follow-up $tcid closed, heals batch did not file the entry (rc $rc): $out"
}
