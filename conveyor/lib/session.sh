# SPDX-License-Identifier: Apache-2.0
# The brief is generated: the fixed header, the issue (with a split slice's parent issue), the card's record, the Chain paragraph (chainbrief()), and the rulings naming the issue's areas,
# from the ruling log the pack names (rulings.log; ~/ is the user's home); a pack that names none gives no rulings.
# The brief's issue part, up to its card record, with the owner's decisions kept for a GitHub issue (decidedpart(), lib/decision.sh) and the withdrawn Done-when items after the body (withdrawnpart(), lib/dwgone.sh) and <parent> (parentbrief(), lib/paths.sh) after them when given (card() puts a main-red fix card's grown entry in its place).
issuepart() { # <issue json> [<parent>]
  local w d; w=$(withdrawnpart "$1") && d=$(decidedpart "$1") || return 1; jq -r --arg w "$w" --arg d "$d" --arg p "${2:-}" "$ISSUEHEAD"' + "\($d)\($w)\n" + (if $p == "" then "" else "\n" + $p + "\n" end) + "\n# Card record"' <<<"$1"
}
# The section `# Chain tests` with CHAINRULE's paragraph (lib/paths.sh), after the card record, when the issue's body
# has a `## Chain` heading outside fenced blocks (chained() below), or, for a review follow-up (its body opens
# "Follow-up to #N (Conveyor card ", fuparent(), lib/paths.sh), when issue N's body has one, up that chain (a follow-up
# of a follow-up) at most FUDEPTHMAX (lib/paths.sh) reads back (ghissue(), lib/ghlimit.sh), as cardmockup() reads it.
# The review is given the card's prompt, so it holds the paragraph too, and a Chain case that writes its data itself
# is a finding. The brief is made only when each issue up the chain was read: one GitHub's limit refused fails with 3,
# its number printed last, so cardopen() (lib/card.sh) gives the card back; one gh could not read (an HTTP 502) fails
# (1), said on stderr, so the card blocks with that reason (cardopen()). Bug: such a read gave a brief with no paragraph. gh's empty answer is no such
# issue: no paragraph from it. Nothing for any other issue.
# Fails (1) also when a body cannot be read for its headings, or when the paragraph is due and CHAINRULE is missing or empty.
chainbrief() { # <issue json>
  local j=$1 b p i=0 r rc
  while :; do
    b=$(jq -r '.body // "" | strings' <<<"$j" 2>/dev/null) || b=''
    chained "$b"; rc=$?
    [ "$rc" != 0 ] || break
    [ "$rc" = 1 ] || { echo "conveyor: the body of issue #$(jq -r '.number // 0' <<<"$j" 2>/dev/null) could not be read for a ## Chain section" >&2; return 1; }
    p=$(fuparent "$j"); [ -n "$p" ] || return 0
    i=$((i + 1)); [ "$i" -le "$FUDEPTHMAX" ] || return 0
    j=$(ghissue "$p"); rc=$?
    [ "$rc" != 3 ] || { echo "conveyor: GitHub's limit refused the read of issue #$p, which this card follows up, to find its ## Chain section" >&2; printf '%s\n' "$p"; return 3; }
    [ "$rc" = 0 ] || { echo "conveyor: issue #$p, which this card follows up, could not be read to find its ## Chain section, so no brief is made" >&2; return 1; }
    [ -n "$j" ] || return 0
  done
  r=$(cat -- "$CHAINRULE" 2>/dev/null) && [ -n "${r//[[:space:]]/}" ] || { echo "conveyor: the Chain paragraph file $CHAINRULE is missing or empty" >&2; return 1; }
  printf '\n# Chain tests\n%s\n' "$r"
}
# <body>: exit 0 when it has a `## Chain` heading as the filing checks read one (has_heading(), pylib/foreman/common.py),
# its fenced blocks, indented code and HTML blocks out by the fence reader's loose read (pylib/fences.py, html False),
# which refuses no body, so a fence after an HTML block (`<details>`) is still a fence, and a line in an HTML block
# (`<pre>`), which GitHub shows as no heading, is no heading. 1 when it has none, 2 when the reader failed.
chained() {
  local r=0
  printf '%s' "$1" | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.fences import unfenced
from pylib.foreman.common import has_heading
sys.exit(0 if has_heading(unfenced(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"), code=True, loose=True, html=False), "Chain") else 3)' || r=$?
  [ "$r" = 0 ] && return 0
  [ "$r" = 3 ] && return 1
  return 2
}
brief() { # <card> <issue json> <header>
  local log
  packget rulings.log log || return 1
  [[ $log != "~/"* ]] || log=$HOME/${log#"~/"}
  printf 'Conveyor card %s. %s\n\n' "$1" "$3"
  issuepart "$2" "$(parentbrief "$2" "$1")" || return 1 # parentbrief(): a split slice's parent issue, inside the request (lib/paths.sh)
  stdb ask card "$1" || return 1
  chainbrief "$2" || return # 3: GitHub's limit refused an issue up the follow-up chain, its number the last line
  [ -n "$log" ] || return 0
  printf '\n# Decision records for this area\n'
  jq -cR --argjson a "$(jq -c --arg p "$AREA" '[.labels[].name | select(startswith($p)) | ltrimstr($p)]' <<<"$2")" \
    'fromjson | select(.void != true) | select(((.question // "") + " " + (.answer // "")) as $t | $a | any(. as $w | $t | test("\\b" + $w + "\\b"; "i")))
     | {id, question: ((.question // "")[0:200]), answer: ((.answer // "")[0:400])}' "$log" | tail -n 6
  # The newest 6, each cut short: a common area word matched 701 rulings (2 MB) and the review refused the brief.
}

# The logs a test run wrote to the folder CONVEYOR_TEST_LOG names (tests() below): a test command may write its
# progress lines there, a file per runner, in place of its own output.
testlogs() { # <worktree>
  find "$1.testlog" -maxdepth 1 -type f 2>/dev/null | sort
}
# The cases of a test run that are running now: a runner may keep, in the folder `cases` of that folder, an empty file
# named after each case from when the case starts until it ends. Each as {name, since: when its file was written}; the
# live record of the test step holds them (cases), so `health` names a case that has run past CASE_STUCK while the
# others still print.
testcases() { # <worktree>; prints a JSON array
  local fs=() ts
  mapfile -t fs < <(find "$1.testlog/cases" -maxdepth 1 -type f 2>/dev/null | sort)
  [ ${#fs[@]} -gt 0 ] || { echo '[]'; return; }
  # A case that ended between the two readings has no line here: it is left out, by its name, and the others stay
  # (the reading fails then, and what it read is used all the same).
  ts=$(p_mtimes "${fs[@]}") || :
  jq -cRn '[inputs | capture("^(?<t>[0-9]+) .*/(?<name>[^/]+)$") | {name, since: (.t | tonumber | todate)}]' <<<"$ts" 2>/dev/null || echo '[]'
}
# The cases of a test run that have ended: a runner may name each, as it ends, by an empty file in cases/ok (it passed) or cases/failed of that folder.
testdone() { # <worktree>; prints {done, failed}
  local ok bad
  ok=$(find "$1.testlog/cases/ok" -maxdepth 1 -type f 2>/dev/null | wc -l); bad=$(find "$1.testlog/cases/failed" -maxdepth 1 -type f 2>/dev/null | wc -l)
  printf '{"done":%d,"failed":%d}\n' $((ok + bad)) $((bad))
}
# Ends <pid> and every process under it at once (SIGKILL): each is stopped first, so none starts another or leaves
# its parent unseen while they are found, then its process group (a test run's timeout leads one) and each found.
endall() { # <pid>
  local ps=("$1") i=0 k
  while [ $i -lt ${#ps[@]} ]; do
    kill -STOP "${ps[i]}" 2>/dev/null; for k in $(pgrep -P "${ps[i]}" 2>/dev/null); do ps+=("$k"); done; i=$((i + 1))
  done
  kill -KILL -- "-$1" 2>/dev/null; kill -KILL "${ps[@]}" 2>/dev/null; :
}
# The files of a test run so far, as watch() counts them below: {run, of, cases}, from its output and the logs it wrote (cases null when its `TESTRUN cases=` lines add up to 0;
# beside logs, only the output's count and that of the output a run on slots still holds, used when the logs' is 0), and now, the file that runs now: the last a `== <file>` line
# began that no `-- ok|FAIL <file>` line ended (or none); run is never above of: a run that ran more test files than it selected has over too, how many more.
# Each test file counts once, by its name (a file run again, or named in two logs, or in a log and the output, is one). A runner that prints both a `-- ok|FAIL <file>` line and vitest's line for each file names it in two ways (web/src/a.test.ts and src/a.test.ts, #360): of a file whose `-- ok|FAIL` lines name its test files, the vitest lines are left out.
# With -w <worktree> (a card's run given TEST_GIVEN files: watch(), wideeach()), a `-- ok|FAIL <file>` line counts only
# when it names a test file of that worktree's index (testtracked(), lib/issues.sh, and each indexed file the test
# patterns take, testpaths(), as a card's run selects by them: bug, with no tests.patterns in the pack a passed
# conveyor/pylib/tests/foreman/test_common.py was not counted), by its path or by the full path
# under the worktree; no file is opened. A self-test of a runner that prints its report lines for fixture files
# elsewhere, or for names of no test file, ran no other test file (#3165). A worktree whose test files cannot be
# listed counts each name, as with no -w.
testprogress() { # [-w <worktree>] <output file> [log...]
  local f x o i=1 w='' tl=''; [ "${1:-}" != -w ] || { w=$2; shift 2; }; f=$1; shift
  [ -z "$w" ] || tl=$(set -o pipefail; testtracked "$w" && git -C "$w" -c core.quotePath=false ls-files | testpaths) 2>/dev/null || w=''
  # Each file is read after a line of one \036, so the awk tells the output (n 1) and each log (n 2, ...) apart; then, after a line `\037 <n> <k>`, the output a run on slots still holds of log n's k-th begun file (<log>.out/<k>, fileeach()): its `TESTRUN cases=` lines count while the output, read first, has no `== ` line of that file, so a file's count shows while it runs, and once. The group ends with `:`: a log with no held output (test-changed.log has no .out) ends its loop on a false test, and with pipefail (conveyor.sh) that failed the call, so watch() kept no live record.
  { for x in "$f" "$@"; do printf '\n\036\n'; sed 's/\x1b\[[0-9;]*m//g' "$x" 2>/dev/null; done
    for x in "$@"; do i=$((i + 1)); for o in "$x".out/*; do [[ ${o##*/} =~ ^[0-9]+$ ]] && [ -f "$o" ] && printf '\n\037 %d %s\n' "$i" "${o##*/}" && sed 's/\x1b\[[0-9;]*m//g' "$o" 2>/dev/null; done; done; :; } | awk -v logs="$#" -v wt="${w%/}" -v tf=<(printf '%s\n' "$tl") '
    # tf: the test files of the worktree, a name a line, as a file: in one environment string a list of thousands of files was over the 128 KB limit of one, and the awk did not start ("Argument list too long", #3244).
    BEGIN { if (wt != "") { while ((getline t < tf) > 0) if (t != "") tk[t] = 1; close(tf) } }
    # inwt: the name is a test file of the worktree wt (tk, its list; a leading ./ or wt/ taken off); with no wt, each name is.
    function inwt(k) {
      if (wt == "") return 1
      while (substr(k, 1, 2) == "./") k = substr(k, 3)
      if (substr(k, 1, length(wt) + 1) == wt "/") k = substr(k, length(wt) + 2)
      return k in tk
    }
    $0 == "\036" { n++; next }
    substr($0, 1, 1) == "\037" { split($0, q, " "); pk = q[2] SUBSEP q[3]; next }
    pk != "" { if (/^TESTRUN cases=[0-9]+/) { sub(/^TESTRUN cases=/, ""); pc[pk] += $1 } next }
    /^test-changed: [0-9]+ web test file\(s\) selected/ { of += $2; seen = 1; next }
    # Beside logs, the `-- ok|FAIL <file>` lines of the output count too (a file run alone that ran others can print their results to stdout alone): each file counts once by its name, one the log names too as well.
    n == 1 && logs > 0 && !/^-- (ok|FAIL) / { if (/^TESTRUN cases=[0-9]+/) { sub(/^TESTRUN cases=/, ""); oc += $1 } else if (sub(/^== +/, "")) { sub(/[ \r]+$/, ""); shown[$0] = 1 } next }
    /^-- (ok|FAIL) / { # the name without the padding and the times a runner may put around it (`-- ok   a.test.ts 0s`)
      k = $0; sub(/^-- (ok|FAIL) +/, "", k); sub(/[ \r]+$/, "", k); while (sub(/ +[0-9][0-9.]*m?s$/, "", k)) ;
      if (k != "") { named[n, k] = 1; names[n] = 1; delete open[k] } }
    /^== / { k = $0; sub(/^== +/, "", k); sub(/[ \r]+$/, "", k); if (k != "") { open[k] = ++began; bg[n, ++bc[n]] = k } }
    /^ (✓|❯|×|↓) [^ ]+ \([0-9]+ tests?[ |)]/ { vitest[n, $2] = 1 }
    /^TESTRUN files=[0-9]+/ { sub(/^TESTRUN files=/, ""); of += $1; seen = 1 }
    /^TESTRUN cases=[0-9]+/ { sub(/^TESTRUN cases=/, ""); cof += $1 }
    END {
      for (i in pc) if (!((i in bg) && (bg[i] in shown))) oc += pc[i]
      for (i in named) { split(i, p, SUBSEP); if (!(p[2] in ran) && inwt(p[2])) { ran[p[2]] = 1; run++ } }
      for (i in vitest) { split(i, p, SUBSEP); if (!(p[1] in names) && !(p[2] in ran)) { ran[p[2]] = 1; run++ } }
      over = seen && run > of ? run - of : 0
      # now: the file begun last that has not ended (the backslash doubled by "&&", as each awk reads it alike).
      last = 0; for (k in open) if (open[k] > last) { last = open[k]; cur = k }
      if (last) { gsub(/\\/, "&&", cur); gsub(/"/, "\\\"", cur); cur = ",\"now\":\"" cur "\"" }
      printf "{\"run\":%d,\"of\":%s,\"cases\":%s%s%s}\n", (over ? of : run), (seen ? of + 0 : "null"), (cof > 0 ? cof + 0 : oc > 0 ? oc + 0 : "null"), (over ? ",\"over\":" over : ""), cur }'
}

# Waits for a running step and keeps its live record (README.md) while it runs; returns the step's exit. Only the whole lines the output file has gained since the last look are read,
# so a long session costs no more each time. A session's tokens are those of each answer of the model, counted once (an answer is several events with one id, the same usage on each);
# its output tokens are reported in full only when the session ends, so the reading runs a little low. A test run is counted whole each time, from its output and the logs it wrote (testlogs): files
# selected are the `TESTRUN files=N` lines and the web half's `N web test file(s) selected`, files run the distinct
# files the `-- ok|FAIL <file>` lines (in a run given TEST_GIVEN files, only those of test files of the worktree) and vitest's line a file name, never more than those selected (over: how many
# more ran; testprogress()). A runner that also prints its log's lines is counted once. A run that names no files
# selected has of from the size of the card's test list (list.files) when that has one (#385).
# Its cases (tests: {done, of, failed}) are counted only when `TESTRUN cases=N` lines say how many were selected
# (several add up) and that is above 0, else tests is null (#385: a run of whole files prints cases=0): done and
# failed are the cases its runner named as ended (testdone()).
# files.now ({file, at}) names the file that runs now (testprogress() now) and when this watch first saw it begin, so a slow file and a hung run can be told apart (#433); left out while no file runs.
# A test run's `progress` (which health reads beside `last`, so the Foreman calls no running test step stuck while it
# moves) is when the run began, then when a case of its runner last began or ended (testcases(), testdone()); its
# `list` is the list of tests the command was given (<worktree>.testlist, tests()); its `before` is the seconds of the
# run before it in the same Test step (TEST_BEFORE: tests() runs the failed cases again at once), left out on a first.
# A review's tokens are not in its stream before its turn ends: Codex writes the running total (`token_count`) to the session file it keeps under its home, named after the thread the stream opens with. rollout() (lib/claudelast.sh) finds that file.
liveusage() { { if [ $# = 0 ]; then printf '%s' "${WATCHED:-}"; else cat "$1"; fi; } 2>/dev/null | jq -c '.usage | objects | select((.input | type) == "number" and (.output | type) == "number") | {input_tokens: (.input + (.read // 0)), cached_input_tokens: (.read // 0), output_tokens: .output}' 2>/dev/null; } # [live file]: the running total watch() last gave a Codex review's live record from its session file (that live file's, else WATCHED: the last record of the live file watch() just removed), as that file writes it: what a review that ended before its turn did spent, when its session file then holds none; nothing when the record holds no usage
# A build, fix, rebase, review or judge (judgerun(), lib/judgerun.sh) that makes no progress for STUCK awake seconds is ended, on any CLI (an agy one too: in print mode it can stall with no output on a tool call that asks for a permission): no new output line (its live record's `last`), no file of its worktree changed and no new commit there (holds(), asked only once the output has been quiet that long, so a session's files cost nothing while it talks).
# Output is a whole new line, and of a Codex review's session file a new token count read from it: bytes with no newline (a spinner, a line cut short) move the file's size and are no progress.
# Read output first. A newer worktree change starts another wait when found. Keep its wall time for the record.
# Its exit is then the ended process's, and <worktree>.stalled holds when its progress stopped; a step that begins with that file there is the one run after such a stall, and its live record says so (stalled: that time).
# A file's change time counts beside its modification time: a write that keeps the old modification time (`cp -p`, a restore from an archive) moves neither that nor its folder's, and the change time is the one no write can set.
holds() { # <worktree>: when it last changed, epoch seconds: the newest of its files and folders, ignored ones too, and of its HEAD
  local g
  g=$(git -C "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null) || g=''
  { find "$1" ${g:+"$g/HEAD" "$g/logs/HEAD"} -printf '%T@\n%C@\n' 2>/dev/null; git -C "$1" log -1 --format=%ct 2>/dev/null; } \
    | awk -v n="$EPOCHSECONDS" '{t = int($1)} t <= n && t > m {m = t} END {print m + 0}' # a time after now is a wrong clock, not progress
}
watch() { # <pid> <output file> <live file> <step> [the model it runs on] [the program that runs it: codex for a Codex build, fix or rebase, antigravity for an agy one] [the effort it runs at] [the CLI its seat runs it on: the live record's seatCli, which stopped() puts on its line as cli and the Card Inspector's running step reads]
  local pid=$1 f=$2 out=$3 st='' new who rc=0 timer n have=0 size=0 now logs outs roll='' rsize=0 wt=${3%.live} was='' seen=$EPOCHSECONDS at lines=0 rhave=0 rn cs dn cx=false ag=false wn wb wk=0 gk='' cpu=0 cpt=0 pin='' tp='' tt='' tk=0 me=$BASHPID
  local awake seen_awake wall=$seen prev_wall prev_awake elapsed
  if [ "$4" != test ]; then awake=$(p_awake); seen_awake=$awake; fi
  [ "${6:-}" != codex ] || cx=true; [ "${6:-}" != antigravity ] || ag=true; IFS=$'\t' read -r tp tt < <(stdb ask card "${wt##*/}" 2>/dev/null | jq -rs 'map(objects | select(.step == "worktree" and (.pid | type) == "number")) | last | select(.) | "\(.pid)\t\(.started // "")"' 2>/dev/null); p_alive "$tp" "$tt" || tp='' # tp: the card's own process, the pid and start of its last worktree line (as health and retry read it), while it runs; none for a live file that is not a card's (a run on main, a snapshot)
  # rm only when there is a file to remove (#532: most steps have none).
  [ "$4" = test ] || { [ ! -e "$wt.stalled" ] && [ ! -L "$wt.stalled" ]; } || { [ ! -s "$wt.stalled" ] || was=$(<"$wt.stalled"); rm -f "$wt.stalled"; }; [ ! -e "$f.wait" ] || rm -f "$f.wait" # <output file>.wait: one an earlier watch left (a stop between its wait and its read) is not this step's
  while :; do # each look: first the action the step names itself (<live file>.act, one line, judgeact() in lib/judgerun.sh: a judge's, while its input is written and as its CLI starts), taken whole by a rename so a write after it is the next look's; it holds (pin) from the first record on, over the actions its output names later in the look, so a running judge keeps it
    [ ! -e "$out.act" ] || ! mv -f "$out.act" "$out.act.r" 2>/dev/null || { pin=$(<"$out.act.r"); rm -f "$out.act.r"; [ -z "$st" ] || { new=$(jq -c --arg a "$pin" '.action = $a' <<<"$st" 2>/dev/null) && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"; }; }; [ -n "$st" ] || { st=$(jq -cn --arg s "$4" --argjson p "$pid" --arg m "${5:-}" --arg e "${7:-}" --arg sc "${8:-}" --arg w "$was" --arg a "$pin" --slurpfile tl <([ "$4" != test ] || cat "$wt.testlist" 2>/dev/null) --arg b "${TEST_BEFORE:-}" '{step: $s, at: (now | todate), last: null, turns: 0, pid: $p}
      + (if $s == "test" then {progress: (now | todate), files: {run: 0, of: null}, tests: null} + (if $tl[0] | type == "object" then {list: $tl[0]} else {} end)
          + (if $b == "" then {} else {before: ($b | tonumber)} end) else {} end)
      + (if $m == "" then {} else {model: $m} end) + (if $e == "" then {} else {effort: $e} end) + (if $sc == "" then {} else {seatCli: $sc} end) + (if $w == "" then {} else {stalled: $w} end) + (if $a == "" then {} else {action: $a} end)') \
      && [ -n "$st" ] && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"; } || st='' # the live record, made at the first look and at each look until it is: a first jq that failed left the state empty, each later look failed on it, and the session had no live record (issue 1524); pid: the process watched (health: a session whose record names none runs no session now)
    sleep "$LIVE" > /dev/null 8>&- & timer=$!
    # A bash before 5.3 takes a step that ended off its job table as a job starts (the timer): `wait -n` says "no such
    # job" and waits out the timer (#1319). A step that ended is asked for by itself, below, for its kept status.
    who=''; kill -0 "$pid" 2>/dev/null && wait -n -p who "$pid" "$timer" 2>/dev/null; rc=$?
    kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null
    [ "$who" != "$pid" ] || break
    kill -0 "$pid" 2>/dev/null || { wait "$pid" 2> "$f.wait"; rc=$?; break; }
    [ -n "$who" ] || break
    # A card that gave way (giveway()): once a card took its turn, the live record names it (gaveWay: its issue); no jq while it has no claim (#1542).
    [ -s "${out%.live}.claim" ] && new=$(jq -c --argjson st "$st" 'select(.away == true and (.to | type) == "number" and .to != $st.gaveWay) | $st + {gaveWay: .to}' "${out%.live}.claim" 2>/dev/null) \
      && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"
    # A guard that failed twice (guard-dispatch.sh or guardrun.sh) ends the session, as OpenCode and Codex ignore "continue": false: at the look after the one that saw it (gk), as each of them records the failure before it gives the session the refusal, which the session reads in between.
    [ "$4" = test ] || [ ! -s "$wt.guardfail" ] || ! awk -F'\t' '++n[$1] == 2 { f = 1 } END { exit !f }' "$wt.guardfail" || { [ -z "$gk" ] && gk=1 || { kill "$pid" 2>/dev/null; wait "$pid" 2> "$f.wait"; rc=$?; break; }; }
    [ -z "$tp" ] || { tk=$(p_cpurose "$tp" "$tk" "$me") && new=$(jq -c --argjson t "$EPOCHSECONDS" '.treeCpuAt = ($t | todate)' <<<"$st") && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"; }; if [ "$4" = test ]; then # treeCpuAt: the newest CPU use of any process under the card's own process, whatever the step (health: a card whose tests run is not late), read at each look before any step's branch can end it (the test step's does); neither a stopped process nor this watching shell's own use counts (p_cpurose())
      mapfile -t logs < <(testlogs "${f%.test}")
      mapfile -t outs < <(find "${f%.test}.testlog" -mindepth 2 -maxdepth 2 -type f -path '*.out/*' 2>/dev/null) # the output a run on slots holds of each file (fileeach()), so a count it prints shows live
      now=$(p_stat "$f" "${logs[@]}" "${outs[@]}" | awk '{s = s "," $1; if ($2 > t) t = $2} END {if (NR) print s " " t}')
      cs=$(testcases "${f%.test}"); dn=$(testdone "${f%.test}")
      [ -n "$now" ] && [ "${now% *} $cs $dn" != "$size" ] || continue
      # A case that began or ended (its runner's cases folder) is progress, though nothing was printed.
      [ "$cs $dn" = "${size#* }" ] || st=$(jq -c '.progress = (now | todate)' <<<"$st")
      size="${now% *} $cs $dn"
      new=$(testprogress ${TEST_GIVEN:+-w "$wt"} "$f" "${logs[@]}" \
        | jq -c --argjson st "$st" --argjson t "${now##* }" --argjson cs "$cs" --argjson dn "$dn" '$st + {files: ({run, of: (.of // $st.list.files)} + (if .over then {over} else {} end)
              + (.now as $f | if $f == null then {} elif $st.files.now.file == $f then {now: $st.files.now} else {now: {file: $f, at: (now | todate)}} end)),
            tests: (.cases as $n | if $n == null then null else {done: $dn.done, of: $n, failed: $dn.failed} end), last: ($t | todate), cases: $cs}' 2>/dev/null) \
        && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"
      # A run given TEST_GIVEN test files (a card's run and the bug-card check, tests(), testlist.sh bugrun(); never the full test
      # suite) that reports more (the files it says it selected, or those it ran) than those is ended at once, every
      # process under it (#350: a card never runs the whole suite): <worktree>.wide holds that count. Run file by file (filecmd(), lib/testrun.sh: a `== <file>` line in its log `files` as each begins), a run that reports more files than it began is ended too (an invocation given the first of two that runs both); the begun ones are read last, so one begun meanwhile is no false stop. So is one whose files before the k-th reported more than k - 1 (wideeach(): one that ran both and ended, and the next began, between two looks).
      if [ -n "${TEST_GIVEN:-}" ] && [ ! -e "$wt.wide" ] && wn=$(jq -r '[.files.run + (.files.over // 0), .files.of // 0] | "\(.[0]) \(max)"' <<<"$st" 2>/dev/null) && [[ $wn =~ ^[0-9]+\ [0-9]+$ ]]; then
        wb=$(sed -n 's/^== //p' "$wt.testlog/files" 2>/dev/null | sort -u | wc -l); if [ "${wn#* }" -gt "$TEST_GIVEN" ] || { [ "$wb" -gt 0 ] && [ "${wn% *}" -gt "$wb" ]; }; then echo "${wn#* }" > "$wt.wide"; endall "$pid"; elif wn=$(wideeach "$wt" "$wk"); then endall "$pid"; else wk=$wn; fi; fi
      continue
    fi
    prev_wall=$wall
    prev_awake=$awake
    wall=$EPOCHSECONDS
    awake=$(p_awake)
    # A Codex review's, or a Codex session's: its running total, from the session file Codex keeps (a resumed try's less the total that file held before it: cxtry(), lib/claudelast.sh).
    if [ "$4" = review ] || [ $cx = true ]; then
      [ -n "$roll" ] || roll=$(rollout "$f")
      if [ -n "$roll" ] && now=$(p_stat "$roll") && [ "${now% *}" != "$rsize" ]; then
        rsize=${now% *}; rn=$(grep -c '"token_count"' "$roll")
        new=$(cxtry "$f" "$roll" "$(cxtotal "$roll")" | jq -c --argjson st "$st" --argjson t "${now#* }" '{input: ((.input_tokens // 0) - (.cached_input_tokens // 0)), read: (.cached_input_tokens // 0), output: (.output_tokens // 0)} as $u
            | $st + {usage: (if $st.step == "review" then $u else {input: $u.input, write: 0, write1h: 0, read: $u.read, output: $u.output} end),
                     last: ([($t | todate), ($st.last // "")] | max)}' 2>/dev/null) \
          && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out" \
          && [ "$rn" -gt "$rhave" ] && rhave=$rn && seen=$EPOCHSECONDS && seen_awake=$awake
      fi
    fi
    if now=$(p_stat "$f") && [ "${now% *}" != "$size" ]; then
      size=${now% *}; n=$(wc -l < "$f"); [ "$n" -le "$lines" ] || { lines=$n; seen=$EPOCHSECONDS; seen_awake=$awake; } # the new whole lines, read by one awk that prints no line past n (it exits on reading line n + 1, never at a pipe's close): a `tail | head` failed each look that found more after them (a line written since, or one half written), as the loop runs with SIGPIPE ignored (systemd's IgnoreSIGPIPE, kept by machineloop()): tail got EPIPE, pipefail failed the look and its lines were never read
      new=$(awk -v a="$have" -v b="$n" 'NR > b {exit} NR > a' "$f" | jq -cRn --argjson st "$st" --argjson t "${now#* }" --argjson cx "$cx" --argjson ag "$ag" --arg wt "$wt" --arg pin "$pin" '
        def use: (.cache_creation.ephemeral_1h_input_tokens // 0) as $h | {input: (.input_tokens // 0), write: ((.cache_creation_input_tokens // 0) - $h),
          write1h: $h, read: (.cache_read_input_tokens // 0), output: (.output_tokens // 0)};
        def plus($b): with_entries(.value += ($b[.key] // 0)); def minus($b): with_entries(.value = ([.value - ($b[.key] // 0), 0] | max)); def u0: {input: 0, write: 0, write1h: 0, read: 0, output: 0};
        def sofar: (.cur // {}) as $c | (.done // u0) | plus($c); def bym: (.cur // {}) as $c | (.bmd // {}) as $d | $d + (if .cm == null then {} else {(.cm): (($d[.cm] // u0) | plus($c))} end); # the answers so far; each model'"'"'s
        # The card'"'"'s worktree path reads worktree before the cut, so a long path does not push the end of a command
        # out of its 80 characters (a path that only starts with it, the card'"'"'s <worktree>.wide, is kept).
        def tree: if $wt == "" or . == "" then . else split($wt) as $p | reduce $p[1:][] as $x ($p[0];
          . + (if $x | test("^($|[/\\s;&|)\"'"'"'])") then "worktree" else $wt end) + $x) end;
        def short: tostring | gsub("\\s+"; " ") | tree | .[0:80];
        # What the step is doing now: the tool a session called last, with what it names, or that it writes or
        # thinks; the item a review started last (a command with its text).
        def act: [.content | arrays | .[] | objects
          | if .type == "tool_use" then (.name // "a tool" | tostring) + ((.input // {} | objects | .command // .file_path // .pattern // .description // .url // null)
              | if . == null then "" else ": " + short end)
            elif .type == "text" then "writing" elif .type == "thinking" then "thinking" else empty end] | last;
        def item: if .type == "command_execution" then "command: " + (.command // "" | short) else (.type // "working" | tostring | gsub("_"; " ")) end;
        # An OpenCode session (opencoderead.jq) or review (OCREVIEWREAD): a step_finish is one call of the model, its tokens and cost; a
        # tool_use is a call that ended, named as a Claude tool call is. A step that reports no cost leaves cost out
        # from then on (ocost false), never guessed.
        def ocuse: .tokens | {input: (.input // 0), write: (.cache.write? // 0), write1h: 0, read: (.cache.read? // 0), output: ((.output // 0) + (.reasoning // 0))};
        def ocact: (.tool // "a tool" | tostring) + ((.state.input? // {} | objects | .command // .filePath // .pattern // .description // .url // null)
          | if . == null then "" else ": " + short end);
        # A line with nothing in it is no output: a session that stalls may still be sent such lines, and stays silent. A line this cannot read (JSON that is no event object, or an event of a shape it does not know) is passed over, still output (last): its error failed each later look, which read it again, so the live record stopped there for the rest of the session (issue 1524).
        [inputs] as $ls | reduce $ls[] as $l ($st; . as $kept | try (
          ($l | fromjson? // null) as $e
            # An OpenCode build or review: read first, so the events of a review never reach the reading of a Codex review.
            | if (.model // "" | startswith("opencode:")) then
                if $e.type == "step_finish" and ($e.part.tokens | type) == "object" then
                  .turns += 1 | ($e.part | ocuse) as $u
                  | .usage = ((.usage // {input: 0, write: 0, write1h: 0, read: 0, output: 0}) | del(.cost) | plus($u))
                  | .ocost = (if .ocost == false or ($e.part.cost | type) != "number" then false else (.ocost // 0) + $e.part.cost end)
                  | if .ocost == false then . else .usage.cost = .ocost end
                elif $e.type == "tool_use" and ($e.part | type) == "object" then .action = ($e.part | ocact)
                elif $e.type == "text" then .action = "writing" elif $e.type == "reasoning" then .action = "thinking" else . end
            # An agy session or review (6th argument antigravity; its events {event, <its name>: {...}}, as AGYREAD reads them): a step that ended (state DONE) is a turn, its usage added when it gives one; a tool step is the action, with the command or path its args name; an agent_response is "writing"; a result'"'"'s usage (agy sums it over the turns; its input_tokens may hold the cache reads or not, as AGYUSE reads both) is the whole so far.
            elif $ag then '"$AGYUSE"' # agyuse: AGYUSE (lib/agy.sh)
                if $e.event == "step_update" and ($e.step_update | type) == "object" then $e.step_update as $s | (if $s.state == "DONE" then .turns += 1 | if ($s.usage | type) == "object" then .usage = ((.usage // u0) | plus($s.usage | agyuse)) else . end else . end)
                  | if $s.step_type == "tool" then .action = (($s.tool_name // "a tool" | tostring) + ($s.args? // {} | objects | .CommandLine // .AbsolutePath // .Path // .TargetFile // .DirectoryPath // .SearchPath // .Query // .Pattern // null | if . == null then "" else ": " + short end)) elif $s.step_type == "agent_response" then .action = "writing" else . end
                elif $e.event == "result" and ($e.result.usage | type) == "object" then .usage = ($e.result.usage | agyuse) else . end
            # A Claude turn'"'"'s result: its whole usage (rdone, the sum of the results so far), with the answers after the last result added (rbase: the answers'"'"' sum at it), is the reading when its
            # answers report less (a route whose stream gives every answer usage 0, #391). The last result'"'"'s modelUsage (mu), its usage readable or not, with each model'"'"'s answers after it (rbm), is the split by model the Board prices (stats.byModel, as sessionread.jq gives it).
              elif $e.type == "result" then (if ($e.usage | type) == "object" then .rdone = ((.rdone // u0) | plus($e.usage | use)) | .rbase = sofar else . end) | .rbm = bym | .mu =($e.modelUsage | if type == "object" then with_entries(.value |= {input: ((.inputTokens? | numbers) // 0), write: ((.cacheCreationInputTokens? | numbers) // 0), read: ((.cacheReadInputTokens? | numbers) // 0), output: ((.outputTokens? | numbers) // 0)}) else null end)
            # A Claude review streams as a session does: its answers are read as a session'"'"'s.
              elif .step == "review" and $e.type != "assistant" then
                (if $e.type == "item.completed" then .turns += 1 else . end)
                | if $e.type == "item.started" and ($e.item | type) == "object" then .action = ($e.item | item) else . end
              # A Codex session (codexread.jq): each item it completed is a turn (not the notices Codex gives as
              # error items), the item it started last is the action, and a completed turn holds its usage.
              elif $cx then
                if $e.type == "item.completed" and ($e.item | type) == "object" and $e.item.type != "error" then
                  .turns += 1 | if $e.item.type == "agent_message" then .action = "writing" elif $e.item.type == "reasoning" then .action = "thinking" else . end
                elif $e.type == "item.started" and ($e.item | type) == "object" then .action = ($e.item | item)
                elif $e.type == "turn.completed" and ($e.usage | type) == "object" then
                  .usage = ($e.usage | {input: ((.input_tokens // 0) - (.cached_input_tokens // 0)), write: 0, write1h: 0, read: (.cached_input_tokens // 0), output: (.output_tokens // 0)})
                else . end
              elif $e.type == "assistant" and ($e.message | type) == "object" and ($e.message | act) != null and ($e.message.usage | type) != "object" then .action = ($e.message | act)
              elif $e.type == "assistant" and ($e.message.usage | type) == "object" and ($e.message.id | type) == "string" then
                (if .id == $e.message.id then . else (.cur // {}) as $c | .done = ((.done // u0) | plus($c)) | .bmd = bym | .turns += 1 end)
                | .id = $e.message.id | .cm = ($e.message.model | if type == "string" and . != "" then . else $st.model // "" end) | .cur = ($e.message.usage | use) | .cur as $c | .usage = (.done | plus($c))
                | (($e.message | act) // .action) as $a | if $a == null then . else .action = $a end
              else . end) catch $kept)
          | if (.rdone | type) == "object" then (.rbase // u0) as $b | (sofar | minus($b)) as $a | (.rdone | plus($a)) as $r | (if (.usage // {} | del(.cost) | [.[]] | add // 0) < ($r | [.[]] | add) then .usage = $r else . end) else . end
          | bym as $now | (.rbm // {}) as $was | if (.mu | type) != "object" then . else .stats.byModel = (reduce ($now | keys[]) as $k (.mu; ($now[$k] | minus($was[$k] // u0)) as $d | if $was[$k] != null and ($d | add) == 0 then . else .[$k] = ((.[$k] // {input: 0, write: 0, read: 0, output: 0}) | .input += $d.input | .write += $d.write + $d.write1h | .read += $d.read | .output += $d.output) end) | with_entries(.key as $k | .value += (if $now[$k] == null then {} else {write1h: $now[$k].write1h} end)) | del(.["<synthetic>"])) end
          # zero: a Claude session whose answers so far all report usage 0, and no result yet: its cost is read when its step ends (sofar in snapshot.sh), not "no reading yet".
          | .zero = (.id != null and (.usage // {} | [.[] | numbers] | add // 0) == 0)
          | if any($ls[]; test("\\S")) then .last = ([($t | todate), (.last // "")] | max) else . end | if $pin == "" then . else .action = $pin end' 2>/dev/null) && [ -n "$new" ] && st=$new && have=$n && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"
    fi; [ "$4" = review ] || [ $((EPOCHSECONDS - cpt)) -lt $((SESSION_STUCK / 10)) ] || { cpt=$EPOCHSECONDS; cpu=$(p_cpurose "$pid" "$cpu") && new=$(jq -c --argjson t "$cpt" '.cpuAt = ($t | todate)' <<<"$st") && [ -n "$new" ] && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"; } # a session's CPU use, a sign of life beside its output (health): read from the first look on, each tenth of SESSION_STUCK, its last use is cpuAt, the look that read it (p_cpurose())
    # Give the process one more look to flush output after a suspend.
    (( wall - prev_wall - (awake - prev_awake) <= 30 )) || continue
    elapsed=$((awake - seen_awake))
    (( elapsed >= 0 )) || elapsed=0
    [ "$elapsed" -ge "$STUCK" ] || continue
    at=$(holds "$wt")
    if [ "$at" -gt "$seen" ]; then
      seen=$at
      seen_awake=$awake
      new=$(jq -c --argjson t "$seen" '.progress = ($t | todate)' <<<"$st") && st=$new && printf '%s\n' "$st" > "$out.tmp" && mv -f "$out.tmp" "$out"
      continue
    fi
    jq -rn --argjson s "$seen" '$s | todate' > "$wt.stalled"; kill "$pid" 2>/dev/null; wait "$pid" 2> "$f.wait"; rc=$?; break
  done; WAITSAID='' WAITLOST=''; [ ! -e "$f.wait" ] || { WAITSAID=$(head -n 1 "$f.wait"); ! grep -q 'is not a child of this shell' "$f.wait" || WAITLOST=1; cat "$f.wait" >&2; rm -f "$f.wait"; } # what the shell's own wait said (<output file>.wait, read, put whole on watch()'s stderr, the card log of every step, and removed), for session1(): WAITSAID, its first line; WAITLOST=1 when it lost the step's exit status ("pid N is not a child of this shell", exit 127); neither when no wait said anything
  # A run given TEST_GIVEN files that ended between two looks (a fast runner that ran more and exited) is counted once more, whole, and file by file (wideeach()): over the count, it is a wide run all the same.
  [ "$4" != test ] || [ -z "${TEST_GIVEN:-}" ] || [ -e "$wt.wide" ] || wideeach "$wt" "$wk" > /dev/null || { mapfile -t logs < <(testlogs "$wt"); wn=$(testprogress -w "$wt" "$f" "${logs[@]}" | jq -r --argjson st "$st" '[.run + (.over // 0), .of // $st.list.files // 0] | max' 2>/dev/null); ! [[ $wn =~ ^[0-9]+$ ]] || [ "$wn" -le "$TEST_GIVEN" ] || echo "$wn" > "$wt.wide"; }
  WATCHED=$st; rm -f "$out" "$out.tmp" "$out.act" "$out.act.tmp" "$out.act.r"; return $rc # WATCHED: the last record of the live file, which goes now, for liveusage() in the caller's shell (codexreview()); empty when none was written
}

# What a session's output (stream-json, one event a line) says of it, as the fields of its line, and ok:
# whether its last result says it succeeded. Always one object: a usage that cannot be read leaves tokens and usage
# out and says why (unread), a stat that cannot be read is null, and the card goes on either way.
# A session can hold more than one result: a task notification after the first result starts a second turn, and
# each turn ends with a result of its own whose usage, num_turns and permission_denials are that turn's (card 3876's
# fix session: two results, which printed two objects where one was read, and the line could not be written). So
# usages, turns and refusals add up over the results; answers after the last result (a turn a timeout cut off) are
# added from the answers themselves, each answer once (the usage of its last event). modelUsage and duration_api_ms
# are the session's totals so far: the last result's and the largest are taken. That reader, SESSIONREAD, is set
# below, after lib/claudelast.sh, whose CPDEFS goes before it.
SESSID='first(inputs | fromjson? | objects | .session_id | strings | select(test("^[0-9A-Za-z-]+$")))' # SESSID: the session id a Claude output's events name
# A Claude session's fields when its output holds no token usage: Claude Code's own transcript of that session is
# read with SESSIONREAD (each answer once: the usage of its last event), and its tokens, usage, cacheFirst, requests, readBands and the models
# that ran take the place of unread, so the step is priced. The transcript is <account folder, ~/.claude for the default
# login>/projects/<the worktree's real path, each character but a letter or digit made ->/<session id>.jsonl, the id the
# output's events name. Fields that hold a usage, an output that names no session, and a transcript that is missing or
# holds no whole usage leave the fields as they are (unread says why).
transcribed() { # <the step's fields> <output file> <worktree> <account folder, "" for the default login>
  local id p t u
  if jq -e '(.usage | type) != "object"' <<<"$1" >/dev/null 2>&1 \
    && id=$(jq -rRn "$SESSID" "$2" 2>/dev/null) && [ -n "$id" ] \
    && p=$(claudeprojdir "$3" "$4") && t=$p/$id.jsonl && [ -s "$t" ] \
    && u=$(jq -cRn --arg m "$(jq -r '.model // ""' <<<"$1")" --arg e "" --argjson s 0 "$SESSIONREAD" "$t" 2>/dev/null | tail -n 1 \
      | jq -ce 'select((.usage | type) == "object" and .unread == null) | {tokens, usage, cacheFirst, stats: (.stats // {} | {models, byModel, cacheHit} + ({requests, readBands} | with_entries(select(.value != null))))}' 2>/dev/null); then
    jq -c --argjson u "$u" 'del(.unread) + {tokens: $u.tokens, usage: $u.usage} + (if $u.cacheFirst == null then {} else {cacheFirst: $u.cacheFirst} end) | .stats = ((.stats // {}) + $u.stats)' <<<"$1"
  else printf '%s\n' "$1"; fi
}
# An OpenCode session's output (`opencode run --format json`) gives the same fields (opencoderead.jq), a Codex session's
# (`codex exec --json`) too (codexread.jq), and an agy one's (AGYREAD: lib/agy.sh, sourced here, holds its CLI's parts).
. "$HERE/lib/agy.sh" && . "$HERE/lib/claudelast.sh" && . "$HERE/lib/hidden.sh" || return 1 # hidden.sh: hiddenseen(), after a session; claudelast.sh:the card's last Claude, OpenCode, Codex or agy session, which a fix resumes (claudelast(), fixresume(), fixlost())
OPENCODEREAD=$(<"$CODE/jq/opencoderead.jq")
# SESSIONREAD (above) and CODEXREAD, each with CPDEFS (lib/claudelast.sh) before it: the one test of a compaction line.
SESSIONREAD=$CPDEFS$(<"$CODE/jq/sessionread.jq")
CODEXREAD=$CPDEFS$(<"$CODE/jq/codexread.jq")
# What a Codex review's events say of it: its tokens and split (the turns completed, else $run, the running
# total its session file held), and its turns and tool calls by kind (the items that are not a message or reasoning), and cacheHit, the share of input read from the cache (null when no input). Nothing when no usage is there. cacheFirst: its first completed turn's {input (all its input tokens, cached among them), cached}, as a Claude line's keeps its first request's cache; none when no turn completed ($run is a running total, not a first turn).
REVIEWREAD='[inputs | fromjson? // empty] as $all
  | ([$all[] | select(.type == "item.completed") | .item.type // "item"]) as $it
  | ($all | map(select(.type == "turn.completed") | .usage | objects)) as $t
  | (if ($t | length) > 0 then $t elif $run != null then [$run] else [] end)
  | {input: (map((.input_tokens // 0) - (.cached_input_tokens // 0)) | add), read: (map(.cached_input_tokens // 0) | add), output: (map(.output_tokens // 0) | add)}
  | select(.input != null) | {tokens: {codex: (.input + .output)}, usage: ., model: $m, effort: $e, sec: $s, stats: {cacheHit: (if (.input + .read) > 0 then .read / (.input + .read) * 1000 | round / 1000 else null end),
    turns: ($t | length), tools: ($it | map(select(IN("agent_message", "reasoning", "item") | not)) | group_by(.) | map({key: .[0], value: length}) | from_entries)}} + (if ($t | length) > 0 then {cacheFirst: ($t[0] | {input: (.input_tokens // 0), cached: (.cached_input_tokens // 0)})} else {} end)'
# What an OpenCode run's events (opencode run --format json) say of it, always one object: the usage each step reports
# when it ends (step_finish: input, output, reasoning, cache read and write, each apart from the others, and cost, the
# dollars OpenCode prices them at), summed. usage is {input, write, read, output, cost}, reasoning counted as output, as
# OpenCode prices it, and cost where the Board prices an OpenCode step from (usage.cost), as an OpenCode build's is;
# tokens.codex (the review's count, whichever program runs it: inforce()) is input, cache writes and
# output, as a Claude review's leaves out the cache reads. cost is left out unless every step reports one; a usage that
# no step reports, or that a step reports only in part, or of a run with a step that did not finish (more step_start events than step_finish: it timed out or was stopped; bug: the finished steps' cost was the run's), is left out and unread says why. stats: its steps (turns) and its tool calls by tool.
OCREVIEWREAD='[inputs | fromjson? // empty | objects] as $all
  | [$all[] | select(.type == "step_finish") | .part] as $t
  | ($t | all((.tokens | type) == "object" and ([.tokens.input, .tokens.output, .tokens.reasoning, .tokens.cache.read?, .tokens.cache.write?] | all(type == "number")))) as $whole
  | {model: $m, effort: $e, sec: $s}
    + (if ($t | length) == 0 then {unread: (if ($all | length) == 0 then "the OpenCode output holds no event" else "the OpenCode output holds no token usage" end)}
       elif $whole | not then {unread: "a step of the OpenCode output reports no whole token usage"} elif ([$all[] | select(.type == "step_start")] | length) > ($t | length) then {unread: "a step of the OpenCode output did not finish, so its token usage is not known"}
       else {input: ($t | map(.tokens.input) | add), write: ($t | map(.tokens.cache.write) | add), read: ($t | map(.tokens.cache.read) | add),
           output: ($t | map(.tokens.output + .tokens.reasoning) | add)} as $u
         | {tokens: {codex: ($u.input + $u.write + $u.output)},
            usage: ($u + (if all($t[]; .cost | type == "number") then {cost: ($t | map(.cost) | add)} else {} end))} end)
    + {stats: {turns: ($t | length), tools: ([$all[] | select(.type == "tool_use") | .part.tool | strings] | group_by(.) | map({key: .[0], value: length}) | from_entries)}}'
# The answer of an OpenCode run: the text it wrote in the last of its steps that wrote any (a step's text parts, in
# order), ending in one newline (verdict() reads the last line).
OPENCODEANSWER='[inputs | fromjson? // empty | objects | select(.type == "step_start" or .type == "text")]
  | reduce .[] as $e ([]; if $e.type == "step_start" or length == 0 then . + [[]] else . end
      | if $e.type == "text" then .[-1] += [$e.part.text | strings] else . end)
  | map(select(length > 0)) | last // [] | join("\n") | sub("\\s+$"; "") | select(. != "")'
# A card that `control stop` ended with a session or review running: what that one used so far is written as
# a line of its step, result stopped (its model the one the live file names, else, with no live file, the one the tries saved so far name (<worktree>.spent, or a review's first attempt), else the one its output names; an Antigravity one's the model its output's init event names first, as agystopped() in lib/agy.sh reads it, else those; its seconds from its start line), so
# it is priced and counted when the card's lines move to the retried file. Called by the loop before the worktree
# goes; a line that cannot be written is said, and the stop goes on. A Claude build, fix or rebase gets its prompt-cache misses from its transcript (cachemisses(), lib/claudelast.sh), as a session's own line does, with those of the step's tries before the running one (<worktree>.out.tried, session1(): their misses, requests and readBands) added. A build, fix or rebase whose output holds no usage yet is read from its transcript (transcribed()), unless the running try is a fix that resumed the card's last session warm (<worktree>.out.resumed warm: its transcript holds the answers of the step that ran it; bug: a warm fix stopped before its first answer counted the build's requests), on the account its worktree line names (the loop's own ACCT is the default), and one still with no price keeps its output (outkeep()), as a session's line does; a review still with no price keeps its events and err (reviewkeep()), and one stopped before its first event (its first attempt or one that runs again) keeps them when its err holds anything (clean() removes them next). A line with no usage read still names the model when the live file or its output names one, so the Board can price it at that model's median (estimate_rest()); when neither names one, the line has no model (an empty one is dropped). A review that got the security check (its <worktree>.trust, trustreview() in lib/trust.sh) has "trust": true, as its card's review line would.
stopuse() { # <card> <issue>
  local wt=$CARDS/$1 last of o f m e s x y rs tx roll run='' kn='' cl='' sc ft=$CARDS/$1.firsttry # cl: the session is Claude Code's; sc: the CLI its seat ran it on (the live record's seatCli, watch()), the line's cli
  last=$(stdb ask last "$1" 2>/dev/null)
  [ "$(jq -r '.step' <<<"${last:-null}" 2>/dev/null)" = start ] || return 0
  # shellcheck disable=SC2034 # PICK and PICKCARD are read by line() in lib/records.sh
  local PICK='' PICKCARD=''; heldpick "$1" # the stopped line carries the card's pick (heldpick(), lib/records.sh)
  of=$(jq -r .of <<<"$last"); m=$(jq -r '.model // ""' "$wt.live" 2>/dev/null); sc=$(jq -r '.seatCli | strings' "$wt.live" 2>/dev/null); e=''; [ "$of" != review ] || { [ ! -e "$wt.live.judge" ] && [ ! -e "$wt.reviewed" ]; } || { m=$(jq -r '.model | strings' "$wt.reviewed" 2>/dev/null); sc=$(jq -r '.cli | strings' "$wt.reviewed" 2>/dev/null); } # stopped while its judge ran (judgecall()'s mark), or after the reviewer returned (<worktree>.reviewed, which card() writes then and began() removes at each start): the live record is the judge's, or gone, so the model and CLI are the review's own, whose events it reads. Bugs: the judge's were on the line; after the judge returned, none was
  s=$(jq -r '(now - (.time | fromdate)) | floor' <<<"$last" 2>/dev/null) || s=0
  # Stopped in the pause before a review ran again (no live file then), or before its second attempt wrote anything:
  # the first attempt (below) is all it used, on its model. While it is still .firsttry.new, the events are the first
  # attempt's own, stopped before reviewed() dropped them: read once, from it. Never told apart by file times, which
  # can be equal. A Claude, OpenCode or Codex review stopped before its first event keeps the err it wrote (reviewkeep()) here, before a branch below returns or reads the first attempt, whose price would skip the keep at the end.
  [ ! -s "$wt.firsttry.new" ] || ft=$wt.firsttry.new; [ "$of" != review ] || [ -s "$wt.events" ] || [ ! -s "$wt.err" ] || kn=$(reviewkeep "$wt" "")
  if [ "$of" = review ] && [ -s "$ft" ] && { [ ! -s "$wt.events" ] || [ "$ft" = "$wt.firsttry.new" ]; }; then
    [ -n "$m" ] || m=$(jq -r '.spent.model // ""' "$ft" 2>/dev/null); [ -n "$sc" ] || sc=$(jq -r '.spent.cli | strings' "$ft" 2>/dev/null); f=$(jq -cn --argjson s "${s:-0}" --arg m "$m" '{tokens: {}, usage: {}, model: $m, sec: $s}')
  # A Codex build, fix or rebase: its output opens as Codex's does. Its usage is its session file's running total, a resumed try's less the total that file held before it (cxtry(), lib/claudelast.sh).
  elif [ "$of" != review ] && head -n 1 "$wt.out" 2>/dev/null | grep -q '"thread.started"'; then
    roll=$(rollout "$wt.out"); [ -z "$roll" ] || run=$(cxtry "$wt.out" "$roll" "$(cxtotal "$roll")") # a resumed fix's less the build's total (cxtry())
    f=$(jq -cRn --arg m "$m" --arg e "" --argjson s "${s:-0}" --argjson run "${run:-null}" --rawfile roll "${roll:-/dev/null}" "$CODEXREAD" "$wt.out" 2>/dev/null | tail -n 1 | jq -c 'del(.ok) | del(.effort)' 2>/dev/null); [ -z "$roll" ] || rm -f "$roll"; elif [ "$of" != review ] && [ ! -s "$wt.out" ] && unpricedleft "$wt"; then f=$(jq -ce --argjson s "${s:-0}" 'objects | del(.step, .ok, .effort, .start) | .sec = $s' "$wt.spent" 2>/dev/null) || f=''; [ -n "$m" ] || m=$(jq -r '.model // ""' <<<"${f:-null}" 2>/dev/null) # stopped in a later try's wait, or before it began (watch() removed the live file, apitries() not yet written it again: the model is .spent's), that try with no output (refused on stderr alone), and a try before it with no price left its output (unpricedleft(), lib/records.sh): the line is what apitries() folded of the tries ($wt.spent), its seconds from the step's start as the waits count too, and outkeep() keeps that output before clean() removes it
  elif ! f=$(agystopped "$wt" "$of" "$m" "$e" "${s:-0}"); then case $of:$m in # an agy build, fix or rebase, or review: agystopped() (lib/agy.sh)
    build:opencode:* | fix:opencode:* | rebase:opencode:*) [ -s "$wt.out" ] || return 0
      f=$(jq -cRn --arg m "$m" --argjson s "${s:-0}" "$OPENCODEREAD" "$wt.out" 2>/dev/null | tail -n 1 | jq -c 'del(.ok)' 2>/dev/null) ;;
    # A Claude review is read as a session is, from its events.
    # A try stopped before its first event (its output emptied) still has the misses of the tries before it (.out.tried).
    build:* | fix:* | rebase:* | review:claude-*) o=$wt.out cl=1; [ "$of" != review ] || o=$wt.events
      if [ -s "$o" ]; then f=$(jq -cRn --arg m "$m" --arg e "$e" --argjson s "${s:-0}" --argjson clb "$(clbaseof "$o")" "$SESSIONREAD" "$o" 2>/dev/null | tail -n 1 | jq -c 'del(.ok, .cause) | del(.effort)' 2>/dev/null)
      elif [ "$of" != review ] && [ -s "$wt.out.tried" ]; then f=$(jq -cn --argjson s "${s:-0}" --arg m "$m" '{tokens: {}, usage: {}, model: $m, sec: $s}')
      else return 0; fi
      [ "$of" = review ] || { x=$(cardacctdir "$1") || x=''; rs=$(cat "$wt.out.resumed" 2>/dev/null); tx=''; [ ! -s "$o" ] || { [ "$rs" = warm ] || { y=$(transcribed "$f" "$o" "$wt" "$x"); [ "$y" = "$f" ] || [ "$rs" != retry ] || tx=1; f=$y; }; f=$(cachemisses "$f" "$o" "$wt" "$x" claude); }; [ ! -s "$wt.out.tried" ] || ! x=$(jq -ce --slurpfile p "$wt.out.tried" --arg tx "$tx" "$TRYFOLD"' addmisses($p[0]) | if $tx == "" then addreqs($p[0]) else . end' <<<"$f" 2>/dev/null) || f=$x; } ;; # rs, tx: <worktree>.out.resumed (session1()); a retry's transcript, when read, holds the earlier tries' requests
    review:opencode:*) [ -s "$wt.events" ] || return 0
      f=$(jq -cRn --arg m "$m" --arg e "$e" --argjson s "${s:-0}" "$OCREVIEWREAD" "$wt.events" 2>/dev/null | tail -n 1 | jq -c 'del(.effort)' 2>/dev/null) ;;
    review:*) [ -s "$wt.events" ] || return 0
      # A review stopped before its turn completed: its running total from its session file (as review() reads it), else its live file's.
      roll=$(rollout "$wt.events"); [ -z "$roll" ] || { run=$(cxtotal "$roll"); rm -f "$roll"; }
      [ -n "$run" ] || run=$(liveusage "$wt.live")
      f=$(jq -cRn --arg m "$m" --arg e "$e" --argjson s "${s:-0}" --argjson run "${run:-null}" "$REVIEWREAD" "$wt.events" 2>/dev/null | tail -n 1 | jq -c 'del(.effort)' 2>/dev/null) ;;
    *) return 0 ;;
  esac; fi
  [ -n "$f" ] || f=$(jq -cn --argjson s "${s:-0}" --arg m "$m" '{model: $m, sec: $s, unread: "the output of the stopped session could not be read"}')
  [ -n "$m" ] || f=$(jq -c 'if (.model | type) == "string" and .model != "" then . else del(.model) end' <<<"$f"); [ "$of" != build ] || f=$(jq -c --arg b "$(x=$(cat "$wt.out.prompt" 2>/dev/null); [[ $x =~ ^(full|lean)$ ]] || { [ -n "$cl" ] && buildlean && x=lean || x=full; }; echo "$x")" '.buildPrompt = $b' <<<"$f") # no live file (stopped in session1()'s wait before a stalled step runs again): the model its output names stays; a build line names the Build prompt its session started with, as session1()'s does: the one session1() wrote for it (<worktree>.out.prompt, from the card's CARDCTL, kept after the session ends, through the checks before its line, until the next session() or tidy(): the loop calls this with none, and the record may have changed since), else, with no such file (a card on code before it), lean for a Claude session under the record in force (buildlean()), else full
  # Stopped while a review ran again: the failed first attempt (reviewed()) is on the line, its tokens counted. A review still with no price then keeps its events and err, which clean() removes next (reviewkeep(); outkeep() keeps no review's): its reason names them.
  [ "$of" != review ] || { { ! x=$(jq -ce objects "$ft" 2>/dev/null) || f=$(jq -c --argjson f "$x" "$BOTHTRIES" <<<"$f"); }; [ -n "$kn" ] || [ ! -e "$wt.events" ] || ! jq -e "$UNPRICED" <<<"$f" >/dev/null 2>&1 || kn=$(reviewkeep "$wt" ""); }
  f=$(line "$1" "$2" "$of" stopped "$(jq -c --arg k "$kn" --arg sc "$sc" --arg tr "$([ "$of" != review ] || [ ! -e "$wt.trust" ] || echo y)" '. + {reason: ("stopped by control stop while it ran" + $k)} + (if $tr == "y" then {trust: true} else {} end) + (if $sc == "" then {} else {cli: $sc} end)' <<<"$f")") && locked append "$f" && { outkeep "$1" "$of" "$f" || :; } \
    || echo "conveyor: card $1 was stopped, but what its $of used could not be written to the card records" >&2
}
# A card that `control stop` ended: the line of what its running session or review used (stopuse()), then a warm line
# for each keep-warm ping that ended before the stop and is still in <worktree>.warm (warmrec(), lib/claudelast.sh),
# after that line, as stopuse() reads a review's usage only while its start is the card's last line. The card's shell,
# which held the ping's handle (kwp), is gone, so no warmoff() records them. Bug: clean() removed <worktree>.warm, and
# the pings' tokens and price were on no line.
stopped() { # <card> <issue>
  stopuse "$1" "$2"
  [ -s "$CARDS/$1.warm" ] || return 0
  # shellcheck disable=SC2034 # PICK and PICKCARD are read by line() in lib/records.sh
  local PICK='' PICKCARD=''; heldpick "$1" # each warm line carries the card's pick, as the stopped line does
  warmrec "$1" "$2" "$CARDS/$1"
}
# One headless session with the safety hooks only and no subagents; model and effort are read at each launch (seat(): the control record's).
# Output goes to a file, not a pipe, so a killed session's children cannot hold the loop: the session's events, one
# JSON object a line as they come, the last of them its result. Prints the step's record fields: its fresh tokens,
# the split the dashboard prices (cache writes apart by lifetime, cache reads), and the model and effort it ran on.
# An API-side error that is not about the card (a Cloudflare 403 challenge, 429, 5xx, overloaded, connection reset)
# is no card failure: four cards blocked within three minutes of one Cloudflare outage, and the same host's sessions
# worked minutes later. APIERROR reads it from a session's output: the name of the error its last result ends with,
# nothing when that result is anything else (an overloaded or a connection-reset result is one with or without the
# words "API Error" before it; a line that starts "You've hit your ... limit", the usage limit of the account, is a
# 429: Claude Code ends such a session on exit 1 with no status in its words, and the next try and the queue wait
# for the reset it names, limitreset()); a session that ended with no result at all said it on stderr, if anywhere, so there it
# is read from what the session wrote there ($e). A Codex review says it in its stream's last error or turn.failed
# event, the status there after the word "status" when Codex names it its own way, or, when its stream names no such
# error, in the last line of what it wrote to stderr. The same session, a build's, a fix's or a review's
# (Claude's, Codex's or OpenCode's), then runs again
# after 1, 2, 4 and 8 times API_PAUSE (the live record says so meanwhile), and only a fifth such result fails it, naming
# the error. What the refused tries used is added to the step's tokens, usage and seconds. Each such error is marked
# (APIERR: the time until which it is fresh): while it is fresh the loop picks no card (run()) and no card starts a
# session, a Codex review among them (apihold()), so one outage does not burn through the queue.
# APISAID: the words a failed session's output ends with ($codex: whether it is Codex's, a review's or a build's). A Claude session's are
# its error result. Codex's are its error event, or a line that is no JSON at all: Codex can say
# "API Error: 429" in plain words, and that is an error as an event is. Only Codex's words name a status after the
# word "status": a Claude session's result is the card's own words too, and "expected status 500, got 200" is a failed test, not an outage. An OpenCode session's or review's (codex false) are its last error event, {type: "error", error: {type, message, status}} (status the provider's HTTP status): its message (else its type), after "API Error: Connection error: " when its type is provider.transport (the connection was lost, timed out or never made, as in "Connection lost while reading the response", whatever status it names: one lost after a 200 came names that 200), else after "API Error: <status>" when the event names a status as a number, so a 429, a 5xx or a lost connection is read as Claude's is, and an overloaded or connection-reset message as Claude's words are; the status is the event's own field, never the model's words. An agy session's or review's (codex false) are its last result event's, {event: "result", result: {status, error}}, read as a Claude result, an error one when its status is ERROR: its error (a text, or the message of an object). That error is agy's own words, never the model's answer, so a 429 or a 5xx it names (a number code, status or statusCode of an object, else a word of the text) comes after "API Error: <status>", as an OpenCode status does.
APISAID='([inputs | select(test("\\S")) | (fromjson? // {type: "plain", message: .}) | objects | if .event == "result" and (.result | type) == "object" then .result.error as $x | ((if ($x | type) == "object" then $x.message else $x end | strings) // "") as $t | ((if ($x | type) == "object" then [$x.code, $x.status, $x.statusCode] | map(numbers | tostring) | first else null end) // ($t | capture("\\b(?<c>429|5[0-9][0-9])\\b") | .c) // null) as $c | {type: "result", is_error: (.result.status == "ERROR"), result: (if $c != null and ($c | test("^(429|5[0-9][0-9])$")) then "API Error: " + (if $t | startswith($c) then $t else "\($c) \($t)" end) else $t end)} else . end
    | select(.type | if $codex then IN("error", "turn.failed", "plain") else IN("result", "error") end)] | last) as $r
  | if $r == null then (if $codex then empty else $e end) elif $r.type == "result" then $r | select(.is_error == true) | .result
    elif $r.type == "turn.failed" then $r.error.message elif $r.type == "plain" then $r.message else $r.message // ($r.error | objects | (.message // .type | strings) as $m | ([.status] | map(numbers) | first) as $c | if .type == "provider.transport" then "API Error: Connection error: \($m)" elif $c != null then "API Error: \($c) \($m)" else $m end) end | strings'
APISTATUS='def apistatus($codex): if test("API Error\\W{1,3}403\\b") then (if test("cloudflare|attention required"; "i") then "403 Cloudflare" else empty end)
    else ((capture("(API Error" + (if $codex then "|\\bstatus" else "" end) + ")\\W{1,3}(?<c>429|5[0-9][0-9])\\b") | .c)
      // (if test("overloaded"; "i") then "overloaded" elif test("ECONNRESET|connection (reset|error)|socket hang up"; "i") then "connection reset"
        elif test("(^|\\n)You.ve hit your\\b[^\\n]{0,40}\\blimit\\b") then "429" else empty end)) end;'
APIERROR=$APISTATUS$APISAID' | apistatus($codex)' # apistatus: the API error one such text names (APIERROR's; each refusal's in perf_streamread, lib/perf.sh)
APIERR=${STATE%/*}/apierror
# A usage limit's reset (limitreset()), the time until which no try starts, is kept twice: as APIERR's second line,
# which the engine before APIRESET reads and keeps (a card on it, turnrestart() adopts such cards, marks and reads its
# reset there), and in APIRESET, which an engine older still, that wrote APIERR as one number with mv, never touches.
# Bug: one such card's ordinary 429 erased a weekly limit's reset kept in APIERR alone, and the queue went on into it.
APIRESET=${STATE%/*}/apireset
# APIMARKS (jq, with $e: APIERR's first two lines, $rf: APIRESET's first): [the queue's mark, the reset (the larger of
# APIERR's second line and APIRESET)]; a line that is no number counts as 0.
APIMARKS='($e | split("\n") | map(tonumber? // 0)) as $u | [$u[0] // 0, ([$u[1] // 0, ($rf | tonumber? // 0)] | max)]'
# The time, in seconds since the epoch, until which <mark> 0 (the queue: the larger of its mark and the reset) or 1 (a
# retry: the reset alone) waits; fails, printing nothing, when that time is not ahead.
apiuntil() { # <mark: 0 or 1>
  jq -en --argjson i "$1" --arg e "$(head -n 2 "$APIERR" 2>/dev/null)" --arg rf "$(head -n 1 "$APIRESET" 2>/dev/null)" \
    "$APIMARKS"' | if $i == 0 then max else .[1] end | select(. > now)' 2>/dev/null
}
apifresh() { apiuntil 0 > /dev/null; }
# Mark an API error: APIERR, the time until which the queue waits, then the reset of a usage limit (0, none), and
# APIRESET, that reset, when <reset> names one (an ordinary 429 leaves it as it is). Neither ever moves earlier: each
# is the max of the old one and the new, under APIERR's lock, so an ordinary 429 of another card does not end a usage
# limit's wait before its reset. Bug: such a 429 wrote its five-minute mark over a weekly limit's, and the queue went on
# into the limit.
apimark() { # <reset, seconds since the epoch, or 0>
  ( flock 7 || exit 1
    m=$(jq -n --argjson p "$API_PAUSE" --argjson r "$1" --arg e "$(head -n 2 "$APIERR" 2>/dev/null)" --arg rf "$(head -n 1 "$APIRESET" 2>/dev/null)" \
      "$APIMARKS"' | ([now + 5 * $p, $r, .[0]] | max), ([$r, .[1]] | max)') || exit 1
    printf '%s\n' "$m" > "$APIERR.$BASHPID" && mv -f "$APIERR.$BASHPID" "$APIERR" || exit 1
    [ "$1" = 0 ] || { printf '%s\n' "${m#*$'\n'}" > "$APIRESET.$BASHPID" && mv -f "$APIRESET.$BASHPID" "$APIRESET"; } ) 7>>"$APIERR.lock" \
    || rm -f "$APIERR.$BASHPID" "$APIRESET.$BASHPID"
}
# The time, in seconds since the epoch, at which the usage limit that <words> (a refused session's, APISAID) names
# resets, from "You've hit your <kind> limit · resets <Mon D, >?<h[:mm]am|pm> (<zone>)"; nothing when they name no such
# time. A time with no day that has passed today is tomorrow's. Bug: a card that hit its weekly limit waited the API
# retries' few minutes, two days before the reset, and blocked.
limitreset() { # <words>
  local re='You.ve hit your [^(]{0,80}resets (([A-Z][a-z]{2}) ([0-9]{1,2}), )?([0-9]{1,2}(:[0-9]{2})?[ap]m) \(([^)]+)\)' t m y
  [[ $1 =~ $re ]] || return 0
  m=("${BASH_REMATCH[@]}"); p_zone "${m[6]}" || return 0 # m: the matches, kept before p_zone's own match clears them
  y=$(TZ=${m[6]} date +%Y) # y: the year in the reset's zone; a day over half a year past is next year's (Jan 2, said on Dec 31)
  t=$(TZ=${m[6]} LC_ALL=C p_date "${m[2]:+${m[2]} ${m[3]} $y }${m[4]}" +%s 2>/dev/null) || return 0
  [ -z "${m[1]}" ] || [ "$t" -ge $(($(date +%s) - 183 * 86400)) ] || t=$(TZ=${m[6]} LC_ALL=C p_date "${m[2]} ${m[3]} $((y + 1)) ${m[4]}" +%s 2>/dev/null) || return 0
  [ -n "${m[1]}" ] || [ "$t" -gt "$(date +%s)" ] || t=$((t + 86400))
  echo "$t"
}
TRYFOLD=$(<"$CODE/jq/tryfold.jq") # the jq defs the two folds of a step's tries share: APIFOLD, below, and BOTHTRIES (lib/review.sh, sourced after this file)
# A step's fields with those of the tries the API refused before it ($p) folded in. As with a review's two attempts
# (BOTHTRIES): when a refused try's usage is unknown or only part of it, or it ran on another model, unread says so,
# so the step is priced as an estimate, never as exact; the usage counted is kept (one try's alone when the other's is unknown, with its split; a try's on another model in alsoUsed, with its split: TRYFOLD). An OpenCode cost (usage.cost) is the sum when both report one, else left out. A resumed try (session1()) leaves it resumed, or resumedEmpty; a fix try that resumed the last session, or lost that resume, leaves it resumedFix or resumeLost, whatever the try after it does (it may start fresh, or resume the session a fresh try left: claudelast(), fixresume()).
APIFOLD="$TRYFOLD"'
  addapi($p) | .sec += $p.sec | keepfirst($p) | addreqs($p) | addmisses($p) | (if .tokens != null or $p.tokens != null then .tokens = add2(.tokens; $p.tokens) else . end) | (if $p.resumed then .resumed = $p.resumed else . end) | (if $p.resumedFix then .resumedFix = true else . end) | (if $p.resumedEmpty then .resumedEmpty = true else . end) | (if $p.resumeLost then .resumeLost = true else . end) | .alsoUsed = ((.alsoUsed // []) + ($p.alsoUsed // []))
  | if $p.model != null and $p.model != .model then .unread //= otherwhy($p; "a try the model API refused") | if ($p.usage | type) == "object" then .alsoUsed += [also($p)] else . end
    elif (.usage | type) == "object" and ($p.usage | type) == "object" then fold($p)
      | if $p.unread then .unread //= $p.unread else . end
    elif ($p.usage | type) == "object" then took($p) | .unread //= ($p.unread // "the token usage of the try after the one the model API refused could not be read")
    else .unread //= ($p.unread // "the token usage of a try the model API refused could not be read") end | if .alsoUsed == [] then del(.alsoUsed) else . end'
# One session, a build's or a review's (<command ...>: it prints and fails as session1() does, its output in
# <output file>, what a failed one used in <worktree>.spent), run again while the API refuses it, as said above.
# apihold: a card picked before the error starts no session, Claude's or Codex's, while it is fresh either: it waits
# here, its live record saying so, with no output of an earlier step left for stopped() to read as this one's.
# With <mark> 1 (a retry's, after its own wait) it waits only for a usage limit's reset (apiuntil(), apimark()), so a
# reset that another card marked meanwhile holds this try too, and its output is kept ("" as <output file>). The live
# record keeps the model, effort, CLI and treeCpuAt of the step's own record (the refused try's, apitries()). Bug: the
# wait wrote a record with none, and the Card Inspector lost them (lmodelnow(), pylib/snapshot/track.py).
apihold() { # <worktree> <step> <output file> [<mark>: 0, the queue's, or 1]
  local at
  while at=$(apiuntil "${4:-0}"); do
    rm -f "$3"
    { cat "$1.live" 2>/dev/null || :; } | jq -cRs --arg s "$2" --arg a "waiting: the model API refused a session; starting at $(p_date "@${at%.*}" +%H:%M)" \
      '((fromjson? | objects | select(.step == $s) | with_entries(select(.key | IN("model", "effort", "seatCli", "treeCpuAt")))) // {})
        + {step: $s, at: (now | todate), last: null, turns: 0, action: $a}' > "$1.live.tmp" && mv -f "$1.live.tmp" "$1.live"
    sleep "$(jq -n --argjson u "$at" '[$u - now, 0.1] | max' 2>/dev/null || echo 1)"
  done
}
apitries() { # <worktree> <step> <output file> <command ...>
  local wt=$1 st=$2 o=$3 t rc api how try=0 w at rs used=null s codex=false oc said tc='' APIRESUME='' APIRESUMED='' APIUSED=null; shift 3
  # Codex's words are read as Codex's (APISAID) for a Codex review and for a session's try that ran on Codex
  # (<worktree>.out.codex, which session1() writes or removes at each try): read again at each try, never the seat
  # before the first try, as `control model` can move it to another CLI in a wait, and that try's words are its own.
  [ "$1" != codexreview ] || codex=true
  apihold "$wt" "$st" "$o"
  while :; do
    rm -f "$wt.spent" "$wt.treecpu"; t=$("$@"); rc=$?; [ ! -s "$wt.treecpu" ] || tc=$(<"$wt.treecpu"); rm -f "$wt.treecpu" # tc: the newest treeCpuAt a try's watch read (<worktree>.treecpu, session1()), as watch() removes its live record when the try ends; the record of the wait below keeps it, so health reads a card whose session the API refused as "busy", not "none", while that use is within its limit
    [ "$1" != session1 ] || { codex=false; [ ! -e "$wt.out.codex" ] || codex=true; }; oc=false; [ "$1" != opencodereview ] && ! jq -e '.model // "" | startswith("opencode:")' "$wt.spent" >/dev/null 2>&1 || oc=true # oc: this try ran on OpenCode (its own spent record's model, before the fold below), so its words stay out of the reason
    # What the tries the API refused before this one used is on the step's line too, or on the blocked one's spent.
    if [ "$used" != null ]; then
      if [ $rc = 0 ]; then s=$(jq -c --argjson p "$used" "$APIFOLD" <<<"$t") && t=$s
      elif s=$(jq -ce --argjson p "$used" "$APIFOLD" "$wt.spent" 2>/dev/null); then printf '%s\n' "$s" > "$wt.spent"
      else jq -c --arg s "$st" '{step: $s} + .' <<<"$used" > "$wt.spent"; fi
    fi
    # A try of a warm-only fix round that ran no session, as its session went cold in the wait (session1() marked
    # <worktree>.p2cold, which cardfix() removes before the round), ends the round: no refusal of its own to read. Bug:
    # the earlier try's refusal, still in <output file>, was read again, and the round waited to its fifth try.
    [ "$1" != session1 ] || [ $rc = 0 ] || [ ! -e "$wt.p2cold" ] || { printf '%s\n' "$t"; return $rc; }
    # A Codex review or session whose stream names no API error may have said it on stderr alone.
    api=''; said=$o
    if [ $rc != 0 ] && [ -s "$wt.spent" ]; then
      api=$(jq -rRn --argjson codex "$codex" --rawfile e "$wt.err" "$APIERROR" "$o" 2>/dev/null)
      [ -n "$api" ] || [ $codex = false ] || { said=$wt.err; api=$(jq -rRn --argjson codex true --rawfile e "$wt.err" "$APIERROR" "$said" 2>/dev/null); }
    fi
    how="the model API refused ($api)"; [ -n "$api" ] || [ "$1" != session1 ] || [ $rc = 0 ] || [ ! -e "$wt.out.noout" ] || { api=noout how=${t%%$'\n'*}; }; [ -n "$api" ] || { printf '%s\n' "$t"; return $rc; } # how: a build try with no output (<worktree>.out.noout, session1()) is retried as a refusal is, under session1()'s own reason
    # The API refused it: not a CLI that stopped before any work (nostart()), so a start nostart() wrote goes. The fifth
    # refusal of a session's try (session1(): a build, fix or test fix; not a review, which runs again by its own rule, nor a
    # try with no output) gets its seat's start in its place, as nostart() writes it, so a check session on that seat puts
    # the card back once the API answers again (startagain(), lib/issues.sh), once for each issue (startonce()). Bug: an
    # outage longer than the five tries left each card it met blocked until the owner retried it. A try that failed on the subscription login and then through the proxy (bothsaid()) keeps the login's cause on the reason of the fifth. The reason of a Codex review or of a session on a Codex builder model holds none of Codex's words, nor that of an OpenCode review or of a try on an OpenCode model any of its error event's words (a provider can echo a credential in them) (a URL in them can hold a credential, and a reason goes to a GitHub comment): a review's names the events file kept for its last try (keptnote(), reviewkeep(), lib/review.sh), and a blocked session's output and errors are kept in the card's kept folder (block(), lib/push.sh). Nor does the login's cause kept from a proxy try: only its first line, never the words below it.
    s='del(.start)'; [ $try -lt 4 ] || [ "$1" != session1 ] || [ "$api" = noout ] || s='.start = {seat: $r, cli: (.cli // ""), model: (.model // ""), account: $a}'
    jq -c --arg r "${5:-builder}" --arg a "${ACCT:-}" "$s" "$wt.spent" > "$wt.spent.new" 2>/dev/null && mv -f "$wt.spent.new" "$wt.spent" || rm -f "$wt.spent.new"
    # rs: the reset of a usage limit the refusal names (limitreset()): the queue and each card's next try wait for it (apimark(), apihold()).
    rs=0; [ "$api" != 429 ] || rs=$(limitreset "$(jq -rRn --argjson codex "$codex" --rawfile e "$wt.err" "$APISAID" "$said" 2>/dev/null)"); rs=${rs:-0}
    apimark "$rs"
    # A review that wrote its verdict and then failed (1, not 2) answered: its API error is marked as any is, so the
    # queue pauses, but it is never run again.
    [ "$st" != review ] || [ $rc = 2 ] || { printf '%s\n' "$t"; return $rc; }
    [ $try -lt 4 ] || { s=''; [[ $t != 'on the subscription login, '* ]] || { s=${t%%$'\n'*}; s=", through the proxy; ${s%%; through the proxy, *}"; [[ $t != *$'\n'* ]] || [ $codex = true ] || s+=$'\n'${t#*$'\n'}; }
      printf '%s at each of 5 tries, made %ss, then 2, 4 and 8 times that, apart%s\n%s\n' "$how" "$API_PAUSE" "$s$(keptnote "$t")" "$([ $codex = true ] || [ $oc = true ] || cliwords "$(jq -rRn --argjson codex "$codex" --rawfile e "$wt.err" "$APISAID" "$said" 2>/dev/null | tail -n 60)")"; return 1; } # the API's words as cliwords() keeps them: no credential in the card's line or the comment
    read -r w at <<<"$(jq -rn --argjson p "$API_PAUSE" --argjson t "$try" '($p * pow(2; $t)) as $w | "\($w) \(now + $w | floor)"')"
    try=$((try + 1)); used=$(jq -c 'del(.step)' "$wt.spent"); APIUSED=$used APIRESUME=1; APIRESUMED=''; jq -e '.resumed' <<<"$used" >/dev/null 2>&1 && APIRESUMED=1; [ "$1" != session1 ] || usdleft "$(jq -cs . "$wt.spent" 2>/dev/null | stepswork floor | jq -r '.usd // 0' 2>/dev/null)" \
      || { printf '%s; not tried again: its tries spent all that its dollar limit left\n' "$how"; return 1; } # the next try's cap, less what the tries before it spent (usdleft(), lib/records.sh), and no next try when they spent it all; each retry of a Claude, OpenCode, Codex or agy build resumes the refused session by the id its output names, only when that output also holds an answer of the model (resumeid(), lib/claudelast.sh; session1(); other agents and steps run again from nothing), so a try refused before its first answer, even one that named a session id, runs again fresh and leaves the resume to the next; a resumed try is the step's one resume, so no later try resumes (APIRESUMED)
    jq -cn --arg s "$st" --arg a "waiting: $how; trying again at $(p_date "@$at" +%H:%M)" --slurpfile u "$wt.spent" --arg tc "$tc" --arg fn "$1" \
      '{step: $s, at: (now | todate), last: null, turns: 0, model: $u[0].model, action: $a} + (if ($u[0].effort | type) == "string" and $u[0].effort != "" then {effort: $u[0].effort} else {} end) + (if $tc == "" then {} else {treeCpuAt: $tc} end) + (if ($u[0].cli | type) == "string" and $u[0].cli != "" then {seatCli: $u[0].cli} elif ($fn | test("^[a-z]+review$")) then {seatCli: ($fn | rtrimstr("review"))} else {} end)' > "$wt.live.tmp" && mv -f "$wt.live.tmp" "$wt.live" # seatCli: the refused try's CLI (its spent cli, session1()), else a review's (codexreview...), as watch() writes it, for a stop in the wait (stopped()). Bug: none
    # A refused review kept its events and err (reviewkeep(), the note on its reason's first line: keptnote()): its err goes once its kept copy is there, so a stop in the wait keeps no second copy (stopped()).
    [ "$st" != review ] || ! kepterr "$(keptnote "$t")" || rm -f "$wt.err"
    sleep "$w"; apihold "$wt" "$st" "" 1; [ "$o" != "$wt.out" ] || [ ! -e "$wt.out.unpriced" ] || outfirst "$wt" # the refused try's output, when its own fields (session1(), not $wt.spent, which holds the tries before it too) have no price to read, before the next try writes over it: after the wait, as a stop in it (stopped()) keeps <worktree>.out itself, and a copy made before would be kept twice (outkeep(), lib/records.sh)
  done
}
# The worktree's tree before the session is kept in <worktree>.before (treeof(), lib/donewhen.sh), so donewhen.sh asks() can tell a
# session that changed nothing from one that found a change already there.
# The session runs on the seat named (seat(): fix, the repair of review findings, or testFix, the repair of failed
# changed tests), else the builder's, at the effort of that seat, each fix round too (session1()). It does not start when its card or its issue is at a dollar limit: it prints why and fails (usdstop(), lib/records.sh). The decision file ASKFILE is removed before the session, and after it unless ASKOK is set: only the card's own build session asks the owner (askowner(), lib/decision.sh).
session() { # <worktree> <prompt> [step: build (when none is given), fix or rebase] [seat: builder (the default), fix or testFix] [delta: the prompt of a try that resumes a warm session that did not compact and holds <card prompt> (session1())] [card prompt: the part of <prompt> the delta leaves out]
  local p=$2; newtexts p; usdstop "$1" || return 1; rm -f "$1/$ASKFILE"
  local k; k=$(assumedshown "$1") || k='' # the card's kept Assumed: lines, which this reply's replace (assumedkeep()): shown to a fresh session and a warm one's delta alike
  [ -z "$k" ] || { p+=$k; [ $# -lt 5 ] || [ -z "$5" ] || set -- "${@:1:4}" "$5$k" "${@:6}"; }
  treeof "$1" > "$1.before" 2>/dev/null || rm -f "$1.before"; rm -f "$1.out.first" "$1.out.first-"* "$1.outerr.first" "$1.outerr.first-"* "$1.out.unpriced" "$1.out.codex" "$1.out.prompt"; local sa; sa=$(jq -r '.agent // ""' <<<"${ASKSEAT:-$(seat "${4:-builder}" 2>/dev/null)}" 2>/dev/null) || sa=''; [[ $sa =~ ^(codex|opencode|antigravity)$ ]] || claudedyn # claude --help read here, in the step's shell, once for each try's builder() (apitries() runs each try in a subshell of its own; lib/control.sh); not for a seat on another CLI (sa, as session1() reads it), whose try on Claude after a `control model` in a wait reads it in its own builder() (claudeargs())
  apitries "$1" "${3:-build}" "$1.out" session1 "$1" "$p" "${@:3}"; local rc=$?; rm -f "$1.out.unpriced" "$1.out.codex" "$1.out.tried" "$1.out.resumed" "$1.out.cxbase" "$1.out.clbase" "$1.out.noout"; [ -n "${ASKOK:-}" ] || rm -f "$1/$ASKFILE"; replyout "$1"; assumedkeep "$1" "${ASSUMEDALL:+all}"; hiddenseen "$1" "${SEATCARD:-0}" "${3:-build}"; return $rc # replyout: the draft reply precheck left out, out of the change; assumedkeep: the reply's Assumed: lines, for the review (lib/donewhen.sh); hiddenseen: whether its output names the issue's hidden test files (lib/hidden.sh; SEATCARD: card()'s issue). <worktree>.out.unpriced marks one try for apitries() and session1() alone: removed here, as a blocked card keeps the worktree's other files and clean() (lib/push.sh) does not run for it
}
# The texts of a card's prompts that its old code made, each with the one the new code makes in its place, in the
# order of its switches (switchcode(), lib/card.sh); newtexts() puts the new ones in a prompt, in that order.
SWAPOLD=() SWAPNEW=()
newtexts() { # <the name of a variable that holds a prompt>
  local -n fr=$1; local i
  for i in "${!SWAPOLD[@]}"; do fr=${fr//"${SWAPOLD[i]}"/"${SWAPNEW[i]}"}; done
}
# The builder program, the one seat() names for the model (its agent: the CLI the control record names, or the one the
# pack's models.allowed lists the model under): OpenCode, Codex, Antigravity (agyrun(), lib/agy.sh: its guard hook in the worktree's .agents/hooks.json) or Claude Code. Run in the background (watch() follows it), so it
# execs the program in its own subshell, which a stall's kill ends, behind the words session1 puts it on the cores left for card work with (KEEP).
# Claude: bypass mode, as any other mode asks before a write under .claude/, and a headless session cannot answer, so a tooling card ended with no change; the card hooks (the settings file) still run in this mode. It has none of the tools that schedule, message or start other agents (BUILDNOTOOLS): a headless run with a wakeup pending waits for
# it, even past its time limit. Nor has it NotebookEdit, which the settings file's edit guards (on Edit, Write and MultiEdit, reading file_path and the edit's text) do not see, so a notebook edit would pass them all. WebFetch and WebSearch stay open. Its one MCP server is Serena, when the rule Serena names the session's role (serenaargs(), lib/serena.sh: SERENA_A, SERENA_NO and SERENA_SAY); a Codex session gets the same Serena by the same rule, its search tools alone (its guard hook refuses every other MCP tool). When a card or issue dollar limit is on, the claude's own --max-budget-usd stops it at the dollars left under them (the smaller of the card's and the issue's left, of those that are on: USDLEFT, usdstop(), lib/records.sh), on a claude that takes the flag (CLAUDE_MB, claudedyn(), lib/control.sh).
# OpenCode (README.md, OpenCode builder): `opencode run` in the worktree, the prompt on stdin, its events as JSON
# lines; --auto approves what nothing denies, as bypass mode does; the config file (ocready()) loads the guard plugin,
# which runs the same settings file's hooks before each call; the project's own OpenCode config is not read, as a
# Claude session reads no project settings, nor the user's own (ocready()). It runs on no Claude account. It runs --standalone (OpenCode 2.x, ocmajor()),
# with that config, not the shared `opencode service`'s, and --archived. Codex (README.md, Codex builder): `codex exec --json` in the worktree, the prompt on stdin, its events as JSON lines,
# on the model and effort as a Codex review is; its sandbox lets it write in the worktree, /tmp and $TMPDIR (where the
# brief's background runs and a test run's own scratch folder go) and the machine's test slots folder (slot_pool; the
# host's testSlotsDir may lie outside /tmp), which a test run takes a slot in, and the card's briefs folder, and nowhere
# else (in a benchmark's task container it has no Codex sandbox, the container being the sandbox: codexsb()); its one
# PreToolUse hook, on every tool, is the guard hook (cxready()), which runs the same settings file's hooks before each
# call. Hooks are on, and run without Codex's trust prompt, which a headless session cannot answer; Codex's web search,
# a tool no hook is given, is off. Its commands get no terminal (unified_exec_tty off), so their input is closed:
# write_stdin, which types into a command already running and is given no hook, can only wait for output, and Codex
# refuses keys sent with it (a Codex without the feature fails to start). It runs on no Claude account.
RESUMEBRIEF='Your session was cut off (it made no progress for a while, the model API refused it, or it ended with no reply and no change) and is now resumed. The worktree holds what you did so far: go on with the task from where you stopped, and end as the brief asks.' # what a resumed build session is told first, before its brief again (session1())
# What the log says in place of "run once more" for a try of a warm-only fix round (session1()'s wo) that a stall or a
# lost resume (fixlost(), lib/claudelast.sh) ended: no fresh session runs. Bug: the log promised a retry that never ran.
P2COLDSAY="not run again: the fix round of the review's P2 findings runs no cold session, so they are filed"
BUILDNOTOOLS=Agent,ScheduleWakeup,CronCreate,CronDelete,CronList,Monitor,RemoteTrigger,PushNotification,SendMessage,ListAgents,Workflow,NotebookEdit
# shellcheck disable=SC2034 # what a call with no tools disallows (claudebare(), lib/control.sh): every built-in tool of Claude Code 2.1.337 but StructuredOutput (a --json-schema call's answer), the ones a build keeps, then BUILDNOTOOLS
CLAUDENOTOOLS=Task,Bash,TaskOutput,TaskStop,KillShell,Edit,MultiEdit,Write,Read,Glob,Grep,LS,NotebookRead,WebFetch,WebSearch,TodoWrite,ExitPlanMode,EnterPlanMode,AskUserQuestion,Skill,SlashCommand,ToolSearch,LSP,EnterWorktree,ExitWorktree,TaskCreate,TaskGet,TaskList,TaskUpdate,ListMcpResourcesTool,ReadMcpResourceTool,ReadMcpResourceDirTool,WaitForMcpServers,EndConversation,DesignSync,ReportFindings,PowerShell,Config,$BUILDNOTOOLS
sq() { local q="'"; printf "'%s'" "${1//$q/$q\\$q$q}"; } # <word>: it single-quoted for a shell
. "$HERE/lib/buildersandbox.sh" || exit 1
builder() { # <worktree> <prompt> <model> <effort> <account folder> <agent: claude, opencode, codex or antigravity> [Claude or OpenCode session id, Codex thread or agy conversation to resume]
  local h a=() j=(--json)
  cd "$1" && mkdir -p "$1.briefs" || exit 1; ! h=$(sgbindir) || export PATH="$h:$PATH" # PATH: the plugin's bin/ when ast-grep is installed (bin/ast-grep runs: sgbindir(), lib/agy.sh), for each CLI, so the session runs `ast-grep` by name: a card session loads no plugin, so its CLI puts no bin/ there
  export CONVEYOR_CARD=${1##*/} CONVEYOR_BRIEFS=$1.briefs CONVEYOR_TESTSTEPONLY=0 CONVEYOR_PLAN_REQUIRED=0 CONVEYOR_DEADLINE=$(($(date +%s) + BUILD_TIMEOUT)); ! teststeponly || CONVEYOR_TESTSTEPONLY=1; [ "${PLANREQ:-}" != 1 ] || CONVEYOR_PLAN_REQUIRED=1 # PLAN_REQUIRED: 1 only in a build session that buildsession() (lib/decision.sh) runs with PLANREQ 1 (planneed(), lib/modelpick.sh), its resumes too, for the hook .claude/hooks/plan-before-edit.sh; 0 in every other session, whatever the loop inherited; no tool list changes with it, so the prompt cache stays whole. DEADLINE: when the session's timeout below ends, for the command guard's wr_deadline(), which refuses a command timeout that reaches it. BRIEFS: kept long outputs (tools/outbrief.sh), gone with the card. TESTSTEPONLY: the rule Only the Test step runs tests (teststeponly(), lib/prompts.sh), 1 on, 0 off whatever the loop inherited, for the card's command guard (.claude/hooks/bash-guardrails.sh), which refuses the session's test commands while it is on.
  buildersandbox "$1" || exit 1
  case $6 in
    codex) export CLAUDE_PROJECT_DIR=$1
      # The hook's command, each word single-quoted for the shell Codex runs it with, as a TOML string (JSON's escapes are TOML's).
      h=$(jq -rn --arg c "node $(sq "$CX_GUARD") $(sq "$1.settings") $(sq "$1")" \
        '"[{matcher = \"*\", hooks = [{type = \"command\", command = \($c | @json), timeout = 600}]}]"') || exit 1
      # A pool that cannot be made is left out: a test run then says why it takes no slot.
      ! slot_pool >/dev/null 2>&1 || a=(--add-dir "$SLOT_DIR"); a+=(--add-dir "$CONVEYOR_BRIEFS")
      codexargs # its provider, when its route is the proxy
      codexsb workspace-write
      [ -z "${7:-}" ] || { a+=(resume "$7" --json); j=(); } # the thread it resumes (session1()): `codex exec <sandbox, folder, write folders> resume <thread_id> --json <the rest> -`, as exec takes those three before its resume command
      exec "${KEEP[@]}" timeout --kill-after=30 "$BUILD_TIMEOUT" codex exec "${j[@]}" "${CODEX_SB[@]}" -C "$1" "${a[@]}" "${CODEX_PX[@]}" "${SERENA_A[@]}" -m "$3" -c "model_reasoning_effort=\"$4\"" \
        -c 'web_search="disabled"' -c "model_auto_compact_token_limit=$CODEXCOMPACT" \
        --enable hooks --dangerously-bypass-hook-trust --disable unified_exec_tty -c "hooks.PreToolUse=$h" - <<<"$2${SERENA_SAY-}" > "$1.out" 2> "$1.err" 8>&- ;;
    opencode) export CLAUDE_PROJECT_DIR=$1 CONVEYOR_GUARD_SETTINGS=$1.settings OPENCODE_CONFIG=$1.opencode.json OPENCODE_DISABLE_PROJECT_CONFIG=1 XDG_CONFIG_HOME=$1.ochome OPENCODE_DISABLE_CLAUDE_CODE=1; unset OPENCODE_CONFIG_DIR OPENCODE_CONFIG_CONTENT OPENCODE_CLI_CONFIG_CONTENT OPENCODE_PERMISSION; a=(--standalone --archived); [ -z "${7:-}" ] || a+=(--session "$7") # the session it resumes (session1())
      exec "${KEEP[@]}" timeout --kill-after=30 "$BUILD_TIMEOUT" opencode run "${a[@]}" --model "$(ocmodel "$3" "$4")" --format json --auto <<<"$2" > "$1.out" 2> "$1.err" 8>&- ;;
    antigravity) agyrun "$1" "$2" "$3" "$4" "${7:-}" ;; # the conversation it resumes (session1())
    *) proxyenv && acctrun "$5" || exit 1; claudeargs "$1.settings"; [ -z "${7:-}" ] || a=(--resume "$7"); [ -z "${USDLEFT:-}" ] || [ "$CLAUDE_MB" != 1 ] || a+=(--max-budget-usd "$USDLEFT"); [ -z "${BUILDLEAN:-}" ] || a+=(--tools "$LEANTOOLS" --system-prompt "$LEANSYS") # the session it resumes (session1()); CLAUDE_ARGS: claudeargs(), lib/control.sh; the cap, above; BUILDLEAN: session1()
      exec "${KEEP[@]}" timeout --kill-after=30 "$BUILD_TIMEOUT" claude -p "${a[@]}" --model "$3" --effort "$4" --permission-mode bypassPermissions --disallowedTools "$BUILDNOTOOLS${SERENA_NO-}" \
        "${CLAUDE_ARGS[@]}" "${SERENA_A[@]}" --output-format stream-json --verbose <<<"$2${SERENA_SAY-}" > "$1.out" 2> "$1.err" 8>&- ;;
  esac
}
# A Codex session starts only with every guard in place, else it prints why and fails: a Codex on PATH whose exec runs
# hooks headless (--dangerously-bypass-hook-trust; the hooks of an older one wait for a trust prompt nobody answers,
# so they would not run), node for the guard hook, the guard hook and what it runs (CX_GUARD, ../opencode/screen.mjs
# and guard.sh) and the card's settings file.
cxready() { # <worktree>
  local g=${CX_GUARD%/*}/../opencode h
  command -v codex >/dev/null || { echo "codex is not on PATH, for the Codex builder model"; return 1; }
  # Read whole first: a grep that stops at the first match would end Codex's help early, and a pipe that fails so
  # reads as a Codex that cannot.
  h=$(timeout 60 codex exec --help 2>/dev/null)
  grep -q -- '--dangerously-bypass-hook-trust' <<<"$h" \
    || { echo "the Codex on PATH ($(timeout 60 codex --version 2>/dev/null | head -n 1)) cannot run hooks in a headless session (its exec has no --dangerously-bypass-hook-trust): a Codex session would run without the command guards, so it does not start"; return 1; }
  command -v node >/dev/null || { echo "node is not on PATH, for the Codex guard hook: a Codex session would run without the command guards, so it does not start"; return 1; }
  [ -f "$CX_GUARD" ] && [ -f "$g/screen.mjs" ] && [ -x "$g/guard.sh" ] \
    || { echo "the Codex guard hook $CX_GUARD (or opencode/screen.mjs or opencode/guard.sh beside it) is missing: a Codex session would run without the command guards, so it does not start"; return 1; }
  [ -s "$1.settings" ] || { echo "the card's settings file $1.settings is missing: a Codex session would run without the command guards, so it does not start"; return 1; }
}
session1() {
  local model effort agent rc s sec f dir='' x='' read=$SESSIONREAD roll run role=${4:-builder} fx='' rf='' lost='' tc
  rm -f "$1.out.codex" "$1.out.noout" # this try's own CLI marks it below: a try before it on Codex says nothing of this one (`control model` in a wait)
  s=${ASKSEAT:-$(seat "$role")} && jqget "$s" model model effort effort agent agent || { echo "the pack's models.allowed lists no builder model"; return 1; } # ASKSEAT: the seat a build session that asked the owner ran on, which its answer resumes on (askowner(), lib/decision.sh)
  # The CLI the seat names, never another: one that is gone starts no session; one gone for a moment is waited for (seatwait()).
  f=$(seatwait "$role" "$s" "$1" "${3:-build}") || { echo "$f"; return 1; }
  # Every session, each fix round too, runs at the effort of its seat: OpenCode's as its model's variant (builder(): none when the seat has none); OpenCode, Codex and agy run on no Claude account. A Codex model named by its family is the newest of it (codexmodel()).
  local fxok='' fxa; f=$(seatroute "$agent" "$model") || { echo "$f"; return 1; }; { read -r model; read -r dir; read -r fxa; } <<<"$f" # fxok: resume the warm session (fixresume()): a review or test fix, or a session its caller sets WARMRESUME for (a Mutation checks resume, mutsession(), lib/mutate.sh; a mechanical gate fix on the builder seat, told its delta <5> and card prompt <6>: docschecked(), lib/donewhen.sh; checkedrest(), lib/dwwhy.sh; lintgate(), lib/lint.sh; the contract, zero-tests, size-split, project checks and trailer fixes); model, dir and fxa (fixresume()'s agent): seatroute(), lib/claudelast.sh
  local fxs=''; [ -n "${WARMRESUME:-}" ] || [ "${3:-build}" != fix ] || [[ ! $role =~ ^(fix|testFix)$ ]] || { fxs=resume; [ "$(ctl 2>/dev/null | jq -r .fixSession 2>/dev/null)" != fresh ] || fxs=fresh; }; { [ -n "${WARMRESUME:-}" ] || [ "$fxs" = resume ]; } && fxok=1 # fxs: a review or test fix's rule Fix session (the control record's fixSession, `control fix-session`; a record that cannot be read is resume): fresh starts it with no resume, as one with no warm session starts; a WARMRESUME session resumes with either
  case $agent in
    opencode) [ "$effort" != null ] || effort=''; read=$OPENCODEREAD; f=$(ocready "$1") || { echo "$f"; return 1; } ;;
    antigravity) read=$AGYREAD; f=$(agyready "$1") || { echo "$f"; return 1; } ;;
    codex) read=$CODEXREAD; f=$(cxready "$1") || { echo "$f"; return 1; } ;;
  esac
  local BUILDLEAN='' LEANSYS='' LEANA=(); [ "$agent" != claude ] || ! buildlean || { leanargs "$@" || return 1; LEANSYS=$(leansystem) || { echo "$LEANSYS"; return 1; }; BUILDLEAN=1; set -- "${LEANA[@]}"; }; rm -f "$1.spent" "$1.stalled"; { [ -n "$BUILDLEAN" ] && echo lean || echo full; } > "$1.out.prompt"; serenaargs "$1" "$([ -n "$BUILDLEAN" ] || serenarole "${3:-build}" "$role")" "$agent"; local tls=''; [ "$agent" != claude ] || tls=$(cltools "$1") || tls=''; [ -z "$fxok" ] || fx=$(fixresume "$1" "$model" "$dir" "$fxa" "$tls") # tls: the tools and route this Claude session starts on (cltools()), read here, before it starts (and again before each retry, below): fixresume() compares them, and claudelast() records them, not a route the owner set while it ran. BUILDLEAN: the rule Build prompt lean (buildlean(), leanargs(), lib/buildprompt.sh): each Claude session of the card alike (so a fix that resumes the build keeps its tools and told card prompt, and a fresh one starts lean too) gets the short rules, LEANTOOLS and the system prompt LEANSYS (leansystem(); both builder()) and no Serena. serenaargs: Serena when the rule Serena names its role (lib/serena.sh): SERENA_A, SERENA_NO and SERENA_SAY, for builder(), set before fixresume() reads them: a Claude session is resumed only with the tools, MCP config and route it had (cltools(), lib/claudelast.sh), as other ones miss its whole prompt cache. fx: the warm session (Claude, OpenCode --session, Codex thread or agy --conversation) a review fix or a test fix resumes (lib/claudelast.sh)
  local wo=''; [ -z "$fxok$fxs" ] || [ ! -e "$1.p2warm" ] || { [ -n "$fx" ] || { : > "$1.p2cold"; echo "the build session went cold before the fix round of the review's P2 findings could resume it"; return 1; }; wo=1; };[ "$agent" != codex ] || : > "$1.out.codex" # .p2warm: a fix round afterreview() (lib/card.sh) gave a review's P2 findings (once a card) only as the warm session could fix them; its first try with that session gone cold (a wait for the API, a seat or a slot since) runs no session, marks <worktree>.p2cold and fails, and cardfix() files the findings as new-p2 would (bug: a cold fix ran on findings that were to be filed); with Fix session fresh (fxs) too, as no fix then resumes. It stays for each try of the round (cardfix() removes it after the session): wo, the round is warm only, so a later try that would run fresh (a lost resume, fixlost(); a stall; apitries()'s next session1()) does the same (bug: those ran a cold fix, as the first try had removed .p2warm). .out.codex: a try on Codex, so apitries() reads its words as Codex's (session() removes it)
  # sy: the Serena line builder() adds to a try's prompt (SERENA_SAY); none on the Claude try told only the delta dw of the warm session it resumes, whose same Serena (fixresume()'s tools check) was told that line already.
  # The session runs on the cores left for card work (lib/slots.sh slot_keepwords).
  local KEEP bp p sy rid ri rd='' rt k wl ws pw rk='' mt rb rbt dw=${5:-} cw=${6:-} cz='' cs='' rz='' er='' ee='' es='' nout='' us='' ue='' tr=''; slot_keepwords; pw=$(waittext "$agent" "$2"); [ -n "$fx" ] && [ -n "$dw" ] && { newtexts dw; newtexts cw; dw=$(waittext "$agent" "$dw"); cw=$(waittext "$agent" "$cw"); fixwarm "$1" "$cw"; } || dw='' # pw: the prompt with the wait text of the seat's CLI (waittext(), lib/waittext.sh); dw: the prompt of the try that resumes the warm session fx: the delta (<5>, cardfix(), lib/card.sh: the fix's part of its prompt, without the card prompt <6> that session holds) when its record says it did not compact and was told card prompt <6> as it is now (fixwarm(), lib/claudelast.sh), else the whole prompt; a try after a lost resume (fixlost()) or a stall runs fresh, on the whole prompt
  # A session that stalls (watch()) is ended and runs once more after REVIEW_PAUSE, as a review with no verdict does
  # (reviewed()), on what it left in the worktree; the stalled try is firstTry on the step's line (BOTHTRIES), its output kept (outfirst(), lib/records.sh) when it has no price to read, for outkeep() (apitries() does the same for each try the API refused), and stalls counts the stalls. A second stall fails the step. Each try starts with no guard failure (<worktree>.guardfail): one of the stalled try does not count against the next.
  # A Claude, OpenCode, Codex or agy build session cut off by a stall, or by the model API (APIRESUME: apitries()'s retries), is resumed once by the session id its output names (claude --resume, opencode run --session, `codex exec resume <thread_id>`, agy --conversation, told RESUMEBRIEF, then the brief, as a session that lost its history still needs the task), not run again from nothing: its line has resumed 1. Only an output that holds an answer of the model (resumeid(), lib/claudelast.sh: an assistant event whose model is not <synthetic>, the name Claude Code gives the note of an API error no model answered; an OpenCode text, tool call or step_finish, OCANSWERED; a Codex item other than an error; an agy tool or agent_response step) is resumed: a session cut off before its first answer holds no task, so it runs again from nothing, with the brief. A resumed OpenCode build that gives no answer and names no API error, or a resumed Codex build that completed no turn, or a resumed agy build that gives no result, or only an error of no turns, and names no API error, runs once more fresh (fixlost()), its line resumeLost true. A Claude, OpenCode, Codex or agy review fix (step fix, seat fix) or test fix (step fix, seat testFix) resumes the card's last session on its CLI while its cache is warm (fixresume(), lib/claudelast.sh), on the same fix prompt, unless the rule Fix session is fresh (fxs): its line has resumedFix true, and fixSession resume, fresh, or lost (no session to resume, or a lost resume); a resumed try with no result (Codex: no turn) runs once more fresh (fixlost()), its line resumeLost true and no resumedFix; a resumed try that stalls runs again fresh, its line still resumedFix true. When the step ends, <worktree>.claudelast holds its session (claudelast()). With ASKRESUME set, each try resumes that Claude session id: the build session that asked the owner, given the answer (askowner(), lib/decision.sh).
  # A build try that ends with exit 0, no reply (lastreply(), lib/followups.sh) and no change in the worktree (git status --porcelain), not after a stall, with more than 0 output tokens on its line (one with 0 fails as nout, below), is resumed the same way, once in the step (er: the id; es: that try's fields, folded into the line as APIFOLD folds a refused try's; its output kept, outfirst()): its line has resumedEmpty true. A second such end goes on as any session that ended well, to nochange() (lib/followups.sh), which blocks the card saying so, but a main-red fix card whose cases pass on main again closes as not needed (rednochange(), lib/redfix.sh). The step's one such resume holds across apitries()'s retries: a try after a refused one that already had it (APIUSED's resumedEmpty) is not resumed so again (ee). The resumed try's cap (USDLEFT, usdleft(), lib/records.sh) is the dollars left under the card and issue limits that are on (the smaller, USDBASE) less what the earlier tries spent (APIUSED, a stalled try's x.spent and es), as apitries() makes it for a retry. When that leaves under a cent (usdleft()), the end is not resumed (ue): the step fails with the dollar limit in its reason.
  ! jq -e '.resumedEmpty == true' <<<"${APIUSED:-null}" >/dev/null 2>&1 || ee=1
  local mounttrailer
  # What a try left running in the card's folders as it ends (a test it started under timeout, in a process group of its own) is ended then (leftin(), lib/run.sh), before the next try reads the worktree or block() takes it away.
  while :; do
    mounttrailer=''
    if ! p_darwin && [ ! -e "$1.trailers" ]; then mounttrailer=$1.trailers; fi
    [ "$agent" != claude ] || [ -z "$tr" ] || tls=$(cltools "$1") || tls=''; tr=1 # tls: a retry's own tools and route, read as it starts (the owner may have changed the route in the pause before it), so claudelast() records the route of the step's last try
    sec=$SECONDS; p=$pw sy=${SERENA_SAY-} rid=${ASKRESUME:-} rt='' rz=''; [ -z "$fx" ] || { rid=$fx rt=1 rf=1 fx='' rz=warm; [ -z "$dw" ] || { p=$dw; [ "$agent" != claude ] || sy=''; }; }; [ -z "$er" ] || { rid=$er p=$RESUMEBRIEF$'\n\n## The task (as first given)\n'"$pw" er=''; [ "$agent" = claude ] || rt=1; }; rm -f "$1.guardfail" "$1.refusals"; [ -z "$rd" ] && [ -z "${APIRESUMED:-}" ] && [ "${3:-build}" = build ] && [ -n "${APIRESUME:-}$x" ] && ri=$(resumeid "$1.out" "$agent") && rid=$ri p=$RESUMEBRIEF$'\n\n## The task (as first given)\n'"$pw" rd=1 && { [ "$agent" = claude ] || rt=1; }; [ -z "$wo" ] || [ -n "$rid" ] || { jq -c --arg st "${3:-build}" '{step: $st} + del(.ok, .cause)' <<<"$f" > "$1.spent"; : > "$1.p2cold"; echo "the build session went cold before the fix round of the review's P2 findings could resume it"; return 1; } # wo: a try of a warm-only round with no session to resume (.p2warm, above): the tries before it are its spent, as a failed session's (below); resumeid():the session of a Claude, OpenCode, Codex or agy build cut off after an answer (lib/claudelast.sh); rt: a resumed OpenCode, Codex or agy build that finds no session runs once more fresh (fixlost())
    # <worktree>.out.tried: the prompt-cache misses, requests and readBands of the step's tries before this one (apitries()'s refused tries, APIUSED, a stalled try of this call, x, and an empty end's, es), for stopped(), as the output names this try's answers alone (bug: a stopped retry kept the earlier tries' misses alone). <worktree>.out.resumed: this Claude try resumed a session (rid), whose transcript holds its earlier answers, for stopped(): warm (rz: a review or test fix resumed the card's last session, whose answers the line of its own step holds, so stopped() reads no transcript) or retry (this step's earlier try, or the session that asked the owner: a transcript read holds those tries' requests, so .out.tried's are not added again). Written after the output is emptied, so a stop never reads a try's misses both there and in the output. <worktree>.out.clbase: the totals the Claude session this try resumes had before it (clbase(), lib/claudelast.sh, read from the output before it is emptied), which its line's stats.byModel leaves out (sessionread.jq); none for a fresh try or another CLI.
    if [ "$agent" = claude ]; then clbase "$1" "$rid"; else clbase "$1"; fi; : > "$1.out"; mt=$(jq -cn --argjson a "${APIUSED:-null}" --argjson x "${x:-null}" --argjson e "${es:-null}" "$TRYFOLD"' {} | reduce ($a, $x.spent, $e | objects) as $p (.; addmisses($p) | addreqs($p)) | select(.misses or .stats.requests)' 2>/dev/null); if [ -n "$mt" ]; then printf '%s\n' "$mt" > "$1.out.tried"; else rm -f "$1.out.tried"; fi; if [ "$agent" = claude ] && [ -n "$rid" ]; then echo "${rz:-retry}" > "$1.out.resumed"; else rm -f "$1.out.resumed"; fi
    [ -z "${PLANREQ:-}" ] || [ -n "$rid" ] || rm -f -- "$1.briefs/plan" || { echo "the plan an earlier build session left, $1.briefs/plan, could not be removed"; return 1; }; rb='' rbt=''; [ "$agent" != codex ] || [ -z "$rid" ] || { rb=$(cxroll "$rid"); [ -z "$rb" ] || rbt=$(cxtotal "$rb"); } # PLANREQ: a build session of buildsession() (lib/decision.sh), whose fresh try (no rid) starts with no plan an earlier try or session left, and whose resumed one keeps it
    if [ -n "$rbt" ]; then jq -cn --arg f "$rb" --argjson t "$rbt" '{file: $f, total: $t}' > "$1.out.cxbase"; else rm -f "$1.out.cxbase"; fi; SERENA_SAY=$sy builder "$1" "$p" "$model" "$effort" "$dir" "$agent" "$rid" & bp=$! # rb, rbt: the session file of the Codex thread this try resumes, and the running total it held before the try, in <worktree>.out.cxbase for cxtry() (lib/claudelast.sh)
    watch $bp "$1.out" "$1.live" "${3:-build}" "$model" "$agent" "$effort" "$agent"; rc=$?; sec=$((SECONDS - sec)); wl=$WAITLOST ws=$WAITSAID; tc=$(jq -r 'objects | .treeCpuAt | strings' <<<"${WATCHED:-null}" 2>/dev/null) && [ -n "$tc" ] && printf '%s\n' "$tc" > "$1.treecpu" # watch()'s own wait: lost the exit status, and what it said; tc: the try's last treeCpuAt, for apitries()'s record of a wait after a refusal, as this shell's WATCHED does not reach it
    ! declare -F leftin >/dev/null || { k=$(for p in $(leftin "${1##*/}"); do freeze "$p"; done); [ -z "$k" ] || kill -KILL $k 2>/dev/null; }; [ "$agent" != opencode ] || ocidkeep "$1"; [ "$agent" != antigravity ] || agyidkeep "$1" "$1.out" # the card's OpenCode sessions and agy conversations, which tidy() deletes (ocpurge(), agypurge(), lib/claudelast.sh)
    # builder execs Bubblewrap, so only its parent can remove the unused bind mount file.
    if [ -f "$mounttrailer" ] && [ ! -L "$mounttrailer" ] && [ ! -s "$mounttrailer" ]; then
      rm -- "$mounttrailer" || return 1
    fi
    # A Codex session cut off before its turn completed: its running total, from the session file Codex keeps (a resumed try's less rbt: cxtry(),
    # lib/claudelast.sh). The last try's file stays (rk) for a resume (claudelast() keeps or removes it); an earlier try's of another thread goes.
    run=''; [ "$agent" != codex ] || { roll=$(rollout "$1.out"); [ -z "$roll" ] || { run=$(cxtry "$1.out" "$roll" "$(cxtotal "$roll")"); [ -z "$rk" ] || [ "$rk" = "$roll" ] || rm -f "$rk"; rk=$roll; }; }
    # The step's fields, however it ended (SESSIONREAD, OPENCODEREAD, CODEXREAD): one JSON object, always, so the line is always written. roll: a Codex try's session file, for CODEXREAD's diag.
    f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --rawfile roll "${roll:-/dev/null}" --argjson clb "$(clbaseof "$1.out")" "$read" "$1.out" 2>/dev/null | tail -n 1)
    jq -e 'objects | has("ok")' <<<"$f" >/dev/null 2>&1 \
      || f=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the session output could not be read", ok: false}
          | if $e == "" then del(.effort) else . end')
    f=$(cachemisses "$f" "$1.out" "$1" "$dir" "$agent"); [ "$agent" != claude ] || [ -n "$rid" ] || f=$(transcribed "$f" "$1.out" "$1" "$dir"); rm -f "$1.out.unpriced"; ! jq -e "$UNPRICED" <<<"$f" >/dev/null 2>&1 || : > "$1.out.unpriced"; [ "$agent" != claude ] || ! jq -Rne "$CPBOUND" "$1.out" >/dev/null 2>&1 || cz+=" $(jq -rRn "$SESSID" "$1.out" 2>/dev/null)" # cz: the sessions of this call's tries that compacted (CPBOUND), read before the next try replaces the output, for claudelast(). cachemisses: this try's prompt-cache misses by cause (lib/claudelast.sh), read before the next try replaces its output, BOTHTRIES or APIFOLD adding an earlier try's. transcribed not for a resumed try (rid): its transcript holds the earlier try, which BOTHTRIES or APIFOLD adds; a fresh try after it has its own. <worktree>.out.unpriced: this try's own price, before BOTHTRIES or APIFOLD adds an earlier try's, is not to read, so its output is kept for that (outfirst(), lib/records.sh), and not one an earlier try lacked usage for
    ! fixlost "$1" "$rt" "$rc" "$agent" || { rf=''; continue; }; if [ "${3:-build}" = build ] && [ "$rc" = 0 ] && [ ! -e "$1.stalled" ] && jq -e '.usage.output == 0' <<<"$f" >/dev/null 2>&1 && declare -F lastreply >/dev/null && [ -z "$(lastreply "$1.out")" ] && treesame "$1"; then nout=1; break; fi # nout: a build try that ended with exit 0, 0 output tokens on its line, no reply and no change (its tree the one before the step, treesame(), lib/donewhen.sh: a kept patch staged before it is no change) ran no model turn (the model call's answer was empty), so it is no session's choice and not the empty-end resume below: it fails as a model API failure (<worktree>.out.noout marks it for apitries(), which retries it with its count and pause)
    if [ -z "$ee" ] && [ "${3:-build}" = build ] && [ "$rc" = 0 ] && [ ! -e "$1.stalled" ] && declare -F lastreply >/dev/null && [ -z "$(lastreply "$1.out")" ] \
      && [ -z "$(git -C "$1" status --porcelain 2>&1)" ] && er=$(resumeid "$1.out" "$agent"); then # the empty end resumed once (above)
      ee=1 es=$(jq -c 'del(.ok, .cause)' <<<"$f"); if usdleft "$(jq -cn --arg s "${3:-build}" --argjson a "${APIUSED:-null}" --argjson x "${x:-null}" --argjson e "$es" '[$a, ($x | objects | .spent), $e | objects | {step: $s} + .]' 2>/dev/null | stepswork floor | jq -r '.usd // 0' 2>/dev/null)"; then
        outfirst "$1"; echo "conveyor: card ${1##*/}: its build ended with exit 0, no reply and no change: resumed once" >&2; continue
      fi
      es='' er='' ue=1 # ue: none left, so no resume, and the step fails with the dollar limit in its reason (below; bug: it took the success path, and the card's reason named no limit)
    fi
    [ -z "$x" ] && [ -e "$1.stalled" ] || break # rt: this try resumed; rf: the step did (its line has resumedFix true, after a stall too), unless the resume was lost
    x=$(jq -c --arg r "stalled at ${3:-build}: no progress since $(<"$1.stalled")" '{reason: $r, spent: del(.ok, .cause)}' <<<"$f"); usdleft "$(jq -cn --arg s "${3:-build}" --argjson a "${APIUSED:-null}" --argjson x "$x" --argjson e "${es:-null}" '[$a, $x.spent, $e | objects | {step: $s} + .]' 2>/dev/null | stepswork floor | jq -r '.usd // 0' 2>/dev/null)" \
      || { x='' us=1; break; } # the stall retry's cap, less what the tries before it spent, as the empty end's resume above (bug: it got the whole cap again); us: none left, so no retry (below)
    echo "conveyor: card ${1##*/}: its ${3:-build} made no progress for ${STUCK}s: ended, $([ -n "$wo" ] && echo "$P2COLDSAY" || echo "and run once more after ${REVIEW_PAUSE}s")" >&2
    sleep "$REVIEW_PAUSE"; [ ! -e "$1.out.unpriced" ] || outfirst "$1" # after the pause, as apitries() does: a stop in it keeps <worktree>.out once
  done
  [ -z "$es" ] || f=$(jq -c --argjson p "$es" "$APIFOLD"' | .resumedEmpty = true' <<<"$f"); [ -z "$x" ] || f=$(jq -c --argjson f "$x" --argjson n "$([ -e "$1.stalled" ] && echo 2 || echo 1)" "$BOTHTRIES"' | .stalls = $n' <<<"$f"); [ -z "$rd" ] || f=$(jq -c '.resumed = 1' <<<"$f"); [ -z "$rf" ] || f=$(jq -c '.resumedFix = true' <<<"$f"); [ -z "$lost" ] || f=$(jq -c '.resumeLost = true' <<<"$f"); [ -z "$fxs" ] || f=$(jq -c --arg s "$([ "$fxs" = fresh ] && echo fresh || { [ -n "$rf" ] && echo resume; } || echo lost)" '.fixSession = $s' <<<"$f"); [ "${3:-build}" != build ] || f=$(jq -c --arg b "$([ -n "$BUILDLEAN" ] && echo lean || echo full)" '.buildPrompt = $b' <<<"$f"); claudelast "$1" "$agent" "$model" "$dir" "${3:-build}" "$p" "$cz" "$tls"; [ -z "$rk" ] || { [ -e "$1.claudelast" ] && [ "$(cxroll "$(cxthread "$1.out")")" = "$rk" ]; } || rm -f "$rk" # claudelast: the session a fix after this one resumes (lib/claudelast.sh); rk: the last Codex session file this step kept, removed unless the record names it
  [ "$agent" != claude ] || proxypack; f=$(jq -c --arg a "$agent" '. + {cli: $a}' <<<"$f" 2>/dev/null || printf '%s\n' "$f") # cli: the CLI the seat ran it on (the Card Inspector's model pill), on its line and its spent one
  [[ $agent =~ ^(opencode|antigravity)$ ]] || f=$(routed "$f" "$agent"); [ ! -s "$1.refusals" ] || f=$(jq -c --rawfile r "$1.refusals" '([$r | splits("\n") | select(test("^[A-Za-z0-9_.-]+$"))] | group_by(.) | map({key: .[0], value: length}) | from_entries) as $b | if $b == {} then . else .stats = ((.stats | objects) // {}) + {refusedBy: $b} end' <<<"$f" 2>/dev/null || printf '%s\n' "$f"); rm -f "$1.refusals" # the last try's guard refusals by guard (guardrefused(), lib/guardfail.sh): stats.refusedBy, {<guard name>: <count>}, beside stats.refused; a line that is not one name alone is not counted
  s=$(awk -F'\t' '++n[$1] == 2 { print "guard " $1 " is failing: " $2; exit }' "$1.guardfail" 2>/dev/null); rm -f "$1.guardfail" # guard-dispatch.sh, guardrun.sh: blocks the card
  [ -z "$s" ] || { [ "$agent" != claude ] || routedone 1; jq -c --arg st "${3:-build}" '{step: $st} + del(.ok, .cause)' <<<"$f" > "$1.spent"; printf '%s\n' "$s"; return 1; }
  # A session whose last result says it succeeded goes on, its usage or stats read or not (unread says why not), its exit 0 or lost by the shell alone (wl: watch()'s WAITLOST).
  if [ -z "$nout" ] && [ -z "$ue" ] && { [ $rc = 0 ] || [ -n "$wl" ]; } && [ "$(jq -r .ok <<<"$f")" = true ]; then [ "$agent" != claude ] || routedone 1; jq -c 'del(.ok, .cause)' <<<"$f"; return 0; fi
  # A session that failed still spent its tokens and seconds: block() records them. cs: why its output is no clean end (SESSIONREAD's cause) when that names the result's subtype, for a reason of a nonzero exit too (bug: it named the exit alone).
  jq -c --arg st "${3:-build}" '{step: $st} + del(.ok, .cause)' <<<"$f" > "$1.spent"; cs=$(jq -r '.cause | strings | select(test("subtype [a-z_]+")) | "; session did not end clean: \(.)"' <<<"$f" 2>/dev/null)
  [ -z "$x" ] || [ ! -e "$1.stalled" ] || { echo "stalled twice at ${3:-build}: no progress since $(<"$1.stalled")"; return 1; }
  [ -z "$us" ] || { echo "stalled at ${3:-build}: no progress since $(<"$1.stalled"); not run again: its tries spent all that its dollar limit left"; return 1; }
  [ -z "$ue" ] || { [ "$agent" != claude ] || routedone 1; echo "its build ended with exit 0, no reply and no change: not resumed, as its tries spent all that its dollar limit left"; return 1; }
  # An exit the shell lost (wl) is the shell's 127, not the CLI's: no cause of a CLI that never began is read from it.
  # Bug: a session that did work and reported no usage or turns was blocked as "not installed", with no shell message.
  if [ -z "$nout" ] && [ -z "$wl" ] && nostart "$rc" "$f" "$1.out" "$1.err" "$agent" "$model" "$role" "$([ "$agent" != claude ] || printf '%s' "$ACCT")" "$1"; then
    jq -c --argjson s "$NOSTART_START" '. + {start: $s}' "$1.spent" > "$1.spent.new" && mv -f "$1.spent.new" "$1.spent"; [ -z "$cs" ] || NOSTART_WHY=${NOSTART_WHY%%$'\n'*}$cs$'\n'${NOSTART_WHY#*$'\n'} # cs on its first line, the reason
    [ "$agent" != claude ] || routedone 0
    # Its subscription login failed and the proxy is its role's fallback: the same step at once through the proxy.
    if [[ ! $agent =~ ^(opencode|antigravity)$ ]] && proxyfallback "$agent"; then
      s=$NOSTART_WHY; f=$(PROXY_NOW=1 session1 "$@") && { printf '%s\n' "$f"; return 0; }
      bothsaid "$s" "$f"; return 1
    fi
    signinstop "${3:-build}"; printf '%s\n' "$NOSTART_WHY"; return 1
  fi
  [ "$agent" != claude ] || routedone 1
  [ $rc = 0 ] || { if [ "$agent" = antigravity ]; then agyfailed "$rc" "$1"; else printf 'session failed (%s)%s\n' "$(exitsaid "$rc" "$BUILD_TIMEOUT")" "$cs"; fi; [ -z "$ws" ] || printf 'the shell said: %s\n' "$ws"; cliwords "$(tail -n 60 "$1.err")"; return 1; } # ws: watch()'s own wait, whose words reach no .err, on every CLI
  [ -z "$nout" ] || { : > "$1.out.noout"; printf 'the model call returned no output (%s, %s, 0 output tokens, no reply)\n' "$agent" "$(exitsaid "$rc" "$BUILD_TIMEOUT")"; return 1; }; jq -er '.cause | strings | "session did not end clean: \(.)"' <<<"$f" 2>/dev/null || echo "session ended with an error result, or with no result"; return 1 # nout: above; cause: why SESSIONREAD's ok is false, with the event; a reader that gives none (Codex, OpenCode) keeps the general text
}
# The exit of a session or review as its reason says it: the timeout is named only when the exit is the timeout's (124).
exitsaid() { if [ "$1" = 124 ]; then echo "exit 124, the ${2}s timeout"; else echo "exit $1"; fi; } # <exit> <timeout in seconds>
# The routes of a Claude or Codex session (claudeProxy, codexProxy, proxyroute()): a step's fields with the route it
# took (subscription or proxy) when a proxy is set for its CLI; as they are when none is.
routed() { jq -c --arg r "$(proxyroute "${2:-claude}")" 'if $r == "" then . else . + {route: $r} end' <<<"$1"; } # <the step's fields> [claude|codex]
# The state of each route as the last Claude session or review on it found it, for the Board's Health (health()):
# {subscription: {state, at}, proxy: {state, at}}, state works, expired, not set (its login failed: nostart()'s
# NOSTART_LOGIN) or fails (the proxy's), in ROUTES (control.sh). Written whole beside its place and moved in.
routeset() { # <subscription|proxy> <state>
  local t=$ROUTES.$BASHPID
  { cat "$ROUTES" 2>/dev/null || echo null; } | jq -c --arg r "$1" --arg s "$2" 'if type == "object" then . else {} end | .[$r] = {state: $s, at: (now | todate)}' > "$t" 2>/dev/null \
    && mv -f "$t" "$ROUTES" || rm -f "$t"
}
# After a Claude session or review: <0> when nostart() named why it never began its work, else <1>. The route it took
# works, or it failed: through the proxy, for any cause (a proxy that is stopped refuses the connection, which is no
# login cause); on the subscription, only when its login failed (NOSTART_LOGIN), as another cause says nothing of it.
routedone() { # <0|1>
  local r; r=$(proxyroute); r=${r:-subscription}
  if [ "$1" != 0 ]; then routeset "$r" works
  elif [ "$r" = proxy ]; then routeset proxy fails
  elif [ -n "$NOSTART_LOGIN" ]; then routeset subscription "$NOSTART_LOGIN"; fi
}
# Whether a Claude or Codex session or review whose start failed (nostart()) runs again at once through the proxy: its
# login failed on the subscription, and the proxy set for its CLI is its role's fallback (proxyrole()).
proxyfallback() { # [claude|codex]
  [ -n "$NOSTART_LOGIN" ] && [ -z "${PROXY_NOW:-}" ] && [ "$(proxyrole "${1:-claude}")" = fallback ]
}
# The reason of a step that failed on its subscription login and again through the fallback proxy: both causes on its
# first line, then each one's words below it.
bothsaid() { # <the subscription try's reason> <the proxy try's reason>
  printf 'on the subscription login, %s; through the proxy, %s\n' "${1%%$'\n'*}" "${2%%$'\n'*}"
  [[ $1 != *$'\n'* ]] || printf '%s\n' "${1#*$'\n'}"
  [[ $2 != *$'\n'* ]] || printf '%s\n' "${2#*$'\n'}"
}
# A failed session's or review's own error words, whatever its CLI: its error results (Claude: the error's code, such
# as authentication_failed, and its text; agy: the error of a result whose status is ERROR, its text or its message), its error and turn.failed events (Codex, OpenCode) and the lines that are no
# JSON, the last 5 of them.
NOSTARTSAID='[inputs | select(test("\\S")) | (fromjson? // {type: "plain", message: .}) | objects
  | if .event == "result" then .result | objects | select(.status == "ERROR") | .error | if type == "object" then .message? else . end elif .type == "result" then select(.is_error == true) | (.error?, .result) elif .type == "turn.failed" then .error.message?
    elif .type == "error" then (.message? // .error.message?) elif .type == "plain" then .message else empty end
  | strings] | .[-5:][]'
# The words of a CLI whose login failed (nostart(), loginfallback()).
LOGINSAID='not logged in|log ?in|invalid api key|authenticat|unauthori[sz]ed|oauth|credentials'
# Whether a one-answer call on Claude or Codex that failed (the judge, askmodel(), a test action, a check session)
# runs again at once through the proxy: it failed (its exit not 0 and not the timeout's 124) and its words
# (NOSTARTSAID, then the last lines of its stderr) say its login failed, and the proxy set for its CLI is its role's
# fallback (proxyfallback()). Sets NOSTART_LOGIN as nostart() does.
loginfallback() { # <exit> <claude|codex|opencode> <its output file> [<its stderr file>]
  local raw
  NOSTART_LOGIN=''
  [ "$1" != 0 ] && [ "$1" != 124 ] && [[ ! $2 =~ ^(opencode|antigravity)$ ]] || return 1
  raw=$( { jq -rRn "$NOSTARTSAID" "$3" 2>/dev/null; [ -z "${4:-}" ] || tail -n 20 "$4" 2>/dev/null; } | tr -d '\000')
  grep -Eqi "$LOGINSAID" <<<"$raw" && ! grep -Eqi "(^|[^a-z])$2: (command )?not found" <<<"$raw" || return 1
  NOSTART_LOGIN='not set'; ! grep -Eqi 'expired|refresh|revoked|refused' <<<"$raw" || NOSTART_LOGIN=expired
  proxyfallback "$2"
}
# The words of a CLI that failed, fit to keep in a record or to show: the last 12 lines of <text> that are not blank,
# each cut at 300 characters, with the user's home written ~, what looks like a credential (a value after key, token,
# secret, password or authorization and a colon or =, quoted or not, one after Bearer, a run of 24 or more letters,
# digits, - and _) left out in every repository, and in a public one (privmode(); not loaded, as in bench/swe.sh: not known, so public) every line the
# privacy check's patterns hit left out (nostart(), bench/swe.sh, and the stderr under the reason of a failed session (session1()) or of a failed Claude or agy review).
cliwords() { # <text>
  local words hits
  # Cut after what is left out, so no part of a credential cut short is kept.
  words=$(jq -rRs --arg h "${HOME:-}" '[splits("\n") | select(test("\\S"))] | .[-12:][]
      | if $h != "" then split($h) | join("~") else . end
      | gsub("(?<k>(key|token|secret|password|authorization)[\"'"'"']?\\s*[:=]\\s*(bearer\\s+)?)(\"([^\"\\\\]|\\\\.)*\"?|'"'"'[^'"'"']*'"'"'?|[^\\s\"'"'"',;\\[]+)"; "\(.k)[left out]"; "i")
      | gsub("(?<k>bearer\\s+)[^\\s\"'"'"',;\\[]+"; "\(.k)[left out]"; "i")
      | gsub("[A-Za-z0-9_-]{24,}"; "[left out]") | .[0:300]' <<<"$1" 2>/dev/null) || words=''
  [ -n "$words" ] || return 0; if declare -F privmode > /dev/null && [ "$(privmode)" != public ]; then printf '%s\n' "$words"; return 0; fi
  hits=$(printf '%s\n' "$words" | "$HERE/privacy/check.sh" -)
  if [ $? -gt 1 ]; then echo '[left out: the privacy check could not be made]'
  else printf '%s\n' "$words" | H=$hits awk 'BEGIN { n = split(ENVIRON["H"], l, "\n"); for (i = 1; i <= n; i++) if (split(l[i], p, ": ") >= 2) { sub(/^-:/, "", p[1]); bad[p[1] + 0] = p[2] } }
    { if (NR in bad) print "[a line left out: " bad[NR] "]"; else print }'; fi
}
# A session or review that failed (its exit not 0 and not the timeout's 124) with no turn past its first and no token
# never began its work: its CLI stopped before it (not logged in, a model this account does not have, a settings
# error, a kill). Sets NOSTART_WHY to its reason: the cause, named from its exit (137 or 143: a signal ended it, on any
# route) or else from the CLI's own words (a session through a proxy or the
# API: that route at its base URL, never a sign-in to it), its exit and what to do; under it those words (NOSTARTSAID,
# then the last lines of its stderr) as cliwords() keeps them. Sets NOSTART_START to the seat (builder or reviewer),
# CLI, model and account it ran on: a check session on that seat as it is set then runs before the card is put back
# (startagain(), startnow()). Fails, setting neither, for any other session. NOSTART_LOGIN: the login's state when
# the cause is the login (expired: its words say expired, refresh, revoked or refused; else not set), else empty.
# NOSTART_SIGNIN, when the cause is the login: the sign-in failure (expired, was refused or is missing) and what to
# run, for the pause (signinstop()); NOSTART_START then has signin: true, so a resume puts the card back
# (signinback(); a check session, startagain(), puts back a card of issue 0 blocked for any other cause; a Tests page
# card stays blocked, as startonce() refuses it). Else empty.
nostart() { # <exit> <the step's fields> <output file> <stderr file> <cli> <model> <builder|reviewer|fix|testFix> <account, "" for the default login> <worktree>
  local raw words cause todo n p px c=${9##*/}
  NOSTART_LOGIN='' NOSTART_SIGNIN=''
  [ "$1" != 0 ] && [ "$1" != 124 ] && [ ! -e "$9.stalled" ] || return 1
  jq -e '([.tokens // {} | .[] | numbers] | add // 0) == 0 and (.stats.turns // 0) <= 1' <<<"$2" >/dev/null 2>&1 || return 1
  raw=$( { jq -rRn "$NOSTARTSAID" "$3" 2>/dev/null; tail -n 20 "$4" 2>/dev/null; } | tr -d '\000')
  words=$(cliwords "$raw")
  # The route it took, when that is a proxy or the API: "the proxy at <base URL>" or "the API at <base URL>".
  px=''
  if [[ ! $5 =~ ^(opencode|antigravity)$ ]] && [ "$(proxyroute "$5")" = proxy ]; then
    if [ "$5" = codex ]; then p=$(codexproxyset); else p=$(claudeproxy); fi
    px=$(jq -r '"the \(if .kind == "api" then "API" else "proxy" end) at \(.baseUrl // "https://api.anthropic.com")"' <<<"$p")
  fi
  # Exit 137 or 143: a signal (9 or 15) ended the CLI, on any route; its proxy or the API did not.
  if [ "$1" = 137 ] || [ "$1" = 143 ]; then
    if [ "$1" = 137 ]; then cause="the $5 CLI was killed (signal 9)"; else cause="the $5 CLI ended (signal 15)"; fi
    cause+=", not by the proxy or the API"; todo="check for an out-of-memory kill or a stop"
  elif [ "$1" = 127 ] || grep -Eqi "(^|[^a-z])$5: (command )?not found" <<<"$raw"; then
    cause="the $5 CLI is not installed"; todo="install it, or set the $7 to a CLI this host has (conveyor.sh control, or Rules on the Board)"
  elif [ "$5" = opencode ] && grep -qF 'Variant unavailable' <<<"$raw"; then cause="OpenCode has no effort of the $7's for the model $6 (Variant unavailable)"; todo="set the $7 to another effort, or Default effort (conveyor.sh control, or Rules on the Board)" # OpenCode's provider.no-route error: the model has no variant of the seat's effort (its words below name it); not tried at another effort
  elif grep -Eqi "$LOGINSAID" <<<"$raw"; then
    NOSTART_LOGIN='not set'; ! grep -Eqi 'expired|refresh|revoked|refused' <<<"$raw" || NOSTART_LOGIN=expired
    if grep -Eqi 'expired|refresh' <<<"$raw"; then cause=expired
    elif grep -Eqi 'revoked|refused|invalid|unauthori[sz]ed|denied' <<<"$raw"; then cause='was refused'; else cause='is missing'; fi
    if [ -n "$px" ]; then
      # Through a proxy or the API: their refusal, never a sign-in to the route, which has none.
      cause="$px refused the call"; todo="check ${px% at *} and the key it is sent (conveyor.sh doctor makes one call through it)"
      if [ "$5" = claude ] && grep -qi 'oauth' <<<"$raw" && grep -Eqi 'expired|refresh' <<<"$raw"; then
        cause+=": its answer says Claude Code's own sign-in expired"; todo="run claude /login${8:+ on the account $8}, or $todo"; fi
    else case $5 in
      codex) cause="the Codex sign-in $cause"; todo="run codex login (or set up the proxy route)" ;;
      opencode) cause="the OpenCode sign-in $cause"; todo="run opencode auth login" ;;
      antigravity) cause="the agy sign-in $cause"; todo="run agy in a terminal and sign in" ;;
      *) cause="Claude Code's own sign-in $cause"; todo="run claude /login${8:+ on the account $8} (or set up the proxy route)" ;;
    esac; fi
    todo+=", then conveyor.sh control resume"; NOSTART_SIGNIN="$cause; $todo"
  elif grep -Eqi 'model' <<<"$raw" && grep -Eqi 'not found|not_found|not exist|unknown|invalid|not available|not supported|access' <<<"$raw"; then
    cause="the $5 CLI cannot run the model $6 on this account"; todo="set the $7 to a model the account has (conveyor.sh control, or Rules on the Board)"
  elif grep -Eqi 'setting|config' <<<"$raw"; then
    cause="the $5 CLI stopped on a settings error"; todo="fix the setting its words below name"
  elif [ -n "$px" ]; then cause="the call through $px failed"; todo="check ${px% at *}, as its words below say"
  else cause="the $5 CLI stopped before any work"; todo="fix what its words below say"; fi
  # A card's worktree is named by its card id, c<time>-<project>-<issue> (pick()); a lane's preview is not a card.
  n=${c##*-}; [[ $n =~ ^[1-9][0-9]*$ ]] || n=$c
  if ! startonce "$n"; then [[ ! $c =~ ^c[0-9]{8}T[0-9]{6}- ]] || todo+=", then retry the card (conveyor.sh retry $n, or Retry on the Board)"
  elif [ -n "$NOSTART_SIGNIN" ]; then todo+=". The card is put back once by itself on resume"
  else todo+=". The card is put back once by itself when a check session on the $7's CLI and model starts"; fi
  NOSTART_WHY="$cause ($(exitsaid "$1" 0)): $todo"$'\n'"${words:-(the $5 CLI wrote nothing)}"
  NOSTART_START=$(jq -cn --arg s "$7" --arg c "$5" --arg m "$6" --arg a "$8" --arg g "$NOSTART_SIGNIN" '{seat: $s, cli: $c, model: $m, account: $a}
    + if $g == "" then {} else {signin: true} end')
}
# After nostart(), for a step that runs nowhere else (no fallback route, or the fallback's own sign-in failed too): a
# sign-in failure pauses the loop with the step and its reason (signinpause()), as every card would meet it.
signinstop() { [ -z "$NOSTART_SIGNIN" ] || locked signinpause "$1: $NOSTART_SIGNIN" || true; } # <step>
# Whether a card blocked by a session that never began its work (nostart()), or that the API refused at each try (apitries()), is still put back by itself (startagain(), signinback()): an issue none of whose cards was put back so,
# or a main-red fix card (issue 0, by its id) none of whose cards for the same main commit (mainRed: redpick() gives each its own id) was put back so, nor the card itself;
# or a card with no GitHub issue (noIssue: a Self-heals batch, a review follow-up) none of whose cards of the same entry (entry) was put back so, nor the card itself. Bug: such a card the API
# refused at each try stayed blocked once the API answered again. testpick()'s own first retry (TCRETRY, lib/partwait.sh) is not such a put-back: it is made at once, while the API may
# still refuse. Never a Tests page card (testFile), whose retry testpick() limits.
startonce() { # <issue, or the card id of a main-red fix card or of a card with no GitHub issue>
  local n=$1 s=''; [[ $1 =~ ^[1-9][0-9]*$ ]] || { [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-.*-0$ ]] && n=0 && s=$(stdb ask card "$1" 2>/dev/null | jq -cs '(map(.mainRed? | strings) | first) as $m
    | (map(select(.noIssue? | strings) | .entry? | strings) | first) as $e | if $m then {k: "mainRed", v: $m} elif $e then {k: "entry", v: $e} else empty end' 2>/dev/null) && [ -n "$s" ]; } || return 1
  ! stdb ask issue retried "$n" 2>/dev/null | jq -se --arg c "$1" --argjson s "${s:-null}" --arg tc "$TCRETRY" 'group_by(.card)[] | select(.[0].issue != 0 or .[0].card == $c or ($s != null and any(.[]; .[$s.k]? == $s.v)))
    | .[] | select(.step == "blocked" and (.spent.start | type) == "object" and .retriedWhy != $tc)' >/dev/null 2>&1
}
# What a check session runs on (startcheck()) for a session that never began its work (nostart()): the CLI and model
# its seat is set to now, so one the owner changed after the block is the one checked, on the account it ran on (none
# for a CLI that is not claude), with an OpenCode seat's effort (its variant: one OpenCode refused stays blocked). Fails when the seat is set to none.
# The seat is <issue>'s own when it has one (SEATCARD, seat()), as the card's session ran on it. Bug: the project's seat
# was read, so an issue set to an effort OpenCode refused was checked with none and put back to fail again.
startnow() { # <{seat, cli, model, account}> [<issue, or the card id of a main-red fix card>]
  local r s m a e SEATCARD=''
  [[ ${2:-} =~ ^[1-9][0-9]*$ ]] && SEATCARD=$2
  r=$(jq -r '.seat // empty' <<<"$1" 2>/dev/null); [ -n "$r" ] || return 1
  s=$(seat "$r") && jqget "$s" model m agent a effort e || return 1
  # A fix or testFix seat takes the builder's route, as its session does.
  local p=$r; case $r in fix | testFix) p=builder ;; esac
  [ "$a" != codex ] || m=$(PROXY_ROLE=$p codexmodel "$m") || return 1
  jq -c --arg c "$a" --arg m "$m" --arg e "$e" '{seat, cli: $c, model: $m, account: (if $c == "claude" then .account // "" else "" end)} + (if $c == "opencode" and $e != "" and $e != "null" then {effort: $e} else {} end)' <<<"$1"
}
# A check session: the CLI, model and account startnow() gives, asked for one word in an empty folder, under 120 s, with no project settings, on its seat's route. Succeeds when it ends well (exit 0). OpenCode and agy run read-only as an ask does (askmodel()): ocrun() at the effort startnow() gives (none without one), its session then deleted (ocpurge()); agy's agyro() after agyready <folder> readonly, whose failure fails the check.
startcheck() { # <{seat, cli, model, account[, effort]}>
  local cli m a d rc e
  jqget "$1" cli cli model m account a effort e || return 1; [ "$e" != null ] || e=''
  d=$(mktemp -d) || return 1
  # On the route its seat's role takes (proxyroute()).
  local PROXY_ROLE; PROXY_ROLE=$(jq -r '.seat // "builder"' <<<"$1"); [ "$PROXY_ROLE" = reviewer ] || PROXY_ROLE=builder
  case $cli in
    claude) (cd "$d" && a=$(acctenv "$a") && proxyenv && cacheenv && acctrun "$a" bare && claudebare "$d" \
      && exec timeout --kill-after=10 120 claude -p --model "$m" "${CLAUDE_ARGS[@]}" --no-session-persistence <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    codex) (cd "$d" && codexargs && codexsb read-only sandbox && exec timeout --kill-after=10 120 codex exec --skip-git-repo-check "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$m" - <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    opencode) (REVIEW_TIMEOUT=120 ocrun "$d" "$m" "$e" <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-); rc=$?; ocpurge "$d"; (exit "$rc") ;;
    antigravity) agyready "$d" readonly >/dev/null && (REVIEW_TIMEOUT=120 agyro "$d" "$m" "" <<<"Reply with the one word OK." >"$d.out" 2>&1 8>&-) ;;
    *) false ;;
  esac; rc=$?
  # Its login failed and the proxy is its role's fallback: checked again at once through the proxy.
  if loginfallback "$rc" "$cli" "$d.out"; then PROXY_NOW=1 startcheck "$1"; rc=$?; fi
  rm -rf "$d" "$d.out"; return $rc
}
