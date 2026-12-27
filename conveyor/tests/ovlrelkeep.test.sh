#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the same-file check (overlap(), relkeepout(), lib/pick.sh) and the pick after it on released outside
# issues: reading edit history before taking the records' lock ($STATE, #3201), keeping the owner's yes across the
# check's own Depends on line, and re-judging when an outside issue is edited or re-released while the check runs. Each
# case calls overlap() or turnpick(), the real callers.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# An empty belt skipped both the only ready card and each single-slot issue, including replacements.
t_ovlemptybelt() {
  setup "[$(issue 5 2000-01-01T00:00:00Z P1),$(issue 6 2000-01-02T00:00:00Z P1),$(issue 7 2000-01-03T00:00:00Z P1)]"
  # A second landing must invalidate both cached answers even though the belt is empty again.
  landed 11 > "$ST/cards.jsonl"
  landed 12 > "$STUB/landing"
  mkdir -p "$ST/testactions" && jq -cn '{cards:[{id:"cQ",card:null,title:"Queued",body:"Same fix",time:"2026-11-01T00:00:01Z",label:"Card"}]}' > "$ST/testactions/cards.json" || fail "queue cQ"
  export CONVEYOR_OVERLAP_CMD='echo NONE
    if [ -f "$STUB/landing" ]; then cat > "$STUB/first"; exit 0; fi
    while read -r id rest; do
      case $id in "#5"|"#6"|cQ) echo "$id OUTCOME complete BY #12: same fix" ;; esac
    done'
  fx_in 'cd "$R" && declare -A mine=() ranon=()
    cardrun() { echo "started $1"; }
    asking=1 urgent= red= building=0 cap=1 left=-1 pct= running=0 serve=1 pusher= started=0
    ctl=$(ctl) issues=$(asked) waits= picked=
    overlap "$issues" "" "$ctl" 1 && grep -q "^#5 " "$STUB/first" && grep -q "^cQ " "$STUB/first" || exit 1
    cat "$STUB/landing" >> "$ST/cards.jsonl" && mv "$STUB/landing" "$STUB/landed" || exit 1
    turnpick || exit 1
    wait'
  [ "$RC" = 0 ] && jq -es '[.[] | select(.step=="picked") | .issue] == [7]' "$ST/cards.jsonl" >/dev/null &&
    jq -es '[.[].verdicts[] | select(.did=="held") | .target] | sort == ["#5","#6","cQ"]' "$ST/overlap.jsonl" >/dev/null ||
    fail "one slot should hold cQ, #5 and #6 and start #7: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# A prior Depends on line must not suppress a fresh outcome check when that work lands.
t_ovldependedland() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P1),$(issue 6 2000-01-02T00:00:00Z P1)]"
  ghedits
  landed 4 | jq -c '.step = "picked" | .sha = ""' > "$ST/cards.jsonl"
  export CONVEYOR_OVERLAP_CMD='echo "#6 DEPENDS #4: conveyor/lib/pick.sh"'
  fx_in 'cd "$R" && is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" &&
    grep -q "Depends on: #4" "$STUB/issues.json" && landed 4 >> "$ST/cards.jsonl" &&
    CONVEYOR_OVERLAP_CMD="echo NONE; echo \"#6 OUTCOME complete BY #4: same fix\"" &&
    is=$(asked) && overlap "$is" "" "$c"'
  [ "$RC" = 0 ] && jq -e '.held == [6] and .covered["6"].sha == "abc"' "$ST/control.json" >/dev/null ||
    fail "#6 was not held after its dependency landed: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# #4's card on the belt and #6 queued, which the judgement says changes the file #4's card changes; then overlap() with
# <commands before> it. Each gh call is logged to $STUB/ghcalls, with "locked" first when $STATE was locked then.
ovlkeep() { # <commands before overlap()> [<command during judgement>]
  ctl dep-guard off >/dev/null
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' "${2:-:} >/dev/null || exit 1" 'echo "#6 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in "$1"'
    gh() { if flock -n "$STATE" true; then echo "free $*"; else echo "locked $*"; fi >> "$STUB/ghcalls"; command gh "$@"; }
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c"'
  unset CONVEYOR_OVERLAP_CMD
}
# The kept text of #6 is its body with the check's line, its place was read of GitHub (gh api graphql) and kept, the
# released entry has the new text's sum, and no gh call ran under the lock.
ovlkept() { # <what the case did>
  local b6 s6
  b6=$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json"); s6=$(printf '%s' "$b6" | sha256sum | cut -d' ' -f1)
  [ "$RC" = 0 ] && [ "$b6" = $'body of 6\nDepends on: #4' ] && [ "$(cat "$ST/released-bodies/6.md" 2>/dev/null)" = "$b6" ] \
    && [ -s "$ST/released-bodies/6.rev" ] && [ "$(jq -r '.released["6"].sum' "$C")" = "$s6" ] \
    || fail "overlap() (exit $RC), $1: #6's body '$b6', kept '$(cat "$ST/released-bodies/6.md" 2>/dev/null)' at place '$(cat "$ST/released-bodies/6.rev" 2>/dev/null)', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
  grep -q '^free api graphql' "$STUB/ghcalls" && ! grep -q '^locked' "$STUB/ghcalls" \
    || fail "overlap() $1: the history was not read, or gh ran under the records' lock: $(cat "$STUB/ghcalls" 2>/dev/null)"
}
# A missing answer file hid the timeout and logged a refusal for a line that never arrived.
t_ovlnoanswer() {
  startsetup; add "$(issue 6 2000-01-01T00:00:00Z P0)"; readopen
  ovlkeep 'unset CONVEYOR_OVERLAP_CMD
    askmodel() { return 124; }'
  [ "$RC" = 0 ] && grep -q 'exit 124; 124 is the .*s timeout' "$T/$CASE/run.out" &&
    jq -e '.rc == 124 and .refused == [] and (.error | contains("exit 124"))' "$ST/overlap.jsonl" >/dev/null \
    || fail "missing answer obscured the timeout: $(cat "$T/$CASE/run.out")"
}
# A now request during judgement must prevent the check from adding a dependency.
t_ovlnowduring() {
  local now
  startsetup; add "$(issue 6 2000-01-01T00:00:00Z P0)"; readopen
  now=$(printf '%q ' env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control now 6)
  ovlkeep : "$now"
  [ "$RC" = 0 ] && jq -e '.now == [6]' "$C" >/dev/null || fail "control now 6 during the check failed: $(cat "$T/$CASE/run.out")"
  jq -e 'any(.[]; .number == 6 and .body == "body of 6")' "$STUB/issues.json" >/dev/null \
    && ! grep -Eq 'issue (edit|comment) 6 ' "$STUB/ghcalls" \
    || fail "the same-file check made #6 wait on #4 after it joined now: $(cat "$STUB/ghcalls")"
}
# A release during a read must not let the old answer hold the approved text as a later edit.
t_savedrelease() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"
  readopen
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'eval "real_$(declare -f openissues)"
    openissues() {
      real_openissues "$@" || return 1
      [ "$1" = "$FIELDS" ] || return 0
      jq "map(if .number == 5 then .body = \"approved edit\" else . end)" "$STUB/issues.json" > "$STUB/i" &&
        mv "$STUB/i" "$STUB/issues.json" && locked control release 5 >/dev/null
    }
    asked >/dev/null && issuesaved && locked pick "" "" "$issues" "$(ctl)"'
  [ "$RC" = 0 ] && [ "$(cat "$ST/released-bodies/5.md")" = "approved edit" ] &&
    jq -e '.held == [] and .released["5"].changed == null' "$C" >/dev/null ||
    fail "the pick held #5 again after release during the read: $(cat "$C" "$T/$CASE/run.out")"
}

# #6 opened by n6 and released. Bug: relkeep() read the history under the records' lock, so every card waited on GitHub.
t_ovlrelkeepout() {
  startsetup; add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6)"; readopen; ctl release 6 >/dev/null
  ovlkeep :
  ovlkept 'on released #6'
}
# #6 opened by the collaborator c6 while collaborators start in Queue, with no release when relkeepout() reads the
# record; the owner's release of its text, the real `conveyor.sh control release 6` as the Board's "Remove the label
# and queue it" runs it (CONVEYOR_UNLABELED, with the Board's GitHub snapshot, CONVEYOR_GITHUB, read before the check
# wrote its line), ends after that read and before relkeepout() takes the lock for relkeep(): the entry {at, sum} now
# asks for the place, which was not read. Bug: relkeep() then read the history under the lock.
t_ovlrelkeepflip() {
  local rel
  startsetup; ctl start collaborator queue >/dev/null || fail "collaborators cannot start in Queue"
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" COLLABORATOR c6)"; readopen
  mkdir -p "$T/$CASE/boardgh" && loop github "$T/$CASE/boardgh" >/dev/null 2>&1 && [ -s "$T/$CASE/boardgh/issues" ] || fail "no GitHub snapshot for the Board's release"
  rel=$(printf '%q ' env CONVEYOR_UNLABELED=1 CONVEYOR_GITHUB="$T/$CASE/boardgh" CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control release 6)
  ovlkeep 'eval "$(declare -f locked | sed "1s/^locked /lockedreal /")"
    locked() {
      if [ "$1" = relkeep ] && [ ! -e "$STUB/flip" ]; then : > "$STUB/flip"; '"$rel"' >/dev/null || return 1; fi
      lockedreal "$@"; }'
  [ -e "$STUB/flip" ] || fail "the release was not written before relkeep()'s lock: $(cat "$T/$CASE/run.out")"
  ovlkept 'with #6 released between its read of the record and the lock'
}
# The same-file check (overlap()) and the pick after it, as turnpick() (lib/run.sh) calls them with the same issues and
# record: #4's card is on the belt; #5 (P0, opened by n5, released) was changed by n9 since, and #6 (P1) changes the
# same file as #4's card (the judgement says so of #6 alone). The check judges #6, the issue the pick takes once it
# holds #5 again, so #6 waits on #4 and nothing is picked. Bug: the check judged #5 under the record read before the
# hold, the pick then held #5 and started #6 beside #4's card unchecked.
t_startoutovl() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P0)" NONE n5),$(issue 6 2000-01-02T00:00:00Z P1)"; readopen; ctl release 5 >/dev/null
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  jq -c 'map(if .number == 5 then .body = "new text" | .editor = "n9" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  printf '%s\n' 'n=$(sed -n "/^# The queued issues$/{n;p;q}" | grep -oE "^#[0-9]+"); echo "$n" >> "$STUB/judged"' \
    'if [ "$n" = "#6" ]; then echo "#6 DEPENDS #4: conveyor/lib/pick.sh"; else echo NONE; fi' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in 'is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" && locked pick "" "" "$OVL" "$c"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6' ] && [ "$(picks)" = "4 " ] && [ "$(jq -c .held "$C")" = '[5]' ] \
    || fail "overlap then pick (exit $RC): judged '$(cat "$STUB/judged" 2>/dev/null)', picked '$(picks)', held $(jq -c .held "$C"); $(cat "$T/$CASE/run.out")"
}
# The loop's turn (turnpick(), lib/run.sh, as run() calls it): #4's card on the belt, the cap 4, so three free slots;
# cardrun() is stubbed to say what it was given, as the card's run is not under test. The turn's start is <commands>;
# <cards being built> (1 when not given) takes slots of the cap; <urgent> (none when not given) is the issues a card on
# the belt waits on, as a JSON array, which turnpick() picks first and again once the regular pick takes nothing.
ovlturn() { # <commands> [<cards being built>] [<the issue a card on the belt waits on (urgent)>]
  fx_in "$1"'; cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }
    asking=1 urgent='"${3:-}"' red= building='"${2:-1}"' cap=4 left=-1 pct= running=0 serve=1 pusher= started=0 ctl=$(ctl) issues=$(asked)
    waits= picked=; turnpick; echo "turnpick $? waits=$waits"; wait'
}
# The same-file check's own Depends on line keeps the owner's yes (relkeep(), lib/pick.sh): #4's card is on the belt;
# #6 and #8 (P0, opened by n6 and n8, released) come before #7 (P1); the dependency guard is off and #6 forced. The
# judgement says both change the file #4's card changes, and n9 changes #8's text while the check runs; one of the three
# judged has no dependency added, so the turn picks. Bugs: the pick holds #6 again for the engine's own line and starts
# #7 with no same-file check (the forced #6 is no longer first); or #8, changed by n9, keeps its yes because the
# engine's line moved its sum.
t_startoutovldep() {
  startsetup
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6),$(out "$(issue 8 2000-01-01T00:00:00Z P0)" NONE n8),$(issue 7 2000-01-02T00:00:00Z P1)"
  readopen; ctl release 6 8 >/dev/null; ctl dep-guard off >/dev/null; ctl force 6 >/dev/null
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    'jq -c "map(if .number == 8 then .body = \"n9 text\" | .editor = \"n9\" else . end)" "$STUB/issues.json" > "$STUB/i.j" && mv "$STUB/i.j" "$STUB/issues.json"' \
    'printf "%s\n" "#6 DEPENDS #4: conveyor/lib/pick.sh" "#8 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  ovlturn :
  b6=$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json")
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6 #8 #7 ' ] && [ "$b6" = $'body of 6\nDepends on: #4' ] \
    || fail "the turn with three free slots (exit $RC): judged '$(cat "$STUB/judged" 2>/dev/null)', #6's body '$b6'; $(cat "$T/$CASE/run.out")"
  grep -qx 'started 6' "$T/$CASE/run.out" && [ "$(picks)" = "4 6 " ] && [ "$(jq -c '[.held, .released["6"].sum == $s6, (.released["8"].changed | type)]' --arg s6 "$(printf '%s' "$b6" | sha256sum | cut -d' ' -f1)" "$C")" = '[[8],true,"string"]' ] \
    || fail "after the check added Depends on: #4 to #6 and #8 (n9 changed #8 meanwhile), the pick started '$(picks)', and the record is $(cat "$C"); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$ST/released-bodies/6.md")" = "$b6" ] && [ "$(cat "$ST/released-bodies/8.md")" = 'body of 8' ] \
    || fail "the kept texts are not #6's with its new line and #8's as released: $(head "$ST"/released-bodies/*.md)"
}
# As t_startoutovldep, but #6 was released with its Depends on: #4 line already in its text, and the judgement names #6
# alone (#7, the other issue judged, has no clash). depends() writes nothing. Bug: the check added the line a second
# time to the issues the pick reads, so the pick held #6 again for an edit no one made and started #7.
t_startoutovlhad() {
  startsetup
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0 | jq -c '.body = "body of 6\nDepends on: #4"')" NONE n6),$(issue 7 2000-01-02T00:00:00Z P1)"
  readopen; ctl release 6 >/dev/null; ctl dep-guard off >/dev/null; ctl force 6 >/dev/null
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    'echo "#6 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  s6=$(jq -c '.released["6"].sum' "$C")
  ovlturn :
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6 #7 ' ] && grep -qx 'started 6' "$T/$CASE/run.out" && [ "$(picks)" = "4 6 " ] \
    && [ "$(jq -c '[.held, .released["6"].sum]' "$C")" = "[[],$s6]" ] && [ "$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json")" = $'body of 6\nDepends on: #4' ] \
    || fail "the turn (exit $RC) after the check named #6, whose text has Depends on: #4 already: judged '$(cat "$STUB/judged" 2>/dev/null)', started '$(picks)', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
}
# As t_startoutovldep, with the cards of #4 and #5 on the belt, so two free slots: the check judges #6 (P0, released,
# forced) and #7 (P1), not #9 (P1, opened after #7). While it runs, n6 adds Depends on: #9 to #6's text; the judgement
# names #6, so depends() writes #4 into that line. Bug: the pick read the written text, held #6 again, and started
# unjudged #9 ahead of #7, as an issue another one waits on comes first (upnext's named).
t_startoutovlnew() {
  startsetup
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6),$(issue 7 2000-01-02T00:00:00Z P1),$(issue 9 2000-01-03T00:00:00Z P1)"
  readopen; ctl release 6 >/dev/null; ctl dep-guard off >/dev/null; ctl force 6 >/dev/null
  printf '%s\n' '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"c1-5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    'jq -c "map(if .number == 6 then .body = \"body of 6\nDepends on: #9\" | .editor = \"n6\" else . end)" "$STUB/issues.json" > "$STUB/i.j" && mv "$STUB/i.j" "$STUB/issues.json"' \
    'echo "#6 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  ovlturn : 2
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6 #7 ' ] && grep -qx 'started 7' "$T/$CASE/run.out" && [ "$(picks)" = "4 5 7 " ] \
    && [ "$(jq -c .held "$C")" = '[6]' ] && [ "$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json")" = $'body of 6\nDepends on: #9, #4' ] \
    || fail "the turn with two free slots (exit $RC), n6 adding Depends on: #9 to #6 while the check ran: judged '$(cat "$STUB/judged" 2>/dev/null)', started '$(picks)', #6's body '$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json")', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
}
# As t_startoutovlnew, but after n6's edit the owner holds and releases #6 again while the check runs (`control hold 6`,
# `control release 6`), so the yes is for the new text. Bugs: relkeep() moved the sum to the new text with the line the
# check wrote, but the pick hashed the old text with that line and held #6 again after the owner's yes; or the turn
# started unjudged #9, which the new text names, or #7, beside a text the check did not judge; or the urgent fallback
# (a card on the belt waits on retried #8, which no lane takes) picks from the issues with #6's old text and holds it.
t_startoutovlrel() {
  startsetup
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6),$(issue 7 2000-01-02T00:00:00Z P1),$(issue 9 2000-01-03T00:00:00Z P1)"
  readopen; ctl release 6 >/dev/null; ctl dep-guard off >/dev/null; ctl force 6 >/dev/null
  printf '%s\n' '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"c1-5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    'jq -c "map(if .number == 6 then .body = \"body of 6\nDepends on: #9\" | .editor = \"n6\" else . end)" "$STUB/issues.json" > "$STUB/i.j" && mv "$STUB/i.j" "$STUB/issues.json"' \
    "bash '$SRC/conveyor.sh' control hold 6 >/dev/null 2>&1 && bash '$SRC/conveyor.sh' control release 6 >/dev/null 2>&1 || echo 'the release failed' >> \"\$STUB/judged\"" \
    'echo "#6 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  ovlturn : 2 '[8]'
  b6=$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json")
  # waits=1: a `run` with no card of its own would else end at this turn (runends()), before the next turn's check.
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6 #7 ' ] && [ "$b6" = $'body of 6\nDepends on: #9, #4' ] && [ "$(picks)" = "4 5 " ] \
    && grep -qx 'turnpick 1 waits=1' "$T/$CASE/run.out" \
    && [ "$(jq -c '[.held, .released["6"].sum == $s6, .released["6"].changed]' --arg s6 "$(printf '%s' "$b6" | sha256sum | cut -d' ' -f1)" "$C")" = '[[],true,null]' ] \
    || fail "the turn with two free slots (exit $RC), the owner releasing n6's edit of #6 while the check ran: judged '$(cat "$STUB/judged" 2>/dev/null)', started '$(picks)', #6's body '$b6', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
}
# As t_startoutovlrel, but the check answers NONE, and two turns run (the turn's stub cardrun() says what it starts).
# The owner released #6 ("body of 6", at 2000-01-01); n6 sets its text to <text read> before the first turn reads it,
# and to <text released> while that turn's check runs, and the owner holds and releases it again then (`control hold
# 6`, `control release 6`, at <now>, empty for the real time). Each check's queued issues and texts are kept, one line a
# check. Bugs: the check's NONE left #6's old text in the issues the pick reads, so the pick (or the urgent fallback: a
# card on the belt waits on retried #8, which no lane takes) held #6 again after the owner's yes and started #7; or the
# first turn started #6's released text unjudged; or set no waits, so a `run` with no card of its own ended there
# (runends()); or the second turn judged #6's old text.
ovlnone() { # <text read> <text released> <now> <what the two checks judged> [<the check's answer command>, echo NONE when not given]
  startsetup
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6),$(issue 7 2000-01-02T00:00:00Z P1)"
  readopen; CONVEYOR_NOW=946684800 ctl release 6 >/dev/null
  jq -c --arg b "$1" 'map(if .number == 6 then .body = $b | .editor = "n6" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  printf '%s' "$2" > "$STUB/text6"; printf '%s' "$3" > "$STUB/now6"
  printf '%s\n' '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"c1-5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -vE "^(# |$)" | tr "\n" "|" >> "$STUB/judged"; echo >> "$STUB/judged"' \
    '[ -e "$STUB/released" ] || { touch "$STUB/released"' \
    '  jq -c --rawfile b "$STUB/text6" '\''map(if .number == 6 then .body = $b | .editor = "n6" else . end)'\'' "$STUB/issues.json" > "$STUB/i.j" && mv "$STUB/i.j" "$STUB/issues.json"' \
    "  ( [ ! -s \"\$STUB/now6\" ] || export CONVEYOR_NOW=\$(cat \"\$STUB/now6\"); bash '$SRC/conveyor.sh' control hold 6 >/dev/null 2>&1 && bash '$SRC/conveyor.sh' control release 6 >/dev/null 2>&1 ) || echo 'the release failed' >> \"\$STUB/judged\"; }" \
    "${5:-echo NONE}" > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }
    asking=1 urgent="[8]" red= building=2 cap=4 left=-1 pct= running=0 serve=1 pusher= started=0
    for t in 1 2; do ctl=$(ctl) issues=$(asked) waits= picked=; turnpick; echo "turnpick $t: $? waits=$waits"; done; wait'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/judged" 2>/dev/null)" = "$4" ] && [ "$(grep -c '^started' "$T/$CASE/run.out")" = 1 ] \
    && grep -qx 'turnpick 1: 1 waits=1' "$T/$CASE/run.out" && [ "$(picks)" = "4 5 6 " ] \
    && [ "$(jq -c '[.held, .released["6"].sum == $s6, .released["6"].changed]' --arg s6 "$(printf '%s' "$2" | sha256sum | cut -d' ' -f1)" "$C")" = '[[],true,null]' ] \
    || fail "two turns with two free slots (exit $RC), the check's answer '${5:-echo NONE}', #6 read as '$1' and the owner releasing '$2' (now '$3') while the first one ran: judged '$(cat "$STUB/judged" 2>/dev/null)', started '$(picks)', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
}
# A new text released in the same second as the first release: only its sum is new.
t_startoutovlnone() {
  ovlnone 'body of 6' 'new text of 6' 946684800 $'#6 title 6|body of 6|#7 title 7|body of 7|\n#6 title 6|new text of 6|#7 title 7|body of 7|'
}
# As t_startoutovlnone, but each check fails as at its timeout (exit 124, OVERLAP_TIMEOUT) after the owner's release.
# Bug: overlap() returned before ovlrel(), so the pick held #6 again for its old text and started #7.
t_startoutovltimeout() {
  ovlnone 'body of 6' 'new text of 6' 946684800 $'#6 title 6|body of 6|#7 title 7|body of 7|\n#6 title 6|new text of 6|#7 title 7|body of 7|' 'exit 124'
}
# The text of the first release released again after n6's edit, which the first turn reads (and holds, so #7 alone is
# queued): only the release's time is new.
t_startoutovlback() {
  ovlnone 'edited text of 6' 'body of 6' '' $'#7 title 7|body of 7|\n#6 title 6|body of 6|#7 title 7|body of 7|'
}
# n6's edit itself released while the first check (of #7 alone) ran: the text the pick reads is the released one
# already. Bug: the pick started #6 in the first turn, a text no check judged.
t_startoutovlsame() {
  ovlnone 'edited text of 6' 'edited text of 6' '' $'#7 title 7|body of 7|\n#6 title 6|edited text of 6|#7 title 7|body of 7|'
}

# Bug it catches (E2): the engine's own Depends on: line (tcovl add/drop for a card, ovlapply/depends for an issue)
# changed the body without moving ovlBuild, so the next check held the released item again though no user edited it.
t_ovlbuilddeps() {
  local ovb=c20261101T000000-p-0
  setup "[$(issue 4 2000-01-01T00:00:00Z P1),$(issue 5 2000-01-02T00:00:00Z P1),$(issue 99 2000-01-03T00:00:00Z P1)]"
  ghedits
  printf '%s\n' \
    '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"c1-99","issue":99,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' \
    '{"card":"'"$ovb"'","issue":0,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Belt card","noIssue":"Card","entry":"eB"}' \
    '{"card":"c1-12","issue":12,"step":"landed","time":"2026-11-01T00:00:01Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"abc123","reason":""}' > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$ovb" '{cards: [
    {id: "eB", card: $c, title: "Belt card", body: "Change pick.sh.", time: "2026-11-01T00:00:00Z", label: "Card"},
    {id: "cQ", card: null, title: "Queued card", body: "Change pick.sh too.", time: "2026-11-01T00:00:01Z", label: "Card"}]}' > "$ST/testactions/cards.json"
  printf '%s\n' 'cat "$STUB/ans"' > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  printf '%s\n' NONE '#5 OUTCOME complete BY #12: same' 'cQ OUTCOME complete BY #12: same' > "$STUB/ans"
  fx_in 'cd "$R" && . "$CODE/lib/testcardact.sh" &&
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    locked control release 5 >/dev/null && testcardact release cQ >/dev/null &&
    printf "%s\n" "#5 DEPENDS #4: conveyor/lib/pick.sh" "cQ DEPENDS '"$ovb"': conveyor/lib/pick.sh" "#5 OUTCOME complete BY #12: same" "cQ OUTCOME complete BY #12: same" > "$STUB/ans" &&
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    printf "%s\n" "{\"card\":\"c1-4\",\"issue\":4,\"step\":\"landed\",\"time\":\"2026-11-01T00:05:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"def456\",\"reason\":\"\"}" \
      "{\"card\":\"'"$ovb"'\",\"issue\":0,\"step\":\"landed\",\"time\":\"2026-11-01T00:05:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"789abc\",\"reason\":\"\"}" >> "$ST/cards.jsonl" &&
    printf "%s\n" NONE "#5 OUTCOME complete BY #12: same" "cQ OUTCOME complete BY #12: same" > "$STUB/ans" &&
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    tcovl add cQ 99 &&
    printf "%s\n" "{\"card\":\"c1-99\",\"issue\":99,\"step\":\"blocked\",\"time\":\"2026-11-01T00:06:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"blocked\",\"sha\":\"\",\"reason\":\"failed\"}" >> "$ST/cards.jsonl" &&
    is=$(asked) && ovlended "$is" &&
    jq -ce ".cards[] | select(.id == \"cQ\")" "$TACARDS" | { item=$(cat); [ "$(ovlsum <<<"$item")" = "$(jq -r .ovlBuild <<<"$item")" ]; }'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && jq -es 'map([.verdicts[].did]) == [["held","held"],["waits","waits"],["started","started"]]' "$ST/overlap.jsonl" >/dev/null \
    && jq -e '.held == []' "$ST/control.json" >/dev/null \
    && jq -e 'any(.[]; .number == 5 and (.body | contains("Depends on: #4")))' "$STUB/issues.json" >/dev/null \
    && jq -e --arg b "$ovb" '.cards[] | select(.id == "cQ" and (.held | not) and (.body | contains("Depends on: " + $b)) and (.body | contains("#99") | not))' "$ST/testactions/cards.json" >/dev/null \
    || fail "engine Depends on: edit invalidated ovlBuild: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl" "$ST/control.json" "$ST/testactions/cards.json")"
}

# Bug it catches (E1): editing a held issue or card before Build it anyway saved the stale held sum in ovlBuild,
# so the next overlap check held the unchanged released text again.
t_ovlheldeditbefore() {
  local ovb=c20261101T000000-p-0
  setup "[$(issue 5 2000-01-01T00:00:00Z P1)]"
  printf '%s\n' \
    '{"card":"'"$ovb"'","issue":0,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","title":"Belt","noIssue":"Card","entry":"eB"}' \
    '{"card":"c1-12","issue":12,"step":"landed","time":"2026-11-01T00:00:01Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"abc123","reason":""}' > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$ovb" '{cards: [
    {id: "eB", card: $c, title: "Belt", body: "Change pick.sh.", time: "2026-11-01T00:00:00Z", label: "Card"},
    {id: "cQ", card: null, title: "Queued Q", body: "Body A", time: "2026-11-01T00:00:01Z", label: "Card"}]}' > "$ST/testactions/cards.json"
  printf '%s\n' "printf '%s\n' NONE '#5 OUTCOME complete BY #12: same' 'cQ OUTCOME complete BY #12: same'" > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in 'cd "$R" && . "$CODE/lib/testcardact.sh" && is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    jq "map(if .number==5 then .title=\"Edited 5\" | .body=\"Body B\" else . end)" "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json" &&
    jq "(.cards[] | select(.id==\"cQ\")) |= (.title=\"Edited Q\" | .body=\"Card B\")" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS" &&
    locked control release 5 >/dev/null && testcardact release cQ >/dev/null &&
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    overlap "$is" "" "$c" 2 &&
    jq "map(if .number==5 then .body=\"Body C\" else . end)" "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json" &&
    jq "(.cards[] | select(.id==\"cQ\")).body = \"Card C\"" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS" &&
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2'
  unset CONVEYOR_OVERLAP_CMD
  # A delayed pick used to pay for another verdict on unchanged released text.
  [ "$RC" = 0 ] && jq -es 'map([.verdicts[].did]) == [["held","held"],["started","started"],["held","held"]]' "$ST/overlap.jsonl" >/dev/null \
    || fail "E1: editing before Build it anyway broke the override or missed the later edit: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# Bug it catches (E3, E4, E5): (1) shut --covered held $STATE lock during gh_write issue close and wrote a stale control.json
# over a concurrent hold of #6; (2) ovlholds() took only CONTROL.lock so a locked control writer overwrote #7's hold;
# (3) shut usage text omitted --covered <commit>.
# Invariants: $STATE lock is free during gh_write issue close, ovlholds() waits for $STATE lock, and concurrent holds survive.
t_ovllock() {
  local u
  setup "[$(issue 5 2000-01-01T00:00:00Z P1),$(issue 6 2000-01-02T00:00:00Z P1),$(issue 7 2000-01-03T00:00:00Z P1),$(issue 8 2000-01-04T00:00:00Z P1)]"
  printf '%s\n' '{"card":"c1-12","issue":12,"step":"landed","time":"2026-11-01T00:00:01Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"abc","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' 'p=$(cat); t=$(cat "$STUB/target"); echo NONE; if grep -q "^$t " <<<"$p"; then echo "$t OUTCOME complete BY #12: same"; fi' > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  u=$(loop shut --bad 2>&1) && fail "E5: shut --bad should exit non-zero"
  grep -Fq -- '--covered <commit>' <<<"$u" || fail "E5: shut usage omitted --covered <commit>: $u"
  # Part 1 (E4 + E3): hold #5, then run real commands/shut.sh for shut 5 --covered abc; during gh_write issue close 5,
  # verify $STATE lock is free and hold #6 via real overlap().
  echo '#5' > "$STUB/target"
  fx_in 'cd "$R" && is=$(asked) && c=$(ctl) && overlap "$is" "" "$c" 2 &&
    echo "#6" > "$STUB/target" &&
    ghgate() {
      unset GHGATE
      if flock -n "$STATE" true; then echo free > "$STUB/lockstate"; else echo locked > "$STUB/lockstate"; fi
      local is2 c2; is2=$(asked) && c2=$(ctl) && overlap "$is2" "" "$c2" 2
    }
    ( GHGATE=ghgate; set -- shut 5 --covered abc; . "$CODE/commands/shut.sh" )'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/lockstate" 2>/dev/null)" = free ] \
    && jq -e '(.held | sort) == [5,6] and (.covered | has("5") | not) and .covered["6"].sha == "abc"' "$ST/control.json" >/dev/null \
    || fail "E4/E3: lock=$(cat "$STUB/lockstate" 2>/dev/null), control=$(cat "$ST/control.json"); $(cat "$T/$CASE/run.out")"
  # Part 2 (E3): a locked control writer reads control.json, then real overlap() (as an independent process without
  # LOCKHELD or fd 9) tries to hold #7 via FIFO barrier (no sleep).
  mkfifo "$STUB/bar" "$STUB/done" || fail "mkfifo failed"
  echo '#7' > "$STUB/target"
  fx_in 'cd "$R" && is=$(asked) || exit 1
    writer() {
      local old new got
      old=$(ctl) || return 1
      ( unset LOCKHELD
        flock() {
          if [ ! -e "$STUB/seen" ]; then
            : > "$STUB/seen"
            if command flock -n "$@"; then echo got > "$STUB/bar"; else echo wait > "$STUB/bar"; command flock "$@"; fi
          else command flock "$@"; fi
        }
        overlap "$is" "" "$old" 2; echo $? > "$STUB/done" ) 9>&- &
      IFS= read -r got < "$STUB/bar"
      echo "$got" > "$STUB/e3state"
      new=$(jq -c ".cap = 2" <<<"$old") && ctlput "$old" "$new" || return 1
    }
    locked writer && { IFS= read -r rc2 < "$STUB/done"; [ "$rc2" = 0 ]; }'
  unset CONVEYOR_OVERLAP_CMD
  [ "$RC" = 0 ] && [ "$(cat "$STUB/e3state" 2>/dev/null)" = wait ] \
    && jq -e '.cap == 2 and (.held | sort) == [5,6,7] and .covered["7"].sha == "abc"' "$ST/control.json" >/dev/null \
    || fail "E3: ovlholds did not wait for \$STATE lock (got=$(cat "$STUB/e3state" 2>/dev/null)): $(cat "$ST/control.json"); $(cat "$T/$CASE/run.out")"
}
