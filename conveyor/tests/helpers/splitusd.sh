# SPDX-License-Identifier: Apache-2.0
# Case helpers of the dollar totals of an issue and its parts: each file that uses one sources this file.

# Card lines for usdparts(), from a jq program: row() is a line of this repo, split() and picked() are made from it.
usdrows() { # <jq program>
  jq -cn --arg repo "${R##*/}" 'def row($c; $n; $s; $x): {card: $c, issue: $n, step: $s, time: "2026-11-01T00:00:00Z",
      tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $repo} + $x;
    def split($n; $s; $filed; $cards; $x): row("c\($n)"; $n; $s; {result: "split", ($s): ({filed: $filed, cards: $cards, mode: "on", verdict: "split", why: "w"}
      + if $s == "split" then {hash: "h", size: {areas: 1, chars: 1, doneWhen: 1, files: 1}} else {files: 1, limit: 1} end)} + $x);
    def picked($c; $x): row($c; 0; "picked"; $x);
    '"$1"
}

# A flock in the case's bin folder that writes "blocked" on the pipe of the event race (ev_pipe, lib.sh) before a
# `flock 5` that has to wait. It keeps that write open until the event go. Then it closes the pipe, signals the event
# gap, and goes on to the lock only after a second go: between the two, nothing writes race, and the case can read it.
raceflock() {
  local bin=$T/$CASE/bin
  mkdir -p "$bin" || fail "the stand-in's folder could not be made"
  { printf '#!/usr/bin/env bash\nT=%q CASE=%q real=%q\ndeclare -gA EV_FD=()\n' "$T" "$CASE" "$(type -P flock)"
    declare -f p_devino p_fdis ev_pipe ev_open ev_signal ev_wait
    cat <<'EOF'
if [ "$*" = 5 ] && ! "$real" -n 5; then
  ev_pipe race && { echo blocked; ev_wait go; } > "$evp" && ev_signal gap && ev_wait go || exit
fi
exec "$real" "$@"
EOF
  } > "$bin/flock" && chmod +x "$bin/flock" || fail "the flock stand-in could not be written"
}

# Runs <commands> in the engine's shell with a python3 of its own for each call (into <case folder>/direct), then
# through the slot's daemon with python3 refused (into <case folder>/served), and fails when the two differ. A host
# with no daemon client (stdb_rpc: Linux with gcc) makes the first alone, which the case checks against literal values.
usdways() { # <commands>
  local d=$T/$CASE
  rm -f "$d/direct" "$d/served"
  fx_in 'ways() { '"$1"'
    }
    ( CONVEYOR_STDB_DIRECT=1; ways ) > "$T/$CASE/direct" 2>&1
    [ -n "${CONVEYOR_STDB_SOCK:-}" ] && type -t stdb_rpc > /dev/null || exit 0
    ( unset CONVEYOR_STDB_DIRECT; python3() { echo "python3 ran: $*" >> "$T/$CASE/python3"; return 97; }; ways ) > "$T/$CASE/served" 2>&1; :'
  [ "$RC" = 0 ] && [ -s "$d/direct" ] || fail "the direct run failed (exit $RC): $(cat "$d/run.out" "$d/direct")"
  ! type -t stdb_rpc > /dev/null || ! zyg_ok || [ -e "$d/served" ] || fail "the daemon was not asked, though this host has its client"
  [ ! -e "$d/served" ] || cmp -s "$d/direct" "$d/served" \
    || fail "the daemon's answers are not the direct ones: $(diff "$d/direct" "$d/served") $(cat "$d/python3" 2>&1)"
}

# The real daemon on <sock>, its first work_cost call after <skip> others held once that call's pack prices are in the price
# tables, until a second call waits at the price lock, or (with no lock) has put its own prices there. Prints "ready",
# then "held".
priceholdd() { # <sock> <skip>
  exec python3 -S - "$SRC" "$1" "$2" << 'PY'
import itertools
import sys
import threading
from types import SimpleNamespace

sys.path.insert(0, sys.argv[1])
from pylib import daemon, summaries
from pylib.snapshot import healthin

dash = healthin.dashboard(SimpleNamespace(code=sys.argv[1]))
pricing, work, turn = dash._pricing, dash.work_cost, threading.local()
use, lock, held, second = pricing.use_prices, summaries.PRICE_LOCK, threading.Event(), threading.Event()
calls, skip = itertools.count(), int(sys.argv[3])


class Turn:
    def __enter__(self):
        if held.is_set():
            second.set()
        return lock.__enter__()

    def __exit__(self, *x):
        return lock.__exit__(*x)


def counted(part):
    turn.hold = next(calls) >= skip
    return work(part)


def hold(prices):
    use(prices)
    if held.is_set():
        second.set()
        return
    if not getattr(turn, "hold", False):  # a skipped call, or a card the state module prices as it reads the records
        return
    held.set()
    print("held", file=sys.__stdout__, flush=True)
    if not second.wait(60):
        raise OSError("no second call came")


summaries.PRICE_LOCK, pricing.use_prices, dash.work_cost = Turn(), hold, counted
sys.exit(daemon.serve(sys.argv[2]))
PY
}

# Starts priceholdd on HOLDSOCK, beside the slot's Zygote socket (a path under <folder> can pass the 107 bytes of a
# socket's path): its pid in HOLDPID, its "held" on the FIFO <folder>/ev, which stays open to the case's end.
pricehold() { # <folder> [<skip>]
  local x=''
  HOLDSOCK=$CONVEYOR_ZYGOTE.hold; rm -f "$HOLDSOCK"
  mkfifo "$1/ev" && exec {HOLDEV}<> "$1/ev" || fail "the FIFO could not be made"
  priceholdd "$HOLDSOCK" "${2:-0}" > "$1/ev" 2> "$1/hold.err" & HOLDPID=$!
  read -r -t 60 -u "$HOLDEV" x
  [ "$x" = ready ] || { kill "$HOLDPID"; fail "the daemon did not start: $(cat "$1/hold.err")"; }
}

# Issue #5 with parts found each in its own way, each costing its own power of two: c5 1, the nested parts c7 2 and
# c8 4, the TACARDS alias w1 8, the pick pR that TACARDS no longer holds 16 and the archived pick pA 32, so 63 in all.
# A card of another repository costs 500.
usdissue() {
  local p
  mkdir -p "$ST/archive" "$ST/testactions"
  usdrows 'split(5; "split"; [7]; []; {}), split(7; "grown"; [8]; []; {})' >> "$ST/cards.jsonl"
  usdrows 'picked("pR"; {parent: 8, rootIssue: 5})' >> "$ST/retried.jsonl"
  usdrows 'picked("pA"; {parent: 7})' > "$ST/archive/ended.jsonl"
  echo '{"cards":[{"id":"e1","card":"k1","was":["w1"],"label":"Review follow-up of #8","parent":8}]}' > "$ST/testactions/cards.json"
  # shellcheck disable=SC2086 # each word is an argument
  for p in 'c5 5 build 1' 'c7 7 build 2' 'c8 8 build 4'; do usdline $p; done
  # shellcheck disable=SC2086 # each word is an argument
  for p in 'w1 0 build 8' 'pR 0 build 16' 'pA 0 build 32'; do usdline $p "$ST/retried.jsonl"; done
  USDREPO=other usdline x8 8 build 500
}

# Ends the daemon pricehold started, if it still runs, and closes its FIFO.
priceholdend() {
  kill "$HOLDPID" 2> /dev/null; wait "$HOLDPID" 2> /dev/null; exec {HOLDEV}<&-; rm -f "$HOLDSOCK"
}

# A stepswork call of 100000 output tokens at $10 a million, and a second call at $30 that overlaps it in the daemon
# (pricehold): the same steps, or [second], a command. The answers are in <case folder>/10 and <case folder>/30; run.out
# has "held" when the first was held as the second began.
usdoverlap() { # [second]
  SECOND=${1:-one 30}
  pricehold "$T/$CASE"
  fx_in 'export CONVEYOR_STDB_SOCK=$HOLDSOCK; unset CONVEYOR_STDB_DIRECT; python3() { return 97; }
    packget() { printf -v "$2" "{\"m\":{\"input\":1,\"output\":%s,\"cacheRead\":1}}" "$RATE"; }
    one() { RATE=$1; stepswork <<<"[{\"step\":\"build\",\"model\":\"m\",\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":100000}}]" > "$T/$CASE/$1"; }
    one 10 & read -r -t 60 x <> "$T/$CASE/ev"; echo "$x"; eval "$SECOND"; wait "$!"'
  priceholdend
}
