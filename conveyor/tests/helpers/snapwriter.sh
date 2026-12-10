#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Helpers of the kept snapshot's writer cases (snapshot.test.sh) and of other snapshot cases, which source this file.

# The writer cases build a snapshot, then run a reader, whose background writer (snapwriter) finds the kept
# snapshot due on the clock. writerkept <seconds>: marks the kept snapshot (a field kept, which no build writes), dates
# every file of the case and the state folder <seconds> ago and the GitHub answers' sum (KEPT.gh) now, as a build that
# ended now leaves them. writerend: runs the reader, waits for its writer to end (it dated KEPT.checked under the build
# lock and let go of the lock), and prints true when the kept snapshot is still the one marked: the writer built none.
# writersetup: the case's setup with one open issue: an empty issues list dates ISSUESREAD at each ask of GitHub, an
# input, so the writer would build every time.
writersetup() { setup "$(jq -cs . <(issue 1 2026-11-01 P2))"; }
writerkept() {
  local t
  jq -c '. + {kept: true}' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be marked"
  printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - $1))
  find "$T/$CASE" "$ST" -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json.gh" || fail "the case's files could not be dated $1 s ago"
  # The last writer's look: writerend waits for the next writer's.
  rm -f "$ST/snapshot.json.checked" || fail "the last writer's look could not be removed"
}
# hourmid: a TZ whose local time now is mid-hour (minute 30), so a time minutes ago and the writer's look share one
# local hour: snapsame() builds an idle snapshot of an earlier hour again for that alone (with the survey on), so a
# case of another input that crossed the hour would pass with no check of that input.
hourmid() { local m=$(((90 - 10#$(export TZ=UTC; printf '%(%M)T' -1)) % 60)); printf '<+00%02d>-00:%02d' "$m" "$m"; }
# daymid: a TZ whose local time now is noon (to the minute), so a time minutes ago and a snapshot a case makes share
# one local day: the snapshot's landed list keeps only the landings of its local day (landedpart(), snapmain.py), so a
# case run near local midnight would fail with no fault in the code.
daymid() {
  local m o
  m=$(export TZ=UTC; printf '%(%H %M)T' -1); m=$((10#${m% *} * 60 + 10#${m#* })); o=$(((720 - m + 1440) % 1440))
  # o minutes east of UTC; a POSIX TZ names the offset west of UTC, so east is "-". Over 12 hours east is west.
  if [ "$o" -gt 720 ]; then o=$((1440 - o)); printf 'XDM+%02d:%02d' $((o / 60)) $((o % 60)); else printf 'XDM-%02d:%02d' $((o / 60)) $((o % 60)); fi
}
writerend() {
  loop snapshot > /dev/null || fail "the reader failed"
  # wait: the writer runs in the background of the reader; its end is seen only from outside, as its lock let go.
  wait_until "[ -e '$ST/snapshot.json.checked' ] && flock -n '$ST/snapshot.json.lock' true" || fail "the writer did not end"
  jq -r '.kept // false' "$ST/snapshot.json"
}
