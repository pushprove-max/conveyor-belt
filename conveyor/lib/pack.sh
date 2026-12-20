#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The project pack reader (plan docs/plans/conveyor-plugin-2026-11-10.md, sections 5 and 6).
# Usage: pack.sh check [<pack>] | get <field> [<pack>]
#   check: exit 0 when the pack matches conveyor/schema/pack.schema.json, and the test links beside it
#          hold no bad key; otherwise each mismatch on stderr, exit 1.
#   get:   checks the pack, then prints one field (dotted path, such as labels.built or tunables.poll): a string as it
#          is, anything else as compact JSON; a field left out prints the schema's default, or nothing when it has none.
#          A field the schema does not name is an error (exit 2).
# <pack> defaults to .conveyor/project.json at the top of the git checkout holding the current directory.
# Orchestration lives in conveyor/pylib/pack.py; the jq programs live in conveyor/jq/{packcheck,packget,linkbad}.jq
# so jq regex semantics (\A/\z) are preserved verbatim.
# Sourced (by lib/packread.sh), it only defines SCHEMA, PACKGONE, GET, LINKBAD and packcheck, for a check of the pack's
# text as read.
set -uo pipefail
# This file's folder by bash's own text handling, not a dirname program (a path with no slash is in the current folder).
PACKLIB=.; [[ ${BASH_SOURCE[0]} != */* ]] || PACKLIB=${BASH_SOURCE[0]%/*}
SCHEMA=$(cd "$PACKLIB/../schema" && pwd -P)/pack.schema.json
PACKJQ=$(cd "$PACKLIB/../jq" && pwd -P)
# The top-level fields a pack may still hold that no Conveyor reads now, as a JSON list: the check takes each with any
# value and ignores it, and doctor names each one a pack holds as no longer used (doctor(), lib/setup.sh). The
# Board's check (packgone(), pylib/pack.py) reads this line: keep it set once, to a list in single quotes.
# shellcheck disable=SC2034 # read from this file by packgone() in pylib/pack.py
PACKGONE='["landBatch"]'
# shellcheck disable=SC2034 # GET and LINKBAD are read when this file is sourced (packread.sh, prompts.sh, testlist.sh, testmap.sh)
GET=$(<"$PACKJQ/packget.jq")
# shellcheck disable=SC2034
LINKBAD=$(<"$PACKJQ/linkbad.jq")
unset PACKJQ

# The check of the pack file, or, given them, of its text and the schema's text (the file is named in each message).
packcheck() { # <pack> [<its text> <the schema's text>]
  local here=${SCHEMA%/schema/pack.schema.json}
  local PYMOD=''
  eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$here/lib/records.sh")" && [ -n "${PYMOD:-}" ] \
    || { echo "conveyor pack: no PYMOD in lib/records.sh" >&2; return 1; }
  if [ $# = 1 ]; then
    PYTHONPATH="$here" python3 -S -c "$PYMOD" pylib.pack check-file --schema "$SCHEMA" "$1"
  else
    printf '%s\0%s' "$2" "$3" | PYTHONPATH="$here" python3 -S -c "$PYMOD" pylib.pack check-text "$1"
  fi
}
[ "${BASH_SOURCE[0]}" = "$0" ] || { unset PACKLIB; return 0; }

# Keep the public CLI strictly to check and get; check-file/check-text are internal to packcheck().
case ${1:-} in
  check|get) ;;
  *) echo "usage: pack.sh check [<pack>] | get <field> [<pack>]" >&2; exit 2 ;;
esac
HERE=$(cd "$PACKLIB/.." && pwd -P); unset PACKLIB
eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$HERE/lib/records.sh")" && [ -n "${PYMOD:-}" ] \
  || { echo "${0##*/}: no PYMOD in lib/records.sh" >&2; exit 1; }
PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.pack "$@"
