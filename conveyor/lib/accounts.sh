#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Per-account runtime availability state (HOSTDIR/machine/account-state.json, mode 0600) and reset-time parsing.
# Strict 3-state separation:
#   1. Usage readings (weekly / 5h percent) stay in the usage cache / limit.jsonl.
#   2. Usage-endpoint HTTP 429 and idle probe 401 backoffs stay in ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/accounts/.
#   3. Confirmed runtime subscription limits and login refusals write account-state.json.
# Entries are keyed by "<cli>:<account>" (empty suffix for the native default login, e.g. "claude:", "claude:second",
# "codex:") and hold {sig, why, until, observedAt, count} — never emails, tokens, or raw provider error strings.
ACCTSTATE=${HOST:+${HOST%/*}/machine/account-state.json}

# Classifier for confirmed subscription quota exhaustion vs transient API outages (HTTP 429/5xx, Cloudflare, overload,
# connection reset). Model-specific Codex "usage limit for <limit_name>" messages are excluded so they never quarantine
# the whole account. Spliced into APISTATUS (lib/session.sh) so perf.sh and claudelast.sh share the same definition.
SUBLIMIT='def sublimit($codex):
  if test("(^|\\n)You.ve hit your\\b[^\\n]{0,40}\\blimit\\b") and ($codex | not) then "claude"
  elif $codex and (test("usage limit for\\s+[^\\s.,;!?()]+"; "i") | not)
    and (test("usage_limit_reached"; "i")
      or test("usage limit"; "i")
      or test("(^|[^A-Za-z])(or )?try again at ([A-Z][a-z]{2} [0-9]{1,2}(st|nd|rd|th)?,? [0-9]{4} )?[0-9]{1,2}(:[0-9]{2})? ?[AP]M\\b"; "i")
      or (test("(^|[^A-Za-z])try again later\\b"; "i") and (test("(API Error|\\bstatus)\\W{1,3}(429|5[0-9][0-9])\\b|overloaded"; "i") | not)))
  then "codex"
  else empty end;'
: "$SUBLIMIT"

_acctstate_path() {
  local f=${ACCTSTATE:-${HOST:+${HOST%/*}/machine/account-state.json}}
  [ -n "$f" ] || { echo "conveyor: account state path is not configured (HOST unset)" >&2; return 1; }
  printf '%s\n' "$f"
}
_acctstate_dircheck() { # <dir>
  [ ! -L "$1" ] || { echo "conveyor: refusing symlinked account state directory $1" >&2; return 1; }
  [ ! -e "$1" ] || [ -d "$1" ] || { echo "conveyor: account state directory $1 is not a directory" >&2; return 1; }
}

# "<cli>:<account>" key, refusing invalid CLI names or control-char account names.
acctstate_key() { # <cli> [account]
  local cli=${1:-} acct=${2:-}
  [[ $cli =~ ^[a-z0-9_-]+$ ]] || { echo "conveyor: invalid CLI name for account state: $cli" >&2; return 1; }
  [[ $acct != *$'\n'* && $acct != *$'\r'* ]] || { echo "conveyor: invalid account name for account state" >&2; return 1; }
  printf '%s:%s\n' "$cli" "$acct"
}

# 16-hex sha256 identity of the current login for <cli> [account], or empty when unavailable. Never prints an email.
acctstate_sig() { # <cli> [account]
  local id
  case ${1:-} in
    claude) acctsig "${2:-}" 2>/dev/null || : ;;
    codex)
      id=$(jq -r '(.tokens.account_id // .account_id // empty) | strings | ascii_downcase | gsub("^ +| +$"; "")' \
        "${CODEX_HOME:-$HOME/.codex}/auth.json" 2>/dev/null) || return 0
      [ -n "$id" ] || return 0
      printf '%s' "$id" | p_sha256 | cut -c1-16
      ;;
  esac
}

# Record a confirmed runtime refusal in account-state.json under flock with atomic same-dir temp file + mv (mode 0600).
# For the same (cli, account, sig, why), count increments and unparseable/missing reset times escalate 15m -> 30m -> 60m.
# For the same identity with an active future "limit" mark, until never moves earlier. A changed sig resets count and
# replaces the stale mark. Every entry carries a bounded until timestamp (including "login").
acctmark() { # <cli> <account> <limit|login> [reset_epoch]
  local cli=$1 acct=${2:-} why=$3 reset=${4:-0} f d lk k sig now cur out tmp
  [[ $why =~ ^(limit|login)$ ]] || { echo "conveyor: invalid account state reason: $why" >&2; return 1; }
  [[ $reset =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "conveyor: invalid reset timestamp: $reset" >&2; return 1; }
  f=$(_acctstate_path) || return 1
  d=${f%/*} lk=$f.lock
  k=$(acctstate_key "$cli" "$acct") || return 1
  sig=$(acctstate_sig "$cli" "$acct")
  _acctstate_dircheck "$d" && p_no_symlink "$f" "account state file" && p_no_symlink "$lk" "account state lock" || return 1
  mkdir -p -- "$d" && _acctstate_dircheck "$d" || return 1
  (
    umask 077
    exec 7>>"$lk" || exit 1
    flock 7 || exit 1
    _acctstate_dircheck "$d" && p_no_symlink "$f" "account state file" || exit 1
    cur='{}'
    if [ -e "$f" ]; then
      cur=$(jq -ce 'objects' "$f" 2>/dev/null) || { echo "conveyor: account state file $f is not a JSON object" >&2; exit 1; }
    fi
    now=$(date +%s)
    out=$(jq -ce --arg k "$k" --arg sig "$sig" --arg why "$why" --argjson reset "$reset" --argjson now "$now" '
      def cooldown($n): if $n <= 1 then 900 elif $n == 2 then 1800 else 3600 end;
      ($now | floor) as $t
      | (.[$k] // null) as $old
      | (if ($old | type) == "object"
           and ($sig == "" or ($old.sig // "") == "" or $old.sig == $sig)
           and ($old.why == $why)
         then (($old.count | numbers) // 0 | floor) else 0 end) as $prev
      | ($prev + 1) as $cnt
      | (if $reset > $t then ($reset | floor) else $t + cooldown($cnt) end) as $cand
      | (if ($old | type) == "object"
           and ($sig == "" or ($old.sig // "") == "" or $old.sig == $sig)
           and ($old.why == "limit")
           and (($old.until | numbers) // 0) > $t
         then [$old.until, $cand] | max else $cand end) as $until
      | .[$k] = {sig: $sig, why: $why, until: $until, observedAt: $t, count: $cnt}' <<<"$cur") || exit 1
    tmp=$(mktemp "$d/.account-state.XXXXXX") || exit 1
    { chmod 600 "$tmp" && printf '%s\n' "$out" > "$tmp" && mv -f "$tmp" "$f"; } || { rm -f "$tmp"; exit 1; }
  )
}

# Print the active future until epoch for <cli> [account], or fail with no output. A changed login sig invalidates a
# stale mark when both stored and current sigs are known.
acctuntil() { # <cli> [account]
  local f d k sig
  f=${ACCTSTATE:-${HOST:+${HOST%/*}/machine/account-state.json}}
  [ -n "$f" ] && [ -e "$f" ] || return 1
  d=${f%/*}
  _acctstate_dircheck "$d" && p_no_symlink "$f" "account state file" || return 1
  k=$(acctstate_key "$1" "${2:-}") || return 1
  sig=$(acctstate_sig "$1" "${2:-}")
  jq -e --arg k "$k" --arg sig "$sig" '
    objects | .[$k] | objects
    | select(($sig == "" or (.sig // "") == "" or .sig == $sig))
    | (.until | numbers) | select(. > now)' "$f" 2>/dev/null
}
acctfresh() { acctuntil "$1" "${2:-}" > /dev/null; } # <cli> [account]

# True (0) when the builder seat for <control> (and optional SEATCARD issue <n>) runs on a subscription route and its
# (cli, account) has an active limit/login mark in account-state.json.
acctseatblocked() { # [control] [issue]
  local c=${1:-} s agent acct='' PROXY_ROLE=builder
  [ -n "$c" ] || return 1
  if [ -n "${2:-}" ]; then
    s=$(SEATCARD=$2 seat builder "$c" 2>/dev/null) || return 1
  else
    s=$(seat builder "$c" 2>/dev/null) || return 1
  fi
  agent=$(jq -r '.agent // ""' <<<"$s" 2>/dev/null) || return 1
  [ -n "$agent" ] && [ "$(proxyroute "$agent" 2>/dev/null)" != proxy ] || return 1
  [ "$agent" != claude ] || acct=$(ctlacct "$c")
  acctfresh "$agent" "$acct"
}

# True (0) when the project's default builder seat is blocked in account-state.json and no per-card override in .cards
# (filtered to <open issues json> when given) runs on an unblocked builder seat.
acctqueueblocked() { # [control] [open issues json]
  local c=${1:-} n
  acctseatblocked "$c" || return 1
  while read -r n; do
    [ -z "$n" ] || acctseatblocked "$c" "$n" || return 1
  done < <(if [ -n "${2:-}" ]; then
    jq -r --slurpfile i <(printf '%s' "$2") '.cards // {} | keys[] | select(tonumber? | IN($i[0][].number))' <<<"$c" 2>/dev/null
  else
    jq -r '.cards // {} | keys[]' <<<"$c" 2>/dev/null
  fi)
  return 0
}

# The time, in seconds since the epoch, at which the usage limit that <words> (a refused session's, APISAID) names
# resets:
#   - Claude: "You've hit your <kind> limit · resets <Mon D, >?<h[:mm]am|pm> (<zone>)"
#   - Codex dated: "Try again at <Mon D(st|nd|rd|th)?, YYYY h[:mm] AM|PM>" in the build host's local timezone
#   - Codex undated: "Try again at <h[:mm] AM|PM>" in the build host's local timezone (rolls forward 1 calendar day via
#     p_date when already passed today, respecting DST transitions)
# Prints nothing on "Try again later." or unparseable reset text so acctmark() applies escalating bounded cooldowns.
limitreset() { # <words>
  local re_claude='You.ve hit your [^(]{0,80}resets (([A-Z][a-z]{2}) ([0-9]{1,2}), )?([0-9]{1,2}(:[0-9]{2})?[ap]m) \(([^)]+)\)'
  local re_cx_dated='[Tt]ry again at ([A-Z][a-z]{2}) ([0-9]{1,2})(st|nd|rd|th)?,? ([0-9]{4}) ([0-9]{1,2}(:[0-9]{2})? ?[AaPp][Mm])'
  local re_cx_time='[Tt]ry again at ([0-9]{1,2}(:[0-9]{2})? ?[AaPp][Mm])'
  local t m y now today tom tm
  if [[ $1 =~ $re_claude ]]; then
    m=("${BASH_REMATCH[@]}"); p_zone "${m[6]}" || return 0 # m: the matches, kept before p_zone's own match clears them
    y=$(TZ=${m[6]} date +%Y) # y: the year in the reset's zone; a day over half a year past is next year's (Jan 2, said on Dec 31)
    t=$(TZ=${m[6]} LC_ALL=C p_date "${m[2]:+${m[2]} ${m[3]} $y }${m[4]}" +%s 2>/dev/null) || return 0
    [ -z "${m[1]}" ] || [ "$t" -ge $(($(date +%s) - 183 * 86400)) ] || t=$(TZ=${m[6]} LC_ALL=C p_date "${m[2]} ${m[3]} $((y + 1)) ${m[4]}" +%s 2>/dev/null) || return 0
    [ -n "${m[1]}" ] || [ "$t" -gt "$(date +%s)" ] || t=$((t + 86400))
    echo "$t"
  elif [[ $1 =~ $re_cx_dated ]]; then
    LC_ALL=C p_date "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[4]} ${BASH_REMATCH[5]}" +%s 2>/dev/null || return 0
  elif [[ $1 =~ $re_cx_time ]]; then
    tm=${BASH_REMATCH[1]}
    now=$(date +%s)
    today=$(LC_ALL=C p_date "@$now" +%Y-%m-%d 2>/dev/null) || return 0
    t=$(LC_ALL=C p_date "$today $tm" +%s 2>/dev/null) || return 0
    if [ "$t" -le "$now" ]; then
      tom=$(LC_ALL=C p_date "$today +1 day" +%Y-%m-%d 2>/dev/null) || return 0
      t=$(LC_ALL=C p_date "$tom $tm" +%s 2>/dev/null) || return 0
    fi
    echo "$t"
  fi
}

# apihold: a card picked before the error starts no session, Claude's or Codex's, while it is fresh either: it waits
# here, its live record saying so, with no output of an earlier step left for stopped() to read as this one's.
# With <mark> 1 (a retry's, after its own wait) it waits only for a usage limit's reset (apiuntil(), apimark()), so a
# reset that another card marked meanwhile holds this try too, and its output is kept ("" as <output file>). The live
# record keeps the model, effort, CLI and treeCpuAt of the step's own record (the refused try's, apitries()). Bug: the
# wait wrote a record with none, and the Card Inspector lost them (lmodelnow(), pylib/snapshot/track.py).
apihold() { # <worktree> <step> <output file> [<mark>: 0, the queue's, or 1] [<cli>] [<account>]
  local at a1 a2 wmsg cli=${5:-} acct=${6:-}
  while :; do
    a1=$(apiuntil "${4:-0}") || a1=''
    a2=''; [ -z "$cli" ] || [ "$(proxyroute "$cli" 2>/dev/null)" = proxy ] || a2=$(acctuntil "$cli" "$acct") || a2=''
    if [ -n "$a1" ] && { [ -z "$a2" ] || jq -en --argjson x "$a1" --argjson y "$a2" '$x >= $y' >/dev/null 2>&1; }; then
      at=$a1 wmsg="waiting: the model API refused a session; starting at $(p_date "@${at%.*}" +%H:%M)"
    elif [ -n "$a2" ]; then
      at=$a2 wmsg="waiting: the $cli${acct:+ ($acct)} account hit its limit; starting at $(p_date "@${at%.*}" +%H:%M)"
    else break; fi
    rm -f "$3"
    { cat "$1.live" 2>/dev/null || :; } | jq -cRs --arg s "$2" --arg a "$wmsg" \
      '((fromjson? | objects | select(.step == $s) | with_entries(select(.key | IN("model", "effort", "seatCli", "treeCpuAt")))) // {})
        + {step: $s, at: (now | todate), last: null, turns: 0, action: $a}' > "$1.live.tmp" && mv -f "$1.live.tmp" "$1.live"
    sleep "$(jq -n --argjson u "$at" '[$u - now, 0.1] | max' 2>/dev/null || echo 1)"
  done
}
