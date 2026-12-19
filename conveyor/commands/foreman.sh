# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh foreman [--cli <name>] [--new]`: launch from the main checkout. Sourced by conveyor.sh.
# `conveyor.sh foreman login --cli <name>`: sign in to the private Foreman profile for codex, opencode or antigravity.
# `conveyor.sh foreman status [<project>]`: the state of the Foreman's records as short plain text
# (foreman/watch-conveyor.sh --status).
# `conveyor.sh foreman note ...`: the Foreman's notes on this record's blocked cards (commands/foreman-note.sh).
# `conveyor.sh foreman note-drop <line>`: each line equal to <line> taken out of the Foreman's plugin-bugs.md, and how
# many printed (notedrop(), lib/control.sh).
# `conveyor.sh foreman check-issue <body-file> [--kind fix|feat] [-R owner/name]`: checks an issue body file before the Foreman files it
# (foreman/check-issue.sh).
shift
[ "${1:-}" != wait ] || { CONVEYOR_MAIN=$MAIN exec bash "$HERE/foreman/foreman.sh" "$@"; }
[ "${1:-}" != login ] || { cd "$CALLED" || exit 2; CONVEYOR_MAIN=$MAIN exec bash "$HERE/foreman/foreman.sh" "$@"; }
[ "${1:-}" != status ] || { shift; CONVEYOR_MAIN=$MAIN exec bash "$HERE/foreman/watch-conveyor.sh" --status "$@"; }
[ "${1:-}" != note ] || { shift; . "$HERE/commands/foreman-note.sh"; exit; }
[ "${1:-}" != note-drop ] || { [ $# = 2 ] || { echo "usage: conveyor.sh foreman note-drop <line>" >&2; exit 2; }
  . "$HERE/lib/control.sh" || exit 1; notedrop "$2"; exit; }
# A relative body path is of the folder it was called from (CALLED, lib/records.sh), as conveyor.sh has moved to MAIN.
[ "${1:-}" != check-issue ] || { shift; cd "$CALLED" || exit 2; CONVEYOR_MAIN=$MAIN exec bash "$HERE/foreman/check-issue.sh" "$@"; }
cd "$CALLED" || exit 2
CONVEYOR_MAIN=$MAIN exec bash "$HERE/foreman/foreman.sh" launch "$@"
