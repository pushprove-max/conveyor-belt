#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the diff scan's dismissals (lib/relscan.sh, commands/release-scan.sh). `release-scan dismiss` keeps a
# warning of the last scan in release/scan-dismissed.json, keyed by pattern id, file and line text; relscan() leaves it
# out of count and items and counts it in dismissed; `release-scan keep` takes it back.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# rssetup: a release to cut (runsetup(): main tagged v1.0.0, a suite that passes), then a commit adds a.test.sh, whose
# lines 2 and 3 are each a test-sleep trap of commitaudit.py (its built-in patterns). RSW: the pause word, kept out of
# this file's own lines.
RSW='sleep'
rssetup() {
  runsetup ':'
  printf 'echo one\n%s 1\n  %s 3\n' "$RSW" "$RSW" > "$R/a.test.sh" && git -C "$R" add a.test.sh \
    && git -C "$R" commit -qm 'test: a' || fail "the fixture could not be made"
}
# rsedit <file content>: main's a.test.sh changed to it, committed.
rsedit() { printf '%s' "$1" > "$R/a.test.sh" && git -C "$R" commit -qam 'test: a changed' || fail "the fixture could not be made"; }
# rsscan: main pushed and `release-prep 1.1.0` run on it, the diff scan's real caller; prints the patternWarnings it
# kept in the release run's record.
rsscan() {
  local out
  git -C "$R" push -q origin main || fail "main could not be pushed"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  jq -ce '.patternWarnings | objects' "$RUN" || fail "release-prep kept no diff scan in its record: $(cat "$RUN" 2>&1)"
}

# Bug caught: a dismissed warning still counted, a dismissal lost when a line is added above it or kept when its own
# line changes, keep that does not bring it back, a store past 500 entries, and an unreadable store that fails the scan.
t_relscandismiss() {
  local w out st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  w=$(rsscan); jq -e '.count == 2 and .dismissed == 0 and [.items[] | .id, .line] == ["test-sleep", 2, "test-sleep", 3]' <<<"$w" > /dev/null \
    || fail "the scan did not give the two warnings: $w"
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' 2>&1) || fail "dismiss failed: $out"
  jq -e --arg t "$RSW 1" 'length == 1 and (.[0] | .id == "test-sleep" and .file == "a.test.sh" and .text == $t and .why == "it waits on purpose" and (.time | test("^[0-9]{4}-")))' "$st" > /dev/null \
    || fail "the store does not hold the dismissal: $(cat "$st")"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 1 and .dismissError == null and [.items[].line] == [3]' <<<"$w" > /dev/null || fail "the next scan did not leave the warning out: $w"
  rsedit "$(printf 'echo zero\necho one\n%s 1\n  %s 3\n' "$RSW" "$RSW")"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 1 and [.items[].line] == [4]' <<<"$w" > /dev/null || fail "a line added above ended the dismissal: $w"
  rsedit "$(printf 'echo zero\necho one\n%s 2\n  %s 3\n' "$RSW" "$RSW")"
  w=$(rsscan); jq -e '.count == 2 and .dismissed == 0 and [.items[].line] == [3, 4]' <<<"$w" > /dev/null || fail "the warning's own line changed and it did not come back: $w"
  out=$(loop release-scan dismiss test-sleep a.test.sh 4 --why 'also on purpose' 2>&1) || fail "dismiss failed: $out"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 1 and [.items[].line] == [3]' <<<"$w" > /dev/null || fail "the indented line was not dismissed: $w"
  out=$(loop release-scan keep test-sleep a.test.sh 4 2>&1) || fail "keep failed: $out"
  w=$(rsscan); jq -e '.count == 2 and .dismissed == 0' <<<"$w" > /dev/null || fail "keep did not bring the warning back: $w"
  # 500 entries, each with a 200-character reason and a 100-character line: a store over the size one argument may have
  # (review E2: the scan passed it as one, so it dismissed nothing and said nothing).
  jq -n '[range(500) | {id: "test-sleep", file: "a.test.sh", text: "\(.) \("t" * 100)", why: ("w" * 200), time: "2026-01-01T00:00:00Z"}]' > "$st" \
    && [ "$(wc -c < "$st")" -gt 131072 ] || fail "the fixture could not be made"
  out=$(loop release-scan dismiss test-sleep a.test.sh 3 --why 'a third' 2>&1) || fail "dismiss failed: $out"
  jq -e 'length == 500 and (.[0].text | startswith("1 ")) and .[-1].why == "a third"' "$st" > /dev/null || fail "the store did not drop its oldest entry past 500: $(jq -c '.[0], .[-1], length' "$st")"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 1 and .dismissError == null and [.items[].line] == [4] and [.dismissedItems[].line] == [3]' <<<"$w" > /dev/null \
    || fail "a full store of long entries did not leave the dismissed warning out: $w"
  echo 'not json' > "$st"
  w=$(rsscan); jq -e '.count == 2 and .dismissed == 0 and (.dismissError | test("scan-dismissed.json.*no warning is left out"))' <<<"$w" > /dev/null \
    || fail "an unreadable store did not dismiss nothing and say so: $w"
  out=$(. "$SRC/lib/relscan.sh" && relscansaid "$w") && grep -q 'found 2 warnings.*is not a JSON list that reads' <<<"$out" || fail "release-prep's line does not say the store cannot be read: $out"
  out=$(loop release-scan dismiss test-sleep a.test.sh 3 --why 'again' 2>&1); [ $? = 1 ] && [ "$(cat "$st")" = 'not json' ] || fail "dismiss wrote over an unreadable store: $out"
  # Bug (review E5): the record kept only the first 20 dismissed warnings, so keep refused the 21st. Lines 1 to 20
  # are dismissed in the store; line 21 shows, is dismissed, and keep takes it back.
  rsedit "$(for i in $(seq 21); do printf '%s %s\n' "$RSW" "$i"; done)"
  jq -n --arg w "$RSW" '[range(1; 21) | {id: "test-sleep", file: "a.test.sh", text: "\($w) \(.)", why: "on purpose", time: "2026-01-01T00:00:00Z"}]' > "$st" \
    || fail "the fixture could not be made"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 20 and [.items[].line] == [21]' <<<"$w" > /dev/null || fail "the scan did not leave lines 1 to 20 out: $w"
  out=$(loop release-scan dismiss test-sleep a.test.sh 21 --why 'on purpose' 2>&1) || fail "dismiss of line 21 failed: $out"
  w=$(rsscan); jq -e '.count == 0 and .dismissed == 21 and (.dismissedItems | length) == 21' <<<"$w" > /dev/null || fail "the scan did not keep all 21 dismissed warnings: $w"
  out=$(loop release-scan keep test-sleep a.test.sh 21 2>&1) || fail "keep of the 21st dismissed warning failed: $out"
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 20 and [.items[].line] == [21]' <<<"$w" > /dev/null || fail "keep did not bring line 21 back: $w"
}

# Bug caught: a dismissal or a keep of a warning the last scan does not hold that exits 0 or writes the store.
t_relscanrefuse() {
  local w out rc st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'no scan yet' 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] || fail "dismiss with no scan did not exit 2 alone ($rc): $out"
  rsscan > /dev/null
  out=$(loop release-scan dismiss test-sleep a.test.sh 1 --why 'not a warning' 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] && grep -q 'holds no warning test-sleep at a.test.sh:1; nothing changed' <<<"$out" || fail "dismiss of a line with no warning did not exit 2 alone ($rc): $out"
  out=$(loop release-scan dismiss raw-fsync a.test.sh 2 --why 'another pattern' 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] || fail "dismiss of another pattern's id did not exit 2 alone ($rc): $out"
  out=$(loop release-scan keep test-sleep a.test.sh 2 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] || fail "keep of a warning not dismissed did not exit 2 alone ($rc): $out"
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$st" ] || fail "dismiss with no reason did not exit 2 alone ($rc): $out"
  # Bug (review E1): keep took back the dismissal of a line of the same text that the scan never warned about. Line 2
  # comes before the newest tag; the same text added as line 4 is the one warning of that text.
  git -C "$R" tag v1.0.1 && git -C "$R" push -q origin v1.0.1 && rsedit "$(printf 'echo one\n%s 1\n  %s 3\n%s 1\n' "$RSW" "$RSW" "$RSW")" \
    || fail "the fixture could not be made"
  w=$(rsscan); jq -e '[.items[].line] == [4]' <<<"$w" > /dev/null || fail "the scan since v1.0.1 did not give line 4 alone: $w"
  out=$(loop release-scan dismiss test-sleep a.test.sh 4 --why 'on purpose' 2>&1) || fail "dismiss failed: $out"
  cp "$st" "$STUB/store-before"
  out=$(loop release-scan keep test-sleep a.test.sh 2 2>&1); rc=$?
  [ $rc = 2 ] && cmp -s "$st" "$STUB/store-before" && grep -q 'holds no warning test-sleep at a.test.sh:2; nothing changed' <<<"$out" \
    || fail "keep of a line the scan did not warn about did not exit 2 alone ($rc): $out $(cat "$st")"
}

# Bug caught (review of #3054, F1): release-prep gave the scan to jq as one argument, so a scan whose dismissed list
# ran over the 131072 bytes one argument may have kept no patternWarnings in the record, and keep exited 2. A file
# with a 100-byte path holds 500 lines of one warning, all dismissed by one entry.
t_relscanbig() {
  local w out p st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  p="$(printf 'd%.0s' $(seq 40))/$(printf 'f%.0s' $(seq 51)).test.sh"
  mkdir -p "$R/${p%/*}" && for i in $(seq 500); do printf '%s %s\n' "$RSW" 1; done > "$R/$p" && git -C "$R" add "$p" \
    && git -C "$R" commit -qm 'test: big' && mkdir -p "${st%/*}" \
    && jq -n --arg w "$RSW 1" --arg f "$p" '[{id: "test-sleep", file: $f, text: $w, why: "on purpose", time: "2026-01-01T00:00:00Z"}]' > "$st" \
    && [ ${#p} = 100 ] || fail "the fixture could not be made"
  # BASH_ENV empty: the runner's (tools/sh-accel/load.sh) loads a jq builtin, which takes an argument of any size; the
  # engine run by hand runs the jq program, which Linux starts only with each argument under 128 KiB.
  w=$(BASH_ENV='' rsscan); [ ${#w} -gt 131072 ] && jq -e '.dismissed == 500 and (.dismissedItems | length) == 500' <<<"$w" > /dev/null \
    || fail "the scan did not keep all 500 dismissed warnings in a record over 131072 bytes (${#w} bytes): ${w:0:300}"
  out=$(loop release-scan keep test-sleep "$p" 1 2>&1) || fail "keep of a dismissed warning in a large scan failed: $out"
}
