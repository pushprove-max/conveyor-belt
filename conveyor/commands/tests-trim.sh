# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests trim ...` (README.md, Test actions; the Board's Trim Tests view): finds the test cases that nobody
# needs and makes cards that remove or rewrite them (lib/trimtests.sh). `scan <test file>...` asks the Tests model about
# each file, one session a file, `stop` ends the scans, `save <choices json>` keeps the owner's choices for later,
# `cards <choices json>` makes the cards, and `back <card entry id> <test file> <case>` makes a card that puts one
# removed case back. Sourced by commands/tests.sh. The libs are those of commands/testaction.sh: the runner of a scan
# starts the next queued test action of any kind (taqueue(), lib/testaction.sh).
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/claim.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/testdebug.sh" || exit 1
. "$HERE/lib/suiteplan.sh" || exit 1
. "$HERE/lib/optimizeplan.sh" || exit 1
. "$HERE/lib/codeaudit.sh" || exit 1
. "$HERE/lib/testcardact.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/mutate.sh" || exit 1
. "$HERE/lib/testrules.sh" || exit 1
. "$HERE/lib/survey.sh" || exit 1
. "$HERE/lib/card.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1
case ${3:-}:$# in
  scan:[4-9] | scan:[1-9][0-9]*) trimscan "${@:4}" ;;
  stop:3) trimstop ;;
  save:4) trimsave "$4" ;;
  cards:4) trimcards "$4" ;;
  back:6) trimback "$4" "$5" "$6" ;;
  *) usage ;;
esac
