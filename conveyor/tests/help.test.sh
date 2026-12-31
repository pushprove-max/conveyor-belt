#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for `conveyor help`, `-h`, `--help`, no arguments, and `<command> --help` early dispatch in
# bin/conveyor and conveyor/conveyor.sh.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

hp_iso() {
  HP_NOGIT=$T/$CASE/nogit
  HP_HOME=$T/$CASE/home
  HP_DATA=$T/$CASE/data
  HP_CFG=$T/$CASE/cfg
  mkdir -p "$HP_NOGIT" "$HP_HOME" "$HP_DATA" "$HP_CFG"
}

hp_assert_clean() {
  [ -z "$(ls -A "$HP_NOGIT")" ] && [ -z "$(ls -A "$HP_HOME")" ] \
    && [ -z "$(ls -A "$HP_DATA")" ] && [ -z "$(ls -A "$HP_CFG")" ] \
    || fail "help created files outside checkout: nogit=$(ls -A "$HP_NOGIT") home=$(ls -A "$HP_HOME") data=$(ls -A "$HP_DATA") cfg=$(ls -A "$HP_CFG")"
}

hp_run_src() { # <args...> (sets HP_OUT, HP_ERR, HP_RC)
  local err=$T/$CASE/err
  : > "$err"
  HP_OUT=$(cd "$HP_NOGIT" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
    bash "$SRC/conveyor.sh" "$@" 2>"$err")
  HP_RC=$?
  HP_ERR=$(cat "$err")
}

# Bug caught: no args, help, -h, or --help ran paths.sh/records.sh (failing outside a git checkout or creating state),
# omitted a required group heading, printed internal `-` commands, or missed a public command from the cmd table.
t_helpoutside() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG HP_OUT HP_ERR HP_RC first='' grp cmd
  hp_iso
  local -a args_list=('' 'help' '-h' '--help')
  local spec
  for spec in "${args_list[@]}"; do
    if [ -z "$spec" ]; then hp_run_src; else hp_run_src "$spec"; fi
    [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] \
      || fail "conveyor.sh ${spec:-<no args>} failed outside git: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
    if [ -z "$first" ]; then
      first=$HP_OUT
    else
      [ "$HP_OUT" = "$first" ] || fail "conveyor.sh $spec output differed from no-arg output"
    fi
  done
  for grp in 'Core loop:' 'Issues & cards:' 'Rules & control:' 'Tests & releases:' \
    'Lanes & Foreman:' 'Board & diagnostics:' 'Setup & login:'; do
    grep -qF -- "$grp" <<<"$first" || fail "grouped help missing heading '$grp': $first"
  done
  while IFS= read -r cmd; do
    grep -qE "^  ${cmd}  " <<<"$first" || fail "grouped help missing public command '$cmd'"
  done < <(sed -nE "s/^cmd ([a-z][a-z-]*) [a-z0-9-]+\\.sh '.*$/\\1/p" "$SRC/conveyor.sh" | sort -u)
  while IFS= read -r cmd; do
    ! grep -qE "^  ${cmd}  " <<<"$first" || fail "grouped help exposed internal command '$cmd'"
  done < <(sed -nE "s/^cmd ([a-z][a-z-]*) [a-z0-9-]+\\.sh -$/\\1/p" "$SRC/conveyor.sh")
  hp_assert_clean
}

# The command table omitted the saved landing even though the handler accepted it.
t_helpheals() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG HP_OUT HP_ERR HP_RC
  hp_iso
  hp_run_src help heals
  [ "$HP_RC" = 0 ] && grep -Fq 'heals fix [land <run id> | stop [<run id>]]' <<<"$HP_OUT" ||
    fail "help heals omitted the saved landing: $HP_OUT $HP_ERR"
}

# Bug caught: help <command> or <command> --help dropped exact usage lines (including multi-line setup), missed
# docs/commands.md, accepted unknown/internal/empty/extra arguments, skipped version/login/help --help, or wrote errors to stdout.
t_helpcommand() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG HP_OUT HP_ERR HP_RC want setup_out
  hp_iso
  want='usage: conveyor.sh retry <issue | card id> [--fresh] [--no-decision] [--notes - [--patch <sha>]] | retry <issue | card id> --land | retry <issue> --usd <dollars>'
  hp_run_src help retry
  [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && grep -qxF -- "$want" <<<"$HP_OUT" && grep -qF 'docs/commands.md' <<<"$HP_OUT" \
    || fail "help retry output wrong: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  setup_out=$HP_OUT
  # The command table used to offer only the JSON edit, hiding the free point choices.
  hp_run_src help plan
  grep -qF 'plan edit <id> --rev <planRev> (- | <line> <issue | leave | remove | note>)' <<<"$HP_OUT" ||
    fail "help plan omitted the point choices"
  hp_run_src retry --help
  [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && [ "$HP_OUT" = "$setup_out" ] \
    || fail "retry --help did not match help retry: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  # Multi-entry command `setup` prints every usage line from the cmd table.
  hp_run_src help setup
  [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && grep -qxF 'usage: conveyor.sh setup pack-commit [yes | no]' <<<"$HP_OUT" \
    && grep -qxF 'usage: conveyor.sh setup desktop' <<<"$HP_OUT" \
    || fail "help setup did not print subcommand usage lines: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  local setup_line setup_n=0
  while IFS= read -r setup_line; do
    setup_n=$((setup_n + 1))
    grep -qxF -- "usage: conveyor.sh $setup_line" <<<"$HP_OUT" \
      || fail "help setup missing cmd table usage line '$setup_line': out=$HP_OUT"
  done < <(sed -nE "s/^cmd setup [a-z0-9-]+\\.sh '([^']+)'$/\\1/p" "$SRC/conveyor.sh")
  [ "$setup_n" -ge 3 ] || fail "expected at least 3 setup cmd entries in conveyor.sh, got $setup_n"
  # Early-dispatched commands (`version`, `login`, `help`) answer `<cmd> --help` instead of running their own arg checks.
  local early early_out
  for early in version login help; do
    hp_run_src help "$early"
    [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && grep -qF 'docs/commands.md' <<<"$HP_OUT" \
      || fail "help $early output wrong: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
    early_out=$HP_OUT
    hp_run_src "$early" --help
    [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && [ "$HP_OUT" = "$early_out" ] \
      || fail "$early --help did not match help $early: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  done
  # Unknown, internal (`watch`), empty command name, and extra args all exit 2 on stderr.
  local bad
  for bad in 'no-such-cmd' 'watch' '-h'; do
    hp_run_src help "$bad"
    [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && grep -qF "unknown command '$bad'" <<<"$HP_ERR" \
      || fail "help $bad should exit 2 on stderr: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  done
  hp_run_src help ''
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && grep -qF "unknown command ''" <<<"$HP_ERR" \
    || fail "help '' should exit 2 on stderr: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src no-such-cmd --help
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && grep -qF "unknown command 'no-such-cmd'" <<<"$HP_ERR" \
    || fail "no-such-cmd --help should exit 2 on stderr: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src '' --help
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && grep -qF "unknown command ''" <<<"$HP_ERR" \
    || fail "'' --help should exit 2 on stderr: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src help run extra
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && [ "$HP_ERR" = 'usage: conveyor.sh help [<command>]' ] \
    || fail "help run extra should exit 2: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src -h extra
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && [ "$HP_ERR" = 'usage: conveyor.sh help [<command>]' ] \
    || fail "-h extra should exit 2: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src --help extra
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && [ "$HP_ERR" = 'usage: conveyor.sh help [<command>]' ] \
    || fail "--help extra should exit 2: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src -h --help
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && [ "$HP_ERR" = 'usage: conveyor.sh help [<command>]' ] \
    || fail "-h --help should exit 2: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  hp_run_src --help --help
  [ "$HP_RC" = 2 ] && [ -z "$HP_OUT" ] && [ "$HP_ERR" = 'usage: conveyor.sh help [<command>]' ] \
    || fail "--help --help should exit 2: rc=$HP_RC out=$HP_OUT err=$HP_ERR"
  # Single empty argument is not treated as "no arguments".
  hp_run_src ''
  [ "$HP_RC" != 0 ] || fail "empty string argument should not print help with exit 0: out=$HP_OUT"
  hp_assert_clean
}

# Bug caught: bin/conveyor failed to dispatch help/-h/--help/no-args/<cmd> --help before checkout and pin lookup,
# broke bash syntax, or stole --help from release, gh-write, foreman, or unknown single-arg commands.
t_helplauncher() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG def pin proj out err rc
  hp_iso
  bash -n "$SRC/../bin/conveyor" || fail "bin/conveyor failed bash -n"
  def=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  pin=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  mkdir -p "$HP_DATA/conveyor/versions/$def" "$HP_DATA/conveyor/versions/$pin/conveyor"
  copy_engine "$HP_DATA/conveyor/versions/$def/conveyor" || fail "copy_engine def failed"
  printf 'versions/%s/\n' "$def" > "$HP_DATA/conveyor/default-version"
  cat > "$HP_DATA/conveyor/versions/$pin/conveyor/conveyor.sh" <<'EOF'
#!/usr/bin/env bash
printf 'pinned:%s\n' "$*"
exit 42
EOF
  chmod +x "$HP_DATA/conveyor/versions/$pin/conveyor/conveyor.sh"
  err=$T/$CASE/err
  # Outside a git checkout: no args, help, -h, --help, help <cmd>, <cmd> --help all run def and exit 0.
  local spec
  for spec in '' 'help' '-h' '--help' 'help retry' 'retry --help'; do
    local -a args=()
    [ -z "$spec" ] || read -ra args <<<"$spec"
    : > "$err"
    out=$(cd "$HP_NOGIT" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
      bash "$SRC/../bin/conveyor" "${args[@]}" 2>"$err"); rc=$?
    [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] && [ -n "$out" ] \
      || fail "bin/conveyor ${spec:-<no args>} outside git failed: rc=$rc err=$(cat "$err") out=$out"
  done
  # Inside a checkout with malformed project.json: help still succeeds without reading the pack.
  proj=$T/$CASE/proj
  mkdir -p "$proj/.conveyor"
  git init -q -b main "$proj" && printf '{bad json' > "$proj/.conveyor/project.json" || fail "init bad proj"
  out=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
    bash "$SRC/../bin/conveyor" help 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'Setup & login:' <<<"$out" \
    || fail "bin/conveyor help failed on malformed project.json: rc=$rc out=$out"
  # Inside a project pinned to $pin: early help runs $def, while release/gh-write/foreman --help and unknown cmds reach $pin.
  printf '{"plugin":{"commit":"%s"}}\n' "$pin" > "$proj/.conveyor/project.json"
  for spec in '' 'help' '-h' '--help' 'help release' 'retry --help' 'version --help' 'login --help' 'help --help'; do
    local -a args=()
    [ -z "$spec" ] || read -ra args <<<"$spec"
    out=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
      bash "$SRC/../bin/conveyor" "${args[@]}" 2>&1); rc=$?
    [ "$rc" = 0 ] && [[ $out != pinned:* ]] \
      || fail "bin/conveyor ${spec:-<no args>} should use default help, not pinned spy: rc=$rc out=$out"
  done
  for spec in 'release --help' 'gh-write --help' 'foreman --help' 'no-such-cmd'; do
    local -a args=()
    read -ra args <<<"$spec"
    out=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
      bash "$SRC/../bin/conveyor" "${args[@]}" 2>&1); rc=$?
    [ "$rc" = 42 ] && [ "$out" = "pinned:$spec" ] \
      || fail "bin/conveyor $spec should dispatch to pinned copy, not early help: rc=$rc out=$out"
  done
  [ -z "$(ls -A "$HP_NOGIT")" ] && [ -z "$(ls -A "$HP_HOME")" ] && [ -z "$(ls -A "$HP_CFG")" ] \
    || fail "bin/conveyor help created unexpected files"
}

# Bug caught: help project or project --help dropped a subcommand usage line, omitted github home or --public
# on project create, or diverged from the cmd table.
t_helpproject() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG HP_OUT HP_ERR HP_RC project_out project_line
  hp_iso
  hp_run_src help project
  [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && grep -qF 'docs/commands.md' <<<"$HP_OUT" \
    || fail "help project output wrong: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  for project_line in \
    'usage: conveyor.sh project inspect <folder | address> --json' \
    'usage: conveyor.sh project inspect --job <job id> --json' \
    'usage: conveyor.sh project options --json' \
    'usage: conveyor.sh project add <folder | address> --answers <file> [--token-stdin]' \
    'usage: conveyor.sh project create --name <name> --folder <path> --starter empty|<template address> --home github|<repository address>|local --answers <file> [--about <text>] [--public] [--token-stdin]' \
    'usage: conveyor.sh project status <job id> --json' \
    'usage: conveyor.sh project retry <job id> [--answers <file>] [--token-stdin]'; do
    grep -qxF -- "$project_line" <<<"$HP_OUT" \
      || fail "help project missing usage line '$project_line': out=$HP_OUT"
  done
  [ "$(grep -c '^usage: conveyor\.sh project ' <<<"$HP_OUT")" = 7 ] \
    || fail "help project should print exactly 7 usage lines: out=$HP_OUT"
  project_out=$HP_OUT
  hp_run_src project --help
  [ "$HP_RC" = 0 ] && [ -z "$HP_ERR" ] && [ "$HP_OUT" = "$project_out" ] \
    || fail "project --help did not match help project: rc=$HP_RC err=$HP_ERR out=$HP_OUT"
  hp_assert_clean
}

# Bug caught: help.sh hardcoded its command list instead of reading conveyor.sh's cmd table, hiding a newly added command.
t_helpother() {
  local HP_NOGIT HP_HOME HP_DATA HP_CFG copy out rc
  hp_iso
  copy=$T/$CASE/eng/conveyor
  copy_engine "$copy" || fail "copy_engine failed"
  printf 'echo zznew\n' > "$copy/commands/zznew.sh"
  sed -i "/^cmd tuning /a cmd zznew zznew.sh 'zznew <arg>'" "$copy/conveyor.sh" || fail "could not add zznew cmd"
  out=$(cd "$HP_NOGIT" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
    bash "$copy/conveyor.sh" help 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'Other:' <<<"$out" && grep -qE '^  zznew[[:space:]]*$' <<<"$out" \
    || fail "help did not show unmapped cmd table entry under Other: rc=$rc out=$out"
  out=$(cd "$HP_NOGIT" && env -u CONVEYOR_MAIN HOME="$HP_HOME" XDG_DATA_HOME="$HP_DATA" XDG_CONFIG_HOME="$HP_CFG" \
    bash "$copy/conveyor.sh" zznew --help 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qxF 'usage: conveyor.sh zznew <arg>' <<<"$out" && grep -qF 'docs/commands.md' <<<"$out" \
    || fail "zznew --help did not read exact usage from cmd table: rc=$rc out=$out"
  hp_assert_clean
}
