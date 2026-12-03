#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 2024): GitHub's limit for the account used up (lib/ghlimit.sh). A card's brief takes its issue from
# the open issues the pick read; a brief read GitHub's limit refused gives the card back, not blocked, and keeps the
# reset time in $ST/ghlimit, which the pick waits for and health names as its reason.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a card picked while GitHub's GraphQL limit was used up blocked at its brief (gh issue view refused),
# and the owner had to retry it. The gh stub refuses every GraphQL call ($STUB/ratelimit) after the pick: the card is
# given back (its lines in the retried file, no blocked line anywhere), $ST/ghlimit holds the reply's reset time, health
# says why, and the next pick takes no card before that time; once it has passed, the pick takes the issue again.
t_ghlimitback() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2)]"
  local at=$((EPOCHSECONDS + 1800)) u c l
  u=$(jq -nr --argjson t "$at" '$t | todate')
  fx_in 'i=$(cat "$STUB/issues.json"); read -r c _ < <(locked pick "" "" "$i") && echo "$c" > "$STUB/card" && echo '"$at"' > "$STUB/ratelimit" && card "$c" 5'
  c=$(cat "$STUB/card" 2>/dev/null)
  [ "$RC" = 0 ] && [ -n "$c" ] || fail "card of #5 picked while GitHub's limit is used up did not end cleanly (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(st "select(.card == \"$c\") | .step")" ] && [ "$(jq -rs --arg c "$c" 'map(select(.card == $c) | .step) | .[0]' "$ST/retried.jsonl")" = picked ] \
    || fail "card $c of #5 was not given back with its lines moved out: cards $(st "select(.card == \"$c\") | .step" | tr '\n' ' '); retried $(cat "$ST/retried.jsonl" 2>&1); run $(cat "$T/$CASE/run.out")"
  grep -qs '"step":"blocked"' "$ST"/*.jsonl && fail "card $c of #5 refused by GitHub's limit was blocked: $(grep -h '"step":"blocked"' "$ST"/*.jsonl)"
  [ ! -d "$T/$CASE/cards/$c" ] || fail "card $c given back kept its worktree"
  l=$(cat "$ST/ghlimit" 2>/dev/null); [ "$l" = "{\"until\":\"$u\"}" ] || fail "\$ST/ghlimit after a reply whose X-RateLimit-Reset is $at: '$l', not until $u"
  rm -f "$STUB/ratelimit"
  [ "$(loop health | jq -r .reason)" = "GitHub's limit for this account is used up; picking again at $u" ] || fail "health's reason with $ST/ghlimit until $u: $(loop health | jq -c '{state, reason}')"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = wait ] && [ "$(st 'select(.step == "picked") | .card' | wc -l)" = 0 ] \
    || fail "the pick with \$ST/ghlimit until $u (exit $RC) did not wait: $(cat "$T/$CASE/run.out"); picked $(st 'select(.step == "picked") | .card')"
  echo '{"until":"2020-01-01T00:00:00Z"}' > "$ST/ghlimit"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$(cut -d ' ' -f 2 < "$T/$CASE/run.out")" = 5 ] || fail "the pick with \$ST/ghlimit until 2020-01-01T00:00:00Z did not take #5: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: the brief asked GitHub again for the issue the pick had read; a gh error was taken for the limit, or
# the limit's error missed; the reset time read from neither GitHub's GraphQL rateLimit.resetAt nor X-RateLimit-Reset,
# or an odd one (none, years away) held the pick for longer than GitHub's hour; an odd $ST/ghlimit held the pick.
t_ghlimitparts() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2)]"
  local at=$((EPOCHSECONDS + 600)) u
  u=$(jq -nr --argjson t "$at" '$t | todate')
  # The open issues as the pick read them (ISSUES): #5 with a body, #6 without one, and the stub refusing every read.
  echo '[{"number":5,"title":"listed","body":"listed body","labels":[{"name":"P2"}],"milestone":null,"createdAt":"x","authorAssociation":"OWNER"},{"number":6,"title":"no body"}]' > "$ST/issues.json"
  echo "$at" > "$STUB/ratelimit"
  # A gh whose rateLimit query answers resetAt (a minute before the header's time) beside an X-RateLimit-Reset of 1970: resetAt is read first.
  mkdir -p "$STUB/resetat"
  # stub: the shared gh stub refuses the rateLimit query under the limit; this one answers it, as GitHub does while points are left
  printf '#!/usr/bin/env bash\nprintf '\''HTTP/2.0 200 OK\\r\\nX-Ratelimit-Reset: 1\\r\\n\\r\\n{"data":{"rateLimit":{"resetAt":"%s"}}}\\n'\''\n' "$(jq -nr --argjson t "$((at - 60))" '$t | todate')" > "$STUB/resetat/gh"
  chmod +x "$STUB/resetat/gh"
  fx_in 'set +e
    v=$(cardissueof c1 5 "" ""); echo "listed: $? $v"
    cardissueof c1 6 "" "" > /dev/null 2>&1; echo "unlisted: $?"
    rm -f "$ISSUES"; cardissueof c1 5 "" "" > /dev/null 2>&1; echo "no list: $?"
    for e in "GraphQL: API rate limit already exceeded for user ID 1." "You have exceeded a secondary rate limit." "HTTP 502: Bad Gateway" ""; do ghlimited "$e" && echo "limit: [$e]" || echo "other: [$e]"; done
    echo "header: $(ghreset)"
    echo "resetAt: $(PATH=$STUB/resetat:$PATH ghreset)"
    echo "$((EPOCHSECONDS + 999999))" > "$STUB/ratelimit"; f=$(ghreset); echo "far: $(( $(jq -nr --arg f "$f" "\$f | fromdate") - EPOCHSECONDS ))"
    rm -f "$STUB/ratelimit"; echo "none: $(( $(jq -nr --arg f "$(ghreset)" "\$f | fromdate") - EPOCHSECONDS ))"
    for g in "" "{}" "{\"until\":\"soon\"}" "{\"until\":\"2099-01-01T00:00:00Z\",\"x\":1}" "{\"until\":\"2099-01-01T00:00:00Z\"}{\"until\":\"2099-01-01T00:00:00Z\"}" "{\"until\":\"2020-01-01T00:00:00Z\"}"; do
      printf "%s" "$g" > "$GHLIMIT"; ghwait 2> "$STUB/w.err" && echo "waits: $g" || echo "free: $g $(grep -c "is not {" "$STUB/w.err")"; done
    rm -f "$GHLIMIT"; ghwait 2> "$STUB/w.err" && echo "waits: missing" || echo "free: missing $(wc -c < "$STUB/w.err")"'
  local want
  want="listed: 0 $(jq -c '{number:5,title:"listed",body:"listed body",labels:[{name:"P2"}],milestone:null}' <<<null)
unlisted: 3
no list: 3
limit: [GraphQL: API rate limit already exceeded for user ID 1.]
limit: [You have exceeded a secondary rate limit.]
other: [HTTP 502: Bad Gateway]
other: []
header: $u
resetAt: $(jq -nr --argjson t "$((at - 60))" '$t | todate')"
  [ "$(head -n 9 "$T/$CASE/run.out")" = "$want" ] || fail "cardissueof, ghlimited and ghreset with #5 listed and the stub refusing GraphQL (reset $at):
$(cat "$T/$CASE/run.out")
not
$want"
  local far none
  far=$(sed -n 's/^far: //p' "$T/$CASE/run.out"); none=$(sed -n 's/^none: //p' "$T/$CASE/run.out")
  [ "${far:-0}" -ge 3590 ] && [ "$far" -le 3600 ] && [ "${none:-0}" -ge 3590 ] && [ "$none" -le 3600 ] \
    || fail "ghreset with a reset 999999 s away ($far s) or none readable ($none s) is not an hour from now: $(cat "$T/$CASE/run.out")"
  [ "$(sed -n '/^waits: \|^free: /p' "$T/$CASE/run.out")" = 'free:  1
free: {} 1
free: {"until":"soon"} 1
free: {"until":"2099-01-01T00:00:00Z","x":1} 1
free: {"until":"2099-01-01T00:00:00Z"}{"until":"2099-01-01T00:00:00Z"} 1
free: {"until":"2020-01-01T00:00:00Z"} 0
free: missing 0' ] || fail "ghwait on odd \$ST/ghlimit files (each refused and named, a time passed and no file free with no word): $(cat "$T/$CASE/run.out")"
}

# The loop's turn while $ST/ghlimit holds a reset time to come and GitHub still refuses `gh issue list` (the stub's
# $STUB/ratelimit), called whole (turnask(), lib/run.sh) with no card running, as a `run` at its first turn. Bug it
# catches: the turn asked GitHub anyway, the refused read set asking=failed, and turnpick() exited the `run` (no card
# running, no serve) before the reset, where it should wait and pick again; a `serve` asked GitHub at every turn of the
# wait. A time passed, a file ghwait() refuses ({}) or none holds nothing back: the turn asks, and once GitHub answers,
# it picks.
t_ghlimitturn() {
  setup "[$(issue 5 2026-11-01T00:00:00Z P2)]"
  echo "$((EPOCHSECONDS + 1800))" > "$STUB/ratelimit"
  fx_in 'set +e
    declare -A shuts=() mine=() took=()
    tturn() { # <ghlimit file content, or none>
      rm -f "$GHLIMIT"; [ "$1" = none ] || printf "%s\n" "$1" > "$GHLIMIT"
      cap=1 building=0 now=running inuse=0 running=0 sampled=$SECONDS old="" due="" nopack="" nocli="" mhold="" bhold="" guard="" waits="" issues="" serve="" pusher="" prober="" nudged="" ctl=$(ctl)
      turnask > /dev/null 2>&1
      echo "asking=$asking waits=$waits $(runends && echo ends || echo stays)"
    }
    tturn "{\"until\": \"$(jq -nr --argjson t "$((EPOCHSECONDS + 1800))" "\$t | todate")\"}"
    tturn "{\"until\": \"2020-01-01T00:00:00Z\"}"
    tturn "{}"
    tturn none
    rm -f "$STUB/ratelimit"; tturn none
    # That turn picks too: a read that succeeds after the reset but no pick of #5 would leave the loop idle.
    cardrun() { echo "started: issue $2"; }; left=5 pct="" started=0; turnpick; wait'
  [ "$(cat "$T/$CASE/run.out")" = 'asking= waits=1 stays
asking=failed waits= ends
asking=failed waits= ends
asking=failed waits= ends
asking=1 waits= ends
started: issue 5' ] || fail "turnask with \$ST/ghlimit until a time to come, one passed, {} and none (the stub refusing gh issue list, then not), then turnpick: not a wait that keeps the run, then asks again and starts #5:
$(cat "$T/$CASE/run.out")"
}
