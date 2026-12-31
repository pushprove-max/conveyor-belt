# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh lane research create [--cli <claude|codex|opencode|antigravity>] [--model <model> | --default-model][--effort <effort>] [--new-folder] | lane research exec --cli <claude|codex|opencode|antigravity> [--model <model> | --default-model][--effort <effort>] [--mode <auto|yolo>] | lane ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] | lane fast create [--cli <claude|codex|opencode|antigravity>] | review | land | reset [--drop <sha>] | tell <message>`: the lanes, sourced by
# conveyor.sh. The research lane (lanes/research.sh: its worktree, settings and hooks); the fast lane (lanecreate and
# what follows it, lib/lane.sh).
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
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/testrules.sh" || exit 1
. "$HERE/lib/survey.sh" || exit 1
. "$HERE/lib/card.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
case ${2:-}:${3:-}:$#:${4:-}:${6:-} in
  research:create:* | research:exec:*)
    # With --default-model no model is checked, so a CLI that gives no list does not stop the lane.
    if [ "$3" = create ] && [ "$#" -gt 3 ] && [[ " ${*:4} " != *' --default-model '* ]]; then
      hostclis due >/dev/null || exit 1
    fi
    CONVEYOR_MAIN=$MAIN CONVEYOR_STATE_DIR=$ST exec bash "$HERE/lanes/research.sh" "${@:3}" ;;
  ask:*)
    cd "${CALLED:-$PWD}" || exit 1
    CONVEYOR_MAIN=$MAIN CONVEYOR_STATE_DIR=$ST exec bash "$HERE/lanes/research-ask" "${@:3}" ;;
  fast:check:5:--cli:) names && lanefastcli "$5" && lanefind "$CALLED" && lanefastprobe "$5" && . "$HERE/lanes/check.sh" && laneplugin "$5" "$LANE" "$MAIN" ;;
  fast:check-reviewer:3::) names && lanefind "$CALLED" && lanefastreviewcheck ;;
  fast:create:3:: | fast:create:5:--cli: | fast:review:3:: | fast:land:3:: | fast:reset:3:: | fast:reset:5:--drop:) names || exit 1; "lane$3" "${@:4}" ;;
  # A message to the project's Foreman, from a session in the fast lane (lib/lane.sh lanetell).
  fast:tell:4:*:*) lanetell "$4" ;;
  *) echo "usage: conveyor.sh lane research create [--cli <claude|codex|opencode|antigravity>] [--model <model> | --default-model][--effort <effort>] [--new-folder] | lane research exec --cli <claude|codex|opencode|antigravity> [--model <model> | --default-model][--effort <effort>] [--mode <auto|yolo>] | lane ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] | lane fast create [--cli <claude|codex|opencode|antigravity>] | review | land | reset [--drop <sha>] | tell <message>" >&2; exit 2 ;;
esac
