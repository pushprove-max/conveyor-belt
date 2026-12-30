# SPDX-License-Identifier: Apache-2.0
# Kept beside filing-hook.sh so plugin copies that include only conveyor/foreman/ can source it without conveyor/lib/.
# lanefastmain [<dir>]: prints the main checkout path of <dir> (default: $CALLED or $PWD) when it is a fast lane
# linked worktree (protocol.allow never in its own config); returns 1 otherwise.
lanefastmain() {
  local d=${1:-${CALLED:-$PWD}} top gd gc
  top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) && top=$(cd "$top" && pwd -P) || return 1
  gd=$(git -C "$top" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 1
  gc=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ "$gd" != "$gc" ] && [ -f "$gd/config.worktree" ] \
    && [ "$(git -C "$top" config --file "$gd/config.worktree" --get protocol.allow 2>/dev/null)" = never ] || return 1
  printf '%s\n' "${gc%/.git}"
}
