# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# shellcheck disable=SC2154 # d, model, effort and js are judgecall1()'s locals (lib/review.sh), read in its subshell
# A judge call's run under the step watch (judgecall() and judgetry(), lib/review.sh): its input (the staged change,
# Codex's model id) and its CLI in one background subshell that watch() (lib/session.sh) watches, so a git command or
# CLI that hangs is ended after STUCK seconds, as a review's CLI is; and the review's section on the card's tests
# before it (pretestseen()). Sourced by lib/review.sh.

# The action a judge's live record names while its input is written, before its CLI starts (judgerun()).
JUDGEGIT="the judge's input is written (git)"
# <action> as the action of <worktree>.live from watch()'s next look on (its <live file>.act). Never fails: the live
# record is what the Board shows, and a write of it that failed does not stop the step.
judgeact() { { printf '%s\n' "$2" > "$1.live.act.tmp" && mv -f "$1.live.act.tmp" "$1.live.act"; } 2>/dev/null || :; } # <worktree> <action>
# Runs <function> (judgeclaude(), judgeoc() or judgecodex(): a judge's input, then its CLI) in the background under
# watch(), as a review runs its CLI: its live record's action is JUDGEGIT until the function names CALLACT as its CLI
# starts. Returns the function's exit. One that watch() ends (no progress for STUCK seconds) ends with every process
# under it (endall(), lib/session.sh): a git command that hangs is a child of the step, and a kill of the step alone
# would leave it running.
judgerun() { # <worktree> <model> <effort> <function> <worktree> <instructions> <the brief and the findings>
  local jw=$1 jm=$2 je=$3; shift 3
  judgeact "$jw" "$JUDGEGIT"
  ( j=''; trap '[ -z "$j" ] || endall "$j"; exit 143' TERM; "$@" & j=$!; wait "$j" ) 8>&- &
  watch $! "$jw.judge.events" "$jw.live" "${CALLSTEP:-review}" "$jm" "" "$je" "${agent:-}" # agent: judgecall1()'s, the judge seat's CLI
}
# An input a judge's subshell could not write (<worktree>.rv/failed, why): prints judgecall()'s failed line and removes
# <worktree>.rv. Fails when there is none.
judgeout() { # <worktree>
  [ -s "$1.rv/failed" ] || return 1
  jq -cn --rawfile r "$1.rv/failed" '{failed: ($r | rtrimstr("\n"))}'; rm -rf "$1.rv"
}
judgediff() { git -C "$1" diff --cached > "$1.rv/staged.diff" || { echo "the staged change could not be written for the judge" > "$1.rv/failed"; return 1; }; } # <worktree>: the staged change, the file a Claude or OpenCode judge is given
# Whether a staged change of <lines> lines is whole in the judge's message (judgefindings(), lib/review.sh): some, and
# under JUDGEDIFFLINES lines. JUDGEDIFFHEAD: the line judgefindings() puts before it.
JUDGEDIFFLINES=1200 JUDGEDIFFHEAD='# The staged change (git diff --cached)'
judgediffinline() { [ "$1" -gt 0 ] && [ "$1" -lt "$JUDGEDIFFLINES" ]; } # <lines>
# Prints 1 when <the findings part> (judgefindings()'s own output, never the brief or other text before it in the
# message) starts with the whole staged change, else nothing: the JUDGEINLINE that judged() and replay() give
# judgecall() with that part.
judgeinlined() { [[ $1 != "$JUDGEDIFFHEAD"$'\n'* ]] || echo 1; } # <the findings part>
# What a Claude or OpenCode judge is told of the file of the staged change (judgediff()), after <lead>: nothing when
# its caller says the message holds the whole change (JUDGEINLINE, judgeinlined()), as a judge told of the file reads
# the change a second time; every other call (one with no findings part, as hollowproof()'s) is told of it.
judgediffsay() { # <worktree> <lead>
  [ -n "${JUDGEINLINE:-}" ] || printf '\n\n%s' "$2: the staged change (\`git diff --cached\`) is the file $1.rv/staged.diff. Read it there, in parts if it is large."
}
# The input and CLI of a Claude, OpenCode or Codex judge, each run by judgerun() in its subshell, with judgecall1()'s
# locals (model, effort, js; d, the Claude account acctenv() gave). A Codex one writes the model id codexmodel() resolves
# to <worktree>.rv/model, its answer form (codexcaps() schema) to <worktree>.rv/judge.schema.json and, with no Codex
# sandbox (codexsb()), the tree of the staged change to <worktree>.rv/tree, which judgetry() reads after it.
judgeclaude() { # <worktree> <instructions> <the brief and the findings>
  local p sc
  judgediff "$1" || return 1
  # A review's tools (reviewtools(), whose claudedyn() sets CLAUDE_DYN and CONVEYOR_CLAUDESCHEMA, lib/control.sh: a claude
  # --help it reads, under the watch too), the cb-ast shell for the review's judge and its replay alone.
  case ${CALLSTEP:-review} in review | replay) reviewtools ;; *) reviewtools noshell ;; esac
  [ "$CONVEYOR_CLAUDESCHEMA" != 1 ] || [[ ${CALLSTEP:-review} != @(review|replay) ]] || { sc=$(<"$CODE/schema/judge.schema.json") && js=(--json-schema "${sc//$'\n'/}"); } \
    || { echo "the answer form of the judge (schema/judge.schema.json) could not be read" > "$1.rv/failed"; return 1; }
  serenaargs "$1" "$([ "${CALLSTEP:-review}" != review ] || echo judge)" claude # Serena for a card's judge, by the rule Serena (lib/serena.sh)
  p=$2$SERENA_SAY$(judgediffsay "$1" "$REVIEW_SAY")
  cd "$1" && proxyenv && cacheenv && acctrun "$d" && reviewpath && slot_keepwords && judgeact "$1" "${CALLACT:-the judge reads the findings}" \
    && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" claude -p --model "$model" --effort "$effort" "${REVIEW_TOOLS[@]}" "${SERENA_A[@]}" \
      --add-dir "$1.rv" --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${js[@]}" \
      <<<"$(rulesfirst "$1" "$p" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
judgeoc() { # <worktree> <instructions> <the brief and the findings>
  judgediff "$1" || return 1
  judgeact "$1" "${CALLACT:-the judge reads the findings}"
  ocrun "$1" "$model" "$effort" <<<"$(rulesfirst "$1" "$2$(judgediffsay "$1" "You have no shell")" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
judgecodex() { # <worktree> <instructions> <the brief and the findings>
  local m t
  m=$(codexmodel "$model") || { printf '%s\n' "$m" > "$1.rv/failed"; return 1; }
  printf '%s\n' "$m" > "$1.rv/model" || return 1
  # codexcaps() may read codex's help and features list on a cache miss, under the watch too.
  codexcaps; [[ " $CODEX_CAPS " != *" schema "* ]] || [[ ${CALLSTEP:-review} != @(review|replay) ]] || { jq -c "$CXSTRICT" "$CODE/schema/judge.schema.json" > "$1.rv/judge.schema.json" && js=(--output-schema "$1.rv/judge.schema.json"); } \
    || { rm -f "$1.rv/judge.schema.json"; echo "the answer form of the judge (schema/judge.schema.json) could not be written for Codex" > "$1.rv/failed"; return 1; }
  [ "${CODEX_SB[0]}" = -s ] || { t=$(git -C "$1" write-tree) && printf '%s\n' "$t" > "$1.rv/tree"; } || { echo "the staged change could not be read before the judge" > "$1.rv/failed"; return 1; }
  # The answer file (-o) by its real path, as a review's is (codexreview(), lib/review.sh): Codex refuses a symlink in it.
  cd "$1" && cxcardargs && serenaargs "$1" "$([ "${CALLSTEP:-review}" != review ] || echo judge)" codex && reviewbin && reviewpath && slot_keepwords && judgeact "$1" "${CALLACT:-the judge reads the findings}" \
    && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" "${SERENA_A[@]}" -m "$m" \
      -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' -c "model_auto_compact_token_limit=$CODEXCOMPACT" "${js[@]}" -o "$(p_realpath "$1.judge")" - \
      <<<"$(rulesfirst "$1" "$2$SERENA_SAY" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
# The section the review right after the card's test run before its first review (pretest(), lib/cardland.sh: pretold)
# reads after the trailers and D<n> lines, never part of what a reused review compares (cardreview()'s cseen, lib/card.sh):
# the run's counts (testcounts(), lib/records.sh, of <worktree>.test) and the changed lines no test reached
# (<worktree>.uncovered, testlist.sh uncovered()), by file, or why they are unknown. No time and no path but the
# worktree's files. A coverage file of any other shape, or none, adds no coverage line.
pretestseen() { # <worktree>
  local k u
  k=$(testcounts "$1.test") && [ -n "$k" ] || k='{}'
  u=$(jq -cs 'if length == 1 then .[0] else null end' "$1.uncovered" 2>/dev/null) || u=null
  jq -rn --argjson k "$k" --argjson u "${u:-null}" '
    "\n\n# The card'"'"'s tests before this review\nThe engine ran the test files that the card'"'"'s change adds or changes before this review. "
    + (if $k.total == null then "The runner printed no counts." # testcounts() gives the four counts all, or none
       else "Counts: \($k.total) tests, \($k.passed) passed, \($k.failed) failed, \($k.skipped) skipped"
         + (if $k.files == null then "." else ", from \($k.files) test file\(if $k.files == 1 then "" else "s" end)." end) end)
    + (if ($u | type) != "object" then ""
       elif ($u.uncovered | type) == "array" and ($u.uncovered | length) > 0
         and all($u.uncovered[]; type == "object" and (.file | type) == "string" and (.lines | type) == "string")
       then "\nThe changed lines that no test reached (the coverage report):" + ($u.uncovered | map("\n- \(.file): \(.lines)") | add)
       elif ($u.unknown | type) == "string" then "\nThe changed lines that no test reached are unknown: \($u.unknown)"
       else "" end)'
}
