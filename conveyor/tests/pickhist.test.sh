#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The server uses the pick index while it matches the ended and retried histories.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Two 44 MB histories reproduce the cold pick that timed out during a summary build.
phseed() {
  mkdir -p "$ST/archive" || fail "could not create archive dir"
  python3 - "$ST/retried.jsonl" "$ST/archive/ended.jsonl" <<'PY' || fail "could not seed history files"
import json, sys
ret_path, end_path = sys.argv[1], sys.argv[2]
with open(ret_path, "w", encoding="utf-8") as fr, open(end_path, "w", encoding="utf-8") as fe:
    for i in range(2500):
        iss = 10000 + i
        c = f"c20260101T000000-main-{iss}"
        for s in ("picked", "worktree", "deps", "build", "review", "fix", "review", "test", "push", "blocked"):
            fr.write(json.dumps({"card": c, "issue": iss, "step": s, "time": "2026-01-01T00:00:00Z", "tokens": {"claude": 0, "codex": 0}, "result": "ok", "sha": "", "reason": "x"}).ljust(1759) + "\n")
        iss_e = 20000 + i
        ce = f"c20260102T000000-main-{iss_e}"
        for s in ("picked", "review", "review", "test", "test", "test", "review", "test", "landed", "pushed"):
            fe.write(json.dumps({"card": ce, "issue": iss_e, "step": s, "time": "2026-01-02T00:00:00Z", "tokens": {"claude": 0, "codex": 0}, "result": "ok", "sha": "abc", "reason": ""}).ljust(1759) + "\n")
PY
}

# Line-by-line subtraction stalled the pick. Losing the freed card delays B until a later pick.
t_pickhistpart() {
  local a=c20261128T000100-ex-0 b=c20261128T000200-ex-0
  setup '[]'
  mkdir -p "$ST/archive" "$ST/testactions" || fail "could not create pick directories"
  jq -cn 'range(10;13) | {card: "c20260102T000000-main-\(.)", issue: ., step: "closed", time: "2026-01-02T00:00:00Z", result: "ok"}' \
    > "$ST/archive/ended.jsonl" || fail "could not seed ended cards"
  jq -cn --arg a "$a" --arg b "$b" '{cards: [{id: $a, card: $a, title: "A", body: "Do A."},
    {id: $b, card: $b, depBlocks: [$b], title: "B", body: "Do B.", label: "Split part of #5"}]}' > "$ST/testactions/cards.json" || fail "could not seed parts"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1
    cd "$R" && h=$(git rev-parse HEAD) &&
    append "$(line '"$a"' 0 landed ok "{\"sha\":\"$h\",\"product\":false}")" &&
    append "$(line '"$b"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" &&
    append "$(line '"$b"' 0 blocked ok "{\"waitsOn\":\"'"$a"'\"}")" &&
    stdb pickindex all rebuild > /dev/null || exit 1
    pick "" "" "[]"'
  [ "$RC" = 0 ] && jq -es --arg a "$a" --arg b "$b" '
    any(.[]; .card == $a and .step == "landed") and all(.[]; .card != $b) and
    any(.[]; .step == "picked" and .entry == $b)' "$ST/cards.jsonl" >/dev/null \
    || fail "expected B given back and picked after A landed: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
}

# An unreadable history must stop selection even with an older index. A fresh read must still see all three issues.
t_pickhistunreadable() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  loop control cap 3 > /dev/null || fail "cap 3 was refused"
  phseed
  mkdir -p "$ST/testactions" || fail "could not create testactions dir"
  jq -cn '{cards: [{id: "c20260101T000000-main-0", card: "c20260101T000000-main-0", title: "done", body: "Do it."}]}' > "$ST/testactions/cards.json" \
    || fail "could not write testactions/cards.json"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1 append "$(line c20260101T000000-main-0 0 picked ok "{\"title\":\"done\",\"noIssue\":\"Card\"}")"'
  [ "$RC" = 0 ] || fail "could not append picked card: $(cat "$T/$CASE/run.out")"
  # Build the pick history index once in on-disk state.db while the history files are readable.
  fx_in 'CONVEYOR_STDB_DIRECT=1 stdb pickindex all rebuild > /dev/null || exit 1'
  [ "$RC" = 0 ] || fail "could not build pick index: $(cat "$T/$CASE/run.out")"
  chmod 000 "$ST/retried.jsonl" "$ST/archive/ended.jsonl" || fail "could not chmod history files"
  fx_in 'upnext "$(cat "$STUB/issues.json")"'
  local failed=$RC why; why=$(cat "$T/$CASE/run.out")
  chmod 600 "$ST/retried.jsonl" "$ST/archive/ended.jsonl" || fail "could not restore history files"
  [ "$failed" != 0 ] && grep -q 'Permission denied' <<<"$why" || fail "the server used unreadable history: $why"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; cd "$R" || exit 8
    exec {buildfd}>>"${STATE%/*}/state.db.build.lock" && flock "$buildfd" || exit 1
    cardrun() { echo "started: issue $2"; }
    cp "$STUB/issues.json" "$ISSUES"
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=3 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said=
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait'
  local out rc_in=$RC
  out=$(cat "$T/$CASE/run.out")
  [ "$rc_in" = 0 ] && ! grep -q 'did not ask' <<<"$out" || fail "turnpicks failed after restoring history: $out"
  jq -es 'first(.[] | select(.step == "picked" and .issue == 7)) | .serverSec as $t |
    ($t | type == "number") and $t < 60' "$ST/cards.jsonl" >/dev/null || fail "first pick took a minute or more: $out"
  jq -r 'select(.step == "picked" and .issue == 7) | "88 MB pick server time: \(.serverSec)s"' "$ST/cards.jsonl"
  [ "$(grep -c '^started: issue ' <<<"$out")" = 3 ] || fail "expected 3 picked cards, got $(grep -c '^started: issue ' <<<"$out"): $out"
  grep -qx 'started: issue 7' <<<"$out" && grep -qx 'started: issue 8' <<<"$out" && grep -qx 'started: issue 9' <<<"$out" \
    || fail "did not pick issues 7, 8, and 9: $out"
}

# Dropping the index must not make an archived issue eligible again.
t_pickhistrebuild() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  mkdir -p "$ST/archive" || fail "could not create archive dir"
  # Issue 7 is already landed in archive/ended.jsonl, so the pick must choose #8.
  jq -cn '{card: "c20260101T000000-main-7", issue: 7, step: "landed", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: ""}' > "$ST/archive/ended.jsonl" || fail "could not write ended.jsonl"
  jq -cn '{card: "c20260101T000000-main-99", issue: 99, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' > "$ST/retried.jsonl" || fail "could not write retried.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; i=$(cat "$STUB/issues.json")
    echo "first: $(upnext "$i" | jq -r ".[0].number // empty")"'
  local first second
  first=$(grep '^first: ' "$T/$CASE/run.out" | sed 's/^first: //')
  [ "$first" = 8 ] || fail "expected initial pick to choose #8 (with #7 ended), got: $(cat "$T/$CASE/run.out")"
  python3 - "$ST/state.db" <<'PY' || fail "could not delete pick index"
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("DROP TABLE IF EXISTS pickhist")
con.execute("DROP TABLE IF EXISTS pickmeta")
con.commit()
con.close()
PY
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; i=$(cat "$STUB/issues.json")
    echo "second: $(upnext "$i" | jq -r ".[0].number // empty")"'
  local out; out=$(cat "$T/$CASE/run.out")
  second=$(grep '^second: ' <<<"$out" | sed 's/^second: //')
  [ "$second" = 8 ] || fail "after deleting pick index, expected #8 again, got: $out"
  ! grep -q 'rebuilt the .* pick index' <<<"$out" || fail "the record server ran the retired index reader: $out"
}

# A pick must see an external append to the retried file without rebuilding an index.
t_pickhistdrift() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  : > "$ST/retried.jsonl" || fail "could not create retried.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'i=$(cat "$STUB/issues.json"); echo "before: $(upnext "$i" retried | jq -c "map(.number)")"'
  grep -qx 'before: \[\]' "$T/$CASE/run.out" || fail "expected empty retried queue before edit: $(cat "$T/$CASE/run.out")"
  # External append bypassing stdb append retried.
  jq -cn '{card: "c20260101T000000-main-8", issue: 8, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/retried.jsonl" || fail "could not append retried.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'i=$(cat "$STUB/issues.json"); echo "after: $(upnext "$i" retried | jq -c "map(.number)")"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'after: \[8\]' <<<"$out" || fail "expected retried queue to include #8 after external append: $out"
  ! grep -q 'rebuilt the retried pick index' <<<"$out" || fail "the pick still ran the old index reader: $out"
}

# Bug it catches (E1): when cX's start (replaces, no plan) and grown (filed + slices[].files) lines moved to
# retried.jsonl, pickhist dropped grown.slices[].files, start.time, start.handed, and start.step, so testpick()
# picked D (Depends on: #101) while its replacement slice #102 was still open.
t_pickhistretrieddeps() {
  setup '[]'
  jq -cn '{card: "cX", issue: 7, step: "start", time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", replaces: [{n: 101, files: ["a.sh"], open: true}]},
    {card: "cX", issue: 7, step: "grown", time: "2026-11-01T00:00:02Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", grown: {filed: [102], slices: [{files: ["a.sh"]}]}}' > "$ST/retried.jsonl" \
    || fail "could not write retried.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "D", title: "d", body: "Do d.\n\nDepends on: #101"}]}' > "$ST/testactions/cards.json" \
    || fail "could not write testactions/cards.json"
  printf '[%s]' "$(issue 102 2026-01-01)" > "$T/$CASE/iss102" || fail "could not write iss102"
  printf '[%s]' "$(issue 104 2026-01-01)" > "$T/$CASE/iss104" || fail "could not write iss104"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; stdb pickindex retried rebuild > /dev/null || exit 1
    echo "open102: $(TCPROBE=id testpick "$(cat "$T/$CASE/iss102")")"
    echo "open104: $(TCPROBE=id testpick "$(cat "$T/$CASE/iss104")")"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'open102: ' <<<"$out" && grep -q '^open104: c:D ' <<<"$out" \
    || fail "testpick with retried replaces/grown lines did not hold D on #102 or allow D on #104 (exit $RC): $out"
}

# Bug it catches (E6): with main red and lanes enabled, cardsseen() opened archive/ended.jsonl, redpick() read
# stdb ask lines retried for .was, and partshut() checked retried ids with stdb ask lines retried | grep.
t_pickhistredunreadable() {
  setup "[$(issue 7 2026-01-01)]"
  loop control cap 2 > /dev/null && loop control lanes '[["red"],["issue"]]' > /dev/null || fail "could not set cap/lanes"
  mkdir -p "$ST/archive" "$ST/testactions" || fail "could not create dirs"
  jq -cn '{card: "c20260101T000000-main-0", issue: 0, step: "landed", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: ""}' > "$ST/archive/ended.jsonl" || fail "could not write ended.jsonl"
  jq -cn '{card: "c20260101T000001-main-0", issue: 0, step: "picked", time: "2026-01-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", mainRed: "deadbeef2"}' > "$ST/retried.jsonl" || fail "could not write retried.jsonl"
  jq -cn '{reds: [
    {sha: "deadbeef1", card: "c20260101T000000-main-0", cases: [{case: "a", file: "a.test.sh"}]},
    {sha: "deadbeef2", card: null, cases: [{case: "b", file: "b.test.sh"}]}
  ]}' > "$ST/mainred.json" || fail "could not write mainred.json"
  # Also include a shut sibling and an unpicked part waiting on it to exercise partshut() against retried.jsonl.
  jq -cn '{cards: [
    {id: "c20260101T000002-main-0", card: "c20260101T000002-main-0", title: "sib", body: "Sib."},
    {id: "c20260101T000003-main-0", card: null, title: "waiter", body: "Wait.\n\nDepends on: c20260101T000002-main-0"}
  ]}' > "$ST/testactions/cards.json" || fail "could not write testactions/cards.json"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; append "$(line c20260101T000002-main-0 0 picked ok "{\"title\":\"sib\",\"noIssue\":\"Card\"}")"
    append "$(line c20260101T000002-main-0 0 closed ok "{\"reason\":\"$SHUT\"}")"
    stdb pickindex all rebuild > /dev/null || exit 1'
  [ "$RC" = 0 ] || fail "could not seed records or build pick index: $(cat "$T/$CASE/run.out")"
  chmod 000 "$ST/retried.jsonl" "$ST/archive/ended.jsonl" || fail "could not chmod history files"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; cd "$R" || exit 8
    echo "seen: $(printf "c20260101T000000-main-0\nc_missing\n" | cardsseen)"
    echo "probe: $(REDPROBE=1 redpick)"
    echo "pick: $(locked redpick)"
    echo "was: $(jq -c ".reds[] | select(.sha == \"deadbeef2\") | .was // []" "$MAINRED")"
    partshut "$(jq -c .cards "$TACARDS")" "$(stdb ask issue cards 0)" > /dev/null
    echo "partshut: $(stdb ask issue cards 0 | jq -sc "map(select(.step == \"blocked\") | .waitsOn)")"'
  local out rc_in=$RC
  out=$(cat "$T/$CASE/run.out")
  chmod 600 "$ST/retried.jsonl" "$ST/archive/ended.jsonl" || :
  [ "$rc_in" = 0 ] || fail "red/partshut failed with unreadable history files (exit $rc_in): $out"
  ! grep -qiE 'Permission denied|PermissionError|rebuilt the' <<<"$out" || fail "tried to open unreadable history files: $out"
  grep -qx 'seen: \["c20260101T000000-main-0"\]' <<<"$out" || fail "cardsseen missed archived card: $out"
  grep -qx 'probe: red' <<<"$out" || fail "REDPROBE redpick did not return red: $out"
  grep -q '^pick: c.* 0 false$' <<<"$out" || fail "redpick did not pick fix card: $out"
  grep -q '^was: \[.*"c20260101T000001-main-0"' <<<"$out" || fail "redpick missed retried mainRed card in .was: $out"
  grep -qx 'partshut: \["c20260101T000002-main-0"\]' <<<"$out" || fail "partshut did not block waiting part: $out"
}

# Bug it catches (E7): qended() replaced archive/ended.jsonl without updating pickhist/pickmeta, so the next pick
# logged a rebuild after the engine's own write.
t_pickhistqended() {
  setup '[]'
  mkdir -p "$ST/archive" "$T/$CASE/q" || fail "could not create dirs"
  jq -cn '{card: "c1", issue: 1, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' > "$ST/archive/ended.jsonl" || fail "could not write ended.jsonl"
  jq -cn '{record: ({card: "c1", issue: 1, step: "landed", time: "2026-01-01T00:05:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: ""} | tojson)}' > "$T/$CASE/q/cards-2026-01" || fail "could not write q file"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CONVEYOR_STDB_DIRECT=1; . "$HERE/lib/qsplit.sh" || exit 1
    stdb pickindex ended rebuild > /dev/null 2>&1 || exit 1
    qended "$T/$CASE/q/cards-2026-01" || exit 1
    echo "rows: $(stdb ask pickhist ended | jq -sc "map(.step)")"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] || fail "qended test failed (exit $RC): $out"
  ! grep -q 'rebuilt the ended pick index' <<<"$out" || fail "qended left ended pick index stale and triggered rebuild: $out"
  grep -qx 'rows: \["picked","landed"\]' <<<"$out" || fail "pickhist ended did not include put-back landed record: $out"
}
