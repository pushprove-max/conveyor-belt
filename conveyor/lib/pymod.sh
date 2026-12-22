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
