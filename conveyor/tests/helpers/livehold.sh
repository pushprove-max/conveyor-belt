# SPDX-License-Identifier: Apache-2.0
# Case helper of antigravity.test.sh, codex.test.sh and opencode.test.sh: a session held on a FIFO while its live
# record is read.

# What a live record says once the CLI has begun and before any tool ran. Bug it catches: watch() left the action empty
# until the first tool or answer, so the Board showed Starting, with no clock, while the model worked.
# shellcheck disable=SC2034 # read by the test files that source this
LIVETHINKS='.action == "thinking" and (.actionAt | fromdate | type) == "number"'

# The seconds a stub session holds for the case. Bug it catches: at a fixed 120 s, a stub on a busy machine went on
# before wait_until, whose ceiling grows with the load (lib.sh), had seen the record. It is 30 s over that ceiling, as a
# hold can begin before its wait does. Exported: the stub, a program the engine starts, reads it.
export LIVEHOLD=$((WAIT_CEILING + 30))

# livehold <FIFO> <jq condition>: waits until the case's one live record meets the condition, then lets go of the stub
# session that reads a line from the FIFO, met or not. Returns 1, with the last record printed, when it never did.
# The write waits for the stub to open the FIFO; the time limit ends it when the stub never does.
livehold() {
  local rc=0
  wait_until "jq -e '$2' '$T/$CASE'/cards/*.live" "cat '$T/$CASE'/cards/*.live" || rc=1
  timeout "$(loadlimit 30)" bash -c 'echo go > "$1"' _ "$1" || rc=1
  return $rc
}
