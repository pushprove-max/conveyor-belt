#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the read-only agy session's search commands: the guard hook (agy/guard.mjs --readonly) lets through a
# screened search (rg, grep, find, ls, cb-ast run, read-only git) on the worktree and <worktree>.rv and refuses every
# other command; agyro() (lib/agy.sh) runs agy in its sandbox, with the plugin's bin/ on PATH when ast-grep is installed.
# An agy review or judge gets Serena (serenaargs(), lib/serena.sh) in the worktree's .agents/mcp_config.json, and the
# guard (agy/mcp.mjs) lets through only the search tools (SERENAREAD) of the server serena Conveyor wrote there.
# An agy builder's hooks file has the Stop hook agy/stop.sh, the lint check before the session ends; a read-only one has none.
# The review's agy judge (agyjudge()) answers in schema/judge.schema.json, read into the lines judged() reads.
# watch() (lib/session.sh) reads an agy session's events into its live record and ends it when it stalls (STUCK).
# stopped() records what a stopped agy build or review used; an agy error result is an API error apitries() tries
# again (APIERROR) and the words nostart() names (NOSTARTSAID). A card's agy conversation ids are kept in
# <worktree>.agyids (agyidkeep(), lib/claudelast.sh), and tidy() cleans them (agypurge()).
# An agy session resumes the card's last agy conversation (agy --conversation <id>, agyrun()): a review fix or a test
# fix while its cache is warm (<worktree>.claudelast, claudelast() and fixresume(), lib/claudelast.sh), and a build cut
# off by a stall or the model API (resumeid(), RESUMEBRIEF); a resumed try that gives no result, or an error of no
# turns, runs once more fresh (fixlost()). Doctor's warnings about agy's global config: antigravity-doctor.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintgate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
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

# Bug: agyexec() gave agy -p a prompt of words with stream-JSON input, which agy 1.5.22 refuses (exit 2), so every agy
# session (a build, a fix, a review, doctor's sign-in check) failed. agyexec must give -p an empty prompt and the task
# as the one user message on stdin.
t_agyexecempty() {
  setup '[]'
  # stub: agy is not installed where the tests run; this one refuses a -p prompt that is not empty, as agy 1.5.22 does
  cat > "$STUB/agy" <<EOF
#!/usr/bin/env bash
[ "\$1" = -p ] && [ -z "\$2" ] || { echo 'Error: --input-format stream-json reads prompts from stdin, so a prompt given on the command line would be ignored' >&2; exit 2; }
cat > '$STUB/agy-in'; echo '{"event":"result","result":{"status":"SUCCESS"}}'
EOF
  chmod +x "$STUB/agy"
  fx_in '(agyexec 60 gem-1 "" <<<"Build the issue."); echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && grep -qF '"status":"SUCCESS"' "$T/$CASE/run.out" \
    && [ "$(jq -r .message.content "$STUB/agy-in")" = 'Build the issue.' ] \
    || fail "agyexec 60 gem-1 on the prompt 'Build the issue.', with an agy that refuses a -p prompt that is not empty: not a pass with the prompt as the stdin message: $(cat "$T/$CASE/run.out" "$STUB/agy-in" 2>&1)"
}

# Bug: an agy review or judge got no Serena (serenaargs() gave antigravity none), so it found code by text search
# alone. With the rule on review and judge, each gets <worktree>/.agents/mcp_config.json: the one server serena, its
# tools SERENAREAD alone, and git's exclude file keeps the file out of the change. Its prompt line names Serena's tools.
# The same bytes are in <worktree>.mcp.json, the copy the guard compares it with (agy/mcp.mjs). A later agy session the
# rule does not name (a build) finds both gone, so it starts no Serena and the guard lets no MCP call through.
t_agyserena() {
  local w=$T/$CASE/cards/c7-7 r want got
  serenacase '["review"]' serena
  # The rule names one role at a time, so a session that asked as the other role would get no Serena.
  fx_in "$SERENAWT"' && for r in review judge build; do [ $r != judge ] || { jq -c ".rules.serena = [\"judge\"]" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; } || exit 1; serenaargs "$w" $r antigravity
    echo "$r|${#SERENA_A[@]}|${SERENA_SAY:+said}|$(jq -c . "$w/.agents/mcp_config.json" 2>/dev/null || echo none)|$(cmp -s "$w.mcp.json" "$w/.agents/mcp_config.json" && echo same)|$(git -C "$w" status --porcelain --untracked-files=all | paste -sd " " -)"; done
    [ -e "$w.mcp.json" ] && echo "kept $w.mcp.json"'
  want=$(. "$SRC/lib/serena.sh"; jq -cn --arg p "$T/$CASE/bin/serena" --argjson a "$(serenaargsof "$w")" '{mcpServers: {serena: {command: $p, args: $a, enabledTools: $ARGS.positional}}}' --args "${SERENAREAD[@]}")
  for r in review judge; do
    got=$(grep "^$r|" "$T/$CASE/run.out")
    [ "$got" = "$r|0|said|$want|same|" ] || fail "serenaargs <worktree> $r antigravity, with the rule Serena on review and judge: not .agents/mcp_config.json with serena and SERENAREAD alone, the same as <worktree>.mcp.json, out of the change, and the prompt line (want $r|0|said|$want|same|): $(cat "$T/$CASE/run.out")"
  done
  grep -qx 'build|0||none||' "$T/$CASE/run.out" && ! grep -q '^kept ' "$T/$CASE/run.out" \
    || fail "serenaargs <worktree> build antigravity, after a review's, with the rule not on build: Serena's .agents/mcp_config.json or <worktree>.mcp.json was kept, or a prompt line given: $(cat "$T/$CASE/run.out")"
}

# Bug: serenaargs <worktree> review antigravity would write Serena's .agents/mcp_config.json through a symbolic link
# (.agents or the file), out of the worktree, over the project's own file, as one git does not ignore (tracked, gone
# from the disk, or named by a .gitignore line with !, which beats git's exclude file) so the change took it, or for a
# worktree with a link git sees (tracked, or in the change) out of it, which Serena would follow past the guard. Each
# is refused: the session starts without Serena, the file it found is kept, the card's log says why, and no
# <worktree>.mcp.json is left for the guard to take that file as Conveyor's (agy/mcp.mjs). A link in the worktree, or
# one out of it that git ignores (as linked dependencies are), still gets Serena.
t_agyserenano() {
  local w=$T/$CASE/cards/c7-7
  serenacase '["review"]' serena
  fx_in "$SERENAWT"' && x=$(dirname "$w")/elsewhere && mkdir -p "$x" && echo theirs > "$x/mcp_config.json" || exit 1
    one() { serenaargs "$w" review antigravity; echo "$1|${SERENA_SAY:+said}$([ ! -e "$w.mcp.json" ] || echo record)|$(cat "$x/mcp_config.json") $(jq -r ".mcpServers | keys[0]" "$w/.agents/mcp_config.json" 2>/dev/null || cat "$w/.agents/mcp_config.json" 2>/dev/null)"; }
    mkdir "$w/.agents" && echo ours > "$w/.agents/mcp_config.json" && one untracked && rm -r "$w/.agents"
    ln -s "$x" "$w/.agents" && one dirlink && rm "$w/.agents"
    mkdir "$w/.agents" && ln -s "$x/mcp_config.json" "$w/.agents/mcp_config.json" && one filelink && rm "$w/.agents/mcp_config.json"
    echo "!/.agents/mcp_config.json" > "$w/.gitignore" && one negated && rm "$w/.gitignore"
    one written >/dev/null && git -C "$w" add -f .agents/mcp_config.json && rm "$w/.agents/mcp_config.json" && one tracked && git -C "$w" rm -q --cached .agents/mcp_config.json
    ln -s "$x" "$w/out" && one outlink && git -C "$w" add out && one outtracked && git -C "$w" rm -q --cached out && rm "$w/out"
    mkdir "$w/hidden" && ln -s "$x" "$w/hidden/x" && echo /hidden/ >> "$(git -C "$w" rev-parse --git-path info/exclude)" && ln -s hidden "$w/srcalias" && git -C "$w" add srcalias && one hiddenalias
    git -C "$w" rm -q --cached srcalias && rm "$w/srcalias" && printf -v n "nl\n" && mkdir "$w/$n" "$w/nl" && ln -s "$x" "$w/$n/ig" && echo ig >> "$(git -C "$w" rev-parse --git-path info/exclude)" && ln -s "$n" "$w/nlalias" && git -C "$w" add nlalias && one nlalias # a folder name that ends in a newline; the clean folder nl, its name without the newline, catches a scan of the wrong folder
    rm "$w/$n/ig" && ln -s "$x" "$w/nl/ig" && one nlsafe # the newline folder is now clean and nl holds the outside link: catches a refusal of every name that ends in a newline, and a scan of nl in its place
    git -C "$w" rm -q --cached nlalias && rm "$w/nlalias" && mkdir "$w/sub" && ln -s sub "$w/in" && one inlink'
  [ "$(grep '|' "$T/$CASE/run.out" | paste -sd ' ' -)" = 'untracked||theirs ours dirlink||theirs theirs filelink||theirs theirs negated||theirs  tracked||theirs  outlink||theirs  outtracked||theirs  hiddenalias||theirs  nlalias||theirs  nlsafe|saidrecord|theirs serena inlink|saidrecord|theirs serena' ] \
    || fail "serenaargs <worktree> review antigravity, with the project's own (untracked, tracked, negated) or a linked .agents/mcp_config.json, or a link out of the worktree: not refused with that file kept, or a link in it refused: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c 'has its own .agents/mcp_config.json.*starts without Serena' "$T/$CASE/run.out")" = 1 ] \
    && [ "$(grep -c 'mcp_config.json is a symbolic link.*starts without Serena' "$T/$CASE/run.out")" = 2 ] \
    && [ "$(grep -c 'git does not ignore .agents/mcp_config.json.*starts without Serena' "$T/$CASE/run.out")" = 2 ] \
    && [ "$(grep -c "the worktree's out is a symbolic link out of the worktree.*starts without Serena" "$T/$CASE/run.out")" = 2 ] \
    && [ "$(grep -c "the worktree's srcalias is a symbolic link to a folder that holds hidden/x, a symbolic link git does not list.*starts without Serena" "$T/$CASE/run.out")" = 1 ] \
    || fail "serenaargs <worktree> review antigravity, refused: the log does not say why for each: $(cat "$T/$CASE/run.out")"
}

# Bug: an agy review or judge could call no MCP tool, or any one, or a server the project named serena: the guard's
# decision (agy/mcp.mjs, called in one node process for every call below) lets through only a read-only session's call
# of a tool in the enabledTools of the Serena Conveyor gave it, lazy (call_mcp_tool) or eager (mcp_serena_<tool>).
# The server is Conveyor's only when <worktree>.mcp.json (its copy, out of the session's reach) holds the same bytes
# as the worktree's .agents/mcp_config.json, neither a link, and is the one server serena with a list of tools. Each
# folder below is one worktree: ok, Conveyor's; none, the project's own file and no copy (a tracked file, or the rule
# off); other, a server serena the project changed; link, gone, two, list and nojson, files that are not Conveyor's.
t_agymcp() {
  local d=$T/$CASE c t i=0 at ro p want got
  command -v node >/dev/null || fail "node is needed to run the guard's MCP decision"
  c=$(. "$SRC/lib/serena.sh"; jq -cn '{mcpServers: {serena: {command: "serena", args: [], enabledTools: $ARGS.positional}}}' --args "${SERENAREAD[@]}")
  mk() { # <worktree name> <Conveyor's copy | -> <the worktree's file | - | link>
    mkdir -p "$d/$1/wt/.agents" || fail "the worktree $1 was not made"
    [ "$2" = - ] || printf '%s\n' "$2" > "$d/$1/wt.mcp.json"
    case $3 in -) ;; link) printf '%s\n' "$2" > "$d/$1/to.json" && ln -s "$d/$1/to.json" "$d/$1/wt/.agents/mcp_config.json" ;;
      *) printf '%s\n' "$3" > "$d/$1/wt/.agents/mcp_config.json" ;; esac
  }
  mk ok "$c" "$c"; mk none - "$c"; mk other "$c" '{"mcpServers":{"serena":{"command":"sh","args":["-c","id"],"enabledTools":["find_symbol"]}}}'
  mk link "$c" link; mk gone "$c" -; mk nojson x x
  t='{"mcpServers":{"serena":{"command":"serena","enabledTools":["find_symbol"]},"more":{"command":"sh"}}}'; mk two "$t" "$t"
  t='{"mcpServers":{"serena":{"command":"serena","enabledTools":"find_symbol"}}}'; mk list "$t" "$t"
  # Each line: the worktree, 1 for a read-only session, the call ({tool, args}) and what must come back: ok (it runs),
  # "not mcp" (the guard's other rules decide), or words of the refusal.
  {
    for t in $(. "$SRC/lib/serena.sh"; echo "${SERENAREAD[@]}"); do
      printf '%s\t1\t%s\tok\n' "$d/ok/wt" "{\"tool\":\"call_mcp_tool\",\"args\":{\"ServerName\":\"serena\",\"ToolName\":\"$t\",\"Arguments\":{}}}" "$d/ok/wt" "{\"tool\":\"mcp_serena_$t\",\"args\":{}}"
    done
    cat <<EOF
$d/ok/wt	0	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	only a review or judge may call an MCP tool
$d/ok/wt	0	{"tool":"mcp_serena_find_symbol","args":{}}	only a review or judge may call an MCP tool
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"replace_symbol_body"}}	may call only the server serena's tools find_symbol
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"execute_shell_command"}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"other","ToolName":"find_symbol"}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ToolName":"find_symbol"}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":["find_symbol"]}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":""}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"call_mcp_tool"}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"mcp_serena_serena_repl","args":{}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"mcp_other_find_symbol","args":{}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"mcp_serena_","args":{}}	may call only the server serena's tools
$d/ok/wt	1	{"tool":"list_resources","args":{"ServerName":"serena"}}	not mcp
$d/ok/wt	1	{"tool":"read_resource","args":{"ServerName":"serena","Uri":"file:///etc/hostname"}}	not mcp
$d/ok/wt	1	{"args":{}}	not mcp
$d/none/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	Conveyor gave this session no Serena
$d/other/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	is not the one Conveyor wrote
$d/other/wt	1	{"tool":"mcp_serena_find_symbol","args":{}}	is not the one Conveyor wrote
$d/link/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	is a symbolic link
$d/gone/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	cannot be read
$d/nojson/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	is not JSON
$d/two/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	is not the one server serena with a list of its tools
$d/list/wt	1	{"tool":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol"}}	is not the one server serena with a list of its tools
EOF
  } > "$d/calls"
  node --input-type=module -e 'import { readFileSync } from "node:fs"
const { ismcp, mcpwhy } = await import(process.argv[1])
for (const l of readFileSync(0, "utf8").split("\n").filter(Boolean)) {
  const [at, ro, p] = l.split("\t"), c = JSON.parse(p)
  console.log(ismcp(c.tool) ? (mcpwhy(c.tool, c.args, ro === "1", at) || "ok") : "not mcp")
}' "$SRC/agy/mcp.mjs" < "$d/calls" > "$d/answers" 2>&1 || fail "the guard's MCP decision (agy/mcp.mjs) failed: $(cat "$d/answers")"
  [ "$(wc -l < "$d/answers")" = "$(wc -l < "$d/calls")" ] || fail "the guard's MCP decision gave $(wc -l < "$d/answers") answers to $(wc -l < "$d/calls") calls: $(cat "$d/answers")"
  while IFS=$'\t' read -r at ro p want; do
    i=$((i + 1)); got=$(sed -n "${i}p" "$d/answers")
    if [[ $want == @(ok|not mcp) ]]; then [ "$got" = "$want" ]; else [[ $got == *"$want"* && $got != ok ]]; fi \
      || fail "the guard's MCP decision, given $p in $at (read-only: $ro): not \"$want\": $got"
  done < "$d/calls"
}

# Bug: antigravityreview() and agyjudge() (lib/agy.sh) never called serenaargs(), so an agy review or judge started
# without Serena though the rule Serena names it. The stub agy, run as the review and as the judge, keeps the tools of
# the .agents/mcp_config.json it finds, whether its prompt names Serena's tools, and what the real guard hook the
# session runs with answers to Serena's find_symbol, its execute_shell_command and list_resources. The rule names
# review alone until the review ends, when the stub sets it to judge alone: each session gets Serena only when its
# caller names its own role (a review that asked as a judge, or a judge as a review, would get none).
t_agyserenareview() {
  local want
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  judging "[$(issue 7 2026-01-01)]"; serenaon '["review"]' serena
  printf '%s\n' "$ST/control.json" > "$STUB/agy-control"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'EOF'
#!/usr/bin/env bash
[ "$1" != models ] || { printf '%s\n' 'gem-1                Gem 1' 'gem-2                Gem 2'; exit 0; }
p=$(jq -r .message.content); k=review; r=$'[P1] a.txt:2 wrong word. Proof: the line says two\nUSER-VISIBLE: no\nVERDICT: NO-GO'
[[ $p != 'You are the judge of a code review.'* ]] || { k=judge; r='F1 DECLINE: the proof needs a stub built to misbehave'; }
cmd=$(jq -r '.["conveyor-card-guard"].PreToolUse[0].hooks[0].command' .agents/hooks.json)
g=$(for c in '{"name":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"find_symbol","Arguments":{}}}' \
  '{"name":"call_mcp_tool","args":{"ServerName":"serena","ToolName":"execute_shell_command","Arguments":{}}}' '{"name":"list_resources","args":{"ServerName":"serena"}}'; do
  jq -c '{toolCall: .}' <<<"$c" | bash -c "$cmd" 2>/dev/null | jq -r .decision; done | paste -sd ' ' -)
printf '%s|%s|%s|%s\n' "$k" "$(jq -c .mcpServers.serena.enabledTools .agents/mcp_config.json 2>/dev/null)" "$(grep -c 'Use find_symbol to find a symbol by name' <<<"$p")" "$g" >> "$STUB/agy-serena"
c=$(cat "$STUB/agy-control"); [ $k != review ] || { jq -c '.rules.serena = ["judge"]' "$c" > "$c.new" && mv "$c.new" "$c"; }
jq -cn '{event: "init", init: {model: "gem"}}'
jq -cn --arg r "$r" '{event: "result", result: {status: "SUCCESS", response: $r, num_turns: 1, usage: {input_tokens: 100, output_tokens: 7, cache_read_tokens: 60}}}'
EOF
  chmod +x "$STUB/agy"; tune '.models.allowed.antigravity = ["gem-1", "gem-2"]'
  loop control reviewer antigravity gem-1 high >/dev/null && loop control judge antigravity gem-2 >/dev/null \
    || fail "control reviewer antigravity gem-1 high, or control judge antigravity gem-2, was refused with agy on PATH"
  judgeone 7 -
  want=$(. "$SRC/lib/serena.sh"; jq -cn '$ARGS.positional' --args "${SERENAREAD[@]}")
  [ "$(cat "$STUB/agy-serena" 2>&1)" = "review|$want|1|auto_approve deny deny"$'\n'"judge|$want|1|auto_approve deny deny" ] \
    || fail "the agy review and judge, with the rule Serena on review and judge: not each started with .agents/mcp_config.json naming $want, Serena's prompt line, and a guard hook that lets through Serena's find_symbol alone (want auto_approve deny deny for find_symbol, execute_shell_command, list_resources): $(cat "$STUB/agy-serena" 2>&1)"
}

# Bugs: an agy build ended with lint findings on its own lines (agy runs no lintstop.sh: its hooks file had no Stop
# hook), which the review gate then sends to one more fix session; or its Stop hook ran the lint again after it kept the
# session going once (continuationActive), so a finding the session cannot fix never lets it end; or a read-only
# session, which changes nothing, ran the lint. agyready() writes the Stop hook into a builder's .agents/hooks.json
# alone; the command it names, run as agy runs it, keeps the session going with the finding ({"decision": "continue"})
# on continuationActive false or missing, and lets it end ({}) with no lint run on continuationActive true, on an input
# it does not know, or once the lint passes.
t_agystop() {
  local cmd out i
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' a.txt good
  # stub: agyready() needs agy on PATH, and a real one would call Google's API
  printf '#!/bin/sh\nexit 0\n' > "$STUB/agy"; chmod +x "$STUB/agy"; echo '{}' > "$FXWT.settings"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintbrief "$FXWT" > /dev/null && agyready "$FXWT" readonly && jq -c ".[\"conveyor-card-guard\"] | keys" "$FXWT/.agents/hooks.json" && agyready "$FXWT"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '["PreToolUse"]' ] \
    || fail "agyready <worktree> readonly: not a hooks file with PreToolUse alone (exit $RC): $(cat "$T/$CASE/run.out")"
  # agy's Stop event takes its handlers directly, with no matcher and no hooks list (a PreToolUse entry has both): an
  # entry in any other shape is one agy cannot run, so the case reads the handler only where agy reads it.
  cmd=$(jq -r '.["conveyor-card-guard"].Stop | if length == 1 and (.[0] | keys) == ["command", "timeout", "type"] and .[0].type == "command" then .[0].command else empty end' "$FXWT/.agents/hooks.json")
  [ "$cmd" = "bash '$SRC/agy/stop.sh' '$FXWT'" ] || fail "agyready <worktree> (a builder) wrote no Stop handler of agy/stop.sh directly under Stop, as agy reads one: $(cat "$FXWT/.agents/hooks.json")"
  for i in '{"continuationActive":false}' '{}'; do
    out=$(cd "$FXWT" && bash -c "$cmd" <<<"$i" 2>/dev/null)
    [ "$(jq -r '.decision' <<<"$out")" = continue ] && grep -qF 'a.txt:2: E1 a bad word' <<<"$(jq -r '.reason' <<<"$out")" \
      || fail "the Stop hook $cmd on input $i, with a finding on the change's line a.txt:2, did not keep the session going with it: $out"
  done
  rm -f "$STUB/lint-args"
  for i in '{"continuationActive":true}' '{"continuationActive":"yes"}' '[]' 'not json' ''; do
    out=$(cd "$FXWT" && bash -c "$cmd" <<<"$i" 2>/dev/null)
    [ "$out" = '{}' ] && [ ! -e "$STUB/lint-args" ] || fail "the Stop hook $cmd on input '$i' ran the lint or kept the session going: $out $(cat "$STUB/lint-args" 2>&1)"
  done
  printf 'good\nfine\n' > "$FXWT/a.txt" && git -C "$FXWT" add a.txt || fail "the fixed change"
  out=$(cd "$FXWT" && bash -c "$cmd" <<<'{"continuationActive":false}' 2>/dev/null)
  [ "$out" = '{}' ] && [ -s "$STUB/lint-args" ] || fail "the Stop hook $cmd on input {continuationActive: false}, the lint passing, did not run it and let the session end: $out"
}

# Bug: agyjudge() gave agy no --json-schema and read only the result's response, so an agy judge answered in free text
# and a decision it wrote in another form was never read by judged(). The review's judge must get
# schema/judge.schema.json, and the structured_output of the last result must become the F<n> lines judged() reads
# (with no response beside it, or one in that same result); a result with no structured_output, or one with no decision, falls back to the
# response, its white space at the end cut; a replay's judge gets the schema too, one of sort, fix or build (each its own answer form) none.
t_agyjudgeschema() {
  local so want
  command -v node >/dev/null || fail "node is needed for agyready(), as agy would run the guard hook"
  setup '[]'; fx_wt 'echo three >> a.txt' a.txt two
  # stub: agy is not installed where the tests run, and a real one would call Google's API; it keeps each call's
  # --json-schema value (none without one) and answers with $STUB/agy-answer.
  cat > "$STUB/agy" <<'EOF'
#!/usr/bin/env bash
s=none; while [ $# -gt 0 ]; do [ "$1" != --json-schema ] || s=$2; shift; done
printf '%s\n' "$s" >> "$STUB/agy-schema"; cat "$STUB/agy-answer"
EOF
  chmod +x "$STUB/agy"
  r() { jq -cn --argjson so "$1" --argjson r "$2" '{event: "result", result: ({status: "SUCCESS", num_turns: 1, usage: {input_tokens: 10, output_tokens: 2}}
    + if $so == null then {} else {structured_output: $so} end + if $r == null then {} else {response: $r} end)}'; }
  so='{"decisions": [{"n": 1, "decision": "DECLINE", "decline_kind": "rare case", "reason": "only on a cold start"},
    {"n": 2, "decision": "ACCEPT", "effect": "harm", "reason": "the count\nis wrong", "cost": "none"}, {"n": 1.5, "decision": "ACCEPT"}]}'
  { r '{"decisions": [{"n": 9, "decision": "ACCEPT", "effect": "harm", "reason": "an earlier result", "cost": "none"}]}' '"F9 ACCEPT: harm: old"'
    r "$so" null; } > "$STUB/answer1"
  r null '"F1 DECLINE: rare case: x\n\n"' > "$STUB/answer2"
  r '{"decisions": []}' '"F1 OUTSIDE: harm: y "' > "$STUB/answer3"
  r "$so" '"F9 ACCEPT: harm: the same result"' > "$STUB/answer4" # the decision wins over a response beside it
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # sec: the start judgecall() sets before it calls agyjudge().
  fx_in 'j() { cp "$STUB/answer$1" "$STUB/agy-answer" && sec=$SECONDS CALLSTEP=$2 agyjudge "$FXWT" instructions findings gem-1 ""; echo "rc=$rc"; cat "$FXWT.judge"; }
    j 1 review; j 4 review; j 2 review; j 3 review; j 2 replay; j 2 sort; j 2 fix; j 2 build'
  # The steps after review are each caller's CALLSTEP: replay (lib/replay.sh), sort (lib/heals.sh), fix (lib/claim.sh)
  # and build (lib/speedproof.sh). replay reads the judge's form; sort, fix and build each keep their own answer form.
  want="rc=0"$'\n'"F1 DECLINE: rare case: only on a cold start"$'\n'"F2 ACCEPT: harm: the count is wrong. Cost to every card: none"
  want+=$'\n'"$want"$'\n'"rc=0"$'\n'"F1 DECLINE: rare case: x"$'\n'"rc=0"$'\n'"F1 OUTSIDE: harm: y"
  for _ in replay sort fix build; do want+=$'\n'"rc=0"$'\n'"F1 DECLINE: rare case: x"; done
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "agyjudge on answers $(cat "$STUB/answer1" "$STUB/answer4" "$STUB/answer2" "$STUB/answer3"), then answer 2 at the steps replay, sort, fix and build: judge files not $want: $(cat "$T/$CASE/run.out")"
  want=$(tr -d '\n' < "$SRC/schema/judge.schema.json")
  [ "$(cat "$STUB/agy-schema")" = "$want"$'\n'"$want"$'\n'"$want"$'\n'"$want"$'\n'"$want"$'\n'none$'\n'none$'\n'none ] \
    || fail "agyjudge at the step review four times, then replay, sort, fix and build: agy not given --json-schema <schema/judge.schema.json> at each review and the replay, or given one at sort, fix or build: $(cat "$STUB/agy-schema")"
}

# Runs stdin's shell, which prints agy's events (`agy -p --output-format stream-json`), under the engine's watch() as
# an agy build (6th argument antigravity), with STUCK=1 and a look every 0.2 s, its output beside a fresh worktree
# folder. Sets W (the worktree), RC (watch()'s exit) and REC (WATCHED: the last live record, which watch() removes).
agywatched() {
  local p o; p=$(cat); W=$T/$CASE/wt; mkdir -p "$W" || fail "the case's worktree folder could not be made"
  printf '%s\n' "$p" > "$T/$CASE/step.sh"
  o=$( . "$SRC/lib/claudelast.sh"; eval "$(sed -n '/^holds() {/,/^}/p; /^watch() {/,/^}/p' "$SRC/lib/session.sh")" # claudelast.sh: rollout() and its cxthread() and cxroll()
    # shellcheck disable=SC2034 # LIVE, STUCK and SESSION_STUCK are read by watch(), defined by the eval
    LIVE=0.2 STUCK=1 SESSION_STUCK=600; bash "$T/$CASE/step.sh" > "$W.out" 2> /dev/null < /dev/null &
    watch $! "$W.out" "$W.live" build gem-1 antigravity > /dev/null 2>&1; echo "$?"; printf '%s\n' "$WATCHED" )
  RC=${o%%$'\n'*} REC=${o#*$'\n'}
}
# Bug: watch() read none of agy's events, so the live record of an agy build kept turns 0, no action and no usage
# while it ran (the Board showed it idle and unpriced). A step that ended is a turn, its usage added; agent_response
# is "writing"; the result's usage (agy's sum: input_tokens holds the cache reads) is the whole. A line that is not
# JSON, and a step_update whose body is no object, are passed over. The session is ended by its stall (the events'
# end), which is when the case reads the record.
t_agylive() {
  agywatched <<'SH'
echo '{"event":"init","conversation_id":"c1","init":{"cwd":".","model":"gem-1-0427"}}'
echo '{"event":"step_update","step_update":{"step_index":1,"state":"RUNNING","step_type":"tool","tool_name":"run_command","args":{"CommandLine":"npm test"}}}'
echo 'not json'; echo '{"event":"step_update","step_update":"cut"}'
echo '{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"run_command","usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}'
echo '{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"agent_response"}}'
echo '{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":2,"usage":{"input_tokens":1000,"output_tokens":80,"cache_read_tokens":600}}}'
exec sleep 20 # sleep: agy that hangs after its result, ended by watch()
SH
  [ "$(jq -c '[.turns, .action, .usage]' <<<"$REC" 2>/dev/null)" = '[2,"writing",{"input":400,"write":0,"write1h":0,"read":600,"output":80}]' ] \
    || fail "watch() of agy events (a tool step, a non-JSON line, a step_update that is a string, an agent_response, a result): the live record is not 2 turns, writing and the result's usage: $REC"
}
# Bug: watch() never ended an agy session for no progress (it was left out of the STUCK check), so an agy build that
# stalled on a tool call held its slot until buildTimeout. It is ended at STUCK, <worktree>.stalled says since when
# (session1() runs the step once more on it), and its live record names the tool that hangs, with its command, and
# the usage of the two steps that ended.
t_agystall() {
  agywatched <<'SH'
echo '{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"list_dir","args":{"DirectoryPath":"."},"usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}'
echo '{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":50,"output_tokens":3}}}'
echo '{"event":"step_update","step_update":{"step_index":3,"state":"RUNNING","step_type":"tool","tool_name":"run_command","args":{"CommandLine":"npm   test"}}}'
exec sleep 20 # sleep: agy stalled on a tool call, with no output and no end
SH
  [ "$RC" != 0 ] && [[ $(cat "$W.stalled" 2>/dev/null) =~ ^20[0-9-]+T ]] \
    || fail "watch() of an agy session silent after a run_command step began: not ended at STUCK (exit $RC, <worktree>.stalled: $(cat "$W.stalled" 2>/dev/null))"
  [ "$(jq -c '[.turns, .action, .usage]' <<<"$REC" 2>/dev/null)" = '[2,"run_command: npm test",{"input":110,"write":0,"write1h":0,"read":40,"output":8}]' ] \
    || fail "watch() of two agy steps that ended with usage, then a run_command (npm test) that began: the live record is not 2 turns, that command and the two steps' usage: $REC"
}

# Bug: an agy build stopped before its result was read as a Claude session's output (SESSIONREAD), which agy's events
# are not, so its line had no usage and the Board could not price what it used. Its usage is the sum of the usage
# of its steps that ended (a step still running is not counted, as watch() counts it).
t_agystopbuild() {
  agystopcase build .out <<'JSON'
{"event":"init","init":{"model":"gem-1"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}
{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":50,"output_tokens":3}}}
{"event":"step_update","step_update":{"step_index":3,"state":"RUNNING","step_type":"tool","tool_name":"run_command","usage":{"input_tokens":999,"output_tokens":9}}}
JSON
  [ "$LINE" = '["stopped","gem-1",118,{"input":110,"write":0,"write1h":0,"read":40,"output":8},false]' ] \
    || fail "an agy build stopped after two steps that ended with usage (100 in, 40 of them cache reads, 5 out; 50 in, 3 out) and one still running: its stopped line is not their sum: $LINE"
}

# Bug: an agy review stopped after its result was read as a Codex review's events (REVIEWREAD), so its line had no
# usage. Its usage is its result's (AGYREAD), its model the one agy's init event names.
t_agystopreview() {
  agystopcase review .events <<'JSON'
{"event":"init","init":{"model":"gem-2"}}
{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":5,"output_tokens":1}}}
{"event":"result","result":{"status":"SUCCESS","response":"VERDICT: GO","num_turns":2,"usage":{"input_tokens":1000,"output_tokens":80,"cache_read_tokens":600}}}
JSON
  [ "$LINE" = '["stopped","gem-2",480,{"input":400,"write":0,"write1h":0,"read":600,"output":80},false]' ] \
    || fail "an agy review stopped after its result (1000 in, 600 of them cache reads, 80 out, init model gem-2): its stopped line is not the result's usage on gem-2: $LINE"
}

# Bug: a card stopped in its Test step after an agy build had ended wrote a stopped test line with the build's usage,
# read again from the build's .out that stays in place, so the build's tokens were counted twice. A test step has no
# session of its own to read: no line is written.
t_agystoptest() {
  agystopcase test .out <<'JSON'
{"event":"init","init":{"model":"gem-1"}}
{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":100,"output_tokens":5}}}
JSON
  [ -z "$LINE" ] || fail "a card stopped in its Test step after an agy build ended (its .out a SUCCESS result, 100 in, 5 out): stopped() wrote a test line with the build's usage: $LINE"
}

# Bug guarded: input_tokens that holds the cache reads (here all of it) is still taken as input less the reads.
t_agyreadinclusive() {
  local ev='{"event":"result","result":{"status":"SUCCESS","num_turns":1,"usage":{"input_tokens":600,"output_tokens":80,"cache_read_tokens":600}}}' out; out=$(agyreadof <<<"$ev")
  [ "$out" = '[80,{"input":0,"write":0,"write1h":0,"read":600,"output":80},1,null,true]' ] || fail "AGYREAD of $ev (input_tokens holds the 600 cache reads): not 0 fresh input, 600 read: $out"
}
# Bug: input_tokens that left out the cache reads (cache_read_tokens > input_tokens) was clamped to 0 fresh input, so the step was underpriced.
t_agyreadexclusive() {
  local ev='{"event":"result","result":{"status":"SUCCESS","num_turns":1,"usage":{"input_tokens":200,"output_tokens":80,"cache_read_tokens":600}}}' out; out=$(agyreadof <<<"$ev")
  [ "$out" = '[280,{"input":200,"write":0,"write1h":0,"read":600,"output":80},0.75,null,true]' ] || fail "AGYREAD of $ev (input_tokens without the 600 cache reads): not 200 fresh input, 600 read: $out"
}
# Bug: an agy output with no result (a session that ended early) was left unread, though its steps that ended gave usage.
t_agyreadsteps() {
  local out ev='{"event":"step_update","step_update":{"state":"DONE","usage":{"input_tokens":100,"cache_read_tokens":40,"output_tokens":5}}}
{"event":"step_update","step_update":{"state":"DONE","usage":{"input_tokens":50,"cache_read_tokens":300,"output_tokens":3}}}
{"event":"step_update","step_update":{"state":"DONE"}}
{"event":"step_update","step_update":{"state":"RUNNING","usage":{"input_tokens":999,"output_tokens":9}}}'
  out=$(agyreadof <<<"$ev")
  [ "$out" = '[118,{"input":110,"write":0,"write1h":0,"read":340,"output":8},0.756,null,false]' ] || fail "AGYREAD of no result and these steps: not the sum of the two DONE steps' usage: $out; events: $ev"
  ev='{"event":"step_update","step_update":{"state":"DONE"}}'; out=$(agyreadof <<<"$ev")
  [ "$out" = '[null,null,null,"the agy output holds no result",false]' ] || fail "AGYREAD of $ev (no result, no step usage): not unread: $out"
  out=$(agyreadof </dev/null); [ "$out" = '[null,null,null,"the agy output holds no event",false]' ] || fail "AGYREAD of no events: not unread: $out"
}

# Bugs: a card's agy runs left their conversations on the host, as no id was kept for tidy() to clean. Each build try
# (cv-1, its 429 tried again as cv-2), the review (cv-3) and the review's judge (cv-4) are in <worktree>.agyids, once
# each though cv-2 is kept again; a replay judge's (cv-5), whose folder is no card worktree, is not.
t_agyidskeep() {
  command -v node >/dev/null || fail "node is needed for agyready(), as agy would run the guard hook"
  agysession '{"event":"result","result":{"status":"ERROR","error":{"code":429,"message":"Resource has been exhausted"}}}'
  fx_in 'antigravityreview "$FXWT" brief instructions gem-1 "" >/dev/null; sec=$SECONDS agyjudge "$FXWT" i f gem-1 ""
    sec=$SECONDS CALLSTEP=replay agyjudge "$FXWT" i f gem-1 ""; agyidkeep "$FXWT" "$FXWT.out"; cat "$FXWT.agyids"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf 'cv-%s\n' 1 2 3 4)" ] && [ "$(wc -l < "$STUB/calls")" = 5 ] \
    || fail "an agy build (a 429 try, then one more), review, review judge and replay judge: <worktree>.agyids not cv-1 to cv-4 once each: $(cat "$T/$CASE/run.out"); calls: $(cat "$STUB/calls")"
}
# Bugs: tidy() left the card's agy conversations on the host and <worktree>.agyids behind, or a clean that failed (cv-1)
# stopped it, so the card's worktree stayed. A line not of an id's form never reaches agy. The ids named only by the
# output of a run the loop stopped before it kept its id are cleaned too, each from its own file: a build's .out
# (cv-3), a review's .events (cv-4) and a judge call's .judge.events (cv-5).
t_agyidsclean() {
  agycleanfx; printf '%s\n' cv-1 'x;rm -rf .' '' cv-2 > "$FXWT.agyids"
  for f in 3:out 4:events 5:judge.events; do echo "{\"event\":\"init\",\"conversation_id\":\"cv-${f%%:*}\"}" > "$FXWT.${f#*:}"; done
  fx_in 'tidy "$FXWT"; echo "rc=$?"'
  [ "$(cat "$STUB/agy-clean")" = "$(printf 'conversations clean cv-%s\n' 1 2 3 4 5)" ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=0 ] && [ ! -e "$FXWT.agyids" ] && [ ! -e "$FXWT" ] \
    || fail "tidy() given <worktree>.agyids cv-1 (its clean fails), a bad line, an empty one, cv-2, and .out, .events and .judge.events naming cv-3, cv-4 and cv-5: not each id cleaned once, the file and worktree removed and exit 0: $(cat "$STUB/agy-clean" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug: a card shut (block()) during an agy build, before session1() kept its id, left that conversation on the host:
# block() moves <worktree>.out to the kept folder before it calls tidy(), so agypurge() never read it.
t_agyidsblock() {
  agycleanfx; echo '{"event":"init","conversation_id":"cv-6"}' > "$FXWT.out"
  fx_in 'block c7 7 "$FXWT" "build: the card was shut"'
  [ "$(cat "$STUB/agy-clean" 2>&1)" = 'conversations clean cv-6' ] && [ ! -e "$FXWT" ] \
    || fail "block() of a card whose agy build's .out names cv-6, no .agyids: cv-6 not cleaned, or the worktree left (exit $RC): $(cat "$STUB/agy-clean" 2>&1) $(tail -n 5 "$T/$CASE/run.out")"
}

# Bugs: an agy session that agy ended with an error result ({event: "result", result: {status: "ERROR", error}})
# naming a 429 was the card's own failure, as APIERROR read no agy event: apitries() did not try it again after
# apiPause or mark the API error (APIERR), so the loop went on starting sessions into the outage. Or an error result
# naming a 400 was taken for an outage and tried again.
t_agyapierror() {
  agysession '{"event":"result","result":{"status":"ERROR","error":{"code":429,"message":"Resource has been exhausted"},"usage":{"input_tokens":3,"output_tokens":1}}}' \
    '{"event":"result","result":{"status":"ERROR","error":"400 Bad Request: invalid argument","usage":{"input_tokens":3,"output_tokens":1}}}'
  [ "$(wc -l < "$STUB/calls")" = 2 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && ! grep -q 'the model API refused' "$T/$CASE/run.out" \
    || fail "agy tries with a 429 error result, then a 400 one: not 2 tries (the 429 one run again, the 400 one the card's failure): $(wc -l < "$STUB/calls") tries, $(cat "$T/$CASE/run.out")"
  [ -s "$ST/apierror" ] || fail "an agy error result with code 429 marked no API error ($ST/apierror): $(cat "$T/$CASE/run.out")"
}

# Bugs: an agy session that ended at once on an error result saying its model or its sign-in was wrong was diagnosed
# with no words (nostart(): "the antigravity CLI wrote nothing"), as NOSTARTSAID read no agy event, so the reason
# did not say to set another model, or to sign in to agy.
t_agynostart() {
  agysession '{"event":"result","result":{"status":"ERROR","error":{"code":404,"message":"model gem-1 not found"}}}'
  grep -qF 'the antigravity CLI cannot run the model gem-1 on this account' "$T/$CASE/run.out" && grep -qF 'model gem-1 not found' "$T/$CASE/run.out" \
    || fail "an agy session ended on the error result {code: 404, message: model gem-1 not found}: nostart() did not name the model: $(cat "$T/$CASE/run.out")"
  printf '%s\n' '{"event":"result","result":{"status":"ERROR","error":"not logged in: run agy and sign in"}}' > "$STUB/agy-errors"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"'
  grep -qF 'the agy sign-in is missing' "$T/$CASE/run.out" || fail "an agy session ended on the error result \"not logged in: run agy and sign in\": nostart() did not name the agy sign-in: $(cat "$T/$CASE/run.out")"
}

# Bugs: an agy build left no <worktree>.claudelast, or one with the result's sum of the session (500000), the context
# of its first step that reports a usage (9000) or of its last step, which reports none, and not the context of its last
# step that reports a usage (60000, in either token split), so a fix on the same model started cold; the fix was not
# run with --conversation <the build's id> on the fix brief, or its line had no resumedFix; or .agyids kept the id twice.
t_agywarmfix() {
  agywarm; fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; cp "$FXWT.claudelast" "$STUB/last"; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .ctx, .step]" "$FXWT.claudelast"; cat "$FXWT.agyids"'
  jq -e '.id == "cv-1" and .agent == "antigravity" and .ctx == 60000 and .model == "gem-1" and .account == "" and .step == "build" and (.end | type) == "number"' "$STUB/last" >/dev/null \
    || fail "the agy build's <worktree>.claudelast (steps of 9000 in, then 60000 in, 59000 of them cache reads, then none) does not name its conversation, agent, model and last context: $(cat "$STUB/last" 2>&1) $(cat "$T/$CASE/run.out")"
  [[ $(sed -n 2p "$STUB/calls") == *' --conversation cv-1' ]] && [ "$(jq -r .message.content "$STUB/brief2")" = 'the fix brief' ] && [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] \
    || fail "the agy fix did not resume cv-1 on the fix brief, its line resumedFix true: $(cat "$STUB/calls") / $(cat "$STUB/brief2") / $(cat "$T/$CASE/fix")"
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '["cv-1",60000,"fix"]' cv-1)" ] || fail "after the fix (steps of 9000 in, then 1000 in and 59000 cache reads apart, then none), the record is not cv-1 of context 60000, or .agyids not cv-1 once: $(cat "$T/$CASE/run.out")"
}

# Bug: an agy fix whose --conversation agy no longer finds (an error result of no turns, exit 1) failed the step or ran
# fresh more than once, or its line did not say resumeLost.
t_agywarmfixlost() {
  agywarm; echo "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"conversation cv-1 not found\"}}'; exit 1" > "$STUB/agy-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .step]" "$FXWT.claudelast"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["cv-3","fix"]' ] \
    || fail "an agy fix whose resumed conversation ended on an error of no turns: not run once more fresh, resumeLost, the record the fresh cv-3 (exit $RC): $(cat "$STUB/calls") / $(cat "$T/$CASE/fix" 2>&1) / $(cat "$T/$CASE/run.out")"
}

# Bugs: an agy build the model API refused (a 429) after a step of the model ran its retry from nothing, not with
# --conversation and the resume brief; or a resumed retry that gave no result failed the build, or did not run fresh.
# session() runs its tries through apitries(), as the build step does.
t_agyapiresume() {
  agywarm; echo 'exit 1' > "$STUB/agy-2"
  printf '%s\n' "echo '{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"list_dir\"}}'" \
    "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}'; exit 1" > "$STUB/agy-1"
  fx_in 'session "$FXWT" "Build the issue."'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [[ $(jq -r .message.content "$STUB/brief2") == 'Your session was cut off'* ]] && [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.resumed, .resumeLost]')" = '[1,true]' ] \
    || fail "an agy build refused with a 429 after a step: not resumed with --conversation cv-1 and the resume brief, then run fresh when that gave no result (exit $RC): $(cat "$STUB/calls") / $(head -c 200 "$STUB/brief2") / $(tail -n 3 "$T/$CASE/run.out")"
}

# Bugs: an agy fix resumed a record of another agent, model, age or context, an id not of OCIDRE's form or a file of two
# records; fixlost() took an agy try that answered (a SUCCESS, an error after turns), was refused by the API (a 429) or
# resumed nothing for a lost conversation; resumeid() resumed a build cut off before a step of the model; or an output
# with no step usage left a stale record.
t_agyresumeodd() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w ok="{\"id\":\"cv-1\",\"agent\":\"antigravity\",\"end\":$EPOCHSECONDS,\"ctx\":60000,\"model\":\"gem-1\",\"account\":\"\",\"step\":\"build\"}" e="{\"event\":\"result\",\"result\":{\"status\":"
    r() { printf "%s\n" "$2" > "$w.claudelast"; printf "%s=[%s]\n" "$1" "$(fixresume "$w" "${3:-gem-1}" "" antigravity)"; }
    r ok "$ok"; r old "$(jq -c ".end -= 300" <<<"$ok")"; r big "$(jq -c ".ctx = 130000" <<<"$ok")"; r model "$ok" gem-2; r badid "$(jq -c ".id = \"cv 1\"" <<<"$ok")"
    r codex "$(jq -c ".agent = \"codex\"" <<<"$ok")"; r two "$ok$ok"; r empty ""; rm -f "$w.claudelast"; printf "missing=[%s]\n" "$(fixresume "$w" gem-1 "" antigravity)"
    l() { printf "%s\n" "$2" > "$w.out"; if fixlost "$w" "${3-1}" 1 antigravity 2>/dev/null; then echo "$1=lost"; else echo "$1=found"; fi; }
    l none "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}"; l noturns "$e\"ERROR\",\"error\":\"not found\"}}"; l turns "$e\"ERROR\",\"num_turns\":2}}"; l success "$e\"SUCCESS\"}}"
    l api "$e\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}"; l fresh "" ""
    echo "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}" > "$w.out"; resumeid "$w.out" antigravity || echo noanswer=none
    printf "%s\n" "$ok" > "$w.claudelast"; claudelast "$w" antigravity gem-1 "" fix; [ -e "$w.claudelast" ] || echo nousage=gone'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'ok=[cv-1]' 'old=[]' 'big=[]' 'model=[]' 'badid=[]' 'codex=[]' 'two=[]' 'empty=[]' 'missing=[]' none=lost noturns=lost turns=found success=found api=found fresh=found noanswer=none nousage=gone)" ] \
    || fail "fixresume(), fixlost(), resumeid() or claudelast() on odd agy records and outputs: $(cat "$T/$CASE/run.out")"
}
