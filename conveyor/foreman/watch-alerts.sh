#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# watch-alerts.sh [--once | --fresh]: the Foreman's alerts watcher, in pylib/foreman/watch_alerts.py (its usage).
h=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) && eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$h/lib/records.sh")" && [ -n "${PYMOD:-}" ] || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 1; }
PYTHONPATH="$h" exec python3 -S -c "$PYMOD" pylib.foreman.watch_alerts "$@"
