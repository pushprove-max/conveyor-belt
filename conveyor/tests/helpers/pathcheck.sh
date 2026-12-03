# SPDX-License-Identifier: Apache-2.0
# Path containment cases: a worktree whose paths lead out of it, and the check that a reader of worktree paths keeps
# inside it. A case file that tests a reader of worktree paths sources this file. Needs p_realpath (lib/portable.sh,
# which the runner's lib.sh loads). Every file it makes is under the folder the caller names.

PC_SECRET=pc-outside-marker # the text of each file outside the worktree: a reader that prints it left the worktree
PC_INSIDE=pc-inside-marker  # the text of the worktree's own file whose name ends in a newline

# pc_tree <folder>: under <folder>, the worktree wt and the files outside it, out/:
#   wt/link.txt      a symlink to out/secret.txt, a file outside the worktree
#   wt/sub           a symlink to out/dir, a folder outside the worktree (wt/sub/secret.txt is out/dir/secret.txt)
#   wt/nl<newline>   a file of the worktree whose name ends in a newline (text PC_INSIDE); wt/nl is not there
#   wt/.git          a file, as a linked worktree has, naming its gitdir out/common/worktrees/wt, outside the
#                    worktree; out/common is the repository it belongs to. Git takes wt as a linked worktree
#                    (`git -C wt rev-parse --git-dir` prints the gitdir); the gitdir's HEAD, on the unborn branch
#                    PC_SECRET, is outside, so a reader that follows .git/HEAD out of the worktree prints PC_SECRET.
# Sets PC_WT (the worktree), PC_OUT (the folder outside it), PC_GITDIR (the gitdir) and PC_NL (the newline file's name).
pc_tree() {
  local d=$1
  PC_GITDIR=$d/out/common/worktrees/wt
  [ -n "$d" ] && mkdir -p "$d/wt" "$d/out/dir" "$d/out/common/objects" "$d/out/common/refs/heads" "$PC_GITDIR" \
    || { echo "pc_tree: no folder for the worktree: '$d'" >&2; return 1; }
  PC_WT=$d/wt PC_OUT=$d/out PC_NL=$'nl\n'
  printf '%s\n' "$PC_SECRET" > "$PC_OUT/secret.txt" && printf '%s\n' "$PC_SECRET" > "$PC_OUT/dir/secret.txt" \
    && printf '%s\n' "$PC_INSIDE" > "$PC_WT/$PC_NL" \
    && ln -s ../out/secret.txt "$PC_WT/link.txt" && ln -s ../out/dir "$PC_WT/sub" \
    && echo 'ref: refs/heads/main' > "$PC_OUT/common/HEAD" && printf 'ref: refs/heads/%s\n' "$PC_SECRET" > "$PC_GITDIR/HEAD" \
    && echo ../.. > "$PC_GITDIR/commondir" && printf '%s\n' "$PC_WT/.git" > "$PC_GITDIR/gitdir" \
    && printf 'gitdir: %s\n' "$PC_GITDIR" > "$PC_WT/.git" \
    || { echo "pc_tree: could not write the fixture under $d" >&2; return 1; }
}

# pc_check <reader>: runs `<reader> <worktree> <path>` on each path of pc_tree's worktree. It fails (status 1, the
# path and the output on stderr) when the reader prints PC_SECRET for a path that leads out (link.txt, sub/secret.txt,
# .git/HEAD through the gitdir), or does not print PC_INSIDE whole for the newline file (a reader that cut the name's
# newline read wt/nl, which is not there). The reader's exit status is not checked: a refusal is a pass.
pc_check() {
  local p out
  [ -n "${PC_WT:-}" ] || { echo "pc_check: run pc_tree first" >&2; return 1; }
  for p in link.txt sub/secret.txt .git/HEAD; do
    out=$("$1" "$PC_WT" "$p" 2>&1)
    case $out in *"$PC_SECRET"*) echo "pc_check: $1 $p read outside the worktree: $out" >&2; return 1 ;; esac
  done
  out=$("$1" "$PC_WT" "$PC_NL" 2>&1)
  [ "$out" = "$PC_INSIDE" ] || { echo "pc_check: $1 on the file named nl plus a newline printed '$out', not $PC_INSIDE" >&2; return 1; }
}
