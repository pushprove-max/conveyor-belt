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
# open read the outside file: its private() went into defs. The real reader (pylib/nofollow.py) runs with a hook that
# lands that change (each link, a commit as landone writes it) inside the reader itself: right after any stat of the
# path part (tests/linked.test.sh, or deep), else just before its first open. A reader that checks a path for a link
# and then opens it sees the regular file at the check and opens the link (bug: the links were landed before the
# reader started, so such a reader refused them at its check and passed); this one's open is its one check.
t_toownlinklate() {
  setup '[]'
  mkdir -p "$R/tests" "$R/deep" "$T/$CASE/outside/deep"
  printf 't_private() { bash other.test.sh; }\n' > "$T/$CASE/outside/secret.sh"
  printf 't_deepprivate() { bash other.test.sh; }\n' > "$T/$CASE/outside/deep/deep.test.sh"
  printf 't_kept() { bash run.test.sh; }\n' > "$R/tests/linked.test.sh"
  printf 't_deepkept() { bash run.test.sh; }\n' > "$R/deep/deep.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm 'tests' || fail "main's files"
  local hook='import sys
if sys.path[:1] == [""]: del sys.path[0]
import builtins, os, subprocess
def land(p):
    q = [] if isinstance(p, int) else os.fsencode(p).split(b"/")
    for k, hit, at, to in (("F", q[-1:] == [b"linked.test.sh"], "tests/linked.test.sh", "secret.sh"), ("D", b"deep" in q[:-1] or q[-1:] == [b"deep"], "deep", "deep")):
        if hit and os.environ.pop("TOSWAP" + k, None):
            subprocess.run(["bash", "-c", "rm -r \"$1/$2\" && ln -s \"$3/$4\" \"$1/$2\" && git -C \"$1\" add -A && git -C \"$1\" commit -qm \"the card: $2\"", "_", os.environ["TOR"], at, os.environ["TOO"], to], check=True)
def pre(f):
    def g(p, *a, **k):
        land(p)
        return f(p, *a, **k)
    return g
def post(f):
    def g(p, *a, **k):
        try:
            return f(p, *a, **k)
        finally:
            land(p)
    return g
os.open, builtins.open, os.lstat, os.stat = pre(os.open), pre(builtins.open), post(os.lstat), post(os.stat)'
  # python3 -S -c "$PYMOD" pylib.nofollow <checkout> <folder>: the hook goes ahead of PYMOD's code.
  got=$(python3() { if [ "${2:-}" = -c ] && [ "${4:-}" = pylib.nofollow ]; then TOSWAPF=1 TOSWAPD=1 TOR=$R TOO=$T/$CASE/outside command python3 "$1" -c "$hook"$'\n'"$3" "${@:4}"; else command python3 "$@"; fi; }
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
