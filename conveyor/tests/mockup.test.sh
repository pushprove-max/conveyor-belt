#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: an issue's approved mockup, stored as a file in the state folder by `conveyor.sh mockup <issue>
# <file>` (commands/mockup.sh) and by the Foreman's `foreman.sh ask <project> mockup <issue> <file>` (issue 2035), so
# a card on the build machine can read it with no claude.ai login.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh" # afterrun(): cardfix() on the after_nogo checkpoint

# The brief line that asks a build or fix for pictures of its mockup and page (issue 2918; its last sentence, on the
# Needs you list shots closes, issue 2962), in the owner's words, so a
# change to its text fails the cases. Its command word is joined here: .conveyor/no-browser-tests.sh refuses a test
# file that names the command and its subcommand together, as a test that runs it would.
SHOTSW=shots
SHOTSL="If your change touches an HTML page, run conveyor.sh $SHOTSW <mockup> <page> once it is done, read the pictures, and name each difference in spacing, colour and wrapping in your reply under \"Look:\". Fix each one that the issue does not explain. For a change with no page (a terminal view, an engine change), skip it. The page's pictures are taken with the Needs you list closed; add \`?dock=open\` to the page to picture the list."

# mkhtml <file> <bytes> [<first line>]: an HTML file of that many bytes, its first line given or `<!doctype html>`.
mkhtml() {
  { printf '%s\n' "${3:-<!doctype html>}"; head -c "$2" /dev/zero | tr '\0' 'a'; } | head -c "$2" > "$1" || fail "the file $1 could not be made"
}
# Bug caught: no command kept a mockup on the build machine, so a card could not read one; a second store of the same
# issue left the first file. A file with blank lines before its `<` is an HTML document and is stored. A relative path
# is of the folder the command was called from, not of the main checkout conveyor.sh moves to.
t_mockupstore() {
  local out m=$T/$CASE/m.html n=$T/$CASE/n.html
  setup '[]'
  mkhtml "$m" 1024; mkhtml "$n" 2000 $'\n  \t<html>'
  out=$(cd "$T/$CASE" && loop mockup 7 m.html 2>&1) || fail "mockup 7 m.html, a 1 KB HTML file called by a relative path from $T/$CASE, was refused: $out"
  cmp -s "$m" "$ST/mockups/7.html" || fail "mockup 7 $m did not store the same bytes in $ST/mockups/7.html: $out"
  out=$(cd "$R" && loop mockup 7 "$n" 2>&1) || fail "mockup 7 $n, starting with blank space and <, was refused: $out"
  cmp -s "$n" "$ST/mockups/7.html" || fail "mockup 7 $n, the second store, did not replace $ST/mockups/7.html: $out"
  [ "$(find "$ST/mockups" -type f | wc -l)" = 1 ] || fail "the stores of mockup 7 left more than its one file: $(ls -a "$ST/mockups")"
}
# Bug caught: a file too large for a card to read, or not an HTML document, was stored as the mockup; and a refused
# store must keep the one stored before. Each refusal ends 1 with a reason line and stores nothing.
t_mockuprefused() {
  local out f rc d=$T/$CASE
  setup '[]'
  mkhtml "$d/big.html" $((6 * 1024 * 1024)); printf 'just words <b>\n' > "$d/text.html"; : > "$d/empty.html"; printf ' \n\t\n' > "$d/blank.html"
  mkhtml "$d/edge.html" $((5 * 1024 * 1024))
  for f in big text empty blank missing; do
    out=$(cd "$R" && loop mockup 8 "$d/$f.html" 2>&1); rc=$?
    [ "$rc" = 1 ] && grep -q '^conveyor: mockup: .*nothing stored$' <<<"$out" \
      || fail "mockup 8 $d/$f.html was not refused with a reason line (exit $rc): $out"
    [ ! -e "$ST/mockups/8.html" ] || fail "mockup 8 $d/$f.html, refused, stored a file"
    [ "$f" != big ] || grep -qF 'larger than' <<<"$out" || fail "mockup 8 of a 6 MB file does not say it is too large: $out"
    [ "$f" != text ] || grep -qF 'not an HTML document' <<<"$out" || fail "mockup 8 of a text file does not say it is not HTML: $out"
  done
  out=$(cd "$R" && loop mockup 8 "$d/edge.html" 2>&1) && cmp -s "$d/edge.html" "$ST/mockups/8.html" || fail "mockup 8 of exactly 5 MB was not stored: $out"
  out=$(cd "$R" && loop mockup 8 "$d/big.html" 2>&1); cmp -s "$d/edge.html" "$ST/mockups/8.html" || fail "a refused store changed the stored mockup 8: $out"
  out=$(cd "$R" && loop mockup 0 "$d/edge.html" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh mockup '* ]] || fail "mockup 0, not an issue number, did not end 2 with the usage (exit $rc): $out"
  [ -z "$(find "$ST/mockups" -name '.*' -type f)" ] || fail "a refused store left its temporary file: $(ls -a "$ST/mockups")"
}
# Bug caught: the Foreman's ask passed its own machine's path to the build machine, where no such file is. The ask sends
# the file on stdin, so the engine stores the same bytes; a file the Foreman cannot read is refused before any ask.
t_mockupforeman() {
  local out m=$T/$CASE/m.html
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg r "$R" '{records: [{repo: "alpha", main: $r}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  mkhtml "$m" 1024
  # The seam runs the real engine where the record is, with the ask's stdin, as ssh would.
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_CMD\" > $T/$CASE/cmd; cd \"\$CONVEYOR_MAIN\" && bash $SRC/conveyor.sh \$CONVEYOR_CMD"
  out=$(cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" ask alpha mockup 7 "$m" 2>&1) || fail "foreman.sh ask alpha mockup 7 $m failed: $out"
  [ "$(cat "$T/$CASE/cmd")" = 'mockup 7 -' ] || fail "foreman.sh ask alpha mockup 7 $m asked the engine for: $(cat "$T/$CASE/cmd")"
  cmp -s "$m" "$ST/mockups/7.html" || fail "foreman.sh ask alpha mockup 7 $m did not store the same bytes: $out"
  rm -f "$T/$CASE/cmd"
  out=$(cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" ask alpha mockup 9 "$T/$CASE/none.html" 2>&1) \
    && fail "foreman.sh ask alpha mockup 9 of a missing file did not fail: $out"
  [ ! -e "$T/$CASE/cmd" ] && [ ! -e "$ST/mockups/9.html" ] || fail "foreman.sh ask alpha mockup 9 of a missing file asked the engine: $out"
}
# mockuprun <issue> [<issue with a stored mockup>] [<body>] [<mockup html>]: a card of <issue> (its body given, else
# issue()'s) run to its end, a mockup (the html given, else 1 KB) stored for the second issue first. Its build keeps its
# worktree path ($STUB/wt), the copy beside it ($STUB/mockup-at-build), the frames file beside it
# ($STUB/frames-at-build) and its brief ($STUB/build-brief); the reviewer's prompt is kept in $STUB/asked.
mockuprun() {
  setup "[$(issue "$1" 2026-01-01 | jq -c --arg b "${3:-}" 'if $b == "" then . else .body = $b end')]"
  [ -z "${2:-}" ] || { mkdir -p "$ST/mockups" && if [ -n "${4:-}" ]; then printf '%s\n' "$4" > "$ST/mockups/$2.html"; else mkhtml "$ST/mockups/$2.html" 1024; fi; } \
    || fail "the mockup of issue $2 could not be stored"
  printf '%s\n' 'printf "%s" "$PWD" > "$STUB/wt"; cp "$PWD.mockup.html" "$STUB/mockup-at-build" 2>/dev/null; cp "$PWD.mockup.frames.txt" "$STUB/frames-at-build" 2>/dev/null; cp "$STUB/brief" "$STUB/build-brief"; echo two >> a.txt' > "$STUB/build"
  # stub: the codex stub's review keeps the prompt it is given, so the case reads the review brief.
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  echo "$GO" > "$STUB/review.1"
  # loop: the copy is made as the card starts and removed as it ends, and the review brief is built inside the run; only a real run shows all three.
  loop run > "$T/$CASE/run.out" 2>&1 || fail "run exited non-zero: $(tail -n 5 "$T/$CASE/run.out")"
  [ -s "$STUB/wt" ] && [ -s "$STUB/build-brief" ] && [ -s "$STUB/asked" ] || fail "the card of issue $1 was not built and reviewed: $(tail -n 5 "$T/$CASE/run.out")"
}
# Bug caught: a card could not open its issue's mockup (the brief named no file it could read), so it reported the
# mockup's Done-when item not met; and the copy beside the worktree outlived the card.
# Bug caught (issue 2918): the build of a card with an HTML mockup was not told to take pictures with the shots
# command after the mockup line, so it never saw spacing, colour or wrapping; or the review, which reads no picture,
# was told so too.
t_mockupcard() {
  local wt l mb sb
  mockuprun 7 7
  wt=$(<"$STUB/wt")
  cmp -s "$ST/mockups/7.html" "$STUB/mockup-at-build" || fail "the build of issue 7 had no $wt.mockup.html with the stored mockup's bytes"
  l="Mockup (the approved spec): $wt.mockup.html. Compare the page you change with it."
  grep -qxF -- "$l" "$STUB/build-brief" || fail "the build brief of issue 7 lacks the line: $l"
  grep -qxF -- "$l" "$STUB/asked" || fail "the review brief of issue 7 lacks the line: $l"
  mb=$(grep -nxF -- "$l" "$STUB/build-brief" | head -n 1 | cut -d: -f1) sb=$(grep -nxF -- "$SHOTSL" "$STUB/build-brief" | head -n 1 | cut -d: -f1)
  [ -n "$sb" ] && [ "$sb" -gt "${mb:-0}" ] || fail "the build brief of issue 7 (an HTML mockup) lacks the shots line after the mockup line (mockup line $mb, shots line ${sb:-none}): $SHOTSL"
  ! grep -qF -- "$SHOTSL" "$STUB/asked" || fail "the review brief of issue 7 has the shots line: $SHOTSL"
  [ ! -d "$wt" ] || fail "the card of issue 7 did not end: its worktree $wt is still there"
  [ ! -e "$wt.mockup.html" ] || fail "$wt.mockup.html is still there after the card of issue 7 ended"
  # Issue 2916: a mockup with no <pre> has no terminal frames, so no frames file and no frames line.
  [ ! -e "$STUB/frames-at-build" ] || fail "the build of issue 7, whose mockup has no <pre>, had a .mockup.frames.txt: $(head -c 200 "$STUB/frames-at-build")"
  ! grep -qF 'Its terminal frames as text' "$STUB/build-brief" "$STUB/asked" || fail "a brief of issue 7, whose mockup has no <pre>, has a frames line"
}
# Bug caught (issue 2916): a card whose mockup draws a terminal view in <pre> frames got only the HTML, so a view built
# unlike its frame passed its build and review; and the frames file outlived the card. The frames are given as text
# (tags gone, entities decoded, an upper-case PRE too), each under its nearest heading and its width, and the build
# and review briefs name the file right after the mockup line.
# Bug caught (issue 2917): the frames text dropped the classes of a frame's runs and read no <style> rule, so a view
# with the right words and the wrong look (a head not bold, a cost not coloured) passed its build and review. Each
# classed run is a mark (nested ones nest, a `{` of the text doubled), the file opens with `## Styles` (a class's two
# rules joined, a var() value with its :root value, `no rule` for a class with none), and both briefs say how to read
# the marks and that a run with another emphasis is a P2 finding.
t_mockupframes() {
  local wt l exp m b
  m=$'<!doctype html><html><head><style>:root { --term-dim: #8a93a6; }\n.t .dim { color: var(--term-dim); padding: 0; }\n'
  m+=$'pre .dim { font-weight: 700; }</style></head><body>\n<h2>Units <em>pane</em></h2>\n<p>x</p><header>no</header>\n<PRE class="t">\n'
  m+=$'Build  ━━━━━━  step 1 of 6\n<span class="dim">a &lt;b&gt; <b class=c>&amp;</b> c</span>&#9472;&#x2501;{\n</pre>\n<h3>Footer</h3><pre>q quit</pre>\n</body></html>'
  mockuprun 7 7 '' "$m"
  wt=$(<"$STUB/wt")
  exp=$'## Styles\ndim: color: var(--term-dim) (#8a93a6); font-weight: 700\nc: no rule\n\n'
  exp+=$'## Units pane\nwidth 26\nBuild  ━━━━━━  step 1 of 6\n{dim}a <b> {c}&{/} c{/}─━{{\n\n## Footer\nwidth 6\nq quit'
  [ "$(cat "$STUB/frames-at-build" 2>&1)" = "$exp" ] || fail "the build of issue 7 had not the frames text beside its worktree; it had: $(cat "$STUB/frames-at-build" 2>&1)"
  l="Its terminal frames as text: $wt.mockup.frames.txt. A terminal view you change matches its frame line for line: the parts of each line in the frame's order, its labels and its marks. Name each line that differs and why."
  l+=" The marks in braces are the look: give each run of the view the same emphasis as its mark's line under ## Styles (colour role, bold, filled, underlined), with the view's own style names, and add a test that reads the view's styles for each marked run. A mark whose rule only highlights what is new in the mockup is no style of the view: name it and leave it out."
  for b in build-brief asked; do
    grep -A1 -xF "Mockup (the approved spec): $wt.mockup.html. Compare the page you change with it." "$STUB/$b" | tail -n 1 | grep -qxF -- "$l" \
      || fail "the $b of issue 7 lacks, right after its mockup line, the line: $l"
    grep -qxF 'The review reports a line of a changed terminal view that differs from its frame, with no reason in the issue, as a P2 finding.' "$STUB/$b" \
      || fail "the $b of issue 7 lacks the P2 line for a terminal view unlike its frame"
    grep -qxF 'The review reports a marked run of a changed terminal view that has another emphasis than its mark, with no reason in the issue, as a P2 finding.' "$STUB/$b" \
      || fail "the $b of issue 7 lacks the P2 line for a marked run with another emphasis than its mark"
  done
  [ ! -e "$wt.mockup.frames.txt" ] || fail "$wt.mockup.frames.txt is still there after the card of issue 7 ended"
}
# Bug caught (issue 2916): frames text over 200,000 characters was written for the card to read whole, or a byte count
# refused text of fewer characters. Frames of exactly 200,000 characters (each ━ three bytes) are written with their
# line; one more character and no file and no frames line, with the mockup line and exit 0 still.
# Bug caught (issue 2917): the limit counted the frame's text with no marks, so a file over it with its marks and its
# `## Styles` section was written. The frame is one classed run, so 47 characters of the file are marks and heads.
# It also catches a mockup read with jq -R, which split a ━ at its read buffer into extra U+FFFD characters.
t_mockupframesmax() {
  local d=$T/$CASE/in k
  setup '[]'
  mkdir -p "$d" "$ST/mockups" || fail "the folders could not be made"
  # "## Styles\na: no rule\n" (21) + "\n" (1) + "## H\n" (5) + "width N\n" (13) + "{a}" (3) + the frame + "{/}\n" (4):
  # 200,000 characters with a frame of 199,953.
  for k in 7:199953 8:199954; do
    { printf '<h1>H</h1><pre><span class="a">'; head -c "${k#*:}" /dev/zero | tr '\0' a | sed 's/a/━/g'; printf '</span></pre>\n'; } > "$ST/mockups/${k%:*}.html" || fail "mockup ${k%:*} could not be made"
  done
  fx_in "for k in 7 8; do cardmockup $d/w-\$k \$k '{}' > $d/\$k.out; echo \$? > $d/\$k.rc; done"
  [ "$(cat "$d/7.rc")" = 0 ] && [ "$(jq -n --rawfile f "$d/w-7.mockup.frames.txt" '$f | length')" = 200000 ] && grep -qF "Its terminal frames as text: $d/w-7.mockup.frames.txt." "$d/7.out" \
    || fail "frames of 200,000 characters were not written with their line (exit $(cat "$d/7.rc")): $(head -c 300 "$d/7.out") $(head -c 300 "$T/$CASE/run.out")"
  [ "$(cat "$d/8.rc")" = 0 ] && [ ! -e "$d/w-8.mockup.frames.txt" ] && ! grep -qF 'terminal frames' "$d/8.out" && grep -qF "Mockup (the approved spec): $d/w-8.mockup.html." "$d/8.out" \
    || fail "frames of 200,001 characters were written, or their line or the mockup line was wrong (exit $(cat "$d/8.rc")): $(head -c 300 "$d/8.out")"
}
# Bug caught (issue 2915): a review follow-up filed as an issue, with no mockup of its own, built and was reviewed with
# no mockup though the issue it follows (#7, closed, so not among the open issues) had one stored.
t_mockupfollow() {
  local wt l
  mockuprun 8 7 $'Follow-up to #7 (Conveyor card c0-7). The card landed without a fix for the finding below. Fix it in this issue.\n\n## Findings\n\n- F1: x'
  wt=$(<"$STUB/wt")
  cmp -s "$ST/mockups/7.html" "$STUB/mockup-at-build" || fail "the build of follow-up #8 of #7 had no $wt.mockup.html with #7's stored mockup"
  l="Mockup (the approved spec): $wt.mockup.html. Compare the page you change with it."
  grep -qxF -- "$l" "$STUB/build-brief" || fail "the build brief of follow-up #8 of #7 lacks the line: $l"
  grep -qxF -- "$l" "$STUB/asked" || fail "the review brief of follow-up #8 of #7 lacks the line: $l"
}
# Bug caught (issue 2915): a follow-up of a follow-up got no mockup, as only the issue its own body names was looked
# up; a follow-up of an issue with no stored mockup got one anyway; the walk up the chain did not stop at 5 steps; a
# parent that could not be read (deleted) blocked the card, though only an unrelated issue (7) has a mockup, where
# before the chain was read its brief was made with no mockup. Issue 7 has a mockup; follow-up issue 8 follows 7, 9 follows 8, 20 to 24
# make a chain 24 -> 20 -> 7 that is 6 steps from a card that follows 24; issue 30 (no mockup) follows 31 (none, no follow-up).
t_mockupchain() {
  local d=$T/$CASE/in k fu='(Conveyor card c1). The card landed without a fix for the finding below.'
  setup "$(jq -cn --arg fu "$fu" '[{n: 8, p: 7}, {n: 9, p: 8}, {n: 20, p: 7}, {n: 21, p: 20}, {n: 22, p: 21}, {n: 23, p: 22}, {n: 24, p: 23}, {n: 30, p: 31}]
    | map({number: .n, title: "t", body: "Follow-up to #\(.p) \($fu)", labels: [], authorAssociation: "OWNER"}) + [{number: 31, title: "t", body: "body of 31", labels: [], authorAssociation: "OWNER"}]')"
  mkdir -p "$d" "$ST/mockups" && mkhtml "$ST/mockups/7.html" 100 '<p>7</p>' || fail "the mockup could not be stored"
  for k in 9:card 23:deep 24:far 30:nomock 40:unread; do jq -cn --arg b "Follow-up to #${k%%:*} $fu" '{number: 0, body: $b}' > "$d/${k#*:}.json"; done
  # #40 is deleted: its read fails with gh's exit 1, as GitHub's does, not an empty answer that ends the walk another way.
  echo 40 > "$STUB/deleted"
  # <name>: card follows follow-up #9 (of #8, of #7): 7's, as a card with no issue; deep is 5 steps from #7: 7's; far is 6: none;
  # nomock follows #30, of #31, neither with a mockup: none; unread follows #40, whose read fails: none, no failure.
  fx_in "for k in card deep far nomock unread; do
    cardmockup $d/w-\$k 0 \"\$(<$d/\$k.json)\" > $d/\$k.out; echo \$? > $d/\$k.rc
  done"
  for k in card deep; do
    [ "$(cat "$d/$k.rc")" = 0 ] && grep -qxF "Mockup (the approved spec): $d/w-$k.mockup.html. Compare the page you change with it." "$d/$k.out" \
      && cmp -s "$ST/mockups/7.html" "$d/w-$k.mockup.html" || fail "case $k did not get #7's mockup up its follow-up chain (exit $(cat "$d/$k.rc")): $(cat "$d/$k.out") $(cat "$T/$CASE/run.out")"
  done
  for k in far nomock unread; do
    [ "$(cat "$d/$k.rc")" = 0 ] && [ ! -s "$d/$k.out" ] && [ ! -e "$d/w-$k.mockup.html" ] \
      || fail "case $k, with no stored mockup it can read within 5 steps up its chain, got one or failed (exit $(cat "$d/$k.rc")): $(cat "$d/$k.out")"
  done
}
# Bug caught (issue 2915): GitHub's limit refused the read of the issue a review follow-up's parent follows, made to
# find its mockup, and the card blocked, where a refused read of its own issue gives it back (ghback()). Follow-up #5
# (in the open issues, read with no GitHub call) follows #4, which follows #3 (stored mockup), and the gh stub refuses
# every issue read after the pick, so the read of #4 up the chain is refused in cardopen(), the real caller.
t_mockuplimit() {
  local at=$((EPOCHSECONDS + 1800)) c
  setup "[$(issue 5 2026-11-01T00:00:00Z | jq -c '.body = "Follow-up to #4 (Conveyor card c1). Fix it."')]"
  mkdir -p "$ST/mockups" && mkhtml "$ST/mockups/3.html" 100 '<p>3</p>' || fail "the mockup could not be stored"
  fx_in 'i=$(cat "$STUB/issues.json"); read -r c _ < <(locked pick "" "" "$i") && echo "$c" > "$STUB/card" && echo "$i" > "$ISSUES" && echo '"$at"' > "$STUB/ratelimit" && card "$c" 5'
  c=$(cat "$STUB/card" 2>/dev/null)
  grep -qF 'refused the read of issue #4' "$T/$CASE/run.out" || fail "the limit did not stop the mockup read of #4 up the chain, so this case does not reach it: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ -n "$c" ] || fail "card of follow-up #5 did not end cleanly (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -qs '"step":"blocked"' "$ST"/*.jsonl || fail "card $c of follow-up #5, whose mockup read up the chain GitHub's limit refused, was blocked: $(grep -h '"step":"blocked"' "$ST"/*.jsonl)"
  [ "$(jq -rs --arg c "$c" 'map(select(.card == $c) | .step) | .[0]' "$ST/retried.jsonl" 2>/dev/null)" = picked ] && [ -s "$ST/ghlimit" ] \
    || fail "card $c of follow-up #5 was not given back to the queue: retried $(cat "$ST/retried.jsonl" 2>&1); run $(cat "$T/$CASE/run.out")"
}
# Bug caught: a card of an issue with no stored mockup got another issue's mockup, or a brief line naming a file that is
# not there; or (issue 2918) its build was told to take pictures of a mockup it does not have.
t_mockupnone() {
  mockuprun 8 9
  [ ! -e "$STUB/mockup-at-build" ] || fail "the build of issue 8, which has no stored mockup, had a .mockup.html beside its worktree (issue 9's is stored)"
  ! grep -qF 'Mockup (the approved spec)' "$STUB/build-brief" || fail "the build brief of issue 8, which has no stored mockup, has a mockup line"
  ! grep -qF 'Mockup (the approved spec)' "$STUB/asked" || fail "the review brief of issue 8, which has no stored mockup, has a mockup line"
  ! grep -qF -- "$SHOTSL" "$STUB/build-brief" || fail "the build brief of issue 8, which has no stored mockup, has the shots line: $SHOTSL"
}
# Bug caught (issue 2918): the fix of review findings, on a card with an HTML mockup, was not told to take pictures, so
# a look fault the review found was fixed blind; or its cold prompt put the line before the card prompt's mockup line,
# or its warm delta (a resumed session told no card prompt) left it out.
t_mockupshotsfix() {
  local ml mb sb
  ckpt after_nogo
  : > "$FXWT.mockup.html" || fail "the mockup copy $FXWT.mockup.html could not be made"
  ml="Mockup (the approved spec): $FXWT.mockup.html. Compare the page you change with it."
  afterrun "$(issue 7 2026-01-01)" '' \
    'c=c7 n=7 rline="" fixed=0 br=""; sprompt=$'"'"'Conveyor card c7.\n\n# Rules\nthe rules\n\n'"'"'"'"$ml"'"
    session() { printf "%s\n" "$2" > "$T/$CASE/fix"; printf "%s\n" "$5" > "$T/$CASE/fixwarm"; echo "{\"sec\":3}"; }; checked() { record "$1" "$2" "$6" ok "$7"; }; cardfix'
  mb=$(grep -nxF -- "$ml" "$T/$CASE/fix" | head -n 1 | cut -d: -f1) sb=$(grep -nxF -- "$SHOTSL" "$T/$CASE/fix" | head -n 1 | cut -d: -f1)
  [ -n "$mb" ] && [ -n "$sb" ] && [ "$sb" -gt "$mb" ] \
    || fail "the cold fix prompt of card c7, with a mockup copy, lacks the shots line after the mockup line (mockup line ${mb:-none}, shots line ${sb:-none}): $(cat "$T/$CASE/fix" 2>/dev/null) @@ $(cat "$T/$CASE/run.out")"
  grep -qxF -- "$SHOTSL" "$T/$CASE/fixwarm" || fail "the warm fix delta of card c7, with a mockup copy, lacks the shots line: $(cat "$T/$CASE/fixwarm" 2>/dev/null)"
}
# Bug caught: the fix after failed tests (cardfailed(), lib/cardland.sh), on a card with a mockup copy, was not told to
# take pictures, in its cold prompt (after the card prompt, "brief") or in its warm delta. The real cardfailed() on a
# failed run whose route is a fix round; what it reads of the run and the steps around the session are stubs.
t_mockupshotstestfix() {
  local bb sb
  ckpt after_build
  : > "$FXWT.mockup.html" || fail "the mockup copy $FXWT.mockup.html could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'c=c7 n=7 br="" wt=$FXWT issue="{}" sprompt=brief rc=1 sec=1 tfix=0 fixed=0 own="" go="" t="" out="" route="" held=""
    printf "%s\n" "== a.test.sh" "FAIL [one]: it broke" > "$wt.test"
    depsmissing() { :; }; voidrun() { return 1; }; testfails() { echo "{\"files\":[{\"file\":\"a.test.sh\",\"cases\":[{\"name\":\"one\",\"line\":\"FAIL [one]: it broke\"}]}]}"; }
    verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test.sh: one\",\"verdict\":\"card\"}]}"; }; testroute() { [ "$1" = verdicts ] || echo fix; }
    record() { :; }; failline() { echo "{}"; }; beforemark() { cat; }; mutmark() { cat; }; testrulespass() { :; }; redbrief() { :; }
    locked() { :; }; began() { :; }; attemptkey() { :; }; testattempt() { :; }; mutsession() { echo "$7"; }; checked() { :; }; tfixseen() { :; }
    session() { printf "%s\n" "$2" > "$T/$CASE/fix"; printf "%s\n" "$5" > "$T/$CASE/fixwarm"; echo "{}"; }
    cardfailed; echo "go $go"'
  grep -qx 'go next' "$T/$CASE/run.out" || fail "the failed tests of card c7 did not go to a fix round: $(cat "$T/$CASE/run.out")"
  bb=$(grep -nx 'brief' "$T/$CASE/fix" | head -n 1 | cut -d: -f1) sb=$(grep -nxF -- "$SHOTSL" "$T/$CASE/fix" | head -n 1 | cut -d: -f1)
  [ -n "$bb" ] && [ -n "$sb" ] && [ "$sb" -gt "$bb" ] \
    || fail "the cold test-fix prompt of card c7, with a mockup copy, lacks the shots line after the card prompt (card prompt ${bb:-none}, shots line ${sb:-none}): $(cat "$T/$CASE/fix" 2>/dev/null)"
  grep -qxF -- "$SHOTSL" "$T/$CASE/fixwarm" && ! grep -qx 'brief' "$T/$CASE/fixwarm" \
    || fail "the warm test-fix delta of card c7, with a mockup copy, lacks the shots line or holds the card prompt: $(cat "$T/$CASE/fixwarm" 2>/dev/null)"
}
# Bug caught: the fix of the project's failed checks (cardtest(), lib/cardland.sh), on a card with a mockup copy, was
# not told to take pictures. The real cardtest() up to that fix session; the gates before it and the checks are stubs.
t_mockupshotscheckfix() {
  ckpt after_build
  : > "$FXWT.mockup.html" || fail "the mockup copy $FXWT.mockup.html could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'c=c7 n=7 br="" wt=$FXWT issue="{}" sprompt=brief tmain="" go="" t="" out=""
    mergeparse() { parsecheck=""; return 0; }; lintgate() { return 0; }; contractgate() { return 0; }; pushgate() { return 0; }; checks() { :; }
    locked() { :; }; began() { :; }; record() { :; }; redbrief() { :; }; checked() { :; }; packget() { return 1; }
    treecheck() { echo "t.test.sh:1: a check failed"; return 1; }; testroute() { echo checkfix; }
    session() { printf "%s\n" "$2" > "$T/$CASE/fix"; echo "{}"; }
    cardtest; echo "go $go"'
  grep -qx 'go next' "$T/$CASE/run.out" || fail "the failed checks of card c7 did not go to a fix session: $(cat "$T/$CASE/run.out")"
  grep -qxF -- "$SHOTSL" "$T/$CASE/fix" && grep -qx 't.test.sh:1: a check failed' "$T/$CASE/fix" \
    || fail "the check-fix prompt of card c7, with a mockup copy, lacks the shots line or the checks' output: $(cat "$T/$CASE/fix" 2>/dev/null)"
}
# Bug caught: a slice of a split issue, filed as an issue or as a card with no issue, built with no mockup when only its
# parent had one; a card of issue 0 that is no slice got one; a copy left from an earlier start stayed when the issue
# has no mockup now; a copy that could not be made gave no reason.
t_mockupslice() {
  local d=$T/$CASE/in k
  setup '[]'
  mkdir -p "$d" "$ST/mockups" && mkhtml "$ST/mockups/5.html" 100 '<p>5</p>' && mkhtml "$ST/mockups/12.html" 100 '<p>12</p>' || fail "the mockups could not be stored"
  jq -cn '{number: 0, body: "Follow-up of #5: slice 2 of 3. Conveyor card c1 split #5 under the rule Split large issues.\r\n\nmore"}' > "$d/slice.json"
  jq -cn '{number: 0, body: "Follow-up of #0: slice 1 of 2. Conveyor card c1 split #0 under the rule Split large issues."}' > "$d/zero.json"
  jq -cn '{number: 0, body: "a card with no issue\nFollow-up of #5: slice 1 of 2. Conveyor card c1 split #5"}' > "$d/plain.json"
  : > "$d/empty.json"; echo 'stale' > "$d/w-plain.mockup.html"
  # Bug caught too: a copy left beside the worktree was kept when a mockup is stored (a skip when it is there), so own
  # starts with a stale copy and must get issue 12's. t_mockupretry cannot show it: a retry has a new worktree path.
  echo 'stale' > "$d/w-own.mockup.html"
  # <name> <issue number> <issue json file>: slice0, a card with no issue, and slice13, an issue with no mockup of its
  # own, get parent 5's; own, issue 12, its own; plain (a stale copy before it), zero and none get none; missing, its
  # worktree in a folder that is not there, cannot be copied.
  fx_in "while read -r k i f; do
    w=$d/w-\$k; [ \$k != missing ] || w=$d/gone/w
    cardmockup \"\$w\" \"\$i\" \"\$(<$d/\$f.json)\" > $d/\$k.out; echo \$? > $d/\$k.rc
  done <<'EOF'
slice0 0 slice
slice13 13 slice
own 12 slice
plain 0 plain
zero 0 zero
none 0 empty
missing 12 empty
EOF"
  for k in slice0:5 slice13:5 own:12; do
    cmp -s "$ST/mockups/${k#*:}.html" "$d/w-${k%:*}.mockup.html" || fail "case ${k%:*} did not get the mockup of issue ${k#*:}: $(cat "$T/$CASE/run.out")"
    [ "$(cat "$d/${k%:*}.out")" = "Mockup (the approved spec): $d/w-${k%:*}.mockup.html. Compare the page you change with it." ] \
      || fail "case ${k%:*} printed no brief line for its copy: $(cat "$d/${k%:*}.out")"
  done
  for k in plain zero none; do
    [ "$(cat "$d/$k.rc")" = 0 ] && [ ! -s "$d/$k.out" ] && [ ! -e "$d/w-$k.mockup.html" ] \
      || fail "case $k, a card with no mockup, got one (exit $(cat "$d/$k.rc")): $(cat "$d/$k.out")"
  done
  [ "$(cat "$d/missing.rc")" = 1 ] && grep -qF "could not copy the approved mockup $ST/mockups/12.html" "$d/missing.out" \
    || fail "a copy into a missing folder did not fail with a reason (exit $(cat "$d/missing.rc")): $(cat "$d/missing.out")"
}
# Bug caught: the copy beside the worktree was made again before a review, or a retried card read the old copy, not
# the one stored when it started (a skip when <worktree>.mockup.html is there: t_mockupslice). Mockup A is stored, and B is stored while the first card builds: that card's
# build and review both read A, and it blocks (a NO-GO with no finding), keeping A with its patch; the retried card's
# build and review read B.
t_mockupretry() {
  local b=$T/$CASE/b.html i
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$ST/mockups" && mkhtml "$ST/mockups/7.html" 100 '<p>A</p>' && mkhtml "$b" 100 '<p>B</p>' || fail "the mockups could not be made"
  printf 'printf "%%s" "$PWD" > "$STUB/wt"; i=$(wc -l < "$STUB/sessions"); cp "$PWD.mockup.html" "$STUB/build.$i"; [ "$i" != 1 ] || cp %q %q; echo two >> a.txt\n' \
    "$b" "$ST/mockups/7.html" > "$STUB/build"
  # shellcheck disable=SC2016 # expanded by the codex stub, at each review
  echo 'cp "$(<"$STUB/wt").mockup.html" "$STUB/review.at.$(wc -l < "$STUB/reviews")"' > "$STUB/review-cmd"
  printf '%s\n' 'UNPROVEN: the sandbox could not start' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  # loop: the copy is made as each card starts and read by its build and its review; only a block and a retry of a real run show which copy each one read.
  loop run --only 7 > "$T/$CASE/run.out" 2>&1
  [[ $(st 'select(.step == "blocked") | .reason') == 'review 1 is NO-GO with no finding to fix: '* ]] || fail "the first card of issue 7 did not block on its review: $(st '"\(.step) \(.result) \(.reason[:150])"' | tail -n 6)"
  for i in build.1 review.at.1; do head -n 1 "$STUB/$i" | grep -qxF '<p>A</p>' || fail "the first card's $i read $(head -c 20 "$STUB/$i" 2>&1), not mockup A, though B was stored only while it ran"; done
  head -n 1 "$ST/kept/"*/*.mockup.html 2>/dev/null | grep -qxF '<p>A</p>' || fail "the blocked card did not keep the copy of mockup A its review read: $(ls "$ST/kept/"*)"
  loop retry 7 > /dev/null || fail "the retry of #7 exited non-zero"
  # loop: the second card's copy is made as it starts; only a run shows that it is made again from what is stored now.
  loop run --only 7 > "$T/$CASE/run.out" 2>&1
  for i in build.2 review.at.2; do cmp -s "$b" "$STUB/$i" || fail "the retried card's $i read $(head -c 20 "$STUB/$i" 2>&1), not mockup B, stored before it started"; done
}
