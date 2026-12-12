# SPDX-License-Identifier: Apache-2.0
# The pins and boxes of a plan's Mockup lab: `conveyor.sh plan pins <id> <file>` (plancmd()) and the pins plan list
# gives (planlist()). Sourced by lib/planrun.sh, whose PLANS, plandie(), planlocked() and prvread() (lib/planreview.sh)
# it uses.
PLANPINS=200             # the most pins and boxes `plan pins` keeps (planpinsput())
PLANPINSB=262144         # the most bytes of the pins file `plan pins` takes (planpinsput())
# <id> <file | ->: the pins and boxes of the plan's Mockup lab (the Board's), kept as pins.json in its folder: one JSON
# array of PLANPINS entries at most, each an object, from a file of PLANPINSB bytes at most; exit 2 with nothing
# changed on any other. Or the file is one JSON object of exactly pins (that array, of PLANPINSB bytes at most) and
# base (an array of PLANPINS objects at most: the pins the sender last read from the host), the file twice PLANPINSB
# bytes at most: the pins are kept only while the host's pins are still base (the Board's Mockup lab sends this, so a
# tab that has not read the pins another tab saved does not erase them). Not an artifact: it changes no planRev and
# makes no review stale.
planpinsput() {
  local m n v
  m=$(prvread "$2" "the pins file") || return
  n=$(printf '%s' "$m" | wc -c) || return 1
  [ "$((n))" -le "$((2 * PLANPINSB + 64))" ] || { plandie "the pins file $2 is over $PLANPINSB bytes; nothing changed"; return; }
  mapfile -t v < <(jq -sce --argjson k "$PLANPINS" 'def ok: type == "array" and length <= $k and all(.[]; type == "object");
    if length != 1 then error("no pins") elif (.[0] | type) == "array" then .[0] | select(ok)
    elif (.[0] | type == "object" and keys == ["base", "pins"] and (.pins | ok) and (.base | ok)) then .[0].pins, .[0].base
    else error("no pins") end' <<<"$m" 2> /dev/null)
  [ "${#v[@]}" -gt 0 ] || { plandie "the pins file $2 is not one JSON array of $PLANPINS objects at most, or an object of exactly pins and base, two such arrays; nothing changed"; return; }
  [ "${#v[@]}" = 2 ] || [ "$((n))" -le "$PLANPINSB" ] || { plandie "the pins file $2 is over $PLANPINSB bytes; nothing changed"; return; }
  [ "$(printf '%s' "${v[0]}" | wc -c)" -le "$PLANPINSB" ] || { plandie "the pins of the pins file $2 are over $PLANPINSB bytes; nothing changed"; return; }
  planlocked "$1" planpinsw "$1" "${v[0]}" "${v[1]:-}"
}
# <id> <pins json> [<base json>]: pins.json written, by way of .pins.json.<pid> so a reader never sees half of it; with
# base, only while the pins kept are base (none kept: []), else exit 2 with nothing changed. The caller holds the
# plan's lock, so no other `plan pins` writes between the check and the write.
planpinsw() {
  local f=$PLANS/$1/pins.json t=$PLANS/$1/.pins.json.$BASHPID
  if [ -n "${3:-}" ] && ! jq -sce '.[0] == .[1]' <(planpins "$1") <(printf '%s\n' "$3") > /dev/null 2>&1; then
    plandie "the pins on the host changed since they were read; read the plan list again and send the pins with it as base; nothing changed"
    return
  fi
  printf '%s\n' "$2" > "$t" && mv -f "$t" "$f" || { rm -f "$t"; return 1; }
  echo "conveyor: plan $1: $(jq length <<<"$2") pins stored; planRev unchanged"
}
# <id>: the plan's pins (planpinsput()), [] when it has none.
planpins() { if [ -f "$PLANS/$1/pins.json" ]; then cat "$PLANS/$1/pins.json"; else echo '[]'; fi; }
