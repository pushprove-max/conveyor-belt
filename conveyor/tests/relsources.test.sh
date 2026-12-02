#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: release-prep's notes draft when the model's first answer names no sources (#1845, relbare() and
# relraw(), lib/relsrc.sh, in relnotes()), and a heading the trace leaves with no line (reltrace()). The fixture is
# release.test.sh's relsetup and relmodels, as these cases run release-prep as the owner does.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# Bug (#1845): 1.13.0's first answer had no source brackets on its lines, the trace left every one out, and the draft
# that reached the notes card had a few lines under empty headings; the answer was removed, so nobody could see why.
# Now a first answer most of whose lines name no source is asked for once more with them (one ask at most: an answer
# that still names none ends the run as giving no notes), each answer is kept in 1.1.0.raw.md beside the draft, and a
# heading left with no line under it is left out of the draft.
t_relsources() {
  local out raw bare=$'# 1.1.0\n\nCards can wait.\n\n## Cards\n\n- You can hold a card.\n- The board is new.'
  relsetup true nonotes; raw=$ST/release/1.1.0.raw.md
  relmodels "$bare" "$bare"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] \
    && grep -qF 'the notes draft could not be written: the model gave no notes: # 1.1.0; nothing run' <<<"$out" \
    || fail "release-prep 1.1.0, both answers with no sources: not asked exactly once more, or not ended as giving no notes: $out; calls $(cat "$STUB/notes-calls" 2>&1)"
  [ "$(grep -c '^<!-- ' "$raw" 2>&1)" = 2 ] && [ "$(grep -cxF -- '- The board is new.' "$raw")" = 2 ] \
    || fail "release-prep 1.1.0, both answers with no sources: the two answers are not kept in $raw: $(cat "$raw" 2>&1)"

  relmodels "$bare" $'# 1.1.0\n\nCards can wait. [#5]\n\n## The Board\n\n- The board is new.\n\n## Cards\n\n- You can hold a card. [#5, #7]'
  out=$(loop release-prep 1.1.0 2>&1) && [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] || fail "release-prep 1.1.0, a first answer with no sources: not asked once more, or the run did not go on to the suite and pass: $out"
  grep -qF 'Most lines of your first answer' "$STUB/notes-prompt.2" && grep -qxF -- '- The board is new.' "$STUB/notes-prompt.2" && grep -q HOLD-BODY "$STUB/notes-prompt.2" \
    || fail "release-prep 1.1.0: the second ask is not given the first answer with the issues: $(cat "$STUB/notes-prompt.2" 2>&1)"
  [ "$(cat "$ST/release/1.1.0.md")" = $'# 1.1.0\n\nCards can wait.\n\n\n\n## Cards\n\n- You can hold a card.' ] \
    || fail "release-prep 1.1.0: the draft is not the second answer traced, with the heading left empty (The Board) left out: $(cat "$ST/release/1.1.0.md" 2>&1)"
  [ "$(grep -c '^<!-- ' "$raw")" = 2 ] && grep -qxF -- '- You can hold a card. [#5, #7]' "$raw" && grep -qxF -- '- You can hold a card.' "$raw" \
    || fail "release-prep 1.1.0: $raw does not hold this run's two answers alone, with their brackets: $(cat "$raw" 2>&1)"
}

# Bug it catches: t_relsources gives only answers with no brackets on any line, so it still passes when relbare()
# asks again only when every line names no source, or also at exactly half. An answer asks again only when more than
# half of its lines (not blank, not headings) end with no source brackets: exactly half, or none, does not.
t_relbare() {
  local d=$T/$CASE f want got; mkdir -p "$d"
  ( . "$SRC/lib/relsrc.sh"
    # Each fixture: whether relbare() holds (0 asks again, 1 does not), then the answer, its lines split by '|'.
    while IFS=';' read -r want f; do
      tr '|' '\n' <<<"$f" > "$d/raw"; relbare "$d/raw"; got=$?
      [ "$got" = "$want" ] || fail "relbare() on the answer '$f': exit $got, wanted $want (0 asks again)"
    done <<'EOF'
1;# 1.1.0||Cards can wait. [#5]|## Cards|- You can hold a card.
0;# 1.1.0||Cards can wait. [#5]|## Cards|- You can hold a card.|- The board is new.
0;# 1.1.0||Cards can wait. [#5] now
1;# 1.1.0||Cards can wait. [#5]|- You can hold a card. [#7]
0;- You can hold a card.
1;# 1.1.0||## Cards
1;
EOF
  )
}
