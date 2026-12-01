# SPDX-License-Identifier: Apache-2.0
# The card's last Claude session, so that a fix session (a review fix, seat fix, or a test fix, seat testFix) resumes
# it while its prompt cache is warm (session1(), lib/session.sh, which sources this file). <worktree>.claudelast is one JSON object: id (the session id its output
# names, SESSID), end (epoch seconds), ctx (the context of its last answer: input, cache read and cache write tokens),
# model, account (the account folder it ran on, "" for the default login) and step. It is written when a Claude build,
# fix (on either seat) or rebase session ends, and removed when a session on another agent ends, or when the output names no id or no
# context. It goes with the card's other worktree files (tidy(), lib/push.sh).
# FIXRESUMEAGE: a fix resumes a session that ended this many seconds ago at most, under the 5 minutes the card's
# sessions keep their prompt cache (CLAUDE_CODE_PROMPT_CACHE_TTL, card-settings.json), with room for the start.
# FIXRESUMECTX: and only one whose context is under this many tokens.
FIXRESUMEAGE=280 FIXRESUMECTX=120000
claudelast() { # <worktree> <agent> <model> <account folder> <step>
  local id ctx
  [ "$2" = claude ] || { rm -f "$1.claudelast"; return 0; }
  id=$(jq -rRn "$SESSID" "$1.out" 2>/dev/null)
  ctx=$(jq -rRn '[inputs | fromjson? | objects | select(.type == "assistant") | .message.usage? | objects] | last
    | select(. != null) | [.input_tokens, .cache_read_input_tokens, .cache_creation_input_tokens] | select(all(type == "number")) | add' "$1.out" 2>/dev/null)
  [ -n "$id" ] && [[ $ctx =~ ^[0-9]+$ ]] \
    && jq -cn --arg id "$id" --argjson end "$EPOCHSECONDS" --argjson ctx "$ctx" --arg m "$3" --arg a "$4" --arg st "${5:-build}" \
      '{id: $id, end: $end, ctx: $ctx, model: $m, account: $a, step: $st}' > "$1.claudelast.new" 2>/dev/null \
    && mv -f "$1.claudelast.new" "$1.claudelast" || rm -f "$1.claudelast" "$1.claudelast.new"
}
# The session id a fix on <model> and <account folder> resumes: the one <worktree>.claudelast names when that session
# ran on the same model and account folder, ended FIXRESUMEAGE seconds ago or less, and its context (a number) is under
# FIXRESUMECTX; else nothing, and the fix starts fresh (a missing file, one that is not one JSON object, an id that is
# not of letters, digits and dashes).
fixresume() { # <worktree> <model> <account folder>
  jq -rs --arg m "$2" --arg a "$3" --argjson now "$EPOCHSECONDS" --argjson age "$FIXRESUMEAGE" --argjson cx "$FIXRESUMECTX" \
    'select(length == 1) | .[0] | objects
      | select((.id | type) == "string" and (.id | test("^[0-9A-Za-z-]+$")) and .model == $m and .account == $a
        and (.end | type) == "number" and $now - .end <= $age and (.ctx | type) == "number" and .ctx < $cx) | .id' "$1.claudelast" 2>/dev/null
}
# Whether a fix try that resumed a session (<resumed>: 1) ended with no result event in its output, or with only an
# error result of no turns (the CLI's answer to an unknown --resume id, with exit 1), the CLI having found no such
# session: then it runs once more fresh, and lost (session1()'s) is set so the step's line says so.
# Not a try that was ended: one that stalled (it runs again fresh as it is), one a guard failure ended or that has a
# guard failure on record (<worktree>.guardfail: session1() blocks the card on a guard that failed twice, and a fresh
# try would start with none), or one that ran into BUILD_TIMEOUT or was killed (<exit> 124 or over: the step fails, its
# usage recorded, as a fresh fix's does).
fixlost() { # <worktree> <resumed: 1 or ""> <exit>
  [ -n "$2" ] && [ ! -e "$1.stalled" ] && [ ! -s "$1.guardfail" ] && [[ $3 =~ ^[0-9]+$ ]] && [ "$3" -lt 124 ] || return 1
  ! jq -enR 'any(inputs | fromjson? | objects; .type == "result" and (.is_error != true or (.num_turns // 0) > 0))' "$1.out" >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2034 # lost is session1()'s, read there
  lost=1; echo "conveyor: card ${1##*/}: its fix resumed the card's last Claude session and gave no result, or an error of no turns (the CLI found no such session): run once more fresh" >&2
}
