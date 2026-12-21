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
  "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' </dev/null >/dev/null 2>&1 || continue
  exec "$py" -B "$script" --claude-hook
done
exit 0
