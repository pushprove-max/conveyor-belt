# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh self-update policy [<key>=<value>...] | pin <commit> [--version <v>] [--by <actor>] [--reason <text>] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json]`:
# manages machine-wide updates policy, version pin, upstream checks, local status, and version catalog (lib/selfupdate.sh). Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
case ${2:-} in
  policy) selfupdate_policy_set "${@:3}" ;;
  pin) selfupdate_pin "${@:3}" ;;
  unpin) selfupdate_unpin "${@:3}" ;;
  check) selfupdate_check "${@:3}" ;;
  status) selfupdate_status "${@:3}" ;;
  versions) selfupdate_versions "${@:3}" ;;
  *) echo "usage: conveyor.sh self-update policy [<key>=<value>...] | pin <commit> [--version <v>] [--by <actor>] [--reason <text>] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json]" >&2; exit 2 ;;
esac
