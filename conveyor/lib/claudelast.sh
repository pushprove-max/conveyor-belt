# SPDX-License-Identifier: Apache-2.0
# The card's last Claude session, so that a fix session (a review fix, seat fix, or a test fix, seat testFix) resumes
# it while its prompt cache is warm (session1(), lib/session.sh, which sources this file, as lib/push.sh does for
# claudepurge()). <worktree>.claudelast is one JSON object: id (the session id its output names, SESSID), end (epoch
# seconds), ctx (the context of its last answer: input, cache read and cache write tokens),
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
# The folder where Claude Code keeps the transcripts of the sessions run in a worktree: <account folder, ~/.claude for
# the default login>/projects/<the worktree's real path, each character but a letter or digit made ->. A worktree
# already removed is named by its parent folder's real path. Fails when neither can be read.
claudeprojdir() { # <worktree> [account folder, "" for the default login]
  local p
  p=$(cd "$1" 2>/dev/null && pwd -P) || { p=$(cd "${1%/*}" 2>/dev/null && pwd -P) && p=$p/${1##*/}; } || return 1
  printf '%s/projects/%s\n' "${2:-$HOME/.claude}" "$(sed 's/[^A-Za-z0-9]/-/g' <<<"$p")"
}
# A Claude try's fields with misses: its prompt-cache misses by cause (jq/misses.jq), read from the transcript of the
# session its output names (claudeprojdir(), <session id>.jsonl), counting the answers that output names (session1()
# calls it for each try, before the next try replaces the output; addmisses() in jq/tryfold.jq adds the tries), under
# the cache time the step ran with (cacheenv(): the card settings' CLAUDE_CODE_PROMPT_CACHE_TTL, else the
# environment's; only <n>m or <n>h is read). The fields are left as they are for a step on another agent (a Codex or
# OpenCode miss has no write price), and when the output names no session or no answer, the transcript is missing or
# names none of those answers, or the cache time is unset or of another form (session1(), lib/session.sh).
cachemisses() { # <the step's fields> <output file> <worktree> <account folder, "" for the default login> <agent>
  local id t ttl ids m
  [ "$5" = claude ] && id=$(jq -rRn "$SESSID" "$2" 2>/dev/null) && [ -n "$id" ] && t=$(claudeprojdir "$3" "$4") && t=$t/$id.jsonl && [ -s "$t" ] \
    && ttl=$(cacheenv && printf '%s' "${CLAUDE_CODE_PROMPT_CACHE_TTL:-}") && [[ $ttl =~ ^([1-9][0-9]{0,3})([mh])$ ]] || { printf '%s\n' "$1"; return 0; }
  ttl=$((BASH_REMATCH[1] * 60)); [ "${BASH_REMATCH[2]}" = m ] || ttl=$((ttl * 60))
  ids=$(jq -cRn '[inputs | fromjson? | objects | select(.type == "assistant") | .message.id? | strings] | unique' "$2" 2>/dev/null) \
    && m=$(jq -cRn --argjson ttl "$ttl" --argjson ids "$ids" -f "$HERE/jq/misses.jq" "$t" 2>/dev/null) && [ -n "$m" ] \
    && jq -ce --argjson m "$m" '. + {misses: $m}' <<<"$1" 2>/dev/null || printf '%s\n' "$1"
}
# The account folder a card's Claude sessions ran on: the one its worktree line names (acctenv(), lib/paths.sh), ""
# for the default login (a card with no worktree line too). Fails for an account the host file does not list.
cardacctdir() { # <card>
  local a
  a=$(stdb ask card "$1" 2>/dev/null | jq -rs 'map(select(.step == "worktree")) | last | .account // ""' 2>/dev/null) \
    && a=$(acctenv "$a" 2>/dev/null) && printf '%s' "$a"
}
# Removes a card's Claude project folder (claudeprojdir()) as tidy() (lib/push.sh) removes its worktree, so the
# transcripts its sessions kept for a fix's --resume do not pile up on the host. It is removed only when the worktree is
# right in the cards folder ($CARDS) and no link, and the folder is right in <account folder>/projects and no link: any
# other is left as it is. Never fails.
claudepurge() { # <worktree> [account folder, "" for the default login]
  local d cards
  cards=$(cd "$CARDS" 2>/dev/null && pwd -P) && [ "$(cd "${1%/*}" 2>/dev/null && pwd -P)" = "$cards" ] && [ -n "${1##*/}" ] && [ ! -L "$1" ] \
    && d=$(claudeprojdir "$1" "${2:-}") && [[ ${d##*/} =~ ^-[A-Za-z0-9-]+$ ]] && [ "${d%/*}" = "${2:-$HOME/.claude}/projects" ] \
    && [ -d "$d" ] && [ ! -L "$d" ] || return 0
  rm -rf -- "$d" 2>/dev/null || :
}
