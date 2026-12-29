#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: research-file view, edit and release.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Shared fixture for research-file --serve and direct CLI tests: detached worktree, alpha origin remote, host.json,
# stubbed gh recording calls under $STUB/rf-gh.log, and optional foreign URL map in $STUB/rf-foreign.
rf_setup() {
  local bin issues
  # Both release cases need open issues when control checks the local release.
  issues=$(jq -cn '[range(5;8) | {number:., title:"Task", body:"Details", labels:[{name:"bug"}]}]') || fail "seed open issues"
  setup "$issues"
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
    jq -cn --argjson n "$n" '{number:$n, url:"https://github.com/example/alpha/issues/\($n)",
      title:"Task", state:"OPEN", labels:[{name:"bug"}], body:"Details", comments:[{body:"One"},{body:"Two"}]}'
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
    exec "$STUB/gh" "$@"
    ;;
  api:graphql)
    if [ -f "$RF_GRAPHQL_FAIL" ]; then
      echo "HTTP 403: API rate limit exceeded" >&2
      exit 1
    fi
    exec "$STUB/gh" "$@"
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

  # A view must read the full project thread even with a foreign GH_REPO, and reject a transferred issue below.
  resp=$(cd "$RF_W" && GH_REPO=other/evil CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD bash "$SRC/lanes/research-file" --view 5) || fail "view 5 failed: $resp"
  grep -qxF 'issue view 5 -R example/alpha --json number,url,title,state,labels,body,comments' "$RF_GHLOG" || fail "wrong view request: $(cat "$RF_GHLOG")"
  jq -e '[.title,.state,.labels[].name,.body,.comments[].body] == ["Task","OPEN","bug","Details","One","Two"]' <<<"$resp" >/dev/null || fail "incomplete view: $resp"

  # 1. A body edit runs gh issue edit 5 --body-file ... -R example/alpha, triggers control refresh 5, and logs ruling.
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"Benefit: edit\n## Done when\n- Body changes."}')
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
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD bash "$SRC/lanes/research-file" --view 5 2>&1) && fail "foreign view succeeded: $resp"
  [[ $resp == *'not issue #5 of example/alpha'* ]] || fail "wrong foreign view refusal: $resp"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"Benefit: edit\n## Done when\n- Body changes."}')
  jq -e '.ok == false and (.out | contains("other/beta"))' <<<"$resp" >/dev/null \
    || fail "foreign edit 5 was not refused: $resp"
  ! grep -q '^issue edit ' "$RF_GHLOG" || fail "gh issue edit ran for foreign issue: $(cat "$RF_GHLOG")"
  [ ! -s "$RF_RL" ] || fail "refused foreign edit logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_FOREIGN"

  # 2b. Transferred/foreign URL returned by gh issue edit itself is also refused with no ruling logged.
  : > "$RF_GHLOG"; : > "$RF_RL"
  echo 5 > "$RF_EDIT_FOREIGN"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"Benefit: edit\n## Done when\n- Body changes."}')
  jq -e '.ok == false and (.out | contains("other/beta"))' <<<"$resp" >/dev/null \
    || fail "foreign URL from gh issue edit was not refused: $resp"
  [ ! -s "$RF_RL" ] || fail "refused foreign gh issue edit logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_EDIT_FOREIGN"

  # 3. Direct CLI --edit 5 --title "New title" sends title + body and passes GH_REPO override ignored (-R example/alpha).
  : > "$RF_GHLOG"; : > "$RF_RL"
  resp=$(cd "$RF_W" && GH_REPO=other/evil CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --edit 5 --title "New title" <<<$'Benefit: edit\n## Done when\n- Body changes.' 2>&1) \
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
    || fail "title-only edit failed: $resp"
  grep -qxF 'issue edit 5 --title Better title -R example/alpha' "$RF_GHLOG" || fail "title-only edit replaced the body"
  : > "$RF_GHLOG"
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
    bash "$SRC/lanes/research-file" --edit 5 <<<$'Benefit: edit\n## Done when\n- Body changes.' 2>&1) \
    && fail "direct --edit with invalid rulingPrefix unexpectedly succeeded: $resp"
  [[ $resp == *'edited #5, but not logged in rulings.jsonl:'* && $resp != *'not edited'* ]] \
    || fail "edit log-failure message contradicted what happened: $resp"
  grep -q '^issue edit 5 ' "$RF_GHLOG" || fail "gh issue edit did not run before log failure: $(cat "$RF_GHLOG")"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"

  # 6. research.sh start tells the lane how to read and change issues.
  start_out=$(CONVEYOR_RESEARCH_CLI=claude bash "$SRC/lanes/research.sh" start <<<'{"source":"compact"}')
  [[ $start_out == *'Read an issue'*'research-file --view <issue>'* ]] || fail "start text missing issue read: $start_out"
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
    bash "$SRC/lanes/research-file" --serve <<<'{"edit":5,"body":"Benefit: edit\n## Done when\n- Body changes."}')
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
    bash "$SRC/lanes/research-file" --edit 5 <<<$'Benefit: edit\n## Done when\n- Body changes.' 2>&1) \
    && fail "direct --edit with refresh and log failure unexpectedly succeeded: $resp"
  [[ $resp == *'edited #5, but not logged in rulings.jsonl:'* && $resp == *'Cannot check the release of example/alpha#5.'* && $resp != *'not edited'* ]] \
    || fail "combined refresh+log failure message lost a reason or contradicted what happened: $resp"
  grep -q '^issue edit 5 ' "$RF_GHLOG" || fail "gh issue edit did not run before combined failure: $(cat "$RF_GHLOG")"
}

# Shared ssh stub setup for remote research-file --release cases; records invocations under $RF_SSHLOG.
rf_ssh_setup() {
  local sshbin
  rf_setup
  sshbin=$STUB/rf-ssh-bin
  RF_SSHLOG=$STUB/rf-ssh.log
  RF_SSH_URL=$STUB/rf-ssh-url
  RF_SSH_RC=$STUB/rf-ssh-rc
  RF_SSH_OUT=$STUB/rf-ssh-out
  RF_HOSTF=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$sshbin"
  export RF_SSHLOG RF_SSH_URL RF_SSH_RC RF_SSH_OUT
  # stub: ssh simulates remote host_slug and control release without network access.
  cat > "$sshbin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RF_SSHLOG"
cmd=${@: -1}
if [[ $cmd == *' auto rulings' ]]; then
  cat > "$RF_SSHLOG.answers"
  exit $?
fi
if [[ $cmd == *' control release 5 6' && -n ${RF_EXPECT_ANSWER:-} ]]; then
  # The remote release reads the answer on arrival, even when the profile has not changed.
  jq -se 'any(.[]; .id == "pick" and .answer == "#5")' "$RF_SSHLOG.answers" >/dev/null || exit 1
fi
if [[ $cmd == *'git remote get-url'* ]]; then
  [ -f "$RF_SSH_URL" ] && cat "$RF_SSH_URL" || echo "https://github.com/example/alpha.git"
  exit 0
fi
if [ -f "$RF_SSH_OUT" ]; then cat "$RF_SSH_OUT"; fi
rc=$([ -f "$RF_SSH_RC" ] && cat "$RF_SSH_RC" || echo 0)
exit "$rc"
EOF
  chmod +x "$sshbin/ssh"
  RF_SSH_PATH=$sshbin:$RF_PATH
  jq '.held = [5, 6, 7]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"
}

# Bug caught (#3933): research-file --release always ran control release against the local checkout instead of routing
# through host.json's ssh target and matching remote record main, silently leaving issues held on the build host while
# logging a release ruling.
t_researchfileremoterelease() {
  local resp
  rf_ssh_setup
  local -x PATH="$RF_SSH_PATH"

  # 1. Remote release via stubbed ssh matches record by remote slug (even under a different record name), passes
  #    BatchMode/ConnectTimeout and remote CONVEYOR_MAIN, returns remote output, leaves local control.json held, and logs ruling.
  : > "$RF_SSHLOG"
  echo "remote released #5 #6" > "$RF_SSH_OUT"
  jq -cn '{ssh:"build.example.com", records:[{repo:"alpha-prod", main:"/remote/alpha"}]}' > "$RF_HOSTF"
  mkdir -p "${RF_RL%/*}"
  echo '{"id":"pick","source":"ask","question":"Which issues may I build?","answer":"#5","pick":"option"}' > "$RF_RL"
  resp=$(cd "$RF_W" && RF_EXPECT_ANSWER=1 \
    CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5,6]}')
  jq -e '.ok == true and .out == "remote released #5 #6"' <<<"$resp" >/dev/null \
    || fail "remote release via ssh failed: $resp"
  grep -qE '^-o BatchMode=yes -o ConnectTimeout=5 build\.example\.com .*CONVEYOR_MAIN=.*/remote/alpha.* control release 5 6$' "$RF_SSHLOG" \
    || fail "ssh was not called with expected remote release command: $(cat "$RF_SSHLOG")"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null \
    || fail "remote release mutated local control.json: $(cat "$ST/control.json")"
  jq -e '.source == "lane-research" and .action == "release" and .issues == [5, 6]' "$RF_RL" >/dev/null \
    || fail "remote release ruling missing: $(cat "$RF_RL")"

  # 2. Remote release via CONVEYOR_FOREMAN_ASK seam passes remote repo, remote main, and command, leaving local untouched.
  : > "$RF_ASKLOG"; : > "$RF_RL"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    CONVEYOR_FOREMAN_ASK="printf '%s\t%s\t%s\n' \"\$CONVEYOR_REPO\" \"\$CONVEYOR_MAIN\" \"\$CONVEYOR_CMD\" >> \"$RF_ASKLOG\"; echo seam-ok" \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[7]}')
  jq -e '.ok == true and .out == "seam-ok"' <<<"$resp" >/dev/null \
    || fail "remote release via ask seam failed: $resp"
  grep -qxF $'alpha-prod\t/remote/alpha\tcontrol release 7' "$RF_ASKLOG" \
    || fail "ask seam did not receive remote repo/main/cmd: $(cat "$RF_ASKLOG")"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null \
    || fail "ask-seam remote release mutated local control.json"
  jq -e '.source == "lane-research" and .action == "release" and .issues == [7]' "$RF_RL" >/dev/null \
    || fail "ask-seam remote release ruling missing: $(cat "$RF_RL")"

  # 3. Missing host.json still runs local release against the local checkout.
  : > "$RF_SSHLOG"; : > "$RF_RL"
  rm -f "$RF_HOSTF" "$RF_SSH_URL"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5]}')
  jq -e '.ok == true' <<<"$resp" >/dev/null || fail "local release without host.json failed: $resp"
  [ ! -s "$RF_SSHLOG" ] || fail "ssh ran with no host.json: $(cat "$RF_SSHLOG")"
  jq -e '.held == [6, 7]' "$ST/control.json" >/dev/null || fail "local release without host.json wrong: $(cat "$ST/control.json")"
  jq -e '.source == "lane-research" and .action == "release" and .issues == [5]' "$RF_RL" >/dev/null \
    || fail "local release ruling missing: $(cat "$RF_RL")"
}

# Bug caught (#3933): research-file --release could fall back to local control.json or log a release ruling when the
# remote control release fails, host.json is malformed or has an invalid ssh target, records is missing, or the remote
# record points at a different repository owner.
t_researchfileremotereleasebad() {
  local resp
  rf_ssh_setup
  local -x PATH="$RF_SSH_PATH"

  # 1. Remote control release failure returns ok false with remote output, leaves local held, and logs no ruling.
  jq -cn '{ssh:"build.example.com", records:[{repo:"alpha-prod", main:"/remote/alpha"}]}' > "$RF_HOSTF"
  echo "remote error: locked" > "$RF_SSH_OUT"
  echo 1 > "$RF_SSH_RC"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 2>&1) \
    && fail "remote release failure unexpectedly succeeded: $resp"
  [[ $resp == *'remote error: locked'* ]] || fail "remote failure output missing: $resp"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null || fail "failed remote release mutated local control.json"
  [ ! -s "$RF_RL" ] || fail "failed remote release logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_SSH_RC" "$RF_SSH_OUT"

  # 2. Invalid ssh target fails before gh/ssh without falling back to local or logging a ruling.
  : > "$RF_SSHLOG"; : > "$RF_GHLOG"
  jq -cn '{ssh:"-oProxyCommand=bad", records:[{repo:"alpha", main:"/remote/alpha"}]}' > "$RF_HOSTF"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 2>&1) \
    && fail "invalid ssh target unexpectedly succeeded: $resp"
  [[ $resp == *'ssh'* && $resp == *'host.json'* ]] || fail "invalid ssh error unclear: $resp"
  [ ! -s "$RF_SSHLOG" ] || fail "ssh ran despite invalid ssh target: $(cat "$RF_SSHLOG")"
  [ ! -s "$RF_GHLOG" ] || fail "gh ran despite invalid ssh target: $(cat "$RF_GHLOG")"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null || fail "invalid ssh mutated local control.json"
  [ ! -s "$RF_RL" ] || fail "invalid ssh logged a ruling: $(cat "$RF_RL")"

  # 3. Malformed host.json fails without falling back to local or logging a ruling.
  : > "$RF_SSHLOG"
  printf '{broken\n' > "$RF_HOSTF"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5]}')
  jq -e '.ok == false and (.out | contains("host.json"))' <<<"$resp" >/dev/null \
    || fail "malformed host.json was not refused: $resp"
  [ ! -s "$RF_SSHLOG" ] || fail "ssh ran despite malformed host.json"
  [ ! -s "$RF_RL" ] || fail "malformed host.json logged a ruling"

  # 4. Remote host with no records key refuses rather than sending the local checkout path over ssh.
  : > "$RF_SSHLOG"
  jq -cn '{ssh:"build.example.com"}' > "$RF_HOSTF"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5]}')
  jq -e '.ok == false and (.out | contains("no record"))' <<<"$resp" >/dev/null \
    || fail "missing records key was not refused: $resp"
  [ ! -s "$RF_SSHLOG" ] || fail "ssh ran despite missing records key: $(cat "$RF_SSHLOG")"
  [ ! -s "$RF_RL" ] || fail "missing records key logged a ruling"

  # 5. Record with same repo name but different owner on remote host is refused without calling control release.
  : > "$RF_SSHLOG"
  echo "https://github.com/other/alpha.git" > "$RF_SSH_URL"
  jq -cn '{ssh:"build.example.com", records:[{repo:"alpha", main:"/remote/other"}]}' > "$RF_HOSTF"
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5]}')
  jq -e '.ok == false and (.out | contains("no record"))' <<<"$resp" >/dev/null \
    || fail "wrong-owner remote record was not refused: $resp"
  ! grep -q 'control release' "$RF_SSHLOG" || fail "control release ran for wrong-owner record: $(cat "$RF_SSHLOG")"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null || fail "wrong-owner record mutated local control.json"
  [ ! -s "$RF_RL" ] || fail "wrong-owner record logged a ruling"
}

# Bug caught (#3933 E1): a remote control release stopped at the 45 s ask limit (exit 124/137), disconnected over ssh
# (exit 255), or exiting non-zero with empty output printed an empty reason and falsely said "not released" when the
# build host may still have released the issue.
t_researchfileremotereleaseuncertain() {
  local resp
  rf_ssh_setup
  local -x PATH="$RF_SSH_PATH"
  rm -f "$RF_SSH_URL"
  jq -cn '{ssh:"build.example.com", records:[{repo:"alpha-prod", main:"/remote/alpha"}]}' > "$RF_HOSTF"

  # 1. Exit 124 with empty output (e.g. ask limit while waiting on lock): CLI omits "not released", names limit/host/issues.
  : > "$RF_SSH_OUT"
  echo 124 > "$RF_SSH_RC"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 6 2>&1) \
    && fail "remote release timeout unexpectedly succeeded: $resp"
  [[ $resp != *'not released'* ]] || fail "timeout falsely said not released: $resp"
  [[ $resp == *'45-second limit'* && $resp == *'exit 124'* && $resp == *'check #5 #6 on build.example.com before trying again'* ]] \
    || fail "timeout message unclear: $resp"
  jq -e '.held == [5, 6, 7]' "$ST/control.json" >/dev/null || fail "timeout mutated local control.json"
  [ ! -s "$RF_RL" ] || fail "timeout logged a ruling: $(cat "$RF_RL")"

  # 2. Serve protocol marks uncertain outcomes with unknown: true (not done: true).
  resp=$(cd "$RF_W" && CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$RF_FILER \
    bash "$SRC/lanes/research-file" --serve <<<'{"release":[5]}')
  jq -e '.ok == false and .unknown == true and (has("done") | not) and (.out | contains("45-second limit"))' <<<"$resp" >/dev/null \
    || fail "serve timeout reply wrong: $resp"

  # 3. Exit 137 with partial output keeps the partial output while still naming the limit and warning to check first.
  echo "waiting for lock" > "$RF_SSH_OUT"
  echo 137 > "$RF_SSH_RC"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 2>&1) \
    && fail "remote release SIGKILL unexpectedly succeeded: $resp"
  [[ $resp != *'not released'* && $resp == *'45-second limit'* && $resp == *'exit 137'* \
    && $resp == *'check #5 on build.example.com before trying again: waiting for lock'* ]] \
    || fail "exit 137 message wrong: $resp"

  # 4. Exit 255 with empty output reports lost ssh connection and warns to check the host before retrying.
  : > "$RF_SSH_OUT"
  echo 255 > "$RF_SSH_RC"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 2>&1) \
    && fail "remote release ssh disconnect unexpectedly succeeded: $resp"
  [[ $resp != *'not released'* && $resp == *'lost its ssh connection'* && $resp == *'exit 255'* \
    && $resp == *'check #5 on build.example.com before trying again'* ]] \
    || fail "exit 255 message wrong: $resp"

  # 5. Non-zero exit with whitespace-only output reports empty output and warns to check the host before retrying.
  printf '  \n\t ' > "$RF_SSH_OUT"
  echo 1 > "$RF_SSH_RC"
  resp=$(cd "$RF_W" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$RF_LD \
    bash "$SRC/lanes/research-file" --release 5 2>&1) \
    && fail "remote release empty failure unexpectedly succeeded: $resp"
  [[ $resp != *'not released'* && $resp == *'printed nothing (exit 1)'* \
    && $resp == *'check #5 on build.example.com before trying again'* ]] \
    || fail "empty exit 1 message wrong: $resp"
  [ ! -s "$RF_RL" ] || fail "uncertain remote releases logged a ruling: $(cat "$RF_RL")"
  rm -f "$RF_SSH_RC" "$RF_SSH_OUT"
}

# Bug caught (#3972): on macOS, research-file and research-ask ran under bash 3.2 (whose here-strings fail with
# "Operation not permitted" under research-bash), and research-file turned unreadable answers into "not filed held:".
t_researchfileoldbash() {
  local d=$T/$CASE oldenv fakebin newbin real_test real_bash reqlog reexeclog replyfile f spid out rc bad
  mkdir -p "$d/ob-fake" "$d/ob-new"
  fakebin=$d/ob-fake
  newbin=$d/ob-new
  oldenv=$d/ob-env.sh
  reqlog=$d/ob-reqs.jsonl
  reexeclog=$d/ob-reexec.log
  replyfile=$d/ob-reply.txt
  real_test=$(type -P '[') || fail "external [ command not found"
  real_bash=$BASH

  # Stand-in for an old bash: disable builtin [ via BASH_ENV and fail only p_bashok 5.1's version checks so the real
  # portable.sh p_bash re-execs into newbin/bash, which clears BASH_ENV and restores PATH before exec'ing real_bash.
  cat > "$fakebin/[" <<EOF
#!/bin/sh
case "\$1:\$2:\$3:\$#" in
  "${BASH_VERSINFO[0]}:-gt:5:4"|"${BASH_VERSINFO[1]}:-ge:1:4") exit 1 ;;
esac
exec "$real_test" "\$@"
EOF
  cat > "$newbin/bash" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$reexeclog"
unset BASH_ENV
export PATH="$PATH"
exec "$real_bash" "\$@"
EOF
  cat > "$oldenv" <<EOF
enable -n [
PATH="$fakebin:$newbin:\$PATH"
EOF
  chmod +x "$fakebin/[" "$newbin/bash"

  # Mock fd 7/6 broker recording each request line and replying with the current line in $replyfile.
  f=$(mktemp -d) && mkfifo "$f/q" "$f/a" || fail "mkfifo failed"
  (
    while IFS= read -r line; do
      printf '%s\n' "$line" >> "$reqlog"
      cat "$replyfile"
      printf '\n'
    done
  ) < "$f/q" > "$f/a" &
  spid=$!
  exec 7>"$f/q" 6<"$f/a"
  rm -rf "$f"

  # 1. research-file re-execs once into the newer bash, sends its request once with stdin intact, and prints .out.
  : > "$reqlog"; : > "$reexeclog"
  printf '%s' '{"ok":true,"out":"https://github.com/example/alpha/issues/99"}' > "$replyfile"
  out=$(BASH_ENV=$oldenv PATH=$newbin:$PATH "$real_bash" "$SRC/lanes/research-file" "Old bash issue" <<<'body line' 2>&1) || rc=$?
  [ "${rc:-0}" = 0 ] || fail "research-file under old bash failed (rc=${rc:-0}): $out"
  [ "$out" = "https://github.com/example/alpha/issues/99" ] || fail "unexpected research-file output: $out"
  [ "$(wc -l < "$reexeclog" | tr -d ' ')" = 1 ] || fail "expected 1 re-exec for research-file, got: $(cat "$reexeclog")"
  grep -qxF "$SRC/lanes/research-file Old bash issue" "$reexeclog" || fail "unexpected re-exec args: $(cat "$reexeclog")"
  [ "$(wc -l < "$reqlog" | tr -d ' ')" = 1 ] || fail "expected 1 request for research-file, got: $(cat "$reqlog")"
  jq -e '.title == "Old bash issue" and .body == "body line\n"' "$reqlog" >/dev/null || fail "bad request sent: $(cat "$reqlog")"

  # 2. research-ask re-execs once into the newer bash with its args and stdin prompt intact.
  : > "$reqlog"; : > "$reexeclog"; unset rc
  printf '%s' '{"ok":true,"rc":0,"stdout":"codex ok\n","stderr":""}' > "$replyfile"
  out=$(BASH_ENV=$oldenv PATH=$newbin:$PATH "$real_bash" "$SRC/lanes/research-ask" --cli codex --model cx-rev <<<'review prompt' 2>&1) || rc=$?
  [ "${rc:-0}" = 0 ] || fail "research-ask under old bash failed (rc=${rc:-0}): $out"
  [ "$out" = "codex ok" ] || fail "unexpected research-ask output: $out"
  [ "$(wc -l < "$reexeclog" | tr -d ' ')" = 1 ] || fail "expected 1 re-exec for research-ask, got: $(cat "$reexeclog")"
  grep -qxF "$SRC/lanes/research-ask --cli codex --model cx-rev" "$reexeclog" || fail "unexpected ask re-exec args: $(cat "$reexeclog")"
  [ "$(wc -l < "$reqlog" | tr -d ' ')" = 1 ] || fail "expected 1 request for research-ask, got: $(cat "$reqlog")"
  jq -e '.ask.cli == "codex" and .ask.model == "cx-rev" and .ask.prompt == "review prompt\n"' "$reqlog" >/dev/null || fail "bad ask request: $(cat "$reqlog")"

  # 3. Unreadable answers exit 1, warn that the request may have been done, and never print "not filed held".
  for bad in '' 'not json' '{}' '{"ok":true}' '{"ok":"yes","out":"x"}' '{"ok":true,"out":123}' '{"ok":true,"out":"a"}{"ok":false,"out":"b"}'; do
    unset rc
    printf '%s' "$bad" > "$replyfile"
    out=$("$real_bash" "$SRC/lanes/research-file" "Held issue" <<<'body' 2>&1) || rc=$?
    [ "${rc:-0}" = 1 ] || fail "unreadable answer '$bad' exited ${rc:-0}: $out"
    [[ $out != *'not filed held'* ]] || fail "unreadable answer '$bad' falsely printed not filed held: $out"
    [[ $out == *'could not be read'* && $out == *'may have been done'* ]] || fail "unreadable answer '$bad' message unclear: $out"
  done

  exec 7>&- 6<&-
  wait "$spid" 2>/dev/null || true
}

# Bug caught (E6): research-file ran plain gh for issue view/edit/create instead of the project's tracker.authRef token.
t_researchfileauthref() {
  local saved='ghp_rf_saved_1111' bad='ghp_rf_bad_2222' resp
  rf_setup
  printf '%s\n' "$saved" | env -u CONVEYOR_MAIN bash "$SRC/conveyor.sh" tracker auth set rf-good --type github --method token --token-stdin >/dev/null || fail "set rf-good failed"
  printf '%s\n' "$bad" | env -u CONVEYOR_MAIN bash "$SRC/conveyor.sh" tracker auth set rf-bad --type github --method token --token-stdin >/dev/null || fail "set rf-bad failed"
  . "$SRC/tests/helpers/research.sh"
  rf_auth_stub || fail "research auth stub"
  local -x PATH="$RF_PATH" CONVEYOR_FOREMAN_ASK='case $CONVEYOR_CMD in control) echo "{\"start\":\"queue\"}" ;; "control adopt"*) echo "{\"held\":[9]}" ;; "plugin-issue --judge") echo "project: ok" ;; esac'
  # An inherited builder home must not override the research lane's auth store.
  local -x CONVEYOR_OC_CONFIG_HOME=$STUB/other-config CLAUDE_PROJECT_DIR=$STUB/build
  local -x CONVEYOR_RESEARCH_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
  local -x XDG_CONFIG_HOME=$STUB/research.ochome
  mkdir "$XDG_CONFIG_HOME" && ln -s "$CONVEYOR_RESEARCH_CONFIG_HOME/conveyor" "$XDG_CONFIG_HOME/conveyor" || fail "research config link"
  jq '.tracker = {type: "github", repo: "example/alpha", authRef: "rf-good"}' "$R/.conveyor/project.json" > "$R/.conveyor/project.json.tmp" && mv "$R/.conveyor/project.json.tmp" "$R/.conveyor/project.json"
  : > "$RF_GHLOG"
  resp=$(cd "$RF_W" && env -u GH_TOKEN -u GH_ENTERPRISE_TOKEN RF_TOK="$saved" CONVEYOR_LANE=research CONVEYOR_MAIN="$R" \
    CONVEYOR_FOREMAN_DIR="$RF_FILER" bash "$SRC/lanes/research-file" --serve <<<$'{"edit":5,"body":"Benefit: edit\\n## Done when\\n- Body changes."}\n{"title":"T","body":"Benefit: authRef check\\n\\n## Done when\\n- ok"}')
  [ "$(grep -c '"ok":true' <<<"$resp")" = 2 ] && [[ $resp != *"$saved"* ]] || fail "rf-good edit/create failed or leaked: $resp"
  [ "$(cut -f1 "$RF_GHLOG" | sort -u)" = 'GH_TOKEN' ] || fail "research-file missed GH_TOKEN: $(cat "$RF_GHLOG")"
  jq '.tracker.authRef = "rf-bad"' "$R/.conveyor/project.json" > "$R/.conveyor/project.json.tmp" && mv "$R/.conveyor/project.json.tmp" "$R/.conveyor/project.json"
  : > "$RF_GHLOG"
  resp=$(cd "$RF_W" && env -u GH_TOKEN -u GH_ENTERPRISE_TOKEN RF_TOK="$saved" CONVEYOR_LANE=research CONVEYOR_MAIN="$R" \
    CONVEYOR_FOREMAN_DIR="$RF_FILER" bash "$SRC/lanes/research-file" --serve <<<'{"title":"T","body":"Benefit: authRef check\n\n## Done when\n- ok"}')
  jq -e '.ok == false and (.out | contains("rf-bad"))' <<<"$resp" >/dev/null && [[ $resp != *"$bad"* ]] || fail "rf-bad failed or leaked: $resp"
  [ "$(cut -f1 "$RF_GHLOG" | sort -u)" = 'GH_TOKEN' ] || fail "rf-bad fell back to gh login: $(cat "$RF_GHLOG")"
}
