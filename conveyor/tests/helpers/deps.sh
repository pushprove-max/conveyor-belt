# SPDX-License-Identifier: Apache-2.0
# Case helpers from deps.test.sh that other case files use too: each file that uses one sources this file.

# Sets p to the issues the loop would pick one after another, in that order, a space after each: drypick() (what
# `pick --dry` runs, the loop's upnext() on the same records, pick.test.sh), each answer then given a landed line, until
# it answers none (ten at most). For a case that checks which issues are picked, not what a card does: no card is
# built. All the picks run in one load of the engine (fx_in), each in a subshell of its own, as drypick() sets the
# records' names (READ, CONTROL) for its folder; `loop pick --dry` started the whole engine again for each pick.
# Run in the case's own shell, not in $(...), so a dry pick that fails fails the case and is not read as no pick.
drypicks() {
  mkdir -p "$ST" && : > "$T/$CASE/picks" || fail "the dry picks' file could not be made"
  fx_in 'i=0; while [ $i -lt 10 ]; do n=$(drypick "$STUB/issues.json" "$ST") || exit 3; [ -n "$n" ] || break
    printf "%s " "$n" >> "$T/$CASE/picks"; landed "$n" >> "$ST/cards.jsonl" || exit 4; i=$((i + 1)); done'
  p=$(<"$T/$CASE/picks")
  [ "$RC" = 0 ] || fail "drypick failed (exit $RC) after: $p: $(cat "$T/$CASE/run.out")"
}
# drypicks(), with each load of the engine (fx_in) noted in $T/$CASE/loads: it fails the case unless all the picks took
# one load, as a pick that loaded the engine again (`loop pick --dry`, or fx_in a pick) made the dry picks slow. Sets p
# as drypicks() does; fx_in is put back after.
drypicksonce() {
  local f; f=$(declare -f fx_in) && : > "$T/$CASE/loads" || fail "the engine loads' file could not be made"
  eval "realfxin() $(tail -n +2 <<<"$f")"; fx_in() { echo >> "$T/$CASE/loads"; realfxin "$@"; }
  drypicks; eval "$f"; unset -f realfxin
  [ "$(wc -l < "$T/$CASE/loads")" = 1 ] || fail "the dry picks loaded the engine $(wc -l < "$T/$CASE/loads") times, not once"
}
# The open issues read as the loop's pick and the snapshot read them: adopt() under the records' lock, which saves the
# holds the start rule and the forced list give them in the control record, with no snapshot built.
readopen() {
  fx_in 'locked adopt "$(cat "$STUB/issues.json")"'; [ "$RC" = 0 ] || fail "adopt() failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
dep() { jq -c --arg b "$2" '.body = "body\n" + $b' <<<"$1"; } # <issue json> <Depends on: lines>

# gh issue edit <n> --body-file <file>, as gh_write calls it: the issue's body becomes the file's bytes.
ghedits() {
  mv "$STUB/gh" "$STUB/gh0"
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1 $2 $4" = "issue edit --body-file" ]; then echo "$3" >> "$STUB/edits"' \
    '  jq -c --argjson n "$3" --rawfile b "$5" "map(if .number == \$n then .body = \$b else . end)" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"; exit; fi' \
    'exec "$STUB/gh0" "$@"' > "$STUB/gh"; chmod +x "$STUB/gh" # stub: the shared gh does not write an issue's body on issue edit
}
