#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the pick plans outside the card records' lock, with its GitHub reads, and holds it only to choose again
# on the records read there, with the plan's GitHub answers, and append the picked line (pick(), lib/pickplan.sh).
# Each case runs the loop's pick turn (turnpick, lib/run.sh), the real caller, but t_pickplanpause, which calls pick()
# as a paused loop's turn does: turnpick() needs the turn's lanes and cap, which a pause does not read.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

# The cards with no GitHub issue: each "<id> <time> [<body>]" an entry that waits to be picked.
ppcards() {
  mkdir -p "$ST/testactions" && jq -Rcn '{cards: [inputs | split(" ") | {title: "card \(.[0])", body: (.[2:] | join(" ") | if . == "" then "Do it." else . end), time: .[1], id: .[0], card: null, label: "Card"}]}' \
    > "$ST/testactions/cards.json" || fail "the record of the cards with no GitHub issue was not written"
}
# The pick's GitHub read: by default the entry cF depends on other/repo#5, whose state the plan asks of gh
# (farstates(), testpick()); else the gh call <test> matches, answered <answer>. Its first read signals $STUB/ingh,
# then does <what the read does> (a slow GitHub, or a wait on $STUB/go, which it opens first so no signal is lost);
# each read does <what each read does> (with its count, n), then gives the answer, by default that the issue is open,
# so a card that depends on it waits. Each read counts in $STUB/ghreads. Other gh calls go to the fixture's stub.
ppgh() { # <what the read does> [<test: a bash test of the gh call's arguments> <answer> [<what each read does>]]
  local s m=${2:-'[ "$1 $2" = "issue view" ] && [[ " $* " == *" --repo other/repo "* ]]'} a=${3:-}
  [ -n "$a" ] || a='{"state":"OPEN"}'
  mv "$STUB/gh" "$STUB/gh.shared" || fail "the fixture's gh stub was not moved aside"
  s=$(printf '%s\n' '#!/usr/bin/env bash' \
    "if $m; then" \
    '  n=$(( $(cat "$STUB/ghreads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/ghreads"; '"${4:-:}" \
    '  if [ "$n" = 1 ]; then exec 3<> "$STUB/go"; printf "in\n" 1<> "$STUB/ingh"; '"$1"'; fi' \
    "  echo '$a'; exit 0" \
    'fi' 'exec "$STUB/gh.shared" "$@"')
  # stub: the shared stub cannot pause one GitHub read the pick makes (by default gh's issue view of another repository, which the plan makes outside the lock) at the point the case controls
  printf '%s\n' "$s" > "$STUB/gh" && chmod +x "$STUB/gh" || fail "the gh stub was not written"
}
# The loop's pick turn (turnpick: run()'s variables for a turn below a cap of 1, so the same-file check judges one issue
# and calls no model; serve, so a failed pick does not end it), in the background, after <before> (in the turn's
# shell: a variable of the turn set, a function wrapped). Once the plan's GitHub read began (ingh), the case's other
# process does <commands> (as one, in this shell), then lets the read end (go). The turn's output is in turn.out, the
# issues it started in started.
ppturn() { # <commands> [<before>]
  local lim; lim=$(loadlimit 20)
  fx_in 'mkfifo "$STUB/ingh" "$STUB/go"; exec {ing}<> "$STUB/ingh"
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    '"${2:-}"'
    { turnpick; echo "turn: $?"; wait; } > "$T/$CASE/turn.out" 2>&1 &
    if read -r -t '"$lim"' -u "$ing" _; then '"$1"'; else echo "no GitHub read began"; fi
    printf "go\n" 1<> "$STUB/go"; wait'
}
# ppcount <issue>: the picked lines of <issue> in the card records.
ppcount() { jq -s --argjson n "$1" '[.[] | select(.step == "picked" and .issue == $n)] | length' "$ST/cards.jsonl"; }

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

# Bug it catches: the commit asked GitHub under the records' lock what the plan had not asked, or chose on without
# the answer. Here the other process adds cG, which depends on other/repo#6, during the plan's read of #5: the commit
# lacks #6's state, so it picks nothing and the pick plans once more (#5 and #6 read), then takes #7. Three reads in
# all, none of them while the records' lock was held (each read that finds it held is noted in ghheld).
t_pickplanreplan() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _' '' '' 'flock -n "'"$ST"'/cards.jsonl" true || echo "$*" >> "$STUB/ghheld"'
  ppturn "$(ppnew cG 6)"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ "$(cat "$STUB/ghreads")" = 3 ] && [ ! -e "$STUB/ghheld" ] \
    || fail "with cG added during the plan, the commit did not leave its read of other/repo#6 to a second plan and then take #7: started $(cat "$T/$CASE/started" 2>&1), GitHub read $(cat "$STUB/ghreads") times, under the lock: $(cat "$STUB/ghheld" 2>&1): $out"
}

# Bug it catches: a pick whose plans never hold what its commit asks would plan on with no end. Here a new card that
# depends on another issue of other/repo is added during each plan (cG by the other process, cH by the second plan's
# first read): both commits lack a read, and the turn ends with nothing picked, #7 included.
t_pickplantwice() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _' '' '' '[ "$n" != 2 ] || '"$(ppnew cH 8)"
  ppturn "$(ppnew cG 6)"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] && grep -q "its plan had not made, twice" <<<"$out" && [ "$(cat "$STUB/ghreads")" = 3 ] \
    || fail "with a new card added during each plan, the pick did not end the turn after its second commit with nothing picked: started $(cat "$T/$CASE/started" 2>&1), GitHub read $(cat "$STUB/ghreads") times: $out"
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
# during the plan's GitHub read: #7 is not picked, and #8 is.
t_pickplanheld() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control hold 7 > /dev/null'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  [ "$(cat "$T/$CASE/started" 2>&1)" = 8 ] && [ "$(ppcount 7)" = 0 ] && jq -e '.held | index(7) != null' "$ST/control.json" >/dev/null \
    || fail "#7, held during the plan, was picked, or #8 was not: started $(cat "$T/$CASE/started" 2>&1): $out"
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
# given back. Here cA's card is blocked once: the plan reads it as given back, the commit picks its entry under a new
# card, and the give-backs after it move cA's lines to the retried file, on the same turn (a `run` ends on a turn
# that starts nothing).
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
    || fail "cA, blocked the first time, was not given back after the pick: $out"
  grep -q '^turn: 0$' <<<"$out" && [ "$(jq -c '[.cards[] | [.id, (.card != "cA"), .was]]' "$ST/testactions/cards.json")" = '[["cA",true,["cA"]]]' ] \
    || fail "the turn that gave cA back did not pick its entry under a new card: $(jq -c . "$ST/testactions/cards.json"): $out"
}

# Bug it catches: the commit read a card blocked the first time as given back while its process was still ending,
# which retry() refuses (#585: that process still keeps its work), so it picked the card's entry again under a new
# card beside the old one. Here cA, blocked once, has a last worktree line that names a live process (a read on a
# FIFO): the turn starts nothing, cA's entry keeps cA, and cA's lines stay in the card records.
t_pickplanending() {
  setup '[]'
  printf '%s\n' 'cA 2026-11-01T00:00:01Z' | ppcards
  jq -c '.cards[0].card = "cA"' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "cA's card was not set"
  fx_in 'mkfifo "$STUB/hold"; { read -r _ < "$STUB/hold"; } & p=$!; s=$(p_started "$p") || exit 4
    locked append "$(line cA 0 picked ok "{\"title\":\"card cA\",\"noIssue\":\"Card\",\"entry\":\"cA\"}")" && locked append "$(line cA 0 worktree ok "{\"pid\":$p,\"started\":\"$s\"}")" \
      && locked append "$(line cA 0 blocked ok "{\"reason\":\"the build failed\"}")" || exit 4
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; echo "cA lines left: $(stdb ask card cA | wc -l)"; kill "$p"; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  [ ! -e "$T/$CASE/started" ] && [ "$(jq -c '[.cards[] | [.id, .card]]' "$ST/testactions/cards.json")" = '[["cA","cA"]]' ] \
    || fail "with cA blocked once and its process still ending, the turn picked cA's entry again: started $(cat "$T/$CASE/started" 2>&1), $(jq -c . "$ST/testactions/cards.json"): $out"
  grep -q '^cA lines left: 3$' <<<"$out" || fail "with cA's process still ending, cA's lines did not stay in the card records: $out"
}

# <id>...: each entry's card set to its id, with its picked line and a blocked one: a card blocked on its first build,
# due to be given back (tcfirst(), lib/partwait.sh).
ppback() {
  local c
  for c in "$@"; do
    jq -c --arg c "$c" '.cards |= map(if .id == $c then .card = $c else . end)' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" \
      && jq -cn --arg c "$c" '{card: $c, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""} | (. + {step: "picked", reason: "", title: "card \($c)", noIssue: "Card", entry: $c}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/cards.jsonl" \
      || fail "card $c was not blocked"
  done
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
# records' lock, its GitHub reads (farstates()) too, and gave a card blocked the first time back (retry()) before its
# own picked line, under that lock. Here cF's read of other/repo#5 waits: the lock must be free meanwhile; then cA,
# blocked once, is picked again under a new card, and its lines move out after that picked line.
t_pickplanred() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  jq -c '.cards |= map(.file = "a.test.sh")' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the cards' file was not set"
  ppback cA
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn "$(ppfree)" 'building=1 redtc="[\"a.test.sh\"]"; '"$PPSPY"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^lock: free$' <<<"$out" || fail "the records' lock was held while the beyond-cap pick read other/repo#5 from GitHub: $out"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 0 ] && [ "$(jq -c '.cards[] | select(.id == "cA") | [(.card != "cA"), .was]' "$ST/testactions/cards.json")" = '[true,["cA"]]' ] \
    || fail "cA, blocked once, was not picked again under a new card by the beyond-cap pick: $(jq -c . "$ST/testactions/cards.json"): $out"
  [ "$(cat "$T/$CASE/atretry" 2>&1)" = 2 ] && [ "$(jq -s '[.[] | select(.card == "cA")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cA's lines did not move out after the new card's picked line (picked lines at its retry: $(cat "$T/$CASE/atretry" 2>&1)): $out"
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

# Bug it catches: the paused pick (pausepick(), lib/relfix.sh) ran whole under the records' lock and gave the notes
# card, blocked on its first build, back (retry()) before its new picked line. Here the release waits on notes card cN,
# blocked once: the split pick takes cN's entry again, and cN's lines move out after the new picked line.
t_pickplanpause() {
  setup '[]'
  printf '%s\n' 'cN 2026-11-30T03:51:31Z' | ppcards; ppback cN
  mkdir -p "$T/$CASE/cards/release" && jq -cn '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "waiting", restarted: null, notes: {card: "cN", then: "prep", mode: null, machine: null}}' > "$T/$CASE/cards/release/run.json" \
    && loop control pause > /dev/null || fail "the release record or control pause was refused"
  fx_in "$PPSPY"'; pick "" "" ""'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(jq -c '.cards[] | [(.card != "cN"), .was]' "$ST/testactions/cards.json")" = '[true,["cN"]]' ] \
    || fail "paused, the notes card cN, blocked once, was not picked again under a new card: $(jq -c . "$ST/testactions/cards.json"): $out"
  [ "$(cat "$T/$CASE/atretry" 2>&1)" = 2 ] && [ "$(jq -s '[.[] | select(.card == "cN")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cN's lines did not move out after the new card's picked line (picked lines at its retry: $(cat "$T/$CASE/atretry" 2>&1)): $out"
}
