# SPDX-License-Identifier: Apache-2.0
# A case helper for the case files that read the control record after an action: each file that uses it sources
# this file.

# `control <action>`, then the record as it now stands (`control`, no action): an action prints only its one line. A
# refused action keeps its exit code and stderr, and no record is read.
ctlrec() { # <action> [arguments]
  loop control "$@" >/dev/null || return; loop control
}
