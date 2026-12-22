# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh project inspect <folder | address> --json`: inspect a local git folder or https/ssh repository URL
# using a private temporary copy without writing to the source folder. Sourced by conveyor.sh before lib/paths.sh,
# handoff checks, and lib/records.sh so it works in any folder without creating a state folder.

project_usage() {
  echo "usage: conveyor.sh project inspect <folder | address> --json" >&2
}

# shellcheck source=../lib/pymod.sh
. "$HERE/lib/pymod.sh"

shift
case ${1:-} in
  --help|-h)
    project_usage 2>&1
    exit 0 ;;
  inspect)
    pymod_run project pylib.project "$@"
    exit ;;
  *)
    project_usage
    exit 2 ;;
esac
