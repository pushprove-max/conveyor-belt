# SPDX-License-Identifier: Apache-2.0
# Sync a kept belt row's step, stepAt, review, and track fields when recordsNow.steps
# advances its step or step time before the next full snapshot rebuild (snapprint(),
# conveyor/commands/snapshot.sh). Track history fields (detail, records, kept, grown,
# files) are preserved until the next full rebuild replaces the track.
| (.belt | arrays) |= map(
    if type == "object" and (.card | type) == "string" and ($r.steps[.card].step | type) == "string"
        and (.step != $r.steps[.card].step or .review != $r.steps[.card].review or ((.stepAt | strings) // "") < $r.steps[.card].at)
    then
      .step as $old
      | $r.steps[.card].step as $st
      | $r.steps[.card].at as $at
      | $r.steps[.card] as $now
      | ($st == "fit" or ($st == "lint" and $now.before != "review")) as $ready
      | (if $ready then (if .testSkipped then 4 else 3 end)
         elif $now.sessionAt != null then $now.sessionAt
         else {build: 0, review: 1, fix: 2, tests: 3, landing: 4}[$st] end) as $idx
      | .step = $st
      | .review = $now.review
      | .stepAt = $at
      | (.track | objects) |= (.since = $at)
      | (.track | objects) |= (
              .label = (if $st == "decision" then "waiting for your decision" elif $st == "lint" then "lint"
                        elif $st == "fit" then "checking that the change still fits main"
                        elif $old == $st then .label else "" end)
              | if (.steps | type) == "array" and (.steps | length) == 6 then
                  if $st == "decision" then
                    .steps |= map(if type == "object" and .state == "now" then .state = "todo" else . end)
                  elif $idx != null then
                    .at = $idx
                    | .steps |= (
                        map(if type == "object" and .state == "now"
                            then del(.ready) | .state = (if $old == "tests" and $st == "fix" then "failed" else "done" end)
                            else . end)
                        | .[$idx] |= (if type == "object" then .state = "now" | if $ready then .ready = true else del(.ready) end else . end)
                        | if $idx == 0 and $now.replyFix then .[0].replyFix = "now"
                          elif .[0].replyFix == "now" then .[0].replyFix = "done" else . end
                        | if $idx == 1 then .[1].n = ($now.review // 0) else . end
                      )
                  else . end
                else . end
            )
    else . end
  )
