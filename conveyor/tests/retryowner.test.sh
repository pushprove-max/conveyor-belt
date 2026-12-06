#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: whose answer in a GitHub issue lets `retry` give back a card blocked on the owner's question
# (ownersaid(), commands/retry.sh), in a repository an organization owns: the gh stub's repository owner is o (the
# organization, which never comments), its viewer (the account gh is signed in as) m, and the pack has no owners.
# And which hold of the issue a retry not the owner's releases then: the one of the card's question alone (askhold(),
# lib/control.sh; retryagain(), commands/retry.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The sum of #31's body ("body of 31", issue() in lib.sh), the text the owner said yes to, as a released entry keeps it.
RELSUM=$(printf 'body of 31' | p_sha256)
# rokept: #31, held, made an issue someone else (x, NONE) opened, then its body and title kept at the owner's release
# (RELBODIES) by relsums() (lib/control.sh) itself, which gives back the sum the released entry keeps (RELSUM).
rokept() {
  jq -c 'map(if .number == 31 then .authorAssociation = "NONE" | .author = {login: "x"} else . end)' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "#31 could not be made x's"
  fx_in 'relsums "$(ctl)" 31'
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/run.out")" = "$(jq -cn --arg s "$RELSUM" '{"31": $s}')" ] && [ -s "$ST/released-bodies/31.title" ] \
    || fail "relsums of held #31, opened by x, did not keep its body and title with the sum of \"body of 31\" (exit $RC): $(cat "$T/$CASE/run.out")"
}
# roread: the next card of #31 reads its issue: relbody() (lib/pick.sh), as cardissueof() (lib/card.sh) calls it.
roread() {
  fx_in 'relbody 31 "$(jq -c ".[] | select(.number == 31)" "$STUB/issues.json")"'
  [ "$RC" = 0 ] || fail "relbody 31 refused #31 for the next card (exit $RC), released $(jq -c '.released' "$ST/control.json"): $(cat "$T/$CASE/run.out")"
}
# rocom <login> <hh:mm:ss> [<body>]: a MEMBER comment by <login> on 2026-11-01 at that time, as GitHub gives a member's
# comment in an organization's repository.
rocom() { jq -cn --arg l "$1" --arg t "$2" --arg b "${3:-Use a.txt.}" '{author: {login: $l}, authorAssociation: "MEMBER", createdAt: "2026-11-01T\($t)Z", body: $b}'; }
# roblocked <comments json> [<edits json>]: #31 held, with those comments and body edits (the gh stub's edits: the
# first the text as opened, by o), its card blocked on the build's question at 2026-11-01T00:01:00Z.
roblocked() {
  setup "$(issue 31 2026-01-01 | jq -cs --argjson c "$1" --argjson e "${2:-[]}" 'map(.comments = $c | if $e == [] then . else .edits = $e end)')"
  jq -c '.held = [31]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  jq -cn '{card: "c1-31", issue: 31, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "",
    reason: "build: the session changed nothing and asks the owner: Should the word go in a.txt or b.txt?"}' >> "$ST/cards.jsonl"
}

# D1 of #2700. Bug it catches: ownersaid() counted only the repository owner's login (the organization) and an OWNER
# comment, so the answer of the account gh is signed in as (a MEMBER) never counted and retry refused for ever.
t_roviewer() {
  local out
  roblocked "[$(rocom m 00:02:00)]"
  out=$(loop retry 31 2>&1) || fail "retry 31 after the viewer's (m) MEMBER comment on #31 since its block refused: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
    || fail "retry 31 after the viewer's comment left #31 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 31) | .step' | tr '\n' ' ')"
}

# D2 of #2700. Bug it catches: a fix that counts any comment (every MEMBER, or every login) as the owner's answer, so
# another member's comment would give back a card that waits for the owner's decision.
t_romember() {
  local out rc
  roblocked "[$(rocom x 00:02:00)]"
  out=$(loop retry 31 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "retry 31 after a MEMBER comment on #31 by x (neither the viewer m nor in owners) did not refuse with exit 2, or freed #31: exit $rc: $out"
}

# Bug it catches: ownersaid() drops the viewer's edits of the issue's body, so the viewer's answer given as a body edit
# (after the block, with only another member's comment beside it) never counts and retry refuses.
t_roviewedit() {
  local out
  roblocked "[$(rocom x 00:02:00 'Use b.txt.')]" \
    '[{"by": "o", "at": "2026-01-01T00:00:00Z", "text": "body of 31"}, {"by": "m", "at": "2026-11-01T00:02:30Z", "text": "body of 31: use a.txt"}]'
  out=$(loop retry 31 2>&1) || fail "retry 31 after the viewer's (m) edit of #31's body at 00:02:30, since its block at 00:01:00, refused: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
    || fail "retry 31 after the viewer's body edit left #31 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 31) | .step' | tr '\n' ' ')"
}

# Bug it catches: retry counts a viewer's word that is no answer to the block: a viewer comment and body edit from
# before the block (stale), or the viewer's own "**Blocked: " notice after it, as the engine posts it with the viewer's
# account; another member's later comment is no answer either. Each one alone would free #31. The notice is the one
# blockcomment() (lib/push.sh) posts for this block, made by it here: its headline, the reason, its Next line and its
# card footer; a retry that read the notice another way (its bold markers taken off first, or a notice with a footer)
# would count it as an answer.
t_roviewstale() {
  local out rc
  roblocked "[$(rocom m 00:00:30), $(rocom m 00:02:00 'the notice'), $(rocom x 00:03:00 'Use b.txt.')]" \
    '[{"by": "o", "at": "2026-01-01T00:00:00Z", "text": "body of 31"}, {"by": "m", "at": "2026-11-01T00:00:40Z", "text": "body of 31: use a.txt"}]'
  fx_in 'reason=$(jq -r "select(.card == \"c1-31\") | .reason" "$ST/cards.jsonl"); shown=; patch=; pfiles=0; pnote=; blockcomment c1-31 31 "$T/$CASE/wt" "$reason"'
  [ "$RC" = 0 ] && grep -q '^\*\*Blocked: ' "$T/$CASE/run.out" && grep -qF '**Next:**' "$T/$CASE/run.out" \
    || fail "blockcomment c1-31 31 for #31's block gave no notice with its **Blocked: headline and **Next:** line (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c --rawfile n "$T/$CASE/run.out" 'map(.comments[1].body = $n)' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" \
    || fail "the notice could not be put in #31's comments"
  out=$(loop retry 31 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "retry 31 with only a stale viewer comment (00:00:30) and edit (00:00:40), the viewer's **Blocked: notice (00:02:00) and x's comment (00:03:00) after the block at 00:01:00 did not refuse with exit 2, or freed #31: exit $rc: $out"
}

# roasked <comments json> [owner]: #31 as roblocked() leaves it, then held by its card's question: ownerwait()
# (lib/donewhen.sh) of c1-31, with the session's question (asks()) and the block (block(): its line is written
# already) stubbed. Not held before, unless [owner] is given: then the owner's hold of #31 comes before the block.
# When not held, the owner's release of #31 (an issue not the owner's) is in released, with the sum of the text the
# owner said yes to, and that text and its title are kept (rokept()), as `control release` leaves them.
# ask-held.json notes #40's question already, so a note of #31 must join it and go alone.
roasked() {
  roblocked "$1"
  [ -n "${2:-}" ] || { rokept && jq -c --arg s "$RELSUM" '.held = [] | .released = {"31": {at: "2026-10-01T00:00:00Z", sum: $s}}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json"; } || fail "the control record"
  echo '{"40": "c1-40"}' > "$ST/ask-held.json"
  fx_in 'asks() { echo "Should the word go in a.txt or b.txt?"; }; block() { :; }; ownerwait c1-31 31 "$T/$CASE/wt" build'
  [ "$RC" = 1 ] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "ownerwait c1-31 31 did not block c1-31 and hold #31 (exit $RC): held $(jq -c '.held' "$ST/control.json"): $(cat "$T/$CASE/run.out")"
}
# roretry <held json> <text> <retry args>...: the Foreman's `retry <retry args>` (of #31) gives c1-31 back, leaves
# held as <held json> and says <text>.
roretry() {
  local out h=$1 t=$2; shift 2
  out=$(CONVEYOR_RETRYBY=foreman loop retry "$@" 2>&1) || fail "CONVEYOR_RETRYBY=foreman retry $* failed: $out"
  [ "$(jq -c '.held' "$ST/control.json")" = "$h" ] && [ -z "$(st 'select(.issue == 31 and .step == "blocked")')" ] && [[ $out == *"$t"* ]] \
    || fail "CONVEYOR_RETRYBY=foreman retry $* left held $(jq -c '.held' "$ST/control.json") (not $h), or c1-31 blocked ($(st 'select(.issue == 31) | .step' | tr '\n' ' ')), or did not say \"$t\": $out"
}

# D1 of #2723. Bug it catches: the hold ownerwait() put on #31, which no one held before, for its card's question
# stayed after the Foreman's retry that came after the owner's answer, so the answered card never started.
t_roaskheld() {
  roasked "[$(rocom m 00:02:00)]"
  roretry '[]' 'issue #31 was held for the question of card c1-31, which the owner answered; it is released' 31
  [ "$(jq -c 'select(.issue == 31) | .by' "$ST/holds-dropped.jsonl")" = '"foreman"' ] && [ "$(jq -c . "$ST/ask-held.json")" = '{"40":"c1-40"}' ] \
    || fail "the Foreman's retry 31 did not log the release of #31 as the Foreman's, or left its note, or dropped #40's: $(cat "$ST/holds-dropped.jsonl" "$ST/ask-held.json" 2>&1)"
  # Bug it catches too: the question's hold took #31's released entry out, and the Foreman's release does not put it
  # back, so the next card's relbody() (lib/pick.sh) refused the text the owner had said yes to.
  [ "$(jq -r '.released["31"].sum' "$ST/control.json")" = "$RELSUM" ] \
    || fail "the question's hold and the Foreman's release of #31 lost its released entry: $(jq -c '.released' "$ST/control.json")"
  # F4 of the review of #2723. Bug it catches: the fixture gave #31 a released sum with no kept body or title, so the
  # check above passed while relbody() would refuse the next card; the next card must read #31.
  roread
}

# Bug it catches: a note file of another shape read as no note, or its note of #31 taken: a note that is no card id,
# or a second JSON value on its own line (jq reads each, and the shell cut the second's empty line), so the retry
# released the hold with the hold's writer unknown. Each refuses, naming the file, and changes nothing.
t_roaskbadnote() {
  local out rc n
  roasked "[$(rocom m 00:02:00)]"
  for n in '{"31": 7}' $'{"31": "c1-31"}\n{}'; do
    printf '%s\n' "$n" > "$ST/ask-held.json"
    out=$(CONVEYOR_RETRYBY=foreman loop retry 31 2>&1); rc=$?
    [ "$rc" != 0 ] && [[ $out == *"ask-held.json could not be read; nothing changed"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
      && [ -n "$(st 'select(.issue == 31 and .step == "blocked")')" ] \
      || fail "CONVEYOR_RETRYBY=foreman retry 31 with ask-held.json $n did not refuse naming the file, or freed #31 or its card: exit $rc: $out"
  done
}

# roold <time> [<comments json>]: #31 held by an engine before ask-held.json (no note at all), its Held entry in
# moved.json dated <time>; the viewer's answer at 00:02:00 is its one comment unless <comments json> is given.
roold() {
  roblocked "${2:-[$(rocom m 00:02:00)]}"
  jq -cn --arg t "$1" '{"31": {col: "held", at: $t, seen: $t}}' > "$ST/moved.json" || fail "moved.json"
}
# roback: the Foreman's retry of #31 on an engine before ask-held.json, which gave c1-31 back and left #31 held. The
# `--no-decision` retry of this engine does the same to such a hold, so it stands in for that engine's retry.
roback() {
  local out
  out=$(CONVEYOR_RETRYBY=foreman loop retry 31 --no-decision 2>&1) && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    && [ -z "$(st 'select(.issue == 31)')" ] || fail "the old engine's Foreman retry of #31 did not give c1-31 back and leave #31 held: $out"
}

# F2 of the review of #2723. Bug it catches: the old ownerwait()'s hold took #31's released entry out and kept the
# text the owner said yes to; the Foreman's release of that hold did not put the entry back, so the next card's
# relbody() refused #31 ("was held after your yes").
t_roaskoldrel() {
  roold 2026-11-01T00:01:05Z
  rokept
  roretry '[]' 'issue #31 was held for the question of card c1-31' 31
  [ "$(jq -r '.released["31"] | "\(.sum) \(.at | fromdate | type)"' "$ST/control.json")" = "$RELSUM number" ] \
    || fail "the Foreman's release of #31's old question hold did not put back its released entry with the kept body's sum and a date: $(jq -c '.released' "$ST/control.json")"
  roread
}

# F1 of the review of #2723. Bug it catches: the old engine's Foreman retry after the owner's answer gave c1-31 back
# and left #31 held; after the update, the Foreman's retry again found no blocked card, so it refused #31 as a held
# issue with no card, and #31 stayed held for good.
t_roaskoldback() {
  roold 2026-11-01T00:01:05Z
  roback
  roretry '[]' 'issue #31 was held for the question of card c1-31, which the owner answered; it is released' 31
}

# Bug it catches: a fix that releases the old hold of a card given back already without the owner's answer, so the
# Foreman's retry after the old engine's `retry --no-decision` built #31 again before the owner answered.
t_roaskoldbacknone() {
  local out rc
  roold 2026-11-01T00:01:05Z '[]'
  roback
  out=$(CONVEYOR_RETRYBY=foreman loop retry 31 2>&1); rc=$?
  [ "$rc" != 0 ] && [ "$(jq -c '.held' "$ST/control.json")" = '[31]' ] \
    || fail "CONVEYOR_RETRYBY=foreman retry 31 of c1-31 given back with no answer of the owner since its block freed #31: exit $rc: $out"
}

# E1 of the review of #2723. Bug it catches: a hold the old ownerwait() made, seconds after the block at 00:01:00,
# had no note, so the Foreman's retry after the owner's answer still left it held on a host that updated.
t_roaskold() {
  roold 2026-11-01T00:01:05Z
  roretry '[]' 'issue #31 was held for the question of card c1-31' 31
}

# Bug it catches: a fix that takes any hold with no note for the question's, so the Foreman's retry released #31,
# held (by the owner) long before its card blocked.
t_roaskoldowner() {
  roold 2026-10-01T00:00:00Z
  roretry '[31]' 'issue #31 is held, and stays held' 31
}

# D2 of #2723. Bug it catches: a fix that releases any hold of an issue whose card asked the owner, so the Foreman's
# retry released #31, which the owner held before its card blocked.
t_roaskowner() {
  roasked "[$(rocom m 00:02:00)]" owner
  roretry '[31]' 'issue #31 is held, and stays held: a retry by foreman does not release it' 31
}

# Bug it catches: the owner's own `control hold` of #31 after its card's question held it left the question's note,
# so the Foreman's retry released the owner's hold.
t_roaskrehold() {
  roasked "[$(rocom m 00:02:00)]"
  loop control hold 31 >/dev/null || fail "control hold 31 failed"
  roretry '[31]' 'issue #31 is held, and stays held' 31
}

# Bug it catches: the Foreman's `retry --no-decision`, which reads no answer of the owner, released the hold of the
# card's question all the same, so the card built again before the owner answered.
t_roasknodec() {
  roasked '[]'
  roretry '[31]' 'issue #31 is held, and stays held' 31 --no-decision
}
