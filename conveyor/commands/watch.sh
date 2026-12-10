# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh watch`: the stream: a snapshot, then a line per change, from file notifications: a snapshot line, or a
# same line when a read finds the content the reader has (watch.py says what each holds). Its paths are lib/paths.sh's,
# which conveyor.sh loads. Sourced by conveyor.sh.
PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.watch "${STATE%/*}" "$CARDS" "$MAIN" "$HOST"
