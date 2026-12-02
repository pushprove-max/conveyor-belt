# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh mockup <issue> <file | ->`: stores the HTML file (- : read from stdin) as the issue's approved mockup,
# MOCKUPS/<issue>.html in the state folder (issue 2035), so a card on this machine can read it with no claude.ai login.
# The Foreman runs it by `foreman.sh ask <project> mockup <issue> <file>` (foreman.sh ask_cmd), which sends the file on
# stdin, so it reaches the build machine over ssh too. A second store for the same issue replaces the file. Refused,
# with a reason line, exit 1 and nothing stored: a file over MOCKUP_MAX bytes, or one that does not start with `<`
# after any blank space (not an HTML document). A card of the issue gets a copy as it starts (cardmockup(), lib/mockup.sh).
# Sourced by conveyor.sh. .claude/scripts/mockup-diff.mjs reads its file limit from the MOCKUP_MAX line below (limitOf()).
MOCKUP_MAX=$((5 * 1024 * 1024))
mockupput() { # <issue> <file | ->
  local tmp n c f=$2
  [ $# = 2 ] && [[ $1 =~ ^[1-9][0-9]{0,8}$ ]] || { echo "usage: conveyor.sh mockup <issue> <file | ->" >&2; return 2; }
  # conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
  [ "$f" = - ] || [[ $f == /* ]] || f=$CALLED/$f
  [ "$f" = - ] || { [ -f "$f" ] && [ -r "$f" ]; } || { echo "conveyor: mockup: $2 is not a file that can be read: nothing stored" >&2; return 1; }
  mkdir -p "$MOCKUPS" && tmp=$(mktemp "$MOCKUPS/.$1.XXXXXX") || { echo "conveyor: mockup: $MOCKUPS cannot be written: nothing stored" >&2; return 1; }
  # One byte over the limit is read, so a larger file shows as larger without reading all of it.
  if [ "$2" = - ]; then head -c $((MOCKUP_MAX + 1)) > "$tmp"; else head -c $((MOCKUP_MAX + 1)) -- "$f" > "$tmp"; fi \
    || { rm -f "$tmp"; echo "conveyor: mockup: $2 could not be read: nothing stored" >&2; return 1; }
  n=$(wc -c < "$tmp") n=${n//[[:space:]]/}
  if [ "$n" -gt "$MOCKUP_MAX" ]; then
    rm -f "$tmp"; echo "conveyor: mockup: $2 is larger than $MOCKUP_MAX bytes (5 MB): nothing stored" >&2; return 1
  fi
  c=$(LC_ALL=C awk '{ sub(/^[[:space:]]+/, "") } $0 != "" { print substr($0, 1, 1); exit }' "$tmp")
  if [ "$c" != '<' ]; then
    rm -f "$tmp"; echo "conveyor: mockup: $2 does not start with < after its blank space, so it is not an HTML document: nothing stored" >&2; return 1
  fi
  mv -f "$tmp" "$MOCKUPS/$1.html" || { rm -f "$tmp"; echo "conveyor: mockup: $MOCKUPS/$1.html could not be written: nothing stored" >&2; return 1; }
  echo "conveyor: the mockup of issue $1 is stored: $MOCKUPS/$1.html"
}
mockupput "${@:2}"
