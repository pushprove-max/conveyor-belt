#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: doctor() bundled termaid check (conveyor/lib/doctor.sh, conveyor/lib/setup.sh). Kept in its own file
# because conveyor/tests/doctorchecks.test.sh is at 590/600 lines.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug: doctor() falls back to PATH lookup, runs termaid/uvx, misses or hardcodes vendor/termaid/VERSION, skips the
# Python 3.9+ fallback/absence check, or warns/fails on optional missing Python when reporting bundled termaid.
t_doctortermaid() {
  local X out notmaid nopy b=$T/$CASE/tmbin pb=$T/$CASE/pybin marker=$T/$CASE/termaid.ran verfile ver realpy
  doctordone
  verfile=$D/conveyor/vendor/termaid/VERSION
  IFS= read -r ver < "$verfile" || [ -n "$ver" ] || fail "bundled termaid VERSION file could not be read: $verfile"
  ver=${ver%$'\r'}
  [ -n "$ver" ] || fail "bundled termaid VERSION file is empty: $verfile"

  # Bundled version is reported with Python 3.9+ on PATH; a decoy termaid on PATH is never executed.
  notmaid=$(without termaid) || fail "without termaid gave no PATH"
  mkdir -p "$b" || fail "stub directory was not made"
  printf '#!/usr/bin/env bash\necho ran > "%s"\nexit 99\n' "$marker" > "$b/termaid" \
    && chmod +x "$b/termaid" || fail "termaid stub was not made"
  out=$(cd "$S" && PATH=$b:$notmaid bash "$X" doctor 2>&1) \
    || fail "doctor failed with bundled termaid and Python 3.9+: $out"
  [ ! -e "$marker" ] || fail "doctor executed termaid when checking bundled version: $out"
  grep -qxF "ok: termaid $ver (bundled; Python 3.9+ at $notmaid/python3)" <<<"$out" \
    || fail "doctor did not report bundled termaid version and python3 path ($ver): $out"
  ! grep -qE '^(warning|missing): (bundled )?termaid' <<<"$out" \
    || fail "doctor warned or failed on bundled termaid when Python 3.9+ is present: $out"

  # python3 older than 3.9 falls back to python 3.9+.
  nopy=$(without python3 python) || fail "without python3 python gave no PATH"
  realpy=$(type -P python3) || fail "python3 not found for fallback test"
  mkdir -p "$pb" || fail "python stub directory was not made"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$pb/python3" && chmod +x "$pb/python3" || fail "python3 stub was not made"
  ln -s "$realpy" "$pb/python" || fail "python fallback link failed"
  out=$(cd "$S" && PATH="$pb:$nopy" bash "$X" doctor 2>&1) || :
  grep -qxF "ok: termaid $ver (bundled; Python 3.9+ at $pb/python)" <<<"$out" \
    || fail "doctor did not fall back to python 3.9+ for bundled termaid: $out"
  ! grep -qE '^(warning|missing): (bundled )?termaid' <<<"$out" \
    || fail "doctor warned or failed on bundled termaid with python fallback: $out"

  # No Python 3.9+ on PATH reports a note with the bundled version and does not warn/fail for termaid.
  rm -f "$pb/python" || fail "python fallback link was not removed"
  out=$(cd "$S" && PATH="$pb:$nopy" bash "$X" doctor 2>&1) || :
  grep -qxF "note: termaid $ver (bundled), needs Python 3.9 or later on PATH for Mermaid rendering" <<<"$out" \
    || fail "doctor did not report missing Python 3.9+ for bundled termaid: $out"
  ! grep -qE '^(warning|missing): (bundled )?termaid' <<<"$out" \
    || fail "doctor warned or failed on bundled termaid without Python 3.9+: $out"

  # Missing VERSION warns instead of hardcoding a version string.
  rm -f "$verfile" || fail "VERSION copy was not removed"
  out=$(cd "$S" && PATH=$notmaid bash "$X" doctor 2>&1) \
    || fail "doctor failed when bundled termaid VERSION was missing: $out"
  grep -qxF "warning: bundled termaid version file is missing or empty ($verfile)" <<<"$out" \
    || fail "doctor did not warn when bundled termaid VERSION was missing: $out"
  ! grep -qE '^ok: termaid ' <<<"$out" \
    || fail "doctor reported ok for termaid with missing VERSION: $out"
}
