#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `conveyor.sh retry` (commands/retry.sh) of the self-heals batch of engine/commands: what an approval's
# retry records, a refused dollar raise, the archive file a raise cannot read, the Depends notice the Board shows,
# the owner's answer kept when an old engine's give-back is released, and the ruling log's row of a review-retry.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh" # resumesetup(), portkept()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard()

# A blocked line of <card> of issue 7 at <time>, with <reason>, as JSON, and the fields of <extra> (a jq object) added.
rhblocked() { # <card> <time> <reason> [<extra>]
  jq -cn --arg c "$1" --arg t "$2" --arg r "$3" "{card: \$c, issue: 7, step: \"blocked\", time: \$t, tokens: {claude: 0, codex: 0},
    result: \"blocked\", sha: \"\", reason: \$r, repo: \"main\"} + ${4:-{\}}"
}

# Stop the locked retry at moveout's first database read, or let that read report failure.
retryusdmoving() {
  setup "[$(issue 7 2026-01-01)]"
  rhblocked c1-7 2026-11-01T00:00:00Z limit >> "$ST/cards.jsonl"
  jq '.usdraise = {"7":64,"8":20}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() {
      if [ "$1 ${2:-} ${3:-}" = "ask -o $STATE.all" ]; then '"$1"'; fi
      real_stdb "$@"
    }
    . "$HERE/commands/retry.sh" retry 7 --usd 88'
}

# A timeout inside give-back left the next pick with the old limit.
t_retryusdinterrupted() {
  retryusdmoving 'exit 77'
  [ "$RC" = 77 ] && jq -e '.usdraise["7"] == 88' "$ST/control.json" >/dev/null ||
    fail "retry stopped in moveout without the raise (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A reported failure must undo the raise without dropping the previous override.
t_retryusdrestore() {
  retryusdmoving 'return 1'
  [ "$RC" = 1 ] && grep -q 'Restored the previous dollar limit' "$T/$CASE/run.out" &&
    jq -e '.usdraise == {"7":64,"8":20}' "$ST/control.json" >/dev/null ||
    fail "failed give-back did not restore the old limit (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Landed issue 7 with a local review follow-up blocked at the dollar limit and a prior raise override.
retryusdfusetup() {
  local f=c20261101T000001-main-0
  setup "[$(issue 7 2026-01-01)]"
  { jq -cn '{card: "c1-7", issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn '{card: "c1-7", issue: 7, step: "landed", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc1234", reason: "", repo: "main", product: false}'
    jq -cn --arg f "$f" '{card: $f, issue: 0, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", noIssue: "Review follow-up of #7", entry: $f, parent: 7, rootIssue: 7}'
    rhblocked "$f" 2026-11-01T00:03:00Z 'build: stopped at the dollar limit' '{issue: 0}'; } >> "$ST/cards.jsonl"
  jq '.usdraise = {"7":64,"8":20}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
}

# Bug it catches: retryagain() swallowed a failed record read during `retry <issue> --usd`, skipped usdfulocal(), and
# fell through to retry() with no message that the card records could not be read.
t_retryusdfureadfail() {
  retryusdfusetup
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() {
      if [ ! -e "$T/$CASE/readfailed" ] && [ "$1 ${2:-} ${3:-} ${4:-}" = "ask issue cards 7" ] &&
         jq -e ".usdraise[\"7\"] == 88" "$ST/control.json" >/dev/null 2>&1; then
        : > "$T/$CASE/readfailed"
        return 1
      fi
      real_stdb "$@"
    }
    . "$HERE/commands/retry.sh" retry 7 --usd 88'
  [ -e "$T/$CASE/readfailed" ] && [ "$RC" = 1 ] &&
    grep -q 'the card records of #7 could not be read' "$T/$CASE/run.out" &&
    grep -q 'Restored the previous dollar limit' "$T/$CASE/run.out" &&
    [ ! -s "$ST/retried.jsonl" ] &&
    jq -e '.usdraise == {"7":64,"8":20}' "$ST/control.json" >/dev/null ||
    fail "failed record read on retry 7 --usd 88 did not report the unread records and restore the limit (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: retryagain() swallowed a failed retryends call during `retry <issue> --usd`, skipped usdfulocal(),
# and fell through to retry() with no message that the card records could not be read.
t_retryusdfuretryendsfail() {
  retryusdfusetup
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'jq() {
      if [ ! -e "$T/$CASE/endsfailed" ] && [ "${1:-}" = -rs ] && [[ "$*" == *"\"swapped\""*"\"moved\""* ]] &&
         command jq -e ".usdraise[\"7\"] == 88" "$ST/control.json" >/dev/null 2>&1; then
        : > "$T/$CASE/endsfailed"
        return 1
      fi
      command jq "$@"
    }
    . "$HERE/commands/retry.sh" retry 7 --usd 88'
  [ -e "$T/$CASE/endsfailed" ] && [ "$RC" = 1 ] &&
    grep -q 'the card records of #7 could not be read' "$T/$CASE/run.out" &&
    grep -q 'Restored the previous dollar limit' "$T/$CASE/run.out" &&
    [ ! -s "$ST/retried.jsonl" ] &&
    jq -e '.usdraise == {"7":64,"8":20}' "$ST/control.json" >/dev/null ||
    fail "failed retryends on retry 7 --usd 88 did not report the unread records and restore the limit (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Verifies that readable landed records still send `retry <issue> --usd` through usdfulocal() to give back a follow-up.
t_retryusdfulanded() {
  local out f=c20261101T000001-main-0
  retryusdfusetup
  out=$(loop retry 7 --usd 88 2>&1) || fail "retry 7 --usd 88 of landed issue with blocked follow-up failed: $out"
  [[ $out == *"review follow-up card $f of issue #7 is given back"* ]] &&
    jq -e --arg f "$f" 'select(.card == $f and .step == "blocked")' "$ST/retried.jsonl" >/dev/null &&
    jq -e '.usdraise["7"] == 88' "$ST/control.json" >/dev/null ||
    fail "retry 7 --usd 88 did not give back follow-up $f: $out $(cat "$ST/retried.jsonl")"
}

# An ordinary queued issue with no blocked line also lost the raise.
t_retryusdqueued() {
  local out
  setup "[$(issue 7 2026-01-01)]"
  cat "$STUB/issues.json" > "$ST/issues.json"
  out=$(loop retry 7 --usd 88 2>&1) && [[ $out == *'no card was given back'* ]] &&
    jq -e '.usdraise["7"] == 88' "$ST/control.json" >/dev/null ||
    fail "retry 7 --usd 88 refused the queued issue: $out"
}

# A running card was refused even when only its limit needed to change.
t_retryusdrunning() {
  local out cards p rc c=c20261101T000000-main-7
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$T/$CASE/cards" || fail "cannot make the card folder"
  sleep 600 & p=$! # sleep: stand-in for the running build
  gonecard "$c" 7 "$p" "$(p_started "$p")"
  echo '{"step":"build","at":"2026-01-01T00:00:00Z","last":null,"turns":0}' > "$T/$CASE/cards/$c.live"
  cards=$(cat "$ST/cards.jsonl")
  out=$(loop retry 7 --usd 88 2>&1); rc=$?
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] && [[ $out == *'no card was given back'* ]] &&
    jq -e '.usdraise["7"] == 88' "$ST/control.json" >/dev/null &&
    [ "$cards" = "$(cat "$ST/cards.jsonl")" ] ||
    fail "retry 7 --usd 88 did not leave the running card in place: $out"
}

# A retry during a read made #7 look closed. The pick lost its hold, started dependent #8 and let a run end early.
t_retryopen() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02 | jq -c '.body += "\n\nDepends on: #7"')]"
  loop control hold 7 >/dev/null || fail "hold 7 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'asked > "$STUB/old" && record c7 7 picked ok && record c7 7 blocked blocked || exit 1
    issueafter=${EPOCHREALTIME//[!0-9]/} waits="" running=0 serve="" prober=""
    declare -A mine=()
    ( queueissues() {
        CONVEYOR_RETRYBY=foreman bash "$HERE/conveyor.sh" retry 7 >&2 &&
          issuesaved && jq -e "any(.[]; .number == 7)" <<<"$issues" >/dev/null && cat "$STUB/old"
      }
      asked >/dev/null ) || exit 2
    issuesaved && ! runends || exit 3
    result=$(locked pick "" "" "$issues") && [ -z "$result" ] || exit 4
    ctl | jq -e ".held | index(7) != null" || exit 5
    waits=""
    asked >/dev/null && issuesaved && runends'
  [ "$RC" = 0 ] || fail "retry lost the hold or dependency, or run ended on the wrong read (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries hace9997fce65 and hccdfa6769594. Bug it catches: the Board's Approve of a card waiting for the
# owner's yes ran `retry` as the owner's own (retriedBy owner), which used to reset the review-retry count.
# Here review-retry gave #7 back once; the approval's retry (CONVEYOR_RETRYYES, as the
# Board's Approve and Decline and the decision's "Approve and retry" run it) gives back the card waiting for the yes;
# a later card blocked by its review is then refused to review-retry, as no landing came after.
t_retryyesnoreset() {
  setup "[$(issue 7 2026-01-01)]"; local out o rv='the fix for [P1] a.txt did not hold after 3 rounds'
  fx_in 'packget owner.name o && printf %s "$o"'; o=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$o" ] || fail "the pack's owner.name could not be read: $o"
  rhblocked c20261101T000000-main-7 2026-11-01T00:01:00Z "$rv" '{retriedAt: "2026-11-01T00:02:00Z", retriedBy: "review-retry"}' > "$ST/retried.jsonl"
  rhblocked c20261101T000300-main-7 2026-11-01T00:04:00Z "visible to customers or staff: needs $o's yes: a.txt changes" >> "$ST/cards.jsonl"
  out=$(CONVEYOR_RETRYYES=c20261101T000300-main-7 loop retry 7 2>&1) \
    || fail "the approval's retry of card c20261101T000300-main-7 failed: $out"
  rhblocked c20261101T000500-main-7 2026-11-01T00:06:00Z "$rv" >> "$ST/cards.jsonl"
  out=$(CONVEYOR_REVIEWRETRY=c20261101T000500-main-7 loop retry 7 2>&1); local rc=$?
  [ "$rc" = 1 ] && [[ $out == *"review-retry already gave issue #7 back once"*"The work has not landed since that retry."* ]] \
    || fail "review-retry (exit $rc) did not refuse a second retry of #7 for lack of a landing: $out $(cat "$ST/retried.jsonl")"
}

# Bugs it catches: with review-retry on, an act that named no card, or a card still blocked, was logged before the retry,
# and the retry's own act then took that early row for its own, so the ruling log had no row of the retry. An engine
# before the check left such an early row too (old). And a last line cut short was skipped, and the row was written onto
# it, so the receipt told an id no reader of the log finds.
t_retryactlog() {
  setup '[]'; local a=c20261101T000000-main-0 out rc old log=$T/$CASE/rulings.jsonl
  local did="retried Split part of #7 (card $a): it was blocked by its review"
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$log
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  { rhblocked "$a" 2026-11-01T00:00:00Z '' "{issue: 0, step: \"picked\", result: \"ok\", noIssue: \"Split part of #7\", entry: \"$a\"}"
    rhblocked "$a" 2026-11-01T00:01:00Z 'the fix for [P1] a.txt did not hold after 1 round' '{issue: 0}'; } > "$ST/cards.jsonl"
  out=$(loop auto act review-retry "$did" 2>&1) && fail "an act that names no card was logged: $out"
  out=$(CONVEYOR_REVIEWRETRY=$a loop auto act review-retry "$did" 2>&1) && fail "an act of $a, still blocked, was logged: $out"
  [ ! -s "$log" ] || fail "a refused act left a row: $(cat "$log")"
  old=$(jq -cn --arg d "$did" '{id: "R-early", utc: "2026-11-01T00:02:00Z", source: "standing", answer: $d, pick: "standing", kind: "review-retry"}')
  printf '%s\n' "$old" > "$log"
  out=$(CONVEYOR_REVIEWRETRY=$a loop retry "$a" 2>&1) || fail "review-retry did not give back $a: $out"
  out=$(loop auto act review-retry "$did" 2>&1) && fail "an act that names no card was logged after the retry: $out"
  # A write cut short: the act is refused and the log stays as it was, until the line it names is gone.
  printf '%s' "${old:0:40}" >> "$log"; cp "$log" "$T/$CASE/cut"
  out=$(CONVEYOR_REVIEWRETRY=$a loop auto act review-retry "$did" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"line 2 of the ruling log $log "* ]] && cmp -s "$log" "$T/$CASE/cut" \
    || fail "an act (exit $rc) on a log whose line 2 is cut short was not refused naming that line: $out $(cat "$log")"
  # The whole last row has no newline here, and the new one still starts a line of its own.
  printf '%s' "$old" > "$log"
  out=$(CONVEYOR_REVIEWRETRY=$a loop auto act review-retry "$did" 2>&1) || fail "the retry of $a was not logged: $out"
  [ "$(wc -l < "$log")" = 2 ] && jq -es --arg a "$a" --arg o "$out" 'length == 2 and .[0].id == "R-early" and .[1].card == $a
    and "Done without asking (review-retry): \(.[1].answer); logged as \(.[1].id)." == $o' "$log" > /dev/null || fail "the retry of $a has no row of its own after the early one: $out $(cat "$log")"
  # Bug it catches: an early row of the retry's own second was taken for the retry's row. Asked again, the act adds none.
  jq -c --arg a "$a" --argjson o "$old" 'select(.card == $a and .step == "blocked") | $o + {utc: .retriedAt}' "$ST/retried.jsonl" > "$log"
  jq -es 'length == 1 and (.[0].utc | type) == "string"' "$log" > /dev/null || fail "the early row did not get the time of the retry of $a: $(cat "$log")"
  for rc in 1 2; do
    out=$(CONVEYOR_REVIEWRETRY=$a loop auto act review-retry "$did" 2>&1) || fail "the retry of $a was not logged (act $rc): $out"
    jq -es --arg a "$a" 'length == 2 and .[0].id == "R-early" and .[1].card == $a' "$log" > /dev/null \
      || fail "after act $rc, the retry of $a does not have one row of its own beside the early one of the same second: $out $(cat "$log")"
  done
}

# Self-heals entries heff4bffdcc2f and ha9ba576c731e. Bug it catches: `retry <issue> --usd` ended a card stuck in flight
# (unstick(): here its process is gone) and blocked it before it checked the raise, then refused the raise and said
# nothing changed. Card c20261101T000000-main-7 spent $6 (a build of 300000 output tokens of claude-opus-5-5), so a
# raise to $5 is refused, and the card is not blocked.
t_retryusdnounstick() {
  setup "[$(issue 7 2026-01-01)]"; local c=c20261101T000000-main-7 out rc
  { jq -cn --arg c "$c" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "worktree", time: "2026-11-01T00:00:10Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      pid: 2147483646, started: "Sun Nov  1 00:00:05 2026"}'
    jq -cn --arg c "$c" '{card: $c, issue: 7, step: "build", time: "2026-11-01T00:01:00Z", tokens: {claude: 300000, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: 300000}}'; } >> "$ST/cards.jsonl"
  out=$(loop retry 7 --usd 5 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"spent \$6"*"nothing changed"* ]] || fail "retry 7 --usd 5 (exit $rc) of a card that spent \$6 was not refused for what it spent: $out"
  [ -z "$(st 'select(.card == "'"$c"'" and .step == "blocked")')" ] \
    || fail "the refused raise still blocked the stuck card $c: $out $(st 'select(.step == "blocked")')"
}

# Self-heals entry hdd6a839e97a4. Bug it catches: the raise was checked only before unstick(), so a worker that wrote
# its $6 to <card>.spent after that scan and died before unstick() read its process got blocked with the $6, then the
# check under the lock refused the raise and said nothing changed. The card's worker is a real process, alive when
# retry starts: it waits on a FIFO, then writes its $6 to <card>.spent and exits. The first check's archive read (the
# first gzip call, after its scan of .spent; one archive file is there to be read) gives it the go and waits for it to
# exit (EOF on a second FIFO, which only the worker holds open), so unstick() then finds its process gone.
t_retryusdunstickrace() {
  setup "[$(issue 7 2026-01-01)]"; local c=c20261101T000000-main-7 d=$T/$CASE out rc w s
  mkdir -p "$ST/archive" "$d/cards" && printf '' | gzip > "$ST/archive/retried-2026-10.jsonl.gz" || fail "the archive fixture could not be written"
  jq -cn '{step: "build", tokens: {claude: 300000, codex: 0}, model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: 300000}}' \
    > "$d/spent" || fail "the .spent fixture could not be written"
  mkfifo "$d/go" "$d/gone" || fail "the worker's FIFOs could not be made"
  # Started from a subshell that ends at once, so the worker is not this shell's child and leaves no zombie at its exit.
  ( ( exec 3<>"$d/gone"; read -r _ < "$d/go"; cp "$d/spent" "$d/cards/$c.spent" ) > /dev/null 2>&1 & echo $! > "$d/pid" )
  w=$(<"$d/pid"); s=$(p_started "$w") && [ -n "$s" ] || { kill "$w" 2>/dev/null; fail "the worker's start time could not be read"; }
  { jq -cn --arg c "$c" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}'
    jq -cn --arg c "$c" --argjson p "$w" --arg s "$s" '{card: $c, issue: 7, step: "worktree", time: "2026-11-01T00:00:10Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main",
      pid: $p, started: $s}'; } >> "$ST/cards.jsonl"
  # gzip's first call gives the worker its go and waits for its exit, then each call runs the real gzip.
  printf '#!/usr/bin/env bash\nif mkdir %q 2>/dev/null; then echo go > %q; cat %q > /dev/null; fi\nexec %q "$@"\n' "$d/went" "$d/go" "$d/gone" "$(command -v gzip)" > "$STUB/gzip" \
    && chmod +x "$STUB/gzip" || { kill "$w" 2>/dev/null; fail "the gzip stub could not be written"; }
  out=$(loop retry 7 --usd 5 2>&1); rc=$?
  rm -f "$STUB/gzip"; kill "$w" 2>/dev/null
  # went: gzip gave the go, then waited for the worker's exit (block() takes .spent onto the blocked line, so not that).
  [ -e "$d/went" ] && ! p_alive "$w" "$s" || fail "the worker did not write its .spent and exit during the first check, so the race was not forced: $out"
  [ "$rc" != 0 ] && [[ $out == *"spent \$6"*"nothing changed"* ]] || fail "retry 7 --usd 5 (exit $rc) with a late \$6 .spent was not refused for what it spent: $out"
  [ -z "$(st 'select(.card == "'"$c"'" and .step == "blocked")')" ] \
    || fail "the refused raise still blocked the stuck card $c, whose \$6 .spent came after the first check: $out $(st 'select(.step == "blocked")')"
}

# Self-heals entry heaec5edf404b. Bug it catches: the raise's check hid the archive readers' errors, so a monthly
# archive file that gzip cannot read refused `retry 7 --usd 50` without naming the file to mend.
t_retryusdarchive() {
  setup "[$(issue 7 2026-01-01)]"; local f=$ST/archive/retried-2026-10.jsonl.gz out rc
  mkdir -p "$ST/archive" && echo 'not gzip' > "$f" || fail "the archive fixture could not be written"
  out=$(loop retry 7 --usd 50 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"$f"* ]] && [[ $out == *"cannot be checked; nothing changed"* ]] \
    || fail "retry 7 --usd 50 (exit $rc) with an unreadable $f was not refused naming that file: $out"
}

# Self-heals entry h864bb22ddde2. Bug it catches: the notice of the `Depends on:` line that holds the issue went to
# stderr alone, and on a retry that succeeds the Board shows the last stdout line, so it said the issue can be picked
# again and never named the line. Issue #7 has an empty `Depends on:` line; its blocked card is given back.
t_retrydepsout() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "body of 7\n\nDepends on:\n"')]"; local out
  rhblocked c20261101T000000-main-7 2026-11-01T00:01:00Z 'build: stopped' >> "$ST/cards.jsonl"
  out=$(loop retry 7 2>/dev/null) || fail "retry 7 of a blocked card failed: $out"
  [[ $(tail -n 1 <<<"$out") == "conveyor: issue #7 waits on "*"the pick does not take it while that line stands" ]] \
    || fail "the last stdout line of a retry of #7, held by its empty Depends on: line, does not name that line: $out"
}

# Self-heals entry hc1baaaab9d36. Bug it catches: an engine before ASKHELD held #7 for its card's question and, on a
# Foreman's retry after the owner answered in a comment, gave the card back with no ownerSaid. The recovery retry now
# releases that hold (askheld(): old, back), but kept no answer, so the next card's brief (saidbody()) had none and
# asked the same again. The fixture is that engine's state: the card's blocked line given back to the retried file,
# the hold in moved.json two minutes after the block and no note in ask-held.json, and the owner's comment after it.
t_retryoldsaid() {
  local c=c20261101T000000-main-7 out
  setup "[$(issue 7 2026-01-01 | jq -c '.comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:05:00Z", body: "Use b.txt"}]')]"
  out=$(loop control hold 7 2>&1) || fail "control hold 7 failed: $out"
  rhblocked "$c" 2026-11-01T00:01:00Z 'build: the session changed nothing and asks the owner: Which file?' \
    '{retriedAt: "2026-11-01T00:04:00Z", retriedBy: "foreman"}' > "$ST/retried.jsonl"
  jq -cn '{"7": {col: "held", at: "2026-11-01T00:03:00Z"}}' > "$ST/moved.json" && rm -f "$ST/ask-held.json" \
    || fail "the old engine's hold could not be written"
  out=$(CONVEYOR_RETRYBY=foreman loop retry 7 2>&1) && [[ $out == *"is released"* ]] \
    || fail "the Foreman's retry of #7, given back by an old engine after the owner's answer, did not release its hold: $out"
  [ "$(jq -c --arg c "$c" 'select(.card == $c and .step == "blocked") | .ownerSaid' "$ST/retried.jsonl")" = '[{"at":"2026-11-01T00:05:00Z","text":"Use b.txt"}]' ] \
    || fail "the release kept no answer of the owner on card $c's blocked line: $out $(cat "$ST/retried.jsonl")"
  fx_in 'saidbody 7 "{\"number\":7,\"body\":\"body of 7\"}" | jq -r .body'
  [ "$RC" = 0 ] && grep -qx '> Use b.txt' "$T/$CASE/run.out" \
    || fail "the brief's issue part of #7 (saidbody, exit $RC) does not hold the owner's answer: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h0ec4bb8c438e. Bug it catches: `retry` of a card stopped for the owner's yes compared its kept
# body with the issue as GitHub shows it now, while its next card reads the body the owner released (relbody(),
# lib/pick.sh). #7 was released, then its visible-change section was edited: retry said the next card is built from
# nothing, but that card compares the released body, the one its review read, and stops again for the yes.
t_retryyesrelbody() {
  local out yes rel=$'Do X.\n\n## What customers or staff will see\nA Pay button.'
  resumesetup 7
  fx_in 'printf %s "$YES"'; yes=$(<"$T/$CASE/run.out")
  [[ $yes == "visible to customers or staff: needs "* ]] || fail "the engine's yes reason could not be read: $yes"
  portkept 7 c1-7 "${yes}guests see a new Pay button" 'echo pay > pay.txt' "$YES"$'\nVERDICT: GO'
  jq -cn --arg b "$rel" '{number: 7, title: "title 7", body: $b, labels: [], milestone: null}' > "$K/c1-7.body" || fail "the kept body could not be written"
  mkdir -p "$ST/released-bodies" && printf %s "$rel" > "$ST/released-bodies/7.md" && printf 'title 7' > "$ST/released-bodies/7.title" \
    && jq -c --arg s "$(printf %s "$rel" | p_sha256)" '.released["7"] = {at: "2026-11-01T00:00:00Z", sum: $s}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the release of #7 could not be written"
  jq -c --arg b "${rel/A Pay button/A Pay button and a Tip button}" 'map(if .number == 7 then .body = $b else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#7's body on GitHub could not be edited"
  out=$(loop retry 7 2>&1) || fail "retry 7 failed: $out"
  [[ $out == *"its next card stops again for "* && $out != *"built from nothing"* ]] \
    || fail "retry 7 did not say, from the body the owner released, that its next card stops again for the yes: $out"
}

# Runs locked retry 7 with a stalled gh issue view stub and a timeout wrapper that records args and shrinks 20s to 1s so
# the case verifies real timeout termination without waiting 20s.
rhghbound() { # <label for failure messages>
  local real_timeout out
  real_timeout=$(command -v timeout) && [ -n "$real_timeout" ] || fail "timeout is not on PATH"
  rm -f "$STUB/gh.args" "$STUB/gh.done" "$STUB/timeout.args"
  # stub: stalls on gh issue view to verify retry() bounds it under the $STATE lock
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nsleep 2\n: > %q\n' "$STUB/gh.args" "$STUB/gh.done" > "$STUB/gh" # sleep: gh stub stalls longer than the wrapper's 1s timeout so timeout must kill it before gh.done is created
  chmod +x "$STUB/gh" || fail "the gh stub could not be written"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\n[ "$1" = 20 ] && [ "${2:-}" = gh ] && set -- 1 "${@:2}"\nexec %q "$@"\n' "$STUB/timeout.args" "$real_timeout" > "$STUB/timeout" \
    && chmod +x "$STUB/timeout" || fail "the timeout wrapper could not be written"
  fx_in 'hash -r; locked retry 7'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] || fail "retry 7 ($1) failed with exit $RC: $out"
  grep -qxF 'issue view 7 --json number,title,body,labels,milestone' "$STUB/gh.args" 2>/dev/null \
    || fail "retry 7 ($1) did not reach gh issue view: $(cat "$STUB/gh.args" 2>/dev/null)"
  # fixed limit: asserts the exact timeout 20 bound that retry() passes (matching lib/issues.sh:213)
  grep -qxF '20 gh issue view 7 --json number,title,body,labels,milestone' "$STUB/timeout.args" 2>/dev/null || fail "retry 7 ($1) ran gh issue view without timeout 20: $(cat "$STUB/timeout.args" 2>/dev/null)"
  [ ! -e "$STUB/gh.done" ] || fail "retry 7 ($1) let gh issue view finish instead of timing it out"
  [[ $out == *"its next card starts from the kept patch "* ]] \
    || fail "retry 7 ($1) did not fall back to the generic kept-patch message after timeout: $out"
  jq -e 'select(.card == "c1-7" and .step == "blocked")' "$ST/retried.jsonl" >/dev/null \
    || fail "retry 7 ($1) did not move c1-7 to retried.jsonl: $(cat "$ST/retried.jsonl" 2>/dev/null)"
  ( flock -n 9 ) 9>>"$ST/cards.jsonl" || fail "retry 7 ($1) left the \$STATE lock held"
}

# Bug it catches: retry() ran an unbounded gh issue view on the yeskept branch (lib/issues.sh:142) while holding the
# global $STATE flock 9 lock, so a stalled GitHub response locked the whole belt.
t_retryyesghbound() {
  local yes
  resumesetup 7
  fx_in 'printf %s "$YES"'; yes=$(<"$T/$CASE/run.out")
  [[ $yes == "visible to customers or staff: needs "* ]] || fail "the engine's yes reason could not be read: $yes"
  portkept 7 c1-7 "${yes}guests see a new Pay button" 'echo pay > pay.txt' "$YES"$'\nVERDICT: GO'
  jq -cn '{number: 7, title: "title 7", body: "Do X.", labels: [], milestone: null}' > "$K/c1-7.body" \
    || fail "the kept body could not be written"
  rhghbound yeskept
}

# Bug it catches: retry() ran an unbounded gh issue view on the rebase-conflict branch (lib/issues.sh:161) while holding
# the global $STATE flock 9 lock, so a stalled GitHub response locked the whole belt.
t_retryconfghbound() {
  resumesetup 7
  portkept 7 c1-7 'rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt' 'echo pay > pay.txt'
  jq -cn '{number: 7, title: "title 7", body: "Do X.", labels: [], milestone: null}' > "$K/c1-7.body" \
    || fail "the kept body could not be written"
  rhghbound conflict
}
