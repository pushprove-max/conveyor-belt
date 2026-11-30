#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# hooks/fixtures/units-actions.ts holds the Board's .claude/dashboard/actions.json (ACTIONS) and the FIXES block of
# .claude/dashboard/panels/needs.js (NEEDS_FIXES), one JSON string a line, for units.test.tsx: a mod test cannot read
# a plugin file. Bug it catches: a change to either file (Stop made one press, a new Fix) that the pane's tests never
# see, as they test a copy that no longer matches it.
set -uo pipefail
DIR=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(dirname "$DIR")
FIX=$DIR/fixtures/units-actions.ts
fails=0
same() { # <what> <want> <got>
  if [ "$2" = "$3" ]; then echo "ok [units-actions-fixture]: $1"; else echo "FAIL [units-actions-fixture]: $1" >&2; fails=$((fails + 1)); diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") >&2; fi
}
# <const name>: the fixture's lines of that array, between its opening line and `].join`.
lines() { sed -n "/^export const $1 = \\[\$/,/^\\]\\.join/p" "$FIX" | sed '1d;$d'; }
# Each line of the file, as the fixture writes it: a JSON string, indented two, then a comma.
json() { jq -R . | sed 's/^/  /; s/$/,/'; }
same "ACTIONS is .claude/dashboard/actions.json" "$(json < "$ROOT/.claude/dashboard/actions.json")" "$(lines ACTIONS)"
want=$(sed -n '/^const FIXES = \[$/,/^\];$/p' "$ROOT/.claude/dashboard/panels/needs.js" | json)
[ -n "$want" ] || { echo "FAIL [units-actions-fixture]: .claude/dashboard/panels/needs.js has no FIXES block" >&2; fails=$((fails + 1)); }
same "NEEDS_FIXES is the FIXES block of .claude/dashboard/panels/needs.js" "$want" "$(lines NEEDS_FIXES)"
[ "$fails" = 0 ]
