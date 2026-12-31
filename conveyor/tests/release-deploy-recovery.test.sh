#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: what the owner does after a deployment test that did not pass: `release-run deploy again`
# (reldeployagain(), lib/reldeploy.sh) and its fix card (relfixdeploy(), lib/relfixcards.sh), against a GitHub stand-in.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/reldeploy.sh"

# dtred <release arguments>...: `release` with a deployment test that fails at staging, Deploy to staging; the next ones
# pass.
dtred() {
  dtset '.next.conclusion = "failure" | (.jobs[0], .jobs[0].steps[1]).conclusion = "failure"'
  loop release "$@" > "$STUB/red.out" 2>&1 && fail "release $* went on after a deployment that failed: $(cat "$STUB/red.out")"
  jq -e '.state == "refused" and (.deploy | [.status, .job, .step] == ["failed", "staging", "Deploy to staging"])' "$RUN" > /dev/null && ! tagged v1.1.0 \
    || fail "release $* did not stop at its failed deployment: $(cat "$RUN" "$STUB/red.out")"
  dtset '.next.conclusion = "success" | (.jobs[0], .jobs[0].steps[1]).conclusion = "success"'
}
# The issues of GitHub: the fixture's gh of a release holds none, the shared stand-in does.
dtissues() {
  # stub: joins the release fixture's gh and the shared one, by command
  mv "$STUB/gh.fixture" "$STUB/gh.release" && cp "$SRC/tests/stubs/gh" "$STUB/gh.issues" \
    && printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in issue\ *|"api graphql") exec "$STUB/gh.issues" "$@" ;; esac' 'exec "$STUB/gh.release" "$@"' > "$STUB/gh.fixture" \
    && chmod +x "$STUB/gh.fixture" "$STUB/gh.issues" && touch "$STUB/list-filed" || fail "the issues of GitHub could not be set up"
}
# dtland <message>: a new commit on main, here and at the remote.
dtland() { git -C "$R" commit -q --allow-empty -m "$1" && git -C "$R" push -q "$T/$CASE/origin" main || fail "the commit could not be landed"; }
# Waits for the end of a retry: its process holds the release lock from before `deploy again` returns.
dtended() { flock -w 120 "$T/$CASE/cards/release/lock" true || fail "the retry did not end: $(cat "$RUN" "$T/$CASE/cards/release/run.log")"; }
# dtno <exit> <words> [version]: `release-run deploy again` is refused with that exit and those words.
dtno() {
  local out rc
  out=$(loop release-run deploy again ${3:+"$3"} 2>&1); rc=$?
  [ $rc = "$1" ] && grep -qF "$2" <<<"$out" || fail "deploy again $3 was not refused with $1, $2 (exit $rc): $out"
}

# Bugs: a failed deployment test had no retry of its own; a second press while the retry ran started a second GitHub
# run; a retry with the workflow cleared, or of a version out already, released with no test or tested again.
t_deployagain() {
  local out
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtred 1.1.0
  dtno 1 'the last release run is not one of 1.2.0 that its deployment test stopped' 1.2.0
  ctlset '.deployChecksWorkflow = null'
  dtno 1 'no deployment workflow is chosen now'
  ctlset '.deployChecksWorkflow = ".github/workflows/deploy.yml"'
  [ "$(dt '.runs | length')" = 1 ] && ! tagged v1.1.0 || fail "a refused retry started a test or released: $(dt .runs)"
  dtblock
  out=$(loop release-run deploy again 2>&1) || fail "release-run deploy again did not start: $out"
  dtwaits
  dtno 2 'is already running; this one is not started'
  dtno 2 'is already running; this one is not started' 1.1.0
  [ "$(dt '[.runs[] | [.id, .head_sha]]')" = "[[502,\"$O\"],[501,\"$O\"]]" ] || fail "not one new run for three presses: $(dt .runs)"
  dtset '.runs[0] += {status: "completed", conclusion: "success"} | .jobs[1] += {status: "completed", conclusion: "success"} | .jobs[1].steps[0].conclusion = "success"'
  dtgo; relwait "the retry did not end" '.step == "release" and .ended != null'
  # The record has its end before the run's process lets the release lock go.
  flock -w 60 "$T/$CASE/cards/release/lock" true || fail "the ended retry still holds its lock"
  tagged v1.1.0 && [ ! -e "$STUB/runs" ] || fail "the retry that passed did not release, or ran the suite again: $(cat "$RUN" "$T/$CASE/cards/release/run.log")"
  dtno 1 'the last release run is not one of 1.1.0 that its deployment test stopped'
  [ "$(dt '.runs | length')" = 2 ] || fail "a version that is out was tested again: $(dt .runs)"
}

# Bugs: a failed deployment test got no release fix card, or two for one test; the landing of that card started the
# release again with no press; the retry after it was refused as main had moved, so the fix was never tested.
t_deployfixcard() {
  local out n new was
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtissues; dtred 1.1.0
  was=$(cat "$RUN")
  out=$(loop release-run fixcards 1.1.0 2>&1) && fail "the suite's command took a failed deployment: $out"
  grep -qF 'release-run fixcards 1.1.0 deploy' <<<"$out" && [ ! -e "$STUB/filed" ] || fail "the suite's command did not name the one for a deployment: $out"
  out=$(loop release-run fixcards 1.1.0 deploy 2>&1) || fail "the fix card was not filed: $out"
  jq -se --arg id "$(jq -r .deploy.conveyorRun "$RUN")" 'length == 1 and .[0].title == "Release fix: deployment test failed (1.1.0)" and (.[0].body
    | contains("GitHub run: https://github.com/o/r/actions/runs/501\n") and contains("Release run: " + $id + "\n") and contains("Workflow: .github/workflows/deploy.yml\n")
      and contains("Job: staging\nStep: Deploy to staging\nReason: the deployment test failed on ") and contains("\n## Cause\n") and contains("\n## Done when\n- ") and endswith("\n\nRelease fix: 1.1.0"))' "$STUB/filed" > /dev/null \
    || fail "the fix card does not give the failure: $(cat "$STUB/filed" 2>&1) $out"
  out=$(loop release-run fixcards 1.1.0 deploy 2>&1) && grep -qF 'the deployment test of 1.1.0 has an open fix card: no card filed' <<<"$out" && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "a second press filed a second card: $out"
  # The card lands: its commit is on main, here and at the remote. The loop's look at a release's fix cards starts nothing.
  n=$(jq -r .number "$STUB/filed")
  dtland "fix: The deployment (#$n)"; new=$(git -C "$R" rev-parse HEAD) \
    && jq -cn --arg s "$new" --argjson n "$n" '{card: "c20991231T120000-p-\($n)", issue: $n, step: "landed", time: "2099-12-31T12:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl" \
    || fail "the fix could not be landed"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" && relfixes'
  [ "$RC" = 0 ] && [ "$(cat "$RUN")" = "$was" ] && [ "$(dt '.runs | length')" = 1 ] || fail "the landing of the fix card changed or started the release (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  out=$(loop release-run deploy again 1.1.0 2>&1) || fail "the retry on the new main did not start: $out"
  dtended
  tagged v1.1.0 && [ "$(cat "$STUB/full-at")" = "$new" ] && [ "$(dt '[.runs[].head_sha]')" = "[\"$new\",\"$O\"]" ] \
    || fail "the fix was not tested by the suite and one new deployment before the release: $(dt .runs) $(cat "$RUN" "$T/$CASE/cards/release/run.log")"
}

# Bugs: a press on a page drawn before a retry filed the card of the retry's failure; two presses at once each read no
# open fix card, and filed two. The first press waits in GitHub's create, after its read; without the lock, the second
# one runs to its end there.
t_deployfixcardonce() {
  local one two x p1 p2 out
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtissues; dtred 1.1.0; one=$(jq -r .deploy.conveyorRun "$RUN")
  dtred 1.1.0; two=$(jq -r .deploy.conveyorRun "$RUN")
  out=$(loop release-run fixcards 1.1.0 deploy "$one" 2>&1) && fail "the card of an older test was filed from the newer failure: $out"
  grep -qF "is not one of 1.1.0 that its deployment test ($one) stopped: no card filed" <<<"$out" && [ ! -e "$STUB/filed" ] || fail "the older test $one, now $two: $out"
  mkfifo "$STUB/waits" "$STUB/go" && : > "$STUB/hold" || fail "the wait could not be set up"
  echo 'if mv "$STUB/hold" "$STUB/held" 2>/dev/null; then echo creates 1<> "$STUB/waits"; read -r _ < "$STUB/go"; fi' > "$STUB/create-cmd"
  exec 7<> "$STUB/waits"
  loop release-run fixcards 1.1.0 deploy "$two" > "$STUB/one.out" 2>&1 & p1=$!
  read -r -t 120 x <&7 && [ "$x" = creates ] || fail "the first press did not get to its create: $(cat "$STUB/one.out")"
  exec 7<&-
  loop release-run fixcards 1.1.0 deploy "$two" > "$STUB/two.out" 2>&1 & p2=$!
  ! flock -n "$T/$CASE/cards/release/fixcards.lock" true || wait "$p2"
  dtgo; wait "$p1" && wait "$p2" || fail "a press failed: $(cat "$STUB/one.out" "$STUB/two.out")"
  [ "$(jq -s length "$STUB/filed")" = 1 ] && grep -qF 'has an open fix card: no card filed' "$STUB/two.out" \
    || fail "two presses at once did not file one card: $(cat "$STUB/filed" "$STUB/one.out" "$STUB/two.out")"
}

# Bug: the owner cleared the workflow while the retry's suite ran on a new main, and the release went out with no
# deployment test. The suite waits, so the clear comes after the retry read the workflow and before its test.
t_deployagaincleared() {
  local out
  # shellcheck disable=SC2016 # expanded in the suite
  dtsetup '' 'if mv "$STUB/hold" "$STUB/held" 2>/dev/null; then echo waits 1<> "$STUB/waits"; read -r _ < "$STUB/go"; fi'
  echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  dtred 1.1.0; dtland 'fix: The deployment'
  mkfifo "$STUB/waits" "$STUB/go" && : > "$STUB/hold" && exec 7<> "$STUB/waits" || fail "the wait could not be set up"
  out=$(loop release-run deploy again 1.1.0 2>&1) || fail "the retry did not start: $out"
  dtwaits
  out=$(loop control deploy-checks workflow clear 2>&1) || fail "the workflow could not be cleared: $out"
  dtgo; dtended
  jq -e '.step == "release" and .state == "refused" and any(.reasons[]; startswith("the deployment test could not run again: no deployment workflow is chosen now"))' "$RUN" > /dev/null \
    && ! tagged v1.1.0 && [ "$(dt '.runs | length')" = 1 ] || fail "the retry went on with no deployment test: $(cat "$RUN" "$T/$CASE/cards/release/run.log")"
}

# Bug: the retry dropped the owner's --allow-commit, so the privacy check refused it before its test, on the same commit
# and on a new main.
t_deployagainallow() {
  local out AT=@
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  echo PUBLIC > "$STUB/visibility"
  dtland "fix: Ask bob${AT}gmail.com"; O=$(git -C "$R" rev-parse HEAD)
  out=$(loop release 1.1.0 2>&1) && fail "the commit has no privacy hit: $out"
  dtred 1.1.0 --allow-commit "$O" --by owner
  dtset '.next.conclusion = "failure" | (.jobs[0], .jobs[0].steps[1]).conclusion = "failure"'
  out=$(loop release-run deploy again 2>&1) || fail "the retry did not start: $out"
  dtended
  [ "$(dt '[.runs[].head_sha]')" = "[\"$O\",\"$O\"]" ] || fail "the retry on the same commit was refused before its test: $(cat "$T/$CASE/cards/release/run.log")"
  dtset '.next.conclusion = "success" | (.jobs[0], .jobs[0].steps[1]).conclusion = "success"'
  dtland 'fix: The deployment'
  out=$(loop release-run deploy again 2>&1) || fail "the retry on the new main did not start: $out"
  dtended
  tagged v1.1.0 && [ "$(dt '.runs | length')" = 3 ] || fail "the retry on the new main dropped the owner's choice: $(cat "$T/$CASE/cards/release/run.log")"
}

# dttwins <message>: two commits on main's head whose ids start with the same seven characters, the first with <message>.
# Prints both ids. Some 20,000 ids of each are enough for a pair.
dttwins() {
  git -C "$R" cat-file commit "$(git -C "$R" commit-tree -p HEAD -m "$1" 'HEAD^{tree}')" > "$STUB/twin" || return 1
  python3 - "$R" "$STUB/twin" "$1" <<'EOF'
import hashlib, itertools, subprocess, sys
repo, path, message = sys.argv[1:]
one = open(path, 'rb').read()
two = one.replace(message.encode(), b'chore: Other work')
seen = ({}, {})
def write(raw):
    return subprocess.run(['git', '-C', repo, 'hash-object', '-t', 'commit', '-w', '--stdin'], input=raw, check=True, capture_output=True).stdout.decode().strip()
for n in itertools.count():
    for i, base in enumerate((one, two)):
        raw = base + b'\n%d\n' % n
        key = hashlib.sha1(b'commit %d\0' % len(raw) + raw).hexdigest()[:7]
        seen[i][key] = raw
        if key in seen[1 - i]:
            print(write(seen[0][key]), write(seen[1][key]))
            sys.exit()
EOF
}

# Bug: a retry named the --allow-commit commit by the short id the owner typed, so a later commit on main with the same
# first characters made the retry refuse it before its test.
t_deployagainprefix() {
  local out one two AT=@
  dtsetup; echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses"
  echo PUBLIC > "$STUB/visibility"
  out=$(dttwins "fix: Ask bob${AT}gmail.com") && read -r one two <<<"$out" && [ "${one:0:7}" = "${two:0:7}" ] && [ "$one" != "$two" ] || fail "no two commits with one prefix: $out"
  git -C "$R" merge -q --ff-only "$one" && git -C "$R" push -q "$T/$CASE/origin" main || fail "$one could not be landed"
  # The other commit is not in the repository yet for the owner's prefix to be one commit's.
  mv "$R/.git/objects/${two:0:2}/${two:2}" "$STUB/two" || fail "$two could not be put aside"
  dtred 1.1.0 --allow-commit "${one:0:7}" --by owner
  mv "$STUB/two" "$R/.git/objects/${two:0:2}/${two:2}" && git -C "$R" merge -q --no-ff -m 'chore: Merge other work' "$two" && git -C "$R" push -q "$T/$CASE/origin" main \
    || fail "$two could not be landed"
  ! git -C "$R" rev-parse -q --verify "${one:0:7}^{commit}" > /dev/null 2>&1 || fail "${one:0:7} still names one commit"
  out=$(loop release-run deploy again 2>&1) || fail "the retry did not start: $out"
  dtended
  tagged v1.1.0 && [ "$(dt '.runs | length')" = 2 ] || fail "the retry lost the approval of ${one:0:7}: $(cat "$T/$CASE/cards/release/run.log")"
}

# Bug: the retry of a release that went over a red suite (--anyway) ran as a plain release: its suite failed again, so
# the deployment was never tested again.
t_deployagainanyway() {
  local out
  dtsetup '' false
  loop release-prep 1.1.0 > "$STUB/prep.out" 2>&1 && fail "release-prep passed with a red suite: $(cat "$STUB/prep.out")"
  dtred 1.1.0 --anyway --by owner
  out=$(loop release-run deploy again 2>&1) || fail "the retry over the red suite failed: $out"
  tagged v1.1.0 && [ "$(dt '.runs | length')" = 2 ] && [ "$(cat "$STUB/runs")" = run ] && [ "$(jq -r .anyway.by "$RUN")" = owner ] \
    || fail "the retry did not release over the same red suite with one new test: $(dt .runs) $(cat "$RUN") $out"
}
