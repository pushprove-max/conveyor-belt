# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The trailer gate (trailergate()) and its texts: its fix session's ask, that session's reason and
# the block's reason. <owed> is owing()'s lines (the trailers the pack requires and the card has not written), <dropped>
# the Rollout and pack tokens among trailersdropped()'s lines (lib/donewhen.sh).
# Bug (#2749): a Rollout: line too long to keep was dropped with no word, and the card landed without it; now
# the session is told each such line, and one still dropped after it blocks the card. Sourced by lib/cardland.sh.
# shellcheck disable=SC2154,SC2034 # trailergate() declares no variable of its own: each one it reads or sets is card()'s
# The trailer gate: the trailers the pack requires of the files this change adds (commit.trailers, owing()), and the
# dropped lines for those tokens or Rollout: a session writes them; still missing or dropped after it, the card
# blocks, never committing without them. cardready() (lib/cardland.sh) runs it on the change that lands, prereview()
# with pre before a review is spent, so a missing trailer's session does not void that review and its judge. tsess:
# empty, no session yet; pre, the first one ran before a review; 1, the last one ran. Each call, with pre or not, runs
# a session while tsess is not 1, so a fix round that adds a file owing a new trailer gets one more session, and a
# trailer still missing after the last one blocks the card before a review reads it (bug: a missing trailer went to a
# second review once the first session had run). go: '' (on), next (the session changed the change or its
# trailers: review it again) or end (blocked).
trailergate() { # [pre]
  go=end
  owe=$(owing "$wt") && tdrop=$(trailerdrops "$wt") || { block "$c" "$n" "$wt" "the engine could not read the commit trailers that the pack requires. Each when value must be a valid extended regular expression. Nothing landed"; return; }
  if [ -n "$owe$tdrop" ] && [ "${tsess:-}" != 1 ]; then
    tsess=${tsess:+1}; tsess=${tsess:-${1:-1}}; old=$(cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" fix || return 0; cmsg=$(trailers "$wt") || { block "$c" "$n" "$wt" "the engine could not read the commit trailers of the card, so nothing landed"; return; }
    began "$c" "$n" fix
    # A warm build session is resumed (WARMRESUME, session1(), lib/session.sh) and told the trailer sections alone.
    redbrief "$c" "$n" "$br"; t=$(trailerask "$wt" "$owe" "$tdrop"); t=$(WARMRESUME=1 session "$wt" "$sprompt$t" fix builder "${t#$'\n\n'}" "$sprompt") \
      || { block "$c" "$n" "$wt" "fix: $t"; return; }
    checkedgate "$c" "$n" "$wt" "$issue" "$sprompt" fix "$(jq -c --arg r "$(trailerwhy "$owe" "$tdrop")" '. + {reason: $r}' <<<"$t")" || return
    tdrop=$(trailerdrops "$wt") || { block "$c" "$n" "$wt" "the engine could not read dropped commit trailers after the fix"; return; }
    cardgit "$wt" add -A && [ "$(cardgit "$wt" write-tree)" = "$old" ] && [ "$(trailers "$wt")" = "$cmsg" ] || { ! cardhung "$c" "$n" "$wt" fix || return 0; go=next; return; }
  fi
  [ -z "$owe$tdrop" ] || { block "$c" "$n" "$wt" "$(trailerstop "$owe" "$tdrop")"; return; }
  go=''
}
trailerdrops() { # <worktree>
  local dropped rules
  dropped=$(trailersdropped "$1") || return 1
  [ -n "$dropped" ] || return 0
  packget commit.trailers rules || return 1
  jq -Rr --argjson rules "$rules" 'if any(
    capture("^\\s*(?:[-*+]\\s+|[0-9]+[.)]\\s+)?(?:[*]{2}|__)?`?(?<token>[A-Za-z][A-Za-z-]*)`?(?:[*]{2}|__)?\\s*:");
    .token | ascii_downcase | IN("rollout", ($rules[].token | ascii_downcase)))
    then . else "conveyor: ignored dropped commit trailer line \(.[0:80] | @json)\n" | stderr | empty end' <<<"$dropped"
}
trailerask() { # <worktree> <owed> <dropped>: the prompt's sections, each only when it has lines
  [ -z "$2" ] || printf '\n\n# A commit trailer is missing: write it and change nothing else\nThis change adds files that need a line in %s, and that file has none for them:%s' \
    "$1.trailers" "$(jq -r '"\n- `\(.token): <text>`: \(.ask) It adds \(.paths | join(", "))."' <<<"$2")"
  [ -z "$3" ] || printf '\n\n# A commit trailer is dropped: write it again and change nothing else\nConveyor keeps only the lines of %s of the shape `<Token>: <text>` (a token of letters and hyphens), each under 300 characters, the first 10, so the commit would not carry these lines of it. Write each again as such a line, shorter where it is too long and with each part of its action kept, or delete it if the commit does not need it:%s' \
    "$1.trailers" "$(jq -Rrj '"\n- " + .' <<<"$3")"
}
trailerwhy() { # <owed> <dropped>: the reason of that fix session's line
  local w=''
  [ -z "$1" ] || w="missing commit trailers: $(jq -r .token <<<"$1" | paste -sd ' ' -)"
  [ -z "$2" ] || w="${w:+$w; }dropped commit trailer lines: $(grep -c . <<<"$2")"
  printf '%s' "$w"
}
trailerstop() { # <owed> <dropped>: the block's reason when either is still there after that session
  [ -z "$1" ] || jq -rsj 'map("\(.token) (it adds \(.paths | join(", ")))") | "a commit trailer the pack requires is missing after its one fix session; nothing landed: " + join("; ")' <<<"$1"
  [ -z "$1" ] || [ -z "$2" ] || printf '. '
  [ -z "$2" ] || jq -Rrsj 'split("\n") | map(select(. != "") | .[0:80]) | "a line of the card'"'"'s commit trailers is still dropped after its one fix session; nothing landed: " + join("; ")' <<<"$2"
}
