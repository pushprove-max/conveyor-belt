# SPDX-License-Identifier: Apache-2.0
# The lines a review's findings cite (excerpts()) and whether the line each finding quotes is the staged one
# (proofline()), each built once and kept in <worktree>.excerpts/. Sourced by lib/review.sh (judgemarks(),
# judgefindings()) and lib/donewhen.sh, which card.sh (cardreview()) and replay.sh read them through.

# The lines each finding of a review cites, kept on the review's line (excerpts) so that the Board shows the lines the
# review read after the card's worktree is gone (history excerpts); a finding the judge declined (a DECLINED: line),
# found outside the change (an OUTSIDE: line) or wrote to the self-heals list (a SELFHEALS: line) keeps its lines too, as the Board lists it. A finding cites its first EXCERPTCITES distinct file:line or file:a-b,
# a `LIMIT CONFLICT:` one those after the listed line it quotes (LIMITCUT, lib/limitcut.sh), read as judgemarks() reads it (a path under the worktree read as one in it); the judge's reason on a judged line (` (judge: ...)`) cites none, and a citation an earlier one gave is kept once. Each finding's first citation is read before any finding's second, and its second before any third, so a finding's later citations never take the EXCERPTS budget from another finding's first. The lines are read from git's trees only, never from the disk: the staged tree the review read (side "new") when it has the file and any line to show (a cited one or, with the fourth argument, one near it); the tree
# of the worktree's HEAD (side "old"); and, for a review that follows a fix round, the tree before that fix (side
# "fix", the second argument). An older tree's lines are kept when no tree before it kept the cited first line, or
# when the cited lines, read as that tree's, take in lines the staged tree no longer has (git diff -U0 of that tree and
# the staged one): a citation of a line the change, or the fix, deleted keeps that line, beside the staged one when
# the staged file has a line at that number. A path that is not one in the repository (it starts with /, or has a . or
# .. part) gives nothing, as does a line that no tree has with no line near it (the fourth argument) that a tree has. Bounded: EXCERPTS excerpts, EXCERPTLINES cited lines each (with
# the fourth argument, that many lines more before and after them, from the first line that exists), each
# line cut to 300 characters. Prints a JSON array, [{at (the file and line as cited), side, from (the first line),
# lines}]; which review kept it is its line's (exdetail(), lib/donewhen.sh).
# Each side's lines are built once: kept in <worktree>.excerpts/w<width>/<staged tree>/<HEAD tree>/<fix tree> (- for
# none), the new side's in the first tree's folder, the old side's in the second's and the fix side's in the third's
# (what a side keeps depends on the sides before it), one file a cited file and lines, named <file, its / as
# @>:<first>-<last>; judgefindings() and cardreview() (lib/card.sh) read them there. Trees never change, so a file
# there is never stale; the folder lies beside the worktree, as <worktree>.review does. With no folder that can be
# made, each side is built as before.
EXCERPTS=20 EXCERPTLINES=20 EXCERPTCITES=3
excache() { # <file> <lines or empty for no side>
  # Written whole or not at all: a file cut short would be read as this side's lines.
  { printf '%s' "$2" > "$1.new" && mv -f "$1.new" "$1"; } 2>/dev/null || rm -f "$1.new"
}
excerpts() { # <worktree> [<the tree before the fix round the review follows> [<the findings file, <worktree>.review when not given> [<lines kept before and after the cited ones, 0 when not given>]]]]
  local exact='' slice entry
  local new old fix=${2:-} p a b at side t got del kept ra rb c=${4:-0} out='[]' k=0 kd cf f
  new=$(git -C "$1" write-tree 2>/dev/null) || { echo '[]'; return 0; }
  old=$(git -C "$1" rev-parse -q --verify 'HEAD^{tree}' 2>/dev/null)
  kd=$1.excerpts/w$c/$new; mkdir -p "$kd/${old:--}/${fix:--}" 2>/dev/null || kd='' # k: the excerpts in out
  if [ -n "$kd" ] && [ "$c" -gt 0 ]; then
    exact=$1.excerpts/w0/$new
    mkdir -p "$exact/${old:--}/${fix:--}" 2>/dev/null || exact=''
  fi
  while IFS=$'\t' read -r p a b; do
    [ "$k" -lt "$EXCERPTS" ] || break
    [[ $p =~ ^([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+$ ]] && [[ /$p/ != */../* && /$p/ != */./* ]] || continue
    at=$p:$a; [ -z "$b" ] || at+=-$b
    a=$((10#$a)); [ -n "$b" ] && b=$((10#$b)) && [ "$b" -ge "$a" ] || b=$a # 10#: a line cited as 08 is not octal
    [ "$a" -ge 1 ] || continue
    [ $((b - a)) -lt "$EXCERPTLINES" ] || b=$((a + EXCERPTLINES - 1))
    ra=$((a > c ? a - c : 1)); rb=$((b + c)); kept=0; cf=$kd
    for side in new old fix; do
      [ "$k" -lt "$EXCERPTS" ] || break
      case $side in new) t=$new ;; old) t=$old; cf+=/${old:--} ;; fix) t=$fix; cf+=/${fix:--} ;; esac
      f=$cf/${p//\//@}:$a-$b
      if [ -n "$kd" ] && [ -e "$f" ]; then got=$(<"$f") # '' when this side gave no lines
      else
        got=''
        # A missing path is cacheable. A failed read also leaves later sides' kept decision unknown.
        entry=''
        [ -z "$t" ] || entry=$(git -C "$1" ls-tree "$t" -- "$p") || break
        if [[ $entry == *" blob "* ]]; then
          del=1
          if [ "$side" != new ] && [ "$kept" = 1 ]; then
            # del: the cited lines, read as this tree's, take in a line the staged tree no longer has (a hunk's old side,
            # -<start>[,<count>]).
            del=$(git -C "$1" diff --no-ext-diff --no-color --no-renames -U0 "$t" "$new" -- "$p" | awk -v a="$a" -v b="$b" '
              /^@@ -/ { split(substr($2, 2), r, ","); n = (2 in r) ? r[2] + 0 : 1; if (n > 0 && r[1] <= b && r[1] + n - 1 >= a) d = 1 }
              END { print d + 0 }') || break
          fi
          # awk reads to the end: one that stopped early would end git with SIGPIPE, which pipefail reads as a failure.
          [ "$del" != 1 ] || got=$(git -C "$1" cat-file blob "$t:$p" | awk -v a="$ra" -v b="$rb" 'NR >= a && NR <= b' | jq -Rnc '[inputs | .[0:300]]') || break
        fi
        [ -z "$kd" ] || excache "$f" "$got"
        # Both widths keep a side only if it reaches a. Thus the same deletion check applies to the next side.
        if [ -n "$exact" ] && [ ! -e "$exact${f#"$kd"}" ]; then
          slice=''
          if [ -z "$got" ] || slice=$(jq -c ".[ $((a - ra)) : $((b - ra + 1)) ]" <<<"$got"); then
            excache "$exact${f#"$kd"}" "$slice"
          fi
        fi
      fi
      [ -n "$got" ] && [ "$got" != '[]' ] || continue
      # kept only when the lines take in the cited first line: lines near it alone leave an older tree's line to read.
      [ "$(jq length <<<"$got")" -le $((a - ra)) ] || kept=1
      out=$(jq -c --arg at "$at" --arg s "$side" --argjson a "$ra" --argjson l "$got" '. + [{at: $at, side: $s, from: $a, lines: $l}]' <<<"$out"); k=$((k + 1))
    done
  done < <(excite "$1" "${3:-$1.review}")
  printf '%s\n' "$out"
}
# The file:line citations of <findings file> (default <worktree>.review), up to EXCERPTCITES per finding, deduplicated
# in citation-index order: `<path>\t<first>\t<last>` (last empty for a single line). Shared by excerpts(), rulingtrees()
# and judgefindings().
excite() { # <worktree> [<findings file>]
  sed -E 's/^(DECLINED|OUTSIDE|SELFHEALS):[[:space:]]*//; s/ \(judge: .*\)$//' "${2:-$1.review}" 2>/dev/null | grep -Ev "$NOTFINDING" | jq -Rr --arg wt "$1/" --arg real "$(cd "$1" && pwd -P)/" --argjson n "$EXCERPTCITES" \
    "$LIMITCUT$WTLESS"'wtless($wt; $real) | limitcut | [scan("([A-Za-z0-9_./-]+):([0-9]{1,9})(?:[-–]([0-9]{1,9}))?")
      | [(.[0] | ltrimstr("./")), .[1], (.[2] // "")]] | reduce .[] as $c ([]; if any(.[]; . == $c) then . else . + [$c] end)
      | to_entries | .[0:$n][] | [.key] + .value | @tsv' | sort -s -t $'\t' -k1,1n | awk -F '\t' '!seen[$2 FS $3 FS $4]++' | cut -f 2-
}
# The staged lines each hunk of a diff (on stdin, as git diff -U0 prints it) adds: <file>\t<first>\t<last> a hunk. A
# file's name is read from its `+++ b/` line before its first hunk; a deleted file gives none. A hunk that adds no line
# gives <lines> lines from the one before what it deletes (judgemarks(), lib/review.sh: those near a deletion count as
# changed), and none when <lines> is 0 (judgefindings()).
diffhunks() { # <lines a hunk that adds none gives>
  awk -v z="$1" '/^diff --git / { h = 1; f = "" } h && /^\+\+\+ b\// { f = substr($0, 7); sub(/\t$/, "", f) }
    /^@@ / { h = 0; split($3, a, ","); n = a[2] == "" ? 1 : a[2] == 0 ? z : a[2] + 0; if (f != "" && n > 0) { s = substr(a[1], 2) + 0; print f "\t" s "\t" s + n - 1 } }'
}
# jq's hunks: diffhunks()'s rows (a string) as [{file, from, to}], for judgemarks() and exshown().
HUNKSJQ='def hunks: split("\n") | map(select(. != "") | split("\t") | {file: .[0], from: (.[1] | tonumber), to: (.[2] | tonumber)});'
# The excerpts (a JSON array, excerpts(), on stdin) less each staged one (side "new") whose lines one range of <ranges>
# (diffhunks() 0) holds whole: the judge's message shows each of those lines as one the diff adds already
# (judgefindings(), lib/review.sh). Every other side, and a staged one with a line the change does not add (a context
# line, or one outside each hunk), is kept.
exshown() { # <ranges>
  jq -c --arg h "$1" "$HUNKSJQ"'($h | hunks) as $h
    | map(select(. as $e | ($e.at | sub(":[0-9]+(-[0-9]+)?$"; "")) as $p
      | $e.side != "new" or (any($h[]; .file == $p and .from <= $e.from and $e.from + ($e.lines | length) - 1 <= .to) | not)))'
}
# Whether the code line a finding quotes is the line the staged tree has. A finding ends its proof with
# "At <file:line>: `<the text of that line>`" (REVIEWT). For each finding of <worktree>.review, in the order
# judgemarks() lists them, it prints one word: match (the last such part quotes the text that the staged file has at
# that line, each run of white space made one space and the ends trimmed), differs (other text, a file the staged tree
# lacks or a line past its end) or none (no such part). It drops no finding: the judge reads the word. A finding the
# judge declined, ruled outside or sent to a list, and a MINOR one, counts too (its prefix and the judge's reason are left out).
# A quoted path that starts with the worktree's path is read inside it. A replay (lib/replay.sh) checks the findings in
# a worktree of its own, so it names the card's own worktree as <was>, whose path the findings quote: that prefix is
# taken away too, with the real path of its folder (the worktree itself is gone).
# The staged line each finding quotes is read once a staged tree: kept in <worktree>.excerpts/proof/<staged tree>, one
# file a quoted file and line, named <file, its / as @>:<line> (as excerpts() keeps its lines, above), which
# judgemarks() and cardreview() (lib/card.sh) read there; with no folder that can be made, each line is read as before.
proofline() { # <worktree> [<was>]
  local p n want got real was=${2:-} wreal='' kd k
  real=$(cd "$1" && pwd -P) || return 1
  [ -z "$was" ] || wreal=$(cd "${was%/*}" 2>/dev/null && pwd -P)/${was##*/} || wreal=''
  kd=$(git -C "$1" write-tree 2>/dev/null) && kd=$1.excerpts/proof/$kd && mkdir -p "$kd" 2>/dev/null || kd=''
  sed -E 's/^[[:space:]]*((DECLINED|MINOR|OUTSIDE|SELFHEALS):[[:space:]]*)+//; s/ \(judge: .*\)$//' "$1.review" | grep -Ev "$NOTFINDING" \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk 'NF && !seen[$0]++' \
    | jq -Rr --arg wt "$1/" --arg real "$real/" --arg was "${was:+$was/}" --arg wreal "${wreal:+$wreal/}" "$WTLESS"'
      (capture("^.*At (?<p>[A-Za-z0-9_./-]+):(?<n>[0-9]+): `(?<w>.+)`") // null)
      | if . == null then "" else "\(.p | wtless($wt; $real) | if $was != "" then wtless($was; if $wreal != "" then $wreal else $was end) else . end | ltrimstr("./"))\u001f\(.n)\u001f\(.w)" end' \
    | while IFS=$'\x1f' read -r p n want; do
    [ -n "$n" ] || { echo none; continue; }
    n=$((10#$n)); want=$(proofnorm "$want")
    k=$kd/${p//\//@}:$n
    if [ -n "$kd" ] && [ -e "$k" ]; then got=$(<"$k")
    else
      got=$(git -C "$1" cat-file blob ":$p" 2>/dev/null | awk -v n="$n" 'NR == n') || got=''
      got=$(proofnorm "$got")
      # Written whole or not at all: a file cut short would be read as the staged line.
      [ -z "$kd" ] || { printf '%s' "$got" > "$k.new" && mv -f "$k.new" "$k"; } 2>/dev/null || rm -f "$k.new"
    fi
    if [ -n "$got" ] && [ "$got" = "$want" ]; then echo match; else echo differs; fi
  done
}
# shellcheck disable=SC2086 # the unquoted $1 is split on white space on purpose, with globbing off
proofnorm() { local IFS=$' \t\r\n'; set -f; set -- $1; printf '%s' "$*"; } # <text>: its white-space runs made one space, its ends trimmed
