#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: an issue filed by a Foreman's command starts held, through the filing hooks (foreman/foreman.sh filing
# and filed) on this engine's control record, however the command printed what it filed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# One main with #4 open, Queue, and a filer's hooks on it: the research lane's (CONVEYOR_LANE=research), so no Foreman
# claim is needed, with a host file of their own whose one record "r" is the main (the stub's links name o/r). The
# hooks reach the record through this engine (CONVEYOR_FOREMAN_ASK), with the engine's own config folder: each ask
# (`control ...`) is commands/control.sh run in the engine that engine_once (lib.sh) loads once for the case, less
# the libraries that load has (those commands/run.sh loads), in place of a new conveyor.sh start per ask.
# hook <filing|filed> <command> [stdout]: one hook call, as Claude Code makes it for a Bash call.
filedsetup() {
  local ask
  setup "[$(issue 4 2000-01-01T00:00:00Z P2)]"; C=$ST/control.json; echo : > "$STUB/build"; touch "$STUB/list-filed"
  FC=$T/$CASE/filer-config; mkdir -p "$FC/conveyor" "$T/$CASE/filer/lane"
  jq -cn --arg m "$R" '{records: [{repo: "r", main: $m}]}' > "$FC/conveyor/host.json"
  IFS= read -r -d '' ask << 'EOF' || :
set -- $CONVEYOR_CMD
[ "$1" = control ] || { echo "the filing hooks' ask runs control alone, not: $CONVEYOR_CMD" >&2; exit 2; }
# What conveyor.sh's start makes for control (lib/records.sh), which the load, made as state-dir, does not.
mkdir -p "${STATE%/*}" "$CARDS" && : >> "$STATE" && : >> "$RETRIED" || exit 1
eval "$(grep -vxF -f <(grep '^\. "\$HERE/lib/' "$HERE/commands/run.sh") "$HERE/commands/control.sh")"
EOF
  printf -v ASKE '%s\nR=%q T=%q CASE=%q SRC=%q\ncd "$CONVEYOR_MAIN" && XDG_CONFIG_HOME=%q CONVEYOR_CARDS=%q engine_once %q' \
    "$(declare -f engine_once)" "$R" "$T" "$CASE" "$SRC" "$XDG_CONFIG_HOME" "$T/$CASE/cards" "$ask"
  hook() {
    jq -cn --arg e "$1" --arg c "$2" --arg o "${3:-}" '{hook_event_name: (if $e == "filing" then "PreToolUse" else "PostToolUse" end), session_id: "s1",
      tool_use_id: "t1", tool_input: {command: $c}} + (if $e == "filed" then {tool_response: {stdout: $o, stderr: ""}} else {} end)' \
      | (cd "$R" && XDG_CONFIG_HOME=$FC CONVEYOR_MAIN=$R CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$T/$CASE/filer/lane CONVEYOR_FOREMAN_ASK=$ASKE \
        bash "$SRC/foreman/foreman.sh" "$1")
  }
}
# Issue 761: the output of a filing names the new issue's number and no link (as `gh issue create ... | grep -oE
# '[0-9]+$'` printed it; the filing hook now reads one plain command, so the output is given to filed as it is here).
# Bug: filed held only the issues the output links, so it held none, set new issues back to the queue, and the loop
# picked the issue before the owner's yes. The issue is a follow-up, which the loop's own hold of new issues (adopted())
# passes over, so only filed's Queue (control start queue filed) can hold it: here it is held once filed has run, and
# the loop picks #4 alone.
t_filedbare() {
  filedsetup
  cmd='gh issue create --title example --body-file body.md --label conveyor-followup'
  out=$(hook filing "$cmd"); [ -z "$out" ] && [ "$(jq -r .start "$C")" = held ] || fail "filing did not set new issues held: $out $(cat "$C")"
  n=$(gh issue create --title example --body example --label conveyor-followup | grep -oE '[0-9]+$') || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$n"$'\n')
  jq -e --argjson n "$n" '.start == "queue" and (.held | index($n))' "$C" >/dev/null || fail "the issue filed (#$n) is not held after filed: $(cat "$C")"
  # Bug (#1234): with no link in the output filed said nothing, so when the Queue's own hold failed (a record's older
  # engine, a stale held list), the Foreman never learned the issue was unheld and the loop built it.
  jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue.*control hold")' <<<"$out" >/dev/null \
    || fail "filed did not tell the Foreman that the output links no issue (command: $cmd, output: $n): $out"
  # The real loop, not a check of the record: only a pick shows the follow-up is not built, as the pick applies its own
  # rules to the open issues it reads (adopted() and upnext.jq, which leave a follow-up eligible), not only the held list.
  loop run >/dev/null 2>&1; [ "$(st 'select(.step == "picked") | .issue' | tr '\n' ' ')" = "4 " ] || fail "picks after the filing: $(st 'select(.step == "picked") | .issue')"
}
# Bug caught: filing passed over a record that already started new issues held (the owner's Held), so no Queue of
# filed's held what the command filed there; with no link in the output, filed held nothing, and the follow-up, which
# the loop's own hold (adopted()) passes over, was built before the owner's yes. filed now holds every issue opened
# there since the filing began, and leaves an engine follow-up opened before it as it was.
t_filedkept() {
  filedsetup
  jq -c '.start = "held" | .startHeld = [{from: 4, to: null}]' "$C" > "$C.new" && mv "$C.new" "$C" || fail "the record could not be set held"
  jq -cn '{number: 100101, title: "f", body: "f", milestone: null, createdAt: "2026-05-01T00:00:00Z", labels: [{name: "conveyor-followup"}]}' >> "$STUB/filed"
  cmd='gh issue create --title example --body-file body.md --label conveyor-followup'
  # The filing begins 2026-06-01T00:00:00Z, after the engine's follow-up and before the stub's date for what it files.
  out=$(CONVEYOR_NOW=1780272000 hook filing "$cmd"); [ -z "$out" ] || fail "filing in a held record printed: $out (command: $cmd)"
  n=$(gh issue create --title example --body example --label conveyor-followup | grep -oE '[0-9]+$') || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$n"$'\n')
  jq -e --argjson n "$n" '.start == "held" and (.held | index($n)) and (.held | index(100101) | not)' "$C" >/dev/null \
    || fail "after filed (command: $cmd, output: $n), #$n is not held, #100101 is, or the record no longer starts held: $(cat "$C") $out"
  ! compgen -G "$FC/conveyor/filing/kept-*" >/dev/null || fail "filed left the filing's list of held records: $(ls "$FC/conveyor/filing")"
}
# filedmid <command>: the pick while the filing runs, between its filing hook and its filed hook: #4 is held by the
# owner, and the command has filed a follow-up (#$n) that GitHub lists already, so the dry pick reads both.
# Bug caught: the loop's own hold (adopted()) passed over a follow-up, and filed held it only once the command ended,
# so a pick in that time took it before the owner's yes. Now filing marks the record (control filing on) and sets new
# issues held, and the pick holds it; filed then takes the mark off, and the follow-up stays held.
filedmid() {
  loop control hold 4 >/dev/null || fail "hold 4 was refused"
  # Held as well as marked while the command runs: filed's Queue holds the follow-up even when the record stayed in
  # Queue, so only this check catches a filing that marks a listed record and passes over setting it held.
  out=$(hook filing "$1"); [ -z "$out" ] && jq -e '(.filing | numbers) and .start == "held"' "$C" >/dev/null \
    || fail "filing (command: $1) did not mark the record or set new issues held: $out $(cat "$C")"
  n=$(gh issue create --title example --body example --label conveyor-followup | grep -oE '[0-9]+$') || fail "the stub filed no issue"
  printf '[%s,%s]' "$(issue 4 2000-01-01T00:00:00Z P2)" "$(issue "$n" 2026-06-01T00:00:00Z P2 conveyor-followup)" > "$STUB/mid.json"
  p=$(loop pick --dry --issues "$STUB/mid.json" --state "$ST" 2>&1); [ -z "$p" ] || fail "a pick while the command (command: $1) ran took the follow-up #$n: $p"
  out=$(hook filed "$1" "$n"$'\n')
  jq -e --argjson n "$n" '.filing == null and (.held | index($n))' "$C" >/dev/null || fail "after filed (command: $1, output: $n) the mark stays or #$n is not held: $(cat "$C") $out"
}
# The owner's Held: the record already starts new issues held, which filing leaves as it is.
t_filedmidkept() {
  filedsetup
  jq -c '.start = "held" | .startHeld = [{from: 4, to: null}]' "$C" > "$C.new" && mv "$C.new" "$C" || fail "the record could not be set held"
  filedmid 'gh issue create --title example --body-file body.md --label conveyor-followup'
  [ "$(jq -r .start "$C")" = held ] || fail "filed set the owner's Held back to the queue: $(cat "$C")"
}
# Queue: filing sets new issues held, and filed sets them back.
t_filedmidqueue() {
  filedsetup
  filedmid 'gh issue create --title example --body-file body.md --label conveyor-followup'
  [ "$(jq -r .start "$C")" = queue ] || fail "filed did not set new issues back to the queue: $(cat "$C")"
}
# A Queue that failed left the record listed in the filings' held list, and the owner then took its mark off and set
# Queue by hand, as filed's block tells. Bug caught: filing passed over a listed record, so the next command ran with
# the record in Queue and no mark, and the loop could pick the follow-up it filed. Now filing marks it and sets it held.
t_filedmidstale() {
  filedsetup
  mkdir -p "$FC/conveyor/filing" && echo r > "$FC/conveyor/filing/held" || fail "the held list could not be written"
  filedmid 'gh issue create --title example --body-file body.md --label conveyor-followup'
  [ "$(jq -r .start "$C")" = queue ] && [ ! -s "$FC/conveyor/filing/held" ] || fail "filed did not set the listed record back to the queue: $(cat "$C") $(cat "$FC/conveyor/filing/held")"
}
# A record pinned to an engine before the mark answers `control filing on` with a usage error (2), as here.
# Bug caught: filing took that error as a mark set and ran the command, so that record's loop, which passes over a
# follow-up, could pick one the command filed before the owner's yes. Now the command is refused, and the record
# starts new issues in the queue again.
t_filedoldengine() {
  filedsetup
  ASKE="[ \"\$CONVEYOR_CMD\" != 'control filing on' ] || { echo 'usage: conveyor.sh control [pause]' >&2; exit 2; }; $ASKE"
  cmd='gh issue create --title example --body-file body.md --label conveyor-followup'
  out=$(hook filing "$cmd")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("r \\(record main [^:]*: its engine has no control filing"))' <<<"$out" >/dev/null \
    || fail "filing (command: $cmd) ran the command in a record whose engine has no mark: $out"
  jq -e '.start == "queue" and .filing == null' "$C" >/dev/null || fail "the refused filing (command: $cmd) left the record set: $(cat "$C")"
}
# Bug (#1234): one issue link in the output made filed take every issue of the command as linked, so a second
# `gh issue create` of the same command, printed as a bare number, got no warning. Here the Foreman is told.
t_filedmixed() {
  filedsetup
  cmd='gh issue create --title a --body a && gh issue create --title b --body b | grep -oE "[0-9]+$"'
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$o"$'\n'"7"$'\n')
  jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue.*control hold")' <<<"$out" >/dev/null \
    || fail "filed did not warn that one of two creates shows no link (command: $cmd, output: $o and 7): $out"
  # Bug (#1405): the creates were counted on the command as written, so a quoted `gh issue 'create'` was no create and
  # got no warning, while a title that says "issue create" was one. They are counted as the filing hook reads them.
  cmd="gh issue create --title a --body a && gh issue 'create' --title b --body b | grep -oE '[0-9]+\$'"
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$o"$'\n'"8"$'\n')
  jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue.*control hold")' <<<"$out" >/dev/null \
    || fail "filed did not warn that a quoted create shows no link (command: $cmd, output: $o and 8): $out"
  # Bug (#1405 review): a line continuation between gh and issue create split the create over two lines, so it was
  # not counted and one link was taken to cover both creates.
  cmd=$'gh issue create --title a --body a && gh \\\n issue create --title b --body b | grep -oE \'[0-9]+$\''
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$o"$'\n')
  jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue.*control hold")' <<<"$out" >/dev/null \
    || fail "filed did not warn that a create split by a line continuation shows no link (command: $cmd, output: $o): $out"
  cmd='gh issue create --title "Count each issue create" --body a'
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"
  out=$(hook filed "$cmd" "$o"$'\n')
  ! jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue")' <<<"$out" >/dev/null \
    || fail "filed warned of an unlinked issue for a title that says issue create (command: $cmd, output: $o): $out"
}
# Bug (#1234): when filed blocks (a linked issue it cannot hold) the block reason must still carry the unlinked-issue
# warning; without it the Foreman is told of the one failure and never that the other create shows no link.
t_filedblock() {
  filedsetup
  cmd='gh issue create --title a --body a && gh issue create --title b --body b | grep -oE "[0-9]+$"'
  hook filing "$cmd" >/dev/null
  o="https://github.com/o/other/issues/9"
  out=$(hook filed "$cmd" "$o"$'\n'"7"$'\n')
  # The issue is named with its owner and repository: two owners' repositories of one name are two projects.
  jq -e '.decision == "block" and (.reason | test("Not held in Conveyor.*9 of o/other") and test("no link for each issue.*control hold"))' <<<"$out" >/dev/null \
    || fail "filed's block did not carry the unlinked-issue warning (command: $cmd, output: $o and 7): $out"
}
# With the links in the output, the issue filed is still held, and one the owner released before filed ran (the
# second, released between the command and its hook) stays released: Queue holds neither again.
t_filedlink() {
  filedsetup
  # One plain filing command (the filing hook reads no other), with two issues linked in its output.
  cmd='gh issue create --title a --body-file body.md'
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a; gh issue create --title b --body b) || fail "the stub filed no issues"
  a=$(sed -n '1s|.*/||p' <<<"$o"); b=$(sed -n '2s|.*/||p' <<<"$o")
  loop control release "$b" >/dev/null || fail "the release of #$b failed"
  out=$(hook filed "$cmd" "$o"$'\n')
  [ "$(jq -c '[.start, .held, .startSeen]' "$C")" = "[\"queue\",[$a],[$a,$b]]" ] || fail "after filed: $(cat "$C")"
  jq -e --arg a "$a" --arg b "$b" '.hookSpecificOutput.additionalContext | test("Held in Conveyor \\(r: " + $a + "\\)") and test("released already \\(r: " + $b + "\\)")' <<<"$out" >/dev/null \
    || fail "filed did not tell which it held: $out"
  ! jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue")' <<<"$out" >/dev/null \
    || fail "filed warned of an unlinked issue though each of the two creates is linked (command: $cmd): $out"
  # filed's Queue that cannot read the open issues changes nothing: closing the span unread could leave a filed issue unheld.
  loop control start held >/dev/null; echo '[ "$4" != open ] || exit 1' > "$STUB/list-cmd"
  out=$(loop control start queue filed 2>&1); [ $? = 1 ] && [ "$(jq -r .start "$C")" = held ] || fail "Queue with the open issues unread: $out $(cat "$C")"
}
# Bug: a command that files an issue and also links #4, opened in the queue before the filing, left #4 queued (as it
# should: the command did not file it) but told the Foreman that #4 was released already, which the owner never did.
# filed says #4 was opened before the filing, and holds the issue the command filed.
t_filedolder() {
  filedsetup
  cmd='gh issue create --title a --body-file body.md'
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"
  a=${o##*/}; o="$o"$'\n'"${o%/*}/4"
  out=$(hook filed "$cmd" "$o"$'\n')
  [ "$(jq -c .held "$C")" = "[$a]" ] || fail "filed with output '$o' did not hold #$a alone: $(cat "$C")"
  jq -e '.hookSpecificOutput.additionalContext | test("released already") | not' <<<"$out" >/dev/null \
    && jq -e '.hookSpecificOutput.additionalContext | test("opened before this filing.*\\(r: 4\\)")' <<<"$out" >/dev/null \
    || fail "filed with output '$o' (#4 opened in the queue before the filing) did not tell the Foreman #4 was opened before it: $out"
}
# #1676: the owner's holds left `held` just after the Foreman edited those issues' bodies, as filed adopted the issue
# gh's output links. #2034: an edit of an existing issue is no filing, so a body edit through `gh api` runs as usual and
# the filing hook starts no new issue held. Bug caught: a body edit read as a filing, which starts the record's new
# issues held or drops the owner's hold of the issue edited. The body changes, #4 stays held alone, and no hold is
# logged as dropped.
t_filededit() {
  local body='The output of foreman status names it.'
  filedsetup
  loop control hold 4 >/dev/null || fail "control hold 4 failed"
  cmd="gh api repos/o/r/issues/4 -X PATCH -f body=\"$body\""
  out=$(hook filing "$cmd"); [ -z "$out" ] && [ "$(jq -r .start "$C")" = queue ] || fail "the filing hook read the body edit as a filing (command: $cmd): $out $(cat "$C")"
  o=$(gh api repos/o/r/issues/4 -X PATCH -f body="$body") || fail "the stub did not edit #4"
  out=$(hook filed "$cmd" "$o"$'\n')
  # Review F2 of #2063: a filed hook that read the edit as a filing told the Foreman "Held in Conveyor" for #4.
  [ -z "$out" ] || fail "the filed hook spoke after the body edit of #4 (command: $cmd, output: $o): $out"
  [ "$(gh issue view 4 | jq -r .body)" = "$body" ] || fail "the body of #4 was not edited: $(gh issue view 4)"
  [ "$(jq -c '[.start, .held]' "$C")" = '["queue",[4]]' ] || fail "after the filing hooks of the body edit of the held #4 (command: $cmd), #4 is not held alone: $(cat "$C") $out"
  [ ! -e "$ST/holds-dropped.jsonl" ] || fail "the body edit of #4 (command: $cmd) logged a dropped hold: $(cat "$ST/holds-dropped.jsonl")"
}
# #1701: filed told the Foreman to hold "each issue it filed" after a command that filed none, because files.jq reads a
# `$` word after `gh` or after the word `issue` as a create held in a variable. Bug caught: the message after an edit
# of an issue with `gh api -X PATCH`, whose output links no issue, also with two spaces, or a space and a tab, between the words
# before -X (Bash runs the same edit; the edit check took only one space there, so the `=@` read as a filing).
t_filedpatch() {
  filedsetup
  for cmd in 'f=$(mktemp); echo text > "$f"; gh api -X PATCH repos/o/r/issues/4 -F body=@"$f" && foreman.sh ask p retry 4' \
    'f=$(mktemp); gh api  -X PATCH repos/o/r/issues/4 -F body=@"$f"' $'gh api repos/o/r/issues/4 \t-X PATCH -F body=@x'; do
    out=$(hook filed "$cmd" $'ok\n')
    [ -z "$out" ] || fail "filed said something after an edit of #4 that links no issue (command: $cmd): $out"
  done
}
# Bug caught: the message after a search that has the word issue before a variable in its pattern and runs no gh.
t_filedgrep() {
  filedsetup
  cmd='f=/tmp/x; grep -n -B14 '"'shows no link for each issue'"' "$f"'
  out=$(hook filed "$cmd" $'no match\n')
  [ -z "$out" ] || fail "filed said something after a search that files no issue (command: $cmd): $out"
}
# Bug caught: a filing that the strict reading drops, which leaves the Foreman with an issue it was never told to hold:
# gh issue with its verb in a variable, a create that follows an edit in the same command, an issue filed through gh api
# whose quoted title says `-X PATCH` (quoted text is no flag), an issue filed by a GraphQL mutation in quotes, whose
# createIssue the strict reading must still see inside the quotes, and a filing in a command substitution in double
# quotes ($(...) or backticks), which runs and so is no quoted text, also with parentheses in its quoted title or a
# substitution nested in it or a case arm whose pattern ends in ) inside it, also with the case after if, or a backtick
# filing escaped (\`) or a \$( inside an outer backtick command, in quotes or not, which bash unescapes and runs when it
# reads the outer command (an unquoted \` there opens a command, not closes one); and a filing after an apostrophe in a #
# comment (on the line before, or in a backtick that closes the comment, where an escaped backtick does not close it),
# which bash skips but scan read as a quote that never closed; a filing with a # comment after it that says -X PATCH,
# which bash skips but the edit check read; and a filing with a # right after a $(...) or backtick in one of its words,
# which is text, not a comment, so the -X PATCH in a quoted text after it is still no flag; a filing after a comment that
# ends in a backslash, where bash ends the comment at the newline but a line continuation read there joined the filing
# to the comment; and a filing after a URL with a %20 and then a # in one word, where the %20 decoded before scan made the
# # start a comment; and a filing after a here-document whose lines hold an apostrophe (after a # in a line, with <<- and
# a tab before its end word, as the second of two on one line, or inside a $(...)), where bash reads the lines as text but
# scan read the apostrophe as a quote that hid the filing, also when a backslash and a newline in an unquoted one join
# a line to its end word, which bash then does not read as the end; and a filing inside a here-document that bash runs
# (a $(...) in its lines, or bash <<'EOF') whose quoted title says -X PATCH, where scan kept the quotes unmasked; and a
# filing after an arithmetic shift ($((1<<2))), which scan read as a here-document.
t_filedvar() {
  filedsetup
  for cmd in 'v=create; gh issue "$v" --title a --body a >/dev/null' 'gh api -X PATCH repos/o/r/issues/4 -f body=x; gh api repos/o/r/issues -f title=a --jq .number' \
    'printf '"'%s\n'"' "$(gh api repos/o/r/issues -f title=a --jq .number)"' 'echo "n: `gh api repos/o/r/issues -f title="a b" --jq .number`"' \
    'printf '"'%s\n'"' "$(gh api repos/o/r/issues -f title='"'Fix (retry)'"' --jq .number)"' \
    'printf '"'%s\n'"' "$(gh api repos/o/r/issues -f title=$(cat title.txt) --jq .number)"' \
    'printf '"'%s\n'"' "$(echo "`echo "\`gh api repos/o/r/issues -f title=a --jq .number\`"`")"' \
    'echo "`echo "\$(gh api repos/o/r/issues -f title=a --jq .number)"`"' 'echo "`echo \`gh api repos/o/r/issues -f title=a --jq .number\``"' \
    'printf '"'%s\n'"' "$(case x in x) gh api repos/o/r/issues -f title=a --jq .number;; esac)"' \
    'printf '"'%s\n'"' "$(if case x in x) gh api repos/o/r/issues -f title=a --jq .number;; esac; then :; fi)"' \
    "gh api repos/o/r/issues -f title='Document gh api -X PATCH calls' --jq .number" \
    "gh api graphql -f query='mutation { createIssue(input: {repositoryId: \"R_kgDOExample\", title: \"a\"}) { issue { url } } }' --silent" \
    $'# don\'t print a link\ngh api repos/o/r/issues -f title=a --jq .number' $'echo `true # don\'t`; gh api repos/o/r/issues -f title=a --jq .number' \
    $'echo "`true # don\'t expand \\` here`"; gh api repos/o/r/issues -f title=a --jq .number' \
    "gh api repos/o/r/issues -f title=a --jq .number # don't use -X PATCH" \
    "gh api repos/o/r/issues -f title=\$(printf a)# -f body='Use -X PATCH here' --jq .number" \
    "gh api repos/o/r/issues -f title=\`printf a\`# -f body='Use -X PATCH here' --jq .number" \
    $'# don\'t print a link \\\ngh api repos/o/r/issues -f title=a --jq .number' \
    'gh api -f body=https://example.com/release%20#changes repos/o/r/issues --jq .number' \
    $'cat <<\'EOF\' >/dev/null\n# Don\'t change the title\nThe issue\'s title is set by GitHub.\nEOF\ngh api repos/o/r/issues -f title=a --jq .number' \
    $'cat <<-"EOF" >/dev/null\n\tit\'s\n\tEOF\ngh api repos/o/r/issues -f title=a --jq .number' \
    $'cat <<A <<\'B\'\nit\'s\nA\nA\nB\ngh api repos/o/r/issues -f title=a --jq .number' \
    $'x=$(cat <<EOF\nit\'s\nEOF\n); gh api repos/o/r/issues -f title=a --jq .number' \
    $'cat <<EOF >/dev/null\ntext \\\nEOF\n# Don\'t change the title\nThe issue\'s title is set by GitHub.\nEOF\ngh api repos/o/r/issues -f title=a --jq .number' \
    $'cat <<EOF >/dev/null\n$(gh api repos/o/r/issues -f title=\'Document gh api -X PATCH calls\' --jq .number)\nEOF' \
    $'bash <<\'EOF\'\ngh api repos/o/r/issues -f title=\'Document gh api -X PATCH calls\' --jq .number\nEOF' \
    $'echo $((1<<2)) >/dev/null\ngh api repos/o/r/issues -f title=\'Document gh api -X PATCH calls\' --jq .number'; do
    out=$(hook filed "$cmd" $'5\n')
    jq -e '.hookSpecificOutput.additionalContext | test("no link for each issue")' <<<"$out" >/dev/null \
      || fail "filed did not say the output links no issue (command: $cmd, output: 5): $out"
  done
}
# Bug caught: a quoted `gh issue` in a search read as a gh issue call whose verb is `$f`, and a quoted -X 'PATCH' that
# the edit check did not see, alone or beside a quoted path (the two quotes read as one text with a space in it), and an
# escaped \$( or \` in double quotes outside a backtick command, which bash prints as text and does not run, quoted
# text after a substitution that holds a case, whose esac ends it so the next ) ends the substitution; a # after a line
# continuation that follows a space, which starts a comment as the continuation is removed; and a %20 in a quoted search,
# which is text in the quotes.
t_filedquoted() {
  filedsetup
  for cmd in 'f=conveyor/foreman/foreman.sh; grep -q '"'gh issue'"' "$f"' "gh api -X 'PATCH' repos/{owner}/{repo}/issues/4 -F body=@\"\$f\" --silent" \
    "gh api -X 'PATCH' 'repos/{owner}/{repo}/issues/4' -F body=@\"\$f\" --silent" 'echo "see \$(gh api repos/o/r/issues -f title=a)"' \
    'echo "see \`gh api repos/o/r/issues -f title=a\`"' \
    'grep "$(case $v in x) echo y;; esac) gh issue $f" log' \
    $'echo a \\\n# gh api repos/o/r/issues -f title=a --jq .number' "grep -q 'gh%20issue%20create' f"; do
    out=$(hook filed "$cmd" $'ok\n')
    [ -z "$out" ] || fail "filed said something after a command that files no issue (command: $cmd): $out"
  done
}
# Bug (issue 1333): the filing hooks sent the running loop nothing, so an issue filed and released already (the
# owner's yes given before filed ran, as in t_filedlink) was picked only once the loop's idle timer (here 100 s)
# ended. GitHub lists the issue only once the command has ended (the stub's list-filed), after the release, so here
# filed's wake alone can make the loop asleep on its timer pick it.
# It runs the real `serve` loop, as only its own turn shows that the wake ends the wait and that the pick follows it.
t_filedwake() {
  filedsetup; rm -f "$STUB/list-filed"; tune '.tunables.idle = 100 | .tunables.poll = 1'; watchturns
  loop control hold 4 >/dev/null || fail "hold 4 was refused"
  cmd='gh issue create --title a --body a'
  hook filing "$cmd" >/dev/null
  o=$(gh issue create --title a --body a) || fail "the stub filed no issue"; n=${o##*/}
  loop control release "$n" >/dev/null || fail "the release of #$n failed"
  loop serve > "$STUB/serve.out" 2>&1 & lp=$! # loop: only the loop's own turn shows its idle wait ending on filed
  # The loop's first timer: it has picked nothing (#4 held, #n not listed yet) and sleeps on its idle timer.
  wait_until "grep -qxF '$R' '$TURNS'" "cat '$STUB/serve.out'" || fail "the loop took no turn"
  touch "$STUB/list-filed"; out=$(hook filed "$cmd" "$o"$'\n')
  WAIT_CEILING=$(loadlimit 20 100) wait_until "[ -n \"\$(st 'select(.issue == $n and .step == \"picked\") | .card' 2>/dev/null)\" ]" "cat '$STUB/serve.out'" \
    || fail "filed (command: $cmd, output: $o) did not wake the loop asleep on its 100 s idle timer: #$n was not picked; filed said: $out"
  kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null; return 0
}
