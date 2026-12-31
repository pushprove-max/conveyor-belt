# SPDX-License-Identifier: Apache-2.0
# What a session or a review is told when a card's change no longer applies to main: a landing conflict (REBASE), main
# moved before a review or landing (CAUGHT), and the one review of a port (PORTREVIEW) or of a three-way merge
# (MERGEREVIEW). Sourced by lib/prompts.sh, so each caller that loads the prompts loads these too.

# What the session that rebuilds a card after a landing conflict is told, after the brief; the conflict message and
# the path of the card's patch follow it (the path, never the patch: a prompt must not grow with the diff).
# shellcheck disable=SC2034 # used in lib/card.sh
REBASE='# Landing conflict: apply the same change on top of main as it is now
The change this card made for the issue above passed review, but it no longer applies to main: another change
landed first. This worktree has been reset to main as it stands and does not hold the card'"'"'s change. Apply the same
change, the card'"'"'s own patch, on top of main as it is now. The patch is the file named below: read it there, in
parts if it is large (`git apply --3way <file>` applies what still fits). Resolve the conflict and change nothing
else: keep what main has gained, and add nothing the patch does not hold.'
# What the session that brings a card's change onto main as it is now is told before a review or landing,
# after the brief; the path of the card's patch follows it.
# shellcheck disable=SC2034 # used in lib/claim.sh
CAUGHT='# Main moved: apply the same change on top of main as it is now
Main has moved on since this card'"'"'s change was made (another card in flight may have landed a change to the same
files), and the card'"'"'s change no longer applies to it. This worktree has been reset to main as it stands and does
not hold the card'"'"'s change. Apply the same change, the card'"'"'s own patch, on top of main as it is now. The patch
is the file named below: read it there, in parts if it is large (`git apply --3way <file>` applies what still fits).
Resolve the conflict and change nothing else: keep what main has gained, and add nothing the patch does not hold.'
# What the one review of a port is told, after REVIEW: the kept patch finished its review loop on the blocked
# card, and it did not land for one of three reasons that resumeplan() (lib/card.sh) accepts: a landing conflict, the
# stop for the owner's yes (yeskept(): yk), or a block that the owner or review-land gave back (rland). So only what the port
# changed is reviewed again. The path of the file
# that holds that difference follows it (the path, never the difference: a prompt must not grow with the diff).
# shellcheck disable=SC2034 # used in lib/card.sh
PORTREVIEW='# This review is of a port alone
The change below finished its review loop on this card or an earlier card of this issue. It did not land because of a
landing conflict, a stop for the owner'"'"'s yes, or a block that the owner or review-land gave back, and main has moved on since. Conveyor has since brought that change onto main as it is now. Review the port alone: a
conflict resolved wrongly, a part of the change lost, something added that the change did not hold, or a change main
made undone. Do not review the rest of the change again: it was reviewed. The difference between the kept patch and
the staged change, line for line (- is the kept patch, + the staged change), is the file named below. Its hunk
headers are kept: a changed header is main moving the lines, or the port changing another place than the patch did.
An empty file means the staged change is the kept patch exactly.'
# What each review of a card that the owner ordered to land is told after PORTREVIEW or MERGEREVIEW: ownerseen()
# (lib/cardreview.sh) adds the path of the kept patch and the accepted findings, and ownerfindings() reads the marks.
# shellcheck disable=SC2034 # used in lib/cardreview.sh
OWNERREVIEW='## The owner ordered this change to land
The owner ordered the kept patch to land with its open findings. Conveyor files them as follow-ups once it lands.
Only what the merge onto main changed, dropped or broke against the kept patch is a finding of this review. A finding
with the same subject as an accepted one below is that finding, also when its line, its words or its proof differ:
do not raise it again, or give its number after the level mark (`[P1] [A1] <file:line> ...`). Put `[kept]` there on
any other finding that is true of the kept patch without the merge. Either mark can stand beside a kind mark. A
finding with neither mark says that the merge is the cause, and a session fixes it: its proof names what the merge
changed, dropped or broke.'
# What a fix session of such a card is told after the findings; the path of the kept patch follows it.
# shellcheck disable=SC2034 # used in lib/card.sh
OWNERFIX='# The owner ordered this change to land as it is
The findings above are about the merge onto main. Fix only them, and bring back what the kept patch holds. Do not fix
the findings carried over from the blocked card: Conveyor files them as follow-ups once this card lands. The kept
patch is the file'
# shellcheck disable=SC2034 # used in lib/card.sh: the one review of a kept patch that git, not a session, merged three ways onto main (mode merge, resumeplan()), in place of PORTREVIEW; the path of the difference follows it
MERGEREVIEW='# This review is of a three-way merge alone
The change below was reviewed on an earlier card of this issue, which kept it as a patch when it stopped. Main has moved on since, and the patch no longer applied to it line for line. Git merged the patch three ways onto main as it is now, with no conflict; no session changed it. Main changed lines near the patch, and a merge with no conflict can still be wrong.
Review the merge alone: a line placed in the wrong context, a part of the change lost, something added that the change did not hold, a change main made undone, or a change of main that the patch now breaks. Do not review the rest of the change again: it was reviewed.
The difference between the kept patch and the staged change, line for line (- is the kept patch, + the staged change), is the file named below. Its hunk headers are kept: a changed header is main moving the lines. An empty file means the staged change is the kept patch exactly.'
