#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `control release --plain`, the Board's Order first release, and `control hold --released`, its Undo's
# hold (control(), lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdcard()

# A Foreman released work across a running card's staged change, unseen in its issue.
t_releaseoverlap() {
  local out answer issues
  issues=$(jq -cs '.[0].title = "Edit a.txt"' <(issue 5 2026-01-01) <(issue 7 2026-01-02))
  setup "$issues"
  fx_wt 'echo changed > a.txt' a.txt base
  landed 7 | jq -c '.card = "c7" | .step = "worktree"' > "$ST/cards.jsonl"
  loop control hold 5 || fail "hold 5"
  local -x CONVEYOR_FOREMAN=1
  out=$(loop control release 5 2>&1) && fail "released over a staged change"
  [[ $out == *'#7 (c7) (running)'*a.txt*'Beside: #N'*'Depends on: #N'*'needs the result of #N'*'same lines or function'* ]] || fail "missing overlap or wait rule: $out"
  jq -e '.held == [5]' "$ST/control.json" || fail "refusal dropped the hold"
  for answer in 'Beside: #7 ' 'Depends on: #7' 'Beside: #7 Separate sections'; do
    jq --arg a "$answer" '.[0].body = $a' <<<"$issues" > "$STUB/issues.json"
    if [[ $answer == 'Beside: #7 ' ]]; then
      out=$(loop control release 5 2>&1) && fail "accepted Beside without a reason"
      [[ $out == *'line 1'*'Beside:'* ]] || fail "missing line: $out"
    else
      out=$(loop control release 5 2>&1) || fail "refused $answer: $out"
      if [[ $answer == Depends* ]]; then
        [[ $out == *'#5 waits for #7.'*'Beside: #7 <reason>'* ]] || fail "missing wait on running issue: $out"
      fi
      jq -e '.held == []' "$ST/control.json" || fail "still held after $answer"
      loop control hold 5 || fail "hold 5 again"
    fi
  done
  landed 7 | jq -c '.card = "missing" | .step = "worktree"' > "$ST/cards.jsonl"
  out=$(loop control release 5 2>&1) && fail "ignored an unreadable worktree"
  [[ $out == *missing* ]] || fail "missing card not named: $out"
}

# A card without an issue offered only issue numbers as answers and rejected Beside with its ID.
t_releasecardid() {
  local card=c20261201T000001-t-0 out issues CARDS
  issues=$(issue 5 2026-01-01 | jq -c '[.body = "a.txt"]')
  setup "$issues"
  usdcard 0 "$card"
  loop control hold 5 || fail "hold 5"
  local -x CONVEYOR_FOREMAN=1
  out=$(loop control release 5 2>&1) && fail "ignored a card without an issue"
  [[ $out == *"$card"*a.txt*'Depends on: <card id>'*'Beside: <card id> <reason>'* ]] || fail "no card answers: $out"
  jq --arg c "$card" '.[0].body += ("\nBeside: " + $c + " Separate sections")' <<<"$issues" > "$STUB/issues.json"
  loop control release 5 || fail "Beside refused the card ID"
}

# A closed issue silently lost its named files before the first edit. Later edits must still block overlaps.
t_releaseclosed() {
  local out
  setup "$(jq -cs '.[0].title = "Edit a.txt" | .[1].title = "Edit a.test.sh"' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02))"
  issue 7 2026-01-01 | jq '[.body = "Edit a.txt"]' > "$STUB/closed-issues.json"
  fx_wt : a.txt base
  landed 7 | jq -c '.card = "c7" | .step = "worktree"' > "$ST/cards.jsonl"
  loop control hold 5 6 || fail "hold 5 6"
  local -x CONVEYOR_FOREMAN=1
  out=$(loop control release 5 2>&1) || fail "closed #7 stopped the release before any edit: $out"
  [[ $out == *'running card c7'*'#7'*'open issue list'*'Only worktree changes'* ]] || fail "silent partial comparison: $out"
  loop control hold 5 || fail "hold 5 again"
  echo changed > "$FXWT/a.txt"
  loop control release 6 || fail "closed #7 blocked an unrelated release"
  out=$(loop control release 5 2>&1) && fail "ignored running card of closed #7"
  [[ $out == *'#7 (c7) (running)'*a.txt* ]] || fail "missing overlap: $out"
}

# Held peers in one release escaped comparison. An open peer can already depend on this issue.
t_releasepeers() {
  local out issues
  issues=$(jq -cs 'map(.body = "Edit `a.test.sh`.") | .[2].body = "guide.md"' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03))
  setup "$issues"
  fx_wt : guide.md page
  loop control hold 5 6 7 || fail "hold peers"
  local -x CONVEYOR_LANE=research
  out=$(loop control release 5 6 2>&1) && fail "released overlapping peers"
  [[ $out == *'#5 and #6 (same release)'*a.test.sh* ]] || fail "batch: $out"
  loop control release 6 || fail "held peer blocked release"
  out=$(loop control release 5 2>&1) && fail "ignored open peer"
  [[ $out == *'#6 (open)'*a.test.sh* ]] || fail "open peer: $out"
  jq '.[1].body += "\nDepends on: #5"' <<<"$issues" > "$STUB/issues.json"
  out=$(loop control release 5 7 2>&1) || fail "reverse dependency: $out"
  [[ $out == *'#7 was not compared'* ]] || fail "no page-only notice: $out"
}

# A landed peer still filing follow-ups blocked releases. A broken list must not look like an empty queue.
t_releaselist() {
  local out issues
  issues=$(jq -cs 'map(.title = "Change a.txt")' <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03))
  setup "$issues"
  loop control hold 5 || fail "hold 5"
  local -x CONVEYOR_FOREMAN=1
  jq '.[1].body = null' <<<"$issues" > "$STUB/issues.json"
  out=$(loop control release 5 2>&1) && fail "ignored an unreadable issue"
  [[ $out == *'open issue list'* ]] || fail "unreadable list not named: $out"
  echo "$issues" > "$STUB/issues.json"
  landed 6 > "$ST/cards.jsonl"
  landed 7 | jq -c '.filing = true' >> "$ST/cards.jsonl"
  loop control release 5 || fail "landed issue blocked release"
}

# The overlap check must not block the owner's release or a repair that other cards wait for.
t_releaseexceptions() {
  setup "$(jq -cs 'map(.body = "a.test.sh") | .[0].title = "Fix tests on main" | .[1].body += "\nRelease fix: 1.2.3"' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03) <(issue 8 2026-01-04))"
  loop control hold 5 6 7 || fail "hold repairs"
  mkdir -p "$T/$CASE/cards/release"
  echo '{"kind":"release","version":"1.2.3","state":"failed","fixes":[{"issue":6}]}' > "$T/$CASE/cards/release/run.json"
  CONVEYOR_FOREMAN=1 loop control release 5 6 || fail "blocked urgent repairs"
  loop control release 7 || fail "blocked Board release"
  jq -e '.held == []' "$ST/control.json" || fail "repairs or Board release still held"
}

# A bad picker row followed by a valid profile used to replace the host's saved holds.
t_releasebadapproval() {
  local out
  setup '[]'
  echo '{"source":"profile","held":["Keep"]}' | loop auto rulings || fail "could not store the profile"
  out=$(printf '%s\n' '{"source":"ask","question":[],"answer":"Yes"}' '{"source":"profile","held":[]}' |
    loop auto rulings 2>&1) && fail "accepted a malformed picker answer"
  [[ $out == *"line 1"* ]] || fail "missing picker line number: $out"
  out=$(printf '%s' '{"source":"profile","held":["Keep"' | loop auto rulings 2>&1) && fail "accepted a cut profile"
  [[ $out == *"line 1: invalid JSON"* ]] || fail "missing profile error: $out"
  jq -se 'length == 1 and .[0].held == ["Keep"]' "$ST/auto/rulings.jsonl" || fail "replaced the profile on error"
}

# Bug it catches: another tab queued #5 after the Board chose the batch `release --plain 5 6` and before the host read
# the record under its lock. The host skipped #5, but its line named 5 and 6, so the Board could not tell that this
# release did not release #5, and Undo of Order first held #5 again. The line names only the issues it released.
# It also names the time it dated them with: the Board read that time from a record read after the release, and when
# another tab had held and queued each issue of the batch again before that read, the Undo took that tab's time and
# held the issue again.
t_controlreleaseplainsaid() {
  local out c
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 6 >/dev/null || fail "hold 6 was refused"
  out=$(CONVEYOR_NOW=1767225600 loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6 failed: $out"
  [ "$out" = 'conveyor: control release --plain --at 2026-01-01T00:00:00Z 6: saved' ] \
    || fail "control release --plain 5 6, #5 not held and #6 held, printed '$out', not the line that names #6 alone and its time"
  [ "$(jq -c '[.held, .released["6"]]' "$c")" = '[[],"2026-01-01T00:00:00Z"]' ] \
    || fail "control release --plain 5 6 did not release #6 at the time its line names: $(cat "$c")"
  out=$(loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6, none held, failed: $out"
  [ "$out" = 'conveyor: control release --plain: saved' ] \
    || fail "control release --plain 5 6, none held, printed '$out', not the line that names no issue"
}

# Bug it catches: Undo of Order first held again each issue Order first released, by its number alone. Another tab
# held #5 and queued it again after that release, and the Undo held #5 again, undoing that Queue. `control hold
# --released <time>` holds again only the issues its record, read under the lock, does not hold and shows released at
# that time, and its line names those.
t_controlholdreleasedsaid() {
  local out c
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 5 6 >/dev/null || fail "hold 5 6 was refused"
  CONVEYOR_NOW=1767225600 loop control release --plain 5 6 >/dev/null || fail "release --plain 5 6 was refused"
  # The other tab: a hold of #5, then a Queue of #5, a few seconds later.
  loop control hold 5 >/dev/null || fail "hold 5 was refused"
  CONVEYOR_NOW=1767225609 loop control release 5 >/dev/null || fail "release 5 was refused"
  out=$(loop control hold --released 2026-01-01T00:00:00Z 5 6 2>&1) || fail "control hold --released 5 6 failed: $out"
  [ "$out" = 'conveyor: control hold --released 2026-01-01T00:00:00Z 6: saved' ] \
    || fail "control hold --released 2026-01-01T00:00:00Z 5 6, #5 queued again since, printed '$out', not the line that names #6 alone"
  [ "$(jq -c '[.held, .released["5"]]' "$c")" = '[[6],"2026-01-01T00:00:09Z"]' ] \
    || fail "control hold --released 2026-01-01T00:00:00Z 5 6 did not hold #6 alone: $(cat "$c")"
  out=$(loop control hold --released soon 5 2>&1) && fail "control hold --released soon 5 was taken: $out"
  [ "$(jq -c .held "$c")" = '[6]' ] || fail "control hold --released soon 5 changed the record: $(cat "$c")"
}

# Bug it catches: control.sh checked and shifted away --was before calling ctlpy, so unpin --was duplicated Python's
# core.py:was() guard instead of delegating to it; missing pin args also fell through to core.py:bad(), which pointed
# at `conveyor.sh control` (the record) instead of usage. Run through the real CLI and locked control() caller.
t_controlunpinwas() {
  local out c rc
  setup "$(jq -cs . <(issue 4 2026-01-01) <(issue 5 2026-01-02))"
  c=$ST/control.json
  loop control order 4 5 >/dev/null || fail "order 4 5 failed"
  rc=0; out=$(loop control unpin 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh control '* ]] && [ "$(jq -c .order "$c")" = '[4,5]' ] \
    || fail "missing-pin unpin exited $rc, order $(jq -c .order "$c"): $out"
  rc=0; out=$(loop control unpin --was '["4","5"]' 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh control '* ]] && [ "$(jq -c .order "$c")" = '[4,5]' ] \
    || fail "missing-pin unpin --was exited $rc, order $(jq -c .order "$c"): $out"
  # Wrap ctlpy only to record the arguments control() forwarded while still running the real ctlpy / core.py:was().
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in '
    eval "_real_$(declare -f ctlpy)"
    ctlpy() { printf "%s\n" "${*:4}" >> "$T/$CASE/ctlpy.calls"; _real_ctlpy "$@"; }
    rc=0; out=$(locked control unpin --was '\''["4"]'\'' 4 2>&1) || rc=$?
    echo "mismatch:$rc:$out"
    rc=0; out=$(locked control unpin --was '\''[4,5]'\'' 4 2>&1) || rc=$?
    echo "badjson:$rc:$out"
    rc=0; out=$(locked control unpin --was '\''["4","5"]'\'' 4 2>&1) || rc=$?
    echo "match:$rc:$out"
  '
  local run=$T/$CASE/run.out calls=$T/$CASE/ctlpy.calls
  grep -qF 'mismatch:2:conveyor: control unpin: the pins changed since this order was worked out; nothing changed' "$run" \
    || fail "mismatched unpin --was wrong output: $(cat "$run")"
  grep -qF 'badjson:2:conveyor: control unpin --was: "[4,5]" is not a JSON list of pins; nothing changed' "$run" \
    || fail "bad JSON unpin --was wrong output: $(cat "$run")"
  grep -qF 'match:0:conveyor: control unpin --was ["4","5"] 4: saved' "$run" && [ "$(jq -c .order "$c")" = '[5]' ] \
    || fail "matching unpin --was wrong output or order $(jq -c .order "$c"): $(cat "$run")"
  local want
  want=$(printf '%s\n' '--was ["4"] 4' '--was [4,5] 4' '--was ["4","5"] 4')
  [ "$(cat "$calls" 2>/dev/null)" = "$want" ] \
    || fail "control() did not forward --was to ctlpy; got: $(cat "$calls" 2>/dev/null)"
}
