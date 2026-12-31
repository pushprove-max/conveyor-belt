#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

conc_seed() {
  tasetup
  seedclis
  mkdir -p "$R/app"
  cat > "$R/app/server.py" <<'EOF'
import requests

def handle_req(url):
    return requests.get(url)

def save_state(data):
    open("state.json", "w").write(data)

def load_state():
    return open("state.json", "r").read()
EOF
  git -C "$R" add app && git -C "$R" commit -qm 'seed concurrency fixture' || fail "seed concurrency"
}

conc_block() {
  local pid=$1 kind=$2 condition=$3 fix=$4 trigger=$5 impact=$6
  local spath=$7 slines=$8 ssym=$9 squote=${10}
  local with_c=${11:-0} cpath=${12:-} clines=${13:-} csym=${14:-} cquote=${15:-}
  cat <<EOF
FINDING: $pid
KIND: $kind
CONDITION: $condition
FIX: $fix
TRIGGER: $trigger
IMPACT: $impact
SITE: $spath:$slines | $ssym
SITE QUOTE:
$squote
END QUOTE
EOF
  if [ "$with_c" = 1 ]; then
    cat <<EOF
CONTENDER: $cpath:$clines | $csym
CONTENDER QUOTE:
$cquote
END QUOTE
EOF
  fi
  cat <<EOF
END FINDING
CARD: $trigger
FOR: $pid
## Cause
$impact
## Design
Fix the race or add a timeout.
## Done when
- Verified fixed.
END CARD
EOF
}

# Bug it catches: concurrency-audit missing from codeaudit.sh/testaction dispatch, legal fix matrix or CONTENDER gate
# bypassed, broken dismiss/restore/file --held/file --queue/verify lifecycle, or rescan rejudging handled pairs.
t_concurrencylifecycle() {
  conc_seed
  local ta=$ST/testactions store=$ST/testactions/concurrency/findings.json facts mt_id uw_id id out card ucard sha prompt
  facts=$(python3 "$SRC/tools/concurrencyaudit.py" --repo "$R" --project "$(basename "$R")") || fail "concurrency pre-scan"
  mt_id=$(jq -er '.candidates[] | select(.detector=="missing-timeout").id' <<<"$facts") || fail "no missing-timeout: $facts"
  uw_id=$(jq -er '.candidates[] | select(.detector=="unsafe-write").id' <<<"$facts") || fail "no unsafe-write: $facts"
  : > "$STUB/ta-go"
  {
    # Illegal fix for missing-timeout must be rejected.
    conc_block "$mt_id" "Network/DB" "Hangs forever" ATOMIC-WRITE \
      "Bad fix matrix" "Should be rejected" \
      app/server.py 4-4 handle_req '    return requests.get(url)' 0
    # Valid ADD-TIMEOUT without CONTENDER.
    conc_block "$mt_id" "Network/DB" "Hangs forever" ADD-TIMEOUT \
      "Add timeout to requests.get" "Worker hangs on slow upstream" \
      app/server.py 4-4 handle_req '    return requests.get(url)' 0
    # Valid ATOMIC-WRITE with CONTENDER.
    conc_block "$uw_id" "File state" "Corrupts state" ATOMIC-WRITE \
      "Writer truncates while reader reads" "Reader sees empty state.json" \
      app/server.py 7-7 save_state '    open("state.json", "w").write(data)' \
      1 app/server.py 10-10 load_state '    return open("state.json", "r").read()'
  } > "$STUB/ta-last"
  id=$(loop testaction concurrency-audit --model claude:m:low) || fail "start concurrency audit"
  # wait_until: the background runner publishes findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  [[ $prompt == *SITE:* && $prompt == *CONTENDER:* && $prompt == *TRIGGER:* && $prompt == *IMPACT:* ]] \
    || fail "judge prompt missing concurrency contract fields: $prompt"
  jq -e 'any(.skipped[]; .line > 0 and (.why | contains("ATOMIC-WRITE is not allowed"))) and (.cards | length == 2)' "$ta/$id.json" >/dev/null \
    || fail "illegal fix matrix was not rejected: $(cat "$ta/$id.json")"
  jq -e --arg mt "$mt_id" --arg uw "$uw_id" '
    (.findings | length == 2) and
    any(.findings[]; .pairId == $mt and .site.path == "app/server.py") and
    any(.findings[]; .pairId == $uw and .contender.symbol == "load_state")' "$store" >/dev/null \
    || fail "lost concurrency evidence: $(cat "$store")"

  # Dismiss and restore
  loop concurrency-audit dismiss "$uw_id" --why "Temporary single writer" || fail "dismiss"
  jq -e --arg p "$uw_id" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$store" >/dev/null || fail "dismissal lost"
  loop concurrency-audit restore "$uw_id" || fail "restore"
  jq -e --arg p "$uw_id" 'any(.findings[]; .pairId == $p and .status == "Open")' "$store" >/dev/null || fail "restore lost"

  # File held and File & queue (local cards with testissues=off)
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop concurrency-audit file "$id" --cards 1 --held 2>&1) || fail "file held: $out"
  card=$(jq -er '.findings[] | select(.pairId == "'"$mt_id"'").filedIssue' "$store") || fail "missing held filed ref"
  grep -qF '"held":true' "$ta/cards.json" || fail "file --held did not mark card held: $(cat "$ta/cards.json")"

  out=$(loop concurrency-audit file "$id" --cards 2 --queue 2>&1) || fail "file queue: $out"
  ucard=$(jq -er '.findings[] | select(.pairId == "'"$uw_id"'").filedIssue' "$store") || fail "missing queue filed ref"
  jq -e --arg c "$ucard" 'any(.cards[]; (.id // .card) == $c and (.held // false) == false)' "$ta/cards.json" >/dev/null \
    || fail "file --queue marked card held: $(cat "$ta/cards.json")"

  # Rescan skips handled pairs with 0 extra model calls
  id=$(loop testaction concurrency-audit --model claude:m:low) || fail "rescan"
  # wait_until: the completed rescan proves handled pairs cost no model call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"

  # Verify unchanged -> Still present; fix -> Verified
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  jq -cn --arg c "$ucard" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  loop concurrency-audit verify "$mt_id" || fail "verify unchanged"
  jq -e --arg p "$mt_id" 'any(.findings[]; .pairId == $p and .status == "Still present")' "$store" >/dev/null || fail "cleared live finding"
  cat > "$R/app/server.py" <<'EOF'
import os, requests

def handle_req(url):
    return requests.get(url, timeout=5)

def save_state(data):
    open("state.tmp", "w").write(data)
    os.replace("state.tmp", "state.json")

def load_state():
    return open("state.json", "r").read()
EOF
  git -C "$R" commit -qam 'fix timeout and atomic write' || fail "commit concurrency fixes"
  loop concurrency-audit verify || fail "verify batch"
  jq -e --arg mt "$mt_id" --arg uw "$uw_id" '
    any(.findings[]; .pairId == $mt and .status == "Verified") and
    any(.findings[]; .pairId == $uw and .status == "Verified")' "$store" >/dev/null \
    || fail "wrong concurrency verification: $(cat "$store")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for concurrencyaudit.py, dropping scanner files from releases.
t_concurrencyclosure() {
  local reach unreached tool
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/concurrencyaudit.py conveyor/tools/concurrencyaudit_scan.py conveyor/tools/concurrencyaudit_corpus.py; do
    grep -qxF "$tool" <<<"$reach" || fail "closure.sh omitted $tool"
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
}

# Bug it catches: testaction concurrency-audit stop failing to stop the runner or publishing partial findings.
t_concurrencystop() {
  conc_seed
  local id
  id=$(loop testaction concurrency-audit --model claude:m:low) || fail "start audit"
  # wait_until: stop the running judge while the stub holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction concurrency-audit stop "$id" || fail "stop audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/concurrency/findings.json" ] || fail "stop published findings"
}
