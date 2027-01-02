#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-suiteprobepages suiteprobelost suiteproberace} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"

t_suiteprobepages() {
  sa_setup
  sa_ready_actions 3
  local out pf="$ST/suite-actions-probe.json" filter
  filter=$(jq -r '">=" + .at | @uri' "$pf")
  # A newer probe with a longer id must not mask the actual pass on page two.
  sa_cfg '.runs = ([range(100) | {display_title:"conveyor-suite probe-ready2", status:"completed", conclusion:"failure"}] + .runs)'
  cat > "$STUB/sa/on_runs" <<'EOF'
#!/usr/bin/env bash
page=${1##*&page=}
jq -c --argjson p "$page" '{workflow_runs: .runs[(($p-1)*100):($p*100)]}' "$STUB/sa/config.json"
EOF
  chmod +x "$STUB/sa/on_runs"
  out=$(loop suite-machine check --json) || fail "did not find the older probe: $out"
  grep -Fq "created=$filter" "$STUB/sa/calls.log" || fail "probe search did not start at its recorded time"
  jq -e '.state == "passed" and .url == "https://github.com/o/r/actions/runs/99" and (.checkedAt | fromdateiso8601)' "$pf" >/dev/null \
    || fail "completed probe was not saved with its link and check time"
  rm "$STUB/sa/on_runs"
  sa_cfg '.runs = []'
  : > "$STUB/sa/calls.log"
  out=$(loop suite-machine check --json) && jq -e '.ok and .probe.state == "passed" and .probe.url == "https://github.com/o/r/actions/runs/99"' <<<"$out" >/dev/null \
    || fail "forgot the passed probe after it left the run list: $out"
  ! grep -Fq '/runs?' "$STUB/sa/calls.log" || fail "listed runs for an already passed probe"
}

t_suiteprobelost() {
  sa_setup
  sa_ready_actions 3
  local pf="$ST/suite-actions-probe.json" at out id rc=0
  sa_cfg '.runs = []'
  at=$(jq -nr 'now - 600 | todateiso8601')
  jq --arg at "$at" '.at = $at' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  out=$(loop suite-machine check --json --no-create) || rc=$?
  [ "$rc" = 1 ] && grep -Fq "GitHub does not list the probe started at $at" <<<"$out" && [ ! -s "$STUB/sa/dispatches.jsonl" ] \
    || fail "read-only check did not report the lost probe without dispatching: $out"
  rc=0
  out=$(loop suite-machine check --json) || rc=$?
  id=$(jq -er '.inputs.run_id' "$STUB/sa/dispatches.jsonl") || fail "no replacement dispatch: $out"
  [ "$rc" = 1 ] && jq -e --arg id "$id" '.runId == $id and .runId != "probe-ready"' "$pf" >/dev/null \
    || fail "replacement probe was not recorded: $out"
  rc=0
  out=$(loop suite-machine check --json) || rc=$?
  [ "$rc" = 1 ] && jq -e --arg id "$id" '.probe.state == "running" and .probe.runId == $id' <<<"$out" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] || fail "did not wait for the replacement probe: $out"
}

t_suiteproberace() {
  sa_setup
  sa_ready_actions 3
  local pf="$ST/suite-actions-probe.json" out
  # Another check replaces the probe while GitHub is returning the old run's success.
  printf '%s\n' "$pf" > "$STUB/sa/path"
  cat > "$STUB/sa/on_runs" <<'EOF'
#!/usr/bin/env bash
set -eu
pf=$(cat "$STUB/sa/path")
jq '.runId = "probe-new"' "$pf" > "$pf.tmp"
mv "$pf.tmp" "$pf"
jq -c '{workflow_runs: .runs}' "$STUB/sa/config.json"
EOF
  chmod +x "$STUB/sa/on_runs"
  out=$(loop suite-machine check --json) && fail "stale success cleared a newer probe: $out"
  jq -e '.runId == "probe-new" and .state == null' "$pf" >/dev/null || fail "stale result overwrote the newer probe"
}
