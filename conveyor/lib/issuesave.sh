# SPDX-License-Identifier: Apache-2.0
# Under ISSUES.lock, include pending retries for holds and dependencies. Only picks use the bare queue.
issueslist() {
  local pending=/dev/null
  [ ! -s "$ISSUES.retry" ] || pending=$ISSUES.retry
  jq -cse --slurpfile pending "$pending" 'select(length == 1) | .[0] | arrays
    | . + ([$pending[].issue | objects] | unique_by(.number))' "$ISSUES"
}
issuesopen() { flock -s 6 && issueslist; } 6>>"$ISSUES.lock"

issueswithout() { jq -c --argjson s "$1" 'map(select(.number | IN($s[]) | not))'; } # <issue numbers>
issuesdrop() ( # <issue numbers> [retry]
  flock 6 || return 1
  # Keep an open issue for dependencies and control adoption. Only the pick must skip it.
  if [ "${2:-}" = retry ]; then
    local saved=/dev/null
    [ ! -e "$ISSUES" ] || saved=$ISSUES
    jq -cn --argjson at "${EPOCHREALTIME//[!0-9]/}" --argjson ids "$1" --slurpfile list "$saved" '
      $ids[] as $n | {at: $at, number: $n, issue: (first($list[][] | select(.number == $n)) // null)}' >> "$ISSUES.retry" || return 1
  fi
  [ -s "$ISSUES" ] || return 0
  issueswithout "$1" < "$ISSUES" > "$ISSUES.new" &&
    touch -r "$ISSUES" "$ISSUES.new" && mv -f "$ISSUES.new" "$ISSUES"
) 6>>"$ISSUES.lock"

# The sole reader consumes retries under the same lock as issuesdrop. A later read can use the edited text.
issuesave() ( # <read start time> and i from asked
  local skip
  flock 6 || return 1
  if [ -s "$ISSUES.retry" ]; then
    jq -cn --argjson began "$1" --slurpfile pending "$ISSUES.retry" '
      input | INDEX(.number) as $open | $pending[] | select(.at >= $began)
      | .issue = ($open[.number | tostring] // .issue)' <<<"$i" > "$ISSUES.retry.new" &&
      skip=$(jq -cs 'map(.number)' "$ISSUES.retry.new") &&
      i=$(issueswithout "$skip" <<<"$i") || return 1
  fi
  printf '%s\n' "$i" > "$ISSUES.new" && touch -r "$ISSUES.seen.new" "$ISSUES.new" &&
    mv -f "$ISSUES.new" "$ISSUES" && mv -f "$ISSUES.seen.new" "$ISSUES.seen" || return 1
  if [ -s "$ISSUES.retry" ]; then
    mv -f "$ISSUES.retry.new" "$ISSUES.retry" || return 1
  fi
  printf '%s\n' "$i"
) 6>>"$ISSUES.lock"
