#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

# Helper: run Python assertions directly against perfaudit_scan.scan() in one process per case.
perf_py() {
  PERFAUDIT_TOOLS="$SRC/tools" python3 "$SRC/tests/helpers/perfaudit_check.py" "$@"
}

# Bug it catches: quadratic-lookup missing linear scans/growing-prefix rescans (one-line loops, comprehensions and some/find callbacks too), hiding them behind another file's or function's
# Set of the same name, taking modes.js for the folder import './modes/', or flagging Set/Map/enums/paginated slices/strings/chained calls/loop item self-searches.
t_perfquadratic() { perf_py quadratic || fail "quadratic-lookup checks failed"; }

# Bug it catches: growing-copy missing repeated copy/spread/rebuild in loops or flagging in-place append/push/fixed-base/non-loop copies.
t_perfgrowingcopy() { perf_py growingcopy || fail "growing-copy checks failed"; }

# Bug it catches: db-n-plus-one missing loop DB queries (a closed transaction above the loop too) or flagging open transactions, double-emitting nested loops, executemany/batch, dirty worklists, or await-in-loop.
t_perfdbnplusone() { perf_py dbnplusone || fail "db-n-plus-one checks failed"; }

# Bug it catches: repeated-full-read missing invariant-source/refresh reads (an offset or mtime that no test uses, or a saved mtime that the loop never updates, too) or flagging per-item reads or reads that a seek, an mtime test or a lazy load guards.
t_perfrepeatedread() { perf_py repeatedread || fail "repeated-full-read checks failed"; }

# Bug it catches: late-limit missing full materialization with bounded escape (a cap held in a constant of any name too) or flagging generators, LIMIT, bare SELECT *, or a stored array that each write already cuts to the same limit.
t_perflatelimit() { perf_py latelimit || fail "late-limit checks failed"; }

# Bug it catches: process-fanout missing per-item spawns or flagging Go/Rust commands that never start, commands after a one-line loop, regex exec(), builtins, small lists, early-return probes, backoff loops, or user commands.
t_perfprocessfanout() { perf_py fanout || fail "process-fanout checks failed"; }

# Bug it catches: eager-startup missing single-branch startup loads or flagging multi-branch, unconditional, or deferred loads.
t_perfeagerstartup() { perf_py eager || fail "eager-startup checks failed"; }

# Bug it catches: scanner reading working-tree/untracked/excluded paths, reading doc and test blobs, running detectors outside --area, taking an unimported name as a bound, dropping whole-tree bounds under --area, or doing host reads/external spawns during scan().
t_perfpinned() {
  perf_py runtime_audit || fail "perfaudit_scan.py violated pure-stdlib / zero-binary / zero-read invariants"
  local repo=$T/$CASE/repo sha out1 out2 area_out bad_py
  mkdir -p "$repo/app" "$repo/shared" "$repo/node_modules/pkg" "$repo/vendor/lib" "$repo/docs" "$repo/tests" "$repo/fixtures"
  git -C "$repo" init -q && git -C "$repo" config user.email test@example.com && git -C "$repo" config user.name Test
  bad_py=$'def f(items):\n    seen = []\n    for x in items:\n        if x in seen:\n            continue\n        seen.append(x)\n    return seen\n'
  printf "SHARED_MODES = ('fast', 'slow', 'safe')\n" > "$repo/shared/enums.py"
  # Flagged when the scan does not know that SHARED_MODES, outside --area app, is a small fixed enum.
  printf 'from shared.enums import SHARED_MODES\ndef check_modes(items):\n    for x in items:\n        if any(m == x for m in SHARED_MODES):\n            pass\n' > "$repo/app/clean.py"
  # The same loop with no import: the enum of an unrelated file is no bound.
  sed 1d "$repo/app/clean.py" > "$repo/app/unlinked.py"
  printf '%s' "$bad_py" > "$repo/app/bad.py"
  printf 'export function f(a, b) { return a.map(x => b.includes(x)); }\n' > "$repo/node_modules/pkg/bad.js"
  printf 'function f(a,b){return a.map(x=>b.includes(x));}\n' > "$repo/app/bad.min.js"
  echo '{}' > "$repo/package-lock.json"
  # Each a blob of its own: the check of the blobs the scan reads tells files apart by their content.
  printf '%s# vendor\n' "$bad_py" > "$repo/vendor/lib/bad.py"
  printf '%s# area\n' "$bad_py" > "$repo/shared/bad.py"
  printf '%s# docs\n' "$bad_py" > "$repo/docs/bad.py"
  printf '%s# tests\n' "$bad_py" > "$repo/tests/test_bad.py"
  printf '%s# fixtures\n' "$bad_py" > "$repo/fixtures/bad.py"
  printf '\x00\x01\x02\x03' > "$repo/app/blob.bin"
  git -C "$repo" add -A && git -C "$repo" commit -qm 'pinned commit' || fail "commit failed"
  sha=$(git -C "$repo" rev-parse HEAD)
  # Mutate working tree and add untracked file after scanSha.
  echo 'def extra(items): return [x for x in items]' > "$repo/app/bad.py"
  printf '%s' "$bad_py" > "$repo/app/untracked.py"
  out1=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo) || fail "cli scan failed"
  out2=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo) || fail "cli rescan failed"
  [ "$out1" = "$out2" ] || fail "scanner output was not deterministic"
  jq -e '
    ([.candidates[].path] == ["app/bad.py", "app/unlinked.py", "shared/bad.py"]) and
    .candidates[0].detector == "quadratic-lookup" and
    (.candidates[0].pairIds[0] | test("^quadratic-lookup:[0-9a-f]{16}$")) and
    .candidates[0].resource == "CPU" and .candidates[0].condition == "Repeated work" and
    .candidates[0].fix == "INDEX" and .candidates[0].site.path == "app/bad.py" and
    (.skipped.vendored >= 3) and (.skipped.generated >= 1) and
    (.skipped.fixtures >= 1) and (.skipped.binary >= 1)
  ' <<<"$out1" >/dev/null || fail "unexpected pinned scan output: $out1"
  area_out=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo --area app) || fail "area scan failed"
  jq -e '([.candidates[].path] == ["app/bad.py", "app/unlinked.py"]) and (.wholeTreeEnums >= 1)' <<<"$area_out" >/dev/null \
    || fail "--area lost whole-tree facts or included wrong paths: $area_out"
  perf_py pinned "$repo" "$sha" || fail "the scan read a doc or test blob, or ran a detector outside --area"
}

# Run one mode of the judge and verify checks in a new folder of the case.
perf_gate() {
  mkdir -p "$T/$CASE/gate" || fail "the case's folder could not be made"
  PERFAUDIT_TOOLS="$SRC/tools" python3 "$SRC/tests/helpers/perfaudit_gate_check.py" "$1" "$T/$CASE/gate"
}

# Bug it catches: the judge gate keeping a finding with a wrong field, a changed quote or no context, a SKIP with no allowlisted code, or a card with no operation count or equivalence check.
t_perfjudge() { perf_gate judge || fail "perf-audit judge gate checks failed"; }

# Bug it catches: verify_finding() clearing a site that is left, moved, renamed or unreadable at HEAD, or mixing up two sites of one symbol after one of them is fixed.
t_perfverify() { perf_gate verify || fail "perf-audit verify_finding() checks failed"; }

perf_block() { # <pair id> <resource> <kind> <condition> <fix> <site line> <context line> <operation count>
  local site ctx
  site=$(sed -n "$6p" "$R/app/store.py") ctx=$(sed -n "$7p" "$R/app/store.py")
  cat <<EOF
FINDING: $1
RESOURCE: $2
KIND: $3
CONDITION: $4
FIX: $5
AMPLIFIER: the number of ids
COMPLEXITY: O(n) -> O(1)
INVARIANT: the rows keep their order
SITE: app/store.py:$6-$6 | load
SITE QUOTE:
$site
END QUOTE
CONTEXT: app/store.py:$7-$7 | load
CONTEXT QUOTE:
$ctx
END QUOTE
END FINDING
CARD: Fix the $3 in load
FOR: $1
## Cause
The cost grows with the ids.
## Design
Do the work once.
## Done when
- Operation count: $8
- Same result: a test compares all results and side effects of \`load\`, with their types, order and errors, before and after the fix
END CARD
EOF
}

perf_count() { # <operation> <site line> <limit>
  printf 'a test counts the %s by the code that does the work of `app/store.py:%s`: at most %s for 100 items with the fix, and more than %s without the fix' "$1" "$2" "$3" "$3"
}

# Bug it catches: perf-audit missing from the dispatch of testaction, ca_spec or the command table, findings kept outside perf/findings.json, a card that measures time
# reaching the store, the skeptic not told the cost claim, a broken dismiss, restore, file or verify, or a rescan that pays a model again for handled pairs.
t_perflifecycle() {
  tasetup
  seedclis
  mkdir -p "$R/app"
  cat > "$R/app/store.py" <<'EOF'
def load(cur, ids):
    out = []
    for i in ids:
        out.append(cur.execute('SELECT v FROM t WHERE k = ?', (i,)))
    seen = []
    for i in ids:
        if i in seen:
            continue
        seen.append(i)
    return out, seen
EOF
  git -C "$R" add app && git -C "$R" commit -qm 'seed performance fixture' || fail "seed performance"
  local ta=$ST/testactions store=$ST/testactions/perf/findings.json facts db_id look_id id out card sha prompt body
  facts=$(python3 "$SRC/tools/perfaudit.py" --repo "$R" --project "$(basename "$R")") || fail "performance pre-scan"
  db_id=$(jq -er '.candidates[] | select(.detector=="db-n-plus-one").id' <<<"$facts") || fail "no db-n-plus-one: $facts"
  look_id=$(jq -er '.candidates[] | select(.detector=="quadratic-lookup").id' <<<"$facts") || fail "no quadratic-lookup: $facts"
  : > "$STUB/ta-go"
  {
    perf_block "$db_id" "Disk I/O" "Query loop" "Repeated work" BATCH 4 3 "$(perf_count "database calls" 4 1)"
    perf_block "$look_id" CPU Lookup "Repeated work" INDEX 7 6 "elapsed ms <= 5 for 100 ids"
  } > "$STUB/ta-last"
  id=$(loop testaction perf-audit --model claude:m:low --skeptic off) || fail "start perf audit"
  # wait_until: the background runner publishes findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  [[ $prompt == *"$db_id"* && $prompt == *INVARIANT:* && $prompt == *INSUFFICIENT_PROOF* && $prompt == *"$(perf_count "database calls" 4 '<limit>' | sed 's/100/<size>/')"* ]] \
    || fail "judge prompt missing the dossier or the contract: $prompt"
  jq -e --arg p "$look_id" 'any(.skipped[]; .about == $p and (.why | contains("a test counts the linear lookup steps"))) and any(.unjudged[]; .pairId == $p) and .watermarkHeld' "$ta/$id.json" >/dev/null \
    || fail "a card that measures time was not rejected: $(cat "$ta/$id.json")"
  jq -e --arg p "$db_id" '(.findings | length == 1) and (.findings[0] | .pairId == $p and .status == "Open" and .resource == "Disk I/O"
    and .site.path == "app/store.py" and .context.startLine == 3 and .invariant == "the rows keep their order")' "$store" >/dev/null \
    || fail "wrong finding in perf/findings.json: $(cat "$store")"

  # A second run judges the pair that is left and gives its finding to the skeptic. The store keeps the first one.
  perf_block "$look_id" CPU Lookup "Repeated work" INDEX 7 6 "$(perf_count "linear lookup steps" 7 10)" > "$STUB/ta-last"
  # Bug: the Skeptic gave the judge's reply, with no verdict in it, so the case passed when Conveyor dropped every verdict.
  printf 'CONFIRM: %s | The list grows with the ids\n' "$look_id" > "$STUB/ta-skeptic"
  id=$(loop testaction perf-audit --model claude:m:low --skeptic claude:sk:low) || fail "start the second audit"
  # wait_until: the background runner ends after the judge and the skeptic.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "second run not done"
  out=$(cat $(grep -l 'You are the Skeptic' "$STUB"/ta-prompt.*)) || fail "the skeptic was not asked"
  [[ $out == *"COMPLEXITY: O(n) -> O(1)"* && $out == *"INVARIANT: the rows keep their order"* ]] || fail "the skeptic was not told the cost claim: $out"
  jq -e '.findings | length == 2' "$store" >/dev/null || fail "the second finding was not kept: $(cat "$store")"
  jq -e --arg p "$look_id" 'any(.findings[]; .pairId == $p and .corroboration.verdict == "confirmed" and .corroboration.by == "claude:sk:low")' "$store" >/dev/null \
    || fail "the verdict of the skeptic was lost: $(cat "$store")"

  loop perf-audit dismiss "$look_id" --why "Small input" || fail "dismiss"
  jq -e --arg p "$look_id" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$store" >/dev/null || fail "dismissal lost"
  loop perf-audit restore "$look_id" || fail "restore"
  jq -e --arg p "$look_id" 'any(.findings[]; .pairId == $p and .status == "Open")' "$store" >/dev/null || fail "restore lost"
  # Bug: the shell kept its own list of detectors and refused, as a wrong command, an ID of a detector not in it.
  ! out=$(loop perf-audit dismiss new-detector:0123456789abcdef --why x 2>&1) && [[ $out == *"there is no Performance finding new-detector:"* ]] || fail "dismiss of an ID not in the store: $out"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  # Bug: an edit replaced the proof bullets that the judge gate had checked.
  ! out=$(loop perf-audit file "$id" --edit 1 'Use a set' $'## Done when\n- The lookup is faster' 2>&1) \
    && [[ $out == *"the edit of card 1"*"Operation count"*"nothing filed"* ]] || fail "filed an edit with no proof: $out"
  # Bug: the filing check did not know the finding, so it took a limit, or a kind of work, that the loop meets with no fix.
  body=$(jq -r '.cards[0].body' "$ta/$id.json") || fail "the card has no body"
  ! out=$(loop perf-audit file "$id" --edit 1 'Use a set' "${body//10 /100 }" 2>&1) \
    && [[ $out == *"the edit of card 1"*"at most half the size"*"nothing filed"* ]] || fail "filed an edit with a limit the loop meets: $out"
  ! out=$(loop perf-audit file "$id" --edit 1 'Use a set' "${body/linear lookup steps/writes}" 2>&1) \
    && [[ $out == *"the edit of card 1"*"linear lookup steps"*"nothing filed"* ]] || fail "filed an edit that counts other work: $out"
  # Bug: an edit could replace the bullets with a rate for each hour and equal row counts.
  ! out=$(loop perf-audit file "$id" --edit 1 'Use a set' $'## Done when\n- Operation count: queries per hour <= 5 for 100 ids\n- Same result: a test asserts that the old and new row counts are equal' 2>&1) \
    && [[ $out == *"the edit of card 1"*"Operation count"*"nothing filed"* ]] || fail "filed an edit with a rate: $out"
  jq -e 'all(.findings[]; .status == "Open")' "$store" >/dev/null || fail "the refused edit was filed: $(cat "$store")"
  out=$(loop perf-audit file "$id" --edit 1 'Use a set' "${body//10 /9 }" 2>&1) || fail "file: $out"
  card=$(jq -er --arg p "$look_id" '.findings[] | select(.pairId == $p).filedIssue' "$store") || fail "missing filed ref: $(cat "$store")"
  loop perf-audit dismiss "$db_id" --why "Handled elsewhere" || fail "dismiss the first finding"

  local asks; asks=$(wc -l < "$STUB/ta-args")
  id=$(loop testaction perf-audit --model claude:m:low) || fail "rescan"
  # wait_until: the completed rescan proves handled pairs cost no model call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = "$asks" ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"

  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  # Bug: a wrong pair ID moved the filed finding to Landed before the command refused it.
  cp "$store" "$T/$CASE/store.before" || fail "copy the store"
  ! out=$(loop perf-audit verify typo 2>&1) && [[ $out == *"no Performance finding typo; nothing verified"* ]] || fail "verify typo: $out"
  cmp -s "$store" "$T/$CASE/store.before" || fail "the refused verify typo changed the store: $(cat "$store")"
  loop perf-audit verify "$look_id" || fail "verify unchanged"
  jq -e --arg p "$look_id" 'any(.findings[]; .pairId == $p and .status == "Still present")' "$store" >/dev/null || fail "cleared a live finding: $(cat "$store")"
  sed 's/seen = \[\]/seen = set()/; s/seen.append/seen.add/' "$R/app/store.py" > "$T/$CASE/store.py" && cp "$T/$CASE/store.py" "$R/app/store.py" \
    && git -C "$R" commit -qam 'look up in a set' || fail "commit the fix"
  loop perf-audit verify || fail "verify the fix"
  jq -e --arg p "$look_id" 'any(.findings[]; .pairId == $p and .status == "Verified")' "$store" >/dev/null || fail "wrong verification: $(cat "$store")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for perfaudit.py, dropping the scanner from releases; or help without the command.
t_perfclosure() {
  local reach unreached tool out
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in perfaudit perfaudit_proof perfaudit_scan perfaudit_brace perfaudit_rules perfaudit_shell; do
    grep -qxF "conveyor/tools/$tool.py" <<<"$reach" || fail "closure.sh omitted $tool.py"
    ! grep -qxF "conveyor/tools/$tool.py" <<<"$unreached" || fail "closure.sh --unreached listed $tool.py"
  done
  out=$(bash "$SRC/conveyor.sh" help perf-audit) && [[ $out == *"perf-audit verify [<pair id>]"* ]] || fail "help perf-audit: $out"
  out=$(bash "$SRC/conveyor.sh" help testaction) && [[ $out == *"testaction perf-audit stop <id>"* ]] || fail "help testaction: $out"
}
