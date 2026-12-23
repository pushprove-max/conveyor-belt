# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh project inspect|options|add|create|status|retry`: inspect a local git folder or https/ssh repository URL,
# list project creation options, or add/create a project in a detached background job with saved progress and retry
# (lib/projectadd.sh). Sourced by conveyor.sh before lib/paths.sh, handoff checks, and lib/records.sh so it works
# in any folder without creating a state folder.

project_usage() {
  echo "usage: conveyor.sh project inspect <folder | address> --json" >&2
  echo "       conveyor.sh project options --json" >&2
  echo "       conveyor.sh project add <folder | address> --answers <file> [--token-stdin]" >&2
  echo "       conveyor.sh project create --name <name> --folder <path> --starter node|python|<template address> --home github|<repository address>|local --answers <file> [--public] [--token-stdin]" >&2
  echo "       conveyor.sh project status <job id> --json" >&2
  echo "       conveyor.sh project retry <job id> [--token-stdin]" >&2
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
