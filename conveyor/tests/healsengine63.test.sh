#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault or of
# its caller: the findings of the lint gate that `conveyor.sh lint` fails again (lintgate(), lintreport()), the idle
# turn that skips the pick while a card may wait on an issue of another repository (pickidle(), pickfar()) and the
# Done-when check after a narrow gate fix (checkedgate()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The lint cases' command: a line that begins with `fn` opens a function and a line `end` closes it; a function with
# over 3 lines between them is the complexity finding "C901 too many lines (<n>)" on its `fn` line. main's a.c holds
# <main's lines>, and the card's change is <the card's edit>. The gate (lintgate(), its ratchet and lintfound()) and
# `conveyor.sh lint` are real; the fix session is a stub that makes <the fix's edit> in the worktree and runs that
# lint: its output and `lint=<exit>` go to $T/$CASE/lint, and the gate's lint.found and lint.old, as the session saw
# them, to $T/$CASE/found and $T/$CASE/old.
h63lint() { # <main's lines> <the card's edit> <the fix's edit>
  setup '[]'
  cat > "$STUB/lint" <<'EOF'
awk 'FNR == 1 {s = 0} /^fn/ {s = FNR; n = 0; next} /^end/ {if (s && n > 3) {print FILENAME ":" s ": C901 too many lines (" n ")"; r = 1}; s = 0; next} s {n++} END {exit r}' "$@"
EOF
  tune --arg l "bash $STUB/lint {files}" '.lint = {commands: [{files: ["*.c"], complexity: ["C901"], run: $l}]}'
  fx_wt "$2" a.c "$1"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'checked() { :; }
    session() { (cd "$1" && '"$3"'); cp "$1.briefs/lint.found" "$T/$CASE/found"; cp "$1.briefs/lint.old" "$T/$CASE/old"
      (cd "$1" && bash "$HERE/conveyor.sh" lint > "$T/$CASE/lint" 2>&1); echo "lint=$?" >> "$T/$CASE/lint"; echo "{}"; }
    lintgate c7 7 "$FXWT" "{}" prompt br'
}
# Bug it catches: main's a.c has an old function over the limit (line 1, "(4)"); the card adds a new one (line 7, "(5)"),
# which the gate reports. The fix session shortens it below the limit, the file still changed, and its
# `conveyor.sh lint` exited 1 on the old, unchanged function: the gate's entry in lint.found matched it, as the two
# texts differ only in numbers. The gate keeps the old one, which main has too, in lint.old, so the entry passes it.
t_h63lintold() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  h63lint "$(printf 'fn\n1\n2\n3\n4\nend')" "printf 'fn\n1\n2\n3\n4\n5\nend\n' >> a.c" 'sed -i "8,9d" a.c'
  grep -qx 'lint=0' "$T/$CASE/lint" \
    || fail "with the new function fixed, conveyor.sh lint failed the old, unchanged one of main (a.c:1): $(cat "$T/$CASE/lint" "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/found" 2>&1)" = '{"n":1,"file":"a.c","code":"C901","text":"C901 too many lines (5)","at":null}' ] \
    && [ "$(cat "$T/$CASE/old" 2>&1)" = '{"n":1,"file":"a.c","code":"C901","text":"C901 too many lines (4)","at":1}' ] \
    || fail "the gate did not write the new function to lint.found and main's old one to lint.old: $(cat "$T/$CASE/found" "$T/$CASE/old" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches (review E2): the card changes the header of a short function of main and adds 5 lines in it, so the
# gate reports the function on the changed header (at null). The fix session changes the header back alone: the
# function is still too long, and the gate still fails it on a line it no longer changes, but `conveyor.sh lint`
# matched an entry of at null only to a finding on a changed line, so it let the session end.
t_h63linthead() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  h63lint "$(printf 'fn\n1\nend')" "printf 'fn \n1\na\nb\nc\nd\ne\nend\n' > a.c" 'sed -i "1s/ \$//" a.c'
  [ "$(cat "$T/$CASE/found" 2>&1)" = '{"n":1,"file":"a.c","code":"C901","text":"C901 too many lines (6)","at":null}' ] && [ ! -s "$T/$CASE/old" ] \
    || fail "the gate did not write the function on the changed header alone to lint.found: $(cat "$T/$CASE/found" "$T/$CASE/old" "$T/$CASE/run.out" 2>&1)"
  grep -qx 'lint=1' "$T/$CASE/lint" && grep -qxF '  a.c:1: C901 too many lines (6)' "$T/$CASE/lint" \
    || fail "with the header changed back and the function still too long, conveyor.sh lint did not fail a.c:1: $(cat "$T/$CASE/lint" "$T/$CASE/run.out" 2>&1)"
}

# The idle turn of a `serve` in run()'s variables (pickidle()): an empty turn, the issues asked. h63keep keeps the pick
# inputs of the turn with the time now, as pickkept() does after a full pick that found nothing, and says kept, or
# none when there are no inputs (pickinputs() failed: a card may wait on an issue of another repository).
H63IDLE='serve=1 asking=1 now=running running=0 issues="[]"; declare -A mine=()
  h63keep() { local h; h=$(pickinputs "[]") && echo "$EPOCHSECONDS $h" > "$PICKINPUTS" && echo kept || echo none; }
  h63idle() { pickidle && echo skip || echo full; }
'
# Bug it catches: a refused control now replaced the last pick's parent lines with those of the queue without the hold.
t_h63nowparent() {
  local id=c20261201T000001-t-0 out
  setup "[$(issue 5 2026-01-01)]"
  mkdir -p "$ST/testactions"
  echo '{}' > "$ST/pickparents"
  printf '%s\n' '[{"number": 7, "body": "Depends on: #5\n"}]' > "$STUB/closed-issues.json"
  jq -cn --arg id "$id" '{cards: [{id: $id, card: null, held: true, parent: 7, label: "Review follow-up of #7",
    title: "f", body: "", time: "2026-12-01T00:00:01Z", labels: []}]}' > "$ST/testactions/cards.json" || fail "the record of cards"
  out=$(loop control now "$id" 2>&1) && fail "control now $id accepted a follow-up waiting on #5"
  [[ $out == *"waits on an open issue its parent"* ]] || fail "control now $id refused for the wrong reason: $out"
  [ "$(cat "$ST/pickparents")" = '{}' ] || fail "control now $id changed the last pick's parent lines"
}
h63followup() {
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$ST/testactions"
  jq -cn --arg id "$id" --arg dep "$dep" '{cards: [{id: $id, parent: 7, label: "Review follow-up of #7",
    title: "f", body: "Depends on: \($dep)", labels: []}]}' > "$ST/testactions/cards.json" || fail "the follow-up record"
  fx_in 'append "$(line '"$dep"' 0 picked ok "{}")"'
}
# A named card still on the belt must keep the Depends on refusal.
t_h63nowdep() {
  local id=c20261201T000001-t-0 dep=c20261201T000002-t-0 out
  h63followup
  out=$(loop control now "$id" 2>&1) && fail "control now accepted $id waiting on $dep"
  [[ $out == *"waits on what its \`Depends on:\` lines name ($dep) until each lands or closes; nothing changed"* ]] || fail "wrong dependency refusal: $out"
}
# The refusal missed the split part and kept naming the dependency after it landed.
t_h63nowsplit() {
  local id=c20261201T000001-t-0 dep=c20261201T000002-t-0 part=c20261201T000003-t-0 out h why
  h63followup
  why="waits until the split parts of #7 that are on the belt or ready have landed ($part)"
  fx_in 'append "$(line '"$part"' 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"'
  out=$(loop control now "$id" 2>&1) && fail "control now accepted $id waiting on both cards"
  [[ $out == *"($dep) until each lands or closes"*"$why"* ]] || fail "missing one of the two waits: $out"
  h=$(git -C "$R" rev-parse HEAD) || fail "main head"
  fx_in 'append "$(line '"$dep"' 0 landed ok "{\"sha\":\"'"$h"'\"}")"'
  out=$(loop control now "$id" 2>&1) && fail "control now accepted $id waiting on $part"
  [[ $out == *"$why"* && $out != *"$dep"* ]] || fail "wrong split part refusal: $out"
}
# Bug it catches: pickfar() read the far issues of an entry's own body alone, so a review follow-up whose closed parent
# #7 depends on other/repo#600 let the idle turn skip the pick, and #600's closing waited up to PICKFULL seconds; then
# every closed parent counted as waiting, so a follow-up whose closed parent names only #5 made each idle turn pick
# and ask GitHub for #7 again. The pick (testpick(), a look) keeps #7's lines; GitHub's answer (issuesask()) is
# stubbed. Before a pick read them, there are no inputs; with #5, the turn skips; with other/repo#600, no inputs.
t_h63pickidleparent() {
  setup '[]'
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "c20261201T000001-t-0", card: null, parent: 7, label: "Review follow-up of #7", title: "f", body: "",
    time: "2026-12-01T00:00:01Z", labels: []}]}' > "$ST/testactions/cards.json" || fail "the record of cards"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$H63IDLE"'
    h63ask() { H63BODY=$1; issuesask() { printf "{\"data\": {\"repository\": {\"i7\": {\"body\": \"%s\"}}}}\n" "$H63BODY"; }; TCPROBE=1 testpick "[]" > /dev/null 2>> "$T/$CASE/pick.err"; }
    h63keep; h63ask "Depends on: #5"; h63keep; h63idle; h63ask "Depends on: other/repo#600"; h63keep; h63idle
    pickfar "[{\"number\": 7, \"body\": \"Depends on: other/repo#600\"}]" && echo far'
  [ "$(paste -sd' ' "$T/$CASE/run.out")" = 'none kept skip none full far' ] \
    || fail "the idle turn did not pick for a follow-up whose closed parent was not read or names other/repo#600, or did not skip for one whose parent names #5 (want none kept skip none full far): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: pickfar() counted every card that had not landed, so a blocked card past its one retry, which
# testpick() never takes again but by a retry, made each idle turn a full pick that asked GitHub for other/repo#600.
# The entry that no card took yet still counts.
t_h63pickidleblocked() {
  setup '[]'
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "c20261201T000001-t-0", card: "c20261201T000002-t-0", title: "f", body: "Depends on: other/repo#600",
    time: "2026-12-01T00:00:01Z", labels: []}]}' > "$ST/testactions/cards.json" || fail "the record of cards"
  jq -cn '{card: "c20261201T000002-t-0", issue: 0, step: "blocked", time: "2026-12-01T00:00:02Z", tokens: {claude: 0, codex: 0},
    result: "failed", sha: "", reason: "build: it failed again"}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$H63IDLE"'
    h63keep; h63idle; jq -c ".cards[0].card = null" "$TACARDS" > "$TACARDS.n" && mv "$TACARDS.n" "$TACARDS" && h63keep'
  [ "$(paste -sd' ' "$T/$CASE/run.out")" = 'kept skip none' ] \
    || fail "the idle turn picked for a blocked card the pick cannot take, or skipped for the entry no card took (want kept skip none): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: after a narrow gate fix (a lint fix) edited page.md, which the saved reply's D1 line cites, while
# the evidence still held, checkedgate() fell back to checked() and its DWFIX session, as any change to a cited file
# (by its name alone, so another folder's page.md too) did; and (review E1) when the fix took page.md out of the
# card, the check put it in its notes, not as a failed item, and checkedgate() kept D1 met. dwsave(), dwsaved(),
# checkedgate(), donewhen() and dwagain() are real.
t_h63gatecited() {
  setup '[]'
  fx_wt 'echo new >> page.md' page.md old
  jq -cn '{number: 7, title: "t", body: "## Done when\n- page.md names the step"}' > "$T/$CASE/issue" || fail "the issue"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i=$(cat "$T/$CASE/issue"); dwsave "$FXWT" "$i" "$(printf "%s\n" "## Done when" "D1 met: page.md names the step")"
    checked() { echo "checked() and its DWFIX"; }; record() { echo "fix line"; }; ownerwait() { :; }; checkedrest() { echo "rest"; }
    echo more >> "$FXWT/page.md"; checkedgate c7 7 "$FXWT" "$i" prompt fix "{}"
    rm "$FXWT/page.md"; checkedgate c7 7 "$FXWT" "$i" prompt fix "{}"'
  [ "$(cat "$T/$CASE/run.out")" = $'fix line\nrest\nchecked() and its DWFIX' ] \
    || fail "a lint fix that edited a cited file whose evidence still held started a DWFIX, or one that took the cited file out did not (want fix line, rest, checked()): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h32233454a7da. Bug it catches: when a size split restores an existing file to HEAD (moving a cited
# test case to a follow-up slice), the file still exists on disk so donewhen() leaves no note and checkedgate() kept
# the stale D1 claim without falling back to checked() and DWFIX. Dropping an unrelated file keeps D1 met.
t_h63gatesplit() {
  setup '[]'
  fx_wt 'echo new >> page.md; echo x >> other.md' page.md old other.md old
  jq -cn '{number: 7, title: "t", body: "## Done when\n- page.md names the step"}' > "$T/$CASE/issue" || fail "the issue"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i=$(cat "$T/$CASE/issue"); dwsave "$FXWT" "$i" "$(printf "%s\n" "## Done when" "D1 met: page.md names the step")"
    checked() { echo "checked() and its DWFIX"; }; record() { echo "fix line"; }; ownerwait() { :; }; checkedrest() { echo "rest"; }
    git -C "$FXWT" restore --source=HEAD --staged --worktree -- other.md
    DWDROPPED=other.md checkedgate c7 7 "$FXWT" "$i" prompt fix "{}"
    git -C "$FXWT" restore --source=HEAD --staged --worktree -- page.md
    echo kept >> "$FXWT/other.md"
    DWDROPPED=page.md checkedgate c7 7 "$FXWT" "$i" prompt fix "{}"'
  [ "$(cat "$T/$CASE/run.out")" = $'fix line\nrest\nchecked() and its DWFIX' ] \
    || fail "a size split dropping a cited existing file did not fall back to checked(), or dropping an unrelated file did (want fix line, rest, checked()): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h38b9fc206542. Bug it catches: a closed parent with an invalid `Depends on:` line was omitted from
# pickparents (same as an unreadable parent), so pickfar() forced a full pick on every idle turn even though no remote
# issue can make the follow-up ready. The follow-up stays unpicked, and an unreadable closed parent still forces a pick.
t_h63pickidlebadparent() {
  setup '[]'
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [{id: "c20261201T000001-t-0", card: null, parent: 7, label: "Review follow-up of #7", title: "f", body: "",
    time: "2026-12-01T00:00:01Z", labels: []}]}' > "$ST/testactions/cards.json" || fail "the record of cards"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$H63IDLE"'
    issuesask() { printf "{\"data\": {\"repository\": {\"i7\": {\"body\": \"Depends on: #5 6\"}}}}\n"; }
    out=$(TCPROBE=1 testpick "[]" 2>> "$T/$CASE/pick.err"); [ -z "$out" ] || echo "picked:$out"
    h63keep; h63idle
    issuesask() { return 1; }
    TCPROBE=1 testpick "[]" > /dev/null 2>> "$T/$CASE/pick.err"
    h63keep; h63idle'
  [ "$(paste -sd' ' "$T/$CASE/run.out")" = 'kept skip none full' ] \
    || fail "a closed parent with invalid Depends on forced a full pick on idle turns, picked the follow-up, or an unreadable parent skipped (want kept skip none full): $(cat "$T/$CASE/run.out")"
}
