#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: runs the conveyor/guard-rs Rust unit and parity integration suite through the existing *.sh runner path
# without modifying .conveyor/test-file.sh or bypassing the Test step's isolated HOME.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner. Keep existing ~/.cargo and ~/.rustup visible before lib.sh resets HOME.
# Populate _cenv with existing ~/.cargo and ~/.rustup before lib.sh resets HOME; under older traced runs
# (before fileeach.sh's fe_traceenv), recover them from XDG_DATA_HOME when HOME lacks them.
guardrs_cenv() {
  local cbase=${HOME:-} xbase=''
  _cenv=()
  [ -z "${CONVEYOR_DEPS_OUT:-}" ] || [[ ${XDG_DATA_HOME:-} != */.local/share ]] || xbase=${XDG_DATA_HOME%/.local/share}
  if [ -z "${CARGO_HOME:-}" ]; then
    if [ -n "$cbase" ] && [ -d "$cbase/.cargo" ]; then _cenv+=("CARGO_HOME=$cbase/.cargo")
    elif [ -n "$xbase" ] && [ -d "$xbase/.cargo" ]; then _cenv+=("CARGO_HOME=$xbase/.cargo"); fi
  fi
  if [ -z "${RUSTUP_HOME:-}" ]; then
    if [ -n "$cbase" ] && [ -d "$cbase/.rustup" ]; then _cenv+=("RUSTUP_HOME=$cbase/.rustup")
    elif [ -n "$xbase" ] && [ -d "$xbase/.rustup" ]; then _cenv+=("RUSTUP_HOME=$xbase/.rustup"); fi
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  guardrs_cenv
  CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
    CONVEYOR_SHELL_TEST_FILE=$0 exec env "${_cenv[@]}" bash "$(dirname "$0")/../conveyor.test.sh"
fi
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

guardrs_run() {
  local cargo_bin real_cargo cand_ch ch rh cenv=()
  cargo_bin=$(command -v cargo || true)
  if [ -z "$cargo_bin" ] && [ -n "${CARGO_HOME:-}" ] && [ -x "$CARGO_HOME/bin/cargo" ]; then
    cargo_bin=$CARGO_HOME/bin/cargo
  fi
  [ -n "$cargo_bin" ] || fail "cargo is not on PATH; conveyor/guard-rs unit and parity tests cannot run (add cargo's bin directory to PATH or set CARGO_HOME)"
  ch=${CARGO_HOME:-}
  rh=${RUSTUP_HOME:-}
  # fileeach.sh and tests/lib.sh isolate HOME; recover CARGO_HOME/RUSTUP_HOME from the cargo binary already on PATH
  # when the caller did not export them (without probing passwd or adding directories to PATH).
  if [ -z "$ch" ] || [ -z "$rh" ]; then
    real_cargo=$(p_realpath "$cargo_bin" 2>/dev/null || printf '%s\n' "$cargo_bin")
    if [[ $real_cargo == */bin/* ]]; then
      cand_ch=${real_cargo%/bin/*}
      [ -n "$ch" ] || { { [[ $cand_ch == */.cargo ]] || [ -d "$cand_ch/registry" ]; } && [ -d "$cand_ch" ] && ch=$cand_ch; } || :
      [ -n "$rh" ] || { [[ $cand_ch == */.cargo ]] && [ -d "${cand_ch%/.cargo}/.rustup" ] && rh=${cand_ch%/.cargo}/.rustup; } || :
    fi
  fi
  [ -z "$ch" ] || cenv+=("CARGO_HOME=$ch")
  [ -z "$rh" ] || cenv+=("RUSTUP_HOME=$rh")
  # Runs cargo test directly because .conveyor/test-file.sh supports .sh, .mjs, and .py files only.
  env "${cenv[@]}" CARGO_TARGET_DIR="$T/$CASE/target" "$cargo_bin" test \
    --manifest-path "$SRC/guard-rs/Cargo.toml" --offline --locked \
    || fail "conveyor/guard-rs cargo test failed"
}

# Runs guardrs_run with HOST_CARGO_HOME/HOST_RUSTUP_HOME (captured by lib.sh before HOME moves) when sourced.
guardrs_call() {
  (
    [ -n "${CARGO_HOME:-}" ] || [ -z "${HOST_CARGO_HOME:-}" ] || export CARGO_HOME=$HOST_CARGO_HOME
    [ -n "${RUSTUP_HOME:-}" ] || [ -z "${HOST_RUSTUP_HOME:-}" ] || export RUSTUP_HOME=$HOST_RUSTUP_HOME
    guardrs_run
  )
}

# Catches any regression in conveyor/guard-rs unit or parity tests across dispatch, run, and eval.
t_guardrs() {
  guardrs_call
}

# Bug: catches conveyor.test.sh --per-file-report (used by test.full) losing ~/.cargo and ~/.rustup when it sources
# guardrs.test.sh without executing its top-level guardrs_cenv(), or leaking HOST_CARGO_HOME/HOST_RUSTUP_HOME.
t_guardrssourced() {
  local d=$T/$CASE out
  mkdir -p "$d/real/.cargo" "$d/real/.rustup" "$d/empty" "$d/cfg" "$d/tmp" "$d/custom-c" "$d/custom-r" || fail "setup"
  # 1. lib.sh captures existing ~/.cargo and ~/.rustup before moving HOME, without exporting CARGO_HOME/RUSTUP_HOME.
  out=$(env -u CARGO_HOME -u RUSTUP_HOME HOME="$d/real" XDG_CONFIG_HOME="$d/cfg" TMPDIR="$d/tmp" \
    bash -c '. "$1/tests/lib.sh" && printf "%s|%s|%s|%s|%s\n" "$HOME" "${HOST_CARGO_HOME:-}" "${HOST_RUSTUP_HOME:-}" "${CARGO_HOME:-<unset>}" "${RUSTUP_HOME:-<unset>}"' _ "$SRC" 2>&1) \
    || fail "lib.sh failed with ~/.cargo present: $out"
  [[ $out != "$d/real|"* && $out == *"|$d/real/.cargo|$d/real/.rustup|<unset>|<unset>" ]] \
    || fail "lib.sh did not capture HOST_CARGO_HOME/HOST_RUSTUP_HOME unexported before moving HOME: $out"
  # 2. Missing ~/.cargo and ~/.rustup leave HOST_CARGO_HOME/HOST_RUSTUP_HOME empty.
  out=$(env -u CARGO_HOME -u RUSTUP_HOME HOME="$d/empty" XDG_CONFIG_HOME="$d/cfg" TMPDIR="$d/tmp" \
    bash -c '. "$1/tests/lib.sh" && printf "%s|%s\n" "${HOST_CARGO_HOME:-}" "${HOST_RUSTUP_HOME:-}"' _ "$SRC" 2>&1) \
    || fail "lib.sh failed with ~/.cargo absent: $out"
  [ "$out" = "|" ] || fail "lib.sh set HOST_CARGO_HOME/HOST_RUSTUP_HOME though ~/.cargo and ~/.rustup were absent: $out"
  # 3. Caller-supplied CARGO_HOME/RUSTUP_HOME are preserved.
  out=$(env CARGO_HOME="$d/custom-c" RUSTUP_HOME="$d/custom-r" HOME="$d/real" XDG_CONFIG_HOME="$d/cfg" TMPDIR="$d/tmp" \
    bash -c '. "$1/tests/lib.sh" && printf "%s|%s\n" "${HOST_CARGO_HOME:-}" "${HOST_RUSTUP_HOME:-}"' _ "$SRC" 2>&1) \
    || fail "lib.sh failed with caller CARGO_HOME/RUSTUP_HOME: $out"
  [ "$out" = "$d/custom-c|$d/custom-r" ] || fail "lib.sh did not preserve caller CARGO_HOME/RUSTUP_HOME: $out"
  # 4. guardrs_call forwards HOST_CARGO_HOME/HOST_RUSTUP_HOME to guardrs_run without leaking or overriding caller env.
  out=$(
    unset CARGO_HOME RUSTUP_HOME
    HOST_CARGO_HOME=$d/real/.cargo HOST_RUSTUP_HOME=$d/real/.rustup
    guardrs_run() { printf 'run:%s|%s\n' "${CARGO_HOME:-<unset>}" "${RUSTUP_HOME:-<unset>}"; }
    guardrs_call
    printf 'after:%s|%s\n' "${CARGO_HOME:-<unset>}" "${RUSTUP_HOME:-<unset>}"
    CARGO_HOME=$d/custom-c RUSTUP_HOME=$d/custom-r guardrs_call
  ) 2>&1 || fail "guardrs_call stub check failed: $out"
  [ "$out" = $'run:'"$d"$'/real/.cargo|'"$d"$'/real/.rustup\nafter:<unset>|<unset>\nrun:'"$d"$'/custom-c|'"$d"$'/custom-r' ] \
    || fail "guardrs_call did not forward HOST_CARGO_HOME/HOST_RUSTUP_HOME cleanly: $out"
}

# Bug: catches t_guardrs silently returning 0 when cargo is absent from PATH (and CARGO_HOME is unset),
# skipping all conveyor/guard-rs unit and parity tests while reporting pass.
t_guardrsnocargo() {
  local d=$T/$CASE out rc=0
  mkdir -p "$d/nocargo" "$d/home"
  # Call guardrs_run directly with a recording fail() stub instead of recursively launching conveyor.test.sh.
  out=$(
    fail() { printf 'FAIL: %s\n' "$*"; exit 1; }
    unset CARGO_HOME RUSTUP_HOME
    HOME="$d/home" PATH="$d/nocargo" guardrs_run
  ) 2>&1 || rc=$?
  [ "$rc" != 0 ] && [[ $out == *"FAIL:"*"cargo"* ]] \
    || fail "t_guardrs did not fail when cargo was absent from PATH: rc=$rc out=$out"
}

# Bug: catches guardrs.test.sh losing CARGO_HOME/RUSTUP_HOME under older traced engines (CONVEYOR_DEPS_OUT set,
# HOME moved to a missing dir, XDG_DATA_HOME still <home>/.local/share) or leaking XDG_DATA_HOME without CONVEYOR_DEPS_OUT.
t_guardrstraced() {
  local d=$T/$CASE out
  mkdir -p "$d/real/.cargo" "$d/real/.rustup" "$d/empty" "$d/partial/.cargo" "$d/other-xdg/.cargo" || fail "setup"
  # 1. Older traced run: recovers both from XDG_DATA_HOME when HOME is missing.
  out=$(unset CARGO_HOME RUSTUP_HOME; HOME="$d/missing" CONVEYOR_DEPS_OUT="$d/deps" XDG_DATA_HOME="$d/real/.local/share" guardrs_cenv && printf '%s\n' "${_cenv[@]}")
  [ "$out" = $'CARGO_HOME='"$d"$'/real/.cargo\nRUSTUP_HOME='"$d"$'/real/.rustup' ] \
    || fail "traced fallback missed CARGO_HOME/RUSTUP_HOME: $out"
  # 2. Without CONVEYOR_DEPS_OUT, XDG_DATA_HOME does not leak into _cenv.
  out=$(unset CARGO_HOME RUSTUP_HOME CONVEYOR_DEPS_OUT; HOME="$d/empty" XDG_DATA_HOME="$d/real/.local/share" guardrs_cenv && printf '%s' "${_cenv[*]}")
  [ -z "$out" ] || fail "guardrs_cenv leaked XDG_DATA_HOME without CONVEYOR_DEPS_OUT: $out"
  # 3. HOME takes precedence over XDG_DATA_HOME, falling back per variable.
  out=$(unset CARGO_HOME RUSTUP_HOME; HOME="$d/partial" CONVEYOR_DEPS_OUT="$d/deps" XDG_DATA_HOME="$d/real/.local/share" guardrs_cenv && printf '%s\n' "${_cenv[@]}")
  [ "$out" = $'CARGO_HOME='"$d"$'/partial/.cargo\nRUSTUP_HOME='"$d"$'/real/.rustup' ] \
    || fail "guardrs_cenv did not prefer HOME over XDG_DATA_HOME per variable: $out"
  # 4. Non-standard XDG_DATA_HOME (not */.local/share) and root /.local/share are ignored.
  out=$(unset CARGO_HOME RUSTUP_HOME; HOME="$d/empty" CONVEYOR_DEPS_OUT="$d/deps" XDG_DATA_HOME="$d/other-xdg" guardrs_cenv && printf '%s' "${_cenv[*]}")
  [ -z "$out" ] || fail "guardrs_cenv used non-standard XDG_DATA_HOME: $out"
  out=$(unset CARGO_HOME RUSTUP_HOME; HOME="$d/empty" CONVEYOR_DEPS_OUT="$d/deps" XDG_DATA_HOME="/.local/share" guardrs_cenv && printf '%s' "${_cenv[*]}")
  [ -z "$out" ] || fail "guardrs_cenv used root /.local/share: $out"
  # 5. Caller-supplied CARGO_HOME and RUSTUP_HOME are never overwritten.
  out=$(CARGO_HOME="$d/c" RUSTUP_HOME="$d/r" HOME="$d/real" CONVEYOR_DEPS_OUT="$d/deps" XDG_DATA_HOME="$d/real/.local/share" guardrs_cenv && printf '%s' "${_cenv[*]}")
  [ -z "$out" ] || fail "guardrs_cenv overrode caller CARGO_HOME/RUSTUP_HOME: $out"
}

# Shared fixture for CONVEYOR_GUARD_BIN wrapper tests: stub binary, $VERSIONS binaries, hook, settings, and runner helper.
gb_prep() {
  local d=$T/$CASE
  GB_WT=$d/wt GB_XDG=$d/xdg GB_HOME=$d/home
  GB_BIN=$GB_XDG/conveyor/bin/conveyor-guard
  GB_V1=$GB_XDG/conveyor/versions/0123456789abcdef0123456789abcdef01234567/conveyor-guard
  GB_V2=$GB_HOME/.local/share/conveyor/versions/fedcba9876543210fedcba9876543210fedcba98/conveyor-guard
  GB_OUTER=$d/outer/conveyor-guard
  GB_HOOK=$d/hook.sh GB_SFILE=$d/s.json
  GB_CALL='{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo orig"}}'
  mkdir -p "$GB_WT" "$GB_XDG/conveyor/bin" "${GB_V1%/*}" "${GB_V2%/*}" "$d/outer"
  printf '%s\n' '#!/usr/bin/env bash' "printf 'hook\n' >> '$d/hook.log'" "exit 0" > "$GB_HOOK" && chmod +x "$GB_HOOK"
  jq -n --arg h "$GB_HOOK" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:("bash "+($h|@sh)),onFailure:"block",timeout:10}]}]}}' > "$GB_SFILE"
  cat > "$GB_OUTER" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
cat >> "$STUB_IN"
printf '%s' "${STUB_OUT:-}"
printf '%s' "${STUB_ERR:-}" >&2
exit "${STUB_RC:-0}"
EOF
  cp "$GB_OUTER" "$GB_BIN" && cp "$GB_OUTER" "$GB_V1" && cp "$GB_OUTER" "$GB_V2" && chmod +x "$GB_BIN" "$GB_V1" "$GB_V2" "$GB_OUTER"
}

gb_runw() { # <wrapper> <env-k=v>... -- <args...>
  local d=$T/$CASE ww=$1 ev=(); shift
  while [ "$1" != -- ]; do ev+=("$1"); shift; done; shift
  rm -f "$d/hook.log" "$d/stub.log" "$d/stub.in" "$d/w.out" "$d/w.err"
  GB_RC=0
  printf '%s' "$GB_CALL" | env -u CONVEYOR_GUARD_BIN XDG_DATA_HOME="$GB_XDG" HOME="$GB_HOME" \
    CLAUDE_PROJECT_DIR="$GB_WT" CONVEYOR_PROJECT_DIR="$GB_WT" STUB_LOG="$d/stub.log" STUB_IN="$d/stub.in" \
    "${ev[@]}" bash "$ww" "$@" > "$d/w.out" 2> "$d/w.err" || GB_RC=$?
  GB_OUT=$(cat "$d/w.out"); GB_ERR=$(cat "$d/w.err")
}

# Bug: catches regressions where guard-dispatch.sh, guardrun.sh, or opencode/guard.sh ignores CONVEYOR_GUARD_BIN,
# fails to default unset/empty to sh, fails to exec with exact mode/args/stdin before any hook runs, passes a
# relative --conveyor-dir, rejects a symlink outside $VERSIONS, or drops CONVEYOR_GUARD_BIN through opencode/screen.mjs.
t_guardbin() {
  local d=$T/$CASE w args spec pair out rc
  gb_prep
  for spec in "unset" "CONVEYOR_GUARD_BIN=" "CONVEYOR_GUARD_BIN=sh"; do
    local -a sel=(); [ "$spec" = unset ] || sel=("$spec")
    for w in "$SRC/guard-dispatch.sh" "$SRC/guardrun.sh" "$SRC/opencode/guard.sh"; do
      case $w in */guard.sh) set -- "$GB_SFILE" ;; *) set -- 10 "bash '$GB_HOOK'" ;; esac
      gb_runw "$w" "${sel[@]}" -- "$@"
      [ "$GB_RC" = 0 ] && [ -s "$d/hook.log" ] && [ ! -e "$d/stub.log" ] \
        || fail "$spec on $w: rc=$GB_RC hook=$(cat "$d/hook.log" 2>/dev/null) stub=$(cat "$d/stub.log" 2>/dev/null) err=$GB_ERR"
    done
  done
  for pair in "$SRC/guard-dispatch.sh|dispatch --conveyor-dir $SRC 10 bash '$GB_HOOK'" \
              "$SRC/guardrun.sh|run 10 bash '$GB_HOOK'" \
              "$SRC/opencode/guard.sh|eval $GB_SFILE"; do
    w=${pair%%|*}; args=${pair#*|}
    case $w in */guard.sh) set -- "$GB_SFILE" ;; *) set -- 10 "bash '$GB_HOOK'" ;; esac
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 0 ] && [ ! -e "$d/hook.log" ] && [ "$(cat "$d/stub.log")" = "$args" ] && [ "$(cat "$d/stub.in")" = "$GB_CALL" ] \
      || fail "rust exec $w: rc=$GB_RC stub=$(cat "$d/stub.log" 2>/dev/null) want=$args err=$GB_ERR"
  done
  rm -f "$d/hook.log" "$d/stub.log" "$d/stub.in"
  rc=0; printf '%s' "$GB_CALL" | (cd "$SRC" && env CONVEYOR_GUARD_BIN=rust XDG_DATA_HOME="$GB_XDG" HOME="$GB_HOME" \
    CLAUDE_PROJECT_DIR="$GB_WT" CONVEYOR_PROJECT_DIR="$GB_WT" STUB_LOG="$d/stub.log" STUB_IN="$d/stub.in" \
    bash ./guard-dispatch.sh 10 "bash '$GB_HOOK'") > "$d/w.out" 2> "$d/w.err" || rc=$?
  [ "$rc" = 0 ] && [ ! -e "$d/hook.log" ] && [ "$(cat "$d/stub.log")" = "dispatch --conveyor-dir $SRC 10 bash '$GB_HOOK'" ] \
    || fail "relative rust dispatch: rc=$rc stub=$(cat "$d/stub.log" 2>/dev/null) err=$(cat "$d/w.err")"
  ln -sf "$GB_OUTER" "$GB_BIN"
  gb_runw "$SRC/guardrun.sh" CONVEYOR_GUARD_BIN=rust -- 10 "bash '$GB_HOOK'"
  [ "$GB_RC" = 0 ] && [ ! -e "$d/hook.log" ] && [ "$(cat "$d/stub.log")" = "run 10 bash '$GB_HOOK'" ] \
    || fail "symlink outside VERSIONS refused: rc=$GB_RC err=$GB_ERR"
  command -v node >/dev/null || fail "node is needed to verify screen.mjs handoff"
  rm -f "$d/hook.log" "$d/stub.log" "$d/stub.in"
  out=$(env CONVEYOR_GUARD_BIN=rust XDG_DATA_HOME="$GB_XDG" HOME="$GB_HOME" STUB_LOG="$d/stub.log" STUB_IN="$d/stub.in" \
    STUB_OUT='{"updatedInput":{"command":"echo rw"}}' node --input-type=module -e \
    'const { screen } = await import(process.argv[1]); console.log(JSON.stringify(screen(process.argv[2], process.argv[3], process.argv[3], "s1", "Bash", { command: "echo hi" })))' \
    "$SRC/opencode/screen.mjs" "$GB_SFILE" "$GB_WT" 2>&1) || fail "screen.mjs rust failed: $out"
  [ "$out" = '{"command":"echo rw"}' ] && [ ! -e "$d/hook.log" ] && [ "$(cat "$d/stub.log")" = "eval $GB_SFILE" ] \
    || fail "screen.mjs handoff mismatch: out=$out stub=$(cat "$d/stub.log" 2>/dev/null)"
}

# Bug: catches regressions where wrappers fall back to sh after exec/start (rc 1, 2, 124), accept invalid
# CONVEYOR_GUARD_BIN values, accept missing/non-exec/broken binaries, or allow paths resolving inside $VERSIONS/<sha>.
t_guardbinrefuse() {
  local d=$T/$CASE w code rc
  gb_prep
  for code in 1 2 124; do
    for w in "$SRC/guard-dispatch.sh" "$SRC/guardrun.sh" "$SRC/opencode/guard.sh"; do
      case $w in */guard.sh) set -- "$GB_SFILE" ;; *) set -- 10 "bash '$GB_HOOK'" ;; esac
      gb_runw "$w" CONVEYOR_GUARD_BIN=rust STUB_RC="$code" STUB_OUT="out-$code" STUB_ERR="boom-$code" -- "$@"
      [ "$GB_RC" = "$code" ] && [ "$GB_OUT" = "out-$code" ] && [ "$GB_ERR" = "boom-$code" ] && [ ! -e "$d/hook.log" ] && [ -s "$d/stub.log" ] \
        || fail "no-fallback rc=$code on $w: got rc=$GB_RC out=$GB_OUT err=$GB_ERR hook=$(cat "$d/hook.log" 2>/dev/null)"
    done
  done
  for w in "$SRC/guard-dispatch.sh" "$SRC/guardrun.sh" "$SRC/opencode/guard.sh"; do
    case $w in */guard.sh) set -- "$GB_SFILE" ;; *) set -- 10 "bash '$GB_HOOK'" ;; esac
    rm -f "$GB_BIN" && cp "$GB_OUTER" "$GB_BIN" && chmod +x "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=bogus -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [ ! -e "$d/stub.log" ] && [[ $GB_ERR == *invalid* ]] \
      || fail "invalid env not refused on $w: rc=$GB_RC err=$GB_ERR"
    rm -f "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [[ $GB_ERR == *"missing or not executable"* && $GB_ERR == *"conveyor/guard-rs"* && $GB_ERR == *"unset CONVEYOR_GUARD_BIN"* ]] \
      || fail "missing binary not refused with fix steps on $w: rc=$GB_RC err=$GB_ERR"
    cp "$GB_OUTER" "$GB_BIN" && chmod -x "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [[ $GB_ERR == *"missing or not executable"* ]] \
      || fail "non-exec binary not refused on $w: rc=$GB_RC err=$GB_ERR"
    ln -sf "$GB_V1" "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [ ! -e "$d/stub.log" ] && [[ $GB_ERR == *"resolves inside"* ]] \
      || fail "symlink to XDG VERSIONS not refused on $w: rc=$GB_RC err=$GB_ERR"
    ln -sf "$GB_V2" "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [ ! -e "$d/stub.log" ] && [[ $GB_ERR == *"resolves inside"* ]] \
      || fail "symlink to HOME VERSIONS not refused on $w: rc=$GB_RC err=$GB_ERR"
    rm -f "$GB_BIN" && printf '#!/no/such/interpreter\n' > "$GB_BIN" && chmod +x "$GB_BIN"
    gb_runw "$w" CONVEYOR_GUARD_BIN=rust -- "$@"
    [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [[ $GB_ERR == *"failed to exec"* ]] \
      || fail "exec failure fell back on $w: rc=$GB_RC err=$GB_ERR"
    rm -f "$d/hook.log" "$d/stub.log"
    rc=0; printf '%s' "$GB_CALL" | env -u XDG_DATA_HOME -u HOME CONVEYOR_GUARD_BIN=rust \
      CLAUDE_PROJECT_DIR="$GB_WT" CONVEYOR_PROJECT_DIR="$GB_WT" bash "$w" "$@" > /dev/null 2> "$d/w.err" || rc=$?
    [ "$rc" = 2 ] && [ ! -e "$d/hook.log" ] && grep -qF "needs XDG_DATA_HOME or HOME" "$d/w.err" \
      || fail "missing HOME/XDG not refused on $w: rc=$rc err=$(cat "$d/w.err")"
  done
  ln -sf "$GB_V2" "$GB_BIN"
  gb_runw "$SRC/guardrun.sh" CONVEYOR_GUARD_BIN=rust XDG_DATA_HOME="$GB_XDG/conveyor/.." -- 10 "bash '$GB_HOOK'"
  [ "$GB_RC" = 2 ] && [ ! -e "$d/hook.log" ] && [ ! -e "$d/stub.log" ] && [[ $GB_ERR == *"resolves inside"* ]] \
    || fail ".. traversal into HOME VERSIONS not refused: rc=$GB_RC err=$GB_ERR"
}

# Bug: catches regressions where CONVEYOR_GUARD_BIN=rust leaks from the caller into testonce(), .conveyor/test-file.sh,
# or the hook tests that call guard-dispatch.sh directly (causing dependency-addition-guard.test.sh:113 to fail on a
# missing binary and adversarial-review-gate.test.sh:53 to pass on exit 2 without running the review gate).
t_guardbinenv() {
  local d=$T/$CASE repo=${SRC%/*} out rc
  setup '[]'
  mkdir -p "$d/wt" "$d/repo/.conveyor" "$d/cfg" || fail "could not create fixture folders"
  fx_in "CONVEYOR_GUARD_BIN=rust testonce '$d/wt' 'printf \"%s\\n\" \"CONVEYOR_GUARD_BIN=\${CONVEYOR_GUARD_BIN:-unset}\"'"
  [ "$(cat "$d/wt.test")" = "CONVEYOR_GUARD_BIN=unset" ] \
    || fail "testonce() leaked CONVEYOR_GUARD_BIN: $(cat "$d/wt.test" 2>&1)"
  cp "$repo/.conveyor/test-file.sh" "$repo/.conveyor/test-share.sh" "$d/repo/.conveyor/" || fail "could not copy test-file.sh"
  printf '%s\n' 'printf "%s\n" "CONVEYOR_GUARD_BIN=${CONVEYOR_GUARD_BIN:-unset}"' > "$d/repo/probe.sh"
  rc=0; out=$(env XDG_CONFIG_HOME="$d/cfg" CONVEYOR_GUARD_BIN=rust bash "$d/repo/.conveyor/test-file.sh" probe.sh 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ "$out" = "CONVEYOR_GUARD_BIN=unset" ] \
    || fail "test-file.sh leaked CONVEYOR_GUARD_BIN: rc=$rc out=$out"
  # Runs these two hook test files directly because their top-level unset protects direct invocation outside testonce()
  # and test-file.sh; a synthetic probe cannot catch a hook test losing its own unset or weak exit-code check.
  rc=0; out=$(env -u CONVEYOR_PROJECT_DIR CONVEYOR_GUARD_BIN=rust bash "$repo/.claude/hooks/__tests__/dependency-addition-guard.test.sh" 2>&1) || rc=$?
  [ "$rc" = 0 ] && [[ $out != *"CONVEYOR_GUARD_BIN=rust cannot run"* ]] \
    || fail "dependency-addition-guard.test.sh failed with CONVEYOR_GUARD_BIN=rust: rc=$rc out=$out"
  rc=0; out=$(env -u CONVEYOR_PROJECT_DIR CONVEYOR_GUARD_BIN=rust bash "$repo/.claude/hooks/__tests__/adversarial-review-gate.test.sh" 2>&1) || rc=$?
  [ "$rc" = 0 ] && [[ $out == *"BLOCKED: review gate cannot resolve missing"* && $out != *"CONVEYOR_GUARD_BIN=rust cannot run"* ]] \
    || fail "adversarial-review-gate.test.sh did not run the review gate with CONVEYOR_GUARD_BIN=rust: rc=$rc out=$out"
}
