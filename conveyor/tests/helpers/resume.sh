# SPDX-License-Identifier: Apache-2.0
# Case helpers from resume.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

resumesetup() { # <issue>: a fresh main with that one issue; YES, a review's visible line; steps <issue>, its lines
  setup "[$(issue "$1" 2026-01-01)]"; YES='USER-VISIBLE: yes: guests see a new Pay button'
  steps() { st "select(.issue == $1) | \"\(.step) \(.result) \(.reason)\"" | tr '\n' ,; }
}
# kline <card> <issue> <step> <result> [<json added>]: a card record line as line() writes it (the records are read
# in the order of the file, not by their times).
kline() {
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg r "$4" --argjson x "${5:-"{}"}" \
    '{card:$c,issue:$n,step:$s,time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:$r,sha:"",reason:""} + $x'
}
# portkept <issue> <card> <reason> <change> [<review> [<lines>]]: card <card> of <issue> blocked with <reason> as
# block() leaves it: its picked and worktree lines, <lines> (more of its lines, kline's), and its blocked line naming
# its kept folder ($K), which holds the patch of <change> made on main as it stands (built on commit $KBASE, kept
# beside it) and <review>, its kept review.
portkept() {
  local w=$T/$CASE/kept-$2
  K=$ST/kept/$2; mkdir -p "$K" || fail "card $2's kept folder could not be made"
  git -C "$R" worktree add -q --detach "$w" && (cd "$w" && eval "$4") && git -C "$w" add -A && git -C "$w" diff --cached --binary --no-renames > "$K/$2.patch" \
    && KBASE=$(git -C "$w" rev-parse HEAD) && echo "$KBASE" > "$K/$2.base" && git -C "$R" worktree remove --force "$w" || fail "card $2's kept patch could not be made"
  [ -z "${5:-}" ] || printf '%s\n' "$5" > "$K/$2.review"
  { kline "$2" "$1" picked ok; kline "$2" "$1" worktree ok; [ -z "${6:-}" ] || printf '%s\n' "$6"
    kline "$2" "$1" blocked blocked "$(jq -cn --arg r "$3" --arg k "kept/$2" '{reason: $r, kept: $k}')"; } >> "$ST/cards.jsonl"
}
# resumed <issue> [<commands>]: how the next card of a retried <issue> takes up its kept work (resumeplan(),
# lib/card.sh), with no card run: card()'s new worktree of main ($T/$CASE/cards/c9), its copy of the issue's mockup, its issue as GitHub gives it, the rule
# "visible changes need the owner's yes" and the inherited yes as card() reads them (the moved cases' issues have
# no section naming a change, so none is held to one: heldto is empty, or RESUMEHELD for a case that sets it). Its outcome, as card() acts on it, in
# $RESUMED: {rc, err, mode, note, from, fin, finend, was, pro, rounds, staged (the worktree's staged files), beside (the
# files beside the worktree, by their ending)}. <commands> run after it, in its shell (wt is that worktree).
# Used by the resume cases of kept, rerunkept, reviewback, visible and visibleinherit too, each of which sources this
# file.
resumed() {
  # FXWT, a fix card's worktree that fx_in reads, names none here.
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; n='"$1"' br="" wt=$CARDS/c9
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || exit 3
    stdb ask issue retried "$n" >/dev/null 2>&1 || :
    issue=$(gh issue view "$n" --json number,title,body,labels,milestone) || exit 3
    vrule=on heldto="${RESUMEHELD:-}" inh=""; yesrule "" || vrule=off
    [ "$vrule" = off ] || inh=$(inherit "$issue")
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err=""
    cardmockup "$wt" "$n" "$issue" > /dev/null || exit 3 # the copy of the mockup stored for the issue, made before the resume as cardopen() makes it
    resumeplan; rc=$?
    jq -cn --argjson rc "$rc" --arg err "$err" --arg mode "$mode" --arg note "$note" --arg from "$from" --arg fin "$fin" --argjson finend "$finend" --arg was "$was" \
      --argjson pro "$pro" --argjson rounds "$rounds" --arg staged "$(git -C "$wt" diff --cached --name-only)" --arg beside "$(cd "$CARDS" && ls -d c9.* 2>/dev/null)" \
      "{rc: \$rc, err: \$err, mode: \$mode, note: \$note, from: \$from, fin: \$fin, finend: \$finend, was: \$was, pro: \$pro, rounds: \$rounds,
        staged: (\$staged | split(\"\n\") | map(select(. != \"\"))), beside: (\$beside | split(\"\n\") | map(select(. != \"\") | ltrimstr(\"c9.\")))}" > "$T/$CASE/resumed.json" || exit 3
    '"${2:-}"
  RESUMED=$(cat "$T/$CASE/resumed.json" 2>/dev/null)
  [ "$RC" = 0 ] && [ -n "$RESUMED" ] || fail "resumeplan could not be called on #$1, or the commands after it failed: $(cat "$T/$CASE/run.out")"
}
