#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared fixture and stub helpers for pushactions engine tests.

# Locate the real git binary outside $STUB (sa_setup installs $STUB/git before pushact_git_stub runs).
pa_real_git() {
  local p
  while IFS= read -r p; do
    [ -x "$p" ] && [ ! "$p" -ef "$STUB/git" ] && { printf '%s\n' "$p"; return 0; }
  done < <(type -aP git)
  fail "could not find real git outside $STUB"
}

# Shared git stub: rewrite fake GitHub URL (in argv and GIT_CONFIG_KEY_*) to the fixture bare repo.
pushact_git_stub() { # <fake url> <orig bare repo> [extra top shell lines]
  local url=$1 orig=$2 extra=${3:-} real_git match_url=$1
  if [[ $url =~ ^(https?://)([^/?#]+)([/?#].*)?$ ]] && [[ ${BASH_REMATCH[2]} == *@* ]]; then
    match_url="${BASH_REMATCH[1]}${BASH_REMATCH[2]##*@}${BASH_REMATCH[3]}"
  fi
  real_git=$(pa_real_git) || return 1
  # stub: redirect git fetch/ls-remote/push of the fake GitHub origin URL to the fixture bare repo
  cat > "$STUB/git" <<EOF
#!/usr/bin/env bash
$extra
cmd=''
for a in "\$@"; do
  case \$a in
    fetch|ls-remote|push) cmd=\$a; break ;;
  esac
done
if [ -n "\$cmd" ]; then
  if [ -n "\${GIT_CONFIG_COUNT:-}" ]; then
    for ((i = 0; i < GIT_CONFIG_COUNT; i++)); do
      kv="GIT_CONFIG_KEY_\$i"
      [ "\${!kv:-}" = "url.${match_url}.insteadOf" ] && export "GIT_CONFIG_KEY_\$i=url.${orig}.insteadOf"
    done
  fi
  args=()
  for a in "\$@"; do
    if [ "\$a" = origin ] && [ "\$("$real_git" -C "$R" remote get-url origin 2>/dev/null)" = "$url" ]; then args+=("$orig")
    elif [ "\$a" = "$url" ]; then args+=("$orig")
    else args+=("\$a"); fi
  done
  exec "$real_git" "\${args[@]}"
fi
exec "$real_git" "\$@"
EOF
  chmod +x "$STUB/git"
}

# Override sa_setup's git stub so push/fetch/ls-remote all redirect to the fixture's bare repo.
pa_setup() {
  local machines=${1:-2}
  sa_setup
  pushact_git_stub 'https://github.com/o/r.git' "$SA_ORIG"
  # Set push.check and test commands so pushtests() selects changed test files.
  tune '.test.command = "true" | .test.fileCommand = "true" | .push.check = true | .test.full = "bash .conveyor/test-full.sh"'
  mkdir -p "$R/.conveyor"
  printf '#!/usr/bin/env bash\nfiles=()\nif [ -n "${CONVEYOR_SUITE_FILES:-}" ]; then\n  mapfile -t files < <(printf '\''%%s\\n'\'' "${files[@]}" | grep -xFf <(grep . "$CONVEYOR_SUITE_FILES" 2>/dev/null || echo /))\nfi\n' > "$R/.conveyor/test-full.sh"
  chmod +x "$R/.conveyor/test-full.sh"
  git -C "$R" add -f .conveyor/test-full.sh
  git -C "$R" commit -qm "add test-full.sh"
  git -C "$R" push -q "$SA_ORIG" HEAD:refs/heads/main
  sa_ready_actions "$machines"
  loop control push-tests-on actions >/dev/null || fail "could not set push-tests-on actions"
}

pa_land_test() { # <test file> [content]
  local f=$1 body=${2:-'echo ok'} sha
  mkdir -p "$R/$(dirname "$f")"
  printf '#!/usr/bin/env bash\n%s\n' "$body" > "$R/$f"
  chmod +x "$R/$f"
  git -C "$R" add "$f"
  git -C "$R" commit -qm "add $f"
  sha=$(git -C "$R" rev-parse HEAD)
  printf '{"card":"c-pa-%s","issue":7,"step":"landed","time":"2027-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"%s","reason":"","product":false}\n' "${sha:0:8}" "$sha" >> "$ST/cards.jsonl"
  printf '%s\n' "$sha"
}

pa_push() { # <card> <issue> <sha> [env prefix]
  fx_in "${4:-} push '$1' '$2' '$3'"
}

pa_branch_exists() {
  git -C "$SA_ORIG" show-ref --verify --quiet refs/heads/conveyor/push-test
}

pa_on_dispatch() { # <rc> <wt_test> <conclusion>
  local rc=$1 wtest=$2 conc=$3
  cat > "$STUB/sa/on_dispatch" <<EOF
#!/usr/bin/env bash
set -euo pipefail
SA="$STUB/sa"
CFG="\$SA/config.json"
input=\$1
run_id=\$(jq -r '.inputs.run_id' <<<"\$input")
commit=\$(jq -r '.inputs.commit' <<<"\$input")
bsha=\$(git -C "$SA_ORIG" rev-parse --verify refs/heads/conveyor/push-test 2>/dev/null || echo "")
if [ "\$bsha" != "\$commit" ]; then
  echo "MISSING_OR_WRONG_BRANCH expected=\$commit got=\$bsha" >> "\$SA/branch_err.log"
  exit 1
fi
printf '%s\n' "\$bsha" >> "\$SA/branch_ok.log"
n=\$(jq -r '.inputs.lists | fromjson | length' <<<"\$input")
rid=\$(jq -r '.next_run_id // 101' "\$CFG")
. "\$SA/make_zip.sh"
jobs='[]' arts='[]'
for ((i = 0; i < n; i++)); do
  b64=\$(jq -r --argjson i "\$i" '.inputs.lists | fromjson | .[\$i]' <<<"\$input")
  printf '%s' "\$b64" | base64 -d | gzip -dc >> "\$SA/dispatched_files.log"
  aid=\$((rid * 10 + i))
  sa_make_zip "\$SA/artifacts/\$aid.zip" "$rc" $(printf '%q' "$wtest") 'log'
  jobs=\$(jq -c --argjson i "\$i" '. + [{name: ("suite-" + (\$i | tostring)), status: "completed", conclusion: "$conc"}]' <<<"\$jobs")
  arts=\$(jq -c --argjson id "\$aid" --arg nm "conveyor-suite-\${run_id}-\$i" '. + [{id: \$id, name: \$nm}]' <<<"\$arts")
done
url="https://github.com/o/r/actions/runs/\$rid"
jq -c --argjson rid "\$rid" --arg nm "conveyor-suite \$run_id" --arg url "\$url" --argjson jobs "\$jobs" --argjson arts "\$arts" '
  .next_run_id = (\$rid + 1)
  | .runs += [{id: \$rid, name: \$nm, display_title: \$nm, status: "completed", conclusion: "$conc", html_url: \$url}]
  | .run_details[(\$rid | tostring)] = {id: \$rid, status: "completed", conclusion: "$conc", html_url: \$url}
  | .jobs[(\$rid | tostring)] = \$jobs
  | .artifacts[(\$rid | tostring)] = \$arts' "\$CFG" > "\$CFG.new" && mv "\$CFG.new" "\$CFG"
EOF
  chmod +x "$STUB/sa/on_dispatch"
}
