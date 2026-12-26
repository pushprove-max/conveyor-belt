# SPDX-License-Identifier: Apache-2.0
# In a subshell of the card: the declarations, to load with `.`, of what the new folder's engine files load other than
# the old folder's do: the variables named in capitals (the engine's own; the rest are the shell's or a function's)
# and the functions. A top-level declare in an engine file needs -g, as this loads inside a function. <code folder> and <run folder>: codeload()'s, for the new folder. Each declaration is read with codedecl(), through a scratch file <t>, as a $(declare ...) forks the whole shell; <t> is made after each load and gone before the next, as a load that fails can exit the shell.
codediff() { # <old engine folder> <new engine folder> [<code folder>] [<run folder>]
  local n d t wd=$PWD sh='BASH.*|EPOCH.*|S?RANDOM|SECONDS|LINENO|PIPESTATUS|FUNCNAME|PWD|OLDPWD|OPTIND|OPTARG|PPID|UID|EUID|GROUPS|DIRSTACK|HISTCMD|SHLVL|COLUMNS|LINES|IFS'
  local -A snap=() # snap: the old folder's declarations; not `was`, card()'s string, which shellcheck takes for this array
  codeload "$1" >/dev/null 2>&1 && cd "$wd" && t=$(mktemp) || return 1 # both loads from the card's folder: records.sh moves into the main checkout, and paths.sh and records.sh read where they start
  for n in $(compgen -v | grep -xE '[A-Z][A-Z0-9_]*' | grep -vxE "$sh"); do codedecl -p "$n" "$t" 2>/dev/null; snap[v$n]=$d; done
  if [ "$1" != "$2" ]; then
    for n in $(compgen -A function); do codedecl -f "$n" "$t"; snap[f$n]=$d; done
  fi
  rm -f "$t"
  codeload "$2" "${3:-}" "${4:-}" >/dev/null 2>&1 && t=$(mktemp) || return 1
  for n in $(compgen -v | grep -xE '[A-Z][A-Z0-9_]*' | grep -vxE "$sh"); do
    codedecl -p "$n" "$t" 2>/dev/null && [ "$d" != "${snap[v$n]-}" ] && [[ ! $d =~ ^declare\ -[a-zA-Z]*r ]] || continue
    case $d in "declare -- "*) printf '%s\n' "declare -g ${d#declare -- }" ;; *) printf '%s\n' "declare -g${d#declare -}" ;; esac
  done
  if [ "$1" != "$2" ]; then
    for n in $(compgen -A function); do codedecl -f "$n" "$t"; [ "$d" = "${snap[f$n]-}" ] || printf '%s\n' "$d"; done
  fi
  rm -f "$t"
}
codedecl() { local s; declare "$1" "$2" > "$3"; s=$?; d=''; [ "$s" != 0 ] || IFS= read -r -d '' d < "$3"; while [[ $d == *$'\n' ]]; do d=${d%$'\n'}; done; return "$s"; } # <-p|-f> <name> <scratch file>: sets the caller's d to what $(declare <-p|-f> <name>) gives, with no process: declare writes to <scratch file>, read takes it back, and every newline at its end goes, as a command substitution drops them. Returns declare's status; on a failed one d is empty, as the substitution's output is (a scratch file it could not write holds the last name's). Its one local is in lower case, so a declare -p of an engine variable (capitals) sees the caller's.
