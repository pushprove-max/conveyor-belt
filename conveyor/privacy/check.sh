#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The privacy check (plan docs/plans/conveyor-plugin-2026-11-10.md, section 8, P4).
# Usage: check.sh [--terms <file>] [--json | --vendored | --vendored-emails] [<file>...]   (no file: piped or redirected stdin, named -; exits 2 on a terminal)
#        check.sh --terms <file> --mask <key>...
# Prints one line per hit, <file>:<line>: <pattern name>, never the matched text; with --json, prints a JSON array
# of {field, line, start, end, text, kind} objects for callers that match or show hits without logging them; with
# --vendored, passes over email and private term hits (reporting counts to stderr) while still refusing home path
# and token hits; --vendored-emails passes over the email hits alone. Exit 0 with no hit, 1 with any, 2 when a file or the terms file cannot be read (a directory cannot).
# Orchestration lives in conveyor/pylib/privacy.py, retaining jq masking and GNU grep/sed binary-safe scanning verbatim.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd -P) && eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$HERE/lib/records.sh")" && [ -n "${PYMOD:-}" ] || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 2; }
PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.privacy "$@"
