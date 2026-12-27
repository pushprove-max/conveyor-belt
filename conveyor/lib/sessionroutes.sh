# SPDX-License-Identifier: Apache-2.0
# The routes of a session (proxyroute()): a step's fields with the route it
# took (subscription or proxy) when a proxy is set for its CLI; as they are when none is.
routed() { jq -c --arg r "$(proxyroute "${2:-claude}")" 'if $r == "" then . else . + {route: $r} end' <<<"$1"; } # <the step's fields> [cli]
# The state of each route as the last Claude session or review on it found it, for the Board's Health (health()):
# {subscription: {state, at}, proxy: {state, at}}, state works, expired, not set (its login failed: nostart()'s
# NOSTART_LOGIN) or fails (the proxy's), in ROUTES (control.sh). Written whole beside its place and moved in.
routeset() { # <subscription|proxy> <state>
  local t=$ROUTES.$BASHPID
  { cat "$ROUTES" 2>/dev/null || echo null; } | jq -c --arg r "$1" --arg s "$2" 'if type == "object" then . else {} end | .[$r] = {state: $s, at: (now | todate)}' > "$t" 2>/dev/null \
    && mv -f "$t" "$ROUTES" || rm -f "$t"
}
# After a Claude session or review: <0> when nostart() named why it never began its work, else <1>. The route it took
# works, or it failed: through the proxy, for any cause (a proxy that is stopped refuses the connection, which is no
# login cause); on the subscription, only when its login failed (NOSTART_LOGIN), as another cause says nothing of it.
routedone() { # <0|1>
  local r; r=$(proxyroute); r=${r:-subscription}
  if [ "$1" != 0 ]; then routeset "$r" works
  elif [ "$r" = proxy ]; then routeset proxy fails
  elif [ -n "$NOSTART_LOGIN" ]; then routeset subscription "$NOSTART_LOGIN"; fi
}
# Codex can lose its login after a paid turn. Count that turn on either exit of the proxy call.
retryspent() { # <first fields with step> <reason> <command> <worktree> ...
  local first=$1 why=$2 wt=$4 result rc spent APIUSED=${APIUSED:-null}
  shift 2
  if [ "$1" = session1 ] && ! jq -e '.cli == "codex" and .usage != null' <<<"$first" >/dev/null; then
    result=$(PROXY_NOW=1 "$@") && { printf '%s\n' "$result"; return 0; }
    bothsaid "$why" "$result"
    return 1
  fi
  if [ "$1" = session1 ]; then
    if [ "$APIUSED" = null ]; then APIUSED=$first
    else APIUSED=$(jq -ce --argjson p "$APIUSED" "$APIFOLD" <<<"$first") || return 1; fi
    if [ -n "${USDBASE:-}" ]; then
      spent=$(jq -cs . <<<"$APIUSED" | stepswork floor | jq -er 'if has("usd") and .usd == null then 0 else .usd | numbers end') ||
        { echo "${why%%$'\n'*}; could not price the session before the proxy retry"; return 1; }
      usdleft "$spent" || { echo "${why%%$'\n'*}; not run again: its tries spent all that its dollar limit left"; return 1; }
    fi
  fi
  rm -f "$wt.spent"
  result=$(PROXY_NOW=1 "$@"); rc=$?
  if [ "$rc" = 0 ]; then
    jq -ce --argjson p "$first" "$APIFOLD" <<<"$result"
    return
  fi
  spent=$first
  if [ -s "$wt.spent" ]; then
    spent=$(jq -ce --argjson p "$first" "$APIFOLD" "$wt.spent") || return 1
  fi
  printf '%s\n' "$spent" > "$wt.spent" || return 1
  bothsaid "$why" "$result"
  return "$rc"
}
# The reason of a step that failed on its subscription login and again through the fallback proxy: both causes on its
# first line, then each one's words below it.
bothsaid() { # <the subscription try's reason> <the proxy try's reason>
  printf 'on the subscription login, %s; through the proxy, %s\n' "${1%%$'\n'*}" "${2%%$'\n'*}"
  [[ $1 != *$'\n'* ]] || printf '%s\n' "${1#*$'\n'}"
  [[ $2 != *$'\n'* ]] || printf '%s\n' "${2#*$'\n'}"
}
