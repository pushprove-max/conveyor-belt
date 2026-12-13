# SPDX-License-Identifier: Apache-2.0
plannewid() { od -An -N6 -tx1 /dev/urandom | tr -d ' \n'; }
# Read stdin before taking either lock. Check controls before trimming, including a final newline.
planname() {
  local act=$1 name
  shift
  [[ $2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$ && $4 = - ]] \
    || { plandie "plan $act takes <id> --rev <planRev> -"; return; }
  [[ $# = 4 || $5 = --description ]] || { plandie "Use plan rename <id> --rev <planRev> - --description <text>."; return; }
  name=$(jq -Rers 'select(test("[\\p{Cc}\\p{Zl}\\p{Zp}]") | not)
    | gsub("^\\p{Zs}+|\\p{Zs}+$"; "") | select(length >= 1 and length <= 80)') \
    || { plandie "Use one line of 1 to 80 characters."; return; }
  if [ "$act" = copy ]; then
    local path
    for path in "$PLANS" "$PLANS/index.lock" "$PLANS/$1" "$PLANS/$1/lock"; do
      [ ! -L "$path" ] || { plandie "Cannot duplicate a plan through a link."; return; }
    done
  fi
  planlocked "$1" planat "$1" "$3" "plan${act}save" "$1" "$name" "${@:6}"
}
# A name has no part in the reviewed artifacts.
planrenamesave() {
  local id=$1 f=$PLANS/$1/plan.json filing
  filing=$(planfiling "$id") || return 1
  if ! jq -e --argjson filing "$filing" '.state != "running" and ($filing.running | not)' "$f" >/dev/null || [ -n "$(prvrunning "$id")" ]; then
    plandie "Wait for the plan to finish, then rename it."
    return
  fi
  local change='.name = $name'
  if [ "$#" = 3 ]; then change+=' | .description = $description'; fi
  if jq -e --arg name "$2" --arg description "${3-}" ". == ($change)" "$f" >/dev/null; then return 0; fi
  plansave "$id" "$change" --arg name "$2" --arg description "${3-}"
}
# Both locks stay held until the complete plan becomes visible to plan list.
plancopysave() (
  local src=$PLANS/$1 id stage kind f name decisions=0 versions=0
  for f in "$src/"{plan.json,messages.jsonl,pins.json,artifacts,artifacts/decision,artifacts/mockup,filing,filing/journal.json,reviews}; do
    [ ! -L "$f" ] || { plandie "Cannot duplicate a plan through a link."; return; }
  done
  planidle "$1" || return
  if [ ! -f "$src/messages.jsonl" ] || ! jq -e --slurpfile talk "$src/messages.jsonl" '
    .run as $n | .state == "done" and any($talk[]; .run == $n and .role == "assistant" and (.text | strings | test("\\S")))
    ' "$src/plan.json" >/dev/null; then
    plandie "Wait for a planner reply before you duplicate this plan."
    return
  fi
  id=$(plannewid) && [[ $id =~ ^[0-9a-f]{12}$ && ! -e $PLANS/$id && ! -L $PLANS/$id ]] \
    || { plandie "Could not get a new plan id. Try Duplicate again." 1; return; }
  umask 077
  stage=$(mktemp -d "$PLANS/.copy.XXXXXXXX") || return 1
  trap 'rm -rf "$stage"' EXIT
  cp "$src/messages.jsonl" "$stage/" || return 1
  if [ -e "$src/pins.json" ]; then
    [ -f "$src/pins.json" ] && jq -se --argjson k "$PLANPINS" 'length == 1 and (.[0] | type == "array" and length <= $k and all(.[]; type == "object"))' "$src/pins.json" >/dev/null \
      && cp "$src/pins.json" "$stage/" || { plandie "Cannot copy these pins. Check the limit of $PLANPINS pins."; return; }
  fi
  for kind in decision mockup; do
    mkdir -p "$stage/artifacts/$kind" || return 1
    for f in "$src/artifacts/$kind/"*; do
      name=${f##*/}
      [[ $kind != decision || ($name != plan && $name != batch) ]] || continue
      [[ -e $f || -L $f ]] || continue
      [[ -f $f && ! -L $f ]] || { plandie "Cannot copy $kind $name. Only regular files are allowed."; return; }
      if [ "$kind" = decision ]; then ((++decisions))
      elif [[ $name =~ ^v[1-9][0-9]*$ ]]; then ((++versions)); fi
      ((decisions <= PLANDECMAX && versions <= PLANMOCKUPS)) || { plandie "Cannot copy more than $PLANDECMAX decisions or $PLANMOCKUPS mockup versions."; return; }
      cp "$f" "$stage/artifacts/$kind/" || return 1
    done
  done
  jq -ec --arg id "$id" --arg name "$2" --arg now "$(clock)" \
    '{id: $id, name: $name, created: $now, updated: $now, planRev: 1, state: "done", cli, model, effort, planusd, run, pid: null, pstart: null, reason: null}' \
    "$src/plan.json" > "$stage/plan.json" && mv "$stage" "$PLANS/$id" || return 1
  echo "$id"
)
