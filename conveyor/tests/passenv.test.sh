#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the pack's test.passEnv, the values of this machine's environment a release suite on a box over ssh or a
# devbox is given (lib/suitehost.sh, hosttests()). Its own file, to keep the suitehost case file under the 600 lines a
# case file may have. The stand-in ssh and devbox are that file's (boxsetup, devboxsetup), and the release fixture is
# releaseboard.test.sh's runsetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# The suite's body for the run cases: it notes the values it was given in $STUB/box-env (outside the box's home), and
# prints them in its output and in a file of its log folder, as a suite that logs its environment would.
PASSSUITE='printf "%s|%s|%s\n" "$PASS_SECRET" "$PASS_LONG" "${PASS_UNSET-unset}" > "$STUB/box-env"; mkdir -p "$CONVEYOR_TEST_LOG/cases/ok" && touch "$CONVEYOR_TEST_LOG/cases/ok/alpha" "$CONVEYOR_TEST_LOG/cases/ok/beta"
printf "secret %s long %s\n" "$PASS_SECRET" "$PASS_LONG" | tee "$CONVEYOR_TEST_LOG/env.log"; printf "TESTRUN files=2\n-- ok t/a.test.sh\n-- ok t/b.test.sh\n"'
# The values: odd characters (quotes, $, a space), and a second value that holds the first, so a mask of the shorter
# first would leave the rest of the longer one.
# shellcheck disable=SC2089 # the quotes are the value's own, data the box is sent, never split into words
PASS_A=$'q7\'s "box" $X'
PASS_B="pre-${PASS_A}-post"

# Bug (#1948): a box's suite could be given no value of this machine but Conveyor's own. The field takes an array of
# names matching ^[A-Z_][A-Z0-9_]*$ only; every other shape is refused by the pack's check with an error naming the item.
t_passenvfield() {
  local d=$T/$CASE v out want i
  mkdir -p "$d" || fail "the fixture could not be made"
  # Each refused value, then the item its error must name.
  local bad=('["lower"]' '.test.passEnv[0]' '["GOOD_1", "1A"]' '.test.passEnv[1]' '["A B"]' '.test.passEnv[0]' '["AB\n"]' '.test.passEnv[0]'
    '[""]' '.test.passEnv[0]' '["A", 3]' '.test.passEnv[1]: number, not string' '"PASS_A"' '.test.passEnv: string, not array' '[{"name": "A"}]' '.test.passEnv[0]: object')
  for ((i = 0; i < ${#bad[@]}; i += 2)); do
    v=${bad[i]} want=${bad[i + 1]}
    jq --argjson v "$v" '.test.passEnv = $v' "$SRC/lib/test-pack.json" > "$d/p.json" || fail "the fixture could not be made: $v"
    out=$(bash "$SRC/lib/pack.sh" check "$d/p.json" 2>&1) && fail "the pack check accepted test.passEnv $v: $out"
    grep -qF -- "$want" <<<"$out" || fail "the pack check of test.passEnv $v did not name $want: $out"
  done
  jq '.test.passEnv = ["A_B", "_X9"]' "$SRC/lib/test-pack.json" > "$d/p.json" && out=$(bash "$SRC/lib/pack.sh" get test.passEnv "$d/p.json" 2>&1) \
    && [ "$out" = '["A_B","_X9"]' ] || fail "the pack check refused, or get misread, test.passEnv [\"A_B\", \"_X9\"]: $out"
  out=$(bash "$SRC/lib/pack.sh" get test.passEnv "$SRC/lib/test-pack.json" 2>&1) && [ "$out" = '[]' ] || fail "a pack with no test.passEnv did not read as []: $out"
}
# Bugs: a value came back from the box in the run's output or log folder; a value that holds another was left partly
# shown, as the shorter was hidden first; a value of two lines was not hidden; an empty value hid every line; a name
# not set here hid something; a file with no value was rewritten; with no names, anything was changed. A function
# call: only hostmask() (HOSTMASK, also the box's mask) is under test.
t_passenvmask() {
  local d=$T/$CASE/got out
  mkdir -p "$d/wt.testlog/sub" && printf 'a %s b\nx %s y\n' "$PASS_B" "$PASS_A" > "$d/wt.test" && printf 'one first-line two\nsecond-line\n' > "$d/wt.testlog/sub/f" \
    && printf 'nothing here\n' > "$d/wt.testlog/clean" && touch -t 202601010000 "$d/wt.testlog/clean" && cp -R "$d" "$T/$CASE/was" || fail "the fixture could not be made"
  # shellcheck disable=SC2034 # SH_PASS is suitehost.sh's, read by hostmask()
  out=$( (REPO=main; . "$SRC/lib/suitehost.sh" && SH_PASS='' && hostmask "$d" && diff -r "$T/$CASE/was" "$d") 2>&1) || fail "hostmask with no names changed the files: $out"
  # shellcheck disable=SC2034,SC2090 # SH_PASS is suitehost.sh's, read by hostmask(); the quotes are PASS_A's own
  out=$( (REPO=main; . "$SRC/lib/suitehost.sh" && export PASS_A PASS_B C=$'first-line\nsecond-line' E='' && unset U && SH_PASS='PASS_A PASS_B C E U' && hostmask "$d") 2>&1) \
    || fail "hostmask failed: $out"
  [ "$(cat "$d/wt.test")" = $'a *** b\nx *** y' ] || fail "the output with $PASS_B and $PASS_A was not masked whole: $(cat "$d/wt.test")"
  [ "$(cat "$d/wt.testlog/sub/f")" = $'one *** two\n***' ] || fail "a log file holding each line of a two-line value was not masked: $(cat "$d/wt.testlog/sub/f")"
  [ "$(cat "$d/wt.testlog/clean")" = 'nothing here' ] && [ -z "$(find "$d/wt.testlog/clean" -newer "$T/$CASE/was/wt.test")" ] \
    || fail "a log file with no value (and an empty value E) was changed or rewritten: $(cat "$d/wt.testlog/clean")"
  [ -z "$(find "$d" -name '*.conveyor-mask')" ] || fail "hostmask left a work file: $(find "$d" -name '*.conveyor-mask')"
}
# Bug (#1948): the box's copy of a log file in which the mask hid nothing read the live file a second time (cp), so a
# value the suite logged between the two reads went unmasked into wt.testlog, where a stop, which skips the copy at the
# end, left it. The box's awk (first on its PATH) adds a value to the suite's log right after the mask read it clean;
# the copy holds what the mask read, and no value. HOSTRUN is run as the box runs it, in the run's folder's checkout.
t_passenvlograce() {
  local d=$T/$CASE/run a out
  a=$(command -v awk) && mkdir -p "$d/wt" "$d/wt.testlog" "$T/$CASE/bin" || fail "the fixture could not be made"
  printf '%s\n' '#!/usr/bin/env bash' "$(printf %q "$a")"' "$@"; r=$?; f=${*: -1}' \
    'case $f in */conveyor-log.*/env.log) [ -e "$RACE" ] && /bin/rm -f "$RACE" && printf "secret %s\n" "$PASS_SECRET" >> "$f" ;; esac; exit $r' \
    > "$T/$CASE/bin/awk" && chmod +x "$T/$CASE/bin/awk" || fail "the fixture could not be made"
  # shellcheck disable=SC2034,SC2090 # REPO is suitehost.sh's, read as it is sourced; the quotes are PASS_A's own, data the suite is given
  out=$( (REPO=main; . "$SRC/lib/suitehost.sh" && cd "$d/wt" && export PASS_SECRET=$PASS_A RACE=$T/$CASE/race PATH="$T/$CASE/bin:$PATH" \
    && umask 022 && bash -c "$HOSTRUN" _ 'printf "clean line\n" > "$CONVEYOR_TEST_LOG/env.log"; chmod 600 "$CONVEYOR_TEST_LOG/env.log"; : > "$RACE"' 600 box PASS_SECRET "$HOSTMASK") 2>&1) \
    || fail "the run failed: $out $(cat "$d/wt.test" 2>&1)"
  # Bug (review of this fix): the copy took the run's umask 022, so the suite's mode 0600 log became a 0644 copy that
  # other users of the box could read.
  [ "$(ls -l "$d/wt.testlog/env.log" 2>&1 | cut -c1-10)" = -rw------- ] \
    || fail "the copy of a mode 0600 suite log, run under umask 022, can be read by other users: $(ls -l "$d/wt.testlog/env.log" 2>&1)"
  [ "$(cat "$d/wt.rc" 2>&1)" = 0 ] && [ -e "$d/wt.logdir" ] && [ ! -e "$T/$CASE/race" ] \
    || fail "the suite did not pass, or the stand-in awk added no value after the mask read the log, so the check below reads nothing: $(cat "$d/wt.rc" "$d/wt.test" 2>&1)"
  [ "$(cat "$d/wt.testlog/env.log" 2>&1)" = 'clean line' ] && [ -z "$(passleft "$d")" ] \
    || fail "a value the suite logged after the mask read the log clean was copied unmasked into the run's folder: $(passleft "$d"); $(cat "$d/wt.testlog/env.log" 2>&1)"
}
# passrun: main's pack (the fixture's, not tracked) names PASS_SECRET, PASS_LONG and PASS_UNSET in test.passEnv.
passrun() {
  tune '.test.passEnv = ["PASS_SECRET", "PASS_LONG", "PASS_UNSET"]' && [ -z "$(git -C "$R" status --porcelain)" ] || fail "the fixture could not be made"
}
# passprep: release-run prep 1.1.0 with PASS_SECRET and PASS_LONG set here and PASS_UNSET not set; fails the case when
# it does not start the run.
passprep() {
  local out
  # shellcheck disable=SC2090 # the quotes are the values' own, data the box is sent
  out=$(PASS_SECRET=$PASS_A PASS_LONG=$PASS_B; export PASS_SECRET PASS_LONG; unset PASS_UNSET; loop release-run prep 1.1.0 2>&1) || fail "release-run prep did not start the run: $out"
}
# passleft <path>...: the files under each <path> that hold PASS_A, whole or as one of the parts on each side of its
# apostrophe. Bug: hostq() writes an apostrophe as '\'', so a value sent in a quoted argument holds no PASS_A whole.
passleft() {
  grep -rlF -e "$PASS_A" -e "${PASS_A#*\'}" -e "pre-${PASS_A%%\'*}" "$@"
}
# passcheck <via>: the suite on the box had both values and not the unset name; neither value is in any file of the
# box's home (the run's folder, its output and log folder) or one its rm removed anywhere ($STUB/removed, passdevssh), in
# the output and log folder copied back here or the run's files here, or in an argument of <via> (ssh or devbox); the
# copies came back masked; the suite's private log folder there (wt.logdir) is gone.
passcheck() {
  local c=$T/$CASE/cards/release l
  [ -s "$STUB/$1-args" ] || fail "the stand-in $1 noted no arguments, so none can be checked"
  [ "$(cat "$STUB/box-env" 2>&1)" = "$PASS_A|$PASS_B|unset" ] || fail "the suite on the box did not get PASS_SECRET and PASS_LONG, or got PASS_UNSET: $(cat "$STUB/box-env" 2>&1)"
  mkdir -p "$STUB/removed" || fail "the fixture could not be made"
  [ -z "$(passleft "$STUB/box" "$STUB/removed" "$c" "$STUB/$1-args")" ] \
    || fail "a value was left in a file of the box, one removed there, a copy here or an argument of $1: $(passleft "$STUB/box" "$STUB/removed" "$c" "$STUB/$1-args")"
  l=$(cat "$BOX/wt.logdir" 2>&1) && [ -n "$l" ] && [ ! -e "$l" ] || fail "the suite's private log folder there was not named in wt.logdir, or was left: $l"
  grep -qx 'secret \*\*\* long \*\*\*' "$BOX/wt.test" && grep -qx 'secret \*\*\* long \*\*\*' "$BOX/wt.testlog/env.log" \
    || fail "the box's output or log file was not masked: $(cat "$BOX/wt.test" "$BOX/wt.testlog/env.log" 2>&1)"
  grep -qx 'secret \*\*\* long \*\*\*' "$c/wt.test" && grep -qx 'secret \*\*\* long \*\*\*' "$c/wt.testlog/env.log" \
    || fail "the output or log file copied back here was not masked: $(cat "$c/wt.test" "$c/wt.testlog/env.log" 2>&1)"
  [ ! -e "$BOX/wt.in" ] || fail "the start's input was left on the box as $BOX/wt.in"
}
# Bug (#1948): a suite on a box over ssh could not get a value of this machine; one sent in the export of the ssh command
# line shows in ps and the box's audit log. A whole release run: only it starts the suite there and copies it back.
t_passenvssh() {
  local O RUN
  runsetup "$PASSSUITE"; boxsetup 3; boxrule; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the box did not end" '.ended != null and (.machine.step == "done" or .machine.reason != null)'
  jq -e '.state == "passed" and .done == 2 and .machine.kind == "ssh"' "$RUN" > /dev/null || fail "the run with test.passEnv did not pass on the box: $(cat "$RUN") $(cat "$T/$CASE/cards/release/run.log")"
  passcheck ssh
}
# passdevssh [<action>]: the stand-in devbox (devboxsetup) with `devbox ssh -T <box> -- <command>`, which it lacks: on
# the leased box it notes its arguments, notes "ssh run" for the suite's start (else "ssh other"), and hands <command>
# to the stand-in ssh (boxsetup), which runs it in the box's home with the call's input. With <action>, the start does
# <action> in its place. The box's rm (first on its PATH) keeps a copy of each path it removes in $STUB/removed, in the
# box's home or out of it (a temporary file in /tmp), so a value written to a file there and removed before passcheck
# reads the box is still found. Bug: it kept only the paths under the box's home. The one path it keeps no copy of is
# the suite's own log folder (wt.logdir), which holds what the suite logged; passcheck checks that it is gone.
passdevssh() {
  mv "$STUB/devbox" "$STUB/devbox.real" && mkdir -p "$STUB/removed" || fail "the fixture could not be made"
  # stub: the stand-in devbox with an ssh session that passes its input on, as `devbox exec` does not
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1" = ssh ]; then printf "%s\n" "$@" >> "$STUB/devbox-args"' \
    '  [ "$2 $3 $4" = "-T conveyor-made --" ] && [ $# = 5 ] && [ -e "$STUB/devbox-leased" ] || { echo "no such devbox: $*" >&2; exit 1; }' \
    "  case \$5 in *nohup*) echo 'ssh run' >> \"\$STUB/devbox-calls\"; ${1:-:} ;; *) echo 'ssh other' >> \"\$STUB/devbox-calls\" ;; esac" \
    '  exec "$STUB/ssh" -- conveyor-made "$5"' 'fi' 'exec "$STUB/devbox.real" "$@"' > "$STUB/devbox" && chmod +x "$STUB/devbox" || fail "the fixture could not be made"
  printf '%s\n' '#!/usr/bin/env bash' "l=\$(cat $(printf %q "$BOX/wt.logdir") 2> /dev/null) && l=\$(cd -- \"\$l\" 2> /dev/null && pwd -P) || l=" 'i=0' \
    'for a in "$@"; do case $a in -*) continue ;; esac; [ -e "$a" ] || continue' \
    '  if [ -d "$a" ]; then p=$(cd -- "$a" && pwd -P); else p=$(cd -- "$(dirname -- "$a")" && pwd -P)/${a##*/}; fi || continue' \
    '  [ -z "$l" ] || case $p/ in "$l"/*) continue ;; esac' \
    '  i=$((i + 1)); mkdir -p "$STUB/removed/$$-$i" && cp -R -- "$a" "$STUB/removed/$$-$i/"; done' \
    'exec /bin/rm "$@"' > "$STUB/box/bin/rm" && chmod +x "$STUB/box/bin/rm" || fail "the fixture could not be made"
}
# Bug (#1971): on a devbox, whose exec takes no input, the values went to the box as the file wt.in by devbox upload,
# held in plain text on its disk until the run removed it. The start goes over `devbox ssh -T`, the values on its input:
# the suite gets them, and no file there (none left, and none removed: the box's rm keeps a copy, which it does of the
# files' wt.in), copy here or argument of devbox holds one. A whole release run: only it starts the suite there and
# copies it back.
t_passenvdevbox() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN
  runsetup "$PASSSUITE"; devboxsetup 3; passdevssh; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the devbox did not end" '.ended != null and (.machine.step == "done" or .machine.reason != null)'
  jq -e '.state == "passed" and .done == 2 and .machine.kind == "devbox"' "$RUN" > /dev/null || fail "the run with test.passEnv did not pass on the devbox: $(cat "$RUN") $(cat "$T/$CASE/cards/release/run.log")"
  grep -q 'exec upload;ssh run;exec poll' <<<"$(devboxcalls)" || fail "the start on the devbox did not go over devbox ssh, with no upload of its own: $(devboxcalls)"
  compgen -G "$STUB/removed/*/wt.in" > /dev/null || fail "the box's rm kept no copy of the files' wt.in it removed, so the check of removed files below reads nothing: $(ls -R "$STUB/removed")"
  passcheck devbox
}
# Bug: passcheck read no file the box's rm removed outside the box's home, so a start that saved its input (the values)
# to a temporary file in /tmp, read it back and removed it before the suite ran still passed it. The start here does
# that; the run passes, and passcheck must fail naming the copy rm kept. A whole release run: only it sends the start,
# with the values on its input, over devbox ssh.
t_passenvdevboxtmp() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN out
  runsetup "$PASSSUITE"; devboxsetup 3
  passdevssh 'set -- "$1" "$2" "$3" "$4" "t=\$(mktemp) && cat > \"\$t\" && exec < \"\$t\" && rm -f \"\$t\"; $5"'; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the devbox did not end" '.ended != null and (.machine.step == "done" or .machine.reason != null)'
  jq -e '.state == "passed"' "$RUN" > /dev/null || fail "the run whose start saved its input in /tmp did not pass, so the check below reads nothing: $(cat "$RUN")"
  out=$( (passcheck devbox) 2>&1) && fail "passcheck passed a start that saved the values to a file in /tmp and removed it: $(ls -R "$STUB/removed")"
  grep -qF "$STUB/removed/" <<<"$out" || fail "passcheck failed, but not on the copy of the removed file in /tmp: $out"
}
# Bug (#1948): the suite wrote its log folder in the run's folder on the box, so a value it logged stayed there while it
# ran, and after `release-run stop`, which ends the run before the mask at its end. The suite logs the value, notes its
# sleep and waits for the stop. A whole release run: only it starts the suite there, and only the stop ends it.
t_passenvsshstop() {
  local O RUN out l
  runsetup 'printf "secret %s\n" "$PASS_SECRET" > "$CONVEYOR_TEST_LOG/env.log"; sleep 300 & echo $! > "$STUB/box-sleep"; wait'; boxsetup 3; boxrule; passrun; passprep # sleep: the box's suite, which only the stop ends
  # wait_until: the suite starts on the box in the background; only its note there shows when it runs.
  wait_until '[ -s "$STUB/box-sleep" ]' || fail "the suite did not start on the box: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  l=$(cat "$BOX/wt.logdir" 2>&1) && grep -qF -- "$PASS_A" "$l/env.log" || fail "the suite's log folder there ($l) does not hold what it logged, so no check below reads a logged value"
  [ -z "$(passleft "$STUB/box")" ] || fail "while the suite ran, a value was in a file of the box's home: $(passleft "$STUB/box")"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  [ ! -e "$l" ] || fail "release-run stop left the suite's private log folder $l there, with the value: $out"
  [ -z "$(passleft "$STUB/box" "$STUB/ssh-args")" ] || fail "after release-run stop, a value was in a file of the box's home or an argument of ssh: $(passleft "$STUB/box" "$STUB/ssh-args")"
  # wait_until: a process sent TERM ends a moment later; only a check of it shows when it has.
  wait_until "! kill -0 $(cat "$STUB/box-sleep") 2>/dev/null" || { kill "$(cat "$STUB/box-sleep")"; fail "the suite still runs on the box after release-run stop: $out"; }
}
# Bug (#1948): on a devbox, a start that failed left the values there in wt.in. Its session failing now leaves no
# value on the box or in an argument of devbox, and the run says it was not started. A whole release run: only it
# starts the suite there.
t_passenvdevboxfail() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN
  runsetup "$PASSSUITE"; devboxsetup 3; passdevssh "echo 'Could not start the SSH session' >&2; exit 1"; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the devbox did not end" '.ended != null'
  grep -q 'exec upload;ssh run' <<<"$(devboxcalls)" && grep -q 'could not be started.*Could not start the SSH session' "$T/$CASE/cards/release/wt.test" \
    || fail "the start over devbox ssh was not tried, or its failure not said: $(devboxcalls); $(cat "$T/$CASE/cards/release/wt.test" 2>&1)"
  [ ! -e "$BOX/wt.in" ] && [ -z "$(passleft "$STUB/box" "$STUB/removed" "$STUB/devbox-args")" ] || fail "the failed start left a value on the devbox ($BOX/wt.in) or in an argument of devbox: $(passleft "$STUB/box" "$STUB/removed" "$STUB/devbox-args")"
}
# Bug (#1971): on a devbox, the values were in wt.in there from the upload until the start read it, and a stop between
# the two left them. The start, held in its devbox ssh session with the values on its input, waits for the stop: while
# it waits and after the stop, no file of the box holds one. A whole release run: only the stop ends it.
t_passenvdevboxstop() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN out
  runsetup "$PASSSUITE"; devboxsetup 3; passdevssh 'echo $$ > "$STUB/start-held"; exec sleep 300'; passrun; passprep # sleep: the held start, which only the stop ends
  # wait_until: the start runs in the background; only its note shows when it waits.
  wait_until '[ -s "$STUB/start-held" ]' || fail "the start on the devbox was not reached: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  [ ! -e "$BOX/wt.in" ] && [ -z "$(passleft "$STUB/box" "$STUB/removed")" ] || fail "while the start waited, a value was on the devbox ($BOX/wt.in) or in a file there: $(passleft "$STUB/box" "$STUB/removed"); $(devboxcalls)"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  kill "$(cat "$STUB/start-held")" 2> /dev/null
  [ ! -e "$BOX/wt.in" ] && [ -z "$(passleft "$STUB/box" "$STUB/removed" "$STUB/devbox-args")" ] || fail "release-run stop left a value on the devbox ($BOX/wt.in) or in an argument of devbox: $out; $(passleft "$STUB/box" "$STUB/removed" "$STUB/devbox-args")"
}
