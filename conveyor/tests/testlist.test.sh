#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#147, #351): the list of tests a card's run gives test.fileCommand, one file at a time (tests():
# listcmd(), testsel()): the test files the links and the names give the change's files.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Main holds lib/cartsum.js and its test lib/cartsum.test.js, lib/tax.test.js, a test of the same name in a far folder
# (far/cartsum.test.js) and a shared test helper (test/helpers.js); with an argument, that map as
# .conveyor/test-links.json. The pack's test.fileCommand ($STUB/one) adds `one:<the file it was given>` to $STUB/got,
# a line a run.
listsetup() { # [test-links.json]
  local f
  setup '[]'
  for f in lib/cartsum.js lib/cartsum.test.js lib/tax.test.js far/cartsum.test.js test/helpers.js; do mkdir -p "$R/${f%/*}" && echo x > "$R/$f"; done
  # The fixture's .gitignore leaves .conveyor/ out: a project commits its map (mainred.sh testlinks()), so it is added here.
  [ -z "${1:-}" ] || { printf '%s\n' "$1" > "$R/.conveyor/test-links.json" && git -C "$R" add -f .conveyor/test-links.json; } || fail "the map"
  git -C "$R" add -A && git -C "$R" commit -qm files || fail "main's files could not be committed"
  printf '%s\n' 'echo "one:$1" >> "$STUB/got"' > "$STUB/one"
  tune '.test.fileCommand = "bash \"$STUB/one\""'
}
# Card c7's test step, its own tests() as card() runs it, on a change (a shell edit staged in its worktree on main).
listrun() { # <change>
  local wt=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && eval "$1") && git -C "$wt" add -A || fail "the card's change could not be staged"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names || exit 1; tests "$wt" ) > "$T/$CASE/run.out" 2>&1 || fail "the test step failed: $(cat "$T/$CASE/run.out")"
}
listgot() { # <want> <what the list is>
  [ "$(cat "$STUB/got" 2>&1)" = "$1" ] || fail "test.fileCommand was not given $2: $(cat "$STUB/got" 2>&1)"
}

# #367. Bug it catches: a page in a test folder (lib/tests/speed/cartsum-notes.md, a test file by the default tests/
# pattern, as conveyor/tests/speed/<page>.md is) was taken by name for a test of lib/cartsum.js, run as a script and
# failed, and main was marked red for it. The change edits the page beside the source: only lib/cartsum.test.js runs.
t_testlistdoc() {
  listsetup
  mkdir -p "$R/lib/tests/speed" && echo '# Notes' > "$R/lib/tests/speed/cartsum-notes.md" && git -C "$R" add -A && git -C "$R" commit -qm notes \
    || fail "the page could not be committed"
  listrun 'echo y >> lib/cartsum.js; echo more >> lib/tests/speed/cartsum-notes.md'
  listgot 'one:lib/cartsum.test.js' 'the test of the changed file alone, not the page'
}

# #2170. Bug it catches: a red engine case was linked (mainred.sh landingof()) to each file its breaking landing
# changed, a page it read and files in other folders too, so conveyor/README.md, hooks/units.tsx and
# .claude/dashboard/app.js each ran the port tests. Landing one changes those, README.md, lib/z.sh and
# conveyor/lib/card.sh: the engine case gets conveyor/lib/card.sh, the one file in its own folder, alone, though its last
# pass read conveyor/README.md, hooks/units.tsx and .claude/dashboard/app.js;
# a doc test whose pass read README.md still gets it. Landing two changes only files outside the case's folder, one a
# Board test file: all stay but the Board test, which the fallback to every file put on the port test.
t_testlistlinkguard() {
  local r=$T/$CASE/r got f e=conveyor/tests/port.test.sh b=.claude/scripts/__tests__/dashboard-view.lint-rows.test.mjs
  for f in conveyor/README.md README.md hooks/units.tsx .claude/dashboard/app.js conveyor/lib/card.sh lib/z.sh lib/x.sh lib/y.sh "$b"; do mkdir -p "$(dirname "$r/$f")" && echo x > "$r/$f"; done
  git -C "$r" init -q && git -C "$r" add -- conveyor README.md hooks .claude/dashboard lib/z.sh && git -C "$r" commit -qm one && git -C "$r" add -A && git -C "$r" commit -qm two \
    || fail "the fixture could not be made"
  printf '%s\n' "h1"$'\t'"c"$'\t'"$e"$'\tconveyor/README.md\thooks/units.tsx\t.claude/dashboard/app.js' $'h2\tc\tREADME-pages.test.sh\tREADME.md' > "$T/$CASE/passes.tsv"
  got=$( cd "$r" && eval "$(sed -n '/^landingof() {/,/^}/p' "$SRC/lib/mainred.sh")" && maplinked() { :; } && export TESTCACHE=$T/$CASE/passes.tsv
    landingof "$(git rev-parse HEAD~1)" ca 2 "$e" | jq -c '.links | keys'
    landingof "$(git rev-parse HEAD~1)" ca 2 README-pages.test.sh | jq -c '.links | keys | map(select(. == "README.md"))'
    landingof "$(git rev-parse HEAD)" cb 3 "$e" | jq -c '.links | keys' )
  [ "$got" = $'["conveyor/lib/card.sh"]\n["README.md"]\n["lib/x.sh","lib/y.sh"]' ] \
    || fail "landingof() given landing one (README.md, conveyor/README.md, hooks/units.tsx, .claude/dashboard/app.js, conveyor/lib/card.sh, lib/z.sh) for $e and README-pages.test.sh, then landing two (lib/x.sh, lib/y.sh, $b) for $e, its last pass reading conveyor/README.md, hooks/units.tsx and .claude/dashboard/app.js, linked: $got"
}
# #2170. Bug it catches: the project's own links ran the slow port tests on each doc, hook and Board edit, and the
# engine and Board tests on each conveyor/README.md edit. A data check: the links file is the behaviour, with no code to run.
t_testlistlinkhygiene() {
  local got
  got=$(jq -r 'to_entries[] | .key as $k | .value[] | select((test("^conveyor/tests/port[a-z]*\\.test\\.sh$") and ($k | IN("conveyor/lib/card.sh", "conveyor/lib/claim.sh") or test("^conveyor/tests/port[a-z]*\\.test\\.sh$") | not))
      or (test("^conveyor/tests/metrics\\.test\\.sh$") and ($k | test("\\.[Mm][Dd]$"))) or ($k == "conveyor/README.md" and test("^conveyor/tests/|^\\.claude/scripts/__tests__/dashboard")))
      | "\($k) -> \(.)"' "$SRC/../.conveyor/test-links.json" 2>&1)
  [ -z "$got" ] || fail ".conveyor/test-links.json holds bystander links: $got"
  got=$(jq -c '[(.["conveyor/lib/card.sh"] | map(select(startswith("conveyor/tests/port")))), .["docs/units.md"]]' "$SRC/../.conveyor/test-links.json" 2>&1)
  [ "$got" = '[["conveyor/tests/port.test.sh","conveyor/tests/portagain.test.sh","conveyor/tests/portauto.test.sh","conveyor/tests/portfix.test.sh"],[".claude/scripts/__tests__/dashboard.test.sh","README-pages.test.sh"]]' ] \
    || fail ".conveyor/test-links.json lost a genuine link of conveyor/lib/card.sh to the port tests or of docs/units.md to its doc test: $got"
}

# The project's own map wins over the name: .conveyor/test-links.json links lib/cartsum.js to far/cartsum.test.js.
t_testlistmap() {
  listsetup '{"lib/cartsum.js": ["far/cartsum.test.js"]}'
  listrun 'echo y >> lib/cartsum.js'
  listgot 'one:far/cartsum.test.js' 'the test the map links alone'
}
# #712. Bug it catches: docs/configuration.md said a source file the test map does not cover gets its tests by name
# alone, and runs none with no name match, though the links in .conveyor/test-links.json give it tests (t_testlistmap).
# A text check: the claim is in the docs, with no behaviour of its own to run (t_testlistmap runs the links).
t_testlistlinkdocs() {
  local s
  s=$(awk '/^- A source file that the map does not cover/ {on = 1} on && (/^$/ || /^- [^A]/) {exit} on' "$SRC/../docs/configuration.md" | tr '\n' ' ')
  [ -n "$s" ] || fail "docs/configuration.md: the text on a source file the map does not cover is not found"
  [[ $s == *'`.conveyor/test-links.json` links to it'* ]] || fail "docs/configuration.md: the text on a source file the map does not cover does not name its test links: $s"
}
