# SPDX-License-Identifier: Apache-2.0
# Case helpers of branchretry.test.sh: its blocked land-branch card (brsetup), its reviews (brreviews) and the next card
# of it (brnext). The case file sources this file after helpers/branch.sh, whose branchsetup() and lane() they use.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# brsetup [keep | drift] [branch, lb if none]: the branch (s.txt "tip", branchsetup() of branch.test.sh) landed by
# land-branch, its card (BRC) blocked by a card() stand-in, as card() blocks it. With keep, the card kept a patch of its
# worktree whose s.txt says "kept", not the tip's "tip": a next card that holds "kept" started from that patch, not
# from the branch again. With drift, main's s.txt is "a b c" (a line each), the branch changes line 3 to "C" and main
# then changes line 1 to "A": the tip still merges cleanly, but the branch's diff against its fork point no longer
# applies to main.
brsetup() {
  local b=${2:-lb}
  branchsetup
  # part: a split part of #7 in the record of the cards with no GitHub issue (PART, its id), its branch named by that
  # id, so land-branch lands it as that part (slicetake()).
  if [ "$b" = part ]; then
    fx_in 'tcadd "" "A part" "Body." "" "Split part of #7" "[]" 7 > /dev/null'
    PART=$(jq -r '.cards[-1].id' "$ST/testactions/cards.json"); b=$PART
    [[ $PART == c*-0 ]] || fail "the split part was not added: $PART $(cat "$T/$CASE/run.out")"
  fi
  if [ "${1:-}" = drift ]; then
    printf 'a\nb\nc\n' > "$R/s.txt" && git -C "$R" add s.txt && git -C "$R" commit -qm 'test: s.txt' && lane "$b" s.txt "$(printf 'a\nb\nC')" \
      && printf 'A\nb\nc\n' > "$R/s.txt" && git -C "$R" commit -qam 'test: main changes line 1' || fail "the drifted branch $b could not be made"
  else
    lane "$b" s.txt tip "${BRMSG:-}" || fail "branch $b could not be made" # BRMSG: the commit's message, lane()'s own when unset
  fi
  if [ "${1:-}" = keep ]; then
    lane kw s.txt kept && git -C "$R" diff --binary main kw > "$T/$CASE/kept.patch" || fail "the kept patch could not be made"
  fi
  fx_in 'card() { local k=""; if [ -s "$T/$CASE/kept.patch" ]; then k=kept/$1; mkdir -p "$ST/$k" && cp "$T/$CASE/kept.patch" "$ST/$k/$1.patch" || return 1; fi
      append "$(line "$1" "$2" blocked fail "$(jq -cn --arg k "$k" "{reason: \"the review found a fault\", kept: \$k}")")"; }; landbranch "'"$b"'"'
  BRC=$(newest)
  [[ $BRC == c*-0 ]] && [ "$(st "select(.card == \"$BRC\") | .step" | tail -n 1)" = blocked ] || fail "land-branch $b did not leave a blocked card of issue 0: $(cat "$T/$CASE/run.out")"
}
# brreviews: two NO-GO reviews of BRC's kept patch, the second with a rollout action, as card() records them.
brreviews() {
  fx_in 'append "$(line "'"$BRC"'" 0 review NO-GO "{}")" && append "$(line "'"$BRC"'" 0 review NO-GO "{\"rollout\": [\"drop the old table\"]}")"'
}
# brnext: the pick takes the card given back as a new card (its id printed), and resumeplan() (lib/card.sh), as card()
# calls it on that card's new worktree, prints its mode and the s.txt it staged (its lines joined by spaces), then the
# review rounds it carries and the rollout actions it lands with (rounds, pro), then the note card() records as the
# reason of that card's worktree line. A case that
# calls it twice gets a new worktree each time: the one of the first call is removed before the second is added.
brnext() {
  fx_in 'read -r c n _ <<<"$(locked pick "" "" "[]")" && [ "$n" = 0 ] || { echo "pick took ${c:-nothing}"; exit 3; }
    echo "$c"; br="" wt=$T/$CASE/wt vrule=on heldto="" inh="" mode="" from="" note="" fin="" rounds=0 pro="[]" # fin: card() declares it (lib/card.sh), and resumeplan() reads it in each mode of a card with a kept patch
    [ ! -e "$wt" ] || git worktree remove --force "$wt" || exit 5
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" && issue=$(testcardissue "$c") && resumeplan || exit 4
    echo "$mode $from $(git -C "$wt" show :s.txt 2>&1 | paste -sd " " -)"; echo "rounds $rounds rollout $pro"; echo "note $note"'
  [ "$RC" = 0 ] || fail "the next card of $BRC could not be picked or resumed (exit $RC): $(cat "$T/$CASE/run.out")"
}
