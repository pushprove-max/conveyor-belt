#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the machine's list of model prices (the host file's prices), a pack's own over it, and the models asked
# for a price: conveyor/commands/prices.sh, pricesget() (lib/packread.sh), pricesmigrate() (lib/machine.sh), noprice()
# (lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Two projects of one machine: main ($R) and other ($O), each with the prices given in its pack, and the host file ($H).
twoprojects() { # <main's prices> <other's prices>
  export XDG_CONFIG_HOME=$T/$CASE/config
  setup '[]'
  H=$XDG_CONFIG_HOME/conveyor/host.json O=$T/$CASE/other
  cp -a "$R" "$O" && mkdir -p "${H%/*}" || fail "the second project could not be made"
  jq -n --arg r "$R" --arg o "$O" '{main: $r, records: [{repo: "main", main: $r}, {repo: "other", main: $o}]}' > "$H"
  packprices "$R" "$1"; packprices "$O" "$2"
}
packprices() { jq --argjson p "$2" 'if $p == {} then del(.prices) else .prices = $p end' "$1/.conveyor/project.json" > "$T/$CASE/pack.new" && mv "$T/$CASE/pack.new" "$1/.conveyor/project.json"; } # <checkout> <prices>
in_() { local R=$1; shift; loop "$@"; } # <checkout> <conveyor.sh command...>
host() { jq -ce "$1" "$H"; }
# What a build step of 1,000,000 input tokens on <model> costs in <checkout>, by the engine's own pricing: one that runs
# now, or one that ended at <time>.
costs() { # <checkout> <model> [<time>]
  local R=$1
  fx_in "stepswork <<<'[{\"step\":\"build\",\"model\":\"$2\",${3:+\"time\":\"$3\",}\"usage\":{\"input\":1000000,\"write\":0,\"write1h\":0,\"read\":0,\"output\":0}}]'"
  jq -c '[(.usd | if . then . + 0 else . end), .unpriced]' "$T/$CASE/run.out"
}

# Bug caught: a price was saved in the pack of the project the Board showed, so a step of another project on the same
# model had no price.
t_pricesshared() {
  local was
  twoprojects '{}' '{}'
  was=$(cat "$R/.conveyor/project.json" "$O/.conveyor/project.json")
  [ "$(costs "$O" sample-7)" = '[null,1]' ] || fail "a model with no price is not counted as not priced: $(cat "$T/$CASE/run.out")"
  in_ "$R" prices set sample-7 3 9 0.5 || fail "the price was not saved"
  [ "$(costs "$O" sample-7)" = '[3,0]' ] || fail "a price saved from main is not used in other: $(cat "$T/$CASE/run.out")"
  in_ "$O" snapshot | jq -e '.prices.overrides["sample-7"] == {input: 3, output: 9, cacheRead: 0.5} and .prices.repo == "other"' > /dev/null \
    || fail "the snapshot of other does not hold the machine's price"
  [ "$(cat "$R/.conveyor/project.json" "$O/.conveyor/project.json")" = "$was" ] || fail "a save for the machine changed a pack"
}

# Bug caught: a price saved, the pack's taken out, or the Undo of either changed the cost of steps that had already run.
# The first price of a model that had none still counts for the steps before it.
t_priceskept() {
  local was=2026-12-30T00:00:00Z mid
  local usd='[.. | objects | select(.step == "build" and has("usd")) | .usd + 0] | unique'
  twoprojects '{}' '{"gemini-4-argon":{"input":7,"output":7,"cacheRead":7}}'
  jq --argjson p '{}' '.prices = $p' "$H" > "$H.new" && mv "$H.new" "$H"
  jq -cn --arg t "$was" '{card: "c1-5", issue: 5, title: "x", result: "ok", reason: "", sha: "", tokens: {claude: 0, codex: 0}, time: $t, repo: "main"}
    | (.step = "picked"), (.step = "build" | .model = "gemini-4-neon" | .usage = {input: 1000000, write: 0, write1h: 0, read: 0, output: 0})' > "$ST/cards.jsonl"
  [ "$(in_ "$R" snapshot | jq -c "$usd")" = '[3]' ] || fail "the step is not at the built-in price"
  in_ "$R" prices set gemini-4-neon 5 5 5 || fail "the price was not saved"
  jq -c 'select(.step == "build") | .time = (now + 2 | todate)' "$ST/cards.jsonl" > "$T/$CASE/new" && cat "$T/$CASE/new" >> "$ST/cards.jsonl"
  # No kept snapshot, which answers for some seconds, and the clock a minute on, past the new step's time.
  rm -f "$ST/snapshot.json"
  CONVEYOR_NOW=$((EPOCHSECONDS + 60)) in_ "$R" snapshot | jq -c "$usd" > "$T/$CASE/usd"
  [ "$(cat "$T/$CASE/usd")" = '[3,5]' ] || fail "a saved price changed the cost of a step that had run, or not that of a later one: $(cat "$T/$CASE/usd") $(host .pricesWas)"
  [ "$(costs "$R" gemini-4-neon)" = '[5,0]' ] && [ "$(costs "$O" gemini-4-neon "$was")" = '[3,0]' ] || fail "the saved price is not the one from now on alone"
  in_ "$O" prices machine gemini-4-argon || fail "the pack's price was not taken out"
  [ "$(costs "$O" gemini-4-argon "$was")" = '[7,0]' ] && [ "$(costs "$O" gemini-4-argon)" = '[4,0]' ] && [ "$(costs "$R" gemini-4-argon "$was")" = '[4,0]' ] \
    || fail "a step that ran at the pack's price lost it, or gave it to another project: $(host .pricesWas)"
  # The Undo of each, 30 s on: a step between the change and its Undo keeps the price it ran at.
  mid=$(jq -nr 'now + 5 | todate')
  CONVEYOR_NOW=$((EPOCHSECONDS + 30)) in_ "$O" prices pack gemini-4-argon '{"input":7,"output":7,"cacheRead":7}' \
    && CONVEYOR_NOW=$((EPOCHSECONDS + 30)) in_ "$R" prices clear gemini-4-neon from '{"input":5,"output":5,"cacheRead":5}' || fail "the changes could not be undone"
  rm -f "$ST/snapshot.json"
  CONVEYOR_NOW=$((EPOCHSECONDS + 60)) in_ "$R" snapshot | jq -c "$usd" > "$T/$CASE/usd"
  [ "$(cat "$T/$CASE/usd")" = '[3,5]' ] && [ "$(costs "$R" gemini-4-neon)" = '[3,0]' ] || fail "an Undo changed the cost of a step that had run, or not that of a later one: $(cat "$T/$CASE/usd") $(host .pricesWas)"
  [ "$(costs "$O" gemini-4-argon "$was")" = '[7,0]' ] && [ "$(costs "$O" gemini-4-argon "$mid")" = '[4,0]' ] && [ "$(costs "$O" gemini-4-argon)" = '[7,0]' ] \
    || fail "the Undo of a pack's price changed what a step cost: $(host .pricesWas)"
  in_ "$R" prices set sample-7 2 2 2 && [ "$(costs "$R" sample-7 "$was")" = '[2,0]' ] || fail "a step with no price did not get the first one"
  in_ "$R" prices set sample-7 9 9 9 && [ "$(costs "$R" sample-7 "$was")" = '[2,0]' ] || fail "a later price changed what the first one priced"
}

# Bug caught: a registered checkout whose disk was not mounted read as a pack with no prices, so the list took the one
# price of a model that the two packs price differently, for good.
t_pricesunmounted() {
  twoprojects '{"sample-7":{"input":1,"output":1,"cacheRead":1}}' '{"sample-7":{"input":2,"output":2,"cacheRead":2}}'
  mv "$O" "$O.away"
  ! in_ "$R" prices set sample-9 1 1 1 2> "$T/$CASE/err" && [ "$(host 'has("prices")')" = false ] || fail "the list was made without the pack of other: $(host .prices)"
  grep -q "the pack of other could not be read: there is no .*: mount its disk, or take the project out" "$T/$CASE/err" || fail "the refusal names no step: $(cat "$T/$CASE/err")"
  mv "$O.away" "$O"
  in_ "$R" prices set sample-9 1 1 1 2> "$T/$CASE/err" && [ "$(host '.prices | keys')" = '["sample-9"]' ] || fail "the packs that differ are not kept apart: $(host .prices) $(cat "$T/$CASE/err")"
}

# Bug caught: a benchmark run took a price saved after it started for the tasks left.
t_pricesbench() {
  twoprojects '{}' '{}'
  fx_in 'export HERE=$SRC RTAG=x; . "$SRC/lib/install.sh" && . "$SRC/bench/swe.sh" || exit 9
    line="{\"card\":\"c1\",\"issue\":1,\"step\":\"build\",\"time\":\"2099-01-01T00:00:00Z\",\"model\":\"gemini-4-neon\",\"usage\":{\"input\":1000000,\"write\":0,\"write1h\":0,\"read\":0,\"output\":0}}"
    swe_keepprices "$ST/frozen" && CONVEYOR_MAIN=$MAIN bash "$SRC/conveyor.sh" prices set gemini-4-neon 5 5 5 || exit 8
    swe_cost <<<"$line" | jq .usd; swe_estimate gemini-4-neon 1000000 1 | jq .usd
    SWE_PR= SWE_FZ=$ST/frozen/conveyor; swe_cost <<<"$line" | jq .usd # as a Stop from another process reads it
    SWE_FZ=; swe_cost <<<"$line" | jq .usd'
  [ "$RC" = 0 ] && [ "$(jq -cs 'map(. + 0)' "$T/$CASE/run.out")" = '[3,3,3,5]' ] || fail "the run's prices are not those of its start ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: with a machine's list, a price in a project's pack was passed over there, or could not be taken out.
t_pricespack() {
  local e='{"input":5,"output":5,"cacheRead":5}'
  twoprojects '{}' "{\"sample-7\":$e}"
  echo '{}' > "$T/$CASE/none" && jq --slurpfile p "$T/$CASE/none" '.prices = $p[0]' "$H" > "$H.new" && mv "$H.new" "$H"
  in_ "$R" prices set sample-7 3 9 0.5 || fail "the machine's price was not saved"
  [ "$(costs "$O" sample-7)" = '[5,0]' ] && [ "$(costs "$R" sample-7)" = '[3,0]' ] || fail "the pack's price does not win in its project alone"
  in_ "$O" prices machine sample-7 from "$e" || fail "the entry was not taken out of the pack"
  jq -e 'has("prices") | not' "$O/.conveyor/project.json" > /dev/null && [ "$(costs "$O" sample-7)" = '[3,0]' ] \
    || fail "the machine's price does not count once the pack's is out: $(jq -c .prices "$O/.conveyor/project.json")"
  in_ "$O" prices pack sample-7 "$e" && [ "$(costs "$O" sample-7)" = '[5,0]' ] || fail "the Undo did not put the pack's price back"
  if in_ "$O" prices pack sample-7 '{"input":1,"output":1,"cacheRead":1}' 2> "$T/$CASE/err"; then fail "an Undo wrote over the pack's price"; fi
  grep -q 'changed after the change this Undo puts back' "$T/$CASE/err" && [ "$(jq -c '.prices["sample-7"]' "$O/.conveyor/project.json")" = "$e" ] \
    || fail "the refused Undo changed the pack or gave no why: $(cat "$T/$CASE/err")"
}

# Bug caught: the machine's list took one project's price of a model that the packs price differently, took a shared
# alias twice, or took a price the owner had removed again at the next start.
t_pricesmigrate() {
  local was
  twoprojects '{"gemini-4-neon":{"aliases":["neon-x"]},"sample-7":{"input":1,"output":1,"cacheRead":1}}' \
    '{"gemini-4-neon":{"aliases":["neon-x"]},"sample-7":{"input":2,"output":2,"cacheRead":2},"sample-8":{"input":4,"output":4,"cacheRead":4}}'
  was=$(cat "$R/.conveyor/project.json" "$O/.conveyor/project.json")
  loop run 1 > "$T/$CASE/out" 2>&1 # loop: the list is made at a loop's start, and only run() shows that it is
  [ "$(host '.prices')" = '{"gemini-4-neon":{"aliases":["neon-x"]},"sample-8":{"input":4,"output":4,"cacheRead":4}}' ] \
    || fail "the machine's list is not the entries the packs agree on: $(host .prices) $(cat "$T/$CASE/out")"
  grep -q 'the prices of sample-7 differ between projects' "$T/$CASE/out" || fail "the entry kept back is not named: $(cat "$T/$CASE/out")"
  [ "$(cat "$R/.conveyor/project.json" "$O/.conveyor/project.json")" = "$was" ] || fail "the copy changed a pack"
  [ "$(costs "$R" sample-7)" = '[1,0]' ] && [ "$(costs "$O" sample-7)" = '[2,0]' ] || fail "the packs that differ do not keep their own prices"
  in_ "$O" prices remove sample-8 && in_ "$O" prices remove gemini-4-neon && in_ "$R" prices set sample-9 1 1 1 || fail "the list could not be changed"
  [ "$(host '.prices | keys')" = '["sample-9"]' ] || fail "the packs' entries were copied a second time: $(host .prices)"
}

# Bug caught: an Undo that compared the entry before it held the host file's lock wrote over a save that another
# project made between its read and its write. The flock here signals that the Undo is at the lock, then waits for it.
t_pricesundo() {
  local pid rc new='{"input":8,"output":8,"cacheRead":8}' real
  twoprojects '{}' '{}'
  in_ "$R" prices set sample-7 3 3 3 || fail "the price was not saved"
  real=$(type -P flock);mkfifo "$T/$CASE/at"; mkdir "$T/$CASE/bin"
  printf '#!/usr/bin/env bash\n[ "$*" != "-w 30 9" ] || echo at > %q\nexec %q "$@"\n' "$T/$CASE/at" "$real" > "$T/$CASE/bin/flock"; chmod +x "$T/$CASE/bin/flock"
  exec 7>> "$H.lock"; "$real" 7
  PATH=$T/$CASE/bin:$PATH CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" prices remove sample-7 from '{"input":3,"output":3,"cacheRead":3}' 7>&- 2> "$T/$CASE/err" &
  pid=$!
  read -r _ < "$T/$CASE/at"
  jq --argjson n "$new" '.prices["sample-7"] = $n' "$H" > "$H.new" && mv "$H.new" "$H"; exec 7>&-
  wait "$pid"; rc=$?
  [ "$rc" != 0 ] && [ "$(host '.prices["sample-7"]')" = "$new" ] || fail "an Undo lost the save made while it waited ($rc): $(host .prices)"
  grep -q 'prices remove: the entry of sample-7 changed after the change this Undo puts back' "$T/$CASE/err" || fail "the refusal gives no why: $(cat "$T/$CASE/err")"
}

# Bug caught: a new project asked for prices of the models its CLIs offer, before one card ran. A model that a card's
# step, the Foreman or a lane ran is asked for; agy's orchestrator names have a price of their own.
t_pricesasked() {
  twoprojects '{}' '{}'
  local real='NOPRICE_CMD='"'"'python3 "$CODE/../.claude/scripts/dashboard_limit.py" unpriced'"'"'; modelcatalog() { printf -v "$1" %s "{\"codex\":[\"offered-1\"]}"; }; noprice || exit 3; jq -c .missing "$NOPRICE"'
  fx_in "$real"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] || fail "a project with no cards asks for a price ($RC): $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/foreman"
  jq -cn '{step: "review", time: (now | todate), model: ("ran-card", "gemini-pro-orchestrator", "gemini-pro-orchestrator-neon")}' >> "$ST/retried.jsonl"
  jq -cn '{time: (now | todate), step: {model: "ran-foreman", usage: null}, usd: null}' > "$ST/foreman/antigravity-spend.jsonl"
  echo '["ran-lane"]' > "$ST/outside-models.json"
  fx_in "$real"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["ran-card","ran-foreman","ran-lane"]' ] || fail "the models that ran are not those asked for ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: a model that only a split or a warm call, an earlier try or a safety check of a step, an archived card, or a
# lane with no Board open ran was in no alert. A call that reached no model asks for none.
t_pricesaskedall() {
  export HOME=$T/$CASE/home XDG_STATE_HOME=$T/$CASE/xstate
  twoprojects '{}' '{}'
  local wt=$T/$CASE/lane
  mkdir -p "$wt" "$HOME/.claude/projects/p" "$ST/archive"
  jq --arg w "$wt" '.records[0].lanes = {research: {worktree: $w}} | .prices = {}' "$H" > "$H.new" && mv "$H.new" "$H"
  jq -cn --arg w "$wt" '{type: "assistant", timestamp: (now | todate), requestId: "r1", cwd: $w, sessionId: "s1",
    message: {model: "ran-lane", usage: {input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 0, cache_creation_input_tokens: 0}}}' > "$HOME/.claude/projects/p/s1.jsonl"
  jq -cn '{card: "c1-5", time: (now | todate), usage: {input: 1}} as $x
    | $x + {step: "split", sec: 2, model: "ran-split"}, $x + {step: "split", model: "not-asked"}, $x + {step: "warm", model: "ran-warm"}, $x + {step: "warm", usage: null, model: "not-reached"},
      $x + {step: "build", model: "ran-build", alsoUsed: [{model: "ran-first", usage: {input: 1}}], stats: {approvals: {parts: [{model: "ran-safety", usage: {input: 1}}]}}}' > "$ST/cards.jsonl"
  jq -cn '{card: "c1-4", step: "build", time: (now | todate), model: "ran-archived"}' | gzip > "$ST/archive/cards-$(date -u +%Y-%m).jsonl.gz"
  fx_in 'NOPRICE_CMD='"'"'python3 "$CODE/../.claude/scripts/dashboard_limit.py" unpriced'"'"'; noprice || exit 3; jq -c .missing "$NOPRICE"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["ran-archived","ran-build","ran-first","ran-lane","ran-safety","ran-split","ran-warm"]' ] \
    || fail "the models that ran are not those asked for ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: the owner was asked for a price of codex-auto-review, the name Codex gives its own approval checks, from a
# card's step or from a Codex session of the Foreman or a lane. Each source also names a model that is asked for, so a
# source that is not read fails the case.
t_pricesaskedauto() {
  twoprojects '{}' '{}'
  jq -cn '{card: "c1-5", step: "review", time: (now | todate), model: "gpt-6.3-astra", usage: {input: 1},
    stats: {approvals: {checks: 5, parts: [{model: "codex-auto-review", checks: 4, usage: {input: 16356, read: 62418, write: 0, output: 341}},
      {model: "ran-safety", checks: 1, usage: {input: 1, read: 0, write: 0, output: 1}}]}}}' > "$ST/cards.jsonl"
  echo '["codex-auto-review","ran-lane"]' > "$ST/outside-models.json"
  fx_in 'NOPRICE_CMD='"'"'python3 "$CODE/../.claude/scripts/dashboard_limit.py" unpriced'"'"'; noprice || exit 3; jq -c .missing "$NOPRICE"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["ran-lane","ran-safety"]' ] || fail "the models asked for are not all but Codex's own approval checker ($RC): $(cat "$T/$CASE/run.out")"
}
