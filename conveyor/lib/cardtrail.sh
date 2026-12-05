# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The texts of the trailer gate of cardready() (lib/cardland.sh): its one fix session's ask, that session's reason and
# the block's reason. <owed> is owing()'s lines (the trailers the pack requires and the card has not written), <dropped>
# trailersdropped()'s (lib/donewhen.sh: the lines of <worktree>.trailers that trailers() drops, not of a forbidden
# token). Bug (#2749): a Rollout: line too long to keep was dropped with no word, and the card landed without it; now
# the session is told each such line, and one still dropped after it blocks the card. Sourced by lib/cardland.sh.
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
