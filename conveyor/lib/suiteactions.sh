# SPDX-License-Identifier: Apache-2.0
# GitHub Actions release suite support (part 1: workflow template rendering, PR creation, and readiness check).
# Sourced by lib/suitehost.sh. All GitHub writes go through gh_write() (lib/issues.sh).
SA_WF_FILE='conveyor-suite.yml'
SA_WF_PATH=".github/workflows/$SA_WF_FILE"
SA_BRANCH='conveyor/suite-workflow'
SA_TEMPLATE="$CODE/lib/conveyor-suite.yml"

sa_repo_slug() {
  local m=${REMOTE:-} u='' h='' s=''
  ghpackhost h || { echo "conveyor: suite-machine: pack tracker host cannot be read or is not a valid GitHub host" >&2; return 1; }
  [ -n "$m" ] || packget remote m || m=''
  [ -n "$m" ] || { echo "conveyor: suite-machine: pack remote is not set" >&2; return 1; }
  u=$(git -C "$MAIN" remote get-url "$m" 2>/dev/null) || u=$m
  if [ "$(ghurlhost "$u" "$h" 2>/dev/null)" = "$h" ] && s=$(ghslug "$u" "$h"); then
    printf '%s\n' "$s"
    return 0
  fi
  echo "conveyor: suite-machine: remote repository \"$u\" is not on GitHub host $h" >&2
  return 1
}

sa_is_404() {
  [[ $1 == *"HTTP 404"* || $1 == *'"status":"404"'* || $1 == *'"status": "404"'* ]]
}

sa_err_line() {
  local l
  l=$(grep . <<<"$1" | tail -n 1)
  printf '%s' "${l:0:240}"
}

sa_uri() {
  jq -rn --arg v "$1" '$v | @uri'
}

sa_decode_b64() {
  base64 -d 2>/dev/null || base64 -D 2>/dev/null
}

sa_strip_nl() {
  local s=$1
  while [[ $s == *$'\n' ]]; do s=${s%$'\n'}; done
  printf '%s' "$s"
}

sa_workflow_show() {
  local ws='' tf='' tfc='' tt='' out
  [ -r "$SA_TEMPLATE" ] || { echo "conveyor: suite-machine workflow: template $SA_TEMPLATE cannot be read" >&2; return 1; }
  # The pack's own testTimeout, never this run's TEST_TIMEOUT: the file must read the same in each run (sa_check()).
  packget worktree.setup ws test.full tf test.fileCommand tfc tunables.testTimeout tt \
    || { echo "conveyor: suite-machine workflow: the pack's worktree.setup, test.full, test.fileCommand or tunables.testTimeout cannot be read" >&2; return 1; }
  [ -n "$tf" ] || { echo "conveyor: suite-machine workflow: the pack's test.full is not set" >&2; return 1; }
  out=$(jq -Rrs --arg s "$ws" --arg t "$tf" --arg f "$tfc" --arg m "$(((tt + 59) / 60))" \
    'split("__WORKTREE_SETUP__") | join($s | tojson) | split("__TEST_FULL__") | join($t | tojson) | split("__TEST_FILE__") | join($f | tojson) | split("__TIMEOUT_MINUTES__") | join($m) | sub("\n$"; "")' \
    "$SA_TEMPLATE") || { echo "conveyor: suite-machine workflow: template rendering failed" >&2; return 1; }
  printf '%s\n' "$out"
}

sa_open_pr() { # <slug> <default_branch> [branch]
  local slug=$1 base=$2 branch=${3:-$SA_BRANCH} owner=${1%%/*} base_enc out rc
  base_enc=$(sa_uri "$base") || return 1
  out=$(</dev/null gh_run --timeout 20 api "repos/$slug/pulls?state=open&head=${owner}:${branch}&base=${base_enc}&per_page=20" 2>&1)
  rc=$?
  [ "$rc" = 0 ] || { printf '%s\n' "$out" >&2; return 1; }
  jq -c 'arrays | map(select(.head.ref == $b and .head.repo.full_name == $s)) | first // empty' \
    --arg b "$branch" --arg s "$slug" <<<"$out" || return 1
}

sa_privacy_check_yaml() { # <yaml> <slug> [wf_path] [label]
  local yml=$1 slug=$2 wf_path=${3:-$SA_WF_PATH} label=${4:-suite-machine workflow add} mode terms='' tf hits rc
  declare -F privmode >/dev/null 2>&1 || return 0
  mode=$(privmode) || { echo "conveyor: $label: privacy mode could not be read; nothing posted" >&2; return 3; }
  if declare -F privhere >/dev/null 2>&1; then
    privhere "$slug" "api repos/$slug/contents/$wf_path" api "repos/$slug/contents/$wf_path" -X PUT --input - || mode=public
  fi
  [ "$mode" = public ] || return 0
  if declare -F termsnamed >/dev/null 2>&1 && termsnamed; then
    terms=$(termsfile 2>/dev/null || :)
    [ -n "$terms" ] || { echo "conveyor: $label: the host file's terms file cannot be read; nothing posted" >&2; return 3; }
  else
    terms=$(termsfile 2>/dev/null || :)
  fi
  tf=$(mktemp) || return 1
  printf '%s\n' "$yml" > "$tf"
  hits=$("$CODE/privacy/check.sh" ${terms:+--terms "$terms"} "$tf")
  rc=$?
  rm -f "$tf"
  if [ "$rc" -gt 1 ]; then
    echo "conveyor: $label: the privacy check failed; nothing posted" >&2
    return 3
  fi
  if [ -n "$hits" ]; then
    echo "conveyor: $label: privacy check refused workflow file: ${hits//$'\n'/; }" >&2
    return 3
  fi
}

# Create or reuse a workflow PR on <branch> -> <base> after privacy checking <yml>.
# Sets SA_PR_NUM and SA_PR_URL on success.
sa_pr_ensure() { # <slug> <base> <branch> <wf_path> <yml> <title> <body> <commit_msg> <label> [out_prefix]
  local slug=$1 base=$2 branch=$3 wf_path=$4 yml=$5 title=$6 body=$7 commit_msg=$8 label=$9 out_prefix=${10:-$9}
  local base_enc br_enc pr pr_n='' pr_url='' base_ref base_sha br_out br_rc wf_out wf_rc existing_sha='' existing_content='' b64 payload out url n
  SA_PR_NUM='' SA_PR_URL=''
  [ "$branch" != "$base" ] || { echo "conveyor: $label: refusing to write to default branch $base" >&2; return 1; }

  pr=$(sa_open_pr "$slug" "$base" "$branch") || { echo "conveyor: $label: could not list open pull requests on $slug" >&2; return 1; }
  if [ -n "$pr" ]; then
    pr_n=$(jq -r '.number' <<<"$pr")
    pr_url=$(jq -r '.html_url // ""' <<<"$pr")
  else
    sa_privacy_check_yaml "$yml" "$slug" "$wf_path" "$label" || return $?

    base_enc=$(sa_uri "$base") || return 1
    base_ref=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${base_enc}" 2>&1) \
      || { echo "conveyor: $label: could not read $base head: $(sa_err_line "$base_ref")" >&2; return 1; }
    base_sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$base_ref" 2>/dev/null) \
      || { echo "conveyor: $label: could not parse $base commit SHA" >&2; return 1; }

    br_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${branch}" 2>&1)
    br_rc=$?
    if [ "$br_rc" != 0 ]; then
      if ! sa_is_404 "$br_out"; then
        echo "conveyor: $label: could not read branch $branch: $(sa_err_line "$br_out")" >&2
        return 1
      fi
      out=$(gh_write api "repos/$slug/git/refs" -X POST -f "ref=refs/heads/$branch" -f "sha=$base_sha" 2>&1) \
        || { echo "conveyor: $label: could not create branch $branch: $(sa_err_line "$out")" >&2; return 1; }
    fi
  fi

  br_enc=$(sa_uri "$branch") || return 1
  wf_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/contents/$wf_path?ref=${br_enc}" 2>&1)
  wf_rc=$?
  if [ "$wf_rc" = 0 ]; then
    existing_sha=$(jq -r '.sha // "" | strings' <<<"$wf_out" 2>/dev/null)
    existing_content=$(jq -r '.content // "" | strings' <<<"$wf_out" 2>/dev/null | tr -d '\n\r' | sa_decode_b64)
  elif ! sa_is_404 "$wf_out"; then
    echo "conveyor: $label: could not read $wf_path on $branch: $(sa_err_line "$wf_out")" >&2
    return 1
  fi

  if [ -z "$existing_sha" ] || [ "$(sa_strip_nl "$existing_content")" != "$(sa_strip_nl "$yml")" ]; then
    if [ -n "$pr_n" ]; then
      sa_privacy_check_yaml "$yml" "$slug" "$wf_path" "$label" || return $?
    fi
    b64=$(printf '%s\n' "$yml" | base64 | tr -d '\n\r') || return 1
    payload=$(jq -cn --arg m "$commit_msg" --arg b "$branch" --arg c "$b64" --arg s "$existing_sha" \
      '{message: $m, branch: $b, content: $c} + (if $s != "" then {sha: $s} else {} end)') || return 1
    out=$(printf '%s' "$payload" | gh_write api "repos/$slug/contents/$wf_path" -X PUT --input - 2>&1) \
      || { echo "conveyor: $label: could not write $wf_path on $branch: $(sa_err_line "$out")" >&2; return 1; }
  fi

  if [ -n "$pr_n" ]; then
    SA_PR_NUM=$pr_n SA_PR_URL=$pr_url
    echo "conveyor: $out_prefix: pull request #$pr_n: $pr_url"
    return 0
  fi

  out=$(printf '%s' "$body" | gh_write pr create --repo "$slug" --base "$base" --head "$branch" \
    --title "$title" --body-file - 2>&1) \
    || { echo "conveyor: $label: could not open pull request: $(sa_err_line "$out")" >&2; return 1; }
  url=$(tail -n 1 <<<"$out")
  n=${url##*/pull/}
  [[ $n =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: $label: pull request opened but link not recognized: $url" >&2; return 1; }
  SA_PR_NUM=$n SA_PR_URL=$url
  echo "conveyor: $out_prefix: pull request #$n: $url"
}

sa_pr_merge_exact() { # <slug> <pr_num> <head_sha> <label>
  local slug=$1 pr_n=$2 head_sha=$3 label=$4 out
  [[ $pr_n =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: $label: invalid pull request number \"$pr_n\"" >&2; return 1; }
  [[ $head_sha =~ ^[0-9a-f]{40}$ ]] || { echo "conveyor: $label: invalid head commit SHA \"$head_sha\"" >&2; return 1; }
  out=$(gh_write pr merge "$pr_n" --repo "$slug" --merge --match-head-commit "$head_sha" 2>&1 < /dev/null) \
    || { echo "conveyor: $label: could not merge pull request #$pr_n at ${head_sha:0:12}: $(sa_err_line "$out")" >&2; return 1; }
}

sa_workflow_add() {
  local slug yml repo_json base body
  slug=$(sa_repo_slug) || return 1
  yml=$(sa_workflow_show) || return 1
  repo_json=$(</dev/null gh_run --timeout 20 api "repos/$slug" 2>&1) \
    || { echo "conveyor: suite-machine workflow add: could not read repository $slug: $(sa_err_line "$repo_json")" >&2; return 1; }
  base=$(jq -er '.default_branch | strings | select(length > 0)' <<<"$repo_json" 2>/dev/null) \
    || { echo "conveyor: suite-machine workflow add: repository $slug has no default_branch" >&2; return 1; }
  body=$(printf '%s\n' \
    'Adds `.github/workflows/conveyor-suite.yml` for running the Conveyor release suite on GitHub Actions.' \
    '' \
    '- Trigger: `workflow_dispatch` only' \
    '- Permissions: `contents: read`' \
    '- Actions pinned to full commit SHAs; no secrets referenced' \
    '- Includes a `probe` job for checkout and setup verification')
  sa_pr_ensure "$slug" "$base" "$SA_BRANCH" "$SA_WF_PATH" "$yml" \
    "Add Conveyor release suite workflow" "$body" "Add Conveyor release suite workflow" \
    "suite-machine workflow add" "suite-machine workflow"
}

sa_probe_file() {
  printf '%s/suite-actions-probe.json\n' "${STATE%/*}"
}

sa_check_scopes() { # <slug> <repo_json> <is_private>
  local slug=$1 repo_json=$2 is_private=$3 push_ok hdr hdr_rc scopes_line has_hdr=0
  local scopes=() missing=()
  push_ok=$(jq -r 'if ((.permissions.push // false) or (.permissions.maintain // false) or (.permissions.admin // false)) then "true" else "false" end' <<<"$repo_json" 2>/dev/null)
  if [ "$push_ok" != true ]; then
    jq -cn --arg d "login lacks push permission on $slug (cannot start runs or add a workflow file)" '{need: "GitHub login", ok: false, detail: $d}'
    return 0
  fi
  hdr=$(</dev/null gh_run --timeout 20 api -i rate_limit 2>&1)
  hdr_rc=$?
  if [ "$hdr_rc" != 0 ]; then
    jq -cn --arg d "could not read token scopes: $(sa_err_line "$hdr")" '{need: "GitHub login", ok: false, detail: $d}'
    return 0
  fi
  hdr=${hdr//$'\r'/}
  local hdr_top
  hdr_top=$(awk '/^$/{exit} {print}' <<<"$hdr")
  scopes_line=$(grep -im1 '^x-oauth-scopes:' <<<"$hdr_top" | sed -E 's/^[^:]*:[[:space:]]*//' || :)
  if grep -iqE '^x-oauth-scopes:' <<<"$hdr_top"; then
    has_hdr=1
  fi
  if [ "$has_hdr" = 0 ]; then
    jq -cn '{need: "GitHub login", ok: true, detail: "push access ok (token scopes not reported; fine-grained tokens need Actions and Workflows write)"}'
    return 0
  fi
  IFS=',' read -ra scopes <<<"$scopes_line"
  local s has_wf=0 has_repo=0
  for s in "${scopes[@]}"; do
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    case $s in
      workflow) has_wf=1 ;;
      repo) has_repo=1 ;;
      public_repo) [ "$is_private" = true ] || has_repo=1 ;;
    esac
  done
  [ "$has_repo" = 1 ] || missing+=("$([ "$is_private" = true ] && echo repo || echo 'repo or public_repo')")
  [ "$has_wf" = 1 ] || missing+=(workflow)
  if [ "${#missing[@]}" -gt 0 ]; then
    local miss_txt
    miss_txt=$(printf '%s, ' "${missing[@]}")
    miss_txt=${miss_txt%, }
    jq -cn --arg d "token is missing scope(s): $miss_txt (needed to start runs and add a workflow file)" \
      '{need: "GitHub login", ok: false, detail: $d}'
  else
    jq -cn '{need: "GitHub login", ok: true, detail: "can start runs and add a workflow file"}'
  fi
}

# Set sa_check's probe fields from one snapshot. Only a pass survives without a fresh lookup.
sa_probe_lookup() {
  local id at created page=1 runs run status url conclusion
  probe_detail="invalid probe record in $pf"
  id=''
  if [ -n "$saved" ]; then
    id=$(jq -ers --arg b "$wf_blob" '
      select(length == 1) | .[0]
      | select((.blob | strings | length > 0) and (.runId | strings | length > 0))
      | if .blob == $b then .runId else "" end' <<<"$saved") || return 1
  fi
  if [ -z "$id" ]; then
    if [ "$no_create" = no-create ]; then
      probe_ok=true probe_detail="not run (this check does not start a probe)"
    else
      update=start
    fi
    return 0
  fi
  probe_run_id=$(jq -c '.runId' <<<"$saved")
  if jq -e '.state == "passed"' <<<"$saved" >/dev/null; then
    url=$(jq -r '.url // ""' <<<"$saved")
    [ -z "$url" ] || probe_url=$(jq -cn --arg u "$url" '$u')
    probe_state=passed probe_ok=true probe_detail="passed${url:+ ($url)}"
    return 0
  fi
  at=$(jq -er '.at | fromdateiso8601 | todateiso8601' <<<"$saved") || return 1
  created=$(sa_uri ">=$at")
  while :; do
    if ! runs=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/workflows/$SA_WF_FILE/runs?created=$created&per_page=100&page=$page" 2>&1); then
      probe_detail="could not read probe run: $(sa_err_line "$runs")"
      return 1
    fi
    probe_detail="invalid probe run list from GitHub on page $page"
    run=$(jq -cers --arg title "conveyor-suite $id" '
      select(length == 1) | .[0].workflow_runs | arrays
      | (map(select(.display_title == $title or .name == $title)) | first)
      // (if length == 100 then "next" else "missing" end)' <<<"$runs") || return 1
    [ "$run" = next ] || break
    page=$((page + 1))
  done
  if [ "$run" = missing ]; then
    if ! jq -en --arg at "$at" 'now >= ($at | fromdateiso8601) + 600' >/dev/null; then
      probe_state=running probe_detail="running (started $id, waiting for GitHub to list it)"
      update=complete
    elif [ "$no_create" = no-create ]; then
      probe_state=failed probe_detail="GitHub does not list the probe started at $at"
      update=complete
    else
      update=start
    fi
    return 0
  fi
  status=$(jq -er '.status | strings' <<<"$run") || return 1
  url=$(jq -r '.html_url // ""' <<<"$run")
  [ -z "$url" ] || probe_url=$(jq -cn --arg u "$url" '$u')
  if [ "$status" != completed ]; then
    probe_state=running probe_detail="running${url:+ ($url)}"
    update=complete
    return 0
  fi
  conclusion=$(jq -r '.conclusion // ""' <<<"$run")
  if [ "$conclusion" = success ]; then
    probe_state=passed probe_ok=true probe_detail="passed${url:+ ($url)}"
  else
    probe_state=failed probe_detail="failed (${conclusion:-unknown})${url:+ ($url)}"
  fi
  update=complete
}

# Serialize dispatch and status writes. Write or dispatch only for the same probe when not newer than read_us.
sa_probe_update() {
  local current='' verdict cur_state cur_url record base_ref base_sha probe_id payload out now_us at
  flock 9 || { probe_detail="could not lock $pf"; return 1; }
  if [ -e "$pf" ]; then
    current=$(cat "$pf") || { probe_detail="could not read $pf"; return 1; }
  fi
  probe_detail="could not prepare probe record for $pf"
  verdict=$(jq -rn --arg s "$saved" --arg c "$current" --argjson r "$read_us" '
    def pid: if . == "" then null else (fromjson | select(objects and (.blob | strings | length > 0) and (.runId | strings | length > 0)) | {blob, runId, at: (.at // "")}) end;
    def cmp($o):
      ($r / 1000000 | floor) as $rs | ($o.checkedAt // null) as $ca | ($o.checkedAtUs // null) as $cu
      | if $ca == null then (if $cu == null then "write" elif ($cu | type) == "number" then (if $cu > $r then "newer" else "write" end) else "changed" end)
        elif ($ca | type) == "string" then
          ($ca | try fromdateiso8601 catch null) as $cs
          | if $cs == null then "changed" elif $cs > $rs then "newer" elif $cs < $rs then "write"
            elif ($cu | type) == "number" and (($cu / 1000000 | floor) == $cs) then (if $cu > $r then "newer" else "write" end)
            else "write" end
        else "changed" end;
    if ($s | pid) != ($c | pid) then "changed" elif $c == "" then "write" else cmp($c | fromjson) end' 2>/dev/null) || verdict=changed
  if [ "$verdict" = changed ]; then
    probe_detail="probe record changed during the check, check again"
    return 1
  fi
  if [ "$verdict" = newer ]; then
    [ "$probe_run_id" != null ] || { probe_detail="probe record changed during the check, check again"; return 1; }
    cur_state=$(jq -r '(.state | strings) // ""' <<<"$current") || return 1
    case $cur_state in passed) probe_ok=true ;; failed|running) probe_ok=false ;; *) probe_detail="probe record changed during the check, check again"; return 1 ;; esac
    cur_url=$(jq -r '(.url | strings) // ""' <<<"$current") || return 1
    probe_url=null; [ -z "$cur_url" ] || probe_url=$(jq -cn --arg u "$cur_url" '$u')
    probe_state=$cur_state probe_detail="${cur_state}${cur_url:+ ($cur_url)}"
    return 0
  fi
  if [ "$update" = complete ]; then
    at=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${read_us:0:${#read_us}-6}") || return 1
    record=$(jq -c --arg state "$probe_state" --argjson url "$probe_url" --arg checkedAt "$at" --argjson checkedAtUs "$read_us" \
      '. + {$state, url: ($url // ""), $checkedAt, $checkedAtUs}' <<<"$current") || return 1
    probe_detail=$1
  else
    if ! base_ref=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${base_enc}" 2>&1) ||
       ! base_sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$base_ref" 2>/dev/null); then
      probe_detail="could not read $base head to start probe: $(sa_err_line "$base_ref")"
      return 1
    fi
    probe_id="probe-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
    payload=$(jq -cn --arg ref "$base" --arg id "$probe_id" --arg sha "$base_sha" \
      '{ref: $ref, inputs: {run_id: $id, commit: $sha, mode: "serial", at_once: "1", lists: "[]", probe: true}}') || return 1
    now_us=${EPOCHREALTIME//[!0-9]/}
    at=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${now_us:0:${#now_us}-6}") || return 1
    record=$(jq -cn --arg blob "$wf_blob" --arg runId "$probe_id" --arg at "$at" --argjson checkedAtUs "$now_us" \
      '{$blob, $runId, $at, state: "running", url: "", checkedAt: $at, $checkedAtUs}') || return 1
    if ! out=$(printf '%s' "$payload" | gh_write api "repos/$slug/actions/workflows/$SA_WF_FILE/dispatches" -X POST --input - 2>&1); then
      probe_detail="could not start probe job: $(sa_err_line "$out")"
      return 1
    fi
    probe_run_id=$(jq -cn --arg r "$probe_id" '$r')
    probe_state=running probe_detail="running (started $probe_id)"
  fi
  if ! printf '%s\n' "$record" > "$pf.new" || ! mv -f "$pf.new" "$pf"; then
    probe_detail="could not save probe record in $pf"
    return 1
  fi
}

sa_check() { # [json [no-create]]
  local json_mode=${1:-} no_create=${2:-} slug repo_json base base_enc is_private=false n=()
  local act_out act_ok=false act_detail wf_state=error wf_ok=false wf_detail wf_blob='' wf_pr=null wf_url=null
  local expected='' exp_err='' exp_rc=0 exp_ef wf_out wf_rc wf_content pr pr_n pr_url pr_err='' pr_rc=0 pr_ef
  local probe_state=not_run probe_ok=false probe_detail='not run' probe_run_id=null probe_url=null
  local pass_env='[]' pe_raw out can_probe=0

  slug=$(sa_repo_slug) || return 1
  repo_json=$(</dev/null gh_run --timeout 20 api "repos/$slug" 2>&1) \
    || { echo "conveyor: suite-machine: could not read repository $slug: $(sa_err_line "$repo_json")" >&2; return 1; }
  base=$(jq -er '.default_branch | strings | select(length > 0)' <<<"$repo_json" 2>/dev/null) \
    || { echo "conveyor: suite-machine: repository $slug has no default_branch" >&2; return 1; }
  is_private=$(jq -r 'if .private == true then "true" else "false" end' <<<"$repo_json" 2>/dev/null)
  base_enc=$(sa_uri "$base") || return 1

  # 1. Actions enabled on the repository
  act_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/permissions" 2>&1)
  if [ $? = 0 ]; then
    if jq -e '.enabled == true' <<<"$act_out" >/dev/null 2>&1; then
      act_ok=true act_detail="GitHub Actions is enabled on $slug"
    else
      act_ok=false act_detail="GitHub Actions is disabled on $slug"
    fi
  else
    act_ok=false act_detail="could not read Actions permissions: $(sa_err_line "$act_out")"
  fi
  n+=("$(jq -cn --argjson ok "$act_ok" --arg d "$act_detail" '{need: "Actions enabled", ok: $ok, detail: $d}')")

  # 2. Login can start runs and add a workflow file
  local login_need login_ok=false
  login_need=$(sa_check_scopes "$slug" "$repo_json" "$is_private") || return 1
  n+=("$login_need")
  login_ok=$(jq -r .ok <<<"$login_need")

  # 3. Workflow file on the default branch
  local check_pr=0
  exp_ef=$(mktemp) || return 1
  expected=$(sa_workflow_show 2>"$exp_ef") || exp_rc=$?
  exp_err=$(sa_err_line "$(cat "$exp_ef")")
  rm -f "$exp_ef"
  if [ "$exp_rc" != 0 ]; then
    wf_state=error wf_ok=false wf_detail="could not render local workflow template: ${exp_err:-unknown error}"
  else
    wf_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/contents/$SA_WF_PATH?ref=${base_enc}" 2>&1)
    wf_rc=$?
    if [ "$wf_rc" = 0 ]; then
      wf_blob=$(jq -r '.sha // "" | strings' <<<"$wf_out" 2>/dev/null)
      wf_content=$(jq -r '.content // "" | strings' <<<"$wf_out" 2>/dev/null | tr -d '\n\r' | sa_decode_b64)
      if [ "$(sa_strip_nl "$wf_content")" = "$(sa_strip_nl "$expected")" ]; then
        wf_state=on_default wf_ok=true wf_detail="on $base"
      else
        check_pr=1 wf_state=outdated wf_ok=false wf_detail="older than the template on $base (run conveyor.sh suite-machine workflow add)"
      fi
    elif sa_is_404 "$wf_out"; then
      check_pr=1 wf_state=missing wf_ok=false wf_detail="missing on $base (run conveyor.sh suite-machine workflow add)"
    else
      wf_state=error wf_ok=false wf_detail="could not check $SA_WF_PATH on $base: $(sa_err_line "$wf_out")"
    fi
    if [ "$check_pr" = 1 ]; then
      pr_ef=$(mktemp) || return 1
      pr=$(sa_open_pr "$slug" "$base" 2>"$pr_ef") || pr_rc=$?
      pr_err=$(sa_err_line "$(cat "$pr_ef")")
      rm -f "$pr_ef"
      if [ "$pr_rc" != 0 ]; then
        wf_state=error wf_ok=false wf_blob='' wf_detail="could not list open pull requests on $slug: ${pr_err:-unknown error}"
      elif [ -n "$pr" ]; then
        pr_n=$(jq -r '.number' <<<"$pr")
        pr_url=$(jq -r '.html_url // ""' <<<"$pr")
        wf_state=in_pr wf_ok=false wf_blob='' wf_pr=$pr_n
        [ -z "$pr_url" ] || wf_url=$(jq -cn --arg u "$pr_url" '$u')
        wf_detail="in pull request #$pr_n${pr_url:+ ($pr_url)}"
      fi
    fi
  fi
  n+=("$(jq -cn --argjson ok "$wf_ok" --arg d "$wf_detail" '{need: "Workflow file", ok: $ok, detail: $d}')")

  # 4. Probe the current workflow version again only if GitHub lost the run.
  [ "$act_ok" = true ] && [ "$login_ok" = true ] && [ "$wf_state" = on_default ] && [ -n "$wf_blob" ] && can_probe=1
  if [ "$can_probe" = 1 ]; then
    local pf saved='' update='' read_us=''
    pf=$(sa_probe_file)
    read_us=${EPOCHREALTIME//[!0-9]/}
    if [ -e "$pf" ] && { ! saved=$(cat "$pf") || [ -z "$saved" ]; }; then
      probe_state=failed probe_detail="could not read $pf or the record is empty"
    elif ! sa_probe_lookup; then
      probe_state=failed probe_ok=false
    elif [ -n "$update" ]; then
      local detail=$probe_detail
      probe_detail="could not open $pf.lock"
      if ! mkdir -p "${pf%/*}" || ! sa_probe_update "$detail" 9>>"$pf.lock"; then
        probe_state=failed probe_ok=false
      fi
    fi
  else
    local why_no_probe=() why_txt=''
    [ "$act_ok" = true ] || why_no_probe+=("Actions is not enabled")
    [ "$login_ok" = true ] || why_no_probe+=("GitHub login check failed")
    [ "$wf_state" = on_default ] || why_no_probe+=("workflow is not current on $base")
    if [ "${#why_no_probe[@]}" -gt 0 ]; then
      why_txt=$(printf '%s; ' "${why_no_probe[@]}")
      why_txt=${why_txt%; }
    else
      why_txt="workflow blob SHA is missing"
    fi
    probe_state=not_run probe_ok=false probe_detail="not run ($why_txt)"
  fi
  n+=("$(jq -cn --argjson ok "$probe_ok" --arg d "$probe_detail" '{need: "Probe job", ok: $ok, detail: $d}')")

  # 5. test.passEnv warning (stops nothing)
  if packget test.passEnv pe_raw 2>/dev/null; then
    pass_env=$(jq -c 'if type == "array" then map(strings) else [] end' <<<"$pe_raw" 2>/dev/null) || pass_env='[]'
  fi
  if [ "$(jq 'length' <<<"$pass_env")" -gt 0 ]; then
    n+=("$(jq -cn --argjson pe "$pass_env" '{need: "test.passEnv", ok: true, detail: ("not sent to GitHub Actions: " + ($pe | join(", ")))}')")
  fi

  # 6. Private repository Actions minutes note (stops nothing)
  if [ "$is_private" = true ]; then
    n+=("$(jq -cn '{need: "Actions minutes", ok: true, detail: "private repository: runs use its GitHub Actions minutes"}')")
  fi

  out=$(printf '%s\n' "${n[@]}" | jq -cs \
    --arg k "$SH_KIND" --arg nm "$SH_NAME" --argjson m "$SH_MACHINES" --argjson priv "$is_private" \
    --arg wfs "$wf_state" --argjson wfp "$wf_pr" --argjson wfu "$wf_url" --arg wfb "$wf_blob" \
    --arg ps "$probe_state" --argjson prun "$probe_run_id" --argjson purl "$probe_url" \
    --argjson pe "$pass_env" \
    '{kind: $k, name: $nm, ok: all(.[]; .ok), needs: ., cpus: null, slots: null, boxes: null,
      machines: $m, private: $priv,
      workflow: {state: $wfs, pr: $wfp, url: $wfu, blob: (if $wfb == "" then null else $wfb end)},
      probe: {state: $ps, runId: $prun, url: $purl},
      passEnvMissing: $pe}') || return 1
  if [ "$json_mode" = json ]; then
    printf '%s\n' "$out"
  else
    jq -r '"conveyor: suite-machine: the suite runs on \(.name)", (.needs[] | "\(if .ok then "ok" else "missing" end): \(.need): \(.detail)")' <<<"$out"
  fi
  jq -e .ok <<<"$out" >/dev/null
}

sa_relrec() {
  if [ -n "${SA_REC_FN:-}" ]; then "$SA_REC_FN" "$@"; return; fi
  ! declare -F relrec >/dev/null 2>&1 || [ ! -s "${RELRUN:-}" ] || relrec "$@"
}

sa_start() { # <command name>
  local ef out err rc=0
  if ! [[ ${SH_MACHINES:-} =~ ^[1-9][0-9]*$ ]] || [ "$SH_MACHINES" -lt 1 ] || [ "$SH_MACHINES" -gt 256 ]; then
    SH_WHY="invalid machines count \"${SH_MACHINES:-}\" (must be 1 to 256)"
    return 1
  fi
  ef=$(mktemp) || { SH_WHY="could not create temporary file for readiness check"; return 1; }
  out=$(sa_check json 2>"$ef") || rc=$?
  err=$(sa_err_line "$(cat "$ef")")
  rm -f "$ef"
  if [ "$rc" = 0 ] && jq -e '.ok == true' <<<"$out" >/dev/null 2>&1; then
    return 0
  fi
  if jq -e '.needs | type == "array"' <<<"$out" >/dev/null 2>&1; then
    SH_WHY=$(jq -r '[.needs[] | select(.ok != true) | "\(.need): \(.detail)"] | join("; ")' <<<"$out")
    [ -n "$SH_WHY" ] || SH_WHY="GitHub Actions readiness check failed"
  else
    SH_WHY=${err:-"GitHub Actions readiness check failed (exit $rc)"}
  fi
  return 1
}

sa_checkout() { # <command name> <commit>
  local sha=$2 slug out rc=0
  slug=$(sa_repo_slug 2>&1) || { SH_WHY=$(sa_err_line "$slug"); return 1; }
  out=$(</dev/null gh_run --timeout 20 api "repos/$slug/commits/$sha" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    if sa_is_404 "$out" || [[ $out == *"HTTP 422"* || $out == *"No commit found for SHA"* ]]; then
      SH_WHY="commit ${sha:0:12} is not on GitHub; push it first"
    else
      SH_WHY="could not check commit ${sha:0:12} on GitHub: $(sa_err_line "$out")"
    fi
    return 1
  fi
  return 0
}

. "${BASH_SOURCE[0]%/*}/suiteactions-cancel.sh" || return 1

sa_api_pages() { # <endpoint with query> <array_key> [the seconds all pages may take together]
  local ep=$1 key=$2 end=${3:+$((EPOCHSECONDS + $3))} sec=20 page=1 sep='&' total=0 got=0 acc='[]' out len
  [[ $ep == repos/* ]] || { printf 'expected repos/ endpoint, got %s\n' "$ep" >&2; return 1; }
  [[ $ep == *\?* ]] || sep='?'
  while :; do
    if [ -n "$end" ] && [ $((end - EPOCHSECONDS)) -lt 20 ]; then
      sec=$((end - EPOCHSECONDS))
      [ "$sec" -gt 0 ] || { printf 'no time left to read %s\n' "$ep" >&2; return 1; }
    fi
    out=$(</dev/null gh_run --timeout "$sec" api "repos/${ep#repos/}${sep}page=${page}" 2>&1) || { printf '%s\n' "$out" >&2; return 1; }
    total=$(jq -r '.total_count // 0' <<<"$out" 2>/dev/null) || { printf 'invalid JSON from %s\n' "$ep" >&2; return 1; }
    len=$(jq -r --arg k "$key" '(.[$k] // []) | length' <<<"$out" 2>/dev/null) || { printf 'invalid JSON from %s\n' "$ep" >&2; return 1; }
    acc=$(jq -cs --arg k "$key" '.[0] + (.[1][$k] // [])' <(printf '%s' "$acc") <(printf '%s' "$out")) || return 1
    got=$((got + len))
    if [ "$len" -eq 0 ] || [ "$got" -ge "$total" ]; then
      break
    fi
    page=$((page + 1))
  done
  printf '%s\n' "$acc"
}

sa_extract_zip() { # <zip> <dest>
  python3 - "$1" "$2" <<'PY'
import os, stat, sys, tarfile, zipfile
zpath, dest = sys.argv[1], sys.argv[2]
dest_abs = os.path.realpath(dest)
os.makedirs(dest_abs, exist_ok=True)
limit = 1024 ** 3

def unpack(archive, entries):
    total = 0
    for name, size, directory, entry in entries:
        if name.startswith(("/", "\\")) or ".." in name.split("/"):
            raise ValueError(f"unsafe path in artifact: {name}")
        target = os.path.realpath(os.path.join(dest_abs, name))
        if os.path.commonpath([dest_abs, target]) != dest_abs:
            raise ValueError(f"path escapes artifact directory: {name}")
        if size < 0:
            raise ValueError(f"negative artifact entry size: {name}")
        if size > limit - total:
            raise ValueError(f"exceeds 1 GiB artifact limit: {name}")
        if directory:
            if size:
                raise ValueError(f"nonempty directory entry in artifact: {name}")
            os.makedirs(target, exist_ok=True)
        else:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with archive(entry) as src, open(target, "xb") as dst:
                remaining = size
                while True:
                    chunk = src.read(min(65536, remaining + 1))
                    if not chunk:
                        break
                    if len(chunk) > remaining:
                        raise ValueError(f"artifact entry exceeds declared size: {name}")
                    dst.write(chunk)
                    remaining -= len(chunk)
                    total += len(chunk)
                if remaining:
                    raise ValueError(f"short artifact entry: {name}")

def zip_entries(zf):
    for info in zf.infolist():
        if stat.S_ISLNK(info.external_attr >> 16):
            raise ValueError(f"symlink entry refused in artifact zip: {info.filename}")
        yield info.filename, info.file_size, info.is_dir(), info

def tar_entries(tf):
    for member in tf:
        if not (member.isfile() or member.isdir()):
            raise ValueError(f"unsupported entry in artifact tar: {member.name}")
        yield member.name, member.size, member.isdir(), member

with zipfile.ZipFile(zpath, "r") as zf:
    unpack(zf.open, zip_entries(zf))
packed = os.path.join(dest_abs, "conveyor-suite-out.tgz")
if os.path.exists(packed):
    with tarfile.open(packed, "r:gz") as tf:
        unpack(tf.extractfile, tar_entries(tf))
PY
}

# Split newline-separated files across min(machines, count) shards, LPT using last sec in suiteruns.jsonl
# (untimed files get median of timed selected files, or 1 if none are timed). Writes $dir/<idx>.files and
# prints the JSON array of gzip+base64 encoded shard lists.
sa_shard_files() { # <files_text> <machines> <suite_record> <shards_dir>
  local ftxt=$1 machines=$2 rec=$3 sdir=$4
  local times_json='{}' split_json n i f b64 lists=()
  if [ -s "$rec" ]; then
    times_json=$(jq -cRn 'reduce (inputs | fromjson? | objects | .files? | objects | to_entries[]
      | select((.value.sec | type) == "number" and .value.sec >= 0)) as $e ({}; .[$e.key] = $e.value.sec)' "$rec" 2>/dev/null) || times_json='{}'
  fi
  split_json=$(jq -cn --arg m "$machines" --rawfile ft <(printf '%s\n' "$ftxt") --slurpfile tm <(printf '%s' "$times_json") '
    def med: sort | if length == 0 then null else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 end;
    ($ft | split("\n") | map(select(length > 0)) | unique) as $fs
    | if ($fs | length) == 0 then error("no test files") else . end
    | ($m | tonumber) as $want
    | ([($want), ($fs | length)] | min) as $n
    | $tm[0] as $tmap
    | ([$fs[] | $tmap[.] | numbers] | med // 1) as $mid
    | ([$fs[] | {f: ., t: ($tmap[.] // $mid)}] | sort_by([-.t, .f])) as $items
    | (reduce $items[] as $it (
        {tot: [range(0; $n) | 0], b: [range(0; $n) | []]};
        . as $acc
        | ([range(0; $n)] | min_by([$acc.tot[.], .])) as $k
        | .tot[$k] += $it.t
        | .b[$k] += [$it.f]
      ) | .b)') || return 1
  n=$(jq -r 'length' <<<"$split_json") || return 1
  for ((i = 0; i < n; i++)); do
    f="$sdir/$i.files"
    jq -r --argjson i "$i" '.[$i][]' <<<"$split_json" > "$f" || return 1
    b64=$(gzip -n -c "$f" | base64 | tr -d '\n\r') || return 1
    lists+=("$b64")
  done
  printf '%s\n' "${lists[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))'
}

sa_import_shard() { # <idx> <out_dir> <wt>
  local idx=$1 odir=$2 wt=$3 rc entry name had_top=0
  [ -s "$odir/wt.rc" ] || return 1
  rc=$(tr -d '[:space:]' < "$odir/wt.rc")
  [[ $rc =~ ^[0-9]+$ ]] || return 1
  if [ -d "$odir/testlog" ]; then
    for entry in "$odir/testlog"/*; do
      [ -e "$entry" ] || continue
      name=${entry##*/}
      if [ -d "$entry" ]; then
        mkdir -p "$wt.testlog/$name" && cp -pR "$entry/." "$wt.testlog/$name/" || return 1
      elif [ -f "$entry" ]; then
        cp -p "$entry" "$wt.testlog/shard-$idx-$name" || return 1
        had_top=1
      fi
    done
  fi
  if [ "$had_top" = 0 ] && [ -s "$odir/wt.test" ] && grep -qE '^(TESTRUN files=|-- (ok|FAIL) )' "$odir/wt.test"; then
    cp -p "$odir/wt.test" "$wt.testlog/shard-$idx-wt.test" || return 1
  fi
  printf '%s\n' "$rc"
}

sa_missing_shard() { # <idx> <why> <wt>
  local idx=$1 why=$2 wt=$3 f fcsv='' sfiles=()
  mapfile -t sfiles < "$wt.shards/$idx.files" 2>/dev/null || sfiles=()
  if [ "${#sfiles[@]}" -gt 0 ]; then
    fcsv=$(printf '%s, ' "${sfiles[@]}")
    fcsv=${fcsv%, }
  fi
  {
    printf 'TESTRUN files=%s\n' "${#sfiles[@]}"
    for f in "${sfiles[@]}"; do
      printf '== %s\n-- notrun %s\n-- FAIL %s\n' "$f" "$f" "$f"
    done
  } > "$wt.testlog/shard-$idx-missing.log"
  local msg="conveyor: GitHub Actions machine $idx ended with no result ($why)${fcsv:+; files: $fcsv}"
  printf '%s\n' "$msg" > "$wt.shards/$idx.msg"
  printf '%s\n' "$msg" >&2
}

sa_mark_missing() { # <count> <why> <wt> <fetched_ref>
  local n=$1 why=$2 wt=$3 i
  local -n _mfetched=$4
  for ((i = 0; i < n; i++)); do
    if [ -z "${_mfetched[$i]:-}" ]; then
      SH_MISSING=1
      sa_missing_shard "$i" "$why" "$wt"
    fi
  done
  sa_write_output "$n" "$wt"
}

sa_write_output() { # <count> <wt>
  local n=$1 wt=$2 i
  : > "$wt.test"
  for ((i = 0; i < n; i++)); do
    [ ! -f "$wt.shards/$i.msg" ] || cat "$wt.shards/$i.msg" >> "$wt.test"
    [ ! -f "$wt.shards/$i.out/wt.test" ] || cat "$wt.shards/$i.out/wt.test" >> "$wt.test"
  done
}

sa_fetch_artifacts() { # <slug> <gh_run_id> <run_id> <count> <wt> <fetched_ref> <rc_ref>
  local slug=$1 gh_rid=$2 run_id=$3 n=$4 wt=$5
  local -n _fetched=$6 _rcs=$7
  local arts a_json aid aname idx zpath odir src got_any=0
  arts=$(sa_api_pages "repos/$slug/actions/runs/$gh_rid/artifacts?per_page=100" artifacts) || return 1
  while IFS= read -r a_json; do
    [ -n "$a_json" ] || continue
    aname=$(jq -r '.name // ""' <<<"$a_json")
    aid=$(jq -r '.id // ""' <<<"$a_json")
    [[ $aname == "conveyor-suite-${run_id}-"* ]] || continue
    idx=${aname#"conveyor-suite-${run_id}-"}
    [[ $idx =~ ^[0-9]+$ ]] && [ "$idx" -lt "$n" ] || continue
    [ -z "${_fetched[$idx]:-}" ] || continue
    [[ $aid =~ ^[1-9][0-9]*$ ]] || continue
    zpath="$wt.shards/$idx.zip"
    odir="$wt.shards/$idx.out"
    rm -rf "$odir" "$zpath"
    # Binary zip output goes directly to a file (not $(...)); keep the GET call alone on its line.
    if {
      </dev/null gh_run --timeout 60 api "repos/$slug/actions/artifacts/$aid/zip"
    } > "$zpath" 2>/dev/null \
      && sa_extract_zip "$zpath" "$odir" 2>"$wt.shards/$idx.unpack.err" \
      && src=$(sa_import_shard "$idx" "$odir" "$wt"); then
      _fetched[$idx]=1
      _rcs[$idx]=$src
      got_any=1
    else
      rm -rf "$odir"
    fi
    rm -f "$zpath"
  done < <(jq -c '.[]' <<<"$arts")
  [ "$got_any" = 1 ] && return 0 || return 2
}

sa_collect_files() { # <wt> <alone>
  local wt=$1 alone=$2 fs='' req='' bad=''
  fs=$(testtracked "$wt") || return 1
  if [ -n "${SUITERUNNERS:-}" ] || [ -n "${TESTRUNNERS:-}" ]; then
    fs=$(printf '%s\n' "$fs" | grep -vxFf <(printf '%s\n%s\n' "${SUITERUNNERS:-}" "${TESTRUNNERS:-}" | grep .) || :)
  fi
  if [ "$alone" = alone ]; then
    [ -s "$wt.rerun" ] || return 1
    req=$(awk -F'\t' '$1 == "fail" && $2 != "" { print $2 }' "$wt.rerun" | awk '!seen[$0]++')
    [ -n "$req" ] || return 1
    if [ -z "$fs" ]; then
      bad=$req
    else
      bad=$(printf '%s\n' "$req" | grep -vxFf <(printf '%s\n' "$fs") || :)
    fi
    if [ -n "$bad" ]; then
      printf 'conveyor: cannot rerun non-test or missing path on GitHub Actions: %s\n' "$(paste -sd ', ' - <<<"$bad")" >&2
      return 1
    fi
    printf '%s\n' "$req"
    return 0
  fi
  if [ -n "${CONVEYOR_SUITE_FILES:-}" ]; then
    [ -f "$CONVEYOR_SUITE_FILES" ] || return 1
    req=$(awk 'NF && !seen[$0]++' "$CONVEYOR_SUITE_FILES")
    [ -n "$req" ] && [ -n "$fs" ] || return 0
    printf '%s\n' "$req" | grep -xFf <(printf '%s\n' "$fs") || :
    return 0
  fi
  printf '%s\n' "$fs"
}

sa_tests() { # <worktree> <field> [alone]
  local wt=$1 alone=${3:-} slug sha base repo_json ftxt machines mode at_once lists_json n
  local run_id disp_payload disp_out lim poll t0 at pr='' fails=0 last_err=''
  local gh_rid='' gh_url='' run_out run_status='' run_conc='' jobs_json j_done=0 j_running=0 j_failed=0
  local overall_rc=0 i cmsg=''
  local -A fetched=() rcs=()
  SH_MISSING=''
  lim=${TEST_TIMEOUT:-}
  [[ $lim =~ ^[1-9][0-9]*$ ]] || lim=3600
  poll=${CONVEYOR_ACTIONS_POLL_SEC:-20}
  [[ $poll =~ ^[0-9]+$ ]] || poll=20

  rm -rf "$wt.test" "$wt.testlog" "$wt.rc" "$wt.live" "$wt.shards"
  mkdir -p "$wt.testlog" "$wt.shards" && : > "$wt.test" || return 1

  slug=$(sa_repo_slug 2>&1) || { printf 'conveyor: %s\n' "$(sa_err_line "$slug")" > "$wt.test"; return 1; }
  sha=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || { printf 'conveyor: could not read commit in %s\n' "$wt" > "$wt.test"; return 1; }
  repo_json=$(</dev/null gh_run --timeout 20 api "repos/$slug" 2>&1) \
    || { printf 'conveyor: could not read repository %s: %s\n' "$slug" "$(sa_err_line "$repo_json")" > "$wt.test"; return 1; }
  base=$(jq -er '.default_branch | strings | select(length > 0)' <<<"$repo_json" 2>/dev/null) \
    || { printf 'conveyor: repository %s has no default_branch\n' "$slug" > "$wt.test"; return 1; }

  local f_ef f_err
  f_ef=$(mktemp) || { printf 'conveyor: could not create temporary file to list test files\n' > "$wt.test"; rm -rf "$wt.shards"; return 1; }
  if ! ftxt=$(sa_collect_files "$wt" "$alone" 2>"$f_ef"); then
    f_err=$(sa_err_line "$(cat "$f_ef")")
    rm -f "$f_ef"
    printf '%s\n' "${f_err:-conveyor: could not list test files for GitHub Actions}" > "$wt.test"
    rm -rf "$wt.shards"
    return 1
  fi
  rm -f "$f_ef"
  if [ -z "$(tr -d '[:space:]' <<<"$ftxt")" ]; then
    printf 'TESTRUN files=0\n' > "$wt.test"
    rm -rf "$wt.shards"
    return 0
  fi

  if [ "$alone" = alone ]; then
    local need_m cap_m=${SH_MACHINES:-}
    need_m=$(grep -c . <<<"$ftxt")
    if [[ $cap_m =~ ^[1-9][0-9]*$ ]] && [ "$need_m" -gt "$cap_m" ]; then
      machines=$cap_m
    else
      machines=$need_m
    fi
    mode=serial
    at_once=1
  else
    machines=${SH_MACHINES:-12}
    mode=${CONVEYOR_SUITE_MODE:-serial}
    at_once=1
    [ "$mode" != parallel ] || at_once=$CONVEYOR_SUITE_AT_ONCE
  fi

  lists_json=$(sa_shard_files "$ftxt" "$machines" "${CONVEYOR_SUITE_RECORD:-${SUITERUNS:-}}" "$wt.shards") \
    && n=$(jq -r 'length' <<<"$lists_json") && [[ $n =~ ^[1-9][0-9]*$ ]] \
    || { printf 'conveyor: could not split test files across GitHub Actions machines\n' > "$wt.test"; rm -rf "$wt.shards"; return 1; }

  local file_mode=false
  [ "${CONVEYOR_SUITE_FILE_MODE:-}" != 1 ] || file_mode=true
  run_id="rel-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  disp_payload=$(jq -cn --arg ref "$base" --arg id "$run_id" --arg sha "$sha" --arg mode "$mode" --arg at "$at_once" --arg lists "$lists_json" --argjson fm "$file_mode" \
    '{ref: $ref, inputs: ({run_id: $id, commit: $sha, mode: $mode, at_once: $at, lists: $lists, probe: false} + (if $fm then {file_mode: true} else {} end))}') || return 1
  disp_out=$(printf '%s' "$disp_payload" | gh_write api "repos/$slug/actions/workflows/$SA_WF_FILE/dispatches" -X POST --input - 2>&1) \
    || { printf 'conveyor: could not start suite on GitHub Actions: %s\n' "$(sa_err_line "$disp_out")" > "$wt.test"; rm -rf "$wt.shards"; return 1; }

  sa_relrec --arg id "$run_id" --arg wf "$SA_WF_FILE" --argjson n "$n" \
    '.machine.run = null | .machine.runId = $id | .machine.workflow = $wf | .machine.url = null | .machine.machines = $n | .machine.done = 0 | .machine.running = 0 | .machine.failed = 0'

  at=$(date -u +%FT%TZ)
  t0=$SECONDS
  while :; do
    if [ -z "$gh_rid" ]; then
      if run_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/workflows/$SA_WF_FILE/runs?per_page=20" 2>&1); then
        fails=0
        local robj
        robj=$(jq -c --arg id "$run_id" '(.workflow_runs // []) | map(select(((.display_title // "") | contains($id)) or ((.name // "") | contains($id)))) | first // empty' <<<"$run_out" 2>/dev/null)
        if [ -n "$robj" ]; then
          gh_rid=$(jq -r '.id // ""' <<<"$robj")
          gh_url=$(jq -r '.html_url // ""' <<<"$robj")
          if [ -n "$gh_rid" ]; then
            sa_relrec --argjson r "$gh_rid" --arg u "$gh_url" \
              '.machine.run = $r | .machine.url = (if $u == "" then null else $u end)'
            continue
          fi
        fi
      else
        fails=$((fails + 1))
        last_err=$(sa_err_line "$run_out")
      fi
    else
      local r_ok=1 art_rc=0 sjobs_json=''
      jobs_json=''
      if run_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/runs/$gh_rid" 2>&1) \
        && jobs_json=$(sa_api_pages "repos/$slug/actions/runs/$gh_rid/jobs?per_page=100" jobs 2>&1); then
        run_status=$(jq -r '.status // ""' <<<"$run_out" 2>/dev/null)
        run_conc=$(jq -r '.conclusion // ""' <<<"$run_out" 2>/dev/null)
        sjobs_json=$(jq -c '[.[] | select(.name != "probe" or .conclusion != "skipped")]' <<<"$jobs_json" 2>/dev/null) || sjobs_json='[]'
        j_done=$(jq -r '[.[] | select(.status == "completed")] | length' <<<"$sjobs_json" 2>/dev/null)
        j_running=$(jq -r '[.[] | select(.status == "in_progress")] | length' <<<"$sjobs_json" 2>/dev/null)
        j_failed=$(jq -r '[.[] | select(.status == "completed" and .conclusion != "success")] | length' <<<"$sjobs_json" 2>/dev/null)
        sa_relrec --argjson d "$j_done" --argjson r "$j_running" --argjson f "$j_failed" --argjson n "$n" \
          '.machine.done = $d | .machine.running = $r | .machine.failed = $f | .machine.machines = $n'
        if [ "$j_done" -gt 0 ] || [ "$run_status" = completed ]; then
          art_rc=0
          sa_fetch_artifacts "$slug" "$gh_rid" "$run_id" "$n" "$wt" fetched rcs 2>"$wt.shards/art.err" || art_rc=$?
          if [ "$art_rc" = 0 ]; then
            pr=$(date -u +%FT%TZ)
            sa_relrec '.machine.artifacts = (.machine.artifacts // 0) + 1'
          elif [ "$art_rc" = 2 ]; then
            :
          else
            r_ok=0
            last_err=$(sa_err_line "$(cat "$wt.shards/art.err" 2>/dev/null)")
            [ -n "$last_err" ] || last_err="could not list GitHub Actions artifacts"
          fi
          rm -f "$wt.shards/art.err"
        fi
      else
        r_ok=0
        last_err=$(sa_err_line "${jobs_json:-$run_out}")
      fi
      if [ "$r_ok" = 0 ]; then
        fails=$((fails + 1))
      else
        fails=0
        [ "$run_status" != completed ] || break
      fi
    fi

    local now
    now=$(date -u +%FT%TZ)
    jq -cn --arg at "$at" --arg l "$now" --arg p "$pr" '{step: "test", at: $at, last: $l, progress: $p}' > "$wt.live.tmp" && mv -f "$wt.live.tmp" "$wt.live"

    if [ "$fails" -ge 6 ]; then
      SH_MISSING=1
      if [ -n "$gh_rid" ]; then
        cmsg=$(sa_cancel_run "$slug" "$gh_rid") || :
      else
        cmsg="no GitHub run id was listed yet"
      fi
      sa_mark_missing "$n" "6 failed reads in a row" "$wt" fetched
      local ferr="conveyor: GitHub stopped answering after 6 failed reads in a row while the suite ran on $SH_NAME: ${last_err:-read failed}; $cmsg"
      printf '%s\n' "$ferr" >> "$wt.test"
      printf '%s\n' "$ferr" >&2
      rm -rf "$wt.shards"
      return 1
    fi

    if [ $((SECONDS - t0)) -ge "$lim" ]; then
      if [ -n "$gh_rid" ]; then
        cmsg=$(sa_cancel_run "$slug" "$gh_rid") || :
      else
        cmsg="no GitHub run id was listed yet"
      fi
      sa_mark_missing "$n" "timed out" "$wt" fetched
      local terr="conveyor: the suite ran past its time limit, $lim s (testTimeout), on $SH_NAME and $cmsg"
      printf '%s\n' "$terr" >> "$wt.test"
      printf '%s\n' "$terr" >&2
      rm -rf "$wt.shards"
      return 124
    fi

    [ "$poll" -le 0 ] || sleep "$poll"
  done

  for ((i = 0; i < n; i++)); do
    if [ -z "${fetched[$i]:-}" ]; then
      SH_MISSING=1
      overall_rc=1
      local why='no artifact'
      [ ! -s "$wt.shards/$i.unpack.err" ] || why="cannot unpack artifact: $(sa_err_line "$(<"$wt.shards/$i.unpack.err")")"
      [ "$run_conc" != cancelled ] || why='cancelled'
      sa_missing_shard "$i" "$why" "$wt"
    elif [ "${rcs[$i]}" != 0 ]; then
      overall_rc=1
    fi
  done
  sa_write_output "$n" "$wt"
  rm -rf "$wt.shards"
  return "$overall_rc"
}
