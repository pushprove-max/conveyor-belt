# SPDX-License-Identifier: Apache-2.0
# Helpers of recwriters.test.sh (moved here so recwriters.test.sh stays well under the 600-line test file limit).

# Minimal watch feed for snapshot/health calls that do not test GitHub polling.
snapfeed() { # <folder> [<issues file>]
  mkdir -p "$1" && { [ -n "${2:-}" ] && cp "$2" "$1/issues" || echo '[]' > "$1/issues"; } \
    && echo '{}' > "$1/labelled" && echo true > "$1/gh" && : > "$1/ghwhy" && echo true > "$1/ghreach" # stub: watch feed sign-in status file, not a gh CLI stub
}

# flock wrapper signaling FLOCK_AT once right before exec'ing real flock on descriptor FLOCK_FD (or any numeric
# descriptor when FLOCK_FD is '*') of file FLOCK_OF, checking the open descriptor against FLOCK_OF with portable.sh
# p_fdis(). When FLOCK_GO is set, waits for a line on that pipe before exec'ing real flock.
mkflock() { # <bin folder>
  [ -x "$1/flock" ] && return 0
  mkdir -p "$1" && printf '%s\n' \
    '#!/usr/bin/env bash' \
    'if [ -n "${FLOCK_FD:-}" ] && [[ ${1:-} =~ ^[0-9]+$ ]] && { [ "$FLOCK_FD" = "*" ] || [ "$1" = "$FLOCK_FD" ]; } && [ -n "${FLOCK_AT:-}" ] && [ -n "${FLOCK_OF:-}" ] && [ ! -e "$FLOCK_AT.once" ]; then' \
    "  . $(printf %q "$SRC/lib/portable.sh")" \
    '  if p_fdis "$1" "$FLOCK_OF" && mkdir "$FLOCK_AT.once" 2>/dev/null; then' \
    '    printf "at\n" 1<> "$FLOCK_AT"' \
    '    if [ -n "${FLOCK_GO:-}" ]; then exec {gfd}<> "$FLOCK_GO" && read -r -t 30 _ <&"$gfd" && exec {gfd}<&-; fi' \
    '  fi' \
    'fi' \
    "exec $(printf %q "$(command -v flock)") \"\$@\"" > "$1/flock" && chmod +x "$1/flock"
}

# Holds flock 9 on <lock file>, signals held, waits for go (HL_GO), then runs [action] under the lock.
holdlock() { # <lock file> [action]
  local evp held
  ev_open held && held=$evp && ev_pipe go && HL_GO=$evp || fail "the lock holder's event pipes"
  ( flock 9 && exec 3<> "$HL_GO" && echo held > "$held" && read -r -t 120 _ <&3 && eval "${2:-:}" ) 9>>"$1" &
  ev_wait held || { printf 'go\n' 1<> "$HL_GO"; wait; fail "the other process never took the lock on $1"; }
}

# Runs `loop check` with mkflock signaling <pipe name> right before flock <fd> on <file>; output in <prefix>.out/.rc.
checkwait() { # <pipe name> <fd> <file> <prefix> <go pipe> [allow-exit]
  local d=$T/$CASE evp at
  mkflock "$d/bin" && ev_open "$1" && at=$evp || fail "the test's wrappers"
  (PATH=$d/bin:$PATH FLOCK_FD=$2 FLOCK_AT=$at FLOCK_OF=$3 loop check > "$4.out" 2>&1; echo $? > "$4.rc"; ev_signal "$1") &
  ev_wait "$1" && { [ -n "${6:-}" ] || [ ! -s "$4.rc" ]; } \
    || { printf 'go\n' 1<> "$5"; wait; fail "the check never waited for the lock on $3: $(cat "$4.out")"; }
}

# qmoved: the records of c0-5 (blocked, for moveout()) and c0-6 (closed, for the archive run), a set-aside record of
# each, and the movers started; with the lock taken, held is signaled, and they move once go is signaled.
qmoved() {
  local r5 r6 evp
  export CONVEYOR_STDB_DIRECT=1 # the movers read state.db on disk, as the waiting put-back does
  setup '[]'
  r5=$(qrec 5); r6=$(qrec 6)
  printf '%s\n' "${r5/T05/T04}" "$(sed 's/T05/T07/; s/picked/blocked/' <<<"$r5")" "${r6/T06/T04}" "$(sed 's/T06/T07/; s/picked/closed/' <<<"$r6")" > "$ST/cards.jsonl"
  jq -cn --arg a "${r5/picked/deps}" --arg b "${r6/picked/deps}" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $a},
    {line: 3, field: "rerun", time: "2026-11-02T00:00:00Z", record: $b}' > "$ST/quarantined.jsonl"
  ev_open held && export QM_HELD=$evp && ev_pipe go && export QM_GO=$evp || fail "the movers' event pipes"
  ( fx_load 'ARCHIVE_DAYS=0; eval "real_$(declare -f archwrite)"
      archwrite() { local gfd; exec {gfd}<> "$QM_GO" && echo held > "$QM_HELD" && read -r -t 120 _ <&"$gfd"; exec {gfd}<&-
        real_archwrite "$@" && moveout ".card == \$c" --arg c c0-5; }; archiverun'
    echo $? > "$T/$CASE/movers.rc"; ev_signal held ) > "$T/$CASE/movers.out" 2>&1 &
  ev_wait held && [ ! -s "$T/$CASE/movers.rc" ] \
    || { printf 'go\n' 1<> "$QM_GO"; wait; fail "the archive run never took the records' lock: $(cat "$T/$CASE/movers.out")"; }
}

# Each record is where its card's lines went (c0-6 before its later closed line), put there by the waiting put-back
# (its output, <file>, names both), none in the card records, and none set aside.
qmovedok() { # <file>
  grep -qF "card c0-5 passes the record check now; it is back with the card's lines in $ST/retried.jsonl" "$1" \
    && grep -qF "card c0-6 passes the record check now; it is back with the card's lines in $ST/archive/cards-2026-11.jsonl.gz" "$1" \
    || fail "the waiting put-back did not put back both records where their cards' lines moved: $(cat "$1")"
  [ ! -s "$ST/cards.jsonl" ] || fail "the put-back wrote records of cards whose lines moved while it waited for the lock into the card records: $(cat "$ST/cards.jsonl")"
  [ "$(jq -c '[.card, .step]' "$ST/retried.jsonl" | tr '\n' ' ')" = '["c0-5","picked"] ["c0-5","deps"] ["c0-5","blocked"] ' ] \
    || fail "c0-5's record is not in the retried file, where moveout() moved its lines while the put-back waited: $(cat "$ST/retried.jsonl"); movers: $(cat "$T/$CASE/movers.out")"
  [ "$(gzip -dc "$ST/archive/cards-2026-11.jsonl.gz" | jq -c '[.card, .step]' | tr '\n' ' ')" = '["c0-6","picked"] ["c0-6","deps"] ["c0-6","closed"] ' ] \
    || fail "c0-6's record is not in the archive file, where the archive run moved its lines while the put-back waited: $(gzip -dc "$ST/archive/cards-2026-11.jsonl.gz" 2>&1); movers: $(cat "$T/$CASE/movers.out")"
  [ ! -e "$ST/quarantined.jsonl" ] || fail "records put back are still set aside: $(cat "$ST/quarantined.jsonl")"
}
