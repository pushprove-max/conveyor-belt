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
CITESJQ='def citations:
  [ .[] | sub("^(DECLINED|OUTSIDE|SELFHEALS):[[:space:]]*"; "") | sub(" \\(judge: .*\\)$"; "")
    | select(test($nf) | not) | wtless($wt; $real) | limitcut
    | [scan("([A-Za-z0-9_./-]+):([0-9]{1,9})(?:[-–]([0-9]{1,9}))?")
      | [(.[0] | ltrimstr("./")), .[1], (.[2] // "")]]
    | reduce .[] as $c ([]; if any(.[]; . == $c) then . else . + [$c] end)
    | .[:$n] | to_entries[] ] | sort_by(.key) | map(.value) | distinct;'
TRIMJQ='def distinct: reduce .[] as $x ({}; if .seen[$x | tojson] then . else .seen[$x | tojson] = true | .out += [$x] end) | .out // [];
  def trimmed: map(gsub("^[[:space:]]+|[[:space:]]+$"; "") | select(length > 0)) | distinct;'
# The file:line citations of <findings file> (default <worktree>.review), up to EXCERPTCITES per finding, deduplicated
# in citation-index order: `<path>\t<first>\t<last>` (last empty for a single line). Shared by excerpts(), rulingtrees()
# and judgefindings().
excite() { # <worktree> [<findings file>]
  jq -Rncr --arg wt "$1/" --arg real "$(cd "$1" && pwd -P)/" --argjson n "$EXCERPTCITES" --arg nf "$NOTFINDING" \
    "$LIMITCUT$WTLESS$TRIMJQ$CITESJQ"'[inputs] | citations[] | @tsv' "${2:-$1.review}"
}
excerpts() { # <worktree> [<the tree before the fix round the review follows> [<the findings file, <worktree>.review when not given> [<lines kept before and after the cited ones, 0 when not given>]]]]
  excite "$1" "${3:-$1.review}" | reviewread "$1" "${2:-}" "${4:-0}" excerpts
}
reviewread() { # <worktree> <fix tree> <context> <excerpts|proof|record>
  PYTHONPATH="${BASH_SOURCE[0]%/*}/.." python3 -S "${BASH_SOURCE[0]%/*}/../pylib/reviewread.py" "$@" "$EXCERPTS" "$EXCERPTLINES"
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
PROOFJQ='def proofs:
  map(sub("^[[:space:]]*((DECLINED|MINOR|OUTSIDE|SELFHEALS):[[:space:]]*)+"; "") | sub(" \\(judge: .*\\)$"; "")
    | select(test($nf) | not)) | trimmed | map(
      (capture("^.*At (?<p>[A-Za-z0-9_./-]+):(?<n>[0-9]+): `(?<w>.+)`") // null)
      | if . == null then null else [.p | wtless($wt; $real) | if $was != "" then wtless($was; if $wreal != "" then $wreal else $was end) else . end | ltrimstr("./")] + [.n, .w] end);'
proofline() { # <worktree> [<was>]
  local real was=${2:-} wreal=''
  real=$(cd "$1" && pwd -P) || return 1
  [ -z "$was" ] || wreal=$(cd "${was%/*}" 2>/dev/null && pwd -P)/${was##*/} || wreal=''
  jq -Rnc --arg nf "$NOTFINDING" --arg wt "$1/" --arg real "$real/" --arg was "${was:+$was/}" --arg wreal "${wreal:+$wreal/}" \
    "$WTLESS$TRIMJQ$PROOFJQ"'[inputs] | proofs' "$1.review" | reviewread "$1" '' 0 proof
}
