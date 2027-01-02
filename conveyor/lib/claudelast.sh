# SPDX-License-Identifier: Apache-2.0
# The card's last Claude, OpenCode, Codex or agy session, so that a fix session (a review fix, seat fix, or a test fix, seat
# testFix) or a mechanical gate fix on the
# builder seat (WARMRESUME: the project checks, lint, persisted-contract, zero-tests and trailer fixes), resumes it while its prompt cache is warm (session1(), lib/session.sh, which sources this file, as lib/push.sh
# does for claudepurge(), ocpurge() and agypurge()). <worktree>.claudelast is one JSON object: id (the session id its output names,
# SESSID for Claude, OCSESSID for OpenCode; a Codex session's thread_id, cxthread(); an agy session's conversation id,
# AGYCONVID), agent (claude, opencode, codex or antigravity),
# end (epoch seconds: for Claude its last answer's time, CLEND, else when the session ended), ctx (the context of its last answer that gives a usage: input, cache read and cache write tokens, null when its
# output shows none; for OpenCode its
# last step_finish's; for agy the input and cache reads of its last step that ended with a usage, agyuse (AGYUSE,
# lib/agy.sh) splitting either shape; a Codex session's input tokens of its last request, from the last token_count event of the session
# file Codex keeps, cxroll(), null when there is none), compacted (whether the session compacted its context: a Claude
# output's compact_boundary event (CPBOUND) in any try of the step, as session1() reads each try's output before the
# next try replaces it, or a compacted line in a Codex thread's session file; null when that cannot be read, and for
# OpenCode and agy; true for good once a turn of that session showed one), model, account (the account folder it ran on, "" for the default
# login and for OpenCode and agy; for a named Codex account, its resolved login home), step and told (the prompts that session was told, each turn's after the
# one before, for fixwarm()), and for a Claude session disallowed and proxyNow (the --disallowedTools builder()
# gave it, BUILDNOTOOLS; and whether it ran through
# the fallback proxy, PROXY_NOW, lib/control.sh; for warmping()), route and sysRulesHash (cltools(), for fixresume()
# and warmping()), and mu (the session's totals by model so far, CLMU, a
# ping's too; left out when no result gave them; for clbase()), and for an agy session agyTotal (the conversation's total
# usage so far in AGYUSE's form, agytotal(), for agybase()). It is written when a Claude, OpenCode, Codex or agy build, fix (on either seat)
# or rebase session ends, and removed when a session on another agent ends, or when the output names no id (for an
# OpenCode or agy session, no context either). It goes with the card's other worktree files (tidy(), lib/push.sh). A Codex
# session's file is kept while the record names it, for `codex exec resume`, and removed when the record goes or names
# another session (cxlastpurge()).
# FIXRESUMEAGE: the warm window for a non-Codex session, under the 5 minutes the card's
# sessions keep their prompt cache (CLAUDE_CODE_PROMPT_CACHE_TTL, card-settings.json), with room for the start.
# FIXRESUMECTX: and only one whose context is under this many tokens.
FIXRESUMEAGE=280 FIXRESUMECTX=120000
# OCIDRE: the form of an OpenCode session id the engine passes to `opencode run --session` and `opencode session
# delete` (letters, digits, _ and -); OCSESSID: the first such id an OpenCode output's events name (their sessionID).
OCIDRE='^[0-9A-Za-z_-]+$'
OCSESSID='first(inputs | fromjson? | objects | .sessionID | strings | select(test("'"$OCIDRE"'")))'
# OCANSWERED: whether an OpenCode output holds an answer of the model: a text, a tool call or a finished step.
OCANSWERED='any(inputs | fromjson? | objects; .type | IN("text", "tool_use", "step_finish"))'
# CPDEFS: the jq tests of a line that shows a session compacting its context: cpclaude, a Claude output's
# compact_boundary event; cpcodex, a Codex session file's compacted line. claudelast(), perf_streamread()
# (lib/perf.sh, which adds Claude's trigger auto), SESSIONREAD and CODEXREAD (lib/session.sh) read them.
CPDEFS='def cpclaude: .type == "system" and .subtype == "compact_boundary"; def cpcodex: .type == "compacted"; '
# CPBOUND: whether a Claude output shows its session compacting its context.
CPBOUND=$CPDEFS'any(inputs | fromjson? | objects; cpclaude)'
# CLUSE: the usage of a Claude output's last answer that gives one (one JSON object); nothing when none. CLCTXOF: the
# context of such a usage (input, cache read and cache write tokens); nothing when one is not a number. CLCTX: both,
# the context of that answer. warmping() reads CLUSE once for its cache check and its context.
CLUSE='[inputs | fromjson? | objects | select(.type == "assistant") | .message.usage? | objects] | last | objects'
CLCTXOF='[.input_tokens, .cache_read_input_tokens, .cache_creation_input_tokens] | select(all(type == "number")) | add'
CLCTX="$CLUSE | $CLCTXOF"
# CLMU: the session's totals by model so far a Claude output gives: its last result's modelUsage (one JSON object), as
# a resumed session's result counts each call before it too; nothing when none. CLMUDEF: its jq def clmu(f), of the
# results that f holds for (warmping(): the pinged session's alone).
CLMUDEF='def clmu(f): [inputs | fromjson? | objects | select(.type == "result" and f) | .modelUsage | objects] | last | objects; '
CLMU=$CLMUDEF'clmu(true)'
# ISOTS: the jq def ts, the seconds since 1970 (with their fraction) of an ISO-8601 UTC time a Claude or Codex event
# gives (2026-12-01T09:00:03.500Z, or with no fraction); nothing for any other value. claudelast(), cachemisses()
# (jq/misses.jq's secs) and perf_streamread() (lib/perf.sh) read it.
ISOTS='def ts: strings | capture("^(?<s>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?<f>\\.[0-9]+)?Z$")
    | (.s + "Z" | fromdate) + ("0" + (.f // "") | tonumber); '
# CLEND: the second (its fraction dropped) of a Claude output's last answer of the model (the timestamp of its last
# assistant event whose model is not <synthetic>, the note of an API error no model answered); nothing when none reads.
# The session's prompt cache was last written then, not when the CLI exited: its Stop hook may run long after.
CLEND=$ISOTS'[inputs | fromjson? | objects | select(.type == "assistant" and .message.model? != "<synthetic>") | .timestamp | ts] | last | numbers | floor'
claudelast() { # <worktree> <agent> <model> <account folder> <step> [<the prompt its last try was told>] [<the session ids of the step's earlier tries whose output showed a compaction (session1())>] [<tools: cltools() as the session started>] [<effort>]
  local id='' ctx='' roll='' cp='' old oc told='' tl='{}' mu='' at='' oat='' end=$EPOCHSECONDS e
  case $2 in
    # A Claude session's tools and route as it started (<tools>, which session1() read before it started), for
    # warmping() and fixresume(): not cltools() now, as the owner may have changed the route while it ran; none when
    # they were not read.
    claude) tl=$(jq -ce 'objects' <<<"${8:-}" 2>/dev/null) || tl='{}'
      id=$(jq -rRn "$SESSID" "$1.out" 2>/dev/null)
      ctx=$(jq -rRn "$CLCTX" "$1.out" 2>/dev/null); mu=$(jq -cRn "$CLMU" "$1.out" 2>/dev/null)
      cp=$(jq -Rn "$CPBOUND" "$1.out" 2>/dev/null); [ -z "$id" ] || [[ " ${7:-} " != *" $id "* ]] || cp=true
      # end: its last answer's time (CLEND), not the exit after its Stop hook; now when none reads or it is later than now.
      e=$(jq -rRn "$CLEND" "$1.out" 2>/dev/null); [[ $e =~ ^[0-9]+$ ]] && [ "$e" -le "$end" ] && end=$e
      # No usage on any of its answers (CLCTX: a session that ended on its question to the owner, an output cut short): on record
      # still, ctx null, so askowner() (lib/decision.sh) can resume it with the owner's answer; no fix resumes it
      # (fixresume()) and no ping warms it (warmdue()).
      [[ $ctx =~ ^[0-9]+$ ]] || ctx=null ;;
    opencode) id=$(jq -rRn "$OCSESSID" "$1.out" 2>/dev/null)
      ctx=$(jq -rRn '[inputs | fromjson? | objects | select(.type == "step_finish") | .part.tokens? | objects] | last
        | select(. != null) | [.input, .cache.read?, .cache.write?] | select(all(type == "number")) | add' "$1.out" 2>/dev/null)
      [[ $ctx =~ ^[0-9]+$ ]] || ctx=null ;;
    antigravity) id=$(jq -rRn "$AGYCONVID" "$1.out" 2>/dev/null)
      ctx=$(jq -rRn "$AGYUSE"'[inputs | fromjson? | objects | agydone] | last
        | select(. != null) | agyuse | .input + .read' "$1.out" 2>/dev/null)
      if [[ $ctx =~ ^[0-9]+$ ]]; then
        at=$(agyprev "$1" "$id") || at=''
        at=$(agytotal "$1.out" "$id" "${at:-null}")
      else ctx=null; fi ;;
    # A Codex thread with no context read (a try the API refused before a request ended) is on record too, ctx null,
    # so its session file stays for apitries()'s resume of a build or fix; no later step resumes it (fixresume()).
    codex) id=$(cxthread "$1.out") && roll=$(cxroll "$id" "$(cxacct_of "$1.out")") && [ -n "$roll" ] \
      && ctx=$(grep '"token_count"' "$roll" | tail -n 1 | jq -r '.payload.info.last_token_usage.input_tokens | numbers' 2>/dev/null) \
      && cp=$(jq -Rn "$CPDEFS"'any(inputs | fromjson? | objects; cpcodex)' "$roll" 2>/dev/null)
      [[ $ctx =~ ^[0-9]+$ ]] || ctx=null ;;
  esac
  [[ $cp =~ ^(true|false)$ ]] || cp=null
  # An init event alone gives no new context. Keep the last answered turn for the retry.
  if [ -n "${resumeRefused:-}" ] && [ "$cp" != true ]; then
    [ -n "$id" ] || return 0
    [ "$2" != claude ] || resumeid "$1.out" "$2" >/dev/null || return 0
  fi
  # The record of this same session before this turn (an owner's answer, askowner(); a resume of a build or a fix):
  # a compaction it had stays (this turn's output alone does not show it), and what it was told before goes first.
  old=$([ -n "$id" ] && jq -c --arg id "$id" 'objects | select(.id == $id)' "$1.claudelast" 2>/dev/null)
  if [ -n "$old" ]; then
    oc=$(jq -r '.compacted' <<<"$old"); told=$(jq -r '.told | strings' <<<"$old")
    { [ "$cp" = true ] || [ "$oc" = true ]; } && cp=true || { [ "$oc" = false ] || cp=null; }
    [ -n "$mu" ] || mu=$(jq -c '.mu | objects' <<<"$old" 2>/dev/null) # a turn with no result: the totals the session had stay
    oat=$(jq -c '.agyTotal | objects' <<<"$old" 2>/dev/null)
    [ -z "$oat" ] || at=$(agymax "$at" "$oat")
  fi
  told=${told:+$told$'\n\n'}${6:-}
  # The session file of the session the record named before, unless it is this one's.
  [ -n "$old" ] || cxlastpurge "$1"
  [ -n "$id" ] \
    && printf '%s' "$told" | jq -cRs --arg id "$id" --arg ag "$2" --argjson end "$end" --argjson ctx "$ctx" --argjson cp "$cp" --arg m "$3" --arg a "$4" --arg st "${5:-build}" --argjson tl "$tl" --argjson mu "${mu:-null}" \
      --argjson at "${at:-null}" --arg eff "${9:-}" --arg sig "${10:-}" '{id: $id, agent: $ag, end: $end, ctx: $ctx, compacted: $cp, model: $m, account: $a, step: $st, told: .} + $tl
        + (if $sig == "" then {} else {sig: $sig} end)
        + (if $ag == "claude" and $eff != "" then {effort: $eff} else {} end)
        + (if $mu == null then {} else {mu: $mu} end)
        + (if $at == null then {} else {agyTotal: $at} end)
        + (if $ag == "codex" and $cx.id == $id then {cxTotal: $cx.total} else {} end)' --argjson cx "${cxThread:-null}" >"$1.claudelast.new" 2>/dev/null \
    && mv -f "$1.claudelast.new" "$1.claudelast" || { rm -f "$1.claudelast" "$1.claudelast.new" "$roll"; }
}
# The thread a Codex stream opens with (the thread_id of its first thread.started event): letters, digits and dashes,
# else it fails.
cxthread() { # <events file>
  local id
  id=$(grep -m 1 '"thread.started"' "$1" 2>/dev/null) && id=$(jq -r '.thread_id // empty' <<<"$id" 2>/dev/null) && [[ $id =~ ^[0-9A-Za-z-]+$ ]] && printf '%s\n' "$id"
}
# Search the card home first. A thread started before isolation stays in its original home.
CXHOME=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/codex
CXACCTRE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
cxreviewhome() { printf '%s.tmp/codex\n' "$1"; } # <worktree>, under the private folder apitries creates
# Normalize a Codex account alias: "" for empty or "default", validated name otherwise; refuses reserved "review".
cxacct_norm() { # [account]
  local a=${1:-}
  case $a in
    ''|default) return 0 ;;
  esac
  if [[ ! $a =~ $CXACCTRE ]] || [ "${a,,}" = review ] || [ "${a,,}" = default ]; then
    echo "conveyor: invalid or reserved Codex account name '$a'" >&2
    return 1
  fi
  printf '%s\n' "$a"
}
# Per-account isolated card execution home: codex for default, codex-accounts/<name> for named accounts.
cxcardhome() { # [account]
  local a base=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor
  a=$(cxacct_norm "${1:-}") || return 1
  if [ -z "$a" ]; then printf '%s/codex\n' "$base"; else printf '%s/codex-accounts/%s\n' "$base" "$a"; fi
}
# Canonical protected directories that Codex credential homes may never sit inside.
_cx_is_inside() { # <canonical path> <canonical root>
  local r=${2%/}
  [ -n "$r" ] || r=/
  if [ "$r" = / ]; then [ "$1" = / ]; else [[ $1 == "$r" || $1 == "$r/"* ]]; fi
}
_cx_data_dir() {
  if [ -n "${VERSIONS:-}" ]; then printf '%s\n' "${VERSIONS%/*}"
  else printf '%s/conveyor\n' "${XDG_DATA_HOME:-$HOME/.local/share}"; fi
}
# Resolved credential/login home for a Codex account. Named accounts come strictly from host.json codexAccounts[];
# default checks optional codexAuthHome, else the non-card CODEX_HOME (or ~/.codex).
cxloginhome() { # [account]
  local a data d rc base u
  a=$(cxacct_norm "${1:-}") || return 1
  data=$(_cx_data_dir)
  if [ -n "$a" ]; then
    declare -F ctlask >/dev/null || { echo "conveyor: cannot resolve Codex account '$a' without ctlask" >&2; return 1; }
    d=$(ctlask codexdir host="$HOST" name="$a" home="$HOME" data="$data" st="${ST:-}") || {
      [ -z "$d" ] || echo "conveyor: $d" >&2
      return 1
    }
    printf '%s\n' "$d"
    return 0
  fi
  if [ -n "${HOST:-}" ] && [ -f "$HOST" ] && declare -F ctlask >/dev/null; then
    rc=0
    d=$(ctlask codexauth host="$HOST" home="$HOME" data="$data" st="${ST:-}") || rc=$?
    if [ "$rc" = 0 ] && [ -n "$d" ]; then printf '%s\n' "$d"; return 0; fi
    if [ "$rc" != 0 ] && [ -n "$d" ]; then echo "conveyor: $d" >&2; return 1; fi
  fi
  base=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor
  u=${CONVEYOR_CODEX_LOGIN_HOME:-${CODEX_HOME:-$HOME/.codex}}
  if [[ $u == "$base/codex" || $u == "$base/codex-accounts/"* || $u == *.tmp/codex ]]; then
    u=$HOME/.codex
  fi
  printf '%s\n' "$u"
}
# Account identity recorded in <worktree>.claudelast and matched by fixresume() ("" for default, resolved home for named).
cxacct_key() { # [account]
  local a
  a=$(cxacct_norm "${1:-}") || return 1
  [ -z "$a" ] || cxloginhome "$a"
}
# Verify <dir> is a dedicated credential-only directory safe to bind writable into Linux reviews.
cxcredcheck() { # <dir>
  local d=$1 real uid gid mode me root rroot entry name emode
  while [[ $d != / && $d == */ ]]; do d=${d%/}; done
  [ -n "$d" ] && [ ! -L "$d" ] && [ -d "$d" ] || {
    echo "conveyor: Codex credential home $d must be an existing non-symlink directory" >&2; return 1; }
  me=$(id -u)
  read -r uid gid mode <<<"$(p_owner "$d")" || { echo "conveyor: cannot inspect owner/mode of $d" >&2; return 1; }
  [ "$uid" = "$me" ] && [ "$mode" = 700 ] || {
    echo "conveyor: Codex credential home $d must be owned by you with mode 0700 (found uid=$uid mode=$mode)" >&2; return 1; }
  real=$(p_realpath "$d") || { echo "conveyor: cannot resolve $d" >&2; return 1; }
  for root in "${HOST:+${HOST%/*}}" "$(_cx_data_dir)" "${ST:-}" "${MAIN:-}" "${CARDS:-}"; do
    [ -n "$root" ] || continue
    rroot=$(p_realpath "$root" 2>/dev/null || printf '%s' "$root")
    if _cx_is_inside "$real" "$rroot"; then
      echo "conveyor: Codex credential home $d must not be inside protected path $rroot" >&2
      return 1
    fi
  done
  while IFS= read -r -d '' entry; do
    name=${entry##*/}
    case $name in
      auth.json)
        [ -f "$entry" ] && [ ! -L "$entry" ] || {
          echo "conveyor: $entry must be a regular non-symlink file" >&2; return 1; }
        read -r uid gid emode <<<"$(p_owner "$entry")" || { echo "conveyor: cannot inspect $entry" >&2; return 1; }
        [ "$uid" = "$me" ] && [ "$emode" = 600 ] || {
          echo "conveyor: $entry must be owned by you with mode 0600 (found uid=$uid mode=$emode)" >&2; return 1; } ;;
      auth.json.lock)
        [ -f "$entry" ] && [ ! -L "$entry" ] || {
          echo "conveyor: $entry must be a regular non-symlink file" >&2; return 1; }
        read -r uid gid emode <<<"$(p_owner "$entry")" || { echo "conveyor: cannot inspect $entry" >&2; return 1; }
        [ "$uid" = "$me" ] || { echo "conveyor: $entry must be owned by you (found uid=$uid)" >&2; return 1; } ;;
      *)
        echo "conveyor: Codex credential home $d contains non-credential entry '$name'; refusing to bind writable into review" >&2
        return 1 ;;
    esac
  done < <(find "$d" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  printf '%s\n' "$real"
}
# Resolve and verify the credential-only directory to bind writable into a Linux Codex review.
cxreviewcred() { # [account]
  local a user real
  a=$(cxacct_norm "${1:-}") || return 1
  user=$(cxloginhome "$a") || return 1
  if ! real=$(cxcredcheck "$user"); then
    echo "conveyor: Linux Codex review refuses to bind a general-purpose or unsafe credential directory ($user) writable; run 'conveyor.sh login codex --account <name>' or configure a dedicated mode-0700 credential-only codexAuthHome in host.json" >&2
    return 1
  fi
  printf '%s\n' "$real"
}
# Read the Codex account alias recorded in <worktree>.acct for <file>'s slot (.out or .events), else ${CXACCT:-}.
cxacct_of() { # <events or out file>
  local f=$1 wt slot='' rec=''
  case $f in
    *.events) wt=${f%.events} slot=events ;;
    *.out) wt=${f%.out} slot=out ;;
  esac
  if [ -n "$slot" ] && [ -s "$wt.acct" ]; then
    if declare -F acctsidecar_read >/dev/null; then
      rec=$(acctsidecar_read "$wt" "$slot" 2>/dev/null) || rec=''
    else
      rec=$(jq -ce --arg s "$slot" 'objects | .[$s] | objects' "$wt.acct" 2>/dev/null) || rec=''
    fi
    if [ -n "$rec" ] && [ "$(jq -r '.cli // ""' <<<"$rec" 2>/dev/null)" = codex ]; then
      jq -r '.account // ""' <<<"$rec" 2>/dev/null
      return 0
    fi
  fi
  printf '%s\n' "${CXACCT:-}"
}
cxroll() { # <thread id> [account]
  local d roll a='' dirs=() base=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor
  [[ ${1:-} =~ ^[0-9A-Za-z-]+$ ]] || return 1
  if [ $# -ge 2 ]; then
    a=$(cxacct_norm "$2") || return 1
    d=$(cxcardhome "$a") || return 1
    dirs=("$d")
    [ -n "$a" ] || dirs+=("${CODEX_HOME:-$HOME/.codex}")
  else
    a=$(cxacct_norm "${CXACCT:-}") || a=''
    dirs=("$CXHOME")
    [ -n "$a" ] || [ "$CXHOME" != "$base/codex" ] || dirs+=("${CODEX_HOME:-$HOME/.codex}")
  fi
  for d in "${dirs[@]}"; do
    [ -d "$d/sessions" ] || continue
    roll=$(find "$d/sessions" -type f -name "rollout-*-$1.jsonl" -print -quit) || return 1
    if [ -n "$roll" ]; then printf '%s\n' "$roll"; return 0; fi
  done
}
# Only card CLI children change home. A login renewed by codex login replaces the link target.
cxcardargs() { # [thread to resume] [account]
  local acct=${2-${CXACCT:-}} a user home roll
  a=$(cxacct_norm "$acct") || return 1
  user=$(cxloginhome "$a") || return 1
  if [[ ${CXHOME:-} == *.tmp/codex ]]; then
    home=$CXHOME
  else
    home=$(cxcardhome "$a") || return 1
  fi
  if [ -z "$a" ] && [ -n "${1:-}" ]; then
    roll=$(cxroll "$1" "") || return 1
    if [[ $roll == "$user/sessions/"* ]]; then
      codexargs && codexcompact
      return
    fi
  fi
  if [ -L "$home" ] || [ "$user" = "$home" ]; then
    echo "cannot isolate the Codex card home at $home" >&2
    return 1
  fi
  if [ -n "$a" ]; then
    [ ! -L "${home%/*}" ] && mkdir -p -m 700 "${home%/*}" || {
      echo "cannot isolate Codex accounts directory at ${home%/*}" >&2
      return 1
    }
  fi
  mkdir -p -m 700 "$home" || return 1
  if [ -e "$home/auth.json" ] && [ ! -L "$home/auth.json" ]; then
    echo "conveyor: $home/auth.json is a regular file, not a symlink to $user/auth.json; refusing to overwrite a possibly newer refreshed token" >&2
    return 1
  fi
  if [ "$(readlink "$home/auth.json" 2>/dev/null)" != "$user/auth.json" ]; then
    ln -sfn "$user/auth.json" "$home/auth.json" || return 1
  fi
  [ -n "$a" ] || export CONVEYOR_CODEX_LOGIN_HOME=$user
  CXHOME=$home
  export CODEX_HOME=$home
  codexargs && codexcompact
}
# The running total of the last token count in Codex session file <file> (its total_token_usage, one JSON object);
# nothing when it has none.
cxtotal() { grep '"token_count"' "$1" | jq -Rc 'fromjson? | select(.payload.type? == "token_count") | .payload.info.total_token_usage | objects' | tail -n 1; } # <file>
# The totals by model the Claude session <id> had before a try resumes it, as <worktree>.out.clbase ({id, total}),
# for SESSIONREAD (its named argument clb, clbaseof()), which takes them off the try's result's modelUsage (the
# session's totals so far): the larger of what <worktree>.out gives (CLMU: the step's try before, when it ran that
# session) and the mu of <worktree>.claudelast when it names that session (its last step, and each ping since), as a
# session's totals only grow. The file is removed first, and none is written with no <id> or no totals of it.
clbase() { # <worktree> [<session id>]
  local o='' r=''
  rm -f "$1.out.clbase"; [ -n "${2:-}" ] || return 0
  [ "$(jq -rRn "$SESSID" "$1.out" 2>/dev/null)" != "$2" ] || o=$(jq -cRn "$CLMU" "$1.out" 2>/dev/null)
  r=$(jq -c --arg id "$2" 'objects | select(.id == $id) | .mu | objects' "$1.claudelast" 2>/dev/null)
  jq -cn --arg id "$2" --argjson o "${o:-null}" --argjson r "${r:-null}" '[$o, $r | objects] | select(length > 0)
    | max_by([.[] | objects | .inputTokens?, .cacheCreationInputTokens?, .cacheReadInputTokens?, .outputTokens? | numbers] | add // 0)
    | {id: $id, total: .}' > "$1.out.clbase" 2>/dev/null
  [ -s "$1.out.clbase" ] || rm -f "$1.out.clbase"; return 0
}
# The totals the session of <output file> had before it resumed (<output file>.clbase, clbase()): one JSON object, else null.
clbaseof() { jq -cen 'first(inputs | objects)' "$1.clbase" 2>/dev/null || echo null; } # <output file>
# The prior agy conversation total saved in <worktree>.out.agybase when it names <id>; nothing otherwise.
agyprev() { jq -cn --arg id "$2" 'first(inputs | objects | select(.id == $id) | .total | objects)' "$1.out.agybase" 2>/dev/null; } # <worktree> <conversation id>
# The larger of two normalized agy totals (input + read + output).
agymax() { # <total JSON or empty> <total JSON or empty>
  jq -cn --argjson a "${1:-null}" --argjson b "${2:-null}" '[$a, $b | objects] | select(length > 0)
    | max_by(((.input | numbers) // 0) + ((.read | numbers) // 0) + ((.output | numbers) // 0))' 2>/dev/null
}
# The conversation total an agy output <file> of conversation <id> brings it up to, in AGYUSE's normalized form, given
# the prior total [prev] that <file> started from: prev plus the usage AGYREAD gives with agyb = {id, total: prev}.
# AGYREAD subtracts prev from a whole result (clamping at 0), keeps a cut-off output's DONE steps whole, and leaves
# usage out when a result has no whole usage; adding prev back yields the new total (never under prev) in each case.
agytotal() { # <output file> <conversation id> [prev JSON object]
  local p=${3:-null} b=null u
  [ "$p" = null ] || [ -z "$p" ] || b=$(jq -cn --arg id "$2" --argjson t "$p" '{id: $id, total: $t}' 2>/dev/null) || b=null
  u=$(jq -cRn --arg m '' --arg e '' --argjson s 0 --argjson agyb "$b" "$AGYREAD" "$1" 2>/dev/null | tail -n 1) || u=''
  jq -cn --argjson p "${p:-null}" --argjson u "${u:-null}" "$AGYUSE"'[$p, $u.usage? | objects] | select(length > 0) | agysum' 2>/dev/null
}
# The conversation total the agy session <id> had before a try resumes it, as <worktree>.out.agybase ({id, total}), for
# AGYREAD (its named argument agyb, agybaseof()), which takes it off the try's result usage: the larger of what
# <worktree>.out brought <id> up to (agytotal(), starting only from the earlier <worktree>.out.agybase if it named <id>)
# and the agyTotal of <worktree>.claudelast when it names <id>. Removed first, and none is written with no <id> or no total.
agybase() { # <worktree> [<conversation id>]
  local o='' r='' op='' m
  if [ -n "${2:-}" ]; then
    op=$(agyprev "$1" "$2") || op=''
    [ "$(jq -rRn "$AGYCONVID" "$1.out" 2>/dev/null)" != "$2" ] || o=$(agytotal "$1.out" "$2" "${op:-null}")
    r=$(jq -c --arg id "$2" 'objects | select(.id == $id) | .agyTotal | objects' "$1.claudelast" 2>/dev/null)
  fi
  rm -f "$1.out.agybase"; [ -n "${2:-}" ] || return 0
  m=$(agymax "$o" "$r") && [ -n "$m" ] && jq -cn --arg id "$2" --argjson t "$m" '{id: $id, total: $t}' > "$1.out.agybase" 2>/dev/null
  [ -s "$1.out.agybase" ] || rm -f "$1.out.agybase"; return 0
}
# The conversation total the agy session of <output file> had before it resumed (<output file>.agybase, agybase()): one JSON object, else null.
agybaseof() { jq -cen 'first(inputs | objects)' "$1.agybase" 2>/dev/null || echo null; } # <output file>
# The session file Codex keeps of the stream <events file> (its thread, cxthread()); nothing when there is none yet:
# a review's running total (watch(), lib/session.sh), and a card's context now (busy_context(), lib/busy.sh).
rollout() { # <events file>
  local id home acct=''
  id=$(cxthread "$1") || return 0
  acct=$(cxacct_of "$1") || acct=''
  # Work now and stopped() read the stream outside the review's shell.
  if [[ $1 == *.events ]]; then
    home=$(cxreviewhome "${1%.events}")
    if [ -d "$home" ]; then
      CXHOME=$home CXACCT=$acct cxroll "$id" && return 0
    fi
  fi
  cxroll "$id" "$acct"
}
# Removes the session file of the Codex session <worktree>.claudelast names (none for a Claude or OpenCode record): before
# the record goes or names another session (claudelast(), tidy() through claudepurge(), a block in lib/push.sh). Never fails.
cxlastpurge() { # <worktree>
  local id acct=''
  id=$(jq -r 'objects | select(.agent == "codex") | .id | strings' "$1.claudelast" 2>/dev/null) && [ -n "$id" ] || return 0
  acct=$(cxacct_of "$1.out") || acct=''
  rm -f "$(cxroll "$id" "$acct")" 2>/dev/null || :
}
# The session id a fix on <agent> (claude by default, opencode, codex or antigravity), <model> and <account folder> resumes: the one
# <worktree>.claudelast names when that session ran on the same agent (a record with no agent is a Claude one), model
# and account folder, within the age limit (1800s on the launch path for claude and antigravity without .p2warm,
# CODEX_RESUME_AGE for codex, FIXRESUMEAGE otherwise), with no known compaction and context under FIXRESUMECTX. An interrupted
# fix can outlast the cache or lack a context count before its first request ends. Otherwise a missing count gives
# nothing, and the fix starts fresh (a missing file, one that is not one JSON object, an id that is not of letters,
# digits and dashes, or for OpenCode and agy not of OCIDRE's form). With <tools> given (session1(), lib/session.sh:
# cltools() of the session about to start), a Claude session is resumed only when its record holds
# the same disallowed, proxyNow, route and sysRulesHash. Other tools or another route miss the prompt cache.
# If the static rules change, a resume would reuse the old system prompt. A record
# with no such fields, or a <tools> that is not one JSON object, starts fresh. With no <tools> (fixcanresume()) they
# are not read.
_fixresume_age() { # <worktree> <agent> [launch]; sets caller's local age
  age=$FIXRESUMEAGE
  if [ "${3:-}" = launch ] && [ ! -e "$1.p2warm" ]; then
    case "${2:-claude}" in claude|antigravity) age=1800 ;; esac
  fi
  [ "${2:-claude}" != codex ] || age=$CODEX_RESUME_AGE
}
_fixresume_tl() { # [<tools>]; sets caller's local tl
  tl=null
  [ $# -lt 1 ] || tl=$(jq -ce 'objects | select(keys == ["disallowed", "proxyNow", "route", "sysRulesHash"])' <<<"$1" 2>/dev/null) || tl=false
}
fixresume() { # <worktree> <model> <account folder> [agent: claude (the default), opencode, codex or antigravity] [<tools>] [interrupted fix] [launch] [expected_sig]
  local tl=null age
  _fixresume_age "$1" "${4:-claude}" "${7:-}"
  [ "${4:-claude}" != claude ] || [ $# -lt 5 ] || _fixresume_tl "$5"
  jq -rs --arg m "$2" --arg a "$3" --arg ag "${4:-claude}" --arg ore "$OCIDRE" --argjson now "$EPOCHSECONDS" --argjson age "$age" --arg retry "${6:-}" --argjson cx "$FIXRESUMECTX" --argjson tl "$tl" --arg sig "${8:-}" \
    'select(length == 1) | .[0] | objects
      | select((.agent // "claude") == $ag and ($ag == "claude" or $ag == "opencode" or $ag == "codex" or $ag == "antigravity")
        and (.id | type) == "string" and (.id | test(if $ag == "opencode" or $ag == "antigravity" then $ore else "^[0-9A-Za-z-]+$" end)) and .model == $m and .account == $a
        and ($ag != "claude" or $sig == "" or (.sig // "") == "" or .sig == $sig)
        and (.end | type) == "number" and ($retry != "" or $now - .end <= $age) and .compacted != true
        and (((.ctx | type) == "number" and .ctx < $cx) or ($retry != "" and has("ctx") and .ctx == null))
        and ($ag != "claude" or $tl == null or (has("route") and {disallowed, proxyNow, route, sysRulesHash} == $tl))) | .id' "$1.claudelast" 2>/dev/null
}
# Why fixresume() returned empty for the same arguments (only called on a cold fallback, never on the happy path):
# missing, agent, model, account, sig, age, compacted, ctx or tools.
fixresumemiss() { # <worktree> <model> <account folder> [agent] [<tools>] [interrupted fix] [launch] [expected_sig]
  [ -s "$1.claudelast" ] || { echo missing; return 0; }
  local tl=null age why
  _fixresume_age "$1" "${4:-claude}" "${7:-}"
  [ "${4:-claude}" != claude ] || [ $# -lt 5 ] || _fixresume_tl "$5"
  why=$(jq -rs --arg m "$2" --arg a "$3" --arg ag "${4:-claude}" --arg ore "$OCIDRE" --argjson now "$EPOCHSECONDS" --argjson age "$age" --arg retry "${6:-}" --argjson cx "$FIXRESUMECTX" --argjson tl "$tl" --arg sig "${8:-}" \
    'if length != 1 or (.[0] | type) != "object" then "missing"
      else .[0]
        | if ($ag == "claude" or $ag == "opencode" or $ag == "codex" or $ag == "antigravity") | not then "agent"
          elif (.agent // "claude") != $ag then "agent"
          elif (.id | type) != "string" or ((.id | test(if $ag == "opencode" or $ag == "antigravity" then $ore else "^[0-9A-Za-z-]+$" end)) | not) then "missing"
          elif .model != $m then "model"
          elif .account != $a then "account"
          elif $ag == "claude" and $sig != "" and (.sig // "") != "" and .sig != $sig then "sig"
          elif (.end | type) != "number" then "missing"
          elif $retry == "" and $now - .end > $age then "age"
          elif .compacted == true then "compacted"
          elif (((.ctx | type) == "number" and .ctx < $cx) or ($retry != "" and has("ctx") and .ctx == null)) | not then "ctx"
          elif $ag == "claude" and $tl != null and ((has("route") and {disallowed, proxyNow, route, sysRulesHash} == $tl) | not) then "tools"
          else "missing" end
      end' "$1.claudelast" 2>/dev/null)
  printf '%s\n' "${why:-missing}"
}
# The tools and route of a Claude session that starts now, one JSON object: disallowed (the --disallowedTools builder()
# gives it, BUILDNOTOOLS), proxyNow (whether it runs through the fallback proxy, PROXY_NOW, lib/control.sh)
# and route (the route proxyenv() gives it now: proxyroute()'s word, "" when no proxy is set, and for "proxy" the
# claudeProxy it goes through, claudeproxy(), with no roles: its kind, baseUrl, key names and toolSearch).
# sysRulesHash is the SHA-256 of the exact --append-system-prompt argument, or null without it.
# session1() (lib/session.sh) reads it before the session starts: claudelast() records that, and fixresume() compares
# it. Fails when the route is "proxy" and its claudeProxy cannot be read.
cltools() { # <worktree>
  local r p='' hash=''
  [ -z "${SYSRULES:-}" ] || hash=$(printf '%s' "$SYSRULES" | p_sha256) || return 1
  proxypack; r=$(proxyroute); [ "$r" != proxy ] || p=$(claudeproxy)
  jq -cne --arg hash "$hash" --arg d "$BUILDNOTOOLS" --arg pn "${PROXY_NOW:-}" --arg r "$r" --arg p "$p" \
    '{sysRulesHash: (if $hash == "" then null else $hash end), disallowed: $d, proxyNow: ($pn != ""), route: (if $r == "proxy" then $p | fromjson | objects | del(.roles) else $r end)}' 2>/dev/null
}
# What a session on a seat's <agent> and <model> runs with, and fixresume() matches: its model (a Codex model named by
# its family is the newest of it: codexmodel()), its account folder (a Claude session's is ACCT's: acctenv(); a Codex
# session's is CXACCT's resolved login home via cxacct_key(), "" for default; OpenCode and agy run on none) and
# fixresume()'s agent (claude for each other agent), a line each. session1() (lib/session.sh) and fixcanresume() read
# it. Fails, printing why, when the model or the folder cannot be worked out.
seatroute() { # <agent> <model>
  local m=$2 d='' a=$1
  case $1 in
    opencode|antigravity) ;;
    codex) m=$(codexmodel "$m") || { echo "$m"; return 1; }
      d=$(cxacct_key "${CXACCT:-}") || { echo "$d"; return 1; } ;;
    *) a=claude; d=$(acctenv "$ACCT") || { echo "$d"; return 1; } ;;
  esac
  printf '%s\n%s\n%s\n' "$m" "$d" "$a"
}
# Whether a review fix (or with <seat> testFix, a test fix) of <worktree> now would resume its warm session: that seat
# (seat()) read as session1() reads it (seatroute()), and fixresume() names a session for it. Fails when the seat cannot
# be read, or no session is warm. afterreview() (lib/card.sh) asks it of the fix seat before a review's new-p2 stop: a
# warm session fixes the P2s in one round, once a card; warmdue() asks it of either seat before each keep-warm ping.
fixcanresume() { # <worktree> [<seat: fix (the default) or testFix>]
  local s model agent r
  s=$(seat "${2:-fix}" 2>/dev/null) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || return 1
  { read -r model; read -r s; read -r agent; } <<<"$r"
  [ -n "$(fixresume "$1" "$model" "$s" "$agent")" ]
}
# A Done-when repair needs only the last turn of the session fixresume selected. Other deltas require
# that the session still holds <card prompt> whole: its record says it never compacted
# (compacted false) and it was told that card prompt as it is now (told), each with its attempts section taken out
# (attemptsout(), lib/attempts.sh), as a fix prompt replaces that section and the delta carries it as it is now. A fix
# that resumes it (fixresume()) is then told only its delta (session1()'s dw); one whose
# compaction is not known (null, a missing field, an OpenCode or agy one), one told another card prompt (a main-red
# card's issue that changed, redbrief(), or rules from newer code, switchcode(), lib/card.sh), an empty card prompt,
# or a missing or bad record gets the whole prompt.
fixwarm() { # <worktree> <card prompt>
  [ "${REPLYFIX:-}" != 1 ] || return 0
  local t c
  t=$(jq -rse 'if length == 1 and (.[0] | type == "object" and .compacted == false and (.told | type == "string")) then .[0].told else error("no") end' "$1.claudelast" 2>/dev/null) || return 1
  local prefix=${SYSRULES:+$SYSRULES$'\n\n'}
  c=$(attemptsout "${2#"$prefix"}"); t=$(attemptsout "$t")
  [ -n "$c" ] && [[ $t == *"$c"* ]]
}
# Keep-warm pings: from the end of a card's session through the checks before its review, and while its review and judge
# run (warmon(), below), the session a fix would resume is
# asked for one short answer once it has been idle FIXWARMPING seconds (the pack's tunables.fixWarmPing, tunables(),
# lib/prompts.sh; 0 or unset: none), so its prompt cache (CLAUDE_CODE_PROMPT_CACHE_TTL) is still warm when the fix
# starts. WARMPROMPT: what a ping is told; WARMWAIT: the seconds a ping may run.
WARMPROMPT='Reply with the one word OK.' WARMWAIT=120
# The seconds until the session <worktree>.claudelast names is due a ping (0: now): a Claude session (a record with no
# agent is one) of the shape fixresume() resumes (an id of letters, digits and dashes, a model, an account folder, a
# context under FIXRESUMECTX), still warm (it ended FIXRESUMEAGE seconds ago or less), whose tools are on record (a
# disallowed that is not empty, an mcp that is an object or null) with its route (a proxyNow true or false), is due
# FIXWARMPING seconds after it ended. Fails for any other record (an OpenCode, Codex or agy one, a context at or over
# FIXRESUMECTX, a cold one, one with no tools or route on record: a ping with other tools misses the session's cache),
# a missing file or one that is not one JSON object, a
# FIXWARMPING of 0 or not a whole number, and a session neither a review fix nor a test fix would resume
# (fixcanresume() of the fix and the testFix seat: each runs another agent, model or account, or cannot be read), as a
# ping of it buys nothing.
warmdue() { # <worktree>
  # The worker inherited CARDCTL, but a fix reads the live rule in session1().
  ctl | jq -e '.fixSession == "resume"' >/dev/null || return 1
  [[ ${FIXWARMPING:-} =~ ^[0-9]+$ ]] && [ "$FIXWARMPING" -gt 0 ] && { fixcanresume "$1" || fixcanresume "$1" testFix; } || return 1
  jq -es --argjson now "$EPOCHSECONDS" --argjson p "$FIXWARMPING" --argjson age "$FIXRESUMEAGE" --argjson cx "$FIXRESUMECTX" \
    'select(length == 1) | .[0] | objects
      | select((.agent // "claude") == "claude" and (.id | type) == "string" and (.id | test("^[0-9A-Za-z-]+$")) and (.model | type) == "string"
        and (.account // "" | type) == "string" and (.end | type) == "number" and $now - .end <= $age and (.ctx | type) == "number" and .ctx < $cx
        and (.disallowed | type) == "string" and .disallowed != "" and (.mcp | type | IN("object", "null")) and (.proxyNow | type) == "boolean")
      | [.end + $p - $now, 0] | max | floor' "$1.claudelast" 2>/dev/null
}
# One ping of the session <worktree>.claudelast names: `claude -p --resume <id> --max-turns 1`, on its model and
# account folder, with the tools that session had (its record's disallowed as --disallowedTools;
# --append-system-prompt for full builds that used it, or --tools and --system-prompt for
# lean builds): the tools and the system
# prompt are part of the prompt cache's key, so a ping with other ones would not keep the
# session's cache warm. It runs on the builder's route (PROXY_ROLE builder, and the fallback proxy, PROXY_NOW, when its
# record's proxyNow is true), only while the route and sysRulesHash still match the record (else it sends nothing
# and fails), and the card's settings with every hook off (disableAllHooks: the Stop hook would run the
# card's lint again), in --permission-mode default, with the card's restrictions (permissions deny and ask) and none of
# its grants (allow, defaultMode, additionalDirectories): the ping may grant nothing the card's settings do not, and
# lose no rule they refuse with. With the card's guards off, no tool that asks for a permission (Bash, Edit, Write, an
# MCP tool) may run, as a headless session refuses each one, and a read the card denies stays denied. Told
# WARMPROMPT, under WARMWAIT seconds. Its fields
# (SESSIONREAD: model, sec, tokens, usage, stats), with ok and pingedAt (when it ended: warmstop() records it once the
# judge has run, and the Board draws the ping's bar to end there), go as one line to <worktree>.warm, for warmstop().
# When it answered (a result that is no error, of that same session) and its last answer read the session's cache
# (positive read covering the write and half the prior context), the record's end is now, its ctx that answer's context (CLCTX) and its mu the
# session's totals with the ping's (when the ping's result gives them), so a fix after
# the review resumes it (fixresume()). Fails, with ok false and its reason, when it did not: the record keeps its end
# and ctx, and takes only that mu (when a result of the session gives it). A shared prefix can survive a cold rebuild.
warmping() { # <worktree>
  local id m a b pe f ok=false ctx o=$1.warm.out d pn rd why cb mu u='' rt eff prior SYSRULES=''
  eff=$(jq -er 'if .effort == null then "" else .effort | strings end' "$1.claudelast") &&
    prior=$(jq -e 'if .ctx == null then 0 else .ctx | numbers end' "$1.claudelast") || return 1
  id=$(jq -r .id "$1.claudelast" 2>/dev/null) && m=$(jq -r .model "$1.claudelast" 2>/dev/null) && a=$(jq -r '.account // ""' "$1.claudelast" 2>/dev/null) \
    && d=$(jq -er '.disallowed | strings | select(. != "")' "$1.claudelast" 2>/dev/null) \
    && pn=$(jq -re '.proxyNow | booleans | if . then "1" else "" end' "$1.claudelast" 2>/dev/null) || return 1
  b=$EPOCHSECONDS; why="the ping got no answer of the session it resumed"; : > "$o"
  # rt: the route the session ran on (its record's); the ping runs only when cltools() gives that route now, as a ping on
  # another one would resume the session across routes and miss its cache.
  if jq -e '.sysRulesHash != null' "$1.claudelast" >/dev/null; then
    SYSRULES=$(sysrules "${1##*/}") || { echo "$SYSRULES" >&2; return 1; }
    syssize "$SYSRULES" || SYSRULES=''
  fi
  if ! rt=$(PROXY_ROLE=builder PROXY_NOW=$pn cltools "$1") ||
    ! jq -e --argjson t "$rt" '.route != null and .route == $t.route' "$1.claudelast" >/dev/null; then
    why="the route has changed since the session ran: a ping on the new one would not keep its cache"
  elif ! jq -e --argjson t "$rt" '.sysRulesHash == $t.sysRulesHash' "$1.claudelast" >/dev/null; then
    why="the system rules changed since the session ran. A ping would miss its cache"
  else ( cd "$1" && PROXY_ROLE=builder PROXY_NOW=$pn proxyenv "$(jq -ce '.route' <<<"$rt")" && acctrun "$a" || exit 1; claudedyn; s=(); ! j=$(jq -ce 'objects | .disableAllHooks = true | .permissions = ((.permissions // {}) | objects | {deny: (.deny // []), ask: (.ask // [])})' "$1.settings" 2>/dev/null) || s=(--settings "$j")
    sa=()
    [ -z "$eff" ] || sa+=(--effort "$eff")
    [ -z "$SYSRULES" ] || sa+=(--append-system-prompt "$SYSRULES")
    ! buildlean || { l=$(leansystem) || exit 1; sa+=(--tools "$LEANTOOLS" --system-prompt "$l"); } # the tools and system prompt of a card's Claude session with the rule Build prompt lean (lib/buildprompt.sh), as session1() starts each
    exec timeout --kill-after=5 "$WARMWAIT" claude -p --resume "$id" --max-turns 1 --model "$m" --permission-mode default --disallowedTools "$d" --setting-sources "" --strict-mcp-config "${sa[@]}" "${s[@]}" \
      --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" <<<"$WARMPROMPT" > "$o" 2>/dev/null 8>&- ); fi
  pe=$EPOCHSECONDS # the ping's end, before its output is read: that read may cross a second
  ! jq -Rne --arg id "$id" 'any(inputs | fromjson? | objects; .type == "result" and .is_error == false and .session_id == $id)' "$o" >/dev/null 2>&1 || ok=true
  if [ "$ok" = true ]; then
    u=$(jq -cRn "$CLUSE" "$o" 2>/dev/null) # its last answer's usage (CLUSE), for this check and the context below
    rd=$(jq -r '[(.cache_read_input_tokens | numbers), (.cache_creation_input_tokens | numbers)] | select(length == 2) | "\(.[0]) \(.[1])"' <<<"$u" 2>/dev/null)
    [[ $rd =~ ^[0-9]+\ [0-9]+$ ]] || { ok=false; why="the ping's answer has no cache read and cache write tokens"; }
    if [ "$ok" = true ] && ! jq -en --argjson r "${rd%% *}" --argjson w "${rd##* }" --argjson c "$prior" '$r > 0 and $r >= $w and $r * 2 >= $c' >/dev/null; then
      ok=false
      why="the ping found a cold cache (read ${rd%% *}, write ${rd##* }, prior context $prior tokens)"
    fi
  fi
  # clb: the session's totals before the ping (the record's mu), which its stats.byModel leaves out (sessionread.jq)
  cb=$(jq -c 'if (.mu | type) == "object" then {id, total: .mu} else null end' "$1.claudelast" 2>/dev/null) && [ -n "$cb" ] || cb=null
  f=$(jq -cRn --arg m "$m" --arg e "" --argjson s "$((pe - b))" --argjson clb "$cb" "$SESSIONREAD" "$o" 2>/dev/null | tail -n 1)
  jq -e 'objects' <<<"$f" >/dev/null 2>&1 || f=$(jq -cn --arg m "$m" --argjson s "$((pe - b))" '{model: $m, sec: $s, unread: "the ping output could not be read"}')
  jq -c --argjson ok "$ok" --arg why "$why" --argjson e "$pe" 'del(.ok, .cause, .causeKind, .effort) + {ok: $ok, pingedAt: ($e | todate), cli: "claude"} + (if $ok then {} else {reason: $why} end)' <<<"$f" >> "$1.warm" 2>/dev/null # cli: a ping resumes a Claude Code session, on claude
  # mu: the session's totals with the ping's (the last result of that session's modelUsage), for the next resume
  # (clbase()), recorded when the ping failed too: a fix may still resume the session (fixresume()), and its totals then
  # count the ping's tokens.
  mu=$(jq -cRn --arg id "$id" "$CLMUDEF"'clmu(.session_id == $id)' "$o" 2>/dev/null)
  if [ "$ok" != true ]; then
    [ -z "$mu" ] || { jq -c --argjson mu "$mu" '.mu = $mu' "$1.claudelast" > "$1.claudelast.new" 2>/dev/null && mv -f "$1.claudelast.new" "$1.claudelast"; } || rm -f "$1.claudelast.new"
    return 1
  fi
  ctx=$(jq -r "$CLCTXOF" <<<"$u" 2>/dev/null)
  jq -c --argjson e "$EPOCHSECONDS" --arg c "$ctx" --argjson mu "${mu:-null}" '.end = $e | if $c | test("^[0-9]+$") then .ctx = ($c | tonumber) else . end | if $mu == null then . else .mu = $mu end' "$1.claudelast" > "$1.claudelast.new" 2>/dev/null \
    && mv -f "$1.claudelast.new" "$1.claudelast" || { rm -f "$1.claudelast.new"; return 1; }
}
# Pings the session <worktree>.claudelast names each time it is due (warmdue()), at most twice, then ends: run in the
# background (warmon()) after a session or for one review pass. A TERM (warmstop()) ends it at once in a wait, and after
# the end of a ping it is in, so that ping's line and record are whole. It runs while <worktree>.warm.live is there
# (warmon() writes it): a warmon() for a review renames it <worktree>.warm.again, and on its next turn (after a ping it
# is in) this worker takes it back and has two pings again, counted from then. It ends only by removing
# <worktree>.warm.live: when warmon() renamed it first, that removal fails, and the worker goes on with its two new pings.
keepwarm() { # <worktree>
  local n=0 d sp='' stop=''
  trap 'stop=1; [ -z "$sp" ] || kill "$sp" 2>/dev/null' TERM
  while [ -z "$stop" ]; do
    ! mv -f "$1.warm.again" "$1.warm.live" 2>/dev/null || n=0 # a review began (warmon()): two pings of its own
    if [ "$n" -lt 2 ] && d=$(warmdue "$1") && [[ $d =~ ^[0-9]+$ ]]; then
      if [ "$d" -gt 0 ]; then sleep "$d" & sp=$!; [ -n "$stop" ] || wait "$sp"; kill "$sp" 2>/dev/null; sp=''; continue; fi
      [ -z "$stop" ] || return 0 # stop: a TERM that came while warmdue() ran
      if warmping "$1"; then n=$((n + 1)); else n=2; fi; continue # a ping that failed sends no more, unless a review begins
    fi
    rm "$1.warm.live" 2>/dev/null && return 0
    [ -e "$1.warm.again" ] || return 0 # neither file: none to take back
  done
}
# Ends the keepwarm() <pid> of <worktree> (a ping it is in ends first, under WARMWAIT), records each ping's line as a
# step warm of <card> <issue> (warmrec()), and removes the ping's files.
warmstop() { # <card> <issue> <worktree> <pid>
  kill -TERM "$4" 2>/dev/null; wait "$4" 2>/dev/null
  warmrec "$1" "$2" "$3"
  rm -f "$3.warm" "$3.warm.out" "$3.warm.live" "$3.warm.again"; return 0
}
# Records each ping's line of <worktree>.warm as a step warm of <card> <issue> (result ok, else failed with its
# reason), then empties the file, so no line is recorded twice: warmstop(), and stopped() (lib/session.sh) for a card
# that `control stop` ended.
warmrec() { # <card> <issue> <worktree>
  local f
  while IFS= read -r f; do
    record "$1" "$2" warm "$(jq -r 'if .ok then "ok" else "failed" end' <<<"$f")" "$(jq -c 'del(.ok)' <<<"$f")"
  done < <(jq -c 'objects' "$3.warm" 2>/dev/null)
  [ ! -e "$3.warm" ] || : > "$3.warm"
}
# A card's one keep-warm handle, kwp (card()'s local, lib/card.sh): "<pid> <the shell that started it (BASHPID)> <card>
# <issue> <worktree>". For Fix session resume, warmon() starts keepwarm() once a build, fix or rebase session's checks hold
# (checked(), lib/donewhen.sh), so the pings run through the checks before the review too, and again for a review (cardreview()). A keepwarm() of this shell
# still running for <worktree> is kept, and given two new pings (it takes <worktree>.warm.again, keepwarm()): one kept
# from the checks could have spent its two before the review began, and a long review then ended past FIXRESUMEAGE. It
# is not stopped, so the review waits for no ping in flight, and its warm lines stay in <worktree>.warm, so none is
# recorded after the review's start (stopped(), lib/session.sh, reads the review's usage only while its start is the
# card's last line). One that has ended is joined, and a new one starts; its lines too stay for the next warmoff().
# warmoff() ends and joins it (warmstop()) before each build, fix or rebase session (began(), lib/card.sh), the
# removal of its files (tidy(), lib/push.sh), a card's end line (record(), lib/records.sh) and card()'s return, so no ping writes <worktree>.claudelast beside a
# session and none outlives the card. Only the shell that started it ends it: a subshell cannot wait for it, and
# would leave the ping running beside the session. With <card>, only that card's.
warmon() { # <card> <issue> <worktree>
  jq -e '.fixSession == "resume"' <<<"${CARDCTL:-$(ctl)}" >/dev/null || return 0
  local p o w; read -r p o _ _ w <<<"${kwp:-}"
  if [ -n "${kwp:-}" ] && [ "$o" = "$BASHPID" ] && [ "$w" = "$3" ]; then
    while :; do # its worker runs while it has either file (keepwarm()); with neither, it has ended or is ending
      mv -f "$3.warm.live" "$3.warm.again" 2>/dev/null && return 0
      [ ! -e "$3.warm.again" ] || return 0; [ -e "$3.warm.live" ] || break
    done
    kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null # with no file it is in no ping: a TERM ends at once one that is not ending
  else warmoff; fi
  rm -f "$3.warm.again"; : > "$3.warm.live"; keepwarm "$3" >/dev/null 2>&1 8>&- & kwp="$! $BASHPID $1 $2 $3"
}
warmoff() { # [<card>]
  local p o c i w; [ -n "${kwp:-}" ] || return 0; read -r p o c i w <<<"$kwp"
  [ "$o" = "$BASHPID" ] && [ "${1:-$c}" = "$c" ] || return 0
  kwp=''; warmstop "$c" "$i" "$w" "$p"
}
# The session id a build or fix cut off (a stall, or an API refusal) resumes, from its output <file>: the one a Claude output
# names (SESSID) when it holds an answer of the model (an assistant event whose model is not <synthetic>, the name
# Claude Code gives the note of an API error no model answered), an OpenCode output names (OCSESSID) when it holds
# an answer of the model (OCANSWERED: a text, a tool call or a finished step), or a Codex stream's thread (cxthread())
# when it holds an item other than an error (such as the note of hooks Codex starts with), or the conversation an agy
# output names (AGYCONVID) when it holds a step of the model (a step_update of a tool call or an agent_response); else
# nothing, and it fails (a session cut off before its first answer holds no task).
resumeid() { # <output file> <agent>
  local id=''
  case $2 in
    claude) jq -Rne 'any(inputs | fromjson? | objects; .type == "assistant" and .message.model? != "<synthetic>")' "$1" >/dev/null 2>&1 && id=$(jq -rRn "$SESSID" "$1" 2>/dev/null) ;;
    opencode) jq -Rne "$OCANSWERED" "$1" >/dev/null 2>&1 && id=$(jq -rRn "$OCSESSID" "$1" 2>/dev/null) ;;
    antigravity) jq -Rne 'any(inputs | fromjson? | objects; .event == "step_update" and (.step_update | objects | .step_type | IN("tool", "agent_response")))' "$1" >/dev/null 2>&1 \
      && id=$(jq -rRn "$AGYCONVID" "$1" 2>/dev/null) ;;
    codex) jq -Rne 'any(inputs | fromjson? | objects; (.type == "item.started" or .type == "item.completed") and .item.type? != "error")' "$1" >/dev/null 2>&1 && id=$(cxthread "$1") ;;
    *) return 1 ;;
  esac
  [ -n "$id" ] && printf '%s\n' "$id"
}
# APIRESUMED limits the interrupted-session brief. A continued fix can still reuse its
# session when another refusal leaves no retry id. Its transcript includes the build.
warmretry() {
  [ -n "${APIRESUME:-}" ] && jq -e '.resumedFix' <<<"$APIUSED" >/dev/null
}
# A fix retry with the interrupted-session brief needs an answer and a matching session on the current seat.
retryid() { # <worktree> <agent> <step> <fix rule> <model> <account folder> <tools> [expected_sig]
  local id
  case $3 in
    build) buildresume "$1" "$2" "$6" "${8:-}" "$5" "$7" ;;
    fix) [ "$4" != fresh ] && id=$(resumeid "$1.out" "$2") &&
      [ "$id" = "$(fixresume "$1" "$5" "$6" "$2" "$7" retry "" "${8:-}")" ] && printf '%s\n' "$id" ;;
    *) return 1 ;;
  esac
}
# The session a Claude, OpenCode, Codex or agy build try in <worktree> cut off resumes: resumeid() on its output.
# Verifies <worktree>.acct / <worktree>.claudelast matches (cli, account, sig, model, route) so a retry never crosses accounts or routes.
buildresume() { # <worktree> <agent> [account folder] [expected_sig] [model] [tools]
  local id s_cli s_acct s_sig sd cd_cur clrt=null
  id=$(resumeid "$1.out" "$2") || return 1
  if [ "$2" = claude ] && [ -s "$1.acct" ] && [ $# -ge 3 ]; then
    s_cli=$(jq -r '.out.cli // ""' "$1.acct" 2>/dev/null || :)
    s_acct=$(jq -r '.out.account // ""' "$1.acct" 2>/dev/null || :)
    s_sig=$(jq -r '.out.sig // ""' "$1.acct" 2>/dev/null || :)
    [ -z "$s_cli" ] || [ "$s_cli" = claude ] || return 1
    [ -z "${4:-}" ] || [ -z "$s_sig" ] || [ "$s_sig" = "$4" ] || return 1
    sd=$(acctenv "$s_acct" 2>/dev/null) || return 1
    cd_cur=$(acctenv "${ACCT:-}" 2>/dev/null) || return 1
    [ "$(claudedefault_norm "$sd")" = "$(claudedefault_norm "$cd_cur")" ] || return 1
  fi
  if [ "$2" = claude ] && [ -s "$1.claudelast" ] && [ $# -ge 3 ]; then
    [ -z "${6:-}" ] || clrt=$(jq -ce 'objects | .route' <<<"$6" 2>/dev/null) || clrt=null
    jq -e --arg id "$id" --arg a "${3:-}" --arg s "${4:-}" --arg m "${5:-}" --argjson rt "$clrt" '
      objects
      | if .id != $id then true
        else (.agent // "claude") == "claude"
          and .account == $a
          and ($s == "" or (.sig // "") == "" or .sig == $s)
          and ($m == "" or .model == $m)
          and ($rt == null or (has("route") and .route == $rt))
        end' "$1.claudelast" >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$id"
}
# Adds the id the jq <filter> reads from <output> to <ids file>, one id a line and each once. Never fails.
idkeep() { # <ids file> <filter> <output>
  local id
  id=$(jq -rRn "$2" "$3" 2>/dev/null) && [ -n "$id" ] || return 0
  grep -qxF -- "$id" "$1" 2>/dev/null || printf '%s\n' "$id" >> "$1" 2>/dev/null || :
}
# Adds the session id an OpenCode try's output names (OCSESSID) to <worktree>.ocids, for ocpurge(): a build or fix
# try's <worktree>.out, else the [events] file a review or judge run (ocrun(), lib/review.sh) wrote. Never fails.
ocidkeep() { idkeep "$1.ocids" "$OCSESSID" "${2:-$1.out}"; } # <worktree> [events]
# AGYCONVID: the first conversation id of OCIDRE's form an agy run's events name (the conversation_id of its init,
# step_update or result event).
AGYCONVID='first(inputs | fromjson? | objects | (.conversation_id, .step_update.conversation_id?, .result.conversation_id?) | strings | select(test("'"$OCIDRE"'")))'
# Adds the conversation id (AGYCONVID) of a card's agy run, its events in <output>, to <worktree>.agyids, for
# agypurge(): the build, fix or rebase (session1(), lib/session.sh), the review and a card's judge call (lib/agy.sh).
# Never fails.
agyidkeep() { idkeep "$1.agyids" "$AGYCONVID" "$2"; } # <worktree> <output>
# Cleans the card's agy conversations that <worktree>.agyids names (agyidkeep()), as ocpurge() deletes its OpenCode
# sessions: agy keeps each headless run's conversation on the host. `agy conversations clean <id>` for each line of
# OCIDRE's form (any other is skipped), with no input and under 30 seconds each; one that fails is left. The ids
# <worktree>.out, .events and .judge.events name are added first: a build, review or judge call the loop stopped ended
# before it could keep its id (block() keeps the .out's before it moves it). The file is then removed. Never fails: the
# card lands all the same.
agypurge() { # <worktree>
  local id f
  for f in "$1".{out,events,judge.events}; do agyidkeep "$1" "$f"; done
  [ -s "$1.agyids" ] && command -v agy >/dev/null && while IFS= read -r id; do
    [[ $id =~ $OCIDRE ]] || continue
    ( cd "$1" 2>/dev/null; exec timeout --kill-after=5 30 agy conversations clean "$id" </dev/null >/dev/null 2>&1 ) || :
  done < "$1.agyids"
  rm -f "$1.agyids"; return 0
}
# An OpenCode session (builder(), lib/session.sh) starts only with every guard in place, else it prints why and fails:
# OpenCode 2.x with --standalone and --archived (ocmajor(), lib/paths.sh); its guard plugin folder (OC_PLUGIN), guard.sh
# and screen.mjs in the folder above it; the card's settings file. Writes <worktree>.opencode.json, which loads it,
# and prints nothing. The user's own OpenCode config (its MCP servers, plugins, skills, instructions) stays out of
# the session: builder() gives it the config folder <worktree>.ochome (XDG_CONFIG_HOME), which links each entry of the
# user's config folder but opencode, so the commands it runs still find their own config; the card's config denies
# every skill (one in ~/.agents, which no setting hides), and carries the user's providers (provider, providers),
# which its model may name. jq reads them from the user's files (JSON with comments and trailing commas, as OpenCode
# reads it), never from its arguments, where another local user could read a key; a relative {file:<path>} in them is
# made absolute from the folder of its file, as OpenCode resolves it, its {env:<name>} parts read first as OpenCode
# reads them (one that is absolute after that is left for OpenCode to read); the file is written readable by its owner alone.
# Research also carries MCP servers, without loading other user or project plugins.
ocready() { # <config prefix> [research worktree]
  local v p=$OC_PLUGIN u=${XDG_CONFIG_HOME:-$HOME/.config} fs=() f j
  # The text of JSON with comments, as plain JSON: // (to a CR or an LF, as OpenCode ends it) and /* */ comments outside
  # strings, and a comma before } or ], dropped.
  local jc='def jsonc: explode as $c | reduce range(0; $c | length) as $i ({o: [], s: 0, k: 0, l: -1};
    $c[$i] as $x | $c[$i + 1] as $y
    | if .k > 0 then .k -= 1
      elif .s == 1 then .o += [$x] | .l = (.o | length) - 1 | .s = (if $x == 92 then 2 elif $x == 34 then 0 else 1 end)
      elif .s == 2 then .o += [$x] | .s = 1
      elif .s == 3 then if $x == 10 or $x == 13 then .o += [$x] | .s = 0 else . end
      elif .s == 4 then if $x == 42 and $y == 47 then .s = 0 | .k = 1 else . end
      elif $x == 47 and $y == 47 then .s = 3
      elif $x == 47 and $y == 42 then .s = 4 | .k = 1
      elif ($x == 125 or $x == 93) and .l >= 0 and .o[.l] == 44 then .o = .o[:.l] + .o[.l + 1:] + [$x] | .l = (.o | length) - 1
      elif $x == 32 or $x == 9 or $x == 10 or $x == 13 then .o += [$x]
      else .o += [$x] | .l = (.o | length) - 1 | .s = (if $x == 34 then 1 else 0 end) end) | .o | implode;
    def rel($d): walk(if type == "string" then gsub("\\{file:(?<p>(?:[^{}]|\\{env:[^}]*\\})+)\\}";
      (.p | gsub("\\{env:(?<v>[^}]*)\\}"; $ENV[.v] // "")) as $e | if $e == "" or ($e | test("^[/~]")) then "{file:\(.p)}" else "{file:\($d)/\($e)}" end) else . end);
    reduce inputs as $l ({}; .[input_filename] += $l + "\n") as $t
    | reduce ($t | keys_unsorted[]) as $f ({}; ($t[$f] | try (jsonc | fromjson) catch null) as $j
      | if ($j | type) == "object" then
          ($f | sub("/[^/]*$"; "")) as $dir
          | . * ($j | (if $dir == $user then {provider, providers} | with_entries(select(.value != null)) else {} end)
              + (if $lane != "" and has("mcp") then {mcp} else {} end) | rel($dir))
        elif $lane != "" then "cannot read MCP servers from \($f): expected a JSON object with optional comments\n" | halt_error(1)
        elif ($t[$f] | test("\"providers?\"")) then "the OpenCode user config \($f) names a provider and is not JSON (with comments) that holds one object: an OpenCode session reads no user config, so the engine carries its providers into the card'"'"'s config, and cannot read them; correct \($f)\n" | halt_error(1)
        else . end)
    | {"$schema": "https://opencode.ai/config.json", plugin: [$p], autoupdate: false, permission: {skill: "deny"}} + .'
  command -v opencode >/dev/null || { echo "opencode is not on PATH, for the OpenCode builder model"; return 1; }
  v=$(ocmajor) || { echo "$v"; return 1; }
  [ -f "$p/package.json" ] && [ -f "$p/server.mjs" ] && [ -x "${p%/*}/guard.sh" ] \
    || { echo "the OpenCode guard plugin $p (or guard.sh beside it) is missing: an OpenCode session would run without the command guards, so it does not start"; return 1; }
  [ -f "${p%/*}/screen.mjs" ] \
    || { echo "screen.mjs, which the OpenCode guard plugin $p imports, is missing beside it: an OpenCode session would run without the command guards, so it does not start"; return 1; }
  [ -s "$1.settings" ] || { echo "the card's settings file $1.settings is missing: an OpenCode session would run without the command guards, so it does not start"; return 1; }
  for f in "$u/opencode/config.json" "$u/opencode/opencode.json" "$u/opencode/opencode.jsonc"; do [ ! -f "$f" ] || fs+=("$f"); done # OpenCode's order: a later one wins
  if [ -n "${2:-}" ]; then
    for f in "$2"/{,.opencode/}opencode.{json,jsonc}; do [ ! -f "$f" ] || fs+=("$f"); done
  fi
  rm -f "$1.opencode.json"
  j=$( (umask 077; jq -nR --arg p "file://$p" --arg user "$u/opencode" --arg lane "${2:-}" \
    "$jc" "${fs[@]}" < /dev/null > "$1.opencode.json") 2>&1 ) \
    || { rm -f "$1.opencode.json"; echo "${j:-the OpenCode config file $1.opencode.json could not be written}"; return 1; }
  rm -rf "$1.ochome" && mkdir "$1.ochome" || { echo "the OpenCode config folder $1.ochome could not be made"; return 1; }
  for f in "$u"/* "$u"/.[!.]* "$u"/..?*; do
    [ -e "$f" ] || [ -L "$f" ] || continue; [ "${f##*/}" = opencode ] || ln -s "$f" "$1.ochome/" || { echo "the OpenCode config folder $1.ochome could not link $f"; return 1; }
  done
}
# Deletes the card's OpenCode sessions that <worktree>.ocids names (ocidkeep()), as claudepurge() removes its Claude
# transcripts, so that they do not pile up on the host: `opencode session delete <id>` for each line of OCIDRE's form
# (any other is skipped), in the worktree (where the engine runs when it is gone), with no project config, no input
# and under 30 seconds each; one that fails is left. The ids <worktree>.out, .events and .judge.events name are added
# first: a build try, review or judge the loop stopped (stopped() and clean(), lib/run.sh) ended before session1(),
# opencodereview() or judgecall() could keep its id. The file is then removed. Never fails.
ocpurge() { # <worktree>
  local id
  ocidkeep "$1"; ocidkeep "$1" "$1.events"; ocidkeep "$1" "$1.judge.events"; [ -s "$1.ocids" ] && command -v opencode >/dev/null && while IFS= read -r id; do
    [[ $id =~ $OCIDRE ]] || continue
    ( cd "$1" 2>/dev/null; OPENCODE_DISABLE_PROJECT_CONFIG=1 exec timeout --kill-after=5 30 opencode session delete "$id" </dev/null >/dev/null 2>&1 ) || :
  done < "$1.ocids"
  rm -f "$1.ocids"; return 0
}
# Whether a try that resumed a session (<resumed>: 1; a Claude fix's, or an OpenCode, Codex or agy fix's or build's) found
# none: a Claude one that ended with no result event in its output, or with only an error result of no turns (the CLI's
# answer to an unknown --resume id, with exit 1); an OpenCode one (<agent> opencode, --session) that holds no answer of
# the model (OCANSWERED); a Codex one (<agent> codex) that ended with no turn completed or failed in its stream
# (`codex exec resume` with a thread Codex no longer keeps starts none); an agy one (<agent> antigravity, --conversation)
# that ended with no result event, or with only results that are not SUCCESS and of no turns. Then it runs once more
# fresh (a warm-only fix round, session1()'s wo, runs none: P2COLDSAY), and lost (session1()'s) is set so the step's line says so. A try whose output names an API
# error (APIERROR, lib/session.sh: a 429, a 5xx, an overload or a lost connection) keeps its session and
# apitries() waits and tries it again. Nor an OpenCode one whose output holds the "Variant unavailable" error: OpenCode
# refused the seat's effort, which a fresh try would meet again (nostart() blocks the card).
# Not a try that was ended: one that stalled (session1 handles its retry), one a guard failure ended or that has a
# guard failure on record (<worktree>.guardfail: session1() blocks the card on a guard that failed twice, and a fresh
# try would start with none), or one that ran into BUILD_TIMEOUT or was killed (<exit> 124 or over: the step fails, its
# usage recorded, as a fresh fix's does). A Codex turn that failed is the model API's answer (apitries() runs it again).
fixlost() { # <worktree> <resumed: 1 or ""> <exit> [agent: claude (the default), opencode, codex or antigravity]
  [ -n "$2" ] && [ ! -e "$1.stalled" ] && [ ! -s "$1.guardfail" ] && [[ $3 =~ ^[0-9]+$ ]] && [ "$3" -lt 124 ] || return 1
  local again='run once more fresh'; [ -z "${wo:-}" ] || again=$P2COLDSAY # wo: session1()'s warm-only fix round, which runs no fresh session
  if [ "${4:-claude}" = antigravity ]; then
    ! jq -enR 'any(inputs | fromjson? | objects; .event == "result" and (.result | objects | .status == "SUCCESS" or ((.num_turns | numbers) // 0) > 0))' "$1.out" >/dev/null 2>&1 || return 1
    [ -z "$(jq -rRn --argjson codex false --arg cli antigravity --rawfile e "$([ -f "$1.err" ] && echo "$1.err" || echo /dev/null)" "$APIERROR" "$1.out" 2>/dev/null)" ] || return 1
    # shellcheck disable=SC2034 # lost is session1()'s, read there
    lost=1; echo "conveyor: card ${1##*/}: its try resumed an agy conversation (--conversation) and gave no result, or an error of no turns (agy found no such conversation): $again" >&2; return 0
  fi
  if [ "${4:-claude}" = opencode ]; then
    ! jq -enR "$OCANSWERED" "$1.out" >/dev/null 2>&1 || return 1
    [ -z "$(jq -rRn --argjson codex false --arg e '' "$APIERROR" "$1.out" 2>/dev/null)" ] || return 1
    # OpenCode found the session and refused the seat's effort (its model has no such variant): a session that did not start (nostart()), not run again.
    ! jq -enR 'any(inputs | fromjson? | objects; .type == "error" and ((.error | objects | .message | strings | contains("Variant unavailable")) // false))' "$1.out" >/dev/null 2>&1 || return 1
    # shellcheck disable=SC2034 # lost is session1()'s, read there
    lost=1; echo "conveyor: card ${1##*/}: its try resumed an OpenCode session (--session) and gave no answer (OpenCode found no such session): $again" >&2; return 0
  fi
  local codex=false
  [ "${4:-claude}" != codex ] || codex=true
  if [ -n "$(jq -rRn --argjson codex "$codex" --arg e '' "$APIERROR" "$1.out" 2>/dev/null)" ]; then
    resumeRefused=1
    return 1
  fi
  if [ "$codex" = true ]; then
    ! jq -enR 'any(inputs | fromjson? | objects; .type == "turn.completed" or .type == "turn.failed")' "$1.out" >/dev/null 2>&1 || return 1
    # shellcheck disable=SC2034 # lost is session1()'s, read there
    lost=1; echo "conveyor: card ${1##*/}: it resumed the card's last Codex session and completed no turn (Codex found no such session): $again" >&2; return 0
  fi
  ! jq -enR 'any(inputs | fromjson? | objects; .type == "result" and (.is_error != true or (.num_turns // 0) > 0))' "$1.out" >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2034 # lost is session1()'s, read there
  lost=1; echo "conveyor: card ${1##*/}: its fix resumed the card's last Claude session and gave no result, or an error of no turns (the CLI found no such session): $again" >&2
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
  local id t ttl ids m p
  [ "$5" = claude ] && id=$(jq -rRn "$SESSID" "$2" 2>/dev/null) && [ -n "$id" ] && t=$(claudeprojdir "$3" "$4") && t=$t/$id.jsonl && [ -s "$t" ] \
    && ttl=$(cacheenv && printf '%s' "${CLAUDE_CODE_PROMPT_CACHE_TTL:-}") && [[ $ttl =~ ^([1-9][0-9]{0,3})([mh])$ ]] || { printf '%s\n' "$1"; return 0; }
  ttl=$((BASH_REMATCH[1] * 60)); [ "${BASH_REMATCH[2]}" = m ] || ttl=$((ttl * 60))
  ids=$(jq -cRn '[inputs | fromjson? | objects | select(.type == "assistant") | .message.id? | strings] | unique' "$2" 2>/dev/null) \
    && jqran p misses.jq && m=$(jq -cRn --argjson ttl "$ttl" --argjson ids "$ids" "$ISOTS$p" "$t" 2>/dev/null) && [ -n "$m" ] \
    && jq -ce --argjson m "$m" '. + {misses: $m}' <<<"$1" 2>/dev/null || printf '%s\n' "$1"
}
# `conveyor.sh history misses [<card>]` (commands/history.sh): the misses fields (cachemisses() above) of the card
# record lines, archived ones and the ones `retry` moved out (allrecs() and olds(), lib/records.sh), a blocked line's
# from the failed step's fields it keeps (spent, block() in lib/push.sh), each cause with usd, the dollars its tokens
# cost to write to the cache again. With a card: {card, steps: [{step, time, model, misses}]}, each of its steps with
# misses, oldest first. With none: {since, cards, misses}, each cause summed over the steps with misses of the last 7
# days (CONVEYOR_NOW when set), cards the cards they are of. usd is priced by dashboard_limit.py cards (the owner's
# prices, pricesget(), over the built-in table) at the model it prices the step at (its stats, else the model it asked for), at the
# 5-minute or 1-hour write price when the step's usage has its cache writes all of that one time; 0 for no tokens; null
# when the step wrote at both cache times or none (which time the misses wrote at is not known), its misses are of
# tries on more than one model (missModels, addmisses() in jq/tryfold.jq), or the pricing code does not price the
# whole tokens at one model (no price, or more than one model ran the step); a sum with one null is
# null, never the priced part. The lists go to jq and python on stdin: a week of steps is over the size of one argument.
missdetail() { # [<card>]
  local pp s p
  pricesget pp || pp='{}'
  s=$({ allrecs && olds; } 2>/dev/null | jq -cRn --arg c "${1:-}" '((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) - 7 * 86400 | todate) as $since
    | {since: $since, lines: ([inputs | fromjson? | objects | if .step == "blocked" then (.spent | objects) + {card, time} else . end
      | select((.misses | type) == "object" and (if $c == "" then (.time | type) == "string" and .time >= $since else .card == $c end))]
      | sort_by(.time))}') || return 1
  # One card a line and cause, in the order of .lines and of the causes: the cause's tokens as the step's cache writes,
  # with the step's model and stats, so the pricing code picks the model as it does for the step.
  p=$(jq -c --argjson pp "$pp" 'def num: if type == "number" then . else null end;
    {prices: $pp, cards: [.lines[] as $x | ($x.usage | objects // {}) as $u | ($u.write | num) as $w | ($u.write1h | num) as $h
      | ("prefix", "tool", "wait") as $k | ($x.misses[$k].tokens | num // 0) as $t
      | {steps: [{step: $x.step, model: $x.model, time: $x.time, stats: $x.stats, usage: (if (($x.missModels | arrays) // [] | length) > 1 then null
          elif $h == 0 and $w > 0 then {write: $t, write1h: 0}
          elif $w == 0 and $h > 0 then {write: 0, write1h: $t} else null end | if . then . + {input: 0, read: 0, output: 0} else . end)}]}]}' <<<"$s" \
    | python3 "$CODE/../.claude/scripts/dashboard_limit.py" cards 2>/dev/null) && [ -n "$p" ] || p=null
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
# All Claude account folders a card ran on (from <worktree>.acct when present, plus its worktree line).
cardacctdirs() { # <card> [worktree]
  local a d wt=${2:-}
  {
    [ -z "$wt" ] || acctsidecar_claudes "$wt" 2>/dev/null || :
    stdb ask card "$1" 2>/dev/null | jq -rs 'map(select(.step == "worktree")) | last | (.account // ""), (if .reviewAccount == "default" then "" else .reviewAccount // empty end)' 2>/dev/null || :
  } | awk '!seen[$0]++' | while IFS= read -r a; do
    if d=$(acctenv "$a" 2>/dev/null); then printf '%s\n' "$d"; fi
  done
}
# Removes a card's Claude project folder (claudeprojdir()) as tidy() (lib/push.sh) removes its worktree, so the
# transcripts its sessions kept for a fix's --resume do not pile up on the host. It is removed only when the worktree is
# right in the cards folder ($CARDS) and no link, and the folder is right in <account folder>/projects and no link: any
# other is left as it is. The Codex session file <worktree>.claudelast names goes too (cxlastpurge()). Never fails.
claudepurge() { # <worktree> [account folder, "" for the default login]
  local d cards
  cxlastpurge "$1"
  cards=$(cd "$CARDS" 2>/dev/null && pwd -P) && [ "$(cd "${1%/*}" 2>/dev/null && pwd -P)" = "$cards" ] && [ -n "${1##*/}" ] && [ ! -L "$1" ] \
    && d=$(claudeprojdir "$1" "${2:-}") && [[ ${d##*/} =~ ^-[A-Za-z0-9-]+$ ]] && [ "${d%/*}" = "${2:-$HOME/.claude}/projects" ] \
    && [ -d "$d" ] && [ ! -L "$d" ] || return 0
  rm -rf -- "$d" 2>/dev/null || :
}
