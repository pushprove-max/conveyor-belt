#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the form of an issue the engine files (issueform(), lib/issueform.sh). gh_write() (lib/issues.sh)
# refuses an `issue create` whose body has no "## Done when" section with a bullet, and each engine template files a
# body with one. An issue with no such section has no Done-when items, so its card's reply is checked for nothing.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$SRC/lib/issueform.sh" || exit 1

# The helpers are named if*: every case file is sourced into one shell, so a name another file uses would replace its.
ifbody() { sed -n "${1}p" "$STUB/filed" 2>/dev/null | jq -r .body; } # <n>: the body of the nth issue filed
ifsect() { awk '/^## Done when[ \t]*$/ { s = 1; next } /^#/ { s = 0 } s' <<<"$1"; } # <body>: the lines of its Done-when section
# <what filed it> <bullet> [<n>]: the nth issue filed (the first by default) has a body issueform passes, with the
# bullet as a line of its Done-when section (a bullet above the heading is no item of it).
ifform() {
  local b; b=$(ifbody "${3:-1}")
  [ -n "$b" ] && issueform "$b" > /dev/null && grep -qxF -- "$2" <<<"$(ifsect "$b")" \
    || fail "$1 filed no body that issueform passes with the line '$2' in its Done-when section (exit ${RC:-}): $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/run.out" 2>&1)"
}
# Bug caught: gh_write filed an issue with no "## Done when" section, so no card of it checked a reply. The refusal
# comes before the privacy check: the body refused holds a home path, which a public repository's privacy check refuses
# (exit 3) and keeps the text of; neither happens here.
t_issueformgate() {
  local H=/home; export XDG_CONFIG_HOME=$T/$CASE/config # the home path is put together here, so this file holds none itself; no host file
  local no="Fix $H/user/notes.txt."$'\n\nDone when: it works.' ok=$'Fix it.\n\n## Done when\n- x' bare=$'Fix it.\n\n## Done when\n\n## Notes\n- x'
  local fenced=$'Fix it.\n\n- ~~~\n  ## Done when\n  - x\n  ~~~' # a section quoted in a list item's fenced block is none
  setup '[]'; echo PUBLIC > "$STUB/visibility"
  fx_in "gh_write issue create --title t --body $(printf %q "$no")"
  [ "$RC" = 1 ] && grep -qxF "$ISSUEFORM_WHY" "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] && [ -z "$(ls "$ST/privacy" 2>/dev/null)" ] \
    || fail "gh_write issue create --body '$no' was not refused with ISSUEFORM_WHY before the privacy check (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1) $(ls "$ST/privacy" 2>&1)"
  fx_in "printf %s $(printf %q "$no") | gh_write issue create --title t --body-file -"
  [ "$RC" = 1 ] && grep -qxF "$ISSUEFORM_WHY" "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] \
    || fail "gh_write issue create --body-file - of '$no' was not refused with ISSUEFORM_WHY (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
  fx_in "gh_write issue create --title t -b $(printf %q "$bare")"
  [ "$RC" = 1 ] && grep -qxF "$ISSUEFORM_WHY" "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] \
    || fail "gh_write issue create -b '$bare' (a heading with no bullet before the next) was not refused (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
  fx_in "gh_write issue create --title t --body $(printf %q "$fenced")"
  [ "$RC" = 1 ] && grep -qxF "$ISSUEFORM_WHY" "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] \
    || fail "gh_write issue create --body '$fenced' (the section only in a list item's fenced block) was not refused (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
  fx_in "gh_write issue create --title t --body $(printf %q "$ok")"
  [ "$RC" = 0 ] && [ "$(ifbody 1)" = "$ok" ] \
    || fail "gh_write issue create --body '$ok' did not reach the gh stub (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
}
# Bug caught: issueform passed a section that the Done-when check of a card's reply (DONEWHEN, lib/donewhen.sh) reads
# no item of: an indented heading (DONEWHEN reads one at the start of a line), or a second section after the first
# (DONEWHEN reads the first alone, so the items of the second are never checked).
t_issueformshapes() {
  local b out
  # Bug caught (tab after a list marker): unfenced() took a list marker only with a space after it, so `-\t~~~` (and
  # `2.\t~~~`) was read as more text of the item above. The fence under it, indented less than the tabbed item's text,
  # was then read as in that item and closed at the heading, so the quoted section in it passed. It ends the tabbed
  # item and is a fence outside the list, as GitHub shows it. The Foreman's filing hook reads through it too.
  for b in $'Fix it.\n\n  ## Done when\n- x' $'- a\n-\t~~~\n  ```\n## Done when\n- x\n```' $'1. a\n2.\t~~~\n   ```\n## Done when\n- x\n```'; do
    ! out=$(issueform "$b") && [ "$out" = "$ISSUEFORM_WHY" ] || fail "issueform passed the body '$b': $out"
  done
  # Bug caught (one heading): the gate compared DONEWHEN's read of the section with the unfenced one only for a body
  # with two Done-when headings. A fenced "## Example" (or a "# comment" in a shell block) between the one heading and
  # its bullet ends DONEWHEN's section, so the reply check reads no item, or not the bullet after it; a fenced bullet
  # at the section's indent is read as an item. Each body is refused.
  for b in $'## Done when\n```text\n## Example\n```\n- x' $'## Done when\n- x\n```bash\n# run it\n```\n- y' \
    $'## Done when\n- x\n```\n- sample\n```'; do
    ! out=$(issueform "$b") && [ "$out" = "$ISSUEFORM_WHY" ] || fail "issueform passed the body '$b': $out"
  done
  # Bug caught: a body with two Done-when headings was told to add a section, which still fails, and not which line to
  # fix. The refusal names the line of each heading, a fenced one too, and says to take out the extra headings.
  # Bug caught (in the section): a fenced heading between the real heading and its bullet passed, but DONEWHEN ends the
  # section at it and reads no item, or only the bullets before it. Bug caught (CRLF): unfenced() did not close a fence
  # with CR after it, so it hid the second real section and the body passed.
  for b in $'Fix it.\n\n## Done when\n- x\n\n## Done when\n- y|3, 6' $'```\n## Done when\n- an example\n```\n\n## Done when\n- x\n# done when|2, 6, 8' \
    $'## Done when\n```\n## Done when\n```\n- x|1, 3' $'## Done when\n- x\n```\n## Done when\n```\n- y|1, 4' $'## Done when\r\n- x\r\n~~~\r\nexample\r\n~~~\r\n## Done when\r\n- y\r\n|1, 6'; do
    ! out=$(issueform "${b%|*}") && [ "$out" = "${ISSUEFORM_TWICE//<lines>/${b##*|}}" ] \
      && [[ $out == *"at lines ${b##*|} of its body"* && $out == *'take out each other "Done when" heading'* ]] \
      && [[ $out != *'Add the section'* ]] \
      || fail "issueform of the body '${b%|*}' did not refuse it naming the lines ${b##*|} and telling to take out the extra headings: $out"
  done
  # Bug caught: a fenced example of the heading after the real section was counted as a second section, so a valid
  # body was refused, with a "## Notes" heading between them or right after the last bullet. DONEWHEN reads the first
  # heading, the real one here, and each of its bullets, so the body passes.
  for b in $'## Done when\n- x\n```\n## Done when\n- an example\n```' $'## Done when\n- x\n\n## Notes\n\n```\n## Done when\n- an example\n```' $'## Done when\r\n- x\r\n# Notes\r\n~~~\r\n# done when\r\n~~~\r\n```\r\n## Done when'; do
    out=$(issueform "$b") || fail "issueform refused the body '$b' (its only other Done-when heading is fenced, after the real one): $out"
  done
  # Bug caught: the gate compared every bullet of the section, at any indent, so a fenced sample bullet indented more
  # than the real one (in the same fence as the repeated heading, or in an earlier one with "## Notes" between) made
  # the reads differ and a valid body was refused. DONEWHEN keeps only the least-indented bullets, "- x" both ways.
  for b in $'## Done when\n- x\n```\n  - sample\n## Done when\n```' $'## Done when\n- x\n```\n  - sample\n```\n## Notes\n```\n## Done when\n```'; do
    out=$(issueform "$b") || fail "issueform refused the body '$b' (a fenced bullet indented more than the real one): $out"
  done
  b=$'## Done when\n- x\n```bash\necho hi\n```\n- y' # a fenced block with no heading or bullet in the section passes
  out=$(issueform "$b") || fail "issueform refused the body '$b' (a fenced block in its one section that DONEWHEN reads through): $out"
  b=$'```\r\nx\r\n```\r\n## Done when\r\n- x' # Bug caught: unfenced() did not close a CRLF fence, so it hid the section after it
  out=$(issueform "$b") || fail "issueform refused the body '$b' (a CRLF fence before its section): $out"
  b=$'Fix it.\r\n\r\n## DONE WHEN\r\n  - x\r\n' # any case, CRLF and an indented bullet pass, as DONEWHEN reads them
  out=$(issueform "$b") || fail "issueform refused the body '$b': $out"
  b=$'-\tA list item with a tab after its marker.\n\n## Done when\n-\tx' # a tab after a marker hides no section of its own
  out=$(issueform "$b") || fail "issueform refused the body '$b': $out"
}

# Bug caught: the gate read the section with an awk copy of DONEWHEN's rule whose whitespace was a space or a tab alone,
# while DONEWHEN's jq reads a no-break space (U+00A0) as whitespace too. A fenced "-<no-break space>example" at the
# section's indent passed the gate, and DONEWHEN read it as a second item; a fenced "##<no-break space>Example" before
# the bullet passed, and DONEWHEN ended the section there and read no item. Each body is refused.
t_issueformnbsp() {
  local b out n
  for b in $'## Done when\n- x\n~~~\n - sample\n- example\n## Done when\n~~~|["x","example"]' $'## Done when\n~~~\n## Example\n~~~\n- x|[]'; do
    n=$(jq -Rsc "$DWSECT"'dwbullets(.)' <<<"${b%|*}")
    [ "$n" = "${b##*|}" ] || fail "DWSECT read the items $n of the body '${b%|*}', not ${b##*|}: the case no longer shows the bug"
    ! out=$(issueform "${b%|*}") && { [ "$out" = "$ISSUEFORM_WHY" ] || [ "$out" = "${ISSUEFORM_TWICE//<lines>/1, 6}" ]; } || fail "issueform passed the body '${b%|*}', of which DONEWHEN reads the items $n: $out"
  done
}

# Bug caught: the gate counted the Done-when headings with an awk rule whose whitespace was a space or a tab alone,
# while DONEWHEN's jq (DWSECT) reads a no-break space (U+00A0) as whitespace too. A second unfenced heading with a
# no-break space after "Done when", or after its "##", passed as one heading, and DONEWHEN read only the first
# section's item x, never y. Each body is refused, naming both heading lines.
t_issueformnbsphead() {
  local b out n s=$' '
  for b in $'## Done when\n- x\n## Done when'"$s"$'\n- y' $'## Done when\n- x\n##'"$s"$'Done when\n- y'; do
    n=$(jq -Rsc "$DWSECT"'[dwheads(.), dwbullets(.)]' <<<"$b")
    [ "$n" = '[[1,3],["x"]]' ] || fail "DWSECT read the headings and items $n of the body '$b', not [[1,3],[\"x\"]]: the case no longer shows the bug"
    ! out=$(issueform "$b") && [ "$out" = "${ISSUEFORM_TWICE//<lines>/1, 3}" ] || fail "issueform did not refuse the body '$b' naming its headings at lines 1, 3: $out"
  done
}

# Each engine template files a body issueform passes, with the bullet the issue's design names for it. Each case files
# through the template's own function, as the loop calls it: a template with no section is refused by gh_write.
t_issueformflaky() {
  setup '[]';fx_in 'for s in a b c; do flaky "$s" "[{\"case\": \"one\"}]" || exit 1; done'
  ifform "flaky of the case one from three sources" '- The case fails no more for the cause found, and a case forces that cause.'
}
t_issueformflakypush() {
  setup '[]';fx_in 'flakypush 0123456789abcdef "lib/tests/x.test.sh failed" lib/tests/x.test.sh'
  ifform "flakypush of lib/tests/x.test.sh" '- The case fails no more for the cause found, and a case forces that cause.'
}
t_issueformfollowup() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P2] lib/a.sh:1 the word is wrong' 'VERDICT: NO-GO' > "$STUB/r.review"
  jq -cn '{number: 7, title: "t", body: "b", labels: [], milestone: null}' > "$STUB/parent.json"
  fx_in 'followups c1-7 "$(cat "$STUB/parent.json")" "$STUB/r.review"'
  ifform "followups of '[P2] lib/a.sh:1 ...'" "- The finding's proof input no longer shows the problem, and a test runs that input."
}
# Bug caught: each finding of a follow-up of several had a section of its own, and the Done-when check of a card's
# reply reads the first alone: a cleanup finding's item stood for them all, and the bug finding after it asked no test.
t_issueformfugroup() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P3][cleanup] lib/a.sh:1 a dead line' '[P2] lib/a.sh:2 the word is wrong' 'VERDICT: NO-GO' > "$STUB/r.review"
  jq -cn '{number: 7, title: "t", body: "b", labels: [], milestone: null}' > "$STUB/parent.json"
  fx_in 'followups c1-7 "$(cat "$STUB/parent.json")" "$STUB/r.review"'
  [ "$(grep -c '' "$STUB/filed" 2>/dev/null)" = 1 ] || fail "the two findings were not filed as one follow-up: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/run.out" 2>&1)"
  ifform "followups of a cleanup finding, then a bug" '- F1: The finding no longer holds, and the code does what it did before.'
  ifform "followups of a cleanup finding, then a bug" "- F2: The finding's proof input no longer shows the problem, and a test runs that input."
}
# A [cleanup] finding, as followups() reads the mark, asks for no test (bug: its item asked for a test of a fault).
t_issueformdeclined() {
  setup '[]';loop declined add c1-7 7 judge 'no proof' '[P2] lib/a.sh:1 a nit' > /dev/null && loop declined add c1-7 7 judge 'no proof' '[P3][cleanup] lib/a.sh:2 a dead line' > /dev/null \
    || fail "the findings were not declined"
  local id; for id in $(jq -r .id "$ST/declined.jsonl"); do loop declined build "$id" >> "$T/$CASE/run.out" 2>&1; done
  ifform "declined build of '[P2] lib/a.sh:1 a nit'" "- The finding's proof input no longer shows the problem, and a test runs that input."
  ifform "declined build of '[P3][cleanup] lib/a.sh:2 a dead line'" '- The finding no longer holds, and the code does what it did before.' 2
}
# The whole test on main (maintest(), lib/followups.sh), through the loop's main-test, as the loop runs it.
t_issueformmaintest() {
  export XDG_CONFIG_HOME=$T/$CASE/config # the host file it changes is the case's own
  setup '[]';tune '.test.main = ". \"$STUB/main-cmd\""'; echo 'echo "FAIL [one]: no word"; exit 1' > "$STUB/main-cmd"
  CONVEYOR_NOW=1800000000 loop main-test > "$T/$CASE/run.out" 2>&1
  ifform "main-test whose whole test failed in case one" '- The cases named above pass on main, and a test covers their cause.'
}
# The full test suite's fix card (fullfix(), lib/fulltest.sh), given one confirmed case as fulljudge() gives it: a
# Done-when line for the case.
t_issueformfulltest() {
  setup '[]'
  fx_in 'jq -cn '\''{case: "old.test: old", line: "FAIL [old]: expected 1, got 2", runs: ["failed", "failed", "failed"], cause: "c"}'\'' > "$STUB/fix" && fullfix 0123456789abcdef "$STUB/fix"'
  ifform "fullfix of the confirmed case old.test: old" '- old.test: old passes on main, and a test covers its cause.'
}
t_issueformhealsbatch() {
  setup '[]'
  jq -cn '{id: "h00000000a1", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "r", area: null, finding: "[P2] a slow poll", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
  loop heals batch - > "$T/$CASE/run.out" 2>&1
  ifform "heals batch - of one entry" '- The fault each self-heals finding above names cannot come back, and a test shows it.'
}
# Bug: a batch of cleanup entries alone got a Done-when item that asked for a test of a fault, which a cleanup has none of.
t_issueformhealscleanup() {
  setup '[]'
  jq -cn '{id: "h00000000c1", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "r", area: null, finding: "[P3] lib/a.sh:1 a dead line", why: "no effect", effect: "cleanup", from: "review"}' >> "$ST/selfheals.jsonl"
  loop heals batch - > "$T/$CASE/run.out" 2>&1
  ifform "heals batch - of one cleanup entry" '- Each finding above that still holds is fixed, and the code does what it did before.'
}
# A cleanup entry moved up to harm has no type label, as no test can fail for it (t_healsharm): bug: its item asked for one.
t_issueformhealsharm() {
  setup '[]'
  jq -cn '{id: "h00000000b1", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, area: null, finding: "[P2] lib/a.sh:1 a late line", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
  jq -cn '{id: "h00000000b2", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, area: null, finding: "[P3] lib/a.sh:2 a dead line", why: "no effect", effect: "cleanup", from: "review"}' >> "$ST/selfheals.jsonl"
  loop heals harm h00000000b1 h00000000b2 > "$T/$CASE/run.out" 2>&1
  ifform "heals harm h00000000b1" '- The fault this self-heal mended cannot come back, and a test shows it.'
  ifform "heals harm h00000000b2 (cleanup)" '- The finding no longer holds, and the code does what it did before.' 2
}
# The survey keeps its own two bullets: the design's bullet for it names a test file, and a survey names none.
t_issueformsurvey() {
  setup '[]';fx_in 'surveyfile "Test-speed survey, first" "$(surveybody 3 first)"'
  ifform "surveyfile of surveybody 3 first" "- The survey report lists each test file's clock and CPU seconds, measured alone by this card, with each shared helper the measurements point to named for the Foreman."
  ifform "surveyfile of surveybody 3 first" '- The slowest lists and .conveyor/test-times.json are rewritten from the same times.'
}
t_issueformtestrule() {
  setup '[]';fx_in 'testrulefile "{\"rule\": \"failed\", \"measure\": \"failed\", \"file\": \"lib/tests/x.test.sh\", \"values\": {\"count\": 3, \"days\": 7}, \"limit\": 2, \"cards\": []}"'
  ifform "testrulefile of a match of lib/tests/x.test.sh" '- The test file named above meets its rule, and its cases pass.'
}
# Bug caught (#2803): gh_write filed an issue about Conveyor itself (its body names conveyor/lib/push.sh, a tracked file
# of the plugin that the project's checkout lacks) in the project's own repository, where a card of the project builds
# it in the wrong code. Each shape of the write's repository gh_write reads is refused: none (the checkout's own), -R
# <x> and --repo=<x>. The same body filed in the plugin's own repository (plugin.json's), and one that names only a
# .conveyor/ file (the project's own pack) and a file the checkout has too, are filed as before.
t_pluginissuegate() {
  local u own a about=$'Fix the push at `conveyor/lib/push.sh:917`.\n\n## Done when\n- x' mine=$'Fix `.conveyor/test-full.sh` and `hooks/hooks.json`.\n\n## Done when\n- x'
  u=$(jq -r '.repository | if type == "object" then .url else . end' "$SRC/../.claude-plugin/plugin.json"); own=${u#https://github.com/}
  setup '[]'; mkdir -p "$R/hooks" && : > "$R/hooks/hooks.json" || fail "the checkout's hooks/hooks.json"
  for a in '' '-R example/beta' '--repo=example/beta'; do
    fx_in "gh_write issue create --title t $a --body $(printf %q "$about")"
    [ "$RC" = 1 ] && grep -qF 'not filed: the issue names conveyor/lib/push.sh, a file of the Conveyor plugin' "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] \
      || fail "gh_write issue create $a --body '$about' was not refused with the path named (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
  done
  fx_in "gh_write issue create --title t --body $(printf %q "$mine")"
  [ "$RC" = 0 ] && [ "$(ifbody 1)" = "$mine" ] \
    || fail "gh_write issue create --body '$mine' (only the project's own files) did not reach the gh stub (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
  fx_in "gh_write issue create -R $own --title t --body $(printf %q "$about")"
  [ "$RC" = 0 ] && [ "$(ifbody 2)" = "$about" ] \
    || fail "gh_write issue create -R $own (the plugin's own repository) --body '$about' did not reach the gh stub (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
}
# Bug caught (#2803): a card runs the Python of its own copy of the engine (cardload(), lib/install.sh: no .git, no
# plugin.json), and the check read the plugin's files and repository from that copy, so gh_write refused every issue,
# in the plugin's own repository too, as a check that could not be made. The copy here is such a copy of pylib.
t_pluginissuecopy() {
  local u own c about=$'Fix the push at `conveyor/lib/push.sh:917`.\n\n## Done when\n- x'
  u=$(jq -r '.repository | if type == "object" then .url else . end' "$SRC/../.claude-plugin/plugin.json"); own=${u#https://github.com/}
  setup '[]'; c=$T/$CASE/copy/conveyor; mkdir -p "$c" && cp -R "$SRC/pylib" "$c/" || fail "the copy of pylib"
  fx_in "FENCES_PY=$c/pylib/fences.py; gh_write issue create --title t --body $(printf %q "$about")"
  [ "$RC" = 1 ] && grep -qF 'not filed: the issue names conveyor/lib/push.sh, a file of the Conveyor plugin' "$T/$CASE/run.out" && [ ! -e "$STUB/filed" ] \
    || fail "gh_write issue create --body '$about' run from a copy of the engine was not refused with the path named (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in "FENCES_PY=$c/pylib/fences.py; gh_write issue create -R $own --title t --body $(printf %q "$about")"
  [ "$RC" = 0 ] && [ "$(ifbody 1)" = "$about" ] \
    || fail "gh_write issue create -R $own (the plugin's own repository) run from a copy of the engine did not reach the gh stub (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug caught (#2803): the Foreman's model check (pluginjudge(), which `conveyor.sh plugin-issue --judge` runs) did not
# give the judge's seat the issue's text, or passed on a failed call as an answer: the Foreman's hook reads its output
# as the verdict. A call that fails prints why and fails.
t_pluginjudge() {
  setup '[]'
  fx_in "askmodel() { [ \"\$ASKSEAT\" = judge ] && [ \"\$2\" = \"\$PLUGINJUDGE_TIMEOUT\" ] && grep -q 'Fix the lane script' <<<\"\$5\" && printf 'conveyor: it names the lane command\n' > \"\$1/answer\"; }; pluginjudge <<<'Fix the lane script'; echo \"exit \$?\""
  [ "$(cat "$T/$CASE/run.out")" = $'conveyor: it names the lane command\nexit 0' ] \
    || fail "pluginjudge did not print the judge's answer to the issue's text: $(cat "$T/$CASE/run.out")"
  fx_in "askmodel() { return 124; }; pluginjudge <<<'Fix it'; echo \"exit \$?\""
  [ "$(cat "$T/$CASE/run.out")" = $'the judge call failed (exit 124; 124 is the 30s limit)\nexit 1' ] \
    || fail "pluginjudge did not fail, saying why, on a call that timed out: $(cat "$T/$CASE/run.out")"
}
