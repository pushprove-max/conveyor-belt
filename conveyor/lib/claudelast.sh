# SPDX-License-Identifier: Apache-2.0
# The card's last Claude or OpenCode session, so that a fix session (a review fix, seat fix, or a test fix, seat testFix) resumes
# it while its prompt cache is warm (session1(), lib/session.sh, which sources this file, as lib/push.sh does for
# claudepurge() and ocpurge()). <worktree>.claudelast is one JSON object: id (the session id its output names, SESSID
# for Claude, OCSESSID for OpenCode), agent (claude or opencode), end (epoch seconds), ctx (the context of its last
# answer: input, cache read and cache write tokens; for OpenCode its last step_finish's),
# model, account (the account folder it ran on, "" for the default login and for OpenCode) and step. It is written when a Claude or OpenCode build,
# fix (on either seat) or rebase session ends, and removed when a session on another agent ends, or when the output names no id or no
# context. It goes with the card's other worktree files (tidy(), lib/push.sh).
# FIXRESUMEAGE: a fix resumes a session that ended this many seconds ago at most, under the 5 minutes the card's
# sessions keep their prompt cache (CLAUDE_CODE_PROMPT_CACHE_TTL, card-settings.json), with room for the start.
# FIXRESUMECTX: and only one whose context is under this many tokens.
FIXRESUMEAGE=280 FIXRESUMECTX=120000
# OCIDRE: the form of an OpenCode session id the engine passes to `opencode run --session` and `opencode session
# delete` (letters, digits, _ and -); OCSESSID: the first such id an OpenCode output's events name (their sessionID).
OCIDRE='^[0-9A-Za-z_-]+$'
OCSESSID='first(inputs | fromjson? | objects | .sessionID | strings | select(test("'"$OCIDRE"'")))'
# OCANSWERED: whether an OpenCode output holds an answer of the model: a text, a tool call or a finished step.
OCANSWERED='any(inputs | fromjson? | objects; .type | IN("text", "tool_use", "step_finish"))'
claudelast() { # <worktree> <agent> <model> <account folder> <step>
  local id ctx
  case $2 in
    claude) id=$(jq -rRn "$SESSID" "$1.out" 2>/dev/null)
      ctx=$(jq -rRn '[inputs | fromjson? | objects | select(.type == "assistant") | .message.usage? | objects] | last
        | select(. != null) | [.input_tokens, .cache_read_input_tokens, .cache_creation_input_tokens] | select(all(type == "number")) | add' "$1.out" 2>/dev/null) ;;
    opencode) id=$(jq -rRn "$OCSESSID" "$1.out" 2>/dev/null)
      ctx=$(jq -rRn '[inputs | fromjson? | objects | select(.type == "step_finish") | .part.tokens? | objects] | last
        | select(. != null) | [.input, .cache.read?, .cache.write?] | select(all(type == "number")) | add' "$1.out" 2>/dev/null) ;;
    *) rm -f "$1.claudelast"; return 0 ;;
  esac
  [ -n "$id" ] && [[ $ctx =~ ^[0-9]+$ ]] \
    && jq -cn --arg id "$id" --arg ag "$2" --argjson end "$EPOCHSECONDS" --argjson ctx "$ctx" --arg m "$3" --arg a "$4" --arg st "${5:-build}" \
      '{id: $id, agent: $ag, end: $end, ctx: $ctx, model: $m, account: $a, step: $st}' > "$1.claudelast.new" 2>/dev/null \
    && mv -f "$1.claudelast.new" "$1.claudelast" || rm -f "$1.claudelast" "$1.claudelast.new"
}
# The session id a fix on <agent> (claude by default, or opencode), <model> and <account folder> resumes: the one
# <worktree>.claudelast names when that session ran on the same agent (a record with no agent is a Claude one), model
# and account folder, ended FIXRESUMEAGE seconds ago or less, and its context (a number) is under FIXRESUMECTX; else
# nothing, and the fix starts fresh (a missing file, one that is not one JSON object, an id that is not of letters,
# digits and dashes, or for OpenCode not of OCIDRE's form).
fixresume() { # <worktree> <model> <account folder> [agent: claude or opencode]
  jq -rs --arg m "$2" --arg a "$3" --arg ag "${4:-claude}" --arg ore "$OCIDRE" --argjson now "$EPOCHSECONDS" --argjson age "$FIXRESUMEAGE" --argjson cx "$FIXRESUMECTX" \
    'select(length == 1) | .[0] | objects
      | select((.agent // "claude") == $ag and ($ag == "claude" or $ag == "opencode")
        and (.id | type) == "string" and (.id | test(if $ag == "opencode" then $ore else "^[0-9A-Za-z-]+$" end)) and .model == $m and .account == $a
        and (.end | type) == "number" and $now - .end <= $age and (.ctx | type) == "number" and .ctx < $cx) | .id' "$1.claudelast" 2>/dev/null
}
# The session id a build cut off (a stall, or an API refusal) resumes, from its output <file>: the one a Claude output
# names (SESSID) when it holds an answer of the model (an assistant event whose model is not <synthetic>, the name
# Claude Code gives the note of an API error no model answered), or an OpenCode output names (OCSESSID) when it holds
# an answer of the model (OCANSWERED: a text, a tool call or a finished step); else nothing, and it fails (a session
# cut off before its first answer holds no task).
resumeid() { # <output file> <agent>
  local id=''
  case $2 in
    claude) jq -Rne 'any(inputs | fromjson? | objects; .type == "assistant" and .message.model? != "<synthetic>")' "$1" >/dev/null 2>&1 && id=$(jq -rRn "$SESSID" "$1" 2>/dev/null) ;;
    opencode) jq -Rne "$OCANSWERED" "$1" >/dev/null 2>&1 && id=$(jq -rRn "$OCSESSID" "$1" 2>/dev/null) ;;
    *) return 1 ;;
  esac
  [ -n "$id" ] && printf '%s\n' "$id"
}
# Adds the session id an OpenCode try's output names (OCSESSID) to <worktree>.ocids, one id a line and each once, for
# ocpurge(). Never fails.
ocidkeep() { # <worktree>
  local id
  id=$(jq -rRn "$OCSESSID" "$1.out" 2>/dev/null) && [ -n "$id" ] || return 0
  grep -qxF -- "$id" "$1.ocids" 2>/dev/null || printf '%s\n' "$id" >> "$1.ocids" 2>/dev/null || :
}
# Deletes the card's OpenCode sessions that <worktree>.ocids names (ocidkeep()), as claudepurge() removes its Claude
# transcripts, so that they do not pile up on the host: `opencode session delete <id>` for each line of OCIDRE's form
# (any other is skipped), in the worktree (where the engine runs when it is gone), with no project config, no input
# and under 30 seconds each; one that fails is left. The id <worktree>.out names is added first: a try the loop
# stopped (stopped() and clean(), lib/run.sh) ended before session1() could keep it. The file is then removed. Never fails.
ocpurge() { # <worktree>
  local id
  ocidkeep "$1"; [ -s "$1.ocids" ] && command -v opencode >/dev/null && while IFS= read -r id; do
    [[ $id =~ $OCIDRE ]] || continue
    ( cd "$1" 2>/dev/null; OPENCODE_DISABLE_PROJECT_CONFIG=1 exec timeout --kill-after=5 30 opencode session delete "$id" </dev/null >/dev/null 2>&1 ) || :
  done < "$1.ocids"
  rm -f "$1.ocids"; return 0
}
# Whether a fix try that resumed a session (<resumed>: 1) ended with no result event in its output, or with only an
# error result of no turns (the CLI's answer to an unknown --resume id, with exit 1), the CLI having found no such
# session: then it runs once more fresh, and lost (session1()'s) is set so the step's line says so. On OpenCode
# (<agent> opencode), the same for a fix or a build try that resumed a session (--session) and holds no answer of the
# model (OCANSWERED): OpenCode found no such session. Not one whose output names an API error (APIERROR, lib/session.sh:
# a 429, a 5xx, an overload or a lost connection): the session was found, and apitries() waits and tries it again.
# Not a try that was ended: one that stalled (it runs again fresh as it is), one a guard failure ended or that has a
# guard failure on record (<worktree>.guardfail: session1() blocks the card on a guard that failed twice, and a fresh
# try would start with none), or one that ran into BUILD_TIMEOUT or was killed (<exit> 124 or over: the step fails, its
# usage recorded, as a fresh fix's does).
fixlost() { # <worktree> <resumed: 1 or ""> <exit> [agent: claude (the default) or opencode]
  [ -n "$2" ] && [ ! -e "$1.stalled" ] && [ ! -s "$1.guardfail" ] && [[ $3 =~ ^[0-9]+$ ]] && [ "$3" -lt 124 ] || return 1
  if [ "${4:-claude}" = opencode ]; then
    ! jq -enR "$OCANSWERED" "$1.out" >/dev/null 2>&1 || return 1
    [ -z "$(jq -rRn --argjson codex false --arg e '' "$APIERROR" "$1.out" 2>/dev/null)" ] || return 1
    # shellcheck disable=SC2034 # lost is session1()'s, read there
    lost=1; echo "conveyor: card ${1##*/}: its try resumed an OpenCode session (--session) and gave no answer (OpenCode found no such session): run once more fresh" >&2; return 0
  fi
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
# `conveyor.sh history misses [<card>]` (commands/history.sh): the misses fields (cachemisses() above) of the card
# record lines, archived ones and the ones `retry` moved out (allrecs() and olds(), lib/records.sh), a blocked line's
# from the failed step's fields it keeps (spent, block() in lib/push.sh), each cause with usd, the dollars its tokens
# cost to write to the cache again. With a card: {card, steps: [{step, time, model, misses}]}, each of its steps with
# misses, oldest first. With none: {since, cards, misses}, each cause summed over the steps with misses of the last 7
# days (CONVEYOR_NOW when set), cards the cards they are of. usd is priced by dashboard_limit.py cards (the pack's
# prices over the built-in table) at the model it prices the step at (its stats, else the model it asked for), at the
# 5-minute or 1-hour write price when the step's usage has its cache writes all of that one time; 0 for no tokens; null
# when the step wrote at both cache times or none (which time the misses wrote at is not known), or the pricing code
# does not price the whole tokens at one model (no price, or more than one model ran the step); a sum with one null is
# null, never the priced part. The lists go to jq and python on stdin: a week of steps is over the size of one argument.
missdetail() { # [<card>]
  local pp s p
  packget prices pp 2>/dev/null && [ -n "$pp" ] || pp='{}'
  s=$({ allrecs && olds; } 2>/dev/null | jq -cRn --arg c "${1:-}" '((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) - 7 * 86400 | todate) as $since
    | {since: $since, lines: ([inputs | fromjson? | objects | if .step == "blocked" then (.spent | objects) + {card, time} else . end
      | select((.misses | type) == "object" and (if $c == "" then (.time | type) == "string" and .time >= $since else .card == $c end))]
      | sort_by(.time))}') || return 1
  # One card a line and cause, in the order of .lines and of the causes: the cause's tokens as the step's cache writes,
  # with the step's model and stats, so the pricing code picks the model as it does for the step.
  p=$(jq -c --argjson pp "$pp" 'def num: if type == "number" then . else null end;
    {prices: $pp, cards: [.lines[] as $x | ($x.usage | objects // {}) as $u | ($u.write | num) as $w | ($u.write1h | num) as $h
      | ("prefix", "tool", "wait") as $k | ($x.misses[$k].tokens | num // 0) as $t
      | {steps: [{step: $x.step, model: $x.model, time: $x.time, stats: $x.stats, usage: (if $h == 0 and $w > 0 then {write: $t, write1h: 0}
          elif $w == 0 and $h > 0 then {write: 0, write1h: $t} else null end | if . then . + {input: 0, read: 0, output: 0} else . end)}]}]}' <<<"$s" \
    | python3 "$HERE/../.claude/scripts/dashboard_limit.py" cards 2>/dev/null) && [ -n "$p" ] || p=null
  # A cost is the price of the cause's tokens, whole, at one model; any other answer of the pricing code is null.
  printf '%s\n%s\n' "$p" "$s" | jq -cn --arg c "${1:-}" 'input as $p
    | def usd($i; $t): (($p | objects | .cards[$i]?.steps[0]?) // {}) as $q | ($q.pricedBy | objects // {} | [.[]]) as $b
        | if ($q.usd | type) == "number" and ($b | length) == 1 and $b[0].tokens? == $t then $q.usd else null end; input
    | [.lines | to_entries[] | .key as $i | .value | {step, time, model, misses: ([("prefix", "tool", "wait") as $k
      | ["prefix", "tool", "wait"] as $all | {($k): (.misses[$k] + {usd: (if .misses[$k].tokens == 0 then 0
        else usd($i * 3 + ($all | index($k)); .misses[$k].tokens) end)})}] | add)}] as $st
    | if $c != "" then {card: $c, steps: $st}
      else {since, cards: ([.lines[].card] | unique | length), misses: ([("prefix", "tool", "wait") as $k | {($k): ($st | map(.misses[$k])
        | {n: (map(.n) | add // 0), tokens: (map(.tokens) | add // 0),
           usd: (if any(.[]; .usd == null) then null else (map(.usd) | add // 0) * 10000 | round / 10000 end)})}] | add)} end'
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
