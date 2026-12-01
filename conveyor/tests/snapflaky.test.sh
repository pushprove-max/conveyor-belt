#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the held issues of a flaky push (health pushFlaky) in the kept snapshot as a reader prints it
# (snapprint, commands/snapshot.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The reader's health.pushFlaky.held, with what the control record was, for a failure message.
snapflaky_read() { # <what the control record is> <want>
  local out
  out=$(loop snapshot < /dev/null) || fail "the reader exited non-zero with $1"
  [ "$(jq -c .health.pushFlaky.held <<<"$out")" = "$2" ] \
    || fail "with $1 ($(cat "$ST/control.json" 2>/dev/null || echo 'no control record')), the reader's pushFlaky held was $(jq -c .health.pushFlaky.held <<<"$out"), not $2"
}

# Bug: health pushFlaky's held (the issues of a push over a flaky hook that the control record holds) was read only at
# the build. After `snapshot --fresh`, `control release 1` changed only the control record, so a reader of the kept
# snapshot, the Foreman's poll and `foreman status` among them, still said #1 was "held for the owner" until the next
# build, and the Foreman's wake, keyed by the push's time, kept saying it. The reader now takes held from the control
# record when it is newer than the build. The kept lock is held while it reads, so no writer replaces the kept
# snapshot under it.
t_snapflakyheld() {
  local lk now
  setup "$(jq -cs . <(issue 1 2026-11-01) <(issue 2 2026-11-02))"; mkdir -p "$ST"
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # Card c1 of #1, picked, landed and pushed over a hook that failed naming a file that passed alone.
  jq -cn --arg t "$now" '{card: "c1", issue: 1, time: $t, tokens: {claude: 1, codex: 0}, sha: "", reason: "", repo: "snapflaky"} as $l
      | ($l + {step: "picked", result: "ok", title: "one"}), ($l + {step: "landed", result: "ok", sha: "abc", product: false}),
        ($l + {step: "pushed", result: "ok", flaky: {files: ["b.test.sh"], issues: [1, 2]}})' >> "$ST/cards.jsonl" \
    || fail "the card's lines could not be written"
  loop control hold 1 > /dev/null && loop control hold 2 > /dev/null || fail "hold 1 and 2 were refused"
  loop snapshot --fresh > /dev/null || fail "the snapshot with #1 and #2 held exited non-zero"
  [ "$(jq -c .health.pushFlaky.held "$ST/snapshot.json")" = '[1,2]' ] \
    || fail "the kept snapshot built with #1 and #2 held said pushFlaky $(jq -c .health.pushFlaky "$ST/snapshot.json")"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  # The owner releases one of the two after the build.
  loop control release 1 > /dev/null || fail "control release 1 was refused"
  snapflaky_read "#1 released after the build" '[2]'
  # A record that does not read, or whose held is of another shape, leaves the kept held.
  printf '{"held":' > "$ST/control.json"; snapflaky_read "a control record cut short" '[1,2]'
  echo '{"held":["1"]}' > "$ST/control.json"; snapflaky_read "a held of strings" '[1,2]'
  echo '[]' > "$ST/control.json"; snapflaky_read "a control record that is no object" '[1,2]'
  # A record with no held key, an empty one and none: its defaults, none held.
  echo '{"mode":"run"}' > "$ST/control.json"; snapflaky_read "a control record with no held key" '[]'
  : > "$ST/control.json"; snapflaky_read "an empty control record" '[]'
  rm -f "$ST/control.json"; snapflaky_read "no control record" '[]'
  # A record older than the build is the one the build read: the kept held stands.
  echo '{"held":[]}' > "$ST/control.json" && touch -t 200001010000 "$ST/control.json" || fail "the control record could not be dated"
  snapflaky_read "a control record older than the build" '[1,2]'
  # A kept snapshot with no pushFlaky gets none.
  touch "$ST/control.json" && jq -c '.health.pushFlaky = null' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
    && touch -r "$ST/snapshot.json" "$ST/snapshot.json.new" && mv "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "the kept snapshot could not be rewritten"
  snapflaky_read "a kept snapshot with no pushFlaky" null
  exec {lk}>&-
}
