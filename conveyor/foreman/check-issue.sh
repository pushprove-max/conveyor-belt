#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# check-issue.sh <body-file> [--kind fix|feat]: `conveyor.sh foreman check-issue` (commands/foreman.sh). Checks the
# Markdown issue body in <body-file> as the Foreman's filing hook reads a body file, before the Foreman files it with
# `--body-file <path>`. The text in fenced code blocks is taken out by the hook's one fence reader (unfenced(),
# filing-cause.sh), so a quoted example of a section does not count as that section; but a fenced "Done when" heading
# before the section counts as a second heading (issueform). Its checks, each by the hook's own rule: a `## Cause`
# section with `--kind fix` or a `## What happens now` section (issue_no_cause's rule), a `## Design` section when the body has a
# `## What to build` section (issue_no_design), a `Benefit:` or `Guards:` line (issue_no_benefit) and a `## Done when`
# section with a bullet (issueform, lib/issueform.sh). Each failed check prints the hook's refusal text, which names the
# section, on stderr; exit 1 when one fails, and when the fence reader refuses the body (its text names the line). The file is read by the hook's body_read (filing-cause.sh): a path, or a symlink, that ends outside $TMPDIR
# (/tmp when it is not set) and the repository (CONVEYOR_MAIN) is refused, as is a file in a folder below them that is
# another user's or writable by another user (body_safe), a file that is not a readable regular
# file or that is over BODY_MAX bytes: exit 2, and 2 for a wrong argument too. Exit 0 when the body passes.
set -uo pipefail
. "${BASH_SOURCE[0]%/*}/../lib/portable.sh" && . "${BASH_SOURCE[0]%/*}/../lib/issueform.sh" || exit 2
usage='usage: conveyor.sh foreman check-issue <body-file> [--kind fix|feat]'
die() { echo "foreman check-issue: $*" >&2; exit 2; }
[ $# = 1 ] || { [ $# = 3 ] && [ "$2" = --kind ]; } || die "$usage"
kind=${3-}
[ $# = 1 ] || case $kind in fix | feat) ;; *) die "the kind is fix or feat, not \"$kind\"; $usage" ;; esac
[ -n "$1" ] || die "the body file is not named; $usage"
[ -n "${CONVEYOR_MAIN:-}" ] || die "CONVEYOR_MAIN, the repository, is not set; run it as conveyor.sh foreman check-issue"
# The hook's own reader of a body file (body_read, filing-cause.sh): the same path rules and size limit.
body_read "$1" "$CONVEYOR_MAIN" || die "$BODY_WHY"
body=$BODY
# The hook's readers take the issue from FT_TEXT (the body with its fences out).
# shellcheck disable=SC2034 # FT_TEXT is read by has_heading, issue_no_design and issue_no_benefit
# A body the fence reader refuses (UNFENCED_WHY, which names the line) fails whole, as the hook refuses it: its
# sections cannot be read.
if ! FT_TEXT=$(unfenced 0 "" "$body"); then
  # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
  printf -v why "$UNFENCED_WHY" "$FT_TEXT"; echo "foreman check-issue: $1: ${why#Not run: }" >&2; exit 1
fi
bad=0
# miss <file> <why>: the hook's own refusal text (it names the section), without its "Not run: ".
miss() { echo "foreman check-issue: $1: ${2#Not run: }" >&2; bad=1; }
# A fix issue, by issue_no_cause's rule too: one with a `## What happens now` section, whatever --kind says.
if ! has_heading Cause && { [ "$kind" = fix ] || has_heading 'What happens now'; }; then miss "$1" "$NO_CAUSE"; fi
if issue_no_design; then miss "$1" "$NO_DESIGN"; fi
if issue_no_benefit; then miss "$1" "$NO_BENEFIT"; fi
if ! why=$(issueform "$body"); then miss "$1" "$why"; fi
exit "$bad"
