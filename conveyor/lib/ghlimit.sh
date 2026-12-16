# SPDX-License-Identifier: Apache-2.0
# GitHub's limit for the account gh signs in with, used up (issue 2024). A gh reply that GitHub refused for it
# (ghlimited()) has the time the limit resets read (ghreset()) and kept in GHLIMIT (ghlimitput(), lib/paths.sh). Its
# readers, through ghwait(), are the pick (pick(), lib/pick.sh), which takes no card before that time, and the loop's
# turn and --only startup report (turnask(), onlyreport(), lib/run.sh), which ask GitHub for no open issues before it; health's reason says why
# (lib/views.sh). The card whose brief read GitHub refused is given back, not blocked (cardopen(), lib/card.sh). A merge
# GitHub's limit refused says when it resets (ghresetsay(); mergeone(), lib/push.sh).
# GitHub counts its limits in windows of an hour: a reset time not read, or one read as later than that, is an hour
# from now, so an odd reply never holds the pick for longer.
GHLIMIT_MAX=3600
# GitHub asks a client its secondary limit refused, with no Retry-After header given, to wait at least a minute.
GHLIMIT_SECONDARY=60
# Whether <gh's stderr> says GitHub's limit refused the call: the hourly one ("API rate limit") or the secondary one.
ghlimited() { [[ $1 == *'API rate limit'* || $1 == *'secondary rate limit'* ]]; } # <gh's stderr>
# The number in header <name> (lower case) of <a `gh api -i` reply, with no CR>, the first one; nothing when not there.
ghheader() { awk -F': *' -v h="$1" '$0 == "" { exit } tolower($1) == h && $2 ~ /^[0-9]+$/ { print $2; exit }' <<<"$2"; } # <name> <reply>
# The Retry-After wait (positive integer seconds) from a refused gh stderr (raw headers or GH_DEBUG=api `< Retry-After: N`).
ghretryafter() { awk -F': *' '{ sub(/\r$/, ""); sub(/^<[[:space:]]*/, ""); if (tolower($1) == "retry-after" && $2 ~ /^[0-9]+$/ && $2 + 0 > 0) a = $2 } END { if (a != "") print a }' <<<"$1"; } # <stderr>
# The time the limit resets, as an ISO time (UTC), from one `gh api -i` call, which prints the headers of a refused
# reply too. Optional [retry-after seconds] from the refused call that triggered this reset check is honored (taking the
# larger when the reset query also returns Retry-After). With optional [rest], queries REST `rate_limit` for
# resources.core instead of GraphQL rateLimit (so a REST refusal does not read GraphQL's separate quota). Else, while
# the hourly limit has calls left (remaining above 0), the refusal was the secondary limit's, whose wait is not the
# hourly reset: it is GHLIMIT_SECONDARY from now. Else it is the body's reset time, else the X-RateLimit-Reset header
# (seconds since 1970).
ghreset() { # [retry-after seconds] [rest]
  local o b t r a=${1:-} a2
  [[ $a =~ ^[0-9]{1,12}$ ]] && [ "$a" -gt 0 ] || a=''
  if [ "${2:-}" = rest ]; then
    o=$(timeout 30 gh api -i rate_limit 2>/dev/null < /dev/null) || :
  else
    o=$(timeout 30 gh api -i graphql -f query='{rateLimit{remaining resetAt}}' 2>/dev/null < /dev/null) || :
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
  elif [ "${2:-}" = rest ]; then t=$(jq -er '.resources.core.reset | numbers | floor' <<<"$b" 2>/dev/null) || t=$(ghheader x-ratelimit-reset "$o")
  else t=$(jq -er '.data.rateLimit.resetAt | strings | fromdateiso8601 | floor' <<<"$b" 2>/dev/null) || t=$(ghheader x-ratelimit-reset "$o"); fi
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
# The issue a card's brief is built from (cardissueof(), lib/card.sh), as gh issue view prints it: from the open issues
# the pick read (ISSUES, asked() in lib/issues.sh) when that list holds its body, else asked of GitHub, gh's error on
# stderr. Fails with 3 when GitHub's limit refused that read. Bug: each card asked GitHub again for the issue it was picked from.
# With fresh, always asked of GitHub: a slice's parent (sliceget(), lib/paths.sh) is not the issue the pick read, and the
# list can be older than the owner's last edit of it (land-branch reads no list). Bug: a part missed a ruling saved since.
ghissue() { # <issue> [fresh]
  local v f rc err a
  [ "${2:-}" != fresh ] && v=$(jq -ce --argjson n "$1" 'first(.[]? | objects | select(.number == $n and (.body | type) == "string")) | {number, title, body, labels, milestone}' "$ISSUES" 2>/dev/null) \
    && { printf '%s\n' "$v"; return 0; }
  [ -z "${GHRETRY:-}" ] || rm -f "$GHRETRY"
  f=$(mktemp) || return 1
  # GH_DEBUG=api logs response headers (including Retry-After) on stderr; debug request/response blocks are stripped before printing.
  v=$(GH_DEBUG=api gh issue view "$1" --json number,title,body,labels,milestone 2>"$f"); rc=$?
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
