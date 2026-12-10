# SPDX-License-Identifier: Apache-2.0
# The CONVEYOR_PY_VERIFY check of the helpers ported to pylib.control: each is run both ways, pylib.control's and the
# shell's own, and the two answers compared. Sourced by lib/control.sh; its callers are acctdir() and acctenv() of
# lib/paths.sh and the presets of lib/preset.sh.

# The answer of a helper ported to pylib.control: <py>'s, run on the args. With CONVEYOR_PY_VERIFY set, <sh> (the
# shell's own, kept as the reference until the port's cleanup) runs on them too: their exit codes and the bytes they
# print must be the same. Else stderr names <what> and how they differ, never what they printed (it may be a key), and
# it prints nothing and exits 1.
pysame() { # <what> <py> <sh> [args]
  [ -n "${CONVEYOR_PY_VERIFY:-}" ] || { "$2" "${@:4}"; return; }
  local d rc jrc w=''
  d=$(mktemp -d) || return 1
  ( "$2" "${@:4}" ) > "$d/py" 2>/dev/null; rc=$?
  ( "$3" "${@:4}" ) > "$d/sh"; jrc=$?
  [ "$rc" = "$jrc" ] || w="exit $rc, not $jrc"
  cmp -s "$d/py" "$d/sh" || w+="${w:+; }it printed $(wc -c < "$d/py") bytes that are not the shell's $(wc -c < "$d/sh")"
  [ -n "$w" ] || cat "$d/sh"
  rm -rf "$d"
  [ -z "$w" ] || { echo "conveyor: CONVEYOR_PY_VERIFY: pylib.control's $1 is not the shell's: $w" >&2; return 1; }
  return "$jrc"
}
# A write of the control record that pylib.control makes (<py>: <file> <hold log> [args]), and the shell's own
# (<sh>: [args], on CONTROL), both made with CONVEYOR_PY_VERIFY set, on one clock (CONVEYOR_NOW, else this second)
# and on one read of each outside fact (pyonce()): <py> on a copy of the record (its holds logged in the copy's
# folder), then <sh> on the record. The reads are kept in the caller's PYBOTH_ONCE when it set one (preset apply and
# putback, whose check before the lock read the devboxes there: presetoc(), lib/preset.sh), else in a folder of its
# own. Bug: it always made its own, so the apply listed the devboxes again under the lock. Their exit codes, the bytes
# they print and the files they leave must be the same; else stderr says how they differ, naming <what> and the
# shell's <file>. Prints <sh>'s answer and exits with its code; 3 when they differ and <sh> exited 0 (its write
# stands, and the caller ends its action, then exits 1), 1 when they differ and it did not.
pyboth() { # <what> <file> <py> <sh> [args]
  local d n rc j jrc w=''
  local -x CONVEYOR_NOW=${CONVEYOR_NOW:-$EPOCHSECONDS} PYBOTH_ONCE=${PYBOTH_ONCE:-}
  d=$(mktemp -d) || return 1
  [ -n "$PYBOTH_ONCE" ] || { PYBOTH_ONCE=$d/once; mkdir "$PYBOTH_ONCE"; } || { rm -rf "$d"; return 1; }
  [ ! -e "$CONTROL" ] || cp -p "$CONTROL" "$d/control.json" || { rm -rf "$d"; return 1; }
  # Each with a last "." that the substitution keeps, so a last newline is compared too.
  n=$("$3" "$d/control.json" "$d/holds" "${@:5}" 2>/dev/null; r=$?; echo .; exit "$r"); rc=$?
  j=$("$4" "${@:5}"; r=$?; echo .; exit "$r"); jrc=$?
  [ "$rc" = "$jrc" ] || w="exit $rc, not $jrc"
  [ "$n" = "$j" ] || w+="${w:+; }it printed ${n:0:300}, not ${j:0:300}"
  { [ ! -e "$CONTROL" ] && [ ! -e "$d/control.json" ]; } || cmp -s "$CONTROL" "$d/control.json" \
    || w+="${w:+; }its control.json is $(head -c 300 "$d/control.json" 2>&1), not $(head -c 300 "$CONTROL" 2>&1)"
  rm -rf "$d"
  printf '%s' "${j%.}"
  [ -z "$w" ] || { echo "conveyor: CONVEYOR_PY_VERIFY: pylib.control's $1 is not $2's: $w" >&2; [ "$jrc" = 0 ] && return 3; return 1; }
  return "$jrc"
}
# A read of a fact from outside the record (GitHub: presetnewest(), lib/preset.sh) by <command>: inside pyboth(), made
# once, and its output, stderr and exit given back to each later read of the same <name>, so its two sides see one
# answer, as they see one clock; outside it, <command> runs as it is.
pyonce() { # <name> <command> [args]
  local f=${PYBOTH_ONCE:+$PYBOTH_ONCE/$1}
  [ -n "$f" ] || { "${@:2}"; return; }
  [ -e "$f.rc" ] || { "${@:2}" > "$f.out" 2> "$f.err"; echo "$?" > "$f.rc"; }
  cat "$f.out"; cat "$f.err" >&2
  return "$(< "$f.rc")"
}
