#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `decide <card id> <decision>` of a card of a GitHub issue (carddecideissue(), lib/testcardact.sh): the
# decision goes at the end of the issue's body, and `retry <issue>` gives the card back with it; an id that names no
# card is refused as no card id.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named di*: every case file is sourced into one shell, so a name another file uses would replace its.
# disetup: issue 7, and its card $DIC picked and blocked at 2026-11-01T00:01:00Z waiting for the owner's decision, with
# no decision its build session asked. The gh stub keeps a body that `gh issue edit --body-file` writes in the issue,
# with the edit by the signed-in account (m) at 2026-11-01T00:02:00Z, as GitHub keeps it for relhist().
# [jq filter]: applied to issue 7 as opened.
DIC=c20261101T000000-r-7
DIC2=c20261101T000500-r-7 # the issue's next card
disetup() {
  setup "[$(issue 7 2026-01-01 | jq -c "${1:-.}")]"
  jq -cn --arg c "$DIC" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
    {card: $c, issue: 7, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the session changed nothing and waits for the owner'"'"'s decision: left or right panel"}' >> "$ST/cards.jsonl"
  : >> "$STUB/filed"
  # stub: GitHub keeps the body edit of this repository's issue and its edit history, which the stub's edit leaves out
  cat > "$STUB/edit-cmd" <<'EOF'
[ "$4" = --body-file ] || exit 1; b=$(cat -- "$5"; echo x); jq -c --argjson n "$3" --arg b "${b%x}" 'map(if .number == $n then .body = $b | .edits = (.edits // []) + [{by: "m", at: "2026-11-01T00:02:00Z", text: $b}] else . end)' "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json"
EOF
}
dibody() { jq -r '.[] | select(.number == 7) | .body' "$STUB/issues.json"; } # issue 7's body on GitHub

# D1 of #2720. Bug it catches: decide on a blocked card of a GitHub issue that waits on no decision its build session
# asked printed only its usage line and kept no decision, so the Foreman sent it again and again. The decision goes
# under the owner's decisions heading at the end of the issue's body, `retry 7` takes that edit as the owner's decision
# (the card blocked waiting for it), and the brief of the issue's next card holds it.
t_decideissue() {
  disetup; local out was c2
  was=$(dibody)
  out=$(CONVEYOR_NOW=1793491320 loop decide "$DIC" 'Use the left panel' 2>&1) \
    && [[ $out == *"card $DIC keeps the owner's decision of 2026-11-01T00:02:00Z in the body of issue #7"*"\`conveyor.sh retry 7\`"* ]] \
    || fail "decide $DIC 'Use the left panel' of a blocked card of issue 7 failed: $out"
  [ "$(dibody)" = "$was"$'\n\n## Owner decisions\n\nScope: the text above is the card, as it was filed. Each decision below is the owner\'s, recorded after it at the time its heading names; where a decision and that text differ, do what the decision says.\n\n### The owner\'s decision of 2026-11-01T00:02:00Z\n\n> Use the left panel' ] \
    || fail "decide $DIC did not add the decision under the owner's decisions heading at the end of issue 7's body: $(dibody)"
  out=$(loop retry 7 2>&1) || fail "retry 7 after decide $DIC did not give the card back: $out"
  c2=c20261101T000500-r-7
  fx_in 'brief '"$c2"' "$(cardissueof '"$c2"' 7 "" "")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"## Owner decisions"*"### The owner's decision of 2026-11-01T00:02:00Z"*"> Use the left panel"* ]] \
    || fail "the brief of issue 7's next card, after decide $DIC 'Use the left panel' and retry 7, does not hold the decision: $out"
}

# D2 of #2720. Bug it catches: decide with an id that names no card printed only its usage line, so the Foreman could
# not tell a wrong id from a wrong command. A well-formed id of issue 7 with no card lines, and a text that is no card
# id, each print that it is no card id; nothing is written to GitHub.
t_decidenocard() {
  disetup; local out rc id was
  was=$(dibody)
  for id in c20261101T000000-r-8 c20261101T000000-r-07x; do
    out=$(loop decide "$id" 'Use the left panel' 2>&1); rc=$?
    [ "$rc" = 2 ] && [ "$out" = "conveyor: $id is no card id; nothing changed" ] && [ "$(dibody)" = "$was" ] \
      || fail "decide $id 'Use the left panel' did not refuse with exit 2 as no card id, or changed issue 7's body: exit $rc: $out"
  done
}

# Bug it catches: a decision written into the issue's body while its card is in flight changes nothing that card
# builds, while the Foreman believes it kept. Refused naming the card's state; issue 7's body stays as it was.
t_decideissueflight() {
  disetup; local out rc was
  jq -c --arg c "$DIC" 'select(.card != $c or .step != "blocked")' "$ST/cards.jsonl" > "$T/$CASE/cards.jsonl" && cp "$T/$CASE/cards.jsonl" "$ST/cards.jsonl"
  was=$(dibody)
  out=$(loop decide "$DIC" 'Use the left panel' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $DIC is in flight (its last step is picked)"*"nothing changed" ]] && [ "$(dibody)" = "$was" ] \
    || fail "decide $DIC of a card of issue 7 in flight did not refuse naming its state, or changed issue 7's body: exit $rc: $out"
}

# The owner releases issue 7 at <time>, as `control release` keeps it: its released entry with the sum of its body now,
# and that body and its title kept.
direlease() { # <time>
  local b; b=$(dibody)
  jq -c --arg s "$(printf '%s' "$b" | p_sha256)" --arg at "$1" '.released["7"] = {at: $at, sum: $s}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" && mkdir -p "$ST/released-bodies" && printf '%s' "$b" > "$ST/released-bodies/7.md" \
    && jq -j '.[] | select(.number == 7) | .title' "$STUB/issues.json" > "$ST/released-bodies/7.title" || fail "issue 7 could not be released"
}
# A picked line of the issue's next card $DIC2, as the pick writes it.
dipicked() { jq -cn --arg c "$DIC2" '{card: $c, issue: 7, step: "picked", time: "2026-11-01T00:05:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}'; }

# Bug it catches: on an issue not the owner's that the owner released, and not held again, the next build read the
# text kept at the release (relbody(), lib/pick.sh), so the decision decide added to the body never reached it. The
# released text becomes the body with the decision, and the next card's brief holds the decision.
t_decideissuereleased() {
  disetup '.authorAssociation = "NONE"'; local out
  direlease 2026-11-01T00:00:00Z
  out=$(CONVEYOR_NOW=1793491320 loop decide "$DIC" 'Use the left panel' 2>&1) || fail "decide $DIC of a released issue failed: $out"
  [ "$(jq -r '.released["7"].sum' "$ST/control.json")" = "$(jq -j '.[] | select(.number == 7) | .body' "$STUB/issues.json" | p_sha256)" ] \
    || fail "decide $DIC did not keep issue 7's body with the decision as its released text: $(jq -c .released "$ST/control.json")"
  fx_in 'brief '"$DIC2"' "$(cardissueof '"$DIC2"' 7 "" "")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"> Use the left panel"* ]] \
    || fail "the brief of released issue 7's next card, after decide $DIC 'Use the left panel', does not hold the decision: $out"
}

# Bug it catches: on a released issue whose author changed the body after the release (not held again: card $DIC was
# picked after it), relkeep() kept only a body still the release's, so decide said the decision was kept while the next
# build read the text kept at the release (relbody()) with no decision. The kept text gets the decision, and after
# `retry 7` the next card's brief holds it, and still not the author's line added after the release.
t_decideissuereledited() {
  disetup '.authorAssociation = "NONE"'; local out b
  direlease 2026-10-31T00:00:00Z
  b=$(dibody)
  jq -c 'map(if .number == 7 then .body += "\n\nA line the author added after the release" else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "issue 7's body could not be changed"
  out=$(CONVEYOR_NOW=1793491320 loop decide "$DIC" 'Use the left panel' 2>&1) || fail "decide $DIC of a released issue its author changed failed: $out"
  [[ $(cat "$ST/released-bodies/7.md") == "$b"$'\n\n'*"> Use the left panel" ]] \
    && [ "$(jq -r '.released["7"].sum' "$ST/control.json")" = "$(p_sha256 < "$ST/released-bodies/7.md")" ] \
    || fail "decide $DIC did not keep issue 7's released text with the decision: $(jq -c .released "$ST/control.json"); $(cat "$ST/released-bodies/7.md")"
  out=$(loop retry 7 2>&1) || fail "retry 7 after decide $DIC did not give the card back: $out"
  fx_in 'brief '"$DIC2"' "$(cardissueof '"$DIC2"' 7 "" "")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"> Use the left panel"* ]] && [[ $out != *"A line the author added after the release"* ]] \
    || fail "the brief of released issue 7's next card, after its author changed it, decide $DIC 'Use the left panel' and retry 7, does not hold the decision, or holds the author's later line: $out"
}

# Bug it catches: on a released issue (author a; its place in the history, 0, kept) where the owner then added a
# `Visible change approved:` line, decide kept the text of the yes with the decision, which is no version of the issue,
# so relyes() (lib/relfix.sh) found the place's version not the kept text and counted no line of the owner: the next
# brief lost the approval. The text at the place is kept beside it, and that brief holds both the decision and the line.
t_decideissuerelyes() {
  disetup '.authorAssociation = "NONE" | .author = "a" | .edits = [{by: "a", at: "2026-01-01T00:00:00Z", text: .body}]'; local out b
  direlease 2026-10-31T00:00:00Z
  b=$(dibody); echo 0 > "$ST/released-bodies/7.rev"
  jq -c 'map(if .number == 7 then .body += "\n\nVisible change approved: left panel" | .edits += [{by: "m", at: "2026-11-01T00:01:30Z", text: .body}] else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "the owner's approval line could not be added to issue 7"
  out=$(CONVEYOR_NOW=1793491320 loop decide "$DIC" 'Use the left panel' 2>&1) || fail "decide $DIC of a released issue with the owner's approval line failed: $out"
  [ "$(cat "$ST/released-bodies/7.revtext")" = "$b" ] && [ "$(cat "$ST/released-bodies/7.rev")" = 0 ] \
    || fail "decide $DIC did not keep the text at the released place 0 beside it: $(cat "$ST/released-bodies/7.rev" "$ST/released-bodies/7.revtext" 2>&1)"
  out=$(loop retry 7 2>&1) || fail "retry 7 after decide $DIC did not give the card back: $out"
  fx_in 'brief '"$DIC2"' "$(cardissueof '"$DIC2"' 7 "" "")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"> Use the left panel"* ]] && [[ $out == *"Visible change approved: left panel"* ]] \
    || fail "the brief of released issue 7's next card, after the owner's approval line, decide $DIC 'Use the left panel' and retry 7, lost the decision or the approval: $out"
}

# Bug it catches: as t_decideissuerelyes, but the release kept no place (7.rev: its read of GitHub failed), so decide
# keeps the released text as 7.revtext with no place, and the pick's plan reads it again (relrevs() read, then put,
# lib/relfix.sh). A read for the kept text with the decision (no version of the issue) keeps no place, or another
# text's, not the released text's (0), so relyes() counts no line and the next brief loses the owner's approval line.
t_decideissuerelrev() {
  disetup '.authorAssociation = "NONE" | .author = "a" | .edits = [{by: "a", at: "2026-01-01T00:00:00Z", text: .body}]'; local out b
  direlease 2026-10-31T00:00:00Z
  b=$(dibody)
  jq -c 'map(if .number == 7 then .body += "\n\nVisible change approved: left panel" | .edits += [{by: "m", at: "2026-11-01T00:01:30Z", text: .body}] else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "the owner's approval line could not be added to issue 7"
  out=$(CONVEYOR_NOW=1793491320 loop decide "$DIC" 'Use the left panel' 2>&1) || fail "decide $DIC of a released issue with no kept place failed: $out"
  [ ! -e "$ST/released-bodies/7.rev" ] && [ "$(cat "$ST/released-bodies/7.revtext")" = "$b" ] \
    || fail "decide $DIC with no kept place did not keep the released text with no place: $(cat "$ST/released-bodies/7.rev" "$ST/released-bodies/7.revtext" 2>&1)"
  fx_in 'c=$(ctl) && relrevs "$(cat "$STUB/issues.json")" "$c" read && relrevs "$(cat "$STUB/issues.json")" "$c" put'
  [ "$RC" = 0 ] && [ "$(cat "$ST/released-bodies/7.rev" 2>&1)" = 0 ] \
    || fail "the pick's read again of issue 7's place, after decide $DIC, did not keep the released text's place 0: exit $RC: $(cat "$T/$CASE/run.out" "$ST/released-bodies/7.rev" 2>&1)"
  out=$(loop retry 7 2>&1) || fail "retry 7 after decide $DIC did not give the card back: $out"
  fx_in 'brief '"$DIC2"' "$(cardissueof '"$DIC2"' 7 "" "")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"> Use the left panel"* ]] && [[ $out == *"Visible change approved: left panel"* ]] \
    || fail "the brief of released issue 7's next card, after decide $DIC with no kept place, the pick's read again and retry 7, lost the decision or the approval: $out"
}

# Bug it catches: decide with the id of a card given back checked only that card, so it edited the issue while the
# issue's next card was in flight. Refused naming the next card; issue 7's body stays as it was.
t_decideissueold() {
  disetup; local out rc was
  out=$(loop retry 7 --no-decision 2>&1) || fail "retry 7 --no-decision did not give $DIC back: $out"
  dipicked >> "$ST/cards.jsonl"
  was=$(dibody)
  out=$(loop decide "$DIC" 'Use the left panel' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $DIC was given back, and card $DIC2, the newest card of issue #7, is in flight"*"nothing changed" ]] && [ "$(dibody)" = "$was" ] \
    || fail "decide $DIC, given back with its next card $DIC2 in flight, did not refuse naming $DIC2, or changed issue 7's body: exit $rc: $out"
}

# Bug it catches: decide with the id of a card given back looked for the issue's newest card in the live card records
# alone, so once its next card $DIC2 landed and the archive run moved its lines to the ended list, it edited the issue.
# Refused naming $DIC2 as landed; issue 7's body stays as it was.
t_decideissuearch() {
  disetup; local out rc was
  out=$(loop retry 7 --no-decision 2>&1) || fail "retry 7 --no-decision did not give $DIC back: $out"
  mkdir -p "$ST/archive" && { dipicked; dipicked | jq -c '.step = "landed" | .time = "2026-11-01T00:09:00Z"'; } > "$ST/archive/ended.jsonl" \
    || fail "the ended list could not be written"
  was=$(dibody)
  out=$(loop decide "$DIC" 'Use the left panel' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $DIC was given back, and card $DIC2, the newest card of issue #7, has landed"*"nothing changed" ]] && [ "$(dibody)" = "$was" ] \
    || fail "decide $DIC, given back with its next card $DIC2 landed and moved to the ended list, did not refuse naming $DIC2, or changed issue 7's body: exit $rc: $out"
}

# Bug it catches: decide read and wrote GitHub under the records' lock, so a slow GitHub held every card's record
# writes. What must stay true: a card of the issue picked between decide's check and its write, which read the body
# before the decision, is named. The gh stub's edit acts as that pick: it takes the records' lock without waiting and
# writes $DIC2's picked line; with decide holding the lock it cannot, and says so. The gh stub's read of the body probes
# the lock the same way (bug: a read of the body moved back under the lock passed this case). Stand-in, not a real
# pick: a pick inside the gh stub would wait on decide's lock for ever when decide holds it, which no assert could read.
t_decideissuepicked() {
  disetup; local out rc
  dipicked > "$T/$CASE/picked.jsonl"
  # stub: the read of issue 7's body tells whether the records' lock is held while it runs
  printf 'flock -n -x %q true || : > %q\n' "$ST/cards.jsonl" "$STUB/read-locked" > "$STUB/body-cmd"
  # stub: a pick of issue 7, under the records' lock, while GitHub writes the issue's body
  printf 'flock -n -x %q -c %q || : > %q\n' "$ST/cards.jsonl" "cat $(printf %q "$T/$CASE/picked.jsonl") >> $(printf %q "$ST/cards.jsonl")" "$STUB/edit-locked" >> "$STUB/edit-cmd"
  out=$(loop decide "$DIC" 'Use the left panel' 2>&1); rc=$?
  [ ! -e "$STUB/read-locked" ] || fail "decide $DIC read issue 7's body under the records' lock: $out"
  [ ! -e "$STUB/edit-locked" ] || fail "decide $DIC wrote issue 7's body under the records' lock: $out"
  [ "$rc" = 1 ] && [[ $out == *"is in the body of issue #7, but card $DIC2 was picked while it was written"*"conveyor.sh shut $DIC2"* ]] && [[ $(dibody) == *"> Use the left panel" ]] \
    || fail "decide $DIC, with $DIC2 picked while issue 7's body was written, did not name $DIC2, or did not write the decision: exit $rc: $out; $(dibody)"
}
