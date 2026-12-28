#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Source this in the session shell so Codex does not see rm -f in every test command.
# The CPU seconds of a call are its shell's children's user and system times (`times`, written to a file: in a
# `$( )` it reads 0). Jobs still running at its end are not the shell's children it waited for, so a process left
# behind samples their CPU seconds every second until they end, with their live descendants' and the children they
# reaped (/proc on Linux, `ps -S` on macOS), and adds the largest sample: the CPU of their last second is not seen.
__cv_log=$1
__cv_tree() {
  if [ -r /proc/self/stat ]; then
    cat /proc/[0-9]*/stat 2>/dev/null | sed 's/ (.*) / /' | awk -v t="$(getconf CLK_TCK)" '{ print $1, $3, ($13 + $14 + $15 + $16) / t }'
  else
    ps -S -A -o pid= -o ppid= -o time= | awk '{ n = split($3, a, /[-:]/); s = 0; for (i = 1; i <= n; i++) s = s * 60 + a[i]; print $1, $2, s }'
  fi | awk -v r="$*" '{ p[NR] = $1; q[NR] = $2; c[NR] = $3 } END { split(r, a, " "); for (i in a) k[a[i]] = 1
    do { m = 0; for (i = 1; i <= NR; i++) if (!(p[i] in k) && (q[i] in k)) { k[p[i]] = 1; m = 1 } } while (m)
    for (i = 1; i <= NR; i++) if (p[i] in k) tot += c[i]; printf "%.1f\n", tot + 0 }'
}
__cv_end() {
  local j t m=0 c p
  times > "$__cv_log.$$" 2>/dev/null
  t=$(awk 'NR == 2 { for (i = 1; i <= NF; i++) { split($i, a, "m"); s += a[1] * 60 + a[2] } } END { printf "%.1f\n", s + 0 }' "$__cv_log.$$")
  rm -f "$__cv_log.$$"
  j=$(jobs -p)
  if [ -z "$j" ]; then echo "$t" >> "$__cv_log"; return; fi
  (
    while :; do
      c=$(__cv_tree $j); m=$(awk -v a="$m" -v b="$c" 'BEGIN { print (b > a ? b : a) }')
      for p in $j; do kill -0 "$p" 2>/dev/null && { sleep 1; continue 2; }; done
      break
    done
    awk -v a="$t" -v b="$m" 'BEGIN { printf "%.1f\n", a + b }' >> "$__cv_log"
  ) </dev/null >/dev/null 2>&1 &
}
trap __cv_end EXIT
