# SPDX-License-Identifier: Apache-2.0
# How a review's `[P<n>] LIMIT CONFLICT: <the listed line> | <the input> -> <the wrong output>` finding (donotraise(),
# lib/followups.sh) is read, the id mark of any finding, and a finding's worktree paths taken out. Sourced by
# lib/donewhen.sh (findings(), fixedheals()), lib/review.sh (judgemarks(), and excerpts() of lib/excerpts.sh), lib/bugproof.sh
# (bugunlock()) and lib/pitfalls.sh (pitfallgroups()).
# LIMITCUT is the jq def limitcut: its input is one finding line; it gives the line with the listed line taken out and
# its leading marks ([P2], [E3]) kept, so the finding's key and citation come from its own input, output and proof.
# The listed line is the same in each conflict with it, and a listed decline quotes its finding with it (`Proof:`, a
# file:line, a ` | `), so the listed line ends at the last ` | ` whose part, up to the next ` | `, holds ` -> `. Any
# other line, and a conflict with no such part, is given back whole.
# shellcheck disable=SC2034 # LIMITCUT is read by findings() and fixedheals() (lib/donewhen.sh), judgemarks() (lib/review.sh) and excerpts() (lib/excerpts.sh)
LIMITCUT='def limitcut: sub("^(?<m>(\\[[^\\]]*\\][[:space:]]*)*)LIMIT CONFLICT:.* \\| (?=(?:(?! \\| ).)*? -> )"; "\(.m)");'
# WTLESS is the jq def wtless($wt; $real): its input is a text; it gives the text with each <worktree>/ path ($wt) and
# its real path ($real) taken out, so a path in a finding is read as the repository's, the same way by judgemarks()
# (lib/review.sh), excerpts() and proofline() (lib/excerpts.sh) and bugunlock() (lib/bugproof.sh). A leading ./ is each reader's own.
# shellcheck disable=SC2034 # WTLESS is read by judgemarks(), excerpts(), proofline() and bugunlock()
WTLESS='def wtless($wt; $real): split($wt) | join("") | split($real) | join("");'
# IDMARK is the jq def idmark: its input is one finding line; it gives the id its id mark names ("E3" of [E3]), read
# only in the marks the line starts with (its level mark, any kind mark and then its id, as REREVIEW asks), else null:
# an [E1] later in its text or proof is a quote, not its id.
# shellcheck disable=SC2034 # IDMARK is read by findings() (lib/donewhen.sh) and pitfallgroups() (lib/pitfalls.sh)
IDMARK='def idmark: capture("^(?<m>(\\[[^\\]]*\\][[:space:]]*)*)").m | capture("\\[(?<e>E[0-9]+)\\]").e // null;'
