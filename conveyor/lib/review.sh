# SPDX-License-Identifier: Apache-2.0
# One review, read-only, never running tests: of the staged diff, or as the third argument asks instead. It runs on
# Codex, on Claude when the reviewer in force is a Claude model (claudereview, below), on OpenCode when it is an
# OpenCode one (opencodereview), or on agy when it is an Antigravity one (antigravityreview(), lib/agy.sh). A review
# and its judge run on the cores left for card work, as a build does (slot_keepwords, lib/slots.sh). Not --ephemeral:
# the session file Codex keeps is where a running review's tokens are read (rollout); it is removed when the review ends, however it ends.
# Answer in <worktree>.review; prints its record fields. A review that fails (a timeout, no answer) leaves the review
# before it where it was: those are still the card's last findings, and block() keeps and posts them. It fails with 2
# when it ended with no verdict (a non-zero exit, a timeout included, or an answer with neither a verdict nor token
# usage): reviewed() runs it again. One that wrote a verdict
# and then exited non-zero fails with 1: a verdict is never asked for twice. One the engine ended for making no progress
# (watch()) fails with 2 whatever it wrote: it did not end by itself, so what it wrote is not taken for its answer.
# Bug: a Codex review the model API refused (429 at every try) was run again once only, as one without a verdict is,
# and marked no API error, so the queue went on into the outage. It runs under apitries() as a Claude review does.
. "${BASH_SOURCE[0]%/*}/limitcut.sh" || return 1 # LIMITCUT, which judgemarks() and excerpts() read a LIMIT CONFLICT finding through
. "${BASH_SOURCE[0]%/*}/excerpts.sh" || return 1 # excerpts() and proofline(), which judgefindings() and judgemarks() read
. "${BASH_SOURCE[0]%/*}/judgerun.sh" || return 1 # judgerun() and the judge's input and CLI it runs, which judgetry() calls
. "${BASH_SOURCE[0]%/*}/shotfind.sh" || return 1 # shotfind(), which noshell() reads to skip empty screenshot folders
# A review that ends with no verdict (a non-zero exit, a timeout included, or an answer without one clear verdict) is
# most often a passing fault of the reviewer's network: the same review runs once more, after REVIEW_PAUSE, before the
# card blocks. The failed attempt is no review line of its own (the Board counts review lines as review rounds): it is
# firstTry, {reason, spent}, on the line after it, the review's or the blocked one's spent, whose sec, tokens and usage
# hold both attempts' (when the usage of one is unknown or only part of it, or the seat's model changed between them, unread
# says so: the step is priced as an estimate, from the tokens counted, never as exact). The usage counted is kept: one
# attempt's alone when the other's is unknown, and that of an attempt on another model, or one that named other models
# that ran it, in alsoUsed ([{model, usage, stats}], stats the models that attempt said ran it, when it said: TRYFOLD,
# lib/session.sh). The price table prices each attempt, a review's as a build's (a stalled build's, session1()), at
# those models. An OpenCode review's
# cost (usage.cost) is the sum when both attempts report one, else none. A second failure fails with both
# reasons, side by side on its first line (block() keeps that line as the reason), the second's output after it; the
# first's is in firstTry. A GO needs all active holds, including after judged() and minor().
# A review's record with its failed first attempt $f ({reason, spent}) folded in, as reviewed() and stopped() write it.
BOTHTRIES="$TRYFOLD"'
  . + {firstTry: $f} | addapi($f.spent) | (if ($f.spent.sec | type) == "number" then .sec = ((.sec | numbers) // 0) + $f.spent.sec else . end) | keepfirst($f.spent) | addreqs($f.spent) | addmisses($f.spent) | .tokens = add2(.tokens; $f.spent.tokens) | .alsoUsed = ((.alsoUsed // []) + ($f.spent.alsoUsed // []))
  | if $f.spent.model != null and $f.spent.model != .model then .unread //= otherwhy($f.spent; "the first attempt")
      | if ($f.spent.usage | type) == "object" then .alsoUsed += [also($f.spent)] else . end
    elif (.usage | type) == "object" and ($f.spent.usage | type) == "object" then fold($f.spent)
      | if $f.spent.unread then .unread //= $f.spent.unread else . end
    elif ($f.spent.usage | type) == "object" then took($f.spent) | .unread //= ($f.spent.unread // "the token usage of the last attempt could not be read")
    else .unread //= ($f.spent.unread // "the token usage of the first attempt could not be read") end
  | if .alsoUsed == [] then del(.alsoUsed) else . end'
# A review that would read what the card's last review read is not run again. Each review line holds the card's staged
# change (patch, as cardpatch() gives it, and tree, heldtree()), the main commit the card sits on (main) and the hash of
# what it is shown beside the diff, its trailers, D<n> lines, Assumed: lines and Reuse plan excerpt (seen). When a review is due and all four
# equal those of the card's last review line (a line with no tree never: the patch-id has no line numbers, so an edit moved
# to another function has the same one), that review stands, and the loop takes it as if the review had returned it again
# (its verdict, its findings, the repeats and the round count); never one whose judge gave a finding its one fix round (round1 on a judge.accepted line, judged(), issue 3037), as the next review judges it again so it can go to its list. Prints the fields of that line: reused (the time of the
# review it reuses), its model and effort, and its usage at 0 tokens, so it is priced (at nothing); fails with no such review.
reusable() { # <card> <patch> <main> <seen> <tree>
  [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] && [ -n "$5" ] || return 1
  stdb ask lastreview "$1" 2>/dev/null | jq -ce --arg p "$2" --arg m "$3" --arg s "$4" --arg t "$5" 'select(.patch == $p and .main == $m and .seen == $s and (.tree // "") == $t and (.result | IN("GO", "NO-GO")) and ([.judge | objects | .accepted[]? | objects | select(.round1 == true)] == []))
      | {reused: .time} + ({model, effort} | del(.[] | nulls)) + (if (.usage | type) == "object" then {usage: (.usage | map_values(0))} else {} end)' 2>/dev/null
}
reviewactive() { # <issue json>
  local -a DWGONE
  dwgoneargs "$1" || return 1
  jq -ce "${DWGONE[@]}" "$DWITEMS"'(.body // "") as $b | dwtexts | [range(1; length + 1)] - dwgone($b) - dwaccepted($b) - dwfullsuite' <<<"$1"
}
reviewholds() { # <review file>
  jq -Rnc --arg re "$DWHOLD" '[inputs | select(test($re)) | capture("DONE-WHEN: D(?<n>[1-9][0-9]*) holds").n | tonumber] | unique' "$1"
}
reviewmissing() { # <review file> <active Done-when numbers>
  [ "$2" != '[]' ] && [ "$(verdict "$1")" = GO ] || return 0
  reviewholds "$1" | jq -r --argjson active "$2" '$active - . | map("DONE-WHEN: D\(.) holds") | join(", ")'
}
reviewverdict() { # <review file> <active Done-when numbers>
  local v
  v=$(verdict "$1")
  if [ "$v" = GO ] && [ "$2" != '[]' ] && ! reviewholds "$1" | jq -e --argjson active "$2" '$active - . == []' >/dev/null; then
    v=none
  fi
  echo "$v"
}
reviewproblem() { # <review file> <active Done-when numbers>, after reviewverdict returned none
  local missing
  missing=$(reviewmissing "$1" "$2")
  if [ -n "$missing" ]; then
    echo "the GO is missing $missing"
  else
    echo "the review ended without one clear verdict"
  fi
}
reviewed() { # <worktree> <brief> [instructions] [active Done-when numbers] [first attempt promoted to GO without holds]
  local t u rc x s r kn n=0 ins=${3:-$REVIEW} ins2 missing=''
  [ "${4:-[]}" = '[]' ] || ins+=$'\nFor both GO and NO-GO, write one line `DONE-WHEN: D<n> holds` for each active Done-when item you verified. Report any item that does not hold as a finding. Use these original item numbers: '"$4"
  ins2=$ins
  rm -f "$1.stalled"
  if [ -n "${5:-}" ]; then t=$5; rc=0
  else t=$(review "$1" "$2" "$ins"); rc=$?; fi
  if [ $rc = 0 ]; then
    [ "$(reviewverdict "$1.review" "${4:-[]}")" = none ] || { printf '%s\n' "$t"; return 0; }
    missing=$(reviewmissing "$1.review" "${4:-[]}")
    [ -z "$missing" ] || ins2+=$'\nThe first attempt returned GO without these required lines: '"$missing"$'. Verify each missing item, then either write each exact `DONE-WHEN: D<n> holds` line with `VERDICT: GO` or report a finding with `VERDICT: NO-GO`.'
    # One that ended cleanly with no verdict keeps its events and err (reviewkeep()); what is not kept is set aside below (reviewleft()).
    kn=$(reviewkeep "$1" ""); x=$(jq -c --arg k "$(reviewproblem "$1.review" "${4:-[]}")$kn" '{reason: $k, spent: .}' <<<"$t")
  elif [ $rc = 2 ]; then
    x=$(jq -cn --arg r "$t" --slurpfile s "$1.spent" '{reason: $r, spent: ($s[0] | del(.step))}' 2>/dev/null) || x=$(jq -cn --arg r "$t" '{reason: $r}')
  else printf '%s\n' "$t"; return 1; fi
  # A review that stalled (watch()) ended with no answer taken from it, a verdict it had written or not: it runs once
  # more as a review with no verdict does, and stalls on its line counts the stalls. Two stalls fail it, saying so.
  [ ! -e "$1.stalled" ] || n=1; [ $rc = 0 ] || kn=$(keptnote "$t")
  # The first attempt, kept from here until the review's line is written (began() drops it): a card stopped in the
  # pause records it alone (its events, read into it, go), one stopped in the second attempt records both. It is
  # .firsttry.new until its events are gone, so stopped() never reads them on top of it. Its err goes with them, kept or
  # set aside by reviewleft(), so a stop in the pause keeps no err with no events (stopped(), reviewkeep()).
  printf '%s\n' "$x" > "$1.firsttry.new"; reviewleft "$1" "$kn"; rm -f "$1.spent" "$1.events" "$1.err"; mv -f "$1.firsttry.new" "$1.firsttry"; sleep "$REVIEW_PAUSE"
  u=$(review "$1" "$2" "$ins2"); rc=$?
  [ $rc != 0 ] || [ "$(reviewverdict "$1.review" "${4:-[]}")" = none ] || { jq -c --argjson f "$x" --argjson n "$n" "$BOTHTRIES"' | if $n > 0 then .stalls = $n else . end' <<<"$u"; return 0; }
  [ $rc != 0 ] || { jq -c '{step: "review"} + .' <<<"$u" > "$1.spent"; kn=$(reviewkeep "$1" ""); u="$(reviewproblem "$1.review" "${4:-[]}")$kn"; }
  [ ! -e "$1.stalled" ] || n=$((n + 1))
  s=$(jq -ce objects "$1.spent" 2>/dev/null) || s='{"step":"review"}'
  jq -c --argjson f "$x" --argjson n "$n" "$BOTHTRIES"' | if $n > 0 then .stalls = $n else . end' <<<"$s" > "$1.spent"
  [ "$n" != 2 ] || { echo "stalled twice at review: no progress since $(<"$1.stalled")$(keptnote "$u")"; return 1; }
  r=$(jq -r .reason <<<"$x"); printf '%s\n' "${r%%$'\n'*}; run again after ${REVIEW_PAUSE}s: $u"; return 1
}
review() { # <worktree> <brief> [instructions, in place of REVIEW]
  local model effort agent s e rc t ins=${3:-$REVIEW} br=$2 PROXY_ROLE=reviewer # the reviewer's route (proxyroute())
  newtexts ins; newtexts br # the new code's texts in place of the old code's, for a card that switched (newtexts(), lib/session.sh)
  e=$(mktemp) || { echo "the reviewer's seat could not be looked up: no temporary file for its errors"; return 1; }; s=$(seat reviewer 2>"$e") || { s=$(tr -s '\n' ' ' < "$e"); rm -f "$e"; if [ -n "$s" ]; then echo "the reviewer's seat could not be worked out: ${s% }"; else echo "the pack's models.allowed lists no reviewer model"; fi; return 1; }; rm -f "$e"; jqget "$s" model model effort effort agent agent || { echo "the reviewer's seat is not one this engine reads: $s"; return 1; } # a failed lookup (seat()'s stderr, in $e) is named with its error, never taken for an empty seat
  rc=$(seatwait reviewer "$s" "$1" review) || { echo "$rc"; return 1; } # the CLI the seat names, never another; one gone for a moment is waited for
  rm -f "$1.review.new" "$1.spent" "$1.trust"
  # A review of a change (its instructions begin with REVIEW, or REVIEWOFF, or FIXREVIEW for the review of a fix
  # alone) is told what not to raise, and gets the security check when its staged change touches a trust boundary
  # (trustreview(), lib/trust.sh); the check of an ALREADY-DONE claim (CONFIRM) lists what the issue still lacks, and is not.
  [[ $ins != "$REVIEW"* && $ins != "$REVIEWOFF"* && $ins != "$FIXREVIEW"* ]] || { trustreview ins "$1"; ins+=$(donotraise "$1" "${issue:-null}"); }
  if [ "$agent" = claude ]; then t=$(apitries "$1" review "$1.events" claudereview "$1" "$br" "$ins" "$model" "$effort")
  elif [[ $agent =~ ^(opencode|antigravity)$ ]]; then t=$(apitries "$1" review "$1.events" "${agent}review" "$1" "$br" "$ins" "$model" "$effort")
  else
    model=$(codexmodel "$model") || { echo "$model"; return 1; } # a family name, as the proxy lists it now
    t=$(apitries "$1" review "$1.events" codexreview "$1" "$br" "$ins" "$model" "$effort")
  fi; rc=$?; [ $rc != 0 ] || t=$(jq -c --arg a "$agent" '. + {cli: $a}' <<<"$t" 2>/dev/null || printf '%s\n' "$t"); printf '%s\n' "$t"; [ ! -s "$1.spent" ] || { jq -c --arg a "$agent" 'if type == "object" then . + {cli: $a} else . end' "$1.spent" > "$1.spent.new" 2>/dev/null && mv -f "$1.spent.new" "$1.spent"; } || rm -f "$1.spent.new" # cli: the CLI the seat ran it on (the Card Inspector's model pill), on the fields it prints and on the spent ones a failed review leaves
  # A `DECLINED:`, `MINOR:`, `OUTSIDE:` or `SELFHEALS:` line is the engine's alone to write (NOTFINDING): one the reviewer wrote is a finding, as
  # any line is.
  [ $rc != 0 ] || ! grep -Eq '^(DECLINED|MINOR|OUTSIDE|SELFHEALS):' "$1.review" 2>/dev/null \
    || { sed -E 's/^((DECLINED|MINOR|OUTSIDE|SELFHEALS):[[:space:]]*)+//' "$1.review" > "$1.review.new" && mv -f "$1.review.new" "$1.review"; } || { echo "the review could not be read"; return 1; }
  return $rc
}
# A failed review's events, err and session file (only a Codex review has one, and only when rollout() finds it: none
# for a run that ended before its thread.started event), copied to the card's kept folder ($ST/kept/<card>) as
# <card>.review.events, .err and .session (<card>.review-2.events and so on for a later review). Prints "; its events are
# kept in <name>" with the events file's name in that folder, or nothing when its events could not be kept (a reason
# that names the events file may point at the err file beside it: nostartsaid()). Fails when any of the three could not be
# copied: the caller then leaves the session file where Codex wrote it, as the only copy. A Codex review's (codex given)
# gets <name>.events.codex beside them too: its events can be empty, the API's refusal said on its err alone, and
# perf_streamread() (lib/perf.sh) reads such events as Codex's only with that file.
reviewkeep() { # <worktree> <session file, or ""> [codex]
  local c=${1##*/} d n=1 b rc=0
  d=$ST/kept/$c; b=$c.review; while [ -e "$d/$b.events" ]; do n=$((n + 1)); b=$c.review-$n; done
  mkdir -p "$d" 2>/dev/null && cp "$1.events" "$d/$b.events" 2>/dev/null \
    || { echo "conveyor: card $c: a failed review's events could not be kept in $d" >&2; return 1; }
  [ "${3:-}" != codex ] || : > "$d/$b.events.codex" 2>/dev/null || :
  # Bug: the err copy was in the events copy's chain, so an err that could not be copied (a full disk) dropped the note
  # of an events file already kept, and nostartsaid() said the words could not be kept. A part copy is removed: no err in
  # the kept folder tells nostartsaid() that the err was not kept.
  cp "$1.err" "$d/$b.err" 2>/dev/null || { rm -f "$d/$b.err"; echo "conveyor: card $c: a failed review's err could not be kept in $d" >&2; rc=1; }
  [ -z "$2" ] || cp "$2" "$d/$b.session" 2>/dev/null || { echo "conveyor: card $c: a failed review's session file could not be kept in $d" >&2; rc=1; }
  printf '; its events are kept in %s' "$b.events"; return $rc
}
# The note reviewkeep() printed (its last "; its events are kept in <name>") in a reason <text>, for a reason that replaces
# the review's own (a stall, or the API's refusal at each try): prints it, or nothing. Bug: it read the whole reason, so a CLI's words below its first line ending "; its events are kept in <a URL>" put that URL (and a credential in it) in a reason, which goes to a GitHub comment: the note is read from the first line alone, where reviewkeep() puts it, and only a name of reviewkeep()'s shape is kept.
keptnote() { # <reason text>
  local l=${1%%$'\n'*} n; [[ $l == *'; its events are kept in '* ]] || return 0; n=${l##*; its events are kept in }; n=${n%%[;[:space:]]*}
  [[ $n =~ ^[A-Za-z0-9._-]+\.review(-[0-9]+)?\.events$ ]] && printf '; its events are kept in %s' "$n"; return 0
}
# Succeeds when reviewkeep()'s <note> names kept events whose err the kept folder holds beside them; fails for no note
# (reviewleft() in lib/records.sh, nostartsaid(), apitries() in lib/session.sh).
kepterr() { # <reviewkeep()'s note, or "">
  local n=${1##*; its events are kept in }; [ -n "$1" ] && [ -e "$ST/kept/${n%.review*}/${n%.events}.err" ]
}
# nostart()'s reason (NOSTART_WHY) with reviewkeep()'s note at the end of its first line, the CLI's words below it, for a
# Claude or OpenCode review (a Codex review's reason holds none of its words: nostartsaid()). Bug: the reason was
# NOSTART_WHY alone, so it no longer named the kept events file.
nostartkept() { # <reviewkeep()'s note>
  printf '%s%s\n%s' "${NOSTART_WHY%%$'\n'*}" "$1" "${NOSTART_WHY#*$'\n'}"
}
# nostart()'s reason (NOSTART_WHY) with no word of the CLI's: its first line alone, naming the kept events or err file
# (reviewkeep()) where it pointed at "its words below": the CLI's words are in its events, or in its err when it wrote them
# to stderr alone. With no note (nothing was kept) it names the card's kept folder that could not hold them and, as the
# folder to make writable, the nearest one of it, kept or the state folder that is there, so staff have a step they can
# take: that step comes right after the cause, before the step that needs the words.
# With no err beside the kept events file (its copy failed), it says the words are in the kept events file or only in the err
# that could not be kept: Codex can write a settings error to stderr alone, so the events file may not hold them.
nostartsaid() { # <reviewkeep()'s note> <worktree>
  local w=${NOSTART_WHY%%$'\n'*} k=kept/${2##*/} where='its words in the kept events or err file' h
  if [ -n "$1" ]; then
    kepterr "$1" || where='its words, in the kept events file or only in its err that could not be kept,'
    printf '%s%s' "${w//its words below/$where}" "$1"
  elif [[ $w == *'its words below'* ]]; then
    # h: the cause and exit, up to the last "): " before the words (nostart()'s "<cause> (<exit>): <todo>"); the step
    # staff can take comes first, then the todo that needs the words. Bug: the todo came first.
    h=${w%%its words below*}; h=${h%): *}; [ "$h" != "${w%%its words below*}" ] || h=''
    [ -d "$ST/$k" ] || k=kept; [ -d "$ST/$k" ] || k=''
    if [ -n "$h" ]; then w=${w#"$h): "}
      printf '%s): its words could not be kept in kept/%s in the state folder: make %sthe state folder writable, so that the next try keeps them; then %s' \
        "$h" "${2##*/}" "${k:+$k in }" "${w//its words below/its words}"
    else printf '%s; its words could not be kept in kept/%s in the state folder: make %sthe state folder writable, so that the next try keeps them' \
      "${w//its words below/its words}" "${2##*/}" "${k:+$k in }"; fi
  else printf '%s' "$w"; fi
}
# A worktree put back after a Codex review or judge run with no Codex sandbox (codexsb()): its index and its files
# restored from <tree>, the one it was given (everything is staged before a review), so a file the run staged, an
# ignored one it added with git add -f too, leaves both; then each untracked file it added removed, bar Serena's .serena/
# (git's exclude file names it). Bugs: git restore and clean alone kept a staged file; read-tree --reset before them left
# a force-added ignored file in the worktree, as git clean skips an ignored file.
cxputback() { # <worktree> <tree>
  [ -n "$2" ] && git -C "$1" restore -q --source="$2" --staged --worktree -- . && git -C "$1" clean -fdq
}
# <a call's line> with <sec> added to its sec: the seconds of a first call whose login failed, before its retry through
# the proxy (codexreview(), claudereview(), judgecall()), so bookSec (bookstamp(), lib/records.sh) does not count that
# call as time outside the calls. A line that is not one JSON object, as it is.
plussec() { # <sec> <a call's line>
  jq -ce --argjson s "$1" 'objects | .sec = ((.sec | numbers) // 0) + $s' <<<"$2" 2>/dev/null || printf '%s\n' "$2"
}
# The proxy retry's review answer (<line>, on its exit 0) or the spent line it wrote (on a failure), each given the
# failed first call's <sec> (plussec()).
retrysec() { # <worktree> <sec> <exit> <line>
  local x
  [ "$3" != 0 ] || { plussec "$2" "$4"; return; }
  [ -s "$1.spent" ] && x=$(plussec "$2" "$(<"$1.spent")") && printf '%s\n' "$x" > "$1.spent"; printf '%s\n' "$4"
}
retryreview() { # <review function> <kept note> <seconds> <review arguments ...>
  local fn=$1 s sec=$3 f rc
  if [ "$fn" = codexreview ]; then s=$(nostartsaid "$2" "$4"); else s=$(nostartkept "$2"); fi
  shift 3
  f=$(PROXY_NOW=1 "$fn" "$@"); rc=$?; f=$(retrysec "$1" "$sec" "$rc" "$f")
  [ $rc != 0 ] || { printf '%s\n' "$f"; return 0; }
  bothsaid "$s" "$f"; return $rc
}
codexreview() { # <worktree> <brief> <instructions> <model> <effort>: one Codex review, ending as review() says
  local model=$4 effort=$5 rc roll s sec f run='' no='' kn='' t='' o
  o=$(p_realpath "$1.review.new"); rm -f "$1.review.new"; sec=$SECONDS; codexsb read-only # o: the answer file (-o) by its real path, as Codex refuses one with a symlink in it ("Not a directory"): a main checkout named through a symlink (`lane fast land`) puts one in the cards folder's path
  [ "${CODEX_SB[0]}" = -s ] || t=$(git -C "$1" write-tree) || { echo "the staged change could not be read before the review"; return 1; }
  (cd "$1" && codexargs && serenaargs "$1" review codex && reviewbin && reviewpath && slot_keepwords && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" "${SERENA_A[@]}" -m "$model" \
    -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' -c "model_auto_compact_token_limit=$CODEXCOMPACT" -o "$o" - <<<"$(rulesfirst "$1" "$3$SERENA_SAY" "$2")" > "$1.events" 2> "$1.err" 8>&-) & # Serena by the rule Serena (lib/serena.sh)
  watch $! "$1.events" "$1.live" review "$model" "" "$effort" codex; rc=$?; sec=$((SECONDS - sec))
  # With no Codex sandbox (codexsb()), a write the review made is undone: the worktree is put back to the change it was given.
  [ "${CODEX_SB[0]}" = -s ] || cxputback "$1" "$t" || { echo "the worktree could not be put back after the review"; return 1; }
  # The running total its session file holds: the tokens of a review that ended before its turn did. With none there,
  # the last total its live record was given from that file while it ran (WATCHED, liveusage()), as stopped() reads it.
  roll=$(rollout "$1.events"); [ -z "$roll" ] || { run=$(cxtotal "$roll"); }
  [ -n "$run" ] || run=$(liveusage)
  # Its seconds and, from its stream, its turns (turns completed) and its tool calls by kind (the items that
  # are not a message or reasoning).
  f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --rawfile roll "${roll:-/dev/null}" "$REVIEWREAD" "$1.events" 2>/dev/null | tail -n 1) \
    && [ -n "$f" ] || f=''
  if [ $rc = 0 ] && [ -s "$1.review.new" ] && mv -f "$1.review.new" "$1.review"; then
    if [ -n "$f" ] && jq -e '.stats.turns > 0' <<<"$f" >/dev/null; then rm -f "$roll"; routed "$f" codex && return 0; fi
    # One that reported no token usage keeps its files as a failed one does (below), so why can be read.
    if kn=$(reviewkeep "$1" "$roll" codex); then rm -f "$roll"; fi; s="review reported no token usage$kn"
    [ "$(verdict "$1.review")" != none ] || no=2
  else
    # Its events, err and session file (when rollout() found one) are kept, and the reason names the events file only: Codex's own words (which can
    # hold a credential in a URL) are never copied into a reason, as a reason goes to a GitHub comment.
    if kn=$(reviewkeep "$1" "$roll" codex); then rm -f "$roll"; fi; s="review failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT"))$kn"
    [ "$(verdict "$1.review.new" 2>/dev/null)" != none ] || no=2; fi
  # A review that failed still spent its tokens and seconds: block() records them. One whose usage cannot be read
  # is recorded all the same, with its model, effort, seconds and stats and unread (why), so it is priced as an
  # estimate (the median of its model's reviews), or counted among the unpriced steps, instead of left out.
  [ -n "$f" ] || f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" '[inputs | fromjson? // empty] as $all
    | ([$all[] | select(.type == "item.completed") | .item.type // "item"]) as $it
    | {model: $m, effort: $e, sec: $s, unread: (if ($all | length) == 0 then "the review output holds no event" else "the review output holds no token usage" end),
       stats: {turns: ([$all[] | select(.type == "turn.completed")] | length),
         tools: ($it | map(select(IN("agent_message", "reasoning", "item") | not)) | group_by(.) | map({key: .[0], value: length}) | from_entries)}}' "$1.events" 2>/dev/null) \
    || f=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the review output could not be read"}')
  f=$(routed "$f" codex)
  # A review that never began its work, and wrote no verdict (no: 2), says why (nostart()). One whose own login failed,
  # with the proxy as the reviewer's fallback, runs again at once through the proxy (proxyfallback()).
  if [ "$no" = 2 ] && nostart "$rc" "$f" "$1.events" "$1.err" codex "$model" reviewer "" "$1"; then
    if proxyfallback codex; then retryreview codexreview "$kn" "$sec" "$@"; return; fi
    signinstop review; s=$(nostartsaid "$kn" "$1"); f=$(jq -c --argjson s "$NOSTART_START" '. + {start: $s}' <<<"$f")
  fi
  jq -c '{step: "review"} + .' <<<"$f" > "$1.spent"
  [ ! -e "$1.stalled" ] || { s="stalled at review: no progress since $(<"$1.stalled")$kn"; no=2; }
  echo "$s"; return "${no:-1}"
}
# Keep cardprompt's rules ahead of card-specific instructions and paths for prompt caching.
rulesfirst() { # <worktree> <instructions> <brief>
  local h=$'# Rules\n\n' m=$'\n\nConveyor card '"${1##*/}. "
  if [[ $3 == "$h"*"$m"* ]]; then
    printf '%s\n\n%s%s%s' "${3%%"$m"*}" "$2" "$m" "${3#*"$m"}"
  else
    printf '%s\n\n%s' "$2" "$3"
  fi
}
# Keep instructions and AGENTS.md before the paths to the staged change and other review files in <worktree>.rv.
# AGENTS.md is opened once and read from that open file, whose path must resolve in the worktree and which must itself be a regular file of the worktree (its device and inode, read from the open file itself with `stat -` as macOS's /dev/fd/N gives another device, found there by a walk that follows no link: a compare by path follows links again and can be raced). Fails, saying what could not be written, or an AGENTS.md linked out of the worktree (a host file's text) or changed while it was read. <shell> is what it is told of its shell (REVIEW_SAY), else none. With noagents (antigravityreview(), lib/agy.sh: agy reads the worktree's AGENTS.md by itself), AGENTS.md is checked the same but its text is not added; another flag fails.
noshell() { # <worktree> <brief> <instructions> [<shell>] [noagents]
  local p agents='' a='' fd='' k d shot=''
  rm -rf "$1.rv"; mkdir "$1.rv" && git -C "$1" diff --cached > "$1.rv/staged.diff" || { echo "the staged change could not be written for the review"; return 1; }
  p=$'\n\n'"${4:-You have no shell}: the staged change (\`git diff --cached\`) is the file $1.rv/staged.diff. Read it there, in parts if it is large."
  [ ! -e "$1.port" ] || { cp "$1.port" "$1.rv/port.diff" && p+=" The difference the review of a port reads (the file $1.port) is the file $1.rv/port.diff: read it there."; } \
    || { echo "the port's difference could not be written for the review"; return 1; }
  [ ! -f "$1.mockup.html" ] || { cp "$1.mockup.html" "$1.rv/mockup.html" && p+=" The approved mockup ($1.mockup.html) is at $1.rv/mockup.html: read it there."; } \
    || { echo "the approved mockup could not be written for the review"; return 1; }
  [ ! -f "$1.mockup.frames.txt" ] || { cp "$1.mockup.frames.txt" "$1.rv/mockup.frames.txt" && p+=" The mockup frames ($1.mockup.frames.txt) are at $1.rv/mockup.frames.txt: read them there."; } \
    || { echo "the mockup frames could not be written for the review"; return 1; }
  if [ -d "$1.shots.d/shots" ] && IFS= read -r -d '' shot < <(shotfind "$1.shots.d/shots") && [ -n "$shot" ]; then
    cp -R "$1.shots.d/shots" "$1.rv/shots" && p+=" The screenshots in $1.shots.d/shots are in $1.rv/shots: read them there." \
      || { echo "the screenshots could not be written for the review"; return 1; }
  fi
  [ ! -f "$1.plan.md" ] || { cp "$1.plan.md" "$1.rv/plan.md" && p+=" The approved plan ($1.plan.md) is at $1.rv/plan.md: read it there."; } \
    || { echo "the approved plan could not be written for the review"; return 1; }
  # A review after a fix of review findings names that fix's diff in the card's fix rounds (donewhen.sh rereview()).
  [[ $2 != *"$1.rounds/"* ]] || { cp -R "$1.rounds" "$1.rv/rounds" && p+=" The files of the folder $1.rounds this review names are in the folder $1.rv/rounds: read them there."; } \
    || { echo "the fix rounds could not be written for the review"; return 1; }; case ${5:-} in '' | noagents) ;; *) echo "noshell: unknown flag $5 (it takes noagents)"; return 1 ;; esac
  [ ! -f "$1/AGENTS.md" ] || { exec {fd}<"$1/AGENTS.md" && a=$(p_realpath "$1/AGENTS.md") && [[ $a == "$(p_realpath "$1")"/* ]] && [ -f "/dev/fd/$fd" ] && k=$(p_devino - <&"$fd") && d=$(p_devino "$1/") && [ "${k% *}" = "${d% *}" ] && [ -n "$(find "$1/" -xdev -inum "${k#* }" -type f -print -quit 2>/dev/null)" ] && { [ "${5:-}" = noagents ] || agents=$'\n\n# AGENTS.md\n'"$(cat <&"$fd")"; }; } \
    || { [ -z "$fd" ] || exec {fd}<&-; echo "the worktree's AGENTS.md could not be read, is a link to ${a:-a file} out of the worktree, or changed while it was read: it is not given to the review"; return 1; }; [ -z "$fd" ] || exec {fd}<&-; printf '%s' "$3" "$agents" "$p"
}
# One OpenCode run, a review's or the judge's, read-only, in the worktree under REVIEW_TIMEOUT: prompt on stdin, events
# (--format json) on stdout; the model OpenCode's <provider>/<model>, the effort its variant
# (<provider>/<model>#<variant>, ocmodel(), lib/paths.sh), which an empty effort runs without. Every tool but read, glob, grep and list is
# denied, and every folder outside the worktree but <worktree>.rv (noshell()), in the last config read and in its own
# agent (conveyor-readonly), whose permissions win over the host's agents'. No worktree config is read. It runs
# --standalone, not in the shared `opencode service`, and --archived, on OpenCode 2.x alone (ocmajor(), lib/paths.sh).
ocrun() { # <worktree> <opencode:provider/model> <effort> [edit: edit allowed too, in the worktree alone, in its own agent conveyor-edit (a Self-heals fix step that changes files, healsrun(), lib/healscheck.sh)]
  local p v g=conveyor-readonly e=false a=(--standalone --archived) m=(-m "$(ocmodel "$2" "${3:-}")"); v=$(ocmajor) || { echo "$v" >&2; return 1; }; [ "${4:-}" != edit ] || g=conveyor-edit e=true
  p=$(jq -cn --arg rv "$1.rv/**" --argjson e "$e" '{"*": "deny", read: "allow", glob: "allow", grep: "allow", list: "allow"} + (if $e then {edit: "allow", external_directory: {"*": "deny"}} else {external_directory: {"*": "deny", ($rv): "allow"}} end)') || return 1
  OPENCODE_CONFIG_CONTENT=$(jq -cn --argjson p "$p" --arg g "$g" '{permission: $p, default_agent: $g, agent: {($g): {mode: "primary", permission: $p}}}') || return 1
  export OPENCODE_CONFIG_CONTENT OPENCODE_DISABLE_PROJECT_CONFIG=1
  clifallback opencode "$2" || return 1
  cd "$1" && slot_keepwords && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" opencode run "${a[@]}" --format json --agent "$g" "${m[@]}"
}
# One OpenCode review, called by review() and ending as it does, run as claudereview() runs one: the same prompt,
# with no shell (noshell()), and the same answer file, record fields (OCREVIEWREAD's) and spent file. Its answer is the
# text of its last step that wrote any (OPENCODEANSWER). It runs read-only (ocrun()); should a write get through all
# the same, the worktree is put back to the change review() was given. With no opencode on PATH it fails, saying so.
opencodereview() { # <worktree> <brief> <instructions> <model> <effort>
  local rc sec f s p no='' kn=''
  command -v opencode >/dev/null || { echo "the reviewer is the OpenCode model $4, and OpenCode (opencode) is not on PATH: install OpenCode 2.x (npm install -g @opencode/cli) and sign in to its providers (opencode auth login), or set another reviewer (conveyor.sh control reviewer)"; return 1; }
  p=$(noshell "$1" "$2" "$3") || { echo "$p"; return 1; }
  sec=$SECONDS
  (ocrun "$1" "$4" "$5" <<<"$(rulesfirst "$1" "$p" "$2")" > "$1.events" 2> "$1.err" 8>&-) &
  watch $! "$1.events" "$1.live" review "$4" "" "$5" opencode; rc=$?; sec=$((SECONDS - sec)); rm -rf "$1.rv"
  ocidkeep "$1" "$1.events" # its session, kept (--archived) as a build's is, for tidy() to delete (ocpurge(), lib/claudelast.sh)
  git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || { echo "the worktree could not be put back after the review"; return 1; }
  f=$(jq -cRn --arg m "$4" --arg e "$5" --argjson s "$sec" "$OCREVIEWREAD" "$1.events" 2>/dev/null | tail -n 1)
  jq -e objects <<<"$f" >/dev/null 2>&1 || f=$(jq -cn --arg m "$4" --arg e "$5" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the review output could not be read"}')
  f=$(routed "$f" opencode)
  if [ $rc = 0 ] && jq -Rrn "$OPENCODEANSWER" "$1.events" > "$1.review.new" 2>/dev/null && [ -s "$1.review.new" ] && mv -f "$1.review.new" "$1.review"; then
    jq -e 'has("tokens")' <<<"$f" >/dev/null && printf '%s\n' "$f" && return 0
    # One that reported no token usage, or failed (below), keeps its events and err as a failed Codex review's are (reviewkeep()): a run again overwrites both; clean() removes them with the card.
    kn=$(reviewkeep "$1" ""); s="review reported no token usage$kn"; [ "$(verdict "$1.review")" != none ] || no=2
  else
    # Its error events and stderr say why it ended (a provider's refusal, a model it does not know), and are kept with
    # the card (reviewkeep()): the reason names the events file, as a failed Codex review's does, and holds none of
    # their words, as a provider can echo a credential in them and a blocked card's reason goes to a GitHub comment.
    kn=$(reviewkeep "$1" ""); s="review failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT"))$kn"
    jq -Rrn "$OPENCODEANSWER" "$1.events" > "$1.review.new" 2>/dev/null
    [ "$(verdict "$1.review.new")" != none ] || no=2; fi
  # A review that never began its work, and wrote no verdict (no: 2), says why (nostart()).
  if [ "$no" = 2 ] && nostart "$rc" "$f" "$1.events" "$1.err" opencode "$4" reviewer "" "$1"; then
    if proxyfallback opencode; then retryreview opencodereview "$kn" "$sec" "$@"; return; fi
    signinstop review; s=$(nostartkept "$kn"); f=$(jq -c --argjson s "$NOSTART_START" '. + {start: $s}' <<<"$f")
  fi
  jq -c '{step: "review"} + .' <<<"$f" > "$1.spent"
  [ ! -e "$1.stalled" ] || { s="stalled at review: no progress since $(<"$1.stalled")$kn"; no=2; }
  echo "$s"; return "${no:-1}"
}
# What a Claude review or judge (claudereview(), judgecall()) may run, in REVIEW_TOOLS, and is told of its shell, in REVIEW_SAY: Read, Grep and Glob, no settings or MCP servers (Serena's search tools are added by serenaargs(),
# lib/serena.sh, when the rule Serena names the session), permission mode default (a headless session is refused what its rules do not allow), with --permission-prompts none and --restricted when the claude takes them (CLAUDE_PP, CLAUDE_RESTRICT, claudedyn(), lib/control.sh).
# With ast-grep installed (bin/ast-grep runs) and no noshell (a judge call outside the review), also Bash, whose one allowed command is cb-ast, with bin/ on its PATH (reviewpath(), in the session's subshell): Claude Code's own read-only commands (ls, git status) run too; a write, a cb-ast write option, a chain, a redirect or an env prefix is refused.
reviewtools() { # [noshell]
  local t=Read,Grep,Glob a=(); claudedyn # CLAUDE_PP, CLAUDE_RESTRICT (lib/control.sh)
  REVIEW_BIN='' REVIEW_SAY='You have no shell'; [ "${1:-}" = noshell ] || reviewbin
  if [ -n "$REVIEW_BIN" ]; then t+=,Bash a=(--allowedTools 'Bash(cb-ast:*)')
    REVIEW_SAY="Your shell is read-only: it runs cb-ast, a read-only ast-grep (cb-ast run -p '<pattern>' -l <language> [<path>...]), and Claude Code's own read-only commands. It refuses every command that writes"; fi
  REVIEW_TOOLS=(--permission-mode default "${CLAUDE_PP[@]}" "${CLAUDE_RESTRICT[@]}" --tools "$t" "${a[@]}" --setting-sources "" --strict-mcp-config)
}
# REVIEW_BIN: bin/ (cb-ast) when bin/ast-grep runs, else empty; reviewpath() puts it first on PATH (a Codex one too).
reviewbin() { REVIEW_BIN=$(sgbindir) || REVIEW_BIN=''; } # sgbindir(): lib/agy.sh
reviewpath() { [ -z "$REVIEW_BIN" ] || export PATH="$REVIEW_BIN:$PATH"; }
# One Claude review (a backup when Codex usage runs out), called by review() and ending as it does: the same
# instructions and brief, the same answer file, record fields and spent file, its stream read as a session's is
# (SESSIONREAD). It cannot change anything: its tools are Read, Grep and Glob, with a read-only shell (cb-ast and Claude Code's own read-only commands) when
# ast-grep is installed, and no tool that edits or writes; no settings, hooks or MCP servers (reviewtools()) but Serena's
# search tools by the rule Serena (serenaargs()). Should a write get through all the same, the worktree is put back to the
# change review() was given (everything is staged before a review): any file it changed or added is undone, bar Serena's
# .serena/ (git's exclude file names it). The staged change is put in a folder beside the worktree, given to it alone. Codex reads AGENTS.md by itself; this review is given the worktree's, once, in its prompt, so both review against the same rules.
claudereview() { # <worktree> <brief> <instructions> <model> <effort>
  local rc sec f s p d no='' kn=''
  # The card's review account, else its builder's.
  d=$(acctenv "${RACCT:-$ACCT}") || { echo "$d"; return 1; }
  reviewtools; serenaargs "$1" review claude
  p=$(noshell "$1" "$2" "$3$SERENA_SAY" "$REVIEW_SAY") || { echo "$p"; return 1; }
  sec=$SECONDS # CLAUDE_DYN: set by reviewtools() (claudedyn(), lib/control.sh)
  (cd "$1" && proxyenv && cacheenv && acctrun "$d" && reviewpath && slot_keepwords && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" claude -p --model "$4" --effort "$5" "${REVIEW_TOOLS[@]}" "${SERENA_A[@]}" \
    --add-dir "$1.rv" --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" \
    <<<"$(rulesfirst "$1" "$p" "$2")" > "$1.events" 2> "$1.err" 8>&-) &
  watch $! "$1.events" "$1.live" review "$4" "" "$5" claude; rc=$?; sec=$((SECONDS - sec)); rm -rf "$1.rv"
  git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || { echo "the worktree could not be put back after the review"; return 1; }
  f=$(jq -cRn --arg m "$4" --arg e "$5" --argjson s "$sec" "$SESSIONREAD" "$1.events" 2>/dev/null | tail -n 1)
  jq -e 'objects | has("ok")' <<<"$f" >/dev/null 2>&1 \
    || f=$(jq -cn --arg m "$4" --arg e "$5" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the review output could not be read", ok: false}')
  proxypack; f=$(routed "$f")
  # The answer is the text of its last result, ending in one newline (verdict() reads the last line).
  if [ $rc = 0 ] && [ "$(jq -r .ok <<<"$f")" = true ] \
    && jq -Rrn '[inputs | fromjson? // empty | objects | select(.type == "result")] | last | .result | strings | sub("\\s+$"; "")' "$1.events" > "$1.review.new" 2>/dev/null \
    && [ -s "$1.review.new" ] && mv -f "$1.review.new" "$1.review"; then
    routedone 1
    # One whose usage is only part of what it used (unread) keeps nothing here: with no verdict, reviewed() keeps its events
    # and err. Bug: one with a verdict kept them too, as a failed review's.
    jq -e 'has("tokens")' <<<"$f" >/dev/null && jq -c 'del(.ok, .cause)' <<<"$f" && return 0
    # One that reported no token usage, or failed (below), keeps its events and err as a failed Codex review's are (reviewkeep()): a run again overwrites both; clean() removes them with the card.
    kn=$(reviewkeep "$1" ""); s="review reported no token usage$kn"; [ "$(verdict "$1.review")" != none ] || no=2
  else kn=$(reviewkeep "$1" ""); s="review failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT"))$kn"$'\n'"$(cliwords "$(tail -n 60 "$1.err")")"
    jq -Rrn '[inputs | fromjson? // empty | objects | select(.type == "result")] | last | .result | strings | sub("\\s+$"; "")' "$1.events" > "$1.review.new" 2>/dev/null
    [ "$(verdict "$1.review.new")" != none ] || no=2; fi
  # A review that never began its work, and wrote no verdict (no: 2), says why (nostart()). One whose subscription
  # login failed, with the proxy as its fallback, runs again at once through the proxy (proxyfallback()).
  if [ "$no" = 2 ] && nostart "$rc" "$f" "$1.events" "$1.err" claude "$4" reviewer "${RACCT:-$ACCT}" "$1"; then
    routedone 0
    if proxyfallback; then retryreview claudereview "$kn" "$sec" "$@"; return; fi
    signinstop review; s=$(nostartkept "$kn"); f=$(jq -c --argjson s "$NOSTART_START" '. + {start: $s}' <<<"$f")
  else routedone 1; fi
  jq -c '{step: "review"} + del(.ok, .cause)' <<<"$f" > "$1.spent"
  [ ! -e "$1.stalled" ] || { s="stalled at review: no progress since $(<"$1.stalled")$kn"; no=2; }
  echo "$s"; return "${no:-1}"
}

# The judge. With the control record's judge on (`control judge on`; judgeon()), a judge reads each review of a card's change that holds findings, before
# the card acts on it: the findings, the card's staged change, the issue (the brief) and the findings already
# declined on this issue's cards (the declined list, DECLINED, holds them); the review after a fix round also gets the findings
# that round was told to fix, each with the judge's earlier reason when the judge gave a readable line for it (fixedbefore()). It marks each finding accepted, declined or
# outside (real, but not caused by the card's change), with a one-line reason, and declines a finding at any level (P0 to P3) only when its claim is wrong about the code, its proof cannot happen with what the project really runs, or its defect is already fixed on main ("rare case" is
# no reason except at P2 or P3 when judgeRare names that level; a P3 is not declined for being minor). A declined finding becomes a line `DECLINED:
# <finding> (judge: <reason>)` of the review, which is no finding (NOTFINDING): it causes no fix round and no
# follow-up, and a review left with no finding is a GO; it goes to the declined list (declined(), by: "judge", why: the reason, kind: the kind the reason starts with, JUDGE, when it starts with one;
# `claim wrong` for a `LIMIT CONFLICT:` line, a wrong output a do-not-raise line would hide: donotraise()). An outside finding becomes a line `OUTSIDE: <finding> (judge: <reason>)`
# of the review, no finding either (no fix round for this card), and a JSON line {finding, reason} of
# <worktree>.outside, kept over the card's rounds (a later round's ruling of a finding replaces it, and one that is no
# longer outside, or goes to the self-heals list, leaves it): when the card lands, followups() files each as a follow-up of the
# card, as a NO-GO finding is filed. The review's record line holds judge: {model, effort, sec,
# tokens, usage, accepted: [{n, finding, place, reason, cost, effect, round1 (below)}], declined: [{n, finding, place, reason, kind (when its reason starts with one)}], outside: [{n, finding, place, reason, effect}],
# selfheals: [{n, finding, place, reason, effect, cost (an accepted one's), outside (true for an OUTSIDE one)}] (below), back: the lines of the fix round's findings it was given, when it was given any, read: when the declined list it was given was read}; n is the
# finding's number as the judge was given it (its F<n>), and cost is what the judge wrote after "Cost to every card:",
# which every accepted finding the judge decided has: cost is null on a finding the judge gave no line for that could
# be read, which is kept in accepted for the fix round but is not accepted.
# Each finding reaches the judge marked with its place: inside the card's diff (any file:line it names, a path under the worktree read as one in it, is a
# line the staged change adds or changes, or one of the two lines a removal sits between, or its file is one the
# change deletes or changes as binary), outside it (an unchanged line beside a changed one too), or none (it
# names no file:line). One outside it is accepted when the card's change causes it, and answered OUTSIDE when it is real
# but the change did not cause it.
# The control record's judgeAlways (`control judge always <kind>...`) lists the finding kinds that are always accepted: the reviewer tags a finding of one with
# its kind right after its level (KINDS; the same word anywhere else in the finding is no tag), and a tagged finding is accepted whatever the judge says, wherever it is.
# The judge runs on the seat judgeseat() names (the reviewer's CLI too, when the control record sets it; left at
# default, another model family than the reviewer's), read-only, as a review does. A judge that
# cannot run or fails, or whose answer holds no decision line that is read, changes nothing: every finding is accepted, as
# with the judge off, and the line's judge says why (failed). No card is blocked by it. A decision line is read only when
# it parses whole and names a finding of the review. The last such line for each finding counts. An accepted finding's
# line (an ACCEPT, or any answer for an always-accepted kind) holds a reason and its cost. Each finding with no such line is
# accepted (a line that names an unknown finding is dropped). An answer that is not read whole leaves the judge's line
# with failed, decided (the findings decided from it) and raw (its last 2,000 characters).
# Each accepted or outside finding also has its kind, effect (HARMRULE): what its failure does, never how likely it
# is. The reason starts with `harm:`, `self-heals:`, `cleanup:`, `already guarded:` or `docs drift:`; a reason with
# none leaves effect out, and such a finding is harm, so nothing is lost. A finding of another kind than harm whose
# Proof says it was seen in real logs or records is harm (SEENRX, lib/followups.sh), its reason saying so; so is an
# already-guarded one whose reason names no check found at a file:line of the worktree (guardless(), lib/guardat.sh).
# Only P2 and P3 can go to a list during Judge, and on the first review only inside the change.
# A finding of a kind kept off the belt (LISTKINDS) outside the change, and on a follow-up card (its issue's body has
# a "Follow-up depth: N" line, N 1 or more: followups()) an accepted one, is written to its list (healsadd(),
# lib/followups.sh: the self-heals list, or the docs list for docs drift) in place of a follow-up or a fix round: it
# becomes a line `SELFHEALS: <finding> (judge: <kind>: <reason>)` of the review, no finding (NOTFINDING), in the line's
# selfheals. On a card that is no follow-up, an accepted finding of such a kind inside the change gets one fix round first (issue 3037): at the card's first review (no earlier review line of the card has a verdict) it stays a finding (NO-GO, the fix round gets it), round1: true on its judge.accepted line (and in <worktree>.effects, below), so loopstop() (lib/card.sh) gives it that round and reusable() never reuses that review.
# At each later review, so are the accepted findings of a review whose accepted findings are each of such a kind (HEALSEVERY); with a harm finding, or one with no kind, beside them, each accepted
# finding of a kind kept off the belt is fixed in the card's fix rounds as before; its effect goes to
# <worktree>.effects ({finding, effect, reason} a line, with a self-heals ruling's heal and a first review's round1, the last ruling of a finding kept), which afterreview() (lib/card.sh) reads at the last review, where it blocks no
# card, and followups() should it be left there. A finding of an always-accepted kind is harm whatever kind its
# reason gives, its reason saying so: it is never moved, and at the card's last review it goes where any harm finding
# goes as the card lands (afterreview(), lib/card.sh): followups() (lib/followups.sh) or capheals() (lib/fufile.sh)
# files it as a follow-up, parks a P2 or P3 on the self-heals list (or a P0 or P1 as its own card at the depth cap),
# or records a commitonly() finding on the filed line without filing one. A docs drift finding is docs drift on the card's own lines too (issue 2010): it gets no fix round of its own but the one above, and never blocks the card. The lists keep the last ruling too: a finding an earlier round put on one that this round does not leaves it (healsunput()). HEALWAYS: the ways a self-heals finding heals, as the judge is told them (JUDGE, below; healsrejudgeprompt(), lib/healsrejudge.sh), set here, not in lib/paths.sh, as JUDGE reads it when this file is sourced, also by a test that sources this file alone.
HEALWAYS='`wait` (a card waits longer), `again` (a step runs again), `text` (wrong text that the next poll or turn corrects), `extra` (extra work or cost only) or `docs` (a doc or comment)' HARMRULE='Sort each finding you accept or mark outside by what its failure does, never by how likely it is:
- harm: data is lost or written wrong (card records, issues, kept work); wrong code lands or pushes, or a check
  passes that should fail; the belt or a card gets stuck and nothing recovers it without a person; a stop that
  nobody is told of; private text is published; a security hole; a second copy of an existing helper, parser,
  formatter, style or fact (never cleanup).
- self-heals: the failure heals itself (a card waits longer, a step runs again, a slot is briefly over its cap);
  wrong or missing text that the next poll or turn corrects; extra work or cost, with no wrong result.
- cleanup: its fix changes no behaviour: an unused variable, a redundant check, a misleading name, a stale comment
  (never a second copy of an existing helper, parser, formatter, style or fact).
- already guarded: the finding is real, but another check in the code already stops the bad outcome; it names a
  missing second guard, not an open hole. The reason names that check as file:line; with none, it is harm.
- docs drift: a guide or README omits or misdescribes what the code does correctly.
A finding whose Proof says it was seen in real logs or records is harm, even when it heals itself. When you cannot
tell, it is harm.'
JUDGE='You are the judge of a code review. A reviewer read the staged change in this worktree (`git diff --cached`)
against the issue below and wrote the findings at the end of this message, numbered F1, F2 and so on. Decide for
each finding whether it counts: accept it, decline it, or mark it outside. Read the change and the code it touches;
do not run tests or builds and change nothing. Each finding is followed by the lines it cites, with a few around them,
and the staged change is given whole when it is small; read the rest of the change and the code by your tools. When
you cannot tell yet whether a claim is right or a proof can happen, read the code until you can: doubt alone is no
reason to decline.
Each finding is marked with its place: `inside the diff` (its file and line are in the staged change), `outside the
diff` (they are not) or `no place` (it names no file and line). A finding also carries `proof line: match` (the code line its proof quotes is the line of the staged change), `differs` (the line is other text or does not exist) or `none` (it quotes no line): for `differs` or `none`, read the code before you accept it, and decline it as `claim wrong` when the code does not do what the finding says.
Answer OUTSIDE for a real defect that this card'"'"'s change did not cause: code the card neither changed nor broke.
The card lands without a fix for it, and the finding is filed as a follow-up of the card. A finding is real when
its proof can happen with what the project really runs and its claim is right. "Not about this card'"'"'s change" is
never a reason to decline a real finding: answer OUTSIDE for it.
Accept a finding only when all of these hold. One rule holds at every level, P0 to P3:
- It is inside the diff, or the card'"'"'s change causes it: a caller or dependant the change breaks. For one outside the
  diff, the reason names the changed line that causes it.
- Its proof can happen with what the project really runs: its real config, commands and inputs. Decline a proof that
  needs a stub built to misbehave, or a setup the project does not have.
<rare>
A finding that a test does not check what its name, its comment or the issue'"'"'s Done-when says it checks (it passes
with the behaviour broken) is a real defect at its level: "only a test gap" and "hypothetical" are no reason to
decline it. <reuse> "It works" and "only a copy" are no reason to decline it.
A decline reason starts with its kind, then a colon and why: `claim wrong` (its claim is wrong about the code),
`cannot happen` (its proof cannot happen with what the project really runs), `fixed` (the defect is already fixed on
main), `rare case` (only where the rule above allows it), `not this change` or `other` (P2 or P3 only).
A finding marked `[E<n>]` is the same finding back after its fix: the reviewer found it again after a fix session changed
the code for it. The findings that fix round was told to fix are listed before the findings, each with your earlier
reason for accepting it when you gave one that could be read (when there are any). A finding you accepted before is declined now only when the fix made it
untrue: the reason starts with `claim wrong` and says what the fix changed (`fixed` is for a defect already fixed on main). Otherwise judge it as the code stands.
A finding already declined or ruled OUTSIDE on a card of this issue (listed before the findings, with the kind of its decline or its OUTSIDE ruling) and raised again with nothing new is a repeat:
the same claim about the same code, with only a value in its proof different (a width, a count, a name, a time). A repeat is declined, with the earlier kind, when that kind is `claim wrong`, `cannot happen` or `fixed`, or the defect is fixed on main.
A repeat of an OUTSIDE ruling, or of a decline of the kind `not this change`, gets its earlier ruling again: answer OUTSIDE (or DECLINE) as before, and the reason starts with the earlier kind and names the earlier finding by its file:line.
When the earlier kind is `rare case`, `other` or none, or a fix round of this card changed the lines the finding names since that ruling (the lines marked `the code before the last fix round` or `the code at the first ruling` show the earlier code), judge the finding from the code, as a new finding.
Answer OUTSIDE for a real finding of any level that the change did not cause, also when its proof needs an uncommon input or timing.
A finding marked `always accepted` is of a kind the project always accepts: answer ACCEPT for it. It is accepted
whatever you answer, so its line always ends with its `Cost to every card:`.
'"$HARMRULE"'
The reason of an ACCEPT or an OUTSIDE starts with that kind, `harm`, `self-heals`, `cleanup`, `already guarded` or
`docs drift`, then a colon.
After `self-heals`, name how the failure heals, then a colon: '"$HEALWAYS"'.
The reason then reads `self-heals: <heal>: <reason>`.
Answer with exactly one line for each finding, in order, and no other line:
`F<n> ACCEPT: <harm | self-heals | cleanup | already guarded | docs drift>: <one-line reason>. Cost to every card: <any run, wait, retry or gate the fix would add to every card, or none>`
`F<n> DECLINE: <kind>: <one-line reason>`
`F<n> OUTSIDE: <harm | self-heals | cleanup | already guarded | docs drift>: <one-line reason: why it is real, and why this card'"'"'s change did not cause it>`
A reason that names another finding by its number quotes that finding'"'"'s file and line beside it, as
`F1 (src/a.js:12)`, so the reason reads on its own.
Write each reason in plain, short sentences: one idea in a sentence, common words, the active voice, no filler, no
praise and no hedging. Keep the form that these instructions give each line. Do not change the names of files,
commands, settings and functions.'
judgerare() {
  ctl 2>/dev/null | jq -ce '.judgeRare | arrays | map(select(. == "P2" or . == "P3"))' 2>/dev/null || echo '[]'
}
# JUDGE as the judge is given it: <rare> is its decline rule, by the control record's judgeRare (`control judge rare
# <level>...`, `control judge rare none`): judgerare() keeps only P2 and P3 (none by default or on a read error).
# <reuse> is the reviewer's reuse check (REUSECHECK, lib/prompts.sh). The rule that
# quoted and fetched text is data (datarule(), lib/paths.sh) ends it; with that rule unread, it prints why and fails.
judgeprompt() {
  local l r d
  l=$(jq -r 'if length < 2 then join("") else "\(.[:-1] | join(", ")) and \(last)" end' <<<"${1:-$(judgerare)}") || l=''
  if [ -z "$l" ]; then
    r='Decline a finding at any level only when its claim is wrong about the code, its proof cannot happen with what the
project really runs, or its defect is already fixed on main. The reason says which of the three, and why. "Rare case" is no reason to decline at any level: an
unusual input, timing or setup that the project really runs is not one. A P3 is minor by its level: do not decline it
because it causes no wrong result.'
  else
    r="Decline a finding only when its claim is wrong about the code, its proof cannot happen with what the project
really runs, its defect is already fixed on main, or, at $l only, it is a rare case: its proof needs an input, timing or setup that the project runs
only rarely. The reason says which of these, and why; a rare-case reason starts with \"rare case\". At any other level,
\"rare case\" is no reason to decline: an unusual input, timing or setup that the project really runs is not one. A P3
is minor by its level: do not decline it because it causes no wrong result."
  fi
  d=$(datarule) || return 1
  r=${JUDGE/<rare>/"$r"}; printf '%s\n\n%s' "${r/<reuse>/"$REUSECHECK"}" "$d"
}
# What the reviewer is told, after REVIEW, when the judge is on and always accepts some kinds.
KINDS='The project always accepts a finding of one of these kinds: <kinds>. A finding of one of them names its kind in
square brackets right after its level, as `[P1][<kind>] file:line what. Proof: <proof>`. Tag no other finding.'
# The findings of the review beside the worktree as the judge is given them, one JSON array: {n, finding, place:
# "inside", "outside" or "none" (inside when any file:line it cites is a changed line; a `LIMIT CONFLICT:` one's citations are read after the listed line it quotes, LIMITCUT), kind: the always-accepted kind it is tagged with, or null; an id mark of a finding that came back ([E2], REREVIEW) before or after its kind mark leaves it tagged}.
judgemarks() { # <worktree> <the always-accepted kinds, a JSON array>
  grep -Ev "$NOTFINDING" "$1.review" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk 'NF && !seen[$0]++' \
    | jq -cRn --argjson always "$2" --arg wt "$1/" --arg real "$(cd "$1" && pwd -P)/" --rawfile names <(git -C "$1" diff --cached --no-renames --name-only) --rawfile pl <(proofline "$1") \
      --rawfile hunks <(git -C "$1" diff --cached --no-renames -U0 | diffhunks 2) "$RX$LIMITCUT$WTLESS$HUNKSJQ"'
      ($names | split("\n") | map(select(. != ""))) as $files | ($pl | split("\n")) as $pw
      | ($hunks | hunks) as $h
      | def changed: (.[0] | ltrimstr("./")) as $p | (.[1] | tonumber) as $ln | any($files[]; . == $p) and (all($h[]; .file != $p) or any($h[]; .file == $p and .from <= $ln and $ln <= .to));
        [inputs] | to_entries | map(.value as $l | ($l | wtless($wt; $real) | limitcut | [scan("([A-Za-z0-9_./-]+):([0-9]+)")]) as $ws
        | {n: (.key + 1), finding: $l, proof: ($pw[.key] // "none"),
           place: (if ($ws | length) == 0 then "none" elif any($ws[]; changed) then "inside" else "outside" end),
           kind: ([$always[] | select(. as $k | $l | gsub("\\s*\\[E[0-9]+\\]"; "") | test("^\\[P[0-3]\\]\\[" + ($k | rx) + "\\]"; "i"))] | first)})'
}
# A refused tool matters only if the call fails or its answer cannot be read.
JUDGEREFUSED='if .refused and .failed then .failed += ", the guard refused the tool \(.refused)" else . end | del(.refused)'
# One judge call, read-only as a review is (claudereview(), codexreview(), opencodereview(), antigravityreview()): its answer in
# <worktree>.judge. Prints its fields as one JSON object, {model, effort, sec} and, when they can be read, tokens,
# usage and stats (turns, tool calls by name, models, as the review's line has them), and unread (why) when the usage
# read is missing or only part of what it used (an OpenCode judge's holding its cost, usage.cost, when it reports one); one that fails prints them with failed (why) and fails.
# The check of a Fix hollow cases card (hollowproof(), lib/speedproof.sh) runs it on another seat: CALLSEAT, a seat as seat() prints it, with CALLSTEP and CALLACT the step and action its live record shows.
# A Claude, OpenCode or Codex judge runs under watch() from its input on (judgerun()): one that makes no progress for STUCK seconds (a git command or its CLI that hangs) is ended and runs once more after REVIEW_PAUSE; a second such
# end fails it with stalled (the time <worktree>.stalled held), and card() blocks the card on it. An agy one (agyjudge()) does not run under watch().
# The review's judge and its replay on a claude that takes --json-schema (claudedyn(), lib/control.sh) get schema/judge.schema.json, read by jq/judgelines.jq; on a codex that takes --output-schema (codexcaps() schema), that schema made strict (CXSTRICT) as a file in <worktree>.rv for the call alone, its JSON answer read by jq/judgelines.jq too and an answer that is not such JSON kept as it is; on agy, the schema by --json-schema (agyjudge(), lib/agy.sh).
# While it runs, <worktree>.live.judge marks the live record as the judge's: a stop then (stopped(), lib/session.sh) puts the review's own model and CLI on its line.
judgecall() { local jrc; : > "$1.live.judge" 2>/dev/null; judgecall1 "$@"; jrc=$?; rm -f "$1.live.judge"; return $jrc; } # <worktree> <instructions> <the brief and the findings>
judgecall1() { # <worktree> <instructions> <the brief and the findings>: judgecall()'s call
  # shellcheck disable=SC2034 # PROXY_ROLE is read by proxyroute() in lib/control.sh
  local s=${CALLSEAT:-} model effort agent d p rc sec s0 f='' roll run='' t='' js=() n=0 mid='' PROXY_ROLE=reviewer # the review's route (proxyroute())
  [ -n "$s" ] || s=$(judgeseat) || { jq -cn '{failed: "the control record names no judge, and the pack allows the review no model of another family than the reviewer runs on"}'; return 1; }
  jqget "$s" model model effort effort agent agent || model='' effort='' agent=''
  d=$(seatwait judge "$s" "$1" "${CALLSTEP:-review}") || { jq -cn --arg m "$model" --arg r "$d" '{model: $m, failed: $r}'; return 1; } # the CLI the seat names, never another; one gone for a moment is waited for
  rm -f "$1.stalled"; sec=$SECONDS s0=$SECONDS
  # A try that made no progress for STUCK seconds (watch()) runs once more after REVIEW_PAUSE, as a review's does (reviewed()).
  while judgetry "$@" || return 1; [ -e "$1.stalled" ] && [ $n = 0 ]; do
    n=1; echo "conveyor: card ${1##*/}: its judge made no progress for ${STUCK}s: ended, and run once more after ${REVIEW_PAUSE}s" >&2; sleep "$REVIEW_PAUSE"
  done
  [ -z "$mid" ] || model=$mid
  f=$(jq -c --arg m "$model" --arg e "$effort" --argjson s "$sec" --arg a "$agent" '(. // {model: $m, effort: $e, sec: $s}) | if (.usage | type) == "object" or (.unread | type) == "string" then . else . + {unread: "the judge output holds no token usage"} end | if $a == "" then . else . + {cli: $a} end' <<<"${f:-null}" 2>/dev/null || printf '%s\n' "$f") # f, else {model, effort, sec}, with unread when no usage was read, as a review's: spent() (lib/records.sh) and jq/rows.jq count a fit line with neither as no call (fitrec(), lib/claim.sh); cli: the CLI its seat ran it on (the Card Inspector's model pill)
  # A second stall fails it, with when its progress stopped (stalled), which card() blocks the card on.
  [ ! -e "$1.stalled" ] || { d=$(<"$1.stalled"); rm -f "$1.stalled"; jq -c --arg t "$d" --arg s "${CALLSTEP:-review}" '. + {failed: "the judge stalled twice at \($s): no progress since \($t)", stalled: $t}' <<<"$f"; return 1; }
  [ $rc = 0 ] && [ -s "$1.judge" ] && { printf '%s\n' "$f"; return 0; }
  # Its login failed and the proxy is the reviewer's fallback: asked again at once through the proxy. Its sec counts
  # the failed call too, so the step's time outside the calls (bookSec) does not hold it.
  ! loginfallback "$rc" "$agent" "$1.judge.events" "$1.judge.err" \
    || { f=$(PROXY_NOW=1 judgecall "$@"); rc=$?; plussec "$sec" "$f"; return $rc; }
  jq -c --arg r "the judge call failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT")), or gave no answer" '. + {failed: $r} | '"$JUDGEREFUSED" <<<"$f"; return 1
}
# One try of judgecall(), in its shell: it sets judgecall1()'s rc, sec (from s0, so a second try's holds the first's
# too), f, mid and t; one that cannot start prints judgecall()'s failed line and fails.
judgetry() { # <worktree> <instructions> <the brief and the findings>
  local jl answer; rm -f "$1.judge" "$1.judge.events"
  jqran jl judgelines.jq || { jq -cn '{failed: "the judge'\''s reading of its answer (jq/judgelines.jq) could not be read at this loop'\''s commit"}'; return 1; } # the file of the loop's commit, which fits its HEALSONE (lib/paths.sh)
  # Its live record names the step it is in: JUDGEGIT until its CLI starts (judgerun()); an agy judge's, CALLACT from the start.
  jq -cn --arg m "$model" --arg e "$effort" --arg s "${CALLSTEP:-review}" --arg a "$(if [ "$agent" = antigravity ]; then echo "${CALLACT:-the judge reads the findings}"; else echo "$JUDGEGIT"; fi)" '{step: $s, at: (now | todate), last: null, turns: 0, model: $m, action: $a} + (if $e == "" then {} else {effort: $e} end)' > "$1.live.tmp" && mv -f "$1.live.tmp" "$1.live"
  if [ "$agent" = claude ]; then
    # The card's review account, else its builder's; the staged change is a file given to it alone; a review's tools (reviewtools()), the cb-ast shell for the review's judge and its replay alone.
    d=$(acctenv "${RACCT:-$ACCT}") || { jq -cn --arg r "$d" '{failed: $r}'; return 1; }
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be written for the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgeclaude "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1; rm -rf "$1.rv"
    f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$SESSIONREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '{model, effort, sec, tokens, usage, cacheFirst, stats, unread, ok} | del(.[] | nulls)' 2>/dev/null)
    [ $rc != 0 ] || { [ "$(jq -r .ok <<<"$f" 2>/dev/null)" = true ] \
      && jq -Rrn '[inputs | fromjson? // empty | objects | select(.type == "result")] | last | '"$HEALSONE$jl" "$1.judge.events" > "$1.judge" 2>/dev/null; } || rc=1
    # Should a write get through all the same, the worktree is put back to the change the review read.
    git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || rc=1
    f=$(jq -c 'del(.ok)' <<<"$f" 2>/dev/null)
  elif [ "$agent" = opencode ]; then
    # Run as an OpenCode review is (ocrun()), with the staged change a file given to it alone.
    command -v opencode >/dev/null || { jq -cn --arg m "$model" '{model: $m, failed: "the judge is the OpenCode model \($m), and OpenCode (opencode) is not on PATH"}'; return 1; }
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be written for the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgeoc "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1; rm -rf "$1.rv"
    # Its session, for tidy() to delete, as the review's (opencodereview()); not for the replay and sort judges, whose
    # worktrees are removed with no tidy() (lib/replay.sh, lib/heals.sh, lib/healsrejudge.sh), so nothing reads the file.
    case ${CALLSTEP:-} in replay | sort) ;; *) ocidkeep "$1" "$1.judge.events" ;; esac
    # A judge can decide before its last step. Other callers need just the final answer.
    answer=$OPENCODEANSWER
    [[ ${CALLSTEP:-review} != @(review|replay) ]] || answer='[inputs | fromjson? | objects | select(.type == "text") | .part.text? | strings] | join("\n") | select(. != "")'
    [ $rc != 0 ] || jq -Rrn "$answer" "$1.judge.events" > "$1.judge" 2>/dev/null || rc=1
    git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || rc=1
    f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$OCREVIEWREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '{model, effort, sec, tokens, usage, stats, unread} | .stats.models = [.model] | del(.[] | nulls)' 2>/dev/null) # OCREVIEWREAD gives model and stats in each object
  elif [ "$agent" = antigravity ]; then agyjudge "$1" "$2" "$3" "$model" "$effort" || return 1 # lib/agy.sh: it sets rc, sec and f
  else
    codexsb read-only; js=()
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be read before the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgecodex "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1
    # The model id, the tree and the answer form (judgecodex()) that the subshell wrote; none, from a try ended before it wrote them.
    mid=$(cat "$1.rv/model" 2>/dev/null) t=$(cat "$1.rv/tree" 2>/dev/null); [ ! -e "$1.rv/judge.schema.json" ] || js=(--output-schema "$1.rv/judge.schema.json")
    # With no Codex sandbox (codexsb()), the worktree is put back after the judge, as after an OpenCode one.
    [ "${CODEX_SB[0]}" = -s ] || [ -z "$t" ] || cxputback "$1" "$t" || rc=1
    rm -rf "$1.rv"; [ ${#js[@]} = 0 ] || [ $rc != 0 ] || { p=$(jq -Rrs "$HEALSONE"'{structured_output: (fromjson? // null)} | '"$jl" "$1.judge" 2>/dev/null) && [ -n "$p" ] && printf '%s\n' "$p" > "$1.judge"; }
    roll=$(rollout "$1.judge.events"); [ -z "$roll" ] || run=$(cxtotal "$roll")
    f=$(jq -cRn --arg m "${mid:-$model}" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --rawfile roll "${roll:-/dev/null}" "$REVIEWREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '.stats.models = [.model]' 2>/dev/null)
    [ -z "$roll" ] || rm -f "$roll"
  fi
  return 0 # a read above that failed (no events: a try ended before its CLI) leaves f empty, and is no failure to start
}
# The judge's message from its findings on (judged()): the whole staged change when it is under JUDGEDIFFLINES lines, then
# each finding of <worktree>.judge.marks with the lines it cites (excerpts(), as the Board shows them), less the staged ones that change adds each of (exshown()):
# the judge reads a larger diff (its file, judgediffsay()) and the code by its tools. A finding with no lines that can be read has none beside it.
# Each finding's lines come with JUDGECONTEXT lines before and after them, and, with <the tree before the last fix round>, the lines that fix deleted too,
# as the Board shows them; with <the ruling trees> (card()'s ftree: `<file>\t<from>\t<to>\t<tree>` per ruled citation),
# the lines at that citation's first ruling, when they differ. The replay (replay.sh) writes the marks file it reads.
JUDGECONTEXT=10
judgefindings() { # <worktree> [<the tree before the last fix round> [<the ruling trees, one "<file>\t<from>\t<to>\t<tree>" a line>]]
  local d m f ex ex2 h='' p a b rt at
  d=$(git -C "$1" diff --cached 2>/dev/null) || d=''
  [ -z "$d" ] || ! judgediffinline "$(wc -l <<<"$d")" || { printf '%s\n%s\n\n' "$JUDGEDIFFHEAD" "$d"; h=$(git -C "$1" diff --cached -U0 2>/dev/null | diffhunks 0); }
  echo '# The findings'
  while IFS= read -r m; do
    jq -r '"F\(.n) [\({inside: "inside the diff", outside: "outside the diff", none: "no place"}[.place])\(if .kind then "; always accepted: \(.kind)" else "" end); proof line: \(.proof // "none")] \(.finding)"' <<<"$m"
    f=$(jq -r .finding <<<"$m")
    ex=$(excerpts "$1" "${2:-}" <(printf '%s\n' "$f") "$JUDGECONTEXT") || ex='[]'
    if [ -n "${3:-}" ]; then
      while IFS=$'\t' read -r p a b; do
        [ -n "$p" ] && [[ $a =~ ^[0-9]+$ ]] || continue
        at=$p:$a; [ -z "$b" ] || at+=-$b
        a=$((10#$a)); [ "$a" -ge 1 ] || continue
        [[ ${b:-} =~ ^[0-9]+$ ]] && b=$((10#$b)) && [ "$b" -ge "$a" ] || b=$a
        rt=$(rulingtree "$3" "$p" "$a" "$b")
        [ -n "$rt" ] && [ "$rt" != "${2:-}" ] || continue
        ex2=$(excerpts "$1" "$rt" <(printf '[P2] %s\n' "$at") "$JUDGECONTEXT") && ex2=$(jq -c --argjson e "$ex2" '. as $x | . + [$e[] | select(.side == "fix") | select(. as $y | any($x[]; (.side | IN("fix", "ruling")) and .at == $y.at and .lines == $y.lines) | not) | .side = "ruling"]' <<<"$ex") && ex=$ex2 || :
      done < <(excite "$1" <(printf '%s\n' "$f"))
    fi
    [ -z "$h" ] || { ex2=$(exshown "$h" <<<"$ex") && ex=$ex2; } || :
    jq -r '.[] | .from as $f | "  Lines at \(.at) (\({new: "the staged change", old: "the code before the change", fix: "the code before the last fix round", ruling: "the code at the first ruling"}[.side])):", (.lines | to_entries[] | "    \($f + .key): \(.value)")' <<<"$ex"
  done < <(jq -c '.[]' "$1.judge.marks")
}
# The earliest ruling tree in <ftree lines> for citation <file> <from> <to>: exact (file, from, to) match first, else
# the earliest entry on <file> overlapping [from, to], else overlapping [from - JUDGECONTEXT, to + JUDGECONTEXT], else
# the earliest entry on <file>, else empty.
rulingtree() { # <ftree lines> <file> <from> <to>
  awk -F '\t' -v p="$2" -v a="$3" -v b="$4" -v c="$JUDGECONTEXT" '
    BEGIN { a += 0; b += 0; c += 0 }
    $1 == p {
      f = $2 + 0; t = $3 + 0
      if (f == a && t == b) { print $4; found = 1; exit }
      if (!ov && f <= b && t >= a) ov = $4
      if (!near && f <= b + c && t >= a - c) near = $4
      if (!any) any = $4
    }
    END { if (!found) { if (ov) print ov; else if (near) print near; else if (any) print any } }' <<<"$1"
}
# The findings the last fix round of the card was told to fix, each with its id and the reason the judge gave when it
# accepted it, none when the judge gave no readable line for it (the reason findings.jsonl keeps for the review that
# round fixed, donewhen.sh rounded(); a retried card's rounds come with its kept patch), as a section for the judge;
# nothing when no fix round has run. The reason is never looked up in the issue's review records: a newer one can be of
# a review after a test fix with no new round, and an older one of a patch `retry --fresh` discarded or, with issue 0,
# of another card.
fixedbefore() { # <worktree>
  [ -s "$1.rounds/findings.jsonl" ] || return 0
  jq -rs '([.[] | select(.tracked | not) | .round] | max) as $m
    | [.[] | select(.round == $m and (.tracked | not))
      | "- \(.id) \(.line)" + (if .reason then " (accepted: \(.reason))" else "" end)]
    | if length == 0 then empty else "# The findings the last fix round was told to fix", .[], "" end' "$1.rounds/findings.jsonl" 2>/dev/null
}
# The judge's already-guarded rulings in <worktree>.judge.said whose reason names no check found at a file:line of the
# worktree (guardless(), lib/guardat.sh) become harm: the reason says so, and the finding goes to no list. Fails
# only when the file cannot be read or written again.
guardsaid() { # <worktree>
  local bad
  bad=$(jq -r '.d[] | select(.effect == "already guarded") | [.n, .reason] | map(tostring | gsub("[[:space:]]+"; " ")) | join("\t")' "$1.judge.said" | guardless "$1") || return 1
  [ "$bad" != '[]' ] || return 0
  jq -c --argjson b "$bad" --arg w "$GUARDLESS" '.d |= map(if .n | IN($b[]) then .effect = "harm" | .reason += $w | del(.heals, .round1) else . end) | '"$HEALSEVERY" "$1.judge.said" > "$1.judge.said.new" \
    && mv -f "$1.judge.said.new" "$1.judge.said"
}
# Each finding of the judge's decisions (<the decisions file>, judged()) marked heals is written to the list of its kind
# (healsadd(), lib/followups.sh), with the heal the judge named for it, as a finding of <card> and <issue> in the area of the file it names, else <area>. One whose entry cannot be written loses
# its mark and its kind, so it stays a finding with no kind (fixed or filed as harm is) and is not lost. Each one written is noted with the tree this review read (healstree(), lib/donewhen.sh). Fails only when a file cannot be written.
healsput() { # <card> <issue> <area> <the decisions file> <worktree>
  local n e why f h keep=() # heal is the last field: read drops an empty one, so before the finding it would take its place
  while IFS=$'\t' read -r n e why f h; do
    if healsadd "$1" "$2" "$3" "$why" "$f" review "$e" "$h" >/dev/null; then healstree "$5" "$f" || return 1; else keep+=("$n"); echo "conveyor: card $1: a $e finding could not be written to its list, so it stays a finding: ${f:0:200}" >&2; fi
  done < <(jq -r '.d[] | select(.heals) | [.n, .effect, .reason, .finding, (.heal | strings // "")] | map(tostring | gsub("[[:space:]]+"; " ")) | join("\t")' "$4")
  [ ${#keep[@]} = 0 ] || { jq -c '($ARGS.positional | map(tonumber)) as $k | .d |= map(if .n | IN($k[]) then del(.heals, .effect) else . end) | '"$HEALSEVERY" "$4" --args "${keep[@]}" > "$4.new" && mv -f "$4.new" "$4"; }
}
# Each finding of the judge's decisions (<the decisions file>) that goes to no list but is accepted, or found outside the
# change (harm, as one seen in real logs is), and that an entry of the self-heals list names too, is
# seen again on <card> of <issue>: the entry's days to expire start over (healsseen(), lib/followups.sh). Fails when the
# decisions or the list cannot be read or written.
healsseenput() { # <card> <issue> <the decisions file>
  local s fs=()
  s=$(jq -r '.d[] | select((.accept or .outside) and (.heals | not)) | .finding | gsub("[[:space:]]+"; " ")' "$3") || return 1
  [ -z "$s" ] || { mapfile -t fs <<<"$s"; healsseen "$1" "$2" "${fs[@]}"; }
}
# On a card that is no follow-up, the judge's parser (judged()) marks heals each accepted finding of a review whose
# accepted findings are each of a kind kept off the belt (LISTKINDS), and marks the decisions every. When one of them
# becomes harm (guardsaid()) or loses its kind (its list entry could not be written: healsput()), the review gives a fix
# round, and that round fixes its accepted findings as before: none keeps its mark, and healsunput() (judged()) takes
# off its list any entry this round wrote.
HEALSEVERY='if .every and any(.d[]; .accept and (.heals | not)) then .d |= map(if .accept then del(.heals) else . end) | del(.every) else . end'
# The entries an earlier review of <card> wrote to the self-heals list or the docs list (from: review) for the findings
# of the judge's decisions (<the decisions file>) that this round does not send to that list; with all, for each of its
# findings (its review stands as the reviewer wrote it). The last ruling of a finding stands, as in
# <worktree>.outside: one the judge now rules harm, gives no kind, finds in the change, declines or sends to the other
# list leaves the list, so it is never on two lists, or both on one and fixed or filed. An entry a batch card holds
# stays; one that was taken back from the dropped record goes back to it. Fails when a list cannot be written again.
healsunput() { # <card> <the decisions file> [all]
  local gone f d; d=$(cat "$2") || return 1 # read once, for both lists: a pipe (healsnone()) gives nothing to a second read
  for f in "$SELFHEALS" "$DOCSDRIFT"; do
    grep -qF "\"card\":$(jq -cn --arg c "$1" '$c')," "$f" 2>/dev/null || continue
    gone=$(jq -c --arg all "${3:-}" --arg docs "$([ "$f" = "$DOCSDRIFT" ] && echo 1)" "$HEALSONE"'[.d[]
      | select($all != "" or (.heals | not) or ((.effect == "docs drift") != ($docs != ""))) | .finding | one]' 2>/dev/null <<<"$d") && [ -n "$gone" ] || return 1
    [ "$gone" != '[]' ] || continue
    ( flock 9 || exit 1
      # An entry a review took back from the dropped record (healsagain(), lib/healslist.sh) goes back to it as it
      # expired, as healsdrop() (lib/heals.sh) does, written before the list is: a failure between the two leaves it
      # in both, never in neither.
      [ "$f" != "$SELFHEALS" ] || jq -c --arg c "$1" --argjson g "$gone" "$HEALSBACK"'select(type == "object" and .card == $c and .from == "review" and .batched == null
        and (.finding | IN($g[])) and .expired != null) | healsback' "$f" >> "$HEALSDROPPED" || exit 1
      jq -c --arg c "$1" --argjson g "$gone" 'select(type != "object" or .card != $c or .from != "review" or .batched != null or (.finding | IN($g[]) | not))' "$f" > "$f.new" \
        && mv -f "$f.new" "$f" || { rm -f "$f.new"; exit 1; } ) 9>>"$f.lock" || return 1
  done
}
# The review of <worktree> stands as the reviewer wrote it (no judge, or a judge that failed: judged()), so no earlier
# round's ruling of its findings holds: each finding's kind leaves <worktree>.effects (with none, followups() files it
# as harm) and its entry leaves its list (healsunput()). A GO with no finding line of the whole change (REVIEWWHOLE=yes,
# which cardreview() sets, lib/card.sh) read each file the code changed since the review that listed an entry, so it
# takes off the entries whose own place (the first file:line they cite) is in those files, as one whose fix added the
# missing line beside the cited one; an entry whose own file the change left as it was stays, as that GO did not read it. A GO of the fix alone, or of a port's difference,
# has not read the rest: it takes off only the entries whose line the code changed since that review removed. Both
# are fixedheals() (lib/donewhen.sh). Fails when either cannot be written again.
healsnone() { # <card> <worktree>
  local fs; fs=$(leftovers "$2.review" | jq -Rcs 'split("\n") | map(select(. != ""))') || return 1
  [ "$fs" != '[]' ] || [ "$(verdict "$2.review")" != GO ] || fs=$(fixedheals "$1" "$2" "$([ "${REVIEWWHOLE:-}" != yes ] || echo file)") || return 1
  [ "$fs" != '[]' ] || return 0
  [ ! -s "$2.effects" ] || { jq -c --argjson f "$fs" 'select(.finding | IN($f[]) | not)' "$2.effects" > "$2.effects.new" && mv -f "$2.effects.new" "$2.effects"; } || return 1
  healsunput "$1" <(jq -cn --argjson f "$fs" '{d: ($f | map({finding: .}))}') all
}
# Each finding of <worktree>.review when it stands with no judge (`control judge off`, or a failed judge) that an entry
# of the self-heals list names is seen again on <card> of <issue>, resetting its expiry date (healsseen(), lib/healslist.sh).
healsseenreview() { # <card> <issue> <worktree>
  local s items=()
  { [ -s "$SELFHEALS" ] || [ -s "$HEALSDROPPED" ]; } && [ "$(verdict "$3.review")" != none ] || return 0
  s=$(leftovers "$3.review" | jq -rR 'gsub("[[:space:]]+"; " ") | select(. != "")') || return 1
  [ -z "$s" ] || { mapfile -t items <<<"$s"; healsseen "$1" "$2" "${items[@]}"; }
}
healsstood() { # <card> <issue> <worktree>: judged()'s stand-as-written cleanup and sighting
  healsnone "$1" "$3" || echo "conveyor: cannot take the kinds an earlier judge gave the findings of $1 away" >&2
  healsseenreview "$1" "$2" "$3" || echo "conveyor: cannot tell the self-heals list which of the findings of $1 were seen again" >&2
}
# Whether the light judge (judgelight(), lib/control.sh) may judge the review beside <worktree>: none of its findings
# is at P0 (a finding's level as counts() reads it, lib/donewhen.sh: its first [P0] to [P3] mark, P1 with none), and its staged
# change touches no pipeline file (the pack's pipelineFiles, or a file under one: onpipeline(), lib/followups.sh).
# Fails in every other case, and when the findings, the change or the pack cannot be read: the judge then stands.
lightok() { # <worktree>
  local pipe names f x
  f=$(leftovers "$1.review") && counts <(printf '%s\n' "$f") | jq -e '.P0 == 0' >/dev/null || return 1
  names=$(git -C "$1" diff --cached --no-renames --name-only) && packget pipelineFiles pipe || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue; x=$(onpipeline "$f" <<<"$pipe") && [ -z "$x" ] || return 1
  done <<<"$names"
}
# The findings already declined on this issue's cards (`ask declined`: the list is never read whole), the last 50, each with its
# decline's kind (none on a line that has no kind): one raised again with nothing new is declined again only after a kind JUDGE allows.
judgeprevious() { # <card> <issue>
  stdb ask declined "$1" "$2" "$REPO" 2>/dev/null | jq -rR 'fromjson? | objects
    | "- \(.finding) (declined: \(.why)) [kind: \(.kind // "none")]"' 2>/dev/null | awk '!seen[$0]++' | tail -n 50
}
# Rules shared by direct list entries and the sweep of all accepted findings.
JUDGELIMITS='def level: .finding | capture("\\[(?<p>P[0-3])\\]").p // "P1";
def listable: (level | IN("P2", "P3")) and ($r1 != "" or .place == "inside");
def decline: capture("^(?<k>[^:]+):[[:space:]]*[^[:space:]]").k | ascii_downcase;
def refused($d; $e):
  level as $p
  | if $d.d == "DECLINE" then
      ($d.r | decline // "") as $kind
      | (($kind | IN("claim wrong", "cannot happen", "fixed", "not this change"))
         or ($kind == "other" and ($p | IN("P2", "P3")))
         or ($kind == "rare case" and ($p | IN($rare[]))) | not)
    else $d.d == "OUTSIDE" and ($e | IN($k[])) and (listable | not) end;'
# Rewrites <worktree>.review from <source> with each ruled line marked DECLINED, OUTSIDE or SELFHEALS, and VERDICT GO if none remain.
judgerewrite() { # <worktree> <source review> <decisions file>
  jq -rRn --slurpfile d "$3" '($d[0].d | map(select((.accept | not) or .heals))) as $no | ($d[0].d | all((.accept | not) or .heals)) as $go
    | inputs | . as $l | gsub("^[[:space:]]+|[[:space:]]+$"; "") as $s | ([$no[] | select(.finding == $s)] | first) as $x
    | if $x then "\(if $x.heals then "SELFHEALS" elif $x.outside then "OUTSIDE" else "DECLINED" end): \($s) (judge: \(if $x.heals then "\($x.effect): " else "" end)\($x.reason))"
      elif $go and startswith("VERDICT:") then "VERDICT: GO" else $l end' "$2" > "$1.review.new" \
    && mv -f "$1.review.new" "$1.review"
}
# Applies judged()'s side effects after healsput() from <worktree>.judge.said (healsunput, healsseenput, declined, .outside, .effects).
judgeeffects() { # <card> <issue> <worktree>
  local wt=$3
  # A finding this round does not send to a list leaves it, as an earlier round put it there (healsunput()).
  healsunput "$1" "$wt.judge.said" || echo "conveyor: cannot take the findings of $1 that the judge no longer sorts for a list off that list" >&2; healsseenput "$1" "$2" "$wt.judge.said" || echo "conveyor: cannot tell the self-heals list which of the findings of $1 were seen again" >&2
  # The declined findings go to the declined list (declined()) in one write, each with its kind when its reason starts with one.
  jq -r '.d[] | select((.accept or .outside) | not) | [.reason, .finding, .kind // ""] | map(gsub("[[:space:]]+"; " ")) | join("\t")' "$wt.judge.said" \
    | declined "$1" "$2" judge - || echo "conveyor: cannot write the declined findings of $1 to the declined list" >&2
  # Each outside finding goes to <worktree>.outside, {finding, reason, effect} a line, once a finding: the card files them when it lands.
  # This round's ruling of a finding replaces an earlier round's: one this round sends to the list, or finds in the
  # change, leaves the file, so it is never both on the list and filed (tofile(), lib/followups.sh). One a batch card
  # holds already (an entry of this card with batched, healsbatch(), lib/heals.sh) leaves it too: the batch card fixes
  # it, so a later harm ruling files no second card for it.
  { [ ! -s "$wt.outside" ] && ! jq -e 'any(.d[]; .outside and (.heals | not))' "$wt.judge.said" >/dev/null 2>&1; } \
    || { { cat "$wt.outside" 2>/dev/null; jq -c --arg c "$1" --slurpfile b <(cat "$SELFHEALS" "$DOCSDRIFT" 2>/dev/null | jq -c 'objects | select(.batched != null) | {card, finding}' 2>/dev/null || :) \
        "$HEALSONE"'.d[] | {finding, reason, keep: (.outside and (.heals | not) and ({card: $c, finding: (.finding | one)} | IN($b[]) | not))} + if .effect then {effect} else {} end' "$wt.judge.said"; } \
      | jq -cs 'reduce .[] as $x ({}; .[$x.finding] = $x) | .[] | select(.keep != false) | del(.keep)' > "$wt.outside.new" && mv -f "$wt.outside.new" "$wt.outside"; } \
    || echo "conveyor: cannot write the findings of $1 that the judge found outside its change to $wt.outside" >&2
  # Each accepted finding's effect, the last ruling of a finding kept, for followups(); each self-heals one for the list, to the list.
  # A later ruling with no kind (or no longer accepted) removes the earlier one's effect: with no kind it is harm.
  { [ ! -s "$wt.effects" ] && ! jq -e 'any(.d[]; .accept and .effect and (.heals | not))' "$wt.judge.said" >/dev/null 2>&1; } \
    || { { cat "$wt.effects" 2>/dev/null; jq -c '.d[] | {finding, effect: (if .accept and (.heals | not) then .effect else null end), reason} + (if .heal then {heal} else {} end) + (if .round1 then {round1} else {} end)' "$wt.judge.said"; } \
      | jq -cs 'reduce .[] as $x ({}; .[$x.finding] = $x) | .[] | select(.effect)' > "$wt.effects.new" && mv -f "$wt.effects.new" "$wt.effects"; } \
    || echo "conveyor: cannot write the kinds of the findings of $1 to $wt.effects; a finding with no kind is filed as harm" >&2
}
judgeinfo() { # <base json> <decisions file> <raw file>
  jq -c --slurpfile d "$2" --rawfile r "$3" '$d[0] as $s | $s.d as $d | . + {accepted: ($d | map(select(.accept and (.heals | not)) | del(.accept, .outside, .undecided))), declined: ($d | map(select((.accept or .outside) | not) | del(.accept, .outside))),
    outside: ($d | map(select(.outside and (.heals | not)) | del(.accept, .outside)))} + (($d | map(select(.heals) | del(.accept, .heals))) as $h | if $h == [] then {} else {selfheals: $h} end)
    + (if $s.whole then {} else {failed: "the answer of the judge does not hold exactly one line for each finding and no other, each accepted one with its reason and cost", decided: ($d | map(select(.undecided | not)) | length), raw: ($r | .[-2000:])} end)' <<<"$1"
}
# Commits side effects deferred by judged() under JUDGEHOLD=1 (<worktree>.judge.hold, keeping REVIEWWHOLE) when freshreview() keeps attempt 1.
judgecommit() { # <card> <issue> <worktree> <fields json>
  local wt=$3 out=$4 area whole j
  [ -e "$wt.judge.hold" ] || { printf '%s\n' "$out"; return 0; }
  whole=$(jq -r '.whole // ""' "$wt.judge.hold" 2>/dev/null) || whole=''
  if [ "$(jq -r '.stood // false' "$wt.judge.hold" 2>/dev/null)" = true ]; then
    REVIEWWHOLE=$whole healsstood "$1" "$2" "$wt"
  else
    area=$(jq -r '.area // ""' "$wt.judge.hold" 2>/dev/null) || area=''
    cp "$wt.judge.said" "$wt.judge.said.pre" 2>/dev/null || :
    if ! healsput "$1" "$2" "$area" "$wt.judge.said" "$wt"; then
      [ ! -f "$wt.review.pre" ] || mv -f "$wt.review.pre" "$wt.review"
      REVIEWWHOLE=$whole healsstood "$1" "$2" "$wt"
      j=$(jq -cn '{failed: "the findings for the self-heals list could not be sorted from the answer of the judge"}')
      out=$(jq -ce --argjson j "$j" '.judge = ((.judge | {before, read, judgedAt, back} | del(.[] | nulls)) + $j)' <<<"$out" 2>/dev/null) || out=$4
    else
      if ! cmp -s "$wt.judge.said.pre" "$wt.judge.said"; then
        [ ! -f "$wt.review.pre" ] || ! judgerewrite "$wt" "$wt.review.pre" "$wt.judge.said" || minor "$wt"
        j=$(judgeinfo "$(jq -c '.judge | del(.accepted, .declined, .outside, .selfheals, .failed, .decided, .raw)' <<<"$out")" "$wt.judge.said" "$wt.judge.raw") \
          && out=$(jq -ce --argjson j "$j" '.judge = $j' <<<"$out" 2>/dev/null) || out=$4
      fi
      judgeeffects "$1" "$2" "$wt"
    fi
  fi
  rm -f "$wt.judge.hold" "$wt.judge.said" "$wt.judge.said.pre" "$wt.review.pre" "$wt.judge.raw" "$wt.review.new" "$wt.outside.new" "$wt.effects.new" "$wt.judge.said.new"
  printf '%s\n' "$out"
}
# The review beside the worktree, judged: prints the review's fields, with judge (above) when the judge was asked.
# The judge is the light one (judgelight()) when the record sets one the pack allows and lightok() holds, else the
# judge seat (judgeseat()). With JUDGEHOLD=1, side effects wait in <worktree>.judge.hold for judgecommit().
judged() { # <card> <issue> <worktree> <brief> <the review's fields> [<the issue json> [<the tree before the last fix round> [<the ruling trees>]]]
  local wt=$3 ja before outside readat j why f back fu area r1 light stood='' je='' jr rare
  ja=$(judgeon) && [ "$(verdict "$wt.review")" != none ] && grep -Evq "$NOTFINDING" "$wt.review" \
    || { if [ -n "${JUDGEHOLD:-}" ]; then jq -cn --arg w "${REVIEWWHOLE:-}" '{stood: true, whole: $w}' > "$wt.judge.hold"; else healsstood "$1" "$2" "$wt"; fi; printf '%s\n' "$5"; return 0; }
  # fu: the card is a review follow-up (its issue's "Follow-up depth: N", N 1 or more); area: its issue's area label,
  # which its self-heals list entries keep; r1: this is a later review of the card, not its first (an earlier review line of the card with a verdict). With unreadable records, keep the first review protections.
  fu=$(jq -r '[.body // "" | match("(?:^|\n)Follow-up depth: ([0-9]{1,3})[ \t\r]*(?=\n|$)") | .captures[0].string | tonumber][0] // 0 | if . > 0 then "1" else "" end' <<<"${6:-null}" 2>/dev/null) || fu=''
  area=$(jq -r --arg p "$AREA" '.labels // [] | map(.name | select(startswith($p))) | .[0] // empty' <<<"${6:-null}" 2>/dev/null) || area=''; r1=$(stdb ask card "$1" 2>/dev/null | jq -rn --arg c "$1" '[inputs | objects | select(.card == $c and .step == "review" and (.result | IN("GO", "NO-GO")))] | if length > 0 then "1" else "" end' 2>/dev/null) || r1=''
  rare=$(judgerare)
  readat=$(clock); before=$(judgeprevious "$1" "$2")
  back=$(fixedbefore "$wt"); [ -z "$back" ] || back+=$'\n\n'; outside=$(outsideruled "$1" "$2"); [ -z "$outside" ] || outside+=$'\n\n'
  if ! { judgemarks "$wt" "$ja" > "$wt.judge.marks" && jq -e 'length > 0' "$wt.judge.marks" > /dev/null; } 2>/dev/null; then
    j=$(jq -cn '{failed: "the findings could not be read for the judge"}'); stood=1
  elif [ -z "$before" ] || before="# Findings already declined on the cards of this issue"$'\n'"$before"$'\n\n'
    ! { light=$(judgelight) && lightok "$wt" || light=''
      j=$(fs=$(judgefindings "$wt" "${7:-}" "${8:-}"); JUDGEINLINE=$(judgeinlined "$fs") CALLSEAT=${light:-${CALLSEAT:-}} judgecall "$wt" "$(judgeprompt "$rare")" "$4"$'\n\n'"$back$before$outside$fs"); jr=$?; je=$(clock); [ "$jr" = 0 ]; }; then stood=1
  # What it said of each finding: its last decision line, an accepted one with its reason and cost,
  # else the finding is accepted. Another line that starts with its number (a
  # summary such as `F1 is a real problem`) does not cancel its last decision line. A line for no finding of the
  # review is dropped. A line's bullet or list number (`- `, `1. `, `1) `) is not read. None read at all fails the answer. An always-accepted kind beats a decline and an OUTSIDE.
  # An ACCEPT or OUTSIDE reason's leading kind (`harm:`, `self-heals:`, `cleanup:`, `already guarded:` or `docs drift:`)
  # is its effect, taken off the reason (HARMRULE); heals marks the ones that go to a list (above, and HEALSEVERY). After `self-heals:`, a word of healways() and a colon is its heal, taken off too (any other word stays in the reason).
  elif ! jq -cn --slurpfile m "$wt.judge.marks" --rawfile a "$wt.judge" --argjson rare "$rare" --arg seen "$SEENRX" --arg fu "$fu" --arg r1 "$r1" --argjson k "$LISTKINDS" --argjson hw "$(healways || echo '[]')" "$JUDGELIMITS"'def rx: "^F(?<n>[0-9]+) (?<d>ACCEPT|DECLINE|OUTSIDE):[[:space:]]*(?<r>.*[^[:space:]].*)$";
      ($a | split("\n") | map(gsub("^([[:space:]`*-]|[0-9]+[.)])+|[[:space:]`*]+$"; "") | select(test("^F[0-9]+")))) as $said
      | ($said | map(capture(rx))) as $all
      | ($m[0] | map(. as $x | [$all[] | select((.n | tonumber) == $x.n)] as $d
        | ((if ($d | length) > 0 then $d[-1] as $d
          | ($d.r | capture("^(?<r>.*?)[[:space:].;|,-]*Cost to every card:[[:space:]]*(?<c>.*[^[:space:]].*)$") // {r: $d.r, c: null}) as $rc
          | (if $d.d == "ACCEPT" then $rc.r elif $d.d == "OUTSIDE" then $d.r else "" end
            | capture("^(?<e>harm|self-heals|cleanup|already[ -]guarded|docs[ -]drift)[[:space:]]*:[[:space:]]*(?<r>.*[^[:space:]].*)$"; "i") // null
            | if . == null then null else .e |= (ascii_downcase | sub("^already-"; "already ") | sub("^docs-"; "docs ")) end
            | if . != null and .e == "self-heals" then ((.r | capture("^(?<h>[A-Za-z]+)[[:space:]]*:[[:space:]]*(?<r>.*[^[:space:]].*)$")) // null) as $hr | if $hr != null and ($hr.h | ascii_downcase | IN($hw[])) then .h = ($hr.h | ascii_downcase) | .r = $hr.r else . end else . end) as $ek
          | ($ek != null and $ek.e != "harm" and ($x.finding | test($seen; "i"))) as $seenit
          | ($ek != null and $ek.e != "harm" and $x.kind != null) as $always
          | (if $ek == null then null elif $seenit or $always then "harm" else $ek.e end) as $e
          | (if $ek == null then null elif $seenit then $ek.r + " (its Proof says it was seen in real logs or records, so it is harm)"
             elif $always then $ek.r + " (it is a \($x.kind) finding, a kind the project always accepts, so it is harm)" else $ek.r end) as $er
          | if ($d.d == "ACCEPT" or $x.kind != null) and ($rc.c == null or $rc.r == "") then null
            else {n: $x.n, finding: $x.finding, place: $x.place}
              + (if $x.kind == null and ($x | refused($d; $e)) then {accept: true, reason: "ruling not allowed at \($x | level) here: \($d.r)", cost: null}
                 elif $d.d == "ACCEPT" then {accept: true, reason: ($er // $rc.r), cost: $rc.c}
                 elif $x.kind != null then {accept: true, reason: "always accepted: a \($x.kind) finding (the judge \(if $d.d == "OUTSIDE" then "found it outside the change" else "declined it" end): \($rc.r))", cost: $rc.c}
                 elif $d.d == "OUTSIDE" then {accept: false, outside: true, reason: ($er // $d.r)}
                 else {accept: false, outside: false, reason: $d.r} + (if $x.finding | test("^[[:space:]]*(\\[[^\\]]*\\][[:space:]]*)*LIMIT CONFLICT:") then {kind: "claim wrong"} else (($d.r | decline | {kind: .}) // {}) end) end)
              + (if $e == null then {} else {effect: $e} end) + (if $e == "self-heals" and $ek.h != null then {heal: $ek.h} else {} end)
              + (if $e != null and $e != "harm" and $x.kind == null and ($x | listable) and ($d.d == "OUTSIDE" or $fu != "") then {heals: true} else {} end) + (if $d.d == "ACCEPT" and $x.kind == null and $x.place == "inside" and ($e | IN($k[])) and $fu == "" and $r1 == "" then {round1: true} else {} end) end
          else null end)
          // {n: $x.n, finding: $x.finding, place: $x.place, accept: true, undecided: true, reason: "the judge gave no line for this finding that could be read", cost: null}))) as $s
      | ($fu == "" and any($s[]; .accept) and all($s[] | select(.accept); listable and (.effect | IN($k[]))) and (any($s[]; .round1) | not)) as $every
      | if all($s[]; .undecided) then error("none") else {whole: (all($s[]; .undecided | not) and ($all | length) == ($said | length) and ($all | unique_by(.n | tonumber) | length) == ($s | length)),
        d: (if $every then $s | map(if .accept then .heals = true else . end) else $s end)} + (if $every then {every: true} else {} end) end' > "$wt.judge.said" 2>/dev/null; then
    j=$(jq -c --rawfile r "$wt.judge" '. + {failed: "the answer of the judge holds no decision line that could be read", decided: 0, raw: ($r | .[-2000:])}' <<<"$j"); stood=1
  elif [ -n "${JUDGEHOLD:-}" ]; then
    if ! guardsaid "$wt" || ! cp "$wt.review" "$wt.review.pre" 2>/dev/null; then
      j=$(jq -cn '{failed: "the findings for the self-heals list could not be sorted from the answer of the judge"}'); stood=1
    elif ! judgerewrite "$wt" "$wt.review" "$wt.judge.said"; then
      j=$(jq -c '. + {failed: "the review could not be written again with what the judge declined"}' <<<"$j"); stood=1
    else
      j=$(judgeinfo "$j" "$wt.judge.said" "$wt.judge")
      cp "$wt.judge" "$wt.judge.raw" 2>/dev/null || : > "$wt.judge.raw"
      jq -cn --arg a "$area" --arg w "${REVIEWWHOLE:-}" '{area: $a, whole: $w}' > "$wt.judge.hold"
    fi
  elif ! guardsaid "$wt" || ! healsput "$1" "$2" "$area" "$wt.judge.said" "$wt"; then
    # The review stands as the reviewer wrote it, each finding a finding: none stays on the list (healsnone(), below).
    j=$(jq -cn '{failed: "the findings for the self-heals list could not be sorted from the answer of the judge"}'); stood=1
  elif ! judgerewrite "$wt" "$wt.review" "$wt.judge.said"; then
    j=$(jq -c '. + {failed: "the review could not be written again with what the judge declined"}' <<<"$j"); stood=1
  else
    judgeeffects "$1" "$2" "$wt"
    j=$(judgeinfo "$j" "$wt.judge.said" "$wt.judge")
  fi
  if [ -n "$stood" ]; then
    if [ -n "${JUDGEHOLD:-}" ]; then jq -cn --arg w "${REVIEWWHOLE:-}" '{stood: true, whole: $w}' > "$wt.judge.hold"; else healsstood "$1" "$2" "$wt"; fi
  fi
  if [ -n "${JUDGEHOLD:-}" ] && [ -e "$wt.judge.hold" ] && [ -z "$stood" ]; then
    rm -f "$wt.judge" "$wt.judge.marks" "$wt.judge.events" "$wt.judge.err" "$wt.review.new" "$wt.outside.new" "$wt.effects.new" "$wt.judge.said.new"
  else
    rm -f "$wt.judge" "$wt.judge.marks" "$wt.judge.said" "$wt.judge.events" "$wt.judge.err" "$wt.review.new" "$wt.outside.new" "$wt.effects.new" "$wt.judge.said.new" "$wt.review.pre" "$wt.judge.raw"
  fi
  # The judge's line keeps the findings of the last fix round it was given (back: fixedbefore()'s lines, with their
  # E<n> ids), which the judge replay (lib/replay.sh) gives its judge in turn: the rounds file is not kept with the records.
  # It keeps the declined lines it was given (before, [] for none) and when it read them (read, before seatwait()): a
  # decline made or replaced while the judge waited for its CLI is newer than the list it read, and replay leaves it out. And judgedAt (je), when its call ended, before the lists' writes wait for their locks: the Board's judge bar ends there.
  jq -ce --slurpfile j <(printf '%s' "${j:-null}") --arg b "$back" --arg d "$before" --arg rd "$readat" --arg je "$je" '. + {judge: ($j[0] | '"$JUDGEREFUSED"' | if . == null then . else . + {before: ($d | split("\n") | map(select(startswith("- ")))), read: $rd} + (if $je == "" then {} else {judgedAt: $je} end) end
    | if $b == "" or . == null then . else . + {back: ($b | split("\n") | map(select(startswith("- "))))} end)}' <<<"$5" 2>/dev/null || printf '%s\n' "$5"
}
# The P3 findings the review still holds after the judge (judged()) are handled by the control record's rule P3 (the
# Rules tab). On, the default, each is a finding as a P2 is: it makes a NO-GO (one whose findings are all P2 or P3 gets no fix round, unless the card is at the follow-up depth cap, is under its reviewsmin reviews, has minorstop off or has a harm P2 while its build session is warm and has not had that warm round yet (afterreview()), and the review is not its last: card.sh loopstop() new-p2, after max-reviews) and, still open
# after the last review, is filed as a follow-up of the pack's P3 priority, or of none (followups()). Off, each becomes a line
# `MINOR: <finding>` of the review: listed on the card's review line and counted there (donewhen.sh counts()), but no finding
# (NOTFINDING): no fix round and no follow-up, and a review left with no finding is a GO. A finding's level is the
# first [P<n>] it names, as donewhen.sh counts() reads it. A review with no verdict is left as it is.
minor() { # <worktree>
  [ "$(ctl 2>/dev/null | jq -r '.rules.P3' 2>/dev/null)" = false ] && [ "$(verdict "$1.review")" != none ] || return 0
  jq -rRn --arg nf "$NOTFINDING" 'def p3: (test($nf) | not) and (capture("\\[(?<p>P[0-3])\\]").p // "P1") == "P3";
    [inputs] as $l | ($l | any(p3) and all(p3 or test($nf))) as $go
    | $l[] | if p3 then "MINOR: " + sub("^[[:space:]]+"; "") elif $go and startswith("VERDICT:") then "VERDICT: GO" else . end' "$1.review" > "$1.review.new" \
    && mv -f "$1.review.new" "$1.review" || { rm -f "$1.review.new"; echo "conveyor: the P3 findings of $1 could not be listed as minor; they count as findings" >&2; }
}
