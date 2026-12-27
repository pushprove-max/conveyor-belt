# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh heals sort | heals batch <area | -> [--held | --queue | --count] [--prio P2|P3] [--title <text>] [<id>...] | heals docs <area | ->
# [the same] | heals harm <id>... | heals harm --again <id> | heals drop <id>... | heals areas | heals check [stop [<run id>]] | heals check keep <id>... | heals fixed <id>... | heals fix [land <run id> | stop [<run id>]]`:
# the self-heals list and the docs list (lib/heals.sh). sort: the queued follow-up cards and open finding issues sorted
# by the judge's kinds (healssort()); batch: audit cards of at most rules.batchsize entries each (healsbatchmax()), grouped by file, line and test (healsgroups()), for
# an area's entries of the self-heals list (healsbatch(), the Board's Self-heals panel); docs: docs sweep cards of at most rules.batchsize entries each (healsgroups()) for an area's entries of the docs list (the Board's Docs
# list); harm: entries moved up to harm, each filed as its own follow-up (healsharm(), the Board's Self-heals page), with --again a dropped harm entry's
# blocked card given back or its card with no record filed again (healsharmagain(), lib/healsharmagain.sh);
# drop: entries taken off the list now (healsdiscard()); areas: the one pass that gives the entries and the open issues
# with no area the area of the file they name, from the pack's path-to-area map (healsareas(), lib/areas.sh); check: the
# check of each open entry against main that drops the fixed ones, its stop, and its keep of an entry marked fixed-unchanged (healscheck(), lib/healscheck.sh); fixed: entries so
# marked dropped as fixed (healscheckfixed()); fix: the fix of the open comment and doc cleanups by a small model, a
# judge and a second model, and its stop (healsfix(), lib/healsfix.sh). Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/redfix.sh" || exit 1 # redissue(): the parent of an entry a main-red fix card listed (healsred())
. "$HERE/lib/heals.sh" || exit 1
. "$HERE/lib/healscheck.sh" || exit 1 # healscheck(), healscheckfixed(): `heals check [stop [<run id>] | keep <id>...]`, `heals fixed <id>...`
declare -F treecheck > /dev/null || . "$HERE/lib/donewhen.sh" || exit 1 # treecheck(): the project's checks, step 2 of `heals fix`
. "$HERE/lib/healsproof.sh" || exit 1 # healsproof(): step 2 of `heals fix`
declare -F lintsize > /dev/null || . "$HERE/lib/lint.sh" || exit 1 # lintsizeentries(), lintsizefiles(), lintsize(): the size check of step 2 of `heals fix`
declare -F deps > /dev/null || . "$HERE/lib/push.sh" || exit 1 # deps(): worktree links and setup, steps 1 and 4 of `heals fix`
. "$HERE/lib/healsfix.sh" || exit 1 # healsfix(): `heals fix [land <run id> | stop [<run id>]]`
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1
case ${2:-}:$# in sort:2) healssort ;; batch:[3-9]|batch:[1-9][0-9]*) healsbatch "$3" '' "${@:4}" ;; docs:[3-9]|docs:[1-9][0-9]*) healsbatch "$3" docs "${@:4}" ;;
  harm:*) if [ "${3:-}" = --again ]; then healsharmagain "${@:4}"; else healsharm "${@:3}"; fi ;; drop:*) healsdiscard "${@:3}" ;; areas:2) healsareas ;; check:*) healscheck "${@:3}" ;; fixed:*) healscheckfixed "${@:3}" ;; fix:*) healsfix "${@:3}" ;;
  *) echo "usage: conveyor.sh heals sort | heals batch <area | -> [--held | --queue | --count] [--prio P2|P3] [--title <text>] [<id>...] | heals docs <area | -> [the same] | heals harm <id>... | heals harm --again <id> | heals drop <id>... | heals areas | heals check [stop [<run id>]] | heals check keep <id>... | heals fixed <id>... | heals fix [land <run id> | stop [<run id>]]" >&2; exit 2 ;; esac
