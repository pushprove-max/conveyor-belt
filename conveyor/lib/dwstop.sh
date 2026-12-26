# SPDX-License-Identifier: Apache-2.0
# session() exports the active numbers to the Stop hook, even when lint is off.
dwstopactive() { # <step> <seat>
  # Narrow builder fixes reuse the saved reply (checkedgate). DWFIX asks for a new one.
  if [[ -z ${issue:-} || ( $1 == fix && $2 == builder && -z ${REPLYFIX:-} ) ]]; then
    echo '[]'
  else
    reviewactive "$issue"
  fi
}

# The same section and line syntax as DONEWHEN. The gate still checks evidence and unmet items.
dwstopmissing() { # Stop payload on stdin
  local lib=${BASH_SOURCE[0]%/*} payload missing reply
  . "$lib/issueform.sh" && . "$lib/dwwhy.sh" && . "$lib/outsidehold.sh" || return 1
  payload=$(cat) || return 1
  missing=$(jq -r --argjson active "$CONVEYOR_DW_ACTIVE" "$DWSECT$DWLINE"'
    .last_assistant_message | select(. != null)
    | ($active - [sect(.; true) // [] | .[] | dwline | .n])
    | map("D\(.)") | join(", ")' <<<"$payload") || return 1
  [ -n "$missing" ] || return 0
  reply=$(jq -r '.last_assistant_message' <<<"$payload") || return 1
  case $(endline "$reply") in
    "ALREADY-DONE: "*[![:space:]]*|"NEEDS-OWNER: "*[![:space:]]*) return 0 ;;
  esac
  echo "$missing"
}
