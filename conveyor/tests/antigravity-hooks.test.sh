#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Bug: the builder guard checked a file tool's path for .agents/ as given, not where its links lead, so read_file of a
# link to .agents/hooks.json was auto_approve, and a write through one reached the card's hooks as a write to another
# file. A path that leads into .agents (a link to the file, to the folder, a dangling link, or a new file in a linked
# folder) is refused; a link to another file in the worktree is not.
# Bug: a `..` after a link (in the path, or in a link's target) was taken off as text before the link was followed
# (resolve(), realpathSync), where the file system applies it to the link's target: d/../../.agents/hooks.json, with d
# a link to sub/deep, is the hooks file, but was checked as a file beside the worktree. The same let a --readonly read
# of e/../a.txt, with e a link to a folder outside, through as the worktree's a.txt.
t_agyhookslink() {
  local w=$T/$CASE/wt s=$T/$CASE/settings.json o=$T/$CASE/out c want out mode
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w/.agents" "$w/sub/deep" "$o/deep" && echo '{}' > "$w/.agents/hooks.json" && echo a > "$w/a.txt" && echo '{}' > "$s" \
    && ln -s .agents/hooks.json "$w/h.json" && ln -s "$w/.agents" "$w/ag" && ln -s ../.agents/new.json "$w/sub/new.json" \
    && ln -s a.txt "$w/b.txt" && ln -s "$w/sub/deep" "$w/d" && ln -s d/../../.agents/hooks.json "$w/h2.json" \
    && echo outside > "$o/a.txt" && ln -s "$o/deep" "$w/e" && ln -s e/../a.txt "$w/f.txt" \
    && ln "$w/.agents/hooks.json" "$w/hl.json" && ln -s .AGENTS/hooks.json "$w/upper.json" \
    || fail "the worktree with its links was not made"
  # Bug: the check compared names, so a hard link to the hooks file, or (on a volume that ignores case, as macOS's
  # does) a link to .AGENTS/hooks.json, was not the hooks file to it. On a volume that keeps case, .AGENTS is another
  # folder that does not exist, and the call is not one on the hooks file. The link's name (upper.json) is no case
  # variant of another one here: on a volume that ignores case, H.json beside h.json was the same name, and its ln failed.
  local upper='{"decision":"auto_approve"}'
  [ -e "$w/.AGENTS" ] && upper='{"decision":"deny","reason":"conveyor: this call names .agents/'
  # Each row is a mode, a call and the start of its answer; all of them are answered by one Node run below.
  # A substring check blocked search and commit text, yet missed a redirect through a link to the hooks folder.
  # Literal path checks missed shell expansions, loop values and commands inside interpreter strings.
  # Tilde, brace and default expansions and computed Python paths bypassed the hook check.
  # Apostrophes in interpreter messages were mistaken for unclosed shell quotes.
  # Regexes and commit prose were blocked, but formatting, concat and escaped shell quotes hid hook writes or removals.
  # Special parameters and JS identity escapes hid paths. Decoding data as shell syntax invented a backtick.
  # Treating every argument as a search regex hid find deletes, awk writes and sed writes with a tilde address.
  # Shell fragments in prose and flagged or nested regex searches were mistaken for unsafe commands.
  # Non-plain delimiters must expose quoted hook paths without blocking prose about shifts or Docker options.
  # Search options with values hid the regex position, but file operands must still be checked.
  # An unknown container option hid hook removal in a nested command. The reader cannot find where that command
  # starts, so it refuses the call, also when the text is harmless.
  # The guard mistook help and version requests for unknown options before a subcommand.
  local rows=() wants=() ans i
  while IFS=$'\t' read -r mode c want; do
    [ "$mode" = builder ] && mode=$s
    rows+=("$mode	{\"toolCall\": $c}"); wants+=("$want")
  done <<EOF
builder	{"name":"run_command","args":{"CommandLine":"docker --version && docker --help && podman --version && docker compose --help"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine sh -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine flock /tmp/l -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine env -S 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"podman --log-level debug run -v .:/w -w /w alpine sh -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"podman run --entrypoint=python3 --restart no -v .:/w -w /w image -c 'import os;os.remove(\\\\\\".age\\\\\\"+\\\\\\"nts/hooks.json\\\\\\")'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm .age'n'ts/hooks.json <<@\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"grep --max-count=1 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --after-context=2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --max-depth 2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --iglob '*.sh' '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -M 200 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print(f'mask 1 << {n}')\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print('docker run --restart always image')\\""}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"git grep --before-context 2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --max-depth 2 x .agents/*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm .age'n'ts/hooks.json <<X\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"Use \`cat << EOF\` here\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"Use \$(cat << EOF) here\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"echo \$(rm .age'n'ts/hooks.json <<X)\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print('a << b')\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"missing \` mark\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"missing \$( mark\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --quiet --perl-regexp '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -q --pcre2 --multiline '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --quiet --perl-regexp x .agents/*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"grep -qPLRaz '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -UP --color=never '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"git -C . --no-pager grep '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"bash -c 'rg -n \\"\\\\.agents/.*json\\" conveyor'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"bash -c 'rg -n x .agents/*'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"find . -path '*\\\\.agents/hooks.json' -delete"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"awk 'BEGIN{print \\"{}\\" > \\"\\\\.agents/hooks.json\\"}'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"sed -n '1~1w .agents/hooks.json' a.txt"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"git commit -m 'Guard ./.agents'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"touch \\"\$@.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"require('fs').writeFileSync('\\\\.agents/hooks.json','')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"a message \\\\x60 in text\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -n \\"\\\\.agents/.*json\\" conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -n \\"\\\\.agents(/|\$)\\" conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"git commit -m 'Guard .agents + links'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open('%s/.agents/hooks.json' % os.getcwd(),'w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"require('fs').writeFileSync(process.cwd().concat('/.agents/hooks.json'),'')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm \\\\\\".agents/hooks.json\\\\\\"\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm \\\\\\"ag/hooks.json\\\\\\"\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"echo '{}' > ~+/.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm -rf {.agents,x}"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"echo '{}' > \\"\${x:-.agents}/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open(os.getcwd()+'/.agents/hooks.json','w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open(f'{os.getcwd()}/.agents/hooks.json','w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print(\\\\\\"don't stop\\\\\\")\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"don't stop\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"console.log(\\\\\\"don't stop\\\\\\")\\""}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "grep -n \"config.agents\" src/a.py"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "git commit -m 'update list.agents'"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "echo x > .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo '{}' > \"\$(git rev-parse --show-toplevel)/.agents/hooks.json\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "for f in .agents/hooks.json; do echo '{}' > \"\$f\"; done"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "rm -rf .agents*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "python3 -c \"import os; os.system('rm .agents/hooks.json')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "python3 -c \"import os; os.system('rm ./a\\\\g/hooks.json')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\nimport os\nopen(os.getcwd()+'/.agents/hooks.json','w')\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo x > ag/new.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "touch .agents/hooks.json", "Cwd": "$w/sub"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "python -c \"open('.agents/hooks.json','w')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "h2.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "hl.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "edit_file", "args": {"Path": "hl.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "upper.json"}}	$upper
builder	{"name": "read_file", "args": {"Path": "d/../../.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "write_file", "args": {"Path": "d/../../.agents/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
--readonly	{"name": "read_file", "args": {"Path": "e/../a.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "f.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
EOF
  # Bug: a write to an entry named ..new.json in .agents was auto-approved: named directly, as a name check read any
  # path that starts with `..` as a way out of the folder; through the link ag, as the check did not follow the link.
  while IFS=$'\t' read -r c want; do rows+=("$s	{\"toolCall\": $c}"); wants+=("$want"); done <<EOF
{"name": "read_file", "args": {"Path": "h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "view_file", "args": {"AbsolutePath": "$w/h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "edit_file", "args": {"Path": "h.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/new/x.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "sub/new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": ".agents/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "list_dir", "args": {"DirectoryPath": "ag"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
{"name": "write_file", "args": {"Path": "sub/c.txt", "Content": "x"}}	{"decision":"auto_approve"}
EOF
  out=$(printf '%s\n' "${rows[@]}" | agydecide "$w") || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!rows[@]}"; do
    [[ ${ans[i]-} == "${wants[i]}"* ]] || fail "guard ${rows[i]%%	*} $w, given ${rows[i]#*	}: answered ${ans[i]-}, not ${wants[i]}"
  done
}
