#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the brief of a slice of a split holds its parent issue as it is now (parentbrief(), lib/paths.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Per-name Git searches repeated the same scans. A batch must keep same-named files,
# overlapping functions, shared call lines and test hints separate.
t_briefbatch() {
  setup '[]'
  tune '.test.map = "off" | .tests.patterns = ["*.test.sh"]'
  mkdir -p "$R/one" "$R/two"
  echo 'batchrun() { :; }' > "$R/one/helper.sh"
  echo 'batchrunmore() { :; }' > "$R/two/helper.sh"
  printf '%s\n' 'source "${BASH_SOURCE[0]%/*}/helper.sh"' 'if batchrun; then batchrunmore; fi' > "$R/one/use.sh"
  printf '%s\n' 'source helper.sh' 'source two/helper.sh' 'batchrunmore; batchrun' '# batchrun' > "$R/use.sh"
  echo 'echo batchrunmore' > "$R/hint.test.sh"
  git -C "$R" add one two use.sh hint.test.sh || fail "track brief batch files"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in 'git() {
      case " $* " in *" ls-files "*) echo list >> "$STUB/search" ;; *" grep "*) echo grep >> "$STUB/search" ;; esac
      command git "$@"
    }
    briefsgbin() { echo ast >> "$STUB/search"; return 1; }
    startbrief "$R" "{\"body\":\"one/helper.sh two/helper.sh batchrun() batchrunmore()\"}"'
  local b
  b=$(grep '^- `' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$b" = '- `one/helper.sh`: named in one/use.sh:1
- `two/helper.sh`: named in use.sh:2
- `batchrun()`: defined in one/helper.sh:1; called in one/use.sh:2, use.sh:3
- `batchrunmore()`: defined in two/helper.sh:1; called in one/use.sh:2, use.sh:3; tests naming it (hints only, map off): hint.test.sh' ] ||
    fail "wrong batched references: $(cat "$T/$CASE/run.out")"
  [ "$(<"$STUB/search")" = $'list\ngrep\ngrep\nast' ] || fail "repeated brief searches: $(cat "$STUB/search")"
}

# The text searches spent minutes on minified lines whose syntax results already replaced them.
t_briefcovered() {
  setup '[]'
  tune '.test.map = "off" | .tests.patterns = ["*.test.js"]'
  echo 'const briefprobe = () => 1' > "$R/min.test.js"
  echo 'briefprobe 1' > "$R/use.sh"
  git -C "$R" add min.test.js use.sh || fail "track brief search files"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in 'briefsg() {
      printf "file\tmin.test.js\nbriefprobe\tdef\tjavascript\tmin.test.js:1:const briefprobe = () => 1\n"
    }
    grep() {
      case "$*" in
        *briefprobe*) tee -a "$STUB/searched" | command grep "$@" ;;
        *) command grep "$@" ;;
      esac
    }
    startbrief "$R" "{\"body\":\"briefprobe()\"}"'
  [ "$RC" = 0 ] && grep -Fxq -- '- `briefprobe()`: defined in min.test.js:1; called in use.sh:1; tests naming it (hints only, map off): min.test.js' "$T/$CASE/run.out" ||
    fail "lost syntax definition, text caller or test hint: $(cat "$T/$CASE/run.out")"
  grep -q '^use.sh:' "$STUB/searched" && ! grep -q '^min.test.js:' "$STUB/searched" ||
    fail "text search must only see uncovered files: $(cat "$STUB/searched")"
}

# Bug it catches: combined briefsg() rules dropped a second symbol on the same line, emitted rules for absent
# languages, passed unmapped extensions to ast-grep, or lost briefsgout() text fallback for .txt and unknown extensions.
t_briefsgfilter() {
  local real_sg=${BOARDPY%/*}/ast-grep wrap=$T/$CASE/sgwrap log=$T/$CASE/sg
  [ -x "$real_sg" ] || real_sg=$(command -v ast-grep 2>/dev/null) || fail "ast-grep binary not available"
  setup '[]'
  tune '.test.map = "off"'
  printf 'export function fooFn() {}\nexport function barFn() {}\n' > "$R/lib.js"
  printf '// fooFn(0)\nconst s = "barFn(0)";\nfooFn(1) + barFn(2);\n' > "$R/use.js"
  printf 'fooFn(3)\n' > "$R/notes.txt"
  printf 'barFn(4)\n' > "$R/extra.xyz"
  printf 'fooFn(5)\n' > "$R/doc.md"
  git -C "$R" add lib.js use.js notes.txt extra.xyz doc.md || fail "track briefsgfilter files"
  cat > "$wrap" <<EOF
#!/usr/bin/env bash
rule=''
while [ \$# -gt 0 ]; do
  case \$1 in
    --rule) rule=\$2; shift 2 ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
grep '^id: ' "\$rule" | sed 's/^id: //' | LC_ALL=C sort >> "$log.ids"
printf '%s\n' "\$@" | LC_ALL=C sort >> "$log.files"
exec "$real_sg" scan --rule "\$rule" --json=stream --inspect entity -- "\$@"
EOF
  chmod +x "$wrap"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in "briefsgbin() { printf '%s\\n' '$wrap'; }
    startbrief \"\$R\" '{\"body\":\"fooFn() barFn()\"}'"
  [ "$RC" = 0 ] || fail "startbrief failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(tr '\n' ' ' < "$log.ids")" = "call-javascript def-javascript " ] ||
    fail "expected only combined javascript rules, got: $(cat "$log.ids")"
  [ "$(tr '\n' ' ' < "$log.files")" = "lib.js use.js " ] ||
    fail "unmapped files passed to ast-grep: $(cat "$log.files")"
  grep -Fxq -- '- `fooFn()`: defined in lib.js:1; called in notes.txt:1, use.js:3' "$T/$CASE/run.out" &&
    grep -Fxq -- '- `barFn()`: defined in lib.js:2; called in extra.xyz:1, use.js:3' "$T/$CASE/run.out" ||
    fail "wrong syntax/fallback brief output: $(cat "$T/$CASE/run.out")"
  ! grep -q 'doc.md' "$T/$CASE/run.out" || fail "Markdown file leaked into brief callers: $(cat "$T/$CASE/run.out")"
}

# The stand-in issue of slice 1 of a split of #<parent>, a card with no GitHub issue, as splitcards() (lib/slices.sh)
# writes it, to $STUB/slice.<parent>.json, and, unless <nosplit>, the split line of card c1 that split #<parent> and
# the entry in the cards record that makes card c2 (brief_parentbrief()'s) one of its parts.
slice_parentbrief() { # <parent> [nosplit]
  local tc=$ST/testactions/cards.json
  mkdir -p "$ST/testactions" && { [ -n "${2:-}" ] || { jq -cn --argjson p "$1" '{card: "c1", issue: $p, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: ""}' >> "$ST/cards.jsonl" \
    && { [ -s "$tc" ] || echo '{"cards": []}' > "$tc"; } && jq --argjson p "$1" '.cards += [{card: "c2", parent: $p, label: "Split part of #\($p)"}]' "$tc" > "$tc.new" && mv "$tc.new" "$tc"; }; } \
    || fail "the split line of #$1 could not be written"
  jq -cn --argjson p "$1" '{number: 0, title: "part of \($p)", labels: [], milestone: null,
    body: "Follow-up of #\($p): slice 1 of 2. Conveyor card c1 split #\($p) under the rule Split large issues.\n\n## Done when\n- the part of \($p) is built"}' \
    > "$STUB/slice.$1.json" || fail "the stand-in issue of the slice of #$1 could not be written"
}
# The brief brief() (lib/session.sh) makes for card c2 of the issue in $STUB/<file>, as cardopen() makes it, to
# $T/$CASE/<file>.brief.
brief_parentbrief() { # <file>
  fx_in 'brief c2 "$(<"$STUB/'"$1"'")" HDR > "$T/$CASE/'"$1"'.brief"'
  [ "$RC" = 0 ] || fail "brief() of $1 failed (exit $RC), so its card would block: $(cat "$T/$CASE/run.out")"
}

# A queued slice lost its parent's ruling and the yes up its follow-up chain when GitHub stopped answering.
t_parentqueue() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq '.body = "Follow-up to #6 (Conveyor card c0-6).\nOwner ruling: keep X"') \
    <(issue 6 2026-01-01 | jq '.body = "Visible change approved: yes"'))"
  slice_parentbrief 5
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'asked >/dev/null && issuesaved || exit 1
    gh_run() { echo "$*" >> "$STUB/asked"; return 1; }
    card() {
      local SLICEP SLICEJ j
      j=$(<"$STUB/slice.5.json")
      slicepre "$j" "$1"
      [[ $SLICEJ == *"Owner ruling: keep X"* ]] && inherit "$j" > "$STUB/yes"
    }
    startpicked c2 0 "$issues"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/asked" ] && jq -e '.from == 6 and .line == "Visible change approved: yes"' "$STUB/yes" >/dev/null ||
    fail "queued slice lost #5 or #6 or asked GitHub: $(cat "$T/$CASE/run.out" "$STUB/asked" 2>/dev/null)"
}

# A review follow-up of a closed issue blocked at its start, as the picked queue holds open issues only: its Chain
# paragraph, its yes and the mockup above it were lost. The card's own issue is still read from the queue alone.
t_parentclosed() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq '.body = "Follow-up to #6 (Conveyor card c0-6)."') \
    <(issue 6 2026-01-01 | jq '.body = "Follow-up to #7 (Conveyor card c0-7).\n\nVisible change approved: yes\n\n## Chain\n- the plan -> the Board shows it"'))"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'asked >/dev/null && issuesaved || exit 1
    issues=$(jq -c "map(select(.number != 6))" <<<"$issues") && printf "%s\n" "$issues" > "$ISSUES" || exit 1
    mkdir -p "$MOCKUPS" && echo "<p>plan</p>" > "$MOCKUPS/7.html" || exit 1
    card() {
      local j; j=$(ghissue 5) || return 1
      inherit "$j" > "$STUB/yes"; chainbrief "$j" > "$STUB/chain" || return 1
      cardmockup "$STUB/wt" 5 "$j" || return 1
      ! ghissue 6 2>/dev/null
    }
    startpicked c2 0 "$issues"'
  [ "$RC" = 0 ] && jq -e '.from == 6' "$STUB/yes" >/dev/null && [ -s "$STUB/chain" ] ||
    fail "the follow-up of the closed #6 lost its yes or its Chain paragraph (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -Fxq '<p>plan</p>' "$STUB/wt.mockup.html" || fail "the follow-up lost the mockup of #7 through closed #6"
}

# Parent discovery must reuse the one read and cannot crowd a slice out of either list.
t_parentdiscovery() {
  local i b
  setup "$(issue 5 2026-01-01 | jq -cs '.[0].title = "a1.sh a1()" |
    .[0].body = ([range(1;23) | "a\(.).sh a\(.)()"] | join(" "))')"
  slice_parentbrief 5
  jq '.title = "z.sh z()"' "$STUB/slice.5.json" > "$STUB/part"
  for i in z a{1..22}; do
    printf '%s() { echo ok; }\n' "$i" > "$R/$i.sh"
    printf 'source %s.sh\n%s\n' "$i" "$i" >> "$R/use.sh"
  done
  git -C "$R" add use.sh z.sh a{1..22}.sh || fail "track the named files"
  tune '.test.map = "links.json"'
  echo '{"a1.sh":["a.test.sh"]}' > "$R/links.json"
  fx_in 'cardissueof() { cat "$STUB/part"; }
    ownedget() { echo "$1" >> "$STUB/parents"; jq -c ".[0]" "$STUB/issues.json"; }
    depsback() { printf "%s\n" "$more"; return 1; }
    cardtree() { wt=$R; go=next; }
    gh() { echo extra >> "$STUB/parents"; return 1; }
    card c2 0'
  b=$(<"$T/$CASE/run.out")
  [ "$(<"$STUB/parents")" = 5 ] && [[ $b == *'`a1.sh`: named in use.sh:'*'mapped test files a.test.sh'* ]] &&
    grep -q '^- `a1()`: .*called in use.sh:.*mapped test files a.test.sh' <<<"$b" &&
    grep -q '^- `z.sh`:' <<<"$b" && grep -q '^- `z()`:' <<<"$b" &&
    [ "$(grep -c '^- `.*\.sh`:' <<<"$b")" = 20 ] && [ "$(grep -c '^- `.*()`:' <<<"$b")" = 20 ] ||
    fail "expected one parent read, slice first and 20 distinct files and functions: $b"
}

# With mapping off, a test can name a function without calling it. Exempt files must not get size warnings.
t_briefhints() {
  setup '[]'
  tune '.test.map = "off" | .tests.patterns = ["*.test.sh"] |
    .lint = {commands: [{files: ["*.sh"], size: {file: 20, exempt: ".size-exempt"}}]}'
  printf '# line %s\n' {1..19} > "$R/near.sh"
  printf '# line %s\n' {1..20} > "$R/free.sh"
  echo free.sh > "$R/.size-exempt"
  echo 'echo target' > "$R/name.test.sh"
  echo 'echo targetExtra' > "$R/other.test.sh"
  git -C "$R" add near.sh free.sh .size-exempt name.test.sh other.test.sh || fail "track named files"
  fx_in 'startbrief "$R" "{\"body\":\"near.sh free.sh target()\"}"'
  local b
  b=$(<"$T/$CASE/run.out")
  [[ $RC == 0 && $b == *'`near.sh`: lines left: 1 (limit 20)'* &&
    $b == *'`target()`: tests naming it (hints only, map off): name.test.sh'* &&
    $b != *other.test.sh* && $b != *'mapped test files'* ]] &&
    ! grep -q 'free.sh.*lines left' <<<"$b" || fail "wrong size or test hints: $b"
}

# A stale landing must not replace a newer off-main commit. Both local dependency forms need usable hints.
t_briefprevious() {
  local first last off id=c20261101T000000-part-0 b
  setup '[]'
  tune '.tests.patterns = ["*.test.sh"]'
  printf 'before() {\n  echo old\n}\n' > "$R/lib.sh"
  git -C "$R" add lib.sh && git -C "$R" commit -qm first || fail "first landing"
  first=$(git -C "$R" rev-parse HEAD)
  printf 'before() {\n  echo privateBody\n}\nadded() { :; }\n' > "$R/lib.sh"
  echo before > "$R/lib.test.sh"
  git -C "$R" add lib.sh lib.test.sh && git -C "$R" commit -qm second || fail "second landing"
  last=$(git -C "$R" rev-parse HEAD)
  off=$(git -C "$R" commit-tree 'HEAD^{tree}' -p HEAD -m other) || fail "off-main commit"
  printf '%s\t0\t%s\t2026-11-01\n' "$id" "$first" > "$ST/landed.tsv"
  jq -cn --arg a "$first" --arg b "$last" --arg off "$off" '
    {issue:1,step:"landed",sha:$b,time:"2026-11-02"},
    {issue:2,step:"landed",sha:$off,time:"2026-11-03"},
    {issue:3,step:"blocked",sha:$a,time:"2026-11-04"}' >> "$ST/cards.jsonl"
  jq -cn --arg a "$first" '2,4 | {card:"c0-\(.)",issue:.,step:"landed",sha:$a,time:"2026-11-01"}' >> "$ST/retried.jsonl"
  jq -cn --arg id "$id" '{body:"Depends on: #1 #2 #3 #4\nDepends on: \($id)"}' > "$STUB/part"
  # Independent split parts must appear once, without an unrelated landing or a sibling ahead of HEAD.
  jq -cn --arg a "$first" --arg off "$off" '
    {issue:9,step:"split",result:"split",split:{filed:[1,5,6]}},
    (5,6,7 | {issue:.,step:"landed",sha:(if . == 6 then $off else $a end),time:"2026-11-04"})' >> "$ST/cards.jsonl"
  fx_in 'startbrief "$R" "$(<"$STUB/part")" "{\"number\":9}"'
  b=$(<"$T/$CASE/run.out")
  [[ $b == *"#5 ($(git -C "$R" rev-parse --short "$first"))"* && $b != *'#6'* && $b != *'#7'* && $b != *'#1 ('*'#1 ('* ]] ||
    fail "wrong landed siblings: $b"
  [[ $b == *'# Landed predecessor changes'*"#1 ($(git -C "$R" rev-parse --short "$last"))"*'functions: before,added'*'tests: lib.test.sh'*'files: lib.sh'*"$id ($(git -C "$R" rev-parse --short "$first"))"* &&
    $b == *"#4 ($(git -C "$R" rev-parse --short "$first"))"* && $b != *'#2'* && $b != *'#3'* && $b != *privateBody* ]] || fail "wrong predecessor hints: $b"
  touch "$R"/another-long-file-name-{1..100}
  git -C "$R" add another-long-file-name-{1..100} && git -C "$R" commit -qm many || fail "large landing"
  jq -cn --arg a "$(git -C "$R" rev-parse HEAD)" '{issue:1,step:"landed",sha:$a,time:"2026-11-05"}' >> "$ST/cards.jsonl"
  fx_in 'startbrief "$R" "$(<"$STUB/part")"'
  b=$(<"$T/$CASE/run.out")
  [[ $b == *another-long-file-name*... && ${#b} -le 2000 ]] || fail "large landing was not bounded: $b"
}

# Bug: a split part's brief held only the slice's own text, not its parent issue's, so the owner's ruling in the parent
# never reached the part's build session or its reviewer, and three parts blocked asking for what it had ruled.
# A follow-up that is not a slice ("Follow-up to #N") gets no parent text.
t_parentruling() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "## Design\n- one reader\n\nOwner ruling: keep X"'))"
  slice_parentbrief 5
  jq -cn '{number: 0, title: "fu", labels: [], milestone: null, body: "Follow-up to #5 (Conveyor card c0-5). Its last review said NO-GO."}' > "$STUB/fu.json"
  brief_parentbrief slice.5.json; brief_parentbrief fu.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *$'## The parent issue #5 (as it is now)\nIts rulings and Design apply to this part. Where they and this part\'s text differ, the owner\'s latest ruling wins.\n\n### #5: title 5\n\n## Design\n- one reader\n\nOwner ruling: keep X\n\n# Card record\n'* ]] \
    || fail "the brief of slice 1 of #5 does not hold #5's ruling under the parent heading, inside the request (before # Card record): $b"
  [[ $b == *'- the part of 5 is built'*'## The parent issue #5'* ]] || fail "the parent's text does not come after the slice's own text: $b"
  ! grep -q 'The parent issue' "$T/$CASE/fu.json.brief" || fail "a follow-up that is no slice got a parent heading: $(cat "$T/$CASE/fu.json.brief")"
}

# Bug it catches (review of #2605): the parent was read on the claim of the part's opening line alone, so a part naming
# #8, an open issue Conveyor never split (never picked: held, never released), got #8's text as its parent's ruling.
t_parentunsplit() {
  setup "$(jq -cs . <(issue 8 2026-01-01 | jq -c '.body = "Owner ruling: keep X"'))"
  slice_parentbrief 8 nosplit
  brief_parentbrief slice.8.json
  local b; b=$(<"$T/$CASE/slice.8.json.brief")
  [[ $b == *'The parent issue #8 could not be read.'* && $b != *'keep X'* ]] || fail "a part naming #8, which no split line splits, got #8's text: $b"
}

# Bug it catches (review of #2605): the archive moved the split line of #5 to the ended list while its part still
# waited, and the part read only the live and retried records, so its brief said #5 could not be read.
t_parentarchived() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "Owner ruling: keep X"'))"
  slice_parentbrief 5
  fx_in 'mkdir -p "$ARCHIVE" && jq -cR "fromjson? | objects | select($ENDSEL)" "$ST/cards.jsonl" > "$ENDED" && : > "$ST/cards.jsonl" && ! grep -qF "\"step\":\"split\"" <<<"$(stdb ask issue retried 5 -- issue cards 5)"'
  [ "$RC" = 0 ] && grep -qF '"step":"split"' "$ST/archive/ended.jsonl" || fail "the split line of #5 was not moved from the live records to the ended list: $(cat "$T/$CASE/run.out")"
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *$'## The parent issue #5 (as it is now)\nIts rulings'*'Owner ruling: keep X'* ]] || fail "a part whose parent's split line is in the ended list did not get #5's text: $b"
  # Bug it catches (review of #2605): jq stopped at the archived split line, so the live records of #5 after it, more
  # than a pipe holds, were written to a closed pipe, and with pipefail the part said #5 could not be read.
  jq -cn 'range(3000) | {card: "c9", issue: 5, step: "retried", time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ("r" * 400)}' >> "$ST/cards.jsonl" \
    || fail "the later records of #5 could not be written"
  brief_parentbrief slice.5.json
  b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'Owner ruling: keep X'* ]] || fail "a part whose parent's split line is in the ended list, with 1.2 MB of #5's records after it, did not get #5's text: $b"
}
# Bug it catches (review E1): slicepart() (lib/paths.sh) piped the records into a jq that stops at the match, so with
# the split line of #5 that filed part #6 in the ended list and more of #5's records after it than a pipe holds, the
# reader got SIGPIPE, and with pipefail #6, a GitHub issue the split filed, said #5 could not be read (and so lost the
# lint gate's yes that #5's text gives, lintcalled(), lib/lint.sh, which reads #5 the same way).
t_parentarchivedfiled() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "Owner ruling: keep X"'))"
  mkdir -p "$ST/archive" && jq -cn '{card: "c1", issue: 5, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {verdict: "split", filed: [6]}}' > "$ST/archive/ended.jsonl" \
    && jq -cn 'range(3000) | {card: "c9", issue: 5, step: "retried", time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ("r" * 400)}' >> "$ST/cards.jsonl" \
    && jq -cn '{number: 6, title: "part of 5", labels: [], milestone: null, body: "Follow-up of #5: slice 1 of 2. Conveyor card c1 split #5 under the rule Split large issues.\n\n## Done when\n- the part of 5 is built"}' > "$STUB/part6.json" \
    || fail "the archived split line of #5, the later records of #5 or part #6 could not be written"
  brief_parentbrief part6.json
  local b; b=$(<"$T/$CASE/part6.json.brief")
  [[ $b == *$'## The parent issue #5 (as it is now)\nIts rulings'*'Owner ruling: keep X'* ]] \
    || fail "part #6, filed by a split of #5 in the ended list with 1.2 MB of #5's records after it, did not get #5's text: $b"
}

# Bug it catches (self-heals batch): slicepart() (lib/paths.sh) read the ended list and #5's records whole into a shell
# variable before jq, after wassplit() had read and held the same list once. Now jq reads them as they come. The ended
# list is a FIFO whose writer keeps it open until jq has started on it (an event barrier: a reader that holds the whole
# list first starts jq only after the writer closes, so the writer's ceiling ends and writes "late").
t_slicepartstream() {
  local d=$T/$CASE p w
  setup "$(jq -cs . <(issue 5 2026-01-01))"
  mkfifo "$d/ended" || fail "the ended FIFO could not be made"
  (
    exec {w}> "$d/ended"
    printf '%s\n' '{"card":"c1","issue":5,"step":"split","time":"2026-11-01T00:00:00Z","result":"split","split":{"verdict":"split","filed":[6]}}' >&"$w"
    # On timeout (a non-streaming reader), close $d/ended while keeping ev_wait's fd open so jq's ev_signal still returns.
    ev_wait jqstarted "$(loadlimit 10)" 2>/dev/null || { echo late > "$d/late"; exec {w}>&-; ev_wait jqstarted "$(loadlimit 10)" 2>/dev/null; }
  ) &
  p=$!
  # The jq of slicepart() (the one that reads .filed) signals the shared event barrier as it starts.
  fx_in 'jq() { case $* in *.filed*) ev_signal jqstarted ;; esac; command jq "$@"; }
    READ_ENDED="'"$d"'/ended" slicepart 5 6; echo "slicepart: $?"'
  [ "$(cat "$d/run.out")" = 'slicepart: 0' ] || kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null
  [ ! -e "$d/late" ] && [ "$(cat "$d/run.out")" = 'slicepart: 0' ] \
    || fail "slicepart() did not start jq on the ended list before the list ended, or did not find #6 filed by #5's split: late=$([ -e "$d/late" ] && echo yes || echo no) $(cat "$d/run.out")"
}

# Bug it catches (review of #2605): the part read its parent live from GitHub, so an edit made after the owner released
# #5, which relbody() keeps out of the card's own issue, reached the part as the owner's ruling. The part gets the
# released text; with that text not kept, it gets none, and the brief says the parent could not be read.
t_parentreleased() {
  local was=$'## Design\n\nOwner ruling: keep X'
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "## Design\n\nOwner ruling: drop X"'))"
  jq -c --arg s "$(printf '%s' "$was" | p_sha256)" '.released["5"] = {at: "2026-11-01T00:00:00Z", sum: $s}' \
    "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the released entry of #5 could not be written"
  mkdir -p "$ST/released-bodies" && printf '%s' "$was" > "$ST/released-bodies/5.md" && printf 'title 5' > "$ST/released-bodies/5.title" || fail "the released body of #5 could not be kept"
  slice_parentbrief 5
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'Owner ruling: keep X'* && $b != *'drop X'* ]] || fail "the slice of #5, released as 'keep X' and edited to 'drop X' after, did not get the released text alone: $b"
  rm -f "$ST/released-bodies/5.md"
  brief_parentbrief slice.5.json
  b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'The parent issue #5 could not be read.'* && $b != *'keep X'* && $b != *'drop X'* ]] || fail "with the released text of #5 not kept, the slice's brief gave #5's text or did not say it could not be read: $b"
}

# Bug it catches (self-heals list): the part read its parent from the open issues the pick read (ISSUES), which
# land-branch does not read again, so a ruling the owner saved on GitHub after that read never reached the part.
t_parentfresh() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "Owner ruling: keep Y"'))"
  jq -c 'map(.body = "Owner ruling: keep X")' "$STUB/issues.json" > "$ST/issues.json" || fail "the pick's list of #5 could not be written"
  slice_parentbrief 5
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'Owner ruling: keep Y'* && $b != *'keep X'* ]] || fail "the part's brief holds #5 as the pick's list had it ('keep X'), not as GitHub has it now ('keep Y'): $b"
}

# Bug it catches (self-heals list, P0): an owner's `control hold` of an umbrella took its released entry out (a later
# pick then its kept text), and relbody() gave the text GitHub shows now, so a retried part got the title and body an
# outside author wrote after the owner's yes. With no released sum, an outside author's parent is not read.
t_parentheld() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.title = "edited title" | .body = "Owner ruling: drop X" | .authorAssociation = "NONE" | .author = {login: "x"}'))"
  jq -c '.held = [5]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "#5 could not be held"
  slice_parentbrief 5
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'The parent issue #5 could not be read.'* && $b != *'drop X'* && $b != *'edited title'* ]] \
    || fail "the slice of #5, an outside author's issue held with no released entry, got its text now or did not say it could not be read: $b"
}

# Bug it catches (self-heals list, P0, E6 before the upgrade): the owner released a collaborator's #5, a card split
# it, and the old `control hold 5` took the released entry out and the old cleanup removed the kept text. With no sum
# and no kept text, sliceget() read every author but an outside one, so a retried part got the title and body the
# collaborator edited after the yes. That state is the same as a collaborator's issue queued with no yes, so the
# owner chose to refuse both: with no kept yes, only the owner's own parent is read. The part says it could not be read.
t_parentcollab() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.title = "edited title" | .body = "Owner ruling: drop X" | .authorAssociation = "COLLABORATOR" | .author = {login: "x"}'))"
  jq -c '.held = [5]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "#5 could not be held"
  slice_parentbrief 5
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'The parent issue #5 could not be read.'* && $b != *'drop X'* && $b != *'edited title'* ]] \
    || fail "the slice of #5, a collaborator's split issue with no released entry and no kept text, got its text now or did not say it could not be read: $b"
}

# Bug it catches (review of self-heals entry hefd5eef2d23f): a collaborator's #4, queued and split with no release
# (no released sum, no kept text), whose card start's read failed (SLICEJ ""). cardmockup() (lib/mockup.sh) read #4
# again through relbody() alone, which gives that text unchanged, so the collaborator's edit to follow up #2 gave the
# slice #2's stored mockup as the approved spec. It is refused as sliceget() refuses it: the slice gets no mockup.
t_parentcollabmockup() {
  setup "$(jq -cs . <(issue 4 2026-01-01 | jq -c '.body = "Follow-up to #2 (Conveyor card c1-2)" | .authorAssociation = "COLLABORATOR" | .author = {login: "x"}'))"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$MOCKUPS" && echo "<p>m</p>" > "$MOCKUPS/2.html" || exit 9
    SLICEP=4 SLICEJ=""
    cardmockup "$T/$CASE/wt" 5 "{\"number\": 5, \"body\": \"Follow-up of #4: slice 1 of 2. Conveyor card c1-4\"}"; echo "cardmockup rc $?"'
  grep -qx 'cardmockup rc 0' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/wt.mockup.html" ] \
    || fail "a slice whose never-released collaborator parent names #2 got #2's mockup: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (review E6, P0): the owner released a collaborator's #5 and a card split it and closed; `control
# hold 5` took the released entry out, and a later pick's cleanup (rehold(), lib/pick.sh) removed the kept text of the
# yes, as #5 was closed with no open card. relbody() then gave the text now, so a retried part got the title and body
# the collaborator wrote after the yes. The cleanup keeps the text of a split issue, and the part is refused.
t_parentheldcollab() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.title = "edited title" | .body = "Owner ruling: drop X" | .authorAssociation = "COLLABORATOR" | .author = {login: "x"}'))"
  mkdir -p "$ST/released-bodies" && printf 'Owner ruling: keep X' > "$ST/released-bodies/5.md" && printf 'big 5' > "$ST/released-bodies/5.title" \
    && jq -c --arg s "$(printf 'Owner ruling: keep X' | p_sha256)" '.startCollaborator = "held" | .released["5"] = {at: "2026-11-01T00:00:00Z", sum: $s}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the release of #5 could not be written"
  slice_parentbrief 5
  jq -cn '{card: "c1", issue: 5, step: "closed", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "split into two parts"}' >> "$ST/cards.jsonl" \
    || fail "the closed line of #5's card could not be written"
  local out b; out=$(loop control hold 5 2>&1) && ! jq -e '.released["5"]' "$ST/control.json" >/dev/null || fail "control hold 5 did not take #5's released entry out: $out"
  fx_in 'rehold "[]"'
  [ "$RC" = 0 ] && [ -e "$ST/released-bodies/5.md" ] || fail "rehold '[]' (#5 closed) removed the kept text of #5, which a card split (exit $RC): $(cat "$T/$CASE/run.out")"
  brief_parentbrief slice.5.json
  b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *'The parent issue #5 could not be read.'* && $b != *'drop X'* && $b != *'edited title'* ]] \
    || fail "the slice of #5, a collaborator's split issue held after its yes and cleaned up by a pick, got the text edited after the yes or did not say it could not be read: $b"
}

# Bug it catches (review of #2605): the release kept only the body, so a title the author changed after the owner
# released #5 reached the part's brief and the card's own issue (relbody(), lib/pick.sh) as the request. The release
# (relsums(), lib/control.sh) keeps the title too; the part and the card get that title. A release that kept no title
# (one made before titles were kept) is refused, as the title then cannot be known to be the one released.
t_parentreltitle() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.authorAssociation = "NONE" | .body = "Owner ruling: keep X"'))"
  fx_in 's=$(CONVEYOR_UNLABELED=1 relsums "$(ctl)" 5) && c=$(ctl) && ctlput "$c" "$(jq -c --argjson s "$s" ".released[\"5\"] = {at: \"2026-11-01T00:00:00Z\", sum: \$s[\"5\"]}" <<<"$c")"'
  [ "$RC" = 0 ] || fail "relsums did not release #5 (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c 'map(.title = "drop X now")' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json" || fail "the title of #5 could not be changed"
  slice_parentbrief 5
  brief_parentbrief slice.5.json
  local b; b=$(<"$T/$CASE/slice.5.json.brief")
  [[ $b == *$'### #5: title 5\n\nOwner ruling: keep X'* && $b != *'drop X'* ]] || fail "#5, released as 'title 5' and retitled 'drop X now' after, did not give the part the released title alone: $b"
  fx_in 'relbody 5 "$(ghissue 5)" | jq -r .title'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'title 5' ] || fail "relbody 5 of #5, retitled after the release, did not give the card the released title (exit $RC): $(cat "$T/$CASE/run.out")"
  rm -f "$ST/released-bodies/5.title"
  fx_in 'relbody 5 "$(ghissue 5)"'
  [ "$RC" = 1 ] && grep -qF 'release it again' "$T/$CASE/run.out" || fail "relbody 5 with no title kept at the release did not refuse #5 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (review of #2605): a card read its slice's parent twice, for inherit() and for the brief, and the second
# read could fail after the first gave the ruling. card() runs the slice's card up to its build (cardbuild() here only
# keeps the prompt), with each GitHub read of #5 counted: one read, and both the inherited yes and the brief have #5.
t_parentonce() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "Owner ruling: keep X\nVisible change approved: the owner, 2026-01-02"'))"
  slice_parentbrief 5
  fx_in 'tcadd "" "part of 5" "$(jq -r .body "$STUB/slice.5.json")" "" "Split part of #5" "[]" 5 > /dev/null
    jq ".cards[-1].card = \"cX\"" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS" || exit 3
    rm -f "$ISSUES"; gh() { [ "$1 $2 $3" != "issue view 5" ] || echo read >> "$T/$CASE/reads"; command gh "$@"; }
    cardbuild() { printf "%s" "$sprompt" > "$T/$CASE/prompt"; printf "%s" "$inh" > "$T/$CASE/inh"; go=end; return 0; }
    card cX 0'
  [ "$(cat "$T/$CASE/reads" 2>/dev/null | wc -l | tr -d ' ')" = 1 ] || fail "card cX read #5 from GitHub $(cat "$T/$CASE/reads" 2>/dev/null | wc -l) times, not once (exit $RC): $(tail -n 20 "$T/$CASE/run.out")"
  [ "$(jq -r .from "$T/$CASE/inh" 2>/dev/null)" = 5 ] || fail "card cX did not inherit the yes of #5: $(cat "$T/$CASE/inh" 2>/dev/null); $(tail -n 20 "$T/$CASE/run.out")"
  grep -qxF 'Owner ruling: keep X' "$T/$CASE/prompt" || fail "the prompt of card cX does not hold the ruling of #5: $(cat "$T/$CASE/prompt" 2>/dev/null)"
}

# Bug it catches: a parent body over the limit made the brief grow without end, or was cut with no word of the rest.
# At exactly 12000 characters the body is whole, with no cut line; at 12001 its last character is left out, with one.
t_parentcut() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = ("a" * 11999) + "Z"') <(issue 6 2026-01-01 | jq -c '.body = ("a" * 12000) + "Q"'))"
  slice_parentbrief 5; slice_parentbrief 6
  brief_parentbrief slice.5.json; brief_parentbrief slice.6.json
  local whole cut a; a=$(printf '%11999s' '' | tr ' ' a)
  whole=$(<"$T/$CASE/slice.5.json.brief"); cut=$(<"$T/$CASE/slice.6.json.brief")
  [[ $whole == *$'\n'"${a}Z"$'\n'* && $whole != *'(cut:'* ]] || fail "a parent body of 12000 characters was not held whole with no cut line: $(tail -c 300 <<<"$whole")"
  # The line before the body is blank, so the kept line is exactly 12000 characters, no fewer.
  [[ $cut == *$'\n'"${a}a"$'\n(cut: the rest is in #6)\n'* && $cut != *Q* ]] \
    || fail "a parent body of 12001 characters was not cut at 12000 with the line (cut: the rest is in #6): $(tail -c 300 <<<"$cut")"
}

# Bug it catches: a parent that GitHub does not give (gh prints nothing for #9) blocked the card's brief, or the brief
# said nothing of it.
t_parentunread() {
  setup "[]"
  slice_parentbrief 9
  brief_parentbrief slice.9.json
  local b; b=$(<"$T/$CASE/slice.9.json.brief")
  [[ $b == *$'## The parent issue #9 (as it is now)\nThe parent issue #9 could not be read.'* ]] || fail "the brief does not say the parent #9 could not be read: $b"
  [[ $b == *'- the part of 9 is built'* && $b != *'Its rulings and Design'* ]] || fail "the brief of the slice of #9 lost its own text, or gave the rulings line with no parent: $b"
}

# Bug it catches (#3215): a Chain case of the last part wrote the data it then read, so its stage stayed empty in a
# real run. The brief of a card whose issue has a `## Chain` section holds the paragraph (chainbrief(), lib/session.sh)
# that says each bullet calls the real command; an issue with none, or with the heading only in a fenced example,
# does not get it. The build and review briefs share the issue part. The heading has two blanks after `##`, which
# the filing checks read as a heading (bug: the brief asked for one, so a Chain the filing passed got no paragraph); the
# fenced example follows a `<details>` block, which the strict fence reader refuses (bug: the brief then read the body
# whole, fences and all), and a `<pre>` HTML block holds one more, which GitHub shows as no heading (bug, review E6:
# the loose read kept the lines of an HTML block, so it counted).
t_chainbrief() {
  setup "[]"
  jq -cn '{number: 0, title: "t", labels: [], milestone: null, body: "##  Chain\n- plan decisions: conveyor.sh plan -> the Board shows them"}' > "$STUB/chain.json" \
    && jq -cn '{number: 0, title: "t", labels: [], milestone: null, body: "## Done when\n- it works"}' > "$STUB/none.json" \
    && jq -cn '{number: 0, title: "t", labels: [], milestone: null, body: "<details>\n<summary>s</summary>\nhidden\n</details>\n\nAn example:\n```\n## Chain\n- d: c -> r\n```\n\n<pre>\n## Chain\n- d: c -> r\n</pre>"}' > "$STUB/fenced.json" \
    || fail "the stand-in issues could not be written"
  brief_parentbrief chain.json; brief_parentbrief none.json; brief_parentbrief fenced.json
  local r; r=$(<"$SRC/rules/chain.md")
  [[ $(<"$T/$CASE/chain.json.brief") == *$'# Card record\n'*$'# Chain tests\n'"$r"* ]] || fail "the brief of an issue with a ## Chain section does not hold the paragraph after its card record: $(<"$T/$CASE/chain.json.brief")"
  # Bug it catches (#4813): the paragraph made each bullet a test case, in a feature outside core and risk too.
  grep -qF 'Where `Tests a change needs` or the project'"'"'s own rules ask for a check, it is one test case.' "$T/$CASE/chain.json.brief" || fail "the Chain paragraph asks for a test without the rule: $r"
  ! grep -q 'Chain tests' "$T/$CASE/none.json.brief" || fail "an issue with no ## Chain section got the paragraph: $(<"$T/$CASE/none.json.brief")"
  ! grep -q 'Chain tests' "$T/$CASE/fenced.json.brief" || fail "a ## Chain heading inside a fenced block gave the paragraph: $(<"$T/$CASE/fenced.json.brief")"
}

# Bug it catches (#3215): a review follow-up of an issue with a `## Chain` section holds no copy of that section, so
# its fix session and its review were not told that a Chain case calls the real command. It reads the issues up its
# chain: here a second follow-up, of #6, which follows up #5 (bug: the read stopped at #6, whose body has no Chain).
t_chainfollowup() {
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "## Chain\n- plan decisions: conveyor.sh plan -> the Board shows them"') \
    <(issue 6 2026-01-02 | jq -c '.body = "Follow-up to #5 (Conveyor card c0-5). Its last review said NO-GO."'))"
  jq -cn '{number: 0, title: "fu", labels: [], milestone: null, body: "Follow-up to #6 (Conveyor card c0-6). Its last review said NO-GO."}' > "$STUB/fu.json" \
    || fail "the stand-in follow-up of #6 could not be written"
  brief_parentbrief fu.json
  grep -qF "$(<"$SRC/rules/chain.md")" "$T/$CASE/fu.json.brief" || fail "the follow-up of #6, a follow-up of #5, whose issue has a ## Chain section, got no paragraph: $(<"$T/$CASE/fu.json.brief")"
  # Bug it catches (review E5): gh failed to read the parent #7 (not GitHub's limit), and the brief was made with no
  # paragraph, so the card built and was reviewed without it. No brief is made: the card blocks.
  echo 7 > "$STUB/deleted" \
    && jq -cn '{number: 0, title: "fu", labels: [], milestone: null, body: "Follow-up to #7 (Conveyor card c0-7). Its last review said NO-GO."}' > "$STUB/fu7.json" \
    || fail "the stand-in follow-up of #7 could not be written"
  fx_in 'brief c2 "$(<"$STUB/fu7.json")" HDR'
  [ "$RC" = 1 ] && grep -qF 'issue #7, which this card follows up, could not be read' "$T/$CASE/run.out" \
    || fail "brief() of a follow-up whose parent #7 gh could not read did not fail (exit $RC) naming #7: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h9c2eab120266. Bug it catches: when gh could not read the parent #4 (an HTTP 502, not GitHub's
# limit), cardopen() blocked the follow-up #5 with the generic reason that the brief could not be made, as chainbrief()
# said which issue failed on stderr alone. The block's reason now names #4. The steps before the brief that read other
# state are stubbed, as in ghlimit.test.sh; brief() and chainbrief() are real.
t_chainblockwhy() {
  setup "[$(issue 5 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_cardbrief 'ghissue() { echo "HTTP 502" >&2; return 1; }
    cardissueof() { echo "{\"number\": 5, \"title\": \"fu\", \"labels\": [], \"milestone\": null, \"body\": \"Follow-up to #4 (Conveyor card c1-4)\"}"; }
    cardopen'
  grep -qx 'block: brief: issue #4, which this card follows up, could not be read to find its ## Chain section, so no brief is made' "$T/$CASE/run.out" \
    || fail "the follow-up #5 whose parent #4 gh could not read was not blocked with a reason that names #4: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3896): cardopen() threw away any cardissueof() stderr not matching `conveyor: #<n>` and any brief()
# stderr not matching `conveyor: .*Chain`, replacing both with the same generic three-cause message.
t_briefblockwhy() {
  setup "[$(issue 5 2026-01-01)]"
  local rl=$T/$CASE/rulings.jsonl
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_cardbrief 'cardissueof() { printf "HTTP 502: Bad Gateway\r\n\n" >&2; return 1; }
    cardopen
    cardissueof() { return 1; }
    cardopen
    cardissueof() { echo "conveyor: #5 was held after your yes, so its text is not read; release it again" >&2; return 1; }
    cardopen'
  grep -qxF 'block: brief: could not read #5: HTTP 502: Bad Gateway' "$T/$CASE/run.out" \
    || fail "cardopen() hid cardissueof() stderr behind a generic reason: $(cat "$T/$CASE/run.out")"
  grep -qxF 'block: brief: could not read #5 (no error output)' "$T/$CASE/run.out" \
    || fail "cardopen() did not report silent cardissueof() failure: $(cat "$T/$CASE/run.out")"
  grep -qxF 'block: brief: #5 was held after your yes, so its text is not read; release it again' "$T/$CASE/run.out" \
    || fail "cardopen() changed an existing relbody/saidbody reason: $(cat "$T/$CASE/run.out")"
  tune ".rulings.log = \"$rl\""
  printf '{bad json\n' > "$rl" || fail "rulings fixture could not be written"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_cardbrief 'cardissueof() { echo "{\"number\": 5, \"title\": \"t\", \"labels\": [], \"milestone\": null, \"body\": \"b\"}"; }
    cardopen'
  grep -qF 'block: brief: could not make the brief for #5: jq: error (at ' "$T/$CASE/run.out" && grep -qF "$rl:1)" "$T/$CASE/run.out" \
    || fail "cardopen() hid jq parse error on malformed rulings.log behind a generic reason: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4703): briefprevious() dumped full histories via olds/recs/endedrecs instead of indexed state.db queries.
t_briefprevindexed() {
  local s1 s2 s3 tc b
  setup '[]'
  tc=$ST/testactions/cards.json
  echo 'a() { echo 1; }' > "$R/f.sh" && git -C "$R" add f.sh && git -C "$R" commit -qm c1 || fail "c1"
  s1=$(git -C "$R" rev-parse HEAD)
  echo 'b() { echo 2; }' >> "$R/f.sh" && git -C "$R" add f.sh && git -C "$R" commit -qm c2 || fail "c2"
  s2=$(git -C "$R" rev-parse HEAD)
  echo 'c() { echo 3; }' >> "$R/f.sh" && git -C "$R" add f.sh && git -C "$R" commit -qm c3 || fail "c3"
  s3=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST/archive" "$ST/testactions"
  jq -cn --arg a "$s1" --arg b "$s2" '{card:"cE",issue:9,step:"split",result:"split",time:"2026-11-01",split:{filed:[5]}},
    {card:"cE5",issue:5,step:"landed",sha:$a,time:"2026-11-02"},{card:"cTA",issue:0,step:"landed",sha:$b,time:"2026-11-02"}' > "$ST/archive/ended.jsonl"
  printf 'cT\t6\t%s\t2026-11-02\n' "$s1" > "$ST/landed.tsv"
  jq -cn --arg a "$s1" --arg b "$s2" '{card:"cR",issue:7,step:"landed",sha:$a,time:"2026-11-02"},{card:"cR2",issue:8,step:"landed",sha:$b,time:"2026-11-02"}' > "$ST/retried.jsonl"
  jq -cn --arg c "$s3" '{card:"cA",issue:8,step:"landed",sha:$c,time:"2026-11-02"},{card:"cBad",issue:4,step:"landed",sha:"bad",time:"2026-11-03"}' > "$ST/cards.jsonl"
  echo '{"cards":[{"card":"cTA","parent":9,"label":"Split part of #9"}]}' > "$tc"
  jq -cn '{number:10,body:"Depends on: #4 #6 #7 #8"}' > "$STUB/part"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'olds() { echo olds >> "$STUB/dumps"; return 1; }
    recs() { echo recs >> "$STUB/dumps"; return 1; }
    endedrecs() { echo endedrecs >> "$STUB/dumps"; return 1; }
    briefprevious "$R" "$(<"$STUB/part")" "{\"number\":9}"'
  b=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ ! -e "$STUB/dumps" ] || fail "briefprevious() called full-history dump or failed ($RC): $(cat "$STUB/dumps" 2>/dev/null) $b"
  [[ $b == *"#6 ($(git -C "$R" rev-parse --short "$s1"))"* && $b == *"#7 ($(git -C "$R" rev-parse --short "$s1"))"* &&
    $b == *"#8 ($(git -C "$R" rev-parse --short "$s3"))"* && $b == *"#5 ($(git -C "$R" rev-parse --short "$s1"))"* &&
    $b == *"cTA ($(git -C "$R" rev-parse --short "$s2"))"* && $b != *'#4'* ]] || fail "wrong indexed hints: $b"
}
