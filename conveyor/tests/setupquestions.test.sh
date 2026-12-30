#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for issue #3959 slice 1: `conveyor.sh setup --questions --json` and the shared SETUP_QUESTIONS table
# (lib/setupquestions.sh) read by both `setup()` (exit-2 `setup needs:` and interactive prompts) and JSON output.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pty.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow test helper paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Build failing claude/codex stubs so every setup --questions --json run proves zero model or route calls.
sq_nocli() { # <bin-dir> <log-file>
  mkdir -p "$1"; : > "$2"
  # stub: records and fails any non-version claude call so tests prove setup makes no model calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\necho "claude $*" >> "%s"\nexit 1\n' "$2" > "$1/claude"
  # stub: records and fails any codex call so tests prove setup makes no model calls.
  printf '#!/bin/sh\necho "codex $*" >> "%s"\nexit 1\n' "$2" > "$1/codex"
  chmod +x "$1/claude" "$1/codex" || fail "could not chmod nocli stubs"
}

# Extract the ordered list of flags named in a `setup needs: ...` output string as a compact JSON array.
sq_need_flags() { # <setup stderr/stdout>
  local body
  body=${1#*setup needs:}
  jq -cn --arg s "$body" '[ $s | split(";")[] | gsub("^\\s+|\\s+$"; "") | select(. != "") | capture("^(?<f>--[a-z][a-z0-9-]*)").f ]'
}

# Verify every record in JSON output matches the exact schema contract.
sq_check_schema() { # <json>
  jq -e '
    type == "array" and length > 0 and all(
      type == "object"
      and (keys | sort) == ["choices","detected","flag","kind","required","safeDefault","text"]
      and (.flag | type == "string" and test("^--[a-z][a-z0-9-]*$"))
      and (.text | type == "string" and length > 0)
      and (.kind | IN("text","choice","list"))
      and (.choices | type == "array" and all(type == "string" and length > 0))
      and (if .kind == "choice" then (.choices | length > 0) else (.choices | length == 0) end)
      and (.required | type == "boolean")
      and (.safeDefault | type == "boolean")
    )
  ' <<<"$1" >/dev/null || fail "setup --questions --json failed schema check: $1"
}

# Run setup in $S with optional env vars, saving stdout in OUT, stderr in ERR, and exit code in RC.
sq_run() {
  local o=$T/$CASE/sq.out e=$T/$CASE/sq.err
  RC=0
  (cd "$S" && "$@") >"$o" 2>"$e" || RC=$?
  OUT=$(cat "$o"); ERR=$(cat "$e")
}

sq_remove_test() {
  git -C "$S" rm -q a.test.sh || fail "could not remove the sample test"
}

sq_no_tests() {
  sq_remove_test
  sq_run bash "$X" setup --no-tests --owner example --fast-lane no --research-lane no --survey no --pin
  [ "$RC" = 0 ] || fail "setup --no-tests: $OUT $ERR"
}

# --no-tests must not discard explicit answers or ask for them again.
t_notestsanswers() {
  local flag pack
  doctor_sample
  pack=$S/.conveyor/project.json
  for flag in --test --product; do
    sq_run bash "$X" setup "$flag" src --no-tests
    [ "$RC" = 2 ] && [[ $ERR == *--no-tests*"$flag"* ]] && [ ! -e "$pack" ] || fail "accepted $flag with --no-tests: $ERR"
  done
  sq_run bash "$X" setup --no-tests --questions --json
  [ "$RC" = 0 ] && jq -e 'any(.flag == "--owner") and all(.flag != "--test" and .flag != "--product")' <<<"$OUT" >/dev/null \
    || fail "wrong --no-tests questions: $OUT $ERR"
}

# A no-tests pack must survive setup and doctor without weakening pack validation.
t_setupnotests() {
  local pack
  doctor_sample
  pack=$S/.conveyor/project.json
  sq_no_tests
  jq -e '.productPaths == [] and (.test | .command == "" and (has("full") or has("fileCommand") | not))' "$pack" >/dev/null \
    || fail "wrong --no-tests pack: $OUT $ERR"
  sq_run bash "$X" setup --no-tests
  [ "$RC" = 2 ] && [[ $ERR == *"already exists"*--no-tests* ]] || fail "--no-tests accepted an existing pack: $ERR"
  sq_run bash "$X" doctor
  [ "$RC" = 0 ] && [[ $OUT == *"note: no tests yet; the first card that adds code adds them"* && $OUT != *"missing: test"* ]] \
    || fail "doctor rejected no tests: $OUT $ERR"
  jq 'del(.test.command)' "$pack" > "$pack.bad"
  sq_run bash "$SRC/lib/pack.sh" check "$pack.bad"
  [ "$RC" = 1 ] && [[ $OUT$ERR == *".test.command: missing"* ]] || fail "missing command accepted: $OUT $ERR"
  jq '.test.command = "run-tests"' "$pack" > "$pack.bad"
  sq_run bash "$SRC/lib/pack.sh" check "$pack.bad"
  [ "$RC" = 1 ] && [[ $OUT$ERR == *".productPaths:"* ]] || fail "empty paths accepted with a command: $OUT $ERR"
}

# Doctor must still flag missing test files when the project has a command.
t_doctormissingtests() {
  doctordone
  sq_remove_test
  sq_run bash "$X" doctor
  [ "$RC" != 0 ] && [[ $OUT == *"missing: test files"* ]] || fail "doctor missed a command with no tests: $OUT $ERR"
}

sq_land() {
  fx_in 'cd "$R" && claim c7 "$FXWT" "$BASHPID" >/dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") cmsg=$(jq -r .msg "$FXWT.ready") ro="[]" mates=()
    go="" br="" sprompt="" last="" ups="" left="" dec="" yesfrom="" tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" away="" docpass="" mk=""
    session() { printf "%s\n" "$2" > "$STUB/fix"; return 1; }
    cardlanding
    [ "$go" = landed ] || [ -s "$STUB/fix" ]'
}

sq_first() {
  local file=first.check
  setup "[$(issue 7 2026-01-01)]"
  # Store the file before clearing the runner. Hidden put must run it on main to accept it.
  if [ "${3:-}" = hidden ]; then
    tune '.test.fileCommand = "bash"' || fail "hidden setup"
    echo 'test -f app.sh && bash app.sh' > "$STUB/hidden.sh"
    (cd "$R" && loop hidden put 7 tests/h.test.sh "$STUB/hidden.sh" --says "The app runs.") || fail "store hidden test"
  fi
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  git -C "$R" add -f .conveyor/project.json || fail "stage empty pack"
  fx_wt ':'
  git -C "$R" push -q origin main || fail "push empty pack"
  echo '{"msg":"first card"}' > "$FXWT.ready"
  case ${3:-} in
    skip) loop control rules testskip=on >/dev/null || fail "skip rule" ;;
    solo) loop control cap 1 >/dev/null && loop control rules teststep=solo >/dev/null || fail "solo rule" ;;
  esac
  if [ "$1" = ignore ]; then
    echo cache >> "$FXWT/.gitignore"
  else
    if [ "$1" = testonly ]; then file=first.test.check; else echo 'echo one' > "$FXWT/app.sh"; fi
    if [ "$1" != missing ]; then
      printf '%s\n' 'pwd -P > "$STUB/first-run"' "[[ \$(bash app.sh) = $1 ]]" > "$FXWT/$file"
      jq --arg cmd "${2:-bash}" --arg file "$file" '.test = {command:("bash " + $file),fileCommand:$cmd} | .tests.patterns = ["*.check","tests/"] | .productPaths = ["app.sh"]' \
        "$R/.conveyor/project.json" > "$FXWT/.conveyor/project.json" || fail "worktree settings"
    fi
  fi
  git -C "$FXWT" add -A || fail "stage first change"
  sq_land
  [ "$RC" = 0 ] || fail "first card: $(tail "$T/$CASE/run.out")"
}

# Both the review and the lean build must keep the rule until a command is set.
t_firstcoderules() {
  local prompt
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  fx_in 'rules=$(cardrules "{}") || exit 1
    cardprompt c7 "$(header review)" "$rules" "" > "$STUB/review-rules"
    leanprompt "$(cardprompt c7 build "$rules" "")" c7 > "$STUB/build-rules"'
  [ "$RC" = 0 ] || fail "first test prompts: $(tail "$T/$CASE/run.out")"
  for prompt in "$STUB/review-rules" "$STUB/build-rules"; do
    grep -q "at least one test" "$prompt" && grep -q "test.command, test.fileCommand and productPaths" "$prompt" && grep -q tests.patterns "$prompt" || fail "missing rule in $prompt"
  done
  tune '.test.command = "bash suite" | .productPaths = ["src/"]' || fail "configured pack"
  fx_in 'cardrules "{}"'
  [ "$RC" = 0 ] && ! grep -q "project has no tests yet" "$T/$CASE/run.out" || fail "first test rule survived setup"
}

# A custom test pattern and file command on the card must run before its code lands.
t_firstcodepass() {
  sq_first one
  [ "$(cat "$STUB/first-run")" = "$FXWT" ] && [ -f "$R/app.sh" ] && [ "$(st 'select(.step == "test") | .result')" = pass ] \
    || fail "first test missed or card did not land: $(tail "$T/$CASE/run.out") $(st 'select(.step == "test")')"
}

# A failed first test cannot land as a no-tests skip.
t_firstcodefail() {
  sq_first two
  [ "$(cat "$STUB/first-run")" = "$FXWT" ] && [ ! -e "$R/app.sh" ] && grep -q first.check "$STUB/fix" \
    || fail "first failure did not reach the builder: $(st 'select(.step == "test")')"
}

# A runner that cannot start must reach the builder instead of blocking as a machine failure.
t_firstcoderunner() {
  sq_first one 'bash absent-runner.sh'
  [ ! -e "$R/app.sh" ] && [ ! -e "$STUB/first-run" ] && grep -q absent-runner.sh "$STUB/fix" \
    && [[ $(st 'select(.step == "test" and .result == "fail") | .reason') == *absent-runner.sh* ]] \
    || fail "unavailable test runner did not reach the builder: $(st 'select(.step == "test")')"
}

# Missing settings must send the reason back to build.
t_firstcodemissing() {
  sq_first missing
  [ ! -e "$R/app.sh" ] && grep -q test.command "$STUB/fix" && [[ $(st 'select(.step == "test" and .result == "fail") | .reason') == *test.command* ]] \
    || fail "missing command did not reach the builder: $(st 'select(.step == "test")')"
}

# An empty command must not override the owner's skip or solo rule.
t_firstskip() {
  sq_first missing '' skip
  [ -f "$R/app.sh" ] && [[ $(st 'select(.step == "test" and .result == "skipped") | .reason') == *"Skip the Test step"* ]] || fail "skip sent first code back"
}
t_firstsolo() {
  sq_first missing '' solo
  [ -f "$R/app.sh" ] && [[ $(st 'select(.step == "test" and .result == "skipped") | .reason') == *"Off with 1 card"* ]] || fail "solo sent first code back"
}

# Main has no runner for a hidden shell file. The card supplies one.
t_firsthidden() {
  sq_first one bash hidden
  [ -f "$R/app.sh" ] && [ "$(st 'select(.step == "test") | .hidden.pass')" = true ] || fail "hidden test missed the first runner: $(st 'select(.step == "test")')"
}

# Filtering out test files as non-product used to land a failing first test.
t_firsttestonly() {
  sq_first testonly
  [ "$(cat "$STUB/first-run")" = "$FXWT" ] && [ ! -e "$R/first.test.check" ] && grep -q first.test.check "$STUB/fix" || fail "test-only failure bypassed Test"
}

# An ignore file alone must not require a test command.
t_firstignore() {
  sq_first ignore
  grep -qx cache "$R/.gitignore" && [ "$(st 'select(.step == "test") | .result')" = skipped ] || fail "ignore file held for tests"
}

# A document must land with a skipped Test step, never a false pass.
t_setupdocs() {
  local hook
  doctor_sample
  sq_no_tests
  ckpt ready_to_land
  # Keep the loop fixture's stubs and take the test and product settings from setup --no-tests.
  tune --slurpfile p "$S/.conveyor/project.json" '.test = $p[0].test | .productPaths = $p[0].productPaths | .push.check = true' || fail "no test settings"
  hook=$(git -C "$R" rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "no hook path"
  mkdir -p "${hook%/*}" && printf '%s\n' '#!/usr/bin/env bash' 'test -z "$CONVEYOR_PUSH_GATE"' > "$hook" && chmod +x "$hook" || fail "no push probe"
  # The reviewed card adds one line to a.txt. Run the Test step through the real landing.
  sq_land
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] \
    && [ "$(git -C "$R" diff --name-only HEAD^ HEAD)" = a.txt ] \
    || fail "the document did not land: $(st '[.step,.result,.reason] | @tsv' | tail) $(tail "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "test") | .result + " " + .reason')" = "skipped no test ran because the project has no tests yet" ] \
    || fail "wrong test record: $(st 'select(.step == "test")')"
  loop snapshot --fresh | jq -e '.tests.noTestsYet == true' >/dev/null || fail "the Tests page and Foreman lost the no-tests state"
  # A nightly poll with no test.main must not repeat the skip message every minute.
  loop control rules nightly=on >/dev/null || fail "could not enable nightly tests"
  fx_in 'nightlyon && maintest'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "nightly poll: $(cat "$T/$CASE/run.out")"
}

# An empty command must prevent even explicitly configured push and release suites from starting.
t_notestssuites() {
  local out cmd args
  setup '[]'
  tune '.test.command = "" | .productPaths = [] | .push.check = true |
    (.test.full, .test.main, .test.fileCommand) = "touch \"$STUB/ran\""' || fail "could not set test probes"
  fx_in 'pushtests c7 7 "$(git rev-parse HEAD)"'
  [ "$RC" = 0 ] && grep -q 'no tests yet' "$T/$CASE/run.out" || fail "push check: $(cat "$T/$CASE/run.out")"
  for cmd in 'release-prep 1.0.0' 'release-run 1.0.0' 'release 1.0.0' full-test main-test 'testmap build'; do
    read -ra args <<<"$cmd"
    out=$(loop "${args[@]}" 2>&1)
    [[ $out == *"no tests yet"* && ! -e $STUB/ran ]] || fail "$cmd started or missed the reason: $out"
  done
}

# Bug caught: setup --questions --json drifted from setup()'s `setup needs:` flags across fresh, missing-route-key,
# conditional (link, matt-skills, lint-ready, file-command via listguess, spine-files, broken tests.patterns via
# testcheck), and CLI-override setups, overwrote matching owner tests.patterns, made model calls, wrote state, or
# accepted --questions/--json alone.
t_questionsmatch() {
  local b=$T/$CASE/nocli log=$T/$CASE/cli.log h0 need_f json_f jflags
  doctor_sample
  sq_nocli "$b" "$log"
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")

  # 1. Fresh checkout with no pack and no answers: flags match verbatim, zero model calls, nothing written.
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake bash "$X" setup
  [ "$RC" = 2 ] && [[ $ERR == *"setup needs:"* ]] || fail "fresh setup did not exit 2 (rc=$RC): out=$OUT err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake bash "$X" setup --questions --json
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "setup --questions --json failed (rc=$RC): out=$OUT err=$ERR"
  sq_check_schema "$OUT"
  json_f=$(jq -c 'map(.flag)' <<<"$OUT")
  [ "$json_f" = "$need_f" ] || fail "fresh flags mismatch: json=$json_f need=$need_f"
  jq -e '
    (map(select(.flag == "--owner"))[0] | .kind == "text" and .required == true and .safeDefault == false)
    and (map(select(.flag == "--product"))[0] | .kind == "list" and .required == true and .safeDefault == false)
    and (map(select(.flag == "--test"))[0] | .kind == "text" and .required == true and .safeDefault == false)
    and (map(select(.flag == "--fast-lane"))[0] | .kind == "choice" and .choices == ["yes","no"] and .safeDefault == true)
    and (map(select(.flag == "--research-lane"))[0] | .kind == "choice" and .choices == ["yes","no"] and .safeDefault == true)
    and (map(select(.flag == "--spine"))[0] | .kind == "choice" and .choices == ["yes","no","later"] and .safeDefault == true)
  ' <<<"$OUT" >/dev/null || fail "fresh question metadata mismatch: $OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] && [ ! -s "$log" ] \
    || fail "setup --questions --json wrote state or called an AI CLI (log=$(cat "$log"))"

  # 1b. Host file without claudeProxy and no Anthropic key: both setup and JSON ask --claude-key with no model call (E1).
  jq 'del(.claudeProxy)' <<<"$h0" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "could not strip claudeProxy"
  local early=(--fast-lane no --research-lane no --matt-skills no)
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" bash "$X" setup "${early[@]}"
  [ "$RC" = 2 ] && [[ $ERR == *"--claude-key"* ]] || fail "missing claudeProxy setup did not ask --claude-key (rc=$RC): err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" bash "$X" setup --questions --json "${early[@]}"
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "missing claudeProxy --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  json_f=$(jq -c 'map(.flag | select(IN("--fast-lane","--research-lane","--matt-skills") | not))' <<<"$OUT")
  [ "$json_f" = "$need_f" ] || fail "missing claudeProxy flags mismatch: json=$json_f need=$need_f"
  jq -e 'map(select(.flag == "--claude-key"))[0] | .kind == "text" and .required == true and .safeDefault == false' \
    <<<"$OUT" >/dev/null || fail "--claude-key missing or wrong metadata in JSON: $OUT"
  [ ! -s "$log" ] || fail "missing claudeProxy --questions --json called an AI CLI: $(cat "$log")"
  printf '%s\n' "$h0" > "$XDG_CONFIG_HOME/conveyor/host.json"

  # 2. --questions without --json and --json without --questions are refused with exit 2 usage.
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions
  [ "$RC" = 2 ] && [[ $ERR == usage:* ]] || fail "setup --questions without --json did not exit 2 (rc=$RC): $ERR"
  sq_run env PATH="$b:$PATH" bash "$X" setup --json
  [ "$RC" = 2 ] && [[ $ERR == usage:* ]] || fail "setup --json without --questions did not exit 2 (rc=$RC): $ERR"

  # 3. Conditional questions: link, matt-skills, lint-ready, file-command (listguess), and spine-files; CLI answers in detected (E4).
  printf 'node_modules/\n' >> "$S/.gitignore" && mkdir -p "$S/node_modules"
  printf 'severity = "warning"\n' > "$S/.shellcheckrc"
  git -C "$S" add .gitignore .shellcheckrc && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m cond || fail "cond commit failed"
  rm -f "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  sq_run env PATH="$b:$PATH" CLAUDE_PLUGIN_ROOT="$D" bash "$X" setup --owner Dana --product src/ --test 'node --test'
  [ "$RC" = 2 ] && [[ $ERR == *"setup needs:"* ]] || fail "cond setup did not exit 2 (rc=$RC): err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env PATH="$b:$PATH" CLAUDE_PLUGIN_ROOT="$D" bash "$X" setup --questions --json --owner Dana --product src/ --test 'node --test'
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "cond --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  jflags=$(jq -c '[ .[].flag | select(IN("--owner","--product","--test") | not) ]' <<<"$OUT")
  [ "$jflags" = "$need_f" ] || fail "cond flags mismatch: json=$jflags need=$need_f"
  jq -e 'all(["--matt-skills","--link","--file-command","--spine","--lint-ready"][]; . as $f | any($json[]; .flag == $f))' \
    --argjson json "$OUT" -n >/dev/null || fail "cond questions missing expected flags: $jflags"
  sq_run env PATH="$b:$PATH" CLAUDE_PLUGIN_ROOT="$D" bash "$X" setup --questions --json --owner Dana --product src/ --test 'node --test' --fast-lane yes --spine yes --lint true --lint-files src/
  [ "$RC" = 0 ] || fail "spine yes --questions --json failed (rc=$RC): err=$ERR"
  jq -e '
    (map(select(.flag == "--owner"))[0].detected == "Dana")
    and (map(select(.flag == "--fast-lane"))[0].detected == "yes")
    and (map(select(.flag == "--spine"))[0].detected == "yes")
    and (map(select(.flag == "--lint-files"))[0].detected == ["src/"])
    and (map(select(.flag == "--spine-files"))[0] | .kind == "list" and .safeDefault == false and (.detected | type == "array" and index("a.test.sh") != null))
  ' <<<"$OUT" >/dev/null || fail "detected values ignored CLI answers or spine-files wrong: $OUT"
  [ ! -s "$log" ] || fail "conditional setup --questions --json called an AI CLI: $(cat "$log")"
}

# Bug caught: existing tests.patterns failing testcheck() either got replaced outright (dropping matching owner globs)
# or hid dead-glob removal behind safeDefault: true (E2).
t_questionstestpatterns() {
  local b=$T/$CASE/nocli log=$T/$CASE/cli.log
  doctor_sample
  sq_nocli "$b" "$log"

  # 1. Existing pack whose tests.patterns matches no tracked file: names dead glob, safeDefault false.
  mkdir -p "$S/.conveyor"
  jq '.tests.patterns = ["missing/*.sh"]' "$DOCTORTPL/sample/.conveyor/project.json" > "$S/.conveyor/project.json" \
    || fail "could not write pack with broken tests.patterns"
  sq_run env PATH="$b:$PATH" bash "$X" setup
  [ "$RC" = 2 ] && [[ $ERR == *"--test-patterns"* ]] || fail "broken tests.patterns setup did not ask --test-patterns (rc=$RC): err=$ERR"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] || fail "broken tests.patterns --questions --json failed (rc=$RC): err=$ERR"
  jq -e 'map(select(.flag == "--test-patterns"))[0] | .kind == "choice" and .safeDefault == false and .detected == "no" and (.text | startswith("missing:") and contains("remove missing/*.sh"))' \
    <<<"$OUT" >/dev/null || fail "broken tests.patterns metadata wrong in JSON: $OUT"

  # 2. Existing pack with matching owner glob missing a runner-config glob: keeps owner glob and adds missed glob.
  mkdir -p "$S/checks" "$S/src"
  printf 'true\n' > "$S/checks/lint.sh"
  printf 'export const a = 1;\n' > "$S/src/a.test.ts"
  printf 'export default { test: { include: ["src/**/*.test.ts"] } };\n' > "$S/vitest.config.ts"
  git -C "$S" add checks/lint.sh src/a.test.ts vitest.config.ts && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m merge || fail "merge commit failed"
  jq '.tests.patterns = ["checks/*.sh"] | .test.command = "vitest run"' "$DOCTORTPL/sample/.conveyor/project.json" > "$S/.conveyor/project.json" \
    || fail "could not write pack with partial tests.patterns"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] || fail "partial tests.patterns --questions --json failed (rc=$RC): err=$ERR"
  jq -e 'map(select(.flag == "--test-patterns"))[0] | .safeDefault == true and (.text | contains("keep checks/*.sh") and contains("add /src/**/*.test.ts"))' \
    <<<"$OUT" >/dev/null || fail "partial tests.patterns merge prompt wrong: $OUT"
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --matt-skills no --link no --test-patterns yes --file-command no --spine no --test-map no --lint-ready no --survey no --pin
  [ "$RC" = 0 ] || fail "partial tests.patterns setup --test-patterns yes failed (rc=$RC): err=$ERR out=$OUT"
  jq -e '(.tests.patterns | index("checks/*.sh") != null) and (.tests.patterns | any(endswith("src/**/*.test.ts")))' \
    "$S/.conveyor/project.json" >/dev/null || fail "setup --test-patterns yes dropped owner glob or missed runner glob: $(jq -c .tests.patterns "$S/.conveyor/project.json")"
}

# Bug caught: adding a question to SETUP_QUESTIONS did not appear in both terminal runs (exit-2 `setup needs:` and
# interactive TTY prompt) and `setup --questions --json`, `required: false` still caused exit 2 (E5), or malformed
# table rows were silently accepted.
t_questionscustom() {
  local copy=$T/$CASE/code qfile cx b=$T/$CASE/nocli log=$T/$CASE/cli.log need_f
  doctor_sample
  sq_nocli "$b" "$log"
  # Copy the engine tree because $DOCTORTPL/code is shared across cases and must stay untouched.
  cp -a "$D" "$copy" || fail "could not copy engine tree"
  qfile=$copy/conveyor/lib/setupquestions.sh
  cx=$copy/conveyor/conveyor.sh
  python3 - "$qfile" <<'PY' || fail "could not append custom rows to SETUP_QUESTIONS"
import sys
p = sys.argv[1]
txt = open(p, "r", encoding="utf-8").read()
rows = (
    "  '{\"id\":\"custom-note\",\"flag\":\"--custom-note\",\"kind\":\"text\",\"choices\":[],\"default\":\"\",\"required\":true,\"safeDefault\":true,\"when\":\"always\",\"prompt\":\"Custom note for setup\",\"need\":\"--custom-note <a custom note for setup>\"}'\n"
    "  '{\"id\":\"custom-opt\",\"flag\":\"--custom-opt\",\"kind\":\"text\",\"choices\":[],\"default\":\"\",\"required\":false,\"safeDefault\":true,\"when\":\"always\",\"prompt\":\"Optional note for setup\",\"need\":\"--custom-opt <an optional note for setup>\"}'\n"
)
old = "\n)\nSETUP_Q_WHENS="
assert old in txt, "SETUP_QUESTIONS terminator not found"
open(p, "w", encoding="utf-8").write(txt.replace(old, "\n" + rows + ")\nSETUP_Q_WHENS=", 1))
PY

  # 1. Required custom row appears in exit-2 `setup needs:` and JSON; optional row appears only in JSON (E5).
  sq_run env PATH="$b:$PATH" bash "$cx" setup
  [ "$RC" = 2 ] && grep -qF -- '--custom-note <a custom note for setup>' <<<"$ERR" \
    || fail "required custom row missing from setup needs (rc=$RC): err=$ERR"
  ! grep -qF -- '--custom-opt' <<<"$ERR" \
    || fail "optional (required: false) custom row caused setup needs (rc=$RC): err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env PATH="$b:$PATH" bash "$cx" setup --questions --json
  [ "$RC" = 0 ] || fail "custom --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  [ "$(jq -c '[ .[] | select(.required) | .flag ]' <<<"$OUT")" = "$need_f" ] \
    || fail "required custom flags mismatch between JSON and terminal: json=$(jq -c '[ .[] | select(.required) | .flag ]' <<<"$OUT") need=$need_f"
  jq -e '
    (map(select(.flag == "--custom-note"))[0] == {"flag":"--custom-note","text":"Custom note for setup","kind":"text","choices":[],"detected":null,"required":true,"safeDefault":true})
    and (map(select(.flag == "--custom-opt"))[0] == {"flag":"--custom-opt","text":"Optional note for setup","kind":"text","choices":[],"detected":null,"required":false,"safeDefault":true})
  ' <<<"$OUT" >/dev/null || fail "custom row JSON record mismatch: $OUT"

  # 2. Passing the custom flag on CLI answers it so it disappears from `setup needs:` and updates `detected`.
  sq_run env PATH="$b:$PATH" bash "$cx" setup --custom-note hello
  [ "$RC" = 2 ] && ! grep -qF -- '--custom-note' <<<"$ERR" \
    || fail "answered custom flag was still requested (rc=$RC): err=$ERR"
  sq_run env PATH="$b:$PATH" bash "$cx" setup --questions --json --custom-note hello
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--custom-note"))[0].detected == "hello"' <<<"$OUT" >/dev/null \
    || fail "custom flag CLI answer missing from detected (rc=$RC): out=$OUT err=$ERR"

  # 3. Both custom rows are prompted interactively on a TTY (optional accepts empty) before EOF cancels cleanly.
  OUT=''; RC=0
  OUT=$(pty_run "$S" pty '[["Owner name","Dana"],["Product path prefixes","src/"],["Test command","t"],["Make a fast lane","no"],["Make a research lane","no"],["Custom note for setup","hi"],["Optional note for setup",null]]' \
    env PATH="$b:$PATH" bash "$cx" setup 2>&1) || RC=$?
  [ "$RC" = 1 ] && grep -qF 'Custom note for setup:' <<<"$OUT" && grep -qF 'Optional note for setup:' <<<"$OUT" && grep -qF 'setup canceled' <<<"$OUT" \
    || fail "custom rows were not prompted on TTY (rc=$RC): $OUT"

  # 4. Malformed row in SETUP_QUESTIONS fails loudly naming the row number.
  python3 - "$qfile" <<'PY' || fail "could not inject malformed row"
import sys
p = sys.argv[1]
txt = open(p, "r", encoding="utf-8").read()
bad = "  '{\"flag\":\"--bad\",\"kind\":\"choice\",\"choices\":[],\"when\":\"nope\",\"prompt\":\"Bad\"}'\n"
old = "\n)\nSETUP_Q_WHENS="
open(p, "w", encoding="utf-8").write(txt.replace(old, "\n" + bad + ")\nSETUP_Q_WHENS=", 1))
PY
  sq_run env PATH="$b:$PATH" bash "$cx" setup --questions --json
  [ "$RC" != 0 ] && grep -qE 'SETUP_QUESTIONS row [0-9]+:' <<<"$ERR" \
    || fail "malformed SETUP_QUESTIONS row was not refused with row number (rc=$RC): err=$ERR"
}

# Bug caught (F2): host without claudeProxy and WITH ANTHROPIC_API_KEY in shell caused live setup to exit 2 asking
# --builder-route while setup --questions --json omitted the seven non-key route flags and follow-up key flags.
t_questionsroutes() {
  local b=$T/$CASE/nocli okb=$T/$CASE/okcli log=$T/$CASE/cli.log h0 api_port srv_pid
  doctor_sample
  sq_nocli "$b" "$log"
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  jq 'del(.claudeProxy)' <<<"$h0" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "could not strip claudeProxy"

  # Setup used to pay for the login probe before the early answers and again after them.
  sq_run env PATH="$b:$PATH" bash "$X" setup --claude-key none
  [ "$RC" = 2 ] && [[ $ERR == *"--fast-lane"* ]] && [ ! -s "$log" ] \
    || fail "setup did not wait for early answers before probing: $ERR $(cat "$log")"

  # 1. Live proof input: working Claude login + working API exits 2 asking --builder-route.
  mkdir -p "$okb"
  # stub: working claude login stub so live setup reaches --builder-route on the F2 proof input.
  printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then echo "2.1.337 (Claude Code)"; exit 0; fi\nprintf '\''{"type":"result","result":"OK"}\\n'\''\nexit 0\n' > "$okb/claude"
  chmod +x "$okb/claude" || fail "could not chmod okcli claude stub"
  exec 3< <(python3 -u -c 'import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header("content-type","application/json"); self.end_headers(); self.wfile.write(b"{\"data\":[]}")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.handle_request()')
  srv_pid=$!
  read -r api_port <&3 || { kill "$srv_pid" 2>/dev/null || :; exec 3<&-; fail "could not start mock Anthropic API server"; }
  exec 3<&-
  sq_run env -u CLAUDE_PROXY_KEY PATH="$okb:$b:$PATH" ANTHROPIC_API_KEY=sk-fake CONVEYOR_ANTHROPIC_API="http://127.0.0.1:$api_port" bash "$X" setup --fast-lane no --research-lane no --matt-skills no
  kill "$srv_pid" 2>/dev/null || :; wait "$srv_pid" 2>/dev/null || :
  [ "$RC" = 2 ] && [[ $ERR == *"--builder-route <fallback, api, subscription"* ]] \
    || fail "F2 proof setup did not exit 2 asking --builder-route (rc=$RC): err=$ERR"

  # 2. JSON prints static route questions for unconfigured claude without model calls.
  sq_run env -u CLAUDE_PROXY_KEY PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake bash "$X" setup --questions --json
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "F2 proof --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  jq -e '
    (map(select(.flag == "--builder-route"))[0] | .kind == "choice" and .choices == ["subscription","fallback","proxy","api"] and .required == true and .safeDefault == false)
    and (map(select(.flag == "--fallback-route"))[0] | .kind == "choice" and .choices == ["proxy","api"] and .required == true)
    and (map(select(.flag == "--claude-proxy"))[0] | .kind == "text" and .required == true)
    and (map(select(.flag == "--claude-key"))[0] | .kind == "text" and .required == true)
    and (map(select(.flag == "--reviewer-route")) | length == 0)
    and (map(select(.flag == "--claude-proxy-key")) | length == 0)
    and (map(select(.flag == "--codex-proxy")) | length == 0)
  ' <<<"$OUT" >/dev/null || fail "F2 proof JSON missing or wrong route questions: $OUT"

  # 3. Shell-only CLAUDE_PROXY_KEY emits --claude-proxy-key; --claude-key none drops --fallback-route and --claude-key.
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake CLAUDE_PROXY_KEY=px-fake bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--claude-proxy-key"))[0] | .kind == "text" and .required == true' <<<"$OUT" >/dev/null \
    || fail "shell-only CLAUDE_PROXY_KEY did not emit --claude-proxy-key (rc=$RC): out=$OUT err=$ERR"
  sq_run env -u CLAUDE_PROXY_KEY PATH="$b:$PATH" bash "$X" setup --questions --json --claude-key none
  [ "$RC" = 0 ] && jq -e '(map(select(.flag == "--builder-route")) | length == 1) and (map(select(.flag == "--claude-proxy")) | length == 1) and (map(select(.flag == "--fallback-route")) | length == 0) and (map(select(.flag == "--claude-key")) | length == 0)' \
    <<<"$OUT" >/dev/null || fail "--claude-key none emitted wrong route questions (rc=$RC): out=$OUT err=$ERR"

  # 4. Both proxies missing with keys and shell-only proxy keys: all 9 route flags emitted, scoped by role answers.
  jq 'del(.claudeProxy, .codexProxy)' <<<"$h0" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "could not strip proxies"
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake CLAUDE_PROXY_KEY=px-fake CODEX_PROXY_KEY=px-fake bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'all(["--builder-route","--reviewer-route","--fallback-route","--claude-proxy","--codex-proxy","--claude-key","--codex-key","--claude-proxy-key","--codex-proxy-key"][]; . as $f | any($json[]; .flag == $f))' \
    --argjson json "$OUT" -n >/dev/null || fail "both proxies missing did not emit all 9 route flags (rc=$RC): out=$OUT err=$ERR"
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake CLAUDE_PROXY_KEY=px-fake CODEX_PROXY_KEY=px-fake bash "$X" setup --questions --json --builder-route api --reviewer-route api
  [ "$RC" = 0 ] && jq -e '(map(select(.flag == "--builder-route"))[0].detected == "api") and (map(select(.flag == "--reviewer-route"))[0].detected == "api") and (map(select(.flag == "--claude-key")) | length == 1) and (map(select(.flag == "--codex-key")) | length == 1) and (all(["--fallback-route","--claude-proxy","--codex-proxy","--claude-proxy-key","--codex-proxy-key"][]; . as $f | all($json[]; .flag != $f)))' \
    --argjson json "$OUT" <<<"$OUT" >/dev/null || fail "--builder-route api --reviewer-route api emitted wrong flags (rc=$RC): out=$OUT err=$ERR"
  sq_run env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake CLAUDE_PROXY_KEY=px-fake CODEX_PROXY_KEY=px-fake bash "$X" setup --questions --json --builder-route subscription --reviewer-route subscription
  [ "$RC" = 0 ] && jq -e '(map(select(.flag == "--builder-route"))[0].detected == "subscription") and (map(select(.flag == "--reviewer-route"))[0].detected == "subscription") and (all(["--fallback-route","--claude-proxy","--codex-proxy","--claude-key","--codex-key","--claude-proxy-key","--codex-proxy-key"][]; . as $f | all($json[]; .flag != $f)))' \
    --argjson json "$OUT" <<<"$OUT" >/dev/null || fail "subscription answers emitted extra route flags (rc=$RC): out=$OUT err=$ERR"
  [ ! -s "$log" ] || fail "nomodel route --questions --json called an AI CLI: $(cat "$log")"
}

# Bug caught: setup offered .github/workflows protection without both push.ci and workflow files,
# added .github/workflows to lint.policy without user acceptance, or asked again once protected.
t_lintworkflows() {
  local pack b log matched; local -a _pol
  doctor_sample
  pack=$S/.conveyor/project.json
  b=$T/$CASE/bin; log=$T/$CASE/cli.log
  sq_nocli "$b" "$log"

  # Write a valid pack first without push.ci or workflow files.
  sq_run env PATH="$b:$PATH" bash "$X" setup --owner example --product src/ --test 'bash a.test.sh' --fast-lane no --research-lane no --spine no --file-command no --test-patterns no --test-map no --survey no --pin
  [ "$RC" = 0 ] || fail "base setup failed (rc=$RC): $OUT $ERR"

  # 1. Workflow files alone (no push.ci): --lint-workflows is NOT offered.
  mkdir -p "$S/.github/workflows"
  printf 'name: ci\n' > "$S/.github/workflows/ci.yml"
  git -C "$S" add .github/workflows/ci.yml && git -C "$S" commit -qm "add workflow"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'all(.flag != "--lint-workflows")' <<<"$OUT" >/dev/null \
    || fail "offered --lint-workflows without push.ci: $OUT $ERR"

  # 2. push.ci alone (no workflow files): --lint-workflows is NOT offered.
  git -C "$S" rm -qr .github/workflows && git -C "$S" commit -qm "remove workflow"
  jq '.push.ci = ["ci-gate"]' "$pack" > "$pack.new" && mv "$pack.new" "$pack"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'all(.flag != "--lint-workflows")' <<<"$OUT" >/dev/null \
    || fail "offered --lint-workflows without workflow files: $OUT $ERR"

  # 3. Both push.ci and workflow files present (unprotected): offered with safeDefault false and detected "no".
  mkdir -p "$S/.github/workflows"
  printf 'name: ci\n' > "$S/.github/workflows/ci.yml"
  git -C "$S" add .github/workflows/ci.yml && git -C "$S" commit -qm "restore workflow"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--lint-workflows")) | length == 1 and .[0].choices == ["yes","no"] and .[0].detected == "no" and .[0].safeDefault == false' <<<"$OUT" >/dev/null \
    || fail "missing or wrong --lint-workflows offer: $OUT $ERR"

  # 4. Declining (--lint-workflows no) leaves lint.policy unchanged.
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --spine no --file-command no --test-patterns no --test-map no --lint-workflows no
  [ "$RC" = 0 ] || fail "setup --lint-workflows no failed (rc=$RC): $OUT $ERR"
  jq -e '((.lint.policy // []) | index(".github/workflows")) == null' "$pack" >/dev/null \
    || fail "--lint-workflows no modified lint.policy: $(cat "$pack")"

  # 5. Accepting (--lint-workflows yes) adds .github/workflows to lint.policy.
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --spine no --file-command no --test-patterns no --test-map no --lint-workflows yes
  [ "$RC" = 0 ] || fail "setup --lint-workflows yes failed (rc=$RC): $OUT $ERR"
  jq -e '(.lint.policy // []) | index(".github/workflows") != null' "$pack" >/dev/null \
    || fail "--lint-workflows yes did not add .github/workflows to lint.policy: $(cat "$pack")"

  # 6. Once protected, --lint-workflows is no longer offered.
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'all(.flag != "--lint-workflows")' <<<"$OUT" >/dev/null \
    || fail "still offered --lint-workflows after protection: $OUT $ERR"

  # 7. Exclusion under .github/workflows makes it unprotected again, so setup offers it (keep unrelated exclusion).
  jq '.lint.policy += [":(exclude).github/workflows/ci.yml", ":(exclude)docs/generated"]' "$pack" > "$pack.new" && mv "$pack.new" "$pack"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'any(.flag == "--lint-workflows")' <<<"$OUT" >/dev/null || fail "did not offer --lint-workflows with exclusion: $OUT $ERR"
  # 8. Bug (E1): setupworkflows() left workflow exclusions intact on --lint-workflows yes, falsely confirming protection.
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --spine no --file-command no --test-patterns no --test-map no --lint-workflows yes
  [ "$RC" = 0 ] && [[ $OUT == *':(exclude).github/workflows/ci.yml'* ]] || fail "setup --lint-workflows yes failed or hid removal (rc=$RC): $OUT $ERR"
  jq -e '((.lint.policy // []) | map(select(. == ".github/workflows")) | length == 1) and ((.lint.policy // []) | index(":(exclude).github/workflows/ci.yml") == null) and ((.lint.policy // []) | index(":(exclude)docs/generated") != null)' "$pack" >/dev/null || fail "wrong lint.policy after removing exclusion: $(cat "$pack")"
  printf '# changed\n' >> "$S/.github/workflows/ci.yml"
  git -C "$S" add .github/workflows/ci.yml
  mapfile -d '' -t _pol < <(jq -j '(.lint.policy // [])[] + "\u0000"' "$pack")
  matched=$(git -C "$S" diff --cached --name-only -- "${_pol[@]}")
  git -C "$S" reset -q HEAD -- .github/workflows/ci.yml && git -C "$S" checkout -q -- .github/workflows/ci.yml
  [ "$matched" = '.github/workflows/ci.yml' ] || fail "lint.policy still excluded workflow: matched=$matched policy=$(jq -c '.lint.policy' "$pack")"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'all(.flag != "--lint-workflows")' <<<"$OUT" >/dev/null || fail "still offered --lint-workflows after fix: $OUT $ERR"
}
