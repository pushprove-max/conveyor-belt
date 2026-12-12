# SPDX-License-Identifier: Apache-2.0
# Read stdin before taking either lock. Check controls before trimming, including a final newline.
planrename() {
  local name
  [[ $2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$ && $4 = - ]] \
    || { plandie "plan rename takes <id> --rev <planRev> -"; return; }
  name=$(jq -Rers 'select(test("[\\p{Cc}\\p{Zl}\\p{Zp}]") | not)
    | gsub("^\\p{Zs}+|\\p{Zs}+$"; "") | select(length >= 1 and length <= 80)') \
    || { plandie "Use one line of 1 to 80 characters."; return; }
  planlocked "$1" planat "$1" "$3" planrenamesave "$1" "$name"
}
# A name has no part in the reviewed artifacts.
planrenamesave() {
  local id=$1 f=$PLANS/$1/plan.json filing
  filing=$(planfiling "$id") || return 1
  if ! jq -e --argjson filing "$filing" '.state != "running" and ($filing.running | not)' "$f" >/dev/null || [ -n "$(prvrunning "$id")" ]; then
    plandie "Wait for the plan to finish, then rename it."
    return
  fi
  if jq -e --arg name "$2" '.name == $name' "$f" >/dev/null; then return 0; fi
  plansave "$id" '.name = $name' --arg name "$2"
}
