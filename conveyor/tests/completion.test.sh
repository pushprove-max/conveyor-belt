#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for `conveyor completion <bash|zsh>`: early checkout-independent dispatch in bin/conveyor and
# conveyor/conveyor.sh, script syntax (bash -n, and zsh -n when installed), static coverage of cmd table commands,
# control actions, preset/lane subcommands, login CLIs, exit 2 on invalid shells, and the dynamic completion helper.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

cm_iso() {
  CM_NOGIT=$T/$CASE/nogit
  CM_HOME=$T/$CASE/home
  CM_DATA=$T/$CASE/data
  CM_CFG=$T/$CASE/cfg
  mkdir -p "$CM_NOGIT" "$CM_HOME" "$CM_DATA" "$CM_CFG"
}

cm_assert_clean() {
  [ -z "$(ls -A "$CM_NOGIT")" ] && [ -z "$(ls -A "$CM_HOME")" ] \
    && [ -z "$(ls -A "$CM_DATA")" ] && [ -z "$(ls -A "$CM_CFG")" ] \
    || fail "completion created files outside checkout: nogit=$(ls -A "$CM_NOGIT") home=$(ls -A "$CM_HOME") data=$(ls -A "$CM_DATA") cfg=$(ls -A "$CM_CFG")"
}

cm_run_src() { # <args...> (sets CM_OUT, CM_ERR, CM_RC)
  local err=$T/$CASE/err
  : > "$err"
  CM_OUT=$(cd "$CM_NOGIT" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$CM_HOME" XDG_DATA_HOME="$CM_DATA" XDG_CONFIG_HOME="$CM_CFG" \
    bash "$SRC/conveyor.sh" "$@" 2>"$err")
  CM_RC=$?
  CM_ERR=$(cat "$err")
}

# Bug caught: completion ran paths.sh/records.sh outside a git checkout, created state files, emitted invalid bash
# or zsh syntax, or accepted unsupported/missing/empty/extra shell arguments instead of exiting 2 on stderr.
t_completionoutside() {
  local CM_NOGIT CM_HOME CM_DATA CM_CFG CM_OUT CM_ERR CM_RC bash_out zsh_out bad
  cm_iso
  cm_run_src completion bash
  [ "$CM_RC" = 0 ] && [ -z "$CM_ERR" ] && [ -n "$CM_OUT" ] \
    || fail "completion bash failed outside git: rc=$CM_RC err=$CM_ERR"
  bash_out=$CM_OUT
  bash -n <<<"$bash_out" || fail "completion bash script failed bash -n"

  cm_run_src completion zsh
  [ "$CM_RC" = 0 ] && [ -z "$CM_ERR" ] && [ -n "$CM_OUT" ] \
    || fail "completion zsh failed outside git: rc=$CM_RC err=$CM_ERR"
  zsh_out=$CM_OUT
  grep -qF '#compdef conveyor conveyor.sh' <<<"$zsh_out" || fail "completion zsh missing #compdef header"
  if command -v zsh >/dev/null 2>&1; then
    zsh -n <<<"$zsh_out" || fail "completion zsh script failed zsh -n"
  fi

  # completion --help / help completion print exact usage from cmd table
  cm_run_src help completion
  [ "$CM_RC" = 0 ] && [ -z "$CM_ERR" ] && grep -qxF 'usage: conveyor.sh completion <bash|zsh>' <<<"$CM_OUT" \
    || fail "help completion wrong: rc=$CM_RC err=$CM_ERR out=$CM_OUT"
  local h_out=$CM_OUT
  cm_run_src completion --help
  [ "$CM_RC" = 0 ] && [ -z "$CM_ERR" ] && [ "$CM_OUT" = "$h_out" ] \
    || fail "completion --help did not match help completion: rc=$CM_RC err=$CM_ERR out=$CM_OUT"

  # Unsupported, empty, missing, and extra args all exit 2 on stderr
  for bad in fish pwsh ''; do
    cm_run_src completion "$bad"
    [ "$CM_RC" = 2 ] && [ -z "$CM_OUT" ] && grep -qF "unsupported shell '$bad'" <<<"$CM_ERR" \
      || fail "completion '$bad' should exit 2 on stderr: rc=$CM_RC out=$CM_OUT err=$CM_ERR"
  done
  cm_run_src completion
  [ "$CM_RC" = 2 ] && [ -z "$CM_OUT" ] && grep -qxF 'usage: conveyor.sh completion <bash|zsh>' <<<"$CM_ERR" \
    || fail "completion (no shell) should exit 2 on stderr: rc=$CM_RC out=$CM_OUT err=$CM_ERR"
  cm_run_src completion bash extra
  [ "$CM_RC" = 2 ] && [ -z "$CM_OUT" ] && grep -qxF 'usage: conveyor.sh completion <bash|zsh>' <<<"$CM_ERR" \
    || fail "completion bash extra should exit 2 on stderr: rc=$CM_RC out=$CM_OUT err=$CM_ERR"
  cm_assert_clean
}

# Bug caught: completion dropped or duplicated public cmd-table commands (including help, status, completion, project,
# or newly added ones), exposed internal `-` commands, or omitted control actions, preset/lane subcommands, or login CLIs.
t_completionstatic() {
  local CM_NOGIT CM_HOME CM_DATA CM_CFG CM_OUT CM_ERR CM_RC bash_out zsh_out shell out cmds_list cmd tok copy
  cm_iso
  cm_run_src completion bash; [ "$CM_RC" = 0 ] || fail "completion bash failed: $CM_ERR"; bash_out=$CM_OUT
  cm_run_src completion zsh; [ "$CM_RC" = 0 ] || fail "completion zsh failed: $CM_ERR"; zsh_out=$CM_OUT

  for shell in bash zsh; do
    if [ "$shell" = bash ]; then
      out=$bash_out
      cmds_list=$(sed -nE 's/^[[:space:]]*local cmds="([^"]*)"$/\1/p' <<<"$out")
    else
      out=$zsh_out
      cmds_list=$(sed -nE 's/^[[:space:]]*cmds=\(([^)]*)\)$/\1/p' <<<"$out")
    fi
    [ -n "$cmds_list" ] && [[ $cmds_list != *$'\n'* ]] \
      || fail "completion $shell missing single top-level cmds assignment"
    while IFS= read -r cmd; do
      case " $cmds_list " in
        *" $cmd "*) ;;
        *) fail "completion $shell missing public command '$cmd'" ;;
      esac
    done < <(sed -nE "s/^cmd ([a-z][a-z-]*) [a-z0-9-]+\\.sh '.*$/\\1/p" "$SRC/conveyor.sh" | sort -u)
    for cmd in help status completion project; do
      local count
      count=$(tr ' ' '\n' <<<"$cmds_list" | grep -cxF "$cmd" || true)
      [ "$count" = 1 ] \
        || fail "completion $shell expected '$cmd' once in cmds, got $count: $cmds_list"
    done
    # Internal `-` commands stay out of the top-level command list
    while IFS= read -r cmd; do
      case " $cmds_list " in
        *" $cmd "*) fail "completion $shell exposed internal command '$cmd'" ;;
      esac
    done < <(sed -nE "s/^cmd ([a-z][a-z-]*) [a-z0-9-]+\\.sh -$/\\1/p" "$SRC/conveyor.sh")
    # Control actions, preset subcommands, lane subcommands, and login CLIs
    for tok in pause resume stop cap lanes guard guard-5h atonce suite-mode fix-session build-prompt tests-from \
      suite-machine hold release refresh now adopt filing order unpin rules model reviewer judge tests fix test-fix \
      account review-account start dep-guard flakyheld land-as pr-merge push-check push-ci force depends onboarded card heals; do
      grep -qE "^[[:space:]]*(local )?control_actions=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing control action '$tok'"
    done
    for tok in list show diff apply undo putback save export import delete; do
      grep -qE "^[[:space:]]*(local )?preset_cmds=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing preset subcommand '$tok'"
    done
    for tok in research ask fast; do
      grep -qE "^[[:space:]]*(local )?lane_cmds=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing lane subcommand '$tok'"
    done
    for tok in create exec; do
      grep -qE "^[[:space:]]*(local )?lane_research_cmds=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing lane research subcommand '$tok'"
    done
    for tok in create review land reset tell; do
      grep -qE "^[[:space:]]*(local )?lane_fast_cmds=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing lane fast subcommand '$tok'"
    done
    for tok in claude codex opencode agy gh; do
      grep -qE "^[[:space:]]*(local )?login_clis=.*(^|[[:space:](\"])${tok}([[:space:])\"]|\$)" <<<"$out" \
        || fail "completion $shell missing login CLI '$tok'"
    done
  done

  # Verify dynamic derivation from conveyor.sh's cmd table with a new command
  copy=$T/$CASE/eng/conveyor
  copy_engine "$copy" || fail "copy_engine failed"
  printf 'echo zznew\n' > "$copy/commands/zznew.sh"
  sed -i "/^cmd tuning /a cmd zznew zznew.sh 'zznew <arg>'" "$copy/conveyor.sh" || fail "could not add zznew cmd"
  for shell in bash zsh; do
    out=$(cd "$CM_NOGIT" && env -u CONVEYOR_MAIN HOME="$CM_HOME" XDG_DATA_HOME="$CM_DATA" XDG_CONFIG_HOME="$CM_CFG" \
      bash "$copy/conveyor.sh" completion "$shell" 2>&1) || fail "copied engine completion $shell failed: $out"
    grep -qE "^[[:space:]]*(local )?cmds=.* zznew([[:space:])\"]|\$)" <<<"$out" \
      || fail "completion $shell did not pick up zznew from cmd table"
  done
  cm_assert_clean
}

# Bug caught: the emitted dynamic completion helper failed to complete active/blocked issue numbers and card IDs on
# retry, shut, unblock, decide, control hold, control release, and control now, or printed errors/hung on failure.
t_completiondynamic() {
  local CM_NOGIT CM_HOME CM_DATA CM_CFG CM_OUT CM_ERR CM_RC script proj bin stubdir got err
  cm_iso
  cm_run_src completion bash; [ "$CM_RC" = 0 ] || fail "completion bash failed: $CM_ERR"
  script=$T/$CASE/conveyor.bash
  printf '%s\n' "$CM_OUT" > "$script"

  proj=$T/$CASE/proj
  mkdir -p "$proj/.conveyor"
  git init -q -b main "$proj" && printf '{}\n' > "$proj/.conveyor/project.json" || fail "init proj failed"

  stubdir=$T/$CASE/stub
  mkdir -p "$stubdir"
  bin=$stubdir/conveyor
  cat > "$bin" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = status ] && [ "${2:-}" = --json ]; then
  if [ -n "${SPY_HANG:-}" ]; then sleep 15; exit 0; fi # sleep: simulate a hung status --json longer than the 2s timeout
  if [ -n "${SPY_FAIL:-}" ]; then echo "boom" >&2; exit 1; fi
  if [ -n "${SPY_BAD:-}" ]; then echo "{not json"; exit 0; fi
  printf '%s\n' '{"belt":[{"card":"c20261221T010000-main-10","issue":10}],"needsYou":{"items":[{"kind":"blocked","card":"c20261221T005000-main-14","issue":14},{"kind":"heldCards","card":"c20261221T004000-main-0","issue":0},{"kind":"before","card":null,"issue":42}]}}'
  exit 0
fi
exit 2
EOF
  chmod +x "$bin"

  err=$T/$CASE/dyn.err
  # Test every target command in bash completion inside a Conveyor checkout
  local spec
  local -a spec_args
  for spec in 'retry' 'shut' 'unblock' 'decide' 'control hold' 'control release' 'control now' 'control hold 10'; do
    read -ra spec_args <<<"$spec"
    got=$(cd "$proj" && env -u CONVEYOR_MAIN bash -c '
      . "$1"
      shift
      COMP_WORDS=("$1")
      shift
      for a in "$@"; do COMP_WORDS+=("$a"); done
      COMP_WORDS+=("")
      COMP_CWORD=$(( ${#COMP_WORDS[@]} - 1 ))
      _conveyor_complete
      printf "%s\n" "${COMPREPLY[@]}" | sort
    ' _ "$script" "$bin" "${spec_args[@]}" 2>"$err") || fail "completion exec failed for '$spec'"
    [ -z "$(cat "$err")" ] || fail "completion printed stderr for '$spec': $(cat "$err")"
    [ "$got" = $'10\n14\n42\nc20261221T004000-main-0\nc20261221T005000-main-14\nc20261221T010000-main-10' ] \
      || fail "dynamic completion mismatch for '$spec': got='$got'"
  done

  # Tilde command path (e.g. ~/.local/bin/conveyor) expands ~ via HOME before running status --json
  local tilde_home=$T/$CASE/thome
  mkdir -p "$tilde_home/.local/bin"
  ln -s "$bin" "$tilde_home/.local/bin/conveyor"
  : > "$err"
  got=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$tilde_home" bash -c '
    . "$1"
    COMP_WORDS=("~/.local/bin/conveyor" retry "")
    COMP_CWORD=2
    _conveyor_complete
    printf "%s\n" "${COMPREPLY[@]}" | sort
  ' _ "$script" 2>"$err") || fail "completion exec failed for tilde path"
  [ -z "$(cat "$err")" ] || fail "completion printed stderr for tilde path: $(cat "$err")"
  [ "$got" = $'10\n14\n42\nc20261221T004000-main-0\nc20261221T005000-main-14\nc20261221T010000-main-10' ] \
    || fail "dynamic completion mismatch for tilde path: got='$got'"

  # Silent and empty on failing status, invalid JSON, timeout, and non-Conveyor directory
  local mode
  for mode in SPY_FAIL SPY_BAD SPY_HANG; do
    # fixed limit: prove the 2s dynamic completion timeout kills the 15s hang before 5s
    got=$(cd "$proj" && env -u CONVEYOR_MAIN "$mode=1" timeout 5 bash -c '
      . "$1"
      COMP_WORDS=("$2" retry "")
      COMP_CWORD=2
      _conveyor_complete
      printf "%s" "${COMPREPLY[*]}"
    ' _ "$script" "$bin" 2>"$err") || fail "dynamic completion crashed on $mode"
    [ -z "$got" ] && [ -z "$(cat "$err")" ] || fail "dynamic completion not silent on $mode: got='$got' err='$(cat "$err")'"
  done

  got=$(cd "$CM_NOGIT" && env -u CONVEYOR_MAIN bash -c '
    . "$1"
    COMP_WORDS=("$2" retry "")
    COMP_CWORD=2
    _conveyor_complete
    printf "%s" "${COMPREPLY[*]}"
  ' _ "$script" "$bin" 2>"$err") || fail "dynamic completion crashed outside checkout"
  [ -z "$got" ] && [ -z "$(cat "$err")" ] || fail "dynamic completion not silent outside checkout: got='$got' err='$(cat "$err")'"

  cm_assert_clean
}

# Bug caught: bin/conveyor read project.json or routed completion to a pinned engine instead of the default version.
t_completionlauncher() {
  local CM_NOGIT CM_HOME CM_DATA CM_CFG def pin proj out err rc shell
  cm_iso
  bash -n "$SRC/../bin/conveyor" || fail "bin/conveyor failed bash -n"
  def=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  pin=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  mkdir -p "$CM_DATA/conveyor/versions/$def" "$CM_DATA/conveyor/versions/$pin/conveyor"
  copy_engine "$CM_DATA/conveyor/versions/$def/conveyor" || fail "copy_engine def failed"
  printf 'versions/%s/\n' "$def" > "$CM_DATA/conveyor/default-version"
  cat > "$CM_DATA/conveyor/versions/$pin/conveyor/conveyor.sh" <<'EOF'
#!/usr/bin/env bash
printf 'pinned:%s\n' "$*"
exit 42
EOF
  chmod +x "$CM_DATA/conveyor/versions/$pin/conveyor/conveyor.sh"
  err=$T/$CASE/err

  for shell in bash zsh; do
    : > "$err"
    out=$(cd "$CM_NOGIT" && env -u CONVEYOR_MAIN HOME="$CM_HOME" XDG_DATA_HOME="$CM_DATA" XDG_CONFIG_HOME="$CM_CFG" \
      bash "$SRC/../bin/conveyor" completion "$shell" 2>"$err"); rc=$?
    [ "$rc" = 0 ] && [ -z "$(cat "$err")" ] && [ -n "$out" ] \
      || fail "bin/conveyor completion $shell outside git failed: rc=$rc err=$(cat "$err")"
  done

  proj=$T/$CASE/proj
  mkdir -p "$proj/.conveyor"
  git init -q -b main "$proj" && printf '{bad json' > "$proj/.conveyor/project.json" || fail "init bad proj"
  out=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$CM_HOME" XDG_DATA_HOME="$CM_DATA" XDG_CONFIG_HOME="$CM_CFG" \
    bash "$SRC/../bin/conveyor" completion bash 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF '_conveyor_complete' <<<"$out" \
    || fail "bin/conveyor completion failed on malformed project.json: rc=$rc out=$out"

  printf '{"plugin":{"commit":"%s"}}\n' "$pin" > "$proj/.conveyor/project.json"
  for shell in bash zsh '--help'; do
    out=$(cd "$proj" && env -u CONVEYOR_MAIN HOME="$CM_HOME" XDG_DATA_HOME="$CM_DATA" XDG_CONFIG_HOME="$CM_CFG" \
      bash "$SRC/../bin/conveyor" completion "$shell" 2>&1); rc=$?
    [ "$rc" = 0 ] && [[ $out != pinned:* ]] \
      || fail "bin/conveyor completion $shell should use default version, not pinned spy: rc=$rc out=$out"
  done

  [ -z "$(ls -A "$CM_NOGIT")" ] && [ -z "$(ls -A "$CM_HOME")" ] && [ -z "$(ls -A "$CM_CFG")" ] \
    || fail "bin/conveyor completion created unexpected files"
}
