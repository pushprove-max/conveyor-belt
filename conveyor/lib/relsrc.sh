# SPDX-License-Identifier: Apache-2.0
# The notes draft's sources, before its trace (reltrace(), commands/release-prep.sh): a first answer most of whose lines
# carry no source brackets is asked for once more with its sources (relnotes()), as the trace leaves out each line with
# none, and each answer of the model is kept beside the draft, so a line the trace leaves out can be checked.
# The ask that follows the notes prompt and its first answer, when relbare() holds for that answer (relsources()).
RELSRC='# Your first answer

Most lines of your first answer, below, do not end with their sources in square brackets, and a line with no sources
is left out of the notes. Answer again with the same notes, each line that is not a heading ending with its sources as
the rules above say. Answer with the notes alone, in Markdown, and nothing else.'
# Exit 0 when more than half of the lines of <raw> that are not blank or headings carry no sources in square brackets
# at their end, as reltrace() reads them; else 1.
relbare() { # <raw>
  local line n=0 b=0
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "${line//[[:space:]]/}" ] && [[ $line != '#'* ]] || continue
    n=$((n + 1)); [[ $line =~ ^(.*[^[:space:]])[[:space:]]*\[([^]]*)\][[:space:]]*$ ]] || b=$((b + 1))
  done < "$1"
  [ $((b * 2)) -gt "$n" ]
}
# The draft <file>'s first answer, <file>.raw, to the notes <prompt>: when relbare() holds for it, the model is given
# the prompt, RELSRC and the answer once, and its answer replaces <file>.raw and is kept (relraw()). An ask that gives
# no answer is named on stderr, and the first answer is kept as it is; either way exit 0.
relsources() { # <file> <prompt>
  local why
  relbare "$1.raw" || return 0
  why=$(relask "$2"$'\n\n'"$RELSRC"$'\n\n'"$(cat "$1.raw")" "$1.raw") && relraw "$1" "$1.raw" 'the draft asked again for its sources' \
    || echo "conveyor: release-prep: the draft could not be asked again for its sources: $why" >&2
}
# The model's answer <raw> to an ask (<what>) added to the draft <file>'s raw file, <version>.raw.md beside it, under a
# comment that names the ask. It is never part of the notes. A raw file that cannot be written is named on stderr; the
# draft goes on without it (exit 0).
relraw() { # <file> <raw> <what>
  { printf '<!-- %s -->\n' "$3" && cat "$2" && printf '\n'; } >> "${1%.md}.raw.md" 2>/dev/null \
    || echo "conveyor: release-prep: the model's answer ($3) could not be kept in ${1%.md}.raw.md" >&2
}
