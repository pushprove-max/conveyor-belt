#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#4782): the answers setup detects for a repository that exists already, and its rows for no tests, lint
# and the project's rules files (lib/setupquestions.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pty.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setupquestions.sh"

# The sample project with <path> <text> pairs committed on it.
sd_sample() {
  doctor_sample
  while [ $# -gt 0 ]; do
    mkdir -p "$(dirname "$S/$1")" && printf '%s\n' "$2" > "$S/$1" || fail "could not write $1"
    shift 2
  done
  git -C "$S" add -A && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -qm files || fail "could not commit the project's files"
}

# Bug caught: the test and product rows of a Python project were empty, and listed the test, docs and hidden folders.
t_detectpython() {
  sd_sample pyproject.toml '[tool.pytest.ini_options]' src/a.py 'x = 1' tools/run.py 'x = 1' tests/test_a.py 'def test_a(): pass' \
    checks/test_b.py 'def test_b(): pass' docs/conf.py 'x = 1' .ci/x.py 'x = 1' data/a.csv 1
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e '
    (map(select(.flag == "--test"))[0] | .detected == "pytest" and (.text | contains("pytest (pyproject.toml)")))
    and (map(select(.flag == "--product"))[0] | .detected == ["src/", "tools/"] and (.text | contains("src/, tools/")))
  ' <<<"$OUT" >/dev/null || fail "wrong Python answers (rc=$RC): $OUT $ERR"
  # The slash command reads the exit-2 text, which must name the same answers and still fail with none given.
  sq_run bash "$X" setup
  [ "$RC" = 2 ] && [[ $ERR == *'--product <'*'src/, tools/'*'> (one for each)'* && $ERR == *'--test <'*'pytest (pyproject.toml)>'* ]] \
    || fail "setup needs left out what it found (rc=$RC): $ERR"
}

# Bug caught: the Board's inspection of a Rust project gave no test, product or lint answers, and no pathspecs beside the lint command.
t_detectrust() {
  sd_sample Cargo.toml '[package]' src/main.rs 'fn main() {}'
  sq_run bash "$X" project inspect "$S" --json
  [ "$RC" = 0 ] && jq -e '.questions
    | (map(select(.flag == "--test"))[0] | .detected == "cargo test" and (.text | contains("cargo test (Cargo.toml)")))
    and (map(select(.flag == "--product"))[0].detected == ["src/"])
    and (map(select(.flag == "--lint"))[0] | (.detected | startswith("cargo clippy")) and .required == false)
    and (map(select(.flag == "--lint-files"))[0].detected == ["*.rs"])
    and (map(select(.flag == "--rule-files"))[0] | .detected == "yes" and (.text | contains("CLAUDE.md and AGENTS.md")))
  ' <<<"$OUT" >/dev/null || fail "wrong Rust answers (rc=$RC): $OUT $ERR"
}

# Bug caught: with two test commands setup picked one, and npm's placeholder script counted as a test command.
t_detecttwo() {
  sd_sample Cargo.toml '[package]' package.json '{"scripts":{"test":"vitest","lint":"eslint ."}}' yarn.lock '' web/a.ts 'let a'
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--test"))[0] | .detected == null
      and (.text | contains("yarn test (package.json scripts.test) and cargo test (Cargo.toml): choose one"))' <<<"$OUT" >/dev/null \
    || fail "two test commands (rc=$RC): $OUT $ERR"
  # shellcheck disable=SC2016 # JSON text
  printf '%s\n' '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' > "$S/package.json"
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--test"))[0].detected == "cargo test"' <<<"$OUT" >/dev/null || fail "placeholder script offered (rc=$RC): $OUT $ERR"
  printf '{' > "$S/package.json"
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--test"))[0].text | contains("package.json does not read")' <<<"$OUT" >/dev/null || fail "a broken package.json was hidden (rc=$RC): $OUT $ERR"
}

# Bug caught: a project with code and no tests could not be added as the Board sends the answer (--no-tests yes), and a
# yes to the rules row did not reach ruleFiles.
t_addnotests() {
  sd_sample src/a.py 'x = 1'
  git -C "$S" rm -q a.test.sh && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -qm rm || fail "could not remove the sample test"
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--no-tests"))[0] | .choices == ["yes","no"] and .detected == "no"' <<<"$OUT" >/dev/null \
    || fail "no choice for no tests (rc=$RC): $OUT $ERR"
  sq_run bash "$X" setup --no-tests yes --owner example --lint no --rule-files yes --fast-lane no --research-lane no --pin
  [ "$RC" = 0 ] || fail "setup --no-tests yes: $OUT $ERR"
  jq -e '.test.command == "" and .productPaths == [] and .ruleFiles == ["CLAUDE.md","AGENTS.md"] and (has("lint") | not)' "$S/.conveyor/project.json" >/dev/null \
    || fail "wrong pack: $(cat "$S/.conveyor/project.json")"
  [[ $OUT == *'ok: CLAUDE.md, the project'*'and each card'* ]] || fail "setup still says that cards do not read CLAUDE.md: $OUT"
  # An answered row is not asked again. The Board also sends --no-tests no beside a test command.
  sq_run bash "$X" setup --questions --json --no-tests no --test t
  [ "$RC" = 0 ] && jq -e 'all(.flag != "--rule-files")' <<<"$OUT" >/dev/null || fail "asked for ruleFiles again (rc=$RC): $OUT $ERR"
}

# Bug caught: setup wrote a rules file over the cards' limit, which stops each card, or offered it with a yes.
t_bigrules() {
  # One byte over with the line's end: the limit is 32,768 bytes for all files together.
  sd_sample CLAUDE.md "$(printf '%32768s' x)"
  git -C "$S" rm -q AGENTS.md || fail "could not remove AGENTS.md"
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--rule-files"))[0] | .detected == "no" and (.text | contains("32768-byte"))' <<<"$OUT" >/dev/null \
    || fail "a file over the limit does not start at no (rc=$RC): $OUT $ERR"
  sq_run bash "$X" setup --owner example --product src/ --test t --spine no --fast-lane no --research-lane no --pin --rule-files yes
  [ "$RC" = 2 ] && [[ $ERR == *32768-byte*'--rule-files no'* ]] && [ ! -e "$S/.conveyor/project.json" ] \
    || fail "a file over the limit was taken (rc=$RC): $OUT $ERR"
  # At the limit it is offered with a yes.
  printf '%32768s' x > "$S/CLAUDE.md"
  sq_run bash "$X" setup --questions --json
  [ "$RC" = 0 ] && jq -e 'map(select(.flag == "--rule-files"))[0].detected == "yes"' <<<"$OUT" >/dev/null || fail "refused a file at the limit (rc=$RC): $OUT $ERR"
}

# A busy runner can go 31 seconds before the first prompt. Advance only the PTY reader's
# clock on its first wait so a fixed 30-second cutoff kills setup before it can write the pack.
sd_slowpty() (
  python3() {
    command python3 -c '
import select, sys, time
wait, clock = select.select, time.monotonic
def delayed(*args):
    select.select = wait
    time.monotonic = lambda: clock() + 31
    return [], [], []
select.select = delayed
exec(sys.stdin.read())
' "${@:2}"
  }
  CASE_LOAD=3 pty_run "$@"
)

# Bug caught: the terminal asked no lint, no-tests or rules row, and an empty answer did not take the detected one.
t_detecttty() {
  local b=$T/$CASE/bin
  sd_sample Cargo.toml '[package]' src/main.rs 'fn main() {}'
  sq_nocli "$b" "$T/$CASE/cli.log"
  # stub: no cargo-llvm-cov, so setup asks no test map question on any machine.
  printf '#!/bin/sh\nexit 1\n' > "$b/cargo" && chmod +x "$b/cargo" || fail "could not write the cargo stub"
  sq_run sd_slowpty "$S" pty '[["Owner name","Dana"],["No tests yet",""],["Product path prefixes",""],["Test command",""],["Lint command","true"],["Lint files","*.rs"],["Make a fast lane",""],["Make a research lane",""],["Card Spine","no"],["to each card?",""]]' \
    env PATH="$b:$PATH" bash "$X" setup
  jq -e '.test.command == "cargo test" and .productPaths == ["src/"] and .ruleFiles == ["CLAUDE.md","AGENTS.md"]
      and .lint.commands == [{files: ["*.rs"], run: "true"}]' "$S/.conveyor/project.json" >/dev/null \
    || fail "the terminal's answers did not reach the pack (rc=$RC): $(cat "$S/.conveyor/project.json") $OUT $ERR"
}

# Bugs caught: a machine with only Claude showed one key question and not both; setup used a second route or a proxy that
# the user did not choose, also when one role names the API and the other takes the fallback; and it dropped a key, a
# second route or a proxy that it cannot use with no word.
t_setupsecondroute() {
  local okb=$T/$CASE/okcli key=$T/$CASE/api.key host=$XDG_CONFIG_HOME/conveyor/host.json PXPORT PXPID d saved p=() a=(--fast-lane no --research-lane no --claude-key none --reviewer-route subscription)
  doctor_sample
  sq_okcli "$okb"
  mapfile -d : -t p < <(printf '%s' "$PATH")
  for d in "${!p[@]}"; do [ ! -x "${p[$d]}/codex" ] || unset 'p[d]'; done
  d=$okb:$(IFS=:; printf '%s' "${p[*]}")
  jq 'del(.claudeProxy, .codexProxy)' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not strip the routes"
  sq_run env PATH="$d" CONVEYOR_PROJECT_INSPECT=1 bash "$X" setup --questions --json --no-tests
  jq -e '[.[] | select(.flag | IN("--owner", "--claude-key", "--codex-key")) | select(.safeDefault) | .detected] | sort == ["none", "none", "owner"]' \
    <<<"$OUT" >/dev/null || fail "wrong default rows with only Claude (rc=$RC): $OUT $ERR"

  sq_proxy
  sq_run env PATH="$d" CONVEYOR_PROXY_PORTS="$PXPORT" bash "$X" setup --no-tests "${a[@]}" --builder-route fallback --fallback-route api --codex-key /gone
  [ "$RC" = 2 ] && [[ $ERR == *"--codex-key is not used: neither the builder nor the reviewer runs on codex"* \
    && $ERR == *"--fallback-route api is not offered for claude (the second route that works: proxy)"* ]] || fail "setup took another second route (rc=$RC): $OUT $ERR"
  sq_run env PATH="$d" CONVEYOR_PROXY_PORTS="$PXPORT" bash "$X" setup --no-tests "${a[@]}" --builder-route proxy --claude-proxy http://127.0.0.1:1
  [ "$RC" = 2 ] && [[ $ERR == *"--claude-proxy http://127.0.0.1:1 is not a local API proxy that works for claude"* ]] || fail "setup took another proxy (rc=$RC): $OUT $ERR"

  # Both roles on Claude, with the login, the proxy and the API all working: one role names the API, the fallback the proxy.
  printf 'sk-fake\n' > "$key" && chmod 600 "$key" || fail "could not write the key file"
  a=(--fast-lane no --research-lane no --claude-key "$key" --fallback-route proxy --claude-proxy "http://127.0.0.1:$PXPORT")
  sq_run env PATH="$d" CONVEYOR_PROXY_PORTS="$PXPORT" CONVEYOR_ANTHROPIC_API="http://127.0.0.1:$PXPORT" \
    bash "$X" setup --no-tests "${a[@]}" --builder-route fallback --reviewer-route api
  [ "$RC" = 2 ] && [[ $ERR == *"--fallback-route proxy does not go with --reviewer-route api, both on claude"* ]] \
    || fail "setup dropped the fallback for the reviewer's API (rc=$RC): $OUT $ERR"
  jq -e '.claudeProxy == null' "$host" >/dev/null || fail "a refused answer set a route: $(cat "$host")"
  # With no role on the fallback, setup says that it uses neither answer.
  sq_run env PATH="$d" CONVEYOR_PROXY_PORTS="$PXPORT" CONVEYOR_ANTHROPIC_API="http://127.0.0.1:$PXPORT" \
    bash "$X" setup --no-tests "${a[@]}" --builder-route api --reviewer-route api
  kill "$PXPID" 2>/dev/null || :; wait "$PXPID" 2>/dev/null || :
  [[ $ERR == *"--fallback-route proxy is not used: neither the builder nor the reviewer takes the fallback"* \
    && $ERR == *"--claude-proxy is not used: no route of claude goes through a proxy"* ]] \
    && jq -e '.claudeProxy.kind == "api"' "$host" >/dev/null || fail "setup dropped an answer with no word (rc=$RC): $OUT $ERR $(cat "$host")"

  [ -e "$S/.conveyor/project.json" ] || fail "the last setup wrote no pack (rc=$RC): $OUT $ERR"
  # Bug caught: with both saved roles on the API, setup took the builder's new answer for a saved fallback and warned.
  sq_run env PATH="$d" bash "$X" setup --fast-lane no --research-lane no --builder-route fallback --fallback-route api
  [[ $ERR != *"--fallback-route api is not used"* ]] && jq -e '.claudeProxy.roles == {builder: "api", reviewer: "api"}' "$host" >/dev/null \
    || fail "setup --builder-route fallback --fallback-route api warned with no saved fallback (rc=$RC): $OUT $ERR $(cat "$host")"
  # Bug caught: on an existing project whose builder has a saved fallback, setup said that no role takes the fallback.
  jq '.claudeProxy = {kind: "proxy", baseUrl: "http://127.0.0.1:1", keyEnv: "CLAUDE_PROXY_KEY", roles: {builder: "fallback", reviewer: "subscription"}}' \
    "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not save the fallback route"
  saved=$(jq -c .claudeProxy "$host")
  sq_run env PATH="$d" bash "$X" setup --fast-lane no --research-lane no --fallback-route api
  [[ $ERR == *"--fallback-route api is not used: claude has a route already, which stays"* && $ERR != *"neither the builder nor the reviewer takes the fallback"* ]] \
    && [ "$(jq -c .claudeProxy "$host")" = "$saved" ] || fail "setup --fallback-route api gave the wrong reason for a saved fallback (rc=$RC): $OUT $ERR $(cat "$host")"
}

# Bug caught: setup at the terminal printed no key default and left a CLI whose login works with no route.
t_setupttylogin() {
  local b=$T/$CASE/nocli okb=$T/$CASE/okcli host=$XDG_CONFIG_HOME/conveyor/host.json
  doctor_sample
  sq_nocli "$b" "$T/$CASE/cli.log"
  sq_okcli "$okb"
  jq 'del(.claudeProxy)' "$host" > "$host.tmp" && mv "$host.tmp" "$host" || fail "could not strip claudeProxy"
  sq_run pty_run "$S" pty '[["Owner name",""],["No tests yet","yes"],["Lint command","no"],["Make a fast lane","no"],["Make a research lane","no"],["to each card?",""]]' \
    env PATH="$okb:$b:$PATH" CONVEYOR_PROXY_PORTS=1 bash "$X" setup
  [[ $OUT == *"--claude-key: took the default, none"* ]] && [ "$(jq -c .claudeProxy "$host")" = '{"kind":"subscription"}' ] \
    || fail "setup at the terminal set no login route (rc=$RC): $OUT $ERR host=$(cat "$host")"
}
