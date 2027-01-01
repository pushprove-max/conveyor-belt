#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the Data check of an issue the engine files (issueform() with MAIN, lib/issueform.sh, the check of
# pylib/foreman/filing_data.py): gh_write() of one issue, and `conveyor.sh parts <parent> --new` (heldcheck() before the
# first part is filed, then gh_write() with each part's place). The Foreman's own runs of the check are in
# conveyor/foreman/filing-hook.test.sh (t_data) and conveyor/pylib/tests/foreman/test_filing_data.py.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the Data check ran only in the Foreman's filing checks, so an issue the engine filed itself
# (gh_write(): `conveyor.sh parts <parent> --new`, plan preflight, plan file, a card) drew data that nothing writes, and
# a part named a part the split does not have (part 3 of 2) and reached GitHub. A part that names a part of the same
# split (part 1) is filed, as gh_write() is given its place: with none, it read the bullet as one of a lone issue.
t_filingdata() {
  setup '[]'
  local one two out
  one=$'## Cause\nNo plan is stored.\nBenefit: the owner decides.\n## Done when\n- The plan is stored.'
  two=$'## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\nMockup lines: M1-2\n## Controls\n- "Plan": no action\n## Data\n- the plan (M1-M2): written by part <k>; read again: page load only\n## Done when\n- The panel shows the plan.'
  mkdir -p "$R/lib" && printf 'store_put() { :; }\n' > "$R/lib/store.sh" && git -C "$R" add lib/store.sh \
    && printf '%s' "${two/$'## Data\n- the plan (M1-M2): written by part <k>; read again: page load only\n'/}" > "$T/$CASE/nodata" \
    && printf '%s' "${two/part <k>/lib/store.sh:store_put}" > "$T/$CASE/writer" || fail "the fixture could not be made"
  out=$(loop gh-write issue create --title Panel --body-file "$T/$CASE/nodata" 2>&1) && fail "gh-write filed a body that draws data and names no writer: $out"
  grep -qF 'the issue draws data and names no writer: add a `## Data` section' <<<"$out" && [ ! -e "$STUB/filed" ] \
    || fail "gh-write of a body with no Data section did not refuse it before gh, naming the section: $out"
  out=$(loop gh-write issue create --title Panel --body-file "$T/$CASE/writer" 2>&1) && [ -s "$STUB/filed" ] \
    || fail "gh-write refused a writer that is a file and function of MAIN ($R/lib/store.sh store_put): $out"
  # Bug it catches (#3891): issuedata() must pass REPO (--project) so NO_FILE names the checkout and host record, not just "the main checkout".
  mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor" \
    && jq -nc --arg m "$R" '{records: [{repo: "alpha-build", main: $m}]}' > "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json" \
    && printf '%s' "${two/part <k>/lib/no-writer.sh:store_put}" > "$T/$CASE/missing" || fail "the missing-writer fixture could not be made"
  out=$(loop gh-write issue create --title Panel --body-file "$T/$CASE/missing" 2>&1) && fail "gh-write filed a missing writer: $out"
  grep -qF "which is not a file of the main checkout \`$R\` (alpha-build)" <<<"$out" \
    || fail "gh-write missing-writer refusal did not name the checkout path and REPO: $out"
  rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json"
  rm -f "$STUB/filed" "$STUB/subs"
  out=$(loop parts 41 --new Store "$one" Panel "${two/<k>/3}" 2>&1) && fail "parts --new filed a part that names part 3 of 2: $out"
  grep -qF 'part 2: Not run: the `## Data` bullet "- the plan (M1-M2): written by part 3; read again: page load only" names part 3' <<<"$out" && [ ! -e "$STUB/filed" ] \
    || fail "parts --new with part 3 of 2 was not refused before any write, naming the bullet: $out"
  out=$(loop parts 41 --new Store "$one" Panel "$(cat "$T/$CASE/writer")" 2>&1) && [ "$(grep -c . "$STUB/filed" 2>/dev/null)" = 2 ] \
    || fail "parts --new with no written by part bullet and no Chain section did not file both parts: $out; filed: $(cat "$STUB/filed" 2>/dev/null)"
  rm -f "$STUB/filed" "$STUB/subs"
  # Bug it catches: part 2 reads the plan part 1 writes, and no part tested the two together, so each part passed its
  # own tests and the whole drew nothing. The last part's `## Chain` must name the data; a fenced one is an example.
  out=$(loop parts 41 --new Store "$one" Panel "${two/<k>/1}" 2>&1) && fail "parts --new filed a part-written data name with no Chain bullet: $out"
  grep -qF "no Chain bullet joins the plan from part 1 to part 2: add it to the last part's \`## Chain\`" <<<"$out" && grep -qF 'Nothing filed.' <<<"$out" && [ ! -e "$STUB/filed" ] \
    || fail "parts --new with no Chain section was not refused before any write, naming the data: $out"
  out=$(loop parts 41 --new Store "$one" Panel "${two/<k>/1}"$'\n```\n## Chain\n- the plan: conveyor.sh plan show -> the panel shows the plan\n```' 2>&1) \
    && fail "parts --new counted a Chain section in a fenced block: $out"
  grep -qF 'no Chain bullet joins the plan from part 1 to part 2' <<<"$out" && [ ! -e "$STUB/filed" ] \
    || fail "parts --new with a fenced Chain section was not refused before any write: $out"
  out=$(loop parts 41 --new Store "$one" Panel "${two/<k>/1}"$'\n## Chain\n- the plan: conveyor.sh plan show -> the panel shows the plan' 2>&1) \
    && [ "$(grep -c . "$STUB/filed" 2>/dev/null)" = 2 ] \
    || fail "parts --new with part 2 written by part 1 and its Chain bullet did not file both parts: $out; filed: $(cat "$STUB/filed" 2>/dev/null)"
  rm -f "$STUB/filed" "$STUB/subs"
  # Bug it catches: the Chain check cut a `(M<a>-M<b>)` range off the data name of a body with no `Mockup lines:` line,
  # where the Data check reads the range as part of the name, so the Chain bullet of that whole name was not found.
  two=$'## Cause\nThe panel shows no readings.\nBenefit: the owner decides.\n## Controls\n- "Plan": no action\n## Data\n- readings (M3-M9): written by part 1\n## Done when\n- The panel shows the readings.\n## Chain\n- readings (M3-M9): conveyor.sh plan show -> the panel shows the readings'
  out=$(loop parts 41 --new Store "$one" Panel "$two" 2>&1) && [ "$(grep -c . "$STUB/filed" 2>/dev/null)" = 2 ] \
    || fail "parts --new with no Mockup lines and a Chain bullet of the whole data name \"readings (M3-M9)\" did not file both parts: $out"
  # Bugs it catches (#4725): in a project with Local Markdown issues, which have no sub-issues, `parts` filed part 1 on
  # GitHub and then refused to attach it; in one on Jira it sent GitHub's numbers to Jira, which has other issues of them.
  rm -f "$STUB/filed" "$STUB/subs"
  out=$(tuned '.tracker = {"type":"local","storage":"state"}' loop parts 41 --new Store "$one" Panel "$two" 2>&1) \
    && [ "$(grep -c . "$STUB/filed" 2>/dev/null)/$(grep -c . "$STUB/subs" 2>/dev/null)" = 2/2 ] \
    || fail "parts --new of a project with Local Markdown issues did not file and attach both parts on GitHub: $out"
  rm -f "$STUB/subs"
  out=$(tuned '.tracker = {"type":"jira","host":"127.0.0.1:9","project":"ABC"}' loop parts 41 42 2>&1) && [ -s "$STUB/subs" ] \
    || fail "parts of a project on Jira did not attach #42 on GitHub: $out"
  # Bug it catches (#4688): inline-code colons in data names, backticked writers, and multi-writer bullets were refused
  # through gh-write; a missing writer among two must still be refused and named.
  mkdir -p "$R/.claude/scripts" && printf 'def term_parse_session_fields(line):\n    pass\n' > "$R/.claude/scripts/dashboard_term_state.py" \
    && git -C "$R" add .claude/scripts/dashboard_term_state.py || fail "the term fixture could not be made"
  local multi_base=$'## Cause\nThe panel shows stale state.\nBenefit: the owner decides.\n## Controls\n- "Plan": no action\n## Data\n'
  local multi_dw=$'\n## Done when\n- The panel shows current state.'
  printf '%s%s%s\n%s\n%s%s' "$multi_base" \
    '- `DECLINED:`, and `mask_tokens()`: written by #4679' \
    $'\n- (`usage: { tokens, limit, pct }` ...): written by #4629' \
    '- Session fields: written by `.claude/scripts/dashboard_term_state.py:term_parse_session_fields`' \
    '- Two writers: written by `lib/store.sh:store_put` and `.claude/scripts/dashboard_term_state.py:term_parse_session_fields`' \
    "$multi_dw" > "$T/$CASE/multi_good" || fail "the multi_good fixture could not be made"
  rm -f "$STUB/filed"
  out=$(loop gh-write issue create --title Panel --body-file "$T/$CASE/multi_good" 2>&1) && [ -s "$STUB/filed" ] \
    || fail "gh-write refused valid inline-code and two-writer Data bullets: $out"
  printf '%s- Two writers: written by lib/store.sh:store_put, lib/no-such.sh:fn%s' "$multi_base" "$multi_dw" > "$T/$CASE/multi_bad" \
    || fail "the multi_bad fixture could not be made"
  rm -f "$STUB/filed"
  out=$(loop gh-write issue create --title Panel --body-file "$T/$CASE/multi_bad" 2>&1) && fail "gh-write filed a missing second writer: $out"
  grep -qF 'names `lib/no-such.sh`, which is not a file' <<<"$out" && [ ! -e "$STUB/filed" ] \
    || fail "gh-write did not name the missing second writer: $out"
}

# Bug it catches: the refusal of a Data bullet showed the bullet as written, and cardnew() (`conveyor.sh card`) takes
# the last `/issues/<n>` of gh_write's output as the issue it filed: a bullet with an existing issue's link made it say
# that issue was filed, hold it and take its built label off. The card must fail as not filed, holding no issue.
t_filingdatalink() {
  setup '[]'
  local body out
  body=$'## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\nMockup lines: M1-M2\n## Controls\n- "Plan": no action\n## Data\n- the plan: see https://github.com/example/repo/issues/7\n## Done when\n- The panel shows the plan.'
  out=$(loop card Panel "$body" 2>&1) && fail "conveyor.sh card passed a malformed Data bullet with an issue link: $out"
  # tahold() says "#7 is filed, but ..." or "#7 is held ..." when it acts on the issue.
  grep -qF 'the issue could not be filed: ' <<<"$out" && grep -qF 'is not of the form' <<<"$out" && ! grep -qF '#7 is' <<<"$out" \
    && [ ! -e "$STUB/filed" ] || fail "conveyor.sh card took issue 7 from the Data refusal, or did not refuse the bullet: $out"
}
