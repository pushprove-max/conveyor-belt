#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh on a cp of image files into a tracked folder (#3040). Bugs it catches: the guard refused
# `cp shot.png .claude/plans/<name>-evidence/` and told the session to use the Edit tool, which writes no image; it
# refused the same cp again once the images existed, so evidence could not be refreshed; a pass for images that lets a
# text file, a move or a glob past the guard; and a passed cp that writes through a symlink or a hard link at the
# destination onto code, also one made after the hook approved the call.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
HOOK=$SRC/conveyor/guards/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
EV=.claude/plans/x-evidence
mkdir -p "$T/p/.conveyor" "$T/p/conveyor" "$T/p/$EV" "$T/state"
printf '%s\n' '{"test": {"command": "bash t/all.sh"}}' > "$T/p/.conveyor/project.json"
echo code > "$T/p/conveyor/conveyor.sh"; : > "$T/p/.claude/plans/keep.md"
echo old > "$T/p/$EV/a.png"; echo old > "$T/p/$EV/b.jpg" # ordinary images an earlier cp made
ln -s conveyor.sh "$T/p/conveyor/x.png" # a symlink named as an image, onto conveyor/conveyor.sh
ln "$T/p/conveyor/conveyor.sh" "$T/p/$EV/h.png" # a hard link named as an image, onto the same code
[ "$T/p/conveyor/x.png" -ef "$T/p/conveyor/conveyor.sh" ] || { echo 'FAIL fixture: conveyor/x.png does not lead to conveyor/conveyor.sh'; exit 1; }
git init -q "$T/p" && git -C "$T/p" add -A # tracked top-level folders: .claude, .conveyor and conveyor
for F in a.png b.jpg h.png n.png; do echo "new $F" > "$T/p/$F"; done # the sources
mkdir "$T/p/out"; echo 'new out/x.png' > "$T/p/out/x.png"; echo text > "$T/p/out/x.sh" # a glob's sources (#3192)
FAIL=0
N=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
# <expected exit> <command> <why it matters> [AGENT_KIND] [dir]; OUT = the command the hook has the tool run ('' for none)
check() {
  local rc=0 d=${5-$T/p}; N=$((N + 1))
  jq -cn --arg c "$2" --arg d "$d" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' | said_tee \
    | (cd "$d" && AGENT_KIND=${4-} CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$d CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  OUT=$(jq -r '.hookSpecificOutput.updatedInput.command // empty' "$T/out" 2>/dev/null)
  if [ "$rc" = "$1" ] && { [ "$1" = 0 ] || grep -qF 'an in-place write to' "$T/err"; }; then echo "ok   $2"
  else echo "FAIL $2 (exit $rc, wanted $1): $3$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
# <path under p> <want>: the code file is unchanged and the destination holds the new image, after the hook's command ran
# with POSIXLY_CORRECT set (with it, GNU cp opens through a symlink).
ran_safe() {
  if [ -z "$OUT" ]; then echo "FAIL no rewrite to run: $(said)"; FAIL=1; return; fi
  (cd "$T/p" && POSIXLY_CORRECT=1 bash -c "$OUT") 2> "$T/cperr" || { echo "FAIL the rewritten cp failed: $OUT$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1; }
  if [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ] && [ ! -L "$T/p/$1" ] && [ "$(cat "$T/p/$1")" = "$2" ]; then echo "ok   the hook's command left the code as it was and wrote $1"
  else echo "FAIL ran $OUT: conveyor/conveyor.sh holds '$(cat "$T/p/conveyor/conveyor.sh")', $1 holds '$(cat "$T/p/$1")'$(said)"; FAIL=1; fi
}
# F2 of #3040's review: the images exist from an earlier cp; a refresh used to be refused.
check 0 "cp a.png b.jpg $EV/" 'image files copied again into an existing tracked folder pass'
ran_safe "$EV/b.jpg" 'new b.jpg'
check 0 "cp -t $EV a.webp" 'the -t folder is judged as the last operand is'
check 2 'cp a.png conveyor/conveyor.sh' 'an image source onto a code file is still a write of code'
check 2 "cp a.sh $EV/" 'a text file copied into a tracked folder stays refused'
check 2 "cp a.png a.sh $EV/" 'one text source among images stays refused'
# <words> : the last check's refusal holds them. #3192: the refusal named only Edit, so the session tried shell forms.
told() { if grep -qF -- "$1" "$T/err"; then echo "ok   the refusal says: $1"; else echo "FAIL the refusal lacks '$1'$(said)"; FAIL=1; fi; }
check 2 "mv a.png $EV/" 'the pass is for cp alone: mv stays refused'
told 'cp <image>... <folder>/'
check 2 "cp out/* $EV/" 'a glob of no one image extension can match any file, so it is no image name'
# #3192: a glob of one image extension used to be refused, so a session could not place rebuilt screenshots. Its
# matches are copied as plain image names are: a symlink at the destination is replaced, not written through.
check 0 'cp out/*.png conveyor/' 'a glob of one image extension passes as its matches would'
ran_safe conveyor/x.png 'new out/x.png'
rm -f "$T/p/conveyor/x.png"; ln -s conveyor.sh "$T/p/conveyor/x.png"
# #3192 review: a glob with a name start, as `shots/page-*.png`, was refused; it passes with the same protection.
check 0 'cp out/x*.png conveyor/' 'a glob with a name start before the star passes as its matches would'
ran_safe conveyor/x.png 'new out/x.png'
rm -f "$T/p/conveyor/x.png"; ln -s conveyor.sh "$T/p/conveyor/x.png"
# #3192 review: the guard read words with quotes removed and expanded a quoted or escaped star, which the shell gives
# cp as one literal name, so the rewrite copied files the command never named.
check 2 "cp 'out/*.png' conveyor/" 'a quoted star is a literal name, not a glob'
check 2 'cp out/\*.png conveyor/' 'an escaped star is a literal name, not a glob'
# #3192 review: a name with a space is no plain image word, and its refusal dropped the hint all the same.
check 2 "mv 'out/Board preview.png' $EV/" 'a move of an image whose name has a space is refused'
told 'cp <image>... <folder>/'
check 2 "cp -f out/*.png $EV/" 'a cp with an option other than -t is refused'
told 'cp <image>... <folder>/'
check 2 "cp a.png $EV-new/" 'a folder that does not exist yet is refused'
told "make the folder first: mkdir -p $EV-new"
check 2 "ln -s ../../../conveyor/conveyor.sh $EV/n.png; cp n.png $EV/" \
  'an earlier segment of the same command makes the link after the check, so the cp is not the only segment'
check 2 "timeout 9 cp a.png $EV/" 'the run form is built from the cp words, so a wrapper keeps the refusal'
# F2 of the same review: the rewrite removed the destination before reading the source, so a copy of a file onto
# itself deleted it and the redirect made it again, empty. <path under p>: the hook's command fails as cp does and the
# image keeps its content (the message can come on stdout, as the hook may wrap the command).
kept_self() {
  local rc=0 was; was=$(cat "$T/p/$1")
  (cd "$T/p" && bash -c "$OUT") > "$T/cperr" 2>&1 || rc=$?
  if [ "$rc" != 0 ] && grep -q 'same file' "$T/cperr" && [ -s "$T/p/$1" ] && [ "$(cat "$T/p/$1")" = "$was" ]; then echo "ok   a copy of $1 onto itself left it as it was"
  else echo "FAIL ran $OUT (exit $rc): $1 holds '$(cat "$T/p/$1" 2>&1)'$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1; fi
}
check 0 "cp $EV/a.png $EV/" 'a copy of an image into its own folder is judged as any image cp'
kept_self "$EV/a.png"
check 0 "cp $EV/a.png $EV/a.png" 'the same file named as the destination'
kept_self "$EV/a.png"
# The pass runs cp in a form that unlinks the destination and creates the file anew, never a write through a link.
check 0 'cp a.png conveyor/x.png' 'a symlink named as an image is replaced, not written through'
ran_safe conveyor/x.png 'new a.png'
check 0 "cp h.png $EV/" 'a hard link named as an image is replaced, not the code file it shares'
ran_safe "$EV/h.png" 'new h.png'
# F1 of #3040's review: the link appears after the hook approved the call and before cp opens the destination.
check 0 "cp n.png $EV/" 'no file is at the destination when the hook checks'
ln -s ../../../conveyor/conveyor.sh "$T/p/$EV/n.png"
ran_safe "$EV/n.png" 'new n.png'
# F1 of the review of #3040's fix: Codex got the shell-write refusal for every image cp, which points to the Edit tool,
# and a pass of its plain cp could write through a link made after the hook checked. Codex drops updatedInput, so the
# hook makes the copy itself and refuses the cp, saying it is done. <command> <words the refusal must hold> <why>
# [folder the hook runs in, else the payload's cwd]: the hook exited 2 with those words. The run is workspace-write, as
# a Codex build's is: the hook copies only what the run's sandbox may write (bash-guardrails-imagesandbox.test.sh).
codex() {
  local rc=0; N=$((N + 1))
  jq -cn --arg c "$1" --arg d "$T/p" --arg s "s$N" '{tool_input: {command: $c}, cwd: $d, session_id: $s}' | said_tee \
    | (cd "${4:-$T/p}" && AGENT_KIND=codex CONVEYOR_CODEX_SANDBOX=workspace-write CONVEYOR_CODEX_ROOTS='' CONVEYOR_DEADLINE='' CONVEYOR_CARD=c1 CLAUDE_PROJECT_DIR=$T/p CONVEYOR_GUARD_STATE=$T/state bash "$HOOK") > "$T/out" 2> "$T/err" || rc=$?
  if [ "$rc" = 2 ] && grep -qF "$2" "$T/err"; then echo "ok   codex: $1"
  else echo "FAIL codex: $1 (exit $rc, wanted 2 and '$2'): $3$(said)"; sed 's/^/     /' "$T/err"; FAIL=1; fi
}
# <path under p> <want>: after the hook's own copy, the code is unchanged and the destination is a file with the image.
copied() {
  if [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ] && [ ! -L "$T/p/$1" ] && [ "$(cat "$T/p/$1")" = "$2" ]; then echo "ok   the hook's copy left the code as it was and wrote $1"
  else echo "FAIL after the hook's copy: conveyor/conveyor.sh holds '$(cat "$T/p/conveyor/conveyor.sh")', $1 holds '$(cat "$T/p/$1" 2>&1)'$(said)"; FAIL=1; fi
}
for F in a.png b.jpg h.png n.png; do echo "codex $F" > "$T/p/$F"; done
codex "cp a.png b.jpg $EV/" 'The copy is done' 'Codex refreshes ordinary images in a tracked folder'
copied "$EV/a.png" 'codex a.png'
copied "$EV/b.jpg" 'codex b.jpg'
rm -f "$T/p/$EV/n.png"
codex "cp n.png $EV/" 'The copy is done' 'Codex makes the first copy of an image into a tracked folder'
copied "$EV/n.png" 'codex n.png'
codex "cp a.png $EV/c.png" 'The copy is done' 'the copy runs in the payload cwd, not the folder the hook runs in' "$T/state"
copied "$EV/c.png" 'codex a.png'
rm -f "$T/p/$EV/h.png" "$T/p/conveyor/x.png"
ln "$T/p/conveyor/conveyor.sh" "$T/p/$EV/h.png"; ln -s conveyor.sh "$T/p/conveyor/x.png"
codex "cp h.png $EV/" 'The copy is done' 'a hard link at the destination is replaced, not the code it shares'
copied "$EV/h.png" 'codex h.png'
codex 'cp a.png conveyor/x.png' 'The copy is done' 'a symlink at the destination is replaced, not written through'
copied conveyor/x.png 'codex a.png'
# F2 for Codex: a copy of a file onto itself is refused before the rm, so the image keeps its content.
codex "cp $EV/a.png $EV/" 'same file' 'the copy onto itself fails as cp does'
copied "$EV/a.png" 'codex a.png'

# #3716: vendored static assets and license files copied into an existing physically resolved vendor/ folder pass with
# the same symlink/hardlink-safe rewrite; non-vendor destinations, traversal/symlink escapes, and disallowed file types
# stay blocked.
VN=.claude/dashboard/vendor/pkg
mkdir -p "$T/p/$VN" "$T/p/.claude/dashboard/myvendor" "$T/p/.claude/scripts" "$T/p/pkg" "$T/p/$VN/.codex"
ln -s ../../../conveyor "$T/p/.claude/dashboard/vendor/out" # directory symlink inside vendor/ pointing outside vendor/
printf '\x00asm\x01\x00\x00\x00' > "$T/p/pkg/ghostty-vt.wasm" # raw binary wasm payload
for F in a.js b.mjs c.cjs d.css e.map f.woff g.woff2 h.ttf i.otf j.svg k.ico l.txt LICENSE LICENSE.MIT LICENCE NOTICE COPYING; do
  echo "vendor $F" > "$T/p/pkg/$F"
done
for F in package.json settings.json a.sh a.py a.ts LICENSE.sh LICENSE.json; do
  echo "bad $F" > "$T/p/pkg/$F"
done
ln -s ../../../../conveyor/conveyor.sh "$T/p/$VN/ghostty-vt.wasm" # file symlink onto code
ln "$T/p/conveyor/conveyor.sh" "$T/p/$VN/a.js" # hard link onto code
# Bug caught: vendor cp of binary .wasm, bundles, fonts, and license files into vendor/ used to block with write_block.
check 0 "cp pkg/ghostty-vt.wasm pkg/a.js pkg/d.css pkg/g.woff2 pkg/LICENSE $VN/" \
  'allowlisted vendor assets and LICENSE pass into an existing vendor/ folder'
if [ -n "$OUT" ] && (cd "$T/p" && POSIXLY_CORRECT=1 bash -c "$OUT") 2> "$T/cperr" \
  && [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ] && [ ! -L "$T/p/$VN/ghostty-vt.wasm" ] \
  && cmp -s "$T/p/pkg/ghostty-vt.wasm" "$T/p/$VN/ghostty-vt.wasm" \
  && [ "$(cat "$T/p/$VN/a.js")" = 'vendor a.js' ] && [ "$(cat "$T/p/$VN/LICENSE")" = 'vendor LICENSE' ]; then
  echo "ok   vendor cp preserved binary wasm bytes, wrote assets, and left code untouched"
else
  echo "FAIL vendor cp rewrite failed or corrupted code/bytes: $OUT$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1
fi
# Bug caught: single-extension vendor glob, -t flag, and license variants in vendor/ failed allowlist matching.
check 0 "cp -t $VN pkg/*.wasm pkg/b.mjs pkg/c.cjs pkg/e.map pkg/f.woff pkg/h.ttf pkg/i.otf pkg/j.svg pkg/k.ico pkg/l.txt pkg/LICENSE.MIT pkg/LICENCE pkg/NOTICE pkg/COPYING" \
  'vendor single-extension glob, -t target, and remaining allowlisted extensions/licenses pass'
ran_safe "$VN/LICENSE.MIT" 'vendor LICENSE.MIT'
# Bug caught: single-file target inside vendor/ replacing a symlink onto code must still unlink, never write through.
rm -f "$T/p/$VN/x.wasm"; ln -s ../../../../conveyor/conveyor.sh "$T/p/$VN/x.wasm"
check 0 "cp pkg/ghostty-vt.wasm $VN/x.wasm" 'single-file vendor copy replaces symlink instead of writing through'
if [ -n "$OUT" ] && (cd "$T/p" && POSIXLY_CORRECT=1 bash -c "$OUT") 2> "$T/cperr" \
  && [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ] && [ ! -L "$T/p/$VN/x.wasm" ] \
  && cmp -s "$T/p/pkg/ghostty-vt.wasm" "$T/p/$VN/x.wasm"; then
  echo "ok   single-file vendor copy replaced symlink safely"
else
  echo "FAIL single-file vendor copy failed: $OUT$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1
fi
# Bug caught: self-copy inside vendor/ must fail before rm so the file keeps its content.
check 0 "cp $VN/a.js $VN/" 'vendor copy of a file onto itself fails safely before rm'
kept_self "$VN/a.js"
# Bug caught: TOCTOU symlink swap on the parent vendor/ directory after the hook checks must refuse before rm/write.
mkdir -p "$T/p/.claude/dashboard/vendor/swap"
check 0 "cp pkg/a.js .claude/dashboard/vendor/swap/conveyor.sh.js" 'approved vendor copy before parent dir swap'
rmdir "$T/p/.claude/dashboard/vendor/swap"
ln -s ../../../conveyor "$T/p/.claude/dashboard/vendor/swap"
TOCTOU_RC=0
(cd "$T/p" && POSIXLY_CORRECT=1 bash -c "$OUT") > "$T/cperr" 2>&1 || TOCTOU_RC=$?
if [ "$TOCTOU_RC" != 0 ] && [ ! -e "$T/p/conveyor/conveyor.sh.js" ] && [ "$(cat "$T/p/conveyor/conveyor.sh")" = code ]; then
  echo "ok   swapped parent dir symlink outside vendor/ failed before writing"
else
  echo "FAIL swapped parent dir symlink wrote outside vendor/ (exit $TOCTOU_RC)$(said)"; sed 's/^/     /' "$T/cperr"; FAIL=1
fi
# Bug caught: non-vendor tracked destinations and substring lookalikes must stay blocked for vendor assets.
check 2 'cp pkg/a.js conveyor/' 'vendor asset into non-vendor tracked folder stays blocked'
check 2 'cp pkg/ghostty-vt.wasm .claude/scripts/' 'wasm into non-vendor tracked folder stays blocked'
check 2 'cp pkg/a.js .claude/dashboard/myvendor/' 'substring lookalike myvendor/ is not a vendor/ path component'
# Bug caught: .. traversal, directory symlink escape, and .codex/.git destinations inside vendor/ must stay blocked.
# Run .. traversal against $SRC's vendor/ folder with cwd=$SRC because src_form treats explicit /tmp paths as scratch
# and matches non-tmp targets only against worktrees of the active repository.
check 2 "cp pkg/a.js $SRC/.claude/dashboard/vendor/../../scripts/a.js" '.. traversal out of vendor/ into .claude/scripts stays blocked' '' "$SRC"
check 2 "cp pkg/a.js $SRC/.claude/dashboard/vendor/../../../conveyor/a.js" '.. traversal out of vendor/ into conveyor stays blocked' '' "$SRC"
# Bug caught: src_form must keep allowing explicit temp-folder paths even when the checkout lives under a temp folder.
case "$T" in /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*)
  check 0 "cp pkg/a.js $T/p/.claude/scripts/a.js" 'explicit temp-folder path stays allowed by src_form' ;;
esac
check 2 'cp pkg/a.js .claude/dashboard/vendor/out/' 'directory symlink inside vendor/ pointing outside stays blocked'
check 2 'cp pkg/a.js .claude/dashboard/vendor/out/a.js' 'file target behind directory symlink escaping vendor/ stays blocked'
check 2 "cp pkg/a.js $VN/.codex/" 'vendor copy into .codex/ stays blocked'
# Bug caught: config/script/manifest file types and disallowed single-file targets must stay blocked even in vendor/.
check 2 "cp pkg/package.json $VN/" 'package.json stays blocked in vendor/'
check 2 "cp pkg/settings.json $VN/" 'settings.json stays blocked in vendor/'
check 2 "cp pkg/a.sh $VN/" '.sh stays blocked in vendor/'
check 2 "cp pkg/a.py $VN/" '.py stays blocked in vendor/'
check 2 "cp pkg/a.ts $VN/" '.ts stays blocked in vendor/'
check 2 "cp pkg/LICENSE.sh $VN/" 'LICENSE.sh with disallowed extension stays blocked in vendor/'
check 2 "cp pkg/LICENSE.json $VN/" 'LICENSE.json with disallowed extension stays blocked in vendor/'
check 2 "cp pkg/a.js $VN/evil.sh" 'single-file copy onto disallowed target extension stays blocked'
if grep -qF 'mkdir -p' "$T/err"; then echo "FAIL disallowed file target emitted mkdir -p hint$(said)"; FAIL=1; else echo "ok   disallowed file target omits mkdir -p hint"; fi
# Bug caught: quotes, heredoc, pipe, and chained commands with vendor cp must stay blocked by the allowlist.
check 2 "cp 'pkg/*.wasm' $VN/" 'quoted vendor glob stays blocked'
check 2 "cp pkg/a.js $VN/ <<EOF
x
EOF" 'heredoc on vendor cp stays blocked'
check 2 "echo x | cp pkg/a.js $VN/" 'piped vendor cp stays blocked'
check 2 "true && cp pkg/a.js $VN/" 'chained && vendor cp stays blocked'
check 2 "true; cp pkg/a.js $VN/" 'chained ; vendor cp stays blocked'
# Bug caught: missing vendor/ subfolder and mv into vendor/ must surface the vendor cp form and mkdir -p hint.
check 2 'cp pkg/ghostty-vt.wasm .claude/dashboard/vendor/newpkg/' 'missing vendor/ subfolder stays blocked with hint'
told 'cp <asset>... <vendor-folder>/'
told 'make the folder first: mkdir -p .claude/dashboard/vendor/newpkg'
check 2 "mv pkg/a.js $VN/" 'mv of vendor asset into vendor/ stays blocked with vendor cp hint'
told 'cp <asset>... <vendor-folder>/'
exit $FAIL
