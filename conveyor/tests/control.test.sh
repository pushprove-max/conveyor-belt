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
# Bugs: a control action changes the record when it should not (a bad argument, a seat with no CLI, a model a
# CLI would read as an option, an effort the CLI does not take), or does not change it; a record with no file, or one that names no
# cap, seat or effort, or a default, is not the seed; a paused, stopped or guarded loop picks; a
# guard with no reading pauses, or health does not say the reading is missing; a held or excluded issue is picked;
# the order list is not picked first; the cap in force is not the record's; a model change reaches a session already
# running, or not the next one; a seat the record names no model for is said to have one; a step's line does not name its
# model, or is priced at another one; stop blocks its card, or leaves its worktree or its issue out of the queue;
# the snapshot leaves out the record, the queue, the held and skipped issues, the forecast or the models in force.
# One case for each part (t_control, t_controlpick, t_controlread, t_controlmodel, t_controlstop), so they run side by
# side; each starts from the seeded record (setup) with the pack's models and limit reading below. A case checks the
# record and the pick by direct calls (fx_in); only the facts no direct call shows run a real loop.
controlsetup() { # <issues json>
  setup "$1"
  S=$ST; C=$S/control.json; for i in $(seq 12); do echo "$GO" > "$STUB/review.$i"; done
  tune '.models.allowed = {claude: ["m", "m2"], codex: ["x", "x2"], "claude-reviewer": []} | .tunables.limitTtl = 0'
  export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  ctl() { loop control "$@" 2>&1; }
  picks() { st 'select(.step == "picked") | .issue' | tr '\n' ' '; }
}
t_control() {
  controlsetup "$(jq -cs . <(issue 5 2026-01-01 P2) <(issue 6 2026-02-01 P1 area:billing) <(issue 8 2026-03-01 P2) <(issue 9 2026-04-01 P0))"
  # The actions. No file: the record the engine reads (ctlread) is the defaults, the plugin project's own settings
  # (#593; bug: a new project started on one card at once, no guard, no judge and no seat set, or pushed every landing
  # with nobody asked: push is off). Each seat names a
  # model this pack does not list, so it runs on the seed: the first model the pack allows it, at medium. A pack
  # allowing only Sonnet and Astra builds on them with no control command. A record with no seat or effort has the
  # seed's. Bugs (issue 1894): a word other than on or off set the rule Docs sweeps or Harm batches, or the refusal did
  # not name it; a record written before the rule existed read as on, so the loop filed cards nobody turned on.
  # Each read is a line `<name>: <what it read>` of the engine shell below, and must be the line want names.
  local w
  # shellcheck disable=SC2034 # q is read in fx_in's shell
  local -A q=([none]='[.mode, .cap, .guard, .held, .order, .model, .reviewer, .judge, .judgeOn, .judgeAlways, .rules, .depGuard, .start]'
    [seed]='[.models, .efforts, .builderCap, (.homes | [.["control.cap"].value, (.["control.model"] | [.value.model, .home])])]'
    [sonnet]='.models.allowed = {claude: ["claude-sonnet-5-5"], codex: ["gpt-6-astra"], "claude-reviewer": []}'
    [homes]='.homes | [.["tunables.poll"], .["tunables.limitTtl"], .["models.allowed"].home, .["rulings.log"].home, .["checks"].home, .["control.cap"], (.["control.model"] | [.value.model, .home])]'
    [schema]='.homes | [.["tunables.poll"], .["checks"], .["rulings.log"]]')
  local want=('no record does not read as the plugin project'\''s settings, or the read wrote it' 'none: ["run",6,98,[],[],{"model":"claude-opus-5-5","effort":"medium"},{"model":"gpt-6.1-sol","effort":"medium"},{"model":"claude-opus-5-5","effort":"medium"},true,[],{"P0":true,"P1":true,"P2":true,"P3":true,"followups":true,"push":false,"visible":false,"split":"on","pick":"off","lint":true,"testissues":true,"foremanissues":true,"followupissues":true,"releaseissues":true,"splitissues":true,"healsdays":30,"batchsize":10,"followupdepth":3,"blockrun":3,"cardusd":10,"issueusd":25,"dayusd":0,"failfast":true,"teststeponly":false,"testskip":false,"teststep":"on","pushbatch":false,"pushbatchwhen":2,"pushbatchtests":"linked","flakyheld":false,"docsweeps":false,"harmbatch":false,"healbatch":false,"nightly":false,"p2followups":"queue","mutwhen":"off","mutmin":70,"serena":[],"never":[]},true,"queue"] kept'
    'no record does not have the seed'\''s seats and the defaults'\'' cap, or health does not name the seed as the seat'\''s home' 'seed: [{"claude":"m","codex":"x"},{"claude":"medium","codex":"medium"},6,[6,["m","seed"]]]'
    'the seed is not the pack'\''s first allowed model' 'sonnet: {"claude":"claude-sonnet-5-5","codex":"gpt-6-astra"}'
    'a record with no seat or effort does not have the seed'\''s' 'cap3: [{"claude":"m","codex":"x2"},{"claude":"medium","codex":"medium"},3]'
    'the record {"rules": {"P1": false}}, with no docsweeps, harmbatch or healbatch, does not read as all false' 'p1: [false,false,false,false]')
  # The reads, the refusals and the valid actions one after another: each a direct call of control() (lib/control.sh),
  # an action under the lock as `loop control` makes it, or of health(), all in one engine shell (fx_in), as a CLI start
  # for each costs more than the check. A seat is a CLI and a model: a model alone, a CLI that is none of the three, a model a CLI would read as an option,
  # or an effort its CLI does not take is refused. Bug (the rule Mutation checks): a mutwhen other than off, test, build
  # or both, or a mutmin that is not a whole number from 1 to 100, was set; or build or both was refused.
  local bad=('cap 101' 'cap 0' 'cap 08' 'guard 101' 'hold' 'hold x' 'unpin' 'unpin x' 'rules P4=off' 'rules P1=maybe' 'rules push=maybe' 'rules visible=maybe' 'rules lint=maybe' 'rules wholeSuite=on' 'rules split=maybe' 'rules visible=shadow' 'rules pushbatchwhen=0' 'rules pushbatchwhen=101' 'rules pushbatchwhen=24:00' 'rules pushbatchwhen=2:30' 'rules pushbatchtests=whole' 'rules blockrun=101' 'rules blockrun=-1' 'rules blockrun=03' 'rules mutwhen=all' 'rules mutwhen=Build' 'rules mutwhen=on' 'rules mutwhen=' 'rules mutmin=0' 'rules mutmin=101' 'rules mutmin=07' 'rules mutmin=70.5' 'rules mutmin=off' 'rules cardusd=-1' 'rules cardusd=0' 'rules cardusd=1.5' 'rules cardusd=' 'rules issueusd=100001' 'pause now' 'frob' 'model claude m bogus' 'model m' 'model nosuch m' 'reviewer m' 'model claude --help' 'reviewer codex x max' 'model default high')
  # Each action ('' reads the record), a jq filter of the record read after it and what that must be, in order: a clear (a
  # default clears the setting, so the seed is in force again), then the changes, each on the record the one before left.
  local clear=('cap 9' .cap 9 'cap off' .cap null 'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' 'model default' .model null 'reviewer codex x2 low' .reviewer '{"model":"x2","effort":"low","cli":"codex"}' 'reviewer default' .reviewer null)
  local mut=('cap 9' .cap 9 'cap 100' .cap 100 '' .cap 100 'cap 1' .cap 1 'guard 50' .guard 50 'hold 8 6' .held '[6,8]' 'release 6' .held '[8]' 'order 9 5 9' .order '[9,5]' 'order 9 5 8' .order '[9,5,8]' 'unpin 5 6' .order '[9,8]' 'order 9 5' .order '[9,5]'
    'rules P1=off area:billing=off followups=off' .rules '{"P0":true,"P1":false,"P2":true,"P3":true,"followups":false,"push":false,"visible":false,"split":"on","pick":"off","lint":true,"testissues":true,"foremanissues":true,"followupissues":true,"releaseissues":true,"splitissues":true,"healsdays":30,"batchsize":10,"followupdepth":3,"blockrun":3,"cardusd":10,"issueusd":25,"dayusd":0,"failfast":true,"teststeponly":false,"testskip":false,"teststep":"on","pushbatch":false,"pushbatchwhen":2,"pushbatchtests":"linked","flakyheld":false,"docsweeps":false,"harmbatch":false,"healbatch":false,"nightly":false,"p2followups":"queue","mutwhen":"off","mutmin":70,"serena":[],"never":["area:billing"]}'
    'rules area:billing=on followups=on' '[.rules.never, .rules.followups]' '[[],true]' 'rules pushbatchwhen=02:30 pushbatchtests=all' '[.rules.pushbatchwhen, .rules.pushbatchtests]' '["02:30","all"]' 'rules pushbatchwhen=5' .rules.pushbatchwhen 5 'rules blockrun=0' .rules.blockrun 0 'rules blockrun=100' .rules.blockrun 100
    'rules mutwhen=test mutmin=1' '[.rules.mutwhen, .rules.mutmin]' '["test",1]' 'rules mutmin=100' .rules.mutmin 100 'rules mutwhen=off' '[.rules.mutwhen, .rules.mutmin]' '["off",100]' 'rules mutwhen=build' .rules.mutwhen '"build"' 'rules mutwhen=both' .rules.mutwhen '"both"'
    'rules cardusd=5 issueusd=off' '[.rules.cardusd, .rules.issueusd]' '[5,0]' 'rules cardusd=100000 issueusd=1' '[.rules.cardusd, .rules.issueusd]' '[100000,1]' 'rules push=on' '[.rules.push, .rules.never]' '[true,[]]' '' .rules.push true 'rules push=off' .rules.push false
    'rules foremanissues=off followupissues=off releaseissues=off splitissues=off' '[.rules.foremanissues, .rules.followupissues, .rules.releaseissues, .rules.splitissues, .rules.never]' '[false,false,false,false,[]]' 'rules foremanissues=on splitissues=on' '[.rules.foremanissues, .rules.followupissues, .rules.releaseissues, .rules.splitissues]' '[true,false,false,true]'
    'flakyheld on' '[.rules.flakyheld, .rules.never]' '[true,[]]' 'flakyheld off' .rules.flakyheld false 'rules flakyheld=on' .rules.flakyheld true 'rules flakyheld=off' .rules.flakyheld false
    'rules docsweeps=on' '[.rules.docsweeps, .rules.never]' '[true,[]]' 'rules docsweeps=off' .rules.docsweeps false 'rules harmbatch=on' '[.rules.harmbatch, .rules.never]' '[true,[]]' 'rules harmbatch=off' .rules.harmbatch false 'rules healbatch=on' '[.rules.healbatch, .rules.never]' '[true,[]]' 'rules healbatch=off' .rules.healbatch false 'rules lint=off' '[.rules.lint, .rules.never]' '[false,[]]' 'rules lint=on' .rules.lint true
    'rules visible=off' '[.rules.visible, .rules.never]' '[false,[]]' '' .rules.visible false 'rules visible=on' .rules.visible true 'rules split=on' '[.rules.split, .rules.never]' '["on",[]]' '' .rules.split '"on"' 'rules split=off' .rules.split '"off"' 'rules split=shadow' .rules.split '"shadow"'
    'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' 'reviewer codex x2 low' .reviewer '{"model":"x2","effort":"low","cli":"codex"}' 'reviewer codex x2 medium' .reviewer '{"model":"x2","effort":"medium","cli":"codex"}' 'model claude m' .model '{"model":"m","effort":null,"cli":"claude"}'
    'model claude m2' .model '{"model":"m2","effort":null,"cli":"claude"}' 'model claude m2 high' .model '{"model":"m2","effort":"high","cli":"claude"}' pause .mode '"pause"' stop .mode '"stop"' resume .mode '"run"')
  # Each line it prints names the action that did not do as asked; its last line, the count of actions run, says the batch ran whole.
  # fx_in's shell has the case's arrays (a subshell, or zyg_fx's declare -p). An empty action is a read, with no lock, as the CLI reads.
  fx_in 'n=0; h() { whole && health | jq -c "$1"; }
    rm "$CONTROL" || exit 8; echo "none: $(control | jq -c "${q[none]}") $([ -e "$CONTROL" ] && echo written || echo kept)"
    echo "seed: $(h "${q[seed]}")"; echo "sonnet: $(tuned "${q[sonnet]}" h .models)"
    echo "{\"cap\":3,\"model\":null,\"reviewer\":{\"model\":\"x2\"}}" > "$CONTROL"; echo "cap3: $(h "[.models, .efforts, .builderCap]")"
    echo "{\"rules\": {\"P1\": false}}" > "$CONTROL"; echo "p1: $(control | jq -c "[.rules.docsweeps, .rules.harmbatch, .rules.healbatch, .rules.P1]")"; rm "$CONTROL"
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
  loop control rules healbatch=on batchsize=5 >/dev/null && loop preset save "Heal" > "$T/$CASE/save" 2>&1 && loop control rules healbatch=off >/dev/null && [ "$(jq -c .rules.healbatch "$C")" = false ] \
    && [ "$(loop preset list | jq -c '[.presets[] | select(.id == "heal") | .set.rules | [.healbatch, .batchsize]]')" = '[[true,5]]' ] || fail "healbatch=off did not store false, or preset save dropped healbatch or batchsize: $(cat "$C" "$T/$CASE/save")"
  # The Board's model settings: each in force, where it comes from, and the choices the pack allows.
  settings() { loop snapshot --fresh | jq -c '.modelSettings | [(.builder, .reviewer) | [.model, .effort, .modelFrom, .effortFrom, .choices, (.efforts | length)]]'; }
  [ "$(settings)" = '[["m2","high","control","control",["m","m2"],5],["x2","medium","control","control",["x","x2"],5]]' ] || fail "snapshot model settings set by the record: $(settings)"
  # Health: the models in force, each value in force and its home (plan section 6), a schema default as the home of a
  # pack field left out; a seat the record names no model for, or one the pack no longer allows, has the seed's.
  fx_in 'h() { whole && health | jq -c "$1"; }
    echo "force: $(h "[.models, .efforts, .builderCap]")"; echo "homes: $(h "${q[homes]}")"; echo "schema: $(tuned "del(.tunables.poll) | del(.checks) | del(.rulings)" h "${q[schema]}")"
    jq -c ".model = {model: \"gone\", effort: \"high\"}" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 3; echo "gone: $(h "[.models.claude, .efforts.claude]")"
    jq -c ".model = null" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 3; echo "nomodel: $(h "[.models, .efforts]")"'
  want=('health does not name the models in force' 'force: [{"claude":"m2","codex":"x2"},{"claude":"high","codex":"medium"},5]'
    'health does not name each value'\''s home' 'homes: [{"value":30,"home":"pack"},{"value":0,"home":"pack"},"pack","pack","pack",{"value":5,"home":"control record"},["m2","control record"]]'
    'health does not name a schema default as the home' 'schema: [{"value":30,"home":"schema default"},{"value":[],"home":"schema default"},{"value":null,"home":"none"}]'
    'a model the pack no longer allows is said to be in force' 'gone: ["m","medium"]' 'a seat with no model does not have the seed'\''s' 'nomodel: [{"claude":"m","codex":"x2"},{"claude":"medium","codex":"medium"}]')
  [ "$RC" = 0 ] || fail "the health reads did not run whole (exit $RC): $(cat "$T/$CASE/run.out")"; wants
  [ "$(settings)" = '[["m","medium","seed","seed",["m","m2"],5],["x2","medium","control","control",["x","x2"],5]]' ] || fail "snapshot model settings with no builder model: $(settings)"
  # A record that does not read: nothing is picked, and health says so. A real run, as only a run shows its own exit.
  echo '{"mode":"sideways"}' > "$C"; loop run >/dev/null 2>&1 && fail "a run went on over a control record that does not read" # loop: the run's exit over the record
  [ -z "$(picks)" ] && [ "$(loop health | jq -r .state)" = "control record unreadable" ] || fail "an unreadable record: $(picks) $(loop health)"
}
# An outage dropped the hold before reset. Keeping it must not put stale usage on a closing line.
t_guardoutage() {
  local reset want state pick h snap
  controlsetup "$(issue 5 2026-01-01 P2 | jq -s .)"
  ctl guard 50 >/dev/null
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
  controlsetup "$(jq -cs . <(issue 5 2026-01-01 P2) <(issue 6 2026-02-01 P1 area:billing) <(issue 8 2026-03-01 P2) <(issue 9 2026-04-01 P0))"
  # The pick is the loop's own (drypick(), as `pick --dry`) on the case's records, in one engine shell (fx_in): no card
  # is built. Paused: nothing picked, and health says so. Then held #8, P1 off (#6) and #5 ordered first.
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'locked control pause >/dev/null || exit 3; echo "paused: [$(drypick "$STUB/issues.json" "${CONTROL%/*}")] $(whole && health | jq -r .state)"
    for a in resume "hold 8" "rules P1=off" "order 5"; do locked control $a >/dev/null || exit 4; done'
  [ "$RC" = 0 ] && grep -qx 'paused: \[\] paused' "$T/$CASE/run.out" || fail "a paused loop picked, or health did not say paused (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[(.queue.order | map(.issue)), (.queue.holding | map(del(.since))), .queue.skipped, .control.held, (.queue.next | map(.issue))]' <<<"$out")" \
    = '[[5,9],[{"issue":8,"title":"title 8","priority":"P2","followup":false,"retried":false,"created":"2026-03-01","cardKind":"issue","waitsFor":[],"by":{"login":"o","role":"you","pastContributor":false}}],[{"issue":6,"title":"title 6","rule":"P1","by":{"login":"o","role":"you","pastContributor":false}}],[8],[5,9]]' ] || fail "snapshot queue and record: $(jq -c '[.queue, .control]' <<<"$out")"
  # Held by you and skipped by a rule are both in Held, each with its reason; the four counts add up.
  [ "$(jq -c '.open | [.split, (.held | map([.issue, (.reasons | map(.rule // .kind) | join(","))]))]' <<<"$out")" = '[{"queued":2,"you":1,"labelOrRule":1,"landed":0,"landedOpen":0,"belt":0},[[6,"P1"],[8,"you"]]]' ] \
    || fail "the held issues and their reasons: $(jq -c .open <<<"$out")"
  [ "$(jq -c '[.forecast.cards, .forecast.usd, .forecast.pausesAt, .health.models]' <<<"$out")" = '[2,null,null,{"claude":"m","codex":"x"}]' ] \
    || fail "forecast with nothing landed, or the models in force: $(jq -c '[.forecast, .health.models]' <<<"$out")"
  # The guard: a reading at or over it pauses; one under it does not; no reading pauses nothing and health says so.
  # One real loop run, as only a run shows the guard's "paused by guard" message (the line a paused loop's run prints
  # too) and exit, and the reading it asks for and records, which health reads. It picks nothing and builds no card.
  ctl order 9 >/dev/null; ctl guard 50 >/dev/null
  echo '{"seven_day":{"utilization":50}}' > "$STUB/limit"
  out=$(loop run 2>&1); [ -z "$(picks)" ] && grep -q 'the loop is paused by guard' <<<"$out" || fail "a reading at the guard did not pause the loop: $(picks) $out" # loop: the run's own guard message and recorded reading
  [ "$(loop health | jq -c '[.state, .guard.at, .guard.reading, .guard.missing, .guard.state]')" = '["paused by guard",50,50,false,"fresh"]' ] || fail "health under the guard: $(loop health)"
  rm "$S/limit.jsonl"; rm "$STUB/limit"
  # No reading: running, and health says it is missing. A reading of 49, asked for as the loop asks (guardread): the
  # picks in order, each pick's issue then given a picked line as the loop writes it: #9 (ordered first), #5, then
  # none (#8 held, #6 P1 off). Then P1 on and billing never built: still none, #6 is P1 and billing.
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
  ctl rules area:billing=on >/dev/null; ctl release 8 >/dev/null
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$S")" = 6 ] || fail "#6 is not picked with billing on again: $(loop pick --dry --issues "$STUB/issues.json" --state "$S" 2>&1)"
  # The reading at the guard again: the guard pauses at #6, the queue's first, with #8 after it. #9 and #5 are on the
  # belt, and the stub's model m has no price: no dollars.
  echo '{"seven_day":{"utilization":50}}' > "$STUB/limit"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '[.forecast.pausesAt, .forecast.cards, .forecast.usd]' <<<"$out")" = '[6,2,null]' ] || fail "the forecast under the guard: $(jq -c .forecast <<<"$out")"
}
# `control order` sets the whole pinned list. Bug it catches (#1798): `control order` with no numbers, run to read the
# list, set it to [] with no word, so every pinned issue lost its place; it is refused as release and unpin are.
t_controlorderempty() {
  controlsetup "$(jq -cs . <(issue 5 2026-01-01 P2))"
  ctl order 5 6 >/dev/null
  local out rc; out=$(ctl order); rc=$?
  [ "$rc" != 0 ] && [ "$(jq -c .order "$C")" = '[5,6]' ] || fail "control order (no numbers), with order [5,6]: exit $rc, order $(jq -c .order "$C"), said: $out"
  [ "$(ctlrec order 7 | jq -c .order)" = '[7]' ] && [ "$(jq -c .order "$C")" = '[7]' ] || fail "control order 7, with order [5,6], did not set the order to [7]: $(jq -c .order "$C")"
}
# The record is read at every use, but checked only when its text is not the one last checked (ctlread), and the cap in
# force is the record's. Bugs: it is checked again at every use, one jq run each, though it has not changed (about 37 in
# one card's run); or the check of the old text is kept after the record changed, so the loop goes on picking once it is
# paused; or the record's cap 1 is not the one in force, so two cards run at once. One real run shows each: only the
# loop's own turns read the record and the cap, and only a card in flight holds a slot.
t_controlread() {
  controlsetup "$(jq -cs . <(issue 5 2026-01-01 P2) <(issue 6 2026-01-02 P2))"
  ctl cap 1 >/dev/null
  # jq, counting the loop's turns (the cap in force, read once a turn: run()).
  printf '#!/usr/bin/env bash\ncase "$*" in *".cap // \\$d end"*) echo >> "$STUB/turns" ;; esac\nexec %q "$@"\n' \
    "$(type -P jq)" > "$STUB/jq" && chmod +x "$STUB/jq"
  : > "$STUB/turns"
  # #5's build lasts a whole turn of the loop (two of its waits begun, lib.sh), the turn in which a loop that did not
  # keep the cap would pick #6; then it pauses the loop: the turn after it reads the changed record and picks nothing.
  watchturns
  echo 'k=$(wc -l < "$TURNS"); while [ -d "$STUB" ] && [ "$(wc -l < "$TURNS")" -lt $((k + 2)) ]; do sleep 0.1; done; echo two >> a.txt
    jq -c ".mode = \"pause\"" "'"$C"'" > "$STUB/c.new" && mv "$STUB/c.new" "'"$C"'"' > "$STUB/build"
  tuned '.tunables.poll = 1' loop run >/dev/null 2>&1 # loop: the record and the cap read at each of its turns
  t=$(wc -l < "$STUB/turns"); rm "$STUB/jq"
  [ "$(st 'select(.issue == 6 or (.issue == 5 and .step == "landed")) | "\(.issue) \(.step)"' | sed -n 1p)" = "5 landed" ] \
    || fail "cap 1 let #6 start before #5 landed, or #5 did not land: $(st 'select(.step | IN("picked", "landed")) | "\(.issue) \(.step)"' | tr '\n' ,)"
  [ "$(picks)" = "5 " ] || fail "the loop picked after a card paused it: $(picks)"
  [ "$t" -ge 4 ] || fail "the loop ran $t turns, not 4 or more"
}
# The model: changed while the build runs, the build keeps its model (the seed's, m at medium) and the next session
# (the fix) and the next review take the new ones; the step lines name each, and each is priced at its own model.
# The seats in force, the host's CLIs and whether each seat can start (seat, hostclis, seatready) are worked out once
# for the texts they are read from, in the loop's shell at each turn, and kept for the turn's subshells and the cards
# it starts. Bugs: each ask works them out again, one to three jq runs each; or what was kept is used after the
# record changed, so the fix or the review runs on the seat set before. One real run shows each: only a card's
# sessions started by the loop read the seats in force at their start.
t_controlmodel() {
  controlsetup "[$(issue 30 2026-07-01 P0)]"; printf '%s\n' "$NOGO" > "$STUB/review.1"
  # jq, counting the seats worked out (the runs given seatnow's definition), the host's reports read (the runs that
  # take a CLI's models from CLIS's clis), the seats' start checks (missing) and the loop's turns (the cap in force).
  printf '#!/usr/bin/env bash\ncase "$*" in *"def seatnow("*) echo >> "$STUB/seats" ;; *"\\$o.clis["*) echo >> "$STUB/hosts" ;; *"missing(\\$h) // empty"*) echo >> "$STUB/ready" ;; *".cap // \\$d end"*) echo >> "$STUB/turns" ;; esac\nexec %q "$@"\n' \
    "$(type -P jq)" > "$STUB/jq" && chmod +x "$STUB/jq"
  : > "$STUB/seats"; : > "$STUB/hosts"; : > "$STUB/ready"; : > "$STUB/turns"
  # The build sets the builder and the reviewer in the record, as `control model` and `control reviewer` write them.
  echo 'jq -c ".model = {model: \"m2\", effort: \"high\", cli: \"claude\"} | .reviewer = {model: \"x2\", effort: \"low\", cli: \"codex\"}" "'"$C"'" > "$STUB/c.new" && mv "$STUB/c.new" "'"$C"'"
    echo two >> a.txt' > "$STUB/build"
  : > "$STUB/sessions"; loop run 1 >/dev/null 2>&1 # loop: a session started by the loop reads the seats in force
  s=$(wc -l < "$STUB/seats") h=$(wc -l < "$STUB/hosts") r=$(wc -l < "$STUB/ready") t=$(wc -l < "$STUB/turns"); rm "$STUB/jq"
  [ "$(cut -d' ' -f1-5 "$STUB/sessions" | tr '\n' ,)" = "-p --model m --effort medium,-p --model m2 --effort high," ] || fail "sessions ran on: $(cat "$STUB/sessions")"
  [ "$(st 'select(.issue == 30 and (.step | IN("build", "review", "fix"))) | "\(.step) \(.model) \(.effort)"' | tr '\n' ,)" = "build m medium,review x2 low,fix m2 high,review x2 low," ] \
    || fail "the step lines do not name the model that ran them: $(st 'select(.issue == 30) | [.step, .result, .model, .effort, .reason[0:80]] | tostring' | tr "\n" " ")"
  # Each once per text, in the loop's shell and in the card's sessions that read the changed record: 3 host reports and
  # 7 start checks here, where working them out at each ask is 66 and 20 (the seats come from seatpy now: 0 jq runs).
  [ "$t" -ge 2 ] && [ "$s" -le 10 ] && [ "$h" -le 10 ] && [ "$r" -le 10 ] \
    || fail "the seats or the host's CLIs were worked out again at each ask: $s seats, $h host reports and $r start checks in $t turns"
  loop check || fail "the record check refuses a line naming its model"
  priced=$(echo '{"cards":[{"models":{"claude":"claude-fable-5-2","codex":"gpt-6.1-sol"},"steps":[{"step":"build","model":"claude-opus-5-5","usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0}},{"step":"fix","usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0}}]}]}' \
    | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cards | jq -c '.cards[0] | [(.steps | map(.usd | numbers |= round)), .usd, .steps[1].unpriced]')
  # A step whose line names no model is unpriced and says so, never priced at the models in force now.
  [ "$priced" = '[[4,null],null,"no model recorded"]' ] || fail "a step is not priced at the model its line names: $priced"
}
t_controlstop() {
  # stop: the card in progress ends, its lines go to the retried file, no blocked line, no worktree; resume picks it again.
  controlsetup "[$(issue 40 2026-08-01 P0)]"
  # The build has answered once when it is stopped: what it used so far stays in the records, as a build line
  # whose result is stopped, priced at the model it ran on (the seed's, m).
  printf '%s\n' 'echo "{\"type\":\"assistant\",\"message\":{\"id\":\"s1\",\"usage\":{\"input_tokens\":700,\"output_tokens\":5}}}"' \
    'sleep 60 & echo $! > "$STUB/sleeper"; : > "$STUB/building"; wait' > "$STUB/build"; rm -f "$STUB/building" # sleep: the build's child, there to be stopped with it
  tune '.tunables.idle = 1 | .tunables.poll = 1'
  # serve ends at its own time limit: each wait below is for what it does, until that is there or serve has ended.
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    exec timeout "$(loadlimit 120)" bash "$SRC/conveyor.sh" serve > "$STUB/serve.out" 2>&1 ) & pid=$!; trap 'kill $pid 2>/dev/null' EXIT # loop: the stop goes to a running service
  until [ -e "$STUB/building" ] || ! kill -0 $pid 2>/dev/null; do sleep 0.1; done; [ -e "$STUB/building" ] || fail "serve did not start #40: $(cat "$STUB/serve.out")"
  card=$(st 'select(.issue == 40 and .step == "picked") | .card'); ctl stop >/dev/null
  until [ -z "$(st 'select(.issue == 40) | .card')" ] || ! kill -0 $pid 2>/dev/null; do sleep 0.1; done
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
  rm -f "$STUB/building"; ctl resume >/dev/null
  wait_until "[ -e '$STUB/building' ] || ! kill -0 $pid" "cat '$STUB/serve.out'"; [ -e "$STUB/building" ] || fail "resume did not pick the stopped issue again: $(cat "$STUB/serve.out")"
  ctl stop >/dev/null; wait_until "[ -z \"\$(st 'select(.issue == 40) | .card')\" ] || ! kill -0 $pid" || fail "the second stop did not end #40's card"
  kill $pid; wait $pid 2>/dev/null; :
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
  loop gh-write issue close 41 --comment "Closed from the Board's Needs you list." >/dev/null && { loop shut 41 --closed >/dev/null 2>&1 || [ $? = 4 ]; } || fail "the Board's close of #41, which has no card, exited non-zero"
  [ "$(cat "$STUB/closed")" = 41 ] && [ "$(cat "$STUB/close-comments")" = "--comment Closed from the Board's Needs you list." ] \
    || fail "#41 was not closed with the Board's comment: $(cat "$STUB/closed" "$STUB/close-comments" 2>&1)"
  [ "$(cat "$ST/cards.jsonl")" = "$before" ] || fail "the close of #41 changed the card records, though #41 has no card"
  # GitHub lists it closed now: it leaves Needs you, though the control record still holds it.
  echo '[]' > "$STUB/issues.json"
  [ "$(jq -c .held "$ST/control.json")" = '[41]' ] && [ "$(loop snapshot --fresh | jq -c .needsYou.pipeline)" = '[]' ] \
    || fail "the closed #41 is still in Needs you: $(loop snapshot --fresh | jq -c .needsYou.pipeline)"
}
# A newer engine adds a key to the control record while a card runs the older copy in its own worktree (#516 added
# tests). Bugs: the older copy's check refuses the record for a key it does not know, at the top or in rules, and the
# card blocks; it lets a bad value of a key it knows through beside the new key; or one of its control actions drops
# the new key when it writes the record, so the newer engine loses its setting.
t_controlnewkey() {
  local CTL0 r; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  r=$(jq -c '.later = {cli: "codex"} | .rules.later = "on"' <<<"$CTL0")
  [ "$(ctlcheck <<<"$r" | jq -c '[.later, .rules.later]')" = '[{"cli":"codex"},"on"]' ] \
    || fail "a whole record with keys this copy does not know was refused, or the keys were not passed through"
  ! ctlcheck <<<"$(jq -c '.mode = "fast"' <<<"$r")" >/dev/null || fail "a bad mode beside an unknown key was accepted"
  ! ctlcheck <<<"$(jq -c '.rules.push = "yes"' <<<"$r")" >/dev/null || fail "a bad rules.push beside an unknown rule was accepted"
  # Bug: rules.healbatch (Auto-file self-heals batches) as a string passed the check, though the rule is a boolean.
  ! ctlcheck <<<"$(jq -c '.rules.healbatch = "on"' <<<"$CTL0")" >/dev/null || fail "a record with rules.healbatch \"on\", a string, was accepted"
}
t_controlnewkeywrite() {
  setup '[]'
  jq -c '.later = {cli: "codex"} | .rules.later = "on"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  loop control hold 7 >/dev/null || fail "hold 7 refused a record with keys this copy does not know"
  [ "$(jq -c '[.held, .later, .rules.later]' "$ST/control.json")" = '[[7],{"cli":"codex"},"on"]' ] \
    || fail "the control action dropped the keys it does not know: $(cat "$ST/control.json")"
}
# A project's own record keeps every value it sets; only the keys it leaves out take the defaults (#593). Bugs: the
# new defaults' cap 6 or judge on win over a record's cap 2 and judge off, or a key the record leaves out is not the
# defaults' (no guard, no seat, the judge's seat lost); conveyor/README.md gives a rule the record leaves out another
# value than it reads (#446: "reads that rule as on" while visible is off); the push-off default overrides a record
# that turned push on.
t_controlkept() {
  # shellcheck disable=SC2034 # CTL_K and HERE are read by ctlread, run by the eval
  local CTL0 CTL_K=() CTL_V CONTROL=$T/$CASE/control.json HERE=$SRC
  CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlread() {/,/^}/p; /^ctlcheck() {/,/^}/p; /^notwhole() {/,/^}/p' "$SRC/lib/control.sh")"
  mkdir -p "$T/$CASE" && echo '{"cap":2,"judgeOn":false}' > "$CONTROL"
  ctlread || fail "a record that sets cap and judgeOn alone did not read"
  [ "$(jq -c '[.cap, .judgeOn, .guard, .model, .reviewer, .judge, .rules.visible, .rules.push, .rules.split, .depGuard, .start]' <<<"$CTL_V")" \
    = '[2,false,98,{"model":"claude-opus-5-5","effort":"medium"},{"model":"gpt-6.1-sol","effort":"medium"},{"model":"claude-opus-5-5","effort":"medium"},false,false,"on",true,"queue"]' ] \
    || fail "the record's cap 2 and judge off were not kept, or a key it leaves out is not the new defaults': $CTL_V"
  # conveyor/README.md's rule defaults paragraph must say what this record (saved with no rules) reads (#446): its
  # rules are what the paragraph claims for an older record, built from its own words, not a copy of them.
  local para off split want
  para=$(awk '/^Every rule is on by default/ {p = 1} p && /^$/ {exit} p' "$SRC/README.md" | tr '\n' ' ')
  off=$(sed -n 's/.*except \(.*\), which are off.*/\1/p' <<<"$para" | grep -o '`[A-Za-z0-9]*`' | tr -d '`' | jq -Rsc 'split("\n") | map(select(. != ""))')
  # Split's default, from the paragraph too: the value it names ("`split`, which is `shadow`"), else off when it is in
  # the off list, else on as every rule. Bug caught: a paragraph that gave Split another default still passed.
  split=$(sed -n 's/.*`split`, which is `\([a-z]*\)`.*/\1/p' <<<"$para")
  [ -n "$split" ] || split=$(jq -r 'if IN(.[]; "split") then "off" else "on" end' <<<"$off")
  case $para in
    *"saved before a rule existed reads that rule at its default"*)
      want=$(jq -c --argjson off "$off" --arg split "$split" '{P0: true, P1: true, P2: true, P3: true, followups: true, push: true, visible: true}
        | with_entries(.value = (.key | IN($off[]) | not)) + {split: $split}' <<<null) ;;
    *"saved before a rule existed reads that rule as on"*)
      want='{"P0":true,"P1":true,"P2":true,"P3":true,"followups":true,"push":true,"visible":true,"split":"on"}' ;;
    *) want='"no rule for an older record"' ;;
  esac
  [ "$(jq -c '.rules | {P0, P1, P2, P3, followups, push, visible, split}' <<<"$CTL_V")" = "$want" ] \
    || fail "conveyor/README.md's rule defaults paragraph claims $want for a record saved before its rules, but it reads $(jq -c .rules <<<"$CTL_V")"
  # The Split entry in the rules list names its own default ("It is on by default"); it must say what the record reads
  # too. Bug caught: that entry gave another default ("It is `shadow` by default") and the case still passed, as it
  # read only the paragraph above. The whole entry is read, its indented continuation lines joined, so a sentence
  # that wraps onto the next line is still found.
  local entry
  entry=$(awk 'p && !/^  / {exit} /^- `split`:/ {p = 1} p' "$SRC/README.md" | tr -s ' \n' '  ' \
    | sed -n 's/.*It is `\{0,1\}\([a-z]*\)`\{0,1\} by default.*/\1/p')
  [ "$entry" = "$(jq -r .rules.split <<<"$CTL_V")" ] \
    || fail "conveyor/README.md's Split entry says its default is '$entry', but a record that leaves it out reads $(jq -r .rules.split <<<"$CTL_V")"
  # Split is on for a record that leaves it out (above); a project that set shadow keeps it. Bug caught: the new
  # default overrides a project's own setting, so its large issues start to be split without its choice.
  echo '{"rules":{"split":"shadow"}}' > "$CONTROL"
  ctlread && [ "$(jq -r .rules.split <<<"$CTL_V")" = shadow ] || fail "a record that set split shadow did not keep it over the default on: $CTL_V"
  echo '{"rules":{"push":true}}' > "$CONTROL"
  ctlread && [ "$(jq .rules.push <<<"$CTL_V")" = true ] || fail "a record with push on did not keep it over the defaults: $CTL_V"
}
# The Board's setup (issue 250) reopens until the record says the project is onboarded. Bugs: a new record reads as
# onboarded, so the setup never opens; `control onboarded` does not write when and the rules confirmed (or keeps a
# rule twice), so the Board cannot tell a rule added later; a bad key is written; an onboarded entry of another shape reads.
t_controlonboarded() {
  setup '[]'
  # The key must be there, null: the Board asks only a record that has it (a missing key also reads null in jq).
  [ "$(loop control | jq -c 'has("onboarded") and .onboarded == null')" = true ] || fail "a new record does not read as not onboarded: $(loop control)"
  local out; out=$(ctlrec onboarded build cap build 2>&1)
  [ "$(jq -c '.onboarded.rules' <<<"$out")" = '["build","cap"]' ] && jq -e '.onboarded.at | test("^20[0-9]{2}-[0-9]{2}-[0-9]{2}T")' <<<"$out" >/dev/null \
    && [ "$(jq -c .onboarded.rules "$ST/control.json")" = '["build","cap"]' ] || fail "control onboarded did not write when and the rules: $out"
  for bad in 'onboarded' 'onboarded Build' 'onboarded -x' 'onboarded a=b' "onboarded $(seq -f r%g -s ' ' 101)"; do
    # shellcheck disable=SC2086
    out=$(loop control $bad 2>&1); [ $? = 2 ] && [ "$(jq -c .onboarded.rules "$ST/control.json")" = '["build","cap"]' ] || fail "control $bad was not refused with nothing changed: $out"
  done
  # Bug: the list replaced the record's, so a Board Finish built from an older snapshot dropped a rule confirmed since
  # (build here), and the next setup could overwrite it. The rules given are added to those already confirmed.
  out=$(loop control onboarded start cap 2>&1)
  [ "$(jq -c .onboarded.rules "$ST/control.json")" = '["build","cap","start"]' ] || fail "control onboarded start cap dropped a rule already confirmed: $out"
  # Bug (#1789): the setup asks every Rules tab row, over 40, and a save of more than 40 rules was refused.
  # shellcheck disable=SC2046
  out=$(loop control onboarded $(seq -f r%g 60) 2>&1)
  [ "$(jq -c '[.onboarded.rules[] | select(startswith("r"))] | length' "$ST/control.json")" = 60 ] || fail "control onboarded with 60 rules was not written: $out"
  jq -c '.onboarded = {at: "x", rules: "build"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  ! loop control >/dev/null 2>&1 || fail "an onboarded entry whose rules are not a list was read"
}
# The most test files a release suite runs at once in parallel mode, the stored setting suiteAtOnce (#1174), which
# release-prep reads (relsuite()). Bugs: a record that leaves it out reads no number, or one other than 2, so the suite
# runs on every slot of the machine; a value that is no whole number from 1 reads, and the suite is given it.
t_controlatonce() {
  local CTL0 v; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq .suiteAtOnce)" = 2 ] || fail "a record with no suiteAtOnce does not read 2: $(ctlcheck <<<'{}' | jq .suiteAtOnce)"
  [ "$(ctlcheck <<<'{"suiteAtOnce":4}' | jq .suiteAtOnce)" = 4 ] || fail "the record {\"suiteAtOnce\":4} did not keep its 4"
  for v in 0 -1 1.5 '"2"' null; do
    ! ctlcheck <<<"{\"suiteAtOnce\":$v}" >/dev/null || fail "the record {\"suiteAtOnce\":$v} was read, though $v is no whole number from 1"
  done
}
# The dollar limits of a card and of an issue, the stored rules cardusd and issueusd (usdstop(), lib/records.sh).
# Bugs: a record that leaves them out reads no limit, or another than 10 and 25, so a card is unlimited or stopped at
# the wrong dollars; a value that is no whole number from 0 (off) to 100000 is read, so a session is checked against a
# limit that no card meets or that stops every card; `control rules` writes a valid limit of its arguments while it
# refuses another of them, or a limit it refuses changes a record that exists.
t_controlusd() {
  local CTL0 v k before; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq -c '[.rules.cardusd, .rules.issueusd]')" = '[10,25]' ] || fail "a record with no dollar limits does not read 10 and 25: $(ctlcheck <<<'{}' | jq -c .rules)"
  [ "$(ctlcheck <<<'{"rules":{"cardusd":0,"issueusd":100000}}' | jq -c '[.rules.cardusd, .rules.issueusd]')" = '[0,100000]' ] || fail "a record with the limits 0 and 100000 did not keep them"
  for k in cardusd issueusd; do
    for v in -1 100001 1.5 '"5"' null true; do
      ! ctlcheck <<<"{\"rules\":{\"$k\":$v}}" >/dev/null || fail "the record {\"rules\":{\"$k\":$v}} was read, though $v is no whole number of dollars from 0 to 100000"
    done
  done
  # usdraise, an issue's raised dollar limit (`retry <issue> --usd`): issue numbers to whole dollars from 1 to 100000, and nothing else.
  [ "$(ctlcheck <<<'{"usdraise":{"5":30,"12":100000}}' | jq -c .usdraise)" = '{"5":30,"12":100000}' ] || fail "the record {\"usdraise\":{\"5\":30,\"12\":100000}} was not read with its raises"
  for v in '[]' '{"5":0}' '{"5":100001}' '{"5":1.5}' '{"5":"30"}' '{"0":30}' '{"x":30}' '{"5":null}'; do
    ! ctlcheck <<<"{\"usdraise\":$v}" >/dev/null || fail "the record {\"usdraise\":$v} was read, though it is no map of issue numbers to whole dollars from 1 to 100000"
  done
  setup '[]'; C=$ST/control.json
  loop control rules cardusd=7 >/dev/null || fail "cardusd=7 was refused"; before=$(cat "$C")
  out=$(loop control rules issueusd=5 cardusd=-1 2>&1); [ $? = 2 ] && [ "$(cat "$C")" = "$before" ] || fail "control rules issueusd=5 cardusd=-1 was not refused with the record unchanged: $out $(cat "$C")"
}
# `control atonce <n>`, which the Rules tab's Test files at once sends (#1175), writes suiteAtOnce, the record that
# release-prep reads for a parallel suite (relatonce()). Bugs: the write goes to another key, so the next parallel run
# still reads 2; 0, a negative number, a fraction or a word is written, or is refused with no reason, or with the
# record changed.
t_controlatoncerule() {
  local v out
  controlsetup '[]'
  loop control atonce 3 >/dev/null && [ "$(jq .suiteAtOnce "$C")" = 3 ] \
    || fail "control atonce 3 did not write suiteAtOnce 3: $(jq -c . "$C")"
  for v in 0 -1 1.5 two 1000 ''; do
    out=$(loop control atonce "$v" 2>&1); [ $? = 2 ] && [[ $out == *"is not a whole number from 1"* ]] && [ "$(jq .suiteAtOnce "$C")" = 3 ] \
      || fail "control atonce '$v' was not refused with its reason and nothing changed: $out"
  done
}
# `control suite-mode <serial|parallel>` writes suiteMode, the mode a release-prep or release-run given no flag takes
# (#1364). Bugs: the write goes to another key, so a release still runs one by one; a word other than the two is written
# (the next run reads a mode it has no word for) or is refused with exit 1, or with the record changed; a record with
# no suiteMode reads anything but serial, so other projects' releases change; a stored word that is no mode is read.
t_controlsuitemode() {
  local v out CTL0; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq -r .suiteMode)" = serial ] || fail "a record with no suiteMode does not read serial: $(ctlcheck <<<'{}' | jq -c .suiteMode)"
  for v in '"mixed"' null 1 '"Parallel"'; do
    ! ctlcheck <<<"{\"suiteMode\":$v}" >/dev/null || fail "the record {\"suiteMode\":$v} was read, though $v is no mode"
  done
  controlsetup '[]'
  loop control suite-mode parallel >/dev/null && [ "$(jq -r .suiteMode "$C")" = parallel ] \
    || fail "control suite-mode parallel did not write suiteMode parallel: $(jq -c . "$C")"
  for v in mixed Parallel '' 'serial parallel'; do
    out=$(loop control suite-mode "$v" 2>&1); [ $? = 2 ] && [ "$(jq -r .suiteMode "$C")" = parallel ] \
      || fail "control suite-mode '$v' was not refused with exit 2 and nothing changed: $out"
  done
  out=$(loop control suite-mode 2>&1); [ $? = 2 ] || fail "control suite-mode with no mode was not refused with exit 2: $out"
  loop control suite-mode serial >/dev/null && [ "$(jq -r .suiteMode "$C")" = serial ] || fail "control suite-mode serial did not set the rule back: $(jq -c . "$C")"
}
# Where a release's whole suite runs, the stored rule suiteMachine (lib/suitehost.sh), which `control suite-machine`
# writes. Bugs: a record that leaves it out reads no rule, or one other than this machine, so a suite reaches for a box;
# the ssh form wrote no folder, or wrote a target ssh would read as an option (-oProxyCommand=... runs a command
# here) or a folder the box cannot place; a refusal changed the record.
t_controlsuitemachine() {
  local CTL0 a out; CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq -c .suiteMachine)" = '{"kind":"local"}' ] || fail "a record with no suiteMachine does not read this machine: $(ctlcheck <<<'{}' | jq -c .suiteMachine)"
  for a in '{"kind":"ssh","target":"-oProxyCommand=x","dir":"~"}' '{"kind":"ssh","target":"h","dir":"rel"}' '{"kind":"ssh","target":"h"}' '{"kind":"box"}' '{"kind":"local","target":"h"}'; do
    ! ctlcheck <<<"{\"suiteMachine\":$a}" >/dev/null || fail "the record {\"suiteMachine\":$a} was read"
  done
  controlsetup '[]'
  loop control suite-machine ssh tester@box.example.com >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"ssh","target":"tester@box.example.com","dir":"~/conveyor-suite"}' ] \
    || fail "control suite-machine ssh tester@box.example.com did not write the rule with the folder ~/conveyor-suite: $(jq -c .suiteMachine "$C")"
  loop control suite-machine ssh box --dir /srv/suite >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"ssh","target":"box","dir":"/srv/suite"}' ] \
    || fail "control suite-machine ssh box --dir /srv/suite did not write that folder: $(jq -c .suiteMachine "$C")"
  for a in 'ssh -oProxyCommand=x' 'ssh box --dir rel/path' 'ssh' 'ssh box --dir' 'box' 'local x'; do
    # shellcheck disable=SC2086 # each word an argument
    out=$(loop control suite-machine $a 2>&1); [ $? = 2 ] && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"ssh","target":"box","dir":"/srv/suite"}' ] \
      || fail "control suite-machine $a was not refused with nothing changed: $out"
  done
  # The devbox rule (#1274). Bugs: the rule had no size or the idle stop, or a tag that is not the project's, so two
  # projects share a devbox; a size that jq or the devbox command would read as an option was written; a record whose
  # devbox rule lacks a key, or has a bad tag, size or idle stop, was read; a refusal changed the record.
  loop control suite-machine devbox >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-main","idleStop":"15m"}' ] \
    || fail "control suite-machine devbox did not write the rule with the size 4x8, the project's tag and 15m: $(jq -c .suiteMachine "$C")"
  loop control suite-machine devbox --size 8x16 >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"devbox","size":"8x16","tag":"conveyor-suite-main","idleStop":"15m"}' ] \
    || fail "control suite-machine devbox --size 8x16 did not write that size: $(jq -c .suiteMachine "$C")"
  # Bug: saving the same devbox rule again (`suite-machine devbox --size 8x16`) dropped the setupAt the runs kept, so the Board said "set-up time not kept" for a box a run had set up; a new size is a new box, and has none.
  jq -c '.suiteMachine.setupAt = "2026-11-20T15:04:00Z"' "$C" > "$C.new" && mv "$C.new" "$C" || fail "the fixture could not be made"
  loop control suite-machine devbox --size 8x16 >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$C")" = 2026-11-20T15:04:00Z ] || fail "control suite-machine devbox --size 8x16 again dropped the box's setupAt: $(jq -c .suiteMachine "$C")"
  loop control suite-machine devbox --size 4x8 >/dev/null && [ "$(jq -c '.suiteMachine | has("setupAt")' "$C")" = false ] || fail "control suite-machine devbox --size 4x8 kept the setupAt of the 8x16 box: $(jq -c .suiteMachine "$C")"
  # Bug: the Board's Undo of "Use this machine" put the devbox back with no setupAt (a local rule keeps none), so the Box row said "set-up time not kept"; --setup-at gives it back, and a bad time is refused.
  ctl suite-machine local > /dev/null
  loop control suite-machine devbox --size 8x16 --setup-at 2026-11-20T15:04:00Z >/dev/null && [ "$(jq -c '.suiteMachine | [.size, .setupAt]' "$C")" = '["8x16","2026-11-20T15:04:00Z"]' ] || fail "control suite-machine devbox --size 8x16 --setup-at <time> from a local rule did not keep the time: $(jq -c .suiteMachine "$C")"
  out=$(loop control suite-machine devbox --size 8x16 --setup-at yesterday 2>&1); [ $? = 2 ] && [ "$(jq -r .suiteMachine.setupAt "$C")" = 2026-11-20T15:04:00Z ] || fail "control suite-machine devbox --setup-at yesterday was not refused with the record left as it was: $out"
  ctl suite-machine local > /dev/null  # a local rule keeps no setupAt: the next rule has none
  ctl suite-machine devbox --size 8x16 > /dev/null || fail "control suite-machine devbox --size 8x16 did not set the rule back"
  for a in 'devbox --size' 'devbox --size -oX' 'devbox --size a/b' 'devbox 4x8' 'devbox --size 4x8 x' 'devbox --setup-at 2026-11-20T15:04:00Z' 'devbox --dir ~' 'devbox --box' 'devbox --box -oX' 'devbox --box a/b'; do
    # shellcheck disable=SC2086 # each word an argument
    out=$(loop control suite-machine $a 2>&1); [ $? = 2 ] && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"devbox","size":"8x16","tag":"conveyor-suite-main","idleStop":"15m"}' ] \
      || fail "control suite-machine $a was not refused with nothing changed: $out"
  done
  for a in '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x"}' '{"kind":"devbox","size":"-x","tag":"conveyor-suite-x","idleStop":"15m"}' '{"kind":"devbox","size":"4x8","tag":"x","idleStop":"15m"}' \
    '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"soon"}' '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","target":"h"}'; do
    ! ctlcheck <<<"{\"suiteMachine\":$a}" >/dev/null || fail "the record {\"suiteMachine\":$a} was read"
  done
  ctlcheck <<<'{"suiteMachine":{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m"}}' > /dev/null || fail "a record with a whole devbox rule was not read"
  # Bug: a devbox record with the time its script last ran (setupAt, hostsetup()) was refused as not whole, so a run that kept it stopped every pick; a bad time, or one on another kind, is still refused.
  ctlcheck <<<'{"suiteMachine":{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","setupAt":"2026-11-20T15:04:00Z"}}' > /dev/null || fail "a devbox rule with setupAt was not read"
  for a in '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","setupAt":"yesterday"}' '{"kind":"ssh","target":"h","dir":"~","setupAt":"2026-11-20T15:04:00Z"}'; do
    ! ctlcheck <<<"{\"suiteMachine\":$a}" >/dev/null || fail "the record {\"suiteMachine\":$a} was read"
  done
  # Bug (an account's own devbox could not be used): the rule had no way to name a devbox that exists, so a box with no tag was never
  # found and a new one was refused at the account's limit. --box keeps the name in the rule, the set-up time stays only for the same box,
  # and a record with a bad box name is not read.
  loop control suite-machine devbox --box hand-made >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"devbox","size":"4x8","tag":"conveyor-suite-main","idleStop":"15m","box":"hand-made"}' ] \
    || fail "control suite-machine devbox --box hand-made did not write the box: $(jq -c .suiteMachine "$C")"
  ctl suite-machine devbox --size 4x8 --box hand-made --setup-at 2026-11-20T15:04:00Z > /dev/null || fail "control suite-machine devbox --size 4x8 --box hand-made --setup-at <time> did not set the rule"
  loop control suite-machine devbox --box hand-made >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$C")" = 2026-11-20T15:04:00Z ] || fail "saving the same named box again dropped its setupAt: $(jq -c .suiteMachine "$C")"
  # Bug: the Size choice sends --size with the same --box, and the save dropped the set-up time of a box whose size the rule does not use.
  loop control suite-machine devbox --size 8x16 --box hand-made >/dev/null && [ "$(jq -r .suiteMachine.setupAt "$C")" = 2026-11-20T15:04:00Z ] || fail "a new size with the same named box dropped its setupAt: $(jq -c .suiteMachine "$C")"
  loop control suite-machine devbox --box other >/dev/null && [ "$(jq -c '.suiteMachine | has("setupAt")' "$C")" = false ] || fail "another box kept the setupAt of hand-made: $(jq -c .suiteMachine "$C")"
  loop control suite-machine devbox >/dev/null && [ "$(jq -c '.suiteMachine | has("box")' "$C")" = false ] || fail "control suite-machine devbox kept the box named before: $(jq -c .suiteMachine "$C")"
  ! ctlcheck <<<'{"suiteMachine":{"kind":"devbox","size":"4x8","tag":"conveyor-suite-x","idleStop":"15m","box":"-x"}}' > /dev/null || fail "a devbox rule with the box name -x was read"
  loop control suite-machine local >/dev/null && [ "$(jq -c .suiteMachine "$C")" = '{"kind":"local"}' ] || fail "control suite-machine local did not write this machine: $(jq -c .suiteMachine "$C")"
}
# Bug (issue 1333): a hold sent the running loop nothing, so the loop took the new record only once its turn's timer
# ended. A hold wakes (URG) the process loop.json names, and only while loop.json's start time is that process's: a
# pid used again by another process after the loop ended is sent nothing. The stand-in logs each URG it is sent, and
# each WINCH: the test sends one after the first hold, and a URG sent before it is logged first (bash runs the traps
# of the signals pending by their number, URG 23 before WINCH 28), so the WINCH logged alone shows no URG came.
t_controlwake() {
  controlsetup "[$(issue 4 2026-01-01)]"
  bash -c 'trap "echo urg >> \"\$0.urg\"" URG; trap "echo winch >> \"\$0.urg\"" WINCH; : > "$0.ready"; sleep 60 & s=$!; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -e "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" '{pid: $p, started: "Thu Jan  1 00:00:00 1970"}' > "$S/loop.json"
  ctl hold 4 >/dev/null || fail "hold 4 was refused"
  kill -WINCH "$e"; wait_until "grep -qx winch '$STUB/loop.urg'" || fail "the stand-in loop did not log the test's WINCH"
  [ "$(cat "$STUB/loop.urg")" = winch ] || fail "control hold 4 woke pid $e, which loop.json names with another start time: $(cat "$S/loop.json")"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$S/loop.json"
  ctl hold 4 >/dev/null || fail "hold 4 was refused"
  WAIT_CEILING=$(loadlimit 10) wait_until "grep -qx urg '$STUB/loop.urg'" || fail "control hold 4 did not wake the loop loop.json names: $(cat "$S/loop.json")"
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}
# Bug (issue 1333): a release sent the running loop nothing, so a loop asleep on its idle timer (the pack's idle, here
# 100 s) picked the released issue only once the timer ended. Here #4 is picked well before the timer would end.
# It runs the real `serve` loop, as only its own turn shows that the wake ends the wait and that the pick follows it.
t_controlwakeloop() {
  controlsetup "[$(issue 4 2026-01-01)]"; tune '.tunables.idle = 100 | .tunables.poll = 1'; watchturns
  ctl hold 4 >/dev/null || fail "hold 4 was refused"
  loop serve > "$STUB/serve.out" 2>&1 & lp=$! # loop: only the loop's own turn shows its idle wait ending on the release
  # The loop's first timer: it has picked nothing (#4 held) and sleeps on its idle timer.
  wait_until "grep -qxF '$R' '$TURNS'" "cat '$STUB/serve.out'" || fail "the loop took no turn"
  ctl release 4 >/dev/null || fail "release 4 was refused"
  WAIT_CEILING=$(loadlimit 20 100) wait_until "[ -n \"\$(st 'select(.issue == 4 and .step == \"picked\") | .card' 2>/dev/null)\" ]" "cat '$STUB/serve.out'" \
    || fail "control release 4 did not wake the loop asleep on its 100 s idle timer: #4 was not picked"
  kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null; return 0
}
# Bug (issue 1349): `control release` of an issue the record's held does not list (held by a card, a rule or a split)
# changed nothing and said nothing, so the Foreman took it for released. It now says so on stderr; exit stays 0.
t_controlreleasenothing() {
  controlsetup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  loop control hold 6 >/dev/null || fail "hold 6 was refused"
  before=$(cat "$C"); rc=0; err=$(loop control release 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] || fail "control release 5, not held, exited $rc: $err"
  [ "$err" = 'conveyor: #5 is not held in this record, so nothing changed; foreman status says what holds it' ] \
    || fail "control release 5, not held, printed on stderr: $err"
  [ "$(jq -c .held "$C")" = "$(jq -c .held <<<"$before")" ] || fail "control release 5, not held, changed held: $before -> $(cat "$C")"
  err=$(loop control release 6 2>&1 >/dev/null) || fail "control release 6, held, failed: $err"
  [ -z "$err" ] || fail "control release 6, held, printed on stderr: $err"
  [ "$(jq -c .held "$C")" = '[]' ] || fail "control release 6 did not release #6: $(cat "$C")"
}
# Bug: the Board's Queue, sent from a snapshot read before a split took the hold of its umbrella, released it, as
# `control release` cleared the hold with no look at the split. An owner's release of an umbrella whose last split
# line names filed issues is refused and changes nothing (one of a split into cards keeps its hold:
# umbrellarelease.test.sh); one whose last split line kept the issue whole, and the engine's own release
# (CONVEYOR_RELEASEBY), still release; a split line of another shape is refused.
# The split of #8 is in the ended list (archive/ended.jsonl), where the archive run moves a finished card's lines.
t_controlreleasesplit() {
  controlsetup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-02-01) <(issue 9 2026-03-01))"
  loop control hold 7 8 9 >/dev/null || fail "hold 7 8 9 was refused"
  spl() { jq -cn --argjson n "$1" --arg c "$2" --argjson s "$3" '{card: $c, issue: $n, step: "split", time: "2026-11-01T00:00:0\($n)Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: $s}'; }
  { spl 7 c1-7 '{"verdict":"split","filed":[],"cards":["c1-7-s1"]}'; spl 9 c1-9 '{"verdict":"split","filed":[103]}'
    spl 9 c2-9 '{"verdict":"kept"}'; } > "$ST/cards.jsonl"
  mkdir -p "$ST/archive" && spl 8 c1-8 '{"verdict":"split","filed":[101,102]}' > "$ST/archive/ended.jsonl" || fail "the ended list"
  before=$(cat "$C")
  for a in '8 c1-8' '9 8 c1-8'; do rc=0; err=$(loop control release ${a% *} 2>&1 >/dev/null) || rc=$? # one issue number a word
    n=${a% *}; n=${n##* }
    [ "$rc" = 2 ] && [ "$err" = "conveyor: #$n is the umbrella of the split of card ${a##* }: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed" ] \
      || fail "control release ${a% *}, a split holding #$n, exited $rc: $err"
  done
  [ "$(cat "$C")" = "$before" ] && [ "$(jq -c .held "$C")" = '[7,8,9]' ] || fail "a refused release of an umbrella changed the control record: $before -> $(cat "$C")"
  err=$(loop control release 9 2>&1 >/dev/null) || fail "control release 9, whose last split line kept it whole, failed: $err"
  CONVEYOR_RELEASEBY=closed loop control release 8 >/dev/null || fail "the engine's release of #8 (CONVEYOR_RELEASEBY=closed) failed"
  [ "$(jq -c .held "$C")" = '[7]' ] || fail "control release 9, then the engine's release of 8, left held: $(cat "$C")"
  spl 7 c3-7 '{"verdict":"split","cards":"c3-7-s1"}' >> "$ST/cards.jsonl"; before=$(cat "$C"); rc=0; err=$(loop control release 7 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 1 ] && [ "$err" = 'conveyor: the split line of card c3-7 at 2026-11-01T00:00:07Z for #7 is not one this release reads (its split is not an object, or its filed or cards not a list); nothing changed' ] \
    && [ "$(cat "$C")" = "$before" ] && [ "$(jq -c .held "$C")" = '[7]' ] || fail "control release 7, its last split line's cards a string, exited $rc: $err; the control record $before -> $(cat "$C")"
}
# Bug: `control` with no action (the Foreman's read of the held list, foreman/flaky-fresh.sh, 10 s) waited for the lock
# that `control start held` holds while GitHub answers, so the read timed out and released #5 was said held. Here
# start's ask of the newest issue waits on a fifo, under the lock, until the read has ended.
t_controlreadlock() {
  controlsetup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  loop control hold 5 6 >/dev/null && loop control release 5 >/dev/null || fail "hold 5 6, then release 5, was refused"
  mkfifo "$STUB/go"; echo ': > "$STUB/listing"; read -r _ < "$STUB/go"' > "$STUB/list-cmd"
  loop control start held > /dev/null 2>&1 & sp=$!
  wait_until '[ -e "$STUB/listing" ]' || fail "control start held did not ask GitHub for the newest issue"
  rc=0; c=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout "$(loadlimit 10)" bash "$SRC/conveyor.sh" control 2>&1) || rc=$?
  timeout "$(loadlimit 10)" bash -c 'echo go > "$0"' "$STUB/go"; wait "$sp"; rm -f "$STUB/list-cmd"
  [ "$rc" = 0 ] && [ "$(jq -c .held <<<"$c")" = '[6]' ] || fail "control, read while control start held held the lock, exited $rc (124: it waited for the lock): $c"
}
