#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"

# A child call in the session stream used to create a separate cost notice after the build.
t_watchnonotice() {
  setup '[]'
  fx_wt : b.txt one
  echo '{"type":"assistant","parent_tool_use_id":"tool","message":{"id":"msg","usage":{"input_tokens":7,"output_tokens":3}}}' > "$FXWT.out"
  # The post-exit hook only ran when watch finished waiting for its child.
  fx_in 'true &
    watch $! "$FXWT.out" "$FXWT.live" build m claude medium claude'
  [ "$RC" = 0 ] || fail "watch failed: $(cat "$T/$CASE/run.out")"
  ! compgen -G "$ST/*cost.json" || fail "watch created cost notice state"
}

cxrefreshsetup() {
  cxsetup
  fx_wt : b.txt one
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo '{"codexProxy":{"kind":"proxy","baseUrl":"https://px.example.com","roles":{"builder":"fallback","reviewer":"fallback"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":7}}' \
    '{"type":"turn.failed","error":{"message":"Your access token could not be refreshed."}}' > "$STUB/first"
  echo '{"type":"turn.completed","usage":{"input_tokens":20,"output_tokens":3}}' > "$STUB/second"
}

# A Codex judge that lost its sign-in never tried the fallback proxy.
t_judgerefresh() {
  cxrefreshsetup
  cat > "$STUB/review-cmd" <<'EOF'
if [ "$(wc -l < "$STUB/reviews")" -eq 1 ]; then
  echo '{"type":"turn.failed","error":{"message":"Your access token could not be refreshed because you have since logged out or signed in to another account. Please sign in again."}}'
  exit 1
fi
EOF
  echo 'F1 ACCEPT' > "$STUB/review.2"
  fx_in 'CALLSEAT="{\"agent\":\"codex\",\"model\":\"cx-1\",\"effort\":\"low\"}" judgecall "$FXWT" instructions findings'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/reviews")" -eq 2 ] && grep -qx 'F1 ACCEPT' "$FXWT.judge" \
    || fail "judge missed the proxy answer after a refresh refusal: $(cat "$T/$CASE/run.out")"
}

# A successful proxy build returned only its own tokens after the subscription lost its sign-in.
t_buildrefreshspent() {
  cxrefreshsetup
  G=$STUB sandboxstubs
  cat > "$STUB/cx-cmd" <<'EOF'
if ! grep -q conveyor-proxy "$STUB/cx-args"; then cat "$STUB/first"; exit 1; fi
echo two >> a.txt
cat "$STUB/second"
EOF
  # An unpriced cx-1 turn must not block the proxy retry under a dollar cap.
  fx_in 'echo "{}" > "$FXWT.settings"; USDBASE=1 session1 "$FXWT" "Build issue 7."'
  [ "$RC" = 0 ] && tail -1 "$T/$CASE/run.out" | jq -e '.route == "proxy" and .tokens.codex == 130 and .usage.input == 120 and .usage.output == 10' >/dev/null \
    || fail "build lost the subscription spend: $(cat "$T/$CASE/run.out")"
}

# A failed review retry added only the seconds of the subscription call to the blocked card's spend.
t_reviewrefreshspent() {
  cxrefreshsetup
  cat > "$STUB/review-cmd" <<'EOF'
if [ "$(wc -l < "$STUB/reviews")" -eq 1 ]; then cat "$STUB/first"; else cat "$STUB/second"; fi
exit 1
EOF
  fx_in 'PROXY_ROLE=reviewer REVIEW_TIMEOUT=60 codexreview "$FXWT" brief instructions cx-1 low'
  [ "$RC" = 2 ] && jq -e '.step == "review" and .route == "proxy" and .tokens.codex == 130 and .usage.input == 120 and .usage.output == 10' "$FXWT.spent" >/dev/null \
    || fail "failed review lost the subscription spend: $(cat "$T/$CASE/run.out")"
}
