#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-exceptions.sh < <body>: the filing hook's Exceptions check, in pylib/foreman/filing_exceptions.py (its usage).
h=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) && eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$h/lib/records.sh")" && [ -n "${PYMOD:-}" ] || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 1; }
PYTHONPATH="$h" exec python3 -S -c "$PYMOD" pylib.foreman.filing_exceptions "$@"
