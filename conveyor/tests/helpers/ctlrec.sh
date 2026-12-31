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

# Clear the engine's kept control, seat, host-CLI, pack, route and record caches between rows (matching ce_ensure in
# cliexits.test.sh), keeping associative array attributes intact while the engine stays loaded.
ctl_clear() {
  CTL_K=(); HOST_K=(); HOST_R=''; MODELS_K=()
  SEAT_K=''; SEAT_JL_K=''; SEAT_TS_K=''
  READY_H=''; PACK_OK=()
  ROUTES_K=(); CODEX_CAPS_K=()
  declare -gA SEAT_V=() READY_V=() PACK_V=() CODEXMODEL_V=() ASKED_K=() ASKED_V=()
}

# Run one control row in a subshell on the loaded engine after clearing kept caches.
# Usage: ctl_row <want_rc> <jq_filter_or_text> <want_val_or_substr> -- <control args...>
# Exit 0 checks jq output == want_val (on CTL_OUT for read-only control, else $CONTROL);
# non-zero checks refusal text contains want_substr and the control record is unchanged.
ctl_row() {
  local want_rc=$1 check=$2 want=$3 rc=0 got label before='' existed=0 outf=$T/$CASE/ctl.out errf=$T/$CASE/ctl.err
  shift 3
  [ "${1:-}" = -- ] || { echo "ctl_row: missing -- before control args: $*" >&2; return 2; }
  shift
  label="control $*"
  [ ! -e "$CONTROL" ] || { existed=1; before=$(<"$CONTROL"); }
  ctl_clear
  CTL_OUT=''; CTL_ERR=''
  ( locked control "$@" ) >"$outf" 2>"$errf" || rc=$?
  CTL_OUT=$(<"$outf"); CTL_ERR=$(<"$errf")
  [ "$rc" = "$want_rc" ] || { echo "fail: $label exited $rc, want $want_rc: $CTL_OUT$CTL_ERR" >&2; return 1; }
  if [ "$want_rc" = 0 ]; then
    if [ $# = 0 ]; then got=$(jq -c "$check" <<<"$CTL_OUT" 2>&1)
    else got=$(jq -c "$check" "$CONTROL" 2>&1); fi \
      || { echo "fail: $label jq '$check' failed: $got" >&2; return 1; }
    [ "$got" = "$want" ] || { echo "fail: $label ($check) = $got, want $want" >&2; return 1; }
  else
    if [ "$existed" = 1 ]; then [ -e "$CONTROL" ] && [ "$(<"$CONTROL")" = "$before" ] || { echo "fail: $label changed control record on refusal" >&2; return 1; }
    else [ ! -e "$CONTROL" ] || { echo "fail: $label created control record on refusal" >&2; return 1; }; fi
    [[ $CTL_OUT$CTL_ERR == *"$want"* ]] || { echo "fail: $label refusal '$CTL_OUT$CTL_ERR' omits '$want'" >&2; return 1; }
  fi
}

# Load the engine once per case via engine_once (with selective zyg_ok/zyg_stdb routing and testcardact.sh for release
# checks) and run <commands>, exposing ctl_clear and ctl_row inside that loaded shell.
ctl_in() { # <commands>
  local defs
  defs=$(declare -f ctl_clear ctl_row)
  (
    if zyg_ok; then eval "$(zyg_stdb)"; else unset CONVEYOR_STDB_SOCK; fi
    export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    engine_once "declare -F testcardact >/dev/null || . \"\$HERE/lib/testcardact.sh\" || exit 9
$defs
$1"
  )
}

# Only the first build waits for the operator. The fix must read the new seats without another edit.
ctlbuild() { # <jq filter> [turns before the edit]
  local evp
  ev_pipe building && mkfifo "$STUB/updated" && mv "$STUB/build" "$STUB/normal" || fail "cannot set up the build barrier"
  printf 'exec 8<> "$STUB/updated" 9<> %q || exit 1\necho building >&9 && read -r -t %q -u 8 || exit 1\n' "$evp" "${WAIT_CEILING:-120}" > "$STUB/build" &&
    cat "$STUB/normal" >> "$STUB/build" || fail "cannot prepare the build stub"
  (
    ev_wait building || fail "the build did not start"
    # The cap can only be checked while the first card still holds its slot.
    [ -z "${2:-}" ] || turns "$2"
    ctlset "$1"
    mv "$STUB/normal" "$STUB/build" && echo updated 1<> "$STUB/updated"
  ) &
}
