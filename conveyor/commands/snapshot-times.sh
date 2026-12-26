# SPDX-License-Identifier: Apache-2.0
# Stage-timing helpers for commands/snapshot.sh (sourced by it with HERE, ST, KEPT and PYMOD set).
SNAPTIMES=$ST/snapshot.json.times
SNAPSTAGES='lockWait gap github facts records python rows archive tests pricing history parts write publish total'
declare -A SNAPT=()

# snaptimereset: clears SNAPT before the writer's next build.
snaptimereset() { SNAPT=(); }

# snaptime <stage> <since>: adds the time from <since> (microseconds, as SNAPT0) to now to that stage of SNAPT. With
# CONVEYOR_SNAPSTAGES set (the live feed's run_snapshot, pylib/watch.py), the stages so far are written to the file it
# names as one line {<stage>: seconds} (snapstages): a build the feed kills at its limit never reaches snaptimesadd,
# and the feed's line for it (snapshot_timed_out) has the stages it finished.
snaptime() {
  local n=${EPOCHREALTIME/[.,]/} s; local -A py=()
  SNAPT[$1]=$((${SNAPT[$1]:-0} + 10#$n - 10#$2))
  [ -z "${CONVEYOR_SNAPSTAGES:-}" ] || { snapstages; printf '{%s}\n' "$s" > "$CONVEYOR_SNAPSTAGES"; } 2>/dev/null || :
}
# snapstages: into the caller's s, the stages of the caller's py (the Python build's, snappytimes) or else of SNAPT, as
# JSON members "<stage>":<seconds, 3 decimals>, each stage in its order and only a stage that ran.
snapstages() {
  local k v; s=''
  for k in lockWait gap github facts records python rows archive tests pricing history parts write publish total; do
    if [ -n "${py[$k]:-}" ]; then v=${py[$k]}
    elif [ -n "${SNAPT[$k]:-}" ]; then printf -v v '%d.%03d' $((SNAPT[$k] / 1000000)) $((SNAPT[$k] % 1000000 / 1000))
    else continue; fi
    s+="${s:+,}\"$k\":$v"
  done
}
# The Python build's stages (pylib/snapshot/assemble.py run(), with the fact times=1), from its one line of KEPT.err
# `snaptimes <stage>=<seconds, 3 decimals>...`, into snaptimesadd's py. Only those stages, each once, in that shape: any
# other line that starts so, or a second one, is said on stderr with its file and line, and no Python stage is kept.
# SNAPPYSTAGES: assemble.py's STAGES, the stages that line may give.
SNAPPYSTAGES=' records rows archive tests pricing history parts write '
snappytimes() {
  local l n=0 w ws at='' bad=''; local -A got=()
  { while IFS= read -r l; do
      n=$((n + 1)); [[ $l == 'snaptimes '* ]] || continue
      if [ -n "$at" ]; then bad="a second snaptimes line (the first is line $at)"; break; fi
      at=$n; read -ra ws <<<"${l#snaptimes }"
      for w in "${ws[@]}"; do
        [[ $w =~ ^([a-z]+)=([0-9]+\.[0-9]{3})$ ]] && [[ $SNAPPYSTAGES == *" ${BASH_REMATCH[1]} "* ]] && [ -z "${got[${BASH_REMATCH[1]}]:-}" ] \
          || { bad="not snaptimes <stage>=<seconds> of the stages$SNAPPYSTAGES each once: $w"; break 2; }
        got[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
      done
    done < "$KEPT.err"; } 2>/dev/null
  if [ -n "$bad" ]; then echo "conveyor: $KEPT.err line $n is $bad; the build's Python stage times are left out" >&2; return 0; fi
  for w in "${!got[@]}"; do py[$w]=${got[$w]}; done
}
# Appends this build's stage times to SNAPTIMES, under the build lock (snapkeep): {at (when it ended, UTC), pid, fresh,
# ok, why (the failure's reason, as snapfailed recorded it; null when ok), s: {<stage>: seconds}}, each stage in its
# order and only a stage that ran. total runs from SNAPT0 (the call's, or the writer's turn's, start) to now. Before it
# go the lines of builds the live feed killed while another build held the lock (snappending). times_add
# (pylib/snapshot/facts.py, run by PYMOD) writes them, the one place that cuts the file to its last SNAPTIMESKEEP lines.
snaptimesadd() { # <rc> [why]
  local s l at pid=$BASHPID pend=() pl=(); local -A py=()
  snappytimes
  snaptime total "${SNAPT0:-${EPOCHREALTIME/[.,]/}}"
  snapstages
  at=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  l=$(jq -nc --arg at "$at" --argjson pid "$pid" --argjson fresh "$([ -n "$fresh" ] && echo true || echo false)" \
    --argjson ok "$([ "$1" = 0 ] && echo true || echo false)" --arg why "${2:-}" --argjson s "{$s}" \
    '{at: $at, pid: $pid, fresh: $fresh, ok: $ok, why: (if $ok then null else $why end), s: $s}') || return 0
  snappending; pl+=("$l")
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.facts "$ST" "${pl[@]}" < /dev/null || return 0
  [ "${#pend[@]}" = 0 ] || rm -f -- "${pend[@]}"
}
# The lines the live feed left for builds it killed while another build held the lock (snapshot_timed_out,
# pylib/watch.py): SNAPTIMES.<group>.pending, each one line written whole. Into the caller's pl (the lines, to add) and
# pend (the files, to remove once added). Only a line of the feed's shape is taken: any other is said on stderr with its
# file and line and left out, and its file removed.
SNAPPENDRE='^\{"at":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z","pid":-?[0-9]+,"fresh":false,"ok":false,"why":"timed out after [0-9.]+ s","s":\{"[a-zA-Z]+":[0-9]+\.[0-9]{3}(,"[a-zA-Z]+":[0-9]+\.[0-9]{3})*\}\}$'
snappending() {
  local p x=()
  for p in "$SNAPTIMES".*.pending; do
    [ -f "$p" ] || continue
    { mapfile -t x < "$p"; } 2>/dev/null || x=()
    if [ "${#x[@]}" = 1 ] && [[ ${x[0]} =~ $SNAPPENDRE ]]; then pl+=("${x[0]}"); pend+=("$p")
    else echo "conveyor: $p line $((${#x[@]} > 1 ? 2 : 1)) is not a timed-out build's times line; it is left out" >&2; rm -f -- "$p"; fi
  done
}
# `snapshot --times`: a header, then one row a stage of SNAPTIMES's kept lines, in SNAPSTAGES's order (total last): the
# lines that have it, and its p50, p95 (nearest rank) and max in seconds. A stage no line has gets no row. It builds
# nothing and takes no lock: a line is appended whole. No file, or an empty one, prints that no build has ended. Each
# line must be an object whose s is a non-empty object of SNAPSTAGES's stages, each a number of seconds 0 or more: at
# the first other line it prints nothing but that line's number on stderr, and exits 1.
snaptimesprint() {
  local out k n a b c
  if [ ! -s "$SNAPTIMES" ]; then echo 'no snapshot build has ended since the times were kept'; return 0; fi
  # The rank of p is ceil(n * p / 100), worked in whole numbers.
  out=$(jq -nrR --arg st "$SNAPSTAGES" '
    ($st | split(" ")) as $order
    | def good: (fromjson? // null) | objects | .s | objects
        | select(length > 0 and all(to_entries[]; (.key | IN($order[])) and (.value | type) == "number" and .value >= 0));
    [inputs] as $ls
    | ([range($ls | length) | select([$ls[.] | good] == [])] | first) as $bad
    | if $bad != null then ["bad", $bad + 1] | @tsv
      else [$ls[] | good] as $s
        | $order[] as $k | [$s[][$k] | numbers] | sort | length as $n | select($n > 0)
        | [$k, $n, .[($n * 50 + 99) / 100 | floor - 1], .[($n * 95 + 99) / 100 | floor - 1], .[-1]] | @tsv end' "$SNAPTIMES") \
    || { echo "conveyor: $SNAPTIMES could not be read" >&2; return 1; }
  if [[ $out == bad$'\t'* ]]; then
    echo "conveyor: $SNAPTIMES line ${out#bad$'\t'} is not a build's stage times, {..., \"s\": {<stage>: <seconds>}} of the stages $SNAPSTAGES" >&2
    return 1
  fi
  printf '%-9s %6s %9s %9s %9s\n' stage count p50 p95 max
  while IFS=$'\t' read -r k n a b c; do
    LC_ALL=C printf '%-9s %6d %9.3f %9.3f %9.3f\n' "$k" "$n" "$a" "$b" "$c"
  done <<<"$out"
}
