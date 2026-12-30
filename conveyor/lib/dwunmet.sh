# SPDX-License-Identifier: Apache-2.0
# Shared helpers for blocks caused only by unmet Done-when items (`D<n> was reported not met:`).
# Sourced by lib/partwait.sh, lib/donewhen.sh and lib/repeats.sh.

DWUNMET_P1='the Done-when check failed again after its one fix session: '
DWUNMET_P2='the Done-when check failed after a fix session: '

# jq def stripping trailing notes block() (lib/push.sh) adds and the --accept-unmet command suffix.
# Shared by DWUNMETJQ and REPEATSIG (lib/repeats.sh).
DROPNOTES='def dropnotes: sub(" \\[evidence not moved to [^\\]]*(?:\\]|$)$"; "")
  | sub(" \\[(?:this|the review\u0027s findings) (?:could not be posted on the issue\\]|not posted on the issue: .*)$"; "")
  | sub(" \\[the (?:card\u0027s change|reviewed change from before the rebuild) could not be kept as a patch in [^\\]]*(?:\\]|$)$"; "")
  | sub(" \\(accept: conveyor\\.sh decide c[A-Za-z0-9._-]+ --accept-unmet D[1-9][0-9]*(?:,D[1-9][0-9]*)*\\)$"; "");'

# jq defs for recognizing unmet-only Done-when blocks.
# dwunmetids($reason; $dw): unique sorted item numbers [4, 5, ...] when the block reason matches a Done-when block
# prefix and EVERY failed entry (from the card's last fix line's doneWhen.failed when present and matching, or from
# the reason body split on "; " when no fix line holds doneWhen.failed) matches "^D[1-9][0-9]* was reported not met:".
# Returns [] for missing lines, placeholder evidence, unmentioned markers, mismatched doneWhen lines, or other blocks.
DWUNMETJQ="$DROPNOTES"'
  def dwunmetids($reason; $dw):
    (($reason // "") | split("\n")[0]) as $r
    | (if ($r | startswith("'"$DWUNMET_P1"'")) then $r[('"${#DWUNMET_P1}"'):]
       elif ($r | startswith("'"$DWUNMET_P2"'")) then $r[('"${#DWUNMET_P2}"'):]
       else null end) as $raw
    | if $raw == null then []
      else ($raw | dropnotes) as $body
        | (if ($dw | type) == "object" and (($dw.doneWhen.failed | type) == "array") then
             ($dw.doneWhen.failed | join("; ")) as $joined
             | if $body == $joined or (($body | length) >= 400 and ($joined | startswith($body)))
               then $dw.doneWhen.failed else null end
           else $body | split("; ") end) as $items
        | if $items == null or ($items | length) == 0
             or any($items[]; (type != "string") or (test("^D[1-9][0-9]* was reported not met:") | not))
          then []
          else [$items[] | capture("^D(?<n>[1-9][0-9]*) was reported not met:").n | tonumber] | unique end
      end;'

# Formats the block reason for a Done-when check failure. When every entry in .failed is "D<n> was reported not met:",
# appends " (accept: conveyor.sh decide <card> --accept-unmet <ids>)" and trims the failure list if needed so the
# command stays intact within block()'s 1100-char prefix and record()'s 1500-char reason limit.
dwblockwhy() { # <card> <prefix without ": "> <donewhen json>
  local ids suffix='' body max
  ids=$(jq -r '(.failed // []) as $f | select(($f | length) > 0 and all($f[]; type == "string" and test("^D[1-9][0-9]* was reported not met:")))
    | [$f[] | capture("^D(?<n>[1-9][0-9]*) was reported not met:").n | tonumber] | unique | map("D\(.)") | join(",")' <<<"$3") || ids=''
  body=$(jq -r '(.failed // []) | join("; ")' <<<"$3") || body=''
  [ -z "$ids" ] || suffix=" (accept: conveyor.sh decide $1 --accept-unmet $ids)"
  if [ -n "$suffix" ]; then
    max=$((1050 - ${#2} - 2 - ${#suffix}))
    if [ "$max" -gt 0 ] && [ "${#body}" -gt "$max" ]; then
      body=${body:0:max}
    fi
  fi
  printf '%s: %s%s' "$2" "$body" "$suffix"
}

# 0 when prior() ($1) blocked only on unmet Done-when items, the issue's Done-when item count still equals the
# blocked check's item count (when recorded), and the owner has accepted every one of those unmet items.
# Otherwise returns 1 so resumeplan() runs a build session (mode=session) as today.
dwunmetkept() { # <prior json> <issue number> <issue json>
  local from lines unmet dw
  local -a DWGONE
  [ -n "${3:-}" ] || return 1
  from=$(jq -r '.card // ""' <<<"$1" 2>/dev/null) || return 1
  [ -n "$from" ] || return 1
  lines=$(stdb ask issue retried "$2" 2>/dev/null | jq -sc --arg c "$from" 'map(objects | select(.card == $c))' 2>/dev/null) || return 1
  dw=$(jq -c '[.[] | select(.step == "fix" and (.doneWhen.failed | type) == "array")] | last // null' <<<"$lines" 2>/dev/null) || return 1
  unmet=$(jq -c --argjson dw "$dw" "$DWUNMETJQ"'([.[] | select(.step == "blocked")] | last | .reason // "") as $r | dwunmetids($r; $dw)' <<<"$lines" 2>/dev/null) || return 1
  [ -n "$unmet" ] && [ "$unmet" != '[]' ] || return 1
  dwgoneargs "$3" || return 1
  jq -e "${DWGONE[@]}" --argjson unmet "$unmet" --argjson dw "$dw" "$DWITEMS"'
    (.body // "") as $b | dwtexts as $t
    | ($dw == null or ($dw.doneWhen.items | type) != "number" or ($t | length) == $dw.doneWhen.items)
      and (($unmet - ($t | dwaccepted($b))) == [])' <<<"$3" >/dev/null 2>&1
}
