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
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" CLAUDE_SETTINGS="$T/$CASE/no-settings.json" bash "$X" setup
  [ "$RC" = 2 ] && [[ $ERR == *"--claude-key"* ]] || fail "missing claudeProxy setup did not ask --claude-key (rc=$RC): err=$ERR"
  need_f=$(sq_need_flags "$ERR")
  sq_run env -u ANTHROPIC_API_KEY PATH="$b:$PATH" CLAUDE_SETTINGS="$T/$CASE/no-settings.json" bash "$X" setup --questions --json
  [ "$RC" = 0 ] && [ -z "$ERR" ] || fail "missing claudeProxy --questions --json failed (rc=$RC): err=$ERR"
  sq_check_schema "$OUT"
  json_f=$(jq -c 'map(.flag)' <<<"$OUT")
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
  [ "$RC" = 1 ] && grep -qF 'Custom note for setup:' <<<"$OUT" && grep -qF 'Optional note for setup:' <<<"$OUT" && grep -qF 'setup cancelled' <<<"$OUT" \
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
