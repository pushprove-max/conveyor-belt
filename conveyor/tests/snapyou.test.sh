#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: your hold ({kind: "you"}) of open.held in the kept snapshot as a reader prints it (snapprint,
# commands/snapshot.sh), and the line `foreman status` makes of it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The reader's open.held as [issue, reasons, released], with what the control record was, for a failure message.
snapyou_read() { # <what the control record is> <want>
  local out
  out=$(loop snapshot < /dev/null) || fail "the reader exited non-zero with $1"
  [ "$(jq -c '[.open.held[] | [.issue, .reasons, (.released | type)]]' <<<"$out")" = "$2" ] \
    || fail "with $1 ($(cat "$ST/control.json" 2>/dev/null || echo 'no control record')), the reader's open.held was $(jq -c '[.open.held[] | [.issue, .reasons, .released]]' <<<"$out"), not $2"
}
# `foreman status` on the reader's snapshot now.
snapyou_status() {
  local snap=$T/$CASE/snap.json
  loop snapshot < /dev/null > "$snap" || fail "the reader exited non-zero"
  XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R \
    bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1
}

# Bug (#2038): `control release` changes only the control record, so the kept snapshot built before it still gave
# your hold as the reason, and `foreman status` said "your hold: control release" for an issue that `control release`
# then said is not held in this record: the owner ran it three times, to no end. The reader now drops your hold of an
# issue the record no longer holds and names what still holds it, and the next build queues one that nothing holds.
t_snapyourelease() {
  local lk out err
  setup "$(jq -cs . <(issue 1 2026-11-01) <(issue 2 2026-11-02) <(issue 3 2026-11-03))"; mkdir -p "$ST"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" \
    || fail "the host file could not be written"
  loop control hold 1 > /dev/null && loop control hold 2 > /dev/null && loop control hold 3 > /dev/null || fail "hold 1, 2 and 3 were refused"
  loop snapshot --fresh > /dev/null || fail "the snapshot with #1, #2 and #3 held exited non-zero"
  [ "$(jq -c '[.open.held[] | [.issue, .reasons]]' "$ST/snapshot.json")" = '[[1,[{"kind":"you"}]],[2,[{"kind":"you"}]],[3,[{"kind":"you"}]]]' ] \
    || fail "the kept snapshot built with #1, #2 and #3 held said $(jq -c .open.held "$ST/snapshot.json")"
  # #2 is held by a rule too (an approval), set in the kept snapshot with its date kept.
  jq -c '(.open.held[] | select(.issue == 2) | .reasons) += [{kind: "approve"}]' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
    && touch -r "$ST/snapshot.json" "$ST/snapshot.json.new" && mv "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "the kept snapshot could not be rewritten"
  # No build replaces the kept snapshot while the case reads it: the kept lock is held.
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  # The owner releases #1 and #2 after the build; a second release of #1 says it is not held in this record.
  loop control release 1 2 > /dev/null || fail "control release 1 2 was refused"
  err=$(loop control release 1 2>&1 > /dev/null) || fail "the second control release 1 was refused"
  grep -qF '#1 is not held in this record' <<<"$err" || fail "the second control release 1 did not say #1 is not held: $err"
  snapyou_read "#1 and #2 released after the build" '[[1,[],"string"],[2,[{"kind":"approve"}],"string"],[3,[{"kind":"you"}],"null"]]'
  out=$(snapyou_status)
  grep -qE '#1 \(you released it [0-9T:-]+Z\)' <<<"$out" && grep -qE '#2 \(waits for your yes; you released it [0-9T:-]+Z\)' <<<"$out" \
    && grep -qF '#3 (your hold: control release)' <<<"$out" && [ "$(grep -cF 'your hold' <<<"$out")" = 1 ] \
    || fail "foreman status on the kept snapshot after control release 1 2 (#3 still held) still gave your hold for #1 or #2, or not for #3: $out"
  # A record that does not read, or whose held is of another shape, leaves the kept reasons.
  local kept='[[1,[{"kind":"you"}],"null"],[2,[{"kind":"you"},{"kind":"approve"}],"null"],[3,[{"kind":"you"}],"null"]]'
  cp "$ST/control.json" "$T/$CASE/control.json" || fail "the control record could not be kept"
  printf '{"held":' > "$ST/control.json"; snapyou_read "a control record cut short" "$kept"
  echo '{"held":["3"]}' > "$ST/control.json"; snapyou_read "a held of strings" "$kept"
  echo '[]' > "$ST/control.json"; snapyou_read "a control record that is no object" "$kept"
  # A released date of another shape gives no date; the reason still goes.
  echo '{"held":[3],"released":{"1":5,"2":{"at":7}}}' > "$ST/control.json"
  snapyou_read "released dates of another shape" '[[1,[],"null"],[2,[{"kind":"approve"}],"null"],[3,[{"kind":"you"}],"null"]]'
  # A record with no held key, an empty one and none: its defaults, none held.
  echo '{"mode":"run"}' > "$ST/control.json"; snapyou_read "a control record with no held key" '[[1,[],"null"],[2,[{"kind":"approve"}],"null"],[3,[],"null"]]'
  : > "$ST/control.json"; snapyou_read "an empty control record" '[[1,[],"null"],[2,[{"kind":"approve"}],"null"],[3,[],"null"]]'
  rm -f "$ST/control.json"; snapyou_read "no control record" '[[1,[],"null"],[2,[{"kind":"approve"}],"null"],[3,[],"null"]]'
  # A record older than the build is the one the build read: the kept reasons stand.
  echo '{"held":[]}' > "$ST/control.json" && touch -t 200001010000 "$ST/control.json" || fail "the control record could not be dated"
  snapyou_read "a control record older than the build" "$kept"
  # The next build, with the record of the release back: #1, which nothing holds now, is queued, not held.
  cp "$T/$CASE/control.json" "$ST/control.json" || fail "the control record could not be put back"
  exec {lk}>&-
  out=$(loop snapshot --fresh < /dev/null) || fail "the build after control release 1 2 exited non-zero"
  [ "$(jq -c '[[.open.held[].issue], [.queue.next[].issue]]' <<<"$out")" = '[[3],[1,2]]' ] \
    || fail "the build after control release 1 2 (#3 held) gave held and queued $(jq -c '[[.open.held[].issue], [.queue.next[].issue]]' <<<"$out"), not #3 held and #1 #2 queued"
}
