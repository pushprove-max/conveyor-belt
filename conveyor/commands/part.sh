# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh part <card id> amend --done-when <file>`: the Done-when items of a split part that is blocked, shut or
# not picked yet replaced by those of <file>, the old ones kept on an amend line of the card records (partamend(),
# lib/partwait.sh), so `retry <card id> [--fresh]` builds the part against the new ones. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
# The reasons of a shut (SHUT, OWNSHUT), which tell a part shut by the owner from one closed as done.
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
[ $# = 5 ] && [ "$3" = amend ] && [ "$4" = --done-when ] || { echo "usage: conveyor.sh part <card id> amend --done-when <file>" >&2; exit 2; }
# conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
f=$5; [[ $f == /* ]] || f=$CALLED/$f
locked partamend "$2" "$f"
