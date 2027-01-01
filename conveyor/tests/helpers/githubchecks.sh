# SPDX-License-Identifier: Apache-2.0
# The GitHub of the `conveyor.sh github-checks` tests (conveyor/tests/githubchecks.test.sh), over the gh stub of
# helpers/suiteactions.sh, which the case file sources before this file.

ghc_setup_stub() {
  sa_setup
  # Extend suiteactions gh stub with endpoints used by github-checks:
  # directory listing, PR detail/merge, check-runs, statuses, secrets, runs, and arbitrary workflow dispatches.
  mv "$STUB/gh" "$STUB/gh.sa"
  cat > "$STUB/ghc_cfg.json" <<'EOF'
{
  "dirs": {},
  "prs": {},
  "check_runs": {},
  "statuses": {},
  "secrets": [],
  "merge_fail": 0,
  "wait_miss": 0,
  "dispatch_fail": 0
}
EOF
  # stub: GitHub CLI stand-in adding PR merge, check-runs, statuses, secrets, runs, and workflow dispatch routes
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
SA="$STUB/sa"
CFG="$SA/config.json"
GCFG="$STUB/ghc_cfg.json"
LOG="$SA/writes.jsonl"
orig_args=("$@")

# With .host set, the repository is on that GitHub host alone.
host=$(jq -r '.host // ""' "$GCFG")
if [ -n "$host" ] && [ "${GH_HOST:-github.com}" != "$host" ]; then
  echo "gh: Not Found on ${GH_HOST:-github.com} (HTTP 404)" >&2
  exit 1
fi

# The runs, the last one first. The run of the n-th test start has the id 200 + n, ends as the n-th word of .run_ends and
# has the start's conveyor_run in its title, or .run_title. GitHub made it .run_wait seconds (0) after the start, and it
# took .run_secs seconds (0). .others are runs that someone else started; with .copy, someone started one more after the
# last run, with the same title, and it passed. With .run_hidden, GitHub took the starts and shows no run of them yet.
# The list of a workflow's runs leaves out those up to the id .paged_out, as newer runs fill its first page.
runs() {
  cat "$SA/dispatches.jsonl" 2>/dev/null | jq -sc --slurpfile g "$GCFG" '$g[0] as $g
    | [to_entries[] | select($g.run_hidden | not) | (.value.at + ($g.run_wait // 0)) as $made
      | {id: (201 + .key), status: ($g.run_status // "completed"), conclusion: ($g.run_ends[.key] // "success"),
        created_at: ($made | todate), updated_at: ($made + ($g.run_secs // 0) | todate),
        display_title: ($g.run_title // "conveyor-card \(.value.inputs.conveyor_run)"), html_url: "https://github.com/o/r/actions/runs/\(201 + .key)"}]
    | . + (if $g.copy then [last | .id += 100 | .conclusion = "success"] else [] end) + ($g.others // []) | sort_by(-.id)'
}
# With .runs_down, the first read of the runs is answered, and none after it.
runs_up() {
  [ "$(jq -r '.runs_down // false' "$GCFG")" = true ] || return 0
  [ ! -e "$STUB/runs.read" ] || { echo 'gh: Bad Gateway (HTTP 502)' >&2; exit 1; }
  : > "$STUB/runs.read"
}

if [ "${1:-}" = pr ] && [ "${2:-}" = create ]; then
  body=$(cat)
  head_br=''
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    [ "${args[i]}" != --head ] || head_br="${args[i + 1]}"
  done
  jq -cn --arg cmd "pr create" --arg args "$*" --arg body "$body" '{cmd: $cmd, args: $args, body: $body}' >> "$LOG"
  n=$(jq -r '(.open_prs | length) + 51' "$CFG")
  url="https://github.com/o/r/pull/$n"
  head_sha=$(jq -r --arg b "$head_br" '.branches[$b] // "cccccccccccccccccccccccccccccccccccccccc"' "$CFG")
  jq -c --argjson n "$n" --arg url "$url" --arg b "$head_br" \
    '.open_prs += [{number: $n, html_url: $url, head: {ref: $b, repo: {full_name: "o/r"}}}]' \
    "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  jq -c --arg k "$n" --argjson n "$n" --arg url "$url" --arg b "$head_br" --arg s "$head_sha" \
    '.prs[$k] = {number: $n, html_url: $url, state: "open", merged: false, head: {ref: $b, sha: $s}}' \
    "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
  printf '%s\n' "$url"
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = merge ]; then
  pr_n=${3:-}
  match_sha=''
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    [ "${args[i]}" != --match-head-commit ] || match_sha="${args[i + 1]}"
  done
  jq -cn --arg cmd "pr merge" --arg n "$pr_n" --arg s "$match_sha" --arg ok "$([ "$(jq -r '.merge_fail // 0' "$GCFG")" -gt 0 ] && echo false || echo true)" '{cmd: $cmd, pr: $n, match: $s, ok: ($ok == "true")}' >> "$LOG"
  mf=$(jq -r '.merge_fail // 0' "$GCFG")
  if [ "$mf" -gt 0 ]; then
    jq -c '.merge_fail = (.merge_fail - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
    echo "gh: merge temporarily blocked (HTTP 502)" >&2
    exit 1
  fi
  cur_sha=$(jq -r --arg k "$pr_n" '.prs[$k].head.sha // ""' "$GCFG")
  if [ -z "$cur_sha" ] || [ "$cur_sha" != "$match_sha" ]; then
    echo "gh: Head branch was modified ($cur_sha != $match_sha)" >&2
    exit 1
  fi
  br=$(jq -r --arg k "$pr_n" '.prs[$k].head.ref // ""' "$GCFG")
  # Copy workflow files from PR branch onto default branch unless wait_miss delays visibility.
  jq -c --arg k "$pr_n" '.prs[$k].merged = true | .prs[$k].state = "closed"' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
  jq -c --arg b "$br" 'reduce (.files | to_entries[] | select(.key | startswith($b + ":"))) as $e (.;
    .files["main:" + ($e.key | ltrimstr($b + ":"))] = $e.value)' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  "$STUB/ghc_origin" || exit 1
  printf 'merged #%s\n' "$pr_n"
  exit 0
fi

if [ "${1:-}" = api ]; then
  shift
  method=GET
  ep=''
  input=''
  while [ $# -gt 0 ]; do
    case $1 in
      -i) shift ;;
      -X|--method) method=$2; shift 2 ;;
      --input) if [ "$2" = - ]; then input=$(cat); else input=$(cat "$2"); fi; shift 2 ;;
      -f|-F|--field|--raw-field) shift 2 ;;
      *) [ -n "$ep" ] || ep=$1; shift ;;
    esac
  done
  if [ "$method" = GET ]; then
    case $ep in
      repos/o/r/git/ref/heads/*)
        br=${ep#repos/o/r/git/ref/heads/}
        br=${br//%2F/\/}
        sha=$(jq -r --arg b "$br" '.branches[$b] // ""' "$CFG")
        if [ -n "$sha" ]; then
          jq -cn --arg b "$br" --arg s "$sha" '{ref: ("refs/heads/" + $b), object: {sha: $s}}'
          exit 0
        fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/pulls/[0-9]*)
        pr_n=${ep#repos/o/r/pulls/}
        jq -ce --arg k "$pr_n" '.prs[$k]' "$GCFG" && exit 0
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/contents/.github/workflows\?*)
        rest=${ep#repos/o/r/contents/.github/workflows\?ref=}
        ref=${rest//%2F/\/}
        jq -c --arg p "$ref:.github/workflows/" '
          [.files | to_entries[] | select(.key | startswith($p))
            | ($p | length) as $pl
            | (.key[$pl:]) as $name
            | select($name | test("^[^/]+\\.(yml|yaml)$"))
            | {name: $name, path: (".github/workflows/" + $name), type: "file", sha: .value.sha}]' "$CFG"
        exit 0 ;;
      repos/o/r/contents/.github/workflows/*)
        wm=$(jq -r '.wait_miss // 0' "$GCFG")
        if [ "$wm" -gt 0 ] && [[ $ep == *'?ref=main' ]]; then
          jq -c '.wait_miss = (.wait_miss - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
          printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1
        fi ;;
      repos/o/r/commits/*/check-runs\?*)
        rest=${ep#repos/o/r/commits/}
        sha=${rest%%/check-runs*}
        jq -c --arg s "$sha" '(.check_runs[$s] // []) as $r | {total_count: ($r | length), check_runs: $r}' "$GCFG"
        exit 0 ;;
      repos/o/r/commits/*/statuses\?*)
        rest=${ep#repos/o/r/commits/}
        sha=${rest%%/statuses*}
        jq -c --arg s "$sha" '.statuses[$s] // []' "$GCFG"
        exit 0 ;;
      repos/o/r/actions/workflows/conveyor-card-checks.yml/runs\?* | repos/o/r/actions/workflows/deploy.yml/runs\?*)
        runs_up
        runs | jq -c --argjson p "$(jq '.paged_out // 0' "$GCFG")" '{workflow_runs: map(select(.id > $p))}'
        exit 0 ;;
      repos/o/r/actions/runs/*/*) ;; # the jobs of a run: the stub below
      repos/o/r/actions/runs/[0-9]*)
        runs_up
        runs | jq -ce --arg id "${ep##*/}" '.[] | select((.id | tostring) == $id)' && exit 0
        echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
      repos/o/r/actions/secrets\?*)
        jq -c '{total_count: (.secrets | length), secrets: [.secrets[] | {name: .}]}' "$GCFG"
        exit 0 ;;
    esac
  else
    case $ep in
      repos/o/r/contents/*)
        path=${ep#repos/o/r/contents/}
        br=$(jq -r .branch <<<"$input")
        content=$(jq -r .content <<<"$input")
        new_sha=$(printf '%s:%s' "$br:$path" "$content" | git hash-object --stdin)
        jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" '{method: $method, ep: $ep, input: $input}' >> "$LOG"
        jq -c --arg k "$br:$path" --arg br "$br" --arg c "$content" --arg s "$new_sha" \
          '.files[$k] = {sha: $s, content: $c} | .branches[$br] = $s' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        jq -c --arg br "$br" --arg s "$new_sha" \
          '.prs |= with_entries(if .value.head.ref == $br and .value.state == "open" then .value.head.sha = $s else . end)' \
          "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
        jq -cn --arg p "$path" --arg s "$new_sha" '{content: {path: $p, sha: $s}, commit: {sha: $s}}'
        exit 0 ;;
      repos/o/r/actions/workflows/*/dispatches)
        df=$(jq -r '.dispatch_fail // 0' "$GCFG")
        if [ "$df" -gt 0 ]; then
          jq -c '.dispatch_fail = (.dispatch_fail - 1)' "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
          echo "gh: dispatch failed (HTTP 503)" >&2
          exit 1
        fi
        jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" '{method: $method, ep: $ep, input: $input}' >> "$LOG"
        # With .rival, someone else starts the workflow on the same commit just before this start, and that run passes.
        jq -c 'if .rival then .others = [{id: 200, status: "completed", conclusion: "success", display_title: "by hand", html_url: "https://github.com/o/r/actions/runs/200"}] else . end' \
          "$GCFG" > "$GCFG.new" && mv "$GCFG.new" "$GCFG"
        jq -c '.at = (now | floor)' <<<"$input" >> "$SA/dispatches.jsonl"
        [ "$(jq -r '.return_run_details // false' <<<"$input")" != true ] || jq -cn --argjson n "$(wc -l < "$SA/dispatches.jsonl")" '{workflow_run_id: (200 + $n)}'
        exit 0 ;;
    esac
  fi
fi

exec "$STUB/gh.sa" "${orig_args[@]}"
EOF
  # The files of GitHub's main (.files), as a commit on main of the bare repository that a fetch from GitHub reads.
  cat > "$STUB/ghc_origin" <<EOF
#!/usr/bin/env bash
set -euo pipefail
export GIT_DIR=$(printf %q "$SA_ORIG") GIT_INDEX_FILE=\$STUB/ghc_origin.index
git read-tree main
while IFS=\$'\t' read -r path content; do
  git update-index --add --cacheinfo "100644,\$(base64 -d <<<"\$content" | git hash-object -w --stdin),\$path"
done < <(jq -r '.files | to_entries[] | select(.key | startswith("main:")) | [.key[5:], .value.content] | @tsv' "\$STUB/sa/config.json")
git update-ref refs/heads/main "\$(git -c user.name=t -c user.email=t@example.com commit-tree "\$(git write-tree)" -p main -m github)"
EOF
  chmod +x "$STUB/gh" "$STUB/ghc_origin"
}

ghc_cfg() { # <jq filter> [jq args...]
  local f=$1; shift
  jq -c "$@" "$f" "$STUB/ghc_cfg.json" > "$STUB/ghc_cfg.json.new" && mv "$STUB/ghc_cfg.json.new" "$STUB/ghc_cfg.json"
}

# Waits for the job of <purpose> to end: its process holds the lock until then.
ghc_job_end() { # <purpose>
  local fd
  exec {fd}>>"$ST/github-checks/$1-job.lock"
  flock -w 60 "$fd" || fail "the $1 job did not end: $(cat "$ST/github-checks/$1-job.log")"
  exec {fd}>&-
}
