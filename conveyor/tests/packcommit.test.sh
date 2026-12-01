#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh setup pack-commit [yes | no]` (packcommit(), lib/setup.sh), which /conveyor-belt:setup and
# the Foreman run once the owner answers "Commit the Conveyor pack (.conveyor/project.json) on <default branch> now?".
# Bug (#187): setup and the Foreman gave the owner a git command to commit the pack by hand.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Main ($R) with its pack not committed (no longer ignored), a.txt changed and b.txt staged: the owner's other work,
# which a commit of the pack must leave as it is; the push rule off, the default (setup's seed turns it on). HEAD0 is
# main's commit before. The case then works in main's checkout, as the owner runs setup there: a case starts in a folder
# of its own that is no checkout (lib.sh), and setup refuses to run outside one (commands/setup.sh).
packsetup() {
  setup '[]'
  loop control rules push=off > /dev/null && echo 'conveyor/' > "$R/.gitignore" && git -C "$R" commit -qam 'track the pack' && git -C "$R" push -q origin main \
    && echo two >> "$R/a.txt" && echo b > "$R/b.txt" && git -C "$R" add b.txt && HEAD0=$(git -C "$R" rev-parse HEAD) && cd "$R" \
    || fail "the fixture was not made"
}
others() { [ "$(git -C "$R" status --porcelain -- a.txt b.txt)" = $' M a.txt\nA  b.txt' ]; }

# Bugs: the question is not asked or shows no change; yes commits the owner's other changes with the pack, or commits
# from a worktree in place of the main checkout, or names the wrong message; a pack changed after its commit is not
# offered again as an update; yes pushes while the push rule is off.
t_packcommityes() {
  packsetup; local out
  out=$(loop setup pack-commit) || fail "the ask exited non-zero: $out"
  [ "$(head -n 1 <<<"$out")" = 'ask: Commit the Conveyor pack (.conveyor/project.json) on main now?' ] && grep -q '^+.*"defaultBranch"' <<<"$out" \
    || fail "the question or the change was not printed: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$HEAD0" ] || fail "the ask committed"
  # From a worktree of main, as a session in a card's worktree runs it: the commit is main's.
  git -C "$R" worktree add -q "$T/$CASE/wt" -b side || fail "the worktree was not made"
  out=$(cd "$T/$CASE/wt" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" setup pack-commit yes 2>&1) || fail "yes failed: $out"
  grep -q '^conveyor: committed .conveyor/project.json on main: Add the Conveyor pack' <<<"$out" && grep -q 'not pushed' <<<"$out" \
    || fail "yes did not say what it did: $out"
  [ "$(git -C "$R" log -1 --format=%s main)" = 'Add the Conveyor pack' ] && [ "$(git -C "$R" rev-parse main~1)" = "$HEAD0" ] \
    && [ "$(git -C "$R" diff-tree --no-commit-id --name-only -r main)" = .conveyor/project.json ] || fail "main's commit is not the pack alone: $(git -C "$R" log -1 --stat main)"
  others || fail "the owner's other changes were not left as they were: $(git -C "$R" status --porcelain)"
  # Bug (F2 of #2013): the push runs in the background, so origin read at once cannot show a push that yes started: a
  # push's log is made before its push starts, and origin is read again once the case's later commands have run.
  ! compgen -G "$ST/pushlogs/*-pack-*.log" > /dev/null || fail "yes started a push with the push rule off: $(ls "$ST/pushlogs"): $out"
  [ "$(loop setup pack-commit)" = 'ok: the pack is committed' ] || fail "a committed pack was asked again"
  tune '.owner.name = "Lee"'
  out=$(loop setup pack-commit yes) && [ "$(git -C "$R" log -1 --format=%s)" = 'Update the Conveyor pack' ] && others \
    || fail "a changed pack was not committed as an update: $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$HEAD0" ] && ! compgen -G "$ST/pushlogs/*-pack-*.log" > /dev/null \
    || fail "the pack was pushed with the push rule off: $out"
}

# Bug (E1 of #1157): yes committed the pack alone, so the exempt file of its size entry, which setup writes beside the pack
# and cards read from main, stayed on this machine and cards stopped on the files that setup had exempted.
t_packcommitexempt() {
  packsetup; local out
  tune '.lint = {commands: [{files: ["*.txt"], size: {file: 3, exempt: ".conveyor/size-exempt.txt"}}]}' && echo big.txt > "$R/.conveyor/size-exempt.txt" || fail "the fixture was not made"
  out=$(loop setup pack-commit) && grep -q 'size-exempt.txt' <<<"$out" || fail "the ask did not name the exempt file: $out"
  out=$(loop setup pack-commit yes) || fail "yes failed: $out"
  [ "$(git -C "$R" diff-tree --no-commit-id --name-only -r main | paste -sd' ')" = '.conveyor/project.json .conveyor/size-exempt.txt' ] \
    && others || fail "main's commit is not the pack and its exempt file: $(git -C "$R" log -1 --stat main): $out"
  [ "$(loop setup pack-commit)" = 'ok: the pack is committed' ] || fail "the committed pack and exempt file were asked again"
  echo more >> "$R/.conveyor/size-exempt.txt"
  out=$(loop setup pack-commit) && grep -q '^ask:' <<<"$out" || fail "a changed exempt file was not asked: $out"
}

# Bug (R144 of #1450): step 3 of setup.md asked for the pack only when git status of .conveyor/project.json and the
# fixed path .conveyor/size-exempt.txt printed a line, so a change to an exempt file at another path alone was never
# put to the owner, and the Foreman's rule looked at the pack alone. Both now run pack-commit, which reads the exempt
# paths from the pack; the Foreman's step lives in procedures.md, where #1606 found the gate back. setup.md and
# procedures.md are instructions to a Claude session, so no behaviour of them can run here: the case runs pack-commit
# with a custom exempt path, and reads the texts (with foreman.sh, which names the procedures) for the call and gates.
t_packcommitcustom() {
  packsetup; local out
  tune '.lint = {commands: [{files: ["*.txt"], size: {file: 3, exempt: "docs/big-files.txt"}}]}' && mkdir -p "$R/docs" && echo big.txt > "$R/docs/big-files.txt" || fail "the fixture was not made"
  out=$(loop setup pack-commit yes) || fail "yes failed: $out"
  echo more >> "$R/docs/big-files.txt"
  out=$(loop setup pack-commit) && grep -q '^ask:' <<<"$out" && grep -q 'docs/big-files.txt' <<<"$out" || fail "a changed exempt file at a custom path was not asked: $out"
  # The bare call (closed by its backtick, or followed by its note), not the `pack-commit yes` and `no` calls of the
  # owner's answer: those are in both texts too, so a looser pattern passes with the check itself gone (E5 of #1450).
  grep -qF 'conveyor.sh" setup pack-commit`' "$SRC/../commands/setup.md" && grep -qF 'conveyor.sh setup pack-commit (' "$SRC/foreman/procedures.md" \
    || fail "setup.md or the Foreman's rules no longer run setup pack-commit with no answer, the only check that reads the exempt paths from the pack"
  ! grep -q 'status --porcelain' "$SRC/../commands/setup.md" "$SRC/foreman/foreman.sh" "$SRC/foreman/procedures.md" || fail "setup.md or the Foreman's rules gate the pack's question on a git status of fixed paths: $(grep -n 'status --porcelain' "$SRC/../commands/setup.md" "$SRC/foreman/foreman.sh" "$SRC/foreman/procedures.md" | cut -c1-200)"
}

# Bugs: yes committed the pack, whose test command names .conveyor/reporters/node-test.mjs (setup's progresswire()),
# without that file, so a card's worktree had no reporter and every card's test command failed to load it; a reporter
# taken off the disk (docs/configuration.md, Test progress) was left in the commit, so each new worktree still had it.
t_packcommitreporters() {
  packsetup; local out
  mkdir -p "$R/.conveyor/reporters" && cp "$SRC/tools/reporters/node-test.mjs" "$R/.conveyor/reporters/" || fail "the fixture was not made"
  out=$(loop setup pack-commit) && grep -q '.conveyor/reporters/node-test.mjs' <<<"$out" || fail "the ask did not name the reporter: $out"
  out=$(loop setup pack-commit yes) || fail "yes failed: $out"
  [ "$(git -C "$R" diff-tree --no-commit-id --name-only -r main | paste -sd' ')" = '.conveyor/project.json .conveyor/reporters/node-test.mjs' ] \
    && others || fail "main's commit is not the pack and its reporter: $(git -C "$R" log -1 --stat main): $out"
  rm "$R/.conveyor/reporters/node-test.mjs" || fail "the reporter was not removed"
  out=$(loop setup pack-commit yes) || fail "yes failed with the reporter removed: $out"
  ! git -C "$R" cat-file -e main:.conveyor/reporters/node-test.mjs 2>/dev/null \
    || fail "pack-commit yes, after the reporter was taken off the disk, left it in main's commit: $(git -C "$R" log -1 --stat main): $out"
}

# Bug (E2 of #1157): a size entry whose exempt file is on no disk and in no commit (the docs allow it) went to git add,
# which failed with "pathspec did not match", so the pack was never committed.
t_packcommitnoexempt() {
  packsetup; local out
  tune '.lint = {commands: [{files: ["*.txt"], size: {file: 3, exempt: ".conveyor/size-exempt.txt"}}]}' || fail "the fixture was not made"
  out=$(loop setup pack-commit yes) || fail "yes failed with the exempt file missing: $out"
  [ "$(git -C "$R" diff-tree --no-commit-id --name-only -r main)" = '.conveyor/project.json' ] \
    || fail "main's commit is not the pack alone: $(git -C "$R" log -1 --stat main): $out"
}

# Bug: no commits the pack anyway, or does not say that cards read it from main.
t_packcommitno() {
  packsetup; local out
  out=$(loop setup pack-commit no) || fail "no exited non-zero: $out"
  [ "$out" = 'conveyor: the pack is not committed: cards read the pack from main, so it stays on this machine until it is committed' ] \
    || fail "no did not say the pack is not committed: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$HEAD0" ] && [ "$(git -C "$R" status --porcelain -- .conveyor/project.json)" = '?? .conveyor/project.json' ] && others \
    || fail "no changed the checkout: $(git -C "$R" status --porcelain)"
}

# The push rule on and a pre-push hook that runs its work under a timeout of its own, as a project's typecheck hook
# does (GNU timeout puts that work in a process group of its own): the work takes 3 s, then writes $STUB/hook.done.
# Each process of the hook writes its pid to $STUB/hook.pids. With an engine running: a stand-in for the loop, started
# as the machine's Conveyor starts one (a process group of its own, holding the run lock, its pid in loop.json), with a
# card's process under it. E is its pid.
# PCSID: python3 code that prints the session id of the pid it is given; macOS ps has no sid field.
PCSID='import os, sys; print(os.getsid(int(sys.argv[1])))'
pcslowpush() {
  packsetup; loop control rules push=on > /dev/null || fail "the push rule was not turned on"
  local h w="echo \$\$ \$PPID >> \"$STUB/hook.pids\"; sleep 3; touch \"$STUB/hook.done\"" # sleep: the hook's slow work, which pack-commit must not wait for
  h=$(git -C "$R" rev-parse --path-format=absolute --git-path hooks) && mkdir -p "$h" \
    && { echo '#!/bin/sh'; echo "echo \$\$ >> '$STUB/hook.pids'"
      # $STUB/hook.push: the hook's session, then the name of each process above the push (its parent, $PPID), up to
      # the first one out of that session
      echo "s=\$(python3 -c '$PCSID' \$\$); p=\$PPID; up="
      echo "while q=\$(ps -o ppid= -p \$p | tr -d ' ') && [ \"\${q:-1}\" -gt 1 ]; do c=\$(ps -o comm= -p \$q); up=\"\$up \${c##*/}\"; [ \"\$(python3 -c '$PCSID' \$q)\" = \"\$s\" ] || break; p=\$q; done"
      echo "echo \"\$s\$up\" > '$STUB/hook.push'"
      # fixed limit: the project's own timeout in its hook, the shape of the bug, never reached here
      echo "timeout 20 sh -c '$w'"; } > "$h/pre-push" \
    && chmod +x "$h/pre-push" || fail "the pre-push hook was not made"
  set -m; ( cd "$R" && exec 9>>"$ST/cards.jsonl.run" && flock 9 && { sleep 600 & wait; } ) & E=$!; set +m # sleep: the card's process under the stand-in, killed by the case
  jq -cn --argjson p "$E" --arg t "$(p_started "$E")" '{pid: $p, started: $t}' > "$ST/loop.json" || fail "loop.json was not written"
}
pcended() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null); [ -z "$s" ] || [[ $s == *Z* ]]; } # <pid>: ended (a zombie not yet reaped is ended too)
# <rc> <output> of a pack-commit yes under pcslowpush: it exited 0 before the hook's work ended, named the push's log,
# and the push then went through the hook, which left no process running.
pcpushed() {
  local l p s up; [ "$1" = 0 ] && [ ! -e "$STUB/hook.done" ] || fail "pack-commit yes did not return before the pre-push hook's work ended (exit $1): $2"
  l=$(sed -n 's/^conveyor: committed [0-9a-f]* (\.conveyor\/project\.json); it is being pushed in the background through the pre-push hook: //p' <<<"$2")
  [[ $l == "$ST"/pushlogs/*-pack-*.log ]] && [ -f "$l" ] || fail "pack-commit yes did not name the push's log: $2"
  wait_until "[ -e '$STUB/hook.done' ] && [ \"\$(git -C '$T/$CASE/origin' rev-parse main)\" = '$(git -C "$R" rev-parse HEAD)' ]" \
    || fail "the pack's commit was not pushed through the pre-push hook: $(cat "$l")"
  # Bugs (F1 of #2013): the hook's 3 s of work end before any limit a case can wait for, and an ask ends its group only
  # at its limit, so a push run in the caller's session or under a timeout still went through. Both are read here.
  read -r s up < "$STUB/hook.push" || fail "the pre-push hook did not write its session: $2"
  [ -n "$s" ] && [ "$s" != "$(python3 -c "$PCSID" $$)" ] || fail "the push ran in the caller's session ($s), so the caller's end can take it with it: $2"
  [[ " $up " != *' timeout '* ]] || fail "the push ran under a time limit (above it: $up), so a slow pre-push hook has its push stopped: $2"
  for p in $(cat "$STUB/hook.pids"); do pcended "$p" || { kill "$p" 2>/dev/null; fail "a process of the pre-push hook ($p) ran on after the push"; }; done
}

# Bug: the push rule on, the pack's commit stays on this machine.
t_packcommitpush() {
  packsetup; local out
  loop control rules push=on > /dev/null || fail "the push rule was not turned on"
  out=$(loop setup pack-commit yes) && grep -q '^conveyor: committed .*it is being pushed in the background' <<<"$out" || fail "pack-commit yes did not say it pushes: $out"
  wait_until "[ \"\$(git -C '$T/$CASE/origin' rev-parse main)\" = '$(git -C "$R" rev-parse HEAD)' ]" || fail "the pack's commit was not pushed: $out"
}

# Bug (#2013): pack-commit yes pushed in the foreground under a 30 s limit, so a pre-push hook whose work runs under a
# timeout of its own (out of reach of that limit) had its push dropped at 30 s, and kept the command waiting. The push
# now runs in the background, with no limit of its own, and the command returns at once.
t_packcommitslow() {
  pcslowpush; local out rc
  out=$(loop setup pack-commit yes 2>&1); rc=$?
  pcpushed "$rc" "$out"; kill -- "-$E"
}

# Bugs (#1106, #2013): `foreman.sh ask <project> setup pack-commit yes` hit its time limit after its commit, in the
# push, and the engine was left stopped (state T); the push it ran was dropped at the ask's end. The case runs the real
# ask: what a direct call of packcommit cannot show is that the push, in a session of its own, outlives the ask and
# holds none of its output open, so the ask returns at once, and that the ask leaves no process of the engine stopped.
t_packcommitask() {
  local out rc st
  R=$T/$CASE/main; mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$R" '{records: [{repo: "main", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not written"
  pcslowpush
  # The record's own checkout's engine (a pack with no plugin key runs it, as lib.sh ask says): this one.
  mkdir -p "$R/conveyor" && printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$SRC/conveyor.sh" > "$R/conveyor/conveyor.sh" || fail "the record's engine was not made"
  out=$(cd "$T/$CASE" && unset CONVEYOR_FOREMAN_ASK && CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_MAIN=$R ASK_LIMIT=20 \
    bash "$SRC/foreman/foreman.sh" ask main setup pack-commit yes 2>&1); rc=$?
  pcpushed "$rc" "$out"
  st=$(p_stoppedtree "$E"); kill -CONT -- "-$E" 2>/dev/null; kill -- "-$E"
  [ -z "$st" ] || fail "the ask left the engine's processes stopped (state T): $st"
}

# Bug: with another branch checked out, the pack is committed there, or a question is asked.
t_packcommitbranch() {
  packsetup; local out
  git -C "$R" switch -q -c feature || fail "the branch was not made"
  out=$(loop setup pack-commit 2>&1) && fail "the ask on another branch exited 0: $out"
  grep -q 'has feature checked out, not the default branch main: the pack is not committed' <<<"$out" && ! grep -q '^ask:' <<<"$out" \
    || fail "the other branch was not said, or a question was asked: $out"
  out=$(loop setup pack-commit yes 2>&1) && fail "yes on another branch exited 0: $out"
  [ "$(git -C "$R" rev-parse HEAD)" = "$HEAD0" ] && others || fail "yes on another branch committed"
}

# Bug: commands/setup.md told the session to add --foreman, --pin or --survey to every setup command, step 3's
# pack-commit too, which refuses them (exit 2), so the question was never asked. setup.md is instructions to a Claude
# session, so no behaviour of it can run here: the case runs pack-commit as it was told to, and reads the text.
# Each flag's own sentence is checked, not a count of lines: a count failed when a new flag (--test-progress) was added
# and passed when one flag's sentence went while another was added, or when a sentence wrapped across two lines.
t_packcommitflags() {
  packsetup; local out page f
  out=$(loop setup pack-commit --foreman 2>&1); [ $? -eq 2 ] || fail "pack-commit took --foreman: $out"
  ! grep -q 'every setup command' "$SRC/../commands/setup.md" || fail "setup.md adds its flags to every setup command"
  page=$(tr '\n' ' ' < "$SRC/../commands/setup.md" | tr -s ' ')
  for f in foreman pin survey test-progress lint size serena lean-settings matt-skills; do
    grep -qiE -- "add \`--${f}[ \`][^.]*to each run of step 1's setup command" <<<"$page" \
      || fail "setup.md does not add --$f to each run of step 1's setup command"
  done
  grep -q '^`setup pack-commit` in step 3: it takes no other argument' "$SRC/../commands/setup.md" \
    || fail "setup.md does not say that setup pack-commit in step 3 takes no other argument"
}

# Bug: a pack with a conflict is committed with its conflict marks, or a question is asked.
t_packcommitconflict() {
  packsetup; local out
  git -C "$R" reset -q --hard && git -C "$R" add .conveyor/project.json && git -C "$R" commit -qm pack \
    && git -C "$R" switch -q -c other && tune '.owner.name = "Lee"' && git -C "$R" commit -qam lee \
    && git -C "$R" switch -q main && tune '.owner.name = "Kim"' && git -C "$R" commit -qam kim || fail "the fixture was not made"
  git -C "$R" merge -q other > /dev/null 2>&1 && fail "the merge did not conflict"
  out=$(loop setup pack-commit yes 2>&1) && fail "yes on a conflict exited 0: $out"
  grep -q 'project.json has a conflict' <<<"$out" && ! grep -q '^ask:' <<<"$out" || fail "the conflict was not said: $out"
  [ "$(git -C "$R" log -1 --format=%s)" = kim ] && git -C "$R" rev-parse -q --verify MERGE_HEAD > /dev/null || fail "the conflict was committed"
}
