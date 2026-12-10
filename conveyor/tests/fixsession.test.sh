#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Fix session (`control fix-session resume|fresh`, the control record's fixSession): whether a
# review fix or a test fix resumes the card's warm session (session1(), lib/session.sh), the fixSession its line
# keeps, a preset that sets it (PRESETTOP, lib/preset.sh), and the fix rounds by session of `perf --range`
# (perf_fixrounds(), lib/perf.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# Card c7's worktree with a warm Claude session s-warm on record (<worktree>.claudelast as claudelast() writes it: the
# seat's model and account folder, ended now, a small context, and the tools cltools() gives a session now), so
# fixresume() names it, for fx_in, @SEAT@ replaced by the seat: sets w.
FSWARM='w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    s=$(seat @SEAT@) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 4
    { read -r model; read -r dir; read -r _; } <<<"$r"
    jq -cn --arg m "$model" --arg d "$dir" --argjson t "$(cltools "$w")" --argjson e "$EPOCHSECONDS" \
      "{id: \"s-warm\", agent: \"claude\", model: \$m, account: \$d, end: \$e, ctx: 1, step: \"build\"} + \$t" > "$w.claudelast" || exit 5
    [ -n "$(fixresume "$w" "$model" "$dir" claude "$(cltools "$w")")" ] || exit 7
    rm -f "$STUB/sessions"'
# FSWARM, then session1 runs on that worktree as <before> session1 <worktree> "the fix brief" <step> <seat>. Its
# fields are in $T/$CASE/fix, and the claude stub's session arguments in $STUB/sessions. Fails unless it ends as
# <want>: ok (the default, exit 0) or p2cold (it failed and marked <worktree>.p2cold).
fswarm() { # <before: env assignments or a command and ;, or none> <step> <seat> [<want>]
  fx_in "${FSWARM//@SEAT@/$3}"'; '"$1"' session1 "$w" "the fix brief" '"$2 $3"' > "$T/$CASE/fix" && echo ok > "$T/$CASE/end" \
      || { [ ! -e "$w.p2cold" ] || echo p2cold > "$T/$CASE/end"; }; :'
  [ "$RC" = 0 ] || fail "fswarm '$1' $2 $3 exited $RC (7: the warm record is not one fixresume() resumes): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/end" 2>/dev/null)" = "${4:-ok}" ] || fail "fswarm '$1' $2 $3 did not end ${4:-ok}: $(cat "$T/$CASE/fix" "$T/$CASE/run.out")"
}
# FSWARM, then a review fix round on it as cardfix() (lib/card.sh) runs one, with <before> run first: session on step
# fix and seat fix, mutsession() and checked(), which writes the round's fix line. The fix appends to a.txt, so
# mutsession() checks its change. That line is in $T/$CASE/line.
fsround() { # <before: commands and ;, or none>
  echo 'echo fixed >> a.txt' > "$STUB/build"
  issue 7 2026-01-01 P1 > "$T/$CASE/issue7"
  fx_in "${FSWARM//@SEAT@/fix}"'; '"$1"' t=$(session "$w" "the fix brief" fix fix) && t=$(mutsession c7 7 "$w" "the fix brief" fix fix "$t") \
      && checked c7 7 "$w" "$(cat "$T/$CASE/issue7")" "the fix brief" fix "$t"; rc=$?; warmoff; exit $rc'
  [ "$RC" = 0 ] || fail "the fix round '$1' exited $RC (7: the warm record is not one fixresume() resumes): $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c7" and .step == "fix")' "$ST/cards.jsonl" > "$T/$CASE/line"
  [ "$(wc -l < "$T/$CASE/line")" = 1 ] || fail "the fix round '$1' did not write one fix line: $(cat "$T/$CASE/line" "$T/$CASE/run.out")"
}

# Bug it catches: with `control fix-session fresh`, a review fix still resumed the card's warm build session, or its
# journal line did not say it ran fresh (or was refused by the record check), so perf could not tell the two ways apart.
t_fixsessionfresh() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fsround ''
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && ! grep -q -- '--resume' "$STUB/sessions" \
    || fail "a review fix with fixSession fresh resumed a session: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.fixSession, .resumedFix]' "$T/$CASE/line")" = '["fresh",null]' ] \
    || fail "the fresh review fix's journal line: $(cat "$T/$CASE/line")"
}
# Bug it catches: the default (fixSession resume, as control-defaults.json has it) no longer resumed the warm session,
# or its journal line did not say it resumed.
t_fixsessionresume() {
  setup '[]'
  fsround ''
  grep -q -- '--resume s-warm' "$STUB/sessions" || fail "a review fix with the default fixSession did not resume s-warm: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.fixSession, .resumedFix]' "$T/$CASE/line")" = '["resume",true]' ] \
    || fail "the resumed review fix's journal line: $(cat "$T/$CASE/line")"
}
# Bug it catches: a Mutation checks resume of a fresh review fix (mutsession(), lib/mutate.sh: a WARMRESUME session,
# which names no fixSession) left the round's fixSession only under firstTry, so perf did not count the round. The
# check (mutin, mutgate) is stubbed to fail once: the fold of the resume into the line is under test, not the check.
t_fixsessionmutate() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fsround 'mutin() { :; }; mutgate() { MUTLINE="[]"; MUTWHY="a mutant lived"; [ -e "$T/$CASE/mut1" ] && return 0; : > "$T/$CASE/mut1"; return 1; };'
  [ "$(jq -c '[.fixSession, .mutationResumes, .firstTry.spent.fixSession]' "$T/$CASE/line")" = '["fresh",1,"fresh"]' ] \
    || fail "the fresh review fix's journal line after a Mutation checks resume: $(cat "$T/$CASE/line")"
}
# Bug it catches: fixSession fresh also turned off the resume of a mechanical gate fix (WARMRESUME: the docs, lint,
# contract, zero-tests, size-split, checks and trailer fixes), which the issue keeps; and such a fix is no review or
# test fix round, so its line names no fixSession.
t_fixsessiongate() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fswarm WARMRESUME=1 fix builder
  grep -q -- '--resume s-warm' "$STUB/sessions" || fail "a mechanical gate fix with fixSession fresh did not resume s-warm: $(cat "$STUB/sessions")"
  [ "$(jq -c .fixSession "$T/$CASE/fix")" = null ] || fail "the gate fix's line names a fixSession: $(cat "$T/$CASE/fix")"
}
# Bug it catches: with fixSession fresh, the fix round that a review's P2 findings get only while the warm session can
# fix them (<worktree>.p2warm, afterreview() in lib/card.sh) ran in a fresh session, not failing as a cold one so that
# cardfix() files them.
t_fixsessionp2warm() {
  setup '[]'
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  fswarm ': > "$w.p2warm";' fix fix p2cold
  [ ! -e "$STUB/sessions" ] || fail "the P2 round with fixSession fresh ran a session: $(cat "$STUB/sessions")"
}
# Bug it catches: a preset could not hold Fix session (PRESETTOP, lib/preset.sh, left fixSession out): its save and
# list refused it as a rule a preset never holds, so the Board's setup and a preset's apply set Resume.
t_fixsessionpreset() {
  setup '[]'
  loop preset save "Fresh fixes" --set '{"fixSession":"fresh"}' > "$T/$CASE/save" 2>&1 || fail "preset save of fixSession fresh failed: $(cat "$T/$CASE/save")"
  loop preset list > "$T/$CASE/list" || fail "preset list failed: $(cat "$T/$CASE/list")"
  [ "$(jq -c '[(.presets[] | select(.id == "fresh-fixes") | .set), [.skipped[].key]]' "$T/$CASE/list")" = '[{"fixSession":"fresh"},[]]' ] \
    || fail "preset list of a saved preset with fixSession fresh: $(cat "$T/$CASE/list")"
  loop preset apply fresh-fixes > "$T/$CASE/apply" 2>&1 || fail "preset apply fresh-fixes failed: $(cat "$T/$CASE/apply")"
  [ "$(jq -r .fixSession "$ST/control.json")" = fresh ] || fail "preset apply fresh-fixes left fixSession: $(jq -c .fixSession "$ST/control.json")"
}
# Bug it catches: perf's fix rounds by session counted a fix line with no fixSession, one before the range or a step
# that is no fix, or gave a wrong count or median of dollars or of seconds with the model (a Claude line's apiSec,
# not its seconds); or it printed a line for a range with no such round.
t_fixsessionperf() {
  setup '[]'
  # A card line of c1 on Claude: <seconds ago> <fixSession or null> <output tokens> <apiSec> <step>. Output tokens
  # alone, so each costs <tokens> at the model's output price.
  fl() { jq -cn --argjson ago "$1" --argjson f "$2" --argjson o "$3" --argjson a "$4" --arg s "${5:-fix}" \
    '{card: "c1", issue: 1, step: $s, time: (now - $ago | floor | todate), tokens: {claude: $o, codex: 0}, result: "ok", sha: "", reason: "",
      model: "claude-opus-5-5", sec: 900, usage: {input: 0, write: 0, write1h: 0, read: 0, output: $o}, stats: {apiSec: $a}}
      + (if $f == null then {} else {fixSession: $f} end)'; }
  # perf --range 24h --json's own function (perf_rangejson(), as commands/perf.sh calls it), with no read of the host:
  # the host's readings (perf_json(): /proc, ps) stubbed, the test-slot pool too (slot_pool, slot_used: the runner's
  # own pool, CONVEYOR_TEST_POOL, is live), and the hook log an empty file of the case's. Output in <file>.
  fsperf() {
    : > "$T/$CASE/hooks.jsonl"
    fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
      perf_json() { echo "{}"; }; slot_pool() { SLOT_N=97; }; slot_used() { echo 41; }
      CONVEYOR_HOOK_FIRE_LOG='"$T/$CASE/hooks.jsonl"' perf_rangejson 24h "$ST/perf.jsonl"'
    [ "$RC" = 0 ] || fail "perf_rangejson 24h failed: $(cat "$T/$CASE/run.out")"
    # Self-heals list. Bug it catches: the case stubbed perf_json() alone, and perf_rangejson() still read the
    # runner's live slot pool: its test slots must be the stub's 41 of 97.
    [ "$(jq -c .pipeline.testSlots "$T/$CASE/run.out")" = '{"active":41,"max":97}' ] \
      || fail "perf_rangejson read a test-slot pool other than the case's stub: $(jq -c .pipeline.testSlots "$T/$CASE/run.out")"
    cp "$T/$CASE/run.out" "$T/$CASE/$1"
  }
  # First a range whose fix rounds name no session (one with none, one before the range, one step that is no fix).
  { fl 18000 null 90000 900; fl 172800 '"fresh"' 90000 900; fl 21600 '"fresh"' 90000 900 build; } >> "$ST/cards.jsonl"
  fsperf none
  [ "$(jq -c 'has("fixRoundsBySession")' "$T/$CASE/none")" = false ] \
    || fail "perf printed fix rounds by session for a range with no fix round that names its session: $(jq -c .fixRoundsBySession "$T/$CASE/none")"
  { fl 3600 '"resume"' 10000 100; fl 7200 '"resume"' 30000 300; fl 10800 '"resume"' 20000 200; fl 14400 '"fresh"' 5000 50; } >> "$ST/cards.jsonl"
  fsperf got
  [ "$(jq -c .fixRoundsBySession "$T/$CASE/got")" = '{"fresh":{"rounds":1,"usdP50":0.1,"aiSecP50":50},"resume":{"rounds":3,"usdP50":0.4,"aiSecP50":200}}' ] \
    || fail "perf's fix rounds by session of 3 resume and 1 fresh rounds in range: $(jq -c .fixRoundsBySession "$T/$CASE/got")"
}

# Bug (review of card 0): FIX tells a review fix to repeat each Assumed: line that still holds, but a fix that withdrew
# the card's only rejected reading wrote none, and that empty set kept the rejected line in <worktree>.assumed, which
# the next review is told to check. One review pass as card() runs it (jpasses(): the real cardreview() and cardfix(),
# the judge off so the NO-GO stands); the fix session's reply (its brief opens with FIX's heading) has no Assumed: line.
t_fixassumedgone() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the reading is not the issue'"'"'s. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    "jq -cn '{type: \"result\", is_error: false, result: \"Followed the issue: no reading is assumed now.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build"
  mkdir -p "$T/$CASE/cards" && echo 'Assumed: the long reading: the issue is unclear' > "$T/$CASE/cards/c7.assumed" || fail "the rejected Assumed: line could not be kept"
  jpasses 1
  grep -qF 'no reading is assumed now' "$T/$CASE/cards/c7.out" 2>/dev/null || fail "no review fix session gave its reply: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/c7.assumed" ] || fail "the review fix's reply with no Assumed: line left the withdrawn line for the next review: $(cat "$T/$CASE/cards/c7.assumed")"
}

# Self-heals entry hce6fdb0816a2. Bug it catches: cardfix() read the fix's reply for its attempts entry from
# <worktree>.out after mutsession(), and a mutation check's resume that failed before it replied had emptied that file
# (session1()), so the entry, which the next fix prompt and a retry's brief show, had no approach. One review pass as
# card() runs it (jpasses()); the mutation check is stubbed to fail, and the resume (its brief holds MUTFIX's heading) exits 1.
t_fixattemptmutfail() {
  judging "[$(issue 7 2026-01-01)]" off
  printf '%s\n' '[P1] a.txt:1 the line is wrong. Proof: a.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'echo two >> a.txt' 'grep -q "^# Reviewer findings" "$STUB/brief" 2> /dev/null || return 0' \
    '! grep -q "^# The mutation check of your changed test files failed" "$STUB/brief" || exit 1' \
    "jq -cn '{type: \"result\", is_error: false, result: \"Moved the check to line 1.\", usage: {input_tokens: 10, output_tokens: 5}}'; exit 0" > "$STUB/build"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  jpasses 1 'mutin() { return 0; }; mutgate() { MUTWHY="a mutant of a.txt lived"; MUTLINE="[]"; return 1; }'
  grep -q '^# The mutation check of your changed test files failed' "$STUB/brief" 2>/dev/null \
    || fail "no mutation resume ran after the fix: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.kind == "fix") | .approach' "$ST/attempts/7.jsonl" 2>/dev/null)" = 'Moved the check to line 1.' ] \
    || fail "the fix round's attempts entry lost the fix's reply after its mutation resume failed: $(cat "$ST/attempts/7.jsonl" "$T/$CASE/run.out" 2>&1)"
}
