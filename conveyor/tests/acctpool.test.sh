#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: Option A ordered account pools, Claude mid-step failover, strict resume/spend/proxy guards,
# <worktree>.acct dual-slot attribution, explicit ~/.claude Keychain invariant, and Plan Studio reserve protection.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/reviewacct.sh"

# Helper: host.json with default ~/.claude entry, named "second", and optional spare "third".
ap_setup() { # [issues_json] [extra_accounts_json]
  unset CLAUDE_CONFIG_DIR
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME/.claude" "$T/$CASE/acct2" "$T/$CASE/acct3"
  jq -cn --arg e '{"oauthAccount":{"emailAddress":"one@example.com"}}' '$e | fromjson' > "$HOME/.claude.json"
  jq -cn --arg e '{"oauthAccount":{"emailAddress":"two@example.com"}}' '$e | fromjson' > "$T/$CASE/acct2/.claude.json"
  jq -cn --arg e '{"oauthAccount":{"emailAddress":"three@example.com"}}' '$e | fromjson' > "$T/$CASE/acct3/.claude.json"
  jq -cn --arg h "$HOME/.claude" --arg a "$T/$CASE/acct2" --arg b "$T/$CASE/acct3" \
    '{accounts: [{name: "home", configDir: $h}, {name: "second", configDir: $a}, {name: "third", configDir: $b}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json"
  setup "${1:-[]}"
  tune '.tunables += {limitTtl: 0, poll: 1}'
  ctl() { loop control "$@" 2>&1; }
}

# Bug it catches: control account-order accepted invalid pools or let account/reviewAccount diverge from accountOrder.claude.
t_acctordercli() {
  ap_setup
  # Valid pool starting with default syncs legacy account to null.
  ctl account-order claude default second >/dev/null || fail "valid pool rejected"
  loop control | jq -e '.accountOrder.claude == [null, "second"] and .account == null' >/dev/null \
    || fail "did not save pool or sync account=null: $(loop control)"
  # Starting with named account syncs legacy account to first member.
  ctl account-order claude second default >/dev/null || fail "named-first pool rejected"
  loop control | jq -e '.accountOrder.claude == ["second", null] and .account == "second"' >/dev/null \
    || fail "did not sync legacy account to second: $(loop control)"
  # Explicit review-account default allowed when null is in pool; out-of-pool rejected.
  ctl review-account default >/dev/null || fail "review-account default refused when null in pool"
  loop control | jq -e '.reviewAccount == "default"' >/dev/null || fail "reviewAccount not saved as default"
  ctl review-account third >/dev/null 2>&1 && fail "out-of-pool review-account accepted"
  # account diverging from pool refused.
  ctl account third >/dev/null 2>&1 && fail "account diverging from pool accepted"
  # Empty, duplicate, and unlisted orders refused.
  ctl account-order claude >/dev/null 2>&1 && fail "empty order accepted"
  ctl account-order claude second second >/dev/null 2>&1 && fail "duplicate order accepted"
  ctl account-order claude default missing >/dev/null 2>&1 && fail "unlisted order accepted"
  # Shrinking pool to exclude current reviewAccount (default) refused.
  ctl account-order claude second >/dev/null 2>&1 && fail "order dropping reviewAccount=default accepted"
  ctl review-account >/dev/null || fail "clearing review-account failed"
  ctl account-order claude second >/dev/null || fail "single-member pool refused after clearing reviewAccount"
  ctl review-account default >/dev/null 2>&1 && fail "review-account default accepted without null in pool"
  # acctkey observes accountOrder changes.
  fx_in 'k1=$(acctkey "$(ctl)"); k2=$(acctkey "$(ctl | jq -c ".accountOrder.claude = [null, \"second\"]")"); [ "$k1" != "$k2" ]'
  [ "$RC" = 0 ] || fail "acctkey missed accountOrder change"
  # Bug it catches (E5): clearing accountOrder.claude left reviewAccount="default" accepted by ctlcheck().
  ctl account-order claude second default >/dev/null && ctl review-account default >/dev/null || fail "setup for E5 failed"
  ctl account-order claude --clear >/dev/null || fail "clear refused"
  loop control | jq -e '(.accountOrder // null) == null and .reviewAccount == null' >/dev/null \
    || fail "accountOrder or reviewAccount=default not cleared: $(loop control)"
  fx_in 'ctl | jq -c ".reviewAccount = \"default\"" | ctlcheck' && fail "ctlcheck accepted reviewAccount=default without pool null"
  # Clear restores accountOrder null (also checked with no reviewAccount).
  ctl account-order claude --clear >/dev/null || fail "clear refused"
  loop control | jq -e '(.accountOrder // null) == null' >/dev/null || fail "accountOrder not cleared"
}

# Bug it catches: explicit ~/.claude configDir exported CLAUDE_CONFIG_DIR instead of unsetting it for macOS Keychain.
t_accthomeunset() {
  ap_setup
  fx_in 'CLAUDE_CONFIG_DIR=/stale; acctrun "$HOME/.claude/"; [ ! -v CLAUDE_CONFIG_DIR ] && acctrun "$HOME/.claude" && [ ! -v CLAUDE_CONFIG_DIR ] && acctrun "$T/$CASE/acct2" && [ "$CLAUDE_CONFIG_DIR" = "$T/$CASE/acct2" ]'
  [ "$RC" = 0 ] || fail "acctrun did not unset CLAUDE_CONFIG_DIR for explicit ~/.claude: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: max_by across all accounts paused picks when account 1 hit guard/guard5h/limit while account 2 was eligible.
t_acctpoolguard() {
  ap_setup "[$(issue 5 2026-01-01 P2)]"
  ctl account-order claude default second >/dev/null || fail "pool refused"
  ctl guard 90 >/dev/null && ctl guard-5h 80 >/dev/null || fail "guards refused"
  export CONVEYOR_LIMIT_CMD='exit 1'
  local now fut past
  now=$(jq -nr 'now | todate')
  fut=$(jq -nr 'now + 3600 | todate')
  past=$(jq -nr 'now - 60 | todate')
  # Account 1 over weekly guard (stale with future reset retained), account 2 fresh under guard -> running.
  jq -cn --arg t "$(jq -nr 'now - 7200 | todate')" --arg fut "$fut" --arg now "$now" \
    '({account:null,pct:95,time:$t,resetsAt:$fut}, {account:"second",pct:40,fiveHourPct:20,time:$now,fiveHourResetsAt:$fut})' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c" ask); [ "$(state "$c" "$r")" = running ] && [ "$(poolpick "$c" builder)" = second ]'
  [ "$RC" = 0 ] || fail "pool did not roll over past stale exhausted account 1: $(cat "$T/$CASE/run.out")"
  # Account 1 over five-hour guard, account 2 unknown (no reading) -> eligible fallback launch.
  jq -cn --arg now "$now" --arg fut "$fut" '{account:null,pct:30,fiveHourPct:85,time:$now,fiveHourResetsAt:$fut}' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c" ask); [ "$(state "$c" "$r")" = running ] && [ "$(poolpick "$c" builder)" = second ]'
  [ "$RC" = 0 ] || fail "pool did not allow unknown account 2 fallback: $(cat "$T/$CASE/run.out")"
  # Both accounts over guard -> paused by guard.
  jq -cn --arg now "$now" --arg fut "$fut" \
    '({account:null,pct:95,time:$now,resetsAt:$fut}, {account:"second",pct:92,time:$now,resetsAt:$fut})' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c" ask); [ "$(state "$c" "$r")" = "paused by guard" ]'
  [ "$RC" = 0 ] || fail "pool did not pause when every account hit guard: $(cat "$T/$CASE/run.out")"
  # Expired reset on account 1 lets it return to unknown/eligible.
  jq -cn --arg t "$(jq -nr 'now - 7200 | todate')" --arg past "$past" --arg now "$now" --arg fut "$fut" \
    '({account:null,pct:95,time:$t,resetsAt:$past}, {account:"second",pct:92,time:$now,resetsAt:$fut})' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); r=$(guardread "$c" ask); [ "$(state "$c" "$r")" = running ] && [ "$(poolpick "$c" builder)" = "" ]'
  [ "$RC" = 0 ] || fail "expired reset on account 1 stayed exhausted: $(cat "$T/$CASE/run.out")"
  # With guard and guard5h null, account-state.json marks still skip limited accounts and block only when all are marked.
  ctl guard off >/dev/null && ctl guard-5h off >/dev/null || fail "guard off refused"
  fx_in 'c=$(ctl); acctmark claude "" limit "$(($(date +%s) + 3600))"; ! acctseatblocked "$c" && [ "$(poolpick "$c" builder)" = second ] && acctmark claude second limit "$(($(date +%s) + 3600))" && acctseatblocked "$c"'
  [ "$RC" = 0 ] || fail "pool state check failed with guards null: $(cat "$T/$CASE/run.out")"
  # Bug it catches (E7): _pool_rung checked skip for "" while pool_push_acct appended null, failing to skip default.
  fx_in 'c=$(ctl); rm -f "${HOST%/*}/machine/account-state.json"; [ "$(poolpick "$c" builder "$(pool_push_acct "[]" "")")" = second ]'
  [ "$RC" = 0 ] || fail "poolpick failed to skip null default in skip array: $(cat "$T/$CASE/run.out")"
  # Bug it catches (E6): non-builder Claude reviewer failed open when all pool rungs were marked, and "review" missed reviewAccount.
  ctl model codex gpt-6.2-sol >/dev/null && ctl reviewer claude claude-opus-5-6 >/dev/null && ctl review-account second >/dev/null || fail "setup for E6 failed"
  fx_in 'c=$(ctl); [ "$(poolorder "$c" review | sed -n 1p)" = second ] && acctmark claude "" limit "$(($(date +%s) + 3600))" && acctmark claude second limit "$(($(date +%s) + 3600))" && acctseatblocked "$c"'
  [ "$RC" = 0 ] || fail "E6 reviewer pool block or role normalization failed: $(cat "$T/$CASE/run.out")"
  # Bug it catches (hd4c6b018c715): pool_preselect() guard-blocked fallback loop did not skip account-state marks,
  # picking login-failed default instead of guard-blocked second.
  ctl model claude claude-opus-5-6 >/dev/null && ctl review-account >/dev/null && ctl guard 80 >/dev/null && ctl guard-5h off >/dev/null || fail "setup for pool_preselect failed"
  jq -cn --arg now "$now" --arg fut "$fut" \
    '({account:null,pct:20,time:$now,resetsAt:$fut}, {account:"second",pct:85,time:$now,resetsAt:$fut})' > "$ST/limit.jsonl"
  fx_in 'rm -f "${HOST%/*}/machine/account-state.json"; pctl=$(ctl); prole=builder; acct=""; ACCT=""; acctmark claude "" login 0; pool_preselect session1 claude && [ "$acct" = second ] && [ "$ACCT" = second ]'
  [ "$RC" = 0 ] || fail "pool_preselect picked login-failed default over guard-blocked second: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: planacct() consumed a non-primary account inside accountOrder.claude even when a spare existed.
t_acctplanreserve() {
  ap_setup
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_in '. "$HERE/lib/planrun.sh"; a=$(planacct); [ "$a" = third ]'
  [ "$RC" = 0 ] || fail "planacct picked a card-pool account instead of spare third: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: mid-build quota limit failed instead of rolling to account 2 fresh, lost edits/spend, or passed account 1's session ID to --resume.
t_acctfailoverlimit() {
  ap_setup "[$(issue 7 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: records CLAUDE_CONFIG_DIR and args, simulates limit on default after editing, success on second
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s | %s\n' "${CLAUDE_CONFIG_DIR:-default}" "$*" >> "$STUB/calls"
if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo partial >> a.txt
  echo '{"type":"assistant","session_id":"sess-from-default","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"text","text":"working"}],"usage":{"input_tokens":100,"output_tokens":20}}}'
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":20}}'
  exit 1
fi
echo finished >> a.txt
echo '{"type":"assistant","session_id":"sess-from-second","message":{"id":"m2","model":"claude-opus-5-6","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":50,"output_tokens":10}}}'
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10}}'
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 7."'
  [ "$RC" = 0 ] || fail "failover build failed: $(cat "$T/$CASE/run.out")"
  # Attempt 1 ran on default, attempt 2 ran on acct2 with NO --resume.
  [ "$(wc -l < "$STUB/calls")" -eq 2 ] || fail "expected 2 attempts: $(cat "$STUB/calls")"
  ! grep -q -- '--resume' "$STUB/calls" || fail "passed --resume across accounts: $(cat "$STUB/calls")"
  grep -q 'partial' "$FXWT/a.txt" && grep -q 'finished' "$FXWT/a.txt" || fail "lost worktree edits across failover"
  tail -1 "$T/$CASE/run.out" | jq -e '.account == "second" and .attemptAccounts == [null, "second"] and .attemptReasons == ["Weekly limit hit"] and .tokens.claude == 180 and .usage.input == 150 and .usage.output == 30' >/dev/null \
    || fail "wrong attribution or folded spend: $(cat "$T/$CASE/run.out")"
  jq -e '.out.cli == "claude" and .out.account == "second" and .out.attempt == 2 and .used == ["claude:", "claude:second"]' "$FXWT.acct" >/dev/null \
    || fail "wrong <worktree>.acct sidecar: $(cat "$FXWT.acct")"
}

# Bug it catches (E10): a single preason overwritten on each failure relabeled an earlier weekly limit as Sign in needed.
t_acctfailoverreasons() {
  ap_setup "[$(issue 11 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl account-order claude default second third >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: default hits weekly limit, second needs sign-in, third succeeds
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":10,"output_tokens":5}}'
  exit 1
fi
if [[ "${CLAUDE_CONFIG_DIR}" == */acct2 ]]; then
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'
  exit 1
fi
echo '{"type":"assistant","session_id":"sess-3","message":{"id":"m3","model":"claude-opus-5-6","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":20,"output_tokens":5}}}'
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":20,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 11."'
  [ "$RC" = 0 ] || fail "3-account failover build failed: $(cat "$T/$CASE/run.out")"
  tail -1 "$T/$CASE/run.out" | jq -e '.account == "third" and .attemptAccounts == [null, "second", "third"] and .attemptReasons == ["Weekly limit hit", "Sign in needed"]' >/dev/null \
    || fail "per-attempt rollover reasons wrong: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: mixed login + quota exhaustion invoked paid API fallback instead of waiting for reset.
t_acctmixednofallback() {
  ap_setup "[$(issue 8 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  jq --arg p '{"kind":"proxy","baseUrl":"https://px.example.com","roles":{"builder":"fallback","reviewer":"fallback"}}' \
    '. + {claudeProxy: ($p | fromjson)}' "$XDG_CONFIG_HOME/conveyor/host.json" > "$STUB/h.json" && mv "$STUB/h.json" "$XDG_CONFIG_HOME/conveyor/host.json"
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: default hits quota limit, second hits login refusal; proxy call must never happen
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s | %s\n' "${CLAUDE_CONFIG_DIR:-default}" "${ANTHROPIC_BASE_URL:-sub}" >> "$STUB/calls"
if [ -n "${ANTHROPIC_BASE_URL:-}" ]; then echo "PROXY-CALLED" >> "$STUB/calls"; exit 0; fi
if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":10,"output_tokens":5}}'
  exit 1
fi
echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'
exit 1
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 8."'
  [ "$RC" != 0 ] || fail "expected failure when pool mixed limit+login"
  ! grep -q 'PROXY-CALLED' "$STUB/calls" || fail "mixed limit+login invoked paid API fallback: $(cat "$STUB/calls")"
  grep -q 'earliest reset' "$T/$CASE/run.out" || fail "missing earliest reset message: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: fixresume/buildresume accepted a session ID from a different login sig or account, or tidy leaked transcripts.
t_acctstrictresumeandtidy() {
  ap_setup
  fx_wt : b.txt one
  local sig1 sig2 d1 d2
  sig1=$(printf '%s' 'one@example.com' | sha256sum | cut -c1-16)
  sig2=$(printf '%s' 'two@example.com' | sha256sum | cut -c1-16)
  fx_in "tls=\$(cltools \"\$FXWT\")
    jq -cn --arg id s1 --arg a \"\" --arg s \"$sig1\" --argjson tl \"\$tls\" --argjson now \"\$EPOCHSECONDS\" '{id:\$id, agent:\"claude\", model:\"claude-opus-5-6\", account:\$a, sig:\$s, end:\$now, ctx:100, compacted:false} + \$tl' > \"\$FXWT.claudelast\"
    [ -n \"\$(fixresume \"\$FXWT\" claude-opus-5-6 \"\" claude \"\$tls\" \"\" launch \"$sig1\")\" ] \
    && [ -z \"\$(fixresume \"\$FXWT\" claude-opus-5-6 \"\" claude \"\$tls\" \"\" launch \"$sig2\")\" ] \
    && [ \"\$(fixresumemiss \"\$FXWT\" claude-opus-5-6 \"\" claude \"\$tls\" \"\" launch \"$sig2\")\" = sig ]"
  [ "$RC" = 0 ] || fail "strict sig resume check failed: $(cat "$T/$CASE/run.out")"
  # Multi-account tidy cleans transcripts under every account recorded in <worktree>.acct.
  fx_in '
    d1=$(claudeprojdir "$FXWT" ""); d2=$(claudeprojdir "$FXWT" "$T/$CASE/acct2")
    mkdir -p "$d1" "$d2"; touch "$d1/a.jsonl" "$d2/b.jsonl"
    acctsidecar_write "$FXWT" out claude builder "" "" 1 1
    acctsidecar_write "$FXWT" out claude builder second "" 2 1
    tidy "$FXWT"
    [ ! -e "$d1" ] && [ ! -e "$d2" ] && [ ! -e "$FXWT.acct" ]'
  [ "$RC" = 0 ] || fail "tidy failed to clean multi-account transcripts or .acct sidecar: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: all-login failure across pool failed to invoke paid API fallback, or mid-step login didn't roll over.
t_acctloginfailover() {
  ap_setup "[$(issue 9 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  jq --arg p '{"kind":"proxy","baseUrl":"https://px.example.com","roles":{"builder":"fallback","reviewer":"fallback"}}' \
    '. + {claudeProxy: ($p | fromjson)}' "$XDG_CONFIG_HOME/conveyor/host.json" > "$STUB/h.json" && mv "$STUB/h.json" "$XDG_CONFIG_HOME/conveyor/host.json"
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: default and second both return login refusal; fallback proxy call succeeds
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s | %s\n' "${CLAUDE_CONFIG_DIR:-default}" "${ANTHROPIC_BASE_URL:-sub}" >> "$STUB/calls"
if [ -n "${ANTHROPIC_BASE_URL:-}" ]; then
  echo proxyok >> a.txt
  echo '{"type":"assistant","session_id":"sess-px","message":{"id":"m3","model":"claude-opus-5-6","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":30,"output_tokens":5}}}'
  echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":30,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
  exit 0
fi
echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'
exit 1
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 9."'
  [ "$RC" = 0 ] || fail "all-login failover to proxy failed: $(cat "$T/$CASE/run.out")"
  grep -q 'https://px.example.com' "$STUB/calls" || fail "all-login did not invoke fallback proxy: $(cat "$STUB/calls")"
  [ "$(wc -l < "$STUB/calls")" -eq 3 ] || fail "expected 2 sub attempts + 1 proxy fallback: $(cat "$STUB/calls")"
}

# Bug it catches: quota-limit failover ignored remaining cardusd budget and launched attempt 2 over budget.
t_acctfailoverbudget() {
  ap_setup "[$(issue 10 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl model claude claude-opus-5-6 >/dev/null || fail "model refused"
  ctl account-order claude default second >/dev/null || fail "pool refused"
  ctl rules cardusd=1 >/dev/null || fail "cardusd refused"
  fx_wt : b.txt one
  # stub: attempt 1 burns ~$6 of tokens (exceeds cardusd=1) then hits quota limit; attempt 2 must not launch
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s\n' "${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/calls"
echo '{"type":"assistant","session_id":"sess-1","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":1000000,"output_tokens":100000}}}'
echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":1000000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100000}}'
exit 1
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 10."'
  [ "$RC" != 0 ] || fail "failover exceeded dollar budget"
  [ "$(wc -l < "$STUB/calls")" -eq 1 ] || fail "attempt 2 launched despite spent budget: $(cat "$STUB/calls")"
  grep -q 'dollar limit' "$T/$CASE/run.out" || fail "missing dollar limit message: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E1, E12): empty RACCT collapsed to ACCT, breaking reviewAccount=default, claudereview failover to default, and cardaccts/routes.
t_acctreviewdefault() {
  ap_setup "[$(issue 11 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl reviewer claude claude-opus-5-6 >/dev/null || fail "reviewer refused"
  ctl account-order claude second default >/dev/null || fail "pool refused"
  ctl review-account default >/dev/null || fail "review-account default refused"
  fx_wt : b.txt one
  # cardaccts must output "" (never literal "default") for reviewAccount=default; judgetry must accept RACCT="".
  fx_in 'c=$(ctl); mapfile -t x < <(cardaccts "$c"); [ "${x[0]}" = second ] && [ "${#x[@]}" -eq 2 ] && [ -z "${x[1]}" ] && ACCT=second RACCT="" d=$(acctenv "${RACCT-$ACCT}") && [ -z "$d" ]'
  [ "$RC" = 0 ] || fail "cardaccts/RACCT default handling failed: $(cat "$T/$CASE/run.out")"
  # routes() must not fail on literal "default" via acctenv "default".
  fx_in 'out=$(routes 2>&1); ! grep -q "the account default" <<<"$out"'
  [ "$RC" = 0 ] || fail "routes passed literal default to acctenv: $(cat "$T/$CASE/run.out")"
  # stub: records CLAUDE_CONFIG_DIR; fails with limit on second, succeeds with GO on default
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s\n' "${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/calls"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":10,"output_tokens":5}}'
  exit 1
fi
echo '{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":20,"output_tokens":5}}}'
echo '{"type":"result","is_error":false,"result":"USER-VISIBLE: no\nVERDICT: GO","num_turns":1,"usage":{"input_tokens":20,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
EOF
  chmod +x "$STUB/claude"
  # 1) review() with reviewAccount=default runs on default (first try).
  fx_in 'ACCT=second; RACCT=""; review "$FXWT" "brief" "ins"'
  [ "$RC" = 0 ] || fail "claudereview with reviewAccount=default failed: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls")" = default ] || fail "reviewAccount=default ran on wrong account: $(cat "$STUB/calls")"
  jq -e '.events.cli == "claude" and .events.account == null and .events.attempt == 1' "$FXWT.acct" >/dev/null \
    || fail "wrong .events sidecar for default review: $(cat "$FXWT.acct")"
  # 2) Failover from second to default when reviewAccount is null.
  : > "$STUB/calls"; rm -f "$FXWT.acct"
  ctl review-account >/dev/null || fail "clearing review-account failed"
  fx_in 'ACCT=second; unset RACCT; review "$FXWT" "brief" "ins"'
  [ "$RC" = 0 ] || fail "claudereview failover to default failed: $(cat "$T/$CASE/run.out")"
  [ "$(tr '\n' ',' < "$STUB/calls")" = "$T/$CASE/acct2,default," ] || fail "claudereview did not fail over from second to default: $(cat "$STUB/calls")"
  jq -e '.events.cli == "claude" and .events.account == null and .events.attempt == 2 and .used == ["claude:second", "claude:"]' "$FXWT.acct" >/dev/null \
    || fail "wrong .events sidecar after review failover: $(cat "$FXWT.acct")"
}

# Bug it catches (E2): apirun called apihold on stale parent ACCT instead of selecting eligible rung, sleeping until exhausted reset.
t_acctapirunpreselect() {
  ap_setup "[$(issue 12 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: records CLAUDE_CONFIG_DIR and returns ok
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s\n' "${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/calls"
echo '{"type":"assistant","session_id":"sess-2","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"output_tokens":5}}}'
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
EOF
  chmod +x "$STUB/claude"
  # Mark default limited far in the future; stale ACCT="" must immediately pick second without sleeping.
  fx_in 'acctmark claude "" limit "$(($(date +%s) + 86400))"; ACCT=""; echo "{}" > "$FXWT.settings"; session "$FXWT" "Fix issue 12." fix'
  [ "$RC" = 0 ] || fail "apirun did not preselect eligible account second: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls")" = "$T/$CASE/acct2" ] || fail "expected second, got: $(cat "$STUB/calls")"
  # Mark second limited too -> apirun returns 1 immediately with earliest reset instead of sleeping.
  fx_in 'acctmark claude second limit "$(($(date +%s) + 7200))"; ACCT=""; echo "{}" > "$FXWT.settings"; session "$FXWT" "Fix issue 12." fix'
  [ "$RC" != 0 ] && grep -q 'earliest reset' "$T/$CASE/run.out" \
    || fail "all-limited pool did not fail fast with earliest reset: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E3): all-login pool failure paused entire belt via signinstop and deleted .start.signin; mixed pool printed "refused ()".
t_acctloginscoped() {
  ap_setup "[$(issue 13 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  # stub: both accounts refuse login (no proxy configured)
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'
exit 1
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 13."'
  [ "$RC" != 0 ] || fail "expected failure when all accounts need login"
  [ "$(loop control | jq -r .mode)" = run ] || fail "all-login pool failure paused entire belt: $(loop control)"
  jq -e '.start.signin == true' "$FXWT.spent" >/dev/null || fail "lost .start.signin on spent: $(cat "$FXWT.spent")"
  grep -q 'other CLIs continue' "$T/$CASE/run.out" || fail "missing scoped hold message: $(cat "$T/$CASE/run.out")"
  # Mixed pool ending on login refusal (default=limit, second=login) must not say "the model API refused ()".
  rm -f "$T/$CASE/config/conveyor/machine/account-state.json"
  # stub: default hits limit, second hits login refusal
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":5,"output_tokens":5}}'
else
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'
fi
exit 1
EOF
  chmod +x "$STUB/claude"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 13."'
  [ "$RC" != 0 ] || fail "expected failure on mixed pool"
  ! grep -q 'the model API refused ()' "$T/$CASE/run.out" || fail "mixed pool printed empty API refused (): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E4, E8): buildresume bypassed default account/sig/route checks, failed on prior .claudelast, and pfresh/plist leaked into retries.
t_acctretryandresume() {
  ap_setup "[$(issue 14 2026-01-01 P2)]"
  G=$STUB sandboxstubs
  ctl account-order claude default second >/dev/null || fail "pool refused"
  fx_wt : b.txt one
  local sig1 sig2
  sig1=$(printf '%s' 'one@example.com' | sha256sum | cut -c1-16)
  sig2=$(printf '%s' 'two@example.com' | sha256sum | cut -c1-16)
  # E4: direct buildresume checks (default vs named, prior .claudelast id, route mismatch).
  fx_in "printf '%s\n' '{\"type\":\"assistant\",\"session_id\":\"s-new\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-6\",\"content\":[],\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}}' > \"\$FXWT.out\"
    acctsidecar_write \"\$FXWT\" out claude builder second \"$sig2\" 1 1
    ACCT=''; ! buildresume \"\$FXWT\" claude \"\" \"$sig1\" claude-opus-5-6 '{\"route\":\"subscription\"}' || exit 1
    acctsidecar_write \"\$FXWT\" out claude builder \"\" \"$sig1\" 1 1
    jq -cn --arg id s-old --arg a \"$T/$CASE/acct2\" '{id:\$id, agent:\"claude\", model:\"claude-opus-5-6\", account:\$a, route:\"subscription\"}' > \"\$FXWT.claudelast\"
    [ \"\$(buildresume \"\$FXWT\" claude \"\" \"$sig1\" claude-opus-5-6 '{\"route\":\"subscription\"}')\" = s-new ] || exit 1
    jq -cn --arg id s-new --arg a \"\" --arg s \"$sig1\" '{id:\$id, agent:\"claude\", model:\"claude-opus-5-6\", account:\$a, sig:\$s, route:\"proxy\"}' > \"\$FXWT.claudelast\"
    ! buildresume \"\$FXWT\" claude \"\" \"$sig1\" claude-opus-5-6 '{\"route\":\"subscription\"}'"
  [ "$RC" = 0 ] || fail "buildresume strict checks failed: $(cat "$T/$CASE/run.out")"
  # E8: attempt 1 (default) hits limit -> attempt 2 (second) hits HTTP 500 -> attempt 3 retries second WITH --resume and no duplicate attemptAccounts.
  # stub: simulates limit on default, 500 on first second call, success on resume of second
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.337 (Claude Code)"; exit 0; }
[ "${1:-}" != --help ] || { echo "--max-budget-usd --permission-prompts --restricted"; exit 0; }
cat > /dev/null
printf '%s | %s\n' "${CLAUDE_CONFIG_DIR:-default}" "$*" >> "$STUB/calls"
if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  echo '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit · resets Jan 5, 10am (UTC)","num_turns":1,"usage":{"input_tokens":5,"output_tokens":5}}'
  exit 1
fi
if [ ! -e "$STUB/tried2" ]; then
  : > "$STUB/tried2"
  echo '{"type":"assistant","session_id":"sess-sec","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"text","text":"mid"}],"usage":{"input_tokens":10,"output_tokens":5}}}'
  echo '{"type":"result","is_error":true,"result":"API Error: 500 Internal server error","num_turns":1,"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
  exit 1
fi
echo '{"type":"assistant","session_id":"sess-sec","message":{"id":"m2","model":"claude-opus-5-6","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":5,"output_tokens":5}}}'
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}'
EOF
  chmod +x "$STUB/claude"
  fx_in 'API_PAUSE=0; echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 14."'
  [ "$RC" = 0 ] || fail "failover+retry build failed: $(cat "$T/$CASE/run.out")"
  local lastcall; lastcall=$(tail -n 1 "$STUB/calls")
  grep -q -- '--resume sess-sec' <<<"$lastcall" || fail "attempt 3 did not resume sess-sec (pfresh leaked): $(cat "$STUB/calls")"
  tail -1 "$T/$CASE/run.out" | jq -e '.attemptAccounts == [null, "second"]' >/dev/null \
    || fail "attemptAccounts duplicated post-failover account: $(tail -1 "$T/$CASE/run.out")"
}

# Bug it catches (E9, E12): trailing slash on ~/.claude broke acctsig/claudejson, and conveyor.sh login left stale CLAUDE_CONFIG_DIR.
t_accthomepathsandlogin() {
  ap_setup
  jq --arg h "$HOME/.claude/" '.accounts[0].configDir = $h' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/$CASE/h.json" \
    && mv "$T/$CASE/h.json" "$XDG_CONFIG_HOME/conveyor/host.json"
  local sig1
  sig1=$(printf '%s' 'one@example.com' | sha256sum | cut -c1-16)
  fx_in "[ \"\$(acctsig home)\" = \"$sig1\" ] && [ \"\$(claudejson \"\$HOME/.claude/\")\" = \"\$HOME/.claude.json\" ]"
  [ "$RC" = 0 ] || fail "acctsig/claudejson failed for explicit ~/.claude/: $(cat "$T/$CASE/run.out")"
  mkdir -p "$T/$CASE/bin"
  # stub: records whether CLAUDE_CONFIG_DIR was set when conveyor.sh login ran
  printf '#!/usr/bin/env bash\nif [ -v CLAUDE_CONFIG_DIR ]; then echo "SET:$CLAUDE_CONFIG_DIR"; else echo "UNSET"; fi\n' > "$T/$CASE/bin/claude"
  chmod +x "$T/$CASE/bin/claude"
  local out
  out=$(PATH="$T/$CASE/bin:$PATH" CLAUDE_CONFIG_DIR=/stale bash "$SRC/conveyor.sh" login claude --account home 2>&1) || fail "login claude --account home failed: $out"
  [ "$out" = UNSET ] || fail "login claude --account home kept CLAUDE_CONFIG_DIR: $out"
}
