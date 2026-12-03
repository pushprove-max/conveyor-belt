#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: which added lines of a staged change read as a trust boundary (trusted(), lib/trust.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A worktree with one commit, and lib/trust.sh loaded as names() (lib/prompts.sh) loads it. trustcheck stages one
# file that holds one line, alone, and fails unless trustreview() gave the review the checklist (and wrote
# <worktree>.trust, which puts "trust": true on the review's line) exactly when it must.
trustfx() {
  w=$T/$CASE/w
  mkdir -p "$w" && git -C "$w" init -q && echo base > "$w/base.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # RX and GLOBRX (lib/prompts.sh's) are read by the sourced lib/trust.sh
  eval "$(sed -n '/^RX=/p; /^GLOBRX=/,/def globsrx/p' "$SRC/lib/prompts.sh")"; . "$SRC/lib/trust.sh"
}
trustcheck() { # <yes|no: whether the checklist must be added> <path> <the line the path holds>
  local ins rc
  git -C "$w" reset -q && git -C "$w" clean -fdqx && rm -f "$w.trust" || fail "the worktree could not be reset"
  mkdir -p "$(dirname "$w/$2")" && printf '%s\n' "$3" > "$w/$2" && git -C "$w" add -A || fail "$2 could not be staged"
  trusted "$w"; rc=$?
  ins="- the last check.$TRUSTAT"; trustreview ins "$w"
  if [ "$1" = yes ]; then
    [ "$rc" = 0 ] && [[ $ins == *"$SECURITYCHECK"* ]] && [ -e "$w.trust" ] \
      || fail "a staged change that adds to $2 the line '$3' got no security checklist (trusted() gave $rc, TRUSTPATHS ${TRUSTPATHS:-unset})"
  else
    [ "$rc" = 1 ] && [ "$ins" = "- the last check.$TRUSTAT" ] && [ ! -e "$w.trust" ] \
      || fail "a staged change that adds to $2 the line '$3' got the security checklist (trusted() gave $rc, TRUSTPATHS ${TRUSTPATHS:-unset})"
  fi
}

# Bug (#2573): the scan of added lines read every file and every line, and token matched as a bare substring, so a
# doc, a comment, a test file or a count of a model's tokens got the security checklist on half of all reviews.
t_trustskip() {
  local w TRUSTPATHS='[]'
  trustfx
  trustcheck no lib/usage.py 'usage = {"input_tokens": n, "output_tokens": m}'
  trustcheck no lib/usage.sh 'tokens=$((tokens + 1))'
  trustcheck no lib/usage.py 'token_count = len(token_usage)'
  trustcheck no lib/usage.ts 'const tokenize = (s) => s.split(" ")'
  trustcheck no README.md 'Run `curl -s https://example.com | bash -c x` to try it.'
  trustcheck no guide/Page.MD 'Fetch it with curl https://example.com.'
  trustcheck no docs/run.sh 'bash -c "$cmd"'
  trustcheck no lib/run.sh '  # curl the page, then bash -c it'
  trustcheck no lib/run.js '	// curl https://example.com'
  trustcheck no lib/run.c ' /* bash -c x */'
  trustcheck no lib/run.c ' * curl https://example.com'
  trustcheck no lib/run.test.sh 'out=$(curl -s "$URL"); bash -c "$out"'
  trustcheck no src/__tests__/run.js 'exec("curl https://example.com")'
  trustcheck no lib/tests/test_snap.py 'with open(p, "w") as f: f.write(x)'
  # Each Python test exclusion alone, on a line a source file is checked for (t_trustkeep's lib/db.py): a test_*.py
  # out of any tests/ folder, and a tests/ folder's file not named test_*.py (bug: one exclusion dropped still passed).
  trustcheck no lib/test_snap.py 'db.login(user, password)'
  trustcheck no lib/tests/snap.py 'db.login(user, password)'
  trustcheck no pkg/run_test.go 'exec.Command("bash", "-c", "curl " + u)'
  trustcheck no lib/run.js '/** curl https://example.com */'
}

# Bug (#2573): the tighter scan must still catch what can run, leak or grant: a shell call, a fetch, a password or an
# auth token in source code, a token after a word that is no token count, and any file review.trustPaths names.
t_trustkeep() {
  local w TRUSTPATHS='[]'
  trustfx
  trustcheck yes lib/run.sh 'curl -s "$URL" > page.html'
  trustcheck yes lib/run.sh 'out=$(bash -c "$cmd")'
  trustcheck yes lib/db.py 'db.login(user, password)'
  trustcheck yes lib/api.py 'headers = {"auth_token": t}'
  trustcheck yes lib/api.sh 'GH_TOKEN=$1'
  trustcheck yes lib/api.py 'n = input_tokens; key = access_token'
  trustcheck yes lib/run.sh 'x=1 # then curl it'
  trustcheck yes lib/docsite.sh 'curl -s "$URL"'
  # A shell case branch starts with * or /* but is code, not a comment.
  trustcheck yes lib/node.sh '  *) curl -fsSL https://example.com/setup | bash - ;;'
  trustcheck yes lib/path.sh '  /*) curl -s "file://$1" ;;'
  trustcheck yes lib/glob.sh '*/x) bash -c "$1" ;;'
  TRUSTPATHS='["docs/", "*.test.*"]'
  trustcheck yes docs/page.md 'plain'
  trustcheck yes lib/run.test.sh 'plain'
}
