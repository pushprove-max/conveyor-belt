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
  local ws='' tf='' out
  [ -r "$SA_TEMPLATE" ] || { echo "conveyor: suite-machine workflow: template $SA_TEMPLATE cannot be read" >&2; return 1; }
  packget worktree.setup ws test.full tf || { echo "conveyor: suite-machine workflow: the pack's worktree.setup or test.full cannot be read" >&2; return 1; }
  [ -n "$tf" ] || { echo "conveyor: suite-machine workflow: the pack's test.full is not set" >&2; return 1; }
  out=$(jq -Rrs --arg s "$ws" --arg t "$tf" \
    'split("__WORKTREE_SETUP__") | join($s | tojson) | split("__TEST_FULL__") | join($t | tojson) | sub("\n$"; "")' \
    "$SA_TEMPLATE") || { echo "conveyor: suite-machine workflow: template rendering failed" >&2; return 1; }
  printf '%s\n' "$out"
}

sa_open_pr() { # <slug> <default_branch>
  local slug=$1 base=$2 owner=${1%%/*} base_enc out rc
  base_enc=$(sa_uri "$base") || return 1
  out=$(</dev/null gh_run --timeout 20 api "repos/$slug/pulls?state=open&head=${owner}:${SA_BRANCH}&base=${base_enc}&per_page=20" 2>&1)
  rc=$?
  [ "$rc" = 0 ] || { printf '%s\n' "$out" >&2; return 1; }
  jq -c 'arrays | map(select(.head.ref == $b and .head.repo.full_name == $s)) | first // empty' \
    --arg b "$SA_BRANCH" --arg s "$slug" <<<"$out" || return 1
}

sa_privacy_check_yaml() { # <yaml> <slug>
  local yml=$1 slug=$2 mode terms='' tf hits rc
  declare -F privmode >/dev/null 2>&1 || return 0
  mode=$(privmode) || { echo "conveyor: suite-machine workflow add: privacy mode could not be read; nothing posted" >&2; return 3; }
  if declare -F privhere >/dev/null 2>&1; then
    privhere "$slug" "api repos/$slug/contents/$SA_WF_PATH" api "repos/$slug/contents/$SA_WF_PATH" -X PUT --input - || mode=public
  fi
  [ "$mode" = public ] || return 0
  if declare -F termsnamed >/dev/null 2>&1 && termsnamed; then
    terms=$(termsfile 2>/dev/null || :)
    [ -n "$terms" ] || { echo "conveyor: suite-machine workflow add: the host file's terms file cannot be read; nothing posted" >&2; return 3; }
  else
    terms=$(termsfile 2>/dev/null || :)
  fi
  tf=$(mktemp) || return 1
  printf '%s\n' "$yml" > "$tf"
  hits=$("$CODE/privacy/check.sh" ${terms:+--terms "$terms"} "$tf")
  rc=$?
  rm -f "$tf"
  if [ "$rc" -gt 1 ]; then
    echo "conveyor: suite-machine workflow add: the privacy check failed; nothing posted" >&2
    return 3
  fi
  if [ -n "$hits" ]; then
    echo "conveyor: suite-machine workflow add: privacy check refused workflow file: ${hits//$'\n'/; }" >&2
    return 3
  fi
}

sa_workflow_add() {
  local slug yml repo_json base base_enc pr pr_n pr_url base_ref base_sha
  local br_out br_rc wf_out wf_rc existing_sha='' existing_content='' b64 payload out url n
  slug=$(sa_repo_slug) || return 1
  yml=$(sa_workflow_show) || return 1
  repo_json=$(</dev/null gh_run --timeout 20 api "repos/$slug" 2>&1) \
    || { echo "conveyor: suite-machine workflow add: could not read repository $slug: $(sa_err_line "$repo_json")" >&2; return 1; }
  base=$(jq -er '.default_branch | strings | select(length > 0)' <<<"$repo_json" 2>/dev/null) \
    || { echo "conveyor: suite-machine workflow add: repository $slug has no default_branch" >&2; return 1; }
  [ "$SA_BRANCH" != "$base" ] || { echo "conveyor: suite-machine workflow add: refusing to write to default branch $base" >&2; return 1; }

  pr=$(sa_open_pr "$slug" "$base") || { echo "conveyor: suite-machine workflow add: could not list open pull requests on $slug" >&2; return 1; }
  if [ -n "$pr" ]; then
    pr_n=$(jq -r '.number' <<<"$pr")
    pr_url=$(jq -r '.html_url // ""' <<<"$pr")
    echo "conveyor: suite-machine workflow: pull request #$pr_n: $pr_url"
    return 0
  fi

  sa_privacy_check_yaml "$yml" "$slug" || return $?

  base_enc=$(sa_uri "$base") || return 1
  base_ref=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${base_enc}" 2>&1) \
    || { echo "conveyor: suite-machine workflow add: could not read $base head: $(sa_err_line "$base_ref")" >&2; return 1; }
  base_sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$base_ref" 2>/dev/null) \
    || { echo "conveyor: suite-machine workflow add: could not parse $base commit SHA" >&2; return 1; }

  br_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${SA_BRANCH}" 2>&1)
  br_rc=$?
  if [ "$br_rc" != 0 ]; then
    if ! sa_is_404 "$br_out"; then
      echo "conveyor: suite-machine workflow add: could not read branch $SA_BRANCH: $(sa_err_line "$br_out")" >&2
      return 1
    fi
    out=$(gh_write api "repos/$slug/git/refs" -X POST -f "ref=refs/heads/$SA_BRANCH" -f "sha=$base_sha" 2>&1) \
      || { echo "conveyor: suite-machine workflow add: could not create branch $SA_BRANCH: $(sa_err_line "$out")" >&2; return 1; }
  fi

  wf_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/contents/$SA_WF_PATH?ref=${SA_BRANCH}" 2>&1)
  wf_rc=$?
  if [ "$wf_rc" = 0 ]; then
    existing_sha=$(jq -r '.sha // "" | strings' <<<"$wf_out" 2>/dev/null)
    existing_content=$(jq -r '.content // "" | strings' <<<"$wf_out" 2>/dev/null | tr -d '\n\r' | sa_decode_b64)
  elif ! sa_is_404 "$wf_out"; then
    echo "conveyor: suite-machine workflow add: could not read $SA_WF_PATH on $SA_BRANCH: $(sa_err_line "$wf_out")" >&2
    return 1
  fi

  if [ -z "$existing_sha" ] || [ "$(sa_strip_nl "$existing_content")" != "$(sa_strip_nl "$yml")" ]; then
    b64=$(printf '%s\n' "$yml" | base64 | tr -d '\n\r') || return 1
    payload=$(jq -cn --arg m "Add Conveyor release suite workflow" --arg b "$SA_BRANCH" --arg c "$b64" --arg s "$existing_sha" \
      '{message: $m, branch: $b, content: $c} + (if $s != "" then {sha: $s} else {} end)') || return 1
    out=$(printf '%s' "$payload" | gh_write api "repos/$slug/contents/$SA_WF_PATH" -X PUT --input - 2>&1) \
      || { echo "conveyor: suite-machine workflow add: could not write $SA_WF_PATH on $SA_BRANCH: $(sa_err_line "$out")" >&2; return 1; }
  fi

  local body
  body=$(printf '%s\n' \
    'Adds `.github/workflows/conveyor-suite.yml` for running the Conveyor release suite on GitHub Actions.' \
    '' \
    '- Trigger: `workflow_dispatch` only' \
    '- Permissions: `contents: read`' \
    '- Actions pinned to full commit SHAs; no secrets referenced' \
    '- Includes a `probe` job for checkout and setup verification')
  out=$(printf '%s' "$body" | gh_write pr create --repo "$slug" --base "$base" --head "$SA_BRANCH" \
    --title "Add Conveyor release suite workflow" --body-file - 2>&1) \
    || { echo "conveyor: suite-machine workflow add: could not open pull request: $(sa_err_line "$out")" >&2; return 1; }
  url=$(tail -n 1 <<<"$out")
  n=${url##*/pull/}
  [[ $n =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: suite-machine workflow add: pull request opened but link not recognized: $url" >&2; return 1; }
  echo "conveyor: suite-machine workflow: pull request #$n: $url"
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
        wf_state=outdated wf_ok=false wf_detail="older than the template on $base (run conveyor.sh suite-machine workflow add)"
      fi
    elif sa_is_404 "$wf_out"; then
      pr_ef=$(mktemp) || return 1
      pr=$(sa_open_pr "$slug" "$base" 2>"$pr_ef") || pr_rc=$?
      pr_err=$(sa_err_line "$(cat "$pr_ef")")
      rm -f "$pr_ef"
      if [ "$pr_rc" != 0 ]; then
        wf_state=error wf_ok=false wf_detail="could not list open pull requests on $slug: ${pr_err:-unknown error}"
      elif [ -n "$pr" ]; then
        pr_n=$(jq -r '.number' <<<"$pr")
        pr_url=$(jq -r '.html_url // ""' <<<"$pr")
        wf_state=in_pr wf_ok=false wf_pr=$pr_n
        [ -z "$pr_url" ] || wf_url=$(jq -cn --arg u "$pr_url" '$u')
        wf_detail="in pull request #$pr_n${pr_url:+ ($pr_url)}"
      else
        wf_state=missing wf_ok=false wf_detail="missing on $base (run conveyor.sh suite-machine workflow add)"
      fi
    else
      wf_state=error wf_ok=false wf_detail="could not check $SA_WF_PATH on $base: $(sa_err_line "$wf_out")"
    fi
  fi
  n+=("$(jq -cn --argjson ok "$wf_ok" --arg d "$wf_detail" '{need: "Workflow file", ok: $ok, detail: $d}')")

  # 4. Probe job: start once for each new version (blob SHA) of the current workflow file on the default branch
  [ "$act_ok" = true ] && [ "$login_ok" = true ] && [ "$wf_state" = on_default ] && [ -n "$wf_blob" ] && can_probe=1
  if [ "$can_probe" = 1 ]; then
    local pf saved_blob='' saved_id='' runs_out run_obj r_status r_conc r_url
    pf=$(sa_probe_file)
    if [ -s "$pf" ]; then
      saved_blob=$(jq -r '.blob // "" | strings' "$pf" 2>/dev/null)
      saved_id=$(jq -r '.runId // "" | strings' "$pf" 2>/dev/null)
    fi
    if [ "$saved_blob" = "$wf_blob" ] && [ -n "$saved_id" ]; then
      probe_run_id=$(jq -cn --arg r "$saved_id" '$r')
      runs_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/workflows/$SA_WF_FILE/runs?per_page=20" 2>&1)
      if [ $? = 0 ]; then
        run_obj=$(jq -c --arg id "$saved_id" '(.workflow_runs // []) | map(select(((.display_title // "") | contains($id)) or ((.name // "") | contains($id)))) | first // empty' <<<"$runs_out" 2>/dev/null)
        if [ -n "$run_obj" ]; then
          r_status=$(jq -r '.status // ""' <<<"$run_obj")
          r_conc=$(jq -r '.conclusion // ""' <<<"$run_obj")
          r_url=$(jq -r '.html_url // ""' <<<"$run_obj")
          [ -z "$r_url" ] || probe_url=$(jq -cn --arg u "$r_url" '$u')
          if [ "$r_status" = completed ] && [ "$r_conc" = success ]; then
            probe_state=passed probe_ok=true probe_detail="passed${r_url:+ ($r_url)}"
          elif [ "$r_status" = completed ]; then
            probe_state=failed probe_ok=false probe_detail="failed (${r_conc:-unknown})${r_url:+ ($r_url)}"
          else
            probe_state=running probe_ok=false probe_detail="running${r_url:+ ($r_url)}"
          fi
        else
          probe_state=running probe_ok=false probe_detail="running (started $saved_id, waiting for GitHub to list it)"
        fi
      else
        probe_state=failed probe_ok=false probe_detail="could not read probe run: $(sa_err_line "$runs_out")"
      fi
    elif [ "$no_create" = no-create ]; then
      probe_state=not_run probe_ok=true probe_detail="not run (this check does not start a probe)"
    else
      local base_ref base_sha probe_id disp_payload disp_out now
      base_ref=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${base_enc}" 2>&1)
      if [ $? = 0 ] && base_sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$base_ref" 2>/dev/null); then
        probe_id="probe-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
        disp_payload=$(jq -cn --arg ref "$base" --arg id "$probe_id" --arg sha "$base_sha" \
          '{ref: $ref, inputs: {run_id: $id, commit: $sha, mode: "serial", at_once: "1", lists: "[]", probe: true}}')
        disp_out=$(printf '%s' "$disp_payload" | gh_write api "repos/$slug/actions/workflows/$SA_WF_FILE/dispatches" -X POST --input - 2>&1)
        if [ $? = 0 ]; then
          now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
          mkdir -p "${pf%/*}" && jq -cn --arg b "$wf_blob" --arg id "$probe_id" --arg at "$now" '{blob: $b, runId: $id, at: $at}' > "$pf.new" && mv -f "$pf.new" "$pf"
          probe_run_id=$(jq -cn --arg r "$probe_id" '$r')
          probe_state=running probe_ok=false probe_detail="running (started $probe_id)"
        else
          probe_state=failed probe_ok=false probe_detail="could not start probe job: $(sa_err_line "$disp_out")"
        fi
      else
        probe_state=failed probe_ok=false probe_detail="could not read $base head to start probe: $(sa_err_line "$base_ref")"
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
