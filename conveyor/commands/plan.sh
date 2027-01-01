# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh plan start --cli <cli> --model <model> --effort <effort> [--issue <n>] [--usd <dollars>] <message file | -> | plan step
# <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] <message file | -> | plan mockup <id> [--rev <planRev>] <message file | -> | plan draft <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] [<message file | ->] | plan recover <id> [--rev <planRev>] | plan resend <id> [--rev <planRev>] | plan repair <id> [--rev <planRev> [-]] | plan resume <id>
# [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] | plan stop <id>
# [--rev <planRev>] [<run> | --round <n>] | plan list [--all] [--member] | plan delete|restore|archive|unarchive <id> --rev <planRev>
# | plan shots add <id> <name> <file> | list <id> | remove <id> <shotId> | plan rename <id> --rev <planRev> - [--description <text>] | plan move <id> --to <project> --rev <planRev>
# | plan budget <id> <dollars> [--rev <planRev>] | plan update-issue <id> --rev <planRev>
# | plan spec <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | -> | plan read-spec <id>
# | plan review | artifact | decide | gate | preflight | file`: the planner's
# plans, kept on this host, their read-only runs (plancmd(), lib/planrun.sh), their
# reviews (lib/planreview.sh) and their filing (commands/plan-file.sh). Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1 # slot_keepwords(), which ocrun() and agyro() call
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1 # SESSIONREAD, CODEXREAD, OPENCODEREAD; agy's agyready(), agyro() and AGYREAD
. "$HERE/lib/review.sh" || exit 1 # ocrun()
. "$HERE/lib/testaction.sh" || exit 1 # TATEXT, taend(), tadrop()
. "$HERE/lib/planrun.sh" || exit 1
. "$HERE/lib/planreview.sh" || exit 1
. "$HERE/commands/plan-file.sh" || exit 1
names || exit 1
shift
plancmd "$@"
