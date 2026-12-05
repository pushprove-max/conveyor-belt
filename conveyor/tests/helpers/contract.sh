# SPDX-License-Identifier: Apache-2.0
# Case helpers of the persisted-contract check (contractgate.test.sh, contractwaive.test.sh): each file that uses one
# sources this file.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

# Main ($R, setup with <issues json>) holds a persisted-contract writer, src/repositories/widget-repository.ts, with a
# reader and a writer export, pushed. Its pre-push hook runs the check on each pushed ref from the installed Conveyor
# (this engine's .claude/hooks/adversarial-review-gate.sh, or <checker>): main holds no copy of it, as in a project that
# loads it so. As such a hook does, it starts the range at the checker's base for the push (--base-only <local commit>
# <remote commit>), or at the remote commit when the checker gives none. <checker> 0 leaves the hook out.
contractmain() { # <issues json> [<checker>]
  setup "$1"
  mkdir -p "$R/src/repositories" && printf '%s\n' 'export function readWidget(id) {' '  return id;' '}' 'export function saveWidget(id) {' '  return id;' '}' > "$R/src/repositories/widget-repository.ts" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'the writer' && git -C "$R" push -q origin main || fail "main's writer"
  [ "${2:-}" = 0 ] && return
  printf '%s\n' '#!/usr/bin/env bash' 'z=0000000000000000000000000000000000000000' "c='${2:-$SRC/../.claude/hooks/adversarial-review-gate.sh}'" \
    "while read -r _ l _ r; do [ \"\$r\" = \"\$z\" ] && continue; b=\$(bash \"\$c\" --base-only \"\$l\" \"\$r\" 2>/dev/null < /dev/null); bash \"\$c\" --contract-range \"\${b:-\$r}\" \"\$l\" < /dev/null || exit 1; done" \
    > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "main's pre-push hook"
}
# Card #7's sessions: its build runs <build>; a contract fix session (CONTRACTFIX's heading in its brief) keeps its
# brief from that heading on in $STUB/fixbrief (not the findings an earlier round carried) and its BLOCKED line in
# $STUB/fixed, then runs <fix> (default: it changes a.txt only, so the check refuses the change again). Its reviews
# are GO. card() runs the card to its landing or block.
contractcard() { # <build> [<fix>]
  contractmain "[$(issue 7 2026-01-01)]"
  printf '%s\n' "if grep -q '^# Persisted-contract check' \"\$STUB/brief\"; then sed -n '/^# Persisted-contract check/,\$p' \"\$STUB/brief\" > \"\$STUB/fixbrief\"; grep -m 1 'BLOCKED:' \"\$STUB/fixbrief\" >> \"\$STUB/fixed\"; ${2:-echo fixed >> a.txt}; else $1; fi" > "$STUB/build"
  for i in 1 2 3 4 5 6; do echo "$GO" > "$STUB/review.$i"; done
  rulecard 7
}
