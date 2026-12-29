#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The plugin's MessageDisplay hook for termaid (hooks/hooks.json): runs the vendored termaid launcher with
# --claude-hook through shim.sh, using the first python3 or python 3.9+ on PATH. Exits 0 with no output when no
# Python 3.9+ is found.
set -uo pipefail
here=.; [[ ${BASH_SOURCE[0]} != */* ]] || here=${BASH_SOURCE[0]%/*}
script=$here/../conveyor/vendor/termaid/scripts/termaid.py
for py in python3 python; do
  command -v "$py" >/dev/null 2>&1 || continue
  # Keep the interpreter for the whole batch, including continuations of an earlier fence.
  # Only the version probe may request another interpreter. Never replay a failed render.
  "$py" -B -c '
import sys
if sys.version_info < (3, 9):
    sys.exit(1)
del sys.argv[0]
if sys.path[0] == "":
    del sys.path[0]
try:
    import runpy
    runpy.run_path(sys.argv[0], run_name="__main__")
except SystemExit as e:
    sys.exit(2 if e.code == 1 else e.code)
except Exception:
    import traceback
    traceback.print_exc()
    sys.exit(2)
' "$script" --claude-hook
  rc=$?
  [ "$rc" = 1 ] || exit "$rc"
done
exit 0
