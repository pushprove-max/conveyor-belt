# SPDX-License-Identifier: Apache-2.0
# Private per-attempt retry feedback helpers ($ST/kept/<card>/feedback/<card>.notes.json and verified shots)
# and kept-work resume readers (moved from lib/issues.sh to stay under the file size limit). Sourced by lib/issues.sh.

retrynotes_find() { # <card> <kept dir or empty>
  local c=$1 k=${2:-}
  if [ -f "$CARDS/$c.notes.json" ] && [ -s "$CARDS/$c.notes.json" ]; then printf '%s\n' "$CARDS/$c.notes.json"
  elif [ -n "$k" ] && [ -f "$k/feedback/$c.notes.json" ] && [ -s "$k/feedback/$c.notes.json" ]; then printf '%s\n' "$k/feedback/$c.notes.json"
  elif [ -f "$ST/kept/$c/feedback/$c.notes.json" ] && [ -s "$ST/kept/$c/feedback/$c.notes.json" ]; then printf '%s\n' "$ST/kept/$c/feedback/$c.notes.json"
  else return 1; fi
}

retrynotes_copy() { # <notes path> <worktree> [<from card>]
  local src=$1 wt=$2 fromc=${3:-} d='' dir f base
  cp "$src" "$wt.notes.json" 2>/dev/null || return 1
  dir=${src%/*}
  if [ "$dir" != "$CARDS" ] && [ "${dir##*/}" = feedback ]; then d=$dir
  elif [ -n "$fromc" ] && [ -d "$CARDS/$fromc.feedback" ]; then d=$CARDS/$fromc.feedback; fi
  [ -n "$d" ] && [ -d "$d" ] && [ ! -L "$d" ] || return 0
  for f in "$d"/*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    base=${f##*/}
    [[ $base =~ ^[0-9a-f]{40,64}\.(png|jpg|gif|webp)$ ]] || continue
    mkdir -p "$wt.feedback" && cp "$f" "$wt.feedback/$base" || return 1
  done
}

retrynotes_stage() { # <worktree> [<from card>] [<from kept>]
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.retrynotes stage "$ST" "$MAIN" "$1" "$1.notes.json" "${2:-}" "${3:-}"
}

retrynotes_store() { # <card> <cli patch or empty> <notes file>
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.retrynotes store "$ST" "$MAIN" "$1" "$2" "$3"
}

retrynotes_same() { # <card> <cli patch or empty> <notes file>
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.retrynotes check-same "$ST" "$MAIN" "$1" "$2" "$3" 2>/dev/null
}

retrynotes_brief() { # <notes path> [<staged feedback dir>]
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.retrynotes render "$1" "${2:-}"
}

retrynotes_drop_if_changed() { # <worktree>
  [ -e "$1.notes.json" ] || [ -d "$1.feedback" ] || return 0
  local rc1=0 rc2=0 u=''
  git -C "$1" diff --quiet HEAD 2>/dev/null || rc1=$?
  git -C "$1" diff --cached --quiet HEAD 2>/dev/null || rc2=$?
  if [ "$rc1" = 1 ] || [ "$rc2" = 1 ]; then
    rm -f "$1.notes.json"; rm -rf "$1.feedback"; return 0
  fi
  [ "$rc1" = 0 ] && [ "$rc2" = 0 ] || return 0
  u=$(git -C "$1" ls-files --others --exclude-standard 2>/dev/null) || return 0
  [ -z "$u" ] || { rm -f "$1.notes.json"; rm -rf "$1.feedback"; }
}

# Under retry lock when ends == none and NOTESFILE is set: return 0 if the last retried blocked card already has the
# identical notes stored (idempotent resend), else 1.
retrynotes_check_none() { # <issue or card id> <jq key> <jq args>...
  [ -n "${NOTESFILE:-}" ] || return 1
  local n=$1 k=$2 l c; shift 2
  if [ "$k" = '.issue == $n' ]; then l=$(stdb ask issue retried "$n" 2>/dev/null) || return 1
  else l=$(stdb ask card "$n" 2>/dev/null) || :; l+=$'\n'$(stdb ask lines retried 2>/dev/null | jq -c "$@" "select($k)" 2>/dev/null); fi
  c=$(jq -rs "$@" '[.[] | objects | select(.step == "blocked" and ('"$k"'))] | last | .card // empty' <<<"$l" 2>/dev/null) || return 1
  [ -n "$c" ] && retrynotes_same "$c" "${NOTESPATCH:-}" "$NOTESFILE" || return 1
  # shellcheck disable=SC2034 # read by retryagain() in commands/retry.sh
  NOTESIDEM=1
  echo "conveyor: retry notes already sent for card $c; nothing changed"
}

# Under retry lock before any state mutation when NOTESFILE is set: validate exact blocked card, payload and patchSha
# without writing anything. Returns 0 when valid (new or already sent), non-zero otherwise.
retrynotes_check() { # <card lines jsonl>
  [ -n "${NOTESFILE:-}" ] || return 0
  local nc rc
  nc=$(jq -rs '[.[] | objects | select(.step == "blocked")] | last | .card // empty' <<<"$1" 2>/dev/null) || return 1
  [ -n "$nc" ] || { echo "conveyor: no blocked card found to attach retry notes; nothing changed" >&2; return 1; }
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.retrynotes check "$ST" "$MAIN" "$nc" "${NOTESPATCH:-}" "$NOTESFILE"; rc=$?
  case $rc in
    0|3) return 0 ;;
    *) return 1 ;;
  esac
}

# Under retry lock before moveout when NOTESFILE is set: validate exact blocked card and patchSha, store notes.json
# privately (idempotent on identical resend). Fails non-zero without mutating anything.
retrynotes_apply() { # <card lines jsonl>
  [ -n "${NOTESFILE:-}" ] || return 0
  local nc rc
  nc=$(jq -rs '[.[] | objects | select(.step == "blocked")] | last | .card // empty' <<<"$1" 2>/dev/null) || return 1
  [ -n "$nc" ] || { echo "conveyor: no blocked card found to attach retry notes; nothing changed" >&2; return 1; }
  retrynotes_store "$nc" "${NOTESPATCH:-}" "$NOTESFILE"; rc=$?
  case $rc in
    0) return 0 ;;
    3) echo "conveyor: retry notes already sent for card $nc; resuming retry"; return 0 ;;
    *) return 1 ;;
  esac
}

# The kept work of the issue's blocked cards that `retry` gave back, as {card, kept, reason, by, review, notes}: the
# last card that holds a kept patch (card is "" when none does), who gave it back (its retriedBy; "" when a later card
# was given back since), the last kept review (which may be a later card's), and the last carried notes.json (resolved
# independently of patch discovery; cleared if a later blocked card has no notes.json and completed a build).
# Nothing when there is none. Not simply the last blocked card: a retry that blocks before it takes up the kept
# work (its worktree could not be made, its dependencies not linked) keeps nothing, and the work is still there.
# A review or notes.json that block() could not move into the kept folder is still beside the card's worktree, whether
# or not the line names a folder: it is read there, before the kept folder, since it is there only when the move failed.
# An owner's order to land (by owner-land) stays when the engine gives a later card back itself, with no retriedBy (its
# process gone at a restart): the ordered card's patch and review are printed, not those of the later card, whose port
# no review may have read. Any later retry by the owner, the Foreman or a standing order ends the order.
# Bug: a restart lost the order, and the next card went through the full review loop. The findings the last such later
# card deferred are named too (deferred, their file). Bug: the next card landed and never filed them.
# Of issue 0 (no issue), only the cards named count. With none named, there is nothing.
prior() { # <issue> [cards of issue 0, one a line]
  local l k c patch='' rev='' last='' notes='' old built='' f ord='' ordrev='' deferred=''
  [ "$1" != 0 ] || [ -n "${2:-}" ] || return 0
  old=$(stdb ask issue retried "$1" 2>/dev/null) || old=''
  built=$'\n'$(jq -r --argjson n "$1" 'select(.issue == $n and .step == "build" and .result == "ok") | .card' <<<"$old" 2>/dev/null | sort -u)$'\n'
  while IFS= read -r l; do
    k=$(jq -r .kept <<<"$l"); c=$(jq -r .card <<<"$l"); last=$c
    [ -z "$k" ] || [ ! -f "$k/$c.patch" ] || [ ! -s "$k/$c.patch" ] || patch=$l
    if [ -f "$CARDS/$c.review" ] && [ -s "$CARDS/$c.review" ]; then rev=$CARDS/$c.review
    elif [ -n "$k" ] && [ -f "$k/$c.review" ] && [ -s "$k/$c.review" ]; then rev=$k/$c.review; fi
    case $(jq -r .by <<<"$l") in
      owner-land) ord=''; deferred=''; [ "$patch" != "$l" ] || { ord=$l; ordrev=$rev; } ;;
      '') if [ -s "$CARDS/$c.rounds/deferred" ]; then deferred=$CARDS/$c.rounds/deferred
        elif [ -n "$k" ] && [ -s "$k/$c.rounds/deferred" ]; then deferred=$k/$c.rounds/deferred; fi ;;
      *) ord='' ;;
    esac
    if f=$(retrynotes_find "$c" "$k"); then notes=$f
    elif [[ $built == *$'\n'"$c"$'\n'* ]]; then notes=''; fi
  done < <(jq -c --argjson n "$1" --arg st "$ST" --arg cs "${2:-}" '($cs | split("\n") | map(select(. != ""))) as $cs | select(.issue == $n and .step == "blocked" and ($n != 0 or (.card | IN($cs[]))))
    | {card, kept: (.kept // "" | if . == "" then . else $st + "/" + . end), reason, by: (.retriedBy // "")}' <<<"$old" 2>/dev/null)
  if [ -n "$ord" ]; then patch=$ord; rev=$ordrev; last=$(jq -r .card <<<"$ord"); else deferred=''; fi
  [ -n "$patch$rev$notes" ] || return 0
  jq -cn --argjson p "${patch:-null}" --arg r "$rev" --arg l "$last" --arg nt "$notes" --arg df "$deferred" '{card: ($p.card // ""), kept: ($p.kept // ""), reason: ($p.reason // ""), by: (if $p.card == $l then $p.by // "" else "" end), review: $r, notes: $nt} + (if $df == "" then {} else {deferred: $df} end)'
}
# Whether the kept patch of prior() ($1) is one card() would land with no build and no review: its card stopped for
# the owner's yes (YES or LINTYES) after a review of that patch (the kept review is that card's own) that gave a
# verdict and met the visibility requirement.
yeskept() { # <prior json>
  local from was rev vrule=on
  yesrule "${CARDCTL:-}" || vrule=off
  from=$(jq -r .card <<<"$1"); was=$(jq -r .reason <<<"$1"); rev=$(jq -r .review <<<"$1")
  [ -n "$from" ] && [[ $was == "$YES"* || $was == "$LINTYES"* ]] && { [ "$rev" = "$(jq -r .kept <<<"$1")/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } \
    && [ -s "$rev" ] && [ "$(verdict "$rev")" != none ] && [ -n "$(cardvisible "$rev" any)" ]
}
# Whether the kept patch of prior() ($1) is one card() takes up at its tests, with no build and no review: its card blocked
# in its Test step (tests failed again after their fix rounds or the same way as before an earlier one, attempts.sh testrepeatwhy(), or no result 3 times in a row) after its own review's verdict. Not one that blocked in its tests before its first review (its last test line marked before "review", cardland.sh pretest()): the review it kept is one it carried, another patch's.
testkept() { # <prior json> <issue>
  local from was rev
  from=$(jq -r .card <<<"$1"); was=$(jq -r .reason <<<"$1"); rev=$(jq -r .review <<<"$1")
  [ -n "$from" ] && { [[ $was == "the changed tests failed again after their "* ]] || [[ $was == "the changed tests failed again $(testrepeatwhy)"* ]] || [[ $was == "the changed tests gave no result 3 times in a row"* ]]; } \
    && { [ "$rev" = "$(jq -r .kept <<<"$1")/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } && [ -s "$rev" ] && [ "$(verdict "$rev")" != none ] && stdb ask issue retried "$2" 2>/dev/null | jq -se --arg c "$from" '[.[] | select(.card == $c and .step == "test")] | last | .before != "review"' > /dev/null
}
# How the next card takes up such a kept patch, from the issue as it is now ($1, its json) and the issue as the
# review of that patch read it (the .body file its card kept when it stopped for the yes, on a landing conflict or in its Test step, $2). Approval lines aside:
# land: the body is the one the review read and an approval line has come since; wait: no approval line has come, and
# a card stopped for the yes stops again, a card blocked in its Test step starts at its tests (no build and no review); review: the body changed, or cannot be compared, with the
# same section of what customers or staff will see, so the patch is built on and reviewed against the issue as it
# is now; build: that section changed, so the issue asks for another change and the card is built from nothing.
keptway() { # <issue json> <kept body file>
  local was
  was=$(jq -ce 'objects' "$2" 2>/dev/null) || { echo review; return 0; }
  jq -rn --argjson now "$1" --argjson was "$was" "$SEE"'
    def asks: [.body // "" | splits("\r?\n") | select(startswith("Visible change approved:") | not) | sub("\\s+\\z"; "") | select(. != "")];
    if ($now | section) != ($was | section) then "build" elif ($now | asks) != ($was | asks) then "review"
    elif ($now | approvals) > ($was | approvals) then "land" else "wait" end'
}
