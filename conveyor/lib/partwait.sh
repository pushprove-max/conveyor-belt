# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
[ -n "${DWUNMETJQ:-}" ] || . "${BASH_SOURCE[0]%/*}/dwunmet.sh" || return 1 # DWUNMETJQ
# A card with no GitHub issue (a split part, say) whose `Depends on:` line names a sibling card of the record of such
# cards (TACARDS, lib/testaction.sh) that ended shut or closed with no landed line (#1891). The pick (testpick()) waits
# on a dependency until it lands (TADONE), and a shut card never writes a landed line, so the wait had no end and no
# sign. Here the part is blocked once, for the owner, with the reason PARTSHUT names, and its blocked line names the
# sibling's card as waitsOn. A retry of the sibling (`retry <sibling>`, or Retry of the part, which retries the
# sibling: retry(), lib/issues.sh) gives the part back, so it waits on the sibling again; so does the sibling's landing
# by another road (partfree()). A sibling whose lines do not read is not known to be shut: the part waits, as before.
# The entry keeps each card blocked so in depBlocks: such a card never built, so it uses up none of the part's tries
# (testpick()'s first retry, TCRETRY).
# The line an amended part's body has before its `## Done when` heading (partamend(), partrestore()), so its prompt
# names where its scope came from: the amend at <time>, whose amend line on split card <card> keeps the split's items. A
# part never amended names the split in its body's first line.
PARTNOTE='def partnote($t; $c): "Scope: the Done when section below is the amend of \($t), in place of the split'"'"'s items; the amend line of card \($c) in the card records keeps the items it replaced.";'
PARTNOTEAT='Scope: the Done when section below is the amend of '

# Under the record's lock (testpick()), with the card records read (testpick()'s have): each part not picked yet, not
# held, that waits on a sibling (by its own `Depends on:` line, or a review follow-up by its parent issue's: pdeps,
# tcparents()) whose card's last line is a closed or shut one and that has no landed line, is given a
# card (its entry's id, else a new one, as testpick() picks, also kept in its depBlocks) with a picked line and one blocked line. Prints the cards
# json with those cards set; when a part cannot be blocked, the cards json as it is then, and the part waits.
partshut() { # <the record's cards json> <the card lines read, one a line>
  local rec=$1 w i k why c l fu
  w=$(printf '%s\n%s\n' "$1" "$2" | jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$DEPS"'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | ($l | map(select('"$TADONE"') | .card) | INDEX(.)) as $landed | ($l | map(.card | strings) | INDEX(.)) as $have
    | ($l | map(select(.card | type == "string")) | group_by(.card) | map({key: .[0].card, value: last.step}) | from_entries) as $last
    | def sib($d): first($r[] | . as $e | select($d | IN($e.id, $e.card, ($e.was // [])[]))) // null;
    $r | to_entries[] | select((.value.held | not) and (.value.card == null or $have[.value.card] == null)) | .key as $i
    | first(.value | .body = (.body // "") + "\n" + (.pdeps // "") | carddeps[] | sib(.) | select(. != null and (.card | type) == "string" and $landed[.card] == null and ($last[.card] // "" | IN("closed", "shut")))) // empty
    | [$i, .card, "waits on \(.card) (\(.title // "no title")), which was shut without landing: retry the sibling, or shut this part"] | @tsv') \
    || { echo "conveyor: the cards that wait on a shut sibling could not be read; they wait" >&2; printf '%s' "$rec"; return 0; }
  while IFS=$'\t' read -r i k why; do
    [ -n "$i" ] || continue
    fu=$(fupickfields "$rec" "$i") || { echo "conveyor: the root issue of entry $i could not be read; it was not blocked" >&2; continue; }
    c=$(jq -r --argjson i "$i" '.[$i] | select(.card == null) | .id // empty' <<<"$rec")
    if [ -z "$c" ] || [ -n "$(stdb ask card "$c")" ] || [ "$(stdb ask hascard retried "$c")" = true ]; then c=$(tcfree "$rec"); fi
    # The record names the card first: a blocked line with no entry naming it would leave the part to be blocked again.
    l='.[$i] |= ((if .card == null then . else .was = (.was // []) + [.card] end) | .card = $c | .depBlocks = (.depBlocks // []) + [$c])'
    jq -c --argjson i "$i" --arg c "$c" "{cards: (.cards | $l)}" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
      && rec=$(jq -c --argjson i "$i" --arg c "$c" "$l" <<<"$rec") \
      && l=$(line "$c" 0 picked ok "$(jq -c --argjson i "$i" --arg fu "${FOLLOWUP:-}" --argjson fuf "$fu" "$CARDKIND"'.[$i] | {title, origin: cardorigin($fu)} + (if .file != null then {testFile: .file} else {noIssue: (.label // "Card")} end) + (if .id | type == "string" then {entry: .id} else {} end) + $fuf' <<<"$rec")") \
      && append "$l" && l=$(line "$c" 0 blocked ok "$(jq -cn --arg r "$why" --arg k "$k" '{reason: $r, waitsOn: $k}')") && append "$l" \
      && echo "conveyor: card $c $why" >&2 \
      || { rm -f "$TACARDS.new"; echo "conveyor: card $c waits on $k, which was shut without landing, but could not be blocked" >&2; }
  done <<<"$w"
  printf '%s' "$rec"
}
partfreed() { # <card>
  echo "conveyor: card $1 no longer waits on a shut sibling and is given back" >&2
}
# Under the record's lock (testpick()), before partshut(), with the card records read: each part blocked waiting on a
# sibling (partshut()) now done (TADONE), by its own card or by one its entry took after it (a branch
# landed by hand as the sibling: `land-branch`, slicetake(), lib/lane.sh), is given back (retry()), so this pick
# can take it: no retry of the sibling comes to give it back. With [look] (testpick() asked to look only, outside the
# lock), none is given back, but each is read as given back, as the pick under the lock would read it. Prints the card
# lines read without the lines of the parts given back; when the records cannot be read, the lines as they are given.
# A landed line whose commit main does not hold (offlanded(), lib/lane.sh) is no landing, as testpick() reads it. Bug:
# with push off and defaultBranch set to a branch from before the sibling landed, the part was given back. <off>, those
# commits as testpick() read them for this pick, so they are read once; not given (tcback()): read here. They go to jq
# in a file: Linux refuses an argument over 128 KiB, and a long off-main history passes it.
partfree() { # <the record's cards json> <the card lines read, one a line> [look] [<off>]
  local f c off=''
  local -a b=()
  # Read only when a line waits on a sibling: no process starts on a pick with none.
  if [ $# -ge 4 ]; then off=$4
  else [[ $2 != *'"waitsOn"'* ]] || ! declare -F offlanded >/dev/null || off=$(offlanded <<<"$2") || off=''; fi
  f=$(printf '%s\n%s\n' "$1" "$2" | jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --rawfile off <(printf '%s' "$off") "$TALANDED"'input | fromjson as $r | [inputs | fromjson? | objects] as $l
    | talanded($l; $off) as $landed
    | ($l | map(select((.card | type) == "string" and (.step | IN("landed", "closed", "blocked", "pushed")))) | group_by(.card) | map({key: .[0].card, value: last}) | from_entries) as $end
    | $r[] | .card | strings | . as $c | $end[$c] | select(. != null and .step == "blocked" and (.waitsOn | type) == "string")
    | .waitsOn as $d | select($landed[(first($r[] | . as $e | select($d | IN($e.id, $e.card, ($e.was // [])[]))) | .card) // $d] != null) | $c') \
    || { echo "conveyor: the cards blocked on a shut sibling could not be read; they stay blocked" >&2; printf '%s' "$2"; return 0; }
  for c in $f; do
    if [ -n "${3:-}" ] || DEPBACK=1 retry "$c" > /dev/null; then b+=("$c"); [ -n "${3:-}" ] || partfreed "$c"
    else echo "conveyor: the sibling is done but card $c could not be given back. Retry it with \`conveyor.sh retry $c\`" >&2; fi
  done
  [ ${#b[@]} != 0 ] && f=$(jq -Rc --args 'fromjson? | objects | select(.card | IN($ARGS.positional[]) | not)' "${b[@]}" <<<"$2") || f=$2
  printf '%s' "$f"
}
# A jq def: cardends, the last end line (landed, closed, blocked or pushed) of each card of the card lines on jq's
# input, by card (tcfirst() and umbrellagate(), below; tcback(), lib/testaction.sh); cardendsof($l), the same of the
# card lines $l (splitflight(), below).
CARDENDS='def cardendsof($l): [$l[] | select(.step | IN("landed", "closed", "blocked", "pushed"))] | group_by(.card) | map({key: .[0].card, value: last}) | from_entries;
  def cardends: cardendsof([inputs | fromjson? | objects]); '
# The cards testpick() gives back with no one asked (TCRETRY below, its reason), one a line: each card of an entry of
# <the record's cards json> blocked the first time (its entry has no card given back, but those blocked waiting on a
# shut sibling, depBlocks), not stopped for the owner's yes nor waiting on the owner (ASKSOWNER, NEEDSOWNER), nor on a
# sibling (waitsOn or a landing dependency), nor stopped at a dollar limit (USDSTOPAT, usdstop()'s reason, lib/records.sh: a retry would
# start a new card budget, #2935), nor stopped by a shut that has not written its closed line yet (OWNSHUT, ENGSHUT);
# with <keep> a json list, only a card whose entry's id or card it names.
# The pick's commit treats each card named here as given back. Leave out cards whose process is still ending
# (cardsending()) and issue-0 land-branch cards whose branch is gone and that have no kept patch (branchback()).
# retry() refuses both.
tcfirst() { # <the record's cards json> <the card lines read, one a line> <keep: a json list, or null>
  local f e c candidates lines br k
  f=$(printf '%s\n%s\n' "$1" "$2" | jq -Rrn --arg yes "$YES" --arg lintyes "$LINTYES" --arg asks "$ASKSOWNER" --arg need "$NEEDSOWNER" --arg usd "$USDSTOPAT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --argjson keep "$3" "$CARDENDS$DWUNMETJQ"'input | fromjson as $r | [inputs | fromjson? | objects] as $all | cardendsof($all) as $end
    | $r[] | select(.card != null and ((.was // []) - (.depBlocks // [])) == []) | select($keep == null or ([.id, .card] | any(IN($keep[])))) | .card as $c | $end[$c]
    | select(. != null and .step == "blocked" and .waitsOn == null and .class != "landing dependency" and ((.reason // "") | startswith($yes) or startswith($lintyes) or startswith($own) or startswith($eng) or (sub("^[a-z-]+: "; "") | startswith($asks) or startswith($need) or startswith($usd)) | not))
    | ([$all[] | select(.card == $c and .step == "fix" and (.doneWhen.failed | type) == "array")] | last // null) as $dw
    | select((dwunmetids(.reason; $dw) | length) == 0) | .card') || return 1
  [ -n "$f" ] || return 0
  # shellcheck disable=SC2086 # f: card ids, one a line, with no space
  candidates=$(jq -Rc --args 'fromjson? | objects | select(.card | IN($ARGS.positional[]))' $f <<<"$2") || return 1
  e=$(cardsending <<<"$candidates" | cut -f1) || return 1
  for c in $f; do
    [[ $'\n'$e$'\n' != *$'\n'"$c"$'\n'* ]] || continue
    lines=$(jq -c --arg c "$c" 'select(.card == $c)' <<<"$candidates") || return 1
    br=$(cardbranch "$lines") || return 1
    if [ -n "$br" ]; then
      k=$(keptof "$lines") || return 1
      keptpatch "$c" "$k" || branchtip "$br" >/dev/null || continue
    fi
    printf '%s\n' "$c"
  done
}
# The cards of the card lines on its input whose process still runs, as "<card>\t<pid>" lines: a card's process is the
# pid, with its start time, of its last worktree line (p_alive(), lib/portable.sh). A blocked card's process can still
# be ending, keeping its work from its worktree: retry() (lib/issues.sh) refuses such a card (#585), tcfirst() names none.
cardsending() {
  jq -Rrn '[inputs | fromjson? | objects] | group_by(.card)[] | map(select(.step == "worktree" and (.pid | type) == "number")) | last | select(.)
    | "\(.card)\t\(.pid)\t\(.started // "")"' | while IFS=$'\t' read -r c p t; do ! p_alive "$p" "$t" || printf '%s\t%s\n' "$c" "$p"; done
}
# The process of each open card on its input (card lines; open: none of its lines is a landed, pushed, closed or blocked
# one), for retry()'s refusal (lib/issues.sh): "card <card>: pid <pid>", the pid of its last worktree line, or before
# that line, of the start line of its split judge (splitpid(), lib/slices.sh), then, while that process runs
# (p_alive()), one line for each process under it (tree(), lib/run.sh): "  pid <pid>: <its command line, cut to 120
# characters>". A process that ended between the two looks is left out. The line read is the one stuckcard()
# (lib/run.sh) reads: the last such line with a pid and a start time (PIDLINE, lib/records.sh).
cardprocs() {
  local c p t k a
  jq -Rrn "$PIDLINE"'[inputs | fromjson? | objects] | group_by(.card)[] | select(all(.step | IN("landed", "pushed", "closed", "blocked") | not))
    | pidline as $w | "\(.[0].card)\t\($w.pid // "")\t\($w.started // "")"' | while IFS=$'\t' read -r c p t; do
    [[ $p =~ ^[1-9][0-9]*$ ]] || { printf 'card %s: no pid in its lines\n' "$c"; continue; }
    p_alive "$p" "$t" || { printf 'card %s: pid %s, not running\n' "$c" "$p"; continue; }
    printf 'card %s: pid %s\n' "$c" "$p"
    for k in $(tree "$p" | tail -n +2); do a=$(ps -ww -o args= -p "$k" 2>/dev/null) && printf '  pid %s: %s\n' "$k" "${a:0:120}"; done
  done
}
TCRETRY='retried once with its kept work: a card with no GitHub issue is tried again once before it goes to the owner'
tcretry() { TACARDSHELD=1 RETRYWHY=$TCRETRY retry "$1" > /dev/null 2>&1 && echo "conveyor: card $1: $TCRETRY" >&2; } # <card>: a card of tcfirst() given back, under the records' lock and the record's
# The `Depends on:` lines of the parent issue of each review follow-up testpick() may pick (an entry not held, with a
# parent and the label "Review follow-up of ...", whose card has not landed: one given back is picked again): a follow-up has no issue body of
# its own to carry the line, so it waits on each open issue and each card not landed its parent's lines name, as the parent would. They are read
# at each pick, so a line the owner adds to the parent after the follow-up was filed holds it. An open parent's body is
# the one the pick's open issues have. Closed parents' lines last five minutes. Prints the record, each such entry with pdeps
# (those lines), or with punread "bad" (invalid `Depends on:` line) or punread true (unreadable) when its parent's lines are anything but text; no other entry has
# either. Each entry of the record comes out once, in its place: testpick() saves the record it prints and picks by
# index, so a dropped entry would be lost for good. Fails when one would not.
tcparents() { # <the record's cards json> <the open issues json> <the card lines read, one a line>
  local s rc
  s=$(parentlines "$@" bad); rc=$? # 3: a question of GitHub got no answer, its parents read as unread (parentbodies())
  [ "$rc" = 0 ] || [ "$rc" = 3 ] || return 1
  jq -c --argjson s "$s" "$PARENTDEPS"'. as $r | parentdeps($s; if type == "string" then {pdeps: .} elif . == false then {punread: "bad"} else {punread: true} end)
    | if length == ($r | length) then . else error("the record of cards lost an entry") end' <<<"$1"
}
# Of the record tcparents() printed, the `Depends on:` lines of each parent read (pdeps), {"<parent>": <lines>}, and
# false for a parent whose body was read and held an invalid `Depends on:` line (punread "bad"), in
# PICKPARENTS (lib/paths.sh), for the idle turn's check (pickfar(), lib/turns.sh): a closed parent's lines are asked
# of GitHub at the pick alone, so no pick input holds them. A parent whose lines could not be read is left out. A file
# that cannot be written is left as it was: pickfar() reads a parent it lacks as maybe waiting.
tcparentskeep() { # <tcparents()'s record>
  { jq -c '[.[] | if (.pdeps | type) == "string" then {key: (.parent | tostring), value: .pdeps} elif .punread == "bad" then {key: (.parent | tostring), value: false} else empty end] | from_entries' <<<"$1" > "$PICKPARENTS.new" \
    && mv -f "$PICKPARENTS.new" "$PICKPARENTS"; } 2>/dev/null || rm -f "$PICKPARENTS.new"
}
# parentdeps($s; f): the record's cards with their parent's lines: each entry without pdeps and punread, and a review
# follow-up whose parent issue $s has a value for (by its number as text) with the fields f makes of that value. The
# one rule of which entries take their parent's lines, for tcparents() above and tcback() (lib/testaction.sh).
PARENTDEPS='def parentdeps($s; f): map(del(.pdeps, .punread) | (.parent | tostring) as $k
  | if ((.label | strings) // "" | startswith("Review follow-up of ")) and ($s | has($k)) then . + ($s[$k] | f) else . end); '
# A review follow-up of issue #N fixes findings in the files that #N's cards changed, which a split part of #N changes
# too: it waits while a split part of #N is in flight or ready, so it does not build beside one and wait at its landing.
# splitflight($l): of the card lines $l, {"<N>": [card ids]} of each card whose picked line has noIssue "Split part of
# #N" and that has no landed, pushed, closed (a shut too) or blocked line: a blocked or shut part can wait on the owner
# for any time, so it holds nothing. splitwait($sf; $ok): of an entry of the record, the card ids it waits on so: for a
# review follow-up (a number parent N, a label "Review follow-up of ..."), the cards of #N in $sf and the ids of the
# entries $ok (to_entries of those testpick() can pick now: not held, their own waits met) labeled "Split part of #N";
# [] for any other entry. No model call: testpick() (lib/testaction.sh) reads both at each pick, as the snapshot's
# queue does (tcqueue(), pylib/snapshot/cards.py). A follow-up never waits on another follow-up, nor on another issue's cards.
# shellcheck disable=SC2034 # used in lib/testaction.sh (testpick())
SPLITWAIT=$CARDENDS'def splitflight($l): cardendsof([$l[] | select((.card | type) == "string")]) as $end
    | [$l[] | select(.step == "picked" and (.card | type) == "string" and $end[.card] == null)
      | (.noIssue | strings | capture("^Split part of #(?<n>[1-9][0-9]*)$").n) as $n | {n: $n, c: .card}]
    | group_by(.n) | map({key: .[0].n, value: (map(.c) | unique)}) | from_entries;
  def splitwait($sf; $ok): if (.parent | type) == "number" and ((.label | strings) // "" | startswith("Review follow-up of ")) then
      "Split part of #\(.parent)" as $p | (($sf[.parent | tostring] // []) + [$ok[] | .value | select(.label == $p) | .id | strings]) | unique
    else [] end; '
# One GraphQL question of this repository's issues, `i<n>: issue(number: <n>) { <fields> }` each: GitHub's answer as
# gh prints it, {"data": {"repository": {"i<n>": {...}}}}, an issue it cannot give null with an error beside; nothing
# when the question failed. Its callers batch 100 issues a question. The question may take <seconds> (30 when not given).
issuesask() { # <the issue fields of one question> [seconds]
  gh_run --timeout "${2:-30}" api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { repository(owner: \$owner, name: \$repo) {$1 } }" 2>/dev/null
}
# The <fields> of each issue of <numbers> as GitHub gives them, {"<n>": {<fields>}}: asked with issuesask() in one
# question for each 100 distinct issues, not one `gh issue view` each (#3202), each question and read under <seconds>.
# An issue the answer gives no object for (a question that failed, or null with an error beside it) is read alone with
# `gh issue view`, and so is one issue asked alone; an issue neither read gives is left out, for the caller to say.
issuesread() { # <the fields, as `state closedAt`> <seconds> <the issue numbers, one a line>
  local n i=0 q a r out='{}' j; local -a ns=() asks=()
  mapfile -t ns < <(jq -Rrn '[inputs | tonumber? | select(. >= 1 and . == floor)] | unique[]' <<<"$3")
  if [ "${#ns[@]}" -gt 1 ]; then
    for n in "${ns[@]}"; do asks[i / 100]+=" i$n: issue(number: $n) { $1 }"; i=$((i + 1)); done
    for q in "${asks[@]}"; do
      a=$(issuesask "$q" "$2")
      # The answers reach jq by file and on stdin: Linux refuses one argument over 128 KiB (issue bodies).
      r=$(jq -c --slurpfile o <(printf '%s' "$out") '$o[0] + (.data.repository | objects
        | with_entries(select((.key | test("^i[1-9][0-9]*$")) and (.value | type) == "object") | .key |= .[1:]))' <<<"${a:-null}" 2>/dev/null) \
        && [ -n "$r" ] && out=$r
    done
  fi
  for n in $(jq -r --slurpfile o <(printf '%s' "$out") '.[] | tostring | select($o[0][.] == null)' <<<"[$(IFS=,; printf '%s' "${ns[*]}")]"); do
    j=$(gh_run --timeout "$2" issue view "$n" --json "${1// /,}" < /dev/null 2>/dev/null | jq -ce 'objects' 2>/dev/null) \
      && r=$(jq -c --arg n "$n" --slurpfile j <(printf '%s' "$j") '.[$n] = $j[0]' <<<"$out") && out=$r
  done
  printf '%s\n' "$out"
}
# The issues of the blocked cards that GitHub says are closed (turnask(), lib/run.sh), one a line. An issue in the open
# list is open and is not asked again; the others are asked in one GraphQL question for each 100 of
# them, not one `gh issue view` each, as parentbodies() below. Only an answer of closed: true counts: an issue the
# answer lacks (deleted, a pull request) or a question that failed is no answer, so it is not printed.
closedissues() { # <the issue numbers, one a line> <the open issues read for this check, a json list, or '' when none was read>
  local n i=0 q; local -a asks=()
  for n in $(jq -Rrn --slurpfile o <(printf '%s' "${2:-[]}") '($o[0] // [] | map(.number)) as $o | inputs | tonumber? | select(. >= 1 and (IN($o[]) | not))' <<<"$1"); do
    asks[i / 100]+=" i$n: issue(number: $n) { closed }"; i=$((i + 1))
  done
  for q in "${asks[@]}"; do
    issuesask "$q" | jq -r '.data.repository | objects | to_entries[] | select((.key | test("^i[1-9][0-9]*$")) and (.value | objects | .closed) == true) | .key[1:]' 2>/dev/null
  done
  return 0
}
# The parent lines tcparents() reads, as {"<parent>": "<its Depends on: lines>"}, for the parent of each review follow-up
# not held whose card has not landed; null for a parent whose body cannot be read, and false (when the fourth argument
# is bad, as tcparents() passes) or null (otherwise) for a parent that has a `Depends on:` line that is not a list of #N
# nor one card id (cardbaddeps, DEPS in lib/prompts.sh, as the issue pick refuses it), each said on stderr naming the
# line. A parent's card id line holds its follow-ups until that card lands, as a line added after the parent was picked
# is not one its own pick waited on. Fails when the record or the card lines cannot be read.
# The bodies of the parents not in the open issues, asked in one GraphQL question for each 100 of them, not one
# `gh issue view` each: about 60 parents read each minute in each project spent the account's hourly GraphQL limit
# (2026-11-30). A parent the answer lacks (deleted, or the question failed) keeps no body, so it is said unread below.
# parentbodies() fails, printing the bodies so far merged with any string bodies that arrived in this batch, when the
# question got no whole answer, and parentlines() then prints its lines all the same and exits 3: the pick reads the
# arrived parents (tcparents()), and a keeper of the last good answer (queuedfarkeep(), lib/snapshot.sh) keeps it. A
# whole answer has a repository object, and each error in it, and each issue it gives as null, is GitHub's NOT_FOUND of
# one issue (deleted, or a pull request): any other error (a resource limit, a timeout) leaves an issue unresolved, so
# the answer is partial. Bugs: a failed or partial question gave {"9":null} with exit 0, which replaced the kept
# cardparents; dropping arrived bodies on a partial question held follow-ups whose parent bodies arrived in that batch.
parentbodies() { # <the bodies so far, {"<n>": "<body>"}> <the issue fields of one question>
  local a m
  a=$(issuesask "$2")
  if m=$(jq -cr --argjson s "$1" '(.data.repository | objects) as $a
    | (.errors // [] | arrays) as $er | [$er[] | select(.type == "NOT_FOUND") | .path | arrays | select(length == 2 and .[0] == "repository") | .[1]] as $nf
    | (if ($er | all(.type == "NOT_FOUND")) and ($a | to_entries | all(.value != null or (.key | IN($nf[])))) then "ok" else "partial" end),
      ($s + ($a | with_entries(select((.value | objects | .body) | strings) | {key: (.key | ltrimstr("i")), value: .value.body})) | tojson)' <<<"${a:-null}" 2>/dev/null) \
    && [ -n "$m" ]; then
    printf '%s\n' "${m#*$'\n'}"
    [ "${m%%$'\n'*}" = ok ]
    return
  fi
  printf '%s\n' "$1"; return 1
}
parentlines() ( # <the record's cards json> <the open issues json> <the card lines read, one a line> [bad]
  local ps p out r='{}' qs='' n=0 miss=''
  ps=$(printf '%s\n%s\n' "$1" "$3" | jq -Rrn --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $r
    | ([inputs | fromjson? | objects | select('"$TADONE"') | .card | strings] | INDEX(.)) as $landed
    | $r[] | select((.held | not) and $landed[.card // ""] == null and ((.label | strings) // "" | startswith("Review follow-up of "))) | .parent | numbers | select(. >= 1)' | sort -un) || return 1
  ps="[${ps//$'\n'/,}]"
  # No review follow-up to read a parent for: the answer, with no jq started (#2563 cut the jq starts of each pick).
  [ "$ps" != '[]' ] || { echo '{}'; return 0; }
  # Self-update and control now use temporary PICKPARENTS files but share the project's cache.
  local file=$ST/parentlines.cache lock now cache='{}' need
  local -a parents
  exec {lock}>>"$file.lock" && flock "$lock" || { echo "conveyor: cannot lock $file" >&2; return 1; }
  now=${CONVEYOR_NOW:-$EPOCHSECONDS}
  if [ -e "$file" ]; then
    cache=$(cat "$file") || return 1
  fi
  need=$(printf '%s\n%s\n' "$2" "$cache" | jq -nr --argjson ps "$ps" --argjson now "$now" '
    input as $o | INDEX($o[]; .number) as $open
    | input | with_entries(select($open[.key] == null and .value.at <= $now and .value.at > ($now - 300)))
    | tojson, (($ps - ($o | map(.number)) - (keys | map(tonumber))) | .[])') || return 1
  mapfile -t parents <<<"$need"
  for p in "${parents[@]:1}"; do
    qs+=" i$p: issue(number: $p) { body }"; n=$((n + 1))
    [ "$n" -lt 100 ] || { r=$(parentbodies "$r" "$qs") || miss=1; qs='' n=0; }
  done
  [ -z "$qs" ] || r=$(parentbodies "$r" "$qs") || miss=1
  # The whole answer in one jq run (#2563): each stderr line on a line of its own (a body's line has no newline), then
  # the answer, last. The open issues and the bodies go on its input, as Linux refuses an argument over 128 KiB.
  out=$(printf '%s\n%s\n%s\n' "$2" "$r" "${parents[0]}" | jq -nr --argjson ps "$ps" --argjson now "$now" --argjson bad "$([ "${4:-}" = bad ] && echo true || echo false)" "$DEPS"'input as $o | input as $fresh | input as $cache
    | (($cache | map_values(.lines)) + $fresh) as $r
    | [$ps[] | . as $p | (first($o[] | select(.number == $p) | {body: (.body // "")}) // ($r[$p | tostring] | strings | {body: .}) // null) as $j
      | if $j == null then {p: $p, say: "conveyor: the Depends on: lines of #\($p) could not be read; its review follow-ups wait"}
        else ($j | cardbaddeps) as $errors | ($errors | badrule) as $b
        | if $b != null then {p: $p, invalid: ($errors | join("\n")), line: (if $bad then false else null end), say: "conveyor: #\($p) has \($b); its review follow-ups wait"}
          else {p: $p, line: ([$j.body | splits("\r?\n") | select(test("^\\s*Depends on:"))] | join("\n"))} end end]
    | (($cache + (map((.p | tostring) as $k | select($fresh[$k] != null)
        | {key: $k, value: {at: $now, lines: (.invalid // .line)}}) | from_entries)) | tojson),
      (.[] | .say | strings), (map({key: (.p | tostring), value: .line}) | from_entries | tojson)') || return 1
  if [ "${out%%$'\n'*}" != "$cache" ]; then
    printf '%s\n' "${out%%$'\n'*}" > "$file.new" && mv -f "$file.new" "$file" || return 1
  fi
  out=${out#*$'\n'}
  [ "${out%$'\n'*}" = "$out" ] || printf '%s\n' "${out%$'\n'*}" >&2
  printf '%s\n' "${out##*$'\n'}"; [ -z "$miss" ] || return 3
)
# The sibling card a part's lines (retry()'s) say it is blocked on (its last end line is a blocked one with waitsOn), or
# nothing: Retry of the part retries that sibling. Nothing while partback() gives the part back.
partsib() { # <the card's lines>
  [ -z "${DEPBACK:-}" ] || return 0
  jq -rs '[.[] | objects | select(.step | IN("landed", "closed", "blocked", "pushed"))] | last | select(. != null and .step == "blocked") | .waitsOn | strings' <<<"$1"
}
# Under the lock, after retry() gave back <card>: each part blocked waiting on it (partshut()) is given back too, its
# blocked line closed by the retry's, so the part waits on the sibling again.
partback() { # <card>
  local c
  [ -z "${DEPBACK:-}" ] || return 0
  for c in $(stdb ask issue cards 0 | jq -rs --arg k "$1" '[.[] | objects | select(.card | type == "string")] | group_by(.card)[]
      | map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | last | select(. != null and .step == "blocked" and .waitsOn == $k) | .card'); do
    if DEPBACK=1 retry "$c" > /dev/null; then echo "conveyor: card $c, which waits on $1, waits on it again"
    else echo "conveyor: card $c waits on $1, but could not be given back; retry it with \`conveyor.sh retry $c\`" >&2; fi
  done
}
# The split line of split part <card> given back, for partrestore() and partlabels(): sets the caller's l (the retried
# card lines), e (the part's entry id: its picked line's entry, else <card>, as a slice never picked is its own entry
# id), k (the lines not given back: the ended list's, where the archive run moves a closed umbrella's lines, and the
# live ones) and s (the newest split line whose cards name e). Fails when none names it or a record cannot be read.
partsplitof() { # <card>
  l=$(stdb ask lines retried | jq -Rc 'fromjson? | objects | select(.card | type == "string")') || return 1
  e=$(jq -rs --arg c "$1" '(first(.[] | select(.card == $c and .step == "picked" and .issue == 0 and (.noIssue | strings | test("^Split part of #[1-9][0-9]*$")))) | .entry // $c) // $c | strings' <<<"$l") || return 1
  [ -n "$e" ] || return 1
  k=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rc 'fromjson? | objects') || return 1
  s=$(printf '%s\n%s\n' "$k" "$l" | jq -Rcn --arg e "$e" '[inputs | fromjson? | objects | select(.step == "split" and any(.split.cards[]?; . == $e))] | sort_by(.time) | last // empty') || return 1
  [ -n "$s" ]
}
# Before the lock (commands/retry.sh): the labels of the parent issue that partrestore() reads of GitHub, as
# {"<n>": {labels}} (PARTLABELS), so no GitHub call waits under the lock, which every card record write waits on. Bug:
# partrestore() asked GitHub there, up to 20 s, and once for each part of an umbrella. Of <issue> (an umbrella, whose
# parts its retry gives back): <the issue's json>, which `retry` read already, when it has labels. Of <card id>, a card
# with no line in the live records and no entry in TACARDS (one partrestore() can put back): its parent's labels
# when the split line keeps none for the part and the open-issue list lacks the parent. {} otherwise.
partlabels() { # <issue | card id> [<the issue's json>]
  local l e k s n j
  # The key is the issue's number as partrestore() reads it of the split line (a json number). Bug: `retry 05` keyed
  # #5's labels "05", which partrestore() never looks up.
  if [[ $1 =~ ^[0-9]+$ ]]; then jq -ce --arg n "$1" '($n | tonumber | tostring) as $n | {($n): {labels}} | select(.[$n].labels | arrays)' <<<"${2:-null}" 2>/dev/null || echo '{}'; return 0; fi
  [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] && [ -n "${TACARDS:-}" ] && [ -z "$(stdb ask card "$1" 2>/dev/null)" ] \
    && { [ ! -e "$TACARDS" ] || [ "$(tcentry "$1" "$(jq -c '.cards | arrays' "$TACARDS" 2>/dev/null)" 2>/dev/null)" = null ]; } \
    && partsplitof "$1" 2>/dev/null && ! jq -e --arg e "$e" '.split.labels[$e]? | arrays' <<<"$s" >/dev/null 2>&1 \
    && n=$(jq -r '.issue | numbers' <<<"$s") && [ -n "$n" ] && { names 2>/dev/null || :; } \
    && ! jq -e --argjson n "$n" 'any(.[]?; .number == $n)' "$ISSUES" >/dev/null 2>&1 \
    && j=$(gh_run --timeout 20 issue view "$n" --json labels 2>/dev/null) && jq -ce --arg n "$n" '{($n): {labels}} | select(.[$n].labels | arrays)' <<<"$j" 2>/dev/null \
    || echo '{}'
}
# A retry can replace the card of an entry. Read its current card, including archived lines.
partlandstate() { # <entry id or #issue>
  local dep=$1 lines cur rec off main
  if [[ $dep == \#* ]]; then
    lines=$({ endedrecs && echo && stdb ask issue cards "${dep#\#}"; } | jq -c --argjson n "${dep#\#}" 'select(.issue == $n)') || return 1
  else
    rec=$(jq -ce '.cards | arrays' "$TACARDS") && cur=$(tcentry "$dep" "$rec" | jq -er 'if . == null then "missing" else .card // "wait" end') || return 1
    case $cur in missing|wait) echo "$cur"; return ;; esac
    lines=$(cardall "$cur") || return 1
  fi
  main=$(git rev-parse --verify "refs/heads/$BRANCH^{commit}") &&
    off=$(jq -r 'select(.step == "landed") | .sha | strings' <<<"$lines" | offmain "$main") || return 1
  jq -ser --arg off "$off" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$TALANDED"'
    if talanded(.; $off) != {} then "done"
      elif any(.[]; .step | IN("blocked","closed","shut","landed")) then "ended"
      else "wait" end' <<<"$lines"
}

# After review, before writing .ready or claiming files. Resume through the ordinary fit and Test step.
partlandwait() { # <card> <issue> <worktree> <issue json>
  local deps dep state at='' why='' pending
  deps=$(ownbodied "[$4]" | jq -r --arg id "$CARDIDRE" --arg c "$1" --arg n "$2" "$BODYLINES$SLICENOTE"'
    .[0] | bodylines | select(any(.[]; slicenote | .i != null))
    | .[] | select(test("^\\s*Lands after:"; "i")) | . as $line | ltrimstr("Lands after: ")
    | if . != $line and (if $n == "0" then test($id) and endswith("-0") and . != $c
        else test("^#[1-9][0-9]{0,8}$") and . != "#" + $n end)
      then . else error("invalid line: " + $line) end' 2>&1) ||
    { block "$1" "$2" "$3" "could not read Lands after: $deps"; return 1; }
  while [ -n "$deps" ]; do
    pending=''
    while read -r dep; do
      state=$(partlandstate "$dep") || { why="could not read the landing of $dep"; break 2; }
      case $state in
        done) continue ;;
        ended) why="$dep ended without landing. Retry it before this part."; break 2 ;;
        missing) why="Lands after: $dep names a missing part"; break 2 ;;
        wait) pending+=${pending:+$'\n'}$dep ;;
      esac
    done <<<"$deps"
    deps=$pending
    [ -n "$deps" ] || break
    dep=${deps%%$'\n'*}
    if [ -z "$at" ]; then
      at=$(clock)
      record "$1" "$2" start ok '{"of":"land","waitFor":"part"}' && : > "$3.idle" && capmark "$1" part ||
        { why="could not mark the wait for $dep"; break; }
    fi
    pushgatelive "$3" "Waiting for $dep to land" land "$at" || { why="could not show the wait for $dep"; break; }
    sleep "$LIVE"
  done
  if [ -n "$at" ]; then
    rm -f "$3.live" "$3.idle" "$3.nocap"
    [ -n "$why" ] || caphold "$1" "$2" "$3" land "waited for another part" || why="could not get a slot after the landing wait"
  fi
  [ -z "$why" ] || { BLOCKCLASS='landing dependency' block "$1" "$2" "$3" "$why"; return 1; }
}

# Shared by both filing modes and by a retry that must restore a missing entry.
PARTTERMS='def terms($s; $ids):
  (if $s.contract == null then "" else "\n\nContract: " + $s.contract end)
  + ([$s.landsAfter[]? | "Lands after: \($ids[. - 1])"] | if . == [] then "" else "\n\n" + join("\n") end);'

# Under the lock (retry()): split part <card>, given back (its lines in the retried file) and with no entry in TACARDS
# (a shut of the part once given back takes its entry off: testcardact(), lib/testcardact.sh), gets its entry back
# (#1914). The entry is made from its slice of the last split line, of the ended list, the card records or the retried
# file, whose cards name the part's entry id (the entry its picked line names, else <card>): its title, Done-when items
# (those of the part's newest amend line instead, with PARTNOTE before them, when it was amended: partamend())
# and a `Depends on:` line for each earlier slice it depends on, as splitcards() (lib/slices.sh) makes it, the labels
# the split line keeps (for a split line with none, the umbrella's labels from the open-issue list or GitHub via
# PARTLABELS), with card
# <card>, was the other cards of the entry given back, oldest first, and depBlocks those of them and <card> blocked on a
# sibling (partshut()), which used up no try. retry() then gives it back as a card given back already, and the loop
# picks it again. A slice never picked whose entry is gone (a shut of it before its pick) is put back the same way, as
# its own card. Exit 1 and no line when <card> is no split part given back or has an entry still; 2 and a line when a
# card of the part landed or closed not shut (in the ended list or the card records), when the split line is not of the
# shape splitcards() writes (the line names it), when the split line keeps no labels and the umbrella's labels cannot be
# read, or when the record cannot be read or written. Takes TACARDS.lock
# itself, but not with TACARDSHELD set (testpick() holds it). Asks GitHub nothing: it runs under the lock, which every
# card record write waits on; a closed parent's labels are those `retry` read before the lock (PARTLABELS, partlabels()).
partrestore() { # <card>
  local l e k s d n am lock='' rec labels j rc=0
  [ -n "${TACARDS:-}" ] || return 1
  partsplitof "$1" || return 1
  # The newest amend of the part (partamend()): its items, not the split's, go on the entry put back. Bug: a part amended
  # and then shut came back with the split's Done-when, which the owner had replaced.
  am=$(printf '%s\n%s\n' "$k" "$l" | jq -Rcn --arg e "$e" '[inputs | fromjson? | objects | select(.step == "amend" and (.amend | objects | .entry) == $e)] | sort_by(.time) | last // null') || return 1
  jq -e '. == null or ((.card | type) == "string" and (.time | type) == "string" and (.amend.new | type) == "array" and .amend.new != [] and all(.amend.new[]; type == "string"))' <<<"$am" >/dev/null 2>&1 \
    || { echo "conveyor: card $1 has no entry to give back, and the newest amend line of its part is not of the shape an amend writes: ${am:0:300}; nothing changed" >&2; return 2; }
  # A card of the part (<card>, its entry id, a card picked for that entry, or a land-branch card of a branch named as
  # one of those or of a card so linked, as a land-branch card can take over another: pickbranch() names an entry only
  # for a card that lands a slice (<slice>, lib/lane.sh), and an older engine's trim dropped the entry that linked it)
  # that landed, or closed not shut: the part is done, and its entry (one an older engine's tcput() trimmed: it now
  # keeps a split part's) is not put back.
  d=$({ jq -sc . <<<"$l" && printf '%s\n' "$k"; } | jq -Rrn --arg e "$e" --arg c "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" 'input | fromjson as $old | [inputs | fromjson? | objects] as $live
    | ([$e, $c] + [($old + $live)[] | select(.step == "picked" and (.entry // .card) == $e) | .card | strings] | unique) as $m0
    | (def linked($r): . as $s | ($s + [$r[] | select(.step == "picked" and (.branch | strings | IN($s[]))) | .card | strings] | unique) as $n
        | if $n == $s then $s else $n | linked($r) end; $m0 | linked($old + $live)) as $m
    | first($live[] | select((.card | IN($m[])) and '"$TADONE"') | .card) // empty') || return 1
  [ -z "$d" ] || { echo "conveyor: card $1 has no entry to give back: its part was done already, as card $d; nothing to retry" >&2; return 2; }
  jq -e --arg e "$e" '(.issue | type) == "number" and .issue > 0 and (.card | type) == "string" and (.split.cards as $c | ($c | type) == "array" and all($c[]; type == "string")
      and (.split.slices | type) == "array" and (.split.slices | length) == ($c | length)
      and (.split.slices[$c | index($e)] | (.title | type) == "string" and (.doneWhen | type) == "array" and .doneWhen != [] and all(.doneWhen[]; type == "string")
        and (.contract == null or (.contract | type == "string" and (test("[[:cntrl:]]") | not)))
        and all(.dependsOn, .landsAfter; . == null or (type == "array" and all(.[]; type == "number" and . == floor and . >= 1 and . <= ($c | index($e)))))))
      and ((.split | has("labels") | not) or ((.split.labels | type) == "object" and all(.split.labels[]; type == "array" and all(.[]; type == "string"))))' <<<"$s" >/dev/null 2>&1 \
    || { echo "conveyor: card $1 has no entry to give back, and the split line that names it is not of the shape a split part's entry is made from: ${s:0:300}; nothing changed" >&2; return 2; }
  n=$(jq -r .issue <<<"$s")
  # The labels splitcards() gave the part, which the split line keeps by entry id. Bug: they were read from the
  # open-issue list alone, and a shut part's parent is closed (testcardact()), so the entry came back with no area, type
  # or priority label, and the pick could not apply rules.never to it (testpick()). A split line that keeps none for the
  # part (written before it kept them): the parent's own labels, from the open-issue list, else those `retry` read of
  # GitHub before the lock (PARTLABELS), as a closed parent keeps them. Bug: a closed parent's were not read, and the
  # entry came back with none. Unread: refused.
  if labels=$(jq -ce --arg e "$e" '.split.labels[$e]? | arrays' <<<"$s" 2>/dev/null); then :
  else names 2>/dev/null || :
  j=$(jq -ce --argjson n "$n" 'first(.[]? | select(.number == $n)) | {labels: (.labels // [])}' "$ISSUES" 2>/dev/null) \
    || j=$(jq -ce --arg n "$n" '.[$n]? | objects' <<<"${PARTLABELS:-null}" 2>/dev/null) && jq -e '(.labels | type) == "array" and all(.labels[]; (.name | type) == "string")' <<<"$j" >/dev/null 2>&1 \
    || { echo "conveyor: card $1 has no entry to give back: the split line of #$n keeps no labels for it, and the labels of #$n could not be read, so its area would be lost; retry it with \`conveyor.sh retry $1\` when GitHub answers; nothing changed" >&2; return 2; }
  labels=$(jq -c --arg a "${AREA:-}" --arg t "${TYPE:-}" --arg f "${FOLLOWUP:-}" --argjson p "${PRIOS:-[]}" '(.labels | map(.name) | map(select(($a != "" and startswith($a)) or . == $t or IN($p[]))) | unique) + [$f | select(. != "")]' <<<"$j") || return 2
  fi
  if [ -z "${TACARDSHELD:-}" ]; then
    mkdir -p "$TESTACTS" 2>/dev/null
    { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; card $1 has no entry, and nothing changed" >&2; return 2; }
  fi
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || { [ -z "$lock" ] || exec {lock}>&-; echo "conveyor: the record of the cards with no GitHub issue ($TACARDS) could not be read; nothing changed" >&2; return 2; }; fi
  if jq -e --arg e "$e" --arg c "$1" 'any(.[]; . as $x | $e, $c | IN($x.id, $x.card, ($x.was // [])[]))' <<<"$rec" >/dev/null; then rc=1
  else
    # The record and the lines go to jq on its input: Linux refuses an argument over 128 KiB.
    printf '%s\n%s\n%s\n' "$rec" "$s" "$l" | jq -Rcn --arg e "$e" --arg c "$1" --argjson labels "$labels" --argjson am "$am" --arg at "$(clock)" "$PARTNOTE"'input | fromjson as $r | input | fromjson as $sp
      | [inputs | fromjson? | objects] as $x | [$x[] | select(.step == "picked" and (.entry // .card) == $e and .card != $c)] | sort_by(.time) | map(.card) | unique as $was
      | [$x[] | select(.step == "blocked" and (.waitsOn | type) == "string" and (.card | IN($was[], $c))) | .card] | unique as $dep
      | $sp.split.cards as $ids | ($ids | index($e)) as $i | $sp.split.slices[$i] as $s | $sp.issue as $n
      | {cards: ($r + [{file: null, title: ($s.title | .[0:200]), body: ("Follow-up of #\($n): slice \($i + 1) of \($ids | length). Conveyor card \($sp.card) split #\($n) under the rule Split large issues. #\($n) stays open and held until each of its slices lands, is already done on main or has its current card shut by you (a slice cut from a grown slice must land)."
          + ([$s.covers // [] | .[]? | numbers | "- D\(.)"] | if . == [] then "" else "\n\n## The Done-when items of #\($n) this slice covers\n" + join("\n") end)
          + ('"$PARTTERMS"'terms($s; $ids))
          + (($s.dependsOn // []) | if . == [] then "" else "\n\n" + (map("Depends on: \($ids[. - 1])") | join("\n")) end)
          + (if $am == null then "" else "\n\n" + partnote($am.time; $am.card) end)
          + "\n\n## Done when\n" + (($am.amend.new // $s.doneWhen) | map("- " + .) | join("\n"))),
        time: $at, id: $e, card: $c, label: "Split part of #\($n)", labels: $labels, parent: $n} + (if $was == [] then {} else {was: $was} end) + (if $dep == [] then {} else {depBlocks: $dep} end)])}' > "$TACARDS.new" \
      && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; echo "conveyor: the record of the cards with no GitHub issue could not be written; card $1 has no entry, and nothing changed" >&2; rc=2; }
  fi
  [ -z "$lock" ] || exec {lock}>&-
  [ "$rc" = 0 ] && echo "conveyor: card $1 had no entry in the record of the cards with no GitHub issue: it is put back from the split line of #$n (card $(jq -r .card <<<"$s"))"
  return "$rc"
}

# `conveyor.sh shut <card id> --done` (#1909), under the lock: split part <card>, ended blocked or shut with no landed
# line, whose work main already has (its session made no change and said so, say). It ends with a landed line that
# holds done "main" and no commit (sha ""), so TADONE reads it as landed: each part whose `Depends on:` names it is
# picked, and one blocked on it (partshut()) is given back at the next check (partfree()). A plain `shut` writes no
# landed line, so those parts stay blocked. The part is its entry in the record of the cards with no GitHub issue
# (TACARDS), the one whose id, card or one of whose was is <card>, labeled "Split part of #<n>": the pick reads a part
# done by the entry's card alone (partshut(), partfree()), so <card> must be that card. A card that land-branch made
# the part's card (slicetake(), lib/lane.sh) is one; the card it took over is not. The record's lock (TACARDS.lock,
# taken after the lock, as pickbranch() does) is held from the read of the entry to the landed line, so the pick
# gives the part no new card in between. The card's lines are those of the ended list too (cardall(),
# lib/records.sh): a part shut long ago has its picked and closed lines there once the archive run moved them.
# Refused, with why and exit 2, for a card of an issue (`shut <issue> --closed` is that), a card of no such entry, an
# entry that is no split part, a card the part no longer has, a part with no card lines, an open card, a card that
# landed already, one closed as already done (closed(), lib/followups.sh: TADONE reads it as landed) and one dropped as moved out (below); exit 1 when the record or the card's lines do not read (one line that is no json is enough), or
# the line is not written.
# With moved (`shut <card id> --moved`, #3181): the part's work was moved out of its issue and never ran. It ends with
# a closed line with the reason MOVEDOUT, no landed line, which TADONE reads as done, so the parts that depend on it are
# picked as above; the umbrella's close comment names it as not built (umbrellas(), lib/slices.sh). Bug: a plain `shut`
# left those parts blocked, and `--done` recorded the part as landed though its work did not run.
partdone() { # <card id> [moved]
  local why l lock rc=0
  check || return 1
  [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || { echo "conveyor: $1 is no card of a split part: a card of an issue is closed with \`conveyor.sh shut <issue> --closed\` once the issue is closed; nothing changed" >&2; return 2; }
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing changed" >&2; return 1; }
  # The flag given is the one the refusal names: --moved never sends the owner to --done, which writes a landed line.
  if [ -e "$TACARDS" ] && ! why=$(jq -er --arg c "$1" --arg flag "--${2:-done}" '.cards | arrays | first(.[] | select(. as $e | $c | IN($e.id, $e.card, ($e.was // [])[]))) // null
      | if . == null then "is in no entry of the record of the cards with no GitHub issue"
        elif (.label | strings | test("^Split part of #[1-9][0-9]*$")) | not then "is no split part: its entry is not labeled \"Split part of #<issue>\""
        elif (.card | type) == "string" and .card != $c then "is no longer the part'"'"'s card: its card is \(.card); shut that card with `\($flag)`"
        elif .card == null then "has no card lines (a part not picked yet is taken off the record with `conveyor.sh shut \($c)`)"
        else "" end' "$TACARDS" 2>/dev/null); then
    echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; rc=1
  elif [ ! -e "$TACARDS" ]; then why="is in no entry of the record of the cards with no GitHub issue"; fi
  [ "$rc" = 0 ] && [ -z "$why" ] && { why=$(cardall "$1" | jq -rs --arg c "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --arg mv "$MOVEDOUT" 'map(select(.card == $c)) as $l
    | if $l == [] then "has no card lines (a part not picked yet is taken off the record with `conveyor.sh shut \($c)`)"
      elif $l | any(.[]; .step | IN("landed", "pushed")) then "landed already"
      elif $l | any(.[]; .step == "closed" and .reason == $mv) then "was dropped as moved out already, and each part that depends on it can be picked already"
      elif $l | any(.[]; .step == "closed" and (.reason // "" | IN($shut, $own, $eng) | not)) then "was closed as already done on main, and each part that depends on it can be picked already"
      elif $l | any(.[]; .step | IN("closed", "blocked")) | not then "has not ended: stop it with `conveyor.sh shut \($c)` first"
      else "" end') || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; rc=1; }; }
  if [ "$rc" = 0 ] && [ -n "$why" ]; then echo "conveyor: card $1 $why; nothing changed" >&2; rc=2
  elif [ "$rc" = 0 ] && [ "${2:-}" = moved ]; then
    l=$(line "$1" 0 closed ok "$(jq -cn --arg r "$MOVEDOUT" '{reason: $r}')") && foremanclosing "$1" 'Closed: the card was shut' append "$l" || { echo "conveyor: the closed line of card $1 could not be written" >&2; rc=1; }
  elif [ "$rc" = 0 ]; then
    l=$(line "$1" 0 landed ok '{"done":"main"}') && foremanclosing "$1" 'Closed: the card was shut' append "$l" || { echo "conveyor: the landed line of card $1 could not be written" >&2; rc=1; }
  fi
  exec {lock}>&-
  [ "$rc" = 0 ] || return $rc
  if [ "${2:-}" = moved ]; then echo "conveyor: card $1 was dropped as moved out of its issue: it is closed, not landed, and each part that depends on it can be picked"
  else echo "conveyor: card $1 was shut as done on main: it is landed with no commit, and each part that depends on it can be picked"; fi
}
# `conveyor.sh part <card id> amend --done-when <file>` (#1960), under the lock: the Done-when items of split part
# <card> (its entry in TACARDS, by its id or its card, labeled "Split part of #<n>", that a split line names) become
# those of <file>, so its next card (`retry <card id> [--fresh]`, or its first pick) is built and reviewed against
# them: the card's stand-in issue is the entry (testcardissue(), lib/testaction.sh). The items under the body's one
# `## Done when` heading are replaced, and the PARTNOTE line before the heading names the amend's time (an earlier
# amend's line is replaced). The umbrella items the part covers keep their numbers, `- D<n>`, and lose their text,
# which can repeat a replaced item. The amend line (step amend, on the card of the split line, which the archive keeps in the
# ended list: ENDSEL, lib/archive.sh) holds the entry, the part's card, the old items and the new ones, and its time;
# partrestore() puts a lost entry back with the newest one's items. Not on a line of the part's card: a card given back
# is picked again only while it has no line in the card records. <file>: one item a line as `- <text>` (blank lines
# left out), 1 to 30 items, each of at most 1000 characters and no control character; any other line is refused by its
# number. Runs on a part not picked yet, given back, blocked or shut by the owner; refused, naming its state, for one in
# flight, landed or closed as already done. The record's lock (TACARDS.lock, after the lock, which pick() and retry()
# take) is held from the read of the entry to its write, so no card picks the part in between. Exit 2 and a line when
# refused; 1 when a record does not read or is not written. Nothing changes then.
# Why the entry of <card>, the card of an entry of TACARDS, may no longer change: "has landed", "is in flight (its last
# step is <step>): ...", "was closed as already done on main", or nothing for a card given back (no line in the card
# records), blocked or shut by the owner. Reads cardall() unless its caller passes already-read lines as $2. Fails when
# its lines do not read. Its callers change the entry under TACARDS.lock, which a pick holds too: partamendon() and
# carddecideon() (lib/testcardact.sh).
tcfixed() { # <card> [lines]
  { if [ $# -ge 2 ]; then printf '%s\n' "$2"; else cardall "$1"; fi; } | jq -rs --arg c "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --arg accept "${ACCEPT_UNMET:-}" 'map(select(.card == $c)) as $l
    | ([$l[] | select(.step | IN("landed", "pushed", "closed", "blocked"))] | last) as $end
    | if $l == [] then ""
      elif any($l[]; .step | IN("landed", "pushed")) then "has landed"
      elif $end == null and $accept == "" then "is in flight (its last step is \($l[-1].step)): stop it with `conveyor.sh shut \($c)` first"
      elif $end == null then ""
      elif $end.step == "closed" and ($end.reason // "" | IN($shut, $own, $eng) | not) then "was closed as already done on main"
      else "" end'
}
# The first entry of <cards> (the cards array of TACARDS) that <card> names, by its id, its card or a card it was
# (.was), or null. Its callers: partamendon() (below), carddecideno(), carddecideon() and tcanswer()
# (lib/testcardact.sh), ownerblock() and ownerdecided() (commands/retry.sh) and partlabels() (above).
tcentry() { # <card> <cards json>
  jq -c --arg c "$1" 'first(.[] | select(. as $e | $c | IN($e.id, $e.card, ($e.was // [])[]))) // null' <<<"$2"
}
# partamendon holds the picker's lock and has checked that this entry is still queued.
partdepends() { # <entry> add|remove <card>...
  local id=$1 how=$2 new
  shift 2
  new=$(jq -ce --arg id "$id" --arg how "$how" "$DEPS"'
    . as $r | $ARGS.positional | unique as $ids
    | first($r[] | select(.id == $id)) as $part
    | ($part.body | split("\n")) as $lines
    | ($part | cardbaddeps) as $bad
    | ($part | carddeps) as $old
    | if $bad != [] then error("cannot edit line: " + $bad[0])
      elif $how == "remove" then
        if $ids - $old != [] then error("no Depends on: line for " + ($ids - $old | join(", ")))
        else [$lines[] | select(any({body: .} | carddeps[]; IN($ids[])) | not)] end
      else
        ([$r[] | select(.label == $part.label) | .id]) as $parts
        | if $ids - $parts[:($parts | index($id))] != [] then error("add only earlier parts of this split")
          else ($lines | index("## Done when")) as $i
          | if $i == null then error("missing ## Done when")
            elif $ids - $old == [] then $lines
            else $lines[:$i] + [$ids - $old | .[] | "Depends on: " + .] + [""] + $lines[$i:] end end
      end | join("\n") as $body
    | {cards: ($r | map(if .id == $id then .body = $body else . end))}' --args "$@" <<<"$rec") || return 2
  taput "$TACARDS" "$new" || { echo "conveyor: cannot write the dependencies of $id" >&2; return 1; }
  stdb sync "$TACARDS" || { echo "conveyor: cannot sync the dependencies of $id" >&2; return 1; }
  wakeloop
  echo "conveyor: updated the dependencies of $id"
}

partamend() { # <card id> <file>
  local items why
  check || return 1
  [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || { echo "conveyor: $1 is no card of a split part (a card with no GitHub issue); nothing changed" >&2; return 2; }
  items=$(jq -Rsc '[split("\n") | to_entries[] | select(.value | test("^\\s*$") | not)] as $l
    | (first($l[] | select(.value | (test("^- \\S") and (test("[[:cntrl:]]") | not) and length <= 1002) | not)) // null) as $bad
    | if $bad != null then {why: "line \($bad.key + 1) is not one Done-when item of the form `- <text>` (no control character, at most 1000 characters): \($bad.value[:200])"}
      elif $l == [] then {why: "holds no Done-when item: give one a line, as `- <text>`"}
      elif ($l | length) > 30 then {why: "holds \($l | length) Done-when items, more than 30"}
      else {items: ($l | map(.value[2:] | sub("\\s+$"; "")))} end' "$2" 2>/dev/null) \
    || { echo "conveyor: the Done-when file $2 could not be read; nothing changed" >&2; return 2; }
  why=$(jq -r '.why // empty' <<<"$items"); [ -z "$why" ] || { echo "conveyor: the Done-when file $2 $why; nothing changed" >&2; return 2; }
  partedit "$1" "$(jq -c .items <<<"$items")"
}
partedit() {
  local lock rc=0
  mkdir -p "$TESTACTS" 2>/dev/null
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing changed" >&2; return 1; }
  partamendon "$@" || rc=$?
  exec {lock}>&-
  return $rc
}
partamendon() { # <card id> <items json> or <card id> add|remove <card>..., under the record lock
  local rec ent why cur e sp sc sn old l at body
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; return 1; }; fi
  ent=$(tcentry "$1" "$rec") || return 1
  why=$(jq -r --arg c "$1" 'if . == null then "is in no entry of the record of the cards with no GitHub issue"
    elif (.label | strings | test("^Split part of #[1-9][0-9]*$")) | not then "is no split part: its entry is not labeled \"Split part of #<issue>\""
    elif $c != .id and $c != .card then "is no longer the part'"'"'s card: its card is \(.card); amend that card"
    elif (.id | type) != "string" or (.body | type) != "string" then "has an entry with no id or no body"
    else "" end' <<<"$ent") || return 1
  [ -z "$why" ] || { echo "conveyor: card $1 $why; nothing changed" >&2; return 2; }
  e=$(jq -r .id <<<"$ent"); cur=$(jq -r '.card // "" | strings' <<<"$ent")
  if [ "$#" -gt 2 ]; then
    jq -e '.card == null' <<<"$ent" >/dev/null || { echo "conveyor: part $e was already picked as $cur; nothing changed" >&2; return 2; }
    shift
    partdepends "$e" "$@"
    return
  fi
  # The state of the part's card now: none (not picked yet), or no line in the card records (given back) is not picked.
  if [ -n "$cur" ]; then
    why=$(tcfixed "$cur") || { echo "conveyor: the lines of card $cur could not be read; nothing changed" >&2; return 1; }
    [ -z "$why" ] || { echo "conveyor: card $1 $why; only a part that is blocked, shut or not picked yet is amended; nothing changed" >&2; return 2; }
  fi
  sp=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rcn --arg e "$e" '[inputs | fromjson? | objects | select(.step == "split" and any(.split.cards[]?; . == $e))] | sort_by(.time) | last // empty') \
    || { echo "conveyor: the card records could not be read; nothing changed" >&2; return 1; }
  jq -e '(.card | type) == "string" and (.issue | type) == "number" and .issue > 0' <<<"${sp:-null}" >/dev/null 2>&1 \
    || { echo "conveyor: card $1 is a part that no split line names (a part cut from a grown change, say); nothing changed" >&2; return 2; }
  sc=$(jq -r .card <<<"$sp"); sn=$(jq -r .issue <<<"$sp")
  # The body as splitcards() and partrestore() write it: one `## Done when` line after a blank line, its `- ` items,
  # then the end or a blank line. Any other shape is refused by its line, as an item cannot be told from other text.
  # The umbrella's items the part covers (splitcards(): `- D<n>: <text>` under its heading, up to a blank line) are
  # read too: their text can repeat an item the amend replaces, so the amend keeps only `- D<n>` (as partrestore()).
  old=$(jq -c --arg e "$e" '(.body | split("\n")) as $l | [range($l | length) | select($l[.] == "## Done when")] as $h
    | [range($l | length) | select($l[.] | test("^## The Done-when items of #[1-9][0-9]* this slice covers$"))] as $cv
    | (if $cv == [] then [] else ([range($cv[0] + 1; $l | length) | select($l[.] == "")] | first // ($l | length)) as $ce | [range($cv[0] + 1; $ce)] end) as $cl
    | ([$cl[] | select($l[.] | test("^- D[1-9][0-9]*(: |$)") | not)] | first) as $bad
    | if ($h | length) != 1 then {why: "has \($h | length) lines `## Done when` in its body, not one"}
      elif ($cv | length) > 1 then {why: "has \($cv | length) lines `## The Done-when items of #<n> this slice covers` in its body, not one or none"}
      elif $cv != [] and $cv[0] > $h[0] then {why: "has line \($cv[0] + 1) of its body, `\($l[$cv[0]])`, after its `## Done when` line"}
      elif $bad != null then {why: "has line \($bad + 1) of its body, under the umbrella items it covers, which is no `- D<n>` item: \($l[$bad][:200])"}
      else $h[0] as $i | ([range($i + 1; $l | length) | select($l[.] | startswith("- ") | not)] | first // ($l | length)) as $j
      | if $i == 0 or $l[$i - 1] != "" then {why: "has no blank line before line \($i + 1) of its body, `## Done when`"}
        elif $j == $i + 1 then {why: "has no `- ` item on line \($i + 2) of its body, under `## Done when`"}
        elif $j < ($l | length) and $l[$j] != "" then {why: "has line \($j + 1) of its body, after its Done-when items, which is no `- ` item nor a blank line: \($l[$j][:200])"}
        else {i: $i, j: $j, cl: $cl, old: [$l[$i + 1:$j][] | .[2:]]} end end' <<<"$ent") || return 1
  why=$(jq -r '.why // empty' <<<"$old"); [ -z "$why" ] || { echo "conveyor: card $1 $why; nothing changed" >&2; return 2; }
  l=$(line "$sc" "$sn" amend ok "$(jq -cn --arg e "$e" --arg c "$cur" --argjson o "$(jq -c .old <<<"$old")" --argjson n "$2" \
    '{amend: {entry: $e, card: (if $c == "" then null else $c end), old: $o, new: $n}}')") && at=$(jq -r .time <<<"$l") \
    || { echo "conveyor: the amend line of card $1 could not be made; nothing changed" >&2; return 1; }
  body=$(jq -r --arg at "$at" --arg sc "$sc" --arg p "$PARTNOTEAT" --argjson n "$2" --argjson o "$old" "$PARTNOTE"'(.body | split("\n")) as $l
    | [range($o.i) as $k | $l[$k] | if $k | IN($o.cl[]) then sub("^(?<d>- D[0-9]+): .*$"; "\(.d)") else . end]
    | (if length >= 3 and (.[-2] | startswith($p)) and .[-3] == "" then .[:-2] else . end)
    | . + [partnote($at; $sc), "", "## Done when"] + ($n | map("- " + .)) + $l[$o.j:] | join("\n")' <<<"$ent") || return 1
  jq -c --arg e "$e" --arg b "$body" '{cards: map(if .id == $e then .body = $b else . end)}' <<<"$rec" > "$TACARDS.new" && append "$l" \
    || { rm -f "$TACARDS.new"; echo "conveyor: the amend of card $1 could not be written; nothing changed" >&2; return 1; }
  mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"
    echo "conveyor: the amend line of card $1 is in the card records, but its entry could not be written, so its body keeps the old Done-when items: amend it again" >&2; return 1; }
  echo "conveyor: split part $e of #$sn has $(jq length <<<"$2") new Done-when items in place of $(jq '.old | length' <<<"$old"); the amend line of card $sc keeps the old ones. Its next card is built against the new ones: \`conveyor.sh retry $1 --fresh\` gives a blocked or shut part back without its kept work"
}
# Under the lock (retryagain(), commands/retry.sh): `retry <issue>` of the umbrella of a split into cards with no GitHub
# issue (the newest split line of <issue> names its cards, and no card of <issue> was picked after it) gives back each
# slice that did not land: one whose card is blocked or was shut (a closed line with a shut reason), and one with no
# card and no entry in TACARDS (lost: retry() puts its entry back from the split line, partrestore()). Each is given
# back by `retry <its card>`, so it keeps its entry id and a sibling's `Depends on:` still names it; with fresh, its
# kept work is dropped. A slice is done (TADONE: landed, ALREADY-DONE, shut --done) when a card of its entry (its id,
# the entry's card and was, a card picked for it, a land-branch card of a branch named as one of those or of a card so linked) has such a line in the card records or the ended list; done, in
# flight, waiting in the queue, or blocked waiting on a sibling (partshut(): partback() gives it back with that
# sibling), it is left as it is. Prints one line a slice given back, then the lines its retry prints (where its next
# card starts, and each sibling given back with it). Exit 1 and no line when
# <issue> is no such umbrella; 2 and a line when its split line is not of the shape read here (the line names it),
# when the records cannot be read or when no slice could be given back. Exit 3 for partial success.
# With --usd, a queued or running slice alone sets USDONLY and succeeds without giving a card back.
umbrellaback() { # <issue> [fresh]
  local n=$1 l s r tac o i c how x e b off rc=0 gave='' f=()
  [ -z "${2:-}" ] || f=(fresh)
  l=$({ endedrecs && echo && stdb ask lines cards; } | jq -Rc 'fromjson? | objects') || { echo "conveyor: the card records of #$n could not be read; nothing changed" >&2; return 2; }
  s=$(jq -sc --argjson n "$n" '[.[] | select(.issue == $n)] as $i | [$i[] | select(.step == "split" and ((.split.cards // []) != [] or (.split.filed // []) != []))] | sort_by(.time) | last
    | select(. != null) as $s | select(all($i[]; .step != "picked" or .time <= $s.time)) | $s' <<<"$l") || { echo "conveyor: the card records of #$n could not be read; nothing changed" >&2; return 2; }
  [ -n "$s" ] || return 1
  if jq -e '(.split.cards // []) == []' <<<"$s" >/dev/null; then
    [ -n "${USDRAISE:-}" ] || return 1
    jq -e '.split.filed | arrays | all(type == "number" and . > 0 and . == floor)' <<<"$s" >/dev/null \
      || { echo "conveyor: cannot read the filed slices of #$n: ${s:0:300}" >&2; return 2; }
    # A filed slice can stay in the saved queue after its card ends.
    o=$(jq -rcs --argjson s "$s" "$CARDEND"'
      $s.split.filed as $ids | map(select(.issue | IN($ids[]))) as $parts
      | [$parts | group_by(.card)[] | cardend] as $ends
      | if any($ends[]; .step == "blocked") then []
        elif any($ends[]; . == null) then "active"
        else $ids - [$parts[].issue] end' <<<"$l") || return 2
    if [ "$o" != active ]; then
      [ "$o" != '[]' ] && [ -e "$ISSUES" ] || return 1
      r=$(issuesopen) || { echo "conveyor: could not read the queue in $ISSUES" >&2; return 2; }
      jq -e --argjson ids "$o" 'any(.number | IN($ids[]))' <<<"$r" >/dev/null || return 1
    fi
    USDONLY=1
    return 0
  fi
  r=$(stdb ask lines retried | jq -Rc 'fromjson? | objects') || { echo "conveyor: the retried file of the card records could not be read; nothing changed" >&2; return 2; }
  jq -e '(.split.cards | type) == "array" and all(.split.cards[]; type == "string" and test("^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$"))' <<<"$s" >/dev/null 2>&1 \
    || { echo "conveyor: #$n is the umbrella of a split, but its split line is not of the shape its slices are read from: ${s:0:300}; nothing changed" >&2; return 2; }
  if [ ! -e "${TACARDS:-/nonexistent}" ]; then tac='[]'; else tac=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue ($TACARDS) could not be read; nothing changed" >&2; return 2; }; fi
  # A landed line whose commit main does not hold (offmain(), lib/lane.sh) is not done, as umbrellas() reads it: the
  # slice umbrellas() names as shut without landing is one this gives back. Bug: a slice landed off main, given a new
  # card by land-branch and that card shut, closed the umbrella, and this retry then read the slice as done.
  b=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: main ($BRANCH) could not be read; nothing changed" >&2; return 2; }
  off=$(jq -r 'select(.step == "landed") | .sha | strings' <<<"$l" | offmain "$b") || { echo "conveyor: the landed commits of #$n could not be read against main ($BRANCH); nothing changed" >&2; return 2; }
  o=$(jq -rn --slurpfile sp <(printf '%s' "$s") --slurpfile tac <(printf '%s' "$tac") --slurpfile live <(printf '%s\n' "$l") --slurpfile ret <(printf '%s\n' "$r") --rawfile off <(printf '%s' "$off") \
    --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" '$sp[0].split.cards as $ids | $tac[0] as $tac | ($off | split("\n") - [""]) as $off
    | ($live | map(select(.card | type == "string") | select(.step != "landed" or (.sha | IN($off[]) | not)))) as $live
    | [range($ids | length) as $i | $ids[$i] as $e
    | ([$e] + [$tac[] | select(.id == $e) | .card, (.was // [])[]] + [($live + $ret)[] | select(.step == "picked" and (.entry // .card) == $e) | .card] | map(strings) | unique) as $m0
    | (def linked($r): . as $s | ($s + [$r[] | select(.step == "picked" and (.branch | strings | IN($s[]))) | .card | strings] | unique) as $n
        | if $n == $s then $s else $n | linked($r) end; $m0 | linked($live + $ret)) as $m
    | select(any($live[]; (.card | IN($m[])) and '"$TADONE"') | not)
    | [$live[] | select(.card | IN($m[]))] as $mine
    | (if $mine != [] then
        ($mine | group_by(.card) | map({card: .[0].card, t: (map(.time) | max), end: (map(select(.step | IN("landed", "closed", "blocked"))) | . as $x
          | [range(length) as $j | $x[$j] | select(.step != "blocked" or ($x[$j + 1:] | all(.step == "blocked")))] | last)}) | sort_by(.t) | last)
        | if .end == null then "active" elif (.end.waitsOn | type) == "string" then empty
          else [.card, (if .end.step == "closed" then "shut" else "blocked" end)] end
      elif any($tac[]; .id == $e or (.card | IN($m[]))) then "active"
      else [([$ret[] | select(.step == "picked" and (.entry // .card) == $e)] | sort_by(.time) | last | .card // $e), "lost"] end)
    | if . == "active" then . else "\($i + 1)\t\(.[0])\t\(.[1])" end]
    | if . != [] and all(. == "active") then "active" else .[] | select(. != "active") end') || { echo "conveyor: the slices of #$n could not be read; nothing changed" >&2; return 2; }
  if [ "$o" = active ]; then
    if [ -n "${USDRAISE:-}" ]; then USDONLY=1; return 0; fi
    o=''
  fi
  if [ -z "$o" ]; then
    if [ -n "${USDRAISE:-}" ]; then
      usdfulocal "${USDISSUE:-$n}"; f=$?
      [ "$f" = 1 ] || return "$f"
    fi
    echo "conveyor: #$n is the umbrella of a split, and none of its slices is blocked, shut or gone from the queue: each landed, is done on main, waits in the queue or is on the belt; nothing changed" >&2; return 2
  fi
  e=$(mktemp) || { echo "conveyor: no temporary file for the slices of #$n; nothing changed" >&2; return 2; }
  while IFS=$'\t' read -r i c how; do
    case $how in
      shut) how="it was shut without landing" ;; blocked) how="it was blocked" ;; *) how="it had no entry in the queue, which is put back from the split line" ;;
    esac
    # retry's own lines follow, as `retry <card>` prints them: where the next card starts (kept work, nothing, or the
    # tip of a land-branch card's branch) and each sibling partback() gives back with it. A slice blocked on the
    # owner's question goes back only with a decision kept since, or with --no-decision (ownerdecided(), NODECISION,
    # commands/retry.sh, the one caller), as `retry <card>` of it would.
    x=''
    if { [ -n "${NODECISION:-}" ] || ownerdecided "$c" 2>"$e"; } && x=$(retry "$c" "${f[@]}" 2>"$e"); then
      gave=1
      echo "conveyor: slice $i of #$n, card $c, is given back: $how"; [ -z "$x" ] || printf '%s\n' "$x"; cat "$e" >&2
    else x=$(cat "$e"; printf '%s' "$x"); echo "conveyor: slice $i of #$n, card $c, could not be given back: ${x//$'\n'/ }" >&2; rc=2; fi
  done <<<"$o"
  rm -f "$e"
  [ "$rc" = 0 ] || [ -z "$gave" ] || return 3
  return "$rc"
}
# gh_write()'s GHGATE for umbrellas()' close (lib/slices.sh) of an umbrella with slices plainly shut (CUT, of
# umbrellas(): their current cards, PLAINSHUT in lib/splithelpers.sh): the card records lock, left in GHGATEFD and held until gh
# has ended (as idlegate(), lib/push.sh), and each card still has its plain shut line. A `retry <umbrella>`
# (umbrellaback(), above, under that lock) moves it to the retried records. Bug: a retry that ended after umbrellas()
# read the records queued the slice again, and the umbrella still closed. The plain shut line must be the card's last
# end line (landed, pushed, closed or blocked), and the card still its slice's current card: no entry of TACARDS has it
# in its was. Both writers take that lock too: `shut <card> --done` (its line's append) and `land-branch <slice>`
# (slicetake(), lib/lane.sh, under locked). Bug: the old shut line still closed the umbrella after land-branch made a
# new card current, and after `shut --done` said the slice was done the close comment said it still had to be built.
umbrellagate() {
  local ok tc
  recordsgate || { echo "conveyor: the card records lock could not be taken" >&2; return 1; }
  # The record of the cards with no GitHub issue: absent is no entry; else its cards a list of objects, each was absent,
  # null or a list. Any other shape is refused: whether a card was taken over cannot be told.
  if [ ! -e "$TACARDS" ]; then tc='[]'
  elif ! tc=$(jq -ce '.cards | arrays | select(all(.[]; type == "object" and (.was // [] | type == "array")))' "$TACARDS" 2>/dev/null); then
    echo "conveyor: $TACARDS is not one this release reads before the close (its cards not a list of objects, or a was not a list)" >&2; return 1
  fi
  # The record's cards go on jq's input, its first line, never as an argument: its split entries keep their bodies, and
  # an argument over Linux's 128 KiB limit stops jq from starting.
  ok=$(printf '%s\n' "$tc" && endedrecs && echo && recs) && ok=$(jq -Rn --arg c "${CUT:-}" --arg shut "$SHUT" --arg own "$OWNSHUT" "$PLAINSHUT$CARDENDS"'input | fromjson as $tc
    | cardends as $end | ($c | split(" ") - [""]) as $c
    | $c != [] and all($c[]; . as $d | $end[$d] as $e
      | $e != null and ($e | plainshut($shut; $own)) and (any($tc[] | .was // [] | .[]; . == $d) | not))' <<<"$ok" 2>/dev/null) || { echo "conveyor: the card records could not be read again before the close" >&2; return 1; }
  [ "$ok" = true ] && return 0
  echo "conveyor: a slice card it names as shut (${CUT:-none named}) was given back, taken over by another card or ended otherwise since the loop read the records, so it waits for that slice again" >&2; return 1
}
