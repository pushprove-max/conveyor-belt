#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for the generalized code-audit scanner foundation:
# - closure.sh multi-assignment # closure: load validation and traversal (and CA_TOOL reachability)
# - ca_batchplan() and ca_verifyone() span dispatch via CA_SIDES, optional CA_SIDE_LABELS, omitted null text fields,
#   and full stored finding JSON passed on stdin to witness-backed verifiers
# - ca_parse() privacy scanning across summary, trigger, hiddenEffect, impact, checked, mismatch, and effect
# - suiteplan.sh spfile() forceHeld handling on finding, descriptor, guard-audit, and unset flag
# - auditcommon.py extra_names manifest loading/quote verification and load_corpus() whole-repo text/symlink loading
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"

audit_two_groups() {
  ssot_seed_dup || fail "seed helper"
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'second group' || fail "commit second group"
}

# Never carry an open finding into a different area, judge configuration or pinned revision.
t_auditscope() {
  tasetup
  local pid id run opts ta=$ST/testactions
  pid=$(audit_two_groups) || fail "seed scope"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  : > "$STUB/ta-go"
  for run in initial area options revision; do
    opts=(--model claude:m:low)
    case $run in
      area) opts+=(--area src) ;;
      options) opts=(--model claude:m:high) ;;
      revision)
        printf '# New revision\n' >> "$R/src/b.py"
        git -C "$R" commit -qam 'change pinned revision' || fail "commit revision"
        ;;
    esac
    id=$(loop testaction ssot-audit "${opts[@]}") || fail "start $run"
    # wait_until: the background action records which decisions it used after the judge exits.
    wait_until "case \$(tarec $id .state) in running|queued) false ;; *) true ;; esac" "cat '$ta/$id.json'" || fail "finish $run"
    jq -e --arg p "$pid" '.state=="failed" and .resumedFrom==null and [.findings[].pairId]==[$p]
      and .coverage.remainingPairs==1' "$ta/$id.json" >/dev/null || fail "wrong scope for $run: $(cat "$ta/$id.json")"
  done
  [ "$(grep -lF "$pid" "$STUB"/ta-prompt.* | wc -l)" = 4 ] || fail "a different scope skipped the open pair"
}

# Two starts at the same commit and area must not pay for the same pending decision.
t_auditscopelock() {
  tasetup
  local pid first second ta=$ST/testactions
  pid=$(ssot_seed_dup) || fail "seed helper"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  first=$(loop testaction ssot-audit --model claude:m:low) || fail "start first audit"
  # wait_until: hold the first judge before its decision so a second runner sees the same pending pair.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$first.json'" || fail "first judge did not start"
  second=$(loop testaction ssot-audit --model claude:m:low) || fail "start concurrent audit"
  # wait_until: the competing runner must refuse before the first judge can publish a decision.
  wait_until "[ \"\$(tarec $second .state)\" = failed ]" "cat '$ta/$second.json'" || fail "concurrent audit not refused"
  : > "$STUB/ta-go"
  # wait_until: both actions must have ended before counting judge calls.
  wait_until "[ \"\$(tarec $first .state)\" = done ]" "cat '$ta/$first.json'" || fail "first audit did not finish"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.watermarkHeld and (.reason | contains("Cannot lock"))' \
    "$ta/$second.json" >/dev/null || fail "same scope launched twice or failed for another reason"
}

# A resumed mixed group must not send the dismissed pair or the pair already reviewed.
t_auditmixedresume() {
  tasetup
  local ta=$ST/testactions n held accepted pending id first
  mkdir -p "$R/src" "$ta/ssot"
  for n in 1 2 3; do
    printf 'RETRY_WINDOW = %s0\n' "$n" > "$R/src/limit$n.py"
  done
  git -C "$R" add src && git -C "$R" commit -qm 'three contract copies' || fail "seed contracts"
  read -r held accepted pending < <(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -er '.candidates[0].pairIds | select(length==3) | @tsv') || fail "expected three pairs"
  jq -cn --arg p "$held" '{findings:[{pairId:$p,status:"Dismissed"}]}' > "$ta/ssot/findings.json"
  : > "$STUB/ta-go"
  printf 'SKIP: %s | Reviewed\n' "$accepted" > "$STUB/ta-last"
  first=$(loop testaction ssot-audit --model claude:m:low) || fail "start mixed audit"
  # wait_until: the runner must persist the partial decision before the next start.
  wait_until "[ \"\$(tarec $first .state)\" = failed ]" "cat '$ta/$first.json'" || fail "missing pair reported complete"
  printf 'SKIP: %s | Reviewed\n' "$pending" > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --continue "$first") || fail "resume mixed audit"
  # wait_until: the final record and both prompts show what the two background judges reviewed.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json'" || fail "mixed audit did not finish"
  jq -e --arg first "$first" '.resumedFrom==$first and .coverage.submittedPairs==1 and .coverage.reviewedPairs==2 and .coverage.remainingGroups==0' \
    "$ta/$id.json" >/dev/null || fail "lost the accepted pair on resume"
  for n in "$held" "$accepted"; do
    [ "$(grep -lF "$n" "$STUB"/ta-prompt.* | wc -l)" = 1 ] || fail "resent pair $n on resume"
  done
}

audit_stop_next_launch() {
  loop control rules dayusd=1 >/dev/null || fail "set daily limit"
  id=$(CONVEYOR_NOW=1798459200 SSOT_MAX_GROUPS=1 loop testaction ssot-audit --model claude:m:low "$@") || fail "start audit"
  # wait_until: change actual spend while the first model waits at the shared fixture barrier.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$id.json'" || fail "first wave did not start"
  jq -cn --arg t "2026-12-28T12:00:00Z" '{time:$t, step:{step:"judge", time:$t, model:"m", cli:"claude",
    effort:"medium", sec:1, usage:{input:1,write:0,write1h:0,read:0,output:1}}, usd:2}' >> "$ST/research-spend.jsonl"
  : > "$STUB/ta-go"
  # wait_until: only the finished background action proves no second launch occurred.
  wait_until "case \$(tarec $id .state) in running|queued) false ;; *) true ;; esac" "cat '$ta/$id.json'" || fail "audit did not finish"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] && jq -e '.state=="failed" and (.reason|contains("spending limit"))
    and .watermarkHeld' "$ta/$id.json" >/dev/null || fail "ignored spending stop: $(cat "$ta/$id.json")"
}

# A daily limit reached during the first request must block the next launch.
t_auditspendstop() {
  tasetup
  local id ta=$ST/testactions
  audit_two_groups >/dev/null
  ssot_skip_reply "Intentional" 1 > "$STUB/ta-last"
  audit_stop_next_launch
  [ "$(tarec "$id" .coverage.remainingPairs)" = 1 ] || fail "lost the pending wave"
}

# A spending stop before the Skeptic starts must not report a model failure.
t_auditskepticstop() {
  tasetup
  local id pid ta=$ST/testactions
  pid=$(ssot_seed_dup) || fail "seed helper"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  audit_stop_next_launch --skeptic claude:sk:low
  jq -e '(.findings | length)==1 and .findings[0].corroboration==null' "$ta/$id.json" >/dev/null \
    || fail "blocked Skeptic changed the accepted finding"
  grep -q 'audit skeptic' "$ta/$id.txt" && ! grep -q 'Skeptic unavailable' "$ta/$id.txt" \
    || fail "blocked Skeptic misreported in transcript: $(cat "$ta/$id.txt")"
}

# Bug it catches: closure.sh loads() stored one declaration per variable name, overwriting earlier CA_TOOL assignments
# in codeaudit.sh and dropping guardaudit.py and fallbackaudit.py from the release closure and validation.
t_closuremultiload() {
  local c=$T/$CASE/co o=$T/$CASE/out tool unreached
  mkdir -p "$c"
  ( cd "$SRC/.." && bash conveyor/tools/closure.sh | tar -cf - -T - ) | tar -C "$c" -xf - \
    || fail "cannot copy the release set"
  unreached=$(cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) || fail "closure.sh --unreached failed"
  for tool in conveyor/tools/guardaudit.py conveyor/tools/fallbackaudit.py conveyor/tools/ssotaudit.py \
    conveyor/tools/guardaudit_scan.py conveyor/tools/fallbackaudit_scan.py; do
    ! grep -qxF "$tool" <<<"$unreached" || fail "closure.sh --unreached listed $tool"
  done
  local reach
  reach=$(cd "$SRC/.." && bash conveyor/tools/closure.sh) || fail "closure.sh failed on checkout"
  for tool in conveyor/tools/guardaudit.py conveyor/tools/fallbackaudit.py conveyor/tools/ssotaudit.py; do
    grep -qxF "$tool" <<<"$reach" || fail "release closure misses declared CA_TOOL $tool"
  done

  printf '%s\n' \
    'PART=first # closure: load' \
    'PART=second # closure: load' \
    'PART=third # closure: load' \
    '. "$(dirname "$0")/lib/$PART.sh"' >> "$c/conveyor/report.sh" || fail "append multi-load"
  for tool in first second third; do
    echo "${tool}() { :; }" > "$c/conveyor/lib/$tool.sh" || fail "write $tool.sh"
  done
  git -C "$c" init -q && git -C "$c" add -A && git -C "$c" commit -qm set || fail "init fixture repo"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed on valid multi-assignment fixture: $(cat "$o")"
  for tool in first second third; do
    grep -qxF "conveyor/lib/$tool.sh" "$o" || fail "closure.sh dropped earlier declaration $tool.sh"
  done

  git -C "$c" rm -qf conveyor/lib/first.sh || fail "remove first.sh"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with earlier target missing"
  grep -qxF 'closure: conveyor/report.sh: the declaration of PART names first, but conveyor/lib/first.sh is missing or untracked' "$o" \
    || fail "closure.sh did not report missing earlier declaration: $(cat "$o")"

  echo 'first() { :; }' > "$c/conveyor/lib/first.sh" || fail "restore first.sh"
  python3 - "$c/conveyor/report.sh" <<'PY' || fail "rewrite earlier declaration to two words"
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read()
open(p, 'w', encoding='utf-8').write(txt.replace("PART=first # closure: load", "PART='first two' # closure: load", 1))
PY
  git -C "$c" add -A || fail "stage multi-word fixture"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with invalid earlier declaration"
  grep -qxF 'closure: conveyor/report.sh: the declaration of PART must hold one name, as the load reads it as one path' "$o" \
    || fail "closure.sh did not validate earlier two-word declaration: $(cat "$o")"
}

# Bug it catches: ca_batchplan() and ca_verifyone() hardcoded .guard/.site/.canonical and .caller/.copy spans,
# printed literal "null" for missing optional text fields, or failed to pass custom side labels / full witness JSON.
t_casidesbatchverify() {
  tasetup
  tune '.labels.areaPaths = {paths: {"res/": "area:res", "leak/": "area:leak"}, other: "area:other"}' || fail "set areaPaths"
  local sha rec=$T/$CASE/rec.json plan=$T/$CASE/plan.json find=$T/$CASE/find.json tcode=$T/$CASE/code
  local out=$T/$CASE/verify.out store=$ST/testactions/custom/findings.json pid="leak-open:0123456789abcdef"
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST/testactions/custom" "$tcode/tools"
  jq -cn --arg p "$pid" --arg s "$sha" '{
    id: "abcdef012345", action: "custom-audit", state: "done", commit: $s,
    findings: [{
      pairId: $p, kind: "Resource", condition: "High", fix: "CLOSE", lintGuard: false,
      resource: {path: "res/open.py", startLine: 10, endLine: 12, symbol: "open_conn"},
      leak: {path: "leak/use.py", startLine: 4, endLine: 4, symbol: "use_conn"},
      trigger: null, hiddenEffect: "", impact: null,
      checked: "close() call", mismatch: null, effect: "socket stays open", summary: null,
      witness: {kind: "fd", token: "w-123"}
    }],
    cards: [{n: 1, pairId: $p, title: "Close connection", body: "## Cause\nUnclosed.\n## Design\nClose it.\n## Done when\n- Socket closes."}]
  }' > "$rec" || fail "write rec"
  jq -cn --arg p "$pid" '{todo: [{n: 1, wave: 1, pairId: $p, title: "Close connection", kind: "Resource", condition: "High", fix: "CLOSE", lintGuard: false,
    body: "## Cause\nUnclosed.\n## Design\nClose it.\n## Done when\n- Socket closes."}]}' > "$plan" || fail "write plan"

  fx_in '
    . "'"$SRC"'/lib/suiteplan.sh" && . "'"$SRC"'/lib/codeaudit.sh" || exit 1
    CA_ACT=custom-audit CA_SUB=custom CA_STORE=custom/findings.json CA_LOCK=custom/findings.lock
    CA_LABEL=Custom CA_TOPIC="Resource leak" CA_PRIORITY="{\"High\":1}"
    CA_SIDES="[\"resource\",\"leak\"]" CA_SIDE_LABELS="{\"resource\":\"Resource site\",\"leak\":\"Leak path\"}"
    ca_batchplan abcdef012345 "$(cat "'"$rec"'")" "$(cat "'"$plan"'")" "{\"rules\":{\"batchsize\":10}}"
  '
  [ "$RC" = 0 ] || fail "ca_batchplan failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e 'length == 1 and .[0].area == "area:res"
    and (.[0].body | contains("- Resource site: `res/open.py:10-12` (`open_conn`)"))
    and (.[0].body | contains("- Leak path: `leak/use.py:4` (`use_conn`)"))
    and (.[0].body | contains("- Checked: close() call"))
    and (.[0].body | contains("- Effect: socket stays open"))
    and (.[0].body | contains(": null") | not)
    and (.[0].body | contains("- Trigger:") | not)
    and (.[0].body | contains("- Hidden effect:") | not)
    and (.[0].body | contains("- Impact:") | not)
    and (.[0].body | contains("- Mismatch:") | not)
    and (.[0].body | contains("- Summary:") | not)' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_batchplan output wrong for CA_SIDES/CA_SIDE_LABELS/null fields: $(cat "$T/$CASE/run.out")"

  # Empty CA_SIDE_LABELS falls back to capitalized side keys.
  fx_in '
    . "'"$SRC"'/lib/suiteplan.sh" && . "'"$SRC"'/lib/codeaudit.sh" || exit 1
    CA_ACT=custom-audit CA_SUB=custom CA_STORE=custom/findings.json CA_LOCK=custom/findings.lock
    CA_LABEL=Custom CA_TOPIC="Resource leak" CA_PRIORITY="{\"High\":1}"
    CA_SIDES="[\"resource\",\"leak\"]" CA_SIDE_LABELS="{}"
    ca_batchplan abcdef012345 "$(cat "'"$rec"'")" "$(cat "'"$plan"'")" "{\"rules\":{\"batchsize\":10}}"
  '
  [ "$RC" = 0 ] && jq -e '.[0].body | contains("- Resource: `res/open.py:10-12` (`open_conn`)") and contains("- Leak: `leak/use.py:4` (`use_conn`)")' \
    "$T/$CASE/run.out" >/dev/null || fail "default capitalized side labels failed: $(cat "$T/$CASE/run.out")"

  # Witness-backed verifier receives CA_SIDES paths/symbols on argv and full stored finding JSON on stdin.
  cat > "$tcode/tools/witness_tool.py" <<'PY'
import json, sys
out_path = sys.argv[0].rsplit('/', 1)[0] + '/captured.json'
payload = json.load(sys.stdin)
open(out_path, 'w', encoding='utf-8').write(json.dumps({'argv': sys.argv[1:], 'stdin': payload}))
print(json.dumps({'status': 'Verified', 'reason': 'witness ok'}))
PY
  jq -cn --arg p "$pid" --arg s "$sha" '{
    pairId: $p, status: "Landed", landedSha: $s, area: null,
    resource: {path: "res/open.py", startLine: 10, endLine: 12, symbol: "open_conn"},
    leak: {path: "leak/use.py", startLine: 4, endLine: 4, symbol: "use_conn"},
    witness: {kind: "fd", token: "w-123"}
  }' > "$find" || fail "write finding"
  jq -cn --slurpfile f "$find" '{version:1,watermarkSha:null,lastScanId:null,lastScanAt:null,lastCoverage:null,findings:$f}' > "$store" || fail "write store"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" || exit 1
    oldcode=$CODE; CODE="'"$tcode"'"
    CA_ACT=custom-audit CA_SUB=custom CA_STORE=custom/findings.json CA_LOCK=custom/findings.lock
    CA_LABEL=Custom CA_TOOL=witness_tool.py CA_SIDES="[\"resource\",\"leak\"]"
    ca_verifyone "$(cat "'"$find"'")" "'"$sha"'"
    rc=$?; CODE=$oldcode; exit "$rc"
  '
  [ "$RC" = 0 ] || fail "ca_verifyone failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e --arg p "$pid" '
    (.argv | index("--canonical-path") as $i | .[$i+1] == "res/open.py")
    and (.argv | index("--copy-path") as $i | .[$i+1] == "leak/use.py")
    and (.argv | index("--canonical-symbol=open_conn") != null)
    and (.argv | index("--copy-symbol=use_conn") != null)
    and .stdin.pairId == $p
    and .stdin.witness.token == "w-123"' "$tcode/tools/captured.json" >/dev/null \
    || fail "ca_verifyone passed wrong argv or stdin: $(cat "$tcode/tools/captured.json")"
  jq -e '.findings[0].status == "Verified"' "$store" >/dev/null || fail "store not updated to Verified"
}

# Bug it catches: ca_parse() only privacy-checked summary, trigger, hiddenEffect, and impact, letting private values
# in checked, mismatch, or effect slip into stored findings and filed cards.
t_caparseprivacy() {
  tasetup
  local tcode=$T/$CASE/code dossier=$T/$CASE/dossier.json txt=$T/$CASE/reply.txt sha
  local fields=(summary trigger hiddenEffect impact checked mismatch effect) f pids='[]' i=0
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$tcode/tools"
  ln -s "$SRC/lib" "$tcode/lib" || fail "cannot link the audit rules"
  cat > "$tcode/tools/privcheck.py" <<'PY'
import json, sys
fields = ['summary', 'trigger', 'hiddenEffect', 'impact', 'checked', 'mismatch', 'effect']
findings, cards = [], []
for i, fld in enumerate(fields, 1):
    pid = f'priv-{i:016x}'
    f = {'line': i, 'pairId': pid, 'kind': 'K', 'condition': 'C', 'fix': 'F', 'lintGuard': False}
    for k in fields:
        f[k] = 'private owner@example.com leak' if k == fld else 'clean text'
    findings.append(f)
    cards.append({'n': i, 'line': i, 'title': f'Card {i}', 'pairId': pid, 'body': '## Cause\nX\n## Design\nY\n## Done when\n- Z.'})
clean = 'priv-0000000000000099'
cf = {'line': 8, 'pairId': clean, 'kind': 'K', 'condition': 'C', 'fix': 'F', 'lintGuard': False}
for k in fields:
    cf[k] = 'clean text'
findings.append(cf)
cards.append({'n': 8, 'line': 8, 'title': 'Clean card', 'pairId': clean, 'body': '## Cause\nX\n## Design\nY\n## Done when\n- Z.'})
print(json.dumps({'findings': findings, 'cards': cards, 'skipped': []}))
PY
  echo '{"candidates":[]}' > "$dossier"
  : > "$txt"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" || exit 1
    oldcode=$CODE; CODE="'"$tcode"'"
    CA_ACT=custom-audit CA_SUB=custom CA_STORE=custom/findings.json CA_LOCK=custom/findings.lock
    CA_LABEL=Custom CA_TOOL=privcheck.py
    ca_parse "'"$txt"'" "$(jq -cn --arg s "'"$sha"'" "{id:\"abcdef012345\",commit:\$s}")" "'"$dossier"'"
    rc=$?; CODE=$oldcode; exit "$rc"
  '
  [ "$RC" = 0 ] || fail "ca_parse failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e '([.findings[].pairId] == ["priv-0000000000000099"])
    and ([.cards[].pairId] == ["priv-0000000000000099"])
    and (.skipped | length == 7)
    and all(.skipped[]; (.why | contains("email") or contains("private") or contains("owner@example.com")))' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_parse missed a privacy leak in one of the 7 text fields: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: spfile() only honored forceHeld for guard-audit cards, letting forceHeld: true on a finding record
# or scanner descriptor queue without owner review.
t_forceheldfiling() {
  tasetup; seedclis
  loop control rules testissues=off >/dev/null || fail "disable issues"
  local ta=$ST/testactions sha gpid="guard-blocks-feature:0123456789abcdef"
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ta/custom" "$ta/guards"
  mkrec() { # <id> <action> <pairId> <cardHeld: json> <findingHeld: json>
    jq -cn --arg id "$1" --arg a "$2" --arg s "$sha" --arg p "$3" --argjson ch "$4" --argjson fh "$5" '{
      id: $id, action: $a, state: "done", commit: $s, area: null, filed: {},
      findings: [{pairId: $p, kind: "K", condition: "Breaks feature", fix: "RELAX-GUARD", lintGuard: false} + $fh],
      cards: [{n: 1, pairId: $p, title: ("Fix " + $id), condition: "Breaks feature", fix: "RELAX-GUARD",
        body: "## Cause\nC\n## Design\nD\n## Done when\n- Works."} + $ch]
    }' > "$ta/$1.json" || fail "write record $1"
  }
  runfile() { # <act> <id> <descHeld> <extra args...>
    local act=$1 id=$2 dh=$3; shift 3
    fx_in '
      . "'"$SRC"'/lib/suiteplan.sh" && . "'"$SRC"'/lib/codeaudit.sh" || exit 1
      if [ "'"$act"'" = custom-audit ]; then
        eval "$(declare -f ca_spec | sed "1s/ca_spec/_orig_ca_spec/")"
        ca_spec() {
          if [ "${1:-}" = custom-audit ]; then
            CA_ACT=custom-audit CA_SUB=custom CA_STORE=custom/findings.json CA_LOCK=custom/findings.lock
            CA_PAIRRX="^custom-test:[0-9a-f]{16}$" CA_TOOL=none.py CA_LABEL=Custom CA_TOPIC=Custom
            CA_PRIORITY="{\"Breaks feature\":1}" CA_SIDES="[\"guard\",\"conflict\"]" CA_SIDE_LABELS="{}"
            CA_FORCE_HELD='"$dh"'
            return 0
          fi
          _orig_ca_spec "$@"
        }
      fi
      spact="'"$act"'" spfile file "'"$id"'" '"$*"'
    '
  }

  # 1. forceHeld: true on the finding only (not the card) refuses --queue and holds without --queue.
  mkrec aaaaaaaaaaa1 custom-audit "custom-test:0000000000000001" '{}' '{"forceHeld":true}'
  runfile custom-audit aaaaaaaaaaa1 false --queue
  [ "$RC" = 2 ] && grep -Fq 'needs owner review. File it with --held instead of --queue' "$T/$CASE/run.out" \
    || fail "finding forceHeld did not refuse --queue ($RC): $(cat "$T/$CASE/run.out")"
  runfile custom-audit aaaaaaaaaaa1 false
  [ "$RC" = 0 ] && jq -e 'any(.cards[]; .title == "Fix aaaaaaaaaaa1" and .held == true)' "$ta/cards.json" >/dev/null \
    || fail "finding forceHeld did not hold filed card: $(cat "$ta/cards.json")"

  # 2. CA_FORCE_HELD=true on descriptor refuses --queue and holds without --queue even when finding/card omit forceHeld.
  mkrec aaaaaaaaaaa2 custom-audit "custom-test:0000000000000002" '{}' '{}'
  runfile custom-audit aaaaaaaaaaa2 true --queue
  [ "$RC" = 2 ] && grep -Fq 'needs owner review. File it with --held instead of --queue' "$T/$CASE/run.out" \
    || fail "descriptor CA_FORCE_HELD did not refuse --queue ($RC): $(cat "$T/$CASE/run.out")"
  runfile custom-audit aaaaaaaaaaa2 true
  [ "$RC" = 0 ] && jq -e 'any(.cards[]; .title == "Fix aaaaaaaaaaa2" and .held == true)' "$ta/cards.json" >/dev/null \
    || fail "descriptor CA_FORCE_HELD did not hold filed card: $(cat "$ta/cards.json")"

  # 3. Unset forceHeld preserves normal File and File & queue behavior.
  mkrec aaaaaaaaaaa3 custom-audit "custom-test:0000000000000003" '{}' '{}'
  runfile custom-audit aaaaaaaaaaa3 false --queue
  [ "$RC" = 0 ] && jq -e 'any(.cards[]; .title == "Fix aaaaaaaaaaa3" and (.held // false) == false)' "$ta/cards.json" >/dev/null \
    || fail "unset forceHeld broke --queue ($RC): $(cat "$T/$CASE/run.out") $(cat "$ta/cards.json")"
  mkrec aaaaaaaaaaa4 custom-audit "custom-test:0000000000000004" '{}' '{}'
  runfile custom-audit aaaaaaaaaaa4 false
  [ "$RC" = 0 ] && jq -e 'any(.cards[]; .title == "Fix aaaaaaaaaaa4" and (.held // false) == false)' "$ta/cards.json" >/dev/null \
    || fail "unset forceHeld unexpectedly held normal File: $(cat "$ta/cards.json")"

  # 4. guard-audit keeps its exact held refusal message and held behavior.
  mkrec aaaaaaaaaaa5 guard-audit "$gpid" '{"forceHeld":true}' '{"forceHeld":true}'
  runfile guard-audit aaaaaaaaaaa5 false --queue
  [ "$RC" = 2 ] && grep -Fq 'a selected guard change needs owner review. File it with --held instead of --queue' "$T/$CASE/run.out" \
    || fail "guard-audit lost held refusal ($RC): $(cat "$T/$CASE/run.out")"
  runfile guard-audit aaaaaaaaaaa5 false
  [ "$RC" = 0 ] && jq -e 'any(.cards[]; .title == "Fix aaaaaaaaaaa5" and .held == true)' "$ta/cards.json" >/dev/null \
    || fail "guard-audit did not hold filed card: $(cat "$ta/cards.json")"
}

# Bug it catches: auditcommon.py could not load/quote-verify named extensionless/dotfile manifests without admitting
# all empty extensions, and load_files() omitted tests, configs, docs, workflows, fixtures, and symlink targets needed
# by whole-repo scanners before --area filtering.
t_auditcommoncorpus() {
  local repo=$T/$CASE/repo
  python3 - "$SRC/tools" "$repo" <<'PY' || fail "auditcommon corpus check failed"
import json, os, re, subprocess, sys, tempfile
tools, repo = sys.argv[1:]
sys.path.insert(0, tools)
import auditcommon as ac
import ssotaudit_gate as gate

env = {**os.environ, 'GIT_AUTHOR_NAME': 'T', 'GIT_AUTHOR_EMAIL': 't@example.com',
       'GIT_COMMITTER_NAME': 'T', 'GIT_COMMITTER_EMAIL': 't@example.com', 'LC_ALL': 'C'}
def git(*args):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, env=env, check=True)
    return r.stdout.decode('utf-8').strip()

os.makedirs(repo, exist_ok=True)
git('init', '-q')
files = {
    'src/app.py': 'def run():\n    return 1\n',
    'other/real.py': 'TARGET = 2\n',
    'Dockerfile': 'FROM alpine:3.20\nRUN echo ok\n',
    'Makefile': 'all:\n\techo hi\n',
    'Procfile': 'web: python3 app.py\n',
    '.env': 'PORT=8080\n',
    '.env.example': 'PORT=3000\n',
    '.env.template': 'PORT=4000\n',
    'NOTES': 'plain extensionless note\n',
    'tests/test_app.py': 'def test_run(): assert True\n',
    'config/settings.yaml': 'timeout: 5\n',
    'docs/guide.md': '# Guide\nUse run()\n',
    'README.md': '# Root doc\n',
    '.github/workflows/ci.yml': 'name: ci\n',
    'fixtures/sample.json': '{"ok": true}\n',
    'fixtures/helper.py': 'HELPER = 1\n',
    'node_modules/pkg/index.js': 'export const v = 1;\n',
    'gen/types.pb.go': 'package gen\n',
    'assets/icon.png': b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR',
}
for rel, data in files.items():
    full = os.path.join(repo, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    mode = 'wb' if isinstance(data, bytes) else 'w'
    with open(full, mode) as fh:
        fh.write(data)
os.makedirs(os.path.join(repo, 'bin'), exist_ok=True)
with open(os.path.join(repo, 'bin/perl-tool'), 'w') as fh:
    fh.write('#!/usr/bin/env perl\nprint "hi\\n";\n')
os.chmod(os.path.join(repo, 'bin/perl-tool'), 0o755)
os.symlink('../other/real.py', os.path.join(repo, 'bin/target-link'))
git('add', '-A')
git('commit', '-qm', 'seed corpus')
sha = git('rev-parse', 'HEAD')

manifests = frozenset({'Dockerfile', 'Makefile', 'Procfile', '.env', '.env.example', '.env.template'})
# Default loading excludes all extensionless/dotfile manifests and NOTES.
dflt, _ = ac.load_files(repo, sha, None)
dpaths = {f.path for f in dflt}
assert 'src/app.py' in dpaths
for p in ('Dockerfile', 'Makefile', 'Procfile', '.env', '.env.example', '.env.template', 'NOTES'):
    assert p not in dpaths, f'default load_files unexpectedly loaded {p}'
    assert ac.skip_reason_path(p, '100644') == 'nonSource'
    assert ac.detect_lang(p, 'FROM x\n') is None

# extra_names loads named manifests case-insensitively while still excluding NOTES.
named, _ = ac.load_files(repo, sha, None, extra_names=manifests)
npaths = {f.path for f in named}
for p in manifests:
    assert p in npaths, f'extra_names failed to load {p}'
    assert ac.skip_reason_path(p.upper(), '100644', extra_names=manifests) is None
    assert ac.detect_lang(p.upper(), 'X=1\n', extra_names=manifests) is not None
assert 'NOTES' not in npaths, 'extra_names must not accept arbitrary empty extensions'
assert ac.skip_reason_path('NOTES', '100644', extra_names=manifests) == 'nonSource'

# _verify_quote and check_judge_output honor AuditSpec.extra_names.
entries, blobs = ac._load_pinned_blobs(repo, sha, {'Dockerfile'})
loc = {'path': 'Dockerfile', 'startLine': 1, 'endLine': 1, 'quote': 'FROM alpine:3.20'}
err, prod_default = ac._verify_quote('site', loc, entries, blobs)
assert err is None and prod_default is False
err, prod_named = ac._verify_quote('site', loc, entries, blobs, extra_names=manifests)
assert err is None and prod_named is True

pid = 'manifest-check:0123456789abcdef'
spec = ac.AuditSpec(
    name='manifest', pair_id_re=re.compile(r'^manifest-check:[0-9a-f]{16}$'),
    kinds=frozenset({'Config'}), conditions=frozenset({'Drift'}),
    fix_re=re.compile(r'^(FIX)$'), fix_description='FIX',
    primary='SITE', text_fields=(('SUMMARY', 'summary'),), extra_names=manifests,
)
with tempfile.TemporaryDirectory() as td:
    dp, tp = os.path.join(td, 'd.json'), os.path.join(td, 't.txt')
    open(dp, 'w').write(json.dumps({'sha': sha, 'candidates': [{
        'id': pid, 'kind': 'Config', 'key': 'FROM', 'pairIds': [pid],
        'locations': [{'path': 'Dockerfile', 'line': 1, 'endLine': 1, 'symbol': 'FROM'}],
    }]}))
    open(tp, 'w').write(
        f'FINDING: {pid}\nKIND: Config\nCONDITION: Drift\nFIX: FIX\nSUMMARY: Base image\n'
        'SITE: Dockerfile:1 | FROM\nSITE QUOTE:\nFROM alpine:3.20\nEND QUOTE\nEND FINDING\n'
        f'CARD: Check Dockerfile\nFOR: {pid}\n## Cause\nC\n## Design\nD\n## Done when\n- Fixed.\nEND CARD\n'
    )
    res = json.loads(gate.check_judge_output(repo, sha, dp, tp, spec=spec, bind=lambda *a: None))
    assert len(res['findings']) == 1 and res['skipped'] == [], res

# load_corpus returns tracked text blobs across areas plus symlink target text, skipping vendored/generated/binary,
# and marks production=True only when load_files() and _verify_quote() treat the path as production source.
corpus, skipped = ac.load_corpus(repo, sha, extra_names=manifests)
by_path = {f.path: f for f in corpus}
for p in ('src/app.py', 'other/real.py', 'tests/test_app.py', 'config/settings.yaml',
          'docs/guide.md', 'README.md', '.github/workflows/ci.yml', 'fixtures/sample.json',
          'fixtures/helper.py', 'NOTES', 'Dockerfile', 'bin/perl-tool', 'bin/target-link'):
    assert p in by_path, f'load_corpus missed {p}'
assert by_path['bin/target-link'].lang == 'symlink'
assert by_path['bin/target-link'].text == '../other/real.py'
assert by_path['Dockerfile'].lang == 'dockerfile'
assert by_path['src/app.py'].production is True
assert by_path['Dockerfile'].production is True
for p in ('tests/test_app.py', 'docs/guide.md', 'README.md', 'fixtures/sample.json',
          'fixtures/helper.py', 'config/settings.yaml', '.github/workflows/ci.yml',
          'NOTES', 'bin/perl-tool', 'bin/target-link'):
    assert by_path[p].production is False, f'load_corpus marked non-prod {p} as production'
for p in ('node_modules/pkg/index.js', 'gen/types.pb.go', 'assets/icon.png'):
    assert p not in by_path, f'load_corpus included skipped file {p}'
assert skipped['vendored'] >= 1 and skipped['generated'] >= 1 and skipped['binary'] >= 1
corpus_default, _ = ac.load_corpus(repo, sha)
assert {f.path: f for f in corpus_default}['Dockerfile'].production is False
PY
}
