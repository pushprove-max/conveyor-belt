# SPDX-License-Identifier: Apache-2.0
# Shared local-checkout helpers for local and remote-SSH host.json setups. Sourced, never run.
# Delegates directly to conveyor/pylib/local_checkout.py so bash and Python share one rule.
_HOSTLOCAL_ENGINE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

_hostlocal_file() {
  local cfg=${HOSTF:-${HOST:-${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json}}
  if [ ! -e "$cfg" ] && [ -n "${CONVEYOR_MAIN:-}" ] && [ -e "$CONVEYOR_MAIN/conveyor/host.json" ]; then
    cfg=$CONVEYOR_MAIN/conveyor/host.json
  fi
  printf '%s\n' "$cfg"
}

# host_is_remote [<host_file>]: exit 0 when the host file targets a remote SSH build host, 1 when local or missing,
# 2 (with an error on stderr) when the host file cannot be read or fails validation.
host_is_remote() {
  local cfg
  if [ $# -ge 1 ]; then cfg=$1; else cfg=$(_hostlocal_file); fi
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then return 1; fi
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
try:
    cfg = local_checkout.load_host_config(sys.argv[2])
except (OSError, TypeError, ValueError) as exc:
    print(f"{sys.argv[2]}: {exc}", file=sys.stderr)
    sys.exit(2)
sys.exit(0 if local_checkout.is_remote_host(cfg) else 1)
' "$_HOSTLOCAL_ENGINE" "$cfg"
}

# host_local_main <repo> [<worktree>]: print the verified local main checkout path for <repo>, exit 1 if missing or
# unresolved, or exit 2 (with an error on stderr) when the host file cannot be read or fails validation.
host_local_main() {
  local repo=${1:-} wt=${2:-} cfg
  [ -n "$repo" ] || return 1
  cfg=$(_hostlocal_file)
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then return 1; fi
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
try:
    cfg = local_checkout.load_host_config(sys.argv[2])
except (OSError, TypeError, ValueError) as exc:
    print(f"{sys.argv[2]}: {exc}", file=sys.stderr)
    sys.exit(2)
fallback = sys.argv[4] or None
wt = sys.argv[5] if sys.argv[6] == "1" else None
recs = local_checkout.records_from_host(cfg, checkout=fallback)
got = local_checkout.local_checkout(sys.argv[3], recs, cfg, fallback_main=fallback, worktree=wt)
if got is None:
    sys.exit(1)
print(got)
' "$_HOSTLOCAL_ENGINE" "$cfg" "$repo" "${CONVEYOR_MAIN:-}" "$wt" "$([ $# -ge 2 ] && echo 1 || echo 0)"
}
