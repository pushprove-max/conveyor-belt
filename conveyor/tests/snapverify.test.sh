#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: `conveyor.sh snapshot` builds with pylib.snapshot (snapbuild(), commands/snapshot.sh), through the
# daemon when one runs; it builds once, with no bash form to hold it against.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=helpers/shaccel.sh
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# snapvshim <bin>: a python3 in <bin> that logs each run of the snapshot's build (the module pylib.snapshot.__main__)
# to <bin>/calls, and passes that build's JSON through the jq filter in <bin>/filter when the file is not empty; it
# runs the real python3 for all else.
snapvshim() {
  mkdir -p "$1" && : > "$1/filter" || fail "the shim's folder was not made"
  cat > "$1/python3" <<EOF || fail "the python3 shim was not made"
#!/usr/bin/env bash
for a in "\$@"; do
  [ "\$a" = pylib.snapshot.__main__ ] || continue
  echo call >> $(printf '%q' "$1/calls")
  [ -s $(printf '%q' "$1/filter") ] || exec $(printf '%q' "$(type -P python3)") "\$@"
  set -o pipefail; $(printf '%q' "$(type -P python3)") "\$@" | $(printf '%q' "$(type -P jq)") -c -f $(printf '%q' "$1/filter"); exit
done
exec $(printf '%q' "$(type -P python3)") "\$@"
EOF
  chmod +x "$1/python3" || fail "the python3 shim was not made runnable"
}

# Bugs caught: with a control record cut short, pylib.snapshot skipped adopt for an empty issue list and kept the list
# (health.cycles and before, needsYou's lists [] in place of null), or the health reason named the snapshot's own copy
# of the record, gone once the build ended, in place of the live control.json. And the build put the clock in place
# of the caller's CONVEYOR_NOW (health.time, the clock it gives, was not 1000000000's).
t_snapverifysame() {
  local out
  setup "[]"
  echo '{"mode": ' > "$ST/control.json"
  out=$(CONVEYOR_NOW=1000000000 loop snapshot --fresh 2> "$T/$CASE/err") \
    || fail "with a control record cut short, the snapshot failed: $(head -c 1500 "$T/$CASE/err")"
  [ "$(jq -r .health.time <<<"$out")" = 2001-09-09T01:46:40Z ] \
    || fail "the snapshot did not build at the caller's CONVEYOR_NOW=1000000000: health.time $(jq -r .health.time <<<"$out")"
  [ "$(jq -c '[.testSkip, .health.cycles, .health.before, .needsYou.before]' <<<"$out")" = '[null,null,null,null]' ] \
    || fail "with a control record cut short, testSkip and the issue lists are not null: $(jq -c '[.testSkip, .health.cycles, .health.before, .needsYou.before]' <<<"$out")"
  [ "$(jq -r .health.reason <<<"$out")" = "$ST/control.json is not a whole control record; nothing is picked while it stands" ] \
    || fail "the health reason does not name the live control record $ST/control.json: $(jq -r .health.reason <<<"$out")"
}

# Bugs caught: the snapshot is not the one pylib.snapshot built, or it is built more than once; or an environment left
# with CONVEYOR_PY_VERIFY=1 (the bash comparison it once asked for is gone) still builds a second time or fails: the
# build is the one pylib.snapshot made, once, and is printed and kept.
t_snapverifydiff() {
  local bin=$T/$CASE/bin out
  setup "[]"; snapvshim "$bin"
  echo '. + {shim: true}' > "$bin/filter"
  out=$(CONVEYOR_PY_VERIFY=1 PATH=$bin:$PATH loop snapshot --fresh 2> "$T/$CASE/err") \
    || fail "the snapshot with CONVEYOR_PY_VERIFY=1 left in the environment failed: $(head -c 1500 "$T/$CASE/err")"
  [ "$(jq -c .shim <<<"$out")" = true ] && [ "$(grep -c call "$bin/calls")" = 1 ] \
    || fail "the snapshot with CONVEYOR_PY_VERIFY=1 is not the one pylib.snapshot built, once: $(jq -c .shim <<<"$out"), $(cat "$bin/calls" 2>&1)"
  [ "$(jq -c .shim "$ST/snapshot.json")" = true ] || fail "the snapshot kept is not pylib.snapshot's build: $(head -c 300 "$ST/snapshot.json")"
}

# Bugs caught: with a daemon on CONVEYOR_STDB_SOCK, the snapshot starts a python3 of its own in place of asking the
# daemon's module snapshot, or the daemon's build (with none of the caller's environment or working folder) fails;
# with the daemon gone and its socket file left (a daemon killed, which removes nothing), the snapshot fails in place
# of running its own.
# The daemon is a real process: what is checked is that the build crosses its socket, which no direct call shows.
t_snapverifydaemon() {
  shaccel_host || return 0
  local d=$T/$CASE bin=$T/$CASE/bin pid out rc
  setup "[]"; snapvshim "$bin"; mkfifo "$d/ready" || fail "the fifo was not made"
  PYTHONPATH="$SRC" python3 -S -m pylib.daemon "$d/sock" > "$d/ready" 2> "$d/daemon.err" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the daemon did not start: $(cat "$d/daemon.err")"; }
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" BASH_ENV="$SRC/tools/sh-accel/load.sh" CONVEYOR_STDB_SOCK="$d/sock" \
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards PATH=$bin:$PATH bash "$SRC/conveyor.sh" snapshot --fresh 2> "$d/err"); rc=$?
  kill -KILL "$pid"; wait "$pid" 2> /dev/null
  [ "$rc" = 0 ] && [ ! -e "$bin/calls" ] && jq -e .health > /dev/null <<<"$out" \
    || fail "with a daemon running, the snapshot did not ask it, or its build failed: exit $rc, $(cat "$bin/calls" 2>&1), $(head -c 1500 "$d/err") $(head -c 300 "$d/daemon.err")"
  grep -q Traceback "$d/daemon.err" && fail "the daemon wrote a traceback: $(head -c 600 "$d/daemon.err")"
  # Bug it catches too: the daemon's build not asked for its stage times (times=1), so its line in snapshot.json.times
  # has none of the Python build's stages.
  jq -se 'last | .s | has("rows") and has("write")' "$ST/snapshot.json.times" > /dev/null \
    || fail "the daemon's build gave no Python stage times to snapshot.json.times: $(tail -n 1 "$ST/snapshot.json.times" 2>&1)"
  [ -S "$d/sock" ] || fail "the killed daemon's socket file $d/sock is not left, so the fallback below is not from a stale socket"
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" BASH_ENV="$SRC/tools/sh-accel/load.sh" CONVEYOR_STDB_SOCK="$d/sock" \
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards PATH=$bin:$PATH bash "$SRC/conveyor.sh" snapshot --fresh 2> "$d/err") \
    && [ "$(grep -c call "$bin/calls" 2>&1)" = 1 ] && jq -e .health > /dev/null <<<"$out" \
    || fail "with the daemon on CONVEYOR_STDB_SOCK gone, the snapshot did not run pylib.snapshot once in a python3 of its own: $(cat "$bin/calls" 2>&1), $(head -c 1500 "$d/err")"
}
