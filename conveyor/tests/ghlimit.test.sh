#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the time GitHub's limit resets, as a card whose brief read GitHub refused keeps it (ghback(),
# ghreset(), lib/ghlimit.sh) for the pick to wait on, and the refused issue it names.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h9d809b69e035. Bug it catches: GitHub's secondary limit refused card c1-7's brief read, while the
# hourly limit still had calls left and reset in 30 minutes; ghreset() kept that hourly reset, so the pick waited 30
# minutes, not the minute GitHub asks for after a secondary limit.
t_ghlimitsecondary() {
  local b=$T/$CASE/bin u s
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$b" || fail "the stub folder could not be made"
  s="printf 'HTTP/2.0 200 OK\\r\\nX-Ratelimit-Remaining: 4000\\r\\nX-Ratelimit-Reset: $((EPOCHSECONDS + 1800))\\r\\n\\r\\n{\"data\":{\"rateLimit\":{\"remaining\":4000,\"resetAt\":\"$(jq -nr --argjson t $((EPOCHSECONDS + 1800)) '$t | todate')\"}}}\\n'"
  # stub: the GitHub reply to the reset query, with calls left in the hourly limit (the shared stub has no such reply)
  printf '%s\n' '#!/bin/sh' "$s" > "$b/gh" && chmod +x "$b/gh" || fail "the gh stub was not made"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'PATH='"$b"':$PATH; ghback c1-7 7 "$T/$CASE/nowt" >/dev/null 2>&1; jq -r .until "$GHLIMIT"'
  u=$(jq -nr --arg u "$(<"$T/$CASE/run.out")" '$u | fromdateiso8601 - now | floor' 2>/dev/null) \
    || fail "ghback() kept no reset time in GHLIMIT: $(cat "$T/$CASE/run.out")"
  [ "$u" -ge 30 ] && [ "$u" -le 120 ] \
    || fail "after a secondary limit, with hourly calls left, the pick waits $u seconds, not about one minute: $(cat "$T/$CASE/run.out")"
}

t_ghlimitmockupslice() {
  setup "[$(issue 5 2026-01-01)]"
  # Bug it catches: a slice (#5) whose parent #4 has no mockup, with a mockup of another issue stored, read #4 from
  # GitHub again though the card's start had read it (slicepre(): SLICEP, SLICEJ), so GitHub's limit sent the card back
  # to the queue (3) in place of a build with no mockup. ghissue() refuses here as GitHub's limit does.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$MOCKUPS" && echo "<p>m</p>" > "$MOCKUPS/2.html" || exit 9; ghissue() { echo "ghissue $1"; return 3; }
    SLICEP=4 SLICEJ="{\"number\": 4, \"body\": \"The parent.\"}"
    cardmockup "$T/$CASE/wt" 5 "{\"number\": 5, \"body\": \"Follow-up of #4: slice 1 of 2. Conveyor card c1-4\"}"; echo "cardmockup rc $?"'
  grep -qx 'cardmockup rc 0' "$T/$CASE/run.out" && ! grep -q '^ghissue ' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/wt.mockup.html" ] \
    || fail "a slice whose parent has no mockup read the parent from GitHub again, or did not build with no mockup: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a slice (#5) of #4, which follows up #2, the one with a stored mockup, lost that mockup when the card
# start's read of #4 failed (SLICEP 4, SLICEJ ""): the search stopped at #4 in place of reading it as any issue up the
# chain is (ghissue(), here #4's body from the open list the pick read). #4 is the owner's, so its text is approved
# (ownedtext(), lib/paths.sh; an unapproved parent gives no mockup, t_ghlimitmockupheldparent).
t_ghlimitmockupsliceunread() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$MOCKUPS" && echo "<p>m</p>" > "$MOCKUPS/2.html" || exit 9
    ghissue() { [ "$1" = 4 ] || return 1; echo "{\"number\": 4, \"title\": \"four\", \"body\": \"Follow-up to #2 (Conveyor card c1-2)\"}"; }
    relissue() { echo "{\"authorAssociation\": \"OWNER\"}"; }
    SLICEP=4 SLICEJ=""
    cardmockup "$T/$CASE/wt" 5 "{\"number\": 5, \"body\": \"Follow-up of #4: slice 1 of 2. Conveyor card c1-4\"}"; echo "cardmockup rc $?"'
  grep -qx 'cardmockup rc 0' "$T/$CASE/run.out" && [ "$(cat "$T/$CASE/wt.mockup.html" 2>/dev/null)" = '<p>m</p>' ] \
    || fail "a slice whose parent's first read failed did not get #2's mockup, up its chain: $(cat "$T/$CASE/run.out")"
}
# Self-heals entry hefd5eef2d23f. Bug it catches: a released split parent (#4) held after its slice (#5) was picked is
# refused by relbody(), so the card start's read left SLICEJ ""; cardmockup() then read #4's text now, never approved,
# and its claim to follow up #2 gave the slice #2's stored mockup as the approved spec. #4 held: its kept body, no
# released sum. The slice gets no mockup. #4 has a title and is the owner's, so the hold alone refuses its text.
t_ghlimitmockupheldparent() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$MOCKUPS" "$RELBODIES" && echo "<p>m</p>" > "$MOCKUPS/2.html" && echo "Approved text." > "$RELBODIES/4.md" || exit 9
    ghissue() { [ "$1" = 4 ] || return 1; echo "{\"number\": 4, \"title\": \"four\", \"body\": \"Follow-up to #2 (Conveyor card c1-2)\"}"; }
    relissue() { echo "{\"authorAssociation\": \"OWNER\"}"; }
    SLICEP=4 SLICEJ=""
    cardmockup "$T/$CASE/wt" 5 "{\"number\": 5, \"body\": \"Follow-up of #4: slice 1 of 2. Conveyor card c1-4\"}"; echo "cardmockup rc $?"'
  grep -qx 'cardmockup rc 0' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/wt.mockup.html" ] \
    || fail "a slice whose held parent's text names #2 got #2's mockup: $(cat "$T/$CASE/run.out")"
}
# Self-heals entry hfc401965cb45. Bug it catches: card c1-5 of #5, a follow-up of #4, was given back when GitHub's
# limit refused the read of #4 for its approved mockup (cardmockup(), lib/mockup.sh), but ghback() said #5 could not be
# read: cardopen() gave it the card's own issue, not the one refused. cardopen() runs as card() calls it, its issue
# read and the steps before the mockup that read other state stubbed.
t_ghlimitmockup() {
  setup "[$(issue 5 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$MOCKUPS" && echo "<p>m</p>" > "$MOCKUPS/2.html" || exit 9; ghissue() { return 3; }; ghreset() { echo 2026-01-01T00:00:00Z; }
    cardissueof() { echo "{\"number\": 5, \"body\": \"Follow-up to #4 (Conveyor card c1-4)\"}"; }; visplan() { :; }; slicepre() { :; }; inherit() { :; }; block() { echo "block: $4"; }
    c=c1-5 n=5 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline=""; cardopen; echo "cardopen rc $?"'
  grep -qx 'cardopen rc 0' "$T/$CASE/run.out" && ! grep -q '^block: ' "$T/$CASE/run.out" \
    || fail "cardopen() did not give the card back when GitHub's limit refused #4: $(cat "$T/$CASE/run.out")"
  grep -qF 'so the issue #4 could not be read' "$T/$CASE/run.out" && ! grep -qF '#5 could not be read' "$T/$CASE/run.out" \
    || fail "the card given back did not name #4, the issue whose read was refused: $(cat "$T/$CASE/run.out")"
}
# Bug it catches (#3215): a review follow-up (#5) of #4, read for its `## Chain` section (chainbrief(), lib/session.sh),
# built and went to review with no Chain paragraph when GitHub's limit refused the read of #4. cardopen() gives it back
# and names #4. The steps before the brief that read other state are stubbed; brief() and chainbrief() are real.
t_ghlimitchain() {
  setup "[$(issue 5 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'ghissue() { return 3; }; ghreset() { echo 2026-01-01T00:00:00Z; }
    cardissueof() { echo "{\"number\": 5, \"title\": \"fu\", \"labels\": [], \"milestone\": null, \"body\": \"Follow-up to #4 (Conveyor card c1-4)\"}"; }
    visplan() { :; }; slicepre() { :; }; inherit() { :; }; cardmockup() { :; }; resumeplan() { :; }; testlinks() { :; }; deps() { :; }; record() { :; }
    block() { echo "block: $4"; }
    c=c1-5 n=5 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline="" yfile="" note=""; cardopen; echo "cardopen rc $?"'
  grep -qx 'cardopen rc 0' "$T/$CASE/run.out" && ! grep -q '^block: ' "$T/$CASE/run.out" \
    || fail "cardopen() did not give back the follow-up #5 when GitHub's limit refused the read of #4 for its Chain section: $(cat "$T/$CASE/run.out")"
  grep -qF 'so the issue #4 could not be read' "$T/$CASE/run.out" \
    || fail "the card given back did not name #4, the issue whose read was refused: $(cat "$T/$CASE/run.out")"
}
