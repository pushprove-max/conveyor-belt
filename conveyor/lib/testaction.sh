# SPDX-License-Identifier: Apache-2.0
# Test actions (README.md, Test actions): `conveyor.sh testaction <judge|explain> <test file>` asks the Tests seat
# (the control record's tests: {cli, model, effort}) about one test file of the project, in one headless session that
# needs no code review and files no issue: judge (test health, failures and hollow cases)
# or explain (which card and what cause made it slower). With no Tests seat set it starts nothing and says why (exit 2).
# The session is given the file, its recorded times from the test lines of the card records (times, clocks, timed) and
# from the whole-suite runs, as the Tests page shows them, the
# cards that ran it, its flaky entries, its recent failures, and its newest run of them all, named (testfacts()); explain, with
# each time as the Board that asked shows it (tawhen()), and the window of the rise in its time and the commits in it that changed
# the file or a file linked to it too (tachanges()). It reads a copy of main as it is at the ask, a worktree of
# that commit whose files it cannot write ($CARDS/testactions/<id>, removed when it ends), and finds a gh that refuses
# every call first on its PATH; a Claude session has Read, Grep, Glob and Bash (read-only, no git allow rule, cb-ast when
# installed), a Codex one its read-only sandbox, an OpenCode one ocrun()'s screened read-only shell (ro-shell), and an agy
# one the read-only guard hook (agyready(), lib/agy.sh), each with read-only copies of selfheals.jsonl and declined.jsonl
# in <worktree>.rv (tasess()). The ask returns once the session has started, or is queued
# behind TAMAX running actions (taqueue()).
# Each action keeps, in $TESTACTS: <id>.json, its record: {id, action, file, project, commit (main's commit at the
# ask, the one it reads; a suite plan's, main's commit at its start: spcommit(), lib/suiteplan.sh), start (the ask while it is queued, then its start), end (null while it runs), state (queued,
# running, done, stopped, failed or timed out), cli, model, effort, limit (TESTACTION_TIMEOUT, the seconds it may run;
# a debugger's TADEBUGLIMIT, lib/testdebug.sh, with its case and round), zone and hours (explain: its --time, the zone, or null for this machine's, and the clock of its facts' times), verdict (judge: the word its text's last line names, VERDICT: <keep | speed up | split | merge | delete |
# stabilise | indirect> (taverdict()), else "no verdict"; explain: null), hollow and hollowSkipped (judge: the hollow cases its HOLLOW lines name, and the
# HOLLOW lines that could not be read: tahollow()), causes (judge: the causes of its failures its CAUSE lines name,
# tacauses()), waits (judge: the waits its WAIT lines name, tawaits()), direct (judge: the proxy parts its DIRECT lines name, with the cases the file does not define in dropped, tadirectin()), pid (the process to stop while it runs) and reason (failed: why)}; <id>.txt, the
# session's text, written as the session writes it; <id>.events and <id>.err, the CLI's output and its errors. All of
# it stays after the session ends. `conveyor.sh testaction stop <id>` ends that one session and no other, or takes a
# queued one off, unstarted. `testaction debug <test file> <case> <debugger>...`: lib/testdebug.sh (tadebug()); `testaction suite-plan [--target <min>]`, a session about the whole suite: lib/suiteplan.sh (suiteplan()); `testaction pattern-scan [<flag> <value>]...`, a session about the bug classes of the git history: lib/patternscan.sh (patternscan()).
# `conveyor.sh testaction run <test file>` is no session: it runs the file alone, now, on a test slot (tafile()).
. "${BASH_SOURCE[0]%/*}/splithelpers.sh" || return 1 # splithelpers.sh: testpick() reads the slices a recovered filing handed on (GROWTO), as lib/slices.sh does not load with every command
. "${BASH_SOURCE[0]%/*}/tasess.sh" || return 1 # tasess() and taspend()
. "${BASH_SOURCE[0]%/*}/trimtests.sh" || return 1 # the kind trim: `conveyor.sh tests trim scan` asks for it, one action a test file
# shellcheck disable=SC2034 # used in lib/mutate.sh and lib/testfiles.sh
MUTS=$TESTACTS/mutations # the mutation checks' records (lib/mutate.sh)
TAVERDICTS='keep|speed up|split|merge|delete|stabilise|indirect'
# The text of a session's output line: Claude's assistant text (stream-json), Codex's agent message (exec --json), OpenCode's text part (run --format json), agy's result response (stream-json); each ended by a newline.
TATEXT='fromjson? // empty | objects | if .type == "assistant" then .message.content[]? | select(.type == "text") | .text | strings | . + "\n"
  elif .type == "item.completed" and .item.type == "agent_message" then .item.text | strings | . + "\n"
  elif .type == "text" then .part.text | strings | . + "\n" elif .event == "result" then .result.response? | strings | . + "\n" else empty end'
# What the judge is asked of the hollow cases; the check of a Fix hollow cases card asks it too (hollowproof(), lib/speedproof.sh).
TAHOLLOWASK="name each hollow case of the file, a case that passes without proving anything, on a line of its own: HOLLOW: <case> | <kind> | <one-line reason>. The kind is one of: mock-echo (it only checks that a mock returned what the mock was told to return), text-only (it only checks that a file contains some text), no-assert (it has no assertion), defined-only (it only checks that a value is defined or truthy). Give no HOLLOW line when no case is hollow."
# What it is asked of the waits (#189): the Tests page marks a file Waits when its last run took more than 2 times its
# CPU time on the clock (WAITRATIO, lib/testrun.sh).
TAWAITASK="When its recent runs took more than 2 times their CPU seconds on the clock (clocks against times, or sec against cpu, above), the file waits more than it works: name each wait in it on a line of its own: WAIT: <case> | <kind> | <file:line> | <one-line reason>. The kind is one of: sleep, polling, timeout, lock, network, other. Give no WAIT line when it does not wait."
TAJUDGE="You judge one test file of this project: assess test health. Choose keep, delete or stabilise. Give the evidence for your choice: its recorded times below, what it tests, whether another test already proves the same behavior, and why it failed in its recent failures below. A failure with the verdict card is the test doing its job: the change of that card broke what the test checks. Choose stabilise when its failures with the verdict flaky, slow or main have a cause in the test itself: shared state, timing, order, environment or a fixture. For stabilise, name the cause of each failing case on a line of its own: CAUSE: <case> | <kind> | <one-line reason>. The kind is one of: shared state, timing, order, environment, fixture. Say what the file protects and diagnose flaky cases. Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Beside your verdict, $TAHOLLOWASK $TAWAITASK End your answer with one line: VERDICT: <keep | delete | stabilise>"
# A judge's lines `<tag>: <case> | <kind> | <reason>`, from its text: each {case, kind, reason}, or false for a line
# that starts with the tag and does not read as a case, one of the kinds and a reason. A line may start with the marks
# of a list, quote or emphasis, as the VERDICT line may.
tatagged() { # <tag> <kinds, as a regex's alternatives> <text file>
  jq -Rnc --arg t "$1:" --arg k "$2" '[inputs | sub("^[\\s*`_>-]+"; "") | select(startswith($t))
      | (capture("^" + $t + "\\s*(?<case>.*?\\S)\\s*\\|\\s*(?<kind>" + $k + ")\\s*\\|\\s*(?<reason>.*?[^\\s*`_])[\\s*`_]*$") // false)]' "$3"
}
# Its HOLLOW lines: {hollow: [{case, kind, reason}], hollowSkipped: the HOLLOW lines that do not read}.
TAHOLLOW='mock-echo|text-only|no-assert|defined-only'
tahollow() { tatagged HOLLOW "$TAHOLLOW" "$1" | jq -c '{hollow: map(objects), hollowSkipped: map(select(. == false)) | length}'; } # <text file>
# Its CAUSE lines (#188): {causes: [{case, kind, reason}]}, the cause in the test of each failing case a stabilise
# verdict names; a CAUSE line that does not read is left out.
TACAUSE='shared state|timing|order|environment|fixture'
tacauses() { tatagged CAUSE "$TACAUSE" "$1" | jq -c '{causes: map(objects)}'; } # <text file>
# Its WAIT lines (#189): {waits: [{case, kind, at, reason}]}, each wait of a file that waits more than it works; at
# is the file and line of the wait. A WAIT line that does not read (no kind of TAWAIT, no file:line) is left out.
TAWAIT='sleep|polling|timeout|lock|network|other'
tawaits() { # <text file>
  jq -Rnc --arg k "$TAWAIT" '{waits: [inputs | sub("^[\\s*`_>-]+"; "") | select(startswith("WAIT:"))
    | capture("^WAIT:\\s*(?<case>.*?\\S)\\s*\\|\\s*(?<kind>" + $k + ")\\s*\\|\\s*`?(?<at>[^|\\s`]+:[0-9]+)`?\\s*\\|\\s*(?<reason>.*?[^\\s*`_])[\\s*`_]*$")]}' "$1"
}
# Its DIRECT lines (#778): {direct: [{protects, check, cases}]}, each proxy part of a file an indirect verdict names:
# what it protects, the direct check that would replace it, and the cases (comma-separated on the line) that must keep
# passing. A DIRECT line that does not read (fewer than three parts, or no case) is left out. The cases are the text
# after the line's last | and the check all between its first and last | (#827), so a | in the check stays in it.
tadirect() { # <text file>
  jq -Rnc '{direct: [inputs | sub("^[\\s*`_>-]+"; "") | select(startswith("DIRECT:"))
    | capture("^DIRECT:\\s*(?<protects>[^|]*?\\S)\\s*\\|\\s*(?<check>.*?\\S)\\s*\\|\\s*(?<cases>[^|]*?[^\\s*`_|])[\\s*`_]*$")
    | .cases |= [split(",")[] | gsub("^[\\s`\"\u0027]+|[\\s`\"\u0027]+$"; "") | select(. != "")] | select(.cases != [])]}' "$1"
}
# The DIRECT lines of <text file> (tadirect()) as the judged <test file> in <worktree> (the judge's commit) has them
# (#827): each line keeps only the cases the file defines (casesgone(), lib/speedproof.sh) and names the others in
# dropped, as a judge may name a case of another test file. A line left with no case is kept: it still names a part.
tadirectin() { # <text file> <worktree> <test file>
  local d g
  d=$(tadirect "$1") && g=$(casesgone "$2" "$3" "$(jq -r '.direct[].cases[]' <<<"$d" | awk '!s[$0]++')") || return 1
  jq -c --arg g "$g" '($g | split("\n") | map(select(. != ""))) as $g
    | .direct |= map((.cases - $g) as $k | (.cases - $k) as $x | .cases = $k | if $x == [] then . else .dropped = $x end)' <<<"$d"
}
# A judge's fields of its record (tarun()), from its text: verdict (taverdict()), hollow and hollowSkipped
# (tahollow()), causes (tacauses()), waits (tawaits()) and direct (tadirectin() of the judged <test file> in <worktree>).
tajudged() { # <text file> <worktree> <test file>
  local v hv
  v=$(taverdict "$1")
  hv=$(tahollow "$1" 2>/dev/null) || hv='{"hollow": [], "hollowSkipped": 0}'
  jq -c --argjson v "$v" --slurpfile c <(tacauses "$1" 2>/dev/null || echo '{"causes": []}') --slurpfile w <(tawaits "$1" 2>/dev/null || echo '{"waits": []}') \
    --slurpfile d <(tadirectin "$1" "$2" "$3" 2>/dev/null || echo '{"direct": []}') '{verdict: $v} + . + $c[0] + $w[0] + $d[0]' <<<"$hv"
}
# Its verdict: the word its last line that is not blank names (VERDICT: <one of TAVERDICTS>), in lower case; "no
# verdict" when that line names none.
taverdict() { # <text file>
  local v
  v=$(grep -v '^[[:space:]]*$' "$1" | tail -n 1 | sed -nE "s/^[[:space:]*\`_>-]*VERDICT:[[:space:]*\`_]*($TAVERDICTS)([^[:alpha:]].*)?$/\1/Ip")
  jq -cn --arg v "${v,,}" 'if $v == "" then "no verdict" else $v end'
}
TAEXPLAIN="Explain the slowdown of one test file of this project. From its recorded times below, find when it became slower, which card's change made it slower, and what in that change is the cause. The window of the rise, from its last run at its usual time to its first slower run, and every commit in that window that changed the test file, a file the test map links to it or a file the map shares with most tests, each with its card, changed files and diff, are in the facts below. Weigh every commit in that window: do not blame a card only because its run was the first slower one. Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state."
# `conveyor.sh testissue <test file> <title> <body>`: the Board's File an issue about one test file (an Optimize issue,
# "Optimize the test file <file>", or a Rewrite as a direct check issue, "Rewrite the test file <file> as direct
# checks", each checked by speedproof.sh optproof(), or a speed-up; the owner read and edited the title and body), filed through the GitHub write path with the pack's
# type, its last priority and the area label of the test file (filearea(), lib/areas.sh). Each one filed is kept in $TAFILED, one line {time, event: filed, file, issue}, so the
# file's row has its issue (testspart(): the Board's Close its issue as done). It prints the issue's address.
# Run for a Foreman session (the launcher's CONVEYOR_FOREMAN=1, or the session the Foreman's mark, $ST/foreman/session,
# names: Claude Code gives a session's commands its id, CLAUDE_CODE_SESSION_ID), or while the control record's new
# issues start held (or the record cannot be read), it holds the issue in the control record, as the Foreman's
# filing hooks do, which do not see an issue filed here, and says so on stderr: a Foreman's issue is not built
# before the owner's yes. Such an issue is made with the built label, which the pick skips, and has it taken off once
# the hold is in the control record, so no pick between the two takes it.
# With the control record's rules.testissues false (the Rules tab's Cards with no GitHub issue: Tests page actions On,
# #1330) it files no issue: the card starts with no GitHub issue (testcard()), and it prints that, while new issues
# start held too: the owner asked for the card on the Board. One asked for a Foreman session (foreman.sh ask
# <project> testissue) starts held, as the Foreman's issue would: it is not built before the owner's yes.
TAFILED=$TESTACTS/filed.jsonl
# ghunfiled <what> <gh_write's exit> <gh's output>: says a filing printed no link. gh stopped at gh_write()'s time limit
# (124, or 137 once killed) may have had the issue made on GitHub with its answer lost: it is looked for before it is
# filed again (askfiling(), foreman/lib.sh, is stopped later than gh, so this is what the Foreman reads).
ghunfiled() {
  case $2 in
    124 | 137) echo "conveyor: gh was stopped at its time limit before it printed a link: GitHub may have made $1 all the same: look for it in GitHub before you file it again: $3" >&2 ;;
    *) echo "conveyor: $1 could not be filed: $3" >&2 ;;
  esac
}
# Whether an issue filed by hand (testissue(); spfile(), lib/suiteplan.sh) starts held, in the caller's fm and why from <control record> ("" unread): fm=1 and a why for a Foreman session; a why alone while new issues start held or the record cannot be read. With rules.testissues false only fm holds its card.
taheld() { local s=''; fm='' why=''; read -r s _ 2>/dev/null < "$ST/foreman/session" # <control record json>
  if [ "${CONVEYOR_FOREMAN:-}" = 1 ] || { [ -n "$s" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$s" ]; }; then why='it was filed for a Foreman session' fm=1
  else case $(jq -r '.start // empty' <<<"$1" 2>/dev/null) in queue) ;; held) why='new issues start held' ;; *) why='the control record cannot be read' ;; esac; fi; }
# Holds issue <n>, made with the built label as taheld() gave a why (testissue(), cardnew(); spfile()), then takes the label off; says which on stderr.
tahold() { # <issue number> <why>
  if ! locked control hold "$1" > /dev/null 2>&1; then echo "conveyor: #$1 is filed, but could not be held ($2): hold it (conveyor.sh control hold $1) unless the owner has said yes to it, and take the $BUILT label off it, which the belt skips" >&2
  elif gh_write issue edit "$1" --remove-label "$BUILT" > /dev/null 2>&1; then echo "conveyor: #$1 is held, as $2: release it (conveyor.sh control release $1) once the owner says yes" >&2
  else echo "conveyor: #$1 is held, as $2, but the $BUILT label could not be taken off it: take it off before you release it (conveyor.sh control release $1), as the belt skips an issue with it" >&2; fi; }
# TESTFILED is the issue's number, or the id of the card with no GitHub issue; '' when none was made. FILEAT, when set,
# is the commit whose <test file> the issue is about: one that the branch no longer has (trimback(), lib/trimtests.sh).
testissue() { # <test file> <title> <body>
  local out n why='' c fm='' rc a
  TESTFILED=''
  [ $# = 3 ] && [[ -n ${2//[[:space:]]/} && $2 != *$'\n'* && -n ${3//[[:space:]]/} ]] || { echo "usage: conveyor.sh testissue <test file> <title> <body>" >&2; return 2; }
  [[ -n $1 && $1 != /* && /$1/ != */../* && /$1/ != */./* && $1 != *$'\n'* ]] && [ "$(git -C "$MAIN" cat-file -t "${FILEAT:-refs/heads/$BRANCH}:$1" 2>/dev/null)" = blob ] \
    || { echo "conveyor: $1 is not a file of ${FILEAT:-$BRANCH}; nothing filed" >&2; return 2; }
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; nothing filed" >&2; return 1; }
  c=$(ctl 2>/dev/null) || c=''; taheld "$c"; a=$(filearea "" "$1") || a='' # the area label of its test file (lib/areas.sh)
  if [ "$(jq -r '.rules.testissues' <<<"$c" 2>/dev/null)" = false ]; then testcard "$@" "${fm:+foreman}"; return; fi
  # An issue to be held is made with the built label, which the pick skips, until the hold is in the control record.
  out=$(gh_write issue create --title "${2:0:200}" --label "$TYPE" --label "$(jq -r '.[-1]' <<<"$PRIOS")" ${a:+--label "$a"} ${why:+--label "$BUILT"} --body "$3" 2>&1); rc=$?; n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1); n=${n##*/}
  [ -n "$n" ] || { ghunfiled "the issue about $1" "$rc" "$out"; return 1; }
  TESTFILED=$n
  grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1 # at once, as cardnew() prints it
  jq -cn --arg t "$(clock)" --arg f "$1" --argjson n "$n" '{time: $t, event: "filed", file: $f, issue: $n}' >> "$TAFILED" \
    || echo "conveyor: #$n is filed, but its record could not be written: the row of $1 does not show it" >&2
  [ -z "$why" ] || tahold "$n" "$why"
  waketouch
}
# A card with no GitHub issue (testissue() with rules.testissues false, #1330; a Foreman order, a review follow-up, a release
# fix card or a split part with its rule false: cardnew(), followups(), splitcards()), a card of issue 0 as a main-red fix
# card is. $TACARDS keeps {cards: [{file, label, labels, parent, title, body, time, id, card, held, was, filed, filedUrl}]}: the test file
# (null for a card of another kind, which has its label, the name the Board shows it by, its stand-in issue's labels and, for a
# review follow-up or a split part, its parent issue instead),
# the title and body the action would have filed, when it was asked, its card id (id, made here, so another card can
# wait on it before it is picked: testpick()), card, null until the loop picks it (testpick()), held (true until
# `control release <id>`: testcardact(), lib/testcardact.sh), foreman (true for one a Foreman session asked with
# testissue(), kept after its release: only such a card can be the fix a Foreman files for main, redfix.sh redtacard();
# false for any other; an entry an older engine wrote has none until `control hold` or `release` gives it one), was (the cards of it given back, oldest first) and filed and filedUrl (the
# issue File on GitHub filed from it: cardissue()). One writer at a time (a lock of its own). It keeps every card not
# picked yet, the newest 200 picked ones (card() reads a picked card's record while it builds, and the Board's Landed
# today shows a landed one's) and the older ones tcadd() keeps (each split part among them). Prints that the card is queued; one held also says on
# stderr how to release it.
TACARDS=$TESTACTS/cards.json
# Foreman reserves "Fix ... on main" for repairs. Keep the Tests page title for released and retried cards.
# TAREDTITLE is shared with testcardact.sh so releasing a pre-upgrade held card marks only repair titles as foreman.
# Both type guards return a boolean (never empty via `strings`), so `.foreman = (... and redtitle)` keeps entries with null file or title.
TAREDTITLE='def redtitle: (.file | type == "string" and length > 0) and (.title | type == "string") and (.title == ("Tests page: " + .file) or (.title | test("^Fix .+ on main\\b")));'
TAREDFIX="$TAREDTITLE"' def redtest($files): .foreman == true and redtitle and (.file | IN($files[]));'
testcard() { # <test file> <title> <body> [held [<why it is held>] | foreman]
  local id
  id=$(tcadd "$1" "$2" "$3" "${4:-}") || return 1
  # shellcheck disable=SC2034 # read by trimfile() (lib/trimtests.sh)
  TESTFILED=$id
  [ "${4:-}" != held ] && [ "${4:-}" != foreman ] || echo "conveyor: card $id is held, ${5:-as it was asked for a Foreman session}: release it (conveyor.sh control release $id) once the owner says yes" >&2
  echo "Card queued with no GitHub issue: ${2:0:200}"
}
# The record's one writer, for every kind of card with no GitHub issue: <test file> "" for a card of another kind, which
# the Board shows by <label> (a Foreman order, a review follow-up, a release fix card or a split part: cardnew(),
# followups(), splitcards()) in place of "Tests page: <file>"; <labels json> the labels its stand-in issue has
# (testcardissue()), the pack's type and last priority when none, with an area label added when they have none (that
# of <test file>, else of the file <body> names, else the map's other: filearea(), lib/areas.sh; none with no map); <parent> the issue a review follow-up or a split part
# follows up (parent in the entry: a run limited by --only to that issue takes the card, testpick()). Prints the card's id. A card not held wakes the loop (wakeloop(), lib/control.sh), so a loop asleep on its timer picks it at once; a held one waits for its release, which wakes it then.
# A caller whose filing rests on a value that can change before the lock is taken sets TCPUT to its own function, run
# in place of tcput() with the same arguments: it checks the value again and calls tcput() (_cirepair_put(), lib/cirepair.sh).
tcadd() { # <test file> <title> <body> <"held", "foreman" (held, asked for a Foreman session) or ""> [<label> [<labels json> [<parent issue>]]]
  local lock rc=0; mkdir -p "$TESTACTS" 2>/dev/null
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; no card started" >&2; return 1; }
  "${TCPUT:-tcput}" "$@" || rc=1; exec {lock}>&-; [ "$rc" != 0 ] || [ "${4:-}" = held ] || [ "${4:-}" = foreman ] || wakeloop; return $rc
}
tcput() { local rec id drop; rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || rec='[]' # tcadd() with TACARDS.lock held by the caller (tcadd(), healsbatch())
  id=$(tcfree "$rec")
  # The picked cards the trim may drop (none with the records unread): those whose work is on main (TADONE), but one whose proof deleted or merged its test file (bugproof speed.fix), the only source of its removed mark (testspart()), and a split part
  # (label "Split part of #<n>"), which the next card of a stopped split finds here by its body (splitmade(), lib/slices.sh; bug: a landed part was dropped, and made again; one an older engine dropped, splitgone() finds by its picked line).
  # A card blocked, open or given back (`retry`) keeps its entry, which the loop picks it again by (testpick()). So does one whose id or a card given back (was), not the card it landed as, a `Depends on:` line in the record names: it alone names the card it landed as, when that is a later card of the entry (a shut card landed by hand: `land-branch`), so the dependent waited with no end (cardlanded(), partfree()). A line that names the landed card itself (a review follow-up's, fufile.sh) finds it with no entry.
  # A card blocked after it landed (its last end line, CARDEND, is blocked: a landing whose filing failed, ASKEDUNREAD)
  # is one blocked too: the ended list, older, is read first, so that line is the last. Bug: the trim dropped its entry,
  # and `retry <card>` of it filed only its own follow-ups, not those of the cards given back before it (was).
  drop=$({ endedrecs && stdb ask issue cards 0 || echo '"unread"'; } | jq -cn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$CARDEND"'[inputs] | if any(.[]; . == "unread") then {}
    else [.[] | objects | select((.card | type) == "string")] | group_by(.card)
      | map(select(any(.[]; '"$TADONE"') and (cardend.step != "blocked") and (any(.[]; .step == "bugproof" and (.speed.fix? | IN("deleted", "merged"))) | not)) | {key: .[0].card, value: true}) | from_entries end' 2>/dev/null) || drop='{}'
  # The record goes to jq on its input, and the body as a file: Linux refuses an argument over 128 KiB.
  # A card filed held is filedheld too, until a release (testcardact()): askheldgone() (lib/needsask.sh) releases on its
  # Needs-you item's answer only a hold so marked, the hold the item asks about.
  jq -c --arg f "$1" --arg t "${2:0:200}" --rawfile b <(printf '%s' "$3") --arg at "$(clock)" --arg id "$id" --arg held "${4:-}" --arg label "${5:-}" --arg labels "${6:-}" --arg parent "${7:-}" --slurpfile drop <(printf '%s' "$drop") \
    --arg area "$(filearea "" "${1:-$3}" 2>/dev/null)" --arg ap "${AREA:-}" --arg ty "${TYPE:-}" --argjson pr "${PRIOS:-[]}" \
    "$DEPS"'. + [{file: (if $f == "" then null else $f end), title: $t, body: $b, time: $at, id: $id, card: null}
      + {foreman: ($held == "foreman")} + (if $held == "held" or $held == "foreman" then {held: true, filedheld: true} else {} end) + (if $label == "" then {} else {label: $label} end)
      + (($labels | if . == "" then null else fromjson end) as $l | if $area == "" or any(($l // [])[]; startswith($ap)) then (if $l == null then {} else {labels: $l} end)
         else {labels: (($l // [$ty, $pr[-1]]) + [$area])} end)
      + (if $parent == "" then {} else {parent: ($parent | tonumber)} end)]
    | ([to_entries[] | select(.value.card != null) | .key] | .[:-200]) as $old | ([.[] | select(.body // "" | type == "string") | carddeps[]] | INDEX(.)) as $need
    | {cards: [to_entries[] | select((.key | IN($old[])) and $drop[0][.value.card] == true and ((.value.label | strings) // "" | test("^Split part of #[1-9][0-9]*$") | not) and (.value.card as $c | any(.value.id, (.value.was // [])[] | strings | select(. != $c); $need[.] != null) | not) | not) | .value]}' <<<"$rec" > "$TACARDS.new" \
    && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; echo "conveyor: the record of the Tests page's cards could not be written; no card started" >&2; return 1; }
  echo "$id"
}
# `conveyor.sh card [--release <version>] <title> <body>`: a card the Foreman's owner ordered (the Foreman runs it as
# `foreman.sh ask <project> card ...`), or with --release the fix card of a red test file of a release's suite, whose body
# then has the line `Release fix: <version>` (relfixes(), lib/fulltest.sh). An order that files an issue is refused with
# no `## Cause` section, as the Foreman's filing hook refuses a fix issue.
# Its type label (labels.type) follows the body, read with its fenced blocks out: a `Labels:` line gives the type and
# area labels it names, as a plan's issue reads it (planlabels(), lib/issueform.sh); with none, a fix's body (a
# `## What happens now` section, fixbody()) gets the type label and any other none, so a cleanup or a feature is not
# held to the bug-card check (bug #3197: every order had it). A release's fix card (--release) always has it.
# With the control record's rules.foremanissues (rules.releaseissues for --release) false (the Rules tab's Cards with no
# GitHub issue) it starts a card with no GitHub issue (tcadd()), held until the owner's yes, as an issue the Foreman files
# is. Otherwise it files the issue, with that type label, the last priority and the area label of the file its body, else its title, names (cardarea(), lib/areas.sh), and holds it; the issue is made with the
# built label, which the pick skips, taken off once the hold is in the control record. Prints what it started or filed.
cardnew() { # [--release <version>] <title> <body>
  local rule=foremanissues label='Foreman order' body='' out n u nocard rc a h l ty=$TYPE
  [ "${1:-}" != --release ] || { [[ ${2:-} =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || { echo "usage: conveyor.sh card [--release <version>] <title> <body>" >&2; return 2; }
    rule=releaseissues label='Release fix'; body=$'\n\nRelease fix: '$2; shift 2; }
  [ $# = 2 ] && [[ -n ${1//[[:space:]]/} && $1 != *$'\n'* && -n ${2//[[:space:]]/} ]] || { echo "usage: conveyor.sh card [--release <version>] <title> <body>" >&2; return 2; }
  body=$2$body; a=$(cardarea "$1" "$body") || a=''
  if [ "$rule" = foremanissues ]; then
    # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
    h=$(unfenced 0 "" "$body") || { printf -v h "$UNFENCED_WHY" "$h"; echo "conveyor: $h Nothing filed." >&2; return 2; }
    l=$(planlabels "\"${1:0:200}\"" "$h") || return 2
    if [ -n "$l" ]; then ty=${l%%$'\t'*} l=${l#*$'\t'}; a=${l:-$a}
    else fixbody "$h"; rc=$?; [ "$rc" = 0 ] || ty=''; [ "$rc" = 0 ] || [ "$rc" = 3 ] || { echo "conveyor: whether the body is a fix's (a \"## What happens now\" section) could not be read (exit $rc); nothing filed" >&2; return 2; }; fi
  fi
  nocard=$(ctl 2>/dev/null | jq -r --arg r "$rule" '.rules[$r] == false' 2>/dev/null)
  if [ "$nocard" != true ] && ! grep -qE '^[[:space:]]*##[[:space:]]+Cause[[:space:]]*$' <<<"$body"; then
    echo 'conveyor: an order that files an issue needs a "## Cause" section: the source of the problem, a place in the code that already solves the same problem (or that none was found), and what the reader sees when the data is stale or missing. Add it and run the command again.' >&2; return 2
  fi
  if [ "$nocard" = true ]; then
    n=$(tcadd "" "$1" "$body" held "$label" "$(jq -cn --arg t "$ty" --argjson p "$PRIOS" --arg a "$a" '[$t, $p[-1], $a] | map(select(. != ""))')") || return 1
    echo "conveyor: card $n is held, as it was asked for a Foreman session: release it (conveyor.sh control release $n) once the owner says yes" >&2
    echo "Card queued with no GitHub issue: ${1:0:200}"; return 0
  fi
  # Made with the built label, which the pick skips, until the hold is in the control record (as testissue() does).
  out=$(gh_write issue create --title "${1:0:200}" ${ty:+--label "$ty"} --label "$(jq -r '.[-1]' <<<"$PRIOS")" ${a:+--label "$a"} --label "$BUILT" --body "$body" 2>&1); rc=$?; u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); n=${u##*/}
  [ -n "$n" ] || { ghunfiled "the issue" "$rc" "$out"; return 1; }
  echo "$u" # at once: an ask stopped at its limit while the hold waits still has the link (askfiling(), foreman/lib.sh)
  tahold "$n" 'it was filed for a Foreman session'
}
# Takes the entry of <card id> out of the record while no card has picked it (a follow-up withdrawn: unfile()). A picked
# one stays: its card is on the belt. One writer at a time, as tcadd() is. Synced to disk with its folder, so a line written after (the blocked line of the parent card) never outlives a power cut that keeps the card queued. Fails when the record cannot be locked, read, written or synced.
tcdrop() { # <card id>
  local lock rec
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || { exec {lock}>&-; return 1; }
  jq -c --arg c "$1" '{cards: map(select(.id != $c or .card != null))}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" && stdb sync "$TACARDS" || { rm -f "$TACARDS.new"; exec {lock}>&-; return 1; } # bug: a write that failed returned 0, and unfile() counted the card withdrawn
  exec {lock}>&-
}
# A card id no card has yet: its second, its project and its issue 0, as every card of issue 0 is named. One that a
# card of the records, a retried line or an entry of the record given (its id, its card or one of its was) has goes to
# the next second at once, with no wait for the clock, so cards added in one burst under the lock (Optimize of many
# files) do not take a second each (#1859). Every other card of issue 0 (a main-red fix card, redpick(), lib/mainred.sh;
# a land-branch card, pickbranch(), lib/lane.sh) takes its id here too, under the record's lock, so none takes a later
# second a queued entry holds.
tcfree() { # <the record's cards json>
  local card t; t=$(date -u +%s)
  while card="c$(export TZ=UTC; printf '%(%Y%m%dT%H%M%S)T' "$t")-$CTAG-0"; [ -n "$(stdb ask card "$card")" ] || [ "$(stdb ask hascard retried "$card")" = true ] \
    || jq -e --arg c "$card" 'any(.[]; . as $e | $c | IN($e.id, $e.card, ($e.was // [])[]))' <<<"$1" >/dev/null; do t=$((t + 1)); done
  printf '%s' "$card"
}
# Under the lock (pick()), after the main-red fix cards and ahead of the queue: the first card with no GitHub issue,
# in the order below (placed in `control order` first, then the oldest), that is not picked yet, not held (testcardact()), and whose `Depends on:` lines name no card id (c<date>T<time>-<project>-<issue>,
# 0 for a card of no issue) that has not landed or ended as already done (TADONE): the card of that id, or the card now of the entry
# that id is or was, and no issue (#N) that is open and has not landed, or still files its follow-ups (waitsof() and filingnow(), as upnext() reads it), and that has none of
# its labels set to never build (rules.never). A review follow-up's body names its parent card so, so it waits for its parent to land; it also waits on each open issue its parent issue's `Depends on:` lines name, read at each pick (tcparents(), lib/partwait.sh). Any size: no split
# check reads it (card()). A split part whose note names a card with a plan no split line records (unrecorded, SPLITUNREC in lib/splithelpers.sh: a card given back as it filed, depsback(), lib/pick.sh) waits, as splitwait (snapshot/upnext/) holds such an issue. Bug: the first part built while its parent waited on an open dependency. It is picked as its own id the first time, under a new id after that. Its picked line has
# the action's title and its test file (testFile), which the Board shows it by, and its entry's id (entry: the snapshot's queue.cards drops the entry a card started since the build took, commands/snapshot.sh). Beyond the cap (BEYOND, REDFILES: pick.sh redtests()), only a Foreman fix matching TAREDFIX, its line saying why (beyond). Prints "<card> 0 false", `wait` when
# the machine holds it back, nothing when no card waits. With the lanes (pick(), lib/cardlanes.sh) only a card of a kind a free lane starts (LANETAKE), its line naming its kind and lane (LANEOF); asked to look only (TCPROBE), the kind of each ready card, picking none. A card whose lines left the card records (`retry <card id>`,
# lib/issues.sh, or a stop of the loop, lib/run.sh) is given back: its entry is picked again, the card it was added
# to was, so the new card starts from its kept work (resumeplan(), lib/card.sh). First, a card blocked the first time
# is given back so, with no one asked (TCRETRY, lib/partwait.sh, on its blocked line; TACARDSHELD tells retry() this holds TACARDS.lock); blocked again, it stays blocked, for the owner in
# Needs you (a card blocked only waiting on a shut sibling, in its entry's depBlocks, lib/partwait.sh, was no try). Not one stopped for the owner's yes, nor one whose session asks the owner or waits for the owner's decision (ASKSOWNER, NEEDSOWNER: ownerwait(), lib/donewhen.sh): each waits on the owner, not on a second try. With the records of
# issue 0 unread, nothing is retried, nor outside the records' lock (LOCKHELD unset), as retry() rewrites the card records and a line another card adds meanwhile would be lost. A probe reads cards due for retry as given back.
# The loop uses pickbacks() for that reading. pickstart() gives back the chosen card before starting its replacement.
# After the pick, tcback() gives back the other cards due for retry.
# A run limited by --only (ONLY, a json list of issues) takes only the cards that follow up one of them (parent: a review follow-up
# or a split part), as it takes their issues': an issue it names grows to its GitHub parts (an open parent's, and each open issue whose umbrella it is) and the follow-ups of its cards, as
# upnext() grows it (snapshot/upnext/), so a follow-up of a part of a named umbrella is taken; with the Follow-ups rule off (rules.followups false) no follow-up card or split part
# is taken, as no follow-up issue is (snapshot/upnext/): a card is one by its follow-up label. While the release limit is on (RELONLY: rellimit(), lib/pick.sh), only its cards. Under a pause (PAUSEONLY: pick(), lib/pickserver.sh; pick(), lib/pickserver.sh, for a red release's fix cards) it gives back only the cards of its release limit (the notes card or a fix card, blocked on its first build) and blocks no part: the other cards wait. A slice that the filing of a grown change closes (replaces, on its start line in the card records or the retried lines: legacy records) counts as filed from its parent, as upnext() reads it (snapshot/upnext/). Start with the last start line that saw the slice open, or the first if none did (growgone()).
# A grown slice ($gl) counts as a replacement only if it takes a file listed for the closed slice on that filing card's own start line.
# A handoff ($nh) must name the closed slice and share a file with it across those start lines combined ($o). growresume() records the targets in to.
# For older handoffs without to, growto() in lib/splithelpers.sh finds the open slices filed in its place. A card whose `Depends on:` names it waits on that parent and on those slices until each lands or closes ($fw). Bugs: the closed slice was no wait, and the card started before its replacement landed; then it started once the parent landed, with the replacement still open. The queue is read once a pick (pick(), lib/pick.sh): with TCKEEP set, this prints its reading (a key, the order, the record and the cards it can take, before the order's first ready issue and the lanes are applied), which pick() keeps in TCKEPT; a later call with the same key (upkey() of the issues, PAUSEONLY, the record and the control record as read then) reads TCKEPT, not the queue. TCKEPT ends with the pick.
testpick() { # <the open issues json> [the first ready issue] [entry index for control now, with TCKEEP]
  local lock rec i k card have h=1 old fuoff never open at iss cards gone c far parts ord rl keep key='' rows dl look='' off
  [ -s "$TACARDS" ] || return 0
  if [ -z "${LOCKHELD:-}" ] && [ -n "${TCPROBE:-}${TCKEEP:-}" ]; then look=1; fi
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && { { [ -n "${TCKEEP:-}" ] && [ -z "${LOCKHELD:-}${TCPROBE:-}" ]; } || flock "$lock"; } || { echo "conveyor: the record of the Tests page's cards could not be locked; its cards wait" >&2; return 1; } # the pick's plan writes nothing and takes no lock: its commit reads the record again
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || rec='[]'
  c=$(ctl 2>/dev/null) || c=null
  [ -z "${TCKEPT:-}${TCKEEP:-}" ] || { upkey key "$1"; key=$(printf '%s\n' "$key" "${PAUSEONLY:-}" "$rec" "$c" | p_sha256) || key=''; }
  if [ -n "$key" ] && [ -z "${TCKEEP:-}" ] && rows=$(tckept "$key"); then { read -r ord; read -r rec; rows=$(cat); } <<<"$rows"; else
    fuoff=$(jq -r 'if .rules.followups == false then true else false end' <<<"$c" 2>/dev/null) || fuoff=false
    never=$(jq -c '.rules.never // []' <<<"$c" 2>/dev/null) || never='[]'; ord=$(jq -c '.order // [] | arrays' <<<"$c" 2>/dev/null) || ord='[]'
    open=$(jq -c 'map(.number)' <<<"${1:-[]}" 2>/dev/null) || open='[]'; at=$(ISSUESREADAT=$(issuesreadat) jq -c "$DEPS"'readat' <<<"${1:-[]}" 2>/dev/null) || at=null; iss=$(jq -c '[.[] | objects | select(.body | strings | contains("Follow-up of #"))]' <<<"${1:-[]}" 2>/dev/null) && iss=$(ownbodied "$iss") || iss='[]' # the open grown slices' notes (growto())
    parts=$(jq -c '[(.[] | select((.parts // []) != []) | {k: .number, v: [.parts[] | .number | numbers]}), (.[] | select(.umbrella | numbers) | {k: .umbrella, v: [.number]})] | group_by(.k) | map({key: (.[0].k | tostring), value: (map(.v[]) | unique)}) | from_entries' <<<"${1:-[]}" 2>/dev/null) || parts='{}'
    # The unheld cards not picked yet are read as an issue is: the state of each issue of another repository their `Depends on:` lines name is asked now (farstates()), a review follow-up's parent issue's lines with its own (pdeps, punread: tcparents(), lib/partwait.sh); a card with a `Depends on:` line that is neither a list of #N nor one card id (baddeps, DEPS in lib/prompts.sh: `repo #12oops`, `#2 3`) is not picked, as such an issue is not; the record and its far states go to jq on its input, as Linux refuses an argument over 128 KiB. A card given back (card set, its lines gone) is picked again, so it is asked as one not picked yet is; one that landed is not picked again, so it is not asked. The ended list's lines (endedrecs(), lib/records.sh) count as the records': a card whose lines went to the archive ended, and is not given back; a parent card that landed so is landed.
    have=$(stdb ask issue cards 0 && echo && pickended) || h=0; rec=$(tcparents "$rec" "${1:-[]}" "$have") || { exec {lock}>&-; echo "conveyor: the review follow-ups' parent issues could not be read; the Tests page's cards wait" >&2; return 1; }
    tcparentskeep "$rec" # the parents' lines for the idle turn's check (pickfar(), lib/turns.sh)
    far=$(tcfar "$rec" "$have") \
      && rec=$(printf '%s\n%s\n' "$rec" "$far" | jq -cs 'transpose | map(.[0] + (.[1] | if .far then {far} else {} end))') \
      || { exec {lock}>&-; echo "conveyor: the issues of other repositories the Tests page's cards depend on could not be read; its cards wait" >&2; return 1; }
    cards=$(recs) && gone=$(pickretried) || { exec {lock}>&-; return 1; }
    if [ "$h" = 1 ] && [ -z "${ONLY:-}" ]; then # under a pause only its release limit's cards (the notes card) are given back; with that limit unread, none is
      keep=null; [ -z "${PAUSEONLY:-}" ] || keep=$(jq -ce '.cards | arrays' <<<"${RELONLY:-null}" 2>/dev/null) || keep='[]'; mapfile -t rl < <(tcfirst "$rec" "$have" "$keep")
      if [ -n "$look" ]; then [ ${#rl[@]} = 0 ] || have=$(jq -Rc --args 'fromjson? | objects | select(.card | IN($ARGS.positional[]) | not)' "${rl[@]}" <<<"$have") || h=0
      elif [ -n "${LOCKHELD:-}" ]; then for old in "${rl[@]}"; do tcretry "$old"; done; [ ${#rl[@]} = 0 ] || have=$(stdb ask issue cards 0 && echo && pickended) || h=0; fi
    fi
    # The cards of an issue that a `Depends on:` line of an unheld card not picked yet (or given back) names (a review follow-up's parent card), or its parent issue's line names (pdeps): their lines are read too, in one ask of the state store (`card <id> -- card <id> ...`); a held or picked card's lines are not read, as it is not picked.
    mapfile -t dl < <(printf '%s\n%s\n' "$rec" "$have" | jq -Rrn --argjson h "$h" "$DEPS"'input | fromjson as $r | ([inputs | fromjson? | objects | .card | strings] | INDEX(.)) as $have | [$r[] | select((.held | not) and (.card == null or ($h == 1 and $have[.card] == null))) | .body = (.body // "") + "\n" + (.pdeps // "") | carddeps[] | select(test("-[1-9][0-9]*$"))] | unique | map("card", ., "--") | .[:-1][]'); [ ${#dl[@]} = 0 ] || have+=$'\n'$(stdb ask "${dl[@]}" 2>/dev/null)
    declare -F offlanded >/dev/null || { exec {lock}>&-; echo "conveyor: the pick of the Tests page's cards needs offlanded() (lib/lane.sh), which this command did not load" >&2; return 1; }; off=$(offlanded <<<"$have") || off='' # off: read once, for partfree() and below
    [ "$h" = 0 ] || [ -n "${PAUSEONLY:-}" ] || [ -z "${LOCKHELD:-}$look" ] || { have=$(partfree "$rec" "$have" "$look" "$off"); [ -n "$look" ]; } || rec=$(partshut "$rec" "$have") # a card blocked on a shut sibling now done is given back; one waiting on a sibling still shut is blocked once, not picked (lib/partwait.sh); a look and the pick's passes read the first as given back, and block none (tcback())
    # The cards it can take, as "<index> <place in the order, or null> <kind>" lines, in order; a review follow-up of an issue waits while a split part of that issue is in flight or can be taken now (splitwait(), lib/partwait.sh).The record and the lines go to jq on its input: Linux refuses an argument over 128 KiB. A landed commit of a card with no GitHub issue that main does not hold (off: offmain(), lib/lane.sh) is not done, as upnext() (lib/pick.sh), slicetake() and umbrellas() read it, so a card whose `Depends on:` names it waits (bug: with push off and defaultBranch set to a branch from before a split part landed, its sibling started). Main unread, or a read that fails: none. A command that did not load lib/lane.sh is refused, as the pick needs the landing check.
    rows=$(printf '%s\n%s\n' "$rec" "$have" | jq -Rrn --argjson h "$h" --argjson only "${ONLY:-null}" --argjson rf "${REDFILES:-null}" --argjson rel "${RELONLY:-null}" --argjson fuoff "${fuoff:-false}" --argjson never "${never:-[]}" --argjson open "${open:-[]}" --argjson at "${at:-null}" --argjson parts "$parts" \
    --argjson why "${3:-null}" --slurpfile cards <(printf '%s' "$cards") --slurpfile retried <(printf '%s' "$gone") --arg fu "$FOLLOWUP" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --argjson ord "${ord:-[]}" --rawfile off <(printf '%s' "$off") \
    --slurpfile iss <(printf '%s' "$iss") --argjson ow "${PACKOWNERS:-[]}" "$DEPS$CARDKIND$BODYLINES$OPENEDBY$GROWSLICE$GROWTO$SPLITUNREC$SPLITWAIT$TALANDED$TADEPLANDED$TAREDFIX"'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | ($l | map(.card | strings) | INDEX(.)) as $have | talanded($l; $off) as $landed
    | landed($cards) as $idone | filingnow($cards; $at) as $inow | ($cards | map(select(.followups))) as $fc | ($cards + $retried) as $al | ($al | unrecorded) as $unrec | ([$al[] | select(.step == "grown") | .issue as $p | .grown.filed as $f | {p: $p, c: .card, s: [.grown.slices // [] | arrays | to_entries[] | {p: $p, n: ($f[.key]? // null), f: (.value.files? // [] | arrays)} | select(.n | numbers)]} | select(.s != [])]) as $gl
    | ([$al[] | select(.step == "start") | .issue as $p | .handed // empty | arrays | .[] | objects | (.files // [] | arrays) as $hf | .n as $w | .to // empty | arrays | .[] | numbers | {p: $p, w: $w, n: ., f: $hf}] + growto($al; $iss[0]; $ow)) as $nh
    | ([$al[] | .issue as $p | .card as $c | (.time // "") as $t | .replaces // empty | arrays | .[] | objects | {p: $p, n, c: $c, t: $t, open, o: (.files // [] | arrays)}] | sort_by(.t) | group_by([.p, .n])
      | map(([to_entries[] | select(.value.open == true) | .key] | last // 0) as $i | .[$i] as $by | ([.[$i:][].o[]] | unique) as $o
        | [.[$i:][] as $start | $gl[] | select(.p == $by.p and .c == $start.c) | .s[] | select(any(.f[]; IN($start.o[]))) | .n] as $gs
        | {issue: $by.n, followups: ([$by.p] + $gs + [$nh[] | select(.p == $by.p and .w == $by.n and any(.f[]; IN($o[]))) | .n])})) as $rp | ($fc + $rp) as $fw
    | def withparts: . as $o | . + [$o[] | $parts[tostring] // [] | .[]] | unique;
      def grow: . as $o | (ups($fc; $o) | withparts) as $n | if $n == ($o | unique) then $n else $n | grow end;
      (if $only == null then null else $only | grow end) as $only
    | taentlanded($l; $landed) as $entrylanded | def cardlanded($d): $d | tadeplanded($r; $landed; $entrylanded); # tadeplanded(), lib/paths.sh: an id no entry names (an older engine trimmed a landed split part) is landed when a card picked with it as its entry landed (a retry). Bug: its dependent waited with no end
    [$r | to_entries[] | select((.value.held | not) and (.value.card == null or ($h == 1 and $have[.value.card] == null))
      and ($only == null or (.value.parent | IN($only[]))) and ($rf == null or (.value | redtest($rf))) and ($rel == null or ([.value.id, .value.card, (.value.was // [])[]] | any(IN($rel.cards[])))) and (($fuoff | not) or ((.value.labels // []) | index($fu) == null))
      and ((.value.labels // []) | any(IN($never[])) | not) and ([.value.body // "" | split("\n")[] | splitnote | .c | strings | select($unrec[.] == true)] == [])
      and (.value.punread | not) and (.value | .body = (.body // "") + "\n" + (.pdeps // "") | waitsof($fw; $open; $idone; $inow) == []) and (.value | cardbaddeps == [])
      and all(.value | .body = (.body // "") + "\n" + (.pdeps // "") | carddeps[]; cardlanded(.)))] | splitflight($l) as $sf | . as $ok | map(select(.value | splitwait($sf; $ok) == []))
    | if $why != null then
        any(.[]; .key == $why) as $ready | $r[$why]
        | {ready: $ready, entry: ., deps: [carddeps[] | select(cardlanded(.) | not)], parts: splitwait($sf; $ok)} | tojson
      else map(.place = (.value as $e | [($e.id, $e.card, ($e.was // [])[] | strings), ($e.parent | numbers | . as $p | ., ($parts | to_entries[] | select(.value | index([$p])) | .key | tonumber)) | . as $x | $ord | index($x) | numbers] | min)) | sort_by([.place == null, .place]) | .[] | "\(.key) \(.place) \(.value | cardkind($fu))" end')
  fi; [ -z "${TCKEEP:-}" ] || { [ -z "$key" ] || printf '%s\n' "$key" "$ord" "$rec" "$rows"; exec {lock}>&-; return 0; }
  rows=$(tcready "$rows" "$rec" "$ord" "${2:-}") || { exec {lock}>&-; return 0; }
  while read -r i k; do
    [ -n "$i" ] || continue; [ -z "${TCPROBE:-}" ] || { [ "$TCPROBE" != id ] || printf 'c:%s ' "$(jq -r --argjson i "$i" '.[$i].id // empty' <<<"$rec")"; echo "$k"; continue; }; [ -z "${LANEON:-}" ] || [[ $LANETAKE == *" $k "* ]] || continue
    tctake "$rec" "$i" "$k" "$lock"; return
  done <<<"$rows"; exec {lock}>&-
}
tctake() { # <the record's cards json> <index> <kind> <lock>
  local rec=$1 i=$2 k=$3 lock=$4 card l fu
  roomwait 0 || { exec {lock}>&-; echo wait; return 0; }
  fu=$(fupickfields "$rec" "$i") || { exec {lock}>&-; echo "conveyor: the root issue of the review follow-up could not be read; the card was not picked" >&2; return 1; }
  card=$(jq -r --argjson i "$i" '.[$i] | select(.card == null) | .id // empty' <<<"$rec")
  if [ -z "$card" ] || [ -n "$(stdb ask card "$card")" ] || [ "$(stdb ask hascard retried "$card")" = true ]; then card=$(tcfree "$rec"); fi
  jq -c --argjson i "$i" --arg c "$card" '{cards: (map(del(.pdeps, .punread)) | .[$i] |= ((if .card == null then . else .was = (.was // []) + [.card] end) | .card = $c))}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    && l=$(line "$card" 0 picked ok "$(jq -c --argjson i "$i" --arg b "${BEYOND:-}" --arg k "$k" --argjson of "${LANEOF:-null}" --arg fu "${FOLLOWUP:-}" --argjson fuf "$fu" "$CARDKIND"'.[$i] | {title, origin: cardorigin($fu)} + (if .file != null then {testFile: .file} else {noIssue: (.label // "Card")} end) + (if .id | type == "string" then {entry: .id} else {} end) + (if $b == "" then {} else {beyond: $b} end) + (if $of == null then {} else {cardKind: $k} + ($of[$k] // null | if . == null then {} else {lane: .} end) end) + $fuf' <<<"$rec")") \
    && nowpicked "$(jq -c --argjson i "$i" --arg c "$card" '.[$i] | [.id, .card, (.was // [])[], $c] | map(strings)' <<<"$rec")" "$card" "$l" \
    || { rm -f "$TACARDS.new"; exec {lock}>&-; echo "conveyor: the Tests page's card about $(jq -r --argjson i "$i" '.[$i] | .file // .title' <<<"$rec") could not be picked" >&2; return 1; }
  exec {lock}>&-; echo "$card 0 false"
}
upkey() { # <variable> <upnext()'s arguments>
  printf -v "$1" '%s\n' "${ONLY:-}" "${RELONLY:-}" "${READ:-}" "${UPREC:-}" "${UPOLD:-}" "${3:-}" "${4:-}" "${5:-}" "$2"
}
tckept() { [ -n "$1" ] && [ "${TCKEPT%%$'\n'*}" = "$1" ] && printf '%s\n' "${TCKEPT#*$'\n'}"; } # <key>: the reading of the cards with no GitHub issue pick() keeps (TCKEPT, testpick()) less its key line, when its key is <key>; else false
tcback() { # <keep: tcfirst()'s, a json list or null> [entries with parent dependencies]
  local lock rec have c k l p
  [ -s "$TACARDS" ] || return 0
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the Tests page's cards could not be locked; its cards due to be given back wait for a later pick" >&2; return 1; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && l=$(recordask queuedwas <<<"$rec") &&
    have=$(recordask queued <<<"$rec") || { exec {lock}>&-; return 1; }
  while read -r c k; do
    [ -n "$c" ] || continue
    if [ -z "$k" ]; then tcretry "$c"; elif DEPBACK=1 retry "$c" > /dev/null 2>&1; then partfreed "$c"; fi
  done < <(printf '%s\n%s\n' "$rec" "$l" | jq -Rrn "$CARDENDS"'input | fromjson as $r | cardends as $end
    | $r[] | (.depBlocks // []) as $d | (.was // [])[] | strings | select($end[.].step == "blocked") | if IN($d[]) then "\(.) dep" else . end')
  [ -n "${ONLY:-}" ] || for c in $(tcfirst "$rec" "$have" "$1"); do tcretry "$c"; done
  [ "$1" != null ] || { have=$(recordask queued <<<"$rec") && have=$(partfree "$rec" "$have") \
    && { p=$(printf '%s\n%s\n' "$rec" "${2:-}" | jq -cen "$PARENTDEPS"'input as $r | input | arrays
        | (map(objects | select(.pdeps != null or .punread != null) | {key: (.parent | tostring), value: ({pdeps, punread} | with_entries(select(.value != null)))}) | from_entries) as $s
        | $r | parentdeps($s; .)' 2>/dev/null) \
      || { p=$rec; echo "conveyor: the pick has no reading of the review follow-ups' parent issues; a follow-up that waits on a shut sibling by them is not blocked yet" >&2; }; } \
    && partshut "$p" "$have" > /dev/null; }
  exec {lock}>&-
}
# The rows of testpick()'s reading ("<index> <place in the order, or null> <kind>", of <the record's cards json>) that
# may be picked, as "<index> <kind>" lines: given the order's first ready issue, only a card placed before it in <the
# order>; with NOWCARDS, only a card whose entry it names. False when the issue's place cannot be read.
tcready() { # <rows> <the record's cards json> <the order> [the first ready issue]
  local below=null i pl k
  [ -z "${4:-}" ] || below=$(jq -n --argjson o "$3" --argjson f "$4" '$o | index($f)') || return 1
  while read -r i pl k; do
    [ -n "$i" ] && { [ "$below" = null ] || { [ "$pl" != null ] && [ "$pl" -lt "$below" ]; }; } || continue; [ -z "${NOWCARDS:-}" ] || jq -e --argjson i "$i" --argjson w "$NOWCARDS" '.[$i] | [.id, .card, (.was // [])[]] | any(.[]; strings | IN($w[]))' <<<"$2" >/dev/null || continue; [ -z "${REDFILES:-}" ] || [ -n "${TCPROBE:-}" ] || jq -e --argjson i "$i" --argjson rf "$REDFILES" "$TAREDFIX"'.[$i] | redtest($rf)' <<<"$2" >/dev/null || continue
    echo "$i $k"
  done <<<"$1"
}
# The cards given back of a card with no GitHub issue (its entry's was, testpick()), oldest first, one a line, whose
# kept work it starts from (resumeplan(), lib/card.sh); nothing for another card.
testcardwas() { # <card>
  [ -n "$1" ] && jq -r --arg c "$1" 'first(.cards[]? | select(.card == $c)) | (.was // [])[]' "$TACARDS" 2>/dev/null
}
# The issue a card with no GitHub issue follows up (its entry's parent: a review follow-up or a split part), 0 for any other card, one with no entry too
# (bug: "Follow-up to # (", unread by snapshot/upnext/). A follow-up of such a card follows up that issue too, so its body names it, and its brief reads that issue's yes (inherit()).
tcparent() { # <card>
  [ -n "$1" ] && jq -r --arg c "$1" '(first(.cards[]? | select(.card == $c or any(.was[]?; . == $c))) | .parent) // 0' "$TACARDS" 2>/dev/null || echo 0
}
# `conveyor.sh cardissue <card id>`: the Board's File on GitHub on a landed card with no GitHub issue (testcard()).
# It files an issue with the card's title and body through the GitHub write path, and closes it at once with a
# comment that names the commit the card landed as: its work is on main, so the belt does not build it again. The
# issue is kept on the entry (filed, filedUrl), which Landed today links; a second ask files none and prints it again.
# One ask at a time (a lock of its own). Prints the issue's address.
cardissue() { # <card id>
  local lock fl rec e sha out n u a b
  [ $# = 1 ] && [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || { echo "usage: conveyor.sh cardissue <card id>" >&2; return 2; }
  { exec {fl}>>"$TACARDS.file.lock"; } 2>/dev/null && flock "$fl" || { echo "conveyor: the File on GitHub lock could not be taken; nothing filed" >&2; return 1; }
  e=$(jq -ce --arg c "$1" 'first(.cards[]? | select(.card == $c))' "$TACARDS" 2>/dev/null) \
    || { exec {fl}>&-; echo "conveyor: card $1 is no card with no GitHub issue that the record keeps; nothing filed" >&2; return 2; }
  sha=$(cardall "$1" | jq -rs 'map(select(.step == "landed") | .sha | strings) | first // empty')
  [ -n "$sha" ] || { exec {fl}>&-; echo "conveyor: card $1 has not landed; nothing filed" >&2; return 2; }
  u=$(jq -r '.filedUrl // empty' <<<"$e")
  [ -z "$u" ] || { exec {fl}>&-; echo "conveyor: card $1 was filed before, as $u" >&2; echo "$u"; return 0; }
  # With the built label from the start (the belt skips an open issue with it), and the entry's area label, else its file's. A body with no Done-when section, which gh_write() refuses (issueform()), gets one that names the landing.
  b=$(jq -r .body <<<"$e"); issueform "$b" > /dev/null || b+=$'\n\n## Done when\n'"- Conveyor card $1 landed this change on main as ${sha:0:12}."; a=$(jq -r --arg p "${AREA:-}" 'first(select($p != "") | .labels[]? | strings | select(startswith($p))) // empty' <<<"$e"); a=$(filearea "$a" "$(jq -r '.file // .body' <<<"$e")") || a=''; out=$(gh_write issue create --title "$(jq -r .title <<<"$e")" ${a:+--label "$a"} --label "$BUILT" --body "$b" 2>&1); u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); n=${u##*/}
  [ -n "$n" ] || { exec {fl}>&-; echo "conveyor: the issue of card $1 could not be filed: $out" >&2; return 1; }
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" && rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    && jq -c --arg c "$1" --argjson n "$n" --arg u "$u" '{cards: map(if .card == $c then .filed = $n | .filedUrl = $u else . end)}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    || { rm -f "$TACARDS.new"; echo "conveyor: #$n is filed, but the record could not keep it: Landed today does not link it" >&2; }
  [ -z "$lock" ] || exec {lock}>&-
  gh_write issue close "$n" --comment "Conveyor card $1 landed this as commit $sha before the issue was filed." > /dev/null 2>&1 \
    || echo "conveyor: #$n is filed, but could not be closed: close it, as card $1 landed it as $sha, or the belt can build it again" >&2
  exec {fl}>&-
  echo "$u"
}
# What stands in for the issue of a Tests page card (card()): the title and body its action made, labeled as
# testissue() files the issue (the pack's type and its last priority), so it is held to its action's check
# (lib/speedproof.sh) as that issue's card is. Fails for any other card.
testcardissue() { # <card>
  [ -n "$1" ] && jq -ce --arg c "$1" --arg t "$TYPE" --argjson p "$PRIOS" 'first(.cards[]? | select(.card == $c))
    | {number: 0, title, body, milestone: null, labels: ((.labels // [$t, $p[-1]]) | map({name: .}))}' "$TACARDS" 2>/dev/null
}
taput() { printf '%s\n' "$2" > "$1.new" && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }; } # <file> <record>
# A Tests action's run (TALIMIT, its record, which tarunfile() alone writes while it runs) given the limit its run has
# once testonce() scaled it, so the Board's Running line gives that limit, not the one asked. A record it cannot read is left.
talimit() { local r; r=$(jq -ce --argjson l "$1" 'objects | .limit = $l' "$TALIMIT" 2>/dev/null) && taput "$TALIMIT" "$r"; } # <seconds>
testaction() { # <judge | explain | run> <test file> | debug <test file> <case> <debugger>... | suite-plan [--target <min>] | pattern-scan [<flag> <value>]... | stop <id>
  # An explain's --time: the time zone and Time setting of the Board that asked, which its facts' times are given in (tawhen()); with none, this machine's zone and a 12-hour clock.
  local zone="" hours=12-hour
  if [ "${1:-}:${2:-}:$#" = explain:--time:5 ]; then
    p_zone "$3" || { echo "conveyor: \"$3\" is not a time zone; no session started" >&2; return 2; }
    [[ $4 = 12-hour || $4 = 24-hour ]] || { echo "conveyor: the Time setting is 12-hour or 24-hour, not \"$4\"; no session started" >&2; return 2; }
    zone=$3 hours=$4; set -- explain "$5"
  fi
  local continuation='' resume_args=() ca_retry=null
  if [ "${2:-}" = --retry ] && ca_spec "$1"; then
    ca_retry_args "$@" || { echo "conveyor: invalid or stale retry. Refresh the audit and select outstanding pairs." >&2; return 2; }
    set -- "$1" "${resume_args[@]}"
  elif [ "${2:-}" = --continue ] && { [ "$1" = pattern-scan ] || ca_spec "$1"; }; then
    [ "$#" = 3 ] && ca_continue "$1" "$3" || { echo "conveyor: checkpoint missing or incompatible. Start a new audit." >&2; return 2; }
    set -- "$1" "${resume_args[@]}"
  fi
  if ca_spec "${1:-}"; then shift; ca_audit "$@"; return; fi
  case ${1:-}:$# in
    stop:2) spstopok "$2" other && tastop "$2"; return ;; # spstopok(), lib/suiteplan.sh: only ordinary test actions may stop here
    run:2) tafile "$2"; return ;;
    debug:*) shift; tadebug "$@"; return ;;
    pattern-scan:*) shift; patternscan "$@"; return ;; # lib/patternscan.sh: the Tests seat (taseat()) unless --model
    optimize:3) [ "$2" = stop ] && spstopok "$3" optimize && tastop "$3"; return ;;
    optimize:2 | optimize-bulk:*) opask "$@"; return ;;
    judge:2 | explain:2 | suite-plan:*) ;;
    *) echo "usage: conveyor.sh testaction <judge | explain [--time <zone> <12-hour | 24-hour>] | run> <test file> | testaction debug <test file> <case> <cli>:<model>:<effort>... | testaction optimize <file> | testaction optimize stop <id> | testaction optimize-bulk <file>... | testaction suite-plan [--target <min>] | testaction suite-plan stop <id> | testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>] [--model <cli>:<model>:<effort>] | testaction pattern-scan stop <id> | testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction ssot-audit stop <id> | testaction fallback-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction fallback-audit stop <id> | testaction guard-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction guard-audit stop <id> | testaction deadcode-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction deadcode-audit stop <id> | testaction contract-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... | testaction contract-audit stop <id> | testaction security-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... | testaction security-audit stop <id> | testaction leak-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction leak-audit stop <id> | testaction concurrency-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction concurrency-audit stop <id> | testaction perf-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] [--profile <name>] | testaction perf-audit stop <id> | testaction stop <id>" >&2; return 2 ;;
  esac
  local how=$1 f=${2:-} cli model effort sha
  taseat || return # lib/testdebug.sh
  [ "$how" != suite-plan ] || { shift; suiteplan "$cli" "$model" "$effort" "$@"; return; } # lib/suiteplan.sh, on the seat read here
  # A path of the repo as main has it now (sha, the commit the session reads, even when it is queued): no absolute
  # path, no . or .. part, a file.
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  [[ -n $sha && -n $f && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *$'\n'* ]] && [ "$(git -C "$MAIN" cat-file -t "$sha:$f" 2>/dev/null)" = blob ] \
    || { echo "conveyor: $f is not a file of $BRANCH; no session started" >&2; return 2; }
  taenqueue "$how" "$f" "$sha"
}
# Record the caller's resolved seat and revision before asking the shared queue. A trim takes trimblob (the file's git
# blob id, '' for none) and trimbatch (the id of its press) from trimscan(); a file with a valid result starts nothing.
taenqueue() { # <action> <file> <sha> [challenger seat] [bulk]
  local how=$1 f=$2 sha=$3 id rec bulk=${5:-false} lock='' dup=''
  TAENQ_NEW=0
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') || return
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  if [[ $how = @(optimize|trim) ]]; then
    { exec {lock}>>"$TESTACTS/queue.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the test actions' queue could not be locked; nothing started" >&2; return 1; }
    if dup=$(opactive "$f" "$how"); then exec {lock}>&-; echo "conveyor: skipped $f. ${how^} action ${dup%% *} is already ${dup#* }" >&2; echo "${dup%% *}"; return 0; fi
    if [ "$how" = trim ] && [ -n "$trimblob" ] && trimkept "$f" "$trimblob"; then exec {lock}>&-; return 0; fi
  fi
  rec=$(jq -cn --arg id "$id" --arg a "$how" --arg f "$f" --arg p "$REPO" --arg t "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson l "$TESTACTION_TIMEOUT" \
    --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" --arg z "${zone:-}" --arg hr "${hours:-}" --argjson challenger "${4:-null}" --argjson bulk "$bulk" --arg blob "${trimblob:-}" --arg batch "${trimbatch:-}" '{id: $id, action: $a, file: $f, project: $p, commit: $h, start: $t, end: null, state: "queued", asked: $q, cli: $c, model: $m, effort: $e, limit: $l, verdict: null}
      + if $a == "optimize" then {sha:$h, challenger:$challenger} + (if $bulk then {bulk:true} else {} end)
        elif $a == "trim" then {blob: (if $blob == "" then null else $blob end), batch: $batch}
        elif $a == "explain" then {zone:(if $z == "" then null else $z end), hours: $hr} else {} end') &&
    taput "$TESTACTS/$id.json" "$rec" \
    || { [ -z "$lock" ] || exec {lock}>&-; echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
  [ -z "$lock" ] || exec {lock}>&-
  TAENQ_NEW=1
  taask "$id"
}
# At most TAMAX test actions run at once (sessions and runs by hand alike). Each ask is kept first as queued, in its
# record, with asked, the microseconds since the epoch of the ask (start has whole seconds: two asks in one second kept
# no order); taqueue() then starts the queued ones, oldest ask first, while fewer than TAMAX run, and each runner calls it
# again as it ends (tarun(), tarunfile()). One holder at a time ($TESTACTS/queue.lock): two ends, or an end and an ask,
# never start one action twice or more than TAMAX at once. An action counts as running while its record says so and
# its runner is there. The ask prints the id once the action has started or is queued; one that could not start is
# failed, saying why (exit 1); one whose runner wrote <id>.txt (tarun(), tarunfile()) started, even if it failed at once.
# One optimize, and TAMAX - 1 trims, run at once at most: a scan of many files leaves a place for the other actions.
TAMAX=3
taask() { # <id>
  local r
  taqueue
  r=$(jq -ce 'objects' "$TESTACTS/$1.json" 2>/dev/null) || { echo "conveyor: the record of the test action $1 could not be read" >&2; return 1; }
  [ "$(jq -r .state <<<"$r")" != failed ] || [ -e "$TESTACTS/$1.txt" ] || { echo "conveyor: the test action $1 did not start: $(jq -r '.reason // "no reason given"' <<<"$r")" >&2; return 1; }
  echo "$1"
}
taqueue() {
  local a n p id fs busy trims kind
  { exec {TALOCK}>>"$TESTACTS/queue.lock"; } 2>/dev/null && flock "$TALOCK" || { echo "conveyor: the test actions' queue could not be locked; nothing started" >&2; return 1; }
  while fs=("$TESTACTS"/*.json) && [ -e "${fs[0]}" ] && a=$(jq -cs 'map(objects)' "${fs[@]}" 2>/dev/null); do
    n=0 busy=false trims=0
    while read -r p kind; do
      kill -0 "$p" 2>/dev/null || continue
      n=$((n + 1))
      [ "$kind" != optimize ] || busy=true
      [ "$kind" != trim ] || trims=$((trims + 1))
    done < <(jq -r '.[] | select(.state == "running") | [(.pid | numbers), .action] | select(length == 2) | @tsv' <<<"$a")
    id=$(jq -r --argjson busy "$busy" --argjson full "$([ "$trims" -lt $((TAMAX - 1)) ] && echo false || echo true)" '[.[] | select(.state == "queued" and ($busy and .action == "optimize" | not) and ($full and .action == "trim" | not))] | sort_by(.asked) | first | .id // empty' <<<"$a")
    [ "$n" -lt "$TAMAX" ] && [ -n "$id" ] || break
    # One that could not start is failed, and the next one starts. One whose record still says queued would be asked again.
    tastart "$id" || [ "$(jq -r .state "$TESTACTS/$id.json" 2>/dev/null)" = failed ] || break
  done
  exec {TALOCK}>&-
}
# The gh a session finds (tastart()): one that refuses, so it files no issue through gh on its PATH.
tagh() { [ -x "$CARDS/testactions/bin/gh" ] || { mkdir -p "$CARDS/testactions/bin" && printf '#!/bin/sh\necho "conveyor: a test action files no issue and changes nothing on GitHub" >&2\nexit 1\n' > "$CARDS/testactions/bin/gh" && chmod +x "$CARDS/testactions/bin/gh"; }; }
# A queued action <id>, started (taqueue(), which holds the lock): its runner is started with its record, now running
# from now (start), and is waited for until it has written it. One that cannot start is failed, with the reason.
tastart() { # <id>
  local f=$TESTACTS/$1 r how t sha wt=$CARDS/testactions/$1 p facts shown out i zone hours tc
  r=$(jq -ce 'objects | .state = "running"' "$f.json" 2>/dev/null) && jqget "$r" action how file t commit sha cli tc || return 1
  zone=$(jq -r '.zone | strings' <<<"$r") hours=$(jq -r '.hours | strings' <<<"$r")
  r=$(jq -c --arg t "$(clock)" '.start = $t' <<<"$r")
  if [ "$how" = run ]; then
    mkdir -p "$CARDS/testactions" || { tafail "$1" "the test actions' folder could not be made"; return; }
    # The runner holds no descriptor of this process's (nor the queue's lock): the Board's ssh ends with this process, not with it.
    ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; tarunfile "$r" "$wt" ) >> "$f.err" 2>&1 < /dev/null 8>&- {TALOCK}>&- &
  elif ! tagh; then tafail "$1" "the test actions' gh could not be made"; return
  elif [ "$how" = debug ]; then tadebugstart "$1" "$r" "$wt" # lib/testdebug.sh
  elif [[ $how != @(suite-plan|pattern-scan|judge|explain|optimize|trim) ]]; then
    ca_spec "$how" || { tafail "$1" "unknown test action $how"; return; }
    # ca_run writes its PID before scanning so taqueue can release TALOCK.
    ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; ca_run "$r" "$wt" ) >> "$f.err" 2>&1 < /dev/null 8>&- {TALOCK}>&- &
  else
    if [ "$how" = optimize ]; then facts="" p=""; elif [ "$how" = suite-plan ]; then facts=''; spcommit "$1" || return; elif [ "$how" = pattern-scan ]; then facts=''; psfacts "$1" || return; else facts=$(testfacts "$t" "$how") || { tafail "$1" "the records of $t could not be read"; return; }; fi # spcommit(), lib/suiteplan.sh: its sha and r
    # The facts as the session reads them: an explain's with each time as the Board that asked shows it (tawhen(), in
    # its zone: TZ, read by jq's strflocaltime).
    shown=$facts
    [ "$how" != explain ] || shown=$([ -z "$zone" ] || export TZ=$zone; jq -c "$(tawhen "$hours")"' walk(if type == "object" and has("time") then .time |= when else . end)' <<<"$facts") \
      || { tafail "$1" "the records of $t could not be read"; return; }
    out=$(git -C "$MAIN" worktree add -q --detach "$wt" "$sha" 2>&1 < /dev/null && { [ "$tc" != antigravity ] && [ "$(jq -r .challenger.agent <<<"$r")" != antigravity ] || agyready "$wt" readonly; } && chmod -R a-w "$wt" 2>&1) \
      || { tadrop "$wt"; tafail "$1" "the copy of $BRANCH the session reads could not be made: ${out:0:300}"; return; }
    # A suite plan's facts are of that copy, the files its session reads (spfacts(), lib/suiteplan.sh: its r and p).
    [ "$how" != suite-plan ] || spfacts "$1" "$wt" || { tadrop "$wt"; return; }
    [ "$how" != trim ] || trimasks "$1" "$wt" "$t" || { tadrop "$wt"; return; } # its p (lib/trimtests.sh)
    if [ "$how" = judge ]; then p=$TAJUDGE; elif [ "$how" = explain ]; then p=$TAEXPLAIN; fi
    [[ $how = @(suite-plan|pattern-scan|optimize) ]] || p+=$'\n\n'"$(jq -r --arg f "$t" '"Test file: \($f)\n\nIts newest run, from the card test steps, the whole-suite runs (the release suite'"'"'s too) and its runs on its own: "
      + (if .newest == null then "none recorded" else "\(.newest.run), \(.newest.time): \(.newest.result). When you say how its newest run ended, say it of this run and name it" end)
      + ".\n\n" + (if (.omitted | add) > 0 then "Left out of this history: \(.omitted.runs) runs, \(.omitted.cards) cards and \(.omitted.flaky) flaky entries.\n\n" else "" end)
      + "Its recorded times, from the test lines of the card records, the whole-suite runs and the test-speed survey, oldest first (times: its CPU seconds in a card run; clocks: its seconds on the clock in that run; timed: its seconds and CPU seconds in a run of a card that changed it; carried: true, that card step kept it as passed and did not run it, its times are those of an earlier step of that card; whole: true, a whole-suite run, and hand: true, a run of chosen test files by hand, each with its CPU seconds (cpu), seconds on the clock (sec) and result; survey: true, the time the test-speed survey saved for it, with its cpu and sec and no result):\n"
      + (if .runs == [] then "none recorded" else .runs | map(tojson) | join("\n") end)
      + "\n\nThe cards that ran it: " + (if .cards == [] then "none recorded" else .cards | map("\(.card) (#\(.issue))") | join(", ") end)
      + "\n\nIts flaky entries (a case of it failed and then passed when run again):\n" + (if .flaky == [] then "none" else .flaky | map(tojson) | join("\n") end)
      + "\n\nIts recent failures, newest first (the test steps that failed in it; verdict card: the change of that card made it fail; main: it failed on main too; slow: it ran out of time; flaky: it failed and then passed when run again; none on record: a step from before verdicts were kept), each with its failing cases and the end of the output of its test step:\n"
      + (if .failures == [] then "none" else .failures | map("- \(.time), card \(.card) (#\(.issue)), verdict \(.verdict // "none on record"), failing cases: \(if .cases == [] then "none named" else .cases | join(", ") end)"
          + (if .tail then "\n  The end of its output:\n" + (.tail | split("\n") | map("    " + .) | join("\n")) else "" end)) | join("\n") end)' <<<"$shown")"
    [ "$how" != explain ] || p+=$'\n\n'"$([ -z "$zone" ] || export TZ=$zone; tachanges "$t" "$facts" "$wt" "$hours")"
    # The session's runner holds no descriptor of this process's (nor the queue's lock): the Board's ssh ends with this
    # process, not with it.
    ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; tarun "$r" "$wt" "$p" ) >> "$f.err" 2>&1 < /dev/null 8>&- {TALOCK}>&- &
  fi
  # The record is the runner's to write, first and last: the action has started once it says so.
  for ((i = 0; i < 100; i++)); do [ "$(jq -r .state "$f.json" 2>/dev/null)" = queued ] || return 0; sleep 0.1; done
  tafail "$1" "$(tail -n 5 "$f.err" 2>/dev/null)"
}
tafail() { # <id> <why>: a queued action that could not start, failed
  local r
  rm -f "$TESTACTS/perf/$1.profile" # ca_profile() (lib/codeaudit-profile.sh) made it at the ask
  r=$(jq -ce 'objects' "$TESTACTS/$1.json" 2>/dev/null) && taput "$TESTACTS/$1.json" "$(jq -c --arg t "$(clock)" --arg w "${2:0:600}" '. + {end: $t, state: "failed", reason: $w}' <<<"$r")"
}
# Only what is on or after the test history's start (histstart(), HISTFROM: lib/testfiles.sh) is given: no run, flaky
# entry, failure or newest run before it.
# What the session is given of <file>: {runs: each run that timed it, oldest first, the runs the Tests page shows: each
# test line of a card (the ended list's too, endedrecs(), lib/records.sh: an archived card's), {card, issue, time} and its times, clocks (its seconds on the clock), and timed parts for
# the file, and carried: true on a line that kept it as passed and did not run it, its times an earlier step's of the
# same card (testlist.sh carriedrec(); a failed step saves none, so they may be the only ones of that run), and so its
# time that of the latest earlier line of that card that did not carry the file, did not run only some cases of it
# (`partial`) and is not a reused pass, as startlines() dates it (its own time with no such line), and each run of $SUITERUNS (testlist.sh suiterec(); suiterecord.sh suitehand()), {time, whole, how, cpu, sec, result}, whole true for a whole-suite run and false, with hand: true, for a run of chosen files by hand (how "hand", as RUNDEFS in lib/testfiles.sh reads it), and the time the test-speed
# survey saved for it (testsurvey(), lib/testfiles.sh), {time, survey: true, cpu, sec}; cards: the
# cards of the test lines, {card, issue}; flaky: the entries of the flaky-test record for it or a case of it ("<file>: <case>");
# failures: its newest TAFAILS failed test steps (those that passed on re-run too), newest first, as the Tests page has
# them (FAILURE and failedrun, lib/testfiles.sh):
# {card, issue, time, verdict, cases, caseVerdicts, tail}; newest: its newest run of every record that holds one, a card's test step
# that ran it (a file that passed on its run again while another file failed again: failed, then passed, unless the run again timed
# out, which may have ended before the file ran; a `held` step, its failures the machine's, read as a failed one and
# named held; a step that ran it, its line with no time of it as a failed step saves none, passed it when the card's
# next step carried it; a step that ran some cases of it, its line naming it partial with no time of it, testlist.sh
# partran(), when it passed or its failures were read (one with none, killed say, voidrun() of lib/testrun.sh, may have ended before those
# cases did; a time-out in another file ran it to its end, filecmd(), unless the step's failures, its last attempt's, name it stopped or waiting (on temp space, never started) too, testfails(), or its first attempt's do and the last timed out too, which may have ended before the file ran again), a whole-suite run (the release suite's too), a run of chosen files by hand, or a run of it alone (tafile(), its record in $TESTACTS), {time, run (which run it was),
# result}, null with none. Times are to the second: runs that share the newest time are all named in one, as which
# ran last is not known.}
# Judge and Explain see at most TAHISTORY timing rows, flaky entries and names per file list.
# Other callers of testfacts keep the full history.
TAFAILS=5 TAHISTORY=20
testfacts() { # <file> [judge|explain]
  local fl defs refs st su
  su=$(suitehistory) || return 1
  st=$(histstart)
  fl=$(jq -c --arg f "$1" --arg st "$st" "$HISTFROM"'[.entries | arrays | .[] | objects | select(.case == $f or ((.case | strings) | startswith($f + ": "))) | fromstart($st)]' "$FLAKY" 2>/dev/null) || fl='[]'
  testowners
  { olds; endedrecs; recs; } 2>/dev/null | jq -cRn --arg f "$1" --arg st "$st" --slurpfile fl <(printf '%s' "$fl") --arg how "${2:-}" --argjson limit "$TAHISTORY" --argjson n "$TAFAILS" --slurpfile defs <(printf '%s' "$defs") --slurpfile refs <(printf '%s' "$refs") \
    --slurpfile su <(printf '%s' "$su") --slurpfile sv <(testsurvey) \
    --slurpfile ta <(cat "$TESTACTS"/*.json 2>/dev/null | jq -cR --arg f "$1" 'fromjson? | objects | select(.action == "run" and .file == $f and (.result | strings) and (.end | strings))' 2>/dev/null) "$HISTFROM"'$fl[0] as $fl | ($su | map(fromstart($st))) as $su | ($ta | map(select($st == "" or (.end | strings) >= $st))) as $ta | ($sv[0] | map(fromstart($st))) as $sv | '"$OWNERS$FAILURE"'([inputs | fromjson? | objects | select(.step == "test")] | startlines($st)) as $ls
    | ([$ls[] | failedrun | select(any(failedfiles[]; . == $f)) | failure($f)] | sort_by(.time) | reverse | .[:$n]) as $fails
    | def car: any(.carried | arrays | .[]; . == $f);
      [$ls | to_entries[] | .key as $i | .value | {card, issue, time: (if car then (.card as $k | [$ls[:$i][] | select(.card == $k and .reused != true and (car | not) and (any(.partial | arrays | .[]; . == $f) | not)) | .time] | last) // .time else .time end),
         times: ((.times | objects | .[$f]) // null), clocks: ((.clocks | objects | .[$f]) // null), timed: ([.timed | arrays | .[] | objects | select(.file == $f)] | first), carried: (if car then true else null end)}
         | select(.times != null or .clocks != null or .timed != null) | del(.[] | nulls)] as $c
    | [$su[] | . as $w | .files | objects | .[$f] | objects | {time: $w.time, whole: ($w.how != "hand"), hand: (if $w.how == "hand" then true else null end), how: $w.how, cpu, sec, result} | del(.[] | nulls)] as $w
    | [$sv[] | select(.file == $f) | {time, survey: true, cpu, sec} | del(.[] | nulls)] as $v
    | [[$ls | to_entries[] | select(.value.reused != true)] | group_by(.value.card)[] | . as $g
        | range(0; length - 1) | select(any($g[. + 1].value.carried | arrays | .[]; . == $f)) | $g[.].key] as $ranat
    | ([$ls | to_entries[] | .key as $i | .value | .result as $r | [if $r == "held" then .result = "fail" else . end | failedrun | select(any(failedfiles[]; . == $f))] as $x
        | select($x != [] or ((any(.carried | arrays | .[]; . == $f) | not)
            and (((.times | objects | .[$f]) // (.clocks | objects | .[$f]) // ([.timed | arrays | .[] | objects | select(.file == $f)] | first)) != null or any($ranat[]; . == $i)
              or (any(.partial | arrays | .[]; . == $f) and ($r == "pass" or (.failures | type) == "object") and (any((.failures | objects | (.stopped, .waiting) | arrays | .[]), (select((.failures | objects | .timeout | type) == "object") | .rerun | objects | .failures | objects | (.stopped, .waiting) | arrays | .[]); . == $f) | not)))))
        | {time, run: "the test step of card \(.card) (#\(.issue))", result: ((if $x == [] then "passed"
            elif $x[0].result == "pass" then "failed, then passed when run again"
            elif ($x[0].again | type) == "array" and (any($x[0].again[]; . == $f) | not) then
              (if ($x[0].failures.timeout | type) == "object" then "failed, and its run again timed out\($x[0].failures.timeout.file | strings | " in " + .) before it was known to pass"
               else "failed, then passed when run again" end)
            else "failed" end) + (if $r == "held" then " (the card was held: the machine was at fault)" else "" end))}]
       + [$ta[] | {time: .end, run: "its run on its own from the Tests page (test action \(.id)) on \(.commit // "" | .[:12])", result: (if .result == "pass" then "passed" else "failed" end)}]
       + [$su[] | . as $w | .files | objects | .[$f] | objects
        | {time: $w.time, run: "\({release: "the release suite'"'"'s run", hand: "the run of chosen test files by hand"}[($w.how | strings) // ""] //"the full test suite'"'"'s run") on \($w.sha // "" | .[:12])",
           result: (if .result == "ok" then "passed" elif .result == "fail" then "failed" else "no result named" end)}]
       | map(select(.time | type == "string")) | unique | (map(.time) | max) as $t | map(select(.time == $t))
       | if length < 2 then first
         else {time: $t, run: ((map(.run) | join(" and ")) + ", which ended in the same second, so which of them ran last is not known"),
           result: (if (map(.result) | unique | length) == 1 then .[0].result else map("\(.result) on \(.run)") | join("; ") end)} end) as $nw
    | {runs: ($c + $w + $v | sort_by(.time)), cards: ($c | map({card, issue}) | unique_by(.card)), flaky: $fl, failures: $fails, newest: $nw}
    | if $how == "" then . else
      # Find the rise on the full series before selecting the rows the session sees.
      def rise:
        def mean: add / length;
        def sse: mean as $m | map((. - $m) * (. - $m)) | add;
        [.runs | to_entries[] | .key as $index | .value | select(.carried != true)
          | {time, card, index: $index, t: (.times // .cpu // .timed.cpu?)} | select(.t | numbers | . > 0)] as $r
        | [$r[].t | log] as $g
        | [range(1; $r | length) as $i | {i: $i, cost: (($g[:$i] | sse) + ($g[$i:] | sse)), rise: (($g[$i:] | mean) - ($g[:$i] | mean))}] | min_by(.cost)
        | if . == null or .rise <= 0 then null else {from: $r[.i - 1], to: $r[.i]} end;
      . as $all
      | .at = (if $how == "explain" then rise else null end)
      | (.runs | length) as $count
      | (if .at then .at.to.index else $count end) as $center
      | ([0, ([$count - $limit, $center - ($limit / 2 | floor)] | min)] | max) as $start
      | .runs = .runs[$start:$start + $limit]
      | .cards = (.runs | map(select(.card != null) | {card, issue}) | unique_by(.card))
      | .flaky |= (sort_by(.time) | .[-$limit:])
      | .omitted = {runs: ($count - (.runs | length)), cards: (($all.cards | length) - (.cards | length)),
          flaky: (($all.flaky | length) - (.flaky | length))}
      end'
}
# A jq def, when: a record's UTC time (2026-11-19T01:26:07Z) or seconds since 1970, in the time zone of TZ (an explain
# asked from the Board: the zone of its browser) on a clock of <hours> (its Time setting: 24-hour, else 12-hour), as
# the Board shows its times; a string that is no such time is kept.
tawhen() { # <hours>
  local h
  if [ "${1:-}" = 24-hour ]; then h='%H:%M:%S'; else h='%-I:%M:%S %p'; fi
  printf 'def when: if type == "number" then strflocaltime("%%Y-%%m-%%d %s %%Z") elif type == "string" then (fromdate? | when) // . else . end;' "$h"
}
# The changes an explain session is given (#767: it has no shell and no git, so it cannot read them itself), as text:
# of <facts>' runs (testfacts()) with a time of the file (times, a whole run's cpu or timed's cpu; a carried line is
# not a run of it), the one where they split best into a part before it and a higher part from it on (the least sum
# of squares of their logs about each part's mean) marks the rise. Its window is from the run before it (the last
# at its usual time) to it (the first slower one). Each commit of <worktree>'s first-parent history that changed
# <file>, a file the test map links to it or a shared file of the map (mapread() of <worktree>: for this repository,
# the engine files of its area and those of an area with tests "all", such as conveyor/tests/lib.sh, in
# .conveyor/engine-areas.json) is named when it was made in that window, and so is the commit that landed the card of
# that run when it changed one of them (its test step ran its change before it landed); not the other cards that ran
# it or landed then (#770). The commit of that card comes first and the others after it oldest first (the diff budget
# goes to its change before an older one's; a whole-suite run has no card, so all of them are oldest first), each with
# its card and issue (its last landed record, the ended list's too: an archived card's, or none on record), its time, its subject, its changed files with lines
# added and removed, and its diff of those files. Times are on a clock of <hours> (tawhen()). The diffs together
# keep to TACHANGEMAX characters: the part past it is left out, and the text says which lines and files.
TACHANGEMAX=60000
tachanges() { # <file> <facts> <worktree> [<hours>]
  local ld cs fs files=() card issue sha at d keep rest k n out used=0 cut own shas=() w
  w=$(tawhen "${4:-}")
  ld=$({ olds; endedrecs; recs; } 2>/dev/null | jq -cRn '[inputs | fromjson? | objects | select(.step == "landed" and (.card | type) == "string" and (.sha | strings | test("^[0-9a-f]{40}$")))
    | {card, issue, sha, time}]') || ld='[]'
  # The landed records go in as a file: as one argument, a long history passes the 128 KiB Linux takes (#344).
  cs=$(jq -c --slurpfile l <(printf '%s' "$ld") '$l[0] as $l
    | if .at == null then {at: null} else .at.to as $n
      | {at, lo: (.at.from.time | fromdate), hi: ($n.time | fromdate), own: ([$l[] | select(.card == $n.card)] | last | .sha)} end' <<<"$2") \
    || { echo "The commits in the window of a rise in its time: they could not be read."; return 0; }
  fs=$(mapread "$3" 2>/dev/null | jq -c --arg f "$1" '[(.sources | objects | to_entries[] | select(any(.value[]?; . == $f)) | .key), (.shared | arrays | .[] | strings)] | unique' 2>/dev/null)
  mapfile -t files < <(jq -r --arg f "$1" '[$f] + ((. // []) - [$f]) | .[]' <<<"${fs:-null}")
  if [ "$(jq '.at == null' <<<"$cs")" = true ]; then echo "The commits in the window of a rise in its time: no run of it marks a rise in its time, so no change is given."; return 0; fi
  # The card of the slower run: its test step ran its change, which landed after that run.
  own=$(jq -r '.own // empty' <<<"$cs")
  if [ -n "$own" ] && git -C "$MAIN" cat-file -e "$own^{commit}" 2>/dev/null \
    && [ -n "$(git -C "$MAIN" --literal-pathspecs show --no-color --format= --name-only --diff-merges=first-parent "$own" -- "${files[@]}" 2>/dev/null)" ]; then
    shas=("$own $(git -C "$MAIN" log -1 --format=%ct "$own")")
  fi
  mapfile -t -O "${#shas[@]}" shas < <(git -C "$3" --literal-pathspecs log --first-parent --reverse --format='%H %ct' HEAD -- "${files[@]}" 2>/dev/null \
    | awk -v lo="$(jq '.lo' <<<"$cs")" -v hi="$(jq '.hi' <<<"$cs")" -v own="$own" '$2 > lo && $2 <= hi && $1 != own')
  out=$(jq -r "$w"'($ARGS.positional[:$limit] | join(", ")) + (if ($ARGS.positional | length) > $limit then " (\(($ARGS.positional | length) - $limit) more files left out)" else "" end) as $names
    | "The window of the rise in its time: from its last run at its usual time (\(.at.from.t) s at \(.at.from.time | when)) to its first slower run (\(.at.to.t) s at \(.at.to.time | when)"
    + (if .at.to.card | type == "string" then ", the test step of card \(.at.to.card)). The commits made in that window that changed \($names) (the test file, the files the test map links to it and the files the map shares with most tests), and the commit that landed card \(.at.to.card) when it changed one of them, that commit first and the others" else ", a whole-suite run). The commits made in that window that changed \($names) (the test file, the files the test map links to it and the files the map shares with most tests), all of them" end)
    + " oldest first, each with its card and its diff of those files:"
    + (if $none == "1" then " none: no commit that changed one of these files was made in that window." else "" end)' \
    --arg none "$([ ${#shas[@]} -gt 0 ] || echo 1)" --argjson limit "$TAHISTORY" --args "${files[@]}" <<<"$cs")
  while IFS=$'\t' read -r sha at card issue; do
    if [ "$card" != - ]; then out+=$'\n\n'"Card $card (#$issue), landed as commit $sha at $at"; else out+=$'\n\n'"Commit $sha at $at, landed by no card on record"; fi
    out+=": $(git -C "$MAIN" log -1 --format=%s "$sha")"$'\n'"Its changed files (lines added, lines removed):"$'\n'
    out+=$(git -C "$MAIN" show --no-color --format= --numstat --diff-merges=first-parent "$sha" | awk -F'\t' -v lim="$TAHISTORY" '
      NR <= lim { print "  " $3 " (+" $1 ", -" $2 ")" }
      END { if (NR > lim) print "  " NR - lim " more changed files left out" }')
    d=$(git -C "$MAIN" --literal-pathspecs show --no-color --format= --diff-merges=first-parent "$sha" -- "${files[@]}")
    keep=$d
    if [ $((used + ${#d})) -gt "$TACHANGEMAX" ]; then
      # Cut at the last whole line within the limit.
      cut=${d:0:$((TACHANGEMAX - used))}
      if [[ $cut == *$'\n'* ]]; then keep=${cut%$'\n'*}; else keep=''; fi
    fi
    used=$((used + ${#keep}))
    out+=$'\n'"Its diff:"$'\n'"$keep"
    [ ${#keep} -lt ${#d} ] || continue
    n=$(printf '%s\n' "$d" | wc -l); k=0; [ -z "$keep" ] || k=$(printf '%s\n' "$keep" | wc -l)
    rest=$(printf '%s\n' "$d" | awk -v k="$k" -v lim="$TAHISTORY" '/^diff --git a\// { f = $0; sub(/^diff --git a\//, "", f); sub(/ b\/.*$/, "", f) } NR > k && f != "" && !s[f]++ {
      if (++c <= lim) printf "%s%s", (c > 1 ? ", " : ""), f
    } END { if (c > lim) printf " (%d more files left out)", c - lim }')
    out+=$'\n'"[Left out: lines $((k + 1)) to $((n)) of its $((n)) lines of diff, of the files ${rest:-named above}; the diffs of these facts keep to $TACHANGEMAX characters.]"
  done < <([ ${#shas[@]} -eq 0 ] || printf '%s\n' "${shas[@]}" | jq -Rr --slurpfile l <(printf '%s' "$ld") "$w"'split(" ") as [$s, $t] | ([$l[0][] | select(.sha == $s)] | last) as $c
    | [$s, ($t | tonumber | when), ($c.card // "-"), ($c.issue // "none")] | @tsv')
  printf '%s\n' "$out"
}
# One action's session, in the background: its record written first (running, pid this process), its CLI run under
# TESTACTION_TIMEOUT (TADEBUGLIMIT for a debugger) with its text going to <id>.txt as it comes, and its record
# written last with how it ended. Antigravity and OpenCode debuggers use buildersandbox().
# A TERM (tastop()) ends the session: its CLI's process group is told to end, and killed 10 s later if it has not.
tarun() { # <the record> <worktree> <prompt>
  # shellcheck disable=SC2034 # tools, pm, sb, box: read by tasess()
  local r=$1 wt=$2 f stopped='' rc=0 t0=$EPOCHSECONDS state v=null why=null hv='{}' k acct cli model effort id me=$BASHPID keep='' how lim=$TESTACTION_TIMEOUT tools=Read,Grep,Glob,Bash pm=default sb=read-only box=() bx
  trap 'stopped=1' TERM
  jqget "$r" id id cli cli model model effort effort action how || return 1
  [ "$how" != debug ] || { lim=$TADEBUGLIMIT tools=Read,Grep,Glob,Bash,Edit,Write pm=acceptEdits sb=workspace-write; [ "$cli" != claude ] || { bx=$(tadebugbox) || { tadrop "$wt"; tafail "$id" "the sandbox of the debugger could not be set: no Git folder of $MAIN"; return 1; }; box=(--settings "$bx"); }; }
  f=$TESTACTS/$id
  taput "$f.json" "$(jq -c --argjson p "$me" '. + {pid: $p}' <<<"$r")" || { tadrop "$wt"; return 1; }
  : > "$f.txt"; acct=$(ctlacct "$(ctl 2>/dev/null)"); [ "$cli" != claude ] || claudedyn # CLAUDE_DYN, CLAUDE_HL, CLAUDE_RESTRICT (lib/control.sh)
  local psdir='' psfd=''
  if [ "$how" = pattern-scan ] && jq -e 'has("checkpoint")' <<<"$r" >/dev/null; then
    psreview || rc=$?
  elif [ "$how" = optimize ]; then
    oprun || rc=$?
    if (( EPOCHSECONDS - t0 >= lim )); then rc=124; fi
  else
    tasess "$cli" "$model" "$effort" "$acct" "$wt" "$3" "$f.txt" "$f.events" "$f.err" "$lim"
  fi
  if [[ $how == debug && $cli == @(antigravity|opencode) ]]; then
    rm -rf "$wt.briefs" "$wt.settings" "$wt.trailers" "$wt.guardfail" "$wt.refusals" "$wt.shots.d" "$wt.opencode.json" "$wt.ochome"
  fi
  if [ -n "$stopped" ]; then state=stopped
  elif [ $rc = 124 ] || { [ $rc = 137 ] && [ $((EPOCHSECONDS - t0)) -ge "$lim" ]; }; then state="timed out"
  elif [ $rc = 0 ]; then state=done
  else state=failed; why=$(jq -cn --arg r "exit $rc: $(cliwords "$(tail -n 12 "$f.err" 2>/dev/null)")" '$r[0:600]'); fi
  if [ "$how" = suite-plan ]; then hv=$(spparse "$f.txt" "$r") || hv='{"toggles": [], "cards": [], "skipped": []}'; elif [ "$how" = pattern-scan ]; then # spparse(): lib/suiteplan.sh
    psend "$f.txt" "$r" "$state" > "$f.hv"; k=$?; hv=$(cat "$f.hv"); rm -f "$f.hv"; [ "$k" != 3 ] || state=stopped; [[ $k = [03] ]] || { state=failed why=$(jq -cn --arg r "$hv" '$r[0:600]'); hv='{}'; } # psend(): lib/patternscan.sh, which keeps a done one's patterns; run in this shell, so it sees a stop that came while it read the text (3)
    if [ -n "$psdir" ]; then
      r=$(jq -c --arg s "$state" --argjson w "$why" '.activeWindow = null
        | .canContinue = ($s != "done") | .partialReason = (if .canContinue then ($w // $s) else null end)' <<<"$r")
      [ -z "$psfd" ] || exec {psfd}>&-
    fi
  elif ca_spec "$how"; then
    ca_end "$f.txt" "$r" "$state" > "$f.hv"; k=$?; hv=$(cat "$f.hv"); rm -f "$f.hv"; [ "$k" != 3 ] || state=stopped; [[ $k = [03] ]] || { state=failed why=$(jq -cn --arg r "$hv" '$r[0:600]'); hv='{}'; } # ca_end(): lib/codeaudit.sh
  elif [ "$how" = trim ]; then # an answer that does not give each case one verdict fails the action and gives none (pylib/trimtests.py result())
    [ "$state" != done ] || hv=$(trimpy result "$f.txt" "$f.names" 2>&1) || { state=failed why=$(jq -cn --arg r "$hv" '$r[0:600]'); hv='{}'; }
    rm -f "$f.names"
  elif [ "$how" = judge ]; then
    hv=$(tajudged "$f.txt" "$wt" "$(jq -r .file <<<"$r")") || hv='{"verdict": "no verdict"}'
  elif [ "$how" = debug ] && ! k=$(tadebugkeep "$wt" "$f" "$(jq -r .commit <<<"$r")"); then state=failed why=${k:-null} keep=1; fi # its fix in the worktree alone
  taput "$f.json" "$(jq -c --arg t "$(clock)" --arg s "$state" --argjson v "$v" --argjson w "$why" --slurpfile hv <(printf '%s' "$hv") '$hv[0] as $hv | . + {end: $t, state: $s, verdict: $v} + $hv + (if $w == null then {} else {reason: $w} end) | del(.pid)' <<<"$r")"
  [ -n "$keep" ] || tadrop "$wt"
  taqueue # the next queued action, now that this one has ended
}
# 0 when <path> is a test file of main at <commit>: a relative path with no . or .. part, named *.test.* or *.spec.* or
# matched by tests.patterns (patterntest()), and a file of that commit. tafile() and `tests run` (suiterun()) check it.
testofmain() { # <commit> <path>
  [[ -n $1 && -n $2 && $2 != /* && /$2/ != */../* && /$2/ != */./* && $2 != *$'\n'* ]] && { [[ ${2##*/} =~ \.(test|spec)\. ]] || patterntest "$2"; } \
    && [ "$(git -C "$MAIN" cat-file -t "$1:$2" 2>/dev/null)" = blob ]; }
# `testaction run <test file>` (README.md, Test actions): the file alone, run now through the pack's test.fileCommand, on main
# as it is at the ask, in a worktree of that commit ($CARDS/testactions/<id>, removed when the run ends), on one of the
# machine's test slots, waited for as a card's test step waits for one (tests()). It is no session: it needs no seat.
# The run's CONVEYOR_TEST_RERUN list names the file alone, a `fail` line with no case: test.fileCommand runs that file
# whole and nothing else (with none set, the run fails naming it). A path that is not a test file of main (a file whose own name has
# `.test.` or `.spec.`, or one the pack's own tests.patterns match, patterntest(); a helper in a __tests__ folder is not
# one: testofmain()) is refused (exit 2), and nothing runs. Its record in $TESTACTS/<id>.json, as a session's: {id, action: "run", file, project, commit, start,
# end, state (queued, running, done, stopped, failed or timed out), load (the machine's 1-minute load at the ask), limit
# (TEST_TIMEOUT, the seconds the test run may run once it has its slot, as a card's test step; once it ran, that limit
# times the load factor as it started, the one it has, from its start: testonce(), lib/testrun.sh, talimit()), result (pass
# or fail; null until it ends, and when voidrun finds no test result), sec (the file's clock seconds as its runner timed it, else the
# command's), cpu (the file's CPU seconds; null when its runner gave none), wait (the seconds it waited for its slot),
# pid (while it runs) and reason (failed: why)}; <id>.txt, the command's output as it writes it, kept when it ends;
# <id>.err, the runner's own errors. It is queued as
# a session is (taqueue()); the ask returns the id once the run has started or is queued.
tafile() { # <test file>
  local f=$1 id sha
  # sha: the commit of main at the ask, the one the run runs, even when it is queued.
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  testofmain "$sha" "$f" || { echo "conveyor: $f is not a test file of $BRANCH; nothing run" >&2; return 2; }
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; nothing run" >&2; return 1; }
  taput "$TESTACTS/$id.json" "$(jq -cn --arg id "$id" --arg f "$f" --arg p "$REPO" --arg t "$(clock)" --arg l "$(p_load)" --arg lim "${TEST_TIMEOUT:-}" --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" \
    '{id: $id, action: "run", file: $f, project: $p, commit: $h, start: $t, end: null, state: "queued", asked: $q, load: ($l | tonumber? // null), limit: ($lim | tonumber? // null),
      result: null, sec: null, cpu: null, wait: null}')" || { echo "conveyor: the record of the run could not be written; nothing run" >&2; return 1; }
  taask "$id"
}
# Each process <pid> started and has not ended, and <pid>: one a line, a parent before its children. Each is stopped
# (STOP) before its children are looked for, so none starts one more unseen: a child started after the look (watch()'s
# timer, every LIVE seconds) was never ended, and held the run's test slot after its record said stopped. The caller
# ends them (taend()).
tatree() { local c; kill -STOP "$1" 2>/dev/null; echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tatree "$c"; done; } # <pid>
# Ends <pid> and each process under it: each is told to end (TERM, to its process group too: timeout makes one for the
# command), then let go on (CONT) to do so, and killed 10 s later if it, or a process of its group, has not ended.
# Returns once they all have.
taend() { # <pid>
  local ps p x i
  ps=$(tatree "$1")
  for p in $ps; do kill -TERM -- "-$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; done
  for p in $ps; do kill -CONT -- "-$p" 2>/dev/null; kill -CONT "$p" 2>/dev/null; done
  for ((i = 0; i < 100; i++)); do
    x=''; for p in $ps; do ! kill -0 "$p" 2>/dev/null && ! kill -0 -- "-$p" 2>/dev/null || x=1; done
    [ -n "$x" ] || break
    [ "$i" != 99 ] || for p in $ps; do kill -KILL -- "-$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; done
    sleep 0.1
  done
}
# The run of one file (tafile()), in the background: its record written first (running, pid this process), the file
# run in a process of its own, which holds the test slot (tests()), and its record written last with how it ended. A
# TERM (tastop()) ends the run (taend()); the record says stopped once each process it started has ended, so its slot
# is free again.
tarunfile() { # <the record> <worktree>
  local r=$1 wt=$2 t sha f id tp rc='' w='' s='' stopped='' state='done' res=null why=null tm x me=$BASHPID
  trap 'stopped=1' TERM
  jqget "$r" id id file t commit sha || return 1
  f=$TESTACTS/$id
  taput "$f.json" "$(jq -c --argjson p "$me" '. + {pid: $p}' <<<"$r")" || return 1
  # The command's output (tests(): <worktree>.test), read as it is written.
  ln -sfn "$wt.test" "$f.txt"
  ( x=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) \
      || { printf 'the copy of %s it runs in could not be made: %s\n' "$BRANCH" "${x:0:300}" > "$wt.test"; exit 1; }
    printf 'fail\t%s\n' "$t" > "$wt.rerun"
    TALIMIT=$f.json; tests "$wt" test.fileCommand alone; x=$? # TALIMIT: testonce() writes the scaled limit (talimit())
    printf '%s\t%s\t%s\n' "$x" "$TEST_WAIT" "$TEST_RUN" > "$wt.res" ) & tp=$!
  [ -n "$stopped" ] || wait "$tp"
  if [ -n "$stopped" ]; then
    trap '' TERM
    taend "$tp"; wait "$tp" 2>/dev/null; state=stopped
  elif IFS=$'\t' read -r rc w s < "$wt.res" 2>/dev/null && [ -n "$s" ]; then
    if x=$(voidrun "$wt" "$rc"); then
      state=failed
      why=$(jq -cn --arg r "$x" '$r')
    elif [ "$rc" = 0 ]; then res='"pass"'
    else
      res='"fail"'
      [ "$rc" != 124 ] || state="timed out"
    fi
  else
    state=failed; why=$(jq -cn --arg r "it did not run: $(tail -n 5 "$wt.test" 2>/dev/null)" '$r[0:600]')
  fi
  # The file's own times, as its runner timed it (testlist.sh timed()).
  tm=$(timed "$wt" 2>/dev/null | jq -c --arg t "$t" '.[$t] // {}' 2>/dev/null) || tm='{}'
  { cp -f "$wt.test" "$f.txt.new" 2>/dev/null || : > "$f.txt.new"; } && mv -f "$f.txt.new" "$f.txt"
  # limit: the scaled one testonce() kept; the asked one when the run ended before it started (no <worktree>.limit).
  taput "$f.json" "$(jq -c --arg t "$(clock)" --arg s "$state" --argjson res "$res" --argjson w "$why" --argjson tm "$tm" --arg sec "$s" --arg wait "$w" --arg lim "$(cat "$wt.limit" 2>/dev/null)" \
    '. + {end: $t, state: $s, result: $res, sec: ($tm.sec // ($sec | tonumber? // null)), cpu: ($tm.cpu // null), wait: ($wait | tonumber? // null), limit: (($lim | tonumber?) // .limit)}
      + (if $w == null then {} else {reason: $w} end) | del(.pid)' <<<"$r")"
  tadrop "$wt"; rm -rf "$wt".*
  taqueue # the next queued action, now that this one has ended
}
# `testaction stop <id>`: TERM to that action's runner (tarun(), tarunfile()), again every 2 s while its record says running, for up
# to 40 s; prints the state it ended in. A queued one is taken off, stopped, with no session or run, under the queue's
# lock, so taqueue() cannot start it meanwhile. One neither running nor queued is refused (exit 2) and nothing is stopped.
tastop() { # <id>
  local f=$TESTACTS/$1 r p i x=1
  [[ $1 =~ ^[0-9a-f]{12}$ ]] && r=$(jq -ce 'objects' "$f.json" 2>/dev/null) || { echo "conveyor: there is no test action $1" >&2; return 2; }
  if [ "$(jq -r .state <<<"$r")" = queued ]; then
    { exec {TALOCK}>>"$TESTACTS/queue.lock"; } 2>/dev/null && flock "$TALOCK" || { echo "conveyor: the test actions' queue could not be locked; nothing stopped" >&2; return 1; }
    r=$(jq -ce 'objects' "$f.json" 2>/dev/null) && [ "$(jq -r .state <<<"$r")" = queued ] \
      && taput "$f.json" "$(jq -c --arg t "$(clock)" '. + {end: $t, state: "stopped"}' <<<"$r")" && x=0
    [ "$x" != 0 ] || rm -f "$TESTACTS/perf/$1.profile" # as in tafail(): no runner ends it
    exec {TALOCK}>&-
    [ "$x" != 0 ] || { echo "conveyor: the test action $1 is stopped"; return 0; }
    r=$(jq -ce 'objects' "$f.json" 2>/dev/null) || { echo "conveyor: there is no test action $1" >&2; return 2; }
  fi
  [ "$(jq -r .state <<<"$r")" = running ] && p=$(jq -er '.pid | numbers' <<<"$r") && kill -0 "$p" 2>/dev/null \
    || { echo "conveyor: the test action $1 is not running ($(jq -r .state <<<"$r")); nothing stopped" >&2; return 2; }
  for ((i = 0; i < 400; i++)); do
    [ $((i % 20)) != 0 ] || kill -TERM "$p" 2>/dev/null
    [ "$(jq -r .state "$f.json" 2>/dev/null)" = running ] || { echo "conveyor: the test action $1 is $(jq -r .state "$f.json")"; return 0; }
    sleep 0.1
  done
  echo "conveyor: the test action $1 did not end within 40 s of its stop" >&2; return 1
}
# The objects of the test actions' records in $TESTACTS (each .json file, in the order of their names), as a JSON
# array (piped through <jq filter> when given); [] when the folder or a file does not read. With <skip> (a file's name,
# as pssnap() leaves out the store), that file and any dangling link are left out.
tarecords() { # [<skip>] [<jq filter>]
  local p fs=()
  if [ -n "${1:-}" ]; then
    [ ! -d "$TESTACTS" ] || for p in "$TESTACTS"/*.json; do [ ! -e "$p" ] || [ "$p" = "$TESTACTS/$1" ] || fs+=("$p"); done
    [ "${#fs[@]}" != 0 ] || { echo '[]'; return; }
  else
    [ ! -d "$TESTACTS" ] || fs=("$TESTACTS"/*.json)
    [ -e "${fs[0]:-}" ] || { echo '[]'; return; }
  fi
  jq -cs "map(objects)${2:+ | $2}" "${fs[@]}" 2>/dev/null || echo '[]'
}
# The dead runner pids of the test actions' records <json> (state running whose process is gone), a JSON array of numbers.
tadead() { # <records json>
  local p dead=()
  [ -n "${1:-}" ] && [ "$1" != '[]' ] || { echo '[]'; return; }
  for p in $(jq -r '.[] | select(.state == "running") | .pid | numbers' <<<"$1" 2>/dev/null); do kill -0 "$p" 2>/dev/null || dead+=("$p"); done
  [ "${#dead[@]}" != 0 ] && jq -cn '$ARGS.positional | map(tonumber)' --args "${dead[@]}" || echo '[]'
}
# The actions' records, newest first, as a JSON array (the snapshot's). One whose record says running and whose
# runner is gone (the machine restarted) is failed, saying so. It lists the newest TATEXT_SHOWN, and of the older ones
# each file's newest judge with a verdict (the Board's issue preview gives it) and each debugger of a round it lists or
# of a file's newest TADEBUGKEPT (the Debug run box shows a round whole), and each one queued or running (the Board's
# "Queued, N ahead" counts every queued one); the others stay on disk. Each listed one has
# text, the last TATEXT_MAX characters of its <id>.txt now (null if none), and textCut, whether that left some out:
# the Board shows the text as it comes, and has it for View and Copy after the end and after a reload. An ended trim is
# left out: a scan of many files would take the places of the others, and the snapshot's tests.trim has its result.
TATEXT_SHOWN=20 TATEXT_MAX=16000 TADEBUGKEPT=5
testacts() {
  local a d id t tx=()
  a=$(tarecords '' 'map(select(.action != "trim" or .state == "queued" or .state == "running")) | sort_by(.start) | reverse')
  [ "$a" != '[]' ] || { echo '[]'; return; }
  d=$(tadead "$a")
  a=$(jq -c --argjson n "$TATEXT_SHOWN" --argjson k "$TADEBUGKEPT" --argjson d "$d" 'map(if .state == "running" and (.pid | IN($d[])) then .state = "failed" | .reason = "its session ended with no record of how: the engine running it was ended" else . end)
    | ([.[:$n][] | select(.action == "debug") | .round | strings] + (.[$n:] | map(select(.action == "debug" and (.round | type) == "string")) | group_by(.file) | map(reduce .[].round as $r ([]; if any(.[]; . == $r) then . else . + [$r] end) | .[:$k]) | add // [])) as $rs
    | .[:$n] + (.[$n:] | map(select(.action == "judge" and .state == "done" and (.verdict | strings) != "no verdict")) | group_by(.file) | map(first)) + (.[$n:] | map(select(.action == "debug" and (.round | strings | IN($rs[])))))
      + (.[$n:] | map(select((.state == "queued" or .state == "running") and (.action != "debug" or (((.round | strings | IN($rs[]))) // false | not))))) | sort_by(.start) | reverse' <<<"$a") || { echo '[]'; return; }
  for id in $(jq -r '.[] | .id | strings | select(test("^[0-9a-f]{12}$"))' <<<"$a"); do
    [ ! -r "$TESTACTS/$id.txt" ] || tx+=(--rawfile "t$id" "$TESTACTS/$id.txt")
  done
  # A text file gone between the look and the read (a run's, as it ends) costs the texts of this snapshot, not the list.
  for t in 1 0; do
    [ "$t" = 1 ] || tx=()
    jq -c --argjson max "$TATEXT_MAX" "${tx[@]}" '$ARGS.named as $x | map(. + (($x["t\(.id)"] | strings | {text: .[-$max:], textCut: (length > $max)}) // {text: null, textCut: false}))' <<<"$a" 2>/dev/null && return
  done
  echo "$a"
}
