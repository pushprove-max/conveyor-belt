# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh state-dir [--dashboard|--codecache]`: the state folder (plan section 12), or the project's external
# Board or codecache folder outside the checkout (issue #3990). Every reader outside the engine asks for it rather
# than assuming where it lies (ST, dashboarddir(), codecachedir(), lib/paths.sh, which conveyor.sh loads). Sourced by
# conveyor.sh.
case "${2:-}" in
  "") echo "$ST" ;;
  --dashboard) dashboarddir ;;
  --codecache) codecachedir ;;
  *) echo "usage: conveyor.sh state-dir [--dashboard|--codecache]" >&2; exit 2 ;;
esac
