# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh clis`: host model report, smoke checks, CLI version monitor, and detached locked updater.
# Sourced by conveyor.sh.
if [[ ${2:-} == --smoke ]]; then
  shift 2
  paid=0
  if [[ ${1:-} == --paid ]]; then
    . "$HERE/lib/prompts.sh" || exit 1
    . "$HERE/lib/control.sh" || exit 1
    paid=1
    shift
  fi
  [ "$#" -gt 0 ] || set -- $CLINAMES
  for cli; do
    [[ $cli =~ ^[a-z]+$ && " $CLINAMES " == *" $cli "* ]] || {
      echo "usage: conveyor.sh clis --smoke [--paid] [$CLINAMES]" >&2
      exit 2
    }
  done
  . "$HERE/tests/cli-smoke.sh" "$paid" "$@" || exit 1
  exit 0
fi
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
case ${2:-} in
  status|check|update|_worker)
    . "$HERE/lib/installsystemd.sh" || exit 1
    . "$HERE/lib/busy.sh" || exit 1
    . "$HERE/lib/hostlocal.sh" || exit 1
    . "$HERE/lib/requires.sh" || exit 1
    . "$HERE/lib/cliupdate.sh" || exit 1
    . "$HERE/lib/cliupdateapply.sh" || exit 1
    case $2 in
      status) cu_status "${@:3}" ;;
      check) cu_check "${@:3}" ;;
      update) cu_update "${@:3}" ;;
      _worker) cu_worker "${@:3}" ;;
    esac ;;
  '') [ $# = 1 ] || { echo "usage: conveyor.sh clis" >&2; exit 2; }; hostclis fresh ;;
  *) echo "usage: conveyor.sh clis [--smoke [--paid] [<cli>...]] | clis status [--json] | clis check [--force] [--json] | clis update <cli> [--force] [--json]" >&2; exit 2 ;;
esac
