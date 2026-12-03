#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the owner's answer to a card's question on its GitHub issue, carried by `retry` to the next card's brief.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# saidsetup <jq update of issue #12>: #12 open, its card c0-12 blocked at 2026-11-01T00:01:00Z on its build's question
# (ASKSOWNER, as asks() blocks it), and #12 in the gh stub changed by the update ($at: a minute after the block). Then
# the owner's `retry 12`, and the brief of #12's next card, c1-12 (brief(), cardissueof(): what card() gives its build),
# in $T/$CASE/run.out.
saidsetup() {
  local out
  setup "[$(issue 12 2026-01-06)]"
  jq -cn '{card: "c0-12", issue: 12, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the session changed nothing and asks the owner: Where does the timeline go?"}' >> "$ST/cards.jsonl"
  jq -c --arg at 2026-11-01T00:02:00Z "map(if .number == 12 then $1 else . end)" "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the owner's answer on #12 could not be put in the gh stub"
  out=$(CONVEYOR_NOW=1761955500 loop retry 12 2>&1) || fail "the owner's retry of #12 after the owner's answer failed: $out"
  fx_in 'brief c1-12 "$(cardissueof c1-12 12 "" "")" header'
  [ "$RC" = 0 ] || fail "the brief of #12's next card could not be made: $(cat "$T/$CASE/run.out")"
}

# D1 of #2722. Bug it catches: the owner answered the build's question in a comment on the issue, `retry` gave the card
# back, and the next build's brief held only the issue's body, so it asked the same question again. The owner's
# comments after the block reach the brief under the owner's decisions heading, oldest first; a comment of the owner
# from before the block, a comment of another login and the engine's own block comment do not.
t_saidcomment() {
  local out
  saidsetup '.comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:00:30Z", body: "An old remark."},
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: $at, body: "**Blocked: build asks the owner"},
    {author: {login: "x"}, authorAssociation: "NONE", createdAt: $at, body: "Put it in b.txt."},
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: $at, body: "The timeline goes in a.txt."},
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:03:00Z", body: "Keep it short.\n\nOne line."}]'
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"body of 12"$'\n\n'"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"### The owner's decision of 2026-11-01T00:02:00Z"$'\n\n'"> The timeline goes in a.txt."$'\n\n'"### The owner's decision of 2026-11-01T00:03:00Z"$'\n\n'"> Keep it short."$'\n'">"$'\n'"> One line."* ]] \
    || fail "the brief of #12's next card, after the owner's answer in a comment and retry, does not hold the answers under the owner's decisions heading: $out"
  [[ $out != *"An old remark."* && $out != *"b.txt"* && $out != *"**Blocked: "* ]] \
    || fail "the brief of #12's next card holds a comment from before the block, of another login, or the engine's block comment: $out"
}

# D2 of #2722. Bug it catches: the owner answered the build's question under a heading "## Owner decision" written by
# hand in the issue's body, and the next build's brief held it only as part of the body, so it asked the same question
# again. The section's text, up to the next heading, reaches the brief under the owner's decisions heading, dated by
# the owner's edit.
t_saidbody() {
  local out b=$'body of 12\n\n## Owner decision:\n\nThe timeline goes in a.txt.\n\n## Done when\n- the timeline is in a.txt'
  saidsetup '.body = "'"${b//$'\n'/\\n}"'" | .edits = [{at: "2026-01-06T00:00:00Z", by: "o", text: "body of 12"}, {at: $at, by: "o", text: .body}]'
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"- the timeline is in a.txt"$'\n\n'"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed. "*$'\n\n'"### The owner's decision of 2026-11-01T00:02:00Z"$'\n\n'"> The timeline goes in a.txt."$'\n'* ]] \
    || fail "the brief of #12's next card, after the owner's answer under ## Owner decision in the body and retry, does not hold it under the owner's decisions heading: $out"
  [[ $out != *"> - the timeline"* ]] || fail "the section kept from #12's body ran past its next heading: $out"
}

# Review of #2722 (who wrote the body's answer, and the answers' order). Bugs it catches: `retry` took the body's last
# editor for the author of its "## Owner decision" section, so the owner's answer was dropped when another login fixed
# a typo after it; and the brief put the body's answer after the owner's later comment that corrects it. The owner's
# section, dated by the owner's version that wrote it, comes first, then the comment.
t_saidbodyauthor() {
  local out b=$'body of 12\n\n## Owner decision\n\nUse a.txt.\n\n## Done when\n- teh timeline is in a file'
  saidsetup '.body = "'"${b//$'\n'/\\n}"'" | .edits = [{at: "2026-01-06T00:00:00Z", by: "o", text: "body of 12"}, {at: $at, by: "o", text: .body},
      {at: "2026-11-01T00:04:00Z", by: "x", text: (.body | sub("teh"; "the"))}] | .body |= sub("teh"; "the")
    | .comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:03:00Z", body: "Use b.txt instead."}]'
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"### The owner's decision of 2026-11-01T00:02:00Z"$'\n\n'"> Use a.txt."$'\n\n'"### The owner's decision of 2026-11-01T00:03:00Z"$'\n\n'"> Use b.txt instead."* ]] \
    || fail "the brief of #12's next card, after the owner's body answer, a typo fix of another login and the owner's later comment, does not hold the body's answer then the comment: $out"
}

# Review of #2722. Bug it catches: a login not the owner's wrote the "## Owner decision" section, the owner only fixed
# a typo after it, and `retry` gave the brief that section as the owner's decision.
t_saidbodyother() {
  local out b=$'body of 12 teh\n\n## Owner decision\n\nUse b.txt.'
  saidsetup '.body = "'"${b//$'\n'/\\n}"'" | .edits = [{at: "2026-01-06T00:00:00Z", by: "o", text: "body of 12 teh"}, {at: $at, by: "x", text: .body},
      {at: "2026-11-01T00:03:00Z", by: "o", text: (.body | sub("teh"; "the"))}] | .body |= sub("teh"; "the")'
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"Use b.txt."* && $out != *"### The owner's decision of"* ]] \
    || fail "the brief of #12's next card gives another login's section, which the owner only edited, as the owner's decision: $out"
}

# Review of #2722. Bug it catches: the body's reader took a "## Owner decision" line in a fenced example for the
# heading, and cut the owner's answer at a "##" line in a fenced block in it (unfenced(), the one fence reader).
t_saidbodyfence() {
  local out b=$'body of 12\n\n```md\n## Owner decision\nAn example.\n```\n\n## Owner decision\n\nUse a.txt.\n\n```sh\n## not a heading\n```\nThen b.txt.\n\n## Done when\n- the timeline is in a file'
  saidsetup '.body = "'"${b//$'\n'/\\n}"'" | .edits = [{at: "2026-01-06T00:00:00Z", by: "o", text: "body of 12"}, {at: $at, by: "o", text: .body}]'
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"### The owner's decision of 2026-11-01T00:02:00Z"$'\n\n'"> Use a.txt."$'\n'">"$'\n'"> \`\`\`sh"$'\n'"> ## not a heading"$'\n'"> \`\`\`"$'\n'"> Then b.txt."$'\n'* ]] \
    || fail "the brief of #12's next card does not hold the owner's whole answer, with its fenced block, under the owner's decisions heading: $out"
  [[ $out != *"> An example."* ]] || fail "the brief of #12's next card gives a fenced example's text as the owner's decision: $out"
}

# Review of #2722. Bug it catches: a body the fence reader cannot read (an HTML block line) with an owner decision in
# it was read with no fence reader, or its answer dropped with no word. `retry` refuses, names that line and changes
# nothing: the card stays blocked.
t_saidbodyrefused() {
  local out rc=0 b=$'body of 12\n\n<details>\n\n## Owner decision\n\nUse a.txt.'
  setup "[$(issue 12 2026-01-06)]"
  jq -cn '{card: "c0-12", issue: 12, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the session changed nothing and asks the owner: Where does the timeline go?"}' >> "$ST/cards.jsonl"
  jq -c --arg b "$b" 'map(if .number == 12 then .body = $b | .edits = [{at: "2026-01-06T00:00:00Z", by: "o", text: "body of 12"}, {at: "2026-11-01T00:02:00Z", by: "o", text: $b}] else . end)' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the owner's answer on #12 could not be put in the gh stub"
  out=$(CONVEYOR_NOW=1761955500 loop retry 12 2>&1) || rc=$?
  [ "$rc" = 1 ] && [[ $out == *"fence reader cannot read the body of issue #12 (line 3: "*"; nothing changed"* ]] \
    || fail "retry 12 of a body the fence reader refuses, with an owner decision in it, did not refuse naming line 3 (rc $rc): $out"
  [ "$(st 'select(.card == "c0-12") | .step' | tail -n 1)" = blocked ] || fail "retry 12 refused, yet card c0-12 is no longer blocked: $(st 'select(.card == "c0-12")')"
}
