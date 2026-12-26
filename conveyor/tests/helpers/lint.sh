# SPDX-License-Identifier: Apache-2.0
# The case's main ($R, setup) with the stub linter $STUB/lint: it notes each run in $STUB/lint-args, one line `run`
# and its arguments, each after a space, and prints a finding for each line holding BAD (E1) or BIG (C901, with a
# column), in each file it is given or, given none, each tracked file; exit 1 with a finding, else 0. For the ratchet's
# cases: a line holding @size gives `C901 size <the file's line count>`, one holding @num `E3 line count <the same>`,
# one holding @use `E2 not defined` when no line of its file holds @def, and one holding the word in the top's
# .lintwords file (its config) `W1 <the word>`.
lintsetup() {
  setup '[]'
  lintstub
}
lintstub() {
  printf '%s\n' '{ printf run; [ $# = 0 ] || printf " %s" "$@"; echo; } >> "$STUB/lint-args"' \
    'if [ $# = 0 ]; then mapfile -t a < <(git ls-files); set -- "${a[@]}"; fi' 'r=0; w=$(cat .lintwords 2>/dev/null)' \
    'for f; do [ -f "$f" ] || continue; c=$(($(wc -l < "$f"))); d=$(grep -c @def "$f"); n=0; while IFS= read -r l; do n=$((n + 1))' \
    '  case $l in *BAD*) echo "$f:$n: E1 a bad word"; r=1 ;; *BIG*) echo "$f:$n:1: C901 too big"; r=1 ;;' \
    '    *@size*) echo "$f:$n: C901 size $c"; r=1 ;; *@num*) echo "$f:$n: E3 line count $c"; r=1 ;;' \
    '    *@use*) [ "$d" != 0 ] || { echo "$f:$n: E2 not defined"; r=1; } ;; *) [ -z "$w" ] || [[ $l != *"$w"* ]] || { echo "$f:$n: W1 $w"; r=1; } ;; esac' \
    'done < "$f"; done; exit $r' > "$STUB/lint" || fail "the stub linter"
}
# The pack's lint.commands set to <commands json>, where $L in a run is the stub linter's command.
lintcmds() { tune --arg l "bash $STUB/lint" --argjson c "$1" '.lint = {commands: ($c | map(if .run then .run |= gsub("\\$L"; $l) else . end))}'; }
# Main commits the <file> <content> pairs; card c7's worktree, $W, is made on that commit, with no change yet.
lintwt() {
  git -C "$R" add -f .conveyor/project.json || fail "main's pack"
  while [ $# -gt 1 ]; do mkdir -p "$(dirname "$R/$1")" && printf '%s\n' "$2" > "$R/$1" && git -C "$R" add -f "$1" || fail "main's $1"; shift 2; done
  W=$T/$CASE/cards/c7
  git -C "$R" commit -qm files && git -C "$R" worktree add -q --detach "$W" || fail "the card's worktree"
}
# <commands> run in a shell of the engine as conveyor.sh lint loads it, main being $R: output in $T/$CASE/out, exit in RC.
lintin() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/slots.sh" && . "$SRC/lib/prompts.sh" && . "$SRC/lib/push.sh" && . "$SRC/lib/lint.sh" || exit 9
    eval "$1" ) > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" != 9 ] || fail "the engine could not be loaded: $(cat "$T/$CASE/out")"
}
# The runs of the stub linter, in order, as $STUB/lint-args notes them.
lintargs() { cat "$STUB/lint-args" 2>/dev/null | paste -sd'|' -; }
