#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: what the end of a `heals check` (healscheckmark(), lib/healscheck.sh) marks on the self-heals list.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a review listed h-1 again while a `heals check` ran on its earlier copy of main, and the check's end
# still marked h-1 fixed-unchanged on that earlier code, so `heals check keep` (and `heals fixed`) took the mark. The
# check runs for real (healscheckstart()), its model calls stood in for: the Haiku step is where the review's listing
# (healsagain(), lib/healslist.sh) acts, after the check read the list; Sonnet calls h-1 fixed. The runner's lock is
# the barrier that waits for the check's end.
t_healscheckseen() {
  local out rc
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  jq -cn '{card: "c2-8", issue: 8, repo: "r", finding: "F h-1", effect: "self-heals", why: "w", from: "review"}' > "$T/$CASE/seen.json"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { if [ "$1" = first ]; then : > "$w/first.v" && healsagain "$SELFHEALS" "" "$(cat "'"$T/$CASE/seen.json"'")" 2026-12-01T00:00:00Z 1
      else echo "{\"id\": \"h-1\", \"v\": \"FIXED\", \"why\": \"main has no such code\"}" > "$w/second.v"; fi; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] && [ "$(jq -r .sightings "$ST/selfheals.jsonl")" = 1 ] \
    || fail "the check with h-1 listed again during it did not end done, or the listing did not reach the list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -c .check "$ST/selfheals.jsonl")" = null ] || fail "the check marked h-1 on the code before the review listed it again: $(cat "$ST/selfheals.jsonl")"
  out=$(loop heals check keep h-1 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "heals check keep h-1 took the mark the check made before the review listed it again (exit $rc): $out"
}

# Bug it catches: a check dropped h-1 as fixed and marked h-2 open, and each entry's check kept only the run's id; the
# next check writes over the record (healscheck.json), so the Board could no longer name the readers that did the work
# and said "the second reader". Each check must keep the models of its run. The check runs for real
# (healscheckstart()); its reads and its file step stand in with the result they give.
t_healscheckmarkmodels() {
  local want
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null} | ., (.id = "h-2" | .finding = "F h-2")' > "$ST/selfheals.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { : > "$w/$1.v"; }
    healscheckfiles() { printf "%s\n" "{\"id\": \"h-1\", \"list\": \"self\", \"verdict\": \"fixed\", \"why\": \"main has no such code\", \"by\": \"second\", \"file\": null}" \
      "{\"id\": \"h-2\", \"list\": \"self\", \"verdict\": \"open\", \"why\": \"still there\", \"by\": \"first\"}" > "$1/result"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  want=$(jq -c '.models | {first: {model: .first.model}, second: {model: .second.model}}' "$ST/healscheck.json" 2>&1)
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] && [ "$(jq -r '.first.model | type' <<<"$want" 2>&1)" = string ] \
    || fail "the check did not end done with the model of each reader (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
  [ "$(jq -c 'select(.id == "h-1") | .check.models' "$ST/healsdropped.jsonl" 2>&1)" = "$want" ] \
    || fail "h-1, dropped as fixed, does not keep the models of the readers ($want): $(cat "$ST/healsdropped.jsonl" 2>&1)"
  [ "$(jq -c 'select(.id == "h-2") | .check.models' "$ST/selfheals.jsonl" 2>&1)" = "$want" ] \
    || fail "h-2, marked open, does not keep the models of the readers ($want): $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches: the record kept only each reader's model, so after `control heals check.second <model> high` the
# Board still priced the next check from a check run at medium effort, as if nothing had changed. The record must keep
# the effort each reader ran at. The check runs for real (healscheckstart()); its reads and its file step stand in.
t_healscheckmarkeffort() {
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  loop control heals check.second claude-sonnet-5-5 high > /dev/null || fail "control heals check.second claude-sonnet-5-5 high was refused"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { : > "$w/$1.v"; }
    healscheckfiles() { echo "{\"id\": \"h-1\", \"verdict\": \"open\", \"why\": \"still there\", \"by\": \"first\"}" > "$1/result"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -c '[.state, .models.first.effort, .models.second.model, .models.second.effort]' "$ST/healscheck.json" 2>&1)" = '["done","medium","claude-sonnet-5-5","high"]' ] \
    || fail "the record does not keep each reader's effort (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
}

# One docs list entry: <id> <time>, its finding naming docs/a.md.
hcdocs() { jq -cn --arg i "$1" --arg t "$2" '{id: $i, card: "c5", issue: 5, repo: "r", area: "area:docs", finding: "[P3] `docs/a.md`:1 names an old flag \($i)",
  why: "stale", effect: "docs drift", from: "review", time: $t, batched: null}'; }
# A reader's call (healsrun(), which healscheckstep() runs) stood in: its answer text, as a CLI leaves it, which the real
# reader of answers (healscheckread(), HEALSCHECKJQ) turns into verdicts. The first reader calls h-1 and d-2 open and
# gives the rest no line; the second calls each it reads fixed. Loaded where fx_in runs it.
# shellcheck disable=SC2016 # expanded where fx_in runs it
HCDOCSRUN='healsrun() { local i; jq -r .id "$3.in" | while read -r i; do case ${3##*/}:$i in
    first.*:h-1 | first.*:d-2) echo "$i OPEN: still there" ;; second.*:*) echo "$i FIXED: the page is right" ;; esac; done > "$3.ans"; }'

# Bug it catches: `heals check` read the self-heals list alone, so a docs list entry whose page main had corrected stayed
# for a docs sweep card to pay a session on. The check runs for real (healscheckstart(), healscheckstep() and its reader
# of answers, healscheckfiles() on main's git, healscheckmark()); only the readers' CLI calls stand in (HCDOCSRUN). Main
# commits docs/a.md after d-1's time; d-3 and d-4 are dated after every commit, so their file did not change since.
t_healscheckdocs() {
  local out rc
  setup '[]'
  mkdir -p "$R/docs" && echo page > "$R/docs/a.md" && git -C "$R" add docs/a.md && git -C "$R" commit -qm page || fail "main's page"
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  { hcdocs d-1 2026-11-30T00:00:00Z; hcdocs d-2 2026-11-30T00:00:00Z; hcdocs d-3 2099-01-01T00:00:00Z; hcdocs d-4 2099-01-01T00:00:00Z; } > "$ST/docsdrift.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    '"$HCDOCSRUN"'
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = "done" ] || fail "the check did not end done (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
  [ "$(jq -sc 'map([.id, .check.verdict, .check.file])' "$ST/docsdrift.jsonl")" = '[["d-2","open",null],["d-3","fixed-unchanged","docs/a.md"],["d-4","fixed-unchanged","docs/a.md"]]' ] \
    || fail "the docs list does not hold d-2 open and d-3, d-4 fixed-unchanged, with d-1 gone: $(cat "$ST/docsdrift.jsonl")"
  [ "$(jq -c 'select(.id == "d-1") | [.dropped.why, .check.run == '"$(jq -c .id "$ST/healscheck.json")"']' "$ST/healsdropped.jsonl" 2>&1)" = '["fixed",true]' ] \
    || fail "d-1 did not leave for the dropped record as fixed with this run's check: $(cat "$ST/healsdropped.jsonl" 2>&1)"
  [ "$(jq -r .check.verdict "$ST/selfheals.jsonl")" = open ] || fail "h-1 of the self-heals list did not get its verdict: $(cat "$ST/selfheals.jsonl")"
  [ "$(jq -c .counts "$ST/healscheck.json")" = '{"fixedDropped":1,"fixedUnchanged":2,"open":2,"unsure":0,"docs":{"fixedDropped":1,"fixedUnchanged":2,"open":1,"unsure":0}}' ] \
    || fail "the record's counts are not the totals with the docs part: $(jq -c .counts "$ST/healscheck.json")"
  out=$(loop heals fixed d-3 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -c 'select(.id == "d-3") | .dropped.why' "$ST/healsdropped.jsonl")" = '"fixed"' ] && ! grep -q '"d-3"' "$ST/docsdrift.jsonl" \
    || fail "heals fixed d-3 did not drop the docs entry marked fixed-unchanged (exit $rc): $out"
  out=$(loop heals check keep d-4 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r 'select(.id == "d-4") | .check.verdict' "$ST/docsdrift.jsonl")" = kept ] \
    || fail "heals check keep d-4 did not clear the mark of the docs entry (exit $rc): $out"
}

# What it guards: a stopped check leaves the docs list as it was, though its readers called d-1 fixed. The stop is a TERM
# to the runner during its first step, as healscheckstop() sends it.
t_healscheckdocsstop() {
  setup '[]'
  hcdocs d-1 2026-11-30T00:00:00Z > "$ST/docsdrift.jsonl" && cp "$ST/docsdrift.jsonl" "$T/$CASE/docs.before"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healscheckstep() { kill -TERM "$me"; echo "{\"id\": \"d-1\", \"v\": \"FIXED\", \"why\": \"the page is right\"}" > "$w/$1.v"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = stopped ] && cmp -s "$T/$CASE/docs.before" "$ST/docsdrift.jsonl" \
    || fail "the stopped check changed the docs list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" "$ST/docsdrift.jsonl" 2>&1)"
  # A stopped check's record still has counts.docs (bug: only a check that ended done had it).
  [ "$(jq -c .counts.docs "$ST/healscheck.json")" = '{"fixedDropped":0,"fixedUnchanged":0,"open":0,"unsure":0}' ] \
    || fail "the stopped check's record has no counts.docs: $(cat "$ST/healscheck.json")"
}

# Bug it catches: the check wrote the self-heals list, then failed on the docs list (its lock held by a docs sweep, or
# the list not writable) before it saved any count, so its record said 0 of an h-1 it had marked. The docs list is made
# a folder as the second reader runs, so the docs part fails after the self-heals part is written.
t_healscheckdocsfail() {
  setup '[]'
  jq -cn '{id: "h-1", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F h-1", why: "w", effect: "self-heals",
    from: "review", time: "2026-11-30T00:00:00Z", batched: null}' > "$ST/selfheals.jsonl"
  hcdocs d-1 2026-11-30T00:00:00Z > "$ST/docsdrift.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    healsrun() { local i; case ${3##*/} in second.*) rm -f "$DOCSDRIFT" && mkdir "$DOCSDRIFT" ;; esac
      jq -r .id "$3.in" | while read -r i; do echo "$i FIXED: main has no such code"; done > "$3.ans"; }
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true # the lock lives on in the runner alone, as when the command ends'
  [ "$(jq -r .state "$ST/healscheck.json" 2>&1)" = failed ] && [ "$(jq -r .check.verdict "$ST/selfheals.jsonl")" = fixed-unchanged ] \
    || fail "the check did not fail on the docs list after it marked h-1 (rc $RC): $(cat "$T/$CASE/run.out" "$ST/healscheck.json" "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -c '.counts | [.fixedUnchanged, .docs.fixedUnchanged]' "$ST/healscheck.json")" = '[1,0]' ] \
    || fail "the failed check's counts do not say it marked h-1: $(jq -c .counts "$ST/healscheck.json")"
}

# The engine replaced saved defaults with the first reported model while the Board kept the saved names.
t_cliskeepseats() {
  setup '[]'
  echo '{"clis":{"claude":["claude-new"],"codex":["gpt-new"]}}' > "$ST/clis.json"
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9
    seat builder "$CTL0" && seat reviewer "$CTL0" && seat judge "$CTL0" && healsmodel check.second'
  [ "$RC" = 0 ] && jq -se --slurpfile d "$SRC/lib/control-defaults.json" 'map(.model) ==
    ($d[0] | [.model.model, .reviewer.model, .judge.model, .defaults.heals["check.second"]])' "$T/$CASE/run.out" >/dev/null \
    || fail "a reported model replaced a saved seat: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the second readers used Claude 5.5 instead of 5.6.
t_healscheckdefaults() {
  setup '[]'
  fx_in 'printf "%s,%s\n" "$(healsdefault check.second)" "$(healsdefault fix.second)"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'claude-sonnet-5-6,claude-opus-5-6' ] \
    || fail "healsdefault did not return Claude 5.6 defaults (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4530): callspend() and healsrun() hardcoded step: "judge" and dropped caller role attribution.
# Verifies healscheckstep() and healsfixsession() record check.* / fix.* in `of` while keeping step: "judge".
t_healsrolelabels() {
  setup '[]'
  echo '{"type":"result","is_error":false,"result":"h-1 OPEN: still there","usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10},"modelUsage":{"claude-haiku-5-5":{"inputTokens":100,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":10}}}' > "$STUB/claude-usage"
  : > "$STUB/build"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    export CONVEYOR_CLAUDEDYN=0 CONVEYOR_CLAUDESCHEMA=0 CONVEYOR_CLAUDEAPPEND=0 CONVEYOR_CLAUDEHEADLESS=00000
    claudedyn
    w=$T/$CASE/hc && mkdir -p "$w/main"
    HCREC="{\"steps\":[{\"name\":\"first\",\"done\":0,\"of\":0},{\"name\":\"second\",\"done\":0,\"of\":0}],\"models\":{\"first\":{},\"second\":{}}}"
    HCSTOP="" HCACCT="" HCWHY="" HCFAILED=""
    echo "{\"id\":\"h-1\",\"finding\":\"F\"}" > "$w/entries"
    s="{\"agent\":\"claude\",\"model\":\"claude-haiku-5-5\",\"effort\":\"low\"}"
    healscheckstep first "$s" "$w/entries" || exit 2
    healscheckstep second "$s" "$w/entries" || exit 3
    declare -A HFSTEP=([fixer]="$s" [judge]="$s" [second]="$s")
    for role in fixer judge second; do
      : > "$w/fx.$role.ask"; echo "{\"id\":\"h-1\"}" > "$w/fx.$role.in"
      HFSTEPKEY=$role healsfixsession "$role" "$w/main" "$w/fx.$role" || exit 4
    done
    callspend heals "{\"model\":\"claude-haiku-5-5\",\"cli\":\"claude\",\"usage\":{\"input\":10,\"write\":0,\"write1h\":0,\"read\":0,\"output\":2}}" sort || exit 5'
  [ "$RC" = 0 ] && jq -se '[.[].step | {step, of}] == [
      {"step":"judge","of":"check.first"},
      {"step":"judge","of":"check.second"},
      {"step":"judge","of":"fix.fixer"},
      {"step":"judge","of":"fix.judge"},
      {"step":"judge","of":"fix.second"},
      {"step":"judge","of":"sort"}
    ]' "$ST/heals-spend.jsonl" >/dev/null \
    || fail "Self-heals role labels mismatch (rc $RC): $(cat "$ST/heals-spend.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
}
