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
  exec bash "$(dirname "$0")/../conveyor.test.sh"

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
# box's home (the run's folder, its output and log folder), in the output and log folder copied back here or the run's
# files here, or in an argument of <via> (ssh or devbox); the copies came back masked; the suite's private log folder
# there (wt.logdir) is gone.
passcheck() {
  local c=$T/$CASE/cards/release l
  [ -s "$STUB/$1-args" ] || fail "the stand-in $1 noted no arguments, so none can be checked"
  [ "$(cat "$STUB/box-env" 2>&1)" = "$PASS_A|$PASS_B|unset" ] || fail "the suite on the box did not get PASS_SECRET and PASS_LONG, or got PASS_UNSET: $(cat "$STUB/box-env" 2>&1)"
  [ -z "$(passleft "$STUB/box" "$c" "$STUB/$1-args")" ] || fail "a value was left in a file of the box, a copy here or an argument of $1: $(passleft "$STUB/box" "$c" "$STUB/$1-args")"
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
# Bug (#1948): the same on a devbox, whose exec takes no input: the values go by devbox upload, never in an exec's
# arguments, and the uploaded file is gone before the suite starts. A whole release run, as above.
t_passenvdevbox() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN
  runsetup "$PASSSUITE"; devboxsetup 3; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the devbox did not end" '.ended != null and (.machine.step == "done" or .machine.reason != null)'
  jq -e '.state == "passed" and .done == 2 and .machine.kind == "devbox"' "$RUN" > /dev/null || fail "the run with test.passEnv did not pass on the devbox: $(cat "$RUN") $(cat "$T/$CASE/cards/release/run.log")"
  grep -q 'exec dir;upload conveyor-made wt.in;exec -d run;exec poll' <<<"$(devboxcalls)" || fail "the values did not go by devbox upload before the detached start: $(devboxcalls)"
  passcheck devbox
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
# passdevbox <action>: the stand-in devbox (devboxsetup) with its detached start of the suite (`devbox exec -d` of the
# nohup) doing <action> in its place, after the upload of the values; it notes the start in $STUB/devbox-calls first.
passdevbox() {
  mv "$STUB/devbox" "$STUB/devbox.real" || fail "the fixture could not be made"
  # stub: the stand-in devbox, with the start that follows the upload of the values failed or held
  printf '%s\n' '#!/usr/bin/env bash' "if [ \"\$1 \${2:-}\" = 'exec -d' ] && [[ \$* == *nohup* ]]; then echo 'exec -d run' >> \"\$STUB/devbox-calls\"; $1; fi" 'exec "$STUB/devbox.real" "$@"' > "$STUB/devbox" \
    && chmod +x "$STUB/devbox" || fail "the fixture could not be made"
}
# Bug (#1948): on a devbox, a start that failed after the upload left the values there in wt.in. A whole release run:
# only it uploads the values and starts the suite there.
t_passenvdevboxfail() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN
  runsetup "$PASSSUITE"; devboxsetup 3; passdevbox "echo 'rpc error: unavailable' >&2; exit 1"; passrun; passprep
  # relwait: release-run starts the run in the background and returns; only its record shows when the run has ended.
  relwait "the run on the devbox did not end" '.ended != null'
  grep -q 'upload conveyor-made wt.in;exec -d run' <<<"$(devboxcalls)" || fail "the start was not tried after the upload of the values: $(devboxcalls)"
  [ ! -e "$BOX/wt.in" ] && [ -z "$(passleft "$STUB/box" "$STUB/devbox-args")" ] || fail "the failed start left a value on the devbox ($BOX/wt.in) or in an argument of devbox: $(passleft "$STUB/box" "$STUB/devbox-args")"
}
# Bug (#1948): on a devbox, `release-run stop` between the upload and the start left the values there in wt.in. The
# start waits for the stop. A whole release run: only the stop ends it.
t_passenvdevboxstop() {
  # shellcheck disable=SC2034 # O is set by runsetup, kept to this case
  local O RUN out
  runsetup "$PASSSUITE"; devboxsetup 3; passdevbox 'echo $$ > "$STUB/start-held"; exec sleep 300'; passrun; passprep # sleep: the held start, which only the stop ends
  # wait_until: the start runs in the background; only its note shows when it waits.
  wait_until '[ -s "$STUB/start-held" ]' || fail "the start on the devbox was not reached: $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
  [ -n "$(passleft "$BOX/wt.in")" ] || fail "the values were not uploaded before the start, so the stop below removes nothing: $(devboxcalls)"
  out=$(loop release-run stop 2>&1) || fail "the stop failed: $out"
  kill "$(cat "$STUB/start-held")" 2> /dev/null
  [ ! -e "$BOX/wt.in" ] && [ -z "$(passleft "$STUB/box" "$STUB/devbox-args")" ] || fail "release-run stop left a value on the devbox ($BOX/wt.in) or in an argument of devbox: $out; $(passleft "$STUB/box" "$STUB/devbox-args")"
}
