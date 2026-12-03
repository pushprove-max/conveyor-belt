# SPDX-License-Identifier: Apache-2.0
# Sourced by foreman.sh after lib.sh (records, record_of, repo_slug) and filing-cause.sh, whose allowlist reads the
# command here as the filing checks read it (filing_shape).
# filing_targets <hook input> <records, as records prints them>: the record the filing command files in, "<repo> TAB
# <main>", so foreman.sh filing marks and holds only that one, and no other project's record. The command is read by
# filing_shape, which reads only one plain command: `gh issue create`, with or without a body file (the research lane's
# filer sends a bare one), files in the record of the repository its -R or --repo names (record_of), or with neither in
# the record of the checkout the hook input's cwd is in (its own folder when it gives none: filing_checkout);
# `foreman.sh ask <project> testissue` files in the record of that name. A repository with no record prints nothing for
# it: no record builds its issues. Nonzero, with what was not read on stdout, for a command filing_shape refuses, a
# folder that is in no record's checkout, or a command that names GH_REPO (gh files where its value says).
filing_targets() {
  local cmd d t
  cmd=$(jq -r '.tool_input.command // ""' <<<"$1" 2>/dev/null) || { echo 'the hook input was not read'; return 1; }
  [[ $cmd != *GH_REPO* ]] || { echo 'the command names GH_REPO'; return 1; }
  filing_shape "$cmd" 0 || { printf '%s, in: %s' "$FS_WHY" "${cmd:0:200}"; return 1; }
  if [ "$FS_KIND" = testissue ]; then awk -F'\t' -v r="$FS_PROJECT" '$1 == r' <<<"$2"; return 0; fi
  if [ -n "$FS_REPO" ]; then record_of "$FS_REPO" "$2"; return 0; fi
  d=$(jq -r '.cwd // empty | strings' <<<"$1" 2>/dev/null); [ -n "$d" ] || d=$PWD
  t=$(filing_checkout "$d" "$2") || { printf '%s' "$t"; return 1; }
  printf '%s\n' "$t"
}
# filing_checkout <folder> <records>: the record of the checkout the folder is in: the record of its remote's
# repository, else the record whose main is that checkout (a worktree of it too); nonzero, saying why, when neither.
filing_checkout() {
  local top v m rec main
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || { printf 'the folder %s is no git checkout' "$1"; return 1; }
  if v=$(repo_slug "$top"); then record_of "$v" "$2"; return 0; fi
  m=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); m=${m%/.git}
  while IFS=$'\t' read -r rec main; do [ -n "$main" ] && [ "$main" -ef "$m" ] && { printf '%s\t%s\n' "$rec" "$main"; return 0; }; done <<<"$2"
  printf "the checkout %s has no remote and is no record's main" "$top"; return 1
}
# filing_bad <repo> <main> <output> <exit status> <what ran>: adds to the caller's bad the record, its main and why the
# command failed there: the output's last line, else (it printed nothing, as a host that does not answer may) what ran
# and its exit status, so a refusal never gives an empty reason.
filing_bad() {
  local l=${3##*$'\n'}
  [ -n "${l//[[:space:]]/}" ] || l="$5 printed nothing (exit $4)"
  bad+=("$1 (record main $2: $l)")
}
# filing_left <hook input> <records> <records queue_again left held, space-separated>: of those, FILING_OWN holds the
# ones this filing files in (filing_targets), which the Foreman sets back by hand; FILING_OTHER holds the rest, another
# filing's: they stay listed in $SF/held and the next filing's end sets them back, so the Foreman is never asked to
# change another project's start mode.
filing_left() {
  local t r
  FILING_OWN='' FILING_OTHER=''
  t=$(filing_targets "$1" "$2") || t=''
  for r in $3; do
    if cut -f1 <<<"$t" | grep -qxF -- "$r"; then FILING_OWN+="${FILING_OWN:+ }$r"; else FILING_OTHER+="${FILING_OTHER:+ }$r"; fi
  done
}
