# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests record <results file> [--sha <commit>] [--note <text>]`: records the results of a run of chosen
# test files, run by hand, in the record of suite runs that the Tests page reads (suitehand(), lib/suiterecord.sh). The
# commit is main's head (the pack's defaultBranch) when --sha is not given. A relative results file is of the folder
# it was called from (CALLED, lib/records.sh), as conveyor.sh has moved to main's checkout. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/testlist.sh" || exit 1
packget defaultBranch BRANCH || { echo "conveyor: tests record: the project pack's defaultBranch could not be read" >&2; exit 1; }
usage() { echo "usage: conveyor.sh tests record <results file> [--sha <commit>] [--note <text>]" >&2; exit 2; }
[ "${2:-}" = record ] && [ $# -ge 3 ] && [ -n "$3" ] || usage
file=$3 sha='' note='' hassha='' hasnote=''
shift 3
while [ $# -gt 0 ]; do
  case $1 in
    --sha) [ -z "$hassha" ] && [ $# -ge 2 ] && [ -n "$2" ] || usage; hassha=1; sha=$2; shift 2 ;;
    --note) [ -z "$hasnote" ] && [ $# -ge 2 ] && [[ $2 == *[![:space:]]* && $2 != *$'\n'* ]] || usage; hasnote=1; note=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$hassha" ] || sha=refs/heads/$BRANCH
[[ $file == /* ]] || file=$CALLED/$file
suitehand "$file" "$sha" "$note"
