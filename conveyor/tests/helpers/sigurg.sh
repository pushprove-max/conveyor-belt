# SPDX-License-Identifier: Apache-2.0
# Shared helper for engine tests that fire SIGURG at the loop's shell while a command runs.

# Prints a shell snippet that installs the loop's URG trap, starts a SIGURG sender targeting $BASHPID, waits until the
# sender is ready, runs <body>, stops the sender, and prints nudged=<count>.
sigurg_wrap() { # <body>
  cat <<'EOF'
timer=""; nudged=0
trap 'nudged=$((${nudged:-0} + 1)); [ -z "${timer:-}" ] || kill "$timer" 2>/dev/null' URG
me=$BASHPID; rm -f "$STUB/sigready"; mkfifo "$STUB/sigready"
python3 -c '
import os, signal, sys, time
pid = int(sys.argv[1])
with open(sys.argv[2], "w") as r:
    r.write("1\n")
while True:
    try:
        os.kill(pid, signal.SIGURG)
    except OSError:
        break
    time.sleep(0.001)
' "$me" "$STUB/sigready" < /dev/null & sender=$!
trap 'kill "$sender" 2>/dev/null; wait "$sender" 2>/dev/null || :' EXIT
IFS= read -r _ < "$STUB/sigready"
EOF
  printf '%s\n' "$1"
  cat <<'EOF'
kill "$sender" 2>/dev/null; wait "$sender" 2>/dev/null || :
echo "nudged=$nudged"
EOF
}
