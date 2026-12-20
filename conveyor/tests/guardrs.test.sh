#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: runs the conveyor/guard-rs Rust unit and parity integration suite through the existing *.sh runner path
# without modifying .conveyor/test-file.sh or bypassing the Test step's isolated HOME.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner. Keep existing ~/.cargo and ~/.rustup visible before lib.sh resets HOME.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cenv=()
  [ -n "${CARGO_HOME:-}" ] || [ ! -d "${HOME:-}/.cargo" ] || _cenv+=("CARGO_HOME=$HOME/.cargo")
  [ -n "${RUSTUP_HOME:-}" ] || [ ! -d "${HOME:-}/.rustup" ] || _cenv+=("RUSTUP_HOME=$HOME/.rustup")
  CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
    CONVEYOR_SHELL_TEST_FILE=$0 exec env "${_cenv[@]}" bash "$(dirname "$0")/../conveyor.test.sh"
fi
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Catches any regression in conveyor/guard-rs unit or parity tests across dispatch, run, and eval.
t_guardrs() {
  local cargo_bin real_cargo cand_ch ch rh cenv=()
  cargo_bin=$(command -v cargo || true)
  # Optional build tool: skip cleanly on hosts without cargo, as healsengine22.test.sh skips without gcc.
  [ -n "$cargo_bin" ] || return 0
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
