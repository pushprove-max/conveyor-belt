# SPDX-License-Identifier: Apache-2.0
# Case helpers from reviewacct.test.sh that other case files use too: each file that uses one sources this file.
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/ctlrec.sh"

reviewacctsetup() { # <issues json>
  unset CLAUDE_CONFIG_DIR
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct1" "$T/$CASE/acct2"
  jq -cn --arg a "$T/$CASE/acct1" --arg b "$T/$CASE/acct2" '{accounts: [{name: "first", configDir: $a}, {name: "second", configDir: $b}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json"
  setup "$1"
  tune --slurpfile real "$SRC/lib/test-pack.json" '.models.allowed = $real[0].models.allowed | .models.allowed.claude += ["m"] | .tunables += {limitTtl: 0, poll: 1}'
  ctl() { loop control "$@" 2>&1; }
  [ "$(ctlrec reviewer claude claude-opus-5-5 | jq -r .reviewer.model)" = claude-opus-5-5 ] || fail "a Claude reviewer was not set"
  # Each session, build or review (the one given --tools), says the config folder it ran with.
  # stub: the shared claude does not say the config folder a session ran with
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
case " $* " in *" --tools "*) echo "review ${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/acct"; echo x >> "$STUB/reviews"
  echo '{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1,"output_tokens":1}}}'
  jq -cn --rawfile r "$STUB/review.$(wc -l < "$STUB/reviews")" '{type: "result", is_error: false, result: $r, num_turns: 1,
    usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 1}}'; exit 0 ;; esac
[ ! -e "$STUB/hold" ] || for i in $(seq 600); do [ -e "$STUB/go" ] && break; sleep 0.1; done
echo "build ${CLAUDE_CONFIG_DIR:-default}" >> "$STUB/acct"; echo two >> a.txt
echo '{"type":"result","is_error":false,"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":999,"output_tokens":5}}'
EOF
  # The second account is at 95 %, the rest at 10 %. With $STUB/switch, the first reading of the first account
  # moves the record to the second, as the owner would between the loop's reading and its pick.
  printf '%s\n' 'case ${CLAUDE_CONFIG_DIR:-} in */acct2) cat "$STUB/limit2" ;;' \
    "  */acct1) [ ! -e \"\$STUB/switch\" ] || { rm \"\$STUB/switch\"; bash $(printf %q "$SRC/conveyor.sh") control account second >/dev/null; }; echo '{\"seven_day\":{\"utilization\":10}}' ;;" \
    "  *) echo '{\"seven_day\":{\"utilization\":10}}' ;; esac" > "$STUB/limitcmd"
  echo '{"seven_day":{"utilization":95}}' > "$STUB/limit2"
  export CONVEYOR_LIMIT_CMD='. "$STUB/limitcmd"'
  ctl guard 90 >/dev/null; ctl account first >/dev/null
}
