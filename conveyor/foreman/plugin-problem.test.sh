#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# A Foreman's "Plugin problem" line (stop.sh reply) and its start-up text (context.py), in the plugin's own
# repository and in any other project.
# Bug (#450): in the plugin's own repository a plugin problem was only noted in plugin-bugs.md; the Foreman never
# filed it, never saw the note again, and an entry stayed unfiled for hours until the owner asked.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_LAUNCH CONVEYOR_CARD CONVEYOR_LANE CONVEYOR_MACHINE_ID CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR
export CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_ASK='exit 3' CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
# The plugin's own repository, as its plugin.json names it.
OWN=$(jq -r '.repository | if type == "object" then .url else . end' "$SRC/../../.claude-plugin/plugin.json")
LINE='Plugin problem (for the conveyor-belt repo): running cards keep the old engine code, card c20261118T045400-alpha-7, evidence ~/cards/c20261118T045400-alpha-7.err'
fail() { echo "FAIL [plugin-problem-$CASE]: $*" >&2; exit 1; }
# fixture <case> <origin> [<record>]: a project alpha whose origin is <origin>, its one record (default alpha, its
# main this checkout; else the record named <record>, its main on another host), and its Foreman's folder.
fixture() {
  T=$B/$1 CASE=$1
  export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate
  M=$T/alpha FD=$T/foreman
  export CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" "$FD" && git init -q "$M" && git -C "$M" remote add origin "$2" && mkdir -p "$M/.conveyor" \
    && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
    && jq -n --arg m "$M" --arg r "${3:-}" --arg far "$T/far/${3:-}" '{records: [if $r == "" then {repo: "alpha", main: $m} else {repo: $r, main: $far} end]}' >"$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the fixture was not made"
}
turn() { # <uuid> <reply> [<opening>]: the stop hook on a turn that ends with that reply
  jq -cn --arg u "$1" --arg r "$2" --arg o "${3:-what now}" '{type: "user", uuid: $u, message: {content: $o}},{type: "assistant", message: {content: [{type: "text", text: $r}]}}' > "$T/t.jsonl"
  jq -cn --arg t "$T/t.jsonl" '{session_id: "s1", transcript_path: $t, stop_hook_active: false}' | bash "$SRC/stop.sh" reply
}
again() { # <reply>: the same turn's next stop after a refusal: Claude Code's stop feedback, then that reply, with no tool call
  jq -cn --arg r "$1" '{type: "user", isMeta: true, message: {content: "Stop hook feedback: refused"}},{type: "assistant", message: {content: [{type: "text", text: $r}]}}' >> "$T/t.jsonl"
  jq -cn --arg t "$T/t.jsonl" '{session_id: "s1", transcript_path: $t, stop_hook_active: true}' | bash "$SRC/stop.sh" reply
}
# start: the Foreman's start-up text (SessionStart; no session is marked yet, so CONVEYOR_FOREMAN makes this one it).
start() { echo '{}' | bash "$SRC/foreman.sh" start 2>&1 | jq -r '.hookSpecificOutput.additionalContext // empty'; }

# D1: in the plugin's own repository a plugin problem with no issue number is refused, with the reason and the form;
# the same line with "filed as #<n>" passes, and removes the note made at the refusal (#2693: no note is left).
t_home() {
  fixture home "git@github.com:${OWN#https://github.com/}.git"
  out=$(turn u1 "$LINE"$'\nI still need to file #7.')
  jq -e '.decision == "block" and (.reason | contains("plugin'"'"'s own repository") and contains("filed as #<n>") and contains("running cards keep the old engine code"))' <<<"$out" >/dev/null \
    || fail "a plugin problem with no issue number passed in the plugin's repository: $out"
  # Bug (#478): the refusal marked turn u1 in reply-mark, so the same unfiled line passed at the turn's next stop.
  out=$(again "$LINE"); jq -e '.decision == "block"' <<<"$out" >/dev/null \
    || fail "a plugin problem with no issue number passed at the turn's second stop: $out"
  # Bug (#478 E1, E2): with no tool call between, the refused replies were read as part of the turn's reply, so the
  # corrected one was refused for their unfiled line and their unfinished-work line.
  out=$(again "$LINE, filed as #449"); [ -z "$out" ] || fail "a plugin problem filed as an issue was refused: $out"
  # Bug (#478 E2): a later stop noted a refused reply's unfiled line again, so the filed problem was listed at start-up.
  out=$(again 'Filed #449.'); [ -z "$out" ] || fail "a reply after the filed one was refused for a refused reply's line: $out"
  # Bug (#2693): the filed line was kept as a note, so /units counted a problem that needed no filing.
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 0 ] \
    || fail "the note made at the refusal was kept, or noted again, after the reply '$LINE, filed as #449': $(cat "$FD/plugin-bugs.md")"
  # D3: the start-up text names a noted entry with no issue, and leaves out the one that names its issue.
  # (E2, #479) A saved note "filed as #0" (written by hand, or by a stop hook before #479) names no issue, so it is
  # listed as unfiled: the start-up filter took any number and hid it.
  printf -- '- 2026-11-18T09:54:00Z · card - · setup never sets linkFromMain · evidence: -\n- 2026-11-18T10:10:00Z · card - · npm ci runs twice, filed as #0 · evidence: -\n' >> "$FD/plugin-bugs.md"
  out=$(start)
  grep -q 'filed as #<n>' <<<"$out" || fail "the role text does not say to file a plugin problem and name its issue: $out"
  grep -q '^- .*setup never sets linkFromMain' <<<"$out" || fail "the start-up text does not list the unfiled entry: $out"
  # Bug (#482): a note with no number may name a problem the owner already filed (as #449 was), yet the start-up
  # text said "file each one now", so the Foreman filed a duplicate; it must look for an existing issue first.
  w=$(grep '^# WARNING: plugin problems noted' <<<"$out")
  grep -q 'search this repository.s issues, open and closed, for one that already reports it' <<<"$w" && grep -q 'file it now only when none does' <<<"$w" && ! grep -q 'file each one now' <<<"$w" \
    || fail "the start-up text tells the Foreman to file an unnumbered note without looking for an issue that reports it: $w"
  grep -q '^- .*npm ci runs twice, filed as #0 · evidence: ' <<<"$out" || fail "the start-up text hides a saved note filed as #0: $out"
  ! grep -q 'running cards keep' <<<"$out" || fail "the start-up text lists an entry filed as #449: $out"
}

# Bug (2026-11-29, 28 of 45 refusals in a day only led to a reworded reply): the unfinished-work check refused a
# sentence that says what was not checked (a disclosure the reply owes), a sentence that already gives its reason,
# and a phrase quoted in a reply about the check itself. Bug caught too: a quoted phrase with a sentence end inside
# ("Stop. Want me to file it?") was split before its quotes came out, and a single quote round "haven't" ended at its
# apostrophe, so either phrase was refused. Review E2: a single quote right after another ('not yet' 'I haven't
# filed it') found its opening space taken by the first match, so it was refused. Review follow-up: a quote opened
# after a sentence end (status"Done." I haven't filed it. See "#7".) and closed before "#", so the pair hid the
# middle sentence and its deferral passed; so did one after "**" after a sentence end (status"**Done.**" ...
# See "**#7**".). A quote in square brackets (["because the queue is held"]) stayed in, and gave its sentence a reason.
# A reason clause whose quote ("no follow-ups") comes out still gives its reason: only a quote left in takes it away.
# Follow-up E2: a possessive later on the line (the maintainers' notes) kept a whole quote ('shall I') in. E4: a
# quote closed after ":" ('want me to file it:') stayed in. E6: one closed after "s" ('want me to list files') was
# read as a possessive and stayed in. E7: one closed after a space ('should I ') stayed in.
t_unfinishedscope() {
  fixture unfinishedscope "git@github.com:${OWN#https://github.com/}.git"
  local r
  # Review E3, E5: two quoted offers before a plural possessive, or after one ending in " " or ":", were refused.
  for r in "I haven't checked which model each session ran." \
    "I didn't file it, because the rules say no follow-ups for rare cases." \
    'The hook matches phrases like "want me to" and `not yet sent`.' \
    $'The hook matches \xe2\x80\x9cwant me to\xe2\x80\x9d and \xe2\x80\x98not filed yet\xe2\x80\x99.' \
    "The hook matches 'shall I'." \
    "The hook matches 'shall I' in the maintainers' notes." \
    "The hook matches 'shall I' and 'want me to' in the maintainers' notes." \
    "The hook matches 'should I ' and 'not yet sent'." \
    "The hook matches 'want me to file it:' and 'not yet sent'." \
    "The hook matches 'want me to file it:'." \
    "The hook matches 'want me to list files' in this reply." \
    "The hook matches 'should I ' before a verb." \
    'The hook matches "Stop. Want me to file it?"' \
    "The hook matches 'I haven't filed it'." \
    "The hook matches 'not yet' 'I haven't filed it'." \
    $'The hook matches \xe2\x80\x98I haven\xe2\x80\x99t filed it\xe2\x80\x99.' \
    "I haven't sent the release notice since only you can approve the release." \
    "I haven't sent it since the owner must approve it." \
    "I haven't filed the follow-up, and it waits for your yes." \
    'I didn'"'"'t file it, because the rules say "no follow-ups" for rare cases.'; do
    rm -f "$FD/reply-mark"
    out=$(turn u2 "$r")
    ! jq -e '(.reason // "") | contains("Unfinished work")' <<<"$out" >/dev/null \
      || fail "the unfinished-work check refused a reply that leaves no work undone (reply: $r): $out"
  done
  # Each of these leaves work undone: a bare offer, an offer whose words look like a reason ("your decision"), an
  # offer after a quote that ends the sentence before it, and a deferral whose "since" gives a time, not a reason.
  # Review F1: a reason in another clause ("but #7 waits for your yes") hid the bare deferral before it.
  # Review F2: with no split after a closing backtick, the "Because" sentence took in the next one's bare deferral.
  # Review E1: the same after a ";". E2: a "since" with "your" in a time ("since your last message") hid a deferral.
  # E4: the same after ", and": a wait on the owner whose subject is another card is no reason for this deferral.
  # E4 again: a ", which" aside about #7 ("#7, which waits for your yes,") hid the deferral as if "which" were it.
  # E3: bold round a backticked text ("**`No action.`**") kept the split from ending the "Because" sentence.
  # Last: an inch mark (5") is no opening quote, so it does not pair with a later quote and hide the deferral between.
  # Review E1: a closing quote before a letter (See "notes") closed a quote opened after "Done." and hid the deferral.
  # Review F1: the closing quote of status"Waiting [" opened a pair (after "[") with the opening quote of ".github"
  # and hid the deferral between. In single quotes status'W is a word's apostrophe, so the quote after "[" opens;
  # the quote after "See " must not close it. Review E1: nor may the quote after "[" (See ['.github']) close it.
  # Review E2: an inch mark (5") made a count of quotes keep ["because ..."] in, where it read as the reason.
  # Review E3: the quote of status"Waiting ["/ opened before "/" and closed after "=" (path=".github"), hiding the
  # deferral between. E4: a quote whose text starts with "." stayed in, and its "because" excused the deferral.
  # Follow-up F1: the quote after "=" (path='.github') opens before a word, so it must not close the quote after "["
  # and hide the ";" clause between. F2: a quote left in after an inch mark (["when ..."]) read as the later event
  # that ties "I'll file it" to the future. Follow-up E1: with a space after it (path=' .github'), that quote looked
  # like a closing one, so the quote after "[" paired with it and hid the ";" clause between. Follow-up E1: a quote
  # after a space ('/retry ') closed a pair, or opened one up to a possessive (maintainers'), and hid the same clause.
  # E3: a quote after "**" (**' .github'), or a possessive, closed the quote after "[" and hid the same clause.
  # E5: the same with a closing quote after "s" (.github/settings') read as a possessive.
  # F1, E2, E4: status'Waiting read as an apostrophe let the quote after "[" open and hide the "but" clause.
  for r in 'Want me to file it?' 'Want me to file the issue with your decision in the body?' \
    'Because the queue is held, I logged "No action." Want me to file the issue?' \
    "I haven't filed it since yesterday." \
    "I haven't filed the follow-up, but #7 waits for your yes." \
    "I'll file the follow-up, but #7 waits for your yes." \
    'Because the queue is held, I logged `No action.` I haven'"'"'t filed the follow-up.' \
    "I haven't filed the follow-up; #7 waits for your yes." \
    "I haven't filed the follow-up, and #7 waits for your yes." \
    "I haven't filed the follow-up, and #7, which waits for your yes, is still open." \
    "I haven't filed the follow-up, and #7, which is your call, is still open." \
    "I haven't filed the follow-up since your last message." \
    'Because the queue is held, I logged **`No action.`** I haven'"'"'t filed the follow-up.' \
    'The pipe is 5" long. I haven'"'"'t filed the follow-up. See "x".' \
    'The label reads status"Done." I haven'"'"'t filed it. See "notes".' \
    'The label reads status"Done." I haven'"'"'t filed it. See "#7".' \
    "The label reads status'Done.' I haven't filed it. See '#7'." \
    'The label reads status"**Done.**" I haven'"'"'t filed it. See "**#7**".' \
    "The label reads status'**Done.**' I haven't filed it. See '**#7**'." \
    'The label reads status"Waiting [". I haven'"'"'t filed it. See ".github".' \
    "The label reads status'Waiting ['. I haven't filed it. See '.github'." \
    "The label reads status'Waiting ['. I haven't filed it. See ['.github']." \
    'The label reads status"Waiting [". I haven'"'"'t filed it. See [".github"].' \
    'The pipe is 5" long. I haven'"'"'t filed it, and the log says ["because the queue is held"].' \
    "The pipe is 5' long. I haven't filed it, and the log says ['because the queue is held']." \
    'The label reads status"Waiting ["/retry. I haven'"'"'t filed it. See path=".github".' \
    "The label reads status'Waiting ['/retry. I haven't filed it. See path='.github'." \
    'I haven'"'"'t filed it, and the log says [".github is locked because the queue is held"].' \
    "I haven't filed it, and the log says ['.github is locked because the queue is held']." \
    'I haven'"'"'t filed it, and the log says ["because the queue is held"].' \
    "I haven't filed it, and the log says ['because the queue is held']." \
    "The label reads status'Waiting ['/retry; I haven't filed it; see path='.github'." \
    "The label reads status'Waiting ['/retry; I haven't filed it; see path=' .github'." \
    "The label reads status'Waiting ['/retry, I haven't filed it, see path=' .github'." \
    "The log says '/retry '; I haven't filed it; see the maintainers' notes." \
    "The label reads status'Waiting ['/retry; I haven't filed it; see **' .github'**." \
    "The label reads status'Waiting ['/retry; I haven't filed it; see the maintainers' notes." \
    "The label reads status'Waiting ['/retry; I haven't filed it; see path=' .github/settings' for details." \
    "The label reads status'Waiting ['/retry but I haven't filed it (see path=' .github')." \
    "The label reads status'Waiting ['/retry but I haven't filed it (see **' .github/settings' for details)." \
    "The label reads status'Waiting ['/retry but I haven't filed it (see the maintainers' notes on 'retries')." \
    'The pipe is 5" long. I'"'"'ll file it, and the log says ["when the queue clears"].'; do
    rm -f "$FD/reply-mark"
    out=$(turn u3 "$r")
    jq -e '.decision == "block" and (.reason | contains("Unfinished work"))' <<<"$out" >/dev/null \
      || fail "the unfinished-work check let unfinished work pass (reply: $r): $out"
  done
}

# Bug (#564): stop.sh exits at once when reply-mark already names the turn, so the plugin check must come before
# that exit; below it, an unfiled line said after an unfinished-work refusal marked the turn passed unfiled.
t_mark() {
  fixture mark "git@github.com:${OWN#https://github.com/}.git"
  out=$(turn u1 'I still need to file #7.')
  jq -e '.decision == "block" and (.reason | contains("Unfinished work"))' <<<"$out" >/dev/null && [ "$(cat "$FD/reply-mark")" = u1 ] \
    || fail "the unfinished-work refusal did not mark turn u1 in reply-mark (reply: I still need to file #7.): $out"
  out=$(again "$LINE")
  jq -e '.decision == "block" and (.reason | contains("filed as #<n>"))' <<<"$out" >/dev/null \
    || fail "a plugin problem with no issue number passed after an unfinished-work refusal marked the turn (reply: $LINE): $out"
}

# Bug (#479): "filed as #0" names no issue, yet the stop hook passed it as filed and the start-up list hid its note,
# so a problem never filed was lost. Now the line is refused and its note stays in the unfiled list. And (E1) the note
# kept "#0" in its text, so the line said again with a valid number added a second note and left the #0 one listed.
t_zero() {
  fixture zero "git@github.com:${OWN#https://github.com/}.git"
  out=$(turn u1 "$LINE, filed as #0")
  jq -e '.decision == "block" and (.reason | contains("Not filed: running cards keep"))' <<<"$out" >/dev/null \
    || fail "a plugin problem filed as #0 passed as filed: $out"
  out=$(start); grep -q '^- .*running cards keep .*evidence: ' <<<"$out" || fail "the start-up text hides a note filed as #0: $out"
  out=$(turn u2 "$LINE, filed as #449"); [ -z "$out" ] || fail "the line with a valid issue number was refused: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 0 ] \
    || fail "the line filed as #449 did not remove the #0 note: $(cat "$FD/plugin-bugs.md")"
  out=$(start); ! grep -q 'running cards keep' <<<"$out" || fail "the start-up text lists the note filed as #449 as unfiled: $out"
}

# Bug (R28): a line ending ",filed as #449" (no space) passed the stop hook, but was not known as filed: it was noted
# and listed as unfiled at start-up.
t_nospace() {
  fixture nospace "git@github.com:${OWN#https://github.com/}.git"
  out=$(turn u1 "$LINE,filed as #449"); [ -z "$out" ] || fail "the line ending ',filed as #449' was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" 2>/dev/null || fail "the line ending ',filed as #449' was noted: $(cat "$FD/plugin-bugs.md")"
  out=$(start); ! grep -q 'running cards keep' <<<"$out" || fail "the start-up text lists the note ending ',filed as #449' as unfiled: $out"
}

# Older notes (made in other words, before the form) filed from the start-up list. Bugs: a filed line that only
# shared a note's card and evidence path replaced that note, so a different problem erased it; and a note with no
# card or evidence, filed in the form with "card -, evidence -", stayed listed as unfiled. The start-up list gives
# each note the line that marks it filed, in the form with the note's card and evidence fields (bug #481: they were
# left out, so the line did not say the card and evidence the form asks for); saying it, or the form built from the note's own fields, removes only it.
# A wake refusal there gives the filed form.
t_legacy() {
  local L1='- 2026-11-18T09:54:00Z · card c20261116T101500-alpha-7 · setup never sets linkFromMain, so card c20261116T101500-alpha-7 has no packages; evidence ~/cards/c20261116T101500-alpha-7/test.log. · evidence: ~/cards/c20261116T101500-alpha-7/test.log'
  fixture legacy "git@github.com:${OWN#https://github.com/}.git"
  printf -- '%s\n- 2026-11-18T10:10:00Z · card - · npm ci runs twice · evidence: -\n' "$L1" > "$FD/plugin-bugs.md"
  out=$(turn u1 'Plugin problem (for the conveyor-belt repo): the test log omits the exit status, card c20261116T101500-alpha-7, evidence ~/cards/c20261116T101500-alpha-7/test.log, filed as #450')
  [ -z "$out" ] || fail "a filed plugin problem was refused: $out"
  grep -qxF -- "$L1" "$FD/plugin-bugs.md" && [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 2 ] \
    || fail "a filed line for a different problem with the same card and evidence removed an older note, or was noted: $(cat "$FD/plugin-bugs.md")"
  say=$(start | grep -A1 -xF -- "$L1" | sed -n '2s/^ *//p')
  [ "$say" = 'Plugin problem (for the conveyor-belt repo): setup never sets linkFromMain, so card c20261116T101500-alpha-7 has no packages; evidence ~/cards/c20261116T101500-alpha-7/test.log., card c20261116T101500-alpha-7, evidence ~/cards/c20261116T101500-alpha-7/test.log, filed as #<n>' ] \
    || fail "the start-up text does not give the line that marks the older note filed: $say"
  out=$(turn u2 "${say%<n>}449"$'\nPlugin problem (for the conveyor-belt repo): npm ci runs twice, card -, evidence -, filed as #451')
  [ -z "$out" ] || fail "a filed plugin problem was refused: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 0 ] || fail "a filed line did not remove its older note: $(cat "$FD/plugin-bugs.md")"
  out=$(start); ! grep -q 'WARNING: plugin problems' <<<"$out" || fail "the start-up text lists a filed note as unfiled: $out"
  echo 'Conveyor: alpha: blocked: #7' > "$FD/last-wake.txt"
  out=$(turn u2 '#12 landed.' 'Stop hook feedback: Conveyor: alpha: blocked: #7')
  jq -e '.decision == "block" and (.reason | contains("evidence <path>, filed as #<n>'"'"'")) and (.reason | contains("alone") | not)' <<<"$out" >/dev/null \
    || fail "the wake refusal does not give the filed form in the plugin's repository: $out"
}

# Split host: the Foreman runs in a checkout on the owner's machine and its record, named for the checkout's
# repository, has its main on the belt's host. Bug (#480): plugin_home looked only at that main, not on this
# machine, so the plugin's own repository passed a plugin problem with no issue number.
t_split() {
  fixture split "git@github.com:${OWN#https://github.com/}.git" "${OWN##*/}"
  out=$(turn u1 "$LINE")
  jq -e '.decision == "block" and (.reason | contains("filed as #<n>"))' <<<"$out" >/dev/null \
    || fail "a plugin problem with no issue number passed in the plugin's repository with its belt on another host: $out"
  out=$(start)
  grep -q 'filed as #<n>' <<<"$out" && grep -q '^- .*running cards keep' <<<"$out" \
    || fail "with its belt on another host the start-up text does not say to file the plugin problem and list it: $out"
  # The note saved from a line in the form is listed with the line that files it: that line, not its card and
  # evidence said twice (bug #481 E1: the start-up list appended them again).
  say=$(grep -A1 '^- .*running cards keep' <<<"$out" | sed -n '2s/^ *//p')
  [ "$say" = "$LINE, filed as #<n>" ] || fail "the start-up text does not give the noted line to file: $say"
  out=$(turn u2 "${say%<n>}449"); [ -z "$out" ] || fail "the line the start-up text gives to file was refused: $out"
}

# R57. Bug: an empty folder on this machine at the path of the record's main (on the belt's host) was taken as the
# record's checkout (ledger): its remote did not read, so plugin_home (pylib/foreman/common.py) never tried this
# checkout, the plugin's own, and the stop passed a plugin problem with no issue number.
t_splitempty() {
  fixture splitempty "git@github.com:${OWN#https://github.com/}.git" "${OWN##*/}"
  mkdir -p "$T/far/${OWN##*/}" || fail "the empty folder was not made"
  out=$(turn u1 "$LINE")
  jq -e '.decision == "block" and (.reason | contains("filed as #<n>"))' <<<"$out" >/dev/null \
    || fail "a plugin problem with no issue number passed in the plugin's repository, its record's main an empty local folder ($(jq -c . "$XDG_CONFIG_HOME/conveyor/host.json")): $out"
}

# D2: in another project the same line with no number passes, as before, and the owner files it: the start-up text
# lists no entry and does not tell the Foreman to file it.
t_other() {
  fixture other https://github.com/example/alpha
  out=$(turn u1 "$LINE"); [ -z "$out" ] || fail "a plugin problem with no issue number was refused in another project: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 1 ] || fail "the plugin problem was not noted: $(cat "$FD/plugin-bugs.md" 2>&1)"
  out=$(start)
  grep -q 'only they can fix or file it' <<<"$out" && ! grep -q 'filed as #<n>\|running cards keep' <<<"$out" \
    || fail "in another project the start-up text does not leave the plugin problem to the owner: $out"
  # Bug (#2693): here too a filed problem stayed in the notes, so /units counted it; the Foreman's line that names the
  # issue the owner filed removes the note.
  out=$(turn u2 "$LINE, filed as #449"); [ -z "$out" ] || fail "a filed plugin problem was refused in another project: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 0 ] || fail "in another project the reply '$LINE, filed as #449' did not remove its note: $(cat "$FD/plugin-bugs.md")"
}

# Bug (#2693): every plugin-problem line was noted, filed or not, and nothing removed a note, so /units showed 7
# plugin problems that were all filed. D1: a filed line adds no note. D3: a filed line for another card, or another
# command on the same card, removes no note. D2: the filed line of the noted card and command removes the note, the
# header stays and /units prints no pluginbugs line. Two CLI runs of the /units fetch (the note counted, then gone),
# as only the fetch prints that line.
t_filedleaves() {
  fixture filedleaves https://github.com/example/alpha
  local pre='Plugin problem (for the conveyor-belt repo):' fetch=$SRC/../../hooks/units-fetch.sh
  out=$(turn u1 "$pre setup fails twice, it should pass once, card c20261118T045400-alpha-7, evidence -, filed as #12")
  [ -z "$out" ] || fail "a filed plugin problem was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" 2>/dev/null || fail "the line filed as #12 was noted: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u2 "$LINE"); [ -z "$out" ] || fail "an unfiled plugin problem was refused in another project: $out"
  note=$(grep '^- ' "$FD/plugin-bugs.md")
  [ "$(grep -c '^- ' <<<"$note")" = 1 ] || fail "the reply '$LINE' was not noted once: $(cat "$FD/plugin-bugs.md" 2>&1)"
  [ "$( (cd "$M" && bash "$fetch") | grep -c "^pluginbugs"$'\t1\t')" = 1 ] || fail "the /units fetch does not count the unfiled note"
  out=$(turn u3 "${LINE/c20261118T045400-alpha-7,/c20261118T045400-alpha-8,}, filed as #12"$'\n'"$pre the lock stays held, card c20261118T045400-alpha-7, evidence -, filed as #13")
  [ -z "$out" ] || fail "filed plugin problems were refused: $out"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$note" ] || fail "a filed line for another card or command removed or added a note: $(cat "$FD/plugin-bugs.md")"
  # Bug (#2693 review F3): u4 ran with one note left, so a filed line that cleared every note passed. A note of another
  # command on the same card is beside the matching one now, and it stays.
  local other="$pre the lock stays held, card c20261118T045400-alpha-7, evidence -"
  out=$(turn u3b "$other"); [ -z "$out" ] || fail "the unfiled plugin problem '$other' was refused: $out"
  keep=$(grep '^- .* · the lock stays held, ' "$FD/plugin-bugs.md")
  [ -n "$keep" ] && [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 2 ] || fail "the reply '$other' was not noted beside the first note: $(cat "$FD/plugin-bugs.md")"
  # Bug (review E1): the file was replaced by a new one, so a 0600 plugin-bugs.md became 0644 under umask 022.
  chmod 600 "$FD/plugin-bugs.md" || fail "the notes file was not made 0600"
  out=$(umask 022; turn u4 "$pre Running cards keep the old engine code , after a restart too, card c20261118T045400-alpha-7, evidence -, filed as #12")
  [ -z "$out" ] || fail "a filed plugin problem was refused: $out"
  [ "$(ls -l "$FD/plugin-bugs.md" | cut -c1-10)" = -rw------- ] || fail "removing a filed note changed the mode of plugin-bugs.md: $(ls -l "$FD/plugin-bugs.md")"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$keep" ] \
    || fail "the filed line of 'running cards keep' did not remove its note alone, so the note of '$other' went too or the first stayed: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u5 "$other, filed as #13"); [ -z "$out" ] || fail "the filed plugin problem '$other, filed as #13' was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" && grep -qxF '# Plugin problems the Foreman noted (for the conveyor-belt repo)' "$FD/plugin-bugs.md" \
    || fail "the filed line of the same card and command did not remove its note, or the header went: $(cat "$FD/plugin-bugs.md")"
  out=$( (cd "$M" && bash "$fetch") | grep '^pluginbugs')
  [ -z "$out" ] || fail "the /units fetch still counts plugin problems after the last was filed: $out"
}

# Bug (#1350): a line with no card id got its first issue number as its note's card, so the Board's report hid that
# number as <card> and showed the other. Only a card id goes in the card field; the text keeps both numbers.
t_issuecard() {
  fixture issuecard https://github.com/example/alpha
  reply='Plugin problem (for the conveyor-belt repo): the fix seems to still cover them, see #12 and #13, evidence ~/cards/x.log'
  out=$(turn u1 "$reply")
  [ -z "$out" ] || fail "the reply '$reply' was refused: $out"
  grep -qE '^- [^ ]+ · card - · the fix seems to still cover them, see #12 and #13, evidence ~/cards/x\.log · evidence: ' "$FD/plugin-bugs.md" \
    || fail "for the reply '$reply' the note's card field is not - or its text lost an issue number: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bugs caught: the note's card was the first card-shaped word of the line, so an evidence file named before the card
# field gave c...-alpha-7.err, and the Board then blanked that file name to <card> and left the bare card id; and the
# first "card <id>" words, so a description that compares another card ("compare card c...-alpha-6") gave that card.
t_cardfield() {
  fixture cardfield https://github.com/example/alpha
  line='Plugin problem (for the conveyor-belt repo): compare card c20261118T045400-alpha-6 with ~/cards/c20261118T045400-alpha-7.err, the card never ends, card c20261118T045400-alpha-7, evidence ~/cards/x.log'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card c20261118T045400-alpha-7 · ' "$FD/plugin-bugs.md" \
    || fail "for the plugin problem '$line' the note's card is not c20261118T045400-alpha-7: $(cat "$FD/plugin-bugs.md" 2>&1)"
  # Bug caught: a card field of "-" (no card) was passed over as no field, so the card the description compares was taken.
  line='Plugin problem (for the conveyor-belt repo): compare card c20261118T045400-alpha-6, status shows the wrong count, status should show one card, card -, evidence -'
  out=$(turn u2 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card - · compare card c20261118T045400-alpha-6, status shows the wrong count' "$FD/plugin-bugs.md" \
    || fail "for the plugin problem '$line' the note's card is not -: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bug (#1357): the refusal of a [likely] line was fooled by deleting the tag, which left an unmarked guess in the
# report. A line may carry "cause not checked: <text>" before its card and evidence: it passes and is noted whole, with
# its card and evidence fields read from the rest of the line (not from the cause).
t_cause() {
  fixture cause https://github.com/example/alpha
  line='Plugin problem (for the conveyor-belt repo): control release 1345 leaves card 1345 held, it should start, cause not checked: the open range, see ~/other/x.log, still covers it, card c20261118T045400-alpha-7, evidence ~/cards/x.log'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' with a cause not checked part was refused: $out"
  grep -qE '^- [^ ]+ · card c20261118T045400-alpha-7 · control release 1345 leaves card 1345 held, it should start, cause not checked: the open range, see ~/other/x\.log, still covers it, card c20261118T045400-alpha-7, evidence ~/cards/x\.log · evidence: ~/cards/x\.log$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' was not noted with its cause part, card and evidence: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bug (#1357): a line with [likely] and no cause part was refused. It passes, and its note has the tagged text in a
# "cause not checked:" part before the card, with no [likely] left in the note.
t_guess() {
  fixture guess https://github.com/example/alpha
  line='Plugin problem (for the conveyor-belt repo): control release 1345 leaves card 1345 held in foreman status, it should be started, card c20261118T045400-alpha-7, evidence ~/cards/x.log; the open range seems to still cover it [likely]'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' with [likely] was refused: $out"
  grep -qE '^- [^ ]+ · card c20261118T045400-alpha-7 · control release 1345 leaves card 1345 held in foreman status, it should be started, cause not checked: the open range seems to still cover it, card c20261118T045400-alpha-7, evidence ~/cards/x\.log · evidence: ~/cards/x\.log$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' was not noted with its tagged text in a cause not checked part: $(cat "$FD/plugin-bugs.md" 2>&1)"
  out=$(turn u2 "$line"); [ -z "$out" ] || fail "the same plugin problem '$line' said again was refused: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 1 ] || fail "the same plugin problem '$line' said again was noted twice: $(cat "$FD/plugin-bugs.md")"
}

# Bug (review of #1357): a cause with the words ", card lookups use old data" was cut there, as if they began the card
# field, and the rest of the guess went to the report as fact. Only a card id or an evidence path ends the cause.
t_causewords() {
  fixture causewords https://github.com/example/alpha
  line='Plugin problem (for the conveyor-belt repo): setup fails, it should pass, cause not checked: the cache is stale, card lookups use old data, evidence the log, card c20261118T045400-alpha-7, evidence ~/cards/x.log'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card c20261118T045400-alpha-7 · setup fails, it should pass, cause not checked: the cache is stale, card lookups use old data, evidence the log, card c20261118T045400-alpha-7, evidence ~/cards/x\.log · evidence: ~/cards/x\.log$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' did not keep the words of its cause in the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
  line='Plugin problem (for the conveyor-belt repo): setup fails, it should pass, card lookups use old data [likely], card c20261118T045400-alpha-8, evidence ~/cards/y.log'
  out=$(turn u2 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE ' · setup fails, it should pass, cause not checked: card lookups use old data, card c20261118T045400-alpha-8, evidence ~/cards/y\.log · evidence: ~/cards/y\.log$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line': a tagged clause that starts with 'card' was not moved to the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bug (#1405): a guess with a comma before its [likely] tag kept its first part as fact: only the clause holding the
# tag moved, so 'the cache, maybe, is stale [likely]' gave 'the cache, maybe, cause not checked: is stale'. A tagged
# clause with no subject, or a one-word aside, goes on the clause before it, so the whole guess moves.
t_guesscomma() {
  fixture guesscomma https://github.com/example/alpha
  local out line='Plugin problem (for the conveyor-belt repo): the cache, maybe, is stale [likely], card c20260101T000000-x'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card c20260101T000000-x · cause not checked: the cache, maybe, is stale, card c20260101T000000-x · evidence: -$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' did not have the whole guess moved into the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
  # Bug (#1405 review): a one-word guess that is no hedge word took the clause before it, the expected result, too.
  line='Plugin problem (for the conveyor-belt repo): setup fails, it should pass, timeout [likely], card -, evidence -'
  out=$(turn u2 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card - · setup fails, it should pass, cause not checked: timeout, card -, evidence - · evidence: -$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' had a clause that is not part of the one-word guess moved into the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bug (review of #1357): a [likely] tag at the end of the line, after the evidence, put the evidence path in the cause
# part and left the claim outside it. The tag marks the text before the card and evidence fields, so that goes into it.
t_guessend() {
  fixture guessend https://github.com/example/alpha
  out=$(turn u1 "$LINE [likely]"); [ -z "$out" ] || fail "the plugin problem '$LINE [likely]' was refused: $out"
  grep -qE '^- [^ ]+ · card c20261118T045400-alpha-7 · cause not checked: running cards keep the old engine code, card c20261118T045400-alpha-7, evidence ~/cards/c20261118T045400-alpha-7\.err · evidence: ~/cards/c20261118T045400-alpha-7\.err$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$LINE [likely]' was not noted with its claim in the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
  # Bug (#2693 review E3): the note's command starts with "cause not checked:", so the filed line, whose command does
  # not, left the note in /units.
  out=$(turn u2 "$LINE, filed as #449"); [ -z "$out" ] || fail "the plugin problem '$LINE, filed as #449' was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" || fail "the reply '$LINE, filed as #449' did not remove the note of '$LINE [likely]': $(cat "$FD/plugin-bugs.md")"
  # Bug (#2693 review F2): a [likely] tag on the first clause moved it behind the next clause ("it should pass, cause
  # not checked: setup fails"), so the note did not start with the command ("setup fails") and the filed line left it.
  # The note now starts with the command, and its cause part starts with it too.
  local pre='Plugin problem (for the conveyor-belt repo):'
  out=$(turn u3 "$pre setup fails [likely], it should pass, card -, evidence -"); [ -z "$out" ] || fail "the tagged plugin problem was refused: $out"
  grep -q '^- .* · card - · setup fails, it should pass, cause not checked: setup fails, card -, evidence - · ' "$FD/plugin-bugs.md" \
    || fail "the reply 'setup fails [likely], it should pass, card -, evidence -' was not noted with its command first and in the cause part: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u4 "$pre setup fails, it should pass, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" \
    || fail "the reply 'setup fails, it should pass, card -, evidence -, filed as #12' did not remove the note of 'setup fails [likely], it should pass, card -, evidence -': $(cat "$FD/plugin-bugs.md")"
  # Bug (review E2 of the F2 fix): the note matched only a filed line that said its second clause again, so a filed
  # line for the same command in other words ("exits with status 1, it should finish") left the note in /units.
  out=$(turn u4b "$pre setup fails [likely], it should pass, card -, evidence -"); [ -z "$out" ] || fail "the tagged plugin problem was refused: $out"
  out=$(turn u4c "$pre setup fails, exits with status 1, it should finish, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" \
    || fail "the reply 'setup fails, exits with status 1, it should finish, card -, evidence -, filed as #12' did not remove the note of 'setup fails [likely], it should pass, card -, evidence -': $(cat "$FD/plugin-bugs.md")"
  # Bug: a tag on the command put the whole text before the fields in the cause part, so a checked observation showed
  # as a cause not checked, and its log path was not read as the evidence (evidence: -).
  out=$(turn u4d "$pre setup fails [likely], the log ~/cards/x.log confirms exit status 1, it should pass, card -, evidence -"); [ -z "$out" ] || fail "the tagged plugin problem was refused: $out"
  grep -q '^- .* · card - · setup fails, the log ~/cards/x\.log confirms exit status 1, it should pass, cause not checked: setup fails, card -, evidence - · evidence: ~/cards/x\.log$' "$FD/plugin-bugs.md" \
    || fail "the reply 'setup fails [likely], the log ~/cards/x.log confirms exit status 1, ...' put the checked observation in the cause part or lost its evidence: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u4e "$pre setup fails, it should pass, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  # Bug (review E1 of the F2 fix): any note whose cause part started with the filed command matched, so filing
  # 'npm ci runs twice' erased the unfiled 'setup fails' note that only names it as its unchecked cause.
  out=$(turn u5 "$pre setup fails, it should pass, cause not checked: npm ci runs twice, card -, evidence -"); [ -z "$out" ] || fail "the plugin problem with a cause part was refused: $out"
  out=$(turn u6 "$pre npm ci runs twice, card -, evidence -, filed as #451"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  grep -q '^- .* · setup fails, it should pass, cause not checked: npm ci runs twice, ' "$FD/plugin-bugs.md" \
    || fail "the reply 'npm ci runs twice, card -, evidence -, filed as #451' removed the note of 'setup fails' whose unchecked cause it names: $(cat "$FD/plugin-bugs.md")"
}

# Bug (#2693 review F1): a note's command was compared in lower case, so filing 'git -c' removed the note of 'git -C',
# another Git option on the same card, and that unfiled problem was lost from the file and from /units.
t_filedcase() {
  fixture filedcase https://github.com/example/alpha
  local pre='Plugin problem (for the conveyor-belt repo):'
  out=$(turn u1 "$pre git -C fails, it should pass, card -, evidence -"$'\n'"$pre git -c fails, it should pass, card -, evidence -")
  [ -z "$out" ] || fail "the unfiled plugin problems were refused: $out"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 2 ] || fail "the 'git -C' and 'git -c' lines were not noted apart: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u2 "$pre git -c fails, it should pass, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  grep -q '^- .* · git -C fails, ' "$FD/plugin-bugs.md" &&[ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 1 ] \
    || fail "the reply 'git -c fails, ..., filed as #12' removed the note of 'git -C' or kept its own: $(cat "$FD/plugin-bugs.md")"
}

# Bug (#2693 review F2): the hook before that card saved 'setup fails [likely], it should pass' with its command moved
# behind the next clause ('it should pass, cause not checked: setup fails'), so filing 'setup fails' left that note in
# /units. The note of another problem whose unchecked cause is 'setup fails' stays.
t_filedmoved() {
  fixture filedmoved https://github.com/example/alpha
  local pre='Plugin problem (for the conveyor-belt repo):'
  local keep='- 2026-11-20T09:10:00Z · card - · git push fails, cause not checked: setup fails · evidence: -'
  printf '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n%s\n%s\n%s\n' \
    '- 2026-11-20T09:00:00Z · card - · it should pass, cause not checked: setup fails · evidence: -' "$keep" \
    '- 2026-11-20T09:20:00Z · card - · setup fails, it should pass, cause not checked: npm ci runs twice, card -, evidence - · evidence: -' > "$FD/plugin-bugs.md"
  local before; before=$(cat "$FD/plugin-bugs.md")
  # Bug (review E1 of this fix): the filed line's own cause part counted as its clauses, so filing 'npm ci runs twice'
  # with 'setup fails' in its unchecked cause erased the unfiled 'setup fails' note that names it only as its cause.
  out=$(turn u0 "$pre npm ci runs twice, install repeats during setup, it should run once, cause not checked: the first run exits early, setup fails, card -, evidence -, filed as #451")
  [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  [ "$(cat "$FD/plugin-bugs.md")" = "$before" ] \
    || fail "the reply 'npm ci runs twice, ..., cause not checked: the first run exits early, setup fails, ..., filed as #451' removed a note of another problem: $(cat "$FD/plugin-bugs.md")"
  out=$(turn u1 "$pre setup fails, it should pass, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$keep" ] \
    || fail "the reply 'setup fails, it should pass, card -, evidence -, filed as #12' did not remove the older note 'it should pass, cause not checked: setup fails' alone: $(cat "$FD/plugin-bugs.md")"
  # Bug: the older note matched only a filed line that said each of its clauses again, so a filed line that says the
  # expected result in other words ("it should finish") left it in /units.
  printf '%s\n' '- 2026-11-20T09:30:00Z · card - · exits with status 1, it should pass, cause not checked: setup fails, card -, evidence - · evidence: -' >> "$FD/plugin-bugs.md"
  out=$(turn u2 "$pre setup fails, exits with status 1, it should finish, card -, evidence -, filed as #12"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$keep" ] \
    || fail "the reply 'setup fails, exits with status 1, it should finish, card -, evidence -, filed as #12' did not remove the older note 'exits with status 1, it should pass, cause not checked: setup fails' alone: $(cat "$FD/plugin-bugs.md")"
  # Bug (review F1 of that fix): only the note's first clause was compared, so filing 'npm ci runs twice' with 'setup
  # fails' among its clauses erased the unfiled note of another problem that saw exit status 2, not status 1.
  local other='- 2026-11-20T09:40:00Z · card - · setup fails, exits with status 2, it should pass, cause not checked: npm ci runs twice, card -, evidence - · evidence: -'
  printf '%s\n' "$other" >> "$FD/plugin-bugs.md"
  out=$(turn u3 "$pre npm ci runs twice, setup fails, exits with status 1, it should run once, card -, evidence -, filed as #451"); [ -z "$out" ] || fail "the filed plugin problem was refused: $out"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$keep"$'\n'"$other" ] \
    || fail "the reply 'npm ci runs twice, setup fails, exits with status 1, it should run once, card -, evidence -, filed as #451' removed the note of the status-2 problem: $(cat "$FD/plugin-bugs.md")"
}

# Bug (#2693 review F4, F5): a note that already held "filed as #<n>" (the hook saved filed lines before #2693) was
# never removed, even when the Foreman filed it again, so /units counted it for ever. Filing it again removes it; the
# unfiled note of another problem stays and is the one counted.
t_filedrow() {
  fixture filedrow https://github.com/example/alpha
  local pre='Plugin problem (for the conveyor-belt repo):' fetch=$SRC/../../hooks/units-fetch.sh
  local keep='- 2026-11-12T09:05:00Z · card - · No built-in price for claude-new-8: it is not priced · evidence: -'
  printf '%s\n- 2026-11-20T09:20:00Z · card - · running cards keep the old engine code, filed as #449 · evidence: -\n%s\n- 2026-11-12T09:10:00Z · card - · No built-in price for claude-new-7: it is not priced, filed as #21 · evidence: -\n' \
    '# Plugin problems the Foreman noted (for the conveyor-belt repo)' "$keep" > "$FD/plugin-bugs.md"
  out=$(turn u1 "$pre running cards keep the old engine code, card -, evidence -, filed as #449"$'\n'"$pre No built-in price for claude-new-7: it is not priced, card -, evidence -, filed as #21")
  [ -z "$out" ] || fail "the filed plugin problems were refused: $out"
  [ "$(grep '^- ' "$FD/plugin-bugs.md")" = "$keep" ] \
    || fail "filing 'running cards keep the old engine code' as #449 and 'No built-in price for claude-new-7' as #21 again did not remove their filed rows alone: $(cat "$FD/plugin-bugs.md")"
  [ "$( (cd "$M" && bash "$fetch") | grep -c "^pluginbugs"$'\t1\t')" = 1 ] || fail "the /units fetch does not count only the one unfiled note"
}

# Bug (review of #1357): with empty fields ("card -, evidence -") a [likely] tag at the end took "evidence -" for the
# claim: the note had "cause not checked: evidence -" and the claim stayed outside it. "-" is a field's empty value.
t_guessempty() {
  fixture guessempty https://github.com/example/alpha
  line='Plugin problem (for the conveyor-belt repo): running cards keep the old engine code, card -, evidence - [likely]'
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE '^- [^ ]+ · card - · cause not checked: running cards keep the old engine code, card -, evidence - · evidence: -$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' was not noted with its claim in the cause part: $(cat "$FD/plugin-bugs.md" 2>&1)"
  line='Plugin problem (for the conveyor-belt repo): setup fails, it should pass, cause not checked: the cache is stale, card -, evidence -'
  out=$(turn u2 "$line"); [ -z "$out" ] || fail "the plugin problem '$line' was refused: $out"
  grep -qE ' · setup fails, it should pass, cause not checked: the cache is stale, card -, evidence - · evidence: -$' "$FD/plugin-bugs.md" \
    || fail "the plugin problem '$line' did not keep its cause part before the empty fields: $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# Bug (#1357): in the plugin's own repository a [likely] clause before "filed as #<n>" passes as a filed line, so
# (#2693) it adds no note.
t_guesshome() {
  fixture guesshome "git@github.com:${OWN#https://github.com/}.git"
  line="$LINE, filed as #449"; line=${line/, card /, the lock seems stale [likely], card }
  out=$(turn u1 "$line"); [ -z "$out" ] || fail "the filed plugin problem '$line' with [likely] was refused: $out"
  ! grep -q '^- ' "$FD/plugin-bugs.md" 2>/dev/null || fail "the filed plugin problem '$line' was noted: $(cat "$FD/plugin-bugs.md")"
}

# Bug (#1352): the start text asked for "what you saw", so a guess fitted the form. It asks for the command, what it
# did and what was expected, in the plugin's own repository and in any other project.
form_check() {
  local own=$1
  fixture "form$own" "$([ "$own" = home ] && echo "git@github.com:${OWN#https://github.com/}.git" || echo https://github.com/example/alpha)"
  out=$(start)
  grep -qF 'Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card <card>, evidence <path>' <<<"$out" \
    || fail "the start text in the $own project has no form with the command, what it did and what was expected: $out"
}
t_formhome() { form_check home; }
t_formother() { form_check other; }

# Bug (#1481): the stop hook appended a note without noprice.lock, so a Board Dismiss (read, edit, replace under that
# lock) that read the file before the append and replaced it after lost the note. Here the lock is held, as a Dismiss
# holds it, over a notes file that already has a note (the only file a Dismiss opens): the new note must wait for the
# lock, so the file keeps its one note until the lock is freed. A real wait on a held lock, as a direct check cannot
# show the hook waits. The hook runs with descriptor 8 closed, so this shell alone holds the lock and closing it here
# frees it for the hook.
t_locked() {
  fixture locked https://github.com/example/alpha
  printf -- '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n- 2026-11-18T09:54:00Z · card - · setup never sets linkFromMain · evidence: -\n' > "$FD/plugin-bugs.md"
  exec 8>>"$FD/noprice.lock"; flock 8
  turn u1 "$LINE" 8>&- >/dev/null & p=$!
  sleep 1  # sleep: the hook must stay blocked on the held lock; no event marks "still waiting", so time must pass
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 1 ] || fail "a note was written while noprice.lock was held, for the reply '$LINE': $(cat "$FD/plugin-bugs.md")"
  exec 8>&-
  wait "$p" || fail "the stop hook exited with an error (status $?) after noprice.lock was freed, for the reply '$LINE'"
  [ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 2 ] && grep -q ' · running cards keep the old engine code, ' "$FD/plugin-bugs.md" \
    || fail "the note was not added after noprice.lock was freed, for the reply '$LINE': $(cat "$FD/plugin-bugs.md" 2>&1)"
}

# A reply with no plugin problem writes no note, so it does not queue on noprice.lock behind a Dismiss: with the lock
# held the hook still ends. A real wait for the hook's end, as a direct check cannot show it did not block on the lock.
t_unlocked() {
  fixture unlocked https://github.com/example/alpha
  exec 8>>"$FD/noprice.lock"; flock 8
  turn u1 "Idle." 8>&- >/dev/null & p=$!
  for _ in $(seq 100); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done  # sleep: polls for the hook's end, up to 10 s
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; fail "a reply with no plugin problem waited for noprice.lock, for the reply 'Idle.'"; fi
  exec 8>&-
  wait "$p" || fail "the stop hook exited with an error (status $?) while noprice.lock was held, for the reply 'Idle.'"
}

# The default list is every t_ function in this file: a hand-kept list left t_split out (bug #558).
cases=$(declare -F | sed -n 's/^declare -f t_//p')
SEL=${CONVEYOR_SHELL_TEST_CASE:-$cases}; SEL=${SEL//,/ }
for c in $SEL; do declare -F "t_$c" >/dev/null || { echo "unknown case $c" >&2; exit 2; }; done
rc=0; pids=()
for c in $SEL; do (CASE=$c; "t_$c" && echo "ok plugin-problem-$c") & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || rc=1; done
exit "$rc"
