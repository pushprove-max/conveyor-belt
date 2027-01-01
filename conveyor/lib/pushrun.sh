# SPDX-License-Identifier: Apache-2.0
# The test files run before a push (pushtests()) and those a failed pre-push hook names, run alone (hookalone()).
# lib/push.sh sources it.
# The run before a push of main (pushone()): changed and failed tests plus files linked to changes
# from deferred cards without issues (pushchanged(), pushresume()),
# each failed file run once more alone after the others end. A commit whose run passed ($PUSHED.tested;
# PUSHTESTED names another such file) is not run again,
# nor a file whose pass in the test cache holds with the commit's inputs (tc_check(), lib/testcache.sh).
# With the rule Push after a combined test run on and its pushbatchtests all, every test file of the commit in their
# place (testtracked(), less the pack's runners); the pass includes the batch mode and base, so a pass of changed files
# does not clear a push that the owner then asked all the files for. Never a test runner or the whole
# suite: each file runs through a command that runs one file (mapone(),
# lib/testmap.sh: test.fileCommand, else test.command given it as test.list says); a pack with neither runs none and
# says so (PUSHNOFILE). The files run in a worktree of the commit ($CARDS/pushtest) on one test slot, or,
# with more than one to run, test.fileCommand and another slot free, side by side on the free slots (pushside()). The landing
# that broke a file that fails is read from the record of a red main when that knows the cause (pushknown()), and else
# found in a few runs of the failed cases (pushsearch()). A search that main overtakes ends with no answer (pushmoved()):
# exit 3, PUSHMOVED the new main, no push line and nothing filed, and pushone() runs it all again on the new main.
# The other failed files go to main-red together (mainredbatch() can reuse an open card),
# and the push is held: a push line, result fail, kind check, its check the first file, its reason naming each file
# with the landing that broke it and the first place its stack traces say it failed, or the scaled time limit it ran
# past (pushfile()), and its excerpt the failed files' output (failexcerpt()), so the loop pushes again only
# after main moves and no matching fix card holds it (checkheld()). It fails then, and when
# its worktree or the test slots cannot be had (kind transport, tried again later). With the push check off
# (pushcheck()), it runs nothing unless batching is on or a landing still owes checks.
# The start of the reason of a push the run before it failed (checkheld() reads it).
PUSHRAN='the run before the push failed'
PUSHBATCHFAIL='Batch checks failed: '
# What the reason of a failed run of every test file (pushall()) says of it, before its ": " (checkheld() reads it).
PUSHALL='(pushbatchtests all)'
# Whether the run before the push runs every test file: the rule Push after a combined test run on, with its
# pushbatchtests all.
pushall() { pushbatch && [ "$(ctl 2>/dev/null | jq -r '.rules.pushbatchtests' 2>/dev/null)" = all ]; }
PUSHNOFILE='the test files did not run before the push: the test command cannot be given one test file; set test.fileCommand in .conveyor/project.json'
# The landings since the last push, oldest first: "<sha> <card> <issue>" in pushtests()'s rows, or the error in why.
pushlands() { # <the commit to push> [<a commit origin holds>...]
  local commits
  commits=$(git rev-list --reverse "$1" --not "${@:2}") || { why='git rev-list failed before the push'; return 1; }
  rows=$(stdb ask lines cards | jq -rs --rawfile in /dev/fd/3 '
    (map(select(.step == "landed" and (.sha | type) == "string" and .sha != "")) | INDEX(.sha)) as $l
    | [$in | split("\n")[] | $l[.] // empty]
    | (if any(.batchChecks) then "batch " + (map(select(.batchChecks and .issue == 0) | .sha) | join(" ")) else empty end),
      (.[] | "\(.sha) \(.card) \(.issue)")' 3<<<"$commits") \
    || { why='stdb or jq failed to read landings before the push'; return 1; }
  if [[ $rows == 'batch '* ]]; then
    owed=1
    linkcommits=${rows%%$'\n'*}
    linkcommits=${linkcommits#batch }
    rows=${rows#*$'\n'}
  fi
}
# record() exits if stdb cannot append either. Keep that exit inside the failed push check.
pushreadfail() {
  echo "conveyor: $why" >&2
  (record "$c" "$n" push fail "$(jq -cn --arg s "$sha" --arg r "$why" --argjson t $((SECONDS - took)) '{sha: $s, reason: $r, sec: $t, kind: "transport"}')")
}
# The same command inputs decide which files can skip a run and which kept passes can close a fix.
pushkeys() {
  local per full
  if ! CONVEYOR_DEPS_LINKS=$(tc_links "$wt"); then cachewhy='cannot read linkFromMain'
  elif ! skip=$(tc_nocache); then cachewhy='cannot read test.files'
  elif ! TC_CMD=$(fullcmdkey "$wt" "test.fileCommand: $fc" noreport); then cachewhy='cannot read the push command inputs'
  elif ! cardkey=$(fullcmdkey "$wt" "test.fileCommand: $fc"); then cachewhy='cannot read the card command inputs'
  elif ! packget test.fullPerFile per test.full full; then cachewhy='cannot read the full suite settings'
  elif [ "$per" = true ] && ! suitekey=$(fullcmdkey "$wt" "test.full: $full"); then cachewhy='cannot read the full suite inputs'
  fi
}
pushhit() { # <test file>
  [[ $'\n'$skip$'\n' != *$'\n'"$1"$'\n'* ]] || return 1
  tc_check "$wt" "$1" ||
    { [ "$cardkey" != "$TC_CMD" ] && TC_CMD=$cardkey tc_check "$wt" "$1"; } ||
    { [ -n "$suitekey" ] && TC_CMD=$suitekey tc_check "$wt" "$1"; }
}
# Check independent files together. Each slot has its own writable input memo.
# Reap in selection order so the run and its failure report keep that order.
pushfilter() {
  local dir i j pid pids=() total=${#fs[@]} last rc width=8
  dir=$(mktemp -d) || return 1
  pushupdate checking 0 "$total"
  last=${EPOCHREALTIME/[.,]/}
  for ((i=0; i<total; i+=width)); do
    pids=()
    for ((j=0; j<width && i+j<total; j++)); do
      ( TC_BATCH=$dir/$j
        : >> "$TC_BATCH" || exit 2
        pushhit "${fs[i+j]}"
      ) &
      pids+=("$!")
    done
    j=$i
    for pid in "${pids[@]}"; do
      rc=0
      wait "$pid" || rc=$?
      if ((rc == 1)); then run+=("${fs[j]}")
      elif ((rc)); then why="cache check for ${fs[j]} exited $rc"; fi
      j=$((j + 1))
      if ((${EPOCHREALTIME/[.,]/} - last >= 1000000)); then
        pushupdate checking "$j" "$total"
        last=${EPOCHREALTIME/[.,]/}
      fi
    done
    [ -z "$why" ] || break
  done
  rm -rf "$dir"
  [ -z "$why" ]
}
# Keep the command files and tool versions in the key, never their environment values in the record.
pushresultkey() {
  local inputs settings
  inputs=$(fullcmdkey "$wt" "test.fileCommand: $fc $tc" noreport) &&
    settings=$(jq -ceS '[.push.check, .test, .tests, .linkFromMain]' "$PACK") &&
    resultkey=$(printf '%s\n' "$batch$all" "${TEST_TIMEOUT:-}" "$inputs" "$settings" | p_sha256)
}

# Changed and failed tests, plus links only for deferred landings with no issue.
pushchanged() { # <worktree> <failed files> <landing>...
  local wt=$1 failed=$2 l have out='' paths='' changed
  shift 2
  declare -F testonly >/dev/null || . "$HERE/lib/cardlist.sh" || return 1
  have=$(git -C "$wt" -c core.quotePath=false ls-files) || return 1
  for l; do
    if ! changed=$(git -C "$wt" -c core.quotePath=false diff --name-only --no-renames "${l%% *}^" "${l%% *}" --); then
      echo "conveyor: cannot read the files a landing changed" >&2
      return 1
    fi
    out+=$changed$'\n'
    if [[ " ${linkcommits:-} " == *" ${l%% *} "* ]]; then paths+=$changed$'\n'; fi
  done
  if [ -n "$paths" ]; then
    out+=$(linksto "$wt" all <<<"$paths" | cut -d'#' -f1) || return 1
  fi
  out=$(testonly <<<"$out" | nothelpers "$wt") || return 1
  printf '%s\n' "$out" "$failed" |
    awk 'NR == FNR { have[$0]; next } NF && $0 in have && !seen[$0]++' <(printf '%s\n' "$have") -
}

# Only the selection moves forward. The failure search and batch checks still need all landings.
pushresume() {
  local prev commits='' l links selected tracked newer=() results history commit tree parent others base
  if ! results=$(jq -esr '
    def files: type == "array" and all(type == "string" and length > 0 and (test("[\\n\\r]|(^|/)\\.\\.(/|$)|^/") | not));
    select(length == 1) | .[0] | select(keys == ["chosen","failed","key","passed","sha"]
      and (.sha | test("^[0-9a-f]{40}([0-9a-f]{24})?$")) and (.key | test("^[0-9a-f]{64}$"))
      and (.chosen | files) and (.failed | files) and (.passed | files)
      and (.failed - .chosen == []) and (.failed - .passed == .failed))
    | .sha, .failed[]' "$failedrun"); then
    echo "conveyor: $failedrun line 1: invalid failed push results" >&2
    return 1
  fi
  prev=${results%%$'\n'*}
  if ! git merge-base --is-ancestor "$prev" "$sha"; then
    echo "conveyor: failed push $prev is not in the history of $sha" >&2
    return 1
  fi
  # Settings or a hand commit can invalidate passes, but a tracked failure still needs a retry.
  priorfailed=${results#"$prev"}
  priorfailed=${priorfailed#$'\n'}
  if [ -z "$resultkey" ] || [ "$resultkey" != "$(jq -r .key "$failedrun")" ]; then
    echo "conveyor: push test settings, commands or tools changed or could not be read since $prev" >&2
    return 1
  fi
  # A PR can bring in a second history without changing main's tree. Only that merge is free.
  history=$(git log --first-parent --format='%H %T %P' "$prev..$sha") || return 1
  base=$sha
  while read -r commit tree parent others; do
    [ -n "$commit" ] || break
    base=$parent
    if [ -n "$others" ]; then
      local before
      before=$(git rev-parse "$parent^{tree}") || return 1
      [ "$tree" != "$before" ] || continue
    fi
    commits+=${commits:+$'\n'}$commit
  done <<<"$history"
  if [ "$base" != "$prev" ]; then
    echo "conveyor: failed push $prev is outside the first-parent history of $sha" >&2
    return 1
  fi
  for l in "${lands[@]}"; do
    [[ $'\n'$commits$'\n' != *$'\n'"${l%% *}"$'\n'* ]] || newer+=("$l")
  done
  if [ -n "$commits" ] && [ "${#newer[@]}" -ne "$(wc -l <<<"$commits")" ]; then
    echo "conveyor: a commit since $prev has no recorded landing. Using the usual push tests." >&2
    return 1
  fi
  links=$(pushchanged "$wt" '' "${newer[@]}") || return 1
  # A fix can remove or rename a test. Only replay paths still tracked on the new commit.
  tracked=$(git -C "$wt" -c core.quotePath=false ls-files) || return 1
  selected=$(jq -c --rawfile links /dev/fd/3 --rawfile tracked /dev/fd/4 '
    ($tracked | split("\n") | INDEX(.)) as $have |
    ($links | split("\n") | map(select(length > 0)) | unique) as $links |
    (.chosen - .passed | map(select($have[.]))) as $due |
    (.passed - $links | map(select($have[.]))) as $keep |
    def count($n; $word): "\($n) \($word)" + (if $n == 1 then "" else "s" end);
    {keep:$keep, run:(($due + $links) | unique),
     note:("after the failed push of \(.sha[:9]): \(count(.failed|length; "file")) that failed" +
       " and \(($links - $due)|length) selected for \(count($n; "landing")) since; \($keep|length) passed there and do not run again")}' \
    --argjson n "${#newer[@]}" "$failedrun" 3<<<"$links" 4<<<"$tracked") || return 1
  resume=$(jq -r .note <<<"$selected") || return 1
  carried=$(jq -c .keep <<<"$selected") || return 1
  mapfile -t fs < <(jq -r '.run[]' <<<"$selected")
  echo "conveyor: $resume" >&2
}

pushsaved() { # <pass file>, saved holds its lines
  if [ ${#saved[@]} = 2 ] && jq -es 'def files: type == "array" and all(type == "string" and length > 0 and (test("[\n\r]|(^|/)\\.\\.(/|$)|^/") | not));
    length == 1 and (.[0] | keys == ["flaky","passed"] and (.passed | files)
      and (.flaky | . == null or (keys == ["files","issues"] and (.files | files)
        and (.issues | type == "array" and all(type == "number")))))' <<<"${saved[1]}" >/dev/null; then
    return 0
  fi
  echo "conveyor: $1 line 2: invalid push results or extra lines; running the push checks again" >&2
  return 1
}

# A different base can add tests to the PR. Keep only the overlap, never a failed PR file.
pushprpasses() {
  local saved=() selected oid='[0-9a-f]{40}([0-9a-f]{24})?'
  mapfile -t saved < "$PUSHED.tested" || return 1
  if ! [[ ${saved[0]:-} =~ ^$oid(\ batch(\ all)?\ ($oid(\ $oid)?)?)?(\ checks)?$ ]]; then
    echo "conveyor: $PUSHED.tested line 1: invalid push pass key; running the push checks again" >&2
    return 0
  fi
  [ "${saved[0]%% *}" = "$sha" ] && [[ ${saved[0]} != *" checks" ]] || return 0
  [ ${#saved[@]} != 1 ] || return 0
  pushsaved "$PUSHED.tested" || return 0
  selected=$(printf '%s\n' "${fs[@]}" | jq -Rnc --argjson prior "$carried" --rawfile failed /dev/fd/3 --slurpfile pass /dev/fd/4 '
    [inputs] as $due | ($pass[0].passed - ($failed | split("\n"))) as $ok |
    ($due - $ok) as $run | {run:$run, keep:($prior + ($due - $run))}' 3<<<"$priorfailed" 4<<<"${saved[1]}") || return 1
  carried=$(jq -c .keep <<<"$selected") || return 1
  mapfile -t fs < <(jq -r '.run[]' <<<"$selected")
}

# The search may probe the same landing for several failed files in succession.
pushprobe() {
  [ "$probe" != "$1" ] || return 0
  probe=''
  pushwt "$wt.at" "$1" || return 1
  probe=$1
}
# A copy of a failed run's logs for the readers of a test run, $wt.cases.testlog and $wt.cases.test: the runner's logs and
# its output, in the log after <lines> lines. With <file>, a run of that file alone (pushfile(), <exit>), whose logs may
# not name it, so the copy does, as fileeach() logs a file.
pushlogs() { # <the runner's log folder> <log> <lines> [<file> <exit>]
  local d=$wt.cases end=FAIL
  [ "${5:-}" != 124 ] || end=timeout
  rm -rf "$d.testlog" && cp -R "$1" "$d.testlog" && tail -n "+$(($3 + 1))" "$2" > "$d.test" \
    && { [ -z "${4:-}" ] || printf '== %s\n-- %s %s\n' "$4" "$end" "$4" > "$d.testlog/push"; }
}
# The cases a failed run of <file> in <worktree> named (pushfile(), <exit>, its output in the log after <lines> lines),
# as JSON: [{name, timedOut}], [] when it named none or its time limit stopped it before each case ended.
pushcases() { # <worktree> <file> <exit> <lines>
  pushlogs "$1.testlog" "$1.log" "$4" "$2" "$3" \
    && testfails "$wt.cases.test" "$3" | jq -ce --arg f "$2" '[.files[] | select(.file == $f) | .cases[] | {name, timedOut: (.timedOut == true)}]'
}
# Keeps the load factor of <file>'s run in limitat when it, or one of its <cases>, ran out of time there. The first run
# that did so counts: the search must not give a longer limit than that run had.
pushlimit() { # <file> <exit> <factor> <cases>
  [ -z "${limitat[$1]:-}" ] || return 0
  [ "$2" = 124 ] || jq -e 'any(.timedOut)' <<<"$4" >/dev/null || return 0
  limitat[$1]=$3
}
# pushlimit() for the files of pushside()'s run, before a retry adds to its log. A file's own limit has the factor of the
# batch (factor/0); its cases' limits have the one that fileeach() read as the file started (factor/<n>).
pushsidelimits() {
  local f at i=0 late
  late=$(pushlogs "$wt.firstlog" "$wt.log" 0 && testfails "$wt.cases.test" 1 | jq -r '.files[] | select(any(.cases[]; .timedOut == true)) | .file') || {
    echo "conveyor: cannot read which cases ran out of time before the push, so a search gives each failed file the time limit of that run" >&2
    late=$(printf '%s\n' "${bad[@]}")
  }
  for f in "${fs[@]}"; do
    i=$((i + 1)) at=$wt.firstlog/factor/$i
    [ -f "$at" ] && ! grep -qxF -- "-- timeout $f" "$wt.firstlog/files" || at=$wt.firstlog/factor/0
    if grep -qxF -- "-- timeout $f" "$wt.firstlog/files" || grep -qxF -- "$f" <<<"$late"; then limitat[$f]=$(<"$at"); fi
  done
}
# Prints what the record of a red main says of <file>, when it has each of its failed cases (the file itself, when it
# named none) red at a commit of this push or before it, with a fix card that is still open (redopen()). An entry of the
# whole file has the cases that failed when a push filed it (failed) and no others, and says less of one than an entry
# that names it, however old, so it counts only for a case that no entry names. That card has the failure then, so
# nothing runs and nothing more is filed.
pushknown() { # <file>
  local rec s c open=()
  [ -s "$MAINRED" ] || return 1
  rec=$(jq -ce '.reds | arrays' "$MAINRED") || { echo "conveyor: cannot read reds from $MAINRED, so the landing that broke $1 is searched for" >&2; return 1; }
  while IFS=$'\t' read -r s c; do
    ! git merge-base --is-ancestor "$s" "$sha" 2>/dev/null || ! redopen "$c" < /dev/null || open+=("$s")
  done < <(jq -r --arg f "$1" '.[] | select((.card // "") != "" and any(.cases[]?; .file == $f or any(.files[]?; . == $f))) | [.sha, .card] | @tsv' <<<"$rec")
  [ ${#open[@]} != 0 ] || return 1
  jq -er --arg f "$1" --slurpfile names <(printf '%s' "${failed[$1]}") "$REDSAME"'
    [.[] | select((.card // "") != "" and (.sha | IN($ARGS.positional[])))] | reverse as $reds
    | [($names[0] | if . == [] then [""] else map(.name) end)[] as $k | (if $k == "" then $f else "\($f): \($k)" end) as $c
        | [$reds[] | . as $r | .cases[] | {card: $r.card, sha: $r.sha, landing, named: same($c; $f; $k), whole: covers($c; $f; $k)}]
        | (map(select(.named)) + map(select(.whole)))[0] | if . == null then . else del(.named, .whole) end]
    | select(all(. != null)) | unique
    | map((if .landing == null then "red on main at \(.sha[:12]), and the landing that broke it is not known"
        else "broken by the landing \(.landing.sha[:12]) of \(.landing.card), as main'"'"'s record of failed tests has it" end)
      + "; its fix card is \(.card)") | join(", and ")' --args "${open[@]}" <<<"$rec"
}
# Adds <file>'s failure to failures, for mainredbatch(): the file as a whole, whose entry keeps the cases that failed.
# While an open fix card has the file as a whole, that filing would add nothing, so each failed case that no such card
# has is filed by its own name.
pushunfiled() { # <file> <the landing that broke it, as mainredprepare() takes it, or "">
  local c k cards=()
  [ "${failed[$1]}" = '[]' ] || [ ! -s "$MAINRED" ] || while IFS= read -r c; do
    ! redopen "$c" < /dev/null || cards+=("$c")
  done < <(jq -r --arg f "$1" '[.reds[] | select((.card // "") != "" and any(.cases[]?; .case == $f)) | .card] | unique[]' "$MAINRED")
  if [ ${#cards[@]} = 0 ]; then failures+=("$1" "$1" "$2"); return; fi
  while IFS= read -r k; do failures+=("$1: $k" "$1" "$2"); done < <(jq -r --arg f "$1" --slurpfile names <(printf '%s' "${failed[$1]}") '
    ($names[0] | map(.name) | unique) - [.reds[] | select(.card | IN($ARGS.positional[])) | .cases[]? | select(.case == $f) | .failed[]?] | .[]' "$MAINRED" --args "${cards[@]}")
}
# Whether a commit after the landing <sha>, up to the pushed one, can hide a repair of <file> and a second break: any
# that changed a file can, as no list of what a test reads is complete. Yes when git cannot tell. git rev-list, as git log
# obeys the user's log.follow, which leaves out every merge.
pushrebroken() { # <file> <sha>
  local out
  out=$(git rev-list --full-history "$2..$sha" -- :/) \
    || { echo "conveyor: the commits after ${2:0:12} could not be read, so the fix card of $1 names no landing" >&2; return 0; }
  [ -n "$out" ]
}
# Whether main has dealt with <file> since the pushed commit (redcovered(): a landing changed the file, or a fix card of
# one of its failed cases landed), read as each run of the search starts (pushfile()) and before its answer is filed:
# PUSHMOVED is that main then, and no answer has a use any more.
pushmoved() { # <file> <main's commit, or "" when it could not be read>
  local at=$2 rec='[]' why
  [ -n "$at" ] || { echo "conveyor: main's commit could not be read, so the search for the landing that broke $1 goes on" >&2; return 1; }
  [ "$at" != "$sha" ] || return 1
  [ ! -s "$MAINRED" ] || rec=$(jq -ce '.reds | arrays' "$MAINRED") \
    || { echo "conveyor: cannot read reds from $MAINRED, so the search for the landing that broke $1 goes on" >&2; return 1; }
  why=$(redcovered "$sha" "$1" "$at" "${failed[$1]}" < /dev/null) || return 1
  PUSHMOVED=$at
  echo "conveyor: the landing that broke $1 is of no more use: $why" >&2
}
# The cards that main's record of failed tests has as the fix of each failed case of <file>, a line each: the file passed
# where such a card landed, so what broke it before then did not break it now.
pushfixers() { # <file>
  [ -s "$MAINRED" ] || return 0
  jq -r --arg f "$1" --slurpfile names <(printf '%s' "${failed[$1]}") "$REDSAME"'
    [.reds | arrays | .[] | (.card // "") as $c | (.cases[]? | {card: $c, case, files, failed}), .fixed[]? | select(.card != "")] as $fixes
    | [($names[0] | if . == [] then [""] else map(.name) end)[] as $k | (if $k == "" then $f else "\($f): \($k)" end) as $c
        | [$fixes[] | select(covers($c; $f; $k)) | .card]]
    | reduce .[1:][] as $c (.[0]; . - (. - $c)) | unique[]' "$MAINRED" \
    || echo "conveyor: cannot read reds from $MAINRED, so the search for what broke $1 does not know which landings fixed it" >&2
}
# How many halvings bring <n> landings down to one.
halvings() { # <n>
  local k=0 p
  for ((p = 1; p < $1; p *= 2)); do k=$((k + 1)); done
  echo "$k"
}
# Whether <commit> has <file> with one of its failed cases, read with no run: 1 when it has not, 2 when that cannot be
# told (nowhy). The failed cases it has are the run's list, $wt.rerun, empty for the whole file. had is the file's last
# content that has one, so a commit that did not change the file is not read again.
pushholds() { # <file> <commit>
  local c name blob
  blob=$(git rev-parse -q --verify "$2:$1" 2>/dev/null) || return 1
  [ "$blob" != "$had" ] || return 0
  had='' nowhy="its cases at $2 could not be read"
  : > "$wt.rerun" || return 2
  if [ "${failed[$1]}" != '[]' ]; then
    mkdir -p "$(dirname "$wt.file/$1")" && git cat-file blob "$blob" > "$wt.file/$1" || return 2
    while IFS= read -r c; do
      name=$(jq -r . <<<"$c")
      # A case the file does not have here did not fail here. Its name must be one that can be read from the file.
      if redcasein "$wt" "$1" "$name"; then
        redcasein "$wt.file" "$1" "$name" || [ $? != 1 ] || continue
      fi
      printf 'fail\t%s\t%s\n' "$1" "$(jq -r '[.] | @tsv' <<<"$c")" >> "$wt.rerun" || return 2
    done < <(jq -c '.[].name' <<<"${failed[$1]}")
    [ -s "$wt.rerun" ] || { nowhy=''; return 1; }
  fi
  had=$blob nowhy=''
}
# The number of the line that gives a test file's own time limit (FILELIMIT, lib/testrun.sh: it stops there), or nothing.
limitline() { awk "$FILELIMIT END { print FNR }" | sed -n 2p; } # < <file>
# Gives <file> in the search's worktree the `# timeout:` line it has on the pushed commit, or none when it has none
# there: the runner takes a case's limit from the file it runs, and a landing can have changed that line. A new file
# takes the place of <file>, never a write through it: at that commit it can be a link to a file of someone else.
pushsamelimit() { # <file>
  local f=$wt.at/$1 new=$wt.at.file own at text n
  own=$(awk "$FILELIMIT" "$wt/$1") && at=$(awk "$FILELIMIT" "$f") || return 1
  [ "$own" != "$at" ] || return 0
  text=$(cat "$f") && cp -pL "$f" "$new" || return 1
  while n=$(limitline <<<"$text") && [ -n "$n" ]; do text=$(sed "${n}d" <<<"$text") || return 1; done
  n=$(limitline < "$wt/$1") || return 1
  { head -n 1 <<<"$text" && { [ -z "$n" ] || sed -n "${n}p" "$wt/$1"; } && tail -n +2 <<<"$text"; } > "$new" && mv -f "$new" "$f"
}
# One step of the search: does <file> fail on <commit>? 0 yes, 1 no, 2 no answer: main dealt with it, so pushfile() did
# not start the run (pushmoved()), or nowhy says why the run could not be made or proves nothing (voidrun()). The run has
# the failed cases alone (CONVEYOR_TEST_RERUN; a command that cannot run a case by name runs the whole file). A file that
# ran out of time keeps the time it had on the pushed commit: the load factor (limitat) and the `# timeout:` line
# (pushsamelimit()).
pushbroken() { # <file> <commit> <the most runs still to come, this one with them>
  local at x=0 i list=''
  at=$(git rev-parse --verify "$2^{commit}") && pushprobe "$at" && rm -rf "$wt.at.testlog" && mkdir "$wt.at.testlog" \
    || { nowhy="the worktree of $2 could not be made"; return 2; }
  pushholds "$1" "$at" || return 2
  [ ! -s "$wt.rerun" ] || list=$wt.rerun
  [ -z "${limitat[$1]:-}" ] || pushsamelimit "$1" || { nowhy="its time limit at ${at:0:12} could not be set"; return 2; }
  searched=$((searched + 1))
  i=$(cat "$wt.at.log" 2>/dev/null | wc -l)
  pushfile "$wt.at" "$1" "$searched" "$list" "${limitat[$1]:-}" "$((searched + $3 - 1))" "$at" || x=$?
  pushupdate search "$1"
  [ $x != 0 ] || return 1
  if ! pushlogs "$wt.at.testlog" "$wt.at.log" "$i" "$1" "$x"; then nowhy="the logs of its run at ${at:0:12} could not be read"
  elif ! nowhy=$(voidrun "$wt.cases" "$x"); then return 0
  else nowhy="its run at ${at:0:12} gave no result: $nowhy"; fi
  pushmoved "$1" "$(mainsha)" || :
  return 2
}
# The landing of this push that broke <file>, which fails on the pushed commit: by, the oldest landing after which it
# fails, or old, when it fails on the commit before the oldest landing too, which runs first when it has the file and a
# failed case. A landing without them, or one that fixed them (pushfixers()), counts as before the break, so only the
# landings after the newest such one are searched. Each run then halves the landings left, so 21 landings need 6 runs at
# most. So few runs cannot see a fix that no record names, between two breaks: only a run at each landing could. The file
# broke at the landing given in each case, and the push line says that it is the cause if the file broke only once.
# Fails with neither when a step gave no answer; both stay empty when only a commit that is no landing can have broken
# it. lo passes and hi fails: places in lands, -1 the commit before them, one past the last the pushed commit when it is
# no landing.
pushsearch() { # <file> <failed files after it>
  local n=${#lands[@]} lo=-1 hi mid at most c fixers had='' rc=0
  by='' old='' nowhy=''
  [ "$n" != 0 ] || return 0
  hi=$((n - 1)); [ "${lands[hi]%% *}" = "$sha" ] || hi=$n
  most=$((1 + $(halvings $((hi + 1)))))
  fixers=$(pushfixers "$1")
  for ((mid = hi - 1; mid >= 0; mid--)); do
    read -r at c _ <<<"${lands[mid]}"
    [ -z "$fixers" ] || ! grep -qxF -- "$c" <<<"$fixers" || { lo=$mid; break; }
    pushholds "$1" "$at"
    case $? in 0) ;; 1) lo=$mid; break ;; *) return 1 ;; esac
  done
  at=${lands[0]%% *}^
  pushholds "$1" "$at" && { pushbroken "$1" "$at" $((1 + $(halvings $((hi - lo))) + $2 * most)) && old=1; } || rc=$?
  [ $rc != 2 ] || return 1
  [ -z "$old" ] || return 0
  while [ $((hi - lo)) -gt 1 ]; do
    mid=$(((lo + hi) / 2)) rc=0
    pushbroken "$1" "${lands[mid]%% *}" $(($(halvings $((hi - lo))) + $2 * most)) || rc=$?
    case $rc in 0) hi=$mid ;; 1) lo=$mid ;; *) return 1 ;; esac
  done
  [ "$hi" -ge "$n" ] || by=${lands[hi]}
}

pushtests() { # <card> <issue> <the commit to push> [<a commit origin holds>...]
  # A PR supplies the pass path by temporary assignment. A nested push must use its own state.
  export -n PUSHTESTED
  local c=$1 n=$2 sha=$3 wt=$CARDS/pushtest lands=() fs=() bad=() l f s i tc fc lm by old what why='' all='' x took=$SECONDS tested=${PUSHTESTED:-$PUSHED.tested}
  local -A fat=() # why each failed file failed (pushfile()), which the reason gives after the landing that broke it
  local -A failed=() limitat=() # its failed cases (pushcases()); the load factor of the time limit it first ran out of (pushlimit())
  local lf mode trace='' skip run=() how=one TC_CMD skipped=0 FS_STORED
  local -x CONVEYOR_DEPS_LINKS
  shift 3
  local batch='' base=${1:-} pass=$sha rc=0 POSTFAIL=() own=() due='' # due: pushoffdue()'s
  local rows owed='' linkcommits='' saved=() retry=() recovered=() start
  local failedrun=$tested.failed resultkey='' resume='' carried='[]' priorfailed=''
  PUSHPASS='[]'
  PUSHFLAKY=''
  PUSHMOVED=''
  pushlands "$sha" "$@" || { pushreadfail; return 1; }
  # A pass without batch checks, or against a different set of origin commits, cannot clear this batch.
  if [ -n "$owed" ] || pushbatch; then
    # Standalone push commands do not load the loop's landing and card modules.
    declare -F postreport >/dev/null || . "$HERE/lib/postcheck.sh" || return 1
    declare -F lintrule >/dev/null || . "$HERE/lib/lint.sh" || return 1
    batch=1
    ! pushall || all=' all'
    pass="$sha batch$all $*"
  else
    [ "${PUSHBY:-}" != full ] || return 0
    [ -n "${nohook:-}" ] || pushcheck || pushoffdue || return $(($? - 1)) # lib/pushanyway.sh
  fi
  packget test.command tc test.fileCommand fc test.list lm test.cache mode || { why='packget failed before the push'; pushreadfail; return 1; }
  if [ -z "$tc" ]; then
    echo "conveyor: before the push: $TESTNOTYET" >&2
    [ -n "$batch" ] || return 0
  elif [ "${PUSHBY:-}" = full ]; then
    tc=''
  fi
  [ -n "$tc" ] || pass+=" checks"
  # A retry of this run reuses the files it passed, independent of the current fix cards.
  [ ! -f "$tested" ] || mapfile -t saved < "$tested"
  if [ "${saved[0]:-}" = "$pass" ]; then
    [ ${#saved[@]} = 1 ] && return 0
    if pushsaved "$tested"; then
      PUSHPASS=$(jq -c .passed <<<"${saved[1]}")
      PUSHFLAKY=$(jq -c '.flaky // empty' <<<"${saved[1]}")
      return 0
    fi
  fi
  rm -f "$wt.log" "$wt.at.log"
  # When batch checks are due, a push the run cannot test is not made: it fails, kind transport,
  # and is tried again later, once the pack can run one test file.
  if [ -n "$tc" ] && [ -z "$fc" ] && { [ -z "$lm" ] || [ "$lm" = runner ] || [ -n "$(listwhy "$MAIN" "$tc" "$lm")" ]; }; then
    echo "conveyor: $PUSHNOFILE" >&2
    [ -n "$batch" ] && [ "${PUSHBY:-}" != anyway ] || return 0
    why='the rule Push after a combined test run holds the push until they can run'
    [ -z "$owed" ] || why='the push must wait for the tests and project checks a landing put off'
    record "$c" "$n" push fail "$(jq -cn --arg s "$sha" --arg r "$PUSHNOFILE; $why" '{sha: $s, reason: $r, sec: 0, kind: "transport"}')"
    return 1
  fi
  [ -n "$rows$batch" ] || { echo "$pass" > "$tested"; return 0; }
  [ -z "$rows" ] || mapfile -t lands <<<"$rows"
  if [ -n "$batch" ] && [ -z "$base" ]; then
    s=${lands[0]:-$sha}
    base=$(git rev-parse --verify "${s%% *}^") || { why='cannot read the parent of the first batch commit'; pushreadfail; return 1; }
  fi
  pushwt "$wt" "$sha" && { [ -z "$tc" ] || slot_pool; } \
    || { pushwt "$wt"; record "$c" "$n" push fail "$(jq -cn --arg s "$sha" --argjson t $((SECONDS - took)) '{sha: $s, reason: "the worktree or the test slots of the run before the push could not be had", sec: $t, kind: "transport"}')"; return 1; }
  pushupdate choosing
  names > /dev/null 2>&1 || :
  if [ -n "$tc" ] && ! pushresultkey; then
    echo 'conveyor: cannot read push test inputs to keep failed run results' >&2
  fi
  # With the rule Push after a combined test run on and its pushbatchtests all, every test file of the commit
  # (testtracked()) but the pack's runners of the whole suite (SUITERUNNERS); else use pushchanged().
  if [ -z "$tc" ]; then
    fs=()
  elif [ -f "$failedrun" ] && pushresume; then
    what='due after the failed push'
    [ -z "$all" ] || what+=" $PUSHALL"
  elif [ -n "$all" ]; then
    mapfile -t fs < <(testtracked "$wt" | grep -vxF -f <(printf '%s\n' "${SUITERUNNERS:-}"))
    what="of ${sha:0:12} $PUSHALL"
  else
    if ! s=$([ -z "$due" ] || { printf '%s\n' "$due"; exit; }; pushchanged "$wt" "$priorfailed" "${lands[@]}"); then
      why='cannot select the test files for the landings before the push'
      pushwt "$wt"
      pushreadfail
      return 1
    fi
    mapfile -t fs < <(awk 'NF && !seen[$0]++' <<<"$s")
    what='changed by the landings since the last push'
    [ -z "$linkcommits" ] || what+=' or linked to a deferred card with no issue'
    [ -z "$priorfailed" ] || what+=' or failed in the last push'
  fi
  if [ "$tested" = "$PUSHED.prtested" ] && [ ${#fs[@]} != 0 ] && [ -f "$PUSHED.tested" ] && ! pushprpasses; then
    why="cannot read push passes from $PUSHED.tested"
    pushwt "$wt"
    pushreadfail
    return 1
  fi
  if [ ${#fs[@]} != 0 ] && [ "$mode" = manifest ] && [ -n "$fc" ]; then
    local cardkey suitekey='' cachewhy=''
    if ! trace=$(cardtrace "$wt"); then cachewhy='cannot start the read tracer'
    else
      pushkeys
    fi
    if [ -n "$cachewhy" ]; then
      echo "conveyor: before the push, Conveyor $cachewhy. All selected files run without the test cache." >&2
      trace=''
    elif [ -z "$all" ]; then
      if ! pushfilter; then
        why=${why:-cannot make the folder for input checks}
        pushwt "$wt"
        pushreadfail
        return 1
      fi
      l=${#fs[@]}
      fs=("${run[@]}")
      skipped=$((l - ${#fs[@]}))
      if [ "$l" != "${#fs[@]}" ]; then
        echo "conveyor: before the push of ${sha:0:12}, $((l - ${#fs[@]})) test file(s) $what passed before with the same inputs and do not run again" >&2
      fi
    fi
  fi
  # Push anyway runs none of these and keeps their names. Any other push leaves out those it skipped (lib/pushanyway.sh).
  pushskips
  case $? in 0) pushwt "$wt"; return 0 ;; 2) pushwt "$wt"; pushreadfail; return 1 ;; esac
  if [ ${#fs[@]} != 0 ]; then
    pushprog "$(printf '%s\n' "${fs[@]}")" '' '' ''
    [ -n "$SLOT_HOME" ] || until slot_try || slot_wait; do :; done
    # More than one file, and a slot of the pool free beside the run's own: side by side (pushside()); else one at a time.
    if [ ${#fs[@]} -gt 1 ] && [ -n "$fc" ] && [ $((SLOT_N - $(slot_used))) -gt 0 ]; then
      echo "conveyor: before the push of ${sha:0:12}, ${#fs[@]} test file(s) $what run, each alone, side by side on the free test slots (${#lands[@]} landing(s) since the last push)" >&2
      how=side
    else
      echo "conveyor: before the push of ${sha:0:12}, ${#fs[@]} test file(s) $what run, each alone (${#lands[@]} landing(s) since the last push)" >&2
    fi
    if [ "$how" = side ] || [ -n "$trace" ]; then
      pushside "$wt" "$fc" "${fs[@]}"
    else
      i=0
      for f in "${fs[@]}"; do
        pushprog "$(printf '%s\n' "${fs[@]}")" "$(printf '%s\n' "${fs[@]:0:i}")" "$(printf '%s\n' "${bad[@]}")" "$f"
        start=$(cat "$wt.log" 2>/dev/null | wc -l) lf=$(loadfactor) x=0
        pushfile "$wt" "$f" '' '' "$lf" || x=$?
        if [ $x != 0 ]; then
          bad+=("$f")
          l=$(pushcases "$wt" "$f" "$x" "$start") \
            || { l='[{"timedOut":true}]'; echo "conveyor: cannot read which cases of $f ran out of time, so a search gives it the time limit of this run" >&2; }
          pushlimit "$f" "$x" "$lf" "$l"
        fi
        i=$((i + 1))
      done
      pushprog "$(printf '%s\n' "${fs[@]}")" "$(printf '%s\n' "${fs[@]}")" "$(printf '%s\n' "${bad[@]}")" ''
    fi
    # Save first attempts only, even when another file failed. A retry can clear the push but earns no pass.
    if [ -n "$trace" ]; then
      local no=()
      [ -z "$skip" ] || mapfile -t no <<<"$skip"
      fullstore "$wt" '' "${no[@]}" "${bad[@]}" >&2
    fi
    if [ ${#bad[@]} != 0 ]; then
      mv "$wt.testlog" "$wt.firstlog" && mkdir "$wt.testlog" || {
        why='cannot separate the first test logs from the retry before the push'
        [ -n "$SLOT_HOME" ] || slot_free
        pushwt "$wt"
        pushreadfail
        return 1
      }
      [ ! -d "$wt.firstlog/factor" ] || pushsidelimits
      retry=("${bad[@]}")
      bad=()
      start=$(wc -l < "$wt.log")
      for f in "${retry[@]}"; do
        pushupdate retry "$f"
        i=$(wc -l < "$wt.log") lf=$(loadfactor) x=0
        pushfile "$wt" "$f" '' '' "$lf" || x=$?
        if [ $x = 0 ]; then
          recovered+=("$f")
          pushupdate retry '' passed
        else
          bad+=("$f")
          fat[$f]=$(head -n 1 "$wt.failat" 2>/dev/null)
          failed[$f]=$(pushcases "$wt" "$f" "$x" "$i") \
            || { failed[$f]='[]'; echo "conveyor: cannot read which cases of $f failed, so the search for the landing that broke it runs the whole file" >&2; }
          pushlimit "$f" "$x" "$lf" "${failed[$f]}"
          pushupdate retry '' failed
        fi
      done
    fi
    # The runs that look for the landing that broke a file go untraced (<run> of pushfile()).
    local failures=() probe='' searched=0 nowhy=''
    for ((i = 0; i < ${#bad[@]}; i++)); do
      f=${bad[i]}
      pushupdate search "$f"
      if x=$(pushknown "$f"); then why+="${why:+, }$f ($x"
      else
        pushsearch "$f" $((${#bad[@]} - i - 1)) || {
          [ -z "$PUSHMOVED" ] || break
          echo "conveyor: the landing that broke $f is not known: $nowhy" >&2
        }
        # Commits after the named landing can hide a repair and a second break, which is the cause then. So the push line
        # names it with that condition, and when one of them changed a file, the fix card gets only the links of that
        # landing (mainredprepare()), which hold for each break.
        read -r s l _ <<<"$by"
        x=''; [ "$s" = "$sha" ] || x=', if it broke only once since the last push'
        [ -z "$s" ] || ! pushrebroken "$f" "$s" || by+=' links'
        pushunfiled "$f" "$by"
        if [ -n "$s" ]; then
          why+="${why:+, }$f (broken by the landing ${s:0:12} of $l$x"
        elif [ -n "$old" ]; then why+="${why:+, }$f (it failed before the landings since the last push too"
        else why+="${why:+, }$f (the landing that broke it is not known${nowhy:+: $nowhy}"; fi
      fi
      why+="${fat[$f]:+; ${fat[$f]}})"
      pushupdate search '' done
    done
    [ $((${#bad[@]} + ${#recovered[@]})) = 0 ] || pushshut pushclosing true
    # A fix can land during the last run too. One that lands after this look finds the failure filed, and redpushdrop()
    # takes it out again before a fix card starts.
    for f in "${bad[@]}"; do [ -z "$PUSHMOVED" ] && ! pushmoved "$f" "$(mainsha)" || break; done
    x=$(for f in "${bad[@]}"; do jq -c --arg f "$f" '{($f): map(.name)}' <<<"${failed[$f]}"; done | jq -cs add)
    if [ -z "$PUSHMOVED" ] && [ ${#failures[@]} != 0 ] && ! PUSHRED=1 PUSHNAMES=$x mainredbatch "$c" "$sha" "${failures[@]}"; then
      why+="; could not record one or more failed files for the main-fix card"
    fi
    [ -n "$SLOT_HOME" ] || slot_free
    if [ ${#recovered[@]} != 0 ]; then
      PUSHFLAKY=$(flakypush "$sha" '' 'run before the push' "${recovered[@]}") || echo "conveyor: could not finish recording flaky files for $sha" >&2
      [ ${#bad[@]} != 0 ] || pushshut pushclosing false
    fi
  fi
  if [ ${#bad[@]} = 0 ] && [ -n "$batch" ]; then
    if [ ${#fs[@]} = 0 ]; then pushupdate tests
    elif [ ${#retry[@]} != 0 ]; then
      local completed
      completed=$(printf '%s\n' "${fs[@]}")
      pushprog "$completed" "$completed" '' ''
    fi
    CONVEYOR_CHECKS_BASE=$base postreport "$base" "$base" "$sha" "$wt" "$wt.testlog" pushtest "$rows" || rc=$?
    rm -rf "$wt.checks" "$wt.lint"
  fi
  if [ ${#bad[@]} != 0 ]; then
    if [ -n "$resultkey" ] &&
      printf '%s\n' "${fs[@]}" | jq -Rnc --arg sha "$sha" --arg key "$resultkey" --argjson prior "$carried" '
        [inputs] as $chosen | $ARGS.positional as $failed |
        {$sha, $key, $chosen, $failed, passed:($prior + ($chosen - $failed))}' --args "${bad[@]}" > "$failedrun.tmp" &&
      mv -f "$failedrun.tmp" "$failedrun"; then :
    else
      echo "conveyor: cannot save the failed push results in $failedrun" >&2
      rm -f "$failedrun.tmp" "$failedrun"
    fi
  fi
  pushwt "$wt"; pushwt "$wt.at"
  [ -z "$PUSHMOVED" ] || return 3
  if [ "$rc" = 1 ]; then
    record "$c" "$n" push fail "$(jq -cn --arg s "$sha" --argjson t $((SECONDS - took)) \
      --arg r "$PUSHBATCHFAIL${POSTFAIL[*]}" --arg f "batch ${POSTFAIL[0]}" \
      --arg owed "$owed" '{sha: $s, reason: $r, sec: $t, kind: "check", check: $f, failedChecks: ($ARGS.positional | map("batch " + .))}
        + if $owed != "" then {batchChecks:true} else {} end' --args "${POSTFAIL[@]}")"
    return 1
  elif [ "$rc" -ge 2 ]; then
    why="could not run or record the batch checks on $sha (exit $rc)"
    pushreadfail
    return 1
  fi
  [ ${#bad[@]} != 0 ] || {
    PUSHPASS=$(printf '%s\n' "${fs[@]}" | jq -Rnc --argjson prior "$carried" '$prior + [inputs | select(length > 0)]') &&
      { printf '%s\n' "$pass" && jq -c --argjson flaky "${PUSHFLAKY:-null}" '{passed:., $flaky}' <<<"$PUSHPASS"; } > "$tested" ||
      { why="cannot save the push checks in $tested"; pushreadfail; return 1; }
    return 0
  }
  # Its excerpt is the failed files' output in the run's log (failexcerpt()), which the Foreman's push blocked wake and
  # status show, as for a failed pre-push hook. Bug: the record had none, so they showed no output of the failure.
  x=$(failexcerpt "$(tail -n "+$((start + 1))" "$wt.log" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r')" \
    "$(jq -cn --args '{all: $ARGS.positional}' "${fs[@]}" | jq -c --args '. + {failed: $ARGS.positional}' "${bad[@]}")") || x=''
  record "$c" "$n" push fail "$(jq -cn --arg s "$sha" --argjson t $((SECONDS - took)) --arg f "${bad[0]}" --arg x "$x" \
    --arg r "$PUSHRAN ${#bad[@]} test file(s) $what: $why. Main must move before the next try, and no fix card for a failed file can be running. A batch also waits for its fix cards to close or land. A landing that changes a failed test file or a linked file clears a blocked card's hold" \
    --arg owed "$owed" '{sha: $s, reason: $r, sec: $t, kind: "check", check: ($f | .[0:100]), failedChecks: $ARGS.positional}
      + (if $owed != "" then {batchChecks:true} else {} end)
      + (if $x == "" then {} else {excerpt: $x} end)' --args "${bad[@]}")" \
    && rm -f "$PUSHOPEN"
  return 1
}
# Whether the run before a push (pushtests()) runs: always while the rule Push after a combined test run is on
# (pushbatch(), lib/push.sh); else the control record's pushCheck (`control push-check on|off`) when it sets one, else
# the pack's push.check; on when neither gives a value (no record or pack read, or no push.check).
pushcheck() {
  local v
  ! pushbatch || return 0
  v=$(ctl 2>/dev/null | jq -r '.pushCheck | booleans' 2>/dev/null)
  [ -n "$v" ] || packget push.check v 2>/dev/null || v=true
  [ "$v" != false ]
}
# A worktree of the run before the push (pushtests()), or of a run alone on main's history (blamed(), lib/redfix.sh), with main's dependency links, made anew at <commit>; with no
# commit, removed.
pushwt() { # <worktree> [<commit>]
  git worktree remove --force "$1" 2>/dev/null; rm -rf "$1" "$1.testlog" "$1.firstlog" "$1.failat" "$1.rerun" "$1.cases.test" "$1.cases.testlog" "$1.file" "$1.deps" "$1.gitconfig" "$1.test"; git worktree prune 2>/dev/null
  [ -n "${2:-}" ] || return 0
  git worktree add -q --detach "$1" "$2" > /dev/null 2>&1 && deps "$1" > /dev/null && mkdir -p "$1.testlog"
}
# One test file run alone in <worktree> (pushtests(), hookalone()), on the slot it holds, its output added to
# <worktree>.log, with what a card's test run gives a test command (testonce(), lib/testrun.sh): the slots, its log
# folder, the load factor (CONVEYOR_LOAD_FACTOR: loadfactor()) and CONVEYOR_TEST_TIME, which a test.fileCommand the
# Board's Record CPU time wrapped calls (cputwrap()). When it fails, <worktree>.failat says why, a line each: `it
# failed at <place>` for each place its output's stack traces say it failed (failat(), lib/failat.sh), or, when it ran
# past its time limit, that limit with the load factor it was scaled by. <run>, <of> and <commit> are those of a run of
# the landing search (pushupdate()), in <worktree>.at: it tells the command to skip tracing, and does not start when main
# has dealt with the file (pushmoved()). <list> names the cases to run (CONVEYOR_TEST_RERUN), and <factor>
# is a load factor to use in place of the one of now. A file that could not be started is logged as the runner logs one
# (TESTRUN host: hostonly(), lib/testlist.sh), so voidrun() does not read it as a failed test.
pushfile() { # <worktree> <test file> [<run>] [<list>] [<factor>] [<of> <commit>]
  local cmd n=0 rc f s host=$1.testlog/push-host
  rm -f "$1.failat"
  cmd=$(mapone "$1" "$2" '') || { printf 'TESTRUN host\t%s\tno command runs this one file\n' "$2" >> "$host"; return 1; }
  [ ! -f "$1.log" ] || n=$(wc -l < "$1.log") || n=0
  # Its time limit is testTimeout times the load factor (LOADSCALE, lib/testrun.sh), which a timeout's line names.
  f=${5:-$(loadfactor)}; s=$(awk -v n="${TEST_TIMEOUT:-3600}" -v f="$f" "$LOADSCALE")
  { echo "== $2"; (
      local home
      [ -z "${4:-}" ] || export CONVEYOR_TEST_RERUN=$4
      home=$(mktemp -d /tmp/conveyor-home.XXXXXXXX) || { printf 'TESTRUN host\t%s\tits home folder could not be made\n' "$2" >> "$host"; exit 1; }
      trap 'rm -rf "$home"' EXIT
      cd "$1" && unset CONVEYOR_STDB_SOCK && { [ -n "$SLOT_HOME" ] || slot_mine; } && testhome "$home" \
        || { printf 'TESTRUN host\t%s\tits worktree, test slot or home folder could not be set up\n' "$2" >> "$host"; exit 1; }
      export CONVEYOR_TEST_SLOTS=$HERE/lib/slots.sh CONVEYOR_TEST_LOG=$1.testlog CONVEYOR_TEST_TIME=$CODE/tools/testtime.sh \
        CONVEYOR_LOAD_FACTOR=$f CONVEYOR_TEST_NOTRACE=${3:+1}
      [ -n "${3:-}" ] || { timeout --kill-after=30 "$s" bash -c "$cmd" < /dev/null 8>&-; exit; }
      # A landing holds the records' lock to its end, so none can end between the look at main and the start of the run.
      ( recordslock || { printf 'TESTRUN host\t%s\tthe lock of the card records could not be had\n' "$2" >> "$host"; exit 1; }
        ! pushmoved "$2" "$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}")" \
          || { printf 'TESTRUN host\t%s\tmain has dealt with its failure\n' "$2" >> "$host"; exit 1; }
        # Not before the lock is had: the wait for a landing is no time of the run.
        pushupdate search "$2" "$3" "$6" "$7"
        timeout --kill-after=30 "$s" bash -c "$cmd" < /dev/null 8>&- 9>&- &
        exec 9>&-
        wait $! ) 9>>"$STATE"
    ); } >> "$1.log" 2>&1
  rc=$?
  if [ $rc = 124 ]; then
    echo "it ran past its time limit, $s s (testTimeout's ${TEST_TIMEOUT:-3600} s times the load factor $f), and was stopped there" > "$1.failat"
    echo "conveyor: $2 timed out: $(cat "$1.failat")" >> "$1.log"
  elif [ $rc != 0 ]; then tail -n "+$((n + 2))" "$1.log" 2>/dev/null | failat "$1" | sed 's/^/it failed at /' > "$1.failat"; fi
  return $rc
}
# The test files <file>... run through fileeach() side or, for a traced serial run, one (lib/fileeach.sh):
# each file in its own process, on a test
# slot of its own (the slot the run holds, then slots of the pool as they come free), with the pack's <test.fileCommand>
# and what pushfile() gives one file: its time limit too, testTimeout times the load factor. Their output is added to
# <worktree>.log, in the files' order. Each file with no `-- ok` line is added to the caller's bad for a retry.
# While they run, and at their end, the
# push record names the files done, failed and running (pushprog()).
pushside() { # <worktree> <test.fileCommand> <file>...
  local w=$1 fc=$2 f s lf l=$1.testlog/files wp me=$BASHPID push_load_live ended; shift 2
  push_load_live=$(loadlive)
  lf=$(loadfactor); s=$(awk -v n="${TEST_TIMEOUT:-3600}" -v f="$lf" "$LOADSCALE")
  mkdir -p "$w.testlog/factor" && echo "$lf" > "$w.testlog/factor/0" # for pushsidelimits()
  # While the files run, the push record names those whose end line the run's log has, and as running those with only
  # the `== <file>` line of their start (pushprog()), each second.
  # sleep: the run's log has no event to wait on, and the watcher is ended as the run ends. It holds none of the
  # push's descriptors above 2 save BASH_XTRACEFD (closefds(), lib/slots.sh: the test slot's lock above all), and it ends of itself once the
  # push's shell is gone: a push killed with SIGKILL never ends it, and it must not hold the slot until a person does.
  ( closefds; while kill -0 "$me" 2>/dev/null && sleep 1; do
      ended=$(sed -nE 's/^-- (ok|FAIL|timeout) //p' "$l" 2>/dev/null)
      pushprog "$(printf '%s\n' "$@")" "$ended" "$(sed -nE 's/^-- (FAIL|timeout) //p' "$l" 2>/dev/null)" \
        "$(sed -n 's/^== //p' "$l" 2>/dev/null | grep -vxF -f <(printf '%s\n' "$ended"))"
    done ) & wp=$!
  # fileeach()'s own limit of a file is the number its FILELIMIT program prints: here testTimeout, for every file. It
  # never grows (CONVEYOR_LOAD_LIVE empty: fe_grow(), lib/fileeach.sh), as pushfile()'s run of one file and the line
  # below that names the limit ($s) keep it.
  ( cd "$w" && unset CONVEYOR_STDB_SOCK && { [ -n "$SLOT_HOME" ] || slot_mine; } && export CONVEYOR_TEST_SLOTS=$HERE/lib/slots.sh CONVEYOR_TEST_LOG=$w.testlog \
      CONVEYOR_DEPS_DIR=${trace:+$w.deps} CONVEYOR_DEPS_LIB=$trace \
      CONVEYOR_TEST_TIME=$CODE/tools/testtime.sh CONVEYOR_LOAD_LIVE='' CONVEYOR_LOAD_FACTOR=$lf CONVEYOR_TEST_NOTRACE='' CONVEYOR_TEST_FAILFAST='' \
    && fileeach "$how" "$fc" \
      "BEGIN { print ${TEST_TIMEOUT:-3600}; exit }" "$LOADSCALE" "$l" "$@" < /dev/null 8>&- ) >> "$w.log" 2>&1
  kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null
  for f; do
    ! grep -qxF -- "-- ok $f" "$l" 2>/dev/null || continue
    bad+=("$f")
  done
  pushprog "$(printf '%s\n' "$@")" "$(printf '%s\n' "$@")" "$(printf '%s\n' "${bad[@]}")" ''
}
# In $PUSHING, files holds checked and total during cache checks. For tests it holds the skipped count
# and the lists chosen, done, failed and running, with none running while the run waits for a test slot. Chosen
# follows run order. Done and failed follow completion
# order until pushside() writes them in run order at the end. Retry and search take the previous
# failures as their chosen files. Search keeps the repeat failures. Only an active file has a start.
# links: of each file that failed, the files linked to it (testlinked(), read once a file), as the Foreman's wake for a
# slow push names the later commits that change one (slowpush(), pylib/snapshot/healthrun.py).
# A run of the search has its number (run), the most runs the search can need (of) and its commit, and started is its own.
# Between two runs, also of two files, and while one waits for the records lock (pushfile()), commit and started are
# absent, and run counts the runs done. run and of stay until the search of the last file ends.
# Only update this push's record. An idle merge has none of its own.
pushprog() { # <chosen, a line each> <done, a line each> <failed, a line each> <running, a line each>
  pushupdate tests "$@"
}
pushupdate() { # <stage> [<checked> <total> | <chosen> <done> <failed> <running> | <file> [<run> <of> <commit>] | "" <result>]
  local t=$PUSHING.$BASHPID # this shell's own: the watcher's write never meets the run's
  local f at had links='{}'
  [ "$(jq -r '.pid' "$PUSHING" 2>/dev/null)" = "${pproc:-$BASHPID}" ] || return 0
  if [ "$1" = tests ] && [ -n "${4:-}" ]; then
    at=$(jq -r '.sha' "$PUSHING") had=$(jq -r '.files.links // {} | keys[]' "$PUSHING")
    while IFS= read -r f; do
      ! grep -qxF -- "$f" <<<"$had" || continue
      links=$(jq -c --arg f "$f" --arg p "$(testlinked "$f" "$at" < /dev/null)" '.[$f] = ($p | split("\n") | map(select(. != "")))' <<<"$links")
    done <<<"$4"
  fi
  jq -c --arg stage "$1" --arg c "${2:-}" --arg d "${3:-}" --arg f "${4:-}" --arg r "${5:-}" --arg at "${5:-}" --argjson links "$links" --argjson skipped "${skipped:-0}" --arg resume "${resume:-}" '
    def l: split("\n") | map(select(. != ""));
    (.stage != $stage) as $new |
    if $new then .since = (now | todate) | .stage = $stage else . end |
    if $stage == "retry" or $stage == "search" then
      .files |= (
        if $new then {chosen: .failed, done: [], failed: (if $stage == "search" then .failed else [] end), links: (.links // {})} else . end |
        if $c != "" then .now = $c | .started = (now | todate)
          | if $at != "" then .run = ($d | tonumber) | .of = ($f | tonumber) | .commit = $at
            elif $stage == "search" then del(.started, .commit) else . end
        else .done += [.now] | if $d == "failed" then .failed += [.now] else . end | del(.now, .started, .commit)
          | if (.done | length) < (.chosen | length) then . else del(.run, .of) end end)
    elif $c == "" and $skipped == 0 then del(.files)
    elif $stage == "checking" then .files = {checked: ($c | tonumber), total: ($d | tonumber)}
    else .files = {chosen: ($c | l), done: ($d | l), failed: ($f | l), running: ($r | l), skipped: $skipped, links: ((.files.links // {}) + $links)} end |
    if $resume != "" then .files.resume = $resume else . end' "$PUSHING" > "$t" &&
    mv -f "$t" "$PUSHING" || { echo "conveyor: could not update $PUSHING for $1" >&2; rm -f "$t"; }
}
# Runs <command> with the lock that push-stop (commands/push-stop.sh) holds from its read of the push record to the end
# of its work. The push writes the stage hook and closing under it, so push-stop ends the push before `git push` starts
# or its result is written, or finds that it may not. `pushshut :` waits for a push-stop under way.
pushshut() { # <command> [<argument>...]
  local gate rc
  { exec {gate}>>"$PUSHED.gate"; } 2>/dev/null && flock "$gate" || { echo "conveyor: the lock $PUSHED.gate could not be taken" >&2; return 1; }
  "$@"; rc=$?
  exec {gate}>&-
  return "$rc"
}
# closing in the push record: the push files issues or fix cards, or writes its result, and push-stop does not end it
# part way. The next stage (pushing()) clears it.
pushclosing() { # <true | false>
  local t=$PUSHING.$BASHPID
  [ "$(jq -r '.pid' "$PUSHING" 2>/dev/null)" = "${pproc:-$BASHPID}" ] || return 0
  jq -c --argjson on "$1" '.closing = $on' "$PUSHING" > "$t" && mv -f "$t" "$PUSHING" \
    || { echo "conveyor: could not write closing in $PUSHING" >&2; rm -f "$t"; return 1; }
}
# The test files a failed pre-push hook names as failing (hookalone()), one a line: each test file of <commit>
# (testtracked(), lib/issues.sh) that a line of the hook's output names, whole or after a /, on a line that says it
# failed (FAIL, failed, ✖ or "not ok"). None when the hook says a check FAILED (its words "FAILED <name>", the check a
# push line names) that is not one of those files (a pytest node id, file::case, is its file): the hook failed for
# more than these files, so running them alone cannot clear it. A name in brackets is a check too ("FAILED
# (fast-checks)"), but not a count, which holds "=", as Python's unittest ends a failed run ("FAILED (failures=1)").
hookfiles() { # <commit> <the hook's output>
  local fs
  fs=$(testtracked "$MAIN" "$1") && [ -n "$fs" ] || return 0
  printf '%s' "$2" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | jq -rRs --arg fs "$fs" '
    def esc: gsub("(?<c>[][.+*?()|{}^$\\\\])"; "\\\(.c)");
    split("\n") as $o | [$fs | split("\n")[] | select(. != "")] as $fs
    # Each failure line takes the longest paths first, and the text of a path it names is then no other path: the
    # end of lib/a.test.sh is not the file a.test.sh too.
    | [$o[] | select(test("FAIL|failed|✖|not ok")) as $l
        | reduce ($fs | sort_by(-length) | .[]) as $f ({l: $l, hit: []};
            ("(?<a>^|[^A-Za-z0-9_.-])" + ($f | esc) + "(?<b>$|[^A-Za-z0-9_/-])") as $re
            | if .l | test($re) then .hit += [$f] | .l |= gsub($re; "\(.a)\u0000\(.b)") else . end) | .hit[]] | unique as $hit
    | [$o | join("\n") | scan("(?:^|[^A-Za-z0-9_])FAILED:?[ \t]+(\\([^()=\\n]+\\)|[^\\s(]\\S*)") | .[0] | sub("^\\((?<n>.*)\\)$"; "\(.n)") | sub("::.*$"; "") | sub("[:,.]$"; "")] as $checks
    | if $hit != [] and all($checks[]; . as $c | any($hit[]; . == $c or ($c | endswith("/" + .)))) then $hit[] else empty end'
}
# The excerpt of a failed pre-push hook's output that a push block shows (pushone(), lib/push.sh), colour codes out:
# the output of each file the hook's runner ended failed (`-- FAIL <file>` or `-- timeout <file>`), read from under its
# `== <file>` line as a card's Test step reads a failed file's (failout(), lib/failat.sh: its last 30 lines, at most
# 1500 characters), each after its `== <file>` line; so files that passed after it are not in it. When no failed file
# has such lines (a hook whose runner prints no `== <file>` lines), the end of the whole output: its last 40 lines.
# Either way, at most its last 2000 characters; nothing for an output with none.
hookexcerpt() { # <the hook's output>
  local o j
  o=$(printf '%s\n' "$1" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r')
  j=$(jq -cRn '[inputs] as $l | {all: ([$l[] | capture("^== (?<f>.*\\S)\\s*$").f] | unique),
    failed: ([$l[] | capture("^-- (FAIL|timeout) (?<f>.*\\S)\\s*$").f] | unique)}' <<<"$o") || j='{"all":[],"failed":[]}'
  failexcerpt "$o" "$j"
}
# The excerpt of <output> (colour codes out) that a push block shows for its failed test files: {all, failed} names
# the files the output has a `== <file>` line of and those that failed. As hookexcerpt() says: each failed file's
# output under its `== <file>` line (failout()), else the output's last 40 lines; its last 2000 characters at most.
# The run before a push (pushtests()) gives its own log's, its failed files known.
failexcerpt() { # <output> <{all, failed} json>
  local x=''
  if [ "$(jq '.failed | length' <<<"$2")" != 0 ]; then
    x=$(failout <(printf '%s\n' "$1") "$(jq -c '{files: [.failed[] | {file: ., cases: []}]}' <<<"$2")" "$(jq -c '{files: .all}' <<<"$2")" 2>/dev/null \
      | jq -r '[.files[] | select(.output) | "== \(.file)\n\(.output)"] | join("\n")' 2>/dev/null) || x=''
  fi
  [ -n "$x" ] || x=$(tail -n 40 <<<"$1")
  jq -rRs 'sub("\\s+$"; "") | .[-2000:]' <<<"$x"
}
# Did a failed pre-push hook end at its own time budget, with no check failed on its own (pushone(), lib/push.sh)?
# Yes when its output has an over-budget line (`<name>: over budget: killed at <n>s`), or the hook exited 124 (its
# timeout exit, hookcode() of <trace2 event file>), and each check the output names failed (`FAILED <name>` or
# `RED <name>`, not a count such as `FAILED (failures=1)`) is the one named on the last line with text before that
# over-budget line (else before the output's end): the check the kill stopped, which some hooks print as failed. A
# second check named failed failed on its own: no.
hooktimedout() { # <trace2 event file> <the hook's output>
  local c
  c=$(hookcode "$1") || c=''
  printf '%s' "$2" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | jq -Rse --arg c "$c" "$HOOKKILLJQ"'
    split("\n") as $o
    | (($o | overat) != null or $c == "124") and (($o | killed) as $x | all($o[] | names[]; . == $x))' >/dev/null 2>&1
}
# jq definitions on a hook's output (hooktimedout(), hookcheck()): names, the checks a line names failed; overat, of
# the output's lines, the index of the over-budget line, or null; killed, the check the kill stopped (the last name on
# the last line with text before that line, else before the output's end).
HOOKKILLJQ='def names: [scan("(?:^|[^A-Za-z0-9_])(?:FAILED|RED):?[ \t]+(\\S+)")[0] | select(test("=") | not)];
  def overat: [to_entries[] | select(.value | test("(^|: )over budget: killed at [0-9]+s")) | .key] | first;
  def killed: . as $o | overat as $b | $o[:($b // ($o | length))] | map(select(test("\\S"))) | last // "" | names | last;'
# The check a failed pre-push hook names, for pushone()'s push line and its fix card (pushred(), lib/mainred.sh): the
# last `FAILED <name>` of the end of <the hook's output>, but the check its time budget killed when it ended at that
# budget (killed, as hooktimedout() reads it): that one did not fail on its own. Else the pre-push hook. Bug: when a
# check failed on its own and the budget then killed another, the killed one got the fix card. The name is whole: a
# record that shows it cuts it to 100 characters, and pushred() keeps the whole one, to tell two long paths apart.
hookcheck() { # <trace2 event file> <the hook's output>
  local c
  c=$(hookcode "$1") || c=''
  tail -c 20000 <<<"$2" | tr -d '\000' | jq -Rrs --arg c "$c" "$HOOKKILLJQ"'split("\n") as $o
    | (if ($o | overat) != null or $c == "124" then $o | killed else null end) as $k
    | [scan("(?:^|[^A-Za-z0-9_])FAILED:?[ \t]+(\\S+)")[0] | select(. != $k)] | last // "the pre-push hook"'
}
# Why a push that git ended with <exit> failed, for pushone() (lib/push.sh; docs/cards.md, Push), in its a and tmo:
# check when the pre-push hook exited non-zero, not for git push's own time limit (124, or 137 for its kill); else
# transport. A hook that ended at its own time budget with no check failed on its own (hooktimedout()) gave no
# check's result: transport, with tmo true (the push line's timedOut), so it names no check, gets no fix card and is
# tried again after the pack's pushRetry time.
# shellcheck disable=SC2034 # tmo is pushone()'s, read there
pushkind() { # <exit> <trace2 event file> <the hook's output>
  a=transport tmo=false
  [ "$1" = 124 ] || [ "$1" = 137 ] || ! hookfailed "$2" || a=check
  [ $a != check ] || ! hooktimedout "$2" "$3" || { a=transport; tmo=true; }
}
# Each test file a failed pre-push hook names (hookfiles()) run again alone, once, on <commit>, as the run before the
# push runs one (pushfile(); in a worktree of the commit, $CARDS/pushhook, its output in $CARDS/pushhook.log, on one
# test slot). The push record names them as failed, then at stage retry as they run (pushupdate()). Prints the files,
# one a line, when every one passed alone. Fails when the hook names none (printing nothing), and when a file failed
# alone too or the worktree or the slots could not be had (printing why).
hookalone() { # <commit> <the hook's output>
  local wt=$CARDS/pushhook fs=() f bad=()
  mapfile -t fs < <(hookfiles "$1" "$2" | grep -vxF -f <(printf '%s\n' "${skipheld:-}")) # skipheld: pushone()'s, which do not run
  [ ${#fs[@]} != 0 ] || return 1
  f=$(printf '%s\n' "${fs[@]}")
  pushprog "$f" "$f" "$f" ''
  rm -f "$wt.log"
  pushwt "$wt" "$1" && slot_pool || { pushwt "$wt"; echo "the test files the pre-push hook named could not be run alone: their worktree or the test slots could not be had"; return 1; }
  echo "conveyor: the pre-push hook of ${1:0:12} failed naming ${#fs[@]} test file(s); each runs alone, once" >&2
  [ -n "$SLOT_HOME" ] || until slot_try || slot_wait; do :; done
  for f in "${fs[@]}"; do
    pushupdate retry "$f"
    if pushfile "$wt" "$f"; then pushupdate retry '' passed
    else
      bad+=("$f")
      pushupdate retry '' failed
    fi
  done
  [ -n "$SLOT_HOME" ] || slot_free
  pushwt "$wt"
  [ ${#bad[@]} = 0 ] || { echo "the pre-push hook named $(printf '%s, ' "${bad[@]}" | sed 's/, $//'), which fails alone too (its output: $wt.log)"; return 1; }
  printf '%s\n' "${fs[@]}"
}
