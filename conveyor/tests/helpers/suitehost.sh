# SPDX-License-Identifier: Apache-2.0
# Case helpers from suitehost.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# boxsetup [cpus] [ssh's exit]: an ssh on PATH that runs the command here, in $STUB/box (the box's home), with only
# HOME, PATH (the box's nproc first: <cpus>, 3 by default; then this machine's, or the folder named in $STUB/box/path) and STUB of this machine's environment, and none of its
# open files but ssh's input and output, as a login there would have: no mark of the release run, no GitHub token and
# no release lock. It notes each target in $STUB/ssh-calls, and each argument it was given in $STUB/ssh-args. With <ssh's
# exit>, it runs nothing and fails so, as an ssh that cannot reach the box does. BOX is the run's folder there with the
# rule boxrule sets. The box's host file names testSlots 2, fewer than its CPUs, and a pool folder of its own.
boxsetup() {
  mkdir -p "$STUB/box/bin" "$STUB/box/.config/conveyor" && printf '#!/usr/bin/env bash\necho %s\n' "${1:-3}" > "$STUB/box/bin/nproc" && chmod +x "$STUB/box/bin/nproc" \
    && jq -cn --arg d "$STUB/box/slots" '{testSlots: 2, testSlotsDir: $d}' > "$STUB/box/.config/conveyor/host.json" || fail "the fixture could not be made"
  # stub: ssh to a box, with no network: the command runs here in the box's folder, its environment cleared
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$@" >> "$STUB/ssh-args"; while [ "${1:-}" = -o ]; do shift 2; done; [ "$1" != -- ] || shift' 'printf "%s\n" "$1" >> "$STUB/ssh-calls"; shift' \
    "${2:+echo 'ssh: connect to host box.example.com port 22: Connection refused' >&2; exit $2}" \
    'for f in /dev/fd/*; do f=${f##*/}; [ "$f" -le 2 ] || eval "exec $f>&-"; done 2> /dev/null' \
    'cd "$STUB/box" && exec env -i HOME="$STUB/box" PATH="$STUB/box/bin:$(cat "$STUB/box/path" 2> /dev/null || printf %s "$PATH")" STUB="$STUB" bash -c "$*"' > "$STUB/ssh" && chmod +x "$STUB/ssh" || fail "the fixture could not be made"
  BOX=$STUB/box/suite/main
}
# boxrule: the control record's suiteMachine, as `control suite-machine ssh` writes it, a box over ssh with its
# folder ~/suite.
boxrule() {
  local out
  # shellcheck disable=SC2088 # ~ is the box's home, given as text for the box to read
  out=$(loop control suite-machine ssh tester@box.example.com --dir '~/suite' 2>&1) && jq -e '.suiteMachine.kind == "ssh"' "$ST/control.json" > /dev/null \
    || fail "control suite-machine ssh tester@box.example.com --dir ~/suite did not set the rule: $out"
}
# The suite's body for these cases: it notes where it ran and the files at once it was told, and names two cases and
# two files as ended, in its log folder and its output, as a runner does.
# BOXGOT, put before it, keeps the list of test files the suite was told to run (CONVEYOR_SUITE_FILES, a file of the
# archive a run sends) in $STUB/full-files. boxrerun <commit> makes the run a rerun of some files: a whole-suite line
# on <commit> (an ancestor of the run's) whose t/a.test.sh failed, and a changed-tests command that selects none, so
# the list is t/a.test.sh and the files changed since <commit> (suitereuse(), lib/fulltest.sh). boxgot <files> checks it.
# shellcheck disable=SC2016 # expanded by the suite's shell
BOXGOT='cp "$CONVEYOR_SUITE_FILES" "$STUB/full-files" || exit 1; '
boxrerun() { # <commit>
  jq -cn --arg s "$(git -C "$R" rev-parse "$1")" '{sha: $s, time: "t1", by: "release-prep", machine: "devbox", files: {"t/a.test.sh": "fail", "t/b.test.sh": "ok"}}' > "$ST/suites.jsonl" \
    && echo '[ -z "${CONVEYOR_TEST_LIST:-}" ] || : > "$CONVEYOR_TEST_LIST"' > "$STUB/test-cmd" || fail "the earlier suite run could not be seeded"
}
# Bug it catches: the archive reached the suite without the list of files to run, so the box ran the whole suite.
boxgot() { # <the files, one a line>
  [ "$(cat "$STUB/full-files" 2>&1)" = "$1" ] || fail "the suite on the box was not told the files to run again, $1, from the run's archive: $(cat "$STUB/full-files" 2>&1); $(cat "$T/$CASE/cards/release/run.log" 2>&1)"
}
BOXSUITE='pwd > "$STUB/full-pwd"; echo "$CONVEYOR_SUITE_AT_ONCE" > "$STUB/full-atonce"; mkdir -p "$CONVEYOR_TEST_LOG/cases/ok" && touch "$CONVEYOR_TEST_LOG/cases/ok/alpha" "$CONVEYOR_TEST_LOG/cases/ok/beta"; printf "TESTRUN files=2\n-- ok t/a.test.sh\n-- ok t/b.test.sh\n"'

# The stand-in devbox of the cases below: no case reaches a Namespace account. It notes each argument in $STUB/devbox-args, each call in $STUB/devbox-calls,
# an exec by what its script does (facts, dir, setup, checkout, upload, run, poll or kill: the box's steps), and runs the script in
# the box's folder as boxsetup's ssh does, with no standard input and its exit 1 for any exit of the script but 0, as the real `devbox exec` gives; a lease it handed out (acquire) is held until release, and an exec or a
# release of any other lease, or of one given back, fails. `devbox upload <box> <file> <path>` copies the file to the
# path when the box is hand-made or the box acquire named while its lease is held, else fails. A FIFO $STUB/devbox-uphold
# holds each upload before it copies: the upload writes there the path of the file it was given, then waits to read a
# line from it. A file $STUB/devbox-nologin is a login that has expired.
# A file $STUB/devbox-full is an account at its devbox limit: acquire refuses. $STUB/devbox-list is what `devbox list -o json`
# prints (no file: no boxes). A box named hand-made is the account's own, with no tag: exec reaches it by name, with no lease.
# A file $STUB/devbox-tagged is a box already tagged (tagged-box): acquire reuses it; with none, acquire makes a box
# (conveyor-made) in the list; either way it names the box on the line before the lease id, as the real acquire prints
# the box's name. A file $STUB/devbox-other is another project's box made while acquire runs: a box named devbox, a
# word of acquire's own lines, joins the list. A file $STUB/devbox-relline: acquire ends with a `devbox release` line, not the id.
DEVBOX='#!/usr/bin/env bash
L=lease-1274; printf "%s\n" "$@" >> "$STUB/devbox-args"
note() { printf "%s\n" "$*" >> "$STUB/devbox-calls"; }
case $1 in
  auth) note "$@"; [ ! -e "$STUB/devbox-nologin" ] || { echo "not logged in" >&2; exit 1; } ;;
  list) note "$@"; cat "$STUB/devbox-list" 2> /dev/null || echo "[]" ;;
  acquire) note "$@"; [ ! -e "$STUB/devbox-full" ] || { echo "rpc error: code = ResourceExhausted desc = failed to create devbox: per-user devbox limit reached" >&2; exit 1; }
    echo "Leasing a devbox"
    [ -e "$STUB/devbox-tagged" ] || echo "[{\"name\":\"conveyor-made\"}]" > "$STUB/devbox-list"
    [ ! -e "$STUB/devbox-other" ] || { jq -c ". + [{name: \"devbox\"}]" "$STUB/devbox-list" > "$STUB/devbox-list.new" && mv "$STUB/devbox-list.new" "$STUB/devbox-list"; }
    if [ -e "$STUB/devbox-tagged" ]; then echo "Reused devbox \"tagged-box\"."; else echo "Created devbox \"conveyor-made\"."; fi
    if [ -e "$STUB/devbox-relline" ]; then printf "To give it back, run:\n  devbox release conveyor-made --lease_id=%s\n" "$L"; else echo "$L"; fi; : > "$STUB/devbox-leased" ;;
  release) note "$@"; [ "$2 $3" = "--lease_id $L" ] && [ -e "$STUB/devbox-leased" ] || { echo "no such lease" >&2; exit 1; }; rm -f "$STUB/devbox-leased"; echo "$L" >> "$STUB/devbox-released" ;;
  upload) note "upload $2 ${4##*/}"; [ "$2" = hand-made ] || { [ -e "$STUB/devbox-leased" ] && case $2 in conveyor-made|tagged-box) ;; *) false ;; esac; } || { echo "no such devbox: $2" >&2; exit 1; }
    [ ! -p "$STUB/devbox-uphold" ] || { echo "$3" > "$STUB/devbox-uphold" && read -r _ < "$STUB/devbox-uphold"; }
    mkdir -p "$(dirname "$4")" && cp "$3" "$4" ;;
  exec) shift; d=; [ "${1:-}" != -d ] || { d=-d; shift; }
    if [ "$1 $2" = "hand-made --" ]; then shift 2
    else [ "$1 $2 $3" = "--lease_id $L --" ] && [ -e "$STUB/devbox-leased" ] || { echo "no such lease" >&2; exit 1; }; shift 3; fi
    s=$*
    [ "$s" != true ] || { note "exec start"; exit 0; }
    case $s in *conveyor-dir*) t=dir ;; *setup.blob*) t=setup ;; *wt.bundle*) t=checkout ;; *nohup*) t=run ;; *"tar -cf"*) t=poll ;; *"tar -xf"*) t=upload ;; *"kill -TERM"*) t=kill ;; *) t=facts ;; esac
    note "exec${d:+ -d} $t"
    for f in /dev/fd/*; do f=${f##*/}; [ "$f" -le 2 ] || eval "exec $f>&-"; done 2> /dev/null
    exec < /dev/null
    cd "$STUB/box" && env -i HOME="$STUB/box" PATH="$STUB/box/bin:$(cat "$STUB/box/path" 2> /dev/null || printf %s "$PATH")" STUB="$STUB" "$@" || exit 1 ;;
  *) note "$@"; exit 2 ;;
esac'
# devboxsetup [cpus]: the release fixture with the stand-in box (boxsetup), the stand-in devbox on PATH and the devbox
# rule (control suite-machine devbox); BOX is the run's folder, under the box's home. Fails the case when the devbox on
# PATH is not the stand-in, so a real one is never called.
devboxsetup() {
  local out
  boxsetup "${1:-3}"
  # stub: a devbox with no Namespace account, which hands out one lease
  printf '%s\n' "$DEVBOX" > "$STUB/devbox" && chmod +x "$STUB/devbox" || fail "the fixture could not be made"
  [ "$(command -v devbox)" = "$STUB/devbox" ] || fail "devbox on PATH is not the stand-in: $(command -v devbox)"
  out=$(loop control suite-machine devbox --size 4x8 2>&1) || fail "control suite-machine devbox --size 4x8 did not set the rule: $out"
  BOX=$STUB/box/conveyor-suite/main
}
# devboxcalls: the calls the stand-in devbox had, each run of equal calls once, joined by ";".
devboxcalls() { uniq "$STUB/devbox-calls" | paste -sd';' -; }
