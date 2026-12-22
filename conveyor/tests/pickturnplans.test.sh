#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a loop turn's plan (PICKTURN, pick(), lib/pickplan.sh) across the retried mode, and what its commit
# finds changed since the plan. t_pickturnleft calls pick() as turnpick() (lib/run.sh) calls it once `left` is 0, a
# pick and then `pick retried` on one turn's folder, as turnpick() would need a foreground `run <n>` to reach its last
# card to make the same calls; t_pickturnended runs the loop's pick turn (turnpick), the real caller.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppgh(), ppturn()

# Bug it catches: the turn's plan was kept by the retried mode too, so `run <n>` at its last card (left 0: turnpick()
# then asks `pick retried`) threw the plan away and planned again with no failed check and no wake. Here #9 was given
# back (retried): the pick takes #7, then `pick retried` on the same turn takes #9, never #8, and the turn holds one
# plan, the one made for "" (its mode file).
t_pickturnleft() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    for p in "$PICKTURN"/plan.*; do echo "plan mode: [$(cat "$p/mode" 2>&1)]"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "the pick did not take #7, then the retried pick #9: $out"
  [ "$(grep -c '^plan mode: ' <<<"$out")" = 1 ] && grep -qx 'plan mode: \[\]' <<<"$out" \
    || fail "a pick and then a retried pick on one turn did not share the one plan made for \"\" (planned again): $out"
}

# Bug it catches: with the lanes on, the retried pick's commit on the plan made for "" read the lanes' kinds of that
# plan (lanequeue()), which planget() refused for the other mode, so `run <n>` at its last card planned again with no
# failed check and no wake. t_pickturnleft's queue with cap 3 and lanes issue, issue, test: the pick
# takes #7, the retried pick #9 with no word of a plan made again, and the turn holds the one plan made for "".
t_pickturnlanes() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'locked control cap 3 > /dev/null && locked control lanes '"'"'[["issue"],["issue"],["test"]]'"'"' > /dev/null || echo "control refused"
    PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json"); export LANESHELD="[]"
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    for p in "$PICKTURN"/plan.*; do echo "plan mode: [$(cat "$p/mode" 2>&1)]"; done; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  ! grep -q 'control refused' <<<"$out" || fail "control cap 3 or control lanes was refused: $out"
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "with lanes, the pick did not take #7, then the retried pick #9: $out"
  ! grep -q 'plans again' <<<"$out" && [ "$(grep -c '^plan mode: ' <<<"$out")" = 1 ] && grep -qx 'plan mode: \[\]' <<<"$out" \
    || fail "with lanes, a pick and then a retried pick on one turn did not share the one plan made for \"\" (planned again): $out"
}

# Bug it catches: the commit compared a review follow-up's split parts' cards by their lines in the card records alone,
# and `retry` of a part whose lines the archive moved to the ended list moves them to the retried file: none in the
# card records before and after, so the part was ready again and the follow-up started beside it. Here part cP of #7
# (card $a, blocked, given back once before, its lines in the ended list) and follow-up cU of #7 are in the plan;
# `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnended() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' > "$T/$CASE.ended" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"' 'mkdir -p "${ENDED%/*}" && cp "$T/$CASE.ended" "$ENDED"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" && ! grep -qF "\"card\":\"$a\"" "$ST/cards.jsonl" \
    || fail "the retry of part cP's archived card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its archived split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Self-heals entry h4de8f1de9d81. Bug it catches: (1) `pick` with ONLY=[5] and #5 held called upread() in pickread()
# and again in pickonly() with `all`; (2) an urgent lane pick with LANEMODE/LANEONLY differing from ONLY/retried called
# upread() again in lanequeue(); (3) ordinary upnext() and --only upread() share one ready filter (UPREADY / upready).
t_pickonequeue() {
  setup "[$(issue 5 2026-01-01), $(issue 6 2026-01-02 | jq -c '.title = "Flaky test: a.test.sh fails at random"')]"
  jq -cn '{card: "c20261031T000000-main-5", issue: 5, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#5's retried lines were not written"
  # The program on disk, as jqran() (lib/paths.sh) reads upnext.jq at this checkout's commit (RAN), not the change.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'JQRAN["$RAN:upnext.jq"]=$(<"$CODE/jq/upnext.jq") || exit 1
    eval "real_$(declare -f upread)"; upread() { echo x >> "$T/$CASE/upreads"; real_upread "$@"; }
    locked control hold 5 > /dev/null || exit 8
    i=$(cat "$STUB/issues.json")
    echo "ready: $(upnext "$i" | jq -c "map(.number)")"
    : > "$T/$CASE/upreads"
    echo "only: $(ONLY="[5]" pick "" "" "$i") reads=$(wc -l < "$T/$CASE/upreads")"
    locked control release 5 > /dev/null && locked control cap 2 > /dev/null \
      && locked control lanes '"'"'[["issue"],["test"]]'"'"' > /dev/null && locked control lanes lend on > /dev/null || exit 8
    : > "$T/$CASE/upreads"
    echo "urgent: $(LANESHELD="[1]" LANEMODE="" LANEONLY="" ONLY="[5]" pick retried "" "$i") reads=$(wc -l < "$T/$CASE/upreads")"
    ( UPREADY="def upready: .number == 6;"
      echo "share-plain: $(upnext "$i" | jq -c "map(.number)")"
      echo "share-only: $(ONLY="[5,6]" pick "" "" "$i" | cut -d " " -f 2)" )'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'ready: \[6\]' <<<"$out" && grep -qx 'only: wait reads=1' <<<"$out" \
    || fail "--only 5 with #5 held did not filter ready issues with upready or return wait in 1 upread() call (exit $RC): $out"
  # Card 2 is a test lane with lend on; flaky-test #6 in LANEONLY="" keeps Card 2 for test so urgent #5 waits.
  grep -qx 'urgent:  reads=1' <<<"$out" \
    || fail "urgent lane pick with LANEMODE=\"\" LANEONLY=\"\" did not finish in 1 upread() call or lent Card 2 past queued #6 (exit $RC): $out"
  grep -qx 'share-plain: \[6\]' <<<"$out" && grep -qx 'share-only: 6' <<<"$out" \
    || fail "ordinary upnext() and --only pick did not share UPREADY / upready (exit $RC): $out"
}

# Self-heals entry hf14454d7b933. Bug it catches: when `pick retried` reuses a turn's plan made for "", filtering the
# saved queue kept the "" `$named` order, so equal-priority retried #9 (named by non-retried #10) started before older
# retried #8. A fresh retried plan excludes #10 before ranking and picks #8 first; when retried #11 instead waits on
# #9, #9 stays ahead of #8.
t_pickturnretriedorder() {
  setup "[$(issue 7 2026-01-01 P0), $(issue 8 2026-01-02 P1), $(issue 9 2026-01-03 P1), $(issue 10 2026-01-04 P1 | jq -c '.body = "Depends on: #9"')]"
  jq -cn '8, 9 | {card: "c20261031T000000-main-\(.)", issue: ., time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "retried lines were not written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"
    echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    for p in "$PICKTURN"/plan.*; do echo "mode: [$(cat "$p/mode" 2>&1)]"; done
    rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 8 true' <<<"$out" \
    && [ "$(grep -c '^mode: ' <<<"$out")" = 1 ] && grep -qx 'mode: \[\]' <<<"$out" \
    || fail "reused \"\" plan picked #9 before older #8 though only non-retried #10 waited on #9, or planned again (exit $RC): $out"
  # Now mark #10 retried too: retried #10 names #9, so #9 must go ahead of #8 on the reused plan.
  : > "$ST/cards.jsonl"
  jq -cn '{card: "c20261031T000000-main-10", issue: 10, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"
    echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    rm -rf "$PICKTURN"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" \
    || fail "with retried #10 waiting on #9, reused \"\" plan did not pick #9 ahead of #8 (exit $RC): $out"
}

# Bug it catches: a $ctl.<field> added to conveyor/jq/upnext.jq without adding it to PLANCTL (lib/pickplan.sh) or to
# the list of fields checked elsewhere left a pick plan unable to detect changes to that field. Also checks through
# pick() that changing each whole-queue field of PLANCTL (rules, depGuard, order) between the plan and the commit
# starts no card on the stale plan.
t_pickturnctlfields() {
  setup "[$(issue 7 2026-01-01 P2), $(issue 8 2026-01-02 P2)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  local lim; lim=$(loadlimit 20)
  ppgh "read -r -t $lim -u 3 _"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '
    # Check every $ctl.<field> read in upnext.jq against PLANCTL planctl_fields and elsewhere.
    used=$(jq -Rrn "[inputs | sub(\"#.*\$\"; \"\") | scan(\"\\\\\$ctl\\\\.([A-Za-z_][A-Za-z0-9_]*)\") | .[0]] | unique | .[]" "$CODE/jq/upnext.jq") || exit 1
    [ -n "$used" ] || { echo "no \$ctl.<field> found in upnext.jq"; exit 1; }
    elsewhere='"'"'{"guard5h":"cardheld()"}'"'"'
    missing=$(jq -rn --arg u "$used" --argjson e "$elsewhere" "$PLANCTL"'\''($u | split("\n") | map(select(. != ""))) - planctl_fields - ($e | keys) | .[]'\'') || exit 1
    [ -z "$missing" ] || { echo "unlisted \$ctl fields: $(tr "\n" " " <<<"$missing")"; exit 1; }
    # Change each whole-queue field of PLANCTL between the plan and the commit through pick().
    qfields=$(jq -rn "$PLANCTL"'\''planctl_queue[]'\'') || exit 1
    [ -n "$qfields" ] || { echo "no planctl_queue fields"; exit 1; }
    base_ctl=$(ctl) && i=$(cat "$STUB/issues.json") || exit 1
    mkfifo "$STUB/ingh" "$STUB/go" && exec {ing}<> "$STUB/ingh" || exit 1
    while read -r f; do
      [ -n "$f" ] || continue
      rm -f "$STUB/ghreads" && : > "$ST/cards.jsonl" && printf "%s\n" "$base_ctl" > "$CONTROL" || exit 1
      pick "" "" "$i" > "$T/$CASE/pick.$f.out" 2>&1 & pp=$!
      if ! read -r -t '"$lim"' -u "$ing" _; then echo "$f: no GitHub read began"; wait "$pp" || :; exit 1; fi
      case $f in
        rules) locked control rules P2=off > /dev/null ;;
        depGuard) locked control dep-guard off > /dev/null ;;
        order) locked control order 8 7 > /dev/null ;;
        *) echo "unknown queue field: $f"; printf "go\n" 1<> "$STUB/go"; wait "$pp" || :; exit 1 ;;
      esac || { echo "$f: control change failed"; printf "go\n" 1<> "$STUB/go"; wait "$pp" || :; exit 1; }
      printf "go\n" 1<> "$STUB/go"; wait "$pp" || :
      echo "$f: picked=$(jq -sc "[.[] | select(.step == \"picked\") | .issue]" "$ST/cards.jsonl") reads=$(cat "$STUB/ghreads" 2>/dev/null || echo 0)"
    done <<<"$qfields"
    exec {ing}>&-'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] || fail "t_pickturnctlfields failed (exit $RC): $out"
  grep -qx 'rules: picked=\[\] reads=1' <<<"$out" \
    || fail "changing rules between plan and commit started a card on the stale plan: $out"
  grep -qx 'depGuard: picked=\[\] reads=1' <<<"$out" \
    || fail "changing depGuard between plan and commit started a card on the stale plan: $out"
  grep -qx 'order: picked=\[8\] reads=2' <<<"$out" \
    || fail "changing order between plan and commit did not reject stale #7 and re-plan for #8: $out"
}
