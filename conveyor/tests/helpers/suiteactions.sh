# SPDX-License-Identifier: Apache-2.0
# Shared GitHub Actions stub and artifact helpers for conveyor/tests/suiteactions.test.sh.

sa_setup() {
  setup '[]'
  tune '.test.full = "bash .conveyor/test-full.sh"'
  local orig='' real_git
  orig=$(git -C "$R" remote get-url origin 2>/dev/null) || orig=''
  git -C "$R" remote set-url origin https://github.com/o/r.git 2>/dev/null \
    || git -C "$R" remote add origin https://github.com/o/r.git
  SA_ORIG=$orig
  if [ -n "$orig" ] && [ -d "$orig" ]; then
    real_git=$(command -v git)
    # stub: redirect fetches of the fake GitHub origin URL to the fixture's local bare repo while keeping get-url intact
    cat > "$STUB/git" <<EOF
#!/usr/bin/env bash
cmd=''
for a in "\$@"; do
  case \$a in
    fetch|ls-remote) cmd=\$a; break ;;
  esac
done
if [ -n "\$cmd" ]; then
  args=()
  for a in "\$@"; do
    if [ "\$a" = origin ] || [ "\$a" = https://github.com/o/r.git ]; then
      args+=("$orig")
    else
      args+=("\$a")
    fi
  done
  exec "$real_git" "\${args[@]}"
fi
exec "$real_git" "\$@"
EOF
    chmod +x "$STUB/git"
  fi
  mkdir -p "$STUB/sa/artifacts"
  declare -f sa_make_zip > "$STUB/sa/make_zip.sh"
  printf 'PUBLIC\n' > "$STUB/visibility"
  cat > "$STUB/sa/config.json" <<'EOF'
{
  "default_branch": "main",
  "private": false,
  "permissions": {"push": true, "maintain": false, "admin": false},
  "actions_enabled": true,
  "scopes_header": "present",
  "scopes": "repo, workflow",
  "open_prs": [],
  "branches": {"main": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
  "commits": [],
  "all_commits": false,
  "files": {},
  "runs": [],
  "run_details": {},
  "jobs": {},
  "artifacts": {},
  "read_failures": 0,
  "artifacts_failures": 0,
  "complete_after_art_poll": false,
  "live_file": "",
  "next_run_id": 101,
  "auto_runs": false
}
EOF
  # stub: GitHub CLI stand-in serving JSON fixtures and artifact zips without hitting the network
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
SA="$STUB/sa"
CFG="$SA/config.json"
LOG="$SA/writes.jsonl"
printf '%s\n' "$*" >> "$SA/calls.log"
if [ "${1:-}" = repo ] && [ "${2:-}" = view ]; then
  v=$(cat "$STUB/visibility" 2>/dev/null || echo PUBLIC)
  printf '{"visibility":"%s"}\n' "$v"
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = create ]; then
  body=$(cat)
  jq -cn --arg cmd "pr create" --arg args "$*" --arg body "$body" '{cmd: $cmd, args: $args, body: $body}' >> "$LOG"
  n=$(jq -r '(.open_prs | length) + 41' "$CFG")
  url="https://github.com/o/r/pull/$n"
  jq -c --argjson n "$n" --arg url "$url" \
    '.open_prs += [{number: $n, html_url: $url, head: {ref: "conveyor/suite-workflow", repo: {full_name: "o/r"}}}]' \
    "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
  printf '%s\n' "$url"
  exit 0
fi
if [ "${1:-}" = api ]; then
  shift
  inc=0
  ep=''
  method=GET
  input=''
  fields=()
  while [ $# -gt 0 ]; do
    case $1 in
      -i) inc=1; shift ;;
      -X|--method) method=$2; shift 2 ;;
      --input)
        if [ "$2" = - ]; then input=$(cat); else input=$(cat "$2"); fi
        shift 2 ;;
      -f|-F|--field|--raw-field) fields+=("$2"); shift 2 ;;
      *) if [ -z "$ep" ]; then ep=$1; fi; shift ;;
    esac
  done
  if [ "$ep" = rate_limit ]; then
    [ "$inc" = 0 ] || {
      printf 'HTTP/2.0 200 OK\r\n'
      if [ "$(jq -r .scopes_header "$CFG")" = present ]; then
        printf 'X-OAuth-Scopes: %s\r\n' "$(jq -r .scopes "$CFG")"
      fi
      printf '\r\n'
    }
    printf '{"resources":{"core":{"remaining":4999,"reset":2000000000}}}\n'
    exit 0
  fi
  if [ "$method" = GET ]; then
    case $ep in
      repos/o/r)
        jq -c '{default_branch, private, permissions}' "$CFG"; exit 0 ;;
      repos/o/r/actions/permissions)
        jq -c '{enabled: .actions_enabled}' "$CFG"; exit 0 ;;
      repos/o/r/pulls\?*)
        perr=$(jq -r '.pulls_error // ""' "$CFG")
        if [ -n "$perr" ]; then printf '%s\n' "$perr" >&2; exit 1; fi
        jq -c '.open_prs' "$CFG"; exit 0 ;;
      repos/o/r/commits/*)
        sha=${ep#repos/o/r/commits/}
        if jq -e --arg s "$sha" '.all_commits == true or ((.commits // []) | index($s) != null)' "$CFG" >/dev/null 2>&1; then
          jq -cn --arg s "$sha" '{sha: $s}'
          exit 0
        fi
        printf '{"message":"No commit found for SHA: %s","status":"422"}\ngh: No commit found for SHA (HTTP 422)\n' "$sha" >&2
        exit 1 ;;
      repos/o/r/git/ref/heads/*)
        br=${ep#repos/o/r/git/ref/heads/}
        sha=$(jq -r --arg b "$br" '.branches[$b] // ""' "$CFG")
        if [ -n "$sha" ]; then
          jq -cn --arg b "$br" --arg s "$sha" '{ref: ("refs/heads/" + $b), object: {sha: $s}}'
          exit 0
        fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/contents/*)
        rest=${ep#repos/o/r/contents/}
        path=${rest%%\?*}
        ref=${rest#*\?ref=}
        ref=${ref//%2F/\/}
        entry=$(jq -c --arg k "$ref:$path" '.files[$k] // empty' "$CFG")
        if [ -n "$entry" ]; then printf '%s\n' "$entry"; exit 0; fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/actions/workflows/conveyor-suite.yml/runs\?*)
        jq -c '{workflow_runs: .runs}' "$CFG"; exit 0 ;;
      repos/o/r/actions/runs/*/jobs\?*)
        rest=${ep#repos/o/r/actions/runs/}
        rid=${rest%%/jobs*}
        page=1
        [[ $ep =~ (^|[?\&])page=([0-9]+) ]] && page=${BASH_REMATCH[2]}
        per=100
        [[ $ep =~ (^|[?\&])per_page=([0-9]+) ]] && per=${BASH_REMATCH[2]}
        jq -c --arg r "$rid" --argjson p "$page" --argjson per "$per" '
          (.jobs[$r] // []) as $all
          | {total_count: ($all | length), jobs: ($all[(($p - 1) * $per):($p * $per)])}' "$CFG"
        exit 0 ;;
      repos/o/r/actions/runs/*/artifacts\?*)
        rest=${ep#repos/o/r/actions/runs/}
        rid=${rest%%/artifacts*}
        lf=$(jq -r '.live_file // ""' "$CFG")
        if [ -n "$lf" ] && [ -f "$lf" ]; then
          jq -r '.progress // ""' "$lf" >> "$SA/live_progress.log"
        fi
        if [ "$(jq -r '.complete_after_art_poll // false' "$CFG")" = true ]; then
          jq -c --arg r "$rid" '.complete_after_art_poll = false
            | if .run_details[$r] then .run_details[$r].status = "completed" | .run_details[$r].conclusion = "failure" else . end' \
            "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        fi
        af=$(jq -r '.artifacts_failures // 0' "$CFG")
        if [ "$af" -gt 0 ]; then
          jq -c '.artifacts_failures = (.artifacts_failures - 1)' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
          echo "gh: Service Unavailable (HTTP 503)" >&2
          exit 1
        fi
        page=1
        [[ $ep =~ (^|[?\&])page=([0-9]+) ]] && page=${BASH_REMATCH[2]}
        per=100
        [[ $ep =~ (^|[?\&])per_page=([0-9]+) ]] && per=${BASH_REMATCH[2]}
        jq -c --arg r "$rid" --argjson p "$page" --argjson per "$per" '
          (.artifacts[$r] // []) as $all
          | {total_count: ($all | length), artifacts: ($all[(($p - 1) * $per):($p * $per)])}' "$CFG"
        exit 0 ;;
      repos/o/r/actions/runs/*)
        rid=${ep#repos/o/r/actions/runs/}
        rf=$(jq -r '.read_failures // 0' "$CFG")
        if [ "$rf" -gt 0 ]; then
          jq -c '.read_failures = (.read_failures - 1)' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
          echo "gh: Service Unavailable (HTTP 503)" >&2
          exit 1
        fi
        det=$(jq -c --arg r "$rid" '.run_details[$r] // empty' "$CFG")
        if [ -n "$det" ]; then printf '%s\n' "$det"; exit 0; fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
      repos/o/r/actions/artifacts/*/zip)
        rest=${ep#repos/o/r/actions/artifacts/}
        aid=${rest%%/zip}
        zp="$SA/artifacts/$aid.zip"
        if [ -f "$zp" ]; then cat "$zp"; exit 0; fi
        printf '{"message":"Not Found","status":"404"}\ngh: Not Found (HTTP 404)\n' >&2; exit 1 ;;
    esac
  else
    jq -cn --arg method "$method" --arg ep "$ep" --arg input "$input" --arg f "${fields[*]-}" \
      '{method: $method, ep: $ep, input: $input, fields: $f}' >> "$LOG"
    case $ep in
      repos/o/r/git/refs)
        ref=''; sha=''
        for kv in "${fields[@]}"; do
          case $kv in ref=*) ref=${kv#ref=} ;; sha=*) sha=${kv#sha=} ;; esac
        done
        br=${ref#refs/heads/}
        jq -c --arg b "$br" --arg s "$sha" '.branches[$b] = $s' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        jq -cn --arg r "$ref" --arg s "$sha" '{ref: $r, object: {sha: $s}}'
        exit 0 ;;
      repos/o/r/contents/*)
        path=${ep#repos/o/r/contents/}
        br=$(jq -r .branch <<<"$input")
        content=$(jq -r .content <<<"$input")
        jq -c --arg k "$br:$path" --arg c "$content" \
          '.files[$k] = {sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", content: $c}' \
          "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        printf '{"content":{"path":"%s"}}\n' "$path"
        exit 0 ;;
      repos/o/r/statuses/*|repos/{owner}/{repo}/statuses/*)
        sha=${ep##*/statuses/}
        state=''; ctx=''; desc=''
        for kv in "${fields[@]}"; do
          case $kv in state=*) state=${kv#state=} ;; context=*) ctx=${kv#context=} ;; description=*) desc=${kv#description=} ;; esac
        done
        jq -cn --arg s "$sha" --arg st "$state" --arg c "$ctx" --arg d "$desc" \
          '{sha: $s, state: $st, context: $c, description: $d}' >> "$SA/statuses.jsonl"
        printf '{"state":"%s"}\n' "$state"
        exit 0 ;;
      repos/o/r/actions/runs/*/cancel)
        rest=${ep#repos/o/r/actions/runs/}
        rid=${rest%%/cancel}
        printf '%s\n' "$rid" >> "$SA/cancels.log"
        jq -c --arg r "$rid" '
          if .run_details[$r] then .run_details[$r].status = "completed" | .run_details[$r].conclusion = "cancelled" else . end' \
          "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        printf '{}\n'
        exit 0 ;;
      repos/o/r/actions/workflows/conveyor-suite.yml/dispatches)
        printf '%s\n' "$input" >> "$SA/dispatches.jsonl"
        if [ -x "$SA/on_dispatch" ]; then
          "$SA/on_dispatch" "$input" || exit $?
        fi
        exit 0 ;;
    esac
  fi
fi
printf 'unexpected gh call: %s\n' "$*" >&2
exit 2
EOF
  chmod +x "$STUB/gh"
  [ "$(command -v gh)" = "$STUB/gh" ] || fail "gh on PATH is not the stub: $(command -v gh)"
}

sa_cfg() { # <jq filter> [jq args...]
  local f=$1; shift
  jq -c "$@" "$f" "$STUB/sa/config.json" > "$STUB/sa/config.json.new" && mv "$STUB/sa/config.json.new" "$STUB/sa/config.json"
}

sa_ready_actions() { # <machines>
  local machines=${1:-3} wf b64 sha
  loop control suite-machine actions --machines "$machines" >/dev/null || fail "could not set actions suite machine"
  wf=$(loop suite-machine workflow show) || fail "workflow show failed"
  b64=$(printf '%s\n' "$wf" | base64 | tr -d '\n\r')
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST"
  jq -cn --arg b "2222222222222222222222222222222222222222" --arg id "probe-ready" \
    '{blob: $b, runId: $id, at: "2026-12-30T00:00:00Z"}' > "$ST/suite-actions-probe.json"
  sa_cfg '.actions_enabled = true
    | .files["main:.github/workflows/conveyor-suite.yml"] = {sha: "2222222222222222222222222222222222222222", content: $c}
    | .runs = [{id: 99, name: "conveyor-suite probe-ready", display_title: "conveyor-suite probe-ready", status: "completed", conclusion: "success", html_url: "https://github.com/o/r/actions/runs/99"}]
    | .commits = [$s]
    | .branches.main = $s' --arg c "$b64" --arg s "$sha"
  [ -z "${SA_ORIG:-}" ] || [ ! -d "${SA_ORIG:-}" ] || git -C "$SA_ORIG" fetch -q "$R" "$sha:refs/heads/main"
  git -C "$R" update-ref refs/remotes/origin/main "$sha"
}

sa_make_zip() { # <zip_path> <rc> <wt_test> <test_full_log> [ok_cases_csv] [failed_cases_csv]
  python3 - "$@" <<'PY'
import os, sys, zipfile
zp, rc, wtest, tlog = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
oks = [x for x in (sys.argv[5].split(",") if len(sys.argv) > 5 else []) if x]
fails = [x for x in (sys.argv[6].split(",") if len(sys.argv) > 6 else []) if x]
os.makedirs(os.path.dirname(zp), exist_ok=True)
with zipfile.ZipFile(zp, "w") as zf:
    zf.writestr("wt.rc", str(rc) + "\n")
    zf.writestr("wt.test", wtest)
    zf.writestr("testlog/test-full.log", tlog)
    for c in oks:
        zf.writestr(f"testlog/cases/ok/{c}", "")
    for c in fails:
        zf.writestr(f"testlog/cases/failed/{c}", "")
PY
}
