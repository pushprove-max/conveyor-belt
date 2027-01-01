#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

# Build synthetic tokens at runtime so this test file passes privacy/check.sh.
sec_tok() { printf 'ghp_%s%s%s%s%s%s\n' A1b2C3 A1b2C3 A1b2C3 A1b2C3 A1b2C3 A1b2C3; }

sec_seed() {
  local with_cand=${1:-0} tok
  tasetup
  seedclis
  tok=$(sec_tok)
  mkdir -p "$R/app"
  cat > "$R/app/config.py" <<EOF
import os
TOKEN = "$tok"
EOF
  if [ "$with_cand" = 1 ]; then
    cat > "$R/app/cmd.py" <<'EOF'
import os
from flask import request
def run_cmd():
    os.system(request.args["cmd"])
EOF
  fi
  git -C "$R" add app && git -C "$R" commit -qm 'seed security audit fixture' || fail "seed security"
}

sec_vis() { # <public|private>
  jq -cn --arg r "example/repo" --arg v "$1" --arg a "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{repo: $r, visibility: $v, at: $a}' \
    > "$ST/privacy-visibility.json"
  git -C "$R" remote remove origin 2>/dev/null || :
  git -C "$R" remote add origin "https://github.com/example/repo.git" || fail "add origin"
}

sec_snap() {
  python3 - "$ST" "$R" "$SRC" <<'PY'
import json, os, sys
st, main, src = sys.argv[1:]
sys.path.insert(0, src)
from pylib.snapshot import heals
class F:
    healsdefault = None
    healsfixre = None
    healsfixest = None
    def __init__(self, st, main):
        self.st = st; self.cards = os.path.join(st, "cards.jsonl")
    def clock(self): return 1798718400
    def get(self, k): return None
print(json.dumps(heals.healssnap(F(st, main))))
PY
}

# A valid FINDING + CARD block for the candidate in app/cmd.py (sec_seed 1).
sec_cmd_block() { # <pair id>
  cat <<EOF
FINDING: $1
KIND: Injection
CONDITION: Anyone
FIX: SAFE-API
TRUST BOUNDARY: HTTP query argument reaches shell
DATAFLOW: request.args["cmd"] passed directly to os.system
CHECKED: No shlex.quote or allowlist found in run_cmd
IMPACT: Remote callers can execute arbitrary commands
SITE: app/cmd.py:4-4 | run_cmd
SITE QUOTE:
    os.system(request.args["cmd"])
END QUOTE
END FINDING
CARD: Replace os.system with argument list
FOR: $1
## Cause
request.args["cmd"] is passed directly to os.system.
## Design
Use subprocess.run with an argument list and validate input.
## Done when
- app/cmd.py no longer calls os.system with request.args["cmd"].
END CARD
EOF
}

# 145 judged groups and one direct secret, with a judge that gives a finding for app/cmd.py and a SKIP for each other
# pair it is asked for. $STUB/asked holds "<call> <pair id>" for each pair sent. A file named after the call changes it:
# hold-<n> waits to be stopped, fail-<n> ends with an error, spend-<n> passes the daily limit after the answer.
sec_many() {
  local n id
  sec_seed 1
  for ((n = 1; n <= 144; n++)); do
    printf 'def run_%03d():\n    os.system(request.args["c%03d"])\n' "$n" "$n"
  done > "$R/app/many.py"
  sed -i '1i import os\nfrom flask import request' "$R/app/many.py"
  git -C "$R" add app && git -C "$R" commit -qm 'many groups' || fail "commit many groups"
  id=$(python3 "$SRC/tools/securityaudit.py" --repo "$R" --project "$(basename "$R")" --area app/cmd.py | jq -er '.candidates[0].id') \
    || fail "no candidate in app/cmd.py"
  sec_cmd_block "$id" > "$STUB/finding"
  # stub: answers each pair of the dossier it is sent, which the shared claude cannot, and stops at the call a case names.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
. "$STUB/wait-poll"
n=\$((\$(cat "$STUB/calls" 2>/dev/null || echo 0) + 1)); echo "\$n" > "$STUB/calls"
cat > "$STUB/ta-prompt.\$n"
tail -n 1 "$STUB/ta-prompt.\$n" > "$STUB/dossier.\$n"
pids=\$(jq -r '.candidates[].pairIds[]' "$STUB/dossier.\$n")
sed "s/^/\$n /" <<<"\$pids" >> "$STUB/asked"
if [ -e "$STUB/hold-\$n" ]; then : > "$STUB/in-\$n"; wait_poll false; fi
if [ -e "$STUB/fail-\$n" ]; then echo 'judge broke' >&2; exit 1; fi
out=\$(while read -r p; do
  if [ "\$p" = "$id" ]; then cat "$STUB/finding"; else echo "SKIP: \$p | guarded | Checked upstream"; fi
done <<<"\$pids")
jq -cn --arg t "\$out" '{type: "assistant", message: {content: [{type: "text", text: \$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
[ ! -e "$STUB/spend-\$n" ] || cat "$STUB/spend-\$n" >> "$ST/research-spend.jsonl"
EOF
  chmod +x "$STUB/claude"
}

sec_ended() { # <id>
  # wait_until: the background action alone says when its last wave was stored and its state set.
  wait_until "case \$(tarec $1 .state) in running|queued) false ;; *) true ;; esac" \
    "cat '$ST/testactions/$1.json' '$ST/testactions/$1.err'" || fail "audit $1 did not end"
}

# The run has every one of the 145 decisions and the direct secret once, in its record and in the store.
sec_complete() { # <id>
  local ta=$ST/testactions
  jq -e '.state == "done" and .watermarkHeld == false and .coverage.candidateGroupsTotal == 145
    and .coverage.reviewedGroups == 145 and .coverage.remainingGroups == 0 and .coverage.remainingPairs == 0
    and ([.findings[] | select(.direct != true) | .pairId] + [.skipped[] | select(.fingerprint) | .pairId]
      | length == 145 and (unique | length) == 145)
    and ([.findings[] | .direct == true] | sort) == [false, true] and [.cards[].n] == [1, 2]' "$ta/$1.json" >/dev/null \
    || fail "run $1 is not complete: $(jq -c '{state, reason, coverage}' "$ta/$1.json")"
  jq -e '(.findings | length) == 2 and (.skippedLedger | length) == 144 and .watermarkSha != null' \
    "$ta/security/findings.json" >/dev/null || fail "the store does not hold each decision once"
}

# The run ended early: never done, its counts say what is left, and the watermark does not move.
sec_incomplete() { # <id> <state> <reviewed groups>
  local ta=$ST/testactions
  jq -e --arg s "$2" --argjson n "$3" '.state == $s and .watermarkHeld == true and .coverage.resumable == true
    and .coverage.reviewedGroups == $n and .coverage.remainingGroups == 145 - $n and .coverage.incompleteReason != null' \
    "$ta/$1.json" >/dev/null || fail "run $1 is not incomplete ($2, $3 reviewed): $(jq -c '{state, reason, watermarkHeld, coverage}' "$ta/$1.json")"
  jq -e '.watermarkSha == null' "$ta/security/findings.json" >/dev/null || fail "incomplete run $1 advanced the watermark"
}

# Bug it catches: the Security audit stopped at its third batch and left the other eligible groups with no review.
t_securityallgroups() {
  sec_many
  local id n
  id=$(loop testaction security-audit --model claude:m:low) || fail "start audit"
  sec_ended "$id"
  sec_complete "$id"
  [ "$(cut -d' ' -f1 "$STUB/asked" | uniq -c | awk '{print $1}' | xargs)" = "40 40 40 25" ] \
    && [ "$(cut -d' ' -f2 "$STUB/asked" | sort -u | wc -l)" = 145 ] || fail "groups were not each sent once: $(cut -d' ' -f1 "$STUB/asked" | uniq -c)"
  for n in 1 2 3 4; do
    [ "$(wc -c < "$STUB/dossier.$n")" -le 131072 ] || fail "request $n is over 128 KiB"
  done
}

# Bug it catches: a stopped Security audit reported complete, or a continued one sent decided groups to the judge again,
# or lost or repeated an earlier finding or charge. Each run continues the last: cancelled, judge failed, daily limit, done.
t_securityresume() {
  sec_many
  local cancelled broken limited id ta=$ST/testactions
  : > "$STUB/hold-3"; : > "$STUB/fail-4"
  jq -cn '{time: "2026-12-28T12:00:00Z", step: {step: "judge", time: "2026-12-28T12:00:00Z", model: "m", cli: "claude",
    effort: "medium", sec: 1, usage: {input: 1, write: 0, write1h: 0, read: 0, output: 1}}, usd: 2}' > "$STUB/spend-5"
  cancelled=$(loop testaction security-audit --model claude:m:low) || fail "start first run"
  # wait_until: two waves are stored once the third request is with the judge.
  wait_until "[ -e '$STUB/in-3' ]" "cat '$ta/$cancelled.json'" || fail "the third wave did not start"
  loop testaction security-audit stop "$cancelled" >/dev/null || fail "stop first run"
  sec_ended "$cancelled"
  sec_incomplete "$cancelled" stopped 80
  broken=$(loop testaction security-audit --model claude:m:low) || fail "start second run"
  sec_ended "$broken"
  sec_incomplete "$broken" failed 80
  loop control rules dayusd=1 >/dev/null || fail "set daily limit"
  limited=$(CONVEYOR_NOW=1798459200 loop testaction security-audit --model claude:m:low) || fail "start third run"
  sec_ended "$limited"
  sec_incomplete "$limited" failed 120
  [[ $(tarec "$limited" .reason) == *"spending limit"* ]] || fail "wrong reason: $(tarec "$limited" .reason)"
  id=$(loop testaction security-audit --model claude:m:low) || fail "start last run"
  sec_ended "$id"
  sec_complete "$id"
  [ "$(tarec "$broken" .resumedFrom) $(tarec "$id" .resumedFrom)" = "$cancelled $limited" ] || fail "a run did not name the one it continues"
  [ "$(grep -c '^[56] ' "$STUB/asked")" = 65 ] && [ "$(grep '^[1256] ' "$STUB/asked" | cut -d' ' -f2 | sort -u | wc -l)" = 145 ] \
    || fail "a continued run sent decided groups again: $(cut -d' ' -f1 "$STUB/asked" | uniq -c)"
  [ "$(cat "$STUB/calls")" = 6 ] && jq -se 'map(select(.step.of == "security-audit")) | length == 6' "$ST/testactions-spend.jsonl" >/dev/null \
    || fail "six requests were not charged once each: $(cat "$STUB/calls") $(cat "$ST/testactions-spend.jsonl")"
}

# Bug it catches: bcount == 0 skipped storing direct exposed-secret findings, made a model call, leaked the raw token,
# or dropped DB URI direct findings via pitfallnamed() matching "]@<host>" as an @handle.
t_securitydirect() {
  local tok dbpw id ta store snap cardfile
  tok=$(sec_tok)
  dbpw='Sup3rS3cretPw'
  sec_seed 0
  printf 'DB_URL = "postgres://admin:%s@db.example.com/app"\n' "$dbpw" >> "$R/app/config.py"
  git -C "$R" add app && git -C "$R" commit -qm 'add db uri secret' || fail "commit db uri"
  ta=$ST/testactions store=$ST/testactions/security/findings.json
  : > "$STUB/ta-go"
  id=$(loop testaction security-audit --model claude:m:low) || fail "start direct security audit"
  # wait_until: wait for the background zero-LLM scan to persist direct findings and finish.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "direct audit not done"
  [ ! -s "$STUB/ta-args" ] || fail "expected 0 model calls when bcount == 0, got: $(cat "$STUB/ta-args")"
  jq -e '.modelSkipped == true and (.findings | length == 2) and all(.findings[]; .direct == true and .cwe == "CWE-798") and (.cards | length == 2) and (.skipped | length == 0)' \
    "$ta/$id.json" >/dev/null || fail "missing direct findings or DB URI dropped on action record: $(cat "$ta/$id.json")"
  ! grep -rqF "$tok" "$ta/$id.json" "$ta/security" "$ta/$id.txt" || fail "raw token leaked in direct audit state"
  ! grep -rqF "$dbpw" "$ta/$id.json" "$ta/security" "$ta/$id.txt" || fail "raw db password leaked in direct audit state"
  jq -e '(.findings | length == 2) and all(.findings[]; .status == "Open") and any(.findings[]; .site.quote | contains("[REDACTED:github-token:")) and any(.findings[]; .site.quote | contains("[REDACTED:db-password:"))' \
    "$store" >/dev/null || fail "direct findings not stored redacted: $(cat "$store")"
  snap=$(sec_snap) || fail "snapshot failed"
  ! grep -qF "$tok" <<<"$snap" || fail "raw token leaked in snapshot"
  ! grep -qF "$dbpw" <<<"$snap" || fail "raw db password leaked in snapshot"
  jq -e '.security.open | length == 2' <<<"$snap" >/dev/null || fail "snapshot missing security.open: $snap"
  cardfile=$T/$CASE/card.txt
  jq -r '.cards[] | .title + "\n\n" + .body' "$ta/$id.json" > "$cardfile"
  bash "$SRC/privacy/check.sh" "$cardfile" || fail "redacted direct cards failed privacy/check.sh"
}

# Bug it catches: raw token entered batch-*.json, judge worktree, snapshots, or cards, or verify missed rotation note.
t_securityjudge() {
  local tok id ta store facts cmd_id sec_id sha snap cardfile
  tok=$(sec_tok)
  sec_seed 1
  ta=$ST/testactions store=$ST/testactions/security/findings.json
  # Override claude stub to record whether the raw token is visible in the judge worktree.
  # stub: records worktree redaction status while returning a valid judged finding for the non-secret candidate.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STUB/ta-args"; cat > "$STUB/ta-prompt.\$\$"
if grep -rqF "$tok" . 2>/dev/null; then echo "LEAKED" > "$STUB/wt-leak"; else echo "CLEAN" > "$STUB/wt-leak"; fi
jq -cn --rawfile t "$STUB/ta-last" '{type: "assistant", message: {content: [{type: "text", text: \$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  facts=$(python3 "$SRC/tools/securityaudit.py" --repo "$R" --project "$(basename "$R")") || fail "pre-scan"
  cmd_id=$(jq -er '.candidates[] | select(.detector=="untrusted-command").id' <<<"$facts") || fail "no untrusted-command"
  sec_id=$(jq -er '.direct[] | select(.detector=="exposed-secret").pairId' <<<"$facts") || fail "no exposed-secret"
  sec_cmd_block "$cmd_id" > "$STUB/ta-last"
  id=$(loop testaction security-audit --model claude:m:low) || fail "start judge security audit"
  # wait_until: wait for the background judge wave to finish and merge direct + judged findings.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge audit not done"
  [ "$(cat "$STUB/wt-leak" 2>/dev/null)" = CLEAN ] || fail "raw token leaked into judge worktree"
  ! grep -rqF "$tok" "$ta/security/$id.batches" "$ta/security/$id.facts" "$ta/$id.json" "$store" "$STUB"/ta-prompt.* \
    || fail "raw token leaked in dossiers, prompt, record, or store"
  jq -e --arg s "$sec_id" --arg c "$cmd_id" '
    (.findings | length == 2) and
    any(.findings[]; .pairId == $s and .direct == true and .cwe == "CWE-798") and
    any(.findings[]; .pairId == $c and (.direct // false) == false and .cwe == "CWE-78")' "$store" >/dev/null \
    || fail "store missing direct/judged finding or scanner cwe: $(cat "$store")"
  snap=$(sec_snap) || fail "snapshot failed"
  ! grep -qF "$tok" <<<"$snap" || fail "raw token leaked in snapshot"
  cardfile=$T/$CASE/judge-card.txt
  jq -r '.cards[] | .title + "\n\n" + .body' "$ta/$id.json" > "$cardfile"
  bash "$SRC/privacy/check.sh" "$cardfile" || fail "security cards failed privacy/check.sh"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg s "$sha" --arg p "$sec_id" '
    {card: "c-sec", issue: 0, step: "landed", time: "2026-12-31T12:00:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  jq -c --arg p "$sec_id" --arg s "$sha" '.findings |= map(if .pairId == $p then .status = "Landed" | .landedSha = $s else . end)' "$store" > "$store.tmp" && mv "$store.tmp" "$store"
  printf 'import os\nTOKEN = os.environ["TOKEN"]\n' > "$R/app/config.py"
  git -C "$R" commit -qam 'remove hardcoded secret' || fail "commit fix"
  loop security-audit verify "$sec_id" || fail "verify secret"
  jq -e --arg p "$sec_id" 'any(.findings[]; .pairId == $p and .status == "Verified" and (.verifyReason | ascii_downcase | contains("rotate")))' "$store" >/dev/null \
    || fail "verified secret missing rotation note: $(cat "$store")"
}

# Bug it catches: public repo filed a GitHub issue for security-audit (0-day disclosure) or forced held on,
# or private repo stopped filing normal GitHub issues.
t_securityfiling() {
  local id ta store out snap
  sec_seed 0
  ta=$ST/testactions store=$ST/testactions/security/findings.json
  sec_vis public
  loop control rules testissues=on >/dev/null || fail "enable testissues"
  # stub: counts any gh issue create calls so the test can assert zero issues on public repos and normal issues on private repos.
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/gh-calls"
if [ "$1 $2" = "repo view" ]; then echo '{"visibility":"PUBLIC"}'; exit 0; fi
if [ "$1 $2" = "issue create" ]; then echo "https://github.com/example/repo/issues/99"; exit 0; fi
exit 0
EOF
  chmod +x "$STUB/gh"
  id=$(loop testaction security-audit --model claude:m:low) || fail "start audit"
  # wait_until: wait for the direct finding card to be ready for filing.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "audit not done"
  jq -e 'all(.findings[]; (.forceHeld // false) == false) and all(.cards[]; (.forceHeld // false) == false)' "$ta/$id.json" >/dev/null \
    || fail "forceHeld should stay off: $(cat "$ta/$id.json")"
  snap=$(sec_snap) || fail "snapshot"
  jq -e '.security.repoVisibility == "public"' <<<"$snap" >/dev/null || fail "snapshot missing public repoVisibility: $snap"
  # Public repo: --queue creates a local queued card with no GitHub issue.
  out=$(loop security-audit file "$id" --queue 2>&1) || fail "public --queue failed: $out"
  ! grep -q '^issue create ' "$STUB/gh-calls" 2>/dev/null || fail "public --queue created a GitHub issue: $(cat "$STUB/gh-calls")"
  jq -e '(.cards | length == 1) and ((.cards[0].held // false) == false)' "$ta/cards.json" >/dev/null \
    || fail "public --queue did not create unheld local card: $(cat "$ta/cards.json")"
  # Reset filed state and verify public --held also creates a local held card with no GitHub issue.
  jq -c '.filed = {}' "$ta/$id.json" > "$ta/$id.json.tmp" && mv "$ta/$id.json.tmp" "$ta/$id.json"
  jq -c '.findings |= map(.status = "Open" | .filedIssue = null | .filedIssues = [])' "$store" > "$store.tmp" && mv "$store.tmp" "$store"
  out=$(loop security-audit file "$id" --held 2>&1) || fail "public --held failed: $out"
  ! grep -q '^issue create ' "$STUB/gh-calls" 2>/dev/null || fail "public --held created a GitHub issue: $(cat "$STUB/gh-calls")"
  jq -e '(.cards | length == 2) and (.cards[1].held == true)' "$ta/cards.json" >/dev/null \
    || fail "public --held did not create held local card: $(cat "$ta/cards.json")"
  # Private repo: retains normal GitHub issue filing.
  sec_vis private
  snap=$(sec_snap) || fail "snapshot private"
  jq -e '.security.repoVisibility == "private"' <<<"$snap" >/dev/null || fail "snapshot missing private repoVisibility: $snap"
  jq -c '.filed = {}' "$ta/$id.json" > "$ta/$id.json.tmp" && mv "$ta/$id.json.tmp" "$ta/$id.json"
  jq -c '.findings |= map(.status = "Open" | .filedIssue = null | .filedIssues = [])' "$store" > "$store.tmp" && mv "$store.tmp" "$store"
  out=$(loop security-audit file "$id" --queue 2>&1) || fail "private --queue failed: $out"
  grep -q '^issue create ' "$STUB/gh-calls" || fail "private repo did not create GitHub issue: $(cat "$STUB/gh-calls")"
}

# Bug it catches: direct findings persisted before judge worktree setup lost their cards when --redact-worktree failed.
t_securitywtrfail() {
  local id ta store real_py out
  sec_seed 1
  ta=$ST/testactions store=$ST/testactions/security/findings.json
  sec_vis public
  real_py=$(command -v python3) || fail "no python3"
  # stub: fail only --redact-worktree so ca_run() hits the worktree-setup error path after ca_store() persisted direct findings.
  cat > "$STUB/python3" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "--redact-worktree" ]; then echo "simulated redact failure" >&2; exit 1; fi
done
exec "$real_py" "\$@"
EOF
  chmod +x "$STUB/python3"
  : > "$STUB/ta-go"
  id=$(loop testaction security-audit --model claude:m:low) || fail "start audit"
  # wait_until: wait for the background run to fail at worktree redaction after persisting direct findings.
  wait_until "[ \"\$(tarec $id .state)\" = failed ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "audit did not fail at redact-worktree"
  rm -f "$STUB/python3"
  jq -e '(.findings | length == 1) and .findings[0].direct == true and (.cards | length == 1)' "$ta/$id.json" >/dev/null \
    || fail "failed run lost direct findings/cards: $(cat "$ta/$id.json")"
  jq -e '(.findings | length == 1) and .findings[0].status == "Open"' "$store" >/dev/null \
    || fail "store missing direct finding: $(cat "$store")"
  out=$(loop security-audit file "$id" --held 2>&1) || fail "direct finding was not fileable after redact failure: $out"
  jq -e '(.cards | length == 1) and (.cards[0].held == true)' "$ta/cards.json" >/dev/null \
    || fail "local card not created from failed run direct finding: $(cat "$ta/cards.json")"
}

# Bug it catches: codeaudit.sh missing `# closure: load` for securityaudit.py, dropping the scanner from releases.
t_securityclosure() {
  local reach unreached tool
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/securityaudit.py conveyor/tools/securityaudit_scan.py; do
    grep -qxF "$tool" <<<"$reach" || fail "closure.sh omitted $tool"
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
}
