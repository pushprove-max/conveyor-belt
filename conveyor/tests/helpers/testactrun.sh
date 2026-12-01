# SPDX-License-Identifier: Apache-2.0
# Case helpers from testactrun.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/wait.sh"

# The setup of a run by hand (testaction run, issue 517): tasetup's main, and a pool of the case's own of one slot
# ($T/$CASE/slots, the host file's testSlotsDir, written before setup), so the slot the run takes can be seen. The
# test command keeps the list it is given ($STUB/tr-list), its own pid ($STUB/tr-pid) and whether slot 1 is held
# while it runs ($STUB/tr-held); writes its words; times tests/x.test.sh in its log at 3.5 s and 2.25 CPU s; waits
# for $STUB/tr-go; and exits with $STUB/tr-rc, 0 when there is none.
trsetup() {
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not written"
  tasetup
  wait_fn > "$STUB/test-cmd"; cat >> "$STUB/test-cmd" <<'EOF'
cat "$CONVEYOR_TEST_RERUN" > "$STUB/tr-list"; echo $$ > "$STUB/tr-pid"
if flock -n "$STUB/../slots/1" true; then echo free; else echo held; fi > "$STUB/tr-held"
echo "running tests/x.test.sh"
printf 'TESTRUN sec\ttests/x.test.sh\t3.5\t2.25\n' > "$CONVEYOR_TEST_LOG/r.log"
wait_poll [ -e "$STUB/tr-go" ]
exit "$(cat "$STUB/tr-rc" 2>/dev/null || echo 0)"
EOF
}
trfree() { flock -n "$T/$CASE/slots/1" true; } # the pool's one slot is free
