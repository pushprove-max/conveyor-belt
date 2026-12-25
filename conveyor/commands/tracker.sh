# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tracker detect|capabilities|test|auth`: inspect tracker remotes/capabilities/config and manage the
# machine-local credential store at $XDG_CONFIG_HOME/conveyor/tracker-auth.json (fallback
# $HOME/.config/conveyor/tracker-auth.json). Sourced by conveyor.sh before lib/paths.sh, handoff checks, and
# lib/records.sh so it works without creating a state folder.

tracker_usage() {
  echo "usage: conveyor.sh tracker detect [--json] [--remote <name>]" >&2
  echo "       conveyor.sh tracker capabilities [--type <github|gitlab|azure-devops|linear|local>] [--json]" >&2
  echo "       conveyor.sh tracker test [--config <file>] [--token-stdin] [--json]" >&2
  echo "       conveyor.sh tracker auth set <ref> --type <github|gitlab|azure-devops|linear|local> --method <cli|env|token> [--host <host>] [--org <org>] [--env-var <NAME>] [--token-stdin] [--new]" >&2
  echo "       conveyor.sh tracker auth list [--json]" >&2
  echo "       conveyor.sh tracker auth remove <ref>" >&2
}

# shellcheck source=../lib/pymod.sh
. "$HERE/lib/pymod.sh"

shift
case ${1:-} in
  --help|-h)
    tracker_usage 2>&1
    exit 0 ;;
  auth)
    pymod_run tracker pylib.tracker.auth "$@"
    exit ;;
  detect|capabilities|test)
    pymod_run tracker pylib.tracker.cli "$@"
    exit ;;
  *)
    tracker_usage
    exit 2 ;;
esac
