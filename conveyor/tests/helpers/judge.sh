# SPDX-License-Identifier: Apache-2.0
# Case helpers from judge.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/slices.sh"

# Cases that check the judge's rulings on P0/P1 findings need the model at every level.
judgeall() {
  judging "$@"
  loop control judge skip-p01 off >/dev/null || fail "cannot enable judging P0/P1"
}

# The setup of a judge case: main holds b.txt beside a.txt (a card's build changes a.txt alone, so b.txt is outside
# its diff), and the stubs keep what they were asked. The stub reviewer is Codex's (x), so the judge is Claude's: a
# Claude call with the review's read-only tools is the judge, its prompt kept in $STUB/judge-asked, its answer
# $STUB/judge.<its number>; any other Claude call is a session, as in lib.sh.
judging() { # <issues json> [on | off: the control record's judge, on when not given] [a kind it always accepts]...
  setup "$1"; cksum < "$R/.conveyor/project.json" > "$STUB/pack.sum"
  loop control judge "${2:-on}" >/dev/null && loop control judge always "${@:3}" >/dev/null || fail "control judge did not take the judge's settings"
  echo b > "$R/b.txt"; git -C "$R" add b.txt; git -C "$R" commit -qm b; git -C "$R" push -q origin main
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  # stub: the shared claude has no judge session (--tools Read,Grep,Glob) that keeps its prompt and answers each judge
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
case "$*" in *"--tools Read,Grep,Glob"*)
  cat > "$STUB/judge-asked"; echo "$*" >> "$STUB/judges"; [ ! -f "$STUB/judge-cmd" ] || . "$STUB/judge-cmd"
  [ ! -f "$STUB/judge-pre" ] || cat "$STUB/judge-pre"
  jq -cn --rawfile r "$STUB/judge.$(wc -l < "$STUB/judges" | tr -d ' ')" --argjson x "$(cat "$STUB/judge-extra" 2>/dev/null || echo '{}')" '{type: "result", is_error: false, result: $r, usage: {input_tokens: 3, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 2}} + $x'
  exit ;;
esac
cat > "$STUB/brief"; echo "$*" >> "$STUB/sessions"; . "$STUB/build"
echo '{"type":"result","is_error":false,"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":999,"output_tokens":5}}'
EOF
}
rev() { st "select(.issue == $1 and .step == \"review\") | $2"; } # <issue> <jq filter>: of each of its review lines
# One review judged as a card's is (judged()), with no card run, for a case that proves what the judge does with a
# review: a card run pays for the loop, its sessions and waits around the one function.
# The card c<issue>'s worktree holds main with the stub build's change staged (a.txt gains a line 2), the review
# beside it is <review file> (with -, the stub reviewer's next review.<n>, written by review() as a card's review is,
# its prompt in $STUB/asked), and the engine shell is made as `conveyor.sh run` makes one. What judged() prints is in
# <worktree>.fields, with the verdict and counts the card's review line takes from the review after minor(), as
# card() does; the review it leaves is <worktree>.review, and with fix, for a NO-GO, what its fix round is told, as
# card() gives it (donewhen.sh numbered(), fixlines()), is <worktree>.fix. JUDGEISSUE, when set, is the issue's JSON
# that card() gives the judge (whether the card is a review follow-up, and its area). JUDGEWRAP, when set, is run in the
# engine shell before the review (a case's change to an engine function there). Called again on the same issue, it keeps the worktree
# and judges the next review there, as card() judges a card's next review. No case here runs a whole card; the
# snapshot of judged reviews over a fix round is judgesnap.test.sh's.
judgeone() { # <issue> <review file | -> [fix]
  local wt=$T/$CASE/cards/c$1
  mkdir -p "$T/$CASE/cards" && { [ -d "$wt" ] || { git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && . "$STUB/build") && git -C "$wt" add -A; }; } \
    && { [ "$2" = - ] || cp "$2" "$wt.review"; } || fail "the worktree of c$1 could not be made"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && eval "${JUDGEWRAP:-}" && { [ "$2" != - ] || review "$wt" "body of $1" > /dev/null; } \
    && f=$(judged "c$1" "$1" "$wt" "body of $1" '{}' "${JUDGEISSUE:-}") && minor "$wt" "$f" \
    && jq -c --arg v "$(verdict "$wt.review")" --argjson k "$(counts "$wt.review")" '. + {verdict: $v, counts: $k}' <<<"$f" > "$wt.fields" \
    && { [ "${3:-}" != fix ] || [ "$(verdict "$wt.review")" != NO-GO ] || { ids=$(numbered "$wt") && fixlines "$wt" "$ids" > "$wt.fix"; }; } ) \
    || fail "review() or judged() on c$1 failed"
}

jf() { jq -r "$2" "$T/$CASE/cards/c$1.fields"; } # <issue> <jq filter>: of what judged() printed for c<issue> (judgeone)
jr() { cat "$T/$CASE/cards/c$1.review"; }        # <issue>: the review judged() left for c<issue> (judgeone)
# Card c<issue>'s review line in the card records, as card() writes it (reviewlines(), lib/card.sh, keeps the judge
# field whole): from what judged() printed for it (judgeone), or, with round1, an earlier review whose judge gave the
# card its one fix round for a finding of a kind kept off the belt inside its change. A later judged() reads it (issue 3037).
jrecord() { # <issue> [round1]
  { if [ "${2:-}" = round1 ]; then jq -cn '{verdict: "NO-GO", judge: {accepted: [{n: 1, finding: "[P3] a.txt:2 an earlier finding", place: "inside", effect: "self-heals", round1: true}]}}'
    else cat "$T/$CASE/cards/c$1.fields"; fi; } | jq -c --argjson n "$1" '{card: "c\($n)", issue: $n, step: "review", time: "2026-01-01T00:00:00Z", result: .verdict, judge}' >> "$ST/cards.jsonl" \
    || fail "the review line of c$1 could not be written to the card records"
}
