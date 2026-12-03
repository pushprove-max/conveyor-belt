# SPDX-License-Identifier: Apache-2.0
# Case helpers of stall.test.sh and waitsaid.test.sh: a shell that loses the exit status of a step.

# The wait() a case defines in the engine's shell (its commands, fx_in()) to lose the exit status of the step whose pid
# is $bp (session1()'s builder, or the case's own step), as bash does: `wait -n` reaps the step and says nothing of it,
# and a `wait` for that pid prints bash's message and gives 127 ($STUB/waitlost marks that it did). A wait before $bp
# is set (session1()'s local bp, under set -u) is bash's own.
# shellcheck disable=SC2016,SC2034 # engine commands, expanded in the engine's shell; read by the case files that source this file
LOSTWAITDEF='wait() { case " $* " in *" ${bp:-} "*) [ -n "${bp:-}" ] || { builtin wait "$@"; return; } ;; *) builtin wait "$@"; return ;; esac
  if [ "$1" = -n ]; then builtin wait "$@"; [ "$who" != "$bp" ] || who=""; return 0; fi
  : > "$STUB/waitlost"; echo "bash: wait: pid $1 is not a child of this shell" >&2; return 127; }'
# The same for a step its engine caller starts itself (codexreview(), testonce()), its pid not the case's: with no $bp,
# the step is the first that watch() waits for (`wait -n -p who <pid> <timer>`).
# shellcheck disable=SC2016 # engine commands, expanded in the engine's shell
LOSTWAITFIRST="$LOSTWAITDEF"'
  eval "lostwait_$(declare -f wait)"; wait() { [ -n "${bp:-}" ] || [ "${1:-} ${2:-} ${3:-}" != "-n -p who" ] || bp=$4; lostwait_wait "$@"; }'
