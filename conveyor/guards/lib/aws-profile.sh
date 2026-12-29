#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Only literal assignments before a unique call can establish an inherited profile.
AWS_LIT='("[^"$`\]*"|'"'[^']*'"'|[A-Za-z0-9_./:=@%+,-]*)'
AWS_STMT_RE='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)='"$AWS_LIT"'[[:space:]]*(;|&&|'$'\n'')'
inherited_profile() {
  local prefix value
  PROFILE=''
  [[ $CMD == *"$AWS_SEG"* && ${CMD#*"$AWS_SEG"} != *"$AWS_SEG"* ]] || return
  prefix=${CMD%%"$AWS_SEG"*}
  value=${AWS_PROFILE-}
  while [[ $prefix =~ $AWS_STMT_RE ]]; do
    if [ "${BASH_REMATCH[2]}" = AWS_PROFILE ]; then
      [[ -n ${BASH_REMATCH[1]} || -n $value ]] || return
      value=${BASH_REMATCH[3]}
      case "$value" in \"*|\'*) value=${value:1:${#value}-2} ;; esac
    fi
    prefix=${prefix:${#BASH_REMATCH[0]}}
  done
  [[ $prefix =~ ^[[:space:]]*$ ]] && PROFILE=$value
}
AWS_PACK="$GUARD_ROOT/.conveyor/project.json"
AWS_FENCE=false
if [ -e "$AWS_PACK" ]; then
  AWS_FENCE=$(jq -s '
    if length != 1 or (.[0] | type != "object") then error("expected one project object")
    else .[0] | if has("guards") then .guards else {} end
    | if type != "object" then error("expected guards object")
      elif has("awsProfileFence") | not then false
      elif .awsProfileFence | type == "boolean" then .awsProfileFence
      else error("set guards.awsProfileFence to true or false") end end' "$AWS_PACK") || guard_refuse aws-settings
fi
[ "$AWS_FENCE" = true ] || return 0
for AWS_SEG in "${COMMAND_SEGS[@]}"; do
  AWS_SEG=${AWS_SEG:1}
  load_words "$AWS_SEG"
  unwrap aws "${WORDS[@]}"
  [ "${WRAP[0]##*/}" = aws ] || continue
  set -- "${WRAP[@]:1}"
  case "${1-}" in
    --version|help) continue ;;
    configure) [[ ${2-} == list-profiles || ${2-} == list ]] && continue ;;
    sso) [[ ${2-} == login ]] && continue ;;
  esac
  PROFILE=''
  if [ "${PREFIX[keep]}" = 1 ]; then
    if [[ -v PREFIX[profile] ]]; then PROFILE=${PREFIX[profile]}; else inherited_profile; fi
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --profile) PROFILE=${2-}; shift ;;
      --profile=*) PROFILE=${1#*=} ;;
      *) shift; continue ;;
    esac
    [[ $PROFILE =~ ^[A-Za-z0-9_.-]+$ ]] || break
    shift
  done
  [[ $PROFILE =~ ^[A-Za-z0-9_.-]+$ ]] && continue
  echo "BLOCKED: this project requires a named AWS profile.
Instead: add --profile <name> to the aws command or set AWS_PROFILE." >&2; guard_refuse aws-profile
done
return 0
