#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

leak_seed() {
  tasetup
  seedclis
  mkdir -p "$R/app" "$R/scripts"
  cat > "$R/app/server.py" <<'EOF'
import os

def serve(srv):
    srv.serve_forever()

def read_blob(path):
    fd = os.open(path, os.O_RDONLY)
    return 1
EOF
  cat > "$R/scripts/job.sh" <<'EOF'
#!/usr/bin/env bash
tmp=$(mktemp)
echo work > "$tmp"
EOF
  git -C "$R" add app scripts && git -C "$R" commit -qm 'seed leak fixture' || fail "seed leak"
}

leak_block() {
  local pid=$1 kind=$2 condition=$3 fix=$4 trigger=$5 impact=$6
  local apath=$7 alines=$8 asym=$9 aquote=${10}
  local with_lc=${11:-0} lpath=${12:-} llines=${13:-} lsym=${14:-} lquote=${15:-}
  cat <<EOF
FINDING: $pid
KIND: $kind
CONDITION: $condition
FIX: $fix
TRIGGER: $trigger
IMPACT: $impact
ACQUIRE: $apath:$alines | $asym
ACQUIRE QUOTE:
$aquote
END QUOTE
EOF
  if [ "$with_lc" = 1 ]; then
    cat <<EOF
LIFECYCLE: $lpath:$llines | $lsym
LIFECYCLE QUOTE:
$lquote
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
Close or clean up the resource deterministically.
## Done when
- Resource is released on all paths.
END CARD
EOF
}

# Bug it catches: leak-audit missing from codeaudit.sh/testaction dispatch, judge contract accepting wrong fields/quotes,
# wrong batch priority, broken dismiss/restore/file/verify lifecycle, or rescan rejudging handled pairs.
t_leaklifecycle() {
  leak_seed
  local ta=$ST/testactions store=$ST/testactions/leaks/findings.json facts fd_id temp_id id out card sha prompt
  facts=$(python3 "$SRC/tools/leakaudit.py" --repo "$R" --project "$(basename "$R")") || fail "leak pre-scan"
  fd_id=$(jq -er '.candidates[] | select(.detector=="unreleased-handle").id' <<<"$facts") || fail "no unreleased-handle: $facts"
  temp_id=$(jq -er '.candidates[] | select(.detector=="unreaped-child-temp").id' <<<"$facts") || fail "no unreaped-child-temp: $facts"
  : > "$STUB/ta-go"
  {
    # Bad KIND must be rejected by the judge evidence gate.
    leak_block "$fd_id" "WrongKind" "Never released" USE-CONTEXT-MANAGER \
      "Bad kind finding" "Should be rejected" \
      app/server.py 7-7 read_blob '    fd = os.open(path, os.O_RDONLY)' 0
    leak_block "$fd_id" "Handle/lock" "Never released" USE-CONTEXT-MANAGER \
      "Close fd in read_blob" "Leaks one file descriptor per call" \
      app/server.py 7-7 read_blob '    fd = os.open(path, os.O_RDONLY)' 0
    leak_block "$temp_id" "Subprocess/temp" "Error path leaks" ADD-CLEANUP \
      "Remove temp file on exit" "Leaves orphaned temp files on disk" \
      scripts/job.sh 2-2 '<module>' 'tmp=$(mktemp)' 0
  } > "$STUB/ta-last"
  id=$(loop testaction leak-audit --model claude:m:low) || fail "start leak audit"
  # wait_until: the background runner publishes findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  [[ $prompt == *ACQUIRE:* && $prompt == *LIFECYCLE:* && $prompt == *TRIGGER:* && $prompt == *IMPACT:* ]] \
    || fail "judge prompt missing leak contract fields: $prompt"
  jq -e 'any(.skipped[]; .line > 0 and (.why | contains("WrongKind"))) and (.cards | length == 2)' "$ta/$id.json" >/dev/null \
    || fail "invalid KIND was not rejected: $(cat "$ta/$id.json")"
  jq -e --arg fd "$fd_id" --arg tp "$temp_id" '
    (.findings | length == 2) and
    any(.findings[]; .pairId == $fd and .acquire.path == "app/server.py" and .trigger == "Close fd in read_blob") and
    any(.findings[]; .pairId == $tp and .acquire.path == "scripts/job.sh")' "$store" >/dev/null \
    || fail "lost leak evidence: $(cat "$store")"
  loop leak-audit dismiss "$temp_id" --why "Handled by cron" || fail "dismiss"
  jq -e --arg p "$temp_id" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$store" >/dev/null || fail "dismissal lost"
  loop leak-audit restore "$temp_id" || fail "restore"
  jq -e --arg p "$temp_id" 'any(.findings[]; .pairId == $p and .status == "Open")' "$store" >/dev/null || fail "restore lost"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop leak-audit file "$id" --batch 2>&1) || fail "batch: $out"
  jq -e 'all(.findings[]; .status == "Filed")' "$store" >/dev/null || fail "not filed: $(cat "$store")"
  card=$(jq -er '.findings[] | select(.pairId == "'"$fd_id"'").filedIssue' "$store") || fail "missing filed ref"
  id=$(loop testaction leak-audit --model claude:m:low) || fail "rescan"
  # wait_until: the completed rescan proves handled pairs cost no model call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  local tcard
  tcard=$(jq -er '.findings[] | select(.pairId == "'"$temp_id"'").filedIssue' "$store") || fail "missing temp filed ref"
  [ "$tcard" = "$card" ] || jq -cn --arg c "$tcard" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-31T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  loop leak-audit verify "$fd_id" || fail "verify unchanged"
  jq -e --arg p "$fd_id" 'any(.findings[]; .pairId == $p and .status == "Still present")' "$store" >/dev/null || fail "cleared live leak"
  cat > "$R/app/server.py" <<'EOF'
import os

def serve(srv):
    srv.serve_forever()

def read_blob(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        return 1
    finally:
        os.close(fd)
EOF
  git -C "$R" rm -q scripts/job.sh || fail "rm scripts/job.sh"
  git -C "$R" commit -qam 'fix fd leak and remove job script' || fail "commit leak fixes"
  loop leak-audit verify || fail "verify batch"
  jq -e --arg fd "$fd_id" --arg tp "$temp_id" '
    any(.findings[]; .pairId == $fd and .status == "Verified") and
    any(.findings[]; .pairId == $tp and .status == "Could not verify")' "$store" >/dev/null \
    || fail "wrong leak verification: $(cat "$store")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for leakaudit.py, dropping leak scanner files from releases.
t_leakclosure() {
  local reach unreached tool
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/leakaudit.py conveyor/tools/leakaudit_scan.py conveyor/tools/leakaudit_graph.py conveyor/lib/codeaudit-batch.sh; do
    grep -qxF "$tool" <<<"$reach" || fail "closure.sh omitted $tool"
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
}

# Bug it catches: testaction leak-audit stop failing to stop the runner or publishing partial findings.
t_leakstop() {
  leak_seed
  local id
  id=$(loop testaction leak-audit --model claude:m:low) || fail "start audit"
  # wait_until: stop the running judge while the stub holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction leak-audit stop "$id" || fail "stop audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/leaks/findings.json" ] || fail "stop published findings"
}
