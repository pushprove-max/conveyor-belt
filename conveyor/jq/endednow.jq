# SPDX-License-Identifier: Apache-2.0
# Apply the build's closing rows after the picks have left the queue. A still-open
# issue off the belt can now have a card reason of its own in open.held.
| (.belt | arrays) |= map(
    if $r.ended[.card] == null then .
    else . + ($r.endBelt[.card] // empty)
      + {waitsOn: null, gaveWay: null, gaveWayFixing: false, review: null, offCap: false,
         model: null, effort: null, live: null, lane: null, beyond: null, acts: []}
    end)
| (.inFlight | arrays) |= map(select($r.ended[.card] == null))
| (.health | objects | .unpushed | arrays) |= (
    map(select($r.ended[.card] == null)) + [$r.unpushed[] | select($r.ended[.card] != null)])
| (.needsYou | objects | .blocked | arrays) |= (
    map(select(.push == true or $r.ended[.card] == null))
    + [$r.blocked[] | select($r.ended[.card] != null) | . + bykept + {fromRecords: true}])
| (.needsYou | objects | .waiting | arrays) |= (
    map(select($r.ended[.card] == null))
    + [$r.waiting[] | select($r.ended[.card] != null) | . + bykept + {fromRecords: true}])
| [.belt[]?.issue] as $busy
| [$r.endHeld[] | select(.issue | IN($busy[]) | not)] as $held
| (.open | objects | select(countins)) |= (
    (.issues, .held, (.umbrellas | arrays)) |= map(select(.issue | IN($r.endClosed[]) | not))
    | .count = (.issues | length)
    | .held = ([.held[] | select(.issue | IN($held[].issue) | not)] + $held)
    | .issues |= map(if .issue | IN($held[].issue) then .countIn = $r.endCounts[.issue | tostring] else . end)
    | .split = tally)
