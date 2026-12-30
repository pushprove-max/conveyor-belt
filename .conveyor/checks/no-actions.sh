#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# The project runs no GitHub Actions (each run cost the owner's Actions minutes, and the account can no longer start
# Actions jobs; a release is `conveyor.sh release` on the build machine). Bug caught: the README, the contributing
# guide or a file under docs/ (its tests aside) still names Actions, a workflow, CI (its badge or its runs) or Scorecard.
# The one sentence allowed is "This (or The) project runs no GitHub Actions", plus narrow phrases that document
# Conveyor's optional push.ci feature for user projects (never badges, Scorecard, or claims that this repository runs
# Actions or CI). The rest of each line is still checked. Then a fixture checks both allowed and rejected lines.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
fail() { echo "FAIL [actions]: $*" >&2; exit 1; }
# hits <minimum pages> <file>...: each line that names one, as <file>:<line>: <word>.
hits() {
  perl -e '
    my $min = shift;
    for my $file (@ARGV) {
      open my $fh, "<", $file or do {
        next if $!{ENOENT};
        die "$file: $!\n";
      };
      my $page = do { local $/; <$fh> };
      next if $page =~ /\0/ || $page !~ /./;
      $count++;
      my $line = 0;
      for (split /\n/, $page) {
        $line++;
        my $raw = $_;
        if ($raw =~ /(?:badge|shields\.io)/i && $raw =~ /(\bActions\b|\b[Ww]orkflows?\b|\bCI\b|[Ss]corecard)/) {
          print "$file:$line: $1\n";
          next;
        }
        s/\b(?:This|The) project runs no GitHub Actions\b//g;
        s/\b(?:your|a project'\''s) (?:GitHub Actions |CI )?workflows?\b//gi;
        s/\b(?:remote|named|configured|required) CI(?: checks?)?\b//gi;
        s/\.github\/workflows\/?//g;
        s/\bexample(?: GitHub Actions)? workflow\b//gi;
        print "$file:$line: $1\n" while /(\bActions\b|\b[Ww]orkflows?\b|\bCI\b|[Ss]corecard)/g;
      }
    }
    die "too few text pages\n" if $count < $min' "$@"
}
# The text files git lists, but the tests, which name these words to check them, and the release notes
# (docs/releases/*.md): `conveyor.sh release` writes them into its release commit as the owner saved them, with no card
# that could change them, so a notes word such as "Actions" would fail every later card.
listed() { grep -vF '.test.' | grep -v '^docs/releases/'; }
mapfile -t F < <(cd "$ROOT" && git ls-files README.md CONTRIBUTING.md docs | listed)
[ ${#F[@]} -gt 2 ] || fail "the README, the contributing guide and docs/ are not found: ${F[*]}"
out=$(cd "$ROOT" && hits 3 "${F[@]}") || fail "the pages could not be read: $out"
[ -z "$out" ] || fail "a page names GitHub Actions, a workflow, CI or Scorecard: $out"

T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
printf '%s\n' 'Open Actions, then Release.' 'Run the release workflow.' 'A CI badge.' 'The Scorecard badge.' \
  'This project runs no GitHub Actions.' 'The project runs no GitHub Actions; CI runs at a release.' \
  'Configure remote CI checks in your CI workflow.' 'See the example workflow for push.ci.' \
  'A remote CI badge.' > "$T/page.md"
# A binary image with a forbidden word must not count as a page or shift its line numbers.
printf 'CI\n\0Actions\n' > "$T/image"
# An unstaged deletion still appears in git ls-files and must not stop the scan.
out=$(cd "$T" && hits 1 image deleted.md page.md | tr '\n' '|') || fail "scan failed after a deletion"
[ "$out" = 'page.md:1: Actions|page.md:2: workflow|page.md:3: CI|page.md:4: Scorecard|page.md:6: CI|page.md:9: CI|' ] \
  || fail "the check named [$out], not the rejected words alone"
# Bug caught: release notes with a word such as "Actions" failed the check, though no card can change them.
out=$(printf '%s\n' docs/board.md docs/releases/1.17.0.md docs/releases.md docs/actions.test.sh | listed | tr '\n' '|')
[ "$out" = 'docs/board.md|docs/releases.md|' ] || fail "the pages read of docs/board.md, docs/releases/1.17.0.md, docs/releases.md and docs/actions.test.sh are [$out], not the two pages alone"
echo "ok [actions]: no page claims this repository runs GitHub Actions, a workflow, CI or Scorecard"
