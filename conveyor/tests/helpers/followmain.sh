# SPDX-License-Identifier: Apache-2.0
# Case helpers from followmain.test.sh that other case files use too: each file that uses one sources this file.

# The project's take, run by the install of <commit> as the loop on that commit runs it.
takeby() { CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$V/$1/conveyor/conveyor.sh" take; } # <commit>
engine() { jq -cr "$1" "$R/.git/conveyor-engine.json"; } # <jq filter> of the project's engine record
# Whether the project's taken list names <commit>. Asked of jq alone: `engine '.taken[]' | grep -q` failed a case
# under the runner's pipefail when the commit was the list's first line (grep ended, jq died of SIGPIPE).
istaken() { jq -e --arg c "$1" 'any(.taken[]?; . == $c)' "$R/.git/conveyor-engine.json" >/dev/null; } # <commit>
