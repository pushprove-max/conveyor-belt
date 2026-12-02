#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Claude or OpenCode review that failed or reported no token usage, and a review that `control stop`
# ended with no price to read, keep their events and err in the card's kept folder (reviewkeep()), as a failed Codex
# review does (fail.test.sh); an OpenCode review and judge keep their session ids for tidy() to delete.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# rkcheck <what ran>: run.out's first line names the kept events file, and the kept folder of card c7-7 holds the
# events and err the review wrote ("rk-events" and "rk-err" in them).
rkcheck() {
  local k=$ST/kept/c7-7
  grep -qF rk-events "$k/c7-7.review.events" && grep -qF rk-err "$k/c7-7.review.err" \
    || fail "$1: the review's events or err were not kept in $k: $(ls "$k" 2>&1) $(cat "$T/$CASE/run.out")"
  [[ $(head -n 1 "$T/$CASE/run.out") == *'; its events are kept in c7-7.review.events'* ]] \
    || fail "$1: the reason does not name the kept events file: $(cat "$T/$CASE/run.out")"
}

# Bug: a failed Claude review never called reviewkeep(): its events and err went with the card (clean()), so why it
# failed could not be read. The stub spends tokens, so the failure is no "never started" one (nostart()).
t_reviewkeptclaude() {
  setup '[]'
  local s=('#!/usr/bin/env bash' 'cat > /dev/null'
    'echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"rk-events\",\"usage\":{\"input_tokens\":3,\"output_tokens\":2}}"' 'echo rk-err >&2; exit 1')
  # stub: a Claude review that spent tokens, wrote events and stderr, and failed (the shared stub cannot fail a review)
  printf '%s\n' "${s[@]}" > "$STUB/claude"
  chmod +x "$STUB/claude"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && git -C "$MAIN" worktree add -q --detach "$w" && claudereview "$w" brief instructions m low'
  rkcheck "claudereview <worktree> brief instructions m low"
}
# Bug: as t_reviewkeptclaude, for a failed OpenCode review.
t_reviewkeptopencode() {
  setup '[]'
  local s=('#!/usr/bin/env bash' '[ "$1" != --version ] || { echo 1.4.0; exit 0; }' 'cat > /dev/null'
    'echo "{\"type\":\"step_finish\",\"timestamp\":1,\"sessionID\":\"rk-events\",\"part\":{\"type\":\"step-finish\",\"tokens\":{\"input\":3,\"output\":2,\"reasoning\":0,\"cache\":{\"read\":0,\"write\":0}}}}"' 'echo rk-err >&2; exit 1')
  # stub: an OpenCode review that spent tokens, wrote events and stderr, and failed (the shared stub cannot fail a review)
  printf '%s\n' "${s[@]}" > "$STUB/opencode"
  chmod +x "$STUB/opencode"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && git -C "$MAIN" worktree add -q --detach "$w" && opencodereview "$w" brief instructions prov/m low'
  rkcheck "opencodereview <worktree> brief instructions prov/m low"
}
# Bug: an OpenCode review that exited 0 with an answer but reported no token usage kept no events or err, so why
# its usage could not be read was lost with the card (clean()).
t_reviewkeptopencodenouse() {
  setup '[]'
  local s=('#!/usr/bin/env bash' '[ "$1" != --version ] || { echo 1.4.0; exit 0; }' 'cat > /dev/null'
    'echo "{\"type\":\"text\",\"sessionID\":\"rk-events\",\"part\":{\"text\":\"VERDICT: GO\"}}"' 'echo rk-err >&2; exit 0')
  # stub: an OpenCode review that answers and exits 0 but writes no step_finish usage (the shared stub reports usage)
  printf '%s\n' "${s[@]}" > "$STUB/opencode"
  chmod +x "$STUB/opencode"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && git -C "$MAIN" worktree add -q --detach "$w" && opencodereview "$w" brief instructions prov/m low'
  rkcheck "opencodereview <worktree> brief instructions prov/m low (exit 0, answer, no usage)"
}
# Bug: an OpenCode review (opencodereview()) and an OpenCode judge (judgecall()) run --archived, which keeps their
# sessions as a build's are, but neither added its session id to <worktree>.ocids: tidy() (ocpurge(),
# lib/claudelast.sh) never asked OpenCode to delete them, and they piled up on the host. The shared stub's session is s1.
t_reviewocids() {
  setup '[]'; echo 'VERDICT: GO' > "$STUB/opencode-answer"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    opencodereview "$w" brief instructions prov/m low >/dev/null; echo "review $(paste -sd, "$w.ocids" 2>&1)"; rm -f "$w.ocids"
    CALLSEAT="{\"agent\":\"opencode\",\"model\":\"opencode:prov/m\",\"effort\":\"low\"}" judgecall "$w" instructions findings >/dev/null
    echo "judge $(paste -sd, "$w.ocids" 2>&1)"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'review s1' 'judge s1')" ] \
    || fail "opencodereview <worktree> brief instructions prov/m low, then judgecall <worktree> instructions findings on opencode:prov/m: <worktree>.ocids did not name each one's session s1 once: $(cat "$T/$CASE/run.out")"
}
# Bug: `control stop` ended an OpenCode review and its judge after each wrote its session to <worktree>.events and
# .judge.events but before opencodereview() or judgecall() kept the id in .ocids: clean() (ocpurge()) read only .out, so
# neither session was deleted. stopped() and clean() are called as the loop calls them (run.sh).
t_reviewocidsstop() {
  setup '[]'
  for l in '{"step":"worktree","result":"ok"}' '{"step":"start","result":"","of":"review"}'; do
    jq -c '{card: "c7-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' <<<"$l" >> "$ST/cards.jsonl"
  done
  # stub: an OpenCode that records each session it is asked to delete (the shared stub records no delete)
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1 $2" != "session delete" ] || echo "$3" >> "$STUB/oc-deleted"' > "$STUB/opencode"
  chmod +x "$STUB/opencode"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && echo "{\"model\":\"opencode:prov/m\"}" > "$w.live" \
    && echo "{\"type\":\"step_start\",\"sessionID\":\"ses_r\"}" > "$w.events" && echo "{\"type\":\"step_start\",\"sessionID\":\"ses_j\"}" > "$w.judge.events" \
    && stopped c7-7 7 && clean "$w"'
  [ "$(cat "$STUB/oc-deleted" 2>&1)" = "$(printf '%s\n' ses_r ses_j)" ] \
    || fail "stopped c7-7 7 then clean, with .events naming session ses_r and .judge.events ses_j and no .ocids: OpenCode was not asked to delete each once: $(cat "$STUB/oc-deleted" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug: as t_reviewkeptopencodenouse, for a Claude review that answered with no token usage.
t_reviewkeptclaudenouse() {
  setup '[]'
  local s=('#!/usr/bin/env bash' 'cat > /dev/null'
    'echo "{\"type\":\"result\",\"is_error\":false,\"session_id\":\"rk-events\",\"result\":\"VERDICT: GO\"}"' 'echo rk-err >&2; exit 0')
  # stub: a Claude review that answers and exits 0 but writes no usage (the shared stub reports usage)
  printf '%s\n' "${s[@]}" > "$STUB/claude"
  chmod +x "$STUB/claude"
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && git -C "$MAIN" worktree add -q --detach "$w" && claudereview "$w" brief instructions m low'
  rkcheck "claudereview <worktree> brief instructions m low (exit 0, answer, no usage)"
}
# Bug: `control stop` ended a Claude review before it wrote its usage: stopped() wrote an unpriced line, outkeep()
# keeps no review's files, and clean() then removed its events and err. stopped() and clean() are called as the loop
# calls them (run.sh) on a card whose last line starts its review.
t_reviewkeptstop() {
  setup '[]'
  for l in '{"step":"worktree","result":"ok"}' '{"step":"start","result":"","of":"review"}'; do
    jq -c '{card: "c7-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' <<<"$l" >> "$ST/cards.jsonl"
  done
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && echo "{\"model\":\"claude-m\"}" > "$w.live" \
    && echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"rk-events\"}" > "$w.events" && echo rk-err > "$w.err" \
    && stopped c7-7 7 && clean "$w"; jq -r "select(.step == \"review\") | .reason" "$ST/cards.jsonl"'
  local k=$ST/kept/c7-7
  grep -qF rk-events "$k/c7-7.review.events" && grep -qF rk-err "$k/c7-7.review.err" \
    || fail "stopped c7-7 7 then clean: the stopped review's events or err were not kept in $k: $(ls "$k" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -qxF 'stopped by control stop while it ran; its events are kept in c7-7.review.events' "$T/$CASE/run.out" \
    || fail "stopped c7-7 7: the stopped line's reason does not name the kept events file: $(cat "$T/$CASE/run.out")"
}
# rkstopnoevent <live model> [first attempt]: `control stop` ends a review on <live model> that wrote to stderr but no
# event yet; with [first attempt], the review runs again and that is its .firsttry (reviewed()). stopped() and clean()
# are called as the loop calls them (run.sh). Bug: stopped() returned on the empty events file before reviewkeep(), and
# clean() then removed the err that said why the review had not started.
rkstopnoevent() {
  setup '[]'
  for l in '{"step":"worktree","result":"ok"}' '{"step":"start","result":"","of":"review"}'; do
    jq -c '{card: "c7-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' <<<"$l" >> "$ST/cards.jsonl"
  done
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$T/$CASE/firsttry"
  fx_in "w=\$CARDS/c7-7 && mkdir -p \"\$CARDS\" && echo '{\"model\":\"$1\"}' > \"\$w.live\" \
    && { [ ! -s \"$T/$CASE/firsttry\" ] || cp \"$T/$CASE/firsttry\" \"\$w.firsttry\"; } \
    && : > \"\$w.events\" && echo rk-err > \"\$w.err\" && stopped c7-7 7 && clean \"\$w\""
  local k=$ST/kept/c7-7
  grep -qF rk-err "$k/c7-7.review.err" \
    || fail "stopped c7-7 7 then clean, a review on live model $1 with empty events, err rk-err and first attempt '${2:-none}': the err was not kept in $k: $(ls "$k" 2>&1) $(cat "$T/$CASE/run.out")"
}
t_reviewkeptstopnoeventclaude() { rkstopnoevent claude-m; }
t_reviewkeptstopnoeventopencode() { rkstopnoevent opencode:prov/m; }
t_reviewkeptstopnoeventcodex() { rkstopnoevent cx-1; }
# Bug: a review that ran again after a first attempt with a price and no verdict took the first-attempt branch, and
# that price skipped the keep at the end of stopped(): the second attempt's err went with clean(). Its stopped line
# names the kept file.
t_reviewkeptstopnoeventretry() {
  rkstopnoevent cx-1 '{"reason":"the review ended without one clear verdict","spent":{"model":"cx-1","tokens":{"codex":5},"usage":{"input":3,"output":2}}}'
  jq -r 'select(.step == "review") | .reason' "$ST/cards.jsonl" | grep -qxF 'stopped by control stop while it ran; its events are kept in c7-7.review.events' \
    || fail "stopped c7-7 7 after a first attempt with a price: the stopped line's reason does not name the kept file: $(grep '"review"' "$ST/cards.jsonl")"
}
# Bug: a review whose kept folder could not hold its first attempt's events and err (reviewkeep() printed no note, as
# with t_reviewkeepfull's unwritable kept folder) lost them on the run again: reviewed() removed the events, and the
# second attempt wrote over the err. The stand-in review() fails both attempts with no note, each writing its own
# events and err; block() then keeps both attempts' files.
t_reviewkeptleft() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt b
  fx_in 'REVIEW_PAUSE=0; review() { local a=first; [ ! -e "$1.firsttry" ] || a=second; echo "rk-$a-events" > "$1.events"; echo "rk-$a-err" > "$1.err"; echo "review failed (exit 1)"; return 2; }
    r=$(reviewed "$FXWT" "Build the issue."); block c7 7 "$FXWT" "review 1: $(head -n 1 <<<"$r")"'
  local k=$ST/kept/c7
  grep -qx rk-first-events "$k/c7.events.first" && grep -qx rk-first-err "$k/c7.err.first" && grep -qx rk-second-err "$k/c7.err" \
    || fail "reviewed c7 failed twice with no kept note, then block c7 7: the first attempt's events or err, or the second's err, are not in $k: $(ls "$k" "$T/$CASE/cards" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug: as t_reviewkeptleft, for a first attempt whose events were kept but whose err could not be (reviewkeep()'s note,
# with no err beside the kept events): the err alone is set aside, and the kept events are not set aside again.
t_reviewkeptlefterr() {
  setup '[]'; local w=$T/$CASE/c7 k=$ST/kept/c7
  mkdir -p "$k"; echo rk-events > "$k/c7.review.events"; echo rk-events > "$w.events"; echo rk-err > "$w.err"
  fx_in "reviewleft '$w' '; its events are kept in c7.review.events'"
  grep -qx rk-err "$w.err.first" && [ ! -e "$w.err" ] && [ ! -e "$w.events.first" ] && grep -qx rk-events "$w.events" \
    || fail "reviewleft $w '; its events are kept in c7.review.events', no kept err: the err was not set aside, or the kept events were: $(ls "$T/$CASE" 2>&1)"
}
# Bug: a card whose review ran again and then passed lands (or control stop ends it) through clean(), with no block()
# to move what reviewleft() set aside: clean() removed the first attempt's events and err, and a later review's
# numbered err (err.first-2) was missed by a pattern joined to the next one. clean() now keeps each in the kept folder.
t_reviewkeptclean() {
  setup '[]'; local w=$T/$CASE/c7 k=$ST/kept/c7 f
  for f in events.first err.first events.first-2 err.first-2; do echo "rk-$f" > "$w.$f"; done
  fx_in "clean '$w'"
  for f in events.first err.first events.first-2 err.first-2; do
    grep -qx "rk-$f" "$k/c7.$f" && [ ! -e "$w.$f" ] \
      || fail "clean $w with a set-aside $f: it is not in $k, or is still beside the worktree: $(ls "$k" "$T/$CASE" 2>&1)"
  done
}
