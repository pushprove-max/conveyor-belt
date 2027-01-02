#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: privacy and GitHub writes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs (plan section 8, P4 and P5): a finding holding a home path is posted on a public repo's issue; the held text
# is lost, or the card's reason does not say why nothing was posted; a private repo's (the host project's) comments
# stop posting; a write is made on a public repo whose named terms file cannot be read. The card is blocked here by
# its second review, which fails, after a NO-GO whose P1 finding quotes the home path, so its blocked comment, which
# quotes the finding, is held. (A follow-up of such a finding is filed masked: review.test.sh, t_privmask.)
t_privacy() {
  # The home path is put together here, as AT is, so this file holds none itself.
  local H=/home; local f="[P1] a.txt:1 reads $H/user/notes.txt" S a b; export XDG_CONFIG_HOME=$T/$CASE/config
  setup "[$(issue 7 2026-01-01)]"; S=$ST; printf '%s\nUSER-VISIBLE: no\nVERDICT: NO-GO\n' "$f" > "$STUB/review.1"
  echo '[ "$(wc -l < "$STUB/reviews")" -lt 2 ] || exit 3' > "$STUB/review-cmd"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"; echo 'case:Zed' > "$STUB/terms"; jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo PUBLIC > "$STUB/visibility"
  # loop: only a card run blocks with its last review's findings in the comment that the privacy check holds
  loop run >/dev/null 2>&1
  [ ! -e "$STUB/comments" ] && [ ! -e "$STUB/filed" ] || fail "a public repo's issue got the home path: $(cat "$STUB/comments" "$STUB/filed" 2>&1)"
  grep -q '^review 2: .*not posted on the issue: conveyor: privacy: nothing posted; the text is kept at <state>/privacy/[^:]*: line [0-9]*: home path' <<<"$(st 'select(.step == "blocked") | .reason')" \
    || fail "the blocked reason does not say the privacy check held the comment: $(st 'select(.step == "blocked") | .reason')"
  [ "$(ls "$S/privacy" | wc -l)" = 1 ] && grep -q "reads $H/user/notes.txt" "$S/privacy"/* && grep -q '<state>/kept/' "$S/privacy"/* \
    && ! grep -q "$T" "$S/privacy"/* || fail "the held comment is not kept locally, or names an absolute path: $(ls "$S/privacy"; cat "$S/privacy"/*)"
}

# The checks of gh-write itself, a public repository's, with no run of the loop: each part is a case of its own (privwrite,
# privfiles, privjson), so they run side by side. privsetup: a public repository with its terms file (in the host file
# unless "none" is given), the case's home path in H and body files holding it.
privsetup() {
  H=/home; export XDG_CONFIG_HOME=$T/$CASE/config # the home path is put together here, as AT is, so this file holds none itself
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$XDG_CONFIG_HOME/conveyor"; echo 'case:Zed' > "$STUB/terms"
  [ "${1:-}" = none ] || jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo PUBLIC > "$STUB/visibility"; printf 'reads %s\n' "$H/user/notes.txt" > "$T/$CASE/body"
  # api's --input is JSON, checked as GitHub decodes it: an escaped path is still a home path.
  printf '%s' '{"body":"reads \/home\/user\/notes.txt"}' > "$T/$CASE/body.json"
}
t_privwrite() {
  privsetup none
  # Bug (#630): the terms file is optional, yet a public repo with no host file (so no terms file) posted nothing at
  # all. With none, the check runs with no word list: a clean text posts, and a home path is still held.
  out=$(loop gh-write issue comment 7 --body hello 2>&1) && [ "$(cat "$STUB/comments")" = '7 --body hello' ] \
    || fail "a public repo with no terms file did not post a clean text: $out"
  out=$(loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] \
    || fail "a public repo with no terms file posted a home path: $out"
  # A terms file the host file names and that cannot be read (a typo, a file moved) posts nothing: its terms are unknown.
  rm "$STUB/comments"; jq -n --arg t "$STUB/none" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  out=$(loop gh-write issue comment 7 --body hello 2>&1); [ $? = 3 ] && grep -q "terms file cannot be read" <<<"$out" && [ ! -e "$STUB/comments" ] \
    || fail "a public repo's write went out with its named terms file unreadable: $out"
  # With a readable one, a clean text posts and a term is held, unnamed.
  jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  loop gh-write issue comment 7 --body hello >/dev/null 2>&1 && [ "$(cat "$STUB/comments")" = '7 --body hello' ] || fail "a clean comment was not posted: $(cat "$STUB/comments" 2>&1)"
  # An option's value that looks like a file flag is text: it is posted, and no file is read.
  out=$(loop gh-write issue comment 7 --body -Foo 2>&1) && out=$(loop gh-write issue comment 7 --body --body-file=x 2>&1) \
    && [ "$(tail -2 "$STUB/comments")" = $'7 --body -Foo\n7 --body --body-file=x' ] || fail "a body that starts with a file flag was not posted: $out"
  sed -i '2,$d' "$STUB/comments"
  out=$(printf 'from Zed\n' | loop gh-write issue comment 7 --body-file - 2>&1); [ $? = 3 ] && grep -q 'line 5: private term (terms file line 1)' <<<"$out" \
    && ! grep -q Zed <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "a private term was posted, or named in the refusal: $out"
}

# A body gh reads from a file is checked, in each form gh takes it. One comment is posted before (the count of
# comments then stays 1 when nothing more is posted).
t_privfiles() {
  privsetup; echo '7 --body hello' > "$STUB/comments"
  # Each form gh reads a file in: "<flag> " passes the file as the next argument, any other is joined to it.
  for a in '--body-file ' '-F ' '-wF ' '--body-file=' '-F' '-F=' 'api --field=body=@' 'api -Fbody=@' 'api -F=body=@' 'api --field body=@' \
    'api --input=' 'api --input '; do
    set -- issue comment 7; b=$T/$CASE/body; [[ $a != api* ]] || { set -- api repos/o/r/issues/7/comments; a=${a#api }; }
    [[ $a != --input* ]] || b=$b.json
    case $a in *' ') out=$(loop gh-write "$@" "${a% }" "$b" 2>&1) ;;
      *' '*) out=$(loop gh-write "$@" "${a%% *}" "${a#* }$b" 2>&1) ;;
      *) out=$(loop gh-write "$@" "$a$b" 2>&1) ;; esac
    [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "a body read from a file ($a) was posted unchecked: $out"
  done
  # Bug: release create's --notes-file was passed to gh unread, so release notes were published with no check.
  out=$(loop gh-write release create v1 --notes-file "$T/$CASE/body" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "release notes read from a file were posted unchecked: $out"
  out=$(loop gh-write release create v1 --notes-file="$T/$CASE/body" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "release notes read from --notes-file= were posted unchecked: $out"
  # pr review's --comment, -c and -a are switches, so the file after them is still read; issue edit's -m takes a value.
  for a in --comment -c -a; do
    out=$(loop gh-write pr review 7 "$a" --body-file="$T/$CASE/body" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "pr review $a hid a body file from the check: $out"
  done
  out=$(loop gh-write pr review 7 -cF "$T/$CASE/body" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "pr review -cF hid a body file from the check: $out"
}

# A value option's text that starts with a file flag is no file; a JSON or GraphQL body is checked as GitHub decodes
# it. One comment is posted before, as in privfiles.
t_privjson() {
  privsetup; echo '7 --body hello' > "$STUB/comments"
  out=$(loop gh-write issue edit 7 -m -Foo 2>&1) || fail "a milestone that starts with -F was read as a file: $out"
  # A group of short options gives its value option the next argument (-cb <text>), and an alias (new) its options.
  out=$(loop gh-write pr review 7 -cb -Foo 2>&1) || fail "pr review -cb's body that starts with -F was read as a file: $out"
  out=$(loop gh-write issue new --title t --body $'b\n## Done when\n- x' -m -Foo 2>&1) || fail "issue new's milestone that starts with -F was read as a file: $out"
  # A repository option before the command leaves the command's own value options in force, and api still api.
  out=$(loop gh-write --repo o/r issue close 7 --comment -Foo 2>&1) || fail "issue close's comment after --repo was read as a file: $out"
  out=$(loop gh-write -R o/r api repos/o/r/issues/7/comments -Fbody=@"$T/$CASE/body" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    || fail "api's body file after -R was posted unchecked: $out"
  out=$(loop gh-write api repos/o/r/issues/7/comments --input - < "$T/$CASE/body.json" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "an escaped home path in JSON on standard input was posted: $out"
  # A decoded NUL does not make the check skip the text as binary.
  out=$(printf '%s' '{"body":"\/home\/user\/notes.txt","unused":"\u0000"}' | loop gh-write api repos/o/r/issues/7/comments --input - 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "a home path beside a decoded NUL was posted: $out"
  # A surrogate pair decodes as the one character GitHub posts, so a term that holds it is still found.
  printf 'case:Acme\360\220\220\200\n' >> "$STUB/terms"
  out=$(printf '%s' '{"body":"Acme\ud801\udc00"}' | loop gh-write api repos/o/r/issues/7/comments --input - 2>&1)
  [ $? = 3 ] && grep -q 'private term (terms file line 2)' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "a term escaped as a surrogate pair was posted: $out"
  sed -i '2,$d' "$STUB/terms"
  # GraphQL decodes its own escapes inside the query JSON carries, and a -f query is GraphQL alone.
  out=$(jq -nc --arg b '\u002fhome\u002fuser\u002fnotes.txt' '{query: ("mutation { addComment(input: {subjectId: \"I\", body: \"" + $b + "\"}) { clientMutationId } }")}' \
    | loop gh-write api graphql --input - 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "a GraphQL-escaped home path in JSON was posted: $out"
  out=$(loop gh-write api graphql -f query='mutation { addComment(input: {subjectId: "I", body: "\u{2f}home\u{2f}user"}) { clientMutationId } }' 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "a GraphQL-escaped home path in a -f query was posted: $out"
  out=$(printf 'hello' | loop gh-write api markdown/raw --method POST --header 'Content-Type: text/plain' --input - 2>&1) || fail "a clean body that is not JSON was refused: $out"
  out=$(loop gh-write issue comment 7 --body-file "$T/$CASE/none" 2>&1); [ $? = 3 ] && [ "$(wc -l < "$STUB/comments")" = 1 ] || fail "an unreadable body file was posted: $out"
}

# Bug (#1486): with the host file naming a terms file that cannot be read, privwords() ran the check with no terms and
# passed, so privmask() left a term in a public card's Rollout lines (cardready(), lib/cardland.sh) and the commit
# carried it. Now the check fails, and the card is blocked. With the file readable, the same line has the term masked.
t_privterms() {
  privsetup; local ro='Open port 22 to Zed | the deploy fails | a.txt:2' h
  fx_in "privmask '$ro'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'Open port 22 to <private term> | the deploy fails | a.txt:2' ] \
    || fail "privmask '$ro' with a readable terms file did not mask the term (exit $RC): $(cat "$T/$CASE/run.out")"
  # Each host file names a terms file that cannot be read (<stub>/none is missing, <stub>/empty is readable and empty).
  # Bugs: the shell dropped a line break at the end of the name (h1) or a NUL byte in it (h2), so <stub>/empty was read
  # in place of the file named; of a host file of two values, the first named the file, and the second named
  # <stub>/empty (h3, termsfile()) or no file (h4, termsnamed()); each time the check passed with no terms.
  : > "$STUB/empty"; mkdir "$T/$CASE/hosts"
  jq -n --arg t "$STUB/none" '{terms: $t}' > "$T/$CASE/hosts/h0"
  jq -n --arg t "$STUB/empty" '{terms: ($t + "\n")}' > "$T/$CASE/hosts/h1"
  jq -n --arg t "$STUB/em" '{terms: ($t + "\u0000pty")}' > "$T/$CASE/hosts/h2"
  jq -n --arg t "$STUB" '{terms: ($t + "/none\n")}, {terms: ($t + "/empty")}' > "$T/$CASE/hosts/h3"
  jq -n --arg t "$STUB/none" '{terms: $t}, {}' > "$T/$CASE/hosts/h4"
  for h in "$T/$CASE"/hosts/h*; do
    cp "$h" "$XDG_CONFIG_HOME/conveyor/host.json"; fx_in "privmask '$ro'"
    [ "$RC" != 0 ] && grep -q "terms file cannot be read" "$T/$CASE/run.out" && ! grep -q Zed "$T/$CASE/run.out" \
      || fail "privmask '$ro' with the host file ${h##*/} $(jq -c . "$h" | paste -sd ' ' -) did not fail, or printed the term (exit $RC): $(cat "$T/$CASE/run.out")"
  done
}

# privkeep: a public repository that lands as pr, with a terms file of a comment, a blank line, a term, a term of regex
# characters and a case-sensitive term in the host file; card 1 landed (la_land, landas.test.sh). privbuild <fields>:
# card 1's build line, written by record() as dwchecked() (lib/donewhen.sh) writes a session's reply; prints it as kept.
privkeep() {
  setup "[$(issue 1 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'; echo PUBLIC > "$STUB/visibility"
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor"
  printf '# hosts\n\nbuildbox\nv1.2+\ncase:Zed\n' > "$STUB/terms"; jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  la_land 1
}
privbuild() { # <extra fields of the build line>
  # In a shell loaded as `run` loads one (fx_in), as the build's line is written: termmask() reads privwords() there.
  PRIVX=$1 fx_in 'record c1 1 build ok "$PRIVX"'; [ "$RC" = 0 ] || fail "card 1's build line could not be written: $1: $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c1" and .step == "build")' "$ST/cards.jsonl" | tail -n 1
}
# Bug (#1988): a card's reply named a term of the host's terms file, the engine kept the line as it was, and every
# push then failed to update the landing pull request, whose body is made from the kept lines: the privacy check
# refused it. Each term in the reply's fields is kept as [private], matched as the check matches it: a whole word, any
# case unless the term starts with case:, its regex characters plain; a field the issue does not name (title) is kept.
# D3 (bug: the mask and the check differed): a term written as a JSON escape, which gh_write decodes, and a term before
# a combining accent, which the check's grep reads as a whole word, are each kept as [private] too.
t_privkept() {
  local got body want
  privkeep
  got=$(privbuild '{"title":"buildbox","doneWhen":{"items":2,"met":2,"failed":[]},"doneLines":["D1 met: on BuildBox, rc=0 (v1.2+)","D2 met: Zed and zed; buildboxes, v1x2+","D3 met: \\u0062uildbox and buildbox́ ok"],"doneWhenItems":[{"n":1,"text":"run on buildbox","said":"on BUILDBOX"}],"reason":"ran on buildbox_2 and buildbox"}')
  want='{"title":"buildbox","doneLines":["D1 met: on [private], rc=0 ([private])","D2 met: [private] and zed; buildboxes, v1x2+","D3 met: [private] and [private] ok"],"doneWhenItems":[{"n":1,"text":"run on [private]","said":"on [private]"}],"reason":"ran on buildbox_2 and [private]","result":"ok"}'
  [ "$(jq -c '{title, doneLines, doneWhenItems, reason, result}' <<<"$got")" = "$want" ] || fail "the build line was not kept with each term as [private] and the rest as written: $got"
  la_eng push c1 1 || fail "the push failed: its pull request body was refused: $(tail -n 2 "$ST/cards.jsonl")"
  body=$(jq -r .body "$STUB/pr.7" 2>/dev/null) && grep -qF '  - D1 met: on [private], rc=0 ([private])' <<<"$body" \
    || fail "the pull request body does not carry the kept Done-when line: $body"
  "$SRC/privacy/check.sh" --terms "$STUB/terms" <<<"$body" || fail "the pull request body made from the kept lines fails the privacy check: $body"
}
# The machine fault belongs in the issue comment, but other runs' temp paths would leak there.
t_privtemproom() {
  privsetup
  fx_in 'reason="The build machine has too little temp space. 0 MB free; largest entries in the temp folder: private-run"
    shown="" patch="" blockcomment c1 7 "$T/$CASE/wt" "$reason"'
  [ "$RC" = 0 ] && grep -qF "0 MB free" "$T/$CASE/run.out" && ! grep -qF private-run "$T/$CASE/run.out" ||
    fail "the public comment lost the machine fault or showed a local path: $(cat "$T/$CASE/run.out")"
}

# Bug (#1988): a blocked card's issue comment (blockcomment(), lib/push.sh) showed the card's reason and last reply as
# the session wrote them, so a reply that named a term made gh_write refuse the comment. Each term, also one written as
# a JSON escape, is now [private] in it, as in a kept reply.
# Bug (follow-up of #1988): the mask ran on the kept patch's path too, so a state folder whose path names a term lost
# that part before gh_write could show the folder as <state>, and the raw path (a home path) made the check refuse the
# comment. The comment shows the patch as <state>/kept/<card>/<card>.patch, as gh_write would post it.
t_privblocked() {
  privsetup
  jq -n --arg t "$STUB/terms" --arg d "$T/$CASE/Zed/state" '{terms: $t, stateDir: $d}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # The reply's second term is the JSON escape (backslash, u005a, ed), put together here so no tool decodes it first.
  PRIVR="ran on Zed and "'\'u005aed fx_in 'reason="stopped at Zed"; shown=$PRIVR; patch=$ST/kept/c1/c1.patch; pfiles=1; pnote=
    mkdir -p "${patch%/*}" && echo diff > "$patch" && echo 0123456789 > "${patch%.patch}.base" && blockcomment c1 7 "$T/$CASE/wt" "$reason"'
  [ "$RC" = 0 ] && grep -qF 'stopped at [private]' "$T/$CASE/run.out" && grep -qF 'ran on [private] and [private]' "$T/$CASE/run.out" \
    || fail "blockcomment with the reason 'stopped at Zed' and the reply 'ran on Zed and \\u005aed' did not show each term as [private] (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qF '`<state>/kept/c1/c1.patch`' "$T/$CASE/run.out" && ! grep -qF "$T/$CASE" "$T/$CASE/run.out" \
    || fail "blockcomment with a patch kept under the state folder $T/$CASE/Zed/state did not show it as <state>/kept/c1/c1.patch: $(cat "$T/$CASE/run.out")"
  "$SRC/privacy/check.sh" --terms "$STUB/terms" "$T/$CASE/run.out" \
    || fail "the comment blockcomment built from the reply 'ran on Zed and \\u005aed' fails the privacy check: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: masking that changes a reply with no term (its spacing, its escapes, a word that only holds a term).
t_privkeptnone() {
  local x='{"doneWhen":{"items":1,"met":1,"failed":[]},"doneLines":["D1 met:  two  spaces, \"quotes\", tab\there, café, buildboxes, a\\\\b"],"doneWhenItems":[{"n":1,"text":"t","said":"s"}],"reason":"ok: [x] (y)"}'
  privkeep
  [ "$(privbuild "$x" | jq -c '{doneWhen, doneLines, doneWhenItems, reason}')" = "$(jq -c . <<<"$x")" ] || fail "a reply with no term was not kept as written: $(privbuild "$x")"
}

# A private repository (the gh stub's visibility when a case sets none): the finding t_privacy holds is posted and
# filed. Bug (#2814): the gh write logged a privacy warning there too, though the check is for public text alone.
t_privprivate() {
  local H=/home; local f="[P2] a.txt:1 reads $H/user/notes.txt" # the home path is put together here, as AT is
  setup "[$(issue 7 2026-01-01)]"; for i in 1 2 3; do printf '%s\nUSER-VISIBLE: no\nVERDICT: NO-GO\n' "$(moved "${i/3/}" "$f")" > "$STUB/review.$i"; done
  [ ! -e "$STUB/visibility" ] || fail "the case's repository is not the gh stub's default, private"
  # loop: only a whole card files its review's findings as follow-ups when its loop ends, the warning in its output
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  grep -q "reads $H/user/notes.txt" "$STUB/filed" && [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "a private repo's follow-up was not filed: $(cat "$STUB/filed" 2>&1)"
  ! grep -q 'privacy' <<<"$out" || fail "a gh write in a private repository logged a privacy line: $out"
}
# Bug it catches: gh_write took the pack remote's visibility for a write that --repo, -R, GH_REPO or an api path
# repos/<owner>/<name> sends to another repository, so a private project posted a home path unchecked to a public one.
# The same text with no repository named goes to the pack remote's private repository, and is posted.
t_privrepoother() {
  local a
  privsetup none; echo PRIVATE > "$STUB/visibility"
  out=$(loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1) && [ "$(wc -l < "$STUB/comments")" = 1 ] \
    || fail "the private pack remote's own write was not posted: $out"
  for a in '--repo o/public' '-R o/public'; do
    # shellcheck disable=SC2086 # $a: an option and its value, two words
    out=$(loop gh-write $a issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] \
      || fail "gh-write $a issue comment 7 --body <a home path>, from a private project, was posted unchecked: $out"
  done
  out=$(GH_REPO=o/public loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] \
    || fail "GH_REPO=o/public gh-write issue comment 7 --body <a home path>, from a private project, was posted unchecked: $out"
  out=$(loop gh-write api repos/o/public/issues/7/comments -f body="$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    || fail "gh-write api repos/o/public/issues/7/comments -f body=<a home path>, from a private project, was posted unchecked: $out"
  # Bug: a target privhere() could not name (another repository's issue URL, a graphql mutation by node ID) skipped the
  # check. The engine's own api form, repos/{owner}/{repo}/..., still goes to the private pack remote and is posted.
  out=$(loop gh-write issue comment https://github.com/o/public/issues/7 --body "$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] \
    || fail "gh-write issue comment https://github.com/o/public/issues/7 --body <a home path>, from a private project, was posted unchecked: $out"
  out=$(loop gh-write api graphql -f query="mutation { addComment(input: {subjectId: \"I\", body: \"$(cat "$T/$CASE/body")\"}) { clientMutationId } }" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    || fail "gh-write api graphql -f query=<an addComment of a home path>, from a private project, was posted unchecked: $out"
  # Bug: privhere() named the repository but not the host, so a write that --hostname or GH_HOST sends to another
  # GitHub host (a public repository of the same owner and name there) was posted unchecked.
  out=$(loop gh-write api --hostname ghe.example.com 'repos/{owner}/{repo}/issues/7/comments' -f body="$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    || fail "gh-write api --hostname ghe.example.com repos/{owner}/{repo}/issues/7/comments -f body=<a home path>, from a private project, was posted unchecked: $out"
  out=$(GH_HOST=ghe.example.com loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" && [ "$(wc -l < "$STUB/comments")" = 1 ] \
    || fail "GH_HOST=ghe.example.com gh-write issue comment 7 --body <a home path>, from a private project, was posted unchecked: $out"
  out=$(loop gh-write api 'repos/{owner}/{repo}/issues/7/comments' -f body="$(cat "$T/$CASE/body")" 2>&1) \
    || fail "gh-write api repos/{owner}/{repo}/issues/7/comments, the private pack remote's own write, was refused: $out"
}
# Bug it catches: privhere() read the value -- of a value option (--jq --, which gh takes as the jq text) as the end of
# options, so the --hostname=<host> after it went unchecked and a private project's home path was posted to that host.
t_privvaluedash() {
  privsetup none; echo PRIVATE > "$STUB/visibility"
  out=$(loop gh-write api 'repos/{owner}/{repo}/issues/7/comments' --jq -- --hostname=ghe.example.com -f body="$(cat "$T/$CASE/body")" 2>&1); [ $? = 3 ] && grep -q 'home path' <<<"$out" \
    || fail "gh-write api repos/{owner}/{repo}/issues/7/comments --jq -- --hostname=ghe.example.com -f body=<a home path>, from a private project, was posted unchecked: $out"
}

# Bug (#2814): cliwords() left out each line the privacy check hits in a private repository too, whose words are not
# published. The credential mask stays in every repository; in a public one the address's line is still left out.
t_privcliwords() {
  setup '[]'; printf 'Authorization: Bearer %s\ncontact: ops%scorp-mail.test\n' "$(printf 'Ab9x%.0s' {1..10})" "$AT" > "$T/$CASE/err"
  [ ! -e "$STUB/visibility" ] || fail "the case's repository is not the gh stub's default, private"
  fx_in 'cliwords "$(cat "$T/$CASE/err")"; echo ---; echo PUBLIC > "$STUB/visibility"; rm -f "$PRIVVIS"; cliwords "$(cat "$T/$CASE/err")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "Authorization: Bearer [left out]
contact: ops${AT}corp-mail.test
---
Authorization: Bearer [left out]
[a line left out: email]" ] || fail "cliwords on a bearer token and an address, private then public, did not mask the token in both and the address in public alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The privacy check (P4): every generic pattern and a term is found by file and line and named, never printed; a
# noreply address, a version number and a term that is only part of a word are not hits.
t_privcheck() {
  # The hits are put together here, as AT is, so this file holds none itself.
  local c=$SRC/privacy/check.sh d=$T/$CASE out H=/home U=/Users day=20000101; mkdir -p "$d"
  ip() { local IFS=.; echo "$*"; }
  # Bug (#636): CI's privacy step failed on every run on test commits by t@example.com and the demo's /home/dev, which
  # are not private: an address at a domain reserved for examples (lines 16, 17) and the demo's neutral user dev
  # (lines 18, 19) are not hits; a real address and user are (2, 8), and so are look-alikes (20 to 22), each of
  # them a hit even beside an exception on its line.
  printf '%s\n' 'clean' "someone${AT}gmail.com" "x${AT}users.noreply.github.com" "$(ip 10 1 2 3)" "$(ip 172 20 0 1)" "$(ip 192 168 1 252)" 'v1.10.1.2.3' "$H/alice/x" "$U/user" \
    "r-$day-000000-p" "ghp_$(printf 'a%.0s' $(seq 36))" 'Zed said' 'zed' 'Zedd' 'Ann' \
    "user.email=t${AT}example.com" "x${AT}ci.example.org, y${AT}EXAMPLE.NET." "$H/dev/x and $U/dev." "-d $H/dev -s; sed 's|$H/dev|~|g'" \
    "t${AT}example.com and x${AT}example.com.mail.io" "x${AT}notexample.com" "$H/dev/x then $H/devops/x, $H/dev.bob and '$H/alice'" > "$d/f"
  printf 'case:Zed\n# a note\n\nann\nnowhere\n' > "$d/terms"
  out=$("$c" --terms "$d/terms" "$d/f"); [ $? = 1 ] || fail "hits did not exit 1"
  [ "$out" = "$(printf '%s\n' "$d/f:2: email" "$d/f:20: email" "$d/f:21: email" \
    "$d/f:8: home path" "$d/f:9: home path" "$d/f:22: home path" "$d/f:11: token" "$d/f:12: private term (terms file line 1)" \
    "$d/f:15: private term (terms file line 4)")" ] || fail "hits: $out"
  [ "$(echo clean | "$c")" = '' ] && echo clean | "$c" || fail "a clean text is a hit"
  # Bug (#1647): a ruling id (line 10 above) was a hit, so an issue text or a commit that cited a ruling was refused,
  # though the id is no key and resolves to nothing outside the git-ignored log. A file and an issue text (stdin)
  # that hold a ruling id and nothing else private pass.
  printf 'Per ruling r-%s-000000-p, keep it.\n' "$day" > "$d/rid"
  out=$("$c" --terms "$d/terms" "$d/rid") || fail "a file holding a ruling id ($(cat "$d/rid")) is a hit: $out"
  out=$(printf 'Cites r-%s-123456-xyz.\n' "$day" | "$c" --terms "$d/terms") || fail "an issue text holding a ruling id is a hit: $out"
  # Bug (#1648): a private address (lines 4 to 6 above) was a hit, so an issue text, a commit or a Board filing that
  # named one was refused or masked, though it shows only how a LAN is numbered. A text that holds private addresses
  # and nothing else private passes.
  out=$(printf 'Hosts %s, %s and %s.\n' "$(ip 10 1 2 3)" "$(ip 172 20 0 1)" "$(ip 192 168 1 252)" | "$c" --terms "$d/terms") \
    || fail "an issue text holding only private addresses is a hit: $out"
  printf 'a\0b\n%s\n' "$H/user/x" > "$d/nul"; [ "$("$c" "$d/nul")" = "$d/nul:2: home path" ] || fail "a file holding a NUL was not checked"
  # Bug (#131): the release was refused on a test's fake home <case>/home/.claude, read as a user's home. A folder after
  # /home/ or /Users/ that starts with a dot is no user's (1, 3); a user's path is still a hit, with a dot folder in it (2) or not (4).
  printf '%s\n' "$H/.claude" "$H/alice/.claude" "$U/.config" "$U/bob" > "$d/dot"
  [ "$("$c" "$d/dot")" = "$(printf '%s\n' "$d/dot:2: home path" "$d/dot:4: home path")" ] || fail "dot folders: $("$c" "$d/dot")"
  "$c" --terms "$d/none" "$d/f" >/dev/null 2>&1; [ $? = 2 ] || fail "an unreadable terms file is not exit 2"
  "$c" --terms "$d" "$d/f" >/dev/null 2>&1; [ $? = 2 ] || fail "a directory as the terms file is not exit 2"
  "$c" "$d" >/dev/null 2>&1; [ $? = 2 ] || fail "a directory to check is not exit 2"
  # Compressed bytes can look like emails or private terms. A home path still counts, and stdin has no media exemption.
  printf 'GIF89a\0x%s\n%s\nZed\n' "Q${AT}fs.gt" "$H/alice/x" > "$d/a.GIF"
  [ "$("$c" --terms "$d/terms" "$d/a.GIF")" = "$d/a.GIF:2: home path" ] \
    || fail "media: $("$c" --terms "$d/terms" "$d/a.GIF")"
  out=$("$c" --terms "$d/terms" - < "$d/a.GIF")
  grep -q '^-:3: private term' <<<"$out" || fail "stdin lost the private term: $out"
  printf '%s\n' "Q${AT}fs.gt" > "$d/a.txt"; [ "$("$c" "$d/a.txt")" = "$d/a.txt:1: email" ] || fail "an email in a text file was not a hit"
}

# Bug it catches: ghslug()/GHURLRE/GHSLUGJQ rejected configured GHES hosts (or accepted unconfigured ones via GH_HOST),
# and privhere() either blocked private pack-remote writes on the pack's configured GHES host or skipped the privacy check
# on a mismatched host, mismatched remote host, unknown repo, foreign URL, invalid tracker.host or non-GitHub tracker.
t_privghes() {
  local out got u
  privsetup none; echo PRIVATE > "$STUB/visibility"
  # Without tracker.host or GH_HOST, only github.com is accepted.
  out=$(env -u GH_HOST bash -c '. "$1" && jq -rcn --arg ghre "$GHURLRE" "$GHSLUGJQ $2"' _ "$SRC/lib/ghremote.sh" '["https://github.com/Org/Repo/", "https://ghe.example.com/Org/Repo"] | map([ghslug, ghurl])')
  [ "$out" = '[["Org/Repo","https://github.com/Org/Repo"],[null,null]]' ] || fail "GHURLRE/GHSLUGJQ with no GHES host: $out"
  # With GH_HOST set and no tracker.host, ghslug/ghurl and GHURLRE/GHSLUGJQ accept github.com and GH_HOST, rejecting others.
  out=$(GH_HOST=ghe.example.com bash -c '. "$1" && jq -rcn --arg ghre "$GHURLRE" "$GHSLUGJQ $2"' _ "$SRC/lib/ghremote.sh" '["https://github.com/Org/Repo", "https://GHE.Example.COM/Org/Repo/", "ssh://git@ghe.example.com/Org/Repo.git", "git@ghe.example.com:Org/Repo.git", "https://other.example.com/Org/Repo", "https://ghe.example.com.evil.com/Org/Repo"] | map([ghslug, ghurl])')
  [ "$out" = '[["Org/Repo","https://github.com/Org/Repo"],["Org/Repo","https://ghe.example.com/Org/Repo"],["Org/Repo","https://ghe.example.com/Org/Repo"],["Org/Repo","https://ghe.example.com/Org/Repo"],[null,null],[null,null]]' ] || fail "GHURLRE/GHSLUGJQ with GH_HOST=ghe.example.com: $out"
  # Configure GHES host on the pack and set origin to that host.
  tune '.tracker = {type: "github", host: "ghe.example.com"}'
  git -C "$R" remote set-url origin "git${AT}ghe.example.com:o/r.git" || fail "set origin"
  # ghslug/ghurlhost accept github.com and tracker.host; GH_HOST cannot add an unconfigured host.
  fx_in 'GH_HOST=evil.example.com ghslug "https://user@GHE.Example.COM/Org/Repo.git"; GH_HOST=evil.example.com ghurlhost "https://github.com/Org/Repo/"; GH_HOST=evil.example.com ghslug "https://evil.example.com/Org/Repo" || echo rejected'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'Org/Repo\ngithub.com\nrejected' ] || fail "ghslug with tracker.host and GH_HOST override (exit $RC): $(cat "$T/$CASE/run.out")"
  # Allowed private writes on the pack's configured GHES host.
  out=$( (unset GH_HOST; loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")") 2>&1) \
    || fail "GHES private write (unset GH_HOST) refused: $out"
  for u in ghe.example.com GHE.Example.COM; do
    out=$(GH_HOST=$u loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1) \
      || fail "GHES private write (GH_HOST=$u) refused: $out"
  done
  for u in '--repo o/r' '-R o/r' 'api repos/o/r/issues/7/comments' 'api repos/{owner}/{repo}/issues/7/comments' 'issue comment https://ghe.example.com/o/r/issues/7'; do
    # shellcheck disable=SC2086 # $u splits into gh arguments
    case $u in api*) out=$(loop gh-write $u -f body="$(cat "$T/$CASE/body")" 2>&1) ;;
      issue*) out=$(loop gh-write $u --body "$(cat "$T/$CASE/body")" 2>&1) ;;
      *) out=$(loop gh-write $u issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1) ;; esac
    [ $? = 0 ] || fail "GHES private write ($u) refused: $out"
  done
  out=$(GH_REPO=o/r loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1) || fail "GHES GH_REPO=o/r refused: $out"
  # Fail-closed: mismatched GH_HOST, --hostname, wrong repo, foreign URLs.
  for u in github.com other.example.com; do
    out=$(GH_HOST=$u loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1)
    [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "mismatched GH_HOST=$u went unchecked: $out"
  done
  for u in 'api --hostname ghe.example.com repos/{owner}/{repo}/issues/7/comments' 'api repos/o/public/issues/7/comments'; do
    # shellcheck disable=SC2086 # $u splits into gh arguments
    out=$(loop gh-write $u -f body="$(cat "$T/$CASE/body")" 2>&1)
    [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "GHES $u went unchecked: $out"
  done
  for u in '--repo o/public' 'issue comment https://github.com/o/r/issues/7' 'issue comment https://other.example.com/o/r/issues/7' 'issue comment https://ghe.example.com/o/public/issues/7'; do
    # shellcheck disable=SC2086 # $u splits into gh arguments
    case $u in issue*) out=$(loop gh-write $u --body "$(cat "$T/$CASE/body")" 2>&1) ;;
      *) out=$(loop gh-write $u issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1) ;; esac
    [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "GHES $u went unchecked: $out"
  done
  # Fail-closed: remote URL host disagrees with tracker.host, or unconfigured tracker.host with GH_HOST=ghe.example.com.
  git -C "$R" remote set-url origin "git${AT}github.com:o/r.git" || fail "set origin github.com"
  out=$(loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "mismatched remote github.com with tracker.host=ghe.example.com went unchecked: $out"
  git -C "$R" remote set-url origin "git${AT}ghe.example.com:o/r.git" || fail "set origin ghe"
  tune 'del(.tracker)'
  out=$(GH_HOST=ghe.example.com loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "unconfigured tracker.host with GH_HOST=ghe.example.com went unchecked: $out"
  # Fail-closed: invalid tracker.host and non-GitHub tracker.type.
  tune '.tracker = {type: "github", host: "bad/host"}'
  out=$(loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "invalid tracker.host went unchecked: $out"
  tune '.tracker = {type: "gitlab", host: "ghe.example.com"}'
  out=$(loop gh-write issue comment 7 --body "$(cat "$T/$CASE/body")" 2>&1)
  [ $? = 3 ] && grep -q 'home path' <<<"$out" || fail "non-GitHub tracker.type went unchecked: $out"
  # repeatown() compares host as well as slug so a GHES repo cannot match a github.com plugin repo.
  tune '.tracker = {type: "github", host: "ghe.example.com"}'
  got=$(fx_in 'manifestrepo() { echo "https://github.com/o/r"; }; repeatown && echo same || echo diff'; cat "$T/$CASE/run.out")
  [ "$got" = diff ] || fail "repeatown matched github.com plugin against GHES origin: $got"
}

# Bug (#1502): in a public repository with a terms file the host file names but cannot be read, cardsubject() (the body
# of a card with no GitHub issue, in its commit message) ran the check with no terms and returned the body with a
# private term in it. It now fails and prints nothing. (t_privterms holds the same for privmask().)
t_privsubjectterms() {
  privsetup; local issue; issue=$(jq -cn '{number: 0, title: "Fix the failures", body: "it said Zed here", labels: []}')
  fx_in "cardsubject c0-0 '$issue'"
  grep -q 'it said <private term>' "$T/$CASE/run.out" || fail "cardsubject c0-0 '$issue' with a readable terms file did not mask the term (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -n --arg t "$STUB/none" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  fx_in "cardsubject c0-0 '$issue'"
  [ "$RC" != 0 ] && ! grep -q 'it said Zed' "$T/$CASE/run.out" || fail "cardsubject c0-0 '$issue' with an unreadable terms file returned the body (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug (#1502): check.sh tested that the terms file was readable, then read it line by line; a file that passed the test
# but failed to read (here a socket, which is "readable" yet cannot be opened; a path that became a directory in between
# fails the same way) ended the term loop as the end of the file does, so the check exited 0 on a text holding a private
# term. It exits 2 now. The same run with a terms file that reads finds the term.
t_privtermsopen() {
  local c=$SRC/privacy/check.sh d=$T/$CASE out; mkdir -p "$d"
  printf 'ask Zed\n' > "$d/f"; echo 'case:Zed' > "$d/terms"
  out=$("$c" --terms "$d/terms" "$d/f"); [ $? = 1 ] || fail "check.sh with a readable terms file did not find the term: $out"
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$d/sock" || fail "no socket made"
  out=$("$c" --terms "$d/sock" "$d/f" 2>&1); [ $? = 2 ] || fail "check.sh --terms $d/sock (readable by test, not openable) did not exit 2: $out"
}

# P5: every GitHub write the engine and the Board make goes through gh_write (conveyor.sh gh-write): a gh write
# anywhere else in them is a fail. A gh api call is allowed only as a graphql read or a REST read.
t_ghwrite() {
  local f files=("$SRC"/*.sh "$SRC"/*.py "$SRC"/lib/*.sh "$SRC"/privacy/*.sh "$SRC"/jq/* "$SRC"/../.claude/scripts/dashboard*) out=''
  # gh or gh_run, then any options before the command (gh --repo o/r issue comment ..., gh_run --timeout 10 ...), then the command.
  local g='(gh|gh_run)([[:space:]]+-[^[:space:]]*([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+'
  local w="$g(issue|pr)[[:space:]]+(comment|edit|create|close|reopen|delete|transfer|lock|unlock|pin|unpin|merge|review)|$g(label|release|repo)[[:space:]]+(create|edit|delete|upload|clone)"
  w+='|pylib\.forge\.github[[:space:]]+exec' # gh_run's own runner, called past gh_run: the rules below cannot read its command
  # The lines of <file> the scan flags: a write, or a gh api call that is neither a graphql read (`-i` may come first)
  # nor a REST read, two gh api calls on one line, a method or a mutation. A REST read is the endpoint alone, then at
  # most a 2> redirect and the end of the line or of its $( ): a field or --input after it makes gh send a POST
  # (landingprs(), lib/push.sh, reads its pull requests so). An expansion in the endpoint must be in double quotes: an
  # unquoted one can split into field words that post, as conveyor/foreman/files.test.sh says. An unquoted endpoint has no
  # backslash: one at its end continues the line, and bash joins the next line's words (an expansion, a field) to it,
  # which the scan, a line at a time, does not see. A comment line calls nothing.
  local rest='api[[:space:]]+("repos/[^[:space:]"]*"|repos/[^[:space:]"$`\\]*)([[:space:]]+2>(&1|/dev/null))?[[:space:]]*(\)|$)'
  local rl='api[[:space:]]+(-i[[:space:]]+)?rate_limit([[:space:]]+2>(&1|/dev/null))?([[:space:]]+<[[:space:]]*/dev/null)?[[:space:]]*(\)|$)'
  # The read of the signed-in account's login (_pa_skeleton_login(), lib/projectcreate.sh), in this one form.
  local us='api[[:space:]]+user[[:space:]]+--hostname[[:space:]]+"\$1"[[:space:]]+--jq[[:space:]]+\.login[[:space:]]*(\)|$)'
  local cl='^[^:]*:[0-9]+:[[:space:]]*#' # a comment line, as grep -nH prints it: <file>:<line>: then #
  flagged() {
    grep -nHE "$w" "$1" | grep -vE "$cl" || :
    if grep -qE "${g}api" "$1"; then
      grep -nHE "${g}api" "$1" | grep -vE "$cl|${g}api[[:space:]]+(-i[[:space:]]+)?graphql|$g$rest|$g$rl|$g$us" || :
      grep -nHE "${g}api.*(-X|--method)|mutation|${g}api.*${g}api" "$1" | grep -vE "$cl" || :
    fi
  }
  for f in "${files[@]}"; do
    [ "$f" != "$SRC/conveyor.test.sh" ] || continue
    out+=$(flagged "$f")
  done
  [ -z "$out" ] || fail "a GitHub write outside gh_write: $out"
  # The examples go through the same scan (#1435: they were matched against `gh api` alone, which a graphql read matches
  # too, so a scan that flagged every gh api call passed). The REST calls flagged: one with a field (gh sends a POST),
  # one with --input, a REST read with a write after it on its line, and (review F1 of #2063) a REST endpoint with an
  # unquoted $ or backtick expansion, which word splitting can make into fields. The backtick one has no space in it, so
  # only the endpoint's backtick rule refuses it (bug: with a space, a scan that let backticks in still flagged it). And
  # an unquoted endpoint that a backslash continues onto a line with an expansion (bug: the scan read the first line as
  # a read). A graphql mutation is flagged too, and so are the login read with a field after it and a call of gh_run's
  # runner itself (bug: the scan passed it, whatever its command was). The reads not flagged: graphql, graphql with -i
  # (ghreset(), lib/ghlimit.sh), a REST endpoint alone (landingprs(), lib/push.sh), the login read (bug: the scan took
  # it for a write, and main was red) and a comment, also one that says
  # mutation (bug: the mutation rule read comment lines, so a comment in lib/push.sh about the mutation check failed it).
  mkdir -p "$T/$CASE"; f=$T/$CASE/example
  for x in 'gh --repo owner/repo issue comment 7 --body x' 'gh -R o/r pr edit 1' 'gh --repo o/r api repos/o/r/issues -f title=x' \
    'gh_run issue comment 7 --body x' 'gh_run --timeout 10 -R o/r pr edit 1' 'gh_run --timeout 10 api repos/o/r/issues -f title=x' \
    'gh api repos/o/r/issues --input body.json' 'out=$(gh api repos/o/r/pulls 2>&1) && gh api repos/o/r/issues -f title=x' \
    'gh api repos/o/r/x$X' 'gh api repos/o/r/x`y`' 'gh api "repos/o/r/x"$X' $'gh api repos/o/r/x\\\n$X' \
    'gh api -i rate_limit -f x=1' 'gh_run --timeout 60 api user --hostname "$1" --jq .login -f name=x' \
    'pymod_run project pylib.forge.github exec --host "$1" -- api user -f name=x' \
    "gh api graphql -f query='mutation { closeIssue(input: {issueId: \"x\"}) { clientMutationId } }'"; do
    printf '%s\n' "$x" > "$f"; [ -n "$(flagged "$f")" ] || fail "the guard misses: $x"
  done
  for x in "gh api graphql -f query='{ repository(owner: \"o\", name: \"r\") { issue(number: 7) { id } } }'" \
    "o=\$(gh api -i graphql -f query='{rateLimit{resetAt}}' 2>/dev/null < /dev/null) || :" \
    "o=\$(gh api -i rate_limit 2>/dev/null < /dev/null) || :" \
    'login=$(gh_run --timeout 60 api user --hostname "$1" --jq .login) || login=' \
    'out=$(gh api "repos/{owner}/{repo}/pulls?head={owner}:conveyor/landing&state=open" 2>&1) \' \
    'out=$(gh_run --timeout 10 api "repos/{owner}/{repo}/pulls?head={owner}:conveyor/landing&state=open" 2>&1) \' \
    '# the headers of one `gh api -i` call' '  # gh api reads the mutation check'"'"'s copy' '# True when gh issue edit failed'; do
    printf '%s\n' "$x" > "$f"; [ -z "$(flagged "$f")" ] || fail "the guard flags a read: $x"
  done
}

# Bug (#2591): a card's Done-when line quoted an address the privacy check flags; the landing pull request's text,
# made again from the card records at each push, then held it, gh_write posted nothing, and every push stopped at the
# pull request edit. The flagged line is left out of the posted text (prtext(), lib/push.sh); the record keeps it whole.
# D2: a body with no hit (an address at example.com, which the check passes over) is posted unchanged, line for line.
t_privprleft() {
  local sha body out want
  setup "[$(issue 1 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'; echo PUBLIC > "$STUB/visibility"
  la_land 1
  la_rec eval "l=\$(line c1 1 build ok '{\"doneWhen\":{\"items\":2,\"met\":2,\"failed\":[]},\"doneLines\":[\"D1 met: mail to x${AT}example.com\",\"D2 met: f1.txt holds 1\"]}') && locked append \"\$l\"" \
    || fail "card 1's clean build line could not be written"
  la_eng push c1 1 || fail "the first push failed: $(tail -n 2 "$ST/cards.jsonl")"
  want=$(printf '%s\n' 'Conveyor lands these cards on main through this pull request, in the order they landed. Merging it closes their issues.' '' \
    '## #1 T1' '' 'Closes #1' '- Card: `c1`' '- Done when: 2 of 2 met' "  - D1 met: mail to x${AT}example.com" '  - D2 met: f1.txt holds 1' \
    '- Fix rounds: 0' '- Tests: passed, 2 passed, 0 failed' '  - `t/a.test.sh`: one, two' '  - `t/c.test.sh`: three')
  body=$(jq -r .body "$STUB/pr.7")
  [ "$body" = "$want" ] || fail "the body with no hit was not posted unchanged: $body"
  # A hit in each kind of line the filter must read: a Done-when line and a failed item (built-in hits), and a test file
  # name with a term of the host's terms file. A filter that missed failed items, test file names or the terms file
  # leaves its hit in the body, or gh_write refuses the body and the edit fails.
  mkdir -p "$XDG_CONFIG_HOME/conveyor"; echo 'case:Zed' > "$STUB/terms"; jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  la_rec eval "l=\$(line c1 1 build ok '{\"doneWhen\":{\"items\":3,\"met\":2,\"failed\":[\"D3: mail to d${AT}github.com\"]},\"doneLines\":[\"D1 met: passes over a${AT}github.com\",\"D2 met: f1.txt holds 1\"]}') && locked append \"\$l\" \
    && l=\$(line c1 1 test pass '{\"ended\":\"nothing selected\",\"tests\":{\"passed\":0,\"failed\":0},\"selected\":{\"files\":0,\"filesOf\":12,\"cases\":null,\"casesOf\":null},\"times\":{\"t/Zed.test.sh\":1}}') && locked append \"\$l\"" \
    || fail "card 1's build and test lines could not be written"
  sha=$(jq -r 'select(.card == "c1" and .step == "landed") | .sha' "$ST/cards.jsonl")
  out=$(la_eng landpr "c1 1 $sha" 2>&1) || fail "the pull request edit failed with a flagged Done-when line, failed item and test file name: $out"
  grep -q '^pr edit 7 ' "$STUB/pr-calls" || fail "gh pr edit was not called: $(cat "$STUB/pr-calls")"
  want=$(printf '%s\n' 'Conveyor lands these cards on main through this pull request, in the order they landed. Merging it closes their issues.' '' \
    '## #1 T1' '' 'Closes #1' '- Card: `c1`' '- Done when: 2 of 3 met' '  - (left out: the privacy check flags this line)' '  - D2 met: f1.txt holds 1' \
    '  - (left out: the privacy check flags this line)' '- Fix rounds: 0' '- Tests: passed, 2 passed, 0 failed' \
    '  - (left out: the privacy check flags this line)' '  - `t/a.test.sh`: one, two' '  - `t/c.test.sh`: three')
  body=$(jq -r .body "$STUB/pr.7")
  [ "$body" = "$want" ] || fail "the body does not leave out the flagged Done-when line, failed item (d${AT}github.com) and test file (t/Zed.test.sh, terms file $STUB/terms) alone: $body"
  grep -qF "a${AT}github.com" "$ST/cards.jsonl" || fail "the card record lost its whole Done-when line"
}

# Bug (#2591): the filter of the landing pull request's text (prtext()) changed the title or the fixed line, or did
# not read a hit as gh_write does (an address written with a JSON escape for its at sign, which gh_write decodes in its copy for the check); a
# flagged card title must keep its issue number with "(no title)"; a private repository's text is posted whole.
t_privprtext() {
  local got want hit esc
  setup "[$(issue 1 2026-01-01)]"; echo PUBLIC > "$STUB/visibility"
  # The escape is made here, so this file holds no backslash escape of an address.
  esc=$(jq -rn '[92] | implode')u0040
  hit=$(printf '%s\n' "Conveyor: 1 card landed on main a${AT}github.com" 'Conveyor lands these cards on main.' '' "## #3 mail b${AT}github.com" \
    "  - D1 met: c${esc}github.com" '  - `t/a.test.sh`: one')
  [[ $hit != *"c${AT}"* ]] || fail "the escaped address holds a plain at sign: $hit"
  want=$(printf '%s\n' "Conveyor: 1 card landed on main a${AT}github.com" 'Conveyor lands these cards on main.' '' '## #3 (no title)' \
    '  - (left out: the privacy check flags this line)' '  - `t/a.test.sh`: one')
  got=$(la_eng prtext "$hit" 2>&1) && [ "$got" = "$want" ] || fail "the flagged lines were not left out as asked: $got"
  echo PRIVATE > "$STUB/visibility"; rm -f "$ST/privacy-visibility.json" # the public read above is kept for an hour
  got=$(la_eng prtext "$hit" 2>&1) && [ "$got" = "$hit" ] || fail "a private repository's text was changed: $got"
}

# Bug it catches: the privacy check ran on the pack's privacy.mode, a value set by hand that no one compared with
# GitHub, so a private repository's text was held or masked and a public one's could be posted. privmode() prints the
# repository's visibility on GitHub, kept in privacy-visibility.json for an hour: a kept row is used with no gh call,
# one of another repository is not used, an older one is read again; when gh fails, a kept row of any age is used, and
# with none (or a kept file that does not read) it prints public and logs one line that says why.
t_privmode() {
  local f r now old got
  setup '[]'; f=$ST/privacy-visibility.json
  now=$(jq -nr 'now | floor | todate'); old=$(jq -nr 'now - 3700 | floor | todate')
  # The pack remote's URL as setup writes it in main's git config, from the fixture and not from privrepo(), so a
  # privrepo() that ignores the remote fails here (bug: the expected repository came from the code under test).
  r=$T/$CASE/origin; got=$(la_eng privrepo) && [ "$got" = "$r" ] || fail "privrepo named '$got', not the pack remote's $r"
  pm() { rm -f "$STUB/visibility-asked"; got=$(la_eng privmode 2>"$T/$CASE/err") || fail "privmode failed: $got $(cat "$T/$CASE/err")"; }
  row() { jq -cn --arg r "$1" --arg v "$2" --arg a "$3" '{repo: $r, visibility: $v, at: $a}' > "$f"; }
  # A kept row of this repository, under an hour old: used, and GitHub (which says the other) is not asked.
  row "$r" private "$now"; echo PUBLIC > "$STUB/visibility"; pm
  [ "$got" = private ] && [ ! -e "$STUB/visibility-asked" ] || fail "a kept private row gave '$got', or gh was asked: $(cat "$STUB/visibility-asked" 2>/dev/null)"
  row "$r" public "$now"; echo PRIVATE > "$STUB/visibility"; pm
  [ "$got" = public ] && [ ! -e "$STUB/visibility-asked" ] || fail "a kept public row gave '$got', or gh was asked"
  # No kept row and gh fails: public, with one line that says the visibility could not be read; nothing is kept.
  rm -f "$f"; touch "$STUB/visibility-fail"; pm
  [ "$got" = public ] && [ "$(grep -c 'visibility on GitHub could not be read' "$T/$CASE/err")" = 1 ] && [ ! -e "$f" ] \
    || fail "no kept row and a failing gh gave '$got', or not one log line, or a row was kept: $(cat "$T/$CASE/err")"
  # A kept file that is not one {repo, visibility, at} object counts as no row, and the line names the file.
  echo '[' > "$f"; pm
  [ "$got" = public ] && grep -qF "$f is not one" "$T/$CASE/err" || fail "a kept file that does not read gave '$got': $(cat "$T/$CASE/err")"
  # An hour old and gh fails: the kept row is still used, whatever its age.
  row "$r" private "$old"; pm
  [ "$got" = private ] && [ -s "$STUB/visibility-asked" ] || fail "an old kept row with gh failing gave '$got', or gh was not asked"
  # An hour old and gh answers: GitHub's answer, kept with this repository and the time it was read.
  rm -f "$STUB/visibility-fail"; echo PUBLIC > "$STUB/visibility"; pm
  [ "$got" = public ] && [ "$(cat "$STUB/visibility-asked")" = "$r" ] && jq -e --arg r "$r" --arg o "$old" '.repo == $r and .visibility == "public" and .at > $o' "$f" >/dev/null \
    || fail "an old kept row was not read again from GitHub and kept: '$got' $(cat "$f")"
  # A fresh row of another repository is not used; INTERNAL is private.
  row other/repo public "$now"; echo INTERNAL > "$STUB/visibility"; pm
  [ "$got" = private ] && [ -s "$STUB/visibility-asked" ] && jq -e --arg r "$r" '.repo == $r and .visibility == "private"' "$f" >/dev/null \
    || fail "another repository's row was used, or INTERNAL did not give private: '$got' $(cat "$f")"
  # An answer that is no visibility GitHub gives counts as a failed read: the kept row stays in use.
  echo SECRET > "$STUB/visibility"; row "$r" public "$old"; pm
  [ "$got" = public ] && jq -e '.visibility == "public"' "$f" >/dev/null || fail "an unknown visibility was taken: '$got' $(cat "$f")"
  unset -f pm row
}

# Bug it catches (#2814 follow-up): release's read before its push took a kept private row, new or (when gh failed)
# old, so a repository that turned public during the suite had unchecked notes pushed. privmode fresh asks gh with a
# new private row kept, and prints public when gh fails, the row kept as it was.
t_privmodefresh() {
  local f r now got
  setup '[]'; f=$ST/privacy-visibility.json; now=$(jq -nr 'now | floor | todate')
  # The pack remote's URL as setup writes it in main's git config, from the fixture and not from privrepo(), so a
  # privrepo() that ignores the remote fails here (bug: the expected repository came from the code under test).
  r=$T/$CASE/origin; got=$(la_eng privrepo) && [ "$got" = "$r" ] || fail "privrepo named '$got', not the pack remote's $r"
  jq -cn --arg r "$r" --arg a "$now" '{repo: $r, visibility: "private", at: $a}' > "$f" && echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  got=$(la_eng privmode fresh 2>"$T/$CASE/err") && [ "$got" = public ] && [ "$(cat "$STUB/visibility-asked")" = "$r" ] \
    || fail "privmode fresh with a new private row kept gave '$got', or gh was not asked: $(cat "$T/$CASE/err")"
  jq -cn --arg r "$r" --arg a "$now" '{repo: $r, visibility: "private", at: $a}' > "$f" && touch "$STUB/visibility-fail" && rm -f "$STUB/visibility-asked" || fail "the fixture could not be made"
  got=$(la_eng privmode fresh 2>"$T/$CASE/err") && [ "$got" = public ] && [ -s "$STUB/visibility-asked" ] && jq -e '.visibility == "private"' "$f" > /dev/null \
    && grep -qF 'a kept one is not used here' "$T/$CASE/err" || fail "privmode fresh with gh failing gave '$got' from a kept private row, or did not say why: $(cat "$T/$CASE/err")"
}

# Bug it catches: issueform()'s line of a fenced heading that hides a Done-when bullet (ISSUEFORM_FENCED) gave jq the
# whole body as an argument (--arg b), which another account on the host reads in the process list, though nothing was
# filed. A jq on PATH ahead of the real one keeps each call's arguments; the refused body's token is in none of them.
t_privformargs() {
  setup '[]'; local out j; j=$(type -P jq) && [ -n "$j" ] || fail "no jq file on PATH"
  mkdir -p "$T/$CASE/bin" && printf '%s\n' '## Cause' 'tok-a1b2c3 is private.' '' '## Done when' '~~~' '## Example' '~~~' '- x' > "$T/$CASE/body" \
    && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$T/$CASE/args" "$j" > "$T/$CASE/bin/jq" && chmod +x "$T/$CASE/bin/jq" \
    || fail "the jq that keeps its arguments was not made"
  out=$(PATH=$T/$CASE/bin:$PATH loop gh-write issue create --title t --body-file "$T/$CASE/body" 2>&1)
  grep -qF 'line 6 of this issue' <<<"$out" && [ -s "$T/$CASE/args" ] && ! grep -qF tok-a1b2c3 "$T/$CASE/args" \
    || fail "gh-write's refusal of a fenced heading in the Done-when section did not name line 6, or gave jq the body as an argument: $out; $(grep -F tok-a1b2c3 "$T/$CASE/args" | cut -c1-200)"
}
