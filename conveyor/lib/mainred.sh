# SPDX-License-Identifier: Apache-2.0
# A card's failures that are not its own: what still did not pass runs again on main (verdicts()), a failure the machine
# makes holds the loop (machinehold(), the repair lane: repairlane()), and a case that fails on main goes to the fix
# card of main's commit (mainred(), redpick(), redrun()), while the cards it fails wait for main (mainwait()). Sourced by lib/testrun.sh.
# A file exit alone can be a startup failure. An unnamed test can still report a failure line or location.
MAINFAILJQ='def mainfail($x; $stops): .file == $x.file and
  ((.cases == [] and $x.case == null and (.fail or .at)) or
   any(.cases[]; .timedOut != true and
    (.name == $x.case or ($x.case == null and ($x.file | IN($stops[]))))));'
# Before a card's failure goes to its fix session (card()), what still did not pass after the run again runs on main
# (the owner, 2026-11-14: a fix session cannot repair main or the machine): in a worktree of main's commit as it is now
# ($CARDS/mainrun/<card>; once for each commit and file, its results read by every card that fails the file there:
# mainprobe()), on a test slot, under the card's test time limit (testTimeout, which ends it even while it waits for a whole-suite turn), with test.fileCommand, each failing file run alone once, its list (CONVEYOR_TEST_RERUN)
# naming every other file of the card's runs as passed (those of its last run, and those its own list names) and, of a
# file with failing cases, those cases; a file that failed naming no case or ran out of time, as `fail\t<file>` with no
# case (the command runs it whole: on main's clean tree nothing else selects it). Each failure's verdict, as notpassed() names it:
# - main: the same case or unnamed file failure occurred on main too, an input of its file changed
#   since its last recorded pass (the file has no pass in the test results cache with main's content: mainhits()),
#   and a control passed beside it, or no control could run (below), or a change to main explains it (mainchanged()). A timeout or a kill on main says nothing of the case.
#   A file the card's run ran out of time in (a unit naming no case) failed on main too when main's run failed that file
#   with any case. Main's run out of time in that same file too is no failure of main (issue 1688): the verdict is
#   card, and no main-red entry is made.
#   The test command itself (testfails()'s name for a run that logged no file) gets no verdict: it names no test (a
#   card's run whose only failure it is gave no result: voidrun()).
# - machine (issue 221): it failed on main too, but its file passed before with the same inputs, or every control failed
#   and no change to main explains it (mainchanged(): issue 1613; a case it explains is main's whatever the controls
#   say): the machine's, not main's (machinehold()). The controls are the files of the pack's test.control that have a
#   recorded pass on main's content (mainhits()), or all of them when none of the candidates has a matching pass.
#   Failing files cannot be controls. Main's run
#   runs them too, on the same slot (CONVEYOR_TEST_ONESLOT: a runner of the command runs its workers one at a time on
#   the run's slot, slot_take), each named `fail` in its list. With no control that could run, nothing tells the
#   machine from main, and a failure whose inputs changed is main's, as before issue 221.
# - slow: a case or file timer stopped a named case in an unchanged file. It adds a flaky sighting (flakycard()).
# - card: any other case that passed on main, or main's run did not run it (its worktree could not be made, the command did not
#   select it, the pack sets no test.fileCommand and its test command cannot be given one file (#1275), or its file
#   is one the card's own change adds, which main does not have: issue 323). A timeout in a file the card edits
#   belongs to the card even when main fails the case too. A
#   document (#367) is no test file and does not run on main: its failure is the card's, with why "no test file: a
#   selection error"; a file its runner found no tests in (#3095, notests()), with why "the runner found no tests in it: a selection error". One that passed on main, in a file the card does not change and reads none it changes, is a flaky sighting (flakycard(), cardread()), but not one the step's time limit alone stopped in the card's run (testfails() stopped, not NOTPASSED: #1927).
# - flaky: it failed on the first run and passed on the run again (PASSEDAGAIN; flakyrun() records it).
# Prints the test line's part: {verdicts: [{case, verdict, why (a selection error's alone)}]} and, when the cases ran on main, mainRun: {sha, sec (the
# seconds the card's own run on main took, its wait for a slot included: 0 when it read every result from another
# card's run, mainprobe()), exit}, and brokeMain, the card whose landing turned main red, when the main-red
# record knows it for a case of verdict main. Each case whose verdict is main goes to the fix card of main's commit (mainred());
# each whose verdict is machine to the machine hold (machinehold()), and to no fix card.
# The card's own TEST_WAIT, TEST_RUN and TEST_FREE are kept (testrec()).
verdicts() { # <card> <worktree> <testfails() of the card's last run, or null>
  local sha='' u um nt nf m=null mf=null mp='[]' k fst v c f b ls lc tf tk bb bc cmd='' hits='[]' ctl='[]' cf='[]' chg mc=() PROBEHOLD=''
  packget test.command cmd test.control ctl 2>/dev/null || { cmd=''; ctl='[]'; }
  # The units that still did not pass, each {file, case}: case null for a file that failed naming no case or ran out of
  # time (each file the time limit stopped: testfails() stopped; timeout names only the last). The test command itself
  # with no case (testfails()'s name for a run that logged no file) is none: it names no test.
  u=$(jq -c --arg cmd "$cmd" '[.files[] | select(any(.cases[]; .timedOut)) | .file] as $named
    | [.files[] | .file as $f | if .cases == [] then {file: $f, case: null} else .cases[] | {file: $f, case: .name} end]
    + [(.stopped // [])[], (.timeout.file // empty) | select(IN($named[]) | not) | {file: ., case: null}] | unique | map(select(.case != null or .file != $cmd))' <<<"$3" 2>/dev/null) || u='[]'
  # The files the card's own change (staged) adds (issue 323): main has no such file, so it cannot run there. Such a
  # unit is the card's (card) and does not run on main. When the change cannot be read, no unit runs on main: each is
  # the card's.
  chg=$(git -C "$2" diff --cached --name-only --no-renames --diff-filter=A HEAD 2>/dev/null) && chg=$(jq -cRn '[inputs | select(. != "")]' <<<"$chg") || chg=null
  # A document (.md, .txt, .rst: #367) is no test file, and was on the run by a selection error. Its failure is the
  # card's (card, its why saying so), never main's: it does not run on main and goes to no main-red entry. So is a file whose runner found no tests in it (nf: #3095, notests(), lib/zerotests.sh). (A file
  # the test command names is not held to tests.patterns here: a pack whose patterns miss its test files keeps its
  # main-red record.)
  nt=$(jq -c '[.[].file | select(test("\\.(md|txt|rst)$"; "i"))] | unique' <<<"$u") || nt='[]'; nf=$(notests "$1" "${3:-null}") || nf='[]'
  jq -r '.[]' <<<"$nt" | while IFS= read -r f; do echo "conveyor: card $1: $f is no test file: its failure is a selection error of the card's run, not main's" >&2; done
  fst=$(jq -ce objects "$2.first" 2>/dev/null) || fst=null
  local staged late
  staged=$(cardstaged "$2") || { echo "conveyor: card $1: cannot read staged files to check test timeouts" >&2; staged=null; }
  # A timeout on retry cannot excuse an assertion on the first run.
  late=$(jq -c --slurpfile fst <(printf '%s' "$fst") '
    def units(keep): .files[]? | .file as $f | .cases[] | select(keep) | {file: $f, case: .name};
    [. | units(.timedOut == true)] - [$fst[0].failures, . | units(.timedOut != true)]' <<<"${3:-null}") || return 1
  um=$(jq -c --slurpfile c <(printf '%s' "$chg") --argjson nt "$nt" --argjson nf "$nf" \
    --slurpfile staged <(printf '%s' "$staged") --slurpfile late <(printf '%s' "$late") '
    if $c[0] == null then [] else map(select(.file | IN($c[0][], $nt[], $nf[]) | not))
      - ($late[0] | map(select($staged[0] == null or (.file | IN($staged[0][]?))))) end' <<<"$u") || return 1
  if [ "$um" != '[]' ]; then
    # The other files of the card's runs (those of its last run, and those its own list names): main's run names them passed.
    k=$(jq -c --rawfile k <(awk -F'\t' '$1 == "pass" || $1 == "ok" || $1 == "fail" {print $2}' "$2.rerun" 2>/dev/null) \
      '[.passed[]?, .files[]?.file, .okcases[]?.file, .passcases[]?.file, (.stopped // [])[], (.timeout.file // empty), ($k | split("\n")[] | select(. != ""))] | unique' <<<"$3") || k='[]'
    mainprobe "${2##*/}" "$um" "$u" "$k" "$(git -C "$2" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || :
  fi
  v=$(jq -cn --slurpfile u <(printf '%s' "$u") --slurpfile um <(printf '%s' "$um") --slurpfile m <(printf '%s' "${mf:-null}") --slurpfile l <(printf '%s' "${3:-null}") \
    --slurpfile late <(printf '%s' "$late") \
    --slurpfile fst <(printf '%s' "$fst") --slurpfile h <(printf '%s' "$hits") --slurpfile ctl <(printf '%s' "${ctl:-[]}") --slurpfile cf <(printf '%s' "$cf") --argjson nt "$nt" --argjson nf "$nf" \
    "$MAINFAILJQ"'$late[0] as $late | $u[0] as $u | $um[0] as $um | $m[0] as $m | $l[0] as $l | $fst[0] as $fst | $h[0] as $h | $ctl[0] as $ctl | $cf[0] as $cf
    | [($l.stopped? // [])[], ($l.timeout.file? // empty)] as $lt
    | '"$NOTPASSED$PASSEDAGAIN"'
    [($fst | select(. != null) | passedagain($l)[] | {case: ., verdict: "flaky"}),
     ($u[] | . as $x | {case: (if .case == null then .file else "\(.file): \(.case)" end), file,
       # An unnamed stop can match any failure in that file on main, but never another timeout.
       verdict: (if $m != null and ($x | IN($um[])) and any($m.files[]?; mainfail($x; $lt))
         and ($x.case != null or ($x.file | IN($lt[])) or any($l.files[]?; mainfail($x; [])))
         then (if $x.file | IN($h[]) then "machine" elif $ctl == [] or $ctl - $cf != [] then "main" else "controls" end)
         elif $x.file != "" and ($x | IN($um[]) and IN($late[])) then "slow" else "card" end)}
       + if $x.file | IN($nt[]) then {why: "no test file: a selection error"} elif $x.file | IN($nf[]) then {why: "the runner found no tests in it: a selection error"} else {} end)]') || v='[]'
  # A case that failed beside controls that all failed is judged by itself (issue 1613): main's when a change to main
  # explains it (mainchanged()), else the machine's. Bug: every such case was the machine's, so a control that failed
  # once turned a real main red into a machine hold that no card could end.
  while IFS=$'\t' read -r c f; do
    k=${c#"$f: "}; [ "$k" != "$c" ] || k=''
    ! mainchanged "$f" "$sha" "$2" "$k" || mc+=("$c")
  done < <(jq -r '.[] | select(.verdict == "controls") | [.case, .file] | @tsv' <<<"$v")
  v=$(jq -c 'map(if .verdict == "controls" then .verdict = (if .case | IN($ARGS.positional[]) then "main" else "machine" end) else . end)' --args "${mc[@]}" <<<"$v") || v='[]'
  flakycard "$1" "$2" "$v" "$mp" "$sha" "${3:-null}" "$staged"
  while IFS=$'\t' read -r c f; do mainred "$1" "$c" "$f" "$sha" || :; done < <(jq -r '.[] | select(.verdict == "main") | [.case, .file] | @tsv' <<<"$v")
  probelet # the entries are made: the run's kept output (probeout()) is theirs to hold now
  # A machine verdict holds the loop (machinehold()) until the controls that failed, and the files that failed with
  # the inputs they last passed with, pass on main again (a file whose inputs changed may fail there for good).
  jq -e 'any(.[]; .verdict == "machine")' <<<"$v" >/dev/null \
    && { machinehold "$1" "$sha" "$(jq -c --slurpfile cf <(printf '%s' "$cf") --slurpfile h <(printf '%s' "$hits") '$cf[0] as $cf | $h[0] as $h | $cf + [.[] | select(.verdict == "machine") | .file | select(IN($h[]))] | unique' <<<"$v")" \
      "$(jq -c '[.[] | select(.verdict == "machine") | .case]' <<<"$v")" || :; }
  # brokeMain: the card whose landing turned main red, as the main-red record keeps it for a case of verdict main
  # (mainred(): landing): the first landing named for the case by the entry of main's commit, else by the newest older
  # entry with the case whose fix card is open (redopen()): a newer one names a landing that broke the case after the
  # older was made (fixed on main and broken again while the older one's card stays blocked). While that card is open,
  # mainred() adds no entry for the case or (when another failure made one) adds it to the entry of main's commit with
  # no landing when brokeby() names none (it searches TESTLINK_DEPTH commits only). An older entry's landing counts while the
  # case did not pass on main after it: brokeby() searches every commit of main after the older entry's landing, not
  # only its last TESTLINK_DEPTH (issue 1611: more landings than that after the case passed again left the first break
  # named), and when a landing there ran the case's file, so passed it, the case was fixed and broken again: the
  # landing brokeby() finds after it is named once blamed() proves it; when it finds none or no run proves it, that case names
  # none and the next entry is read (a case with no known cause does not hide another case's known one). A landing not in main's commit's history is not
  # searched from (the search would read most of main): its own landing stays named. An entry whose fix card landed or
  # closed is not read: its landing broke the case before, not on this commit (a case fixed and broken again).
  b=''
  while IFS=$'\x1f' read -r c ls lc f tf tk bc; do
    if [ "$c" != $'\x1e' ]; then
      redopen "$c" || continue
      bb=''
      [ -z "$tf" ] || ! git merge-base --is-ancestor "$ls" "$sha" 2>/dev/null || bb=$(brokeby "$tf" "$sha" "$f" "$tk" "$ls" 2>/dev/null | jq -r '"\(.sha // "") \(.card // "")"' 2>/dev/null) || bb=''
      case $bb in '') ;; ' ') continue ;; *) blamed "$1" "$bc" "$f" "$tk" "$sha" "${bb%% *}" "$tf" < /dev/null || continue; lc=${bb#* } ;; esac
    fi
    b=$lc; break
  done < <(jq -r --arg s "$sha" --slurpfile v <(printf '%s' "$v") '[$v[0][] | select(.verdict == "main") | .case] as $mc | (.reds // [])
    | (map(select(.sha == $s) | .card = "\u001e") + (map(select(.sha != $s)) | reverse))[] | .card as $c
    | .cases[]? | select(.case | IN($mc[])) | select(.landing.card? | strings) | (.file // "") as $f
    | [($c // ""), (.landing.sha | strings // ""), .landing.card, $f, (if ((.files | arrays | length) // 0) == 1 then .files[0] else "" end),
       (.case | if $f != "" and startswith($f + ": ") then .[($f | length) + 2:] else "" end), .case] | join("\u001f")' "$MAINRED" 2>/dev/null)
  jq -cn --slurpfile v <(printf '%s' "$v") --slurpfile m <(printf '%s' "$m") --arg b "$b" '$v[0] as $v | $m[0] as $m | {verdicts: [$v[] | {case, verdict} + if .why then {why} else {} end]} + if $m then {mainRun: $m} else {} end
    + if $b == "" then {} else {brokeMain: $b} end'
}
# The run on main of <units> ([{file, case}]: verdicts(), mainwait()), once for each commit of main and file however
# many cards ask (issue 1313). $MAINPROBE keeps the results at one commit of main and state of its dependency folders,
# {sha, deps, hits, files: {<file>: {ctl, res, ok}}} (deps: probekey(), so a run after the
# folders change, as when an install repairs them, never reads a result of the run before it: R98; nor does an engine
# whose testfails() reads a run another way, as issue 1639's no longer names a file's own failure line as its case;
# res: the file's entry in testfails() of the run that ran it, {file, cases: []} when it failed there naming no case; null when it has none, as the file passed there; ok: the cases of the file it named passed, null for the file itself, none of a file it reported ok without running it: flaky.sh okempty()),
# and a caller takes the result of each of its files that a run beside every control it would take ran, and runs the
# rest. A result is kept only from a run whose controls all passed, and not of a file that mainhits() names or that
# ran out of time, so a verdict of machine is never read from another card's run: the machine may have changed since.
# Results of another commit replace the kept ones only while that commit is main's. Each file's lock (under
# $MAINPROBE.locks, taken in one order) holds a second caller of the file until the first run's results are kept. A
# run is of main's clean tree in a worktree of its own ($CARDS/mainrun/<name>), so its results are the same for every
# card. A unit whose file <a commit with the units' files> has and main's commit does not (main deleted it) does not
# run, and fails on main no more. Else the units run as verdicts() says: their files each run alone, the pack's
# controls ($ctl: those with a recorded pass on main's content, none of <units no control is taken from>) beside them,
# and <other files> named passed. Sets the caller's sha, hits, ctl, cf, mp (the units main's run, or the kept ok, names passed: [{file, case}],
# the proof that a case passed on main: flakycard()), mf (testfails() of main's run with the kept results it took, null when nothing ran) and m ({sha, sec, exit}, null when nothing ran; sec: the seconds the
# caller's own run took, 0 when it took every result from the kept ones). The caller's TEST_WAIT, TEST_RUN and
# TEST_FREE are kept (testrec()). The output of a run that failed or ran out of time is kept in the state folder
# (probeout()) before the worktree goes; a failure taken from the kept ones holds it there, or runs again with none.
# Only matching passes of the failing files and candidate controls can affect the verdict.
mainhits() ( # <worktree> <units> <controls>
  set -o pipefail
  local mode fc skip f TC_CMD CONVEYOR_DEPS_LINKS
  packget test.cache mode test.fileCommand fc || return 1
  [ "$mode" = manifest ] && [ -n "$fc" ] || return 0
  skip=$(tc_nocache) && CONVEYOR_DEPS_LINKS=$(tc_links "$1") && TC_CMD=$(fullcmdkey "$1" "test.fileCommand: $fc") || return 1
  jq -rn --slurpfile u <(printf '%s' "$2") --slurpfile c <(printf '%s' "$3") '([$u[0][].file] + $c[0]) | unique[]' |
    while IFS= read -r f; do
      [[ $'\n'$skip$'\n' != *$'\n'"$f"$'\n'* ]] || continue
      if tc_check "$1" "$f"; then printf '%s\n' "$f"; fi
    done
)
MAINPROBE=${STATE%/*}/mainprobe.json
mainprobe() { # <name> <units, json> <units no control is taken from, json> <other files, json> <a commit with the units' files>
  local mwt=$CARDS/mainrun/$1 out='' rc='' s=0 lim k l f lk=() o='' got='{}' ur ua gone=() p=${ctl:-[]} w=${TEST_WAIT-} r=${TEST_RUN-} fr=${TEST_FREE-} dk
  local pick='$h[0] as $h | $u[0] as $u | $c[0] as $c | [$c | arrays[] | strings | select(($h == [] or IN($h[])) and (IN($u[].file) | not))] | unique'
  mf=null; m=null; hits='[]'; cf='[]'; mp='[]'
  sha=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) \
    || { sha=''; echo "conveyor: card $1: its failing cases could not be run on main: the commit of main could not be read" >&2; return 1; }
  while IFS= read -r f; do
    ! { [ -n "$5" ] && git cat-file -e "$5:$f" && ! git cat-file -e "$sha:$f"; } 2>/dev/null || gone+=("$f")
  done < <(jq -r '[.[].file] | unique[]' <<<"$2")
  ur=$(jq -c '[.[] | select(.file | IN($ARGS.positional[]) | not)]' --args "${gone[@]}" <<<"$2") || ur='[]'
  [ "$ur" != '[]' ] || { mf='{"files":[]}'; return 0; }
  # A lock that cannot be taken is left out: that file's run is not shared.
  mkdir -p "$MAINPROBE.locks" 2>/dev/null
  while read -r k; do
    { exec {l}>>"$MAINPROBE.locks/$k"; } 2>/dev/null || continue
    if flock "$l"; then lk+=("$l"); else exec {l}>&-; fi
  done < <(jq -r '[.[].file] | unique[]' <<<"$ur" | while IFS= read -r k; do printf '%s' "$k" | cksum; done | cut -d' ' -f1 | sort -un)
  dk=$(probekey); ua=$ur
  o=$(jq -ce --arg s "$sha" --arg d "$dk" 'objects | select(.sha == $s and .deps == $d)' "$MAINPROBE" 2>/dev/null) \
    && hits=$(jq -c '.hits' <<<"$o") && ctl=$(jq -cn --slurpfile h <(printf '%s' "$hits") --slurpfile u <(printf '%s' "$3") --slurpfile c <(printf '%s' "$p") "$pick") \
    && got=$(jq -c --slurpfile u <(printf '%s' "$ur") --slurpfile c <(printf '%s' "$ctl") '.files as $fs | [$u[0][].file | select($fs[.] and ($c[0] - $fs[.].ctl == []))] | unique | map({key: ., value: $fs[.].res}) | from_entries' <<<"$o") \
    && f=$(jq -c --slurpfile g <(printf '%s' "$got") '[.[] | select(.file | IN($g[0] | keys[]) | not)]' <<<"$ur") && ur=$f \
    && mp=$(jq -c --slurpfile g <(printf '%s' "$got") '.files as $fs | [$g[0] | keys[] as $f | $fs[$f].ok[]? | {file: $f, case: .}]' <<<"$o") || { got='{}'; hits='[]'; mp='[]'; }
  ! jq -e 'any(.[]; . != null)' <<<"$got" >/dev/null 2>&1 || probeout "$sha" || { ur=$ua; got='{}'; hits='[]'; mp='[]'; }
  if [ "$ur" = '[]' ]; then
    mf=$(jq -c '{files: [.[] | values]}' <<<"$got"); cf='[]'; rc=$(jq -r 'if any(.[]; . != null) then 1 else 0 end' <<<"$got")
    echo "conveyor: card $1: its failing cases ran on main at ${sha:0:12} already: their verdicts are that run's" >&2
  elif out=$({ git worktree remove --force "$mwt" 2>/dev/null; rm -rf "$mwt" "$mwt".*; git worktree prune; mkdir -p "${mwt%/*}" \
      && git worktree add -q --detach "$mwt" "$sha" && deps "$mwt"; } 2>&1 < /dev/null) \
    && { hits=$(mainhits "$mwt" "$ur" "$p" | jq -cRn '[inputs | select(. != "")]') || { echo "conveyor: could not check main's test cache. The failing files run without saved passes." >&2; hits='[]'; }
      ctl=$(jq -cn --slurpfile h <(printf '%s' "$hits") --slurpfile u <(printf '%s' "$3") --slurpfile c <(printf '%s' "$p") "$pick" 2>/dev/null) || ctl='[]'; } \
    && jq -rn --slurpfile u <(printf '%s' "$3") --slurpfile um <(printf '%s' "$ur") --slurpfile ctl <(printf '%s' "$ctl") --slurpfile o <(printf '%s' "$4") \
      '$u[0] as $u | $um[0] as $um | $ctl[0] as $ctl | ($o[0] - [$u[].file] - $ctl | .[] | "pass\t\(.)"),
      ($um[] | if .case == null then "fail\t\(.file)" else "fail\t\(.file)\t\([.case] | @tsv)" end), ($ctl[] | "fail\t\(.)")' > "$mwt.rerun"; then
    # Its limit (issue 420): the card's own (testTimeout), never none, kept by timeout itself (TEST_HARD), as a
    # runner waiting for a whole-suite turn stops the run's clock. Each failing file runs alone through
    # test.fileCommand, as the card's own run does, once however many of its cases failed. With none set, it runs
    # the way the pack's test command runs it (TEST_PACKONLY: testlist.sh nofilecmd(), #1275), never with Conveyor's
    # own runner: a file that fails only there is not main's. When the test command cannot be given one file,
    # nothing runs on main (<worktree>.stop), and each failure is the card's.
    lim=$(mainlim)
    awk -F'\t' -v OFS='\t' '$1 != "fail" { print; next } !s[$2]++ { print "fail", $2 }' "$mwt.rerun" > "$mwt.rerun.new" && mv -f "$mwt.rerun.new" "$mwt.rerun"
    s=$SECONDS; CONVEYOR_TEST_ONESLOT=1 scoped TEST_PACKONLY 1 scoped TEST_HARD "$lim" tests "$mwt" test.fileCommand alone; rc=$?; s=$((SECONDS - s))
    # A run that passed failed nothing (testfails() names a command that wrote no log as a file whatever its exit);
    # one that did not run (<worktree>.stop) ran nothing on main, and is not kept.
    if [ -s "$mwt.stop" ]; then mf=null; echo "conveyor: card $1: its failing cases did not run on main: $(head -n 1 "$mwt.stop")" >&2; elif [ $rc = 0 ]; then mf=$(testfails "$mwt.test" 0 | jq -ce 'objects | .files = []') || mf='{"files":[]}'; else mf=$(testfails "$mwt.test" "$rc") || mf=null; fi
    [ "$mf" = null ] || mp=$(jq -c --argjson p "$mp" --argjson z "$(okempty "$mwt")" '$p + ([(.passed // [])[] | {file: ., case: null}] + [((.okcases // []) + (.passcases // []))[] | .file as $f | .cases[]? | {file: $f, case: .}] | map(select(.file | IN($z[]) | not))) | unique' <<<"$mf") || mp='[]' # z: a file reported ok, not run (flaky.sh okempty(): #2139)
    # The controls that did not pass: each one the run did not end ok (failed, timed out or not run).
    [ $rc = 0 ] || cf=$(jq -c --slurpfile c <(printf '%s' "$ctl") '$c[0] as $c | [.passed // []] as $p | [$c[] | select(IN($p[0][]) | not)]' <<<"${mf:-null}" 2>/dev/null) || cf=$ctl
    [ "$mf" = null ] || [ "$cf" != '[]' ] || mainkeep "$1" "$ur" || :
    [ "$mf" = null ] || mf=$(jq -c --slurpfile g <(printf '%s' "$got") '.files += [$g[0][] | values]' <<<"$mf") || mf=null
    # Only a run that ran here has output to keep: results taken from the kept ones have none (issue 1688).
    [ $rc = 0 ] || probeout "$sha" "$mwt"
  else
    echo "conveyor: card $1: its failing cases could not be run on main: ${out:-the list of its run could not be made}" >&2
  fi
  [ "$ur" = '[]' ] || { git worktree remove --force "$mwt" 2>/dev/null; rm -rf "$mwt" "$mwt".*; rmdir "${mwt%/*}" 2>/dev/null; } # the folder, once no card's run is in it
  for l in "${lk[@]}"; do exec {l}>&-; done
  TEST_WAIT=$w; TEST_RUN=$r; TEST_FREE=$fr
  [ -z "$rc" ] || m=$(jq -cn --arg sha "$sha" --argjson s "$s" --argjson rc "$rc" '{sha: $sha, sec: $s, exit: $rc}')
}
# Keeps in $MAINPROBE, under a lock of its own, the results of mainprobe()'s run of <units> (its sha, dk, hits, ctl,
# mf, mp): those of a file mainhits() names, that ran out of time (testfails() stopped, which holds timeout's file too), that still waited for temp space then (waiting) or that did not start
# for want of room in the temp space (testfails() host: kept, it was a pass for the next probe, #1662) are not kept. Results at main's kept commit and
# dependency state are added to the kept ones; those of another commit or state replace them only while it is main's commit.
mainkeep() { # <name> <units, json>
  local k
  { exec {k}>>"$MAINPROBE.lock"; } 2>/dev/null && flock "$k" || { echo "conveyor: card $1: its run on main could not be kept for the other cards" >&2; return 1; }
  jq -cn --slurpfile o <(jq -ce objects "$MAINPROBE" 2>/dev/null) --arg s "$sha" --arg d "${dk-}" --arg now "$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)" \
    --slurpfile u <(printf '%s' "$2") --slurpfile h <(printf '%s' "$hits") --slurpfile c <(printf '%s' "$ctl") --slurpfile m <(printf '%s' "$mf") --slurpfile p <(printf '%s' "${mp:-[]}") \
    '($o[0] // {}) as $o | $h[0] as $h | $m[0] as $m
      | ([$u[0][].file] | unique - $h - ($m.stopped // []) - ($m.waiting // []) - ($m.host // []) | map({key: ., value: {ctl: $c[0], res: (. as $f | first($m.files[]? | select(.file == $f)) // null), ok: [. as $f | $p[0][] | select(.file == $f) | .case]}}) | from_entries) as $new
      | if $o.sha == $s and $o.deps == $d then $o | .files += $new elif $s == $now then {sha: $s, deps: $d, hits: $h, files: $new} else empty end' > "$MAINPROBE.new" \
    && { [ ! -s "$MAINPROBE.new" ] || mv -f "$MAINPROBE.new" "$MAINPROBE"; } || echo "conveyor: card $1: its run on main could not be kept for the other cards" >&2
  rm -f "$MAINPROBE.new"; exec {k}>&-
}
# The output of a run on main (mainprobe()) that failed or ran out of time, kept so why it did can be read after its
# worktree is gone (issue 1688): <worktree>.test and its logs (<worktree>.testlog) go to
# $MAINPROBEOUT/<main's commit>/<the run's name>.test and .testlog. The output of an earlier run of that name at that
# commit is never replaced: it may be the only output of a failure that later runs took from the kept results
# (mainkeep()), so the run is kept as <the run's name>.<n> (n: 1, 2 and so on, the first free). Each other commit's
# kept output is removed here once main is not at that commit and its entry in the main-red record is not open
# (redopen(): its fix card landed or closed), or, for a commit with no entry, once no entry in the record is open.
# Output a caller holds is never removed (review E6): the run's caller (verdicts(), mainwait()), or, given no worktree, a
# caller that took its failures from the kept results (mainprobe(); it fails with none kept), holds it (a shared lock on
# <commit's folder>/.hold, fd PROBEHOLD) until its entry is made (mainred()) and it lets go (probelet()). One writer.
MAINPROBEOUT=${STATE%/*}/mainprobe-out
probeout() { # <main's commit> <worktree of the run>
  local k d s c h now w=${2-} n i=0 op=''
  { exec {k}>>"$MAINPROBEOUT.lock"; } 2>/dev/null && flock "$k" || { echo "conveyor: the output of the run on main in ${w##*/} could not be kept" >&2; return 1; }
  d=$MAINPROBEOUT/$1; n=${w##*/}; [ -n "$w" ] || { [ -d "$d" ] && probelet && { exec {PROBEHOLD}>>"$d/.hold"; } 2>/dev/null && flock -s "$PROBEHOLD" || { probelet; exec {k}>&-; return 1; }; exec {k}>&-; return 0; }
  while [ -e "$d/$n.test" ] || [ -e "$d/$n.testlog" ]; do i=$((i + 1)); n=${w##*/}.$i; done
  mkdir -p "$d" && { [ ! -e "$w.test" ] || mv -f "$w.test" "$d/$n.test"; } && { [ ! -e "$w.testlog" ] || mv -f "$w.testlog" "$d/$n.testlog"; } \
    || echo "conveyor: the output of the run on main in ${w##*/} could not be kept in $d" >&2
  probelet; { exec {PROBEHOLD}>>"$d/.hold"; } 2>/dev/null && { flock -s "$PROBEHOLD" || probelet; } || PROBEHOLD=''
  now=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || now=''
  for d in "$MAINPROBEOUT"/*/; do
    s=${d%/}; s=${s##*/}
    [ -d "$d" ] && [ "$s" != "$1" ] && [ "$s" != "$now" ] || continue
    h=''; { exec {h}>>"$d.hold"; } 2>/dev/null && flock -n -x "$h" || { [ -z "$h" ] || exec {h}>&-; continue; }; exec {h}>&- # held: it stays
    if c=$(jq -re --arg s "$s" 'first(.reds[]? | select(.sha == $s) | .card // "")' "$MAINRED" 2>/dev/null); then redopen "$c" || rm -rf "$d"; continue; fi
    # No entry of its own: its failure may be one that an open entry of an earlier commit holds (mainred() makes no
    # entry for it then), so it stays while any entry is open (review E4).
    [ -n "$op" ] || { op=n; while read -r c; do redopen "$c" && { op=y; break; }; done < <(jq -r '.reds[]? | .card // ""' "$MAINRED" 2>/dev/null); }
    [ "$op" = y ] || rm -rf "$d"
  done
  exec {k}>&-
}
probelet() { [ -z "${PROBEHOLD:-}" ] || exec {PROBEHOLD}>&-; PROBEHOLD=''; } # lets go of probeout()'s hold (PROBEHOLD)
# The state of the dependency folders a run on main is given (deps(), lib/push.sh: each path of the pack's
# linkFromMain, linked from the main checkout), for mainprobe(): of each, p_filekey() of the folder itself in the main
# checkout (its times to the nanosecond and inode) and the newest ctime of anything under it, a line each, or
# `none <path>` when it is not there. An install that makes the folder again (npm ci), adds or takes out a package in
# it, or a write, restore or delete of one file deep in it changes the state (no program sets a ctime back).
depkey() {
  local ps p
  packget linkFromMain ps 2>/dev/null || ps='[]'
  while IFS= read -r -d '' p; do
    p_filekey "$MAIN/$p" || { echo "none $p"; continue; }
    find -H "$MAIN/$p" -printf '%C@\n' 2>/dev/null | sort -n | tail -n 1
  done < <(jq -j '.[]? | strings | "\(.)\u0000"' <<<"$ps" 2>/dev/null)
}
# The key of mainprobe()'s kept results: depkey() and the format of those results. Raise the format's number in a change
# to how testfails() reads a run or to what mainkeep() keeps: a kept result of the old format is then never read. Not
# the engine's commit (RAN): samecode() (lib/install.sh) moves it on a commit that changes no engine code, and a
# documentation-only update would run main's tests again for nothing.
probekey() { depkey; printf 'format 4\n'; }
# The machine hold (issue 221): a case that failed on main as on the card, though its inputs did not change since it
# last passed (mainhits()), or while every control (verdicts()) that ran beside it on the same slot failed
# and no change to main explains it (mainchanged(), issue 1613), is the machine's (verdicts(): machine), not main's. $MACHINEHOLD keeps
# {since, card, sha, controls, cases}: when the hold began, the card and main's commit that found it, the test files
# that must pass on main again (the controls that failed, and the failing files that passed before with the same
# inputs) and the cases. While it stands the loop picks no card (machineheld(), run()) and a card whose failures are the machine's waits for it to go
# (holdwait()), unless the repair lane passes it (repairlane()); health shows it (machineHold), which wakes the Foreman once. A hold found while one stands adds its
# files and cases to it, its since kept. One writer at a time (a lock of its own).
machinehold() { # <card> <main's commit> <the files, json> <the cases, json>
  local lock
  { exec {lock}>>"$MACHINEHOLD.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the machine hold could not be locked: the loop is not held" >&2; return 1; }
  jq -cn --slurpfile o <(jq -ce objects "$MACHINEHOLD" 2>/dev/null) --arg c "$1" --arg s "$2" --slurpfile f <(printf '%s' "$3") --slurpfile k <(printf '%s' "$4") \
    '$f[0] as $f | $k[0] as $k | ($o[0] // {since: (now | todate), card: $c, sha: $s, controls: [], cases: []}) | .controls = (.controls + $f | unique) | .cases = (.cases + $k | unique)' \
    > "$MACHINEHOLD.new" && mv -f "$MACHINEHOLD.new" "$MACHINEHOLD" || { exec {lock}>&-; echo "conveyor: the machine hold could not be written: the loop is not held" >&2; return 1; }
  exec {lock}>&-
}
# What the loop says while the machine hold stands, nothing when none does: the files that must pass on main again,
# and the failing cases (issue 1613: the controls alone did not say which case the hold is for).
machineheld() {
  [ -s "$MACHINEHOLD" ] || return 0 # no hold: no jq on each check (#1542)
  jq -re 'objects | "the machine fails \(.controls | join(", ")) on main, with no change to main that explains it (found by card \(.card) at \(.sha[0:12]), since \(.since)\(if (.cases // []) == [] then "" else "; failing: \(.cases | join(", "))" end)): no card is picked until they pass again"' "$MACHINEHOLD" 2>/dev/null || :
}
# The loop's look at the hold (run()), at most once every POLL seconds while it stands: the hold's files run on main as it is now, in a
# worktree of its commit ($CARDS/mainrun/machine), on a test slot, each alone through test.fileCommand, its list
# naming each as `fail`. When they all pass the hold goes, unless
# files were added to it meanwhile, and the loop picks again; the cards on hold run their test step again.
machineprobe() {
  local h wt=$CARDS/mainrun/machine sha rc=1 lock
  h=$(jq -ce objects "$MACHINEHOLD" 2>/dev/null) || return 0
  if sha=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) \
    && { git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt" "$wt".*; git worktree prune; mkdir -p "${wt%/*}" \
      && git worktree add -q --detach "$wt" "$sha" && deps "$wt"; } > /dev/null 2>&1 < /dev/null \
    && jq -r '.controls[] | "fail\t\(.)"' <<<"$h" > "$wt.rerun"; then
    tests "$wt" test.fileCommand alone; rc=$?
  fi
  git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt" "$wt".*; rmdir "${wt%/*}" 2>/dev/null
  [ $rc = 0 ] || return 1
  { exec {lock}>>"$MACHINEHOLD.lock"; } 2>/dev/null && flock "$lock" || return 1
  [ "$(jq -c .controls "$MACHINEHOLD" 2>/dev/null)" != "$(jq -c .controls <<<"$h")" ] || rm -f "$MACHINEHOLD" "$MACHINEHOLD.lane"
  exec {lock}>&-
}
# A card whose failures are the machine's (verdicts(): machine, and none the card's) waits in its test step until the
# hold goes (machineprobe()), its live record saying so and brought up to date as it waits, and <worktree>.idle
# standing, as for a red main (mainwait()). Given lane, it waits for the repair lane (repairlane()) too: it ends as
# soon as no other card holds the lane, so that the card is tested and judged again.
holdwait() { # <worktree> [lane]
  local at h; at=$(date -u +%FT%TZ)
  while [ -e "$MACHINEHOLD" ]; do
    h=''; [ -z "${2:-}" ] || { h=$(repairholder); [ -n "$h" ] || break; }
    jq -cn --arg at "$at" --arg c "$(machineheld)" --arg h "$h" '{step: "test", at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null,
      action: (if $h == "" then "waiting for the machine: \($c)" else "waiting for the repair lane: card \($h) is judged by the controls; \($c)" end)}' > "$1.live.tmp" 2>/dev/null && mv -f "$1.live.tmp" "$1.live"
    : > "$1.idle"; sleep "$LIVE"
  done
  rm -f "$1.live" "$1.idle"
}
# card()'s wait for the machine hold or the repair lane (mainred.sh holdwait()), its seconds added to card()'s mainsec, as
# mainwaited() (card.sh) adds a wait for main: the landed line's waitSec counts it, so the drift watch does not count it as work.
# The same seconds are noted as the card's wait machine (waitnote(), lib/records.sh; the worktree is $CARDS/<card>).
holdwaited() { # <worktree> [lane]
  local hw=$SECONDS; holdwait "$@"; mainsec=$((mainsec + SECONDS - hw))
  [ $((SECONDS - hw)) = 0 ] || waitnote "${1##*/}" machine "$((SECONDS - hw))" || :; }
# The repair lane (issue 222). While the machine hold stands, a card whose failures are the machine's (verdicts():
# machine, none the card's) may be a fix of the test step itself, which its own test step, run under the running
# engine's harness, cannot pass. One card at a time takes the lane (<machine hold>.lane: {card, pid, started}, its
# card's process; the lane is free when no live process holds it) and is judged by the hold's files instead
# (repairproof()). A card that the lane passes lands; it keeps the lane until its process ends. A card that it does
# not pass gives the lane up and waits for the hold to go (holdwait()). A card that finds the lane held waits until
# it is free (holdwait() lane). Exit 0 when the card repairs the machine (REPAIRED says how), 1 when it does not
# (REPAIRED says why), 2 when another card holds the lane. Called in the card's own process, never in $(...).
repairlane() { # <card> <worktree>
  local lock h r=2 me=$BASHPID st # me: this process; $BASHPID read inside $(...) is the substitution's own
  REPAIRED=''
  { exec {lock}>>"$MACHINEHOLD.lock"; } 2>/dev/null && flock "$lock" || return 2
  if h=$(repairholder) && { [ -z "$h" ] || [ "$h" = "$1" ]; } && st=$(p_started "$me") && [ -n "$st" ]; then
    jq -cn --arg c "$1" --argjson p "$me" --arg s "$st" '{card: $c, pid: $p, started: $s}' > "$MACHINEHOLD.lane.new" \
      && mv -f "$MACHINEHOLD.lane.new" "$MACHINEHOLD.lane" && r=0
  fi
  exec {lock}>&-
  [ $r = 0 ] || return 2
  repairproof "$1" "$2" && return 0
  { exec {lock}>>"$MACHINEHOLD.lock"; } 2>/dev/null && flock "$lock" && { [ "$(repairholder)" != "$1" ] || rm -f "$MACHINEHOLD.lane"; exec {lock}>&-; }
  return 1
}
# The card that holds the repair lane; nothing when it is free (no lane, or its holder's process has ended).
repairholder() {
  local h
  h=$(jq -r 'objects | "\(.card)\t\(.pid)\t\(.started)"' "$MACHINEHOLD.lane" 2>/dev/null) && [ -n "$h" ] || return 0
  IFS=$'\t' read -r -a h <<<"$h"
  ! p_alive "${h[1]}" "${h[2]}" || printf '%s\n' "${h[0]}"
}
# The repair lane's judgement of a card (repairlane()), in the shape of bugproof.sh redproof(): the files of the machine hold run
# in a worktree of the commit the card was built on (its HEAD), $CARDS/mainrun/<card>.repair, each named `fail` in
# the run's list, each alone through the pack's test.fileCommand (else Conveyor's own runner: testlist.sh ownrunner()): first without the card's change, where they must
# fail, then with it staged, where they must pass. The run without the change must fail with a control its logs
# (testfails()) name failed or out of time: a run that fails for another reason (one that stops before any file runs)
# proves nothing. The run with the change must name every control passed and at least one case that passed (passcases):
# each file's run that exits 0 is logged ok (filecmd()), so a harness that ends each run at once with exit 0 would pass
# without running a case. Then the card's changed tests run in its own worktree (each alone, as its
# test step runs them: listcmd(), and no list of earlier passes), and must pass. Each of the three runs is a clean one
# (cleanrun()). The control runs are given none of the card's test files (CONVEYOR_TEST_FILELIST empty, as on main's run,
# verdicts()): a pack's test.fileCommand that runs each file that list names would fail the control's own run on a
# file the change adds, which this commit lacks, and that failure be taken for the control's. Sets REPAIRED: what the runs showed.
# A pass writes <worktree>.uncovered from the clean run of the card's changed tests (testlist.sh uncovered()).
# shellcheck disable=SC2034 # REPAIRED is read by card() (lib/card.sh)
repairproof() { # <card> <worktree>
  local mwt=$CARDS/mainrun/$1.repair cj cs sha='' out cmd rc=1 brc=0 t0 LISTNONE='' TEST_GIVEN='' RUNOFF='' TEST_CASES='' TEST_FILES=''
  cj=$(jq -ce 'objects | .controls | select(length > 0)' "$MACHINEHOLD" 2>/dev/null) || { REPAIRED="the machine hold names no file to run"; return 1; }
  cs=$(jq -r 'join(", ")' <<<"$cj")
  if ! packget test.fileCommand cmd 2>/dev/null; then REPAIRED="the pack's test.fileCommand could not be read"
  elif [ -z "$cmd" ] && ! cmd=$(mapfile -t fl < <(jq -r '.[]' <<<"$cj"); ownrunner "$2" "${fl[@]}"); then REPAIRED=$(narrowstop "$cmd")
  elif cmd=$(filecmd "$cmd") && sha=$(git -C "$2" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) \
    && out=$({ git worktree remove --force "$mwt" 2>/dev/null; rm -rf "$mwt" "$mwt".*; git worktree prune; mkdir -p "${mwt%/*}" \
      && git worktree add -q --detach "$mwt" "$sha" && deps "$mwt"; } 2>&1 < /dev/null) \
    && jq -r '.[] | "fail\t\(.)"' <<<"$cj" > "$mwt.rerun"; then
    cleanrun "$mwt" "$cmd" "$mwt.rerun" || brc=$?
    if [ "$brc" = 0 ]; then
      REPAIRED="$cs passed on main's code at ${sha:0:12} without the change in a clean harness, so the change repairs nothing there"
    elif ! testfails "$mwt.test" "$brc" | jq -e --argjson c "$cj" '[.files[]?.file, .timeout.file?] as $f | any($c[]; IN($f[]))' >/dev/null 2>&1; then
      REPAIRED="the run on main's code at ${sha:0:12} without the change failed, but its logs do not say that $cs failed in it, so it proves nothing"
    elif ! out=$(git -C "$2" diff --cached --binary --no-renames HEAD | git -C "$mwt" apply --index 2>&1); then
      REPAIRED="the change could not be applied to main's code at ${sha:0:12}, so $cs did not run with it: ${out:0:400}"
    elif ! cleanrun "$mwt" "$cmd" "$mwt.rerun"; then
      REPAIRED="$cs still failed with the change in a clean harness"
    elif ! testfails "$mwt.test" 0 | jq -e --argjson c "$cj" '.passed as $p | all($c[]; IN($p[])) and ([.passcases[]?.cases[]?] != [])' >/dev/null 2>&1; then
      REPAIRED="the run with the change passed, but its logs do not say that $cs passed in it"
    # A change linked to no test file runs none (listcmd()), and one whose list cannot be made stops with why
    # (<worktree>.stop).
    elif ! { rm -f "$2.stop"; t0=$(date +%s); listcmd "$2" 2>"$2.test" &&{ [ -n "$LISTNONE" ] || cleanrun "$2" "$LISTCMD"; }; }; then
      if [ -s "$2.stop" ]; then REPAIRED="$cs failed on main's code at ${sha:0:12} without the change and passed with it, but the card's changed tests did not run: $(<"$2.stop")"
      else REPAIRED="$cs failed on main's code at ${sha:0:12} without the change and passed with it, but the card's changed tests failed in a clean harness"; fi
    else
      REPAIRED="repair lane: $cs failed on main's code at ${sha:0:12} without the change and passed with it, and the card's changed tests passed, each in a clean harness"; rc=0
      # The card's test line (card.sh, testrec()) gives the coverage of this clean run, read from the reports written
      # since it began (testlist.sh uncovered()), not that of the card's earlier run the machine held: R137.
      uncovered "$2" "$t0"
    fi
  else
    REPAIRED="$cs could not be run on main's code at ${sha:-a commit that could not be read}: ${out:0:400}"
  fi
  git worktree remove --force "$mwt" 2>/dev/null; rm -rf "$mwt" "$mwt".*; rmdir "${mwt%/*}" 2>/dev/null # the folder, once no card's run is in it
  return $rc
}
# One run of <command> in <worktree> in a clean harness (repairproof()): a session of its own (p_setsid), no file
# descriptor above 2 of the loop's (closefds), and a minimal environment: the loop's PATH, HOME, USER, LOGNAME, LANG,
# LC_ALL, TMPDIR and XDG_CONFIG_HOME, the card's mark (CONVEYOR_CARDRUN: leftin(), lib/stuck.sh), core.fsmonitor=false (nofsmonitor()), the run's git config (testgit()), and the variables a run is given (README.md), with the load factor
# (CONVEYOR_LOAD_FACTOR: loadfactor(), lib/loadfactor.sh) as testonce() gives it. CONVEYOR_TEST_SLOTS names the
# worktree's own conveyor/lib/slots.sh when it has one (the engine's own repository: the harness the change may
# repair), else the running engine's. It holds no test slot of the loop's: the runners take their own. Output in
# <worktree>.test, progress logs in <worktree>.testlog; exit as the command's, under the test timeout times the load
# factor (LOADSCALE, lib/testrun.sh), as testclock() scales a card's run: each file's own limit is scaled (filecmd()).
cleanrun() { # <worktree> <command> [<list>]
  local lib=$HERE/lib e=() g=() v pid rs='' l='' lf lim priority=()
  p_nice priority
  [ ! -f "$1/conveyor/lib/slots.sh" ] || lib=$1/conveyor/lib
  for v in PATH HOME USER LOGNAME LANG LC_ALL TMPDIR XDG_CONFIG_HOME CONVEYOR_CARDRUN; do [ -z "${!v+x}" ] || e+=("$v=${!v}"); done; GIT_CONFIG_COUNT='' nofsmonitor e # env -i drops the engine's core.fsmonitor=false (lib/nofsmonitor.sh)
  rm -rf "$1.testlog" "$1.report" "$1.testfiles"; mkdir "$1.testlog" 2>"$1.test" || return 1
  # The card's files go in a file, as testonce() gives them (CONVEYOR_TEST_FILELIST), not in one value of the environment.
  [ -z "${TEST_FILES:-}" ] || { printf '%s\n' "$TEST_FILES" > "$1.testfiles" && l=$1.testfiles; } || return 1
  # A suite runner on <list> is taken off it (testlist.sh runnersoff(), #382); a list so left with no `fail` line runs nothing.
  # The output names each, with those listcmd() took off its command's list (RUNOFF).
  [ -z "${3:-}" ] || { rs=$(runnersoff "$3"); [ -z "$rs" ] || grep -q $'^fail\t' "$3" || { runnernote "$rs" > "$1.test"; return 1; }; }
  rs=$(printf '%s\n' "${RUNOFF:-}" "$rs" | grep . | sort -u)
  lf=$(loadfactor); lim=$(awk -v n="$TEST_TIMEOUT" -v f="$lf" "$LOADSCALE") || lim=$TEST_TIMEOUT
  printf '%s\n' "$lim" > "$1.limit" || return 1 # for the line that says the run timed out (testfails()), as testonce() keeps it
  # The run's git config, as testonce() gives it (testgit(), lib/testgit.sh; none with CONVEYOR_TEST_GIT_FSYNC=1): env -i drops GIT_CONFIG_GLOBAL.
  (cd "$1" && closefds && { [ "${CONVEYOR_TEST_GIT_FSYNC:-}" = 1 ] || { testgit "$1.gitconfig" && g=("GIT_CONFIG_GLOBAL=$1.gitconfig"); }; } \
    && p_setsid env -i "${e[@]}" "${g[@]}" CONVEYOR_LOAD_LIVE="$(loadlive)" CONVEYOR_LOAD_FACTOR="$lf" CONVEYOR_TEST_SLOTS="$lib/slots.sh" CONVEYOR_TEST_LOG="$1.testlog" CONVEYOR_TEST_RERUN="${3:-}" \
    CONVEYOR_TEST_FILELIST="$l" CONVEYOR_TEST_CASES="${TEST_CASES:-}" timeout --kill-after=30 "$lim" "${priority[@]}" bash -c "$2") > "$1.test" 2>&1 < /dev/null &
  pid=$!
  watch $pid "$1.test" "$1.live" test; v=$?; runnernote "$rs" >> "$1.test"; rm -f "$1.gitconfig"; return $v
}
# One run of bugproof.sh redproof(): the cases <cases json> ([{name, file, files, case}], case "" for a file that failed naming no
# case; files, the files that define it, mainred()) alone in <worktree>, each a `fail` line of the run's list
# (CONVEYOR_TEST_RERUN), as verdicts() runs them on main. A case's result is under its file or, as a run names an
# engine case file's case under that file where an entry made before issue 214 named the runner, under one of its
# files. Prints the cases, each with its verdict: fail when the run's logs (testfails()) name it failed (or its file failed,
# for a file alone, or ran out of time); pass when they name it passed (a passed case's line under its file, as
# testfails() reads it; a file alone, when its file passed: a passing file whose named case did not run, as when the
# change renames it, is no proof of that case); none when they name neither. A command that writes no logs says only its exit, of every case: run
# through test.fileCommand (filecmd(), whose own log, `files`, is then the run's only one), its exit for each file,
# of every case of that file. A run that failed with no log and no output at all never started (tests() returned
# before its command ran: no slot, a refused check): none, of every case, not fail, so no proof reads it as main red.
redrun() { # <worktree> <cases json>
  local rc t=null
  # A case its entry names under a suite runner (SUITERUNNERS, which a card's list holds no line of: #382) runs under
  # its own files.
  names > /dev/null 2>&1 || :
  jq -r --arg rn "${SUITERUNNERS:-}" '($rn | split("\n")) as $rn | .[] | [.files[]? | select(IN($rn[]; .) | not)] as $own
    | if .case == "" then "fail\t\(.file)" elif IN($rn[]; .file) and $own != [] then ([.case] | @tsv) as $c | $own[] | "fail\t\(.)\t\($c)"
      else "fail\t\(.file)\t\([.case] | @tsv)" end' <<<"$2" > "$1.rerun"
  # With no test.fileCommand, the way the pack's test command runs a file, as verdicts() runs it (#1275); when that
  # cannot be given one file, nothing runs (<worktree>.stop), and the run names no case: none.
  rm -f "$1.test"
  scoped TEST_PACKONLY 1 tests "$1" test.fileCommand alone; rc=$?
  if [ -s "$1.stop" ]; then t='{}'; elif [ -n "$(testlogs "$1")" ]; then t=$(testfails "$1.test" "$rc" | jq -ce objects) || t='{}'; fi
  local ran=true; [ "$t" != null ] || [ $rc = 0 ] || [ -s "$1.test" ] || ran=false
  local own=false; ! testlogs "$1" | grep -qvxF "$1.testlog/files" || own=true # a log of the runner's own, beside filecmd()'s
  jq -c --slurpfile t <(printf '%s' "$t") --argjson rc "$rc" --argjson own "$own" --argjson ran "$ran" '$t[0] as $t | def of($x): . == $x.file or ($x.case != "" and IN($x.files[]?; .));
    map(. as $c | . + {verdict: (if $t == null then (if $rc == 0 then "pass" elif $ran then "fail" else "none" end)
    elif any($t.files[]?; (.file | of($c)) and ($c.case == "" or ($own | not) or any(.cases[]?; .name == $c.case))) or IN(($t.stopped? // [])[]; $c.file) then "fail"
    elif (($c.case == "" or ($own | not)) and any($t.passed[]?; . == $c.file)) or any(($t.okcases // []) + ($t.passcases // []) | .[]; (.file | of($c)) and any(.cases[]?; . == $c.case)) then "pass"
    else "none" end)}
    | if .verdict == "none" and .case != "" and any($t.passed[]?; of($c)) then .filePassed = true else . end
    | if .verdict != "pass" or $rc != 0 then . + {runExit: $rc} else . end)' <<<"$2"
}
# A case that fails on main (verdicts()) goes to the fix card of main's commit, a card with no GitHub issue (issue 0;
# the owner, 2026-11-15: 13 issues filed in 9 hours, three by one landing): one open card per broken main commit, holding
# every case that fails there. $MAINRED keeps {reds: [{sha, cases: [{case, file, by, files, last}], card}]}: by, the
# card that found the case; files, the case's files; last, the last commit that changed them ("%h %s"); card, the fix
# card, null until the loop picks it (redpick(); was, the cards `retry` gave back before it, first to last, also read from the retried table's picked lines of the commit, as an entry made before was has none). One writer at a time (a lock of its own). A case found failing on a
# commit that has an entry is added to it, while its card runs too (its brief and commit are made from the entry as
# they are made: redissue()); one an open fix card of an earlier commit holds (redopen()) starts nothing; else the
# commit gets an entry of its own, which the loop picks ahead of the queue. When the case's file is one file and the
# landing that broke it is known (given, as the push's run finds it: pushtests(), lib/push.sh; else brokeby(), when the case run alone passes on its parent: blamed(), issue 2174), the case's entry keeps it (landing: {sha, card, issue}), the brief names
# it, and the entry keeps the links its fix card commits (links: testlinks()). A case is the one an entry holds when
# their names are the same, or when the entry's name is of a runner of the case's file (`<runner>: <case>`, its files
# holding <its file>): an entry made when the engine's runner named its case files' cases as its own (before issue 214)
# is the case its case file names now.
mainred() { # <card> <case> <its file> <main's commit> [<the landing that broke it: "<sha> <card> <issue>">]
  mainredbatch "$1" "$4" "$2" "$3" "${5:-}"
}
# Only a push (serialized by the push lock) reports several distinct cases. Keep their attribution
# locks until publication. The subshell releases them on every exit. PUSHRED=1 (pushtests()) marks each case as a push's
# (push: true), which redpushdrop() (lib/redfix.sh) checks against main before a fix card starts. PUSHNAMES, {<file>:
# [<case>]}, gives the cases that failed in a file filed as a whole, which its entry keeps (failed: pushknown()).
mainredbatch() ( # <card> <commit> (<case> <file> <landing>)...
  local card=$1 commit=$2 lock rec pending=() changed='' i skip k rc=0
  export -n PUSHRED PUSHNAMES # not for the test runs of blamed()
  [ -n "$commit" ] || return 1
  shift 2
  while [ "$#" -gt 0 ]; do
    mainredprepare "$card" "$1" "$2" "$commit" "$3" || rc=1
    shift 3
  done
  [ ${#pending[@]} != 0 ] || return "$rc"
  mainredread || return 1
  for ((i=0; i<${#pending[@]}; i+=3)); do
    mainredcheck "${pending[i]}" "${pending[i+1]}" || return 1
    [ -z "$skip" ] || continue
    rec=$(jq -c --arg s "$commit" --slurpfile item <(printf '%s' "${pending[i+2]}") '$item[0] as $x |
      if any(.[]; .sha == $s) then map(if .sha == $s then .cases += [$x] else . end)
      else . + [{sha: $s, cases: [$x], card: null}] end | .[-100:]' <<<"$rec") || return 1
    changed=1
  done
  [ -n "$changed" ] || return "$rc"
  printf '{"reds":%s}\n' "$rec" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED" \
    || { echo "conveyor: main is red: $commit: the main-is-red record could not be written" >&2; return 1; }
  return "$rc"
)
mainredread() {
  { exec {lock}>>"$MAINRED.lock"; } && flock "$lock" || {
    echo "conveyor: the main-is-red record could not be locked for $commit" >&2
    return 1
  }
  rec='[]'
  [ -e "$MAINRED" ] || return 0
  rec=$(jq -ce '.reds | arrays' "$MAINRED") || { echo "conveyor: cannot read reds from $MAINRED" >&2; return 1; }
  redpushdrop # else an old entry that gets no card would keep a new failure of its file out
}
# Whether a case of an entry is <case> $c of <file> $f, $k its name in the file ("" for the file itself): same. covers:
# or it is the whole file, and $k is one of the cases that failed when it was filed (failed).
REDSAME='def same($c; $f; $k): .case == $c or ($k != "" and (.case | endswith(": " + $k)) and any(.files[]?; . == $f));
  def covers($c; $f; $k): same($c; $f; $k) or (.case == $f and any(.failed[]?; . == $k));'
# Check before discovery and again under the publication lock, against the latest record.
mainredcheck() { # <case> <file>
  local c
  skip=1
  k=${1#"$2: "}; [ "$k" != "$1" ] || k=''
  # After redclosed() releases this lock, a fresh failure starts a new entry without the cases that passed.
  c=$(jq -r --arg s "$commit" '.[] | select(.sha == $s) | .card // empty' <<<"$rec")
  if redconfirmed "$c"; then
    rec=$(jq -c --arg s "$commit" 'map(select(.sha != $s))' <<<"$rec") || return 1
  fi
  if ! jq -e --arg s "$commit" 'any(.[]; .sha == $s)' <<<"$rec" >/dev/null; then
    while read -r c; do redopen "$c" || continue; return 0
    done < <(jq -r --arg c "$1" --arg f "$2" --arg k "$k" "$REDSAME"'.[] | select(any(.cases[]; same($c; $f; $k))) | .card // ""' <<<"$rec")
  elif jq -e --arg s "$commit" --arg c "$1" --arg f "$2" --arg k "$k" "$REDSAME"'any(.[]; .sha == $s and any(.cases[]; same($c; $f; $k)))' <<<"$rec" >/dev/null; then
    return 0
  fi
  skip=''
}
# A landing given with a 4th word, links, broke the case once but may not be the cause now (pushrebroken(),
# lib/pushrun.sh): the entry keeps its links and does not name it.
mainredprepare() {
  local key attribution cmd='' t re f fs tf by s lc li only='' item
  # The test command itself (what testfails() names a run that wrote no log) is no case: it names no test to fix.
  ! { packget test.command cmd 2>/dev/null && [ "$2" = "$cmd" ]; } \
    || { echo "conveyor: main is red: the test command itself is no case, so it goes to no fix card" >&2; return 1; }
  # Nor is a document (.md, .txt, .rst; #367), nor a shared helper not named as a test (SHAREDJQ: a stub, mock; #3060): no test file (testpaths()), so no fix card could make it pass.
  [[ ! $3 =~ \.([Mm][Dd]|[Tt][Xx][Tt]|[Rr][Ss][Tt])$ ]] || { echo "conveyor: main is red: $3 is no test file, so it goes to no fix card" >&2; return 1; }
  ! jq -en --arg f "$3" "$SHAREDJQ"'$f | shared and (testname | not)' >/dev/null 2>&1 || { echo "conveyor: main is red: $3 is a shared test helper, no test file, so it goes to no fix card" >&2; return 1; }
  # Hold only this commit and case across discovery and blame, through insertion.
  key=$(printf '%s\0%s' "$4" "$2" | git hash-object --stdin) || return 1
  { exec {attribution}>>"$MAINRED.$key.lock"; } && flock "$attribution" || {
    [ -z "${attribution:-}" ] || exec {attribution}>&-
    echo "conveyor: main is red: cannot lock $2 at $4 for attribution" >&2
    return 1
  }
  # A duplicate must wait for redclosed() before deciding the existing card still owns it.
  local lock
  mainredread && mainredcheck "$2" "$3" || {
    [ -z "${lock:-}" ] || exec {lock}>&-
    return 1
  }
  exec {lock}>&-
  [ -z "$skip" ] || return 0
  # The case's file: a runner names its cases' failures as its own, so the test files at main's commit that define the
  # case (`t_<case>()`, `<case>()` or the name quoted), the named file alone when it is one of them; else the named
  # file (a failure naming no case, or one no test file defines).
  # The test files are those at that commit: its *.test.* files, by git's own glob, so a list of test files that fails
  # or is empty still searches them (#1066: the runner's case was not found in its case file), and those
  # testtracked() (lib/issues.sh) lists, the pack's tests.patterns, taken as paths, not globs.
  fs=()
  if [ -n "$k" ]; then
    re=$(sed 's/[][\\.*^$+?(){}|/]/\\&/g' <<<"$k")
    tf=(); mapfile -d '' -t tf < <(testtracked -z . "$4" 2>/dev/null)
    mapfile -t fs < <(git grep -lE -e "(^|[^[:alnum:]_])(t_)?${re}\\(\\)|['\"]${re}['\"]" "$4" -- '*.test.*' "${tf[@]/#/:(literal)}" 2>/dev/null | sed "s/^$4://")
    for f in "${fs[@]}"; do [ "$f" != "$3" ] || { fs=("$3"); break; }; done
  fi
  [ ${#fs[@]} -gt 0 ] || [ -z "$3" ] || fs=("$3")
  t=''; [ ${#fs[@]} = 0 ] || t=$(git log -1 --format='%h %s' "$4" -- "${fs[@]}" 2>/dev/null)
  by=null; [ -z "${5:-}" ] || { read -r s lc li only <<<"$5"; by=$(landingof "$s" "$lc" "$li" "${fs[0]:-$3}" | jq -ce objects 2>/dev/null) || by=null; }
  # A push searched its landings already (pushsearch()): with none named, no more runs look for one.
  if [ -z "${5:-}${PUSHRED:-}" ] && [ ${#fs[@]} = 1 ]; then
    by=$(brokeby "${fs[0]}" "$4" "$3" "$k" | jq -ce 'select(.sha)' 2>/dev/null) && blamed "$1" "$2" "$3" "$k" "$4" "$(jq -r .sha <<<"$by")" "${fs[@]}" || by=null
  fi
  item=$(jq -cn --arg c "$2" --arg f "$3" --arg by "$1" --arg t "$t" --arg p "${PUSHRED:-}" --arg only "$only" --slurpfile n <(printf '%s' "${PUSHNAMES:-null}") --slurpfile b <(printf '%s' "$by") --args '
    $b[0] as $b | {case: $c, file: $f, by: $by, files: $ARGS.positional, last: $t}
      + (if $p == "" then {} else {push: true} end)
      + (if $c == $f and ($n[0][$f] // []) != [] then {failed: $n[0][$f]} else {} end)
      + if $b == null then {} else (if $only == "" then {landing: ($b | {sha, card, issue})} else {} end) + {links: $b.links} end' \
    "${fs[@]}") || return 1
  pending+=("$2" "$3" "$item")
}
# The landing that broke a test file on main without its card running it (issue 598; mainred()): of main's commits up to
# <main's commit>, newest first, back to the last landing whose card's test step ran the file (its test lines name it in
# why or times, or say the whole engine suite ran, for an engine case file, or its ranCases name <case> under the file
# its run named it under: a run of only some cases of the file, issue 604; when <case> is given and the line's ranCases
# list the test file itself, its why or times stand for a run of those cases only, so they count only through ranCases;
# ranCases of any other file leave them as a whole run) and so passed it. A landing after it is named when it is the one
# commit since that changes a file (merges not counted, the commits they bring are; of several, nor one that changes only
# documents the test does not read: testdocs()), or of several still, the one that changes each file the test reads
# (testinputs()) that any other changes, and more: order shows no cause (issue 1720). Prints {sha, card, issue, links:
# {<file it changed>: [<test file>]} (landingof()), since: <the commit of the landing that ran <case>, or the whole file when no
# case is given>} for it, else {since} alone. Fails when no landing ran the file in the last TESTLINK_DEPTH commits (when
# it last passed is not known) or no landing is after it. Given <after>, a commit of main, it searches every commit after
# <after> in place of the last TESTLINK_DEPTH (verdicts(): did the case pass on main after an older break's landing,
# however many commits ago), and when a landing ran the file but none is after it, prints {since} alone.
TESTLINK_DEPTH=500
brokeby() { # <test file> <main's commit> [<the file its run named the case under> <case> [<after>]]
  local l s by='' ran='' card iss rn tx hit=() doc=()
  # The runners the test file names (a case file runs itself through its runner): a run before issue 214 named the
  # cases it ran of the engine's case files under their runner, conveyor/conveyor.test.sh.
  tx=$(git show "$2:$1" 2>/dev/null)
  rn=$(grep -oE '[A-Za-z0-9_.-]+\.test\.[A-Za-z0-9]+' <<<"$tx" | jq -cRn '[inputs] | unique') || rn='[]'
  l=$(stdb ask lines cards 2>/dev/null | jq -rs --arg f "$1" --arg r "${3:-}" --arg c "${4:-}" --argjson rn "${rn:-[]}" '(map(select(.step == "test")) | group_by(.card)
      | map({key: .[0].card, value: any(.[]; (.wholeSuite == true and ($f | startswith("conveyor/tests/")))
        or ($c != "" and any(.ranCases // {} | objects | to_entries[] | select(.key == $r or IN(.key | split("/")[-1]; $rn[])) | .value | arrays | .[]; . == $c))
        or (($c == "" or ((.ranCases | objects | .[$f] | arrays) // null) == null) and ((.why // {} | has($f)) or (.times // {} | has($f)))))}) | from_entries) as $ran
    | .[] | select(.step == "landed" and (.sha | type) == "string" and .sha != "") | "\(.sha) \(.card) \(.issue) \($ran[.card] // false)"' 2>/dev/null) || return 1
  while read -r s; do
    s=$(grep -m 1 "^$s " <<<"$l") || continue
    if [ "${s##* }" = true ]; then ran=${s%% *}; break; fi
    by=$s
  done < <(if [ -n "${5:-}" ]; then git rev-list "$5..$2"; else git rev-list -n "$TESTLINK_DEPTH" "$2"; fi 2>/dev/null)
  [ -n "$ran" ] && [ -n "$by${5:-}" ] || return 1
  # The commits since the pass that change a file (:/ leaves out empty ones), a commit pushed by hand among them.
  mapfile -t hit < <(git rev-list --no-merges --full-history -n 2 "$ran..$2" -- :/ 2>/dev/null)
  # Of several: no commit that changes only unread documents; then the one that changes every input any of them changes.
  if [ ${#hit[@]} -gt 1 ]; then
    mapfile -t doc < <(testdocs "$1" "$2" "$tx" 2>/dev/null)
    mapfile -t hit < <({ git rev-list --no-merges --full-history -n 2 "$ran..$2" -- :/ ':(top,exclude,icase)*.md' ':(top,exclude,icase)*.txt' ':(top,exclude,icase)*.rst'
      [ ${#doc[@]} = 0 ] || git rev-list --no-merges --full-history -n 2 "$ran..$2" -- "${doc[@]}"; } 2>/dev/null | sort -u)
    [ ${#hit[@]} -le 1 ] || mapfile -t hit < <(mapfile -t doc < <(testinputs "$1" "$2" "$tx" 2>/dev/null); git log --no-merges --full-history --format=@%H --name-only "$ran..$2" -- "${doc[@]}" 2>/dev/null | awk '/^@/ { c = substr($0, 2); n[c] = 0; next } NF && !((c, $0) in f) { f[c, $0]; n[c]++; if (!($0 in u)) { u[$0]; t++ } } END { for (c in n) if (n[c] == t) { w = c; k++ }; if (k == 1) print w }')
  fi
  [ ${#hit[@]} = 1 ] && by=$(grep -m 1 "^${hit[0]} " <<<"$l") || { jq -cn --arg r "$ran" '{since: $r}'; return; }
  read -r s card iss _ <<<"$by"
  landingof "$s" "$card" "$iss" "$1" | jq -c --arg r "$ran" '. + {since: $r}'
}
# Whether a change to main explains <test file>'s failure there (verdicts(): issue 1613): a commit since the last
# landing whose card's test step ran <case> (brokeby(): since; a landing that ran only other cases of the file does
# not count) changed the file, or a file the test map links to it (maplinked(), the map as main's commit has it).
# Fails when no landing in brokeby()'s depth ran the case, as when it last passed on main is then not known.
mainchanged() { # <test file> <main's commit> <worktree> [<case>]
  local since fs=()
  since=$(brokeby "$1" "$2" "$1" "${4:-}" 2>/dev/null | jq -re '.since | strings | select(. != "")' 2>/dev/null) || return 1
  mapfile -t fs < <(maplinked "$1" "$2" "$3")
  [ -n "$(git --literal-pathspecs diff --name-only --no-renames "$since" "$2" -- "$1" "${fs[@]}" 2>/dev/null)" ]
}
# The landing <sha> of <card> as mainred() keeps it (brokeby(), pushtests() in lib/push.sh): {sha, card, issue, links: {<file>: [<test file>]}} of the files it changed
# but the test file, a page (.md) only if the test's latest manifest read it (#2141), and for an engine case (conveyor/tests/*.test.sh) no page, hooks/, .claude/dashboard/ or Board test (.claude/scripts/__tests__/) file at all (#2170); of them, those that pass read or the test map gives (maplinked()), if any; else those in the test file's top folder, if any (a landing across disjoint folders does not put the test on each file it changed: #2170); else all.
landingof() { # <sha> <card> <issue> <test file>
  git diff-tree --no-commit-id --name-only --no-renames -r -z --root "$1" 2>/dev/null | tr '\0' '\n' | jq -cRn --arg s "$1" --arg c "$2" --arg n "$3" --arg f "$4" \
    --rawfile rd <(tc_allreads . | awk -F'\t' -v f="$4" '$3 == f { l = $0 } END { $0 = l; for (i = 4; i <= NF; i++) print $i }') --rawfile ar <(maplinked "$4" "$1" . 2>/dev/null) '[($rd, $ar) | [splits("\n") | select(. != "")]] as [$rd, $ar] | ($f | test("^conveyor/tests/[^/]+\\.test\\.sh$")) as $eng | (($f | capture("^(?<d>[^/]+/)").d) // null) as $d
    | [inputs | select(. != "" and . != $f and ((test("\\.[Mm][Dd]$") | not) or IN($rd[]; .)) and (($eng and test("\\.[Mm][Dd]$|^hooks/|^\\.claude/dashboard/|^\\.claude/scripts/__tests__/")) | not))] as $ch | [$ch[] | select(IN($rd[], $ar[]; .))] as $p | [$ch[] | select($d != null and startswith($d))] as $a | {sha: $s, card: $c, issue: ($n | tonumber? // $n), links: (if $p != [] then $p elif $a != [] then $a else $ch end | map({key: ., value: [$f]}) | from_entries)}'
}
# A main-red fix card (card()) stages its entry's links (mainred(): links) into .conveyor/test-links.json, beside the
# links there, to land with its fix; with a Card Spine (test.cardSpine) none, as no link adds a file to a card's list.
# STAGEDLINKS[<worktree>] keeps the links it staged, in the engine's process (no file a session can replace): none is
# staged twice (redbrief() calls this each step): a session's edit that takes one out stays, linksonly() reads it so.
testlinks() { # <card> <worktree>
  local add new f=$2/.conveyor/test-links.json old d
  ! spineon || return 0
  declare -gA STAGEDLINKS; d=${STAGEDLINKS[$2]:-null}
  # The link maps go in by file, not as arguments: one argument over 128 KiB fails to start jq on Linux.
  add=$(jq -c --arg c "$1" --slurpfile d <(printf '%s' "$d") '$d[0] as $d | reduce (.reds[]? | select(.card == $c) | .cases[] | .links // {} | to_entries[]) as $e ({}; .[$e.key] += $e.value)
    | with_entries(.value = (.value - ($d[.key] // []) | unique)) | with_entries(select(.value != []))' "$MAINRED" 2>/dev/null) || return 0
  [ "$add" != '{}' ] || return 0
  if old=$(p_read_worktree "$2" .conveyor/test-links.json); then
    old=$(jq -cse 'if length == 1 and (.[0] | type) == "object" then .[0] else empty end' <<<"$old" 2>/dev/null) \
      || { echo "conveyor: .conveyor/test-links.json could not be read" >&2; return 1; }
  else
    [ $? = 3 ] || { echo "conveyor: .conveyor/test-links.json could not be read" >&2; return 1; }
    old='{}'
  fi
  mkdir -p "${f%/*}" && new=$(jq -n --slurpfile a <(printf '%s' "$old") --slurpfile b <(printf '%s' "$add") '$a[0] as $a | $b[0] as $b
      | reduce ($b | to_entries[]) as $e ($a; .[$e.key] = ((.[$e.key] // []) + $e.value | unique))') \
    && printf '%s\n' "$new" | linkput "$2" && git -C "$2" add -- .conveyor/test-links.json \
    && STAGEDLINKS[$2]=$(jq -cn --slurpfile a <(printf '%s' "$d") --slurpfile b <(printf '%s' "$add") '$a[0] as $a | $b[0] as $b
      | reduce ($b | to_entries[]) as $e ($a // {}; .[$e.key] = ((.[$e.key] // []) + $e.value | unique))')
}
# Writes stdin as <worktree>'s .conveyor/test-links.json: first into a new file beside the worktree, outside it
# (mktemp: made only where no file is, under a name no process knows before), then renamed into place. A rename
# replaces a symlink or hard link a lingering session process put at the file, and never writes through it to a file
# outside the worktree (R133). The rename is made from inside .conveyor (cd -P), after a check that the folder entered
# is the worktree's own .conveyor and not a symlink's target: a session process that swaps .conveyor for a symlink after
# the check changes nothing, as the rename names the file from the folder the engine is in, not through the path
# (issue 1488). testlinks() reaches this write too, so the check is here. mv -T (GNU mv, first on PATH on macOS too:
# p_path()) replaces a test-links.json that is a symlink to a folder, and does not move the new file into that folder.
# With rm, it deletes the file in place of a write, from inside the same checked folder: linksonly() deletes it so, and
# a swap of .conveyor after its check does not make it delete a test-links.json outside the worktree.
linkput() { # <worktree> [rm]
  ( w=$(cd -P -- "$1" && pwd -P) && cd -P -- "$w/.conveyor" && [ "$(pwd -P)" = "$w/.conveyor" ] || exit 1
    [ "${2:-}" != rm ] || { rm -f -- test-links.json; exit; }
    t=$(mktemp "$w.links.XXXXXX") || exit 1
    { cat > "$t" && mv -fT -- "$t" test-links.json; } || { rm -f -- "$t"; exit 1; } )
}
# Whether the staged change of main-red fix card <card>'s worktree is only the links testlinks() stages (issue 323):
# its session made no change of its own. The links are staged again from main's copy of the file, with the links its
# entry holds now; the staged file must hold every link of main's copy and every link the engine staged before
# (testlinks(): STAGEDLINKS; with none, the engine staged no links and the change is the session's), and no link the new
# one lacks. So a case added to its entry during the build, whose links the new file has and the staged one not, still
# leaves the change links-only (R132), and a link the session took out does not. When the check fails, the staged
# file and STAGEDLINKS are put back as they were. The session wrote the worktree: a .conveyor that is a symlink is not
# taken, and each write is renamed into place, and the delete made, from inside the checked .conveyor (linkput()), so
# no write or delete follows a symlink or hard link the session left there to a file outside the worktree.
linksonly() { # <card> <worktree>
  local f=.conveyor/test-links.json b h e
  declare -gA STAGEDLINKS; e=${STAGEDLINKS[$2]-}
  [ -n "$e" ] && [ "$(git -C "$2" diff --cached --name-only --no-renames HEAD 2>/dev/null)" = "$f" ] && [ ! -L "$2/.conveyor" ] && [ -d "$2/.conveyor" ] \
    && b=$(git -C "$2" rev-parse -q --verify ":$f") || return 1
  unset 'STAGEDLINKS[$2]' # so testlinks() stages each link of the entry again
  if h=$(git -C "$2" show "HEAD:$f" 2>/dev/null); then printf '%s\n' "$h" | linkput "$2"; else h='{}'; linkput "$2" rm; fi \
    && git -C "$2" add -A -- "$f" && testlinks "$1" "$2" \
    && jq -en --slurpfile s <(git -C "$2" cat-file blob "$b") --slurpfile n <(git -C "$2" cat-file blob ":$f" 2>/dev/null || echo '{}') \
      --slurpfile e <(printf '%s' "$e") --slurpfile h <(printf '%s' "$h") '
      def within($a; $b): ($a | type) == "object" and all($a | to_entries[]; (.value | type) == "array" and .value - ($b[.key] // []) == []);
      $s[0] as $s | $e[0] as $e | $h[0] as $h | within($h; $s) and within($e; $s) and within($s; $n[0])' >/dev/null 2>&1 && return 0
  git -C "$2" cat-file blob "$b" | linkput "$2" && git -C "$2" add -- "$f"
  STAGEDLINKS[$2]=$e
  return 1
}
# The push block's entry (pushred()), the fix card's title (REDTITLE, redtitles()) and its issue (redissue()).
. "${BASH_SOURCE[0]%/*}/redfix.sh" || return 1
# A failure on main cannot account for unfinished cases. A retry can cover files left by failfast alone.
redcomplete() {
  jq -e --arg retry "${2:-}" '[.files[]? | select(any(.cases[]; .timedOut)) | .file] as $named
    | (if $retry == "retry" then (.notRun | type == "array" and length > 0) else (.notRun // []) == [] end) and
      (.waiting // []) == [] and ((.ownLimit // []) - $named == []) and
      (.timeout == null or (.timeout.file != null and
        ([.timeout.file, .stopped[]?] - (.ownLimit // []) == [])))' <<<"$1" > /dev/null
}
# Whether main is red at its commit now, whichever card asks: the main-red record (mainred.sh) holds an entry for main's
# commit, with a case, whose fix card is not landed or closed (redopen()). redhere() answers only for a card that waits
# on main: not a main-red fix card, and for a run limited by --only or a loop with a limit on its picks (no LOOPFIX) only
# while the fix card runs.
redmain() {
  local now out
  [ -s "$MAINRED" ] && now=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || return 1
  out=$(jq -r --arg s "$now" '[.reds[]? | select(.sha == $s)] | first // empty | (.card // ""), (.cases[].case)' "$MAINRED" 2>/dev/null) || return 1
  [ "$(wc -l <<<"$out")" -gt 1 ] && redopen "$(head -n 1 <<<"$out")" < /dev/null
}
# Whether a main-red fix card is open: not picked yet ("") or given back by `retry` (no line of it in the card
# records or the ended list: cardall(), lib/records.sh), on the belt or blocked; not when it landed or closed, its
# lines archived or not. Records that cannot be read count as not open: the pipe fails (pipefail, conveyor.sh) when
# cardall() does.
redopen() { # <card id, or "">
  [ -n "$1" ] || return 0
  cardall "$1" 2>/dev/null | jq -se 'any(.step | IN("landed", "closed")) | not' >/dev/null
}
# Under MAINRED.lock, keep the previous owners for both a normal pick and a hand landing.
redassign() { # <commit> <card> <reds array> [first card of a hand landing]
  local w
  w=$(pickretried | jq -sc --arg s "$1" 'map(select(.step == "picked" and .mainRed == $s) | .card | strings | select(. != ""))') &&
    jq -c --arg s "$1" --arg c "$2" --argjson w "$w" --arg branch "${4:-}" '{reds: map(if .sha == $s then
      .was = ((.was // []) + $w + [.card | strings | select(. != "")] | reduce .[] as $x ([]; if any(.[]; . == $x) then . else . + [$x] end))
      | (if .was == [] then del(.was) else . end)
      | (if $branch != "" then .branchCard = $branch else . end)
      | .card = $c else . end)}' <<<"$3" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED"
}
# Under the lock (pick()), ahead of the queue: the fix card of the oldest red main commit whose card is not picked yet
# or was given back by `retry` (mainred()); with REDONLY set (a commit: run.sh redfix(), issue 1688), that commit's
# card or none. Its picked line is titled as REDTITLE gives it ("Main is red: <cases>", or a push block's
# "Push blocked: <check> fails on main") and names main's commit
# (mainRed), and, when it takes the slot beyond the project's cap (BEYOND, run(): redfix()), says why (beyond); the
# record names the card; with the lanes (LANEOF, pick()), the line names its kind, red, and lane. Prints "<card> 0 false", `wait` when the machine holds it back, nothing when
# no commit waits for a card. With REDPROBE set, prints red when it would pick one and takes no card.
redpick() {
  local lock tl rec s c l p card='' o=() seen redheld=()
  [ -s "$MAINRED" ] || return 0
  { exec {lock}>>"$MAINRED.lock"; } 2>/dev/null || { echo "conveyor: the main-is-red record could not be locked; its fix card waits" >&2; return 1; }
  flock "$lock" || { exec {lock}>&-; echo "conveyor: the main-is-red record could not be locked; its fix card waits" >&2; return 1; }
  rec=$(jq -ce '.reds | arrays' "$MAINRED" 2>/dev/null) || rec='[]'
  # A document's case (.md, .txt, .rst), which an engine before #367 took for main red, goes, with an entry it leaves
  # with no case: no fix card could make it pass, and the cards that wait on it (mainwait()) run again. An entry whose
  # fix card is on the belt or blocked (it has lines, none landed or closed; records that cannot be read count as such)
  # stays whole: that card's brief and commit are made from it (redissue()). One given back by `retry` has no lines
  # (moveout(), lib/issues.sh): its entry loses the case, so it is not picked again for it. A card's lines are those of
  # the records and of the ended list (cardall(), lib/records.sh): one that ended and was archived is not given back.
  while IFS= read -r l; do
    c=$(cardall "$l" 2>/dev/null) && ! jq -se 'length > 0 and (any(.step | IN("landed", "closed")) | not)' <<<"$c" >/dev/null || o+=("$l")
  done < <(jq -r '.[] | select(any(.cases[]?; .file // "" | test("\\.(md|txt|rst)$"; "i"))) | .card | strings | select(. != "")' <<<"$rec")
  l=$rec # the record as read
  redpushdrop || { exec {lock}>&-; echo "conveyor: the push's failed files could not be checked against main; its fix card waits" >&2; return 1; }
  s=$(jq -c --args "$REDKEEP"'map(if .card | IN($ARGS.positional[]) then . else .cases |= map(select(.file // "" | test("\\.(md|txt|rst)$"; "i") | not)) | redkeep end)' "${o[@]}" <<<"$rec") || s=$rec
  # The record goes to jq on its input, not as an argument: Linux refuses one over 128 KiB (issue 369).
  [ "$s" = "$l" ] || { jq -c '{reds: .}' <<<"$s" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED" && rec=$s; } \
    || { exec {lock}>&-; echo "conveyor: the main-is-red record could not be written; its fix card waits" >&2; return 1; }
  seen=$(jq -r '.[] | .card | strings | select(. != "")' <<<"$rec" | cardsseen) || { exec {lock}>&-; return 0; } # failed, as a failed cardall() did, no pick
  while IFS=$'\t' read -r s p c; do # The card goes last: read drops an empty tab-separated field between two others.
    # A push block (pushred()) whose commit origin holds now (pushed by hand) is none: its entry loses it, and goes with no case.
    [ "$p" != true ] || ! atorigin "$s" || { jq -c --arg s "$s" "$REDKEEP"'{reds: map(if .sha == $s then del(.push) else . end | redkeep)}' <<<"$rec" > "$MAINRED.new" \
      && mv -f "$MAINRED.new" "$MAINRED" && rec=$(jq -c .reds "$MAINRED") || { exec {lock}>&-; echo "conveyor: the main-is-red record could not be written; its fix card waits" >&2; return 1; }
      jq -e --arg s "$s" 'any(.[]; .sha == $s and (.cases != [] or .post != null))' <<<"$rec" >/dev/null || continue; }
    # The machine's yes (room()), as for any card: held back, the loop asks again at its next check.
    [ -z "${REDPROBE:-}" ] || { exec {lock}>&-; echo red; return 0; }; roomwait 0 || { exec {lock}>&-; echo wait; return 0; }
    # A card id is its second, its project and its issue: a card of issue 0 takes an id no card, retried line or entry of
    # the record of the cards with no GitHub issue holds (tcfree()), as a queued entry may hold a later second (tcadd()).
    # That record's lock is held from the id to the picked line that keeps it, so tcadd() gives no new entry the same id.
    mkdir -p "${TACARDS%/*}" 2>/dev/null
    { exec {tl}>>"$TACARDS.lock"; } 2>/dev/null && flock "$tl" \
      || { exec {lock}>&-; echo "conveyor: the record of the cards with no GitHub issue could not be locked; the fix card of main's commit $s waits" >&2; return 1; }
    card=$(tcfree "$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null || echo '[]')") \
      || { exec {tl}>&- {lock}>&-; echo "conveyor: the fix card of main's commit $s could not be given an id" >&2; return 1; }
    redassign "$s" "$card" "$rec" \
      && l=$(line "$card" 0 picked ok "$(jq -c --arg s "$s" --arg b "${BEYOND:-}" --argjson of "${LANEOF:-null}" --arg fu "${FOLLOWUP:-}" "$REDTITLE$CARDKIND"'.[] | select(.sha == $s) | ({title: redtitle, mainRed: $s} | .origin = cardorigin($fu))
        + (if $b == "" then {} else {beyond: $b} end) + if $of == null then {} else {cardKind: "red"} + ($of.red // null | if . == null then {} else {lane: .} end) end' <<<"$rec")") \
      && append "$(lockstamp "$l")" || { exec {tl}>&- {lock}>&-; echo "conveyor: the fix card of main's commit $s could not be picked" >&2; return 1; }
    exec {tl}>&- {lock}>&-; echo "$card 0 false"; return 0
  done < <(jq -r --arg o "${REDONLY:-}" --argjson seen "$seen" --args '.[] | select(($o == "" or .sha == $o) and (.sha | IN($ARGS.positional[]) | not) and (.card // "" | . == "" or (IN($seen[]) | not))) | [.sha, .push != null, .card // ""] | @tsv' "${redheld[@]}" <<<"$rec")
  exec {lock}>&-
}
# Whether the main-red record (mainred()) holds main red for any of <case>...: an entry of any commit lists one, and
# its fix card is not picked yet or is still open (redopen()), as mainred() files a case (a case failing at a later
# commit goes to the open fix card of an earlier one). An entry whose fix card landed, or closed as already done
# (bugproof.sh bugproof(), nochange()), holds it no more.
redlisted() { # <case>...
  local card
  while read -r card; do redopen "$card" < /dev/null && return 0; done \
    < <(jq -r --args '.reds[]? | select(any(.cases[]?; .case | IN($ARGS.positional[]))) | .card // ""' "$@" < "$MAINRED" 2>/dev/null)
  return 1
}
# Whether main is red as a card starts its tests: the main-red record holds an entry for main's commit now whose fix card is not landed
# or closed (redopen()), or was shut (redshut()): no fix of it landed. Prints main's commit, then each case of that entry, one a line; fails when main is not red. With a worktree as
# the second argument, it asks about the commit that worktree is on (its base, which main may have moved past): the record holds an
# entry for it, its fix card landed or not, as a test run on it fails there still. Two kinds of card never wait on main. A main-red fix
# card (an entry of the record names it, of any commit) tests its own fix, and another fix card's wait on it could hold both for good
# (the card cap bars a fix card from the slot beyond it, run.sh redfix()). Nor does a Tests page card filed to repair main (redfix.sh
# redtacard(), of a case of any entry): the fix a Foreman files for main, started beyond the cap for the cards that wait (pick.sh
# redtests()), would wait for its own repair. Other cards of issue 0 (a branch's, another Tests page card's) wait as any card. A card
# that a loop with no limit on its picks does not run (LOOPFIX, set by run.sh cardrun()), or of a run limited by --only (ONLY), waits
# only while the entry's fix card runs (redrunning()): such a run starts no fix card (pick.sh, run.sh redfix()), `land-branch` runs no loop
# and may land the very repair, and a run of a number of cards may have spent its picks (run.sh turnpick()), so a wait on a fix card
# that does not run could be for good; the wait ends as that card lands or is blocked.
redhere() { # <the card's id> [<a worktree>]
  local sha out now c; [ -s "$MAINRED" ] || return 1
  ! jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1 || return 1
  now=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || return 1
  sha=$now; [ -z "${2:-}" ] || sha=$(git -C "$2" rev-parse -q --verify HEAD 2>/dev/null) || return 1
  out=$(jq -r --arg s "$sha" '[.reds[]? | select(.sha == $s)] | first // empty | (.card // ""), (.cases[].case)' "$MAINRED" 2>/dev/null) || return 1
  [ "$(wc -l <<<"$out")" -gt 1 ] || return 1; c=$(head -n 1 <<<"$out")
  if [ -n "${LOOPFIX:-}" ] && [ -z "${ONLY:-}" ]; then [ "$sha" != "$now" ] || redopen "$c" || redshut "$c" || return 1
  else [ -n "$c" ] && redrunning "$c" || return 1; fi
  ! jq -r '.reds[]?.cases[]?.case | strings' "$MAINRED" 2>/dev/null | redtacard "$1" || return 1
  printf '%s\n' "$sha"; tail -n +2 <<<"$out"
}
# A fix card closed after its checks passed, including a card already in the archive.
redconfirmed() {
  [ -n "$1" ] && cardall "$1" | jq -se 'any(.step == "closed")' >/dev/null && ! redshut "$1"
}
# Whether main-red fix card <card> was shut (shut(), lib/issues.sh: a closed line whose reason is SHUT, OWNSHUT or
# ENGSHUT) and never landed: no fix of its entry landed, so main is still red at that commit. A card closed as already
# done (bugproof.sh redclosed(): its cases passed on main) is not shut. Fails when its records cannot be read.
redshut() { # <card id>
  cardall "$1" 2>/dev/null | jq -se --arg s "$SHUT" --arg o "$OWNSHUT" --arg e "$ENGSHUT" \
    'any(.step == "closed" and (.reason | IN($s, $o, $e))) and (any(.step == "landed") | not)' >/dev/null
}
# Whether card <card id> runs now: it has no landed, closed or blocked line, and the process its last worktree line names
# is alive (CARDPROCJQ, lib/run.sh, as revive() reads it). Fails when its records cannot be read.
redrunning() { # <card id>
  local p t
  IFS=$'\t' read -r p t < <(cardall "$1" 2>/dev/null | jq -rs "$CARDPROCJQ"'[opencards | procline | [.pid, .started] | @tsv] | first // empty' 2>/dev/null) && p_alive "$p" "$t"
}
# A card waits here, in its test step, for main to change as long as main is red at its commit (redhere()): it ends when
# redhere() no longer holds it (main at a commit whose entry's fix card landed or closed and was not shut, or none; for
# a card with no LOOPFIX or of --only, that fix card no longer running), the very state in which a card that reaches its
# test step starts its tests. No run on main: the entry is its word. Its live record says so and is brought up to date as it waits;
# <worktree>.idle stands meanwhile, as in mainwait().
redholdwait() { # <worktree> <the card's id>
  local at out; at=$(date -u +%FT%TZ)
  while out=$(redhere "$2"); do
    jq -cn --arg at "$at" --arg s "$(head -n 1 <<<"$out")" --arg c "$(tail -n +2 <<<"$out" | jq -Rrs 'rtrimstr("\n") | split("\n") | join(", ")')" \
      '{step: "test", at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null,
        action: "waiting for main to change: \($c) fail on main at \($s[0:12]) too"}' > "$1.live.tmp" 2>/dev/null && mv -f "$1.live.tmp" "$1.live"
    : > "$1.idle"; sleep "$LIVE"
  done
  rm -f "$1.live" "$1.idle"
}
# When mainfailure() sends a card here, it waits for main to move. At each new commit, mainprobe() runs once
# for all cards waiting there (issue 1313). A card keeps waiting only if every failure still counts as main's
# (verdicts()): each failure recurs, no waiting file has a saved pass on that content, and at least one control
# passes if test.control lists any. For `<file>: <name>`, the named case must fail without timing out.
# For `<file>` alone, the file must name no cases and report a failure line or location. An exit code alone does not count.
# The card's live record says what it waits for (mainWait:
# {cases: <case>...}, which run.sh redfix() reads) and is brought up to date as it waits (so `health` does not call it
# stuck). It only sleeps there: <worktree>.idle stands
# meanwhile, so the machine's count leaves it out (idle()); the card cap counts it. It ends too once the main-red record
# ($MAINRED) holds main red for none of <case>... (redlisted(); issue 358: the owner or the Foreman removed a wrong
# entry, or its fix card closed as already done), when it held one as the wait began; a wait on cases the record did
# not hold (mainred() could not write them) ends only as main's state changes. Sets the caller's mainrun: the runs on
# main it took, {sha, exit (the last run's), sec (their seconds added up: card.sh mainwaited())}, or null for none.
# Called by card() (its c and n set), it records each of those runs as it takes it.
mainwait() { # <worktree> <main's commit> <case>...
  local at cs listed='' on=$2 u sha hits ctl cf mf mp m r PROBEHOLD=''; at=$(date -u +%FT%TZ); cs=$(jq -rn '$ARGS.positional | join(", ")' --args "${@:3}")
  mainrun=null
  u=$(jq -cn '[$ARGS.positional[] | index(": ") as $i | if $i then {file: .[:$i], case: .[$i + 2:]} else {file: ., case: null} end]' --args "${@:3}")
  ! redlisted "${@:3}" || listed=1
  # The live record of the wait is written before the first run on main too: that run can first wait long for another
  # card's probe lock (mainprobe()), and with no record of its own, health read the card as stuck.
  mainwaitsay "$1" "$at" "$cs" "$on" "${@:3}"
  while { [ -z "$listed" ] || redlisted "${@:3}"; }; do
    if [ "$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)" != "$on" ]; then
      packget test.control ctl 2>/dev/null || ctl='[]'
      mainprobe "${1##*/}" "$u" "$u" '[]' "$on"; r=$?; probelet # this run makes no entry
      [ "$m" = null ] || mainrun=$(jq -cn --argjson a "$mainrun" --argjson m "$m" '$m + {sec: (($a.sec // 0) + $m.sec)}') || mainrun=$m
      # Each run on main is on a start line of card()'s test step at once (its card c and issue n), not once the wait
      # ends: a card shut while it waits (endcard(), a SIGKILL) would lose it. pretest()'s tbefore sets its before.
      [ "$m" = null ] || [ -z "${c:-}" ] || [ -z "${n:-}" ] || record "$c" "$n" start ok "$(jq -c --arg b "${tbefore:-}" '{of: "test", mainRun: .} + (if $b == "" then {} else {before: $b} end)' <<<"$m")"
      [ $r = 0 ] && [ -n "$sha" ] && [ "$sha" != "$on" ] \
        && jq -en --slurpfile u <(printf '%s' "$u") --slurpfile m <(printf '%s' "$mf") --slurpfile h <(printf '%s' "$hits") --slurpfile c <(printf '%s' "$ctl") --slurpfile f <(printf '%s' "$cf") \
          "$MAINFAILJQ"'$u[0] as $u | $m[0] as $m | $h[0] as $h | $c[0] as $c | $f[0] as $f | ($c == [] or $c - $f != [])
            and all($u[]; . as $x | ($x.file | IN($h[]) | not) and any($m.files[]?; mainfail($x; [])))' >/dev/null \
        || break
      on=$sha
    fi
    mainwaitsay "$1" "$at" "$cs" "$on" "${@:3}"
    : > "$1.idle"; sleep "$LIVE"
  done
  rm -f "$1.live" "$1.idle"
}
# mainwait()'s live record of its wait (<worktree>.live): since <at>, on <cases joined>, at main's commit <on>.
mainwaitsay() { # <worktree> <at> <cases joined> <on> <case>...
  jq -cn --arg at "$2" --arg c "$3" --arg s "${4:0:12}" '{step: "test", at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null,
    action: "waiting for main to change: \($c) fail on main at \($s) too", mainWait: {cases: $ARGS.positional}}' --args "${@:5}" > "$1.live.tmp" 2>/dev/null && mv -f "$1.live.tmp" "$1.live"
}

testmainmoved() {
  [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" != "$(git rev-parse "refs/heads/$BRANCH" 2>/dev/null)" ]
}
testcardfailure() {
  jq -e 'any(.verdicts[]?; .verdict == "card")' <<<"$1" >/dev/null
}

# What the Test step does next, decided with nothing done. Called as `testroute checks <the exit of donewhen.sh treecheck()>`, for
# the project's checks at the start of the step, it prints block (2: they could not run), checkfix (1: they failed,
# so one fix session follows) or nothing (another exit, 0 when they pass: the tests run). Called as
# `testroute verdicts <mainred.sh verdicts() json>`, for a test run that failed, it prints machine (the machine is at fault
# and no failure is the card's: the repair lane, then the machine hold), main (only main or slow failures: cardfailed()
# checks the review and repair ownership) or nothing (a failure is the card's, or no verdict was read, and the
# failure is then taken as the card's). For that failure, called as `testroute <worktree> [<testfails() json>] [<verdicts() json>]`, it prints nothing
# (the repair lane passed this test step: repaired), moved (no card verdict, main moved since the card's commit, and it was not
# fitted onto main yet: tmain), block (the tests failed again after their TESTFIXES test-fix rounds: tfix counts the
# rounds given, '' for none), repeat (the run repeats one before an earlier test-fix round: attempts.sh testsigseen(), #2936) or fix (another round). It reads card()'s repaired, tmain and tfix (bash's dynamic scope).
testroute() {
  if [ "$1" = checks ]; then
    case $2 in 1) echo checkfix ;; 2) echo block ;; esac
  elif [ "$1" = verdicts ]; then
    if jq -e '[.verdicts[] | select(.verdict != "flaky")] | length > 0 and all(.verdict | IN("main", "slow", "machine")) and any(.verdict == "machine")' <<<"$2" >/dev/null; then echo machine
    elif jq -e '[.verdicts[] | select(.verdict != "flaky")] | length > 0 and all(.verdict | IN("main", "slow"))' <<<"$2" >/dev/null; then echo main
    fi
  elif [ -n "$repaired" ]; then :
  elif [ -z "$tmain" ] && ! testcardfailure "${3:-null}" && testmainmoved "$1"; then echo moved
  elif [ "${tfix:-0}" -ge "$TESTFIXES" ]; then echo block
  elif testsigseen "$1" "${2:-}" "${3:-}"; then echo repeat; else echo fix
  fi
}
