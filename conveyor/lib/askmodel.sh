# SPDX-License-Identifier: Apache-2.0
# One answer with no tools: Claude's haiku alias or the seat's own model (for Antigravity, when that name carries a different effort suffix and the
# same model with <effort> is listed by Antigravity, that one), at <effort>, <seconds> at most, run in <folder> (a scratch folder the caller removes), the answer left in <folder>/answer. Returns the CLI's exit (124: the timeout);
# when no CLI could be started, a Claude seat sent back an error or an empty answer, or an Antigravity seat exited non-zero with error output, 1 (or its exit) with why on stdout (nothing else is printed there). With ASKSEAT=judge it runs on
# the judge's seat, its own CLI and model (the split check, lib/slices.sh); ASKSEAT=reviewer, the reviewer's (doctor's check, askcheck()). <a JSON schema> (its text) goes to a claude that takes --json-schema (claudedyn(), lib/control.sh):
# its answer is then its structured_output, as JSON, when it gives one; to a codex that takes --output-schema (codexcaps() schema), made strict (CXSTRICT), as <folder>/schema.json, its answer then that JSON. Other CLIs, and one without the
# flag, are asked as with none.
askmodel() { # <folder> <seconds> <effort> <the control record, or ""> <prompt> [<a JSON schema>]
  local d=$1 p=$5 s a agent model acct rc js=() so=false w e
  local start=$SECONDS use result=ok
  s=$(seat "${ASKSEAT:-builder}" "$4") && jqget "$s" agent agent model model \
    || { echo "no ${ASKSEAT:-builder} model"; return 1; }
  if [ -z "${ASKSEAT:-}" ]; then
    if [ "$agent" = claude ]; then
      model=haiku
    # Antigravity names carry their effort, and agyexec() omits --effort when it conflicts: pick the asked effort's model when listed.
    elif [ "$agent" = antigravity ] && [ -n "${3:-}" ] && s=$(agyeffortsuffix "$model") && [ "$s" != "$3" ]; then
      e="${model%-"$s"}-$3"
      hostclis >/dev/null || { echo "could not read the Antigravity model report from $CLIS"; return 1; }
      if jq -e --arg m "$e" "$MODELCAT"' agylist(.) | index([$m]) != null' <<<"$HOST_R" >/dev/null; then model=$e; fi
    fi
  fi
  # Record the model askmodel() chose so callers that log usage do not repeat this rule.
  printf '%s\n' "$model" > "$d/model"
  case $agent in
    claude) acct=$(acctenv "$(ctlacct "$4")") || { echo "$acct"; return 1; }; claudebare "$d" || { echo "no settings file for the call"; return 1; } # CLAUDE_ARGS (lib/control.sh)
      [ -z "${6:-}" ] || [ "$CONVEYOR_CLAUDESCHEMA" != 1 ] || { js=(--json-schema "$6"); so=true; }
      (cd "$d" && proxyenv && cacheenv && acctrun "$acct" bare && exec timeout --kill-after=10 "$2" claude -p --model "$model" --effort "$3" "${CLAUDE_ARGS[@]}" \
        --no-session-persistence --output-format json "${js[@]}" <<<"$p" > "$d/raw" 2> "$d/err" 8>&- 9>&-); rc=$? ;;
    codex) model=$(codexmodel "$model") || { echo "$model"; return 1; }
      # The model id a family name resolved to, for a caller that records the call by the model it ran on (pickcall()); the schema, as the Codex can take it.
      printf '%s\n' "$model" > "$d/model"; codexcaps; [ -z "${6:-}" ] || [[ " $CODEX_CAPS " != *" schema "* ]] || { jq -c "$CXSTRICT" <<<"$6" > "$d/schema.json" && js=(--output-schema "$d/schema.json"); } || { echo "the JSON schema could not be written for Codex"; return 1; }
      # --json: its events go to err, the usage of each turn among them (codexread.jq), for a caller that records the call (pickcall()).
      (cd "$d" && cxcardargs "" "${CXACCT:-}" && codexsb read-only sandbox && exec timeout --kill-after=10 "$2" codex exec --json --skip-git-repo-check "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$3\"" \
        -c 'web_search="disabled"' "${js[@]}" -o "$d/answer" - <<<"$p" > "$d/err" 2>&1 8>&- 9>&-); rc=$? ;;
    opencode) (REVIEW_TIMEOUT=$2 ocrun "$d" "$model" "$3" <<<"$p" > "$d/events" 2> "$d/err" 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$OPENCODEANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    # agy reads only, in the scratch folder (agyready readonly, lib/agy.sh).
    antigravity) s=$(agyready "$d" readonly) || { echo "$s"; return 1; }
      (REVIEW_TIMEOUT=$2 agyro "$d" "$model" "$3" <<<"$p" > "$d/events" 2> "$d/err" 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$AGYANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    *) rc=1 ;;
  esac
  # Its login failed and the proxy is the builder's fallback: asked again at once through the proxy.
  case $agent in claude) a=$d/raw ;; opencode|antigravity) a=$d/events ;; *) a=$d/answer ;; esac
  ! loginfallback "$rc" "$agent" "$a" "$d/err" || { PROXY_NOW=1 askmodel "$@"; return; }
  # Only calls outside a card opt in. Picks, split checks and card notes keep their own usage.
  if [ -n "${ASKSPEND:-}" ]; then
    use=$(askuse "$agent" "$d" "$model" "$3" "$((SECONDS - start))") || { echo "could not read usage for $ASKSPEND"; return 1; }
    [ "$rc" = 0 ] || result=failed
    record "ask-$ASKSPEND" 0 ask "$result" "$use" || return 1
  fi
  if [ "$agent" = antigravity ]; then
    if [ "$rc" != 0 ]; then
      w=$(cliwords "$(jq -rRn "$NOSTARTSAID" "$d/events" 2>/dev/null | tr -d '\000')" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
      e=$(cliwords "$(tail -n 20 "$d/err" 2>/dev/null | tr -d '\000')" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
      [ -z "$w$e" ] || jq -rn --arg s "${ASKSEAT:-builder}" --arg rc "$rc" --arg w "$w" --arg e "$e" '
        "the \($s) sent back an error (exit \($rc))"
        + (if $w == "" then "" else ": " + $w end)
        + (if $e == "" then "" else "; its error output: " + $e end)'
    fi
    return $rc
  fi
  [ "$agent" = claude ] || return $rc
  # Claude's JSON answer: its result is the answer (asked with a schema, its structured_output, as JSON, when it has one). One that is
  # an error, or an empty result, fails the call with why, as a Claude seat can exit 0 with an empty result and no error (issue 800); with no JSON, a call that failed returns its exit, for the caller to name.
  s=$(jq -Rn '[inputs | fromjson? | objects | select(has("result") or has("is_error"))] | last // empty' "$d/raw" 2>/dev/null) || s=''
  [ -n "$s" ] || [ "$rc" = 0 ] || return $rc
  if [ -n "$s" ] && jq -e --argjson so "$so" '(.is_error != true) and (($so and .structured_output != null) or (.result | type == "string" and test("\\S")))' <<<"$s" >/dev/null 2>&1; then
    jq -j --argjson so "$so" 'if $so and .structured_output != null then .structured_output | if type == "string" then . else tojson end else .result end' <<<"$s" > "$d/answer"; return $rc
  fi
  a=$(cliwords "$(tail -n 20 "$d/err" 2>/dev/null)" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
  jq -rn --argjson j "${s:-null}" --arg s "${ASKSEAT:-builder}" --arg rc "$rc" --arg w "$(cliwords "$(jq -r '.result | strings' <<<"${s:-null}")" | paste -sd ' ' -)" --arg e "$a" '
    ($j.num_turns | if . == null then "no count of turns" elif . == 1 then "1 turn" else "\(.) turns" end) as $t
    | if $j == null then "the \($s) sent back no answer that reads as Claude'"'"'s JSON output (exit \($rc))"
      elif $j.is_error == true then "the \($s) sent back an error (exit \($rc), \($t))\(if $w == "" then "" else ": " + $w end)"
      else "the \($s) sent back an empty answer (exit \($rc), \($t))" end
    + (if $e == "" then "; no error output" else "; its error output: " + $e end)'
  [ "$rc" = 0 ] && return 1 || return $rc
}
