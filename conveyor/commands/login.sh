# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh login <claude|codex|opencode|agy|gh> [--account <name>]`: start a CLI's native interactive sign-in with
# inherited stdio. Sourced by conveyor.sh before lib/paths.sh, handoff checks, and lib/records.sh so it works outside
# any Git checkout without creating a state folder.

login_usage() {
  echo "usage: conveyor.sh login <claude|codex|opencode|agy|gh> [--account <name>]" >&2
}

login_acctdir() { # <host.json path> <account name>
  local host=$1 name=$2 state=ok
  if p_absent "$host"; then
    state=absent
  elif [ ! -f "$host" ] || [ ! -r "$host" ]; then
    state=unreadable
  fi
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required to resolve --account from $host" >&2; return 1; }
  PYTHONPATH="$HERE" python3 -S - "$host" "$name" "$state" <<'PY'
import sys

# Strip '' (cwd) before importing anything else, as PYMOD (lib/records.sh) does,
# so modules planted in the caller's folder never shadow stdlib or pylib.
if sys.path[:1] == [""]:
    del sys.path[0]
import os

from pylib.control import routes
from pylib.control.jq import Fails

host, name, state = sys.argv[1], sys.argv[2], sys.argv[3]
if not routes.NAME.fullmatch(name):
    print(f"conveyor: invalid account name '{name}'", file=sys.stderr)
    sys.exit(2)
if state == "absent":
    print(f"conveyor: host file {host} not found; run conveyor setup or omit --account", file=sys.stderr)
    sys.exit(1)
if state == "unreadable":
    print(f"conveyor: host file {host} is not a readable file", file=sys.stderr)
    sys.exit(1)
try:
    doc = routes.readjson(host)
except Fails as exc:
    print(f"conveyor: {exc}", file=sys.stderr)
    sys.exit(1)
if not isinstance(doc, dict) or (doc.get("accounts") is not None and not isinstance(doc.get("accounts"), (list, dict))):
    print(f"conveyor: host file {host} must be a JSON object with accounts as a list or object", file=sys.stderr)
    sys.exit(1)
home = os.environ.get("HOME", "")
path = routes.folder(host, name, home)
if path is None:
    print(f"conveyor: account '{name}' is not listed with a configDir in {host}", file=sys.stderr)
    sys.exit(1)
if not home and routes.folder(host, name, "/") != path:
    print(f"conveyor: HOME is not set; cannot expand configDir for account '{name}' in {host}", file=sys.stderr)
    sys.exit(1)
print(path)
PY
}

shift
login_cli=${1:-}
case $login_cli in
  claude|codex|opencode|agy|gh) shift ;;
  *) login_usage; exit 2 ;;
esac

login_acct=''
while [ $# -gt 0 ]; do
  case $1 in
    --account)
      [ $# -ge 2 ] || { echo "conveyor: --account needs a name" >&2; login_usage; exit 2; }
      [ -n "$2" ] || { echo "conveyor: --account needs a non-empty name" >&2; login_usage; exit 2; }
      [ -z "$login_acct" ] || { echo "conveyor: --account may be given only once" >&2; login_usage; exit 2; }
      login_acct=$2
      shift 2 ;;
    *) login_usage; exit 2 ;;
  esac
done

if [ -n "$login_acct" ] && [ "$login_cli" != claude ]; then
  echo "conveyor: --account is only supported with claude" >&2
  exit 2
fi

if [ -n "$login_acct" ]; then
  if [ -z "${XDG_CONFIG_HOME:-}" ] && [ -z "${HOME:-}" ]; then
    echo "conveyor: XDG_CONFIG_HOME and HOME are unset; cannot locate host.json" >&2
    exit 1
  fi
  login_host=${XDG_CONFIG_HOME:-${HOME:-}/.config}/conveyor/host.json
  login_dir=$(login_acctdir "$login_host" "$login_acct") || exit $?
  if [ -e "$login_dir" ] && [ ! -d "$login_dir" ]; then
    echo "conveyor: account '$login_acct' configDir $login_dir is not a directory" >&2
    exit 1
  fi
  if [ "$(p_realpath "$login_dir" 2>/dev/null || printf '%s' "${login_dir%/}")" = "$(p_realpath "$HOME/.claude" 2>/dev/null || printf '%s' "$HOME/.claude")" ]; then
    unset CLAUDE_CONFIG_DIR
  else
    export CLAUDE_CONFIG_DIR="$login_dir"
  fi
fi

login_bin=$(type -P "$login_cli") || { echo "conveyor: $login_cli is not installed or not on PATH" >&2; exit 1; }
case $login_cli in
  claude|gh) exec "$login_bin" auth login ;;
  codex) exec "$login_bin" login ;;
  opencode) exec "$login_bin" --standalone auth login ;;
  agy) exec "$login_bin" ;;
esac
