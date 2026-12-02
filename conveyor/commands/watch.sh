# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh watch`: the stream: a snapshot, then one line per change, from file notifications (watch.py says what
# each holds). Its paths are lib/paths.sh's, which conveyor.sh loads. Sourced by conveyor.sh.
PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.watch "${STATE%/*}" "$CARDS" "$MAIN"
