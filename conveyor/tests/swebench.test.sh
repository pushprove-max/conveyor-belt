#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `conveyor.sh bench swe` (bench/swe.sh), the SWE-bench Verified benchmark. A fake dataset of 2 tiny tasks
# and a stub harness (CONVEYOR_BENCH_PYTHON) stand in for the real ones; the engine versions are two commits of a
# fixture engine (CONVEYOR_BENCH_SOURCE) whose `run` builds the sandbox's one issue as the commit says. The arms are
# the fixture's (CONVEYOR_BENCH_ARMS: stub arms and the real conveyor and solo arms with nothing to install), and a
# stand-in for Docker runs each container's commands on this machine. No model call and no download: the test stubs
# answer for claude.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/swebench.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: `swe n` takes other tasks than the first n of the pinned order (so `swe 5` is not the start of `swe 20`), runs a
# task again that the same engine commit already ran, takes an n past the list or none of 1 to 500, or keeps no
# per-task sessions, tokens and minutes or no per-run resolved count with its engine commit.
t_swepresets() {
  swe; local first second out
  { read -r first; read -r second; } < <(sweorder)
  out=$(loop bench swe 1 2>&1) || fail "swe 1 failed: $out"
  [ "$(cat "$SWE_FX/log")" = "B SWE-bench $first" ] || fail "swe 1 did not build the first task of the pinned order ($first) with main's engine: $(cat "$SWE_FX/log")"
  # Bug (#1454 R148): the worst case left out the retry of a review that ended with no verdict: each of the 4 runs twice.
  grep -q "Expected: about 2 sessions (worst case 12)" <<<"$out" || fail "the run did not say the sessions expected before it began (worst case: build, 3 reviews, 2 fixes, a test fix and its review, each review run twice): $out"
  # Bug: every sandbox's checkout was named main, so the benchmarks of two projects running at once took one project
  # name, main, and shared one machine slot file (lib/pick.sh), each loop leaving the other's cards out of its count.
  [ "$(cat "$SWE_FX/rtag")" = "swe-${R##*/}" ] || fail "the sandbox's loop does not take a name of this project's own: $(cat "$SWE_FX/rtag" 2>&1)"
  out=$(loop bench swe 2 2>&1) || fail "swe 2 failed: $out"
  [ "$(sed -n 2p "$SWE_FX/log")" = "B SWE-bench $second" ] && [ "$(wc -l < "$SWE_FX/log")" = 2 ] || fail "swe 2 did not reuse the first task's result and build only the second: $(cat "$SWE_FX/log")"
  grep -q "1/2 $first: resolved (reused)" <<<"$out" || fail "swe 2 did not say the first task was reused: $out"
  jq -e --arg e "$EB" '.sessions == 2 and .tokens == 440 and (.minutes | type) == "number" and .engine == $e and .resolved' "$B"/results/*-"$EB/$first.json" > /dev/null \
    || fail "the task's result holds no sessions, tokens, minutes or engine: $(cat "$B"/results/*-"$EB/$first.json")"
  [ "$(tail -n 1 "$B/runs.jsonl" | jq -c --arg e "$EB" '[.n, .resolved, .engine == $e, .state]')" = '[2,1,true,"done"]' ] || fail "the run's line is not 1 of 2 resolved with its engine: $(tail -n 1 "$B/runs.jsonl")"
  grep -q "Resolved 1 of 2 with engine main ($EB)" <<<"$out" || fail "the run did not end with its resolved count and engine commit: $out"
  out=$(loop bench swe 3 2>&1) && fail "an n past the task list was taken: $out"
  out=$(loop bench swe 501 2>&1); [ $? = 2 ] || fail "n 501 was not refused as a wrong argument: $out"
  # The Board's tab reads the presets, the last run and the versions a run can pick from the snapshot (the results it
  # reads with bench swe history: t_swehistory).
  [ "$(jq -c .presets "$SRC/bench/swe.json")" = '[1,5,20,50]' ] \
    && [ "$(loop snapshot --fresh | jq -c '[.bench.presets, .bench.live.state, (.bench.versions | map(.name))]')" = '[[1,5,20,50],"done",["main","v1.0.0"]]' ] \
    || fail "the snapshot does not carry the Benchmarks tab's presets, last run and versions: $(loop snapshot --fresh | jq -c .bench)"
  # A run whose process was killed with no end written is not shown running for good, nor at a step (#643).
  jq -c '.live.state = "running" | .live.pid = 2147483646 | .live.active = {arm: "conveyor", task: "t", phase: "Building"}' "$B/board.json" > "$B/b.new" && mv "$B/b.new" "$B/board.json"
  [ "$(loop snapshot --fresh | jq -c '.bench.live | [.state, .active]')" = '["stopped",null]' ] || fail "a run whose process is gone is shown running"
}

# Bug (#1014): the snapshot's versions were board.json's, written only by a benchmark run: before any run the
# Benchmarks tab listed none, and a release made since the last run, or a new main, never showed.
t_sweversnow() {
  swe; local o head
  o=$(loop snapshot --fresh | jq -c .bench) && [ "$o" = "$(jq -nc --arg a "$EA" --arg b "$EB" '{versions: [{name: "main", commit: $b}, {name: "v1.0.0", commit: $a}]}')" ] \
    || fail "before any run the snapshot's bench part does not list the versions: $o"
  # A board.json as the last run left it, with that run's list (main at v1.0.0 only): the list now must replace it.
  mkdir -p "$B" && jq -nc --arg a "$EA" '{presets: [1], live: {state: "done"}, versions: [{name: "main", commit: $a}, {name: "v1.0.0", commit: $a}]}' > "$B/board.json"
  swerelease v1.1.0; head=$(git -C "$SWE_FX/eng.git" rev-parse main)
  o=$(loop snapshot --fresh | jq -c '.bench') && [ "$(jq -c '[.presets, .live.state]' <<<"$o")" = '[[1],"done"]' ] && o=$(jq -c .versions <<<"$o") \
    && [ "$(jq -c 'map(.name)' <<<"$o")" = '["main","v1.1.0","v1.0.0"]' ] \
    && [ "$o" = "$(loop bench swe versions 2>&1)" ] && [ "$(jq -r '.[0:2] | map(.commit) | unique[]' <<<"$o")" = "$head" ] \
    || fail "with no run since, the snapshot does not replace the last run's list with the new release, and main at its head, as bench swe versions does, keeping the run's other parts: $o"
}
# Bug (#1014): with no source set, the versions are the engine checkout's origin's. The snapshot reads them from the
# checkout itself, with no network call (its origin here is a URL no test reaches): a release tag made there shows at
# once, and main is origin/main, not a local main ahead of it. The function is called on a clone standing in for the
# checkout (HERE).
t_sweverslocal() {
  swe; local w=$T/$CASE/eng o
  git clone -q "$SWE_FX/eng.git" "$w" && mkdir -p "$w/conveyor" && git -C "$w" tag -a -m r v1.1.0 \
    && git -C "$w" commit -q --allow-empty -m 'not pushed' && git -C "$w" remote set-url origin https://example.com/eng.git || fail "the checkout was not made"
  o=$(unset CONVEYOR_BENCH_SOURCE; export HERE=$w/conveyor RTAG=x; . "$SRC/bench/swe.sh" && swe_versionsnow) \
    && [ "$o" = "$(jq -nc --arg a "$EA" --arg b "$EB" '[{name: "main", commit: $b}, {name: "v1.1.0", commit: $b}, {name: "v1.0.0", commit: $a}]')" ] \
    || fail "the checkout's tags and origin/main were not read: $o"
}
# Bug (#1422, R38): `bench swe versions` read a release tag the checkout had not fetched, and the snapshot (which reads
# the checkout's own tags) still left it out. The origin is a URL no test reaches, so a git in front of the path sends
# ls-remote to the fixture's folder; the release is made there after the checkout was cloned. The tag stays in the
# next UTC hour, when the read's key no longer matches.
t_sweversfetched() {
  swe; local w=$T/$CASE/eng o
  git clone -q "$SWE_FX/eng.git" "$w" && mkdir -p "$w/conveyor" && git -C "$w" remote set-url origin https://example.com/eng.git || fail "the checkout was not made"
  mkdir -p "$T/$CASE/gitbin" && printf '#!/usr/bin/env bash\n[ "$1" != ls-remote ] || set -- ls-remote "$SWE_FX/eng.git" "${@:3}"\nPATH=${PATH#*gitbin:} exec git "$@"\n' > "$T/$CASE/gitbin/git" \
    && chmod +x "$T/$CASE/gitbin/git" || fail "the git stand-in was not made"
  swerelease v1.1.0
  o=$(unset CONVEYOR_BENCH_SOURCE; export HERE=$w/conveyor RTAG=x CONVEYOR_NOW=1700000000 PATH=$T/$CASE/gitbin:$PATH; . "$SRC/bench/swe.sh" \
    && swe_versionsnow | jq -c 'map(.name)' && swe_versions > /dev/null && swe_versionsnow | jq -c 'map(.name)' \
    && CONVEYOR_NOW=1700003600 swe_versionsnow | jq -c 'map(.name)') \
    && [ "$o" = $'["main","v1.0.0"]\n["main","v1.1.0","v1.0.0"]\n["main","v1.1.0","v1.0.0"]' ] \
    || fail "the snapshot's versions do not list v1.1.0 after bench swe versions read it (in that hour and the next), though the checkout has not fetched it: $o"
}
# Bug (#1014): the snapshot never read a source named by URL. It reads it now, so the read must stay cheap: the list
# is kept for the hour and read again after it, and a source that cannot be reached leaves the last list. The URL is
# rewritten to the fixture's folder (insteadOf), so no network is used.
t_sweversurl() {
  swe; local o
  export CONVEYOR_BENCH_SOURCE=https://example.com/eng.git GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=url.file://$SWE_FX/eng.git.insteadOf \
    GIT_CONFIG_VALUE_0=https://example.com/eng.git CONVEYOR_NOW=1700000000
  o=$(loop snapshot --fresh | jq -c '.bench.versions | map(.name)') && [ "$o" = '["main","v1.0.0"]' ] || fail "the URL source's versions were not read: $o"
  swerelease v1.1.0
  o=$(loop snapshot --fresh | jq -c '.bench.versions | map(.name)') && [ "$o" = '["main","v1.0.0"]' ] || fail "the URL source was read again within the hour: $o"
  o=$(CONVEYOR_NOW=1700003600 loop snapshot --fresh | jq -c '.bench.versions | map(.name)') && [ "$o" = '["main","v1.1.0","v1.0.0"]' ] \
    || fail "the URL source was not read again in the next hour: $o"
  mv "$SWE_FX/eng.git" "$SWE_FX/gone.git"
  o=$(CONVEYOR_NOW=1700007200 loop snapshot --fresh | jq -c '.bench.versions | map(.name)') && [ "$o" = '["main","v1.1.0","v1.0.0"]' ] \
    || fail "a source that cannot be reached dropped the last list read: $o"
}

# Bug (#1479): a source that could not be read took the last list kept, whatever source it came from, and saved it
# under its own key; the list of another source then showed as this one's in the next hour. The fork's list is read
# by swe_versions; then a source that does not exist is read in the same hour, and must not take that list.
t_sweversother() {
  swe; local o
  o=$(export HERE=$SRC RTAG=x CONVEYOR_BENCH_SOURCE=$SWE_FX/eng.git CONVEYOR_NOW=1700000000; . "$SRC/bench/swe.sh" && swe_versions | jq -c 'map(.name)') \
    && [ "$o" = '["main","v1.0.0"]' ] || fail "the first source's versions were not read: $o"
  o=$(export HERE=$SRC RTAG=x CONVEYOR_BENCH_SOURCE=file://$T/$CASE/none.git CONVEYOR_NOW=1700000000; . "$SRC/bench/swe.sh" && swe_versionsnow; jq -c '.versions' "$SWE_DIR/versions.json")
  [ "$o" = null ] || fail "a source that cannot be read took the list of another source: $o"
}

# Bug: the dataset's rows an earlier harness kept (raw.<revision>.jsonl, with the reference fixes and hidden tests)
# stayed in the state folder, readable by a card's sessions, when the task list of that revision was already made.
t_sweoldraw() {
  swe; local rev out; rev=$(jq -r .revision "$SRC/bench/swe.json")
  # The earlier list's tasks have no cmd (the test command run in the task's container), as an earlier harness made it.
  mkdir -p "$B" && "$SWE_FX/py" - tasks d r "$B/t" && jq -c 'del(.cmd)' "$B/t" > "$TL" && echo REFFIX > "$B/raw.$rev.jsonl" && echo REFFIX > "$B/raw.older.jsonl" \
    || fail "the earlier run's files were not made"
  out=$(loop bench swe 3 2>&1); [ $? = 2 ] || fail "an n past the task list was not refused: $out"
  [ -z "$(ls "$B"/raw.*.jsonl 2>/dev/null)" ] || fail "the dataset's rows an earlier harness kept are still in the state folder: $(ls "$B")"
  # Bug: the list kept from before was used, and every conveyor arm's card got an empty test command.
  jq -se 'length == 2 and all(.cmd == "true")' "$TL" > /dev/null || fail "a task list with no test commands was not made again: $(cat "$TL")"
  # Bug: a list kept from before with no env (the commands that start the task's environment) gave every conveyor
  # arm's card a one-file test command run outside that environment.
  jq -c 'del(.env)' "$TL" > "$B/t" && mv -f "$B/t" "$TL" || fail "the list with no env was not made"
  out=$(loop bench swe 3 2>&1); [ $? = 2 ] || fail "an n past the task list was not refused: $out"
  jq -se 'length == 2 and all(.env == "source \"$SWE_FX/activate\"")' "$TL" > /dev/null || fail "a task list with no env was not made again: $(cat "$TL")"
}

# Bug: a task whose Docker image cannot be fetched or built is counted as failed (or stops the run) instead of being
# reported as not run, with no result kept, so the next run tries it again.
t_swenotrun() {
  swe; local first second out
  { read -r first; read -r second; } < <(sweorder)
  echo "img-$first" > "$SWE_FX/broken"
  out=$(loop bench swe 2 2>&1) || fail "the run failed: $out"
  grep -q "1/2 $first: not run: its Docker image could not be fetched or built" <<<"$out" || fail "the task with no image was not reported as not run: $out"
  ! compgen -G "$B/results/*-$EB/$first.json" > /dev/null && compgen -G "$B/results/*-$EB/$second.json" > /dev/null || fail "a result was kept for the task not run, or none for the other"
  grep -q "Resolved 0 of 2 .*not run: 1\." <<<"$out" || fail "the run's total does not set the task not run apart: $out"
  [ "$(cat "$SWE_FX/log")" = "B SWE-bench $second" ] || fail "the task with no image was built: $(cat "$SWE_FX/log")"
}

# Bug: --engine builds with main's engine whatever it names, or a release is not taken by its name; results of two
# engine commits are kept apart, each with its release's name.
t_sweengine() {
  swe; local out
  out=$(loop bench swe 1 --engine v1.0.0 2>&1) || fail "the run on v1.0.0 failed: $out"
  out=$(loop bench swe 1 --engine "$EB" 2>&1) || fail "the run on a commit failed: $out"
  [ "$(cut -d ' ' -f 1 "$SWE_FX/log" | tr '\n' ' ')" = 'A B ' ] || fail "the tasks were not built with the engines named: $(cat "$SWE_FX/log")"
  [ "$(cat "$B"/results/*-"$EA"/*.json | jq -r .version)" = v1.0.0 ] || fail "the result of the release does not name it"
  out=$(loop bench swe results 2>&1); grep -q "^v1.0.0 ${EA:0:12}: 1 of 1 resolved" <<<"$out" && grep -q "^main ${EB:0:12}: 1 of 1 resolved" <<<"$out" \
    && grep -q "with 1 task only a total break shows" <<<"$out" || fail "the two engines' results are not shown side by side with the noise line: $out"
  if out=$(loop bench swe 1 --engine v9.9.9 2>&1); then fail "a version that is not released was taken: $out"; fi
}

# Bug: diff does not find the task that flipped, the step where the two runs went apart, or the engine commits that
# changed that step; or its explanation is not the model's reading of those facts alone.
t_swediff() {
  swe; local out
  loop bench swe 2 --engine v1.0.0 > /dev/null 2>&1 && loop bench swe 2 > /dev/null 2>&1 || fail "the two runs failed"
  # Bug: a narration call that failed gave a reading or kept a cache file, so the next diff never asked again.
  echo 1 > "$STUB/claude-rc"
  out=$(loop bench swe diff v1.0.0 main --json 2>&1) && jq -e '.flipped[0] | has("reading") and .reading == null' <<<"$out" > /dev/null && ! compgen -G "$B/diff/*/*/proj__a-1.txt" > /dev/null \
    || fail "a failed narration did not fall back to a null reading with no cache file: $out"
  rm "$STUB/claude-rc"; echo 'B blocked at review after two NO-GO findings' > "$STUB/claude-answer"
  # The caller's shell has auto memory on, so only the narrator's own setting can turn it off.
  out=$(unset CLAUDE_CODE_DISABLE_AUTO_MEMORY; loop bench swe diff v1.0.0 main --json 2>&1) || fail "diff failed: $out"
  [ "$(jq -c '[.flipped[].task, .flipped[0].apart, .same, .a.totals.resolved, .b.totals.resolved, .withinNoise]' <<<"$out")" = '["proj__a-1","review",["proj__b-2"],2,1,true]' ] \
    || fail "diff did not name the flipped task, the review step and the totals: $out"
  jq -e --arg c "${EB:0:7}" '.flipped[0].changes | map(.title) == ["review: stricter findings"] and (.[0].commit | startswith($c))' <<<"$out" > /dev/null \
    || fail "diff did not name the engine commit that changed the review stage: $(jq -c .flipped[0].changes <<<"$out")"
  # Bug (#1177): the Board's Versions said no step changed when no task flipped: diff named a changed step only for a
  # flipped task. B's commit changes lib/review.sh, which the review stage and the fix stage (rereview) reach.
  [ "$(jq -c .steps <<<"$out")" = '["review","fix"]' ] || fail "diff does not name the stages whose engine files changed: $(jq -c .steps <<<"$out")"
  # Bug: findings came from the reason alone, which the record cuts short, not the NO-GO review's tail (its second line here).
  jq -e '.flipped[0] | .b.findings == ["[P1] x.py:1 the fix is wrong", "[P1] x.py:1 still wrong\n[P2] y.py:2 past the cut reason"] and .b.fixRounds == 1 and (.reading | startswith("B blocked at review"))' <<<"$out" > /dev/null \
    || fail "the flipped task's facts or the model's reading are missing: $(jq -c .flipped[0] <<<"$out")"
  # Bug: every step's tail was saved, test output and GO reviews too, though Compare reads only a NO-GO review's.
  cat "$B"/results/*-"$EB"/*.json | jq -se '[.[].steps[] | select(has("tail")) | .step + " " + .result] == ["review NO-GO"]' > /dev/null \
    || fail "a tail was kept other than the NO-GO review's: $(cat "$B"/results/*-"$EB"/*.json | jq -sc '[.[].steps[] | select(has("tail"))]')"
  # Bug: the judge sessions on B's two reviews were left out of the task's sessions (build, 2 reviews, a fix: 4).
  jq -e '.flipped[0].b.sessions == 6' <<<"$out" > /dev/null || fail "the judge's sessions are not counted: $(jq -c .flipped[0].b <<<"$out")"
  grep -q '"apart":"review"' "$STUB/ask-brief" || fail "the model was not given the facts: $(cat "$STUB/ask-brief")"
  # Bug (#2598): the narration ran a bare claude -p, which loads the user's tools, settings, MCP servers and memory
  # and keeps a session, for a text answer; or it ran with auto memory on, or not in print mode; or --tools or
  # --setting-sources got a value that is not empty, such as " " (the stub logs each argument quoted, so '' is empty).
  local a; a=$(tail -n 1 "$STUB/ask-args")
  [[ $a == 'memory:1 -p '* && " $a " == *" --tools '' "* && " $a " == *" --setting-sources '' "* && " $a " == *' --strict-mcp-config '* && " $a " == *' --no-session-persistence '* ]] \
    || fail "the narration call is not isolated: claude $a"
  [ "$(cat "$B"/diff/*/*/proj__a-1.txt)" = 'B blocked at review after two NO-GO findings' ] || fail "the reading was not cached: $(ls -R "$B/diff" 2>&1)"
  # Bug: a cached reading was asked for again. The next answer differs, so the reading shown must be the cached one.
  echo 'a new reading' > "$STUB/claude-answer"
  out=$(loop bench swe diff v1.0.0 main 2>&1) && [ "$(wc -l < "$STUB/ask-args")" = 2 ] && grep -q "The model's reading (from the facts above only): B blocked" <<<"$out" || fail "the text form does not label the reading: $out"
  # Bug: the text form gave only a count of the tasks that stayed the same, not which they are.
  grep -q "The same in both: 1 task(s): proj__b-2\. Flipped: 1\." <<<"$out" || fail "the text form does not name the tasks that stayed the same: $out"
}

# Bug: --solo runs Conveyor's rounds, or is kept with an engine's results; it is one Claude session on the issue.
t_swesolo() {
  swe; local out first
  first=$(sweorder | head -n 1)
  echo 'echo fixed > x.py; command -v gh > "$STUB/solo-gh"; cat "$HOME/.claude/.credentials.json" > "$STUB/solo-acct"; echo "${CLAUDE_CONFIG_DIR:-none}" > "$STUB/solo-dir"' > "$STUB/build"
  # The builder is set to a named account (`control account`), and the caller's shell is on another login.
  export CLAUDE_CONFIG_DIR=$T/$CASE/inherited; mkdir -p "$T/$CASE/acct1" "$CLAUDE_CONFIG_DIR"
  echo FIRST-LOGIN > "$T/$CASE/acct1/.credentials.json"; echo INHERITED-LOGIN > "$CLAUDE_CONFIG_DIR/.credentials.json"
  jq -cn --arg a "$T/$CASE/acct1" '{accounts: [{name: "first", configDir: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -c '.account = "first"' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(loop bench swe 1 --solo 2>&1) || fail "the solo run failed: $out"
  # Bug: the solo session ran on the login it inherited, not on the builder's account that the usage guard reads.
  # Its container is given a copy of that account's login in its own home, and no folder of the host.
  [ "$(cat "$STUB/solo-acct")" = FIRST-LOGIN ] && [ "$(cat "$STUB/solo-dir")" = none ] \
    || fail "the solo session did not run on a copy of the builder's account: $(cat "$STUB/solo-acct" "$STUB/solo-dir")"
  # Bug: the session ran on the host, where the dataset's reference patches and hidden tests are in reach. Its
  # container mounts the task's sandbox alone; the CLI's own confinement cannot run here (the claude stub): its
  # arguments are what is checked.
  [ "$(cat "$STUB/solo-gh")" = "$B/work/$first/bin/gh" ] || fail "the solo session was not given the sandbox's gh: $(cat "$STUB/solo-gh")"
  [ "$(grep '^create ' "$SWE_FX/docker.log" | grep -o -- '-v [^ ]*' | tr '\n' ' ')" = "-v $B/work/$first:$B/work/$first " ] \
    || fail "the container mounts more of the host than the task's sandbox: $(grep '^create ' "$SWE_FX/docker.log")"
  # Docker's own confinement is taken off a conveyor arm's container only, for Codex's sandbox (swe_box).
  ! grep '^create ' "$SWE_FX/docker.log" | grep -qE -- '--security-opt|--cap-add' || fail "the solo arm's container runs with Docker's confinement off: $(grep '^create ' "$SWE_FX/docker.log")"
  local a; a=$(tail -n 1 "$STUB/sessions")
  [[ $a == *'--permission-mode dontAsk'* && $a == *'--tools Read,Grep,Glob,Edit,Write '* && $a == *"Edit(/$B/work/$first/swe-${R##*/}/**)"* \
    && $a == *'--setting-sources  --strict-mcp-config'* && $a != *bypassPermissions* ]] \
    || fail "the solo session is not held to its sandbox's files with no shell: $a"
  [ ! -s "$SWE_FX/log" ] && [ "$(wc -l < "$STUB/sessions")" = 1 ] || fail "the solo run did not take one Claude session and no engine"
  jq -e '.arm == "solo" and .model == "m" and .sessions == 1 and .tokens == 35 and .resolved and .engine == null' "$B"/results/solo-m-*/"$first.json" > /dev/null \
    || fail "the solo result is not one session's: $(cat "$B"/results/solo-m-*/"$first.json" 2>&1)"
  grep -q 'Fix x.py for' "$STUB/brief" || fail "the session was not given the issue"
  # Bug: the Board read the solo key board.json kept from its last run, so after the builder's model changed it
  # counted the old model's results as reused and showed no sessions for a run that builds every task.
  jq -c '.model = {cli: "claude", model: "claude-haiku-5-5"}' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  [ "$(loop snapshot --fresh | jq -r .bench.soloKey)" = solo-claude-haiku-5-5 ] || fail "the snapshot's solo key is not the builder's model in force: $(loop snapshot --fresh | jq -c .bench.soloKey)"
}

# Bugs: an arm whose command failed in a trial was skipped as a task not run (the owner's rule: an arm that does not
# fire fails that task), or its change was graded as if the arm had worked; and the failed session's stderr kept its
# credential and address in the results and the Board's snapshot. (A command that failed on its login is not run:
# swebenchgrade.test.sh's t_swesolologin.)
t_swesolofail() {
  swe; local out first
  first=$(sweorder | head -n 1)
  # A credential and an address, made here so that this file holds neither. The session changes x.py as a fix would.
  printf 'sk-ant-oat01-%s\n' "$(printf 'Ab9x%.0s' {1..10})" > "$STUB/secret"; echo "contact: ops${AT}corp-mail.test" > "$STUB/mail"
  echo 'echo fixed > x.py; { echo "Authorization: Bearer $(cat "$STUB/secret")"; cat "$STUB/mail"; } >&2
echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 500 Internal server error\"}"; exit 1' > "$STUB/build"
  out=$(loop bench swe 1 --solo 2>&1) || fail "the solo run failed: $out"
  grep -q "1/1 $first: unresolved (its command failed (exit 1): Authorization: Bearer \[left out\] \[a line left out: email\] API Error: 500 Internal server error)$" <<<"$out" \
    && grep -q "Resolved 0 of 1 with Claude alone; not run: 0\." <<<"$out" || fail "the failed session was not counted as the arm's failure, with its words and no credential: $out"
  jq -e '.fired == false and .resolved == false and (.why | startswith("its command failed"))' "$B"/results/solo-m-*/"$first.json" > /dev/null \
    && [ ! -e "$SWE_FX/graded" ] || fail "the failed trial was not kept as not fired, or its change was graded: $(cat "$B"/results/solo-m-*/"$first.json" 2>&1)"
  [ -s "$B/board.json" ] && [ -s "$B/live.json" ] || fail "the run left no Board record to check"
  ! grep -rqF -e "$(cat "$STUB/secret")" -e "corp-mail" "$B/board.json" "$B/live.json" "$B/results" || fail "the results or the Board's record hold the credential or the address"
  out=$(loop bench swe results 2>&1); grep -q "^Claude alone (m): 0 of 1 resolved (1 did not fire)" <<<"$out" || fail "the results do not count the trial that did not fire: $out"
}

# Bug: a run starts while the project's usage guard is reached.
t_sweguard() {
  swe; local out
  jq -c '.guard = 50' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":90}}"' loop bench swe 1 2>&1) && fail "a run started at the usage guard: $out"
  grep -q 'the usage guard is reached' <<<"$out" && [ ! -s "$SWE_FX/log" ] || fail "the refusal does not name the guard, or a task was built: $out"
  # Bug: a paused project read as "paused", not "paused by guard", so a run (here Claude alone) started past its guard.
  jq -c '.mode = "pause"' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":90}}"' loop bench swe 1 --solo 2>&1) && fail "a solo run started at the usage guard of a paused project: $out"
  grep -q 'the usage guard is reached' <<<"$out" && [ ! -s "$STUB/sessions" ] || fail "the refusal does not name the guard, or a session ran: $out"
  # Bug: an explicit preflight started its Claude session on the trivial task past the guard.
  out=$(CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":90}}"' loop bench swe arms check solo 2>&1) && fail "a preflight ran at the usage guard: $out"
  grep -q 'the usage guard is reached' <<<"$out" && [ ! -s "$STUB/sessions" ] || fail "the refusal does not name the guard, or a session ran: $out"
}
# Bug (#1223): the bench kept only whether the usage guard was reached, and no size of a task's image, so the Board could
# not say the share of the week left (Live run, Plan) nor the image's size (Task page). A run keeps the guard's share left
# when it starts and after each trial, history gives it now, and each result keeps its task image's size.
t_sweweek() {
  swe; local out first; first=$(sweorder | head -n 1)
  export CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":69}}"'
  jq -c '.guard = 98' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(loop bench swe 1 --arm conveyor 2>&1) || fail "the run failed: $out"
  [ "$(tail -n 1 "$B/runs.jsonl" | jq -c '[.weekStart, .weekLeft]')" = '[{"conveyor":31,"agent":null,"shared":false},{"conveyor":31,"agent":null,"shared":false}]' ] \
    || fail "the run's line does not keep the guard's share of the week left (69% used, a conveyor arm only): $(tail -n 1 "$B/runs.jsonl")"
  [ "$(jq -c .imageBytes "$B"/results/*/"$first.json")" = 4100000000 ] || fail "the result keeps no size of the task's image: $(cat "$B"/results/*/"$first.json")"
  [ "$(loop bench swe history | jq -c '[.weekLeft, .runs[0].cols[0].ran]')" = '[{"conveyor":31,"agent":31,"shared":true,"stop":2},1]' ] \
    || fail "history does not give the share of the week each guard has left (one login for both), the share left at which the guard stops (98% used: 2), or the trials the run's arm ran: $(loop bench swe history | jq -c '.weekLeft')"
  [ "$(loop bench swe show "$(tail -n 1 "$B/runs.jsonl" | jq -r .id)" | jq -c '[.run.weekLeft.conveyor, .tasks[0].cells[0].imageBytes]')" = '[31,4100000000]' ] \
    || fail "show does not give the run's share of the week left and the task's image size"
  # Bug (#1226): with the guard off history sent stop 0, which the Board read as a guard that stops at 0% left.
  jq -c '.guard = null' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  [ "$(loop bench swe history | jq -c .weekLeft.stop)" = '"off"' ] \
    || fail "history does not say the guard is off with stop \"off\": $(loop bench swe history | jq -c '.weekLeft')"
}
# Bug (#1225): with a Claude reviewer on an account of its own, shared was false whenever the guard read two accounts. With
# the builder's account at the higher use, both guards read that account, so the Board took one drop of the week as the use
# of the Conveyor arms' trials and again as that of the other arms' trials. Shared is true when the guard of the Conveyor
# arms takes the builder's account, and false when it takes the review account.
t_sweweekshared() {
  swe; local out
  mkdir -p "$T/$CASE/rev" && jq -c --arg r "$T/$CASE/rev" '.accounts += [{name: "rev", configDir: $r}]' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/$CASE/h.new" \
    && mv "$T/$CASE/h.new" "$XDG_CONFIG_HOME/conveyor/host.json" && jq -c '.reviewer = {model: "m", cli: "claude"} | .reviewAccount = "rev"' "$ST/control.json" > "$ST/c.new" \
    && mv "$ST/c.new" "$ST/control.json" && tune '.tunables += {limitTtl: 0}' || fail "the review account was not set"
  export CONVEYOR_LIMIT_CMD='cat "$CLAUDE_CONFIG_DIR/use.json"'
  echo '{"seven_day":{"utilization":68}}' > "$T/$CASE/acct/use.json"; echo '{"seven_day":{"utilization":60}}' > "$T/$CASE/rev/use.json"
  out=$(loop bench swe history 2>&1 | jq -c '.weekLeft | del(.stop)')
  [ "$out" = '{"conveyor":32,"agent":32,"shared":true}' ] || fail "builder's account 68% used, the review account 60%: the guards do not read one account: $out"
  echo '{"seven_day":{"utilization":72}}' > "$T/$CASE/rev/use.json"
  out=$(loop bench swe history 2>&1 | jq -c '.weekLeft | del(.stop)')
  [ "$out" = '{"conveyor":28,"agent":32,"shared":false}' ] || fail "builder's account 68% used, the review account 72%: the guards read one account: $out"
}
# Bug: Claude's usage guard held back an arm with only a Codex login: its preflight and its run refused to start.
t_swecodexguard() {
  swe; local out
  jq -c '.guard = 50' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  export CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":90}}"'
  out=$(loop bench swe 1 --arm stub-codex 2>&1) && grep -q "Resolved .* of 1 with " <<<"$out" && ! grep -q 'usage guard' <<<"$out" \
    || fail "a Codex-only run was held back by Claude's guard: $out"
  out=$(loop bench swe arms check stub-codex 2>&1) && grep -q '^stub-codex: ready$' <<<"$out" || fail "a Codex-only preflight was held back by Claude's guard: $out"
}
# Bug: with Codex in both seats the guard read no account, so a solo run started its Claude session on the builder's
# named account (`control account`) past that account's limit.
t_swesologuard() {
  swe; local out
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct1"
  jq -cn --arg a "$T/$CASE/acct1" '{accounts: [{name: "first", configDir: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -c '.guard = 50 | .account = "first" | .model = {cli: "codex", model: "x", effort: null} | .reviewer = {cli: "codex", model: "x", effort: "low"}' \
    "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  # Only the named account is at its limit.
  out=$(CONVEYOR_LIMIT_CMD='u=10; [ "$CLAUDE_CONFIG_DIR" != "'"$T/$CASE/acct1"'" ] || u=90; echo "{\"seven_day\":{\"utilization\":$u}}"' loop bench swe 1 --solo 2>&1) \
    && fail "a solo run started on an account at the usage guard: $out"
  grep -q 'the usage guard is reached' <<<"$out" && [ ! -s "$STUB/sessions" ] || fail "the refusal does not name the guard, or a session ran: $out"
}

# Bugs: a graded patch the harness found unresolved was reported as not run and kept no result, so the next run built
# it again; the grade was not told which dataset and revision hold the task; the worst case left out the judge's sessions, and the fix of a failed test
# step with its review and judge; and with one task a complete
# flip was called within the noise.
t_swewrong() {
  swe; local first out
  first=$(sweorder | head -n 1)
  jq -c '.judgeOn = true' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(loop bench swe 1 --engine v1.0.0 2>&1) || fail "the run on v1.0.0 failed: $out"
  grep -q "Expected: about 2 sessions (worst case 16)" <<<"$out" || fail "the worst case leaves out a judge session for each of the 4 reviews, the test fix and its review, or each review's retry: $out"
  echo "$first" > "$SWE_FX/wrong"
  out=$(loop bench swe 1 2>&1) || fail "the run on main failed: $out"
  grep -q "1/1 $first: unresolved$" <<<"$out" && jq -e '.resolved == false' "$B"/results/*-"$EB/$first.json" > /dev/null \
    || fail "an unresolved grade was not kept as unresolved: $out"
  out=$(loop bench swe 1 2>&1) && grep -q "1/1 $first: unresolved (reused)" <<<"$out" || fail "the unresolved task was built again: $out"
  [ "$(sort -u "$SWE_FX/graded")" = "$(jq -r '"\(.dataset) \(.revision)"' "$SRC/bench/swe.json") $first" ] \
    || fail "the grade was not told the pinned dataset and revision to read the task's row from: $(cat "$SWE_FX/graded")"
  out=$(loop bench swe diff v1.0.0 main --json 2>&1) && [ "$(jq -c '[.tasks, (.flipped | length), .withinNoise]' <<<"$out")" = '[1,1,false]' ] \
    || fail "a complete flip of one task was called within the noise: $out"
}

# Bug (#326): the Board's Benchmarks tab had no history of the runs, no figures of each arm and no task of a run to
# open; and the snapshot carried every run and result, past its size budget. history gives every run newest first (a
# run whose process is gone shows stopped) with each arm's resolved, not run, sessions and tokens, and the arms with
# their state; show gives one run's tasks in its order, each arm's result and patch; neither is in the snapshot.
t_swehistory() {
  swe; local p o
  mkdir -p "$B/results/stub-a" "$B/results/stub-b" && jq -nc --arg i "img-$(sweorder | head -n 1)" '{id: "proj__b-2", issue: "\nSecond line first\nmore", image: $i}, {id: "proj__a-1", issue: "First task"}' > "$TL" \
    && for p in stub-a/proj__a-1/true/1/7 stub-a/proj__b-2/true/2/5 stub-b/proj__a-1/false/1/3; do IFS=/ read -r a t r s k <<<"$p"
      jq -nc --arg a "$a" --arg t "$t" --argjson r "$r" --argjson s "$s" --argjson k "$k" '{task: $t, arm: $a, key: $a, label: $a, resolved: $r, fired: true, sessions: $s, tokens: $k, minutes: 1, steps: []}' > "$B/results/$a/$t.json"; done \
    && printf '%s\n' 'diff --git a/x.py b/x.py' '--- a/x.py' '+++ b/x.py' '@@ -1 +1 @@' '-bug' '+fixed' > "$B/results/stub-a/proj__a-1.patch" \
    && jq -nc '{id: "r20261117T090000-1", arms: ["stub-a", "stub-b"], cols: [{arm: "stub-a", key: "stub-a"}, {arm: "stub-b", key: "stub-b"}], n: 4, started: "2026-11-17T09:00:00Z", state: "done",
      tasks: [{id: "proj__a-1", arm: "stub-a", result: "resolved"}, {id: "proj__a-1", arm: "stub-b", result: "unresolved"}, {id: "proj__b-2", arm: "stub-a", result: "resolved", reused: true},
        {id: "proj__b-2", arm: "stub-b", result: "not run: its Docker image could not be fetched or built"}]}' > "$B/runs.jsonl" \
    && jq -nc '{id: "r20261117T140000-2", pid: 2147483646, arms: ["stub-a"], cols: [{arm: "stub-a", key: "stub-a"}], n: 1, started: "2026-11-17T14:00:00Z", state: "running", current: "proj__b-2", tasks: []}' > "$B/live.json" \
    || fail "the runs and results could not be written"
  o=$(loop bench swe history 2>&1) || fail "history failed: $o"
  [ "$(jq -c '[(.runs | map([.id, .state, .n])), (.runs[1].cols | map([.arm, .done, .resolved, .notRun, .sessions, .tokens])), (.runs[0] | has("tasks") or has("pid"))]' <<<"$o")" \
    = '[[["r20261117T140000-2","stopped",1],["r20261117T090000-1","done",2]],[["stub-a",2,2,0,3,12],["stub-b",2,0,1,1,3]],false]' ] \
    || fail "history does not give the runs newest first with each arm's figures: $o"
  [ "$(jq -c 'def fp: if . then gsub("[0-9a-f]{12}"; "F") else . end; [(.arms | map(select(.name | IN("solo", "stub-a", "conveyor"))) | map([.name, .state, (.key | fp), (.keyPrefix | fp)])), (.keys | map([.key, .at]))]' <<<"$o")" \
    = '[[["conveyor","ready",null,"F-"],["solo","ready","solo-m-F",null],["stub-a","unchecked","stub-a-F",null]],[["stub-a",[0,1]],["stub-b",[1]]]]' ] \
    || fail "history does not give each arm's state and key, or each key's places in the pinned order: $(jq -c '[.arms, .keys]' <<<"$o")"
  # Bug (#1177): the Board's Task map had no list of the set's tasks to show the ones not run yet by repository.
  [ "$(jq -c .order <<<"$o")" = '["proj__b-2","proj__a-1"]' ] || fail "history does not give every task of the set in the pinned order: $(jq -c .order <<<"$o")"
  o=$(loop bench swe show r20261117T090000-1 2>&1) || fail "show failed: $o"
  [ "$(jq -c '[.run.id, (.tasks | map([.id, .title, (.cells | map([.arm, .result, .resolved, .patch]))]))]' <<<"$o")" \
    = '["r20261117T090000-1",[["proj__a-1","First task",[["stub-a","resolved",true,[{"path":"x.py","added":1,"removed":1}]],["stub-b","unresolved",false,null]]],["proj__b-2","Second line first",[["stub-a","resolved",true,null],["stub-b","not run: its Docker image could not be fetched or built",null,null]]]]]' ] \
    || fail "show does not give the run's tasks in its order with each arm's result and patch: $o"
  o=$(loop bench swe show r20261117T000000-9 2>&1) && fail "show gave a run that is not there: $o"
  o=$(loop bench swe show ../../x 2>&1) && fail "show took a run id of another shape: $o"
  loop bench swe versions > /dev/null 2>&1; o=$(loop snapshot --fresh | jq -c '.bench | [has("live"), has("runs"), has("keys")]')
  [ "$o" = '[true,false,false]' ] || fail "the snapshot carries the runs or the results: $o"
}
