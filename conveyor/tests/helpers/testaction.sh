# SPDX-License-Identifier: Apache-2.0
# Case helpers from testaction.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/wait.sh"

# The setup of a test-action case: main holds the test file tests/x.test.sh, and claude is a Tests session that keeps
# its arguments ($STUB/ta-args) and prompt ($STUB/ta-prompt.<pid>), writes its first words, tries to file an issue
# and to write a file of the repo it runs in (each try's exit status in $STUB/ta-tries), waits for $STUB/ta-go, then
# writes $STUB/ta-last (when there is one) and ends. When the case has a $STUB/ta-skeptic, the Skeptic writes that instead.
tasetup() {
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$R/tests" && echo 'echo ok' > "$R/tests/x.test.sh" && git -C "$R" add tests && git -C "$R" commit -qm 'a test file' || fail "the test file could not be committed"
  wait_fn > "$STUB/wait-poll" # wait_poll, which the stand-in session reads
  # stub: the stand-in session waits on the case's hold (wait_poll) and keeps each ask, which the shared claude cannot
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
. "$STUB/wait-poll"
printf '%s\n' "$*" >> "$STUB/ta-args"; cat > "$STUB/ta-prompt.$$"
echo '{"type":"assistant","message":{"content":[{"type":"text","text":"first words"}]}}'
gh issue create --title t --body b > /dev/null 2>&1; echo "gh $?" >> "$STUB/ta-tries"
{ echo changed >> a.txt; } 2>/dev/null; echo "write $?" >> "$STUB/ta-tries"
wait_poll [ -e "$STUB/ta-go" ]
last=$STUB/ta-last
[ ! -f "$STUB/ta-skeptic" ] || ! grep -q 'You are the Skeptic' "$STUB/ta-prompt.$$" || last=$STUB/ta-skeptic
[ ! -f "$last" ] || jq -cn --rawfile t "$last" '{type: "assistant", message: {content: [{type: "text", text: $t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
}
tarec() { jq -r "$2" "$ST/testactions/$1.json" 2>/dev/null; } # <id> <jq filter>: of the action's record
# taengine: the checkout $R's engine, conveyor/conveyor.sh, which an ask runs where the record is.
taengine() {
  mkdir -p "$R/conveyor" && printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$SRC/conveyor.sh" > "$R/conveyor/conveyor.sh" \
    || fail "the checkout's engine could not be made"
}
# taalpha: taengine, and alpha a record of the host file with its main checkout $R, so `foreman.sh ask alpha <command>`
# runs the command there.
taalpha() {
  local h=$XDG_CONFIG_HOME/conveyor/host.json
  taengine
  mkdir -p "${h%/*}" && { cat "$h" 2>/dev/null || echo '{}'; } \
    | jq --arg r "$R" '.records = [(.records // [])[] | select(.repo != "alpha")] + [{repo: "alpha", main: $r}]' > "$h.new" \
    && mv "$h.new" "$h" || fail "the host file's record alpha could not be written"
}
# The newest run the judge is told of (testfacts(), called as the session's start calls it), or what <jq filter> reads
# of all it is told.
tanewest() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/testaction.sh")" && testfacts tests/x.test.sh | jq -c "${1:-.newest}" ); } # [jq filter]
