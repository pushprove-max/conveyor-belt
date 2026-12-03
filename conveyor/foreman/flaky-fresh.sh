#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# flaky-fresh.sh: a pending wake's flaky push line said again as the control record holds it, in pylib/foreman/flaky_fresh.py.
h=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) && eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$h/lib/records.sh")" && [ -n "${PYMOD:-}" ] || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 1; }
PYTHONPATH="$h" exec python3 -S -c "$PYMOD" pylib.foreman.flaky_fresh "$@"
