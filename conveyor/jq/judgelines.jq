# SPDX-License-Identifier: Apache-2.0
# The answer of a Claude judge (judgecall(), lib/review.sh), from its last result event, and of a Codex or agy one
# (agyjudge(), lib/agy.sh). The review's judge or its replay on a claude that takes --json-schema (claudedyn(),
# lib/control.sh), or on agy, answers in schema/judge.schema.json (each
# other judge step asks for an answer of its own, and gets no schema), and its structured_output becomes
# the lines JUDGE asks for, which judged() reads: `F<n> ACCEPT: <effect>: <reason>. Cost to every card: <cost>`,
# `F<n> DECLINE: <decline_kind>: <reason>`, `F<n> OUTSIDE: <effect>: <reason>`, with a self-heals effect's heal after
# it (`self-heals: <heal>: <reason>`). Each text is made one line; a kind or heal
# the reason starts with already is not written twice; a missing kind or cost is left out, and judged() reads such a
# line as it reads one the judge wrote so. A decision with no whole-number n gives no line (its finding is undecided).
# With no structured_output, or no decision line from it, the answer is the result's text, as from a claude with no
# --json-schema. judgecall() puts HEALSONE (lib/paths.sh) before this file: `one` makes a text one line.
def kind($k): if ($k | type) == "string" and ($k | one) != "" then ($k | one) + ": " else "" end;
(.structured_output | objects | .decisions | arrays
  | map(objects | select((.n | type) == "number" and .n == (.n | floor)) | (if .decision == "DECLINE" then .decline_kind else .effect end) as $k
    | (if .decision != "DECLINE" and $k == "self-heals" then .heal else null end) as $h
    | "F\(.n) \(.decision | strings | one): \(kind($k))\(kind($h))\((.reason | strings) // "" | one | ltrimstr(kind($k)) | ltrimstr(kind($h)))"
      + (if (.cost | type) == "string" and (.cost | one) != "" then ". Cost to every card: \(.cost | one)" else "" end))
  | select(length > 0) | join("\n")) // (.result | strings)
