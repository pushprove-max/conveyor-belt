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

# Bug caught: `project options --json` missed starters from conveyor/starters/, reported GitHub as signed in when
# stand-in gh had no token, reported signed out when auth status failed while gh held a token, failed to report the
# signed-in account name (from auth status or api user), or accepted calls without --json.
t_projectoptions() {
  local nogit=$T/$CASE/nogit bin=$T/$CASE/bin err=$T/$CASE/opts.err home=$T/$CASE/home cfg=$T/$CASE/cfg data=$T/$CASE/data
  local out rc
  mkdir -p "$nogit" "$bin" "$home" "$cfg" "$data"
  # stub: simulates auth token plus signed-out, signed-in, failed auth status, and api user fallback modes.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "auth token")
    case "${STUB_GH_MODE:-out}" in
      out) echo "no oauth token found for github.com" >&2; exit 1 ;;
      in|api|status_fail) echo "stub-token"; exit 0 ;;
      *) echo "unknown STUB_GH_MODE=$STUB_GH_MODE" >&2; exit 2 ;;
    esac ;;
  "auth status")
    case "${STUB_GH_MODE:-out}" in
      out) echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1 ;;
      in)
        printf 'github.com\n'
        printf '  ✓ Logged in to github.com account octocat (keyring)\n'
        printf '  - Active account: true\n'
        exit 0 ;;
      api) exit 0 ;;
      status_fail) echo "dial tcp: lookup api.github.com: no such host" >&2; exit 1 ;;
      *) echo "unknown STUB_GH_MODE=$STUB_GH_MODE" >&2; exit 2 ;;
    esac ;;
  "api user")
    [ "${STUB_GH_MODE:-}" = api ] && { echo "fallbackuser"; exit 0; }
    exit 1 ;;
esac
echo "unexpected stub gh call: $*" >&2
exit 2
EOF
  chmod +x "$bin/gh" || fail "could not chmod gh stub"

  run_opts() {
    local mode=$1
    shift
    : > "$err"
    rc=0
    out=$(cd "$nogit" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN -u GH_HOST \
      HOME="$home" XDG_CONFIG_HOME="$cfg" XDG_DATA_HOME="$data" \
      STUB_GH_MODE="$mode" PATH="$bin:$PATH" bash "$SRC/conveyor.sh" project options "$@" 2>"$err") || rc=$?
  }

  run_opts out --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options signed-out failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: false, account: null}' \
    <<<"$out" >/dev/null || fail "options signed-out JSON mismatch: $out"

  run_opts in --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options signed-in failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: "octocat"}' \
    <<<"$out" >/dev/null || fail "options signed-in JSON mismatch: $out"

  run_opts status_fail --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options status_fail failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: null}' \
    <<<"$out" >/dev/null || fail "options status_fail JSON mismatch: $out"

  run_opts api --json
  [ "$rc" = 0 ] && [ ! -s "$err" ] || fail "options api fallback failed: rc=$rc err=$(cat "$err") out=$out"
  jq -e '.starters == ["node", "python"] and .github == {installed: true, signedIn: true, account: "fallbackuser"}' \
    <<<"$out" >/dev/null || fail "options api fallback JSON mismatch: $out"

  run_opts out
  [ "$rc" = 2 ] && [ -z "$out" ] && grep -q -- '--json' "$err" \
    || fail "options without --json should exit 2: rc=$rc out=$out err=$(cat "$err")"
}
