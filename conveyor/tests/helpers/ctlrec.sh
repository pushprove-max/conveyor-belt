# SPDX-License-Identifier: Apache-2.0
# Case helpers for the case files that read the control record after an action, or set it: each file that uses one
# sources this file.

# The locked lane case asks for all kinds an open lane takes, including those absent from the queue.
lanejq() { # <control record> <held lanes> <queued kinds or null>
  PYTHONPATH="$SRC" python3 -S -c '
import json, sys
from pylib.snapshot.upnext import assignments, lanes
ctl, held, queued, kinds, cap, maximum = map(json.loads, sys.argv[1:])
slots = lanes(ctl, cap, maximum)
free = [names for n, names in enumerate(slots, 1) if n not in held]
of = assignments(ctl, slots, held, (queued or []) + [None])
other = of.pop(None, None)
take = [k for k in kinds if k in of or other]
print(json.dumps(dict(of={k: of.get(k, other) for k in take}, take=take, narrow=any(free or slots))))
' "$1" "$2" "$3" "$LANEKINDS" "$CAP0" "$LANESMAX"
}

# `control <action>`, then the record as it now stands (`control`, no action): an action prints only its one line. A
# refused action keeps its exit code and stderr, and no record is read.
ctlrec() { # <action> [arguments]
  loop control "$@" >/dev/null || return; loop control
}
# ctlset <jq filter>: the control record with the filter applied, written in place of the one a case set up.
ctlset() { jq -c "$1" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"; }

# Only the first build waits for the operator. The fix must read the new seats without another edit.
ctlbuild() { # <jq filter> [turns before the edit]
  local evp
  ev_pipe building && mkfifo "$STUB/updated" && mv "$STUB/build" "$STUB/normal" || fail "cannot set up the build barrier"
  printf 'exec 8<> "$STUB/updated" 9<> %q || exit 1\necho building >&9 && read -r -t 120 -u 8 || exit 1\n' "$evp" > "$STUB/build" &&
    cat "$STUB/normal" >> "$STUB/build" || fail "cannot prepare the build stub"
  (
    ev_wait building || fail "the build did not start"
    # The cap can only be checked while the first card still holds its slot.
    [ -z "${2:-}" ] || turns "$2"
    ctlset "$1"
    mv "$STUB/normal" "$STUB/build" && echo updated 1<> "$STUB/updated"
  ) &
}
