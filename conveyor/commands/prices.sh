# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh prices ...`: the pack's model prices, added models and aliases (prices), saved from the Board's Rules
# tab (Model prices). The prices are $ per million tokens, each a number of 0 or more: input, output, cache read and,
# optionally, cache write (a 5-minute cache write; with none, 1.25 times input). They win over the Board's built-in
# price of the model (dashboard_limit.py use_prices), and an OpenCode model's price wins over the cost OpenCode reports.
#   set <model> <input> <output> <cache read> [<cache write>]   your price of a model, its name and aliases kept
#   clear <model>                                                 your price taken off: the built-in price again, or none
#   add <model> <provider> <name> <input> <output> <cache read> [<cache write>]
#                                                                 a model the table has not got, priced as a built-in
#   remove <model>                                                the model's entry taken out whole
#   name <model> [<name>]                                         its display name, or none (the ID is kept)
#   alias <model> add|remove <id>                                 another model ID that means the model
#   missing                                                       the models with no price, one a line (pricesmissing)
# Each change but missing may end `from <entry>`, the model's pack entry as JSON (null: none) that the Board's Undo
# expects: the change is made only while the pack's entry is still that one, so an Undo never overwrites a save made
# after the change it puts back (another tab's); else it is refused with why and the pack is left as it was.
# An entry left with nothing is taken out, and so is prices with none. A bad value is refused with why, and the pack
# is left as it was. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
PRICES_USAGE='usage: conveyor.sh prices set <model> <input> <output> <cache read> [<cache write>] | clear <model>
       | add <model> <claude|openai|opencode|antigravity|other> <name> <input> <output> <cache read> [<cache write>] | remove <model>
       | name <model> [<name>] | alias <model> add|remove <id> | missing'
# Drops an entry left empty, then prices when it has none.
PRICES_TIDY='if (.prices[$m] // {}) == {} then del(.prices[$m]) else . end | if .prices == {} then del(.prices) else . end'
# packset of model m's entry (the filter's $m), with an Undo's from: the entry is compared with it in the same locked
# read as the change, so a save between the compare and the write cannot be lost. none: no compare. Refused for that,
# why is the last line said (the Board shows the last); the read for it only words the refusal.
pricepack() { # <from: JSON entry, null or none> <model> [jq options] <jq filter using $m>
  local f=$1 m=$2 rc; shift 2
  [ "$f" = none ] && { packset --arg m "$m" "$@"; return; }
  packset --arg m "$m" --argjson from "$f" "${@:1:$#-1}" "if (.prices[\$m] // null) != \$from then error(\"the entry changed\") else (${!#}) end" && return 0
  rc=$?
  jq -e --arg m "$m" --argjson from "$f" '(.prices // {})[$m] // null | . != $from' "$PACK" > /dev/null 2>&1 \
    && echo "conveyor: prices: the entry of $m changed after the change this Undo puts back, so that save is kept; nothing changed" >&2
  return $rc
}
priceset() {
  local why='' x n=0 names=(input output 'cache read' 'cache write') model='^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$' rates=() m=${2:-} w from=none
  # An Undo's from <entry> at the end: one JSON value, null or an object.
  if [ $# -ge 4 ] && [ "${*: -2:1}" = from ]; then
    from=${!#}; set -- "${@:1:$#-2}"
    jq -ne --argjson f "$from" '$f | . == null or type == "object"' > /dev/null 2>&1 \
      || { echo "conveyor: prices ${1:-}: the entry after from is not JSON null or an object: $from; nothing changed" >&2; return 1; }
  fi
  case ${1:-}:$# in set:5 | set:6 | clear:2 | add:7 | add:8 | remove:2 | name:2 | name:3 | alias:4) ;; *) echo "$PRICES_USAGE" >&2; return 2 ;; esac
  # A model as the Board's MODEL takes it (dashboard_server.py): one word that starts with a letter or a digit.
  [[ $m =~ $model ]] || why="\"$m\" is not a model ID"
  case $1 in
    set) rates=("${@:3}") ;;
    add) rates=("${@:5}")
      case $3 in claude | openai | opencode | antigravity | other) ;; *) why=${why:-"the provider is claude, openai, opencode, antigravity or other, not \"$3\""} ;; esac ;;
    alias)
      [ "$3" = add ] || [ "$3" = remove ] || why=${why:-"alias takes add or remove, not \"$3\""}
      [[ $4 =~ $model ]] || why=${why:-"\"$4\" is not a model ID"}
      [ "$4" != "$m" ] || why=${why:-"a model is not an alias of itself"} ;;
  esac
  # A display name: 1 to 60 characters with no control character, not all spaces.
  if [ "$1" = add ] || { [ "$1" = name ] && [ $# = 3 ]; }; then
    x=${3:-}; [ "$1" = add ] && x=$4
    [[ ${#x} -le 60 && $x =~ [^[:space:]] && ! $x =~ [[:cntrl:]] ]] || why=${why:-"a display name is 1 to 60 characters, not \"$x\""}
  fi
  if [ -z "$why" ]; then
    for x in "${rates[@]}"; do
      [[ $x =~ ^(0|[1-9][0-9]{0,5})(\.[0-9]{1,6})?$ ]] || { why="the ${names[n]} price is dollars per million tokens, a number of 0 or more (such as 3 or 0.25), not \"$x\""; break; }
      n=$((n + 1))
    done
  fi
  # An added model is one the pack has not got yet; an alias is no other model's ID or alias in the pack, and an added
  # model's ID no alias of one.
  if [ -z "$why" ] && { [ "$1" = add ] || [ "$1:${3:-}" = alias:add ]; }; then
    x=$4; [ "$1" = add ] && x=$m
    why=$(jq -r --arg m "$m" --arg a "$x" --arg op "$1" '.prices // {} | if $op == "add" and has($m) then "the pack has \($m) already"
      elif $op == "alias" and has($a) then "\($a) is a model of its own"
      else (to_entries | map(select(.key != $m and ((.value.aliases // []) | index($a)))) | first | if . then "\($a) is already an alias of \(.key)" else empty end) end' "$PACK") \
      || why="the pack does not read"
  fi
  [ -z "$why" ] || { echo "conveyor: prices $1: $why; nothing changed" >&2; return 1; }
  w=null; [ "${#rates[@]}" != 4 ] || w=${rates[3]}
  case $1 in
    set) pricepack "$from" "$m" --argjson i "$3" --argjson o "$4" --argjson r "$5" --argjson w "$w" \
      '.prices[$m] = ((.prices[$m] // {}) | del(.cacheWrite) + {input: $i, output: $o, cacheRead: $r} + (if $w == null then {} else {cacheWrite: $w} end))' ;;
    clear) pricepack "$from" "$m" "if .prices[\$m] == null then . else .prices[\$m] |= del(.input, .output, .cacheRead, .cacheWrite) | $PRICES_TIDY end" ;;
    add) pricepack "$from" "$m" --arg p "$3" --arg n "$4" --argjson i "$5" --argjson o "$6" --argjson r "$7" --argjson w "$w" \
      '.prices[$m] = {name: $n, provider: $p, input: $i, output: $o, cacheRead: $r} + (if $w == null then {} else {cacheWrite: $w} end)' ;;
    remove) pricepack "$from" "$m" "if .prices[\$m] == null then . else del(.prices[\$m]) | $PRICES_TIDY end" ;;
    name) pricepack "$from" "$m" --arg n "${3:-}" "if \$n == \"\" then (if .prices[\$m] == null then . else .prices[\$m] |= del(.name) | $PRICES_TIDY end)
      else .prices[\$m].name = \$n end" ;;
    alias) pricepack "$from" "$m" --arg a "$4" --arg op "$3" "if \$op == \"add\" then .prices[\$m].aliases = ((.prices[\$m].aliases // []) - [\$a] + [\$a])
      elif .prices[\$m] == null then . else .prices[\$m].aliases -= [\$a] | if .prices[\$m].aliases == [] then .prices[\$m] |= del(.aliases) else . end | $PRICES_TIDY end" ;;
  esac
}
# The models with no price as serve's last look found them ($NOPRICE's missing, noprice(), lib/control.sh), printed
# one a line in its order. None when the list is empty, the file has none or there is no file yet. A file that does not
# read, or a missing that is not a list of model IDs, is refused with the file's name: exit 1.
pricesmissing() {
  [ -e "$NOPRICE" ] || return 0
  jq -r '.missing | if . == null then empty elif type == "array" and all(type == "string") then .[] else error("not a list") end' "$NOPRICE" 2>/dev/null \
    || { echo "conveyor: prices missing: $NOPRICE does not read as {missing: [model ID]}" >&2; return 1; }
}
shift
if [ "${1:-}:$#" = missing:1 ]; then pricesmissing; else priceset "$@"; fi
