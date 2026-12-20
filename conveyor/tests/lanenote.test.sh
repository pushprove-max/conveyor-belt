#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: remote SSH host.json record matching in conveyor/lib/lanenote.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug caught (#3780): lanenote.sh only compared local $main against records[].main (remote build-host paths), so on
# two-machine SSH host.json setups it always exited 3 without writing lanes.{fast,research}.worktree.
t_lanenoteremote() {
  local host sb sshlog out short
  setup '[]'
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  git -C "$R" remote add origin 'git@github.com:org/app.git' 2>/dev/null \
    || git -C "$R" remote set-url origin 'git@github.com:org/app.git'
  sb=$T/$CASE/sshbin; mkdir -p "$sb"
  sshlog=$T/$CASE/ssh.log

  # stub: simulate remote SSH host returning per-record remote URLs without touching any real remote host.
  cat > "$sb/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SSH_TEST_LOG"
mode=${SSH_TEST_MODE:-ok}
case $mode in
  fail) exit 255 ;;
  collide) printf '0\thttps://github.com/evil/app.git\n1\thttps://gitlab.example.com/org/app.git\n' ;;
  dup) printf '0\thttps://github.com/org/app.git\n1\tssh://git@github.com:22/Org/App.git\n' ;;
  ok) printf '0\thttps://github.com/evil/app.git\n1\thttps://github.com:443/Org/App.git\n' ;;
esac
EOF
  chmod +x "$sb/ssh"

  # 1. Remote SSH record matched by canonical remote identity writes fast and research lanes without touching sibling.
  jq -cn '{host:"buildbox",ssh:"buildbox",main:"/srv/app",records:[{repo:"evil-app",main:"/srv/evil"},{repo:"app",main:"/srv/app"}]}' > "$host"
  out=$(PATH=$sb:$PATH SSH_TEST_LOG=$sshlog SSH_TEST_MODE=ok bash -c '. "$1/lib/lanenote.sh" && lanenote "$2" fast "$3" "$3-fast-lane" && lanenote "$2" research "$3" "$3-research"' _ "$SRC" "$host" "$R" 2>&1) \
    || fail "lanenote failed on remote host.json: $out"
  jq -e --arg f "$R-fast-lane" --arg r "$R-research" \
    '.records[1].lanes.fast.worktree == $f and .records[1].lanes.research.worktree == $r and (.records[0].lanes // null) == null' "$host" >/dev/null \
    || fail "lanenote did not write lanes to matched remote record: $(cat "$host")"

  # 2. Basename-only collisions (different org or host) must not match.
  jq -cn '{host:"buildbox",ssh:"buildbox",main:"/srv/app",records:[{repo:"evil-app",main:"/srv/evil"},{repo:"app",main:"/srv/app"}]}' > "$host"
  out=$(PATH=$sb:$PATH SSH_TEST_LOG=$sshlog SSH_TEST_MODE=collide bash -c '. "$1/lib/lanenote.sh" && lanenote "$2" fast "$3" "$3-fast-lane"' _ "$SRC" "$host" "$R" 2>&1) \
    || fail "lanenote returned non-zero on colliding remotes: $out"
  [[ $out == *"has no record of this checkout"* ]] || fail "expected missing-record warning on collision, got: $out"
  jq -e 'all(.records[]; (.lanes // null) == null)' "$host" >/dev/null || fail "wrote lane on colliding remote: $(cat "$host")"

  # 3. Unreachable SSH must not fall back to basename matching.
  out=$(PATH=$sb:$PATH SSH_TEST_LOG=$sshlog SSH_TEST_MODE=fail bash -c '. "$1/lib/lanenote.sh" && lanenote "$2" research "$3" "$3-research"' _ "$SRC" "$host" "$R" 2>&1) \
    || fail "lanenote returned non-zero on SSH failure: $out"
  [[ $out == *"has no record of this checkout"* ]] || fail "expected missing-record warning on SSH failure, got: $out"
  jq -e 'all(.records[]; (.lanes // null) == null)' "$host" >/dev/null || fail "wrote lane when SSH failed: $(cat "$host")"

  # 4. Ambiguous duplicate remote identity across two records must not pick arbitrarily.
  out=$(PATH=$sb:$PATH SSH_TEST_LOG=$sshlog SSH_TEST_MODE=dup bash -c '. "$1/lib/lanenote.sh" && lanenote "$2" fast "$3" "$3-fast-lane"' _ "$SRC" "$host" "$R" 2>&1) \
    || fail "lanenote returned non-zero on duplicate remotes: $out"
  [[ $out == *"has no record of this checkout"* ]] || fail "expected missing-record warning on duplicate remotes, got: $out"
  jq -e 'all(.records[]; (.lanes // null) == null)' "$host" >/dev/null || fail "wrote lane on duplicate remotes: $(cat "$host")"

  # 5. host.json whose host matches this machine's short name is local and must not invoke SSH.
  short=$(uname -n | cut -d. -f1 | tr -c 'A-Za-z0-9._\n-' -)
  : > "$sshlog"
  jq -cn --arg h "$short" '{host:$h,ssh:"buildbox",main:"/srv/app",records:[{repo:"app",main:"/srv/app"}]}' > "$host"
  out=$(PATH=$sb:$PATH SSH_TEST_LOG=$sshlog SSH_TEST_MODE=ok bash -c '. "$1/lib/lanenote.sh" && lanenote "$2" fast "$3" "$3-fast-lane"' _ "$SRC" "$host" "$R" 2>&1) \
    || fail "lanenote returned non-zero on local host matching uname: $out"
  [[ $out == *"has no record of this checkout"* ]] || fail "expected missing-record warning on local host, got: $out"
  [ ! -s "$sshlog" ] || fail "lanenote invoked ssh for local host.json: $(cat "$sshlog")"
  return 0
}
