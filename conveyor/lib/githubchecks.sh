# SPDX-License-Identifier: Apache-2.0
# GitHub checks workflow setup (part 1): list workflows and checks, render card checks workflow,
# patch existing workflows with workflow_dispatch/conveyor_run/run-name, draft deploy test workflows
# with a read-only builder-seat session (untrusted output validated strictly), and run resumable
# PR -> merge -> wait -> test-dispatch setup reusing lib/suiteactions.sh helpers.
# Sourced by commands/github-checks.sh. All GitHub writes go through gh_write() (lib/issues.sh).

GHC_CARD_WF_FILE='conveyor-card-checks.yml'
GHC_CARD_WF_PATH=".github/workflows/$GHC_CARD_WF_FILE"
GHC_DEPLOY_WF_FILE='conveyor-deploy-checks.yml'
GHC_DEPLOY_WF_PATH=".github/workflows/$GHC_DEPLOY_WF_FILE"
GHC_CARD_TEMPLATE="$CODE/lib/conveyor-card-checks.yml"
GHC_YAML_PY="$CODE/pylib/ghchecks_yaml.py"

ghc_state_dir() {
  printf '%s/github-checks\n' "${STATE%/*}"
}

ghc_draft_file() {
  printf '%s/deploy-draft.json\n' "$(ghc_state_dir)"
}

ghc_setup_file() { # <purpose>
  printf '%s/%s-setup.json\n' "$(ghc_state_dir)" "$1"
}

ghc_branch_for() { # <purpose>
  printf 'conveyor/checks-%s-workflow\n' "$1"
}

ghc_yaml() { # <subcommand> [args...] (reads YAML/JSON on stdin)
  python3 -S -I "$GHC_YAML_PY" "$@"
}

ghc_repo() { # <slug>
  local repo_json
  repo_json=$(</dev/null gh_run --timeout 20 api "repos/$1" 2>&1) \
    || { echo "conveyor: github-checks: could not read repository $1: $(sa_err_line "$repo_json")" >&2; return 1; }
  jq -ce 'select(.default_branch | type == "string" and length > 0) | {default_branch, private}' <<<"$repo_json" 2>/dev/null \
    || { echo "conveyor: github-checks: repository $1 has no default_branch" >&2; return 1; }
}

ghc_default_branch() { # <slug>
  local repo_json
  repo_json=$(ghc_repo "$1") && jq -r .default_branch <<<"$repo_json"
}

# The step that ghc_setup() takes; a job of the Board (GHC_JOB) records it (lib/ghcjobs.sh).
ghc_step() { # <pr|merge|wait|dispatch> <1 when this setup adds the file>
  [ -z "${GHC_JOB:-}" ] || ghc_job_step "$@"
}

ghc_norm_wf_path() { # <file>
  local f=$1
  [ -n "$f" ] || { echo "conveyor: github-checks: workflow file name is required" >&2; return 2; }
  [[ $f != /* && $f != *$'\n'* && $f != *$'\r'* && $f != *'..'* ]] \
    || { echo "conveyor: github-checks: invalid workflow path \"$f\"" >&2; return 2; }
  case $f in
    .github/workflows/*) ;;
    */*) echo "conveyor: github-checks: workflow file \"$f\" must be under .github/workflows/" >&2; return 2 ;;
    *) f=".github/workflows/$f" ;;
  esac
  [[ $f =~ ^\.github/workflows/[A-Za-z0-9._-]+\.(yml|yaml)$ ]] \
    || { echo "conveyor: github-checks: invalid workflow file name \"$f\"" >&2; return 2; }
  printf '%s\n' "$f"
}

ghc_fetch_file() { # <slug> <ref> <wf_path>
  local slug=$1 ref=$2 wf_path=$3 ref_enc out rc=0
  ref_enc=$(sa_uri "$ref") || return 1
  out=$(</dev/null gh_run --timeout 20 api "repos/$slug/contents/$wf_path?ref=${ref_enc}" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    if sa_is_404 "$out"; then
      echo "conveyor: github-checks: $wf_path was not found on $ref" >&2
      return 3
    fi
    echo "conveyor: github-checks: could not read $wf_path on $ref: $(sa_err_line "$out")" >&2
    return 1
  fi
  jq -r '.content // "" | strings' <<<"$out" 2>/dev/null | tr -d '\n\r' | sa_decode_b64
}

ghc_parse_os_list() { # <csv> -> prints compact JSON array of GitHub runner labels
  local raw=${1:-linux} parts=() out=() item label
  local -A seen=()
  [ -n "$raw" ] || { echo "conveyor: github-checks: --os must not be empty" >&2; return 2; }
  IFS=',' read -ra parts <<<"$raw"
  [ "${#parts[@]}" -gt 0 ] || { echo "conveyor: github-checks: --os must not be empty" >&2; return 2; }
  for item in "${parts[@]}"; do
    case $item in
      linux) label='ubuntu-latest' ;;
      windows) label='windows-latest' ;;
      macos) label='macos-latest' ;;
      *) echo "conveyor: github-checks: unknown OS \"$item\" (expected linux, windows, or macos)" >&2; return 2 ;;
    esac
    [ -z "${seen[$item]+x}" ] || { echo "conveyor: github-checks: duplicate OS \"$item\"" >&2; return 2; }
    seen[$item]=1
    out+=("$label")
  done
  printf '%s\n' "${out[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))'
}

ghc_show_card_new() { # [os_csv]
  local os_csv=${1:-linux} os_json ws='' tf='' out
  sa_repo_slug >/dev/null || return 1
  os_json=$(ghc_parse_os_list "$os_csv") || return $?
  [ -r "$GHC_CARD_TEMPLATE" ] || { echo "conveyor: github-checks: template $GHC_CARD_TEMPLATE cannot be read" >&2; return 1; }
  packget worktree.setup ws test.full tf || { echo "conveyor: github-checks: the pack's worktree.setup or test.full cannot be read" >&2; return 1; }
  [ -n "$tf" ] || { echo "conveyor: github-checks: the pack's test.full is not set" >&2; return 1; }
  out=$(jq -Rrs --arg s "$ws" --arg t "$tf" --arg os "$os_json" \
    'split("__WORKTREE_SETUP__") | join($s | tojson) | split("__TEST_FULL__") | join($t | tojson) | split("__RUNNER_OS_LIST__") | join($os) | sub("\n$"; "")' \
    "$GHC_CARD_TEMPLATE") || { echo "conveyor: github-checks: template rendering failed" >&2; return 1; }
  printf '%s\n' "$out"
}

ghc_show_use() { # <purpose> <file> [json_out]
  local purpose=$1 file=$2 want_json=${3:-} slug base wf_path content patched rc=0
  slug=$(sa_repo_slug) || return 1
  wf_path=$(ghc_norm_wf_path "$file") || return $?
  base=$(ghc_default_branch "$slug") || return 1
  content=$(ghc_fetch_file "$slug" "$base" "$wf_path") || return 1
  patched=$(printf '%s' "$content" | ghc_yaml patch-use "$wf_path" "$purpose" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    echo "conveyor: github-checks: could not patch $wf_path: $(sa_err_line "$patched")" >&2
    return 1
  fi
  if [ "$want_json" = json ]; then
    printf '%s\n' "$patched"
    return 0
  fi
  if [ "$(jq -r .changed <<<"$patched")" = true ]; then
    jq -r .diff <<<"$patched"
  else
    echo "conveyor: github-checks: $wf_path needs no change; this is the file" >&2
    jq -r .content <<<"$patched"
  fi
}

ghc_branch_checks() { # <slug> <branch>
  local slug=$1 branch=$2 br_enc ref_out sha runs_out st_out rc=0
  br_enc=$(sa_uri "$branch") || return 1
  ref_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${br_enc}" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    sa_is_404 "$ref_out" && { printf '[]\n'; return 0; }
    echo "conveyor: github-checks: could not read branch $branch: $(sa_err_line "$ref_out")" >&2
    return 1
  fi
  sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$ref_out" 2>/dev/null) || { printf '[]\n'; return 0; }
  runs_out=$(sa_api_pages "repos/$slug/commits/$sha/check-runs?per_page=100" check_runs 2>&1) \
    || { echo "conveyor: github-checks: could not read check runs on $branch (${sha:0:12}): $(sa_err_line "$runs_out")" >&2; return 1; }
  st_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/commits/$sha/statuses?per_page=100" 2>&1) \
    || { echo "conveyor: github-checks: could not read commit statuses on $branch (${sha:0:12}): $(sa_err_line "$st_out")" >&2; return 1; }
  jq -cn --arg b "$branch" --arg s "$sha" --argjson runs "$runs_out" --argjson sts "$st_out" '
    [($runs[] | select(.name != "conveyor/release-suite")
      | {name: .name, kind: "check_run", branch: $b, sha: $s, state: (.conclusion // .status // "unknown")}),
     ($sts[] | select(.context != "conveyor/release-suite")
      | {name: .context, kind: "status", branch: $b, sha: $s, state: (.state // "unknown")})]'
}

ghc_list() { # [json]
  local want_json=${1:-} slug base base_enc ls_out ls_rc=0 wf_list='[]' entry fname wpath content info err
  local land_br=${LANDING:-conveyor/landing} ch_base='[]' ch_land='[]' checks='[]' out repo_json
  slug=$(sa_repo_slug) || return 1
  repo_json=$(ghc_repo "$slug") || return 1
  base=$(jq -r .default_branch <<<"$repo_json")
  base_enc=$(sa_uri "$base") || return 1

  ls_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/contents/.github/workflows?ref=${base_enc}" 2>&1) || ls_rc=$?
  if [ "$ls_rc" != 0 ]; then
    if ! sa_is_404 "$ls_out"; then
      echo "conveyor: github-checks: could not list .github/workflows on $base: $(sa_err_line "$ls_out")" >&2
      return 1
    fi
  else
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      fname=$(jq -r '.name // ""' <<<"$entry")
      wpath=$(jq -r '.path // ""' <<<"$entry")
      [[ $fname =~ \.(yml|yaml)$ ]] || continue
      content=$(ghc_fetch_file "$slug" "$base" "$wpath") || return 1
      err=''
      if info=$(printf '%s' "$content" | ghc_yaml inspect "$fname" 2>&1); then
        wf_list=$(jq -c --argjson acc "$wf_list" --arg p "$wpath" --argjson i "$info" \
          '$acc + [{path: $p, name: $i.name, dispatch: $i.dispatch, conveyorRun: $i.conveyorRun, runName: $i.runName, canStart: $i.canStart, needsChange: $i.needsChange, error: null}]' -n)
      else
        err=$(sa_err_line "$info")
        wf_list=$(jq -c --argjson acc "$wf_list" --arg p "$wpath" --arg n "$fname" --arg e "$err" \
          '$acc + [{path: $p, name: $n, dispatch: false, conveyorRun: false, runName: false, canStart: false, needsChange: false, error: $e}]' -n)
      fi
    done < <(jq -c 'arrays | .[] | select(.type == "file")' <<<"$ls_out")
  fi

  ch_base=$(ghc_branch_checks "$slug" "$base") || return 1
  if [ "$land_br" != "$base" ]; then
    ch_land=$(ghc_branch_checks "$slug" "$land_br") || return 1
  fi
  checks=$(jq -cn --argjson a "$ch_base" --argjson b "$ch_land" '
    ($a + $b) | group_by(.name) | map({
      name: .[0].name,
      kinds: (map(.kind) | unique),
      branches: (map(.branch) | unique),
      state: .[0].state
    }) | sort_by(.name)')

  out=$(jq -cn --arg s "$slug" --arg b "$base" --arg l "$land_br" --argjson wf "$wf_list" --argjson ch "$checks" --argjson r "$repo_json" \
    '{repo: $s, private: $r.private, defaultBranch: $b, landingBranch: $l, workflows: $wf, checks: $ch}')
  if [ "$want_json" = json ]; then
    printf '%s\n' "$out"
    return 0
  fi
  jq -r '
    "Workflows on \(.defaultBranch):",
    (if (.workflows | length) == 0 then "  (none)" else (.workflows[] | "  \(.path)  \(.name)  \(if .error != null then "error: \(.error)" elif .canStart then "can start" else "needs workflow_dispatch" end)") end),
    "Checks on \(.defaultBranch) / \(.landingBranch):",
    (if (.checks | length) == 0 then "  (none)" else (.checks[] | "  \(.name)  [\(.branches | join(", "))]  \(.state)") end)' <<<"$out"
}

ghc_deploy_prompt() {
  cat <<'EOF'
Inspect this repository (read-only) to determine how it deploys to a staging or preview environment.

Rules:
- Do NOT deploy to production. Never write a workflow that deploys to production.
- Do NOT write, edit, or delete any file in the repository.
- Do NOT run commands that modify GitHub or call external services.
- If the repository shows NO staging or preview deployment target, return status "no_target", an empty workflow string, empty secrets array, and a short summary explaining why.
- Otherwise return a GitHub Actions workflow YAML that tests deploying to the staging or preview target:
  - Trigger: `workflow_dispatch` only, with optional input `conveyor_run` (type: string, required: false).
  - Include `run-name:` referencing `${{ inputs.conveyor_run }}`.
  - Declare explicit minimal `permissions:` (only permissions the workflow uses; never `write-all` or `read-all`).
  - Reference every secret ONLY as `${{ secrets.<UPPER_SNAKE_NAME> }}` (never `secrets: inherit`, `secrets[...]`, or `toJSON(secrets)`).
  - Pin every `uses:` action to a full 40-character commit SHA (never a branch name or tag).
  - Never include secret values.

Respond with a single JSON object (no extra commentary):
{
  "status": "ok" | "no_target",
  "summary": "One or two sentences describing what the workflow does (or why no staging/preview target exists).",
  "secrets": ["SECRET_NAME"],
  "workflow": "<full YAML text, or empty string when status is no_target>"
}
EOF
}

ghc_show_deploy_write_in() { # <wt> <txt> <ev> <err> <agent> <model> <effort> <acct>
  local wt=$1 txt=$2 ev=$3 err=$4 agent=$5 model=$6 effort=$7 acct=$8
  local prompt rc=0 validated df status summary secrets
  git -C "$MAIN" worktree add -q --detach "$wt" HEAD >/dev/null 2>&1 \
    || { echo "conveyor: github-checks: could not create read-only worktree for deploy draft" >&2; return 1; }

  prompt=$(ghc_deploy_prompt)
  how=githubchecks TAOF=deploy-write stopped='' \
    tasess "$agent" "$model" "$effort" "$acct" "$wt" "$prompt" "$txt" "$ev" "$err" "${CONVEYOR_GHCHECKS_WRITE_TIMEOUT:-300}"
  if [ "$rc" != 0 ]; then
    echo "conveyor: github-checks: deploy write session failed (exit $rc): $(sa_err_line "$(cat "$err")")" >&2
    return 1
  fi

  if ! validated=$(ghc_yaml validate-deploy < "$txt" 2>&1); then
    echo "conveyor: github-checks: refused deploy workflow from agent: $(sa_err_line "$validated")" >&2
    return 1
  fi
  status=$(jq -r .status <<<"$validated")
  summary=$(jq -r .summary <<<"$validated")
  if [ "$status" = no_target ]; then
    GHC_NO_TARGET=$summary # read by ghc_job_run()
    echo "conveyor: github-checks: no staging or preview target found: $summary"
    return 1
  fi

  df=$(ghc_draft_file)
  printf '%s\n' "$validated" > "$df.new" && mv -f "$df.new" "$df" || { rm -f "$df.new"; return 1; }
  secrets=$(jq -r '.secrets | if length == 0 then "(none)" else join(", ") end' <<<"$validated")
  printf 'Summary: %s\nSecrets: %s\n\n%s' "$summary" "$secrets" "$(jq -r .workflow <<<"$validated")"
}

ghc_show_deploy_write() {
  local c s agent='' model='' effort='' acct='' wt d txt ev err rc=0
  sa_repo_slug >/dev/null || return 1
  c=$(ctl) || return 1
  s=$(seat builder "$c") && jqget "$s" agent agent model model effort effort \
    || { echo "conveyor: github-checks: no builder seat configured" >&2; return 1; }
  [ -n "$effort" ] || effort=medium
  if [ "$agent" = claude ]; then
    acct=$(ctlacct "$c") || return 1
  fi

  d=$(ghc_state_dir)
  mkdir -p "$d" || return 1
  wt=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-ghc-wt.XXXXXXXX") || return 1
  txt=$(mktemp "${TMPDIR:-/tmp}/conveyor-ghc-txt.XXXXXXXX") || { rm -rf "$wt"; return 1; }
  ev=$(mktemp "${TMPDIR:-/tmp}/conveyor-ghc-ev.XXXXXXXX") || { rm -rf "$wt" "$txt"; return 1; }
  err=$(mktemp "${TMPDIR:-/tmp}/conveyor-ghc-err.XXXXXXXX") || { rm -rf "$wt" "$txt" "$ev"; return 1; }

  ghc_show_deploy_write_in "$wt" "$txt" "$ev" "$err" "$agent" "$model" "$effort" "$acct" || rc=$?
  git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || :
  rm -rf "$wt" "$wt.rv" "$txt" "$ev" "$err"
  return "$rc"
}

ghc_missing_secrets() { # <slug> <yml> -> a JSON list of the names that the workflow uses and the repository has not
  local slug=$1 yml=$2 need_json sec_json
  need_json=$(printf '%s' "$yml" | ghc_yaml secrets 2>&1) \
    || { echo "conveyor: github-checks: could not read secrets from deploy workflow: $(sa_err_line "$need_json")" >&2; return 1; }
  [ "$(jq 'length' <<<"$need_json")" -gt 0 ] || { printf '[]\n'; return 0; }
  sec_json=$(sa_api_pages "repos/$slug/actions/secrets?per_page=100" secrets 2>&1) \
    || { echo "conveyor: github-checks: could not list repository secret names on $slug: $(sa_err_line "$sec_json")" >&2; return 1; }
  jq -cn --argjson need "$need_json" --argjson have "$sec_json" \
    '($have | map(.name | strings)) as $h | [$need[] | select(. as $n | $h | index($n) | not)]'
}

ghc_secrets_url() { # <host> <slug>
  printf 'https://%s/%s/settings/secrets/actions/new\n' "$1" "$2"
}

ghc_check_deploy_secrets() { # <slug> <yml>
  local slug=$1 host miss_json url miss_txt
  miss_json=$(ghc_missing_secrets "$slug" "$2") || return 1
  if [ "$(jq 'length' <<<"$miss_json")" -gt 0 ]; then
    ghpackhost host || { echo "conveyor: github-checks: could not read GitHub host from pack" >&2; return 1; }
    miss_txt=$(jq -r 'join(", ")' <<<"$miss_json")
    url=$(ghc_secrets_url "$host" "$slug")
    echo "conveyor: github-checks: missing repository secret(s): $miss_txt" >&2
    echo "conveyor: github-checks: add each secret at $url" >&2
    return 1
  fi
  return 0
}

ghc_save_state() { # <file> <json>
  mkdir -p "${1%/*}" && printf '%s\n' "$2" > "$1.new" && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }
}

# Starts the workflow on <ref>, with those of its inputs conveyor_run, commit and files that its file <yml> has. Used by
# setup's test run, by the check of a card (cc_dispatch(), lib/cardchecks.sh) and by the deployment test of a release
# (reldeploy(), lib/reldeploy.sh). With details, GitHub's answer ({workflow_run_id, html_url}) is printed. With find,
# if the workflow's run-name does not show conveyor_run, GitHub is asked for the run's id, which is printed.
ghc_dispatch() { # <slug> <wf_path> <yml> <ref> <conveyor_run> <commit> [details|find]
  local slug=$1 wf_path=$2 yml=$3 wf_file=${2##*/} info payload out
  info=$(printf '%s' "$yml" | ghc_yaml inspect "$wf_file" 2>&1) \
    && payload=$(jq -c --arg ref "$4" --arg id "$5" --arg sha "$6" --arg mode "${7:-}" '
      {conveyor_run: $id, commit: $sha, files: ""} as $all | (.inputs // []) as $has
      | {ref: $ref, inputs: ($all | with_entries(select(.key | IN($has[]))))}
        + (if ($mode != "" and $mode != "find") or ($mode == "find" and (.runNameShowsRun | not))
           then {return_run_details: true} else {} end)' <<<"$info" 2>&1) \
    || { echo "conveyor: github-checks: could not inspect $wf_path: $(sa_err_line "${payload:-$info}")" >&2; return 1; }
  out=$(printf '%s' "$payload" | gh_write api "repos/$slug/actions/workflows/$wf_file/dispatches" -X POST --input - 2>&1) \
    || { echo "conveyor: github-checks: could not start $wf_file: $(sa_err_line "$out")" >&2; return 1; }
  if [[ ${7:-} != find ]]; then
    [ -z "${7:-}" ] || printf '%s\n' "$out"
    return
  fi
  [[ $payload == *'"return_run_details":true'* ]] || return 0
  jq -er '.workflow_run_id | numbers' <<<"$out" 2>/dev/null \
    || { echo "conveyor: github-checks: GitHub started $wf_file but did not say which run it is, so its result is not known; choose Make a new check, or a workflow with no run-name" >&2; return 1; }
}

# The last runs of the workflow, or, with a run id, that run alone. The runs are of any commit: GitHub runs the head of
# the branch as it is when it takes the start, which a push can have moved since this setup read it.
ghc_runs() { # <slug> <workflow file name> [run id]
  local ep="actions/workflows/$2/runs?event=workflow_dispatch&per_page=100"
  [ -z "${3:-}" ] || ep="actions/runs/$3"
  </dev/null gh_run --timeout 20 api "repos/$1/$ep"
}

GHC_RUN_TRIES=6        # reads of GitHub that wait for a run to show, or to end after its cancel
GHC_RUN_LOST_SEC=86400 # after this, a run that GitHub never showed is not one that still comes

# The test run of a setup as GitHub has it now, in five lines: its GitHub id, its address, its status, its conclusion and
# the time of its end in seconds (0 while it goes on). The id is empty while GitHub does not show the run. When the read
# fails, GitHub's answer. Others can start the same workflow on the same commit at any time, so only the setup's own run
# counts: the one of the id GitHub gave, or else the first one with the setup's own id in its title, as anyone who reads
# that title can start another with the same.
ghc_run_read() { # <slug> <workflow file name> <runId> <GitHub's id, or ''>
  local resp
  if ! resp=$(ghc_runs "$1" "$2" "$4" 2>&1); then
    [ -n "$4" ] && sa_is_404 "$resp" || { printf '%s\n' "$resp"; return 1; }
    resp='{}'
  fi
  jq -r --arg id "$3" --arg gh "$4" 'if $gh != "" then . else [.workflow_runs[] | select((.display_title // "") | contains($id))] | last // {} end
    | (if .status == "completed" then .updated_at | fromdateiso8601 else 0 end) as $ended
    | .id // "", .html_url // "", .status // "", .conclusion // "", $ended' <<<"$resp" 2>&1
}

# The result of the run that <setup file> has on record does not count any more: ghc_setup() starts a new one, once this
# one is over.
ghc_run_void() { # <setup file>
  local new
  new=$(jq -c 'if .step == "done" then .runVoid = true else . end' "$1" 2>&1) && ghc_save_state "$1" "$new" \
    || { echo "conveyor: github-checks: could not write $1" >&2; return 1; }
}

# Keeps GitHub's id of the run <runId> in <setup file>: newer runs push an old one off the page that ghc_runs() lists, so
# a later start could not find it by its title again. A setup started since then has another runId, and keeps its own.
ghc_run_found() { # <setup file> <runId> <GitHub's id>
  local new
  new=$(jq -c --arg id "$2" --arg gh "$3" 'if .runId == $id then .runGh = $gh else . end' "$1" 2>&1) && ghc_save_state "$1" "$new" \
    || { echo "conveyor: github-checks: could not write $1" >&2; return 1; }
}

# Passes once the run of the setup record <st>, as <setup file> has it, is over, which it cancels: a second test run must
# not deploy beside it. GitHub can take a start and show its run only later, so a run it does not show is not over.
ghc_run_over() { # <slug> <st> <setup file>
  local file id gh at got rid='' status='' i asked='' poll=${CONVEYOR_GHCHECKS_POLL_SEC:-10}
  { IFS= read -r file; IFS= read -r id; IFS= read -r gh; IFS= read -r at; } \
    < <(jq -r '(.wfPath | split("/") | last), .runId, .runGh // "", .runAt' <<<"$2")
  for ((i = 0; i < GHC_RUN_TRIES; i++)); do
    [ "$i" = 0 ] || sleep "$poll"
    got=$(ghc_run_read "$1" "$file" "$id" "$gh") \
      || { echo "conveyor: github-checks setup: could not read the last test run of $file, so no new one started: $(sa_err_line "$got")" >&2; return 1; }
    { IFS= read -r rid; IFS= read -r _; IFS= read -r status; } <<<"$got"
    if [ -n "$rid" ] && [ "$rid" != "$gh" ]; then
      ghc_run_found "$3" "$id" "$rid" || return 1
      gh=$rid
    fi
    [ "$status" != completed ] || return 0
    if [ -n "$rid" ]; then
      [ -n "$asked" ] || asked=$(sa_cancel_run "$1" "$rid") || true # the message below says that it failed
    elif [ "$((EPOCHSECONDS - at))" -ge "$GHC_RUN_LOST_SEC" ]; then
      return 0
    fi
  done
  if [ -n "$rid" ]; then got="it $asked, but it has not ended"; else got="GitHub took its start but does not show it yet"; fi
  echo "conveyor: github-checks setup: the last test run of $file is not over, so no new one started: $got. Try again in a few minutes" >&2
  return 1
}

# The test run is on the head of <base>, where others can start the same workflow at any time: run_id, or GitHub's id of
# the run, tells it from those, and its time limit counts from the time of the start here (ghc_job_test(), lib/ghcjobs.sh).
ghc_dispatch_test_run() { # <slug> <base> <wf_path> <yml> -> echoes run_id, the time in seconds, and GitHub's id when it is needed
  local slug=$1 base=$2 wf_path=$3 yml=$4 base_enc base_ref base_sha run_id gh_id at
  base_enc=$(sa_uri "$base") || return 1
  base_ref=$(</dev/null gh_run --timeout 20 api "repos/$slug/git/ref/heads/${base_enc}" 2>&1) \
    || { echo "conveyor: github-checks setup: could not read $base head: $(sa_err_line "$base_ref")" >&2; return 1; }
  base_sha=$(jq -er '.object.sha | strings | select(length > 0)' <<<"$base_ref" 2>/dev/null) \
    || { echo "conveyor: github-checks setup: could not parse $base commit SHA" >&2; return 1; }
  run_id="ghc-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  at=$EPOCHSECONDS
  gh_id=$(ghc_dispatch "$slug" "$wf_path" "$yml" "$base" "$run_id" "$base_sha" find) || return 1
  printf '%s %s %s\n' "$run_id" "$at" "$gh_id"
}

# A card is built from $BRANCH here, and GitHub runs the workflow that the card's commit holds (cc_dispatch(),
# lib/cardchecks.sh): the setup goes on only once $BRANCH here has the file as it is on GitHub. prmain() (lib/push.sh)
# brings GitHub's commits here under the records lock, which each landing takes too.
ghc_main_has() { # <wf_path> <yml>
  local got why i
  for i in 1 2; do
    if got=$(git -C "$MAIN" cat-file blob "refs/heads/$BRANCH:$1" 2>/dev/null) && [ "$(sa_strip_nl "$got")" = "$(sa_strip_nl "$2")" ]; then
      return 0
    fi
    [ "$i" = 2 ] || why=$(cd "$MAIN" && prmain) \
      || { echo "conveyor: github-checks setup: $1 is on GitHub, but $BRANCH here could not be brought to it: $why" >&2; return 1; }
  done
  echo "conveyor: github-checks setup: $1 is on GitHub, but $BRANCH here does not have it as it is there; rerun setup to continue" >&2
  return 1
}

# arg: the systems for new, the file for use, and for write the hash of the draft that the user saw (ghc_state_json()).
ghc_setup() { # <purpose> <mode> [arg]
  local purpose=$1 mode=$2 arg=${3:-} slug base base_enc wf_path yml wf_hash branch sf st=''
  local step='pr' pr_n='' pr_url='' head_sha='' run_id='' run_at='' run_gh='' pr_out cur_sha merged
  local need_pr=1 tries poll i remote_yml df draft_raw validated rc=0 adds
  slug=$(sa_repo_slug) || return 1
  base=$(ghc_default_branch "$slug") || return 1
  base_enc=$(sa_uri "$base") || return 1
  branch=$(ghc_branch_for "$purpose")
  sf=$(ghc_setup_file "$purpose")

  case "$purpose:$mode" in
    card:new)
      wf_path=$GHC_CARD_WF_PATH
      yml=$(ghc_show_card_new "${arg:-linux}") || return $?
      ;;
    card:use | deploy:use)
      wf_path=$(ghc_norm_wf_path "$arg") || return $?
      local patch_json
      patch_json=$(ghc_show_use "$purpose" "$wf_path" json) || return $?
      if [ "$(jq -r .changed <<<"$patch_json")" = false ]; then
        need_pr=0
      fi
      yml=$(jq -r .content <<<"$patch_json")
      ;;
    deploy:write)
      wf_path=$GHC_DEPLOY_WF_PATH
      df=$(ghc_draft_file)
      [ -s "$df" ] || { echo "conveyor: github-checks setup: no deploy draft found; run conveyor.sh github-checks show deploy write first" >&2; return 1; }
      draft_raw=$(cat "$df")
      if ! validated=$(printf '%s' "$draft_raw" | ghc_yaml validate-deploy 2>&1); then
        echo "conveyor: github-checks setup: refused deploy workflow draft: $(sa_err_line "$validated")" >&2
        return 1
      fi
      [ "$(jq -r .status <<<"$validated")" = ok ] \
        || { echo "conveyor: github-checks setup: deploy draft has no staging/preview target; nothing added" >&2; return 1; }
      yml=$(jq -r .workflow <<<"$validated")
      ;;
    *)
      echo "usage: conveyor.sh github-checks setup <card new [--os linux,windows,macos] | card use <file> | deploy use <file> | deploy write>" >&2
      return 2
      ;;
  esac

  wf_hash=$(printf '%s' "$yml" | p_sha256) || return 1
  if [ "$mode" = write ] && [ -n "$arg" ] && [ "$arg" != "$wf_hash" ]; then
    echo "conveyor: github-checks setup: the deployment test was written again after you opened it, so nothing was added; look at the new one, then set it up" >&2
    return 1
  fi

  if [ "$purpose" = deploy ]; then
    ghc_check_deploy_secrets "$slug" "$yml" || return 1
  fi

  if [ -s "$sf" ]; then
    st=$(cat "$sf")
    if [ "$(jq -r '.wfPath // ""' <<<"$st" 2>/dev/null)" = "$wf_path" ] \
      && [ "$(jq -r '.wfHash // ""' <<<"$st" 2>/dev/null)" = "$wf_hash" ]; then
      step=$(jq -r '.step // "pr"' <<<"$st")
      pr_n=$(jq -r '.pr // ""' <<<"$st")
      pr_url=$(jq -r '.prUrl // ""' <<<"$st")
      head_sha=$(jq -r '.headSha // ""' <<<"$st")
      run_id=$(jq -r '.runId // ""' <<<"$st")
      run_at=$(jq -r '.runAt // ""' <<<"$st")
      run_gh=$(jq -r '.runGh // ""' <<<"$st")
    fi
    # The run on record is of another workflow, or its result does not count (ghc_run_void()): it must be over first.
    if jq -e --arg p "$wf_path" --arg h "$wf_hash" \
      '.step == "done" and (.runAt | type) == "number" and (.runVoid == true or .wfPath != $p or .wfHash != $h)' <<<"$st" >/dev/null 2>&1; then
      ghc_step dispatch 0 && ghc_run_over "$slug" "$st" "$sf" || return 1
      run_id='' run_at='' run_gh=''
    fi
  fi

  # After a complete setup, the file can have gone from the default branch or changed there: it is added again.
  if [ "$step" = done ]; then
    if [ "$mode" != use ]; then
      remote_yml=$(ghc_fetch_file "$slug" "$base" "$wf_path") || rc=$?
      [ "$rc" = 0 ] || [ "$rc" = 3 ] || return 1
      [ "$rc" != 0 ] || [ "$(sa_strip_nl "$remote_yml")" != "$(sa_strip_nl "$yml")" ] || need_pr=0
    fi
    if [ "$need_pr" = 1 ]; then
      step=pr pr_n='' pr_url='' head_sha=''
    elif [ -z "$run_at" ]; then
      step=dispatch # its test run does not count, or is of an engine that kept no start time with it
    else
      ghc_step dispatch 0 && ghc_main_has "$wf_path" "$yml" || return 1
      echo "conveyor: github-checks setup ($purpose): already complete (PR #${pr_n:-none}, test run $run_id)"
      return 0
    fi
  fi

  if [ "$step" = pr ] && [ "$need_pr" = 0 ]; then
    step=dispatch
  fi
  adds=0
  { [ "$step" = dispatch ] && [ -z "$pr_n" ]; } || adds=1

  save_cur() {
    local now
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    ghc_save_state "$sf" "$(jq -cn \
      --arg p "$purpose" --arg m "$mode" --arg wp "$wf_path" --arg wh "$wf_hash" \
      --arg br "$branch" --arg b "$base" --arg s "$step" \
      --arg pr "$pr_n" --arg pu "$pr_url" --arg hs "$head_sha" --arg rid "$run_id" --arg at "$now" \
      --arg ra "$run_at" --arg rg "$run_gh" \
      '{purpose: $p, mode: $m, wfPath: $wp, wfHash: $wh, branch: $br, base: $b, step: $s,
        pr: (if $pr == "" then null else ($pr | tonumber) end),
        prUrl: (if $pu == "" then null else $pu end),
        headSha: (if $hs == "" then null else $hs end),
        runId: (if $rid == "" then null else $rid end),
        runAt: (if $ra == "" then null else ($ra | tonumber) end),
        runGh: (if $rg == "" then null else $rg end), at: $at}')"
  }

  # 1. Open or reuse PR with the workflow file.
  if [ "$step" = pr ]; then
    local title body
    ghc_step pr "$adds" || return 1
    title="Add Conveyor ${purpose} checks workflow"
    body="Adds or updates \`$wf_path\` for Conveyor ${purpose} checks."
    sa_pr_ensure "$slug" "$base" "$branch" "$wf_path" "$yml" "$title" "$body" "$title" \
      "github-checks setup" "github-checks" || return $?
    pr_n=$SA_PR_NUM
    pr_url=$SA_PR_URL
    pr_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/pulls/$pr_n" 2>&1) \
      || { echo "conveyor: github-checks setup: could not read pull request #$pr_n: $(sa_err_line "$pr_out")" >&2; return 1; }
    head_sha=$(jq -er '.head.sha | strings | select(length > 0)' <<<"$pr_out" 2>/dev/null) \
      || { echo "conveyor: github-checks setup: could not read head commit SHA of pull request #$pr_n" >&2; return 1; }
    step=merge
    save_cur || return 1
  fi

  # 2. Merge only that PR at the exact saved head commit.
  if [ "$step" = merge ]; then
    ghc_step merge "$adds" || return 1
    pr_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/pulls/$pr_n" 2>&1) \
      || { echo "conveyor: github-checks setup: could not read pull request #$pr_n: $(sa_err_line "$pr_out")" >&2; return 1; }
    merged=$(jq -r '.merged // false' <<<"$pr_out")
    if [ "$merged" != true ]; then
      cur_sha=$(jq -er '.head.sha | strings | select(length > 0)' <<<"$pr_out" 2>/dev/null) \
        || { echo "conveyor: github-checks setup: could not read head commit SHA of pull request #$pr_n" >&2; return 1; }
      if [ -n "$head_sha" ] && [ "$cur_sha" != "$head_sha" ]; then
        echo "conveyor: github-checks setup: pull request #$pr_n moved from ${head_sha:0:12} to ${cur_sha:0:12}; nothing merged" >&2
        return 1
      fi
      head_sha=$cur_sha
      sa_pr_merge_exact "$slug" "$pr_n" "$head_sha" "github-checks setup" || return 1
    fi
    step=wait
    save_cur || return 1
  fi

  # 3. Wait until the workflow file is on the default branch, then bring it to the checkout here.
  if [ "$step" = wait ]; then
    ghc_step wait "$adds" || return 1
    tries=${CONVEYOR_GHCHECKS_WAIT_TRIES:-15}
    poll=${CONVEYOR_GHCHECKS_POLL_SEC:-2}
    [[ $tries =~ ^[1-9][0-9]*$ ]] || tries=15
    [[ $poll =~ ^[0-9]+$ ]] || poll=2
    local found=0
    for ((i = 0; i < tries; i++)); do
      if remote_yml=$(ghc_fetch_file "$slug" "$base" "$wf_path" 2>/dev/null) \
        && [ "$(sa_strip_nl "$remote_yml")" = "$(sa_strip_nl "$yml")" ]; then
        found=1
        break
      fi
      [ "$i" -ge $((tries - 1)) ] || [ "$poll" -le 0 ] || sleep "$poll"
    done
    if [ "$found" != 1 ]; then
      echo "conveyor: github-checks setup: $wf_path is not yet on $base; rerun setup to continue" >&2
      return 1
    fi
    ghc_main_has "$wf_path" "$yml" || return 1
    step=dispatch
    save_cur || return 1
  fi

  # 4. Dispatch one test run. A setup that adds no file comes straight here.
  if [ "$step" = dispatch ]; then
    ghc_step dispatch "$adds" && ghc_main_has "$wf_path" "$yml" || return 1
    run_id=$(ghc_dispatch_test_run "$slug" "$base" "$wf_path" "$yml") || return 1
    read -r run_id run_at run_gh <<<"$run_id"
    step=done
    save_cur || return 1
    echo "conveyor: github-checks setup ($purpose): ready (workflow $wf_path, PR #${pr_n:-none}, test run $run_id)"
  fi
}
