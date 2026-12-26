# SPDX-License-Identifier: Apache-2.0
# Print the live snapshot, a full export or one panel for commands/snapshot.sh.
snapreply() {
  if [ "$panel" = live ]; then snapprint; return; fi
  snapfacts || return 1
  if [ "$panel" = full ]; then
    (set -o pipefail
      { snapprint && PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.__main__ "$ST" "${SNAPARGS[@]}" panel=full; } |
        jq -cse 'if length == 2 then add else error("snapshot parts missing") end')
  else
    PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.__main__ "$ST" "${SNAPARGS[@]}" "panel=$panel"
  fi
}
