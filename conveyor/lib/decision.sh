# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# A build session's question to the owner (rules/card-core.md): it writes ASKFILE (lib/paths.sh) in its worktree,
# {"question": "<text>", "options": ["<text>", ...]} with 2 to 4 options, and ends its turn. Only the card's own build
# session asks: cardbuild() takes its question, and session() removes any other session's file unread.
# If the saved build cannot resume, askkept() keeps the checked question for decidekept() on the next build.
# askowner() records a decision step with the question and options; the card keeps its worktree, frees its builder slot
# (up to max(4, 2 x cap) such cards: parkfree(), lib/runwake.sh; each further one keeps its slot) and waits, with no
# time limit, for `conveyor.sh decide <card> <option number>` (decideanswer()), or for
# `conveyor.sh shut`, which ends its process. After the answer it waits for room under the card cap (caphold(),
# lib/cardland.sh), then resumes the same session (the id of its
# <worktree>.claudelast) with the chosen option as its next message. A card asks ASKMAX times at most: one more request
# blocks it. Sourced by lib/card.sh.
# ASKOMAX: the ledger's 500 characters an option (decision.sh add --options) less the "4. " its number takes there
# (askcards(), lib/needsask.sh), so every option askread() takes shows whole in the ledger.
ASKMAX=2 ASKQMAX=2000 ASKOMAX=497
# ASKWONTFIX: the start of an option that ends the card with no change (won't fix, rules/card-core.md). askowner()
# puts such an answer on the build line (wontfix), and wontfix() closes the card on it when its session changes nothing.
ASKWONTFIX='WONT-FIX: '
# ASKFILING: the start of an option that asks for an issue or a card to be filed (rules/card-core.md), after
# ASKWONTFIX when it has both; askfiling() files the follow-ups the session gave for it (askfiled()), else asks the
# owner to file it.
ASKFILING='FILE: '
# ASKNOTOWNER: the start of the build line's wontfix when the answer was not the owner's (CONVEYOR_DECIDEBY decision,
# decideanswer()): wontclose() then credits that answer, never the owner.
ASKNOTOWNER="an answer not the owner's, "
# ASKNOTWHO: who chose, for such an answer, in the resumed session's message (askowner()) and the won't-fix close
# (wontclose()), so neither credits the owner.
ASKNOTWHO="${ASKNOTOWNER%, } (auto decide's or a Foreman's)"
# The decision file of <worktree> as one compact {question, options, filings}: one JSON object of those keys alone, the
# question a text of 1 to ASKQMAX characters, 2 to 4 options each a text of 1 to ASKOMAX characters, none blank, and
# filings the follow-ups of each option with the ASKFILING mark (askfiling()): an object whose keys are the numbers of
# those options and no other, each a list of 1 to ASKFMAX {title, body}, a title of 1 to ASKTMAX characters on one
# line, a body of 1 to ASKBMAX characters, neither blank. With no option so marked, filings may be left out. Any other
# shape prints why and fails. With <file> (a question askowner() kept, askkept()), that file is read in place of
# <worktree>'s, and named in the reason; it may have marked options and no filings (one an older engine kept), whose
# answer gets the Needs-you item.
ASKFMAX=5 ASKTMAX=120 ASKBMAX=6000
askread() { # <worktree> [<file>]
  local r
  r=$(jq -cs --argjson q "$ASKQMAX" --argjson o "$ASKOMAX" --arg w "$ASKWONTFIX" --arg f "$ASKFILING" --argjson kept "$([ -n "${2:-}" ] && echo true || echo false)" \
    --argjson fm "$ASKFMAX" --argjson tm "$ASKTMAX" --argjson bm "$ASKBMAX" 'def blank: type != "string" or (test("\\S") | not);
    select(length == 1) | .[0]
    | select(type == "object" and ((keys - ["filings"]) == ["options", "question"]) and (.question | type == "string" and test("\\S") and length <= $q)
      and (.options | type == "array" and length >= 2 and length <= 4 and all(type == "string" and test("\\S") and length <= $o)))
    | [.options | to_entries[] | select(.value | ltrimstr($w) | startswith($f)) | .key + 1 | tostring] as $m
    | select(if has("filings") then .filings | type == "object" and keys == $m and all(.[]; type == "array" and length >= 1 and length <= $fm
        and all(.[]; type == "object" and keys == ["body", "title"] and (.title | blank or length > $tm or test("[[:cntrl:]]") | not)
          and (.body | blank or length > $bm | not))) else $kept or $m == [] end)' "${2:-$1/$ASKFILE}" 2>/dev/null) \
    && [ -n "$r" ] || { echo "its decision file ${2:-$ASKFILE} is not one JSON object of a question (up to $ASKQMAX characters) and 2 to 4 options (up to $ASKOMAX characters each), and for each option that starts with $ASKFILING (and no other) its follow-ups in filings, {\"<option number>\": [{\"title\": \"...\", \"body\": \"...\"}]}, 1 to $ASKFMAX of them, a title up to $ASKTMAX characters on one line and a body up to $ASKBMAX$([ -n "${2:-}" ] || echo ', so the engine did not ask the owner')"; return 1; }
  printf '%s\n' "$r"
}
# Where askowner() keeps the checked question of <card>'s build that cannot resume: beside its kept work.
askkept() { printf '%s\n' "$ST/kept/$1/decision.json"; } # <card>
# The owner's decisions kept for the next builds of GitHub issue <issue> (decideissue()), which the brief puts after
# the issue's body (issuepart(), lib/session.sh): the section under DECIDEHEAD that carddecide() keeps in a body.
issuedecided() { printf '%s\n' "$ST/decided/$1.md"; } # <issue>
# The kept decisions of the GitHub issue <issue json> (issuedecided()), for the brief; nothing for none, or for a card
# with no GitHub issue (number 0: carddecide() keeps them in its body). Fails when they are there but cannot be read:
# a brief without them would build against the owner's decision.
decidedpart() { # <issue json>
  local n f d
  n=$(jq -r '.number | numbers' <<<"$1"); [[ $n =~ ^[1-9][0-9]*$ ]] || return 0
  f=$(issuedecided "$n"); [ -e "$f" ] || return 0
  d=$(<"$f") && printf '%s' "$d"
}
# The start of the brief's issue part (issuepart(), lib/session.sh), up to the issue's body, as a jq filter of the
# issue json: the kept decisions follow it (decidedpart(), askedbrief()).
ISSUEHEAD='"# Issue #\(.number): \(.title)\n\n\(.body)"'
# Option <n> of <question> (askread()'s output) of <card>; when it has none, why on stderr, naming how many it has, and fails.
askoption() { # <card> <question json> <option number>
  local o
  o=$(jq -r --arg a "$3" 'select($a | test("^[1-9]$")) | .options[($a | tonumber) - 1] | strings' <<<"$2")
  [ -n "$o" ] || { echo "conveyor: card $1 asked a decision of $(jq '.options | length' <<<"$2") options: give the number of one, 1 to $(jq '.options | length' <<<"$2"), not $(printf '%q' "$3"); nothing changed" >&2; return 1; }
  printf '%s\n' "$o"
}
# ASKFILEDO: the options of the Needs-you item of askfiling().
ASKFILEDO='["I filed it", "It is not needed"]'
# ASKHELDREL, ASKHELDKEEP: the options of the Needs-you item of a follow-up filed held (askfiled()). Bug they stop: with
# no options the Board showed the default, none, as the one answer, which closed the item and left the follow-up held.
ASKHELDREL='Release it' ASKHELDKEEP='Leave it held'
# What a follow-up of a FILE option filed held names when its question and option name no pipeline file and no
# reserved word (askfiled(), askholdwhy()): every one starts held.
ASKHELDWHY='work the owner has not released yet'
# askfiledre(): the one shape of a line of the list filed beside a kept question (askfiled(), askedfiled()): the
# filing's sha256 key, a tab, then what it became, in the form followups() notes its follow-ups in (<card>.fucards,
# lib/fufile.sh): #<issue number> for a GitHub issue, the card id for a card with no GitHub issue (askfiled() writes
# only issues; the engine before #3231 wrote card ids, kept for a card in flight over that change). Bug it stops: a
# FILE answer whose filing became a follow-up card wrote its card id, the reader knew only issue numbers, and the
# card that landed ended blocked. The card id's form is CARDIDRE's (lib/control.sh), narrowed to issue 0: askedfiled()
# builds the pattern when it runs, so it reads CARDIDRE whatever order the files were sourced in.
askfiledre() {
  local id=${CARDIDRE:?CARDIDRE (lib/control.sh) is not loaded}
  id=${id#^}; id=${id%'[0-9]+$'}
  printf '%s' $'[0-9a-f]+\t(#[1-9][0-9]*|'"${id}0)"
}
# Bug it fixes: an owner's chosen option that promised to file an issue or a card landed with nothing filed and
# nothing said, as a card session has no step that files one. The engine reads no promise from an option's words (a
# word list misses "open a ticket" and takes "do not file an issue"): the asking session marks such an option with
# ASKFILING at its start, or just after ASKWONTFIX (rules/card-core.md). When <option>, the option of <card> that was
# chosen (askowner(), decidekept()), has the mark, the owner's decision ledger gets a Needs-you item that names the
# card, <question> (an option such as "FILE: file it as its own card" names the work only through it) and the option,
# id file-<card>-<the sha256 of the question and the option (p_sha256(), lib/portable.sh); a 32-bit cksum gave two
# questions one id>: a second promise of the card (another option, or the same
# words to another question) is an item of its own, as the ledger shows one row an id. Nothing files the issue: the owner does. Its default is none, so auto decide leaves it to the owner. --reask:
# the same option chosen again asks again, and a like question of another card is no repeat. Prints nothing for any
# other option; fails, with the reason on stdout naming why (the ledger's error) and then the option not done, when
# the item is not added. Given <follow-ups> (the option's list of askread()'s filings, for an answer by number),
# askfiled() files them in place of the item: only an answer in words, or a question an older engine kept with no
# filings, gets the item.
askfiling() { # <card> <option> [<question>] [<follow-ups json>]
  local o q e id rc
  o=${2#"$ASKWONTFIX"}; [[ $o == "$ASKFILING"* ]] || return 0
  [ -z "${4:-}" ] || { askfiled "$1" "$2" "${3:-}" "$4"; return; }
  o=${2//[[:cntrl:]]/ }; o=${o:0:500}; q=${3:-}; q=${q//[[:cntrl:]]/ }
  # The cause goes first, the option after: each reader of a block reason (a repeated-block note, the Board, the
  # status) cuts a long one, and a cut that keeps the option alone hides why the card blocked. Of the ledger's error,
  # the last line: decision.sh's own (die()) ends it, after any line of bash's, with its "decision: " mark left out.
  # The words before the cause stay short: the cause can hold the ledger's path, and a host's path is long.
  id=$(printf '%s\n%s' "$q" "$o" | p_sha256) && [ -n "$id" ] \
    || { echo "Needs-you item got no id: the sha256 failed; so nothing filed the issue or card that the chosen option asks for, and the owner must file it by hand. The option: $o"; return 1; }
  id=file-$1-$id
  e=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" add "$id" \
    "Card $1: the chosen option asks for an issue or a card to be filed. A card cannot file one, so nothing filed it. File it by hand.${q:+ The question: $q} The option: $o" \
    none "conveyor engine: card $1 answered" --options "$ASKFILEDO" --reask "card $1 has a new answer" 2>&1 >/dev/null) \
    || { rc=$?; e=${e##*$'\n'}; e=${e#decision: }; e=${e//[[:cntrl:]]/ }; [ -n "${e// /}" ] || e="decision.sh add ended $rc, with no error text"
      echo "ledger refused the Needs-you item: $e; so nothing filed the issue or card that the chosen option asks for, and the owner must file it by hand. The option: $o"; return 1; }
  echo "conveyor: card $1: the chosen option asks for an issue or a card to be filed; nothing filed it, so the owner is asked to, in decision $id" >&2
}
# What the held follow-ups of the FILE option <option> of <question> name (askfiled()): "the path <entry>" when the
# question or the option names an entry of the pack's pipelineFiles, or a file under one (onpipeline(),
# lib/followups.sh), else "the word <word>" for the first word of what waits for the owner (heldlist(), the list
# `conveyor.sh auto reserved` prints) that they hold, whole word, case ignored (HELDIN); nothing for neither. Fails, with
# the cause on stdout, when a list cannot be read.
askholdwhy() { # <question> <option>
  local t="$1"$'\n'"$2" pipe res p w
  packget pipelineFiles pipe && heldlist res \
    || { echo "the pack's pipelineFiles or the list of auto reserved could not be read"; return 1; }
  if [ -n "$(onpipeline "$t" <<<"$pipe")" ]; then
    while IFS= read -r p; do [ -z "$(onpipeline "$t" <<<"$(jq -cn --arg p "$p" '[$p]')")" ] || { echo "the path $p"; return 0; }; done < <(jq -r '.[]' <<<"$pipe")
  fi
  w=$(jq -rRs --argjson l "$res" "$HELDIN"'heldnames($l) | .[0] // empty' <<<"$t") || { echo "the list of auto reserved could not be read"; return 1; }
  [ -z "$w" ] || echo "the word $w"
}
# The follow-ups <follow-ups> ({title, body} a follow-up, askread()) of the FILE option <option> of <question> that
# the answer to <card> chose, each filed, in the list's order, as a GitHub issue of this repository, whatever the
# card's kind and rules.followupissues, with the follow-up label and the labels of the card's issue: of a card with
# no GitHub issue, of the issue its entry follows up (parent, tcentry(), lib/partwait.sh); with neither, the area
# label of its text (cardarea()). Labels that cannot be read fail it. Each body gets the line "Follow-up of card
# <card>: the owner chose `<option>`". Each is filed held, as an issue filed where start=held is: only the owner or the
# Foreman releases it. Bug it stops: a follow-up card with no GitHub issue filed nothing, and a card of an issue filed
# cards that the loop picked at once, before the owner saw them. Its body ends, after that line, with the line HELDLINE (lib/paths.sh),
# which the pick holds it by (filedheld) before its hold is saved; then control hold holds it; and its log line and a
# Needs-you item of the ledger, id filedheld-<card>-<its key>, say "filed held: it names <what askholdwhy() gives,
# else ASKHELDWHY>; release it with control release <id>". Its options are ASKHELDREL and ASKHELDKEEP, with no default: askheldgone() (lib/needsask.sh) releases the
# follow-up on the owner's ASKHELDREL, asks again on any other answer but ASKHELDKEEP (an ASKHELDREL not the owner's
# too), and closes the item once the follow-up is no longer held or was released since it was asked.
# Each one filed is noted, by the sha256 of card, question, option, title and body (two follow-ups can share a
# title), in the file filed beside the card's kept question (askkept()), a line of the shape askfiledre() (this step
# writes an issue's line; a line with a card id is a follow-up card an earlier engine made), and one noted there, or beside the kept
# question of another card of the same work under that card's own key (askwork()), is not filed again: the same option
# chosen again (a retry's card, a second ask) files nothing more, and is named in the output too. Prints {"filed": [<issue number>, ...]}, each
# follow-up's issue in the list's order (decidekept() names them; the card's filed line reads the list, askedfiled()). A line on stderr
# (the log) for each one filed. Fails at the first that is not filed or not held, the cause first and then its title
# on stdout; those filed before it stay.
askfiled() { # <card> <option> <question> <follow-ups json>
  local f k t b i n e out id a p c g kc cs o=${2//[[:cntrl:]]/ } why l=() ids=()
  local lock=()
  [ -n "${LOCKHELD:-}" ] || lock=(locked)
  f=$(askkept "$1"); f=${f%/*}/filed
  # onpipeline() and heldlist() (lib/followups.sh, which loads lib/standing.sh), loaded here, outside askholdwhy()'s
  # subshell: a command such as decide may not have them.
  { declare -F onpipeline >/dev/null || . "$HERE/lib/followups.sh"; } \
    || { echo "the engine's follow-up readers could not be loaded; so no follow-up of the chosen option was filed"; return 1; }
  why=$(askholdwhy "$3" "$2") || { echo "$why; so no follow-up of the chosen option was filed"; return 1; }
  why=${why:-$ASKHELDWHY}
  # The issue whose labels each follow-up gets: the card's, else the one its entry of TACARDS follows up.
  p=${1##*-}
  [ "$p" != 0 ] || p=$(tcentry "$1" "$(jq -c '.cards | arrays' "$TACARDS" 2>/dev/null || echo '[]')" | jq -r '.parent | numbers' 2>/dev/null) || p=''
  if [ -n "$p" ]; then
    out=$(gh_run --timeout 20 issue view "$p" --json labels 2>&1) && mapfile -t l < <(jq -r '.labels | arrays | .[].name | strings' <<<"$out" 2>/dev/null) \
      && jq -e '.labels | arrays' <<<"$out" >/dev/null 2>&1 \
      || { e=${out//[[:cntrl:]]/ }; echo "the labels of #$p, the issue of card $1, could not be read: ${e:0:200}; so no follow-up of the chosen option was filed"; return 1; }
  fi
  # The cards of the same work (askwork()): a follow-up one of them filed is not filed again. Bug it stops: a retry's
  # card, whose id is in the key, filed again the follow-ups that a filing which failed part way had filed.
  cs=$(askwork "$1" "${1##*-}") || { echo "$cs; so no follow-up of the chosen option was filed"; return 1; }
  n=$(jq 'length' <<<"$4") || n=0
  for ((i = 0; i < n; i++)); do
    t=$(jq -r --argjson i "$i" '.[$i].title' <<<"$4") && b=$(jq -r --argjson i "$i" '.[$i].body' <<<"$4") \
      || { echo "follow-up $((i + 1)) of the chosen option could not be read; so it was not filed"; return 1; }
    id=''
    while IFS= read -r c; do
      g=$(askkept "$c"); g=${g%/*}/filed
      kc=$(printf '%s\n%s\n%s\n%s\n%s' "$c" "$3" "$2" "$t" "$b" | p_sha256) && [ -n "$kc" ] \
        || { echo "follow-up $((i + 1)) of the chosen option got no sha256 key; so it was not filed"; return 1; }
      [ "$c" != "$1" ] || k=$kc
      [ ! -e "$g" ] || [ -r "$g" ] || { echo "the list of the follow-ups filed, $g, cannot be read; so the follow-up \"$t\" was not filed"; return 1; }
      [ -n "$id" ] || id=$(grep -m 1 "^$kc"$'\t' "$g" 2>/dev/null) || id='' # kc: hex digits alone
    done <<<"$cs"
    [ -z "$id" ] || { id=${id#*$'\t'}; ids+=("${id#\#}"); continue; }
    b+=$'\n\n'"Follow-up of card $1: the owner chose \`$o\`"$'\n'"${HELDLINE/\%s/$why}"
    a=(--label "$FOLLOWUP"); for e in "${l[@]}"; do [ "$e" = "$FOLLOWUP" ] || a+=(--label "$e"); done
    [ -n "$p" ] || { { declare -F cardarea >/dev/null || . "$HERE/lib/areas.sh"; } && e=$(cardarea "$t" "$b" 2>/dev/null) && [ -n "$e" ] && a+=(--label "$e"); } || :
    out=$(gh_write issue create --title "$t" "${a[@]}" --body "$b" 2>&1) && id=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && id=${id##*/} && [ -n "$id" ] \
      || { e=${out//[[:cntrl:]]/ }; echo "GitHub did not file it: ${e:0:200}; so the follow-up \"$t\" was not filed"; return 1; }
    out=$("${lock[@]}" control hold "$id" 2>&1 >/dev/null) \
      || { e=${out//[[:cntrl:]]/ }; echo "#$id could not be held: ${e:0:200}; it is the follow-up \"$t\", filed, and it names $why"; return 1; }
    ids+=("$id"); id=#$id
    mkdir -p "${f%/*}" 2>/dev/null && printf '%s\t%s\n' "$k" "$id" 2>/dev/null >> "$f" \
      || { echo "$f could not be written, so a second answer would file it again: $id is the follow-up \"$t\", filed"; return 1; }
    e="filed held: it names $why; release it with control release ${id#\#}"
    out=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" add "filedheld-$1-$k" "Card $1: the follow-up $id \"$t\" of the chosen option $o was $e" \
      none "conveyor engine: card $1 answered" --options "[\"$ASKHELDREL\", \"$ASKHELDKEEP\"]" --reask "a held follow-up of its own, $id" 2>&1 >/dev/null) \
      || { e=${out##*$'\n'}; echo "ledger refused the Needs-you item of the held follow-up $id \"$t\": ${e//[[:cntrl:]]/ }; release it with control release ${id#\#} when it may start"; return 1; }
    echo "conveyor: card $1: the chosen option $o: follow-up $id $e: $t" >&2
  done
  jq -cn '{filed: ($ARGS.positional | map(tonumber? // empty))}' --args "${ids[@]}"
}
# The held issues that the FILE options chosen for <card> filed (askfiled(): the list filed beside each kept
# question), as a JSON array in the order filed, [] for none: an issue's number, or the card id of a filing that
# became a card with no GitHub issue (askfiledre()), as the filed line's outside names them; for the card's filed line (asked,
# landfile(), lib/cardland.sh; wontclose()). With them those of the earlier cards of the same work (askwork()), as an answer that decide keeps for
# a blocked card files them on that card: for a card of GitHub issue <issue>, each card of the issue since another card
# of it landed (a retry gives the issue a new card); for a card with no GitHub issue, each card its entry of TACARDS
# was (tcentry(), lib/partwait.sh). Bug it stops: the card's record named none of the issues filed. Fails, with the
# cause on stdout, when the records or a list cannot be read, or a list has a line of another shape (named).
# ASKEDUNREAD: the reason of the block of a landed card whose failure was this read (landfile(), lib/cardland.sh),
# which `retry` reads to run that step again (refiling(), commands/retry.sh).
# shellcheck disable=SC2034 # read by landfile() (lib/cardland.sh) and refiling() (commands/retry.sh)
ASKEDUNREAD="the card landed, but the engine could not read the held issues that the owner's FILE answers filed, so no filed line names them"
askedfiled() { # <card> <issue>
  local c f l cs re ids=()
  re=$(askfiledre 2>&1) || { echo "the shape of a filed list's line is unknown: $re"; return 1; }
  cs=$(askwork "$1" "$2") || { echo "$cs"; return 1; }
  while IFS= read -r c; do
    f=$(askkept "$c"); f=${f%/*}/filed
    [ -n "$c" ] && [ -e "$f" ] || continue
    l=$(grep -m 1 -nvxE "$re" "$f" 2>&1)
    [ -r "$f" ] && [ -z "$l" ] || { echo "the list of the held issues filed for card $c, $f, cannot be read or has a line of another shape: ${l:0:200}"; return 1; }
    mapfile -t -O "${#ids[@]}" ids < <(cut -f 2 "$f")
  done <<<"$cs"
  jq -cn '$ARGS.positional | map(if startswith("#") then .[1:] | tonumber else . end)' --args "${ids[@]}"
}
# The cards of the same work as <card> of GitHub issue <issue> (0 for none), <card> with them, one a line: for an issue,
# each card of it since another card of it landed; else each card its entry of TACARDS was (tcentry(), lib/partwait.sh).
# With no such entry (the trim of tcput(), lib/testaction.sh, dropped it, as it may while a landed card's filing step
# has yet to block it), each card whose picked line names the same entry as the card's (tctake(), lib/testaction.sh).
# Bug: `retry <card>` of such a card filed only its own FILE answers' issues, not those of the cards before it.
# For askedfiled() and askfiled(). Fails, with the cause on stdout, when the records do not read.
askwork() { # <card> <issue>
  local e
  if [ "$2" = 0 ] && e=$(tcentry "$1" "$(jq -c '.cards | arrays' "$TACARDS" 2>/dev/null || echo '[]')") && [ "$e" != null ]; then
    jq -r --arg c "$1" '[$c, (objects | .card, (.was // [])[])] | map(strings) | unique[]' <<<"$e" \
      || { echo "the entry of card $1 in $TACARDS could not be read"; return 1; }
    return
  fi
  # A retry moves earlier attempts out of cards. Merge by time before cutting at the last landing.
  (set -o pipefail; { endedrecs && stdb ask issue retried "$2" -- issue cards "$2"; } | jq -rn --arg c "$1" --argjson n "$2" '
    [inputs | objects | select(.issue == $n)]
    | if $n == 0 then
        (first(.[] | select(.card == $c and .step == "picked") | .entry | strings) // null) as $e
        | map(select($e != null and .step == "picked" and .entry == $e))
      else sort_by(.time, .card)
        | (map(.step == "landed" and .card != $c) | rindex(true) // -1) as $k
        | .[$k + 1:]
      end | map(.card | strings) + [$c] | unique[]') \
    || { echo "the records for card $1 could not be read"; return 1; }
}
# One build session of <card> (each one cardbuild(), lib/card.sh, runs): session() with ASKOK, then askall(). Prints
# the fields of the step's line; fails with the reason the card is blocked with. Given <plan> (planneed(),
# lib/modelpick.sh), as each build session of cardbuild() (lib/card.sh) is, its tries run with PLANREQ <plan>, which
# builder() (lib/session.sh) gives them as CONVEYOR_PLAN_REQUIRED: session1() removes the plan file an earlier session
# left in the card's briefs folder before each fresh try (the first, and one after an API refusal or a stall that
# resumes nothing), and a warm resume (a cut-off session's, an owner's answer's) keeps it.
# For a repair the plan file stays and CONVEYOR_PLAN_REQUIRED is 0.
buildsession() { # <card> <issue> <worktree> <prompt> [<plan: 0 or 1>]
  # shellcheck disable=SC2034 # PLANREQ is read by session1() and builder() in lib/session.sh
  local t PLANREQ=${5:-}
  t=$(ASKOK=1 session "$3" "$4") || { printf '%s\n' "$t"; return 1; }
  askall "$1" "$2" "$3" "$t"
}
# askowner() for each request a build session of <card> left in <worktree>, until the resumed session ends with none.
# <fields> are those of every session of the step not yet on a line, folded (BOTHTRIES, lib/reviewretry.sh): askowner()
# gives them to the dollar limits before the answer's session starts, and charges them to the blocked line when it
# fails. Prints the step's fields; fails with the reason the card is blocked with.
askall() { # <card> <issue> <worktree> <fields>
  local t=$4
  while [ -e "$3/$ASKFILE" ]; do t=$(askowner "$1" "$2" "$3" "$t") || { printf '%s\n' "$t"; return 1; }; done
  printf '%s\n' "$t"
}
# After the build session of <card> ended with ASKFILE in its worktree: asks the owner, waits for the answer and
# resumes that session with it (ASKRESUME, session1(), lib/session.sh), on the seat it ran on (ASKSEAT: the model its
# <worktree>.claudelast names, on its CLI, at its effort), not the builder's seat of the time of the answer. The answer
# starts the build step again (began(), lib/card.sh: a start line), so the belt and health show the card building, not
# waiting; with no room under the cap, the start line of its wait for room (caphold(), waitFor: cap) comes first. Until that line, the answered mark (<worktree>.answered, decideanswer()) keeps the card out of health's and
# the snapshot's asks; it is removed after the start line and on each failure after the answer. The asking session is
# not on a line yet, so the dollar limits read it as one more build line (SPENTMORE, spent(), lib/records.sh) before
# the resumed session starts. Prints the resumed session's fields, the asking session's
# folded in as its first try (BOTHTRIES, lib/reviewretry.sh), so the build line prices both. Before the resume, the answer
# (who chose which option, a won't-fix one too) is kept for the card's review and fix sessions (answerkeep()), after
# its filing (askfiling()): a filing that fails keeps no answer, so a retry asks again. Fails, with
# the reason the card is blocked with, the file removed and the asking session's fields in <worktree>.spent
# (askspent()), so the blocked line prices it: a request past ASKMAX, a file of another shape, a missing or
# invalid build record, an answer that could
# not be kept, an option that promises a filing whose follow-up was not filed (askfiling()), or a resumed session
# that did not start or failed.
askowner() { # <card> <issue> <worktree> <the asking session's fields>
  local c=$1 wt=$3 k q id a o f s m ch w='' who='' t=''
  rm -f "$wt.spent"
  k=$(stdb ask card "$c" | jq -s 'map(select(.step == "decision")) | length') && [[ $k =~ ^[0-9]+$ ]] \
    || { askspent "$wt" "$4"; echo "the card records could not be read to count the decisions this card asked"; return 1; }
  [ "$k" -lt "$ASKMAX" ] || { askspent "$wt" "$4"; echo "asked more than $ASKMAX decisions"; return 1; }
  q=$(askread "$wt") || { askspent "$wt" "$4"; echo "$q"; return 1; }
  s=$(jq -ces --argjson f "$4" --arg agents "$CLINAMES" --arg ore "$OCIDRE" '
    select(length == 1) | .[0] | objects
    | {agent: "claude"} + .
    | select(.step == "build" and (.agent as $a | $agents | split(" ") | any(. == $a)))
    | (if .agent == "opencode" or .agent == "antigravity" then $ore else "^[0-9A-Za-z-]+$" end) as $re
    | select((.id | type == "string" and test($re) and (test("^-|\n") | not))
        and (.model | type == "string" and (test("[[:cntrl:]]") | not)))
    | {id, seat: {model, agent, effort: ($f.effort | strings // "")}}' "$wt.claudelast" 2>/dev/null) \
    && modelname "$(jq -r .seat.model <<<"$s")" && id=$(jq -r .id <<<"$s") \
    || { askspent "$wt" "$4"; f=$(askkept "$c")
      # Its checked question kept, for decide (decidekept()), which the reason names; a keep that fails says decide
      # cannot take a number of it. The reason's start is the ask blockwhy() (lib/snapshot.sh) matches.
      if mkdir -p "${f%/*}" 2>/dev/null && printf '%s\n' "$q" 2>/dev/null > "$f"; then f="; its question is kept: \`conveyor.sh decide $c <option number>\` keeps the answer for the card's next build"
      else rm -f "$f"; f="; its question could not be kept in $f, so decide takes no option number of it"; fi
      echo "$ASKFILE asks for a decision, but the saved build record is missing or invalid$f"; return 1; }
  # The answered mark too (decideanswer()): one an earlier answer left must not hide this question from the asks.
  # The line holds the question and its options alone (the records' Decision shape): the follow-ups stay in $q.
  rm -f "$wt.decided" "$wt.answered"; record "$c" "$2" decision ok "$(jq -c '{decision: {question, options}}' <<<"$q")"
  # No time limit: the answer (decideanswer(): the owner's, auto decide's or a Foreman's) or the end of this process (shut) ends the wait. Looked for
  # each LIVE seconds (the pack's tunables.live), as a running step's live record is written. The card is parked
  # meanwhile: idle and off the cap (capmark() wakes the loop to fill its slot), until the answer or a failure after it.
  : > "$wt.idle"; capmark "$c" decision
  until [ -e "$wt.decided" ]; do sleep "$LIVE"; done
  # t: when decide took the answer (the answer file's mtime, which decideanswer() sets before its link, so it comes with
  # the answer) and when this wait read it, for the start line's answer times (anstimes()).
  read -r t _ < <(p_mtimes "$wt.decided") || :; [[ $t =~ ^[0-9]+$ ]] && t=$(jq -rn --argjson t "$t" '$t | todate') || t=''
  a=$(<"$wt.decided"); rm -f "$wt.decided" "$wt/$ASKFILE"
  t=$t$'\n'$(clock)
  # A second line "decision": an answer that is not the owner's (decideanswer()). Any other second line leaves $a no number.
  # The resumed session is told who chose (who: empty for the owner), for any option, not only a won't-fix one.
  [[ $a != *$'\n'decision ]] || { a=${a%$'\n'decision}; w=$ASKNOTOWNER; who=$ASKNOTWHO; }
  o=$(jq -r --arg a "$a" '($a | tonumber? // 0) as $n | select($n >= 1) | .options[$n - 1] | strings' <<<"$q") && [ -n "$o" ] \
    || { rm -f "$wt.answered" "$wt.nocap" "$wt.idle"; askspent "$wt" "$4"; echo "the answer to its decision, $(printf '%q' "${a:0:20}"), is not one of its options"; return 1; }
  if [[ $o == "$ASKWONTFIX"*[![:space:]]* ]]; then w="${w}option $a: $o"; else w=''; fi
  # The filing first, then the keep: an answer kept before a filing that fails is built on by the retry's card, which
  # files nothing, so the card could land without the issue its answer asked for.
  f=$(askfiling "$c" "$o" "$(jq -r .question <<<"$q")" "$(jq -c --arg a "$a" '.filings[$a] // empty' <<<"$q")") || { rm -f "$wt.answered" "$wt.nocap" "$wt.idle"; askspent "$wt" "$4"; echo "$f"; return 1; }
  # ch: who chose which option, in the resumed session's message and in the decision kept for the card's later sessions.
  # Keep the choice first: dwaccepted reads only that line, as the session can put any lines in the question or option.
  ch=$(jq -rn --arg a "$a" --arg o "$o" --arg w "$who" '"\(if $w == "" then "The owner" else ($w | .[0:1] | ascii_upcase) + ($w | .[1:]) end) chose option \($a): \($o)"') \
    && f=$(answerkeep "$c" "$2" "$ch"$'\n'"$(jq -r '"The build session asked: \(.question)"' <<<"$q")" 2>&1) \
    || { rm -f "$wt.answered" "$wt.nocap" "$wt.idle"; askspent "$wt" "$4"; echo "the answer to its decision could not be kept for its review and fix sessions: ${f:0:400}"; return 1; }
  t=$t$'\n'${f##*$'\n'}
  # On stderr, the log's: what began() says (switchcode(): a card that takes a newer commit) is no part of the fields
  # this prints, which the build line is written from (dwfields(), lib/donewhen.sh). Its start line ends the decision
  # step, so the answered mark is no longer read. The issues a FILE option filed (askfiled()) go on the card's filed
  # line once it lands (askedfiled()).
  # Before it, the card waits for room under the cap: the loop may have filled its slot while it was parked.
  rm -f "$wt.nocap" "$wt.idle"
  caphold "$c" "$2" "$wt" build "got the answer to its decision" >&2 \
    || { rm -f "$wt.answered"; askspent "$wt" "$4"; echo "the answer to its decision is kept, but the mark of its wait for room under the card cap, ${wt##*/}.capheld, could not be written"; return 1; }
  began "$c" "$2" build "$(anstimes "$t")" >&2
  rm -f "$wt.answered"
  m=$(jq -c --arg c "$c" --argjson n "$2" --arg r "$REPO" 'del(.ok) + {card: $c, issue: $n, repo: $r, step: "build", time: (now | todate)}' <<<"$4")
  # Locals, not assignments before the call: those are exported to every process the resumed session starts, and an
  # engine process among them would resume this session in another card's builds (conveyor.sh drops them too).
  # shellcheck disable=SC2034,SC2155 # read by session1() (lib/session.sh), which session() calls; $s is checked above
  local ASKRESUME=$id ASKSEAT=$(jq -c .seat <<<"$s")
  f=$(ASKOK=1 SPENTMORE=$m session "$wt" "$(jq -r --arg ch "$ch" --arg w "$who" '(if $w == "" then "# The owner'"'"'s decision" else "# The answer to your decision" end)
    + "\nYou asked: \(.question)\n\($ch)\nGo on with the issue on that choice."' <<<"$q")") \
    || { askspent "$wt" "$4"; echo "$f"; return 1; }
  # wontfix: this answer's alone, never an earlier answer's (the asking session's fields, of an earlier resume) nor one
  # of the session's own fields.
  jq -c --argjson f "$(jq -c '{reason: "it asked the owner a decision", spent: del(.ok, .wontfix)}' <<<"$4")" --arg w "$w" \
    "$BOTHTRIES"' | del(.wontfix) | if $w == "" then . else . + {wontfix: $w} end' <<<"$f"
}
# The answer to the question of <card> of <issue>, as <decision> (the question, and who chose which option), kept for
# the card's later sessions by the writer of its kind: a GitHub issue card's in the kept decisions of its issue
# (issuedecide(), under the records' lock), which askedbrief() puts in card()'s prompt; a main-red fix card's on its
# entry of MAINRED (reddecide(), lib/redfix.sh), which redbrief() (lib/cardred.sh) reads before each session; any other
# card's with no GitHub issue on its entry of TACARDS (tcanswer(), lib/testcardact.sh, as decide writes one), which the
# entry's next card is built from (testcardissue()). Bug: the answer went only to the resumed build session, so a fix
# round could follow a finding that asks for the option the answer did not pick. askowner() runs it only once the
# answer's filing (askfiling()) is done: a card whose filing failed keeps no answer. Prints the time it was kept, taken
# once the writer's lock is held. Bug: the time was taken before the lock, so a wait for it was not in the kept time.
# Fails, with why on stderr, when it is not kept.
answerkeep() { # <card> <issue> <decision>
  if [ "$2" != 0 ]; then locked issuedecidenow "$2" "$3"
  elif jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1; then reddecide "$1" now "$3"
  else { declare -F tcanswer >/dev/null || . "$HERE/lib/testcardact.sh"; } && locked tcanswer "$1" now "$3"; fi # sourced on use, as fufile() does
}
# issuedecide() of <issue> with the clock's time now, printed when kept. For answerkeep(), under the records' lock.
issuedecidenow() { # <issue> <decision>
  local at
  at=$(clock) && issuedecide "$1" "$at" "$2" && printf '%s\n' "$at"
}
# card()'s prompts with the decisions kept for its GitHub issue (decidedpart()) as they are now, after the
# issue's body (ISSUEHEAD, lib/session.sh), in place of those it holds (card()'s asksaid: those it was made with), so a
# decision askowner() kept reaches each later session, review and fix. redbrief() (lib/cardred.sh) calls it before each of
# them. sprompt stays as it is when the decisions did not change; when they do not read, it stays so too, with a line
# on stderr. With made (card(), just after it made sprompt), it only sets asksaid to the decisions kept now.
askedbrief() { # [made]
  local d h
  [ "${1:-}" != made ] || { asksaid=$(decidedpart "${issue:-null}") || asksaid=''; return 0; }
  [ -n "${issue:-}" ] && [ -n "${sprompt:-}" ] && [ -v asksaid ] || return 0 # a caller with no card() prompt
  d=$(decidedpart "$issue") || { echo "conveyor: the decisions kept for the issue of this card could not be read, so its prompt keeps those it holds" >&2; return 0; }
  [ "$d" != "$asksaid" ] && h=$(jq -j "$ISSUEHEAD"' + "."' <<<"$issue") && h=${h%.} && [[ $sprompt == *"$h$asksaid"* ]] || return 0
  sprompt=${sprompt/"$h$asksaid"/"$h$d"}
  rprompt=${rprompt/"$h$asksaid"/"$h$d"}
  asksaid=$d
}
# At the review step of <card> whose staged change is no change (nochange(), lib/followups.sh): when the card's last
# session line (build, fix or rebase) is a build line with an answer to its decision (the owner's, auto decide's or a
# Foreman's) that ends the card with no change (wontfix, askowner(): the engine writes it from that answer) and the worktree is
# untouched, the card closes with no review (wontclose(), under the lock), else it is blocked with why. Fails, and does
# nothing, for any other card: nochange() then goes on as before.
wontfix() { # <card> <issue> <worktree>
  local a err
  a=$(stdb ask card "$1" 2>/dev/null | jq -rn --arg c "$1" '[inputs | objects | select(.card == $c and (.step | IN("build", "fix", "rebase")))] | last // {}
    | select(.step == "build") | .wontfix | strings | .[0:1000]' 2>/dev/null)
  [ -n "$a" ] && [ -z "$(git -C "$3" status --porcelain 2>&1)" ] || return 1
  reading fresh >/dev/null 2>&1 # the after reading of the closed line, asked for outside the lock
  if err=$(locked wontclose "$1" "$2" "$a"); then clean "$3"; else ncblock "$1" "$2" "$3" "$err." ''; fi
}
# The closed line of <card>, its reason the answer, and its issue (none for issue 0) closed as not planned with that
# answer as its comment. Each names the owner only for the owner's answer: one that starts ASKNOTOWNER (auto decide's,
# a Foreman's) names it as such. The held issues that the card's FILE answers filed (askedfiled(): a WONT-FIX: FILE:
# answer files them, and the card lands nothing, so landfile() never names them) go on a filed line of their own,
# {asked: [...]}, each an issue number or the card id of a follow-up card an earlier engine made, just before the closed line, which stays the card's last line. Bug it stops: such a card's record
# named no issue its answer filed. A list that cannot be read refuses the close. Prints the reason when it fails.
wontclose() { # <card> <issue> <answer: [ASKNOTOWNER]option <n>: <text>>
  local err l fa fl='' who='the owner' a=$3
  [[ $a != "$ASKNOTOWNER"* ]] || { who=$ASKNOTWHO; a=${a#"$ASKNOTOWNER"}; }
  fa=$(askedfiled "$1" "$2") || { echo "$who chose to end the card with no change, but the engine could not read the held issues that the FILE answers filed, so it did not close the issue: $fa"; return 1; }
  [ "$fa" = '[]' ] || fl=$(line "$1" "$2" filed ok "{\"asked\":$fa}") \
    || { echo "$who chose to end the card with no change, but the engine cannot make the filed line that names the held issues $fa, so it did not close the issue"; return 1; }
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "Won't fix: $who chose to end the card with no change, $a" --argjson e "$(ending)" --argjson w "$(waited)" '{reason:$r} + $e + $w')") \
    || { echo "$who chose to end the card with no change, but the engine cannot make the closed line, so it did not close the issue"; return 1; }
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --reason "not planned" --comment "Conveyor card $1 changed nothing: $who chose to leave this issue as it is, $a" 2>&1 >/dev/null) \
    || { echo "$who chose to end the card with no change. The engine could not close the issue:${err:0:400}"; return 1; }
  [ -z "$fl" ] || append "$fl" || { echo "the engine closed the issue, but it could not write the filed line that names the held issues $fa"; return 1; }
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}
# The start line's answer times after a decision (askowner()), from <times>: three lines, when decide took the answer
# (the answer file's mtime, decideanswer()), when askowner()'s wait read it, and when answerkeep() kept it (empty for a card
# that keeps none). Each is a time of clock() or null. From decided to read is the wait's poll, from read to kept the
# records' lock and the keep, from kept to the start line's own time the rest. Bug: the start line had no time of these
# steps, so a delay between decide and the card's build could not be put on one of them.
anstimes() { # <times>
  jq -cR --slurp 'split("\n") as $t | {answerAt: ({decided: $t[0], read: $t[1], kept: $t[2]}
    | map_values(if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") then . else null end))}' <<<"$1"
}
# The asking session's fields (askowner()) in <worktree>.spent, which block() (lib/push.sh) puts on the blocked line's
# spent, so the card and its issue are charged for it: folded (BOTHTRIES) into what a failed resumed session left there,
# else a build step of their own. [reason] and [step] identify the session before a failed resume.
askspent() { # <worktree> <the asking session's fields> [reason] [step: build (the default) or fix]
  local f s
  f=$(jq -c --arg r "${3:-it asked the owner a decision}" '{reason: $r, spent: del(.ok)}' <<<"$2") || return 0
  if [ -s "$1.spent" ] && s=$(jq -ce --argjson f "$f" "$BOTHTRIES" "$1.spent" 2>/dev/null); then printf '%s\n' "$s" > "$1.spent"
  else jq -c --arg s "${4:-build}" '{step: $s} + del(.ok)' <<<"$2" > "$1.spent"; fi
}
# A card's own process (CONVEYOR_CARDRUN) is refused, and a card session's Edit or Write of a <card>.decided file, or of
# its <card>.answered mark, is refused by conveyor/guards/decided-write-guard.sh (conveyor/card-settings.json).
# buildersandbox() also protects the ledger that askcards() reads to issue decide.
# `conveyor.sh decide <card> <option number> [--asked <time>]`: the owner's answer to the decision <card> waits on (its last line a
# decision step, and ASKFILE still in its worktree), an option number of that step. The number goes to
# <worktree>.decided, which askowner() waits for, and the file is removed, so a second answer finds no decision; then
# <worktree>.answered marks the card answered for health's and the snapshot's asks. With
# CONVEYOR_DECIDEBY decision (askcards(), lib/needsask.sh: a ledger answer not marked as the owner's) a second line
# "decision" follows the number, so a won't-fix close does not credit the owner (wontclose()); any other value is refused.
# The file's mtime is when decide took the answer.
# <worktree>.decided appears whole or not at all: the number is written to a file of this call's own first, then linked
# to that name, which fails when an answer is there already. Exit 3
# and no line when the card waits on no decision: testaction.sh then reads the call as a decision kept on the card
# (carddecide(), lib/testcardact.sh: in its entry, or in its GitHub issue's body). Exit 2 and a line when the number
# is no option, or the card was answered already, or when the card waits on no decision and the decision is only
# digits: a bare option number is no decision in words, and carddecide() would keep it as the decision text; but such a
# number, or a decision in words, of a card with a kept question (its build asked, askowner()) goes to
# decidekept(). With --asked <time> (the Board's option buttons: the time of the
# decision line whose question the button shows), exit 2 and a line, never 3, unless the card waits on that very
# decision: a button of a question the card no longer asks (it asks another, or it was answered, shut or blocked) never
# answers another question, nor keeps its number as a blocked card's decision.
decideanswer() { # <card> <option number> [--asked <time>]
  local wt=$CARDS/${1:-} q o d tk at='' # ${1:-}: with no card, the usage of carddecide() is printed (exit 3), not an unset-variable error
  # A card's own process (CONVEYOR_CARDRUN, cardrun(), lib/run.sh), its sessions too, answers no decision and keeps
  # none (exit 2: carddecide() is not run): a build session must not answer another card's question, or close it as
  # won't fix. The owner's, the Board's and auto decide's calls run outside any card.
  [ -z "${CONVEYOR_CARDRUN:-}" ] || { echo "conveyor: decide runs in card $(printf '%q' "$CONVEYOR_CARDRUN")'s own process (CONVEYOR_CARDRUN): a card answers no decision; nothing changed" >&2; return 2; }
  if [ $# = 4 ] && [ "$3" = --asked ]; then
    at=$4
    [[ $1 =~ $CARDIDRE ]] || { echo "conveyor: $(printf '%q' "$1") is no card id; nothing changed" >&2; return 2; }
  else
    [ $# = 2 ] && [[ $1 =~ $CARDIDRE ]] || return 3 # CARDIDRE: lib/control.sh, which testaction.sh sources
  fi
  q=$(stdb ask card "$1" 2>/dev/null | jq -cs --arg c "$1" 'map(select(.card == $c)) | last | select(.step == "decision" and (.decision | type) == "object") | {at: .time, d: .decision}' 2>/dev/null)
  if [ -n "$at" ]; then
    [ -n "$q" ] && [ -e "$wt/$ASKFILE" ] && [ "$(jq -r .at <<<"$q")" = "$at" ] \
      || { echo "conveyor: card $1 waits on no decision asked at $(printf '%q' "$at") now: it asks another, or it was answered, shut or blocked; nothing changed" >&2; return 2; }
  else
    # A bare number names an option of an asked decision: with none waiting, carddecide() would keep the number itself;
    # of a card whose build asked and blocked, an option of its kept question, and words its decision
    # (decidekept(): a card of a GitHub issue too, which carddecide() refuses).
    [ -n "$q" ] && [ -e "$wt/$ASKFILE" ] || { [ ! -e "$(askkept "$1")" ] || { locked decidekept "$1" "$2"; return; }
      [[ $2 =~ ^[0-9]+$ ]] || return 3
      echo "conveyor: card $1 waits on no decision its build session asked, so $2 names no option: give the decision in words; nothing changed" >&2; return 2; }
  fi
  q=$(jq -c .d <<<"$q")
  o=$(askoption "$1" "$q" "$2") || return 2
  case ${CONVEYOR_DECIDEBY:-} in '' | decision) ;; *) echo "conveyor: CONVEYOR_DECIDEBY is $(printf '%q' "$CONVEYOR_DECIDEBY"): it is decision (an answer not the owner's) or unset (the owner's); nothing changed" >&2; return 2 ;; esac
  # The answer file's mtime is when decide took the answer, set before the link, so a wait that reads the answer at once
  # has it too (askowner(): anstimes()). Its lines stay as before: a wait an older engine runs reads them. Bugs: the
  # time was only in the answered mark, written after the link; an added line "at <time>" made an older wait refuse it.
  tk=$(clock 2>/dev/null)
  d=$wt.decided.$$; printf '%s\n' "$2" ${CONVEYOR_DECIDEBY:+"$CONVEYOR_DECIDEBY"} > "$d" || { rm -f "$d"; echo "conveyor: the answer of card $1 could not be written to $d; nothing changed" >&2; return 2; }
  [ -z "$tk" ] || touch -d "$tk" "$d" 2>/dev/null || :
  ln "$d" "$wt.decided" 2>/dev/null || { rm -f "$d"; echo "conveyor: card $1 has an answer to its decision already; nothing changed" >&2; return 2; }
  rm -f "$d"
  rm -f "$wt/$ASKFILE"
  # The answered mark: health and each snapshot read leave the card out of their asks from now (answeredmarks(),
  # lib/paths.sh: with ASKFILE gone, as here), not from the start line its own process writes when it reads the answer
  # (askowner(), which removes the mark). Only after the link: a refused second answer writes none. It holds the time
  # decide took the answer, which each snapshot read puts on the card's belt row (answeredAt, commands/snapshot.sh).
  printf '%s\n' "$tk" 2>/dev/null > "$wt.answered" || echo "conveyor: card $1's answered mark could not be written to $wt.answered: it shows as asking until its build starts again" >&2
  echo "conveyor: card $1 goes on with option $2: $o"
}
# `conveyor.sh decide <card> <option number | decision>` of a card whose build asked a decision and was
# blocked (askowner()): option <n> of its kept question (askkept(), checked again by askread()), or the decision in
# words, is kept as the owner's decision for the card's next build, under the lock: on a card with no GitHub issue by
# carddecideno() (lib/testcardact.sh), on a card of a GitHub issue by decideissue(); `retry` then starts a new build with
# it in its brief, and no session is resumed. Exit 2 and a line, nothing changed, for a number that is no option (it
# names how many there are), a kept file of another shape (named), a blank decision, and an answer that is not the
# owner's (CONVEYOR_DECIDEBY: the decision is kept as the owner's), and a card whose keeper would refuse (decidefresh()).
# Then, for an option (or words) that starts ASKFILING, askfiling()'s follow-ups of an option number (askfiled()), else
# its item, exit 1 and a line, no decision kept, when one is not filed or added; a line that names the held issues
# filed. Then the keeper's own exit and lines.
decidekept() { # <card> <option number | decision>
  local q o=$2 e
  if [[ $2 =~ ^[0-9]+$ ]]; then
    q=$(askread "" "$(askkept "$1")") || { echo "conveyor: card $1 kept the question its build asked, but $q; nothing changed" >&2; return 2; }
    o=$(askoption "$1" "$q" "$2") || return 2
  else
    # Words too: askfiling() names the work through the question. A kept file that does not read gives none, as the
    # words need no option of it.
    q=$(askread "" "$(askkept "$1")") || q=''
  fi
  [[ -n ${o//[[:space:]]/} ]] || { echo "usage: conveyor.sh decide <card id> <decision>" >&2; return 2; }
  [ -z "${CONVEYOR_DECIDEBY:-}" ] || { echo "conveyor: an answer to the question card $1 kept is kept as the owner's decision for its next build, so it is the owner's alone, not one of CONVEYOR_DECIDEBY $(printf '%q' "$CONVEYOR_DECIDEBY"); nothing changed" >&2; return 2; }
  # The follow-ups of a number's option alone: words have none, so they get the Needs-you item. Filed before the
  # decision is kept: a decision kept before a filing that fails is built on by the retry's card, which files nothing.
  # A card whose keeper would refuse the decision (decidefresh(): stale, in flight, landed, closed) files nothing either.
  decidefresh "$1" || return
  e=$(askfiling "$1" "$o" "${q:+$(jq -r .question <<<"$q")}" "$([[ ! $2 =~ ^[0-9]+$ ]] || jq -c --arg a "$2" '.filings[$a] // empty' <<<"$q")") \
    || { echo "conveyor: card $1 keeps no decision, as $e" >&2; return 1; }
  [ -z "$e" ] || jq -r --arg c "$1" '.filed | select(length > 0) | "conveyor: card \($c): the chosen option filed \(map("#\(.)") | join(", ")), held until a release"' <<<"$e" 2>/dev/null || :
  if [[ $1 =~ -0$ ]]; then carddecideno "$1" "$o"; else decideissue "$1" "$o"; fi
}
# The owner's decision <decision> on <card> of a GitHub issue, whose build asked (decidekept()), under
# the lock: added to the issue's kept decisions (issuedecided()), under DECIDEHEAD with the scope line
# DECIDECARD and a heading of its time, each line quoted, as carddecide() keeps one; the brief of each next card of
# the issue holds them after its body (issuepart()). Refused, naming its state (tcfixed(), lib/partwait.sh), when the
# card or the issue's last card is in flight, landed or closed: no card then builds with it. Exit 2 and a line when
# refused; 1 when a record does not read or is not written. Nothing changes then.
decideissue() { # <card> <decision>
  local n at
  n=$(decideissuefresh "$1") || return
  at=$(clock)
  issuedecide "$n" "$at" "$2" || return 1
  echo "conveyor: issue #$n keeps the owner's decision of $at: its next card is built and reviewed with it (give the blocked card back with \`conveyor.sh retry $n\`)"
}
# Prints the GitHub issue of <card>, or refuses as decideissue() does (exit 2 and a line on stderr) when the card or the
# issue's last card is in flight, landed or closed (tcfixed()); 1 when a record does not read. Read only.
decideissuefresh() { # <card>
  local n why c
  n=$(cardall "$1" | jq -rs 'map(select(.step == "picked")) | first | .issue | numbers') && [[ $n =~ ^[1-9][0-9]*$ ]] \
    || { echo "conveyor: the GitHub issue of card $1 could not be read from its lines; nothing changed" >&2; return 1; }
  for c in "$1" "$(stdb ask issue cards "$n" 2>/dev/null | jq -rs 'map(.card | strings) | last // ""')"; do
    [ -n "$c" ] || continue
    why=$(tcfixed "$c") || { echo "conveyor: the lines of card $c could not be read; nothing changed" >&2; return 1; }
    [ -z "$why" ] || { echo "conveyor: card $c of issue #$n $why, so no next card would build with the decision; nothing changed" >&2; return 2; }
  done
  echo "$n"
}
# The keepers' refusals of a decision on <card> (decidekept()), read before its FILE answer's filing: the card, else the
# newest card of its issue (decideissuefresh()) or of its entry of TACARDS (carddecideentry(), lib/testcardact.sh), in
# flight, landed or closed, or the card no longer its entry's card. Exit 2 and a line on stderr, as the keeper refuses;
# 1 when a record does not read. Bug it stops: decide filed the held issues of a card whose retry's card was in flight,
# then the keeper refused the answer. Keep the records lock through filing and saving so retry cannot replace the card.
decidefresh() { # <card>
  local why rec
  why=$(tcfixed "$1") || { echo "conveyor: the lines of card $1 could not be read; nothing changed" >&2; return 1; }
  [ -z "$why" ] || { echo "conveyor: card $1 $why; $DECIDEONLY; nothing changed" >&2; return 2; }
  [[ $1 =~ -0$ ]] || { decideissuefresh "$1" > /dev/null; return; }
  if [ ! -e "$TACARDS" ]; then rec='[]'; else rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; return 1; }; fi
  # No entry: a main-red fix card, or a land-branch card that its keeper gives one; tcfixed() above is their check.
  rec=$(tcentry "$1" "$rec") || return 1
  [ "$rec" = null ] || carddecideentry "$1" "$rec"
}
# Decision <decision> of time <time> added to the kept decisions of GitHub issue <issue> (issuedecided()), under
# DECIDEHEAD with the scope line DECIDECARD, each line quoted (DECIDEJQ). For decideissue() and askowner(), under the
# records' lock. Fails, with a line on stderr, when the file does not read or is not written: nothing changes then.
issuedecide() { # <issue> <time> <decision>
  local f b=''
  f=$(issuedecided "$1")
  [ ! -e "$f" ] || b=$(<"$f") || { echo "conveyor: the decisions kept for issue #$1 in $f could not be read; nothing changed" >&2; return 1; }
  mkdir -p "${f%/*}" && jq -rn --arg b "$b" --arg at "$2" --arg d "$3" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ"'"\n\n" + ($b | decided($h; $n; $at; $d) | sub("\\A\n+"; ""))' > "$f.new" \
    && mv -f "$f.new" "$f" || { rm -f "$f.new"; echo "conveyor: the decisions kept for issue #$1 could not be written to $f; nothing changed" >&2; return 1; }
}
