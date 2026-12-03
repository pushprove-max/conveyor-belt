#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: `conveyor.sh snapshot` builds with pylib.snapshot (snapbuild(), commands/snapshot.sh), through the
# daemon when one runs, and CONVEYOR_PY_VERIFY=1 holds that build against its bash form field for field.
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

# Bugs caught: under CONVEYOR_PY_VERIFY=1, a control record cut short made the two builds differ, so the snapshot failed:
# pylib.snapshot skipped adopt for an empty issue list and kept the list (health.cycles and before, needsYou's lists
# [] where bash has null), and the bash health reason named the snapshot's own copy of the record, gone once the
# build ended, in place of the live control.json that pylib.snapshot names. And verify mode put the clock in place of
# the caller's CONVEYOR_NOW (health.time, the clock it gives, was not 1000000000's).
t_snapverifysame() {
  local out
  setup "[]"
  echo '{"mode": ' > "$ST/control.json"
  out=$(CONVEYOR_NOW=1000000000 CONVEYOR_PY_VERIFY=1 loop snapshot --fresh 2> "$T/$CASE/err") \
    || fail "with a control record cut short, the two builds are not the same field for field: $(head -c 1500 "$T/$CASE/err")"
  [ "$(jq -r .health.time <<<"$out")" = 2001-09-09T01:46:40Z ] \
    || fail "verify mode did not build at the caller's CONVEYOR_NOW=1000000000: health.time $(jq -r .health.time <<<"$out")"
  [ "$(jq -c '[.testSkip, .health.cycles, .health.before, .needsYou.before]' <<<"$out")" = '[null,null,null,null]' ] \
    || fail "with a control record cut short, testSkip and the issue lists are not null: $(jq -c '[.testSkip, .health.cycles, .health.before, .needsYou.before]' <<<"$out")"
  [ "$(jq -r .health.reason <<<"$out")" = "$ST/control.json is not a whole control record; nothing is picked while it stands" ] \
    || fail "the health reason does not name the live control record $ST/control.json: $(jq -r .health.reason <<<"$out")"
}

# Bugs caught: the snapshot is still the bash build's with no CONVEYOR_PY_VERIFY (not pylib.snapshot's); verify mode
# fails on the live readings that differ within their limits (health.diskFreeKb by 1 GiB in KB, testSlots.used by 2),
# passes on them past those limits, or on a field one build has and the other not, or a value that differs; or its
# failure names no field, keeps the build, or is not the record's error (snapfailed).
t_snapverifydiff() {
  local bin=$T/$CASE/bin out rc head lc ts
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 2, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not made"
  setup "[]"; snapvshim "$bin"
  echo '. + {shim: true}' > "$bin/filter"
  out=$(PATH=$bin:$PATH loop snapshot --fresh) || fail "the snapshot with no CONVEYOR_PY_VERIFY failed"
  [ "$(jq -c .shim <<<"$out")" = true ] && [ "$(grep -c call "$bin/calls")" = 1 ] \
    || fail "the snapshot with no CONVEYOR_PY_VERIFY is not the one pylib.snapshot built, once: $(jq -c .shim <<<"$out"), $(cat "$bin/calls" 2>&1)"
  lc=$(jq -e '.landedCount | numbers' <<<"$out") && ts=$(jq -c .testSkip <<<"$out") || fail "the snapshot has no landedCount or testSkip: ${out:0:300}"
  # The bash build's free space is 500000000 KB (a df of that reading: an exported function, as macOS's p_path puts
  # Homebrew's df first on PATH), and pylib.snapshot's is set from it: the real one changes between the two builds.
  df() { printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted' 'x 900000000 400000000 500000000 45% /'; }; export -f df
  # At their limits, the live readings pass.
  echo '.health.diskFreeKb = 500000000 + 1048576 | .testSlots.used += 2' > "$bin/filter"
  out=$(CONVEYOR_PY_VERIFY=1 PATH=$bin:$PATH loop snapshot --fresh 2> "$T/$CASE/err") \
    || fail "verify failed with health.diskFreeKb 1048576 KB and testSlots.used 2 apart (within their limits): $(head -c 1500 "$T/$CASE/err")"
  [ "$(jq -c .testSlots <<<"$out")" = '{"used":2,"of":2}' ] || fail "verify did not print pylib.snapshot's build: $(jq -c .testSlots <<<"$out")"
  # One past each limit, a field only bash has and a value that differs: each is named, and the build is not kept.
  echo '.health.diskFreeKb = 500000000 + 1048577 | .testSlots.used += 3 | del(.testSkip) | .landedCount += 1' > "$bin/filter"
  CONVEYOR_PY_VERIFY=1 PATH=$bin:$PATH loop snapshot --fresh > /dev/null 2> "$T/$CASE/err"; rc=$?
  unset -f df
  head='conveyor: CONVEYOR_PY_VERIFY: the snapshot of pylib.snapshot is not its bash form'"'"'s in 4 field(s):'
  [ "$rc" = 3 ] && grep -qxF "$head" "$T/$CASE/err" && grep -qxF 'health.diskFreeKb: pylib.snapshot 501048577, bash 500000000' "$T/$CASE/err" \
    && grep -qxF "landedCount: pylib.snapshot $((lc + 1)), bash $lc" "$T/$CASE/err" && grep -qxF "testSkip: pylib.snapshot (none), bash $ts" "$T/$CASE/err" \
    && grep -qxF 'testSlots.used: pylib.snapshot 3, bash 0' "$T/$CASE/err" \
    || fail "verify with four fields apart did not exit 3 naming each: exit $rc, $(head -c 1500 "$T/$CASE/err")"
  [ "$(jq -c .error "$ST/snapshot.json.failed" 2>&1)" = "$(jq -cn --arg h "$head" '$h')" ] \
    || fail "the failure record's error is not verify's first line: $(cat "$ST/snapshot.json.failed" 2>&1)"
  [ "$(jq -c .testSlots "$ST/snapshot.json")" = '{"used":2,"of":2}' ] || fail "the build verify failed was kept: $(jq -c .testSlots "$ST/snapshot.json")"
}

# Bug caught: verify mode held builds that read an input at different times to each other, so an input that changed
# once between them (a card picked, GitHub's answers) failed the snapshot with 3 though each build was right. The
# builds' pause point copied (CONVEYOR_SNAP_HOOK, run as each build has copied the card records: pylib.snapshot's, the
# bash one's, pylib.snapshot's) writes, at its n-th run, line n of $f/late to the records.
t_snapverifylate() {
  local f=$T/$CASE out rc s
  setup "[]"
  printf '#!/bin/sh\necho "$1" >> %q\n[ "$1" = copied ] || exit 0\nsed -n "$(grep -cx copied %q)p" %q >> %q\n' "$f/points" "$f/points" "$f/late" "$ST/cards.jsonl" > "$f/hook" \
    && chmod +x "$f/hook" || fail "the hook was not written"
  # Two changes: c1 picked after the first copy and closed after the bash build's. The bash build has it on the belt
  # and neither pylib.snapshot build does, so the field is named, and the build fails with 3 and is not kept (a pass
  # is the bug: a field held to neither build).
  for s in picked closed; do
    jq -cn --arg s "$s" --arg t "$(date -u +%FT%TZ)" '{card:"c1",issue:1,step:$s,time:$t,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",title:"T1"}' \
      || fail "the record $s was not written"
  done > "$f/late"
  CONVEYOR_PY_VERIFY=1 CONVEYOR_SNAP_HOOK=$f/hook loop snapshot --fresh > /dev/null 2> "$f/err"; rc=$?
  [ "$rc" = 3 ] && grep -qxF 'belt.0.card: pylib.snapshot (none), bash "c1"' "$f/err" && [ ! -e "$ST/snapshot.json" ] \
    || fail "with c1 picked and closed during the builds, verify did not fail naming belt.0.card, or kept the build: exit $rc, $(head -c 1500 "$f/err")"
  # One change, c2 picked after the first copy: the bash build has the card as the second build has it, so the
  # snapshot passes, three copies in all, and the build printed has the card on the belt.
  : > "$f/points"
  jq -cn --arg t "$(date -u +%FT%TZ)" '{card:"c2",issue:2,step:"picked",time:$t,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",title:"T2"}' > "$f/late" \
    || fail "the record of c2 was not written"
  out=$(CONVEYOR_PY_VERIFY=1 CONVEYOR_SNAP_HOOK=$f/hook loop snapshot --fresh 2> "$f/err"); rc=$?
  [ "$rc" = 0 ] && [ "$(grep -cx copied "$f/points")" = 3 ] \
    || fail "with a card picked after the first build's copy of the records, verify did not pass on three builds: exit $rc, copied $(grep -cx copied "$f/points") times, $(head -c 1500 "$f/err")"
  [ "$(jq -c '.belt | map(.card)' <<<"$out")" = '["c2"]' ] || fail "the verified build has not the card picked during it on the belt: $(jq -c .belt <<<"$out")"
}

# Bugs caught: with a daemon on CONVEYOR_STDB_SOCK, the snapshot starts a python3 of its own in place of asking the
# daemon's module snapshot, or the daemon's build (with none of the caller's environment or working folder) is not the
# bash build field for field; with the daemon gone and its socket file left (a daemon killed, which removes nothing),
# the snapshot fails in place of running its own.
# The daemon is a real process: what is checked is that the build crosses its socket, which no direct call shows.
t_snapverifydaemon() {
  shaccel_host || return 0
  local d=$T/$CASE bin=$T/$CASE/bin pid out rc
  setup "[]"; snapvshim "$bin"; mkfifo "$d/ready" || fail "the fifo was not made"
  PYTHONPATH="$SRC" python3 -S -m pylib.daemon "$d/sock" > "$d/ready" 2> "$d/daemon.err" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the daemon did not start: $(cat "$d/daemon.err")"; }
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" BASH_ENV="$SRC/tools/sh-accel/load.sh" CONVEYOR_STDB_SOCK="$d/sock" \
    CONVEYOR_PY_VERIFY=1 CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards PATH=$bin:$PATH bash "$SRC/conveyor.sh" snapshot --fresh 2> "$d/err"); rc=$?
  kill -KILL "$pid"; wait "$pid" 2> /dev/null
  [ "$rc" = 0 ] && [ ! -e "$bin/calls" ] && jq -e .health > /dev/null <<<"$out" \
    || fail "with a daemon running, the snapshot did not ask it, or its build is not the bash one: exit $rc, $(cat "$bin/calls" 2>&1), $(head -c 1500 "$d/err") $(head -c 300 "$d/daemon.err")"
  grep -q Traceback "$d/daemon.err" && fail "the daemon wrote a traceback: $(head -c 600 "$d/daemon.err")"
  [ -S "$d/sock" ] || fail "the killed daemon's socket file $d/sock is not left, so the fallback below is not from a stale socket"
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" BASH_ENV="$SRC/tools/sh-accel/load.sh" CONVEYOR_STDB_SOCK="$d/sock" \
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards PATH=$bin:$PATH bash "$SRC/conveyor.sh" snapshot --fresh 2> "$d/err") \
    && [ "$(grep -c call "$bin/calls" 2>&1)" = 1 ] && jq -e .health > /dev/null <<<"$out" \
    || fail "with the daemon on CONVEYOR_STDB_SOCK gone, the snapshot did not run pylib.snapshot once in a python3 of its own: $(cat "$bin/calls" 2>&1), $(head -c 1500 "$d/err")"
}
