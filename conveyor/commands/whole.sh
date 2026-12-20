# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh whole dismiss [--by <who>] <issue>`: dismiss a failed whole-feature review (lib/whole.sh), sourced by
# conveyor.sh.
. "$HERE/lib/whole.sh" || exit 1
case ${2:-} in
  dismiss) wrdismiss "${@:3}" ;;
  *) echo "usage: conveyor.sh whole dismiss [--by <who>] <issue>" >&2; exit 2 ;;
esac
