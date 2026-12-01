# SPDX-License-Identifier: Apache-2.0
# How a review's `[P<n>] LIMIT CONFLICT: <the listed line> | <the input> -> <the wrong output>` finding (donotraise(),
# lib/followups.sh) is read. Sourced by lib/donewhen.sh (findings()) and lib/review.sh (judgemarks(), excerpts()).
# LIMITCUT is the jq def limitcut: its input is one finding line; it gives the line with the listed line taken out and
# its leading marks ([P2], [E3]) kept, so the finding's key and citation come from its own input, output and proof.
# The listed line is the same in each conflict with it, and a listed decline quotes its finding with it (`Proof:`, a
# file:line, a ` | `), so the listed line ends at the last ` | ` whose part, up to the next ` | `, holds ` -> `. Any
# other line, and a conflict with no such part, is given back whole.
# shellcheck disable=SC2034 # LIMITCUT is read by findings() (lib/donewhen.sh), judgemarks() and excerpts() (lib/review.sh)
LIMITCUT='def limitcut: sub("^(?<m>(\\[[^\\]]*\\][[:space:]]*)*)LIMIT CONFLICT:.* \\| (?=(?:(?! \\| ).)*? -> )"; "\(.m)");'
