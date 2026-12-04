#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Claude accounts a project's cards run on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/accounts.sh"

# Bugs: a project set to an account runs its sessions on another account's folder (the default login, or the one
# the record names after the card started); the guard reads one account for every project, so an account at its
# limit holds back cards that use another, or lets through those that use it; a name the host file does not list is
# taken; the card's records do not name the account, or carry its email; the email reaches a GitHub write.
# Four cases, so they run side by side, each from the two projects acctsetup makes: two here (t_accounts,
# t_accountsnext), t_accountsother in accountsother.test.sh and t_accountsflight in accountsflight.test.sh, so no file
# is over the CPU budget.
t_accounts() {
  acctsetup
  # Only a name the host file lists is taken (default is a name like any other: no word stands for none); no name
  # clears it.
  out=$(ctl account nosuch); [ $? = 2 ] && grep -q 'nosuch is not one of the accounts' <<<"$out" && [ "$(jq -r '.account // "none"' "$ST/control.json")" = none ] \
    || fail "an account the host file does not list was taken: $out"
  [ "$(ctlrec account second | jq -r .account)" = second ] && { ctl account default >/dev/null; [ $? = 2 ]; } && [ "$(jq -r .account "$ST/control.json")" = second ] \
    && [ "$(ctlrec account | jq .account)" = null ] && [ "$(ctlrec account second | jq -r .account)" = second ] \
    && [ "$(ctlrec review-account first | jq -r .reviewAccount)" = first ] || fail "the account was not set: $(cat "$ST/control.json")"
  [ "$(loop snapshot --fresh | jq -c '[.accounts, .control.account]')" = '[["first","second"],"second"]' ] || fail "the snapshot does not name the accounts: $(loop snapshot --fresh | jq -c .accounts)"
  # A guards at 90 and its account is at 95: A picks nothing (t_accountsother: B's card starts all the same).
  # A Claude reviewer, so the review runs on the first account and the guard reads it too.
  ctl guard 90 >/dev/null; ctl reviewer claude claude-opus-5-5 >/dev/null || fail "the reviewer was not set to Claude"
  out=$(loop run 1 2>&1); grep -q 'paused by guard' <<<"$out" && [ -z "$(st 'select(.step == "picked") | .issue')" ] || fail "A picked with its account at its limit: $out"
  [ "$(loop health | jq -c '[.state, .guard.reading]')" = '["paused by guard",95]' ] || fail "A's health does not read its own account: $(loop health | jq -c .guard)"
  # #623: the snapshot gives the Board each account's own reading and its login on this machine, so the Board's limit
  # panel shows the accounts the cards run on, not the Board machine's login.
  # shellcheck disable=SC2154 # mail is set by the setup in helpers/accounts.sh
  [ "$(loop snapshot --fresh | jq -c '.limits | map(.readAt |= type)')" = "$(jq -cn --arg e "$mail" '[{account: "first", uses: ["review"], pct: 10, readAt: "string", email: null},
      {account: "second", uses: ["build"], pct: 95, readAt: "string", email: $e}]')" ] \
    || fail "the snapshot does not give each account's reading: $(loop snapshot --fresh | jq -c .limits)"
  acctnomail
}
# The next card after that change (here, the record moved from the second account to the first before it starts) runs
# on the account the record names when it starts.
t_accountsnext() {
  acctsetup; ctl account second >/dev/null; ctl guard 90 >/dev/null; resp 50 > "$STUB/limit2"; ctl account first >/dev/null
  loop run --only 6 >/dev/null 2>&1
  [ "$(cat "$STUB/acct")" = "$T/$CASE/acct1" ] || fail "the next card did not take the changed account: $(cat "$STUB/acct")"
  acctnomail
}

# Issue 2597. Bug it catches: the route check of a Claude seat (routecall(), as doctor and setup make it) loaded every
# built-in tool's schema, as it was given no --tools "", or lost its stream (--output-format stream-json --verbose)
# and with it the warning of a route whose every answer reports usage 0.
t_routecalltools() {
  setup '[]'
  # stub: the shared claude stub logs no empty argument; this one streams an answer of usage 0
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; printf '%q ' "$@" > "$STUB/args"
echo '{"type":"assistant","message":{"usage":{"input_tokens":0,"output_tokens":0}}}'
echo '{"type":"result","is_error":false,"result":"OK","num_turns":1}'
EOF
  chmod +x "$STUB/claude"
  fx_in 'routecall claude m 2> "$T/$CASE/err"'
  [ "$(cat "$STUB/args" 2>/dev/null)" = "-p --model m --tools '' --setting-sources '' --strict-mcp-config --no-session-persistence --output-format stream-json --verbose " ] \
    && grep -qx works "$T/$CASE/run.out" && grep -q '^warning: claude reports token usage 0 in every answer of its stream' "$T/$CASE/err" \
    || fail "routecall claude m did not ask with --tools '' on a stream, or gave no usage-0 warning: $(cat "$STUB/args" "$T/$CASE/run.out" "$T/$CASE/err" 2>&1)"
}
