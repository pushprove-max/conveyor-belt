#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/perfjudge.sh"

# <checkout>: the project's code that a profile is matched with, committed, and one file that git does not track.
pp_code() {
  mkdir -p "$1/src/me@example.com" || fail "no folder for the code"
  printf 'class Box:\n    def run(self):\n        return sum(range(9))\n\n\ndef main():\n    # one call\n    return Box().run()\n\n\nmain()\n' > "$1/src/work.py"
  printf 'function heavy() {\n  return 1;\n}\nheavy();\n' > "$1/src/app one.js"
  printf 'def one():\n    def says():\n        return 1\n    return says()\n\n\ndef two():\n    def says():\n        return 2\n    return says()\n' > "$1/src/twins.py"
  cp "$1/src/work.py" "$1/src/me@example.com/work.py"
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

# <path> <program> <bash condition>: perf-audit asked with a profile of the tracked path, its whole process group killed
# when it runs the program and the condition holds there. No file of the command may hold the path then.
pp_cancel() {
  local cut=$T/$CASE/cut tmp=$T/$CASE/tmp kept
  rm -rf "$cut" "$tmp" && mkdir -p "$cut" "$tmp" || fail "no folders for the cancelled command"
  jq --arg s "$(git -C "$R" rev-parse HEAD)" --arg p "$1" '.commit = $s | .entries[0].path = $p' "$ST/perf/profiles/run.json" > "$ST/perf/profiles/cancel.json"
  printf '#!/usr/bin/env bash\nif %s; then : > "%s"; kill -KILL 0; fi\nexec "%s" "$@"\n' "$3" "$cut/reached" "$(type -P "$2")" > "$cut/$2"
  chmod +x "$cut/$2" || fail "the $2 that cancels the command"
  # set -m gives the command a process group of its own, so the kill does not reach this test.
  ( set -m
    PATH=$cut:$PATH TMPDIR=$tmp CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards \
      bash "$SRC/conveyor.sh" testaction perf-audit --model claude:m:low --skeptic off --profile cancel.json < /dev/null > "$T/$CASE/err" 2>&1 &
    wait "$!" ) 2> /dev/null
  [ -e "$cut/reached" ] || fail "perf-audit with a profile of $1 was not cancelled at $2: $(cat "$T/$CASE/err")"
  kept=$(grep -rlF "$1" "$tmp" "$ta")
  [ -z "$kept" ] || fail "perf-audit with a profile of $1, cancelled at $2, left the path in $kept"
}

# Bug it catches: a step of the privacy check writes a path to a named file before the check approves it, so a command
# that is cancelled there leaves a refused path on disk.
t_perfprofilecancel() {
  local ta store f CONVEYOR_NOW=1769938200
  export CONVEYOR_NOW
  pp_project
  mkdir -p "$ta" "$XDG_CONFIG_HOME/conveyor"
  for f in @someone 'Some One' Zed; do cp "$R/app/store.py" "$R/app/$f.py" || fail "no app/$f.py"; done
  git -C "$R" add app && GIT_AUTHOR_NAME='Some One' git -C "$R" commit -qm 'private paths' || fail "commit failed"
  # The scan of perfprofile.py, which refuses the handle.
  pp_cancel 'app/@someone.py' grep '[[ $(ps -o args= -p "$PPID") == *perfprofile.py* ]]'
  # The names that psprivate() looks for, which only that function knows. Bug: the prepared profile was written before it.
  pp_cancel 'app/Some One.py' jq '[[ $* == *"Some One.py"* ]]'
  # The words that psprivate() checks with the host's private terms, after the names.
  echo 'case:Zed' > "$T/$CASE/terms"
  jq -n --arg t "$T/$CASE/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "no host file"
  pp_cancel 'app/Zed.py' grep '[[ $* == *" Zed"* ]]'
}

# Bug it catches: perfprofile.py gives the paths to its scan in a file with a name, which a SIGKILL after the write and
# before the close leaves in TMPDIR, also when the close would delete it. t_perfprofilecancel() cannot catch that: Python
# closes the file as soon as the scan's grep starts, so before the stub of grep there can kill. The hook kills just before.
t_perfprofilekill() {
  setup '[]'
  perf_store
  cp "$R/app/store.py" "$R/app/@someone.py" && git -C "$R" add app && git -C "$R" commit -qm 'a private path' || fail "commit failed"
  mkdir -p "$T/$CASE/tmp" "$T/$CASE/hook" "$ST/perf/profiles"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{version: 1, commit: $s, capturedAt: "2026-02-01T09:30:00Z", source: "json", metric: "cpu_us",
    total: 5000, entries: [range(1; 5001) | {path: "app/@someone.py", line: ., self: 1}]}' > "$ST/perf/profiles/large.json" || fail "no large profile"
  cat > "$T/$CASE/hook/sitecustomize.py" <<'EOF'
import os, signal, sys
def hook(event, args):
    if event == 'subprocess.Popen' and args[1][0] in ('grep', 'sed') and os.path.basename(sys.argv[0]) == 'perfprofile.py':
        os.close(os.open(os.environ['REACHED'], os.O_WRONLY | os.O_CREAT))
        os.kill(os.getpid(), signal.SIGKILL)
sys.addaudithook(hook)
EOF
  fx_in '. "$HERE/lib/patternscan.sh"; . "$HERE/lib/codeaudit-profile.sh"
    cd "$CONVEYOR_MAIN" || exit 1
    export TMPDIR=$T/$CASE/tmp PYTHONPATH=$T/$CASE/hook REACHED=$T/$CASE/reached
    ca_profile large.json "$(git rev-parse HEAD)" "$T/$CASE/tmp/prepared" < /dev/null'
  [ -e "$T/$CASE/reached" ] || fail "ca_profile large.json was not killed at its first scan: $(cat "$T/$CASE/run.out")"
  ! grep -rlF '@someone' "$T/$CASE/tmp" || fail "ca_profile large.json, killed before it closed the text of its scan, left app/@someone.py in TMPDIR"
  [ "$RC" = 0 ] && grep -qF 'the profile is not used: it could not be read' "$T/$CASE/run.out" || fail "ca_profile large.json used the profile of a killed check (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the profile, or its names, go to the privacy check in a here-string. Bash writes one that is longer than
# a pipe holds (64 KiB) to a file in TMPDIR, which a command killed during the write leaves there. The JSON of large.json
# is over 200 kB with one name, and names.json has 6000 names of over 100 kB, so in a here-string each is a regular file
# on the standard input of the jq that reads it, or that runs in the loop over the names. No `ulimit -f` here: it also
# stops the Test step's log of the files that a test reads (CONVEYOR_DEPS_OUT), which each program adds to.
t_perfprivatefile() {
  local watch='. "$HERE/lib/patternscan.sh"; . "$HERE/lib/codeaudit-profile.sh"
    cd "$CONVEYOR_MAIN" || exit 1; export TMPDIR=$T/$CASE/tmp
    jq() { [ ! -f /dev/stdin ] || echo "jq in ${FUNCNAME[1]}()" >> "$T/$CASE/filed"; command jq "$@"; }'
  setup '[]'
  perf_store
  cp "$R/app/store.py" "$R/app/Some One.py" && git -C "$R" add app && GIT_AUTHOR_NAME='Some One' git -C "$R" commit -qm 'a private path' || fail "commit failed"
  mkdir -p "$T/$CASE/tmp" "$ST/perf/profiles"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{version: 1, commit: $s, capturedAt: "2026-02-01T09:30:00Z", source: "json", metric: "cpu_us",
    total: 2000000, entries: [range(1; 5001) | {path: "app/Some One.py", line: ., self: 1}]}' > "$ST/perf/profiles/large.json" || fail "no large profile"
  fx_in "$watch"'
    ca_profile large.json "$(git rev-parse HEAD)" "$T/$CASE/tmp/prepared" < /dev/null'
  [ ! -e "$T/$CASE/filed" ] || fail "ca_profile large.json gave the profile to the check in a file: $(cat "$T/$CASE/filed")"
  ! grep -rlF 'Some One' "$T/$CASE/tmp" || fail "ca_profile large.json left the path in TMPDIR"
  [ "$RC" = 0 ] && grep -qF 'names a person, an email' "$T/$CASE/run.out" || fail "ca_profile large.json did not refuse the author name (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -n '{commit: null, capturedAt: "x", source: "json", metric: "cpu_us", entries: [range(6000) | {path: "app/Some One.py", symbol: "load_the_rows_\(.)"}]}' > "$T/$CASE/names.json"
  fx_in "$watch"'
    cat "$T/$CASE/names.json" | perfprivate'
  [ ! -e "$T/$CASE/filed" ] || fail "perfprivate() gave the names of names.json to the check in a file: $(cat "$T/$CASE/filed")"
  ! grep -rlF 'Some One' "$T/$CASE/tmp" || fail "perfprivate() < names.json left the names in TMPDIR"
  [ "$RC" = 0 ] && grep -qF 'names a person, an email' "$T/$CASE/run.out" || fail "perfprivate() < names.json did not refuse the author name (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The record and the store as they were before a filing.
pp_restore() { cp "$T/$CASE/record" "$ta/$id.json" && cp "$T/$CASE/store" "$store" && rm -f "$STUB/filed" || fail "restore the record"; }
# <labels> <file args...>: files the record with the args; the issues have these priority labels, in this order.
pp_labels() {
  local want=$1 out
  shift
  pp_restore
  out=$(loop perf-audit file "$id" "$@" 2>&1) || fail "perf-audit file $*: $out"
  out=$(jq -r '[.labels[].name | select(test("^P[0-9]$"))] | join("+")' "$STUB/filed" | tr '\n' ' ')
  [ "$out" = "$want " ] || fail "perf-audit file $* filed '$out', not '$want ': $(cat "$STUB/filed")"
}
# <single | batch> <label> <why>: files the record's two cards that way; each issue has the label and the measured lines.
pp_filed() {
  local how=() want=2 out
  [ "$1" = single ] || how=(--batch) want=1
  pp_restore
  out=$(loop perf-audit file "$id" "${how[@]}" 2>&1) || fail "$1 filing, $3: $out"
  jq -se --arg l "$2" --argjson n "$want" 'length == $n and all(.[]; ([.labels[].name | select(test("^P[0-9]$"))] == [$l]) and (.body | contains("- Static condition: Repeated work\n")))' \
    "$STUB/filed" > /dev/null || fail "$1 filing, $3, is not $2 with its static condition: $(cat "$STUB/filed")"
}

# Bug it catches: a card filed alone and a batch get different priorities, a judge names `Measured hot`, a profile that expired
# after the audit still promotes, a bad name stops the audit or is shown, another audit takes --profile, or an audit with
# no profile keeps the cost of an earlier one.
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
  # Bug: the run does not say when its profile expires, so the Board cannot call an old one out of date.
  jq -e '.profile == {used: true, warning: null, freshUntil: "2026-02-08T09:30:00Z"}' "$ta/$id.json" > /dev/null || fail "the run's profile: $(jq -c .profile "$ta/$id.json")"
  cp "$ta/$id.json" "$T/$CASE/record" && cp "$store" "$T/$CASE/store" || fail "keep the record"
  for how in single batch; do
    CONVEYOR_NOW=1770543000 pp_filed "$how" P1 'on the seventh day'
    jq -se 'all(.[]; .body | contains("- Ranked as: Measured hot\n- Measured cost: 480 ms CPU in this function · 24% of profile\n"))' "$STUB/filed" > /dev/null || fail "$how: no cost: $(cat "$STUB/filed")"
    CONVEYOR_NOW=1770543001 pp_filed "$how" P2 'one second later'
    jq -se 'all(.[]; .body | contains("- Measured cost: Profile is out of date\n") and (contains("480 ms") | not))' "$STUB/filed" > /dev/null || fail "$how: not marked old: $(cat "$STUB/filed")"
  done
  # Bug: --prio P1 also pins a card of --auto whose profile expired, or a batch of both kinds is two cards or loses the P1.
  # With batchsize=1, each card is a batch of its own.
  CONVEYOR_NOW=1770543001 pp_labels 'P2 P1' --cards 1,2 --prio P1 --auto 1
  CONVEYOR_NOW=1770543000 pp_labels 'P1 P0' --cards 1,2 --prio P0 --auto 1
  CONVEYOR_NOW=1770543001 pp_labels 'P1' --cards 1,2 --batch --prio P1 --auto 1
  loop control rules batchsize=1 > /dev/null || fail "control rules batchsize=1"
  CONVEYOR_NOW=1770543001 pp_labels 'P2 P1' --cards 1,2 --batch --prio P1 --auto 1
  # Bug: an --auto that changes nothing is taken in silence.
  for how in '--cards 1,2 --auto 1' '--cards 1 --prio P1 --auto 2' '--prio P1 --auto 1'; do
    pp_restore
    # shellcheck disable=SC2086 # the words of one command
    ! out=$(loop perf-audit file "$id" $how 2>&1) && [[ $out == usage:*--auto* ]] && [ ! -e "$STUB/filed" ] || fail "perf-audit file $how: $out"
  done
  # The Board reads the store: an old cost left there shows a finding as hot that the last audit files as P2.
  cp "$T/$CASE/store" "$store" && pp_audit
  jq -e --arg id "$id" '(.findings | length == 2) and all(.findings[]; .scanId == $id and (has("measured") | not))' "$store" > /dev/null \
    || fail "an audit with no profile left the old cost: $(cat "$store")"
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
