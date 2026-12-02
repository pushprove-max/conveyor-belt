#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the read-only agy session's search commands: the guard hook (agy/guard.mjs --readonly) lets through a
# screened search (rg, grep, find, ls, cb-ast run, read-only git) on the worktree and <worktree>.rv and refuses every
# other command; agyro() (lib/agy.sh) runs agy in its sandbox, with the plugin's bin/ on PATH when ast-grep is installed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The fixture: a git worktree $w with a.txt, a link link.txt to a file outside it and the folder $w.rv beside it.
agyrofx() {
  w=$T/$CASE/wt
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w.rv" && git init -q "$w" && echo two > "$w/a.txt" && echo s > "$T/$CASE/secret.txt" \
    && ln -s "$T/$CASE/secret.txt" "$w/link.txt" && echo d > "$w.rv/staged.diff" \
    && git -C "$w" add a.txt && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm a \
    || fail "the worktree fixture was not made"
}
# The guard's answer to one run_command call: <command line> [Cwd].
agyrun() {
  jq -cn --arg c "$1" --arg d "${2:-}" '{toolCall: {name: "run_command", args: ({CommandLine: $c} + if $d == "" then {} else {Cwd: $d} end)}}' \
    | node "$SRC/agy/guard.mjs" --readonly "$w" 2>/dev/null
}

# Bug: a read-only agy session (a review, a judge, a test action, an ask) could run no search command at all, so it
# could not search the code as a Claude review does (rg, git log, cb-ast); each of these is one read-only search in
# the worktree or <worktree>.rv.
t_agyrunallow() {
  local w c out
  agyrofx
  while IFS= read -r c; do
    out=$(agyrun "$c")
    [ "$out" = '{"decision":"auto_approve"}' ] || fail "guard --readonly $w, given run_command $c: not auto_approve: $out"
  done <<EOF
rg -n two
rg -e two -g '*.txt' a.txt
rg --glob='*.txt' two $w.rv/staged.diff
grep -rn two .
grep -A2 "two" a.txt
find . -name '*.txt' -type f
find $w.rv -maxdepth 1
ls -la
ls $w.rv
cb-ast run -p 'f(\$A)' -l js a.txt
git diff --cached --stat
git log --oneline -n 3 -- a.txt
git show HEAD:a.txt
git show HEAD~0
git status --short
git grep -n two HEAD -- a.txt
EOF
  # A search run in <worktree>.rv, its Cwd.
  out=$(agyrun 'rg d staged.diff' "$w.rv")
  [ "$out" = '{"decision":"auto_approve"}' ] || fail "guard --readonly $w, given run_command rg d staged.diff with Cwd $w.rv: not auto_approve: $out"
}

# Bug: a read-only agy session's command could write, run another command or read outside its folders: a chain, a
# pipe, a redirect, a substitution, a write flag, a flag that follows a link out, a path or Cwd outside the worktree
# and <worktree>.rv, a command that is no search, or git run where it finds another repository. Each line: the
# command, a tab, the words its refusal must hold, a tab and its Cwd (none: the worktree).
t_agyrundeny() {
  local w c why d out
  agyrofx
  while IFS=$'\t' read -r c why d; do
    out=$(agyrun "$c" "$d")
    grep -qF '"decision":"deny","reason":"conveyor: this session only reads: the tool run_command is refused for the command' <<<"$out" \
      && grep -qF -- "$why" <<<"$out" || fail "guard --readonly $w, given run_command $c (Cwd ${d:-none}): not refused with \"$why\": $out"
  done <<EOF
rg two && rm a.txt	chains or pipes commands (&)
rg two || true	chains or pipes commands (|)
rg two ; rm a.txt	chains or pipes commands (;)
rg two | sh	chains or pipes commands (|)
rg two > out.txt	it redirects (>)
rg two < /etc/hostname	it redirects (<)
rg \$(id)	it substitutes or expands (\$)
rg \`id\`	it substitutes or expands (\`)
rg "\$HOME"	it holds \$ inside
rg two *	it holds shell syntax (*)
ls ~	it holds shell syntax (~)
rg 'two	a quote is not closed
find . -exec cat a.txt	find's -exec is not one it knows
find . -delete	find's -delete is not one it knows
find . -name a -o -name b	find's -o is not one it knows
find . -fprint out.txt	find's -fprint is not one it knows
rg -i two	the flag -i (in -i) is not one it knows for rg
grep -in two a.txt	the flag -i (in -in) is not one it knows for grep
rg -o two	the flag -o (in -o) is not one it knows for rg
cb-ast run -i -p x -l js	the flag -i (in -i) is not one it knows for cb-ast run
cb-ast run -U -p x -l js	the flag -U (in -U) is not one it knows for cb-ast run
git diff --output=x.diff	the flag --output=x.diff is not one it knows for git diff
rg --pre=sh two	the flag --pre=sh is not one it knows for rg
rg -L two	the flag -L (in -L) is not one it knows for rg
grep -R two .	the flag -R (in -R) is not one it knows for grep
rg two /etc	the path /etc is not in
rg two ..	the path .. is not in
rg two link.txt	the path link.txt is not in
find / -name a	the path / is not in
find . -newer /etc/hostname	the path /etc/hostname is not in
git log -- ../x	the path ../x is not in
git show ../../etc	is neither a path in the folder nor a revision
ls	its folder / is not in	/
cat a.txt	cat is not a search command it knows
sed -i s/a/b/ a.txt	sed is not a search command it knows
cb-ast scan	cb-ast scan is not a search command it knows
git push	git push is not a read-only git command it knows
git -C /tmp log	git -C is not a read-only git command it knows
git log	git runs only in	$w.rv
FOO=1 rg two	FOO=1 is not a search command it knows
EOF
  # An empty command (read's IFS would drop an empty first field above).
  out=$(agyrun '')
  grep -qF 'run_command is refused for the command \"\": it is empty' <<<"$out" || fail "guard --readonly $w, given run_command with an empty CommandLine: not refused as empty: $out"
}

# Bug: agyro() ran a read-only agy session outside agy's sandbox, or without the plugin's bin/ (cb-ast) on its PATH
# though ast-grep is installed, so the search commands the guard lets through ran unsandboxed, or cb-ast was not
# found; with no ast-grep, bin/ was put on PATH all the same.
t_agyrosandbox() {
  local d=$T/$CASE b
  setup '[]'; b=$(cd "$SRC/.." && pwd -P)/bin
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > '$STUB/agy-args'; printf '%s\n' "\${PATH%%:*}" > '$STUB/agy-path'
EOF
  mkdir -p "$d/on/conveyor/board-venv/bin" "$d/off" "$d/wt" && chmod +x "$STUB/agy" || fail "the fixture was not made"
  printf '#!/bin/sh\necho 0.51.3\n' > "$d/on/conveyor/board-venv/bin/ast-grep"; chmod +x "$d/on/conveyor/board-venv/bin/ast-grep"
  for x in on off; do
    fx_in "(export XDG_DATA_HOME='$d/$x'; agyro '$d/wt' gem-1 '' --add-dir '$d/wt.rv' <<<prompt); echo \"rc=\$?\""
    grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(grep -A2 -x -- --model "$STUB/agy-args" | tr '\n' ' ')" = "--model gem-1 --sandbox " ] \
      && grep -qx -- "--add-dir" "$STUB/agy-args" || fail "agyro (ast-grep $x) did not run agy with --sandbox after its model: $(cat "$T/$CASE/run.out" "$STUB/agy-args")"
    if [ $x = on ]; then [ "$(cat "$STUB/agy-path")" = "$b" ] || fail "agyro with ast-grep installed did not put $b first on agy's PATH: $(cat "$STUB/agy-path")"
    else [ "$(cat "$STUB/agy-path")" != "$b" ] || fail "agyro with no ast-grep put $b first on agy's PATH"; fi
  done
}
