#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the whole-feature review (wrgate(), lib/whole.sh) that umbrellas() (lib/slices.sh) runs before it
# closes a parent issue of 2 parts or more, and its brief (wrbrief()). What must stay true: one review for each
# parent, a restart included; the parent stays open while a follow-up of a kept finding is open; a review that does
# not run closes the parent and leaves a failed line for Needs you; a parent of 1 part, or an issue with no parts,
# gets none; the brief keeps the parent's body whole under its byte limit. The review is a stub reviewed() or
# review() defined in the case's fx_in: no CLI runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/needsrows.sh" # needsrows()

# The open list of a parent #7 with the parts #8 and #9, both closed, as asked() gives it with its parts.
WR7='[{"number":7,"title":"t","body":"PARENT-BODY of 7","labels":[],"milestone":null,"parts":[{"number":8,"open":false,"ref":"#8"},{"number":9,"open":false,"ref":"#9"}]}]'
# A stub review that answers <its review file's lines> and counts each call in $STUB/wr.calls, its brief in $STUB/wr.brief.
wrstub() { # <the review's lines, one a line>
  printf '%s\n' "reviewed() { echo x >> \"\$STUB/wr.calls\"; printf '%s\n' \"\$2\" > \"\$STUB/wr.brief\"; printf '%s\n' $1 > \"\$1.review\"; echo '{\"model\":\"m\",\"sec\":1}'; }"
}
# Parts #8 and #9 landed on main, #9 first in the same second (its line first: the brief keeps that order, not the
# numbers'), each with its body on GitHub (the gh stub's closed-issues.json).
wrparts() {
  local h; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  jq -cn --arg h "$h" '{card: "c2-9", issue: 9, step: "landed", time: "2026-12-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $h, reason: "", product: false},
    {card: "c3-8", issue: 8, step: "landed", time: "2026-12-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $h, reason: "", product: false}' >> "$ST/cards.jsonl"
  printf '%s\n' '[{"number": 8, "body": "PART-BODY of 8\n"}, {"number": 9, "body": "PART-BODY of 9\n"}]' > "$STUB/closed-issues.json"
}

# Advance the reader to the first turn that can act on the saved review.
wrturns() {
  local wrpid=''
  umbrellas "$1"
  wait "$wrpid" && umbrellas "$1"
}

# Issue 3214, D1 and D3. Bug it catches: the parent closed when its last part landed, and no review read the parts
# together. Here one review runs, its brief holds the parent's body, both parts' bodies (#9, which landed first,
# first) and the fixed question; its kept finding is filed as a follow-up and the parent stays open while that is
# open. A second turn in a new process (a restart) makes no second call, and closes the parent once the follow-up is closed.
t_wholereviewkept() {
  local fu
  setup '[]'; wrparts
  fx_in "$(wrstub '"[P1] a.txt:1 the page never gets the data. Proof: nothing writes it" "VERDICT: NO-GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  fu=$(jq -r 'select(.issue == 7) | .followups[0] // empty' "$ST/whole.jsonl" 2>/dev/null)
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null && [[ $fu == '#'[0-9]* ]] \
    || fail "the last part's turn did not run one review and keep #7 open with its finding filed (calls: $(cat "$STUB/wr.calls" 2>/dev/null); closed: $(cat "$STUB/closed" 2>/dev/null); line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  grep -qF 'PARENT-BODY of 7' "$STUB/wr.brief" && grep -qF 'These parts were built to deliver the parent' "$STUB/wr.brief" \
    && [ "$(grep -oE 'PART-BODY of [89]' "$STUB/wr.brief" | tr '\n' ,)" = 'PART-BODY of 9,PART-BODY of 8,' ] \
    || fail "the brief does not hold the parent's body, both parts' bodies in landing order and the question: $(cat "$STUB/wr.brief")"
  # Bug it catches: the follow-up's number was only in whole.jsonl, so the pick (snapshot/upnext/) never took it, and the
  # parent waited for it forever. The parent's card (whole-7: #7 has no card) has a whole line that names it.
  [ "$(jq -c --arg c whole-7 'select(.step == "whole" and .card == $c) | [.result, .followups]' "$ST/cards.jsonl")" = "[\"kept\",[${fu#\#}]]" ] \
    || fail "the card records have no whole line of whole-7 naming the follow-up $fu: $(grep whole "$ST/cards.jsonl")"
  issue "${fu#\#}" 2026-12-02 conveyor-followup bug P1 | jq -cs '.[0].body = "Follow-up to #7 (Conveyor card whole-7). x" | .' > "$T/$CASE/fu.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'upnext "$(cat "$T/$CASE/fu.json")" | jq -r ".[].number"'
  grep -qx "${fu#\#}" "$T/$CASE/run.out" || fail "the pick does not take the whole review's follow-up $fu: $(cat "$T/$CASE/run.out")"
  # The restart: the follow-up is still open, so #7 stays open, with no second call.
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls")" = 1 ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "a second turn ran the review again or closed #7 while its follow-up $fu is open (calls: $(cat "$STUB/wr.calls")): $(cat "$T/$CASE/run.out")"
  jq -c --argjson n "${fu#\#}" '. + [{number: $n}]' "$STUB/closed-issues.json" > "$STUB/closed.new" && mv "$STUB/closed.new" "$STUB/closed-issues.json"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls")" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "#7 did not close with no second review once its follow-up $fu was closed (calls: $(cat "$STUB/wr.calls")): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: a follow-up filed as a card with no GitHub issue is named by its queue entry's id, and
# the card picked for it has another id: the parent waited for that entry id forever after the card landed.
t_wholereviewentry() {
  setup '[]'; wrparts
  jq -cn '{issue: 7, time: "2026-12-02T00:00:00Z", result: "kept", card: "whole-7", followups: ["c20261202T000000-q-0"]}' > "$ST/whole.jsonl"
  jq -cn '{card: "c20261203T000000-q-0", issue: 0, step: "picked", time: "2026-12-03T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", entry: "c20261202T000000-q-0"},
    {card: "c20261203T000000-q-0", issue: 0, step: "landed", time: "2026-12-03T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", product: false}' >> "$ST/cards.jsonl"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ ! -e "$STUB/wr.calls" ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "#7 did not close once the card picked for its follow-up entry landed (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: with follow-ups filed as cards with no GitHub issue, the review's follow-up card had the
# line `Depends on: whole-7`, a card that is never done, so no pick took it and the parent waited forever.
t_wholereviewnocard() {
  setup '[]'; wrparts
  loop control rules followupissues=off >/dev/null || fail "control rules did not take followupissues=off"
  fx_in "$(wrstub '"[P1] a.txt:1 the page never gets the data. Proof: nothing writes it" "VERDICT: NO-GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(jq -r 'select(.issue == 7 and .result == "kept") | .followups[0] // empty' "$ST/whole.jsonl" 2>/dev/null | grep -c '^c')" = 1 ] \
    && [ "$(jq '[.cards[] | select(.body | contains("Follow-up"))] | length' "$ST/testactions/cards.json")" = 1 ] \
    && [ "$(jq -r '.cards[].body' "$ST/testactions/cards.json" | grep -c '^Depends on:')" = 0 ] \
    || fail "the whole review's follow-up card was not filed, or names a card it depends on (line: $(cat "$ST/whole.jsonl" 2>/dev/null); cards: $(jq -c '[.cards[]? | .body[-200:]]' "$ST/testactions/cards.json" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  ! grep -qx 7 "$STUB/closed" 2>/dev/null || fail "#7 closed while its follow-up card waits to be picked: $(cat "$T/$CASE/run.out")"
  # Bug it catches (review E9): `shut <card id>` takes the queued follow-up off the queue with no closed line, and the
  # parent waited for it forever. Once it is shut, the next turn closes #7 with no second review.
  loop shut "$(jq -r 'select(.result == "kept") | .followups[0]' "$ST/whole.jsonl")" > "$T/$CASE/shut.out" 2>&1 || fail "shut of the follow-up card failed: $(cat "$T/$CASE/shut.out")"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls")" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "#7 did not close, with no second review, once its follow-up card was shut (calls: $(cat "$STUB/wr.calls")): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: a part in another repository has no number, so its body could not be read and the
# parent stayed open on every turn; then (review E10) the brief held a notice in place of that part's body. Its body
# is read from its repository (gh issue view --repo), and the review runs.
t_wholereviewfar() {
  setup '[]'; wrparts
  echo 'FAR-BODY of o/r#1' > "$STUB/repo.o_r.1.body"
  fx_in "$(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '[{\"number\":7,\"title\":\"t\",\"body\":\"PARENT-BODY of 7\",\"labels\":[],\"parts\":[{\"number\":8,\"open\":false,\"ref\":\"#8\"},{\"number\":null,\"open\":false,\"ref\":\"o/r#1\"}]}]'"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null && grep -qxF '# Part o/r#1' "$STUB/wr.brief" \
    && grep -qF 'PART-BODY of 8' "$STUB/wr.brief" && grep -qxF 'FAR-BODY of o/r#1' "$STUB/wr.brief" \
    || fail "a parent with a part in another repository got no review, or its brief does not hold that part's body (brief: $(cat "$STUB/wr.brief" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Review E10 of 3214. Bug it catches: wrparts() gave jq every far part's body in one argument; three far bodies of
# 45,000 bytes pass Linux's 128 KiB limit for one argument, jq did not start, and the parent stayed open on every turn.
# `enable -n jq` turns off the test runs' jq builtin (tools/sh-accel/), which has no argument limit, so the engine runs
# /usr/bin/jq as in use.
t_wholereviewfarlong() {
  setup '[]'; wrparts
  # Each body is 45,000 bytes: a `## What to build` line that the brief's cut keeps, then filler under `## Notes` that
  # it drops. The brief must hold each kept line, so empty bodies fail the case.
  local n; for n in 1 2 3; do
    { printf '## What to build\nFAR-LONG of o/r#%s\n## Notes\n' "$n"; head -c 45000 /dev/zero | tr '\0' 'f'; } | head -c 45000 > "$STUB/repo.o_r.$n.body"
  done
  fx_in "enable -n jq 2> /dev/null; [ \"\$(type -t jq)\" = file ] || echo 'jq is no file'
    $(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '[{\"number\":7,\"title\":\"t\",\"body\":\"PARENT-BODY of 7\",\"labels\":[],\"parts\":[{\"number\":8,\"open\":false,\"ref\":\"#8\"},{\"number\":null,\"open\":false,\"ref\":\"o/r#1\"},{\"number\":null,\"open\":false,\"ref\":\"o/r#2\"},{\"number\":null,\"open\":false,\"ref\":\"o/r#3\"}]}]'"
  ! grep -q 'jq is no file' "$T/$CASE/run.out" || fail "jq stayed a builtin, so the case proves nothing"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && [ "$(grep -cxE '# Part o/r#[123]' "$STUB/wr.brief")" = 3 ] \
    && [ "$(grep -cxE 'FAR-LONG of o/r#[123]' "$STUB/wr.brief")" = 3 ] \
    || fail "a parent with three 45,000-byte parts in another repository got no review holding each part's text: $(cut -c1-300 "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: a parent whose parts were each closed by hand, none landed, got a paid review of no change.
t_wholereviewbyhand() {
  setup '[]'
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ ! -e "$STUB/wr.calls" ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "a parent with no part landed got a whole review, or did not close (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: the brief named the stored mockup outside the review's worktree, which an OpenCode
# reviewer may not read (ocrun(), lib/review.sh). The path it names is in the worktree and holds the mockup as the review runs.
# Bug it catches (review E12 & self-heals h87b1dda61dd0): the copy was untracked so git clean removed it before the
# second try, then staging it with git add -f put the mockup diff into noshell()'s staged.diff and the judge's inline
# diff. With git info/exclude, the mockup survives git restore + git clean while git diff --cached stays empty.
t_wholereviewmock() {
  setup '[]'; wrparts
  mkdir -p "$ST/mockups" && echo '<p>MOCK</p>' > "$ST/mockups/7.html"
  fx_in "reviewed() { echo x >> \"\$STUB/wr.calls\"; local m p d; m=\$(sed -n 's/^The stored mockup: //p' <<<\"\$2\")
      [ -z \"\$(git -C \"\$1\" diff --cached)\" ] || { echo staged > \"\$STUB/wr.diff\"; return 1; }
      p=\$(noshell \"\$1\" \"\$2\" \"\$3\") || return 1
      [ ! -s \"\$1.rv/staged.diff\" ] || { echo non-empty > \"\$STUB/wr.diff\"; return 1; }
      rm -rf \"\$1.rv\"
      printf '[{\"n\":1,\"finding\":\"[P1] a.txt:1 x\",\"place\":\"outside\",\"proof\":\"none\"}]' > \"\$1.judge.marks\"
      d=\$(judgefindings \"\$1\")
      ! grep -qF 'MOCK' <<<\"\$d\" || { echo judgediff > \"\$STUB/wr.diff\"; return 1; }
      rm -f \"\$1.judge.marks\"
      git -C \"\$1\" restore -q --worktree -- . && git -C \"\$1\" clean -fdq || return 1
      [[ \$m == \"\$1\"/* ]] && grep -q MOCK \"\$m\" && echo inside > \"\$STUB/wr.mock\"; echo 'VERDICT: GO' > \"\$1.review\"; echo '{}'; }
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ ! -e "$STUB/wr.diff" ] && [ "$(cat "$STUB/wr.mock" 2>/dev/null)" = inside ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "the review got a staged mockup diff ($(cat "$STUB/wr.diff" 2>/dev/null)) or could not read the stored mockup inside its worktree (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: GitHub refused the follow-up of a kept finding, and the parent closed as if the review
# had not run. It stays open with no Needs-you line; the next turn files the finding with no second review.
t_wholereviewunfiled() {
  local fu
  setup '[]'; wrparts
  fx_in "$(wrstub '"[P1] a.txt:1 the page never gets the data. Proof: nothing writes it" "VERDICT: NO-GO"')
    followups() { echo 'GitHub refused the create'; return 1; }
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null && [ "$(jq -r .result "$ST/whole.jsonl")" = unfiled ] \
    && grep -qF 'GitHub refused the create' "$T/$CASE/run.out" && ! grep -q 'did not run' "$T/$CASE/run.out" \
    || fail "a filing failure did not keep #7 open with an unfiled line (line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  fu=$(jq -r 'select(.result == "kept") | .followups[0]' "$ST/whole.jsonl")
  [ "$(wc -l < "$STUB/wr.calls")" = 1 ] && [[ $fu == '#'[0-9]* ]] && ! grep -qx 7 "$STUB/closed" 2>/dev/null \
    || fail "the next turn did not file the kept finding with no second review (calls: $(cat "$STUB/wr.calls"); line: $(cat "$ST/whole.jsonl")): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. Bug it catches: a follow-up whose landed commit main does not hold (push off, the default branch moved
# back) counted as landed, and the parent closed without that change.
t_wholereviewoffmain() {
  local h
  setup '[]'; wrparts
  h=$(git -C "$R" commit-tree -p HEAD -m side "$(git -C "$R" rev-parse 'HEAD^{tree}')") || fail "a commit off main could not be made"
  jq -cn '{issue: 7, time: "2026-12-02T00:00:00Z", result: "kept", card: "whole-7", followups: ["#20"]}' > "$ST/whole.jsonl"
  jq -cn --arg h "$h" '{card: "c4-20", issue: 20, step: "landed", time: "2026-12-03T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $h, reason: "", product: false}' >> "$ST/cards.jsonl"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ ! -e "$STUB/wr.calls" ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null && grep -qF '#20 has not landed on main' "$T/$CASE/run.out" \
    || fail "#7 closed while its follow-up #20 landed off main (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# A slow review used to hold back new issues for the whole review. A competing reader must leave the
# parent open, and a restart after publication must consume the one saved result without another review.
t_wholereviewpick() {
  setup "[$(issue 10 2026-01-01)]"; wrparts
  jq --argjson parent "$WR7" '. + $parent' "$STUB/issues.json" > "$STUB/open.json"
  # shellcheck disable=SC2016 # expanded in the engine shell
  WR7=$WR7 fx_in 'openissues() { echo "$WR7"; }
    reviewed() {
      echo x >> "$STUB/wr.calls"
      ev_signal reviewing && ev_wait release || return 1
      echo "VERDICT: GO" > "$1.review"; echo "{}"
    }
    cardrun() { echo "started: issue $2"; }
    declare -A shuts=() took=() mine=() ranon=()
    building=0 others=0 cap=1 left=1 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve="" pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= issueafter=1
    ev_open release && asked >/dev/null && ev_wait reviewing || exit 1
    # Five minutes into the review, only the next answer contains #10.
    touch -d "@$((EPOCHSECONDS - 300))" "$ISSUES" || exit 1
    openissues() { cat "$STUB/open.json"; }
    asked >/dev/null && p_newer "$ISSUES" "$SAMPLE" || exit 1
    ( umbrellas "$(openissues)" )
    turnask
    [ "$asking" = 1 ] && [ "$waits" = 1 ] && turnpicks
    for p in "${!mine[@]}"; do wait "$p"; done
    [ ! -s "$WHOLE" ] && [ ! -s "$STUB/closed" ] || echo "early result"
    ev_signal release && wait "$wrpid"'
  [ "$RC" = 0 ] && grep -qx 'started: issue 10' "$T/$CASE/run.out" && ! grep -qx 'early result' "$T/$CASE/run.out" \
    && [ "$(jq -r .result "$ST/whole.jsonl")" = none ] && [ ! -s "$STUB/closed" ] \
    || fail "the turn did not pick #10 during review or closed #7 early: $(cat "$T/$CASE/run.out")"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls")" = 1 ] && [ "$(jq -r .result "$ST/whole.jsonl")" = none ] && grep -qx 7 "$STUB/closed" \
    || fail "the restart repeated the review or left #7 open: $(cat "$T/$CASE/run.out")"
}

# A pending review must preserve the old sample time without preventing a pick.
t_wholereviewage() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'openissues() { echo "[]"; }
    umbrellas() {
      touch -t 200001010000 "$ISSUES.seen.new" || return 1
      : & wrpid=$!
    }
    asked >/dev/null && wait "$wrpid" && jq -e .wholePending "$ISSUES.seen" || exit 1
    issuesaved && ! p_newer "$ISSUES" "$SAMPLE"'
  [ "$RC" = 0 ] || fail "a pending review refreshed the sample or stopped a pick: $(cat "$T/$CASE/run.out")"
}

# A restart killed a paid review, or spun without picking while the reader held the lock.
t_wholereviewpin() {
  setup '[]'; wrparts
  # shellcheck disable=SC2016 # expanded in the engine shell
  WR7=$WR7 fx_in "$(declare -f wrturns)"'
    reviewed() {
      ev_signal reviewing && ev_wait release || return 1
      printf "%s\n" "[P1] a.txt:1 the page never gets the data. Proof: nothing writes it" "VERDICT: NO-GO" > "$1.review"
      echo "{}"
    }
    ev_open release
    wrturns "$WR7" & reader=$!
    ev_wait reviewing || exit 1
    declare -A mine=() kids=()
    eventkind=timer serve=1 reviver="" archiver="" scanner="" recorddir=$STUB
    FOLLOW=1 RESTARTGAP=0 RAN=abc123 self=x inhibitor=""
    turnopen() { new=/dev/null; }
    cardchecks() { :; }; turnended() { :; }
    said="" blockrun="[]" bhold=""
    turncount() { old=due due=/dev/null running=0 now=idle building=0 idles=0 rev=0 tst=0 runcards=""; }
    turnask() { asking=pick; }
    turnpickstep() { touch "$STUB/picked"; return 2; }
    dispatchpick || exit 1
    ev_signal release && wait "$reader"'
  [ -e "$STUB/picked" ] || fail "restart skipped the idle pick while the reader held the review lock"
  [ "$RC" = 0 ] && jq -e '.result == "kept" and (.followups[0] | startswith("#"))' "$ST/whole.jsonl" >/dev/null ||
    fail "restart interrupted the reader before it saved the review: $(cat "$T/$CASE/run.out")"
}

# A shutdown before publication stops the worker and releases its lock for the next reader.
t_wholereviewrestart() {
  setup '[]'; wrparts
  fx_in "reviewed() { ev_signal reviewing; ev_wait stopped; }
    ( umbrellas '$WR7'; wait \"\$wrpid\" ) & reader=\$!
    ev_wait reviewing && issuesend"
  [ "$RC" = 0 ] && [ ! -s "$ST/whole.jsonl" ] && [ ! -s "$STUB/closed" ] \
    || fail "the interrupted review published or closed #7: $(cat "$T/$CASE/run.out")"
  fx_in "$(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(jq -r .result "$ST/whole.jsonl")" = none ] && grep -qx 7 "$STUB/closed" \
    || fail "the restart could not retry the interrupted review: $(cat "$T/$CASE/run.out")"
}

# Issue 3214, D2. Bug it catches: a review with no finding left the parent open after the next read.
t_wholereviewnone() {
  setup '[]'; wrparts
  fx_in "$(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null && [ "$(jq -r .result "$ST/whole.jsonl")" = none ] \
    || fail "a review with no finding did not close #7 on the next read (calls: $(cat "$STUB/wr.calls" 2>/dev/null); line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3827. Bug it catches: when a previous run's whole/<issue>/whole directory was deleted without git worktree
# remove, wrrun() ran rm -rf and git worktree add without pruning first, failing with 'is a missing but already
# registered worktree' and leaving a failed entry in whole.jsonl.
t_wholereviewstale() {
  local wt wl
  setup '[]'; wrparts
  mkdir -p "$ST/whole/7" || fail "the parent review folder could not be made"
  wt=$(cd "$ST/whole/7" && pwd -P)/whole
  git -C "$R" worktree add -q --detach "$wt" HEAD || fail "the stale worktree could not be made"
  rm -rf "$ST/whole/7"
  wl=$(git -C "$R" worktree list --porcelain) && grep -qxF "worktree $wt" <<<"$wl" || fail "git did not keep the missing worktree registered"
  fx_in "$(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  wl=$(git -C "$R" worktree list --porcelain) || fail "git worktree list failed"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && [ "$(jq -r .result "$ST/whole.jsonl" 2>/dev/null)" = none ] \
    && ! grep -qF 'missing but already registered worktree' "$T/$CASE/run.out" \
    && ! grep -qxF "worktree $wt" <<<"$wl" \
    || fail "wrrun() did not prune the missing registered worktree and run the review (calls: $(cat "$STUB/wr.calls" 2>/dev/null); line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3858, D2. Bug it catches: wrrun() called git worktree add without -f, so when a missing worktree path was
# still registered (here tadrop is a no-op so git worktree prune does not clear it first), checkout failed with
# 'missing but already registered worktree'.
t_wholereviewaddforce() {
  local wt wl
  setup '[]'; wrparts
  mkdir -p "$ST/whole/7" || fail "the parent review folder could not be made"
  wt=$(cd "$ST/whole/7" && pwd -P)/whole
  git -C "$R" worktree add -q --detach "$wt" HEAD || fail "the stale worktree could not be made"
  rm -rf "$ST/whole/7"
  wl=$(git -C "$R" worktree list --porcelain) && grep -qxF "worktree $wt" <<<"$wl" || fail "git did not keep the missing worktree registered"
  fx_in "tadrop() { :; }
    $(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 1 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && [ "$(jq -r .result "$ST/whole.jsonl" 2>/dev/null)" = none ] \
    && ! grep -qF 'missing but already registered worktree' "$T/$CASE/run.out" \
    || fail "wrrun() did not check out past the missing registered worktree with add -f (calls: $(cat "$STUB/wr.calls" 2>/dev/null); line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3858, D1. Bug it catches: a failed whole-feature review stayed in Needs you forever because Dismiss was
# in-memory only and nothing wrote a dismissed line to whole.jsonl. Verifies whole dismiss refuses when locked,
# missing, non-failed or malformed; writes {issue, time, result: "dismissed", by} after a failed line; clears the
# snapshot's needsYou.whole list; and the next turn runs no second review, closes #7, and writes no null-card line.
t_wholereviewdismiss() {
  local out lk snap lines
  setup '[]'; wrparts
  jq -cn '{issue: 7, time: "2026-12-20T13:41:56Z", result: "failed", card: "whole-7", reason: "checkout failed"},
    {issue: 8, time: "2026-12-20T13:41:57Z", result: "none", card: "whole-8"}' > "$ST/whole.jsonl"
  out=$(loop whole dismiss 8 2>&1) && fail "whole dismiss accepted a non-failed line: $out"
  out=$(loop whole dismiss 99 2>&1) && fail "whole dismiss accepted an issue with no line: $out"
  exec {lk}>>"$ST/whole.jsonl.lock"; flock "$lk" || fail "the lock could not be taken"
  out=$(loop whole dismiss 7 2>&1) && { exec {lk}>&-; fail "whole dismiss wrote while WHOLE.lock was held: $out"; }
  exec {lk}>&-
  snap=$(loop snapshot --fresh) && [ "$(jq -c '[.needsYou.whole[].issue]' <<<"$snap")" = '[7]' ] \
    || fail "snapshot did not list failed #7 before dismiss: $(jq -c '.needsYou.whole' <<<"$snap")"
  out=$(loop whole dismiss --by 'Board user owner' 7 2>&1) || fail "whole dismiss refused failed #7: $out"
  lines=$(jq -sc '[.[] | select(.issue == 7)]' "$ST/whole.jsonl")
  [ "$(jq -c '[.[1] | {issue, result, by, hasTime: ((.time | type) == "string")}]' <<<"$lines")" = '[{"issue":7,"result":"dismissed","by":"Board user owner","hasTime":true}]' ] \
    || fail "whole.jsonl did not get the expected dismissed line: $lines"
  out=$(loop whole dismiss 7 2>&1) && fail "whole dismiss accepted an already-dismissed issue: $out"
  snap=$(loop snapshot --fresh) && [ "$(jq -c '.needsYou.whole' <<<"$snap")" = '[]' ] \
    || fail "snapshot still listed #7 after dismiss: $(jq -c '.needsYou.whole' <<<"$snap")"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  [ ! -e "$STUB/wr.calls" ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && ! jq -e 'select(.step == "whole" and (.card == "null" or .result == "dismissed"))' "$ST/cards.jsonl" >/dev/null 2>&1 \
    || fail "after dismiss, the next turn ran a review, kept #7 open, or wrote a bad card record (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  echo 'not json' >> "$ST/whole.jsonl"
  out=$(loop whole dismiss 7 2>&1) && fail "whole dismiss accepted malformed whole.jsonl: $out"
  grep -qF 'line 4' <<<"$out" || fail "whole dismiss error did not name the bad line: $out"
}

# Issue 3214, D4. Bug it catches: a review whose CLI failed twice left the parent open, or closed it with no word.
# The stub is review(), so reviewed() runs its two tries as for a card.
t_wholereviewfail() {
  setup '[]'; wrparts
  fx_in "REVIEW_PAUSE=0; review() { echo x >> \"\$STUB/wr.calls\"; echo 'review failed (exit 1)'; return 2; }
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ "$(wc -l < "$STUB/wr.calls" 2>/dev/null)" = 2 ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && [ "$(jq -r '"\(.result): \(.reason)"' "$ST/whole.jsonl")" = 'failed: review failed (exit 1); run again after 0s: review failed (exit 1)' ] \
    && grep -qF 'The whole-feature review of #7 did not run: review failed (exit 1)' "$T/$CASE/run.out" \
    || fail "a review that failed twice did not close #7 with a failed line and its reason (calls: $(cat "$STUB/wr.calls" 2>/dev/null); line: $(cat "$ST/whole.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3892, D2. Bug it catches: when git worktree add failed before reviewed() ran, wrrun() wrote no spent.ran=false
# and wrrec() wrote a whole step line with no ran=false, so the Board showed the failed review as "not priced".
t_wholereviewcheckoutfail() {
  setup '[]'; wrparts
  fx_in "git() { [ \"\${1:-} \${2:-}\" != 'worktree add' ] || { echo 'fatal: missing but already registered worktree' >&2; return 128; }; command git \"\$@\"; }
    $(wrstub '"VERDICT: GO"')
    $(declare -f wrturns)
    wrturns '$WR7'"
  [ ! -e "$STUB/wr.calls" ] && grep -qx 7 "$STUB/closed" 2>/dev/null \
    && [ "$(jq -c '{result, ran: .spent.ran}' "$ST/whole.jsonl")" = '{"result":"failed","ran":false}' ] \
    && [ "$(jq -c 'select(.step == "whole" and .issue == 7) | {result, ran}' "$ST/cards.jsonl")" = '{"result":"failed","ran":false}' ] \
    || fail "a worktree checkout failure did not write spent.ran=false to whole.jsonl and ran=false to cards.jsonl (calls: $(cat "$STUB/wr.calls" 2>/dev/null); whole: $(cat "$ST/whole.jsonl" 2>/dev/null); cards: $(grep whole "$ST/cards.jsonl" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214, D5. Bug it catches: a parent of 1 part, or a split umbrella with no parts, got a whole review.
t_wholereviewone() {
  setup '[]'; wrparts
  jq -cn '{card: "c1-5", issue: 5, step: "split", time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {verdict: "split", why: "two parts", filed: [9]}}' >> "$ST/cards.jsonl"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '[{\"number\":5,\"labels\":[]},{\"number\":7,\"labels\":[],\"parts\":[{\"number\":8,\"open\":false,\"ref\":\"#8\"}]}]'"
  [ ! -e "$STUB/wr.calls" ] && [ ! -e "$ST/whole.jsonl" ] && [ "$(sort -n "$STUB/closed" 2>/dev/null | tr '\n' ,)" = 5,7, ] \
    || fail "a parent of 1 part or an umbrella with no parts got a whole review, or did not close (calls: $(cat "$STUB/wr.calls" 2>/dev/null); closed: $(cat "$STUB/closed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214. What must stay true: one review for each parent. Bug it catches: a second loop's turn that runs while
# the first holds the review's lock ran a second review. It leaves the parent open, with no call.
t_wholereviewlock() {
  setup '[]'; wrparts
  exec {lk}>>"$ST/whole.jsonl.lock"; flock "$lk" || fail "the lock could not be taken"
  fx_in "$(wrstub '"VERDICT: GO"')
    umbrellas '$WR7'"
  exec {lk}>&-
  [ ! -e "$STUB/wr.calls" ] && ! grep -qx 7 "$STUB/closed" 2>/dev/null && grep -qF 'another loop holds the lock' "$T/$CASE/run.out" \
    || fail "a turn ran the whole review or closed #7 while another held its lock (calls: $(cat "$STUB/wr.calls" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Issue 3214, D6 and D7. Bug it catches: a brief over 60,000 bytes was sent whole, or cut the parent's body. Cut once,
# it holds the parent's body whole and each part's `## What to build` and `## Done when` sections; still over, it
# leaves out the cut body of the part that landed first (#8 here) and names it.
t_wholereviewcut() {
  local big w
  setup '[]'
  big=$(printf 'p%.0s' $(seq 1 20000)) w=$(printf 'w%.0s' $(seq 1 25000))
  printf '%s' "PARENT $big END" > "$T/$CASE/pb"
  jq -cn --arg f "$(printf 'f%.0s' $(seq 1 40000))" '[{number: 8, body: "## What to build\nW8\n## Notes\n\($f)\n## Done when\nD8", mockup: ""},
    {number: 9, body: "## What to build\nW9\n## Notes\n\($f)\n## Done when\nD9", mockup: ""}]' > "$T/$CASE/cut.json"
  jq -cn --arg w "$w" '[{number: 8, body: "## What to build\n\($w)A\n## Done when\nD8", mockup: ""}, {number: 9, body: "## What to build\n\($w)B\n## Done when\nD9", mockup: ""}]' > "$T/$CASE/out.json"
  fx_in 'pb=$(cat "$T/$CASE/pb"); wrbrief 7 "$pb" "$(cat "$T/$CASE/cut.json")" "" "" > "$T/$CASE/cut.brief" && wrbrief 7 "$pb" "$(cat "$T/$CASE/out.json")" "" "" > "$T/$CASE/out.brief"'
  [ "$RC" = 0 ] && [ "$(wc -c < "$T/$CASE/cut.brief")" -le 60000 ] && grep -qxF "PARENT $big END" "$T/$CASE/cut.brief" \
    && [ "$(grep -cxE 'W8|D8|W9|D9' "$T/$CASE/cut.brief")" = 4 ] && ! grep -q 'fff' "$T/$CASE/cut.brief" \
    || fail "the cut brief is not under 60,000 bytes with the parent's body whole and each part's two sections (exit $RC, $(wc -c < "$T/$CASE/cut.brief") bytes): $(cut -c1-300 "$T/$CASE/run.out")"
  [ "$(wc -c < "$T/$CASE/out.brief")" -le 60000 ] && grep -qxF "PARENT $big END" "$T/$CASE/out.brief" && grep -qxF 'part #8: text left out' "$T/$CASE/out.brief" \
    && grep -qxF "${w}B" "$T/$CASE/out.brief" && ! grep -qxF "${w}A" "$T/$CASE/out.brief" \
    || fail "the brief still over 60,000 bytes after the cut did not leave out part #8 alone and name it ($(wc -c < "$T/$CASE/out.brief") bytes): $(grep -n '^# \|text left out' "$T/$CASE/out.brief")"
}

# Issue 3246, D1 and D2. Bug it catches: the card whole-<parent>, whose one line is the whole line of its ended
# review, was read as open for good: `conveyor.sh health` and the snapshot listed it in stuck, the snapshot's belt
# showed it at "brief", and the Foreman's Needs you said "#<parent> is stuck". Here whole-7, whole-8 and whole-9 end
# kept, none and failed two hours ago: none is in stuck, on the belt or in a stuck row. A whole line after a landed
# card's lines (#10, the parent's own card) leaves it landed. #11, open since then with no process (as a review still
# running has no whole line yet), stays stuck and on the belt, so the reads can see a stuck card.
t_wholereviewended() {
  setup '[]'
  local n t c10=c20261209T000000-r-10 c11=c20261209T000000-r-11 view h s rows
  n=$(date +%s); t=$(jq -rn --argjson n "$n" '$n - 7200 | todate')
  cardrecline whole-7 7 whole "$t" '{"result": "kept", "followups": []}'
  cardrecline whole-8 8 whole "$t" '{"result": "none", "followups": []}'
  cardrecline whole-9 9 whole "$t" '{"result": "failed", "reason": "review failed (exit 1)", "followups": []}'
  cardrecline "$c10" 10 picked "$t"; cardrecline "$c10" 10 landed "$t" '{"sha": "abc", "product": false}'; cardrecline "$c10" 10 whole "$t" '{"result": "kept", "followups": []}'
  cardrecline "$c11" 11 picked "$t"; cardrecline "$c11" 11 start "$t" '{"of": "build"}'
  view='[.stuck[].card] | sort'
  h=$(CONVEYOR_NOW=$n loop health) && s=$(jq -c "$view" <<<"$h") || fail "conveyor.sh health failed: $h"
  [ "$s" = "[\"$c11\"]" ] || fail "conveyor.sh health's stuck cards: $s, not [$c11] alone"
  CONVEYOR_NOW=$n loop snapshot --fresh > "$T/$CASE/snap.json" && s=$(jq -c "[(.health | $view), [.belt[].card]]" "$T/$CASE/snap.json") \
    || fail "the snapshot failed: $(cat "$T/$CASE/snap.json")"
  [ "$s" = "[[\"$c11\"],[\"$c11\"]]" ] || fail "the snapshot's [stuck cards, belt cards]: $s, not $c11 alone in each"
  rows=$(needsrows "$T/$CASE/snap.json" "$n") || fail "the Foreman's problems did not read the snapshot: $rows"
  [ "$(grep -c '^stuck:' <<<"$rows")" = 1 ] && grep -q "^stuck:$c11"$'\t' <<<"$rows" \
    || fail "the Foreman's Needs you rows hold a stuck row other than $c11's: $rows"
}

# Bug it catches (#4530): when reviewed() failed after running, wrrun() dropped $wt.spent from the failed WHOLE record
# and from the cards.jsonl whole line.
t_wholereviewfailspent() {
  setup '[]'; wrparts
  fx_in "REVIEW_PAUSE=0; review() { jq -cn '{step:\"review\",model:\"gpt-6.2-sol\",effort:\"medium\",cli:\"codex\",sec:12,tokens:{claude:0,codex:120},usage:{input:100,write:0,read:40,output:20}}' > \"\$1.spent\"; echo 'review failed (exit 1)'; return 2; }
    $(declare -f wrturns)
    wrturns '$WR7'"
  jq -e '.result == "failed" and .spent.model == "gpt-6.2-sol" and .spent.cli == "codex" and .spent.sec == 24 and .spent.tokens.codex == 240 and .spent.usage.output == 40' "$ST/whole.jsonl" >/dev/null \
    || fail "failed wrrun() dropped \$wt.spent from whole.jsonl: $(cat "$ST/whole.jsonl" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  jq -e 'select(.step == "whole" and .issue == 7) | .result == "failed" and .model == "gpt-6.2-sol" and .sec == 24 and .usage.output == 40' "$ST/cards.jsonl" >/dev/null \
    || fail "wrrec() dropped spent fields from cards.jsonl whole line: $(grep whole "$ST/cards.jsonl" 2>/dev/null)"
}
