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
unset CONVEYOR_CARD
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

# Bug (#4687, D4): Research lane installs into CONVEYOR_RESEARCH_REPORTS or TMPDIR were refused, including
# --prefix "$BENCH/cg-pkg" where BENCH is assigned a plain path in the same command.
R=$T/reports/research
mkdir -p "$R/bench/cg-pkg" "$R/bench/has-pkg" "$R/bench/py-pkg" "$R/bench/sym-pkg" "$R/bench/sym-py" "$R/bench/sym-lock" \
  "$T/reports/research-evil" "$T/tmp/scratch" "$T/checkout-sub" "$T/r-linked"
printf '{}\n' > "$R/bench/has-pkg/package.json"
printf '[project]\nname = "r"\n' > "$R/bench/py-pkg/pyproject.toml"
printf '[project]\nname = "root"\n' > "$T/pyproject.toml"
printf '{}\n' > "$T/package-lock.json"
ln -s "$T/package.json" "$R/bench/sym-pkg/package.json"
ln -s "$T/pyproject.toml" "$R/bench/sym-py/pyproject.toml"
ln -s "$T/package-lock.json" "$R/bench/sym-lock/package-lock.json"
ln -s "$T" "$R/to-checkout"
ln -s "$T/../outside-reports" "$T/sym-outside-reports"
ln -s "$T/real_nm" "$T/r-linked/node_modules"
ln -s "$T/r-linked" "$R/to-shared-nm"
run_research() {
  CONVEYOR_LANE=research CONVEYOR_RESEARCH_REPORTS="${2:-$R}" TMPDIR="${3:-$T/tmp}" run "$1" "${4:-$T}"
}
# Accepted Research destinations: absolute, env vars, plain-path vars, cd, quoted heredoc noise.
for cmd in \
  "npm install --prefix $R/bench/cg-pkg left-pad" \
  "npm --prefix $R/bench/new-pkg install left-pad" \
  "npm --prefix=$R/bench/eq-pkg i left-pad" \
  "npm -C $R/bench/c-pkg add left-pad" \
  "npm install --prefix $T/tmp/scratch left-pad" \
  "npm install --prefix $T/tmp/new-scratch left-pad" \
  "npm install --prefix \"\$CONVEYOR_RESEARCH_REPORTS/bench/cg-pkg\" left-pad" \
  "npm --prefix \"\$TMPDIR/scratch\" install left-pad" \
  "BENCH=$R/bench; npm install --prefix \"\$BENCH/cg-pkg\" left-pad" \
  "BENCH=\"$R/bench\" && mkdir -p \"\$BENCH/new-pkg\" && npm --prefix \"\$BENCH/new-pkg\" install left-pad" \
  "BENCH=\"\$CONVEYOR_RESEARCH_REPORTS/bench\"; npm install --prefix \"\$BENCH/cg-pkg\" left-pad" \
  "BENCH=\"\${TMPDIR}/scratch\"; npm --prefix \"\$BENCH/cg-pkg\" install left-pad" \
  "BENCH=$R/bench; cd \"\$BENCH/has-pkg\" && npm install left-pad" \
  "cd \"$R/bench/has-pkg\" && pnpm add left-pad" \
  $'BENCH='"$R"$'/bench\ncat <<\\EOF\nBENCH='"$T"$'\nEOF\nnpm install --prefix "$BENCH/cg-pkg" left-pad' \
  $'BENCH='"$R"$'/bench\ncat > "$BENCH/note.md" <<\x27EOF\x27\nBENCH=/nonexistent\nEOF\nnpm install --prefix "$BENCH/cg-pkg" left-pad'; do
  check "research allows: $cmd" rc=0 "$(run_research "$cmd")"
done
# Bug (#4687, E3): non-npm managers accept explicit destinations inside CONVEYOR_RESEARCH_REPORTS.
for cmd in \
  "pip install --target $R/bench/cg-pkg flask" \
  "pip install -t $R/bench/cg-pkg flask" \
  "pip install -t$R/bench/cg-pkg flask" \
  "uv pip install --target $R/bench/cg-pkg flask" \
  "pnpm --dir $R/bench/has-pkg add left-pad" \
  "yarn --cwd $R/bench/has-pkg add left-pad" \
  "bun --cwd $R/bench/has-pkg add left-pad" \
  "uv --project $R/bench/py-pkg add flask" \
  "uv --project $R/bench/py-pkg pip install --target $R/bench/cg-pkg flask" \
  "uv --directory $R/bench/py-pkg add flask"; do
  check "research allows non-npm from report cwd: $cmd" rc=0 "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/cg-pkg")"
done
# Refused Research destinations: checkout, sibling prefix, .. escape, symlinks to checkout (existing & new child),
# symlinked node_modules, unknown/reassigned/substitution vars, env override, unset TMPDIR, global installs.
for cmd in \
  "npm install left-pad" \
  "npm install existing" \
  "npm install" \
  "npm install --prefix $T left-pad" \
  "npm install --prefix $T/checkout-sub left-pad" \
  "npm install --prefix $T/reports/research-evil left-pad" \
  "npm install --prefix $R/../.. left-pad" \
  "npm install --prefix $R/to-checkout left-pad" \
  "npm install --prefix $R/to-checkout/checkout-sub/new-pkg left-pad" \
  "BENCH=$R/to-checkout; npm install --prefix \"\$BENCH/cg-pkg\" left-pad" \
  "BENCH=$R/to-checkout; cd \"\$BENCH\" && npm install left-pad" \
  "BENCH=$R/bench; cd \"\$BENCH/cg-pkg\" && npm install left-pad" \
  "cd \"$R/bench/sym-pkg\" && npm install left-pad" \
  "cd \"$R/bench/has-pkg\" && echo x; npm install left-pad" \
  "cd \"$R/bench/cg-pkg\" && pnpm add left-pad" \
  "npm install --prefix $R/to-shared-nm left-pad" \
  "npm install --prefix \"\$UNSET_BENCH/cg-pkg\" left-pad" \
  "BENCH=$R/bench; BENCH=$T/checkout-sub; npm install --prefix \"\$BENCH\" left-pad" \
  "export BENCH=$R/bench; npm install --prefix \"\$BENCH/cg-pkg\" left-pad" \
  "BENCH=\"\$(echo $R/bench)\"; npm install --prefix \"\$BENCH/cg-pkg\" left-pad" \
  "CONVEYOR_RESEARCH_REPORTS=$T; npm install --prefix \"\$CONVEYOR_RESEARCH_REPORTS/checkout-sub\" left-pad" \
  "npm install --prefix $R/bench/cg-pkg left-pad && npm install --prefix $T/checkout-sub left-pad" \
  "npm install --prefix '\$CONVEYOR_RESEARCH_REPORTS/bench/cg-pkg' left-pad" \
  "npm install --prefix \"\\\$CONVEYOR_RESEARCH_REPORTS/bench/cg-pkg\" left-pad" \
  "npm install --prefix='\$CONVEYOR_RESEARCH_REPORTS/bench/cg-pkg' left-pad" \
  "BENCH=$R/bench; npm install --prefix '\$BENCH/cg-pkg' left-pad" \
  "BENCH=$R/bench; cd '\$BENCH/has-pkg' && npm install left-pad" \
  "BENCH=$R/bench; BENCH+=/../../..; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; for BENCH in \"$T\"; do :; done; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; declare -x BENCH=$T; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; read BENCH <<< \"$T\"; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; printf -v BENCH %s \"$T\"; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; eval \"BENCH=$T\"; npm install --prefix \"\$BENCH\" left-pad" \
  "BENCH=$R/bench; ((1<<EOF)); BENCH=$T/checkout-sub; npm install --prefix \"\$BENCH\" left-pad" \
  $'BENCH='"$R"$'/bench; echo $\x27a\\\x27b\x27; BENCH='"$T"$'/checkout-sub; npm install --prefix "$BENCH" left-pad' \
  "npm install -g typescript" \
  "npm --global install typescript" \
  "npm install --location=global typescript" \
  "npm install --location global typescript" \
  "npm install --prefix $R/bench/cg-pkg -g typescript" \
  "pnpm --global add tool" \
  "yarn global add tool" \
  "yarn --cwd $R/bench/has-pkg global add tool" \
  "yarn --silent global add tool" \
  "bun add -g tool"; do
  check "research refuses: $cmd" rc=2 "$(run_research "$cmd")"
done
# Bug (#4687, E6): npm --prefix/-C and uv --project must check manifest/lock symlinks and uv walk-up.
for cmd in \
  "npm install --prefix $R/bench/sym-pkg left-pad" \
  "npm --prefix $R/bench/sym-pkg install left-pad" \
  "npm install --prefix $R/bench/sym-lock left-pad" \
  "uv --project $R/bench/sym-py add flask" \
  "uv --project $R/bench/cg-pkg add flask"; do
  check "research refuses symlink or walk-up escape (E6): $cmd" rc=2 "$(run_research "$cmd")"
done
# Bug (#4687, E7): uv --project must not satisfy pip's --target requirement.
for cmd in \
  "uv --project $R/bench/cg-pkg pip install flask" \
  "uv --project=$R/bench/cg-pkg pip install flask"; do
  check "research refuses uv --project without pip --target (E7): $cmd" rc=2 "$(run_research "$cmd")"
done
# Bug (#4687, E8): remote ssh commands and broken/non-emitting top-level chains must not inherit INSTALL_DIR.
check "research refuses remote ssh install from report cwd (E8)" rc=2 \
  "$(run_research 'ssh devhost "npm install left-pad"' "$R" "$T/tmp" "$R/bench/has-pkg")"
for cmd in \
  "cd $R/bench/has-pkg && ssh devhost \"npm install left-pad\"" \
  "ssh devhost \"npm install --prefix $R/bench/cg-pkg left-pad\"" \
  "cd $R/bench/has-pkg && echo \$(npm install left-pad)" \
  "false && cd $R/bench/has-pkg && x=1; npm install left-pad" \
  "false && cd $R/bench/has-pkg && >$T/out; npm install left-pad" \
  "false && cd $R/bench/has-pkg && eval \"\"; npm install left-pad" \
  "cd $R/bench/has-pkg && eval \"cd $T\" && npm install left-pad"; do
  check "research refuses remote or broken-chain install (E8): $cmd" rc=2 "$(run_research "$cmd")"
done
# Bug (#4687, E9): a variable assigned later in the command must not authorize an earlier install.
for cmd in \
  "cd \"\$BENCH\" && npm install left-pad; BENCH=$R/bench/has-pkg" \
  "npm install --prefix \"\$BENCH\" left-pad; BENCH=$R/bench/cg-pkg"; do
  check "research refuses forward-referenced var (E9): $cmd" rc=2 "$(run_research "$cmd")"
done
# Bug (#4687, E14): cmd-reader-analyze.sh must not redefine unescape_bt or decode_ansi from cmd-reader-scan.sh.
check "cmd-reader has no duplicate unescape_bt or decode_ansi (E14)" 0 \
  "$(bash -c 'set -e; . "$1"; out=$(perl -cw -e "${_SHELL_LEX_PL}${_CMD_READER_PL}${_CMD_READER_SCAN_PL}${_CMD_READER_ANALYZE_PL}" -- research 2>&1); grep -qF "syntax OK" <<<"$out"; ! grep -q "redefined" <<<"$out"' _ "$SRC/conveyor/guards/lib/cmd-reader.sh"; echo $?)"
# Bug (#4687, E15): wrapper directory-changing flags must invalidate the Research working directory.
for cmd in \
  "env -C $T npm install left-pad" \
  "env --chdir $T npm install left-pad" \
  "env --chdir=$T npm install left-pad" \
  "env -iC $T npm install left-pad" \
  "sudo -D $T npm install left-pad" \
  "sudo --chdir=$T npm install left-pad" \
  "uv --directory $T run npm install left-pad" \
  "uv --directory=$T run npm install left-pad" \
  "poetry -C $T run npm install left-pad" \
  "poetry --directory=$T run npm install left-pad" \
  "cd $R/bench/has-pkg && env -C $T npm install left-pad"; do
  check "research refuses wrapper chdir install (E15): $cmd" rc=2 \
    "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/has-pkg")"
done
check "research allows wrapper chdir with explicit report prefix (E15)" rc=0 \
  "$(run_research "env -C $T npm install --prefix $R/bench/cg-pkg left-pad" "$R" "$T/tmp" "$R/bench/has-pkg")"
# Bug (#4687, E16): uv pip must honor --directory after pip or after install.
for cmd in \
  "uv pip --directory $T install --target ./sub flask" \
  "uv pip --directory=$T install --target ./sub flask" \
  "uv pip install --directory $T --target ./sub flask" \
  "uv pip install --directory=$T --target ./sub flask" \
  "uv pip install --target $R/bench/cg-pkg --directory $T flask"; do
  check "research refuses uv pip --directory escape (E16): $cmd" rc=2 \
    "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/cg-pkg")"
done
check "research allows uv pip install --directory inside reports (E16)" rc=0 \
  "$(run_research "uv pip install --directory $R/bench/cg-pkg --target ./sub flask" "$R" "$T/tmp" "$R/bench/cg-pkg")"
# Bug (#4687, E17): brk from eval/source/. must mark cwd unread so report cwd does not authorize checkout installs.
printf 'cd %s\n' "$T" > "$R/bench/has-pkg/go.sh"
for cmd in \
  "source ./go.sh && npm install left-pad" \
  ". ./go.sh && npm install left-pad" \
  "eval \"\$GO\" && npm install left-pad" \
  "{ eval \"\$GO\"; } && npm install left-pad" \
  "if true; then source ./go.sh; fi; npm install left-pad"; do
  check "research refuses install after source/dot/eval brk (E17): $cmd" rc=2 \
    "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/has-pkg")"
done
# Bug (#4687, E19): semicolon/newline brk must clear INSTALL_DIR without marking cwd unread.
for cmd in \
  "echo hi; npm ci" \
  "npm init -y; npm install left-pad"; do
  check "research allows multi-statement command from report cwd (E19): $cmd" rc=0 \
    "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/has-pkg")"
done
check "research allows relative --prefix after semicolon from report cwd (E19)" rc=0 \
  "$(run_research "mkdir -p ./sub; npm install --prefix ./sub left-pad" "$R" "$T/tmp" "$R/bench")"
check "research allows chained cd after var assignment (E19)" rc=0 \
  "$(run_research "BENCH=$R/bench; cd \"\$BENCH\" && cd has-pkg && npm install left-pad")"
check "research refuses npm ci after semicolon into shared node_modules (E19)" rc=2 \
  "$(run_research "echo hi; npm ci" "$R" "$T/tmp" "$R/to-shared-nm")"
check "research refuses install after semicolon cd to checkout (E19)" rc=2 \
  "$(run_research "cd $T; npm install left-pad" "$R" "$T/tmp" "$R/bench/has-pkg")"
# Bug (#4687, E20): non-existent cd/pushd targets and bare pushd must mark UNREAD instead of staying at report cwd.
for cmd in \
  "mkdir -p \"$T/new-dir\"; cd \"$T/new-dir\"; npm install left-pad" \
  "mkdir -p \"$T/new-dir\" && cd \"$T/new-dir\" && npm install left-pad" \
  "ln -s \"$T\" \"$R/bench/has-pkg/link\"; cd \"$R/bench/has-pkg/link\"; npm install left-pad" \
  "ln -s \"$T\" \"$R/bench/has-pkg/link\" && cd \"$R/bench/has-pkg/link\" && npm install left-pad" \
  "ln -s \"$T/r-linked\" \"$R/bench/has-pkg/nm-link\"; cd \"$R/bench/has-pkg/nm-link\"; npm ci" \
  "mkdir -p \"$T/new-dir\"; pushd \"$T/new-dir\"; npm install left-pad" \
  "pushd; npm install left-pad" \
  "cd \"\"; npm install left-pad"; do
  check "research refuses install after unresolved cd/pushd (E20): $cmd" rc=2 \
    "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/has-pkg")"
done
# Bug (#4687, E20): HOME sits inside $R/bench/has-pkg so check_walk would allow it without the missing-HOME check.
check "research refuses install after bare cd with missing HOME (E20)" rc=2 \
  "$(HOME="$R/bench/has-pkg/no-such-home" run_research "cd; npm install left-pad" "$R" "$T/tmp" "$R/bench/has-pkg")"
# Cleanup regression (F2/F4): removing cd_active preserves clearing eff_unread after an explicit absolute cd chain.
check "research allows install after explicit cd chain following source brk (F2/F4)" rc=0 \
  "$(run_research "source ./go.sh; cd \"$R/bench/has-pkg\" && npm install left-pad" "$R" "$T/tmp" "$R/bench/has-pkg")"
# Bug (#4687, E11/F3): unlisted boolean flag before yarn global add must not swallow global as its value.
check "research refuses yarn --cwd --force global add (F3)" rc=2 \
  "$(run_research "yarn --cwd \"$R/bench/has-pkg\" --force global add tool")"
check "research refuses yarn --force global add from report cwd (F3)" rc=2 \
  "$(run_research "yarn --force global add tool" "$R" "$T/tmp" "$R/bench/has-pkg")"
# Bug (#4687, E18): env -S/--split-string must keep v/t metadata so literal $VAR and ~ are not expanded.
for cmd in \
  "BENCH=$R/bench; env -S 'npm install --prefix \$BENCH/cg-pkg left-pad'" \
  "env -S 'npm install --prefix ~/reports/research/bench/cg-pkg left-pad'" \
  "BENCH=$R/bench; env --split-string='npm install --prefix \$BENCH/cg-pkg left-pad'" \
  "env --split-string='npm install --prefix=~/reports/research/bench/cg-pkg left-pad'"; do
  check "research refuses env -S literal var or tilde (E18): $cmd" rc=2 \
    "$(HOME="$T" run_research "$cmd")"
done
check "research allows env -S with already-expanded report path (E18)" rc=0 \
  "$(run_research "env -S \"npm install --prefix $R/bench/cg-pkg left-pad\"")"
# Bug (#4687, E2/E3): from an empty report cwd, npm walks up to checkout package.json and non-npm flags escape.
for cmd in \
  "npm install left-pad" \
  "pip install flask" \
  "pip install --target $T flask" \
  "pip install --target=$T flask" \
  "pip install --target $R/bench/cg-pkg --target $T flask" \
  "pip install --target $R/bench/cg-pkg --prefix $T flask" \
  "pip install --target $R/bench/cg-pkg --user flask" \
  "uv pip install flask" \
  "uv pip install --target $T flask" \
  "pnpm --dir $T add left-pad" \
  "pnpm add --dir $T left-pad" \
  "yarn --cwd $T add left-pad" \
  "bun --cwd $T add left-pad" \
  "uv --project $T add flask" \
  "uv --directory $T add flask" \
  "uv add --project $T flask"; do
  check "research refuses from report cwd: $cmd" rc=2 "$(run_research "$cmd" "$R" "$T/tmp" "$R/bench/cg-pkg")"
done
# Bug (#4687, E4): quoted or flag-embedded ~ is not expanded as HOME, and tainted HOME disables ~ expansion.
check "research allows unquoted ~/ reports destination" rc=0 \
  "$(HOME="$T" run_research 'npm install --prefix ~/reports/research/bench/cg-pkg left-pad')"
# Bug (F1): quote after the slash still expands ~ in bash, unlike partly-quoted tilde prefixes below.
check "research allows quote after ~/ slash (F1)" rc=0 \
  "$(HOME="$T" run_research 'npm install --prefix ~/"reports/research/bench/cg-pkg" left-pad')"
for cmd in \
  'npm install --prefix "~/reports/research/bench/cg-pkg" left-pad' \
  "npm install --prefix '~/reports/research/bench/cg-pkg' left-pad" \
  'npm install --prefix ~"/reports/research/bench/cg-pkg" left-pad' \
  "npm install --prefix ~'/reports/research/bench/cg-pkg' left-pad" \
  'npm install --prefix ~\/reports/research/bench/cg-pkg left-pad' \
  "npm install --prefix ~\$'/reports/research/bench/cg-pkg' left-pad" \
  'npm install --prefix ~$"/reports/research/bench/cg-pkg" left-pad' \
  'npm install --prefix=~/reports/research/bench/cg-pkg left-pad' \
  'BENCH="~/reports/research/bench"; npm install --prefix "$BENCH/cg-pkg" left-pad' \
  "HOME=$T/fake; npm install --prefix ~/reports/research/bench/cg-pkg left-pad"; do
  check "research refuses literal or tainted tilde: $cmd" rc=2 "$(HOME="$T" run_research "$cmd")"
done
# Bug (#4687, D4): empty TMPDIR must not fall back to /tmp.
check "research refuses /tmp when TMPDIR is unset" rc=2 \
  "$(CONVEYOR_LANE=research CONVEYOR_RESEARCH_REPORTS="$R" env -u TMPDIR jq -cn --arg c "npm install --prefix /tmp/cg-pkg left-pad" --arg d "$T" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | CONVEYOR_PROJECT_DIR="$T" CONVEYOR_LANE=research CONVEYOR_RESEARCH_REPORTS="$R" env -u TMPDIR bash "$HOOK" >"$T/output" 2>&1; echo "rc=$?")"
# Bug (#4687, D4): global install refusal in Research tells the user what works there.
check "research global refusal names CONVEYOR_RESEARCH_REPORTS" 0 \
  "$(run_research 'npm install -g typescript' >/dev/null; grep -qF 'CONVEYOR_RESEARCH_REPORTS' "$T/output"; echo $?)"
# Bug (#4687, E1): Claude Code Research sets CONVEYOR_RESEARCH_REPORTS under PROJECT_ROOT without CONVEYOR_LANE.
check "Claude Code Research session (no CONVEYOR_LANE) allows report-folder install" rc=0 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$R" TMPDIR="$T/tmp" run "npm install --prefix $R/bench/cg-pkg left-pad")"
check "Claude Code Research session (no CONVEYOR_LANE) refuses global install" rc=2 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$R" TMPDIR="$T/tmp" run 'npm install -g typescript')"
# Bug (#4687, D4): card and non-Research sessions keep existing rules (global allowed, report install refused).
check "card session keeps report-folder install refusal even with CONVEYOR_LANE=research" rc=2 \
  "$(CONVEYOR_CARD=c1 run_research "npm install --prefix $R/bench/cg-pkg left-pad")"
check "card session keeps global install allowance even with CONVEYOR_LANE=research" rc=0 \
  "$(CONVEYOR_CARD=c1 run_research 'npm install -g typescript')"
check "non-Research session refuses unapproved install in report folder" rc=2 \
  "$(unset CONVEYOR_LANE CONVEYOR_RESEARCH_REPORTS; TMPDIR="$T/tmp" run "npm install --prefix $R/bench/cg-pkg left-pad")"
check "non-Research session with CONVEYOR_RESEARCH_REPORTS outside checkout keeps report-folder refusal" rc=2 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$T/../outside-reports" TMPDIR="$T/tmp" run "npm install --prefix $R/bench/cg-pkg left-pad")"
# Bug (#4687, E10): unnormalized .. or symlink in CONVEYOR_RESEARCH_REPORTS outside PROJECT_ROOT must not enable Research mode.
check "non-Research session with .. outside checkout keeps global install allowance (E10)" rc=0 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$T/../outside-reports" TMPDIR="$T/tmp" run 'npm install -g typescript')"
check "non-Research session with .. outside checkout refuses TMPDIR install (E10)" rc=2 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$T/../outside-reports" TMPDIR="$T/tmp" run "npm install --prefix $T/tmp/scratch left-pad")"
check "non-Research session with symlink outside checkout keeps global install allowance (E10)" rc=0 \
  "$(unset CONVEYOR_LANE; CONVEYOR_RESEARCH_REPORTS="$T/sym-outside-reports" TMPDIR="$T/tmp" run 'npm install -g typescript')"
check "non-Research session keeps global install allowance" rc=0 \
  "$(unset CONVEYOR_LANE CONVEYOR_RESEARCH_REPORTS; TMPDIR="$T/tmp" run 'npm install -g typescript')"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
