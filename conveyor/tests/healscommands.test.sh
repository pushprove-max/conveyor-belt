#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine/commands, one a fault, each through the command or function that had it:
# `auto send` and `auto decide` (commands/auto.sh, after needsask() in one case), the loop's auto pass (needsauto(),
# lib/needsask.sh, called directly), `release-run anyway` (releasego(), commands/release-prep.sh),
# `part ... amend --done-when` (commands/part.sh), `mockup` (commands/mockup.sh) and load-time JSON refusals
# (lib/paths.sh efforts.json, commands/mockup.sh mockup-max.json).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$SRC/tests/helpers/engine.sh"

# The engine with the case's own decision ledger and ruling log (decision.sh's and auto.sh's test seams).
hcloop() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl loop "$@"; }
hcdec() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }
# hcblock <id> <question>: a blocked-card decision, open, with the engine's three options; --reask, as needsask() adds
# it, so a later card's block is not refused as a repeat of an earlier one.
hcblock() {
  hcdec add "$1" "$2" 'Retry keeping the work' "conveyor engine: card blocked" \
    --options '["Retry keeping the work","Fresh retry","Leave it held"]' --reask "a new card is blocked" > /dev/null 2>&1 || fail "decision $1 could not be added"
}
# hcrragain <card> <issue> <this reason> [<earlier reason>]: an open review-again blocked-card decision, as needsask()
# writes it (kept/<card>/<card>.patch and REVIEWBLOCK reasons for both this block and the one review-retry gave back).
hcrragain() {
  local r0=${4:-'the fix for [P2] old.sh:1 did not hold after 2 rounds'}
  hcblock "blocked-$1" "Card $1 (#$2) is blocked by its review again, after review-retry gave its issue back once, its work kept in $ST/kept/$1/$1.patch: this block: $3; the block review-retry gave back: $r0. What should the engine do with it?"
}
# hcopen <id>: 0 when the decision is still open in the ledger.
hcopen() { hcdec list | jq -e --arg id "$1" 'any(.[]; .id == $id and .answeredAt == null)' > /dev/null; }
# The case's auto on (full), with its own ledger and ruling log.
hcauto() {
  setup '[]'
  : > "$T/$CASE/rulings.jsonl"
  hcloop auto on > /dev/null 2>&1 || fail "auto on failed"
}

# A broken or unreadable ruling log used to send a partial replacement to the host.
t_hcsendbroken() {
  local out
  local -x CONVEYOR_FOREMAN_ASK="cat > '$T/$CASE/calls'"
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$ST/auto/sent"
  echo '{"ssh":"build.example.com","records":[{"repo":"origin","main":"/remote/origin"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo '["Keep"]' > "$ST/auto/sent/origin.json"
  printf '%s\n' '{"source":"ask","question":"Ship?","answer":"Yes"}' '{"source":' > "$T/$CASE/rulings.jsonl"
  out=$(hcloop auto send 2>&1) && fail "sent a partial ruling log"
  [[ $out == *"line 2: invalid JSON"* ]] || fail "missing ruling error: $out"
  CONVEYOR_RULING_LOG=$T/$CASE loop auto send && fail "sent a directory as an empty log"
  [ ! -e "$T/$CASE/calls" ] || fail "asked the host to replace its saved rulings"
}

# Bug it catches: `auto send` read a missing sent file as "", not as the empty list of profile items it stands for, so
# with no profile and no earlier send it sent the owner's picker answers to the build host, which needed no update.
t_hcsendnone() {
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"ssh": "box"}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  echo '{"id": "r1", "utc": "2026-01-01T00:00:00Z", "source": "ask", "question": "Ship it?", "answer": "Yes", "pick": "recommended"}' > "$T/$CASE/rulings.jsonl"
  # shellcheck disable=SC2016 # expanded in the ask's shell
  CONVEYOR_FOREMAN_ASK='echo "$CONVEYOR_CMD" >> "$CALLS"' CALLS=$T/$CASE/calls hcloop auto send > "$T/$CASE/out" 2>&1 \
    || fail "auto send failed: $(cat "$T/$CASE/out")"
  [ ! -s "$T/$CASE/calls" ] || fail "auto send with no profile and no earlier send asked the host: $(cat "$T/$CASE/calls")"
  # Bug it catches: GNU cat quotes a path with a space in stderr, so matching cat's error string treated a missing sent
  # record under a state folder with a space as unreadable and contacted the host.
  jq -n --arg sd "$T/$CASE/Conveyor State" '{ssh: "box", stateDir: $sd}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  # shellcheck disable=SC2016 # expanded in the ask's shell
  CONVEYOR_FOREMAN_ASK='echo "$CONVEYOR_CMD" >> "$CALLS"' CALLS=$T/$CASE/calls hcloop auto send > "$T/$CASE/out" 2>&1 \
    || fail "auto send with space in stateDir failed: $(cat "$T/$CASE/out")"
  [ ! -s "$T/$CASE/calls" ] || fail "auto send with space in stateDir and no earlier send asked the host: $(cat "$T/$CASE/calls")"
}

# Bug it catches: `auto send` treated an unreadable sent record as `[]`, so with an empty profile it skipped sending
# and left removed items on the host (exit 0). A directory fails `cat` even as root; a dangling symlink checks `-L`.
t_hcsendunreadable() {
  setup '[]'
  local sf=$ST/auto/sent/origin.json rc err
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$sf" || fail "the host file or sent directory could not be made"
  echo '{"ssh":"build.example.com","records":[{"repo":"origin","main":"/remote/origin"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  : > "$T/$CASE/rulings.jsonl"
  # shellcheck disable=SC2016 # expanded in the ask's shell
  CONVEYOR_FOREMAN_ASK='cat > "$SENT"; echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> "$CALLS"' SENT=$T/$CASE/sent CALLS=$T/$CASE/calls \
    hcloop auto send > "$T/$CASE/out" 2> "$T/$CASE/err"; rc=$?
  err=$(cat "$T/$CASE/err")
  [ "$rc" = 0 ] && [[ $err == *"$sf"* ]] \
    && grep -qxF 'origin auto rulings' "$T/$CASE/calls" \
    && grep -qxF '{"source":"profile","held":[]}' "$T/$CASE/sent" \
    || fail "auto send did not report unreadable sent record on stderr and resend empty profile (exit $rc): err=$err out=$(cat "$T/$CASE/out")"
  # Keep the present exit status: when the host cannot be sent the items, auto send fails.
  CONVEYOR_FOREMAN_ASK='exit 1' hcloop auto send > "$T/$CASE/out" 2> "$T/$CASE/err"; rc=$?
  err=$(cat "$T/$CASE/err")
  [ "$rc" != 0 ] && [[ $err == *"$sf"* ]] || fail "auto send exited $rc instead of failing when hostrulings failed: $err"
  rmdir "$sf" && ln -s "$T/$CASE/missing-target" "$sf" && rm -f "$T/$CASE/calls" "$T/$CASE/sent" || fail "the dangling symlink could not be made"
  # shellcheck disable=SC2016 # expanded in the ask's shell
  CONVEYOR_FOREMAN_ASK='cat > "$SENT"; echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> "$CALLS"' SENT=$T/$CASE/sent CALLS=$T/$CASE/calls \
    hcloop auto send > "$T/$CASE/out" 2> "$T/$CASE/err"; rc=$?
  err=$(cat "$T/$CASE/err")
  [ "$rc" = 0 ] && [[ $err == *"$sf"* ]] \
    && grep -qxF 'origin auto rulings' "$T/$CASE/calls" \
    && grep -qxF '{"source":"profile","held":[]}' "$T/$CASE/sent" \
    || fail "auto send did not report dangling symlink sent record on stderr and resend empty profile (exit $rc): err=$err out=$(cat "$T/$CASE/out")"
  # Remove search permission from the sent directory: stat/lstat fail with EACCES, so path tests must not treat it as missing.
  if [ "$(id -u)" != 0 ]; then
    rm -f "$sf" "$T/$CASE/missing-target" "$T/$CASE/calls" "$T/$CASE/sent" && echo '[]' > "$sf" && chmod 000 "$ST/auto/sent" || fail "the unsearchable sent directory could not be made"
    # shellcheck disable=SC2016 # expanded in the ask's shell
    CONVEYOR_FOREMAN_ASK='cat > "$SENT"; echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> "$CALLS"' SENT=$T/$CASE/sent CALLS=$T/$CASE/calls \
      hcloop auto send > "$T/$CASE/out" 2> "$T/$CASE/err"; rc=$?
    err=$(cat "$T/$CASE/err")
    chmod 755 "$ST/auto/sent" || fail "the sent directory permissions could not be restored"
    [ "$rc" = 0 ] && [[ $err == *"$sf"* ]] \
      && grep -qxF 'origin auto rulings' "$T/$CASE/calls" \
      && grep -qxF '{"source":"profile","held":[]}' "$T/$CASE/sent" \
      || fail "auto send treated sent record under unsearchable directory as missing (exit $rc): err=$err out=$(cat "$T/$CASE/out")"
  fi
}

# Bug it catches: auto decide held a question that may be cut and has no kept text, and wrote it to <log>.seen, so once
# the loop kept its text needsauto() ran no pass for it, and it waited for the owner until another decision came.
t_hccutlater() {
  hcauto
  local r
  r="the review found $(printf 'finding %s; ' {1..40})"
  hcblock blocked-c3 "Card c3 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  hcloop auto decide > /dev/null 2>&1 || fail "auto decide failed"
  hcopen blocked-c3 || fail "auto decide answered a cut question with no kept text"
  # While its text is not kept, the hold stands: no pass runs for it at each poll.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl needsauto; echo "rc=$?"'
  grep -qx 'rc=1' "$T/$CASE/run.out" || fail "needsauto ran a pass for a cut question whose text is still not kept: $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/auto/asked" && printf '%s' "$r" > "$ST/auto/asked/blocked-c3.txt" || fail "the kept text could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl needsauto; echo "rc=$?"'
  ! hcopen blocked-c3 || fail "the next pass did not decide the question once its text was kept: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: bkey read only the plain block header, so the owner's "Retry keeping the work" on a second review
# block (the RRAGAIN header) was not counted, and auto retried a later block of the same issue for the same reason.
t_hcrragainseen() {
  hcauto
  local r='the fix for [P1] a.sh:3 did not hold after 2 rounds' # a reason review-retry takes (REVIEWBLOCK, lib/views.sh)
  hcrragain c1 5 "$r"
  hcdec answer blocked-c1 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hcblock blocked-c2 "Card c2 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  hcloop auto decide > /dev/null 2>&1 || fail "auto decide failed"
  hcopen blocked-c2 || fail "auto retried a block the owner already retried for the same reason after review-retry"
}

# Self-heals entry hd1e00d584283. Bug it catches: a block reason that quotes the separator between the two reasons of
# a review-retry question was keyed up to that quote when asked as RRAGAIN, but whole when asked as a plain block, so
# the owner's retry was not counted and auto retried a later block of the same reason.
t_hcrragainsep() {
  hcauto
  # A reason review-retry takes (REVIEWBLOCK, lib/views.sh), as needsask() asks RRAGAIN only on one.
  local r='the fix for [P2] x.sh:4 quotes `; the block review-retry gave back: ` in a reason did not hold after 2 rounds'
  hcrragain c1 5 "$r"
  hcdec answer blocked-c1 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hcblock blocked-c2 "Card c2 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  hcloop auto decide > /dev/null 2>&1 || fail "auto decide failed"
  hcopen blocked-c2 || fail "auto retried a block whose reason quotes the review-retry separator, which the owner already retried"
}

# Self-heals entry h06d93d4faf60. Bug it catches: the earlier reason of a question asked as RRAGAIN says quotes the
# separator, so bkey keyed each place "this block:" could end; a plain block whose reason is the other place's text (not
# the reason the owner retried) was held as already retried and waited for the owner. needsask() (through fx_in, its
# real caller) asks c1 and keeps its own reason; the owner retries; auto decide must answer the plain block.
t_hcrragainthis() {
  hcauto
  local c0=c20261101T000000-main-5 c1=c20261101T000100-main-5 s='; the block review-retry gave back: ' r r0 q
  r='the fix for [P2] x.sh:4 missed a check did not hold after 2 rounds'
  r0="the fix for [P2] y.sh:5 dropped spend${s}no result did not hold after 2 rounds"
  jq -cn --arg c "$c0" --arg w "$r0" '{card: $c, issue: 5, step: "blocked", time: "2026-11-01T00:00:30Z", tokens: {claude: 0, codex: 0}, result: "blocked",
    sha: "", reason: $w, repo: "main", retriedAt: "2026-11-01T00:00:50Z", retriedBy: "review-retry"}' > "$ST/retried.jsonl" \
    && jq -cn --arg c "$c1" --arg w "$r" '{card: $c, issue: 5, step: "blocked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "blocked",
      sha: "", reason: $w, repo: "main", kept: "kept/c0"}' > "$ST/cards.jsonl" \
    && mkdir -p "$ST/kept/c0" && echo patch > "$ST/kept/c0/$c1.patch" || fail "the records or the kept patch could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl needsask'
  q=$(hcdec list | jq -r --arg id "blocked-$c1" '.[] | select(.id == $id) | .question')
  [[ $q == *"is blocked by its review again"*"this block: $r$s$r0."* ]] || fail "needsask did not ask $c1 as blocked by its review again: $q $(cat "$T/$CASE/run.out")"
  hcdec answer "blocked-$c1" 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hcblock blocked-c2 "Card c2 (#5) is blocked with its work kept: $r${s}the fix for [P2] y.sh:5 dropped spend. What should the engine do with it?"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  ! hcopen blocked-c2 || fail "auto held a plain block as retried whose reason is not the one the owner retried: $(cat "$T/$CASE/out")"
}

# Bug it catches: the review-retry hold matched its header anywhere in the question, so an ordinary block whose reason
# quotes that text waited for the owner, and auto did not answer it.
t_hcrragainquote() {
  hcauto
  hcblock blocked-c4 "Card c4 (#6) is blocked with its work kept: F6 quotes Card c9 (#4) is blocked by its review again, after review-retry gave its issue back once, its work kept in x.patch. What should the engine do with it?"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  ! hcopen blocked-c4 || fail "an ordinary block that quotes the review-retry header was held: $(cat "$T/$CASE/out")"
}

# Bug it catches: a hold the engine before the upgrade wrote to <log>.seen ("<id> <count>", which says nothing of the
# text it read) still counted as left once the loop kept the question's whole text, so needsauto() ran no pass for it.
t_hccutold() {
  hcauto
  local r log
  r="the review found $(printf 'finding %s; ' {1..40})"
  hcblock blocked-c3 "Card c3 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  log=$(jq -r '.log' "$ST/auto/mode.json") && [ -f "$log" ] || fail "auto on wrote no log"
  # The old engine's hold of the cut question, as it wrote it: its id and its count of ledger rows.
  jq -rs 'group_by(.id)[] | "\(.[0].id) \(length)"' "$T/$CASE/ledger.jsonl" > "$log.seen" || fail "the seen file could not be written"
  mkdir -p "$ST/auto/asked" && printf '%s' "$r" > "$ST/auto/asked/blocked-c3.txt" || fail "the kept text could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl needsauto; echo "rc=$?"'
  ! hcopen blocked-c3 || fail "a question the old engine held was not decided once its text was kept (seen: $(cat "$log.seen")): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: bkey took the first "(#<n>) is blocked with its work kept:" anywhere in the question, so a second
# review block of issue 5 whose reason quotes issue 9's header was keyed to issue 9, and the owner's retry of it did not
# stop auto from retrying the next block of issue 5 for the same reason.
t_hcbkeyquote() {
  hcauto
  local r='the fix for [P1] a.sh:3 quotes Card c0 (#9) is blocked with its work kept: x did not hold after 2 rounds'
  hcrragain c1 5 "$r"
  hcdec answer blocked-c1 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hcblock blocked-c2 "Card c2 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  hcopen blocked-c2 || fail "auto retried issue 5's block though the owner retried it for the same reason: $(cat "$T/$CASE/out")"
}

# Bug it catches: release-run anyway printed a start notice and exited 0, and the release's result (here a refusal)
# went to run.log alone, so the caller (the Foreman's ask, the Board) never saw it.
t_hcanyway() {
  setup '[]'
  local out rc
  out=$(loop release-run anyway 9.9.9 --by owner 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out != *"is running over release-prep's failed suite"* ]] && [[ $out == *release* ]] \
    || fail "release-run anyway gave no result of its refused release (exit $rc): $out"
  ! compgen -G "$T/$CASE/cards/release/anyway.*" > /dev/null || fail "the ended run left its FIFO folder: $(ls "$T/$CASE/cards/release")"
}

# Bug it catches: part amend passed a relative Done-when file on unchanged after conveyor.sh moved to the main checkout,
# so a file in the folder it was called from could not be read.
t_hcpartrel() {
  setup '[]'
  mkdir -p "$T/$CASE/wt" && printf -- '- the part works\n' > "$T/$CASE/wt/done.md" || fail "the Done-when file could not be written"
  (cd "$T/$CASE/wt" && loop part c20260101T000000-main-0 amend --done-when done.md) > "$T/$CASE/out" 2>&1
  ! grep -qF 'could not be read' "$T/$CASE/out" && grep -qF 'c20260101T000000-main-0' "$T/$CASE/out" \
    || fail "part amend did not read done.md in the folder it was called from: $(cat "$T/$CASE/out")"
}

# Bug it catches: mockup read its file argument before the usage check, so under set -u a missing one ended it with an
# unbound-variable error and exit 1, not the usage line and exit 2.
t_hcmockupusage() {
  setup '[]'
  local out rc
  out=$(loop mockup 7 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh mockup <issue> <file | ->" ]] || fail "mockup 7 gave exit $rc, not 2 with the usage line: $out"
}

# Bug it catches: lib/paths.sh silently loaded a missing or invalid efforts.json instead of exiting 1 with a message
# naming the file (self-heals entry h6a8cf7748c2f).
t_hceffortsrefuse() {
  setup '[]'
  local d=$T/$CASE/eng f out rc bad
  copy_engine "$d" || fail "copy_engine failed"
  f=$d/lib/efforts.json
  # Control: valid bundled efforts.json lets conveyor.sh reach mockup's usage check (exit 2).
  out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "valid efforts.json did not reach usage check (exit $rc): $out"
  rm -f "$f"
  out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == "conveyor: the efforts list $f is missing or invalid" ]] \
    || fail "missing efforts.json gave exit $rc: $out"
  for bad in '' '{nope}' '{}' '["low"]' '{"":["low"]}' '{"claude":"low"}' '{"claude":[]}' '{"claude":["low",3]}' '{"claude":[""]}' '{"claude":["low"]}{"claude":["high"]}'; do
    printf '%s' "$bad" > "$f"
    out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
    [ "$rc" = 1 ] && [[ $out == "conveyor: the efforts list $f is missing or invalid" ]] \
      || fail "invalid efforts.json ($bad) gave exit $rc: $out"
  done
}

# Bug it catches: commands/mockup.sh silently loaded a missing or invalid mockup-max.json instead of returning 1 with a
# message naming the file (self-heals entry h6a8cf7748c2f).
t_hcmockupmaxrefuse() {
  setup '[]'
  local d=$T/$CASE/eng f out rc bad
  copy_engine "$d" || fail "copy_engine failed"
  f=$d/lib/mockup-max.json
  # Control: valid bundled mockup-max.json lets conveyor.sh reach mockup's usage check (exit 2).
  out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "valid mockup-max.json did not reach usage check (exit $rc): $out"
  rm -f "$f"
  out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == "conveyor: the mockup limit $f is missing or invalid" ]] \
    || fail "missing mockup-max.json gave exit $rc: $out"
  for bad in '' '{bad}' '{"bytes":8.5}' '{"bytes":true}' '{"bytes":0}' '{"bytes":-1}' '{"bytes":8,"extra":1}' '{"bytes":8}{"bytes":8}' '{"bytes":9007199254740992}'; do
    printf '%s' "$bad" > "$f"
    out=$(CONVEYOR_MAIN=$R bash "$d/conveyor.sh" mockup 7 2>&1); rc=$?
    [ "$rc" = 1 ] && [[ $out == "conveyor: the mockup limit $f is missing or invalid" ]] \
      || fail "invalid mockup-max.json ($bad) gave exit $rc: $out"
  done
}

# Bug it catches: auto decide wrote a fixed Reversible line that claimed the Board can replace an answered decision and
# implied --correct reverses any decision after the loop or a session already acted on it.
t_hcreversible() {
  hcauto
  local log line c0=c20261201T000000-main-0 c7=c20261201T000000-main-7
  log=$(jq -r '.log' "$ST/auto/mode.json") && [ -f "$log" ] || fail "auto on wrote no log"
  hcblock blocked-c5 "Card c5 (#5) is blocked with its work kept: check stopped. What should the engine do with it?"
  hcdec add "yes-$c0" "Card $c0 (#0) needs your yes on a visible change: button colour." 'Approve and retry' \
    "conveyor engine: card $c0 held for your yes" --options '["Approve and retry","Leave it held"]' > /dev/null 2>&1 || fail "yes-$c0 could not be added"
  hcdec add "ask-$c7" "Card $c7 (#7) asks: keep the old label?" '1. Keep' \
    "conveyor engine: card $c7 asked at 2026-12-01T00:00:00Z" --options '["1. Keep","2. Rename"]' > /dev/null 2>&1 || fail "ask-$c7 could not be added"
  hcdec add mainred-8 "Issue #8 was filed by the nightly whole test for a test that fails on main (x.test.sh), and the engine holds it. What should the engine do with it?" \
    'Release it, first in the order' "conveyor engine: issue #8 held" --options '["Release it, first in the order","Leave it held"]' > /dev/null 2>&1 || fail "mainred-8 could not be added"
  hcdec add ask-2026-12-22 "Keep the old wording?" 'Keep' AskUserQuestion --options '["Keep","Change"]' > /dev/null 2>&1 || fail "ask-2026-12-22 could not be added"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  revline() {
    awk -v p=" $1: " '/^### / { on = (index($0, p) > 0); next } on && /^- \*\*Reversible:\*\* / { print; exit }' "$log"
  }
  line=$(revline blocked-c5)
  [[ $line == *"only until the loop takes the step, with \`decision.sh answer blocked-c5 <answer> --correct\`."* && $line == *"\`conveyor.sh shut 5\`"* && $line != *Board* ]] \
    || fail "blocked-c5 Reversible line was wrong: $line"
  line=$(revline "yes-$c0")
  [[ $line == *"only until the loop takes the step, with \`decision.sh answer yes-$c0 <answer> --correct\`."* && $line == *"\`conveyor.sh shut $c0\`"* && $line != *Board* ]] \
    || fail "yes-$c0 Reversible line was wrong: $line"
  line=$(revline "ask-$c7")
  [[ $line == *"only until the loop takes the step, with \`decision.sh answer ask-$c7 <answer> --correct\`."* && $line == *"\`conveyor.sh shut $c7\`"* && $line != *Board* ]] \
    || fail "ask-$c7 Reversible line was wrong: $line"
  line=$(revline mainred-8)
  [[ $line == *"only until the loop takes the step, with \`decision.sh answer mainred-8 <answer> --correct\`."* && $line == *"\`conveyor.sh control hold 8\`"* && $line == *"\`conveyor.sh shut 8\`"* && $line != *Board* ]] \
    || fail "mainred-8 Reversible line was wrong: $line"
  line=$(revline ask-2026-12-22)
  [[ $line == *"only the recorded answer, with \`decision.sh answer ask-2026-12-22 <answer> --correct\`. That does not undo what a session did on it."* && $line != *Board* && $line != *"conveyor.sh shut"* ]] \
    || fail "ask-2026-12-22 Reversible line was wrong: $line"
}

# Bug it catches (#3970): auto decide held a question only for reserved words, profile items, past rulings or repeated
# blocks, so a question marked hard to undo (ONE-WAY: ) was answered without the owner in auto on or narrow.
t_hconeway() {
  hcauto
  local log
  log=$(jq -r '.log' "$ST/auto/mode.json") && [ -f "$log" ] || fail "auto on wrote no log"
  hcdec add oneway-1 'ONE-WAY: Change the saved file format?' 'Change' AskUserQuestion --options '["Change","Keep"]' > /dev/null 2>&1 || fail "oneway-1 could not be added"
  hcdec add ask-c1 'Card c1 (#5) asks: ONE-WAY: Rename the public command?' 'Rename' 'conveyor engine: card c1 asked at 2026-12-22T00:00:00Z' --options '["Rename","Keep"]' > /dev/null 2>&1 || fail "ask-c1 could not be added"
  hcdec add mid-1 'Use a one-way migration step?' 'Yes' AskUserQuestion --options '["Yes","No"]' > /dev/null 2>&1 || fail "mid-1 could not be added"
  hcdec add lower-1 'one-way: Pick the dark theme?' 'Dark' AskUserQuestion --options '["Dark","Light"]' > "$T/$CASE/add.out" 2>&1 || fail "lower-1 could not be added: $(cat "$T/$CASE/add.out")"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide (on) failed: $(cat "$T/$CASE/out")"
  hcopen oneway-1 || fail "auto on answered a ONE-WAY: question"
  hcopen ask-c1 || fail "auto on answered a build's ONE-WAY: question"
  grep -qxF -- '- oneway-1: ONE-WAY: Change the saved file format? (hard to undo)' "$log" \
    || fail "auto on log did not list oneway-1 as hard to undo: $(cat "$log")"
  grep -qxF -- '- ask-c1: Card c1 (#5) asks: ONE-WAY: Rename the public command? (hard to undo)' "$log" \
    || fail "auto on log did not list ask-c1 as hard to undo: $(cat "$log")"
  ! hcopen mid-1 || fail "auto on held an unmarked question with one-way in the middle"
  ! hcopen lower-1 || fail "auto on held a lowercase one-way: question"
  # Switch to narrow with a matching ruling for oneway-1: the ONE-WAY: mark must still hold it as hard to undo.
  hcloop auto off > /dev/null 2>&1 || fail "auto off failed"
  hcloop auto narrow > /dev/null 2>&1 || fail "auto narrow failed"
  log=$(jq -r '.log' "$ST/auto/mode.json") && [ -f "$log" ] || fail "auto narrow wrote no log"
  jq -cn '{id: "r1", utc: "2026-12-22T00:00:00Z", source: "ask", question: "ONE-WAY: Change the saved file format?", answer: "Change (Recommended)", pick: "recommended"}' > "$T/$CASE/rulings.jsonl" \
    || fail "rulings.jsonl could not be written"
  hcloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide (narrow) failed: $(cat "$T/$CASE/out")"
  hcopen oneway-1 || fail "auto narrow answered a ONE-WAY: question that matched a ruling"
  grep -qxF -- '- oneway-1: ONE-WAY: Change the saved file format? (hard to undo)' "$log" \
    || fail "auto narrow log did not list oneway-1 as hard to undo: $(cat "$log")"
}
