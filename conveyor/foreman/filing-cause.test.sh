#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh filing_read) reads a filing command by an allowlist:
# one plain `gh issue create ... --body-file <path>` (or `-F <path>`), or `foreman.sh ask <project> testissue ...`,
# whose body then passes the checks (a fix issue's `## Cause`, `## Design` with `## What to build`, a `Benefit:` line,
# a `## Done when` bullet). Any other shape (a pipe, a command list, a here-document, a substitution, a redirection, an
# inline `--body`) is refused before the command runs, and the refusal names what it refused and the `--body-file` form.
# Bug caught: the hook parsed each shell shape by its own branch (heredocs, `$(cat <file>)` bodies, `cd` before the
# command, pipes into `--body-file -`), and each new shape a review found was one more branch; a shape no branch knew
# was read wrong, and an issue with no `## Cause` section got through.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha, a host file naming it, a temp folder (TMPDIR) and a folder outside both; every record
# command is noted in calls. alpha is a copy of the empty checkout made once below (ALPHA, by tpl_init, with no global
# git config), not a git init of its own.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M TMPDIR=$T/tmp
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$T/tmp" "$T/out" && cp -a "$ALPHA" "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
. "$SRC/tests/tplgit-helper.sh"; . "$SRC/tests/hookout-helper.sh"
ALPHA=$B/.alpha; tpl_init "$ALPHA" || { echo "FAIL: the checkout alpha was not made" >&2; exit 1; }
# A fix issue's body that passes every check.
GOOD='## What happens now
The pane shows no board.
## Cause
The file is never trimmed.
Benefit: the pane shows the board in the live case.
## Done when
- A test shows the board in the pane.'
# body <name> <text>: the text in the temp folder's file <name>; prints its path.
body() { printf '%s\n' "$2" > "$TMPDIR/$1" && printf '%s' "$TMPDIR/$1"; }
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
hook() { jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | hook_stdout "$M" env CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing; }
# filed <command>: the hook lets the command through, with no word.
filed() { out=$(hook "$1"); [ -z "$out" ] || fail "a good filing command was refused; command: $1; output: $out"; }
# denied <command> <text>...: the hook denies the command with a reason that holds each text.
denied() {
  local c=$1 t; shift; out=$(hook "$c")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "the command was not denied; command: $c; output: $out"
  for t; do
    jq -e --arg t "$t" '.hookSpecificOutput.permissionDecisionReason | contains($t)' <<<"$out" >/dev/null \
      || fail "the refusal does not say '$t'; command: $c; output: $out"
  done
}
# The canonical form each shape refusal names.
FORM="gh issue create --title '<title>' --body-file <path>"
# load: filing-cause.sh in this shell, for the cases that call its readers alone, with foreman.sh's files() as a stub
# that takes every command for a filing (files.test.sh tests files.jq).
load() { . "$SRC/../lib/portable.sh" && . "$SRC/../lib/issueform.sh" || fail "filing-cause.sh was not sourced"; files() { return 0; }; }

# D1: a canonical command with a good body file passes, in each form of its option and path, and is marked in its record.
t_canon() {
case_ canon
local f; f=$(body good.md "$GOOD")
filed "gh issue create --title 'Fix it' --body-file $f"
filed "gh issue create -t \"Fix it\" -F $f -R example/alpha"
filed "gh issue create --title=Fix --body-file='$f'"
filed $'gh issue create \\\n  --title \'Fix it\' \\\n  --body-file '"$f"
# A title with a shell word in single quotes is text; a multibyte title is kept whole.
filed "gh issue create --title 'Fix \$(x) and \`y\`; a | b' --label debug --body-file $f"
filed "gh issue create --title 'Café fails' --body-file $f"
# A relative path is read from the folder the command runs in, the repository here, and a quoted one with a space.
printf '%s\n' "$GOOD" > "$M/my body.md" || fail "the body was not written"
filed "gh issue create --title 'Fix it' --body-file 'my body.md'"
grep -q 'alpha control filing on' "$T/calls" || fail "a good filing was let through without its record marked; calls: $(cat "$T/calls" 2>&1)"
}

# D1: the body file is checked by the shared checks: each missing part is refused with its own text, and a fenced
# heading is no heading. Bug caught: a check read the command text, not the body file it names.
t_body() {
case_ body
local nc=${GOOD/$'## Cause\nThe file is never trimmed.\n'/} feat='Benefit: x.
## Done when
- y.'
denied "gh issue create --title t --body-file $(body nc.md "$nc")" 'needs a "## Cause" section'
# A `bug` label makes a fix issue, in each form of the option; a label that only holds bug, or a title, does not.
denied "gh issue create --title t --label bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t -l 'docs, Bug' --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --label=bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body fence.md "${GOOD/'## Cause'/$'```\n## Cause\n```'}")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body nd.md "$feat"$'\n## What to build\nA button.')" 'needs a "## Design" section'
denied "gh issue create --title t --body-file $(body nb.md "${GOOD/Benefit:/Gain:}")" 'needs a line "Benefit:'
denied "gh issue create --title t --body-file $(body nw.md "${GOOD%%## Done when*}")" '"## Done when" section'
[ ! -s "$T/calls" ] || fail "a refused filing marked a record: $(cat "$T/calls")"
filed "gh issue create --title 'see --label bug' --label debug --body-file $(body f1.md "$feat")"
}

# D1: a body file the hook cannot read is refused, naming why: no such file, a link out of the temp folder and the
# repository, and a file over the size limit. Bug caught: a body the hook could not read let the issue through.
t_unread() {
case_ unread
printf '%s\n' "$GOOD" > "$T/out/body.md" && ln -s "$T/out/body.md" "$TMPDIR/link.md" || fail "the link was not made"
denied "gh issue create --title t --body-file $TMPDIR/none.md" 'the body file was not read' 'none.md: no such file' "$FORM"
denied "gh issue create --title t --body-file $TMPDIR/link.md" 'outside the temp folder'
denied "gh issue create --title t --body-file $T/out/body.md" 'outside the temp folder'
head -c 262145 /dev/zero | tr '\0' x > "$TMPDIR/big.md" || fail "the big file was not made"
denied "gh issue create --title t --body-file $TMPDIR/big.md" 'over the limit of 262144 bytes'
[ ! -s "$T/calls" ] || fail "a refused filing marked a record: $(cat "$T/calls")"
}

# D1: the repository the hook reads a body file in is CONVEYOR_MAIN, as for check-issue, whatever folder the command
# runs in. Bug caught: the hook took the checkout of the command's folder (git rev-parse --show-toplevel), so from a
# linked worktree (here another checkout of alpha) it refused a body in the main checkout that check-issue accepts,
# and outside git it took any folder for the repository.
t_root() {
case_ root; load
local w=$T/wt o=$T/out/plain
cp -a "$ALPHA" "$w" && mkdir -p "$o" && printf '%s\n' "$GOOD" > "$M/body.md" && printf '%s\n' "$GOOD" > "$w/wt.md" \
  && printf '%s\n' "$GOOD" > "$o/plain.md" && body good.md "$GOOD" > /dev/null || fail "the bodies were not made"
# rd <cwd> <body file>: filing_read of a canonical command run in <cwd>.
rd() { FT_REFUSE='' FT_DW=''; filing_read "$(jq -cn --arg d "$1" --arg c "gh issue create --title t --body-file $2" '{cwd: $d, tool_input: {command: $c}}')"; }
rd "$w" "$M/body.md"; [ -z "$FT_REFUSE" ] && [ "$FT_DW" = "$GOOD" ] \
  || fail "a body in CONVEYOR_MAIN ($M) was not read from the other checkout $w; refusal: $FT_REFUSE"
bash "$SRC/check-issue.sh" "$M/body.md" > /dev/null 2>&1 || fail "check-issue refused the body $M/body.md the hook reads"
rd "$w" wt.md; [[ $FT_REFUSE == *'outside the temp folder'* ]] \
  || fail "a body in the checkout $w the command runs in, not CONVEYOR_MAIN, was read; command cwd: $w, file: wt.md; refusal: $FT_REFUSE"
( unset CONVEYOR_MAIN
  rd "$o" plain.md; [[ $FT_REFUSE == *'outside the temp folder'* && $FT_REFUSE != *'and the repository'* ]] \
    || fail "with no CONVEYOR_MAIN, a body in the folder $o outside git was read as in a repository; refusal: $FT_REFUSE"
  rd "$o" "$TMPDIR/good.md"; [ -z "$FT_REFUSE" ] && [ "$FT_DW" = "$GOOD" ] \
    || fail "with no CONVEYOR_MAIN, a body in the temp folder was not read; refusal: $FT_REFUSE" ) || exit 1
}

# D1: body_read checks the file it opened, not the path before it opens it: a link or a size that changes at the
# point between the open and the read is caught. The change is made where body_read resolves the body path after the
# open: p_realpath of the path (the reader before the folder was resolved from inside it) or `cd` into its folder (now);
# BEFORE runs before it resolves, AFTER after, and INO before the file's device and inode are read by its name.
t_race() {
case_ race; load
local left d=$TMPDIR/d nc=${GOOD/$'## Cause\nThe file is never trimmed.\n'/}
mkdir -m 755 "$d" && mkdir -p "$T/out/d" && printf '%s\n' "$nc" > "$d/body.md" && printf 'OUTSIDE\n' > "$T/out/d/body.md" \
  && : > "$TMPDIR/empty.md" && head -c 262144 /dev/zero | tr '\0' x > "$TMPDIR/max.md" && printf 'a\n' > "$TMPDIR/grow.md" \
  || fail "the files were not made"
eval "real_$(declare -f p_realpath)"; eval "real_$(declare -f p_devino)"
AT='' BEFORE='' AFTER='' INO=''
p_realpath() { local r; [ "$1" != "$AT" ] || $BEFORE; real_p_realpath "$@"; r=$?; [ "$1" != "$AT" ] || $AFTER; return "$r"; }
# The `cd` is the case's own, and goes at its end (the unset below).
cd() { local r; [ "${*: -1}" != "${AT%/*}/" ] || $BEFORE; builtin cd "$@" && r=0 || r=$?; [ "${*: -1}" != "${AT%/*}/" ] || $AFTER; return "$r"; }
p_devino() { [ -z "$AT" ] || [ "${1##*/}" != "${AT##*/}" ] || $INO; real_p_devino "$@"; }
# out_link names its folder itself: it also runs inside filing_read, whose own local d (the command's cwd) hides this one.
out_link() { local d=$TMPDIR/d; mv "$d" "$d.in" && ln -s "$T/out/d" "$d"; }
in_dir() { rm "$d" && mv "$d.in" "$d"; }
grow() { head -c 1048576 /dev/zero | tr '\0' y >> "$TMPDIR/grow.md"; }
# p_stat of the open file (`-`) first counts the bytes left unread on it into LEFT, when LEFT is set.
eval "real_$(declare -f p_stat)"
LEFT=''
p_stat() { [ "$1" != - ] || [ -z "$LEFT" ] || wc -c > "$LEFT"; real_p_stat "$@"; }
# Bug caught (review F2): the path was resolved in the temp folder, then the folder became a link out of it. The file
# opened (GOOD, in the temp folder) was checked and passed, so the hook approved the command, and gh, which opens the
# path again, sent the file outside (OUTSIDE here). The path no longer names the file opened when the read ends, so the
# hook (filing_read, the caller in the proof) refuses it.
printf '%s\n' "$GOOD" > "$d/body.md" || fail "the body GOOD was not written"
AT=$d/body.md AFTER=out_link FT_REFUSE='' FT_DW=''
filing_read "$(jq -cn --arg c "gh issue create --title t --body-file $d/body.md" '{cwd: "/", tool_input: {command: $c}}')"
[[ $FT_REFUSE == *'changed while it was read'* && -z $FT_DW && -L $d ]] \
  || fail "the hook approved gh issue create --title t --body-file $d/body.md, swapped to a link out after the path was resolved (it now names $(cat "$d/body.md")); refusal: $FT_REFUSE"
printf '%s\n' "$nc" > "$d.in/body.md" || fail "the body nc was not written back"
# The other way: the file opened is outside (the link), and the path is a folder in the temp folder when resolved.
AT=$d/body.md BEFORE=in_dir AFTER=''
! body_read "$d/body.md" "$M" && [[ $BODY_WHY == *'changed while it was read'* && -z $BODY ]] \
  || fail "the file opened through a link out of the temp folder was read, as the path resolved in it later; body: $BODY; why: $BODY_WHY"
# Bug caught (the review's proof): the folder is a link out at the open, the folder in the temp folder as the path
# resolves, and a link out again as the file's inode is read by its resolved path, which then named the outside file
# opened, so the body outside was read. The inode is now read in the folder resolved, which a link cannot move.
out_link || fail "the folder was not made a link out"
AT=$d/body.md BEFORE=in_dir AFTER='' INO=out_link
! body_read "$d/body.md" "$M" && [[ $BODY_WHY == *'changed while it was read'* && -z $BODY ]] \
  || fail "a link out at the open, in the temp folder as it resolved and out again at the inode check was read through; body: $BODY; why: $BODY_WHY"
# Bug caught (review E1): the folder is a link out at the open, an empty folder another user made as the path
# resolves, and, after its path is read in the temp folder, that folder is moved out with the file opened put in it as
# body.md: the inode matched and the path was in the temp folder, so the body outside was read. One user cannot make
# another's folder; a folder others can write to (mode 777) stands in for it, as either lets another user move it.
# Bug caught (review F1): the same with a folder of mode 775 in the user's own group (`id -g`). That group can have
# other members (staff on macOS), so it was read through; it is refused too.
others_dir() { rm "$d" && mkdir -m "$MODE" "$d" && chgrp "$(id -g)" "$d"; }
move_out() { mv "$d" "$T/out/e" && mv "$T/out/d/body.md" "$T/out/e/body.md"; }
for MODE in 777 775; do
  AT=$d/body.md BEFORE=others_dir AFTER='' INO=move_out
  ! body_read "$d/body.md" "$M" && [[ $BODY_WHY == *"the folder $d, "*'writable by another user'* && -z $BODY ]] \
    || fail "a folder of mode $MODE, moved out of the temp folder with the file opened put in it after its path was read, was read through; body: $BODY; why: $BODY_WHY"
  mv "$T/out/e/body.md" "$T/out/d/body.md" && rm -r "$T/out/e" && ln -s "$T/out/d" "$d" || fail "the link out was not made again"
done
# Bug caught: the size was counted by its own open before the read, so a file that grew after it was read whole.
# Bug caught too: a read with no bound (cat in place of head -c) reads the whole grown file, then refuses it by its
# size, so BODY_WHY and BODY alone pass; the bytes left unread on the file open show that the read stopped early.
AT=$TMPDIR/grow.md BEFORE='' AFTER=grow INO='' LEFT=$TMPDIR/left.n
! body_read "$TMPDIR/grow.md" "$M" && [[ $BODY_WHY == *'over the limit of 262144 bytes'* && -z $BODY ]] \
  || fail "a file that grew past the limit after the open was read; size read: ${#BODY}; why: $BODY_WHY"
# Bug caught too (review F1): a read bound far past the limit (1048577 bytes, one short of the whole file) left 1 byte
# unread and passed a check that only asked for some. The read stops at 262145 (BODY_MAX + 1) bytes, so 1048578 - 262145
# = 786433 stay unread; GNU head reads exactly that, and a head that reads by stdio (BSD) can read ahead by at most one
# buffer (65536 bytes allowed here).
left=$(($(cat "$TMPDIR/left.n" 2>/dev/null) + 0))
((left <= 1048578 - BODY_MAX - 1 && left > 1048578 - BODY_MAX - 1 - 65536)) \
  || fail "the read of a file that grew to 1048578 bytes did not stop at the limit of $BODY_MAX + 1 bytes; bytes left unread: $left, not 786433"
AT='' LEFT=''; unset -f cd; rm -f "$TMPDIR/left.n"
# The limit and an empty file: a file of exactly 262144 bytes is read whole, an empty one is read as empty.
body_read "$TMPDIR/max.md" "$M" && [ "${#BODY}" = 262144 ] || fail "a file at the limit was not read whole; size read: ${#BODY}; why: $BODY_WHY"
body_read "$TMPDIR/empty.md" "$M" && [ -z "$BODY" ] || fail "an empty file was not read as empty; why: $BODY_WHY"
# Only the folders below the temp folder must be the user's alone: a temp folder all users write to, as /tmp is (mode
# 1777), still gives a body file in it; a folder in it that others can write to does not, with no race at all. Nor does
# a folder its group can write to, also when that is the user's own group (`id -g`, as a umask of 002 makes it): that
# group can have other members. Bug caught (review F1): a folder of mode 775 in the user's own group was read.
chmod 1777 "$TMPDIR" && body_read "$TMPDIR/max.md" "$M"; local r=$?; chmod 755 "$TMPDIR"
((r == 0)) || fail "a body file in a temp folder of mode 1777, like /tmp, was refused; why: $BODY_WHY"
mkdir -m 757 "$TMPDIR/o" && mkdir -m 775 "$TMPDIR/g" && chgrp "$(id -g)" "$TMPDIR/g" \
  && cp "$TMPDIR/max.md" "$TMPDIR/o/" && cp "$TMPDIR/max.md" "$TMPDIR/g/" || fail "the folders o and g were not made"
! body_read "$TMPDIR/o/max.md" "$M" && [[ $BODY_WHY == *"the folder $TMPDIR/o, "* ]] \
  || fail "a body file in a folder of mode 757, which other users can write to, was read; why: $BODY_WHY"
! body_read "$TMPDIR/g/max.md" "$M" && [[ $BODY_WHY == *"the folder $TMPDIR/g, "* ]] \
  || fail "a body file in a folder of mode 775 of the user's own group, which may have other members, was read; why: $BODY_WHY"
# A path with no folder is read in the folder the command runs in; a path that names a folder is no file.
( cd "$TMPDIR" && body_read max.md "$M" && [ "${#BODY}" = 262144 ] ) || fail "a body path with no folder, max.md in the temp folder, was not read"
! body_read "$d/" "$M" && [[ $BODY_WHY == *'not a regular file'* ]] || fail "the folder $d/ was read as a body file; why: $BODY_WHY"
# The inode is read by the name in the folder resolved, not through a link: a body path that is a link (two here) to a
# file in the temp folder is followed to it and read, not refused as a file that changed.
in_dir && ln -s d/body.md "$TMPDIR/in1.md" && ln -s "$TMPDIR/in1.md" "$TMPDIR/in2.md" || fail "the links were not made"
body_read "$TMPDIR/in2.md" "$M" && [ "$BODY" = "$(cat "$d/body.md")" ] \
  || fail "a body path $TMPDIR/in2.md, a link to a link to a file in the temp folder, was not read; why: $BODY_WHY"
}

# D1: `foreman.sh ask <project> testissue` is read too: its body word is checked as a fix issue's. Any other testissue
# form is refused. Bug caught: a testissue with no Cause section was let through as no gh command.
t_testissue() {
case_ testissue
local nc=${GOOD/$'## Cause\nThe file is never trimmed.\n'/}
filed "bash $SRC/foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '$GOOD'"
denied "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '$nc'" 'needs a "## Cause" section'
denied "conveyor.sh testissue conveyor/x.test.sh 'Slow' '$GOOD'" 'neither gh issue create nor foreman.sh ask' "$FORM"
denied "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat body.md)\"" 'a command substitution ($(...))' "$FORM"
}

# D2: each compound shell shape is refused through the hook, before any record is marked (fail-closed), naming the
# construct and the canonical form. One of each kind runs the hook; t_shapes reads every shape in the reader alone.
# Each row is the command, \x1f, then the construct the refusal names: a `|` in either is no separator.
t_compound() {
case_ compound
local f c w; f=$(body good.md "$GOOD")
while IFS= read -r -d '' c; do
  w=${c##*$'\x1f'} c=${c%$'\x1f'*}
  denied "$c" "$w" "$FORM"
done < <(printf '%s\x1f%s\0' \
  "cat $f | gh issue create --title t --body-file -" 'a pipe (|)' \
  "cd $TMPDIR && gh issue create --title t --body-file good.md" 'a command list (&&)' \
  "gh issue create --title t --body-file - <<'EOF'"$'\n'"$GOOD"$'\nEOF' 'a here-document (<<)' \
  "gh issue create --title t --body \"\$(cat $f)\"" 'a command substitution ($(...))' \
  "gh issue create --title t --body-file $f 2>&1" 'a redirection (>)')
[ ! -s "$T/calls" ] || fail "a refused shape marked a record: $(cat "$T/calls")"
}

# D2: every disallowed shape, read by filing_read alone (one process, no hook run each): each sets the refusal, which
# names its construct and the canonical form. Bug caught: a shape the reader did not refuse was parsed on.
t_shapes() {
CASE=shapes; load
local c w
while IFS= read -r -d '' c; do
  w=${c##*$'\x1f'} c=${c%$'\x1f'*}
  FT_REFUSE='' FT_DW=''
  filing_read "$(jq -cn --arg c "$c" '{tool_input: {command: $c}}')" || fail "the command was not read as a filing; command: $c"
  [[ $FT_REFUSE == *"$w"* && $FT_REFUSE == *"$FORM"* && -z $FT_DW ]] \
    || fail "the command was not refused naming '$w' and the --body-file form; command: $c; refusal: $FT_REFUSE; body read: $FT_DW"
done < <(printf '%s\x1f%s\0' \
  'cat b.md | gh issue create --body-file -' 'a pipe (|)' \
  'gh issue create --body-file b.md; echo ok' 'a command list (;)' \
  'gh issue create --body-file b.md && echo ok' 'a command list (&&)' \
  'false || gh issue create --body-file b.md' 'a command list (||)' \
  $'gh issue create --body-file b.md\necho ok' 'a line break' \
  'gh issue create --body-file b.md &' 'a background job or a redirection (&)' \
  'gh issue create --body-file b.md &>/dev/null' 'a background job or a redirection (&)' \
  $'gh issue create --body-file - <<EOF\nx\nEOF' 'a here-document (<<)' \
  "gh issue create --body-file - <<< 'x'" 'a here-string (<<<)' \
  'gh issue create --body-file - < b.md' 'a redirection (<)' \
  'gh issue create --body-file b.md >/dev/null' 'a redirection (>)' \
  'gh issue create --body-file b.md >| out' 'a redirection (>|)' \
  'gh issue create --body-file b.md 0>&1' 'a redirection (>)' \
  'gh issue create --body-file <(cat b.md)' 'a process substitution (<(...))' \
  'gh issue create --body-file b.md --title >(cat)' 'a process substitution (>(...))' \
  'gh issue create --title "$(date)" --body-file b.md' 'a command substitution ($(...))' \
  'gh issue create --title $(date) --body-file b.md' 'a command substitution ($(...))' \
  'gh issue create --title `date` --body-file b.md' 'a command substitution (`...`)' \
  'gh issue create --title "`date`" --body-file b.md' 'a command substitution (`...`)' \
  'gh issue create --title "$t" --body-file b.md' 'an expansion ($)' \
  'gh issue create --body-file $f' 'an expansion ($)' \
  "gh issue create --title \$'a\\nb' --body-file b.md" "a \$'...' quote" \
  'gh issue create --title "a\"b" --body-file b.md' 'a backslash (\)' \
  'gh issue create --title a\ b --body-file b.md' 'a backslash (\)' \
  '(gh issue create --body-file b.md)' 'a subshell or a group (()' \
  '{ gh issue create --body-file b.md; }' 'a brace ({)' \
  'gh issue create --body-file b.md # note' 'a comment (#)' \
  'gh issue create --body-file *.md' 'a glob (*)' \
  'gh issue create --body-file ~/b.md' 'a tilde (~)' \
  "gh issue create --title 'open --body-file b.md" "a quote left open (')" \
  'GH_REPO=o/n gh issue create --body-file b.md' 'neither gh issue create nor foreman.sh ask' \
  'env gh issue create --body-file b.md' 'neither gh issue create nor foreman.sh ask' \
  'gh api repos/o/n/issues -F body=@b.md' 'not gh issue create (gh api' \
  'gh issue new --body-file b.md' 'not gh issue create (gh issue new)')
}

# D2: an inline body and each option or word the allowlist does not read are refused, read by filing_shape alone.
# Bug caught: `--body` text was parsed as Bash quotes, and an option whose value gh takes (`--title -F x.md`) moved
# the body file the hook read away from the one gh files.
t_inline() {
CASE=inline; load
local c w
while IFS= read -r -d '' c; do
  w=${c##*$'\x1f'} c=${c%$'\x1f'*}
  ! filing_shape "$c" && [[ $FS_WHY == *"$w"* ]] || fail "filing_shape did not refuse it naming '$w'; command: $c; why: $FS_WHY"
done < <(printf '%s\x1f%s\0' \
  "gh issue create --title t --body 'It breaks.'" 'an inline body (--body)' \
  "gh issue create --title t --body='It breaks.'" 'an inline body (--body=' \
  "gh issue create --title t -b 'It breaks.'" 'an inline body (-b)' \
  "gh issue create --title t -b'It breaks.' --body-file b.md" 'an inline body (-bIt breaks.)' \
  'gh issue create --title t --body-file a.md --body-file b.md' 'a second --body-file' \
  'gh issue create --title t --body-file -' 'a body read from stdin' \
  "gh issue create --title t --body-file ''" 'an empty --body-file' \
  'gh issue create --title t' 'no --body-file' \
  'gh issue create --title t --web --body-file b.md' 'an option the hook does not read (--web)' \
  'gh issue create --title t -Fb.md' 'a word that is no option' \
  'gh issue create extra --body-file b.md' 'a word that is no option' \
  'gh issue create --body-file b.md --title' 'the option --title with no value' \
  'gh issue create -R o/n -R o/m --body-file b.md' 'a second --repo' \
  'gh issue create -R o --body-file b.md' 'a repository that is not owner/name' \
  'foreman.sh ask alpha testissue x.test.sh t' 'a testissue with 2 words' \
  "foreman.sh ask 'al pha' testissue x.test.sh t b" 'a project name that is not one plain word')
# `--title -F x.md` is a title, so the body file is the one after it, as gh reads it.
filing_shape 'gh issue create --title -F --body-file b.md' && [ "$FS_FILE" = b.md ] \
  || fail "the value of --title was read as an option; why: $FS_WHY; file: $FS_FILE"
# With <body> 0 (filing_targets), a bare gh issue create is read: the research lane's filer sends one.
filing_shape 'gh issue create' 0 || fail "a bare gh issue create was not read for its target: $FS_WHY"
}

# unfenced <inline> <quote> <text> keeps what is outside the fences and reads on after each block ends.
t_fence() {
CASE=fence
load
local o
o=$(unfenced 0 "" $'a\n~~~\nx\n~~~\nb\nc') || fail "unfenced failed"
[ "$o" = $'a\nb\nc' ] || fail "text after a closing tilde fence was not read on; got: $o"
o=$(unfenced 1 "" $'a\n```\nx\n```\nb') || fail "unfenced failed"
[ "$o" = $'a\nb' ] || fail "text after a closing backtick fence was not read on; got: $o"
o=$(unfenced 1 "'" $'x $\'```md\ny\n```\'\nafter') || fail "unfenced failed"
[ "$o" = $'\'\nafter' ] || fail "an inline body's closing quote did not end the block, or its opener was not found; got: $o"
o=$(unfenced 0 "" $'a\n```\nx\n```"\ny\n```\nz') || fail "unfenced failed"
[ "$o" = $'a\nz' ] || fail "a here-document fence was closed by a quote, or not by the real fence; got: $o"
o=$(unfenced 1 "'" $'x $\'~~~\n~~~"\nz\n~~~\'\nafter') || fail "unfenced failed"
[ "$o" = $'\'\nafter' ] || fail "a double quote ended a block of a single-quoted body; got: $o"
o=$(unfenced 0 "" $'a\n``` `x`\nb') || fail "unfenced failed"
[ "$o" = $'a\n``` `x`\nb' ] || fail "a backtick opener with a backtick in its info string hid text; got: $o"
# A fence in a (nested) list item closes at its fence read after the item's indent, and a blank line stays inside it.
# The line `    z` after the closing fence is still in the item: it is read only if that fence closed the block.
o=$(unfenced 0 "" $'a\n- * ~~~\n    x\n\n    y\n    ~~~\n    z\nb') || fail "unfenced failed"
[ "$o" = $'a\n    z\nb' ] || fail "a fence in a nested list item was not hidden, or not closed after the item's indent; got: $o"
# Bug caught: a tab counted as no indent, so a tab-indented line in the item ended its block early.
o=$(unfenced 0 "" $'- ~~~\n\tx\n  y\n  ~~~\nb') || fail "unfenced failed"
[ "$o" = $'b' ] || fail "a tab-indented line ended the block of its list item; got: $o"
# A fence four columns past the item indent (`  \t` then two spaces) is code in the block, not its closing fence.
o=$(unfenced 0 "" $'- ~~~\n  \t  ~~~\n  x\n  ~~~\nb') || fail "unfenced failed"
[ "$o" = $'b' ] || fail "a fence four columns past the item indent closed its block; got: $o"
# A line indented less than the item ends the item and its block: the text from it on is read.
o=$(unfenced 0 "" $'- ```\n  x\nb\n- c') || fail "unfenced failed"
[ "$o" = $'b\n- c' ] || fail "a line indented less than the list item did not end its block; got: $o"
# Bug caught: a fence on a later line of a list item was not read after the item's indent, so it hid no block.
o=$(unfenced 0 "" $'- Example:\n    ~~~\n  x\n    ~~~\nb') || fail "unfenced failed"
[ "$o" = $'- Example:\nb' ] || fail "a fence on the line after a list marker was not read after the item's indent; got: $o"
# A paragraph after a blank line, indented less than the item, ends it: a fence 4 columns in after that is no fence.
o=$(unfenced 0 "" $'- a\n\nb\n    ~~~\nx') || fail "unfenced failed"
[ "$o" = $'- a\n\nb\n    ~~~\nx' ] || fail "a list item went on past a paragraph that ended it; got: $o"
# With <mark> 1 (the benefit hold reads fences only this way) every line is kept: a line in a block gets \001, its
# opening fence \002 and its closing fence nothing, for a block in a list item and one left open at the end too.
# Bug caught: without the mode, the benefit hold kept its own fence reader apart from this one.
o=$(unfenced 0 "" $'a\n- ~~~\n  x\n\n  ~~~\nb\n```\ny' 1) || fail "unfenced failed"
[ "$o" = $'a\n\002- ~~~\n\001  x\n\001\n  ~~~\nb\n\002```\n\001y' ] || fail "unfenced 0 \"\" <text> 1 did not mark each fenced line; got: $(printf '%s' "$o" | od -c)"
}

# The engine's selector and the project's both run this file for a change to filing-cause.sh alone.
# Bug caught (#1293's follow-up): a card that changed filing-cause.sh ran its linked tests, but the list was cut to
# five (CARDLINKED): the cap left it out. The case stages a change to issue_no_cause in a copy of the files of this checkout
# that the list reads (below) and asks the engine for the card's list as its Test step does (testsel narrow, then testcap with CARDLINKED; neither runs a
# test): the list comes from the links, the name lookup and the cap together, which the link text alone does not show.
# It then asks the project's selector (.conveyor/test-changed.sh) for its list of the same change.
t_linked() {
CASE=linked
local root W=$B/linked R=$B/linked/r f=conveyor/foreman/filing-cause.sh p t
root=$(cd "$SRC/../.." && pwd -P)
grep -q '^issue_no_cause()' "$root/$f" || fail "$f no longer defines issue_no_cause(): name the file that does here"
# The copy holds only the files the engine and the project's selector read for this change, not the whole checkout: a
# test run traces what each test file reads (.conveyor/test-changed.sh inputsof), and a whole copy named every file of
# the checkout an input, so a change to any file ran this one. A file the engine comes to read is added here; the
# error the list then gives names it. The test files of the name lookup are only listed, never read: each is an empty
# file of its name, so the copy reads none of them.
for p in conveyor/conveyor.sh conveyor/commands/{run,state-dir}.sh conveyor/lib/{control-defaults.json,code.awk} .conveyor/funcs.awk \
  conveyor/lib/{agy,archive,areas,attempts,benefit,bugproof,card,cardland,cardlanes,cardlist,claim,claudelast,contract}.sh \
  conveyor/lib/{control,donewhen,dwwhy,failat,fileeach,flaky,followups,fufile,fullcache,fulltest,ghlimit,gitkeep,grow}.sh \
  conveyor/lib/{heals,healsharmbatch,healslist,healspos,install,issueform,issues,lane,limitcut,lint,loadfactor,machine}.sh \
  conveyor/lib/{mainred,modelpick,needsask,pack,packread,partwait,paths,pick,portable,prompts,push,pushrun,records}.sh \
  conveyor/lib/{redfix,relfix,repeats,review,run,serena,session,slices,slots,speedproof,standing,survey,testaction}.sh \
  conveyor/lib/{testcache,testfiles,testgit,testlines,testlist,testmap,testrules,testrun,testtmpfs,trust,views}.sh \
  conveyor/jq/{agyread,codexread,linkslive,metrics,opencoderead,ranlines,sessionread,tryfold}.jq \
  conveyor/schema/pack.schema.json conveyor/unit/unit.sh package.json \
  conveyor/foreman/filing-{cause,donewhen,exceptions}.sh \
  .conveyor/{engine-areas.json,project.json,test-links.json} \
  .conveyor/{lint-shell,no-browser-tests,no-records-split,test-changed,test-full,test-lint}.sh; do
  mkdir -p "$R/${p%/*}" && cp -p "$root/$p" "$R/$p" || fail "$p was not copied from the checkout"
done
for t in "$root"/conveyor/foreman/filing-cause*.test.sh; do : > "$R/${t#"$root/"}" || fail "${t#"$root/"} was not made in the copy"; done
mkdir -p "$W/home"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm base \
  || fail "the copy was not committed"
sed 's/^issue_no_cause() {/issue_no_cause() { :;/' "$R/$f" > "$W/f.tmp" && mv "$W/f.tmp" "$R/$f" && git -C "$R" add -A || fail "issue_no_cause was not changed"
# The engine of the copy, on the copy as its main, with no host file, so its state folder is the copy's own.
( unset "${!CONVEYOR_TEST_@}" CAPMAX
  export HOME=$W/home XDG_CONFIG_HOME=$W/config CONVEYOR_MAIN=$R CONVEYOR_CARDS=$W/cards
  . "$R/conveyor/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$R/conveyor/commands/run.sh")" || exit 1
  s=$(testsel "$R" narrow) || exit 1; mapfile -t a < <(tail -n +2 <<<"$s")
  CAPMAX=$CARDLINKED testcap "${a[@]}"; echo "$CAPLEFT"; printf '%s\n' "${CAPFILES[@]}" ) > "$W/list" 2> "$W/err" \
  || fail "the card's list of tests was not made for a change to issue_no_cause in $f: $(tail -5 "$W/err")"
grep -qxF conveyor/foreman/filing-cause.test.sh <(tail -n +2 "$W/list") \
  || fail "a card that changes only issue_no_cause in $f does not run conveyor/foreman/filing-cause.test.sh; its list: $(tr '\n' ' ' < "$W/list")"
# The copy has no test records, so the cap keeps the given order; a card's records put the files that failed last first
# (testcap), and any of them can push this file out. Only a list the cap leaves whole runs it whatever the records say.
[ "$(head -1 "$W/list")" = 0 ] \
  || fail "the cap leaves files out of the list of a card that changes only issue_no_cause in $f, so its records can drop conveyor/foreman/filing-cause.test.sh; left out: $(head -1 "$W/list"), list: $(tail -n +2 "$W/list" | tr '\n' ' ')"
# The project's own selector picks the tests the Test step runs. It finds a test by name only when the test's name
# starts with the source's stem (`cause.sh` does not find `filing-cause.test.sh`, though the engine's lookup above does),
# so a rename or a dropped link can leave this file out there alone. Its listing (CONVEYOR_TEST_LIST) runs no test.
( unset "${!CONVEYOR_TEST_@}" CONVEYOR_SHELL_TEST_CASE BASH_ENV; cd "$R" && CONVEYOR_TEST_LIST=$W/plist bash .conveyor/test-changed.sh ) > "$W/pout" 2>&1 \
  || fail "the project's selector made no list for a change to issue_no_cause in $f: $(tail -5 "$W/pout")"
grep -qxF conveyor/foreman/filing-cause.test.sh "$W/plist" \
  || fail "the project's selector (.conveyor/test-changed.sh) does not select conveyor/foreman/filing-cause.test.sh for a change to issue_no_cause in $f; its list: $(tr '\n' ' ' < "$W/plist")"
}

# Bug caught: the empty checkout this file and foreman-session.test.sh make once (tpl_init), before any case sets its
# scratch HOME, read the build user's git config: its init.defaultBranch named the branch, its init.templateDir filled
# .git. Planted as ~/.gitconfig and $XDG_CONFIG_HOME/git/config, and as the GIT_CONFIG_GLOBAL the test step sets.
t_tplhome() {
CASE=tplhome; local h=$B/tplhome how
mkdir -p "$h/xdg/git" "$h/tpl" && : > "$h/tpl/host-marker" && git config -f "$h/.gitconfig" init.defaultBranch host-home \
  && git config -f "$h/xdg/git/config" init.templateDir "$h/tpl" && git config -f "$h/global.gitconfig" init.defaultBranch host-global \
  && git config -f "$h/global.gitconfig" init.templateDir "$h/tpl" || fail "the planted git config was not made"
for how in home global; do
  if [ "$how" = home ]; then (unset GIT_CONFIG_GLOBAL; HOME=$h XDG_CONFIG_HOME=$h/xdg tpl_init "$h/$how")
  else GIT_CONFIG_GLOBAL=$h/global.gitconfig tpl_init "$h/$how"; fi || fail "tpl_init failed under the planted $how config"
  [ ! -e "$h/$how/.git/host-marker" ] && ! grep -q host- "$h/$how/.git/HEAD" \
    || fail "tpl_init read the planted $how config (init.defaultBranch host-$how, init.templateDir $h/tpl): HEAD $(cat "$h/$how/.git/HEAD"), marker $(ls "$h/$how/.git/host-marker" 2>&1)"
done
}

cases=(canon body unread root race testissue compound shapes inline fence linked tplhome)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause]"
