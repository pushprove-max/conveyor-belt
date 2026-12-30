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

# Install a git wrapper returning a GitHub (or given) URL for `git remote get-url -- origin` and a gh stub serving
# per-SHA check-runs and commit statuses from $STUB/ci/<sha>.json (falling back to $STUB/ci-default.json).
pci_stubs() { # [remote_url]
  local url=${1:-https://github.com/o/r.git}
  mkdir -p "$STUB/ci"
  printf '#!/usr/bin/env bash\n[[ " $* " == *" remote get-url -- "* ]] && { echo %q; exit 0; }\nexec %q "$@"\n' \
    "$url" "$(type -P git)" > "$STUB/git" && chmod +x "$STUB/git"
  mv "$STUB/gh" "$STUB/gh.base"
  # stub: serves repos/.../check-runs and repos/.../statuses for ci_state while forwarding everything else to gh.base
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2 $3" == "api -i repos/"*"/check-runs"* ]]; then
  echo "$3" >> "$STUB/ci-calls"
  sha=$(sed -nE 's|.*commits/([0-9a-f]{7,40})/check-runs.*|\1|p' <<<"$3")
  f="$STUB/ci/$sha.json"; [ -f "$f" ] || f="$STUB/ci-default.json"
  if [ -f "$f" ]; then
    code=$(jq -r '.code // 200' "$f")
    if [ "$code" != 200 ]; then
      printf 'HTTP/2 %s\r\n\r\n{"message":"denied"}\n' "$code"
      echo "gh: HTTP $code" >&2; exit 1
    fi
    printf 'HTTP/2 200\r\n\r\n'
    jq -c '{total_count: (.check_runs // [] | length), check_runs: (.check_runs // [])}' "$f"
  else
    printf 'HTTP/2 200\r\n\r\n{"total_count":0,"check_runs":[]}\n'
  fi
  exit 0
fi
if [[ "$1 $2 $3" == "api -i repos/"*"/statuses"* ]]; then
  printf 'HTTP/2 200\r\n\r\n[]\n'
  exit 0
fi
exec "$STUB/gh.base" "$@"
EOF
  chmod +x "$STUB/gh"
}

pci_set() { # <file_name: sha or ci-default> <state: green|red|pending|missing|unavailable> [url]
  local dst="$STUB/ci/$1.json" url=${3:-https://github.com/o/r/runs/1}
  [ "$1" != default ] || dst="$STUB/ci-default.json"
  case $2 in
    green) jq -cn --arg u "$url" '{check_runs:[{id:1,name:"Gate",status:"completed",conclusion:"success",app:{slug:"ci",id:1},html_url:$u}]}' > "$dst" ;;
    red) jq -cn --arg u "$url" '{check_runs:[{id:1,name:"Gate",status:"completed",conclusion:"failure",app:{slug:"ci",id:1},html_url:$u}]}' > "$dst" ;;
    pending) jq -cn --arg u "$url" '{check_runs:[{id:1,name:"Gate",status:"in_progress",conclusion:null,app:{slug:"ci",id:1},html_url:$u}]}' > "$dst" ;;
    missing) printf '%s\n' '{"check_runs":[]}' > "$dst" ;;
    unavailable) printf '%s\n' '{"code":403}' > "$dst" ;;
  esac
}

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
  grep -qF 'without the test suite or remote CI checks' <<<"$out" \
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
# wrote a polling timestamp breaking snapghsum(), or queried CI API when disabled or unconfigured.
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
  CONVEYOR_GITHUB='' loop snapshot --fresh >/dev/null 2>&1 || fail "snapshot --fresh failed (linear)"
  [ -f "$ST/snapgh/ci" ] || fail "snapask() did not write \$SNAPGH/ci"
  jq -e --arg s "$sha" '.mode == "on" and .sha == $s and .state == "green" and .unpushed == 1' "$ST/snapgh/ci" >/dev/null \
    || fail "snapask() ci feed mismatch: $(cat "$ST/snapgh/ci")"
  # Snapshots expose remoteCi, packPushCi, and ciWorkflowProtected separately from checkRun.
  jq -e --arg s "$sha" '.remoteCi.mode == "on" and .remoteCi.sha == $s and .remoteCi.state == "green" and .packPushCi == ["Gate"] and .ciWorkflowProtected == false' \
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
