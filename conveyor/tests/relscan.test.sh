#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the diff scan's dismissals (lib/relscan.sh, commands/release-scan.sh). `release-scan dismiss` keeps a
# warning of the last scan in release/scan-dismissed.json, keyed by pattern id, file and line text; relscan() leaves it
# out of count and items and counts it in dismissed; `release-scan keep` takes it back. `release-scan dismiss | keep
# --base <tag>`, the tag of the diff scan the Board drew, is refused once the last scan read from another tag; and
# each moves the warning in the last scan's record. And release-prep's drafting mark in its record (t_relscandrafting).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# rssetup [base|same|del]: copies a cached baseline fixture (template(), tests/lib.sh) into the case's folder, restores
# origin and pack paths through caseown(), and sets R, STUB, ST, RUN and PATH.
#   base (default): runsetup ':' plus a.test.sh with two test-sleep lines (lines 2 and 3).
#   same: base with lines 2 and 3 of a.test.sh holding identical text.
#   del: runsetup ':' 'keep me' with old.txt removed and the "del" pattern gone-keep in patterns.json.
# RSW: the pause word, kept out of this file's own lines.
RSW='sleep'
rsend() {
  local sp sj
  ckpt_end
  { IFS= read -r -d '' sp < "$R/.conveyor/project.json"; [ -n "$sp" ]; } || fail "the fixture's pack could not be read"
  jsonstr sj "$STUB"; sj=${sj:1:${#sj}-2}
  [[ $sp == *"$sj"* ]] || fail "the fixture's pack does not name its stub folder"
  printf %s "${sp//"$sj"/__STUB__}" > "$1/project.json.tmpl" && rm -f "$R/.conveyor/project.json" \
    || fail "the fixture's pack template could not be kept"
}
rsmake_base() (
  CASE=${1#"$T/"}; runsetup ':'
  printf 'echo one\n%s 1\n  %s 3\n' "$RSW" "$RSW" > "$R/a.test.sh" && git -C "$R" add a.test.sh \
    && git -C "$R" commit -qm 'test: a' || fail "the fixture could not be made"
  rsend "$1"
)
rsmake_same() (
  CASE=${1#"$T/"}; rssetup base
  rsedit "$(printf 'echo one\n%s 1\n%s 1\n' "$RSW" "$RSW")"
  rsend "$1"
)
rsmake_del() (
  CASE=${1#"$T/"}; runsetup ':' 'keep me'
  git -C "$R" rm -q old.txt && git -C "$R" commit -qm 'old.txt gone' || fail "the fixture could not be made"
  mkdir -p "$ST/testactions" && echo '[{"id": "gone-keep", "regex": "keep me", "side": "del", "reason": "a kept line taken out"}]' > "$ST/testactions/patterns.json" \
    || fail "the patterns file could not be made"
  rsend "$1"
)
rssetup() { # [base|same|del]
  local k=${1:-base}
  [[ $k =~ ^(base|same|del)$ ]] || fail "rssetup: unknown fixture '$k'"
  { flock 9 && template "rs_$k" "rsmake_$k" 9>&-; } 9>"$FIXTURE.rs_$k.lock" || fail "the $k fixture could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
  RUN=$T/$CASE/cards/release/run.json
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.rs_$k/main" "$FIXTURE.rs_$k/stub" "$FIXTURE.rs_$k/origin" "$T/$CASE/" \
    || fail "the $k fixture could not be copied into the case's folder"
  FIXTURE=$FIXTURE.rs_$k caseown
  PATH=$STUB:$PATH
}
# rsedit <file content>: main's a.test.sh changed to it, committed.
rsedit() { printf '%s' "$1" > "$R/a.test.sh" && git -C "$R" commit -qam 'test: a changed' || fail "the fixture could not be made"; }
# rsprep: main pushed and `release-prep 1.1.0` run on it, the diff scan's real caller; prints the patternWarnings it
# kept in the release run's record.
rsprep() {
  local out
  git -C "$R" push -q origin main || fail "main could not be pushed"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  jq -ce '.patternWarnings | objects' "$RUN" || fail "release-prep kept no diff scan in its record: $(cat "$RUN" 2>&1)"
}
# rsscan: direct diff scan on HEAD through fx_in using release-prep.sh's own lasttag(), relrec() and diff-scan line,
# initializing $RUN when absent; prints the patternWarnings kept in $RUN.
rsscan() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 1
    . "$HERE/lib/relscan.sh" || exit 1
    eval "$(grep -E "^(relrec|lasttag)\(\) \{" "$HERE/commands/release-prep.sh")" || exit 1
    declare -F relrec lasttag > /dev/null || exit 1
    [ -s "$CARDS/release/run.json" ] || relrec -n "{}" || exit 1
    sha=$(git rev-parse HEAD) || exit 1
    scan=$(sed -n "/^releaseprep() {/,/^}/p" "$HERE/commands/release-prep.sh" | grep -F '\''relscan "$sha" "$last"'\'')
    [ -n "$scan" ] && [[ $scan != *$'\''\n'\''* ]] || { echo "release-prep diff-scan line not found"; exit 1; }
    eval "$scan"'
  [ "$RC" = 0 ] || fail "direct relscan failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -ce '.patternWarnings | objects' "$RUN" || fail "relscan kept no diff scan in its record: $(cat "$RUN" 2>&1)"
}

# Bug caught: a dismissed warning still counted, a dismissal lost when a line is added above it or kept when its own
# line changes, keep that does not bring it back, a store past 500 entries, and an unreadable store that fails the scan.
t_relscandismiss() {
  local w out r st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  w=$(rsprep); jq -e '.count == 2 and .dismissed == 0 and [.items[] | .id, .line] == ["test-sleep", 2, "test-sleep", 3]' <<<"$w" > /dev/null \
    || fail "the scan did not give the two warnings: $w"
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' 2>&1) || fail "dismiss failed: $out"
  jq -e --arg t "$RSW 1" 'length == 1 and (.[0] | .id == "test-sleep" and .file == "a.test.sh" and .text == $t and .why == "it waits on purpose" and (.time | test("^[0-9]{4}-")))' "$st" > /dev/null \
    || fail "the store does not hold the dismissal: $(cat "$st")"
  r=$(jq -c .rev <<<"$w"),$(jq -c .patternWarnings.rev "$RUN")
  w=$(rsprep); jq -e '.count == 1 and .dismissed == 1 and .dismissError == null and [.items[].line] == [3]' <<<"$w" > /dev/null || fail "the next scan did not leave the warning out: $w"
  # Bug (self-heals entry h7bd44ba30890, review E2): a scan had no rev, so the next scan of one commit and tag had the
  # same rev as the last, and a Board tab kept a mark it sent from the last one though the store changed since.
  jq -e --argjson r "[$r]" '.rev | numbers | IN($r[]) | not' <<<"$w" > /dev/null || fail "the scan's rev ($(jq -c .rev <<<"$w")) is one of the last scan's and dismiss's ($r)"
  # Bug caught: dismissedItems with no reason, so the Board's "1 dismissed" list could not say why after a reload.
  jq -e '[.dismissedItems[] | .line, .why] == [2, "it waits on purpose"]' <<<"$w" > /dev/null || fail "the dismissed warning does not carry its reason: $w"
  # Bug (review E3): dismiss refused a warning of the scan's dismissedItems, so the Board's Dismiss after a Keep with
  # no scan between them exited 2.
  out=$(loop release-scan keep test-sleep a.test.sh 2 2>&1) || fail "keep of a dismissed warning failed: $out"
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' 2>&1) || fail "dismiss after keep, with no scan between, failed: $out"
  jq -e 'length == 1 and .[0].why == "it waits on purpose"' "$st" > /dev/null || fail "the store does not hold the dismissal again: $(cat "$st")"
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

# Bug caught: `release-scan file` that files a card per warning, a held card for warnings of no pipeline file, a card
# whose scope does not name each warning's file:line, the area of a file fewer warnings name, a second card for
# warnings in a card that has not ended, a filed mark the next scan loses, and a warning the scan does not hold filed.
t_relscanfile() {
  local w out rc c tc st=$T/$CASE/cards/release/scan-filed.json; rssetup; tc=$ST/testactions/cards.json
  printf '%s 2\n' "$RSW" > "$R/b.test.sh" && git -C "$R" add b.test.sh && git -C "$R" commit -qm 'test: b' || fail "the fixture could not be made"
  tune '.labels.areaPaths = {paths: {"a.test.sh": "area:alpha", "b.test.sh": "area:beta"}, other: "area:other"}'
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  w=$(rsscan); jq -e '.count == 3' <<<"$w" > /dev/null || fail "the scan did not give the three warnings: $w"
  out=$(loop release-scan file test-sleep:b.test.sh:1 test-sleep:a.test.sh:2 test-sleep:a.test.sh:3 2>&1) || fail "release-scan file failed: $out"
  jq -e '.cards | length == 1 and (.[0] | .held == null and (.labels | index("area:alpha") and (index("area:beta") | not))
      and (.body | contains("test-sleep at a.test.sh:2") and contains("test-sleep at a.test.sh:3") and contains("test-sleep at b.test.sh:1") and (contains("from the Board") | not)))' "$tc" > /dev/null \
    || fail "the warnings did not make one queued card that names each, with the area of a.test.sh: $(cat "$tc")"
  c=$(jq -r '.cards[0].id' "$tc")
  jq -e --arg c "$c" '[.patternWarnings.items[].filed] == [$c, $c, $c]' "$RUN" > /dev/null || fail "the run's record does not mark the warnings filed in $c: $(jq -c .patternWarnings "$RUN")"
  jq -e --arg c "$c" 'length == 3 and all(.[]; .card == $c)' "$st" > /dev/null || fail "the store does not hold the three warnings: $(cat "$st")"
  out=$(loop release-scan file test-sleep:a.test.sh:2 test-sleep:b.test.sh:1 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null && grep -q 'in a card that has not ended' <<<"$out" || fail "a second run filed the same warnings again ($rc): $out $(cat "$tc")"
  w=$(rsscan); jq -e --arg c "$c" '[.items[].filed] == [$c, $c, $c]' <<<"$w" > /dev/null || fail "the next scan lost the filed mark: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:2 test-sleep:a.test.sh:3 2>&1); [ $? = 2 ] || fail "a warning still filed after a new scan was filed again: $out"
  out=$(loop release-scan file test-sleep:a.test.sh:1 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null && grep -q 'holds no warning test-sleep at a.test.sh:1; nothing filed' <<<"$out" || fail "a warning the scan does not hold was filed ($rc): $out"
}

# Bug caught: a warning that names a pipeline file filed in a queued card, which the belt builds with no yes.
t_relscanfilepipe() {
  local out tc; rssetup; tc=$ST/testactions/cards.json
  tune '.pipelineFiles = ["a.test.sh"]'
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) || fail "release-scan file failed: $out"
  jq -e '.cards | length == 1 and .[0].held == true and (.[0].body | contains("Cost to every card"))' "$tc" > /dev/null || fail "the card of a pipeline file is not held: $(cat "$tc")"
}

# Bug caught: a warning of a "del" pattern, whose line the range took out with its file, that cannot be filed (its line
# read at the commit scanned, which has no such file) or that the next filing files again.
t_relscanfiledel() {
  local w out rc tc; rssetup del; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  w=$(rsscan); jq -e 'any(.items[]; .id == "gone-keep" and .file == "old.txt" and .line == 1)' <<<"$w" > /dev/null || fail "the scan did not give the deleted line: $w"
  out=$(loop release-scan file gone-keep:old.txt:1 2>&1) || fail "a warning of a deleted file could not be filed: $out"
  jq -e '.cards | length == 1 and (.[0].body | contains("gone-keep at old.txt:1"))' "$tc" > /dev/null || fail "the deleted line's card does not name it: $(cat "$tc")"
  w=$(rsscan); jq -e '[.items[] | select(.id == "gone-keep") | .filed] | length == 1 and .[0] != null' <<<"$w" > /dev/null || fail "the next scan did not mark the deleted line filed: $w"
  out=$(loop release-scan file gone-keep:old.txt:1 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null || fail "the deleted line was filed again ($rc): $out"
}

# Bug caught (review of #3054, F4): dismiss and keep of a "del" pattern's warning read its line at the commit scanned,
# which no longer has old.txt, so dismiss exited 1; and the scan read the dismissal's line there too, so kept it.
t_relscandismissdel() {
  local w out st=$T/$CASE/cards/release/scan-dismissed.json; rssetup del
  w=$(rsscan); jq -e 'any(.items[]; .id == "gone-keep" and .file == "old.txt" and .line == 1)' <<<"$w" > /dev/null || fail "the scan did not give the deleted line: $w"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'taken out on purpose' 2>&1) || fail "dismiss of a deleted line failed: $out"
  jq -e 'length == 1 and .[0].text == "keep me"' "$st" > /dev/null || fail "the store does not hold the deleted line's text: $(cat "$st")"
  w=$(rsscan); jq -e '([.items[] | select(.id == "gone-keep")] | length) == 0 and [.dismissedItems[] | .id, .why] == ["gone-keep", "taken out on purpose"]' <<<"$w" > /dev/null \
    || fail "the next scan did not leave the deleted line out: $w"
  out=$(loop release-scan keep gone-keep old.txt 1 2>&1) || fail "keep of a deleted line failed: $out"
  w=$(rsscan); jq -e 'any(.items[]; .id == "gone-keep") and .dismissed == 0' <<<"$w" > /dev/null || fail "keep did not bring the deleted line back: $w"
}

# Bug caught (review of #3054, F2, F3, F5): a Board form drawn on an older scan that dismisses or keeps the text of
# another line at the same file and line in the newest scan (--sha names the scan the form was drawn on), and a stale
# tab's second dismiss that replaces the reason saved first.
t_relscanstale() {
  local w out rc s1 st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  w=$(rsscan); s1=$(jq -r .sha <<<"$w")
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'first reason' --sha "$s1" 2>&1) || fail "dismiss with the scan's sha failed: $out"
  rsscan > /dev/null
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'second reason' --sha "$s1" 2>&1); rc=$?
  [ $rc = 2 ] && jq -e 'length == 1 and .[0].why == "first reason"' "$st" > /dev/null && grep -q 'already dismissed' <<<"$out" \
    || fail "a second dismiss replaced the saved reason ($rc): $out $(cat "$st")"
  # Line 3 changes from "sleep 3" to "sleep 5" and a new scan runs: the form of the first scan is refused.
  rsedit "$(printf 'echo one\n%s 1\n  %s 5\n' "$RSW" "$RSW")"
  rsscan > /dev/null; cp "$st" "$STUB/store-before"
  out=$(loop release-scan dismiss test-sleep a.test.sh 3 --why 'on purpose' --sha "$s1" 2>&1); rc=$?
  [ $rc = 2 ] && cmp -s "$st" "$STUB/store-before" && grep -q "not ${s1:0:12}" <<<"$out" || fail "dismiss of an older scan's form dismissed the new line ($rc): $out $(cat "$st")"
  out=$(loop release-scan keep test-sleep a.test.sh 2 --sha "$s1" 2>&1); rc=$?
  [ $rc = 2 ] && cmp -s "$st" "$STUB/store-before" || fail "keep of an older scan's form changed the store ($rc): $out $(cat "$st")"
  out=$(loop release-scan keep test-sleep a.test.sh 2 --sha "$(jq -r .patternWarnings.sha "$RUN")" 2>&1) || fail "keep with the newest scan's sha failed: $out"
}

# Bug caught: a filed warning that claims another line of the same pattern and text in the same file.
t_relscanfilesame() {
  local w out rc tc; rssetup same; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) || fail "line 2, of the same text as line 3, was taken as filed: $out"
  w=$(rsscan); jq -e --slurpfile c "$tc" '[.items[].filed] == [$c[0].cards[1].id, $c[0].cards[0].id]' <<<"$w" > /dev/null || fail "the scan did not mark each line with its own card: $w $(cat "$tc")"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 2' "$tc" > /dev/null || fail "line 2 was filed again ($rc): $out"
}

# Self-heals entry he38dd94ef8ac. Bug caught: the store keyed a filed warning by its rank among the lines of its text
# alone, so fixing line 2 made filed line 3 rank 0, the next scan dropped its filed mark, and file filed it again.
t_relscanfilefixed() {
  local w out rc c tc; rssetup same; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  c=$(jq -r '.cards[0].id' "$tc")
  rsedit "$(printf 'echo one\necho fixed\n%s 1\n' "$RSW")"
  w=$(rsscan); jq -e --arg c "$c" '[.items[] | [.line, .filed]] == [[3, $c]]' <<<"$w" > /dev/null || fail "line 3 lost its filed mark once line 2 was fixed: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null || fail "line 3 was filed again once line 2 was fixed ($rc): $out $(cat "$tc")"
}

# Self-heals entry h01305044c35f. Bug it catches (relscanheld(), lib/relscan.sh): filing line 3 of two identical
# `sleep 1` lines, then pushing an unrelated commit touching another file, changed `at` so relscanheld() fell back to
# matching every line of the same text and marked unfiled line 2 as filed too, refusing `release-scan file` on line 2.
t_relscanfileothercommit() {
  local w out c tc; rssetup same; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  c=$(jq -r '.cards[0].id' "$tc")
  echo unrelated > "$R/other.txt" && git -C "$R" add other.txt && git -C "$R" commit -qm 'other file' || fail "unrelated commit failed"
  w=$(rsscan)
  jq -e --arg c "$c" '[.items[] | [.line, (.filed // null)]] == [[2, null], [3, $c]]' <<<"$w" > /dev/null \
    || fail "an unrelated commit made unfiled line 2 count as filed: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) || fail "release-scan file of unfiled line 2 failed after an unrelated commit: $out"
  jq -e '.cards | length == 2' "$tc" > /dev/null || fail "line 2 did not get its own card after an unrelated commit: $(cat "$tc")"
}

# Self-heals entry h2943291f26c7. Bug caught: file read a warning's side from the patterns file as it is now, so once
# the "del" pattern was taken out after the scan, it read the deleted file's line at the commit scanned and exited 1.
t_relscanfiledelgone() {
  local out tc; rssetup del; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  echo '[]' > "$ST/testactions/patterns.json" || fail "the pattern could not be taken out"
  out=$(loop release-scan file gone-keep:old.txt:1 2>&1) || fail "a deleted line's warning could not be filed once its pattern was taken out: $out"
  jq -e '.cards | length == 1 and (.[0].body | contains("gone-keep at old.txt:1"))' "$tc" > /dev/null || fail "the deleted line's card does not name it: $(cat "$tc")"
}

# Bug caught (review of the side fix): a scan saved before its warnings kept side gave a "del" pattern's warning side
# "add", so file and dismiss read the deleted file's line at the commit scanned and exited 1; such a warning takes its
# pattern's side in the patterns file as it is now.
t_relscanfiledelold() {
  local out tc; rssetup del; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  jq -c '.patternWarnings.items |= map(del(.side))' "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" || fail "the scan saved before side could not be made"
  out=$(loop release-scan file gone-keep:old.txt:1 2>&1) || fail "a deleted line's warning of a scan saved before side could not be filed: $out"
  jq -e '.cards | length == 1 and (.[0].body | contains("gone-keep at old.txt:1"))' "$tc" > /dev/null || fail "the deleted line's card does not name it: $(cat "$tc")"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'on purpose' 2>&1) || fail "a deleted line's warning of a scan saved before side could not be dismissed: $out"
}

# Bug caught: a warning whose card was shut, or whose issue was closed, before its first pick, kept as filed for good.
t_relscanfileshut() {
  local w out c tc; rssetup; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) || fail "release-scan file failed: $out"
  c=$(jq -r '.cards[0].id' "$tc")
  out=$(loop shut "$c" 2>&1) || fail "shut $c failed: $out"
  jq -e '.cards == []' "$tc" > /dev/null || fail "shut did not take $c off the record: $(cat "$tc")"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) && grep -q '^conveyor: release-scan: filed ' <<<"$out" || fail "a warning of a card shut before its pick was not filed again: $out"
  jq -e '.cards | length == 1' "$tc" > /dev/null || fail "no new card was filed after $c was shut: $(cat "$tc")"
  # A GitHub issue: the release's gh, which files no issue, with gh issue create and gh issue view --json closed as the
  # shared gh has them (an issue numbered from 7001; closed when $STUB/gone names it).
  loop control rules releaseissues=on > /dev/null || fail "control rules did not take releaseissues=on"
  mv "$STUB/gh" "$STUB/gh.rel" && printf '%s\n' '#!/usr/bin/env bash' \
    'case "$1 $2" in "issue create") n=$((7001 + $(cat "$STUB/made" 2>/dev/null | wc -l))); echo "$n" >> "$STUB/made"; echo "https://github.com/o/r/issues/$n" ;;' \
    '  "issue view") grep -qx "$3" "$STUB/gone" 2>/dev/null && echo "{\"closed\": true}" || echo "{\"closed\": false}" ;;' \
    '  *) exec "$STUB/gh.rel" "$@" ;; esac' > "$STUB/gh" && chmod +x "$STUB/gh" || fail "the gh stub could not be made" # stub: the release's gh (runsetup()) has no issue calls; this adds two

  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of an issue failed: $out"
  w=$(rsscan); jq -e '.items[1].filed == 7001' <<<"$w" > /dev/null || fail "the scan did not mark line 3 filed in the open issue 7001: $w"
  echo 7001 > "$STUB/gone"
  w=$(rsscan); jq -e '.items[1].filed == null' <<<"$w" > /dev/null || fail "the scan kept line 3 filed in issue 7001, closed before its pick: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) && grep -q 'filed 7002' <<<"$out" || fail "line 3 of the closed issue 7001 was not filed again: $out"
}

# Bug caught: the limit of the store of filed warnings that drops the entry of a card that has not ended, so that its
# warning is filed again.
t_relscanfilekeep() {
  local out rc tc st=$T/$CASE/cards/release/scan-filed.json; rssetup; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  rsscan > /dev/null
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1) || fail "release-scan file failed: $out"
  # 500 entries after it, of a card that has ended: it is in no record.
  jq -c '. + [range(500) | {id: "x", file: "x.sh", text: "t\(.)", nth: 0, card: "tc-gone", time: "2026-12-01T00:00:00Z"}]' "$st" > "$st.new" && mv "$st.new" "$st" \
    || fail "the store could not be filled"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  jq -e --slurpfile c "$tc" 'length == 2 and map(.card) == [$c[0].cards[0].id, $c[0].cards[1].id]' "$st" > /dev/null \
    || fail "past the limit, the store did not keep the entries of open cards alone: $(jq -c 'length, .[:3]' "$st")"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 2' "$tc" > /dev/null || fail "a warning of an open card was filed again past the limit ($rc): $out"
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

# Self-heals entry h17efa4f76bfe. Bug it catches: dismiss and keep moved only the line asked for in the last scan's
# record, though the store's one entry holds every line of that pattern id, file and text: after a dismiss of line 2,
# line 3 (the same text) stayed in the table, and after a keep of line 3, line 2 stayed in the dismissed list, where
# its own keep found no dismissal.
t_relscansametext() {
  local out; rssetup same
  out=$(rsscan); jq -e '.count == 2 and [.items[].line] == [2, 3]' <<<"$out" > /dev/null || fail "the scan did not give lines 2 and 3: $out"
  out=$(loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' 2>&1) || fail "dismiss failed: $out"
  jq -e '.patternWarnings | .count == 0 and .items == [] and .dismissed == 2 and ([.dismissedItems[].line] | sort) == [2, 3]' "$RUN" > /dev/null \
    || fail "dismiss of line 2 did not move line 3, of the same text, to the dismissed list too: $(jq -c .patternWarnings "$RUN")"
  out=$(loop release-scan keep test-sleep a.test.sh 3 2>&1) || fail "keep failed: $out"
  jq -e '.patternWarnings | .count == 2 and ([.items[].line] | sort) == [2, 3] and .dismissed == 0 and .dismissedItems == []' "$RUN" > /dev/null \
    || fail "keep of line 3 did not bring line 2, of the same text, back too: $(jq -c .patternWarnings "$RUN")"
}

# Self-heals entry ha100ca17780c. Bug it catches: dismiss wrote the run's record under the records' lock, release-prep
# (relrec()) under none and file under a third, all through one release/run.json.new, so a dismiss between release-prep's
# read and its rename lost the suite's result, or failed its rename. Each writer now holds release/run.json.lock from
# its read to its rename. A jq stand-in on PATH holds dismiss's record write after it read the record, at the weak point,
# until the test lets it go; then `release-scan file` (rsfile()) marks line 3 filed, and relrec() sets the record's main.
# A flock stand-in on their PATH says when each waits on the record's lock; an end before that says it did not wait.
# All three updates must be in the record at the end. BASH_ENV is empty so the engine runs the jq and flock on PATH, not
# the runner's built-in ones (tools/sh-accel/load.sh). The flock stand-in knows the lock by p_fdis() (bug: its
# `/dev/fd/<n> -ef` test is false on macOS, so the case failed there with each writer right).
# Self-heals entry hff2895105ab4. Bug it also catches: relrelost() (lib/machine.sh), which takes a failed release run's
# restart mark off after a machine-restart, wrote the record under the release lock alone, so a dismiss between its
# read and its rename was lost. The record carries that mark from the start; `machine-restart --now` (relrelost())
# runs as a fourth writer.
t_relscanlock() {
  local d=$T/$CASE/hold out jq fl fd x y z lk=$T/$CASE/cards/release/run.json.lock; rssetup
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  out=$(rsscan) || fail "the scan failed: $out"
  jq '.kind = "release" | .step = "release-prep" | .state = "failed" | .ended = "2026-01-01T00:00:00Z" | .restarted = "2026-01-01T00:00:01Z"' \
    "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" || fail "the restart mark could not be put on the record"
  jq=$(type -P jq) && fl=$(type -P flock) && mkdir -p "$d/bin" "$d/fbin" && mkfifo "$d/at" "$d/go" "$d/second" && printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *dismissedItems*'\$back'*) \"$jq\" \"\$@\" > '$d/held'; r=\$?; echo at > '$d/at'; read -r _ < '$d/go'; cat '$d/held'; exit \$r ;; esac" \
    "exec \"$jq\" \"\$@\"" > "$d/bin/jq" && chmod +x "$d/bin/jq" \
    && printf '%s\n' '#!/usr/bin/env bash' ". '$SRC/lib/portable.sh' && p_fdis \"\$1\" '$lk' && echo lock > '$d/second'" "exec \"$fl\" \"\$@\"" > "$d/fbin/flock" \
    && chmod +x "$d/fbin/flock" || fail "the jq and flock stand-ins could not be made"
  exec {fd}<>"$d/second"
  (BASH_ENV='' PATH=$d/bin:$PATH loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' > "$d/out" 2>&1; echo $? > "$d/rc") &
  read -t 60 -r _ <> "$d/at" || fail "dismiss did not reach its write of the run's record"
  (BASH_ENV='' PATH=$d/fbin:$PATH loop release-scan file test-sleep:a.test.sh:3 > "$d/out2" 2>&1; echo $? > "$d/rc2"; echo ended > "$d/second") &
  read -t 60 -r x <&"$fd" || x=none
  # Review of ha100ca17780c's card: release-prep ends before dismiss starts, so it never wrote while dismiss held the
  # record. relrec() is called here: its own text and RELRUN's line, as sourcing release-prep.sh runs its main.
  (BASH_ENV='' PATH=$d/fbin:$PATH CARDS=$T/$CASE/cards bash -c '. "$1/lib/relrun.sh" && eval "$(grep -E "^(RELRUN=|relrec\(\))" "$1/commands/release-prep.sh")" \
    && declare -F relrec > /dev/null && relrec --arg m "relrec ran" ".main = \$m"' _ "$SRC" > "$d/out3" 2>&1; echo $? > "$d/rc3"; echo ended > "$d/second") &
  read -t 60 -r y <&"$fd" || y=none
  # The real `machine-restart --now`, which takes the mark off through restartgo()'s call of relrelost() (bug, review
  # of hff2895105ab4's card: the case called relrelost() itself, so a restartgo() that no longer called it passed).
  # The systemctl and launchctl stand-ins stand for the service's restart (machinekick()): no real service restarts.
  printf '%s\n' '#!/usr/bin/env bash' "echo \"\${0##*/} \$*\" >> '$d/kicked'" > "$d/fbin/systemctl" && cp "$d/fbin/systemctl" "$d/fbin/launchctl" \
    && chmod +x "$d/fbin/systemctl" "$d/fbin/launchctl" || fail "the service stand-ins could not be made"
  # relrelost() finds the project's cards folder as reccards() does: by the name its state folder keeps, beside main.
  ln -s cards "$T/$CASE/conveyor-cards" && printf 'conveyor-cards\n' > "$ST/cards-folder" || fail "the cards folder's name could not be kept"
  (BASH_ENV='' PATH=$d/fbin:$PATH loop machine-restart --now > "$d/out4" 2>&1; echo $? > "$d/rc4"; echo ended > "$d/second") &
  read -t 60 -r z <&"$fd" || z=none
  echo go > "$d/go"; wait; exec {fd}>&-
  [ "$x" = lock ] || fail "file did not wait on the record's lock while dismiss held its write of the record ($x): $(cat "$d/out2")"
  [ "$y" = lock ] || fail "relrec() did not wait on the record's lock while dismiss held its write of the record ($y): $(cat "$d/out3")"
  [ "$z" = lock ] || fail "machine-restart --now (relrelost()) did not wait on the record's lock while dismiss held its write of the record ($z): $(cat "$d/out4")"
  [ "$(cat "$d/rc")" = 0 ] && [ "$(cat "$d/rc2")" = 0 ] && [ "$(cat "$d/rc3")" = 0 ] && [ "$(cat "$d/rc4")" = 0 ] && [ ! -s "$d/out4" ] \
    || fail "dismiss, file, relrec() or machine-restart failed: $(cat "$d/out" "$d/out2" "$d/out3" "$d/out4")"
  grep -q 'conveyor-machine' "$d/kicked" 2>/dev/null || fail "machine-restart --now did not restart the service: $(cat "$d/kicked" "$d/out4" 2>&1)"
  jq -e '.main == "relrec ran" and .restarted == null and (.patternWarnings | [.dismissedItems[].line] == [2] and ([.items[] | select(.line == 3) | .filed] | length == 1 and .[0] != null))' "$RUN" > /dev/null \
    || fail "the record lost dismiss's, file's, relrec()'s or relrelost()'s update, written at once: $(jq -c '{main, restarted, patternWarnings}' "$RUN")"
}

# Bug caught (review of #3054, F1): release-prep gave the scan to jq as one argument, so a scan whose dismissed list
# ran over the 131072 bytes one argument may have kept no patternWarnings in the record, and keep exited 2. A file
# with a 100-byte path holds 40 lines of one custom non-test-sleep pattern (2950-byte reason, 200-byte dismissal why),
# so the raw commit audit stays within 131072 bytes with all 40 hits while the expanded relscan output exceeds 131072.
# Also caught: the record kept only the first 20 warnings not dismissed, so a dismiss of one entry that covers all 40
# moved and counted only those in items, leaving the 22 in more still found.
t_relscanbig() {
  local w out p why au=$T/$CASE/audit.json st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  p="$(printf 'd%.0s' $(seq 40))/$(printf 'f%.0s' $(seq 51)).test.sh"
  why=$(printf 'w%.0s' $(seq 200))
  mkdir -p "$R/${p%/*}" "$ST/testactions" "${st%/*}" \
    && printf 'BIG_HIT_MARKER\n%.0s' $(seq 40) > "$R/$p" && git -C "$R" add "$p" && git -C "$R" commit -qm 'test: big' \
    && jq -n '[{id: "big-hit", regex: "BIG_HIT_MARKER", reason: ("r" * 2950)}]' > "$ST/testactions/patterns.json" \
    && jq -n --arg f "$p" --arg w "$why" '[{id: "big-hit", file: $f, text: "BIG_HIT_MARKER", why: $w, time: "2026-01-01T00:00:00Z"}]' > "$st" \
    && [ ${#p} = 100 ] || fail "the fixture could not be made"
  python3 "$SRC/tools/commitaudit.py" --repo "$R" --diff v1.0.0..HEAD --patterns "$ST/testactions/patterns.json" --out "$au" \
    && [ "$(wc -c < "$au")" -le 131072 ] && jq -e '([.patternHits[] | select(.patternId == "big-hit")] | length) == 40' "$au" > /dev/null \
    || fail "the raw commit audit did not fit all 40 hits within 131072 bytes ($(wc -c < "$au" 2>/dev/null) bytes)"
  # BASH_ENV empty: the runner's (tools/sh-accel/load.sh) loads a jq builtin, which takes an argument of any size; the
  # engine run by hand runs the jq program, which Linux starts only with each argument under 128 KiB.
  w=$(BASH_ENV='' rsprep); [ ${#w} -gt 131072 ] && jq -e '.count == 2 and .dismissed == 40 and (.dismissedItems | length) == 40' <<<"$w" > /dev/null \
    || fail "the scan did not keep all 40 dismissed warnings in a record over 131072 bytes (${#w} bytes): ${w:0:300}"
  out=$(loop release-scan keep big-hit "$p" 1 2>&1) || fail "keep of a dismissed warning in a large scan failed: $out"
  jq -e '.patternWarnings | .count == 42 and (.items | length) == 20 and (.more | length) == 22 and .dismissed == 0' "$RUN" > /dev/null \
    || fail "keep did not bring all 40 back beside a.test.sh's 2: $(jq -c '.patternWarnings | del(.items, .more)' "$RUN")"
  out=$(loop release-scan dismiss big-hit "$p" 1 --why "$why" 2>&1) || fail "dismiss of a warning in a large scan failed: $out"
  jq -e '.patternWarnings | .count == 2 and ([.items[].file] | unique) == ["a.test.sh"] and .more == [] and .dismissed == 40 and (.dismissedItems | length) == 40' "$RUN" > /dev/null \
    || fail "dismiss of one entry that covers 40 warnings did not move and count each: $(jq -c '.patternWarnings | del(.items, .more, .dismissedItems)' "$RUN")"
}

# Self-heals list. Bug it catches: a scan saved before the record kept more (the warnings past the first 20 were in its
# count alone) was changed by a dismiss as though its items were all its warnings: of the 25 warnings of b.test.sh
# that one entry covers, the 18 among the items moved, and the record said 9 found and 18 dismissed, not 2 and 25.
# Such a record is left as it is. And (self-heals list) the dismissal was still saved, so the Board showed 27 found
# and 0 dismissed until the next diff scan: the command now writes nothing, exits 2 and says to run the scan again.
t_relscanoldrec() {
  local out i rc st=$T/$CASE/cards/release/scan-dismissed.json; rssetup
  for i in $(seq 25); do printf '%s %s\n' "$RSW" 1; done > "$R/b.test.sh" && git -C "$R" add b.test.sh \
    && git -C "$R" commit -qm 'test: b' || fail "the fixture could not be made"
  rsscan > /dev/null
  jq -c '.patternWarnings |= del(.more)' "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" \
    && jq -e '.patternWarnings | .count == 27 and (.items | length) == 20' "$RUN" > /dev/null || fail "the scan saved before more could not be made: $(jq -c '.patternWarnings | del(.items)' "$RUN")"
  out=$(loop release-scan dismiss test-sleep b.test.sh 1 --why 'on purpose' 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "dismiss in a scan saved before more exited $rc, not 2: $out"
  [ ! -s "$st" ] || jq -e 'length == 0' "$st" > /dev/null || fail "dismiss in a scan saved before more saved the dismissal, which the record cannot show: $(cat "$st")"
  jq -e '.patternWarnings | .count == 27 and (.dismissed // 0) == 0 and (.items | length) == 20 and ([.dismissedItems[]?] | length) == 0' "$RUN" > /dev/null \
    || fail "dismiss changed the counts of a scan saved before more, whose warnings past the first 20 it cannot see: $(jq -c '.patternWarnings | {count, dismissed, items: (.items | length), dismissedItems: ([.dismissedItems[]?] | length)}' "$RUN")"
  [[ $out == *"in its count alone"*"run the diff scan again"*"nothing changed"* ]] || fail "dismiss did not say why the scan saved before more was refused: $out"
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
  w=$(rsscan); s1=$(jq -r .sha <<<"$w")
  jq -e '.baseTag == "v1.0.0" and any(.items[]; .id == "gone-keep" and .file == "old.txt" and .line == 1)' <<<"$w" > /dev/null \
    || fail "the scan from v1.0.0 did not give the deleted line: $w"
  git -C "$R" tag -a v1.0.1 -m 'Release 1.0.1' HEAD~1 && git -C "$R" push -q origin v1.0.1 || fail "v1.0.1 could not be tagged"
  w=$(rsscan); jq -e --arg s "$s1" '.sha == $s and .baseTag == "v1.0.1" and any(.items[]; .id == "gone-keep" and .line == 1)' <<<"$w" > /dev/null \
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
  local w out; rssetup del
  w=$(rsscan); jq -e '.count == 1 and .dismissed == 0' <<<"$w" > /dev/null || fail "the scan did not give the deleted line: $w"
  out=$(loop release-scan dismiss gone-keep old.txt 1 --why 'taken out on purpose' 2>&1) || fail "dismiss failed: $out"
  jq -e '.patternWarnings | .count == 0 and .items == [] and .dismissed == 1
    and [.dismissedItems[] | [.id, .file, .line, .why]] == [["gone-keep", "old.txt", 1, "taken out on purpose"]]' "$RUN" > /dev/null \
    || fail "the last scan's record still shows the dismissed warning: $(jq -c .patternWarnings "$RUN")"
  # Bug caught (review E1, E2 of the Diff Scan's marks): the answer named no rev, so a Board tab guessed which record
  # held its write, and a record of another write (a Dismiss of another warning, read before this one) undid a Keep.
  # The answer names the rev the write gave the record.
  [[ $out == *"(the run's record: rev $(jq -r .patternWarnings.rev "$RUN"))" ]] || fail "dismiss's answer names not the record's rev $(jq -c .patternWarnings.rev "$RUN"): $out"
  out=$(loop release-scan keep gone-keep old.txt 1 2>&1) || fail "keep failed: $out"
  jq -e '.patternWarnings | .count == 1 and .dismissed == 0 and .dismissedItems == [] and [.items[] | [.id, .line, has("why")]] == [["gone-keep", 1, false]]' "$RUN" > /dev/null \
    || fail "the last scan's record still shows the kept warning dismissed: $(jq -c .patternWarnings "$RUN")"
  [[ $out == *"(the run's record: rev $(jq -r .patternWarnings.rev "$RUN"))" ]] || fail "keep's answer names not the record's rev $(jq -c .patternWarnings.rev "$RUN"): $out"
}

# Bug caught (review E6): dismiss read the rev it names from run.json again once the record's lock was free, so a
# release-prep that replaced the record (relstart(): no scan in it) in between left the answer with no rev, and the
# Board guessed which record held the write. The jq stand-in plays that release-prep: it replaces the record at the
# first jq call after the write, the point where the lock is free.
t_relscanrevlock() {
  local d=$T/$CASE/race out jq rev
  rssetup
  out=$(rsscan) || fail "the scan failed: $out"
  jq=$(type -P jq) && mkdir -p "$d/bin" && printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *'.rev = rev(.rev)'*) \"$jq\" \"\$@\"; r=\$?; touch '$d/wrote'; exit \$r ;; esac" \
    "[ ! -e '$d/wrote' ] || [ -e '$d/done' ] || { cp '$RUN' '$d/written' && echo '{\"kind\": \"release\", \"step\": \"release-prep\"}' > '$RUN' && touch '$d/done'; }" \
    "exec \"$jq\" \"\$@\"" > "$d/bin/jq" && chmod +x "$d/bin/jq" || fail "the jq stand-in could not be made"
  out=$(BASH_ENV='' PATH=$d/bin:$PATH loop release-scan dismiss test-sleep a.test.sh 2 --why 'it waits on purpose' 2>&1) || fail "dismiss failed: $out"
  [ -e "$d/done" ] || fail "the record was not replaced after the write: $out"
  rev=$(jq -r '.patternWarnings.rev | numbers' "$d/written") && [ -n "$rev" ] || fail "the write gave the record no rev: $(cat "$d/written")"
  [[ $out == *"(the run's record: rev $rev)" ]] || fail "dismiss's answer names not the rev it wrote ($rev) once release-prep replaced the record: $out"
}

# Bug caught (review E2): the Board read release-prep's draft from the list of notes files on main, which lists an
# empty notes file that release-prep drafts over, so it said "Checking main" while the model drafted. release-prep marks
# its record drafting while the model writes the draft (releaseprep()), and takes the mark out when the draft fails.
t_relscandrafting() {
  local out
  runsetup ':'
  : > "$R/docs/releases/1.1.0.md" && git -C "$R" commit -qam 'docs: empty notes' && git -C "$R" push -q origin main || fail "the fixture could not be made"
  # stub: the drafter keeps the record as it is while the model runs, and gives no notes, so the draft fails
  printf '#!/usr/bin/env bash\ncat > /dev/null\ncp %q "$STUB/seen"\nexit 1\n' "$RUN" > "$STUB/claude"
  out=$(loop release-prep 1.1.0 2>&1) && fail "release-prep 1.1.0 went on with no notes drafted: $out"
  [ "$(jq -c .drafting "$STUB/seen" 2>/dev/null)" = true ] || fail "the record did not say drafting while the model drafted: $(cat "$STUB/seen" 2>&1) $out"
  [ "$(jq -c .drafting "$RUN")" = null ] || fail "the failed draft left drafting in the record: $(cat "$RUN")"
}
