#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the split path of splitcheck() (lib/slices.sh) stopped after each of its writes in turn, and the next
# card of the issue. The writes, in order: the start line that holds the plan (began ... file), each slice filed
# (splitfile()), the slices placed in the order and holds (splitplace()), the split line, the hold of the umbrella
# (control hold) and its sub-issues (attachparts()). What must stay true after any stop: each Done-when item of the
# parent is covered by exactly one open slice, or the parent is built whole with every slice withdrawn; never an item
# covered twice, or not at all. The other writer is the next loop: revive() (lib/run.sh) takes up the stopped card,
# and the next card of the issue runs its splitcheck(); a parent held as an umbrella is not picked, so no next card
# runs. Each stop point runs with the rule Split large issues set to On, to Shadow and to Off, and with the issue edited,
# between the two cards (the first card's rule is On: under Shadow or Off it writes none of the split path). The
# fixtures (slices, big, SPLIT2, judged) are slices.test.sh's, and killatfile splitresume.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"

# Run in card c6's process: it notes its pid, and crashkill() kills, as a restart would, the card's process and each
# subshell from the caller up to it, so no part of the card (a withdrawal after a failed call, say) runs on. The card
# goes first and the caller's own subshell last: a kill that signalled itself first ended before it reached the card.
CRASHKILL='echo "$BASHPID" > "$STUB/cardpid"; crashkill() { local c p=$BASHPID k=(); c=$(cat "$STUB/cardpid")
  while [ "${p:-1}" -gt 1 ] && [ "$p" != "$c" ]; do k+=("$p"); p=$(ps -o ppid= -p "$p" | tr -d " "); done
  [ "$p" = "$c" ] || { echo "crashkill: card $c is not an ancestor of $BASHPID" >&2; exit 1; }; kill -9 "$c" "${k[@]:1}" "$BASHPID"; }; '
# Each stop point: the wrapper that stops card c6 there, and what is written when it stops (the slices filed, the
# split lines, whether #7 is held). slice1 is killatfile's: c6 is killed as gh files slice 2.
declare -A CRASHAT=(
  [plan]='eval "c6_$(declare -f began)"; began() { c6_began "$@" || return; [ "$3" != file ] || crashkill; }'
  [slice1]=':'
  [slice2]='eval "c6_$(declare -f locked)"; locked() { [ "$1" != splitplace ] || crashkill; c6_locked "$@"; }'
  [line]='eval "c6_$(declare -f record)"; record() { [ "$3" != split ] || crashkill; c6_record "$@"; }'
  [split]='eval "c6_$(declare -f locked)"; locked() { [ "$1 $2" != "control hold" ] || crashkill; c6_locked "$@"; }'
  [hold]='eval "c6_$(declare -f locked)"; locked() { c6_locked "$@" || return; [ "$1 $2" != "control hold" ] || crashkill; }'
  [attach]='eval "c6_$(declare -f attachparts)"; attachparts() { c6_attachparts "$@"; crashkill; }'
)
declare -A CRASHWROTE=([plan]='0 0 false' [slice1]='1 0 false' [slice2]='2 0 false' [line]='2 0 false' [split]='2 1 false' [hold]='2 1 true' [attach]='2 1 true')
# #7 edited: D1 and D3 swapped and a fourth item added; the judge splits the new text into two slices of two items.
CRASHBODY='Change src/app.sh.\n\nDone when:\n- third\n- second\n- first\n- fourth'
CRASHSPLIT='{"verdict":"split","why":"two parts","slices":[{"title":"part one","doneWhen":["one done"],"covers":[1,2]},{"title":"part two","doneWhen":["two done"],"covers":[3,4],"dependsOn":[1]}]}'

# The open slices of #7 (filed, not closed) with each Done-when item they cover, as their bodies name it:
# [{d, t: the item's text, n: the slice}], by item.
crashcovers() {
  [ -s "$STUB/filed" ] || { echo '[]'; return; } # none filed (a stop at the plan)
  jq -sc --rawfile cl <(cat "$STUB/closed" 2>/dev/null) '($cl | split("\n")) as $cl
    | [.[] | select((.number | tostring | IN($cl[])) | not) | select(.body | startswith("Follow-up of #7: slice")) | .number as $n
       | .body | capture("## The Done-when items of #7 this slice covers\n(?<c>[^\n]+(\n- D[0-9]+: [^\n]*)*)").c | split("\n")[]
       | capture("^- D(?<d>[0-9]+): (?<t>.*)$") | {d: (.d | tonumber), t, n: $n}] | sort_by(.d)' "$STUB/filed" 2>/dev/null || echo '[]'
}

# Card c6 splits #7 (rule On) and is stopped at <point>; <between> sets the rule (on, shadow, off) or edits #7 (edit);
# the next loop takes c6 up (revive()), and the next card of #7, c7-7, runs its split check unless #7 is held. Then the
# invariant: c7-7 goes on to build #7 whole (0) with no open slice of #7, or each Done-when item of #7, as the split
# that holds it saw them, is covered by exactly one open slice and #7 is held as their umbrella.
crashcase() { # <point> <between: on, shadow, off or edit>
  local p=$1 m=$2 w items='["first","second","third"]' cov ok
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  [ "$p" != slice1 ] || killatfile 1
  fx_in "$CRASHKILL${CRASHAT[$p]}"'; splitcheck c6 7'
  w="$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d ' ') $(st 'select(.step == "split")' | jq -s length) $(jq -c '.held // [] | index(7) != null' "$ST/control.json")"
  [ "$RC" = 137 ] && [ "$w" = "${CRASHWROTE[$p]}" ] || fail "card c6 was not stopped at $p (exit $RC; slices filed, split lines, #7 held: $w, not ${CRASHWROTE[$p]}): $(cat "$T/$CASE/run.out")"
  case $m in
    edit) jq -c --arg b "$(printf '%b' "$CRASHBODY")" 'map(if .number == 7 then .body = $b else . end)' "$STUB/issues.json" > "$STUB/i.new" \
            && mv "$STUB/i.new" "$STUB/issues.json" && printf '%s\n' "$CRASHSPLIT" > "$STUB/answer" || fail "#7 could not be edited" ;;
    *) loop control rules split="$m" > /dev/null || fail "control rules split=$m failed" ;;
  esac
  fx_in 'revive ""'
  grep -qF 'card c6 had an open record and its process was gone' "$T/$CASE/run.out" || fail "revive did not take up card c6, stopped at $p (exit $RC): $(cat "$T/$CASE/run.out")"
  if [ "$(jq -c '.held // [] | index(7) != null' "$ST/control.json")" = true ]; then : # the umbrella: the pick leaves a held issue out
  else
    [ "$m" != edit ] || items='["third","second","first","fourth"]'
    fx_in 'splitcheck c7-7 7'
    [ "$RC" = 0 ] || [ "$RC" = 1 ] || fail "splitcheck c7-7 7 after c6 stopped at $p, $m between, failed (exit $RC): $(cat "$T/$CASE/run.out")"
    if [ "$RC" = 0 ]; then
      [ "$(crashcovers)" = '[]' ] || fail "c7-7, after c6 stopped at $p, $m between, builds #7 whole beside open slices: $(crashcovers) $(cat "$T/$CASE/run.out")"
      return 0
    fi
    [ "$(jq -c '.held // [] | index(7) != null' "$ST/control.json")" = true ] \
      || fail "c7-7, after c6 stopped at $p, $m between, ended with #7 not held as an umbrella: $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fi
  cov=$(crashcovers)
  ok=$(jq -r --argjson it "$items" '(map(.d) == [range(1; ($it | length) + 1)]) and all(.[]; .t == $it[.d - 1])' <<<"$cov")
  [ "$ok" = true ] || fail "after c6 stopped at $p, $m between, the open slices of #7 do not cover each of its items $items exactly once: $cov $(cat "$ST/cards.jsonl")"
}

# Bug caught: a stop at each point left an item of #7 covered by two open slices (a plan not read, so the slices filed
# again), by none (a slice withdrawn and not filed again, or an edited item a resumed plan lacks), or #7 built whole
# beside an open slice. A slice filed before its plan line is on record (the write order changed) fails the slice1 and
# slice2 cases: with no plan, c7-7 asks the judge again and files D1 and D2 twice, or builds #7 whole beside #100101.
t_splitcrashplanon() { crashcase plan on; }
t_splitcrashplanshadow() { crashcase plan shadow; }
t_splitcrashplanoff() { crashcase plan off; }
t_splitcrashplanedit() { crashcase plan edit; }
t_splitcrashslice1on() { crashcase slice1 on; }
t_splitcrashslice1shadow() { crashcase slice1 shadow; }
t_splitcrashslice1off() { crashcase slice1 off; }
t_splitcrashslice1edit() { crashcase slice1 edit; }
t_splitcrashslice2on() { crashcase slice2 on; }
t_splitcrashslice2shadow() { crashcase slice2 shadow; }
t_splitcrashslice2off() { crashcase slice2 off; }
t_splitcrashslice2edit() { crashcase slice2 edit; }
t_splitcrashlineon() { crashcase line on; }
t_splitcrashlineshadow() { crashcase line shadow; }
t_splitcrashlineoff() { crashcase line off; }
t_splitcrashlineedit() { crashcase line edit; }
t_splitcrashspliton() { crashcase split on; }
t_splitcrashsplitshadow() { crashcase split shadow; }
t_splitcrashsplitoff() { crashcase split off; }
t_splitcrashsplitedit() { crashcase split edit; }
t_splitcrashholdon() { crashcase hold on; }
t_splitcrashholdshadow() { crashcase hold shadow; }
t_splitcrashholdoff() { crashcase hold off; }
t_splitcrashholdedit() { crashcase hold edit; }
t_splitcrashattachon() { crashcase attach on; }
t_splitcrashattachshadow() { crashcase attach shadow; }
t_splitcrashattachoff() { crashcase attach off; }
t_splitcrashattachedit() { crashcase attach edit; }
