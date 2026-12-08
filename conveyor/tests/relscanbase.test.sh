#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `release-scan dismiss | keep --base <tag>` (commands/release-scan.sh), the tag of the diff scan the
# Board drew, refused once the last scan read from another tag; and the last scan's record, which each moves the
# warning in. The other cases of the diff scan's dismissals are in
# relscan.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# rbscan: main pushed and `release-prep 1.1.0` run on it, the diff scan's real caller; prints the patternWarnings it
# kept in the release run's record.
rbscan() {
  local out
  git -C "$R" push -q origin main || fail "main could not be pushed"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  jq -ce '.patternWarnings | objects' "$RUN" || fail "release-prep kept no diff scan in its record: $(cat "$RUN" 2>&1)"
}

# Bug caught (review E1): a Board form drawn on a scan from v1.0.0 that, once v1.0.1 is tagged and the same head is
# scanned again, dismisses or keeps the text v1.0.1 has at that line (a "del" pattern's line is read at the tag), as
# --sha alone matched the unchanged head.
t_relscanstalebase() {
  local w out rc s1 st=$T/$CASE/cards/release/scan-dismissed.json
  runsetup ':' 'keep me'
  echo 'keep me too' > "$R/old.txt" && git -C "$R" commit -qam 'old.txt changed' && git -C "$R" rm -q old.txt \
    && git -C "$R" commit -qm 'old.txt gone' || fail "the fixture could not be made"
  mkdir -p "$ST/testactions" && echo '[{"id": "gone-keep", "regex": "keep me", "side": "del", "reason": "a kept line taken out"}]' > "$ST/testactions/patterns.json" \
    || fail "the patterns file could not be made"
  w=$(rbscan); s1=$(jq -r .sha <<<"$w")
  jq -e '.baseTag == "v1.0.0" and any(.items[]; .id == "gone-keep" and .file == "old.txt" and .line == 1)' <<<"$w" > /dev/null \
    || fail "the scan from v1.0.0 did not give the deleted line: $w"
  git -C "$R" tag -a v1.0.1 -m 'Release 1.0.1' HEAD~1 && git -C "$R" push -q origin v1.0.1 || fail "v1.0.1 could not be tagged"
  w=$(rbscan); jq -e --arg s "$s1" '.sha == $s and .baseTag == "v1.0.1" and any(.items[]; .id == "gone-keep" and .line == 1)' <<<"$w" > /dev/null \
    || fail "the same head was not scanned again from v1.0.1: $w"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'taken out on purpose' --sha "$s1" --base v1.0.0 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] && grep -q 'not v1.0.0\.\.' <<<"$out" || fail "the form of the scan from v1.0.0 dismissed v1.0.1's line ($rc): $out $(cat "$st" 2>&1)"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'taken out on purpose' --sha "$s1" --base v1.0.1 2>&1) || fail "dismiss with the last scan's tag failed: $out"
  jq -e 'length == 1 and .[0].text == "keep me too"' "$st" > /dev/null || fail "the store does not hold v1.0.1's line: $(cat "$st")"
  # Review E6: keep runs once a dismissal of that line is saved, so only the tag check can refuse it.
  cp "$st" "$T/$CASE/store-before"
  out=$(loop release-scan keep gone-keep old.txt 1 --sha "$s1" --base v1.0.0 2>&1); rc=$?
  [ $rc = 2 ] && cmp -s "$st" "$T/$CASE/store-before" && grep -q 'not v1.0.0\.\.' <<<"$out" || fail "keep of the scan from v1.0.0 took back v1.0.1's dismissal ($rc): $out $(cat "$st")"
  out=$(loop release-scan keep gone-keep old.txt 1 --sha "$s1" --base v1.0.1 2>&1) || fail "keep with the last scan's tag failed: $out"
  jq -e 'length == 0' "$st" > /dev/null || fail "keep with the last scan's tag left the dismissal: $(cat "$st")"
}

# Bug caught (review E5): a Dismiss or Keep after release-prep recorded a scan, which read the store before it, left
# that scan's record showing the warning where it was, so a Board tab that drew the record undid the page's display.
# The command moves the warning in the last scan's record as it writes the store.
t_relscanrecord() {
  local w out
  runsetup ':' 'keep me'
  git -C "$R" rm -q old.txt && git -C "$R" commit -qm 'old.txt gone' || fail "the fixture could not be made"
  mkdir -p "$ST/testactions" && echo '[{"id": "gone-keep", "regex": "keep me", "side": "del", "reason": "a kept line taken out"}]' > "$ST/testactions/patterns.json" \
    || fail "the patterns file could not be made"
  w=$(rbscan); jq -e '.count == 1 and .dismissed == 0' <<<"$w" > /dev/null || fail "the scan did not give the deleted line: $w"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'taken out on purpose' 2>&1) || fail "dismiss failed: $out"
  jq -e '.patternWarnings | .count == 0 and .items == [] and .dismissed == 1
    and [.dismissedItems[] | [.id, .file, .line, .why]] == [["gone-keep", "old.txt", 1, "taken out on purpose"]]' "$RUN" > /dev/null \
    || fail "the last scan's record still shows the dismissed warning: $(jq -c .patternWarnings "$RUN")"
  out=$(loop release-scan keep gone-keep old.txt 1 2>&1) || fail "keep failed: $out"
  jq -e '.patternWarnings | .count == 1 and .dismissed == 0 and .dismissedItems == [] and [.items[] | [.id, .line, has("why")]] == [["gone-keep", 1, false]]' "$RUN" > /dev/null \
    || fail "the last scan's record still shows the kept warning dismissed: $(jq -c .patternWarnings "$RUN")"
}
