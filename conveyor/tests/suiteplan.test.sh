#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a suite plan's start (tastart(), lib/testaction.sh; spcommit() and spfacts(), lib/suiteplan.sh), the
# facts of the suite and the copy of main its session reads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug: suiteaudit.py scanned main's checkout as it is at the start, while tastart() gave the session a copy of the
# commit kept at the queue's time: a test file landed while the plan waited, or an edit in main's checkout not
# committed, was in the facts but not in the session's copy. tastart() now moves the commit to main's at the start
# (spcommit()) and has the audit scan the session's own copy (spfacts()). The plan was queued before b.test.sh landed,
# and main's checkout holds an edit of it not committed: the audit must see the committed text, in a copy at main's
# new commit. suiteaudit.py is a stand-in that notes the tree it was given and then fails, so no session starts.
t_spfactscommit() {
  local d=$T/$CASE old new id=0000000000f1
  setup '[]'
  old=$(git -C "$R" rev-parse HEAD) || fail "main's commit"
  echo committed > "$R/b.test.sh" && git -C "$R" add b.test.sh && git -C "$R" commit -qm 'test: a new test file' && new=$(git -C "$R" rev-parse HEAD) \
    && echo 'edit not committed' > "$R/b.test.sh" || fail "the commit that lands after the queue, or the edit after it"
  mkdir -p "$d/code/tools" "$ST/testactions" || fail "the stand-in's folder"
  printf '%s\n' 'import subprocess, sys' 'a = sys.argv' 'repo = a[a.index("--repo") + 1]' \
    'head = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()' \
    'print(head, open(repo + "/b.test.sh").read().strip(), sep="\n", file=open(sys.argv[0] + ".seen", "w"))' \
    'sys.exit("the stand-in stops here")' > "$d/code/tools/suiteaudit.py"
  # lib/suiteplan.sh is sourced by commands/testaction.sh alone, so the case sources it as that command does.
  fx_in ". \"\$CODE/lib/suiteplan.sh\" || exit 1
    jq -cn --arg h '$old' '{id: \"$id\", action: \"suite-plan\", commit: \$h, target: null, state: \"queued\", cli: \"claude\"}' > \"\$TESTACTS/$id.json\" \
      && exec {TALOCK}>>\"\$TESTACTS/queue.lock\" && CODE='$d/code' tastart $id; jq -r .reason \"\$TESTACTS/$id.json\""
  [ "$(cat "$d/code/tools/suiteaudit.py.seen" 2>&1)" = "$new"$'\n'committed ] \
    || fail "the audit of the plan queued at $old did not scan a copy of main's commit $new with b.test.sh as committed (want: $new, committed; seen, then the record's reason): $(cat "$d/code/tools/suiteaudit.py.seen" "$T/$CASE/run.out" 2>&1)"
}
