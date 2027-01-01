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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/firstcard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setupquestions.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow test helper paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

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
    grep -q "at least one test" "$prompt" && grep -q "test.command and productPaths" "$prompt" && grep -q "any other test tool, also set test.fileCommand" "$prompt" && grep -q tests.patterns "$prompt" || fail "missing rule in $prompt"
    # Bug caught: the first card set no test.full, so Push landed had no full suite to run.
    grep -qF "test.full" "$prompt" || fail "$prompt does not tell the first card to set test.full"
  done
  # Bug (#4813): with the rule Skip the Test step on, or Test step at solo and a cap of 1, the builder still had to add a
  # test for a step that never runs. Solo with a cap of 2 runs the step, so its builder is still told.
  fx_in 'CARDCTL="{\"rules\":{\"testskip\":true}}"; cardrules "{}" > "$STUB/skip" || exit 1
    CARDCTL="{\"cap\":1,\"rules\":{\"teststep\":\"solo\"}}"; cardrules "{}" > "$STUB/solo" || exit 1
    CARDCTL="{\"cap\":2,\"rules\":{\"teststep\":\"solo\"}}"; cardrules "{}" > "$STUB/solo2"'
  [ "$RC" = 0 ] && grep -q "at least one test" "$STUB/solo2" || fail "solo rule, cap 2: $(tail "$STUB/solo2" "$T/$CASE/run.out")"
  for prompt in "$STUB/skip" "$STUB/solo"; do
    grep -qF "When a change adds the first one, set test.command" "$prompt" && ! grep -q "at least one test" "$prompt" || fail "$prompt asks for a first test: $(tail "$prompt")"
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
# conditional (link, lint-ready, file-command via listguess, spine-files, broken tests.patterns via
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
  json_f=$(jq -c 'map(select(.required) | .flag)' <<<"$OUT")
  [ "$json_f" = "$need_f" ] || fail "fresh flags mismatch: json=$json_f need=$need_f"
  jq -e '
    (map(select(.flag == "--owner"))[0] | .kind == "text" and .detected == "owner" and .required == false and .safeDefault == true)
    and (map(select(.flag == "--product"))[0] | .kind == "list" and .required == true and .safeDefault == false)
    and (map(select(.flag == "--test"))[0] | .kind == "text" and .required == true and .safeDefault == false)
    and (map(select(.flag == "--fast-lane"))[0] | .kind == "choice" and .choices == ["yes","no"] and .safeDefault == true)
    and (map(select(.flag == "--research-lane"))[0] | .kind == "choice" and .choices == ["yes","no"] and .safeDefault == true)
    and (map(select(.flag == "--spine"))[0] | .kind == "choice" and .choices == ["yes","no","later"] and .safeDefault == true)
  ' <<<"$OUT" >/dev/null || fail "fresh question metadata mismatch: $OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] && [ ! -s "$log" ] \
    || fail "setup --questions --json wrote state or called an AI CLI (log=$(cat "$log"))"

  # 1b. Host file without claudeProxy and no Anthropic key: setup does not ask for the key's place, and JSON shows it
  # with its default and no model call (E1).
  jq 'del(.claudeProxy)' <<<"$h0" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "could not strip claudeProxy"
  local early=(--fast-lane no --research-lane no)
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" bash "$X" setup "${early[@]}"
  need_f=$(sq_need_flags "$ERR")
  [ "$RC" = 2 ] && [[ $need_f != *"--claude-key"* && $need_f != *"--owner"* ]] || fail "setup asked for an answer that has a default (rc=$RC): err=$ERR"
  : > "$log" # setup checked Claude's own login
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" bash "$X" setup --questions --json "${early[@]}"
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "missing claudeProxy --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  json_f=$(jq -c 'map(select(.required) | .flag | select(IN("--fast-lane","--research-lane") | not))' <<<"$OUT")
  [ "$json_f" = "$need_f" ] || fail "missing claudeProxy flags mismatch: json=$json_f need=$need_f"
  jq -e 'map(select(.flag == "--claude-key"))[0] | .kind == "text" and .detected == "none" and .required == false and .safeDefault == true' \
    <<<"$OUT" >/dev/null || fail "--claude-key missing or wrong metadata in JSON: $OUT"
  [ ! -s "$log" ] || fail "missing claudeProxy --questions --json called an AI CLI: $(cat "$log")"
  printf '%s\n' "$h0" > "$XDG_CONFIG_HOME/conveyor/host.json"

  # 2. --questions without --json and --json without --questions are refused with exit 2 usage.
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions
  [ "$RC" = 2 ] && [[ $ERR == usage:* ]] || fail "setup --questions without --json did not exit 2 (rc=$RC): $ERR"
  sq_run env PATH="$b:$PATH" bash "$X" setup --json
  [ "$RC" = 2 ] && [[ $ERR == usage:* ]] || fail "setup --json without --questions did not exit 2 (rc=$RC): $ERR"

  # 3. Conditional questions: link, lint-ready, file-command (listguess), and spine-files; CLI answers in detected (E4).
  printf 'node_modules/\n' >> "$S/.gitignore" && mkdir -p "$S/node_modules"
  printf 'severity = "warning"\n' > "$S/.shellcheckrc"
  git -C "$S" add .gitignore .shellcheckrc && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m cond || fail "cond commit failed"
  sq_run env PATH="$b:$PATH" CLAUDE_PLUGIN_ROOT="$D" bash "$X" setup --owner Dana --product src/ --test 'node --test'
  [ "$RC" = 2 ] && [[ $ERR == *"setup needs:"* ]] || fail "cond setup did not exit 2 (rc=$RC): err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env PATH="$b:$PATH" CLAUDE_PLUGIN_ROOT="$D" bash "$X" setup --questions --json --owner Dana --product src/ --test 'node --test'
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "cond --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  jflags=$(jq -c '[ .[] | select(.required) | .flag | select(IN("--owner","--product","--test") | not) ]' <<<"$OUT")
  [ "$jflags" = "$need_f" ] || fail "cond flags mismatch: json=$jflags need=$need_f"
  jq -e 'all(["--link","--file-command","--spine","--lint-ready"][]; . as $f | any($json[]; .flag == $f))' \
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
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --link no --test-patterns yes --file-command no --spine no --test-map no --lint-ready no --survey no --pin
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
  OUT=$(pty_run "$S" pty '[["Owner name","Dana"],["No tests yet","no"],["Product path prefixes","src/"],["Test command","t"],["Lint command","no"],["Make a fast lane","no"],["Make a research lane","no"],["Custom note for setup","hi"],["Optional note for setup",null]]' \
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
  sq_run env -u CLAUDE_PROXY_KEY PATH="$okb:$b:$PATH" ANTHROPIC_API_KEY=sk-fake CONVEYOR_ANTHROPIC_API="http://127.0.0.1:$api_port" bash "$X" setup --fast-lane no --research-lane no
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

# Bugs caught: setup exited 2 for the owner and the key's place, asked for a route when a proxy stood beside a working
# login, called that proxy for nothing, wrote a route for a login that fails, and read None as the path of a key file.
t_setupkeydefaults() {
  local b=$T/$CASE/nocli okb=$T/$CASE/okcli log=$T/$CASE/cli.log host=$XDG_CONFIG_HOME/conveyor/host.json PXPORT PXPID
  doctor_sample
  sq_nocli "$b" "$log"
  jq 'del(.claudeProxy)' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not strip claudeProxy"
  sq_okcli "$okb"
  sq_proxy
  sq_run env PATH="$okb:$b:$PATH" CONVEYOR_PROXY_PORTS="$PXPORT" bash "$X" setup --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin
  kill "$PXPID" 2>/dev/null || :; wait "$PXPID" 2>/dev/null || :
  [ "$RC" = 0 ] && [[ $ERR == *"Claude: its own login works."* && $ERR != *"a local API proxy at http"* ]] \
    && [[ $OUT == *"--owner: took the default, owner"* && $OUT == *"--claude-key: took the default, none"* ]] \
    && [ "$(jq -r .owner.name "$S/.conveyor/project.json")" = owner ] && [ "$(jq -c .claudeProxy "$host")" = '{"kind":"subscription"}' ] \
    || fail "setup with no key and owner answer (rc=$RC): out=$OUT err=$ERR host=$(cat "$host")"

  # The pack is there now; the login fails, with no key and no proxy.
  jq 'del(.claudeProxy)' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not strip claudeProxy"
  sq_run env PATH="$b:$PATH" bash "$X" setup --fast-lane no --research-lane no --spine no --claude-key ' None '
  [ "$RC" = 0 ] && [[ $ERR == *"no route Claude can take works now, so none is written"*"Claude: its own login fails"* ]] \
    && jq -e '.claudeProxy == null' "$host" >/dev/null || fail "setup with a login that fails (rc=$RC): err=$ERR host=$(cat "$host")"

  printf '{"env":{"ANTHROPIC_API_KEY":"sk-fake"}}\n' > "$T/$CASE/settings.json"
  sq_run env PATH="$b:$PATH" CONVEYOR_CLAUDE_SETTINGS="$T/$CASE/settings.json" bash "$X" setup --questions --json --claude-key Settings
  [ "$RC" = 0 ] && jq -e 'any(.[]; .flag == "--fallback-route") and all(.[]; .flag != "--claude-key")' <<<"$OUT" >/dev/null \
    || fail "--claude-key Settings was not read as settings (rc=$RC): out=$OUT err=$ERR"
  sq_run env PATH="$b:$PATH" bash "$X" setup --questions --json --claude-key none --claude-proxy-key Settings
  [ "$RC" = 1 ] && [[ $ERR == *"/Settings"* ]] || fail "--claude-proxy-key Settings was not read as a path (rc=$RC): err=$ERR"
}

# Bugs caught: a machine on its own logins got no key question, and setup ignored a key named there; setup asked where the
# key it had just found in the settings is; and the wizard got no route question for a key that the user names.
t_setupkeyrows() {
  local b=$T/$CASE/nocli log=$T/$CASE/cli.log set=$T/$CASE/settings.json host=$XDG_CONFIG_HOME/conveyor/host.json q
  doctor_sample
  sq_nocli "$b" "$log"
  jq '.claudeProxy = {kind: "subscription"}' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not set the login route"
  q=(setup --questions --json --no-tests)
  sq_run env PATH="$b:$PATH" CONVEYOR_PROJECT_INSPECT=1 bash "$X" "${q[@]}"
  jq -e 'any(.[]; .flag == "--claude-key" and .detected == "none" and .safeDefault) and any(.[]; .flag == "--builder-route" and .ifKey == "claude")
    and all(.[] | select(.flag | test("route|proxy")); has("ifKey"))' <<<"$OUT" >/dev/null || fail "wrong rows on a login route (rc=$RC): $OUT $ERR"
  printf '{"env":{"ANTHROPIC_API_KEY":"sk-fake"}}\n' > "$set"
  sq_run env PATH="$b:$PATH" CONVEYOR_CLAUDE_SETTINGS="$set" bash "$X" "${q[@]}" --claude-key settings
  jq -e 'any(.[]; .flag == "--builder-route")' <<<"$OUT" >/dev/null || fail "setup ignored a key on a login route (rc=$RC): $OUT $ERR"
  jq 'del(.claudeProxy)' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not strip claudeProxy"
  sq_run env PATH="$b:$PATH" CONVEYOR_CLAUDE_SETTINGS="$set" bash "$X" "${q[@]}"
  jq -e 'any(.[]; .flag == "--builder-route" and (has("ifKey") | not)) and all(.[]; .flag != "--claude-key")' <<<"$OUT" >/dev/null \
    || fail "wrong rows with the key in the settings (rc=$RC): $OUT $ERR"
  [ ! -s "$log" ] || fail "the questions called an AI CLI: $(cat "$log")"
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
