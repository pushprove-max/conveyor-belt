# SPDX-License-Identifier: Apache-2.0
# The list of the tests a card's run is given, and the command that runs it (listcmd()): sourced by lib/testrun.sh.
# The command of a card's run (tests()) given the list of the tests its change touches (README.md, The list of tests a
# card's run is given), in LISTCMD: test.fileCommand, which runs each file of the list alone (filecmd() files, the
# files in TEST_FILES), or through test.poolCommand's workers when the pack sets it. A card never runs the whole suite: the list is the test files its own change adds or changes
# (by: "own"), of each only the cases its change adds or changes where testlist.sh owncases() can name them (TEST_CASES; the
# list's cases, [{file, case}], and its why, OWNCASES, say so); with none, testsel()'s narrow one, the test files the
# test map and the links give the changed files, of which a cap chooses up to CARDLINKED, and each the changed-tests command selects when it narrows the list, of which a cap chooses up to 3 times test.cardFiles (selfirst(), testcap(); the output says so, LINKED, and
# the list, {mode: "changed", files, by, left, why}, says how many were left out); notTests, [{file, why}], names each
# test runner the change touches, RUNNERFIX, which is on no list: #350; noCase, [<file>], names each
# file the changed-tests command says a run would start with no case, which is not listed: testlist.sh nocaseask(), #1829;
# sharedRead, [<file>], names each file of the change that most tests read, for which no test file was listed by its last pass: readersin()). <worktree>.testlist says which: {mode:
# "changed", files: <count>, by: "own", "map", "name" or "spine" (test.cardSpine: spinelist()), age: the commits the made test map is behind (only with
# one), reasons: why each file is on it (listreasons())}. A list of none runs nothing (LISTNONE set; the list, {mode: "changed", files: 0, by, why}, says so). With no
# test.fileCommand set, Conveyor's own runner runs each file (testlist.sh ownrunner()); when it has none for one of them, nothing
# runs, <worktree>.stop says why (NORUNNER) and it fails. TEST_GIVEN is how many files it got (watch() stops a run that
# reports more: tests()). <report args> (reportask() files) go after the command, before each file's path.
# TEST_FAST is `fast` when the command stops at its first failure (failfast()), else empty.
# A red main, its repair card and a retry after a main-only failure need a complete run.
listcmd() { # <worktree> [report args] [batch: defer linked files]
  # shellcheck disable=SC2034 # ALSOADD is read by alsoin()
  local s fs=() by fc pc rn='' SELOFF='' rs f c oc nf=0 nw=0 lk=() LINKCASES='' READADD=() READOUT=() READCAP='' READWHOLE='' READLINKS=0 READFROM='' KEPTLINKS=0 SELN=0 SELALL=0 own=() ms=() ma=() mran=0 mall=0 mleft=0 mmax=0 NOCASEOFF='' ALSOADD='' ALSOFILES=() ALSOCASES='' ALSOOFF=() ALSOCAP='' READSHARED='' capd=0 SELOUT=() selx=0 ln=0 RERUNWHY='' COVWHY=''
  LISTCMD=''; TEST_FILES=''; TEST_CASES=''; LISTNONE=''
  # The list that could not be made says why (the error of the command that failed); test.fileCommand is named only while it is not set.
  # A suite runner (SUITERUNNERS) is on no list (#382): testpaths() leaves each off the card's own files, and
  # testlist.sh runnersout() off those the map and the links give; RUNOFF names those, which tests() names in its output.
  names > /dev/null 2>&1 || :
  # The test files the card's own change adds or changes (the pack's test patterns: testpaths(), so no runner and no
  # document; no shared helper, which testsel() does not run as a test either) are the card's tests (#384); with
  # none, the CARDLINKED test files the test map and the links give the change (testsel() narrow), those that failed
  # most recently first, after those the pack's changed-tests command selects (selfirst(), testcap()), each of which runs past the cap too, a cap choosing up to 3 times test.cardFiles of them, when the command narrows the list (it leaves out a linked file or says so: SELALL), and each it adds that is not linked (bug: the cap left out files of the cases the coverage map selects), and its output says so (LINKED).
  # Either way each test file .conveyor/test-links.json links to a changed file runs (changelinks()). The run before the push runs the files the map
  # links to every landing (pushtests(), lib/pushrun.sh).
  # The run before the first review (tests() pretest: OWNONLY) is given the card's own files alone (listown()), and with
  # none it runs nothing: the map's files, the links, the readers, main's links and the command's files are the Test step's. With test.cardSpine, the Test step's list is the own files and the Spine alone (spinelist(); not for release-prep's draft, NOSPINE).
  mapfile -t fs < <(owntests "$1")
  # With no own files, distinguish a deferred selection from a genuinely untested change (zeroowed).
  local linkedonly='' OWNONLY=${OWNONLY:-}
  if [ "${3:-}" = batch ] && [ ${#fs[@]} = 0 ]; then linkedonly=1; OWNONLY=''; fi
  CAPLEFT=0; CAPNOTE=''; by='{"by":"own","age":null}'; TEST_SPINE=''
  if [ -z "${NOSPINE:-}" ] && { [ -z "$OWNONLY" ] || [ "${3:-}" = batch ]; }; then spinelist "$1" || return 1; fi
  if [ -n "$TEST_SPINE" ]; then :; elif [ ${#fs[@]} != 0 ]; then listown "$1" || return 1
  elif [ -z "${OWNONLY:-}" ]; then
    s=$(testsel "$1" narrow) || { packget test.fileCommand fc 2>/dev/null || fc=''
      narrowstop "the list of the card's tests could not be made: $s" ${fc:+bare} > "$1.stop"; return 1; }
    nocaseask "$1" "$s" # NOCASEOFF and nocaseout, as above
    by=${s%%$'\n'*}; selnot "$by"; [[ $s != *$'\n'* ]] || mapfile -t fs <<<"${s#*$'\n'}"; runnersout
    lk=("${fs[@]}"); nocaseout lk; selfirst "$1"; nocaseout fs; ma=("${fs[@]}"); CAPMAX=$((SELALL && SELN > CARDLINKED ? SELN : CARDLINKED)) CAPFIRST=$SELN testcap "${fs[@]}"; fs=("${CAPFILES[@]}")
    # The files selfirst()'s cap left out (SELOUT) are left out too (in ma, which leftout() reads below); selx: those not linked.
    ma+=("${SELOUT[@]}"); capd=$((CAPLEFT + ${#SELOUT[@]})); ln=${#fs[@]}
    [ ${#SELOUT[@]} = 0 ] || selx=$(printf '%s\n' "${SELOUT[@]}" | grep -cvxF -f <(printf '%s\n' "${lk[@]}")) || :
    # Past the cap, each linked file .conveyor/test-links.json links to a changed file (testlist.sh linkskept(), KEPTLINKS).
    linkskept "$1"
    # Past the cap, each file whose last pass read a file the change touches (testlist.sh readersin(), #1619; readcap()).
    readersin "$1"
    # Each case a link names (`<file>#<case>`, linkcasesin()), its file not on the list run for it alone.
    linkcasesin "$1"
  fi
  # Not one a run would start with no case (NOCASEOFF, testlist.sh nocaseask()).
  [ -z "${MAINFROM:-}" ] || [ -n "${OWNONLY:-}" ] || [ -n "$TEST_SPINE" ] || [ ${#fs[@]} = 0 ] || while IFS= read -r f; do
    [ -z "$NOCASEOFF" ] || ! grep -qxF -- "$f" <<<"$NOCASEOFF" || continue
    grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")" || fs+=("$f")
  done < <(mainlinks "$1" "$MAINFROM")
  # Each test file the changed-tests command names for the change beyond the list (alsoin(), #1829), up to
  # test.cardFiles of them, with the cases it names of it (TEST_CASES); the note says how many (ALSONAMED). None with a Spine.
  [ -n "$TEST_SPINE" ] || alsoin "$1"
  if [ -n "$linkedonly" ] && [ ${#fs[@]} != 0 ]; then LISTNONE=batch; return 0; fi
  # The file of a case that failed in the last run (testlist.sh failsleft()), at the Test step alone (FAILSLEFT, tests()).
  [ -z "${FAILSLEFT:-}" ] || [ ${#fs[@]} = 0 ] || failsleft "$1"
  # A file a cap left out (ma: the files the caps chose from) that the list holds now ran: the links, the last passes, a
  # link's case, the command or its failed case brought it back, and no step after this adds a file. So each count of the
  # files that did not run (MAPLEFT's <left> in mleft, the list's left in CAPLEFT) is read here, from the list as it runs
  # (leftout()); SELCAPPED and ALSOCHOSE say only what a cap chose (bug: a file a step brought back was counted as left out).
  # The note of a card with no test file of its own: <n> counts only the linked files the cap chose (capd less selx:
  # the files it left out that are linked), most recent failure first (those the changed-tests command selects, SELN,
  # before them: SELLINKED); the linked files past it that ran for their links (KEPTLINKS: LINKKEPT) or for the last
  # passes (READLINKS) get their own sentences (READLINKED): bug, the note said all of them ran in order of most recent failure.
  [ ${#own[@]} != 0 ] || [ ${#lk[@]} = 0 ] || [ "$ln" = 0 ] || { CAPNOTE=${LINKED//'<n>'/$((${#lk[@]} - capd + selx))}; CAPNOTE=${CAPNOTE//'<all>'/${#lk[@]}}
    [ "$SELN" = 0 ] || CAPNOTE+=${SELLINKED//'<k>'/$((SELALL || SELN < CARDLINKED ? SELN : CARDLINKED))}
    [ ${#SELOUT[@]} = 0 ] || { c=${SELCAPPED//'<k>'/${#SELOUT[@]}}; CAPNOTE+=${c//'<max>'/$SELN}; }
    [ "$KEPTLINKS" = 0 ] || CAPNOTE+=${LINKKEPT//'<k>'/$KEPTLINKS}; [ "$READLINKS" = 0 ] || CAPNOTE+=${READLINKED//'<k>'/$READLINKS}; }
  [ ${#own[@]} = 0 ] || mleft=$(leftout "${ma[@]}")
  # The note of the map's files of a card with a test file of its own (listown()), after alsoin(), as above: MAPOWN
  # counts the files the cap kept (ms), and MAPREAD those past it that ran as their last pass read a changed file
  # (mran less ms). Bug: MAPOWN counted both, so the note said 6 ran and that a card runs at most 5.
  if [ ${#ms[@]} != 0 ]; then
    c=${MAPOWN/'<k>'/${#ms[@]}}; c=${c/'<s>'/$([ ${#ms[@]} = 1 ] || echo s)}
    # shellcheck disable=SC2153 # MAPLEFT is lib/prompts.sh's text, not a misspelling of CAPLEFT
    [ "$mleft" = 0 ] || { f=${MAPLEFT/'<left>'/$mleft}; f=${f/'<all>'/$mall}; c+=${f/'<max>'/$mmax}; }
    f=$((mran - ${#ms[@]}))
    [ "$f" = 0 ] || { s=their; [ "$f" != 1 ] || s=its; f=${MAPREAD/'<k>'/$f}; f=${f/'<max>'/$mmax}; c+=${f/'<its>'/$s}; }
    if [ -n "$CAPNOTE" ]; then CAPNOTE+=", and $c"; else CAPNOTE="the card ran $c"; fi
  fi
  CAPLEFT=$(leftout "${ma[@]}" "${ALSOOFF[@]}" "${READOUT[@]}")
  if [ ${#ALSOFILES[@]} != 0 ]; then
    TEST_CASES+=$ALSOCASES; c=${ALSONAMED/'<k>'/${#ALSOFILES[@]}}; c=${c/'<s>'/$([ ${#ALSOFILES[@]} = 1 ] || echo s)}$ALSOCAP
    case $CAPNOTE in '') CAPNOTE="the card ran $c" ;; *.) CAPNOTE+=" It also ran $c." ;; *) CAPNOTE+=", and $c" ;; esac
  fi
  # What readcap() chose, a sentence of its own; those it left out (READOUT) are in the left above.
  [ -z "$READCAP" ] || capsentence "$READCAP"
  # The files of the change that most tests read (READSHARED, testlist.sh readersin()): no test file was listed only
  # because its last pass read one, and the note says the release's whole run covers that change (SHAREDREAD).
  [ -z "$READSHARED" ] || capsentence "${SHAREDREAD/'<files>'/$(paste -sd, - <<<"$READSHARED" | sed 's/,/, /g')}"
  # A list the cap cut (capd: how many testcap() left out; READCAP: readcap() did) keeps its note when the links, the
  # last passes or the command brought each file back (CAPLEFT 0): bug, a change to foreman.sh alone ran its 9 linked
  # files with no note, and one whose command named each reader the cap left out lost the note of that cap.
  # A test runner the change touches (TESTRUNNERS), or a file testsel() took off as no test (SELOFF), is on no list: notTests says why.
  [ -z "${TESTRUNNERS:-}" ] || rn=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD -- 2>/dev/null | grep -xF -f <(printf '%s\n' "$TESTRUNNERS")) || rn=''
  # Why each file is on the list (listreasons(): reasons, with rerun:<case> of failsleft()).
  rs={}; [ ${#fs[@]} = 0 ] || rs=$(listreasons "$1") || return 1
  jq -cn --argjson rs "$rs" --argjson n ${#fs[@]} --argjson b "$by" --arg w "$NONELINKED" --argjson l "$CAPLEFT" --argjson cd "$capd" --arg rc "$READCAP" --arg c "$CAPNOTE" --arg rn "$rn" --arg rf "$RUNNERFIX" --arg so "$SELOFF" --arg sf "$SELOFFFIX" --arg cs "$TEST_CASES" --arg nc "$NOCASEOFF" --arg sr "$READSHARED" '{mode: "changed", files: $n, by: $b.by} + if $b.age == null then {} else {age: $b.age} end + if $n == 0 then {} else {reasons: $rs} end
    + if $n == 0 then {why: $w} elif $l > 0 then {left: $l, why: $c} elif $cd > 0 or $rc != "" then {why: $c} else {} end
    + ([$cs | split("\n")[] | select(. != "") | split("\t") | {file: .[0], case: .[1]}] | if . == [] then {} else {cases: ., why: $c} end)
    + ([($rn | split("\n")[] | select(. != "") | {file: ., why: $rf}), ($so | split("\n")[] | select(. != "") | {file: ., why: $sf})] | if . == [] then {} else {notTests: .} end)
    + ([$nc | split("\n")[] | select(. != "")] | if . == [] then {} else {noCase: .} end)
    + ([$sr | split("\n")[] | select(. != "")] | if . == [] then {} else {sharedRead: .} + (if $n == 0 then {} else {why: $c} end) end)' > "$1.testlist" || return 1
  # shellcheck disable=SC2034 # LISTNONE is read by tests() in lib/testrun.sh
  [ ${#fs[@]} != 0 ] || { LISTNONE=1; return 0; }
  packget test.fileCommand fc test.poolCommand pc || return 1
  [ -n "$fc" ] || fc=$(ownrunner "$1" "${fs[@]}") || { narrowstop "$fc" > "$1.stop"; return 1; }
  # A failed file can hide later cases without reporting a skipped file.
  TEST_FAST=
  ! failfast || [ "${nofast:-}" = "$1" ] || { [ -n "${res:-}" ] && mainreviewed; } ||
    redmain || jq -e --arg c "${1##*/}" 'any(.reds[]?; .card == $c)' "$MAINRED" > /dev/null 2>&1 || TEST_FAST=fast
  # shellcheck disable=SC2034 # LISTCMD, TEST_FILES and TEST_GIVEN are read by tests() in lib/testrun.sh
  { LISTCMD=$(filecmd "$fc${2:+ $2}" files "$TEST_FAST" "$pc"); TEST_FILES=$(printf '%s\n' "${fs[@]}"); TEST_GIVEN=${#fs[@]}; }
}
# The list of listcmd() for a change with test files of its own (fs), called by listcmd() alone: it reads and sets
# listcmd()'s own variables, and fails when testsel() does, with <worktree>.stop saying why.
listown() { # <worktree>
    # Of each, only the cases the change adds or changes run (testlist.sh owncases(), #414): TEST_CASES, `<file><TAB><case>`
    # lines, which testonce() gives the command (CONVEYOR_TEST_CASES), and its output says how many (OWNCASES); a
    # file whose cases cannot be named so runs whole.
    for f in "${fs[@]}"; do
      if c=$(owncases "$1" "$f"); then nf=$((nf + 1)); TEST_CASES+=$(awk -v f="$f" '{print f "\t" $0}' <<<"$c")$'\n'
      else nw=$((nw + 1)); fi
    done
    # The test files the test map gives the change's other files run too, as for a change with no test file
    # (testsel() narrow, selfirst(), testcap(): at most CARDLINKED, more when the changed-tests command selects more, up to 3 times test.cardFiles),
    # each whole but where the command selects its cases (the owner, 2026-11-27): bug, a card that added a test file
    # ran none of the cases the coverage map gives a function it changed (#1827: redproofkept.test.sh for
    # bugproof.sh). The links' files are not among them: each runs below, with no cap. MAPOWN, MAPLEFT and MAPREAD in the
    # note say how many ran, how many the cap left out and how many ran past it (listcmd(), after alsoin()).
    own=("${fs[@]}")
    # Before the first review (OWNONLY) the list is these files alone, with their changed cases (#2169).
    [ -z "${OWNONLY:-}" ] || { oc=$TEST_CASES; ownnote; return 0; }
    s=$(testsel "$1" narrow) || { packget test.fileCommand fc 2>/dev/null || fc=''
      narrowstop "the list of the card's tests could not be made: $s" ${fc:+bare} > "$1.stop"; return 1; }
    # NOCASEOFF: the files a run would start with no case (testlist.sh nocaseask(), #1829), none of which is listed.
    # Those the map gives leave the list after selfirst() (nocaseout): it reads a list the command left a file out of
    # as one the command narrowed, and then runs each file the command selects. selfirst() gets the card's own files that the
    # map gives on the list too (not those a link gives: the line below removes them), and they leave it after. Bug: a
    # card that changed priceset() and prices.test.sh, the only file the map gives it, skipped selfirst(), so
    # dashboard-server-prices.test.sh, which its coverage map selects, did not run.
    nocaseask "$1" "$s"; selnot "${s%%$'\n'*}"
    fs=(); [[ $s != *$'\n'* ]] || mapfile -t fs < <(printf '%s\n' "${s#*$'\n'}" | grep -vxF -f <(NOCASEOFF='' changelinks "$1"))
    runnersout
    [ ${#fs[@]} = 0 ] || selfirst "$1"
    [ ${#fs[@]} = 0 ] || mapfile -t fs < <(printf '%s\n' "${fs[@]}" | grep -vxF -f <(printf '%s\n' "${own[@]}"))
    if [ ${#fs[@]} != 0 ]; then
      nocaseout fs; mall=${#fs[@]}; ma=("${fs[@]}")
      mmax=$((SELALL && SELN > CARDLINKED ? SELN : CARDLINKED)); CAPMAX=$mmax CAPFIRST=$SELN testcap "${fs[@]}"; ms=("${CAPFILES[@]}")
      # The map files selfirst()'s cap of a narrowed list left out (SELOUT) did not run either: MAPLEFT counts them (mleft, listcmd()).
      ma+=("${SELOUT[@]}"); mall=$((mall + ${#SELOUT[@]})); capd=$((CAPLEFT + ${#SELOUT[@]}))
    fi
    fs=("${own[@]}" "${ms[@]}"); CAPLEFT=0; CAPNOTE=''
    # Each file the change touches, each of the card's test files (whole or only its changed cases) and each other
    # file, brings the test files .conveyor/test-links.json links to it, those still there, each run whole
    # (testlist.sh changelinks()): they call its helpers (#1000), or a change that needed this file changed broke them
    # before (a Foreman title case and the start's size cases; bug: a link from foreman.sh itself was never read). One
    # already on the list with only its changed cases runs whole too, as a case it did not change can call them; a link
    # of a file to itself is no reason, but one by a key with a * is (linksto()). One the links name only by its cases
    # (`<file>#<case>`: testcountrunner.test.sh#casefnclash) runs those cases, beside any it runs already (linkcasesin()).
    mapfile -t lk < <(changelinks "$1"); c=$(changecases "$1" | cut -f1)
    for f in "${lk[@]}"; do
      [ -n "$f" ] && [ -f "$1/$f" ] || continue
      ! grep -qxF -- "$f" <<<"$c" || continue
      if grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")"; then
        TEST_CASES=$(awk -F'\t' -v f="$f" '$1 != f' <<<"$TEST_CASES"); TEST_CASES=${TEST_CASES:+$TEST_CASES$'\n'}
      else fs+=("$f"); fi
    done
    linkcasesin "$1"
    readersin "$1" # each file whose last pass read a file the change touches, whole, up to test.cardFiles added (testlist.sh, #1619), before the note's counts
    # A map file the cap left out (ma, less ms) that readersin() adds runs: MAPREAD counts it (mran), MAPLEFT does not
    # (listcmd(), leftout(); bug: the note said it did not run), and OWNWHOLE counts no map file (bug: it counted each as a file of the card's own).
    mran=${#ms[@]}
    for f in "${READADD[@]}"; do
      ! grep -qxF -- "$f" <<<"$(printf '%s\n' "${ma[@]}")" || mran=$((mran + 1))
    done
    # OWNCASES counts the card's own changed cases, not those a link names (LINKCASES), and OWNWHOLE no file of either.
    oc=$(grep -vxF -f <(printf '%s' "$LINKCASES") <<<"$TEST_CASES") || oc=''
    if [ ${#lk[@]} != 0 ] || [ ${#READADD[@]} != 0 ] || [ -n "$READWHOLE" ]; then
      runnersout; nf=$(cut -f1 <<<"$oc" | grep . | sort -u | grep -c .) || :
      nw=$((${#fs[@]} - $(cut -f1 <<<"$TEST_CASES" | grep . | sort -u | grep -c .) - mran))
    fi
    ownnote
}
# The test files the staged change against <base> (default HEAD, in index <index> when given) adds or changes
# (listcmd()'s own files), one a line: the pack's test patterns (testpaths()), no shared helper or data file
# (testonly()) and no helper module of a test folder (nothelpers()). cardland.sh pretest() and followups.sh mainholds()
# ask it too: a change with none runs no test before its review.
owntests() { # <worktree> [<base>] [<index>]
  local a=(-C "$1" -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=AM "${2:-HEAD}" --)
  if [ -n "${3:-}" ]; then GIT_INDEX_FILE=$3 git "${a[@]}"
  else git "${a[@]}"; fi 2>/dev/null | testonly | nothelpers "$1"
}
# Of the test files on stdin (testpaths()), one a line, those that are no helper module of a test folder: a file in a
# test folder (test, tests, __tests__) whose name no name glob of the pack's tests.patterns matches, nor is named as a
# test (SHAREDJQ testname), in a folder of <worktree>'s index that holds a file named so; or one in a folder below its
# first test folder, when that test folder, or a folder between it and the file, holds a file named so and a file of
# that test folder names it by its name without its extension, as a word. Such a project names its tests, so the file
# is one they import (infra/test/jobs-baseline.ts beside infra/test/stack-split.test.ts, __tests__/lib/said.sh that
# __tests__/guard.test.sh sources): it holds no test, the tests that name it select it (testsel()), and run alone, as
# a test, it fails as "no tests found" (#3095). A file below such a folder that no file names (tests/w/stubborn.sh)
# stays a test. A folder glob (tests/) matches no file name, so it names no test here. When the list cannot be made,
# each file on stdin is printed.
nothelpers() { # <worktree>
  local in out k p s t
  in=$(cat); [ -n "$in" ] || return 0
  [ -n "${TESTRX:-}" ] || names > /dev/null 2>&1 || { printf '%s\n' "$in"; return 0; }
  # keep: a test; ask: below a test folder (t) that holds a test, kept unless a file of t names its stem (s).
  out=$(jq -nRr --arg rx "$TESTRX" --rawfile all <(git -C "$1" -c core.quotePath=false ls-files 2>/dev/null) "$SHAREDJQ"'
    def named: testname or (base | test($rx));
    def folder: split("/")[:-1] | join("/");
    # The file'"'"'s first test folder and each folder between that one and the file.
    def tfolders: split("/")[:-1] as $p | ([range(0; $p | length) | select($p[.] | testdir)] | first) as $i
      | if $i == null then [] else [range($i + 1; ($p | length) + 1) | $p[:.] | join("/")] end;
    ([$all | split("\n")[] | select(. != "" and named) | folder] | INDEX(.)) as $d
    | inputs | select(. != "") | . as $f | tfolders as $t
    | if named or ($t | any($d[.] != null) | not) then "keep\t\($f)"
      elif $d[$f | folder] != null then empty
      else "ask\t\($f)\t\($f | base | sub("\\.[^.]*$"; ""))\t\($t[0])" end' <<<"$in") \
    || { printf '%s\n' "$in"; return 0; }
  while IFS=$'\t' read -r k p s t; do
    case $k in
      keep) printf '%s\n' "$p" ;;
      ask) [ -n "$s" ] && git -C "$1" grep -qwF -e "$s" -- ":(literal)$t" ":(exclude,literal)$p" 2>/dev/null || printf '%s\n' "$p" ;;
    esac
  done <<<"$out"
}
# For testsel() (lib/testrun.sh), in its rn, rt and hp: of the change (<diff args>, as git diff takes them), the
# helper modules of a test folder (nothelpers()) in hp, one a line, each added to rn, the test runners, and in rt, the
# tests that read it (testreaders()). Each selects as a runner does: those tests, never itself (#3095).
helperset() { # <worktree> <diff args>...
  local w=$1 f t; shift
  t=$(git -C "$w" -c core.quotePath=false diff --name-only --no-renames "$@" -- 2>/dev/null | testpaths) || t=''
  [ -n "$t" ] || return 0
  hp=$(grep -vxF -f <(nothelpers "$w" <<<"$t"; echo) <<<"$t") || return 0
  rt=$({ printf '%s\n' "$rt"
         while IFS= read -r f; do testreaders "$w" "$f" | jq -cRn --arg f "$f" '{($f): [inputs]}'; done <<<"$hp"; } | jq -cs 'add // {}') || rt='{}'
  rn=$(printf '%s\n' "$rn" "$hp" | grep .) || rn=''
}
# The test files of <worktree> that read <file>, one a line: those that name it by its name without its extension (an
# import leaves that out) as a word, and are tests (testonly(): no shared or data file; nothelpers(): no helper module).
testreaders() { # <worktree> <file>
  local s=${2##*/}
  git -C "$1" -c core.quotePath=false grep -lwF -e "${s%.*}" 2>/dev/null | testonly | nothelpers "$1"
}
# testsel()'s (lib/testrun.sh) <list>, its first line {by, age} and a path a line, printed with each file of it that is
# no test taken off and named in off, [<file>], and the tests that read it (testreaders()) put on in its place: a shared
# or data file (testonly(): __tests__/fixtures/<name>.json) or a helper module of a test folder (nothelpers()), as
# __tests__/<name>-fakes.ts, that a name match finds for a change to <name>.ts. Run as a test, its runner finds none
# and fails a card whose tests pass (#3116); one that no test reads selects none, and is no failure. Fails, saying why,
# when no test is left and <mode> is not narrow, as testsel() does.
seloff() { # <worktree> <list> <mode>
  local f t x r out=$2
  if [[ $out == *$'\n'* ]]; then
    f=${out#*$'\n'}; t=$(testonly <<<"$f" | nothelpers "$1")
    x=$(awk 'NR == FNR { k[$0]; next } !($0 in k)' <(printf '%s\n' "$t") - <<<"$f")
    if [ -n "$x" ]; then
      while IFS= read -r r; do t+=$'\n'$(testreaders "$1" "$r"); done <<<"$x"
      t=$(grep . <<<"$t" | LC_ALL=C sort -u) || t=''
      out=$(jq -c --arg x "$x" '.off = ($x | split("\n") | map(select(. != "")))' <<<"${out%%$'\n'*}")${t:+$'\n'$t} \
        || { echo 'the list of tests could not be made'; return 1; }
    fi
    [ -n "$t" ] || [ "$3" = narrow ] || { echo 'the change touches no test'; return 1; }
  fi
  printf '%s\n' "$out"
}
# Into SELOFF, one a line, the files testsel()'s first line <json> names in off: those it took off its list as no test
# (listcmd() names them in notTests).
selnot() { # <json>
  SELOFF=$(jq -r '.off // [] | .[]' <<<"$1" 2>/dev/null) || SELOFF=''
}
# Of the paths on stdin, one a line, the test files: the pack's test patterns (testpaths(): no runner, no document), no
# shared helper and no data file (SHAREDJQ notest). owntests(), spinelist() and seloff() read them so.
testonly() {
  testpaths | jq -Rr "$SHAREDJQ"'select(. != "" and (notest | not))'
}
# test.cardSpine (the Card Spine, docs/configuration.md): the test files a card's Test step always lists, in place of the
# files the test map, the links, the last passes and the changed-tests command give (listcmd()). Sets TEST_SPINE, one a
# line, read by testlist.sh runfiles(); none when the pack sets none. With one, listcmd()'s list (fs) is its own files
# (own), each whole, then the Spine, each file once, by "spine"; listcmd() adds no map, link, reader, main link or
# changed-tests file after it, and only failsleft() the file of a case that failed in the last run. Fails, with <worktree>.stop naming the path, when
# an entry is not a test file of the worktree's index and folder: a Spine that lost a file in silence would let a card
# land with that file never run. Bug it stops: a misspelt or deleted Spine file left the card's run with no core test.
spinelist() { # <worktree>
  local sj ps=() SPINEBAD SPINEWHY tracked removed
  TEST_SPINE=''
  packget test.cardSpine sj || return 1
  [ -n "$sj" ] || return 0
  mapfile -t ps < <(jq -r '.[]' <<<"$sj") || return 1
  if ! spinebad "$1" "${ps[@]}"; then
    if ! tracked=$(git -C "$MAIN" -c core.quotePath=false ls-files -- ":(literal)$SPINEBAD"); then
      SPINEWHY="git could not check whether main tracks it"
    elif [ "$tracked" = "$SPINEBAD" ]; then
      if ! removed=$(git -C "$1" -c core.quotePath=false diff --name-only --no-renames --diff-filter=D HEAD -- ":(literal)$SPINEBAD"); then
        SPINEWHY="git could not check whether the card removed it"
      elif [ "$removed" = "$SPINEBAD" ]; then
        SPINEWHY="the card removed it from that path. Put the file back at $SPINEBAD with any new content"
      fi
    fi
    narrowstop "the list of the card's tests could not be made: test.cardSpine in .conveyor/project.json names $SPINEBAD, and $SPINEWHY" bare > "$1.stop"
    return 1
  fi
  [ -z "${OWNONLY:-}" ] || return 0 # A deferred card still cannot remove a Spine file.
  [ ${#ps[@]} = 0 ] || TEST_SPINE=$(printf '%s\n' "${ps[@]}")
  [ -n "$TEST_SPINE" ] || return 0
  by='{"by":"spine","age":null}'; own=("${fs[@]}")
  mapfile -t fs < <(printf '%s\n' "${fs[@]}" "$TEST_SPINE" | awk 'NF && !s[$0]++')
}
# 0 when each <path> can be a Spine file of <checkout>: a file of its index and folder, and a test file (testonly()).
# Else 1, with the first path that cannot in SPINEBAD and why in SPINEWHY. spinelist() and `tests spine add`
# (commands/tests.sh) ask it, so a file that add takes is one a card's list takes.
spinebad() { # <checkout> <path>...
  local c=$1 f t
  shift
  t=$(printf '%s\n' "$@" | testonly) || t=''
  for f; do
    if [ "$(git -C "$c" -c core.quotePath=false ls-files -- ":(literal)$f" 2>/dev/null)" != "$f" ] || [ ! -f "$c/$f" ]; then
      SPINEWHY='it is not a file the repository tracks'
    elif ! grep -qxF -- "$f" <<<"$t"; then SPINEWHY="it is not a test file by the pack's test patterns"
    else continue; fi
    SPINEBAD=$f; return 1
  done
}
# listown()'s note of the card's own changed cases (OWNCASES, OWNWHOLE), from its counts nf and nw and its cases oc.
ownnote() {
    [ $nf != 0 ] || return 0
    c=$(grep -c . <<<"$oc"); CAPNOTE=${OWNCASES/'<n>'/$c}; CAPNOTE=${CAPNOTE/'<s>'/$([ "$c" = 1 ] || echo s)}
    CAPNOTE=${CAPNOTE/'<m>'/$nf}; CAPNOTE=${CAPNOTE/'<s>'/$([ $nf = 1 ] || echo s)}
    [ $nw = 0 ] || { c=${OWNWHOLE/'<w>'/$nw}; CAPNOTE+=${c/'<s>'/$([ $nw = 1 ] || echo s)}; }
}
# The run before the first review (tests() pretest) ran each own file it has cases of (TEST_CASES) in part: its pass is
# of those cases, kept as `ok<TAB><file><TAB><case>` lines in place of the `pass` line testlist.sh rerunlist() wrote of
# the whole file. The Test step's list can give that file more cases (a link's case, or a link that runs it whole:
# listown()); its runner leaves out only the cases that passed (#2169). Bug: a whole-file pass kept those from running.
partkept() { # <worktree> <exit>
  local cases=$TEST_CASES
  [ -s "$1.rerun" ] || return 0
  if [ "$2" = 0 ]; then
    # A runner can narrow a file itself. Keep only the cases it reported in that file.
    cases+=$(testrec "$1" 0 0 | jq -r '(.ranWhole // []) as $w | .ranCases // {} | to_entries[]
      | select(.key | IN($w[]) | not) | .key as $f | .value[] | [$f, .] | @tsv') || return 1
  fi
  [ -n "$cases" ] || return 0
  awk -F'\t' -v OFS='\t' 'FILENAME == ARGV[1] { if ($1 != "" && $2 != "") c[$1] = c[$1] "\n" $2; next }
    $1 == "pass" && ($2 in c) { n = split(substr(c[$2], 2), cs, "\n"); for (i = 1; i <= n; i++) if (!s["ok" OFS $2 OFS cs[i]]++) print "ok", $2, cs[i]; next }
    !s[$0]++' <(printf '%s\n' "$cases") "$1.rerun" > "$1.rerun.new" && mv -f "$1.rerun.new" "$1.rerun"
}
# The run before the first review (tests() pretest) runs the card's own changed cases alone. A list kept from a landing
# run (<worktree>.rerun, which resumeplan() copies) can name cases that failed, and the runner runs those in place of
# its selection (lib/filerun.sh; .conveyor/test-changed.sh --file, its `again`): partkept() then kept the selection as
# passed though it never ran. So before that run its `fail` lines go, and the `pass` line of each file they name (that
# file did not pass whole). The run's own list (testlist.sh rerunlist()) keeps no `fail` line of the list before it.
# A list that cannot be rewritten goes: the run then runs its whole selection.
keptfailsoff() { # <worktree>
  grep -q $'^fail\t' "$1.rerun" 2>/dev/null || return 0
  awk -F'\t' 'FNR == NR { if ($1 == "fail") f[$2] = 1; next } $1 == "fail" || ($1 == "pass" && ($2 in f)) { next } 1' \
    "$1.rerun" "$1.rerun" > "$1.rerun.new" && mv -f "$1.rerun.new" "$1.rerun" || rm -f "$1.rerun.new" "$1.rerun"
}
# The pack's test.cardFiles, a whole number above 0, else 50: how many test files a cap chooses at most, not how many a card runs (testrun.sh
# testcap(); alsoin(), below; testlist.sh readersin(); and 3 times it, testlist.sh selfirst()).
cardfiles() {
  local n
  packget test.cardFiles n 2>/dev/null && [[ $n =~ ^[1-9][0-9]*$ ]] || n=50
  echo "$n"
}
# leftout <file>...: how many of the files, each counted once, the list (fs, listcmd()'s) does not hold: of the files a
# cap left out, those that did not run (one a later step put on the list ran).
leftout() { # <file>...
  local c
  c=$(printf '%s\n' "$@" | grep . | LC_ALL=C sort -u | grep -cvxF -f <(printf '%s\n' "${fs[@]}")) || :
  echo "${c:-0}"
}
# capsentence <sentence>: listcmd()'s note (CAPNOTE) with <sentence> added, after a full stop.
capsentence() { # <sentence>
  case $CAPNOTE in '') CAPNOTE=$1 ;; *.) CAPNOTE+=" $1" ;; *) CAPNOTE+=". $1" ;; esac
}
# readcap <file>...: of the test files testlist.sh readersin() would add to the list (fs, listcmd()'s), each suite
# runner (runnersout() takes it off and names it in RUNOFF, so it takes no place of the cap) and at most test.cardFiles
# (cardfiles()) of the rest, those that failed most recently first (testcap()). Bug: a change to
# conveyor/rules/card-core.md, which each mock-card case file reads, added 36 files. READADD: the files it added;
# READLINKS: how many of them are linked files (lk); READOUT: those the cap left out, which listcmd() counts in the
# list's left (leftout()) unless a later step adds one; READCAP: the note's sentence of what the
# cap chose (READCHOSE), never how many ran or did not run.
# shellcheck disable=SC2034,SC2154 # READOUT and READCAP are read by listcmd(), and lk is its own
readcap() { # <file>...
  local f rs=() was=("${fs[@]}") CAPFILES=() CAPLEFT CAPNOTE
  fs=("$@"); runnersout; rs=("${fs[@]}"); fs=("${was[@]}")
  [ ${#rs[@]} = 0 ] || CAPMAX=$(cardfiles) CAPFIRST=0 testcap "${rs[@]}"
  for f in "${CAPFILES[@]}"; do
    fs+=("$f"); READADD+=("$f"); [ ${#lk[@]} = 0 ] || ! grep -qxF -- "$f" <<<"$(printf '%s\n' "${lk[@]}")" || READLINKS=$((READLINKS + 1))
  done
  [ "${CAPLEFT:-0}" != 0 ] || return 0
  mapfile -t READOUT < <(printf '%s\n' "${rs[@]}" | grep -vxF -f <(printf '%s\n' "${CAPFILES[@]}"))
  READCAP=${READCHOSE/'<all>'/${#rs[@]}}; READCAP=${READCAP/'<k>'/${#CAPFILES[@]}}
}
# linkcasesin <worktree>: each case testlist.sh changecases() gives runs. Its file, when the list (fs, listcmd()'s)
# does not hold it, is added with only those cases (TEST_CASES); when the list holds it with only some cases named (the
# card's own changed cases), they are added to those; one the list runs whole stays whole. LINKCASES (listcmd()'s): the
# lines it added, which the note does not count as the card's own (OWNCASES).
linkcasesin() { # <worktree>
  local f c
  while IFS=$'\t' read -r f c; do
    [ -n "$c" ] || continue
    if ! grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")"; then fs+=("$f")
    elif ! grep -qxF -- "$f" <<<"$(cut -f1 <<<"$TEST_CASES")"; then continue; fi
    grep -qxF -- "$f"$'\t'"$c" <<<"$TEST_CASES" || { TEST_CASES+=$f$'\t'$c$'\n'; LINKCASES+=$f$'\t'$c$'\n'; }
  done < <(changecases "$1")
}
# ALSOADD: the test files the changed-tests command names for the change in the file CONVEYOR_TEST_ALSO names, when
# testlist.sh nocaseask() asks it (#1829): a line `<file>` for a file to run whole, or `<file><TAB><case>` for each case
# of it to run. They are tests the command knows and the engine cannot (the tests that name a changed page). alsoin
# <worktree> adds to the list (fs), up to test.cardFiles of them (below), each that is a test file there, that the list does not hold and that is no file of
# no case (NOCASEOFF). ALSOFILES: the files it added; ALSOCASES: the lines of each one all of whose lines name a case,
# which listcmd() adds to TEST_CASES, so the file runs those cases as a card's own changed cases run. One the list holds
# already stays as it is listed. Bug: the engine took a file the command adds only into a list of more than 5 files
# that the command narrowed (selfirst()), so a card that changed only a page ran none of the cases that read it.
alsoin() { # <worktree>
  local f l cs=() CAPFILES=() CAPLEFT CAPNOTE
  ALSOFILES=(); ALSOCASES=''; ALSOOFF=(); ALSOCAP=''
  [ -n "${ALSOADD:-}" ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$1/$f" ] || continue
    ! grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")" || continue
    [ -z "${NOCASEOFF:-}" ] || ! grep -qxF -- "$f" <<<"$NOCASEOFF" || continue
    cs+=("$f")
  done < <(cut -f1 <<<"$ALSOADD" | LC_ALL=C sort -u | testpaths)
  # At most test.cardFiles of them (cardfiles()), those that failed most recently first (testcap()). Bug: a change to a function that most
  # cases call (session1() of lib/session.sh) made the command name each case file of its callers, some 220 files, and
  # all of them ran. Of the rest (ALSOOFF, which listcmd() counts in the list's left: leftout()), ALSOCAP is ALSOCHOSE's
  # note: what the cap chose, as a later step can run one of the rest (bug: the note said they did not run).
  [ ${#cs[@]} = 0 ] || CAPMAX=$(cardfiles) CAPFIRST=0 testcap "${cs[@]}"
  for f in "${CAPFILES[@]}"; do
    fs+=("$f"); ALSOFILES+=("$f")
    l=$(awk -F'\t' -v f="$f" '$1 == f' <<<"$ALSOADD")
    grep -qvE $'^[^\t]+\t[^\t]+$' <<<"$l" || ALSOCASES+=$l$'\n'
  done
  [ "${CAPLEFT:-0}" != 0 ] || return 0
  mapfile -t ALSOOFF < <(printf '%s\n' "${cs[@]}" | grep -vxF -f <(printf '%s\n' "${CAPFILES[@]}"))
  ALSOCAP=${ALSOCHOSE/'<all>'/${#cs[@]}}; ALSOCAP=${ALSOCAP/'<max>'/${#CAPFILES[@]}}
}
# covwhy <why file> <list file>: the lines the changed-tests command wrote to CONVEYOR_TEST_WHY (testlist.sh
# selfirst()), the first for each test file, each `<test file><TAB><function>`: the function of the change that selected
# that file, for listreasons()'s cov:<fn>. It accepts only that shape, of a file on the command's list (<list file>,
# its CONVEYOR_TEST_LIST), and with any other line (an empty one, a third field, a function name with a space, a file
# not on the list) it prints nothing and fails, naming the line: a reason it cannot read is not given.
covwhy() { # <why file> <list file>
  awk -F'\t' 'FILENAME == ARGV[1] { if ($0 != "") l[$0] = 1; next }
    NF != 2 || $1 == "" || $2 !~ /^[^[:space:]]+$/ { printf "covwhy: %s line %d: no <test file><TAB><function> line: %s\n", FILENAME, FNR, $0 > "/dev/stderr"; bad = 1; exit 1 }
    !($1 in l) { printf "covwhy: %s line %d: %s is not on the command'"'"'s list\n", FILENAME, FNR, $1 > "/dev/stderr"; bad = 1; exit 1 }
    { w[++n] = $0 } END { if (!bad) for (i = 1; i <= n; i++) { split(w[i], p, "\t"); if (!s[p[1]]++) print w[i] } }' "$2" "$1"
}
# listreasons <worktree>: why each file of the list (fs, listcmd()'s) is on it, the list's reasons, {<file>: <reason>},
# the first of these that holds: own, a test file of the change's own (own); spine, a file of test.cardSpine
# (TEST_SPINE, spinelist()); rerun:<case>, the first case of it that
# failed in the last run, or rerun alone for a file that failed with no case named (RERUNWHY, testlist.sh failsleft());
# link:<key>, the key of
# .conveyor/test-links.json that links it, or one of its cases, to a file the change touches (linksto()), or main:<file>
# to a file main changed (mainlinks(), MAINFROM); reader:<src>, its last pass read <src>, a file the change touches
# (READADD, readersin()): the first file of the change that selects it as readersin() does (READFROM); also, the changed-tests
# command named it (ALSOFILES, alsoin()); else cov:<fn>, the function the changed-tests command says selected it
# (COVWHY, covwhy()); else cov:<src>, the selection of the change (testsel(), selfirst()) gave it:
# the first changed file the test map gives it to, else the first changed file that is no test file. Bug it fixes: the
# list gave only a count of files, so a list that ran more than it should could not be read for why; and a file the
# coverage map selected for a change to the body of flaky() was given cov:conveyor/lib/flaky.sh, not cov:flaky.
listreasons() { # <worktree>
  local ch
  ch=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD -- 2>/dev/null) || return 1
  # reader:<src>: the first line of the change, as readersin() reads it (lessshared()), whose readers hold the file:
  # READFROM, which readersin()'s own read of the passes gave (pyreaders()'s from). Bugs: the first input of the
  # file's last pass that the change touched was named, a file most tests read (sharedRead) too, which readersin()
  # rules out: a change to tests/lib.sh and e.txt gave reader:tests/lib.sh; the whole pass cache was scanned again
  # (cachereaders()) for each line of the change.
  # Each input from a file: the map, or a list of many files, is past the length of one argument. A map that cannot be read is none ($tm[0] null).
  jq -cn --slurpfile tm <(mapread "$1" 2>/dev/null | jq -c 'objects' 2>/dev/null) --rawfile fs <(printf '%s\n' "${fs[@]}") --rawfile own <(printf '%s\n' "${own[@]}") \
    --rawfile ch <(printf '%s\n' "$ch") --rawfile ct <(testpaths <<<"$ch") --rawfile rd <(printf '%s\n' "${READADD[@]}") --rawfile al <(printf '%s\n' "${ALSOFILES[@]}") \
    --rawfile lk <(linksto "$1" '' key <<<"$ch"; [ -z "${MAINFROM:-}" ] || mainlinks "$1" "$MAINFROM" key) \
    --rawfile tc <(printf '%s' "${READFROM:-}") --rawfile rr <(printf '%s' "${RERUNWHY:-}") --rawfile cw <(printf '%s' "${COVWHY:-}") --rawfile sp <(printf '%s' "${TEST_SPINE:-}") \
    "$CASENAME"'def ls: split("\n") | map(select(. != "")); $tm[0] as $tm | ($ch | ls) as $ch | ($ct | ls | INDEX(.)) as $ct | ($own | ls | INDEX(.)) as $own
    | ($rd | ls | INDEX(.)) as $rd | ($al | ls | INDEX(.)) as $al | ($sp | ls | INDEX(.)) as $sp
    | (reduce ($lk | ls[] | split("\t")) as $l ({}; .[$l[0] | split("#")[0]] //= "link:" + $l[1])) as $lk
    | (reduce ($tc | ls[] | split("\t")) as $r ({}; .[$r[0]] = $r[1])) as $tc
    | (reduce ($rr | ls[] | split("\t")) as $r ({}; .[$r[0]] = ($r[1] | casename))) as $rr
    | (reduce ($cw | ls[] | split("\t")) as $r ({}; .[$r[0]] //= $r[1])) as $cw
    | [$fs | ls[] | . as $f | {key: $f, value: (if $own[$f] then "own" elif $sp[$f] then "spine" elif $rr[$f] then $rr[$f] elif $lk[$f] then $lk[$f]
        elif $rd[$f] then "reader:" + ($tc[$f] // $ch[0])
        elif $al[$f] then "also" elif $cw[$f] then "cov:" + $cw[$f]
        else "cov:" + ([$ch[] | select(($tm.sources[.] // []) | index([$f]))] + [$ch[] | select($ct[.] | not)] + $ch)[0] end)}] | from_entries'
}
