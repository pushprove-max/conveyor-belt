# SPDX-License-Identifier: Apache-2.0
# Case helpers of decisionkept.test.sh for a Claude build's question with a FILE: option (askfiling(), lib/decision.sh).
# It sources this file after helpers/testcards.sh (tcsetup).

DKFILE='{"question": "Split the change?", "options": ["Keep one card", "Keep it in a.txt", "FILE: three separate cards"],
  "filings": {"3": [{"title": "Split a.txt", "body": "Move half of a.txt.\n\n## Done when\n- a.txt is split"},
    {"title": "Split b.txt", "body": "Move half of b.txt.\n\n## Done when\n- b.txt is split"}]}}'
# dkfollow [7]: tcsetup and a review follow-up of issue 7 with no GitHub issue (the FOLLOWUP label, as fufile() files
# one), picked; or, with 7, GitHub issue 7 open with the labels `type: bug` and `area: engine`, and its card's picked
# line. Its worktree holds a Claude build's decision file DKFILE, whose option 3 has the FILE: mark and 2 follow-ups,
# and its .claudelast. The card id in $DKC, its issue in $DKN, its worktree in $DKW.
dkfollow() {
  local b=$'Fix the long line.\n\n## Done when\n- a.txt has the line'
  DKN=${1:-0}
  if [ "$DKN" != 0 ]; then
    setup "[$(issue "$DKN" 2026-01-01 'type: bug' 'area: engine')]"; DKC=c20261101T000000-belt-$DKN DKW=$T/$CASE/cards/c20261101T000000-belt-$DKN
    jq -cn --arg c "$DKC" --argjson n "$DKN" '{card: $c, issue: $n, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  else
    tcsetup
    fx_in 'tcadd "" "Fix the long line" '"$(printf '%q' "$b")"' "" "Review follow-up of #7" "$(jq -cn --arg f "$FOLLOWUP" "[\$f]")" 7'
    [ "$RC" = 0 ] || fail "the follow-up was not filed: $(cat "$T/$CASE/run.out")"
    fx_in 'locked pick "" "" "[]"'; DKC=$(cut -d' ' -f1 "$T/$CASE/run.out") DKW=$T/$CASE/cards/$DKC
    [ "$RC" = 0 ] && [[ $DKC =~ -0$ ]] || fail "the pick took no card: $(cat "$T/$CASE/run.out")"
  fi
  mkdir -p "$DKW/.conveyor" && printf '%s\n' "$DKFILE" > "$DKW/.conveyor/decision.json" \
    && jq -cn '{id: "s-1", agent: "claude", end: 0, ctx: 1, model: "m", account: "", step: "build"}' > "$DKW.claudelast" \
    || fail "the asking session's files could not be written"
}
# dkanswer <option>: askowner() of $DKC as a build runs it, answered <option> by decide right after its decision line
# (record() wrapped: no wait), its resumed session stubbed to succeed, with the engine code <code> run first. Its last
# line of run.out is "ask: <exit>".
dkanswer() { # <option> [<code>]
  fx_in 'eval "dk_$(declare -f record)"; record() { dk_record "$@" && { [ "$3" != decision ] || decideanswer "$1" '"$1"' >&2; }; }
    session() { echo "{\"model\":\"m\",\"sec\":2}"; }
    '"${2:-}"'
    askowner '"$DKC ${DKN:-0}"' '"$(printf '%q' "$DKW")"' "{\"model\":\"m\",\"sec\":1}"; echo "ask: $?"'
}
# dkfiled: GitHub's issues filed so far ($STUB/filed), each opened by the owner, as the open list a pick reads.
dkfiled() { jq -sc 'map(. + {authorAssociation: "OWNER"})' "$STUB/filed"; }
# dklandfiled: landfile() of $DKC as cardland() runs it once the card has landed, with no follow-up of a review to
# file; then the asked list of its last filed line.
dklandfiled() {
  fx_in 'c='"$DKC"' n='"${DKN:-0}"' wt=$CARDS/'"$DKC"' issue={} fileup="" dec=""; landfile'
  jq -sc --arg c "$DKC" 'map(select(.card == $c and .step == "filed")) | last | .asked' "$ST/cards.jsonl"
}
dkentry() { jq -r --arg c "$1" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json"; } # <card>: its entry's body
