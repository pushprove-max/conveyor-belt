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

# host_foreman_main <repo> <main>: print the verified local main checkout path for a Foreman record via
# pylib.foreman.common_local.local_checkout (honoring remote-checkouts.json and calling common.host_slug once when
# fork siblings are ambiguous), exit 1 if unresolved, or exit 2 (with an error on stderr) when host.json is invalid.
host_foreman_main() {
  local repo=${1:-} main=${2:-} cfg
  [ -n "$repo" ] && [ -n "$main" ] || return 1
  cfg=$(_hostlocal_file)
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then return 1; fi
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
from pylib.foreman import common, common_local
try:
    local_checkout.load_host_config(sys.argv[2])
except (OSError, TypeError, ValueError) as exc:
    print(f"{sys.argv[2]}: {exc}", file=sys.stderr)
    sys.exit(2)
common.CONVEYOR_MAIN, common.HOSTF = sys.argv[3], sys.argv[2]
got = common_local.local_checkout(sys.argv[4], sys.argv[5])
if got is None:
    sys.exit(1)
print(got)
' "$_HOSTLOCAL_ENGINE" "$cfg" "${CONVEYOR_MAIN:-}" "$repo" "$main"
}

# host_state_dir <main> [<host_file>]: print paths.sh's local state directory for <main> via
# local_checkout.state_dir_for_main (never reading remote stateDir or probing remote records[].main).
# Exits 2 (with an error on stderr) when the host file cannot be read or fails validation.
host_state_dir() {
  local main=${1:-} cfg
  [ -n "$main" ] || return 1
  if [ $# -ge 2 ]; then cfg=$2; else cfg=$(_hostlocal_file); fi
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then printf '%s/conveyor/state\n' "$main"; return 0; fi
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
try:
    cfg = local_checkout.load_host_config(sys.argv[2])
except (OSError, TypeError, ValueError) as exc:
    print(f"{sys.argv[2]}: {exc}", file=sys.stderr)
    sys.exit(2)
print(local_checkout.state_dir_for_main(sys.argv[3], cfg))
' "$_HOSTLOCAL_ENGINE" "$cfg" "$main"
}

# host_ssh_target [<host_file>]: print the validated SSH target when the host file targets a remote SSH host,
# exit 1 when local, missing, or without a valid target, or exit 2 (with an error on stderr) when unreadable/invalid.
host_ssh_target() {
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
target = local_checkout.ssh_target(cfg)
if not target:
    sys.exit(1)
print(target)
' "$_HOSTLOCAL_ENGINE" "$cfg"
}

# host_match_remote <local_url>: read "<idx>\t<remote_url>" lines on stdin and print the single unique <idx> whose
# canonical git remote matches <local_url> via local_checkout.parse_git_remote; exit 1 on 0, >1, or duplicate idx.
host_match_remote() {
  local url=${1:-}
  [ -n "$url" ] || return 1
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
want = local_checkout.parse_git_remote(sys.argv[2])
if want is None:
    sys.exit(1)
seen = set()
matches = []
for raw in sys.stdin:
    line = raw.rstrip("\r\n")
    if "\t" not in line:
        continue
    idx, rurl = line.split("\t", 1)
    if not (idx and idx.isascii() and idx.isdigit()):
        continue
    if idx in seen:
        sys.exit(1)
    seen.add(idx)
    if local_checkout.parse_git_remote(rurl) == want:
        matches.append(idx)
if len(matches) != 1:
    sys.exit(1)
print(matches[0])
' "$_HOSTLOCAL_ENGINE" "$url"
}
