#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE="laneplain lanereports lanelink laneremote" \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/research.sh"

# A successful create can hide a skipped check or a check in the wrong checkout or CLI.
lane_matrix() {
  local shape=$1 pin=4234567890123456789012345678901234567890 host cli lane work out
  local -A models=([claude]=m [codex]=gpt-6.2-sol [opencode]=opencode:p/model [antigravity]=gem-1)
  setup '[]'
  local -x XDG_DATA_HOME=$STUB/data TMPDIR=$STUB
  researchver "$XDG_DATA_HOME/conveyor/versions/$pin"
  researchexec_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin}'
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "${host%/*}"
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$host"
  case $shape in
    reports)
      mkdir "$R/reports" && echo original > "$R/reports/project.md" &&
        git -C "$R" add reports/project.md && git -C "$R" commit -qm reports -- reports/project.md ||
        fail "could not track the project report" ;;
    link)
      git -C "$R" worktree add -q --detach "$R-study" HEAD && ln -s "$R-study" "$R-research" &&
        git -C "$R" worktree add -q -b fast-lane "$R-edit" HEAD && ln -s "$R-edit" "$R-fast-lane" ||
        fail "could not link the lane worktrees" ;;
    remote)
      git -C "$R" remote set-url origin git@github.com:org/alpha.git || fail "set local origin"
      jq -cn '{host:"buildbox",ssh:"buildbox",main:"/srv/alpha",records:[{repo:"alpha",main:"/srv/alpha"}]}' > "$host"
      # stub: the build machine reports the HTTPS form of this checkout's SSH origin.
      printf '#!/bin/sh\nprintf "0\\thttps://github.com/org/alpha.git\\n"\n' > "$STUB/ssh"
      chmod +x "$STUB/ssh" ;;
  esac

  # Observe the last guarded command in each worktree and delegate to the real interpreter.
  local -x MATRIX_PYTHON
  MATRIX_PYTHON=$(type -P python3) || fail "find python3"
  cat > "$STUB/python3" <<'EOF'
#!/usr/bin/env bash
case $2 in
  */research-check.py) [ "$3" != broker ] || echo "research $4 $(pwd -P)" >> "$STUB/checks" ;;
  */fast-check.py) [ "$4" != 'git push' ] || echo "fast $3 $(pwd -P)" >> "$STUB/checks" ;;
esac
exec "$MATRIX_PYTHON" "$@"
EOF
  chmod +x "$STUB/python3"
  local -x PATH=$STUB:$STUB/sandbox:$PATH
  for cli in claude codex opencode antigravity; do
    tune --arg cli "$cli" --arg model "${models[$cli]}" '.lanes.research = {cli:$cli,model:$model,effort:"high"}'
    for lane in research fast; do
      : > "$STUB/checks"
      if [ "$lane" = research ]; then
        work=$R-research
        out=$(loop lane research create 2>&1) || fail "$shape research $cli: $out"
      else
        work=$R-fast-lane
        out=$(loop lane fast create --cli "$cli" 2>&1) || fail "$shape fast $cli: $out"
      fi
      [ "$(cat "$STUB/checks")" = "$lane $cli $(cd "$work" && pwd -P)" ] ||
        fail "$shape $lane $cli missed its worktree check: $(cat "$STUB/checks") $out"
      git -C "$work" diff --quiet HEAD || fail "$shape $lane $cli changed tracked files"
      ! compgen -G "$STUB/exec-*.json" || fail "$shape $lane $cli started a model session"
    done
  done
}

t_laneplain() {
  lane_matrix plain
}
t_lanereports() {
  lane_matrix reports
}
t_lanelink() {
  lane_matrix link
}
t_laneremote() {
  lane_matrix remote
}
