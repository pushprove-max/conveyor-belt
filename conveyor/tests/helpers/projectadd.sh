#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared fixture, stub, and assertion helpers for projectadd.test.sh, projectadd2.test.sh, and projectadd3.test.sh.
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
  if [ "\$1" = -C ] && [[ \${3:-} == push || \${3:-} == ls-remote ]]; then
    exec "\$REAL_GIT" -c "url.\$BARE.insteadOf=\$CLONE_URL" "\$@"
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

pa_write_azdo_server() { # <script_path>
  cat > "$1" <<'PY'
import http.server, json, os, sys, urllib.parse
port_file, tok_file = sys.argv[1], sys.argv[2]
with open(tok_file, "r", encoding="utf-8") as tf:
    tok_expected = tf.read().strip()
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
        basic = "Basic " + base64.b64encode((":" + tok_expected).encode("utf-8")).decode("ascii")
        bearer = "Bearer " + tok_expected
        return hdr in (basic, bearer)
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
pa_wait_terminal() { # <job_id> -> sets PA_ST
  local locked=''
  flock -w "$(loadlimit 60)" "$PA_MACH/project-add.lock" true || locked=1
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

# Validate a `project add` call and run _pa_step_check in a subshell. Sets PA_CHK_OUT and PA_CHK_RC.
pa_check_add() { # <target> --answers <file>
  local spec
  pa_load_check_libs
  spec=$(HERE=$SRC PATH="$PA_BIN:$PATH" pymod_run project pylib.project _validate-add "$@" 2>&1) \
    || fail "could not validate project add ($*): $spec"
  pa_check_step "$spec"
}

# Validate a `project create` call and run _pa_step_check in a subshell. Sets PA_CHK_OUT and PA_CHK_RC.
pa_check_create() { # <project create args...>
  local spec
  pa_load_check_libs
  spec=$(HERE=$SRC PATH="$PA_BIN:$PATH" pymod_run project pylib.project _validate-create "$@" 2>&1) \
    || fail "could not validate project create ($*): $spec"
  pa_check_step "$spec"
}
