#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine/commands, one a fault, each through the kept snapshot's real
# reader (`conveyor.sh snapshot`, snapprint() in commands/snapshot.sh) or the writer's input check (snapinputs()): a
# card back in the step it was in, a released hold of a follow-up, a push fix card that blocked before a build named
# it, and the benchmark cache written by a build.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # keptsnap(), keptline(), keptread(), utcat()

# Bug it catches: a card kept at build that asked and was answered since (a decision line, then its build start line)
# is at build again, so STEPSNOW, which changed stepAt only with the step, kept the first build's time as the Board's
# "At this step since".
t_hc2stepagain() {
  local c=c20261117T100000-r-7 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptsnap "{\"belt\": [{\"card\": \"$c\", \"issue\": 7, \"step\": \"build\", \"stepAt\": \"2026-11-17T10:00:00Z\"}]}"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 brief 2026-11-17T10:00:00Z
  keptline "$c" 7 decision "$now"
  keptline "$c" 7 start "$now" '{"of": "build"}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | [.step, .stepAt]]')
  [ "$s" = "[[\"build\",\"$now\"]]" ] || fail "$c, back at build at $now after its decision: its kept row's step and stepAt are $s"
}

# Bug it catches: the release of follow-up #51, held by you alone, gave its held row the reason parent but left its
# countIn (the Board's count filters) at you and open.split.you at 1: the Board still listed #51 as held by you.
t_hc2released() {
  local s
  setup '[]'
  keptsnap '{"queue": {"holding": []}, "open": {"held": [{"issue": 51, "followup": true, "reasons": [{"kind": "you"}], "released": null}],
    "issues": [{"issue": 51, "countIn": "you"}, {"issue": 52, "countIn": "queued"}],
    "split": {"queued": 1, "you": 1, "labelOrRule": 0, "landed": 0, "landedOpen": 0, "belt": 0}}}'
  jq -cn '{held: [], released: {"51": {at: "2026-12-01T00:00:00Z"}}}' > "$ST/control.json" || fail "the control record could not be written"
  s=$(keptread | jq -c '.open | [[.issues[] | select(.issue == 51) | .countIn], .split.you, .split.labelOrRule, .split.queued]')
  [ "$s" = '[["labelOrRule"],0,1,1]' ] || fail "#51 released since: its countIn, then open.split's you, labelOrRule and queued: $s"
}

# Bug it catches: the push block's fix card, queued in the kept snapshot (fix.card null), was picked and blocked
# before the next build: as a card that ended since is not one started, PUSHFIXNOW never named it, and the Foreman's
# wake read a queued fix with nothing asked of the owner.
t_hc2fixblocked() {
  local c=c20261117T100000-r-0 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptsnap '{"belt": [], "health": {"loop": true, "pushError": {"kind": "check", "check": "x", "sha": "aaaa", "fix": {"card": null, "state": "queued", "needsYou": false}}}}'
  keptline "$c" 0 picked "$now" '{"mainRed": "aaaa"}'
  keptline "$c" 0 blocked "$now" '{"result": "", "reason": "the build failed"}'
  s=$(keptread | jq -c '.health.pushError.fix | [.card, .state, .needsYou]')
  [ "$s" = "[\"$c\",\"blocked\",true]" ] || fail "the push fix card picked and blocked since the kept build: card, state and needsYou are $s"
}

# hc2due: due or same, as snapinputs() (commands/snapshot.sh) says of the kept snapshot, in the engine as
# `conveyor.sh snapshot` loads it (its EXIT trap, after `snapshot --times` exits).
hc2due() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapinputs; then echo due >&3; else echo same >&3; fi' EXIT
  . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1; }
# Bug it catches: a build writes the benchmark's versions.json (putversions(), pylib/snapshot/bench.py) in the
# benchmark folder, whose own time snapinputs() counted so that a removed runs.jsonl is seen: each build that wrote
# it made the next one due. Removing runs.jsonl must still make it due.
t_hc2benchcache() {
  local sw t s
  setup '[]'; sw=$ST/bench/swe
  mkdir -p "$sw" && echo '{}' > "$sw/runs.jsonl" || fail "the bench folder could not be made"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - 60))
  find "$T/$CASE" "$ST" ! -name 'snapshot.json*' -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json" || fail "the case's files could not be dated"
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s before any input changed"
  echo '{"key": "k", "versions": []}' > "$sw/versions.json.new" && mv -f "$sw/versions.json.new" "$sw/versions.json" || fail "versions.json could not be written"
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s after only the benchmark cache versions.json was written"
  rm "$sw/runs.jsonl" || fail "runs.jsonl could not be removed"
  s=$(hc2due); [ "$s" = due ] || fail "the kept snapshot is $s after runs.jsonl was removed"
}
