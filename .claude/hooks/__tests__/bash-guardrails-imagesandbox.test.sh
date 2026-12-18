#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh's own image copy for Codex (#3040's follow-up) stays within the Codex run's sandbox. Bugs it
# catches: the hook, which runs outside the sandbox, copied an image for a read-only run (a reviewer) or outside a
# workspace-write run's folders; it read the copy's paths from the session folder, not the call's tool_input.workdir;
# and it refused a copy into a further folder the run may write ($TMPDIR, as /tmp, or a writable_roots folder).
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
HOOK=$SRC/conveyor/guards/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
EV=.claude/plans/x-evidence
mkdir -p "$T/p/.conveyor" "$T/p/conveyor" "$T/p/$EV" "$T/state" "$T/home/.codex/sessions" "$T/scratch" "$T/tmp"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
echo code > "$T/p/conveyor/conveyor.sh"; echo old > "$T/p/$EV/b.jpg"
git init -q "$T/p" && git -C "$T/p" add -A # tracked top-level folders: .claude, .conveyor and conveyor
echo 'new b.jpg' > "$T/p/b.jpg"; echo 'new n.png' > "$T/p/n.png"
FAIL=0
N=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
# <sandbox> <workdir or ''> <command> <words the refusal must hold> <why>: the hook, run as the Codex dispatcher runs
# it (from the checkout's top), exited 2 with those words. ROOTS = the run's further writable folders, one a line.
codex() {
  local rc=0; N=$((N + 1))
  jq -cn --arg c "$3" --arg d "$T/p" --arg s "s$N" --arg w "$2" \
    '{tool_input: ({command: $c} + if $w != "" then {workdir: $w} else {} end), cwd: $d, session_id: $s}' | said_tee \
    | (cd "$T/p" && AGENT_KIND=codex CONVEYOR_CODEX_SANDBOX=$1 CONVEYOR_CODEX_ROOTS=${ROOTS-} CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  if [ "$rc" = 2 ] && grep -qF "$4" "$T/err"; then echo "ok   codex ($1): $3"
  else echo "FAIL codex ($1): $3 (exit $rc, wanted 2 and '$4'): $5$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
# <path under T> <want>: what the file holds now.
holds() {
  if [ "$(cat "$T/$1" 2>&1)" = "$2" ]; then echo "ok   $1 holds '$2'"
  else echo "FAIL $1 holds '$(cat "$T/$1" 2>&1)', wanted '$2'$(said)"; FAIL=1; fi
}
# E1: a read-only run's cp got the hook's write, which its sandbox refuses.
codex read-only '' "cp b.jpg $EV/" 'not one that may write files' 'a read-only run gets no copy from the hook'
holds "p/$EV/b.jpg" old
# The same mistake for a workspace-write run: its sandbox writes only under the session folder and the further ones.
ROOTS=$T/scratch codex workspace-write '' 'cp n.png ../out.png' 'the folders this Codex run may write' 'no write outside them'
[ ! -e "$T/out.png" ] || { echo "FAIL the hook wrote ../out.png outside the session folder$(said)"; FAIL=1; }
# A further folder that is not absolute is no folder the hook can check, so the reader refuses it and names the line.
ROOTS=scratch codex workspace-write '' "cp n.png $T/scratch/m.png" "has the line 'scratch'" 'a relative folder is refused'
[ ! -e "$T/scratch/m.png" ] || { echo "FAIL the hook wrote scratch/m.png for a relative folder$(said)"; FAIL=1; }
# E2: the source and the folder were read from the session folder, not from the call's workdir.
codex workspace-write .claude/plans 'cp ../../n.png x-evidence/' 'The copy is done' 'the paths are read from the workdir'
holds "p/$EV/n.png" 'new n.png'
# img_put, the hook's own copy: a link at the destination is replaced, never written through onto the code it shares,
# and a copy onto itself fails before the rm, so the image is not emptied (F2 of #3040's review).
ln -s conveyor.sh "$T/p/conveyor/x.png"; ln "$T/p/conveyor/conveyor.sh" "$T/p/$EV/h.png"
codex workspace-write '' 'cp n.png conveyor/x.png' 'The copy is done' 'a symlink at the destination is replaced'
holds p/conveyor/x.png 'new n.png'
codex workspace-write '' "cp n.png $EV/h.png" 'The copy is done' 'a hard link at the destination is replaced'
holds p/conveyor/conveyor.sh code
codex workspace-write '' "cp $EV/n.png $EV/" 'same file' 'a copy onto itself is refused'
holds "p/$EV/n.png" 'new n.png'
# The real dispatcher reads the sandbox from the run's session record; the cases above set it themselves, so only a
# dispatcher run shows that the record's sandbox and folders reach the hook, whatever the environment names.
RP=$(cd "$T/p" && pwd -P)
printf '[projects."%s"]\ntrust_level = "trusted"\n' "$RP" > "$T/home/.codex/config.toml"
jq -n --arg h "$HOOK" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $h}]}]}}' > "$T/p/.claude/settings.json"
# <sandbox policy in the record> <words the refusal must hold> [command, else `cp b.jpg <EV>/`]: the dispatcher, with
# the hook, refused the command with those words. It runs with TMPDIR=$T/tmp, and with a sandbox and folders in its
# environment that would let any copy through.
dispatch() {
  local rc=0; N=$((N + 1))
  jq -cn --argjson p "$1" '{type: "turn_context", payload: {sandbox_policy: $p, approval_policy: "never"}}' > "$T/home/.codex/sessions/r.jsonl"
  jq -cn --arg c "${3:-cp b.jpg $EV/}" --arg d "$RP" --arg r "$T/home/.codex/sessions/r.jsonl" --arg s "s$N" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}, cwd: $d, transcript_path: $r, session_id: $s}' | said_tee \
    | (cd "$T" && env -u CODEX_HOME HOME="$T/home" TMPDIR="$T/tmp" XDG_CACHE_HOME="$T/cache" CONVEYOR_CODEX_SANDBOX=danger-full-access CONVEYOR_CODEX_ROOTS=/ CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CONVEYOR_GUARD_STATE="$T/state" bash "$SRC/.claude/hooks/codex-dispatch.sh") > "$T/out" 2> "$T/err" || rc=$?
  if [ "$rc" = 2 ] && grep -qF "$2" "$T/err"; then echo "ok   dispatch with a $1 record: ${3:-cp b.jpg $EV/}"
  else echo "FAIL dispatch with a $1 record: ${3:-cp b.jpg $EV/} (exit $rc, wanted 2 and '$2')$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
dispatch '{"type": "read-only"}' 'not one that may write files'
holds "p/$EV/b.jpg" old
dispatch '{"type": "workspace-write"}' 'The copy is done'
holds "p/$EV/b.jpg" 'new b.jpg'
# E4 of the follow-up's review: a copy into a further folder a workspace-write run may write ($TMPDIR, as /tmp, and
# its writable_roots) was refused as outside the session folder. An excluded $TMPDIR stays refused.
WW='{"type": "workspace-write", "network_access": false, "exclude_slash_tmp": true, "writable_roots": ["'$T/scratch'"]'
dispatch "$WW, \"exclude_tmpdir_env_var\": false}" 'The copy is done' "cp b.jpg $T/tmp/b.jpg"
holds tmp/b.jpg 'new b.jpg'
dispatch "$WW, \"exclude_tmpdir_env_var\": false}" 'The copy is done' "cp b.jpg $T/scratch/b.jpg"
holds scratch/b.jpg 'new b.jpg'
dispatch "$WW, \"exclude_tmpdir_env_var\": true}" 'the folders this Codex run may write' "cp b.jpg $T/tmp/c.jpg"
# A policy key the dispatcher does not read could narrow what the run may write, so no copy is made, and it is named.
dispatch '{"type": "workspace-write", "readable_roots": []}' 'workspace-write with an unread readable_roots' "cp b.jpg $T/tmp/c.jpg"
[ ! -e "$T/tmp/c.jpg" ] || { echo "FAIL the hook wrote tmp/c.jpg, which the record does not let the run write$(said)"; FAIL=1; }

# #3716: Codex img_put copies allowlisted vendor assets into vendor/ within sandbox rules, and blocks read-only,
# outside-sandbox vendor/ folders, and symlink escapes out of vendor/.
VN=.claude/dashboard/vendor/pkg
mkdir -p "$T/p/$VN" "$T/p/pkg" "$T/vendor"
printf '\x00asm\x01\x00\x00\x00' > "$T/p/pkg/app.wasm"
echo 'vendor js' > "$T/p/pkg/app.js"; echo 'MIT' > "$T/p/pkg/LICENSE"
echo 'old js' > "$T/p/$VN/app.js"
ln -s ../../../../conveyor/conveyor.sh "$T/p/$VN/app.wasm"
ln -s ../../../conveyor "$T/p/.claude/dashboard/vendor/out"
# Bug caught: Codex read-only run must not copy vendor assets into vendor/ or emit image-only refusal wording.
codex read-only '' "cp pkg/app.js $VN/" 'not one that may write files, so the hook copied no files' 'read-only run gets no vendor copy from hook'
if grep -qiF 'image' "$T/err"; then echo "FAIL vendor read-only refusal still mentions image$(said)"; FAIL=1; fi
holds "p/$VN/app.js" 'old js'
# Bug caught: Codex workspace-write must copy vendor assets into vendor/ inside the sandbox and unlink symlinks safely.
codex workspace-write '' "cp pkg/app.wasm pkg/app.js pkg/LICENSE $VN/" 'The copy is done' 'workspace-write copies vendor assets inside sandbox'
holds "p/$VN/app.js" 'vendor js'
holds "p/$VN/LICENSE" 'MIT'
holds p/conveyor/conveyor.sh code
if [ ! -L "$T/p/$VN/app.wasm" ] && cmp -s "$T/p/pkg/app.wasm" "$T/p/$VN/app.wasm"; then
  echo "ok   codex vendor copy preserved binary wasm bytes and replaced symlink"
else
  echo "FAIL codex vendor copy corrupted wasm or left symlink$(said)"; FAIL=1
fi
# Bug caught: Codex workspace-write must refuse copying vendor assets into a vendor/ folder outside its writable roots.
ROOTS='' codex workspace-write '' 'cp pkg/app.wasm ../vendor/' 'the folders this Codex run may write' 'no vendor write outside Codex sandbox'
[ ! -e "$T/vendor/app.wasm" ] || { echo "FAIL the hook wrote ../vendor/app.wasm outside the Codex sandbox$(said)"; FAIL=1; }
# Bug caught: Codex workspace-write must refuse a symlink inside vendor/ pointing outside vendor/.
codex workspace-write '' 'cp pkg/app.js .claude/dashboard/vendor/out/' 'an in-place write to' 'symlink escaping vendor/ stays blocked on Codex'
[ ! -e "$T/p/conveyor/app.js" ] || { echo "FAIL the hook wrote conveyor/app.js through vendor/out symlink$(said)"; FAIL=1; }
# Bug caught: Codex dispatcher enforces read-only vs workspace-write on vendor copies end-to-end.
echo 'old js' > "$T/p/$VN/app.js"
dispatch '{"type": "read-only"}' 'not one that may write files' "cp pkg/app.js $VN/"
holds "p/$VN/app.js" 'old js'
dispatch '{"type": "workspace-write"}' 'The copy is done' "cp pkg/app.js $VN/"
holds "p/$VN/app.js" 'vendor js'
exit $FAIL
