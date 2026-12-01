# SPDX-License-Identifier: Apache-2.0
# Sourced by foreman.sh after lib.sh (p_stat, p_date, await_start, foreman): the saved state, $FD/state.md, as the start
# gives it: in the start's own text (context_state, for a start without --state-apart) or in a SessionStart hook of its
# own (state), with the over-cap warning (context_state_warn, CAP) and the old-item note (state_old).
# STATE_LIMIT: the room of the state hook's output, under the 10,000 characters Claude Code keeps of a hook's output.
STATE_LIMIT=9000

# context_state_warn: the warning for a saved state over its cap; nothing for one that fits. A start that swaps the
# state for a Read line keeps it.
context_state_warn() {
  local n
  [ -s "$FD/state.md" ] || return 0
  n=$(p_stat "$FD/state.md" | cut -d' ' -f1)
  [ "$n" -le "$CAP" ] || echo "# WARNING: $FD/state.md is $n bytes, over its $CAP-byte cap: trim it."
}

context_state() {
  local s=$FD/state.md n
  [ -s "$s" ] || return 0
  echo
  echo "# $s (your saved state)"
  n=$(context_state_warn)
  if [ -z "$n" ]; then cat "$s"; return 0; fi
  echo "$n"
  n=$(p_stat "$s" | cut -d' ' -f1)
  # Whole lines up to the cap, then a line naming the file.
  LC_ALL=C awk -v cap=$((CAP - 200)) '{ used += length($0) + 1; if (used > cap) exit; print }' "$s"
  echo "[cut to fit $CAP of $n bytes; Read the rest from $s]"
}

# state (SessionStart, beside start): the Foreman session's saved state, $FD/state.md, as an output of its own, in at
# most STATE_LIMIT bytes: its head line, the over-cap warning (context_state_warn), the old-item note (state_old), then
# the file whole, or cut at a whole line with a line that names the file and says to Read the rest. It waits until
# start has ended (await_start), so it reads the file after the start's archive. Nothing for a missing or empty file,
# and nothing for a session that is not the Foreman.
state() {
  local s=$FD/state.md h w n
  [ -z "$SID" ] || await_start "$SID"
  foreman "$SID" || return 0
  [ -s "$s" ] || return 0
  h="# $s (your saved state)"
  w=$(context_state_warn); [ -z "$w" ] || h+=$'\n'$w
  w=$(state_old "$s"); [ -z "$w" ] || h+=$'\n'$w
  n=$(p_stat "$s" | cut -d' ' -f1)
  printf '%s\n' "$h"
  if [ $(($(printf '%s\n' "$h" | wc -c) + n)) -le "$STATE_LIMIT" ]; then cat "$s"; return 0; fi
  LC_ALL=C awk -v cap=$((STATE_LIMIT - $(printf '%s\n' "$h" | wc -c) - 300)) '{ used += length($0) + 1; if (used > cap) exit; print }' "$s"
  echo "[cut to fit $STATE_LIMIT bytes, $n in the file; Read the rest from $s]"
}

# state_old <file>: one line naming the open items of the state file older than 7 days, by the date at the start of
# the item's line ("- YYYY-MM-DD ..."), each date once, in the file's order; nothing when none is. A line with no such
# date at its start (an indented line, a heading, "- DONE ...") is never counted, nor is an item ending " - DONE",
# which the archive takes. The dates are ET, as the items' times are, and an item 7 days old is not older than 7 days.
state_old() {
  local cut l
  cut=$(TZ=America/New_York p_date "@$(($(date +%s) - 7 * 86400))" +%F) || return 0
  l=$(LC_ALL=C awk -v cut="$cut" '/^- .* - DONE[ \t]*$/ { next }
    /^- [0-9][0-9][0-9][0-9]-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])([ \t:,]|$)/ { d = substr($0, 3, 10)
      if (d < cut) { k++; if (!(d in seen)) { seen[d] = 1; ds = ds (ds == "" ? "" : ", ") d } } }
    END { if (k) printf "%d\t%s", k, ds }' "$1")
  [ -z "$l" ] || printf '# Note: %s open item(s) are older than 7 days: %s\n' "${l%%$'\t'*}" "${l#*$'\t'}"
}
