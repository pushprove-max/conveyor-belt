#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The rule Auto-file self-heals batches (rules.healbatch): the loop files the self-heals entries of the self-heals list
# as Self-heals batch cards. Sourced by lib/heals.sh, whose healsbatch() files each card and whose healssweepopen()
# finds an open one.

# The loop's self-heals batches (dispatchpick(), lib/runwake.sh: after healsharmbatch(), lib/healsharmbatch.sh; at
# most once a minute except at bounded exit: HEALSSELFED, apart from the harm batches' timer), only while the control
# record's rules.healbatch is true (`control rules healbatch=on`; false at first and in a record with no such key): for
# each area of the self-heals list with an open entry that harmentry does not accept (no batch card holds it; the harm
# entries stay with healsharmbatch()) and no open card that holds such an entry of that area (healssweepopen() on the
# self-heals list, with self), one Self-heals batch card of up to healsbatchmax() (lib/heals.sh) such entries, of one
# kind (cleanup or not), the kind whose entry leaves first offered first and in list order within each kind
# (healsbatch() --queue: released at once). The area's entries are offered that many at a time, and a part whose
# entries all wait for their card (exit 2) gives way to the next. Prints what it filed; a card that could not be filed
# is said on stderr, and a later check tries again. Exit 0 when it filed a card, else 1: a new card wakes the loop.
HEALSSELFED=-1000000
healsselfbatch() {
  [ -s "$SELFHEALS" ] && { [ "${1:-}" = final ] || [ $((SECONDS - HEALSSELFED)) -ge 60 ]; } || return 1
  HEALSSELFED=$SECONDS
  [ "$(ctl 2>/dev/null | jq -r '.rules.healbatch' 2>/dev/null)" = true ] || return 1 # the rule is off, or the record cannot be read: no card
  healsbatchareas 'Self-heals batch' 'harmentry | not' self # the filing it shares with healsharmbatch()
}
