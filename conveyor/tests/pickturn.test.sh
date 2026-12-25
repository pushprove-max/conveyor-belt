#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the picks of one loop turn and the plan they share (PICKTURN, pick(), lib/pickplan.sh): what a turn
# plans again, what its commits pass over, and what the commit finds changed since the plan. pickplan.test.sh holds
# the plan's own cases. t_pickturnurgent and t_pickturnnow call pick() as turnpick() (lib/run.sh) calls it, a pick
# after another on one turn's folder, as turnpick() would need a card on the belt that waits on a retried issue, or
# the now list read again after a wake, to make the same calls; the other cases run the loop's pick turn
# (turnpick), the real caller.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards(), ppgh(), ppturn(), ppcount()

# In the turn's shell: each plan adds a line to plans (planstamp(), which every plan calls first).
PTPLANS='eval "$(declare -f planstamp | sed "1s/^planstamp /ptplanstamp /")"; planstamp() { [ "${PICKPASS:-}" != plan ] || echo plan >> "$T/$CASE/plans"; ptplanstamp "$@"; }'

# Bug it catches: a turn kept one plan, keyed on ONLY and the retried mode, so the urgent pick (ONLY of the card on the
# belt's issue, retried) and the pick below the cap threw each other's plan away and planned again at each pick. Here
# the two picks alternate twice on one turn's folder: 2 plans in all, one for each, and the picks below the cap take
# #7 and #8.
t_pickturnurgent() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  fx_in "$PTPLANS"'
    PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    for p in 1 2; do echo "urgent: $(ONLY="[9]" pick retried "" "$i")"; echo "below: $(pick "" "" "$i" | cut -d " " -f 2)"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(sed -n 's/^below: //p' <<<"$out" | tr '\n' ' ')" = '7 8 ' ] || fail "the picks below the cap did not take #7 and #8: $out"
  [ "$(wc -l < "$T/$CASE/plans")" = 2 ] || fail "an urgent pick and a pick below the cap, twice each on one turn, planned $(wc -l < "$T/$CASE/plans") times, not once each: $out"
}

# Bug it catches: a card a pick of the now list (NOWONLY, its own plan) took was not one the turn took on the shared
# plan, so that plan's commit counted it a failed candidate; after 3 it planned again, or after a wake (PLANONLY) it
# ended the turn's picks with a card still ready. Here the shared plan takes #7; then `control now` of #8, #9, #10 and three
# now picks take #8, #9 and #10; the next pick on the shared plan after a wake starts #11.
t_pickturnnow() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04), $(issue 11 2026-01-05)]"
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    pick "" "" "$i" | cut -d " " -f 2
    for n in 8 9 10; do locked control now "$n" > /dev/null || echo "control now $n refused"; done
    for p in 1 2 3; do NOWONLY=1 pick "" "" "$i" | cut -d " " -f 2; done
    PLANONLY=1 pick "" "" "$i" | cut -d " " -f 2; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -x '[0-9][0-9]*' <<<"$out" | tr '\n' ' ')" = '7 8 9 10 11 ' ] \
    || fail "after the now picks took #8, #9 and #10, the turn's shared plan did not start #11: $out"
}

# Bug it catches: the commit on a kept plan took its queue in the plan's order, so a `control order` given during the
# turn was not seen and the turn started the issue the owner put second. Here `control order 8 7` runs during the
# plan's GitHub read: #7 is not started, and the pick plans again (a second read).
t_pickturnorder() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control order 8 7 > /dev/null; echo "order: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^order: 0$' <<<"$out" || fail "control order 8 7 during the plan failed: $out"
  [ "$(ppcount 7)" = 0 ] && [ "$(cat "$STUB/ghreads")" = 2 ] \
    || fail "the commit started #7 in the order the plan read, after control order 8 7, or did not plan again (GitHub read $(cat "$STUB/ghreads") times): started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the empty-queue look in the commit (pickempty(), TCPROBE) counted a card with no GitHub issue that
# the commit's check refused (held since the plan) as ready, so the turn ended `none`, not `empty`. Here no issue is
# open, cF waits on other/repo#5 and cA is ready at the plan; `control hold cA` runs during the plan's GitHub read:
# nothing is started and the turn says empty.
t_pickturnprobe() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact hold cA > /dev/null 2>&1; echo "hold: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^hold: 0$' <<<"$out" || fail "the hold of cA during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && grep -qx 'why: empty' <<<"$out" \
    || fail "with cA held during the plan and nothing else ready, the turn did not end empty: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches: the commit's check refuses every candidate once a rule changed since the plan (planctl()), and the
# empty-queue look counted each one so refused as not ready, so a turn whose card was still ready ended `empty`, not
# `none`. t_pickturnprobe's cards, with `control rules P2=off` (no label of cA's) during the plan's GitHub read: the
# turn does not end empty.
t_pickturnrules() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -q '^why: ' <<<"$out" && ! grep -qx 'why: empty' <<<"$out" \
    || fail "with cA still ready after control rules P2=off during the plan, the turn ended empty (or gave no why): $out"
}

# Self-heals entry he8fafa0ea610. Bug it catches: pickempty() returned false on any rule change since the plan before
# checking whether the plan had a ready candidate to reject, so a genuinely empty queue (no open issues, only waiting
# cF) reported `none` instead of `empty` after `control rules P2=off`.
t_pickturnrulesempty() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -qx 'why: empty' <<<"$out" \
    || fail "with no ready candidate in the plan and control rules P2=off during the plan, the turn did not end empty: $out"
}

# Bug it catches (#3119): the commit compared a review follow-up's split parts by their entries alone, and `retry` of
# a part blocked twice moves its card's lines out and leaves its entry as it was, so the part was ready again and the
# follow-up started beside it. Here part cP of #7 (card $a, blocked, given back once before) and follow-up cU of #7 are
# in the plan; `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnpart() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/cards.jsonl" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" || fail "the retry of part cP's card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Bug it catches (#3929): planctl() compared startSeen and forced across all issues, so closing another issue (which
# drops it from startSeen) or forcing another issue (`control force`) after the plan refused the ready candidate #7
# with "a rule of the control record changed". Here #9 leaves startSeen and #8 is forced during the plan's GitHub
# read: #7 still starts, with one plan and one GitHub read.
t_pickturnother() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02 | jq -c '.body = "Depends on: #9"'), $(issue 9 2026-01-03)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  jq -c '.startSeen = [7, 8, 9]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" \
    || fail "startSeen was not seeded"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'c=$(ctl) && ctlput "$c" "$(jq -c ".startSeen -= [9]" <<<"$c")"; echo "drop: $?"
    locked control force 8 > /dev/null; echo "force: $?"' "$PTPLANS"
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^drop: 0$' <<<"$out" && grep -q '^force: 0$' <<<"$out" || fail "dropping #9 from startSeen or forcing #8 during the plan failed: $out"
  jq -e '(.startSeen | index(9) == null) and (.forced | index(8) != null)' "$ST/control.json" >/dev/null \
    || fail "control.json did not record #9 leaving startSeen and #8 forced: $(jq -c '{startSeen, forced}' "$ST/control.json")"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ "$(ppcount 7)" = 1 ] \
    || fail "with only #9 leaving startSeen and #8 forced after the plan, #7 did not start: started $(cat "$T/$CASE/started" 2>&1), picked $(ppcount 7): $out"
  [ "$(cat "$STUB/ghreads")" = 1 ] && [ "$(wc -l < "$T/$CASE/plans")" = 1 ] \
    || fail "the pick planned again after another issue left startSeen or was forced (GitHub read $(cat "$STUB/ghreads") times, plans $(wc -l < "$T/$CASE/plans")): $out"
}

# Bug it catches (#3929): holding the candidate's own issue after the plan must still refuse it even when planctl()
# ignores other issues' startSeen and forced changes, and pickempty() must still report the turn empty (not confuse
# "held" with a rule change). Here #7 is held during the plan's GitHub read: #7 is not started, the commit says it was
# held since the plan, and the turn ends empty.
t_pickturnownhold() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control hold 7 > /dev/null; echo "hold: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^hold: 0$' <<<"$out" || fail "control hold 7 during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] && grep -qF "#7: held since the pick's plan" <<<"$out" \
    || fail "#7, held after the plan, was not refused: started $(cat "$T/$CASE/started" 2>&1), picked $(ppcount 7): $out"
  grep -qx 'why: empty' <<<"$out" \
    || fail "with #7 held after the plan and nothing else ready, the turn did not end empty: $out"
}

# Bug it catches (#3929, E1): pickempty() asked planctl() with issue 0, so it missed a ready issue refused for its own
# forced or startSeen change after the plan and reported the turn empty instead of none. Here the dependency guard is
# off, #7 is the only ready issue, and `control force 7` runs during the plan's GitHub read: #7 is refused and the
# turn does not end empty.
t_pickturnownrule() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control force 7 > /dev/null; echo "force: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^force: 0$' <<<"$out" || fail "control force 7 during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && grep -qF "#7: a rule of the control record changed since the pick's plan" <<<"$out" \
    || fail "#7, forced after the plan, was not refused: started $(cat "$T/$CASE/started" 2>&1): $out"
  grep -q '^why: ' <<<"$out" && ! grep -qx 'why: empty' <<<"$out" \
    || fail "with #7 still ready after control force 7 during the plan, the turn ended empty (or gave no why): $out"
}

# Bug it catches (#3929): scoping planctl() to the candidate's own issue must still refuse the candidate when its own
# startSeen entry leaves or its own forced membership changes (added or removed), while still allowing startSeen to
# grow and ignoring another issue's startSeen or forced change. Leaving now can restore a covering wait
# for that issue alone. Joining now can only lift one.
t_pickturnownctl() {
  setup '[]'
  fx_in 'GHPLAN=$T/$CASE/plan; mkdir -p "$GHPLAN/reads"
    base=$(ctl | jq -c ".depGuard = false | .startSeen = [7, 8] | .forced = [7] | .now = [8]")
    printf "%s\n" "$base" > "$GHPLAN/reads/pick.ctl"
    c_drop=$(jq -c ".startSeen = [8]" <<<"$base")
    c_unforce=$(jq -c ".forced = []" <<<"$base")
    c_force9=$(jq -c ".forced = [7, 9]" <<<"$base")
    c_grow=$(jq -c ".startSeen = [7, 8, 9]" <<<"$base")
    c_other=$(jq -c ".startSeen = [7] | .forced = [7, 8]" <<<"$base")
    c_now=$(jq -c ".now = [9]" <<<"$base")
    echo "now: $(planctl "$c_now" 8)|$(planctl "$c_now" 7)|$(planctl "$c_now" 9)"
    echo "drop7: $(planctl "$c_drop" 7)"
    echo "drop7_for8: $(planctl "$c_drop" 8)"
    echo "unforce7: $(planctl "$c_unforce" 7)"
    echo "unforce7_for0: $(planctl "$c_unforce" 0)"
    echo "force9_for9: $(planctl "$c_force9" 9)"
    echo "force9_for7: $(planctl "$c_force9" 7)"
    echo "grow9_for9: $(planctl "$c_grow" 9)"
    echo "other_for7: $(planctl "$c_other" 7)"
    echo "other_for0: $(planctl "$c_other" 0)"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$out" = $'now: a rule of the control record changed||\ndrop7: a rule of the control record changed\ndrop7_for8: \nunforce7: a rule of the control record changed\nunforce7_for0: \nforce9_for9: a rule of the control record changed\nforce9_for7: \ngrow9_for9: \nother_for7: \nother_for0: ' ] \
    || fail "planctl() did not scope startSeen, forced and now to the candidate's own issue: $out"
}

# Bug it catches (#3929): in a single turn, REDFIRST (main-red), urgent, NOWONLY (now list), and the regular queue
# each built their own plan instead of sharing one base plan, wasting planning time while keeping the same order.
# Here cap is 4 with a main-red entry, retried urgent #7, now #8, and queued #9: all four start in order
# (0, 7, 8, 9) from one single plan.
t_pickturnshare() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  loop control cap 4 > /dev/null && loop control now 8 > /dev/null || fail "cap 4 or control now 8 was refused"
  jq -cn '{card: "c20261031T000000-main-7", issue: 7, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#7 retried lines not written"
  jq -cn '{reds: [{sha: "deadbeef0000", cases: [{case: "a.test.sh: t", file: "a.test.sh"}], card: null}]}' > "$ST/mainred.json" || fail "mainred.json not written"
  fx_in "$PTPLANS"'
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    overlap() { OVL=$1; }
    asking=1 urgent="[7]" red="deadbeef0000" redtc="" building=0 others=0 cap=4 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json") ONLY=""
    self= why= blockrun=0 rev=0 tst=0 said=
    declare -A mine=()
    turnpicks; wait
    echo "order: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"
    echo "plans: $(wc -l < "$T/$CASE/plans" 2>/dev/null || echo 0)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'order: 0 7 8 9' <<<"$out" \
    || fail "turnpicks did not start main-red, urgent, now, and queue in order (0 7 8 9): $out"
  grep -qx 'plans: 1' <<<"$out" \
    || fail "turnpicks did not share one plan across main-red, urgent, now, and queue: $out"
}

# Bug it catches (#3929 D5): when a card ended while a plan was ready, the next pick threw away the ready plan and
# rebuilt a new plan instead of committing from it (and passing over stale candidates to try the next one at once).
# Here a ready plan is built while #7 is running (so #8, #9, #10 are ready). Then #7 lands (card ends) and #8 is
# held (stale candidate in the ready plan). The next turnpicks() must pass over #8 and commit #9 and #10 directly
# from the ready plan with 0 new plans built.
t_pickturnready() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04)]"
  loop control cap 2 > /dev/null || fail "cap 2 was refused"
  fx_in 'append "$(line c20261221T000000-main-7 7 picked ok "{\"title\":\"title 7\"}")"
    i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    planreadyhas || { echo "no ready plan"; exit 1; }
    # Card #7 ends while the ready plan is ready; #8 is held (stale candidate); next issue read has a newer readAt.
    append "$(line c20261221T000000-main-7 7 landed ok "{\"sha\":\"$(git -C "$R" rev-parse HEAD)\",\"product\":false}")"
    locked control hold 8 > /dev/null || { echo "hold 8 failed"; exit 1; }
    i2=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:05Z\"})" "$STUB/issues.json")
    '"$PTPLANS"'
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    overlap() { OVL=$1; }
    asking=1 urgent="" red="" redtc="" building=0 others=0 cap=2 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues="$i2" ONLY=""
    self= why= blockrun=0 rev=0 tst=0 said=
    declare -A mine=()
    turnpicks; wait
    echo "started: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"
    echo "plans: $(wc -l < "$T/$CASE/plans" 2>/dev/null || echo 0)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'started: 9 10' <<<"$out" \
    || fail "next pick did not pass over held #8 and commit #9 and #10 from the ready plan: $out"
  grep -qx 'plans: 0' <<<"$out" \
    || fail "next pick rebuilt a plan instead of committing from the ready plan: $out"
}

# Bug it catches (#3929): planbg() ran concurrent rebuilds or dropped triggers arriving mid-build, or failed to
# trigger on card end, release, or issue list change; planbgstop() must also stop an active planner cleanly.
t_pickturnbg() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  issue 9 2026-01-03 > "$STUB/issue9.json" || fail "issue9.json not written"
  local lim; lim=$(loadlimit 10)
  fx_in 'i=$(cat "$STUB/issues.json"); printf "%s\n" "$i" > "$ISSUES"
    planreadybuild "" "" "$i" "$(ctl)" || exit 1
    mkfifo "$STUB/inb" "$STUB/gob"; exec {inb}<> "$STUB/inb"
    planreadybuild() {
      local n c
      exec {flk}>>"$T/$CASE/conc.lock"; flock "$flk"
      c=$(( $(cat "$T/$CASE/conc" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$T/$CASE/conc"
      echo "$c" >> "$T/$CASE/conc.log"
      flock -u "$flk"; exec {flk}>&-
      n=$(( $(cat "$T/$CASE/builds" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/$CASE/builds"
      if [ "$n" = 1 ]; then exec 3<> "$STUB/gob"; printf "in\n" 1<> "$STUB/inb"; read -r -t '"$lim"' -u 3 _; fi
      exec {flk}>>"$T/$CASE/conc.lock"; flock "$flk"
      c=$(( $(cat "$T/$CASE/conc") - 1 )); echo "$c" > "$T/$CASE/conc"
      flock -u "$flk"; exec {flk}>&-
      return 0
    }
    now=running nopack="" new="" ONLY="" pct="" planner=""
    planbg
    read -r -t '"$lim"' -u "$inb" _ || { echo "first build did not start"; exit 1; }
    planbg # trigger while first build is running: must not spawn a second worker
    printf "go\n" 1<> "$STUB/gob"
    wait "$planner"
    echo "builds: $(cat "$T/$CASE/builds")"
    echo "maxconc: $(sort -n "$T/$CASE/conc.log" | tail -n 1)"
    # Verify turnopen/turnended/turnask trigger planbg on release, card end, and issue list change.
    : > "$T/$CASE/bgcalls"
    planbg() { echo call >> "$T/$CASE/bgcalls"; }
    declare -A mine=() took=() ranon=() kids=() shuts=()
    serve=1 pusher="" prober="" keeper="" fixer="" taker="" asker="" rtried=0 ttook=0 atried=0 ktried=0
    sampled=$SECONDS old="" due="" nocli="" mhold="" bhold="" guard="" lim="" base=1 cap=1
    told="" htold="" wtold="" tried="" triedat=0 owed="" now=running nopack="" new="" runcards="" runseen=""
    issues="$i" ctl=$(ctl) planctl_prev="$ctl"
    planrel_prev=$(planctlsig "$ctl")
    planiss_prev=$(jq -c "map(del(.readAt))" <<<"$i" | p_sha256)
    locked control hold 7 > /dev/null
    turnopen
    locked control release 7 > /dev/null
    turnopen
    echo "after_rel: $(wc -l < "$T/$CASE/bgcalls")"
    jq -c --slurpfile n "$STUB/issue9.json" ". + \$n" "$STUB/issues.json" > "$ISSUES"
    building=0 others=0 urgent="" red="" redtc="" running=0 inuse=0 asking=""
    turnask
    echo "after_iss: $(wc -l < "$T/$CASE/bgcalls")"
    # Simulate a card in mine ending.
    ( exit 0 ) & p=$!; wait "$p" 2>/dev/null || :
    mine[$p]="c20261221T000000-main-7 7"
    turnended
    echo "after_end: $(wc -l < "$T/$CASE/bgcalls")"
    # Verify planbgstop terminates an active planner.
    mkfifo "$STUB/hold"; exec {hfd}<> "$STUB/hold"
    read -r -u "$hfd" _ & planner=$!
    planbgstop
    exec {hfd}>&-
    echo "stopped: $([ -z "$planner" ] && echo yes || echo no)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'builds: 2' <<<"$out" && grep -qx 'maxconc: 1' <<<"$out" \
    || fail "planbg did not serialize two builds with max concurrency 1: $out"
  grep -qx 'after_rel: 2' <<<"$out" && grep -qx 'after_iss: 3' <<<"$out" && grep -qx 'after_end: 4' <<<"$out" \
    || fail "release, issue list change, or card end did not trigger planbg: $out"
  grep -qx 'stopped: yes' <<<"$out" || fail "planbgstop did not clear planner: $out"
}

# Bug it catches (#3929, E2): an empty ready plan was adopted again after retry, tcadd(), or a far-repo wait made a
# card ready without changing issue numbers or the control record. Each must reject the empty ready plan.
t_pickturnreadyempty() {
  setup "[$(issue 7 2026-01-01)]"
  mkfifo "$STUB/ingh" "$STUB/go"
  ppgh ':'
  fx_in 'append "$(line c20261221T000000-main-7 7 picked ok "{\"title\":\"title 7\"}")"
    append "$(line c20261221T000000-main-7 7 blocked ok "{\"reason\":\"build failed\"}")"
    i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    d=$T/$CASE/dest
    planreadyget "$d" "" "$i" "$c" && echo "unchanged: ok" || echo "unchanged: no"
    # retry moves #7 lines out of STATE into RETRIED without changing issue numbers or ctl.
    retry 7 > /dev/null || { echo "retry failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_retry: ok" || echo "after_retry: no"
    # Rebuild empty plan after blocking #7 again, then queue a card via tcadd().
    append "$(line c20261221T000000-main-7 7 picked ok "{\"title\":\"title 7\"}")"
    append "$(line c20261221T000000-main-7 7 blocked ok "{\"reason\":\"build failed\"}")"
    planreadybuild "" "" "$i" "$c" || { echo "readybuild2 failed"; exit 1; }
    tcadd "" "queued card" "body text" "" > /dev/null || { echo "tcadd failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_tcadd: ok" || echo "after_tcadd: no"
    # Rebuild with a card waiting on another repository (far-repo issue closing changes no local file).
    jq -n "{cards: [{id: \"cF\", file: null, title: \"far\", body: \"Depends on: other/repo#5\", label: \"Card\", held: false, card: null}]}" > "$TACARDS"
    planreadybuild "" "" "$i" "$c" || { echo "readybuild3 failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_far: ok" || echo "after_far: no"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'unchanged: ok' <<<"$out" || fail "unchanged empty ready plan was not adopted: $out"
  grep -qx 'after_retry: no' <<<"$out" || fail "empty ready plan was adopted after retry 7: $out"
  grep -qx 'after_tcadd: no' <<<"$out" || fail "empty ready plan was adopted after tcadd(): $out"
  grep -qx 'after_far: no' <<<"$out" || fail "empty ready plan was adopted with a far-repo wait: $out"
}

# Bug it catches (#3929, E3): with an untaken candidate, planreadyget() skipped control comparison and turnopen()'s
# planrel_prev left out rules, depGuard, forced, and order, so a rule change or control force left a ready plan that
# refused its own candidate at every turn.
t_pickturnreadyctl() {
  setup "[$(issue 7 2026-01-01 P2), $(issue 8 2026-01-02 | jq -c '.body = "Depends on: #9"'), $(issue 9 2026-01-03)]"
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  fx_in 'i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    d=$T/$CASE/dest
    s0=$(planctlsig "$c")
    locked control rules P2=off > /dev/null || { echo "rules failed"; exit 1; }
    c1=$(ctl); s1=$(planctlsig "$c1")
    planreadyget "$d" "" "$i" "$c1" && echo "after_rules: ok" || echo "after_rules: no"
    echo "sig_rules: $([ "$s0" != "$s1" ] && echo changed || echo same)"
    locked control rules P2=on > /dev/null && locked control force 7 > /dev/null || { echo "force failed"; exit 1; }
    c2=$(ctl); s2=$(planctlsig "$c2")
    planreadyget "$d" "" "$i" "$c2" && echo "after_force: ok" || echo "after_force: no"
    echo "sig_force: $([ "$s0" != "$s2" ] && echo changed || echo same)"
    # Verify turnpicks() builds a fresh plan and starts #7 after control force 7.
    '"$PTPLANS"'
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    overlap() { OVL=$1; }
    asking=1 urgent="" red="" redtc="" building=0 others=0 cap=1 left=1 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl="$c2" issues="$i" ONLY=""
    self= why= blockrun=0 rev=0 tst=0 said=
    declare -A mine=()
    turnpicks; wait
    echo "started: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"
    echo "plans: $(wc -l < "$T/$CASE/plans" 2>/dev/null || echo 0)"
    locked control order 8 7 > /dev/null || { echo "order failed"; exit 1; }
    c3=$(ctl); s3=$(planctlsig "$c3")
    echo "sig_order: $([ "$s2" != "$s3" ] && echo changed || echo same)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'after_rules: no' <<<"$out" && grep -qx 'sig_rules: changed' <<<"$out" \
    || fail "control rules P2=off did not invalidate ready plan or planctlsig: $out"
  grep -qx 'after_force: no' <<<"$out" && grep -qx 'sig_force: changed' <<<"$out" \
    || fail "control force 7 did not invalidate ready plan or planctlsig: $out"
  grep -qx 'sig_order: changed' <<<"$out" || fail "control order did not change planctlsig: $out"
  grep -qx 'started: 7' <<<"$out" && grep -qx 'plans: 1' <<<"$out" \
    || fail "turnpicks did not rebuild and start #7 after control force 7: $out"
}

# Bug it catches (#3929, E4): after a wake (PLANONLY=1), a NOWONLY pick with PICKBASE set committed on the kept plan
# instead of planning its own, so an issue that `control now` released from a hold lost its place to the queue.
t_pickturnwakenow() {
  setup "[$(issue 8 2026-01-01), $(issue 9 2026-01-02), $(issue 12 2026-01-03)]"
  loop control hold 12 > /dev/null && loop control cap 2 > /dev/null || fail "hold 12 or cap 2 was refused"
  fx_in 'i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    cardsbusy() {
      building=${#mine[@]}; inuse=$building
      if [ "${did_wake:-}" != 1 ]; then did_wake=1; locked control now 12 > /dev/null; nudged=$((nudged + 1)); fi
    }
    overlap() { OVL=$1; }
    asking=1 urgent="" red="" redtc="" building=0 others=0 cap=2 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl="$c" issues="$i" ONLY=""
    self= why= blockrun=0 bhold="" idles=0 rev=0 tst=0 said= nudged=0 ISSUESWOKE=0 did_wake=0
    declare -A mine=()
    turnpicks; wait
    echo "order: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'order: 8 12' <<<"$out" \
    || fail "after wake and control now 12 releasing a hold, #12 did not start ahead of #9: $out"
}

# Bug it catches (#3929, E5): planreadyget() counted every row in pick.tc as an untaken candidate even after took
# listed c:<id>, so a taken card kept the plan from checking local inputs (tcadd) or control changes (control force).
t_pickturnreadytc() {
  setup "[$(issue 8 2026-01-01 | jq -c '.body = "Depends on: #9"'), $(issue 9 2026-01-02)]"
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  fx_in 'tcadd "" "only card" "body text" "" > /dev/null || { echo "tcadd failed"; exit 1; }
    i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    d=$T/$CASE/dest; id=$(cat "$PICKREADY/ready.ptr")
    cid=$(jq -r ".cards[0].id" "$TACARDS")
    planreadyget "$d" "" "$i" "$c" && echo "before_take: ok" || echo "before_take: no"
    # Mark cA taken and add a new card with ctl unchanged: isolates E5 (if cA still counted as untaken, inputs are skipped).
    printf "c:%s\n" "$cid" >> "$PICKREADY/$id/took"
    tcadd "" "second card" "body text" "" > /dev/null || { echo "tcadd2 failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_take_tcadd: ok" || echo "after_take_tcadd: no"
    locked control force 8 > /dev/null || { echo "force 8 failed"; exit 1; }
    c2=$(ctl)
    planreadyget "$d" "" "$i" "$c2" && echo "after_take_force: ok" || echo "after_take_force: no"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'before_take: ok' <<<"$out" || fail "ready plan with untaken card cA was not adopted: $out"
  grep -qx 'after_take_tcadd: no' <<<"$out" || fail "taken card cA still counted as untaken candidate after tcadd (ctl unchanged): $out"
  grep -qx 'after_take_force: no' <<<"$out" || fail "taken card cA still counted as untaken candidate after control force 8: $out"
}

# Bug it catches (E4, ha13a6175dee0): planreadyget() checked rulek and dropped startSeen but not dropped held entries
# or added now entries (and planctlsig() omitted now), so a control now 12 or control release 12 before the turn
# started adopted the stale ready plan holding #8 and #9 and let #12 lose its place.
t_pickturnreadynow() {
  setup "[$(issue 8 2026-01-01), $(issue 9 2026-01-02), $(issue 12 2026-01-03)]"
  loop control hold 12 > /dev/null && loop control cap 1 > /dev/null || fail "hold 12 or cap 1 was refused"
  fx_in 'i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    d=$T/$CASE/dest; s0=$(planctlsig "$c")
    locked control release 12 > /dev/null || { echo "release failed"; exit 1; }
    c_rel=$(ctl)
    planreadyget "$d" "" "$i" "$c_rel" && echo "after_release: ok" || echo "after_release: no"
    locked control hold 12 > /dev/null || { echo "rehold failed"; exit 1; }
    c_h=$(ctl); s_h=$(planctlsig "$c_h")
    planreadybuild "" "" "$i" "$c_h" || { echo "readybuild2 failed"; exit 1; }
    locked control now 12 > /dev/null || { echo "now 12 failed"; exit 1; }
    c_now=$(ctl); s_now=$(planctlsig "$c_now")
    planreadyget "$d" "" "$i" "$c_now" && echo "after_now: ok" || echo "after_now: no"
    echo "sig_now: $([ "$s_h" != "$s_now" ] && echo changed || echo same)"
    # Verify unheld control now also changes planctlsig and invalidates a ready plan.
    locked control hold 8 > /dev/null || true
    locked control release 8 > /dev/null || true
    c_u=$(ctl); s_u=$(planctlsig "$c_u")
    planreadybuild "" "" "$i" "$c_u" || { echo "readybuild3 failed"; exit 1; }
    locked control now 9 > /dev/null || { echo "now 9 failed"; exit 1; }
    c_u2=$(ctl); s_u2=$(planctlsig "$c_u2")
    planreadyget "$d" "" "$i" "$c_u2" && echo "after_unheld_now: ok" || echo "after_unheld_now: no"
    echo "sig_unheld_now: $([ "$s_u" != "$s_u2" ] && echo changed || echo same)"
    # Verify turnpicks starts #12 ahead of #8 when control now 12 arrives before the turn starts (clear now 9 first).
    jq -c ".now = [] | .nowAt = {}" "$CONTROL" > "$CONTROL.new" && mv -f "$CONTROL.new" "$CONTROL"
    locked control hold 12 > /dev/null || true
    c_t=$(ctl); planreadybuild "" "" "$i" "$c_t" || { echo "readybuild4 failed"; exit 1; }
    locked control now 12 > /dev/null || { echo "now 12 t failed"; exit 1; }
    '"$PTPLANS"'
    cardrun() { mine[$2]="$2 $2"; echo "$2" >> "$T/$CASE/started"; }
    cardsbusy() { building=${#mine[@]}; inuse=$building; }
    overlap() { OVL=$1; }
    asking=1 urgent="" red="" redtc="" building=0 others=0 cap=1 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues="$i" ONLY=""
    self= why= blockrun=0 bhold="" idles=0 rev=0 tst=0 said= runcards=""
    declare -A mine=()
    turnpicks; wait
    echo "started: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'after_release: no' <<<"$out" || fail "ready plan was adopted after control release 12: $out"
  grep -qx 'after_now: no' <<<"$out" || fail "ready plan was adopted after control now 12: $out"
  grep -qx 'sig_now: changed' <<<"$out" || fail "control now 12 did not change planctlsig: $out"
  grep -qx 'after_unheld_now: no' <<<"$out" || fail "ready plan was adopted after unheld control now 9: $out"
  grep -qx 'sig_unheld_now: changed' <<<"$out" || fail "unheld control now 9 did not change planctlsig: $out"
  grep -qx 'started: 12' <<<"$out" || fail "turnpicks did not start #12 ahead of #8 after control now 12 before the turn: $out"
}

# Bug it catches (E2, hfa354cee9400): planreadyget() skipped local input checks whenever the ready plan held an
# untaken candidate, so retry 7 (updating RETRIED) or tcadd() (updating TACARDS) did not invalidate the plan and
# hid the newly ready urgent or Tests page card indefinitely.
t_pickturnreadyretry() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  fx_in 'append "$(line c20261221T000000-main-7 7 picked ok "{\"title\":\"title 7\"}")"
    append "$(line c20261221T000000-main-7 7 blocked ok "{\"reason\":\"build failed\"}")"
    i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    planreadybuild "" "" "$i" "$c" || { echo "readybuild failed"; exit 1; }
    d=$T/$CASE/dest
    planreadyget "$d" "" "$i" "$c" && echo "before_retry: ok" || echo "before_retry: no"
    retry 7 > /dev/null || { echo "retry 7 failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_retry: ok" || echo "after_retry: no"
    # Rebuild with #8 untaken, then add a Tests page card via tcadd() (changes TACARDS only).
    planreadybuild "" "" "$i" "$c" || { echo "readybuild2 failed"; exit 1; }
    tcadd "" "queued card" "body text" "" > /dev/null || { echo "tcadd failed"; exit 1; }
    planreadyget "$d" "" "$i" "$c" && echo "after_tcadd: ok" || echo "after_tcadd: no"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'before_retry: ok' <<<"$out" || fail "unchanged non-empty ready plan was not adopted: $out"
  grep -qx 'after_retry: no' <<<"$out" || fail "non-empty ready plan was adopted after retry 7: $out"
  grep -qx 'after_tcadd: no' <<<"$out" || fail "non-empty ready plan was adopted after tcadd(): $out"
}
