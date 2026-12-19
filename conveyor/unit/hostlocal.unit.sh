# SPDX-License-Identifier: Apache-2.0
# Unit cases of conveyor/lib/hostlocal.sh, run by unit.sh (its header says how).
# unit: conveyor/lib/hostlocal.sh
# shellcheck source=conveyor/lib/hostlocal.sh
. "$SRC/lib/hostlocal.sh"

_hl_init_repo() { # <dir> <remote>
  mkdir -p "$1/.conveyor" || fail "mkdir failed: $1"
  git init -q "$1" || fail "git init failed: $1"
  git -C "$1" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init || fail "commit failed: $1"
  printf '{}\n' > "$1/.conveyor/project.json" || fail "pack write failed"
  git -C "$1" remote add origin "$2" || fail "remote add failed"
}

# Bug: host_is_remote disagrees with hostfile.sh on missing, local, matching-host, or remote host.json,
# or hides unreadable/invalid host.json behind exit 1 (local).
u_host_is_remote() {
  local me rc err
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  me=$(uname -n | cut -d. -f1 | tr -c 'A-Za-z0-9._\n-' -)
  host_is_remote "$d/missing.json"; rc=$?
  [ "$rc" = 1 ] || fail "missing host file exited $rc, want 1"
  printf '{}\n' > "$d/local.json"
  host_is_remote "$d/local.json"; rc=$?
  [ "$rc" = 1 ] || fail "host file without ssh exited $rc, want 1"
  printf '{"host":"%s","ssh":"builder"}\n' "$me" > "$d/same.json"
  host_is_remote "$d/same.json"; rc=$?
  [ "$rc" = 1 ] || fail "matching host exited $rc, want 1"
  printf '{"host":"other-build-host","ssh":"builder"}\n' > "$d/remote.json"
  host_is_remote "$d/remote.json" || fail "remote host file reported as local"

  # Unreadable/broken/invalid host files exit 2 and report the error on stderr
  printf '{' > "$d/broken.json"
  err=$(host_is_remote "$d/broken.json" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"$d/broken.json"* ]] || fail "broken JSON exited $rc err='$err'"
  printf '[]\n' > "$d/array.json"
  err=$(host_is_remote "$d/array.json" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"JSON object"* ]] || fail "non-object JSON exited $rc err='$err'"
  printf '{"records":[{"repo":"alpha","main":"/x"},"bad"]}\n' > "$d/badrec.json"
  err=$(host_is_remote "$d/badrec.json" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"records are not understood"* ]] || fail "bad records exited $rc err='$err'"
  ln -s "$d/no-such-target" "$d/dangling.json" || fail "dangling symlink failed"
  err=$(host_is_remote "$d/dangling.json" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"$d/dangling.json"* ]] || fail "dangling symlink exited $rc err='$err'"
}

# Bug: host_local_main fails to resolve local records[].main, remote-SSH matching local checkout,
# remote-SSH lane worktree git-common-dir, fails to reject a symlinked checkout, or hides broken host.json behind exit 1.
u_host_local_main() {
  local real_main wt got rc err
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  export XDG_DATA_HOME="$d/xdg-data"
  _hl_init_repo "$d/alpha" "https://github.com/acme/alpha.git"
  real_main=$(cd "$d/alpha" && pwd -P)
  git -C "$d/alpha" worktree add -q --detach "$d/alpha-wt" || fail "worktree add failed"
  wt=$(cd "$d/alpha-wt" && pwd -P)
  ln -s "$real_main" "$d/alpha-link" || fail "symlink failed"

  # Local records[].main
  printf '{"records":[{"repo":"alpha","main":"%s"}]}\n' "$real_main" > "$d/host.json"
  got=$(HOSTF="$d/host.json" host_local_main alpha) || fail "local main did not resolve"
  [ "$got" = "$real_main" ] || fail "local main got $got, want $real_main"

  # Symlink rejected
  printf '{"records":[{"repo":"alpha","main":"%s"}]}\n' "$d/alpha-link" > "$d/host.json"
  ! HOSTF="$d/host.json" host_local_main alpha || fail "symlinked main was accepted"

  # Remote-SSH matching local checkout via CONVEYOR_MAIN fallback
  printf '{"host":"other-build-host","ssh":"builder","records":[{"repo":"alpha","main":"/remote-only/alpha"}]}\n' > "$d/host.json"
  got=$(HOSTF="$d/host.json" CONVEYOR_MAIN="$real_main" host_local_main alpha) || fail "remote fallback did not resolve"
  [ "$got" = "$real_main" ] || fail "remote fallback got $got, want $real_main"

  # Remote-SSH lane worktree git-common-dir
  got=$(HOSTF="$d/host.json" host_local_main alpha "$wt") || fail "remote lane worktree did not resolve"
  [ "$got" = "$real_main" ] || fail "remote lane worktree got $got, want $real_main"

  # Symlinked explicit worktree rejected
  ln -s "$wt" "$d/wt-link" || fail "wt symlink failed"
  ! HOSTF="$d/host.json" CONVEYOR_MAIN="$real_main" host_local_main alpha "$d/wt-link" || fail "symlinked worktree was accepted"

  # Broken JSON and invalid records exit 2 and report stderr instead of hiding behind exit 1
  printf '{' > "$d/broken.json"
  err=$(HOSTF="$d/broken.json" host_local_main alpha 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"$d/broken.json"* ]] || fail "broken JSON exited $rc err='$err'"
  printf '{"records":[{"repo":"alpha","main":"%s"},"bad"]}\n' "$real_main" > "$d/badrec.json"
  err=$(HOSTF="$d/badrec.json" host_local_main alpha 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $err == *"records are not understood"* ]] || fail "bad records exited $rc err='$err'"
}
