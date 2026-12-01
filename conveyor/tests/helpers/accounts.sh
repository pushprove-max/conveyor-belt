# SPDX-License-Identifier: Apache-2.0
# Case helpers from accounts.test.sh that other case files use too: each file that uses one sources this file.

acctsetup() {
  unset CLAUDE_CONFIG_DIR
  # The host file of this case alone (cases run side by side): two accounts, each a config folder signed in, the
  # second's metadata naming its email.
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct1" "$T/$CASE/acct2"
  mail=owner2${AT}example.com
  jq -cn --arg e "$mail" '{oauthAccount: {emailAddress: $e}}' > "$T/$CASE/acct2/.claude.json"
  jq -cn --arg a "$T/$CASE/acct1" --arg b "$T/$CASE/acct2" '{accounts: [{name: "first", configDir: $a}, {name: "second", configDir: $b}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json"
  # Project B, on the host's default login, then project A.
  setup "$(jq -cs . <(issue 21 2026-01-01))"; RB=$R STB=$ST SB=$STUB
  CASE=${CASE}a setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-01-02))"
  b() { R=$RB ST=$STB STUB=$SB CASE=${CASE}b "$@"; }
  ctl() { loop control "$@" 2>&1; }
  # A usage response as dashboard_limit.py fetch gives it: it carries the account's email.
  resp() { jq -cn --argjson p "$1" --arg e "$mail" '{seven_day: {utilization: $p}, account: {folder: "x", email: $e}}'; }
  for s in "$STUB" "$SB"; do
    printf '%s\n' "$GO" > "$s/review.1"
    # Each session says the config folder it ran with; the limit reading is the folder's (each reading says which it
    # read): the second account is at 95 %. The build changes nothing, so the card ends after it (blocked: no change
    # to review): the cases read the folder its build ran on, not what lands.
    echo 'echo "${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/acct"' > "$s/build"
    echo 'echo "${CLAUDE_CONFIG_DIR:-none}" >> "$STUB/limit-dirs"; case ${CLAUDE_CONFIG_DIR:-} in */acct2) cat "$STUB/limit2" ;; *) cat "$STUB/limit1" ;; esac' > "$s/limitcmd"
    resp 10 > "$s/limit1"; resp 95 > "$s/limit2"
  done
  tune '.tunables.limitTtl = 0'; b tune '.tunables.limitTtl = 0'
  export CONVEYOR_LIMIT_CMD='. "$STUB/limitcmd"'
}
# The email every usage response carried is in no record and in no GitHub write. The kept snapshot (snapshot.json,
# commands/snapshot.sh) is left out: it is the snapshot's own output, whose limits give the Board each account's login
# on this machine (t_accounts checks that), not a record.
acctnomail() {
  local f found writes=()
  for f in "$STUB"/comments "$STUB"/close-comments "$STUB"/filed "$SB"/comments "$SB"/close-comments "$SB"/filed; do
    [ -e "$f" ] && writes+=("$f")
  done
  found=$(grep -rlF --exclude=snapshot.json "$mail" "$ST" "$STB" "${writes[@]}")
  [ -z "$found" ] || fail "the account's email reached the records or a GitHub write: $found"
}
