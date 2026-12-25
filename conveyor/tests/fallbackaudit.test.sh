#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

fallback_seed() {
  tasetup
  seedclis
  local name
  mkdir -p "$R/src"
  for name in config state cache; do
    cat > "$R/src/$name.py" <<EOF
def ${name}__():
    try:
        return json.loads(path.read_text())
    except ValueError:
        return {}

def __enter__():
    write(${name}__())
EOF
  done
  git -C "$R" add src && git -C "$R" commit -qm 'seed silent reads' || fail "seed reads"
}

fallback_block() {
  local pid=$1 name=$2 condition=$3 caller=${4:-}
  cat <<EOF
FINDING: $pid
KIND: Config/parse
CONDITION: $condition
FIX: PROPAGATE, LINT-GUARD
TRIGGER: Invalid $name
HIDDEN EFFECT: Overwrites $name
SITE: src/$name.py:4-5 | ${name}__
SITE QUOTE:
    except ValueError:
        return {}
END QUOTE
EOF
  if [ -n "$caller" ]; then
    cat <<EOF
CALLER: src/$caller.py:8 | \`__enter__\`
CALLER QUOTE:
    write(${caller}__())
END QUOTE
EOF
  fi
  cat <<EOF
END FINDING
CARD: Report invalid $name
FOR: $pid
## Cause
A parse failure returns empty data.
## Design
Raise the parse error.
## Done when
- An invalid $name prevents the write.
END CARD
EOF
}

# Only the CLI joins the pinned dossier, judge, handled ledger, batch card and landing records.
t_fallbacklifecycle() {
  fallback_seed
  local ta=$ST/testactions store=$ST/testactions/fallbacks/findings.json facts config state cache id out card sha
  facts=$(python3 "$SRC/tools/fallbackaudit.py" --repo "$R" --project "$(basename "$R")" --area src) || fail "fallback pre-scan"
  config=$(jq -er '.candidates[] | select(.symbol=="config__").id' <<<"$facts") || fail "no config"
  state=$(jq -er '.candidates[] | select(.symbol=="state__").id' <<<"$facts") || fail "no state"
  cache=$(jq -er '.candidates[] | select(.symbol=="cache__").id' <<<"$facts") || fail "no cache"
  : > "$STUB/ta-go"
  {
    # A byte-exact caller from another candidate must not pass.
    fallback_block "$config" config "Masks missing" state
    fallback_block "$config" config "Masks missing" config
    fallback_block "$state" state "Hides failure"
    printf 'SKIP: %s | Disposable cache\n' "$cache"
  } > "$STUB/ta-last"
  id=$(loop testaction fallback-audit --area src --model claude:m:low) || fail "start fallback audit"
  # wait_until: the background runner publishes the findings before marking the action done.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge not done"
  jq -e 'any(.skipped[]; .line > 0 and (.why | contains("CALLER"))) and (.cards | length == 2)' "$ta/$id.json" >/dev/null \
    || fail "unrelated caller accepted: $(cat "$ta/$id.json")"
  # Tag cleanup must preserve trailing underscores in both plain and quoted symbols.
  jq -e --arg p "$cache" '.skippedLedger[$p].reason == "Disposable cache" and
    .findings[0].site.symbol == "config__" and .findings[0].caller.symbol == "__enter__" and .findings[0].lintGuard and
    (.findings[1] | has("caller") | not) and .findings[1].hiddenEffect == "Overwrites state"' "$store" >/dev/null || fail "lost fallback evidence"
  loop fallback-audit dismiss "$config" --why "Policy exception" || fail "dismiss"
  jq -e '.findings[0].status == "Dismissed"' "$store" >/dev/null || fail "dismissal lost"
  loop fallback-audit restore "$config" || fail "restore"
  loop control rules testissues=off >/dev/null || fail "disable issues"
  out=$(loop fallback-audit file "$id" --batch 2>&1) || fail "batch: $out"
  card=$(jq -er '.findings[0].filedIssue' "$store") || fail "missing batch id"
  jq -e --arg c "$card" 'all(.findings[]; .status == "Filed" and .filedIssue == $c)' "$store" >/dev/null || fail "split batch"
  jq -e --arg c "$card" 'any(.cards[]; .id == $c and (.labels | index("P1")) and
    (.body | contains("Caller:") and contains("Invalid state") and (index("Overwrites state") < index("Overwrites config"))))' "$ta/cards.json" >/dev/null \
    || fail "wrong batch evidence or priority: $(cat "$ta/cards.json")"
  id=$(loop testaction fallback-audit --area src --model claude:m:low) || fail "rescan"
  # wait_until: only the finished action proves the unchanged SKIP and filed IDs cost no call.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "rescan not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "rejudged handled evidence"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card:$c, issue:0, step:"landed", time:"2026-12-17T12:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  loop fallback-audit verify "$config" || fail "verify unchanged"
  jq -e '.findings[0].status == "Still present"' "$store" >/dev/null || fail "cleared live fallback"
  printf 'def config__():\n    return json.loads(path.read_text())\n\ndef __enter__():\n    write(config__())\n' > "$R/src/config.py"
  printf 'def renamed():\n    return 1\n' > "$R/src/state.py"
  git -C "$R" commit -qam 'fix one read and rename another' || fail "commit fixes"
  loop fallback-audit verify || fail "verify batch"
  jq -e '.findings[0].status == "Verified" and .findings[1].status == "Could not verify"' "$store" >/dev/null || fail "false verification: $(cat "$store")"
}

# Skips must free both quotas before a later scan can report a clean project.
t_fallbackquotas() {
  tasetup
  seedclis
  local file fn id facts ta=$ST/testactions
  local scan=(python3 "$SRC/tools/fallbackaudit.py" --repo "$R" --project "$(basename "$R")")
  for file in {1..7}; do
    for fn in {1..5}; do
      printf 'read%s() {\n  x=$(cat state) || x=0\n  write "$x"\n}\n' "$fn"
    done > "$R/reads$file.sh"
  done
  git -C "$R" add 'reads*.sh' && git -C "$R" commit -qm 'seed quota overflow' || fail "seed reads"
  facts=$("${scan[@]}") || fail "quota pre-scan"
  jq -er '.candidates[] | "SKIP: \(.id) | Disposable cache"' <<<"$facts" > "$STUB/ta-last" || fail "no candidates"
  : > "$STUB/ta-go"
  id=$(loop testaction fallback-audit --model claude:m:low) || fail "start quota audit"
  # wait_until: the completed action records the watermark decision and the judge's skips.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "quota audit not done"
  jq -e '.watermarkHeld and (.coverage | .truncated and .suppressed.fileQuota == 6 and
    .suppressed.detectorQuota == 5)' "$ta/$id.json" >/dev/null || fail "quota overflow reported as complete"
  jq '.skippedLedger | map_values(.fingerprint)' "$ta/fallbacks/findings.json" > "$STUB/skips"
  facts=$("${scan[@]}" --exclude-fingerprints "$STUB/skips") || fail "quota rescan"
  jq -e '.handledGroups == 24 and .includedGroups == 10 and .truncated and
    any(.candidates[]; .symbol == "read5") and any(.candidates[]; .path == "reads7.sh")' <<<"$facts" >/dev/null \
    || fail "handled candidates still occupy quota places: $facts"
}

# A stop must target the audit runner and prevent it from publishing findings.
t_fallbackstop() {
  fallback_seed
  local id
  id=$(loop testaction fallback-audit --model claude:m:low) || fail "start audit"
  # wait_until: stop the running judge while the stub holds its reply.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ST/testactions/$id.json'" || fail "judge did not start"
  loop testaction fallback-audit stop "$id" || fail "stop audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ST/testactions/fallbacks/findings.json" ] || fail "stop published findings"
}
