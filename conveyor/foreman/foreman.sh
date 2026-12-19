#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# foreman.sh setup | launch | login | claim | ask | note | off | start | rules | state | words | live | filing | filed | procedures ["<section>"] | plan-drop <plan file>: Foreman mode, in pylib/foreman/main.py.
h=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) && eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$h/lib/records.sh")" && [ -n "${PYMOD:-}" ] || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 1; }
PYTHONPATH="$h" exec python3 -S -c "$PYMOD" pylib.foreman.main "$@"
