# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh self-update policy [<key>=<value>...] | pin <tag|sha> [--version <v>] [--by <actor>] [--reason <text>] [--now] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json] | apply [--target <sha|tag>] [--now] [--auto] | rollback [<tag|sha>] [--now] [--reason <text>] | cancel`:
# manages machine-wide updates policy, version pin, upstream checks, local status, version catalog, and detached 5-phase apply/rollback/cancel (lib/selfupdate.sh, lib/selfupdateapply.sh). Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/selfupdateapply.sh" || exit 1
case ${2:-} in
  policy) selfupdate_policy_set "${@:3}" ;;
  pin) selfupdate_pin "${@:3}" ;;
  unpin) selfupdate_unpin "${@:3}" ;;
  check) selfupdate_check "${@:3}" ;;
  status) selfupdate_status "${@:3}" ;;
  versions) selfupdate_versions "${@:3}" ;;
  apply) selfupdate_apply "${@:3}" ;;
  rollback) selfupdate_rollback "${@:3}" ;;
  cancel) selfupdate_cancel "${@:3}" ;;
  _worker) selfupdate_worker "${@:3}" ;;
  _ready)
    . "$HERE/lib/control.sh" || exit 1
    . "$HERE/lib/issues.sh" || exit 1
    . "$HERE/lib/lane.sh" || exit 1
    . "$HERE/lib/fulltest.sh" || exit 1
    . "$HERE/lib/push.sh" || exit 1
    . "$HERE/lib/testaction.sh" || exit 1
    selfupdate_project_ready ;;
  *) echo "usage: conveyor.sh self-update policy [<key>=<value>...] | pin <tag|sha> [--version <v>] [--by <actor>] [--reason <text>] [--now] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json] | apply [--target <sha|tag>] [--now] [--auto] | rollback [<tag|sha>] [--now] [--reason <text>] | cancel" >&2; exit 2 ;;
esac
