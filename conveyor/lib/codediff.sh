# SPDX-License-Identifier: Apache-2.0
# In a subshell of the card: the declarations, to load with `.`, of what the new folder's engine files load other than
# the old folder's do: the variables named in capitals (the engine's own; the rest are the shell's or a function's)
# and the functions. A top-level declare in an engine file needs -g, as this loads inside a function. <code folder> and <run folder>: codeload()'s, for the new folder. Variable declarations are read in one `declare -p` call with codevars() and all functions are read in one `declare -f` call with codefuncs(), through a scratch file <t>, as $(declare ...) forks the whole shell and per-name calls make tracing hooks rescan per name; <t> is made after each load and gone before the next, as a load that fails can exit the shell.
codediff() { # <old engine folder> <new engine folder> [<code folder>] [<run folder>]
  local n i t wd=$PWD
  local -A oldv=() newv=() snap=() # snap: the old folder's function declarations; not `was`, card()'s string, which shellcheck takes for this array
  local fns=() bodies=()
  codeload "$1" >/dev/null 2>&1 && cd "$wd" && t=$(mktemp) || return 1 # both loads from the card's folder: records.sh moves into the main checkout, and paths.sh and records.sh read where they start
  codevars "$t" oldv || { rm -f "$t"; return 1; }
  if [ "$1" != "$2" ]; then
    codefuncs "$t" fns bodies || { rm -f "$t"; return 1; }
    for i in "${!fns[@]}"; do snap[f${fns[i]}]=${bodies[i]}; done
  fi
  rm -f "$t"
  codeload "$2" "${3:-}" "${4:-}" >/dev/null 2>&1 && t=$(mktemp) || return 1
  codevars "$t" newv || { rm -f "$t"; return 1; }
  for n in "${!newv[@]}"; do
    [ "${newv[$n]}" != "${oldv[$n]-}" ] && [[ ! ${newv[$n]} =~ ^declare\ -[a-zA-Z]*r ]] || continue
    case ${newv[$n]} in "declare -- "*) printf '%s\n' "declare -g ${newv[$n]#declare -- }" ;; *) printf '%s\n' "declare -g${newv[$n]#declare -}" ;; esac
  done
  if [ "$1" != "$2" ]; then
    codefuncs "$t" fns bodies || { rm -f "$t"; return 1; }
    for i in "${!fns[@]}"; do [ "${bodies[i]}" = "${snap[f${fns[i]}]-}" ] || printf '%s\n' "${bodies[i]}"; done
  fi
  rm -f "$t"
}
# Reads every uppercase shell variable (excluding shell builtins) in one `declare -p` call, separated by a temporary
# marker variable printed first so awk uses this bash version's exact formatting. Fails if the split count does not
# match the variable list. Lowercase locals keep engine variables visible.
codevars() { # <scratch file> <assoc array name>
  local cv_sep=__cv_sep_${BASHPID}_${RANDOM}_${RANDOM} cv_n cv_i cv_args=() cv_ns=() cv_bs=()
  local cv_sh='BASH.*|EPOCH.*|S?RANDOM|SECONDS|LINENO|PIPESTATUS|FUNCNAME|PWD|OLDPWD|OPTIND|OPTARG|PPID|UID|EUID|GROUPS|DIRSTACK|HISTCMD|SHLVL|COLUMNS|LINES|IFS'
  local -n cv_out=$2
  cv_out=()
  mapfile -t cv_ns < <(compgen -v | grep -xE '[A-Z][A-Z0-9_]*' | grep -vxE "$cv_sh")
  [ "${#cv_ns[@]}" -gt 0 ] || return 0
  while declare -p "$cv_sep" >/dev/null 2>&1; do cv_sep+="_$RANDOM"; done
  local -- "$cv_sep=$cv_sep"
  for cv_n in "${cv_ns[@]}"; do cv_args+=("$cv_n" "$cv_sep"); done
  : > "$1" || { unset "$cv_sep"; return 1; }
  declare -p "$cv_sep" "${cv_args[@]}" > "$1" 2>/dev/null || :
  unset "$cv_sep"
  [ -s "$1" ] || return 1
  mapfile -d '' -t cv_bs < <(awk '
    NR == 1 { m = $0; next }
    $0 == m { printf "%s%c", buf, 0; buf = ""; n = 0; next }
    { buf = (n++ ? buf "\n" : "") $0 }
    END { if (n > 0) exit 2 }
  ' "$1")
  [ "${#cv_bs[@]}" = "${#cv_ns[@]}" ] || return 1
  for cv_i in "${!cv_ns[@]}"; do
    [ -z "${cv_bs[cv_i]}" ] || cv_out[${cv_ns[cv_i]}]=${cv_bs[cv_i]}
  done
}
# Reads every defined function in one `declare -f` call, separated by a temporary marker function printed first so awk
# uses this bash version's exact formatting. Fails if the split count does not match the function list.
codefuncs() { # <scratch file> <names array> <bodies array>
  local cf_sep=__cv_sep_${BASHPID}_${RANDOM}_${RANDOM} cf_n cf_args=()
  local -n cf_ns=$2 cf_bs=$3
  mapfile -t cf_ns < <(compgen -A function)
  cf_bs=()
  [ "${#cf_ns[@]}" -gt 0 ] || return 0
  while declare -F "$cf_sep" >/dev/null; do cf_sep+="_$RANDOM"; done
  eval "$cf_sep() { : \"$cf_sep\"; }"
  for cf_n in "${cf_ns[@]}"; do cf_args+=("$cf_n" "$cf_sep"); done
  if ! declare -f "$cf_sep" "${cf_args[@]}" > "$1"; then
    unset -f "$cf_sep"
    return 1
  fi
  unset -f "$cf_sep"
  mapfile -d '' -t cf_bs < <(awk '
    NR == 1 { m1 = $0; next }
    NR == 2 { m2 = $0; next }
    NR == 3 { m3 = $0; next }
    NR == 4 { m4 = $0; next }
    {
      if ($0 == m1) {
        r2 = getline l2
        if (r2 > 0 && l2 == m2) {
          r3 = getline l3
          if (r3 > 0 && l3 == m3) {
            r4 = getline l4
            if (r4 > 0 && l4 == m4) {
              printf "%s%c", buf, 0
              buf = ""; n = 0; next
            }
            buf = (n++ ? buf "\n" : "") $0 "\n" l2 "\n" l3 (r4 > 0 ? "\n" l4 : ""); next
          }
          buf = (n++ ? buf "\n" : "") $0 "\n" l2 (r3 > 0 ? "\n" l3 : ""); next
        }
        buf = (n++ ? buf "\n" : "") $0 (r2 > 0 ? "\n" l2 : ""); next
      }
      buf = (n++ ? buf "\n" : "") $0
    }
  ' "$1")
  [ "${#cf_bs[@]}" = "${#cf_ns[@]}" ]
}
