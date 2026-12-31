#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: gate-checked scheduled automations (`conveyor.sh automation`, lib/automations.sh, turnside()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/researchask.sh"

auto_setup() {
  setup '[]'
  researchask_stubs
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"} | .prices = ((.prices // {}) + {m: {input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75}})'
  PATH=$STUB/ask-bin:$PATH
}

auto_gh_stub() {
  local dir=$STUB/auto-gh
  mkdir -p "$dir"
  : > "$dir/created.jsonl"
  echo '[]' > "$dir/issues.json"
  # stub: track created issues and return open issues in-memory without touching GitHub.
  cat > "$dir/gh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
state="$dir/issues.json"
created="$dir/created.jsonl"
if [ "\${1:-} \${2:-}" = "issue list" ]; then
  cat "\$state"
  exit 0
fi
if [ "\${1:-} \${2:-}" = "api graphql" ]; then
  jq -c '{data: {viewer: {login: "o"}, repository: {owner: {login: "o"}, nameWithOwner: "example/alpha",
    issues: {pageInfo: {hasNextPage: false, endCursor: null},
      nodes: map({number, body, authorAssociation: (.authorAssociation // "NONE"), author: {login: (if (.authorAssociation // "NONE") == "OWNER" then "o" else "stranger" end)}, editor: null, parent: null, subIssues: {nodes: []}})}}}}' "\$state"
  exit 0
fi
if [ "\${1:-} \${2:-}" = "issue create" ]; then
  title="" body="" labels=()
  shift 2
  while [ "\$#" -gt 0 ]; do
    case "\$1" in
      --title) title="\$2"; shift 2 ;;
      --body) body="\$2"; shift 2 ;;
      --label) labels+=("\$2"); shift 2 ;;
      *) shift ;;
    esac
  done
  n=\$(jq 'if length == 0 then 101 else (map(.number) | max) + 1 end' "\$state")
  rec=\$(jq -cn --argjson n "\$n" --arg t "\$title" --arg b "\$body" '{number:\$n, title:\$t, body:\$b, state:"OPEN", authorAssociation:"OWNER"}')
  jq -c --argjson r "\$rec" '. + [\$r]' "\$state" > "\$state.new" && mv -f "\$state.new" "\$state"
  printf '%s\n' "\$rec" >> "\$created"
  echo "https://github.com/example/alpha/issues/\$n"
  exit 0
fi
if [ "\${1:-} \${2:-}" = "issue edit" ]; then
  exit 0
fi
exec "$STUB/gh" "\$@"
EOF
  chmod +x "$dir/gh"
  PATH=$dir:$PATH
}

auto_cmd() {
  CONVEYOR_MAIN=$R CONVEYOR_STATE_DIR=$ST bash "$SRC/conveyor.sh" automation "$@"
}

# Bug it catches: automation CLI CRUD (add/list/pause/resume/history/delete) or validation drops fields, fails to persist
# definition.json, or accepts invalid schedules/timezones/ids/budgets.
t_autocli() {
  auto_setup
  local out bad
  out=$(auto_cmd add --id daily-audit --name "Daily audit" --cadence daily --time 09:00 \
    --cli claude --model m --gate "exit 1" --prompt "Check drift") || fail "automation add failed: $out"
  jq -e '.id == "daily-audit" and .cadence == "daily" and .day == null and .time == "09:00"
    and .timezone == "UTC" and .gateTimeoutSec == 60 and .action == "plan" and .enabled == true' <<<"$out" >/dev/null \
    || fail "unexpected add output: $out"
  [ -f "$ST/automations/daily-audit/definition.json" ] || fail "definition.json not persisted"

  out=$(auto_cmd list --json) || fail "automation list failed: $out"
  jq -e 'length == 1 and .[0].id == "daily-audit" and .[0].enabled == true' <<<"$out" >/dev/null \
    || fail "unexpected list output: $out"

  auto_cmd pause daily-audit >/dev/null || fail "pause failed"
  jq -e '.enabled == false' "$ST/automations/daily-audit/definition.json" >/dev/null || fail "pause did not persist"
  auto_cmd resume daily-audit >/dev/null || fail "resume failed"
  jq -e '.enabled == true' "$ST/automations/daily-audit/definition.json" >/dev/null || fail "resume did not persist"

  out=$(auto_cmd history daily-audit --json) || fail "history failed: $out"
  [ "$out" = "[]" ] || fail "expected empty history, got: $out"

  for bad in \
    "--id BAD_ID --name x --cadence daily --time 09:00 --cli claude --gate true --prompt hi" \
    "--id wk1 --name x --cadence weekly --time 09:00 --cli claude --gate true --prompt hi" \
    "--id dy1 --name x --cadence daily --day mon --time 09:00 --cli claude --gate true --prompt hi" \
    "--id tz1 --name x --cadence daily --time 09:00 --timezone Mars/Fake --cli claude --gate true --prompt hi" \
    "--id tm1 --name x --cadence daily --time 25:00 --cli claude --gate true --prompt hi" \
    "--id bg1 --name x --cadence daily --time 09:00 --cli claude --gate true --budget -1 --prompt hi" \
    "--id cl1 --name x --cadence daily --time 09:00 --cli bogus --gate true --prompt hi"; do
    # shellcheck disable=SC2086
    auto_cmd add $bad >/dev/null 2>&1 && fail "automation add accepted invalid args: $bad"
  done

  auto_cmd add --id daily-audit --name dup --cadence daily --time 09:00 --cli claude --gate true --prompt hi >/dev/null 2>&1 \
    && fail "duplicate id was accepted"

  # E5: relative --prompt-file resolves against $CALLED, not $MAIN.
  mkdir -p "$R/sub"
  printf 'Prompt from sub\n' > "$R/sub/p.md"
  out=$(cd "$R/sub" && auto_cmd add --id sub-prompt --name "Sub prompt" --cadence daily --time 09:00 \
    --cli claude --model m --gate "exit 1" --prompt-file p.md) || fail "relative --prompt-file from subdir failed: $out"
  jq -e '.prompt == "Prompt from sub"' <<<"$out" >/dev/null || fail "unexpected prompt from relative file: $out"
  auto_cmd delete sub-prompt || fail "delete sub-prompt failed"

  # E9: conveyor.sh help lists automation under Lanes & Foreman with no fallback Other: group.
  local help_out
  help_out=$(bash "$SRC/conveyor.sh" help) || fail "conveyor.sh help failed"
  ! grep -q '^Other:$' <<<"$help_out" || fail "conveyor.sh help printed unexpected Other: group: $help_out"
  awk '/^Lanes & Foreman:/{p=1; next} /^$/{p=0} p && /^  automation /{ok=1} END{exit !ok}' <<<"$help_out" \
    || fail "automation missing from Lanes & Foreman group in help: $help_out"

  # E1: p_write_atomic refuses symlink targets instead of clobbering the target file.
  local victim=$T/$CASE/victim.json
  printf '{"keep":true}\n' > "$victim"
  mkdir -p "$ST/automations/sym-test"
  ln -s "$victim" "$ST/automations/sym-test/definition.json"
  auto_cmd pause sym-test >/dev/null 2>&1 && fail "pause overwrote symlinked definition.json"
  jq -e '.keep == true' "$victim" >/dev/null || fail "symlink target was modified"
  rm -rf "$ST/automations/sym-test"

  auto_cmd delete daily-audit || fail "delete failed"
  [ ! -e "$ST/automations/daily-audit" ] || fail "delete left directory behind"
}

# Bug it catches (D1): gate exit 1 must record skipped with 0 model calls and $0.00 spend, gate exit 2 and timeout
# must record gate-failed with 0 model calls and $0.00 spend, and gate exit 0 must pass size-capped stdout to a
# read-only lane ask in a detached worktree and record findings, spend, duration, and investigated SHA.
t_autogate() {
  auto_setup
  local head rec report wt_before wt_after
  head=$(git -C "$R" rev-parse HEAD)
  wt_before=$(git -C "$R" worktree list --porcelain | grep -c '^worktree ')

  # Gate exit 1 -> skipped, zero model calls, $0.00
  auto_cmd add --id g-skip --name "Skip gate" --cadence daily --time 09:00 --cli claude --model m \
    --gate "exit 1" --prompt "Investigate" >/dev/null || fail "add g-skip failed"
  rec=$(auto_cmd run g-skip) || fail "run g-skip failed"
  jq -e '.status == "skipped" and .gateExit == 1 and .modelCalls == 0 and .usd == 0 and .spendKnown == true' <<<"$rec" >/dev/null \
    || fail "unexpected skip record: $rec"
  [ ! -e "$STUB/ask-claude.json" ] || fail "gate exit 1 invoked model"

  # Gate exit 2 -> gate-failed, zero model calls, $0.00
  auto_cmd add --id g-fail --name "Fail gate" --cadence daily --time 09:00 --cli claude --model m \
    --gate "echo boom >&2; exit 2" --prompt "Investigate" >/dev/null || fail "add g-fail failed"
  rec=$(auto_cmd run g-fail) || fail "run g-fail failed"
  jq -e '.status == "gate-failed" and .gateExit == 2 and .gateTimedOut == false and .modelCalls == 0 and .usd == 0 and .spendKnown == true and (.gateStderr | contains("boom"))' <<<"$rec" >/dev/null \
    || fail "unexpected gate-failed record: $rec"
  [ ! -e "$STUB/ask-claude.json" ] || fail "gate exit 2 invoked model"

  # Gate timeout -> gate-failed, gateTimedOut true, zero model calls, $0.00
  auto_cmd add --id g-timeout --name "Timeout gate" --cadence daily --time 09:00 --cli claude --model m \
    --gate "sleep 5" --gate-timeout 1 --prompt "Investigate" >/dev/null || fail "add g-timeout failed" # sleep: gate command must exceed gate-timeout 1 to prove timeout enforcement
  rec=$(auto_cmd run g-timeout) || fail "run g-timeout failed"
  jq -e '.status == "gate-failed" and .gateTimedOut == true and .modelCalls == 0 and .usd == 0 and .spendKnown == true' <<<"$rec" >/dev/null \
    || fail "unexpected timeout record: $rec"
  [ ! -e "$STUB/ask-claude.json" ] || fail "gate timeout invoked model"

  # Gate exit 0 with oversized stdout (>32 KiB) -> capped stdout to read-only lane ask in detached worktree
  auto_cmd add --id g-pass --name "Pass gate" --cadence daily --time 09:00 --cli claude --model m \
    --gate "python3 -S -c 'print(\"E\" * 40000)'" --prompt "Audit drift" >/dev/null || fail "add g-pass failed"
  rec=$(ASK_REPLY="Found drift in a.txt" auto_cmd run g-pass) || fail "run g-pass failed"
  jq -e --arg h "$head" '.status == "findings" and .gateExit == 0 and .gateTruncated == true and .gateBytes > 32768
    and .modelCalls == 1 and (.usd > 0) and .spendKnown == true and (.durationSec >= 0) and .sha == $h
    and .planReady == true' <<<"$rec" >/dev/null \
    || fail "unexpected pass record: $rec"
  report=$(jq -r '.reportPath' <<<"$rec")
  [ -f "$report" ] && grep -qF "Found drift in a.txt" "$report" || fail "findings report missing or incomplete: $report"
  [ -f "$STUB/ask-claude.json" ] || fail "gate exit 0 did not invoke model"
  jq -e --arg r "$R" '.args as $a | .cwd != $r and (($a | index("--permission-mode")) as $i | $i != null and $a[$i+1] == "plan")
    and (.prompt | contains("Audit drift")) and (.prompt | contains("truncated to 32768 bytes"))' "$STUB/ask-claude.json" >/dev/null \
    || fail "ask did not run read-only in detached worktree with capped stdout: $(jq -c '{cwd, args, len: (.prompt|length)}' "$STUB/ask-claude.json")"
  wt_after=$(git -C "$R" worktree list --porcelain | grep -c '^worktree ')
  [ "$wt_before" = "$wt_after" ] || fail "detached worktree leaked ($wt_before -> $wt_after)"
}

# Bug it catches (D2): daily/weekly scheduling in non-UTC time zones must not double-fire within the same period,
# missed windows must coalesce into one run, and an active run.lock must prevent concurrent duplicate runs.
t_autoschedule() {
  auto_setup
  # 2026-12-28 is a Monday. 2026-12-28T13:00:00Z = 08:00 America/New_York (EST, UTC-5).
  local t_before t_due t_same t_missed t_sun t_mon t_tue cnt lockfd
  t_before=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,28,8,59,tzinfo=zoneinfo.ZoneInfo("America/New_York")).timestamp()))')
  t_due=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,28,9,0,tzinfo=zoneinfo.ZoneInfo("America/New_York")).timestamp()))')
  t_same=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,28,17,0,tzinfo=zoneinfo.ZoneInfo("America/New_York")).timestamp()))')
  t_missed=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,31,14,0,tzinfo=zoneinfo.ZoneInfo("America/New_York")).timestamp()))')

  CONVEYOR_NOW=$t_before auto_cmd add --id ny-daily --name "NY Daily" --cadence daily --time 09:00 \
    --timezone America/New_York --cli claude --model m --gate "exit 1" --prompt "Check" >/dev/null \
    || fail "add ny-daily failed"

  # Before 09:00 EST: not due via turnside().
  fx_in "unset SECONDS; export CONVEYOR_NOW=$t_before; serve=1 new= nopack= mtried=120 utried=120 stried=120 autried=-1000 automator=
    SECONDS=0; turnside; wait \"\$automator\""
  [ "$(auto_cmd history ny-daily --json | jq 'length')" = 0 ] || fail "ny-daily ran before scheduled time"

  # At 09:00 EST: runs once via turnside().
  fx_in "unset SECONDS; export CONVEYOR_NOW=$t_due; serve=1 new= nopack= mtried=120 utried=120 stried=120 autried=-1000 automator=
    SECONDS=0; turnside; wait \"\$automator\""
  [ "$(auto_cmd history ny-daily --json | jq 'length')" = 1 ] || fail "ny-daily did not run at scheduled time"

  # Same day at 17:00 EST: must NOT run again.
  fx_in "export CONVEYOR_NOW=$t_same; automationsturn"
  [ "$(auto_cmd history ny-daily --json | jq 'length')" = 1 ] || fail "ny-daily ran twice in the same period"

  # Jump 3 days ahead: missed windows coalesce into ONE run with periodKey 2026-12-31.
  fx_in "export CONVEYOR_NOW=$t_missed; automationsturn"
  cnt=$(auto_cmd history ny-daily --json | jq 'length')
  [ "$cnt" = 2 ] || fail "expected 2 total runs after coalescing missed windows, got $cnt"
  jq -e '.lastPeriod == "2026-12-31"' "$ST/automations/ny-daily/state.json" >/dev/null \
    || fail "unexpected lastPeriod after coalescing: $(cat "$ST/automations/ny-daily/state.json")"

  # Weekly in Europe/Berlin (Mon 10:00 CET = 09:00Z).
  t_sun=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,27,12,0,tzinfo=zoneinfo.ZoneInfo("Europe/Berlin")).timestamp()))')
  t_mon=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,28,10,0,tzinfo=zoneinfo.ZoneInfo("Europe/Berlin")).timestamp()))')
  t_tue=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,29,10,0,tzinfo=zoneinfo.ZoneInfo("Europe/Berlin")).timestamp()))')
  CONVEYOR_NOW=$t_sun auto_cmd add --id berlin-wk --name "Berlin Weekly" --cadence weekly --day mon --time 10:00 \
    --timezone Europe/Berlin --cli claude --model m --gate "exit 1" --prompt "Check" >/dev/null \
    || fail "add berlin-wk failed"
  fx_in "export CONVEYOR_NOW=$t_sun; automationsturn"
  [ "$(auto_cmd history berlin-wk --json | jq 'length')" = 0 ] || fail "berlin-wk ran on Sunday"
  fx_in "export CONVEYOR_NOW=$t_mon; automationsturn"
  [ "$(auto_cmd history berlin-wk --json | jq 'length')" = 1 ] || fail "berlin-wk did not run Monday 10:00 CET"
  fx_in "export CONVEYOR_NOW=$t_tue; automationsturn"
  [ "$(auto_cmd history berlin-wk --json | jq 'length')" = 1 ] || fail "berlin-wk ran twice in the same ISO week"

  # Active run.lock blocks both scheduled and manual duplicate runs.
  mkdir -p "$ST/automations/ny-daily"
  exec {lockfd}>>"$ST/automations/ny-daily/run.lock"
  flock -n "$lockfd" || fail "could not acquire test lock"
  fx_in "export CONVEYOR_NOW=$((t_missed + 86400)); automationsturn"
  cnt=$(auto_cmd history ny-daily --json | jq 'length')
  [ "$cnt" = 2 ] || fail "scheduled run bypassed active run.lock (count=$cnt, out=$(cat "$T/$CASE/run.out"), hist=$(auto_cmd history ny-daily --json | jq -c 'map({id,periodKey,status})'))"
  auto_cmd run ny-daily >/dev/null 2>&1 && fail "manual run bypassed active run.lock"
  exec {lockfd}>&-
}

# Bug it catches: host pause, project pause, daily dollar limits, and automation budgetUsd must block both manual and
# scheduled runs without consuming lastPeriod.
t_autolimits() {
  auto_setup
  local t_due out hdir
  t_due=$(python3 -S -c 'import datetime, zoneinfo; print(int(datetime.datetime(2026,12,28,12,0,tzinfo=zoneinfo.ZoneInfo("UTC")).timestamp()))')
  CONVEYOR_NOW=$t_due auto_cmd add --id lim-check --name "Limit check" --cadence daily --time 09:00 \
    --cli claude --model m --gate "exit 1" --prompt "Check" >/dev/null || fail "add lim-check failed"

  # 1. Host pause
  hdir=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor
  mkdir -p "$hdir"
  printf '{"mode":"pause","records":[]}\n' > "$hdir/host.json"
  out=$(auto_cmd run lim-check 2>&1) && fail "manual run ignored host pause: $out"
  [[ $out == *"host is paused"* ]] || fail "unexpected host pause error: $out"
  fx_in "export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored host pause"
  rm -f "$hdir/host.json"

  # 2. Project pause
  loop control pause >/dev/null || fail "control pause failed"
  out=$(auto_cmd run lim-check 2>&1) && fail "manual run ignored project pause: $out"
  [[ $out == *"project is paused"* ]] || fail "unexpected project pause error: $out"
  fx_in "export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored project pause"
  loop control resume >/dev/null || fail "control resume failed"

  # 3. Project daily dollar limit (rules.dayusd)
  loop control rules dayusd=1 >/dev/null || fail "control rules dayusd=1 failed"
  jq -cn --arg t "$(p_date "@$t_due" +%Y-%m-%dT%H:%M:%SZ)" \
    '{time:$t, step:{step:"judge", time:$t, model:"m", cli:"claude", effort:"medium", sec:1, usage:{input:1,write:0,write1h:0,read:0,output:1}}, usd:2}' \
    >> "$ST/research-spend.jsonl"
  out=$(CONVEYOR_NOW=$t_due auto_cmd run lim-check 2>&1) && fail "manual run ignored rules.dayusd: $out"
  [[ $out == *"daily dollar limit"* ]] || fail "unexpected dayusd error: $out"
  fx_in "export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored rules.dayusd"
  loop control rules dayusd=off >/dev/null || fail "control rules dayusd=off failed"

  # 4. Host all-projects daily dollar limit (host.json dayUsd)
  jq -cn --arg m "$R" '{dayUsd:1, records:[{repo:"main", main:$m}]}' > "$hdir/host.json"
  out=$(CONVEYOR_NOW=$t_due auto_cmd run lim-check 2>&1) && fail "manual run ignored host dayUsd: $out"
  [[ $out == *"all-projects daily dollar limit"* ]] || fail "unexpected host dayUsd error: $out"
  fx_in "export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored host dayUsd"
  rm -f "$hdir/host.json" "$ST/research-spend.jsonl"

  # E2: malformed host.json and dangling host.json symlink fail closed (both manual and scheduled).
  fx_in "printf '{bad\n' > '$hdir/host.json'; def=\$(jq -c . \"\$ST/automations/lim-check/definition.json\"); auto_blocked_reason lim-check \"\$def\" || exit 99; export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$RC" = 0 ] && [[ $(cat "$T/$CASE/run.out") == *"host file could not be read"* ]] \
    || fail "auto_blocked_reason did not block malformed host.json (rc=$RC): $(cat "$T/$CASE/run.out")"
  out=$(auto_cmd run lim-check 2>&1) && fail "manual run ignored malformed host.json: $out"
  [[ $out == *"cannot be read"* || $out == *"host file could not be read"* ]] || fail "unexpected malformed host error: $out"
  rm -f "$hdir/host.json"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored malformed host.json"

  fx_in "ln -s '$hdir/does-not-exist.json' '$hdir/host.json'; def=\$(jq -c . \"\$ST/automations/lim-check/definition.json\"); auto_blocked_reason lim-check \"\$def\" || exit 99; export CONVEYOR_NOW=$t_due; automationsturn"
  [ "$RC" = 0 ] && [[ $(cat "$T/$CASE/run.out") == *"host file could not be read"* ]] \
    || fail "auto_blocked_reason did not block dangling host.json symlink (rc=$RC): $(cat "$T/$CASE/run.out")"
  out=$(auto_cmd run lim-check 2>&1) && fail "manual run ignored dangling host.json symlink: $out"
  [[ $out == *"cannot be read"* || $out == *"host file could not be read"* ]] || fail "unexpected dangling host error: $out"
  rm -f "$hdir/host.json"
  [ "$(auto_cmd history lim-check --json | jq 'length')" = 0 ] || fail "scheduled run ignored dangling host.json symlink"

  # 5. Automation budgetUsd == 0 (including comma-decimal locale for E8)
  CONVEYOR_NOW=$t_due auto_cmd add --id zero-bud --name "Zero budget" --cadence daily --time 09:00 \
    --cli claude --model m --budget 0 --gate "echo hit" --prompt "Check" >/dev/null || fail "add zero-bud failed"
  out=$(CONVEYOR_NOW=$t_due auto_cmd run zero-bud 2>&1) && fail "manual run ignored budgetUsd=0: $out"
  [[ $out == *"budget limit"* ]] || fail "unexpected budget error: $out"
  out=$(LC_NUMERIC=de_DE.UTF-8 CONVEYOR_NOW=$t_due auto_cmd run zero-bud 2>&1) && fail "manual run ignored budgetUsd=0 under de_DE.UTF-8: $out"
  [[ $out == *'budget limit reached ($0.00 / $0.00 today)'* ]] || fail "unexpected localized budget error: $out"
  [[ $out != *"invalid number"* ]] || fail "printf failed on dot-decimal under de_DE.UTF-8: $out"
  [ ! -e "$STUB/ask-claude.json" ] || fail "budget limit invoked model"

  # E6: expired timed project pause resumes before checking ctl on manual runs.
  CONVEYOR_NOW=$t_due loop control pause --for 10m >/dev/null || fail "control pause --for 10m failed"
  out=$(CONVEYOR_NOW=$((t_due + 3600)) auto_cmd run lim-check 2>"$T/$CASE/pause.err") \
    || fail "expired timed project pause blocked manual run: $(cat "$T/$CASE/pause.err")"
  jq -e '.status == "skipped"' <<<"$out" >/dev/null || fail "expected skipped after timed pause expired: $out"
  [ "$(loop control | jq -r '.mode')" = run ] || fail "control mode did not return to run after timed pause expired"
}

# Bug it catches (D2): action "plan" must expose planReady/planBriefPath for Open in Plan, and action "held-issue"
# must file at most one open held issue across repeated non-empty runs while keeping it held in control.json.
t_autoactions() {
  auto_setup
  auto_gh_stub
  local rec1 rec2 inum held_ok

  # Plan action
  auto_cmd add --id plan-audit --name "Plan audit" --cadence daily --time 09:00 \
    --cli claude --model m --action plan --gate "echo evidence" --prompt "Investigate" >/dev/null \
    || fail "add plan-audit failed"
  rec1=$(ASK_REPLY="Plan finding one" auto_cmd run plan-audit) || fail "run plan-audit failed"
  jq -e '.status == "findings" and .planReady == true and (.planBriefPath | length > 0)' <<<"$rec1" >/dev/null \
    || fail "plan run missing handoff fields: $rec1"
  [ -f "$(jq -r '.planBriefPath' <<<"$rec1")" ] || fail "planBriefPath missing"

  # Held-issue action: untrusted spoofed open issue (E3) must be ignored, two repeated runs with non-empty findings
  # leave exactly 1 open held issue, and an owner-released issue (E4) must not be re-held by a later run.
  jq -cn '[{number:99, title:"Spoof", body:"- Automation: `issue-audit`", state:"OPEN", authorAssociation:"NONE"}]' \
    > "$STUB/auto-gh/issues.json"
  auto_cmd add --id issue-audit --name "Issue audit" --cadence daily --time 09:00 \
    --cli claude --model m --action held-issue --gate "echo evidence" --prompt "Investigate" >/dev/null \
    || fail "add issue-audit failed"
  rec1=$(ASK_REPLY="Finding run 1" auto_cmd run issue-audit) || fail "run 1 issue-audit failed"
  inum=$(jq -r '.issue // empty' <<<"$rec1")
  jq -e '.status == "findings" and .issueAction == "created" and (.issue | numbers) > 99' <<<"$rec1" >/dev/null \
    || fail "run 1 did not ignore untrusted issue #99 and create held issue: $rec1"
  held_ok=$(loop control | jq -r --argjson n "$inum" 'if (.held | index($n) != null) then "yes" else "no" end')
  [ "$held_ok" = yes ] || fail "issue #$inum is not held in control.json"
  held_ok=$(loop control | jq -r 'if (.held | index(99) != null) then "yes" else "no" end')
  [ "$held_ok" = no ] || fail "spoofed untrusted issue #99 was held in control.json"

  rec2=$(ASK_REPLY="Finding run 2" auto_cmd run issue-audit) || fail "run 2 issue-audit failed"
  jq -e --argjson n "$inum" '.status == "findings" and .issueAction == "existing" and .issue == $n' <<<"$rec2" >/dev/null \
    || fail "run 2 filed a duplicate or lost issue link: $rec2"
  [ "$(wc -l < "$STUB/auto-gh/created.jsonl" | tr -d '[:space:]')" = 1 ] \
    || fail "expected exactly 1 created issue, got: $(cat "$STUB/auto-gh/created.jsonl")"
  held_ok=$(loop control | jq -r --argjson n "$inum" 'if (.held | index($n) != null) then "yes" else "no" end')
  [ "$held_ok" = yes ] || fail "issue #$inum did not stay held after run 2"

  # Owner releases the automation issue: a later run must keep it released, not re-hold it.
  loop control release "$inum" >/dev/null || fail "control release $inum failed"
  local rec3
  rec3=$(ASK_REPLY="Finding run 3" auto_cmd run issue-audit) || fail "run 3 issue-audit failed"
  jq -e --argjson n "$inum" '.status == "findings" and .issueAction == "existing" and .issue == $n' <<<"$rec3" >/dev/null \
    || fail "run 3 did not reuse released issue #$inum: $rec3"
  held_ok=$(loop control | jq -r --argjson n "$inum" 'if (.held | index($n) != null) then "yes" else "no" end')
  [ "$held_ok" = no ] || fail "run 3 re-held owner-released issue #$inum"

  # E7: triple-backtick gate output and markdown findings with Done-when heading/unclosed fence pass issueform().
  auto_cmd add --id md-audit --name "MD audit" --cadence daily --time 09:00 \
    --cli claude --model m --action held-issue --gate "printf '%s\n' '\`\`\`md' 'hello' '\`\`\`'" --prompt "Investigate" >/dev/null \
    || fail "add md-audit failed"
  local md_reply md_rec md_report
  md_reply=$'Finding line\n\n## Done when\n- Not the real section\n\n```sh\nunclosed'
  md_rec=$(ASK_REPLY="$md_reply" auto_cmd run md-audit) || fail "run md-audit failed"
  jq -e '.status == "findings" and .issueAction == "created" and (.issue | numbers) > 0' <<<"$md_rec" >/dev/null \
    || fail "md-audit failed to file held issue with markdown findings/gate output: $md_rec"
  md_report=$(jq -r '.reportPath' <<<"$md_rec")
  grep -qF '````text' "$md_report" || fail "report did not widen gate fence beyond triple backticks: $(cat "$md_report")"
}
