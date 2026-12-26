# SPDX-License-Identifier: Apache-2.0
# Shared helper to run a Conveyor pylib module safely before lib/records.sh is loaded.
# Strips '' (cwd) before importing anything else, as PYMOD (lib/records.sh) does,
# so modules planted in the caller's folder never shadow stdlib or pylib.

pymod_run() { # <label> <module> [args...]
  local label=$1 mod=$2
  shift 2
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required for $label" >&2; exit 1; }
  PYTHONPATH="$HERE" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
import runpy; runpy.run_module(sys.argv.pop(1), run_name="__main__", alter_sys=True)' "$mod" "$@"
}

# Use the same branch for a folder check and the pack setup writes.
_origin_default_branch() {
  local b
  b=$(git -C "$1" symbolic-ref --short -q refs/remotes/origin/HEAD) && b=${b#origin/} \
    || b=$(GIT_TERMINAL_PROMPT=0 timeout 60 git -C "$1" ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" && $3 == "HEAD" {sub("^refs/heads/", "", $2); print $2}')
  [ -n "$b" ] || { echo "conveyor: origin's default branch could not be read; add the remote origin (git remote add origin <url>), then run setup again" >&2; return 1; }
  printf '%s\n' "$b"
}

_check_default_branch() {
  local on
  on=$(git -C "$1" symbolic-ref -q --short HEAD)
  [ "$on" = "$2" ] || { echo "conveyor: $1 has ${on:-a detached HEAD} checked out, not the default branch $2: the pack is not committed" >&2; return 1; }
}

# True when git remote `origin` in <dir> (default $MAIN) points to a directory on this machine (path or file:// URL).
_origin_is_local_dir() { # [<dir>]
  local dir=${1:-$MAIN} url=''
  url=$(git -C "$dir" remote get-url -- origin 2>/dev/null) || return 1
  [ -n "$url" ] || return 1
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
sys.exit(0 if local_checkout.is_local_dir_remote(sys.argv[2], sys.argv[3]) else 1)
' "$HERE" "$url" "$dir"
}
