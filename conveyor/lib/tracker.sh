# SPDX-License-Identifier: Apache-2.0
# Bash bridge to the active project's Python Tracker/Forge driver (`pylib.tracker`), invoked through
# `python3 -S -c "$PYMOD" pylib.tracker` so modules planted in the caller's cwd never shadow stdlib or pylib.
# Reuses PYMOD from lib/records.sh when already loaded, otherwise reads that exact definition from lib/records.sh.

_tracker_root() {
  if [ -n "${CODE:-}" ]; then
    printf '%s\n' "$CODE"
  elif [ -n "${HERE:-}" ]; then
    printf '%s\n' "$HERE"
  else
    (cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)
  fi
}

_tracker_py() {
  local root PYMOD=${PYMOD:-}
  root=$(_tracker_root) || return 1
  if [ -z "$PYMOD" ]; then
    eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$root/lib/records.sh")" && [ -n "$PYMOD" ] \
      || { echo "conveyor: tracker: no PYMOD in lib/records.sh" >&2; return 1; }
  fi
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required for tracker" >&2; return 1; }
  PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker "$@"
}

# Call an allowlisted normalized operation on the active tracker (or `forge.<op>` on the active forge).
# Optional second argument is a JSON object string (or `-` to read it from stdin).
tracker_call() { # <op> [<json-args> | -]
  [ $# -ge 1 ] && [ -n "$1" ] || { echo "usage: tracker_call <op> [<json-args> | -]" >&2; return 2; }
  _tracker_py call "$@"
}

# Print the active tracker's capability descriptor as JSON.
tracker_caps() {
  _tracker_py caps "$@"
}

# Check whether credentials are available for the active tracker (prints JSON, exits 0 when ok else 1).
tracker_auth_ok() {
  _tracker_py auth-ok "$@"
}

# Verify the active tracker endpoint is reachable (prints JSON, exits 0 when ok else 1).
tracker_reach() {
  _tracker_py reach "$@"
}

# List normalized open issues for the active tracker as JSON.
# Optional arguments: `[--fields <csv>] [--label <name>]...` (a bare first non-flag argument is accepted as fields).
tracker_openissues() { # [<fields>] [--label <name>]...
  local args=()
  if [ $# -gt 0 ] && [[ $1 != -* ]]; then
    args+=(--fields "$1")
    shift
  fi
  while [ $# -gt 0 ]; do
    case $1 in
      --label)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--label "$2"); shift 2 ;;
      --fields)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--fields "$2"); shift 2 ;;
      -l)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--label "$2"); shift 2 ;;
      *)
        echo "conveyor: tracker_openissues: unknown option $1" >&2; return 2 ;;
    esac
  done
  _tracker_py openissues "${args[@]}"
}
