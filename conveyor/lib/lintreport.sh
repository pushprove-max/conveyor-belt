# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh lint`'s report (lintreport), the base complexity list builder (lintbaseprep), and the findings of the
# card's lint gate that it fails (lintfound, lintfoundread). Sourced, never run: by lib/lint.sh, whose functions these
# call (lintcheck, lintindex, linthunkmap, lintfield, lintbasewt, lintbasegone, lintscope, lintslotpool, lintinvoke, lintfindings, lintresult, lintrule).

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

# Use the detached index to scope each command just as lintcheck does. Keep the command numbers
# that replace all their findings, even when no matching file survives.
lintbasebuild() { # <worktree> <base> <key> <scratch dir> [prior commit]
  local wt=$1 base=$2 key=$3 t=$4 old=$5
  local bw=$CARDS/mainrun/$key.lintbase ok=1 e n run cx rc r why ix c
  local LINT_F LINT_GO LINT_FULL full=1
  [ -z "$old" ] || full=''
  : > "$t/new" && : > "$t/full" || return 1
  if ! lintbasewt "$wt" "$base" "$bw"; then
    echo "conveyor lint: the base worktree for $base could not be made" >&2
    return 1
  fi
  if ! ix=$(git -C "$bw" rev-parse --git-path index) || ! git -C "$bw" ls-files -z > "$t/bpaths"; then
    echo "conveyor lint: the files of base commit $base could not be listed" >&2
    ok=''
  fi
  while [ -n "$ok" ] && IFS= read -r e; do
    n=$(jq -r '.n' <<<"$e")
    c=$(jq -c '.c' <<<"$e")
    run=$(jq -r '.run' <<<"$c")
    cx=$(jq -c '.complexity' <<<"$c")
    if ! lintscope "$bw" "$ix" "${old:-$base}" "$c" "$full" "$t/scope"; then
      echo "conveyor lint: the files of lint command $n on base commit $base could not be listed" >&2
      ok=''; break
    fi
    if [ -n "$LINT_FULL" ] && [ -n "$old" ]; then
      echo "$n" >> "$t/full" || { ok=''; break; }
    fi
    [ -n "$LINT_GO" ] || continue
    rc=0; lintinvoke "$bw" '' "$run" "$t/bout" "${LINT_F[@]}" 9>&- || rc=$?
    lintfindings "$t/bout" "$t/bpaths" > "$t/bfound" || { ok=''; break; }
    IFS=$'\t' read -r r why < <(lintresult "$rc" "$t/bout" "$(wc -l < "$t/bfound" | tr -d ' ')" "$LINT_OVER")
    case $r in
      pass|findings)
        jq -c --argjson n "$n" --argjson cx "$cx" 'select(.code | IN($cx[])) | {n: $n, file, code, text, at: .line}' "$t/bfound" >> "$t/new" \
          || { echo "conveyor lint: the findings of lint command $n on base commit $base could not be written" >&2; ok=''; break; } ;;
      *)
        echo "conveyor lint: lint command $n on base commit $base ended in $r: $why" >&2
        ok=''; break ;;
    esac
  done < "$t/entries" || ok=''
  lintbasegone "$wt" "$bw"
  [ -n "$ok" ] || return 1
  if [ -z "$old" ]; then
    jq -sc 'sort_by(.n, .file)[]' "$t/new" > "$t/list"
    return
  fi
  jq -c --slurpfile full "$t/full" --slurpfile new "$t/new" --rawfile paths "$t/changed" '
    ($paths | split("\u0000") | INDEX(.)) as $changed |
    (map(select((.n | IN($full[]) | not) and ($changed[.file] == null))) + $new) | sort_by(.n, .file)[]' "$t/old" > "$t/list"
}

# Only prune published lists, never another builder's scratch directory or lock.
lintbaseprune() { # <worktree> <dir> <keep key> <lhash>
  local wt=$1 dir=$2 keep=$3 lhash=$4 raw heads e name
  local -a lists=("$dir"/*-*)
  raw=$(git -C "$wt" worktree list --porcelain) || return 1
  heads=$'\n'$raw$'\n'
  [[ $heads == *$'\nHEAD '* ]] || return 0
  for e in "${lists[@]}"; do
    name=${e##*/}
    [[ $name =~ ^[0-9a-f]+-[0-9a-f]+$ && $name != "$keep" && ! -e $e.lock ]] || continue
    if [[ $name == *-"$lhash" && $heads == *$'\nHEAD '"${name%-*}"$'\n'* ]]; then
      continue
    fi
    rm -f "$e" || return 1
  done
}

# Select the newest compatible list. Set prior for a clean link, old for a partial build, neither
# for a cold build. Compare each group separately so exclusions cannot mask a trigger or policy.
lintbaselist() { # <worktree> <base> <key> <lint field>
  local file from='' count rev
  local -a groups changed
  # Try the union without exclusions first. For other Git magic or exclusion-only groups,
  # go straight to the exact comparisons.
  mapfile -d '' -t groups < <(jq -j '
    [.commands // [] | to_entries[] | select(.value.size == null and .value.ratchet != false and
      ((.value.complexity // []) | length) > 0) | {n: (.key + 1), c: .value}] as $entries |
    ($entries | map(tojson) | join("\n")) + "\u0000",
    ([.policy // [], ($entries[] | .c.files, .c.triggers // [])] as $sets |
    ($sets | map(select(length > 0) | map(select(startswith(":(exclude)") | not)))) as $positive |
    (if all($positive[]; length > 0 and all(.[]; startswith(":") | not))
      then ($positive | add // []) else [] end, $sets[]) |
    (length | tostring) + "\u0000", (.[] + "\u0000"))' <<<"$4") && wait $! || return 1
  cxs=${groups[0]}
  [ -n "$cxs" ] || return 1
  for file in "$CARDS/lintbase/"*-"${3#*-}"; do
    [[ -f $file && ! -L $file && ( -z $from || $file -nt $from ) ]] || continue
    from=$file
  done
  rev=${from##*/} rev=${rev%-*}
  [[ $rev =~ ^[0-9a-f]+$ && ${#rev} -eq ${#2} ]] || return 0
  local i=1 group=0
  while ((i < ${#groups[@]})); do
    count=${groups[i]}
    if ((count)); then
      mapfile -d '' -t changed < <(git -C "$1" diff --name-only --no-renames -z "$rev" "$2" -- "${groups[@]:i+1:count}") && wait $! || return 1
      if ((group == 0)); then
        ((${#changed[@]})) || break
      elif ((${#changed[@]})); then
        ((group == 1)) || old=$rev
        return 0
      fi
    fi
    i=$((i + count + 1)) group=$((group + 1))
  done
  prior=$from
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
# $CARDS/lintbase/. Hits need no lock. Misses reserve a slot if needed before locking the key for publication.
# Only commands with a complexity list, ratchet on, and no size entry run. On any error or skipped
# command, writes no cache entry and removes lint.base and lint.base.hash so conveyor.sh lint lets the gate decide.
# Never writes to stdout (session() callers capture stdout as JSON).
lintbaseprep() { # <worktree>
  local wt=$1 f=$1.briefs/lint.base l base lhash key dir cache lock tmp cxs
  lintrule || { rm -f "$f" "$f.hash"; return 0; }
  packget lint l || { rm -f "$f" "$f.hash"; return 0; }
  [ -n "$l" ] || { rm -f "$f" "$f.hash"; return 0; }
  base=$(git -C "$wt" rev-parse -q --verify HEAD 2>/dev/null) || { rm -f "$f" "$f.hash"; return 0; }
  lhash=$(git -C "$wt" hash-object --stdin <<<"$l" 2>/dev/null) || { rm -f "$f" "$f.hash"; return 0; }
  dir=$CARDS/lintbase key=$base-$lhash cache=$dir/$key lock=$cache.lock
  [[ -d $wt.briefs && -d $dir ]] || mkdir -p "$wt.briefs" "$dir" || { rm -f "$f" "$f.hash"; return 0; }
  lintbasecopy "$cache" "$f" "$key" && return 0
  (
    local prior='' old=''
    lintbaselist "$wt" "$base" "$key" "$l" || exit 1
    if [ -n "$prior" ]; then
      # A hardlink publishes the complete list or loses to an existing publisher.
      if ! ln "$prior" "$cache" && [ ! -f "$cache" ]; then
        tmp=$(mktemp "$dir/.copy.XXXXXXXX") || exit 1
        trap 'rm -f "$tmp"' EXIT
        cp "$prior" "$tmp" && mv -f "$tmp" "$cache" || exit 1
      fi
    else
      tmp=$(mktemp -d "$dir/.build.XXXXXXXX") || exit 1
      trap 'rm -rf "$tmp"' EXIT
      printf '%s\n' "$cxs" > "$tmp/entries" || exit 1
      if [ -n "$old" ]; then
        lintfoundread "$wt" base "$dir/$old-$lhash" > "$tmp/old" || { cat "$tmp/old" >&2; exit 1; }
        git -C "$wt" diff --name-only --no-renames -z "$old" "$base" -- > "$tmp/changed" || exit 1
      fi
      lintslotpool "$tmp/slot" || { cat "$tmp/slot" >&2; exit 1; }
      # Wait for either resource without holding the other. Recheck publication after each wait.
      while :; do
        lintbasecopy "$cache" "$f" "$key" && exit 0
        if [ -z "$SLOT_HOME" ]; then
          [ -n "${SLOT_CLAIM:-}" ] || slot_claim || exit 1
          slot_try || slot_wait || continue
          slot_unclaim
        fi
        exec 9>>"$lock" || exit 1
        flock -n 9 && p_fdis 9 "$lock" && break
        [ -n "$SLOT_HOME" ] || slot_free
        flock 9 || exit 1
        exec 9>&-
      done
      trap 'rm -f "$lock"; rm -rf "$tmp"' EXIT
      lintbasecopy "$cache" "$f" "$key" && exit 0
      lintbasebuild "$wt" "$base" "$key" "$tmp" "$old" || exit 1
      mv -f "$tmp/list" "$cache" || exit 1
    fi
    lintbasecopy "$cache" "$f" "$key" || exit 1
    lintbaseprune "$wt" "$dir" "$key" "$lhash"
  ) || rm -f "$f" "$f.hash"
  return 0
}

# `conveyor.sh lint`: the pack's lint commands on <worktree>'s tree, the change being from <base>, with no base run:
# each command's result, then its findings on lines the change added or changed (every line of a file <base> lacks,
# complexity findings in such a new file included), and every finding of a `ratchet: false` command, which fail the
# check (exit 1); a complexity finding on any other line, changed or not, of a file <base> has (an edit of a function's
# body can put a finding on its untouched header) is compared with main's complexity findings at <base>
# (<worktree>.briefs/lint.base, lintbaseprep) using lintkind() and lintmatch() (LINTJQ, lib/lint.sh):
# when lint.base is present and valid, lint.base.hash matches <base>-<lint field hash> (and the pack's lint field did
# not change during this run), and neither the command's triggers nor lint.policy (or the pack's lint field) changed,
# a finding main lacks fails too. A finding main has, and every such finding when lint.base or lint.base.hash is
# missing, cannot be read, or is for another base commit or lint field, or a trigger or policy file changed, does not
# fail: on a changed line it stays under "the gate decides these", on an untouched line it is counted. Findings of
# other codes on untouched lines are counted, not judged here. A finding that the card's lint gate reported
# (<worktree>.briefs/lint.found, lintfoundread) fails too: the same command, file and code, and the same text, every number counting as equal in a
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
                   grown: ($c.ratchet != false and .kind == "line" and $usebase and (.code | IN($c.complexity[])) and (.old | not))}
          | . + {rule: ($c.ratchet == false or .kind == "card" or (.kind == "range" and (.old | not)) or .grown)})
        | reduce .[] as $f ({used: {}, out: []}; . as $s
          | (if $f.rule then null else ($f.at // ($f.line | baseat($h[$f.file].hunks | arrays // []))) as $a
            | first(range(0; $mine | length) as $i | $mine[$i] | select(($s.used["\($i)"] | not)
              and .file == $f.file and .code == $f.code and nt($c.complexity) == ($f | nt($c.complexity))
              and ($f.made or (if .at == null then any($old[]; .file == $f.file and .code == $f.code and .at == $a
                and nt($c.complexity) == ($f | nt($c.complexity))) | not else .at == $a end))) | $i) // null end) as $k
          | if $k == null then .out += [$f + {left: false}] else .used["\($k)"] = true | .out += [$f + {left: true}] end) | .out)
      | . + {
      fail: [.findings[] | select(.rule and (.grown | not))],
      grown: [.findings[] | select(.grown)],
      left: [.findings[] | select(.left)],
      gate: (if $c.ratchet == false then [] else [.findings[] | select(.made and (.rule | not) and (.left | not) and (.code | IN($c.complexity[])))] end),
      other: (if $c.ratchet == false then 0 else [.findings[] | select((.made | not) and (.rule | not) and (.left | not))] | length end)}) as $cs
    | ($cs[] | "lint command \(.n) (\(.run)): \(if .result == "findings" then "findings: \(.findings | length)"
        elif .result == "skipped" then "skipped: missing \(.why)" elif .result == "error" then "execution error: \(.why)" else .result end)"),
      ([$cs[].fail[]] | select(length > 0) | "Findings that fail the check (on lines this change made, and every finding of a ratchet: false command):", (.[] | loc)),
      ([$cs[].grown[]] | select(length > 0) | "Findings that fail the check (a new size finding on a line this change did not touch, such as the header of a function whose body it changed):", (.[] | loc)),
      ([$cs[].left[]] | select(length > 0) | "Findings that fail the check (the card'"'"'s lint gate reported them on this change, and fails them again):", (.[] | loc)),
      ([$cs[].gate[]] | select(length > 0) | "The gate decides these (a size finding on a line this change made):", (.[] | loc)),
      ([$cs[].other] | add | select(. > 0) | "\(.) finding(s) on lines this change did not touch: counted, not judged here."),
      "exit \(if [$cs[].fail[], $cs[].grown[], $cs[].left[]] != [] then 1 elif any($cs[]; .result == "error") then 2 else 0 end)"' <<<"$out") \
    || { rm -rf "$t"; echo "conveyor lint: the results could not be read" >&2; return 2; }
  rm -rf "$t"
  printf '%s\n' "${o%$'\n'exit *}"; rc=${o##*$'\n'exit }
  return "$rc"
}
