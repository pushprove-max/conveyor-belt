# SPDX-License-Identifier: Apache-2.0
# Same-file cards. Two cards in flight that changed the same file found out only at landing,
# where the second one's change no longer applied. Cards review in parallel; each claims the files its staged change
# names after its review, before it lands, in <worktree>.claim: {pid: the card's process, paths, held, passed: an ordered card went
# past it since, was: passed as it stood when this claim was granted}, the change itself beside it (<worktree>.cpatch).
# Two cards that share a file overlap only when their changes do not apply together (together()): a card whose change
# merges three-way with no conflict onto main with the other's already applied shares no file with it in what follows,
# so same-file changes to different parts of a file neither wait for nor go past each other, as cards on different
# files. Documentation files (*.md, README.md among them) are never shared: a claim names none, so they make no card
# wait (the owner, 2026-11-13: nearly every card changes README.md); two cards whose edits to one conflict meet that at
# landing. When landconflict() rebuilds a card after a documentation clash, a *.md edit needs fresh review but
# the test pass can stand if the patch outside documentation is unchanged. A merge in doubt or a change outside
# documentation requires fresh review and tests (docsdoubt(), cardlanding()). A claim goes with the
# worktree, and counts only while its card's process is alive and the card is on the belt: picked (its picked line is
# in the card records) and not landed, closed or blocked. A card that blocked, or whose lines `retry` moved out, is
# not running, and a card that waited on it would hold its slot for good. A card holds its files (held) from a claim it did not
# wait at until its next claim, so a card keeps them from its landing step through its checks, tests and landing,
# unless it gives way (giveway()) for a fit onto main, a review, a fix or a test fix before it can land; one that gave
# way runs its checks and tests before it claims again (card()), so it holds its files only to land. A card
# waits while another card holds one of its files, older or younger, or while a card that goes before it waits for one
# of them. A card whose issue is in the control record's order list (an ordered card) does not wait for a holder that
# is not ordered: it claims the files and goes on, and that card waits for it at its own next claim (before it
# lands); two ordered cards never go past each other. A ready card lands first (the owner, 2026-11-18): a card whose
# tests passed on the change it holds on main (readysince(), its change fitting main as it is now: ready()) does not
# wait for a holder of the same rank in order whose tests have not passed, or passed later: it claims the files and
# goes on, and that card waits for it at its own next claim, then is fitted onto main with its change (settle()),
# marked fit, so it is reviewed again only when the fit changed its change. Among waiting cards with no holder, an
# ordered card goes before any other, the earlier in order first, then a card whose tests passed before one whose
# tests have not (a waiting card whose change no longer fits main counts as not passed, for each card that reads it),
# the one whose tests passed first (since) first, and otherwise the older pick (its picked line comes
# first) goes first. This prints {on: that card, paths: the files they share, us: when it chose}, naming of several such cards the one
# that goes first (an ordered one before any other). A card that is ready (ready()) does not wait for a waiting card
# that goes before it only by those tests or its pick and is not ready: that card could not land yet anyway. So of the
# cards whose changes do not apply together, only one at a time is past its claim on a file, even when a fix adds a file
# another card holds, except while an ordered or a ready card has gone past a card that is not; landing stays one at a time under
# the lock. A waiting card holds nothing, so two cards never wait on
# each other. A card that gave way (giveway(): away) holds nothing and waits for no card until it claims the files
# again: a card that is ready (ready()) goes past it, and one that is not waits for it as for a holder until it is
# back at its claim (back), unless it gave way to wait for main to change (red). Back there and waiting, it waits too
# for the cards it gave way to (for) that are ready and have not yet claimed the files, and stays away. Its claims keep its count of give-ways (gave). The card that
# claims the files of one that gave way is named on it (to: its issue; toCard: its card id, as a card with no issue has
# issue 0), for the Board and its live record (watch()).
# The lists of files and the claims go to jq by file, never as arguments: one argument over 128 KiB fails to start jq on Linux.
# The order orderfix() fixed: while the card it lands after (its claim's after, af) has a live claim on a file of this
# one, and has not given way (giveway(): away; back at its claim it has its turn again), it waits on that card, whatever
# the other rules say, except when it is ready and goes past that card by the ready rule
# (fit(): its tests passed since it got its place in the order). A card away is left to the other rules, as before; when they too
# make it wait on that card, its claim keeps naming the card it lands after. It never waits on a card whose after leads
# back to it (leads()), or the two would wait on each other.
claim() { # <card> <worktree> <the card's pid>; under the lock
  local mine others raw o c w ord cl away af for='[]' apart='[]' notready=0 unready='' t ms=null rdy='' kh kn mr r s
  cl=$(claimread "$2.claim") || return 1; ord=$(ctl 2>/dev/null) || ord='{"order": []}' # the control record whole: the jq below reads its order (#595)
  # From one jq (#595): its change's files, its claim's give-way (away; none when it did not give way), what the new claim keeps of it (kh held, kn not; record() in pylib/claim/state.py) and af.
  t=$(git -C "$2" diff --cached --name-only --no-renames -z | jq -rRsc --rawfile cl <(printf '%s' "$cl") '(split("\u0000") | map(select(. != "" and (endswith(".md") | not)))),
    (([$cl | try fromjson catch null | objects] | first // {}) as $c | ($c.passed == true) as $was | ($was and $c.fit == true) as $f | ([$c.gave // 0 | numbers] | first // 0) as $g
      | ({gave: $g, was: ($was and ($f | not))} | tojson | .[1:-1]), ({gave: $g, passed: $was} + (if $f then {fit: true} else {} end) | tojson | .[1:-1]), ([$c | select(.away == true) | {away, for: (.for // [] | arrays), to: (.to // null), toCard: (.toCard // null), fixing: (.fixing == true)}] | first // ""), ([$c | select(.held != true) | .after | strings | select(test("^[A-Za-z0-9._-]+$"))] | first // ""))') || return 1
  { IFS= read -r mine; IFS= read -r kh; IFS= read -r kn; IFS= read -r away; IFS= read -r af; } <<<"$t"; [ -n "$away" ] || away='{"for": []}'
  # Each other live claim, each with the files of this change it holds (shared), in pylib/claim/state.py (live). Its
  # files on stdin (one argument over 128 KiB fails to start a program). raw: away ones too, for af.
  others=$(printf '%s' "$mine" | PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state live "$CARDS" "$1") || return 1
  raw=$others
  # Cards whose change applies together with this one are no overlap: left out here, as if they shared no file.
  git -C "$2" diff --cached --binary --no-renames > "$2.cpatch.new" || return 1
  # With no live claim that shares a file of this change, the wait below (its $aw and $s) leaves out each claim: no
  # private-index fit (together(), ready()) and no ready read, as they change nothing it waits on (#3203).
  if [ "$others" != '[]' ] && { s=$(jq -r 'any(.[]; .shared != [])' <<<"$others") || return 1; [ "$s" = true ]; }; then
    # A fix can drop the last file shared with the cards this card gave way to.
    [ "$away" = '{"for": []}' ] \
      || for=$(for o in $(jq -r '.for[]' <<<"$away"); do [ ! -d "$CARDS/$o" ] || ! ready "$CARDS/$o" || printf '%s\n' "$o"; done | jq -Rsc 'split("\n") | map(select(. != ""))')
    apart=$(together "$2.cpatch.new" "$others" "$(cardpatch "$2" ':(exclude)*.md')") || return 1
    ready "$2" || notready=1
    # One jq (#595) for the three steps, its first line: the cards whose change applies with this one left out; then,
    # when this card is not ready and a card away (not back, nor red: waiting for main, which the main-red fix card
    # changes) shares its files, each such card held, the others away left out; else every card away left out. Then each card left that shares its files, "<held>\x1f<card>\x1f<its ready read, rs()>".
    # Ready, it does not wait behind a waiting card that shares its files and is not ready (it may wait on a card away):
    # unready, one a line. When the tests of each passed (rdy: "<card>\t<since>" lines, readysince()), for which goes first.
    # It makes readysince()'s read of each <worktree>.ready too (readyrows(), #595): its 2nd line this card's, then each.
    # A waiting card whose change no longer fits main has no since, as this card reads its own (ms): read one way, two
    # waiting cards never each go before the other (#2947: both off main, each waited on the other for good).
    { IFS= read -r others && IFS= read -r mr && while IFS=$'\x1f' read -r t o r; do
        s=$(readysince "$CARDS/$o" "$r") || s=''
        if [ "$t" != true ] && [ -d "$CARDS/$o" ] && { [ $notready = 0 ] || [ -n "$s" ]; } && ! ready "$CARDS/$o"; then
          s=''; [ $notready = 1 ] || unready+=$o$'\n'
        fi
        [ -z "$s" ] || rdy+=$o$'\t'$s$'\n'
      done; } < <(jq -rc --argjson a "$apart" --argjson n "$notready" --rawfile rd <(readyrows "$2") '
      ($rd | split("\n") | map(select(. != "") | index("\t") as $i | {key: .[:$i], value: .[$i + 1:]}) | from_entries) as $rd
      | def rs($c): [$rd[$c] // "" | try fromjson catch null | objects | select(.tested == true and (.since | type) == "number") | "\(.patch | strings // "")\t\(.since)"] | first // "";
      map(select(.card | IN($a[]) | not))
      | if $n == 1 and any(.[]; .away == true and .back != true and .red != true and .shared != []) then map(if .away != true then . elif .back != true and .red != true then .held = true else empty end)
        else map(select(.away != true)) end
      | ., rs(""), (.[] | select(.shared != []) | "\(.held == true)\u001f\(.card)\u001f\(rs(.card))")' <<<"$others")
    [ -n "$others" ] || return 1
    # When its own tests passed (ms, readysince(); null when they have not or its change no longer fits main).
    [ $notready = 1 ] || ms=$(readysince "$2" "$mr") || ms=null
  fi
  # The card records read first: a read that fails stops the claim, never reads as no card picked (none to wait on).
  t=$(stdb ask lines cards) || return 1
  w=$(printf '%s\n' "$t" | jq -cn --slurpfile o <(printf '%s' "$others") --arg me "$1" --argjson ord "$ord" --argjson for "$for" --arg un "$unready" --argjson ms "$ms" --arg rdy "$rdy" --arg af "$af" --slurpfile raw <(printf '%s' "$raw") --argjson ap "$apart" \
      '$o[0] as $o | $raw[0] as $raw | ($un | split("\n") | map(select(. != ""))) as $un
      | ($rdy | split("\n") | map(select(. != "") | split("\t") | {(.[0]): (.[1] | tonumber)}) | add // {}) as $rdy
      | $ord.order as $ord | [inputs] as $all | [$all[] | select(.step == "picked")] as $p | ($p | map(.card)) as $order | ($ord | length) as $n
      | [$all[] | select(.step | IN("landed", "closed", "blocked")) | .card] as $ended
      | def at($c): $order | index($c) // -1;
        def rank($c): ($p | map(select(.card == $c)) | first | .issue) as $i | ($ord | index($i)) // $n;
        def rs($c): if $c == $me then $ms else $rdy[$c] end;
        def key($c): [rank($c), (rs($c) == null), (rs($c) // 0), at($c)];
      rank($me) as $r
      # A holder it goes past as a ready card (fit): of its rank, its tests not passed, or passed after its own.
      | def fit($c): $ms != null and rank($c) == $r and key($c) > key($me);
        def leads($c; $k): ([$raw[] | select(.card == $c) | .after | strings] | first) as $a | $a != null and $k < 100 and ($a == $me or leads($a; $k + 1));
      ([$raw[] | select($af != "" and .card == $af and (.away != true or .back == true) and at(.card) >= 0 and (.card | IN($ended[]) | not) and (.card | IN($ap[]) | not) and (fit(.card) | not) and .shared != [])] | first) as $aw
      | [$o[] | select(at(.card) >= 0 and (.card | IN($ended[]) | not) and (leads(.card; 0) | not) and .shared != [])] as $s
      | ([$s[] | select(if .held == true then ($r == $n or rank(.card) < $n) and (fit(.card) | not) else key(.card) < key($me) and (rank(.card) < $r or (.card | IN($un[]) | not)) or (.card | IN($for[])) and rank(.card) <= $r end)]
        | min_by(key(.card))) as $w
      | if $aw then {on: $aw.card, paths: $aw.shared, after: $aw.card} elif $w then {on: $w.card, paths: $w.shared} + (if $w.card == $af then {after: $af} else {} end) else {past: [$s[] | select(.held == true and (fit(.card) | not)) | .card], fit: [$s[] | select(.held == true and fit(.card)) | .card]} end') || return 1
  # w is {"on":…} (the card it waits on) or {"past":[…],"fit":[…]} (the cards it went past, as an ordered card and as
  # a ready one), as jq -c prints them. One an ordered card went past is reviewed again (was, settle()); one only ready
  # cards went past is marked fit, and is not.
  # The claims it went past marked, its own written and each claim away whose files it claims named on it, in
  # pylib/claim/state.py (claim): its files and its wait on stdin, a line each, as one argument over 128 KiB fails to
  # start a program on Linux (a wait on 2,000 long paths).
  printf '%s\n%s\n' "$mine" "$w" | PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state claim "$CARDS" "$1" "$2" "$3" "{$kh}" "{$kn}" "$away" "$apart" || return 1
  # A wait it prints carries us, the microsecond its claim chose it under the lock, for the live record (settle()): of
  # two cards whose live records wait on each other, the one that chose its wait first is stale (waitof(),
  # pylib/snapshot/snapbelt.py), even in one second.
  case $w in '{"on":'*) printf '%s,"us":%s}' "${w%\}}" "${EPOCHREALTIME/[.,]/}" ;; esac
}
# claim()'s lines of the <worktree>.ready files, for its jq (rs()), with no jq (#595: claim() runs each turn of a wait):
# "<card>\t<the file, its line ends as spaces>", the one at <worktree> with no card. JSON has no raw tab or line end in
# a string.
readyrows() { # <worktree>
  local o r c
  for o in "$1.ready" "$CARDS"/*.ready; do
    r=''; { IFS= read -r -d '' r < "$o"; } 2>/dev/null || [ -n "$r" ] || continue
    c=${o##*/}; [ "$o" != "$1.ready" ] || c=''; printf '%s\t%s\n' "${c%.ready}" "${r//$'\n'/ }"
  done
}

# Whether <patch> fits onto the index GIT_INDEX_FILE names, and puts it there: applied as it is, or, where that fails, a
# three-way merge that leaves no conflict and the same change, its own added and removed lines being <id> (cardpatch()).
# A merge that leaves another change does not fit: a change main holds already merges to nothing. The git apply options
# go to both tries. What git apply prints of the merge goes to stderr. The patch is named by its absolute path.
fits() { # <patch> <id> [git apply option...]
  local t
  git apply --cached "${@:3}" "$1" 2>/dev/null && return 0
  t=$(git write-tree) && merge3 "${@:3}" "$1" || return 1
  [ -n "$2" ] && { t=$(git diff --cached --binary --no-renames -U0 "$t" | diffid); [ "$t" = "$2" ]; } \
    || { echo "its three-way merge does not leave the card's own change: main holds it already, or another like it" >&2; return 1; }
}
# git apply --cached --3way onto the index GIT_INDEX_FILE names, with an empty work tree of its own: git writes a file it
# merges into the work tree even with --cached (one the index holds already), and main's checkout is no place for it.
merge3() { # [git apply option...] <patch, by its absolute path>
  local w rc
  w=$(mktemp -d) || return 1
  GIT_DIR=$(git rev-parse --absolute-git-dir) GIT_WORK_TREE=$w git -C "$w" apply --cached --3way "$@"; rc=$?
  rm -rf "$w"; return $rc
}
# Whether a blocked card's kept patch that no longer applies plainly merges three ways onto <worktree> and its index,
# with no file left unmerged (resumeplan(), lib/card.sh: once a card, before the port path). A merge that is not clean
# is undone: the worktree and its index go back to HEAD (they hold no other work then). With --index each file the try
# writes is in the index, a new one too, so the reset leaves none of them; no clean, which would take the worktree's
# untracked dependency links.
keptmerge() { # <worktree> <patch>
  local u
  git -C "$1" apply --index --3way "$2" >/dev/null 2>&1 && u=$(git -C "$1" diff --name-only --diff-filter=U) && [ -z "$u" ] && return 0
  git -C "$1" reset -q --hard HEAD >/dev/null 2>&1; return 1
}
# For the one review of a port or of a three-way merge of a kept patch whose loop had ended (fin, resumeplan(), lib/card.sh): why that loop ended, for the filed line ({} when none): from the blocked card's
# last NO-GO review that ended a loop, its loopend line (cardfix(): the warm session went cold; bug: not read, so such a port filed no stop), or its filed line, which says it for a port that blocked again (its review a GO, the loop an earlier card's).
keptend() { # <issue> <the blocked card>
  local e
  e=$(stdb ask issue retried "$1" 2>/dev/null | jq -cs --arg f "$2" 'map(select(.card == $f and .stop != null and (.step == "filed" or .step == "loopend" or (.step == "review" and .result == "NO-GO")))) | last // {} | with_entries(select(.key == "stop" or .key == "pass" or .key == "rounds"))' 2>/dev/null) || e=''
  printf '%s\n' "${e:-"{}"}"
}
# The merge at a card's landing claim, in pylib/claim/settle.py (see its usage): <command> with <arg>..., on the daemon
# (its module claim, pylib/daemon.py) when CONVEYOR_STDB_SOCK is set and CONVEYOR_STDB_DIRECT is not, as ctlpy()
# (lib/control.sh) asks it, else in a python3 of its own. Its exit is the command's.
claimpy() { # <command> [arg...]
  local run=(python3 -S -c "$PYMOD" pylib.claim.__main__)
  if [[ ( $1 == move || $1 == markers || $1 == fastapply ) && -f $2.mockup.html ]]; then
    local excludes=()
    mockupexcludes "$2" excludes
    set -- "$@" "${excludes[@]}"
  fi
  [ -z "${CONVEYOR_STDB_SOCK:-}" ] || [ -n "${CONVEYOR_STDB_DIRECT:-}" ] || run=(stdbrpc claim "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}")
  PYTHONPATH="$CODE" "${run[@]}" "${CARDS:-/}" "$@" < /dev/null
}
# Whether the change staged at <worktree> differs from <tree>, a three-way merge with its conflict markers in it, only
# inside its conflicts: in the files that conflict, one a line, and there only from a `<<<<<<< ` line to its `>>>>>>> `
# line (a line added just before or after one is the same text as one added inside it). Everywhere else the card's
# change is the merge's. A file whose name holds a new line, a binary change, or a change of mode (a header line of
# the diff other than its `diff --git`, `index`, `---` and `+++` lines) counts as outside. In pylib/claim/settle.py.
inconflicts() { claimpy inconflicts "$@"; } # <worktree> <tree> <files that conflict>
# A fitting session that left a conflict-marker line (`<<<<<<< `, `=======`, `>>>>>>> `) added in a file that
# conflicts did not fit (#3144: the fit said ok, and only lint stopped the card). Nothing and 0 when none is left;
# else the block reason, naming the files, and 1. In pylib/claim/settle.py (markers).
fitmarks() { # <worktree> <files that conflict, one a line>
  local m r
  m=$(claimpy markers "$1" "$2" 2>&1); r=$?
  case $r in
    0) return 0 ;;
    1) printf "the session that brought the card's change onto main left conflict-marker lines in %s" "${m//$'\n'/, }" ;;
    *) printf "the engine could not read whether the session that brought the card's change onto main left conflict markers:%s" "${m:0:300}" ;;
  esac
  return 1
}

# The fast resolver (the owner, 2026-11-18, #381): a three-way merge of the card's change (<worktree>.patch) onto main
# that left conflicts is first given to one judge call (judgecall(), lib/review.sh: the judge seat, no tools), with the
# judge on in the control record: only the conflicts (diff3 style, the base between the two sides) and a few lines
# around each go to it, numbered by pylib/fastfit.py, and it answers with the merged text of each. That text is written in
# their place. It fits when no conflict marker is left, the lines changed are only inside the conflicts (inconflicts())
# and a change is left. Else, or when the call fails, the worktree is put back on <onto> and the session fits the card,
# as before. The merged files' parse check and the card's tests run before it lands; it is not reviewed again unless
# fithigh() finds the merge high-consequence (below).
FASTFIT_ASK='Two changes to the same lines of code clash in a three-way merge. In each conflict below, the lines from `<<<<<<< ours` to `|||||||` are main as it is now (another change already landed), the lines from `|||||||` to `=======` are the base both changes started from, and the lines from `=======` to `>>>>>>> theirs` are the card'"'"'s change. Write, for each conflict, the lines that keep both changes: what main added or changed and what the card added or changed. Keep the code style. Do not read or change any file. Answer with one JSON object and nothing else: each key a conflict'"'"'s number as a string, each value the text that replaces that whole conflict, its markers included, with no markers in it. Give every conflict a value.'
# The git and text work is in pylib/claim/settle.py, which calls pylib/fastfit.py in its own process: fastprep makes the
# merge again, its conflicts marked diff3 style, keeps the files in a folder of their own before the worktree goes back
# on <onto> for the judge call, and prints the judge's prompt; fastapply writes the answer in, checks the fit and takes
# the test pass off <worktree>.ready.
# The tree it left (`tree<TAB><id>`), then the files it merged, one a line, in <worktree>.fastfit: the card's next run (testkeep(), lib/testrun.sh) drops only the passes of the
# tests of those files, not of each file main changed (rerunsince(), lib/testlist.sh), unless a file it did not merge changed after it (a fix session's edit). Unwritten, all are dropped.
# Returns 0 when it fitted, 1 when it ran and did not fit, 2 when it did not run (the judge off, no conflict or no
# merge given, no temp folder, or fastprep failed: no judge call, as for a binary or modify/delete conflict, which has
# no conflict markers): settle()'s fit line reads which.
# It sets the caller's fj to judgecall()'s line when that is one JSON object with sec (a call ran, paid for, whether the
# merge fitted or not): its model, effort, tokens and usage go on the fit line (fitrec()); else fj is empty.
fastfit() { # <worktree> <files that conflict, one a line> <onto: main's commit> <the merge with its conflict markers, a tree>
  local d q rc=2 j=''
  fj=''
  judgeon >/dev/null 2>&1 && [ -n "$2" ] && [ -n "$4" ] && d=$(mktemp -d) || return 2
  q=$(claimpy fastprep "$1" "$d" "$3" "$2" 2>/dev/null) && rc=1 \
    && { j=$(CALLSTEP=fix CALLACT='the fast resolver merges the conflicts' judgecall "$1" "$FASTFIT_ASK" "$q" 2>/dev/null); } \
    && claimpy fastapply "$1" "$d" "$4" 2>/dev/null && rc=0
  fj=$(jq -sc 'if length == 1 and (.[0] | type) == "object" and (.[0] | has("sec")) then .[0] else empty end' <<<"$j" 2>/dev/null) || fj=''
  rm -rf "$d"
  [ $rc = 0 ] || git -C "$1" reset -q --hard "$3" 2>/dev/null
  return $rc
}
# A fast resolver merge that lands only after one focused review of its merged conflicts (settle(), issue 2908): a file
# it merged is one of the pack's pipelineFiles or under one (onpipeline(), lib/followups.sh), matches a glob of
# review.trustPaths (lib/trust.sh) or of FITGUARDS (the guard hooks and their settings), or the judge's answer changed
# more than FITLINES lines of the conflicts: the + and - lines, marker lines left out, of the diff from <the merge with
# its markers> to the tree staged at <worktree> (pylib/fastfit.py changed). Prints the review's section (the reasons, then that diff) and returns 0
# when the review is due, 1 when not. A pack or a diff it cannot read makes the review due, saying so.
FITGUARDS='["/conveyor/guards/", "/.claude/hooks/", "/hooks/", "/conveyor/card-settings.json", "/conveyor/guard-*.sh", "/conveyor/opencode/screen.mjs"]'
FITLINES=10
fithigh() { # <worktree> <files that conflict, one a line> <the merge with its markers, a tree>
  local pipe tp f x d n='' why=()
  if packget pipelineFiles pipe review.trustPaths tp; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      x=$(onpipeline "$f" <<<"$pipe") || { why+=("the pack's pipelineFiles could not be read"); break; }
      [ -z "$x" ] || why+=("$f is one of the pack's pipelineFiles")
    done <<<"$2"
    x=$(jq -Rrs --argjson t "$tp" --argjson g "$FITGUARDS" "$GLOBRX"'split("\n") | map(select(. != "")) as $f
      | ($f[] | select($t != [] and test($t | globsrx)) | "\(.) matches the pack'"'"'s review.trustPaths"),
        ($f[] | select(test($g | globsrx)) | "\(.) is a guard hook or its settings")' <<<"$2") \
      || x="the pack's review.trustPaths could not be read"
    [ -z "$x" ] || mapfile -t -O "${#why[@]}" why <<<"$x"
  else why+=("the pack's pipelineFiles and review.trustPaths could not be read"); fi
  d=$(git -C "$1" write-tree 2>/dev/null) && d=$(git -C "$1" diff --no-color --no-ext-diff --no-textconv --text --no-renames -U0 "$3" "$d" 2>/dev/null) \
    && n=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.fastfit changed <<<"$d") && [[ $n =~ ^[0-9]+$ ]] \
    || { d=''; why+=("its changed conflict lines could not be counted"); }
  [ -z "$n" ] || [ "$n" -le "$FITLINES" ] || why+=("the judge's answer changed $n lines of the conflicts, more than $FITLINES")
  [ ${#why[@]} -gt 0 ] || return 1
  printf '## The fast resolver'"'"'s merge\nMain moved after this change was made, and its merge onto main left conflicts. One judge call wrote the text that replaced them, with no session and no review. Review that merge first: it must keep both main'"'"'s change and the card'"'"'s, and lose or add nothing else. It gets this review because:\n'
  printf -- '- %s\n' "${why[@]}"
  [ -z "$d" ] || printf '\nThe merge, from the conflicts with their markers to the text that replaced them:\n```diff\n%s\n```\n' "$d"
}
# The files git named in <why> (land()'s "rebase onto main conflicts: ..." text), one a line, each once (conflictof(),
# docsdoubt() in lib/cardland.sh).
conflictfiles() { # <why>
  sed -nE -e 's/^error: patch failed: (.+):[0-9]+$/\1/p' -e 's/^error: (.+): patch does not apply$/\1/p' -e 's/^U (.+)$/\1/p' \
    -e "s/^Applied patch to '(.+)' with conflicts\\.\$/\\1/p" -e 's/^CONFLICT \([^)]*\): Merge conflict in (.+)$/\1/p' <<<"${1#rebase onto main conflicts: }" | awk '!s[$0]++'
}
# Format a provider-specific closing commit trailer: `Closes #N`, `Fixes #N`, or `Closes ENG-N`.
closetrailer() { # <issue_num> [<issue_key>] [<keyword>]
  local num=${1:-} key=${2:-} kw=${3:-Closes}
  case $kw in
    Closes | Fixes) ;;
    *) echo "conveyor: closetrailer: unsupported keyword $kw" >&2; return 1 ;;
  esac
  if [ -n "$key" ]; then
    printf '%s %s\n' "$kw" "$key"
  elif [[ $num =~ ^[1-9][0-9]*$ ]]; then
    printf '%s #%s\n' "$kw" "$num"
  else
    echo "conveyor: closetrailer: invalid issue reference ($num / $key)" >&2; return 1
  fi
}
# What a landing conflict hit, as the reason of the start lines of the rebuild or port that follows it (landconflict(),
# lib/cardland.sh), which the Board shows (track.jq conflictwhy): {reason: "Conflict in <files> with <by>"}, up
# to three of the files git named in <why> (land()'s "rebase onto main conflicts: ..." text), and from the message of
# main's last commit on them since <base>, the issue it closed ("#N") or else the card that landed it ("card <id>"),
# from its line "Conveyor card <id>" or a branch card's "Conveyor card <id>, branch <branch>" (cardsubject()).
# {} when git named no file. Bug: the Board gave every conflict the same reason, with no word on what conflicted.
conflictof() { # <worktree> <base commit, or ""> <why>
  local f=() by=''
  mapfile -t f < <(conflictfiles "$3")
  [ ${#f[@]} -gt 0 ] || { echo '{}'; return 0; }
  [ -z "$2" ] || by=$(git -C "$1" log -1 --format=%B "$2..refs/heads/$BRANCH" -- "${f[@]}" 2>/dev/null | sed -nE -e 's/^(Closes|Fixes) (#[0-9]+|[A-Z][A-Z0-9]*-[0-9]+)$/\2/p' -e 's/^Conveyor card ([^ ,]+)(, branch [^ ]+)?$/card \1/p'); by=${by%%$'\n'*}
  jq -cn --arg by "$by" '$ARGS.positional as $f | ($f | length) as $n | {reason: ("Conflict in "
    + (if $n == 1 then $f[0] elif $n <= 3 then ($f[:-1] | join(", ")) + " and " + $f[-1] else ($f[:3] | join(", ")) + " and \($n - 3) more" end)
    + (if $by == "" then "" else " with \($by)" end))}' --args "${f[@]}"
}
# One fit of a card's change onto a main that moved (settle(), landturn()) goes on the card's records: step fit, result
# ok or failed, fitKind clean, threeway, judge or session (union on older records), and sec, the seconds since the fit began. With no
# start, no line. A fast resolver's judge call that ran (<judge>: fastfit()'s fj)
# puts its model, effort, tokens, usage (or unread) and stats (the models that ran it: stats.byModel, which a Claude
# judge can name apart from the model asked) and cli (the CLI its seat ran it on, judgecall()) on the line, as a split line holds its judge's, so spent()
# (lib/records.sh) and the Board (jq/rows.jq) price it at the models that ran; with no start, the paid call still gets a line, its sec the call's.
fitrec() { # <card> <issue> <ok|failed> <kind> <SECONDS at the fit's start, or ""> [<judge>]
  local s=null
  [ -n "$5" ] || [ -n "${6:-}" ] || return 0
  [ -z "$5" ] || s=$((SECONDS - $5))
  record "$1" "$2" fit "$3" "$(jq -cn --arg k "$4" --argjson s "$s" --argjson j "${6:-null}" '{fitKind: $k, sec: ($s // $j.sec)}
    + ($j // {} | {model, effort, tokens, usage, stats, unread, cli} | with_entries(select(.value != null)))')"
}
# After a merge at landing (settle(): a clean three-way merge, the fast resolver's or the session that brings the card onto
# main; card(): the rebuild and the port), before any test runs: every file the staged change at <worktree> changes
# and keeps still parses (git called #415's merge clean, and it left a test file with two openings and one end). A file
# is checked by the command of each glob it matches (a glob's * matches a / too), of PARSE and of the pack's land.parse
# (a glob there replaces the same glob here), run in the worktree with the file's path added after it. Prints, for each
# file that fails, the file, the command and the first 20 lines of its output, and returns 1 when one does; 2, saying
# why, when the check cannot be made (the pack or the change cannot be read).
PARSE='{"*.js": "node --check", "*.mjs": "node --check", "*.sh": "bash -n", "*.json": "jq empty", "*.py": "python3 -m py_compile"}'
parses() { # <worktree>
  local p fs f i out d rc=0
  packget land.parse p && mapfile -d '' p < <(jq -j --argjson d "$PARSE" '$d + . | to_entries[] | .key, "\u0000", .value, "\u0000"' <<<"$p") \
    && [ $((${#p[@]} % 2)) = 0 ] && [ ${#p[@]} -gt 0 ] || { echo "the pack's land.parse could not be read"; return 2; }
  mapfile -d '' fs < <(git -C "$1" diff --cached --name-only --no-renames --diff-filter=d -z HEAD) && wait $! \
    || { echo "the files of the card's change could not be read"; return 2; }
  # py_compile writes its .pyc beside the file unless told where: a folder of its own, so the worktree gains no file.
  d=$(mktemp -d) || { echo "no temporary folder could be made"; return 2; }
  for f in "${fs[@]}"; do
    for ((i = 0; i < ${#p[@]}; i += 2)); do
      # shellcheck disable=SC2053 # the glob is a pattern
      [[ $f == ${p[i]} ]] || continue
      out=$(cd "$1" && PYTHONPYCACHEPREFIX=$d sh -c "${p[i + 1]} \"\$1\"" parse "./$f" 2>&1 </dev/null) && continue
      rc=1; printf '%s: `%s` failed:\n%s\n' "$f" "${p[i + 1]}" "$(head -n 20 <<<"$out")"
    done
  done
  rm -rf "$d"; return $rc
}

# The cards of <claims json> (claim()'s others, live() in pylib/claim/state.py) that share a file with this change (their
# shared list) yet do not overlap the change in <patch>, whose own
# lines are <id> (cardpatch()): that patch fits (fits()) onto main with the card's own change, as it stood at its claim
# (<worktree>.cpatch), already merged there three-way, as ready() and the landing fit a change onto main. Their
# documentation files (*.md) are left out of both, as claim() leaves them out (and <id> too). Printed as a json list of
# cards. A card whose change does not merge onto main, or that has no such patch, overlaps on any shared file.
together() { # <patch> <claims json> <id>
  local d o l=''
  d=$(mktemp -d) || return 1
  if GIT_INDEX_FILE=$d/main git read-tree "refs/heads/$BRANCH" 2>/dev/null; then
    for o in $(jq -r '.[] | select(.shared != []) | .card' <<<"$2"); do
      [ -e "$CARDS/$o.cpatch" ] && cp "$d/main" "$d/index" && GIT_INDEX_FILE=$d/index merge3 --exclude='*.md' "$CARDS/$o.cpatch" >/dev/null 2>&1 \
        && GIT_INDEX_FILE=$d/index fits "$1" "$3" --exclude='*.md' >/dev/null 2>&1 && l+=$o$'\n'
    done
  fi
  # None, as at most turns of a wait (claim()): the empty list with no jq (#595).
  if [ -z "$l" ]; then echo '[]'; else jq -Rsc 'split("\n") | map(select(. != ""))' <<<"$l"; fi
  rm -rf "$d"
}

# Whether the staged change of the card at <worktree> fits onto main as it is now (fits(): a three-way merge that
# leaves no conflict and the same change counting, as settle() fits it): whether it is ready to land. Only a private
# index is written.
ready() { # <worktree>
  local d rc
  d=$(mktemp -d) || return 1
  GIT_INDEX_FILE=$d/index git read-tree "refs/heads/$BRANCH" 2>/dev/null && git -C "$1" diff --cached --binary --no-renames > "$d/patch" \
    && GIT_INDEX_FILE=$d/index fits "$d/patch" "$(cardpatch "$1")" >/dev/null 2>&1; rc=$?
  rm -rf "$d"; return $rc
}
# Whether a card's change that clashes with main as it is now clashes in documentation files (*.md) alone: its change
# outside them (<id>: cardpatch() of it) fits onto main (fits()). Only a private index is written.
docsonly() { # <patch of its change, by its absolute path> <id>
  local d rc
  [ -n "$2" ] && d=$(mktemp -d) || return 1
  GIT_INDEX_FILE=$d/index git read-tree "refs/heads/$BRANCH" 2>/dev/null && GIT_INDEX_FILE=$d/index fits "$1" "$2" --exclude='*.md' >/dev/null 2>&1; rc=$?
  rm -rf "$d"; return $rc
}

# A card that holds its files and cannot land as it is (its change no longer applies to main, or it is to be reviewed,
# fixed or tested again) gives up its turn for that time: its claim is marked away, so it holds nothing (claim()),
# and a card that is ready lands meanwhile; it claims again when it is ready (settle()), after the cards
# that were waiting for its files then (for). gave counts its give-ways; one that has given way GIVEWAY times keeps
# its claim, as before give-ways: returns 1 then, and when
# it holds nothing to give. fixing marks a give-way for the
# fix of the card's failed tests, for the Board; fix one for the fix of its review's findings. red gives way to wait for
# main to change while main is red (cardland.sh mainredhold(), cardfailed()): not capped, as the card cannot land until
# main changes and the main-red fix card may need its files: a claim kept then has both wait for good. Its claim is
# marked red until it is back, so a card that is not ready does not wait for it either (claim()).
GIVEWAY=3
# Gone back for a fit, a review, a fix or a run again, it lands next no more: its landing turn ends (turnon()). A claim
# already away (given way to be fitted, reviewed or fixed: no settle() since) is marked red for the wait too. Each
# step is in pylib/claim/state.py (giveway).
giveway() { # <card> <worktree> [fixing|fix|red]; under the lock
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state giveway "$CARDS" "$1" "$2" "${3:-}" "$GIVEWAY"
}

# The lap of a wait at a claim (settle()) since its last look, noted for the card's records (waitnote(),
# lib/records.sh): <worktree>.waitlap holds the wait's name and the time of that look (epoch seconds). Each call notes
# the seconds since then under that name, then starts the next lap from now under <name>, or with no name ends the
# wait. With no lap open it notes nothing and starts none, unless new is given: then it starts one and notes no lap
# it finds. It runs under the lock (locked).
waitlap() { # <card> <worktree> [name] [new]
  local n t
  # 2>/dev/null before the read's < (redirects go left to right): a card with no lap open yet (its first wait) printed
  # "No such file or directory" on stderr.
  if read -r n t 2>/dev/null < "$2.waitlap" && [ -z "${4:-}" ]; then
    [[ ! $t =~ ^[0-9]+$ ]] || [ $((EPOCHSECONDS - t)) -le 0 ] || waitnote "$1" "$n" "$((EPOCHSECONDS - t))" || :
  elif [ -z "${4:-}" ]; then return 0; fi
  if [ -n "${3:-}" ]; then printf '%s %s\n' "$3" "$EPOCHSECONDS" > "$2.waitlap"; else rm -f "$2.waitlap"; fi
}
# After its review, before landing (at claim()): the card waits while claim() says so, its live record naming that card and the files and a start line of <step> standing.
# Then, when main has moved since its change was made, it goes on from main as it is now: its patch applied there, or merged there
# three-way with no conflict left and the same change (fits()), or, when that fails (a conflict in a test file too:
# no merge driver of the engine's keeps both sides), merged by the fast resolver or brought there by one session
# (step fix). A card that can give way (giveway()) does so for that session and returns 2 after it: reviewed again, it claims again. One that keeps its claim claims and checks again after it. A card
# has one such session (the landing's one rebuild included: card()'s caught), and one more each time a card took the
# turn it gave up, or whose tests failed and are run again on main as it is now (card() clears caught there, #582):
# main can move during each one, so after it a change that no longer applies is put back as it was and meets the
# conflict at landing, as before. Returns 1 when it blocked the card, 2 when a session changed the
# card's change outside documentation (*.md) or when main moved after an ordered card went past the card at its last
# claim (it needs a review), else 0. Each merge here (a clean three-way one, the fast resolver's or the session's) sets parsecheck:
# card() then checks that the merged files parse (parses()) before any test runs.
settle() { # <card> <issue> <worktree> <the sessions' prompt> <step it waits to begin> <issue json>; sets card()'s caught, waitsec, behind and parsecheck; reads its ph and vl
  local me=$BASHPID w waited='' ws wb old err t lc lp moved=0 away mt cf mk docs dp onto=refs/heads/$BRANCH fs ff fj='' cl
  cl=$(claimread "$3.claim") || { block "$1" "$2" "$3" "$5: the engine could not read the claim on the files of the card"; return 1; }
  [ -z "$cl" ] || ! jq -e '.away == true and (.to | type) == "number"' <<<"$cl" >/dev/null 2>&1 || caught=''
  rm -f "$3.waitlap" # a lap an earlier call left open is no wait of this one
  while :; do
    # In a wait, what the card has waited is brought up to date each time round, the last one of the wait too: a wait
    # that ends between two looks counts whole. Its card records note the seconds since the last look (waitlap()), as
    # the wait cards.
    if [ -n "$waited" ]; then
      waitsec=$((wb + SECONDS - ws))
      locked waitlap "$1" "$3" cards || :
    fi
    # A change a session changed here is reviewed again before it lands: it is not ready till then (readysince()).
    [ $moved = 0 ] || rm -f "$3.ready"
    # The card records kept in this shell (stdb, lib/records.sh): a look that finds them unchanged asks no database.
    stdb ask lines cards >/dev/null 2>&1 || :
    w=$(locked claim "$1" "$3" "$me") || { rm -f "$3.idle"; block "$1" "$2" "$3" "$5: the engine could not write the claim on the files of the card"; return 1; }
    # While it only sleeps out a wait on a card, <worktree>.idle stands: the machine's count (room()) leaves the card
    # out then, as idle() (lib/run.sh) counts it; the card cap counts it. It goes before any work of the card, and so
    # does the <worktree>.nocap mark of the land step: its lint, checks and tests run before the landing, so the loop
    # counts the card against the cap then (capmark(), lib/run.sh).
    if [ -n "$w" ]; then
      # Each wait begins with its start line, one after a session of this call too (a card that kept its claim through
      # the session that brought it onto main): `health` counts a wait whose start line is the card's last.
      # A card that waits on another card cannot land next: its landing turn ends (turnon()), or the two would wait
      # on each other.
      [ -n "$waited" ] || { waited=$(date -u +%FT%TZ); ws=$SECONDS; locked waitlap "$1" "$3" cards new || :; wb=$waitsec; locked turnfree "$1"
        began "$1" "$2" "$5"; jq -r --arg c "$1" '"conveyor: card \($c) waits on card \(.on), which changes the same files: \(.paths | join(", "))"' <<<"$w"; }
      # The live record names the card it waits on now: one `retry` gives back is picked first, past the cap (urgent).
      # It names too (waited) what the card waited before this wait (before: the seconds of its waits that ended) and
      # every card it has waited on, in order (behind), so `health` can say when all its waits together pass WAIT_LIMIT.
      # One jq for both (#595): the list on its first line, then the live record; a list that does not read is none.
      t=''; { IFS= read -r behind && IFS= read -r t; } < <(jq -cn --slurpfile wf <(printf '%s' "$w") --arg at "$waited" --arg s "$5" --argjson wb "$wb" --arg bh "$behind" '
        $wf[0] as $w | ([$bh | try fromjson catch null | arrays] | first // [] | if index($w.on) then . else . + [$w.on] end) as $bh
        | $bh, {step: $s, at: $at, last: (now | todate), turns: 0, waits: ($w | {on, paths, us}), waited: {before: $wb, behind: $bh},
        action: "waiting on card \($w.on), which changes the same files: \($w.paths | join(", "))"}' 2>/dev/null) || behind='[]'
      [ -z "$t" ] || { printf '%s\n' "$t" > "$3.live.tmp" && mv -f "$3.live.tmp" "$3.live"; } 2>/dev/null
      # It runs no check and no test while it waits on another card (the owner, 2026-11-25: cards that depend on each
      # other wait their turn): it runs its Test step once, at its turn, on main as it is after that card landed
      # (cardtest(), lib/cardland.sh).
      : > "$3.idle"; sleep "$LIVE"; continue
    fi
    # The wait ended: a later wait of this call begins anew, what the card waited before it counted once.
    # Its slot under the cap may have gone to a held card while it waited: it waits for room first (capowed(), lib/cardland.sh).
    rm -f "$3.idle" "$3.nocap"; [ -z "$waited" ] || { rm -f "$3.live"; waited=''; locked waitlap "$1" "$3" || :; }; capowed "$1" "$2" "$3" "$5"
    old=$(git -C "$3" rev-parse HEAD 2>&1) || { block "$1" "$2" "$3" "$5: the engine could not read the commit of the worktree:${old:0:300}"; return 1; }
    [ "$old" != "$(git rev-parse "$onto" 2>/dev/null)" ] || return $moved
    # A card an ordered card went past is reviewed again on main as it is now, even when its patch applies there, and
    # even when that card landed before this claim.
    cl=$(claimread "$3.claim") || { block "$1" "$2" "$3" "$5: the engine could not read the claim on the files of the card"; return 1; }
    [ -z "$cl" ] || ! jq -e '.was == true' <<<"$cl" >/dev/null 2>&1 || moved=2
    # Its change outside documentation (*.md: docs), and as its tests passed on it (dp: testedhere()), for the session below.
    docs=$(cardpatch "$3" ':(exclude)*.md'); dp=''; ! testedhere "$3" || dp=$docs
    # The move onto main (pylib/claim/settle.py, move): the change goes to <worktree>.patch and the worktree onto <onto>.
    # A list of the fast resolver's from an earlier move (fastfit()) goes first: only a fast resolver merge below writes it again.
    # 0: the patch applied as it is. 3: where it does not, a three-way merge that leaves no conflict and the same change
    # fits it as well (fits()): the card's own added and removed lines are what was reviewed and tested, only the lines
    # around them moved, so its review and its tests stand (testedhere(): cardpatch() reads those lines alone). Any
    # other merge is cleared away, back to main. Each merge reads only the merge drivers of the repository's own
    # .gitattributes (a merge=union line there still keeps both sides): the move gives no file, a test file either, a
    # driver of its own, so two cards that add a case at one place in one test file conflict and go on below, never
    # both kept with no check (a union merge of them left duplicate or broken cases: issue 2994). Edits to one test
    # file at different places still merge clean (3). 5: conflicts are left. The merge is kept as a tree, its conflict
    # markers in it (mt, the first line), with the files that conflict (cf, the lines after it): the session that fits
    # the card onto main is held to them (inconflicts()).
    # Its stderr too: a move that could not be made says why there (git's words are on stdout).
    # Each fit goes on a fit line of the card's records (fitrec()): kind clean (0), threeway (3), judge (the
    # fast resolver, below) or session, ok or failed, and its seconds from the move's start (fs; a session's from its own).
    # A fit gets its start line first (betweenstart(), lib/records.sh).
    betweenstart "$1" "$2" fit
    fs=$SECONDS
    t=$(claimpy move "$3" "$onto" "$old" 2>&1); case $? in
      0) fitrec "$1" "$2" ok clean "$fs"; return $moved ;;
      3) parsecheck=1; fitrec "$1" "$2" ok threeway "$fs"; return $moved ;;
      5) mt=${t%%$'\n'*} cf=${t#*$'\n'} ;;
      7) block "$1" "$2" "$3" "$5: the engine could not remove the three-way merge of the card onto main:${t:0:300}"; return 1 ;;
      *) block "$1" "$2" "$3" "$5: the engine could not move the change of the card onto main:${t:0:300}"; return 1 ;;
    esac
    # The fast resolver (fastfit()): one judge call merges the conflicts, with no fitting session and, unless fithigh()
    # finds the merge high-consequence, no second review (the owner's pick, 2026-11-18): its tests are not taken as passed (fastapply takes the pass
    # off <worktree>.ready: testedhere()), so the merged files' parse check and its tests run on them before it lands.
    # A fast resolver that did not run (2: the judge off, or no conflict marker to ask about) writes no fit line; one
    # that ran and did not fit writes failed. Either line holds its judge call's usage (fj), once.
    fastfit "$3" "$cf" "$onto" "$mt"; ff=$?; [ $ff != 1 ] || fitrec "$1" "$2" failed judge "$fs" "$fj"
    if [ $ff = 0 ]; then
      fitrec "$1" "$2" ok judge "$fs" "$fj"
      echo "conveyor: card $1: the fast resolver merged its conflicts with main in $(printf '%s' "$cf" | grep -c .) file(s), with no fitting session; its tests run again on the merged files"
      # Issue 2908: a merge of a high-consequence file, or of more than FITLINES conflict lines (fithigh()), gives way
      # to one review of the merged conflicts before it lands (2), that review's section in <worktree>.fitseen
      # (cardreview(), lib/card.sh). It goes before the lint stop below: that review's pass meets cardready()'s lint
      # gate before it lands, so a yes to the policy diff never lands a merge that review has not read (bug: a stop
      # here first kept no section, and the yes landed the kept patch on the review from before the merge).
      if t=$(fithigh "$3" "$cf" "$mt"); then
        printf '%s\n' "$t" > "$3.fitseen" || { block "$1" "$2" "$3" "$5: the engine could not write the section of the review of the fast resolver's merge, so nothing landed"; return 1; }
        echo "conveyor: card $1: the fast resolver's merge goes to one review of its merged conflicts before it lands: $(sed -n '/^$/q; s/^- //p' "$3.fitseen" | paste -sd ';')"
        parsecheck=1; rm -f "$3.base"; return 2
      fi
      # The owner's yes to a lint policy change covers one policy diff (lintyes()), and no landing gate runs after this
      # merge: a policy diff (lintpolicy()) that is not the one the gate let through (card()'s ph, cardready()) stops
      # for the yes again, as there, keeping its hash. Its places are widened at least as far as in ph (lintpolicy()) to
      # check it against ph; a new stop keeps the widths the merged diff needs on this main, never ph's, as in card():
      # a width kept from ph (one that main's merge left needless) hashed the lines next to an edit, and a later main
      # edit of one of them asked for the yes again.
      if lintrule; then
        { packget lint lp && t=$(lintpolicy "$3" "$(git -C "$3" rev-parse HEAD)" "$lp" "$(pw=${ph:-}; printf '%s' "${pw#* }")"); } || { block "$1" "$2" "$3" "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return 1; }
        if [ -n "$t" ] && [ "${t%%$'\n'*}" != "${ph:-}" ]; then
          { t=$(lintpolicy "$3" "$(git -C "$3" rev-parse HEAD)" "$lp") && [ -n "$t" ]; } || { block "$1" "$2" "$3" "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return 1; }
          # A policy file the card's issue names needs no yes here either (lintcalled(), as in cardready()): it stops only
          # for the others, and names only those. So too one the caller of `land-branch --lint-policy yes` approved (land).
          lc=$(lintcalled "$6" "$(tail -n +2 <<<"$t")" "$1") || { block "$1" "$2" "$3" "lint: the engine could not read which lint policy files the card's issue calls for, so nothing landed"; return 1; }
          if [ "$(jq -r '.other | length' <<<"$lc")" = 0 ]; then
            jq -r --arg c "$1" '(select(.called != []) | "conveyor: card \($c): lint policy: called for by the issue: \(.called | join(", "))"),
              (select(.land != []) | "conveyor: card \($c): lint policy: approved at land-branch: \(.land | join(", "))")' <<<"$lc"
          else
            # Its body keeps the visible-change yeses as cardready()'s stop does (lintstopbody(), lib/lint.sh): bug: with no count kept, a yes to this stop counted as a yes to a visible change too.
            lintstopbody "$6" "${t%%$'\n'*}" "${vl:-null}" > "$3.body"
            block "$1" "$2" "$3" "${LINTYES}it changes lint policy: $(jq -r '.other | join(", ")' <<<"$lc")" post; return 1
          fi
        fi
      fi
      parsecheck=1; rm -f "$3.base"; return $moved
    fi
    if [ -n "$caught" ]; then
      err=$(git -C "$3" reset -q --hard "$old" 2>&1 && git -C "$3" apply --index "$3.patch" 2>&1) \
        || { block "$1" "$2" "$3" "$5: the engine could not put the change of the card back in the worktree:${err:0:300}"; return 1; }
      rm -f "$3.base"; return $moved
    fi
    # Not ready: the card gives way while one session fits it onto main, and is reviewed before it claims again (unless
    # it clashed in documentation alone, docsonly(), and the session left the rest as it was: below).
    docsonly "$3.patch" "$docs" || docs=''
    # Its give-way (giveway()) in pylib/claim/settle.py, which takes the lock on the card records ($STATE) itself.
    caught=1; away=''; ! claimpy giveway "$1" "$3" "$GIVEWAY" "$STATE" || away=1; began "$1" "$2" fix
    # A proved test file that conflicts (cf) leaves the bug-card lock before the session, as one an accepted finding is
    # at does (bugproof.sh bugunlock(), each file given as a finding at its line 1): else the session cannot remove its
    # conflict markers. A locked file outside the conflicts stays locked. The session changes the file, so the proof
    # check runs again before the next review (bugreproof(), lib/bugcase.sh).
    bugunlock "$3" "$(jq -Rc 'select(. != "") | {at: (. + ":1")}' <<<"$cf")"
    t=$CAUGHT; fs=$SECONDS; mk=''
    # A session that ended with a conflict-marker line left in a file that conflicts failed as well (fitmarks()):
    # its fit line says failed and the card blocks before lint, naming the file, its own change put back. What that
    # session used goes on the blocked line's spent (askspent(), lib/decision.sh), as a failed session's does.
    t=$(session "$3" "$4"$'\n\n'"$t"$'\n\n## The card\'s patch\nThe file '"$3.patch"$', made against commit '"$old"$'.' fix) && mk=$(fitmarks "$3" "$cf") || {
      [ -z "$mk" ] || { askspent "$3" "$t" "$mk" fix; t=$mk; }
      fitrec "$1" "$2" failed session "$fs"
      # The card's change goes back into the worktree, in place of the half-made one, so block keeps it.
      git -C "$3" reset -q --hard "$old" 2>/dev/null && git -C "$3" clean -fdq 2>/dev/null && git -C "$3" apply --index "$3.patch" 2>/dev/null \
        || t="${t%%$'\n'*} [the engine could not put the change of the card back in the worktree. The kept patch is what the failed session left]$([[ $t != *$'\n'* ]] || printf '\n%s' "${t#*$'\n'}")"
      block "$1" "$2" "$3" "fix: $t"; return 1; }
    # A session that changed only the conflicts merged and did nothing more: its reply is not given the Done-when check
    # (a merge reply leaves out the D<n> lines). One that changed anything else is checked as a gate fix is (checkedgate(),
    # lib/dwwhy.sh: the reply the last Done-when check read, again on the tree it left), and its tests run whole, a merge in doubt (<worktree>.whole, tests()): no pass of the change before it is kept (rerunsince()).
    t=$(jq -c '. + {reason: "main moved since the card'"'"'s change was made, and the change no longer applied to it"}' <<<"$t")
    if [ -n "$mt" ] && git -C "$3" add -A 2>/dev/null && inconflicts "$3" "$mt" "$cf"; then record "$1" "$2" fix ok "$t"
    else rm -f "$3.rerun"; indoubt "$3" 'merge in doubt: the session that brought the change onto main edited it outside the conflicts'; checkedgate "$1" "$2" "$3" "$6" "$4" fix "$t" || { fitrec "$1" "$2" failed session "$fs"; return 1; }; fi
    # A main-red fix card whose session left no change (main may already hold its fix, from another card) closes when
    # its cases pass on main, or blocks naming those that fail (redfix.sh rednochange(), issue 2623); its patch is
    # no change on main, so a newer fix card that holds its cases replaces it. Any other card closes when its own test
    # files and Done-when check show main already holds its change, or blocks saying the session lost it (mainholds(),
    # lib/followups.sh, issue 3193); one with no test file of its own whose Done-when check does not fail blocks with the reason below.
    git -C "$3" add -A && ! git -C "$3" diff --cached --quiet || { t="fix: the session that brought the card's change onto main left no change"
      fitrec "$1" "$2" failed session "$fs"; rednochange "$1" "$2" "$3" "$t" '' || mainholds "$1" "$2" "$3" "$6" "$old" || block "$1" "$2" "$3" "$t"; return 1; }
    parsecheck=1; rm -f "$3.base"; fitrec "$1" "$2" ok session "$fs"
    # A clash in documentation alone (a README), and a session that changed nothing outside it: the card's review and
    # its test pass stand (tested()), so only its landing gate and its product checks run before it lands. It claims again, as one that kept its claim.
    # A merge in doubt (the session edited outside the conflicts, a second *.md file too: indoubt()) keeps no pass, and
    # tested() writes none on it, so cardtest() runs its tests whole (tests()).
    if [ -n "$docs" ] && [ "$(cardpatch "$3" ':(exclude)*.md')" = "$docs" ]; then [ -z "$dp" ] || tested "$3"; continue; fi
    moved=2
    [ -z "$away" ] || return 2
  done
}

# Each card lands alone. A card ready to land: one whose own product checks and changed tests passed after a GO, its
# message and commit trailers written (<worktree>.ready: {issue, msg, extra, tested, tree and head: the tree and commit
# they passed on, since: when they passed (cardready())}). claim() reads it for the ready rule (readysince()).
# Its own checks and tests passed on what the card's worktree holds now: it is ready (<worktree>.ready, when it has one),
# with what that run passed (units and cases, testlist.sh passlist(); none when it left no list),
# and the files it kept with their run's commit (kept), for the test line of a later reuse of that pass (testcache.sh reusedrec()).
# Also a card whose change a session changed in documentation (*.md) alone, its change outside it the one whose tests
# passed (settle(), cardlanding() in lib/cardland.sh): its test pass stands. Its push checks, which select by changed
# files so that a .md file can fail one, run on its new change at its landing gate (pushgate(), cardtest() in
# lib/cardland.sh), after the parse check of the merge (mergeparse()). Bug: they ran there before it too, so the hook
# ran twice, the first time before the parse check.
# The identity of a card's staged change, whatever commit it is on: its own added and removed lines, with no line of
# context (-U0), so a change merged three-way onto a main that moved around it is the same change (fits(), settle());
# of the files <pathspec> names when it is given. Empty when the change is. The id is diffid()'s: whitespace counts, so a
# change that only re-indents is another change (Python and YAML read indent), and the line numbers do not.
cardpatch() { local p r; p=$(git -C "$1" diff --cached --binary --no-renames -U0 HEAD -- "${@:2}" 2>/dev/null | diffid 2>/dev/null); r=$?; [ -z "$p" ] || printf '%s\n' "$p"; return $r; } # <worktree> [pathspec...]
# The staged tree of a card's worktree (a review line's tree, cardreview()), held by the ref refs/conveyor/reviewed/<tree>
# so that git maintenance (gc) keeps it after a fix round replaced the change: a judge replay rebuilds from it the change
# that review read (lib/replay.sh). Empty when git cannot write the tree; a ref git cannot write leaves the tree unheld.
heldtree() { local t; t=$(git -C "$1" write-tree 2>/dev/null) && [ -n "$t" ] || return 0; git -C "$1" update-ref "refs/conveyor/reviewed/$t" "$t" 2>/dev/null; printf '%s\n' "$t"; } # <worktree>
tested() { [ ! -e "$1.whole" ] && [ -e "$1.ready" ] || return 0; readyput "$1" 'del(.units, .cases, .kept) + {tested: true, tree: $t, head: $h, patch: $p, since: now} + if $u then $u | {units, cases, kept} else {} end' \
  --arg t "$(git -C "$1" write-tree)" --arg h "$(git -C "$1" rev-parse HEAD)" --arg p "$(cardpatch "$1")" --argjson u "$(jq -ce objects "$1.passed" 2>/dev/null || echo null)" || rm -f "$1.ready"; } # <worktree>
# <worktree>.ready rewritten by <jq filter> (with its jq args), under <worktree>.ready.lock, which readyrm() takes too;
# nothing when it has none, 1 when it could not be written.
readyput() { # <worktree> <jq filter> [jq args...]
  local lock r=0 tmp=$1.ready.new.$BASHPID # read here: $BASHPID in jq's redirect would be jq's own pid, not mv's name
  [ -e "$1.ready" ] || return 0
  { exec {lock}>>"$1.ready.lock"; } 2>/dev/null && flock "$lock" || return 1
  if [ -e "$1.ready" ]; then
    jq -c "${@:3}" "$2" "$1.ready" > "$tmp" && mv -f "$tmp" "$1.ready" || { rm -f "$tmp"; r=1; }
  fi
  exec {lock}>&-; return $r
}
# <worktree>.ready removed under <worktree>.ready.lock: a readyput() that read the file before an unlocked removal
# puts it back at its rename, and the card reads as ready again (readysince()).
readyrm() { # <worktree>
  local lock
  { exec {lock}>>"$1.ready.lock"; } 2>/dev/null && flock "$lock" || { rm -f "$1.ready"; return; }
  rm -f "$1.ready"; exec {lock}>&-
}
# A merge in doubt (a session that brought the change onto main edited it outside the conflicts: settle(), docsdoubt()
# in lib/cardland.sh): <worktree>.whole holds <why>, so tests() runs whole, and no pass of the change stands until a
# run passes on it. Its pass comes off <worktree>.ready here, as fastapply's does (untested(), pylib/claim/settle.py),
# and tested() writes none while .whole is there: tests() takes .whole away as its run starts, so a run that gave no
# result leaves its retry no pass to keep (testedhere(): the patch-id has no line numbers, so it cannot tell).
indoubt() { # <worktree> <why>
  readyput "$1" 'del(.tested)' || readyrm "$1"
  printf '%s\n' "$2" > "$1.whole"
}
# Whether they passed on the change it holds now: the same staged change, on whatever commit (owner, 2026-11-13: a
# change that passed its tests and still applies to a main that moved is not tested again; each landing made every
# other card run its tests anew, and one card landed per test run). The pass stands whatever test files the cards
# landed since touch (owner, #1777): two changes that fail together show on main, as main red.
# Whether a card's tests passed on the change its worktree holds (<worktree>.ready, tested()): the same patch-id and, on
# the main commit they ran on (head), the same staged tree too, as the patch-id has no line numbers (an edit moved to
# another function has the same one); a marker with no tree there fails. After main moved, the patch-id alone decides,
# so a card that waits while others land keeps its pass.
testedhere() { local h t; h=$(git -C "$1" rev-parse HEAD 2>/dev/null) t=$(git -C "$1" write-tree 2>/dev/null); jq -e --arg p "$(cardpatch "$1")" --arg h "$h" --arg t "$t" '.tested == true and $p != "" and .patch == $p and $h != "" and (.head != $h or ($t != "" and .tree == $t))' "$1.ready" >/dev/null 2>&1; } # <worktree>
# The passes of a card's test files that main's move leaves standing (tests(), lib/testrun.sh, before a card's run
# whose list, <worktree>.rerun, has `main` lines: rerunsince(), lib/testlist.sh), by the test cache (lib/testcache.sh)
# in place of main's changed files and their areas. With the pack's test.cache "manifest" and test.fileCommand set and
# the tracer there, each file the list keeps whole as passed (a `pass` line) is checked under test.fileCommand's key,
# as cardstore() (lib/fullcache.sh) keeps it: a kept pass whose read manifest still gives its digest in the worktree
# (tc_check(): main touched no file the test read) gets an `off` line, so the file does not run though main's change
# selects it (filecmd()); a file with kept passes none of which holds there (main touched a file it read) loses its
# `pass` and `ok` lines, so it runs whole (runfiles()), and its entry in <worktree>.keptat goes, as in rerunsince().
# Left as the list has it: a file with no kept pass, one of the pack's noCache (tc_nocache()), one a `fail` line names
# and one an `off` line keeps off whole already (cacheoff(), flakyoff()). Prints the why line of each such file that
# the card's list holds (TEST_FILES), as cacheoff() does, for the run's log; that of a kept file starts with its
# <worktree>.keptat entry's "kept from the run at <sha>: ", so the test line (testrec(), which puts that entry in place
# of a why that names no kept run) says both where the pass came from and why it still holds. Given <merged files>
# (RERUN_FF: the files the fast resolver merged, to which rerunsince() narrowed the list), a pass that does not hold
# only as main changed a file it read with no conflict (no kept manifest of it reads a merged file or lists its folder)
# is kept off too, its why saying so (#2172: bug, it was dropped, so its test ran again though only the tests of the
# merged files may). The manifest read for that is the one the card's last run kept the file's pass under
# (<worktree>.deps/.stored, cardstore()); with none there, each kept manifest of the file. Bug: an older pass of
# another card's version of the test that read a merged file dropped this card's pass, which did not. Each is read
# through tc_lines(): one it refuses drops the pass.
sharedtests() { # <worktree> [<merged files, one a line>]
  local f k c h mode fc TC_CMD keep=() clean=() drop=() ms=(); local -A skip=() own=()
  grep -q $'^main\t' "$1.rerun" 2>/dev/null || return 0
  packget test.cache mode test.fileCommand fc 2>/dev/null && [ "$mode" = manifest ] && [ -n "$fc" ] && cachedeps > /dev/null 2>&1 || return 0
  # shellcheck disable=SC2034 # TC_CMD is read by tc_digest() (lib/testcache.sh), through tc_check()
  TC_CMD=$(fullcmdkey "$1" "test.fileCommand: $fc") || return 0
  while IFS= read -r f; do [ -z "$f" ] || skip[$f]=1; done < <(tc_nocache)
  while IFS=$'\t' read -r k f c; do { [ "$k" = fail ] || { [ "$k" = off ] && [ -z "$c" ]; }; } && [ -n "$f" ] && skip[$f]=1; done < "$1.rerun"
  while IFS=$'\t' read -r f k; do [ -z "$f" ] || own[$f]=$k; done 2>/dev/null < "$1.deps/.stored"
  while IFS= read -r f; do
    [ -n "$f" ] && [ -z "${skip[$f]:-}" ] || continue
    if tc_check "$1" "$f" 2>/dev/null; then keep+=("$f")
    elif k=$(tc_key "$f") && compgen -G "${ST:?}/testcache/v1/$k-*" > /dev/null; then
      # clean: no manifest read (the run's own, else each kept) reads a merged file (F, M) or lists its folder (D).
      if [ -n "${own[$f]:-}" ]; then ms=("$ST/testcache/v1/${own[$f]}"); [[ ${own[$f]} == "$k"-* && ${own[$f]} != */* ]] || ms=(-)
      else ms=("$ST/testcache/v1/$k"-*); fi
      if [ -n "${2:-}" ] && c=$(for h in "${ms[@]}"; do tc_lines "$h" || exit 1; done 2>/dev/null) \
        && M=$2 awk 'BEGIN { n = split(ENVIRON["M"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") { m[a[i]] = 1
          p = a[i]; if (!sub(/\/[^\/]*$/, "", p)) p = "."; d[p] = 1 } }
          (/^[FM] / && (substr($0, 3) in m)) || (/^D / && (substr($0, 3) in d)) { r = 1; exit } END { exit r }' <<<"$c"; then
        clean+=("$f"); else drop+=("$f"); fi
    fi
  done < <(awk -F'\t' '$1 == "pass" { print $2 }' "$1.rerun" | sort -u)
  [ ${#keep[@]} -gt 0 ] || [ ${#clean[@]} -gt 0 ] || [ ${#drop[@]} -gt 0 ] || return 0
  { D=$(printf '%s\n' "${drop[@]}") awk -F'\t' 'BEGIN { n = split(ENVIRON["D"], a, "\n"); for (i = 1; i <= n; i++) d[a[i]] = 1 }
      !(($1 == "pass" || $1 == "ok") && ($2 in d))' "$1.rerun"; for f in "${keep[@]}" "${clean[@]}"; do printf 'off\t%s\n' "$f"; done; } > "$1.rerun.new" \
    && mv -f "$1.rerun.new" "$1.rerun" || { rm -f "$1.rerun.new"; return 0; }
  [ ${#drop[@]} = 0 ] || [ ! -e "$1.keptat" ] || { jq -c 'del(.[$ARGS.positional[]])' "$1.keptat" --args "${drop[@]}" > "$1.keptat.new" \
    && mv -f "$1.keptat.new" "$1.keptat"; } 2>/dev/null || rm -f "$1.keptat.new" "$1.keptat"
  for f in "${keep[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    h=$(jq -r --arg f "$f" 'first(.[$f] | arrays | .[] | strings | capture("^kept from the run at (?<h>[0-9a-f]+)").h) // empty' "$1.keptat" 2>/dev/null)
    printf 'TESTRUN why\t%s\t%smain changed no file its last pass read, so the test does not run again\n' "$f" "${h:+kept from the run at $h: }"
  done
  for f in "${clean[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    printf 'TESTRUN why\t%s\tmain changed a file its last pass read with no conflict, and the fast resolver merged no file it read, so the test does not run again\n' "$f"
  done
  for f in "${drop[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    printf 'TESTRUN why\t%s\tmain changed a file its last pass read, so the test runs again\n' "$f"
  done
}
# When its tests passed (since, tested()), for a card whose tests passed on the change it holds (testedhere()); fails
# for any other card (claim()).
readysince() { # <worktree> [<that read, made by the caller: "<patch>\t<since>", or empty>]
  local s p r
  # One read of <worktree>.ready (#595): its since and the patch-id its tests passed on, then that patch-id is matched.
  # claim() makes that read in its own jq, for every card at once (rs()), and gives it here.
  if [ $# -gt 1 ]; then r=$2
  else r=$(jq -er 'select(.tested == true and (.since | type) == "number") | "\(.patch | strings // "")\t\(.since)"' "$1.ready" 2>/dev/null) || return 1; fi
  p=${r%%$'\t'*} s=${r#*$'\t'}
  [ -n "$p" ] || return 1
  [ "$(cardpatch "$1")" = "$p" ] && printf '%s\n' "$s"
}
# Under the lock, as one step: main gets one commit for the card that is exactly its head plus the reviewed diff, then
# its landed line is written. Each card lands alone, in a landing of its own. A diff that no longer applies is the
# rebase conflict; nothing is merged by hand. Prints the reason when it fails. A card an ordered card went past since
# its claim does not land (card() claims again first).
#
# The lock orders Conveyor's own landings only; anything else may write main's checkout at any moment. So the commit
# is never made from that checkout: its tree is built in a private index, main's commit hooks judge that index and
# the message, and main moves by compare-and-swap from the head the tree was built on. The checkout gets the diff
# just before that, so a stop in between leaves it staged, never a head the checkout lags behind; a writer who
# edits the card's files meanwhile keeps that edit as their own uncommitted change. Nothing written to the checkout
# is ever taken back: once main has moved, another writer's commit may hold it, so the card is blocked for the owner.
# The branch is always named (refs/heads/<the pack's defaultBranch>), never HEAD: HEAD is whatever the checkout was last switched to.
PASSED="an ordered or ready card went past it since its claim; nothing was landed" # what land() prints for that: card() reads it
# What land() prints when main is not the commit the card's checks and tests ran on (its worktree's HEAD): card() fits the change onto main as it is now, and runs them again there when they do not
# stand. A change that does not apply to main, nor merge onto it three-way with no conflict left, is the rebase conflict
# first; one that merges so is only this (settle() fits it with the same merge).
STALE="main moved since its checks and tests ran; nothing was landed"
# What land() prints in place of STALE for a card landturn() lands, its turn taken (landone()); what landturn() leaves
# when a check fails on the fitted tree: cardland() sends it to its landing gate, as for STALE, with no refused line.
REFIT="main moved since its checks ran, and its tested change fits main: it took the landing turn to run them there; nothing was landed"
REFITNO="a check failed on its change fitted onto main in its landing turn; nothing was landed"
TURNCHECKSEC=120 # the seconds landturn()'s checks may hold the landing turn
NOTWORK="the main checkout is not a working checkout (core.bare is true): set core.bare to false" # what land() prints for that
# What land() prints while a release run is under way (relhold(), lib/push.sh): card() waits for it to end (releasewait()).
RELHELD="a release run is under way, so no card lands on main until it ends; nothing was landed"
# What land() prints first when the persisted-contract check refuses a card (landone()), the card's id after it:
# cardland() reads "contract: ", landrefused() the card.
CONTRACTNO="contract: the persisted-contract check refuses card "
# The landing turn (issue 2747): <cards folder>/land.turn holds {card, pid}. A card alone that land() refused as main
# moved takes it (landone(): REFIT) and keeps it through its checks on main to its landing (landturn()). While it has
# it, no other card lands (land() prints TURNHELD), and a card at its land step waits for it (landwait()), so main does
# not move between those checks and its landing. The turn ends when its card lands (land()), gives way (giveway()),
# waits on another card at its claim (settle()), blocks (block() removes its claim) or fails its tests (card()), and
# when its process ends.
TURNHELD="another card has the landing turn, as it lands first; nothing was landed"
# A main-red fix card that went on as other open cards held each case it still fails (redelse(), cardfailed():
# redt) is refused when, read again under the lock, no open card holds one of them any more (landone()).
REDGONE="a card that held a case it fails on main is no longer open, so no card is left to fix that case; nothing was landed"
# Each refusal of land() (cardland(), lib/cardland.sh) goes on the records of the card it refused, as one line, step
# land and result refused: reason stale (STALE), passed (PASSED), release (RELHELD), turn (TURNHELD), redgone
# (REDGONE) or contract (a
# persisted-contract refusal, CONTRACTNO), and sec, the seconds since its land step began. Any other answer (a
# conflict, an error) is no refusal: no line. Outside the lock: record() takes it.
landrefused() { # <land()'s answer> <SECONDS at the land step's start> <land()'s arguments: five a card>
  local r i cl a=("${@:3}")
  case $1 in
    "$STALE") r=stale ;; "$PASSED") r=passed ;; "$RELHELD") r=release ;; "$TURNHELD") r=turn ;; "$REDGONE") r=redgone ;; 'contract: '*) r=contract ;; *) return 0 ;;
  esac
  for ((i = 0; i < ${#a[@]}; i += 5)); do
    case $r in
      passed) cl=$(claimread "${a[i + 2]}.claim") || { echo "claim: cannot read ${a[i + 2]}.claim" >&2; continue; }
        [ -n "$cl" ] && jq -e '.passed == true' <<<"$cl" >/dev/null 2>&1 || continue ;;
      contract) [[ $1 == "$CONTRACTNO${a[i]}'s "* ]] || continue ;;
    esac
    record "${a[i]}" "${a[i + 1]}" land refused "$(jq -cn --arg r "$r" --argjson s "$((SECONDS - $2))" '{reason: $r, sec: $s}')"
    [ $r != passed ] && [ $r != contract ] || break
  done
}
# One landing turn (issue 2747; cardland(), lib/cardland.sh): a card alone that land() refused as main moved, its tests
# passed on the change it holds, that change fitting main's tip, and neither a split part whose parent has hidden.json
# nor a card under a CONVEYOR_PUSH_GATE pre-push hook (REFIT: it has the landing turn, so no other card
# lands meanwhile), lands in that turn. Its change goes onto main as settle() moves it (pylib/claim/settle.py move: as
# it is, or a clean three-way merge that leaves the same change), with its fit line (fitrec()). Its lint (lintstands(),
# else a run with its lint line, gate land), the parse check after a three-way merge (parses()), its product checks
# (checks()) and the project's checks (treecheck()) run on that tree (turnchecks()), within TURNCHECKSEC seconds; then
# it lands, its tests not run again. Else the turn ends and t says why: STALE (main moved again, or the checks ran past
# the limit, or it found no room under the card cap within it: card() takes the path of a refusal as STALE once, its checks run again outside the turn) or REFITNO (a check failed: its landing gate, its parse
# check, its product checks and the project's checks run again and fix or block it, cardtest(), lib/cardland.sh). A move that did not
# fit puts the change back on the commit it was on (STALE). Sets card()'s t (land()'s answer) and, after a three-way
# merge, parsecheck. 0: landed; 1: not landed; 2: blocked (the change could not be put back). refitpid, the card's pid,
# tells landone() of its first land() to take the turn (REFIT); its second land() takes none.
# shellcheck disable=SC2034 # parsecheck is card()'s (lib/card.sh), read there after the fit
landturn() { # <the card's pid, or empty: land() alone> <land()'s arguments>
  local wt=$4 old fs o rc pid tm k nc refitpid=$1
  t=$(locked land "${@:2}") && return 0
  refitpid=''; [ "$t" = "$REFIT" ] || return 1
  old=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || { locked turnfree "$2"; t=$STALE; return 1; }
  betweenstart "$2" "$3" fit; fs=$SECONDS; o=$(claimpy move "$wt" "refs/heads/$BRANCH" "$old" 2>&1); rc=$?
  case $rc in
    0) fitrec "$2" "$3" ok clean "$fs" ;;
    3) parsecheck=1; fitrec "$2" "$3" ok threeway "$fs" ;;
    *) locked turnfree "$2"; t=$STALE
      o=$(git -C "$wt" reset -q --hard "$old" 2>&1 && git -C "$wt" apply --index "$wt.patch" 2>&1) && { rm -f "$wt.base"; return 1; }
      block "$2" "$3" "$wt" "land: the engine could not put the change of the card back in the worktree:${o:0:300}"; return 2 ;;
  esac
  # The checks in the background, beside a timer of TURNCHECKSEC: the first to end decides. A bash before 5.3 takes a
  # job that ended off its job table, and `wait -n` then waits for the other: each wait first looks that both run.
  # While they run the card counts against the cap: its land step's <worktree>.nocap goes (capmark(), lib/run.sh), and
  # comes back once they passed, for its landing and the filing after it. Bug: with the mark there, the loop started
  # another card past the cap while this one ran its checks. The loop may have given its slot to another card already:
  # it asks for room (capask(), lib/cardland.sh) and its checks start once it has it, within the same limit. Bug: it
  # ran them beside the card that took its slot, two cards at work under a cap of one.
  nc=''; [ ! -e "$wt.nocap" ] || { nc=1; rm -f "$wt.nocap"; capask "$3" "$wt"; }
  ( while [ -e "$wt.capheld" ]; do sleep "$LIVE"; done; turnchecks "$2" "$3" "$wt" "$rc" ) < /dev/null > /dev/null 2>&1 8>&- & pid=$!
  sleep "$TURNCHECKSEC" > /dev/null 8>&- & tm=$!
  while kill -0 "$pid" 2>/dev/null && kill -0 "$tm" 2>/dev/null; do wait -n "$pid" "$tm" 2>/dev/null || :; done
  if kill -0 "$pid" 2>/dev/null; then
    mapfile -t k < <(tree "$pid"); kill "${k[@]}" 2>/dev/null; wait "$pid" 2>/dev/null; rc=late
    if [ -e "$wt.capheld" ]; then
      rm -f "$wt.capheld"
      echo "conveyor: card $2: it found no room under the card cap within ${TURNCHECKSEC}s in its landing turn: it gives the turn back and waits for room"
    else echo "conveyor: card $2: its checks on main as it is now ran past ${TURNCHECKSEC}s in its landing turn: it gives the turn back and runs them again"; fi
  else wait "$pid"; rc=$?; fi
  kill "$tm" 2>/dev/null; wait "$tm" 2>/dev/null
  [ "$rc" = 0 ] || { locked turnfree "$2"; if [ "$rc" = late ]; then t=$STALE; else t=$REFITNO; fi; return 1; }
  [ -z "$nc" ] || capmark "$2" land
  t=$(locked land "${@:2}") && return 0
  locked turnfree "$2"; return 1
}
# landturn()'s checks on the fitted change at <worktree>: 0 when each passed or stands. A lint run that does not pass
# takes away <worktree>.linted, so the landing gate runs it again.
turnchecks() { # <card> <issue> <worktree> <the move's exit: 3 after a three-way merge>
  local l o base rc
  if lintrule; then
    packget lint l || return 1
    if [ -n "$l" ] && ! lintstands "$3" "$l"; then
      base=$(git -C "$3" rev-parse -q --verify HEAD) && o=$(mktemp) || return 1
      betweenstart "$1" "$2" lint; lintrun "$3" "$base" "$1" "$o"; rc=$?; lintline "$1" "$2" "$o" $rc land; rm -f "$o"
      [ $rc = 0 ] || { rm -f "$3.linted"; return 1; }
      lintpassed "$3" "$base" "$l"
    fi
  fi
  [ "$4" != 3 ] || parses "$3" > /dev/null || return 1
  checks "$3" > /dev/null && treecheck "$3" > /dev/null
}
# The landing turn (land.turn: {card, pid}) is read and written in pylib/claim/state.py: a turn counts while its card's
# process runs and its claim is there.
claimread() { PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state read "$CARDS" "$1"; } # <path>: prints compact claim JSON, empty if missing; fails if unsafe/corrupt
turnon() { PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state turnon "$CARDS"; } # prints the card that has the landing turn; exit 1 when none, 3 when unsafe/corrupt
turntake() { PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state turntake "$CARDS" "$1" "$2"; } # <card> <the card's pid>; under the lock: fails when another card has the turn
turnfree() { PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state turnfree "$CARDS" "$1"; } # <card>; under the lock
# The order of the cards that wait on the files of <card>, fixed as <card> starts its Test step (cardtest(),
# lib/cardland.sh; the owner, 2026-11-25: cards that depend on each other wait their turn). Each live claim that waits on
# <card> (on, claim()) for its files (not turn), with no place in the order yet (after), joins the order: of those,
# the earlier in the control record's order first, then the older pick. Each lands after the last card before it in
# the order that shares a file with it, else after <card>. Its claim then names the card it lands after (after), and
# claim() keeps it waiting on that card while that card has a live claim on one of its files. A card that starts its
# Test step again (after a fix round) adds the cards that came to wait on it since. A waiting card that is ready gets
# no place in the order (the owner, 2026-11-27: a ready card lands first): its tests passed on the change it holds and
# that change fits main (readysince(), ready()), it is of <card>'s rank in the control record's order, and the tests
# of <card> have not passed on its change, or passed later. At its next claim it goes past <card> (claim(): fit()).
# Under the lock. The cards that wait on <card> and the order are read and written in pylib/claim/state.py (waiting,
# orderfix); here, when the tests of <card> and of each waiting card that is ready passed (readysince()): rdy
# "<card>\t<since>" lines.
orderfix() { # <card>
  local w c ord s ms rdy
  w=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state waiting "$CARDS" "$1") || return 1
  [ -n "$w" ] || return 0
  ord=$(ctl 2>/dev/null) && ord=$(jq -c '.order // [] | arrays' <<<"$ord") && [ -n "$ord" ] || ord='[]'
  ms=$(readysince "$CARDS/$1") || ms=''
  rdy=$(while read -r c; do s=$(readysince "$CARDS/$c") && ready "$CARDS/$c" && printf '%s\t%s\n' "$c" "$s"; done <<<"$w")
  # The card records read first: a read that failed would read as no card picked, and fix a wrong order.
  w=$(stdb ask lines cards) || return 1
  printf '%s\n' "$w" | PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state orderfix "$CARDS" "$1" "$ord" "$ms" "$rdy"
}
# A card at its land step waits while another card has the landing turn, as for a release run (releasewait(),
# lib/push.sh): a start line of its land step marked waitFor: turn, its live record naming that card (waits.on: the
# Board's step line says "waiting on #<its issue>", as for a wait at a claim), brought up to date as it waits, and
# <worktree>.idle standing. Its seconds are noted as the wait turn (waitnote(), lib/records.sh).
landwait() { # <card> <issue> <worktree>
  local at o ws rc
  o=$(turnon); rc=$?
  [ $rc = 0 ] && [ "$o" != "$1" ] || { [ $rc -le 1 ] && return 0 || return $rc; }
  record "$1" "$2" start ok '{"of":"land","waitFor":"turn"}'
  at=$(date -u +%FT%TZ) ws=$SECONDS
  while o=$(turnon); rc=$?; [ $rc = 0 ] && [ "$o" != "$1" ]; do
    jq -cn --arg at "$at" --arg o "$o" '{step: "land", at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null, waits: {on: $o, paths: []},
      action: "waiting for card \($o) to land first: it has the landing turn, as it lands first"}' > "$3.live.tmp" 2>/dev/null && mv -f "$3.live.tmp" "$3.live"
    : > "$3.idle"; sleep "$LIVE"
  done
  rm -f "$3.live" "$3.idle"
  [ $((SECONDS - ws)) = 0 ] || waitnote "$1" turn "$((SECONDS - ws))" || :
  [ $rc -le 1 ] || return $rc
}
# The landing holds its share of RELLANDING (holdtake(), lib/push.sh) throughout, so a release run that begins
# meanwhile waits for it to end before its suite reads main.
land() { # <card> <issue> <worktree> <commit message> [extra json for the landed line]
  local hk rc
  holdtake; rc=$?
  [ $rc = 0 ] || { if [ $rc = 1 ]; then echo "$RELHELD"; else echo "the release hold could not be made; nothing was landed"; fi; return 1; }
  hk=$RELHOLDFD
  landone "$@" {hk}>&-; rc=$?; exec {hk}>&-; return $rc
}
landone() { # <the arguments of land()>
  local err sha l p base want x h tn trc cl o cw wv='' paths=() # wv: its commit when the push reads it as waived
  # Another card has the landing turn (turnon()): this one does not land before it.
  # Fail closed when land.turn or its claim is unsafe or corrupt (exit > 1).
  tn=$(turnon); trc=$?
  case $trc in
    0) [ "$tn" = "$1" ] || { echo "$TURNHELD"; return 1; } ;;
    1) ;;
    *) echo "cannot read the landing turn; nothing was landed"; return 1 ;;
  esac
  # A main-red fix card that went on as other open cards held each case it still fails (redt, redout: cardfailed(),
  # lib/cardland.sh) asks again here, under the records' lock that `conveyor.sh shut` and redreplaced()
  # (lib/bugproof.sh) take to close a card: one of those cards may have closed while it waited to land, main
  # unchanged, and then no card is left to fix the case (REDGONE). Bug: asked before its waits, or not at all, it
  # landed with no card that held the case.
  [ -z "${redt:-}" ] || redelse "$1" "$2" '' "$redt" "${redout:-null}" > /dev/null || { echo "$REDGONE"; return 1; }
  onmain() { [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] || { echo "main's checkout is not on the $BRANCH branch; nothing was landed"; return 1; }; }
  # A checkout set to bare (core.bare=true) fails each git command that needs a work tree (status, diff, merge), so it is named as that, first (#254).
  [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || { echo "$NOTWORK"; return 1; }
  onmain && base=$(git rev-parse "refs/heads/$BRANCH") || return 1
  x=${5:-}; [ -n "$x" ] || x='{}'
  cl=$(claimread "$3.claim") || { echo "cannot read the card's claim; nothing was landed"; return 1; }
  [ -z "$cl" ] || ! jq -e '.passed == true' <<<"$cl" >/dev/null 2>&1 || { echo "$PASSED"; return 1; }
  # testedits: what it did to the test files main had (testedits(), lib/testfiles.sh), when it changed any.
  x=$(jq -c --argjson d "$(diffsize "$3")" --argjson e "$(ending)" --argjson te "$(testedits "$3")" \
    '. + {diff: $d} + $e + if $te == [] then {} else {testedits: $te} end' <<<"$x") \
    || { echo "cannot read the card's diff"; return 1; }
  o='[]'; [ "$2" = 0 ] || o=$(dwopen "$1") || { echo "$o; nothing was landed"; return 1; }
  if [ "$o" != '[]' ]; then
    x=$(jq -c --argjson o "$o" '. + {notes: $o}' <<<"$x") \
      || { echo "cannot record the Done-when items for card $1; nothing was landed"; return 1; }
  fi
  git -C "$3" diff --cached --binary --no-renames > "$3.patch" && printf '%s\n' "$4" > "$3.msg" \
    && mapfile -d '' paths < <(git -C "$3" diff --cached --name-only --no-renames -z) || { echo "cannot read the card's diff"; return 1; }
  p=$(cardpatch "$3") # read before the private index is named: cardpatch() reads the worktree's own
  want=$(export GIT_INDEX_FILE="$3.index"; git read-tree "$base" && fits "$3.patch" "$p" 2>&1 && git write-tree) \
    || { echo "rebase onto main conflicts: ${want:0:600}"; return 1; }
  want=${want##*$'\n'} # the tree id alone: what git apply printed on success (a new blank line at EOF, a clean three-way merge) comes first
  # Main moved since its checks and tests ran. A card that landturn() lands (refitpid), its tests passed on the change
  # it holds (testedhere()), which fits main's tip (want, above), takes the landing turn here, under the same lock,
  # so main stays where that fit was made (REFIT). A split part whose parent has hidden.json (hiddenpart(), lib/hidden.sh)
  # or a card under a CONVEYOR_PUSH_GATE pre-push hook (pushgatehook(), lib/contract.sh) is refused as STALE so
  # cardlanding() settles onto main and runs those checks there. Any other: STALE.
  [ "$(git -C "$3" rev-parse HEAD 2>/dev/null)" = "$base" ] || { if [ -n "${refitpid:-}" ] && ! hiddenpart "${issue:-}" > /dev/null && ! pushgatehook > /dev/null && testedhere "$3" && turntake "$1" "$refitpid"; then echo "$REFIT"; else echo "$STALE"; fi; return 1; }
  # Exit 1 with nothing on stderr is a change; any other failure is git's own error, never read as a change.
  err=$(git diff --quiet "$base" -- "${paths[@]}" 2>&1); h=$?
  [ $h = 0 ] || { if [ $h = 1 ] && [ -z "$err" ]; then echo "main checkout has changes of its own to the card's files"
    else echo "cannot check main's checkout for changes of its own: git diff failed (exit $h): ${err:0:600}"; fi; return 1; }
  err=$(export GIT_INDEX_FILE="$3.index"; commithook pre-commit 2>&1 && commithook commit-msg "$3.msg" 2>&1); h=$? # commithook(): lib/push.sh
  [ $h = 0 ] || { echo "commit refused: ${err:0:600}"; return 1; }
  [ "$(GIT_INDEX_FILE="$3.index" git write-tree)" = "$want" ] || { echo "main's hooks changed what would be committed: it is not exactly the reviewed diff; it needs $OWNER"; return 1; }
  sha=$(git commit-tree "$want" -p "$base" -F "$3.msg") || { echo "cannot make the commit object"; return 1; }
  # The persisted-contract check (contractrange(), lib/contract.sh) on the commit that lands, as main's pre-push hook
  # runs it (from each base a push can start at). A refusal or a check that cannot run lands nothing, and the card is
  # no longer ready; it goes back to its landing gate (contractgate(), from cardland(), lib/cardland.sh). A card whose
  # refusal the owner waived at its landing gate (contractWaived, contractgate()) runs it with its commit given as
  # waived (wv), as the push's check reads it: its landed line keeps the mark (waivedlanded, jq/reviewed.jq), and the
  # owner's reason in its reason too (CONTRACTWAIVED). Bug: the line kept the reason alone, so a push whose range held
  # that commit refused it. Bug: a waived card ran no check, so it landed on an unpushed, unwaived writer that its
  # change gave a reader, and the push refused that writer.
  cw=$(jq -r '.contractWaived | strings' <<<"$x") && x=$(jq -c --arg w "$cw" --arg t "$CONTRACTWAIVED" 'del(.contractWaived)
    + if $w == "" then {} else {contractWaived: $w, reason: ([.reason | strings | select(. != "")] + [$t + $w] | join("; "))} end' <<<"$x") \
    || { echo "cannot read the card's landed line"; return 1; }
  [ -z "$cw" ] || wv=$sha
  contractrange . "$base" "$sha" "$wv" || { readyrm "$3"; echo "$CONTRACTNO$1's change on the commit it would land on, or could not run; nothing was landed: ${CONTRACT_OUT:0:600}"; return 1; }
  p=false; ! product "$sha" || p=true
  x=$(jq -c --arg s "$sha" --argjson p "$p" '. + {sha: $s, product: $p}' <<<"$x")
  x=$(hiddenlanded "$1" "$base" "$sha" <<<"$x") # landedDiffers: the change that lands is not the one its hidden tests ran on (lib/hidden.sh)
  onmain && [ "$(git rev-parse "refs/heads/$BRANCH")" = "$base" ] || { echo "main moved during the landing; nothing was landed"; return 1; }
  err=$(git diff --binary --no-renames "$base" "$sha" | git apply --index 2>&1) || { echo "rebase onto main conflicts: ${err:0:600}"; return 1; }
  git update-ref -m "conveyor $1" "refs/heads/$BRANCH" "$sha" "$base" \
    || { echo "main moved during the landing; nothing was landed, and the card's change is left in main's checkout for $OWNER to sort out"; return 1; }
  turnfree "$1"
  l=$(line "$1" "$2" landed ok "$x") && append "$l" || { echo "landed as $sha but the record line failed"; return 1; }
  # Its issue's attempts record ends with the landing (landgone(), lib/attempts.sh); for a card whose landed line has
  # filing, after landfile() (lib/cardland.sh) filed its follow-ups.
  jq -e '.filing == true' <<<"$x" > /dev/null 2>&1 || landgone "$2" "$1"
}
