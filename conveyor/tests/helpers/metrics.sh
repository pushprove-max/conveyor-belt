# SPDX-License-Identifier: Apache-2.0
# Case helpers from metrics.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# The cases below were one with this, each part on a main of its own: apart, they run side by side.
# A line of card c<issue>'s record at <hh:mm> of the day $y (the case sets it), written to the case's records.
l() { # <issue> <hh:mm> <step> <result> [extra json]
  jq -cn --arg c "c$1" --argjson i "$1" --arg s "$3" --arg t "${y}T$2:00Z" --arg r "$4" --argjson x "${5:-{\}}" \
    '{card:$c,issue:$i,step:$s,time:$t,tokens:{claude:0,codex:0},result:$r,sha:"",reason:""} * $x' >> "$ST/cards.jsonl"
}
