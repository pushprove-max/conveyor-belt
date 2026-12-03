#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the git history scanner (tools/commitaudit.py) on a synthetic fixture repository, each run under
# `python3 -I -S`, so a third-party import fails the case.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# ca_commit <repo> <day> <message>: a commit of all of <repo>'s changes on day <day> of the fixture's clock (UTC).
ca_commit() {
  local d=$((1767225600 + $2 * 86400))
  git -C "$1" add -A && GIT_AUTHOR_DATE="@$d +0000" GIT_COMMITTER_DATE="@$d +0000" git -C "$1" commit -qm "$3" \
    || fail "the fixture's commit of day $2: $3"
}
# ca_run <repo> <out> <argument>...: commitaudit.py on <repo>, its dossier in <out>; a failure fails the case.
ca_run() {
  python3 -I -S "$SRC/tools/commitaudit.py" --repo "$1" --out "$2" "${@:3}" > "$T/$CASE/err" 2>&1 \
    || fail "commitaudit.py --repo $1 ${*:3} failed: $(cat "$T/$CASE/err")"
}
# ca_finding <n> <finding> <where>: one `### F<n>` section of a batched follow-up message.
ca_finding() { printf '### F%s\nFinding: %s\nWhere: %s\nKind: harm: quoted [P0] text that is no finding.\n\n' "$@"; }

# One fixture of each shape the scanner reads: single P0 and P1 findings, a batched follow-up of 2, a depth-2 cascade
# on conveyor/lib/b.sh (each a single finding that its own `### F1` section repeats), 5 findings on conveyor/lib/c.sh
# in a day, a raw os.fsync and realpath diff in conveyor/state.py, a clean commit after them and a merge.
t_commitaudit() {
  local r=$T/$CASE/repo o=$T/$CASE p=$T/$CASE/patterns.json s=() i msg still
  mkdir -p "$r/conveyor/lib" "$r/docs" && git init -q -b main "$r" || fail "the fixture repository"
  for i in a b c; do printf 'one\ntwo\n' > "$r/conveyor/lib/$i.sh"; done
  printf 'import os\n\n' > "$r/conveyor/state.py"; echo page > "$r/docs/x.md"
  # The repository's own attributes mark its Python files binary: git then gives none of their lines unless asked for
  # text, and the os.fsync of state.py below would go unseen in every pass.
  echo '*.py -diff' > "$r/.gitattributes"
  ca_commit "$r" 0 'feat(engine): start'; s[1]=$(git -C "$r" rev-parse HEAD)
  echo fix >> "$r/conveyor/lib/a.sh"; ca_commit "$r" 1 'fix(engine): [P0] conveyor/lib/a.sh:2 The lock still drops a write.'
  s[2]=$(git -C "$r" rev-parse HEAD)
  # The F_FULLFSYNC line beside the raw os.fsync must not hide it: only a trap's own file scope drops its hits.
  printf '    os.fsync(fd)\n    p = os.path.realpath(os.path.abspath(p))\n    full = fcntl.F_FULLFSYNC  # F_FULLFSYNC\n' >> "$r/conveyor/state.py"
  ca_commit "$r" 2 'fix(engine): [P1] [E1] conveyor/state.py:3 The append is lost in a power cut.'; s[3]=$(git -C "$r" rev-parse HEAD)
  echo fix >> "$r/conveyor/lib/a.sh"; echo fix >> "$r/docs/x.md"
  msg=$(printf 'fix(engine): Review follow-ups of c1: 2 findings\n\nFollow-up to c1. The card landed without a fix for the findings below.\n\n## Findings\n\n'
    ca_finding 1 '[P2] conveyor/lib/a.sh:5 The retry skips a card.' 'conveyor/lib/a.sh:5'
    ca_finding 2 '[P3] docs/x.md:1 The page names the wrong setting.' 'docs/x.md:1'
    printf '## Done when\n- [P0] conveyor/lib/a.sh:1 stays fixed.\n\nFollow-up depth: 1\n\nConveyor card c4\n')
  ca_commit "$r" 3 "$msg"
  for i in 4 5 6; do
    echo "fix $i" >> "$r/conveyor/lib/b.sh"; still=''; [ "$i" != 4 ] || still='still '
    msg=$(printf 'fix(engine): [P2] conveyor/lib/b.sh:2 The retry %sloops.\n\n## Findings\n\n' "$still"
      ca_finding 1 "[P2] conveyor/lib/b.sh:2 The retry ${still}loops." 'conveyor/lib/b.sh:2'; printf 'Follow-up depth: 2\n')
    ca_commit "$r" "$i" "$msg"; s[$((i + 1))]=$(git -C "$r" rev-parse HEAD)
  done
  # A clean commit: the os.fsync of the project's own flush (pylib/tables.py), and traps named in comments only.
  echo clean > "$r/docs/y.md"; mkdir -p "$r/conveyor/pylib"
  printf '%s\n' 'import fcntl' 'import os' '' 'def flushed(fd):' '    # os.fsync(fd) alone leaves the data in the drive cache.' \
    '    # realpath is not used here.' '    full = getattr(fcntl, "F_FULLFSYNC", None)' '    if full is None:' \
    '        os.fsync(fd)' > "$r/conveyor/pylib/tables.py"
  ca_commit "$r" 30 'feat(docs): add a page'; s[8]=$(git -C "$r" rev-parse HEAD)
  echo fix >> "$r/conveyor/lib/c.sh"
  msg=$(printf 'fix(engine): Review follow-ups of c8: 5 findings\n\n## Findings\n\n'
    for i in 1 2 3 4 5; do ca_finding "$i" "[P3] conveyor/lib/c.sh:$i The check is weak." "conveyor/lib/c.sh:$i"; done
    printf 'Follow-up depth: 1\n')
  ca_commit "$r" 31 "$msg"
  # The side commit is no fix, so its realpath trap is outside the hotspots: only --diffs all reads it.
  git -C "$r" checkout -qb side && echo side > "$r/docs/z.md" && echo 'd=$(realpath "$1")' > "$r/docs/z.sh" \
    && ca_commit "$r" 32 'docs: side' \
    && git -C "$r" checkout -q main && GIT_COMMITTER_DATE='@1770163200 +0000' git -C "$r" merge -q --no-ff -m merge side \
    || fail "the fixture's merge"
  printf '[{"id": "abspath", "regex": "os\\\\.path\\\\.abspath", "reason": "abspath keeps the links in a path"}]\n' > "$p"
  printf 'one two three\nfour\n' > "$o/core.md"

  # Bugs caught: a single finding counted again from its own F1 section (b.sh's 3 counted 6), a quoted [P0] of a Kind
  # line or a Done when section counted as a finding, a merge counted as a commit of its own, a file of 5 findings in a
  # day or of 3 depth-2 commits not flagged and one of 2 findings flagged, the os.fsync and realpath lines of a P1 fix
  # not found in the hotspot pass (also when .gitattributes marks the file binary), and the core card rules not read
  # from CONVEYOR_CARD_RULES.
  CONVEYOR_CARD_RULES=$o/core.md ca_run "$r" "$o/all.json" --since all --patterns "$p"
  jq -e '.mode == "history" and .range == "all" and .scannedCommits == 11 and .nonMergeCommits == 10 and .bugCommits == 7
    and .unpackedFindings == 12 and .severityCounts == {"P0": 1, "P1": 1, "P2": 4, "P3": 6}
    and .depthCounts == {"0": 2, "1": 2, "2": 3} and .fixOnFixRate == 0.714
    and ([.cascades[] | .file] == ["conveyor/lib/c.sh", "conveyor/lib/b.sh"])
    and (.cascades[1] | .findings == 3 and .days == 2 and .stillRate == 0.33 and .diffChurn == 3)
    and ([.diffSignatures[] | {id, commits, p01Commits}] | sort_by(.id)) == [{"id": "abspath", "commits": 1, "p01Commits": 1},
      {"id": "raw-fsync", "commits": 1, "p01Commits": 1}, {"id": "raw-realpath", "commits": 1, "p01Commits": 1}]
    and (.hotspots[] | select(.file == "conveyor/state.py") | .bugCommits == 1 and .diffLines == 3)
    and .patternHits == [] and .defenses.cardCoreWords == 4 and .defenses.cardRulesWords == null' "$o/all.json" > /dev/null \
    || fail "commitaudit.py --since all: wrong history facts: $(jq -c 'del(.repo, .headSha)' "$o/all.json")"

  # Bugs caught: --diffs all reading only the hotspots' lines (the side commit's realpath missed), the os.fsync of
  # the project's own flush (pylib/tables.py) counted; --diffs none still reading diff lines, or losing the hotspots its --numstat pass gives.
  ca_run "$r" "$o/alldiffs.json" --since all --diffs all
  jq -e '([.diffSignatures[] | {id, commits}] | sort_by(.id)) == [{"id": "raw-fsync", "commits": 1}, {"id": "raw-realpath", "commits": 2}]' \
    "$o/alldiffs.json" > /dev/null || fail "commitaudit.py --diffs all: not every commit's lines read: $(jq -c .diffSignatures "$o/alldiffs.json")"
  ca_run "$r" "$o/nodiffs.json" --since all --diffs none
  jq -e '.diffSignatures == [] and .unpackedFindings == 12
    and ([.hotspots[] | select(.file == "conveyor/state.py") | .bugCommits] == [1])' "$o/nodiffs.json" > /dev/null \
    || fail "commitaudit.py --diffs none: diff lines read, or no hotspots: $(jq -c '{diffSignatures, hotspots}' "$o/nodiffs.json")"

  # Bug caught: --since <sha> scanning <sha> itself (b.sh's last finding, 6 findings) or the whole history; --shas (a pattern scan's PROOF list) not the 3 commits it read.
  ca_run "$r" "$o/since.json" --since "${s[7]}" --shas "$o/since.shas"
  jq -e --arg s "${s[7]}" '.range == "\($s)..\(.headSha)" and .scannedCommits == 4 and .nonMergeCommits == 3
    and .unpackedFindings == 5 and ([.cascades[] | .file] == ["conveyor/lib/c.sh"])' "$o/since.json" > /dev/null && [ "$(cat "$o/since.shas")" = "$(git -C "$r" rev-list --no-merges "${s[7]}..HEAD")" ] \
    || fail "commitaudit.py --since ${s[7]}: not only the commits after it, or --shas not them: $(jq -c 'del(.repo, .headSha, .defenses)' "$o/since.json") $(cat "$o/since.shas")"

  # Bug caught: --area counting a commit that does not touch the area (the state.py fix and its os.fsync signature).
  ca_run "$r" "$o/area.json" --since all --area conveyor/lib
  jq -e '.nonMergeCommits == 7 and .unpackedFindings == 11 and .diffSignatures == []
    and ([.hotspots[] | .file] | all(startswith("conveyor/lib/")))' "$o/area.json" > /dev/null \
    || fail "commitaudit.py --area conveyor/lib: a commit outside the area counted: $(jq -c 'del(.repo, .headSha, .defenses)' "$o/area.json")"

  # Bugs caught: a diff's trap not at its line in <head> (state.py marked binary) or hidden by the F_FULLFSYNC line beside
  # it, the saved pattern not read, and a clean diff's hit: the os.fsync of the project's own flush, or a comment's trap.
  ca_run "$r" "$o/diff.json" --diff "${s[2]}..${s[3]}" --patterns "$p"
  jq -e '.mode == "diff" and ([.patternHits[] | [.patternId, .file, .line]] == [["raw-fsync", "conveyor/state.py", 3],
    ["raw-realpath", "conveyor/state.py", 4], ["abspath", "conveyor/state.py", 4]])' "$o/diff.json" > /dev/null \
    || fail "commitaudit.py --diff ${s[2]}..${s[3]}: wrong pattern hits: $(jq -c .patternHits "$o/diff.json")"
  ca_run "$r" "$o/clean.json" --diff "${s[7]}..${s[8]}" --patterns "$p"
  jq -e '.mode == "diff" and .patternHits == [] and .nonMergeCommits == 1' "$o/clean.json" > /dev/null \
    || fail "commitaudit.py --diff ${s[7]}..${s[8]}: a clean diff has pattern hits: $(jq -c .patternHits "$o/clean.json")"

  # Bug caught: a patterns file with a key the reader does not know read as if it had none (a scope it ignores).
  printf '[{"id": "x", "regex": "a", "reason": "r", "glob": "*.sh"}]\n' > "$o/bad.json"
  ! python3 -I -S "$SRC/tools/commitaudit.py" --repo "$r" --out "$o/bad.out" --diff "${s[2]}..${s[3]}" --patterns "$o/bad.json" \
    > "$o/bad.err" 2>&1 && grep -qF "bad.json entry 1: unknown key 'glob'" "$o/bad.err" && [ ! -e "$o/bad.out" ] \
    || fail "commitaudit.py --patterns $o/bad.json: an unknown key not refused with its entry, or a dossier written: $(cat "$o/bad.err")"
}

# Bug caught: a dossier over MAXBYTES (128 KiB) that a model prompt cannot hold: 200 findings and 2000 trap lines in
# long paths, of a root commit (--diff <sha> with no parent), give some 600 KB of pattern hits before the cut.
t_commitauditcap() {
  local r=$T/$CASE/repo d i msg
  d=src/$(printf 'a-long-folder-name-of-the-fixture-%s/' 1 2 3 4)
  mkdir -p "$r/$d" && git init -q -b main "$r" || fail "the fixture repository"
  for i in $(seq -w 1 200); do printf '    os.fsync(fd)\n%.0s' 1 2 3 4 5 6 7 8 9 10 > "$r/$d/file-$i.py"; done
  msg=$(printf 'fix(engine): Review follow-ups of c1: 200 findings\n\n## Findings\n\n'
    for i in $(seq -w 1 200); do ca_finding "$i" "[P1] $d/file-$i.py:1 The write is lost." "$d/file-$i.py:1"; done)
  ca_commit "$r" 0 "$msg"
  ca_run "$r" "$T/$CASE/cap.json" --diff "$(git -C "$r" rev-parse HEAD)"
  [ "$(wc -c < "$T/$CASE/cap.json")" -le 131072 ] && jq -e '.unpackedFindings == 200 and .severityCounts.P1 == 200
    and (.patternHits | length > 0 and length < 2000) and .hotspots != []' "$T/$CASE/cap.json" > /dev/null \
    || fail "commitaudit.py --diff <root>: over 131072 bytes or cut to nothing: $(wc -c < "$T/$CASE/cap.json") bytes, $(jq -c '{unpackedFindings, hits: (.patternHits | length), hotspots: (.hotspots | length)}' "$T/$CASE/cap.json")"
}

# Bug caught: the raw-fsync trap skipped all of pylib/tables.py, so a raw os.fsync in place of flushed() in ondisk(), or
# a flushed() with no F_FULLFSYNC guard round its os.fsync, scanned clean. Only the guarded fallback may stay unreported.
# Bug caught too: the file read by splitlines(), which also cuts at U+2028: the 6 in flushed()'s docstring put the
# fallback's lines at the line number of the raw os.fsync in ondisk() (14), which then scanned clean.
t_commitauditfsync() {
  local r=$T/$CASE/repo o=$T/$CASE f=conveyor/pylib/tables.py s=() top guard ls=$'\xe2\x80\xa8 '
  mkdir -p "$r/conveyor/pylib" && git init -q -b main "$r" || fail "the fixture repository"
  top=('import fcntl' 'import os' '' 'def flushed(fd):' "    \"\"\"Flush fd.$ls$ls$ls$ls$ls$ls\"\"\"")
  guard=('    full = getattr(fcntl, "F_FULLFSYNC", None)' '    if full is None:' '        os.fsync(fd)' '    else:'
    '        fcntl.fcntl(fd, full)')
  printf '%s\n' "${top[@]}" "${guard[@]}" '' 'def ondisk(f):' '    f.flush()' '    flushed(f.fileno())' > "$r/$f"
  ca_commit "$r" 0 'feat(engine): flush the records'; s[0]=$(git -C "$r" rev-parse HEAD)
  printf '%s\n' "${top[@]}" "${guard[@]}" '' 'def ondisk(f):' '    f.flush()' '    os.fsync(f.fileno())' > "$r/$f"
  ca_commit "$r" 1 'fix(engine): [P1] conveyor/pylib/tables.py:14 The flush is slow.'; s[1]=$(git -C "$r" rev-parse HEAD)
  printf '%s\n' "${top[@]}" '    os.fsync(fd)' '' 'def ondisk(f):' '    f.flush()' '    os.fsync(f.fileno())' > "$r/$f"
  ca_commit "$r" 2 'fix(engine): [P1] conveyor/pylib/tables.py:6 The flush is slow.'; s[2]=$(git -C "$r" rev-parse HEAD)
  ca_run "$r" "$o/root.json" --diff "${s[0]}"
  jq -e '.patternHits == []' "$o/root.json" > /dev/null \
    || fail "commitaudit.py --diff ${s[0]}: the guarded os.fsync fallback of flushed() reported: $(jq -c .patternHits "$o/root.json")"
  ca_run "$r" "$o/ondisk.json" --diff "${s[1]}"
  jq -e --arg f "$f" '[.patternHits[] | [.patternId, .file, .line]] == [["raw-fsync", $f, 14]]' "$o/ondisk.json" > /dev/null \
    || fail "commitaudit.py --diff ${s[1]}: the raw os.fsync in ondisk() not reported: $(jq -c .patternHits "$o/ondisk.json")"
  ca_run "$r" "$o/bare.json" --diff "${s[2]}"
  jq -e --arg f "$f" '[.patternHits[] | [.patternId, .file, .line]] == [["raw-fsync", $f, 6]]' "$o/bare.json" > /dev/null \
    || fail "commitaudit.py --diff ${s[2]}: the unguarded os.fsync of flushed() not reported: $(jq -c .patternHits "$o/bare.json")"
  ca_run "$r" "$o/all.json" --since all --diffs all
  jq -e --arg a "${s[2]}" --arg b "${s[1]}" '[.diffSignatures[] | select(.id == "raw-fsync") | [.commits, .sampleShas]]
    == [[2, [$a, $b]]]' "$o/all.json" > /dev/null \
    || fail "commitaudit.py --since all --diffs all: raw-fsync not counted in exactly ${s[1]} and ${s[2]}: $(jq -c .diffSignatures "$o/all.json")"
}

# ca_heal <file> <id> <time> <effect> <finding> [<json of more keys>]: one entry of a self-heals list, as healsadd()
# (lib/followups.sh) writes it.
ca_heal() {
  jq -cn --arg id "$2" --arg t "$3" --arg e "$4" --arg f "$5" --argjson x "${6:-{\}}" \
    '{id: $id, time: $t, card: "c1", issue: 1, repo: "main", area: "engine", finding: $f, why: "", effect: $e, from: "review"} + $x' >> "$1" \
    || fail "the fixture entry $2 of $1"
}

# Bugs caught: --state not read, or each part of selfHeals wrong: a batched entry or docs entry counted as open; a
# non-object line stopping the read; a P1 harm entry not offered to move up, or an entry on a file 2 harm drops name
# (conveyor/lib/c.sh) not offered; a stale entry missed (a file gone from HEAD, a quoted line gone from its file), or a
# duplicate file:line that keeps the older entry; a hotspot without the bug commit that changed it; a cluster not by
# family, or its sample ids not newest first. Also: a missing list read as an error, not as empty; --source commits writing selfHeals; --source both
# with no --state, or no --since or --diff with --source both, taken.
t_commitauditheals() {
  local r=$T/$CASE/repo o=$T/$CASE st=$T/$CASE/state l=conveyor/lib
  mkdir -p "$r/$l" "$st" "$o/none" && git init -q -b main "$r" || fail "the fixture repository"
  printf 'keep me\nx=1\n' > "$r/$l/a.sh"; printf 'new line\n' > "$r/$l/b.sh"; printf 'c\n' > "$r/$l/c.sh"
  ca_commit "$r" 0 'feat(engine): add the libs'
  echo 'y=2' >> "$r/$l/a.sh"; ca_commit "$r" 1 "fix(engine): [P2] $l/a.sh:3 The value is lost."
  ca_heal "$st/selfheals.jsonl" h000000000001 2026-01-01T00:00:01Z harm "[P1] $l/a.sh:2 The lock is still racy. At $l/a.sh:2: \`x=1\`"
  ca_heal "$st/selfheals.jsonl" h000000000002 2026-01-02T00:00:01Z self-heals "[P3] $l/a.sh:2 The comment names the wrong file."
  echo '"not an entry"' >> "$st/selfheals.jsonl"
  ca_heal "$st/selfheals.jsonl" h000000000003 2026-01-03T00:00:01Z self-heals "[P2] $l/gone.sh:4 The temp file leaks."
  ca_heal "$st/selfheals.jsonl" h000000000004 2026-01-04T00:00:01Z cleanup "[P2] $l/b.sh:1 The check is weak. At $l/b.sh:1: \`old line\`"
  ca_heal "$st/selfheals.jsonl" h000000000005 2026-01-05T00:00:01Z harm "[P0] $l/b.sh:1 The batch holds it." '{"batched": 7}'
  ca_heal "$st/selfheals.jsonl" h000000000006 2026-01-06T00:00:01Z self-heals "[P3] $l/c.sh:1 The check is weak."
  ca_heal "$st/healsdropped.jsonl" h0000000000a1 2025-12-01T00:00:01Z harm "[P1] $l/c.sh:1 The lock races." '{"dropped": {"why": "harm"}}'
  ca_heal "$st/healsdropped.jsonl" h0000000000a2 2025-12-02T00:00:01Z harm "[P2] $l/c.sh:1 The lock races again." '{"dropped": {"why": "harm"}}'
  ca_heal "$st/healsdropped.jsonl" h0000000000a3 2025-12-03T00:00:01Z self-heals "[P3] $l/a.sh:1 A typo." '{"dropped": {"why": "fixed"}}'
  ca_heal "$st/docsdrift.jsonl" d000000000001 2026-01-01T00:00:01Z 'docs drift' "[P3] docs/x.md:1 The page is stale."
  ca_heal "$st/docsdrift.jsonl" d000000000002 2026-01-02T00:00:01Z 'docs drift' "[P3] docs/x.md:2 The page is stale." '{"batched": 8}'
  ca_run "$r" "$o/heals.json" --state "$st" --source selfheals
  jq -e --arg l "$l" '.range == "all" and (.selfHeals | .openCount == 5 and .droppedCount == 3 and .docsCount == 1
    and .byEffect == {"cleanup": 1, "harm": 1, "self-heals": 3} and .bySeverity == {"P1": 1, "P2": 2, "P3": 2}
    and .byArea == {"engine": 5} and .droppedByWhy == {"fixed": 1, "harm": 2} and .openHarmCount == 1 and .stillRate == 0.2
    and (.byHealKind | add) == 5
    and ([.promoteHarm[] | [.id, .reason]] == [["h000000000001", "open P1 harm"], ["h000000000006", "\($l)/c.sh moved up to harm 2 times"]])
    and ([.dropStale[] | [.id, .kind, .keptId]] == [["h000000000003", "missing-file", null], ["h000000000004", "line-gone", null],
      ["h000000000001", "duplicate", "h000000000002"]])
    and .escalationRadar == {"count": 2, "areas": [{"area": "engine", "count": 2}], "files": [{"file": "\($l)/c.sh", "count": 2}],
      "families": [{"family": "race", "count": 2}]}
    and .hotspots[0] == {"file": "\($l)/a.sh", "openHeals": 2, "p01Heals": 1, "bugCommits": 1} and (.hotspots | length) == 4
    and .clusters[0] == {"id": "other", "count": 2, "areaCount": 1, "sampleIds": ["h000000000006", "h000000000004"]}
    and ([.clusters[] | [.id, .count]] | sort) == [["other", 2], ["race", 1], ["test-leak", 1], ["wording", 1]])' "$o/heals.json" > /dev/null \
    || fail "commitaudit.py --state $st --source selfheals: wrong selfHeals: $(jq -c .selfHeals "$o/heals.json")"
  ca_run "$r" "$o/none.json" --since all --state "$o/none"
  jq -e '.selfHeals | .openCount == 0 and .droppedCount == 0 and .docsCount == 0 and .byEffect == {} and .stillRate == 0
    and .hotspots == [] and .promoteHarm == [] and .dropStale == [] and .clusters == [] and .escalationRadar.count == 0' "$o/none.json" > /dev/null \
    || fail "commitaudit.py --state $o/none (no list files): no empty selfHeals: $(jq -c .selfHeals "$o/none.json")"
  ca_run "$r" "$o/commits.json" --since all --state "$st" --source commits
  jq -e 'has("selfHeals") | not' "$o/commits.json" > /dev/null || fail "commitaudit.py --source commits: selfHeals written"
  python3 -I -S "$SRC/tools/commitaudit.py" --repo "$r" --since all --source both --out "$o/bad.json" > "$o/bad.err" 2>&1
  [ $? = 2 ] && grep -qF -- '--source both needs --state' "$o/bad.err" && [ ! -e "$o/bad.json" ] \
    || fail "commitaudit.py --since all --source both (no --state): not refused with exit 2: $(cat "$o/bad.err")"
  python3 -I -S "$SRC/tools/commitaudit.py" --repo "$r" --state "$st" --out "$o/bad.json" > "$o/bad.err" 2>&1
  [ $? = 2 ] && [ ! -e "$o/bad.json" ] \
    || fail "commitaudit.py --state $st (source both, no --since or --diff): not refused with exit 2: $(cat "$o/bad.err")"
}

# Bug caught: a selfHeals part that fit() does not cut, so a dossier goes over MAXBYTES (128 KiB): 60 open P1 harm
# entries on files of 2000-character paths gone from HEAD give some 200 KB of hotspots, promoteHarm and dropStale.
t_commitaudithealscap() {
  local r=$T/$CASE/repo st=$T/$CASE/state d i
  mkdir -p "$r" "$st" && git init -q -b main "$r" || fail "the fixture repository"
  echo a > "$r/a.txt"; ca_commit "$r" 0 'feat(engine): add a file'
  d=src/$(printf 'x%.0s' $(seq 1 2000))
  for i in $(seq 10 69); do ca_heal "$st/selfheals.jsonl" "h0000000000$i" 2026-01-01T00:00:01Z harm "[P1] $d/f$i.sh:1 The write is lost."; done
  ca_run "$r" "$T/$CASE/cap.json" --since all --state "$st"
  [ "$(wc -c < "$T/$CASE/cap.json")" -le 131072 ] && jq -e '.selfHeals | .openCount == 60
    and (.promoteHarm | length > 0) and (.dropStale | length > 0)' "$T/$CASE/cap.json" > /dev/null \
    || fail "commitaudit.py --state $st: over 131072 bytes or cut to nothing: $(wc -c < "$T/$CASE/cap.json") bytes, $(jq -c '.selfHeals | {openCount, p: (.promoteHarm | length), s: (.dropStale | length), h: (.hotspots | length)}' "$T/$CASE/cap.json")"
}
