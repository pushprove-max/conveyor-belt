# SPDX-License-Identifier: Apache-2.0
PLANSHOTBYTES=5242880 # the largest screenshot of a plan (planshotadd(), lanes/research-file --plan)
PLANSHOTCOUNT=8 # the most screenshots of a plan (planshotchange(), lanes/research-file --plan)
# Save references under the launch lock before the first prompt reads them.
planfirst() {
  local id=$1 message=$2
  shift 2
  while [ "$#" -gt 0 ]; do
    planshotchange add "$id" "$1" "$2" >/dev/null || return
    shift 2
  done
  plango "$id" "$message" "" seated
}
planshots() {
  case ${1-}:$# in
    add:4|list:2|remove:3) ;;
    *) plandie "Use plan shots add <id> <name> <file>, list <id> or remove <id> <shotId>."; return ;;
  esac
  planok "$2" || { plandie "$2 is no plan of this host."; return; }
  planlocked "$2" planshotchange "$@"
}
planshotchange() {
  local d=$PLANS/$2/attachments f=$PLANS/$2/plan.json path
  if [ "$1" = list ]; then jq -c '.shots // []' "$f"; return; fi
  planidle "$2" || return
  [[ ! -L $PLANS/$2 && ! -L $d ]] || { plandie "Cannot change screenshots through a link."; return; }
  if [ "$1" = add ]; then
    jq -e --argjson max "$PLANSHOTCOUNT" '(.shots | length) < $max' "$f" >/dev/null || { plandie "Remove a screenshot before adding a ninth."; return; }
    planshotadd "$2" "$3" "$4" "$d"
    return
  fi
  path=$(jq -er --arg id "$3" '.shots[]? | select(.id == $id) | .path' "$f") || { plandie "Run plan shots list $2 to find the screenshot id."; return; }
  planshotpath "$d" "$3" "$path" || return 1
  plansave "$2" '.shots |= map(select(.id != $id))' --arg id "$3" && rm -f "$path"
}
planshotpath() {
  [[ $2 =~ ^[0-9a-f]{12}$ && ${3##*.} =~ ^(png|jpg|webp)$ && $3 = "$1/$2.${3##*.}" ]]
}
# Check the staged files before publishing paths under the final plan folder.
planmoveshots() {
  local stage=$1 dst=$2 files shot base
  # Earlier moves left the previous project's directory in the stored path.
  files=$(jq -r '
    if has("shots") then .shots else [] end |
    if type != "array" then error("bad screenshot list") else .[] end |
    [.id, (.path | split("/") | last)] | @tsv
  ' "$stage/plan.json") || return 1
  [ -n "$files" ] || return 0
  while IFS=$'\t' read -r shot base; do
    planshotpath "$stage/attachments" "$shot" "$stage/attachments/$base" || return 1
    [[ -f $stage/attachments/$base && -r $stage/attachments/$base ]] || return 1
  done <<< "$files"
  PLANS=${stage%/*} planwrite "${stage##*/}" '.shots[].path |= ($dir + (split("/") | last))' --arg dir "$dst/attachments/"
}
planshotadd() (
  local id=$1 name=$2 src=$3 d=$4 tmp sig ext shot path max=$PLANSHOTBYTES
  [[ $src = /* ]] || src=$CALLED/$src
  [[ -f $src && -n $name ]] || { plandie "Give a screenshot name and a readable image file."; return; }
  umask 077
  mkdir -p "$d" && tmp=$(mktemp "$d/.shot.XXXXXXXX") || return 1
  trap 'rm -f "$tmp"' EXIT
  head -c "$((max + 1))" "$src" > "$tmp" || return 1
  (( $(wc -c < "$tmp") <= max )) || { plandie "Use a screenshot of at most $max bytes."; return; }
  sig=$(od -An -N12 -tx1 "$tmp" | tr -d ' \n') || return 1
  case $sig in
    89504e470d0a1a0a*) ext=png ;;
    ffd8ff*) ext=jpg ;;
    52494646????????57454250) ext=webp ;;
    *) plandie "Use a PNG, JPEG or WebP screenshot."; return ;;
  esac
  shot=$(plannewid) && [[ $shot =~ ^[0-9a-f]{12}$ ]] || return 1
  path=$d/$shot.$ext
  ln "$tmp" "$path" || return 1
  plansave "$id" '.shots += [{id: $shot, name: $name, path: $path}]' --arg shot "$shot" --arg name "$name" --arg path "$path" \
    || { rm -f "$path"; return 1; }
  echo "$shot"
)
# <plan.json> <fn> [arg ...]: call <fn> <state> <name> <path> <base> [arg ...] for each shot in plan.json.
# state is ok (regular non-symlink file with a safe basename), missing (no path or absent), or bad (anything else).
# Returns 1 if .shots cannot be read, or <fn>'s status if it fails.
planshoteach() {
  local pj=$1 fn=$2 shots name path base state rc
  shift 2
  shots=$(jq -ce '(.shots // []) | if type == "array" and all(objects) then . else error("bad shots") end' "$pj" 2>/dev/null) || return 1
  while IFS= read -r -d '' name && IFS= read -r -d '' path; do
    base=${path##*/}
    if [ -z "$path" ]; then
      state=missing
    elif [ -z "$base" ] || [ "$base" = . ] || [ "$base" = .. ] || [ -L "$path" ]; then
      state=bad
    elif [ ! -e "$path" ]; then
      state=missing
    elif [ -f "$path" ]; then
      state=ok
    else
      state=bad
    fi
    "$fn" "$state" "$name" "$path" "$base" "$@" || { rc=$?; return "$rc"; }
  done < <(jq -j '.[] | (.name // ""), "\u0000", (.path // ""), "\u0000"' <<<"$shots")
}
# <plan.json> <worktree>: copy each existing screenshot into <worktree>.rv/shots/ read-only for the session.
# Missing files are skipped here and named as missing by planprompt(). Echoes the reason and returns 1 on failure.
planshotcopy() {
  local pj=$1 wt=$2 rc=0
  if [ -e "$wt.rv" ] || [ -L "$wt.rv" ]; then
    chmod -R u+w "$wt.rv" 2>/dev/null || :
    rm -rf "$wt.rv" || { echo "the screenshot folder could not be cleared for the planner"; return 1; }
  fi
  mkdir -p "$wt.rv/shots" || { echo "the screenshot folder could not be made for the planner"; return 1; }
  planshoteach "$pj" planshotcopyone "$wt" || rc=$?
  if [ "$rc" = 1 ]; then
    echo "the screenshot list could not be read for the planner"
    return 1
  elif [ "$rc" != 0 ]; then
    return 1
  fi
  chmod -R a-w "$wt.rv/shots" 2>&1 || return 1
}
planshotcopyone() {
  local state=$1 name=$2 path=$3 base=$4 wt=$5
  case $state in
    missing) return 0 ;;
    ok) cp -- "$path" "$wt.rv/shots/$base" 2>/dev/null && return 0 ;;
  esac
  echo "the screenshot $name could not be copied for the planner"
  return 2
}
# <worktree>: remove a plan or plan-review worktree and its read-only .rv folder.
planwtdrop() {
  [ ! -e "$1" ] || tadrop "$1"
  if [ -e "$1.rv" ] || [ -L "$1.rv" ]; then
    chmod -R u+w "$1.rv" 2>/dev/null || :
    rm -rf "$1.rv"
  fi
}
