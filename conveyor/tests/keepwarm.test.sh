#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the keep-warm worker of a card's warm Claude session (keepwarm(), warmon(), warmping(),
# lib/claudelast.sh) and the route its record holds (session1(), lib/session.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A shared prefix hid a cache rebuild and bought another ping. Pings also lost the build's effort.
t_keepwarmcache() {
  setup '[]'
  : > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7
    git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    answer() {
      jq -cn --argjson r "$1" --argjson c "$2" "
        {type: \"system\", subtype: \"init\"}, {type: \"assistant\", message: {model: \"m\", usage:
          {input_tokens: 0, cache_read_input_tokens: \$r, cache_creation_input_tokens: \$c}}},
        {type: \"result\", is_error: false, result: \"done\"} | .session_id = \"s-cache\"" > "$STUB/claude-usage"
    }
    answer 88000 2000
    CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"")
    s=$(seat fix) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 4
    { read -r model; read -r dir; read -r _; } <<<"$r"
    cat "$STUB/claude-usage" > "$w.out"
    claudelast "$w" claude "$model" "$dir" build brief "" "$(cltools "$w")" low
    jq -r .effort "$w.claudelast"
    jq ".end = 1" "$w.claudelast" > "$w.old" && mv "$w.old" "$w.claudelast" || exit 5
    warmdue() { echo 0; }
    record() { echo "$4"; }
    answer 6000 84000
    (keepwarm "$w")
    jq -r .reason "$w.warm"
    warmrec c7 7 "$w"
    jq -r .end "$w.claudelast"
    answer 88000 2000
    warmping "$w" && jq -e ".end > 1" "$w.claudelast" || exit 6
    grep -q -- "--effort low" "$STUB/sessions" || exit 7
    [ "$(seat fix | jq -r .effort)" != low ] && fixcanresume "$w" || exit 8
    answer 40000 1000
    ! warmping "$w" || exit 10
    jq "del(.effort, .ctx)" "$w.claudelast" > "$w.old" && mv "$w.old" "$w.claudelast" || exit 11
    : > "$STUB/sessions"
    answer 6000 84000
    ! warmping "$w" || exit 12
    answer 6000 6000
    warmping "$w" || exit 13
    ! grep -q -- "--effort" "$STUB/sessions"'
  [ "$RC" = 0 ] && [ "$(head -1 "$T/$CASE/run.out")" = low ] &&
    grep -Eq '6000.*84000.*90000' "$T/$CASE/run.out" &&
    [ "$(tail -n +3 "$T/$CASE/run.out")" = $'failed\n1\ntrue' ] ||
    fail "cache rebuild, effort replay or higher-effort resume (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals list (E2, E3 of its review). Bug it catches: warmon() for a review kept the keepwarm() still running from
# the checks, which could have spent both its pings, so a long review ended past FIXRESUMEAGE and the fix started cold;
# and a fix of that which stopped the worker made the review wait for a ping in flight, and recorded its warm line after
# the review's start, which hid a stopped review's usage (stopped(), lib/session.sh). The real keepwarm() runs with
# warmdue() always due and warmping() stubbed: ping 2 holds until the case lets it go, and the review's warmon() comes
# while it is in flight. It must keep the worker (the same pid), record no warm line, and the worker must ping twice
# more after ping 2: four in all.
t_keepwarmreview() {
  setup '[]'
  local d=$T/$CASE
  mkfifo "$d/in2" "$d/go" || fail "the case's FIFOs could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # kd: the case's folder (not d, a local of keepwarm(), which the stubs it calls would read)
  fx_in 'w=$CONVEYOR_CARDS/c7; kd='"$d"'; end() { kill "$p" "${kwp%% *}" 2>/dev/null; exit "$1"; }; mkdir -p "$CONVEYOR_CARDS" || exit 3
    record() { echo "$3" >> "$kd/rec"; }; warmdue() { echo 0; }
    warmping() { local k; echo p >> "$kd/pings"; k=$(wc -l < "$kd/pings"); [ "$k" != 2 ] || { echo > "$kd/in2"; read -r -t 5 _ <> "$kd/go"; }; echo "{\"ok\":true}" >> "$1.warm"; }
    warmon c7 7 "$w"; p=${kwp%% *}; read -r _ < "$kd/in2" # ping 2 is in flight
    warmon c7 7 "$w"; [ "${kwp%% *}" = "$p" ] || end 5; [ ! -e "$kd/rec" ] || end 6
    exec 4<> "$kd/go"; echo >&4; exec 4>&-; wait "$p"; wc -l < "$kd/pings"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 4 ] \
    || fail "warmon() for a review did not give the running keep-warm worker two new pings with no stop (exit $RC; 5: it started another worker, 6: it recorded a warm line at the review's start; the last line is the pings sent): $(cat "$T/$CASE/run.out")"
}

# Self-heals list (E1 of its review). Bug it catches: claudelast() recorded the route of the session's first try (or,
# before, the route when it ended), so a route the owner changed during a try, or in the pause before a retry, went on
# record, and the next warm fix or keep-warm ping resumed the session across routes. The build starts on the
# subscription route; its first try (the claude stub) removes the proxy and ends with an answer, no reply and no
# change, so session1() resumes it once; the retry sets the proxy again. The record must hold "", the route the last
# try started on; and warmping() must then send no ping on the route of now.
t_keepwarmroute() {
  setup '[]'
  # The stub simulates an owner changing host settings outside the builder sandbox.
  G=$STUB sandboxstubs
  local d=$T/$CASE
  jq -n '{claudeProxy: {kind: "api", baseUrl: "https://proxy.example.com", roles: {builder: "subscription"}}}' > "$d/proxy.json" \
    && echo 'del(.claudeProxy)' > "$d/host1.jq" && echo '. + $p[0]' > "$d/host2.jq" \
    && jq -cn '{type: "system", subtype: "init", session_id: "s-route"}' > "$d/init" \
    && jq -cn '{type: "assistant", session_id: "s-route", message: {model: "m", content: []}}' > "$d/answer" || fail "the case's files could not be written"
  # The build each try runs: its try number n, the host file changed by host<n>.jq, then its stream (the first try's
  # with an answer of the model, so it can be resumed).
  # shellcheck disable=SC2016 # expanded by the claude stub
  printf '%s\n' 'n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/n"' \
    'jq --slurpfile p "$d/proxy.json" -f "$d/host$n.jq" "$h" > "$h.new" && mv "$h.new" "$h"; cat "$d/init"; [ "$n" != 1 ] || cat "$d/answer"' > "$d/build.sh"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7; d='"$d"'; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    mkdir -p "${HOST%/*}" && cp "$d/proxy.json" "$HOST" && [ "$(proxyroute)" = subscription ] || exit 4
    { printf "d=%q h=%q\n" "$d" "$HOST"; cat "$d/build.sh"; } > "$STUB/build"; rm -f "$STUB/sessions"
    session1 "$w" "the brief" build builder > /dev/null || exit 5
    [ "$(wc -l < "$STUB/sessions")" = 2 ] && [ "$(proxyroute)" = subscription ] || exit 6
    jq -c "[.id, .route]" "$w.claudelast"; ! warmping "$w" || exit 7
    [ "$(wc -l < "$STUB/sessions")" = 2 ] || exit 8; jq -r .reason "$w.warm"'
  [ "$RC" = 0 ] && [ "$(tail -n 2 "$T/$CASE/run.out" | sed -n 1p)" = '["s-route",""]' ] \
    && [ "$(tail -n 1 "$T/$CASE/run.out")" = "the route has changed since the session ran: a ping on the new one would not keep its cache" ] \
    || fail "the record of a build whose route changed before its retry does not hold its last try's route, or a ping ran on the new route (exit $RC; 6: the stub did not run two tries, 7 or 8: the ping ran): $(cat "$T/$CASE/run.out")"
}
