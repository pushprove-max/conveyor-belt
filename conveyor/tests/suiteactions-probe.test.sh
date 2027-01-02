#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-suiteprobepages suiteprobelost suiteproberace suiteprobestatus} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteactions.sh"

# Backdate .at (inside the 600s missing window) and match .checkedAt to it so checkedAt: .at or stale checkedAt fails.
sa_age_checked() { # <probe_file> [seconds_ago]
  local s=${2:-}
  if [ -n "$s" ]; then
    jq -c --argjson s "$s" '((now - $s) | floor | todateiso8601) as $t | .at = $t | .checkedAt = $t' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
  else
    jq -c '.checkedAt = .at' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
  fi
}

# Trigger a real competing suite-machine check once during the outer check's /runs read.
sa_set_on_runs() { # <config_mutation_cmd> [extra_check_args]
  local extra=${2:-}
  rm -f "$STUB/sa/raced" "$STUB/sa/inner.out" "$STUB/sa/inner.err" "$STUB/sa/inner.pf"
  cat > "$STUB/sa/on_runs" <<EOF
#!/usr/bin/env bash
set -eu
out=\$(jq -c '{workflow_runs: .runs}' "\$STUB/sa/config.json")
if [ ! -e "\$STUB/sa/raced" ]; then
  : > "\$STUB/sa/raced"
  $1
  CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" suite-machine check --json${extra:+ $extra} > "\$STUB/sa/inner.out" 2>"\$STUB/sa/inner.err" || :
  [ ! -f "$ST/suite-actions-probe.json" ] || cp "$ST/suite-actions-probe.json" "\$STUB/sa/inner.pf"
fi
printf '%s\n' "\$out"
EOF
  chmod +x "$STUB/sa/on_runs"
}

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
  at=$(jq -nr 'now - 600 | floor | todateiso8601')
  jq -c --arg at "$at" '.at = $at | .state = "running" | .url = "" | .checkedAt = $at' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  out=$(loop suite-machine check --json --no-create) || rc=$?
  [ "$rc" = 1 ] && grep -Fq "GitHub does not list the probe started at $at" <<<"$out" && [ ! -s "$STUB/sa/dispatches.jsonl" ] \
    && jq -e --arg at "$at" '.state == "failed" and .url == "" and .at == $at and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    || fail "read-only check did not report and persist the lost probe without dispatching: $(cat "$pf") ($out)"
  # A newer --no-create failure saved during the read stops this check from dispatching a replacement.
  jq -c --arg at "$at" '.state = "running" | .url = "" | .checkedAt = $at' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  sa_set_on_runs ":" "--no-create"
  rc=0
  out=$(loop suite-machine check --json) || rc=$?
  [ "$rc" = 1 ] && [ ! -s "$STUB/sa/dispatches.jsonl" ] \
    && jq -e '.probe.state == "failed" and .probe.url == null' <<<"$out" >/dev/null \
    && jq -e --arg at "$at" '.state == "failed" and .url == "" and .at == $at and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$STUB/sa/inner.pf" >/dev/null \
    && cmp -s "$STUB/sa/inner.pf" "$pf" \
    || fail "stale missing check dispatched despite newer --no-create failure: inner=$(cat "$STUB/sa/inner.pf" 2>&1) pf=$(cat "$pf") ($out)"
  rm -f "$STUB/sa/on_runs" "$STUB/sa/raced" "$STUB/sa/inner.out" "$STUB/sa/inner.err" "$STUB/sa/inner.pf"
  # An already-saved failure from before the read does not block replacing the expired probe.
  sa_age_checked "$pf"
  rc=0
  out=$(loop suite-machine check --json) || rc=$?
  id=$(jq -er '.inputs.run_id' "$STUB/sa/dispatches.jsonl") || fail "no replacement dispatch: $out"
  [ "$rc" = 1 ] && jq -e --arg id "$id" '.runId == $id and .runId != "probe-ready" and .state == "running" and .url == ""' "$pf" >/dev/null \
    || fail "replacement probe was not recorded after older failure: pf=$(cat "$pf") ($out)"
  rc=0
  out=$(loop suite-machine check --json) || rc=$?
  [ "$rc" = 1 ] && jq -e --arg id "$id" '.probe.state == "running" and .probe.runId == $id' <<<"$out" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] || fail "did not wait for the replacement probe: $out"
}

t_suiteproberace() {
  sa_setup
  sa_ready_actions 3
  local pf="$ST/suite-actions-probe.json" out new_blob=3333333333333333333333333333333333333333 inner_id
  # Another real check replaces the probe for a newer workflow blob while GitHub is returning the old run's success.
  sa_set_on_runs "jq -c --arg b '$new_blob' '.files[\"main:.github/workflows/conveyor-suite.yml\"].sha = \$b' \"\$STUB/sa/config.json\" > \"\$STUB/sa/config.json.new\" && mv \"\$STUB/sa/config.json.new\" \"\$STUB/sa/config.json\""
  out=$(loop suite-machine check --json) && fail "stale success cleared a newer probe: $out"
  inner_id=$(jq -er '.probe.runId' "$STUB/sa/inner.out") || fail "inner check did not dispatch replacement: $(cat "$STUB/sa/inner.out" "$STUB/sa/inner.err" 2>&1)"
  grep -Fq 'probe record changed during the check' <<<"$out" \
    && [ "$inner_id" != "probe-ready" ] \
    && jq -e --arg b "$new_blob" --arg id "$inner_id" '.blob == $b and .runId == $id and .state == "running" and .url == ""' "$pf" >/dev/null \
    || fail "stale result overwrote the newer probe: $(cat "$pf") ($out)"
  rm -f "$STUB/sa/on_runs" "$STUB/sa/raced" "$STUB/sa/inner.out" "$STUB/sa/inner.err" "$STUB/sa/inner.pf"
}

# Bugs caught: probe status/url/checkedAt not persisted on dispatch, not-yet-listed, running (with or without URL),
# cancelled/failed, or passed transitions; checkedAt staying at dispatch time; missing probe keeping a dead URL;
# older read overwriting a newer failed, missing, or listed-running result (same-second); earlier read saving first
# while a later read waits for GitHub blocking the newer passed/URL result; stale old-blob pass reported as a pass
# for a new workflow blob; prior URL retained after blob change; empty URL stored as null instead of "".
t_suiteprobestatus() {
  sa_setup
  loop control suite-machine actions >/dev/null || fail "could not set actions suite machine"
  local wf b64 pf="$ST/suite-actions-probe.json" out rc rid at rid2 blob1 blob2
  blob1=2222222222222222222222222222222222222222
  blob2=3333333333333333333333333333333333333333
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"] = {sha: $b, content: $c}' --arg b "$blob1" --arg c "$b64"

  # 1. Initial dispatch writes running, empty url, and checkedAt alongside blob, runId, and at.
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == null' <<<"$out" >/dev/null \
    || fail "initial dispatch output unexpected (rc=$rc): $out"
  rid=$(jq -er '.runId' "$pf") && at=$(jq -er '.at' "$pf") \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "" and .checkedAt == $at' "$pf" >/dev/null \
    || fail "initial dispatch did not persist running/empty url/checkedAt: $(cat "$pf")"

  # Backdate .at by 60s (inside the 600s window) so each transition must write a timestamp strictly newer than .at.
  sa_age_checked "$pf" 60
  at=$(jq -er '.at' "$pf")

  # 2. Not yet listed on GitHub preserves blob/runId/at and refreshes checkedAt without redispatching.
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "not-yet-listed probe record wrong (rc=$rc): $(cat "$pf") ($out)"

  # 3. Listed running run without html_url stores url: "" on disk while stdout keeps probe.url: null.
  sa_age_checked "$pf"
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "in_progress", conclusion: null, html_url: ""}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == null' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    || fail "running probe without URL persisted wrong record (rc=$rc): $(cat "$pf") ($out)"

  # 4. Listed running run with html_url persists state, url, and refreshed checkedAt alongside blob, runId, and at.
  sa_age_checked "$pf"
  sa_cfg '.runs[0].html_url = "https://github.com/o/r/actions/runs/77"'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == "https://github.com/o/r/actions/runs/77"' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "https://github.com/o/r/actions/runs/77" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    || fail "running probe with URL did not persist status (rc=$rc): $(cat "$pf") ($out)"

  # 5. Missing run within 10 minutes after being listed clears the dead URL on disk.
  sa_age_checked "$pf"
  sa_cfg '.runs = []'
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == null' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "missing probe kept dead URL (rc=$rc): $(cat "$pf") ($out)"

  # 6. Concurrent cancelled/failed check saving before an older running check must not be overwritten by running.
  sa_age_checked "$pf"
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "in_progress", conclusion: null, html_url: "https://github.com/o/r/actions/runs/77"}]' --arg id "$rid"
  sa_set_on_runs "jq -c '.runs[0].status = \"completed\" | .runs[0].conclusion = \"cancelled\"' \"\$STUB/sa/config.json\" > \"\$STUB/sa/config.json.new\" && mv \"\$STUB/sa/config.json.new\" \"\$STUB/sa/config.json\""
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "failed" and .probe.url == "https://github.com/o/r/actions/runs/77"' "$STUB/sa/inner.out" >/dev/null \
    && jq -e '.probe.state == "failed" and .probe.url == "https://github.com/o/r/actions/runs/77"' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "failed" and .url == "https://github.com/o/r/actions/runs/77" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && cmp -s "$STUB/sa/inner.pf" "$pf" \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "stale running check overwrote failed result (rc=$rc): inner=$(cat "$STUB/sa/inner.out" 2>&1) pf=$(cat "$pf") ($out)"

  # 7. Newer missing answer (deleted run within 10m) beats an older failed read carrying a dead URL.
  sa_age_checked "$pf"
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "cancelled", html_url: "https://github.com/o/r/actions/runs/77"}]' --arg id "$rid"
  sa_set_on_runs "jq -c '.runs = []' \"\$STUB/sa/config.json\" > \"\$STUB/sa/config.json.new\" && mv \"\$STUB/sa/config.json.new\" \"\$STUB/sa/config.json\""
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == null' "$STUB/sa/inner.out" >/dev/null \
    && jq -e '.probe.state == "running" and .probe.url == null' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && cmp -s "$STUB/sa/inner.pf" "$pf" \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "older failed check overwrote newer missing result (rc=$rc): inner=$(cat "$STUB/sa/inner.out" 2>&1) pf=$(cat "$pf") ($out)"

  # 8. Newer listed running answer with URL beats an older missing read (does not erase the saved link).
  sa_age_checked "$pf"
  sa_cfg '.runs = []'
  sa_set_on_runs "jq -c --arg id '$rid' '.runs = [{name: (\"conveyor-suite \" + \$id), display_title: (\"conveyor-suite \" + \$id), status: \"in_progress\", conclusion: null, html_url: \"https://github.com/o/r/actions/runs/77\"}]' \"\$STUB/sa/config.json\" > \"\$STUB/sa/config.json.new\" && mv \"\$STUB/sa/config.json.new\" \"\$STUB/sa/config.json\""
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 1 ] && jq -e '.probe.state == "running" and .probe.url == "https://github.com/o/r/actions/runs/77"' "$STUB/sa/inner.out" >/dev/null \
    && jq -e '.probe.state == "running" and .probe.url == "https://github.com/o/r/actions/runs/77"' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "running" and .url == "https://github.com/o/r/actions/runs/77" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && cmp -s "$STUB/sa/inner.pf" "$pf" \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "older missing check erased newer run URL (rc=$rc): inner=$(cat "$STUB/sa/inner.out" 2>&1) pf=$(cat "$pf") ($out)"

  # 9. Sequential transition from running to passed persists passed without redispatching.
  sa_age_checked "$pf"
  rm -f "$STUB/sa/on_runs" "$STUB/sa/raced" "$STUB/sa/inner.out" "$STUB/sa/inner.err" "$STUB/sa/inner.pf"
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "success", html_url: "https://github.com/o/r/actions/runs/77"}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ "$rc" = 0 ] && jq -e '.probe.state == "passed" and .probe.url == "https://github.com/o/r/actions/runs/77"' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "passed" and .url == "https://github.com/o/r/actions/runs/77" and (.checkedAt | fromdateiso8601) > ($at | fromdateiso8601)' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "running to passed transition did not persist passed (rc=$rc): $(cat "$pf") ($out)"

  # 10. E8: earlier read saving running while a later read waits for GitHub must not block the later passed/URL result.
  local r1_pid r1_wait=30
  rm -f "$STUB/sa/r1.out" "$STUB/sa/r1.err" "$STUB/sa/r1.mode" "$STUB/sa/raced"
  ev_open r1_ready && ev_open r1_go && ev_open r1_done || fail "cannot open E8 barriers"
  jq -c '.state = "running" | .url = "" | .checkedAt = .at' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "in_progress", conclusion: null, html_url: ""}]' --arg id "$rid"
  cat > "$STUB/sa/on_runs" <<EOF
#!/usr/bin/env bash
set -eu
T=$(printf '%q' "$T")
CASE=$(printf '%q' "$CASE")
declare -gA EV_FD=()
$(declare -f p_devino p_fdis ev_pipe ev_open ev_signal ev_wait)
out=\$(jq -c '{workflow_runs: .runs}' "\$STUB/sa/config.json")
if [ ! -e "\$STUB/sa/r1.mode" ]; then
  : > "\$STUB/sa/r1.mode"
  ev_signal r1_ready
  ev_wait r1_go $r1_wait
elif [ ! -e "\$STUB/sa/raced" ]; then
  : > "\$STUB/sa/raced"
  ev_signal r1_go
  ev_wait r1_done $r1_wait
fi
printf '%s\n' "\$out"
EOF
  chmod +x "$STUB/sa/on_runs"
  (
    CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" suite-machine check --json > "$STUB/sa/r1.out" 2>"$STUB/sa/r1.err" || :
    ev_signal r1_done
  ) &
  r1_pid=$!
  if ! ev_wait r1_ready "$r1_wait"; then
    kill "$r1_pid" 2>/dev/null || :
    wait "$r1_pid" 2>/dev/null || :
    fail "first check did not reach /runs read: $(cat "$STUB/sa/r1.out" "$STUB/sa/r1.err" 2>&1)"
  fi
  sa_cfg '.runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "success", html_url: "https://github.com/o/r/actions/runs/77"}]' --arg id "$rid"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  [ -e "$STUB/sa/raced" ] || ev_signal r1_go || :
  wait "$r1_pid" || :
  rm -f "$STUB/sa/on_runs" "$STUB/sa/raced" "$STUB/sa/r1.mode" "$STUB/sa/r1.out" "$STUB/sa/r1.err"
  [ "$rc" = 0 ] && jq -e '.probe.state == "passed" and .probe.url == "https://github.com/o/r/actions/runs/77"' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" --arg id "$rid" --arg at "$at" \
      '.blob == $b and .runId == $id and .at == $at and .state == "passed" and .url == "https://github.com/o/r/actions/runs/77"' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "earlier read saving while later read waited blocked newer passed result (rc=$rc): pf=$(cat "$pf") ($out)"

  # 11. E9: a newer pass saved for the previous workflow blob must not report passed for a new workflow blob.
  local real_mkdir
  real_mkdir=$(type -P mkdir)
  [ -x "$real_mkdir" ] && [ "$real_mkdir" != "$STUB/mkdir" ] || fail "bad real_mkdir: $real_mkdir"
  jq -c '.state = "running" | .url = "" | .checkedAt = .at' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  sa_cfg '.files["main:.github/workflows/conveyor-suite.yml"].sha = $b | .runs = [{name: ("conveyor-suite " + $id), display_title: ("conveyor-suite " + $id), status: "completed", conclusion: "success", html_url: "https://github.com/o/r/actions/runs/77"}]' --arg b "$blob2" --arg id "$rid"
  : > "$STUB/sa/calls.log"
  cat > "$STUB/mkdir" <<EOF
#!/usr/bin/env bash
if [ "\${CONVEYOR_E9_INNER:-}" != 1 ] && [ "\$*" = "-p $ST" ] && [ ! -e "$STUB/sa/mkdir_raced" ] \
   && grep -Fq "contents/.github/workflows/conveyor-suite.yml" "$STUB/sa/calls.log"; then
  : > "$STUB/sa/mkdir_raced"
  jq -c --arg b "$blob1" '.files["main:.github/workflows/conveyor-suite.yml"].sha = \$b' "$STUB/sa/config.json" > "$STUB/sa/config.json.new" && mv "$STUB/sa/config.json.new" "$STUB/sa/config.json"
  CONVEYOR_E9_INNER=1 CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" suite-machine check --json > "$STUB/sa/inner.out" 2>"$STUB/sa/inner.err" || :
  jq -c --arg b "$blob2" '.files["main:.github/workflows/conveyor-suite.yml"].sha = \$b' "$STUB/sa/config.json" > "$STUB/sa/config.json.new" && mv "$STUB/sa/config.json.new" "$STUB/sa/config.json"
fi
exec "$real_mkdir" "\$@"
EOF
  chmod +x "$STUB/mkdir"
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  rm -f "$STUB/mkdir" "$STUB/sa/mkdir_raced" "$STUB/sa/inner.out" "$STUB/sa/inner.err"
  [ "$rc" = 1 ] && grep -Fq 'probe record changed during the check' <<<"$out" \
    && jq -e '.probe.state == "failed" and .probe.runId == null' <<<"$out" >/dev/null \
    && jq -e --arg b "$blob1" '.blob == $b and .state == "passed"' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 1 ] \
    || fail "newer pass for previous blob was reported as passing for new blob (rc=$rc): pf=$(cat "$pf") ($out)"

  # 12. Updated workflow blob dispatches a new probe, resets state to "running", and clears prior run URL.
  rc=0; out=$(loop suite-machine check --json 2>&1) || rc=$?
  rid2=$(jq -er '.runId' "$pf")
  [ "$rc" = 1 ] && [ "$rid2" != "$rid" ] \
    && jq -e --arg b "$blob2" --arg id "$rid2" \
      '.blob == $b and .runId == $id and .state == "running" and .url == "" and (.at | fromdateiso8601) and .checkedAt == .at' "$pf" >/dev/null \
    && [ "$(jq -s length "$STUB/sa/dispatches.jsonl")" = 2 ] \
    || fail "new blob dispatch did not reset state and clear URL (rc=$rc): $(cat "$pf") ($out)"
}
