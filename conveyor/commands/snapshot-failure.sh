# SPDX-License-Identifier: Apache-2.0
# A build that fails is recorded in SNAPFAIL, one line {since, error}: since, when the kept snapshot's build began
# (KEPT's time, as snapshotAt gives it; null with no kept snapshot), and error, the first line the build wrote to
# stderr that is not blank and is no notice (KEPT.err, snapkeep; none: that the build exited <rc> with no message).
# The notices are pylib.snapshot's, which it gives on stderr, where the bash build gives them on SNAPSAY: that it is
# reading the original records while summaries rebuild, a set-aside record put back (qnote(),
# records.py), and the history not written (snaptail.py). A bad record line set aside (quarantine(), lib/views.sh, and
# records.py) is a notice of both builds, on stderr. snapprint gives it
# as snapshotFailed while it is newer than KEPT, so the Board and `foreman status` say why the snapshot they show is
# old (#2609: every build failed for an hour, and the Board showed the belt paused, as the last good snapshot said).
# A build that is kept removes it. Written whole and renamed into place: a reader never reads half a line.
SNAPFAIL=$KEPT.failed
snapfailed() { # <rc>
  local l e='' k since=''
  { while IFS= read -r l; do
      case $l in *[![:space:]]*) ;; *) continue ;; esac
      case $l in 'conveyor: card summaries are rebuilding, reading the original records' \
        | 'conveyor: a set-aside record of card '* | 'conveyor: '*' is not a whole record of a known step (the check refused '*'); it is set aside in '* \
        | 'conveyor: cannot write '*'; the history the Board reads is the last one written' \
        | 'snaptimes '*) continue ;; esac
      e=$l; break
    done < "$KEPT.err"; } 2>/dev/null
  [ -n "$e" ] || e="the snapshot build exited $1 with no error message"
  SNAPWHY=$e
  [ ! -s "$KEPT" ] || { read -r k _ < <(p_mtimes "$KEPT") && since=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${k%%[.,]*}"); }
  jq -nc --arg s "$since" --arg e "$e" '{since: (if $s == "" then null else $s end), error: $e}' > "$SNAPFAIL.new" \
    && mv -f "$SNAPFAIL.new" "$SNAPFAIL" || rm -f "$SNAPFAIL.new"
}
