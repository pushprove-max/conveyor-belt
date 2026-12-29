#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3175): a key of .conveyor/test-links.json with a ** path part links each file under it at any depth,
# in a card's list (listcmd(): linksto()) and in testsel() narrow of a landing,
# while a * still stays in one folder; the pack check refuses a key whose ** is not a whole path part.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# A project without test links paid for the full cache read on every selection.
t_linkabsent() {
  setup '[]'
  rm -f "$R/.conveyor/test-links.json" || fail "remove fixture links"
  fx_in 'tc_allreads() { touch "$STUB/read"; }
    [ ! -f "$R/.conveyor/test-links.json" ] && linksto "$R" <<<a.txt'
  [ "$RC" = 0 ] && [ ! -e "$STUB/read" ] || fail "linksto read manifests without links: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a key matched within one folder only, so src/x/** gave a file 7 folders deep no linked test, in the
# card's list and in narrow selection (testsel() read only the key that is the path), and main went red. Bug it catches
# too: src/x/* began to cross a /, so src/x/a/b.ts got its test.
t_linkanydepth() {
  setup '[]'
  linkset '{"src/x/**": ["t/deep.test.sh"], "src/x/*": ["t/flat.test.sh"]}'
  mkdir -p "$R/src/x/a/b/c/d/e/f/g" "$R/t"
  fx_wt 'echo two >> src/x/a/b/c/d/e/f/g/probe.ts; echo two >> src/x/a/b.ts' \
    src/x/a/b/c/d/e/f/g/probe.ts one src/x/a/b.ts one t/deep.test.sh '# deep' t/flat.test.sh '# flat'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'listcmd "$FXWT"; printf "%s\n" "$TEST_FILES" > "$T/$CASE/card"
    git -C "$FXWT" commit -qm probe && testsel "$FXWT" narrow HEAD^ HEAD | tail -n +2 > "$T/$CASE/push"'
  grep -qx t/deep.test.sh "$T/$CASE/card" || fail "the card's list left out t/deep.test.sh, linked by src/x/**: $(cat "$T/$CASE/card" "$T/$CASE/run.out")"
  grep -qx t/deep.test.sh "$T/$CASE/push" || fail "narrow selection left out t/deep.test.sh, linked by src/x/**: $(cat "$T/$CASE/push" "$T/$CASE/run.out")"
  ! grep -qx t/flat.test.sh "$T/$CASE/card" "$T/$CASE/push" || fail "src/x/* matched src/x/a/b.ts: $(cat "$T/$CASE/card" "$T/$CASE/push")"
}

# Bug it catches (self-heals list): mainlinks(), the tests a card's run again adds once main moved, looked a main: key
# up as the changed path alone, so main:src/x/** gave src/x/a/b.ts no test. The exact key main:src/y.ts still links.
t_linkmainglob() {
  setup '[]'
  linkset '{"main:src/x/**": ["t/deep.test.sh"], "main:src/y.ts": ["t/flat.test.sh"]}'
  mkdir -p "$R/src/x/a" "$R/t" && printf '# deep\n' > "$R/t/deep.test.sh" && printf '# flat\n' > "$R/t/flat.test.sh" \
    && git -C "$R" add t && git -C "$R" commit -qm tests && git -C "$R" rev-parse HEAD > "$T/$CASE/from" \
    && echo one > "$R/src/x/a/b.ts" && echo one > "$R/src/y.ts" && git -C "$R" add src && git -C "$R" commit -qm main \
    || fail "main's commits could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mainlinks "$CONVEYOR_MAIN" "$(cat "$T/$CASE/from")" > "$T/$CASE/got"'
  [ "$(paste -sd ' ' - < "$T/$CASE/got")" = 't/deep.test.sh t/flat.test.sh' ] \
    || fail "after main changed src/x/a/b.ts and src/y.ts, mainlinks() did not give t/deep.test.sh (main:src/x/**) and t/flat.test.sh (main:src/y.ts): $(cat "$T/$CASE/got" "$T/$CASE/run.out")"
}

# Bug it catches: linkslive() dropped src/x/**'s link to t/deep.test.sh once t/deep.test.sh had a pass on record, so a
# file added in a new subtree under src/x, which no pass read, got no linked test. A literal key's link to the same
# test with the same pass is still dropped (#1829), so the glob key is the cause.
t_linkglobpass() {
  setup '[]'
  linkset '{"src/x/**": ["t/deep.test.sh"], "src/y.ts": ["t/deep.test.sh"]}'
  mkdir -p "$R/t"
  fx_wt 'mkdir -p src/x/a/b/c/d/e/f/g && echo new > src/x/a/b/c/d/e/f/g/probe.ts && git add src/x' t/deep.test.sh '# deep'
  # The program on disk, as jqran() (lib/paths.sh) reads linkslive.jq at this checkout's commit (RAN), not the change.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'JQRAN["$RAN:linkslive.jq"]=$(<"$CODE/jq/linkslive.jq") || exit 1
    LASTPASS=$(printf "t/deep.test.sh\tt/deep.test.sh") && cachemanifests || exit 1
    printf "%s\n" src/x/a/b/c/d/e/f/g/probe.ts | linksto "$FXWT" > "$T/$CASE/glob"; echo src/y.ts | linksto "$FXWT" > "$T/$CASE/lit"'
  grep -qx t/deep.test.sh "$T/$CASE/glob" || fail "linksto() left out t/deep.test.sh for a new file under src/x/** after its pass: $(cat "$T/$CASE/glob" "$T/$CASE/run.out")"
  [ ! -s "$T/$CASE/lit" ] || fail "the literal key src/y.ts kept its link to a test whose pass did not read it: $(cat "$T/$CASE/lit")"
}

# Bug it catches: a key with ** inside a path part (a/b**) passed the pack check, and the readers then took it as a
# glob of one folder; the check names the key. The same pack with a whole ** part passes, so the key is the cause.
t_linkbadkey() {
  mkdir -p "$T/$CASE/p" && cp "$FIXTURE/project.json.tmpl" "$T/$CASE/p/project.json" || fail "the pack could not be copied"
  echo '{"src/x/**": ["t/a.test.sh"]}' > "$T/$CASE/p/test-links.json"
  out=$(bash "$SRC/lib/pack.sh" check "$T/$CASE/p/project.json" 2>&1) || fail "pack.sh check refused the key src/x/**: $out"
  echo '{"src/x/**": ["t/a.test.sh"], "a/b**": ["t/a.test.sh"]}' > "$T/$CASE/p/test-links.json"
  out=$(bash "$SRC/lib/pack.sh" check "$T/$CASE/p/project.json" 2>&1) && fail "pack.sh check passed the key a/b**"
  grep -qF 'the key "a/b**" has ** inside a path part' <<<"$out" || fail "pack.sh check did not name the key a/b**: $out"
}

# Bug it catches: brokeby() (lib/mainred.sh) weighs a landing that changed only documents by testdocs(), which dropped
# a link key ending in ** (docs/**) as no document, and gave README.md/**/** to git's glob, which leaves out README.md
# that the links match; so the landing that changed a linked document was not found to have broken the test. Bug it
# catches too (self-heals list): guide/**/*.*d/** gives the glob guide/**/*.*d, which alone matches guide/intro.md, and
# testdocs() dropped it, as it ends in neither * nor a document's extension.
t_linkdocspecs() {
  setup '[]'
  mkdir -p "$R/docs" "$R/guide" "$R/t" && printf 'one\n' > "$R/docs/configuration.md" && printf 'one\n' > "$R/README.md" \
    && printf 'one\n' > "$R/guide/intro.md" && printf '# a\n' > "$R/t/a.test.sh" && git -C "$R" add docs guide README.md t \
    || fail "main's files could not be staged"
  linkset '{"README.md/**/**": ["t/a.test.sh"], "docs/**": ["t/a.test.sh"], "guide/**/*.*d/**": ["t/a.test.sh"]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && mapfile -t d < <(testdocs t/a.test.sh HEAD "") && git ls-files -- "${d[@]}" > "$T/$CASE/docs"'
  grep -qx docs/configuration.md "$T/$CASE/docs" || fail "testdocs() left out docs/configuration.md, linked by docs/**: $(cat "$T/$CASE/docs" "$T/$CASE/run.out")"
  grep -qx README.md "$T/$CASE/docs" || fail "testdocs() left out README.md, linked by README.md/**/**: $(cat "$T/$CASE/docs" "$T/$CASE/run.out")"
  grep -qx guide/intro.md "$T/$CASE/docs" || fail "testdocs() left out guide/intro.md, linked by guide/**/*.*d/**: $(cat "$T/$CASE/docs" "$T/$CASE/run.out")"
}
