# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh preset <action>`: Rules presets, shared by every project on the machine (lib/preset.sh), sourced by
# conveyor.sh. apply, putback and undo write this project's control record under its lock, once each (locked, as control
# does); save, import --save and delete write your presets' file under its own lock; the others only read.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
# Who opened the open issues (openissues(), collabopen()), for an apply that sends collaborators' issues to Held.
. "$HERE/lib/issues.sh" || exit 1
# The account's devboxes (hostboxes()), for an apply that sets a suite machine of a named box.
. "$HERE/lib/suitehost.sh" || exit 1
. "$HERE/lib/preset.sh" || exit 1
shift
presetusage() { echo "usage: conveyor.sh preset list | show <id> | diff <id> | apply <id> [--version <n>] [--skip <rule>]... | undo [--at <time>] | putback [<rule>...] | save <name> [--id <id> [--version <n>]] [--what <text>] [--from <id>] [--set <set json>] | export [<id>] | import <file> [--save] | delete <id>" >&2; exit 2; }
a=${1:-}; [ $# = 0 ] || shift
case $a in
  list) [ $# = 0 ] || presetusage; presetlist ;;
  show) [ $# = 1 ] || presetusage; presetget "$1" ;;
  diff) [ $# = 1 ] || presetusage; presetread diff "$1" ;;
  # An OpenCode seat it sets is checked by one OpenCode run (the runs at once, up to 70 s) before the lock (presetoc()).
  apply) [ $# -ge 1 ] || presetusage; presetoc "$@" || exit $?; locked presetapply "$@" ;;
  undo) [ $# = 0 ] || [ $# = 2 ] || presetusage; locked presetundo "$@" ;;
  putback) locked presetputback "$@" ;;
  save) [ $# -ge 1 ] || presetusage; presetsave "$@" ;;
  export) [ $# -le 1 ] || presetusage; presetexport "$@" ;;
  import) [ $# -ge 1 ] || presetusage; presetimport "$@" ;;
  delete) [ $# = 1 ] || presetusage; presetdelete "$1" ;;
  *) presetusage ;;
esac
