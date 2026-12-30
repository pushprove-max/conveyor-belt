#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a command run with the checkout's Git directory kept as it found it (fullgitrun(), lib/gitkeep.sh),
# as a rerun alone runs on a box (hosttests(), lib/suitehost.sh), and the input a stop leaves of a box's run (hostin()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# A live poll sent unchanged output and logs again. Inspect the actual archives because the
# final files alone cannot show what crossed the connection. Advance the box at each poll.
t_hostpolldelta() {
  local b=$T/$CASE/box w=$T/$CASE/wt
  setup '[]'
  mkdir -p "$b/wt" || fail "cannot make the box checkout"
  tune '.test.full = "true" | .test.passEnv = []'
  # shellcheck disable=SC2016 # expanded by fx_in
  B=$b W=$w fx_in '. "$HERE/lib/suitehost.sh" || exit 9
    SH_KIND=ssh SH_STEP=run SH_D="D=$(hostq "$B")"
    hostssh() {
      if [ "${3:-}" = detach ]; then
        echo $$ > "$B/wt.pid"
        echo start > "$B/wt.test"
        echo one > "$B/wt.testlog/first"
        touch -t 200001010000 "$B/wt.test" "$B/wt.testlog/first"
        return
      fi
      if [ ! -d "$B/in" ]; then bash -c "$1"; return; fi
      local n=1
      while [ -e "$B/$n.tar" ]; do n=$((n + 1)); done
      case $n in
        2) echo two > "$B/wt.testlog/second log"
           touch -t 200001010003 "$B/wt.testlog/second log" ;;
        5) echo done >> "$B/wt.test"; echo 0 > "$B/wt.rc" ;;
      esac
      # Two minutes per poll. Lose the second reply after the box made its archive.
      bash -c "sleep() { :; }; touch() { command touch -t $(printf 2000010100%02d "$((2*n))") \"\$@\"; }; $1" > "$B/$n.tar" || return 1
      [ "$n" != 2 ] && cat "$B/$n.tar"
    }
    hosttests "$W" test.full'
  [ "$RC" = 0 ] && [ "$(cat "$w.test")" = $'start\ndone' ] && [ "$(cat "$w.testlog/first")" = one ] &&
    [ "$(cat "$w.testlog/second log")" = two ] || fail "incomplete result from the box: $(cat "$T/$CASE/run.out")"
  [ "$(tar -tf "$b/3.tar")" = "wt.testlog/second log" ] || fail "the retry sent $(tar -tf "$b/3.tar")"
  [ -s "$b/4.tar" ] && [ -z "$(tar -tf "$b/4.tar")" ] || fail "the idle poll sent unchanged files"
}

# Bug caught: a rerun on a box past testTimeout is ended by a TERM to its process group (HOSTKILL, lib/suitehost.sh),
# and fullgitrun() (lib/gitkeep.sh) removed its Git directory archive only after the command returned, so the archive
# stayed in the box's temp folder. The real hosttests() runs a rerun alone on a box over ssh: ssh is stubbed to run the
# script here, with the box's own temp folder, and the box's `sleep` waits, its first time (the first poll), until the
# command has started (its archive made: the FIFO up), then returns at once. testTimeout is 1 s: a watchdog case, as the
# time limit is the path under test. The case waits on the FIFO done, held open by every process of the run, so it
# reads the temp folder only once the last of them has ended.
t_fullgitrunterm() {
  local b=$T/$CASE/box
  setup '[]'
  mkdir -p "$b/bin" "$b/tmp" "$b/d" "$T/$CASE/wt" && mkfifo "$b/up" "$b/hold" "$b/done" && : > "$T/$CASE/wt.rerun" \
    && git init -q "$b/d/wt" && git -C "$b/d/wt" commit -q --allow-empty -m box || fail "the box's folders could not be made"
  printf '%s\n' '#!/usr/bin/env bash' "export TMPDIR=$(printf %q "$b/tmp")" 'eval "${@: -1}"' > "$b/bin/ssh"
  printf '%s\n' '#!/usr/bin/env bash' "B=$(printf %q "$b")" '[ -e "$B/slept" ] || { read -r _ < "$B/up"; : > "$B/slept"; }' > "$b/bin/sleep"
  chmod +x "$b/bin/ssh" "$b/bin/sleep" || fail "the ssh and sleep stubs could not be made"
  tune --arg c "echo up > $(printf %q "$b/up"); read -r _ < $(printf %q "$b/hold")" '.test.full = $c | .test.passEnv = []'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  B=$b W=$T/$CASE/wt fx_in '. "$HERE/lib/suitehost.sh" || exit 3; SH_KIND=ssh SH_TARGET=box SH_NAME=box SH_STEP=run SH_D="D=$(hostq "$B/d")" HOSTPOLL=0 TEST_TIMEOUT=1 PATH=$B/bin:$PATH
    cat "$B/done" > /dev/null & r=$!
    hosttests "$W" test.full alone 3> "$B/done"; echo "rc=$?"; wait "$r"'
  [ "$(cat "$T/$CASE/run.out")" = rc=124 ] && [ -e "$b/slept" ] && grep -qF 'ran past its time limit' "$T/$CASE/wt.test" \
    || fail "the rerun on the box did not start and then stop past testTimeout (want rc=124): $(cat "$T/$CASE/run.out" "$T/$CASE/wt.test" 2>&1)"
  [ -z "$(ls -A "$b/tmp")" ] || fail "the rerun stopped on the box past testTimeout (HOSTKILL) left its Git directory archive in the box's temp folder: $(ls -A "$b/tmp")"
}
# Bug caught (self-heals list h336e70a3b390, h2b1465839919): `release-run stop` during `devbox upload` ended hostin()
# (lib/suitehost.sh) by relreap()'s TERM (commands/release-prep.sh) before it removed its copy of the input here, so
# the bundle, setup script or archive stayed in this machine's temp folder. The shared stand-in devbox
# (helpers/suitehost.sh) runs exec's script here, and its upload names the file it was given on its FIFO devbox-uphold,
# then waits there until it is ended. The case reads that FIFO, ends the run's processes with the real relreap(), and the
# temp folder must then be empty.
t_hostinstop() {
  local b=$T/$CASE/box f
  setup '[]'
  mkdir -p "$b" "$b/tmp" "$STUB/box" && mkfifo "$STUB/devbox-uphold" || fail "the box's folders could not be made"
  # stub: the shared stand-in devbox, a hand-made box that holds its upload
  printf '%s\n' "$DEVBOX" > "$STUB/devbox" && chmod +x "$STUB/devbox" || fail "the devbox stub could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  B=$b fx_in 'eval "$(sed -n "/^relprocs() {/,/^}/p; /^relreap() {/,/^}/p" "$HERE/commands/release-prep.sh")"; . "$HERE/lib/suitehost.sh" || exit 3
    SH_KIND=devbox SH_BOX=hand-made SH_NAME=box SH_D="D=$(hostq "$B/d")" PATH=$STUB:$PATH; export TMPDIR=$B/tmp
    hostin "cat > /dev/null" <<<bundle & p=$!
    read -r f < "$STUB/devbox-uphold"; relreap "$p" "none-$p"; wait "$p"; echo "file=$f"'
  f=$(sed -n 's/^file=//p' "$T/$CASE/run.out")
  [[ $f == "$b/tmp/"* ]] || fail "devbox upload was not given a file of the temp folder $b/tmp: $(cat "$T/$CASE/run.out")"
  [ -z "$(ls -A "$b/tmp")" ] || fail "hostin() ended by relreap() during devbox upload left its input file in the temp folder: $(ls -A "$b/tmp")"
}

# Bug (#4538): HOSTRUN masked a remote suite's live output through plain awk (mawk on Ubuntu), which buffered 4096 bytes
# so wt.test held no `-- ok` line while the suite waited after finishing its first file. Runs hosttests() with a
# test.passEnv value set so HOSTRUN takes the masked pipe branch.
t_hostmasklive() {
  local b=$T/$CASE/box w=$T/$CASE/wt secret='s3cr3tvalue'
  setup '[]'
  mkdir -p "$b/d/wt" "$b/tmp" && mkfifo "$b/hold" && exec 4<>"$b/hold" || fail "cannot make the box fixture"
  tune --arg c "echo '== a.test.sh'; echo '-- ok a.test.sh $secret'; read -r _ < $(printf %q "$b/hold")" \
    '.test.full = $c | .test.passEnv = ["MY_SECRET"]'
  # shellcheck disable=SC2016 # expanded by fx_in
  B=$b W=$w TMPDIR=$b/tmp MY_SECRET=$secret fx_in '. "$HERE/tests/wait.sh" && . "$HERE/lib/suitehost.sh" || exit 9
    SH_KIND=ssh SH_NAME=box SH_STEP=run SH_D="D=$(hostq "$B/d")" HOSTPOLL=10
    polled=0
    hostssh() {
      if [ "$polled" = 0 ] && [ -d "$B/d/in" ] && [ -s "$B/d/wt.pid" ]; then
        polled=1
        local seen=0
        # Bounded wait on the live wt.test file written by the background HOSTRUN pipe before releasing hold.
        WAIT_CEILING=5 wait_until "grep -qxF -- \"-- ok a.test.sh ***\" \"$B/d/wt.test\" 2>/dev/null" 2>/dev/null && seen=1
        echo "$seen" > "$B/seen"
        echo go >&4
      fi
      bash -c "$1"
    }
    hosttests "$W" test.full'
  exec 4>&-
  [ "$RC" = 0 ] && [ "$(cat "$b/seen" 2>/dev/null)" = 1 ] \
    && grep -qxF -- '-- ok a.test.sh ***' "$w.test" && ! grep -qF "$secret" "$w.test" \
    || fail "HOSTRUN did not flush masked '-- ok a.test.sh ***' before hold was released (rc=$RC seen=$(cat "$b/seen" 2>/dev/null)): $(cat "$w.test" "$T/$CASE/run.out" 2>&1)"
}
