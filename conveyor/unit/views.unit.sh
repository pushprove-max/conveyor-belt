# SPDX-License-Identifier: Apache-2.0
# Unit cases of the views' descriptor checks, run by unit.sh (its header says how).
# unit: conveyor/lib/views.sh
# shellcheck source=conveyor/lib/portable.sh
. "$SRC/lib/portable.sh"
# shellcheck disable=SC2034 # read by views.sh as it loads its parts and jq programs (paths.sh sets them in the engine)
HERE=$SRC CODE=$SRC
# shellcheck source=conveyor/lib/views.sh
. "$SRC/lib/views.sh"

# Bug (#2864): qsay read its output descriptor (SNAPSAY, else stderr) as /dev/null by
# `[ /dev/fd/<n> -ef /dev/null ]`, false on macOS, so a line said to /dev/null was still noted in $QUARANTINE.said as
# said, and never said again. To /dev/null no line is noted; to a file, or to stderr when SNAPSAY is unset, it is. The
# check is p_fdis's (logged to $d/fdis), as Linux's -ef gives the same answer as p_fdis.
u_qsayfdis() {
  local line n o # d is no local: its EXIT trap runs after the case returns, in its own subshell (unit.sh)
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  # shellcheck disable=SC2034 # read by qsay
  QUARANTINE=$d/q STATE=$d/cards.jsonl RETRIED=$d/retried ARCHIVE=$d/archive
  line=$(printf 'moved\t%s' "$(jq -cn '{record: ({card: "c1"} | tojson)}')") && exec {n}>/dev/null {o}>>"$d/out" \
    || fail "the fixture could not be made"
  eval "p_fdis0() $(declare -f p_fdis | tail -n +2)"
  p_fdis() { echo "$1 $2" >> "$d/fdis"; p_fdis0 "$@"; }
  SNAPSAY=$n qsay "$line"
  [ ! -e "$d/q.said" ] || fail "a line said to /dev/null is noted as said: $(cat "$d/q.said")"
  grep -qsx "$n /dev/null" "$d/fdis" || fail "the descriptor was not read through p_fdis: $(cat "$d/fdis" 2>&1)"
  (unset SNAPSAY; qsay "$line" 2>/dev/null)
  [ ! -e "$d/q.said" ] || fail "a line said to a stderr of /dev/null is noted as said: $(cat "$d/q.said")"
  SNAPSAY=$o qsay "$line"
  grep -q 'set-aside record of card c1' "$d/out" && [ "$(wc -l < "$d/q.said")" = 1 ] \
    || fail "a line said to a file is not said and noted once: $(cat "$d/out" "$d/q.said" 2>&1)"
  rm "$d/q.said" && (unset SNAPSAY; qsay "$line" 2>>"$d/err") && grep -q 'card c1' "$d/err" && [ -s "$d/q.said" ] \
    || fail "a line said to stderr, a file, with SNAPSAY unset is not said and noted: $(cat "$d/err" "$d/q.said" 2>&1)"
}
