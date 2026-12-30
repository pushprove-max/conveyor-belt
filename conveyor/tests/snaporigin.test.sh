#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept snapshot (commands/snapshot.sh) and the remote's refs, which the build reads (atorigin()), and
# the times line a build writes as it ends (snaptimesadd).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh" # snapsamenow()

# Bug it catches: remote Boards lost the machine policy, last failed check, latest check target, defaultVersion, or CLI launcher state in transit.
t_snapmachineupdate() {
  setup '[]'
  local config=$T/$CASE/xdg cache=$T/$CASE/cache data=$T/$CASE/data home=$T/$CASE/home sha
  sha=$(printf 'a%.0s' {1..40})
  mkdir -p "$config/conveyor" "$cache/conveyor" "$data/conveyor" "$home"
  jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}], updates: {mode:"notify", channel:"main"}}' \
    > "$config/conveyor/host.json" || fail "no host"
  echo '{"channel":"main","checkedAt":"2026-12-28T09:20:00Z","error":"check failed"}' > "$cache/conveyor/update-check.json"
  HOME=$home XDG_CONFIG_HOME=$config XDG_CACHE_HOME=$cache XDG_DATA_HOME=$data snapfresh | jq -e '.health.machineUpdate |
    .policy.mode == "notify" and .policy.channel == "main" and .channel == "main" and
    .checkedAt == "2026-12-28T09:20:00Z" and .latest == null and .defaultVersion == null and .error == "check failed" and
    .launcher.state == "absent" and .launcher.path == "~/.local/bin/conveyor" and .launcher.target == null' >/dev/null \
    || fail "snapshot lost the machine update or absent launcher"
  mkdir -p "$home/.local/bin" && : > "$home/.local/bin/conveyor" \
    && printf 'versions/%s/\n' "$sha" > "$data/conveyor/default-version" || fail "could not create launcher or default-version"
  jq -cn --arg c "$sha" '{channel:"main",checkedAt:"2026-12-28T09:30:00Z",latest:{version:"aaaaaaa",commit:$c,publishedAt:null,url:null,notes:null},error:null}' \
    > "$cache/conveyor/update-check.json" || fail "could not write update check with latest"
  HOME=$home XDG_CONFIG_HOME=$config XDG_CACHE_HOME=$cache XDG_DATA_HOME=$data snapfresh | jq -e --arg c "$sha" '.health.machineUpdate |
    .latest.commit == $c and .latest.version == "aaaaaaa" and .defaultVersion == $c and
    .launcher.state == "user-managed" and .launcher.path == "~/.local/bin/conveyor" and .launcher.target == null' >/dev/null \
    || fail "snapshot missed latest, defaultVersion, or the user-managed launcher"
}

# Bug it catches: an idle snapshot kept the old check after self-update published a new one.
t_snapcheckrefresh() {
  setup '[]'
  export XDG_CACHE_HOME=$T/$CASE/cache
  . "$SRC/lib/selfupdate.sh" || fail "no self-update cache writer"
  loop snapshot --fresh >/dev/null || fail "no kept snapshot"
  echo 1 > "$ST/snapshot.json.rest" || fail "could not expire the build rest"
  _su_cache_write "$(_su_cache_path)" '{"channel":"main","checkedAt":"2026-12-28T09:20:00Z","error":"check failed"}' \
    || fail "could not publish the first check"
  loop snapshot >/dev/null && jq -e '.health.machineUpdate |
    .checkedAt == "2026-12-28T09:20:00Z" and .error == "check failed"' "$ST/snapshot.json" >/dev/null \
    || fail "the kept snapshot missed the first update check"
}

# Bug it catches (#4584 E3): snapinputs() watched update-check.json but omitted DEFAULT_VERSION, so an idle snapshot
# served a stale health.machineUpdate.defaultVersion after default-version changed.
t_snapdefaultverrefresh() {
  setup '[]'
  export XDG_DATA_HOME=$T/$CASE/data
  local dv=$XDG_DATA_HOME/conveyor/default-version sha1 sha2 tmp t
  sha1=$(printf 'a%.0s' {1..40})
  sha2=$(printf 'b%.0s' {1..40})
  mkdir -p "${dv%/*}" && printf 'versions/%s/\n' "$sha1" > "$dv" || fail "could not write initial default-version"
  loop snapshot --fresh >/dev/null || fail "no kept snapshot"
  jq -e --arg c "$sha1" '.health.machineUpdate.defaultVersion == $c' "$ST/snapshot.json" >/dev/null \
    || fail "initial snapshot missed defaultVersion"
  echo 1 > "$ST/snapshot.json.rest" || fail "could not expire the build rest"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) + 5))
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "could not set snapshot mtime"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) + 10))
  tmp=$(mktemp "$dv.XXXXXX") && printf 'versions/%s/\n' "$sha2" > "$tmp" && touch -t "$t" "$tmp" && mv -f -- "$tmp" "$dv" \
    || fail "could not replace default-version"
  loop snapshot >/dev/null && jq -e --arg c "$sha2" '.health.machineUpdate.defaultVersion == $c' "$ST/snapshot.json" >/dev/null \
    || fail "the kept snapshot kept a stale defaultVersion after default-version changed"
}

# Bug it catches: the shell serves the compact writer's record for full and single-panel requests too.
t_snapparts() {
  setup "$(issue 8 2026-11-01 P2 | jq -cs .)"
  local s
  mkdir -p "$ST/testactions"
  echo '{"id":"aaaaaaaaaaaa","action":"run","state":"done"}' > "$ST/testactions/aaaaaaaaaaaa.json"
  echo 'action log' > "$ST/testactions/aaaaaaaaaaaa.txt"
  echo '{"id":"h1","area":"docs","finding":"example"}' > "$ST/selfheals.jsonl"
  s=$(loop snapshot --live) && jq -e '.partRevs.tests and .partRevs.heals and .selfheals.areas[0].count == 1
    and (.selfheals | has("entries") | not) and (has("tests") | not)' <<<"$s" >/dev/null || fail "live snapshot lost counts or included panels"
  # A part read the last full export and showed a new Optimize issue as closed.
  loop snapshot --part tests | jq -e '.open.issues[0].issue == 8 and (.testActions.actions[0] | .hasText and (has("text") | not)) and (has("selfheals") | not)' >/dev/null || fail "Tests part missed the live issue or leaked logs or heals"
  loop snapshot --output aaaaaaaaaaaa | jq -e '.text == "action log\n"' >/dev/null || fail "no action output"
  loop snapshot --part heals | jq -e '.selfheals.entries[0].id == "h1" and (has("tests") | not)' >/dev/null || fail "missing Self-heals part"
  loop snapshot | jq -e '.selfheals.entries[0].id == "h1" and .testActions.actions[0].text == "action log\n" and .tests.spine' >/dev/null || fail "incomplete full snapshot"
}

# Bug it catches (self-heals list): a `git push` by hand from main's checkout moves only origin's ref here
# (refs/remotes/origin/main), which no input of the kept snapshot watched, so snapsame() kept it, redated, and
# queue.red still listed a push fix whose commit origin then held (redqueued(), atorigin()) until SNAPIDLE passed.
t_snaporiginpush() {
  setup '[]'
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  [ "$(snapsamenow)" = same ] || fail "snapsame() did not keep the snapshot it had just built"
  git -C "$R" commit -q --allow-empty -m 'pushed by hand' && git -C "$R" push -q origin HEAD:main 2>/dev/null || fail "the push by hand failed"
  [ "$(snapsamenow)" = due ] || fail "snapsame() kept the snapshot after a push by hand moved refs/remotes/origin/main"
}

# Bug it catches (self-heals list): a build that ends adds its own times line through snaptimesadd's call of times_add
# (pylib/snapshot/facts.py, by PYMOD), after the line the live feed left pending, and cuts the file to its last
# SNAPTIMESKEEP lines. A call that wrote nothing would leave `snapshot --times` and health's p95 on old builds.
t_snaptimesbuild() {
  local k i x p='{"at":"2026-01-01T00:00:00Z","pid":7,"fresh":false,"ok":false,"why":"timed out after 9.000 s","s":{"total":9.000}}'
  k=$(sed -n 's/.* SNAPTIMESKEEP=\([0-9]*\) .*/\1/p' "$SRC/commands/snapshot.sh")
  setup '[]'
  for ((i = 1; i <= k; i++)); do echo "{\"old\":$i}"; done > "$ST/snapshot.json.times" && echo "$p" > "$ST/snapshot.json.times.7.pending" \
    || fail "the times file or the pending line could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  x=$(jq -sc --argjson k "$k" --argjson p "$p" \
    '[length == $k, .[0] == {old: 3}, .[-2] == $p, (.[-1] | .ok == true and (.s.total | type) == "number")]' "$ST/snapshot.json.times")
  [ "$x" = '[true,true,true,true]' ] && [ ! -e "$ST/snapshot.json.times.7.pending" ] \
    || fail "after a build of a full times file ($k lines) and one pending line: [kept $k, oldest two cut, pending line next, the build's own ok line last] = $x; $(tail -2 "$ST/snapshot.json.times")"
}

# Bug it catches (self-heals h609e8dfa0387): a test map build waiting for a slot writes only .conveyor/test-map.build.json,
# which snapinputs() did not watch, so a young kept snapshot stayed not due and the Board showed the old build state.
t_snapmapbuild() {
  local due f t
  setup '[]'
  f="$R/.conveyor/test-map.build.json"
  echo '{"state":"made","kind":"build"}' > "$f" || fail "test-map.build.json could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) + 5))
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "snapshot mtime could not be set"
  due=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapinputs; then echo due >&3; else echo same >&3; fi' EXIT
    . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1 )
  [ "$due" = same ] || fail "a clean young snapshot was already due before updating test-map.build.json: $due"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) + 10))
  echo '{"state":"waiting","kind":"build"}' > "$f" && touch -t "$t" "$f" || fail "test-map.build.json could not be updated"
  due=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapinputs; then echo due >&3; else echo same >&3; fi' EXIT
    . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1 )
  [ "$due" = due ] || fail "updating .conveyor/test-map.build.json did not make the young kept snapshot due: $due"
}
