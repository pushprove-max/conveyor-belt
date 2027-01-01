# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh prices ...`: the machine's model prices, added models and aliases (the host file's prices), one list for
# every project, saved from the Board's Rules tab (Model prices). The prices are $ per million tokens, each a number of
# 0 or more: input, output, cache read and, optionally, cache write (a 5-minute cache write; with none, 1.25 times
# input). They win over the Board's built-in price of the model (dashboard_limit.py use_prices), a project's pack wins
# over them (pricesget(), lib/packread.sh), and an OpenCode model's price wins over the cost OpenCode reports.
#   set <model> <input> <output> <cache read> [<cache write>]   your price of a model, its name and aliases kept
#   clear <model>                                                 your price taken off: the built-in price again, or none
#   add <model> <provider> <name> <input> <output> <cache read> [<cache write>]
#                                                                 a model the table has not got, priced as a built-in
#   remove <model>                                                the model's entry taken out whole
#   name <model> [<name>]                                         its display name, or none (the ID is kept)
#   alias <model> add|remove <id>                                 another model ID that means the model
#   machine <model>                                               the model's entry taken out of this project's pack, so
#                                                                 the machine's price counts here
#   pack <model> <entry>                                          the Undo of machine: the entry put back in the pack,
#                                                                 only while the pack has none of the model
#   missing                                                       the models with no price, one a line (pricesmissing)
# Each change but pack may end `from <entry>`, the model's entry as JSON (null: none) that the Board's Undo
# expects: the change is made only while the entry is still that one, so an Undo never overwrites a save made
# after the change it puts back (another tab's or project's); else it is refused with why and nothing is changed.
# Each change is kept in the host file's pricesWas (PRICESWAS, lib/machine.sh), so a step that ran before it keeps its
# cost; an Undo takes that record out again. An entry left with nothing is taken out. A bad value is refused with why,
# and nothing is changed. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
PRICES_USAGE='usage: conveyor.sh prices set <model> <input> <output> <cache read> [<cache write>] | clear <model>
       | add <model> <claude|openai|opencode|antigravity|other> <name> <input> <output> <cache read> [<cache write>] | remove <model>
       | name <model> [<name>] | alias <model> add|remove <id> | machine <model> | pack <model> <entry JSON> | missing'
# hostset() of the machine's entry of model m. Every check of the list, an Undo's from among them, is made in the
# locked read of the change, so a save between a check and the write cannot be lost. The filter has $m and $x, the
# values given to it by name; prices stays when it is left empty, as the mark that the list was made (pricesmigrate()).
pricehost() { # <op> <from: JSON entry, null or none> <model> <jq filter> [jq --arg or --argjson of $x]
  local op=$1 from=$2 m=$3 f=$4 a out; shift 4
  out=$(pricesmigrate 2>&1) || { echo "conveyor: prices $op: the machine's list of model prices could not be made from the projects' packs: ${out##*$'\n'conveyor: }; nothing changed" >&2; return 1; }
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  [ "$from" != none ] || from='"none"'
  a=$(jq -cn --arg m "$m" --argjson from "$from" "$@" '$ARGS.named') || return 1
  # shellcheck disable=SC2016 # $a, $x and $m are jq's
  out=$(hostset "$PRICESWAS"' ($a | fromjson) as $x | $x.m as $m | .prices //= {} | .prices[$m] as $was
    | if $x.from != "none" and $was != $x.from then error("the entry of \($m) changed after the change this Undo puts back, so that save is kept") else . end
    | ('"$f"') | if .prices[$m] == null or .prices[$m] == {} then del(.prices[$m]) else . end
    | priceswas($m; $was; $x.from != "none"; .prices[$m]; {})' "$a" 2>&1) && return 0
  out=${out#jq: error (at *): }; out=${out#conveyor: }
  echo "conveyor: prices $op: ${out:-the host file $HOST could not be written}; nothing changed" >&2
  return 1
}
# Refuses the ID $x.id when it is an alias of another model in the list.
PRICES_FREE='[.prices | to_entries[] | select(.key != $m and (.value.aliases // [] | index($x.id))) | .key][0] as $k
  | if $k then error("\($x.id) is already an alias of \($k)") else . end'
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
# The entry of model m taken out of the pack (machine), or put back (pack, its Undo), with the change kept in the host
# file, so what this project's steps cost before it stays. The two files have no lock in common. So a removal keeps the
# entry it takes out first, and takes out only that one: a write of the pack that then fails leaves a record that says
# what still holds. A put back takes that record out last, for the same reason.
pricepackwas() { # <from: JSON entry, null or none> <model> <entry put back, or null>
  local e a undo=false
  a=$(jq -cn --arg main "$MAIN" --arg m "$2" --argjson now "$3" '{m: $m, now: $now, at: {main: $main}}') || return 1
  if [ "$3" = null ]; then
    e=$(jq -c --arg m "$2" '(.prices // {})[$m] // null' "$PACK") || { echo "conveyor: prices: the pack $PACK does not read; nothing changed" >&2; return 1; }
    [ "$e" != null ] || { [ "$1" = none ] && return 0; pricepack "$1" "$2" .; return; }
    if [ "$1" != none ] && ! jq -ne --argjson a "$1" --argjson b "$e" '$a == $b' > /dev/null; then pricepack "$1" "$2" .; return; fi
  else
    pricepack "$1" "$2" --argjson e "$3" '.prices[$m] = $e' || return 1
    e=null undo=true
  fi
  hostset "$PRICESWAS"' ($a | fromjson) as $x | priceswas($x.m; $x.was; $x.undo; $x.now; $x.at)' "$(jq -c --argjson was "$e" --argjson undo "$undo" '. + {was: $was, undo: $undo}' <<<"$a")" \
    || { echo "conveyor: prices: the change of $2 could not be kept in the host file $HOST; $([ "$undo" = true ] && echo 'the pack is changed' || echo 'nothing changed')" >&2; return 1; }
  [ "$undo" = true ] || pricepack "$e" "$2" 'del(.prices[$m]) | if .prices == {} or .prices == null then del(.prices) else . end'
}
priceset() {
  local why='' x n=0 names=(input output 'cache read' 'cache write') model='^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$' rates=() m=${2:-} w from=none
  # An Undo's from <entry> at the end: one JSON value, null or an object.
  if [ $# -ge 4 ] && [ "${*: -2:1}" = from ]; then
    from=${!#}; set -- "${@:1:$#-2}"
    jq -ne --argjson f "$from" '$f | . == null or type == "object"' > /dev/null 2>&1 \
      || { echo "conveyor: prices ${1:-}: the entry after from is not JSON null or an object: $from; nothing changed" >&2; return 1; }
  fi
  case ${1:-}:$# in set:5 | set:6 | clear:2 | add:7 | add:8 | remove:2 | name:2 | name:3 | alias:4 | machine:2 | pack:3) ;; *) echo "$PRICES_USAGE" >&2; return 2 ;; esac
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
    pack) jq -ne --argjson e "$3" '$e | type == "object"' > /dev/null 2>&1 || why=${why:-"the entry is not a JSON object: $3"} ;;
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
  [ -z "$why" ] || { echo "conveyor: prices $1: $why; nothing changed" >&2; return 1; }
  w=null; [ "${#rates[@]}" != 4 ] || w=${rates[3]}
  # An added model is one the list has not got yet; an alias is no other model's ID or alias in the list, and an added
  # model's ID no alias of one.
  # shellcheck disable=SC2016 # $m and $x are jq's
  case $1 in
    set) pricehost set "$from" "$m" '.prices[$m] = ((.prices[$m] // {}) | del(.cacheWrite) + {input: $x.i, output: $x.o, cacheRead: $x.r} + (if $x.w == null then {} else {cacheWrite: $x.w} end))' \
      --argjson i "$3" --argjson o "$4" --argjson r "$5" --argjson w "$w" ;;
    clear) pricehost clear "$from" "$m" 'if .prices[$m] == null then . else .prices[$m] |= del(.input, .output, .cacheRead, .cacheWrite) end' ;;
    add) pricehost add "$from" "$m" 'if .prices | has($m) then error("the list has \($m) already") else . end | '"$PRICES_FREE"'
      | .prices[$m] = {name: $x.n, provider: $x.p, input: $x.i, output: $x.o, cacheRead: $x.r} + (if $x.w == null then {} else {cacheWrite: $x.w} end)' \
      --arg id "$m" --arg p "$3" --arg n "$4" --argjson i "$5" --argjson o "$6" --argjson r "$7" --argjson w "$w" ;;
    remove) pricehost remove "$from" "$m" 'del(.prices[$m])' ;;
    name) pricehost name "$from" "$m" 'if $x.n != "" then .prices[$m].name = $x.n elif .prices[$m] == null then . else .prices[$m] |= del(.name) end' --arg n "${3:-}" ;;
    alias)
      if [ "$3" = add ]; then
        pricehost alias "$from" "$m" 'if .prices | has($x.id) then error("\($x.id) is a model of its own") else . end | '"$PRICES_FREE"'
          | .prices[$m].aliases = ((.prices[$m].aliases // []) - [$x.id] + [$x.id])' --arg id "$4"
      else
        pricehost alias "$from" "$m" 'if .prices[$m].aliases == null then . else .prices[$m].aliases -= [$x.id] | if .prices[$m].aliases == [] then del(.prices[$m].aliases) else . end end' --arg id "$4"
      fi ;;
    machine) pricepackwas "$from" "$m" null ;;
    pack) pricepackwas null "$m" "$3" ;;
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
