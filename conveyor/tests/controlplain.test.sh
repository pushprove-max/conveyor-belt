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

# A Foreman could reuse approval of one Codex setting for a different, paid reviewer.
t_releasecost() {
  local cost='Cost: 1 call, 400 tokens and 2 seconds per card' out
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  setup "$(jq -cs --arg cost "$cost" 'map(.body = ("Codex `approvals_reviewer=auto_review` with `guardian`\nOwner: yes\nSimpler: none known" +
    (if .number == 5 then "" else "\n" + $cost end)))' <(issue 5 2026-01-01) <(issue 6 2026-01-02))"
  loop control hold 5 6 || fail "could not hold the two issues"
  local -x CONVEYOR_FOREMAN=1
  out=$(loop control release 5 2>&1) && fail "released without cost"
  [[ $out == *'missing Cost:'* ]] || fail "missing cost: $out"
  jq -cn --arg c "$cost" '{id:"yes",source:"ask",question:("Use `approval_policy`?\n"+$c),answer:"Yes"}' > "$CONVEYOR_RULING_LOG"
  out=$(loop control release 6 2>&1) && fail "released a different setting"
  [[ $out == *'different setting'* ]] || fail "different setting: $out"
  # The same setting with a different value, or a different method beside it, reused the yes.
  local method
  for method in '`approvals_reviewer=user` with `guardian`' '`approvals_reviewer=auto_review` with `other`'; do
    jq -cn --arg c "$cost" --arg m "$method" '{id:"yes",source:"ask",question:("Use "+$m+"?\n"+$c),answer:"Yes"}' > "$CONVEYOR_RULING_LOG"
    out=$(loop control release 6 2>&1) && fail "released with approval for $method"
    [[ $out == *'different setting'* ]] || fail "$method: $out"
  done
  jq -cn '{id:"yes",source:"ask",question:"Use `approvals_reviewer=auto_review` with `guardian`?",answer:"Yes"}' > "$CONVEYOR_RULING_LOG"
  out=$(loop control release 6 2>&1) && fail "released without showing the cost"
  [[ $out == *'exact Cost:'* ]] || fail "missing cost in question: $out"
  # A remote build host had only the copy sent by auto rulings.
  CONVEYOR_RULING_LOG=$T/$CASE/absent
  jq -cn --arg c "$cost" '{id:"yes",source:"ask",question:("Use `approvals_reviewer=auto_review` with `guardian`?\n"+$c),answer:"Yes"}' |
    loop auto rulings || fail "could not send the owner's ruling"
  loop control release 6 || fail "the owner saw the setting and cost"
  jq -e '.held == [5]' "$ST/control.json" || fail "wrong issues released"
  CONVEYOR_FOREMAN=0 loop control release 5 || fail "the Board could not release"
}

# Remote releases lost repair approvals and reduced an explicit order for a setting to a bare true.
t_releaseremoteapproval() {
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl HOST_ENGINE=$SRC/conveyor.sh
  setup "$(jq -cs 'map(.body = (if .number == 7 then
    "Codex runs with `--flag`\nCost: 1 call, 9 tokens and 2 seconds per card\nSimpler: none known\nOwner: order"
    else "Codex\nCost: none, repair\nSimpler: none known\nOwner: " +
    (if .number == 5 then "typed" else "standing" end) end))' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03))"
  loop control hold 5 6 7 || fail "could not hold the issues"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo '{"ssh":"build.example.com","records":[{"repo":"origin","main":"/remote/origin"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -cn '{id:"typed",source:"prompt",answer:"Repair Codex"}, {id:"standing",source:"standing",answer:"Repair it"},
    {id:"order",source:"prompt",answer:"i want you to build all of them"},
    {id:"void",source:"prompt",answer:"Withdrawn",void:true}, {id:"empty",source:"standing",answer:""}' > "$CONVEYOR_RULING_LOG"
  # Run both host commands with the fixture checkout and no access to the Foreman's log.
  cat > "$STUB/ssh" <<'EOF'
#!/usr/bin/env bash
export CONVEYOR_MAIN=$R CONVEYOR_RULING_LOG=$STUB/absent
case ${!#} in
  *' auto rulings') exec bash "$HOST_ENGINE" auto rulings ;;
  *'CONVEYOR_FOREMAN=1 '*" control release 5 6 7") CONVEYOR_FOREMAN=1 exec bash "$HOST_ENGINE" control release 5 6 7 ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$STUB/ssh"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/foreman/foreman.sh" ask origin control release 5 6 7 \
    || fail "remote release refused the owner's approvals"
  jq -e '.held == []' "$ST/control.json" || fail "an approved issue stayed held"
  jq -se 'map(select(.source != "profile")) == [{id:"typed",source:"prompt",answer:true},
    {id:"standing",source:"standing",answer:true}, {id:"order",source:"prompt",answer:"build all of them"}]' "$ST/auto/rulings.jsonl" \
    || fail "the host kept private text or a void or empty approval"
}

# A valid profile after a malformed approval could hide the error and replace the host's rulings.
t_releasebadapproval() {
  local out
  setup '[]'
  echo '{"source":"profile","held":["Keep"]}' | loop auto rulings || fail "could not store the profile"
  out=$(printf '%s\n' '{"source":"prompt","id":"typed","answer":[]}' '{"source":"profile","held":[]}' |
    loop auto rulings 2>&1) && fail "accepted a malformed approval"
  [[ $out == *"line 1"* ]] || fail "missing approval line number: $out"
  jq -se 'length == 1 and .[0].held == ["Keep"]' "$ST/auto/rulings.jsonl" || fail "replaced the profile on error"
}

# Two approved issues stayed held: code such as `x = 1` counted as a CLI setting, and a yes for an issue chosen in a
# question on several issues was no yes.
t_releasechosen() {
  local out
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  setup "$(jq -cs 'map(.title = "skip the second review" | .body = (if .number == 7 then "In the loop `x = 1` and videoWidth=3 differ."
    else "Codex runs with `--flag`\nOwner: pick\nCost: 1 call, 9 tokens and 2 seconds per card\nSimpler: none known" end))' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03))"
  loop control hold 5 6 7 || fail "could not hold the issues"
  local -x CONVEYOR_FOREMAN=1
  loop control release 7 || fail "code with an equals sign counted as a setting"
  jq -cn '{id:"pick",source:"ask",pick:"recommended",question:"Which of these may I build as described?",answer:"#5 skip the second review (Recommended), #66 other"}' > "$CONVEYOR_RULING_LOG"
  out=$(loop control release 6 2>&1) && fail "released an issue the owner did not choose"
  [[ $out == *'different setting'* || $out == *'no owner approval'* ]] || fail "not chosen: $out"
  loop control release 5 || fail "the owner chose the issue"
  jq -e '.held == [6]' "$ST/control.json" || fail "wrong issues released"
  jq -cn '{id:"pick",source:"ask",pick:"option",question:"Which of these may I build?",answer:"#6 hold"}' > "$CONVEYOR_RULING_LOG"
  loop control release 6 > /dev/null 2>&1 && fail "released an issue the owner put off"
  return 0
}

# The owner typed "build all of them", and the release still asked for a yes to each issue that quotes a command option.
t_releaseordered() {
  local out no
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  setup "$(jq -cs 'map(.body = "The Board runs `snapshot --part`\nOwner: typed\nCost: 0 calls, 0 tokens and 2 seconds per card\nSimpler: none known")' <(issue 5 2026-01-01))"
  loop control hold 5 || fail "could not hold the issue"
  local -x CONVEYOR_FOREMAN=1
  # A question or a condition containing the exact phrase used to release the issue.
  for no in "do not build all of them" "don't build all of them" "build all of them except 5" "what did you build?" \
    "did you build all of them?" "ask me before you build all of them" "build all of them if I agree" "do not release all cards" "release all cards?"; do
    jq -cn --arg a "$no" '{id:"typed",source:"prompt",answer:$a}' > "$CONVEYOR_RULING_LOG"
    out=$(loop control release 5 2>&1) && fail "released on: $no"
    [[ $out == *'no owner approval'* ]] || fail "$no: $out"
  done
  jq -cn '{id:"typed",source:"prompt",answer:"i told you to build all of them. why are you asking me again"}' > "$CONVEYOR_RULING_LOG"
  loop control release 5 || fail "the owner ordered all of them"
  # The owner's own two messages of 2026-12-28 were refused, as only one exact sentence was an order.
  for no in "i told you to build all of them. why are you asking me again about each one" "please release all cards"; do
    loop control hold 5 || fail "could not hold the issue again"
    jq -cn --arg a "$no" '{id:"typed",source:"prompt",answer:$a}' > "$CONVEYOR_RULING_LOG"
    loop control release 5 || fail "no order: $no"
  done
}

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
  [[ $out == *'#7 (c7) (running)'*a.txt*'Depends on: #N'*'Beside: #N'* ]] || fail "missing overlap: $out"
  jq -e '.held == [5]' "$ST/control.json" || fail "refusal dropped the hold"
  for answer in 'Beside: #7 ' 'Depends on: #7' 'Beside: #7 Separate sections'; do
    jq --arg a "$answer" '.[0].body = $a' <<<"$issues" > "$STUB/issues.json"
    if [[ $answer == 'Beside: #7 ' ]]; then
      out=$(loop control release 5 2>&1) && fail "accepted Beside without a reason"
      [[ $out == *'line 1'*'Beside:'* ]] || fail "missing line: $out"
    else
      loop control release 5 || fail "refused $answer"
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

# A Foreman session could clear either type of notice without the owner's decision.
t_costowner() {
  setup '[]'
  mkdir -p "$ST/foreman"
  echo 'session 1' > "$ST/foreman/session"
  echo '{"alerts":{"guardian":{"calls":1},"rise":{"card":"first","rise":{"calls":[1,2]}}}}' > "$ST/stepcost.json"
  local name out
  for name in guardian rise; do
    out=$(CLAUDE_CODE_SESSION_ID=session loop control cost-allow "$name" 2>&1) && fail "Foreman allowed $name"
    [[ $out == *'cost-allow'* && $out == *'Foreman session'* && $out != *'fast lane'* ]] || fail "wrong refusal: $out"
  done
  jq -e '.alerts | length == 2' "$ST/stepcost.json" || fail "a refusal cleared a notice"
  loop control cost-allow guardian && loop control cost-allow rise || fail "owner refused"
  jq -e '.allowed == ["guardian"] and .alerts == {}' "$ST/stepcost.json" || fail "wrong allowance"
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
