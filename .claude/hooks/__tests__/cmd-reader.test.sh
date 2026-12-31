#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tests conveyor/guards/lib/cmd-reader.sh: separates executed programs and decoded arguments from quoted data and
# non-shell here-documents, while still expanding shells, eval, ssh, interpreters, substitutions, and written scripts.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
. "$SRC/conveyor/guards/lib/cmd-reader.sh" || { echo "FAIL cmd-reader.sh could not be sourced"; exit 1; }
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh"

# Stop a recursive reader before the formatter accumulates thousands of records.
bounded_read() (
  set -o pipefail
  timeout 5 bash -c '. "$1" && cmd_read "$2"' _ "$SRC/conveyor/guards/lib/cmd-reader.sh" "$1" |
    head -c 65536
)

# Join each record as `kind:a|b|c` separated by ` ;; `.
format_records() {
  local kind argc i w out='' rec=''
  while IFS= read -r -d '' kind && IFS= read -r -d '' argc; do
    rec="$kind:"
    for ((i = 0; i < argc; i++)); do
      IFS= read -r -d '' w || break
      [ "$i" = 0 ] && rec+="$w" || rec+="|$w"
    done
    [ -z "$out" ] && out=$rec || out+=" ;; $rec"
  done
  printf '%s' "$out"
}

check() {
  local label=$1 want=$2 cmd=$3 got
  if got=$(set -o pipefail; "${4:-cmd_read}" "$cmd" | format_records) && [ "$got" = "$want" ]; then
    PASS=$((PASS + 1)); echo "ok   $label"
  else
    FAIL=$((FAIL + 1)); echo "FAIL $label (expected [$want], got [$got])$(said)"
  fi
}

check_has() {
  local label=$1 needle=$2 cmd=$3 got
  if got=$(set -o pipefail; "${4:-cmd_read}" "$cmd" | format_records) && [[ $got == *"$needle"* ]]; then
    PASS=$((PASS + 1)); echo "ok   $label"
  else
    FAIL=$((FAIL + 1)); echo "FAIL $label (expected substring [$needle], got [$got])$(said)"
  fi
}

# Bug (#4047): quoted search text inside a for loop was read as a command instead of an argument to gh.
check "for loop with quoted search argument keeps gh and its argument" \
  "cmd:gh|issue|list|--search|pip install x" \
  'for i in 1 2; do gh issue list --search "pip install x"; done'

# Bug (#4047): escaped backticks in double quotes are literal data, not command substitutions.
check "escaped backticks inside double quotes are data" \
  'cmd:git|grep|-nF|`npm install x`' \
  'git grep -nF "\`npm install x\`"'

# Live command substitution, backticks, and process substitution still execute.
check "command substitution inside double quotes runs" \
  'cmd:npm|install|left-pad ;; cmd:echo|$(npm install left-pad)' \
  'echo "$(npm install left-pad)"'
check "live backticks inside double quotes run" \
  'cmd:npm|install|left-pad ;; cmd:echo|`npm install left-pad`' \
  'echo "`npm install left-pad`"'
check "process substitution runs and keeps its argument position" \
  'cmd:npm|install|left-pad ;; cmd:cat|<(npm install left-pad)' \
  'cat <(npm install left-pad)'

# Bug: ANSI-C $'...' escaped quote closed the quote early and hid the command after `;`.
check "ANSI-C quote with escaped quote keeps command after semicolon" \
  "cmd:echo|'; ;; cmd:npm|install|left-pad" \
  "echo \$'\\';' ; npm install left-pad"
check "ANSI-C hex escape and localized quote decode" \
  "cmd:npm|install|left-pad" \
  "npm \$'\\x69nstall' \$\"left-pad\""

# Quoted non-shell heredoc is data; unquoted heredoc substitution runs; arithmetic << is a shift.
check "quoted heredoc to cat is data" \
  "cmd:cat" \
  $'cat > n.md <<\x27EOF\x27\nnpm install left-pad\nEOF'
check "unquoted heredoc runs command substitution even in single quotes" \
  "cmd:npm|install|left-pad ;; cmd:cat" \
  $'cat <<EOF\n\x27$(npm install left-pad)\x27\nEOF'
check "two quoted heredocs on one line keep order and parse command after" \
  "cmd:cat ;; cmd:pip|install|flask" \
  $'cat <<\x27A\x27 <<\x27B\x27\nA\nB\npip install flask'
check "arithmetic shift << does not open a heredoc" \
  'cmd:echo|$((1 << 2)) ;; cmd:npm|install|left-pad' \
  'echo $((1 << 2)); npm install left-pad'

# Shells, eval, ssh, su, and wrappers recurse into command text.
check "an unfamiliar launcher must pass stdin to bash" \
  "cmd:taskset|-c|0|bash ;; cmd:npm|install|left-pad ;; cmd:bash" \
  "taskset -c 0 bash <<'END'
npm install left-pad
END"
for script in 'bash retry.sh' 'python3 retry.py'; do
  check "$script must pass stdin to ssh" \
    "cmd:systemctl|--user|restart|conveyor-machine.service ;; cmd:${script/ /|}|ssh|devhost" \
    "$script ssh devhost <<'END'
systemctl --user restart conveyor-machine.service
END"
done
check "bash -c recurses into quoted command" \
  "cmd:npm|install|left-pad" \
  'bash -c "npm install left-pad"'
check "sh -lc recurses into quoted command" \
  "cmd:npm|install|left-pad" \
  "sh -lc 'npm install left-pad'"
check "bash -n does not execute -c command" \
  "cmd:bash|-nc|npm install left-pad" \
  'bash -nc "npm install left-pad"'
check "bash -eo pipefail -c skips option value and recurses" \
  "cmd:npm|install|left-pad" \
  'bash -eo pipefail -c "npm install left-pad"'
check "eval recurses into quoted command" \
  "cmd:npm|install|left-pad" \
  'eval "npm install left-pad"'
check "ssh skips options and host then recurses" \
  "cmd:npm|install|left-pad" \
  'ssh -p 22 -o BatchMode=yes devhost "npm install left-pad"'
check "su -c recurses" \
  "cmd:npm|install|left-pad" \
  'su - root -c "npm install left-pad"'
check "sudo and env -S unwrap" \
  "cmd:npm|install|left-pad" \
  'sudo -u app env -S "npm install left-pad"'
check "command -v is lookup, not unwrapped execution" \
  "cmd:command|-v|npm" \
  'command -v npm'

# Heredoc fed to bash, piped to bash, via eval $(cat <<...), and written-then-run script (including .. path).
check "variable stdin paths do not expand the running script exponentially" \
  'cmd:cat ;; cmd:set|-euo|pipefail ;; cmd:cat|$A ;; cmd:bash ;; cmd:bash ;; cmd:bash|/tmp/t.sh' \
  'cat > /tmp/t.sh <<'\''EOF'\''
set -euo pipefail
cat "$A" | bash
bash < "$B"
EOF
bash /tmp/t.sh' bounded_read
check_has "appending to a recursive copy stays bounded and reads the appended command" \
  'cmd:x' \
  'cat > /tmp/t.sh <<'\''EOF'\''
set -euo pipefail
cat "$A" > "$B"
echo x >> "$B"
bash "$B"
bash "$B"
EOF
bash /tmp/t.sh' bounded_read
check "ssh stdin and eval do not reread the active script" \
  'cmd:cat ;; cmd:cat|$F ;; cmd:bash|s' \
  'cat > s <<\EOF
ssh host < "$F"
eval "$(cat "$F")"
EOF
bash s' bounded_read
check "quoted heredoc to bash is parsed as commands" \
  "cmd:npm|install|left-pad ;; cmd:bash" \
  $'bash <<\x27EOF\x27\nnpm install left-pad\nEOF'
check "unquoted heredoc to bash is parsed as commands" \
  "cmd:npm|install|left-pad ;; cmd:bash" \
  $'bash <<EOF\nnpm install left-pad\nEOF'
check "quoted heredoc piped into bash is parsed as commands" \
  "cmd:cat ;; cmd:npm|install|left-pad ;; cmd:bash" \
  $'cat <<\x27EOF\x27 | bash\nnpm install left-pad\nEOF'
check "eval with cat heredoc parses heredoc body as commands" \
  "cmd:cat ;; cmd:npm|install|left-pad" \
  $'eval "$(cat <<\x27EOF\x27\nnpm install left-pad\nEOF\n)"'
check "written script run with .. path is parsed as commands" \
  "cmd:cat ;; cmd:pip|install|flask ;; cmd:bash|d/../d/s.sh" \
  $'cat > d/s.sh <<\x27EOF\x27\npip install flask\nEOF\nbash d/../d/s.sh'
check "echo piped into sh is parsed as commands" \
  "cmd:echo|npm install left-pad ;; cmd:npm|install|left-pad ;; cmd:sh" \
  'echo "npm install left-pad" | sh'
check "here-string to bash is parsed as commands" \
  "cmd:npm|install|left-pad ;; cmd:bash" \
  'bash <<< "npm install left-pad"'

# Interpreters: python -m emits cmd; inline code and stdin heredocs emit code.
check "python3 -m pip install emits cmd" \
  "cmd:pip|install|left-pad" \
  "python3 -m pip install left-pad"
check "python3 -c emits code record" \
  "code:python3|os.system('npm install left-pad')" \
  "python3 -c \"os.system('npm install left-pad')\""
check "node -e emits code record" \
  "code:node|exec('npm install left-pad')" \
  "node -e \"exec('npm install left-pad')\""
check "node -r is require option, not inline code" \
  "cmd:node|-r|./setup.js|app.js" \
  "node -r ./setup.js app.js"
check "python3 heredoc emits code record" \
  $'code:python3|import os\nos.system("npm install left-pad")\n ;; cmd:python3' \
  $'python3 <<\x27EOF\x27\nimport os\nos.system("npm install left-pad")\nEOF'
check "git -c alias with bang recurses" \
  "cmd:npm|install|left-pad ;; cmd:git|-c|alias.d=!npm install left-pad|d" \
  "git -c alias.d='!npm install left-pad' d"

# Compound syntax: case patterns, pipes, ;, &&.
check "case pattern with pipe does not split command" \
  "cmd:npm|install|left-pad ;; cmd:echo|ok" \
  'case "$x" in a|b) npm install left-pad ;; *) echo ok ;; esac'
check "second command after && and ; are both emitted" \
  "cmd:echo|a ;; cmd:echo|b ;; cmd:npm|install|left-pad" \
  'echo "a" && echo "b"; npm install left-pad'

# Malformed inputs emit raw records naming the line and reason so callers fail closed.
check_has "unclosed quote emits raw with line number" \
  "raw:unclosed single quote at line 1|" \
  "npm install 'left-pad"
check_has "unclosed heredoc emits raw with line number" \
  "raw:unclosed heredoc EOF at line 1|" \
  $'bash <<EOF\nnpm install left-pad'
check_has "non-plain heredoc delimiter emits raw with line number" \
  "raw:non-plain heredoc delimiter at line 1|" \
  $'cat <<$(id)\nEOF'

# shells mode (#4687, D2): emits only heredoc and written-script bodies actually run by a shell.
read_shells() {
  local cwd body out=''
  while IFS= read -r -d '' cwd && IFS= read -r -d '' body; do
    [ -z "$out" ] && out="$cwd:$body" || out+=" ;; $cwd:$body"
  done < <(cmd_read "$1" shells)
  printf '%s' "$out"
}
check_shells() {
  local label=$1 want=$2 cmd=$3 got
  got=$(read_shells "$cmd")
  if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); echo "ok   $label"
  else FAIL=$((FAIL + 1)); echo "FAIL $label (expected [$want], got [$got])$(said)"; fi
}
check_shells "shells mode ignores quoted heredoc written to a file" \
  "" \
  $'cat > n.md <<\x27EOF\x27\nconveyor/privacy/check.sh\nEOF\necho done'
check_shells "shells mode ignores Python heredoc" \
  "" \
  $'python3 - <<\x27EOF\x27\nprint("conveyor/privacy/check.sh")\nEOF'
check_shells "shells mode emits direct bash heredoc body" \
  ":conveyor/privacy/check.sh" \
  $'bash <<\x27EOF\x27\nconveyor/privacy/check.sh\nEOF'
check_shells "shells mode emits ssh shell heredoc body" \
  ":conveyor/privacy/check.sh" \
  $'ssh devhost \x27bash -s\x27 <<\x27EOF\x27\nconveyor/privacy/check.sh\nEOF'
check_shells "shells mode emits written script body with cwd" \
  "d:conveyor/privacy/check.sh" \
  $'cat > d/s.sh <<\x27EOF\x27\nconveyor/privacy/check.sh\nEOF\ncd d && bash s.sh'

# Bug (#4687, D3, E1): dynamic fallback suppresses prose-only unclosed/trailing-backslash raw errors
# while still emitting every parsed command; direct execution keeps raw errors.
check_has "dynamic fallback suppresses unclosed quote diagnostic and reads valid script" \
  $'cmd:echo|ok' \
  $'cat > notes.md <<\x27EOF\x27\ndon\x27t parse\nEOF\ncat > s.sh <<\x27EOF\x27\necho ok\nEOF\nbash "$REL"'
got_dyn=$(set -o pipefail; cmd_read $'cat > notes.md <<\x27EOF\x27\ndon\x27t parse\nEOF\ncat > s.sh <<\x27EOF\x27\necho ok\nEOF\nbash "$REL"' | format_records)
if [[ $got_dyn != *raw:* ]]; then PASS=$((PASS + 1)); echo "ok   dynamic fallback emits no raw diagnostic for prose apostrophe"
else FAIL=$((FAIL + 1)); echo "FAIL dynamic fallback emits no raw diagnostic for prose apostrophe (got [$got_dyn])"; fi
check_has "dynamic fallback keeps commands before unclosed quote in same script" \
  $'cmd:systemctl|restart|conveyor-machine.service' \
  $'cat > /tmp/run.sh <<\x27EOF\x27\nsystemctl restart conveyor-machine.service\nexit 0\n\x27\nEOF\nF=/tmp/run.sh; bash "$F"'
check_has "direct execution keeps unclosed quote diagnostic even after dynamic read of same text" \
  $'raw:unclosed double quote at line 2|' \
  $'cat > /tmp/b.sh <<\x27EOF\x27\necho "unclosed\nEOF\nF=/tmp/b.sh; bash "$F"; bash /tmp/b.sh'
# Bug (E2): reassigned variable path must scan all written files instead of only the first write under $S.
check_has "reassigned variable path scans all written files" \
  $'cmd:systemctl|restart|conveyor-machine.service' \
  $'S=/tmp/a.sh; cat > "$S" <<\x27EOF\x27\necho safe\nEOF\ncat > /tmp/b.sh <<\x27EOF\x27\nsystemctl restart conveyor-machine.service\nEOF\nS=/tmp/b.sh; bash "$S"'
# Bug (E6): cd inside a child script must not leak into the next script's cwd in shells mode.
check_shells "shells mode does not leak cd from a child script into the next script" \
  $'conveyor/privacy:cd /tmp\n ;; conveyor/privacy:bash check.sh' \
  $'cat > /tmp/c1.sh <<\x27EOF\x27\ncd /tmp\nEOF\ncat > /tmp/c2.sh <<\x27EOF\x27\nbash check.sh\nEOF\ncd conveyor/privacy && bash /tmp/c1.sh && bash /tmp/c2.sh'
# Bug (h4037730199b7): pushd, bare cd, cd -P/-L/--, and ~ from a non-empty cwd gave wrong heredoc cwd in shells mode.
check_shells "shells mode tracks pushd" \
  "conveyor/privacy:bash check.sh" \
  $'pushd conveyor/privacy && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode ignores pushd -n" \
  "conveyor/privacy:bash check.sh" \
  $'cd conveyor/privacy && pushd -n /tmp && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode tracks cd -P" \
  "conveyor/privacy:bash check.sh" \
  $'cd -P conveyor/privacy && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode tracks cd -L" \
  "conveyor/privacy:bash check.sh" \
  $'cd -L conveyor/privacy && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode tracks cd --" \
  "conveyor/privacy:bash check.sh" \
  $'cd -- conveyor/privacy && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode tracks bare cd as ~" \
  "~:grep -rn x ." \
  $'cd conveyor/lib && cd && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
check_shells "shells mode does not join ~ onto non-empty cwd" \
  "~:grep -rn x ." \
  $'cd conveyor/lib && pushd ~ && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
# Bug (E1/E2): popd was ignored (leaving cwd stuck), and cd - / pushd index / bare pushd cleared cwd to "" instead of "-".
check_shells "shells mode marks cwd unknown on cd -" \
  "-:bash check.sh" \
  $'cd conveyor/privacy && cd - && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode marks cwd unknown on popd" \
  "-:grep -rn x ." \
  $'pushd conveyor/lib && popd && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
check_shells "shells mode ignores popd -n" \
  "conveyor/privacy:bash check.sh" \
  $'pushd conveyor/privacy && popd -n && bash <<\x27EOF\x27\nbash check.sh\nEOF'
check_shells "shells mode marks cwd unknown on pushd stack index" \
  "-:grep -rn x ." \
  $'pushd conveyor/privacy && pushd +1 && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
check_shells "shells mode marks cwd unknown on bare pushd" \
  "-:grep -rn x ." \
  $'cd conveyor/privacy && pushd && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
check_shells "shells mode keeps cwd unknown across relative cd after cd -" \
  "-:grep -rn x ." \
  $'cd - && cd sub && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'
check_shells "shells mode restores cwd on absolute cd after cd -" \
  "/tmp:grep -rn x ." \
  $'cd - && cd /tmp && bash <<\x27EOF\x27\ngrep -rn x .\nEOF'

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
