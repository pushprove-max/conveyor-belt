#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/perfjudge.sh"

# <checkout>: the project's code that a profile is matched with, committed, and one file that git does not track.
pp_code() {
  mkdir -p "$1/src" || fail "no folder for the code"
  printf 'class Box:\n    def run(self):\n        return sum(range(9))\n\n\ndef main():\n    # one call\n    return Box().run()\n\n\nmain()\n' > "$1/src/work.py"
  printf 'function heavy() {\n  return 1;\n}\nheavy();\n' > "$1/src/app one.js"
  printf 'def one():\n    def says():\n        return 1\n    return says()\n\n\ndef two():\n    def says():\n        return 2\n    return says()\n' > "$1/src/twins.py"
  cp "$1/src/work.py" "$1/src/me@example.com.py"
  cp "$1/src/work.py" "$1/src/@someone.py"
  git -C "$1" add -A && git -C "$1" commit -qm 'the profiled code' || fail "the code could not be committed"
  echo 'x = 1' > "$1/src/new.py"
}
# <mode>: one check of helpers/perfprofile_check.py, in a process of its own.
pp_py() {
  local repo=$T/$CASE/repo
  mkdir -p "$repo" "$T/$CASE/profiles" && repo=$(cd "$repo" && pwd -P) && git -C "$repo" init -q || fail "no repository"
  git -C "$repo" config user.name t && git -C "$repo" config user.email t@example.com
  pp_code "$repo"
  PERFPROFILE_TOOLS=$SRC/tools PERFPROFILE_OUT=$T/$CASE/profiles \
    python3 "$SRC/tests/helpers/perfprofile_check.py" "$1" "$repo" "$(git -C "$repo" rev-parse HEAD)"
}

# Bug it catches: a schema v1 file keeps code that the commit does not track, or loses its own commit or total.
t_perfprofilejson() { pp_py json || fail "the JSON checks failed"; }

# Bug it catches: V8 time goes to the wrong sample, idle time counts as CPU, or a file URL does not match its file.
t_perfprofilev8() { pp_py v8 || fail "the V8 checks failed"; }

# Bug it catches: a stack's samples go to a caller, or to a leaf whose path or symbol the commit does not have.
t_perfprofilefolded() { pp_py folded || fail "the collapsed stack checks failed"; }

# Bug it catches: a file over the size, entry, stack or nesting limit is read, or one at the limit is refused.
t_perfprofilelimits() { pp_py limits || fail "the limit checks failed"; }

# Bug it catches: a negative, non-finite or mistyped measurement is accepted, or a pstats file is read by normalize().
t_perfprofilevalues() { pp_py values || fail "the measurement checks failed"; }

# Bug it catches: a private path, a user name or a raw field of the capture stays in the profile or in an error.
t_perfprofileprivacy() { pp_py privacy || fail "the privacy checks failed"; }

# <mode>: one check of helpers/perfrank_check.py, in a process and a repository of its own.
pp_rank() {
  local repo=$T/$CASE/repo
  mkdir -p "$repo" "$T/$CASE/state" && repo=$(cd "$repo" && pwd -P) && git -C "$repo" init -q || fail "no repository"
  git -C "$repo" config user.name t && git -C "$repo" config user.email t@example.com
  PERFPROFILE_TOOLS=$SRC/tools PERFPROFILE_OUT=$T/$CASE/state python3 "$SRC/tests/helpers/perfrank_check.py" "$1" "$repo"
}

# Bug it catches: a cost below a limit, of another commit, of an old profile or of another function makes a finding hot.
t_perfprofilerank() { pp_rank rank || fail "the ranking checks failed"; }

# Bug it catches: a profile outside the folder, or one that is not valid, is used, or its warning holds a private path.
t_perfprofilerefuse() { pp_rank refuse || fail "the refusal checks failed"; }

# Bug it catches: a profile that is added, changed, expired or deleted changes a pair ID or the result of verify_finding().
t_perfprofileverify() { pp_rank verify || fail "the verification checks failed"; }

# <args...>: perf-audit started and ended. Sets the caller's id; what it says on stderr goes to $T/$CASE/err.
pp_audit() {
  id=$(loop testaction perf-audit --model claude:m:low --skeptic off "$@" 2> "$T/$CASE/err") || fail "perf-audit $*: $(cat "$T/$CASE/err")"
  # wait_until: the background runner publishes findings before its record leaves queued and running.
  wait_until "case \$(tarec $id .state) in queued|running) false ;; *) true ;; esac" "cat '$ST/testactions/$id.json'"
  [ "$(tarec "$id" .state)" = "done" ] || fail "perf-audit $* not done: $(cat "$ST/testactions/$id.json")"
}
# A project with a hot profile, and a judge that keeps both findings of load(). Sets the caller's ta and store.
pp_project() {
  local facts db look
  tasetup
  seedclis
  perf_store
  ta=$ST/testactions store=$ST/testactions/perf/findings.json
  mkdir -p "$ST/perf/profiles" || fail "no profiles folder"
  jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" --arg t "$(jq -rn '$ENV.CONVEYOR_NOW | tonumber | todate')" '{version: 1, commit: $s, capturedAt: $t,
    source: "json", metric: "cpu_us", total: 2000000, entries: [{path: "app/store.py", symbol: "load", self: 480000}]}' > "$ST/perf/profiles/run.json"
  facts=$(python3 "$SRC/tools/perfaudit.py" --repo "$R" --project "$(basename "$R")") || fail "performance pre-scan"
  db=$(jq -er '.candidates[] | select(.detector == "db-n-plus-one").id' <<<"$facts") && look=$(jq -er '.candidates[] | select(.detector == "quadratic-lookup").id' <<<"$facts") \
    || fail "the fixture has not its two candidates: $facts"
  : > "$STUB/ta-go"
  {
    perf_block "$db" "Disk I/O" "Query loop" "Repeated work" BATCH 4 3 "$(perf_count "database calls" 4 1)"
    perf_block "$look" CPU Lookup "Repeated work" INDEX 7 6 "$(perf_count "linear lookup steps" 7 10)"
  } > "$STUB/ta-last"
}

# Bug it catches: an audit with no --profile opens a profile, the times of the tests or a file of the checkout, marks a
# finding, or reads the findings store before the scan of the code has ended.
t_perfprofilenone() {
  local id ta store log=$T/$CASE/opened CONVEYOR_NOW=1769938200
  export CONVEYOR_NOW
  pp_project
  echo '{"file": "tests/x.test.sh", "seconds": 9}' > "$ST/testtimes.jsonl"
  mkdir -p "$T/$CASE/hook"
  # Each file that the audit's Python tools open. Git reads the pinned blobs in a process of its own. With LATER, that
  # file becomes the findings store at the moment the scan of the code ends.
  cat > "$T/$CASE/hook/sitecustomize.py" <<'EOF'
import atexit, os, sys
def ended():
    if os.environ.get('LATER') and os.path.basename(sys.argv[0]) == 'perfaudit_scan.py':
        os.replace(os.environ['LATER'], os.environ['STORE'])
atexit.register(ended)
def hook(event, args):
    tool = os.path.basename((getattr(sys, 'argv', None) or [''])[0])
    if event == 'open' and tool.startswith('perf') and isinstance(args[0], str) and args[0] != os.environ['OPENED']:
        fd = os.open(os.environ['OPENED'], os.O_WRONLY | os.O_CREAT | os.O_APPEND)
        os.write(fd, f'{tool} {os.path.abspath(args[0])}\n'.encode())
        os.close(fd)
sys.addaudithook(hook)
EOF
  OPENED=$log PYTHONPATH=$T/$CASE/hook pp_audit
  grep -q "^perfaudit.py $ta/perf/$id\.exclude\$" "$log" || fail "the hook did not see the scan: $(cat "$log")"
  ! grep -q '^perfprofile.py' "$log" || fail "the audit ran perfprofile.py with no --profile"
  ! grep -F -e " $ST/" -e " $R/" "$log" | grep -vF " $ta/perf/$id." || fail "the audit opened a file that is not its own"
  ! grep '^perfaudit_scan.py' "$log" | grep -F -e " $ST/" -e " $R/" || fail "the scan of the code opened a file of the state folder or the checkout"
  jq -e 'has("profile") | not' "$ta/$id.json" > /dev/null && jq -e '(.findings | length == 2) and all(.findings[]; has("measured") | not)' "$store" > /dev/null \
    || fail "a profile that was not asked for was used: $(cat "$store")"
  # Both findings are dismissed only when the second scan ends: an audit that read the store before it judges them again.
  jq '.findings |= map(.status = "Dismissed" | .dismissedReason = "known")' "$store" > "$T/$CASE/later" || fail "the later store"
  STORE=$store LATER=$T/$CASE/later OPENED=$log PYTHONPATH=$T/$CASE/hook pp_audit
  [ ! -e "$T/$CASE/later" ] && jq -e '.modelSkipped and .coverage.handledGroups == 2 and .coverage.candidateGroupsTotal == 2' "$ta/$id.json" > /dev/null \
    || fail "the findings store was read before the scan of the code ended: $(cat "$ta/$id.json")"
}

# Bug it catches: a queued audit that is stopped or cannot start leaves its prepared profile, a profile that expires in the queue still
# makes a finding hot, or a path that psprivate() refuses reaches the prepared copy.
t_perfprofilequeue() {
  local id later ta store n out CONVEYOR_NOW=1769938200
  export CONVEYOR_NOW
  pp_project
  mkdir -p "$ta" "$T/$CASE/cards"
  # A file in place of the actions' folder: the audit cannot start.
  : > "$T/$CASE/cards/testactions"
  ! out=$(loop testaction perf-audit --model claude:m:low --profile run.json 2>&1) && [[ $out == *"did not start: the test actions' gh could not be made"* ]] || fail "an audit that cannot start: $out"
  [ -z "$(ls "$ta/perf")" ] || fail "an audit that did not start left its profile: $(ls "$ta/perf")"
  rm "$T/$CASE/cards/testactions" "$ta"/*.json
  # Three running actions hold every slot; their process is this one.
  for n in 1 2 3; do jq -cn --arg i "00000000000$n" --argjson p "$$" '{id: $i, action: "judge", state: "running", pid: $p, start: "2026-02-01T09:00:00Z"}' > "$ta/00000000000$n.json"; done
  pp_ask() { id=$(loop testaction perf-audit --model claude:m:low --skeptic off "$@" 2> "$T/$CASE/err") && [ "$(tarec "$id" .state)" = queued ] || fail "perf-audit $* is not queued: $(cat "$T/$CASE/err")"; }

  pp_ask --profile run.json
  [ -s "$ta/perf/$id.profile" ] || fail "the queued audit has no prepared profile"
  loop testaction perf-audit stop "$id" > /dev/null || fail "stop the queued audit"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ta/perf/$id.profile" ] || fail "the stopped audit left its profile: $(ls "$ta/perf")"

  pp_ask --profile run.json; later=$id
  # The profile's seven days end while the audit waits. The next ask starts it.
  rm "$ta"/00000000000?.json
  CONVEYOR_NOW=1770543001 pp_audit
  # wait_until: the queued audit's background runner ends in its own time.
  wait_until "[ \"\$(tarec $later .state)\" = done ]" "cat '$ta/$later.json'" || fail "the queued audit is not done"
  jq -e '(.findings | length == 2) and all(.findings[]; .measured.state == "stale")' "$ta/$later.json" > /dev/null || fail "a profile that expired in the queue was used: $(cat "$ta/$later.json")"

  # The tool's own check passes this tracked path: only psprivate() refuses the name of a commit's author.
  cp "$R/app/store.py" "$R/app/Some One.py" && git -C "$R" add app && GIT_AUTHOR_NAME='Some One' git -C "$R" commit -qm 'a private path' || fail "commit failed"
  jq --arg s "$(git -C "$R" rev-parse HEAD)" '.commit = $s | .entries[0].path = "app/Some One.py"' "$ST/perf/profiles/run.json" > "$ST/perf/profiles/named.json"
  pp_audit --profile named.json
  grep -qF 'the profile is not used: a path or function name in it names a person, an email' "$T/$CASE/err" && ! grep -qF 'Some One' "$T/$CASE/err" \
    && jq -e '.profile.used == false and (.profile.warning | contains("Some One") | not) and all(.findings[]; has("measured") | not)' "$ta/$id.json" > /dev/null || fail "a private path was kept: $(cat "$T/$CASE/err" "$ta/$id.json")"
}

# <single | batch> <label> <why>: files the record's two cards that way; each issue has the label and the measured lines.
pp_filed() {
  local how=() want=2 out
  [ "$1" = single ] || how=(--batch) want=1
  cp "$T/$CASE/record" "$ta/$id.json" && cp "$T/$CASE/store" "$store" && rm -f "$STUB/filed" || fail "restore the record"
  out=$(loop perf-audit file "$id" "${how[@]}" 2>&1) || fail "$1 filing, $3: $out"
  jq -se --arg l "$2" --argjson n "$want" 'length == $n and all(.[]; ([.labels[].name | select(test("^P[0-9]$"))] == [$l]) and (.body | contains("- Static condition: Repeated work\n")))' \
    "$STUB/filed" > /dev/null || fail "$1 filing, $3, is not $2 with its static condition: $(cat "$STUB/filed")"
}

# Bug it catches: a card filed alone and a batch get different priorities, a judge names `Measured hot`, a profile that expired
# after the audit still promotes, a bad name stops the audit or is shown, or another audit takes --profile.
t_perfprofilefile() {
  local id ta store out how CONVEYOR_NOW=1769938200
  export CONVEYOR_NOW
  pp_project
  ! out=$(loop testaction leak-audit --profile run.json 2>&1) && [[ $out == usage:* ]] || fail "leak-audit took --profile: $out"
  sed 's/^CONDITION: .*/CONDITION: Measured hot/' "$STUB/ta-last" > "$T/$CASE/claims" && cp "$STUB/ta-last" "$T/$CASE/honest" || fail "the judge's claims"
  sed '/^END CARD$/q' "$T/$CASE/claims" > "$STUB/ta-last"; sed '1,/^END CARD$/d' "$T/$CASE/honest" >> "$STUB/ta-last"
  # A bad name: the audit runs with the code alone, says so, and does not repeat the name.
  pp_audit --profile ../../private/run.json
  grep -qF 'the profile is not used: its name is not a path inside the profiles folder' "$T/$CASE/err" && ! grep -qF private "$T/$CASE/err" "$ta/$id.json" "$ta/$id.txt" \
    && grep -qF 'the profile is not used' "$ta/$id.txt" && jq -e '.profile.used == false and (.findings | length == 1)' "$ta/$id.json" > /dev/null \
    || fail "a bad profile name: $(cat "$T/$CASE/err" "$ta/$id.json")"
  jq -e 'all(.findings[]; has("measured") | not) and all(.findings[]; .condition == "Repeated work")' "$store" > /dev/null || fail "a judge or a refused profile ranked a finding: $(cat "$store")"

  rm "$store"; cp "$T/$CASE/honest" "$STUB/ta-last"
  pp_audit --profile run.json
  [ ! -s "$T/$CASE/err" ] && [ ! -e "$ta/perf/$id.profile" ] || fail "a good profile gave a warning or was left behind: $(cat "$T/$CASE/err")"
  jq -e '(.findings | length == 2) and all(.findings[]; .condition == "Repeated work" and .measured.state == "hot")' "$store" > /dev/null || fail "the findings are not hot: $(cat "$store")"
  cp "$ta/$id.json" "$T/$CASE/record" && cp "$store" "$T/$CASE/store" || fail "keep the record"
  for how in single batch; do
    CONVEYOR_NOW=1770543000 pp_filed "$how" P1 'on the seventh day'
    jq -se 'all(.[]; .body | contains("- Ranked as: Measured hot\n- Measured cost: 480 ms CPU in this function · 24% of profile\n"))' "$STUB/filed" > /dev/null || fail "$how: no cost: $(cat "$STUB/filed")"
    CONVEYOR_NOW=1770543001 pp_filed "$how" P2 'one second later'
    jq -se 'all(.[]; .body | contains("- Measured cost: Profile is out of date\n") and (contains("480 ms") | not))' "$STUB/filed" > /dev/null || fail "$how: not marked old: $(cat "$STUB/filed")"
  done
}

# Bug it catches: perf-export resolves its files outside the caller's folder, exports code that is not at HEAD, or writes
# a file that psprivate() refuses.
t_perfexport() {
  local at out=$T/$CASE/out.json err=$T/$CASE/err was
  setup '[]'
  pp_code "$R"
  at=$R/src
  (cd "$R" && python3 -c 'import cProfile, time
code = compile(open("src/work.py").read(), "src/work.py", "exec")
cProfile.Profile(time.process_time).run(code).dump_stats("src/run.prof")') || fail "no pstats file"
  # The fixture's project is named main, as a function here is: its own name in the profile is no private data.
  (cd "$at" && loop perf-export run.prof ../out.json) > "$err" 2>&1 || fail "perf-export: $(cat "$err")"
  # Bug: the CPU time of this profile's timer is exported as wall time (`wall_us`).
  jq -e --arg sha "$(git -C "$R" rev-parse HEAD)" '.version == 1 and .commit == $sha and .source == "pstats" and .metric == "time_us"
    and .total >= ([.entries[].self] | add) and all(.entries[]; .path == "src/work.py")
    and ([.entries[] | select(.symbol == "Box.run")] | length == 1 and .[0].calls == 1 and .[0].line == 2)' "$R/out.json" > /dev/null \
    || fail "wrong export: $(cat "$R/out.json")"
  # Bug: nothing tells the user that the export does not know the kind of its times, or the message names another metric than the file.
  grep -qF "the metric is $(jq -r .metric "$R/out.json"), because a pstats file does not say if its times are wall time or CPU time" "$err" \
    || fail "perf-export did not say that the timer is unknown: $(cat "$err")"
  ! grep -qF "$R" "$R/out.json" || fail "the export holds the checkout's path"
  mv "$R/out.json" "$out" && was=$(cat "$out")

  echo '# edited' >> "$at/work.py"
  ! (cd "$R" && loop perf-export src/run.prof "$out") > "$err" 2>&1 && grep -qF '1 profiled file(s) differ from commit' "$err" \
    || fail "perf-export src/run.prof labelled edited code with HEAD: $(cat "$err")"
  # Bug: the error prints a path of the capture, which psprivate() has not checked yet.
  ! grep -qF 'work.py' "$err" || fail "perf-export src/run.prof printed a captured path: $(cat "$err")"
  git -C "$R" checkout -q -- src/work.py

  # A tracked path with the name of a commit's author passes the tool's own check: only psprivate() refuses it.
  cp "$at/work.py" "$at/Some One.py"
  git -C "$R" add 'src/Some One.py' && GIT_AUTHOR_NAME='Some One' git -C "$R" commit -qm 'a private path' || fail "commit failed"
  (cd "$R" && python3 -m cProfile -o src/run.prof 'src/Some One.py') > /dev/null || fail "no second pstats file"
  ! (cd "$R" && loop perf-export src/run.prof "$out") > "$err" 2>&1 && grep -qF 'names a person, an email' "$err" \
    || fail "perf-export src/run.prof kept a private path: $(cat "$err")"
  [ "$(cat "$out")" = "$was" ] || fail "a refused export changed the output file"
}
