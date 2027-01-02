# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh suite-machine check [--json] [--no-create] | workflow show | workflow add`: check the machine a
# release's suite runs on (hostcheck(), lib/suitehost.sh) or show/add the GitHub Actions workflow (lib/suiteactions.sh).
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/suitehost.sh" || exit 1
shift
case ${1:-} in
  check)
    shift
    j='' nc='' fa=''
    while [ $# -gt 0 ]; do
      case $1 in
        --json) [ -z "$j" ] || { echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2; }; j=json ;;
        --no-create) [ -z "$nc" ] || { echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2; }; nc=no-create ;;
        --actions) [ -z "$fa" ] || { echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2; }; fa=actions ;;
        *) echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2 ;;
      esac
      shift
    done
    hostcheck "$j" "$nc" "$fa" ;;
  workflow)
    case ${2:-} in
      show) [ $# = 2 ] && sa_workflow_show || { echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2; } ;;
      add) [ $# = 2 ] && sa_workflow_add || { echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2; } ;;
      *) echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2 ;;
    esac ;;
  *) echo "usage: conveyor.sh suite-machine check [--json] [--no-create] [--actions] | workflow show | workflow add" >&2; exit 2 ;;
esac
