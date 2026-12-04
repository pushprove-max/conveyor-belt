# SPDX-License-Identifier: Apache-2.0
# Case helpers from release.test.sh that other case files use too: each file that uses one sources this file.

# relsetup <full-cmd> [nonotes|<notes text>] [notag]: main's pack names a whole suite (test.full: $STUB/full-cmd, which
# notes the commit it ran on); origin has the release v1.0.0 (its commit names issue #1 and adds a README with the
# sections Cards and The Board; with notag, that commit is not tagged) and two commits after it, the first
# naming issue #5 in its subject, the second issue #7 in a Closes line and adding docs/releases/1.1.0.md (not with
# nonotes; with <notes text>, that text); main has one more commit origin lacks. gh records each call, and `gh issue
# view <n>` prints issue n of the fixture issues (#1, #5, #7). A case that drafts notes writes the model, the stub
# claude. O is origin's head, the commit release-prep must test and post on.
relsetup() {
  setup '[{"number":1,"title":"Old","body":"BEFORE-BODY"},{"number":5,"title":"Hold a card","body":"HOLD-BODY"},{"number":7,"title":"Faster board","body":"FAST-BODY"}]'
  tune '.test.full = ". \"$STUB/full-cmd\""'
  printf 'git rev-parse HEAD > "$STUB/full-at"\n%s\n' "$1" > "$STUB/full-cmd"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$STUB/gh-calls"' \
    '[ "$1 $2" != "issue view" ] || jq -c --argjson n "$3" ".[] | select(.number == \$n)" "$STUB/issues.json"' > "$STUB/gh" # stub: notes each gh call, which the shared gh does not
  printf '# Fixture\n\nREADME-INTRO\n\n## Cards\n\n- A card waits.\n\n## The Board\n\n- A page.\n' > "$R/README.md" && git -C "$R" add README.md \
    && git -C "$R" commit -q -m 'fix: before the release (#1)' && { [ "${3:-}" = notag ] || git -C "$R" tag v1.0.0; } \
    && git -C "$R" commit -q --allow-empty -m 'feat(engine): A new thing (#5)' || fail "the fixture could not be made"
  [ "${2:-}" = nonotes ] || { mkdir -p "$R/docs/releases" && printf '%s\n' "${2:-- A fix}" > "$R/docs/releases/1.1.0.md" && git -C "$R" add docs; } || fail "the fixture could not be made"
  git -C "$R" commit -q --allow-empty -m 'fix: A fix' -m 'Closes #7'
  git -C "$R" push -q origin main && { [ "${3:-}" = notag ] || { git -C "$R" push -q origin v1.0.0 && git -C "$R" tag -d v1.0.0 > /dev/null; }; } \
    || fail "the fixture could not be made"
  git -C "$R" commit -q --allow-empty -m 'feat: Not pushed yet'
  O=$(git -C "$T/$CASE/origin" rev-parse refs/heads/main)
}

# relmodel <answer>: the model (the stub claude) keeps its prompt in $STUB/notes-prompt and answers <answer>, as the
# result of Claude's JSON output. RELFMT, the end of a stub's pipe: as Claude Code does, the JSON output only with
# --output-format json, else only its result. RELCHECK, the start of a stub: it reads the prompt into p, and answers the
# check of a draft's lines against their sources (reltrace()) itself, its prompt added to $STUB/trace-prompt: with the
# numbers of the lines that hold the text in $STUB/unsupported, or none.
RELFMT='{ [[ " $* " == *" --output-format json "* ]] && cat || jq -j .result; }'
RELCHECK='p=$(cat); if grep -q "^Each numbered line below is a line of release notes" <<<"$p"; then printf "%s\n" "$p" >> "$STUB/trace-prompt"
  r=$(grep -F -- "$(cat "$STUB/unsupported" 2>/dev/null || echo NO-LINE)" <<<"$p" | sed -nE "s/^## Line ([0-9]+): .*/\\1/p")
  jq -cn --arg r "${r:-none}" '\''{type: "result", is_error: false, result: ($r + "\n"), num_turns: 1}'\'' | '"$RELFMT"'; exit; fi'
# stub: the drafter, the rewrite and the check are one model call each, answered without a real model
relmodel() { printf '#!/usr/bin/env bash\n%s\nprintf %%s "$p" > "$STUB/notes-prompt"\njq -cn --arg r %q '\''{type: "result", is_error: false, result: ($r + "\\n"), num_turns: 1}'\'' | %s\n' "$RELCHECK" "$1" "$RELFMT" > "$STUB/claude"; }
# relmodels <first answer> <second answer>: as relmodel, but call n answers its nth answer (the second from then on),
# counts the calls in $STUB/notes-calls and keeps call n's prompt in $STUB/notes-prompt.<n> (the check is not counted).
relmodels() {
  rm -f "$STUB"/notes-calls "$STUB"/notes-prompt.*
  # stub: as relmodel's, with a second answer for the rewrite
  printf '#!/usr/bin/env bash\n%s\nn=$(( $(cat "$STUB/notes-calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/notes-calls"\nprintf %%s "$p" > "$STUB/notes-prompt.$n"\na=(%q %q); r=${a[n > 1 ? 1 : 0]}\njq -cn --arg r "$r" '\''{type: "result", is_error: false, result: ($r + "\\n"), num_turns: 1}'\'' | %s\n' "$RELCHECK" "$1" "$2" "$RELFMT" > "$STUB/claude"
}

# cutsetup <full-cmd> [<text>]: for `release`. main's pack names a whole suite ($STUB/full-cmd, which notes the commit
# it ran on); main holds plugin.json (p, 1.0.0) and a marketplace whose entry for p is pinned at v1.0.0 (and another
# plugin's entry), and <text> in old.txt when given; v1.0.0 is tagged there, then a commit adds
# docs/releases/1.1.0.md; origin has main and the tag. gh: `api` reads print $STUB/statuses ([] when there is none);
# `api -X POST` and `release` are noted in $STUB/gh-calls, and the notes file `release` is given is kept as
# $STUB/body. O is main's head, the commit to release.
cutsetup() {
  setup '[]'; tune '.test.full = ". \"$STUB/full-cmd\""'
  printf 'git rev-parse HEAD > "$STUB/full-at"\n%s\n' "$1" > "$STUB/full-cmd"
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = release ] || [[ " $* " == *" -X POST "* ]]; then printf "%s\n" "$*" >> "$STUB/gh-calls"' \
    'while [ $# -gt 0 ]; do [ "$1" != --notes-file ] || cp "$2" "$STUB/body"; shift; done' \
    'elif [ "$1 $2" = "repo view" ]; then echo "{\"visibility\": \"$(cat "$STUB/visibility" 2>/dev/null || echo PRIVATE)\"}"' \
    'else cat "$STUB/statuses" 2>/dev/null || echo "[]"; fi' > "$STUB/gh" # stub: the shared gh has no releases or commit statuses; the visibility as the shared gh gives it
  mkdir -p "$R/.claude-plugin" "$R/docs/releases" && jq -n '{name: "p", version: "1.0.0"}' > "$R/.claude-plugin/plugin.json" \
    && jq -n --arg s "$(printf 'a%.0s' {1..40})" '{name: "m", plugins: [{name: "p", source: {source: "url", url: "https://github.com/o/p.git", ref: "v1.0.0", sha: $s}},
      {name: "q", source: {source: "github", repo: "o/q", ref: "v9.0.0"}}]}' > "$R/.claude-plugin/marketplace.json" \
    && { [ -z "${2:-}" ] || echo "$2" > "$R/old.txt"; } \
    && git -C "$R" add -A && git -C "$R" commit -qm 'the first release' && git -C "$R" tag -a v1.0.0 -m 'Release 1.0.0' \
    && printf '# 1.1.0\n\n## Fixes\n\n- A fix\n' > "$R/docs/releases/1.1.0.md" && git -C "$R" add -A && git -C "$R" commit -qm 'fix: A fix' \
    && git -C "$R" push -q origin main v1.0.0 || fail "the fixture could not be made"
  O=$(git -C "$R" rev-parse HEAD)
}
# cutrefused <version> <reason (grep -E)>...: release exits 1 naming each reason, and nothing is committed, tagged,
# pushed or released. Bug each caller catches: a release cut when that check fails, or one refused that still changed
# something. The checks before the suite each add their reason, so one run can name several.
cutrefused() {
  local out h r v=$1; shift; h=$(git -C "$R" rev-parse HEAD)
  out=$(loop release "$v" 2>&1); [ $? = 1 ] || fail "release was not refused: $out"
  for r; do grep -qE "refused, nothing tagged or released: .*$r" <<<"$out" || fail "the refusal does not say why ($r): $out"; done
  [ "$(git -C "$R" rev-parse HEAD)" = "$h" ] && [ -z "$(git -C "$R" tag -l "v$v")" ] \
    || fail "a refused release committed or tagged: $(git -C "$R" log --oneline -3) $(git -C "$R" tag -l)"
  [ "$(git -C "$T/$CASE/origin" tag -l)" = v1.0.0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] \
    && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null || fail "a refused release pushed or released: $(git -C "$T/$CASE/origin" tag -l) $(cat "$STUB/gh-calls" 2>&1)"
}
