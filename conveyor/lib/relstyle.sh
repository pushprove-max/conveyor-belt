# SPDX-License-Identifier: Apache-2.0
# The style of the release notes, docs/releases.md (Release notes); tools/notes-check.sh checks its mechanical rules.
RELRULES='- No file, script or function names, no paths, no issue or pull request numbers, no commit hashes, no "Closes", no
  internal unit names. Names a person types or sees (a slash command, a setup question, a setting, a button) are
  allowed.'
RELRULES+=$'\n''- No command file either, conveyor.sh included: name a command by what the user types in Claude Code or clicks on
  the Board (for example "Conveyor'"'"'s doctor check"), not by the file that runs it.
- American English spelling: color, behavior, gray, canceled.'

# The pack's release.notesStyle (issue 3170): the path, from the checkout's top, of a text file with the project's own
# layout rules for its release notes. Sourced by commands/release-prep.sh, whose notes draft (relnotes(), relfirst(),
# relfix()) gives the file's text to the model in place of the engine's layout lines, and whose style checks
# (relnotesck()) then let a ### heading pass; and by doctor() (lib/setup.sh: relstyledoctor()).
# The most characters the file may have.
RELSTYLEMAX=4000
# The text of the style file on <commit> (read from the commit released, as the README sections are), on stdout;
# nothing when the pack sets no release.notesStyle, or an empty one. Fails, with why on stdout naming the setting and
# the file, when the commit holds no such file or it has over RELSTYLEMAX characters.
relstyle() { # <commit>
  local p t
  packget release.notesStyle p 2>/dev/null || { echo "the pack's release.notesStyle could not be read"; return 1; }
  [ -n "$p" ] || return 0
  # The x keeps the file's last newlines, which the command substitution would take off, in its count.
  [ "$(git -C "$MAIN" cat-file -t "$1:$p" 2>/dev/null)" = blob ] && t=$(git -C "$MAIN" show "$1:$p" 2>/dev/null && printf x) \
    || { echo "the pack's release.notesStyle names $p, which ${1:0:12} does not hold"; return 1; }
  t=${t%x}
  [ "${#t}" -le "$RELSTYLEMAX" ] \
    || { echo "the pack's release.notesStyle names $p, which has ${#t} characters, over the limit of $RELSTYLEMAX"; return 1; }
  printf '%s' "$t"
}
# The release notes style check (tools/notes-check.sh, given <arguments>) as it applies to <commit>: with --own-layout
# when relstyle() gives text, so the project's own layout may have ### headings. Exits as the check does; 2, with
# relstyle()'s reason on stdout, when the setting cannot be read.
relnotesck() { # <commit> <notes file, or -> [<name>]
  local s; s=$(relstyle "$1") || { echo "$s"; return 2; }; shift
  "$CODE/tools/notes-check.sh" ${s:+--own-layout} "$@"
}
# Doctor's line on release.notesStyle (doctor(), lib/setup.sh), on the commit release-prep and release read (relhead(),
# lib/push.sh: the remote's head of the branch, or that of LANDING with Merge PR release): nothing when the setting is
# unset or empty; a missing: line, and a fail, when relstyle() refuses it.
relstyledoctor() {
  local c s
  packget release.notesStyle s 2>/dev/null && [ -n "$s" ] || return 0
  # The pack's remote and branch, which relhead() reads (names(), lib/prompts.sh): doctor() has not read them.
  names > /dev/null 2>&1 && c=$(cd "$MAIN" && relhead 2>/dev/null) && [ -n "$c" ] \
    || { echo "not checked: the pack's release.notesStyle: the commit a release reads cannot be read from the pack's remote"; return 0; }
  if s=$(relstyle "$c"); then echo "ok: the pack's release.notesStyle, the layout of the release notes"
  else echo "missing: a release.notesStyle that release-prep and release can read: $s; fix: commit that file, of at most $RELSTYLEMAX characters, or correct the path in the pack"; return 1; fi
}
