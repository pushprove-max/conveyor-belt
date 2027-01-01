#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Per-account runtime availability state (HOSTDIR/machine/account-state.json, mode 0600) and reset-time parsing.
# Strict 3-state separation:
#   1. Usage readings (weekly / 5h percent) stay in the usage cache / limit.jsonl.
#   2. Usage-endpoint HTTP 429 and idle probe 401 backoffs stay in ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/accounts/.
#   3. Confirmed runtime subscription limits and login refusals write account-state.json.
# Entries are keyed by "<cli>:<account>" (empty suffix for the native default login, e.g. "claude:", "claude:second",
# "codex:"; on Antigravity the account part is the models group, acctgroup(): "antigravity:third-party")
# and hold {sig, why, until, observedAt, count} — never emails, tokens, or raw provider error strings.
ACCTSTATE=${HOST:+${HOST%/*}/machine/account-state.json}

# Classifier for confirmed subscription quota exhaustion vs transient API outages (HTTP 429/5xx, Cloudflare, overload,
# connection reset). Model-specific Codex "usage limit for <limit_name>" messages are excluded so they never quarantine
# the whole account. Spliced into APISTATUS (lib/session.sh) so perf.sh and claudelast.sh share the same definition.
# For Antigravity (--arg cli antigravity) its input is that CLI's own error alone (APISAID). A RESOURCE_EXHAUSTED that
# names no reset time is a refused call, not a usage limit.
SUBLIMIT='def sublimit($codex):
  if $ARGS.named.cli == "antigravity" then
    (if test("RESOURCE_EXHAUSTED") then test("Resets in [0-9]+[dhms]"; "i")
     else test("usage limit reached|^(API Error: [0-9]+ )?Third-party quota reached"; "i") end)
    | if . then "antigravity" else empty end
  elif test("(^|\\n)You.ve hit your\\b[^\\n]{0,40}\\blimit\\b") and ($codex | not) then "claude"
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

# The account part of the key of a model's usage limit, as acctgroup() of pylib/control/seats.py gives it: empty, the
# default login, but on Antigravity the models group: gemini or third-party.
acctgroup() { [ "$1" != antigravity ] || ctlask acctgroup cli="$1" model="$2"; } # <cli> <model>
# The models group that an Antigravity usage limit names before "reached", else <group>, that of the refused model.
# Words after it name the other group ("Switch to Gemini models").
limitgroup() { # <words> <group>
  local re='([^."]*)(usage limit|quota) reached' w=''
  [[ ! ${1,,} =~ $re ]] || w=${BASH_REMATCH[1]}
  case $w in *third-party*) echo third-party ;; *gemini*) echo gemini ;; *) echo "$2" ;; esac
}

# 16-hex sha256 identity of the current login for <cli> [account], or empty when unavailable. Never prints an email.
acctstate_sig() { # <cli> [account]
  local id
  case ${1:-} in
    claude) acctsig "${2:-}" 2>/dev/null || : ;;
    codex)
      local d
      if declare -F cxloginhome >/dev/null; then
        d=$(cxloginhome "${2:-}" 2>/dev/null) || return 0
      else
        d=${CODEX_HOME:-$HOME/.codex}
      fi
      id=$(jq -r '(.tokens.account_id // .account_id // empty) | strings | ascii_downcase | gsub("^ +| +$"; "")' \
        "$d/auth.json" 2>/dev/null) || return 0
      [ -n "$id" ] || return 0
      printf '%s' "$id" | p_sha256 | cut -c1-16
      ;;
    antigravity) # one login, whose models groups (acctgroup()) share its identity; none when agy keeps it in no file
      id=$(jq -r '.id_token_email | strings | ascii_downcase | gsub("^ +| +$"; "")' \
        "${ANTIGRAVITY_APP_DATA_DIR:-$HOME/.gemini/antigravity-cli}/antigravity-oauth-token" 2>/dev/null) || return 0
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

# Print the active future account-state entry JSON for <cli> [account], or fail with no output.
acctstate_entry() { # <cli> [account]
  local f d k sig
  f=${ACCTSTATE:-${HOST:+${HOST%/*}/machine/account-state.json}}
  [ -n "$f" ] && [ -e "$f" ] || return 1
  d=${f%/*}
  _acctstate_dircheck "$d" && p_no_symlink "$f" "account state file" || return 1
  k=$(acctstate_key "$1" "${2:-}") || return 1
  sig=$(acctstate_sig "$1" "${2:-}")
  jq -ce --arg k "$k" --arg sig "$sig" '
    objects | .[$k] | objects
    | select(($sig == "" or (.sig // "") == "" or .sig == $sig))
    | select(((.until | numbers) // 0) > now)' "$f" 2>/dev/null
}
# Print the active future until epoch for <cli> [account], or fail with no output. A changed login sig invalidates a
# stale mark when both stored and current sigs are known.
acctuntil() { acctstate_entry "$1" "${2:-}" | jq -er '.until | numbers'; } # <cli> [account]
acctfresh() { acctuntil "$1" "${2:-}" > /dev/null; } # <cli> [account]

# True (0) when control record has an ordered Claude subscription pool (accountOrder.claude is a non-empty array).
poolhas() { # [control]
  jq -e '.accountOrder.claude | type == "array" and length > 0' <<<"${1:-null}" >/dev/null 2>&1
}

# True (0) when control record has an ordered Codex subscription pool (accountOrder.codex is a non-empty array).
codex_poolhas() { # [control]
  jq -e '.accountOrder.codex | type == "array" and length > 0' <<<"${1:-null}" >/dev/null 2>&1
}

# True (0) when any Claude or Codex subscription pool is configured in accountOrder.
guardpoolon() { # [control]
  poolhas "${1:-null}" || codex_poolhas "${1:-null}"
}

# True (0) when control record has any per-issue seat override in .cards.
guardoverride() { # [control]
  jq -e '(.cards // {} | length) > 0' <<<"${1:-null}" >/dev/null 2>&1
}

# True (0) when a lifted control record has a per-issue seat override in .cards whose own seats are runnable
# (SEATCARD=<n> guardread with ask), stopping at the first one. Separate from guardoverride() so drypick() and
# locked pickask() rechecks stay free of usage reads.
guardoverrideready() { # <lifted control>
  local c=${1:-null} n r
  guardoverride "$c" || return 1
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    r=$(SEATCARD=$n guardread "$c" ask)
    [ "$(DAYSPENT=${dayspend:-} state "$c" "$r")" = running ] && return 0
  done < <(jq -r '.cards // {} | keys[]' <<<"$c" 2>/dev/null)
  return 1
}

# True (0) when control record has any Claude/Codex guard threshold or pool enabled.
anyguardon() { # [control]
  jq -e '((.guard // .guard5h // .codexGuard // .codexGuard5h) != null)
    or (.accountOrder.claude | type == "array" and length > 0)
    or (.accountOrder.codex | type == "array" and length > 0)' <<<"${1:-null}" >/dev/null 2>&1
}

# Ordered Codex account keys ("codex:" for default, "codex:<name>" for named), one per line.
codex_poolorder() { # <control>
  local c=${1:-null}
  if ! codex_poolhas "$c"; then
    printf 'codex:\n'
    return 0
  fi
  jq -r '.accountOrder.codex[] | "codex:" + (if . == null then "" else . end)' <<<"$c" 2>/dev/null
}

# Return cli ("claude"|"codex") and alias for an account key.
_acct_cli() { [[ ${1:-} == codex:* ]] && printf 'codex\n' || printf 'claude\n'; }
_acct_alias() { [[ ${1:-} == codex:* ]] && printf '%s\n' "${1#codex:}" || printf '%s\n' "${1:-}"; }

# True (0) when an account key exists in host.json (or is default "").
_cli_acct_exists() { # <cli> <account_key>
  local cli=$1 a; a=$(_acct_alias "${2:-}")
  [ -z "$a" ] && return 0
  if [ "$cli" = codex ]; then
    declare -F cxloginhome >/dev/null && cxloginhome "$a" >/dev/null 2>&1
  else
    acctdir "$a" >/dev/null 2>&1
  fi
}

# Subscription Codex seats as "<build|fix|review> codex:", respecting codexProxy roles.
cxsubaccts() { # <control record>
  local on b r
  on=$'\n'$(subroles codex)$'\n'
  seat builder "${1:-null}" > /dev/null 2>&1 || :
  b=$(for a in builder fix testFix; do seat "$a" "${1:-null}"; done 2>/dev/null | jq -r .agent 2>/dev/null)
  r=fix; [ "${b%%$'\n'*}" != codex ] || r=build; b=$'\n'$b$'\n'
  if [[ $b == *$'\n'codex$'\n'* && $on == *$'\n'builder$'\n'* ]]; then printf '%s codex:\n' "$r"; fi
  if r=$(seat reviewer "${1:-null}" 2>/dev/null) && [ "$(jq -r .agent <<<"$r")" = codex ] && [[ $on == *$'\n'reviewer$'\n'* ]]; then
    printf 'review codex:\n'
  fi
}

# Print the ordered Claude account names for <role> (builder|fix|testFix|reviewer), one per line ("" for native default).
poolorder() { # <control> [role]
  local c=${1:-null} r=${2:-builder}
  [ "$r" != review ] || r=reviewer
  if ! poolhas "$c"; then
    if [ "$r" = reviewer ]; then jq -r 'if .reviewAccount == "default" then "" else .reviewAccount // .account // "" end' <<<"$c" 2>/dev/null
    else ctlacct "$c"; fi
    return 0
  fi
  jq -r --arg r "$r" '
    .accountOrder.claude as $p
    | (if $r == "reviewer" and .reviewAccount != null then
         (if .reviewAccount == "default" then null else .reviewAccount end) as $pref
         | [$pref] + ($p | map(select(. != $pref)))
       else $p end)
    | .[] | if . == null then "" else . end' <<<"$c" 2>/dev/null
}

# Evaluate one Claude or Codex pool rung into JSON {account, cli, status, reading?, why?, until?}.
# status: "ok" (fresh under guard), "unknown" (no/stale reading without future reset),
#         "skip" (in skip JSON array), "unlisted" (missing from host.json),
#         "state" (active limit/login in account-state.json), "guard" (over weekly/5h threshold).
_pool_rung() { # <control> <account_key> <skip_json> [cli]
  local c=${1:-null} a=${2:-} skip=${3:-[]} cli=${4:-} alias ent raw row
  [ -n "$cli" ] || cli=$(_acct_cli "$a")
  alias=$(_acct_alias "$a")
  if jq -en --arg a "$a" --arg al "$alias" --argjson s "$skip" '(if $al == "" then null else $al end) as $k | $s | any(. == $k or . == $a or . == $al)' >/dev/null 2>&1; then
    jq -cn --arg a "$a" --arg cli "$cli" '{account: $a, cli: $cli, status: "skip"}'; return 0
  fi
  if ! _cli_acct_exists "$cli" "$a"; then
    jq -cn --arg a "$a" --arg cli "$cli" '{account: $a, cli: $cli, status: "unlisted", why: "unlisted"}'; return 0
  fi
  if ent=$(acctstate_entry "$cli" "$alias"); then
    jq -cn --arg a "$a" --arg cli "$cli" --argjson e "$ent" '{account: $a, cli: $cli, status: "state", why: ($e.why // "limit"), until: ($e.until // null)}'
    return 0
  fi
  raw=$(ACCT=$a guardlast ask 2>/dev/null || :)
  row=$(jq -cs --arg a "$a" --arg cli "$cli" --argjson c "$c" '
    def win($w): map(select(.window == $w)) | last;
    (if $cli == "codex" then $c.codexGuard else $c.guard end) as $g
    | (if $cli == "codex" then $c.codexGuard5h else $c.guard5h end) as $g5
    | win("seven_day") as $week | win("five_hour") as $five
    | ($g != null and ($week.pct | type) == "number" and $week.pct >= $g) as $wblk
    | ($g5 != null and ($five.pct | type) == "number" and $five.pct >= $g5) as $fblk
    | (if $fblk and ($wblk | not) then $five
       elif $g5 != null and $g == null and $five != null then $five
       else ($week // $five) end) as $lead
    | (if $wblk or $fblk then "guard"
       elif ($g == null and $g5 == null)
         or ($week != null and ($week.stale | not))
         or ($g == null and $five != null and ($five.stale | not)) then "ok"
       else "unknown" end) as $st
    | (if $lead != null then
         $lead + {cli: $cli,
                  threshold: (if $lead.window == "five_hour" then $g5 else $g end),
                  weeklyThreshold: $g, fiveHourThreshold: $g5,
                  weeklyReading: $week.pct, fiveHourReading: $five.pct, fiveHourResetsAt: $five.resetsAt,
                  fiveHourAvailable: ($five.pct != null or $lead.fiveHourAvailable == true),
                  blocked: ($wblk or $fblk)}
         | if .window == "seven_day" and $g5 != null and $five != null then
             .fiveHour = ($five + {threshold: $g5}) else . end
       else null end) as $r
    | {account: $a, cli: $cli, status: $st, reading: $r}' <<<"$raw" 2>/dev/null)
  printf '%s\n' "${row:-$(jq -cn --arg a "$a" --arg cli "$cli" '{account: $a, cli: $cli, status: "unknown", reading: null}')}"
}

# Pick the first eligible Claude account in pool order (drain-in-order).
# Prefers the first rung with status "ok"; falls back to the first "unknown" rung so idle accounts can refresh.
# Prints the selected rung JSON and returns 0, or prints blocking summary JSON and returns 1.
poolselect() { # <control> <role> [skip_json_array]
  local c=${1:-null} r=${2:-builder} skip=${3:-[]} a rows='' ok='' unk=''
  while IFS= read -r a; do
    rows+=$(_pool_rung "$c" "$a" "$skip")$'\n'
  done < <(poolorder "$c" "$r")
  jq -ces '
    (map(select(.status == "ok")) | first) as $ok
    | (map(select(.status == "unknown")) | first) as $unk
    | ($ok // $unk) as $pick
    | if $pick != null then $pick
      else {status: "blocked", rungs: .,
            reading: (map(select(.status == "guard") | .reading) | map(select(. != null)) | sort_by(.resetsAt // "9999") | first)}
      end' <<<"$rows" 2>/dev/null | {
    local out; out=$(cat)
    printf '%s\n' "$out"
    jq -e '.status != "blocked"' <<<"$out" >/dev/null 2>&1
  }
}

# Pick just the account alias ("" for default) from poolselect(), or fail.
poolpick() { # <control> <role> [skip_json_array]
  local out
  out=$(poolselect "$1" "$2" "${3:-[]}") || return 1
  jq -r '.account // ""' <<<"$out"
}

# Pool-aware guardread() supporting both Claude and Codex pools/guards.
# A card can start when every required subscription role has at least one eligible account in its ordered pool.
# Weekly holds take precedence over five-hour holds.
poolguardread() { # <control record> [ask | fresh | health]
  local c=${1:-null} mode=${2:-} f='' a cli roles r sel blk_w='' blk_f='' best='' wrow=''
  local cl_on cx_on has_pool raw
  [ "$mode" != fresh ] || f=fresh
  cl_on=$(jq -r '(.guard // .guard5h) != null or (.accountOrder.claude | type == "array" and length > 0)' <<<"$c" 2>/dev/null)
  cx_on=$(jq -r '(.codexGuard // .codexGuard5h) != null or (.accountOrder.codex | type == "array" and length > 0)' <<<"$c" 2>/dev/null)
  for cli in claude codex; do
    case $cli in
      claude) [ "$cl_on" = true ] || continue ;;
      codex) [ "$cx_on" = true ] || continue ;;
    esac
    if [ "$cli" = claude ]; then
      roles=$(subaccts "$c" | cut -d ' ' -f 1 | sed 's/^review$/reviewer/' | sort -u)
      has_pool=$(poolhas "$c" && echo 1 || echo 0)
    else
      roles=$(cxsubaccts "$c" | cut -d ' ' -f 1 | sed 's/^review$/reviewer/' | sort -u)
      has_pool=$(codex_poolhas "$c" && echo 1 || echo 0)
    fi
    [ -n "$roles" ] || continue
    if [ "$has_pool" = 0 ]; then
      local accts
      if [ "$cli" = claude ]; then
        accts=$(subaccts "$c" | cut -d ' ' -f 2- | sort -u)
      else
        accts='codex:'
      fi
      raw=$(while IFS= read -r a; do
        if [ -n "$mode" ]; then ACCT=$a reading "$f" "$mode"; else ACCT=$a guardlast stored; fi
      done <<<"$accts" | jq -cs --arg cli "$cli" --argjson c "$c" '
        def best($w): map(select(.window == $w)) | max_by(.pct);
        (if $cli == "codex" then $c.codexGuard else $c.guard end) as $g
        | (if $cli == "codex" then $c.codexGuard5h else $c.guard5h end) as $g5
        | best("seven_day") as $week | best("five_hour") as $five
        | ($g != null and ($week.pct | type) == "number" and $week.pct >= $g) as $wblk
        | ($g5 != null and ($five.pct | type) == "number" and $five.pct >= $g5) as $fblk
        | (if $g5 != null and ($g == null or (($wblk | not) and $fblk) or ($week == null and $five != null))
           then $five else ($week // $five) end) // empty
        | . + {cli: $cli, threshold: (if .window == "five_hour" then $g5 else $g end),
               weeklyThreshold: $g, fiveHourThreshold: $g5,
               weeklyReading: $week.pct, fiveHourReading: $five.pct, fiveHourResetsAt: $five.resetsAt,
               fiveHourAvailable: ($five.pct != null or .fiveHourAvailable == true),
               blocked: ($wblk or $fblk)}
        | if .window == "seven_day" and $g5 != null and $five != null then
            .fiveHour = ($five + {threshold: $g5}) else . end')
      if [ -n "$raw" ]; then
        if jq -e '.blocked == true' <<<"$raw" >/dev/null 2>&1; then
          if [ "$(jq -r '.window // ""' <<<"$raw")" = five_hour ]; then
            [ -n "$blk_f" ] || blk_f=$raw
          else
            [ -n "$blk_w" ] || blk_w=$raw
          fi
        elif [ -z "$best" ] || jq -en --argjson a "$raw" --argjson b "$best" '($a.pct | numbers) > (($b.pct | numbers) // -1)' >/dev/null 2>&1; then
          best=$raw
        fi
      fi
      continue
    fi
    if [ -n "$mode" ]; then
      while IFS= read -r a; do
        ACCT=$a reading "$f" "$mode" >/dev/null 2>&1 || :
      done < <(for r in $roles; do if [ "$cli" = codex ]; then codex_poolorder "$c"; else poolorder "$c" "$r"; fi; done | awk '!seen[$0]++')
    fi
    for r in $roles; do
      local rows=''
      while IFS= read -r a; do
        rows+=$(_pool_rung "$c" "$a" '[]' "$cli")$'\n'
      done < <(if [ "$cli" = codex ]; then codex_poolorder "$c"; else poolorder "$c" "$r"; fi)
      sel=$(jq -ces '
        (map(select(.status == "ok")) | first) as $ok
        | (map(select(.status == "unknown")) | first) as $unk
        | ($ok // $unk) as $pick
        | if $pick != null then $pick
          else {status: "blocked",
                reading: (map(select(.status == "guard") | .reading) | map(select(. != null))
                  | sort_by((.window == "five_hour"), (.resetsAt // "9999")) | first)}
          end' <<<"$rows" 2>/dev/null) || continue
      if jq -e '.status == "blocked"' <<<"$sel" >/dev/null 2>&1; then
        wrow=$(jq -c '.reading // empty' <<<"$sel" 2>/dev/null)
        if [ -n "$wrow" ]; then
          if [ "$(jq -r '.window // ""' <<<"$wrow")" = five_hour ]; then
            [ -n "$blk_f" ] || blk_f=$wrow
          else
            [ -n "$blk_w" ] || blk_w=$wrow
          fi
        fi
      else
        wrow=$(jq -c '.reading // empty' <<<"$sel" 2>/dev/null)
        if [ -n "$wrow" ] && { [ -z "$best" ] || jq -en --argjson a "$wrow" --argjson b "$best" '($a.pct | numbers) > (($b.pct | numbers) // -1)' >/dev/null 2>&1; }; then
          best=$wrow
        fi
      fi
    done
  done
  if [ -n "$blk_w" ]; then printf '%s\n' "$blk_w"
  elif [ -n "$blk_f" ]; then printf '%s\n' "$blk_f"
  elif [ -n "$best" ]; then printf '%s\n' "$best"
  fi
}

# True (0) when any required subscription seat for <control> (and optional SEATCARD issue <n>) has its (cli, account)
# marked limited/login-failed in account-state.json (for a Claude or Codex pool, every rung for that role is blocked/unlisted).
acctseatblocked() { # [control] [issue]
  local c=${1:-} s agent a r roles blocked=0 any=0 PROXY_ROLE=builder
  [ -n "$c" ] || return 1
  if [ -n "${2:-}" ]; then
    s=$(SEATCARD=$2 seat builder "$c" 2>/dev/null) || return 1
  else
    s=$(seat builder "$c" 2>/dev/null) || return 1
  fi
  agent=$(jq -r '.agent // ""' <<<"$s" 2>/dev/null) || return 1
  if [ -n "$agent" ] && [ "$(proxyroute "$agent" 2>/dev/null)" != proxy ]; then
    if [ "$agent" = codex ] && ! codex_poolhas "$c"; then
      acctfresh codex "" && return 0
    elif [ "$agent" != claude ] && [ "$agent" != codex ]; then
      acctfresh "$agent" "$(acctgroup "$agent" "$(jq -r '.model // ""' <<<"$s")")" && return 0
    elif [ "$agent" = claude ] && ! poolhas "$c"; then
      acctfresh claude "$(ctlacct "$c")" && return 0
    fi
  fi
  if poolhas "$c"; then
    roles=$(SEATCARD=${2:-} subaccts "$c" 2>/dev/null | cut -d ' ' -f 1 | sed 's/^review$/reviewer/' | sort -u)
    for r in $roles; do
      any=0; blocked=0
      while IFS= read -r a; do
        any=1
        if [ -n "$a" ] && ! acctdir "$a" >/dev/null 2>&1; then continue; fi
        acctfresh claude "$a" || { blocked=0; break; }
        blocked=1
      done < <(poolorder "$c" "$r")
      [ "$any" = 1 ] && [ "$blocked" = 1 ] && return 0
    done
  fi
  if codex_poolhas "$c"; then
    roles=$(SEATCARD=${2:-} cxsubaccts "$c" 2>/dev/null | cut -d ' ' -f 1 | sed 's/^review$/reviewer/' | sort -u)
    for r in $roles; do
      any=0; blocked=0
      while IFS= read -r a; do
        any=1
        _cli_acct_exists codex "$a" || continue
        acctfresh codex "$(_acct_alias "$a")" || { blocked=0; break; }
        blocked=1
      done < <(codex_poolorder "$c")
      [ "$any" = 1 ] && [ "$blocked" = 1 ] && return 0
    done
  fi
  return 1
}

# Atomic dual-slot <worktree>.acct sidecar ({out, events, used}), mode 0600, under flock.
# Never writes an email; stores only alias (null for default), 16-hex sig, cli, role, attempt.
acctsidecar_write() { # <worktree> <out|events> <cli> <role> <account> <sig> <attempt> [record_used: 1|0]
  local wt=$1 slot=$2 cli=$3 role=$4 acct=${5:-} sig=${6:-} attempt=${7:-1} used=${8:-1}
  local f=$wt.acct lk=$wt.acct.lock d cur out tmp
  [[ $slot =~ ^(out|events)$ ]] || { echo "conveyor: invalid sidecar slot: $slot" >&2; return 1; }
  [[ $attempt =~ ^[0-9]+$ ]] || attempt=1
  d=${wt%/*}; [ "$d" != "$wt" ] || d=.
  _acctstate_dircheck "$d" && p_no_symlink "$f" "account sidecar" && p_no_symlink "$lk" "account sidecar lock" || return 1
  (
    umask 077
    exec 7>>"$lk" || exit 1
    flock 7 || exit 1
    _acctstate_dircheck "$d" && p_no_symlink "$f" "account sidecar" || exit 1
    cur='{}'
    if [ -e "$f" ]; then
      cur=$(jq -ce 'objects' "$f" 2>/dev/null) || cur='{}'
    fi
    out=$(jq -ce --arg slot "$slot" --arg cli "$cli" --arg role "$role" --arg acct "$acct" \
      --arg sig "$sig" --argjson att "$attempt" --argjson rec "$used" '
      .[$slot] = {cli: $cli, role: $role, account: (if $acct == "" then null else $acct end),
                  sig: (if $sig == "" then null else $sig end), attempt: $att}
      | if $rec == 1 then
          ("\($cli):\($acct)") as $k
          | .used = ((.used // [] | arrays) + (if ((.used // [] | arrays) | index($k)) == null then [$k] else [] end))
        else . end' <<<"$cur") || exit 1
    tmp=$(mktemp "$d/.acct.XXXXXX") || exit 1
    { chmod 600 "$tmp" && printf '%s\n' "$out" > "$tmp" && mv -f "$tmp" "$f"; } || { rm -f "$tmp"; exit 1; }
  )
}

# Print the slot object JSON from <worktree>.acct, or fail if absent.
acctsidecar_read() { # <worktree> <out|events>
  [ -s "$1.acct" ] && jq -ce --arg s "$2" 'objects | .[$s] | objects' "$1.acct" 2>/dev/null
}

# Print unique Claude account aliases recorded in <worktree>.acct (used + out + events), one per line ("" for default).
acctsidecar_claudes() { # <worktree>
  [ -s "$1.acct" ] || return 1
  jq -r 'objects | [(.used // [] | arrays[] | strings | select(startswith("claude:")) | ltrimstr("claude:")),
    (.out? | objects | select(.cli == "claude") | (.account // "")),
    (.events? | objects | select(.cli == "claude") | (.account // ""))] | unique[]' "$1.acct" 2>/dev/null
}

# Summarize pool exhaustion across failed kinds map (JSON {"": "login", "second": "limit"}) and account-state.json.
# Outputs {allLogin, hasLimit, earliestReset}.
poolfail_summary() { # <control> <role> <kinds_json>
  local c=${1:-null} r=${2:-builder} kinds='{}' a info='' info_e='' u why
  [ -z "${3:-}" ] || kinds=$3
  while IFS= read -r a; do
    if [ -n "$a" ] && ! acctdir "$a" >/dev/null 2>&1; then continue; fi
    why=''; u=null
    if info_e=$(acctstate_entry claude "$a"); then
      why=$(jq -r '.why // "limit"' <<<"$info_e")
      u=$(jq -r '.until // null' <<<"$info_e")
    fi
    info+=$(jq -cn --arg a "$a" --arg w "$why" --argjson u "$u" --argjson k "$kinds" \
      '{account: $a, why: ($k[$a] // (if $w == "" then null else $w end)), until: $u}')$'\n'
  done < <(poolorder "$c" "$r")
  jq -cs '
    {allLogin: (length > 0 and all(.[]; .why == "login")),
     hasLimit: any(.[]; .why == "limit"),
     earliestReset: (map(select(.why == "limit") | .until | numbers) | min)}' <<<"$info" 2>/dev/null
}

# Check remaining dollar budget for folded spend JSON (without setting PROXY_NOW=1).
pool_budget_ok() { # <used_json> <step>
  [ -n "${USDBASE:-}" ] || return 0
  local spent
  spent=$(jq -cn --arg s "$2" --argjson u "$1" '[{step: $s} + $u]' 2>/dev/null | stepswork floor | jq -er 'if has("usd") and .usd == null then 0 else .usd | numbers end') || return 2
  usdleft "$spent"
}

# Append account alias ("" -> null) to a JSON array of attempted aliases.
pool_push_acct() { # <array_json> <account>
  jq -cn --argjson a "${1:-[]}" --arg x "${2:-}" '$a + [(if $x == "" then null else $x end)]'
}

# Format a pool-exhaustion reason naming the earliest reset time when any rung hit a quota limit.
pool_limit_msg() { # <how> <cli> <earliest_reset_epoch_or_null>
  local how=$1 cli=$2 rs=${3:-}
  if [[ $rs =~ ^[0-9]+$ ]] && [ "$rs" -gt 0 ]; then
    printf '%s; every %s account in the pool hit its limit (earliest reset at %s)\n' "$how" "$cli" "$(p_date "@$rs" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "$rs")"
  else
    printf '%s; every %s account in the pool is unavailable\n' "$how" "$cli"
  fi
}

# Attach account alias, attemptAccounts rollover history, and per-attempt fixed reasons onto a step JSON object (never emails).
acct_annotate() { # <json> <account> <attempt_accounts_json> [attempt_reasons_json]
  jq -c --arg a "${2:-}" --argjson list "${3:-[]}" --argjson reasons "${4:-[]}" '
    if type != "object" then . else
      (if $a == "" then del(.account) else . + {account: $a} end)
      + (if ($list | length) > 1 then {attemptAccounts: $list} else {} end)
      + (if ($list | length) > 1 and ($reasons | length) > 0 then {attemptReasons: $reasons} else {} end)
    end' <<<"$1" 2>/dev/null || printf '%s\n' "$1"
}

# Select the active eligible Claude pool rung before apihold() so a stale parent ACCT/RACCT never sleeps on an
# exhausted account. Returns 0 (setting caller's acct and ACCT/RACCT) to proceed, or 1 with a message to yield slot.
pool_preselect() { # <fn> <cli>
  local psel_a psumm a
  if psel_a=$(poolpick "$pctl" "$prole" '[]' 2>/dev/null); then
    acct=$psel_a
    if [ "$1" = claudereview ]; then RACCT=$psel_a; else ACCT=$psel_a; fi
    return 0
  fi
  psumm=$(poolfail_summary "$pctl" "$prole" '{}')
  if jq -e '.hasLimit == true' <<<"$psumm" >/dev/null 2>&1; then
    pool_limit_msg "no eligible $2 account available" "$2" "$(jq -r '.earliestReset // ""' <<<"$psumm")"
    return 1
  fi
  if jq -e '.allLogin == true' <<<"$psumm" >/dev/null 2>&1; then
    printf 'every Claude account in the pool needs sign-in (Claude work held; other CLIs continue)\n'
    return 1
  fi
  # All rungs were guard-blocked (not account-state blocked): let an in-flight card use the first listed rung.
  while IFS= read -r a; do
    if [ -n "$a" ] && ! acctdir "$a" >/dev/null 2>&1; then continue; fi
    acctfresh claude "$a" && continue
    acct=$a
    if [ "$1" = claudereview ]; then RACCT=$a; else ACCT=$a; fi
    return 0
  done < <(poolorder "$pctl" "$prole")
  printf 'every %s account in the pool is unavailable\n' "$2"
  return 1
}

# Handle a failed Claude pool try inside apirun(): updates caller's ptried/pkinds/used/APIUSED/acct/pattempt/pfresh/ppushed.
# Returns 0 to continue with next pool rung, 2 to invoke proxy fallback (caller runs retryspent), or 1 to stop with message.
pool_failover() { # <wt> <st> <o> <fn> <cli> <how> <t> <rc>
  local wt=$1 st=$2 o=$3 fn=$4 cli=$5 how=$6 t=$7 rc=$8 pwhy psumm pnext
  ptried=$(pool_push_acct "$ptried" "$acct")
  pkinds=$(jq -cn --argjson k "$pkinds" --arg a "$acct" --arg w "$pfail" '$k + {($a): $w}')
  preasons=$(jq -cn --argjson r "${preasons:-[]}" --arg w "${preason:-}" '$r + [$w]')
  used=$(jq -c 'del(.step, .start)' "$wt.spent" 2>/dev/null || echo "$used"); APIUSED=$used
  pwhy=$(acct_annotate "$(<"$wt.spent")" "$acct" "$plist" "$preasons"); printf '%s\n' "$pwhy" > "$wt.spent"
  if [ "$fn" = session1 ] && ! pool_budget_ok "$used" "$st"; then
    printf '%s; not tried again: its tries spent all that its dollar limit left\n' "$how"; return 1
  fi
  if pnext=$(poolpick "$pctl" "$prole" "$ptried" 2>/dev/null); then
    acct=$pnext
    if [ "$fn" = claudereview ]; then RACCT=$pnext; else ACCT=$pnext; fi
    pattempt=$((pattempt + 1)); pfresh=1 ppushed=0 APIRESUME='' APIRESUMED=''
    [ "$o" != "$wt.out" ] || [ ! -e "$wt.out.unpriced" ] || outfirst "$wt"
    return 0
  fi
  psumm=$(poolfail_summary "$pctl" "$prole" "$pkinds")
  if jq -e '.allLogin == true and .hasLimit == false' <<<"$psumm" >/dev/null 2>&1; then
    [ -z "${PROXY_NOW:-}" ] && [ "$(proxyrole claude 2>/dev/null)" = fallback ] && return 2
    printf 'every Claude account in the pool needs sign-in (Claude work held; other CLIs continue): %s\n' "${t%%$'\n'*}"
    [[ $t != *$'\n'* ]] || printf '%s\n' "${t#*$'\n'}"
    return 1
  fi
  pool_limit_msg "$how" "$cli" "$(jq -r '.earliestReset // ""' <<<"$psumm")"; return 1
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
#   - Antigravity: "Resets in <n>d<n>h<n>m<n>s" from now, each part optional
# Prints nothing on "Try again later." or unparseable reset text so acctmark() applies escalating bounded cooldowns.
limitreset() { # <words>
  local re_claude='You.ve hit your [^(]{0,80}resets (([A-Z][a-z]{2}) ([0-9]{1,2}), )?([0-9]{1,2}(:[0-9]{2})?[ap]m) \(([^)]+)\)'
  local re_cx_dated='[Tt]ry again at ([A-Z][a-z]{2}) ([0-9]{1,2})(st|nd|rd|th)?,? ([0-9]{4}) ([0-9]{1,2}(:[0-9]{2})? ?[AaPp][Mm])'
  local re_cx_time='[Tt]ry again at ([0-9]{1,2}(:[0-9]{2})? ?[AaPp][Mm])'
  local re_agy='[Rr]esets in (([0-9]{1,6})d)?(([0-9]{1,6})h)?(([0-9]{1,6})m)?(([0-9]{1,6})s)?'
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
  elif [[ $1 =~ $re_agy ]]; then
    m=("${BASH_REMATCH[@]}")
    t=$((10#0${m[2]} * 86400 + 10#0${m[4]} * 3600 + 10#0${m[6]} * 60 + 10#0${m[8]}))
    [ "$t" = 0 ] || echo $(($(date +%s) + t))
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
