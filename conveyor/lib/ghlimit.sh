# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run(), _tracker_type(), tracker_call()
# GitHub's limit for the account gh signs in with, used up (issue 2024). A gh reply that GitHub refused for it
# (ghlimited()) has the time the limit resets read (ghreset()) and kept in GHLIMIT (ghlimitput(), lib/paths.sh). Its
# readers, through ghwait(), are the pick (pick(), lib/pick.sh), which takes no card before that time, and the loop's
# issue reader (issuereader(), lib/issuereader.sh), which asks for no open issues before it. Health's reason says why
# (lib/views.sh). The card whose brief read GitHub refused is given back, not blocked (cardopen(), lib/card.sh). A merge
# GitHub's limit refused says when it resets (ghresetsay(); mergeone(), lib/push.sh).
# GitHub counts its limits in windows of an hour: a reset time not read, or one read as later than that, is an hour
# from now, so an odd reply never holds the pick for longer.
GHLIMIT_MAX=3600
# GitHub asks a client its secondary limit refused, with no Retry-After header given, to wait at least a minute.
GHLIMIT_SECONDARY=60
# Whether <stderr> says a tracker or GitHub's limit refused the call: hourly, secondary, or HTTP 429.
ghlimited() { [[ $1 == *'API rate limit'* || $1 == *'secondary rate limit'* || $1 == *'HTTP 429'* || $1 == *'Too Many Requests'* ]]; } # <stderr>
# The number in header <name> (lower case) of <a `gh api -i` reply, with no CR>, the first one; nothing when not there.
ghheader() { awk -F': *' -v h="$1" '$0 == "" { exit } tolower($1) == h && $2 ~ /^[0-9]+$/ { print $2; exit }' <<<"$2"; } # <name> <reply>
# The Retry-After wait (positive integer seconds) from a refused stderr (raw headers or GH_DEBUG=api `< Retry-After: N`).
ghretryafter() { awk -F': *' '{ sub(/\r$/, ""); sub(/^<[[:space:]]*/, ""); if (tolower($1) == "retry-after" && $2 ~ /^[0-9]+$/ && $2 + 0 > 0) a = $2 } END { if (a != "") print a }' <<<"$1"; } # <stderr>
# The reset epoch (seconds since 1970, clamped to now + GHLIMIT_MAX) parsed from Retry-After, RateLimit-Reset, or
# X-RateLimit-Reset headers (raw HTTP headers or debug `< Header: N` lines). Values < 1000000000 for RateLimit-Reset
# and X-RateLimit-Reset are treated as delta seconds from now; larger values are treated as Unix epoch seconds.
# Prints nothing when none of the three headers holds a non-negative integer.
ghresetheader() { # <headers> [now_epoch]
  local now=${2:-$EPOCHSECONDS} ra rl xl t=''
  read -r ra rl xl < <(awk -F': *' '
    { sub(/\r$/, ""); sub(/^<[[:space:]]*/, ""); k = tolower($1); v = $2; sub(/[[:space:]]+$/, "", v) }
    k == "retry-after" && v ~ /^[0-9]+$/ && v + 0 > 0 { ra = v }
    k == "ratelimit-reset" && v ~ /^[0-9]+$/ { rl = v }
    k == "x-ratelimit-reset" && v ~ /^[0-9]+$/ { xl = v }
    END { print (ra == "" ? "-" : ra), (rl == "" ? "-" : rl), (xl == "" ? "-" : xl) }' <<<"$1")
  if [ "$ra" != - ]; then t=$((now + ra))
  elif [ "$rl" != - ]; then if [ "$rl" -ge 1000000000 ]; then t=$rl; else t=$((now + rl)); fi
  elif [ "$xl" != - ]; then if [ "$xl" -ge 1000000000 ]; then t=$xl; else t=$((now + xl)); fi
  fi
  [ -n "$t" ] || return 0
  [ "$t" -le $((now + GHLIMIT_MAX)) ] || t=$((now + GHLIMIT_MAX))
  printf '%s\n' "$t"
}
# The wait (positive integer seconds, clamped to GHLIMIT_MAX) parsed from Retry-After, RateLimit-Reset, or
# X-RateLimit-Reset headers in a refused tracker stderr, via ghresetheader(). Prints nothing when absent or elapsed.
ghretrywait() { # <stderr> [now_epoch]
  local now=${2:-$EPOCHSECONDS} ep
  ep=$(ghresetheader "$1" "$now")
  [ -n "$ep" ] && [ "$ep" -gt "$now" ] || return 0
  printf '%s\n' "$((ep - now))"
}
# The time the limit resets, as an ISO time (UTC). For non-GitHub trackers, reads `tracker_call rate_limit`; for GitHub,
# runs one `gh api -i` call, which prints the headers of a refused reply too. Optional [retry-after seconds] from the
# refused call that triggered this reset check is honored (taking the larger when the reset query also returns
# Retry-After). With optional [rest], queries REST `rate_limit` for resources.core instead of GraphQL rateLimit (so a
# REST refusal does not read GraphQL's separate quota). Else, while the hourly limit has calls left (remaining above 0),
# the refusal was the secondary limit's, whose wait is not the hourly reset: it is GHLIMIT_SECONDARY from now. Else it is
# the body's reset time, else RateLimit-Reset or X-RateLimit-Reset header.
ghreset() { # [retry-after seconds] [rest]
  local o b t='' r a=${1:-} a2 tt=github
  [[ $a =~ ^[0-9]{1,12}$ ]] && [ "$a" -gt 0 ] || a=''
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" != github ] && declare -F tracker_call >/dev/null 2>&1; then
    o=$(tracker_call rate_limit 2>/dev/null) || o=''
    a2=$(jq -er '.retryAfter | numbers | floor | select(. > 0)' <<<"$o" 2>/dev/null) || a2=''
    if [[ $a2 =~ ^[0-9]{1,12}$ ]] && { [ -z "$a" ] || [ "$a2" -gt "$a" ]; }; then a=$a2; fi
    r=$(jq -er '.remaining | numbers | floor' <<<"$o" 2>/dev/null) || r=''
    if [ -n "$a" ]; then t=$((EPOCHSECONDS + a))
    elif [[ $r =~ ^[0-9]{1,12}$ ]] && [ "$r" -gt 0 ]; then t=$((EPOCHSECONDS + GHLIMIT_SECONDARY))
    else
      t=$(jq -er '.resetAt | strings | fromdateiso8601 | floor' <<<"$o" 2>/dev/null) \
        || t=$(jq -er '.resetEpoch | numbers | floor' <<<"$o" 2>/dev/null) || t=''
      if [[ $t =~ ^[0-9]{1,12}$ ]] && [ "$t" -lt 1000000000 ]; then t=$((EPOCHSECONDS + t)); fi
    fi
    [[ $t =~ ^[0-9]{1,12}$ ]] && [ "$t" -le $((EPOCHSECONDS + GHLIMIT_MAX)) ] || t=$((EPOCHSECONDS + GHLIMIT_MAX))
    jq -nr --argjson t "$t" '$t | todate'
    return
  fi
  if [ "${2:-}" = rest ]; then
    o=$(gh_run --timeout 30 api -i rate_limit 2>/dev/null < /dev/null) || :
  else
    o=$(gh_run --timeout 30 api -i graphql -f query='{rateLimit{remaining resetAt}}' 2>/dev/null < /dev/null) || :
  fi
  o=${o//$'\r'/}; b=${o#*$'\n\n'}; [ "$b" != "$o" ] || b=''
  a2=$(ghheader retry-after "$o")
  if [[ $a2 =~ ^[0-9]{1,12}$ ]] && [ "$a2" -gt 0 ] && { [ -z "$a" ] || [ "$a2" -gt "$a" ]; }; then a=$a2; fi
  if [ "${2:-}" = rest ]; then
    r=$(jq -er '.resources.core.remaining | numbers | floor' <<<"$b" 2>/dev/null) || r=$(ghheader x-ratelimit-remaining "$o")
  else
    r=$(jq -er '.data.rateLimit.remaining | numbers | floor' <<<"$b" 2>/dev/null) || r=$(ghheader x-ratelimit-remaining "$o")
  fi
  if [ -n "$a" ]; then t=$((EPOCHSECONDS + a))
  elif [[ $r =~ ^[0-9]{1,12}$ ]] && [ "$r" -gt 0 ]; then t=$((EPOCHSECONDS + GHLIMIT_SECONDARY))
  elif [ "${2:-}" = rest ]; then t=$(jq -er '.resources.core.reset | numbers | floor' <<<"$b" 2>/dev/null) || t=$(ghresetheader "${o%%$'\n\n'*}" "$EPOCHSECONDS")
  else t=$(jq -er '.data.rateLimit.resetAt | strings | fromdateiso8601 | floor' <<<"$b" 2>/dev/null) || t=$(ghresetheader "${o%%$'\n\n'*}" "$EPOCHSECONDS"); fi
  [[ $t =~ ^[0-9]{1,12}$ ]] && [ "$t" -le $((EPOCHSECONDS + GHLIMIT_MAX)) ] || t=$((EPOCHSECONDS + GHLIMIT_MAX))
  jq -nr --argjson t "$t" '$t | todate'
}
# Says, for the owner, that GitHub's limit refused a call, and when it resets (ghreset()) as HH:MM in time zone <zone>
# (the Board's, `conveyor.sh pr merge --time`; with none, this machine's). Optional [rest] reads the REST core limit.
# Used by the merge (mergeone(), lib/push.sh).
ghresetsay() { # [<zone> [rest]]
  local u t
  u=$(ghreset '' "${2:-}") && t=$([ -z "${1:-}" ] || export TZ=$1; jq -nr --arg u "$u" '$u | fromdate | strflocaltime("%H:%M")') || return 1
  echo "GitHub's limit for this account is used up; it resets at $t"
}
# Keeps <ISO time> as GHLIMIT's until, written whole (a reader never sees half a file).
ghlimitput() { local f=$GHLIMIT.$BASHPID; jq -cn --arg u "$1" '{until: $u}' > "$f" && mv -f "$f" "$GHLIMIT"; } # <ISO time>
ghpicked() { # <issue> from the picked queue, including who opened it
  [ -n "${CARDQUEUE:-}" ] && jq -ce --argjson n "$1" 'first(.[] | select(.number == $n and (.body | type) == "string"))' <<<"$CARDQUEUE"
}
# The issue a card's brief is built from (cardissueof(), lib/card.sh), with {number, title, body, labels, milestone} and
# optional key (when non-empty): from the open issues the pick read (ISSUES, asked() in lib/issues.sh) when that list
# holds its body, else from tracker_call get_issue for a non-GitHub tracker or from GitHub (gh issue view), error on
# stderr. Fails with 3 when a rate limit refused that read. Bug: each card asked GitHub again for the issue it was picked from.
# A queued start reads the issue and its parents from the same issue list, including authors and verified approvals.
# With fresh, always ask the active tracker (land-branch reads no list).
# With queue, the pre-build check uses only the latest saved copy.
# With parent (an issue a review follow-up names), one the picked queue does not hold is asked of GitHub: the queue holds
# open issues only. Bug: each follow-up of a closed issue blocked at its start, and lost its mockup and the owner's yes.
ghissue() { # <issue> [fresh | queue | parent]
  local v f rc err a tt=github
  if [ -n "${CARDQUEUE:-}" ] && [[ ${2:-} =~ ^(parent)?$ ]]; then
    ghpicked "$1" && return 0
    [ "${2:-}" = parent ] || { echo "conveyor: cannot read #$1 from the picked queue" >&2; return 1; }
  fi
  [ "${2:-}" != fresh ] && v=$(jq -ce --argjson n "$1" 'first(.[]? | objects | select(.number == $n and (.body | type) == "string")) | {number, title, body, labels, milestone} + (if (.key | type) == "string" and .key != "" then {key} else {} end)' "$ISSUES" 2>/dev/null) \
    && { printf '%s\n' "$v"; return 0; }
  [ "${2:-}" != queue ] || { echo "conveyor: cannot read #$1 from the saved queue" >&2; return 1; }
  [ -z "${GHRETRY:-}" ] || rm -f "$GHRETRY"
  f=$(mktemp) || return 1
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" != github ] && declare -F tracker_call >/dev/null 2>&1; then
    v=$(tracker_call get_issue "$(jq -cn --argjson n "$1" '{number: $n}')" 2>"$f"); rc=$?
    err=$(<"$f")
    [ ! -s "$f" ] || cat "$f" >&2
    if [ "$rc" = 0 ]; then
      v=$(jq -ce 'objects | select((.number | type) == "number" and (.body | type) == "string") | {number, title, body, labels, milestone} + (if (.key | type) == "string" and .key != "" then {key} else {} end)' <<<"$v" 2>/dev/null) || rc=1
    elif ghlimited "$err"; then
      rc=3
      a=$(ghretrywait "$err")
      [ -z "$a" ] || [ -z "${GHRETRY:-}" ] || printf '%s\n' "$a" > "$GHRETRY"
    fi
    rm -f "$f"
    if [ "$rc" = 0 ]; then printf '%s\n' "$v"; return 0; fi
    return "$rc"
  fi
  # GH_DEBUG=api logs response headers (including Retry-After) on stderr; debug request/response blocks are stripped before printing.
  v=$(GH_DEBUG=api gh_run issue view "$1" --json number,title,body,labels,milestone 2>"$f"); rc=$?
  err=$(<"$f")
  if grep -q '^\* Request took ' "$f"; then awk '/^\* Request at /{s=1;next} s && /^\* Request took /{s=0;next} !s' "$f" >&2
  elif [ -s "$f" ]; then cat "$f" >&2; fi
  if [ "$rc" != 0 ] && ghlimited "$err"; then
    rc=3
    a=$(ghretryafter "$err")
    [ -z "$a" ] || [ -z "${GHRETRY:-}" ] || printf '%s\n' "$a" > "$GHRETRY"
  fi
  rm -f "$f"
  [ "$rc" = 0 ] && printf '%s\n' "$v" || return "$rc"
}
# Gives back card <card> of <issue>, whose brief read GitHub's limit refused (ghissue(); cardopen(), lib/card.sh), as the
# loop gives back a card it stopped (turnended(), lib/run.sh): its lines move to the retried file, with no blocked line,
# so the issue is queued again, and its worktree goes. The reset time is kept first, so no pick takes the issue again
# before it. Fails when the lines cannot be moved, the worktree left: the card then blocks as a brief not made does.
# <refused issue>: the issue whose read was refused, when it is not <issue> (one up its follow-up chain, cardmockup(); chainbrief(), lib/session.sh).
ghback() { # <card> <issue> <worktree> [<refused issue>]
  local u a=''
  [ -z "${GHRETRY:-}" ] || [ ! -f "$GHRETRY" ] || { a=$(<"$GHRETRY"); rm -f "$GHRETRY"; }
  u=$(ghreset "$a") && ghlimitput "$u" || echo "conveyor: card $1: $GHLIMIT could not be written" >&2
  locked moveout '.card == $c' --arg c "$1" || return 1
  clean "$3"
  echo "conveyor: card $1: GitHub's limit for this account is used up, so the issue #${4:-$2} could not be read for the brief; the card is given back to the queue, and the pick waits until $u"
}
# While now is before GHLIMIT's until: prints why nothing is picked, and succeeds. Fails with no file, or once that time
# has passed. A file that is not {"until": "<ISO time>"} holds back no pick: it is refused, its first line named on stderr.
ghwait() {
  local w
  [ -e "$GHLIMIT" ] || return 1
  w=$(jq -rs 'if length == 1 and (.[0] | type) == "object" and (.[0] | keys) == ["until"] and (.[0].until | type) == "string"
      and ((.[0].until | try fromdateiso8601 catch null) | type) == "number"
    then .[0].until as $u | if ($u | fromdateiso8601) > now then $u else "" end else error("shape") end' "$GHLIMIT" 2>/dev/null) \
    || { echo "conveyor: $GHLIMIT is not {\"until\": \"<ISO time>\"}, so the pick does not wait on it: $(head -n 1 "$GHLIMIT" 2>/dev/null | cut -c 1-200)" >&2; return 1; }
  [ -n "$w" ] || return 1
  echo "GitHub's limit for this account is used up; picking again at $w"
}
