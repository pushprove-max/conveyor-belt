# SPDX-License-Identifier: Apache-2.0
# The loop owns the answer in its private records directory. A previous loop's
# worker can still hold the project lock, but cannot publish to this loop.
ovlahead() {
  local preview=1 TURNOWN='' othercards=''
  : "$TURNOWN" "$othercards" # pickrequest reads these in the worker.
  # Leave lane reservations out of the forecast. The real pick must select the same batch.
  {
    flock -n 7 || return 0
    ovlbatch "$1" "" "$2" 1 || echo "conveyor: the early same-file check failed" >&2
  } 7>>"$OVLLOG.lock"
}

# Keep the full texts, including the part beyond the model's prompt limit.
ovlinputs() {
  local control
  control=$(p_sha256 <<<"$4") || return 1
  # A new loop gets a fresh file. Within this loop samecode can move RAN without changing the check.
  jq -cn --arg version "$OVERLAP" --arg control "$control" --argjson q "$1" --argjson qc "$5" \
    --slurpfile open <(printf '%s' "$3") --slurpfile entries <(printf '%s' "${pickentries:-[]}") \
    --slurpfile running <(printf '%s' "${active:?}") --slurpfile past <(printf '%s' "$7") '
    INDEX($open[0][]; .number) as $i | INDEX($entries[0][]; .id) as $e | $past[0].parents as $p |
    def text($id): {title, body, parent: $p[$id]};
    {version: $version, control: $control, history: $past[0].history,
     queue: ([$q[] | tostring as $n | $i[$n] | text("#"+$n) + {id:("#"+$n)}] +
             [$qc[] as $id | $e[$id] | text($id) + {id:$id}]),
     running: [$running[0][] | . as $r | . + (if .issue != 0 then
       (.issue | tostring) as $n | $i[$n] | text("#"+$n)
       else (first($entries[0][] | select(.card == $r.card or (.id == $r.entry and $r.entry != null))) // $r)
         | text($r.card) end)]}'
}

ovlmatch() {
  local changes sha paths
  changes=$(jq -er --slurpfile old <(printf '%s' "$saved") '
    $old[0] as $o |
    if ($old | length) != 1 or ($o.args | length) != 11 or ($o.answer | type) != "string" then "unreadable answer"
    elif .version != $o.version then "check changed"
    elif .control != $o.control then "control changed"
    elif .queue != $o.queue then "queue or text changed"
    elif (.running - $o.running) != [] then "running cards changed"
    elif .running != $o.running and ($o.answer != "NONE" or ($o.args[5] | fromjson | any(.verdicts[]; .verdict != "none")))
      then "card left the comparison"
    else (.history - $o.history) as $new |
      if any($new[]; .kind != "landed" or (.sha | test("^[0-9a-f]{40,64}$") | not))
        then "finished work changed"
      elif $new == [] and .history != $o.history then "finished work changed"
      else "used", $new[].sha end
    end' <<<"$inputs") || { OVLAHEAD='unreadable answer'; return 1; }
  OVLAHEAD=${changes%%$'\n'*}
  [ "$OVLAHEAD" = used ] || return 1
  [ "$changes" != used ] || return 0
  while read -r sha; do
    paths=$(set -o pipefail
      git -C "$MAIN" diff-tree --no-commit-id --root -m -r --name-only --no-renames -z "$sha" |
        jq -Rs 'split("\u0000") | map(select(length > 0))') || { OVLAHEAD='cannot read landed files'; return 1; }
    jq -e --slurpfile files <(printf '%s' "$paths") '
      [.queue[] | .title, .body | strings] | join("\n") as $text |
      all($files[0][]; split("/")[-1] as $name | $text | contains($name) | not)' <<<"$inputs" >/dev/null ||
      { OVLAHEAD='landing touched a named file'; return 1; }
  done <<<"${changes#*$'\n'}"
}

ovlquestion() {
  local inputs saved
  OVLAHEAD='no early answer'
  if [ -n "${preview:-}" ] || [ -f "${ovlfile:-}" ]; then
    # Read once: a worker can replace the file during validation.
    if ! inputs=$(ovlinputs "$@"); then
      OVLAHEAD='cannot read early check inputs'
      echo "conveyor: $OVLAHEAD" >&2
      [ -z "${preview:-}" ] || return 1
    elif [ -f "$ovlfile" ]; then
      OVLAHEAD='unreadable answer'
      if saved=$(<"$ovlfile") && ovlmatch; then
        [ -z "${preview:-}" ] || return 0
        if OVLANS=$(jq -er '.answer | select(length > 0)' <<<"$saved"); then
          mapfile -d '' -t OVLARGS < <(jq -j '.args[] | ., "\u0000"' <<<"$saved")
          [ "${#OVLARGS[@]}" = 11 ] && return 0
        fi
        OVLAHEAD='unreadable answer'
      fi
    fi
  fi
  overlapcall "$@" || return 1
  [ -n "${preview:-}" ] || return 0
  printf '%s\0' "${OVLARGS[@]}" | jq -Rsc --slurpfile inputs <(printf '%s' "$inputs") --arg answer "$OVLANS" '
    $inputs[0] + {answer:$answer, args:(split("\u0000")[:-1])}' > "$ovlfile.new" &&
    mv -f "$ovlfile.new" "$ovlfile"
}
