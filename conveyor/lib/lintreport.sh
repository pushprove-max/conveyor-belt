# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh lint`'s report (lintreport), the base complexity list builder (lintbaseprep), and the findings of the
# card's lint gate that it fails (lintfound, lintfoundread). Sourced, never run: by lib/lint.sh, whose functions these
# call (lintcheck, lintindex, linthunkmap, lintfield, lintbasewt, lintbasegone, lintcall, lintfindings, lintresult, lintrule).

# The findings lintgate's last run reported on <worktree>'s change, for `conveyor.sh lint` in its sessions
# (lintfoundread, lintreport): without them, that run, with no base run, lets a session end (lintstop.sh) with a
# finding the gate fails again, such as a complexity finding on a line the change made (when lint.base does not cover
# it) or a finding on a line it did not touch (issue 2813). Given lintrun's <output file>, it writes each reported
# finding to <worktree>.briefs/lint.found, one line {n, file, code, text, at}, at being base's line of a finding on a
# line no hunk of the change holds (lintratchet), else null, and each finding that base has too (both untouched lines
# and range-matched complexity hunks, its old), in the same form, to <worktree>.briefs/lint.old; with none, it removes
# those files. Base's complexity findings live beside them in <worktree>.briefs/lint.base (lintbaseprep), in the same
# form with at always a whole number from 1, paired with <worktree>.briefs/lint.base.hash holding <base>-<lint field hash>.
lintfound() { # <worktree> [<lintrun's output file>]
  local f=$1.briefs/lint.found
  rm -f "$f" "${f%.*}.old" || return 1
  [ -n "${2:-}" ] || return 0
  mkdir -p "${f%/*}" && jq -c '. as $c | .reported[]? | {n: $c.n, file, code, text, at: (.at // null)}' "$2" > "$f" \
    && jq -c '. as $c | .old[]? | {n: $c.n, file, code, text, at}' "$2" > "${f%.*}.old"
}
# The findings in <worktree>.briefs/lint.found, lint.old (old) or lint.base (base), as one JSON array, [] with no file.
# The session can write the file, so each line must be the one object lintfound writes: exactly n (a whole number from
# 1), file (a path), code and text (strings), and at (a whole number from 1, or null when reading found or old). Any
# other line fails the read, its number and text on stdout.
lintfoundread() { # <worktree> [found | old | base] [required cache file]
  local kind=${2:-found} f=${3:-$1.briefs/lint.${2:-found}}
  [ -n "${3:-}" ] || [ -e "$f" ] || { echo '[]'; return 0; }
  jq -Rnr --arg f "$f" --arg kind "$kind" '[inputs] as $l
    | def ok: type == "object" and (keys == ["at", "code", "file", "n", "text"]) and (.n | type == "number" and . >= 1 and . == floor)
        and (.file | type == "string" and . != "") and (.code | type == "string") and (.text | type == "string")
        and ((.at == null and $kind != "base") or (.at | type == "number" and . >= 1 and . == floor));
    (first(range(0; $l | length) as $i | select(($l[$i] | try fromjson catch null) | ok | not) | $i) // null) as $b
    | if $b == null then $l | map(fromjson) | tojson
      else "conveyor lint: \($f) line \($b + 1) is not a finding the lint gate wrote: \($l[$b][0:200])\n" | halt_error(1) end' "$f" 2>&1
}

# True (exit 0) when <index>'s tree changes the pack's lint field or any lint.policy pathspec from <base>, or when the
# policy diff cannot be read.
lintpolicychanged() { # <worktree> <index> <base> <scratch file>
  local l
  local -a pp
  lintfield "$1" "$2" "$3" && return 0
  packget lint l || return 0
  [ -n "$l" ] || return 1
  mapfile -d '' -t pp < <(jq -j '(.policy // [])[] + "\u0000"' <<<"$l")
  [ ${#pp[@]} != 0 ] || return 1
  GIT_INDEX_FILE=$2 git -C "$1" diff --cached --no-renames -z --name-only "$3" -- "${pp[@]}" > "$4" 2>/dev/null || return 0
  [ -s "$4" ]
}

# Runs every command in <entries> (JSON lines {n, c}) on <base> in a temporary base worktree, appending each complexity
# finding in lintfound()'s form (at being base's line number) to <output file>. Returns 0 only when every command ends
# in pass, findings or no files; removes the base worktree before returning.
lintbasebuild() { # <worktree> <base> <key> <entries file> <output file>
  local wt=$1 base=$2 key=$3 entries=$4 out=$5
  local bw=$CARDS/mainrun/$key.lintbase tmp ok=1 e n run cx rc r why
  local -a fs bf
  tmp=$(mktemp -d) || return 1
  : > "$out" || { rm -rf "$tmp"; return 1; }
  if ! lintbasewt "$wt" "$base" "$bw"; then
    echo "conveyor lint: the base worktree for $base could not be made" >&2
    rm -rf "$tmp"; return 1
  fi
  if ! git -C "$bw" ls-files -z > "$tmp/bpaths"; then
    echo "conveyor lint: the files of base commit $base could not be listed" >&2
    ok=''
  fi
  while [ -n "$ok" ] && IFS= read -r e; do
    [ -n "$e" ] || continue
    n=$(jq -r '.n' <<<"$e")
    run=$(jq -r '.c.run' <<<"$e")
    cx=$(jq -c '.c.complexity' <<<"$e")
    mapfile -d '' -t fs < <(jq -j '.c.files[] + "\u0000"' <<<"$e")
    [ ${#fs[@]} != 0 ] || continue
    if ! git -C "$bw" ls-files -z -- "${fs[@]}" > "$tmp/m"; then
      echo "conveyor lint: the files of lint command $n on base commit $base could not be listed" >&2
      ok=''; break
    fi
    [ -s "$tmp/m" ] || continue
    bf=(); [[ $run != *'{files}'* ]] || mapfile -d '' -t bf < "$tmp/m"
    rc=0; lintcall "$bw" '' "$run" "$tmp/bout" "${bf[@]}" 9>&- || rc=$?
    lintfindings "$tmp/bout" "$tmp/bpaths" > "$tmp/bfound" || : > "$tmp/bfound"
    IFS=$'\t' read -r r why < <(lintresult "$rc" "$tmp/bout" "$(wc -l < "$tmp/bfound" | tr -d ' ')" "$LINT_OVER")
    case $r in
      pass|findings)
        jq -c --argjson n "$n" --argjson cx "$cx" 'select(.code | IN($cx[])) | {n: $n, file, code, text, at: .line}' "$tmp/bfound" >> "$out" \
          || { echo "conveyor lint: the findings of lint command $n on base commit $base could not be written" >&2; ok=''; break; } ;;
      *)
        echo "conveyor lint: lint command $n on base commit $base ended in $r: $why" >&2
        ok=''; break ;;
    esac
  done < "$entries"
  lintbasegone "$wt" "$bw"
  rm -rf "$tmp"
  [ -n "$ok" ]
}

# Removes stale base lists from <dir>, keeping lock, <keep>, and any list for <lhash> whose commit is a live
# worktree's HEAD. Runs under the lintbase lock. Does nothing if the worktrees cannot be listed.
lintbaseprune() { # <worktree> <dir> <keep key> <lhash>
  local wt=$1 dir=$2 keep=$3 lhash=$4 raw heads e name
  raw=$(git -C "$wt" worktree list --porcelain 2>/dev/null) || return 0
  heads=$(sed -n 's/^HEAD //p' <<<"$raw")
  [ -n "$heads" ] || return 0
  for e in "$dir"/*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    name=${e##*/}
    case $name in
      lock|"$keep") continue ;;
    esac
    if [[ $name == *-"$lhash" ]] && grep -qxF "${name%-"$lhash"}" <<<"$heads"; then
      continue
    fi
    rm -f "$e"
  done
}

# Compare each pathspec group separately so a source exclusion cannot mask a trigger or policy change.
lintbaseclean() { # <worktree> <prior> <base> <pathspec array>
  local -a paths
  mapfile -d '' -t paths < <(jq -j '.[] + "\u0000"' <<<"$4") && wait $! || return 1
  [ ${#paths[@]} = 0 ] || git -C "$1" diff --quiet --no-renames "$2" "$3" -- "${paths[@]}"
}

# Under the writer lock, select the newest compatible list. A failed comparison leaves the command in the build.
lintbaselist() { # <worktree> <base> <key> <scratch dir> <lint field>
  local wt=$1 base=$2 key=$3 t=$4 l=$5 file prior='' old policy e fs tr
  for file in "$CARDS/lintbase/"*-"${key#*-}"; do
    [[ -f $file && ! -L $file && ( -z $prior || $file -nt $prior ) ]] || continue
    prior=$file
  done
  old=${prior##*/} old=${old%-*}
  if [[ ! $old =~ ^[0-9a-f]+$ || ${#old} -ne ${#base} ]] ||
    ! policy=$(jq -c '.policy // []' <<<"$l") || ! lintbaseclean "$wt" "$old" "$base" "$policy" ||
    ! lintfoundread "$wt" base "$prior" > "$t/old"; then
    [ ! -s "$t/old" ] || cat "$t/old" >&2
    lintbasebuild "$wt" "$base" "$key" "$t/entries" "$t/list"
    return
  fi
  : > "$t/dirty" || return 1
  while IFS= read -r e; do
    if fs=$(jq -c '.c.files' <<<"$e") && lintbaseclean "$wt" "$old" "$base" "$fs" &&
      tr=$(jq -c '.c.triggers // []' <<<"$e") && lintbaseclean "$wt" "$old" "$base" "$tr"; then
      continue
    fi
    printf '%s\n' "$e" >> "$t/dirty" || return 1
  done < "$t/entries" || return 1
  if [ ! -s "$t/dirty" ]; then
    cp "$prior" "$t/list"
    return
  fi
  lintbasebuild "$wt" "$base" "$key" "$t/dirty" "$t/new" || return 1
  jq -c --slurpfile dirty "$t/dirty" --slurpfile new "$t/new" '
    ($dirty | map(.n)) as $ns | (map(select(.n | IN($ns[]) | not)) + $new) | sort_by(.n)[]' "$t/old" > "$t/list"
}

# Opening the immutable list pins it through a concurrent prune. A lost open races back through the locked recheck.
lintbasecopy() { # <cache> <brief file> <key>
  local f=$2 tmp=$2.tmp.$BASHPID
  [ -f "$1" ] || return 1
  cat < "$1" > "$tmp" && printf '%s\n' "$3" > "$tmp.hash" &&
    mv -f "$tmp" "$f" && mv -f "$tmp.hash" "$f.hash" ||
    { rm -f "$tmp" "$tmp.hash"; return 1; }
}

# Writes main's complexity findings at <worktree>'s HEAD to <worktree>.briefs/lint.base in lintfound()'s form and
# <base>-<lint field hash> to <worktree>.briefs/lint.base.hash, cached per (base commit, lint field hash) under
# $CARDS/lintbase/. One lock ($CARDS/lintbase/lock) guards builds, writes, and pruning of stale lists
# (lintbaseprune). Only commands with a complexity list, ratchet on, and no size entry run. On any error or skipped
# command, writes no cache entry and removes lint.base and lint.base.hash so conveyor.sh lint lets the gate decide.
# Never writes to stdout (session() callers capture stdout as JSON).
lintbaseprep() { # <worktree>
  local wt=$1 f=$1.briefs/lint.base l base lhash key dir cache lock tmp cxs
  lintrule || { rm -f "$f" "$f.hash"; return 0; }
  packget lint l || { rm -f "$f" "$f.hash"; return 0; }
  [ -n "$l" ] || { rm -f "$f" "$f.hash"; return 0; }
  cxs=$(jq -c '.commands // [] | to_entries[] | select(.value.size == null and .value.ratchet != false and ((.value.complexity // []) | length) > 0) | {n: (.key + 1), c: .value}' <<<"$l" 2>/dev/null)
  [ -n "$cxs" ] || { rm -f "$f" "$f.hash"; return 0; }
  base=$(git -C "$wt" rev-parse -q --verify HEAD 2>/dev/null) || { rm -f "$f" "$f.hash"; return 0; }
  lhash=$(git -C "$wt" hash-object --stdin <<<"$l" 2>/dev/null) || { rm -f "$f" "$f.hash"; return 0; }
  dir=$CARDS/lintbase key=$base-$lhash cache=$dir/$key lock=$dir/lock
  mkdir -p "$wt.briefs" "$dir" 2>/dev/null || { rm -f "$f" "$f.hash"; return 0; }
  lintbasecopy "$cache" "$f" "$key" && return 0
  (
    exec 9>"$lock" && flock 9 || exit 1
    if [ ! -f "$cache" ]; then
      tmp=$(mktemp -d "$dir/.build.XXXXXXXX") || exit 1
      trap 'rm -rf "$tmp"' EXIT
      printf '%s\n' "$cxs" > "$tmp/entries" || exit 1
      lintbaselist "$wt" "$base" "$key" "$tmp" "$l" || exit 1
      mv -f "$tmp/list" "$cache" || exit 1
      lintbaseprune "$wt" "$dir" "$key" "$lhash"
    fi
    lintbasecopy "$cache" "$f" "$key" || exit 1
  ) || rm -f "$f" "$f.hash"
  return 0
}

# `conveyor.sh lint`: the pack's lint commands on <worktree>'s tree, the change being from <base>, with no base run:
# each command's result, then its findings on lines the change added or changed (every line of a file <base> lacks,
# complexity findings in such a new file included), and every finding of a `ratchet: false` command, which fail the
# check (exit 1); a complexity finding on a changed line of a file <base> has is compared with main's complexity
# findings at <base> (<worktree>.briefs/lint.base, lintbaseprep) using lintkind() and lintmatch() (LINTJQ, lib/lint.sh):
# when lint.base is present and valid, lint.base.hash matches <base>-<lint field hash> (and the pack's lint field did
# not change during this run), and neither the command's triggers nor lint.policy (or the pack's lint field) changed,
# a finding main lacks fails too, and a finding main has stays under "the gate decides these"; when lint.base or
# lint.base.hash is missing, cannot be read, or is for another base commit or lint field, or a trigger or policy file
# changed, it stays under "the gate decides these". Findings
# on other lines are counted, not judged here. A finding that the card's lint gate reported (<worktree>.briefs/lint.found,
# lintfoundread) fails too: the same command, file and code, and the same text, every number counting as equal in a
# complexity finding as the gate counts it (nt(), LINTJQ in lib/lint.sh), one to one. On a line the change did not touch,
# base's line of it (baseat()) must be the entry's at or, for an entry the gate found on a line the change made (at null),
# the at of no old finding of the same command, file, code and text (lint.old): so the stale entry of a fixed finding
# does not fail an old, unchanged one of the same text elsewhere in the file, and a finding whose line the session
# restored still fails. Exit 0 with no finding that fails it; 2 when a command ends in an execution error and none does,
# or the tree, lint.found or lint.old cannot be read.
lintreport() { # <worktree> <base>
  local out t o rc=0 hasbase=false pol=false l='' l2='' lhash=''
  packget lint l 2>/dev/null || l=''
  out=$(lintcheck "$1" "$2") || return 2
  [ -n "$out" ] || { echo "conveyor lint: the pack $PACK sets no lint commands"; return 0; }
  packget lint l2 2>/dev/null || l2=''
  t=$(mktemp -d) || return 2
  lintfoundread "$1" > "$t/found" || { cat "$t/found" >&2; rm -rf "$t"; return 2; }
  lintfoundread "$1" old > "$t/old" || { cat "$t/old" >&2; rm -rf "$t"; return 2; }
  if [ -e "$1.briefs/lint.base" ]; then
    if [ ! -f "$1.briefs/lint.base" ] || [ ! -r "$1.briefs/lint.base" ]; then
      echo "conveyor lint: $1.briefs/lint.base could not be read; the gate decides complexity findings" >&2
      echo '[]' > "$t/base"
    elif ! lintfoundread "$1" base > "$t/base"; then
      if [ -s "$t/base" ]; then cat "$t/base" >&2
      else echo "conveyor lint: $1.briefs/lint.base could not be read; the gate decides complexity findings" >&2; fi
      echo '[]' > "$t/base"
    elif [ ! -f "$1.briefs/lint.base.hash" ] || [ ! -r "$1.briefs/lint.base.hash" ]; then
      echo "conveyor lint: $1.briefs/lint.base.hash could not be read; the gate decides complexity findings" >&2
      echo '[]' > "$t/base"
    elif [ -z "$l" ] || [ "$l" != "$l2" ] || ! lhash=$(git -C "$1" hash-object --stdin <<<"$l" 2>/dev/null); then
      echo "conveyor lint: the pack's lint field changed during this run; the gate decides complexity findings" >&2
      echo '[]' > "$t/base"
    elif [ "$(cat "$1.briefs/lint.base.hash" 2>/dev/null; printf x)" != "$2-$lhash"$'\nx' ]; then
      echo "conveyor lint: $1.briefs/lint.base.hash line 1 is not the key for base $2 and this lint field; the gate decides complexity findings" >&2
      echo '[]' > "$t/base"
    else
      hasbase=true
    fi
  else
    echo '[]' > "$t/base"
  fi
  { lintindex "$1" "$t/index" && linthunkmap "$1" "$t/index" "$2" "$out" "$t/st" > "$t/hunks"; } \
    || { rm -rf "$t"; echo "conveyor lint: the change in $1 could not be read" >&2; return 2; }
  ! lintpolicychanged "$1" "$t/index" "$2" "$t/st" || pol=true
  o=$(jq -rs --slurpfile h "$t/hunks" --slurpfile g "$t/found" --slurpfile od "$t/old" --slurpfile bs "$t/base" \
    --argjson hasbase "$hasbase" --argjson pol "$pol" "$LINTJQ"'$h[0] as $h | $g[0] as $g | $od[0] as $od | $bs[0] as $bs
    | def loc: "  \(.file):\(.line)\(if .column then ":\(.column)" else "" end): \(.text)";
    map(. as $c | [$g[] | select(.n == $c.n)] as $mine | [$od[] | select(.n == $c.n)] as $old
      | ($hasbase and ($pol | not) and ($c.triggered | not)) as $usebase
      | (if $usebase then [$bs[] | select(.n == $c.n) | {file, code, text, line: .at}] else [] end) as $bl
      | .findings |= (map(lintkind($h; $c.complexity))
        | (if $usebase then lintmatch($bl; $c.complexity).each else map(. + {old: true}) end)
        | map(. + {made: (.kind == "card" or .kind == "range"),
                   rule: ($c.ratchet == false or .kind == "card" or (.kind == "range" and (.old | not)))})
        | reduce .[] as $f ({used: {}, out: []}; . as $s
          | (if $f.rule then null else ($f.at // ($f.line | baseat($h[$f.file].hunks | arrays // []))) as $a
            | first(range(0; $mine | length) as $i | $mine[$i] | select(($s.used["\($i)"] | not)
              and .file == $f.file and .code == $f.code and nt($c.complexity) == ($f | nt($c.complexity))
              and ($f.made or (if .at == null then any($old[]; .file == $f.file and .code == $f.code and .at == $a
                and nt($c.complexity) == ($f | nt($c.complexity))) | not else .at == $a end))) | $i) // null end) as $k
          | if $k == null then .out += [$f + {left: false}] else .used["\($k)"] = true | .out += [$f + {left: true}] end) | .out)
      | . + {
      fail: [.findings[] | select(.rule)],
      left: [.findings[] | select(.left)],
      gate: (if $c.ratchet == false then [] else [.findings[] | select(.made and (.rule | not) and (.left | not) and (.code | IN($c.complexity[])))] end),
      other: (if $c.ratchet == false then 0 else [.findings[] | select((.made | not) and (.left | not))] | length end)}) as $cs
    | ($cs[] | "lint command \(.n) (\(.run)): \(if .result == "findings" then "findings: \(.findings | length)"
        elif .result == "skipped" then "skipped: missing \(.why)" elif .result == "error" then "execution error: \(.why)" else .result end)"),
      ([$cs[].fail[]] | select(length > 0) | "Findings that fail the check (on lines this change made, and every finding of a ratchet: false command):", (.[] | loc)),
      ([$cs[].left[]] | select(length > 0) | "Findings that fail the check (the card'"'"'s lint gate reported them on this change, and fails them again):", (.[] | loc)),
      ([$cs[].gate[]] | select(length > 0) | "The gate decides these (a size finding on a line this change made):", (.[] | loc)),
      ([$cs[].other] | add | select(. > 0) | "\(.) finding(s) on lines this change did not touch: counted, not judged here."),
      "exit \(if [$cs[].fail[], $cs[].left[]] != [] then 1 elif any($cs[]; .result == "error") then 2 else 0 end)"' <<<"$out") \
    || { rm -rf "$t"; echo "conveyor lint: the results could not be read" >&2; return 2; }
  rm -rf "$t"
  printf '%s\n' "${o%$'\n'exit *}"; rc=${o##*$'\n'exit }
  return "$rc"
}
