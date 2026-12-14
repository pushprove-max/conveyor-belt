# SPDX-License-Identifier: Apache-2.0
# The one rebuild of a card whose build changed nothing and said ALREADY-DONE, after the reviewer says main does not
# do what the issue asks (nochange(), lib/followups.sh). Sourced by lib/followups.sh.
# What the rebuild is told, after the rest of its brief; the reviewer's findings follow it.
# shellcheck disable=SC2034 # used by cardbuild() in lib/card.sh
ADFIX='# Main does not do all that the issue asks
Your last session changed nothing and ended with an ALREADY-DONE line. A reviewer checked that line against main, and
says main does not do what the issue asks. This worktree is main as it stands. Make the change the issue asks for: fix
each finding below, and add each test or check the issue asks for that main does not have. Change nothing only if
each finding is wrong, and then end with an ALREADY-DONE line that says why: a second NO-GO blocks the card.'
# The start of the reason of a block after the rebuild (nochange(), lib/followups.sh), in place of "the session". A
# repeat note counts reasons by their start (repeats.sh repeatsig()), and the blocks of a first NO-GO that the engine
# wrote before the rebuild existed must not count with it. Bug (#2805): those old blocks made a repeat note.
# shellcheck disable=SC2034 # read in lib/followups.sh
ADWHO="the second session, told the reviewer's findings,"
# Bug (issue 2727): a build session said ALREADY-DONE, the reviewer said main does not do what the issue asks, and the
# card blocked at once, with no fix round, though a session told the findings could make the change. What must stay
# true: a change reaches review only through the build step's checks (cardbuild(), lib/card.sh: a bug card's proof,
# the speed and run proofs, the mutation session, checked()). So the first such NO-GO of a card, when it has a finding
# (one with none blocks the card in nochange(), as a change's review blocks it), runs that build step
# again, its brief told the findings (adfix, card()'s, which cardbuild() adds to the brief and nochange() reads so no
# second NO-GO comes here), on main, from no kept work (mode). A change it makes goes to the card's review loop
# (go=next, card()); one that changes nothing goes there too, to nochange() again, which reads the new reply and keeps
# the new error output. A build step that blocks or closes the card leaves go=end, as card() set it.
alreadyfix() { # <worktree>
  adfix=$(grep -Ev "$NOTFINDING" "$1.review") mode=''
  local r; cardbuild; r=$?
  [ -n "$go" ] || go=next
  return $r
}
