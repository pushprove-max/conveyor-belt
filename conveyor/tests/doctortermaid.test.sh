#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: doctor() optional termaid check (conveyor/lib/doctor.sh, conveyor/lib/setup.sh). Kept in its own file
# because conveyor/tests/doctorchecks.test.sh is at 590/600 lines.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug: doctor() fails, warns, misses termaid, or executes termaid/uvx when reporting optional termaid availability.
t_doctortermaid() {
  local X out notmaid b=$T/$CASE/tmbin marker=$T/$CASE/termaid.ran
  doctordone
  notmaid=$(without termaid) || fail "without termaid gave no PATH"
  mkdir -p "$b" || fail "stub directory was not made"
  printf '#!/usr/bin/env bash\necho ran > "%s"\nexit 99\n' "$marker" > "$b/termaid" \
    && chmod +x "$b/termaid" || fail "termaid stub was not made"
  out=$(cd "$S" && PATH=$b:$notmaid bash "$X" doctor 2>&1) \
    || fail "doctor failed with termaid on PATH: $out"
  [ ! -e "$marker" ] || fail "doctor executed termaid when checking PATH: $out"
  grep -qxF "ok: termaid ($b/termaid), optional for Unicode/ASCII Mermaid rendering in /terminal" <<<"$out" \
    || fail "doctor did not report installed termaid path: $out"
  ! grep -qE '^(warning|missing):.*termaid' <<<"$out" \
    || fail "doctor warned or failed on optional termaid when present: $out"
  out=$(cd "$S" && PATH=$notmaid bash "$X" doctor 2>&1) \
    || fail "doctor failed without termaid on PATH: $out"
  [ ! -e "$marker" ] || fail "doctor executed termaid when absent from PATH: $out"
  grep -qxF "note: termaid is not installed (optional) for Unicode/ASCII Mermaid rendering in /terminal (https://github.com/fasouto/termaid)" <<<"$out" \
    || fail "doctor did not report absent optional termaid: $out"
  ! grep -qE '^(warning|missing):.*termaid' <<<"$out" \
    || fail "doctor warned or failed on optional termaid when absent: $out"
}
