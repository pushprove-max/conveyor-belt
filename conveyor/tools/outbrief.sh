#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# outbrief.sh <output file> <exit code>: prints a card session's command output, saved whole in <output file>, and
# exits with <exit code>. Output of OB_WHOLE characters or less prints whole, and the file is removed. Longer output
# prints whole lines from its start up to OB_HEAD characters, the range of lines left out, whole lines from its end up
# to OB_TAIL characters (each line cut at OB_LINE characters; a first line is always printed, cut) and the file's path,
# and the file is kept for the session to read by line range or search: in CONVEYOR_BRIEFS, the card's own folder
# that goes with the card (conveyor/lib/session.sh builder()), when it is set, so none is left in TMPDIR (6,402 were
# in /tmp, #1238); else where it is. A long result stays in every later turn of the
# session (issue #543). The command guard (conveyor/guards/bash-guardrails.sh) runs a card session's non-test call with
# its output in the file, then this.
[ $# = 2 ] && [ -f "$1" ] && [[ $2 =~ ^[0-9]+$ ]] || { echo "usage: outbrief.sh <output file> <exit code>" >&2; exit 2; }
out=$1 rc=$2
# The wrapper has read this folder note. The removal is here because Codex sends a command with `rm -f` in it to a second
# model for approval, and the wrapper is in each command of a card session.
rm -f "$out.cwd"
# The limits, in characters (issue #1899). A line's newline counts in the head and tail budgets. A character is a byte
# that is not a UTF-8 continuation byte (\200-\277): wc -m reads the locale, which may count bytes.
OB_WHOLE=3500 OB_HEAD=2000 OB_TAIL=1200 OB_LINE=300
chars=$(LC_ALL=C tr -d '\200-\277' < "$out" | wc -c | tr -d ' ')
if [ "$chars" -le "$OB_WHOLE" ]; then
  cat "$out"; rm -f "$out"; exit "$rc"
fi
if [ -n "${CONVEYOR_BRIEFS:-}" ] && [ "${out%/*}" != "$CONVEYOR_BRIEFS" ] && mkdir -p "$CONVEYOR_BRIEFS" \
  && mv -f "$out" "$CONVEYOR_BRIEFS/${out##*/}"; then
  out=$CONVEYOR_BRIEFS/${out##*/}
fi
lines=$(awk 'END { print NR }' "$out")
# Lines 1 to h whole while they fit OB_HEAD (at least line 1), lines b to the end while they fit OB_TAIL; each line
# needs at least one character, so the last OB_TAIL lines held in the ring are enough for the tail.
LC_ALL=C awk -v W="$OB_LINE" -v HB="$OB_HEAD" -v TB="$OB_TAIL" '
  function cut(s, w,    c, l, p, k) {
    l = length(s); p = 0; k = 0
    while (k < w && p < l) {
      c = substr(s, p + 1, w - k); p += length(c); gsub(/[\200-\277]/, "", c); k += length(c)
    }
    while (p < l && substr(s, p + 1, 1) ~ /[\200-\277]/) p++
    clen = k; return substr(s, 1, p)
  }
  { s = cut($0, W); len[NR] = clen + 1; if (NR <= HB) head[NR] = s; ring[NR % TB] = s }
  END {
    h = 0; used = 0
    while (h < NR && (h == 0 || used + len[h + 1] <= HB)) { h++; used += len[h] }
    b = NR + 1; used = 0
    while (b - 1 > h && used + len[b - 1] <= TB) { b--; used += len[b] }
    for (i = 1; i <= h; i++) print head[i]
    if (b > h + 1) printf "outbrief: ... %d line(s) left out; lines %d to %d are in the file below ...\n", b - 1 - h, h + 1, b - 1
    for (i = b; i <= NR; i++) print ring[i % TB]
  }' "$out"
echo "outbrief: exit $rc; the whole output ($lines lines, $chars characters) is in $out; lines here are cut at $OB_LINE characters; read a part of it by line range, or search it. To print a call whole, put CONVEYOR_WHOLE=1 in it."
exit "$rc"
