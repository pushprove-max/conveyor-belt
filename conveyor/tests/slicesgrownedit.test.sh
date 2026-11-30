#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a later card of an issue whose change grows again, while a slice that an earlier card filed for its
# grown change is open (growopen(), growafter(), lib/slices.sh). What must stay true: an open grown slice is found
# whatever the owner edited in it, and an issue that only quotes one is not taken for it; the slices filed in its place
# keep what held it back (its hold, and the issues that wait on it), each only for the files it takes, also after a
# stop between the close and the filing; when that cannot be done, the new slices are withdrawn and the change is kept
# whole; a card whose change holds files of an open slice that a stopped filing left is blocked (growleft()) before
# each review, also when it files slices of its own for other files. The helpers (grownagain, grownwhy, GROWN) are slices.test.sh's, killatfile is splitresume.test.sh's: the
# runner sources every case file into one shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The body of <issue> in $STUB/filed made by the jq filter <filter> (on .body), its labels by <labels filter>.
editfiled() { # <issue> <filter> [<labels filter>]
  jq -c --argjson n "$1" "if .number == \$n then .body |= ($2) | .labels |= (${3:-.}) else . end" "$STUB/filed" > "$STUB/filed.new" \
    && mv "$STUB/filed.new" "$STUB/filed" || fail "#$1 could not be edited"
}
# gh issue list --label conveyor-followup gives only the issues with that label, as GitHub does.
listbylabel() {
  # stub: the shared gh stub's list reads $STUB/list-cmd; this one keeps the follow-up label's filter.
  printf '%s\n' 'case " $* " in *" --label conveyor-followup "*) issues() { jq -cs "(.[0] + .[1:]) | map(select(any(.labels[]?; .name == \"conveyor-followup\")))" "$STUB/issues.json" $(ls "$STUB/filed"); } ;; esac' > "$STUB/list-cmd"
}
# The answer of a judge that splits the grown change into two slices: src/s1.sh, then src/s2.sh.
GROWN2='{"verdict":"split","why":"apart","core":["src/c1.sh","src/c2.sh","src/c3.sh"],"slices":[{"title":"one","doneWhen":["a"],"files":["src/s1.sh"]},{"title":"two","doneWhen":["b"],"files":["src/s2.sh"]}]}'
# The shell a case runs before c7's growcheck: #100102 (src/x.sh) depends on #100101 (src/s1.sh), and GitHub refuses
# the edit of #100102's body.
DEPSFAIL='editfiled 100102 '\''. + "\nDepends on: #100101"'\''; eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue edit 100102" ] || return 1; real_gh_write "$@"; }; '

# The owner edits the open slice #100101 (src/s1.sh and src/s2.sh): a heading and a note above its first line, its
# note reworded, its paths in backticks, and its follow-up label taken off (GitHub's list asked for that label then
# leaves it out). Bugs caught (review of #1684): each of these edits hid #100101, so the later card filed the same part
# again beside it, or did not see that it takes the same files. #100101 is closed and #100102 filed in its place.
t_slicesgrownedited() {
  grownagain '' 'listbylabel; editfiled 100101 '\''"## Status\nStill wanted.\n\n" + gsub("moved this part out"; "split this part out") | gsub("- src/(?<f>s[12]\\.sh)"; "- `src/\(.f)`")'\'' '\''map(select(.name != "conveyor-followup"))'\''; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(grownwhy)" = '["split",[100102],[100101],"the tests apart"]' ] \
    || fail "the edited open slice #100101 was not closed before #100102 was filed in its place (exit $RC): $(jq -r 'select(.number == 100101) | .body' "$STUB/filed") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner puts a blank line between the file heading of the open slice #100101 (no grown line names it, as after a
# restart) and its first file, and one between its two files. Bug caught: growopen() stopped at the first blank line
# and found no files for #100101, so the later card filed its part again beside it. #100101 is closed, #100102 filed.
t_slicesgrownblank() {
  grownagain '' 'editfiled 100101 '\''sub("builds again\n- "; "builds again\n\n- ") | sub("\n- src/s2"; "\n   \n- src/s2")'\''; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(grownwhy)" = '["split",[100102],[100101],"the tests apart"]' ] \
    || fail "the open slice #100101 with blank lines in its file list was not closed before #100102 was filed (exit $RC): $(jq -r 'select(.number == 100101) | .body' "$STUB/filed") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# #100101 is no slice: an issue with no follow-up label that quotes a grown slice's body (src/s1.sh and src/s2.sh) in a
# code block. Bug caught (review of #1684): growopen() read the quoted lines as #100101's own, and the later card closed
# #100101. It stays open, and #100102 is filed with nothing withdrawn.
t_slicesgrownquoted() {
  grownagain '' 'editfiled 100101 '\''"A note on an old slice:\n\n```\n" + . + "\n```"'\'' '\''map(select(.name != "conveyor-followup"))'\''; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ ! -e "$STUB/closed" ] && [ "$(grownwhy)" = '["split",[100102],null,"the tests apart"]' ] \
    || fail "#100101, which only quotes a grown slice, was closed or taken for one (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner rewrote the whole body of #100101, and its grown line (card c6's, filed after a restart would not have
# left it) names it with its files. Bug caught: a slice whose first line was edited was found by nothing, and its part
# was filed again. #100101 is closed, with the files of its grown line, and #100102 filed in its place.
t_slicesgrownrecorded() {
  grownagain '' 'editfiled 100101 '\''"Owner notes: keep this.\n\n## Done when\n- x"'\''; record c6 7 grown split "$(jq -cn '\''{grown: {mode: "on", files: 5, limit: 3, verdict: "split", why: "apart", core: ["src/c1.sh"],
    slices: [{title: "old", doneWhen: ["x"], files: ["src/s1.sh", "src/s2.sh"], dependsOn: []}], filed: [100101], after: 3}}'\'')"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(grownwhy | tail -n 1)" = '["split",[100102],[100101],"the tests apart"]' ] \
    || fail "the rewritten open slice #100101, named by its grown line, was not closed before #100102 was filed (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held the open slice #100101 (src/s1.sh); the open slice #100102 (src/x.sh) depends on it. The judge splits
# the change into #100103 (src/s1.sh, in #100101's place) and #100104 (src/s2.sh, a new part). Bugs caught (review of
# #1684): #100102 kept only `Depends on: #100101`, which is closed, so it could start once #7 landed, before #100103
# had; #100103 went in the queue with no hold; then both new slices were held, and #100102 waited on #100104 too,
# whose part has nothing to do with #100101. Only #100103 is held, and #100102 waits on it alone.
t_slicesgrowndeps() {
  grownagain "$GROWN2" 'locked control hold 100101 > /dev/null || exit 8; editfiled 100102 '\''. + "\nDepends on: #100101"'\''; ' '["src/s1.sh"]' '["src/x.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(grownwhy)" = '["split",[100103,100104],[100101],"apart"]' ] \
    || fail "#100101 was not replaced by #100103 and #100104 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #7|Depends on: #100101, #100103' ] \
    || fail "#100102, which depended on the replaced #100101, does not wait on its replacement #100103 alone: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
  [ "$(jq -c '.held | [index(100103) != null, index(100104) != null]' "$ST/control.json")" = '[true,false]' ] \
    || fail "of the new slices, #100103 (in the held #100101's place) is not held, or #100104 (another part) is: $(jq -c .held "$ST/control.json")"
}

# GitHub refuses the edit that makes #100102, which depends on #100101, wait on its replacement #100103. Bug caught
# (review of #1684): the files went out of the change anyway, so #100102 could start before #100103 landed. #100103
# is withdrawn, and the change is kept whole with the reason.
t_slicesgrowndepsfail() {
  grownagain '' "$DEPSFAIL" '["src/s1.sh","src/s2.sh"]' '["src/x.sh"]'
  [ "$RC" = 0 ] && [ -e "$FXWT/src/s2.sh" ] && [ "$(cat "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100103 ' ] \
    || fail "with #100102's edit refused, #100103 was not withdrawn or the change not kept whole (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "grown") | [.grown.filed, .grown.withdrawn, (.grown.why | test("the slices filed \\(#100103\\) are withdrawn, so the change is kept whole: #100102 waits on a slice withdrawn"))] | @json')" = '[null,[100101],true]' ] \
    || fail "the grown line does not say #100103 was withdrawn and why: $(cat "$ST/cards.jsonl")"
}

# The same, and GitHub refuses the close of #100103 too. Bug caught: the change was kept whole beside #100103, which
# could build its files a second time. The card is blocked (1), and its grown line says why. The refused edit says
# GitHub's error on stderr, as gh does, before `control depends` says its own. Bug caught: that reason of two lines
# reached block(), which keeps the first line only, so the blocked line did not say the close failed.
t_slicesgrownstuck() {
  grownagain '' "$DEPSFAIL"'gh_write() { [ "$1 $2 $3" != "issue edit 100102" ] || { echo "HTTP 502: Bad Gateway" >&2; return 1; }; [ "$1 $2 $3" != "issue close 100103" ] || return 1; real_gh_write "$@"; }; ' '["src/s1.sh","src/s2.sh"]' '["src/x.sh"]'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c7") | .step' | tail -n 2 | tr '\n' ' ')" = 'grown blocked ' ] \
    || fail "with the close of #100103 refused, c7 was not blocked after its grown line (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'GitHub did not confirm the close of the slices filed #100103; the change kept whole beside them could build their work twice' \
    || fail "c7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# The owner holds the open slice #100101 (src/s1.sh and src/s2.sh) as c7 closes it to file #100102 in its place. Bug
# caught (review of #1684): the hold was read before the close, so #100102 went in the queue with no release from the
# owner. #100102 starts held.
t_slicesgrownheld() {
  grownagain '' 'eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || locked control hold 100101 > /dev/null || exit 8; real_gh_write "$@"; }; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] \
    || fail "#100102, filed in place of #100101 held as it was closed, is not held (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# The owner held the open slice #100101 (src/s1.sh and src/s2.sh); c7 closes it and is killed as it files its
# replacement, as a restart would stop it. Bug caught (review of #1684): c8 saw no open #100101 and queued #100102 with
# no hold. c8 reads c7's start line, and #100102 starts held.
t_slicesgrownheldstop() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "c7 was not killed after it closed #100101 and before it filed its replacement (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 2 ] && [ "$(grownwhy)" = '["split",[100102],null,"the tests apart"]' ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] \
    || fail "#100102, filed by c8 in place of the held #100101 that c7 closed, is not held (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
# The owner held #100101 (src/s1.sh); c7 closes it and is killed before it files its replacement; c8 keeps src/s1.sh
# in its core, files #100102 for src/s2.sh alone and is killed before growafter(); the owner edits #100102 to take
# src/s1.sh too. Bug caught (review): c8's start line named #100101 though no slice of c8 takes a file of it, so c9 took
# the edited #100102 as its replacement and held it. c8's start line names nothing, and c9 hands nothing.
t_slicesgrownsecondother() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "c7 was not killed after it closed #100101 and before it filed its replacement (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; jq -c '.core += ["src/s1.sh"] | .slices[0].files = ["src/s2.sh"]' <<<"$GROWN" > "$STUB/answer"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    && [ "$(st 'select(.card == "c8" and .step == "start" and .replaces) | .replaces | @json')" = '[]' ] \
    || fail "c8 was not killed after it filed #100102 for src/s2.sh and before growafter(), or its start line names #100101 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  editfiled 100102 'sub("- src/s2.sh"; "- src/s1.sh\n- src/s2.sh")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c9" and .handed) | .handed | @json')" ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    || fail "splitcheck c9 7, with #100102 (filed by c8 for src/s2.sh) edited to take src/s1.sh, took it as the replacement of the held #100101 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
# The same stop of c7, then c8 files #100102 for src/s2.sh and #100103 for src/s1.sh (its start line names #100101 for
# src/s1.sh) and is killed before growafter(); the owner edits #100102 to take src/s1.sh too, and its heading to
# "slice 2 of 2". Bugs caught (review): growresume() matched c8's open slices by their files as edited now, so c9 held
# #100102 beside its real replacement; then it took each slice's place in c8's plan from that editable heading, so
# #100102 took the plan's src/s1.sh slice. c9 hands #100101's hold to #100103 alone, by the files c8 planned for each
# slice in filing order, as growafter() would have.
t_slicesgrownsecondsibling() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "c7 was not killed after it closed #100101 and before it filed its replacement (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; jq -c '.slices |= reverse' <<<"$GROWN2" > "$STUB/answer"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102,100103]' ] \
    && [ "$(st 'select(.card == "c8" and .step == "start" and .replaces) | .replaces | @json')" = '[{"n":100101,"files":["src/s1.sh"]}]' ] \
    || fail "c8 was not killed after it filed #100102 (src/s2.sh) and #100103 (src/s1.sh) in place of #100101 and before growafter() (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  editfiled 100102 'sub("- src/s2.sh"; "- src/s1.sh\n- src/s2.sh") | sub("slice 1 of 2"; "slice 2 of 2")'
  jq -se 'map(select(.number == 100102))[0].body | test("slice 2 of 2") and test("- src/s1.sh")' "$STUB/filed" >/dev/null || fail "#100102 was not edited: $(cat "$STUB/filed")"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held | index(100102, 100103) != null]' "$ST/control.json")" = '[false,true]' ] \
    && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100103]}]' ] \
    || fail "splitcheck c9 7, with #100102 (filed by c8 for src/s2.sh) edited to take src/s1.sh and to say slice 2 of 2, did not hand the hold of #100101 to #100103 alone (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
# GitHub's list of open issues leaves out those in $STUB/closed.
openonly() {
  # stub: the shared stub's list keeps a closed issue.
  printf '%s\n' '[ "$4" != open ] || issues() { jq -cs --rawfile cl "$STUB/closed" "(.[0] + .[1:]) | (\$cl | split(\"\n\")) as \$c | map(select(.number | tostring | IN(\$c[]) | not))" "$STUB/issues.json" $(ls "$STUB/filed"); }' > "$STUB/list-cmd"
}

# The owner held #100101 (src/s1.sh and src/s2.sh); c7 closes it and is killed before it files its replacement; c8
# files #100102 in its place and is killed before growafter(). Bug caught (review): c8's start line named only the
# open slices it closed, so #100101's replacers were c7 alone, and c9's recovery left #100102, whose note names c8,
# with no hold. c8's start line names #100101, and c9 hands its hold to #100102.
t_slicesgrownsecondstop() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "c7 was not killed after it closed #100101 and before it filed its replacement (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    && [ "$(st 'select(.card == "c8" and .step == "start" and .replaces) | .replaces | map(.n) | @json')" = '[100101]' ] \
    || fail "c8 was not killed after it filed #100102 in place of the closed #100101 and before growafter(), or its start line does not name #100101 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh","src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c9 7 did not hold #100102, filed by c8 in place of the held #100101 that c7 closed (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stops, and the owner rewords the note of #100102 as in t_slicesgrownedited ("split this part out"), its card
# and file heading kept. Bug caught (review): growopen() found #100102 but read no card from its reworded note, so c9
# left it with no hold. c9 hands #100101's hold to #100102.
t_slicesgrownstopreworded() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; killatfile 1; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] || fail "c7 was not killed after it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] || fail "c8 was not killed after it filed #100102 (exit $RC): $(cat "$T/$CASE/run.out")"
  editfiled 100102 'gsub("moved this part out"; "split this part out")'
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh","src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c9 7, with the note of #100102 (filed by c8 in place of the held #100101) reworded to $(jq -r 'select(.number == 100102) | .body | split("\n")[0]' "$STUB/filed"), did not hold it (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held #100101 (src/s1.sh); c7 records it on its start line and is killed before it closes it; the owner
# edits #100101 to take src/s2.sh; c8 closes it, files #100102 for src/s2.sh alone and is killed before growafter().
# Bug caught (review): growgone() paired c8 with the files of c7's start line (src/s1.sh), so c9 left #100102 with no
# hold. c9 hands #100101's hold for src/s2.sh to #100102.
t_slicesgrownstopmoved() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growclose() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.card == "c7" and .step == "start" and .replaces) | .replaces | @json')" = '[{"n":100101,"files":["src/s1.sh"]}]' ] \
    || fail "c7 was not killed after its start line named #100101 with src/s1.sh and before it closed it (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  editfiled 100101 'sub("- src/s1.sh"; "- src/s2.sh")'; : > "$STUB/closed"; openonly
  jq -c '.core += ["src/s1.sh"] | .slices[0].files = ["src/s2.sh"]' <<<"$GROWN" > "$STUB/answer"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed")" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    && [ "$(st 'select(.card == "c8" and .step == "start" and .replaces) | .replaces | @json')" = '[{"n":100101,"files":["src/s2.sh"]}]' ] \
    || fail "c8 was not killed after it closed #100101 (edited to src/s2.sh) and filed #100102 for it (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c9" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c9 7 did not hand the hold of #100101 (src/s1.sh on c7's start line, src/s2.sh on c8's) to #100102 (src/s2.sh, by c8) (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held #100101 (src/s1.sh and src/s2.sh); c7 records it on its start line and is killed before it closes it.
# An outside author opens #100150 with the note and file list of a slice c7 filed. Bug caught (review): growopen() took
# any issue with a slice's note, so c8 handed #100101's hold to #100150 and recorded it as handed, and the slice filed
# later in #100101's place had none. c8 hands nothing, and #100150 is not held.
t_slicesgrownstopforged() {
  local x
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growclose() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] || fail "c7 was not killed before it closed #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  x=$(jq -c 'select(.number == 100101) | .number = 100150 | .body |= sub("Conveyor card c6 "; "Conveyor card c7 ") | . + {authorAssociation: "NONE", author: "someone"}' "$STUB/filed") \
    && [ -n "$x" ] && printf '%s\n' "$x" >> "$STUB/filed" || fail "#100150 could not be opened"
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c8" and .handed) | .handed | @json')" ] && [ "$(jq -c '.held | index(100150) != null' "$ST/control.json")" = false ] \
    || fail "splitcheck c8 7 took #100150 (opened by an outside author, its note naming c7: $(jq -r 'select(.number == 100150) | .body | split("\n")[0]' "$STUB/filed")) as #100101's replacement (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same, and c7 is killed after it filed #100102 in place of the held #100101, before growafter(); the owner sets
# Split large issues Off. Bugs caught (review of #1684): #100102 stayed queued with no hold, as no card under Off read
# c7's filing; once given, the hold came back at each later card of #7 after the owner released #100102. c8 holds
# #100102 as it starts, its start line names #100101 as handed, and c9 leaves the released #100102 as it is. The
# handed item names #100102 (to): without it, a Foreman order that depends on #100101 started while #100102 was open
# (nigrown.test.sh, t_nigrownresumed).
t_slicesgrownresume() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    || fail "c7 was not killed after it filed #100102 and before it held it (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c8") | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh","src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c8 7 under Off did not hold #100102, filed in place of the held #100101 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "a card that handed a stopped filing's holds on"
  loop control release 100102 > /dev/null || fail "control release 100102 failed"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    || fail "splitcheck c9 7 held #100102 again after the owner released it (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# The record check (jq/check.jq) on a handed start line: one with the slices it handed to (to) and an older one with
# none pass; a to that is empty, holds a string, or an item with another key is refused and named by its line. Bug it
# catches: a check that refused to set aside every recovery line, so the loop lost them; or let a bad to through.
t_slicesgrownhandedcheck() {
  local base='{"card":"c8","issue":7,"step":"start","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","of":"file"}' got
  got=$(for h in '[{"n":101,"files":["a.sh"],"to":[102,103]}]' '[{"n":101,"files":["a.sh"]}]' '[{"n":101,"files":["a.sh"],"to":[]}]' \
    '[{"n":101,"files":["a.sh"],"to":["102"]}]' '[{"n":101,"files":["a.sh"],"to":[102],"by":"c7"}]'; do jq -c --argjson h "$h" '. + {handed: $h}' <<<"$base"; done \
    | jq -Rrn -f "$SRC/jq/check.jq" | cut -f1-2 | tr '\t\n' ': ')
  [ "$got" = "3:handed 4:handed 5:handed " ] || fail "the record check, given handed lines 1 (to [102,103]), 2 (no to), 3 (to []), 4 (to [\"102\"]) and 5 (a by key), refused: $got"
}

# c7 is killed after it filed #100102 (src/s1.sh and src/s2.sh) in place of #100101, before growafter() and before it
# dropped those files from its change; the owner sets Split large issues Off and rewords the note of #100102 to take
# its card out, so it names no card. Bugs caught: c8 resumed that whole change beside the open #100102, and once #7 landed #100102 built
# the same files again; then the reworded note hid #100102 from that check. c8's growcheck blocks it and names
# #100102; c9, whose change no longer holds those files, goes on.
t_slicesgrownoff() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] && [ -e "$FXWT/src/s2.sh" ] \
    || fail "c7 was not killed after it filed #100102 and before it dropped its files (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  editfiled 100102 'gsub("Conveyor card c7 moved this part out"; "The owner split this part out")'
  fx_in 'growopen 7 | jq -c "map(select(.n == 100102) | .by)"'
  [ "$(cat "$T/$CASE/run.out")" = '[null]' ] || fail "the reworded note of #100102 still names a card, or #100102 is not found: $(cat "$T/$CASE/run.out")"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh, src/s2.sh)' \
    || fail "growcheck c8 7 under Off, its change holding the files of the open #100102 (note reworded) that the stopped c7 filed, did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  # c8's block removed its worktree: c9's holds the core files alone, as after c7 dropped the files of #100102.
  local w=$T/$CASE/cards/c9
  git -C "$R" worktree add -q --detach "$w" && (cd "$w" && for f in c1 c2 c3; do echo "$f" > "src/$f.sh"; done) && git -C "$w" add -A || fail "c9's change could not be staged"
  fx_in 'growcheck c9 7 "'"$w"'" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c9" and .step == "blocked") | .reason')" ] \
    || fail "growcheck c9 7 under Off blocked, though its change holds no file of the open #100102 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7, the rule left On, and the judge keeps c8's change whole. Bug caught (review): only Off and
# Shadow were checked, so under On a kept change went on beside the open #100102 and both built src/s1.sh and
# src/s2.sh. c8 records its grown line (kept) and is blocked, naming #100102.
t_slicesgrownkeep() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; printf '%s\n' '{"verdict":"keep","why":"one change"}' > "$STUB/answer"
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c8") | .step' | tail -n 2 | tr '\n' ' ')" = 'grown blocked ' ] \
    && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh, src/s2.sh)' \
    || fail "growcheck c8 7 under On, the judge keeping a change that holds the files of the open #100102 that the stopped c7 filed, did not block after its grown line (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7, the rule left On, and the judge keeps src/s1.sh and src/s2.sh in c8's core and files a new slice
# for src/c3.sh alone. Bug caught (review): growprior() closes only open slices that share a file with the new ones, so
# #100102 stayed open, and with slices filed growcheck() skipped growbeside(): c8's core went to review beside #100102.
# c8 files #100103 and is then blocked, naming #100102.
t_slicesgrownfiledbeside() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; jq -c '.core = ["src/c1.sh","src/c2.sh","src/s1.sh","src/s2.sh"] | .slices[0].files = ["src/c3.sh"]' <<<"$GROWN" > "$STUB/answer"
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c8" and .step == "grown") | .grown.filed | @json')" = '[100103]' ] \
    && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh, src/s2.sh)' \
    || fail "growcheck c8 7 under On, the judge keeping src/s1.sh and src/s2.sh of the open #100102 in the core and filing src/c3.sh, did not block after the filing (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7; the owner sets Shadow, and c8's build is core-only (4 files, past split.growFiles 3), so its
# first growcheck() finds no overlap with the open #100102 and sets grown. Review 1 is a NO-GO, and its fix session
# edits src/s1.sh. Bug caught (review): growcheck() runs once a card, so review 2 read the change with src/s1.sh and
# it landed beside #100102. c8 is blocked before review 2, naming #100102, and does not land.
t_slicesgrownfixbeside() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=shadow > /dev/null || fail "control rules split=shadow failed"
  # c7's kept patch is core-only (src/c1.sh to src/c4.sh); c7 is blocked as a restart ends a card stuck in flight, and
  # the owner retries #7, whose card resumes from that patch.
  git -C "$FXWT" reset -q --hard HEAD && git -C "$FXWT" clean -qfd && (cd "$FXWT" && for f in c1 c2 c3 c4; do echo "$f" > "src/$f.sh"; done) \
    && git -C "$FXWT" add -A || fail "c7's core-only change could not be staged"
  fx_in 'block c7 7 "$FXWT" "file: its process is gone"'
  local out; out=$(loop retry 7 2>&1) || fail "retry 7 did not give back the blocked c7: $out"
  printf '%s\n' '{"verdict":"keep","why":"one change"}' > "$STUB/answer"
  # The resumed card's one session builds nothing; the fix session after review 1 edits src/s1.sh.
  echo 'if [ -e "$STUB/resumed" ]; then echo more >> src/s1.sh; else : > "$STUB/resumed"; fi' > "$STUB/build"
  printf '%s\n' "$NOGO" > "$STUB/review.1"; printf '%s\n' "$GO" > "$STUB/review.2"
  # loop: only a card's own review passes show a fix session adding a file after the one growcheck() of the card.
  loop run 1 > "$T/$CASE/run.out" 2>&1
  [ -z "$(st 'select(.step == "landed" and .issue == 7) | .card')" ] && [ "$(judged)" = 2 ] \
    && st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh)' \
    || fail "under Shadow, the fix after review 1 adding src/s1.sh of the open #100102, the card of #7 was not blocked before review 2 (judged $(judged)): $(st 'select(.issue == 7) | [.step, .reason] | @json') $(cat "$T/$CASE/run.out")"
}

# The same stop of c7; the owner renames the file heading of #100102 and leaves its note and file list as they are.
# Bug caught (review): growopen() found #100102 with no files, as no grown line names it, so under Off c8 built
# src/s1.sh and src/s2.sh beside it. Its files are those c7's start line planned, and c8 is blocked, naming #100102.
# The record check takes that start line and refuses each other shape of its slices.
t_slicesgrownheading() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "c7, its start line naming the slices it files"
  # The record check takes the start line's slices only as a list of {files} beside replaces.
  local s v; s=$(jq -c 'select(.card == "c7" and .step == "start" and .replaces)' "$ST/cards.jsonl")
  for v in '.slices = []' '.slices = [{"files":[]}]' '.slices = [{"files":["a"],"n":1}]' '.slices = "src/s1.sh"' '.slices = [{"files":[1]}]' 'del(.replaces)'; do
    [ -n "$(jq -c "$v" <<<"$s" | jq -Rrn -f "$SRC/jq/check.jq")" ] || fail "the record check took c7's start line edited by $v: $(jq -c "$v" <<<"$s")"
  done
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  editfiled 100102 'sub("## The files of that change this slice builds again"; "## Files")'
  fx_in 'growopen 7 | jq -c "map(select(.n == 100102) | [.by, .files])"'
  [ "$(cat "$T/$CASE/run.out")" = '[["c7",["src/s1.sh","src/s2.sh"]]]' ] || fail "growopen 7 did not find the files of #100102, its file heading renamed: $(cat "$T/$CASE/run.out")"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh, src/s2.sh)' \
    || fail "growcheck c8 7 under Off, its change holding the files of the open #100102 (file heading renamed), did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7, its start line as an engine wrote it before plans were recorded (no slices); after the upgrade
# the owner renames the file heading of #100102. Bug caught (review): growopen() found #100102 with no files (no list
# under the heading, no grown line, no plan), so under Off c8 built beside it. c8 is blocked, naming #100102.
t_slicesgrownoldheading() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  cp "$ST/cards.jsonl" "$STUB/cards.planned" && jq -c 'if .card == "c7" and .step == "start" and .replaces then del(.slices) else . end' "$STUB/cards.planned" > "$ST/cards.jsonl" \
    || fail "c7's start line could not be edited"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  editfiled 100102 'sub("## The files of that change this slice builds again"; "## Files")'
  fx_in 'growopen 7 | jq -c "map(select(.n == 100102) | [.by, .files])"'
  [ "$(cat "$T/$CASE/run.out")" = '[["c7",[]]]' ] || fail "growopen 7, c7's start line holding no plan and the heading of #100102 renamed, did not find #100102 with no files: $(cat "$T/$CASE/run.out")"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (its files cannot be read)' \
    || fail "growcheck c8 7 under Off, c7's start line holding no plan and the file heading of the open #100102 renamed, did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7, and the owner closes #100102. Two unrelated open issues copy a slice's first line ("slice 2 of
# 2", c7 planned one slice; and "slice" with no number) and the file heading, list src/s1.sh, and their notes name no
# card. Bug caught (review): growleft() took each issue whose note names no card for a slice of the stopped filing, so
# c8 was blocked under Off. A third, opened by an outside author ("slice notes", no place), lists src/s1.sh and
# src/s2.sh, the files of c7's planned slice. Bug caught (review): with no place read, growleft() counted an issue by
# its file list alone, whoever opened it, so c8 was blocked on it. c8 goes on.
t_slicesgrownunrelated() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  echo 100102 >> "$STUB/closed"
  local h=$'\n\n## The files of that change this slice builds again\n- src/s1.sh' b
  for b in "Follow-up of #7: slice 2 of 2. The owner wrote this.$h" "Follow-up of #7: slice notes from the owner.$h"; do
    jq -cn --argjson n "$(($(wc -l < "$STUB/filed") + 100101))" --arg b "$b" '{number: $n, title: "notes", body: $b, labels: [{name: "conveyor-followup"}]}' >> "$STUB/filed"
  done
  jq -cn --arg b "Follow-up of #7: slice notes from someone.$h"$'\n- src/s2.sh' '{number: 100105, title: "notes", body: $b, labels: [{name: "conveyor-followup"}], authorAssociation: "NONE", author: "someone"}' >> "$STUB/filed"
  fx_in 'growopen 7 | jq -c "map([.n, .by, .at, .own, .files])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[100103,null,[2,2],true,["src/s1.sh"]],[100104,null,null,true,["src/s1.sh"]],[100105,null,null,false,["src/s1.sh","src/s2.sh"]]]' ] \
    || fail "growopen 7 did not find the three unrelated issues as slices with no card (#100105 opened by an outside author, listing src/s1.sh and src/s2.sh): $(cat "$T/$CASE/run.out")"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c8" and .step == "blocked") | .reason')" ] \
    || fail "growcheck c8 7 under Off blocked on #100103, #100104 or #100105, open issues that only copy a slice's first line and file heading, or that an outside author opened with its file list (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7; the owner rewords the note of #100102 to name no card (as in t_slicesgrownoff), writes a line above it and
# changes its file list to src/c1.sh, a file of c8's change that c7 did not plan for the slice. Bugs caught (review):
# growleft() took a slice whose note names no card only when its listed files met c7's planned ones, and only when c7's
# start line recorded a plan, so c8 went on beside #100102 when c7 filed it before the plan was recorded, and when the
# owner changed its files. With no plan on record #100102 counts; with the plan it counts by its place, slice 1 of 1.
t_slicesgrownplan() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  editfiled 100102 '"The owner: see below.\n\n" + gsub("Conveyor card c7 moved this part out"; "The owner split this part out") | sub("(?m)^- .*src/s1\\.sh.*\n- .*src/s2\\.sh.*$"; "- src/c1.sh")'
  fx_in 'growopen 7 | jq -c "map(select(.n == 100102) | [.by, .at, .files])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[null,[1,1],["src/c1.sh"]]]' ] || fail "growopen 7 did not read #100102 as slice 1 of 1 with no card, listing src/c1.sh: $(cat "$T/$CASE/run.out")"
  # c7's start line as written before the plan was recorded: no slices.
  cp "$ST/cards.jsonl" "$STUB/cards.planned" && jq -c 'if .card == "c7" and .step == "start" and .replaces then del(.slices) else . end' "$STUB/cards.planned" > "$ST/cards.jsonl" \
    || fail "c7's start line could not be edited"
  fx_in 'growleft 7 c8 "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[{"n":100102,"files":["src/c1.sh"]}]' ] \
    || fail "growleft 7 c8, c7's start line holding no plan, did not count the open #100102 (src/c1.sh) (exit $RC): $(cat "$T/$CASE/run.out")"
  cp "$STUB/cards.planned" "$ST/cards.jsonl" || fail "c7's start line could not be put back"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/c1.sh)' \
    || fail "growcheck c8 7 under Off, its change holding src/c1.sh that the open #100102 now lists, did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same stop of c7, with the plan on record; the owner rewords #100102's first line so that it names no card and
# spells out its place ("slice one of one"), and leaves its file heading and list. Bug caught (review): growleft()
# counted a slice whose note names no card only by its place, so #100102 (place null) was dropped and c8 built its
# files under Off. With no place read, it counts when its files are those of a planned slice.
t_slicesgrownplaceless() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: as above
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly; loop control rules split=off > /dev/null || fail "control rules split=off failed"
  editfiled 100102 'sub("^[^\n]*"; "Follow-up of #7: slice one of one.")'
  fx_in 'growopen 7 | jq -c "map(select(.n == 100102) | [.by, .at, .own, .files])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[null,null,true,["src/s1.sh","src/s2.sh"]]]' ] || fail "growopen 7 did not read #100102 as opened by you, with no card and no place, listing src/s1.sh and src/s2.sh: $(cat "$T/$CASE/run.out")"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh' \
    || fail "growcheck c8 7 under Off, #100102 reworded to 'slice one of one' and still listing src/s1.sh, did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held the open slice #100101; c7 records the start line that names it as replaced and is killed as it closes
# it, so #100101 stays open. Bug caught: c8 took the open #100101 as its own replacement and marked it handed, so after
# c9 closed it, filed #100102 and was killed before growafter(), c10 dropped #100101 from recovery and #100102 stayed
# unheld. c8 hands nothing, and c10 holds #100102.
t_slicesgrownopenstop() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; exit 9; }; real_gh_write "$@"; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never goes on to close
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.card == "c7" and .step == "start" and .replaces) | .replaces | map(.n) | @json')" = '[100101]' ] \
    || fail "c7 was not killed after it recorded #100101 as replaced and before it closed it (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c8" and .handed) | .handed | @json')" ] \
    || fail "splitcheck c8 7 marked the still open #100101 as handed (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  : > "$STUB/closed"; openonly # nothing is closed yet, and this list reads $STUB/closed
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; session() { echo "{}"; }; checked() { :; }; growcheck c9 7 "$FXWT" "$(big 7)" brief' # sleep: as above
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c9 was not killed after it closed #100101, filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c10 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = true ] && [ "$(st 'select(.card == "c10") | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh","src/s2.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c10 7 did not hold #100102, filed by c9 in place of the held #100101 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The owner held the open slice #100101 (src/s1.sh) and not #100102 (src/s2.sh); c7 closes both, files #100103 in their
# place and is killed before growafter(); the owner then reopens #100101. Bugs caught (review): recovery dropped the
# reopened #100101, so #100103 started with no hold; a recovery that gives up when one recorded slice is open would
# hand neither. c8 hands both on, each for its own file, and #100103 starts held.
t_slicesgrownreopened() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh"]' '["src/s2.sh"]' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(sort "$STUB/closed" 2>/dev/null | paste -sd, -)" = 100101,100102 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102,100103]' ] \
    || fail "c7 was not killed after it closed #100101 and #100102, filed #100103 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -vx 100101 "$STUB/closed" > "$STUB/closed.new"; mv "$STUB/closed.new" "$STUB/closed"; openonly
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ "$(jq -c '.held | index(100103) != null' "$ST/control.json")" = true ] \
    && [ "$(st 'select(.card == "c8" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100103]},{"n":100102,"files":["src/s2.sh"],"to":[100103]}]' ] \
    || fail "splitcheck c8 7, with the held #100101 reopened and #100102 closed, did not hand both to #100103 and hold it (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# c7 replaces #100101 with #100102 (src/s1.sh and src/s2.sh). The owner holds #100102; c8 records it as replaced and is
# killed as it closes it; the owner reopens the older #100101. Bug caught (review): c9 took #100101 as the replacement
# of #100102, held it and marked #100102 handed, so the slice filed later in place of #100102 had no hold. c9 hands
# nothing and leaves #100101 unheld.
t_slicesgrownolder() {
  grownagain '' '' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 did not replace #100101 with #100102 (exit $RC): $(cat "$T/$CASE/run.out")"
  (cd "$FXWT" && eval "$FIVE") && git -C "$FXWT" add -A || fail "c8's change could not be staged"
  openonly
  fx_in 'locked control hold 100102 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100102" ] || { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; exit 9; }; real_gh_write "$@"; }; session() { echo "{}"; }; checked() { :; }; growcheck c8 7 "$FXWT" "$(big 7)" brief' # sleep: the subshell waits for the card's kill, so it never goes on to close
  [ "$RC" = 137 ] && [ "$(cat "$STUB/closed")" = 100101 ] && [ "$(st 'select(.card == "c8" and .step == "start" and .replaces) | .replaces | map(.n) | @json')" = '[100102]' ] \
    || fail "c8 was not killed after it recorded #100102 as replaced and before it closed it (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  : > "$STUB/closed"
  fx_in 'splitcheck c9 7'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c9" and .handed) | .handed | @json')" ] && [ "$(jq -c '.held | index(100101) != null' "$ST/control.json")" = false ] \
    || fail "splitcheck c9 7, with the older #100101 reopened, took it as the replacement of the open #100102 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# c6 filed #100101 (src/s1.sh and src/s2.sh) and its sibling #100102 (src/x.sh). The owner holds #100101; c7 records it
# as replaced and is killed as it closes it, having filed nothing; the owner edits #100102 to take src/s1.sh. Bug caught
# (review): c8 took the newer #100102 as #100101's replacement, held it and marked #100101 handed, so the slice filed
# later in #100101's place had no hold. Only a slice whose note names c7 is its replacement: c8 hands nothing.
t_slicesgrownsibling() {
  grownagain '' 'locked control hold 100101 > /dev/null || exit 8; echo "$BASHPID" > "$STUB/cardpid"; eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; exit 9; }; real_gh_write "$@"; }; ' '["src/s1.sh","src/s2.sh"]' '["src/x.sh"]' # sleep: the subshell waits for the card's kill, so it never goes on to close
  [ "$RC" = 137 ] && [ ! -e "$STUB/closed" ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    && [ "$(st 'select(.card == "c7" and .step == "start" and .replaces) | .replaces | map(.n) | @json')" = '[100101]' ] \
    || fail "c7 was not killed after it recorded #100101 as replaced and before it closed it (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  editfiled 100102 'sub("- src/x.sh"; "- src/s1.sh")'
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.card == "c8" and .handed) | .handed | @json')" ] && [ "$(jq -c '.held | index(100102) != null' "$ST/control.json")" = false ] \
    || fail "splitcheck c8 7, with the sibling #100102 edited to take src/s1.sh, took it as the replacement of the open #100101 (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# #100102 is an ordinary issue (no follow-up label) with `Depends on: #100101`, an open grown slice (src/s1.sh and
# src/s2.sh) that c7 closes to file #100103 in its place. Bug caught (review of #1684): from the close until growafter()
# #100102 waited on nothing open, so a loop turn could pick it before #100103 was filed; a refused edit then did not
# undo that pick. #100102 waits on #7 when #100101 closes, then on #100103 too.
t_slicesgrownwait() {
  grownagain '' 'editfiled 100102 '\''"Plain issue.\n\nDepends on: #100101"'\'' '\''map(select(.name != "conveyor-followup"))'\''; eval "real_$(declare -f gh_write)"
    gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || jq -r '\''select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")'\'' "$STUB/filed" > "$STUB/at-close"; real_gh_write "$@"; }; ' '["src/s1.sh","src/s2.sh"]' '["src/x.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/at-close" 2>/dev/null)" = 'Depends on: #100101, #7' ] \
    || fail "#100102 did not wait on #7 as c7 closed #100101, the slice it waits on (exit $RC): $(cat "$STUB/at-close" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #100101, #7, #100103' ] \
    || fail "#100102 does not wait on #100103, filed in place of #100101: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
}

# Run in c7 as GitHub closes #100101: #100102 comes to wait on #100101 just before the close (after growwait() read
# the open issues), then the pick's order (a dry pick: the same records and control record, and no write) is asked
# from the open list as GitHub gives it after the close (pick-at-close), and from the same list with #100102's
# `Depends on:` line left out (pick-nodep).
closepick() { # <gh_write's arguments>
  [ "$1 $2 $3" = "issue close 100101" ] || { real_gh_write "$@"; return; }
  jq -c 'if .number == 100102 then .body = "Plain issue.\n\nDepends on: #100101" | .labels = [] else . end' "$STUB/filed" > "$STUB/filed.new" && mv "$STUB/filed.new" "$STUB/filed" || exit 8
  real_gh_write "$@" || return
  jq -cs '.[0] + (.[1:] | map(select(.number != 100101) | . + {authorAssociation: "OWNER"}))' "$STUB/issues.json" "$STUB/filed" > "$STUB/open.json" || exit 8
  jq -c 'map(if .number == 100102 then .body = "Plain issue." else . end)' "$STUB/open.json" > "$STUB/nodep.json" || exit 8
  ( drypick "$STUB/open.json" "$ST" ) > "$STUB/pick-at-close"; ( drypick "$STUB/nodep.json" "$ST" ) > "$STUB/pick-nodep"
}
# #100102 (src/x.sh) comes to depend on the open grown slice #100101 (src/s1.sh and src/s2.sh) after c7's growwait()
# read the open issues, and before c7 closes #100101 to file #100103 in its place. Bug caught (review of #1684): from
# the close until growafter() #100102 waited on nothing open, so a pick there took it, and the edit after did not undo
# that. The pick at the close takes nothing, while the same list with no `Depends on:` line takes #100102: it waits on
# #7, whose filing names #100101 as replaced. growafter() then makes it wait on #100103.
t_slicesgrownwaitlate() {
  grownagain '' 'eval "real_$(declare -f gh_write)"; gh_write() { closepick "$@"; }; ' '["src/s1.sh","src/s2.sh"]' '["src/x.sh"]'
  [ "$RC" = 2 ] && [ "$(cat "$STUB/pick-nodep" 2>/dev/null)" = 100102 ] && [ -z "$(cat "$STUB/pick-at-close" 2>/dev/null)" ] \
    || fail "the pick as #100101 closed, from $(jq -c 'map({number, body})' "$STUB/open.json" 2>/dev/null), took $(cat "$STUB/pick-at-close" 2>/dev/null), not nothing (with no Depends on line: $(cat "$STUB/pick-nodep" 2>/dev/null), not 100102; exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #100101, #100103' ] \
    || fail "#100102 does not wait on #100103, filed in place of #100101: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
}

# The owner held #100101 (src/s1.sh and src/s2.sh); c7 closes it to file #100102 (src/s1.sh) and a slice for
# src/s2.sh in its place, and is killed as it files the second. c8 holds #100102 as it starts (growresume()). Bug
# caught (review of #1684): c8 marked all of #100101 as handed, though only its src/s1.sh had a slice, so c9, which
# files the slices again, filed the one for src/s2.sh (#100104) with no hold. c8 hands only src/s1.sh, and #100104
# starts held, as does #100103, filed in place of #100102.
t_slicesgrownhandedpart() {
  grownagain "$GROWN2" 'locked control hold 100101 > /dev/null || exit 8; killatfile 2; echo "$BASHPID" > "$STUB/cardpid"; ' '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before its second slice (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  fx_in 'splitcheck c8 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.card == "c8" and .handed) | .handed | @json')" = '[{"n":100101,"files":["src/s1.sh"],"to":[100102]}]' ] \
    || fail "splitcheck c8 7 did not hand #100101's src/s1.sh alone to #100102 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'session() { echo "{}"; }; checked() { :; }; growcheck c9 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 2 ] && [ "$(grownwhy)" = '["split",[100103,100104],[100102],"apart"]' ] && [ "$(jq -c '.held | [index(100103) != null, index(100104) != null]' "$ST/control.json")" = '[true,true]' ] \
    || fail "#100104, filed by c9 for src/s2.sh of the held #100101, or #100103, in place of the held #100102, is not held (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The start line of c7's grown filing, which names the slices it closes, cannot be synced to disk (SYNCFAIL,
# splitresume.test.sh). Bug caught (review of #1684): it was appended with no sync, so a power cut after the close could
# lose it, and the next card filed the new slices with nothing of what held the closed one back. c7 closes nothing
# and ends (record(): a card with a worktree folder is blocked too; this one has none).
t_slicesgrownsync() {
  grownagain '' "$SYNCFAIL" '["src/s1.sh","src/s2.sh"]'
  [ "$RC" = 1 ] && [ ! -e "$STUB/closed" ] && grep -q 'conveyor: cannot record c7 start' "$T/$CASE/run.out" \
    || fail "c7, with its filing's start line not synced, closed #100101 or did not end (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}
