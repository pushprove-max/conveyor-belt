# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh project inspect|options|add|create|status|retry`: inspect a local git folder or https/ssh repository URL,
# list project creation options, or add/create a project in a detached background job with saved progress and retry
# (lib/projectadd.sh). Sourced by conveyor.sh before lib/paths.sh, handoff checks, and lib/records.sh so it works
# in any folder without creating a state folder.

project_usage() {
  echo "usage: conveyor.sh project inspect <folder | address> --json" >&2
  echo "       conveyor.sh project inspect --job <job id> --json" >&2
  echo "       conveyor.sh project options --json" >&2
  echo "       conveyor.sh project add <folder | address> --answers <file> [--token-stdin]" >&2
  echo "       conveyor.sh project create --name <name> --folder <path> --starter empty|<template address> --home github|<repository address>|local --answers <file> [--about <text>] [--public] [--token-stdin]" >&2
  echo "       conveyor.sh project status <job id> --json" >&2
  echo "       conveyor.sh project retry <job id> [--answers <file>] [--token-stdin]" >&2
}

# shellcheck source=../lib/pymod.sh
. "$HERE/lib/pymod.sh"

# A Board left on an older install runs these commands from it. They run on the machine's default version instead, when
# this install's commit is in its history, so an older copy's checks and pin never decide for a newer Conveyor.
# Returns to run here from a checkout, with no default version, and on that version or one its history does not have.
project_handoff() { # <project args...>
  local ptr dv
  _pa_init_commits
  ptr=${PA_VERSIONS%/*}/default-version
  [ -n "$PA_OWN" ] && [ -e "$ptr" ] || return 0
  # shellcheck source=../lib/selfupdate.sh
  . "$HERE/lib/selfupdate.sh" || return 1
  dv=$(DEFAULT_VERSION=$ptr _su_default_ver)
  [ -n "$dv" ] || { echo "conveyor: project: $ptr names no Conveyor version; run conveyor.sh install <commit>" >&2; return 1; }
  [ "$dv" != "$PA_OWN" ] || return 0
  [ -f "$PA_VERSIONS/$dv/conveyor/conveyor.sh" ] \
    || { echo "conveyor: project: the default Conveyor version ${dv:0:7} is not in $PA_VERSIONS; run conveyor.sh install $dv" >&2; return 1; }
  git -C "$PA_VERSIONS/$dv" merge-base --is-ancestor "$PA_OWN" "$dv" 2>/dev/null || return 0
  exec bash "$PA_VERSIONS/$dv/conveyor/conveyor.sh" project "$@"
}

shift
case ${1:-} in
  add|create|retry)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    project_handoff "$@" || exit 1 ;;
esac
case ${1:-} in
  --help|-h)
    project_usage 2>&1
    exit 0 ;;
  inspect)
    if [ "${2:-}" = --job ]; then
      # shellcheck source=../lib/projectadd.sh
      . "$HERE/lib/projectadd.sh"
      shift 2
      project_inspect_job "$@"
      exit
    fi
    pymod_run project pylib.project "$@"
    exit ;;
  options)
    pymod_run project pylib.project "$@"
    exit ;;
  add)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    shift
    project_add "$@"
    exit ;;
  create)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    shift
    project_create "$@"
    exit ;;
  status)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    shift
    project_status "$@"
    exit ;;
  retry)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    shift
    project_retry "$@"
    exit ;;
  _worker)
    # shellcheck source=../lib/projectadd.sh
    . "$HERE/lib/projectadd.sh"
    shift
    project_worker "$@"
    exit ;;
  *)
    project_usage
    exit 2 ;;
esac
