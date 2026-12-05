# SPDX-License-Identifier: Apache-2.0
# A build session's question to the owner (rules/card-core.md): it writes ASKFILE (lib/paths.sh) in its worktree,
# {"question": "<text>", "options": ["<text>", ...]} with 2 to 4 options, and ends its turn. Only the card's own build
# session on Claude Code asks: each build session of cardbuild() (lib/card.sh) runs through buildsession(), a build's
# resume by the rule Mutation checks too (mutsession(), lib/mutate.sh), and
# session() removes the file that any other session leaves, unread; one of another CLI has no session to resume, so its
# request blocks the card, its checked question kept (askkept()) for `conveyor.sh decide <card> <option number>` to
# keep that option as the owner's decision for the card's next build (decidekept()). askowner() records a decision step with the question and options; the card keeps its slot and its
# worktree and waits, with no time limit, for `conveyor.sh decide <card> <option number>` (decideanswer()), or for
# `conveyor.sh shut`, which ends its process. The answer resumes the same Claude session (the id of its
# <worktree>.claudelast) with the chosen option as its next message. A card asks ASKMAX times at most: one more request
# blocks it. Sourced by lib/card.sh.
# ASKOMAX: the ledger's 500 characters an option (decision.sh add --options) less the "4. " its number takes there
# (askcards(), lib/needsask.sh), so every option askread() takes shows whole in the ledger.
ASKMAX=2 ASKQMAX=2000 ASKOMAX=497
# ASKWONTFIX: the start of an option that ends the card with no change (won't fix, rules/card-core.md). askowner()
# puts such an answer on the build line (wontfix), and wontfix() closes the card on it when its session changes nothing.
ASKWONTFIX='WONT-FIX: '
# ASKFILING: the start of an option that asks for an issue or a card to be filed (rules/card-core.md), after
# ASKWONTFIX when it has both; askfiling() asks the owner to file it.
ASKFILING='FILE: '
# ASKNOTOWNER: the start of the build line's wontfix when the answer was not the owner's (CONVEYOR_DECIDEBY decision,
# decideanswer()): wontclose() then credits that answer, never the owner.
ASKNOTOWNER="an answer not the owner's, "
# ASKNOTWHO: who chose, for such an answer, in the resumed session's message (askowner()) and the won't-fix close
# (wontclose()), so neither credits the owner.
ASKNOTWHO="${ASKNOTOWNER%, } (auto decide's or a Foreman's)"
# The decision file of <worktree> as one compact {question, options}: one JSON object of those two keys alone, the
# question a text of 1 to ASKQMAX characters, 2 to 4 options each a text of 1 to ASKOMAX characters, none blank. Any
# other shape prints why and fails. With <file> (a question askowner() kept, askkept()), that file is read in place of
# <worktree>'s, and named in the reason.
askread() { # <worktree> [<file>]
  local r
  r=$(jq -cs --argjson q "$ASKQMAX" --argjson o "$ASKOMAX" 'select(length == 1) | .[0]
    | select(type == "object" and (keys == ["options", "question"]) and (.question | type == "string" and test("\\S") and length <= $q)
      and (.options | type == "array" and length >= 2 and length <= 4 and all(type == "string" and test("\\S") and length <= $o)))' "${2:-$1/$ASKFILE}" 2>/dev/null) \
    && [ -n "$r" ] || { echo "its decision file ${2:-$ASKFILE} is not one JSON object of a question (up to $ASKQMAX characters) and 2 to 4 options (up to $ASKOMAX characters each)$([ -n "${2:-}" ] || echo ', so the engine did not ask the owner')"; return 1; }
  printf '%s\n' "$r"
}
# Where askowner() keeps the checked question of <card>'s build on another CLI, which blocks: beside its kept work.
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
# other option; fails, with the reason on stdout naming the option not done, when the item is not added.
askfiling() { # <card> <option> [<question>]
  local o q e id
  o=${2#"$ASKWONTFIX"}; [[ $o == "$ASKFILING"* ]] || return 0
  o=${2//[[:cntrl:]]/ }; o=${o:0:500}; q=${3:-}; q=${q//[[:cntrl:]]/ }
  id=$(printf '%s\n%s' "$q" "$o" | p_sha256) && [ -n "$id" ] \
    || { echo "nothing filed the issue or card that the chosen option asks for, so the owner must file it by hand. The option: $o. Its Needs-you item got no id: the sha256 failed"; return 1; }
  id=file-$1-$id
  e=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" add "$id" \
    "Card $1: the chosen option asks for an issue or a card to be filed. A card cannot file one, so nothing filed it. File it by hand.${q:+ The question: $q} The option: $o" \
    none "conveyor engine: card $1 answered" --options "$ASKFILEDO" --reask "card $1 has a new answer" 2>&1 >/dev/null) \
    || { echo "nothing filed the issue or card that the chosen option asks for, so the owner must file it by hand. The option: $o. The decision ledger did not take the item that tells the owner: ${e//$'\n'/ }"; return 1; }
  echo "conveyor: card $1: the chosen option asks for an issue or a card to be filed; nothing filed it, so the owner is asked to, in decision $id" >&2
}
# One build session of <card> (each one cardbuild(), lib/card.sh, runs): session() with ASKOK, then askall(). Prints
# the fields of the step's line; fails with the reason the card is blocked with. Given <plan> (planneed(),
# lib/modelpick.sh), as each build session of cardbuild() (lib/card.sh) is, its tries run with PLANREQ <plan>, which
# builder() (lib/session.sh) gives them as CONVEYOR_PLAN_REQUIRED: session1() removes the plan file an earlier session
# left in the card's briefs folder before each fresh try (the first, and one after an API refusal or a stall that
# resumes nothing), and a warm resume (a cut-off session's, an owner's answer's) keeps it. Without it (mutsession()'s
# resume, lib/mutate.sh, a repair) the plan file stays and CONVEYOR_PLAN_REQUIRED is 0.
buildsession() { # <card> <issue> <worktree> <prompt> [<plan: 0 or 1>]
  # shellcheck disable=SC2034 # PLANREQ is read by session1() and builder() in lib/session.sh
  local t PLANREQ=${5:-}
  t=$(ASKOK=1 session "$3" "$4") || { printf '%s\n' "$t"; return 1; }
  askall "$1" "$2" "$3" "$t"
}
# askowner() for each request a build session of <card> left in <worktree>, until the resumed session ends with none.
# <fields> are those of every session of the step not yet on a line, folded (BOTHTRIES, lib/review.sh): askowner()
# gives them to the dollar limits before the answer's session starts, and charges them to the blocked line when it
# fails. Prints the step's fields; fails with the reason the card is blocked with.
askall() { # <card> <issue> <worktree> <fields>
  local t=$4
  while [ -e "$3/$ASKFILE" ]; do t=$(askowner "$1" "$2" "$3" "$t") || { printf '%s\n' "$t"; return 1; }; done
  printf '%s\n' "$t"
}
# After the build session of <card> ended with ASKFILE in its worktree: asks the owner, waits for the answer and
# resumes that session with it (ASKRESUME, session1(), lib/session.sh), on the seat it ran on (ASKSEAT: the model its
# <worktree>.claudelast names, on Claude, at its effort), not the builder's seat of the time of the answer. The answer
# starts the build step again (began(), lib/card.sh: a start line), so the belt and health show the card building, not
# waiting. The asking session is not on a line yet, so the dollar limits read it as one more build line (SPENTMORE,
# spent(), lib/records.sh) before the resumed session starts. Prints the resumed session's fields, the asking session's
# folded in as its first try (BOTHTRIES, lib/review.sh), so the build line prices both. Before the resume, the answer
# (who chose which option, a won't-fix one too) is kept for the card's review and fix sessions (answerkeep()). Fails, with
# the reason the card is blocked with, the file removed and the asking session's fields in <worktree>.spent
# (askspent()), so the blocked line prices it: a request past ASKMAX, a file of another shape, a session that is not a
# Claude build session (no id to resume: only a Claude Code build may ask, rules/card-core.md), an answer that could
# not be kept, an option that promises a filing whose Needs-you item was not added (askfiling()), or a resumed session
# that did not start or failed.
askowner() { # <card> <issue> <worktree> <the asking session's fields>
  local c=$1 wt=$3 k q id a o f s m ch w='' who=''
  rm -f "$wt.spent"
  k=$(stdb ask card "$c" | jq -s 'map(select(.step == "decision")) | length') && [[ $k =~ ^[0-9]+$ ]] \
    || { askspent "$wt" "$4"; echo "the card records could not be read to count the decisions this card asked"; return 1; }
  [ "$k" -lt "$ASKMAX" ] || { askspent "$wt" "$4"; echo "asked more than $ASKMAX decisions"; return 1; }
  q=$(askread "$wt") || { askspent "$wt" "$4"; echo "$q"; return 1; }
  s=$(jq -ce --argjson f "$4" 'select(.step == "build" and (.agent // "claude") == "claude" and (.id | type == "string" and test("^[0-9A-Za-z-]+$")) and (.model | type == "string" and . != ""))
    | {id, seat: {model, agent: "claude", effort: ($f.effort | strings // "")}}' "$wt.claudelast" 2>/dev/null) && id=$(jq -r .id <<<"$s") \
    || { askspent "$wt" "$4"; f=$(askkept "$c")
      # Its checked question kept, for decide (decidekept()); a keep that fails says decide cannot take a number of it.
      if mkdir -p "${f%/*}" 2>/dev/null && printf '%s\n' "$q" 2>/dev/null > "$f"; then f=''; else rm -f "$f"; f="; its question could not be kept in $f, so decide takes no option number of it"; fi
      echo "it asked the owner a decision, but only a Claude build session can ask, as the answer resumes it$f"; return 1; }
  rm -f "$wt.decided"; record "$c" "$2" decision ok "$(jq -c '{decision: .}' <<<"$q")"
  # No time limit: the answer (decideanswer(): the owner's, auto decide's or a Foreman's) or the end of this process (shut) ends the wait. Looked for
  # each LIVE seconds (the pack's tunables.live), as a running step's live record is written.
  until [ -e "$wt.decided" ]; do sleep "$LIVE"; done
  a=$(<"$wt.decided"); rm -f "$wt.decided" "$wt/$ASKFILE"
  # A second line "decision": an answer that is not the owner's (decideanswer()). Any other second line leaves $a no number.
  # The resumed session is told who chose (who: empty for the owner), for any option, not only a won't-fix one.
  [[ $a != *$'\n'decision ]] || { a=${a%$'\n'decision}; w=$ASKNOTOWNER; who=$ASKNOTWHO; }
  o=$(jq -r --arg a "$a" '($a | tonumber? // 0) as $n | select($n >= 1) | .options[$n - 1] | strings' <<<"$q") && [ -n "$o" ] \
    || { askspent "$wt" "$4"; echo "the answer to its decision, $(printf '%q' "${a:0:20}"), is not one of its options"; return 1; }
  if [[ $o == "$ASKWONTFIX"*[![:space:]]* ]]; then w="${w}option $a: $o"; else w=''; fi
  # ch: who chose which option, in the resumed session's message and in the decision kept for the card's later sessions.
  ch=$(jq -rn --arg a "$a" --arg o "$o" --arg w "$who" '"\(if $w == "" then "The owner" else ($w | .[0:1] | ascii_upcase) + ($w | .[1:]) end) chose option \($a): \($o)"') \
    && f=$(answerkeep "$c" "$2" "$(jq -r '"The build session asked: \(.question)"' <<<"$q")"$'\n'"$ch" 2>&1) \
    || { askspent "$wt" "$4"; echo "the answer to its decision could not be kept for its review and fix sessions: ${f:0:400}"; return 1; }
  f=$(askfiling "$c" "$o" "$(jq -r .question <<<"$q")") || { askspent "$wt" "$4"; echo "$f"; return 1; }
  # On stderr, the log's: what began() says (switchcode(): a card that takes a newer commit) is no part of the fields
  # this prints, which the build line is written from (dwfields(), lib/donewhen.sh).
  began "$c" "$2" build >&2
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
# entry of MAINRED (reddecide(), lib/redfix.sh), which redbrief() (lib/card.sh) reads before each session. Any other
# card keeps none. Bug: the answer went only to the resumed build session, so a fix round could follow a finding that
# asks for the option the answer did not pick. Fails, with why on stderr, when it is not kept.
answerkeep() { # <card> <issue> <decision>
  local at
  at=$(clock)
  if [ "$2" != 0 ]; then locked issuedecide "$2" "$at" "$3"
  elif jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1; then reddecide "$1" "$at" "$3"; fi
}
# card()'s prompt (sprompt) with the decisions kept for its GitHub issue (decidedpart()) as they are now, after the
# issue's body (ISSUEHEAD, lib/session.sh), in place of those it holds (card()'s asksaid: those it was made with), so a
# decision askowner() kept reaches each later session, review and fix. redbrief() (lib/card.sh) calls it before each of
# them. sprompt stays as it is when the decisions did not change; when they do not read, it stays so too, with a line
# on stderr. With made (card(), just after it made sprompt), it only sets asksaid to the decisions kept now.
askedbrief() { # [made]
  local d h
  [ "${1:-}" != made ] || { asksaid=$(decidedpart "${issue:-null}") || asksaid=''; return 0; }
  [ -n "${issue:-}" ] && [ -n "${sprompt:-}" ] && [ -v asksaid ] || return 0 # a caller with no card() prompt
  d=$(decidedpart "$issue") || { echo "conveyor: the decisions kept for the issue of this card could not be read, so its prompt keeps those it holds" >&2; return 0; }
  [ "$d" != "$asksaid" ] && h=$(jq -j "$ISSUEHEAD"' + "."' <<<"$issue") && h=${h%.} && [[ $sprompt == *"$h$asksaid"* ]] || return 0
  sprompt=${sprompt/"$h$asksaid"/"$h$d"}; asksaid=$d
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
# a Foreman's) names it as such. Prints the reason when it fails.
wontclose() { # <card> <issue> <answer: [ASKNOTOWNER]option <n>: <text>>
  local err l who='the owner' a=$3
  [[ $a != "$ASKNOTOWNER"* ]] || { who=$ASKNOTWHO; a=${a#"$ASKNOTOWNER"}; }
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "Won't fix: $who chose to end the card with no change, $a" --argjson e "$(ending)" --argjson w "$(waited)" '{reason:$r} + $e + $w')") \
    || { echo "$who chose to end the card with no change, but the engine cannot make the closed line, so it did not close the issue"; return 1; }
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --reason "not planned" --comment "Conveyor card $1 changed nothing: $who chose to leave this issue as it is, $a" 2>&1 >/dev/null) \
    || { echo "$who chose to end the card with no change. The engine could not close the issue:${err:0:400}"; return 1; }
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}
# The asking session's fields (askowner()) in <worktree>.spent, which block() (lib/push.sh) puts on the blocked line's
# spent, so the card and its issue are charged for it: folded (BOTHTRIES) into what a failed resumed session left there,
# else a build step of their own. [reason] and [step] name another session a failed resume follows (mutsession(),
# lib/mutate.sh).
askspent() { # <worktree> <the asking session's fields> [reason] [step: build (the default) or fix]
  local f s
  f=$(jq -c --arg r "${3:-it asked the owner a decision}" '{reason: $r, spent: del(.ok)}' <<<"$2") || return 0
  if [ -s "$1.spent" ] && s=$(jq -ce --argjson f "$f" "$BOTHTRIES" "$1.spent" 2>/dev/null); then printf '%s\n' "$s" > "$1.spent"
  else jq -c --arg s "${4:-build}" '{step: $s} + del(.ok)' <<<"$2" > "$1.spent"; fi
}
# The write roots of a card's Claude sessions, added to the sandbox of its settings <file> (cardsettings(),
# lib/prompts.sh; card-settings.json runs Bash in Claude Code's sandbox with no command out of it, and, by the owner's
# choice, a host where it cannot start, such as one that restricts unprivileged user namespaces, runs the session
# without it). The roots: the generic ones (/tmp), $TMPDIR, the worktree, its briefs folder and trailers file
# (builder(), lib/session.sh, makes both first: a root that is not there is not bound), and the worktree's own Git
# folder and main's objects folder, which git in a linked worktree writes. A root that is the cards folder or holds it
# (as written or with its links resolved: CONVEYOR_CARDS under /tmp, or a $TMPDIR above it) is left out, so the shell
# cannot write any card's <worktree>.decided (askowner()); such a session then cannot write /tmp or $TMPDIR.
cardbox() { # <settings file> <worktree>
  local g o s c w r x y k=()
  g=$(git -C "$2" rev-parse --absolute-git-dir 2>/dev/null) && o=$(git -C "$2" rev-parse --path-format=absolute --git-path objects 2>/dev/null) && [ -n "$g" ] && [ -n "$o" ] \
    || { echo "the Git folders of the worktree $2 could not be read"; return 1; }
  w=${2%/*}; c=$(cd "$w" 2>/dev/null && pwd -P) && r=$(jq -r '.sandbox.filesystem.allowWrite // [] | .[]' "$1") || { echo "the cards folder $w or the settings $1 could not be read"; return 1; }
  while IFS= read -r x; do
    [ -n "$x" ] || continue; y=$(cd "$x" 2>/dev/null && pwd -P) || y=$x
    case "$w/" in "${x%/}"/* | "${y%/}"/*) continue ;; esac
    case "$c/" in "${x%/}"/* | "${y%/}"/*) continue ;; esac
    k+=("$x")
  done < <(printf '%s\n' "$r" "${TMPDIR:-/tmp}" "$2" "$2.briefs" "$2.trailers" "$g" "$o")
  s=$(jq -e '.sandbox.filesystem.allowWrite = ($ARGS.positional | unique)' "$1" --args "${k[@]}") && printf '%s\n' "$s" > "$1"
}
# A card's own process (CONVEYOR_CARDRUN) is refused, and a card session's Edit or Write of a <card>.decided file is
# refused by .claude/hooks/decided-write-guard.sh (conveyor/card-settings.json). A Claude session's shell, which could
# write the file or run decide with CONVEYOR_CARDRUN unset as the same user, runs in Claude Code's sandbox, which
# writes no file of the cards folder but the card's own briefs and trailers (cardbox()). On a host where that sandbox
# cannot start, the session runs without it, and the shell can still write the file.
# `conveyor.sh decide <card> <option number> [--asked <time>]`: the owner's answer to the decision <card> waits on (its last line a
# decision step, and ASKFILE still in its worktree), an option number of that step. The number goes to
# <worktree>.decided, which askowner() waits for, and the file is removed, so a second answer finds no decision. With
# CONVEYOR_DECIDEBY decision (askcards(), lib/needsask.sh: a ledger answer not marked as the owner's) a second line
# "decision" follows the number, so a won't-fix close does not credit the owner (wontclose()); any other value is refused.
# <worktree>.decided appears whole or not at all: the number is written to a file of this call's own first, then linked
# to that name, which fails when an answer is there already. Exit 3
# and no line when the card waits on no decision: testaction.sh then reads the call as a decision kept on the card
# (carddecide(), lib/testcardact.sh: in its entry, or in its GitHub issue's body). Exit 2 and a line when the number
# is no option, or the card was answered already, or when the card waits on no decision and the decision is only
# digits: a bare option number is no decision in words, and carddecide() would keep it as the decision text; but such a
# number, or a decision in words, of a card with a kept question (its build on another CLI asked, askowner()) goes to
# decidekept(). With --asked <time> (the Board's option buttons: the time of the
# decision line whose question the button shows), exit 2 and a line, never 3, unless the card waits on that very
# decision: a button of a question the card no longer asks (it asks another, or it was answered, shut or blocked) never
# answers another question, nor keeps its number as a blocked card's decision.
decideanswer() { # <card> <option number> [--asked <time>]
  local wt=$CARDS/${1:-} q o d at='' # ${1:-}: with no card, the usage of carddecide() is printed (exit 3), not an unset-variable error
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
    # of a card whose build on another CLI asked and blocked, an option of its kept question, and words its decision
    # (decidekept(): a card of a GitHub issue too, which carddecide() refuses).
    [ -n "$q" ] && [ -e "$wt/$ASKFILE" ] || { [ ! -e "$(askkept "$1")" ] || { decidekept "$1" "$2"; return; }
      [[ $2 =~ ^[0-9]+$ ]] || return 3
      echo "conveyor: card $1 waits on no decision its build session asked, so $2 names no option: give the decision in words; nothing changed" >&2; return 2; }
  fi
  q=$(jq -c .d <<<"$q")
  o=$(askoption "$1" "$q" "$2") || return 2
  case ${CONVEYOR_DECIDEBY:-} in '' | decision) ;; *) echo "conveyor: CONVEYOR_DECIDEBY is $(printf '%q' "$CONVEYOR_DECIDEBY"): it is decision (an answer not the owner's) or unset (the owner's); nothing changed" >&2; return 2 ;; esac
  d=$wt.decided.$$; printf '%s\n' "$2" ${CONVEYOR_DECIDEBY:+"$CONVEYOR_DECIDEBY"} > "$d" || { rm -f "$d"; echo "conveyor: the answer of card $1 could not be written to $d; nothing changed" >&2; return 2; }
  ln "$d" "$wt.decided" 2>/dev/null || { rm -f "$d"; echo "conveyor: card $1 has an answer to its decision already; nothing changed" >&2; return 2; }
  rm -f "$d"
  rm -f "$wt/$ASKFILE"
  echo "conveyor: card $1 goes on with option $2: $o"
}
# `conveyor.sh decide <card> <option number | decision>` of a card whose build on another CLI asked a decision and was
# blocked (askowner()): option <n> of its kept question (askkept(), checked again by askread()), or the decision in
# words, is kept as the owner's decision for the card's next build, under the lock: on a card with no GitHub issue by
# carddecide() (lib/testcardact.sh), on a card of a GitHub issue by decideissue(); `retry` then starts a new build with
# it in its brief, and no session is resumed. Exit 2 and a line, nothing changed, for a number that is no option (it
# names how many there are), a kept file of another shape (named), a blank decision, and an answer that is not the
# owner's (CONVEYOR_DECIDEBY: the decision is kept as the owner's). Else the keeper's own exit and lines; then, for a
# kept option (or words) that starts ASKFILING, askfiling()'s item, exit 1 and a line when it is not added.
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
  # carddecide() takes the records' lock itself for a card with no GitHub issue: a second flock on it waits for ever.
  if [[ $1 =~ -0$ ]]; then carddecide "$1" "$o"; else locked decideissue "$1" "$o"; fi || return
  e=$(askfiling "$1" "$o" "${q:+$(jq -r .question <<<"$q")}") || { echo "conveyor: card $1 keeps the decision, but $e" >&2; return 1; }
}
# The owner's decision <decision> on <card> of a GitHub issue, whose build on another CLI asked (decidekept()), under
# the lock: added to the issue's kept decisions (issuedecided()), under DECIDEHEAD with the scope line
# DECIDECARD and a heading of its time, each line quoted, as carddecide() keeps one; the brief of each next card of
# the issue holds them after its body (issuepart()). Refused, naming its state (tcfixed(), lib/partwait.sh), when the
# card or the issue's last card is in flight, landed or closed: no card then builds with it. Exit 2 and a line when
# refused; 1 when a record does not read or is not written. Nothing changes then.
decideissue() { # <card> <decision>
  local n at why c
  n=$(cardall "$1" | jq -rs 'map(select(.step == "picked")) | first | .issue | numbers') && [[ $n =~ ^[1-9][0-9]*$ ]] \
    || { echo "conveyor: the GitHub issue of card $1 could not be read from its lines; nothing changed" >&2; return 1; }
  for c in "$1" "$(stdb ask issue cards "$n" 2>/dev/null | jq -rs 'map(.card | strings) | last // ""')"; do
    [ -n "$c" ] || continue
    why=$(tcfixed "$c") || { echo "conveyor: the lines of card $c could not be read; nothing changed" >&2; return 1; }
    [ -z "$why" ] || { echo "conveyor: card $c of issue #$n $why, so no next card would build with the decision; nothing changed" >&2; return 2; }
  done
  at=$(clock)
  issuedecide "$n" "$at" "$2" || return 1
  echo "conveyor: issue #$n keeps the owner's decision of $at: its next card is built and reviewed with it (give the blocked card back with \`conveyor.sh retry $n\`)"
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
