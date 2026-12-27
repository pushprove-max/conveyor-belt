#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

guard_seed() {
  tasetup
  seedclis
  mkdir -p "$R/src" "$R/.conveyor/rules"
  echo 'Keep the reader boundary.' > "$R/.conveyor/rules/guards.md"
  echo '{"allowed_tools":["Read"]}' > "$R/src/tools.json"
  echo '{"matcher":"Write"}' > "$R/src/event.json"
  echo '{"route":"/view","required_csp":"default-src self","required_origin":"https://app.example.com","allowed_sandbox":["read"],"allowed_tool":["Read"]}' > "$R/src/policy.json"
  echo '{"route":"/view","csp":"default-src data:","origin":"https://example.com","sandbox":"append","tool":"Write"}' > "$R/src/headers.json"
  echo '{"max_wait_ms":10,"max_load_ms":1}' > "$R/src/limits.json"
  echo '{"wait_ms":20,"load_ms":2}' > "$R/src/request.json"
  git -C "$R" add -f src .conveyor/rules/guards.md && git -C "$R" commit -qm 'seed guard conflicts' || fail "seed guards"
}

guard_block() {
  local pid=$1 symbol=$2 kind=$3 fix=$4 guard=$5 caller=$6
  cat <<EOF
FINDING: $pid
KIND: $kind
CONDITION: Breaks feature
FIX: $fix
TRIGGER: Request $symbol
IMPACT: The request fails
GUARD: src/$guard.json:1 | $symbol
GUARD QUOTE:
$(cat "$R/src/$guard.json")
END QUOTE
CONFLICT: src/$caller.json:1 | $symbol
CONFLICT QUOTE:
$(cat "$R/src/$caller.json")
END QUOTE
END FINDING
CARD: Align $symbol
FOR: $pid
## Cause
The guard rejects the request.
## Design
Align the contract for $symbol.
## Done when
- The request works.
END CARD
EOF
}

# Only the CLI joins judge evidence to the filing decision and the landed witness.
t_guardlifecycle() {
  guard_seed
  local ta=$ST/testactions store=$ST/testactions/guards/findings.json facts hook cap skip csp origin id out card sha
  facts=$(python3 "$SRC/tools/guardaudit.py" --repo "$R" --project "$(basename "$R")" --area src) || fail "guard pre-scan"
  hook=$(jq -er '.candidates[] | select(.key=="tool_name").id' <<<"$facts") || fail "missing hook"
  cap=$(jq -er '.candidates[] | select(.key=="wait_ms").id' <<<"$facts") || fail "missing cap"
  skip=$(jq -er '.candidates[] | select(.key=="load_ms").id' <<<"$facts") || fail "missing load"
  csp=$(jq -er '.candidates[] | select(.key=="/view:csp").id' <<<"$facts") || fail "missing CSP"
  origin=$(jq -er '.candidates[] | select(.key=="/view:origin").id' <<<"$facts") || fail "missing origin"
  {
    # A real quote from another candidate cannot prove this conflict.
    guard_block "$hook" tool_name Hook/sandbox RELAX-GUARD tools request
    # A misleading judge label must not let tool or route security changes queue.
    guard_block "$hook" tool_name Validator/allowlist 'RELAX-GUARD, LINT-GUARD' tools event
    guard_block "$cap" wait_ms Limit/timeout ALIGN-CONTRACT limits request
    guard_block "$csp" /view:csp Validator/allowlist ADD-ESCAPE policy headers
    guard_block "$origin" /view:origin Validator/allowlist RELAX-GUARD policy headers
    # A wrong judge kind let sandbox and tool relaxations queue without review.
    local field pair
    for field in sandbox tool; do
      pair=$(jq -er --arg k "/view:$field" '.candidates[] | select(.key==$k).id' <<<"$facts") || fail "missing $field"
      guard_block "$pair" "/view:$field" Validator/allowlist RELAX-GUARD policy headers
    done
    printf 'SKIP: %s | Expected restriction\n' "$skip"
  } > "$STUB/ta-last"
  : > "$STUB/ta-go"
  id=$(loop testaction guard-audit --area src --model claude:m:low) || fail "start guard audit"
  # wait_until: the background judge publishes the store before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  grep -Fq 'Keep the reader boundary.' "$STUB"/ta-prompt.* || fail "missing pinned rule"
  jq -e 'any(.skipped[]; .line > 0 and (.why | contains("CONFLICT"))) and (.cards | length == 6)
    and all(.cards[]; .forceHeld == (.fix != "ALIGN-CONTRACT"))' "$ta/$id.json" >/dev/null \
    || fail "unrelated conflict accepted: $(cat "$ta/$id.json")"
  jq -e --arg p "$skip" '.skippedLedger[$p].reason == "Expected restriction" and
    .findings[0].forceHeld and .findings[0].lintGuard and .findings[0].witness.conflicts[0].actual == "Write"
    and .findings[1].forceHeld == false and .findings[2].forceHeld and .findings[3].forceHeld' "$store" >/dev/null || fail "lost guard evidence"
  loop guard-audit dismiss "$hook" --why "Policy" || fail "dismiss"
  loop guard-audit restore "$hook" || fail "restore"
  out=$(loop guard-audit file "$id" --batch --queue 2>&1) && fail "queued sensitive batch"
  [[ $out == *--held* ]] && jq -e 'all(.findings[]; .status=="Open")' "$store" >/dev/null || fail "wrong refusal: $out"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop guard-audit file "$id" --batch 2>&1) || fail "file: $out"
  card=$(jq -er '.findings[0].filedIssue' "$store") || fail "missing filed card"
  jq -e --arg c "$card" 'any(.cards[]; .id==$c and .held and (.body | contains("Guard:") and contains("Conflict:")))' \
    "$ta/cards.json" >/dev/null || fail "lost hold or evidence"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-17T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  # A vanished producer must not clear the old rejection. The raised limit should pass.
  echo '{}' > "$R/src/event.json"
  echo '{"max_wait_ms":20}' > "$R/src/limits.json"
  git -C "$R" commit -qam 'align only the limit' || fail "commit limit"
  loop guard-audit verify || fail "verify"
  jq -e '.findings[0].status=="Still present" and .findings[1].status=="Verified"' "$store" >/dev/null || fail "bad replay: $(cat "$store")"
}

# Stopping the live guard judge must leave the findings store untouched.
t_guardstop() {
  guard_seed
  local id
  id=$(loop testaction guard-audit --model claude:m:low) || fail "start guard audit"
  # wait_until: stop while the judge holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction guard-audit stop "$id" || fail "stop guard audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/guards/findings.json" ] || fail "stop published findings"
}
