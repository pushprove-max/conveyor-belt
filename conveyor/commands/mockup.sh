# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh mockup <issue> <file | ->`: stores the HTML file (- : read from stdin) as the issue's approved mockup,
# MOCKUPS/<issue>.html in the state folder (issue 2035), so a card on this machine can read it with no claude.ai login.
# The Foreman runs it by `foreman.sh ask <project> mockup <issue> <file>` (foreman.sh ask_cmd), which sends the file on
# stdin, so it reaches the build machine over ssh too. A second store for the same issue replaces the file. Refused,
# with a reason line, exit 1 and nothing stored: a file over MOCKUP_MAX bytes, or one that does not start with `<`
# after any blank space (not an HTML document). A card of the issue gets a copy as it starts (cardmockup(), lib/mockup.sh).
# Sourced by conveyor.sh, and by commands/parts.sh for mockupnot() alone (only `conveyor.sh mockup` stores a file).
# .claude/scripts/mockup-diff.mjs (limitOf()), the Board's GET /plan/mockup (plan_mockup_limit(),
# .claude/scripts/dashboard_server_plans.py), and conveyor/pylib/foreman/filing_plan.py (_mockup_max()) read the same
# shared JSON file, conveyor/lib/mockup-max.json.
MOCKUP_MAX=$(jq -ces 'select(length == 1) | .[0] | select(type == "object" and keys == ["bytes"] and (.bytes | type == "number" and floor == . and . > 0 and isfinite and . <= 9007199254740991)) | .bytes' "$CODE/lib/mockup-max.json" 2>/dev/null) \
  || { echo "conveyor: the mockup limit $CODE/lib/mockup-max.json is missing or invalid" >&2; return 1; }
# mockupnot <file>: why the file is no mockup that mockupput stores (over MOCKUP_MAX bytes, or no HTML document), as the
# rest of a sentence that starts with its name, and exit 1; nothing and exit 0 when it is one. planissues --mockup
# (commands/parts.sh) applies the same limits.
mockupnot() { # <file>
  local n c
  n=$(wc -c < "$1") n=${n//[[:space:]]/}
  [ "$n" -le "$MOCKUP_MAX" ] || { echo "is larger than $MOCKUP_MAX bytes"; return 1; }
  c=$(LC_ALL=C awk '{ sub(/^[[:space:]]+/, "") } $0 != "" { print substr($0, 1, 1); exit }' "$1")
  [ "$c" = '<' ] || { echo "does not start with < after its blank space, so it is not an HTML document"; return 1; }
}
mockupput() { # <issue> <file | ->
  local tmp c f=${2-} # ${2-}: conveyor.sh sets -u, and a missing file argument gets the usage line below
  [ $# = 2 ] && [[ $1 =~ ^[1-9][0-9]{0,8}$ ]] || { echo "usage: conveyor.sh mockup <issue> <file | ->" >&2; return 2; }
  # conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
  [ "$f" = - ] || [[ $f == /* ]] || f=$CALLED/$f
  [ "$f" = - ] || { [ -f "$f" ] && [ -r "$f" ]; } || { echo "conveyor: mockup: $2 is not a file that can be read: nothing stored" >&2; return 1; }
  mkdir -p "$MOCKUPS" && tmp=$(mktemp "$MOCKUPS/.$1.XXXXXX") || { echo "conveyor: mockup: $MOCKUPS cannot be written: nothing stored" >&2; return 1; }
  # One byte over the limit is read, so a larger file shows as larger without reading all of it.
  if [ "$2" = - ]; then head -c $((MOCKUP_MAX + 1)) > "$tmp"; else head -c $((MOCKUP_MAX + 1)) -- "$f" > "$tmp"; fi \
    || { rm -f "$tmp"; echo "conveyor: mockup: $2 could not be read: nothing stored" >&2; return 1; }
  if ! c=$(mockupnot "$tmp"); then
    rm -f "$tmp"; echo "conveyor: mockup: $2 $c: nothing stored" >&2; return 1
  fi
  mv -f "$tmp" "$MOCKUPS/$1.html" || { rm -f "$tmp"; echo "conveyor: mockup: $MOCKUPS/$1.html could not be written: nothing stored" >&2; return 1; }
  echo "conveyor: the mockup of issue $1 is stored: $MOCKUPS/$1.html"
}
if [ "${1-}" = mockup ]; then
  if [ "${2-}" = --lane ]; then
    result=$(python3 -IS -c 'import sys; sys.path.insert(0,sys.argv[1]); from pylib.foreman.lane_files import main; main(sys.argv[2:])' "$CODE" record "$MOCKUPS" "${@:3}") || return 1
    if [ "${3-}" = stage ] && [ -f "$MOCKUPS/$result/mockup.html" ]; then
      why=$(mockupnot "$MOCKUPS/$result/mockup.html") || { echo "mockup $why" >&2; return 1; }
    fi
    printf '%s\n' "$result"
  else
    mockupput "${@:2}"
  fi
fi
