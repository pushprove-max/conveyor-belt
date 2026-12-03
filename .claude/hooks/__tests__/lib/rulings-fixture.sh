#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The decision-log tests' fixture. Sourced. Makes, under a fresh temp folder $T: a copy of the plugin's hook files ($PLUG, its own
# git repo, as an install is), a project main checkout ($MAIN, whose Board ledger is $LEDGER) with one linked
# worktree ($CARD, a card session), and a host file naming the state folder ($T/state) and the id prefix q. The log
# is $LOG. Removes $T on exit.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PLUG=$T/plugin MAIN=$T/main CARD=$T/card LOG=$T/state/foreman/rulings.jsonl LEDGER=$T/main/.claude/metrics/decisions.jsonl
mkdir -p "$PLUG/.claude" "$T/config/conveyor" "${LOG%/*}"
# Only the files the hooks under test run and source, not all of conveyor/ and .claude/: a test run traces what each
# test file reads (.conveyor/test-changed.sh inputsof), and a whole copy named every file of the checkout an input, so
# a change to any file ran each test that sources this fixture. A file a hook comes to need is added here. A file the
# source lacks is left out, as the whole copy left it out: said.test.sh runs a test on a layout of stub hooks alone.
for p in .claude/hooks/{ask-records-decision,dependency-addition-guard,ruling-cite-gate,ruling-log,worker-ask-guard}.sh \
  .claude/hooks/lib/{decision-id.jq,edit-payload.sh,hook-fire-log.sh,rulings.sh,strip-quoted.sh} \
  .claude/scripts/{approval.sh,dashboard_alerts.jq,decision.sh,ruling-id.sh} conveyor/conveyor.sh conveyor/commands/state-dir.sh \
  conveyor/foreman/{filing-cause,filing-donewhen,filing-exceptions,lib,marks,watch-alerts}.sh \
  conveyor/pylib/{__init__,cardruns,controlrecord,jsontype,rowsview,schema,state,tables,views}.py \
  conveyor/pylib/control/{__init__,checks,core,jq,presets,routes,rules,seats}.py \
  conveyor/pylib/foreman/{__init__,common,watch_alerts}.py conveyor/pylib/snapshot/{__init__,acts,facts,jqv,procs}.py \
  conveyor/lib/{archive,attempts,blockrun,issueform,nofsmonitor,partwait,paths,portable,records,standing,waits}.sh; do
  [ -e "$SRC/$p" ] || continue
  mkdir -p "$PLUG/${p%/*}" && cp "$SRC/$p" "$PLUG/$p" || { echo "FAIL the fixture did not copy $p into the plugin copy $PLUG"; exit 1; }
done
git -C "$PLUG" init -q
git init -q "$MAIN" && git -C "$MAIN" -c user.email= -c user.name=t commit -q --allow-empty -m init
git -C "$MAIN" worktree add -q "$CARD" -b card
jq -n --arg s "$T/state" '{stateDir: $s, rulingPrefix: "q"}' > "$T/config/conveyor/host.json"
export XDG_CONFIG_HOME=$T/config
unset CLAUDE_PROJECT_DIR CONVEYOR_MAIN
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/said.sh" # a FAIL line names the hook's last input
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
finish() { echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; }
