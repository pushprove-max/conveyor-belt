# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh self-update policy [<key>=<value>...] | pin <commit> [--version <v>] [--by <actor>] [--reason <text>] | unpin`:
# reads or writes the machine-wide updates policy and version pin in $HOST (lib/selfupdate.sh). Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
case ${2:-} in
  policy) selfupdate_policy_set "${@:3}" ;;
  pin) selfupdate_pin "${@:3}" ;;
  unpin) selfupdate_unpin "${@:3}" ;;
  *) echo "usage: conveyor.sh self-update policy [<key>=<value>...] | pin <commit> [--version <v>] [--by <actor>] [--reason <text>] | unpin" >&2; exit 2 ;;
esac
