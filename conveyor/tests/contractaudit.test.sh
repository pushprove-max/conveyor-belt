#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

contract_seed() {
  tasetup
  seedclis
  mkdir -p "$R/tools" "$R/app"
  cat > "$R/tools/worker.py" <<'EOF'
import argparse

p = argparse.ArgumentParser()
p.add_argument("--verbose", action="store_true")
p.parse_args()
EOF
  cat > "$R/tools/run_worker.py" <<'EOF'
import subprocess, sys

def launch():
    subprocess.run([sys.executable, "tools/worker.py", "--verboz"])
EOF
  cat > "$R/.env.example" <<'EOF'
MYAPP_API_TOKEN=secret
SKIP_APP_MODE=fast
EOF
  cat > "$R/app/config.py" <<'EOF'
import os

TOKEN = os.getenv("MYAPP_API_TOKN")
MODE = os.getenv("SKIP_APP_MOD")
EOF
  git -C "$R" add .env.example tools app && git -C "$R" commit -qm 'seed contract drift fixture' || fail "seed contract"
}

contract_block() {
  local pid=$1 kind=$2 condition=$3 fix=$4 summary=$5 mismatch=$6 impact=$7
  local ppath=$8 plines=$9 psym=${10} pquote=${11}
  local cpath=${12} clines=${13} csym=${14} cquote=${15} with_consumer=${16:-1} test_req=${17}
  cat <<EOF
FINDING: $pid
KIND: $kind
CONDITION: $condition
FIX: $fix
SUMMARY: $summary
MISMATCH: $mismatch
IMPACT: $impact
PRODUCER: $ppath:$plines | $psym
PRODUCER QUOTE:
$pquote
END QUOTE
EOF
  if [ "$with_consumer" = 1 ]; then
    cat <<EOF
CONSUMER: $cpath:$clines | $csym
CONSUMER QUOTE:
$cquote
END QUOTE
EOF
  fi
  cat <<EOF
END FINDING
CARD: $summary
FOR: $pid
## Cause
$mismatch
## Design
Align both sides of the contract.
## Done when
- $test_req
END CARD
EOF
}

# Bug it catches: contract-audit missing from codeaudit.sh/testaction dispatch, judge prompt omitting PRODUCER/CONSUMER
# spans or the Done when guidance on both sides, missing CONSUMER span accepted by bind_sides(), lost SUMMARY/MISMATCH/IMPACT
# fields, wrong batch priority order, or broken dismiss/restore/rescan/verify lifecycle.
t_contractlifecycle() {
  contract_seed
  local ta=$ST/testactions store=$ST/testactions/contracts/findings.json facts flag_id flag_psym flag_csym env_id skip_id id out card sha prompt bad_id=cli-flag-drift:0000000000000000
  facts=$(python3 "$SRC/tools/contractaudit.py" --repo "$R" --project "$(basename "$R")") || fail "contract pre-scan"
  flag_id=$(jq -er '.candidates[] | select(.detector=="cli-flag-drift").id' <<<"$facts") || fail "no cli-flag-drift: $facts"
  flag_psym=$(jq -er '.candidates[] | select(.detector=="cli-flag-drift").producer.symbol' <<<"$facts") || fail "no cli-flag-drift producer.symbol"
  flag_csym=$(jq -er '.candidates[] | select(.detector=="cli-flag-drift").consumer.symbol' <<<"$facts") || fail "no cli-flag-drift consumer.symbol"
  env_id=$(jq -er '.candidates[] | select(.detector=="env-name-drift" and .witness.writtenName=="MYAPP_API_TOKEN").id' <<<"$facts") || fail "no env-name-drift token: $facts"
  skip_id=$(jq -er '.candidates[] | select(.detector=="env-name-drift" and .witness.writtenName=="SKIP_APP_MODE").id' <<<"$facts") || fail "no env-name-drift skip: $facts"
  : > "$STUB/ta-go"
  {
    # A contract finding without CONSUMER must be rejected by the parser gate.
    # Use an unused valid-format pairId so it does not collide with $flag_id as conflicting decisions.
    contract_block "$bad_id" "CLI flag" "Breaks call" ALIGN-CONSUMER \
      "Fix unknown --verboz flag" "Consumer passes --verboz but producer expects --verbose" "CLI call exits with error" \
      tools/worker.py 4-4 "$flag_psym" 'p.add_argument("--verbose", action="store_true")' \
      tools/run_worker.py 4-4 "$flag_csym" '    subprocess.run([sys.executable, "tools/worker.py", "--verboz"])' \
      0 "Add a focused cross-boundary test covering tools/run_worker.py and tools/worker.py."
    contract_block "$flag_id" "CLI flag" "Breaks call" ALIGN-CONSUMER \
      "Fix unknown --verboz flag" "Consumer passes --verboz but producer expects --verbose" "CLI call exits with error" \
      tools/worker.py 4-4 "$flag_psym" 'p.add_argument("--verbose", action="store_true")' \
      tools/run_worker.py 4-4 "$flag_csym" '    subprocess.run([sys.executable, "tools/worker.py", "--verboz"])' \
      1 "Add a focused cross-boundary test covering tools/run_worker.py and tools/worker.py."
    contract_block "$env_id" "Env/config" "Incompatible response" ALIGN-CONSUMER \
      "Align MYAPP_API_TOKN env var" "Consumer reads MYAPP_API_TOKN but producer sets MYAPP_API_TOKEN" "Config misses token" \
      .env.example 1-1 MYAPP_API_TOKEN 'MYAPP_API_TOKEN=secret' \
      app/config.py 3-3 MYAPP_API_TOKN 'TOKEN = os.getenv("MYAPP_API_TOKN")' \
      1 "Add a focused cross-boundary test verifying .env.example and app/config.py share MYAPP_API_TOKEN."
    printf 'SKIP: %s | Legacy alias kept intentionally\n' "$skip_id"
  } > "$STUB/ta-last"
  id=$(loop testaction contract-audit --model claude:m:low) || fail "start contract audit"
  # wait_until: the background runner publishes findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  [[ $prompt == *PRODUCER:* && $prompt == *CONSUMER:* && $prompt == *"say what both sides of the contract do after the fix"* ]] \
    || fail "judge prompt missing span or the Done when guidance on both sides: $prompt"
  jq -e --arg b "$bad_id" 'any(.skipped[]; .line > 0 and .about == $b and (.why | contains("consumer, consumerQuote"))) and (.cards | length == 2)' "$ta/$id.json" >/dev/null \
    || fail "missing CONSUMER gate did not reject finding: $(cat "$ta/$id.json")"
  jq -e --arg p "$skip_id" '.skippedLedger[$p].reason == "Legacy alias kept intentionally" and
    (.findings | length == 2) and
    any(.findings[]; .producer.path == "tools/worker.py" and .consumer.path == "tools/run_worker.py" and
      .mismatch == "Consumer passes --verboz but producer expects --verbose" and
      .impact == "CLI call exits with error") and
    any(.findings[]; .producer.path == ".env.example" and .consumer.path == "app/config.py")' "$store" >/dev/null \
    || fail "lost contract evidence: $(cat "$store")"
  loop contract-audit dismiss "$env_id" --why "Renamed in follow-up" || fail "dismiss"
  jq -e --arg p "$env_id" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$store" >/dev/null || fail "dismissal lost"
  loop contract-audit restore "$env_id" || fail "restore"
  jq -e --arg p "$env_id" 'any(.findings[]; .pairId == $p and .status == "Open")' "$store" >/dev/null || fail "restore lost"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop contract-audit file "$id" --batch 2>&1) || fail "batch: $out"
  card=$(jq -er '.findings[0].filedIssue' "$store") || fail "missing batch id"
  jq -e --arg c "$card" 'all(.findings[]; .status == "Filed" and .filedIssue == $c)' "$store" >/dev/null || fail "split batch"
  jq -e --arg c "$card" 'any(.cards[]; .id == $c and (.labels | index("P1")) and
    (.body | contains("Producer:") and contains("Consumer:") and contains("Mismatch:") and contains("Impact:") and
      contains("focused cross-boundary test") and (index("--verboz") < index("MYAPP_API_TOKN"))))' "$ta/cards.json" >/dev/null \
    || fail "wrong batch priority, evidence or test requirement: $(cat "$ta/cards.json")"
  id=$(loop testaction contract-audit --model claude:m:low) || fail "rescan"
  # wait_until: the completed rescan proves handled pairs and unchanged SKIPs cost no model call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  loop contract-audit verify "$flag_id" || fail "verify unchanged"
  jq -e --arg p "$flag_id" 'any(.findings[]; .pairId == $p and .status == "Still present")' "$store" >/dev/null || fail "cleared live contract drift"
  # Align CLI flag (-> Verified) and remove consumer env file (-> Could not verify).
  cat > "$R/tools/run_worker.py" <<'EOF'
import subprocess, sys

def launch():
    subprocess.run([sys.executable, "tools/worker.py", "--verbose"])
EOF
  git -C "$R" rm -q app/config.py || fail "rm app/config.py"
  git -C "$R" commit -qam 'fix cli flag and remove config' || fail "commit contract fixes"
  loop contract-audit verify || fail "verify batch"
  jq -e --arg fl "$flag_id" --arg en "$env_id" '
    any(.findings[]; .pairId == $fl and .status == "Verified") and
    any(.findings[]; .pairId == $en and .status == "Could not verify")' "$store" >/dev/null \
    || fail "wrong contract verification: $(cat "$store")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for contractaudit.py, dropping the scanner from releases.
t_contractclosure() {
  local reach unreached tool
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/contractaudit.py conveyor/tools/contractaudit_scan.py conveyor/tools/contractaudit_routes.py; do
    grep -qxF "$tool" <<<"$reach" || fail "closure.sh omitted $tool"
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
}

# Bug it catches: testaction contract-audit stop failing to stop the runner or publishing partial findings.
t_contractstop() {
  contract_seed
  local id
  id=$(loop testaction contract-audit --model claude:m:low) || fail "start audit"
  # wait_until: stop the running judge while the stub holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction contract-audit stop "$id" || fail "stop audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/contracts/findings.json" ] || fail "stop published findings"
}

# Bug it catches (#4973): accepted review skips were only written to pairId-keyed skippedLedger, losing per-run reasons
# when a later run skipped the same pair and dropping source references from structured skip records.
t_contractskipreasons() {
  contract_seed
  local ta=$ST/testactions store=$ST/testactions/contracts/findings.json facts flag_id env_id skip_id id1 id2 id3 sha1 sha2
  facts=$(python3 "$SRC/tools/contractaudit.py" --repo "$R" --project "$(basename "$R")") || fail "contract pre-scan"
  flag_id=$(jq -er '.candidates[] | select(.detector=="cli-flag-drift").id' <<<"$facts") || fail "no cli-flag-drift"
  env_id=$(jq -er '.candidates[] | select(.detector=="env-name-drift" and .witness.writtenName=="MYAPP_API_TOKEN").id' <<<"$facts") || fail "no env-name-drift token"
  skip_id=$(jq -er '.candidates[] | select(.detector=="env-name-drift" and .witness.writtenName=="SKIP_APP_MODE").id' <<<"$facts") || fail "no env-name-drift skip"
  sha1=$(git -C "$R" rev-parse HEAD)
  : > "$STUB/ta-go"

  # Run 1: two accepted skips and zero findings.
  printf 'SKIP: %s | Separate CLI option names\nSKIP: %s | Different config scopes\n' "$flag_id" "$env_id" > "$STUB/ta-last"
  id1=$(loop testaction contract-audit --model claude:m:low) || fail "start run 1"
  # wait_until: background judge writes accepted skips into findings.json before finishing.
  wait_until "[ \"\$(tarec $id1 .state)\" = failed ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "partial run 1 did not finish"
  jq -e --arg id "$id1" --arg sha "$sha1" --arg p1 "$flag_id" --arg p2 "$env_id" --arg p3 "$skip_id" '
    (.findings | length) == 0
    and .skippedByRun[$id].sha == $sha
    and (.skippedByRun[$id].items | keys | sort) == ([$p1, $p2] | sort)
    and .skippedByRun[$id].items[$p1].reason == "Separate CLI option names"
    and (.skippedByRun[$id].items[$p1].location | type == "string" and length > 0)
    and (.skippedByRun[$id].items[$p1].fingerprint | test("^[0-9a-f]{64}$"))
    and .skippedByRun[$id].items[$p2].reason == "Different config scopes"
    and (.skippedByRun[$id].items | has($p3) | not)
    and any(.unjudged[]; .pairId == $p3)' "$store" >/dev/null \
    || fail "run 1 skippedByRun wrong or counted missing reply as skipped: $(cat "$store")"

  # Retry of an unanswered pair stopped before the judge answers must not copy run 1's skips under the retry ID.
  rm -f "$STUB/ta-go"
  : > "$STUB/ta-args"
  local rid
  rid=$(loop testaction contract-audit --retry "$id1" --model claude:m:low "$skip_id") || fail "start retry"
  # wait_until: hold the retry judge before answering so only checkpoint persistence runs.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$rid.json' '$ta/$rid.err'" || fail "retry judge did not start"
  loop testaction contract-audit stop "$rid" || fail "stop retry"
  jq -e --arg id1 "$id1" --arg rid "$rid" --arg p1 "$flag_id" --arg p2 "$env_id" '
    (.skippedByRun[$id1].items | keys | sort) == ([$p1, $p2] | sort)
    and (.skippedByRun[$rid].items | length) == 0' "$store" >/dev/null \
    || fail "stopped retry counted earlier run skips under its own ID: $(cat "$store")"
  : > "$STUB/ta-go"

  # Run 2 (new commit, shifted producer line -> new fingerprint on same pairId):
  # invalid SKIP line and missing reply must not be recorded as accepted skips.
  printf 'SKIP: %s | Updated reason after refactor\nSKIP: not-a-pair | Invalid line\n' "$flag_id" > "$STUB/ta-last"
  { printf '# shift worker line for new fingerprint\n'; cat "$R/tools/worker.py"; } > "$R/tools/worker.py.new" && mv "$R/tools/worker.py.new" "$R/tools/worker.py"
  git -C "$R" commit -qam 'shift worker line' || fail "commit worker"
  sha2=$(git -C "$R" rev-parse HEAD)
  id2=$(loop testaction contract-audit --model claude:m:low) || fail "start run 2"
  # wait_until: background judge finishes run 2 and updates skippedLedger without altering run 1.
  wait_until "[ \"\$(tarec $id2 .state)\" = failed ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "run 2 did not finish"
  jq -e --arg id1 "$id1" --arg id2 "$id2" --arg sha1 "$sha1" --arg sha2 "$sha2" --arg p1 "$flag_id" --arg p2 "$env_id" '
    .skippedLedger[$p1].reason == "Updated reason after refactor"
    and .skippedLedger[$p1].scanSha == $sha2
    and .skippedByRun[$id1].sha == $sha1
    and .skippedByRun[$id1].items[$p1].reason == "Separate CLI option names"
    and .skippedByRun[$id1].items[$p2].reason == "Different config scopes"
    and .skippedByRun[$id2].sha == $sha2
    and (.skippedByRun[$id2].items | keys) == [$p1]
    and .skippedByRun[$id2].items[$p1].reason == "Updated reason after refactor"' "$store" >/dev/null \
    || fail "run 2 overwrote or leaked run 1 skip reasons: $(cat "$store")"

  # Run 3: exact two-candidate completed run (shift .env.example line so env_id is re-judged alongside skip_id, zero findings).
  printf 'SKIP: %s | Env var kept for legacy\nSKIP: %s | Mode flag ignored intentionally\n' "$env_id" "$skip_id" > "$STUB/ta-last"
  { printf '# shift env line for new fingerprint\n'; cat "$R/.env.example"; } > "$R/.env.example.new" && mv "$R/.env.example.new" "$R/.env.example"
  git -C "$R" commit -qam 'shift env line' || fail "commit env"
  sha3=$(git -C "$R" rev-parse HEAD)
  id3=$(loop testaction contract-audit --model claude:m:low) || fail "start run 3"
  # wait_until: run 3 completes with zero findings and records both accepted skips.
  wait_until "[ \"\$(tarec $id3 .state)\" = done ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "run 3 did not finish: $(cat "$ta/$id3.json")"
  jq -e --arg id3 "$id3" --arg sha3 "$sha3" --arg p2 "$env_id" --arg p3 "$skip_id" '
    (.findings | length) == 0
    and .skippedByRun[$id3].sha == $sha3
    and (.skippedByRun[$id3].items | keys | sort) == ([$p2, $p3] | sort)' "$store" >/dev/null \
    || fail "run 3 did not record two accepted skips with zero findings: $(cat "$store")"
}
