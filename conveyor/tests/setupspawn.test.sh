#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: every case's setup (lib.sh), which copies the run's fixture ($FIXTURE, fixture()) and starts no git
# and no jq of its own.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug: setup ran git (main's origin set to the case's own, the per-file fixture's commit and push) and jq (the pack,
# the control record) in every one of thousands of cases (slow suite). Each git and jq setup starts is logged by a
# shim first on the PATH; what setup makes is checked against a fixture made the old way, with each git and jq run live
# (fixture() in a folder of the case's own), and main's origin must be the case's own: a push from main reaches it,
# never the run's fixture.
t_setupspawn() {
  local bin=$T/$CASE/bin log=$T/$CASE/spawn.log ref=$T/$CASE/ref p0=$PATH f h w want
  mkdir -p "$bin"; : > "$log"
  for c in git jq; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %q "$*" >> %q\nexec %q "$@"\n' "$c" "$log" "$(type -P "$c")" > "$bin/$c" && chmod +x "$bin/$c" \
      || fail "the $c shim"
  done
  PATH=$bin:$PATH; setup '[{"number":1}]'
  [ ! -s "$log" ] || fail "setup '[{\"number\":1}]' ran git or jq: $(cat "$log")"
  # The shims log a call: a setup that ran either would have been seen.
  git --version > /dev/null && jq -n 1 > /dev/null && [ "$(wc -l < "$log")" = 2 ] || fail "the git and jq shims logged no call: $(cat "$log")"
  PATH=$STUB:$p0
  [ "$(cat "$STUB/issues.json")" = '[{"number":1}]' ] || fail "setup '[{\"number\":1}]' wrote the issues $(cat "$STUB/issues.json")"
  ( fixture "$ref" ) || fail "the reference fixture could not be made in $ref"
  for f in main/a.test.sh main/.conveyor/test-links.json main/conveyor/state/control.json main/conveyor/state/healssort.jsonl \
    main/conveyor/state/release-limit.txt stub/file-cmd; do
    cmp -s "$ref/$f" "$T/$CASE/$f" || fail "setup '[{\"number\":1}]' made $f not as the fixture made with git and jq live: $(diff "$ref/$f" "$T/$CASE/$f")"
  done
  jq --arg l "$STUB/rulings" '.rulings.log = $l' "$ref/project.json.tmpl" > "$T/$CASE/want.json" && cmp -s "$T/$CASE/want.json" "$R/.conveyor/project.json" \
    || fail "setup '[{\"number\":1}]' wrote a pack other than jq gives with the case's ruling log: $(diff "$T/$CASE/want.json" "$R/.conveyor/project.json")"
  # Main and origin hold the per-file fixture's commit, with the tree the live fixture committed and pushed.
  h=$(git -C "$R" rev-parse HEAD) && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$h" ] && want=$(git -C "$ref/main" rev-parse 'HEAD^{tree}') \
    && [ "$(git -C "$T/$CASE/origin" rev-parse 'main^{tree}')" = "$want" ] && [ -z "$(git -C "$R" status --porcelain)" ] \
    || fail "setup '[{\"number\":1}]' left main at ${h:-nothing} and origin at $(git -C "$T/$CASE/origin" rev-parse main), or main unclean: $(git -C "$R" status --porcelain)"
  # The push comes from a worktree that is no sibling of main, as the engine's push worktree is: a relative origin
  # (../origin) there named no repo, and every push of the engine failed.
  f=$(git -C "$FIXTURE/origin" rev-parse main); w=$T/$CASE/push/wt
  git -C "$R" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" commit -qam two && h=$(git -C "$w" rev-parse HEAD) \
    && git -C "$w" push -q origin "$h:refs/heads/main" || fail "a worktree of main after setup '[{\"number\":1}]' could not push to its origin"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$h" ] && [ "$(git -C "$FIXTURE/origin" rev-parse main)" = "$f" ] \
    || fail "a push after setup '[{\"number\":1}]' did not reach the case's own origin, or moved the run's fixture"
}

# Bug: setup names the case's stub folder in the pack, and its origin in main's git config, by text, not by jq or
# git: a folder name with a quote or a backslash left a pack no JSON reader parses or an origin git cannot read, and
# bash's & in a replacement put the text it replaced back in its place.
t_setupstubpath() {
  local c=$CASE got
  CASE=$c/'q"b\s&x'; setup '[]'; CASE=$c
  got=$(jq -r '.rulings.log' "$R/.conveyor/project.json") && [ "$got" = "$STUB/rulings" ] \
    || fail "setup in the folder $STUB wrote the ruling log ${got:-as no JSON}: $(head -c 300 "$R/.conveyor/project.json")"
  got=$(git -C "$R" remote get-url origin) && [ "$got" = "${R%/main}/origin" ] && [ -n "$(git -C "$R" ls-remote origin main)" ] \
    || fail "setup in the folder ${R%/main} named main's origin ${got:-as nothing git reads}, or it holds no main"
}

# Bug: a case's own host file names the state folder; setup must take it from loop state-dir and seed it there, and
# leave none in main's conveyor/state, which the engine does not read then.
t_setuphoststate() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && printf '{"stateDir": "%s"}\n' "$T/$CASE/state" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  setup '[]'
  [ "$ST" = "$T/$CASE/state" ] && [ -s "$ST/control.json" ] && [ -s "$ST/healssort.jsonl" ] && [ -s "$ST/release-limit.txt" ] && [ ! -e "$R/conveyor/state" ] \
    || fail "setup with the host file's stateDir $T/$CASE/state set ST to $ST, seeded $(ls "$ST" 2>&1 | tr '\n' ' '), main's state: $(ls "$R/conveyor/state" 2>&1)"
  [ "$(loop state-dir)" = "$ST" ] || fail "the engine names $(loop state-dir) as the state folder, not $ST"
}
