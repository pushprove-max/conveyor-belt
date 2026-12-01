# SPDX-License-Identifier: Apache-2.0
# Case helpers from slots.test.sh that other case files use too: each file that uses one sources this file.

# A pool of the case's own, of <n> slots: the host file's testSlots, in a folder no other case shares (testSlotsDir).
slotpool() { # <n>
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": $1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
}
