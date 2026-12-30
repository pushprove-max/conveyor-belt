# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh login <claude|codex|opencode|agy|gh> [--account <name>]`: start a CLI's native interactive sign-in with
# inherited stdio.
# `conveyor.sh login start|status|code|cancel|pty`: host-side sign-in broker and OpenCode PTY helper.
# Sourced by conveyor.sh before lib/paths.sh, handoff checks, and lib/records.sh so it works outside
# any Git checkout without creating a state folder.

case ${2:-} in
  start|status|code|cancel|_worker)
    # shellcheck source=../lib/pymod.sh
    . "$HERE/lib/pymod.sh"
    shift
    pymod_run login pylib.login_worker "$@"
    exit $? ;;
  pty)
    # shellcheck source=../lib/pymod.sh
    . "$HERE/lib/pymod.sh"
    shift 2
    pymod_run login pylib.login_pty "$@"
    exit $? ;;
esac

login_usage() {
  echo "usage: conveyor.sh login <claude|codex|opencode|agy|gh> [--account <name>]" >&2
  echo "       conveyor.sh login start <claude|codex|opencode|antigravity> [--intent add|reauth] [--account <name>] [--json]" >&2
  echo "       conveyor.sh login status [--job <id>] [--json]" >&2
  echo "       conveyor.sh login code --job <id> [--json]" >&2
  echo "       conveyor.sh login cancel [--job <id>] [--json]" >&2
  echo "       conveyor.sh login pty --job <id> [--cols <n>] [--rows <n>]" >&2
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

if [ -n "$login_acct" ] && [ "$login_cli" != claude ] && [ "$login_cli" != codex ]; then
  echo "conveyor: --account is only supported with claude and codex" >&2
  exit 2
fi

login_codex_prepare() { # <host.json path> <account name>
  local host=$1 name=$2 state=absent
  if ! p_absent "$host"; then
    if [ ! -f "$host" ] || [ ! -r "$host" ]; then state=unreadable; else state=ok; fi
  fi
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required to manage Codex --account in $host" >&2; return 1; }
  PYTHONPATH="$HERE" python3 -S - "$host" "$name" "$state" <<'PY'
import sys
if sys.path[:1] == [""]:
    del sys.path[0]
import os

from pylib.control import routes
from pylib.control.jq import Fails

host, name, state = sys.argv[1], sys.argv[2], sys.argv[3]
if not routes.NAME.fullmatch(name):
    print(f"conveyor: invalid account name '{name}'", file=sys.stderr)
    sys.exit(2)
if name.lower() in routes.CODEX_RESERVED:
    print(f"conveyor: '{name}' is a reserved Codex account name", file=sys.stderr)
    sys.exit(2)
if state == "unreadable":
    print(f"conveyor: host file {host} is not a readable file", file=sys.stderr)
    sys.exit(1)
home = os.environ.get("HOME", "")
data = os.environ.get("XDG_DATA_HOME") or (os.path.join(home, ".local/share") if home else "")
data_dir = os.path.join(data, "conveyor") if data else ""
st = os.environ.get("ST", "")
protected = routes.codex_protected(host, data_dir, st)
entries = []
if state == "ok":
    try:
        doc = routes.readjson(host)
        entries = routes.codex_validate(doc, home, protected)
    except Fails as exc:
        print(f"conveyor: {exc}", file=sys.stderr)
        sys.exit(1)
existing = None
for n, p in entries:
    if n.lower() == name.lower():
        if n != name:
            print(f"conveyor: Codex account '{name}' duplicates existing '{n}' (case-insensitive) in {host}", file=sys.stderr)
            sys.exit(1)
        existing = p
        break
if existing is not None:
    target = existing
    registered = "1"
else:
    if not home:
        print(f"conveyor: HOME is not set; cannot determine default home for Codex account '{name}'", file=sys.stderr)
        sys.exit(1)
    target = os.path.join(home, f".codex-{name}")
    registered = "0"
try:
    routes.codex_check_path(target, protected)
except Fails as exc:
    print(f"conveyor: {exc}", file=sys.stderr)
    sys.exit(1)
if os.path.exists(target):
    if not os.path.isdir(target):
        print(f"conveyor: Codex account '{name}' home {target} is not a directory", file=sys.stderr)
        sys.exit(1)
    st_info = os.stat(target)
    if st_info.st_uid != os.getuid():
        print(f"conveyor: Codex account '{name}' home {target} is not owned by you", file=sys.stderr)
        sys.exit(1)
    for entry in os.listdir(target):
        if entry not in ("auth.json", "auth.json.lock"):
            print(f"conveyor: Codex account '{name}' home {target} contains non-credential entry '{entry}'", file=sys.stderr)
            sys.exit(1)
print(f"{registered}\t{target}")
PY
}

login_codex_register() { # <host.json path> <account name> <target dir>
  PYTHONPATH="$HERE" python3 -S - "$1" "$2" "$3" <<'PY'
import sys
if sys.path[:1] == [""]:
    del sys.path[0]

from pylib.login_accounts import register_codex_account
from pylib.login_common import LoginError

try:
    register_codex_account(sys.argv[1], sys.argv[2], sys.argv[3])
except LoginError as exc:
    print(f"conveyor: {exc.message}", file=sys.stderr)
    sys.exit(exc.exit_code)
PY
}

if [ -n "$login_acct" ]; then
  if [ -z "${XDG_CONFIG_HOME:-}" ] && [ -z "${HOME:-}" ]; then
    echo "conveyor: XDG_CONFIG_HOME and HOME are unset; cannot locate host.json" >&2
    exit 1
  fi
  login_host=${XDG_CONFIG_HOME:-${HOME:-}/.config}/conveyor/host.json
fi

if [ -n "$login_acct" ] && [ "$login_cli" = codex ]; then
  login_info=$(login_codex_prepare "$login_host" "$login_acct") || exit $?
  IFS=$'\t' read -r login_reg login_dir <<<"$login_info"
  login_bin=$(type -P codex) || { echo "conveyor: codex is not installed or not on PATH" >&2; exit 1; }
  login_stage=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-codex-login.XXXXXX") || { echo "conveyor: cannot create staging directory" >&2; exit 1; }
  trap 'rm -rf -- "$login_stage"' EXIT INT TERM
  chmod 700 "$login_stage" || exit 1
  CODEX_HOME="$login_stage" "$login_bin" -c cli_auth_credentials_store=file login --device-auth
  login_rc=$?
  [ "$login_rc" = 0 ] || exit "$login_rc"
  if [ ! -f "$login_stage/auth.json" ] || [ -L "$login_stage/auth.json" ] || [ ! -s "$login_stage/auth.json" ]; then
    echo "conveyor: codex login exited 0 but did not write a valid auth.json; nothing registered" >&2
    exit 1
  fi
  python3 -S - "$login_stage/auth.json" <<'PY' || { echo "conveyor: staged auth.json is not a non-empty JSON object; nothing registered" >&2; exit 1; }
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    d = json.load(f)
sys.exit(0 if isinstance(d, dict) and len(d) > 0 else 1)
PY
  while [[ $login_dir != / && $login_dir == */ ]]; do login_dir=${login_dir%/}; done
  [ ! -L "$login_dir" ] || { echo "conveyor: refusing symlinked Codex account directory $login_dir" >&2; exit 1; }
  mkdir -p -m 700 "$login_dir" && chmod 700 "$login_dir" || exit 1
  login_tmp=$(mktemp "$login_dir/.auth.json.XXXXXX") || exit 1
  if chmod 600 "$login_tmp" && cat "$login_stage/auth.json" > "$login_tmp" && mv -f -- "$login_tmp" "$login_dir/auth.json"; then
    :
  else
    rm -f -- "$login_tmp"
    echo "conveyor: failed to promote auth.json into $login_dir" >&2
    exit 1
  fi
  if [ "$login_reg" != 1 ]; then
    login_codex_register "$login_host" "$login_acct" "$login_dir" || exit 1
  fi
  exit 0
fi

if [ -n "$login_acct" ]; then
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
