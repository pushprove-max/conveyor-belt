#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases for push.ci (lib/ci.sh, lib/push.sh, commands/release-prep.sh, lib/control.sh, doctor):
# legacy vs explicit tracker packs, control push-ci override and caller guards, release-prep red/pending,
# release refusal on pending/red/missing/unavailable, identical-tree landing parent fallback,
# release-run skip vs anyway, and doctor flagging unsupported/disabled forges.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/cirepair.sh"

# Bug caught: gating CI reads on _push_use_forge skipped remote checks for legacy packs without a tracker block.
t_pushcilegacy() {
  local out
  setup '[]'; pci_stubs
  tune 'del(.tracker) | .push.ci = ["Gate"]'
  pci_set default green
  out=$(la_eng eval 'cicheck "$(git -C "$R" rev-parse HEAD)"') || fail "legacy cicheck failed: $out"
  [ "$(jq -r .state <<<"$out")" = green ] && [ -s "$STUB/ci-calls" ] \
    || fail "legacy pack did not call forge.ci_state: $out"
  : > "$STUB/ci-calls"
  tune '.tracker = {"type":"github","repo":"o/r"}'
  out=$(la_eng eval 'cicheck "$(git -C "$R" rev-parse HEAD)"') || fail "explicit tracker cicheck failed: $out"
  [ "$(jq -r .state <<<"$out")" = green ] && [ -s "$STUB/ci-calls" ] \
    || fail "explicit tracker pack did not call forge.ci_state: $out"
}

# Bug caught: control push-ci failed to persist, allowed card/Foreman callers, leaked into presets, or failed to bypass CI on off.
t_pushcicontrol() {
  local out rc
  cutsetup 'exit 0'; pci_stubs
  # Refuses `on` when pack has no push.ci.
  out=$(loop control push-ci on 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'push.ci' <<<"$out" || fail "control push-ci on without push.ci should exit 2: rc=$rc $out"
  tune '.push.ci = ["Gate"]'
  # Refuses card-session and Foreman callers.
  out=$(CONVEYOR_CARD=c1 loop control push-ci off 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "control push-ci allowed card session: rc=$rc $out"
  out=$(CONVEYOR_FOREMAN=1 loop control push-ci off 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "control push-ci allowed Foreman: rc=$rc $out"
  # Bug caught: checking only CONVEYOR_FOREMAN=1 let a marked /conveyor-belt:foreman session turn remote CI off.
  mkdir -p "$ST/foreman" && printf '%s\n' 'foreman-sid' > "$ST/foreman/session"
  out=$( (unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR; CLAUDE_CODE_SESSION_ID=foreman-sid loop control push-ci off) 2>&1); rc=$?
  rm -f "$ST/foreman/session"
  [ "$rc" = 2 ] && [ "$(loop control | jq -r .pushCi)" = null ] \
    || fail "control push-ci allowed marked Foreman session: rc=$rc $out"
  # Persists off / on / default and excludes pushCi from PRESETTOP.
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  [ "$(loop control | jq -r .pushCi)" = false ] || fail "pushCi not false"
  la_eng eval '. "$HERE/lib/preset.sh" && jq -e "index(\"pushCi\") == null" <<<"$PRESETTOP" >/dev/null' || fail "pushCi must stay out of PRESETTOP"
  # With push-ci off and red CI, release succeeds 100% locally without calling check-runs.
  pci_set default red
  out=$(loop release 1.1.0 2>&1) || fail "release with control push-ci off failed: $out"
  [ ! -s "$STUB/ci-calls" ] || fail "control push-ci off still queried remote check-runs: $(cat "$STUB/ci-calls")"
  loop control push-ci on >/dev/null && [ "$(loop control | jq -r .pushCi)" = true ] || fail "control push-ci on failed"
  loop control push-ci default >/dev/null && [ "$(loop control | jq -r .pushCi)" = null ] || fail "control push-ci default failed"
}

# Bug caught: non-idle release-prep ran relsuite on red CI, or stopped instead of notifying on pending CI.
t_pushciprep() {
  local out rc
  relsetup 'exit 0'; pci_stubs
  tune '.push.ci = ["Gate"]'
  pci_set "$O" red https://github.com/o/r/runs/11
  out=$(CONVEYOR_GITHUB=$T/$CASE loop release-prep 1.1.0 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$STUB/full-at" ] && grep -qF 'Gate' <<<"$out" \
    || fail "release-prep did not refuse red CI before suite: rc=$rc $out"
  pci_set "$O" pending https://github.com/o/r/runs/22
  out=$(CONVEYOR_GITHUB=$T/$CASE CONVEYOR_RELEASE_FULL=1 loop release-prep 1.1.0 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$STUB/full-at" ] && grep -qF 'https://github.com/o/r/runs/22' <<<"$out" \
    || fail "full release-run did not refuse pending CI before suite: rc=$rc $out"
  out=$(CONVEYOR_GITHUB=$T/$CASE loop release-prep 1.1.0 2>&1) || fail "release-prep did not continue on pending CI: $out"
  [ -e "$STUB/full-at" ] && grep -qF 'https://github.com/o/r/runs/22' <<<"$out" \
    || fail "release-prep skipped suite or omitted pending URL: $out"
}

# Bug caught: release ran the full test suite before checking live pending/red CI, or tagged when remote CI was not green.
t_pushcirelease() {
  local st out rc
  cutsetup 'touch "$STUB/full-at"; exit 0'; pci_stubs
  tune '.push.ci = ["Gate"]'
  printf '%s\n' '[]' > "$STUB/statuses"
  for st in pending red; do
    pci_set "$O" "$st" https://github.com/o/r/runs/33
    out=$(loop release 1.1.0 2>&1); rc=$?
    [ "$rc" = 1 ] && [ ! -e "$STUB/full-at" ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] \
      && grep -qF 'refused, nothing tagged or released:' <<<"$out" \
      && grep -qF 'https://github.com/o/r/runs/33' <<<"$out" \
      || fail "release did not refuse $st CI before suite with link: rc=$rc $out"
  done
  printf '%s\n' '[{"state":"success","context":"conveyor/release-suite"}]' > "$STUB/statuses"
  for st in pending red missing unavailable; do
    pci_set "$O" "$st" https://github.com/o/r/runs/33
    out=$(loop release 1.1.0 2>&1); rc=$?
    [ "$rc" = 1 ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] \
      && grep -qF 'refused, nothing tagged or released:' <<<"$out" \
      || fail "release did not refuse $st CI: rc=$rc $out"
    [ "$st" != missing ] || grep -qF 'add push on main' <<<"$out" \
      || fail "missing CI refusal omitted push-on-main guidance: $out"
    [ "$st" != pending ] || grep -qF 'pause picks' <<<"$out" \
      || fail "pending CI refusal omitted pause-picks guidance: $out"
  done
}

# Bug caught: identical-tree parent fallback overrode red/pending main check or accepted green when trees differed.
t_pushciparent() {
  local p2 m_diff p3 m out rc
  cutsetup 'exit 0'; pci_stubs
  tune '.push.ci = ["Gate"]'
  printf '%s\n' '[{"state":"success","context":"conveyor/release-suite"}]' > "$STUB/statuses"
  # Case 1: differing-tree merge commit (main added extra.txt before merging p2 from base).
  git -C "$R" checkout -qb conveyor/landing
  echo feat > "$R/feat.txt"; git -C "$R" add feat.txt && git -C "$R" commit -qm feat
  p2=$(git -C "$R" rev-parse HEAD)
  git -C "$R" checkout -q main
  echo extra > "$R/extra.txt"; git -C "$R" add extra.txt && git -C "$R" commit -qm extra
  git -C "$R" merge -q --no-ff -m 'Merge PR #8' "$p2"
  m_diff=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin main
  mkdir -p "$ST" && jq -cn --arg p "$p2" '{number:8,merged:"2026-01-01T00:00:00Z",merge:{result:"merged",sha:$p}}' > "$ST/landingpr.json"
  pci_set "$m_diff" missing; pci_set "$p2" green
  out=$(loop release 1.1.0 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'add push on main' <<<"$out" && ! grep -qF 'identical-tree landing parent' <<<"$out" \
    || fail "differing-tree parent green accepted via release (cireleaseparent): rc=$rc $out"
  out=$(la_eng eval "cireleasecheck '$m_diff' '$p2'" 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'add push on main' <<<"$out" && ! grep -qF 'identical-tree landing parent' <<<"$out" \
    || fail "differing-tree parent green accepted via cireleasecheck: rc=$rc $out"
  # Create a landing PR merge commit whose second parent p3 has an identical tree.
  git -C "$R" checkout -qB conveyor/landing "$m_diff"
  echo feat2 > "$R/feat2.txt"; git -C "$R" add feat2.txt && git -C "$R" commit -qm feat2
  p3=$(git -C "$R" rev-parse HEAD)
  git -C "$R" checkout -q main && git -C "$R" merge -q --no-ff -m 'Merge PR #9' "$p3"
  m=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin main
  jq -cn --arg p "$p3" '{number:9,merged:"2026-01-02T00:00:00Z",merge:{result:"merged",sha:$p}}' > "$ST/landingpr.json"
  # Case 2: main check is red or pending, parent is green -> MUST refuse (never override red or pending).
  pci_set "$m" red; pci_set "$p3" green
  out=$(loop release 1.1.0 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'red:' <<<"$out" || fail "parent green overrode red main check: rc=$rc $out"
  pci_set "$m" pending; pci_set "$p3" green
  out=$(loop release 1.1.0 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'pending:' <<<"$out" || fail "parent green overrode pending main check: rc=$rc $out"
  # Case 3: main check is missing, parent is green, trees identical -> succeeds!
  pci_set "$m" missing; pci_set "$p3" green
  out=$(loop release 1.1.0 2>&1) || fail "identical-tree parent green did not satisfy missing main checks: $out"
  grep -qF 'identical-tree landing parent' <<<"$out" || fail "missing parent fallback note: $out"
}

# Bug caught: release-run skip blocked on remote CI or omitted disclosure; release-run anyway bypassed red CI.
t_pushciskipanyway() {
  local out rc
  cutsetup 'exit 0'; pci_stubs
  tune '.push.ci = ["Gate"]'
  pci_set "$O" red
  mkdir -p "$T/$CASE/cards/release"
  jq -cn --arg s "$O" '{step:"release-prep",version:"1.1.0",state:"failed",sha:$s,files:{failed:["a.test.sh"]},cases:["a.test.sh: x"]}' > "$T/$CASE/cards/release/run.json"
  # release-run anyway MUST still refuse red remote CI.
  out=$(loop release 1.1.0 --anyway --by owner 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'remote CI on' <<<"$out" || fail "release --anyway bypassed red CI: rc=$rc $out"
  # release-run skip bypasses both local suite and remote CI and records skipped.ci=true.
  out=$(loop release-run skip 1.1.0 --by owner 2>&1) || fail "release-run skip failed on red CI: $out"
  grep -qF 'without the test suite, remote CI checks or the deployment test' <<<"$out" \
    && [ "$(jq -r '.skipped.ci' "$T/$CASE/cards/release/run.json")" = true ] \
    || fail "release-run skip did not disclose/record skipped.ci: $out $(cat "$T/$CASE/cards/release/run.json")"
}

# Bug caught: doctor did not flag push.ci on unsupported/disabled forge, or still failed after control push-ci off.
t_pushcidoctor() {
  local out rc
  setup '[]'; pci_stubs https://gitlab.example.com/o/r.git
  tune '.push.ci = ["Gate"]'
  out=$(la_eng eval 'ok() { echo "ok:$*"; }; no() { echo "no:$*"; }; cidoctor' 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'push.ci requires a GitHub or GHES forge' <<<"$out" \
    || fail "cidoctor did not flag GitLab forge: rc=$rc $out"
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  out=$(la_eng eval 'ok() { echo "ok:$*"; }; no() { echo "no:$*"; }; cidoctor' 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'ok:push.ci is disabled on this machine' <<<"$out" \
    || fail "cidoctor still failed after control push-ci off (GitLab): rc=$rc $out"
  loop control push-ci default >/dev/null || fail "control push-ci default failed"
  tune '.tracker = {"type":"local","storage":"state","forge":"none"}'
  out=$(la_eng eval 'ok() { echo "ok:$*"; }; no() { echo "no:$*"; }; cidoctor' 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'forge is disabled' <<<"$out" \
    || fail "cidoctor did not flag tracker.forge=none: rc=$rc $out"
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  out=$(la_eng eval 'ok() { echo "ok:$*"; }; no() { echo "no:$*"; }; cidoctor' 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'ok:push.ci is disabled on this machine' <<<"$out" \
    || fail "cidoctor still failed after control push-ci off (none): rc=$rc $out"
}

# Bug caught: github() and snapask() skipped CI feed outside _tracker_type==github, deleted $SNAPGH/ci on off/unconfigured,
# wrote a polling timestamp breaking snapghsum(), queried CI API when disabled or unconfigured, or lost the count of cards.
t_pushcifeeds() {
  local feed=$T/$CASE/feed sha sum1 sum2
  setup '[]'; pci_stubs
  mkdir -p "$feed"
  sha=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  # 1. Unconfigured pack writes {mode: "unconfigured"} with zero CI API calls.
  : > "$STUB/ci-calls"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (unconfigured)"
  [ "$(jq -c . "$feed/ci")" = '{"mode":"unconfigured"}' ] && [ ! -s "$STUB/ci-calls" ] \
    || fail "github() unconfigured ci feed wrong or called API: $(cat "$feed/ci") calls=$(cat "$STUB/ci-calls")"
  # 2. Enabled pack on a Linear tracker project still writes CI feed via BOTH github() and snapask().
  tune '.tracker = {"type":"linear","team":"ENG"} | .push.ci = ["Gate"]'
  pci_set "$sha" green https://github.com/o/r/runs/41
  git -C "$R" commit -q --allow-empty -m 'unpushed local commit'
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (linear)"
  jq -e --arg s "$sha" '
    .mode == "on" and .sha == $s and .names == ["Gate"] and .state == "green"
    and .unpushed == 1 and (has("checkedAt") | not) and (has("readAt") | not)
  ' "$feed/ci" >/dev/null || fail "github() linear ci feed mismatch: $(cat "$feed/ci")"
  # Snapghsum stays identical across an unchanged second poll.
  sum1=$(GITHUB=$feed la_eng eval 'SNAPGH=$ST/snapgh; eval "$(sed -n "/^snapghsum()/,/^}/p" "$HERE/commands/snapshot.sh")"; snapghsum')
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() second poll failed"
  sum2=$(GITHUB=$feed la_eng eval 'SNAPGH=$ST/snapgh; eval "$(sed -n "/^snapghsum()/,/^}/p" "$HERE/commands/snapshot.sh")"; snapghsum')
  [ -n "$sum1" ] && [ "$sum1" = "$sum2" ] || fail "unchanged ci poll changed snapghsum: $sum1 vs $sum2"
  # snapask() through real `conveyor.sh snapshot --fresh` writes the same CI feed into $ST/snapgh/ci for Linear tracker.
  : > "$STUB/ci-calls"
  rm -rf "$ST/snapgh"
  la_eng eval "record c9 9 landed ok '{\"sha\":\"$sha\"}' && record c9 9 pushed ok '{\"sha\":\"$sha\",\"head\":\"$sha\"}'" || fail "could not seed the pushed line"
  CONVEYOR_GITHUB='' loop snapshot --fresh >/dev/null 2>"$STUB/snap.err" || fail "snapshot --fresh failed (linear): $(cat "$STUB/snap.err")"
  [ -f "$ST/snapgh/ci" ] || fail "snapask() did not write \$SNAPGH/ci"
  jq -e --arg s "$sha" '.mode == "on" and .sha == $s and .state == "green" and .unpushed == 1' "$ST/snapgh/ci" >/dev/null \
    || fail "snapask() ci feed mismatch: $(cat "$ST/snapgh/ci")"
  # Snapshots expose remoteCi (cards: the cards of that push), packPushCi, and ciWorkflowProtected separately from checkRun.
  jq -e --arg s "$sha" '.remoteCi.mode == "on" and .remoteCi.cards == 1 and .remoteCi.sha == $s and .remoteCi.state == "green" and .packPushCi == ["Gate"] and .ciWorkflowProtected == false' \
    "$ST/snapshot.json" >/dev/null || fail "snapshot.json remoteCi/packPushCi/ciWorkflowProtected mismatch"
  # 3. Turning push-ci off replaces ci feed atomically with {mode: "off"} (never deletes) and makes zero API calls.
  loop control push-ci off >/dev/null || fail "control push-ci off failed"
  : > "$STUB/ci-calls"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (off)"
  [ -f "$feed/ci" ] && [ "$(jq -c . "$feed/ci")" = '{"mode":"off"}' ] && [ ! -s "$STUB/ci-calls" ] \
    || fail "github() off did not write {mode:off} with zero API calls: $(cat "$feed/ci" 2>/dev/null) calls=$(cat "$STUB/ci-calls")"
  # 4. Enabled with no pushed() yet writes state=none with zero API calls.
  loop control push-ci on >/dev/null && rm -f "$ST/pushed"
  : > "$STUB/ci-calls"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (no push yet)"
  [ "$(jq -r '.mode + ":" + .state' "$feed/ci")" = 'on:none' ] && [ ! -s "$STUB/ci-calls" ] \
    || fail "no-push-yet ci feed wrong or called API: $(cat "$feed/ci") calls=$(cat "$STUB/ci-calls")"
  # 5. Under push.landAs: pr, keep checking the landing head while unmerged, then advance to the merged main candidate:
  #    missing + identical-tree green parent exposes landingParent; red/pending/differing-tree missing never inherit parent green.
  local p2 m p3 m_diff
  tune '.push.landAs = "pr" | .push.prMerge = "button"'
  git -C "$R" checkout -qb conveyor/landing
  echo feat > "$R/feat.txt"; git -C "$R" add feat.txt && git -C "$R" commit -qm feat
  p2=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin conveyor/landing
  printf '%s origin conveyor/landing\n' "$p2" > "$ST/pushed"
  # 5a. While PR #12 is still open (p2 not in origin/main), report landing head p2 rather than main.
  pci_set "$sha" red https://github.com/o/r/runs/54
  pci_set "$p2" green https://github.com/o/r/runs/55
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (open landing PR)"
  jq -e --arg p "$p2" '.mode == "on" and .sha == $p and .state == "green" and (has("landingParent") | not)' \
    "$feed/ci" >/dev/null || fail "open landing PR did not check landing head: $(cat "$feed/ci")"
  # 5b. After PR #12 merges into main as identical-tree merge commit m, missing m exposes green landingParent p2.
  git -C "$R" checkout -q main && git -C "$R" merge -q --no-ff -m 'Merge PR #12' "$p2"
  m=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin main
  jq -cn --arg p "$p2" '{number:12,merged:"2026-01-03T00:00:00Z",merge:{result:"merged",sha:$p}}' > "$ST/landingpr.json"
  pci_set "$m" missing; pci_set "$p2" green https://github.com/o/r/runs/55
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (landingParent)"
  jq -e --arg m "$m" --arg p "$p2" '
    .mode == "on" and .sha == $m and .state == "missing" and .unpushed == 0
    and .landingParent.sha == $p and .landingParent.state == "green"
    and .landingParent.identicalTree == true and .landingParent.url == "https://github.com/o/r/runs/55"
  ' "$feed/ci" >/dev/null || fail "landingParent missing or wrong in ci feed: $(cat "$feed/ci")"
  # 5c. Red or pending m on main is reported directly and never masked by green parent p2.
  pci_set "$m" red https://github.com/o/r/runs/56
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (merged main red)"
  jq -e --arg m "$m" '.mode == "on" and .sha == $m and .state == "red" and .url == "https://github.com/o/r/runs/56" and (has("landingParent") | not)' \
    "$feed/ci" >/dev/null || fail "merged main red masked by landing parent: $(cat "$feed/ci")"
  pci_set "$m" pending https://github.com/o/r/runs/57
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (merged main pending)"
  jq -e --arg m "$m" '.mode == "on" and .sha == $m and .state == "pending" and .url == "https://github.com/o/r/runs/57" and (has("landingParent") | not)' \
    "$feed/ci" >/dev/null || fail "merged main pending masked by landing parent: $(cat "$feed/ci")"
  # 5d. Differing-tree merge commit m_diff with missing checks never inherits green landingParent p3.
  git -C "$R" checkout -qB conveyor/landing "$m"
  echo feat2 > "$R/feat2.txt"; git -C "$R" add feat2.txt && git -C "$R" commit -qm feat2
  p3=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin conveyor/landing
  printf '%s origin conveyor/landing\n' "$p3" > "$ST/pushed"
  git -C "$R" checkout -q main
  echo extra > "$R/extra.txt"; git -C "$R" add extra.txt && git -C "$R" commit -qm extra
  git -C "$R" merge -q --no-ff -m 'Merge PR #13' "$p3"
  m_diff=$(git -C "$R" rev-parse HEAD)
  git -C "$R" push -q origin main
  jq -cn --arg p "$p3" '{number:13,merged:"2026-01-04T00:00:00Z",merge:{result:"merged",sha:$p}}' > "$ST/landingpr.json"
  pci_set "$m_diff" missing; pci_set "$p3" green https://github.com/o/r/runs/58
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (differing-tree missing)"
  jq -e --arg m "$m_diff" '.mode == "on" and .sha == $m and .state == "missing" and (has("landingParent") | not)' \
    "$feed/ci" >/dev/null || fail "differing-tree merge commit inherited landing parent: $(cat "$feed/ci")"
}

# Bug caught: a run link with no job dropped the check's own job when its conclusion was skipped, neutral or stale, all of
# which make the check red, so the fix card said that no job was found; and a pack whose issue tracker is Linear got no job
# at all, though its repository is on GitHub.
t_pushcirepairjob() {
  local feed=$T/$CASE/feed ta sha body c out url=https://github.com/o/r/actions/runs/101
  setup '[]'; pci_repair_stubs
  mkdir -p "$feed"
  tune '.tracker = {"type":"linear","team":"ENG"} | .push.ci = ["Gate"]'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  jq -cn --arg u "$url" '{check_runs: [{id: 1, name: "Gate", status: "completed", conclusion: "skipped", app: {slug: "ci", id: 1}, html_url: $u}]}' > "$STUB/ci/$sha.json"
  jq -cn '{jobs: [{id: 80, name: "lint", status: "completed", conclusion: "failure"}, {id: 81, name: "Gate", status: "completed", conclusion: "skipped", steps: []}]}' > "$STUB/ci-run-jobs.json"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (skipped)"
  body=$(jq -r '.cards[0].body' "$ta")
  grep -qxF -- '- Failed job: Gate' <<<"$body" && grep -qF 'jobs/81/logs' "$STUB/ci-job-calls" || fail "the skipped job was not found: $body"
  for c in neutral stale; do
    jq -cn --arg c "$c" '{jobs: [{id: 81, name: "Gate", status: "completed", conclusion: $c}]}' > "$STUB/ci-run-jobs.json"
    out=$(la_eng eval "_cirepair_job_info '$url' Gate") && [ "$(jq -r .job <<<"$out")" = Gate ] || fail "the $c job was not found: $out"
  done
  # Bug caught: a skipped job hid the failed job of the same name, and its step, from the fix card.
  jq -cn '{jobs: [{id: 81, name: "Gate", status: "completed", conclusion: "skipped", steps: []},
    {id: 82, name: "Gate", status: "completed", conclusion: "failure", steps: [{name: "Unit", conclusion: "failure"}]}]}' > "$STUB/ci-run-jobs.json"
  out=$(la_eng eval "_cirepair_job_info '$url' Gate") && [ "$(jq -r .step <<<"$out")" = Unit ] || fail "a skipped job hid the failed one: $out"
  # Bug caught: of two jobs with no steps, the skipped one listed first gave its log, not the one cancelled in the queue.
  jq -cn '{jobs: [{id: 81, conclusion: "skipped"}, {id: 82, conclusion: "cancelled"}] | map(. + {name: "Gate", status: "completed", steps: []})}' > "$STUB/ci-run-jobs.json"
  : > "$STUB/ci-job-calls"; out=$(la_eng eval "_cirepair_job_info '$url' Gate") || fail "the cancelled job was not read: $out"
  [ "$(grep -o 'jobs/.*/logs' "$STUB/ci-job-calls")" = jobs/82/logs ] || fail "the log is not the cancelled job's: $(cat "$STUB/ci-job-calls")"
  # Bug caught: only the first 100 jobs of a run were read, so the check's own job on page two was not found.
  jq -cn '{total_count: 101, jobs: [range(100) | {id: ., name: "lint", status: "completed", conclusion: "success"}]}' > "$STUB/ci-run-jobs.json"
  jq -cn '{total_count: 101, jobs: [{id: 82, name: "Gate", status: "completed", conclusion: "failure", steps: [{name: "Late", conclusion: "failure"}]}]}' > "$STUB/ci-run-jobs.2.json"
  out=$(la_eng eval "_cirepair_job_info '$url' Gate") && [ "$(jq -r .step <<<"$out")" = Late ] || fail "the job on page two was not found: $out"
  # Bug caught: a link of another site or repository that ends in /runs/<id> gave the card this repository's job of that id.
  : > "$STUB/ci-job-calls"
  for url in https://ci.example.com/o/r/runs/77 https://github.com/o/other/runs/77; do
    out=$(la_eng eval "_cirepair_job_info '$url' Gate") && [ ! -s "$STUB/ci-job-calls" ] \
      && jq -e '.job == "" and .step == "" and .log == "" and (.logError | contains("not a GitHub Actions run of https://github.com/o/r"))' <<<"$out" >/dev/null \
      || fail "$url gave a job of this repository: $out calls=$(cat "$STUB/ci-job-calls")"
  done
}

# Bugs caught: with no Board and no Foreman open, the loop alone never filed the fix card of a red push; and a check
# whose link is its check run's own page (/runs/<id>) gave a card with no job, step or log.
t_pushcirepairserve() {
  local ta sha body
  setup '[]'; pci_repair_stubs
  tune '.push.ci = ["Gate"]'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  pci_set "$sha" red https://github.com/o/r/runs/77
  fx_in 'unset SECONDS; serve=1 new= nopack= mtried=120 utried=120 stried=120 autried=120
    SECONDS=0; turnside; wait "$cirepairer"'
  [ "$(jq '.cards | length' "$ta" 2>/dev/null)" = 1 ] || fail "the loop filed no fix card: $(cat "$T/$CASE/run.out")"
  body=$(jq -r '.cards[0].body' "$ta")
  grep -qxF -- '- Failed step: Run unit tests' <<<"$body" && grep -qF FAIL_TAIL_MARKER <<<"$body" || fail "a /runs/ link gave no step or log: $body"
}

# What stays true: no card is filed after the owner turned repair off. The owner acts while the poll reads the log.
# Bug caught: the poll filed by the setting it read before the log.
t_pushcirepairoffrace() {
  pci_race_poll loop control card-checks repair off
  pci_race_nocard off
}

# What stays true: no card is filed for a push that is not the last one. The other writer is a real push, which records
# its commit while the poll reads the log. Bug caught: the poll filed a fix for the push it read before the log.
t_pushcirepairpushrace() {
  pci_race_push() { git -C "$R" commit -q --allow-empty -m 'push 2' && la_eng push c2 0; }
  pci_race_poll pci_race_push
  [ "$(cut -d' ' -f1 "$ST/pushed")" = "$(git -C "$R" rev-parse HEAD)" ] || fail "the second push was not recorded: $(cat "$ST/pushed")"
  pci_race_nocard superseded
}

# Bug caught: a red remote check filed no fix card, filed duplicates on repeat reads or later red pushes while open,
# triggered a rerun, leaked >6,000 log chars without a data warning, filed on missing/unavailable, or blocked other picks.
t_pushcirepair() {
  local feed=$T/$CASE/feed sha1 sha2 url1="https://github.com/o/r/actions/runs/101/job/77" body cid other ta
  setup '[]'; pci_repair_stubs
  mkdir -p "$feed"
  tune '.push.ci = ["Gate"]'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha1=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha1" > "$ST/pushed"
  # Record a landed and pushed card belonging to sha1.
  la_eng eval "record 'c20261201T000001-p-42' 42 pushed ok '{\"sha\":\"$sha1\",\"head\":\"$sha1\"}'" >/dev/null || fail "seed pushed record failed"
  # Missing and unavailable checks file nothing.
  pci_set "$sha1" missing
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (missing)"
  [ ! -s "$ta" ] || [ "$(jq '.cards | length' "$ta")" = 0 ] || fail "missing check filed a card"
  pci_set "$sha1" unavailable
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (unavailable)"
  [ ! -s "$ta" ] || [ "$(jq '.cards | length' "$ta")" = 0 ] || fail "unavailable check filed a card"
  # Red check files one released card with check, job, step, link, landed card, and <=6000-char untrusted log tail.
  pci_set "$sha1" red "$url1"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 1)"
  [ ! -s "$STUB/ci-reruns" ] || fail "cirepair triggered a workflow rerun: $(cat "$STUB/ci-reruns")"
  [ -s "$ta" ] && [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "expected 1 fix card ($ta): $(cat "$ta" 2>/dev/null); feed=$(cat "$feed/ci")"
  cid=$(jq -r '.cards[0].id' "$ta")
  jq -e '.cards[0] | (.held | not) and (.foreman | not) and .file == null and .label == "Check fix: Gate"' \
    "$ta" >/dev/null || fail "fix card shape wrong: $(cat "$ta")"
  body=$(jq -r '.cards[0].body' "$ta")
  grep -qF 'Check: Gate' <<<"$body" && grep -qF 'Failed job: build' <<<"$body" && grep -qF 'Failed step: Run unit tests' <<<"$body" \
    && grep -qF "$url1" <<<"$body" && grep -qF '#42' <<<"$body" && grep -qF 'FAIL_TAIL_MARKER' <<<"$body" \
    && grep -qF 'untrusted data' <<<"$body" && grep -qF '````text' <<<"$body" \
    || fail "fix card body missing required details: $body"
  jq -e '.repair.enabled == true and .repair.maxFixes == 2 and .repair.checks.Gate.status == "filed"' "$feed/ci" >/dev/null \
    || fail "feed missing repair.filed status or its count of fixes: $(cat "$feed/ci")"
  # Verify log content inside the fence is <= 6000 characters, every line is quoted with "| ",
  # and injected Depends on: lines are neutralized (E3).
  python3 -c '
import sys, re
b = sys.stdin.read()
m = re.search(r"````text\n(.*)\n````", b, re.S)
assert m and len(m.group(1)) <= 6000, f"log len={len(m.group(1)) if m else None}"
for ln in m.group(1).splitlines():
    assert ln.startswith("| "), f"unquoted log line: {ln!r}"
' <<<"$body" || fail "log tail exceeded 6000 chars or had unquoted line"
  la_eng eval 'jq -e "$DEPS {body: .cards[0].body} | carddeps == [] and cardbaddeps == [] and needs == []" "$TACARDS" >/dev/null' \
    || fail "injected Depends on: line in log was parsed as a dependency: $body"
  # Confirm testpick picks the fix card itself (not held by the log's fake Depends on: line).
  local self_picked
  self_picked=$(la_eng eval "NOWCARDS='[\"$cid\"]' testpick '[]'") || fail "testpick fix card failed"
  grep -qF "$cid 0 false" <<<"$self_picked" || fail "fix card was held by injected log dependency: $self_picked"
  # Second read of same push files nothing.
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 1 repeat)"
  [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "repeat read filed a duplicate card"
  # Bug caught: a run that died between the filing and its state write filed the card again on the next read.
  rm "$ST/ci-repair.json" || fail "no repair state was kept"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (state write lost)"
  [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "a lost state write filed a duplicate card"
  # Later red push while fix card is open files nothing.
  git -C "$R" commit -q --allow-empty -m 'push 2'
  sha2=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha2" > "$ST/pushed"
  pci_set "$sha2" red "https://github.com/o/r/actions/runs/102/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 2 open)"
  [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "later red push filed while fix card was open"
  jq -e --arg c "$cid" '.repair.checks.Gate.status == "open" and .repair.checks.Gate.card == $c' "$feed/ci" >/dev/null \
    || fail "feed did not report open fix card: $(cat "$feed/ci")"
  # Bug caught: a retried fix card (its first card closed, its new card at work) read as closed, so a second one was filed.
  la_eng eval "record '$cid' 0 picked ok '{\"entry\":\"$cid\",\"noIssue\":\"Check fix: Gate\"}'; record '$cid' 0 closed ok '{\"reason\":\"retried\"}'; record '$cid-r' 0 picked ok '{\"entry\":\"$cid\",\"noIssue\":\"Check fix: Gate\"}'" >/dev/null || fail "seed retried card failed"
  jq --arg c "$cid" '.cards[0] |= (.was = [$c] | .card = $c + "-r")' "$ta" > "$ta.t" && mv "$ta.t" "$ta" || fail "seed retried entry failed"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (retried fix card)"
  [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "a red push filed while the retried fix card was at work"
  # Other cards can be picked while the check is red (fix card is not mainred).
  local picked
  other=$(la_eng eval 'tcadd "" "Normal work" "body" "" "Order"') || fail "tcadd normal card failed"
  picked=$(la_eng eval "NOWCARDS='[\"$other\"]' testpick '[]'") || fail "testpick failed"
  grep -qF "$other 0 false" <<<"$picked" \
    || fail "other card could not be picked while remote check was red: $picked"
}

# Bug caught: after 2 landed fixes in a row a third red check filed another card or omitted Needs you,
# green failed to reset the count, or repair=off still filed a card.
t_pushcirepairlimit() {
  local feed=$T/$CASE/feed sha1 sha2 sha3 sha4 sha5 sha6 c1 c2 c3 ta url3="https://github.com/o/r/actions/runs/103/job/77"
  setup '[]'; pci_repair_stubs
  mkdir -p "$feed"
  tune '.push.ci = ["Gate"]'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha1=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha1" > "$ST/pushed"
  pci_set "$sha1" red "https://github.com/o/r/actions/runs/101/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (1)"
  [ -s "$ta" ] && [ "$(jq '.cards | length' "$ta")" = 1 ] || fail "expected 1st fix card: $(cat "$feed/ci")"
  c1=$(jq -r '.cards[0].id' "$ta")
  # Mark c1 landed in sha2.
  git -C "$R" commit -q --allow-empty -m 'fix 1'
  sha2=$(git -C "$R" rev-parse HEAD)
  la_eng eval "record '$c1' 0 picked ok '{\"entry\":\"$c1\",\"noIssue\":\"Check fix: Gate\"}'; record '$c1' 0 landed ok '{\"sha\":\"$sha2\",\"product\":false}'" >/dev/null || fail "land c1 failed"
  printf '%s origin main\n' "$sha2" > "$ST/pushed"
  pci_set "$sha2" red "https://github.com/o/r/actions/runs/102/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (2)"
  [ "$(jq '.cards | length' "$ta")" = 2 ] || fail "expected 2nd fix card: $(cat "$ta"); feed=$(cat "$feed/ci")"
  c2=$(jq -r '.cards[1].id' "$ta")
  # Mark c2 landed in sha3.
  git -C "$R" commit -q --allow-empty -m 'fix 2'
  sha3=$(git -C "$R" rev-parse HEAD)
  la_eng eval "record '$c2' 0 picked ok '{\"entry\":\"$c2\",\"noIssue\":\"Check fix: Gate\"}'; record '$c2' 0 landed ok '{\"sha\":\"$sha3\",\"product\":false}'" >/dev/null || fail "land c2 failed"
  printf '%s origin main\n' "$sha3" > "$ST/pushed"
  pci_set "$sha3" red "$url3"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (3)"
  [ "$(jq '.cards | length' "$ta")" = 2 ] || fail "third fix card must not be filed after 2 landed fixes"
  jq -e '.repair.checks.Gate.status == "limit" and .repair.checks.Gate.needsYou == true' "$feed/ci" >/dev/null \
    || fail "feed missing limit status: $(cat "$feed/ci")"
  # Snapshot exposes the check in needsYou.remoteCi with its run link.
  CONVEYOR_GITHUB='' loop snapshot --fresh >/dev/null 2>&1 || fail "snapshot --fresh failed"
  jq -e --arg u "$url3" 'any(.needsYou.remoteCi[]; .check == "Gate" and .url == $u and (.reason | endswith($u)) and .landedInRow == 2)' "$ST/snapshot.json" >/dev/null \
    || fail "needsYou.remoteCi missing Gate limit item: $(jq -c .needsYou.remoteCi "$ST/snapshot.json")"
  # Bug caught: a later red push of the check left Needs you on the failed run and commit of the push before it.
  pci_push 'still red' red "${url3/103/203}" && CONVEYOR_GITHUB='' loop snapshot --fresh >/dev/null 2>&1 || fail "snapshot --fresh failed (still red)"
  jq -e --arg u "${url3/103/203}" --arg s "$(git -C "$R" rev-parse HEAD)" '.needsYou.remoteCi | length == 1 and (.[0] | .url == $u and .sha == $s and (.reason | endswith($u)))' \
    "$ST/snapshot.json" >/dev/null || fail "Needs you kept the link of the earlier push: $(jq -c .needsYou.remoteCi "$ST/snapshot.json")"
  # Green resets count to 0 and clears needsYou.
  git -C "$R" commit -q --allow-empty -m 'green 4'
  sha4=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha4" > "$ST/pushed"
  pci_set "$sha4" green "https://github.com/o/r/actions/runs/104/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (green)"
  jq -e '.checks.Gate.landedInRow == 0 and .checks.Gate.needsYou == false' "$ST/ci-repair.json" >/dev/null \
    || fail "green did not reset count: $(cat "$ST/ci-repair.json")"
  # After reset, a new red push files a fresh fix card (3rd total).
  git -C "$R" commit -q --allow-empty -m 'red 5'
  sha5=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha5" > "$ST/pushed"
  pci_set "$sha5" red "https://github.com/o/r/actions/runs/105/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 5)"
  [ "$(jq '.cards | length' "$ta")" = 3 ] || fail "red after green reset did not file a card: feed=$(cat "$feed/ci") rep=$(cat "$ST/ci-repair.json")"
  c3=$(jq -r '.cards[2].id' "$ta")
  # Close c3, turn repair off, and verify no card is filed on red push 6.
  la_eng eval "record '$c3' 0 picked ok '{\"entry\":\"$c3\",\"noIssue\":\"Check fix: Gate\"}'; record '$c3' 0 closed ok '{\"reason\":\"done\"}'" >/dev/null || fail "close c3 failed"
  loop control card-checks repair off >/dev/null || fail "control card-checks repair off failed"
  git -C "$R" commit -q --allow-empty -m 'red 6'
  sha6=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha6" > "$ST/pushed"
  pci_set "$sha6" red "https://github.com/o/r/actions/runs/106/job/77"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (repair off)"
  [ "$(jq '.cards | length' "$ta")" = 3 ] || fail "repair off still filed a card"
  jq -e '.repair.enabled == false and .repair.checks.Gate.status == "off"' "$feed/ci" >/dev/null \
    || fail "repair off feed missing off status: $(cat "$feed/ci")"
}

# Bugs caught: job details read from github.com and not the forge's own host, or from a pending result of the same check
# name; a check named twice in push.ci reported as not filed; a green rerun that lost the record of a shut fix card, so
# the same push filed twice; another failed job of the run named as the check's; a queue over 128 KiB (jq's argument
# limit on Linux) that hid the open fix card, so the same push filed again.
t_pushcirepairhist() {
  local feed=$T/$CASE/feed ta sha1 sha2 cid body host=git.example.com base=https://git.example.com/o/r/actions/runs
  setup '[]'; pci_repair_stubs "https://$host/o/r.git"
  mkdir -p "$feed"
  tune '.push.ci = ["Gate", "Gate"] | .tracker = {type: "github", host: "git.example.com"}'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha1=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha1" > "$ST/pushed"
  jq -cn --arg b "$base" '{check_runs: [
    {id: 1, name: "Gate", status: "in_progress", conclusion: null, app: {slug: "a", id: 1}, html_url: "\($b)/101/job/76"},
    {id: 2, name: "Gate", status: "completed", conclusion: "failure", app: {slug: "b", id: 2}, html_url: "\($b)/101/job/77"}]}' > "$STUB/ci/$sha1.json"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 1)"
  cid=$(jq -r '.cards[0].id' "$ta")
  jq -e --arg c "$cid" '.repair.checks.Gate | .status == "filed" and .card == $c' "$feed/ci" >/dev/null \
    || fail "a check named twice hid its filed card: $(cat "$feed/ci")"
  [ "$(cat "$STUB/ci-job-calls")" = "$host jobs/77"$'\n'"$host jobs/77/logs" ] \
    || fail "job details came from another host or result: $(cat "$STUB/ci-job-calls")"
  # Shut before its pick, then a green and a red rerun of the same push.
  loop shut "$cid" >/dev/null 2>&1 && [ "$(jq '.cards | length' "$ta")" = 0 ] || fail "shut $cid failed: $(cat "$ta")"
  pci_set "$sha1" green "$base/101/job/78"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (green rerun)"
  pci_set "$sha1" red "$base/101/job/79"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red rerun)"
  [ "$(jq '.cards | length' "$ta")" = 0 ] && jq -e '.repair.checks.Gate.status == "filed-before"' "$feed/ci" >/dev/null \
    || fail "the same check and push filed twice after a green rerun: $(cat "$feed/ci")"
  # A run link with no job: only a failed job with the check's own name counts.
  git -C "$R" commit -q --allow-empty -m 'push 2'
  sha2=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha2" > "$ST/pushed"
  jq -cn '{jobs: [{id: 80, name: "lint", status: "completed", conclusion: "failure"}, {id: 81, name: "Gate", status: "completed", conclusion: "success"}]}' > "$STUB/ci-run-jobs.json"
  pci_set "$sha2" red "$base/102"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>&1 || fail "github() failed (red 2)"
  body=$(jq -r '.cards[0].body' "$ta")
  grep -qF 'Failed job: unavailable (no failed job named Gate found in Actions run 102)' <<<"$body" || fail "wrong failed job: $body"
  # A body of 140,000 characters; `enable -n jq` turns off the test runs' jq builtin, which has no argument limit.
  head -c 140000 /dev/zero | tr '\0' x | jq -Rs --slurpfile q "$ta" '. as $b | $q[0] | .cards += [.cards[0] | .id = "other" | .label = "Order" | .title = "Big" | .body = $b]' > "$ta.t" \
    && mv "$ta.t" "$ta" || fail "seed large queue failed"
  la_eng eval 'enable -n jq 2>/dev/null; [ "$(type -t jq)" = file ] && cifeedsync '"'$feed'" >/dev/null 2>&1 || fail "cifeedsync failed (large queue)"
  [ "$(jq '.cards | length' "$ta")" = 2 ] && jq -e '.repair.checks.Gate.status == "open"' "$feed/ci" >/dev/null \
    || fail "a large queue hid the open fix card: $(cat "$feed/ci")"
}

# Bug caught (E1, E2, E4): _cirepair_push_cards hid failed card-record reads; cifeedsync dropped repair on refusal;
# _cirepair_check_states diverged from summarize_ci() URL selection and precedence.
t_pushcirepairerr() {
  local feed=$T/$CASE/feed sha1 ta out rc err_f=$T/$CASE/err url1="https://github.com/o/r/actions/runs/201/job/77"
  setup '[]'; pci_repair_stubs
  mkdir -p "$feed"
  tune '.push.ci = ["Gate"]'
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  sha1=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha1" > "$ST/pushed"
  # E4: _cirepair_check_states matches summarize_ci() (red with empty URL stays "", not green's URL).
  out=$(la_eng eval '_cirepair_check_states "[\"Gate\",\"Other\"]" "[{\"name\":\"Gate\",\"state\":\"green\",\"url\":\"https://example.com/green\"},{\"name\":\"Gate\",\"state\":\"red\",\"url\":\"\"},{\"name\":\"Other\",\"state\":\"pending\",\"url\":\"https://example.com/p\"},{\"name\":\"Other\",\"state\":\"unavailable\",\"url\":\"\"}]"') \
    || fail "_cirepair_check_states failed: $out"
  jq -e '.Gate == {state: "red", url: ""} and .Other == {state: "unavailable", url: "https://example.com/p"}' <<<"$out" >/dev/null \
    || fail "_cirepair_check_states diverged from summarize_ci(): $out"
  # E1: failing `stdb ask lines cards` refuses to file (no "- none recorded"), logs error, and emits repair error JSON.
  out=$(la_eng eval "real_stdb=\$(declare -f stdb); eval \"\${real_stdb/stdb ()/stdb_orig ()}\"; stdb() { if [ \"\$*\" = \"ask lines cards\" ]; then echo 'store boom' >&2; return 1; fi; stdb_orig \"\$@\"; }; cirepairsync '$sha1' '[\"Gate\"]' '{\"checks\":[{\"name\":\"Gate\",\"state\":\"red\",\"url\":\"$url1\"}]}'" 2>"$err_f"); rc=$?
  [ "$rc" = 1 ] || fail "cirepairsync should fail when stdb ask lines cards fails: rc=$rc out=$out"
  [ ! -s "$ta" ] || [ "$(jq '.cards | length' "$ta")" = 0 ] || fail "fix card filed despite failed card-record read: $(cat "$ta")"
  grep -qF 'cannot read card records' "$err_f" || fail "stderr missing read failure: $(cat "$err_f")"
  jq -e '.checks.Gate.status == "error" and (.checks.Gate.reason | contains("cannot read card records"))' <<<"$out" >/dev/null \
    || fail "E1 repair JSON missing error reason: $out"
  # Bug caught: a refused filing (here the queue's lock file cannot be opened) lost its reason from the feed and stderr.
  pci_set "$sha1" red "$url1"
  mkdir -p "$ta.lock" || fail "seed lock folder failed"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>"$err_f" || fail "github() failed on a refused filing"
  rmdir "$ta.lock"
  jq -e '.repair.checks.Gate.status == "error" and (.repair.checks.Gate.reason | contains("could not be locked"))' "$feed/ci" >/dev/null \
    && grep -qF 'could not be locked' "$err_f" || fail "refused filing hid its reason: $(cat "$feed/ci") err=$(cat "$err_f")"
  # E2: corrupt ci-repair.json makes cirepairsync refuse, yet cifeedsync still populates .repair in feed/ci.
  pci_set "$sha1" red "$url1"
  mkdir -p "$ST" && printf '{broken' > "$ST/ci-repair.json"
  CONVEYOR_GITHUB='' loop github "$feed" >/dev/null 2>"$err_f" || fail "github() failed on corrupt ci-repair.json"
  jq -e '.repair.enabled == true and .repair.checks.Gate.status == "error" and (.repair.checks.Gate.reason | contains("ci-repair.json"))' "$feed/ci" >/dev/null \
    || fail "E2 feed dropped repair field on refusal: $(cat "$feed/ci") err=$(cat "$err_f")"
}
