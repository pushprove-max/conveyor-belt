#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the place in an outside issue's edit history that the owner's yes is counted from (relrev(),
# lib/relfix.sh), read at the owner's release (relsums(), lib/control.sh), when the same-file check's Depends on
# line is kept (relkeep(), lib/pick.sh), and again by the pick while a kept text has none (relrevs(), lib/relfix.sh). The
# runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# startsetup, out, edits5, release5, yes5 and noyes5 are startrule.test.sh's, readopen is deps.test.sh's, in helpers/startrule.sh
# and helpers/deps.sh, which this file sources. A change to either file runs this one too, through its links in .conveyor/test-links.json.

# The kept place of #5 is <place> ('' for none, or an empty one), and no text or place is left half written (a .new file).
kept5() { # <place> <what was done>
  local f=$ST/released-bodies
  [ "$(cat "$f/5.rev" 2>/dev/null)" = "$1" ] && [ -z "$(find "$f" -name '*.new' 2>/dev/null)" ] \
    || fail "after $2, the kept place of #5 is not '$1', or a file is left half written: $(cat "$f/5.rev" 2>&1); $(ls "$f" 2>&1)"
}
# #5's body in the open list is <body>, and in GitHub's history read <later body> (a save between the two reads), else
# the same.
body5() { # <body> [<later body>]
  jq -c --arg b "$1" --arg g "${2:-}" 'map(if .number == 5 then .body = $b | .gqlBody = (if $g == "" then null else $g end) else . end)' "$STUB/issues.json" > "$STUB/i" \
    && mv "$STUB/i" "$STUB/issues.json"
}
# relkeep() of #5, the Depends on line written over <was>, gives the entry the sum of the body it wrote and keeps that
# body, with the place <place> ('' for none, or an empty one).
keep5() { # <was> <place> <what GitHub gives> [<commands before>]
  local n=$1$'\nDepends on: #4'
  jq -n --arg n "$n" --arg w "$1" '{was: $w, now: $n}' > "$STUB/keep.json"
  fx_in "${4:-} locked relkeep 5 \"\$STUB/keep.json\""
  [ "$RC" = 0 ] && [ "$(jq -r '.released["5"].sum' "$C")" = "$(printf '%s' "$n" | sha256sum | cut -d' ' -f1)" ] && [ "$(cat "$ST/released-bodies/5.md")" = "$n" ] \
    || fail "relkeep 5 (exit $RC) over '$1', with $3, did not keep the sum and the text of the body it wrote: $(jq -c '.released["5"]' "$C"); $(cat "$ST/released-bodies/5.md"); $(cat "$T/$CASE/run.out")"
  kept5 "$2" "relkeep() with $3"
}
# The pick's hold after an edit and its read of a missing place (rehold()), from the open list as the gh stub gives
# it: #5 is not held again, and its kept place is <place>.
rehold5() { # <place> <what GitHub gives> [<commands before>]
  fx_in "${3:-} locked rehold \"\$(cat \"\$STUB/issues.json\")\""
  [ "$RC" = 0 ] && [ "$(jq -c '[(.held | index(5)), .released["5"].changed]' "$C")" = '[null,null]' ] \
    || fail "the pick's rehold (exit $RC), with $2, failed or held #5 again: $(cat "$C"); $(cat "$T/$CASE/run.out")"
  kept5 "$1" "the pick's rehold with $2"
}
# The review's proof: the owner releases o's text (as the open list gives it), and the history read after it gives
# that version as deleted, with n5's save after it; o's older version has the same text. Bug: the newest version with
# that text, o's copy from before the release, was kept as the place, so o's line there counted again and n5's copy of
# it was a yes (approved() gave the card back). Now the release keeps the text with no place, as the history's body is
# not the text kept, and the pick reads none while GitHub gives n5's text. Once GitHub gives the released version as
# the newest, the pick keeps it as the place, and n5's copy counts no line. At the Depends on line, the same answer
# keeps the new sum and text with no place.
t_startrulerevgone() {
  local l='\nVisible change approved: yes' y=$'body of 5\nVisible change approved: yes' o rc
  local h="[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"n5\",\"new body\"]"
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 "[$h,[\"o\",null,true],[\"n5\",\"other body\"]]"; body5 "$y" 'other body'
  o=$(ctl release 5); rc=$?
  [ "$rc" = 0 ] && [[ $o == *'#5: its edit history could not be read whole'*'is not known yet'* ]] && [ "$(cat "$ST/released-bodies/5.md")" = "$y" ] \
    && [ "$(jq -c --arg s "$(printf '%s' "$y" | sha256sum | cut -d' ' -f1)" '[(.held | index(5)), .released["5"].sum == $s]' "$C")" = '[null,true]' ] \
    || fail "control release 5 (exit $rc), the history giving the released version as deleted and n5's save after it, did not keep the text and say its place is not known: $o; $(cat "$C")"
  kept5 '' 'the release, the history giving the released version as deleted'
  rehold5 '' "the history still giving n5's save as the newest"
  edits5 "[$h,[\"o\",\"body of 5$l\"]]"; body5 "$y"
  rehold5 3 'the whole history'
  noyes5 "[$h,[\"o\",\"body of 5$l\"],[\"n5\",\"body of 5$l$l\"]]" "n5's copy of o's line, after the release"
  edits5 "[$h,[\"o\",\"body of 5$l\"],[\"m\",null,true],[\"n5\",\"other body\"]]"
  keep5 "$y" '' "the check's version given as deleted, and n5's save after it"
}
# GitHub's history read fails (gh api graphql), or is not whole (its newest version given as deleted). Bugs: the old
# place was removed and the release went through with none, and no later read put it back, so no later yes counted
# until the owner released the issue again; then the release and the Depends on line's sum were refused, so the pick
# held the issue again for the engine's own line, and the owner had to release it again. Now each goes on with the
# new text and no place, the pick reads the place again while the issue has that text, and the owner's yes after it
# counts. A release of two issues, one read whole and one not, keeps both texts and the place of the one read whole.
t_startrulerevread() {
  local l='\nVisible change approved: yes' o rc
  local f='gh() { case "$*" in *userContentEdits*) return 1 ;; esac; command gh "$@"; };'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5),$(out "$(issue 6 2000-01-02T00:00:00Z P2)" NONE n6)"; readopen
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"]]"; ctl release 5 > /dev/null || fail "cannot release #5"
  kept5 1 'the release'; ctl hold 5 > /dev/null
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"new body\"]]"
  o=$(eval "$f" && export -f gh && ctl release 5); rc=$?
  [ "$rc" = 0 ] && [[ $o == *'#5: its edit history could not be read whole'*'the next pick reads it again'* ]] && [ "$(jq -c '.held | index(5)' "$C")" = null ] \
    && [ "$(cat "$ST/released-bodies/5.md")" = 'new body' ] || fail "control release 5 (exit $rc), GitHub's history read failing, did not release #5 with its new text: $o; $(cat "$C")"
  kept5 '' "the release with GitHub's history read failing"
  rehold5 '' "GitHub's history read failing" "$f"
  rehold5 2 'the whole history'
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"new body\"],[\"o\",\"new body$l\"]]"; fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -r .body "$STUB/brief")" = $'new body\n\nVisible change approved: yes' ] \
    || fail "cardissueof c1-5 5 (exit $RC), o's yes after the place was read again, did not give it: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"new body\"]]"; ctl hold 5 > /dev/null
  jq -c 'map(if .number == 6 then .edits = [{by: "n6", at: "2026-01-01T00:00:00Z", text: "body of 6"}, {by: "n6", at: "2026-01-02T00:00:00Z", deleted: true}] else . end)' \
    "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  o=$(ctl release 5 6); rc=$?
  [ "$rc" = 0 ] && [[ $o == *'#6: its edit history could not be read whole'* ]] && [ "$(jq -c '[5, 6] - .held' "$C")" = '[5,6]' ] \
    && [ "$(cat "$ST/released-bodies/6.md")" = 'body of 6' ] && [ ! -e "$ST/released-bodies/6.rev" ] \
    || fail "control release 5 6 (exit $rc), #6's newest version given as deleted, did not keep both texts and no place of #6: $o; $(cat "$C"); $(ls "$ST/released-bodies")"
  kept5 2 "the release of #5 and #6, #6's history not read whole"
  # #6 with an empty body and no edit: its place is the text as opened.
  jq -c 'map(if .number == 6 then .body = "" | del(.edits) else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  ctl hold 6 > /dev/null; o=$(ctl release 6); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$ST/released-bodies/6.rev")" = 0 ] && [ ! -s "$ST/released-bodies/6.md" ] \
    || fail "control release 6 (exit $rc), its body empty with no edit, did not keep place 0 and the empty text: $o; $(cat "$ST/released-bodies/6.rev" 2>&1)"
  # The review's proof: the Depends on line's history read fails after the line is saved on GitHub. Bug: the old sum
  # stayed, so the pick held #5 again for the new body. Now its sum and text follow the line, and the pick reads the
  # place once GitHub answers.
  keep5 'new body' '' "GitHub's history read failing" "$f"
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"new body\"],[\"m\",\"new body\nDepends on: #4\"]]"
  rehold5 '' "GitHub's history read failing" "$f"
  rehold5 3 'the whole history'
}
# The review's proof: the release's history read fails (or the text was released before places were kept), and the
# owner's yes changes the body before the pick reads the place again. Bug: the pick read the place only while the body
# was still the kept text, so after the yes it never read one, and the card waited for a yes until the owner released
# the issue again. Now the pick reads the newest version with the kept text, and the yes counts. With a version after
# it deleted (that one may be the kept one, and the found one a copy from before), it reads none.
t_startrulerevyes() {
  local l='\nVisible change approved: yes' o rc
  local f='gh() { case "$*" in *userContentEdits*) return 1 ;; esac; command gh "$@"; };'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 '[["n5","body of 5"]]'
  o=$(eval "$f" && export -f gh && ctl release 5); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$ST/released-bodies/5.md")" = 'body of 5' ] \
    || fail "control release 5 (exit $rc), GitHub's history read failing, did not keep the text 'body of 5': $o; $(cat "$C")"
  kept5 '' "the release with GitHub's history read failing"
  # The card picked after the release waits for the yes: the pick does not hold #5 again for the owner's edits.
  jq -cn --arg t "$(date -u +%FT%TZ)" '{card: "c1-5", issue: 5, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  edits5 "[[\"n5\",\"body of 5\"],[\"o\",null,true],[\"o\",\"body of 5$l\"]]"
  rehold5 '' "the owner's yes, a version after the kept text deleted"
  edits5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"]]"
  rehold5 0 "the owner's yes after the kept text"
  fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -r .body "$STUB/brief")" = $'body of 5\n\nVisible change approved: yes' ] \
    || fail "cardissueof c1-5 5 (exit $RC), o's yes before the pick read the place, did not give it: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
}
# The review's proof: #5 released with n5's approval line; o adds the same line, n5 takes out one copy (the text is
# the released text again), then changes only the prose. o's copy is still there, so it is o's yes. Bug: relyes()
# counted only the copies past the released text's count, so n5's removal of the released copy dropped o's yes, and
# approved() never gave the card back.
t_startrulerevback() {
  local l='\nVisible change approved: yes'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 "[[\"n5\",\"body of 5$l\"]]"; release5
  yes5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"],[\"n5\",\"body of 5$l\"],[\"n5\",\"body of five$l\"]]" "\"$l\\n$l\"" \
    "o added n5's released line again, n5 took out one copy and then changed the prose"
}
# The review's proof: as above, but n5 stops after taking out its copy, so the body is the released text again. Bug:
# relbody() gave the body as it is when its sum was the released sum, with no call of relyes(), so o's line was
# dropped and approved() never gave the card back.
t_startrulerevsame() {
  local l='\nVisible change approved: yes'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 "[[\"n5\",\"body of 5$l\"]]"; release5
  yes5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"],[\"n5\",\"body of 5$l\"]]" "\"$l\\n$l\"" \
    "o added n5's released line again and n5 took out one copy, which gives the released text again"
}
# The review's proof: GitHub gives more than 100 versions (relhist() reads 100). Bug: the release was refused at every
# try, also with the body not changed. Now it goes on and keeps an empty place: no line counts, the history's length is
# said, and the pick does not ask GitHub for the place again. The Depends on line's sum follows its edit the same way.
t_startrulerevlong() {
  local l='\nVisible change approved: yes' y=$'body of 5\nVisible change approved: yes' o rc
  local g='gh() { case "$*" in *userContentEdits*) echo asked >> "$STUB/hist" ;; esac; command gh "$@"; };'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"]]" 101
  o=$(ctl release 5); rc=$?
  [ "$rc" = 0 ] && [[ $o == *'#5: its edit history has more than 100 versions'* ]] && [ "$(jq -c '.held | index(5)' "$C")" = null ] \
    && [ "$(cat "$ST/released-bodies/5.md")" = "$y" ] && [ -e "$ST/released-bodies/5.rev" ] \
    || fail "control release 5 (exit $rc), its history of 101 versions, did not release it with an empty place: $o; $(cat "$C"); $(ls "$ST/released-bodies")"
  kept5 '' 'the release of a history of 101 versions'
  rehold5 '' 'a history of 101 versions' "$g"
  [ ! -e "$STUB/hist" ] || fail "the pick asked GitHub for the place of #5 again, though its history has more than 100 versions: $(cat "$STUB/hist")"
  noyes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"]]" "o's line, with the empty place"
  grep -qF '#5: its edit history has more than 100 versions, so no line added since your yes counts' "$T/$CASE/run.out" \
    || fail "the empty place of #5 was not said as the history's length: $(cat "$T/$CASE/run.out")"
  edits5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"m\",\"body of 5$l\nDepends on: #4\"]]" 101
  keep5 "$y" '' 'a history of 101 versions'
  [ -e "$ST/released-bodies/5.rev" ] || fail "relkeep() of #5, its history of 101 versions, kept no empty place, so the pick would ask GitHub again"
}
# The review's proof: #5 released with a history GitHub gives whole (its place kept), then the owner's yes makes it 101
# versions, and GitHub gives 100. Bug: relyes() counted no line and said nothing, so the card waited with no word to
# the owner. Now no line counts and the history's length is said. A history read but not whole (its first version not
# saved by the author) is said the same way.
t_startrulerevgrow() {
  local l='\n\nVisible change approved: yes'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 '[["n5","body of 5"]]'; release5; kept5 0 'the release'
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"]]" '""' "o's yes, GitHub giving 101 versions" 101
  grep -qF '#5: its edit history has more than 100 versions, so no line added since your yes counts' "$T/$CASE/run.out" \
    || fail "cardissueof c1-5 5, the history grown to 101 versions after the release, did not say why o's yes is not counted: $(cat "$T/$CASE/run.out")"
  yes5 "[[\"o\",\"body of 5\"],[\"o\",\"body of 5$l\"]]" '""' "o's yes, the first version not saved by the author"
  grep -qF '#5: its edit history could not be read whole, so no line added since your yes counts' "$T/$CASE/run.out" \
    || fail "cardissueof c1-5 5, the history's first version not saved by the author, did not say why o's yes is not counted: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: `control hold 5` after the pick took the released outside issue #5, before its card read it:
# relbody() refused it and said to release it again, but the card's block reason blamed gh, the pack or the rulings
# log. The pick, the hold and card() run as the loop's turn and the owner run them; the block now gives that reason.
t_startrulerevheld() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen
  edits5 '[["n5","body of 5"]]'; release5
  fx_in 'read -r c n _ < <(locked pick "" "" "$(jq -c "map(select(.number == 5))" "$STUB/issues.json")") && [ "$n" = 5 ] && echo "$c" > "$STUB/card"'
  [ "$RC" = 0 ] || fail "the pick did not take the released #5 (exit $RC): $(cat "$T/$CASE/run.out")"
  ctl hold 5 > /dev/null || fail "control hold 5 was refused"
  fx_in 'card "$(cat "$STUB/card")" 5'
  [ "$(st 'select(.step == "blocked") | .reason')" = 'brief: #5 was held after your yes, so its text is not read; release it again' ] \
    || fail "card of #5, held after the pick, did not block naming the hold and the release again (exit $RC): $(st 'select(.step == "blocked") | .reason'); $(cat "$T/$CASE/run.out")"
}
