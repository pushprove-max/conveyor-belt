# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh machine [pause [--for <duration> | --until <UTC|HH:MM>] | resume | daylimit <1-100000 | off>]` and `conveyor.sh machine-restart [--now | --cancel]`: the machine's Conveyor
# (lib/machine.sh), sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
if [ "$1" = machine-restart ]; then
  case $#:${2:-} in 1:|2:--now|2:--cancel) machinerestart "${2:-}"; exit ;; *) echo "usage: conveyor.sh machine-restart [--now | --cancel]" >&2; exit 2 ;; esac
fi
case $#:${2:-} in
  1:) machineloop ;; 2:pause|2:resume) mlocked machinemode "$2" ;; 4:pause) mlocked machinemode "$2" "$3" "$4" ;; 3:daylimit) mlocked machinedaylimit "$3" ;;
  *) echo "usage: conveyor.sh machine [pause [--for <duration> | --until <UTC|HH:MM>] | resume | daylimit <1-100000 | off>]" >&2; exit 2 ;;
esac
