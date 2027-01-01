#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: the refusal of a control record that is not whole (ctlread() and notwhole(), lib/control.sh) names the
# entry to fix.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A concurrent edit of another CLI must survive even if it lands just before the lock.
t_controlcompact() {
  setup '[]'
  local host=$XDG_CONFIG_HOME/conveyor/host.json before out value
  local -x REAL_FLOCK=$(type -P flock)
  mkdir -p "${host%/*}" || fail "no host folder"
  # The other writer takes the same lock first. A read made before flock would lose its edit.
  cat > "$STUB/flock" <<'EOF'
#!/usr/bin/env bash
host=$XDG_CONFIG_HOME/conveyor/host.json
if [[ /dev/fd/9 -ef "$host.lock" && ! -e "$STUB/written" ]]; then
  ( "$REAL_FLOCK" 8 && echo '{"compact":{"codex":450000},"foreman":{"compactAt":70}}' > "$host" && touch "$STUB/written" ) 8>>"$host.lock" || exit 1
fi
exec "$REAL_FLOCK" "$@"
EOF
  chmod +x "$STUB/flock"
  loop control compact claude 100000 && jq -e '.compact == {claude:100000,codex:450000} and .foreman.compactAt == 70' "$host" >/dev/null ||
    fail "control compact lost the change made before the host lock"
  loop control compact claude cli && jq -e '.compact.claude == "cli"' "$host" >/dev/null ||
    fail "control compact did not select Claude’s own limit"
  loop control compact claude default && jq -e '.compact == {codex:450000} and .foreman.compactAt == 70' "$host" >/dev/null ||
    fail "control compact default changed more than the selected key"
  before=$(<"$host")
  for value in 99999 1000001 350000.5 ''; do
    out=$(loop control compact claude "$value" 2>&1) && fail "control compact accepted '$value'"
    [[ $out == *compact.claude* && $(<"$host") == "$before" ]] || fail "bad Claude limit '$value' changed the host or had no error: $out"
  done
  out=$(loop control compact opencode default 2>&1) && fail "control compact accepted OpenCode"
  [[ $out == *opencode* && $(<"$host") == "$before" ]] || fail "unsupported CLI changed the host or had no error: $out"
}

# A retired rule must neither be set again nor survive the next write of an old record.
t_controlretiredrule() {
  local rc=0 c
  setup '[]'
  c=$ST/control.json
  loop control rules hiddenauthor=on >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "control rules hiddenauthor=on returned $rc instead of a usage error"
  echo '{"rules":{"hiddenauthor":true,"P2":false}}' > "$c"
  loop control | jq -e '.rules | (has("hiddenauthor") | not) and .P2 == false' >/dev/null || fail "control read the wrong rules"
  jq -e '.rules.hiddenauthor' "$c" >/dev/null || fail "control changed the file on read"
  loop control pause >/dev/null && jq -e '.mode == "pause" and (.rules | (has("hiddenauthor") | not) and .P2 == false)' "$c" >/dev/null \
    || fail "control pause did not retire just hiddenauthor"
}

# Bug it catches: with {"rules":{"healbatch":"on"}} in control.json, `conveyor.sh control` refused the record but named
# only the file, so the operator could not tell which entry to fix. It names rules.healbatch, and with a second bad
# entry (cap 0) beside it, both; a file that is not a JSON object says so.
t_controlwholeentry() {
  local out c
  setup '[]'
  c=$ST/control.json
  echo '{"rules":{"healbatch":"on"}}' > "$c"
  out=$(loop control pause 2>&1) && fail "control pause took a record with rules.healbatch \"on\": $out"
  [[ $out == *"$c is not a whole control record"*"rules.healbatch"* ]] || fail "the refusal of rules.healbatch \"on\" did not name that entry: $out"
  echo '{"cap":0,"rules":{"healbatch":"on"}}' > "$c"
  out=$(loop control pause 2>&1) && fail "control pause took a record with cap 0: $out"
  [[ $out == *"cap"*"rules.healbatch"* ]] || fail "the refusal of cap 0 and rules.healbatch \"on\" did not name both entries: $out"
  echo '[1]' > "$c"
  out=$(loop control pause 2>&1) && fail "control pause took a record that is a JSON array: $out"
  [[ $out == *"$c is not a whole control record"*"not a JSON object"* ]] || fail "the refusal of a JSON array did not say that it is not a JSON object: $out"
  # Bug it catches: with a valid saved start/startHeld pair (`control start held`) and two bad entries, the refusal
  # also named start and startHeld, as each of them alone over the defaults is not whole, so the operator was told to
  # fix settings that were right.
  rm -f "$c"
  loop control start held >/dev/null 2>&1 || fail "control start held failed on a whole record"
  jq '.cap = 0 | .rules.healbatch = "on"' "$c" > "$c.new" && mv "$c.new" "$c"
  out=$(loop control pause 2>&1) && fail "control pause took a record with cap 0 and rules.healbatch \"on\": $out"
  [[ $out == *"cap"*"rules.healbatch"* ]] || fail "the refusal after control start held did not name cap and rules.healbatch: $out"
  [[ $out != *" start"* ]] || fail "the refusal after control start held named the valid start/startHeld pair: $out"
}
