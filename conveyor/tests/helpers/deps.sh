# SPDX-License-Identifier: Apache-2.0
# Case helpers from deps.test.sh that other case files use too: each file that uses one sources this file.

# Sets p to the issues the loop would pick one after another, in that order, a space after each: `pick --dry`
# (drypick(), the loop's upnext() on the same records, pick.test.sh), each answer then given a landed line, until it
# answers none (ten at most). For a case that checks which issues are picked, not what a card does: no card is built.
# Run in the case's own shell, not in $(...), so a dry pick that fails fails the case and is not read as no pick.
drypicks() {
  local n i=0
  p=''; mkdir -p "$ST"
  while [ $i -lt 10 ]; do
    n=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST") || fail "pick --dry failed (exit $?) after: $p"
    [ -n "$n" ] || break
    p+="$n "; landed "$n" >> "$ST/cards.jsonl"; i=$((i + 1))
  done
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
