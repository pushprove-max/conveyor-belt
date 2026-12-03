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
# section, on stderr; exit 1 when one fails. The path is resolved with p_realpath (lib/portable.sh): a path, or a symlink, that ends outside $TMPDIR
# (/tmp when it is not set) and the repository (CONVEYOR_MAIN) is refused, as is a file that is not a readable regular
# file or that is over CHECKISSUE_MAX bytes: exit 2, and 2 for a wrong argument too. Exit 0 when the body passes.
set -uo pipefail
. "${BASH_SOURCE[0]%/*}/../lib/portable.sh" && . "${BASH_SOURCE[0]%/*}/../lib/issueform.sh" || exit 2
CHECKISSUE_MAX=262144
usage='usage: conveyor.sh foreman check-issue <body-file> [--kind fix|feat]'
die() { echo "foreman check-issue: $*" >&2; exit 2; }
[ $# = 1 ] || { [ $# = 3 ] && [ "$2" = --kind ]; } || die "$usage"
kind=${3-}
[ $# = 1 ] || case $kind in fix | feat) ;; *) die "the kind is fix or feat, not \"$kind\"; $usage" ;; esac
[ -n "$1" ] || die "the body file is not named; $usage"
[ -n "${CONVEYOR_MAIN:-}" ] || die "CONVEYOR_MAIN, the repository, is not set; run it as conveyor.sh foreman check-issue"
# real <var> <path>: p_realpath's path in <var>, its own trailing newlines kept (the `x`), as $() alone strips them:
# a file "body.md<newline>" in the temp folder was checked as the path "body.md", a link out of it.
real() { local r; r=$(p_realpath "$2" && printf x) && r=${r%x} && printf -v "$1" '%s' "${r%$'\n'}"; }
path='' root='' tmp=''
real path "$1" && real root "$CONVEYOR_MAIN" && real tmp "${TMPDIR:-/tmp}" || die "$1: the path cannot be resolved"
# A body file is one the Foreman wrote: in the temp folder or in the repository, never one a link points out of them to.
[[ $path == "$tmp"/?* || $path == "$root"/?* ]] \
  || die "$1: refused: the file resolves to $path, which is outside the temp folder $tmp and the repository $root"
[ -e "$path" ] || die "$1: no such file"
[ -f "$path" ] || die "$1: not a regular file"
[ -r "$path" ] || die "$1: the file cannot be read"
size=$(wc -c <"$path") || die "$1: the file cannot be read"
[ "$((size))" -le "$CHECKISSUE_MAX" ] || die "$1: refused: the file is $((size)) bytes, over the limit of $CHECKISSUE_MAX bytes"
body=$(cat -- "$path") || die "$1: the file cannot be read"
body=${body//$'\r\n'/$'\n'} # a CRLF body is read as LF, as issueform reads it
# The hook's readers take the issue from FT_TEXT (the body with its fences out); FT_TI=1 FT_RAW=0 reads it as a
# body that files an issue (issue_files) and is Markdown as written, not command text.
# shellcheck disable=SC2034 # FT_TEXT, FT_TI, FT_RAW and FT_O are read by has_heading, issue_no_design and issue_no_benefit
FT_TEXT=$(unfenced 0 "" "$body") FT_TI=1 FT_RAW=0 FT_O=''
bad=0
# miss <file> <why>: the hook's own refusal text (it names the section), without its "Not run: ".
miss() { echo "foreman check-issue: $1: ${2#Not run: }" >&2; bad=1; }
# A fix issue, by issue_no_cause's rule too: one with a `## What happens now` section, whatever --kind says.
if ! has_heading Cause && { [ "$kind" = fix ] || has_heading 'What happens now'; }; then miss "$1" "$NO_CAUSE"; fi
if issue_no_design; then miss "$1" "$NO_DESIGN"; fi
if issue_no_benefit; then miss "$1" "$NO_BENEFIT"; fi
if ! why=$(issueform "$body"); then miss "$1" "$why"; fi
exit "$bad"
