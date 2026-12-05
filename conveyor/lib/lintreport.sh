# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh lint`'s report (lintreport) and the findings of the card's lint gate that it fails (lintfound,
# lintfoundread). Sourced, never run: by lib/lint.sh, whose functions these call (lintcheck, lintindex, linthunkmap).

# The findings lintgate's last run reported on <worktree>'s change, for `conveyor.sh lint` in its sessions
# (lintfoundread, lintreport): without them, that run, with no base run, lets a session end (lintstop.sh) with a
# finding the gate fails again, such as a complexity finding on a line the change made or a finding on a line it did
# not touch (issue 2813). Given lintrun's <output file>, it writes each reported finding to
# <worktree>.briefs/lint.found, one line {n, file, code, text}; with none, it removes that file.
lintfound() { # <worktree> [<lintrun's output file>]
  local f=$1.briefs/lint.found
  rm -f "$f" || return 1
  [ -n "${2:-}" ] || return 0
  mkdir -p "${f%/*}" && jq -c '. as $c | .reported[]? | {n: $c.n, file, code, text}' "$2" > "$f"
}
# The findings in <worktree>.briefs/lint.found (lintfound), as one JSON array, [] with no file. The session can write
# the file, so each line must be the one object lintfound writes: exactly n (a whole number from 1), file (a path),
# code and text (strings). Any other line fails the read, its number and text on stdout.
lintfoundread() { # <worktree>
  local f=$1.briefs/lint.found
  [ -e "$f" ] || { echo '[]'; return 0; }
  jq -Rnr --arg f "$f" '[inputs] as $l
    | def ok: type == "object" and (keys == ["code", "file", "n", "text"]) and (.n | type == "number" and . >= 1 and . == floor)
        and (.file | type == "string" and . != "") and (.code | type == "string") and (.text | type == "string");
    (first(range(0; $l | length) as $k | select(($l[$k] | try fromjson catch null) | ok | not) | $k) // null) as $b
    | if $b == null then $l | map(fromjson) | tojson
      else "conveyor lint: \($f) line \($b + 1) is not a finding the lint gate wrote: \($l[$b][0:200])\n" | halt_error(1) end' "$f" 2>&1
}

# `conveyor.sh lint`: the pack's lint commands on <worktree>'s tree, the change being from <base>, with no base run:
# each command's result, then its findings on lines the change added or changed (every line of a file <base> lacks),
# and every finding of a `ratchet: false` command, which fail the check (exit 1); a finding whose code is in the
# command's `complexity` on such a line, under "the gate decides these"; and a count of the findings on other lines,
# which are not judged here. A finding that the card's lint gate reported (<worktree>.briefs/lint.found, lintfoundread)
# fails too, wherever it is: the same command, file and code, and the same text, every number counting as equal in a
# complexity finding as the gate counts it, one to one. Exit 0 with no finding that fails it; 2 when a command ends in
# an execution error and none does, or the tree or lint.found cannot be read. With LINTSTOP_MARK set (the Stop hook,
# lintstop.sh), a run with no finding at all writes that file for the review gate (lintstopstands).
lintreport() { # <worktree> <base>
  local out t o rc=0 tree l
  out=$(lintcheck "$1" "$2") || return 2
  [ -n "$out" ] || { echo "conveyor lint: the pack $PACK sets no lint commands"; return 0; }
  t=$(mktemp -d) || return 2
  lintfoundread "$1" > "$t/found" || { cat "$t/found" >&2; rm -rf "$t"; return 2; }
  { lintindex "$1" "$t/index" && linthunkmap "$1" "$t/index" "$2" "$out" "$t/st" > "$t/hunks"; } \
    || { rm -rf "$t"; echo "conveyor lint: the change in $1 could not be read" >&2; return 2; }
  o=$(jq -rs --slurpfile h "$t/hunks" --slurpfile g "$t/found" '$h[0] as $h | $g[0] as $g
    | def loc: "  \(.file):\(.line)\(if .column then ":\(.column)" else "" end): \(.text)";
      def made: . as $f | $h[.file].hunks as $x | $x == "all" or ($x | type == "array" and any(.[]; .[2] <= $f.line and $f.line < .[2] + .[3]));
      def nt($cx): if .code | IN($cx[]) then .text | gsub("[0-9]+"; "0") else .text end;
    map(. as $c | [$g[] | select(.n == $c.n)] as $mine
      | .findings |= (map(. + {made: made} | . + {rule: ($c.ratchet == false or (.made and (.code | IN($c.complexity[]) | not)))})
        | reduce .[] as $f ({used: {}, out: []}; . as $s
          | (if $f.rule then null else first(range(0; $mine | length) as $i | $mine[$i] | select(($s.used["\($i)"] | not)
              and .file == $f.file and .code == $f.code and nt($c.complexity) == ($f | nt($c.complexity))) | $i) // null end) as $k
          | if $k == null then .out += [$f + {left: false}] else .used["\($k)"] = true | .out += [$f + {left: true}] end) | .out)
      | . + {
      fail: [.findings[] | select(.rule)],
      left: [.findings[] | select(.left)],
      gate: (if $c.ratchet == false then [] else [.findings[] | select(.made and (.left | not) and (.code | IN($c.complexity[])))] end),
      other: (if $c.ratchet == false then 0 else [.findings[] | select((.made | not) and (.left | not))] | length end)}) as $cs
    | ($cs[] | "lint command \(.n) (\(.run)): \(if .result == "findings" then "findings: \(.findings | length)"
        elif .result == "skipped" then "skipped: missing \(.why)" elif .result == "error" then "execution error: \(.why)" else .result end)"),
      ([$cs[].fail[]] | select(length > 0) | "Findings that fail the check (on lines this change made, and every finding of a ratchet: false command):", (.[] | loc)),
      ([$cs[].left[]] | select(length > 0) | "Findings that fail the check (the card'"'"'s lint gate reported them on this change, and fails them again):", (.[] | loc)),
      ([$cs[].gate[]] | select(length > 0) | "The gate decides these (a size finding on a line this change made):", (.[] | loc)),
      ([$cs[].other] | add | select(. > 0) | "\(.) finding(s) on lines this change did not touch: counted, not judged here."),
      "exit \(if [$cs[].fail[], $cs[].left[]] != [] then 1 elif any($cs[]; .result == "error") then 2 else 0 end)"' <<<"$out") \
    || { rm -rf "$t"; echo "conveyor lint: the results could not be read" >&2; return 2; }
  rc=${o##*$'\n'exit }
  # The Stop hook's mark (LINTSTOP_MARK, lintstop.sh): only for an exit 0 with each command passed or given no files
  # and no finding at all, so none was left to the gate (a complexity finding, one on a line the change did not touch).
  if [ -n "${LINTSTOP_MARK:-}" ] && [ "$rc" = 0 ] && jq -se 'all(.[]; (.result == "pass" or .result == "no files") and .findings == [])' <<<"$out" > /dev/null 2>&1; then
    tree=$(GIT_INDEX_FILE=$t/index git -C "$1" write-tree 2>/dev/null) && packget lint l \
      && printf '%s\t%s\t%s\n' "$tree" "$2" "$(git hash-object --stdin <<<"$l")" > "$LINTSTOP_MARK" || rm -f "$LINTSTOP_MARK"
  fi
  rm -rf "$t"
  printf '%s\n' "${o%$'\n'exit *}"
  return "$rc"
}
# Whether the Stop hook's clean lint pass (<worktree>.lintstop, lintreport) stands at the review gate (lintgate): its
# one line `<tree>\t<base>\t<lint field hash>` names the staged tree (git write-tree), the commit the worktree is on
# and the hash of <lint field>, and the worktree matches its index with no file git neither tracks nor ignores
# (lintclean, as lintrun needs). The session can write the file: any other content fails, its line named on stdout,
# and a mark that stands spares only the review gate's run, never the landing gate's (lintgate keeps no .linted for it).
lintstopstands() { # <worktree> <lint field>
  local f=$1.lintstop i h='([0-9a-f]{40}|[0-9a-f]{64})'
  local -a m
  [ -e "$f" ] || return 1
  mapfile -t m < "$f" 2>/dev/null || return 1
  [ ${#m[@]} != 0 ] || { echo "conveyor: $f line 1 is empty, so the Stop hook's lint pass does not stand"; return 1; }
  for ((i = 0; i < ${#m[@]}; i++)); do
    [ "$i" = 0 ] && [[ ${m[0]} =~ ^$h$'\t'$h$'\t'$h$ ]] && continue
    echo "conveyor: $f line $((i + 1)) is not the Stop hook's lint mark, so its lint pass does not stand: ${m[i]:0:200}"; return 1
  done
  [[ ${m[0]} =~ ^$h$'\t'$h$'\t'$h$ ]] && [ "${BASH_REMATCH[1]}" = "$(git -C "$1" write-tree 2>/dev/null)" ] \
    && [ "${BASH_REMATCH[2]}" = "$(git -C "$1" rev-parse -q --verify HEAD)" ] && [ "${BASH_REMATCH[3]}" = "$(git hash-object --stdin <<<"$2")" ] && lintclean "$1"
}
