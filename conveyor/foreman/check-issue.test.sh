#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# `conveyor.sh foreman check-issue <body-file> [--kind fix|feat]` (check-issue.sh): the Foreman checks an issue body
# file before it files it with `--body-file`. Bugs caught: a body that lacks a `## Cause` (fix), `## Design` (with
# `## What to build`), `Benefit:`/`Guards:` line or `## Done when` section passes, or the message does not name the
# part; a heading or line in a fenced code block counts; a file over 262,144 bytes, a missing or unreadable file or a
# symlink out of $TMPDIR and the repository is read. The script is the unit, so each case runs it on a body file.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
B=$(cd "$B" && pwd -P) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_LANE CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a repository M, a temp folder (TMPDIR) and a folder outside both, each its own.
case_() {
  T=$B/$1 M=$B/$1/repo CASE=$1
  mkdir -p "$M" "$T/tmp" "$T/out" || fail "the fixture was not made"
  export CONVEYOR_MAIN=$M TMPDIR=$T/tmp
}
# A body that passes every check, with --kind fix too.
GOOD='## What happens now
The list is stale.
## Cause
The cache is never cleared.
## What to build
A clear on save.
## Design
The cache file is cleared.
Benefit: the stale list in the live case.
## Done when
- A test shows the list is fresh.'
# body <name> <text>: the text in the temp folder's file <name>; prints its path.
body() { printf '%s\n' "$2" > "$TMPDIR/$1" && printf '%s\n' "$TMPDIR/$1"; }
# run <args>...: check-issue.sh's exit code in RC and its stderr in OUT.
run() { OUT=$(bash "$SRC/check-issue.sh" "$@" 2>&1); RC=$?; }
# passes <args>...: exit 0 and no output.
passes() { run "$@"; [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "a good body was refused; args: $*; body: $(cat "$1" 2>/dev/null); exit $RC; output: $OUT"; }
# refused <code> <text> <args>...: that exit code, and the output names the text.
refused() {
  local c=$1 t=$2; shift 2; run "$@"
  [ "$RC" = "$c" ] && [[ $OUT == *"$t"* ]] \
    || fail "not refused with exit $c naming '$t'; args: $*; body: $(head -c 400 "${1:-}" 2>/dev/null); exit $RC; output: $OUT"
}

# Each check passes a body that has its part and refuses one that lacks it, naming the part.
t_sections() {
  case_ sections
  passes "$(body good.md "$GOOD")" --kind fix
  passes "$(body good.md "$GOOD")" --kind feat
  passes "$(body good.md "$GOOD")"
  # Bug caught: a fix issue with no Cause section passed. A feature issue needs none.
  local nc=${GOOD/$'## Cause\nThe cache is never cleared.\n'/}
  refused 1 '"## Cause" section' "$(body nocause.md "$nc")" --kind fix
  passes "$(body feat.md "${nc/$'## What happens now\nThe list is stale.\n'/}")" --kind feat
  passes "$(body feat.md "${nc/$'## What happens now\nThe list is stale.\n'/}")"
  # Bug caught: with no --kind, or --kind feat, a body with `## What happens now` (a fix issue to the filing hook,
  # issue_no_cause) and no Cause section passed.
  refused 1 '"## Cause" section' "$(body nocause.md "$nc")"
  refused 1 '"## Cause" section' "$(body nocause.md "$nc")" --kind feat
  # Bug caught: a What to build section with no Design section passed; with neither, no Design is needed.
  refused 1 '"## Design" section' "$(body nodesign.md "${GOOD/$'## Design\n'/}")"
  passes "$(body nobuild.md "${GOOD/$'## What to build\nA clear on save.\n## Design\n'/}")"
  # Bug caught: a body with no Benefit: or Guards: line passed; a Guards: line is enough.
  refused 1 'needs a line "Benefit: ' "$(body nobenefit.md "${GOOD/Benefit: /Gain: }")"
  passes "$(body guards.md "${GOOD/Benefit: /Guards: }")"
  refused 1 'needs a line "Benefit: ' "$(body emptybenefit.md "${GOOD/Benefit: the stale list in the live case./Benefit:   }")"
  # Bug caught: a body with no Done when section, or one with no bullet, passed.
  refused 1 '"## Done when" section' "$(body nodone.md "${GOOD%%## Done when*}")"
  refused 1 '"## Done when" section' "$(body nobullet.md "${GOOD/- A test/A test}")"
  # Two Done when headings: the message gives their lines.
  refused 1 'more than one "Done when" heading, at lines 10, 12' "$(body twice.md "$GOOD"$'\n## Done when\n- Again.')"
  # Each missing part is named, not only the first.
  run "$(body empty.md '')" --kind fix
  [ "$RC" = 1 ] && [[ $OUT == *'"## Cause" section'* && $OUT == *'needs a line "Benefit: '* && $OUT == *'"## Done when" section'* ]] \
    || fail "an empty body did not name each missing part; exit $RC; output: $OUT"
  # A CRLF body is read as LF. Bug caught: the CR after a heading hid it.
  passes "$(body crlf.md "${GOOD//$'\n'/$'\r\n'}")" --kind fix
  # The last line ends in CRLF too. Bug caught: the file's read took that LF and left its CR, which the fence reader
  # refused.
  passes "$(body crlf-end.md "${GOOD//$'\n'/$'\r\n'}"$'\r')" --kind fix
}

# A heading or line in a fenced code block does not count, by the filing hook's fence reader.
t_fenced() {
  case_ fenced
  # Bug caught: the Cause heading of a quoted example passed.
  refused 1 '"## Cause" section' "$(body cause.md "${GOOD/'## Cause'/$'```\n## Cause\n```'}")" --kind fix
  # Bug caught: a fenced Design heading passed.
  refused 1 '"## Design" section' "$(body design.md "${GOOD/'## Design'/$'~~~\n## Design\n~~~'}")"
  # Bug caught: a Benefit line in a fenced list item block passed.
  refused 1 'needs a line "Benefit: ' "$(body benefit.md "${GOOD/'Benefit: '/$'- ```\n  Benefit: '}")"
  # Bug caught: a Done when section quoted in a fence passed.
  refused 1 '"## Done when" section' "$(body done.md "${GOOD/'## Done when'/$'````\n## Done when'}"$'\n````')"
  # A fenced What to build heading needs no Design section.
  passes "$(body build.md "${GOOD/$'## What to build\nA clear on save.\n## Design'/$'```\n## What to build\n```'}")"
  # Bug caught: indented code that starts a new list item kept the paragraph of the item before open, so `=======`
  # read as its underline and `2. ~~~` opened a fence that hid the Cause heading GitHub shows.
  passes "$(body code-item.md "${GOOD/'## Cause'/$'\n- First item\n-     Example\n=======\n2. ~~~\n   ## Cause'}")" --kind fix
  # Bug caught: a ten-digit `1234567890.` was read as a list marker (CommonMark allows nine digits), so it ended the
  # paragraph, `continued` ended the list, and the fence that hides the Cause heading on GitHub was not read.
  refused 1 '"## Cause" section' "$(body ten-digit.md "${GOOD/'## Cause'/$'\n- First item\n  1234567890.     Example\ncontinued\n    ~~~\n  ## Cause\n    ~~~'}")" --kind fix
}

# A file over 262,144 bytes is refused with a size error; one at the limit is read.
t_size() {
  case_ size
  local f=$TMPDIR/big.md pad
  printf '%s\n' "$GOOD" > "$f" && pad=$((262144 - $(wc -c <"$f")))
  head -c "$pad" /dev/zero | tr '\0' 'x' >> "$f"
  [ "$(wc -c <"$f")" -eq 262144 ] || fail "the fixture is not 262144 bytes"
  # Bug caught: issueform's awk left at the first bullet, so under pipefail unfenced's SIGPIPE on this long body made
  # the Done when check fail at random (about 3 runs in 4). Four runs side by side make a miss likely.
  # Each run is waited for by its pid: `wait -n` before bash 5.3 can miss one that ended first (lib/fileeach.sh).
  local _ p pids=(); for _ in 1 2 3 4; do (passes "$f") & pids+=("$!"); done
  for p in "${pids[@]}"; do wait "$p" || fail "a body at the limit was refused"; done
  printf x >> "$f"
  # Bug caught: a body of any size was read.
  refused 2 'the file is 262145 bytes, over the limit of 262144 bytes' "$f"
}

# A path that names no readable regular file is refused, and so is a wrong argument.
t_file() {
  case_ file
  refused 2 'no such file' "$TMPDIR/none.md"
  mkdir "$TMPDIR/dir.md" && refused 2 'not a regular file' "$TMPDIR/dir.md"
  local f; f=$(body locked.md "$GOOD")
  chmod 000 "$f"
  if [ -r "$f" ]; then echo "skip: the file is readable with no mode (root)"; else refused 2 'the file cannot be read' "$f"; fi
  chmod 600 "$f"
  refused 2 'the body file is not named' ''
  refused 2 'usage: '
  refused 2 'the kind is fix or feat, not "bug"' "$f" --kind bug
  refused 2 'usage: ' "$f" --kind
  refused 2 'usage: ' "$f" --other fix
  # A file in the repository is read too, by a relative path from it.
  printf '%s\n' "$GOOD" > "$M/body.md"
  (cd "$M" && run body.md && [ "$RC" = 0 ]) || fail "a body file in the repository was refused"
  # Bug caught: `conveyor.sh foreman check-issue body.md` from a subfolder read body.md of the main checkout, as
  # conveyor.sh is in MAIN by the dispatch (lib/records.sh). The dispatch file is run as conveyor.sh sources it, from
  # MAIN with CALLED the subfolder; the subfolder's body lacks its Done when section and MAIN's passes.
  # Mode 755 as the umask may give 775, a folder its group can write to, which body_read refuses.
  mkdir -m 755 "$M/sub" && printf '%s\n' "${GOOD%%## Done when*}" > "$M/sub/body.md"
  OUT=$(cd "$M" && bash -c 'HERE=$1 MAIN=$2 CALLED=$3; set -- foreman check-issue body.md; . "$HERE/commands/foreman.sh"' _ "$SRC/.." "$M" "$M/sub" 2>&1)
  RC=$?
  [ "$RC" = 1 ] && [[ $OUT == *'"## Done when" section'* ]] \
    || fail "foreman check-issue body.md run from $M/sub did not read $M/sub/body.md; exit $RC; output: $OUT"
}

# The resolved path must be in $TMPDIR or the repository: a symlink out of them is refused.
t_symlink() {
  case_ symlink
  printf '%s\n' "$GOOD" > "$T/out/body.md"
  # Bug caught: a link in the temp folder to a file outside was read.
  ln -s "$T/out/body.md" "$TMPDIR/link.md"
  refused 2 'outside the temp folder' "$TMPDIR/link.md"
  # A link in the repository to a folder outside, and a `..` path out of the temp folder.
  ln -s "$T/out" "$M/outdir"
  refused 2 'outside the temp folder' "$M/outdir/body.md"
  refused 2 'outside the temp folder' "$TMPDIR/../out/body.md"
  # A plain file outside both is refused too.
  refused 2 'outside the temp folder' "$T/out/body.md"
  # A link that stays inside: the temp folder's link to a repository file is read.
  printf '%s\n' "$GOOD" > "$M/in.md" && ln -s "$M/in.md" "$TMPDIR/in.md"
  passes "$TMPDIR/in.md"
  # Bug caught: a path that only starts with the repository's name (repo2/) passed as in it.
  mkdir -p "$M"2 && printf '%s\n' "$GOOD" > "$M"2/body.md
  refused 2 'outside the temp folder' "$M"2/body.md
  # Bug caught: the resolved path lost its trailing newline, so "nl.md<newline>", a file in the temp folder with no
  # Done when section, was checked as "nl.md", a link to a good body outside, and passed.
  printf '%s\n' "${GOOD%%## Done when*}" > "$TMPDIR/nl.md"$'\n' && ln -s "$T/out/body.md" "$TMPDIR/nl.md"
  refused 1 '"## Done when" section' "$TMPDIR/nl.md"$'\n'
}

cases=(sections fenced size file symlink)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [check-issue]"
