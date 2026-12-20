#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: doctor() wiring for WSL2 probes (conveyor/lib/setup.sh, conveyor/lib/doctor.sh). Kept in its own file
# because conveyor/tests/doctorchecks.test.sh is at 590/600 lines.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug: doctor() skips wsldoctor() on WSL2, prints shotsnote twice on WSL2, or runs WSL2 probes on non-WSL Linux.
t_doctorwslwiring() {
  local wsl_out linux_out n
  setup '[]'
  mkdir -p "$T/$CASE/wsl/proc/sys/fs/binfmt_misc" "$T/$CASE/linux/proc" "$T/$CASE/win" || fail "fixture failed"
  : > "$T/$CASE/wsl/proc/sys/fs/binfmt_misc/WSLInterop"
  printf 'Linux version 5.15.153.1-microsoft-standard-WSL2\n' > "$T/$CASE/wsl/proc/version"
  printf '/dev/sda1 / ext4 rw 0 0\nC:\\134 %s/win 9p rw,aname=drvfs 0 0\n' "$T/$CASE" > "$T/$CASE/wsl/proc/mounts"
  printf 'Linux version 6.8.0-generic\n' > "$T/$CASE/linux/proc/version"
  printf '/dev/sda1 / ext4 rw 0 0\n' > "$T/$CASE/linux/proc/mounts"
  # shellcheck disable=SC2016 # expanded inside fx_in
  SHOTS_BROWSERS=$T/$CASE/empty fx_in '
    . "$HERE/lib/setup.sh" || exit 9
    . "$HERE/lib/requires.sh" || exit 9
    . "$HERE/lib/lint.sh" || exit 9
    . "$HERE/lib/suiterecord.sh" || exit 9
    . "$HERE/lib/testfiles.sh" || exit 9
    . "$HERE/lib/install.sh" || exit 9
    . "$HERE/lib/doctor.sh" || exit 9
    P_OS=Linux P_HOSTROOT="$T/$CASE/wsl" TMPDIR="$T/$CASE/win/tmp" doctor > "$T/$CASE/wsl.out" 2>&1 || :
    P_OS=Linux P_HOSTROOT="$T/$CASE/linux" doctor > "$T/$CASE/linux.out" 2>&1 || :
  '
  [ "$RC" = 0 ] || fail "fx_in failed (exit $RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
  wsl_out=$(cat "$T/$CASE/wsl.out")
  linux_out=$(cat "$T/$CASE/linux.out")
  grep -q "^warning: TMPDIR ($T/$CASE/win/tmp) is on a Windows-mounted filesystem (9p)" <<<"$wsl_out" \
    || fail "doctor() on WSL2 missed 9p TMPDIR warning: $wsl_out"
  grep -qE '^(ok|warning): bwrap ' <<<"$wsl_out" || fail "doctor() on WSL2 missed bwrap probe: $wsl_out"
  grep -qE '^(ok|note|warning): .*(testtmpfs|/dev/shm)' <<<"$wsl_out" || fail "doctor() on WSL2 missed /dev/shm probe: $wsl_out"
  grep -qE '^(ok|note): optional gcc' <<<"$wsl_out" || fail "doctor() on WSL2 missed gcc/libjq probe: $wsl_out"
  n=$(grep -c '^note: no browser on this host, so .* takes no pictures' <<<"$wsl_out")
  [ "$n" = 1 ] || fail "doctor() on WSL2 printed shotsnote $n times (expected 1): $wsl_out"
  ! grep -qE 'WSL2 filesystem mounts|bwrap user namespaces|optional gcc|optional libjq\.so\.1' <<<"$linux_out" \
    || fail "doctor() on non-WSL Linux ran WSL2 probes: $linux_out"
}
