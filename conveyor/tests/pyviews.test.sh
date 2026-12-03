#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the views of the card records in pylib/views.py, as the engine asks them (pyview(), lib/records.sh):
# cardsteps(), spent(), dayspent(), rows() and health's linesum() through it, CONVEYOR_PY_VERIFY=1's check of each answer against its bash form,
# and the daemon's module views asked through the stdb_rpc builtin (tools/sh-accel/), on Linux with gcc alone.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# 2026-11-01T12:00:00Z; in EST5 (5 hours behind UTC, no summer time) the day is 2026-11-01 from 05:00Z.
PYVNOW=1793534400
# The step lines of issue 5 (card c1-5): a build line, a blocked line whose failed fix session it keeps (spent), a review
# line with a judge call (sec) and a field only a newer engine writes (#2015), a line of a step only a newer engine
# knows; a retried card of issue 5; and another repository's card. The review line keeps a number as jq writes it (31.70).
pyvlines() {
  local repo=${R##*/}
  usdline c1-5 5 build 5
  jq -cn --arg repo "$repo" '{card:"c1-5",issue:5,step:"blocked",time:"2026-11-01T06:00:00Z",tokens:{claude:0,codex:0},result:"blocked",sha:"",reason:"x",repo:$repo,
    spent:{step:"fix",model:"claude-opus-5-5",tokens:{claude:50000,codex:0},usage:{input:0,write:0,write1h:0,read:0,output:50000}}}' >> "$ST/cards.jsonl"
  jq -cn --arg repo "$repo" '{card:"c1-5",issue:5,step:"review",time:"2026-11-01T07:00:00Z",tokens:{claude:0,codex:0},result:"GO",sha:"",reason:"",repo:$repo,
    model:"claude-opus-5-5",usage:{input:0,write:0,write1h:0,read:0,output:0},newerField:{"n":1},
    judge:{sec:3,model:"claude-opus-5-5",tokens:{claude:50000,codex:0},usage:{input:0,write:0,write1h:0,read:0,output:50000}}}' \
    | sed 's/"n":1/"n":31.70/' >> "$ST/cards.jsonl"
  jq -cn --arg repo "$repo" '{card:"c1-5",issue:5,step:"newerstep",time:"2026-11-01T08:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo}' >> "$ST/cards.jsonl"
  usdline c2-5 5 build 2 "$ST/retried.jsonl"
  USDREPO=other usdline c3-5 5 build 50
}

# Bugs caught: a view of pylib.views gives other bytes than its bash form (SPENTSTEPS and dayspent()'s day, which
# CONVEYOR_PY_VERIFY=1 holds each answer against), or other totals: the card's $5 build, its blocked line's $1 fix and its
# review's $1 judge; the issue's adds its retried $2 and leaves out the other repository's $50; today, in EST5, holds
# the lines of 06:00Z and 07:00Z alone (the build's 00:00Z was the day before there). A line with a field or a step only
# a newer engine knows (#2015) stops a view. A line whose known field is of the wrong type passes as empty, with no
# word, where it must stop the view and name its field; an answer that is not its bash form's is not refused.
t_pyviews() {
  setup '[]'
  pyvlines
  CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=$PYVNOW TZ=EST5 fx_in 'cardsteps c1-5 | jq -c "map(.step)"; echo "rc $?"; spent c1-5 5; dayspent; echo "rc $?"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '["build","fix","review","judge"]' 'rc 0' '{"card":7,"issue":9}' '{"usd":2,"unpriced":0}' 'rc 0')" ] \
    || fail "the views of the card lines, under CONVEYOR_PY_VERIFY=1, are not the steps and totals they cost, or not their bash form's: $(cat "$T/$CASE/run.out")"
  # The review line whole, as written (its key order, 31.70 and the newer engine's field).
  fx_in 'cardsteps c1-5 | jq -c ".[2]"; stdb ask card c1-5 | sed -n 3p'
  [ "$(sed -n 1p "$T/$CASE/run.out")" = "$(sed -n 2p "$T/$CASE/run.out")" ] && grep -q '"n":31.70' "$T/$CASE/run.out" \
    || fail "the review line is not given as it was written: $(cat "$T/$CASE/run.out")"
  # A mismatch is refused: a bash form that gives another answer.
  CONVEYOR_PY_VERIFY=1 fx_in 'viewjq() { echo "[]"; }; cardsteps c1-5 > /dev/null; echo "rc $?"'
  grep -qx 'rc 3' "$T/$CASE/run.out" && grep -q "^conveyor: CONVEYOR_PY_VERIFY: the view steps of pylib.views is not its bash form's" "$T/$CASE/run.out" && grep -qx 'bash: \[\]' "$T/$CASE/run.out" \
    || fail "a view whose bash form gives another answer was not refused with 3 and both answers named: $(cat "$T/$CASE/run.out")"
  # A wrong type on a known field: judge is an object, or null or false.
  jq -cn --arg repo "${R##*/}" '{card:"c1-5",issue:5,step:"fix",time:"2026-11-01T09:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,judge:"x"}' >> "$ST/cards.jsonl"
  fx_in 'cardsteps c1-5; echo "rc $?"; spent c1-5 5'
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -q '^views.py: steps: line 5 of the card lines: field judge: "x" is not of its type' "$T/$CASE/run.out" \
    && grep -qx '{"card":null,"issue":null}' "$T/$CASE/run.out" \
    || fail "a fix line whose judge is a string did not stop the views, naming the line and the field: $(cat "$T/$CASE/run.out")"
}

# Bug caught: the bash form (SPENTSTEPS) dated a review's judge call by the review line, so one whose judge line was
# written before the local midnight (EST5: 04:59:59Z) and its review line after it counted today, where the snapshot
# (jq/rows.jq) and pylib.views count it the day before: CONVEYOR_PY_VERIFY=1 refused dayspent() with 3, or, with both
# forms wrong, today said $2 where the review's $1 alone is today's.
t_pyviewsjudgeday() {
  setup '[]'
  local repo=${R##*/} u='{input:0,write:0,write1h:0,read:0,output:50000}'
  jq -cn --arg repo "$repo" "{card:\"c1-5\",issue:5,step:\"judge\",time:\"2026-11-01T04:59:59Z\",tokens:{claude:50000,codex:0},result:\"ok\",sha:\"\",reason:\"\",repo:\$repo,
    of:\"review\",model:\"claude-opus-5-5\",sec:3,usage:$u}" >> "$ST/cards.jsonl"
  jq -cn --arg repo "$repo" "{card:\"c1-5\",issue:5,step:\"review\",time:\"2026-11-01T05:00:03Z\",tokens:{claude:50000,codex:0},result:\"GO\",sha:\"\",reason:\"\",repo:\$repo,
    model:\"claude-opus-5-5\",usage:$u,judge:{sec:3,model:\"claude-opus-5-5\",tokens:{claude:50000,codex:0},usage:$u}}" >> "$ST/cards.jsonl"
  CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=$PYVNOW TZ=EST5 fx_in 'cardsteps c1-5 | jq -c "map([.step, .time])"; echo "rc $?"; dayspent; echo "rc $?"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '[["review","2026-11-01T05:00:03Z"],["judge","2026-11-01T04:59:59Z"]]' 'rc 0' '{"usd":1,"unpriced":0}' 'rc 0')" ] \
    || fail "a judge line at 04:59:59Z and its review at 05:00:03Z (EST5, now $PYVNOW), under CONVEYOR_PY_VERIFY=1: the judge call is not dated by its judge line in both forms, or today is not the review's \$1: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: the cards' rows (rows(): cards(), and the snapshot's summary, given states) or health's line of each
# card line (linesum() of HEALTHLINE) are not the bytes their bash forms (jq/rows.jq, HEALTHLINE) give, which
# CONVEYOR_PY_VERIFY=1 holds each answer against: a card blocked with the spent of a failed session and a step only a
# newer engine knows after it, one at its review, and one landed after a NO-GO review, with a field only a newer engine
# knows (#2015) and numbers as written (31.70, 12.50); given the states kept of some lines, the rows and states of the
# lines past them are not their bash form's, or not those of all the lines (the states the next call goes on from).
# A line with a wrong type on a known field reads as jq read it, where it must stop both views, naming the field.
t_pyviewsrows() {
  setup '[]'
  pyvlines
  local repo=${R##*/}
  jq -cn --arg repo "$repo" '{card:"c4-6",issue:6,step:"picked",time:"2026-11-01T05:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,title:"six",lane:1},
    {card:"c4-6",issue:6,step:"worktree",time:"2026-11-01T05:01:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"built from nothing",repo:$repo,pid:7,started:"x"},
    {card:"c4-6",issue:6,step:"review",time:"2026-11-01T05:30:00Z",tokens:{claude:12,codex:0},result:"NO-GO",sha:"",reason:"F1 x",tail:"[P1] x",repo:$repo,visible:"yes",judge:{accepted:["F1"],declined:[]}},
    {card:"c4-6",issue:6,step:"landed",time:"2026-11-01T06:30:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"abc",reason:"",repo:$repo,followups:[9]}' \
    | sed 's/"claude":12,/"claude":12.50,/' >> "$ST/cards.jsonl"
  CONVEYOR_PY_VERIFY=1 fx_in 'rows > "$T/$CASE/rows" && echo "rows $(jq -c "map([.card, .step, .x.at])" "$T/$CASE/rows")"
    rows "$READ" /dev/null > "$T/$CASE/whole" && jq -c "map(.[1].an)" "$T/$CASE/whole"; echo "states $?"
    n=$(wc -l < "$READ"); head -n $((n - 2)) "$READ" > "$T/$CASE/first"; tail -n 2 "$READ" > "$T/$CASE/rest"
    rows "$T/$CASE/first" /dev/null | jq -c ".[][1]" > "$T/$CASE/states" && rows "$T/$CASE/rest" "$T/$CASE/states" > "$T/$CASE/kept"; echo "kept $?"
    [ "$(jq -c ".[]" "$T/$CASE/kept")" = "$(jq -c ".[] | select(.[0].card == \"c4-6\")" "$T/$CASE/whole")" ] && echo "kept is whole"
    linesum "$READ" "$T/$CASE/hk" "$T/$CASE/h" "$HEALTHLINE"; echo "health $? $(wc -l < "$T/$CASE/h")"'
  # The kept states of card c4-6's first two lines, with its last two folded on, give its row and state of all four.
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'rows [["c1-5","blocked","brief"],["c3-5","review","review"],["c4-6","landed","fix"]]' '[4,1,4]' 'states 0' 'kept 0' 'kept is whole' 'health 0 9')" ] \
    || fail "the rows or health's lines, under CONVEYOR_PY_VERIFY=1, are not their bash forms' or not the cards': $(cat "$T/$CASE/run.out")"
  # The review's tokens as written in its step (12.50), and as jq adds them up in the card's (12.5).
  [ "$(jq -c '.[] | select(.card == "c4-6") | [.x.tokens, (.steps[] | .tokens)]' "$T/$CASE/rows")" = '[{"claude":12.5,"codex":0},{"claude":12.50,"codex":0}]' ] \
    || fail "card c4-6's tokens are not as its review line wrote them and as jq adds them up: $(jq -c '.[] | select(.card == "c4-6") | [.x.tokens, .steps]' "$T/$CASE/rows")"
  jq -cn --arg repo "${R##*/}" '{card:"c4-6",issue:6,step:"fix",time:"2026-11-01T07:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:$repo,visible:5}' >> "$ST/cards.jsonl"
  rm -f "$T/$CASE/hk"
  fx_in 'rows > /dev/null; echo "rows $?"; linesum "$READ" "$T/$CASE/hk" "$T/$CASE/h" "$HEALTHLINE"; echo "health $?"'
  grep -qx 'rows 1' "$T/$CASE/run.out" && grep -qx 'health 1' "$T/$CASE/run.out" && grep -q '^views.py: rows: line 10 of the card lines: field visible: 5 is not of its type' "$T/$CASE/run.out" \
    && grep -q '^views.py: health: line 10 of the card lines: field visible: 5' "$T/$CASE/run.out" \
    || fail "a fix line whose visible is a number did not stop the rows and health's lines, naming the line and the field: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: stdb_rpc -m views does not reach the daemon's module views (it asks state, or a python3 is started), or
# the daemon's answer is not the bytes of the view run on its own and of its bash form; the view day is asked of the
# daemon, which has not the caller's TZ.
t_pyviewsdaemon() {
  shaccel_host || return 0
  local d=$T/$CASE pid out
  mkdir -p "$d/st" && mkfifo "$d/ready" || fail "the fixture could not be made"
  printf '%s\n' '{"card":"c1","issue":5,"step":"build","time":"2026-11-01T06:00:00Z","repo":"r","model":"m","usage":{"output":1.50}}' \
    '{"card":"c1","issue":5,"step":"blocked","time":"2026-11-01T04:00:00Z","repo":"r","spent":{"step":"fix","judge":{"sec":1,"model":"j"}}}' \
    '{"card":"c2","issue":5,"step":"build","time":"2026-11-01T06:00:00Z","repo":"other"}' > "$d/lines"
  PYTHONPATH="$SRC" python3 -S -m pylib.daemon "$d/sock" > "$d/ready" 2> "$d/daemon.err" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the daemon did not start: $(cat "$d/daemon.err")"; }
  # shellcheck disable=SC2016 # the script is run by bash -c, with its own args
  shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" CONVEYOR_PY_VERIFY=1 TZ=EST5 bash -c '. "$1"; [ "$(type -t stdb_rpc)" = builtin ] || exit 99
    HERE=$2 STATE=$3/st/cards.jsonl D=$3
    eval "$(sed -n "/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p; /^SPENTSTEPS=/,/^  | ., /p; /^pyview() {/,/^}/p; /^viewjq() {/,/^}/p" "$2/lib/records.sh")"
    python3() { echo "python3 ${*:4}" >> "$D/calls"; command python3 "$@"; } # the args after -S -c "$PYMOD"
    for v in steps "issue r" "day r 1793534400"; do
      # shellcheck disable=SC2086 # the view and its args, one word each
      pyview $v < "$3/lines"; echo "$v=$?"
    done' _ "$SRC/tools/sh-accel/load.sh" "$SRC" "$d" > "$d/out" 2>&1
  kill "$pid"; wait "$pid" 2> /dev/null
  [ "$(cat "$d/calls" 2>/dev/null)" = 'python3 pylib.views day r 1793534400' ] \
    || fail "a view other than day started a python3 with the daemon's socket set, or day was asked of the daemon: $(cat "$d/calls" 2>/dev/null; head -c 800 "$d/out")"
  out=$(PYTHONPATH="$SRC" python3 -S -m pylib.views steps < "$d/lines")
  grep -qxF "$out" "$d/out" && [ "$(grep -c '=0$' "$d/out")" = 3 ] && ! grep -q 'CONVEYOR_PY_VERIFY' "$d/out" \
    || fail "the daemon's views are not the bytes of the view on its own and of its bash form: $(head -c 800 "$d/out")"
  grep -q Traceback "$d/daemon.err" && fail "the daemon wrote a traceback: $(head -c 600 "$d/daemon.err")"
  return 0
}
