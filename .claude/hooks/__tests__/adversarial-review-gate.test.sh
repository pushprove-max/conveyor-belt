#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins which commands the review gate reads as a run of deploy.sh. With CONVEYOR_REVIEW_GATE_BYPASS=1 exported the
# gate says "REVIEW GATE BYPASSED" only for a command it read as a deploy, and exits before it reads git, so each case
# reads the reader's answer alone. A missed deploy ships code with no converged review.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null XDG_DATA_HOME=$T/data TMPDIR=$T/tmp CONVEYOR_REVIEW_GATE_BYPASS=1
# CONVEYOR_GUARD_BIN selects the Rust guard binary; unset it so guard-dispatch.sh runs the shell path (this fixture
# sets XDG_DATA_HOME=$T/data with no binary there).
unset CONVEYOR_GUARD_BIN
mkdir -p "$T/tmp"
HOOK=$SRC/conveyor/guards/adversarial-review-gate.sh
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
# read_as <command>: deploy when the gate read the command as a run of deploy.sh, else none.
read_as() {
  local err
  err=$(jq -cn --arg c "$1" --arg d "$T" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | bash "$HOOK" 2>&1 >/dev/null)
  case "$err" in *'REVIEW GATE BYPASSED'*) echo deploy ;; *) echo none ;; esac
}
Q="'"

export CLAUDE_PROJECT_DIR=$T
mkdir -p "$T/.conveyor"
cd "$T" || exit 1
pack=.conveyor/project.json
cp "$SRC/$pack" "$pack"
payload='{"tool_name":"Bash","tool_input":{"command":"./deploy.sh"}}'
out=$(bash "$HOOK" <<<"$payload" 2>&1)
check "default pack skips deploy before the bypass or review check" "0:" "$?:$out"
for mode in --contract-only --contract-range; do
  out=$(bash "$HOOK" "$mode" HEAD HEAD 2>&1)
  check "$mode reports an inactive contract without resolving refs" "0:guards.contract: no configured paths" "$?:$out"
done

# The schema and the hook must agree at the path limit.
configure() {
  jq --argjson n "$1" --arg script "${2:-release.sh}" '.guards.contract = {deployScript:$script, contentPattern:"store[A-Z]",
    paths:([range(1;$n) | "other/\(.)"] + ["data/*.js"])}' "$SRC/$pack" > "$pack"
}
configure 51
out=$(bash "$SRC/conveyor/lib/pack.sh" check "$pack" 2>&1)
check "pack rejects a 51st path" 1 "$?"
bash "$HOOK" <<<"$payload" >/dev/null 2>&1
check "an oversized contract cannot silently disable the hook" 2 "$?"
configure 50
out=$(bash "$SRC/conveyor/lib/pack.sh" check "$pack" 2>&1)
check "the 50th path is valid ($out)" 0 "$?"
check "a different deploy name replaces the old trigger" none "$(read_as ./deploy.sh)"
check "a quoted mention stays data" none "$(read_as 'echo "./release.sh"')"
# Only dispatch can catch a shortcut that skips a custom script before the hook runs.
payload='{"tool_name":"Bash","tool_input":{"command":"true && bash ../bin/release.sh | cat"}}'
out=$(CONVEYOR_REVIEW_GATE_BYPASS=0 REVIEW_GATE_BASE_REF=missing bash "$SRC/conveyor/guard-dispatch.sh" 120 "'$SRC'/conveyor/guards/adversarial-review-gate.sh" <<<"$payload" 2>&1)
rc=$?
# Check the refusal text too so a dispatcher failure (exit 2 without running the hook) cannot pass silently.
match=0
[[ $out == *"BLOCKED: review gate cannot resolve missing"* ]] && match=1
check "a custom deploy with no resolvable base is refused through dispatch ($out)" "rc=2 match=1" "rc=$rc match=$match"

git init -q
git config user.name fixture
git config user.email fixture@example.com
mkdir data
echo 'storeValue()' > source.js
git add source.js
base=$(git commit-tree "$(git write-tree)" -m base) || exit 1
echo 'readValue()' > source.js
git add source.js
tip=$(git commit-tree "$(git write-tree)" -p "$base" -m tip) || exit 1
check "removing the last content match remains risky" risky "$(bash "$HOOK" --class-range "$base" "$tip")"
out=$(bash "$HOOK" --contract-range "$base" "$tip" 2>&1)
check "a content match needs reader coverage ($out)" 2 "$?"
export REVIEW_GATE_BASE_REF=$tip
echo 'write()' > data/item.js
git add data/item.js
out=$(bash "$HOOK" --contract-only 2>&1)
check "the last pathspec selects a staged writer ($out)" 2 "$?"
echo 'read()' > reader.js
echo 'item.js reader.js' > roundtrip.test.js
git add reader.js roundtrip.test.js
out=$(bash "$HOOK" --contract-only 2>&1)
check "a changed test naming both sides clears the refusal ($out)" 0 "$?"

configure 1 deploy.sh

# Bug: the body of a here-document with a plain end word was dropped whole as data, but bash runs a `$(...)` in it,
# so this deploy passed the gate unreviewed.
check "a deploy in a substitution in a here-document body is read" deploy "$(read_as 'cat <<EOF
$(./deploy.sh)
EOF')"
# Under a quoted end word bash expands nothing in the body, so the same text there is data and runs nothing.
check "the same body under a quoted end word stays data" none "$(read_as "cat <<${Q}EOF${Q}
\$(./deploy.sh)
EOF")"
# Bug: a double quote inside a substitution inside a backtick pair of a body cleared the reader's open-pair mark, so the
# literal deploy.sh after the pair's end read as the next backtick command. Bash prints okdeploy.shok and runs nothing.
check "literal text after a backtick pair with a quoted substitution stays data" none "$(read_as 'cat <<EOF
`echo $(printf "%s" ok)`deploy.sh`printf ok`
EOF')"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
