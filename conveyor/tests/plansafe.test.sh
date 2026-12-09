#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3079): a generated plan mockup is untrusted HTML, and the tools that read it run none of its code.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: mockup-diff.mjs --inert ran a mockup's code (an inline <script>, an on* attribute or a local
# <script src>, each adding a button when it runs), or read no controls and no differences of the two pages. With no
# --inert, the Foreman's command for a Board issue's stored mockup (conveyor/foreman/procedures.md, A mockup issue) ran
# the mockup's code too: the same payloads in the page show each button only in the page, so they are live, and the
# mockup still runs none of them. Two CLI runs: the flag is read by main(), and its exit code is part of the behaviour.
t_mockupdiffinert() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs out rc f x
  # Bug it catches (#3148): in a copy with no node_modules (the nightly whole test) jsdom cannot load, so the case
  # failed on `Cannot find module 'jsdom'`, not on its own claim. With no jsdom the comparison cannot run: say so, pass.
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  local add="document.body.insertAdjacentHTML('beforeend', '<button>%s ran</button>');"
  # shellcheck disable=SC2059 # $add is the format: it holds no text from outside the case.
  printf "$add" local > "$d/payload.js"
  for f in mock:Cancel page:Delete; do
    # shellcheck disable=SC2059
    printf "<html><body onload=\"$add\"><h1>Plan</h1><button>Save</button><button>${f#*:}</button><script>$add</script>" attribute inline \
      > "$d/${f%%:*}.html"
    printf '%s\n' '<script src="payload.js"></script></body></html>' >> "$d/${f%%:*}.html"
  done
  rc=0; out=$(node "$md" --inert "$d/mock.html" "$d/page.html" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs --inert of two pages that differ did not exit 1 (rc $rc): $out"
  ! grep -q 'ran' <<<"$out" || fail "mockup-diff.mjs --inert ran the mockup's script payload: $out"
  grep -qx '  button Save' <<<"$out" && grep -qx 'only in mockup: button Cancel' <<<"$out" \
    && grep -qx 'only in page: button Delete' <<<"$out" \
    || fail "mockup-diff.mjs --inert did not list the controls and the differences of the two pages: $out"
  rc=0; out=$(node "$md" "$d/mock.html" "$d/page.html" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs with no --inert of two pages that differ did not exit 1 (rc $rc): $out"
  for x in inline local attribute; do
    grep -qx "only in page: button $x ran" <<<"$out" \
      || fail "mockup-diff.mjs with no --inert ran the mockup's $x payload, or not the page's: $out"
  done
}
