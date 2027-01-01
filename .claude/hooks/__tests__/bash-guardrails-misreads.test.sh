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
trap 'rm -rf "$T"' EXIT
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
check 0 'aws configure list-profiles' 'listing profiles must work before choosing one'
check 0 'aws configure list' 'reading configuration needs no named profile'
check 0 'aws sso login' 'SSO login needs no named profile'
check 2 'aws configure set region us-east-1' 'listing configuration must not exempt writes'
check 2 'aws sso login && aws sso logout' 'login must not exempt another SSO command'
check 0 'aws --profile dev sts get-caller-identity' 'the fence must allow a named profile'
check 2 "$split" 'env -S must not bypass the enabled fence'
check 0 'AWS_PROFILE=dev env -C /tmp aws sts get-caller-identity' 'a literal directory keeps the named profile'
check 2 'AWS_PROFILE=dev env -u AWS_PROFILE aws sts get-caller-identity' 'env can remove the named profile'
check 2 'AWS_PROFILE=dev env -C /tm* aws sts get-caller-identity' 'a glob in an env option value can drop the profile'
# Bug (#3591): bare privacy/check.sh without file args or piped/redirected stdin stalled card sessions on open stdin.
echo '{}' > "$pack"
mkdir -p "$T/p/conveyor/privacy" "$T/p/conveyor/lib" "$T/p/scripts"
: > "$T/p/conveyor/privacy/check.sh"; : > "$T/p/scripts/check.sh"
# Inline rm -f sent both wrappers to a second reviewer. Keep cwd cleanup and test accounting working.
for cmd in 'cd docs' 'node --max-old-space-size=4096 --test a.test.mjs'; do
  if run_hook "$cmd" CONVEYOR_CARD=c1 CONVEYOR_DEADLINE='' CONVEYOR_TESTSTEPONLY=0 CONVEYOR_GUARD_STATE="$T/state" &&
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") && [[ $wrapped != *'rm -f'* ]] &&
    (
      cd "$T/p" || exit 1
      export TMPDIR="$T" CONVEYOR_BRIEFS="$T"
      node() { echo ran; }
      eval "$wrapped" > "$T/result" || exit 1
      if [[ $cmd == cd* ]]; then
        [[ $PWD == "$T/p/docs" && -n ${__cv_o:-} && ! -e $__cv_o.cwd ]]
      else
        grep -qx ran "$T/result"
      fi
    ) && { [[ $cmd == cd* ]] || grep -Eq '^[0-9]+[.][0-9]+$' "$T/state/"*.testsec; }; then
    echo "ok   card wrapper $cmd"
  else echo "FAIL card wrapper $cmd (rewrite: $(head -c 300 "$T/out"))"; FAIL=1; fi
done
# Moving cleanup into outbrief must not lose the failing command's output, status or folder.
for cmd in 'cd docs && echo failed && exit 9' 'cd docs && echo stopped && kill -TERM "$BASHPID"'; do
  if run_hook "$cmd" CONVEYOR_CARD=c1 CONVEYOR_DEADLINE='' &&
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") && (
      cd "$T/p" || exit 1
      export TMPDIR="$T" CONVEYOR_BRIEFS="$T"
      rc=0
      eval "$wrapped" > "$T/result" || rc=$?
      [[ -n ${__cv_o:-} && ! -e $__cv_o && ! -e $__cv_o.cwd ]] || exit 1
      if [[ $cmd == *failed* ]]; then
        [[ $rc == 9 && $PWD == "$T/p/docs" && $(<"$T/result") == failed ]]
      else
        [[ $rc == 143 && $(<"$T/result") == stopped ]]
      fi
    ); then echo "ok   card wrapper $cmd"
  else echo "FAIL card wrapper $cmd"; FAIL=1; fi
done
# An implicit path follows cd. At the root only a card's shortened rg output is safe.
check 0 'cd conveyor/lib && rg -n foo' 'implicit path ignored the bounded cd'
for cmd in 'cd conveyor/lib && rg -n foo' 'rg -n foo | head -50' "rg -n 'foo\('" 'rg foo . | head' "rg -n 'CONVEYOR_WHOLE=1'"; do
  if run_hook "$cmd" CONVEYOR_CARD=c1 CONVEYOR_WHOLE=0 CONVEYOR_DEADLINE='' && grep -qF outbrief.sh "$T/out"; then echo "ok   card $cmd"
  else echo "FAIL card refused bounded search $cmd"; FAIL=1; fi
done
# Bug (#4687): rg is never refused for its path, alone or in a chain; recursive grep stays refused without 2026-09-10.
for cmd in 'rg foo /' 'rg foo ~' 'rg foo . .. | head' 'CONVEYOR_WHOLE=1 rg foo | head'; do
  rc=0
  run_hook "$cmd" CONVEYOR_CARD=c1 CONVEYOR_WHOLE=0 CONVEYOR_DEADLINE='' || rc=$?
  if [ "$rc" = 0 ]; then echo "ok   card $cmd"
  else echo "FAIL card refused rg search $cmd (exit $rc): $(cat "$T/err")"; FAIL=1; fi
done
rc=0
run_hook 'grep -rn x . | head' CONVEYOR_CARD=c1 CONVEYOR_WHOLE=0 CONVEYOR_DEADLINE='' || rc=$?
if [ "$rc" = 2 ] && grep -qF 'unbounded path' "$T/err" && ! grep -qF '2026-09-10' "$T/err"; then echo "ok   card grep -rn x . | head"
else echo "FAIL card recursive grep refusal for grep -rn x . | head (exit $rc): $(cat "$T/err")"; FAIL=1; fi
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
# Bug (#4603, E1): --vendored was counted as a file argument instead of an option, letting bare check.sh --vendored stall on stdin.
check_priv 2 'bash conveyor/privacy/check.sh --vendored' '--vendored with no files or stdin pipe must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --vendored-emails' '--vendored-emails with no files or stdin pipe must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --terms /tmp/terms --vendored' '--terms --vendored with no files or stdin must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --vendored --terms /tmp/terms' '--vendored --terms with no files or stdin must be refused'
check_priv 2 'bash conveyor/privacy/check.sh --vendored --terms /tmp/terms --mask reason' '--vendored --terms --mask without stdin must be refused'
check_priv 0 'bash conveyor/privacy/check.sh --vendored conveyor/conveyor.sh' '--vendored with file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --terms /tmp/terms --vendored conveyor/conveyor.sh' '--terms --vendored with file path must be allowed'
check_priv 0 'bash conveyor/privacy/check.sh --vendored -' '--vendored with explicit - must be allowed'
check_priv 0 "printf 'ok\\n' | bash conveyor/privacy/check.sh --vendored" 'piped stdin with --vendored must be allowed'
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
# Bug (#4046): harmless fd dups, writes outside any worktree (after cd or by absolute path), and multi-level globs
# under a fixed folder were refused, while `>& file` slipped past RD_RE.
SRC_ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$T/p/conveyor/tests/a/b" "$T/other/conveyor"
: > "$T/p/conveyor/tests/a/b/f.sh"
git -C "$T/p" -c user.name=test -c user.email=test@example.com commit -qm base --allow-empty
git -C "$T/p" worktree add -q -b other "$T/wt"
mkdir -p "$T/wt/conveyor"
check_4046() { # <dir> <proj> <expected exit> <command> <why> [stderr substring]
  local d=$1 proj=$2 want=$3 cmd=$4 why=$5 match=${6-} rc=0
  jq -cn --arg c "$cmd" --arg d "$d" --arg sid "$sid" '{tool_input: {command: $c}, cwd: $d, session_id: $sid}' \
    | (cd "$d" && env -u AWS_PROFILE -u CDPATH CONVEYOR_CARD='' CONVEYOR_PROJECT_DIR="$proj" CLAUDE_CONFIG_DIR="$T" bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  if [ "$rc" = "$want" ] && { [ -z "$match" ] || grep -qF "$match" "$T/err"; } && { [ "$want" != 0 ] || [ ! -s "$T/out" ]; }; then
    echo "ok   #4046 (${d#"$T/p"}) $cmd"
  else
    echo "FAIL #4046 ($d) $cmd (exit $rc, wanted $want, out: $(head -c 200 "$T/out")): $why"; sed 's/^/     /' "$T/err"; FAIL=1
  fi
}
for d in "$T/p" "$T/p/conveyor/tests"; do
  check_4046 "$d" "$T/p" 0 'ls 2>&1' 'fd dup 2>&1 is not a file write'
  check_4046 "$d" "$T/p" 0 'ls 2>&-' 'fd close 2>&- is not a file write'
  check_4046 "$d" "$T/p" 0 'ls >&2' 'fd dup >&2 is not a file write'
  check_4046 "$d" "$T/p" 0 'echo a >&1' 'fd dup >&1 is not a file write'
  check_4046 "$d" "$T/p" 0 'echo a >& 1' 'fd dup >& 1 is not a file write'
  check_4046 "$d" "$T/p" 0 'cd /tmp && echo a > conveyor/a.sh' 'relative write after cd /tmp is outside the repo'
  check_4046 "$d" "$T/p" 0 'cd /tmp; echo a > conveyor/a.sh' 'relative write after cd /tmp; is outside the repo'
  check_4046 "$d" "$T/p" 0 "cd $T/other && echo a > conveyor/a.sh" 'non-worktree dir named conveyor is outside the repo'
  check_4046 "$d" "$T/p" 0 'echo a >> ~/.config/conveyor/terms' 'absolute path outside repo matching top folder name'
  check_4046 "$d" "$T/p" 0 'echo a > /opt/x/docs/a.txt' 'absolute path outside repo matching docs folder name'
  check_4046 "$d" "$T/p" 0 'grep -rn x conveyor/tests/*/* | head' 'multi-level glob under fixed subfolder'
done
# Refused writes: tracked folder of checkout or linked worktree, >& file, &> file, literal '&1', and non-leaking cd.
check_4046 "$T/p" "$T/p" 2 'echo a > conveyor/a.sh' 'direct write to tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd conveyor && echo a > a.sh' 'relative write after cd into tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a >& conveyor/a.sh' '>& with space to file in tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a >&conveyor/a.sh' '>& attached to file in tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a &> conveyor/a.sh' '&> to file in tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a &>> conveyor/a.sh' '&>> to file in tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a >| conveyor/a.sh' '>| to file in tracked folder' 'an in-place write to'
check_4046 "$T/p/conveyor/tests" "$T/p" 2 "echo a > '&1'" 'quoted literal file named &1 in tracked folder' 'an in-place write to'
check_4046 "$T/p/conveyor/tests" "$T/p" 2 'cd .. && echo a > a.sh' 'cd .. into tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 "cd $T/wt && echo a > conveyor/a.sh" 'write into linked worktree of same repo' 'an in-place write to'
check_4046 "$SRC_ROOT" "$SRC_ROOT" 2 "echo a > $SRC_ROOT/conveyor/a.sh" 'absolute path to file in repo outside /tmp' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp | echo a > conveyor/a.sh' 'cd in pipe must not hide write in original dir' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp & echo a > conveyor/a.sh' 'background cd must not hide write in original dir' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'false && cd /tmp; echo a > conveyor/a.sh' 'conditional cd must not leak past ;' 'an in-place write to'
# E8: cd lib succeeds only under /usr. The checkout skips the next cd and still receives the write.
for dest in /tmp ..; do
  check_4046 "$T/p" "$T/p" 2 "ls missing && cd /usr; cd lib && cd $dest; echo a > conveyor/a.sh" 'partial cd lost the checkout after &&' 'an in-place write to'
done
check_4046 "$T/p" "$T/p" 2 'ls missing && cd /usr; ls missing && cd /tmp; cd conveyor; echo a > a.sh' 'partial cd discarded a nested tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 '(cd /tmp && echo a > /tmp/x); echo a > conveyor/a.sh' 'subshell cd must not leak past )' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd "$UNKNOWN_DIR" && echo a > conveyor/a.sh' 'unreadable cd falls back to hook cwd' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp && cd - && echo a > conveyor/a.sh' 'cd - falls back to hook cwd' 'an in-place write to'
# Bug (E1): a cd that may not run (in if/for/case/function or before ||) must not move CD_BASE for later commands.
check_4046 "$T/p" "$T/p" 2 'if [ -n "$CI" ]; then cd /tmp; fi; echo a > conveyor/a.sh' 'if/then cd must not leak past fi' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 $'if [ -n "$CI" ]; then\n  cd /tmp\nfi\necho a > conveyor/a.sh' 'multiline if cd must not leak past fi' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'if [ -n "$CI" ]; then cd /tmp; else echo a > conveyor/a.sh; fi' 'then cd must not hide else write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'for x in a; do cd /tmp; done; echo a > conveyor/a.sh' 'loop cd must not leak past done' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 $'f() {\n  cd /tmp\n}\necho a > conveyor/a.sh' 'function cd must not leak past }' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 $'case x in\n  a) cd /tmp ;;\n  b) echo a > conveyor/a.sh ;;\nesac' 'case arm cd must not leak to sibling arm' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp || echo a > conveyor/a.sh' 'cd before || runs fallback in original dir' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp && echo a > /tmp/x || echo b > conveyor/b.sh' '|| after && runs fallback in original dir' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd /tmp || true; echo a > conveyor/a.sh' 'cd || true must not leak past ;' 'an in-place write to'
# Bug (E11): subshell/cmdsub/procsub/backtick cds and backgrounded && lists must not move CD_BASE for later commands.
check_4046 "$T/p" "$T/p" 2 'cd /tmp && ls & echo a > conveyor/a.sh' 'backgrounded && list must not move CD_BASE' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'V=$(true; cd /tmp; ls); echo a > conveyor/a.sh' 'cmdsub cd must not leak past )' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo $(true; cd /tmp; ls) > conveyor/a.sh' 'cmdsub cd must not hide outer redirect on closing segment' 'an in-place write to'
LC_ALL=C.UTF-8 check_4046 "$T/p" "$T/p" 2 'V="éééééééééé" W=$(true; cd /tmp; ls); echo a > conveyor/a.sh' 'UTF-8 prefix hid opening substitution' 'an in-place write to'
LC_ALL=C.UTF-8 check_4046 "$T/p" "$T/p" 0 'out=$(echo "é"); cd /tmp && echo a > conveyor/a.sh' 'UTF-8 argument hid closing parenthesis'
check_4046 "$T/p" "$T/p" 2 '(cd conveyor && echo a > a.sh)' 'subshell cd into tracked folder was ignored' 'an in-place write to'
check_4046 "$T/p" "$T/p" 0 '(cd /tmp && echo a > conveyor/a.sh)' 'subshell scratch write was judged at root'
check_4046 "$T/p" "$T/p" 2 'cd conveyor && ls; echo a > a.sh' 'foreground cd was lost at semicolon' 'an in-place write to'
check_4046 "$T/p" "$T/p" 0 'cd /tmp && mkdir -p conveyor; echo a > conveyor/a.sh' 'foreground scratch cd was lost after &&'
check_4046 "$T/p" "$T/p" 2 "cd conveyor && python3 - <<'EOF'
open('a.sh','w')
EOF" 'Python heredoc missed cd into tracked folder' 'an in-place write to'
check_4046 "$T/p" "$T/p" 0 "cd /tmp && python3 - <<'EOF'
open('conveyor/a.sh','w').write('x')
EOF" 'Python heredoc ignored scratch cd'
check_4046 "$T/p" "$T/p" 0 "cd /tmp && python3 - <<'EOF'
open('conveyor/a.sh', 'w')
EOF" 'opening a scratch file alone was refused after cd'
check_4046 "$T/p" "$T/p" 2 "cd conveyor && cat <<'EOF' | node
fs.writeFileSync('a.sh','x')
EOF" 'piped Node heredoc missed the runner directory' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'V="$(echo "a"; cd /tmp; ls)"; echo a > conveyor/a.sh' 'quoted cmdsub with inner quotes must not leak cd' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'V=`true; cd /tmp; ls`; echo a > conveyor/a.sh' 'backtick cd must not leak past closing backtick' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cat <(true; cd /tmp; ls); echo a > conveyor/a.sh' 'process substitution <( cd must not leak' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cat >(true; cd /tmp; ls); echo a > conveyor/a.sh' 'process substitution >( cd must not leak' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'V=$(case x in a) true; cd /tmp ;; esac); echo a > conveyor/a.sh' 'case pattern ) inside cmdsub must not pop subshell' 'an in-place write to'
check_4046 "$T/p" "$T/p" 0 'cd /tmp && echo a > /tmp/x && echo b > conveyor/b.sh' 'cd stays active along the same && chain'
check_4046 "$T/p" "$T/p" 0 'cd /tmp; V=$(true; cd "'"$T/p"'"; ls); echo a > conveyor/a.sh' 'subshell cd back to repo must not disturb outer /tmp'
# Bug (E12): fd dup touching closing ) or backtick in a tracked subfolder must not be read as a file write.
check_4046 "$T/p" "$T/p" 0 'cd conveyor && out=$(ls 2>&1)' '2>&1 touching closing ) is an fd dup'
check_4046 "$T/p" "$T/p" 0 'cd conveyor && out=$(ls 2>&-)' '2>&- touching closing ) is an fd close'
check_4046 "$T/p" "$T/p" 0 'cd conveyor && out=`ls 2>&1`' '2>&1 touching closing backtick is an fd dup'
check_4046 "$T/p" "$T/p" 0 'cd conveyor && (ls 2>&1)' '2>&1 inside subshell parens is an fd dup'
check_4046 "$T/p" "$T/p" 2 "cd conveyor && echo a >& '1)'" 'quoted literal 1) stays a file write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd conveyor && echo a >&1\)' 'escaped literal 1) stays a file write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd conveyor && echo a >&"1)"' 'double-quoted literal 1) stays a file write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 "cd conveyor && echo a >&'1\`'" 'quoted literal 1 backtick stays a file write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 "cd conveyor && echo a > '1)'" '> to 1) stays a file write' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'cd conveyor && echo a >&1) > a.sh' 'redirect after fd dup closing ) stays blocked' 'an in-place write to'
# Bug (E13): cd_seg_leave and _cd_read_tok must jump over large quoted arguments under LC_ALL=C.
LC_BIG="python3 -c '$(printf 'x%.0s' $(seq 1 45000))'"
LC_ALL=C.UTF-8 check_large_heredoc '45 KB quoted arg in UTF-8 locale passes quickly' 0 "$LC_BIG"
# Bug (E3): sed -i / perl -i operand loop must ignore unquoted redirect words after cd, while still checking quoted names.
check_4046 "$T/p" "$T/p" 0 "cd conveyor/tests && sed -i 's/a/b/' /tmp/x.txt 2>&1" 'sed -i ignores 2>&1 after cd'
check_4046 "$T/p" "$T/p" 0 "cd conveyor/tests && sed -i 's/a/b/' /tmp/x.txt 2>/dev/null" 'sed -i ignores 2>/dev/null after cd'
check_4046 "$T/p" "$T/p" 0 "cd conveyor/tests && sed -i 's/a/b/' /tmp/x.txt 2> /dev/null" 'sed -i ignores separate 2> /dev/null after cd'
check_4046 "$T/p" "$T/p" 0 "cd conveyor/tests && perl -i -pe 's/a/b/' /tmp/x.txt 2>&1" 'perl -i ignores 2>&1 after cd'
check_4046 "$T/p" "$T/p" 2 "cd conveyor/tests && sed -i 's/a/b/' '2>&1'" 'quoted literal 2>&1 in tracked folder stays blocked' 'an in-place write to'
# Bug (E5): a nested worktree inside an ignored folder of the main checkout must be judged as itself, not the parent.
echo '.claude/worktrees/' > "$T/p/.gitignore"
git -C "$T/p" add .gitignore && git -C "$T/p" -c user.name=test -c user.email=test@example.com commit -qm ignore
git -C "$T/p" worktree add -q -b nwa "$T/p/.claude/worktrees/A"
git -C "$T/p" worktree add -q -b nwb "$T/p/.claude/worktrees/B"
mkdir -p "$T/p/.claude/worktrees/B/conveyor"
# Relative paths hit src_form's worktrees() deepest-match check even when $T lives under /tmp.
check_4046 "$T/p/.claude/worktrees/A" "$T/p/.claude/worktrees/A" 2 'echo a > ../B/conveyor/a.sh' 'nested worktree B write from A stays blocked' 'an in-place write to'
check_4046 "$T/p" "$T/p" 2 'echo a > .claude/worktrees/B/conveyor/a.sh' 'nested worktree B write from main stays blocked' 'an in-place write to'
# Unbounded search refusals at checkout root, partial last-segment globs/braces (E7), and .. in braces (E9).
check_4046 "$T/p" "$T/p" 2 'grep -rn x . | head' 'root search with .' 'unbounded path: .'
check_4046 "$T/p" "$T/p" 2 'grep -rn x */*' 'two-level glob with no fixed folder' 'unbounded path: */*'
check_4046 "$T/p" "$T/p" 2 'grep -rn x /*/*' 'glob at filesystem root' 'unbounded path: /*/*'
check_4046 "$T/p" "$T/p" 0 'rg -n foo *.md' 'non-bare glob at checkout root passes as on main'
check_4046 "$T/p" "$T/p" 0 'rg -n foo {conveyor,docs}' 'plain brace list at checkout root passes as on main'
check_4046 "$T/p" "$T/p" 0 'grep -rn x foo*' 'prefixed glob at checkout root passes as on main'
check_4046 "$T/p" "$T/p" 0 'rg -n foo *.{sh,md}' 'extension brace glob at checkout root passes'
check_4046 "$T/p" "$T/p" 0 'grep -rn x conveyor/{tests,docs}' 'plain brace list under subfolder passes'
check_4046 "$T/p" "$T/p" 2 'grep -rn x conveyor/*/../*' '.. after glob escapes fixed prefix' 'unbounded path: conveyor/*/../*'
check_4046 "$T/p" "$T/p" 2 'grep -rn x conveyor/{tests,../..}' '.. ending a brace alternative escapes subfolder' 'unbounded path:'
check_4046 "$T/p" "$T/p" 2 'grep -rn x {conveyor,..}' '.. in brace at root escapes checkout' 'unbounded path:'
check_4046 "$T/p" "$T/p" 2 'grep -rn x {.,conveyor}' '. in brace at root searches checkout' 'unbounded path:'
check_4046 "$T/p" "$T/p" 2 'grep -rn x {conveyor,/}' '/ in brace at root searches filesystem root' 'unbounded path:'
check_4046 "$T/p" "$T/p" 2 'grep -rn x {conveyor,}' 'empty brace alternative at root searches checkout' 'unbounded path:'
check_4046 "$T/p" "$T/p" 2 'grep -rn x conveyor/tests/../../*/*' '.. resolving to checkout root' 'unbounded path:'
check_4046 "$T/p" "$T/p" 0 'grep -rn x conveyor/tests/../*/*' '.. resolving to tracked subfolder'
# Simple bare `grep -rn x .` in a checkout is rewritten as unbounded path rather than passing raw.
rc_dot=0
jq -cn --arg c 'grep -rn x .' --arg d "$T/p" --arg sid "$sid" '{tool_input: {command: $c}, cwd: $d, session_id: $sid}' \
  | (cd "$T/p" && env -u AWS_PROFILE CONVEYOR_CARD='' CONVEYOR_PROJECT_DIR="$T/p" CLAUDE_CONFIG_DIR="$T" bash "$HOOK") > "$T/out" 2> "$T/err" || rc_dot=$?
if [ "$rc_dot" = 2 ] && grep -qF 'unbounded path: .' "$T/err"; then echo 'ok   #4046 grep -rn x . blocked'
elif [ "$rc_dot" = 0 ] && jq -e '.hookSpecificOutput.permissionDecisionReason | contains("unbounded path (.)")' "$T/out" >/dev/null; then echo 'ok   #4046 grep -rn x . rewritten as unbounded'
else echo "FAIL #4046 grep -rn x . (exit $rc_dot, out: $(cat "$T/out"), err: $(cat "$T/err"))"; FAIL=1; fi
# Bug (#4536): a card command with no file operand waited forever on a terminal or open pipe stdin.
echo '{}' > "$pack"
printf 'from-file\n' > "$T/stdin.txt"
# Run <cmd> with stdin kept open as a pipe and as a PTY; fail if it blocks past 5 s or exits non-zero.
check_open_stdin() { # <label> <wrapped-command> <want-rc>
  python3 - "$1" "$2" "$3" "$T/p" "$T" <<'PY'
import os, pty, subprocess, sys
label, cmd, want_rc, cwd, tmp = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
env = {**os.environ, "TMPDIR": tmp, "CONVEYOR_BRIEFS": tmp}
for kind in ("pipe", "pty"):
    if kind == "pipe":
        r, w = os.pipe()
        extra = {}
    else:
        w, r = pty.openpty()
        extra = {"start_new_session": True}
    try:
        p = subprocess.run(["bash", "-c", cmd], cwd=cwd, env=env, stdin=r, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5, **extra)
    except subprocess.TimeoutExpired:
        print(f"FAIL #4536 {label} ({kind} stdin): command hung waiting for input")
        sys.exit(1)
    finally:
        os.close(r)
        os.close(w)
    if p.returncode != want_rc:
        print(f"FAIL #4536 {label} ({kind} stdin): exit {p.returncode}, wanted {want_rc}, out={p.stdout!r}, err={p.stderr!r}")
        sys.exit(1)
PY
}
tail_cmd='tail -n 20 $(ls /nothing 2>/dev/null) || true'
for mode in wrapped whole nopack; do
  [ "$mode" = nopack ] && rm -f "$pack" || echo '{}' > "$pack"
  whole=0; [ "$mode" = whole ] && whole=1
  if run_hook "$tail_cmd" CONVEYOR_CARD=c1 CONVEYOR_WHOLE="$whole" CONVEYOR_DEADLINE='' &&
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") &&
    [[ $wrapped == $'exec < /dev/null\n'* ]] &&
    jq -e '(.hookSpecificOutput.additionalContext // "") == "" and (.hookSpecificOutput.permissionDecisionReason // "") == ""' "$T/out" >/dev/null &&
    check_open_stdin "tail $mode" "$wrapped" 0; then
    echo "ok   #4536 tail $mode ends immediately on pipe and pty"
  else echo "FAIL #4536 tail $mode (out: $(cat "$T/out"), err: $(cat "$T/err"))"; FAIL=1; fi
done
echo '{}' > "$pack"
check_io() { # <whole> <cmd> <want>
  local got='' wrapped
  if run_hook "$2" CONVEYOR_CARD=c1 CONVEYOR_WHOLE="$1" CONVEYOR_DEADLINE='' &&
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") &&
    [[ $wrapped == $'exec < /dev/null\n'* ]] &&
    got=$(cd "$T/p" && TMPDIR="$T" CONVEYOR_BRIEFS="$T" bash -c "$wrapped") &&
    [ "$got" = "$3" ]; then
    echo "ok   #4536 whole=$1 $2"
  else echo "FAIL #4536 whole=$1 $2 (got: ${got-}, want: $3, out: $(cat "$T/out"))"; FAIL=1; fi
}
for whole in 0 1; do
  check_io "$whole" "printf 'a\n' | cat" a
  check_io "$whole" "$(printf "cat <<'X'\nhello\nX")" hello
  check_io "$whole" "cat < '$T/stdin.txt'" from-file
done
# Unwrapped cd (CONVEYOR_WHOLE=1) still leaves the shell in docs.
if run_hook 'cd docs' CONVEYOR_CARD=c1 CONVEYOR_WHOLE=1 CONVEYOR_DEADLINE='' &&
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") &&
  [[ $wrapped == $'exec < /dev/null\n'* ]] &&
  (cd "$T/p" && eval "$wrapped" && [[ $PWD == "$T/p/docs" ]]); then
  echo 'ok   #4536 unwrapped cd docs keeps cwd'
else echo "FAIL #4536 unwrapped cd docs (out: $(cat "$T/out"))"; FAIL=1; fi
# Early search.sh rewrite (rg -f - with no pack) also starts with exec < /dev/null and ends immediately on open stdin.
rm -f "$pack"
if run_hook 'rg -f -' CONVEYOR_CARD=c1 CONVEYOR_WHOLE=0 CONVEYOR_DEADLINE='' &&
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' "$T/out") &&
  [[ $wrapped == $'exec < /dev/null\n( set -o pipefail;'* ]] &&
  check_open_stdin 'rg -f -' "$wrapped" 1; then
  echo 'ok   #4536 search rewrite closes stdin'
else echo "FAIL #4536 search rewrite (out: $(cat "$T/out"), err: $(cat "$T/err"))"; FAIL=1; fi
echo '{}' > "$pack"
# Outside a card session, commands are not rewritten with exec < /dev/null.
if run_hook "cat '$T/stdin.txt'" CONVEYOR_CARD='' CONVEYOR_DEADLINE='' &&
  ! grep -qF 'exec < /dev/null' "$T/out"; then
  echo 'ok   #4536 non-card session unchanged'
else echo "FAIL #4536 non-card session was rewritten (out: $(cat "$T/out"))"; FAIL=1; fi
# Bug (#4687, D1): chained rg over checkout root, non-recursive grep with glob (and -r as pattern after -e/--),
# recursive grep refusals without 2026-09-10, and standalone rg rewrite preserved without retargeting outside paths.
# Fixture HOME with a git repo under repos/ keeps ~/repos/* unbounded regardless of the host's $HOME.
mkdir -p "$T/home/repos/a/.git"
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 "cd $T/p; rg -n foo . | cut -c1-9; rg -n a docs | head" 'chained rg over checkout root passes'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'echo ok; grep -l x ~/repos/*/package.json' 'chained non-recursive grep with glob passes'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'grep -l -e -r x ~/repos/*/package.json' '-r after -e is pattern, not recursive flag'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'grep -l -- -r ~/repos/*/package.json' '-r after -- is operand, not recursive flag'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'grep -er x ~/repos/*/package.json' 'r attached to -e is pattern, not recursive flag'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'rg -n foo /' 'standalone rg on / passes without retargeting'
HOME="$T/home" check_4046 "$T/p" "$T/p" 0 'rg -n foo ..' 'standalone rg on .. passes without retargeting'
for cmd in 'grep -rn x ~' 'grep -re x ~' 'grep --recursive x ~' 'grep -rn x / | head' 'grep -rn x .. | head'; do
  HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "$cmd" 'recursive grep stays refused' 'unbounded path:'
  if grep -qF '2026-09-10' "$T/err"; then echo "FAIL #4687 $cmd refusal still mentions 2026-09-10"; FAIL=1; fi
done
for cmd in 'rg -n foo' 'rg -n foo .'; do
  rc_rg=0
  jq -cn --arg c "$cmd" --arg d "$T/p" --arg sid "$sid" '{tool_input: {command: $c}, cwd: $d, session_id: $sid}' \
    | (cd "$T/p" && env -u AWS_PROFILE -u CDPATH HOME="$T/home" CONVEYOR_CARD='' CONVEYOR_PROJECT_DIR="$T/p" CLAUDE_CONFIG_DIR="$T" bash "$HOOK") > "$T/out" 2> "$T/err" || rc_rg=$?
  if [ "$rc_rg" = 0 ] && jq -e '.hookSpecificOutput.updatedInput.command | contains("head -n 200")' "$T/out" >/dev/null; then
    echo "ok   #4687 standalone $cmd rewritten"
  else echo "FAIL #4687 standalone $cmd (exit $rc_rg, out: $(cat "$T/out"), err: $(cat "$T/err"))"; FAIL=1; fi
done
# Bug (#4687, D2): quoted heredocs written to files or non-shell programs were read as commands by search_text(),
# causing priv_check_guard() and search.sh to refuse prose naming conveyor/privacy/check.sh or grep -rn.
check_priv 0 "cat > $T/issue.md <<'EOF'
# Notes
bash conveyor/privacy/check.sh
EOF
echo done" 'quoted heredoc written to a file followed by another command is data'
check_priv 0 "cat > $T/issue.md <<-'EOF'
	conveyor/privacy/check.sh
EOF" 'tab-stripped quoted heredoc written to a file is data'
check_priv 0 "cat > $T/msg.py <<'EOF'
msg = \"\"\"
conveyor/privacy/check.sh
\"\"\"
print(msg)
EOF
python3 $T/msg.py" 'Python file with conveyor/privacy/check.sh in a string is data'
check_priv 0 "python3 - <<'EOF'
msg = 'bash conveyor/privacy/check.sh'
print(msg)
EOF" 'Python stdin heredoc mentioning conveyor/privacy/check.sh is data'
check_priv 0 "cat > $T/dead.sh <<'EOF'
bash conveyor/privacy/check.sh
EOF
echo done" 'quoted heredoc script written but not run is data'
check_priv 0 "cat > $T/ok.sh <<'EOF'
printf ok | bash conveyor/privacy/check.sh
EOF
bash $T/ok.sh" 'generated script piping stdin into privacy/check.sh passes'
check_priv 0 "cat > $T/note.md <<'EOF'
grep -rn x ~
EOF
echo done" 'quoted heredoc naming recursive grep followed by echo is data'
check_priv 0 "cat <<'EOF'
\$(grep -rn x ~)
EOF
echo done" 'substitution inside quoted heredoc is data'
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "cat <<EOF
\$(grep -rn x ~)
EOF
echo done" 'substitution inside unquoted heredoc still executes' 'unbounded path:'
check_priv 0 "cat <<'A' <<'B'
bash conveyor/privacy/check.sh
A
grep -rn x ~
B
echo done" 'multiple quoted heredocs on one line are skipped in order'
check_priv 2 "bash <<'EOF'
bash conveyor/privacy/check.sh
EOF" 'direct Bash heredoc running bare privacy/check.sh must be refused'
check_priv 2 "ssh devhost 'bash -s' <<'EOF'
bash conveyor/privacy/check.sh
EOF" 'SSH shell heredoc running bare privacy/check.sh must be refused'
check_priv 2 "cat <<'EOF' | bash
bash conveyor/privacy/check.sh
EOF" 'heredoc piped to bash running bare privacy/check.sh must be refused'
check_priv 2 "cat > $T/run.sh <<'EOF'
bash conveyor/privacy/check.sh
EOF
bash $T/run.sh" 'generated script run in same command with bare privacy/check.sh must be refused'
check_priv 2 "cat > $T/rel.sh <<'EOF'
bash ../privacy/check.sh
EOF
cd conveyor/lib && bash $T/rel.sh" 'generated script respects cwd when resolving privacy/check.sh'
check_priv 2 "eval \"\$(cat <<'EOF'
bash conveyor/privacy/check.sh
EOF
)\"" 'eval running a heredoc with bare privacy/check.sh must be refused'
check_priv 0 "cat > $T/cdin.sh <<'EOF'
cd ../privacy
EOF
cd conveyor/lib && bash $T/cdin.sh && bash check.sh" 'cd inside executed script body does not leak to outer privacy check'
# Bug (E1, E2): variable paths with trailing syntax errors or reassignment must not bypass priv_check_guard.
check_priv 2 "cat > $T/e1.sh <<'EOF'
bash conveyor/privacy/check.sh
exit 0
'
EOF
F=$T/e1.sh; bash \"\$F\"" 'E1 bare privacy/check.sh before unclosed quote via var must be refused'
check_priv 2 "S=$T/a.sh; cat > \"\$S\" <<'EOF'
echo safe
EOF
cat > $T/b.sh <<'EOF'
bash conveyor/privacy/check.sh
EOF
S=$T/b.sh; bash \"\$S\"" 'E2 reassigned variable path running bare privacy/check.sh must be refused'
# Bug (E3): closing an unquoted heredoc that held a command substitution must emit a newline before the next command.
check_priv 2 "cat <<EOF
\$(echo hi)
EOF
bash conveyor/privacy/check.sh" 'E3 bare privacy/check.sh after unquoted heredoc with substitution must be refused'
check_priv 2 "cat <<A; cat <<'B'
\$(echo hi)
A
body
B
bash conveyor/privacy/check.sh" 'E3 bare privacy/check.sh after unquoted then quoted heredoc must be refused'
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "cat <<EOF
\$(echo hi)
EOF
grep -rn x ~" 'E3 unbounded grep after unquoted heredoc with substitution must be refused' 'unbounded path:'
# Bug (E4): outer heredoc queue must be saved across command substitutions so commands inside or after them are not swallowed.
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "cat <<'EOF' \"\$(echo hi
grep -rn x ~)\"
body
EOF" 'E4 unbounded grep inside header command substitution must be refused' 'unbounded path:'
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "cat <<'OUTER' \"\$(cat <<'INNER'
inner
INNER
)\"
outer
OUTER
grep -rn x ~" 'E4 unbounded grep after nested heredoc in header substitution must be refused' 'unbounded path:'
# Bug (E5): appended shell bodies must reset to the initial cwd so a later outer cd cannot corrupt their directory.
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "bash <<'EOF'
grep -rn x .
EOF
cd conveyor/tests" 'E5 later outer cd must not make grep -rn x . inside bash heredoc appear bounded' 'unbounded path:'
check_priv 2 "cat > $T/e5.sh <<'EOF'
bash check.sh
EOF
cd conveyor/privacy && bash $T/e5.sh && cd $T" 'E5 later outer cd /tmp must not hide bare privacy/check.sh inside script'
# Bug (E6): cd inside a child script must not leak into a later child script in the same command.
check_priv 2 "cat > $T/c1.sh <<'EOF'
cd $T
EOF
cat > $T/c2.sh <<'EOF'
bash check.sh
EOF
cd conveyor/privacy && bash $T/c1.sh && bash $T/c2.sh" 'E6 cd in first child script must not hide bare privacy/check.sh in second child script'
# Bug (h04da0a721c21): _st_open/_st_close dropped BD across $(...), closing outer $(...) early and swallowing commands.
check_priv 2 'echo "$( ( cat <<OUTER
$(cat <<'\''INNER'\''
inner
INNER
)
OUTER
); bash conveyor/privacy/check.sh )"' 'h04da0a721c21 nested heredoc in unquoted heredoc must not swallow bare privacy/check.sh'
check_priv 0 'echo "$( ( cat <<OUTER
$(cat <<'\''INNER'\''
inner
INNER
)
OUTER
); echo safe )"' 'h04da0a721c21 benign command after nested heredoc passes'
# Bug (h4037730199b7): pushd, cd -P, cd --, bare cd, and pushd ~ before shell heredoc bypassed guards.
check_priv 2 "pushd conveyor/privacy && bash <<'EOF'
bash check.sh
EOF" 'h4037730199b7 pushd before shell heredoc must enforce privacy/check.sh'
check_priv 2 "cd -P conveyor/privacy && bash <<'EOF'
bash check.sh
EOF" 'h4037730199b7 cd -P before shell heredoc must enforce privacy/check.sh'
check_priv 2 "cd -- conveyor/privacy && bash <<'EOF'
bash check.sh
EOF" 'h4037730199b7 cd -- before shell heredoc must enforce privacy/check.sh'
HOME="$T/home" check_4046 "$T/p/conveyor/lib" "$T/p" 2 "pushd ~ && bash <<'EOF'
grep -rn x .
EOF" 'h4037730199b7 pushd ~ before shell heredoc must refuse unbounded grep' 'unbounded path:'
HOME="$T/home" check_4046 "$T/p/conveyor/lib" "$T/p" 2 "cd && bash <<'EOF'
grep -rn x .
EOF" 'h4037730199b7 bare cd before shell heredoc must refuse unbounded grep' 'unbounded path:'
# Bug (E1): popd omitted from cd_target() left cwd stuck at the pushd target for shell heredocs.
HOME="$T/home" check_4046 "$T/p" "$T/p" 2 "pushd conveyor/lib && popd && bash <<'EOF'
grep -rn x .
EOF" 'E1 pushd then popd before shell heredoc must refuse unbounded grep' 'unbounded path:'
check_4046 "$T/p/conveyor/privacy" "$T/p" 2 "pushd /tmp && popd && bash <<'EOF'
bash check.sh
EOF" 'E1 pushd /tmp then popd before shell heredoc must enforce privacy/check.sh' 'privacy/check.sh'
# Bug (E2): cd - / pushd +1 cleared cwd to "" instead of "-", keeping SEARCH_BASE bounded in search.sh.
HOME="$T/home" check_4046 "$T/p/conveyor/lib" "$T/p" 2 "cd - && bash <<'EOF'
grep -rn x .
EOF" 'E2 cd - from bounded subdir before shell heredoc must refuse unbounded grep' 'unbounded path:'
HOME="$T/home" check_4046 "$T/p/conveyor/lib" "$T/p" 2 "pushd +1 && bash <<'EOF'
grep -rn x .
EOF" 'E2 pushd +1 from bounded subdir before shell heredoc must refuse unbounded grep' 'unbounded path:'
exit $FAIL
