# SPDX-License-Identifier: Apache-2.0
# Startup check helpers for sessions that never began work or were refused by the API (sourced by lib/session.sh):
# signinstop(), startonce(), startnow(), and startcheck().
# After nostart(), for a step that runs nowhere else (no fallback route, or the fallback's own sign-in failed too): a
# sign-in failure pauses the loop with the step and its reason (signinpause()), as every card would meet it.
signinstop() { [ -z "$NOSTART_SIGNIN" ] || locked signinpause "$1: $NOSTART_SIGNIN" || true; } # <step>
# Whether a card blocked by a session that never began its work (nostart()), or that the API refused at each try (apitries()), is still put back by itself (startagain(), signinback()): an issue none of whose cards was put back so,
# or a main-red fix card (issue 0, by its id) none of whose cards for the same main commit (mainRed: redpick() gives each its own id) was put back so, nor the card itself;
# or a card with no GitHub issue (noIssue: a Self-heals batch, a review follow-up) none of whose cards of the same entry (entry) was put back so, nor the card itself. Bug: such a card the API
# refused at each try stayed blocked once the API answered again. testpick()'s own first retry (TCRETRY, lib/partwait.sh) is not such a put-back: it is made at once, while the API may
# still refuse. Never a Tests page card (testFile), whose retry testpick() limits.
startonce() { # <issue, or the card id of a main-red fix card or of a card with no GitHub issue>
  local n=$1 s=''; [[ $1 =~ ^[1-9][0-9]*$ ]] || { [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-.*-0$ ]] && n=0 && s=$(stdb ask card "$1" 2>/dev/null | jq -cs '(map(.mainRed? | strings) | first) as $m
    | (map(select(.noIssue? | strings) | .entry? | strings) | first) as $e | if $m then {k: "mainRed", v: $m} elif $e then {k: "entry", v: $e} else empty end' 2>/dev/null) && [ -n "$s" ]; } || return 1
  # Subshell resets caught traps before the pipeline runs in bash 5.3 (see pushunpushed(), lib/push.sh).
  ! ( stdb ask issue retried "$n" 2>/dev/null | jq -se --arg c "$1" --argjson s "${s:-null}" --arg tc "$TCRETRY" 'group_by(.card)[] | select(.[0].issue != 0 or .[0].card == $c or ($s != null and any(.[]; .[$s.k]? == $s.v)))
    | .[] | select(.step == "blocked" and (.spent.start | type) == "object" and .retriedWhy != $tc)' ) >/dev/null 2>&1
}
# What a check session runs on (startcheck()) for a session that never began its work (nostart()): the CLI and model
# its seat is set to now, so one the owner changed after the block is the one checked, on the account it ran on (none
# for a CLI other than claude or codex), with an OpenCode seat's effort (its variant: one OpenCode refused stays blocked). Fails when the seat is set to none.
# The seat is <issue>'s own when it has one (SEATCARD, seat()), as the card's session ran on it. Bug: the project's seat
# was read, so an issue set to an effort OpenCode refused was checked with none and put back to fail again.
startnow() { # <{seat, cli, model, account}> [<issue, or the card id of a main-red fix card>]
  local r s m a e SEATCARD=''
  # shellcheck disable=SC2034 # read by seat()
  [[ ${2:-} =~ ^[1-9][0-9]*$ ]] && SEATCARD=$2
  r=$(jq -r '.seat // empty' <<<"$1" 2>/dev/null); [ -n "$r" ] || return 1
  s=$(seat "$r") && jqget "$s" model m agent a effort e || return 1
  # A fix or testFix seat takes the builder's route, as its session does.
  local p=$r; case $r in fix | testFix) p=builder ;; esac
  [ "$a" != codex ] || m=$(PROXY_ROLE=$p codexmodel "$m") || return 1
  jq -c --arg c "$a" --arg m "$m" --arg e "$e" '{seat, cli: $c, model: $m, account: (if $c == "claude" or $c == "codex" then .account // "" else "" end)} + (if $c == "opencode" and $e != "" and $e != "null" then {effort: $e} else {} end)' <<<"$1"
}
# A check session: the CLI, model and account startnow() gives, asked for one word in an empty folder, under 120 s, with no project settings, on its seat's route. Succeeds when it ends well (exit 0). OpenCode and agy run read-only as an ask does (askmodel()): ocrun() at the effort startnow() gives (none without one), its session then deleted (ocpurge()); agy's agyro() after agyready <folder> readonly, whose failure fails the check.
startcheck() { # <{seat, cli, model, account[, effort]}>
  local cli m a d rc e
  jqget "$1" cli cli model m account a effort e || return 1; [ "$e" != null ] || e=''
  d=$(mktemp -d) || return 1
  # On the route its seat's role takes (proxyroute()).
  local PROXY_ROLE; PROXY_ROLE=$(jq -r '.seat // "builder"' <<<"$1"); [ "$PROXY_ROLE" = reviewer ] || PROXY_ROLE=builder
  case $cli in
    claude) (cd "$d" && a=$(acctenv "$a") && proxyenv && cacheenv && acctrun "$a" bare && claudebare "$d" \
      && exec timeout --kill-after=10 120 claude -p --model "$m" "${CLAUDE_ARGS[@]}" --no-session-persistence <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    codex) (cd "$d" && CXACCT=$a cxcardargs "" "$a" && codexsb read-only sandbox && exec timeout --kill-after=10 120 codex exec --skip-git-repo-check "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$m" - <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    opencode) (REVIEW_TIMEOUT=120 ocrun "$d" "$m" "$e" <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-); rc=$?; ocpurge "$d"; (exit "$rc") ;;
    antigravity) agyready "$d" readonly >/dev/null && (REVIEW_TIMEOUT=120 agyro "$d" "$m" "" <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    *) false ;;
  esac; rc=$?
  # Its login failed and the proxy is its role's fallback: checked again at once through the proxy.
  if loginfallback "$rc" "$cli" "$d.out"; then PROXY_NOW=1 startcheck "$1"; rc=$?; fi
  rm -rf "$d" "$d.out"; return $rc
}
# Last non-blank line of text without CR, optionally stripping a leading "conveyor: ", at most 400 characters.
cxcrederr() { # <text> [strip]
  local line
  line=$(awk 'NF { l = $0 } END { print l }' <<<"${1//$'\r'/}")
  [ "${2:-}" != strip ] || line=${line#conveyor: }
  printf '%s' "${line:0:400}"
}
# Check cxreviewcred() for [account]: return 0 when usable, else print its last stderr line (at most 400 chars,
# without a leading "conveyor: ") and return 1.
cxreviewcredcheck() { # [account]
  local err line
  err=$(cxreviewcred "${1:-}" 2>&1 >/dev/null) && return 0
  line=$(cxcrederr "$err" strip)
  [ -n "$line" ] || line="cxreviewcred failed with no error output"
  printf '%s' "$line"
  return 1
}
# On Linux, when the reviewer seat is Codex and does not go through a proxy, verify cxreviewcred() for the review
# account the card would use. Prints the refusal line and returns 1 when unusable.
cxreviewready() { # [agent]
  local s a=${1:-} PROXY_ROLE=reviewer e
  p_darwin && return 0
  if [ -z "$a" ]; then
    s=$(seat reviewer) && jqget "$s" agent a || return 0
  fi
  [ "$a" = codex ] || return 0
  [ "$(proxyroute codex 2>/dev/null)" != proxy ] || return 0
  e=$(cxreviewcredcheck "${CXACCT:-}") || { printf '%s\n' "$e"; return 1; }
}
