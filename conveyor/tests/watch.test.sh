#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the stream.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Each case below watches streams of its own on a main of its own (watchstart): one after another, its four streams
# made one case of 12 s. A main with #7 open, card c1 picked and in its build, and the stream's helpers.
watchstart() {
  export TZ=UTC; setup "[$(issue 7 2026-01-01 P1)]"; S=$ST; CD=$T/$CASE/cards; mkdir -p "$S" "$CD"
  seatset model claude-sonnet-5-5
  rec() { jq -cn --arg c "$1" --argjson i "$2" --arg s "$3" --arg t "$(date -u +%FT%TZ)" --argjson x "${4:-{\}}" \
    '{card:$c,issue:$i,step:$s,time:$t,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""} * $x' >> "$S/cards.jsonl"; }
  rec c1 1 picked '{"title":"T1"}'; rec c1 1 worktree; rec c1 1 start '{"of":"build"}'
  # Every gh call says so ($STUB/slowed) and waits for as long as $STUB/slow is there: GitHub that does not answer.
  # `gh auth token` is not held: it reads the token without the network (ghok, lib/issues.sh), and held, each snapshot
  # waited out its 20 s timeout.
  mkdir -p "$STUB/slowbin"; printf '#!/usr/bin/env bash\n%s\n[ "$1 $2" = "auth token" ] || [ ! -e "%s/slow" ] || { : > "%s/slowed"; wait_poll [ ! -e "%s/slow" ]; }\nexec "%s/gh" "$@"\n' "$(wait_fn)" \
    "$STUB" "$STUB" "$STUB" "$STUB" > "$STUB/slowbin/gh"; chmod +x "$STUB/slowbin/gh"
  # No wait here is a number of seconds (a bug: on a busy machine a line that was on its way missed a 4 s window, and
  # a record written 0.5 s after the stream's launch was there before the stream first looked, so it was no change).
  # A line is waited for until it comes or the stream ends, and a stream ends at its own time limit.
  stream() { # <seconds> <output file> [<NAME=value>...]: the stream into the file, until that time or `kill $pid`; then the case's end marker is its last line
    local s=$1; W=$2; shift 2
    ( trap 'kill $w 2>/dev/null' TERM
      env "$@" CONVEYOR_WATCH_BEAT=1 CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$CD" timeout "$s" bash "$SRC/conveyor.sh" watch > "$W" 2> "$W.err" & w=$!
      wait; wait; echo '{"type":"end"}' >> "$W" ) & pid=$!
  }
  ev() { jq -c "select($1)" "$W" 2>/dev/null | tail -n 1; }
  # Each look starts one jq at most: the end marker, always the file's last line, is read with no program.
  till() { # <what> <command...>: until the command is true; the end marker there before it is, the case fails
    local what=$1 e L=(); shift
    while :; do
      L=(); mapfile -t L 2>/dev/null < "$W"; e=; [ ${#L[@]} = 0 ] || e=${L[-1]}; "$@" && return
      [ "$e" != '{"type":"end"}' ] || fail "$what did not come before the stream ended: $(tail -c 600 "$W") $(cat "$W.err")"; sleep 0.05
    done; }
  line() { jq -ne "any(inputs; $1)" "$W" >/dev/null 2>&1; }
  last() { [ "$(jq -nc "[inputs | $1] | last" "$W" 2>/dev/null)" = "$2" ]; } # <jq filter> <its last output>
  come() { till "$2" line "$1"; } # <jq test> <what>: a line of the stream
}

# Bugs: the stream (`conveyor.sh watch`, conveyor/pylib/watch.py) gives no snapshot to begin with; a record appended on the host, or a
# control change, does not reach its reader in seconds; a slow GitHub read holds a card's line up; a running step's
# live record (its action, turns, tokens and dollars so far) is not streamed; a quiet stream sends nothing to tell it
# from a dead one.
t_watch() {
  watchstart
  # The snapshot sums its records with cksum (snaprows): while $STUB/snapslow is there, each call waits its seconds, a
  # time drawn here (0.2 to 0.6 s: the snapshot makes several calls, and each one waits), so the first snapshot takes
  # at least that long.
  mkdir -p "$STUB/snapbin"
  printf '#!/usr/bin/env bash\n[ ! -s "%s/snapslow" ] || sleep "$(cat "%s/snapslow" 2>/dev/null)" 2>/dev/null\nexec "%s" "$@"\n' "$STUB" "$STUB" "$(command -v cksum)" > "$STUB/snapbin/cksum" # sleep: a stand-in for a slow snapshot read
  chmod +x "$STUB/snapbin/cksum"
  local x=$((RANDOM % 5 + 2)) slow t0 wall; slow=$((x / 10)).$((x % 10)); echo "$slow" > "$STUB/snapslow"
  t0=${EPOCHREALTIME//[!0-9]/}
  stream "$(loadlimit 90)" "$T/$CASE/watch.out" "PATH=$STUB/snapbin:$STUB/slowbin:$PATH" CONVEYOR_WATCH_GITHUB=1
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start"' "the first snapshot"
  wall=$(( ${EPOCHREALTIME//[!0-9]/} - t0 )); rm -f "$STUB/snapslow"
  [ "$(ev '.why == "start"' | jq -c '[(.snap.belt | map(.card)), (.snap.queue.order | map(.issue)), .snap.health.gh, has("cpuCap"), .repoUrl]')" = '[["c1"],[7],true,false,null]' ] \
    || fail "the first snapshot: $(ev '.why == "start"' | jq -c '[.snap.belt, .snap.queue, .cpuCap, .repoUrl]')"
  # It says how long it took: at least the time cksum waited, at most the time from the stream's launch to the line
  # (issue 288: with no such time, the Board dated what it read by when the line came, after a change the snapshot had
  # not read).
  ev '.why == "start"' | jq -e --argjson s "$slow" --argjson w "$wall" '.took | numbers | . >= $s and . <= $w / 1000000' >/dev/null \
    || fail "the first snapshot does not say how long it took (cksum waited $slow s, the line came $wall us after the launch): $(ev '.why == "start"' | jq -c .took)"
  # GitHub goes slow, and a read of it is under way (one is asked every second).
  : > "$STUB/slow"; till "a read of GitHub, once it was slow," test -e "$STUB/slowed"
  rec c2 7 picked '{"title":"title 7"}'
  # The reader shows c2 at once from the records (fromRecords, #1334); the build after it is the one checked here.
  come '.type == "snapshot" and .why == "record" and (.snap.belt | any(.card == "c2" and .fromRecords != true))' "a record appended on the host, while GitHub was slow,"
  [ "$(ev '.why == "record" and (.snap.belt | any(.card == "c2" and .fromRecords != true))' | jq -c '.snap.queue.order | map(.issue)')" = '[]' ] || fail "the snapshot after the record did not read GitHub's last answer: $(ev '.why == "record"' | jq -c .snap.queue)"
  # Bug (#1334): the loop's issues list (issues.json) was no file the stream watched, so a new issue it held waited for
  # a refresh, and GitHub's answer here never comes (it is slow): the change is sent as a record change.
  echo "[$(issue 7 2026-01-01 P1),$(issue 8 2026-01-02)]" > "$S/issues.json"
  come '.type == "snapshot" and .why == "record" and (.snap.queue.order | any(.issue == 8))' "a new issue in the loop's issues list"
  loop control pause >/dev/null
  come '.type == "snapshot" and .why == "control" and .snap.control.mode == "pause"' "a control change"
  # Bug: the Foreman's notes (foreman-notes, commands/foreman-note.sh) were no file the stream watched, so a note
  # waited for the next refresh, and a retry before it took the card out of needsYou.blocked: the Board never saw the
  # note, and Projects and Foremen said "never woken yet". The note is sent as a record change, before any refresh.
  rec c3 8 blocked '{"result":"blocked","reason":"x"}'
  come '.type == "snapshot" and .why == "record" and (.snap.needsYou.blocked | any(.card == "c3"))' "the blocked card c3"
  printf 'sess-1 %s\n{"c3":{"note":"n1","ask":false,"since":"%s"}}\n' "$EPOCHSECONDS" "$(date -u +%FT%TZ)" > "$S/foreman-notes"
  come '.type == "snapshot" and .why == "record" and (.snap.needsYou.blocked | any(.card == "c3" and .foreman.note == "n1"))' "a Foreman note on c3, as a record change,"
  kill $pid; wait $pid 2>/dev/null; :
}
# The live record of a running step, in a stream that began with the loop paused (as the case above leaves it).
t_watchlive() {
  watchstart; loop control pause >/dev/null
  stream "$(loadlimit 90)" "$T/$CASE/watch.out" CONVEYOR_WATCH_GITHUB=1
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start" and .snap.control.mode == "pause"' "the first snapshot"
  # A running step's live record: the step's tokens so far are laid over the finished ones and priced.
  jq -cn --arg t "$(date -u +%FT%TZ)" '{step: "build", at: $t, last: $t, turns: 3, model: "claude-sonnet-5-5",
    usage: {input: 1000000, write: 0, write1h: 0, read: 0, output: 0}, action: "Bash: npm test"}' > "$CD/c1.live.tmp" && mv "$CD/c1.live.tmp" "$CD/c1.live"
  come '.type == "live" and .cards.c1.live.action == "Bash: npm test"' "the live record of a running step"
  [ "$(ev '.type == "live"' | jq -c '.cards | [keys, (.c1 | [.live.turns, .tokens.claude, .usd == 2, .reading])]')" = '[["c1"],[3,1000000,true,true]]' ] \
    || fail "the live line: $(ev '.type == "live"')"
  # A snapshot clears its reader's live fields: the live fields as they are now come right after it, with no new
  # output from the session (a live line sent while a snapshot was built came before that snapshot). Beat and retried
  # lines (the cards given back, sent at the start) do not touch the live fields, so they are left out here.
  loop control resume >/dev/null
  come '.type == "snapshot" and .why == "control" and .snap.control.mode == "run"' "the control change"
  till "the live fields after the snapshot" last 'select(.type == "snapshot" or .type == "live") | .type' '"live"'
  [ "$(jq -c 'select(.type == "snapshot" or .type == "live") | [.type, .why, .cards.c1.live.action]' "$W" | tail -n 2 | tr -d '\n')" = '["snapshot","control",null]["live",null,"Bash: npm test"]' ] \
    || fail "the live fields did not follow the snapshot: $(jq -c 'select(.type == "snapshot" or .type == "live") | [.type, .why]' "$W" | tail -n 3)"
  # The step ends: its live record goes, and the last live line says no card has one (an earlier one, after a snapshot, said so too).
  rm "$CD/c1.live"
  till "the end of a running step" last 'select(.type == "live") | .cards' '{}'
  come '.type == "beat"' "a beat line in a quiet stream"
  # A same line (a refresh that read no change) comes only if this run is slow enough for one.
  [ "$(jq -r '.type | select(. != "same")' "$W" | sort -u | tr '\n' ' ')" = "beat live retried snapshot " ] || fail "a line of another kind: $(jq -r .type "$W" | sort -u)"
  kill $pid; wait $pid 2>/dev/null; :
}

# Bug (#281): a bug card's proof run (its live record mainrun/<card>.unfixed.live, bugproof.sh bugproof()) was in no
# live line, so the reader dropped its action ("waiting for a test slot") and its files run after each snapshot, and
# the Board said "running tests"; and the run's start waited for the next refresh to show the card's step as proof.
t_watchproof() {
  watchstart; rec c1 1 build; mkdir -p "$CD/mainrun"
  stream "$(loadlimit 90)" "$T/$CASE/watch5.out" CONVEYOR_WATCH_GITHUB=1 CONVEYOR_WATCH_REFRESH=600
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start" and .snap.belt[0].step == "review"' "the first snapshot, the build done"
  jq -cn --arg t "$(date -u +%FT%TZ)" '{step: "test", at: $t, last: null, turns: 0, files: {run: 0, of: null}, tests: null,
    action: "waiting for a test slot (2 of 2 in use)"}' > "$CD/mainrun/c1.unfixed.live.tmp" && mv "$CD/mainrun/c1.unfixed.live.tmp" "$CD/mainrun/c1.unfixed.live"
  come '.type == "snapshot" and .why == "record" and .snap.belt[0].step == "proof"' "a snapshot when the proof run began"
  come '.type == "live" and .cards.c1.live.action == "waiting for a test slot (2 of 2 in use)"' "the proof run's action in a live line"
  jq -cn --arg t "$(date -u +%FT%TZ)" '{step: "test", at: $t, last: null, turns: 0, files: {run: 297, of: 1161}, tests: null, action: null}' \
    > "$CD/mainrun/c1.unfixed.live.tmp" && mv "$CD/mainrun/c1.unfixed.live.tmp" "$CD/mainrun/c1.unfixed.live"
  come '.type == "live" and .cards.c1.files == {run: 297, of: 1161}' "the proof run's files run in a live line"
  rm "$CD/mainrun/c1.unfixed.live"
  come '.type == "snapshot" and .why == "record" and .snap.belt[0].step != "proof"' "a snapshot when the proof run ended"
  kill $pid; wait $pid 2>/dev/null; :
}

# Bug (#1651 review): the stream did not watch the test map's run (.conveyor/test-map.run.json, rewritten at each test
# file), and the kept snapshot was not built again for it (snapinputs), so /units, which reads the map from the live
# feed, showed old progress until the kept snapshot was SNAPOLD (30 s) old. The stream runs 25 s, under SNAPOLD and the
# refresh (30 s): only the watched file can bring the new progress in time. The stream is run whole as the watcher, the
# kept snapshot's reader and its writer, three processes, are what must act together; no single call shows that.
t_watchmap() {
  watchstart
  # fixed limit: the stream must end under SNAPOLD (30 s), or the kept snapshot's age, not the watched file, brings the progress
  stream 25 "$T/$CASE/watchmap.out" CONVEYOR_WATCH_GITHUB=60 CONVEYOR_WATCH_GITHUB_FIRST=0
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start"' "the first snapshot"
  [ "$(ev '.why == "start"' | jq -r .snap.testMap.state)" != running ] || fail "the first snapshot read a map run before one began"
  # The run's pid is this shell's, alive, so mapstate() reads it as running.
  echo "{\"pid\": $$, \"started\": 1700000000, \"done\": 3, \"of\": 8}" > "$R/.conveyor/test-map.run.json"
  come '.type == "snapshot" and .why == "record" and .snap.testMap.state == "running" and .snap.testMap.done == 3' \
    "a snapshot with the map run's progress after $R/.conveyor/test-map.run.json was written"
  # Bug (#1651 review): `testmap stop` ends a build by removing the run's file (mapend()), which is newer than nothing,
  # so the reader (snapinputs) kept the snapshot that showed it running until SNAPOLD. The real mapend() removes it.
  # Only a line printed after mapend counts: the reader can print the kept snapshot from before the run (not running)
  # while the writer builds the running one, and that earlier line would pass for the removal's (#1651 review).
  local n; n=$(wc -l < "$W")
  ( . "$SRC/lib/testmap.sh"; PACK=$R/.conveyor/project.json mapend )
  [ ! -e "$R/.conveyor/test-map.run.json" ] || fail "mapend did not remove $R/.conveyor/test-map.run.json"
  after() { tail -n +"$((n + 1))" "$W" | jq -ne "any(inputs; $1)" >/dev/null 2>&1; }
  till "a snapshot with no map run after mapend removed $R/.conveyor/test-map.run.json" \
    after '.type == "snapshot" and .why == "record" and .snap.testMap.state != "running"'
  kill $pid; wait $pid 2>/dev/null; :
}

# Bug (#1585 review): the live stream laid a running step over a card's dollars (usd) but not over its known dollars
# and its gap (usdKnown, notPriced), so /units kept the last snapshot's figures for the whole step: a priced fix after
# a build with no price added nothing to "$0.00 + 1 step not priced". The stream's lay() is called on the snapshot's
# own done and the live record, with no stream run, and must give what the snapshot gives for the same running step.
t_watchgap() {
  local s l
  watchstart; rec c1 1 build '{"unread":"the session output holds no token usage","model":"claude-sonnet-5-5"}'; rec c1 1 start '{"of":"fix"}'
  jq -cn --arg t "$(date -u +%FT%TZ)" '{step: "fix", at: $t, last: $t, turns: 1, model: "claude-sonnet-5-5",
    usage: {input: 1000000, write: 0, write1h: 0, read: 0, output: 0}}' > "$CD/c1.live"
  s=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '.belt[0] | [.usd, .usdKnown, .notPriced]' <<<"$s")" = '[null,2,1]' ] || fail "the snapshot of a priced fix after a build with no price: $(jq -c '.belt[0]' <<<"$s")"
  l=$(python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import pylib.watch as watch
s = json.loads(sys.argv[3]); l = watch.Stream.lay(json.load(open(sys.argv[2])), s["belt"][0]["done"], s["health"]["models"])
print(json.dumps([int(v) if isinstance(v, float) and v.is_integer() else v for v in (l["usd"], l["usdKnown"], l["notPriced"])], separators=(",", ":")))' "$SRC" "$CD/c1.live" "$s")
  [ "$l" = '[null,2,1]' ] || fail "the live stream over done $(jq -c '.belt[0].done' <<<"$s") and live $(cat "$CD/c1.live") gave [usd, usdKnown, notPriced] $l, not the snapshot's [null,2,1]"
}

# Bug (release 1.14.0, t_watchlive and t_watchproof): each issue of a GitHub read got readAt, the read's own time, so
# every read was a new answer; a github snapshot came every GITHUB_EVERY seconds and cleared the change a stale kept
# snapshot still owed (a control change, a proof run's start), which then never came. The stream's own comparison
# (Stream.github_files) is called on two reads, with no stream run: a new readAt alone is no change, all else is.
t_watchreadat() {
  local d=$T/$CASE/readat
  mkdir -p "$d/state" "$d/cards" "$d/main" || fail "the case's folders could not be made"
  python3 -I - "$SRC" "$d" <<'PY' || fail "the stream's comparison of two GitHub reads was wrong (above)"
import os, shutil, sys
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d = sys.argv[2]
s = watch.Stream(os.path.join(d, 'state'), os.path.join(d, 'cards'), os.path.join(d, 'main'))
two = '[{"number":7,"title":"t7","readAt":"%s"},{"number":8,"title":"t8","readAt":"%s"}]'
def read(issues):
    p = os.path.join(s.github, 'issues')
    if issues is None:
        if os.path.exists(p):
            os.remove(p)
    else:
        with open(p, 'w') as f:
            f.write(issues)
    return s.github_files()
bad = []
for before, after, changed in (
        (two % ('2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'), two % ('2026-01-01T00:00:01Z', '2026-01-01T00:00:01Z'), False),
        ('[{"number":7,"title":"t7"}]', '[{"number":7,"title":"t7","readAt":"2026-01-01T00:00:01Z"}]', False),
        (two % ('a', 'a'), (two % ('b', 'b')).replace('t8', 'new title'), True),
        (two % ('a', 'a'), '[{"number":7,"title":"t7","readAt":"b"}]', True),
        (None, '[]', True), ('', '[]', True), ('[]', '[]', False), ('not json', 'not json', False), ('not json', 'not json 2', True),
        ('[1,{"readAt":"a"}]', '[1,{"readAt":"b"}]', False), ('{"readAt":"a"}', '{"readAt":"b"}', True)):
    if (read(before) != read(after)) != changed:
        bad.append('issues %r then %r: changed %s, not %s' % (before, after, not changed, changed))
shutil.rmtree(s.github, ignore_errors=True)
sys.exit('\n'.join(bad) or None)
PY
}

# Bug it catches: an edit of a closed parent's `Depends on:` lines changes only the GitHub folder's cardparents (no open
# issue, no cardfar), and the stream's comparison of two GitHub reads did not read that file, so the Board kept the
# review follow-up's old wait until its periodic refresh. A new, removed or added cardparents is a change; the same is not.
t_watchcardparents() {
  local d=$T/$CASE/cp
  mkdir -p "$d/state" "$d/cards" "$d/main" || fail "the case's folders could not be made"
  python3 -I - "$SRC" "$d" <<'PY' || fail "the stream's comparison of two GitHub reads missed a change of cardparents (above)"
import os, shutil, sys
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d = sys.argv[2]
s = watch.Stream(os.path.join(d, 'state'), os.path.join(d, 'cards'), os.path.join(d, 'main'))
def read(text):
    p = os.path.join(s.github, 'cardparents')
    if text is None:
        if os.path.exists(p):
            os.remove(p)
    else:
        with open(p, 'w') as f:
            f.write(text)
    return s.github_files()
bad = []
for before, after, changed in (('{"7":""}', '{"7":"Depends on: #8"}', True), ('{"7":"Depends on: #8"}', '{"7":"Depends on: #8"}', False),
                               (None, '{}', True), ('{"7":null}', None, True), ('{}', '{"7":"Depends on: #8","10":null}', True)):
    if (read(before) != read(after)) != changed:
        bad.append('cardparents %r then %r: changed %s, not %s' % (before, after, not changed, changed))
shutil.rmtree(s.github, ignore_errors=True)
sys.exit('\n'.join(bad) or None)
PY
}

# A stream that connects (or reconnects) while GitHub is slow: a record appended at once is not held up by the
# wait for GitHub's first answer. That wait is longer than the stream lasts, so a record held up by it never comes;
# and the record is written at the stream's first beat, which says the stream is looking for changes.
t_watchslow() {
  watchstart; : > "$STUB/slow"
  stream "$(loadlimit 60)" "$T/$CASE/watch2.out" "PATH=$STUB/slowbin:$PATH" CONVEYOR_WATCH_GITHUB=1 CONVEYOR_WATCH_GITHUB_FIRST=600
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "beat"' "the first beat of a stream that connected while GitHub was slow"
  [ -z "$(ev '.type != "beat"')" ] || fail "a stream waiting for GitHub's first answer, with no change, sent more than beats: $(ev '.type != "beat"' | head -c 300)"
  rec c3 8 picked '{"title":"title 8"}'
  come '.type == "snapshot" and (.snap.belt | any(.card == "c3"))' "a record appended as the stream connected, while GitHub was slow,"
  kill $pid; wait $pid 2>/dev/null; :
}

# Bug #456: a card `retry` gave back stayed Blocked on the Board, with Retry, until a snapshot without it came, and the
# snapshot after a retry reads the card records whole, which can take long. The retried line names the card while
# that snapshot is still running (here each of its cksum calls waits 30 s).
t_watchretried() {
  watchstart
  mkdir -p "$STUB/snapbin"
  printf '#!/usr/bin/env bash\n[ ! -s "%s/snapslow" ] || sleep "$(cat "%s/snapslow" 2>/dev/null)" 2>/dev/null\nexec "%s" "$@"\n' "$STUB" "$STUB" "$(command -v cksum)" > "$STUB/snapbin/cksum" # sleep: a stand-in for a slow snapshot read
  chmod +x "$STUB/snapbin/cksum"
  stream "$(loadlimit 90)" "$T/$CASE/watch5.out" "PATH=$STUB/snapbin:$PATH" CONVEYOR_WATCH_GITHUB=60 CONVEYOR_WATCH_GITHUB_FIRST=0
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start"' "the first snapshot"
  [ "$(ev '.type == "retried"' | jq -c .cards)" = '[]' ] || fail "the retried line at the start: $(ev '.type == "retried"')"
  echo 30 > "$STUB/snapslow"
  jq -cn '{card: "c0", issue: 7, step: "blocked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "x", retriedAt: "2026-01-01T01:00:00Z"}' >> "$S/retried.jsonl"
  come '.type == "retried" and .cards == [{card: "c0", issue: 7, at: "2026-01-01T01:00:00Z", held: false}]' "the retried line, while the snapshot runs,"
  # The order in the stream, not what is there yet: the reader prints the kept snapshot at once (commands/snapshot.sh),
  # so the record snapshot can follow the retried line within milliseconds; the one that reads the retry waits at least
  # 90 s (snaprows, lib/snapshot.sh, makes three cksum calls before it reads the records, each 30 s here).
  [ "$(jq -r 'select((.type == "retried" and .cards != []) or (.type == "snapshot" and .why == "record")) | .type' "$W" 2>/dev/null | head -n 1)" = retried ] \
    || fail "the retried line waited for the snapshot: $(ev '.type == "snapshot" and .why == "record"' | cut -c1-300)"
  # Bug: Hold (unblock) holds the issue and gives its card back as retry does, so the card was shown as back in the
  # queue, and its row, with the Undo of the Hold, was drawn anew. A held issue's card is in the retried line as held,
  # as the Hold ended its Foreman's note too (issue 1685: the note stayed shown after a Hold until the next snapshot).
  loop control hold 7 >/dev/null || fail "control hold 7 failed"
  # The newest retried line, not any: the first one, with c0 not held, is still in the stream.
  till "the retried line with the held issue's card held," last 'select(.type == "retried") | .cards' '[{"card":"c0","issue":7,"at":"2026-01-01T01:00:00Z","held":true}]'
  rm -f "$STUB/snapslow"; kill $pid; wait $pid 2>/dev/null; :
}

# So is a running step's live record written as it connects (it waited out the wait for GitHub).
t_watchslowlive() {
  watchstart; : > "$STUB/slow"
  stream "$(loadlimit 60)" "$T/$CASE/watch3.out" "PATH=$STUB/slowbin:$PATH" CONVEYOR_WATCH_GITHUB=1 CONVEYOR_WATCH_GITHUB_FIRST=600
  trap 'kill $pid 2>/dev/null' EXIT
  come '.type == "beat"' "the first beat of a second stream that connected while GitHub was slow"
  jq -cn --arg t "$(date -u +%FT%TZ)" '{step: "build", at: $t, last: $t, turns: 4, action: "Read: a.ts"}' > "$CD/c1.live.tmp" && mv "$CD/c1.live.tmp" "$CD/c1.live"
  come '.type == "live" and .cards.c1.live.action == "Read: a.ts"' "a live record written as the stream connected, while GitHub was slow,"
  kill $pid; wait $pid 2>/dev/null; :
}

# The loop's process ends with no record line, control change or GitHub answer: a snapshot says so at once (a bug:
# killing the loop left Health showing it running).
# The loop is the process loop.json names by pid and start time, here one holding the run lock.
t_watchloop() {
  watchstart
  ( exec 8>>"$S/cards.jsonl.run"; flock 8; exec sleep 60 ) & hpid=$! # sleep: a stand-in that holds the run lock until it is killed
  while kill -0 $hpid 2>/dev/null && flock -n "$S/cards.jsonl.run" true; do sleep 0.05; done # until it holds the lock
  ( . "$SRC/lib/portable.sh"; jq -cn --argjson p "$hpid" --arg t "$(p_started "$hpid")" '{pid: $p, started: $t, state: "running", reason: null}' ) > "$S/loop.json"
  # No refresh in the case's time: one built after the kill would send health.loop false first (why refresh), and the
  # loop's own snapshot, the same content, would send no line.
  stream "$(loadlimit 60)" "$T/$CASE/watch4.out" CONVEYOR_WATCH_GITHUB=60 CONVEYOR_WATCH_REFRESH=600
  trap 'kill $pid $hpid 2>/dev/null' EXIT
  come '.type == "snapshot" and .why == "start"' "the first snapshot, with the loop running,"
  [ "$(ev '.why == "start"' | jq -c .snap.health.loop)" = true ] || fail "the loop's run lock was not seen: $(ev '.why == "start"' | jq -c .snap.health)"
  kill $hpid; wait $hpid 2>/dev/null
  come '.type == "snapshot" and .why == "loop" and .snap.health.loop == false' "the end of the loop's process"
  # The refresh's clock and the change-only send are cases of conveyor/pylib/tests/test_watch.py.
  kill $pid; wait $pid 2>/dev/null; :
}

# Bug (#1933): a change to loop.json alone (a loop that starts) and the end of the loop's process (no file changes)
# each ran `conveyor.sh snapshot --fresh`, a whole build of the snapshot, a minute on a long history. The reader's
# print now sets health.loop from loop.json (snapprint, t_snaploopnow), so the stream asks for no fresh build: the
# loop.json change is a record change, and the end of the process still gets its own snapshot (why loop).
# The stream's run() goes in a thread, with conveyor.sh a stub that logs its arguments: the file poll, the loop
# check and the snapshot thread act together there, and a call of one of them alone does not show which call goes out.
t_watchnofresh() {
  local d=$T/$CASE/nofresh
  mkdir -p "$d/state" "$d/cards" "$d/main" || fail "the case's folders could not be made"
  CONVEYOR_WATCH_GITHUB_FIRST=0 CONVEYOR_WATCH_GITHUB=600 CONVEYOR_WATCH_REFRESH=600 CONVEYOR_WATCH_BEAT=600 \
    python3 -I - "$SRC" "$d" "$(loadlimit 60)" <<'PY' || fail "the stream ran conveyor.sh snapshot --fresh, or a snapshot did not come (above)"
import io, json, os, shlex, shutil, subprocess, sys, threading, time
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d, limit = sys.argv[2], float(sys.argv[3])
log, state = os.path.join(d, 'sh.log'), os.path.join(d, 'state')
watch.SH = os.path.join(d, 'conveyor.sh')
with open(watch.SH, 'w') as f:
    # Each snapshot names its call (call): one the same as the last sends no snapshot line, and each call here must send one.
    f.write('printf "%%s\\n" "$*" >> %s\n[ "$1" != snapshot ] || echo "{\\"snapshotAge\\":0,\\"belt\\":[],\\"call\\":$(grep -c ^snapshot %s)}"\n'
            % (shlex.quote(log), shlex.quote(log)))
out = io.StringIO()
sys.stdout = out
def calls():
    try:
        with open(log) as f:
            return [line.split() for line in f if line.startswith('snapshot')]
    except FileNotFoundError:
        return []
def whys():
    return [json.loads(line).get('why') for line in out.getvalue().splitlines() if '"type":"snapshot"' in line]
def until(what, n):
    # Polls the stream's own threads: each step is a change it must find by itself.
    end = time.monotonic() + limit
    while len(whys()) < n:
        if time.monotonic() > end:
            sys.exit('%s did not come in %d s: snapshot calls %s, lines %s' % (what, limit, calls(), whys()))
        time.sleep(0.05)
s = watch.Stream(state, os.path.join(d, 'cards'), os.path.join(d, 'main'))
threading.Thread(target=s.run, daemon=True).start()
until('the first snapshot', 1)
p = subprocess.Popen(['sleep', '600'])  # sleep: a stand-in for the loop's process, ended below
with open(os.path.join(state, 'loop.json.new'), 'w') as f:
    json.dump({'pid': p.pid, 'started': watch.started(p.pid), 'state': 'running'}, f)
os.replace(os.path.join(state, 'loop.json.new'), os.path.join(state, 'loop.json'))
until('the snapshot after loop.json was written', 2)
p.kill(); p.wait()
until('the snapshot after the loop process ended', 3)
shutil.rmtree(s.github, ignore_errors=True)
got = (calls(), whys())
want = ([['snapshot']] * 3, ['start', 'record', 'loop'])
if got != want:
    sys.exit('loop.json written with a live pid, then that process killed: the snapshot calls and lines were %s, not %s' % (got, want))
PY
}

# hangsnap <folder>: a conveyor.sh there whose snapshot never ends. It writes its pid to <folder>/stub and, at each
# SIGTERM, the time to <folder>/got; its child ignores SIGTERM, writes its pid to <folder>/child and the time to
# <folder>/beat each 0.1 s until a SIGKILL ends it: the child's last beat is when the SIGKILL came.
hangsnap() {
  mkdir -p "$1/state" "$1/cards" "$1/main" || fail "the case's folders could not be made"
  local q; q=$(printf '%q' "$1")
  {
    echo "( trap '' TERM; echo \$BASHPID > $q/child; while :; do echo \"\$EPOCHREALTIME\" >> $q/beat; sleep 0.1; done ) &" # sleep: the child's beat, until its SIGKILL
    echo "trap 'echo \"\$EPOCHREALTIME\" >> $q/got' TERM"
    echo "echo \$\$ > $q/stub"
    echo 'while :; do sleep 0.2; done' # sleep: a snapshot that hangs
  } > "$1/conveyor.sh"
}

# Bug (#1933): a snapshot past its time limit was killed alone; a child it had started (a gh or git read) lived on and
# held the snapshot's pipes, and the feed's snapshot thread waited on them. Now, through the feed's own snapshot
# thread (Stream.snapshots), past the limit the snapshot's whole process group gets SIGTERM, then SIGKILL after the
# grace. The stub logs SIGTERM and lives on, and its child ignores SIGTERM: only the SIGKILL to the group ends both.
t_watchkillgroup() {
  local d=$T/$CASE/killgroup
  hangsnap "$d"
  python3 -I - "$SRC" "$d" "$(loadlimit 30)" <<'PY' || fail "a timed-out snapshot left its stub or the stub's child alive, or was killed before the grace (above)"
import io, os, subprocess, sys, threading, time
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d, limit = sys.argv[2], float(sys.argv[3])
if (watch.SNAPSHOT_LIMIT, watch.KILL_GRACE) != (120, 5):
    sys.exit('the snapshot limit and kill grace were %s, not (120, 5)' % ((watch.SNAPSHOT_LIMIT, watch.KILL_GRACE),))
watch.SNAPSHOT_LIMIT, watch.KILL_GRACE = 1, 2  # the case's own times: the two steps still come in order
watch.SH = os.path.join(d, 'conveyor.sh')
def read(name):
    try:
        with open(os.path.join(d, name)) as f:
            return [x.replace(',', '.') for x in f.read().split()]
    except FileNotFoundError:
        return []
def alive(pid):
    st = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
    return st != '' and not st.startswith('Z')  # a zombie has ended: only its record is left
def end(why):
    for pid in read('stub') + read('child'):
        if alive(int(pid)):
            os.kill(int(pid), 9)
    sys.exit(why)
out = io.StringIO()
sys.stdout = out
s = watch.Stream(os.path.join(d, 'state'), os.path.join(d, 'cards'), os.path.join(d, 'main'))
threading.Thread(target=s.snapshots, daemon=True).start()
s.ask('start')
# Polls the feed's own snapshot thread: the error line it sends is the outside action that says its timeout handling
# ended. With the pipes still held (the old kill of the stub alone), no line comes and the ceiling ends the case.
ceiling = time.monotonic() + limit
while '"type":"error"' not in out.getvalue():
    if time.monotonic() > ceiling:
        end('no error line in %d s after the snapshot passed its limit: the feed still waits on the snapshot' % limit)
    time.sleep(0.05)
sys.stdout = sys.__stdout__
if "Command '['bash', " not in out.getvalue() or 'timed out' not in out.getvalue():
    end('the feed sent an error line that does not name the snapshot and its timeout: %s' % out.getvalue().strip()[:400])
stub, child, got, beat = read('stub'), read('child'), read('got'), read('beat')
if len(stub) != 1 or len(child) != 1:
    end('the stub did not write its pid (%r) and its child pid (%r) before the limit' % (stub, child))
left = [n for n, pid in (('stub', stub[0]), ('child', child[0])) if alive(int(pid))]
if left:
    end('after the snapshot timeout, still alive: %s' % ', '.join(left))
if not got:
    end('the stub was killed with no SIGTERM first')
# The child's last beat is at most 0.1 s and a fork before its SIGKILL: SIGKILL may not come before the grace ends.
if not beat or float(beat[-1]) - float(got[0]) < watch.KILL_GRACE - 0.5:
    end('SIGTERM at %s, the child last alive at %s: SIGKILL came before the %d s grace' % (got[0], beat[-1:], watch.KILL_GRACE))
PY
}

# Bug (#1933): a snapshot past its time limit gave an error line, so the Board and /units said "the live stream is
# down" while the host only rebuilt a slow snapshot. With a kept snapshot (state/snapshot.json, dated 300 s ago), the
# timeout is a snapshot line with no snap and lag, the seconds since the kept one's snapshotAt; no error line comes.
# The case above has no kept snapshot: its timeout is still an error line.
# Bug (#1933 review): the lag read snapshot.json as it was at the timeout, and the read that timed out can have
# replaced it (its background writer), so a reader 300 s behind got a lag near 0 and no note. Here the hanging
# snapshot itself writes a new snapshot.json before it hangs: the lag must still count from the kept one.
# Then the second read sends a snapshot of age 120 s, and the third times out: its lag counts from that sent one, not
# from the kept one (300 s). Bug it catches: the feed kept no sent_at after a snapshot it sent, so a reader that had
# a fresh snapshot was told it was as far behind as the snapshot kept when the feed started.
t_watchtimeoutlag() {
  local d=$T/$CASE/timeoutlag
  hangsnap "$d"
  echo '{}' > "$d/state/snapshot.json" || fail "the kept snapshot could not be written"
  { printf 'n=$(cat %q/calls 2>/dev/null || echo 0); echo $((n + 1)) > %q/calls\n' "$d" "$d"
    printf '[ "$n" != 1 ] || { echo %q; exit 0; }\n' '{"snapshotAge":120}'
    printf 'echo {} > %q/state/snapshot.json\n' "$d"; cat "$d/conveyor.sh"; } > "$d/hang.sh" && mv "$d/hang.sh" "$d/conveyor.sh" \
    || fail "the snapshot stub that replaces snapshot.json could not be written"
  python3 -I - "$SRC" "$d" "$(loadlimit 30)" <<'PY' || fail "a timed-out snapshot with a kept one gave no snapshot line with its lag (above)"
import io, json, os, sys, threading, time
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d, limit = sys.argv[2], float(sys.argv[3])
watch.SNAPSHOT_LIMIT, watch.KILL_GRACE = 1, 0.5
watch.SH = os.path.join(d, 'conveyor.sh')
kept = time.time() - 300
os.utime(os.path.join(d, 'state', 'snapshot.json'), (kept, kept))  # its snapshotAt (commands/snapshot.sh: the mtime)
out = io.StringIO()
sys.stdout = out
s = watch.Stream(os.path.join(d, 'state'), os.path.join(d, 'cards'), os.path.join(d, 'main'))
threading.Thread(target=s.snapshots, daemon=True).start()
def snaps():
    return [x for x in map(json.loads, out.getvalue().splitlines()) if x.get('type') == 'snapshot']
def answer(why, n):
    # Polls the feed's own snapshot thread: the line it sends after the real timeout and group kill, or after the
    # snapshot it read, is the outside action.
    s.ask(why)
    ceiling = time.monotonic() + limit
    while len(snaps()) < n:
        if time.monotonic() > ceiling:
            sys.stdout = sys.__stdout__
            sys.exit('no snapshot line %d in %d s after the ask %s: %s' % (n, limit, why, out.getvalue()[:400]))
        time.sleep(0.05)
answer('record', 1)
answer('sent', 2)
answer('again', 3)
sys.stdout = sys.__stdout__
got = [{k: v for k, v in x.items() if k != 'at'} for x in snaps()]
if got[0].get('type') != 'snapshot' or 'snap' in got[0] or got[0].get('why') != 'record' \
        or not isinstance(got[0].get('lag'), int) or not 300 <= got[0]['lag'] <= 300 + limit:
    sys.exit('a snapshot timed out with the kept one dated 300 s ago; the feed sent %s, not one snapshot line with lag 300 and no snap' % got[0])
if got[1].get('why') != 'sent' or not isinstance(got[1].get('snap'), dict):
    sys.exit('the second read gave a snapshot; the feed sent %s, not a snapshot line with its snap' % got[1])
if got[2].get('why') != 'again' or 'snap' in got[2] or not isinstance(got[2].get('lag'), int) or not 120 <= got[2]['lag'] <= 120 + limit:
    sys.exit('a snapshot timed out after the feed sent one of age 120 s; the feed sent %s, not a snapshot line with lag 120 and no snap' % got[2])
PY
}

# Bug (#1933 review): the Board stops a feed with SIGKILL to the watch's process group, and the snapshot now has a
# session of its own: it lived on without its watcher (up to 600 s on the build lock). Now the snapshot's guard sees
# the watch go and ends the snapshot's group. The watch here is a real process running the feed's snapshot thread,
# killed as the Board kills it.
t_watchgoneend() {
  local d=$T/$CASE/goneend
  hangsnap "$d"
  python3 -I - "$SRC" "$d" "$(loadlimit 30)" <<'PY' || fail "the snapshot of a watch killed as the Board kills it lived on (above)"
import os, signal, subprocess, sys, time
src, d, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
feed = ('import os, sys, threading\nsys.path.insert(0, %r)\nimport pylib.watch as watch\nwatch.KILL_GRACE = 1\nwatch.SH = %r\n'
        's = watch.Stream(%r, %r, %r)\nthreading.Thread(target=s.snapshots, daemon=True).start()\ns.ask("start")\n'
        'threading.Event().wait()\n') % (src, os.path.join(d, 'conveyor.sh'), *(os.path.join(d, x) for x in ('state', 'cards', 'main')))
def read(name):
    try:
        with open(os.path.join(d, name)) as f:
            return f.read().split()
    except FileNotFoundError:
        return []
def alive(pid):
    st = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
    return st != '' and not st.startswith('Z')  # a zombie has ended: only its record is left
def wait(what, cond):
    # Polls real processes: the stub writes its pids when it runs, and the guard ends the group on its own once the
    # watch is gone; nothing this case holds is told of either.
    ceiling = time.monotonic() + limit
    while not cond():
        if time.monotonic() > ceiling:
            for pid in read('stub') + read('child'):
                if alive(int(pid)):
                    os.kill(int(pid), 9)
            sys.exit('%s did not come in %d s (stub %s, child %s)' % (what, limit, read('stub'), read('child')))
        time.sleep(0.05)
w = subprocess.Popen([sys.executable, '-I', '-c', feed], stdout=subprocess.DEVNULL, start_new_session=True)
wait('the stub and its child', lambda: len(read('stub')) == 1 and len(read('child')) == 1)
os.killpg(w.pid, signal.SIGKILL)  # as the Board ends a feed (dashboard_stream.py follow)
w.wait()
wait('the end of the stub and its child after the watch was killed', lambda: not alive(int(read('stub')[0])) and not alive(int(read('child')[0])))
PY
}
