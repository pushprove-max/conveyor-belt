#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the control record.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
# Bugs: a control action changes the record when it should not (a bad argument, a seat with no CLI, a model a
# CLI would read as an option, an effort the CLI does not take), or does not change it; a record with no file, or one that names no
# cap, seat or effort, or a default, is not the seed; a paused, stopped or guarded loop picks; a
# guard with no reading pauses, or health does not say the reading is missing; a held or excluded issue is picked;
# the order list is not picked first; the cap in force is not the record's; a model change reaches a session already
# running, or not the next one; a seat the record names no model for is said to have one; a step's line does not name its
# model, or is priced at another one; stop blocks its card, or leaves its worktree or its issue out of the queue;
# the snapshot leaves out the record, the queue, the held and skipped issues, the forecast or the models in force.
# One case for each part (t_control, t_controlpick, t_controlread, t_controlmodel, t_controlstop), so they run side by
# side; each starts from the seeded record (setup) with the limit reading below. A case checks the
# record and the pick by direct calls (fx_in); only the facts no direct call shows run a real loop.
controlsetup() { # <issues json>
  setup "$1"
  S=$ST; C=$S/control.json
  tune '.tunables.limitTtl = 0'
  export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  ctl() { loop control "$@" 2>&1; }
  picks() { st 'select(.step == "picked") | .issue' | tr '\n' ' '; }
}
t_control() {
  controlsetup "[$(issue 5 2026-01-01 P2),$(issue 6 2026-02-01 P1 area:billing),$(issue 8 2026-03-01 P2),$(issue 9 2026-04-01 P0)]"
  # The actions. No file: the record the engine reads (ctlread) is the defaults, the plugin project's own settings
  # (#593; bug: a new project started on one card at once, no guard, no judge and no seat set, or pushed every landing
  # with nobody asked: push is off). A record with no seat or effort has the seed: the first of the
  # models its CLI reports (clireport(), lib.sh), at medium. Bugs (issue 1894): a word other than on or off set the rule Docs
  # sweeps or Harm batches, or the refusal did not name it; a record written before the rule existed read as on, so the
  # loop filed cards nobody turned on.
  local w
  # shellcheck disable=SC2034 # q is read in fx_in's shell
  local -A q=([none]='[.mode, .cap, .guard, .held, .order, .model, .reviewer, .judge, .judgeOn, .judgeAlways, .rules, .depGuard, .start]'
    [seed]='[.models, .efforts, .builderCap, (.homes | [.["control.cap"].value, (.["control.model"] | [.value.model, .home])])]'
    [homes]='.homes | [.["tunables.poll"], .["tunables.limitTtl"], .["rulings.log"].home, .["checks"].home, .["control.cap"], (.["control.model"] | [.value.model, .home])]'
    [schema]='.homes | [.["tunables.poll"], .["checks"], .["rulings.log"]]')
  local want=('no record does not read as the plugin project'\''s settings, or the read wrote it' 'none: ["run",6,98,[],[],{"model":"claude-opus-5-6","effort":"medium"},{"model":"gpt-6.1-sol","effort":"medium"},{"model":"claude-opus-5-6","effort":"medium"},true,[],{"P0":true,"P1":true,"P2":true,"P3":true,"p3fix":false,"followups":true,"push":false,"visible":false,"split":"on","pick":"off","lint":true,"willcheck":true,"testissues":true,"foremanissues":true,"followupissues":true,"releaseissues":true,"relnotes":true,"splitissues":true,"healsdays":30,"batchsize":10,"followupdepth":3,"blockrun":3,"cardusd":10,"issueusd":25,"dayusd":0,"failfast":true,"teststeponly":false,"testskip":false,"teststep":"on","pushbatch":false,"pushbatchwhen":2,"pushbatchtests":"linked","flakyheld":false,"docsweeps":false,"harmbatch":false,"healbatch":false,"nightly":false,"p2followups":"queue","quiet":null,"never":[]},true,"queue"] kept'
    'no record does not have the seed'\''s seats and the defaults'\'' cap, or health does not name the control record as the seat'\''s home' 'seed: [{"claude":"claude-opus-5-6","codex":"gpt-6.1-sol"},{"claude":"medium","codex":"medium"},6,[6,["claude-opus-5-6","control record"]]]'
    'a record with no seat or effort does not have the catalogue default' 'cap3: [{"claude":"m","codex":"x2"},{"claude":"medium","codex":"medium"},3]'
    'legacy overlap leaked into the rules or changed another default' 'p1: [false,false,false,false,false]'
    'legacy serena leaked into rules or preset maps' 's1: [false,false,false,false,true]')
  # Shell-only seat/action refusals plus representative rule-family smoke refusals (pure Python rule-boundary
  # repetitions are covered in conveyor/pylib/tests/test_control_core.py).
  local bad=('cap 101' 'cap 0' 'guard 101' 'hold' 'hold x' 'unpin' 'unpin x' 'rules P4=off' 'rules P1=maybe' 'rules willcheck=maybe' 'rules wholeSuite=on' 'rules grown=on' 'rules docsfix=on' 'rules bugproof=on' 'rules visible=shadow' 'rules pushbatchwhen=24:00' 'rules pushbatchtests=whole' 'rules blockrun=101' 'rules mutidle=on' 'rules mutwhen=both' 'rules mutmin=70' 'rules cardusd=0' 'rules serena=build' 'pause now' 'frob' 'model claude m bogus' 'model m' 'model nosuch m' 'reviewer m' 'model claude --help' 'reviewer codex x max' 'model default high')
  # Each action ('' reads the record), a jq filter of the record read after it and what that must be, in order.
  local clear=('cap 9' .cap 9 'cap off' .cap null 'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' 'model default' .model null 'reviewer codex x2 low' .reviewer '{"model":"x2","effort":"low","cli":"codex"}' 'reviewer default' .reviewer null)
  local mut=('cap 100' .cap 100 '' .cap 100 'cap 1' .cap 1 'guard 50' .guard 50 'hold 8 6' .held '[6,8]' 'release 6' .held '[8]' 'order 9 5 9' .order '[9,5]' 'order 9 5 8' .order '[9,5,8]' 'unpin 5 6' .order '[9,8]' 'order 9 5' .order '[9,5]'
    'rules P1=off area:billing=off followups=off' .rules '{"P0":true,"P1":false,"P2":true,"P3":true,"p3fix":false,"followups":false,"push":false,"visible":false,"split":"on","pick":"off","lint":true,"willcheck":true,"testissues":true,"foremanissues":true,"followupissues":true,"releaseissues":true,"relnotes":true,"splitissues":true,"healsdays":30,"batchsize":10,"followupdepth":3,"blockrun":3,"cardusd":10,"issueusd":25,"dayusd":0,"failfast":true,"teststeponly":false,"testskip":false,"teststep":"on","pushbatch":false,"pushbatchwhen":2,"pushbatchtests":"linked","flakyheld":false,"docsweeps":false,"harmbatch":false,"healbatch":false,"nightly":false,"p2followups":"queue","quiet":null,"never":["area:billing"]}'
    'rules area:billing=on followups=on pushbatchwhen=02:30 pushbatchtests=all blockrun=0 cardusd=5 issueusd=off push=on visible=on split=shadow lint=off' '[.rules.never,.rules.followups,.rules.pushbatchwhen,.rules.pushbatchtests,.rules.blockrun,.rules.cardusd,.rules.issueusd,.rules.push,.rules.visible,.rules.split,.rules.lint]' '[[],true,"02:30","all",0,5,0,true,true,"shadow",false]'
    'rules foremanissues=off followupissues=off releaseissues=off splitissues=off docsweeps=on harmbatch=on healbatch=on' '[.rules.foremanissues,.rules.followupissues,.rules.releaseissues,.rules.splitissues,.rules.docsweeps,.rules.harmbatch,.rules.healbatch,.rules.never]' '[false,false,false,false,true,true,true,[]]'
    'rules foremanissues=on splitissues=on docsweeps=off harmbatch=off healbatch=off lint=on push=off visible=off split=on' '[.rules.foremanissues,.rules.splitissues,.rules.docsweeps,.rules.harmbatch,.rules.healbatch,.rules.lint,.rules.push,.rules.visible,.rules.split]' '[true,true,false,false,false,true,false,false,"on"]'
    'flakyheld on' '[.rules.flakyheld, .rules.never]' '[true,[]]' 'flakyheld off' .rules.flakyheld false 'rules flakyheld=on' .rules.flakyheld true 'rules flakyheld=off' .rules.flakyheld false
    'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' 'reviewer codex x2 low' .reviewer '{"model":"x2","effort":"low","cli":"codex"}' 'reviewer codex x2 medium' .reviewer '{"model":"x2","effort":"medium","cli":"codex"}' 'model claude m' .model '{"model":"m","effort":null,"cli":"claude"}'
    'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' pause .mode '"pause"' stop .mode '"stop"' resume .mode '"run"')
  fx_in 'n=0; h() { whole && health | jq -c "$1"; }
    rm "$CONTROL" || exit 8; echo "none: $(control | jq -c "${q[none]}") $([ -e "$CONTROL" ] && echo written || echo kept)"
    echo "seed: $(h "${q[seed]}")"
    echo "{\"cap\":3,\"model\":null,\"reviewer\":{\"cli\":\"codex\",\"model\":\"x2\"}}" > "$CONTROL"; echo "cap3: $(h "[.models, .efforts, .builderCap]")"
    echo "{\"rules\": {\"P1\": false, \"overlap\": false}}" > "$CONTROL"; echo "p1: $(control | jq -c "[(.rules | has(\"overlap\")), .rules.docsweeps, .rules.harmbatch, .rules.healbatch, .rules.P1]")"; rm "$CONTROL"
    echo "{\"rules\":{\"serena\":[\"build\"]},\"preset\":{\"id\":\"p\",\"version\":1,\"at\":\"2026-01-01T00:00:00Z\",\"set\":{\"rules\":{\"serena\":[\"build\"],\"P1\":true}},\"was\":{\"rules\":{\"serena\":[]},\"preset\":{\"set\":{\"rules\":{\"serena\":[\"review\"]}}}}}}" > "$CONTROL"
    echo "s1: $(control | jq -c "[(.rules | has(\"serena\")), (.preset.set.rules | has(\"serena\")), (.preset.was.rules | has(\"serena\")), (.preset.was.preset.set.rules | has(\"serena\")), .preset.set.rules.P1]")"; rm "$CONTROL"
    for r in flakyheld:docsweeps docsweeps:harmbatch harmbatch:healbatch; do out=$(locked control rules ${r#*:}=maybe 2>&1); rc=$?
      [ "$rc" = 2 ] && [ ! -e "$CONTROL" ] && grep -qF "|${r%:*}|${r#*:}|" <<<"$out" || echo "bad: control rules ${r#*:}=maybe, exit $rc, not refused with the usage line naming it: $out"; done
    for a in "${bad[@]}"; do out=$(locked control $a 2>&1); rc=$?; n=$((n + 1))
      [ "$rc" = 2 ] && [ ! -e "$CONTROL" ] || echo "bad: control $a, exit $rc, record $(cat "$CONTROL" 2>&1): $out"; done
    for g in clear mut; do declare -n l=$g; set -- "${l[@]}"; unset -n l
      while [ $# -ge 3 ]; do got=$({ [ -z "$1" ] || locked control $1 >/dev/null; } && control | jq -c "$2"); n=$((n + 1)); [ "$got" = "$3" ] || echo "$g: control $1 | jq $2: $got, not $3"; shift 3; done; done
    echo "ran $n"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "ran $(( ${#bad[@]} + (${#clear[@]} + ${#mut[@]}) / 3 ))" ] || fail "the batch of control actions did not run whole (exit $RC): $(cat "$T/$CASE/run.out")"
  for g in 'bad:an action was not refused with nothing changed' 'clear:a default does not clear the setting' 'mut:an action did not change the record as asked'; do
    ! grep -q "^${g%%:*}:" "$T/$CASE/run.out" || fail "${g#*:}: $(grep "^${g%%:*}:" "$T/$CASE/run.out")"; done
  wants() { for ((w = 0; w < ${#want[@]}; w += 2)); do grep -qxF "${want[w + 1]}" "$T/$CASE/run.out" || fail "${want[w]}: $(grep "^${want[w + 1]%%:*}: " "$T/$CASE/run.out")"; done; }; wants
  # The CLI: an action with its arguments and its exit, and the record file after it, as the Board and the Foreman call it.
  loop control guard off >/dev/null && loop control cap 5 >/dev/null && [ "$(jq -c '[.guard, .cap]' "$C")" = '[null,5]' ] || fail "an action did not change the record as asked: $(cat "$C")"
  # Bug it catches: healbatch=off dropped the key (read back as false from the defaults), or `preset save` (PRESETRULES) left
  # out healbatch or batchsize.
  loop control rules healbatch=on batchsize=5 >/dev/null && loopstdb preset save "Heal" > "$T/$CASE/save" 2>&1 && loop control rules healbatch=off >/dev/null && [ "$(jq -c .rules.healbatch "$C")" = false ] \
    && [ "$(loopstdb preset list | jq -c '[.presets[] | select(.id == "heal") | .set.rules | [.healbatch, .batchsize]]')" = '[[true,5]]' ] || fail "healbatch=off did not store false, or preset save dropped healbatch or batchsize: $(cat "$C" "$T/$CASE/save")"
  # The Board's model settings: each in force, where it comes from, and the full catalogue choices.
  settings() { loop snapshot --fresh | jq -c '.modelSettings | [(.builder, .reviewer) | [.model, .effort, .modelFrom, .effortFrom, (.choices | length > 0), (.efforts | length)]]'; }
  [ "$(settings)" = '[["m2","high","control","control",true,5],["x2","medium","control","control",true,5]]' ] || fail "snapshot model settings set by the record: $(settings)"
  # Health: the models in force, each value in force and its home (plan section 6), a schema default as the home of a
  # pack field left out; a seat the record names no model for has the first model its CLI reports.
  fx_in 'h() { whole && health | jq -c "$1"; }
    echo "force: $(h "[.models, .efforts, .builderCap]")"; echo "homes: $(h "${q[homes]}")"; echo "schema: $(tuned "del(.tunables.poll) | del(.checks) | del(.rulings)" h "${q[schema]}")"
    jq -c ".model = {cli: \"claude\", model: \"gone\", effort: \"high\"}" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 3; echo "gone: $(h "[.models.claude, .efforts.claude]")"
    jq -c ".model = null" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 3; echo "nomodel: $(h "[.models, .efforts]")"'
  want=('health does not name the models in force' 'force: [{"claude":"m2","codex":"x2"},{"claude":"high","codex":"medium"},5]'
    'health does not name each value'\''s home' 'homes: [{"value":30,"home":"pack"},{"value":0,"home":"pack"},"pack","pack",{"value":5,"home":"control record"},["m2","control record"]]'
    'health does not name a schema default as the home' 'schema: [{"value":30,"home":"schema default"},{"value":[],"home":"schema default"},{"value":null,"home":"none"}]'
    'a model with its CLI named is not kept in force' 'gone: ["gone","high"]' 'a seat with no model does not have the catalogue default' 'nomodel: [{"claude":"m","codex":"x2"},{"claude":"medium","codex":"medium"}]')
  [ "$RC" = 0 ] || fail "the health reads did not run whole (exit $RC): $(cat "$T/$CASE/run.out")"; wants
  [ "$(settings)" = '[["m","medium","seed","seed",true,5],["x2","medium","control","control",true,5]]' ] || fail "snapshot model settings with no builder model: $(settings)"
  # A record that does not read: nothing is picked, and health says so. A real run, as only a run shows its own exit.
  echo '{"mode":"sideways"}' > "$C"; loop run >/dev/null 2>&1 && fail "a run went on over a control record that does not read" # loop: the run's exit over the record
  [ -z "$(picks)" ] && [ "$(loop health | jq -r .state)" = "control record unreadable" ] || fail "an unreadable record: $(picks) $(loop health)"
}
# An outage dropped the hold before reset. Keeping it must not put stale usage on a closing line.
t_guardoutage() {
  local reset want state pick h snap
  setup "[$(issue 5 2026-01-01 P2)]"; S=$ST; tune '.tunables.limitTtl = 0'
  loop control guard 50 >/dev/null
  export CONVEYOR_LIMIT_CMD='exit 1'
  for reset in 3600 0; do
    jq -cn --argjson s "$reset" '{time: (now - 7200 | todate), pct: 50,
      resetsAt: (now + $s | todate | sub("Z$"; ".000000+00:00"))}' >> "$S/limit.jsonl"
    if [ "$reset" = 0 ]; then
      want=reset-pending state=running pick=5
    else
      want=stale-held state="paused by guard" pick=''
    fi
    h=$(loop health) || fail "health failed"
    snap=$(loop snapshot --fresh | jq -c .health) || fail "snapshot failed"
    fx_in 'ending && drypick "$STUB/issues.json" "${CONTROL%/*}"'
    [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$(printf '{}\n%s' "$pick")" ] \
      || fail "$want: ending and pick gave $(cat "$T/$CASE/run.out")"
    for h in "$h" "$snap"; do
      jq -e --arg s "$state" --arg w "$want" '.state == $s and .guard.state == $w and .guard.missing == ($w == "reset-pending")' <<<"$h" >/dev/null \
        || fail "$want: $(jq -c '[.state,.guard]' <<<"$h")"
    done
  done
}

t_controlpick() {
  controlsetup "[$(issue 5 2026-01-01 P2),$(issue 6 2026-02-01 P1 area:billing),$(issue 8 2026-03-01 P2),$(issue 9 2026-04-01 P0)]"
  # The pick is the loop's own (drypick(), as `pick --dry`) on the case's records, in one engine shell (fx_in): no card
  # is built. Paused: nothing picked, and health says so. Then held #8, P1 off (#6) and #5 ordered first.
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'locked control pause >/dev/null || exit 3; echo "paused: [$(drypick "$STUB/issues.json" "${CONTROL%/*}")] $(whole && health | jq -r .state)"
    for a in resume "hold 8" "rules P1=off" "order 5"; do locked control $a >/dev/null || exit 4; done'
  [ "$RC" = 0 ] && grep -qx 'paused: \[\] paused' "$T/$CASE/run.out" || fail "a paused loop picked, or health did not say paused (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[(.queue.order | map(.issue)), (.queue.holding | map(del(.since))), .queue.skipped, .control.held, (.queue.next | map(.issue))]' <<<"$out")" \
    = '[[5,9],[{"issue":8,"title":"title 8","priority":"P2","followup":false,"retried":false,"created":"2026-03-01","cardKind":"issue","waitsFor":[],"by":{"login":"o","role":"you","pastContributor":false},"issueKey":"#8"}],[{"issue":6,"title":"title 6","rule":"P1","by":{"login":"o","role":"you","pastContributor":false},"issueKey":"#6"}],[8],[5,9]]' ] || fail "snapshot queue and record: $(jq -c '[.queue, .control]' <<<"$out")"
  # Held by you and skipped by a rule are both in Held, each with its reason; the four counts add up.
  [ "$(jq -c '.open | [.split, (.held | map([.issue, (.reasons | map(.rule // .kind) | join(","))]))]' <<<"$out")" = '[{"queued":2,"you":1,"labelOrRule":1,"landed":0,"landedOpen":0,"belt":0},[[6,"P1"],[8,"you"]]]' ] \
    || fail "the held issues and their reasons: $(jq -c .open <<<"$out")"
  [ "$(jq -c '[.forecast.cards, .forecast.usd, .forecast.pausesAt, .health.models]' <<<"$out")" = '[2,null,null,{"claude":"m","codex":"x"}]' ] \
    || fail "forecast with nothing landed, or the models in force: $(jq -c '[.forecast, .health.models]' <<<"$out")"
  # The guard: a reading at or over it pauses; one under it does not; no reading pauses nothing and health says so.
  # One real loop run, as only a run shows the guard's "paused by guard" message and exit, and the reading it asks for and records.
  fx_in 'locked control order 9 >/dev/null && locked control guard 50 >/dev/null'
  [ "$RC" = 0 ] || fail "order 9 and guard 50 failed: $(cat "$T/$CASE/run.out")"
  echo '{"seven_day":{"utilization":50}}' > "$STUB/limit"
  out=$(loop run 2>&1); [ -z "$(picks)" ] && grep -q 'the loop is paused by guard' <<<"$out" || fail "a reading at the guard did not pause the loop: $(picks) $out" # loop: the run's own guard message and recorded reading
  [ "$(loop health | jq -c '[.state, .guard.at, .guard.reading, .guard.missing, .guard.state]')" = '["paused by guard",50,50,false,"fresh"]' ] || fail "health under the guard: $(loop health)"
  rm "$S/limit.jsonl"; rm "$STUB/limit"
  # No reading: running, and health says it is missing. A reading of 49, asked for as the loop asks (guardread): the
  # picks in order: #9 (ordered first), #5, then none (#8 held, #6 P1 off). Then P1 on and billing never built: still none.
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'echo "missing: $(whole && health | jq -c "[.state, .guard.reading, .guard.missing]")"
    echo "{\"seven_day\":{\"utilization\":49}}" > "$STUB/limit"; c=$(ctl) && guardread "$c" ask >/dev/null || exit 3
    p=""; for k in 1 2 3; do n=$(drypick "$STUB/issues.json" "${CONTROL%/*}") || exit 4; p="$p${n:-none} "; [ -z "$n" ] || jq -cn --argjson n "$n" \
      "{card: \"c1-\(\$n)\", issue: \$n, step: \"picked\", time: \"2026-12-01T00:00:00Z\", tokens: {claude: 0, codex: 0}, result: \"ok\", sha: \"\", reason: \"\"}" >> "$STATE"; done
    locked control rules P1=on area:billing=off >/dev/null || exit 5; echo "picks: ${p}area: [$(drypick "$STUB/issues.json" "${CONTROL%/*}")]"'
  [ "$RC" = 0 ] && grep -qxF 'missing: ["running",null,true]' "$T/$CASE/run.out" || fail "no reading paused the loop, or health did not say it is missing (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qxF 'picks: 9 5 none area: []' "$T/$CASE/run.out" || fail "picks under the guard (49 of 50) with #9 ordered first, #8 held and P1 off, then billing never built: $(cat "$T/$CASE/run.out")"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '.queue.skipped | map([.issue, .rule])' <<<"$out")" = '[[6,"area:billing"]]' ] || fail "the skipped rule of #6: $(jq -c .queue <<<"$out")"
  # billing on again and #8 released: #6 (P1) is the next pick, on the last reading (49).
  fx_in 'locked control rules area:billing=on >/dev/null && locked control release 8 >/dev/null'
  [ "$RC" = 0 ] || fail "area:billing=on and release 8 failed: $(cat "$T/$CASE/run.out")"
  [ "$(loopstdb pick --dry --issues "$STUB/issues.json" --state "$S")" = 6 ] || fail "#6 is not picked with billing on again: $(loopstdb pick --dry --issues "$STUB/issues.json" --state "$S" 2>&1)"
  # The reading at the guard again: the guard pauses at #6, the queue's first, with #8 after it.
  echo '{"seven_day":{"utilization":50}}' > "$STUB/limit"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '[.forecast.pausesAt, .forecast.cards, .forecast.usd]' <<<"$out")" = '[6,2,null]' ] || fail "the forecast under the guard: $(jq -c .forecast <<<"$out")"
}
# The record is read at every use, but checked only when its text is not the one last checked (ctlread), and the cap in
# force is the record's. Bugs: it is checked again at every use, one jq run each, though it has not changed; or the
# check of the old text is kept after the record changed, so the loop goes on picking once it is paused; or the record's
# cap 1 is not the one in force, so two cards run at once. One real run shows each: only the loop's own turns read the
# record and the cap, and only a card in flight holds a slot.
t_controlread() {
  setup "[$(issue 5 2026-01-01 P2),$(issue 6 2026-01-02 P2)]"; S=$ST; echo "$GO" > "$STUB/codex-answer"
  loop control cap 1 >/dev/null
  # Scoped exported jq function (indented for fnclash.sh) keeps the in-process C jq builtin active while directly probing run()'s cap read.
  jq() { case "$*" in *'.cap // $d end'*) echo >> "$STUB/turns" ;; esac; command jq "$@"; }
  export -f jq
  : > "$STUB/turns"
  # Hold #5 for a whole turn under cap 1, then pause before #6 can take the slot.
  watchturns
  ctlbuild '.mode = "pause"' 2
  local operator=$! op_rc=0 t
  tuned '.tunables.poll = 1' loop run >/dev/null 2>&1 # loop: the record and the cap read at each of its turns
  wait "$operator" || op_rc=$?
  unset -f jq
  [ "$op_rc" = 0 ] || fail "the operator could not pause the loop"
  t=$(wc -l < "$STUB/turns")
  [ "$(st 'select(.issue == 6 or (.issue == 5 and .step == "landed")) | "\(.issue) \(.step)"' | sed -n 1p)" = "5 landed" ] \
    || fail "cap 1 let #6 start before #5 landed, or #5 did not land: $(st 'select(.step | IN("picked", "landed")) | "\(.issue) \(.step)"' | tr '\n' ,)"
  [ "$(st 'select(.step == "picked") | .issue' | tr '\n' ' ')" = "5 " ] || fail "the loop picked after the operator paused it: $(st 'select(.step == "picked") | .issue' | tr '\n' ' ')"
  [ "$t" -ge 4 ] || fail "the loop ran $t cap reads, not 4 or more"
}
# The model: changed while the build runs, the build keeps its model (the seed's, m at medium) and the next session
# (the fix) and the next review take the new ones; the step lines name each, and each is priced at its own model.
# The seats in force, the host's CLIs and whether each seat can start (seat, hostclis, seatready) are worked out once
# for the texts they are read from, in the loop's shell at each turn, and kept for the turn's subshells and the cards
# it starts. Bugs: each ask works them out again, one to three jq runs each; or what was kept is used after the
# record changed, so the fix or the review runs on the seat set before.
t_controlmodel() {
  setup "[$(issue 30 2026-07-01 P0)]"; S=$ST
  tune '.tunables.limitTtl = 0'
  printf '%s\n' "$NOGO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  # Scoped exported jq function (indented for fnclash.sh) keeps the in-process C jq builtin active while counting jq calls.
  jq() {
    case "$*" in
      *'def seatnow('*) echo >> "$STUB/seats" ;;
      *'$o.clis['*) echo >> "$STUB/hosts" ;;
      *'missing($h) // empty'*) echo >> "$STUB/ready" ;;
      *'.cap // $d end'*) echo >> "$STUB/turns" ;;
    esac
    command jq "$@"
  }
  export -f jq
  : > "$STUB/seats"; : > "$STUB/hosts"; : > "$STUB/ready"; : > "$STUB/turns"
  ctlbuild '.model = {model: "m2", effort: "high", cli: "claude"} | .reviewer = {model: "x2", effort: "low", cli: "codex"}'
  local operator=$! op_rc=0 s h r t priced
  : > "$STUB/sessions"; loop run 1 >/dev/null 2>&1 # loop: a session started by the loop reads the seats in force
  wait "$operator" || op_rc=$?
  unset -f jq
  [ "$op_rc" = 0 ] || fail "the operator could not change the seats"
  s=$(wc -l < "$STUB/seats") h=$(wc -l < "$STUB/hosts") r=$(wc -l < "$STUB/ready") t=$(wc -l < "$STUB/turns")
  [ "$(cut -d' ' -f1-5 "$STUB/sessions" | tr '\n' ,)" = "-p --model m --effort medium,-p --model m2 --effort high," ] || fail "sessions ran on: $(cat "$STUB/sessions")"
  [ "$(st 'select(.issue == 30 and (.step | IN("build", "review", "fix"))) | "\(.step) \(.model) \(.effort)"' | tr '\n' ,)" = "build m medium,review x2 low,fix m2 high,review x2 low," ] \
    || fail "the step lines do not name the model that ran them: $(st 'select(.issue == 30) | [.step, .result, .model, .effort, .reason[0:80]] | tostring' | tr "\n" " ")"
  # Each once per text, in the loop's shell and in the card's sessions that read the changed record: non-zero counts for
  # turns, host reports and start checks verify instrumentation fired so upper bounds cannot pass trivially (seats use seatpy: 0 jq runs).
  [ "$t" -ge 2 ] && [ "$s" -le 10 ] && [ "$h" -ge 1 ] && [ "$h" -le 10 ] && [ "$r" -ge 1 ] && [ "$r" -le 10 ] \
    || fail "the seats or the host's CLIs were worked out again (or instrumentation missed): $s seats, $h host reports and $r start checks in $t turns"
  loop check || fail "the record check refuses a line naming its model"
  priced=$(echo '{"cards":[{"models":{"claude":"claude-fable-5-2","codex":"gpt-6.1-sol"},"steps":[{"step":"build","model":"claude-opus-5-5","usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0}},{"step":"fix","usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0}}]}]}' \
    | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cards | jq -c '.cards[0] | [(.steps | map(.usd | numbers |= round)), .usd, .steps[1].unpriced]')
  # A step whose line names no model is unpriced and says so, never priced at the models in force now.
  [ "$priced" = '[[4,null],null,"no model recorded"]' ] || fail "a step is not priced at the model its line names: $priced"
}
t_controlstop() {
  # stop: the card in progress ends, its lines go to the retried file, no blocked line, no worktree; resume picks it again.
  setup "[$(issue 40 2026-08-01 P0)]"; S=$ST
  # The build has answered once when it is stopped: what it used so far stays in the records, as a build line
  # whose result is stopped, priced at the model it ran on (the seed's, m).
  printf '%s\n' 'echo "{\"type\":\"assistant\",\"message\":{\"id\":\"s1\",\"usage\":{\"input_tokens\":700,\"output_tokens\":5}}}"' \
    'sleep 60 & echo $! > "$STUB/sleeper"; : > "$STUB/building"; wait' > "$STUB/build"; rm -f "$STUB/building" # sleep: the build's child, there to be stopped with it
  tune '.tunables.idle = 1 | .tunables.poll = 1'
  # Each wait has its own deadline. A single wait's timeout can kill serve before the second build starts.
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; ! zyg_ok || eval "$(zyg_stdb)"
    exec bash "$SRC/conveyor.sh" serve > "$STUB/serve.out" 2>&1 ) & pid=$!; trap 'kill $pid 2>/dev/null' EXIT # loop: the stop goes to a running service
  wait_until "[ -e '$STUB/building' ] || ! kill -0 $pid" "cat '$STUB/serve.out'"; [ -e "$STUB/building" ] || fail "serve did not start #40: $(cat "$STUB/serve.out")"
  card=$(st 'select(.issue == 40 and .step == "picked") | .card'); loop control stop >/dev/null
  wait_until "[ -z \"\$(st 'select(.issue == 40) | .card')\" ] || ! kill -0 $pid" "cat '$STUB/serve.out'"
  [ -z "$(st 'select(.issue == 40) | .card')" ] && [ -n "$(jq -r --arg c "$card" 'select(.card == $c and .step == "picked") | .card' "$S/retried.jsonl")" ] \
    && [ -z "$(jq -r --arg c "$card" 'select(.card == $c and .step == "blocked")' "$S/retried.jsonl")" ] && [ ! -e "$T/$CASE/cards/$card" ] \
    && ! pgrep -f "$STUB/claude" >/dev/null && ! kill -0 "$(cat "$STUB/sleeper")" 2>/dev/null && grep -q "stopped card $card" "$STUB/serve.out" \
    || fail "stop did not end card $card as asked: $(st 'select(.issue == 40)') $(cat "$STUB/serve.out")"
  # Bug (#3053): the stopped line named no CLI (cli), so the Card Inspector's model pill of the step read null: it
  # names the seat's, claude, from the build's live record (seatCli).
  [ "$(jq -c --arg c "$card" 'select(.card == $c and .step == "build") | [.result, .tokens.claude, .usage.input, .usage.output, .model, .cli]' "$S/retried.jsonl")" = '["stopped",705,700,5,"m","claude"]' ] \
    || fail "the stopped build's spend or CLI is not recorded: $(jq -c --arg c "$card" 'select(.card == $c)' "$S/retried.jsonl")"
  loop check || fail "the stopped build line does not check"
  kill -0 $pid 2>/dev/null || fail "serve ended on a stop"
  [ "$(loop snapshot --fresh | jq -c '[.health.state, (.queue.order | map(.issue) | index(40) != null)]')" = '["stopped",true]' ] || fail "the stopped issue is not back in the queue"
  # resume: the service picks #40 again and its build starts; the case stops that card too and does not build it whole.
  rm -f "$STUB/building"; loop control resume >/dev/null
  wait_until "[ -e '$STUB/building' ] || ! kill -0 $pid" "cat '$STUB/serve.out'"; [ -e "$STUB/building" ] || fail "resume did not pick the stopped issue again: $(cat "$STUB/serve.out")"
  loop control stop >/dev/null; wait_until "[ -z \"\$(st 'select(.issue == 40) | .card')\" ] || ! kill -0 $pid" || fail "the second stop did not end #40's card"
  kill $pid; wait $pid 2>/dev/null; trap - EXIT; :
}

# The Board's Close on a pipeline change held for the owner: it runs what dashboard_server.py's close runs on the host
# (gh-write issue close with the Board's comment, then shut), on a held follow-up that has no card. Bugs: shut fails,
# or touches the card records, when the issue has no blocked card, so the Board shows a refusal though the issue was
# closed; the comment does not say it was closed from the Board; the closed issue stays in Needs you because the
# control record still holds it.
t_heldclose() {
  setup "$(jq -cn '[{number: 41, title: "[P1] a.txt:1 a slow gate", body: "Follow-up to #7 (Conveyor card c1-7).\n\nCost to every card: not assessed",
    milestone: null, createdAt: "2026-01-01", labels: [{name: "P1"}]}]')"
  loop control hold 41 >/dev/null || fail "hold 41 exited non-zero"
  [ "$(loop snapshot --fresh | jq -c '.needsYou.pipeline | map(.issue)')" = '[41]' ] || fail "the held follow-up is not in Needs you: $(loop snapshot --fresh | jq -c .needsYou.pipeline)"
  touch "$ST/cards.jsonl"; before=$(cat "$ST/cards.jsonl")
  # shut exits 4 when it shuts nothing, which the Board's close takes as no failure (dashboard_server_control.py).
  loopstdb gh-write issue close 41 --comment "Closed from the Board's Needs you list." >/dev/null && { loopstdb shut 41 --closed >/dev/null 2>&1 || [ $? = 4 ]; } || fail "the Board's close of #41, which has no card, exited non-zero"
  [ "$(cat "$STUB/closed")" = 41 ] && [ "$(cat "$STUB/close-comments")" = "--comment Closed from the Board's Needs you list." ] \
    || fail "#41 was not closed with the Board's comment: $(cat "$STUB/closed" "$STUB/close-comments" 2>&1)"
  [ "$(cat "$ST/cards.jsonl")" = "$before" ] || fail "the close of #41 changed the card records, though #41 has no card"
  # GitHub lists it closed now: it leaves Needs you, though the control record still holds it.
  echo '[]' > "$STUB/issues.json"
  [ "$(jq -c .held "$ST/control.json")" = '[41]' ] && [ "$(loop snapshot --fresh | jq -c .needsYou.pipeline)" = '[]' ] \
    || fail "the closed #41 is still in Needs you: $(loop snapshot --fresh | jq -c .needsYou.pipeline)"
}
# Shell-only schema (ctlcheck, ctlread) and conveyor/README.md default checks in one case.
# Bugs caught: unknown keys from a newer engine refused or bad known keys beside them accepted (#516); string
# rules.healbatch accepted; saved cap/judgeOn/split/push overridden by defaults (#593); conveyor/README.md rule
# defaults paragraph or Split entry disagrees with ctlread (#446); bad suiteAtOnce (#1174), cardusd/issueusd/usdraise,
# suiteMode (#1364) or suiteMachine (ssh/devbox/setupAt/box, #1274) accepted, or valid devbox/setupAt refused.
t_controlschema() {
  # shellcheck disable=SC2034 # CTL_K and HERE are read by ctlread, run by the eval
  local CTL0 CTL_K=() CTL_V CONTROL=$T/$CASE/control.json HERE=$SRC r para off split want entry v a
  CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/,/^}/p; /^ctlread() {/,/^}/p; /^notwhole() {/,/^}/p' "$SRC/lib/control.sh")"
  r=$(jq -c '.later = {cli: "codex"} | .rules.later = "on"' <<<"$CTL0")
  [ "$(ctlcheck <<<"$r" | jq -c '[.later, .rules.later]')" = '[{"cli":"codex"},"on"]' ] || fail "a whole record with unknown keys was refused or dropped them"
  ! ctlcheck <<<"$(jq -c '.mode = "fast"' <<<"$r")" >/dev/null || fail "a bad mode beside an unknown key was accepted"
  ! ctlcheck <<<"$(jq -c '.rules.push = "yes"' <<<"$r")" >/dev/null || fail "a bad rules.push beside an unknown rule was accepted"
  ! ctlcheck <<<"$(jq -c '.rules.healbatch = "on"' <<<"$CTL0")" >/dev/null || fail "a record with rules.healbatch \"on\", a string, was accepted"
  mkdir -p "$T/$CASE" && echo '{"cap":2,"judgeOn":false}' > "$CONTROL"
  ctlread || fail "a record that sets cap and judgeOn alone did not read"
  [ "$(jq -c '[.cap, .judgeOn, .guard, .model, .reviewer, .judge, .rules.visible, .rules.push, .rules.split, .depGuard, .start]' <<<"$CTL_V")" \
    = '[2,false,98,{"model":"claude-opus-5-6","effort":"medium"},{"model":"gpt-6.1-sol","effort":"medium"},{"model":"claude-opus-5-6","effort":"medium"},false,false,"on",true,"queue"]' ] \
    || fail "the record's cap 2 and judge off were not kept, or a key it leaves out is not the new defaults': $CTL_V"
  # conveyor/README.md's rule defaults paragraph and Split entry (continuation lines joined) must match ctlread (#446).
  para=$(awk '/^Every rule is on by default/ {p = 1} p && /^$/ {exit} p' "$SRC/README.md" | tr '\n' ' ')
  off=$(sed -n 's/.*except \(.*\), which are off.*/\1/p' <<<"$para" | grep -o '`[A-Za-z0-9]*`' | tr -d '`' | jq -Rsc 'split("\n") | map(select(. != ""))')
  split=$(sed -n 's/.*`split`, which is `\([a-z]*\)`.*/\1/p' <<<"$para")
  [ -n "$split" ] || split=$(jq -r 'if IN(.[]; "split") then "off" else "on" end' <<<"$off")
  case $para in
    *"saved before a rule existed reads that rule at its default"*)
      want=$(jq -c --argjson off "$off" --arg split "$split" '{P0: true, P1: true, P2: true, P3: true, followups: true, push: true, visible: true}
        | with_entries(.value = (.key | IN($off[]) | not)) + {split: $split}' <<<null) ;;
    *"saved before a rule existed reads that rule as on"*) want='{"P0":true,"P1":true,"P2":true,"P3":true,"followups":true,"push":true,"visible":true,"split":"on"}' ;;
    *) want='"no rule for an older record"' ;;
  esac
  [ "$(jq -c '.rules | {P0, P1, P2, P3, followups, push, visible, split}' <<<"$CTL_V")" = "$want" ] \
    || fail "conveyor/README.md's rule defaults paragraph claims $want, but ctlread gives $(jq -c .rules <<<"$CTL_V")"
  entry=$(awk 'p && !/^  / {exit} /^- `split`:/ {p = 1} p' "$SRC/README.md" | tr -s ' \n' '  ' | sed -n 's/.*It is `\{0,1\}\([a-z]*\)`\{0,1\} by default.*/\1/p')
  [ "$entry" = "$(jq -r .rules.split <<<"$CTL_V")" ] || fail "conveyor/README.md's Split entry says '$entry', but ctlread gives $(jq -r .rules.split <<<"$CTL_V")"
  echo '{"rules":{"split":"shadow"}}' > "$CONTROL"; ctlread && [ "$(jq -r .rules.split <<<"$CTL_V")" = shadow ] || fail "split shadow not kept over default on: $CTL_V"
  echo '{"rules":{"push":true}}' > "$CONTROL"; ctlread && [ "$(jq .rules.push <<<"$CTL_V")" = true ] || fail "push true not kept over defaults: $CTL_V"
  # suiteAtOnce, cardusd/issueusd/usdraise, suiteMode and suiteMachine defaults and schema boundaries.
  [ "$(ctlcheck <<<'{}' | jq -c '[.suiteAtOnce, .rules.cardusd, .rules.issueusd, .suiteMode, .suiteMachine]')" = '[2,10,25,"serial",{"kind":"local"}]' ] || fail "control defaults mismatch"
  [ "$(ctlcheck <<<'{"suiteAtOnce":4,"rules":{"cardusd":0,"issueusd":100000},"usdraise":{"5":30,"12":100000}}' | jq -c '[.suiteAtOnce, .rules.cardusd, .rules.issueusd, .usdraise]')" = '[4,0,100000,{"5":30,"12":100000}]' ] \
    || fail "valid suiteAtOnce/usd/usdraise not kept"
  for v in 0 -1 1.5 '"2"' null; do ! ctlcheck <<<"{\"suiteAtOnce\":$v}" >/dev/null || fail "bad suiteAtOnce $v accepted"; done
  for a in '{"rules":{"cardusd":-1}}' '{"rules":{"cardusd":1.5}}' '{"rules":{"cardusd":"5"}}' '{"rules":{"issueusd":100001}}' '{"rules":{"issueusd":null}}' '{"rules":{"issueusd":true}}'; do
    ! ctlcheck <<<"$a" >/dev/null || fail "bad dollar limit $a accepted"; done
  for v in '[]' '{"5":0}' '{"5":100001}' '{"5":1.5}' '{"5":"30"}' '{"0":30}' '{"x":30}' '{"5":null}'; do
    ! ctlcheck <<<"{\"usdraise\":$v}" >/dev/null || fail "bad usdraise $v accepted"; done
  for v in '"mixed"' null 1 '"Parallel"'; do ! ctlcheck <<<"{\"suiteMode\":$v}" >/dev/null || fail "bad suiteMode $v accepted"; done
  ctlcheck <<<'{"suiteMachine":{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m"}}' >/dev/null || fail "whole devbox rule refused"
  ctlcheck <<<'{"suiteMachine":{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","setupAt":"2026-11-20T15:04:00Z"}}' >/dev/null || fail "devbox rule with setupAt refused"
  for a in '{"kind":"ssh","target":"-oProxyCommand=x","dir":"~"}' '{"kind":"ssh","target":"h","dir":"rel"}' '{"kind":"ssh","target":"h"}' '{"kind":"box"}' '{"kind":"local","target":"h"}' \
    '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x"}' '{"kind":"devbox","size":"-x","tag":"conveyor-suite-x","idleStop":"15m"}' '{"kind":"devbox","size":"4x8","tag":"x","idleStop":"15m"}' \
    '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"soon"}' '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","target":"h"}' \
    '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","setupAt":"yesterday"}' '{"kind":"ssh","target":"h","dir":"~","setupAt":"2026-11-20T15:04:00Z"}' \
    '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","box":"-x"}'; do
    ! ctlcheck <<<"{\"suiteMachine\":$a}" >/dev/null || fail "bad suiteMachine $a accepted"; done
}
# Shell-only control mutations (onboarded, atonce, suite-mode) plus real CLI dispatch for unknown-key preservation
# (#516) and atomic multi-rule refusal (cardusd/issueusd). Bugs caught: unknown keys dropped on write; partial write on
# multi-rule refusal; onboarded not null on a new record, dropping prior rules, refusing 60 rules (#1789), writing bad
# keys, or reading non-list rules (#250); bad atonce (#1175) or suite-mode (#1364) written or mutating on refusal.
t_controlshellmut() {
  setup '[]'; C=$ST/control.json
  # Real CLI checks: unknown keys preserved on write; atomic multi-rule refusal and shell refusal leave record unchanged.
  jq -c '.later = {cli: "codex"} | .rules.later = "on"' "$C" > "$STUB/c.new" && mv "$STUB/c.new" "$C"
  loop control hold 7 >/dev/null || fail "hold 7 refused a record with unknown keys"
  [ "$(jq -c '[.held, .later, .rules.later]' "$C")" = '[[7],{"cli":"codex"},"on"]' ] || fail "control action dropped unknown keys: $(cat "$C")"
  loop control rules cardusd=7 >/dev/null || fail "cardusd=7 was refused"; local before out rc=0
  before=$(cat "$C"); out=$(loop control rules issueusd=5 cardusd=-1 2>&1) || rc=$?
  [ "$rc" = 2 ] && [ "$(cat "$C")" = "$before" ] || fail "rules issueusd=5 cardusd=-1 exited $rc or changed record: $out $(cat "$C")"
  rc=0; out=$(loop control atonce 0 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *"is not a whole number from 1"* ]] && [ "$(cat "$C")" = "$before" ] || fail "CLI atonce 0 exited $rc or changed record: $out"
  # Grouped fx_in batch for onboarded, atonce and suite-mode mutations and refusal loops.
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'rm "$CONTROL" || exit 3
    [ "$(control | jq -c "has(\"onboarded\") and .onboarded == null")" = true ] || { echo "fail: new record not onboarded null"; exit 1; }
    locked control onboarded build cap build >/dev/null || { echo "fail: onboarded build cap build"; exit 1; }
    out=$(control)
    [ "$(jq -c .onboarded.rules <<<"$out")" = "[\"build\",\"cap\"]" ] && jq -e ".onboarded.at | test(\"^20[0-9]{2}-[0-9]{2}-[0-9]{2}T\")" <<<"$out" >/dev/null \
      && [ "$(jq -c .onboarded.rules "$CONTROL")" = "[\"build\",\"cap\"]" ] || { echo "fail: onboarded not written: $out"; exit 1; }
    for b in "onboarded" "onboarded Build" "onboarded -x" "onboarded a=b" "onboarded $(seq -f r%g -s " " 101)"; do
      out=$(locked control $b 2>&1); rc=$?
      [ "$rc" = 2 ] && [ "$(jq -c .onboarded.rules "$CONTROL")" = "[\"build\",\"cap\"]" ] || { echo "fail: control $b exited $rc: $out"; exit 1; }
    done
    locked control onboarded start cap >/dev/null && [ "$(jq -c .onboarded.rules "$CONTROL")" = "[\"build\",\"cap\",\"start\"]" ] || { echo "fail: onboarded start cap dropped rule"; exit 1; }
    locked control onboarded $(seq -f r%g 60) >/dev/null && [ "$(jq -c "[.onboarded.rules[] | select(startswith(\"r\"))] | length" "$CONTROL")" = 60 ] || { echo "fail: onboarded 60 rules"; exit 1; }
    jq -c ".onboarded = {at: \"x\", rules: \"build\"}" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL"
    ! control >/dev/null 2>&1 || { echo "fail: non-list onboarded.rules was read"; exit 1; }
    rm "$CONTROL"
    locked control atonce 3 >/dev/null && [ "$(jq .suiteAtOnce "$CONTROL")" = 3 ] || { echo "fail: atonce 3"; exit 1; }
    for v in 0 -1 1.5 two 1000 ""; do
      out=$(locked control atonce "$v" 2>&1); rc=$?
      [ "$rc" = 2 ] && [[ $out == *"is not a whole number from 1"* ]] && [ "$(jq .suiteAtOnce "$CONTROL")" = 3 ] || { echo "fail: atonce $v exited $rc: $out"; exit 1; }
    done
    locked control suite-mode parallel >/dev/null && [ "$(jq -r .suiteMode "$CONTROL")" = parallel ] || { echo "fail: suite-mode parallel"; exit 1; }
    for v in mixed Parallel "" "serial parallel"; do
      out=$(locked control suite-mode "$v" 2>&1); rc=$?
      [ "$rc" = 2 ] && [ "$(jq -r .suiteMode "$CONTROL")" = parallel ] || { echo "fail: suite-mode $v exited $rc: $out"; exit 1; }
    done
    out=$(locked control suite-mode 2>&1); rc=$?; [ "$rc" = 2 ] || { echo "fail: suite-mode no arg exited $rc: $out"; exit 1; }
    locked control suite-mode serial >/dev/null && [ "$(jq -r .suiteMode "$CONTROL")" = serial ] || { echo "fail: suite-mode serial"; exit 1; }'
  [ "$RC" = 0 ] || fail "shell mutation batch failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# `control suite-machine` (lib/suitehost.sh, #1274): real CLI dispatch + grouped fx_in batch for ssh, devbox, setupAt
# preservation/Undo and named --box rules. Bugs caught: wrong default folder/size/tag/idleStop; option-injection target
# or size/box written; refusal mutating record; saving same size or same --box dropping setupAt; new size or other box
# keeping prior setupAt; devbox keeping prior --box.
t_controlsuitemachine() {
  setup '[]'; C=$ST/control.json; local out rc=0
  loop control suite-machine ssh tester@box.example.com >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"ssh","target":"tester@box.example.com","dir":"~/conveyor-suite"}' ] \
    || fail "CLI suite-machine ssh did not write ~/conveyor-suite: $(jq -c .suiteMachine "$C")"
  out=$(loop control suite-machine ssh -oProxyCommand=x 2>&1) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"ssh","target":"tester@box.example.com","dir":"~/conveyor-suite"}' ] \
    || fail "CLI suite-machine ssh -oProxyCommand=x exited $rc or changed record: $out"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'locked control suite-machine ssh box --dir /srv/suite >/dev/null && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"ssh\",\"target\":\"box\",\"dir\":\"/srv/suite\"}" ] || { echo "fail: ssh --dir"; exit 1; }
    for a in "ssh box --dir rel/path" "ssh" "ssh box --dir" "box" "local x"; do
      out=$(locked control suite-machine $a 2>&1); rc=$?
      [ "$rc" = 2 ] && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"ssh\",\"target\":\"box\",\"dir\":\"/srv/suite\"}" ] || { echo "fail: suite-machine $a ($rc): $out"; exit 1; }
    done
    locked control suite-machine devbox >/dev/null && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"devbox\",\"size\":\"4x8\",\"tag\":\"conveyor-suite-main\",\"idleStop\":\"15m\"}" ] || { echo "fail: devbox default"; exit 1; }
    locked control suite-machine devbox --size 8x16 >/dev/null && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"devbox\",\"size\":\"8x16\",\"tag\":\"conveyor-suite-main\",\"idleStop\":\"15m\"}" ] || { echo "fail: devbox 8x16"; exit 1; }
    jq -c ".suiteMachine.setupAt = \"2026-11-20T15:04:00Z\"" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL"
    locked control suite-machine devbox --size 8x16 >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$CONTROL")" = 2026-11-20T15:04:00Z ] || { echo "fail: same size dropped setupAt"; exit 1; }
    locked control suite-machine devbox --size 4x8 >/dev/null && [ "$(jq -c ".suiteMachine | has(\"setupAt\")" "$CONTROL")" = false ] || { echo "fail: new size kept setupAt"; exit 1; }
    locked control suite-machine local >/dev/null
    locked control suite-machine devbox --size 8x16 --setup-at 2026-11-20T15:04:00Z >/dev/null && [ "$(jq -c ".suiteMachine | [.size, .setupAt]" "$CONTROL")" = "[\"8x16\",\"2026-11-20T15:04:00Z\"]" ] || { echo "fail: --setup-at from local"; exit 1; }
    out=$(locked control suite-machine devbox --size 8x16 --setup-at yesterday 2>&1); rc=$?
    [ "$rc" = 2 ] && [ "$(jq -r .suiteMachine.setupAt "$CONTROL")" = 2026-11-20T15:04:00Z ] || { echo "fail: bad --setup-at ($rc): $out"; exit 1; }
    locked control suite-machine local >/dev/null && locked control suite-machine devbox --size 8x16 >/dev/null || { echo "fail: reset to 8x16"; exit 1; }
    for a in "devbox --size" "devbox --size -oX" "devbox --size a/b" "devbox 4x8" "devbox --size 4x8 x" "devbox --setup-at 2026-11-20T15:04:00Z" "devbox --dir ~" "devbox --box" "devbox --box -oX" "devbox --box a/b"; do
      out=$(locked control suite-machine $a 2>&1); rc=$?
      [ "$rc" = 2 ] && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"devbox\",\"size\":\"8x16\",\"tag\":\"conveyor-suite-main\",\"idleStop\":\"15m\"}" ] || { echo "fail: suite-machine $a ($rc): $out"; exit 1; }
    done
    locked control suite-machine devbox --box hand-made >/dev/null && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"devbox\",\"size\":\"4x8\",\"tag\":\"conveyor-suite-main\",\"idleStop\":\"15m\",\"box\":\"hand-made\"}" ] || { echo "fail: --box hand-made"; exit 1; }
    locked control suite-machine devbox --size 4x8 --box hand-made --setup-at 2026-11-20T15:04:00Z >/dev/null || { echo "fail: --box --setup-at"; exit 1; }
    locked control suite-machine devbox --box hand-made >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$CONTROL")" = 2026-11-20T15:04:00Z ] || { echo "fail: same --box dropped setupAt"; exit 1; }
    locked control suite-machine devbox --size 8x16 --box hand-made >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$CONTROL")" = 2026-11-20T15:04:00Z ] || { echo "fail: new size with same --box dropped setupAt"; exit 1; }
    locked control suite-machine devbox --box other >/dev/null && [ "$(jq -c ".suiteMachine | has(\"setupAt\")" "$CONTROL")" = false ] || { echo "fail: other --box kept setupAt"; exit 1; }
    locked control suite-machine devbox >/dev/null && [ "$(jq -c ".suiteMachine | has(\"box\")" "$CONTROL")" = false ] || { echo "fail: devbox kept prior --box"; exit 1; }
    locked control suite-machine local >/dev/null && [ "$(jq -c .suiteMachine "$CONTROL")" = "{\"kind\":\"local\"}" ] || { echo "fail: local"; exit 1; }'
  [ "$RC" = 0 ] || fail "suite-machine batch failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug (issue 1333): a hold sent the running loop nothing, so the loop took the new record only once its turn's timer
# ended. A hold wakes (URG) the process loop.json names, and only while loop.json's start time is that process's: a
# pid used again by another process after the loop ended is sent nothing. The stand-in logs each URG it is sent, and
# each WINCH: the test sends one after the first hold, and a URG sent before it is logged first (bash runs the traps
# of the signals pending by their number, URG 23 before WINCH 28), so the WINCH logged alone shows no URG came.
t_controlwake() {
  setup "[$(issue 4 2026-01-01)]"; S=$ST
  bash -c 'trap "echo urg >> \"\$0.urg\"" URG; trap "echo winch >> \"\$0.urg\"" WINCH; : > "$0.ready"; sleep 60 & s=$!; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -e "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" '{pid: $p, started: "Thu Jan  1 00:00:00 1970"}' > "$S/loop.json"
  loop control hold 4 >/dev/null || fail "hold 4 was refused"
  kill -WINCH "$e"; wait_until "grep -qx winch '$STUB/loop.urg'" || fail "the stand-in loop did not log the test's WINCH"
  [ "$(cat "$STUB/loop.urg")" = winch ] || fail "control hold 4 woke pid $e, which loop.json names with another start time: $(cat "$S/loop.json")"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$S/loop.json"
  loop control hold 4 >/dev/null || fail "hold 4 was refused"
  WAIT_CEILING=$(loadlimit 10) wait_until "grep -qx urg '$STUB/loop.urg'" || fail "control hold 4 did not wake the loop loop.json names: $(cat "$S/loop.json")"
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}
# Bug (issue 1333): a release sent the running loop nothing, so a loop asleep on its idle timer (the pack's idle, here
# 100 s) picked the released issue only once the timer ended. Here #4 is picked well before the timer would end.
# It runs the real `serve` loop, as only its own turn shows that the wake ends the wait and that the pick follows it.
t_controlwakeloop() {
  setup "[$(issue 4 2026-01-01)]"; S=$ST; tune '.tunables.idle = 100 | .tunables.poll = 1'; watchturns
  loop control hold 4 >/dev/null || fail "hold 4 was refused"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; ! zyg_ok || eval "$(zyg_stdb)"
    exec bash "$SRC/conveyor.sh" serve > "$STUB/serve.out" 2>&1 ) & lp=$! # loop: only the loop's own turn shows its idle wait ending on the release
  # The loop's first timer: it has picked nothing (#4 held) and sleeps on its idle timer.
  wait_until "grep -qxF '$R' '$TURNS'" "cat '$STUB/serve.out'" || fail "the loop took no turn"
  loop control release 4 >/dev/null || fail "release 4 was refused"
  WAIT_CEILING=$(loadlimit 20 100) wait_until "[ -n \"\$(st 'select(.issue == 4 and .step == \"picked\") | .card' 2>/dev/null)\" ]" "cat '$STUB/serve.out'" \
    || fail "control release 4 did not wake the loop asleep on its 100 s idle timer: #4 was not picked"
  kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null; return 0
}
# Real CLI + grouped fx_in checks for `control order` empty refusal (#1798), `control release` with no eligible items
# (#1349), and umbrella split-release restrictions (including archived split in archive/ended.jsonl and malformed split).
# Bugs caught: `control order` with no numbers cleared pins; `control release` of an unheld issue printed nothing on
# stderr; releasing an umbrella whose last split line filed issues (alone or in mixed args) cleared its hold or changed
# the record; kept split or CONVEYOR_RELEASEBY=closed failed to release; malformed split line was not refused with exit 1.
t_controlreleasesplit() {
  setup "[$(issue 5 2026-01-01),$(issue 6 2026-02-01),$(issue 7 2026-01-01),$(issue 8 2026-02-01),$(issue 9 2026-03-01)]"; C=$ST/control.json
  ctlset '.held = [6,7,8,9] | .order = [5,6]'
  spl() { jq -cn --argjson n "$1" --arg c "$2" --argjson s "$3" '{card: $c, issue: $n, step: "split", time: "2026-11-01T00:00:0\($n)Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: $s}'; }
  { spl 7 c1-7 '{"verdict":"split","filed":[],"cards":["c1-7-s1"]}'; spl 9 c1-9 '{"verdict":"split","filed":[103]}'
    spl 9 c2-9 '{"verdict":"kept"}'; } > "$ST/cards.jsonl"
  mkdir -p "$ST/archive" && spl 8 c1-8 '{"verdict":"split","filed":[101,102]}' > "$ST/archive/ended.jsonl" || fail "the ended list"
  local before err rc=0
  # Real CLI: release with no eligible items (#5), normal release (#6), mixed release with umbrella (#9 #8), empty order.
  before=$(cat "$C"); err=$(loop control release 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] && [ "$err" = 'conveyor: #5 is not held in this record, so nothing changed; foreman status says what holds it' ] \
    && [ "$(jq -c .held "$C")" = "$(jq -c .held <<<"$before")" ] || fail "CLI release 5 (not held) exited $rc: $err"
  err=$(loop control release 6 2>&1 >/dev/null) || fail "CLI release 6 failed: $err"
  [ -z "$err" ] && [ "$(jq -c .held "$C")" = '[7,8,9]' ] || fail "CLI release 6 stderr='$err' held=$(jq -c .held "$C")"
  before=$(cat "$C"); rc=0; err=$(loop control release 9 8 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$err" = "conveyor: #8 is the umbrella of the split of card c1-8: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed" ] \
    && [ "$(cat "$C")" = "$before" ] || fail "CLI mixed release 9 8 exited $rc or changed record: $err"
  rc=0; err=$(loop control order 2>&1) || rc=$?
  [ "$rc" != 0 ] && [ "$(jq -c .order "$C")" = '[5,6]' ] || fail "CLI control order (no numbers) exited $rc, order $(jq -c .order "$C"): $err"
  # Grouped fx_in batch for order replacement, single-umbrella refusal, kept/engine releases and malformed split refusal.
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in '. "$HERE/lib/testcardact.sh" || exit 3
    locked control order 7 >/dev/null && [ "$(jq -c .order "$CONTROL")" = "[7]" ] || { echo "fail: order 7"; exit 1; }
    before=$(cat "$CONTROL"); rc=0; err=$(locked control release 8 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 2 ] && [ "$err" = "conveyor: #8 is the umbrella of the split of card c1-8: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed" ] \
      && [ "$(cat "$CONTROL")" = "$before" ] || { echo "fail: release 8 ($rc): $err"; exit 1; }
    err=$(locked control release 9 2>&1 >/dev/null) || { echo "fail: release 9: $err"; exit 1; }
    [ -z "$err" ] || { echo "fail: release 9 printed stderr: $err"; exit 1; }
    CONVEYOR_RELEASEBY=closed locked control release 8 >/dev/null || { echo "fail: engine release 8"; exit 1; }
    [ "$(jq -c .held "$CONTROL")" = "[7]" ] || { echo "fail: held after 9 and engine 8: $(jq -c .held "$CONTROL")"; exit 1; }
    spl 7 c3-7 "{\"verdict\":\"split\",\"cards\":\"c3-7-s1\"}" >> "$STATE"
    before=$(cat "$CONTROL"); rc=0; err=$(locked control release 7 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 1 ] && [ "$err" = "conveyor: the split line of card c3-7 at 2026-11-01T00:00:07Z for #7 is not one this release reads (its split is not an object, or its filed or cards not a list); nothing changed" ] \
      && [ "$(cat "$CONTROL")" = "$before" ] && [ "$(jq -c .held "$CONTROL")" = "[7]" ] || { echo "fail: bad split release 7 ($rc): $err"; exit 1; }'
  [ "$RC" = 0 ] || fail "release/order split batch failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug: `control` with no action (the Foreman's read of the held list, foreman/flaky-fresh.sh, 10 s) waited for the lock
# that `control start held` holds while GitHub answers, so the read timed out and released #5 was said held. Here
# start's ask of the newest issue waits on a fifo, under the lock, until the read has ended.
t_controlreadlock() {
  setup "[$(issue 5 2026-01-01),$(issue 6 2026-02-01)]"
  fx_in 'locked control hold 5 6 >/dev/null && locked control release 5 >/dev/null'
  [ "$RC" = 0 ] || fail "hold 5 6, then release 5, was refused: $(cat "$T/$CASE/run.out")"
  mkfifo "$STUB/go"; echo ': > "$STUB/listing"; read -r _ < "$STUB/go"' > "$STUB/list-cmd"
  loop control start held > /dev/null 2>&1 & sp=$!
  wait_until '[ -e "$STUB/listing" ]' || fail "control start held did not ask GitHub for the newest issue"
  rc=0; c=$( ! zyg_ok || eval "$(zyg_stdb)"; CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout "$(loadlimit 10)" bash "$SRC/conveyor.sh" control 2>&1) || rc=$?
  timeout "$(loadlimit 10)" bash -c 'echo go > "$0"' "$STUB/go"; wait "$sp"; rm -f "$STUB/list-cmd"
  [ "$rc" = 0 ] && [ "$(jq -c .held <<<"$c")" = '[6]' ] || fail "control, read while control start held held the lock, exited $rc (124: it waited for the lock): $c"
}
# Bug (#3675): `control release` of a held issue whose prior card was shut left the shut card in cards.jsonl (or
# archive/ended.jsonl), so upnext/$takenk skipped the released issue instead of picking a new card. Verifies owner
# release (and CONVEYOR_UNLABELED=1) moves all-shut cards to retried.jsonl while keeping stdout to the single saved line,
# and leaves blocked, landed, already-fixed, open, mixed (shut + blocked), unheld and engine-released cards intact.
t_controlreleaseshut() {
  local is=() i out err
  for i in 4 5 6 7 8 9 10 11 12; do is+=("$(issue "$i" "2026-01-0$((i < 10 ? i : 9))")"); done
  setup "[$(IFS=,; echo "${is[*]}")]"
  ctlset '.held = [4,5,6,7,8,9,11,12]'
  ln_() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg r "${4:-}" '{card: $c, issue: $n, step: $s, time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: $r}'; }
  { ln_ c1-4 4 picked; ln_ c1-4 4 blocked "stopped"; ln_ c1-4 4 closed "shut by the owner"
    ln_ c1-6 6 picked; ln_ c1-6 6 blocked "review failed"
    ln_ c1-7 7 picked; ln_ c1-7 7 landed
    ln_ c1-8 8 picked; ln_ c1-8 8 closed "already fixed on main"
    ln_ c1-9 9 picked
    ln_ c1-10 10 picked; ln_ c1-10 10 closed "shut by the owner"
    ln_ c1-11 11 picked; ln_ c1-11 11 closed "shut by the owner"
    ln_ c1-12 12 picked; ln_ c1-12 12 closed "shut by the owner"
    ln_ c2-12 12 picked; ln_ c2-12 12 blocked "second card still blocked"; } > "$ST/cards.jsonl"
  mkdir -p "$ST/archive" && { ln_ c1-5 5 picked; ln_ c1-5 5 closed "the issue was closed by hand while the card was blocked"; } > "$ST/archive/ended.jsonl" || fail "ended list"
  # Before release, neither held shut issue is pickable.
  [ "$(loopstdb pick --dry --issues "$STUB/issues.json" --state "$ST")" = '' ] || fail "pick --dry should pick nothing before release"
  # Owner release of held live-shut #4 and archived-shut #5: stdout is the saved line alone; both move to retried.jsonl.
  out=$(loop control release 4 5 2>"$STUB/rel.err") || fail "control release 4 5 failed: $(cat "$STUB/rel.err")"
  err=$(cat "$STUB/rel.err")
  [ "$out" = 'conveyor: control release 4 5: saved' ] || fail "stdout changed on shut release: $out"
  [[ $err == *"issue #4 can be picked again"* && $err == *"issue #5 can be picked again"* ]] || fail "retry message not on stderr: $err"
  [ "$(jq -rs '[.[] | select(.issue == 4 or .issue == 5)] | length' "$ST/cards.jsonl" "$ST/archive/ended.jsonl")" = 0 ] \
    || fail "shut lines of #4/#5 stayed in cards.jsonl or ended.jsonl"
  [ "$(jq -cs '[.[] | select(.step == "closed") | .issue] | sort' "$ST/retried.jsonl")" = '[4,5]' ] \
    || fail "retried.jsonl did not receive shut cards of #4 and #5: $(cat "$ST/retried.jsonl")"
  [ "$(loopstdb pick --dry --issues "$STUB/issues.json" --state "$ST")" = 4 ] \
    || fail "pick --dry did not pick #4 after releasing its shut card: $(loopstdb pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1)"
  # Blocked (#6), landed (#7), already-fixed (#8), open (#9) and mixed shut+blocked (#12) stay intact.
  out=$(loop control release 6 7 8 9 12 2>"$STUB/rel2.err") || fail "control release 6 7 8 9 12 failed: $(cat "$STUB/rel2.err")"
  [ "$out" = 'conveyor: control release 6 7 8 9 12: saved' ] && [ -z "$(cat "$STUB/rel2.err")" ] \
    || fail "non-shut release stdout='$out' stderr='$(cat "$STUB/rel2.err")'"
  [ "$(jq -rs '[.[] | select(.issue | IN(6,7,8,9,12))] | length' "$ST/retried.jsonl")" = 0 ] \
    || fail "non-shut cards were moved to retried.jsonl: $(cat "$ST/retried.jsonl")"
  [ "$(jq -cs '[.[] | select(.issue | IN(6,7,8,9,12)) | .issue] | unique' "$ST/cards.jsonl")" = '[6,7,8,9,12]' ] \
    || fail "non-shut cards were removed from cards.jsonl"
  # Unheld #10 and engine-released #11 stay in cards.jsonl; CONVEYOR_UNLABELED=1 on #10 gives it back.
  out=$(loop control release 10 2>"$STUB/rel3.err") || fail "control release 10 failed"
  [[ $(cat "$STUB/rel3.err") == *"#10 is not held"* ]] && [ "$(jq -rs '[.[] | select(.issue == 10)] | length' "$ST/retried.jsonl")" = 0 ] \
    || fail "unheld #10 moved to retried.jsonl or missed warning"
  out=$(CONVEYOR_RELEASEBY=engine loop control release 11 2>"$STUB/rel4.err") || fail "engine release 11 failed"
  [ "$(jq -rs '[.[] | select(.issue == 11)] | length' "$ST/retried.jsonl")" = 0 ] && [ "$(jq -rs '[.[] | select(.issue == 11)] | length' "$ST/cards.jsonl")" = 2 ] \
    || fail "CONVEYOR_RELEASEBY=engine moved #11 shut card"
  out=$(CONVEYOR_UNLABELED=1 loop control release 10 2>"$STUB/rel5.err") || fail "CONVEYOR_UNLABELED=1 release 10 failed: $(cat "$STUB/rel5.err")"
  [ "$out" = 'conveyor: control release 10: saved' ] && [ "$(jq -rs '[.[] | select(.issue == 10 and .step == "closed")] | length' "$ST/retried.jsonl")" = 1 ] \
    && [ "$(jq -rs '[.[] | select(.issue == 10)] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "CONVEYOR_UNLABELED=1 did not give back #10 shut card"
  unset -f ln_
}
# Bug it catches: control refuses Claude 5.6 seats when the pack has no models setting.
t_controlclaude56() {
  setup "[$(issue 5 2026-01-01 P2)]"
  local c=$ST/control.json
  tune 'del(.models)'
  loop control model claude claude-opus-5-6 high >/dev/null && loop control reviewer claude claude-sonnet-5-6 medium >/dev/null \
    && loop control card 5 builder claude-opus-5-6 high >/dev/null && loop control card 5 reviewer claude-sonnet-5-6 medium >/dev/null \
    && loop control card 5 judge claude-sonnet-5-6 >/dev/null || fail "control refused Claude 5.6 seat: $(cat "$c" 2>&1)"
  [ "$(jq -c '[.model.model,.reviewer.model,.cards["5"].builder.model,.cards["5"].reviewer.model,.cards["5"].judge.model]' "$c")" = '["claude-opus-5-6","claude-sonnet-5-6","claude-opus-5-6","claude-sonnet-5-6","claude-sonnet-5-6"]' ] \
    || fail "control stored wrong Claude 5.6 seats: $(cat "$c")"
  tune --slurpfile repo "$SRC/../.conveyor/project.json" '.models = ($repo[0].models // {})'
  loop control card 5 builder claude-opus-5-6 high >/dev/null && loop control card 5 reviewer claude-sonnet-5-6 medium >/dev/null \
    && loop control card 5 judge claude-opus-5-6 medium >/dev/null || fail "repo project.json refused Claude 5.6 seat: $(cat "$c" 2>&1)"
  [ "$(jq -c '[.cards["5"].builder.model,.cards["5"].reviewer.model,.cards["5"].judge.model]' "$c")" = '["claude-opus-5-6","claude-sonnet-5-6","claude-opus-5-6"]' ] \
    || fail "repo project.json stored wrong seats: $(cat "$c")"
}
