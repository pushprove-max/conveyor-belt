#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

deadcode_seed() {
  tasetup
  seedclis
  mkdir -p "$R/src" "$R/tests"
  cat > "$R/src/mod.py" <<'EOF'
def live_fn():
    return 1

def test_only_fn():
    return 2

def unref_fn():
    return 3

def skip_fn():
    return 4
EOF
  cat > "$R/src/orphan.py" <<'EOF'
def lonely_fn():
    return 5
EOF
  cat > "$R/src/app.py" <<'EOF'
from src.mod import live_fn

if __name__ == "__main__":
    live_fn()
EOF
  cat > "$R/tests/test_mod.py" <<'EOF'
from src.mod import test_only_fn

def test_helper():
    assert test_only_fn() == 2
EOF
  git -C "$R" add src tests && git -C "$R" commit -qm 'seed deadcode fixture' || fail "seed deadcode"
}

# A changed judge must receive only the selected pairs and keep the other outstanding rows.
t_deadcodepartialretry() {
  deadcode_seed
  agystub
  seedclis
  local ta=$ST/testactions store=$ST/testactions/deadcode/findings.json i ids held first id spec
  local model=antigravity:gemini-helium-medium:medium selected=() remaining=()
  for ((i=0; i<117; i++)); do
    printf '\ndef unused_%d():\n    return %d\n' "$i" "$i"
  done >> "$R/src/mod.py"
  git -C "$R" commit -qam 'seed unresolved symbols' || fail "seed symbols"
  ids=$(python3 "$SRC/tools/deadcodeaudit.py" --repo "$R" --project "$(basename "$R")" --area src/mod.py --batches-dir "$STUB/batches" |
    jq -ce '.requiredGroups | add | select(length==120)') || fail "expected 120 symbol pairs"
  held=$(jq -r '.[0]' <<<"$ids")
  mkdir -p "$ta/deadcode"
  jq -cn --arg p "$held" '{findings:[{pairId:$p,status:"Dismissed"}]}' > "$store"
  jq -r '.[1:115][] | "SKIP: \(.) | Used dynamically"' <<<"$ids" > "$STUB/ta-last"
  : > "$STUB/ta-go"
  first=$(loop testaction deadcode-audit --area src/mod.py --model claude:m:low) || fail "start partial audit"
  # wait_until: only the background runner can publish the pinned checkpoint and actual judge prompts.
  wait_until "[ \"\$(tarec $first .state)\" = failed ]" "tarec $first .reason" || fail "partial audit did not end"
  jq -e '.coverage.reviewedPairs==114 and .coverage.remainingPairs==5 and (.unjudged|length)==5' "$ta/$first.json" >/dev/null ||
    fail "unexpected initial coverage: $(tarec "$first" '.coverage,.reason')"
  mapfile -t selected < <(jq -r '.unjudged[:2][].pairId' "$ta/$first.json")
  mapfile -t remaining < <(jq -r '.unjudged[2:][].pairId' "$ta/$first.json")
  # A checkpoint from before tried must neither block a retry nor lose a known refusal.
  jq --arg p "${remaining[0]}" '.continuations[].result.unjudged[] |=
    (del(.tried) | if .pairId == $p then .cause="refused" | .refusedBy="claude:m:low" else .refusedBy=null end)' \
    "$store" > "$STUB/legacy.json" && mv "$STUB/legacy.json" "$store" || fail "prepare legacy checkpoint"
  if loop testaction deadcode-audit --retry "$first" --model "$model" "${selected[0]}" "$(jq -r '.[1]' <<<"$ids")"; then
    fail "accepted a decided pair alongside a valid selection"
  fi
  cat > "$STUB/agy-cmd" <<'EOF'
jq -r '.message.content' "$STUB/agy-in" | grep -oE '[a-z-]+:[a-f0-9]{16}' | sort -u >> "$STUB/seen"
jq -cn --rawfile response "$STUB/ta-last" '{event:"result",result:{status:"SUCCESS",response:$response}}'
EOF
  for i in 2 3; do
    printf 'SKIP: %s | Used dynamically\n' "${selected[@]}" > "$STUB/ta-last"
    id=$(loop testaction deadcode-audit --retry "$first" --model "$model" "${selected[@]}") || fail "retry $i"
    # wait_until: compare the real CLI input with the committed result before the next retry.
    wait_until "[ \"\$(tarec $id .end)\" != null ]" "tarec $id .reason" || fail "retry did not finish"
    diff -u <(printf '%s\n' "${selected[@]}" | sort) <(sort "$STUB/seen") || fail "retry expanded scope: $(tarec "$id" .reason)"
    : > "$STUB/seen"
    spec=$(tarec "$id" '.attempts[0].model')
    [ "$spec" = "$model" ] && grep -q gemini-helium-medium "$STUB/agy-args" || fail "wrong retry judge $spec"
    if [ "$i" = 2 ]; then
      jq -e '.model=="m" and .watermarkHeld and .coverage.reviewedPairs==116 and (.unjudged|length)==3' "$ta/$id.json" >/dev/null ||
        fail "lost partial coverage"
      jq -e --arg p "${remaining[0]}" 'any(.unjudged[]; .pairId == $p and .tried == ["claude:m:low"])
        and all(.unjudged[] | select(.pairId != $p); .tried == [])' "$ta/$id.json" >/dev/null ||
        fail "retry lost the legacy judge or invented one for an unanswered pair"
      if loop testaction deadcode-audit --retry "$first" --model "$model" "${remaining[0]}"; then fail "accepted stale run"; fi
      # wait_until: stop an actual one-pair retry inside the judge, before it can replace the checkpoint.
      rm "$STUB/ta-go"
      : > "$STUB/ta-args"
      first=$(loop testaction deadcode-audit --retry "$id" --model claude:m:low "${remaining[0]}") || fail "retry one"
      wait_until "[ -s '$STUB/ta-args' ]" "tarec $first .reason" || fail "one-row retry did not start"
      if loop testaction deadcode-audit --retry "$id" --model "$model" "${remaining[0]}"; then fail "duplicate retry started"; fi
      loop testaction deadcode-audit stop "$first" || fail "stop retry"
      jq -e --arg p "${remaining[0]}" '.state=="stopped" and (.unjudged|length)==3 and .attempts[0].pairIds==[$p]' \
        "$ta/$first.json" >/dev/null || fail "stop lost outstanding pairs or expanded the one-row retry"
      selected=("${remaining[@]}")
    fi
  done
  jq -e '.state=="done" and .coverage.reviewedPairs==119 and .coverage.remainingPairs==0 and .watermarkHeld' "$ta/$id.json" >/dev/null ||
    fail "area retry advanced the watermark or lost coverage"
  jq -e --arg p "$held" '(.skippedLedger|length)==119 and any(.findings[]; .pairId==$p and .status=="Dismissed")' "$store" >/dev/null ||
    fail "retry lost decisions or exclusions"
}

deadcode_block() {
  local pid=$1 kind=$2 condition=$3 fix=$4 path=$5 lines=$6 sym=$7 quote=$8 with_caller=${9:-0}
  cat <<EOF
FINDING: $pid
KIND: $kind
CONDITION: $condition
FIX: $fix
SUMMARY: Remove dead $sym
CHECKED: No live references across repository
SITE: $path:$lines | $sym
SITE QUOTE:
$quote
END QUOTE
EOF
  if [ "$with_caller" = 1 ]; then
    cat <<'EOF'
CALLER: tests/test_mod.py:4 | <module>
CALLER QUOTE:
    assert test_only_fn() == 2
END QUOTE
EOF
  fi
  cat <<EOF
END FINDING
CARD: Remove dead $sym
FOR: $pid
## Cause
$sym has no live references.
## Design
Remove $sym cleanly.
## Done when
- $sym is removed cleanly.
END CARD
EOF
}

# Bug it catches: deadcode-audit missing from codeaudit.sh/closure.sh/testaction dispatch, dropping the CALLER gate
# for test-only-symbol, losing checked text, ignoring Test-only/Unreferenced batch order, or misreporting verify.
t_deadcodelifecycle() {
  deadcode_seed
  local ta=$ST/testactions store=$ST/testactions/deadcode/findings.json facts testonly unref orphan skipfn id out card sha
  facts=$(python3 "$SRC/tools/deadcodeaudit.py" --repo "$R" --project "$(basename "$R")" --area src) || fail "deadcode pre-scan"
  testonly=$(jq -er '.candidates[] | select(.symbol=="test_only_fn").id' <<<"$facts") || fail "no test_only_fn: $facts"
  unref=$(jq -er '.candidates[] | select(.symbol=="unref_fn").id' <<<"$facts") || fail "no unref_fn: $facts"
  skipfn=$(jq -er '.candidates[] | select(.symbol=="skip_fn").id' <<<"$facts") || fail "no skip_fn: $facts"
  orphan=$(jq -er '.candidates[] | select(.detector=="orphan-module" and .path=="src/orphan.py").id' <<<"$facts") || fail "no orphan: $facts"
  : > "$STUB/ta-go"
  {
    # A test-only-symbol finding without CALLER must be rejected by _bind_deadcode().
    deadcode_block "$testonly" Function Test-only MOVE-TO-TESTS src/mod.py 4-5 test_only_fn $'def test_only_fn():\n    return 2' 0
    deadcode_block "$testonly" Function Test-only MOVE-TO-TESTS src/mod.py 4-5 test_only_fn $'def test_only_fn():\n    return 2' 1
    deadcode_block "$unref" Function Unreferenced DELETE src/mod.py 7-8 unref_fn $'def unref_fn():\n    return 3' 0
    deadcode_block "$orphan" File Unreferenced DELETE src/orphan.py 1-2 '<module>' $'def lonely_fn():\n    return 5' 0
    printf 'SKIP: %s | Kept for manual debugging\n' "$skipfn"
  } > "$STUB/ta-last"
  id=$(loop testaction deadcode-audit --area src --model claude:m:low) || fail "start deadcode audit"
  # wait_until: the background runner publishes findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  jq -e 'any(.skipped[]; .line > 0 and (.why | contains("CALLER"))) and (.cards | length == 3)' "$ta/$id.json" >/dev/null \
    || fail "missing CALLER gate did not reject test-only finding: $(cat "$ta/$id.json")"
  jq -e --arg p "$skipfn" '.skippedLedger[$p].reason == "Kept for manual debugging" and
    (.findings | length == 3) and
    any(.findings[]; .site.symbol == "test_only_fn" and .caller.path == "tests/test_mod.py" and .checked == "No live references across repository") and
    any(.findings[]; .site.symbol == "unref_fn" and (has("caller") | not))' "$store" >/dev/null \
    || fail "lost deadcode evidence: $(cat "$store")"
  loop deadcode-audit dismiss "$unref" --why "Reserved helper" || fail "dismiss"
  jq -e --arg p "$unref" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$store" >/dev/null || fail "dismissal lost"
  loop deadcode-audit restore "$unref" || fail "restore"
  jq -e --arg p "$unref" 'any(.findings[]; .pairId == $p and .status == "Open")' "$store" >/dev/null || fail "restore lost"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop deadcode-audit file "$id" --batch 2>&1) || fail "batch: $out"
  card=$(jq -er '.findings[0].filedIssue' "$store") || fail "missing batch id"
  jq -e --arg c "$card" 'all(.findings[]; .status == "Filed" and .filedIssue == $c)' "$store" >/dev/null || fail "split batch"
  jq -e --arg c "$card" 'any(.cards[]; .id == $c and (.labels | index("P2")) and
    (.body | contains("Caller:") and contains("Checked:") and (index("test_only_fn") < index("unref_fn"))))' "$ta/cards.json" >/dev/null \
    || fail "wrong batch priority or evidence: $(cat "$ta/cards.json")"
  id=$(loop testaction deadcode-audit --area src --model claude:m:low) || fail "rescan"
  # wait_until: the completed rescan proves handled pairs and unchanged SKIPs cost no model call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  loop deadcode-audit verify "$testonly" || fail "verify unchanged"
  jq -e --arg p "$testonly" 'any(.findings[]; .pairId == $p and .status == "Still present")' "$store" >/dev/null || fail "cleared live deadcode"
  # Delete unref_fn and orphan.py cleanly (-> Verified), delete test_only_fn while tests/test_mod.py still names it (-> Could not verify).
  cat > "$R/src/mod.py" <<'EOF'
def live_fn():
    return 1

def skip_fn():
    return 4
EOF
  git -C "$R" rm -q src/orphan.py || fail "rm orphan"
  git -C "$R" commit -qam 'remove dead symbols and orphan' || fail "commit deletions"
  loop deadcode-audit verify || fail "verify batch"
  jq -e --arg to "$testonly" --arg ur "$unref" --arg op "$orphan" '
    any(.findings[]; .pairId == $to and .status == "Could not verify") and
    any(.findings[]; .pairId == $ur and .status == "Verified") and
    any(.findings[]; .pairId == $op and .status == "Verified")' "$store" >/dev/null \
    || fail "wrong deletion verification: $(cat "$store")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for deadcodeaudit.py, dropping the scanner from releases.
t_deadcodeclosure() {
  local reach unreached tool
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/deadcodeaudit.py conveyor/tools/deadcodeaudit_scan.py conveyor/tools/deadcodeaudit_refs.py; do
    grep -qxF "$tool" <<<"$reach" || fail "closure.sh omitted $tool"
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
}

# Bug it catches: testaction deadcode-audit stop failing to stop the runner or publishing partial findings.
t_deadcodestop() {
  deadcode_seed
  local id
  id=$(loop testaction deadcode-audit --model claude:m:low) || fail "start audit"
  # wait_until: stop the running judge while the stub holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction deadcode-audit stop "$id" || fail "stop audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/deadcode/findings.json" ] || fail "stop published findings"
}
