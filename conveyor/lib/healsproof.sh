# SPDX-License-Identifier: Apache-2.0
# healsproof <path> <before> <after>: the proof with no model that a change of the file <path> (its name gives its type)
# from the text in the file <before> to the text in the file <after> changed only comment or doc text, so a fix of a
# self-heals entry by a model may land with no review (issue 2973, step 2a). Exit 0 on a pass; exit 1 on a fail, with
# one line `<path>: <why>` on stdout. The rules, by the name's ending:
#   .sh .bash   Bash's parser prints each text as one function body (`declare -f`, healsproofsh()); the prints are
#               equal. A `#` line inside quoted text or a here-document is data, so a change of it fails.
#   .py         the syntax trees with docstrings blanked are equal (tools/healsproof.py).
#   .js .mjs    the acorn trees with positions removed are equal (tools/healsproof.mjs).
#   .ts .tsx    the TypeScript compiler's printer output with comments removed is equal (tools/healsproof.mjs).
#   .md         passes.
# Any other type fails, as does a text that does not parse. When either text's first line starts with `#!`, the two
# first lines must be equal, for every type. Run it in the project checkout: tools/healsproof.mjs finds acorn and
# typescript from the current folder's node_modules (an installed engine has none), and fails a .js or .ts change
# with no proof when neither it nor the engine's folder has them.
# healsproofsh <file>: the file's text as the body of one function, printed by `declare -f`, which leaves out comments.
# The text must parse alone first (`bash -n`): then the `}` added after it closes the function, and the eval only
# defines it, so nothing of the file runs. BASH_ENV is unset, as a non-interactive bash runs that file.
healsproofsh() {
  local why
  why=$(env -u BASH_ENV bash -O extglob -n "$1" 2>&1) || { echo "the text does not parse as shell: ${why%%$'\n'*}"; return 1; }
  # shellcheck disable=SC2016 # the eval and the $(< ...) are the inner bash's
  why=$(env -u BASH_ENV bash -O extglob -c 'eval "healsproofbody() {
$(< "$1")
}" && declare -f healsproofbody' healsproof "$1" 2>&1) || { echo "the text does not parse as shell: ${why%%$'\n'*}"; return 1; }
  printf '%s\n' "$why"
}

healsproof() {
  local path=$1 old=$2 new=$3 l1 l2 a b why rc
  [ -f "$old" ] && [ -f "$new" ] || { echo "$path: the text before or after the change cannot be read"; return 1; }
  l1=$(head -n 1 "$old") l2=$(head -n 1 "$new")
  if [[ $l1 == '#!'* || $l2 == '#!'* ]] && [ "$l1" != "$l2" ]; then echo "$path: the #! first line changed"; return 1; fi
  # Parsers discard comments that change what a tool checks. Compare only edited lines.
  why=$(diff -a -U0 "$old" "$new"); rc=$?
  [ "$rc" -le 1 ] || { echo "$path: could not compare tool comments"; return 1; }
  if tail -n +3 <<<"$why" | grep -Ei '^[+-].*(@ts-|eslint-|prettier-ignore|biome-ignore|(v8|c8|istanbul)[[:space:]]+ignore|shellcheck|noqa|type:[[:space:]]*ignore|lint-|gitleaks:allow|SPDX-)' >/dev/null; then
    echo "$path: a tool instruction changed"
    return 1
  fi
  case $path in
    *.md) return 0 ;;
    *.sh | *.bash)
      a=$(healsproofsh "$old") || { echo "$path: before: $a"; return 1; }
      b=$(healsproofsh "$new") || { echo "$path: after: $b"; return 1; }
      [ "$a" = "$b" ] || { echo "$path: the code differs, not only its comments (declare -f of the file as one function body)"; return 1; }
      return 0 ;;
    *.py) why=$(python3 "$CODE/tools/healsproof.py" "$old" "$new" 2>&1) ;;
    *.js | *.mjs | *.ts | *.tsx) why=$(node "$CODE/tools/healsproof.mjs" "${path##*.}" "$old" "$new" 2>&1) ;;
    *) echo "$path: no proof for a file of this type: only .sh, .bash, .py, .js, .mjs, .ts, .tsx and .md have one"; return 1 ;;
  esac
  rc=$?
  [ "$rc" = 0 ] && return 0
  echo "$path: ${why%%$'\n'*}"
  return 1
}
