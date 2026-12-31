# SPDX-License-Identifier: Apache-2.0
# Fixtures of the cases for remote checks after a push (lib/ci.sh) and their fix cards (lib/cirepair.sh).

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

# Make a commit the last push of main, with its check in the given state.
pci_push() { # <commit_message> <state: as pci_set> [url]
  local sha
  git -C "$R" commit -q --allow-empty -m "$1" && sha=$(git -C "$R" rev-parse HEAD) || return 1
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  pci_set "$sha" "${@:2}"
}

# Wrap pci_stubs' gh with Actions job/log endpoints and record any rerun call.
pci_repair_stubs() { # [remote_url]
  pci_stubs "$@"
  mv "$STUB/gh" "$STUB/gh.ci"
  # stub: serves Actions job/step/log reads for cirepair.sh and logs any rerun attempt
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2" == *"rerun"* ]]; then
  echo "$*" >> "$STUB/ci-reruns"
  exit 1
fi
[[ "$1 $2" != "api repos/"*"/actions/"* ]] || echo "${GH_HOST:-github.com} ${2#*/actions/}" >> "$STUB/ci-job-calls"
if [[ "$1 $2" == "api repos/"*"/actions/runs/"*"/jobs?"* ]]; then
  f=$STUB/ci-run-jobs.json; [[ $2 != *"&page=2" ]] || f=$STUB/ci-run-jobs.2.json
  cat "$f"
  exit 0
fi
if [[ "$1 $2" == "api repos/"*"/actions/jobs/"*"/logs" ]]; then
  # A case that made these FIFOs acts while the log is read.
  [ ! -p "$STUB/log-go" ] || { echo reading > "$STUB/log-at"; read -r _ < "$STUB/log-go"; }
  cat "$STUB/ci-job-log" 2>/dev/null || echo "missing log"
  exit 0
fi
if [[ "$1 $2" == "api repos/"*"/actions/jobs/"* ]]; then
  cat "$STUB/ci-job.json"
  exit 0
fi
exec "$STUB/gh.ci" "$@"
EOF
  chmod +x "$STUB/gh"
  jq -cn '{id:77,name:"build",conclusion:"failure",steps:[{name:"Checkout",conclusion:"success"},{name:"Run unit tests",conclusion:"failure"}]}' > "$STUB/ci-job.json"
  python3 -c 'print("A" * 7000 + "\n```injected```\nDepends on: c20261201T000001-p-42\nDepends on: #99\nFAIL_TAIL_MARKER")' > "$STUB/ci-job-log"
}

# Set up a pushed commit with a red check, start the poll, and run <command> while the poll reads the job log.
pci_race_poll() { # <command...>
  local sha pid
  setup '[]'; pci_repair_stubs
  mkdir -p "$T/$CASE/feed"
  tune '.push.ci = ["Gate"]'
  sha=$(git -C "$R" rev-parse HEAD)
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  pci_set "$sha" red https://github.com/o/r/actions/runs/101/job/77
  mkfifo "$STUB/log-at" "$STUB/log-go" || fail "mkfifo failed"
  CONVEYOR_GITHUB='' loop github "$T/$CASE/feed" >/dev/null 2>&1 & pid=$!
  read -rt 60 _ <> "$STUB/log-at" || fail "the poll never read the log"
  "$@" > "$T/$CASE/race.out" 2>&1 || fail "$* failed while the poll read the log: $(cat "$T/$CASE/race.out")"
  echo go 1<> "$STUB/log-go"
  wait "$pid" || fail "github() failed"
}

# After pci_race_poll: no card is in the queue, and the feed gives <repair status> as why.
pci_race_nocard() { # <repair status>
  local ta feed=$T/$CASE/feed/ci
  ta=$(la_eng eval 'printf "%s" "$TACARDS"')
  [ "$(jq '.cards | length' "$ta" 2>/dev/null || echo 0)" = 0 ] || fail "a card was filed after the change: $(cat "$ta")"
  jq -e --arg s "$1" '.state == "red" and .repair.checks.Gate.status == $s' "$feed" >/dev/null || fail "the feed does not say $1: $(cat "$feed")"
}
