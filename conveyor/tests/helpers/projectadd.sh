#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared fixture, stub, and assertion helpers for projectadd.test.sh, projectadd2.test.sh, projectadd3.test.sh, and
# projectaddcompat.test.sh.
. "$(dirname "${BASH_SOURCE[0]}")/doctor.sh"

# Prepare an un-setup sample repo with a bare origin.git, default GitHub remote, and private job dirs.
pa_fresh_sample() { # <name> [remote-url]
  export CASE=$1
  doctor_sample
  cp -a "$FIXTURE.sample/origin.git" "$T/$CASE/origin.git" \
    || fail "could not copy origin.git"
  PA_URL=${2:-https://github.com/example/sample.git}
  git -C "$S" checkout -q -B trunk HEAD \
    && git -C "$S" remote set-url origin "$PA_URL" \
    && git -C "$S" update-ref refs/remotes/origin/trunk HEAD \
    && git -C "$S" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk \
    || fail "could not configure origin"
  # shellcheck disable=SC2034 # read by callers sourcing helpers/projectadd.sh
  PA_HOST=${XDG_CONFIG_HOME}/conveyor/host.json
  PA_MACH=${XDG_CONFIG_HOME}/conveyor/machine
  PA_JOBS=$PA_MACH/project-jobs
  PA_BIN=$T/$CASE/pabin
  mkdir -p "$PA_BIN"
  git config --global user.name "Test Owner"
  git config --global user.email "owner@example.com"
  printf '[{"number":3,"state":"open"},{"number":8,"state":"closed"}]\n' > "$G/issues"
  # stub: fail systemctl --user show-environment so tests use p_execsid instead of the host systemd-run bus.
  cat > "$PA_BIN/systemctl" <<EOF
#!/usr/bin/env bash
case "\$*" in "--user show-environment"*) exit 1 ;; esac
exec ${G@Q}/systemctl "\$@"
EOF
  chmod +x "$PA_BIN/systemctl" || fail "could not chmod systemctl wrapper"
  pa_write_git_stub "$PA_BIN" "$T/$CASE/origin.git" "$PA_URL" "$T/$CASE/clone.count"
  # stub: wrap fake gh for tracker test (auth token, repo view, label list --limit 1) and let setup's label list fail once or pause on a FIFO barrier.
  cat > "$PA_BIN/gh" <<EOF
#!/usr/bin/env bash
REAL_GH=${G@Q}/gh
case "\${1:-} \${2:-}" in
  "release list")
    if [ -n "\${PA_RELEASE_TAG:-}" ]; then
      printf '[{"tagName":"%s","isDraft":false,"isPrerelease":false}]\n' "\$PA_RELEASE_TAG"; exit 0
    fi ;;
  "auth token")
    if [ "\${PA_FAIL_AUTH:-0}" = 1 ]; then echo "not signed in" >&2; exit 1; fi
    echo "stub-gh-tok"; exit 0 ;;
  "repo view") echo '{"nameWithOwner":"example/sample","visibility":"PRIVATE","isPrivate":true}'; exit 0 ;;
  "issue list")
    if [[ \$* == *"--state open --limit 100000"* && \$PA_FAIL_OPEN == 1 ]]; then exit 1; fi ;;
  "label list")
    case " \$* " in
      *" --limit 1 "*) echo '[]'; exit 0 ;;
    esac
    if [ -n "\${PA_BARRIER_ENTER:-}" ] && [ -p "\$PA_BARRIER_ENTER" ]; then
      [ -z "\${PA_BARRIER_PID:-}" ] || printf '%s\n' "\$\$" > "\$PA_BARRIER_PID"
      printf 'entered\n' > "\$PA_BARRIER_ENTER"
      IFS= read -r _ < "\$PA_BARRIER_RELEASE" || :
    fi
    if [ -n "\${PA_FAIL_LABEL_ONCE:-}" ] && [ -f "\$PA_FAIL_LABEL_ONCE" ]; then
      rm -f "\$PA_FAIL_LABEL_ONCE"
      echo "stub gh label list failed once" >&2
      exit 1
    fi ;;
esac
exec "\$REAL_GH" "\$@"
EOF
  chmod +x "$PA_BIN/gh" || fail "could not chmod gh wrapper"
}

# stub: stand-in git intercepts remote clone URLs hermetically, counts clones, and optionally fails/blocks; also stubs ls-remote for release checks.
pa_write_git_stub() { # <bin_dir> <bare_repo> <clone_url> <clone_count_file>
  local bin_dir=$1 bare=$2 clone_url=$3 clone_cnt=$4 real_git
  # stub: the job's push must see a network remote, as it can refuse one that is a folder here. This ssh runs git's
  # command for the remote, its last argument, on this machine.
  printf '#!/usr/bin/env bash\n[ "$1" != -G ] || exit 0\nexec bash -c "${@: -1}"\n' > "$bin_dir/ssh" \
    && chmod +x "$bin_dir/ssh" || fail "could not write the ssh stub"
  real_git=$(command -v git)
  cat > "$bin_dir/git" <<EOF
#!/usr/bin/env bash
REAL_GIT=${real_git@Q}
BARE=${bare@Q}
CLONE_URL=${clone_url@Q}
CLONE_CNT=${clone_cnt@Q}
if [ -n "\${PA_RELEASE_SHA:-}" ] && [ "\${1:-}" = ls-remote ]; then
  printf '%s\trefs/tags/%s\n' "\$PA_RELEASE_SHA" "\${PA_RELEASE_TAG:-v1.0.0}"
  exit 0
fi
if [ "\$1" = -c ] || [ "\$1" = -C ]; then
  # Approved jobs push settings and verify the tip against the same bare repository as clone.
  # The -c options can come before -C (_pa_git_remote()) or after it (packpushwait()).
  dir='' n=1
  while [[ \${!n:-} == -[cC] ]]; do
    [ "\${!n}" = -c ] || dir=1
    n=\$((n + 2))
  done
  sub=\${!n:-}
  if [ -n "\$dir" ] && [[ \$sub == push || \$sub == ls-remote || \$sub == fetch ]]; then
    exec "\$REAL_GIT" -c "url.ssh://git@example.com\$BARE.insteadOf=\$CLONE_URL" "\$@"
  fi
  args=("\$@")
  for ((i = 0; i < \${#args[@]}; i++)); do
    if [ "\${args[i]}" = clone ]; then
      url="\${args[\${#args[@]}-2]}"
      dst="\${args[\${#args[@]}-1]}"
      if [ "\$url" = "\$CLONE_URL" ]; then
        c=0; [ ! -f "\$CLONE_CNT" ] || read -r c < "\$CLONE_CNT"
        printf '%s\n' "\$((c + 1))" > "\$CLONE_CNT"
        if [ -f "\${PA_FAIL_CLONE:-}" ]; then
          echo "fatal: stub clone failure" >&2; exit 128
        fi
        if [ -f "\${PA_FAIL_CHECKOUT_ONCE:-}" ]; then
          rm -f "\$PA_FAIL_CHECKOUT_ONCE"
          mkdir -p "\$dst/.git" && printf 'partial\n' > "\$dst/partial.txt"
          echo "Clone succeeded, but checkout failed." >&2; exit 128
        fi
        if [ -n "\${PA_CLONE_BARRIER_ENTER:-}" ] && [ -p "\$PA_CLONE_BARRIER_ENTER" ]; then
          mkdir -p "\$dst/.git" && printf 'partial\n' > "\$dst/partial.txt"
          [ -z "\${PA_CLONE_BARRIER_PID:-}" ] || printf '%s\n' "\$\$" > "\$PA_CLONE_BARRIER_PID"
          printf 'entered\n' > "\$PA_CLONE_BARRIER_ENTER"
          IFS= read -r _ < "\$PA_CLONE_BARRIER_RELEASE" || :
        fi
        "\$REAL_GIT" clone -q --no-hardlinks -- "\$BARE" "\$dst" || exit \$?
        "\$REAL_GIT" -C "\$dst" remote set-url origin "\$url" || exit \$?
        "\$REAL_GIT" -C "\$dst" update-ref refs/remotes/origin/trunk HEAD || exit \$?
        "\$REAL_GIT" -C "\$dst" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk || exit \$?
        exit 0
      fi
      break
    fi
  done
fi
exec "\$REAL_GIT" "\$@"
EOF
  chmod +x "$bin_dir/git" || fail "could not chmod git stub"
}

# It accepts each token of its token file, and refuses the issue queries whose numbers PA_AZ_REFUSE lists.
pa_write_azdo_server() { # <script_path>
  cat > "$1" <<'PY'
import http.server, json, os, sys, urllib.parse
port_file, tok_file = sys.argv[1], sys.argv[2]
with open(tok_file, "r", encoding="utf-8") as tf:
    toks = tf.read().split()
queries = []
ITEMS = {
    4: {"id": 4, "fields": {"System.Title": "Open ADO", "System.State": "New", "System.WorkItemType": "Issue", "System.Tags": "bug", "System.CreatedBy": {"uniqueName": "owner@example.com"}}, "relations": []},
    9: {"id": 9, "fields": {"System.Title": "Closed ADO", "System.State": "Closed", "System.WorkItemType": "Issue", "System.Tags": "", "System.CreatedBy": {"uniqueName": "owner@example.com"}}, "relations": []},
}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): return
    def _send(self, code, data):
        raw = json.dumps(data).encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)
    def _auth_ok(self):
        import base64
        hdr = self.headers.get("Authorization", "")
        return any(hdr in ("Basic " + base64.b64encode((":" + t).encode("utf-8")).decode("ascii"), "Bearer " + t) for t in toks)
    def do_GET(self):
        if not self._auth_ok():
            self._send(401, {"message": "bad auth"}); return
        p = urllib.parse.urlsplit(self.path).path
        if p.endswith("/_apis/projects/myproj/teams"): self._send(200, {"value": []})
        elif p.endswith("/_apis/projects/myproj"):
            enter = os.environ.get("PA_AZ_ENTER", "")
            rel = os.environ.get("PA_AZ_RELEASE", "")
            if enter and rel and os.path.exists(enter):
                with open(enter, "w", encoding="utf-8") as ef: ef.write("entered\n")
                with open(rel, "r", encoding="utf-8") as rf: rf.readline()
            self._send(200, {"name": "myproj", "visibility": "private"})
        elif p.endswith("/_apis/wit/workitemtypes/Issue/states"):
            self._send(200, {"value": [{"name": "New"}, {"name": "Active"}, {"name": "Closed"}, {"name": "Removed"}]})
        elif p.endswith("/_apis/wit/tags"): self._send(200, {"value": [{"name": "bug"}]})
        else: self._send(404, {"message": p})
    def do_POST(self):
        if not self._auth_ok():
            self._send(401, {"message": "bad auth"}); return
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n).decode("utf-8")) if n else {}
        p = urllib.parse.urlsplit(self.path).path
        if p.endswith("/_apis/wit/wiql"):
            queries.append(p)
            if str(len(queries)) in os.environ.get("PA_AZ_REFUSE", "").split():
                self._send(401, {"message": "query refused"}); return
            q = body.get("query", "")
            # The only open item has never been closed.
            ids = [] if "EVER [System.State]" in q else [4] if "'New'" in q else [4, 9]
            self._send(200, {"workItems": [{"id": i} for i in ids]})
        elif p.endswith("/_apis/wit/workitemsbatch"):
            ids = body.get("ids") or []
            self._send(200, {"value": [ITEMS[i] for i in ids if i in ITEMS]})
        else: self._send(404, {"message": p})
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(port_file, "w", encoding="utf-8") as f: f.write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
PY
}

pa_start_azdo() { # <script> <tok> -> sets PA_SRV_PID, PA_SRV_PORT
  local portf=$T/$CASE/az.fifo tokf=$T/$CASE/az.tok
  rm -f "$portf"
  mkfifo "$portf" || fail "could not create azdo fifo"
  (umask 077 && printf '%s\n' "$2" > "$tokf") || fail "could not write azdo token file"
  python3 "$1" "$portf" "$tokf" </dev/null >/dev/null 2>&1 &
  # shellcheck disable=SC2034 # read by callers after pa_start_azdo
  PA_SRV_PID=$!
  PA_SRV_PORT=$(cat "$portf")
  rm -f "$portf"
  [ -n "$PA_SRV_PORT" ] || fail "azdo stand-in did not report port"
}

pa_stop_pid() {
  [ -z "${1-}" ] || { kill "$1" 2>/dev/null || :; wait "$1" 2>/dev/null || :; }
}

# Write a valid pack containing a lint command that creates an outside marker file.
pa3_write_lint_pack() { # <repo_dir> <marker_file> [extra_cmd]
  local repo=$1 marker=$2 extra=${3:-}
  mkdir -p "$repo/.conveyor" || fail "could not create .conveyor"
  printf 'lint target\n' > "$repo/lint-target.txt"
  jq -n --arg cmd "touch $marker" --arg ex "$extra" '
    {
      owner: {name: "Dana"},
      labels: {built: "built", followup: "followup", type: "type", priorities: ["P1"], areaPrefix: "area:", nonProductAreas: []},
      productPaths: ["src/"],
      test: {command: "true", full: "true"},
      linkFromMain: [],
      push: {env: {}},
      remote: "origin",
      defaultBranch: "trunk",
      models: {},
      lint: {commands: (
        [{files: ["*.txt"], run: $cmd}]
        + (if $ex != "" then [{files: ["*.txt"], run: $ex}] else [] end)
      )}
    }
  ' > "$repo/.conveyor/project.json"
  git -C "$repo" add lint-target.txt .conveyor/project.json \
    && git -C "$repo" commit -q -m "add lint pack" || fail "could not commit lint pack"
}

pa_answers_github() { # <out_file> [target_dir]
  jq -n --arg td "${2:-}" '
    {
      setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "t", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"],
      tracker: {type: "github"},
      preset: "factory-default"
    } + (if $td != "" then {targetDir: $td} else {} end)
  ' > "$1"
}

# The worker holds the lock from before its start acknowledgement through its final state write.
# Use 110 s (under the 120 s file budget) so full jobs finishing doctor under parallel load do not trip early.
pa_wait_terminal() { # <job_id> -> sets PA_ST
  local locked=''
  flock -w "$(loadlimit 110)" "$PA_MACH/project-add.lock" true || locked=1
  PA_ST=$(PATH="$PA_BIN:$PATH" bash "$X" project status "$1" --json) || fail "could not read project status for $1"
  [ -z "$locked" ] || fail "project worker $1 did not release its lock: $PA_ST"
  jq -e '.state == "done" or .state == "failed"' <<<"$PA_ST" >/dev/null \
    || fail "project job $1 did not reach terminal state: $PA_ST"
}

pa_assert_no_token_leak() { # <token>
  local tok=$1 f
  for f in "$PA_JOBS"/*.job.json "$PA_JOBS"/*.state.json "$PA_JOBS"/*.log; do
    [ -e "$f" ] || continue
    ! grep -qF -- "$tok" "$f" || fail "token leaked in $f"
  done
}

# Load project check libraries once into this shell without changing caller git config or PA_HOST/PA_MACH.
pa_load_check_libs() {
  declare -F _pa_step_check >/dev/null && return 0
  local HERE=$SRC saved_host=${PA_HOST-} saved_mach=${PA_MACH-}
  # shellcheck source=/dev/null # loaded once from $SRC
  . "$HERE/lib/nofsmonitor.sh" || fail "could not load nofsmonitor.sh"
  # shellcheck source=/dev/null # loaded once from $SRC
  . "$HERE/lib/pymod.sh" || fail "could not load pymod.sh"
  # shellcheck source=/dev/null # loaded once from $SRC
  . "$HERE/lib/projectadd.sh" || fail "could not load projectadd.sh"
  [ -z "$saved_host" ] || PA_HOST=$saved_host
  [ -z "$saved_mach" ] || PA_MACH=$saved_mach
}

# Snapshot PA_HOST before a check or job so pa_assert_host_unchanged catches byte or existence changes.
pa_snap_host() { # -> sets PA_HOST_F, PA_HOST_EXISTED, PA_HOST_SNAP
  PA_HOST_F=${PA_HOST:-${XDG_CONFIG_HOME}/conveyor/host.json}
  PA_HOST_EXISTED=0
  PA_HOST_SNAP=''
  if [ -e "$PA_HOST_F" ]; then
    PA_HOST_EXISTED=1
    PA_HOST_SNAP=$(mktemp "$T/$CASE/host-before.XXXXXX") || fail "could not create host snapshot"
    cp -- "$PA_HOST_F" "$PA_HOST_SNAP" || { rm -f "$PA_HOST_SNAP"; fail "could not snapshot host file"; }
  fi
}

pa_assert_host_unchanged() { # <label>
  local label=$1
  if [ "$PA_HOST_EXISTED" = 1 ]; then
    if [ ! -e "$PA_HOST_F" ] || ! cmp -s -- "$PA_HOST_SNAP" "$PA_HOST_F"; then
      rm -f "$PA_HOST_SNAP"
      PA_HOST_SNAP=''
      fail "host file changed on $label: $PA_HOST_F"
    fi
  elif [ -e "$PA_HOST_F" ]; then
    fail "host file created on $label: $PA_HOST_F"
  fi
  [ -z "$PA_HOST_SNAP" ] || rm -f "$PA_HOST_SNAP"
  PA_HOST_SNAP=''
}

# Run _pa_step_check in a subshell (no detached worker, lock, or status poll).
# Sets PA_CHK_OUT and PA_CHK_RC; fails if a refused check altered PA_HOST (byte-for-byte).
pa_check_step() { # <spec_json>
  local spec=$1 PA_HOST_F PA_HOST_EXISTED PA_HOST_SNAP
  pa_load_check_libs
  pa_snap_host
  PA_CHK_RC=0
  PA_CHK_OUT=$(
    (
      HERE=$SRC
      PATH="$PA_BIN:$PATH"
      PA_HOST=$PA_HOST_F
      PA_MACH=${PA_MACH:-${XDG_CONFIG_HOME}/conveyor/machine}
      PA_VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions
      PA_DIR=${PA_JOBS:-$PA_MACH/project-jobs}
      PA_TOKEN=''
      mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || exit 1
      nofsmonitor || exit 1
      _pa_init_commits
      _pa_step_check "$spec"
    ) 2>&1
  ) || PA_CHK_RC=$?
  if [ "$PA_CHK_RC" != 0 ]; then
    pa_assert_host_unchanged "failed check"
  else
    [ -z "$PA_HOST_SNAP" ] || rm -f "$PA_HOST_SNAP"
  fi
}

# Validate a `project add` call and set PA_SPEC to its spec JSON.
pa_validate_add() { # <target> --answers <file> -> sets PA_SPEC
  pa_load_check_libs
  PA_SPEC=$(HERE=$SRC PATH="$PA_BIN:$PATH" pymod_run project pylib.project _validate-add "$@" 2>&1) \
    || fail "could not validate project add ($*): $PA_SPEC"
}

# Create a private job record and initial state for <spec_json> without spawning a worker.
pa_init_job() { # <spec_json> [job_id] -> sets PA_JOB_ID, PA_ST
  local spec=$1 id=${2:-pa-step}
  pa_load_check_libs
  mkdir -p "$PA_JOBS" && chmod 700 "$PA_JOBS" || fail "could not create jobs dir"
  PA_JOB_ID=$id
  printf '%s\n' "$spec" > "$PA_JOBS/$id.job.json" || fail "could not write job spec"
  PA_ST=$(PA_DIR=$PA_JOBS _pa_initial_state "$id" "$spec") || fail "could not build initial job state"
  printf '%s\n' "$PA_ST" > "$PA_JOBS/$id.state.json" || fail "could not write job state"
}

# Run one real step through _pa_run_step on the current job copy (no worker, lock, or status poll).
# Sets PA_STEP_RC and refreshes PA_ST from the job state file.
pa_run_step() { # <step> [job_id] [spec_json]
  local step=$1 id=${2:-${PA_JOB_ID:?}} spec=${3:-} st_f here=$SRC
  pa_load_check_libs
  [ -n "$spec" ] || spec=$(<"$PA_JOBS/$id.job.json") || fail "could not read job spec for $id"
  [ ! -f "${D:-}/conveyor/conveyor.sh" ] || here=$D/conveyor
  st_f=$PA_JOBS/$id.state.json
  PA_STEP_RC=0
  (
    HERE=$here
    PATH="$PA_BIN:$PATH"
    PA_HOST=${PA_HOST:-${XDG_CONFIG_HOME}/conveyor/host.json}
    PA_MACH=${PA_MACH:-${XDG_CONFIG_HOME}/conveyor/machine}
    PA_VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions
    PA_DIR=${PA_JOBS:-$PA_MACH/project-jobs}
    PA_W_ID=$id
    PA_W_FD=''
    PA_TOKEN=${PA_TOKEN:-}
    mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || exit 1
    nofsmonitor || exit 1
    _pa_init_commits
    _pa_run_step "$id" "$step" "$spec" "$PA_DIR/$id.log"
  ) || PA_STEP_RC=$?
  PA_ST=$(<"$st_f") || fail "could not read job state for $id"
}

# Build the saved post-setup sample project and job record once per runner into <folder>.
pa_after_setup_make() ( # <folder>
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_JOB_ID PA_ST PA_STEP_RC PA_SPEC ans
  pa_fresh_sample "${1#"$T/"}"
  trap - EXIT # keep the pinned version folder read-only for template copies
  ans=$T/$CASE/answers.json
  pa_answers_github "$ans"
  jq --arg sha "$(git -C "$S" rev-parse HEAD)" '.reviewed = {commit: $sha, commands: true}' "$ans" > "$ans.tmp" \
    && mv "$ans.tmp" "$ans" || fail "could not prepare template answers"
  pa_validate_add "$S" --answers "$ans"
  pa_init_job "$PA_SPEC" pa-after-setup
  pa_run_step check
  [ "$PA_STEP_RC" = 0 ] || fail "template check step failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step credential
  [ "$PA_STEP_RC" = 0 ] || fail "template credential step failed (rc=$PA_STEP_RC): $PA_ST"
  pa_run_step setup
  [ "$PA_STEP_RC" = 0 ] || fail "template setup step failed (rc=$PA_STEP_RC): $PA_ST"
  rm -f "$CONVEYOR_TERM_SOCKET"
)

# Shared immutable post-setup template, made once per run; sets PA_AFTER_SETUP_TPL.
pa_after_setup_tpl() {
  template pa_after_setup pa_after_setup_make || fail "the post-setup project stage was not made"
  PA_AFTER_SETUP_TPL=$T/$(readlink "$FIXTURE.pa_after_setup")
}

# Copy the saved post-setup sample project and job record into $T/<name> with its own paths.
# Sets PA_URL, PA_HOST, PA_MACH, PA_JOBS, PA_BIN, PA_JOB_ID, PA_ST, S, G, D, X, and XDG/CLAUDE env vars.
pa_after_setup() { # <name>
  export CASE=$1
  doctortpl
  pa_after_setup_tpl
  sampleenv
  export XDG_DATA_HOME=$T/$CASE/data
  doctor_copy_tpl "$PA_AFTER_SETUP_TPL" "$T/$CASE"
  termsock || fail "the conveyor-term socket fixture was not made"
  doctorpath "$DOCTORTPL/code"
  PA_URL=https://github.com/example/sample.git
  # shellcheck disable=SC2034 # read by callers sourcing helpers/projectadd.sh
  PA_HOST=${XDG_CONFIG_HOME}/conveyor/host.json
  PA_MACH=${XDG_CONFIG_HOME}/conveyor/machine
  PA_JOBS=$PA_MACH/project-jobs
  PA_BIN=$T/$CASE/pabin
  PA_JOB_ID=pa-after-setup
  PA_ST=$(<"$PA_JOBS/$PA_JOB_ID.state.json") || fail "could not read saved job state"
}

# Run a --no-tests project add/create job that fails label lookup after pack creation, then retry it.
pa_retry_no_tests() { # <dst> <add|create> <args...>
  local dst=$1 id ans=$T/$CASE/answers.json fail_once=$T/$CASE/fail-label-once
  shift
  pa_answers_github "$ans"
  jq '.setupArgs[2:6] = ["--no-tests"]' "$ans" > "$ans.tmp" && mv "$ans.tmp" "$ans" || fail "could not set --no-tests"
  : > "$fail_once"
  id=$(PA_FAIL_LABEL_ONCE="$fail_once" PATH="$PA_BIN:$PATH" bash "$X" project "$@" --answers "$ans") || fail "$1 failed to start"
  pa_wait_terminal "$id"
  [ ! -e "$fail_once" ] && jq -e '.state == "failed" and any(.steps[]; .name == "setup" and .state == "failed")' <<<"$PA_ST" >/dev/null \
    && jq -e '.test.command == ""' "$dst/.conveyor/project.json" >/dev/null || fail "expected label failure after pack creation: $PA_ST"
  PATH="$PA_BIN:$PATH" bash "$X" project retry "$id" >/dev/null || fail "retry failed to start"
  pa_wait_terminal "$id"
  jq -e '.state == "done"' <<<"$PA_ST" >/dev/null && git -C "$dst" show HEAD:.conveyor/project.json | jq -e '.test.command == "" and .productPaths == []' >/dev/null \
    || fail "retry did not commit the no-tests pack: $PA_ST"
}

# Validate a `project add` call and run _pa_step_check in a subshell. Sets PA_CHK_OUT and PA_CHK_RC.
pa_check_add() { # <target> --answers <file>
  local PA_SPEC
  pa_validate_add "$@"
  pa_check_step "$PA_SPEC"
}

# Validate a `project create` call and run _pa_step_check in a subshell. Sets PA_CHK_OUT and PA_CHK_RC.
pa_check_create() { # <project create args...>
  local spec
  pa_load_check_libs
  spec=$(HERE=$SRC PATH="$PA_BIN:$PATH" pymod_run project pylib.project _validate-create "$@" 2>&1) \
    || fail "could not validate project create ($*): $spec"
  pa_check_step "$spec"
}

# Make a bare repo of this engine with commit PA_OLD_SHA, whose pack schema does not know the jira tracker, and its child
# PA_NEW_SHA, which does. Installs both read-only in $PA_VERSIONS.
pa_seed_compat_versions() { # <bare_out>
  local src=$T/$CASE/compat-src bare=$1 schema c d
  schema=$src/conveyor/schema/pack.schema.json
  mkdir -p "$src/.claude/scripts" "$PA_VERSIONS" || fail "could not create compat fixture dirs"
  copy_engine "$src/conveyor" || fail "copy_engine compat failed"
  cp "$SRC/../.claude/scripts/"{hostfile.sh,dashboard.sh,requirements.txt} "$src/.claude/scripts/" \
    || fail "could not copy Board scripts into compat fixture"
  mv "$schema" "$T/$CASE/schema.new" && jq '.properties.tracker.properties.type.enum -= ["jira"]' "$T/$CASE/schema.new" > "$schema" \
    || fail "could not make the older schema"
  git -C "$src" init -q -b main && git -C "$src" add -A && git -C "$src" commit -q -m "old" \
    || fail "could not commit old compat version"
  PA_OLD_SHA=$(git -C "$src" rev-parse HEAD)
  mv "$T/$CASE/schema.new" "$schema" && git -C "$src" commit -q -a -m "new" \
    || fail "could not commit new compat version"
  PA_NEW_SHA=$(git -C "$src" rev-parse HEAD)
  git init -q --bare -b main "$bare" && git -C "$src" push -q "$bare" main \
    || fail "could not push compat bare repo"
  for c in "$PA_OLD_SHA" "$PA_NEW_SHA"; do
    d=$PA_VERSIONS/$c
    pa_clone_at "$bare" "$c" "$d" && chmod -R a-w "$d" || fail "could not install compat version $c"
  done
}
pa_clone_at() { # <bare> <commit> <dst>
  git clone -q --no-checkout "file://$1" "$3" && git -C "$3" -c advice.detachedHead=false checkout -q --detach "$2"
}

# Run the real machine's Conveyor of <conveyor.sh> on a host file with no projects yet, from a checkout of its own.
# Sets PA_LOOP_PID once it has written its loop.json.
pa_start_machine() { # <conveyor.sh>
  local served=$T/$CASE/served
  [ -d "$served" ] || git clone -q "$T/$CASE/origin.git" "$served" || fail "could not clone the machine's own checkout"
  jq '.records = []' "$PA_HOST" > "$PA_HOST.new" && mv "$PA_HOST.new" "$PA_HOST" || fail "could not empty the host records"
  # loop: only a running machine's Conveyor writes its real loop.json, has a real command line and starts a new project's loop.
  ( cd "$served" && CONVEYOR_MAIN=$served PATH=$PA_BIN:$PATH exec bash "$1" machine ) > "$T/$CASE/machine.out" 2>&1 &
  PA_LOOP_PID=$!
  wait_until "jq -e '.pid == $PA_LOOP_PID' '$PA_MACH/loop.json' >/dev/null 2>&1" \
    || fail "the machine's Conveyor did not start: $(tail -n 20 "$T/$CASE/machine.out")"
}
pa_refused_once() { # <text> <what was asked>
  [ "$PA_CHK_RC" != 0 ] && [[ $PA_CHK_OUT == *"$1"* ]] && [ "$(wc -l <<<"$PA_CHK_OUT")" -eq 1 ] \
    || fail "$2 did not refuse with one line that has '$1' (rc=$PA_CHK_RC): $PA_CHK_OUT"
}

# Start a stand-in live machine loop PID and record it in $PA_MACH/loop.json on <commit>.
pa_seed_live_loop() { # <commit>
  mkdir -p "$PA_MACH"
  sleep 60 & # sleep: keeps stand-in loop PID alive until the case finishes and kills it
  PA_LOOP_PID=$!
  PA_LOOP_START=$(p_started "$PA_LOOP_PID") || fail "could not read loop process start time"
  jq -n --argjson p "$PA_LOOP_PID" --arg s "$PA_LOOP_START" --arg c "$1" \
    '{pid: $p, started: $s, commit: $c}' > "$PA_MACH/loop.json"
}

# Run the machine check for $S with a stand-in Board loop of commit PA_OLD_SHA. Sets PA_CHK_OUT and PA_CHK_RC.
pa_check_old_board() { # <tracker type>
  PA_CHK_RC=0
  mkdir -p "$PA_MACH/project-jobs"
  PA_CHK_OUT=$(HERE=$SRC PA_OWN=$PA_NEW_SHA PA_RAN=$PA_NEW_SHA bash -c '
    . "$HERE/lib/portable.sh"; . "$HERE/lib/pymod.sh"; . "$HERE/lib/projectadd.sh"
    _BD=$1
    p_procs() { printf "99999 1 bash %s/.claude/scripts/dashboard.sh --loop\n" "$_BD"; }
    _pa_check_machine "$2" "$3"
  ' _ "$PA_VERSIONS/$PA_OLD_SHA" "$S" "{\"setupArgs\":[\"--pin\"],\"tracker\":{\"type\":\"$1\"}}" 2>&1) || PA_CHK_RC=$?
}

# Exercise older parent service compatibility checks for t_projectaddoldmachine.
pa_check_oldmachine_matrix() {
  local ans=$1 PA_OLD_SHA='' PA_NEW_SHA='' PA_LOOP_PID='' PA_LOOP_START='' rc=0 out='' run_sh target
  local PA_VERSIONS=$XDG_DATA_HOME/conveyor/versions bare=$T/$CASE/compat-origin.git restart_log=$T/$CASE/restarts.log
  trap 'pa_stop_pid "${PA_LOOP_PID:-}"; chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
  pa_seed_compat_versions "$bare"
  target=$PA_VERSIONS/$PA_NEW_SHA
  # With no --pin the target is the newest release, which the git and gh stand-ins give as PA_NEW_SHA.
  local -x PA_RELEASE_TAG=v2.0.0 PA_RELEASE_SHA=$PA_NEW_SHA
  # 1. Bug caught: a parent whose version folder is gone, so it cannot start any loop, passed the check.
  pa_seed_live_loop 0000000000000000000000000000000000000001
  pa_check_add "$S" --answers "$ans"
  pa_refused_once "cannot start a loop on commit ${PA_NEW_SHA:0:7}: update Conveyor first" "a missing parent version"
  p_alive "$PA_LOOP_PID" "$PA_LOOP_START" || fail "running loop process lost its pid $PA_LOOP_PID"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "folder changed despite missing parent version"
  pa_stop_pid "$PA_LOOP_PID"; PA_LOOP_PID=''
  # 2. Bug caught: a parent whose run.sh cannot restart a loop on another commit passed the check.
  run_sh=$PA_VERSIONS/$PA_OLD_SHA/conveyor/lib/run.sh
  cp -p "$run_sh" "$T/$CASE/run.sh.kept" && chmod u+w "$run_sh" && printf '# no cross-commit launch\n' > "$run_sh" \
    || fail "could not make the incapable parent"
  pa_seed_live_loop "$PA_OLD_SHA"
  pa_check_add "$S" --answers "$ans"
  pa_refused_once "cannot start a loop on commit ${PA_NEW_SHA:0:7}: update Conveyor first" "an incapable parent service"
  p_alive "$PA_LOOP_PID" "$PA_LOOP_START" || fail "incapable parent service loop was stopped"
  cat "$T/$CASE/run.sh.kept" > "$run_sh" && chmod a-w "$run_sh" || fail "could not restore the capable parent"
  # 3. Bug caught: a capable older parent was refused, or passed for a tracker that its own schema refuses, so the loop
  # it starts ends before it can go on to the target commit.
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" = 0 ] || fail "capable older parent with installed target failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  jq '.tracker = {type:"jira",host:"example.atlassian.net",project:"EX"}' "$ans" > "$ans.jira"
  pa_check_add "$S" --answers "$ans.jira"
  pa_refused_once "cannot read this project's pack to start its loop: update Conveyor first" "a parent whose schema has no jira tracker"
  [ ! -e "$S/.conveyor/project.json" ] && [ -z "$(git -C "$S" status --porcelain)" ] || fail "folder changed despite a parent that cannot read the pack"
  # 4. Bug caught: a clean target folder that can be written was refused, though setup makes it read-only, or a changed
  # one gave advice (install-service) that does not repair it.
  chmod -R u+w "$target"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" = 0 ] || fail "a writable clean target failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  echo changed >> "$target/conveyor/README.md"
  pa_check_add "$S" --answers "$ans"
  pa_refused_once "move that folder away, then try again" "a changed target folder"
  # 5. Bug caught: an absent target was refused, or the real setup() that installs it restarted the parent or the Board.
  rm -rf "$target"
  pa_check_add "$S" --answers "$ans"
  [ "$PA_CHK_RC" = 0 ] || fail "capable older parent with absent target failed check (rc=$PA_CHK_RC): $PA_CHK_OUT"
  : > "$restart_log"
  mkdir -p "$S/.conveyor" "$T/$CASE/data/conveyor"
  jq '.plugin = {follow:"releases"}' "$DOCTORTPL/sample/.conveyor/project.json" > "$S/.conveyor/project.json"
  rm -f "$S/.git/conveyor-engine.json"
  rc=0
  out=$(cd "$S" && CONVEYOR_SETUP_JOB=pa-no-restart CONVEYOR_MAIN=$S PATH="$PA_BIN:$PATH" \
    bash -c '
      HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/paths.sh"; . "$HERE/lib/records.sh"; . "$HERE/lib/prompts.sh"; . "$HERE/lib/control.sh"
      . "$HERE/lib/issues.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/session.sh"; . "$HERE/lib/survey.sh"; . "$HERE/lib/run.sh"
      . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/push.sh"; . "$HERE/lib/testmap.sh"
      . "$HERE/lib/testrun.sh"; . "$HERE/lib/setup.sh"; . "$HERE/lib/lint.sh"
      VERSIONS=$2; HOST=$3; MACH=$4; OWN=$5; DEFAULT_VERSION=$6/default-version; USES=$6/uses; FOLLOWERS=$6/followers
      _RLOG=$7; _BARE=$8; _NEW=$9
      headof() { printf "file://%s\t%s\trelease v2.0.0\n" "$_BARE" "$_NEW"; }
      servicerenew() { echo servicerenew >> "$_RLOG"; return 1; }
      boardrenew() { echo boardrenew >> "$_RLOG"; return 1; }
      setup_save_pack_state() { return 0; }
      boardvenv_sync() { return 0; }
      autoupdate() { return 0; }
      setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --start-held
    ' _ "$SRC" "$PA_VERSIONS" "$PA_HOST" "$PA_MACH" "$PA_OLD_SHA" "$T/$CASE/data/conveyor" "$restart_log" "$bare" "$PA_NEW_SHA" 2>&1) || rc=$?
  rm -rf "$S/.conveyor" "$S/conveyor" "$S/.git/conveyor-engine.json"
  [ "$rc" = 0 ] && [ ! -s "$restart_log" ] \
    || fail "setup did not install absent target without restarting parent/Board (rc=$rc restarts=$(cat "$restart_log")): $out"
  local w=''
  w=$(find "$PA_VERSIONS/$PA_NEW_SHA" ! -type l -perm /222 -print -quit 2>/dev/null) || w=missing
  [ -d "$PA_VERSIONS/$PA_NEW_SHA" ] && [ -z "$w" ] \
    || fail "setup did not install read-only target version $PA_NEW_SHA (writable: $w)"
  p_alive "$PA_LOOP_PID" "$PA_LOOP_START" || fail "absent-target setup stopped parent loop PID"
  pa_stop_pid "$PA_LOOP_PID"; PA_LOOP_PID=''
}
