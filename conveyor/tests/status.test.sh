#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Focused tests for standalone `conveyor.sh status [--json]`: local-only execution (no Foreman, model calls, gh calls,
# or background snapshot writer), loop states (running, paused with pauseUntil, machine pause, paused by guard weekly
# and 5-hour, paused by daily limit, stopped, unreadable control record), belt cards, cap usage, queue counts,
# unpushed landings, Needs you items, cached usage guard percentages, and live overlay on an existing snapshot.json.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline()

st_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
st_future() { date -u -d "+$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
st_past() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }

st_ctl_patch() { # <jq filter> [jq args...]
  local f=$1; shift
  jq -c "$@" "$f" "$ST/control.json" > "$ST/control.json.new" && mv -f "$ST/control.json.new" "$ST/control.json" \
    || fail "could not update control.json"
}

st_no_gh() { # install a failing gh stub that logs every invocation into $T/$CASE/gh-calls
  mkdir -p "$T/$CASE/nogh"
  # stub: fail and record if status ever invokes gh
  printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\nexit 99\n' "$T/$CASE" > "$T/$CASE/nogh/gh"
  chmod +x "$T/$CASE/nogh/gh"
  PATH=$T/$CASE/nogh:$PATH
}

st_set_loop() { # <commit>
  local started
  started=$(p_started $$) || fail "p_started failed"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$1" \
    '{pid: $p, started: $s, commit: $c}' > "$ST/loop.json" || fail "could not write loop.json"
}

st_seed_issues() { # <issues json>
  mkdir -p "$ST/snapgh"
  printf '%s\n' "$1" > "$ST/snapgh/issues" || fail "could not write snapgh/issues"
  # stub: snapgh cache marker file (not an executable gh stub)
  printf 'true\n' > "$ST/snapgh/gh"
  printf 'true\n' > "$ST/snapgh/ghreach"
  printf '\n' > "$ST/snapgh/ghwhy"
}

st_add_rec() { # <jq args...> <jq filter>
  jq -cn "$@" >> "$ST/cards.jsonl" || fail "could not append card record"
}

# Bug caught: status without a pre-built snapshot.json failed, called gh/models, miscounted ready/waiting/held queue
# items or unpushed commits, dropped active belt card fields or cached 5h/weekly guard readings, or missed Needs you reasons.
t_statusbasic() {
  local issues sha now step_at reset_w reset_5 out_json out_txt rc err=$T/$CASE/err
  setup '[]'
  st_no_gh
  now=$(st_now)
  step_at=$(st_past 125)
  reset_w=$(st_future 86400)
  reset_5=$(st_future 7200)
  issues=$(jq -cn '[
    {number: 10, title: "Active card title", body: "", labels: [{name: "P1"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null},
    {number: 11, title: "Ready issue", body: "", labels: [{name: "P2"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null},
    {number: 12, title: "Waiting issue", body: "Depends on: #11", labels: [{name: "P2"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null},
    {number: 13, title: "Held issue", body: "", labels: [{name: "P2"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null}
  ]')
  st_seed_issues "$issues"
  st_ctl_patch '.cap = 4 | .guard = 98 | .guard5h = 80 | .held = [13] | .rules.push = false'

  # Unpushed commit on default branch plus landed card record matching its sha
  git -C "$R" commit -q --allow-empty -m 'unpushed landing' || fail "commit failed"
  sha=$(git -C "$R" rev-parse HEAD) || fail "rev-parse failed"
  st_set_loop "$sha"

  # Active belt card #10 (with live record), blocked card #14, and landed unpushed card #16
  local c_act=c20261221T010000-main-10 c_blk=c20261221T005000-main-14 c_land=c20261221T004000-main-16
  st_add_rec --arg c "$c_act" --arg t "$step_at" \
    '{card: $c, issue: 10, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Active card title", lane: 1, cardKind: "issue"}'
  st_add_rec --arg c "$c_act" --arg t "$step_at" \
    '{card: $c, issue: 10, step: "brief", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}'
  mkdir -p "$T/$CASE/cards"
  jq -cn --arg c "$c_act" --arg t "$step_at" --arg l "$now" \
    '{step: "build", at: $t, last: $l, model: "claude-opus-5-5", effort: "medium", turns: 3, action: "editing"}' \
    > "$T/$CASE/cards/$c_act.live"

  st_add_rec --arg c "$c_blk" --arg t "$step_at" \
    '{card: $c, issue: 14, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Broken card", lane: 2, cardKind: "issue"}'
  st_add_rec --arg c "$c_blk" --arg t "$now" \
    '{card: $c, issue: 14, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "tests failed on CI"}'

  st_add_rec --arg c "$c_land" --arg t "$step_at" \
    '{card: $c, issue: 16, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Landed unpushed", lane: 1, cardKind: "issue"}'
  st_add_rec --arg c "$c_land" --arg t "$now" --arg s "$sha" \
    '{card: $c, issue: 16, step: "landed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: true}'

  # Cached weekly and 5-hour usage readings
  jq -cn --arg t "$now" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 42, resetsAt: $rw, fiveHourPct: 18, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"

  : > "$err"
  out_json=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status --json failed: rc=$rc err=$(cat "$err") out=$out_json"
  [ ! -e "$T/$CASE/gh-calls" ] || fail "status called gh: $(cat "$T/$CASE/gh-calls")"
  [ ! -e "$ST/snapshot.json" ] || fail "status created snapshot.json on a read-only call"

  jq -e --arg c "$c_act" --arg sha "$sha" '
    .loop.running == true
    and .loop.state == "running"
    and .loop.pauseUntil == null
    and .engine.loopCommit == $sha
    and .engine.commit == $sha
    and .cap.max == 4
    and .cap.used == 1
    and (.belt | length == 1)
    and (.belt[0] | .card == $c and .issue == 10 and .step == "build" and .model == "m" and .title == "Active card title" and (.elapsedSec | type == "number" and . >= 0))
    and .queue.ready == 1
    and .queue.waiting == 1
    and .queue.held == 1
    and .queue.openKnown == true
    and .unpushedCount == 1
    and .needsYou.count == 1
    and (.needsYou.items[0] | .kind == "blocked" and .issue == 14 and (.reason | contains("tests failed on CI")))
    and .guard.weeklyPct == 42
    and .guard.weeklyAt == 98
    and .guard.fiveHourPct == 18
    and .guard.fiveHourAt == 80
  ' <<<"$out_json" >/dev/null || fail "status --json mismatch: $out_json"

  : > "$err"
  out_txt=$(loop status 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status text failed: rc=$rc err=$(cat "$err") out=$out_txt"
  grep -qF 'loop running, running' <<<"$out_txt" || fail "text missing loop state: $out_txt"
  grep -qF 'cap: 1/4' <<<"$out_txt" || fail "text missing cap 1/4: $out_txt"
  grep -qF 'weekly 42% (limit 98%)' <<<"$out_txt" || fail "text missing weekly guard: $out_txt"
  grep -qF '5h 18% (limit 80%)' <<<"$out_txt" || fail "text missing 5h guard: $out_txt"
  grep -qF 'queue: 1 ready, 1 waiting, 1 held; unpushed: 1' <<<"$out_txt" || fail "text missing queue/unpushed: $out_txt"
  grep -qF '#10 [build]' <<<"$out_txt" || fail "text missing belt card: $out_txt"
  grep -qF 'm Active card title' <<<"$out_txt" || fail "text missing model/title: $out_txt"
  grep -qF 'needs you: 1' <<<"$out_txt" || fail "text missing needs you count: $out_txt"
  grep -qF 'tests failed on CI' <<<"$out_txt" || fail "text missing blocked reason: $out_txt"
}

# Bug caught: status misreported paused (with pauseUntil or machine pause), unreadable host.json (E3),
# paused by guard (weekly or 5h), paused by daily limit, stopped, or an unreadable control record (E4).
t_statusstates() {
  local now pu mpu reset_w reset_5 out txt err=$T/$CASE/err rc host_file
  setup '[]'
  st_no_gh
  st_seed_issues '[]'
  now=$(st_now)
  pu=$(st_future 3600)
  mpu=$(st_future 1800)
  reset_w=$(st_future 86400)
  reset_5=$(st_future 7200)
  host_file=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
  mkdir -p "${host_file%/*}"

  # 1. paused with pauseUntil + machine paused with machinePauseUntil
  st_ctl_patch '.mode = "pause" | .pauseUntil = $pu' --arg pu "$pu"
  jq -cn --arg pu "$mpu" '{mode: "pause", pauseUntil: $pu}' > "$host_file"
  out=$(loop status --json) || fail "status paused failed"
  jq -e --arg pu "$pu" --arg mpu "$mpu" '
    .loop.state == "paused" and .loop.pauseUntil == $pu
    and .loop.machinePaused == true and .loop.machinePauseUntil == $mpu
  ' <<<"$out" >/dev/null || fail "paused/machinePause mismatch: $out"
  rm -f "$host_file"

  # 2. paused by weekly guard
  st_ctl_patch '.mode = "run" | .pauseUntil = null | .guard = 90 | .guard5h = 80'
  jq -cn --arg t "$now" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 95, resetsAt: $rw, fiveHourPct: 20, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"
  out=$(loop status --json) || fail "status weekly guard failed"
  jq -e '.loop.state == "paused by guard" and (.loop.guardHold | contains("95% of 90%")) and .guard.weeklyPct == 95 and .guard.fiveHourPct == 20' \
    <<<"$out" >/dev/null || fail "weekly guard mismatch: $out"

  # 3. paused by 5-hour guard (weekly below limit)
  jq -cn --arg t "$now" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 50, resetsAt: $rw, fiveHourPct: 85, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"
  out=$(loop status --json) || fail "status 5h guard failed"
  jq -e '.loop.state == "paused by guard" and (.loop.guardHold | contains("85% of 80%")) and .guard.weeklyPct == 50 and .guard.fiveHourPct == 85' \
    <<<"$out" >/dev/null || fail "5h guard mismatch: $out"

  # 4. paused by daily limit (today's spend >= 90% of dayusd)
  st_ctl_patch '.guard = 98 | .guard5h = null | .rules.dayusd = 10'
  jq -cn --arg t "$now" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 30, resetsAt: $rw, fiveHourPct: 10, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"
  usdline c20261221T011000-main-20 20 build 9.5 "$STUB/day.line" || fail "usdline failed"
  jq -c --arg t "$now" '.time = $t' "$STUB/day.line" >> "$ST/cards.jsonl" || fail "could not append priced step"
  out=$(loop status --json) || fail "status daily limit failed"
  jq -e '.loop.state == "paused by daily limit"' <<<"$out" >/dev/null \
    || fail "daily limit mismatch: $out"

  # 5. stopped
  st_ctl_patch '.mode = "stop" | .rules.dayusd = 0'
  out=$(loop status --json) || fail "status stopped failed"
  jq -e '.loop.state == "stopped"' <<<"$out" >/dev/null || fail "stopped mismatch: $out"

  # 6. unreadable control record: exits 1, preserves ctlread's error on stderr, and still reports state
  printf '{broken\n' > "$ST/control.json"
  : > "$err"
  out=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 1 ] || fail "status unreadable control should exit 1: rc=$rc err=$(cat "$err") out=$out"
  grep -qF 'is not a whole control record' "$err" || fail "status unreadable control dropped ctlread reason: $(cat "$err")"
  grep -qF 'nothing is picked while it stands' "$err" || fail "status unreadable control dropped ctlread guidance: $(cat "$err")"
  jq -e '.loop.state == "control record unreadable"' <<<"$out" >/dev/null \
    || fail "unreadable control mismatch: $out"

  # 7. host.json that does not read as one object (two objects pass paths.sh, fail mhost()):
  # uses mhost() so machinePaused is null (not false) and machineHostUnread is true
  rm -f "$ST/control.json"
  printf '{}\n{}\n' > "$host_file"
  : > "$err"
  out=$(loop status --json 2>"$err"); rc=$?
  txt=$(loop status 2>"$err") || { rm -f "$host_file"; fail "status text unreadable host failed: $(cat "$err")"; }
  rm -f "$host_file"
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status unreadable host failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.loop.machinePaused == null and .loop.machineHostUnread == true and .loop.machinePauseUntil == null' <<<"$out" >/dev/null \
    || fail "unreadable host mismatch: $out"
  grep -qF 'host file unreadable (picks stopped)' <<<"$txt" || fail "text missing unreadable host warning: $txt"

  # Suppressing the duplicate host warning also hid invalid update settings in a readable file.
  printf '{"updates":{"channel":"stable"}}\n' > "$host_file"
  out=$(loop status --json 2>"$err"); rc=$?
  rm -f "$host_file"
  [ "$rc" = 0 ] && jq -e '.loop.machineHostUnread == false' <<<"$out" >/dev/null \
    && grep -qF 'updates.channel must be releases or main, got "stable"' "$err" \
    || fail "status lost the invalid channel error: rc=$rc err=$(cat "$err") out=$out"
}

# Bug caught: status spawned a background snapshot writer when snapshot.json was stale, showed stale pauseUntil/guard
# or missed a newly blocked card from recordsNow, or accepted invalid CLI arguments.
t_statuskept() {
  local now past pu reset_w reset_5 snap_t out err=$T/$CASE/err rc
  setup '[]'
  st_no_gh
  now=$(st_now)
  past=$(st_past 60)
  pu=$(st_future 3600)
  reset_w=$(st_future 86400)
  reset_5=$(st_future 7200)
  st_seed_issues '[]'
  st_ctl_patch '.cap = 3 | .guard = 98 | .guard5h = 80'
  jq -cn --arg t "$past" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 10, resetsAt: $rw, fiveHourPct: 5, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"
  loop snapshot --fresh > /dev/null || fail "initial snapshot failed"
  [ -s "$ST/snapshot.json" ] || fail "missing snapshot.json"
  printf -v snap_t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 120))
  touch -t "$snap_t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "touch snapshot failed"

  # E1: A newer full export hid the feed's next failed live build.
  cp "$ST/snapshot.json" "$ST/snapshot.live.json" || fail "seed live snapshot"
  TZ=UTC touch -t 202001010000 "$ST/snapshot.live.json" || fail "date live snapshot"
  printf '%s\n' '{"since":"2020-01-01T00:00:00Z","error":"feed timed out"}' > "$ST/snapshot.live.json.failed"

  # Mutate control.json, limit.jsonl, and cards.jsonl after snapshot.json
  st_ctl_patch '.mode = "pause" | .pauseUntil = $pu' --arg pu "$pu"
  jq -cn --arg t "$now" --arg rw "$reset_w" --arg r5 "$reset_5" \
    '{time: $t, pct: 55, resetsAt: $rw, fiveHourPct: 33, fiveHourResetsAt: $r5}' > "$ST/limit.jsonl"
  st_add_rec --arg t "$now" \
    '{card: "c20261221T012000-main-30", issue: 30, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Late block", lane: 1, cardKind: "issue"}'
  st_add_rec --arg t "$now" \
    '{card: "c20261221T012000-main-30", issue: 30, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "late failure"}'

  rm -f "$T/$CASE/gh-calls"
  local before_mtime after_mtime
  read -r before_mtime _ < <(p_mtimes "$ST/snapshot.json")
  out=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status on kept snapshot failed: rc=$rc err=$(cat "$err") out=$out"
  [ ! -e "$ST/snapshot.json.log" ] || fail "status spawned a background snapshot writer"
  [ ! -e "$T/$CASE/gh-calls" ] || fail "status called gh on kept snapshot"
  read -r after_mtime _ < <(p_mtimes "$ST/snapshot.json")
  [ "$after_mtime" = "$before_mtime" ] \
    || fail "status modified snapshot.json"
  jq -e --arg pu "$pu" '
    .loop.state == "paused"
    and .loop.pauseUntil == $pu
    and .guard.weeklyPct == 55
    and .guard.fiveHourPct == 33
    and .recordsNewer == true
    and .snapshotFailed == {since:"2020-01-01T00:00:00Z", error:"feed timed out"}
    and ([.belt[] | select(.issue == 30)] | length == 0)
    and .needsYou.count == 1
    and (.needsYou.items[0] | .kind == "blocked" and .issue == 30 and (.reason | contains("late failure")))
  ' <<<"$out" >/dev/null || fail "kept snapshot overlay mismatch: $out"
  out=$(loop status) || fail "status after feed failure failed"
  grep -Eq '^snapshot: [0-9]+m old, build failed: feed timed out$' <<<"$out" \
    || fail "status hid the feed failure or used the old live snapshot age: $out"

  # Bad args exit 2 on stderr
  local bad
  for bad in 'extra' '--bogus'; do
    : > "$err"
    out=$(loop status "$bad" 2>"$err"); rc=$?
    [ "$rc" = 2 ] && [ -z "$out" ] && grep -qF 'usage: conveyor.sh status [--json]' "$err" \
      || fail "status $bad should exit 2 on stderr: rc=$rc out=$out err=$(cat "$err")"
  done
}

# Bug caught (E1): status dropped Needs-you kinds defined in .claude/scripts/dashboard_needs.json (tests/mainTest,
# including when mainTest.issue is null or 0, engines, testRules, prices, unserved, pick), or emitted empty prices /
# zero-count unserved items.
t_statusneeds() {
  local out snap_t err=$T/$CASE/err rc
  setup '[]'
  st_no_gh
  st_seed_issues '[]'
  loop snapshot --fresh > /dev/null || fail "initial snapshot failed"
  jq -c '
    .mainTest = {issue: 42, cases: ["t_foo", "t_bar"]}
    | .needsYou.engine = {commit: "deadbeef1234", reason: "pin mismatch"}
    | .needsYou.testRules = {matched: 20, cap: 5}
    | .needsYou.prices = {models: ["claude-no-price"]}
    | .needsYou.pick = [{reason: "pick drift"}]
    | .queue.unserved = [{kind: "test", count: 2}, {kind: "heal", count: 0}]
  ' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "could not patch snapshot.json"
  printf -v snap_t '%(%Y%m%d%H%M.%S)T' "$(date +%s)"
  touch -t "$snap_t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "touch snapshot failed"

  : > "$err"
  out=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status needs failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '
    .needsYou.count == 6
    and any(.needsYou.items[]; .kind == "tests" and .issue == 42 and (.reason | contains("t_foo, t_bar")))
    and any(.needsYou.items[]; .kind == "engines" and (.reason | contains("deadbeef1234") and contains("pin mismatch")))
    and any(.needsYou.items[]; .kind == "testRules" and (.reason | contains("20") and contains("5")))
    and any(.needsYou.items[]; .kind == "prices" and (.reason | contains("claude-no-price")))
    and any(.needsYou.items[]; .kind == "unserved" and (.reason | contains("test") and contains("2")))
    and (any(.needsYou.items[]; .kind == "unserved" and (.reason | contains("heal"))) | not)
    and any(.needsYou.items[]; .kind == "pick" and (.reason | contains("pick drift")))
  ' <<<"$out" >/dev/null || fail "status needs mismatch: $out"

  # Empty prices.models must produce no prices item
  jq -c '.needsYou.prices = {models: []}
    | .needsYou.engine = {packNotice:true, reason:"Conveyor ignores .review.future"}' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
    && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "could not clear prices"
  out=$(loop status --json 2>"$err") || fail "status empty prices failed: $(cat "$err")"
  jq -e '.needsYou.count == 5 and (any(.needsYou.items[]; .kind == "prices") | not)' <<<"$out" >/dev/null \
    || fail "empty prices should emit no item: $out"
  jq -e 'any(.needsYou.items[]; .kind == "engines" and .reason == "Conveyor ignores .review.future")' <<<"$out" >/dev/null \
    || fail "status called a pack notice a refused update: $out"

  # Bug caught: mainTest with issue null or 0 (before an issue is filed) must still emit a tests item
  local no_iss expect
  for no_iss in null 0; do
    expect='the whole test fails on main (no issue filed): t_foo, t_bar'
    jq -c --argjson iss "$no_iss" '.mainTest = {issue: $iss, cases: ["t_foo", "t_bar"]}' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
      && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "could not set mainTest.issue=$no_iss"
    out=$(loop status --json 2>"$err") || fail "status mainTest.issue=$no_iss failed: $(cat "$err")"
    jq -e --argjson iss "$no_iss" --arg reason "$expect" '
      .needsYou.count == 5
      and any(.needsYou.items[]; .kind == "tests" and .issue == $iss and .reason == $reason)
    ' <<<"$out" >/dev/null || fail "mainTest.issue=$no_iss dropped or misformatted tests item: $out"
  done
}

# Bug caught (E2): an issue forced past its dependencies appeared in both queue.order and queue.waiting, so status
# double-counted it as both ready and waiting instead of ready only (matching board.js x.forced !== true).
t_statusforced() {
  local issues out_json out_txt err=$T/$CASE/err rc
  setup '[]'
  st_no_gh
  issues=$(jq -cn '[
    {number: 11, title: "Dep issue", body: "", labels: [{name: "P2"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null},
    {number: 12, title: "Forced issue", body: "Depends on: #11", labels: [{name: "P2"}], milestone: null, createdAt: "2026-12-01T00:00:00Z", authorAssociation: "OWNER", stateReason: null}
  ]')
  st_seed_issues "$issues"
  st_ctl_patch '.depGuard = false | .forced = [12]'

  : > "$err"
  out_json=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status forced failed: rc=$rc err=$(cat "$err") out=$out_json"
  jq -e '.queue.ready == 2 and .queue.waiting == 0 and .queue.held == 0' <<<"$out_json" >/dev/null \
    || fail "forced issue double-counted: $out_json"

  out_txt=$(loop status 2>"$err") || fail "status forced text failed: $(cat "$err")"
  grep -qF 'queue: 2 ready, 0 waiting, 0 held' <<<"$out_txt" || fail "forced text mismatch: $out_txt"
}

# Bug caught: conveyor status dropped cached remoteCi or invoked gh when printing CI state offline.
t_statusremoteci() {
  local sha out_json out_txt err=$T/$CASE/err rc
  setup '[]'
  st_no_gh
  st_seed_issues '[]'
  tune '.push.ci = ["Gate"]'
  sha=$(git -C "$R" rev-parse HEAD) || fail "rev-parse failed"
  # Cached red CI in snapgh/ci.
  jq -cn --arg s "$sha" '{mode: "on", sha: $s, names: ["Gate"], state: "red",
    reason: "Gate (ci: failure)", url: "https://github.com/o/r/runs/77", checks: [], unpushed: 1}' > "$ST/snapgh/ci"
  : > "$err"
  out_json=$(loop status --json 2>"$err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] || fail "status remoteCi json failed: rc=$rc err=$(cat "$err")"
  [ ! -e "$T/$CASE/gh-calls" ] || fail "status called gh: $(cat "$T/$CASE/gh-calls")"
  jq -e --arg s "$sha" '.remoteCi.mode == "on" and .remoteCi.sha == $s and .remoteCi.state == "red" and .remoteCi.unpushed == 1' \
    <<<"$out_json" >/dev/null || fail "status --json remoteCi mismatch: $out_json"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi text failed: $(cat "$err")"
  [ ! -e "$T/$CASE/gh-calls" ] || fail "status text called gh: $(cat "$T/$CASE/gh-calls")"
  grep -qF "remote ci: red on ${sha:0:12}: Gate (ci: failure) (1 unpushed) (https://github.com/o/r/runs/77)" <<<"$out_txt" \
    || fail "status text remote ci mismatch: $out_txt"
  # Stale cached off feed with push.ci configured and pushCi unset reports unknown (never contradicts push.ci).
  printf '%s\n' '{"mode":"off"}' > "$ST/snapgh/ci"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi stale off text failed: $(cat "$err")"
  grep -qF 'remote ci: unknown' <<<"$out_txt" || fail "status text stale off mismatch: $out_txt"
  # control push-ci off reports off (local only) even while cached ci feed holds red.
  jq -cn --arg s "$sha" '{mode: "on", sha: $s, names: ["Gate"], state: "red",
    reason: "Gate (ci: failure)", url: "https://github.com/o/r/runs/77", checks: [], unpushed: 1}' > "$ST/snapgh/ci"
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi off text failed: $(cat "$err")"
  grep -qF 'remote ci: off (local only)' <<<"$out_txt" || fail "status text off mismatch: $out_txt"
  loop control push-ci default >/dev/null || fail "control push-ci default failed"
  # Corrupt cached feed prints unavailable with its reason, never "(no push yet)" (E5).
  printf '{not json\n' > "$ST/snapgh/ci"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi corrupt text failed: $(cat "$err")"
  grep -qF 'remote ci: unavailable: cached CI feed is malformed' <<<"$out_txt" \
    || fail "status text corrupt ci mismatch: $out_txt"
  # Missing ci feed with push.ci configured reports unknown (never green).
  rm -f "$ST/snapgh/ci"
  out_json=$(loop status --json 2>"$err") || fail "status remoteCi missing failed: $(cat "$err")"
  jq -e '.remoteCi.mode == "unknown" and .remoteCi.state == "unknown"' <<<"$out_json" >/dev/null \
    || fail "status missing ci feed did not report unknown: $out_json"
  # Saved snapshot with red remoteCi is immediately overridden when control.pushCi is toggled off (E3).
  jq -cn --arg s "$sha" '{time: "2026-12-30T12:00:00Z", remoteCi: {mode: "on", sha: $s, names: ["Gate"], state: "red",
    reason: "Gate (ci: failure)", url: "https://github.com/o/r/runs/77", checks: [], unpushed: 0}, packPushCi: ["Gate"]}' > "$ST/snapshot.json"
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi live off override failed: $(cat "$err")"
  grep -qF 'remote ci: off (local only)' <<<"$out_txt" || fail "status did not overlay live pushCi=false: $out_txt"
  # Saved snapshot with off remoteCi is immediately overridden when control.pushCi is toggled on (E3).
  jq -cn '{time: "2026-12-30T12:00:00Z", remoteCi: {mode: "off"}, packPushCi: ["Gate"]}' > "$ST/snapshot.json"
  loop control push-ci on >/dev/null || fail "control push-ci on failed"
  out_txt=$(loop status 2>"$err") || fail "status remoteCi live on override failed: $(cat "$err")"
  grep -qF 'remote ci: unknown (remote CI status has not been collected yet)' <<<"$out_txt" \
    || fail "status did not overlay live pushCi=true over stale off: $out_txt"
  # Saved snapshot with packPushCi: null does not crash jq under push-ci on or default (E7).
  jq -cn '{time: "2026-12-30T12:00:00Z", remoteCi: {mode: "unconfigured"}, packPushCi: null}' > "$ST/snapshot.json"
  loop control push-ci on >/dev/null || fail "control push-ci on failed"
  out_json=$(loop status --json 2>"$err") || fail "status remoteCi null packPushCi with push-ci on failed: $(cat "$err")"
  jq -e '.remoteCi.mode == "unknown" and .remoteCi.state == "unknown" and (.remoteCi.reason | contains("neither control.pushChecks nor .conveyor/project.json push.ci is set"))' \
    <<<"$out_json" >/dev/null || fail "status null packPushCi push-ci on mismatch: $out_json"
  # Bug caught (E4): control.pushChecks set with null packPushCi still gave "sets no push.ci" or unconfigured.
  loop control push-checks Build >/dev/null || fail "control push-checks Build failed"
  out_json=$(loop status --json 2>"$err") || fail "status remoteCi pushChecks with push-ci on failed: $(cat "$err")"
  jq -e '.remoteCi.mode == "unknown" and .remoteCi.state == "unknown" and .remoteCi.reason == "remote CI status has not been collected yet"' \
    <<<"$out_json" >/dev/null || fail "status pushChecks push-ci on mismatch: $out_json"
  loop control push-ci default >/dev/null || fail "control push-ci default failed"
  out_json=$(loop status --json 2>"$err") || fail "status remoteCi pushChecks with push-ci default failed: $(cat "$err")"
  jq -e '.remoteCi.mode == "unknown" and .remoteCi.state == "unknown" and .remoteCi.reason == "remote CI status has not been collected yet"' \
    <<<"$out_json" >/dev/null || fail "status pushChecks push-ci default mismatch: $out_json"
  loop control push-checks clear >/dev/null || fail "control push-checks clear failed"
  jq -cn '{time: "2026-12-30T12:00:00Z", remoteCi: {mode: "off"}, packPushCi: null}' > "$ST/snapshot.json"
  out_json=$(loop status --json 2>"$err") || fail "status remoteCi null packPushCi with push-ci default failed: $(cat "$err")"
  jq -e '.remoteCi == {mode: "unconfigured"}' <<<"$out_json" >/dev/null \
    || fail "status null packPushCi push-ci default mismatch: $out_json"
  rm -f "$ST/snapshot.json"
}
