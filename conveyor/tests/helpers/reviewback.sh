# SPDX-License-Identifier: Apache-2.0
# Case helpers from reviewback.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
. "$(dirname "${BASH_SOURCE[0]}")/resume.sh"

# Card c7 of <issue> ($FXWT, fx_wt) blocked as card() blocks it, with no card run: <reviews> review lines of it, then
# <before> (its fix rounds: told, review.test.sh) and block() on its worktree with <reason>; then given back as `retry`
# gives it back (retry()), unless <retry> is "no". Its kept folder is $K.
keptblock() { # <issue> <reviews> <reason> [<before>] [<retry>]
  local i; K=$ST/kept/c7
  for ((i = 1; i <= $2; i++)); do kline c7 "$1" review NO-GO; done >> "$ST/cards.jsonl"
  REASON=$3 fx_in 'wt=$FXWT; '"${4:-:}"' && block c7 '"$1"' "$wt" "$REASON" && { [ "'"${5:-}"'" = no ] || locked retry '"$1"'; }'
  [ "$RC" = 0 ] || fail "card c7 of #$1 could not be blocked or retried: $(cat "$T/$CASE/run.out")"
}
