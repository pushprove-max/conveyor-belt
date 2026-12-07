# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaseboard.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/release.sh"

# relwait <what> <jq test>: waits up to 60 s for the test to hold of $RUN (the release's record), failing with <what>.
relwait() {
  local i
  for ((i = 0; i < 600; i++)); do jq -e "$2" "$RUN" > /dev/null 2>&1 && return; sleep 0.1; done
  fail "$1: $(cat "$RUN" 2>&1)"
}
# The Board's Release (release-run): cutsetup, with gh keeping each conveyor/release-suite status it is sent, so release
# takes release-prep's pass, and the suite counting its whole runs in $STUB/runs (not a red run's failed case run alone,
# CONVEYOR_TEST_RERUN set: release-prep's judging of it, fulljudge()). With <old.txt>, the release tagged has old.txt
# with that text (cutsetup()).
runsetup() { # <suite command lines> [<old.txt>]
  cutsetup "[ -n \"\${CONVEYOR_TEST_RERUN:-}\" ] || echo run >> \"\$STUB/runs\"; $1" "${2:-}"
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = release ] || [[ " $* " == *" -X POST "* ]]; then printf "%s\n" "$*" >> "$STUB/gh-calls"' \
    '[[ " $* " =~ \ state=([a-z]+)\  ]] && printf "[{\"context\":\"conveyor/release-suite\",\"state\":\"%s\"}]\n" "${BASH_REMATCH[1]}" > "$STUB/statuses" || :' \
    'elif [ "$1 $2" = "repo view" ]; then echo "{\"visibility\": \"$(cat "$STUB/visibility" 2>/dev/null || echo PRIVATE)\"}"' \
    'else cat "$STUB/statuses" 2>/dev/null || echo "[]"; fi' > "$STUB/gh" # stub: the shared gh has no releases or commit statuses; the visibility as the shared gh gives it
  RUN=$T/$CASE/cards/release/run.json
}
# covcmd <command lines>...: the pack's coverageMap a command that notes the folder it runs in ($STUB/cov-at), then
# runs <command lines>, its map cov.jsonl.
covcmd() {
  tune '.coverageMap = {command: ". \"$STUB/cov-cmd\"", file: "cov.jsonl"}'
  printf '%s\n' 'echo "$PWD" >> "$STUB/cov-at"' "$@" > "$STUB/cov-cmd"
}
