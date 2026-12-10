# SPDX-License-Identifier: Apache-2.0
# Case helpers for the case files that read the control record after an action, or set it: each file that uses one
# sources this file.

# `control <action>`, then the record as it now stands (`control`, no action): an action prints only its one line. A
# refused action keeps its exit code and stderr, and no record is read.
ctlrec() { # <action> [arguments]
  loop control "$@" >/dev/null || return; loop control
}
# ctlset <jq filter>: the control record with the filter applied, written in place of the one a case set up.
ctlset() { jq -c "$1" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"; }
