#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create` starters (issue #3961): Node and Python starters hold the four expected
# files with no external packages, their test commands pass in a fresh git copy, and testcheck() accepts both.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Copy <starter> into a fresh git repo, verify its exact file list, run its test command with no packages installed,
# and verify testcheck() in lib/setup.sh accepts its test file using the schema's default tests.patterns.
starter_check() { # <starter> <product> <test cmd> <output regex> <expected file>... -- <runner argv>...
  local name=$1 prod=$2 tcmd=$3 want_out=$4 want got out rc
  local src_dir=$SRC/starters/$name dst=$T/$CASE/$name files=()
  shift 4
  while [ $# -gt 0 ] && [ "$1" != -- ]; do files+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift || fail "starter_check missing -- for $name"
  [ -d "$src_dir" ] || fail "missing starter directory: $src_dir"
  want=$(printf '%s\n' "${files[@]}" | LC_ALL=C sort)
  # Ignore Python bytecode created when the test runner runs starters/python/test_app.py in place.
  got=$(cd "$src_dir" && find . -type f ! -path '*/__pycache__/*' ! -name '*.py[cod]' | sed 's|^\./||' | LC_ALL=C sort)
  [ "$got" = "$want" ] || fail "$name starter files mismatch: got [$got], want [$want]"
  mkdir -p "$dst" || fail "could not create $dst"
  local f
  for f in "${files[@]}"; do
    mkdir -p "$dst/$(dirname "$f")" && cp -p "$src_dir/$f" "$dst/$f" || fail "could not copy $name starter file $f"
  done
  git -C "$dst" init -q -b main && git -C "$dst" add -A \
    && git -C "$dst" -c user.name=t -c user.email="t${AT}example.com" commit -q -m "Initial starter" \
    || fail "could not initialize fresh git copy for $name starter"
  rc=0; out=$(cd "$dst" && "$@" 2>&1) || rc=$?
  [ "$rc" = 0 ] && grep -qE -- "$want_out" <<<"$out" \
    || fail "$name starter test command ($*) failed or did not run 1 test (rc $rc): $out"
  mkdir -p "$dst/.conveyor" \
    && jq --arg p "$prod" --arg c "$tcmd" 'del(.tests) | .productPaths = [$p] | .test.command = $c' \
      "$SRC/lib/test-pack.json" > "$dst/.conveyor/project.json" \
    || fail "could not write default pack for $name starter"
  rc=0
  out=$(
    export CONVEYOR_MAIN=$dst CONVEYOR_CARDS=$T/$CASE/cards
    mkdir -p "$CONVEYOR_CARDS"
    # shellcheck disable=SC1091 # loaded from $SRC
    . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" \
      && . "$HERE/lib/setup.sh" \
      && names \
      && testcheck 2>&1
  ) || rc=$?
  [ "$rc" = 0 ] && [ "$out" = "ok: the pack's tests.patterns match 1 tracked file" ] \
    || fail "testcheck() rejected $name starter (rc $rc): $out"
}

# Bug caught: Node starter was missing a required file, pulled external packages, failed `node --test` in a fresh
# copy, or was rejected by testcheck() under the default tests.patterns.
t_starternode() {
  starter_check node src/ "node --test" '(^|[^0-9])pass 1([^0-9]|$)' \
    .gitignore README.md src/app.mjs test/app.test.mjs \
    -- node --test
}

# Bug caught: Python starter was missing a required file, pulled external packages, failed `python3 -m unittest`
# in a fresh copy with user site packages disabled, or was rejected by testcheck() under the default tests.patterns.
t_starterpython() {
  starter_check python app.py "python3 -m unittest" '^Ran 1 test ' \
    .gitignore README.md app.py test_app.py \
    -- env PYTHONNOUSERSITE=1 python3 -m unittest
}
