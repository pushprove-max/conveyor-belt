#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the section `# What the review will check` (willcheck(), lib/willcheck.sh) of the build session's
# prompt (cardbuild(), lib/card.sh) and of the fix session's prompt (cardfix(), lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# The clock each case pins (CONVEYOR_NOW): 2026-06-30T00:00:00Z, so a record's age does not hang on the host's clock.
WCNOW=1782777600
# wcrecs <file> <spec json>: review lines in $ST/<file>.jsonl, from <spec>, a list of [<card>, <days before WCNOW>,
# <finding>, <how>]: how is "accepted" (on the judge's accepted list), "declined" (on its declined list), "unjudged" (a
# [P<n>] line of the line's tail, with no judge record), "unruled" (that tail, with the record of a judge that failed:
# no accepted list) or "reused" (that tail on a line that reuses an earlier review).
wcrecs() {
  jq -cn --argjson s "$2" --argjson now "$WCNOW" '$s[] | {card: .[0], issue: 7, step: "review", time: ($now - .[1] * 86400 | todate), result: "NO-GO"}
    + ({n: 1, finding: .[2], reason: "real", cost: "none"} as $f
      | if .[3] == "accepted" then {judge: {accepted: [$f]}} elif .[3] == "declined" then {judge: {accepted: [], declined: [$f]}}
        elif .[3] == "reused" then {tail: .[2], reused: "2026-01-01T00:00:00Z"}
        elif .[3] == "unruled" then {tail: .[2], judge: {failed: "no decision line", decided: 0}} else {tail: .[2]} end)' >> "$ST/$1.jsonl" \
    || fail "the $1 records could not be written"
}
# wcarch <name> <spec json>: those review lines in the archive file <name>.jsonl.gz, as an archive run leaves them.
wcarch() { mkdir -p "$ST/archive" && wcrecs "archive/$1" "$2" && gzip "$ST/archive/$1.jsonl" || fail "the archive file $1 could not be written"; }
# wcissue <body> [<title>]: issue 7 with <body> (and <title>), as card() holds it.
wcissue() { issue 7 2026-01-01 | jq -c --arg b "$1" --arg t "${2:-}" '.body = $b | if $t == "" then . else .title = $t end'; }
# The fixture of the cases on the section's length: 20 accepted findings on the long path WCLONG (finding i, i + 1 days
# old, of <words> words and <tail>) in the card records, and in ISSUE (the caller's) issue 7 that names WCLONG, with
# 6 Done-when items of 55 words each.
WCLONG=lib/a-folder-with-a-long-name-for-the-limit/a-second-folder/a.sh
wclong() { # <words> <tail>
  local long
  wcrecs cards "$(jq -cn --arg p "$WCLONG" --argjson w "$1" --arg t "$2" '[range(20) as $i | ["c\($i)", ($i + 1), "[P2] \($p):\($i) Finding \($i) \("word " * $w)\($t)", "accepted"]]')"
  long=$(for k in item test docs item item item; do printf -- '- %s\n' "$(printf "$k %.0s" $(seq 1 55))"; done)
  ISSUE=$(wcissue "Fix \`$WCLONG\`."$'\n\n## Done when\n'"$long")
}
# The section of <prompt>: its heading line to the next heading.
wcsect() { awk '$0 == "# What the review will check" { s = 1; print; next } s && /^# / { exit } s' <<<"$1"; }

# D1 and D2. Bugs: a finding the review accepted on a file the issue names, in the last 30 days, is not in the section:
# one the judge accepted (cards.jsonl) or one of a review with no judge (retried.jsonl, a card given back by retry);
# the newest is not first; one given on two review lines of a card is listed twice; one whose file is under a folder
# the issue's path leaves out (conveyor/lib/a.sh for lib/a.sh, which main does not have) is missed; one on another
# file whose path ends with the named one (conveyor/README.md for README.md, which main has) is listed; one on the
# named file itself is missed when main tracks it beside such a file (README.md:20, the retried one); one of a
# review whose judge failed (no
# accepted list: the review's findings stand) is left out; one on a file the issue names only in its title (as a flaky
# test issue does) is missed; one on a file with no extension (conveyor/tests/stubs/codex) is missed; one whose card
# the archive run took out of the live records (two days after it ended), of the card records or the retried ones, is
# missed. Or one is that must not be: older than 30 days, on another file, on a path whose last word is only a word
# of the issue (codex), declined by the judge, or of a reused review (which repeats the review it reuses). An item is
# not named under its kind (D1 and D4 under one test rule), its text is cut into the section in place of its number,
# or a kind's rule is not the review prompt's own bullet.
t_willcheckfiles() {
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$R/conveyor/lib" && echo a > "$R/conveyor/lib/a.sh" && echo r > "$R/README.md" && echo r > "$R/conveyor/README.md" \
    && git -C "$R" add -f README.md conveyor/lib/a.sh conveyor/README.md && git -C "$R" commit -qm files || fail "main's files could not be committed"
  wcrecs cards '[["c11", 0.05, "[P2] conveyor/README.md:3 Another README.", "accepted"],
    ["c1", 4, "[P2] conveyor/lib/a.sh:12 The lock is read twice. Proof: an earlier round.", "accepted"],
    ["c1", 3, "[P2] conveyor/lib/a.sh:12 The lock is read twice. Proof: run it. At conveyor/lib/a.sh:12: `x`", "accepted"],
    ["c2", 40, "[P1] lib/a.sh:5 An old finding.", "accepted"], ["c3", 2, "[P2] lib/other.sh:1 Another file.", "accepted"],
    ["c4", 1, "[P2] lib/a.sh:7 The judge declined it.", "declined"], ["c5", 1, "[P2] lib/a.sh:8 A reused review.", "reused"],
    ["c8", 0.2, "[P2] lib/t.test.sh:4 Named in the title.", "accepted"], ["c10", 0.1, "[P2] tools/codex:2 A word is no path.", "accepted"]]'
  wcrecs retried '[["c6", 1, "[P3] README.md:20 A stale name stays! It reads badly.", "unjudged"]]'
  wcarch cards-2026-06 '[["c9", 3.5, "[P2] conveyor/tests/stubs/codex:19 The stub drops its exit code.", "accepted"]]'
  wcarch retried-2026-06 '[["c7", 0.5, "[P1] lib/a.sh:30 A failed judge leaves it.", "unruled"]]'
  ISSUE=$(wcissue $'Fix `lib/a.sh`, README.md and the codex stub, conveyor/tests/stubs/codex.\n\n## Done when\n- A test shows the lock is read once\n- The docs page says so\n- The lock is taken once\n- A test shows the flake is gone' \
    'Flaky test: lib/t.test.sh fails at random') fx_in 'export CONVEYOR_NOW='"$WCNOW"'; willcheck c1-7 "$ISSUE"; printf "%s\n" "@@" "$REVIEWT"'
  local out rv s
  out=$(cat "$T/$CASE/run.out"); rv=${out#*$'\n@@\n'}; s=${out%%$'\n@@\n'*}
  [ "$RC" = 0 ] && [ "$(head -n 2 <<<"$s")" = "# What the review will check
The review holds each line of the issue's Done when (D1 is its first line) to the reviewer's rule for its kind, as the review prompt words it:" ] \
    && [ "$(sed -n '3,5s/: .*//p' <<<"$s" | tr '\n' ' ')" = "- D1, D4 (test) - D2 (docs) - D3 (behaviour) " ] && [ "$(tail -n 6 <<<"$s")" = "Review findings accepted in the last 30 days on the files this issue names, newest first:
- lib/t.test.sh:4 Named in the title.
- lib/a.sh:30 A failed judge leaves it.
- README.md:20 A stale name stays!
- conveyor/lib/a.sh:12 The lock is read twice.
- conveyor/tests/stubs/codex:19 The stub drops its exit code." ] \
    || fail "the section of an issue naming lib/a.sh, README.md and conveyor/tests/stubs/codex, and lib/t.test.sh in its title (exit $RC), has not its 4 items under their 3 kinds and its 5 accepted findings (2 of the archive), newest first: $out"
  # Each rule line is the review prompt's bullet for that kind, read from REVIEWT as the engine has it.
  grep -qxF -- "- every test the change adds$(sed -n 's/^- every test the change adds//p' <<<"$rv")" <<<"$(sed -n 's/^- D1, D4 (test): /- /p' <<<"$s")" \
    && grep -qF "D3 (behaviour): wrong results, edge cases, failure paths and callers the change breaks. Trace each changed branch in the diff" <<<"$s" \
    && grep -qF "D2 (docs): a changed behaviour with no test, a test that cannot fail, and comments, rule text or docs the change leaves untrue." <<<"$s" \
    || fail "the rules of the section are not the review prompt's bullets for test, behaviour and docs: $s"
}

# The archive run (archiverun(), lib/archive.sh), which the loop runs while card workers build, moves a finished card's
# lines from the live records to the archive. What must stay true: a finding is in one of willcheck()'s reads, before
# the move or after it. Bug: willcheck() read the archive, the run moved the card, then willcheck() read the live
# records, and the card's accepted finding was in neither read. The case stops willcheck() after its archive reads
# and the retried records, as its last live read (recs()) begins, starts the real archive run, and lets willcheck() go
# on once that run holds the archive's lock, or waits for it. Bug, too: a lock let go before that last read (stopped
# inside the archive reads, the run still waited, so such a lock passed).
t_willcheckmove() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn --arg t "$(jq -rn 'now - 3 * 86400 | todate')" '{card: "c1", issue: 7, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok"} as $b
    | ($b + {step: "picked"}), ($b + {step: "review", result: "NO-GO", judge: {accepted: [{n: 1, finding: "[P2] lib/a.sh:3 A moved finding.", reason: "real", cost: "none"}]}}),
      ($b + {step: "closed", reason: "shut by the owner"})' > "$ST/cards.jsonl" || fail "the card records could not be written"
  ISSUE=$(wcissue 'Fix `lib/a.sh`.') fx_in 'export CONVEYOR_NOW=$EPOCHSECONDS; eval "wcold_$(declare -f recs)"
    recs() { [ -z "${WCSTOP:-}" ] || { ev_signal read && ev_wait go; } || return; wcold_recs "$@"; } # WCSTOP: willcheck()'"'"'s read alone, not the archive run'"'"'s
    WCSTOP=1 willcheck c1-7 "$ISSUE" > "$T/$CASE/wc" & w=$!
    ev_wait read || exit 3
    ( flock() { if [ "$1" != 5 ]; then command flock "$@"; elif command flock -n 5; then echo got > "$T/$CASE/lock"; ev_signal lock
        else echo waits > "$T/$CASE/lock"; ev_signal lock; command flock 5; fi; }; archiverun ) & a=$!
    ev_wait lock || exit 3; [ "$(cat "$T/$CASE/lock")" != got ] || wait "$a"
    ev_signal go; wait "$w"; echo "wc $?"; wait "$a"; echo "archive $?"'
  grep -qx 'wc 0' "$T/$CASE/run.out" && grep -qx 'archive 0' "$T/$CASE/run.out" && grep -qx -- '- lib/a.sh:3 A moved finding.' "$T/$CASE/wc" && ! grep -q '"c1"' "$ST/cards.jsonl" \
    && [ -n "$(gzip -dc "$ST"/archive/cards-*.jsonl.gz 2>/dev/null | grep '"review"')" ] \
    || fail "the section willcheck() made while the archive run moved card c1 (lock: $(cat "$T/$CASE/lock" 2>/dev/null)) has not its finding lib/a.sh:3, or the run did not move it: $(cat "$T/$CASE/run.out") @@ $(cat "$T/$CASE/wc" 2>/dev/null) @@ $(cat "$ST/cards.jsonl")"
}

# D3. Bugs: 20 matching findings make the section 2,000 characters or more, or more than 5 findings are listed, or
# the ones kept are not the newest. With the 6 items of a split slice and a fix's own 2 long findings, the section
# passes 2,000, or the own findings are not first: the characters cut first; with no item, the count of 5. A fix
# whose own review gave 6 findings loses one to the count of 5, which counts the older findings alone.
t_willcheckcut() {
  setup "[$(issue 7 2026-01-01)]"
  local p=$WCLONG ISSUE
  wclong 60 '. Proof: x'
  local own; own=$(jq -cn '{line: "[P1] lib/own.sh:3 Own finding one \("word " * 60). Proof: x"}, {line: "[P2] lib/own.sh:9 Own finding two \("word " * 60)."}')
  local six; six=$(jq -cn 'range(6) as $i | {line: "[P2] lib/own.sh:\($i) Own short finding \($i)."}')
  ISSUE=$ISSUE fx_in 'export CONVEYOR_NOW='"$WCNOW"'; willcheck c1-7 "$ISSUE" '"${own@Q}"'; echo "@@"; I=$(jq -c --arg b "Fix '"$p"'." ".body = \$b" <<<"$ISSUE")
      willcheck c1-7 "$I"; echo "@@"; willcheck c1-7 "$I" '"${six@Q}"
  local out a b c k
  out=$(cat "$T/$CASE/run.out"); a=${out%%$'\n@@\n'*}; b=${out#*$'\n@@\n'}; c=${b#*$'\n@@\n'}; b=${b%%$'\n@@\n'*}; k=$(grep -c "^- $p:" <<<"$a")
  # The 3 kinds' rules, the 2 own findings and the newest that fit after them: fewer than 5 in all, as the next (a
  # line as long as the first of them) would take the section past 2,000.
  [ "$RC" = 0 ] && [ "${#a}" -lt 2000 ] && [ "$(grep -c '^- D' <<<"$a")" = 3 ] && [ "$k" -ge 1 ] && [ "$k" -lt 3 ] \
    && [ "$(grep -o '^- [^ ]*:[0-9]*' <<<"$a" | tr '\n' ' ')" = "- lib/own.sh:3 - lib/own.sh:9 $(for ((i = 0; i < k; i++)); do printf -- '- %s:%s ' "$p" "$i"; done)" ] \
    && [ $(( ${#a} + 1 + $(grep -m 1 "^- $p:0 " <<<"$a" | tr -d '\n' | wc -c) )) -ge 2000 ] \
    || fail "the section of a fix on an issue with 6 items, 2 own findings and 20 findings is ${#a} characters, or does not keep its own and the newest that fit (exit $RC): $a"
  [ "${#b}" -lt 2000 ] && [ "$(grep -c "^- $p:" <<<"$b")" = 5 ] && [ "$(grep -o '^- [^ ]*:[0-9]*' <<<"$b" | tr '\n' ' ')" = "$(for i in 0 1 2 3 4; do printf -- '- %s:%s ' "$p" "$i"; done)" ] \
    || fail "the section of an issue with no item and 20 findings is ${#b} characters, or does not list the newest 5: $b"
  [ "${#c}" -lt 2000 ] && [ "$(grep -o '^- lib/own.sh:[0-9]*' <<<"$c" | tr '\n' ' ')" = "$(for i in 0 1 2 3 4 5; do printf -- '- lib/own.sh:%s ' "$i"; done)" ] \
    && [ "$(sed -n 2p <<<"$c" | cut -c1-20)" = "This review's findin" ] && [ "$(grep -c "^- $p:" <<<"$c")" -ge 1 ] \
    || fail "the section of a fix whose review gave 6 short findings does not list all 6 first, then older ones, under 2,000 characters: $c"
}

# Bug: a card with no Done-when item and no matching finding gets a section (a heading with nothing under it). D2: a
# finding on lib/a.sh older than 30 days, with no newer one that the count of 5 would keep in its place, is listed.
t_willchecknone() {
  setup "[$(issue 7 2026-01-01)]"
  wcrecs cards '[["c1", 1, "[P2] lib/other.sh:3 Another file.", "accepted"], ["c2", 31, "[P2] lib/a.sh:5 An old finding.", "accepted"]]'
  ISSUE=$(wcissue 'Fix `lib/a.sh`.') fx_in 'export CONVEYOR_NOW='"$WCNOW"'; willcheck c1-7 "$ISSUE"; echo "rc $?"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "rc 0" ] \
    || fail "willcheck() on an issue with no Done-when item and no finding of the last 30 days on lib/a.sh (one of 31 days ago) printed more than nothing, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The build session's prompt, as cardbuild() gives it, has the section; the card's prompt (sprompt), as brief() makes
# it, has none. Bug: the section was in the brief, so it was in sprompt, which the review, the judge, the review of a
# card that changed nothing (nochange(), lib/followups.sh) and the other sessions read too; and a cut that took it out
# of sprompt for them took the line after it (the approved mockup's) with it.
t_willcheckbuild() {
  setup "[$(issue 7 2026-01-01)]"
  wcrecs cards '[["c1", 1, "[P2] lib/a.sh:3 An earlier finding.", "accepted"]]'
  ISSUE=$(wcissue $'Fix `lib/a.sh`.\n\n## Done when\n- The lock is taken once') fx_in 'export CONVEYOR_NOW='"$WCNOW"'
    c=c1-7 n=7 br="" mode="" from="" fin="" sf="" wt=$FXWT issue=$ISSUE; sprompt=$(brief c1-7 "$ISSUE" header) || exit 3
    began() { :; }; block() { echo "block: $4"; }; buildsession() { printf "%s\n" "$4" > "$T/$CASE/build.p"; echo "{\"sec\":3}"; }
    eval "wcreal_$(declare -f willcheck)"; willcheck() { wcreal_willcheck "$@" | sed "1s/^{.*/{\"willcheckLockSec\":1.25}/"; }
    mutsession() { echo "$7"; }; causekept() { :; }; checked() { record "$1" "$2" "$6" ok "$7"; return 1; }
    cardbuild; printf "%s\n" "$sprompt" > "$T/$CASE/sprompt"'
  local s; s=$(wcsect "$(cat "$T/$CASE/build.p" 2>/dev/null)")
  [ "$(grep -c '^# What the review will check$' "$T/$CASE/build.p" 2>/dev/null)" = 1 ] && grep -qx -- '- lib/a.sh:3 An earlier finding.' <<<"$s" \
    && grep -q '^- D1 (behaviour): ' <<<"$s" && grep -qx '# Card record' "$T/$CASE/sprompt" && ! grep -q 'What the review will check' "$T/$CASE/sprompt" \
    || fail "the build prompt cardbuild() gave has not one section with D1 and lib/a.sh:3, or the card prompt has it too (exit $RC): $(cat "$T/$CASE/build.p" 2>/dev/null) @@ $(cat "$T/$CASE/run.out")"
  # Bugs: cardbuild() did not ask willcheck() for its times, left them out of the build step line, or told them to the
  # session; or the card records' schema (pylib/schema.py) refused the line, so record() blocked the card.
  local b; b=$(jq -c 'select(.card == "c1-7" and .step == "build") | {sec, willcheckLockSec}' "$ST/cards.jsonl" 2>/dev/null)
  [ "$b" = '{"sec":3,"willcheckLockSec":1.25}' ] && ! grep -q '^{' "$T/$CASE/build.p" && ! grep -q 'block:' "$T/$CASE/run.out" \
    || fail "the stored build line of c1-7 is not the session's sec 3 with willcheckLockSec 1.25 of willcheck()'s times line, or the card blocked, or the prompt has that line: $b @@ $(cat "$T/$CASE/run.out") @@ $(cat "$T/$CASE/build.p" 2>/dev/null)"
}

# The fix session's prompt, as cardfix() gives it to session(): its section lists this review's findings first, then
# the accepted findings of the last 30 days, after the card's prompt. Bugs: the fix gets no section, or this review's
# findings come after the older ones, or once more among them.
t_willcheckfix() {
  ckpt after_nogo
  # c2's finding is the review's own a.txt:2, on a file the issue names: listed once, first (no copy among the older ones).
  wcrecs cards '[["c3", 2, "[P2] lib/bb.txt:1 An earlier finding.", "accepted"], ["c2", 1, "[P2] a.txt:2 the second line is not the one the issue asks for", "accepted"]]'
  afterrun "$(wcissue $'Fix `lib/bb.txt` and `a.txt`.\n\n## Done when\n- The second line is right')" "export CONVEYOR_NOW=$WCNOW" \
    'c=c7 n=7 rline="" fixed=0 br=""; sprompt=$'"'"'Conveyor card c7.\n\n# Rules\nthe rules'"'"'
    eval "wcreal_$(declare -f willcheck)"; willcheck() { wcreal_willcheck "$@" | sed "1s/^{.*/{\"willcheckSec\":2.5}/"; }
    session() { printf "%s\n" "$2" > "$T/$CASE/fix"; echo "{\"sec\":3}"; }; checked() { record "$1" "$2" "$6" ok "$7"; }; cardfix'
  local s; s=$(wcsect "$(cat "$T/$CASE/fix" 2>/dev/null)")
  [ "$(grep -c '^# What the review will check$' "$T/$CASE/fix" 2>/dev/null)" = 1 ] && grep -q '^the rules$' "$T/$CASE/fix" \
    && [ "$(tail -n 3 <<<"$s")" = "This review's findings first, then review findings accepted in the last 30 days on the files this issue names, newest first:
- a.txt:2 the second line is not the one the issue asks for
- lib/bb.txt:1 An earlier finding." ] \
    || fail "the fix prompt cardfix() gave after the NO-GO on a.txt:2 has not one section, with that finding first and lib/bb.txt:1 after it: $(cat "$T/$CASE/fix" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  # Bugs: cardfix() did not ask willcheck() for its times, left them out of the fix step line, or told them to the
  # session; or the card records' schema refused the line, so record() blocked the card.
  local x; x=$(jq -c 'select(.card == "c7" and .step == "fix") | {sec, willcheckSec}' "$ST/cards.jsonl" 2>/dev/null)
  [ "$x" = '{"sec":3,"willcheckSec":2.5}' ] && ! grep -q '^{' "$T/$CASE/fix" \
    || fail "the stored fix line of c7 is not the session's sec 3 with willcheckSec 2.5 of willcheck()'s times line, or the prompt has that line: $x @@ $(cat "$T/$CASE/run.out") @@ $(cat "$T/$CASE/fix" 2>/dev/null)"
}

# willcheck() holds $STATE.checked.lock only for its reads: the archive run and a retry (archwrite(), moveout()), which
# move lines under that lock, wait for the reads and never for the filter (jq) of what was read. Bugs: the filter ran
# with the lock still held; the wait for the lock was not told apart from the scan (counted in willcheckSec, or not
# given); a time under 1 s was given; the times line came without times asked, or the section changed with it.
# The lock is held for real, by a holder that sleeps 1.2 s once willcheck() waits for it (the sleep is the hold, not a
# poll; the filter sleeps the same way to make a slow scan): a stub of flock or of the clock could not show that the
# real lock is free when the filter runs, nor that the real wait is what willcheckLockSec gives.
# noCache (test.files in .conveyor/project.json): its times hang on the host's clock and load, so a kept pass proves nothing.
wclockhold() { ( exec 5>>"$STATE.checked.lock"; command flock -x 5 || exit 1; ev_signal held; ev_wait waits || exit 1; sleep 1.2 ) & } # sleep: the real hold of the lock, which willcheckLockSec must time
wcslowscan() { sleep 1.2; } # sleep: the slow scan itself, which willcheckSec must time
t_willchecklock() {
  setup "[$(issue 7 2026-01-01)]"
  wcrecs cards '[["c1", 1, "[P2] lib/a.sh:3 An earlier finding.", "accepted"]]'
  ISSUE=$(wcissue $'Fix `lib/a.sh`.\n\n## Done when\n- The lock is taken once') fx_in 'export CONVEYOR_NOW='"$WCNOW"'
    jq() { case " $* " in *" --argjson dw "*) if command flock -n -x "$STATE.checked.lock" true; then echo free; else echo held; fi >> "$T/$CASE/lock"
      [ -z "${WCSLOW:-}" ] || wcslowscan;; esac; command jq "$@"; }
    flock() { [ "$1" != -s ] || [ -z "${WCHOLD:-}" ] || ev_signal waits; command flock "$@"; }
    '"$(declare -f wclockhold wcslowscan)"'
    wclockhold; h=$!
    ev_wait held || exit 3
    WCHOLD=1 willcheck c1-7 "$ISSUE" "" times > "$T/$CASE/held"; echo "held $?"; wait "$h"; echo "holder $?"
    WCSLOW=1 willcheck c1-7 "$ISSUE" "" times > "$T/$CASE/slow"; echo "slow $?"
    willcheck c1-7 "$ISSUE" "" times > "$T/$CASE/fast"; echo "fast $?"
    willcheck c1-7 "$ISSUE" > "$T/$CASE/plain"; echo "plain $?"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$out" = $'held 0\nholder 0\nslow 0\nfast 0\nplain 0' ] && [ "$(sort -u "$T/$CASE/lock" 2>/dev/null)" = free ] \
    && [ "$(wc -l < "$T/$CASE/lock")" = 4 ] \
    || fail "willcheck() ran its filter while \$STATE.checked.lock was held (each run's lock state at the filter: $(tr '\n' ' ' < "$T/$CASE/lock" 2>/dev/null)), or a run failed: $out"
  head -n 1 "$T/$CASE/held" | jq -e '.willcheckLockSec >= 1 and .willcheckLockSec < 60 and (has("willcheckSec") | not) and keys == ["willcheckLockSec"]' >/dev/null \
    || fail "willcheck() that waited 1.2 s for the lock held by another reader and scanned at once did not give that wait as willcheckLockSec alone: $(head -n 1 "$T/$CASE/held")"
  # The bound under 60 also catches a time given in milliseconds (1200 for the 1.2 s), not in seconds.
  head -n 1 "$T/$CASE/slow" | jq -e '.willcheckSec >= 1 and .willcheckSec < 60 and keys == ["willcheckSec"]' >/dev/null \
    || fail "willcheck() whose filter took 1.2 s with the lock free did not give that scan as willcheckSec alone, in seconds: $(head -n 1 "$T/$CASE/slow")"
  [ "$(head -n 1 "$T/$CASE/fast")" = '{}' ] \
    || fail "willcheck() with no wait for the lock and a fast scan gave times under 1 s: $(head -n 1 "$T/$CASE/fast")"
  [ "$(head -n 1 "$T/$CASE/plain")" = '# What the review will check' ] && [ "$(tail -n +2 "$T/$CASE/held")" = "$(cat "$T/$CASE/plain")" ] \
    || fail "willcheck() asked for no times printed a times line, or the section after the times line is not the section: $(cat "$T/$CASE/plain") @@ $(cat "$T/$CASE/held")"
}

# willsplit() and willtimed(), on what willcheck() and a session can give. Bugs: the times line stays in the section,
# or a section-less output keeps the times as the section; a key that is not one of the two times, or a time that is
# not a number, gets onto the step line; a times line that is not one JSON object breaks the line, or a line that is not
# one object is lost.
t_willchecktimed() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 's=$'"'"'{"willcheckSec":2}\n# What the review will check\n- D1'"'"'; willsplit s w; printf "%s|%s\n" "$w" "${s//$'"'"'\n'"'"'/;}"
    s="{}"; willsplit s w; printf "%s|%s\n" "$w" "$s"
    f="{\"ok\":true}"; willtimed "{\"willcheckSec\":2.5,\"willcheckLockSec\":\"3\",\"other\":1}" "$f"; willtimed "" "$f"; willtimed "not json" "$f"
    willtimed $'"'"'{"willcheckSec":1}\n{"willcheckSec":2}'"'"' "$f"; willtimed "[1]" "$f"; willtimed "{\"willcheckLockSec\":1.5}" "not json"'
  [ "$(cat "$T/$CASE/run.out")" = '{"willcheckSec":2}|# What the review will check;- D1
{}|
{"ok":true,"willcheckSec":2.5}
{"ok":true}
{"ok":true}
{"ok":true}
{"ok":true}
not json' ] || fail "willsplit() and willtimed() on a times line and a section, a times line alone, two times of which one is a string and an other key, no times, not JSON, two objects, a list, and a session line that is not JSON gave: $(cat "$T/$CASE/run.out")"
}

# wcpat <id> <status> <severity> <target> [<area>]: one pattern of the store, as psentry() makes it.
wcpat() { jq -cn --arg id "$1" --arg s "$2" --arg sev "$3" --arg t "$4" --arg a "${5:-}" '{id: $id, tier: "LINT", severity: $sev, summary: "Rule of \($id): keep the lock.", target: $t, signature: "none", area: (if $a == "" then null else $a end), baselinePerWeek: 1, status: $s, dismissReason: null, filedIssue: null, landedSha: null, afterPerWeek: null}'; }

# D1. Bugs: an active pattern (proposed or filed) whose target is a file the issue names (conveyor/lib/a.sh, which
# the issue names as lib/a.sh), or whose area is a folder of one (conveyor/lib/), is not in the section; a dismissed or
# landed one, or one on another file, is; more than 2 are listed, or not the most severe; the patterns do not come
# after this review's own findings and before the older ones; a missing store, or one with no active pattern, changes
# the section.
t_willcheckpatterns() {
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$R/conveyor/lib" && echo a > "$R/conveyor/lib/a.sh" && git -C "$R" add -f conveyor/lib/a.sh && git -C "$R" commit -qm files || fail "main's files could not be committed"
  wcrecs cards '[["c1", 1, "[P2] lib/a.sh:3 An earlier finding.", "accepted"]]'
  local active stale own
  active="[$(wcpat p-target proposed P2 conveyor/lib/a.sh),$(wcpat p-area filed P1 tools/x.sh conveyor/lib/),$(wcpat p-dismissed dismissed P0 lib/a.sh),$(wcpat p-landed landed P0 conveyor/lib/a.sh),$(wcpat p-other proposed P0 lib/other.sh lib/other),$(wcpat p-third proposed P3 lib/a.sh)]"
  stale="[$(wcpat p-dismissed dismissed P0 lib/a.sh),$(wcpat p-landed landed P0 conveyor/lib/a.sh)]"
  own=$(jq -cn '{line: "[P1] lib/own.sh:3 Own finding."}')
  ISSUE=$(wcissue $'Fix `lib/a.sh`.\n\n## Done when\n- The lock is taken once') fx_in 'export CONVEYOR_NOW='"$WCNOW"'; P=${STATE%/*}/testactions/patterns.json
    willcheck c1-7 "$ISSUE" > "$T/$CASE/none"; echo "none $?"
    mkdir -p "${P%/*}"; printf "{\"patterns\":%s}" '"${active@Q}"' > "$P"; willcheck c1-7 "$ISSUE" > "$T/$CASE/active"; echo "active $?"
    willcheck c1-7 "$ISSUE" '"${own@Q}"' > "$T/$CASE/own"; echo "own $?"
    printf "{\"patterns\":%s}" '"${stale@Q}"' > "$P"; willcheck c1-7 "$ISSUE" > "$T/$CASE/stale"; echo "stale $?"'
  [ "$(cat "$T/$CASE/run.out")" = $'none 0\nactive 0\nown 0\nstale 0' ] || fail "willcheck() with no store, an active store and a store of dismissed and landed patterns failed: $(cat "$T/$CASE/run.out")"
  [ "$(tail -n 4 "$T/$CASE/active")" = "Active bug patterns of the files this issue names first, then review findings accepted in the last 30 days on those files, newest first:
- Pattern [p-area]: Rule of p-area: keep the lock.
- Pattern [p-target]: Rule of p-target: keep the lock.
- lib/a.sh:3 An earlier finding." ] \
    || fail "the section of an issue naming lib/a.sh, with 6 patterns in the store ($active), does not list p-area (P1, its area conveyor/lib/) and p-target (P2) alone, before the older finding: $(cat "$T/$CASE/active")"
  [ "$(tail -n 5 "$T/$CASE/own")" = "This review's findings first, then active bug patterns of the files this issue names, then review findings accepted in the last 30 days on those files, newest first:
- lib/own.sh:3 Own finding.
- Pattern [p-area]: Rule of p-area: keep the lock.
- Pattern [p-target]: Rule of p-target: keep the lock.
- lib/a.sh:3 An earlier finding." ] \
    || fail "the section of a fix with its own finding lib/own.sh:3 does not list it first, then the 2 patterns, then the older finding: $(cat "$T/$CASE/own")"
  [ "$(tail -n 2 "$T/$CASE/none")" = "Review findings accepted in the last 30 days on the files this issue names, newest first:
- lib/a.sh:3 An earlier finding." ] && ! grep -q 'Pattern' "$T/$CASE/none" && [ "$(cat "$T/$CASE/stale")" = "$(cat "$T/$CASE/none")" ] \
    || fail "with no store, or a store of a dismissed and a landed pattern only ($stale), the section is not the one with no pattern: $(cat "$T/$CASE/none") @@ $(cat "$T/$CASE/stale")"
}

# Bug: a word with no dot or slash was never a name, so an issue that says `Update LICENSE` (a root file with no
# extension that main tracks) got no line for an active pattern that targets LICENSE. Odd data: `Makefile`, tracked
# only as sub/Makefile, is prose, not the end of that path, so p-make is not listed.
t_willcheckpatroot() {
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$R/sub" && echo a > "$R/LICENSE" && echo a > "$R/sub/Makefile" && git -C "$R" add -f LICENSE sub/Makefile && git -C "$R" commit -qm files \
    || fail "main's files could not be committed"
  mkdir -p "$ST/testactions" && jq -cn --argjson p "[$(wcpat p-license proposed P2 LICENSE),$(wcpat p-make proposed P1 sub/Makefile)]" '{patterns: $p}' > "$ST/testactions/patterns.json" \
    || fail "the patterns store could not be written"
  ISSUE=$(wcissue $'Update LICENSE and the Makefile.\n\n## Done when\n- The year is right') fx_in 'export CONVEYOR_NOW='"$WCNOW"'; willcheck c1-7 "$ISSUE"'
  [ "$RC" = 0 ] && [ "$(grep '^- Pattern \[' "$T/$CASE/run.out")" = '- Pattern [p-license]: Rule of p-license: keep the lock.' ] \
    || fail "the section of an issue that says 'Update LICENSE and the Makefile', with patterns on LICENSE and sub/Makefile, does not list p-license alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A store that is there but does not read fails willcheck() (the build or fix blocks), with an error that names the
# store and what is wrong. Bugs: a store that is not JSON, empty, two objects, a pattern with no id, a status the
# engine does not give, or an active pattern with no target, gives a section that leaves its patterns out; an error
# for `{not json` that ends at "could not be read: ", with no jq parse reason, does not say what is wrong.
t_willcheckpatbad() {
  setup "[$(issue 7 2026-01-01)]"
  ISSUE=$(wcissue $'Fix `lib/a.sh`.\n\n## Done when\n- The lock is taken once') fx_in 'export CONVEYOR_NOW='"$WCNOW"'; P=${STATE%/*}/testactions/patterns.json; mkdir -p "${P%/*}"
    for s in "{not json" "" "{\"patterns\":[]} {\"patterns\":[]}" "{\"patterns\":[{\"status\":\"proposed\"}]}" \
      "{\"patterns\":[{\"id\":\"p1\",\"status\":\"open\"}]}" "{\"patterns\":[{\"id\":\"p2\",\"status\":\"filed\",\"severity\":\"P1\",\"summary\":\"x\",\"target\":null,\"area\":null}]}"; do
      printf "%s" "$s" > "$P"; willcheck c1-7 "$ISSUE" > "$T/$CASE/out" 2> "$T/$CASE/err"; echo "rc $? out $(wc -c < "$T/$CASE/out") $(cat "$T/$CASE/err")"; done'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -c '^rc 1 out 0 willcheck: the patterns store .*/testactions/patterns.json could not be read: ' <<<"$out")" = 6 ] \
    && grep -q 'read: jq: parse error: [^ ].* at line 1, column [0-9][0-9]*$' <<<"$(sed -n 1p <<<"$out")" \
    && grep -q 'read: it is not one object with a list of patterns$' <<<"$(sed -n 2p <<<"$out")" && grep -q 'read: it is not one object' <<<"$(sed -n 3p <<<"$out")" \
    && grep -q 'pattern 1 is not an object with a string id$' <<<"$out" && grep -q 'pattern p1 has the status "open", not proposed' <<<"$out" \
    && grep -q 'pattern p2 has no target$' <<<"$out" \
    || fail "willcheck() on a store that is not JSON, empty, two objects, a pattern with no id, a status open and a filed pattern with no target did not fail each with no section and an error naming what is wrong: $out"
}

# D2. Bug: 20 accepted findings and 10 active patterns with long summaries, on an issue of 6 long items, take the
# section to 2,000 characters or more; or a pattern line passes 180 characters, or more than 2 are listed.
t_willcheckpatcut() {
  setup "[$(issue 7 2026-01-01)]"
  local p=$WCLONG pats ISSUE
  wclong 30 '.'
  pats=$(jq -cn --arg p "$p" --argjson one "$(wcpat x filed P1 x)" '[range(10) as $i | $one + {id: "p\($i)", target: $p, summary: "Rule \($i) \("word " * 60)"}]')
  mkdir -p "$ST/testactions" && jq -cn --argjson p "$pats" '{watermarkSha: null, lastScanId: "s1", lastScanAt: null, patterns: $p}' > "$ST/testactions/patterns.json" \
    || fail "the patterns store could not be written"
  ISSUE=$ISSUE fx_in 'export CONVEYOR_NOW='"$WCNOW"'; willcheck c1-7 "$ISSUE"'
  local s; s=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "${#s}" -lt 2000 ] && [ "$(grep -c '^- Pattern \[' <<<"$s")" = 2 ] && [ "$(grep '^- Pattern \[' <<<"$s" | awk '{ print length }' | sort -u)" = 180 ] \
    && [ "$(grep -n '^- Pattern \[p1\]' <<<"$s" | cut -d: -f1)" -lt "$(grep -n "^- $p:0 " <<<"$s" | cut -d: -f1)" ] \
    || fail "the section of an issue of 6 long items with 20 findings and 10 patterns on $p is ${#s} characters, or has not 2 pattern lines of 180 characters before the newest finding (exit $RC): $s"
}
