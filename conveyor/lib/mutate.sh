# SPDX-License-Identifier: Apache-2.0
# Mutation checks of test files (README.md, Mutation checks): does a test file fail when the code it tests is changed?
# `conveyor.sh mutate <test file>` checks one file now; the loop's idle job (mutnext(), started by `serve`) checks the
# files of its queue one after another while the machine is idle. A card's own steps run one only under the rule
# Mutation checks (rules.mutwhen test or both: mutgate(), the card's Test step; build or both: mutsession(), after
# each build session, review fix and test fix).
# One check: the source files the test file covers (mutsources()), up to MUTMAX mutants of them, one line each
# (jq/mutants.jq), picked at random with a seed it records (mutsample()), each applied in a worktree of main's commit
# ($CARDS/mutate/<id>, removed when the check stops or ends) and the test file run alone there through the pack's
# test.fileCommand on a test slot (mutone()): killed (a named test case of the file failed), survived (it passed) or no
# result (it timed out, failed with no named case of the file, could not run, or gave no evidence). The file is first run with no mutant: a file that fails so says nothing of its mutants, and the check
# ends failed. A source of a kind the rules do not read (not shell, JavaScript or TypeScript) is not mutated.
# A mutant starts only when no card of this project is in its build or test step, no test run of any project on the
# machine asks for a test slot or holds one (mutheld()); a mutant that runs is stopped at once when a card of any project asks for a test slot. The check then stops, and resumes from its next mutant later, on the
# commit it began on. One check runs at a time ($MUTS/lock).
# Each check's record, in $MUTS/<id>.json: {id, action: "mutate", file, project, at (its start), sha (main's commit it
# checks), seed, state (running, stopped, done or failed), pid (while it runs), reason (stopped or failed: why), base
# (the run with no mutant: pass, fail or null before it), next (the index of the next mutant to run), mutants (each
# {source, line, kind, before, after}), tried, killed, survived (each mutant that survived, as mutants has it),
# noresult, notMutated (the sources of a kind the rules do not read), blobs (the test file's and its sources' blobs at
# sha: the queue checks the file again when one of them changes on main), automatic (needs rules.mutidle), end}.
. "${BASH_SOURCE[0]%/*}/excerpts.sh" || return 1 # diffhunks() and HUNKSJQ, for mutgate() and mutsample()
MUTMAX=20
MUTSH='\.(sh|bash)$'
MUTJS='\.(js|mjs|cjs|jsx|ts|tsx|mts|cts)$'
mutkind() { # <path>: sh or js; 1 for a kind the rules do not read
  if [[ $1 =~ $MUTSH ]]; then echo sh
  elif [[ $1 =~ $MUTJS ]]; then echo js
  else return 1; fi
}
MUTNAMES='def istest: split("/")[-1] | test("\\.(test|spec)\\.");
  def stem: split("/")[-1] | sub("\\.(test|spec)\\..*$"; "");'
# The source files <test file> covers, in <worktree>, one a line: each tracked file it imports (JavaScript or
# TypeScript: from, import or require of a path that starts with ./ or ../, with or without its extension or
# /index) or sources (shell: `. <path>` or `source <path>`; a path that starts with a variable or a $( ) is read from
# after it, beside the test file, from the top, or as the one tracked file whose path ends so). None of those: the
# tracked files whose name is the test file's up to .test. or .spec. Never a test file.
mutsources() { # <worktree> <test file>
  local k
  k=$(mutkind "$2") || k=''
  jq -rn --rawfile src "$1/$2" --arg t "$2" --arg k "$k" --rawfile ls <(git -C "$1" -c core.quotePath=false ls-files) '
    ($ls | split("\n") | map(select(. != ""))) as $all | ($all | map({key: ., value: true}) | from_entries) as $has
    | def norm: split("/") | reduce .[] as $p ([]; if $p == "" or $p == "." then . elif $p == ".." then .[:-1] else . + [$p] end) | join("/");
      def rel($p): ($t | split("/") | .[:-1] | join("/")) as $d | (if $d == "" then $p else $d + "/" + $p end) | norm;
      '"$MUTNAMES"'
    [ if $k == "js" then
        $src | scan("(?:\\bfrom\\s*|\\brequire\\s*\\(\\s*|\\bimport\\s*\\(\\s*|\\bimport\\s+)[\"\\x27\\x60](\\.{1,2}/[^\"\\x27\\x60]+)[\"\\x27\\x60]")[0] | rel(.) as $b
        | first(($b, $b + (".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts"), $b + "/index" + (".js", ".mjs", ".ts", ".tsx", ".jsx")) | select($has[.]))
      elif $k == "sh" then
        $src | split("\n")[] | capture("^\\s*(\\.|source)\\s+(?<p>.+)$").p | sub("\\s*(\\|\\||&&|;|\\s#).*$"; "") | gsub("[\"\\x27]"; "")
        | if test("\\$") then sub("^.*(\\)|\\}|\\$[A-Za-z_][A-Za-z0-9_]*)/"; "") | select(test("\\$") | not) | . as $r
            | first((rel($r), ($r | norm)) | select($has[.])) // ([$all[] | select(endswith("/" + $r))] | if length == 1 then .[0] else empty end)
          else first((rel(.), norm) | select($has[.])) end
      else empty end ] | map(select(istest | not)) | unique
    | if . != [] then . else ($t | stem) as $s | [$all[] | select((istest | not) and (split("/")[-1] | startswith($s + ".")))] end
    | .[]'
}
# The check's mutants, as its record keeps them: those of each source <worktree> has (jq/mutants.jq), up to MUTMAX
# picked at random from <seed> (a Fisher-Yates shuffle cut short, on the Park-Miller generator, so a seed picks the
# same mutants on any machine). When MUT_HUNKS names a file of changed line ranges (diffhunks 0, lib/excerpts.sh),
# candidates on those lines are sampled first and any remaining slots up to MUTMAX are filled from unchanged lines
# without duplicates. Sets MUT_LIST (a JSON list) and MUT_NOT (the sources not mutated, a JSON list).
mutsample() { # <worktree> <seed> <source>...
  local wt=$1 s=$2 f k all='' not=() p h=${MUT_HUNKS:-/dev/null}
  shift 2
  jqran p mutants.jq || return 1 # the file at the loop's commit (jqran(), lib/paths.sh), not the checkout's, which a landing moves on
  for f in "$@"; do
    if k=$(mutkind "$f"); then all+=$(jq -Rnc --arg kind "$k" "$p" < "$wt/$f" | jq -c --arg s "$f" '{source: $s} + .')$'\n' || return 1
    else not+=("$f"); fi
  done
  MUT_NOT=$(jq -cn '$ARGS.positional' --args "${not[@]}")
  MUT_LIST=$(printf '%s' "$all" | jq -cs --argjson s "$s" --argjson n "$MUTMAX" --rawfile hunks "$h" "$HUNKSJQ"'
    def pick($k; $seed):
      reduce range(0; [$k, length] | min) as $i ({a: ., x: $seed};
        .x = (.x * 16807) % 2147483647 | ($i + (.x % ((.a | length) - $i))) as $j | .a[$i] as $t | .a[$i] = .a[$j] | .a[$j] = $t)
      | {got: .a[:$k], x: .x};
    ($hunks | hunks | reduce .[] as $r ({}; .[$r.file] += [{from: $r.from, to: $r.to}])) as $hf
    | reduce .[] as $m ({c: [], r: []};
        if any(($hf[$m.source] // [])[]; .from <= $m.line and $m.line <= .to) then .c += [$m] else .r += [$m] end)
    | (.c | pick($n; $s)) as $p
    | $p.got + (.r | pick($n - ($p.got | length); $p.x)).got')
}
# Why no mutant may start now, printed, and 0; 1 when one may. [steps]: the steps of a card that hold it back (build
# and test; with test alone, a mutant that runs is stopped only by a card that asks for a slot). A card's step is its live record's ($CARDS/<card>.live). A test run of any project on the machine, which
# shares the test slots, holds it back too while it asks for a slot or holds one (slot_ask(), lib/slots.sh).
mutheld() { # [steps, as an extended pattern: build|test]
  local f s
  for f in "$CARDS"/*.live; do
    [ -e "$f" ] && s=$(jq -r '.step | strings' "$f" 2>/dev/null) || continue
    [[ $s =~ ^(${1:-build|test})$ ]] || continue
    f=${f##*/}; echo "card ${f%.live} is in its $s step"; return 0
  done
  [ -n "${SLOT_DIR:-}" ] || slot_pool > /dev/null 2>&1 || :
  if [ -n "${SLOT_DIR:-}" ] && s=$(slot_asked); then echo "$s test run(s) on this machine ask for a test slot or hold one"; return 0; fi
  return 1
}
# The test file <file> run alone in <worktree> as it is now, on a test slot, as `testaction run` runs one (tests());
# MUT_RES is killed (non-zero completed run, not exit 124/126/127, a signal or TESTRUN cannotrun, where testfails()
# reports a non-empty named failed case for <file>), survived (exit 0 completed run), noresult (any other error,
# timeout, file-only or other-file failure, or missing evidence) or stopped: a card asked for a slot while it ran
# (MUT_WHY says which), and it was ended at once, with every process it started, so the slot is free for the card. Its
# list names every other test file of the worktree (those mutfile() takes) as passed, so no test the mutant's change
# selects runs beside it, and only <file> can kill it. The run makes no ask (MUT_RUN, tests()), so it does not hold back
# itself or another project's check. A card's own check (MUT_CARD: mutgate()) runs as the card's test runs do: with its
# ask, and never stopped (no mutheld()). The run's wait for a slot is added to TEST_SLOTS, and when it was to
# TEST_SLOTSAT (tests() adds them in its subshell, which this shell does not see), so the card's Test step counts it as
# a wait (mutstep()).
mutone() { # <worktree> <file>
  local wt=$1 f=$2 tp x s w a ls=() tf; local -A pt=()
  MUT_WHY=''
  ! haspatterns || while IFS= read -r x; do [ -z "$x" ] || pt[$x]=1; done < <(git -C "$wt" -c core.quotePath=false ls-files | testpaths 2>/dev/null)
  { printf 'fail\t%s\n' "$f" && git -C "$wt" -c core.quotePath=false ls-files \
      | while IFS= read -r x; do [[ $x != "$f" ]] && [[ ${x##*/} =~ \.(test|spec)\. || -n ${pt[$x]:-} ]] || continue; printf 'pass\t%s\n' "$x"; done; } > "$wt.rerun" \
    && rm -rf "$wt.res" "$wt.test" "$wt.testlog" || { MUT_RES=noresult; return; }
  # shellcheck disable=SC2034 # MUT_RUN is read by tests() in lib/testrun.sh
  ( w=${TEST_SLOTS:-0} a=${#TEST_SLOTSAT}; [ -n "${MUT_CARD:-}" ] || MUT_RUN=1; tests "$wt" test.fileCommand alone; x=$?; printf '%s\t%s\t%s\t%s\n' "$((${TEST_SLOTS:-0} - w))" "$x" "$TEST_RUN" "${TEST_SLOTSAT:a}" > "$wt.res" ) & tp=$!
  while [ -z "${MUT_CARD:-}" ] && kill -0 "$tp" 2>/dev/null; do
    if MUT_WHY=$(mutheld test); then taend "$tp"; wait "$tp" 2>/dev/null; MUT_RES=stopped; return; fi
    sleep 0.2
  done
  wait "$tp"; w='' x='' s='' a=''
  IFS=$'\t' read -r w x s a < "$wt.res" 2>/dev/null; [[ ! $w =~ ^[0-9]+$ ]] || TEST_SLOTS=$((${TEST_SLOTS:-0} + w))
  [[ ! $a =~ ^([0-9]+:[0-9]+\ )+$ ]] || TEST_SLOTSAT+=$a
  MUT_RES=noresult
  [[ $s =~ ^[0-9]+$ ]] && [[ $x =~ ^[0-9]+$ ]] || return 0
  if [ "$x" = 0 ]; then MUT_RES=survived; return 0; fi
  [ "$x" != 124 ] && [ "$x" != 126 ] && [ "$x" != 127 ] && [ "$x" -le 128 ] || return 0
  [ -f "$wt.test" ] || return 0
  mapfile -t ls < <(testlogs "$wt")
  [ ${#ls[@]} -gt 0 ] || return 0
  ! grep -q $'^TESTRUN cannotrun\t' "${ls[@]}" 2>/dev/null || return 0
  tf=$(testfails "$wt.test" "$x" test.fileCommand 2>/dev/null) || return 0
  ! jq -e --arg f "$f" '((.ownLimit // []) | index($f) | not)
    and ((.notRun // []) | index($f) | not)
    and any(.files[]; .file == $f and any(.cases[]; .name | test("\\S")))' <<<"$tf" >/dev/null || MUT_RES=killed
}
# One mutant <mutant> (an entry of a check's mutants) run in <worktree>: its source with the mutant's line in place of
# its own, the test file <file> run alone (mutone()), then the source restored from HEAD. MUT_RES is mutone()'s, or
# noresult when the source could not be written. Returns 1 (with MUT_WHY) when the source could not be restored from
# HEAD, so the caller aborts the check instead of running later mutants on a contaminated worktree.
mutapply() { # <worktree> <file> <mutant json>
  local s a n
  MUT_WHY=''
  s=$(jq -r .source <<<"$3"); a=$(jq -r .after <<<"$3"); n=$(jq -r .line <<<"$3")
  if git -C "$1" show "HEAD:$s" > "$1.mutsrc" 2>/dev/null \
    && MUT_AFTER=$a awk -v n="$n" 'NR == n { print ENVIRON["MUT_AFTER"]; next } { print }' "$1.mutsrc" > "$1/$s" 2>/dev/null; then
    rm -f "$1.mutsrc"
    mutone "$1" "$2"
  else
    rm -f "$1.mutsrc"
    MUT_RES=noresult
  fi
  if ! git -C "$1" show "HEAD:$s" > "$1.mutsrc" 2>/dev/null || ! cat "$1.mutsrc" > "$1/$s" 2>/dev/null; then
    rm -f "$1.mutsrc"
    MUT_WHY="the mutated source $s could not be restored from HEAD"
    return 1
  fi
  rm -f "$1.mutsrc"
}
# The rule Mutation checks (README.md, Mutation checks): rules.mutwhen of the control record the card started on
# (CARDCTL, else the one in force), off, test, build or both; rules.mutmin, the minimum score, a whole number from 1
# to 100.
mutwhen() { jq -r '.rules.mutwhen' <<<"${CARDCTL:-$(ctl 2>/dev/null)}" 2>/dev/null; }
# 0 when the rule runs a check at <step>: test (the Test step, mutstep()) at test or both; build (a build session, a
# review fix or a test fix, mutsession()) at build or both.
mutin() { [[ $(mutwhen) =~ ^($1|both)$ ]]; } # <test|build>
# The end of a Test step's skipped reason when the rule Skip the Test step skips the step's mutation check too.
mutskipped() { ! mutin test || printf '%s' '; the rule Mutation checks is at Test step, and its mutation check did not run either'; }
# The mutation check of a card at <step> (test, the default: the Test step; build: mutsession()), when the rule runs
# one there (mutin()), in <the card's worktree>: each test file the card adds
# or changes against its base (HEAD; a test file as mutfile() takes one) is checked in a worktree of the card's
# current commit (its staged change, committed on HEAD) at <worktree>.mut, removed when the check ends. A file: its
# sources (mutsources()), up to MUTMAX mutants of them from a seed it records (mutsample(), sampling lines the card
# added or changed via diffhunks 0 first and filling remaining slots from unchanged lines), its run with no mutant,
# then each mutant (mutapply()), each run as the card's own test runs are, on a test slot with an ask, and never
# held back or stopped (MUT_CARD: no mutheld()). Its score is killed / (killed + survived) in whole percent, mutants
# with no result left out. A file with no source of a kind the rules read, no mutant, a run with no mutant that does
# not pass, or no mutant with a result has no score (null, and why says why) and passes.
# Sets MUTLINE, the test line's mutation field ([{file, seed, tried, killed, survived (each as mutants has it),
# noresult, score, why when score is null}], [] when no file was checked), MUTWHY, and MUTOFF (1 when the rule runs no
# check at <step>, else empty; mutstep() then counts no seconds for the check). 0: the rule runs no check at
# <step>, no test file changed, or each file passed; 1: a file scored under rules.mutmin (MUTWHY names each such file,
# its score and each mutant it did not catch: source:line, before -> after); 2: the check could not run (MUTWHY says why).
mutgate() { # <the card's worktree> [step: test or build]
  local wt=$1.mut min sha out f s k x i n m t=() fl=() src=() sv tried killed noresult why rc=0
  MUTLINE='[]' MUTWHY='' MUTOFF=''
  mutin "${2:-test}" || { MUTOFF=1; return 0; }
  min=$(jq -r '.rules.mutmin' <<<"${CARDCTL:-$(ctl 2>/dev/null)}" 2>/dev/null)
  [[ $min =~ ^([1-9][0-9]?|100)$ ]] || { MUTWHY="its minimum score (rules.mutmin) is not a whole number from 1 to 100: ${min:0:40}"; return 2; }
  sha=$(git -C "$1" rev-parse -q --verify HEAD 2>&1) && sha=$(cd "$1" && git commit-tree "$(git write-tree)" -p "$sha" -m "conveyor mutation check" 2>&1) \
    && git -C "$1" -c core.quotePath=false diff -z --name-only --no-renames --diff-filter=AM HEAD "$sha" > "$1.mutfiles" \
    || { rm -f "$1.mutfiles"; MUTWHY="the card's commit, or the files it changes, could not be read: ${sha:0:300}"; return 2; }
  mapfile -d '' fl < "$1.mutfiles"; rm -f "$1.mutfiles"
  for f in "${fl[@]}"; do ! mutfile "$f" "$sha" || t+=("$f"); done
  [ ${#t[@]} != 0 ] || return 0
  out=$({ tadrop "$wt"; rm -rf "$wt".*; git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) \
    || { tadrop "$wt"; rm -rf "$wt".*; MUTWHY="the copy of the card it runs in could not be made: ${out:0:300}"; return 2; }
  git -C "$1" -c core.quotePath=false diff --no-ext-diff --no-textconv --no-color --no-renames --src-prefix=a/ --dst-prefix=b/ -U0 HEAD "$sha" | diffhunks 0 > "$wt.hunks" \
    || { tadrop "$wt"; rm -rf "$wt".*; MUTWHY="the card's changed lines could not be read"; return 2; }
  local MUT_CARD=1 MUT_HUNKS=$wt.hunks
  for f in "${t[@]}"; do
    mapfile -t src < <(mutsources "$wt" "$f")
    x=$(( (RANDOM * 32768 + RANDOM) % 2147483646 + 1 ))
    mutsample "$wt" "$x" "${src[@]}" || { MUTWHY="the mutants of $f could not be made"; rc=2; break; }
    tried=0 killed=0 noresult=0 sv='' why='' k=''
    for s in "${src[@]}"; do ! mutkind "$s" > /dev/null || k=1; done
    if [ -z "$k" ]; then why='it covers no source of a kind the rules read (shell, JavaScript or TypeScript)'
    elif [ "$MUT_LIST" = '[]' ]; then why='its sources have no line the rules make a mutant of'
    else
      mutone "$wt" "$f"
      if [ "$MUT_RES" != survived ]; then why='its run with no mutant did not pass, so its mutants would say nothing'
      else
        n=$(jq length <<<"$MUT_LIST")
        for ((i = 0; i < n; i++)); do
          m=$(jq -c ".[$i]" <<<"$MUT_LIST")
          if ! mutapply "$wt" "$f" "$m"; then
            MUTWHY="the mutation check of $f stopped: $MUT_WHY"
            rc=2; break
          fi
          tried=$((tried + 1))
          case $MUT_RES in killed) killed=$((killed + 1)) ;; survived) sv+=$m$'\n' ;; *) noresult=$((noresult + 1)) ;; esac
        done
        [ $rc = 0 ] || break
        [ "$tried" != "$noresult" ] || why='no mutant gave a result'
      fi
    fi
    MUTLINE=$(printf '%s' "$sv" | jq -cs --argjson l "$MUTLINE" --arg f "$f" --argjson s "$x" --argjson t "$tried" --argjson k "$killed" --argjson r "$noresult" --arg w "$why" \
      '$l + [{file: $f, seed: $s, tried: $t, killed: $k, survived: ., noresult: $r, score: (if $w == "" then $k * 100 / ($k + length) | floor else null end)} + if $w == "" then {} else {why: $w} end]') \
      || { MUTWHY="the result of the check of $f could not be read"; rc=2; break; }
  done
  tadrop "$wt"; rm -rf "$wt".*
  [ $rc = 0 ] || return $rc
  MUTWHY=$(jq -r --argjson m "$min" 'def code: sub("^\\s+"; "") | "`\(.)`";
    map(select(.score != null and .score < $m)) | select(. != [])
    | "the mutation check (rule Mutation checks, minimum score \($m)%) failed: " + (map("\(.file) scored \(.score)% (\(.killed) of \(.killed + (.survived | length)) mutants caught); the mutants it did not catch: "
        + (.survived | map("\(.source):\(.line): \(.before | code) -> \(.after | code)") | join("; "))) | join(". ")) + ". Make its tests fail on each of them."' <<<"$MUTLINE") \
    || { MUTWHY="the scores of the check could not be read"; return 2; }
  [ -z "$MUTWHY" ] || return 1
}
# The Test step's mutation check of a card whose selected tests passed: at its turn (cardtest(), lib/cardland.sh). mutgate()
# on <worktree>; its exit: 0 passed or nothing checked, 1 a file under the minimum (MUTWHY added at the end of the test
# output, <worktree>.test, which the test-fix round is given; MUTWHY, standing, tells cardfailed() the failure is the
# check's), 2 the check could not run (MUTWHY says why). Its seconds, its waits for a slot too, are added to card()'s
# sec, the step's time on its test line (bash's dynamic scope), and its waits for a slot (the growth of TEST_SLOTS) to
# the step's slot wait (TEST_STEPWAIT, which stepwait() ended before the check), and when they were (the growth of
# TEST_SLOTSAT) to TEST_STEPWAITAT, so they are not counted as running time; the end of the step's runs (TEST_STEPEND) moves to the check's end, with the wait before the check in sec and TEST_STEPWAITAT, not in the slot wait.
mutstep() { # <worktree>
  local x s=$SECONDS c=$EPOCHSECONDS g=0 w=${TEST_SLOTS:-0} a=${#TEST_SLOTSAT}; mutgate "$1"; x=$?; s=$((SECONDS - s))
  # A check the rule Mutation checks did not run (MUTOFF) took no time: its seconds are 0, as bash's clock can tick
  # during its rule lookup. A check the rule ran keeps its seconds, its search for changed test files too.
  [ -z "${MUTOFF:-}" ] || s=0
  sec=$((sec + s))
  # The check ends the step's runs (TEST_STEPEND) when it ended. A wait between stepwait end and its
  # start (g, settle()'s records lock) is added to sec, and when it was to TEST_STEPWAITAT, so the running hours place
  # the runs before it and the check after it. It is not added to the slot wait (TEST_STEPWAIT, the test line's
  # slotWait): no test slot was waited for, and the Board's Health reads that field as test-slot waits. It is noted as
  # the card's wait records (waitnote(), lib/records.sh: its test line's waits), so the Health panel (perf_pipe(),
  # lib/perf.sh) counts it as Slot/lock wait and takes it out of the test time. Bug: those seconds counted as test
  # time and as no wait. A check that took none (Mutation checks off) does the same with its 0 seconds: the end moves
  # to the check's start alone. Bug: it left the wait out of sec and of the waits, so Health lost it.
  # shellcheck disable=SC2034 # TEST_STEPEND is read by testrec() (lib/testrun.sh) and reusedrec() (lib/testcache.sh)
  [ -z "${TEST_STEPWAIT:-}" ] || {
    [[ ! ${TEST_STEPEND:-} =~ ^[0-9]+$ ]] || {
      [ "$c" -le "$TEST_STEPEND" ] || { g=$((c - TEST_STEPEND)); TEST_STEPWAITAT+="$TEST_STEPEND:$c "; sec=$((sec + g)); waitnote "${1##*/}" records "$g" || :; }
      TEST_STEPEND=$((TEST_STEPEND + g + s)); }
    TEST_STEPWAIT=$((TEST_STEPWAIT + ${TEST_SLOTS:-0} - w)); TEST_STEPWAITAT+=${TEST_SLOTSAT:a}; }
  [ $x != 1 ] || printf 'conveyor: %s\n' "$MUTWHY" >> "$1.test"
  return $x
}
# A test line's JSON (on the input) with the check's mutation field (MUTLINE, when a file was checked) and, when the
# check failed (MUTWHY), its reason.
mutmark() { jq -c --argjson m "${MUTLINE:-[]}" --arg w "${MUTWHY:-}" '(if $m == [] then . else . + {mutation: $m} end) + if $w == "" then {} else {reason: $w} end'; }
# The most times mutsession() resumes one session.
MUTRESUMES=2
# What mutsession() tells a session whose changed test files scored under the minimum when it resumes it, after the
# brief (as the fix texts of lib/prompts.sh are given); the check's reason (MUTWHY) follows it.
MUTFIX='# The mutation check of your changed test files failed: make your tests catch these mutants
The engine changed one line at a time of the code your changed test files cover (a mutant) and ran each file on each
mutant. The mutants below did not make the file fail, so its tests would miss that bug. Change the tests so that each
file fails on each mutant named, and do not change the code to suit the mutants. Then end your reply as the brief asks,
with every part it asks for. The check runs again on your change.'
# The rule Mutation checks at build or both (mutin build), after a build session, a review fix or a test fix of
# <card> (cardbuild() and its review fix round, lib/card.sh; the test-fix round, lib/cardland.sh), before checked()
# (lib/donewhen.sh) writes its line: mutgate() at build on <worktree>, its whole change staged first. A fix that
# changed nothing (the worktree's tree is the one session() kept before it, <worktree>.before) is not checked; a build
# that changed nothing changes no test file, so mutgate() checks nothing. While
# a file scores under rules.mutmin, the session is resumed on <step> and <seat> (WARMRESUME: session1(), lib/session.sh,
# resumes the card's warm session through fixresume(), else starts a fresh one), told the sessions' prompt, MUTFIX
# (above) and the check's reason (a warm session that still holds the card prompt is told MUTFIX and the reason alone,
# its delta: fixwarm(), lib/claudelast.sh). At build the card prompt is the sessions' prompt; at fix it is card()'s
# sprompt, whose fix rounds (cardfix(), cardfailed(), hiddenfailed()) call this, as their warm session was told it
# and the fix's delta in turns of their own. The check runs again: MUTRESUMES times at most. The dollar limits read
# the sessions before a resume as one more <step> line (SPENTMORE, made by line(), lib/records.sh). A score still under the
# minimum, or a check that could not run (why goes to stderr, the log), does not fail the step. A build's resume may
# ask the owner a decision (ASKOK; askall(), lib/decision.sh, as buildsession() does), given every session of the step
# folded, so the dollar limits read them all before the answer's session starts. Prints the session's
# fields, each resumed session's folded in (BOTHTRIES, lib/reviewretry.sh) so the line prices all of them, and, once a file
# was checked or the session resumed, mutation (the last check's MUTLINE, as a test line has it) and mutationResumes
# (how many times it was resumed). Fails, printing why, when a resumed session or a decision it asked failed: the
# fields of the step's sessions are folded into <worktree>.spent (askspent(), lib/decision.sh), so the blocked line
# prices them.
mutsession() { # <card> <issue> <worktree> <the sessions' prompt> <step: build or fix> <seat: builder, fix or testFix> <the session's fields>
  local f=$7 cardp=$4 t b x r=0 ask='' why='its changed test files scored under the mutation check'"'"'s minimum (rule Mutation checks)'
  # shellcheck disable=SC2154 # sprompt: the card prompt of card() (lib/card.sh), whose fix rounds call this
  [ "$5" != fix ] || cardp=${sprompt:-$4}
  rm -f "$3.mutreply" # the last reply before each resume, as the resume empties <worktree>.out (session1()): cardfix() records it when a resume ends with none
  mutin build || { printf '%s\n' "$f"; return 0; }
  [ "$5" = build ] || ! b=$(cat "$3.before" 2>/dev/null) || [ "$(treeof "$3" 2>/dev/null)" != "$b" ] || { printf '%s\n' "$f"; return 0; }
  [ "$5" != build ] || ask=1 # a build's resume may ask the owner, as buildsession() lets (lib/decision.sh)
  while :; do
    git -C "$3" add -A 2>/dev/null; mutgate "$3" build; x=$?
    [ $x != 2 ] || echo "conveyor: card $1: its mutation check (rule Mutation checks) could not run, and the $5 step goes on: $MUTWHY" >&2
    [ $x = 1 ] && [ $r -lt $MUTRESUMES ] || break
    r=$((r + 1)); t=$(lastreply "$3.out"); [ -z "$t" ] || printf '%s\n' "$t" > "$3.mutreply"
    t=$(WARMRESUME=1 ASKOK=$ask SPENTMORE=$(line "$1" "$2" "$5" ok "$(jq -c 'del(.ok)' <<<"$f")") session "$3" "$4"$'\n\n'"$MUTFIX"$'\n'"$MUTWHY" "$5" "$6" "$MUTFIX"$'\n'"$MUTWHY" "$cardp") || { askspent "$3" "$f" "$why" "$5"; printf '%s\n' "$t"; return 1; }
    # fixSession: the round's own (session1()), as the resume is a WARMRESUME session that names none.
    f=$(jq -c --argjson f "$(jq -c --arg r "$why" '{reason: $r, spent: del(.ok)}' <<<"$f")" "$BOTHTRIES"' | if $f.spent.fixSession == null then . else .fixSession = $f.spent.fixSession end' <<<"$t")
    f=$(askall "$1" "$2" "$3" "$f") || { printf '%s\n' "$f"; return 1; } # f folds every session of the step, so the dollar limits and a blocked line read them all
  done
  [ "$MUTLINE" != '[]' ] || [ $r != 0 ] || { printf '%s\n' "$f"; return 0; }
  jq -c --argjson m "$MUTLINE" --argjson r "$r" '. + {mutation: $m, mutationResumes: $r}' <<<"$f"
}
mutrecs() { # every check's record, a JSON list
  local fs=()
  [ ! -d "$MUTS" ] || fs=("$MUTS"/*.json)
  [ -e "${fs[0]:-}" ] || { echo '[]'; return; }
  jq -cs 'map(objects)' "${fs[@]}" 2>/dev/null || echo '[]'
}
# 0 when <file> is a test file of main's <commit>: a tracked file whose own name has .test. or .spec. in it, or one the
# pack's own tests.patterns match (patterntest(), lib/issues.sh).
mutfile() { # <file> <main's commit>
  local f=$1
  [[ -n $2 && -n $f && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *$'\n'* ]] && { [[ ${f##*/} =~ \.(test|spec)\. ]] || patterntest "$f"; } \
    && [ "$(git -C "$MAIN" cat-file -t "$2:$f" 2>/dev/null)" = blob ]
}
# `conveyor.sh mutate <test file>`: one check of a test file of main, now, in this process; a check of it that
# stopped resumes. Refused (exit 2) for a path that is not a test file of main, or while another check runs.
# `conveyor.sh mutate ask <test file>...` (mutask()) puts files at the front of the idle queue.
mutate() { # <test file> | ask <test file>...
  [ "${1:-}" != ask ] || { shift; mutask "$@"; return; }
  local f=${1:-} sha rc
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  mutfile "$f" "$sha" || { echo "conveyor: $f is not a test file of $BRANCH; nothing checked" >&2; return 2; }
  mkdir -p "$MUTS" && { exec {MUTLOCK}>>"$MUTS/lock"; } 2>/dev/null || { echo "conveyor: the mutation checks' folder could not be made; nothing checked" >&2; return 1; }
  flock -n "$MUTLOCK" || { exec {MUTLOCK}>&-; echo "conveyor: a mutation check already runs; nothing checked" >&2; return 2; }
  mutrun "$f" "$sha"; rc=$?; exec {MUTLOCK}>&-
  return $rc
}
# The check of <file>, under the lock: the newest one of it that has not ended (stopped, or running when the engine
# running it was ended) resumes; else a new one, on main's <commit>. Prints its id and the state it is left in.
mutrun() { # <file> <main's commit> [automatic: true or false]
  local f=$1 sha=$2 r id wt out src=() seed i m n why pid=$BASHPID rc=0
  r=$(mutrecs | jq -c --arg f "$f" 'map(select(.file == $f and (.state == "stopped" or .state == "running"))) | max_by(.at) // empty')
  if [ -n "$r" ]; then
    id=$(jq -r .id <<<"$r"); sha=$(jq -r .sha <<<"$r")
  else
    id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
    r=$(jq -cn --arg id "$id" --arg f "$f" --arg p "$REPO" --arg t "$(clock)" --arg h "$sha" '{id: $id, action: "mutate", file: $f, project: $p, at: $t, sha: $h,
      seed: null, state: "running", base: null, next: 0, mutants: [], tried: 0, killed: 0, survived: [], noresult: 0, notMutated: [], blobs: {}, end: null}')
  fi
  wt=$CARDS/mutate/$id
  # An ask that arrived after automatic selection still needs a manual check.
  if [ "${3:-false}" = false ]; then mutunask "$f"; fi
  r=$(jq -c --argjson p "$pid" --argjson auto "${3:-false}" '.automatic = $auto | .state = "running" | .pid = $p | .runs = ((.runs // 0) + 1) | del(.reason)' <<<"$r")
  taput "$MUTS/$id.json" "$r" || { echo "conveyor: the record of the mutation check could not be written; nothing checked" >&2; return 1; }
  if out=$({ tadrop "$wt"; rm -rf "$wt".*; mkdir -p "${wt%/*}" && git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null); then
    if [ "$(jq -r .seed <<<"$r")" = null ]; then
      mapfile -t src < <(mutsources "$wt" "$f")
      seed=$(( (RANDOM * 32768 + RANDOM) % 2147483646 + 1 ))
      if mutsample "$wt" "$seed" "${src[@]}"; then
        r=$(jq -c --argjson s "$seed" --argjson m "$MUT_LIST" --argjson n "$MUT_NOT" --slurpfile b <(git -C "$wt" ls-tree HEAD -- "$f" "${src[@]}" | jq -Rn '[inputs | capture("^\\S+ blob (?<b>\\S+)\t(?<p>.*)$") | {key: .p, value: .b}] | from_entries') \
          '. + {seed: $s, mutants: $m, notMutated: $n, blobs: $b[0]}' <<<"$r")
      else r=$(jq -c '.state = "failed" | .reason = "its mutants could not be made"' <<<"$r"); fi
    fi
  else r=$(jq -c --arg w "the copy of main it runs in could not be made: ${out:0:300}" '.state = "failed" | .reason = $w' <<<"$r"); fi
  while [ "$(jq -r .state <<<"$r")" = running ]; do
    i=$(jq -r .next <<<"$r"); n=$(jq -r '.mutants | length' <<<"$r")
    # Done once each mutant has a result; a check with no mutant needs no run.
    [ "$n" = 0 ] || { [ "$(jq -r .base <<<"$r")" != null ] && [ "$i" -ge "$n" ]; } && { r=$(jq -c '.state = "done"' <<<"$r"); break; }
    if why=$(mutheld); then r=$(jq -c --arg w "$why" '.state = "stopped" | .reason = $w' <<<"$r"); break; fi
    if [ "$(jq -r .base <<<"$r")" = null ]; then
      mutone "$wt" "$f"
      case $MUT_RES in
        stopped) r=$(jq -c --arg w "$MUT_WHY" '.state = "stopped" | .reason = $w' <<<"$r") ;;
        survived) r=$(jq -c '.base = "pass"' <<<"$r") ;;
        *) r=$(jq -c '.base = "fail" | .state = "failed" | .reason = "the test file does not pass with no mutant: its mutants would say nothing"' <<<"$r") ;;
      esac
    else
      m=$(jq -c ".mutants[$i]" <<<"$r")
      if ! mutapply "$wt" "$f" "$m"; then
        r=$(jq -c --arg w "$MUT_WHY" '.state = "failed" | .reason = $w' <<<"$r")
        rc=1
      else
        case $MUT_RES in
          stopped) r=$(jq -c --arg w "$MUT_WHY" '.state = "stopped" | .reason = $w' <<<"$r") ;;
          killed) r=$(jq -c '.next += 1 | .tried += 1 | .killed += 1' <<<"$r") ;;
          survived) r=$(jq -c --argjson m "$m" '.next += 1 | .tried += 1 | .survived += [$m]' <<<"$r") ;;
          *) r=$(jq -c '.next += 1 | .tried += 1 | .noresult += 1' <<<"$r") ;;
        esac
      fi
    fi
    taput "$MUTS/$id.json" "$r"
  done
  tadrop "$wt"; rm -rf "$wt".*
  r=$(jq -c --arg t "$(clock)" 'del(.pid) | if .state == "stopped" then . else .end = $t end' <<<"$r")
  taput "$MUTS/$id.json" "$r"
  echo "conveyor: mutation check $id of $f: $(jq -r '.state + (if .reason then ": " + .reason else "" end) + " (\(.tried) of \(.mutants | length) tried, \(.killed) killed, \(.survived | length) survived, \(.noresult) with no result)"' <<<"$r")"
  return "$rc"
}
# The idle queue, the test files of main's <commit> to check, first to last: those with no check that ended (done or
# failed), or whose test file or a source changed on main since their newest such check (its blobs). The files the
# Tests page flags go first: "Never caught anything" (NEVER_RUNS runs on record or more and no catch, as the Board
# counts them) or hollow (the cheap check's hollow cases, or a judge's HOLLOW lines); then the files checked longest
# ago, a file never checked before any.
NEVER_RUNS=20
mutqueue() { # <main's commit>
  local tp ta
  tp=$(testspart "$(jq -rn 'now - 6 * 86400 | strftime("%Y-%m-%d")')") || return 1
  ta=$(tarecords '' 'map(select(.action == "judge") | {action, file, hollow})') || return 1
  (set -o pipefail; git -C "$MAIN" -c core.quotePath=false ls-tree -r "$1" | mutorder "$(mutrecs)" "$tp" "$ta")
}
mutorder() { # <checks> <tests part> <judge findings>; main's tree (ls-tree -r) on stdin
  jq -rRn --slurpfile recs <(printf '%s' "$1") --slurpfile tp <(printf '%s' "$2") --slurpfile ta <(printf '%s' "$3") --argjson nr "$NEVER_RUNS" --arg kind "$MUTSH|$MUTJS" "$MUTNAMES"'
    $recs[0] as $recs | $tp[0] as $tp | $ta[0] as $ta | ([inputs | capture("^\\S+ blob (?<b>\\S+)\t(?<p>.*)$")] | map({key: .p, value: .b}) | from_entries) as $b
    | ($recs | map(select(.state == "done" or .state == "failed")) | group_by(.file) | map(max_by(.at) | {key: .file, value: .}) | from_entries) as $last
    | ([($tp.files // [])[] | objects | select(((.runsOnRecord // 0) >= $nr and .caught == 0) or ((.hollow // []) | length) > 0) | .file]
       + [$ta[] | objects | select(.action == "judge" and ((.hollow // []) | length) > 0) | .file]) as $flag
    # Unsupported tests can only reach sources by basename. Index every dotted prefix of a supported source.
    | INDEX($b | keys[] | select((istest | not) and test($kind)) | split("/")[-1] | split(".") | .[:range(1;length)] | join("."); .) as $sources
    | [$b | keys[] | select(istest and (test($kind) or $sources[stem] != null)) | . as $f | $last[$f] as $r
       | select($r == null or any(($r.blobs // {}) | to_entries[]; .value != $b[.key]))
       | {file: $f, at: ($r.at // ""), flag: IN($flag[]; $f)}]
    | sort_by([(if .flag then 0 else 1 end), .at, .file]) | .[].file'
}
# The files asked for (the Board's Mutation check), in $MUTS/asked, one a line, first to last: the front of the idle
# queue. `conveyor.sh mutate ask <test file>...` puts them before those asked earlier, in the order given (a file
# asked again moves there); refused (exit 2), with nothing asked, when one is not a test file of main. A file leaves
# the list when its check starts (mutrun()). An ask starts no check: the idle job (mutnext()) does, when no card needs
# a test slot; the answer says what holds it back now.
mutask() { # <test file>...
  local sha f why
  [ $# -gt 0 ] || { echo "usage: conveyor.sh mutate ask <test file>..." >&2; return 2; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  for f in "$@"; do mutfile "$f" "$sha" || { echo "conveyor: $f is not a test file of $BRANCH; nothing asked" >&2; return 2; }; done
  mkdir -p "$MUTS" && { exec {MUTASK}>>"$MUTS/asked.lock"; } 2>/dev/null || { echo "conveyor: the mutation checks' folder could not be made; nothing asked" >&2; return 1; }
  flock "$MUTASK"
  { printf '%s\n' "$@"; cat "$MUTS/asked" 2>/dev/null || :; } | awk '!seen[$0]++' > "$MUTS/asked.new" && mv -f "$MUTS/asked.new" "$MUTS/asked" \
    || { rm -f "$MUTS/asked.new"; exec {MUTASK}>&-; echo "conveyor: the idle queue could not be written; nothing asked" >&2; return 1; }
  exec {MUTASK}>&-
  why=$(mutheld test) || why=''
  echo "conveyor: mutation check asked of $# file(s), at the front of the idle queue. A check starts only when no card needs a test slot${why:+; now $why}."
}
mutunask() { # <test file>: off the asked list
  [ -e "$MUTS/asked" ] && { exec {MUTASK}>>"$MUTS/asked.lock"; } 2>/dev/null || return 0
  flock "$MUTASK"
  grep -vxF -- "$1" "$MUTS/asked" > "$MUTS/asked.new"; mv -f "$MUTS/asked.new" "$MUTS/asked" || rm -f "$MUTS/asked.new"
  exec {MUTASK}>&-
}
# The loop's idle job (`serve`, once a minute; never a card's): when no mutant may start (mutheld()) or a check runs,
# nothing. Else, while no mutant is held back: a check that stopped resumes, or the first file asked for (mutask()),
# or, with mutidle on, the first automatic candidate. Only automatic checks need the rule to resume.
# A queue found empty is not looked at again until main moves
# ($MUTS/idle holds the commit it was empty on).
mutnext() {
  local f sha enabled resume auto built='' queue=() next=0 ordered
  local -A checked=()
  mutheld > /dev/null && return 0
  mkdir -p "$MUTS" && { exec {MUTLOCK}>>"$MUTS/lock"; } 2>/dev/null || return 1
  flock -n "$MUTLOCK" || { exec {MUTLOCK}>&-; return 0; }
  while ! mutheld > /dev/null && sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null); do
    enabled=$(ctl | jq -r '.rules.mutidle == true') || break
    resume=$(mutrecs | jq -c --argjson enabled "$enabled" 'map(select((.state == "stopped" or .state == "running") and ($enabled or .automatic != true))) | min_by(.at) // empty') || break
    f='' auto=false
    if [ -n "$resume" ]; then
      f=$(jq -r .file <<<"$resume")
      auto=$(jq -r '.automatic == true' <<<"$resume")
      if [ "$auto" = true ] && [ -f "$MUTS/asked" ] && grep -Fxq -- "$f" "$MUTS/asked"; then auto=false; fi
    fi
    # An asked file that is no longer a test file of main leaves the list unchecked.
    while [ -z "$f" ] && IFS= read -r f 2>/dev/null < "$MUTS/asked" &&[ -n "$f" ]; do mutfile "$f" "$sha" || { mutunask "$f"; f=''; }; done
    if [ -z "$f" ]; then
      [ "$enabled" = true ] || break
      if [ "$built" != "$sha" ]; then
        [ "$(cat "$MUTS/idle" 2>/dev/null)" != "$sha" ] || break
        ordered=$(mutqueue "$sha") || { echo "conveyor: could not build the mutation queue for $sha" >&2; break; }
        mapfile -t queue <<<"$ordered"
        built=$sha next=0 checked=()
      fi
      auto=true
      while [ "$next" -lt "${#queue[@]}" ]; do
        f=${queue[next++]}
        [ -n "$f" ] && [ -z "${checked[$f]:-}" ] && break
        f=''
      done
      [ -n "$f" ] || { echo "$sha" > "$MUTS/idle"; break; }
    fi
    mutrun "$f" "$sha" "$auto" || break
    if [ "$built" = "$sha" ] && [ "$auto" = false ]; then checked[$f]=1; fi
  done
  exec {MUTLOCK}>&-
}
