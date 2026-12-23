#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh on commands it misread. Bugs it catches: a here-document that `python3 -c` reads as data was
# judged as code and its sample `open(..., 'w')` refused; a pipe stage after the runner of a here-document was judged
# to run the body too, from its own folder; `rg -e node -e '--test'` got the node heap flag among rg's options; a line
# inside one decoded word (`$'a\\\n-i'`) was read as sed's -i or grep's -r. Each refusal case beside a pass is the real
# form of the same command, which the fix must still refuse.
set -u
HOOK=$(cd "$(dirname "$0")/../../../conveyor/guards" && pwd)/bash-guardrails.sh
T=$(mktemp -d)
sid=guard-${T##*/}
trap 'rm -rf "$T"; rm -f "/tmp/claude-caller-hunt-$sid" "/tmp/claude-serena-tracker-$sid"' EXIT
mkdir -p "$T/p/.claude" "$T/p/conveyor" "$T/p/docs"
echo code > "$T/p/conveyor/conveyor.sh"; : > "$T/p/docs/cards.md"; : > "$T/p/.claude/keep.sh"
git init -q "$T/p" && git -C "$T/p" add -A # tracked top-level folders, the code the write guard protects: .claude, conveyor
FAIL=0
# <command> [wrapper...]: run the hook in $T/p outside a card session and return its exit code.
run_hook() {
  local cmd=$1 rc=0; shift
  jq -cn --arg c "$cmd" --arg d "$T/p" --arg sid "$sid" '{tool_input: {command: $c}, cwd: $d, session_id: $sid}' \
    | (cd "$T/p" && env -u AWS_PROFILE CONVEYOR_CARD='' CONVEYOR_PROJECT_DIR=$T/p CLAUDE_CONFIG_DIR=$T "$@" bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  return "$rc"
}
# <expected exit> <command> <why it matters>: the hook, outside a card session, exits so and rewrites no command.
check() {
  local rc=0
  run_hook "$2" || rc=$?
  if [ "$rc" = "$1" ] && { if [ -n "${4-}" ]; then jq -e --arg hint "$4" '.hookSpecificOutput.additionalContext | contains($hint)' "$T/out" >/dev/null && [ -s "$T/out" ]; else [ ! -s "$T/out" ]; fi; }; then echo "ok   $2"
  else echo "FAIL $2 (exit $rc, wanted $1, rewrite: $(head -c 300 "$T/out")): $3"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 0 "stdbuf -o L python3 -c \"import sys; print(sys.stdin.read())\" <<'TXT'
open('conveyor/x.sh', 'w')
TXT" 'python3 -c prints the here-document as data, so its open() writes nothing'
check 2 "python3 -c \"import sys; print(sys.stdin.read())\" <<'TXT' | python3 -
open('conveyor/x.sh', 'w')
TXT" 'the printed body is copied to a python3 that runs it, which writes conveyor/x.sh'
check 0 "env -C /tmp python3 - <<'EOF' | env -C .claude python3 -
open('guard-scratch.sh', 'w')
EOF" 'the first python3 runs the body in /tmp; the second reads its output, not the body'
check 2 "python3 - <<'EOF'
open('conveyor/x.sh', 'w')
EOF" 'a python3 that runs the here-document writes conveyor/x.sh'
# Bug: `0<<` as its own word was read as a script file name, so the body Python runs skipped the write scan.
check 2 "python3 0<< 'EOF'
open('conveyor/x.sh', 'w')
EOF" 'a here-document on fd 0 with a separate delimiter is the program python3 runs, which writes conveyor/x.sh'
# Bug: the `$(...)` scan of an unquoted here-document body dropped the end word check, so a mixed-quoted end word of
# a here-document opened in it passed.
check 2 'cat <<EOF
$(cat <<IN"N"ER
x
INNER
)
EOF' 'a here-document in a substitution in a body has an end word in mixed quotes'
check 0 "rg -n -e node -e '--test' docs/cards.md" 'rg runs no node, so it gets no heap flag'
check 0 "sed \$'a\\\\\\n-i' conveyor/conveyor.sh" 'the -i line is inside the sed script, so sed only prints'
check 2 "sed -i 's/a/b/' conveyor/conveyor.sh" 'a real -i word still writes conveyor/conveyor.sh'
check 0 "printf '%s\\n' alpha | grep -F \$'alpha\\n-r'" 'the -r line is inside the pattern, so grep reads stdin alone'
check 2 "printf '%s\\n' alpha | grep -rF alpha" 'a real -r word searches the working folder'
mkdir "$T/p/.conveyor"
# A bounded symbol search lost its one hint, and the session could disable it by hand.
echo '{"mcpServers":{"serena":{}}}' > "$T/.claude.json"
echo refs:fooBar > "/tmp/claude-serena-tracker-$sid"
check 0 "rg '\\bfooBar\\b' conveyor/" 'word boundaries must not change the tracked symbol'
check 0 'rg otherCall conveyor/' 'missing Serena caller hint' find_referencing_symbols
check 0 'rg otherCall conveyor/' 'repeated Serena hint'
check 2 "touch /tmp/claude-serena-down-$sid" 'hand-written marker disables Serena'
pack="$T/p/.conveyor/project.json"
aws='aws sts get-caller-identity'
split='env -S "aws sts get-caller-identity"'
echo '{}' > "$pack"
check 0 "$aws" 'a project without the fence can use its default profile'
check 2 "env -S '\${X}sed -i s/a/b/ conveyor/conveyor.sh'" 'an unset X can expose an in-place edit'
echo '{"guards":{"awsProfileFence":false}}' > "$pack"
check 0 "$aws" 'false must leave the fence off'
check 0 "env -S 'echo \"two words\"'" 'a quoted literal in env -S must not trigger the disabled fence'
check 2 "env -S 'sed -i s/a/b/ conveyor/conveyor.sh'" 'the write check must still read env with the fence off'
check 0 "$split" 'a disabled fence must allow a readable unprofiled call'
check 2 'true && env --unknown echo ok' 'an unknown env option in a later segment can hide the command'
echo '{"guards":{"awsProfileFence":"true"}}' > "$pack"
check 2 'aws --profile dev sts get-caller-identity' 'a mistyped switch must fail even with a profile'
echo '{"guards":{"awsProfileFence":true}}' > "$pack"
check 2 "$aws" 'the enabled fence must refuse the default profile'
check 0 'aws --profile dev sts get-caller-identity' 'the fence must allow a named profile'
check 2 "$split" 'env -S must not bypass the enabled fence'
check 0 'AWS_PROFILE=dev env -C /tmp aws sts get-caller-identity' 'a literal directory keeps the named profile'
check 2 'AWS_PROFILE=dev env -u AWS_PROFILE aws sts get-caller-identity' 'env can remove the named profile'
check 2 'AWS_PROFILE=dev env -C /tm* aws sts get-caller-identity' 'a glob in an env option value can drop the profile'
# Bug (#3591): bare privacy/check.sh without file args or piped/redirected stdin stalled card sessions on open stdin.
echo '{}' > "$pack"
mkdir -p "$T/p/conveyor/privacy" "$T/p/conveyor/lib" "$T/p/scripts"
: > "$T/p/conveyor/privacy/check.sh"; : > "$T/p/scripts/check.sh"
ln -s "$T/p/conveyor/privacy/check.sh" "$T/privlink"
check_priv() { # <expected exit> <command> <why it matters> (in a card session on the default empty pack)
  local rc=0
  jq -cn --arg c "$2" --arg d "$T/p" --arg sid "$sid" '{tool_input: {command: $c}, cwd: $d, session_id: $sid}' \
    | (cd "$T/p" && env -u AWS_PROFILE CONVEYOR_CARD=c1 CONVEYOR_DEADLINE='' CONVEYOR_PROJECT_DIR=$T/p CLAUDE_CONFIG_DIR=$T bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  if [ "$rc" = "$1" ] && { [ "$1" = 0 ] || grep -qF 'privacy/check.sh' "$T/err"; }; then echo "ok   card $2"
  else echo "FAIL card $2 (exit $rc, wanted $1): $3"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
check 2 'bash conveyor/privacy/check.sh' 'bare privacy/check.sh outside a card session also stalls on stdin'
check_priv 2 'bash conveyor/privacy/check.sh' 'bare privacy/check.sh with no files or stdin pipe must be refused'
check_priv 2 './conveyor/privacy/check.sh' 'direct invocation of privacy/check.sh with no files must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --terms /tmp/terms' '--terms without file args or stdin must be refused'
check_priv 2 'bash conveyor/privacy/check.sh >/tmp/out 2>&1' 'output redirection alone supplies no stdin'
check_priv 2 '2>/dev/null bash conveyor/privacy/check.sh' 'leading output redirection supplies no stdin'
check_priv 2 'bash conveyor/privacy/check.sh 3</dev/null' 'non-stdin fd redirection supplies no stdin'
check_priv 2 'bash "conveyor/privacy/check.sh"' 'double-quoted path must still be refused'
check_priv 2 "bash conveyor/privacy/'check.sh' --terms '/tmp/terms'" 'single-quoted path and --terms must still be refused'
check_priv 2 'bash conveyor/privacy/check.sh --terms "<file"' 'quoted < in --terms value is not a stdin redirect'
check_priv 2 'echo ok; bash conveyor/privacy/check.sh' 'bare check.sh after ; must be refused'
check_priv 2 'printf ok | cat && bash conveyor/privacy/check.sh' 'bare check.sh after && following an earlier pipe must be refused'
check_priv 2 'bash conveyor/privacy/check.sh | head -n 5' 'writing to a pipe does not supply stdin'
check_priv 2 'bash conveyor/lib/../privacy/check.sh' 'path with .. resolving to privacy/check.sh must be refused'
check_priv 2 'cd conveyor/lib && bash ../privacy/check.sh' 'cd plus .. path resolving to privacy/check.sh must be refused'
check_priv 2 'env -C conveyor/privacy bash ./check.sh' 'env -C into conveyor/privacy running ./check.sh must be refused'
check_priv 2 "bash $T/privlink" 'symlink resolving to privacy/check.sh must be refused'
check_priv 2 '( bash conveyor/privacy/check.sh )' 'subshell closing paren is not a file argument'
check_priv 2 'bash conveyor/privacy/check.sh --terms /tmp/terms --mask reason' '--mask without stdin pipe/redirect stalls'
# Bug (E4): --json was counted as a file argument instead of an option, letting bare check.sh --json stall on stdin.
check_priv 2 'bash conveyor/privacy/check.sh --json' '--json with no files or stdin pipe must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --terms /tmp/terms --json' '--terms --json with no files or stdin must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --json --terms /tmp/terms' '--json --terms with no files or stdin must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --json --terms /tmp/terms --mask reason' '--json --terms --mask without stdin must be refused'
check_priv 0 'bash conveyor/privacy/check.sh --json conveyor/conveyor.sh' '--json with file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --terms /tmp/terms --json conveyor/conveyor.sh' '--terms --json with file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --json -' '--json with explicit - must be allowed'
check_priv 0 "printf 'ok\\n' | bash conveyor/privacy/check.sh --json" 'piped stdin with --json must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh conveyor/conveyor.sh' 'explicit file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --terms /tmp/terms conveyor/conveyor.sh' '--terms with file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh -' 'explicit - must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --terms /tmp/terms -' '--terms with explicit - must be allowed'
check_priv 0 "printf 'ok\\n' | bash conveyor/privacy/check.sh" 'piped stdin without - must be allowed'
check_priv 0 "printf 'ok\\n' | bash conveyor/privacy/check.sh --terms /tmp/terms" 'piped stdin with --terms must be allowed'
check_priv 0 "printf '{}' | bash conveyor/privacy/check.sh --terms /tmp/terms --mask reason" 'piped stdin with --mask must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh < conveyor/conveyor.sh' 'input redirection < must be allowed'
check_priv 0 '< conveyor/conveyor.sh bash conveyor/privacy/check.sh' 'leading input redirection < must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh <<< "ok"' 'here-string <<< must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --terms /tmp/t<<<"ok"' 'attached here-string after --terms must be allowed'
check_priv 0 "bash conveyor/privacy/check.sh <<'EOF'
ok
EOF" 'heredoc << feeding privacy/check.sh must be allowed'
check_priv 0 "cat <<'EOF'
bash conveyor/privacy/check.sh
EOF" 'heredoc note mentioning privacy/check.sh must be allowed'
check_priv 0 'bash -n conveyor/privacy/check.sh' 'syntax check bash -n does not run check.sh'
check_priv 0 'bash scripts/check.sh' 'unrelated check.sh outside privacy/ must be allowed'
# Bug (#3840): strip_quoted was O(N^2) on multi-line heredocs and escaped double-quoted strings, and the heredoc loop
# forked sed on every line, causing bash-guardrails.sh to time out (30s) and hard-block.
check_large_heredoc() {
  local label=$1 expected=$2 cmd=$3 rc=0
  run_hook "$cmd" timeout 5 || rc=$?
  if [ "$rc" = "$expected" ] && { [ "$expected" != 0 ] || [ ! -s "$T/out" ]; }; then echo "ok   #3840 $label (${#cmd} B)"
  else echo "FAIL #3840 $label (exit $rc, wanted $expected, bytes ${#cmd})"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
LARGE_BODY=$(printf 'line %04d: prose mentioning --test and node foo.js\n' $(seq 1 1000))
LARGE_HD="cat > /tmp/lat.md <<'EOF'"$'\n'"${LARGE_BODY}"$'\nEOF'
check_large_heredoc '48 KB heredoc with --test passes quickly' 0 "$LARGE_HD"
check_large_heredoc 'odd end word after large heredoc is still refused' 2 "$LARGE_HD"$'\ncat <<IN"N"ER\nx\nINNER'
check_large_heredoc 'oversized node --test after large heredoc is still refused' 2 "$LARGE_HD"$'\nnode --max-old-space-size=8192 --test a.js'
# Bug (#3840): a 24 KB double-quoted string with many backslash escapes was O(N^2) in strip_quoted.
ESC_DQ='echo "'"$(printf 'abc\\n%.0s' $(seq 1 4800))"'"; after'
ESC_OUT=$(timeout 3 bash -c '. "$1"; strip_quoted "$2"' _ "$(dirname "$0")/../../../conveyor/guards/lib/strip-quoted.sh" "$ESC_DQ") && [ "$ESC_OUT" = 'echo ; after' ] \
  && echo "ok   #3840 24 KB escaped double-quoted string (${#ESC_DQ} B)" \
  || { echo "FAIL #3840 24 KB escaped double-quoted string (out: ${ESC_OUT:0:80})"; FAIL=1; }
exit $FAIL
