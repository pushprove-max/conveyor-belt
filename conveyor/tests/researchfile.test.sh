#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: research-file edit and release (#3890 slice 1).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Shared fixture for research-file --serve and direct CLI tests: detached worktree, alpha origin remote, host.json,
# stubbed gh recording calls under $STUB/rf-gh.log, and optional foreign URL map in $STUB/rf-foreign.
rf_setup() {
  local bin
  setup '[]'
  bin=$STUB/rf-bin
  RF_W=$R-research
  RF_LD=$ST/lanes/research
  RF_FILER=$ST/lanes/research-filer
  RF_RL=$ST/foreman/rulings.jsonl
  RF_GHLOG=$STUB/rf-gh.log
  RF_FOREIGN=$STUB/rf-foreign
  RF_MISSING=$STUB/rf-missing
  RF_ASKLOG=$STUB/rf-ask.log
  RF_EDIT_FOREIGN=$STUB/rf-edit-foreign
  RF_GRAPHQL_FAIL=$STUB/rf-graphql-fail
  export RF_GHLOG RF_FOREIGN RF_MISSING RF_ASKLOG RF_EDIT_FOREIGN RF_GRAPHQL_FAIL
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  git -C "$R" worktree add -q --detach "$RF_W" HEAD || fail "worktree add failed"
  mkdir -p "$RF_W/reports" "$RF_LD" "$RF_FILER" "$XDG_CONFIG_HOME/conveyor" "$bin"
  echo '*' > "$RF_W/reports/.gitignore"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # stub: gh serves issue view/edit/list deterministically without touching GitHub and records every invocation.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RF_GHLOG"
case "${1:-}:${2:-}" in
  issue:view)
    n=${3:-}
    if [ -f "$RF_MISSING" ] && grep -qxF "$n" "$RF_MISSING"; then
      echo "GraphQL: Could not resolve to an Issue with the number of $n." >&2
      exit 1
    fi
    if [ -f "$RF_FOREIGN" ] && grep -qxF "$n" "$RF_FOREIGN"; then
      jq -cn --argjson n "$n" '{number:$n, url:"https://github.com/other/beta/issues/\($n)"}'
      exit 0
    fi
    jq -cn --argjson n "$n" '{number:$n, url:"https://github.com/example/alpha/issues/\($n)"}'
    ;;
  issue:edit)
    n=${3:-}
    if [ -f "$RF_EDIT_FOREIGN" ] && grep -qxF "$n" "$RF_EDIT_FOREIGN"; then
      echo "https://github.com/other/beta/issues/$n"
      exit 0
    fi
    echo "https://github.com/example/alpha/issues/$n"
    ;;
  issue:list)
    echo '[]'
    ;;
  api:graphql)
    if [ -f "$RF_GRAPHQL_FAIL" ]; then
      echo "HTTP 403: API rate limit exceeded" >&2
      exit 1
    fi
    echo '{"data":{"repository":{"nameWithOwner":"example/alpha","issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}'
    ;;
  *)
    echo "unexpected gh call: $*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$bin/gh"
  RF_PATH=$bin:$PATH
}

# Bug caught (#3890 D1): research-file --serve could not edit issues, did not enforce the 65,536-character body limit,
# did not refuse another repository's issue URL before calling gh issue edit, skipped _edited() refresh, or failed to
# log lane-research edits in the project Foreman's rulings.jsonl.
t_researchfileedit() {
  local resp big start_out
  rf_setup
  local -x PATH="$RF_PATH"
  local -x CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> \"$RF_ASKLOG\""

  # 1. {edit: 5, body: "x"} runs gh issue edit 5 --body-file ... -R example/alpha, triggers control refresh 5, and logs ruling.
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"x"}')
  jq -e '.ok == true and .out == "https://github.com/example/alpha/issues/5"' <<<"$resp" >/dev/null \
    || fail "edit 5 failed: $resp"
  grep -qE '^issue edit 5 --body-file .*/body\.[A-Za-z0-9]+ -R example/alpha$' "$RF_GHLOG" \
    || fail "missing expected gh issue edit call: $(cat "$RF_GHLOG")"
  grep -qxF 'alpha control refresh 5' "$RF_ASKLOG" \
    || fail "_edited() did not run control refresh 5: $(cat "$RF_ASKLOG" 2>/dev/null)"
  [ -s "$RF_RL" ] || fail "edit was not logged to $RF_RL"
  [ ! -e "$RF_FILER/rulings.jsonl" ] || fail "edit logged to research-filer instead of foreman rulings.jsonl"
  jq -e '.source == "lane-research" and .pick == "lane-research" and .action == "edit" and .issues == [5] and (.id | test("^r-[0-9]{8}-[0-9]{6}-lr-[0-9a-f]{6}$"))' "$RF_RL" >/dev/null \
    || fail "unexpected edit ruling row: $(cat "$RF_RL")"

  # 2. Foreign issue URL from gh issue view is refused before gh issue edit runs, with no new ruling logged.
  : > "$RF_GHLOG"; : > "$RF_RL"
  echo 5 > "$RF_FOREIGN"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"x"}')
  jq -e '.ok == false and (.out | contains("other/beta"))' <<<"$resp" >/dev/null \
    || fail "foreign edit 5 was not refused: $resp"
  ! grep -q '^issue edit ' "$RF_GHLOG" || fail "gh issue edit ran for foreign issue: $(cat "$RF_GHLOG")"
  [ ! -s "$RF_RL" ] || fail "refused foreign edit logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_FOREIGN"

  # 2b. Transferred/foreign URL returned by gh issue edit itself is also refused with no ruling logged.
  : > "$RF_GHLOG"; : > "$RF_RL"
  echo 5 > "$RF_EDIT_FOREIGN"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"x"}')
  jq -e '.ok == false and (.out | contains("other/beta"))' <<<"$resp" >/dev/null \
    || fail "foreign URL from gh issue edit was not refused: $resp"
  [ ! -s "$RF_RL" ] || fail "refused foreign gh issue edit logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_EDIT_FOREIGN"

  # 3. Direct CLI --edit 5 --title "New title" sends title + body and passes GH_REPO override ignored (-R example/alpha).
  : > "$RF_GHLOG"; : > "$RF_RL"
  resp=$(cd "$RF_W" && GH_REPO=other/evil CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --edit 5 --title "New title" <<<'updated body' 2>&1) \
    || fail "direct --edit with --title failed: $resp"
  grep -qE '^issue edit 5 --title New title --body-file .*/body\.[A-Za-z0-9]+ -R example/alpha$' "$RF_GHLOG" \
    || fail "missing expected gh issue edit with --title: $(cat "$RF_GHLOG")"
  jq -e '.source == "lane-research" and .action == "edit" and .issues == [5]' "$RF_RL" >/dev/null \
    || fail "direct --edit ruling missing: $(cat "$RF_RL")"

  # 4. Empty, whitespace-only, and >65,536-character bodies are refused before gh runs (E1).
  : > "$RF_GHLOG"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"title":"Better title","body":""}')
  jq -e '.ok == false and (.out | contains("empty or missing body"))' <<<"$resp" >/dev/null \
    || fail "empty body was not refused: $resp"
  [ ! -s "$RF_GHLOG" ] || fail "gh ran despite empty body: $(cat "$RF_GHLOG")"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"   \n"}')
  jq -e '.ok == false and (.out | contains("empty or missing body"))' <<<"$resp" >/dev/null \
    || fail "whitespace-only body was not refused: $resp"
  [ ! -s "$RF_GHLOG" ] || fail "gh ran despite whitespace-only body: $(cat "$RF_GHLOG")"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --edit 5 --title "Better title" < /dev/null 2>&1) \
    && fail "direct --edit with empty stdin unexpectedly succeeded: $resp"
  [[ $resp == *'not edited:'*'empty or missing body'* ]] || fail "unexpected empty-stdin error: $resp"
  [ ! -s "$RF_GHLOG" ] || fail "gh ran despite empty stdin: $(cat "$RF_GHLOG")"
  big=$(python3 -c 'import json; print(json.dumps({"edit": 5, "body": "a" * 65537}))')
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<"$big")
  jq -e '.ok == false and (.out | contains("65536"))' <<<"$resp" >/dev/null \
    || fail "body over 65,536 chars was not refused: $resp"
  [ ! -s "$RF_GHLOG" ] || fail "gh ran despite oversized body: $(cat "$RF_GHLOG")"

  # 5. When edit succeeds but ruling log write fails (invalid rulingPrefix), CLI does not say "not edited" (E3).
  : > "$RF_GHLOG"; : > "$RF_RL"
  jq -cn --arg m "$R" '{rulingPrefix:"r-1", records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --edit 5 <<<'body' 2>&1) \
    && fail "direct --edit with invalid rulingPrefix unexpectedly succeeded: $resp"
  [[ $resp == *'edited #5, but not logged in rulings.jsonl:'* && $resp != *'not edited'* ]] \
    || fail "edit log-failure message contradicted what happened: $resp"
  grep -q '^issue edit 5 ' "$RF_GHLOG" || fail "gh issue edit did not run before log failure: $(cat "$RF_GHLOG")"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"

  # 6. research.sh start names both --edit and --release commands.
  start_out=$(CONVEYOR_RESEARCH_CLI=claude bash "$SRC/lanes/research.sh" start <<<'{"source":"compact"}')
  [[ $start_out == *'research-file --edit <issue>'* && $start_out == *'research-file --release <issue>...'* ]] \
    || fail "start text missing edit or release command: $start_out"
}

# Bug caught (#3890 D2): research-file --serve could not release held issues in the worktree's control record, did not
# enforce the 20-issue cap, did not refuse missing or foreign issues before calling control release, or failed to log
# lane-research releases in rulings.jsonl.
t_researchfilerelease() {
  local resp nums21
  rf_setup
  local -x PATH="$RF_PATH"
  jq '.held = [5, 6, 7]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"

  # 1. {release: [5, 6]} releases both in the worktree's record and logs source lane-research with [5, 6].
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5,6]}')
  jq -e '.ok == true' <<<"$resp" >/dev/null || fail "release [5, 6] failed: $resp"
  jq -e '.held == [7] and (.startSeen | index(5) != null and index(6) != null)' "$ST/control.json" >/dev/null \
    || fail "control.json after release [5, 6] wrong: $(cat "$ST/control.json")"
  [ -s "$RF_RL" ] || fail "release was not logged to $RF_RL"
  jq -e '.source == "lane-research" and .pick == "lane-research" and .action == "release" and .issues == [5, 6] and (.id | test("^r-[0-9]{8}-[0-9]{6}-lr-[0-9a-f]{6}$"))' "$RF_RL" >/dev/null \
    || fail "unexpected release ruling row: $(cat "$RF_RL")"

  # 2. 21 issue numbers are refused with ok false, leaving #7 held.
  : > "$RF_RL"
  nums21=$(jq -cn '[range(1; 22)] | {release: .}')
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<"$nums21")
  jq -e '.ok == false and (.out | contains("20"))' <<<"$resp" >/dev/null \
    || fail "21 numbers were not refused: $resp"
  jq -e '.held == [7]' "$ST/control.json" >/dev/null || fail "control.json changed after 21-issue refusal"
  [ ! -s "$RF_RL" ] || fail "refused 21-issue release logged a ruling"

  # 3. Missing or foreign issue is refused without releasing anything.
  echo 99 > "$RF_MISSING"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[7,99]}')
  jq -e '.ok == false and (.out | contains("99"))' <<<"$resp" >/dev/null \
    || fail "missing issue 99 was not refused: $resp"
  jq -e '.held == [7]' "$ST/control.json" >/dev/null || fail "control.json changed on missing issue 99"
  rm -f "$RF_MISSING"

  echo 7 > "$RF_FOREIGN"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[7]}')
  jq -e '.ok == false and (.out | contains("other/beta"))' <<<"$resp" >/dev/null \
    || fail "foreign issue 7 was not refused: $resp"
  jq -e '.held == [7]' "$ST/control.json" >/dev/null || fail "control.json changed on foreign issue 7"
  rm -f "$RF_FOREIGN"

  # 4. Direct CLI --release 7 releases #7 and logs the ruling.
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 7 2>&1) || fail "direct --release 7 failed: $resp"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "direct --release 7 left #7 held: $(cat "$ST/control.json")"
  jq -e '.source == "lane-research" and .action == "release" and .issues == [7]' "$RF_RL" >/dev/null \
    || fail "direct --release 7 ruling missing: $(cat "$RF_RL")"

  # 5. When release succeeds but ruling log write fails (invalid rulingPrefix), CLI does not say "not released" (E3).
  jq '.held = [7]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"
  jq -cn --arg m "$R" '{rulingPrefix:"r-1", records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 7 2>&1) \
    && fail "direct --release with invalid rulingPrefix unexpectedly succeeded: $resp"
  [[ $resp == *'released 7, but not logged in rulings.jsonl:'* && $resp != *'not released'* ]] \
    || fail "release log-failure message contradicted what happened: $resp"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "issue 7 should still be released: $(cat "$ST/control.json")"
}

# Bug caught (follow-up of #3890): research-file edit1 skipped log_ruling when gh issue edit exited 0 and the
# post-edit filed hook returned a block reason (for example, control refresh failing in openissues).
t_researchfileeditrefreshfail() {
  local resp
  rf_setup
  local -x PATH="$RF_PATH"
  echo 1 > "$RF_GRAPHQL_FAIL"

  # 1. Exact proof input: gh issue edit exits 0, real control refresh 5 fails in openissues, filed returns block reason.
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"x"}')
  jq -e '.ok == false and .done == true and (.out | contains("Cannot check the release of example/alpha#5."))' <<<"$resp" >/dev/null \
    || fail "expected block reason with done true: $resp"
  grep -qE '^issue edit 5 --body-file .*/body\.[A-Za-z0-9]+ -R example/alpha$' "$RF_GHLOG" \
    || fail "missing expected gh issue edit call: $(cat "$RF_GHLOG")"
  [ -s "$RF_RL" ] || fail "edit was not logged to $RF_RL when filed hook failed"
  jq -e '.source == "lane-research" and .pick == "lane-research" and .action == "edit" and .issues == [5]' "$RF_RL" >/dev/null \
    || fail "unexpected edit ruling row after filed hook failure: $(cat "$RF_RL")"

  # 2. Combined failure: when filed hook returns a block reason AND log_ruling fails, both are reported with done true.
  : > "$RF_GHLOG"; : > "$RF_RL"
  jq -cn --arg m "$R" '{rulingPrefix:"r-1", records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --edit 5 <<<'x' 2>&1) \
    && fail "direct --edit with refresh and log failure unexpectedly succeeded: $resp"
  [[ $resp == *'edited #5, but not logged in rulings.jsonl:'* && $resp == *'Cannot check the release of example/alpha#5.'* && $resp != *'not edited'* ]] \
    || fail "combined refresh+log failure message lost a reason or contradicted what happened: $resp"
  grep -q '^issue edit 5 ' "$RF_GHLOG" || fail "gh issue edit did not run before combined failure: $(cat "$RF_GHLOG")"
}
