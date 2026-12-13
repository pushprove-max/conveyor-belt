# SPDX-License-Identifier: Apache-2.0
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
    jq -e '(.shots | length) < 8' "$f" >/dev/null || { plandie "Remove a screenshot before adding a ninth."; return; }
    planshotadd "$2" "$3" "$4" "$d"
    return
  fi
  path=$(jq -er --arg id "$3" '.shots[]? | select(.id == $id) | .path' "$f") || { plandie "Run plan shots list $2 to find the screenshot id."; return; }
  [[ $3 =~ ^[0-9a-f]{12}$ && ${path##*.} =~ ^(png|jpg|webp)$ && $path = "$d/$3.${path##*.}" ]] || return 1
  plansave "$2" '.shots |= map(select(.id != $id))' --arg id "$3" && rm -f "$path"
}
planshotadd() (
  local id=$1 name=$2 src=$3 d=$4 tmp sig ext shot path max=5242880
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
