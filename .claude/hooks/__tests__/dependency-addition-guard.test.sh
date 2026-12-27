#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins how the dependency guard reads a note: the body of a here-document with a quoted end word, given to a command
# that only carries text, is data, so prose in it that names an install is not read as one; while an install beside
# the note, or a note the call runs, is still read. A false block here stops a session writing a plain note.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null XDG_DATA_HOME=$T/data TMPDIR=$T/tmp
# The prefix approval is the owner's: a card session gets none, so the cases are run as the owner's session.
# CONVEYOR_GUARD_BIN selects the Rust guard binary; unset it so guard-dispatch.sh runs the shell path (this fixture
# sets XDG_DATA_HOME=$T/data with no binary there).
unset CONVEYOR_CARD CONVEYOR_GUARD_BIN
mkdir -p "$T/tmp" "$T/conveyor/guards" "$T/.claude/scripts"
# The hook as installed, beside a picker log that approves the packages "requests" and "@types/node" (approval.sh is
# the hook's only reader of the owner's picker answers).
ln -s "$SRC/conveyor/guards/dependency-addition-guard.sh" "$T/conveyor/guards/dependency-addition-guard.sh"
ln -s "$SRC/conveyor/guards/lib" "$T/conveyor/guards/lib"
printf '%s\n' '[ -z "${NO_PICKER:-}" ] || exit 1' '[ "$1" = "Dep requests" ] || [ "$1" = "Dep @types/node" ]' > "$T/.claude/scripts/approval.sh"
HOOK=$T/conveyor/guards/dependency-addition-guard.sh
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
# run <command>: rc=<the hook's exit status>.
run() {
  jq -cn --arg c "$1" --arg d "${2:-$T}" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | CONVEYOR_PROJECT_DIR="$T" bash "$HOOK" >"$T/output" 2>&1
  echo "rc=$?"
}
Q="'"
NOTE="setup${Q}s pip install into the virtualenv"

# Bug #4051: global tools, checkout paths and pip upgrades were treated as new packages, even over SSH.
for cmd in 'npm install -g typescript' 'pip install -e .' 'pip install --upgrade pip' \
  'npm install ./local-pkg' "uv pip install -e '.[dev]'" 'pnpm --global add tool' \
  'pip install -e packages/api' 'uv pip install -e packages/api' 'pip install dist/app.whl' \
  'yarn global add tool' 'bun add -g tool' 'npm --global update tool'; do
  check "$cmd" rc=0 "$(run "$cmd")"
  check "ssh devhost \"$cmd\"" rc=0 "$(run "ssh devhost \"$cmd\"")"
done

# A tool subcommand and lockfile options were mistaken for new packages.
for cmd in 'pnpm exec tool install plugin' 'yarn tool install plugin' \
  'pnpm -w tool install plugin' 'pnpm -r tool install plugin' 'bun --bun tool install plugin' \
  'pnpm --ignore-workspace tool install plugin' 'pnpm --if-present tool install plugin' 'bun --smol tool install plugin' \
  'yarn --offline tool install plugin' 'pnpm install --child-concurrency 1' 'pnpm install --package-import-method copy' \
  'pnpm install --filter web' 'yarn install --cwd sub' 'pnpm install -r' 'pnpm install -w -C sub' \
  'yarn install --network-timeout 100000' 'yarn install --mode skip-build' \
  'pnpm install --reporter append-only' 'pnpm install --loglevel error' 'pnpm install -F web' \
  'bun install --backend copy' \
  "python3 -c \"run('bun exec tool install plugin')\""; do
  check "$cmd" rc=0 "$(run "$cmd")"
done

# An exemption must not clear a second operand or command. Check which name the owner is asked about.
refuses() {
  check "$1" rc=2 "$(NO_PICKER=1 run "$1")"
  check "$1 needs approval for $2" "BLOCKED: adding a new dependency ($2) requires the owner's explicit approval first." "$(head -1 "$T/output")"
}
refuses 'pip install requests' requests
refuses 'npm install -g typescript && npm install left-pad' left-pad
refuses 'ssh devhost "npm install ./local-pkg left-pad"' left-pad
refuses 'pip install --upgrade pip flask' flask
refuses 'uv pip install -e . flask' flask
# Pip option values were mistaken for packages. Only the value is exempt.
for opt in '-c constraints.txt' '-i https://example.com' '--index-url https://example.com' \
  '--extra-index-url https://example.com' '-t ./dest' '--target dest'; do
  check "pip install $opt -r requirements.txt" rc=0 "$(run "pip install $opt -r requirements.txt")"
done
refuses 'pip install -c constraints.txt flask' flask
# Cards have no checkout picker or evidence file.
CONVEYOR_CARD=c1 refuses 'pip install flask' flask
check 'card pip install flask gives a usable next step' 'Please continue without installing it and name the package in your reply.' "$(tail -1 "$T/output")"
# Interpreter prose is data even if another line runs a process.
cmd=$'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["true"])\nprint("Run pip install foo")\nPY'
check "$cmd" rc=0 "$(run "$cmd")"
cmd=$'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["npm", "install", "left-pad"])\nPY'
check "$cmd" rc=2 "$(run "$cmd")"
refuses 'bun add left-pad' left-pad
refuses 'pnpm install --filter web left-pad' left-pad
refuses 'pnpm -w install --child-concurrency 1 --package-import-method copy left-pad' left-pad
# A value before install hid the command. After install only the separate value can be skipped.
refuses 'pnpm -F web install left-pad' left-pad
refuses 'yarn --network-timeout 100000 install --mode skip-build left-pad' left-pad
refuses 'bun --backend copy install --frozen-lockfile left-pad' left-pad
refuses 'ssh devhost "pnpm --reporter append-only install --loglevel=error left-pad"' left-pad
refuses 'bun install left-pad' left-pad
# A workspace named global is not the yarn global subcommand.
refuses 'yarn workspace global add left-pad' left-pad
refuses 'npm install --global --no-global left-pad' left-pad
refuses 'npm install ./local-pkg | pnpm add left-pad' left-pad
refuses $'ssh devhost <<\x27EOF\x27\npip install -e . requests\nEOF' requests
refuses 'npm install ./../outside' ./../outside
ln -s .. "$T/outside"
refuses 'pip install -e ./outside' ./outside
refuses 'pip install -e outside/api' outside/api
refuses 'pip install https://example.com/x.whl' https://example.com/x.whl
# An earlier in-tree target cannot authorize the same spelling after the link moves.
ln -s tmp "$T/local"
check 'pip install ./local' rc=0 "$(run 'pip install ./local')"
unlink "$T/local"
ln -s ../outside.whl "$T/local"
refuses 'pip install ./local' ./local
refuses 'npm install --location global tool && npm install left-pad' left-pad

# A label or search term was mistaken for the program reading the note.
for reader in 'gh issue create --title note --label ssh --body-file -' 'grep -c bash'; do
  check "$reader reads a note" rc=0 "$(run "$reader <<'END'
npm install left-pad
END")"
done
# Bug: a tab between `<<` and the quoted end word read no end word, so the note was read as code and blocked.
check "a note opened with a tab before its quoted end word passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<	${Q}EOF${Q}
$NOTE
EOF")"
# Bug: two here-documents on one line kept only the last end word, so the first body ended at the wrong line and the
# second body was read as code.
check "two notes opened on one line both read as data" rc=0 "$(run "cat <<${Q}A${Q} <<${Q}B${Q}
B
A
$NOTE
B")"
# The two bodies end where bash ends them: an install on the line after the second end word is still read.
check "an install after two notes on one line is still refused" rc=2 "$(run "cat <<${Q}A${Q} <<${Q}B${Q}
A
B
pip install flask")"
# Bug: tee was no sender, so a note it writes was read whole and blocked.
check "a note written with tee passes" rc=0 "$(run "tee d/n.md <<${Q}EOF${Q}
$NOTE
EOF")"
check "a note piped into tee passes" rc=0 "$(run "cat <<${Q}EOF${Q} | tee d/n.md
$NOTE
EOF")"
# Bug: the approval prefix joined the lines with `;`, so the note lost its end line and was read as code.
check "a note after an approved install passes" rc=0 "$(run "CONVEYOR_DEP_APPROVED=1 npm install lodash && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF")"
check "a second install on the next line after an approved one is still refused" rc=2 \
  "$(run "CONVEYOR_DEP_APPROVED=1 npm install lodash
pip install flask")"
# Bug: an install beside the note made the whole call read, so the owner's yes to "Dep requests" did not clear it:
# the note's "into" was read as a package too.
check "a note beside an install the owner approved passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
pip install requests")"
# Bug: the `/` of a scoped package made the whole call read, so the note's "into" was read as a package and the
# owner's yes to "Dep @types/node" did not clear it.
check "a note beside an approved scoped package install passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
npm install @types/node")"
check "a note beside an install the owner did not approve is refused" rc=2 "$(run "cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
pip install flask")"
# A note the call then runs is a script: its install is read.
check "a script written as a note and run in the same call is refused" rc=2 "$(run "cat > d/s.sh <<${Q}EOF${Q}
pip install flask
EOF
bash d/s.sh")"

# Bug (#3787): MultiEdit per-edit edits[].file_path bypassed the guard when top-level file_path was benign,
# a clean first manifest exited before screening later manifests, and unrelated edits polluted manifest checks.
run_json() { printf '%s' "$1" | bash "$HOOK" >/dev/null 2>&1; echo "rc=$?"; }
mkdir -p "$T/sub" "$T/src"
printf '{\n  "name": "app",\n  "version": "1.0.0",\n  "dependencies": {\n    "existing": "1.0.0",\n    "old": "1.0.0"\n  }\n}\n' > "$T/package.json"
printf 'requests==2.31.0\n' > "$T/requirements.txt"
printf '[project]\nname = "app"\ndependencies = ["requests>=2"]\n' > "$T/pyproject.toml"
# Manifest names pass without a picker, but do not approve a second package.
check "pip install requests==2" rc=0 "$(NO_PICKER=1 run 'pip install requests==2')"
refuses 'npm install existing@2 left-pad' left-pad
# An alias or direct URL can install different code under a declared name.
refuses 'npm install existing@npm:left-pad' existing@npm:left-pad
refuses 'npm install existing@github:other/repo' existing@github:other/repo
refuses 'pip install "requests @ https://example.com/x.whl"' 'requests @ https://example.com/x.whl'
# The checkout includes the parent of sub, and a successful cd selects the nested manifest.
check 'pip install -e .. from sub' rc=0 "$(run 'pip install -e ..' "$T/sub")"
check 'npm install existing from sub' rc=0 "$(run 'npm install existing' "$T/sub")"
mkdir -p "$T/packages/a"
printf '%s\n' '{"dependencies":{"foo":"1"}}' > "$T/packages/a/package.json"
check 'cd packages/a && npm install foo' rc=0 "$(run 'cd packages/a && npm install foo')"
refuses 'cd packages/a && npm install existing' existing
check "MultiEdit per-edit package.json adding unapproved dep is refused" rc=2 \
  "$(run_json "$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:$p,old_string:"\"existing\": \"1.0.0\",",new_string:"\"existing\": \"1.0.0\",\n    \"evilpkg\": \"1.0.0\","}]}}')")"
check "MultiEdit per-edit sub/../package.json adding unapproved dep is refused" rc=2 \
  "$(run_json "$(jq -cn --arg p "$T/sub/../package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:$p,old_string:"\"existing\": \"1.0.0\",",new_string:"\"existing\": \"1.0.0\",\n    \"evilpkg\": \"1.0.0\","}]}}')")"
check "MultiEdit per-edit requirements.txt adding unapproved dep is refused" rc=2 \
  "$(run_json "$(jq -cn --arg p "$T/requirements.txt" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.py",edits:[{file_path:$p,old_string:"requests==2.31.0",new_string:"requests==2.31.0\nevilpy==1.0.0"}]}}')")"
check "MultiEdit per-edit pyproject.toml adding unapproved dep is refused" rc=2 \
  "$(run_json "$(jq -cn --arg p "$T/pyproject.toml" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.py",edits:[{file_path:$p,old_string:"\"requests>=2\"",new_string:"\"requests>=2\", \"eviltoml>=1\""}]}}')")"
check "MultiEdit with clean requirements.txt before unapproved package.json is refused" rc=2 \
  "$(run_json "$(jq -cn --arg r "$T/requirements.txt" --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:$r,old_string:"requests==2.31.0",new_string:"requests==2.32.0"},{file_path:$p,old_string:"\"existing\": \"1.0.0\",",new_string:"\"existing\": \"1.0.0\",\n    \"evilpkg\": \"1.0.0\","}]}}')")"
check "MultiEdit valid multi-hunk package.json with benign top-level and unrelated edit passes" rc=0 \
  "$(run_json "$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:"src/a.js",old_string:"foo",new_string:"bar"},{file_path:$p,old_string:"    \"existing\": \"1.0.0\",",new_string:"    \"existing\": \"1.0.0\""},{file_path:$p,old_string:"    \"old\": \"1.0.0\"\n",new_string:""}]}}')")"
check "MultiEdit fallback ignores dep-shaped text from unrelated file edit" rc=0 \
  "$(run_json "$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:"src/a.js",old_string:"foo",new_string:"\"sneaky\": \"1.0.0\""},{file_path:$p,old_string:"missing-anchor",new_string:"// note"}]}}')")"
check "MultiEdit with package.json top-level and only unrelated per-edit path passes" rc=0 \
  "$(run_json "$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{file_path:"src/a.js",old_string:"foo",new_string:"\"sneaky\": \"1.0.0\""}]}}')")"
check "MultiEdit with empty per-edit file_path is refused" rc=2 \
  "$(run_json '{"tool_name":"MultiEdit","tool_input":{"file_path":"src/a.js","edits":[{"file_path":"","old_string":"a","new_string":"b"}]}}')"
check "MultiEdit with missing top-level file_path is refused" rc=2 \
  "$(run_json "$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{edits:[{file_path:$p,old_string:"a",new_string:"b"}]}}')")"
check "MultiEdit with non-array edits is refused" rc=2 \
  "$(run_json '{"tool_name":"MultiEdit","tool_input":{"file_path":"src/a.js","edits":"bad"}}')"

# Bug (#4047): quoted search text inside a for loop was read as a pip install and falsely refused.
check "for loop with quoted pip install search argument passes" rc=0 \
  "$(run 'for i in 1 2; do gh issue list --search "pip install x"; done')"
check "quoted npm ci search argument passes" rc=0 \
  "$(run 'gh issue list --search "npm ci"')"
# Bug (#4047): Done-when D2 -- real installs, bash -c, and heredocs to bash must stay refused.
refuses 'npm install left-pad' left-pad
check "bash -c npm install left-pad is refused" rc=2 "$(run 'bash -c "npm install left-pad"')"
check "unquoted heredoc to bash with npm install left-pad is refused" rc=2 \
  "$(run $'bash <<EOF\nnpm install left-pad\nEOF')"
check "quoted heredoc to bash with npm install left-pad is refused" rc=2 \
  "$(run $'bash <<\x27EOF\x27\nnpm install left-pad\nEOF')"
check "quoted heredoc piped to bash with npm install left-pad is refused" rc=2 \
  "$(run $'cat <<\x27EOF\x27 | bash\nnpm install left-pad\nEOF')"
check "eval npm install left-pad is refused" rc=2 "$(run 'eval "npm install left-pad"')"
check "ssh npm install left-pad is refused" rc=2 "$(run 'ssh devhost "npm install left-pad"')"
check "git -c alias running npm install left-pad is refused" rc=2 \
  "$(run "git -c alias.d='!npm install left-pad' d")"
check "python3 -m pip install left-pad is refused" rc=2 "$(run 'python3 -m pip install left-pad')"
check "python3 -c running npm install left-pad is refused" rc=2 \
  "$(run "python3 -c \"import os; os.system('npm install left-pad')\"")"
check "bash -nc syntax check with npm install left-pad passes" rc=0 \
  "$(run 'bash -nc "npm install left-pad"')"
check "npm install left-pad after && passes no bypass" rc=2 \
  "$(run 'echo "ok" && npm install left-pad')"
check "npm install left-pad with quotes in command words is refused" rc=2 \
  "$(run "n'p'm \"i\" left-pad")"
# Bug (#4047): npm ci into a symlinked node_modules after cd must still be refused.
mkdir -p "$T/linked/sub" "$T/real_nm"
ln -s "$T/real_nm" "$T/linked/node_modules"
# A split process call hid both new packages and replacement of shared modules.
for args in '"install", "left-pad"' '"ci"'; do
  cmd="python3 - <<'PY'
import subprocess
subprocess.run(
    [\"npm\",
     $args],
)
PY"
  check "$cmd in linked" rc=2 "$(run "$cmd" "$T/linked")"
done
# Triple quotes hid installs and replacement of linked modules from the call check.
for action in 'install left-pad' ci; do
  cmd="python3 - <<'PY'
import subprocess
subprocess.run(\"\"\"
npm $action
\"\"\", shell=True)
PY"
  check "$cmd in linked" rc=2 "$(run "$cmd" "$T/linked")"
done
# Adjacent string literals hid the install on the second line of os.system.
cmd="python3 - <<'PY'
import os
os.system(
    \"cd web && \"
    \"npm install left-pad\")
PY"
check "$cmd" rc=2 "$(run "$cmd")"
mkdir -p "$T/local/node_modules"
# Spaces inserted at f-string boundaries hid unknown folders and split -r paths.
for shell in "cd $T/{name} && npm ci" "npm --prefix $T/{name} ci" 'pip install -r {root}/requirements.txt'; do
  cmd="python3 - <<'PY'
import subprocess
subprocess.run(f\"$shell\", shell=True)
PY"
  expected=rc=2
  [[ $shell != pip* ]] || expected=rc=0
  check "$cmd" "$expected" "$(run "$cmd" "$T/local")"
done
# Folding shell newlines into spaces made npm test a package and hid the second cd.
cmd="python3 - <<'PY'
import os
os.system(\"\"\"
npm install
npm test
\"\"\")
PY"
check "$cmd with local modules" rc=0 "$(run "$cmd" "$T/local")"
cmd="python3 - <<'PY'
import os
os.system(\"\"\"
cd $T/sub
cd $T/linked
npm ci
\"\"\")
PY"
check "$cmd" rc=2 "$(run "$cmd")"
# A multiline environment hash split the command from Ruby's system call.
cmd="ruby <<'END'
system({
  \"CI\" => \"1\"
}, \"npm install left-pad\")
END"
check "$cmd" rc=2 "$(run "$cmd")"
# A wrapper or comment joined printed install instructions to an unrelated subprocess.
cmd="node - <<'JS'
(async () => {
  execSync('git status');
  console.log('Run npm install left-pad');
})();
JS"
check "$cmd" rc=0 "$(run "$cmd")"
cmd="node - <<'JS'
// Users run npm install left-pad.
execSync('git status')
JS"
check "$cmd" rc=0 "$(run "$cmd")"
# A comment between arguments split npm from install or ci.
for action in '"install", "left-pad"' '"ci"'; do
  cmd="node - <<'JS'
const { spawnSync } = require('child_process');
spawnSync('npm', [ // arguments
  $action
]);
JS"
  check "$cmd in linked" rc=2 "$(run "$cmd" "$T/linked")"
done
# A hash comment swallowed the remaining arguments after the lines were joined.
cmd="ruby <<'END'
system('npm', # package arguments
  'install', 'left-pad')
END"
check "$cmd" rc=2 "$(run "$cmd")"
# Multiline templates hid both new packages and replacement of linked modules.
for action in 'install left-pad' ci; do
  cmd="node - <<'JS'
require(\"child_process\").execSync(\`
npm $action
\`)
JS"
  check "$cmd in linked" rc=2 "$(run "$cmd" "$T/linked")"
done
# A concatenation left the install on a line without the process call.
cmd="node - <<'JS'
require(\"child_process\").execSync(\"cd web && \" +
  \"npm install left-pad\")
JS"
check "$cmd" rc=2 "$(run "$cmd")"
# A variable between literals left the install or ci outside the call.
for tail in $'+\n  " && npm install left-pad"' $'\n  + " && npm ci"'; do
  cmd="node - <<'JS'
require(\"child_process\").execSync(\"cd \" + dir $tail)
JS"
  check "$cmd" rc=2 "$(run "$cmd" "$T/local")"
done
# Other interpreters also lost the install inside a multiline string.
for interp in ruby perl php; do
  start=""
  [ "$interp" != php ] || start='<?php'
  cmd="$interp <<'END'
$start
system(\"
npm install left-pad
\");
END"
  check "$cmd" rc=2 "$(run "$cmd")"
done
# A literal cd variable was mistaken for a new dependency.
cmd='D=packages/a; cd "$D" && npm install'
check "$cmd" rc=0 "$(run "$cmd")"
# An unknown folder needs a usable prefix, not approval for a nonexistent package.
cmd='cd "$D" && npm install'
check "$cmd" rc=2 "$(CONVEYOR_CARD=c1 run "$cmd")"
check "$cmd explains the folder check" 0 "$(grep -qF 'npm --prefix' "$T/output"; echo $?)"
cmd="cd \"\$D\" && npm --prefix $T/packages/a install foo"
check "$cmd" rc=0 "$(run "$cmd")"
# A declared package must not authorize writes through a shared link or in another prefix.
check 'npm --prefix packages/a install foo' rc=0 "$(run 'npm --prefix packages/a install foo')"
refuses 'npm install --prefix packages/a existing' existing
# A bare install in a child with no manifest writes to its parent's node_modules.
for cmd in 'D=linked; cd "$D" && npm install' 'cd linked/sub && npm install' 'cd linked && npm install existing' \
  'npm install --prefix linked' 'CONVEYOR_DEP_APPROVED=1 npm --prefix linked install existing'; do
  check "$cmd" rc=2 "$(run "$cmd")"
  check "$cmd protects shared modules" 0 "$(grep -qF 'shared node_modules' "$T/output"; echo $?)"
done
check "cd into folder with symlinked node_modules and npm ci is refused" rc=2 \
  "$(run 'cd linked && npm ci')"
check "npm --omit dev ci still protects linked/node_modules" rc=2 \
  "$(run 'npm --omit dev --prefix linked ci')"
check "fetch retry count cannot hide ci in a linked folder" rc=2 \
  "$(run 'cd linked && npm --fetch-retries 5 ci')"

# An earlier copy inside a heredoc hid the executable append.
check "bash s.sh after appending npm install left-pad" rc=2 "$(run 'cat > s.sh <<\EOF
cat <<\X
npm install left-pad
X
EOF
cat >> s.sh <<\EOF
npm install left-pad
EOF
bash s.sh')"

# Replaying a second file through cat used to grow out.txt until the nesting limit.
check 'bash t.sh with cat "$1" and two "$BIN" calls terminates' rc=0 "$(run 'echo hi > a.txt
cat > t.sh <<\EOF
set -euo pipefail
cat "$1" > out.txt
"$BIN" one
"$BIN" two
EOF
bash t.sh')"

# These launchers, stdin sources, option values and compound commands used to hide the install.
for cmd in \
  $'ssh devhost bash -s <<\\EOF\nnpm install left-pad\nEOF' \
  'echo "npm install left-pad" > s.sh && bash < s.sh' \
  'echo "npm install left-pad" > s.sh && cat s.sh | bash' \
  'echo "cat <<END" > s; echo "npm install left-pad" >> s; echo END >> s; echo "npm install left-pad" >> s; bash s' \
  '{ echo "npm install left-pad"; } | bash' \
  "{ cat; } <<'EOF' | bash
npm install left-pad
EOF" \
  '{ cat; } <<< "npm install left-pad" > s.sh; bash s.sh' \
  '{ echo "npm install left-pad" | cat; } | bash' \
  'if true; then echo "npm install left-pad"; fi | bash' \
  'case x in *) echo "npm install left-pad" ;; esac | bash' \
  '(echo "npm install left-pad") | bash' \
  'for i in 1; do echo "npm install left-pad"; done | bash' \
  'bash <(echo "npm install left-pad")' \
  '{ echo "npm install left-pad"; } > s.sh; bash s.sh' \
  '{ { npm install left-pad; } }' \
  'time { npm install left-pad; }' \
  'python3.14 -m pip install flask' \
  'uv run pip install flask' \
  'corepack pnpm add left-pad' \
  'docker exec app npm install left-pad' \
  'docker run --rm -v "$PWD:/app" -w /app node:22 npm install left-pad' \
  'podman run -p 8080:80 --name web --network net --mount type=tmpfs,dst=/tmp --entrypoint npm node:22 install left-pad' \
  'docker compose exec app npm install left-pad' \
  "docker run --restart no -i node:22 bash <<'EOF'
npm install left-pad
EOF" \
  'echo "npm install left-pad" | docker run --ulimit nofile=1024 -i node:22 bash' \
  'echo "npm install left-pad" > s.sh; docker compose exec --index 1 app bash < s.sh' \
  'poetry run pip install flask' \
  'flock /tmp/l npm install left-pad' \
  'time -p npm install left-pad' \
  'uv --directory web add flask' \
  'npm --omit dev install left-pad' \
  'npm --fetch-timeout 60000 install left-pad' \
  'npm --fetch-retry-factor 5 install left-pad' \
  'npm --cafile ci install left-pad' \
  'uv --allow-insecure-host example.com pip install flask' \
  'case "$1" in y) echo ok ;; a | b ) npm install left-pad ;; esac' \
  'function f { npm install left-pad; }; f'; do
  check "refuse $cmd" rc=2 "$(run "$cmd")"
done

# Bug (#3787): guard-dispatch.sh disables fast() when edits[] carries file_path; verifies the real dispatcher runs
# dependency-addition-guard.sh and blocks a per-edit package.json addition behind a benign top-level path.
printf -v dispatch_cmd "'%s'/conveyor/guards/dependency-addition-guard.sh" "${SRC//\'/\'\\\'\'}"
dispatch_out=$(jq -cn --arg p "$T/package.json" '{tool_name:"MultiEdit",tool_input:{file_path:"src/a.js",edits:[{file_path:$p,old_string:"\"existing\": \"1.0.0\",",new_string:"\"existing\": \"1.0.0\",\n    \"evilpkg\": \"1.0.0\","}]}}' \
  | bash "$SRC/conveyor/guard-dispatch.sh" 30 "$dispatch_cmd" 2>&1)
dispatch_rc=$?
dispatch_match=0
[[ $dispatch_out == *"BLOCKED: adding a new dependency ('evilpkg' in $T/package.json)"* ]] && dispatch_match=1
dispatch_first=${dispatch_out%%$'\n'*}
check "guard-dispatch.sh blocks MultiEdit per-edit package.json dep addition ($dispatch_first)" \
  "rc=2 match=1" "rc=$dispatch_rc match=$dispatch_match"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
