# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests record <results file> [--sha <commit>] [--note <text>]`: records the results of a run of chosen
# test files, run by hand, in the record of suite runs that the Tests page reads (suitehand(), lib/suiterecord.sh). The
# commit is main's head (the pack's defaultBranch) when --sha is not given. A relative results file is of the folder
# it was called from (CALLED, lib/records.sh), as conveyor.sh has moved to main's checkout. `conveyor.sh tests run
# <test file>...`: runs those files of main one at a time on a test slot and records them (suiterun(), the same file).
# Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/testlist.sh" || exit 1
packget defaultBranch BRANCH || { echo "conveyor: tests: the project pack's defaultBranch could not be read" >&2; exit 1; }
usage() { echo "usage: conveyor.sh tests record <results file> [--sha <commit>] [--note <text>] | tests run <test file>..." >&2; exit 2; }
if [ "${2:-}" = run ]; then
  [ $# -ge 3 ] || usage
  # The run's libs, as commands/full-test.sh sources them: tests() (lib/testrun.sh), deps() (lib/push.sh), tadrop()
  # (lib/testaction.sh), patterntest() (lib/issues.sh).
  . "$HERE/lib/slots.sh" && . "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" && . "$HERE/lib/session.sh" || exit 1
  . "$HERE/lib/testrun.sh" && . "$HERE/lib/push.sh" && . "$HERE/lib/followups.sh" && . "$HERE/lib/flaky.sh" || exit 1
  . "$HERE/lib/testfiles.sh" && . "$HERE/lib/fulltest.sh" && . "$HERE/lib/testaction.sh" || exit 1
  . "$HERE/lib/run.sh" && . "$HERE/lib/machine.sh" && . "$HERE/lib/install.sh" || exit 1
  # The pack's names and tunables (names(), lib/prompts.sh), as commands/full-test.sh loads them: tests() reads
  # TEST_TIMEOUT, LIVE and the rest.
  names || exit 1
  suiterun "${@:3}"; exit
fi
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
