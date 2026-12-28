#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine/commands, one a fault, each through the kept snapshot's real
# reader (`conveyor.sh snapshot`, snapprint() in commands/snapshot.sh) or the refresh input check below: a
# card back in the step it was in, a released hold of a follow-up, the time of a records read, a push fix card that
# blocked before a build named it, the benchmark cache written by a build, a removed map file and a benchmark's progress;
# then the name of a card blocked on its filing, a held Test step, the step a card has begun (done.step) or filed its
# slices in, a kept null control and the local day, with either daily limit (snapsame());
# then two of `auto decide` (commands/auto.sh): the block reason of a review-retry question put before its reason was
# kept, and a long kept reason.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # keptsnap(), keptline(), keptread(), utcat()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh" # snapsamenow()

# Bug it catches: a card kept at build that asked and was answered since (a decision line, then its build start line)
# is at build again, so STEPSNOW, which changed stepAt only with the step, kept the first build's time as the Board's
# "At this step since".
t_hc2stepagain() {
  local c=c20261117T100000-r-7 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptsnap "{\"belt\": [{\"card\": \"$c\", \"issue\": 7, \"step\": \"build\", \"stepAt\": \"2026-11-17T10:00:00Z\"}]}"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 brief 2026-11-17T10:00:00Z
  keptline "$c" 7 decision "$now"
  keptline "$c" 7 start "$now" '{"of": "build"}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | [.step, .stepAt]]')
  [ "$s" = "[[\"build\",\"$now\"]]" ] || fail "$c, back at build at $now after its decision: its kept row's step and stepAt are $s"
}

# Bug it catches: the release of follow-up #51, held by you alone, gave its held row the reason parent but left its
# countIn (the Board's count filters) at you and open.split.you at 1: the Board still listed #51 as held by you.
t_hc2released() {
  local s
  setup '[]'
  keptsnap '{"queue": {"holding": []}, "open": {"held": [{"issue": 51, "followup": true, "reasons": [{"kind": "you"}], "released": null}],
    "issues": [{"issue": 51, "countIn": "you"}, {"issue": 52, "countIn": "queued"}],
    "split": {"queued": 1, "you": 1, "labelOrRule": 0, "landed": 0, "landedOpen": 0, "belt": 0}}}'
  jq -cn '{held: [], released: {"51": {at: "2026-12-01T00:00:00Z"}}}' > "$ST/control.json" || fail "the control record could not be written"
  s=$(keptread | jq -c '.open | [[.issues[] | select(.issue == 51) | .countIn], .split.you, .split.labelOrRule, .split.queued]')
  [ "$s" = '[["labelOrRule"],0,1,1]' ] || fail "#51 released since: its countIn, then open.split's you, labelOrRule and queued: $s"
}

# Bug it catches (E1): a read of recordsNow was dated only by snapshotAt + snapshotAge, and snapshotAt is cut to the
# second, so the Stop hook (common._read_at) dated a read after the wake up to 999 ms early and refused "Idle". The
# print must give recordsReadAt, to the millisecond, between the clock before the call and the start of the read.
t_hc2readat() {
  local c=c20261117T100000-r-7 b s p
  setup '[]'
  keptsnap '{"belt": []}'
  keptline "$c" 7 blocked "$(utcat "$EPOCHSECONDS")"
  # Bug it also catches (review E4): a clock sample moved to just after recordsnow() (snapshot.sh) dates the read after
  # it began. loop.json (SAYS) is a FIFO here: recordsnow()'s jq is its first reader, so the open below returns only
  # once the records read has begun, and that read cannot end until the open has returned. The FIFO is then replaced
  # by a plain file for its later reader (saysloop(), lib/paths.sh), and given `{}`, which names no running loop.
  local says=$ST/loop.json t
  b=${EPOCHREALTIME/,/.}
  mkfifo "$says" || fail "the FIFO $says could not be made"
  keptread > "$T/$CASE/read.out" & p=$!
  t=$(timeout "$(loadlimit 60)" bash -c 'exec 3> "$1"; echo "${EPOCHREALTIME/,/.}"; rm -f "$1"; printf "{}" > "$1"; printf "{}" >&3' _ "$says")
  # With no open in time, a writer's open and close (read-write: it does not wait) lets a later reader end.
  [ -n "$t" ] || { : 3<> "$says"; wait "$p"; fail "no records read opened $says in time:$(cat "$T/$CASE/read.out")"; }
  wait "$p" || fail "loop snapshot failed: $(cat "$T/$CASE/read.out")"
  s=$(jq -c '[(.recordsNow | type), .recordsReadAt]' "$T/$CASE/read.out")
  jq -en --argjson s "$s" --argjson b "$b" --argjson t "$t" '$s[0] == "object" and ($s[1] | type) == "number"
    and ($s[1] * 1000 | floor) >= ($b * 1000 | floor) and $s[1] <= $t' > /dev/null \
    || fail "a read of records changed since the kept snapshot, begun before $t: recordsNow's type and recordsReadAt are $s, not between $b and $t"
}

# Bug it catches: the push block's fix card, queued in the kept snapshot (fix.card null), was picked and blocked
# before the next build: as a card that ended since is not one started, PUSHFIXNOW never named it, and the Foreman's
# wake read a queued fix with nothing asked of the owner.
t_hc2fixblocked() {
  local c=c20261117T100000-r-0 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptpushfailure
  keptsnap '{"belt": [], "health": {"loop": true, "pushError": {"kind": "check", "check": "x", "sha": "aaaa", "fix": {"card": null, "state": "queued", "needsYou": false}}}}'
  keptline "$c" 0 picked "$now" '{"mainRed": "aaaa"}'
  keptline "$c" 0 blocked "$now" '{"result": "", "reason": "the build failed"}'
  s=$(keptread | jq -c '.health.pushError.fix | [.card, .state, .needsYou]')
  [ "$s" = "[\"$c\",\"blocked\",true]" ] || fail "the push fix card picked and blocked since the kept build: card, state and needsYou are $s"
}

# hc2due: due or same, as snapinputs() (commands/snapshot-inputs.sh) says of the kept snapshot, in the engine as
# `conveyor.sh snapshot` loads it (its EXIT trap, after `snapshot --times` exits).
hc2due() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapinputs; then echo due >&3; else echo same >&3; fi' EXIT
  . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1; }
# hc2old: every file of the case dated 60 s back but the kept snapshot, which is dated now: no input is newer than it.
hc2old() {
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - 60))
  find "$T/$CASE" "$ST" ! -name 'snapshot.json*' -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json" || fail "the case's files could not be dated"
}
# Bug it catches: a build writes the benchmark's versions.json (putversions(), pylib/snapshot/bench.py) in the
# benchmark folder, whose own time snapinputs() counted so that a removed runs.jsonl is seen: each build that wrote
# it made the next one due. Removing runs.jsonl must still make it due.
t_hc2benchcache() {
  local sw s
  setup '[]'; sw=$ST/bench/swe
  mkdir -p "$sw" && echo '{}' > "$sw/runs.jsonl" || fail "the bench folder could not be made"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  hc2old
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s before any input changed"
  echo '{"key": "k", "versions": []}' > "$sw/versions.json.new" && mv -f "$sw/versions.json.new" "$sw/versions.json" || fail "versions.json could not be written"
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s after only the benchmark cache versions.json was written"
  rm "$sw/runs.jsonl" || fail "runs.jsonl could not be removed"
  s=$(hc2due); [ "$s" = due ] || fail "the kept snapshot is $s after runs.jsonl was removed"
}

# Self-heals entry h3164f5c29698. Bug it catches: the map file the project keeps itself (test.map), outside .conveyor,
# counted only while it was there and newer than the kept snapshot, so once it was removed the Board kept the old map
# until the kept snapshot was SNAPOLD old.
t_hc2mapgone() {
  local s
  setup '[]'
  tune '.test.map = "own-map.json"'
  echo '{}' > "$R/own-map.json" || fail "the map could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  hc2old
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s before any input changed"
  rm "$R/own-map.json" || fail "the map could not be removed"
  s=$(hc2due); [ "$s" = due ] || fail "the kept snapshot is $s after the map test.map names was removed"
}

# Self-heals entry hd019e7005491. Bug it catches: with the runs file kept (KEPTRUNS), snapinputs() left out every file
# of the benchmark folder but runs.jsonl, so board.json, which a running benchmark rewrites at each task (swe_live(),
# bench/swe.sh) and the build reads, made no build due, and the Benchmarks tab showed the task before.
t_hc2benchboard() {
  local sw s
  setup '[]'; sw=$ST/bench/swe
  mkdir -p "$sw" && echo '{}' > "$sw/runs.jsonl" && echo '{"live": null}' > "$sw/board.json" || fail "the bench folder could not be made"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  hc2old
  s=$(hc2due); [ "$s" = same ] || fail "the kept snapshot is $s before any input changed"
  echo '{"live": {"task": "b"}}' > "$sw/board.json.new" && mv -f "$sw/board.json.new" "$sw/board.json" || fail "board.json could not be written"
  s=$(hc2due); [ "$s" = due ] || fail "the kept snapshot is $s after a running benchmark rewrote board.json"
}

# Self-heals entry hc0de5919160e. Bug it catches: a Tests page card (no GitHub issue) blocked on its failed filing,
# off the belt and picked before the build, lost its name (null) in recordsNow.blocked once its push ended: the push
# made the old blocked line its closing line, which dropped the kept health row that held the name.
t_hc2filingname() {
  local c=c20261117T100000-r-0 why='the card landed, but its filing failed' s
  setup '[]'
  keptsnap "$(jq -cn --arg c "$c" --arg w "$why" '{health: {blocked: [{card: $c, issue: 0, name: "Tests page: a.test.sh", reason: $w, since: "2026-11-17T10:03:00Z"}]}, needsYou: {blocked: []}}')"
  keptline "$c" 0 picked 2026-11-17T10:00:00Z '{"testFile": "a.test.sh"}'; keptline "$c" 0 landed 2026-11-17T10:02:00Z
  keptline "$c" 0 blocked 2026-11-17T10:03:00Z "$(jq -cn --arg w "$why" '{result: "", reason: $w, filing: true}')"
  keptline "$c" 0 pushed "$(utcat "$EPOCHSECONDS")"
  s=$(keptread | jq -c '[.recordsNow.blocked[] | [.card, .name]]')
  [ "$s" = "[[\"$c\",\"Tests page: a.test.sh\"]]" ] || fail "recordsNow.blocked after the push of a no-issue card blocked on its filing: $s"
}

# Self-heals entry hc17b7041cb2e. Bug it catches: a card whose Test step is held for a machine fault (cardfailed()
# writes `test held`) still waits in its Test step, but STEPSNOW moved its kept row from tests to landing.
t_hc2testheld() {
  local c=c20261117T100000-r-7 s
  setup '[]'
  keptsnap "{\"belt\": [{\"card\": \"$c\", \"issue\": 7, \"step\": \"tests\", \"stepAt\": \"2026-11-17T10:00:00Z\"}]}"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 test "$(utcat "$EPOCHSECONDS")" '{"result": "held"}'
  s=$(keptread | jq -r --arg c "$c" '.belt[] | select(.card == $c) | .step')
  [ "$s" = tests ] || fail "$c, its Test step held for a machine fault since the build: its kept row's step is $s"
}

# Bug it catches: STEPSNOW updated step/stepAt when a kept belt card advanced from build to review, but left
# track.label ("building"), track.since, track.at (0), track.steps (Build "now"), and review (null) stale, so the
# Board's Belt tab kept showing the card as still Building. Also checks missing reviews does not drop the row and
# existing reviews computes length + 1 while preserving track history fields.
t_hc2stepreview() {
  local c=c20261117T100000-r-7 c2=c20261117T100001-r-8 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptsnap "$(jq -cn --arg c "$c" --arg c2 "$c2" '{belt: [
    {card: $c, issue: 7, step: "build", stepAt: "2026-11-17T10:00:00Z", review: null,
      track: {at: 0, label: "building", since: "2026-11-17T10:00:00Z", detail: [{name: "Brief", state: "done"}],
        records: 2, kept: "kept/a", grown: {before: 1, after: 2}, files: {run: 1, of: 2},
        steps: [{name: "Build", state: "now", sec: 4}, {name: "Review", state: "todo"}, {name: "Fix", state: "todo"},
          {name: "Test", state: "todo"}, {name: "Land", state: "todo"}, {name: "Push", state: "todo"}]}},
    {card: $c2, issue: 8, step: "build", stepAt: "2026-11-17T10:00:00Z", review: null, reviews: [{round: 1}],
      track: {at: 0, label: "building", since: "2026-11-17T10:00:00Z",
        steps: [{name: "Build", state: "now"}, {name: "Review", state: "todo"}, {name: "Fix", state: "todo"},
          {name: "Test", state: "todo"}, {name: "Land", state: "todo"}, {name: "Push", state: "todo"}]}}
  ]}')"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z; keptline "$c" 7 build "$now"
  keptline "$c2" 8 picked 2026-11-17T10:00:00Z; keptline "$c2" 8 build "$now"
  s=$(keptread)
  jq -e --arg c "$c" --arg t "$now" '
    [.belt[] | select(.card == $c)] | select(length == 1) | .[0]
    | .step == "review" and .stepAt == $t and .review == 1
    and .track.since == $t and .track.label == "" and .track.at == 1
    and .track.steps[0].state == "done" and .track.steps[0].sec == 4 and .track.steps[1].state == "now"
    and .track.detail == [{name: "Brief", state: "done"}] and .track.records == 2
    and .track.kept == "kept/a" and .track.grown == {before: 1, after: 2} and .track.files == {run: 1, of: 2}' <<<"$s" > /dev/null \
    || fail "$c advancing build -> review kept stale track fields: $(jq -c --arg c "$c" '[.belt[] | select(.card == $c)]' <<<"$s")"
  jq -e --arg c "$c2" '.belt[] | select(.card == $c) | .review == 2 and .track.at == 1 and .track.steps[1].state == "now"' <<<"$s" > /dev/null \
    || fail "$c2 advancing build -> review with one prior review did not set review 2: $(jq -c --arg c "$c2" '[.belt[] | select(.card == $c)]' <<<"$s")"
}

# Bug it catches: STEPSNOW left Test "now", track.at 3, track.label "tests", and stale track.since when a kept belt
# card failed tests and moved to fix; it must mark Test "failed", Fix "now", track.at 2, clear label, and update since.
t_hc2steptestfix() {
  local c=c20261117T100000-r-7 now s
  setup '[]'; now=$(utcat "$EPOCHSECONDS")
  keptsnap "$(jq -cn --arg c "$c" '{belt: [{card: $c, issue: 7, step: "tests", stepAt: "2026-11-17T10:00:00Z", review: 1,
    track: {at: 3, label: "tests", since: "2026-11-17T10:00:00Z",
      steps: [{name: "Build", state: "done"}, {name: "Review", state: "done"}, {name: "Fix", state: "todo"},
        {name: "Test", state: "now"}, {name: "Land", state: "todo"}, {name: "Push", state: "todo"}]}}]}')"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z; keptline "$c" 7 test "$now" '{"result": "fail"}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, stepAt, review, at: .track.at, label: .track.label, since: .track.since, fix: .track.steps[2].state, test: .track.steps[3].state}]')
  [ "$s" = "[{\"step\":\"fix\",\"stepAt\":\"$now\",\"review\":null,\"at\":2,\"label\":\"\",\"since\":\"$now\",\"fix\":\"now\",\"test\":\"failed\"}]" ] \
    || fail "$c failing tests -> fix did not sync track: $s"
}

# Bug it catches: STEPSNOW did not set track.label to "waiting for your decision" or pause Build ("todo") on decision,
# nor clear the label, restore Build "now", and advance track.since when resuming build from a kept decision snapshot.
t_hc2stepdecision() {
  local c=c20261117T100000-r-7 t2 t3 s
  setup '[]'; t2=$(utcat $((EPOCHSECONDS - 5))); t3=$(utcat "$EPOCHSECONDS")
  keptsnap "$(jq -cn --arg c "$c" '{belt: [{card: $c, issue: 7, step: "build", stepAt: "2026-11-17T10:00:00Z",
    track: {at: 0, label: "building", since: "2026-11-17T10:00:00Z",
      steps: [{name: "Build", state: "now"}, {name: "Review", state: "todo"}, {name: "Fix", state: "todo"},
        {name: "Test", state: "todo"}, {name: "Land", state: "todo"}, {name: "Push", state: "todo"}]}}]}')"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z; keptline "$c" 7 decision "$t2"
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, stepAt, at: .track.at, label: .track.label, since: .track.since, build: .track.steps[0].state}]')
  [ "$s" = "[{\"step\":\"decision\",\"stepAt\":\"$t2\",\"at\":0,\"label\":\"waiting for your decision\",\"since\":\"$t2\",\"build\":\"todo\"}]" ] \
    || fail "$c entering decision did not sync track: $s"
  # Same kept build snapshot after decision -> build resume advances track.since without changing step.
  keptline "$c" 7 start "$t3" '{"of": "build"}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, stepAt, at: .track.at, label: .track.label, since: .track.since, build: .track.steps[0].state}]')
  [ "$s" = "[{\"step\":\"build\",\"stepAt\":\"$t3\",\"at\":0,\"label\":\"building\",\"since\":\"$t3\",\"build\":\"now\"}]" ] \
    || fail "$c resuming build over kept build snapshot did not advance track.since: $s"
  # Kept decision snapshot resuming to build clears the decision label and restores Build "now".
  keptsnap "$(jq -cn --arg c "$c" --arg t "$t2" '{belt: [{card: $c, issue: 7, step: "decision", stepAt: $t,
    track: {at: 0, label: "waiting for your decision", since: $t,
      steps: [{name: "Build", state: "todo"}, {name: "Review", state: "todo"}, {name: "Fix", state: "todo"},
        {name: "Test", state: "todo"}, {name: "Land", state: "todo"}, {name: "Push", state: "todo"}]}}]}')"
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, stepAt, at: .track.at, label: .track.label, since: .track.since, build: .track.steps[0].state}]')
  [ "$s" = "[{\"step\":\"build\",\"stepAt\":\"$t3\",\"at\":0,\"label\":\"\",\"since\":\"$t3\",\"build\":\"now\"}]" ] \
    || fail "$c resuming build from kept decision snapshot did not clear label and restore Build: $s"
}

# Self-heals entry h81da0b212625. Bug it catches: a card that began landing (done.step land) and then went to wait for
# room under the cap (caphold(): a start line with waitFor cap) since the build kept done.step land, so Stop now
# counted it as staying though halt() puts it back in the queue.
t_hc2capdone() {
  local c=c20261117T100000-r-7 s
  setup '[]'
  keptsnap "{\"belt\": [{\"card\": \"$c\", \"issue\": 7, \"step\": \"landing\", \"done\": {\"step\": \"land\"}}]}"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 start "$(utcat "$EPOCHSECONDS")" '{"of": "rebase", "waitFor": "cap"}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | .done.step]')
  [ "$s" = '[null]' ] || fail "$c, waiting for room under the cap since the build: its kept row's done.step is $s"
}

# Self-heals entry h0fabb44ed2d3. Bug it catches: a split card that recorded its filed slices since the build (its
# split line, before it closes) lost done.step file (begun() read its last line alone), so Stop now counted it as put
# back though halt() (lib/runjobs.sh) keeps a card with filed slices running.
t_hc2splitdone() {
  local c=c20261117T100000-r-7 s
  setup '[]'
  keptsnap "{\"belt\": [{\"card\": \"$c\", \"issue\": 7, \"step\": \"build\", \"done\": {\"step\": \"file\"}}]}"
  keptline "$c" 7 picked 2026-11-17T10:00:00Z
  keptline "$c" 7 start 2026-11-17T10:01:00Z '{"of": "file"}'
  keptline "$c" 7 split "$(utcat "$EPOCHSECONDS")" '{"split": {"verdict": "split", "filed": [12, 13]}}'
  s=$(keptread | jq -c --arg c "$c" '[.belt[] | select(.card == $c) | .done.step]')
  [ "$s" = '["file"]' ] || fail "$c, its slices filed since the build and not yet closed: its kept row's done.step is $s"
}

# Self-heals entry h2c86b44b8111. Bug it catches: a build that could not read the control record kept control null,
# and after the record was mended a `control now` showed in no `now:` line of `foreman status` until the next build.
t_hc2ctlnull() {
  local c=c20261117T100000-r-0 s
  setup '[]'
  keptsnap '{"control": null}'
  jq -cn --arg c "$c" '{now: [$c, 7]}' > "$ST/control.json" || fail "the control record could not be written"
  s=$(keptread | jq -c '.control | [.now, .mode]')
  [ "$s" = "[[\"$c\",7],\"run\"]" ] || fail "the kept snapshot of control null after control now $c 7: control's now and mode are $s"
}

# Self-heals entry ha5860fd35a5e. Two POSIX timezones on different local calendar dates, each at least one full hour
# away from its next midnight so crossing the UTC top of hour during the case never puts them on the same date:
# for UTC 00..10, a is UTC+0 (00:xx..10:xx today, >=13 h to midnight) and b is UTC-12 (12:xx..22:xx yesterday, >=1 h);
# for UTC 11..23, a is local 12:xx today (>=11 h to midnight) and b is UTC+14 (01:xx..13:xx tomorrow, >=10 h).
hc2zones() {
  local u=$((10#$(date -u +%H)))
  if [ "$u" -lt 11 ]; then a="<AAA>0" b="<BBB>12"
  else a="<AAA>$((u - 12))" b="<BBB>-14"; fi
}

# Self-heals entry h0220c1c95788. Bug it catches: the day files' sum (snapdaysum()) was of their bytes alone, so after
# local midnight, with the same day files, snapsame() kept an idle snapshot whose health still counted yesterday's
# spend against the all-projects daily limit.
t_hc2daysum() {
  local o=$T/$CASE/other sd=$T/$CASE/otherstate a b
  hc2zones
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$o/conveyor/state" "$sd" && echo '{"usd":0.9}' > "$sd/cards.jsonl.day" \
    && jq -n --arg m "$R" --arg o "$o" --arg sd "$sd" \
      '{main: $o, stateDir: $sd, dayUsd: 1, records: [{repo: "belt", main: $m}, {repo: "other", main: $o}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be made"
  TZ=$a loop snapshot --fresh > /dev/null || fail "no snapshot"
  [ "$(TZ=$a snapsamenow)" = same ] || fail "snapsame() did not keep the snapshot it had just built, in the same local day (TZ $a)"
  [ "$(TZ=$b snapsamenow)" = due ] || fail "snapsame() kept the snapshot of another local day (TZ $b), with the same day files"
}

# Self-heals entry h92cf191d0e24. Bug it catches: with no all-projects limit in the host file, snapdaysum() printed
# no local date, so after midnight snapsame() kept an idle snapshot whose health still paused the loop on yesterday's
# spend against the project's own daily limit (control rules dayusd). Zones as in t_hc2daysum.
t_hc2dayproj() {
  local a b
  hc2zones
  setup '[]'
  loop control rules dayusd=1 > /dev/null || fail "dayusd=1 was refused"
  TZ=$a loop snapshot --fresh > /dev/null || fail "no snapshot"
  [ "$(TZ=$a snapsamenow)" = same ] || fail "snapsame() did not keep the snapshot it had just built, in the same local day (TZ $a)"
  [ "$(TZ=$b snapsamenow)" = due ] || fail "snapsame() kept the snapshot of another local day (TZ $b) under the project's daily limit alone"
}

# The engine with the case's own decision ledger and ruling log (decision.sh's and auto.sh's test seams); hc2dec:
# decision.sh on that ledger. hc2block <id> <question>: an open blocked-card decision with the engine's three options.
hc2loop() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl loop "$@"; }
hc2dec() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }
hc2block() {
  hc2dec add "$1" "$2" 'Retry keeping the work' "conveyor engine: card blocked" \
    --options '["Retry keeping the work","Fresh retry","Leave it held"]' --reask "a new card is blocked" > /dev/null 2>&1 || fail "decision $1 could not be added"
}
# hc2auto: auto on (full) for the case; hc2open <id>: 0 while the decision is open.
hc2auto() { setup '[]'; : > "$T/$CASE/rulings.jsonl"; hc2loop auto on > /dev/null 2>&1 || fail "auto on failed"; }
hc2open() { hc2dec list | jq -e --arg id "$1" 'any(.[]; .id == $id and .answeredAt == null)' > /dev/null; }

# Bug it catches: a question asked as RRAGAIN says by an engine before askthis() (lib/needsask.sh), answered and retried
# before the upgrade, has no kept reason, and needsask() no longer sees its card blocked to keep one; bkey (auto.sh)
# keyed each place "this block:" could end, so a plain block whose reason is the false one (the earlier reason quotes
# the separator) was held as already retried. auto decide reads c1's reason from the retried file the retry moved it to.
t_hc2rragainold() {
  hc2auto
  local c1=c20261101T000100-main-5 s='; the block review-retry gave back: ' r y='the fix for [P2] y.sh:5 dropped spend'
  r='the fix for [P2] x.sh:4 missed a check did not hold after 2 rounds'
  jq -cn --arg c "$c1" --arg w "$r" '{card: $c, issue: 5, step: "blocked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "blocked",
    sha: "", reason: $w, repo: "main", kept: "kept/c0", retriedAt: "2026-11-01T00:03:00Z", retriedBy: "owner"}' > "$ST/retried.jsonl" \
    || fail "the retried file could not be made"
  hc2block "blocked-$c1" "Card $c1 (#5) is blocked by its review again, after review-retry gave its issue back once, its work kept in $ST/kept/c0/$c1.patch: this block: $r$s$y${s}no result did not hold after 2 rounds. What should the engine do with it?"
  hc2dec answer "blocked-$c1" 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hc2block blocked-c2 "Card c2 (#5) is blocked with its work kept: $r$s$y. What should the engine do with it?"
  hc2loop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  ! hc2open blocked-c2 || fail "auto held a plain block as retried after an upgrade, its reason not the one the owner retried: $(cat "$T/$CASE/out")"
}

# Bug it catches: the kept "this block" reasons went to jq as one argument, so on Linux a kept reason over 128 KiB made
# auto decide fail ("Argument list too long") before it read any open question.
t_hc2thisbig() {
  hc2auto
  hc2block blocked-c1 "Card c1 (#5) is blocked by its review again, after review-retry gave its issue back once, its work kept in $ST/kept/c1.patch: this block: a; the block review-retry gave back: b. What should the engine do with it?"
  hc2dec answer blocked-c1 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  mkdir -p "$ST/auto/asked" && printf '%*s' 140000 '' | tr ' ' x > "$ST/auto/asked/blocked-c1.this.txt" || fail "the kept reason could not be written"
  hc2block blocked-c2 "Card c2 (#6) is blocked with its work kept: another reason. What should the engine do with it?"
  # BASH_ENV '': the jq program, as a host with no libjq.so.1 runs it; the jq builtin (tools/sh-accel) starts no process,
  # so it has no limit on an argument's size.
  BASH_ENV='' hc2loop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed with a long kept reason: $(head -c 600 "$T/$CASE/out")"
  ! hc2open blocked-c2 || fail "auto decide did not answer the open block with a long kept reason: $(head -c 600 "$T/$CASE/out")"
}
