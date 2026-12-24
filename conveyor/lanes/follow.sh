#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# follow.sh -- sourced, never run: how a lane's session start brings the lane to the project's current main (issue
# 1908). Used by lanes/research.sh start (the research lane, which moves itself: follow there) and
# foreman.sh start (start.py fastlane: the fast lane: fastfollow, below); this file fetches main and words the start text's line.
# lanefetch <worktree> <main checkout>: fetches the main checkout's pack's defaultBranch from the pack's remote (a
#   remote the repository has, never a URL) into refs/remotes/<remote>/<branch>, 20 s at most, and sets FROM to
#   <remote>/<branch> and TO to its commit. When the pack cannot be read, the main checkout is another repository's,
#   the remote is not one of the repository's, or the fetch fails or takes too long, it prints the start text's line that says where the lane's code is and why
#   it did not move (lanestay), and returns 1.
# lanestay <worktree> <reason>: that line; lanemoved <worktree>: the line of a lane at main.
. "${BASH_SOURCE[0]%/*}/../lib/portable.sh" && p_path # timeout: GNU timeout on macOS too

lanefetch() { # <worktree> <main checkout>
  local w=$1 pack=$2/.conveyor/project.json r b e rc why
  FROM='' TO=''
  r=$("${BASH_SOURCE[0]%/*}/../lib/pack.sh" get remote "$pack" 2>/dev/null) && b=$("${BASH_SOURCE[0]%/*}/../lib/pack.sh" get defaultBranch "$pack" 2>/dev/null) \
    || { lanestay "$w" "the pack $pack could not be read"; return 1; }
  [ "$(git -C "$w" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$(git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ] \
    || { lanestay "$w" "the main checkout $2 is not of this lane's repository"; return 1; }
  git -C "$2" remote get-url "$r" >/dev/null 2>&1 || { lanestay "$w" "the pack's remote $r is no remote of this repository"; return 1; }
  # The reason goes to a file, not a pipe: a child the fetch leaves (ssh) cannot hold the start up after the limit.
  e=$(mktemp) || { lanestay "$w" "no temp file could be made"; return 1; }
  # Fetch in the main checkout so even a local remote works. Both worktrees share objects and remote branches.
  GIT_TERMINAL_PROMPT=0 timeout 20 git -C "$2" fetch -q --no-tags "$r" "+refs/heads/$b:refs/remotes/$r/$b" < /dev/null > /dev/null 2> "$e"; rc=$?
  if [ "$rc" = 124 ]; then lanestay "$w" "the fetch from $r took over 20 s"
  elif [ "$rc" != 0 ]; then why=$(sed -n '/[^[:space:]]/{p;q;}' "$e" 2>/dev/null); lanestay "$w" "${why:-git fetch from $r exited $rc}"
  fi
  rm -f "$e"; [ "$rc" = 0 ] || return 1
  TO=$(git -C "$w" rev-parse -q --verify "refs/remotes/$r/$b^{commit}") || { lanestay "$w" "$r has no branch $b"; return 1; }
  FROM=$r/$b
}

lanestay() { # <worktree> <reason>
  local why=${2%%$'\n'*}
  printf '# Your code is at %s from %s; the update from main failed: %s.\n' "$(git -C "$1" rev-parse --short HEAD 2>/dev/null)" \
    "$(git -C "$1" log -1 --format=%cs HEAD 2>/dev/null)" "${why%.}"
}

lanemoved() { printf '# Your code is main at %s.\n' "$(git -C "$1" rev-parse --short HEAD)"; } # <worktree>

# fastfollow <the fast lane's worktree>: the fast lane's move (start.py fastlane, at a session's start, not
# after a compaction, which is no new session). The lane fast-forwards to main only when it holds no work of the
# owner's: no change to a tracked file, staged or not, no new file git does not ignore, and no commit main lacks. It never rebases, merges or pushes;
# with the owner's work it stays and the line says how far behind main it is. Bug (issue 1908): nothing moved the lane,
# so its sessions started hand changes on code weeks behind main.
fastfollow() { # <the lane's worktree>
  local w=$1 own n st err LANE=$1
  # A manual start skips the Board's upgrade of the lane's old read block.
  . "${BASH_SOURCE[0]%/*}/../lib/lane.sh" && lanefastmain "$LANE" >/dev/null && (cd "$LANE" && laneseal) || {
    echo "# Could not set Git reads and block pushes in the fast lane. Check the worktree and its Git config permissions."
    return 1
  }
  lanefetch "$w" "${CONVEYOR_MAIN:-}" || return 0
  own=$(git -C "$w" rev-list --count "$TO..HEAD") && n=$(git -C "$w" rev-list --count "HEAD..$TO") \
    && st=$(git -C "$w" status --porcelain --untracked-files=normal) || { lanestay "$w" "the lane could not be compared with $FROM"; return 0; }
  if [ "$own" = 0 ] && [ -z "$st" ]; then
    [ "$n" = 0 ] || err=$(git -C "$w" merge -q --ff-only "$TO" 2>&1) || { lanestay "$w" "${err:-git merge --ff-only failed}"; return 0; }
    lanemoved "$w"
  elif [ "$n" = 0 ]; then echo "# The fast lane holds all of main ($FROM at $(git -C "$w" rev-parse --short "$TO")) and your own changes."
  else printf '# The fast lane is %s commit%s behind main and has your own changes; bring main in with `git merge %s` or `git rebase %s`.\n' "$n" "$([ "$n" = 1 ] || echo s)" "$FROM" "$FROM"
  fi
}
