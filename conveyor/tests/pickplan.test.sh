#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The loop reads external dependencies before it takes the records lock to start the chosen card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards(), ppgh(), ppturn(), ppcount()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branchretry.sh" # brsetup(), brnext()

# Bug it catches: the pick read GitHub under the card records' lock (testpick()'s farstates() and tcparents()), so
# every card's record write waited on GitHub. Here the plan's read of other/repo#5 takes 5 s (the slow GitHub the
# stub stands for; the times scale with the load). A record write of another process, made once that read began,
# must end in under 2 s and before the read ends, and #7's picked line must say the pick held the lock under 2 s.
t_pickplanlock() {
  setup "[$(issue 7 2026-01-01)]"
  local slow two; slow=$(loadlimit 5); two=$(loadlimit 2)
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh "sleep $slow; echo 1 > \"\$STUB/ghdone\"" # sleep: the slow GitHub read itself (D1: a gh that takes 5 s), which the other write must not wait for
  ppturn 's=${EPOCHREALTIME/./}; lockedfor "another writer" append "$(line "c20260101T000000-$CTAG-99" 99 picked ok "{\"title\":\"other\"}")"; e=${EPOCHREALTIME/./}
    echo "write: $(( (e - s) / 1000 )) ms; GitHub read ended: $(cat "$STUB/ghdone" 2>/dev/null || echo 0)"'
  local out ms s; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^turn: 0$' <<<"$out" && [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] || fail "the pick turn did not start #7: $out"
  ms=$(sed -n 's/^write: \([0-9]*\) ms; GitHub read ended: 0$/\1/p' <<<"$out")
  [ -n "$ms" ] && [ "$ms" -lt "$((two * 1000))" ] \
    || fail "the other process's record write waited for the pick's GitHub read ($slow s), or took $two s or more: $out"
  s=$(jq -r 'select(.step == "picked" and .issue == 7) | .lockSec' "$ST/cards.jsonl")
  jq -en --argjson s "${s:-null}" '$s | type == "number" and . < '"$two" >/dev/null \
    || fail "#7's picked line says the pick held the lock ${s:-no} s, not under $two s, with a GitHub read of $slow s: $out"
}

# Bug it catches: the commit took the plan's first issue as it was, so an issue another process picked between the
# plan and the commit was picked twice. Here the other process appends a picked line of #7 during the plan's GitHub
# read: the commit must pass over #7 and pick #8 on the same plan (one GitHub read).
t_pickplanpicked() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "another pick" append "$(line "c20260101T000000-$CTAG-7" 7 picked ok "{\"title\":\"title 7\"}")"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 8 ] && [ "$(ppcount 7)" = 1 ] && [ "$(ppcount 8)" = 1 ] \
    || fail "#7, picked by another process during the plan, was picked again, or #8 was not picked: started $(cat "$T/$CASE/started" 2>&1), picked lines of #7 $(ppcount 7): $out"
  [ "$(cat "$STUB/ghreads")" = 1 ] || fail "the pick planned again for one candidate passed over (GitHub read $(cat "$STUB/ghreads") times): $out"
}

# ppnew <id> <issue of other/repo>: a jq call that adds the entry <id>, which depends on that issue, to the record of
# the cards with no GitHub issue (as `testcard` of another process adds one).
ppnew() { echo 'jq -c ".cards += [{title: \"card '"$1"'\", body: \"Depends on: other/repo#'"$2"'\", time: \"2026-11-01T00:00:09Z\", id: \"'"$1"'\", card: null, label: \"Card\"}]" "'"$ST"'/testactions/cards.json" > "'"$ST"'/testactions/cards.new" && mv "'"$ST"'/testactions/cards.new" "'"$ST"'/testactions/cards.json"'; }

# Bug it catches: the commit read the cards with no GitHub issue again under the records' lock, and asked GitHub there
# what the plan had not asked (or planned again for it). Here the other process adds cG, which depends on other/repo#6,
# during the plan's read of #5: the commit takes the plan's candidates, not cG, so it takes #7 on that one plan. One
# read in all, made while the records' lock was free (each read that finds it held is noted in ghheld).
t_pickplannewcard() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _' '' '' 'flock -n "'"$ST"'/cards.jsonl" true || echo "$*" >> "$STUB/ghheld"'
  ppturn "$(ppnew cG 6)"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ "$(cat "$STUB/ghreads")" = 1 ] && [ ! -e "$STUB/ghheld" ] \
    || fail "with cG added during the plan, the commit did not take #7 from the plan's candidates with no other GitHub read: started $(cat "$T/$CASE/started" 2>&1), GitHub read $(cat "$STUB/ghreads") times, under the lock: $(cat "$STUB/ghheld" 2>&1): $out"
}

# A shut card, picked issue and new hold during the external read must all be excluded.
t_pickplanthree() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact shut cA > /dev/null 2>&1; echo "shut: $?"
    lockedfor "another pick" append "$(line "c20260101T000000-$CTAG-7" 7 picked ok "{\"title\":\"title 7\"}")"; locked control hold 8 > /dev/null; echo "hold: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^shut: 0$' <<<"$out" && grep -q '^hold: 0$' <<<"$out" || fail "the shut of cA or the hold of #8 during the plan failed: $out"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 9 ] && [ "$(ppcount 7)" = 1 ] && [ "$(ppcount 8)" = 0 ] \
    || fail "the new plan did not take #9 alone: started $(cat "$T/$CASE/started" 2>&1), picked lines of #7 $(ppcount 7), of #8 $(ppcount 8): $out"
}

# The choice and GitHub reads must leave the records lock free.
PPWATCH='for f in pickquery tcparents farstates; do eval "$(declare -f "$f" | sed "1s/^$f /ppw_$f /")"
    eval "$f() { local ppwl=free; flock -n \"\$STATE\" true || ppwl=held; echo \"$f \$ppwl\" >> \"\$T/\$CASE/calls\"; ppw_$f \"\$@\"; }"; done'
t_pickplancommit() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh :
  ppturn : "$PPWATCH"
  local out calls; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1); calls=$(cat "$T/$CASE/calls" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] || fail "the pick turn did not start #7: $out"
  grep -qx 'pickquery free' <<<"$calls" && grep -qx 'tcparents free' <<<"$calls" && grep -qx 'farstates free' <<<"$calls" &&
    ! grep -q ' held$' <<<"$calls" || fail "the choice or dependency reads took the lock: $calls"
}

# Bug it catches: the give-backs after the commit (tcback(), which pick() calls under the card records' lock) read the
# review follow-ups' parent issues again under that lock (tcparents(): a closed parent's body asked of GitHub), or
# pick() gave them no plan reading, or the wrong line of pick.tc, so a follow-up whose parent's `Depends on:` line
# names a card shut without landing was held but never blocked. Here pick() runs whole, with the real partshut():
# closed parent #7 names card A, shut. cX (in the plan) and cY (filed by tcadd() after the commit, before the
# give-backs, same parent #7) are blocked on A by #7's line; cZ (parent #8, no such line) is picked, and cP (no
# follow-up, a stale pdeps that names A) is not blocked; no gh call runs in the give-backs. With no plan reading, the
# give-backs say so and block by the record's lines alone: cO, whose own body names A.
t_pickplanbackparents() {
  local a=c20261101T000000-main-0 out y o
  setup "[]"
  jq -cn --arg a "$a" '[{number: 7, body: "Fix it.\n\nDepends on: \($a)\n"}, {number: 8, body: "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: $a, title: "a", body: "Do a.", time: "2026-10-31T00:00:00Z", card: $a, label: "Card"},
    {id: "cX", title: "x", body: "Do x.", time: "2026-11-01T00:00:00Z", card: null, label: "Review follow-up of #7", parent: 7},
    {id: "cZ", title: "z", body: "Do z.", time: "2026-11-03T00:00:00Z", card: null, label: "Review follow-up of #8", parent: 8},
    {id: "cW", title: "w", body: "Do w.", time: "2026-11-05T00:00:00Z", card: null, label: "Review follow-up of #8", parent: 8},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-04T00:00:00Z", card: null, label: "Card", pdeps: "Depends on: \($a)"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue, or the parents' bodies, were not written"
  fx_in 'append "$(line "'"$a"'" 0 picked ok "{\"noIssue\":\"Card\",\"entry\":\"'"$a"'\"}")" && append "$(line "'"$a"'" 0 closed ok "{\"reason\":\"$OWNSHUT\"}")"'
  [ "$RC" = 0 ] || fail "card A's picked and shut lines were not written: $(cat "$T/$CASE/run.out")"
  # stub: a gh that counts each call made in the give-backs (in ghcalls, once inback is there), ahead of the fixture's on the PATH, as the parents' read runs gh under timeout, not a function
  mkdir -p "$T/$CASE/bin" && printf '%s\n' '#!/usr/bin/env bash' "[ ! -e '$T/$CASE/inback' ] || echo \"\$*\" >> '$T/$CASE/ghcalls'" "exec '$STUB/gh' \"\$@\"" > "$T/$CASE/bin/gh" \
    && chmod +x "$T/$CASE/bin/gh" || fail "the counting gh stub was not written"
  # tcback() wrapped only to file cY as another writer would between the commit and the give-backs, and to put cP's
  # stale pdeps back in the record (the commit's tctake() drops it, so tcback() would else never see one); then the
  # real one runs. cW (parent #8, not picked) and cP stay out of the blocked set only if tcback() drops a stale pdeps
  # and gives a follow-up its own parent's lines alone.
  fx_in 'PATH=$T/$CASE/bin:$PATH; FOLLOWUP=follow-up; eval "$(declare -f tcback | sed "1s/^tcback /pptcback /")"
    tcback() { : > "$T/$CASE/inback"; tcadd "" y "Do y." "" "Review follow-up of #7" "[\"follow-up\"]" 7 > "$T/$CASE/y" \
      && jq -c ".cards |= map(if .id == \"cP\" then .pdeps = \"Depends on: '"$a"'\" else . end)" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" && pptcback "$@"; }
    p=$(pick "" "" "[]") && echo "pick: $p"'
  out=$(cat "$T/$CASE/run.out"); y=$(cat "$T/$CASE/y" 2>&1)
  [ "$(grep '^pick: ' <<<"$out")" = 'pick: cZ 0 false' ] && [ -n "$y" ] && [ ! -e "$T/$CASE/ghcalls" ] \
    && [ "$(st 'select(.step == "blocked") | "\(.card) \(.waitsOn)"' | sort)" = "$(printf '%s\n' "cX $a" "$y $a" | sort)" ] \
    || fail "with #7's line naming shut A, the pick's give-backs did not block cX and cY ($y) on A alone, or asked GitHub ($(cat "$T/$CASE/ghcalls" 2>/dev/null)): $(st 'select(.step == "blocked")'): $out"
  # Bug it catches: the picked line partshut() writes for a card it blocks named no origin (null), or a fixed one,
  # though every picked line names its own (cardorigin(), lib/cardlanes.sh): cY has the follow-up label FOLLOWUP, so
  # review-followup; cX has none, so other.
  [ "$(st "select(.step == \"picked\" and (.card | IN(\"cX\", \"$y\"))) | \"\(.card) \(.origin)\"" | sort)" = "$(printf '%s\n' "cX other" "$y review-followup" | sort)" ] \
    || fail "partshut()'s picked lines of cX and cY do not name their origin: $(st 'select(.step == "picked") | [.card, .origin] | @json' | paste -sd' ')"
  fx_in 'PATH=$T/$CASE/bin:$PATH; tcadd "" o "Do o.

Depends on: '"$a"'" "" Card > "$T/$CASE/o" && tcback null ""; echo "back: $?"'
  out=$(cat "$T/$CASE/run.out"); o=$(cat "$T/$CASE/o" 2>&1)
  grep -qx 'back: 0' <<<"$out" && [ -n "$o" ] && [ ! -e "$T/$CASE/ghcalls" ] && grep -qF "the pick has no reading of the review follow-ups' parent issues" <<<"$out" \
    && [ "$(st "select(.step == \"blocked\" and .card == \"$o\") | .waitsOn")" = "$a" ] \
    || fail "with no plan reading, the give-backs did not say so and block cO ($o) by its own line, or asked GitHub ($(cat "$T/$CASE/ghcalls" 2>/dev/null)): $(st 'select(.step == "blocked")'): $out"
}

# A later question must exclude each issue already picked this turn.
t_pickplantook() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04)]"
  fx_in 'i=$(cat "$STUB/issues.json"); for p in 1 2 3 4; do pick "" "" "$i" | cut -d " " -f 2; done'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -x '[0-9][0-9]*' <<<"$out" | tr '\n' ' ')" = '7 8 9 10 ' ] || fail "repeated or missing pick: $out"
}

# A dependency added after planning must keep #8 waiting on #7, so the next pick takes #9.
t_pickplanbody() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  fx_in 'i=$(cat "$STUB/issues.json"); pick "" "" "$i" | cut -d " " -f 2
    i=$(jq -c "map(if .number == 8 then .body = ((.body // \"\") + \"\nDepends on: #7\") else . end)" <<<"$i"); pick "" "" "$i" | cut -d " " -f 2'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -x '[0-9][0-9]*' <<<"$out" | tr '\n' ' ')" = '7 9 ' ] || fail "with #8 made to wait on #7 after the turn's plan, the next pick did not pass #8 over and take #9: $out"
}

# A card body over the argv limit must reach the server intact.
t_pickplanbig() {
  setup '[]'
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id:"cB", title:"big", body:("x"*140000), card:null, label:"Card"}]}' > "$ST/testactions/cards.json"
  fx_in 'pick "" "" "[]"'
  grep -qx 'cB 0 false' "$T/$CASE/run.out" || fail "large entry did not start: $(head -c 600 "$T/$CASE/run.out")"
}

# Bug it catches: the commit took the project's cap as the turn read it, so a `control cap` during the plan's GitHub
# read did not hold the pick. Here the cap goes from 2 to 1 during the read, with one card on the belt: #7 is not picked.
t_pickplancap() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control cap 2 > /dev/null || fail "control cap 2 was refused"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control cap 1 > /dev/null; echo "cap: $?"' 'cap=2 building=1'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^cap: 0$' <<<"$out" || fail "control cap 1 during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] || fail "the cap, lowered during the plan to the one card on the belt, did not hold the pick of #7: started $(cat "$T/$CASE/started" 2>&1): $out"
}
# Bug it catches: the commit waited whenever the cap read under the lock was lower than the turn's, though a slot was
# still free. Here the cap goes from 2 to 1 during the read, with no card on the belt: #7 is picked on this turn.
t_pickplancapfree() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control cap 2 > /dev/null || fail "control cap 2 was refused"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control cap 1 > /dev/null; echo "cap: $?"' 'cap=2'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^cap: 0$' <<<"$out" || fail "control cap 1 during the plan failed: $out"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ "$(ppcount 7)" = 1 ] || fail "the cap, lowered during the plan to 1 with no card on the belt, held the pick of #7: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the commit priced the day from the turn's reading (DAYSPENT, run.sh turnpick()), so priced work a
# card in flight recorded during the plan did not stop the pick at the daily limit. Here dayusd is 10 and the turn
# reads $8 spent today, under the stop at 90% of the limit ($9); a $2 step is recorded during the plan's GitHub read,
# which makes $10, past the stop: #7 is not picked. The clock is pinned to 12:00 UTC on the steps' day.
t_pickplanday() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control rules dayusd=10 > /dev/null || fail "dayusd=10 was refused"
  usdline c20261130T100000-main-3 3 build 8 "$STUB/day.lines" && usdline c20261130T100000-main-3 3 build 2 "$STUB/day.lines" \
    && jq -c '.time = "2026-11-30T11:00:00Z"' "$STUB/day.lines" > "$STUB/day.json" && head -n 1 "$STUB/day.json" >> "$ST/cards.jsonl" \
    || fail "the priced step lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  CONVEYOR_NOW=1796040000 TZ=UTC ppturn 'locked append "$(sed -n 2p "$STUB/day.json")"; echo "spent: $?"' \
    'dayspend=$STATE.day; : > "$dayspend"; echo "turn read: $(DAYSPENT=$dayspend dayspent | jq -c .usd)"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^turn read: 8$' <<<"$out" && grep -q '^spent: 0$' <<<"$out" || fail "the turn did not read \$8 spent today, or the \$2 step during the plan was not recorded: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] \
    || fail "with dayusd 10, \$8 read by the turn and \$2 more recorded during the plan, the commit picked #7: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the commit took an issue the owner held between the plan and the commit. Here `control hold 7` runs
# during the plan's GitHub read. The pick must take #8.
t_pickplanheld() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control hold 7 > /dev/null'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 8 ] && [ "$(ppcount 7)" = 0 ] && jq -e '.held | index(7) != null' "$ST/control.json" >/dev/null \
    || fail "#7, held during the plan, was picked, or #8 was not: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches (#3119): the commit checked a review follow-up's own entry alone, so a split part of its issue that
# the owner released between the plan (which read the part held) and the commit did not hold it, and the follow-up
# started beside the part. Here part cP of #7 is held and follow-up cU of #7 ready at the plan; `control release cP`
# runs during the plan's GitHub read: no card of cU is picked.
t_pickplansplitpart() {
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: null, label: "Split part of #7", held: true},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue, or #7's body, was not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact release cP > /dev/null 2>&1; echo "release: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^release: 0$' <<<"$out" || fail "the release of cP during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its split part cP was released during the plan: started $(cat "$T/$CASE/started" 2>&1), record $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bug it catches: the commit took a card with no GitHub issue that the owner shut between the plan and the commit
# (`shut <card id>`: its entry leaves the record). Here cA, the oldest ready card, is shut during the plan's GitHub
# read: no card of cA is picked, and cB, the next one, is.
t_pickplanshut() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' 'cB 2026-11-01T00:00:02Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact shut cA > /dev/null 2>&1; echo "shut: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^shut: 0$' <<<"$out" || fail "the shut of cA during the plan failed: $out"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 0 ] && [ "$(jq -c '[.cards[] | [.id, (.card != null)]]' "$ST/testactions/cards.json")" = '[["cF",false],["cB",true]]' ] \
    && [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cA")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cA, shut during the plan, was picked, or cB was not: started $(cat "$T/$CASE/started" 2>&1), record $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bug it catches: testpick() gives a card with no GitHub issue blocked the first time back (retry(), which moves its
# lines out of the card records) only under the records' lock, and the plan reads outside it, so the card was never
# given back. The commit must move cA's lines to the retried file and pick its entry on the same turn.
t_pickplanback() {
  setup '[]'
  printf '%s\n' 'cA 2026-11-01T00:00:01Z' | ppcards
  jq -c '.cards[0].card = "cA"' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "cA's card was not set"
  fx_in 'locked append "$(line cA 0 picked ok "{\"title\":\"card cA\",\"noIssue\":\"Card\",\"entry\":\"cA\"}")" && locked append "$(line cA 0 blocked ok "{\"reason\":\"the build failed\"}")" || exit 4
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; echo "cA lines left: $(stdb ask card cA | wc -l)"; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -q '^cA lines left: 0$' <<<"$out" && grep -q '"card":"cA","issue":0,"step":"blocked"' "$ST/retried.jsonl" \
    || fail "cA, blocked the first time, was not given back by the pick: $out"
  grep -q '^turn: 0$' <<<"$out" && [ "$(jq -c '[.cards[] | [.id, (.card != "cA"), .was]]' "$ST/testactions/cards.json")" = '[["cA",true,["cA"]]]' ] \
    || fail "the turn that gave cA back did not pick its entry under a new card: $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bug it catches: replacing the blocked part before retry succeeds loses the patch the next build needs.
t_pickplankept() {
  brsetup keep part
  fx_in 'retry() { return 1; }; pick "" "" "[]"'
  [ "$RC" != 0 ] && jq -e --arg c "$BRC" 'any(.cards[]; .card == $c)' "$ST/testactions/cards.json" >/dev/null \
    || fail "a failed retry replaced the blocked card $BRC of $PART: $(cat "$T/$CASE/run.out")"
  brnext
  jq -se --arg c "$BRC" 'map(select(.card == $c)) | any(.step == "picked") and any(.step == "blocked" and (.retriedWhy | length) > 0)' "$ST/retried.jsonl" >/dev/null \
    && grep -Fxq "session $BRC kept" "$T/$CASE/run.out" \
    || fail "the next pick did not give back $BRC with its reason and resume its kept patch: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the commit read a card blocked the first time as given back while its process was still ending,
# which retry() refuses (#585: that process still keeps its work), so it picked the card's entry again under a new
# card beside the old one. Here cA, blocked once, has a last worktree line that names a live process (a read on a
# FIFO): cA's entry keeps cA, and cA's lines stay in the card records. cB beside it, blocked once too, names that
# pid with another start time (the pid used again). A filter (tcfirst(), lib/partwait.sh) that gave back no card while
# one is ending, or took a pid alone as the card's process, kept cB too. Here cB is given back and its entry picked
# under a new card.
t_pickplanending() {
  setup '[]'
  printf '%s\n' 'cA 2026-11-01T00:00:01Z' 'cB 2026-11-01T00:00:02Z' | ppcards
  fx_in 'mkfifo "$STUB/hold"; { read -r _ < "$STUB/hold"; } & p=$!; s=$(p_started "$p") || exit 4
    ppback cA "{\"pid\":$p,\"started\":\"$s\"}" cB "{\"pid\":$p,\"started\":\"Mon Jan  1 00:00:00 2001\"}"
    cardrun() { echo "$1" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; for c in cA cB; do echo "$c lines left: $(stdb ask card "$c" | wc -l)"; done; kill "$p"; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  # cB's entry names the card started (the started count alone passed an entry whose card was null).
  [ "$(wc -l < "$T/$CASE/started" 2>/dev/null)" = 1 ] && [ "$(jq -c '[.cards[] | [.id, (.card == .id), .was]]' "$ST/testactions/cards.json")" = '[["cA",true,null],["cB",false,["cB"]]]' ] \
    && [ "$(jq -r '.cards[] | select(.id == "cB") | .card' "$ST/testactions/cards.json")" = "$(cat "$T/$CASE/started")" ] \
    || fail "with cA blocked once and its process still ending, and cB blocked once on that pid used again, the turn did not pick cB's entry alone under a new card: started $(cat "$T/$CASE/started" 2>&1), $(jq -c . "$ST/testactions/cards.json"): $out"
  grep -q '^cA lines left: 3$' <<<"$out" && grep -q '^cB lines left: 0$' <<<"$out" || fail "with cA's process still ending, cA's lines did not stay in the card records, or cB's were not given back: $out"
}

# The other process's look at the records' lock, made while the pick's GitHub read waits: "lock: free" when it gets the
# lock within 2 s (the times scale with the load), else "lock: held".
ppfree() { echo 'if flock -w '"$(loadlimit 2)"' "$STATE" true; then echo "lock: free"; else echo "lock: held"; fi'; }
# In the turn's shell: each retry() first adds to atretry how many picked lines the card records hold, so a case reads
# whether a card's lines moved out before or after the pick's own picked line.
PPSPY='eval "$(declare -f retry | sed "1s/^retry /ppretry /")"; retry() { grep -c "\"step\":\"picked\"" "$STATE" >> "$T/$CASE/atretry"; ppretry "$@"; }'

# Bug it catches: the plan saved its holds under the records' lock with relrevs() inside that step, which reads from
# GitHub (gh api graphql) the place of a kept text in the issue's history. A released issue whose kept text has no
# place held the lock for that read. Here the read of #7's history waits: the lock must be free meanwhile, and the
# place read is still kept (RELBODIES/7.rev) after it.
t_pickplanrev() {
  setup "[$(issue 7 2026-01-01)]"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _' '[ "$1 $2" = "api graphql" ] && [[ "$*" == *userContentEdits* ]]' \
    '{"data":{"viewer":{"login":"owner"},"repository":{"owner":{"login":"owner"},"i7":{"number":7,"body":"body of 7","author":{"login":"owner"},"userContentEdits":{"totalCount":0,"nodes":[]}}}}}'
  ppturn "$(ppfree)" 'mkdir -p "$RELBODIES" && printf "%s" "body of 7" > "$RELBODIES/7.md" && s=$(p_sha256 < "$RELBODIES/7.md") && c=$(ctl) \
    && lockedfor fixture ctlput "$c" "$(jq -c --arg s "$s" ".released = {\"7\": {at: \"2026-01-02T00:00:00Z\", sum: \$s}}" <<<"$c")" && ctl=$(ctl) || echo "the fixture failed"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^lock: free$' <<<"$out" || fail "the records' lock was held while the pick read #7's history from GitHub: $out"
  [ "$(cat "$ST/released-bodies/7.rev" 2>&1)" = 0 ] && [ ! -e "$ST/released-bodies/7.rev.pick" ] \
    || fail "the place of #7's kept text, read outside the lock, was not kept: $(ls "$ST/released-bodies" 2>&1): $out"
}

# Bug it catches: the commit took the release limit its plan read, so a release run started during the plan's GitHub
# read let an ordinary issue start. Here `release-run` is under way from that read on (its record names a live
# process): #7 is not picked.
t_pickplanrel() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  local rp; ( exec -a "conveyor.sh release-run" sleep 60 ) & rp=$! # sleep: a stand-in the case never waits for, the live process the run record names (rellimit() reads its pid and args)
  ppturn 'mkdir -p "$CARDS/release" && jq -cn --argjson p '"$rp"' "{kind: \"release\", step: \"release-prep\", version: \"1.1.0\", ended: null, pid: \$p, state: \"running\"}" > "$CARDS/release/run.json"; echo "run: $?"'
  kill "$rp" 2>/dev/null; wait "$rp" 2>/dev/null
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^run: 0$' <<<"$out" || fail "the release run's record was not written during the plan: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] || fail "#7 was picked with a release run under way since the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the commit took the plan's reading of the cards with no GitHub issue when only the control record
# had changed, so the Follow-ups rule turned off during the plan did not hold a follow-up card. Here cA has the
# follow-up label and the rule goes off during the plan's GitHub read: no card of cA is picked.
t_pickplanrule() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules followups=off > /dev/null; echo "rule: $?"' \
    'jq -c --arg fu "$FOLLOWUP" ".cards |= map(if .id == \"cA\" then .labels = [\$fu] else . end)" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rule: 0$' <<<"$out" || fail "control rules followups=off during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(jq -c '[.cards[] | select(.id == "cA") | .card]' "$ST/testactions/cards.json")" = '[null]' ] \
    || fail "the follow-up card cA was picked after the Follow-ups rule went off during the plan: $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bug it catches: the commit took a card blocked the first time, which the plan read as given back, after the owner
# shut it during the plan. Here cA, blocked once, is shut (`shut cA`: its closed line) during the plan's GitHub read:
# no new card of cA's entry is picked, cA's lines stay in the card records, and cB, the next card, is picked.
t_pickplanshutback() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' 'cB 2026-11-01T00:00:02Z' | ppcards; ppback cA
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked shut cA > /dev/null 2>&1; echo "shut: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^shut: 0$' <<<"$out" || fail "the shut of cA during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cA")] | length' "$ST/cards.jsonl")" = 1 ] && jq -e '.cards | any(.id == "cB" and .card != null)' "$ST/testactions/cards.json" >/dev/null \
    && ! grep -q '"card":"cA"' "$ST/retried.jsonl" 2>/dev/null \
    || fail "cA, blocked once and shut during the plan, was picked again or given back, or cB was not picked: $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bugs it catches: the pick for the slot beyond the cap (BEYOND: a Tests page card of a red file) ran whole under the
# records' lock, its GitHub reads (farstates()) too. Here cF's read of other/repo#5 waits: the lock must be free
# meanwhile. The pick must give cA back before it writes the new picked line. Both cards are a
# Foreman session's (foreman), as the slot beyond the cap takes no other (testpick(), lib/testaction.sh).
t_pickplanred() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  jq -c '.cards |= map(.file = "a.test.sh" | .title = ("Tests page: " + .file) | .foreman = true)' "$ST/testactions/cards.json" > "$STUB/c.new" &&
    mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the cards' file, title and Foreman mark were not set"
  ppback cA
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn "$(ppfree)" 'building=1 redtc="[\"a.test.sh\"]"; '"$PPSPY"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^lock: free$' <<<"$out" || fail "the records' lock was held while the beyond-cap pick read other/repo#5 from GitHub: $out"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 0 ] && [ "$(jq -c '.cards[] | select(.id == "cA") | [(.card != "cA"), .was]' "$ST/testactions/cards.json")" = '[true,["cA"]]' ] \
    || fail "cA, blocked once, was not picked again under a new card by the beyond-cap pick: $(jq -c . "$ST/testactions/cards.json"): $out"
  [ "$(cat "$T/$CASE/atretry" 2>&1)" = 1 ] && [ "$(jq -s '[.[] | select(.card == "cA")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cA's lines did not move out before the new card's picked line (picked lines at its retry: $(cat "$T/$CASE/atretry" 2>&1)): $out"
}

# Bug it catches: the pick's give-backs ran after every commit that could take a card with no GitHub issue, also the
# `control now` pick of issues alone, which never asks for one. Here the cap is full, #7 is in now and cA is blocked
# once: the beyond-cap now pick starts #7, and cA keeps its lines.
t_pickplannow() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cA 2026-11-01T00:00:01Z' | ppcards; ppback cA
  loop control now 7 > /dev/null || fail "control now 7 was refused"
  fx_in 'cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=1 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] || fail "the now pick beyond the full cap did not start #7: $out"
  [ "$(jq -s '[.[] | select(.card == "cA")] | length' "$ST/cards.jsonl")" = 2 ] && ! grep -q '"card":"cA"' "$ST/retried.jsonl" 2>/dev/null \
    || fail "the now pick of #7 alone gave back cA, blocked once, which it never asked for: $out"
}

# Bug it catches: `control pause` waited for the card records' lock, which a turn's pick holds while it commits (up to
# LOCKLIMIT s), so a pause given in a turn's pick part was saved only after it, or never. Here the turn's now pick of
# #7 holds that lock, its control record read and its write of the record (pickedput()'s now list) not yet made: the
# pause must be saved in under 5 s (scaled with the load) while the pick holds the lock, and the pick's write after it
# must keep the pause (a write on the record it read before the pause would undo it).
t_pickplanpausesaved() {
  setup "[$(issue 7 2026-01-01)]"
  loop control now 7 > /dev/null || fail "control now 7 was refused"
  local five; five=$(loadlimit 5)
  ppturn 's=${EPOCHREALTIME/./}; loop control pause > /dev/null; echo "pause: $? $(( (${EPOCHREALTIME/./} - s) / 1000 )) ms $(jq -r .mode "$CONTROL")"' \
    'eval "$(declare -f ctlput | sed "1s/^ctlput/ppctlput/")"
    ctlput() { [[ "${SERVER_US:-}:${LOCKHELD:-}" != ?*:1 ]] || [ -e "$STUB/held" ] || { : > "$STUB/held"; exec {g}<> "$STUB/go"; printf "in\n" 1<> "$STUB/ingh"; read -r -t '"$(loadlimit 20)"' -u "$g" _; }; ppctlput "$@"; }'
  local out ms; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ -e "$STUB/held" ] || fail "the turn's now pick did not start #7 with the records' lock held at its control record write: $out"
  ms=$(sed -n 's/^pause: 0 \([0-9]*\) ms pause$/\1/p' <<<"$out")
  [ -n "$ms" ] && [ "$ms" -lt "$((five * 1000))" ] || fail "control pause was not saved in under $five s while the turn's pick held the records' lock: $out"
  [ "$(jq -c '[.mode, .now]' "$ST/control.json")" = '["pause",[]]' ] || fail "the pick's write of the control record undid the pause saved after its read, or kept #7 in now: $(jq -c '[.mode, .now]' "$ST/control.json"): $out"
}

ppnotes() {
  printf '%s\n' "$cN 2026-11-30T03:51:31Z" | ppcards
  mkdir -p "$T/$CASE/cards/release" && jq -cn --arg n "$cN" '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "waiting", restarted: null, notes: {card: $n, then: "prep", mode: null, machine: null}}' > "$T/$CASE/cards/release/run.json" \
    && loop control pause > /dev/null || fail "the release record or control pause was refused"
}
# Bug it catches: the paused pick replaced the blocked notes card before giving it back. The release waits on cN,
# blocked once. Its lines must move out before the new picked line. cN is an id
# of a card's shape (CARDIDRE, lib/control.sh), as pausenotes() reads only such an id.
t_pickplanpause() {
  local cN=c20261130T035131-r-0
  setup '[]'
  ppnotes
  ppback "$cN"
  fx_in "$PPSPY"'; pick "" "" ""'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(jq -c --arg n "$cN" '.cards[] | [(.card != $n), .was == [$n]]' "$ST/testactions/cards.json")" = '[true,true]' ] \
    || fail "paused, the notes card cN, blocked once, was not picked again under a new card: $(jq -c . "$ST/testactions/cards.json"): $out"
  [ "$(cat "$T/$CASE/atretry" 2>&1)" = 1 ] && [ "$(jq -s --arg n "$cN" '[.[] | select(.card == $n)] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cN's lines did not move out before the new card's picked line (picked lines at its retry: $(cat "$T/$CASE/atretry" 2>&1)): $out"
}

# Bug it catches: a paused belt (`control pause`) picked no fix of a failed release, a card with no GitHub issue or a
# GitHub issue (the default way `card --release` files one), so the release the Foreman paused the belt for did not go
# on until `control resume`; and a pause that lets a fix through must let nothing else through: not a land-branch card
# (kind hand) whose text has the fix line. Here release-prep 1.1.0 failed. These wait: issue #21 and card cX
# (`Release fix: 1.1.0`), #22 and cO (`Release fix: 1.0.0`, another version's), #5 and cP (no such line) and cH (a
# land-branch card with `Release fix: 1.1.0`). The dry pick (`pick --dry`) names #21, as the pick takes it. The paused
# turn asks for the open issues (turnask(), lib/run.sh, in run()'s variables as t_redfixarchived sets them, PPTURN;
# ISSUES holds the stub's list), and its picks take cX, then #21, then nothing. Both lanes start main-red fixes, lend
# on, and a main-red fix is ready. The pause leaves the lane free for release fixes.
PPTURN='cp "$STUB/issues.json" "$ISSUES"
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 cap=2 left=5 pct="" now=paused inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    '
ppfixes() { # the fixture above: release 1.1.0 failed, the belt paused
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 21 2026-11-30T04:00:03Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0"') \
    <(issue 22 2026-11-30T04:00:04Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.0.0"'))"
  printf '%s\n' 'cO 2026-11-30T04:00:00Z Release fix: 1.0.0' 'cP 2026-11-30T04:00:01Z Do it.' 'cH 2026-11-30T04:00:01Z Release fix: 1.1.0' 'cX 2026-11-30T04:00:02Z Release fix: 1.1.0' | ppcards
  jq -c --arg branch "${1:-}" '(.cards[] | select(.id == "cH")) |=
    (.label = "Branch: fix-it" | if $branch == "held" then .held = true else . end)' "$ST/testactions/cards.json" > "$T/$CASE/cards.new" && mv "$T/$CASE/cards.new" "$ST/testactions/cards.json" \
    && mkdir -p "$T/$CASE/cards/release" && jq -cn '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "failed", restarted: null, pid: 1}' > "$T/$CASE/cards/release/run.json" \
    && loop control pause > /dev/null || fail "the cards, the release record or control pause was refused"
}
# Change control after the first server choice, before the records lock.
ppmode() {
  fx_in 'eval "saved_$(declare -f pickquery)"
    pickquery() {
      saved_pickquery "$@" || return 1
      jq -r ".ready[0].id" <<<"$answer" >&2
      if [ -n "${LOCKHELD:-}" ]; then jq -c "map(.number)" <<<"$1" >&2
      else locked control '"$1"' >/dev/null; fi
    }
    pick "" "" "$(cat "$STUB/issues.json")"'
}

# A late pause let tcback retry a blocked card even though the start stopped.
t_picklatepause() {
  setup '[]'
  printf '%s\n' 'cA 2026-11-01T00:00:00Z' 'cB 2026-11-01T00:00:01Z' | ppcards
  ppback cB
  ppmode pause
  grep -qx 'wait' "$T/$CASE/run.out" && jq -se 'map([.card,.step]) == [["cB","picked"],["cB","blocked"]]' "$ST/cards.jsonl" >/dev/null \
    || fail "pause failed to stop the pick and leave cB blocked: $(cat "$T/$CASE/run.out")"
}

# A release fix can still start after pause, but its retry list must exclude cP.
t_picklatepausefix() {
  ppfixes held
  loop control resume >/dev/null || fail "could not resume before the pick"
  ppback cP
  ppmode pause
  jq -e '.mode == "pause"' "$ST/control.json" >/dev/null && jq -se 'any(.card == "cP" and .step == "blocked") and
    any(.entry == "cX" and .step == "picked")' "$ST/cards.jsonl" >/dev/null \
    || fail "the paused release pick lost cX or retried cP: $(cat "$T/$CASE/run.out")"
}

ppmainred() {
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json"
}

# Resume must restore main-red priority before the release fix starts.
t_picklateresume() {
  ppfixes held
  ppmainred
  ppmode resume
  grep -qx cX "$T/$CASE/run.out" && grep -qx '1111111111111111111111111111111111111111' "$T/$CASE/run.out" && grep -qx wait "$T/$CASE/run.out" && [ "$(ppcount 0)" = 0 ] \
    || fail "resume let the release fix start ahead of the main-red fix: $(cat "$T/$CASE/run.out")"
}

# The notes-only question cleared the open issues even after resume.
t_picklateresumenotes() {
  local cN=c20261130T035131-r-0
  setup "[$(issue 7 2026-01-01)]"
  ppnotes
  ppmode resume
  grep -qxF '[7]' "$T/$CASE/run.out" && jq -se --arg n "$cN" 'any(.step == "picked" and .entry == $n)' "$ST/cards.jsonl" >/dev/null \
    || fail "resume lost the issue list or the notes card: $(cat "$T/$CASE/run.out")"
}

t_pickplanpausefix() {
  ppfixes
  # Bug caught: the dry pick named #21 while the rule blockrun held every pick (blocknow()), as pick() does not.
  local dry; loop control rules blockrun=1 > /dev/null && jq -cn '[{card: "cB", show: 9}]' > "$ST/blockrun.json" || fail "rules blockrun=1 or the count was refused"
  dry=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) && [ -z "$dry" ] || fail "paused, a card blocked at the rule blockrun 1, the dry pick printed '$dry', not nothing"
  loop control rules blockrun=0 > /dev/null || fail "rules blockrun=0 was refused"
  dry=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) && [ "$dry" = 21 ] || fail "paused, with release 1.1.0 failed, the dry pick printed '$dry', not 21"
  ppmainred
  loop control cap 2 > /dev/null && loop control lanes '[["red"],["red"]]' > /dev/null && loop control lanes lend on > /dev/null || fail "cap 2, two lanes of main-red fixes or lend on was refused"
  heldline cB 9 1
  sleep 60 & local b=$! # sleep: a live cB keeps lane 1 held for assignments(); it is killed, not waited on
  fx_in "$PPTURN"'turnask > /dev/null 2>&1; echo "asked: [$asking] $(jq -c "map(.number)" <<<"${issues:-[]}")"; cardrun() { :; }; mine['"$b"']="cB 9"
    building=1 red="" turnpick; wait; for h in "[1]" "[2]"; do LANESHELD=$h pick "" "" "$issues"; done'
  kill "$b"
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'asked: [1] [5,21,22]' <<<"$out" || fail "paused, with release 1.1.0 failed, the turn did not ask for the open issues: $out"
  [ "$(jq -sc '[.[] | select(.step == "picked") | if .issue == 0 then .entry else .issue end]' "$ST/cards.jsonl")" = '[9,"cX",21]' ] \
    || fail "paused, with release 1.1.0 failed and cB (#9) in flight, the picks did not take fix card cX, then fix issue #21, and nothing else: $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $out"
}

# Bug it catches: the pause a red release lifts let its fix cards past the holds of a running belt. Same fixture, with
# guard 90 and #21's own seat (`control card`) read at 95%. A pause after a failed sign-in (signinpause()) lifts for
# no card: the pick took cX. The project's reading at 95% holds the turn, as a running belt's: it asked for no issue
# and gave up its place in the machine's slot queue (its slot file, wants true before, says false). #21's seat at the guard holds #21: the pick took it, as a pause read as no seat's guard. And once no fix
# of the run waits, the release limit must keep ordinary issues out.
t_pickplanpauseheld() {
  ppfixes
  loop control guard 90 > /dev/null && loop control card 21 builder claude-sonnet-5-5 high > /dev/null || fail "guard 90 or #21's seat was refused"
  fx_in "$PPTURN"'guardread() { [ "${SEATCARD:-}" != 21 ] || echo "{\"pct\": 95}"; }; guard=90; i=$(cat "$STUB/issues.json")
    signinpause "the sign-in failed" && pick "" "" "$i" && echo "signin: $(jq -sc "map(select(.step == \"picked\")) | length" "$ST/cards.jsonl")"
    mkdir -p "${HOST%/*}" && echo "{}" > "$HOST" && mlocked slotput 0 true
    c=$(ctl) && ctlput "$c" "$(jq -c ".signin = null" <<<"$c")" && ctl=$(ctl) && pct=95 && turnask > /dev/null 2>&1; echo "guarded: [$asking] [${issues:-}] $(jq -c .wants "$MSLOT")"; rm -f "$HOST"
    echo "pick: [$(PICKEMPTY=1 pick "" "$pct" "$issues" "$ctl")]"
    pct="" && turnask > /dev/null 2>&1; for n in 1 2 3; do pick "" "" "$issues"; done
    jq -c ".version = \"1.2.0\"" "$T/$CASE/cards/release/run.json" > "$T/$CASE/run.new" && mv "$T/$CASE/run.new" "$T/$CASE/cards/release/run.json" && echo "limit: $(rellimit "$issues" 2> /dev/null)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'signin: 0' <<<"$out" || fail "paused after a failed sign-in, the pick took a card: $out"
  grep -qxF 'guarded: [1] [] false' <<<"$out" || fail "paused, with the reading over the guard, the turn asked for the open issues, or its machine slot file still wants a slot (it keeps its place in the machine's queue): $out"
  grep -qxF 'pick: []' <<<"$out" || fail "paused by guard with no runnable override card and empty issues, pick returned wait or a card: $out"
  [ "$(jq -sc '[.[] | select(.step == "picked") | if .issue == 0 then .entry else .issue end]' "$ST/cards.jsonl")" = '["cX"]' ] \
    || fail "paused, #21's seat at the guard, the picks did not take cX alone: $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $out"
  ! grep -qF '#21: held by the usage guard' <<<"$out" || fail "paused, the plan's queue (upnext()) did not leave out #21, its seat at the guard, as its commit does: $out"
  grep -qxF 'limit: {"issues": [], "cards": []}' <<<"$out" || fail "paused, with no fix of the run waiting, the release limit was not one of no card: $out"
}

# Bug it catches: while paused by guard, a turn must still ask for open issues, keep its machine slot, and start an
# override card (#21) whose own seat is below its guard, even when an earlier override card (#20) is over its guard.
t_pickplanpauseunder() {
  ppfixes
  jq -c --argjson i "$(issue 20 2026-11-30T04:00:02Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0"')" '. + [$i]' "$STUB/issues.json" > "$T/$CASE/issues.new" && mv "$T/$CASE/issues.new" "$STUB/issues.json" || fail "could not add #20"
  loop control guard 90 > /dev/null && loop control card 20 builder claude-sonnet-5-5 high > /dev/null && loop control card 21 builder claude-sonnet-5-5 high > /dev/null || fail "guard 90 or card seats were refused"
  fx_in "$PPTURN"'guardread() { case ${SEATCARD:-} in 20) echo "{\"pct\": 95}";; 21) echo "{\"pct\": 50}";; esac; }; guard=90; pct=95
    mkdir -p "${HOST%/*}" && echo "{}" > "$HOST" && mlocked slotput 0 true
    turnask > /dev/null 2>&1; echo "under: [$asking] $(jq -c "map(.number)" <<<"${issues:-[]}") $(jq -c .wants "$MSLOT")"; rm -f "$HOST"
    pick "" "$pct" "$issues"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'under: [1] [5,21,22,20] true' <<<"$out" || fail "paused by guard with #21 below its guard, the turn did not ask for issues or keep its slot: $out"
  [ "$(jq -sc '[.[] | select(.step == "picked") | if .issue == 0 then .entry else .issue end]' "$ST/cards.jsonl")" = '[21]' ] \
    || fail "paused by guard with #21 below its guard, the pick did not start #21 alone: $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $out"
}
