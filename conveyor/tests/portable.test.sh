#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: p_alive and p_started in lib/portable.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: p_alive rejects a live process when given the start text p_started recorded for it.
t_palivelive() {
  local p s ok=0
  sleep 30 & p=$! # sleep: stand-in for a live process
  s=$(p_started "$p")
  if [ -n "$s" ] && p_alive "$p" "$s"; then ok=1; fi
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || :
  [ "$ok" = 1 ] || fail "a live process ($p) with its recorded start ($s) was not alive"
}

# Bug it catches: p_alive treats a reused pid (wrong start), an ended process, a zombie or an empty start as alive.
t_palivefalse() {
  local p s zp z zs rc=0
  mkdir -p "$T/$CASE" || fail "cannot make temp dir"
  sleep 30 & p=$! # sleep: stand-in for a running then ended process
  s=$(p_started "$p")
  [ -n "$s" ] || { kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || :; fail "p_started returned no start for $p"; }
  if p_alive "$p" "Thu Jan  1 00:00:00 1970"; then rc=1; fi
  if p_alive "$p" ""; then rc=2; fi
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || :
  if p_alive "$p" "$s"; then rc=3; fi
  case $rc in
    1) fail "p_alive returned true for a wrong start time" ;;
    2) fail "p_alive returned true for an empty recorded start" ;;
    3) fail "p_alive returned true for an ended process" ;;
  esac
  # Child exits immediately while parent stays alive without reaping it, leaving a zombie (Z or ZN under low priority).
  bash -c 'true & echo $!; exec sleep 30' > "$T/$CASE/z" & zp=$! # sleep: parent stays alive without reaping the exited child
  if ! wait_until '[ -s "$T/$CASE/z" ] && [[ $(ps -o stat= -p "$(cat "$T/$CASE/z")" 2>/dev/null) =~ ^[[:space:]]*Z ]]'; then
    kill "$zp" 2>/dev/null; wait "$zp" 2>/dev/null || :
    fail "did not observe a zombie process"
  fi
  z=$(cat "$T/$CASE/z")
  zs=$(p_started "$z")
  if [ -z "$zs" ]; then
    kill "$zp" 2>/dev/null; wait "$zp" 2>/dev/null || :
    fail "a zombie had no start time"
  fi
  if p_alive "$z" "$zs"; then rc=4; fi
  kill "$zp" 2>/dev/null; wait "$zp" 2>/dev/null || :
  [ "$rc" = 0 ] || fail "p_alive returned true for a zombie ($z, start $zs)"
}

# Bug it catches: p_alive calls ps twice per check (once in p_started and once for stat), omits LC_ALL=C, or starts ps
# when the recorded start is empty.
t_palivecalls() {
  local d=$T/$CASE count got
  mkdir -p "$d/bin" || fail "cannot make stub dir"
  cat > "$d/bin/ps" <<EOF
#!/bin/sh
printf 'LC_ALL=%s %s\n' "\${LC_ALL-unset}" "\$*" >> "$d/calls"
case " \$* " in
  *" -o stat= -o lstart= -p 1234 "*) printf 'Ss+  Wed Dec 30 17:44:49 2026\n' ;;
  *" -o lstart= -p 1234 "*) printf 'Wed Dec 30 17:44:49 2026\n' ;;
  *" -o stat= -p 1234 "*) printf 'Ss+\n' ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$d/bin/ps" || fail "cannot chmod ps stub"
  : > "$d/calls"
  (
    unset LC_ALL
    PATH="$d/bin:$PATH"
    p_alive 1234 "Wed Dec 30 17:44:49 2026"
  ) || fail "p_alive returned false for live stubbed process"
  count=$(wc -l < "$d/calls")
  got=$(cat "$d/calls")
  [ "$count" = 1 ] || fail "expected 1 ps call for a live process, got $count: $got"
  [[ $got == "LC_ALL=C "* ]] || fail "p_alive did not call ps with LC_ALL=C: $got"
  : > "$d/calls"
  if (
    unset LC_ALL
    PATH="$d/bin:$PATH"
    p_alive 1234 ""
  ); then
    fail "p_alive returned true for empty start"
  fi
  [ ! -s "$d/calls" ] || fail "expected 0 ps calls for an empty start, got: $(cat "$d/calls")"
}

# Bug it catches: splitting ps output collapses internal double spaces (one-digit day of the month), keeps macOS
# padding, fails to match p_started's exact text, or misses a padded macOS zombie.
t_palivestartmatch() {
  local d=$T/$CASE s
  mkdir -p "$d/bin" || fail "cannot make stub dir"
  cat > "$d/bin/ps" <<'EOF'
#!/bin/sh
case "$*" in
  "-o lstart= -p 200") printf '  Wed Dec  2 08:02:22 2026  \n' ;;
  "-o stat= -o lstart= -p 200") printf '  Ss+   Wed Dec  2 08:02:22 2026  \n' ;;
  "-o stat= -p 200") printf '  Ss+  \n' ;;
  "-o lstart= -p 201") printf '  Wed Dec  2 08:02:22 2026  \n' ;;
  "-o stat= -o lstart= -p 201") printf '  Z     Wed Dec  2 08:02:22 2026  \n' ;;
  "-o stat= -p 201") printf '  Z    \n' ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$d/bin/ps" || fail "cannot chmod ps stub"
  s=$(PATH="$d/bin:$PATH" p_started 200) || fail "p_started failed for stubbed pid 200"
  [ "$s" = "Wed Dec  2 08:02:22 2026" ] || fail "p_started did not preserve one-digit day spacing: '$s'"
  ( PATH="$d/bin:$PATH" p_alive 200 "$s" ) || fail "p_alive did not accept p_started's text '$s'"
  if ( PATH="$d/bin:$PATH" p_alive 200 "Wed Dec 2 08:02:22 2026" ); then
    fail "p_alive accepted single-spaced day instead of p_started's double-spaced text"
  fi
  if ( PATH="$d/bin:$PATH" p_alive 201 "$s" ); then
    fail "p_alive accepted padded zombie pid 201"
  fi
}
