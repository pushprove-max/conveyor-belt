#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the case names and test file names testowners (lib/testfiles.sh) reads from main's test files, which
# give a runner's failures and flaky entries to the files that define their cases.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# testowners as the snapshot loads it (its . lines and SNAPLIBS, commands/snapshot.sh), in a shell of the case's main
# ($R), printing [defs, refs].
# shellcheck source=/dev/null disable=SC2154 # the snapshot's libraries, by its . lines or its SNAPLIBS list; testowners sets defs and refs
to_owners() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
  && eval "$(grep -e '^\. "\$HERE/lib/' -e '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" \
  && for l in ${SNAPLIBS-}; do . "$HERE/lib/$l.sh" || exit 1; done && testowners \
  && jq -cn --argjson d "$defs" --argjson r "$refs" '[$d, $r]' ); }

# Bug it catches: testowners read main's test files with grep, which follows a link, so a test file committed as a
# link to a file outside the checkout gave that file's functions as its cases (private) and its test file names as
# its own (other.test.sh). A link is read as no file; the checkout's own test file is still read.
t_toownlink() {
  setup '[]'
  mkdir -p "$R/tests" "$T/$CASE/outside"
  printf 't_private() { bash other.test.sh; }\n' > "$T/$CASE/outside/secret.sh"
  printf 't_own() { bash run.test.sh; }\n' > "$R/tests/own.test.sh"
  ln -s "$T/$CASE/outside/secret.sh" "$R/tests/linked.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm 'tests' || fail "main's files"
  got=$(to_owners) || fail "testowners failed: $got"
  [ "$(jq -c '[.[0].private, .[1]["tests/linked.test.sh"]]' <<<"$got")" = '[null,null]' ] \
    || fail "testowners read the file outside main that tests/linked.test.sh links to: $got"
  [ "$(jq -c '[.[0].own, .[1]["tests/own.test.sh"]]' <<<"$got")" = '[["tests/own.test.sh"],["run.test.sh"]]' ] \
    || fail "the checkout's own test file, its case and the runner it names: $got"
}

# Bug it catches: testowners checked main's paths for a link and then opened them again (grep, then git add -u),
# and that open follows a link. A card landed into main's checkout (landone(), lib/claim.sh) in between, replacing
# tests/linked.test.sh with a link to a file outside, or the folder deep with a link to a folder outside, made that
# open read the outside file: its private() went into defs. The stub of the reader (pylib/nofollow.py) lands that change
# (a commit of the links, as landone writes it) at the read, after the listing and every other step, and then runs the
# real reader: its open of each path part is the one check, so no later point is left to swap a link in at.
t_toownlinklate() {
  setup '[]'
  mkdir -p "$R/tests" "$R/deep" "$T/$CASE/outside/deep"
  printf 't_private() { bash other.test.sh; }\n' > "$T/$CASE/outside/secret.sh"
  printf 't_deepprivate() { bash other.test.sh; }\n' > "$T/$CASE/outside/deep/deep.test.sh"
  printf 't_kept() { bash run.test.sh; }\n' > "$R/tests/linked.test.sh"
  printf 't_deepkept() { bash run.test.sh; }\n' > "$R/deep/deep.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm 'tests' || fail "main's files"
  got=$(python3() { if [ "${3:-}" = pylib.nofollow ] && [ ! -L "$R/tests/linked.test.sh" ]; then
      rm "$R/tests/linked.test.sh" && ln -s "$T/$CASE/outside/secret.sh" "$R/tests/linked.test.sh" \
        && rm -r "$R/deep" && ln -s "$T/$CASE/outside/deep" "$R/deep" \
        && git -C "$R" add -A && git -C "$R" commit -qm 'the card: links' || return 2; fi; command python3 "$@"; }
    to_owners) || fail "testowners failed: $got"
  [ -L "$R/tests/linked.test.sh" ] && [ -L "$R/deep" ] || fail "the links were not landed at the read; the case proves nothing: $got"
  [ "$(jq -c '[.[0].private, .[0].deepprivate, (.[1] | [.["tests/linked.test.sh"], .["deep/deep.test.sh"]] | map(. // [] | index("other.test.sh")))]' <<<"$got")" = '[null,null,[null,null]]' ] \
    || fail "testowners read a file outside main that tests/linked.test.sh, or the folder deep, came to link to at the read: $got"
}

# Bug it catches: testowners read main's test files from its index, so an edit not staged in main's checkout was not
# read, while the snapshot keys the owners on git diff HEAD (snapkeys(), lib/snapshot.sh): the Board kept the old
# case name, and staging the edit later gave the same key, so the old owners stayed kept.
t_toownunstaged() {
  setup '[]'
  mkdir -p "$R/tests"
  printf 't_old() { bash run.test.sh; }\n' > "$R/tests/own.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm 'tests' || fail "main's files"
  printf 't_new() { bash run.test.sh; }\n' > "$R/tests/own.test.sh"
  got=$(to_owners) || fail "testowners failed: $got"
  [ "$(jq -c '[.[0].old, .[0].new]' <<<"$got")" = '[null,["tests/own.test.sh"]]' ] \
    || fail "testowners did not read the case renamed, not staged, in main's tests/own.test.sh: $got"
  [ -z "$(git -C "$R" diff --cached --name-only)" ] || fail "testowners staged main's edit: $(git -C "$R" diff --cached --name-only)"
}
