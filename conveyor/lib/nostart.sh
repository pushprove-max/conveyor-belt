# SPDX-License-Identifier: Apache-2.0
# Failure classification for sessions and reviews that never began work (sourced by lib/session.sh): nostart().
# A failed session or review (exit other than 0 or 124) with no turn past its first and no token stopped before work.
# A Codex sign-in refusal in the last error event also counts after work began. A hardware key request stays blocked.
# Sets NOSTART_WHY to its reason: the cause, named from its exit (137 or 143: a signal ended it, on any
# route) or else from the CLI's own words (a session through a proxy or the
# API: that route at its base URL, never a sign-in to it), its exit and what to do; under it those words (NOSTARTSAID,
# then the last lines of its stderr) as cliwords() keeps them. Sets NOSTART_START to the seat (builder or reviewer),
# CLI, model and account it ran on: a check session on that seat as it is set then runs before the card is put back
# (startagain(), startnow()). Fails, setting neither, for any other session. NOSTART_LOGIN: the login's state when
# the cause is the login (expired: its words say expired, refresh, revoked or refused; else not set), else empty.
# NOSTART_SIGNIN, when the cause is the login: the sign-in failure (expired, was refused or is missing) and what to
# run, for the pause (signinstop()); NOSTART_START then has signin: true, so a resume puts the card back
# (signinback(); a check session, startagain(), puts back a card of issue 0 blocked for any other cause; a Tests page
# card stays blocked, as startonce() refuses it). Else empty.
nostart() { # <exit> <the step's fields> <output file> <stderr file> <cli> <model> <builder|reviewer|fix|testFix> <account, "" for the default login> <worktree> [last session error]
  local raw words cause todo n p px c=${9##*/} refused='' last=${10:-}
  NOSTART_LOGIN='' NOSTART_SIGNIN=''
  [ "$1" != 0 ] && [ "$1" != 124 ] && [ ! -e "$9.stalled" ] || return 1
  # Codex can lose its login after work starts. A hardware key challenge must stay blocked even on the first turn.
  if [ "$5" = codex ]; then
    [[ ${last,,} != *"hardware key"* ]] || return 1
    [[ ${last,,} =~ $CODEXREFRESH ]] && refused=1
  fi
  [ -n "$refused" ] || jq -e '([.tokens // {} | .[] | numbers] | add // 0) == 0 and (.stats.turns // 0) <= 1' <<<"$2" >/dev/null 2>&1 || return 1
  raw=$( { jq -rRn "$NOSTARTSAID" "$3" 2>/dev/null; tail -n 20 "$4" 2>/dev/null; } | tr -d '\000')
  words=$(cliwords "$raw")
  # Name the proxy or API by CLI for Antigravity and OpenCode, by base URL for Claude and Codex.
  px=''
  if [ "$(proxyroute "$5")" = proxy ]; then
    case $5 in
      codex) p=$(codexproxyset) ;;
      claude) p=$(claudeproxy) ;;
      *) p=$(cliproxy "$5") ;;
    esac
    px=$(jq -r --arg cli "$5" '(if .kind == "api" then "API" else "proxy" end) as $kind
      | if $cli == "antigravity" or $cli == "opencode" then "the \($cli) \($kind)"
        else "the \($kind) at \(.baseUrl // "https://api.anthropic.com")" end' <<<"$p")
  fi
  # Exit 137 or 143: a signal (9 or 15) ended the CLI, on any route; its proxy or the API did not.
  if [ "$1" = 137 ] || [ "$1" = 143 ]; then
    if [ "$1" = 137 ]; then cause="the $5 CLI was killed (signal 9)"; else cause="the $5 CLI ended (signal 15)"; fi
    cause+=", not by the proxy or the API"; todo="check for an out-of-memory kill or a stop"
  elif [ "$1" = 127 ] || grep -Eqi "(^|[^a-z])$5: (command )?not found" <<<"$raw"; then
    cause="the $5 CLI is not installed"; todo="install it, or set the $7 to a CLI this host has (conveyor.sh control, or Rules on the Board)"
  elif [ "$5" = opencode ] && grep -qF 'Variant unavailable' <<<"$raw"; then cause="OpenCode has no effort of the $7's for the model $6 (Variant unavailable)"; todo="set the $7 to another effort, or Default effort (conveyor.sh control, or Rules on the Board)" # OpenCode's provider.no-route error: the model has no variant of the seat's effort (its words below name it); not tried at another effort
  elif [ -n "$refused" ] || grep -Eqi "$LOGINSAID" <<<"$raw"; then
    NOSTART_LOGIN='not set'; ! grep -Eqi 'expired|refresh|revoked|refused' <<<"$raw" || NOSTART_LOGIN=expired
    if [ -n "$refused" ]; then cause='was refused'
    elif grep -Eqi 'expired|refresh' <<<"$raw"; then cause=expired
    elif grep -Eqi 'revoked|refused|invalid|unauthori[sz]ed|denied' <<<"$raw"; then cause='was refused'; else cause='is missing'; fi
    if [ -n "$px" ]; then
      # Through a proxy or the API: their refusal, never a sign-in to the route, which has none.
      cause="$px refused the call"; todo="check ${px% at *} and the key it is sent"
      [[ $5 != @(claude|codex) ]] || todo+=" (conveyor.sh doctor makes one call through it)"
      if [ "$5" = claude ] && grep -qi 'oauth' <<<"$raw" && grep -Eqi 'expired|refresh' <<<"$raw"; then
        cause+=": its answer says Claude Code's own sign-in expired"; todo="run claude /login${8:+ on the account $8}, or $todo"; fi
    else case $5 in
      codex) cause="the Codex sign-in $cause"; todo="run codex login (or set up the proxy route)" ;;
      opencode) cause="the OpenCode sign-in $cause"; todo="run opencode auth login" ;;
      antigravity) cause="the agy sign-in $cause"; todo="run agy in a terminal and sign in" ;;
      *) cause="Claude Code's own sign-in $cause"; todo="run claude /login${8:+ on the account $8} (or set up the proxy route)" ;;
    esac; fi
    todo+=", then conveyor.sh control resume"; NOSTART_SIGNIN="$cause; $todo"
  elif grep -Eqi 'model' <<<"$raw" && grep -Eqi 'not found|not_found|not exist|unknown|invalid|not available|not supported|access' <<<"$raw"; then
    cause="the $5 CLI cannot run the model $6 on this account"; todo="set the $7 to a model the account has (conveyor.sh control, or Rules on the Board)"
  elif grep -Eqi 'setting|config' <<<"$raw"; then
    cause="the $5 CLI stopped on a settings error"; todo="fix the setting its words below name"
  elif [ -n "$px" ]; then cause="the call through $px failed"; todo="check ${px% at *}, as its words below say"
  else cause="the $5 CLI stopped before any work"; todo="fix what its words below say"; fi
  # A card's worktree is named by its card id, c<time>-<project>-<issue> (pick()); a lane's preview is not a card.
  n=${c##*-}; [[ $n =~ ^[1-9][0-9]*$ ]] || n=$c
  if ! startonce "$n"; then [[ ! $c =~ ^c[0-9]{8}T[0-9]{6}- ]] || todo+=", then retry the card (conveyor.sh retry $n, or Retry on the Board)"
  elif [ -n "$NOSTART_SIGNIN" ]; then todo+=". The card is put back once by itself on resume"
  else todo+=". The card is put back once by itself when a check session on the $7's CLI and model starts"; fi
  NOSTART_WHY="$cause ($(exitsaid "$1" 0)): $todo"$'\n'"${words:-(the $5 CLI wrote nothing)}"
  NOSTART_START=$(jq -cn --arg s "$7" --arg c "$5" --arg m "$6" --arg a "$8" --arg g "$NOSTART_SIGNIN" '{seat: $s, cli: $c, model: $m, account: $a}
    + if $g == "" then {} else {signin: true} end')
}
