# SPDX-License-Identifier: Apache-2.0
# testaction optimize and optimize-bulk plan test file changes. optimize-plan build files one plan (lib/optimizeplan.sh).
# `conveyor.sh testaction <judge | explain | run> <test file> | testaction stop <id>`: a session of the Tests seat about
# one test file, a run of one test file, or the stop of one (testaction(), lib/testaction.sh); `conveyor.sh testaction
# debug <test file> <case> <cli>:<model>:<effort>...`, 1 to 3 root-cause debuggers of one case (tadebug(),
# lib/testdebug.sh); `conveyor.sh testaction suite-plan [--target <min>]`, a session that plans the whole suite
# (suiteplan(), lib/suiteplan.sh), which `conveyor.sh testaction suite-plan stop <id>` alone stops (spstopok(), the same
# file); `conveyor.sh suite-plan file <id> [--cards <n>[,<n>...]] [--edit <n> <title>
# <body>]...`, the filing of that plan's cards in wave order (spfile(), the same file); `conveyor.sh suite-plan apply
# <id> <setting>...`, the setting of its TOGGLE values (spapply(), the same file); `conveyor.sh pattern-scan file <id>
# [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` and `conveyor.sh pattern-scan dismiss <id> <pattern id> --why
# <reason>`, the filing of a pattern scan's cards and the dismissal of one of its patterns (psfile() and psdismiss(),
# lib/patternscan.sh); and `conveyor.sh
# testissue <test file> <title> <body>`, an issue about one test file filed from the Board's Tests page (testissue(),
# the same file); `conveyor.sh cardissue <card id>`, the Board's File on GitHub on a landed card with no GitHub issue
# (cardissue(), the same file); `conveyor.sh cardyes <card id> <line>`, the Board's Approve or Decline of a card with no
# GitHub issue that waits for the owner's yes (cardyes(), lib/testcardact.sh); `conveyor.sh decide <card id> <decision>`, the
# owner's decision kept on a card that is blocked, shut or not picked yet, in a GitHub issue's body for a card of one (carddecide(), the same file), unless the card waits on a decision its build session asked, which `conveyor.sh decide <card id> <option number> [--asked <time>]` answers (decideanswer(), lib/decision.sh; with --asked, never carddecide()), or a card of any issue whose build asked but could not resume, whose option number or decision is kept for its next build (decidekept(), the same file); `conveyor.sh card [--release <version>] <title> <body>`, a card the Foreman's owner ordered (cardnew(), the same file); and `conveyor.sh mutate <test file>`, a mutation check of one test file (mutate(), lib/mutate.sh).
# `conveyor.sh skip-tests <card id> land|fix`, the owner's end of a card's Test step while its test run runs (skiptests(), lib/skiptests.sh);
# Each runs the function of its name. Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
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
. "$HERE/lib/codeaudit.sh" || exit 1 # ca_spec routes all code audits, including stop and filing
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
ACCEPT_UNMET=''
if [[ $1 == decide && ${3:-} == --accept-unmet ]]; then
  [[ ( $# == 4 || $# == 5 ) && $4 =~ ^D[1-9][0-9]*(,D[1-9][0-9]*)*$ && ${5:-} != *[$'\r\n']* ]] \
    || { echo "usage: conveyor.sh decide <card id> --accept-unmet D<n>[,D<n>...] [<reason>]" >&2; exit 2; }
  [ -z "${CONVEYOR_DECIDEBY:-}" ] || { echo "conveyor: only the owner can accept unmet items" >&2; exit 2; }
  ACCEPT_UNMET=1
  set -- decide "$2" "Accepted not met: ${4//,/, }${5:+ — $5}"
fi
case $1 in
  testaction)
    shift
    if [ "${1:-}:${2:-}:$#" = suite-plan:stop:3 ]; then spstopok "$3" plan && tastop "$3"
    elif [ "${1:-}:${2:-}:$#" = pattern-scan:stop:3 ]; then psstopok "$3" && tastop "$3"
    elif [ "${2:-}:$#" = stop:3 ] && ca_spec "$1"; then ca_stopok "$3" && tastop "$3"
    else testaction "$@"; fi ;;
  optimize-plan) shift; opbuild "$@" ;;
  testissue) shift; testissue "$@" ;;
  suite-plan) shift; if [ "${1:-}" = apply ]; then spapply "$@"; else spfile "$@"; fi ;;
  pattern-scan) shift; if [ "${1:-}" = dismiss ]; then psdismiss "$@"; else psfile "$@"; fi ;;
  card) shift; cardnew "$@" ;;
  cardissue) shift; cardissue "$@" ;;
  cardyes) shift; cardyes "$@" ;;
  decide) shift; if [ -n "$ACCEPT_UNMET" ] && [ ! -e "$(askkept "$1")" ]; then
      [ -z "${CONVEYOR_CARDRUN:-}" ] || { echo "conveyor: decide runs in card $(printf '%q' "$CONVEYOR_CARDRUN")'s own process (CONVEYOR_CARDRUN): a card answers no decision; nothing changed" >&2; exit 2; }
      carddecide "$@"
    else decideanswer "$@"; r=$?; [ "$r" = 3 ] || exit "$r"; carddecide "$@"; fi ;;
  mutate) shift; mutate "$@" ;;
  skip-tests) shift; skiptests "$@" ;;
  *)
    ca_spec "$1" || { echo "conveyor: unknown test action $1" >&2; exit 2; }
    shift
    case ${1:-} in dismiss) ca_dismiss "$@" ;; restore) ca_restore "$@" ;; verify) ca_verify "$@" ;; *) ca_file "$@" ;; esac ;;
esac
