# SPDX-License-Identifier: Apache-2.0
# Fixtures of the research-file cases (researchfile.test.sh, researchplan.test.sh): rf_setup and rf_ssh_setup.
# shellcheck disable=SC2034 # the RF_ names are read by the case file that sources this file

# Shared fixture for research-file --serve and direct CLI tests: detached worktree, alpha origin remote, host.json,
# stubbed gh recording calls under $STUB/rf-gh.log, and optional foreign URL map in $STUB/rf-foreign.
rf_setup() {
  local bin issues
  # Both release cases need open issues when control checks the local release.
  issues=$(jq -cn '[range(5;8) | {number:., title:"Task", body:"Details", labels:[{name:"bug"}]}]') || fail "seed open issues"
  setup "$issues"
  bin=$STUB/rf-bin
  RF_W=$R-research
  RF_LD=$ST/lanes/research
  RF_FILER=$ST/lanes/research-filer
  RF_RL=$ST/foreman/rulings.jsonl
  RF_GHLOG=$STUB/rf-gh.log
  RF_FOREIGN=$STUB/rf-foreign
  RF_MISSING=$STUB/rf-missing
  RF_ASKLOG=$STUB/rf-ask.log
  RF_EDIT_FOREIGN=$STUB/rf-edit-foreign
  RF_GRAPHQL_FAIL=$STUB/rf-graphql-fail
  export RF_GHLOG RF_FOREIGN RF_MISSING RF_ASKLOG RF_EDIT_FOREIGN RF_GRAPHQL_FAIL
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  git -C "$R" worktree add -q --detach "$RF_W" HEAD || fail "worktree add failed"
  mkdir -p "$RF_W/reports" "$RF_LD" "$RF_FILER" "$XDG_CONFIG_HOME/conveyor" "$bin"
  echo '*' > "$RF_W/reports/.gitignore"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # stub: gh serves issue view/edit/list deterministically without touching GitHub and records every invocation.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RF_GHLOG"
case "${1:-}:${2:-}" in
  issue:view)
    n=${3:-}
    if [ -f "$RF_MISSING" ] && grep -qxF "$n" "$RF_MISSING"; then
      echo "GraphQL: Could not resolve to an Issue with the number of $n." >&2
      exit 1
    fi
    if [ -f "$RF_FOREIGN" ] && grep -qxF "$n" "$RF_FOREIGN"; then
      jq -cn --argjson n "$n" '{number:$n, url:"https://github.com/other/beta/issues/\($n)"}'
      exit 0
    fi
    jq -cn --argjson n "$n" '{number:$n, url:"https://github.com/example/alpha/issues/\($n)",
      title:"Task", state:"OPEN", labels:[{name:"bug"}], body:"Details", comments:[{body:"One"},{body:"Two"}]}'
    ;;
  issue:edit)
    n=${3:-}
    if [ -f "$RF_EDIT_FOREIGN" ] && grep -qxF "$n" "$RF_EDIT_FOREIGN"; then
      echo "https://github.com/other/beta/issues/$n"
      exit 0
    fi
    echo "https://github.com/example/alpha/issues/$n"
    ;;
  issue:list)
    exec "$STUB/gh" "$@"
    ;;
  api:graphql)
    if [ -f "$RF_GRAPHQL_FAIL" ]; then
      echo "HTTP 403: API rate limit exceeded" >&2
      exit 1
    fi
    exec "$STUB/gh" "$@"
    ;;
  *)
    echo "unexpected gh call: $*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$bin/gh"
  RF_PATH=$bin:$PATH
}

# Shared ssh stub setup for remote research-file cases; records invocations under $RF_SSHLOG. With RF_SSH_RUN set to a
# config folder and RF_SSH_FAR to the record's main, the stub runs each command with it. Meanwhile the host's checkout,
# kept at $RF_SSH_FAR.host, is at $RF_SSH_FAR, and the lane's worktree and any folder it has there are away, as on another
# machine.
rf_ssh_setup() {
  local sshbin
  rf_setup
  sshbin=$STUB/rf-ssh-bin
  RF_SSHLOG=$STUB/rf-ssh.log
  RF_SSH_URL=$STUB/rf-ssh-url
  RF_SSH_RC=$STUB/rf-ssh-rc
  RF_SSH_OUT=$STUB/rf-ssh-out
  RF_HOSTF=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$sshbin"
  export RF_SSHLOG RF_SSH_URL RF_SSH_RC RF_SSH_OUT RF_W
  # stub: ssh simulates the remote host_slug and the remote command without network access.
  cat > "$sshbin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RF_SSHLOG"
cmd=${@: -1}
if [ -n "${RF_SSH_RUN:-}" ]; then
  cd / && mv "$RF_W" "$RF_W.away" || exit 1
  [ ! -e "$RF_SSH_FAR" ] || mv "$RF_SSH_FAR" "$RF_SSH_FAR.lane" || exit 1
  mv "$RF_SSH_FAR.host" "$RF_SSH_FAR" || exit 1
  XDG_CONFIG_HOME=$RF_SSH_RUN bash -c "$cmd"; rc=$?
  mv "$RF_SSH_FAR" "$RF_SSH_FAR.host" && mv "$RF_W.away" "$RF_W" || exit 1
  [ ! -e "$RF_SSH_FAR.lane" ] || mv "$RF_SSH_FAR.lane" "$RF_SSH_FAR" || exit 1
  exit "$rc"
fi
if [[ $cmd == *'git remote get-url'* ]]; then
  [ -f "$RF_SSH_URL" ] && cat "$RF_SSH_URL" || echo "https://github.com/example/alpha.git"
  exit 0
fi
if [ -f "$RF_SSH_OUT" ]; then cat "$RF_SSH_OUT"; fi
rc=$([ -f "$RF_SSH_RC" ] && cat "$RF_SSH_RC" || echo 0)
exit "$rc"
EOF
  chmod +x "$sshbin/ssh"
  RF_SSH_PATH=$sshbin:$RF_PATH
  jq '.held = [5, 6, 7]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"
}
